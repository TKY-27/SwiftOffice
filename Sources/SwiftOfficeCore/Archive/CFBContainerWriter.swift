import Foundation

// MARK: - Deterministic v3 Serializer

extension CFBContainer {
    private struct FlatEntry {
        var name: String
        var objectType: UInt8
        var colorFlag: UInt8
        var leftSiblingID: UInt32
        var rightSiblingID: UInt32
        var childID: UInt32
        var startingSector: UInt32
        var streamSize: UInt64
        var payload: Data
    }

    private struct RegularPlacement {
        let startSector: Int
        let sectorCount: Int
        let bytes: Data
    }

    private struct V3Layout {
        let numDirSectors: Int
        let firstDirSector: UInt32
        let numMiniStreamSectors: Int
        let firstMiniStreamSector: UInt32
        let numMiniFATSectors: Int
        let firstMiniFATSector: UInt32
        let regularPlacements: [RegularPlacement]
        let fatStartSector: Int
        let numFATSectors: Int
        let difatStartSector: Int
        let numDIFATSectors: Int
        let totalSectors: Int
    }

    package func serialize() throws(OfficeError) -> Data {
        try serialize(limits: nil)
    }

    func serialize(limits: SecurityLimits?) throws(OfficeError) -> Data {
        var flatEntries: [FlatEntry] = []
        try Self.buildFlatDirectory(rootChildren: rootChildren, into: &flatEntries)
        if let limits, flatEntries.count - 1 > limits.maxEntryCount {
            throw .limitExceeded("CFB directory entry count exceeds limit")
        }
        var total = 0

        var miniStream = Data()
        var miniFAT: [UInt32] = []
        var regularPayloads: [(entryIndex: Int, bytes: Data)] = []

        for idx in 1..<flatEntries.count {
            guard flatEntries[idx].objectType == 0x02 else { continue }
            let payload = flatEntries[idx].payload
            if let limits {
                let (next, overflow) = total.addingReportingOverflow(payload.count)
                guard payload.count <= limits.maxEntryUncompressedSize, !overflow, next <= limits.maxTotalUncompressedSize else {
                    throw .limitExceeded("CFB stream or total size exceeds the configured limit")
                }
                total = next
            }
            flatEntries[idx].streamSize = UInt64(payload.count)

            if payload.isEmpty {
                flatEntries[idx].startingSector = Self.endOfChain
            } else if payload.count < Self.standardMiniCutoff {
                let firstMini = UInt32(miniFAT.count)
                let miniCount = (payload.count + Self.miniSectorSize - 1) / Self.miniSectorSize
                flatEntries[idx].startingSector = firstMini
                for step in 0..<miniCount {
                    let next = (step + 1 < miniCount) ? (firstMini + UInt32(step + 1)) : Self.endOfChain
                    miniFAT.append(next)
                }
                miniStream.append(payload)
                let rem = payload.count % Self.miniSectorSize
                if rem != 0 {
                    miniStream.append(Data(repeating: 0, count: Self.miniSectorSize - rem))
                }
            } else {
                regularPayloads.append((entryIndex: idx, bytes: payload))
            }
        }

        if let limits, miniStream.count > limits.maxTotalUncompressedSize {
            throw .limitExceeded("CFB MiniStream exceeds maximum total uncompressed size")
        }
        return try Self.assembleV3Archive(
            maxArchiveSize: limits?.maxArchiveSize ?? Int.max,
            flatEntries: &flatEntries,
            miniStream: miniStream,
            miniFAT: miniFAT,
            regularPayloads: regularPayloads
        )
    }

    private static func buildFlatDirectory(
        rootChildren: CFBChildren,
        into flatEntries: inout [FlatEntry]
    ) throws(OfficeError) {
        flatEntries.append(
            FlatEntry(
                name: "Root Entry",
                objectType: 0x05,
                colorFlag: 0x01,
                leftSiblingID: noStream,
                rightSiblingID: noStream,
                childID: noStream,
                startingSector: endOfChain,
                streamSize: 0,
                payload: Data()
            )
        )
        let rootChildID = try appendSiblingSubtree(children: rootChildren, into: &flatEntries)
        flatEntries[0].childID = rootChildID
    }

    private static func validateCFBEntryName(_ name: String) throws(OfficeError) {
        let units = Array(name.utf16)
        guard units.count >= 1, units.count <= 31 else {
            throw .damaged("CFB entry name '\(name)' must be 1...31 UTF-16 code units")
        }
        for unit in units {
            if unit == 0x0000 || unit == 0x002F || unit == 0x005C || unit == 0x003A || unit == 0x0021 {
                throw .damaged("CFB entry name '\(name)' contains prohibited [MS-CFB] character")
            }
        }
    }

    private static func appendSiblingSubtree(
        children: CFBChildren,
        into flatEntries: inout [FlatEntry]
    ) throws(OfficeError) -> UInt32 {
        guard !children.isEmpty else { return noStream }

        let sorted = children.ordered

        var indices: [Int] = []
        indices.reserveCapacity(sorted.count)

        for node in sorted {
            try validateCFBEntryName(node.name)
            let newIndex = flatEntries.count
            indices.append(newIndex)
            switch node {
            case let .storage(name, _):
                flatEntries.append(
                    FlatEntry(
                        name: name,
                        objectType: 0x01,
                        colorFlag: 0x01,
                        leftSiblingID: noStream,
                        rightSiblingID: noStream,
                        childID: noStream,
                        startingSector: 0,
                        streamSize: 0,
                        payload: Data()
                    )
                )
            case let .stream(name, data):
                flatEntries.append(
                    FlatEntry(
                        name: name,
                        objectType: 0x02,
                        colorFlag: 0x01,
                        leftSiblingID: noStream,
                        rightSiblingID: noStream,
                        childID: noStream,
                        startingSector: endOfChain,
                        streamSize: UInt64(data.count),
                        payload: data
                    )
                )
            }
        }

        for (offset, node) in sorted.enumerated() {
            if case let .storage(_, subChildren) = node {
                let childRoot = try appendSiblingSubtree(children: subChildren, into: &flatEntries)
                flatEntries[indices[offset]].childID = childRoot
            }
        }

        let maxDepth = Int.bitWidth - 1 - sorted.count.leadingZeroBitCount
        return wireBalancedRedBlackTree(
            entryIndices: indices,
            low: 0,
            high: sorted.count - 1,
            depth: 0,
            maxDepth: maxDepth,
            flatEntries: &flatEntries
        )
    }

    private static func wireBalancedRedBlackTree(
        entryIndices: [Int],
        low: Int,
        high: Int,
        depth: Int,
        maxDepth: Int,
        flatEntries: inout [FlatEntry]
    ) -> UInt32 {
        guard low <= high else { return noStream }
        let mid = low + (high - low) / 2
        let flatIdx = entryIndices[mid]

        flatEntries[flatIdx].colorFlag = (depth == maxDepth && maxDepth > 0) ? 0x00 : 0x01
        flatEntries[flatIdx].leftSiblingID = wireBalancedRedBlackTree(
            entryIndices: entryIndices,
            low: low,
            high: mid - 1,
            depth: depth + 1,
            maxDepth: maxDepth,
            flatEntries: &flatEntries
        )
        flatEntries[flatIdx].rightSiblingID = wireBalancedRedBlackTree(
            entryIndices: entryIndices,
            low: mid + 1,
            high: high,
            depth: depth + 1,
            maxDepth: maxDepth,
            flatEntries: &flatEntries
        )
        return UInt32(flatIdx)
    }

    private static func assembleV3Archive(
        maxArchiveSize: Int,
        flatEntries: inout [FlatEntry],
        miniStream: Data,
        miniFAT: [UInt32],
        regularPayloads: [(entryIndex: Int, bytes: Data)]
    ) throws(OfficeError) -> Data {
        let layout = computeV3Layout(
            flatEntries: &flatEntries,
            miniStreamByteCount: miniStream.count,
            miniFATCount: miniFAT.count,
            regularPayloads: regularPayloads
        )
        let (sectorBytes, mulOv) = layout.totalSectors.multipliedReportingOverflow(by: v3SectorSize)
        let (totalBytes, addOv) = headerSize.addingReportingOverflow(sectorBytes)
        guard !mulOv, !addOv, UInt64(totalBytes) < 0x8000_0000 else {
            throw .damaged("CFB v3 container size exceeds 2 GiB format limit")
        }
        guard totalBytes <= maxArchiveSize else { throw .limitExceeded("CFB archive exceeds the configured size limit") }
        let fat = buildV3FAT(layout: layout)
        let firstDIFATSector = layout.numDIFATSectors > 0 ? UInt32(layout.difatStartSector) : endOfChain
        var output = Data(repeating: 0, count: totalBytes)

        writeV3Header(
            into: &output,
            numFATSectors: UInt32(layout.numFATSectors),
            firstDirSector: layout.firstDirSector,
            firstMiniFATSector: layout.firstMiniFATSector,
            numMiniFATSectors: UInt32(layout.numMiniFATSectors),
            firstDIFATSector: firstDIFATSector,
            numDIFATSectors: UInt32(layout.numDIFATSectors),
            fatStartSector: UInt32(layout.fatStartSector)
        )
        writeDirectorySectors(flatEntries: flatEntries, numDirSectors: layout.numDirSectors, into: &output)
        writeV3StreamAndTableSectors(
            into: &output,
            layout: layout,
            miniStream: miniStream,
            miniFAT: miniFAT,
            fat: fat
        )
        return output
    }

    private static func computeV3Layout(
        flatEntries: inout [FlatEntry],
        miniStreamByteCount: Int,
        miniFATCount: Int,
        regularPayloads: [(entryIndex: Int, bytes: Data)]
    ) -> V3Layout {
        let numDirSectors = max(1, (flatEntries.count + 3) / 4)
        let numMiniStreamSectors = (miniStreamByteCount + v3SectorSize - 1) / v3SectorSize
        let numMiniFATSectors = (miniFATCount + 127) / 128

        var nextSector = 0
        let firstDirSector = UInt32(nextSector)
        nextSector += numDirSectors

        let firstMiniStreamSector: UInt32
        if numMiniStreamSectors > 0 {
            firstMiniStreamSector = UInt32(nextSector)
            flatEntries[0].startingSector = firstMiniStreamSector
            flatEntries[0].streamSize = UInt64(miniStreamByteCount)
            nextSector += numMiniStreamSectors
        } else {
            firstMiniStreamSector = endOfChain
            flatEntries[0].startingSector = endOfChain
            flatEntries[0].streamSize = 0
        }

        let firstMiniFATSector: UInt32
        if numMiniFATSectors > 0 {
            firstMiniFATSector = UInt32(nextSector)
            nextSector += numMiniFATSectors
        } else {
            firstMiniFATSector = endOfChain
        }

        var regularPlacements: [RegularPlacement] = []
        for item in regularPayloads {
            let count = (item.bytes.count + v3SectorSize - 1) / v3SectorSize
            flatEntries[item.entryIndex].startingSector = UInt32(nextSector)
            regularPlacements.append(
                RegularPlacement(startSector: nextSector, sectorCount: count, bytes: item.bytes)
            )
            nextSector += count
        }

        let payloadSectors = nextSector
        var numFATSectors = 1
        var numDIFATSectors = 0
        while true {
            let totalSectors = payloadSectors + numFATSectors + numDIFATSectors
            let neededFAT = max(1, (totalSectors + 127) / 128)
            let neededDIFAT = neededFAT > headerDIFATCount
                ? ((neededFAT - headerDIFATCount) + 126) / 127
                : 0
            if neededFAT == numFATSectors, neededDIFAT == numDIFATSectors {
                break
            }
            numFATSectors = neededFAT
            numDIFATSectors = neededDIFAT
        }

        let fatStartSector = payloadSectors
        let difatStartSector = fatStartSector + numFATSectors
        return V3Layout(
            numDirSectors: numDirSectors,
            firstDirSector: firstDirSector,
            numMiniStreamSectors: numMiniStreamSectors,
            firstMiniStreamSector: firstMiniStreamSector,
            numMiniFATSectors: numMiniFATSectors,
            firstMiniFATSector: firstMiniFATSector,
            regularPlacements: regularPlacements,
            fatStartSector: fatStartSector,
            numFATSectors: numFATSectors,
            difatStartSector: difatStartSector,
            numDIFATSectors: numDIFATSectors,
            totalSectors: difatStartSector + numDIFATSectors
        )
    }

    private static func buildV3FAT(layout: V3Layout) -> [UInt32] {
        var fat = [UInt32](repeating: freeSect, count: layout.numFATSectors * 128)
        chainRange(start: Int(layout.firstDirSector), count: layout.numDirSectors, in: &fat)
        if layout.numMiniStreamSectors > 0 {
            chainRange(start: Int(layout.firstMiniStreamSector), count: layout.numMiniStreamSectors, in: &fat)
        }
        if layout.numMiniFATSectors > 0 {
            chainRange(start: Int(layout.firstMiniFATSector), count: layout.numMiniFATSectors, in: &fat)
        }
        for placement in layout.regularPlacements {
            chainRange(start: placement.startSector, count: placement.sectorCount, in: &fat)
        }
        for idx in 0..<layout.numFATSectors {
            fat[layout.fatStartSector + idx] = fatSect
        }
        for idx in 0..<layout.numDIFATSectors {
            fat[layout.difatStartSector + idx] = difSect
        }
        return fat
    }

    private static func writeV3StreamAndTableSectors(
        into output: inout Data,
        layout: V3Layout,
        miniStream: Data,
        miniFAT: [UInt32],
        fat: [UInt32]
    ) {
        if layout.numMiniStreamSectors > 0 {
            let offset = headerSize + Int(layout.firstMiniStreamSector) * v3SectorSize
            output.replaceSubrange(offset..<(offset + miniStream.count), with: miniStream)
        }
        if layout.numMiniFATSectors > 0 {
            var paddedMiniFAT = miniFAT
            while paddedMiniFAT.count < layout.numMiniFATSectors * 128 {
                paddedMiniFAT.append(freeSect)
            }
            let base = headerSize + Int(layout.firstMiniFATSector) * v3SectorSize
            for (idx, val) in paddedMiniFAT.enumerated() {
                writeUInt32LE(val, into: &output, at: base + idx * 4)
            }
        }
        for placement in layout.regularPlacements {
            let offset = headerSize + placement.startSector * v3SectorSize
            output.replaceSubrange(offset..<(offset + placement.bytes.count), with: placement.bytes)
        }

        let fatBase = headerSize + layout.fatStartSector * v3SectorSize
        for (idx, val) in fat.enumerated() {
            writeUInt32LE(val, into: &output, at: fatBase + idx * 4)
        }

        if layout.numDIFATSectors > 0 {
            writeDIFATSectors(
                into: &output,
                difatStartSector: layout.difatStartSector,
                numDIFATSectors: layout.numDIFATSectors,
                fatStartSector: layout.fatStartSector,
                numFATSectors: layout.numFATSectors
            )
        }
    }

    private static func chainRange(start: Int, count: Int, in fat: inout [UInt32]) {
        guard count > 0 else { return }
        for step in 0..<(count - 1) {
            fat[start + step] = UInt32(start + step + 1)
        }
        fat[start + count - 1] = endOfChain
    }

    private static func writeV3Header(
        into output: inout Data,
        numFATSectors: UInt32,
        firstDirSector: UInt32,
        firstMiniFATSector: UInt32,
        numMiniFATSectors: UInt32,
        firstDIFATSector: UInt32,
        numDIFATSectors: UInt32,
        fatStartSector: UInt32
    ) {
        output.replaceSubrange(0..<signature.count, with: signature)
        writeUInt16LE(0x003E, into: &output, at: 0x18)
        writeUInt16LE(0x0003, into: &output, at: 0x1A)
        writeUInt16LE(0xFFFE, into: &output, at: 0x1C)
        writeUInt16LE(0x0009, into: &output, at: 0x1E)
        writeUInt16LE(0x0006, into: &output, at: 0x20)
        writeUInt32LE(0, into: &output, at: 0x28)
        writeUInt32LE(numFATSectors, into: &output, at: 0x2C)
        writeUInt32LE(firstDirSector, into: &output, at: 0x30)
        writeUInt32LE(0, into: &output, at: 0x34)
        writeUInt32LE(UInt32(standardMiniCutoff), into: &output, at: 0x38)
        writeUInt32LE(firstMiniFATSector, into: &output, at: 0x3C)
        writeUInt32LE(numMiniFATSectors, into: &output, at: 0x40)
        writeUInt32LE(firstDIFATSector, into: &output, at: 0x44)
        writeUInt32LE(numDIFATSectors, into: &output, at: 0x48)

        let headerCount = min(Int(numFATSectors), headerDIFATCount)
        for slot in 0..<headerDIFATCount {
            let value = slot < headerCount ? (fatStartSector + UInt32(slot)) : freeSect
            writeUInt32LE(value, into: &output, at: 0x4C + slot * 4)
        }
    }

    private static func writeDirectorySectors(
        flatEntries: [FlatEntry],
        numDirSectors: Int,
        into output: inout Data
    ) {
        let totalSlots = numDirSectors * 4
        for slot in 0..<totalSlots {
            let entryBase = headerSize + slot * dirEntrySize
            if slot < flatEntries.count {
                let entry = flatEntries[slot]
                let units = Array(entry.name.utf16)
                for (idx, codeUnit) in units.enumerated() {
                    writeUInt16LE(codeUnit, into: &output, at: entryBase + idx * 2)
                }
                let nameBytes = UInt16((units.count + 1) * 2)
                writeUInt16LE(nameBytes, into: &output, at: entryBase + 0x40)
                output[entryBase + 0x42] = entry.objectType
                output[entryBase + 0x43] = entry.colorFlag
                writeUInt32LE(entry.leftSiblingID, into: &output, at: entryBase + 0x44)
                writeUInt32LE(entry.rightSiblingID, into: &output, at: entryBase + 0x48)
                writeUInt32LE(entry.childID, into: &output, at: entryBase + 0x4C)
                writeUInt32LE(entry.startingSector, into: &output, at: entryBase + 0x74)
                writeUInt64LE(entry.streamSize, into: &output, at: entryBase + 0x78)
            } else {
                writeUInt32LE(noStream, into: &output, at: entryBase + 0x44)
                writeUInt32LE(noStream, into: &output, at: entryBase + 0x48)
                writeUInt32LE(noStream, into: &output, at: entryBase + 0x4C)
            }
        }
    }

    private static func writeDIFATSectors(
        into output: inout Data,
        difatStartSector: Int,
        numDIFATSectors: Int,
        fatStartSector: Int,
        numFATSectors: Int
    ) {
        var nextFATIndex = headerDIFATCount
        for difIdx in 0..<numDIFATSectors {
            let sectorBase = headerSize + (difatStartSector + difIdx) * v3SectorSize
            for slot in 0..<127 {
                let value: UInt32
                if nextFATIndex < numFATSectors {
                    value = UInt32(fatStartSector + nextFATIndex)
                    nextFATIndex += 1
                } else {
                    value = freeSect
                }
                writeUInt32LE(value, into: &output, at: sectorBase + slot * 4)
            }
            let nextDIFAT = (difIdx + 1 < numDIFATSectors)
                ? UInt32(difatStartSector + difIdx + 1)
                : endOfChain
            writeUInt32LE(nextDIFAT, into: &output, at: sectorBase + 127 * 4)
        }
    }
}

private func writeUInt16LE(_ value: UInt16, into data: inout Data, at offset: Int) {
    data[offset] = UInt8(value & 0xFF)
    data[offset + 1] = UInt8((value >> 8) & 0xFF)
}

private func writeUInt32LE(_ value: UInt32, into data: inout Data, at offset: Int) {
    data[offset] = UInt8(value & 0xFF)
    data[offset + 1] = UInt8((value >> 8) & 0xFF)
    data[offset + 2] = UInt8((value >> 16) & 0xFF)
    data[offset + 3] = UInt8((value >> 24) & 0xFF)
}

private func writeUInt64LE(_ value: UInt64, into data: inout Data, at offset: Int) {
    writeUInt32LE(UInt32(value & 0xFFFF_FFFF), into: &data, at: offset)
    writeUInt32LE(UInt32((value >> 32) & 0xFFFF_FFFF), into: &data, at: offset + 4)
}
