import Foundation

public struct CFBContainer: Sendable, Equatable {
    public static let signature: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]

    private static let maxRegSect: UInt32 = 0xFFFF_FFFA
    private static let difSect: UInt32 = 0xFFFF_FFFC
    private static let fatSect: UInt32 = 0xFFFF_FFFD
    private static let endOfChain: UInt32 = 0xFFFF_FFFE
    private static let freeSect: UInt32 = 0xFFFF_FFFF
    private static let noStream: UInt32 = 0xFFFF_FFFF

    private static let headerSize = 512
    private static let v3SectorSize = 512
    private static let miniSectorSize = 64
    private static let standardMiniCutoff = 4_096
    private static let headerDIFATCount = 109
    private static let dirEntrySize = 128

    private var rootChildren: [CFBNode]

    // MARK: - Lifecycle

    public init() {
        self.rootChildren = []
    }

    public init(data: Data, limits: SecurityLimits = .standard) throws(OfficeError) {
        guard data.count <= limits.maxArchiveSize else {
            throw .securityLimitExceeded(
                "CFB archive size (\(data.count) bytes) exceeds limit of \(limits.maxArchiveSize) bytes"
            )
        }
        do {
            self.rootChildren = try data.withUnsafeBytes { buffer in
                try Self.parseContainer(buffer: buffer, limits: limits)
            }
        } catch let officeError as OfficeError {
            throw officeError
        } catch {
            throw .ioError(error.localizedDescription)
        }
    }

    public static func hasCFBSignature(_ data: Data) -> Bool {
        guard data.count >= signature.count else { return false }
        return data.withUnsafeBytes { buffer in
            for idx in 0..<signature.count where buffer[idx] != signature[idx] {
                return false
            }
            return true
        }
    }

    // MARK: - Public Query & Mutation API

    public var rootEntryNames: [String] {
        rootChildren.map(\.name)
    }

    public var allStreamPaths: [String] {
        var paths: [String] = []
        Self.collectStreamPaths(nodes: rootChildren, prefix: "", into: &paths)
        return paths
    }

    public func streamData(atPath path: String) -> Data? {
        let components = Self.splitPath(path)
        guard !components.isEmpty else { return nil }

        var currentLevel = rootChildren
        for (idx, part) in components.enumerated() {
            guard let matchIdx = Self.findNodeIndex(named: part, in: currentLevel) else {
                return nil
            }
            let node = currentLevel[matchIdx]
            let isLeaf = idx == components.count - 1
            switch node {
            case let .stream(_, streamBytes):
                return isLeaf ? streamBytes : nil
            case let .storage(_, children):
                if isLeaf { return nil }
                currentLevel = children
            }
        }
        return nil
    }

    public mutating func setStream(_ data: Data, atPath path: String) {
        let components = Self.splitPath(path)
        guard !components.isEmpty else { return }
        Self.insertStream(data: data, components: components[...], into: &rootChildren)
    }

    public mutating func removeStream(atPath path: String) {
        let components = Self.splitPath(path)
        guard !components.isEmpty else { return }
        _ = Self.deleteStream(components: components[...], from: &rootChildren)
    }

    // MARK: - Deterministic v3 Serializer

    public func serialize() throws(OfficeError) -> Data {
        var flatEntries: [FlatEntry] = []
        try Self.buildFlatDirectory(rootChildren: rootChildren, into: &flatEntries)

        var miniStream = Data()
        var miniFAT: [UInt32] = []
        var regularPayloads: [(entryIndex: Int, bytes: Data)] = []

        for idx in 1..<flatEntries.count {
            guard flatEntries[idx].objectType == 0x02 else { continue }
            let payload = flatEntries[idx].payload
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

        return Self.assembleV3Archive(
            flatEntries: &flatEntries,
            miniStream: miniStream,
            miniFAT: miniFAT,
            regularPayloads: regularPayloads
        )
    }
}

// MARK: - Internal Tree Model & [MS-CFB] §2.6.4 Ordering

private enum CFBNode: Sendable, Equatable {
    case storage(name: String, children: [CFBNode])
    case stream(name: String, data: Data)

    var name: String {
        switch self {
        case let .storage(name, _), let .stream(name, _):
            return name
        }
    }
}

extension CFBContainer {
    private static func compareCFBNames(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let lhsUnits = Array(lhs.utf16)
        let rhsUnits = Array(rhs.utf16)
        if lhsUnits.count != rhsUnits.count {
            return lhsUnits.count < rhsUnits.count ? .orderedAscending : .orderedDescending
        }
        for idx in 0..<lhsUnits.count {
            let upperLeft = uppercaseUTF16Unit(lhsUnits[idx])
            let upperRight = uppercaseUTF16Unit(rhsUnits[idx])
            if upperLeft != upperRight {
                return upperLeft < upperRight ? .orderedAscending : .orderedDescending
            }
        }
        return .orderedSame
    }

    private static func cfbNamesEqual(_ lhs: String, _ rhs: String) -> Bool {
        compareCFBNames(lhs, rhs) == .orderedSame
    }

    private static func uppercaseUTF16Unit(_ unit: UInt16) -> UInt16 {
        if unit >= 0x0061, unit <= 0x007A {
            return unit - 0x0020
        }
        if unit >= 0x0080, let scalar = Unicode.Scalar(unit) {
            let upper = String(scalar).uppercased()
            let units = Array(upper.utf16)
            if units.count == 1 {
                return units[0]
            }
        }
        return unit
    }

    private static func splitPath(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    private static func findNodeIndex(named target: String, in nodes: [CFBNode]) -> Int? {
        nodes.firstIndex { cfbNamesEqual($0.name, target) }
    }

    private static func sortNodes(_ nodes: inout [CFBNode]) {
        nodes.sort { compareCFBNames($0.name, $1.name) == .orderedAscending }
    }

    private static func collectStreamPaths(nodes: [CFBNode], prefix: String, into output: inout [String]) {
        for node in nodes {
            let fullPath = prefix.isEmpty ? node.name : "\(prefix)/\(node.name)"
            switch node {
            case .stream:
                output.append(fullPath)
            case let .storage(_, children):
                collectStreamPaths(nodes: children, prefix: fullPath, into: &output)
            }
        }
    }

    private static func insertStream(
        data: Data,
        components: ArraySlice<String>,
        into nodes: inout [CFBNode]
    ) {
        guard let head = components.first else { return }
        let tail = components.dropFirst()

        if tail.isEmpty {
            if let existing = findNodeIndex(named: head, in: nodes) {
                let preservedName = nodes[existing].name
                nodes[existing] = .stream(name: preservedName, data: data)
            } else {
                nodes.append(.stream(name: head, data: data))
                sortNodes(&nodes)
            }
            return
        }

        if let existing = findNodeIndex(named: head, in: nodes) {
            let preservedName = nodes[existing].name
            var subChildren: [CFBNode]
            if case let .storage(_, current) = nodes[existing] {
                subChildren = current
            } else {
                subChildren = []
            }
            insertStream(data: data, components: tail, into: &subChildren)
            nodes[existing] = .storage(name: preservedName, children: subChildren)
        } else {
            var subChildren: [CFBNode] = []
            insertStream(data: data, components: tail, into: &subChildren)
            nodes.append(.storage(name: head, children: subChildren))
            sortNodes(&nodes)
        }
    }

    private static func deleteStream(
        components: ArraySlice<String>,
        from nodes: inout [CFBNode]
    ) -> Bool {
        guard let head = components.first,
              let matchIdx = findNodeIndex(named: head, in: nodes) else {
            return false
        }
        let tail = components.dropFirst()
        if tail.isEmpty {
            if case .stream = nodes[matchIdx] {
                nodes.remove(at: matchIdx)
                return true
            }
            return false
        }
        if case let .storage(storageName, currentChildren) = nodes[matchIdx] {
            var mutableChildren = currentChildren
            let removed = deleteStream(components: tail, from: &mutableChildren)
            if removed {
                nodes[matchIdx] = .storage(name: storageName, children: mutableChildren)
            }
            return removed
        }
        return false
    }
}

// MARK: - Binary Reader Implementation

extension CFBContainer {
    private struct ParsedHeader {
        let majorVersion: UInt16
        let sectorSize: Int
        let miniSectorSize: Int
        let totalSectorsInFile: Int
        let numDirSectors: UInt32
        let numFATSectors: UInt32
        let firstDirSector: UInt32
        let miniStreamCutoff: UInt32
        let firstMiniFATSector: UInt32
        let numMiniFATSectors: UInt32
        let firstDIFATSector: UInt32
        let numDIFATSectors: UInt32
    }

    private struct RawDirectoryEntry {
        let name: String
        let objectType: UInt8
        let leftSiblingID: UInt32
        let rightSiblingID: UInt32
        let childID: UInt32
        let startingSector: UInt32
        let streamSize: UInt64
    }

    private struct ParseContext {
        let buffer: UnsafeRawBufferPointer
        let header: ParsedHeader
        let fat: [UInt32]
        let miniFAT: [UInt32]
        let miniStream: Data
        let entries: [RawDirectoryEntry]
        let limits: SecurityLimits
        var visitedEntryIDs: Set<UInt32> = [0]
        var activeEntryCount: Int = 0
        var totalUncompressedBytes: Int = 0
    }

    private static func parseContainer(
        buffer: UnsafeRawBufferPointer,
        limits: SecurityLimits
    ) throws(OfficeError) -> [CFBNode] {
        let header = try parseHeader(buffer: buffer)
        let fatSectorIDs = try readDIFAT(buffer: buffer, header: header)
        let fat = try buildFAT(buffer: buffer, header: header, fatSectorIDs: fatSectorIDs)
        let rawEntries = try readDirectoryEntries(buffer: buffer, header: header, fat: fat)

        guard let rootEntry = rawEntries.first, rootEntry.objectType == 0x05 else {
            throw .invalidArchive("Missing or invalid CFB Root Storage entry at index 0")
        }

        let miniFAT = try readMiniFAT(buffer: buffer, header: header, fat: fat)
        let miniStream: Data
        if rootEntry.streamSize > 0,
           rootEntry.startingSector != endOfChain,
           rootEntry.startingSector != freeSect {
            guard rootEntry.streamSize <= UInt64(limits.maxTotalUncompressedSize) else {
                throw .securityLimitExceeded("CFB MiniStream exceeds maximum total uncompressed size")
            }
            miniStream = try readRegularStream(
                buffer: buffer,
                header: header,
                fat: fat,
                startSector: rootEntry.startingSector,
                byteCount: Int(rootEntry.streamSize)
            )
        } else {
            miniStream = Data()
        }

        var context = ParseContext(
            buffer: buffer,
            header: header,
            fat: fat,
            miniFAT: miniFAT,
            miniStream: miniStream,
            entries: rawEntries,
            limits: limits
        )
        return try readStorageChildren(rootChildID: rootEntry.childID, context: &context)
    }

    private static func parseHeader(buffer: UnsafeRawBufferPointer) throws(OfficeError) -> ParsedHeader {
        guard buffer.count >= headerSize else {
            throw .invalidArchive("Truncated CFB header (\(buffer.count) bytes)")
        }
        for idx in 0..<signature.count where buffer[idx] != signature[idx] {
            throw .invalidArchive("Invalid CFB header signature")
        }

        let majorVersion = readUInt16LE(buffer, at: 0x1A)
        let byteOrder = readUInt16LE(buffer, at: 0x1C)
        let sectorShift = readUInt16LE(buffer, at: 0x1E)
        let miniSectorShift = readUInt16LE(buffer, at: 0x20)

        guard byteOrder == 0xFFFE else {
            throw .invalidArchive("Unsupported CFB byte order 0x\(String(byteOrder, radix: 16))")
        }
        guard (majorVersion == 3 && sectorShift == 9) || (majorVersion == 4 && sectorShift == 12) else {
            throw .invalidArchive("Invalid CFB version \(majorVersion) / sectorShift \(sectorShift)")
        }
        guard miniSectorShift == 6 else {
            throw .invalidArchive("Unsupported CFB miniSectorShift \(miniSectorShift)")
        }

        let sectorSize = 1 << Int(sectorShift)
        guard buffer.count >= sectorSize else {
            throw .invalidArchive("CFB file smaller than first sector offset (\(sectorSize) bytes)")
        }

        let miniCutoff = readUInt32LE(buffer, at: 0x38)
        guard miniCutoff == UInt32(standardMiniCutoff) else {
            throw .invalidArchive("Invalid CFB miniStreamCutoffSize \(miniCutoff)")
        }

        return ParsedHeader(
            majorVersion: majorVersion,
            sectorSize: sectorSize,
            miniSectorSize: 1 << Int(miniSectorShift),
            totalSectorsInFile: (buffer.count - sectorSize) / sectorSize,
            numDirSectors: readUInt32LE(buffer, at: 0x28),
            numFATSectors: readUInt32LE(buffer, at: 0x2C),
            firstDirSector: readUInt32LE(buffer, at: 0x30),
            miniStreamCutoff: miniCutoff,
            firstMiniFATSector: readUInt32LE(buffer, at: 0x3C),
            numMiniFATSectors: readUInt32LE(buffer, at: 0x40),
            firstDIFATSector: readUInt32LE(buffer, at: 0x44),
            numDIFATSectors: readUInt32LE(buffer, at: 0x48)
        )
    }

    private static func readDIFAT(
        buffer: UnsafeRawBufferPointer,
        header: ParsedHeader
    ) throws(OfficeError) -> [UInt32] {
        let declaredFATCount = Int(header.numFATSectors)
        guard declaredFATCount > 0, declaredFATCount <= header.totalSectorsInFile else {
            throw .invalidArchive("Invalid CFB FAT sector count \(header.numFATSectors)")
        }

        var fatSectors: [UInt32] = []
        fatSectors.reserveCapacity(declaredFATCount)

        for slot in 0..<headerDIFATCount {
            let entry = readUInt32LE(buffer, at: 0x4C + slot * 4)
            if entry != freeSect, entry != endOfChain {
                fatSectors.append(entry)
            }
        }

        if header.numDIFATSectors > 0,
           header.firstDIFATSector != endOfChain,
           header.firstDIFATSector != freeSect {
            let maxChainSteps = Int(header.numDIFATSectors)
            guard maxChainSteps <= header.totalSectorsInFile else {
                throw .invalidArchive("CFB DIFAT sector count exceeds file size")
            }

            let slotsPerDIFAT = (header.sectorSize / 4) - 1
            var currentDIFAT = header.firstDIFATSector
            var visitedDIFAT = Set<UInt32>()
            var steps = 0

            while currentDIFAT != endOfChain, currentDIFAT != freeSect {
                guard steps < maxChainSteps, visitedDIFAT.insert(currentDIFAT).inserted else {
                    throw .invalidArchive("Cyclic or oversized DIFAT chain in CFB archive")
                }
                let sectorBase = try sectorByteOffset(sectorID: currentDIFAT, header: header, fileSize: buffer.count)
                for slot in 0..<slotsPerDIFAT where fatSectors.count < declaredFATCount {
                    let entry = readUInt32LE(buffer, at: sectorBase + slot * 4)
                    if entry != freeSect, entry != endOfChain {
                        fatSectors.append(entry)
                    }
                }
                currentDIFAT = readUInt32LE(buffer, at: sectorBase + slotsPerDIFAT * 4)
                steps += 1
            }
        }

        if fatSectors.count > declaredFATCount {
            fatSectors.removeSubrange(declaredFATCount..<fatSectors.count)
        }
        guard fatSectors.count == declaredFATCount else {
            throw .invalidArchive("CFB DIFAT lists \(fatSectors.count) FAT sectors, expected \(declaredFATCount)")
        }
        return fatSectors
    }

    private static func buildFAT(
        buffer: UnsafeRawBufferPointer,
        header: ParsedHeader,
        fatSectorIDs: [UInt32]
    ) throws(OfficeError) -> [UInt32] {
        let entriesPerSector = header.sectorSize / 4
        var fat: [UInt32] = []
        fat.reserveCapacity(fatSectorIDs.count * entriesPerSector)

        for sectorID in fatSectorIDs {
            let base = try sectorByteOffset(sectorID: sectorID, header: header, fileSize: buffer.count)
            for idx in 0..<entriesPerSector {
                fat.append(readUInt32LE(buffer, at: base + idx * 4))
            }
        }
        return fat
    }

    private static func readMiniFAT(
        buffer: UnsafeRawBufferPointer,
        header: ParsedHeader,
        fat: [UInt32]
    ) throws(OfficeError) -> [UInt32] {
        guard header.numMiniFATSectors > 0,
              header.firstMiniFATSector != endOfChain,
              header.firstMiniFATSector != freeSect else {
            return []
        }

        let maxSteps = Int(header.numMiniFATSectors)
        guard maxSteps <= header.totalSectorsInFile else {
            throw .invalidArchive("CFB MiniFAT sector count exceeds file size")
        }

        let chain = try collectFATChain(
            startSector: header.firstMiniFATSector,
            fat: fat,
            totalSectors: header.totalSectorsInFile,
            maxSteps: maxSteps
        )
        let entriesPerSector = header.sectorSize / 4
        var miniFAT: [UInt32] = []
        miniFAT.reserveCapacity(chain.count * entriesPerSector)

        for sectorID in chain {
            let base = try sectorByteOffset(sectorID: sectorID, header: header, fileSize: buffer.count)
            for idx in 0..<entriesPerSector {
                miniFAT.append(readUInt32LE(buffer, at: base + idx * 4))
            }
        }
        return miniFAT
    }

    private static func readDirectoryEntries(
        buffer: UnsafeRawBufferPointer,
        header: ParsedHeader,
        fat: [UInt32]
    ) throws(OfficeError) -> [RawDirectoryEntry] {
        let maxDirSteps: Int
        if header.majorVersion == 4, header.numDirSectors > 0 {
            guard Int(header.numDirSectors) <= header.totalSectorsInFile else {
                throw .invalidArchive("CFB v4 directory sector count exceeds file size")
            }
            maxDirSteps = Int(header.numDirSectors)
        } else {
            maxDirSteps = header.totalSectorsInFile
        }

        let dirSectors = try collectFATChain(
            startSector: header.firstDirSector,
            fat: fat,
            totalSectors: header.totalSectorsInFile,
            maxSteps: maxDirSteps
        )
        guard !dirSectors.isEmpty else {
            throw .invalidArchive("CFB archive contains no directory sectors")
        }

        let entriesPerSector = header.sectorSize / dirEntrySize
        var entries: [RawDirectoryEntry] = []
        entries.reserveCapacity(dirSectors.count * entriesPerSector)

        for sectorID in dirSectors {
            let sectorBase = try sectorByteOffset(sectorID: sectorID, header: header, fileSize: buffer.count)
            for slot in 0..<entriesPerSector {
                let entryOffset = sectorBase + slot * dirEntrySize
                entries.append(try parseSingleDirectoryEntry(buffer: buffer, offset: entryOffset, header: header))
            }
        }
        return entries
    }

    private static func parseSingleDirectoryEntry(
        buffer: UnsafeRawBufferPointer,
        offset: Int,
        header: ParsedHeader
    ) throws(OfficeError) -> RawDirectoryEntry {
        let objectType = buffer[offset + 0x42]
        guard objectType == 0x00 || objectType == 0x01 || objectType == 0x02 || objectType == 0x05 else {
            throw .invalidArchive("Invalid CFB directory object type 0x\(String(objectType, radix: 16))")
        }

        let nameByteLen = Int(readUInt16LE(buffer, at: offset + 0x40))
        var entryName = ""
        if objectType != 0x00 {
            guard nameByteLen >= 2, nameByteLen <= 64, nameByteLen.isMultiple(of: 2) else {
                throw .invalidArchive("Invalid CFB directory entry name length \(nameByteLen)")
            }
            let unitCount = (nameByteLen / 2) - 1
            var utf16Units: [UInt16] = []
            utf16Units.reserveCapacity(unitCount)
            for idx in 0..<unitCount {
                let codeUnit = readUInt16LE(buffer, at: offset + idx * 2)
                if codeUnit == 0 { break }
                utf16Units.append(codeUnit)
            }
            entryName = String(decoding: utf16Units, as: UTF16.self)
        }

        let rawSize = readUInt64LE(buffer, at: offset + 0x78)
        let maskedSize = header.majorVersion == 3 ? (rawSize & 0x0000_0000_FFFF_FFFF) : rawSize

        return RawDirectoryEntry(
            name: entryName,
            objectType: objectType,
            leftSiblingID: readUInt32LE(buffer, at: offset + 0x44),
            rightSiblingID: readUInt32LE(buffer, at: offset + 0x48),
            childID: readUInt32LE(buffer, at: offset + 0x4C),
            startingSector: readUInt32LE(buffer, at: offset + 0x74),
            streamSize: maskedSize
        )
    }

    private static func readStorageChildren(
        rootChildID: UInt32,
        context: inout ParseContext
    ) throws(OfficeError) -> [CFBNode] {
        guard rootChildID != noStream else { return [] }

        var siblingIDs: [UInt32] = []
        var stack: [UInt32] = [rootChildID]

        while let currentID = stack.popLast() {
            guard currentID != noStream else { continue }
            guard UInt64(currentID) < UInt64(context.entries.count) else {
                throw .invalidArchive("CFB directory entry reference \(currentID) out of bounds")
            }
            guard context.visitedEntryIDs.insert(currentID).inserted else {
                throw .invalidArchive("Cyclic directory entry reference (\(currentID)) in CFB Red-Black tree")
            }

            context.activeEntryCount += 1
            guard context.activeEntryCount <= context.limits.maxEntryCount else {
                throw .securityLimitExceeded(
                    "CFB directory entry count exceeds limit of \(context.limits.maxEntryCount)"
                )
            }

            let raw = context.entries[Int(currentID)]
            guard raw.objectType == 0x01 || raw.objectType == 0x02 else {
                throw .invalidArchive("Unexpected object type \(raw.objectType) inside storage sibling tree")
            }

            siblingIDs.append(currentID)
            if raw.rightSiblingID != noStream {
                stack.append(raw.rightSiblingID)
            }
            if raw.leftSiblingID != noStream {
                stack.append(raw.leftSiblingID)
            }
        }

        var children: [CFBNode] = []
        children.reserveCapacity(siblingIDs.count)

        for entryID in siblingIDs {
            let raw = context.entries[Int(entryID)]
            if raw.objectType == 0x01 {
                let nested = try readStorageChildren(rootChildID: raw.childID, context: &context)
                children.append(.storage(name: raw.name, children: nested))
            } else {
                let streamBytes = try extractEntryStream(raw: raw, context: &context)
                children.append(.stream(name: raw.name, data: streamBytes))
            }
        }

        sortNodes(&children)
        return children
    }

    private static func extractEntryStream(
        raw: RawDirectoryEntry,
        context: inout ParseContext
    ) throws(OfficeError) -> Data {
        guard raw.streamSize <= UInt64(context.limits.maxEntryUncompressedSize) else {
            throw .securityLimitExceeded(
                "CFB stream '\(raw.name)' (\(raw.streamSize) bytes) exceeds entry size limit"
            )
        }
        let byteCount = Int(raw.streamSize)
        guard byteCount > 0 else { return Data() }

        let updatedTotal = context.totalUncompressedBytes + byteCount
        guard updatedTotal <= context.limits.maxTotalUncompressedSize else {
            throw .securityLimitExceeded("CFB total stream size exceeds limit")
        }
        context.totalUncompressedBytes = updatedTotal

        if raw.streamSize < UInt64(context.header.miniStreamCutoff) {
            return try readMiniStreamData(
                miniStream: context.miniStream,
                miniFAT: context.miniFAT,
                startMiniSector: raw.startingSector,
                byteCount: byteCount
            )
        }
        return try readRegularStream(
            buffer: context.buffer,
            header: context.header,
            fat: context.fat,
            startSector: raw.startingSector,
            byteCount: byteCount
        )
    }

    private static func readRegularStream(
        buffer: UnsafeRawBufferPointer,
        header: ParsedHeader,
        fat: [UInt32],
        startSector: UInt32,
        byteCount: Int
    ) throws(OfficeError) -> Data {
        guard byteCount > 0 else { return Data() }
        let requiredSectors = (byteCount + header.sectorSize - 1) / header.sectorSize
        guard requiredSectors <= header.totalSectorsInFile else {
            throw .invalidArchive("CFB stream size exceeds physical file sectors")
        }

        var output = Data(capacity: byteCount)
        var current = startSector
        var remaining = byteCount

        for _ in 0..<requiredSectors {
            guard current <= maxRegSect, Int(current) < fat.count else {
                throw .invalidArchive("Invalid or truncated FAT chain at sector \(current)")
            }
            let base = try sectorByteOffset(sectorID: current, header: header, fileSize: buffer.count)
            let chunk = min(header.sectorSize, remaining)
            let slice = UnsafeRawBufferPointer(rebasing: buffer[base..<(base + chunk)])
            if let ptr = slice.baseAddress {
                output.append(ptr.assumingMemoryBound(to: UInt8.self), count: chunk)
            }
            remaining -= chunk
            current = fat[Int(current)]
        }
        return output
    }

    private static func readMiniStreamData(
        miniStream: Data,
        miniFAT: [UInt32],
        startMiniSector: UInt32,
        byteCount: Int
    ) throws(OfficeError) -> Data {
        guard byteCount > 0 else { return Data() }
        let totalMiniSectors = miniStream.count / miniSectorSize
        let requiredSectors = (byteCount + miniSectorSize - 1) / miniSectorSize
        guard requiredSectors <= totalMiniSectors else {
            throw .invalidArchive("CFB mini-stream slice exceeds Root Entry MiniStream capacity")
        }

        do {
            return try miniStream.withUnsafeBytes { miniBuffer in
                var output = Data(capacity: byteCount)
                var current = startMiniSector
                var remaining = byteCount

                for _ in 0..<requiredSectors {
                    guard current <= maxRegSect,
                          UInt64(current) < UInt64(totalMiniSectors),
                          Int(current) < miniFAT.count else {
                        throw OfficeError.invalidArchive(
                            "Invalid or truncated MiniFAT chain at mini-sector \(current)"
                        )
                    }
                    let base = Int(current) * miniSectorSize
                    let chunk = min(miniSectorSize, remaining)
                    let slice = UnsafeRawBufferPointer(rebasing: miniBuffer[base..<(base + chunk)])
                    if let ptr = slice.baseAddress {
                        output.append(ptr.assumingMemoryBound(to: UInt8.self), count: chunk)
                    }
                    remaining -= chunk
                    current = miniFAT[Int(current)]
                }
                return output
            }
        } catch let officeError as OfficeError {
            throw officeError
        } catch {
            throw .ioError(error.localizedDescription)
        }
    }

    private static func collectFATChain(
        startSector: UInt32,
        fat: [UInt32],
        totalSectors: Int,
        maxSteps: Int
    ) throws(OfficeError) -> [UInt32] {
        guard startSector != endOfChain, startSector != freeSect else { return [] }
        var chain: [UInt32] = []
        var visited = Set<UInt32>()
        var current = startSector

        while current != endOfChain {
            guard current <= maxRegSect,
                  UInt64(current) < UInt64(totalSectors),
                  Int(current) < fat.count else {
                throw .invalidArchive("Out-of-bounds sector \(current) in CFB FAT chain")
            }
            guard chain.count < maxSteps, visited.insert(current).inserted else {
                throw .invalidArchive("Cyclic or oversized FAT chain in CFB archive")
            }
            chain.append(current)
            current = fat[Int(current)]
        }
        return chain
    }

    private static func sectorByteOffset(
        sectorID: UInt32,
        header: ParsedHeader,
        fileSize: Int
    ) throws(OfficeError) -> Int {
        guard sectorID <= maxRegSect else {
            throw .invalidArchive("Invalid regular sector ID 0x\(String(sectorID, radix: 16))")
        }
        let byteOffset64 = (UInt64(sectorID) + 1) * UInt64(header.sectorSize)
        let endOffset64 = byteOffset64 + UInt64(header.sectorSize)
        guard endOffset64 <= UInt64(fileSize), byteOffset64 <= UInt64(Int.max) else {
            throw .invalidArchive("CFB sector \(sectorID) extends past end of file")
        }
        return Int(byteOffset64)
    }
}

// MARK: - Binary Writer Implementation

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

    private static func buildFlatDirectory(
        rootChildren: [CFBNode],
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

    private static func appendSiblingSubtree(
        children: [CFBNode],
        into flatEntries: inout [FlatEntry]
    ) throws(OfficeError) -> UInt32 {
        guard !children.isEmpty else { return noStream }

        var sorted = children
        sortNodes(&sorted)

        var indices: [Int] = []
        indices.reserveCapacity(sorted.count)

        for node in sorted {
            let utf16Count = node.name.utf16.count
            guard utf16Count >= 1, utf16Count <= 31 else {
                throw .invalidArchive("CFB entry name '\(node.name)' must be 1...31 UTF-16 code units")
            }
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
        flatEntries: inout [FlatEntry],
        miniStream: Data,
        miniFAT: [UInt32],
        regularPayloads: [(entryIndex: Int, bytes: Data)]
    ) -> Data {
        let numDirSectors = max(1, (flatEntries.count + 3) / 4)
        let numMiniStreamSectors = (miniStream.count + v3SectorSize - 1) / v3SectorSize
        let numMiniFATSectors = (miniFAT.count + 127) / 128

        var nextSector = 0
        let firstDirSector = UInt32(nextSector)
        nextSector += numDirSectors

        let firstMiniStreamSector: UInt32
        if numMiniStreamSectors > 0 {
            firstMiniStreamSector = UInt32(nextSector)
            flatEntries[0].startingSector = firstMiniStreamSector
            flatEntries[0].streamSize = UInt64(miniStream.count)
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
            let neededDIFAT = neededFAT > headerDIFATCount ? ((neededFAT - headerDIFATCount) + 126) / 127 : 0
            if neededFAT == numFATSectors, neededDIFAT == numDIFATSectors {
                break
            }
            numFATSectors = neededFAT
            numDIFATSectors = neededDIFAT
        }

        let fatStartSector = payloadSectors
        let difatStartSector = fatStartSector + numFATSectors
        let totalSectors = difatStartSector + numDIFATSectors

        var fat = [UInt32](repeating: freeSect, count: numFATSectors * 128)
        chainRange(start: Int(firstDirSector), count: numDirSectors, in: &fat)
        if numMiniStreamSectors > 0 {
            chainRange(start: Int(firstMiniStreamSector), count: numMiniStreamSectors, in: &fat)
        }
        if numMiniFATSectors > 0 {
            chainRange(start: Int(firstMiniFATSector), count: numMiniFATSectors, in: &fat)
        }
        for placement in regularPlacements {
            chainRange(start: placement.startSector, count: placement.sectorCount, in: &fat)
        }
        for idx in 0..<numFATSectors {
            fat[fatStartSector + idx] = fatSect
        }
        for idx in 0..<numDIFATSectors {
            fat[difatStartSector + idx] = difSect
        }

        let firstDIFATSector = numDIFATSectors > 0 ? UInt32(difatStartSector) : endOfChain
        var output = Data(repeating: 0, count: headerSize + totalSectors * v3SectorSize)

        writeV3Header(
            into: &output,
            numFATSectors: UInt32(numFATSectors),
            firstDirSector: firstDirSector,
            firstMiniFATSector: firstMiniFATSector,
            numMiniFATSectors: UInt32(numMiniFATSectors),
            firstDIFATSector: firstDIFATSector,
            numDIFATSectors: UInt32(numDIFATSectors),
            fatStartSector: UInt32(fatStartSector)
        )
        writeDirectorySectors(flatEntries: flatEntries, numDirSectors: numDirSectors, into: &output)

        if numMiniStreamSectors > 0 {
            let offset = headerSize + Int(firstMiniStreamSector) * v3SectorSize
            output.replaceSubrange(offset..<(offset + miniStream.count), with: miniStream)
        }
        if numMiniFATSectors > 0 {
            var paddedMiniFAT = miniFAT
            while paddedMiniFAT.count < numMiniFATSectors * 128 {
                paddedMiniFAT.append(freeSect)
            }
            let base = headerSize + Int(firstMiniFATSector) * v3SectorSize
            for (idx, val) in paddedMiniFAT.enumerated() {
                writeUInt32LE(val, into: &output, at: base + idx * 4)
            }
        }
        for placement in regularPlacements {
            let offset = headerSize + placement.startSector * v3SectorSize
            output.replaceSubrange(offset..<(offset + placement.bytes.count), with: placement.bytes)
        }

        let fatBase = headerSize + fatStartSector * v3SectorSize
        for (idx, val) in fat.enumerated() {
            writeUInt32LE(val, into: &output, at: fatBase + idx * 4)
        }

        if numDIFATSectors > 0 {
            writeDIFATSectors(
                into: &output,
                difatStartSector: difatStartSector,
                numDIFATSectors: numDIFATSectors,
                fatStartSector: fatStartSector,
                numFATSectors: numFATSectors
            )
        }
        return output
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

// MARK: - Unaligned Little-Endian Helpers

private func readUInt16LE(_ buffer: UnsafeRawBufferPointer, at offset: Int) -> UInt16 {
    UInt16(buffer[offset]) | (UInt16(buffer[offset + 1]) << 8)
}

private func readUInt32LE(_ buffer: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
    UInt32(buffer[offset])
        | (UInt32(buffer[offset + 1]) << 8)
        | (UInt32(buffer[offset + 2]) << 16)
        | (UInt32(buffer[offset + 3]) << 24)
}

private func readUInt64LE(_ buffer: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
    let low = UInt64(readUInt32LE(buffer, at: offset))
    let high = UInt64(readUInt32LE(buffer, at: offset + 4))
    return low | (high << 32)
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
