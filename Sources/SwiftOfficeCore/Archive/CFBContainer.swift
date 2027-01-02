import Foundation

package struct CFBContainer: Sendable, Equatable {
    package static let signature: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]

    static let maxRegSect: UInt32 = 0xFFFF_FFFA
    static let difSect: UInt32 = 0xFFFF_FFFC
    static let fatSect: UInt32 = 0xFFFF_FFFD
    static let endOfChain: UInt32 = 0xFFFF_FFFE
    static let freeSect: UInt32 = 0xFFFF_FFFF
    static let noStream: UInt32 = 0xFFFF_FFFF

    static let headerSize = 512
    static let v3SectorSize = 512
    static let miniSectorSize = 64
    static let standardMiniCutoff = 4_096
    static let headerDIFATCount = 109
    static let dirEntrySize = 128

    var rootChildren: CFBChildren

    // MARK: - Lifecycle

    package init() {
        self.rootChildren = [:]
    }

    package init(data: Data, limits: SecurityLimits = .standard) throws(OfficeError) {
        guard limits.maxArchiveSize >= 0,
              limits.maxEntryUncompressedSize >= 0,
              limits.maxTotalUncompressedSize >= 0,
              limits.maxEntryCount >= 0 else {
            throw .limitExceeded("Negative security limits are not allowed")
        }
        guard data.count <= limits.maxArchiveSize else {
            throw .limitExceeded(
                "CFB archive size (\(data.count) bytes) exceeds limit of \(limits.maxArchiveSize) bytes"
            )
        }
        self.rootChildren = try data.withTypedUnsafeBytes { (buffer: UnsafeRawBufferPointer) throws(OfficeError) in
            try Self.parseContainer(Source(prefix: buffer, size: buffer.count, read: nil), limits: limits)
        }
    }

    /// Validate the same directory and allocation chains as a full read, without loading stream payloads.
    static func rootEntryNames(
        prefix: Data, fileSize: Int, limits: SecurityLimits, read: @escaping (Int, Int) throws(OfficeError) -> Data
    ) throws(OfficeError) -> [String] {
        guard prefix.count <= fileSize, fileSize <= limits.maxArchiveSize, limits.maxEntryUncompressedSize >= 0,
              limits.maxTotalUncompressedSize >= 0, limits.maxEntryCount >= 0 else {
            throw .limitExceeded("Invalid CFB file size or security limits")
        }
        return try prefix.withTypedUnsafeBytes { buffer throws(OfficeError) in
            let source = Source(prefix: buffer, size: fileSize, read: read)
            return try parseContainer(source, limits: limits).ordered.map(\.name)
        }
    }

    package static func hasCFBSignature(_ data: Data) -> Bool {
        guard data.count >= signature.count else { return false }
        return data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> Bool in
            for idx in 0..<signature.count where buffer[idx] != signature[idx] {
                return false
            }
            return true
        }
    }

    // MARK: - Query and Mutation API

    package var rootEntryNames: [String] {
        rootChildren.ordered.map(\.name)
    }

    package var allStreamPaths: [String] {
        var paths: [String] = []
        Self.collectStreamPaths(nodes: rootChildren, prefix: "", into: &paths)
        return paths
    }

    package func streamData(atPath path: String) -> Data? {
        if !path.utf8.contains(0x2F) {
            guard !path.isEmpty, case let .stream(_, data) = rootChildren[Self.nameKey(path)] else { return nil }
            return data
        }
        let components = Self.splitPath(path)
        guard !components.isEmpty else { return nil }

        var currentLevel = rootChildren
        for (idx, part) in components.enumerated() {
            guard let node = currentLevel[Self.nameKey(part)] else { return nil }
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

    /// Writes a stream, silently ignoring paths that collide with an existing storage or stream node.
    /// Use ``trySetStream(path:data:)`` to detect collisions.
    package mutating func setStream(_ data: Data, atPath path: String) {
        let components = Self.splitPath(path)
        guard !components.isEmpty else { return }
        _ = Self.insertStream(data: data, components: components[...], into: &rootChildren)
    }

    /// Writes a stream at `path` (storage names followed by the stream name), creating missing storages.
    ///
    /// - Throws: `OfficeError.wrongFileType` when `path` is empty or contains an empty name, when the leaf
    ///   names an existing storage, or when an intermediate name is an existing stream. The container is
    ///   left unchanged in those cases.
    package mutating func trySetStream(path: [String], data: Data) throws(OfficeError) {
        guard !path.isEmpty, !path.contains(where: \.isEmpty) else {
            throw .damaged("CFB stream path must contain non-empty names")
        }
        var updated = rootChildren
        guard Self.insertStream(data: data, components: path[...], into: &updated) else {
            throw .damaged("CFB stream path '\(path.joined(separator: "/"))' collides with an existing node")
        }
        rootChildren = updated
    }

    package mutating func removeStream(atPath path: String) {
        let components = Self.splitPath(path)
        guard !components.isEmpty else { return }
        _ = Self.deleteStream(components: components[...], from: &rootChildren)
    }
}

// MARK: - Tree Model and [MS-CFB] §2.6.4 Ordering

// String equality normalizes canonically equivalent spellings. CFB compares the exact folded UTF-16 units.
typealias CFBChildren = [[UInt16]: CFBNode]

extension CFBChildren {
    var ordered: [CFBNode] {
        values.sorted { CFBContainer.compareCFBNames($0.name, $1.name) == .orderedAscending }
    }
}

enum CFBNode: Sendable, Equatable {
    case storage(name: String, children: CFBChildren)
    case stream(name: String, data: Data)

    var name: String {
        switch self {
        case let .storage(name, _), let .stream(name, _):
            return name
        }
    }
}

extension CFBContainer {
    private static func nameKey(_ name: String) -> [UInt16] {
        name.utf16.map(uppercaseUTF16Unit)
    }

    static func compareCFBNames(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = lhs.utf16, right = rhs.utf16
        if left.count != right.count {
            return left.count < right.count ? .orderedAscending : .orderedDescending
        }
        // ASCII units take only the range checks in uppercaseUTF16Unit. Neither view needs an array.
        for (a, b) in zip(left, right) where a != b {
            let first = uppercaseUTF16Unit(a), second = uppercaseUTF16Unit(b)
            if first != second { return first < second ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    static func uppercaseUTF16Unit(_ unit: UInt16) -> UInt16 {
        if unit >= 0x0061, unit <= 0x007A {
            return unit - 0x0020
        }
        guard unit >= 0x0080 else { return unit }
        // [MS-CFB] §2.6.4 / Windows RtlUpcaseUnicodeChar invariants:
        // Never fold non-ASCII units (U+0131 'ı', U+017F 'ſ') into ASCII, and exclude post-Unicode-5.0 case blocks.
        if unit == 0x0131 || unit == 0x017F || (unit >= 0x10D0 && unit <= 0x10FF) || (unit >= 0xAB70 && unit <= 0xABBF) {
            return unit
        }
        if let scalar = Unicode.Scalar(unit) {
            let upper = String(scalar).uppercased()
            if upper.utf16.count == 1, let unit = upper.utf16.first, unit >= 0x0080 {
                return unit
            }
        }
        return unit
    }

    private static func splitPath(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    private static func collectStreamPaths(nodes: CFBChildren, prefix: String, into output: inout [String]) {
        for node in nodes.ordered {
            let fullPath = prefix.isEmpty ? node.name : "\(prefix)/\(node.name)"
            switch node {
            case .stream:
                output.append(fullPath)
            case let .storage(_, children):
                collectStreamPaths(nodes: children, prefix: fullPath, into: &output)
            }
        }
    }

    /// Returns `false` (leaving `nodes` unchanged) when the path collides with a node of the other kind.
    private static func insertStream(
        data: Data,
        components: ArraySlice<String>,
        into nodes: inout CFBChildren
    ) -> Bool {
        guard let head = components.first else { return false }
        let tail = components.dropFirst()

        let key = nameKey(head)
        let existing = nodes[key]
        let name = existing?.name ?? head
        if tail.isEmpty {
            if case .storage = existing { return false }
            nodes[key] = .stream(name: name, data: data)
        } else {
            var children: CFBChildren = [:]
            if let existing {
                guard case let .storage(_, current) = existing else { return false }
                children = current
            }
            guard insertStream(data: data, components: tail, into: &children) else { return false }
            nodes[key] = .storage(name: name, children: children)
        }
        return true
    }

    private static func deleteStream(
        components: ArraySlice<String>,
        from nodes: inout CFBChildren
    ) -> Bool {
        guard let head = components.first else { return false }
        let key = nameKey(head)
        let tail = components.dropFirst()
        if tail.isEmpty {
            if case .stream = nodes[key] {
                nodes.removeValue(forKey: key)
                return true
            }
            return false
        }
        if case let .storage(storageName, currentChildren) = nodes[key] {
            var mutableChildren = currentChildren
            let removed = deleteStream(components: tail, from: &mutableChildren)
            if removed {
                nodes[key] = .storage(name: storageName, children: mutableChildren)
            }
            return removed
        }
        return false
    }
}

// MARK: - Binary Reader Implementation

extension CFBContainer {
    private struct Source {
        let prefix: UnsafeRawBufferPointer
        let size: Int
        let read: ((Int, Int) throws(OfficeError) -> Data)?

        func withSector(
            _ id: UInt32, header: ParsedHeader, _ body: (UnsafeRawBufferPointer) throws(OfficeError) -> Void
        ) throws(OfficeError) {
            let offset = try sectorByteOffset(sectorID: id, header: header, fileSize: size)
            let end = offset + header.sectorSize
            if end <= prefix.count {
                try body(UnsafeRawBufferPointer(rebasing: prefix[offset..<end]))
            } else {
                guard let read else { throw .damaged("Missing CFB sector \(id)") }
                let data = try read(offset, header.sectorSize)
                guard data.count == header.sectorSize else { throw .damaged("Truncated CFB sector \(id)") }
                try data.withTypedUnsafeBytes(body)
            }
        }
    }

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
        let buffer: UnsafeRawBufferPointer?
        let header: ParsedHeader
        let fat: [UInt32]
        let miniFAT: [UInt32]
        let miniStream: Data
        let entries: [RawDirectoryEntry]
        let limits: SecurityLimits
        var claimedRegularSectors: [Bool]
        var claimedMiniSectors: [Bool]
        var visitedEntryIDs: Set<UInt32> = [0]
        var activeEntryCount: Int = 0
        var totalUncompressedBytes: Int = 0
    }

    private static func parseContainer(
        _ source: Source,
        limits: SecurityLimits
    ) throws(OfficeError) -> CFBChildren {
        let header = try parseHeader(buffer: source.prefix, fileSize: source.size)
        var claimedRegular = [Bool](repeating: false, count: header.totalSectorsInFile)
        let fatSectorIDs = try readDIFAT(source, header: header, claimed: &claimedRegular)
        for secID in fatSectorIDs {
            guard let idx = Int(exactly: secID), idx >= 0, idx < claimedRegular.count, !claimedRegular[idx] else {
                throw .damaged("Duplicate or out-of-bounds FAT sector \(secID) in CFB DIFAT")
            }
            claimedRegular[idx] = true
        }
        let fat = try buildFAT(source, header: header, fatSectorIDs: fatSectorIDs)
        let rawEntries = try readDirectoryEntries(source, header: header, fat: fat, claimed: &claimedRegular)

        guard let rootEntry = rawEntries.first, rootEntry.objectType == 0x05 else {
            throw .damaged("Missing or invalid CFB Root Storage entry at index 0")
        }

        let miniFAT = try readMiniFAT(source, header: header, fat: fat, claimed: &claimedRegular)
        let buffer = source.prefix.count == source.size ? source.prefix : nil
        let miniStream: Data
        let totalMiniSectors: Int
        if rootEntry.streamSize > 0,
           rootEntry.startingSector != endOfChain,
           rootEntry.startingSector != freeSect {
            guard rootEntry.streamSize <= UInt64(limits.maxTotalUncompressedSize),
                  let miniByteCount = Int(exactly: rootEntry.streamSize) else {
                throw .limitExceeded("CFB MiniStream exceeds maximum total uncompressed size")
            }
            miniStream = try readRegularStream(
                buffer: buffer,
                header: header,
                fat: fat,
                startSector: rootEntry.startingSector,
                byteCount: miniByteCount,
                claimed: &claimedRegular
            )
            totalMiniSectors = miniByteCount / miniSectorSize
        } else {
            miniStream = Data()
            totalMiniSectors = 0
        }

        var context = ParseContext(
            buffer: buffer,
            header: header,
            fat: fat,
            miniFAT: miniFAT,
            miniStream: miniStream,
            entries: rawEntries,
            limits: limits,
            claimedRegularSectors: claimedRegular,
            claimedMiniSectors: [Bool](repeating: false, count: totalMiniSectors)
        )
        return try readStorageChildren(rootChildID: rootEntry.childID, context: &context)
    }

    private static func parseHeader(buffer: UnsafeRawBufferPointer, fileSize: Int) throws(OfficeError) -> ParsedHeader {
        guard buffer.count >= headerSize else {
            throw .damaged("Truncated CFB header (\(buffer.count) bytes)")
        }
        for idx in 0..<signature.count where buffer[idx] != signature[idx] {
            throw .damaged("Invalid CFB header signature")
        }

        let majorVersion = readUInt16LE(buffer, at: 0x1A)
        let byteOrder = readUInt16LE(buffer, at: 0x1C)
        let sectorShift = readUInt16LE(buffer, at: 0x1E)
        let miniSectorShift = readUInt16LE(buffer, at: 0x20)

        guard byteOrder == 0xFFFE else {
            throw .damaged("Unsupported CFB byte order 0x\(String(byteOrder, radix: 16))")
        }
        guard (majorVersion == 3 && sectorShift == 9) || (majorVersion == 4 && sectorShift == 12) else {
            throw .damaged("Invalid CFB version \(majorVersion) / sectorShift \(sectorShift)")
        }
        guard miniSectorShift == 6 else {
            throw .damaged("Unsupported CFB miniSectorShift \(miniSectorShift)")
        }

        let sectorSize = 1 << Int(sectorShift)
        guard fileSize >= sectorSize else {
            throw .damaged("CFB file smaller than first sector offset (\(sectorSize) bytes)")
        }

        let miniCutoff = readUInt32LE(buffer, at: 0x38)
        guard miniCutoff == UInt32(standardMiniCutoff) else {
            throw .damaged("Invalid CFB miniStreamCutoffSize \(miniCutoff)")
        }

        return ParsedHeader(
            majorVersion: majorVersion,
            sectorSize: sectorSize,
            miniSectorSize: 1 << Int(miniSectorShift),
            totalSectorsInFile: (fileSize - sectorSize) / sectorSize,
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
        _ source: Source,
        header: ParsedHeader,
        claimed: inout [Bool]
    ) throws(OfficeError) -> [UInt32] {
        guard let declaredFATCount = Int(exactly: header.numFATSectors),
              declaredFATCount > 0,
              declaredFATCount <= header.totalSectorsInFile else {
            throw .damaged("Invalid CFB FAT sector count \(header.numFATSectors)")
        }

        var fatSectors: [UInt32] = []
        fatSectors.reserveCapacity(declaredFATCount)

        for slot in 0..<headerDIFATCount {
            let entry = readUInt32LE(source.prefix, at: 0x4C + slot * 4)
            if entry != freeSect, entry != endOfChain {
                fatSectors.append(entry)
            }
        }

        if header.numDIFATSectors > 0,
           header.firstDIFATSector != endOfChain,
           header.firstDIFATSector != freeSect {
            guard let maxChainSteps = Int(exactly: header.numDIFATSectors),
                  maxChainSteps <= header.totalSectorsInFile else {
                throw .damaged("CFB DIFAT sector count exceeds file size")
            }

            let slotsPerDIFAT = (header.sectorSize / 4) - 1
            var currentDIFAT = header.firstDIFATSector
            var steps = 0

            while currentDIFAT != endOfChain, currentDIFAT != freeSect {
                guard steps < maxChainSteps,
                      let difIdx = Int(exactly: currentDIFAT),
                      difIdx >= 0, difIdx < claimed.count,
                      !claimed[difIdx] else {
                    throw .damaged("Cyclic or oversized DIFAT chain in CFB archive")
                }
                claimed[difIdx] = true
                try source.withSector(currentDIFAT, header: header) { sector in
                    for slot in 0..<slotsPerDIFAT where fatSectors.count < declaredFATCount {
                        let entry = readUInt32LE(sector, at: slot * 4)
                        if entry != freeSect, entry != endOfChain {
                            fatSectors.append(entry)
                        }
                    }
                    currentDIFAT = readUInt32LE(sector, at: slotsPerDIFAT * 4)
                }
                steps += 1
            }
        }

        if fatSectors.count > declaredFATCount {
            fatSectors.removeSubrange(declaredFATCount..<fatSectors.count)
        }
        guard fatSectors.count == declaredFATCount else {
            throw .damaged("CFB DIFAT lists \(fatSectors.count) FAT sectors, expected \(declaredFATCount)")
        }
        return fatSectors
    }

    private static func buildFAT(
        _ source: Source,
        header: ParsedHeader,
        fatSectorIDs: [UInt32]
    ) throws(OfficeError) -> [UInt32] {
        let entriesPerSector = header.sectorSize / 4
        var fat: [UInt32] = []
        fat.reserveCapacity(fatSectorIDs.count * entriesPerSector)

        for sectorID in fatSectorIDs {
            try source.withSector(sectorID, header: header) { sector in
                for idx in 0..<entriesPerSector {
                    fat.append(readUInt32LE(sector, at: idx * 4))
                }
            }
        }
        return fat
    }

    private static func readMiniFAT(
        _ source: Source,
        header: ParsedHeader,
        fat: [UInt32],
        claimed: inout [Bool]
    ) throws(OfficeError) -> [UInt32] {
        guard header.numMiniFATSectors > 0,
              header.firstMiniFATSector != endOfChain,
              header.firstMiniFATSector != freeSect else {
            return []
        }

        guard let maxSteps = Int(exactly: header.numMiniFATSectors),
              maxSteps <= header.totalSectorsInFile else {
            throw .damaged("CFB MiniFAT sector count exceeds file size")
        }

        let chain = try collectFATChain(
            startSector: header.firstMiniFATSector,
            fat: fat,
            totalSectors: header.totalSectorsInFile,
            maxSteps: maxSteps,
            claimed: &claimed
        )
        return try buildFAT(source, header: header, fatSectorIDs: chain)
    }

    private static func readDirectoryEntries(
        _ source: Source,
        header: ParsedHeader,
        fat: [UInt32],
        claimed: inout [Bool]
    ) throws(OfficeError) -> [RawDirectoryEntry] {
        let maxDirSteps: Int
        if header.majorVersion == 4, header.numDirSectors > 0 {
            guard let numDir = Int(exactly: header.numDirSectors),
                  numDir <= header.totalSectorsInFile else {
                throw .damaged("CFB v4 directory sector count exceeds file size")
            }
            maxDirSteps = numDir
        } else {
            maxDirSteps = header.totalSectorsInFile
        }

        let dirSectors = try collectFATChain(
            startSector: header.firstDirSector,
            fat: fat,
            totalSectors: header.totalSectorsInFile,
            maxSteps: maxDirSteps,
            claimed: &claimed
        )
        guard !dirSectors.isEmpty else {
            throw .damaged("CFB archive contains no directory sectors")
        }

        let entriesPerSector = header.sectorSize / dirEntrySize
        var entries: [RawDirectoryEntry] = []
        entries.reserveCapacity(dirSectors.count * entriesPerSector)

        for sectorID in dirSectors {
            try source.withSector(sectorID, header: header) { sector throws(OfficeError) in
                for slot in 0..<entriesPerSector {
                    entries.append(try parseSingleDirectoryEntry(buffer: sector, offset: slot * dirEntrySize, header: header))
                }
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
            throw .damaged("Invalid CFB directory object type 0x\(String(objectType, radix: 16))")
        }

        let nameByteLen = Int(readUInt16LE(buffer, at: offset + 0x40))
        var entryName = ""
        if objectType != 0x00 {
            guard nameByteLen >= 2, nameByteLen <= 64, nameByteLen.isMultiple(of: 2) else {
                throw .damaged("Invalid CFB directory entry name length \(nameByteLen)")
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
        context: inout ParseContext,
        depth: Int = 0
    ) throws(OfficeError) -> CFBChildren {
        guard rootChildID != noStream else { return [:] }
        guard depth < 64 else {
            throw .limitExceeded("CFB storage nesting depth exceeds maximum limit of 64")
        }

        var siblingIDs: [UInt32] = []
        var stack: [UInt32] = [rootChildID]

        while let currentID = stack.popLast() {
            guard currentID != noStream else { continue }
            guard UInt64(currentID) < UInt64(context.entries.count) else {
                throw .damaged("CFB directory entry reference \(currentID) out of bounds")
            }
            guard context.visitedEntryIDs.insert(currentID).inserted else {
                throw .damaged("Cyclic directory entry reference (\(currentID)) in CFB Red-Black tree")
            }

            context.activeEntryCount += 1
            guard context.activeEntryCount <= context.limits.maxEntryCount else {
                throw .limitExceeded(
                    "CFB directory entry count exceeds limit of \(context.limits.maxEntryCount)"
                )
            }

            let raw = context.entries[Int(currentID)]
            guard raw.objectType == 0x01 || raw.objectType == 0x02 else {
                throw .damaged("Unexpected object type \(raw.objectType) inside storage sibling tree")
            }

            siblingIDs.append(currentID)
            if raw.rightSiblingID != noStream {
                stack.append(raw.rightSiblingID)
            }
            if raw.leftSiblingID != noStream {
                stack.append(raw.leftSiblingID)
            }
        }

        var children: CFBChildren = [:]
        children.reserveCapacity(siblingIDs.count)

        for entryID in siblingIDs {
            let raw = context.entries[Int(entryID)]
            let key = nameKey(raw.name)
            guard children[key] == nil else {
                throw .damaged("Duplicate sibling directory entry '\(raw.name)' in CFB storage")
            }
            if raw.objectType == 0x01 {
                let nested = try readStorageChildren(
                    rootChildID: raw.childID,
                    context: &context,
                    depth: depth + 1
                )
                children[key] = .storage(name: raw.name, children: nested)
            } else {
                let streamBytes = try extractEntryStream(raw: raw, context: &context)
                children[key] = .stream(name: raw.name, data: streamBytes)
            }
        }

        return children
    }

    private static func extractEntryStream(
        raw: RawDirectoryEntry,
        context: inout ParseContext
    ) throws(OfficeError) -> Data {
        guard raw.streamSize <= UInt64(context.limits.maxEntryUncompressedSize),
              let byteCount = Int(exactly: raw.streamSize) else {
            throw .limitExceeded(
                "CFB stream '\(raw.name)' (\(raw.streamSize) bytes) exceeds entry size limit"
            )
        }
        guard byteCount > 0 else { return Data() }

        let (updatedTotal, totalOv) = context.totalUncompressedBytes.addingReportingOverflow(byteCount)
        guard !totalOv, updatedTotal <= context.limits.maxTotalUncompressedSize else {
            throw .limitExceeded("CFB total stream size exceeds limit")
        }
        context.totalUncompressedBytes = updatedTotal

        if raw.streamSize < UInt64(context.header.miniStreamCutoff) {
            return try readMiniStreamData(
                miniStream: context.miniStream,
                miniFAT: context.miniFAT,
                startMiniSector: raw.startingSector,
                byteCount: byteCount,
                claimedMini: &context.claimedMiniSectors
            )
        }
        return try readRegularStream(
            buffer: context.buffer,
            header: context.header,
            fat: context.fat,
            startSector: raw.startingSector,
            byteCount: byteCount,
            claimed: &context.claimedRegularSectors
        )
    }

    private static func readRegularStream(
        buffer: UnsafeRawBufferPointer?,
        header: ParsedHeader,
        fat: [UInt32],
        startSector: UInt32,
        byteCount: Int,
        claimed: inout [Bool]
    ) throws(OfficeError) -> Data {
        guard byteCount > 0 else { return Data() }
        let requiredSectors = (byteCount + header.sectorSize - 1) / header.sectorSize
        guard requiredSectors <= header.totalSectorsInFile else {
            throw .damaged("CFB stream size exceeds physical file sectors")
        }

        var output = Data(capacity: buffer == nil ? 0 : byteCount)
        var current = startSector
        var remaining = byteCount

        for _ in 0..<requiredSectors {
            guard current <= maxRegSect,
                  let curIdx = Int(exactly: current),
                  curIdx >= 0, curIdx < fat.count, curIdx < claimed.count else {
                throw .damaged("Invalid or truncated FAT chain at sector \(current)")
            }
            guard !claimed[curIdx] else {
                throw .damaged("Cyclic or shared FAT sector \(current) in CFB archive")
            }
            claimed[curIdx] = true
            current = fat[curIdx]
            guard let buffer else { continue }
            let base = try sectorByteOffset(sectorID: UInt32(curIdx), header: header, fileSize: buffer.count)
            let chunk = min(header.sectorSize, remaining)
            let slice = UnsafeRawBufferPointer(rebasing: buffer[base..<(base + chunk)])
            if let ptr = slice.baseAddress {
                output.append(ptr.assumingMemoryBound(to: UInt8.self), count: chunk)
            }
            remaining -= chunk
        }
        return output
    }

    private static func readMiniStreamData(
        miniStream: Data,
        miniFAT: [UInt32],
        startMiniSector: UInt32,
        byteCount: Int,
        claimedMini: inout [Bool]
    ) throws(OfficeError) -> Data {
        guard byteCount > 0 else { return Data() }
        let totalMiniSectors = claimedMini.count
        let requiredSectors = (byteCount + miniSectorSize - 1) / miniSectorSize
        guard requiredSectors <= totalMiniSectors else {
            throw .damaged("CFB mini-stream slice exceeds Root Entry MiniStream capacity")
        }

        return try miniStream.withTypedUnsafeBytes { (miniBuffer: UnsafeRawBufferPointer) throws(OfficeError) in
            var output = Data(capacity: byteCount)
            var current = startMiniSector
            var remaining = byteCount

            for _ in 0..<requiredSectors {
                guard current <= maxRegSect,
                      UInt64(current) < UInt64(totalMiniSectors),
                      let curIdx = Int(exactly: current),
                      curIdx >= 0, curIdx < miniFAT.count, curIdx < claimedMini.count else {
                    throw .damaged(
                        "Invalid or truncated MiniFAT chain at mini-sector \(current)"
                    )
                }
                guard !claimedMini[curIdx] else {
                    throw .damaged("Cyclic or shared MiniFAT sector \(current) in CFB archive")
                }
                claimedMini[curIdx] = true
                current = miniFAT[curIdx]
                guard !miniBuffer.isEmpty else { continue }
                let base = curIdx * miniSectorSize
                let chunk = min(miniSectorSize, remaining)
                let slice = UnsafeRawBufferPointer(rebasing: miniBuffer[base..<(base + chunk)])
                if let ptr = slice.baseAddress {
                    output.append(ptr.assumingMemoryBound(to: UInt8.self), count: chunk)
                }
                remaining -= chunk
            }
            return output
        }
    }

    private static func collectFATChain(
        startSector: UInt32,
        fat: [UInt32],
        totalSectors: Int,
        maxSteps: Int,
        claimed: inout [Bool]
    ) throws(OfficeError) -> [UInt32] {
        guard startSector != endOfChain, startSector != freeSect else { return [] }
        var chain: [UInt32] = []
        var current = startSector

        while current != endOfChain {
            guard current <= maxRegSect,
                  UInt64(current) < UInt64(totalSectors),
                  let curIdx = Int(exactly: current),
                  curIdx >= 0, curIdx < fat.count, curIdx < claimed.count else {
                throw .damaged("Out-of-bounds sector \(current) in CFB FAT chain")
            }
            guard chain.count < maxSteps, !claimed[curIdx] else {
                throw .damaged("Cyclic or oversized FAT chain in CFB archive")
            }
            claimed[curIdx] = true
            chain.append(current)
            current = fat[curIdx]
        }
        return chain
    }

    private static func sectorByteOffset(
        sectorID: UInt32,
        header: ParsedHeader,
        fileSize: Int
    ) throws(OfficeError) -> Int {
        guard sectorID <= maxRegSect else {
            throw .damaged("Invalid regular sector ID 0x\(String(sectorID, radix: 16))")
        }
        let byteOffset64 = (UInt64(sectorID) + 1) * UInt64(header.sectorSize)
        let endOffset64 = byteOffset64 + UInt64(header.sectorSize)
        guard endOffset64 <= UInt64(fileSize), byteOffset64 <= UInt64(Int.max) else {
            throw .damaged("CFB sector \(sectorID) extends past end of file")
        }
        return Int(byteOffset64)
    }
}

// MARK: - Unaligned Little-Endian Reader Helpers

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
