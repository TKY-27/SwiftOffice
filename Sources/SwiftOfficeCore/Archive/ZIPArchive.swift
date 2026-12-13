import Foundation

package struct CompressedEntrySlice: Sendable, Equatable {
    package let rawCompressed: Data
    package let method: UInt16
    package let crc32: UInt32
    package let uncompressedSize: Int
    package let maxCompressionRatio: Int

    package init(
        rawCompressed: Data,
        method: UInt16,
        crc32: UInt32,
        uncompressedSize: Int,
        maxCompressionRatio: Int
    ) {
        self.rawCompressed = rawCompressed
        self.method = method
        self.crc32 = crc32
        self.uncompressedSize = uncompressedSize
        self.maxCompressionRatio = maxCompressionRatio
    }
}

package enum ZIPEntryPayload: Sendable, Equatable {
    case uncompressed(Data)
    case compressed(CompressedEntrySlice)
}

public struct ZIPEntry: Sendable, Equatable {
    public var path: String
    public var compress: Bool
    package var payload: ZIPEntryPayload

    public init(path: String, data: Data, compress: Bool = true) {
        self.path = path
        self.compress = compress
        self.payload = .uncompressed(data)
    }

    package init(path: String, payload: ZIPEntryPayload, compress: Bool = true) {
        self.path = path
        self.compress = compress
        self.payload = payload
    }

    public var uncompressedSize: Int {
        switch payload {
        case .uncompressed(let bytes):
            return bytes.count
        case .compressed(let slice):
            return slice.uncompressedSize
        }
    }

    public var data: Data {
        get {
            switch payload {
            case .uncompressed(let bytes):
                return bytes
            case .compressed(let slice):
                return (try? Self.decodeSlice(
                    slice,
                    path: path,
                    maxEntrySize: slice.uncompressedSize,
                    maxRatio: slice.maxCompressionRatio
                )) ?? Data()
            }
        }
        set {
            payload = .uncompressed(newValue)
        }
    }

    public func decodedData(limits: SecurityLimits = .standard) throws(OfficeError) -> Data {
        switch payload {
        case .uncompressed(let bytes):
            if bytes.count > limits.maxEntryUncompressedSize {
                throw .securityLimitExceeded(
                    "Entry '\(path)' uncompressed size (\(bytes.count) bytes) exceeds limit of \(limits.maxEntryUncompressedSize) bytes"
                )
            }
            return bytes
        case .compressed(let slice):
            return try Self.decodeSlice(
                slice,
                path: path,
                maxEntrySize: limits.maxEntryUncompressedSize,
                maxRatio: limits.maxCompressionRatio
            )
        }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.path == rhs.path,
              lhs.compress == rhs.compress,
              lhs.uncompressedSize == rhs.uncompressedSize else {
            return false
        }
        if case .compressed(let a) = lhs.payload,
           case .compressed(let b) = rhs.payload {
            if a.crc32 != b.crc32 {
                return false
            }
            if a.method == b.method && a.rawCompressed == b.rawCompressed {
                return true
            }
        }
        return lhs.data == rhs.data
    }

    private static func decodeSlice(
        _ slice: CompressedEntrySlice,
        path: String,
        maxEntrySize: Int,
        maxRatio: Int
    ) throws(OfficeError) -> Data {
        if slice.uncompressedSize > maxEntrySize {
            throw .securityLimitExceeded(
                "Entry '\(path)' uncompressed size (\(slice.uncompressedSize) bytes) exceeds limit of \(maxEntrySize) bytes"
            )
        }
        switch slice.method {
        case ZIPArchive.methodStored:
            guard slice.rawCompressed.count == slice.uncompressedSize else {
                throw .invalidArchive(
                    "Stored entry '\(path)' size mismatch (\(slice.rawCompressed.count) != \(slice.uncompressedSize))"
                )
            }
            let actualCRC = CRC32.checksum(slice.rawCompressed)
            guard actualCRC == slice.crc32 else {
                throw .invalidArchive(
                    "CRC-32 mismatch for '\(path)': expected \(String(format: "0x%08X", slice.crc32)), got \(String(format: "0x%08X", actualCRC))"
                )
            }
            return slice.rawCompressed.startIndex == 0 ? slice.rawCompressed : Data(slice.rawCompressed)

        case ZIPArchive.methodDeflate:
            return try slice.rawCompressed.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(OfficeError) in
                try Compression.inflate(
                    raw,
                    expectedSize: slice.uncompressedSize,
                    expectedCRC32: slice.crc32,
                    maxUncompressedSize: maxEntrySize,
                    maxCompressionRatio: maxRatio
                )
            }

        default:
            throw .invalidArchive("Unsupported compression method \(slice.method) for '\(path)'")
        }
    }
}

public struct ZIPArchive: Sendable, Equatable {
    private static let localHeaderSignature: UInt32 = 0x0403_4B50
    private static let centralDirSignature: UInt32 = 0x0201_4B50
    private static let eocdSignature: UInt32 = 0x0605_4B50
    private static let zip64EOCDSignature: UInt32 = 0x0606_4B50
    private static let zip64LocatorSignature: UInt32 = 0x0706_4B50
    private static let ole2SignatureLE: UInt64 = 0xE11A_B1A1_E011_CFD0

    package static let methodStored: UInt16 = 0
    package static let methodDeflate: UInt16 = 8
    private static let utf8LanguageFlag: UInt16 = 1 << 11
    private static let encryptedFlagsMask: UInt16 = 0x0001 | 0x0040

    private static let deterministicDOSDate: UInt16 = 0x0021 // 1980-01-01
    private static let deterministicDOSTime: UInt16 = 0x0000 // 00:00:00

    private static let entryRatioGraceBytes = 65_536
    private static let archiveRatioGraceBytes = 262_144

    // IBM Code Page 437 mapping for bytes 0x80...0xFF (PKWARE APPNOTE Appendix D & ECMA-376 Part 2 Annex A.2)
    private static let cp437HighTable: [UInt16] = [
        0x00C7, 0x00FC, 0x00E9, 0x00E2, 0x00E4, 0x00E0, 0x00E5, 0x00E7,
        0x00EA, 0x00EB, 0x00E8, 0x00EF, 0x00EE, 0x00EC, 0x00C4, 0x00C5,
        0x00C9, 0x00E6, 0x00C6, 0x00F4, 0x00F6, 0x00F2, 0x00FB, 0x00F9,
        0x00FF, 0x00D6, 0x00DC, 0x00A2, 0x00A3, 0x00A5, 0x20A7, 0x0192,
        0x00E1, 0x00ED, 0x00F3, 0x00FA, 0x00F1, 0x00D1, 0x00AA, 0x00BA,
        0x00BF, 0x2310, 0x00AC, 0x00BD, 0x00BC, 0x00A1, 0x00AB, 0x00BB,
        0x2591, 0x2592, 0x2593, 0x2502, 0x2524, 0x2561, 0x2562, 0x2556,
        0x2555, 0x2563, 0x2551, 0x2557, 0x255D, 0x255C, 0x255B, 0x2510,
        0x2514, 0x2534, 0x252C, 0x251C, 0x2500, 0x253C, 0x255E, 0x255F,
        0x255A, 0x2554, 0x2569, 0x2566, 0x2560, 0x2550, 0x256C, 0x2567,
        0x2568, 0x2564, 0x2565, 0x2559, 0x2558, 0x2552, 0x2553, 0x256B,
        0x256A, 0x2518, 0x250C, 0x2588, 0x2584, 0x258C, 0x2590, 0x2580,
        0x03B1, 0x00DF, 0x0393, 0x03C0, 0x03A3, 0x03C3, 0x00B5, 0x03C4,
        0x03A6, 0x0398, 0x03A9, 0x03B4, 0x221E, 0x03C6, 0x03B5, 0x2229,
        0x2261, 0x00B1, 0x2265, 0x2264, 0x2320, 0x2321, 0x00F7, 0x2248,
        0x00B0, 0x2219, 0x00B7, 0x221A, 0x207F, 0x00B2, 0x25A0, 0x00A0
    ]

    public var entries: [ZIPEntry]

    public init(entries: [ZIPEntry] = []) {
        self.entries = entries
    }

    public init(data: Data, limits: SecurityLimits = .standard) throws(OfficeError) {
        if data.count > limits.maxArchiveSize {
            throw .securityLimitExceeded(
                "Archive size (\(data.count) bytes) exceeds maximum limit of \(limits.maxArchiveSize) bytes"
            )
        }

        let parsedEntries: [ZIPEntry] = try data.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(OfficeError) in
            let totalSize = raw.count

            // Detect OLE2 Compound File Binary (CFB) containers before ZIP EOCD scanning.
            if totalSize >= 8 && Self.readUInt64LE(raw, at: 0) == Self.ole2SignatureLE {
                try Self.classifyOLE2Container(raw, fullData: data)
            }

            guard totalSize >= 22 else {
                throw .invalidArchive("Archive is smaller than minimum 22-byte ZIP EOCD record")
            }

            let minEOCDOffset = max(0, totalSize - 65_557)
            var resolvedCD: EOCDResolution?
            var firstCandidateError: OfficeError?

            var scan = totalSize - 22
            while scan >= minEOCDOffset {
                if Self.readUInt32LE(raw, at: scan) == Self.eocdSignature {
                    let commentLen = Int(Self.readUInt16LE(raw, at: scan + 20))
                    if scan + 22 + commentLen == totalSize {
                        do throws(OfficeError) {
                            let candidate = try Self.resolveEOCD(raw, eocdOffset: scan)
                            resolvedCD = candidate
                            break
                        } catch {
                            if firstCandidateError == nil {
                                firstCandidateError = error
                            }
                        }
                    }
                }
                scan -= 1
            }

            guard let cdInfo = resolvedCD else {
                if let firstCandidateError {
                    throw firstCandidateError
                }
                throw .invalidArchive("End of central directory record (EOCD) not found")
            }

            let entryCount = cdInfo.entryCount
            let cdSize = cdInfo.cdSize
            let cdOffset = cdInfo.cdOffset

            if entryCount > limits.maxEntryCount {
                throw .securityLimitExceeded(
                    "Archive entry count (\(entryCount)) exceeds maximum limit of \(limits.maxEntryCount)"
                )
            }

            let cdEnd = cdOffset + cdSize
            var result: [ZIPEntry] = []
            result.reserveCapacity(entryCount)
            var seenLocalOffsets = Set<Int>()
            seenLocalOffsets.reserveCapacity(entryCount)
            var localRanges: [(start: Int, end: Int)] = []
            localRanges.reserveCapacity(entryCount)

            var cursor = cdOffset
            var totalUncompressed = 0
            var totalDeflateCompressed = 0
            var totalDeflateUncompressed = 0

            for _ in 0..<entryCount {
                guard cursor + 46 <= cdEnd else {
                    throw .invalidArchive("Truncated central directory header")
                }
                guard Self.readUInt32LE(raw, at: cursor) == Self.centralDirSignature else {
                    throw .invalidArchive("Invalid central directory file header signature")
                }

                let flags = Self.readUInt16LE(raw, at: cursor + 8)
                let method = Self.readUInt16LE(raw, at: cursor + 10)
                let expectedCRC = Self.readUInt32LE(raw, at: cursor + 16)
                let compSize32 = Self.readUInt32LE(raw, at: cursor + 20)
                let uncompSize32 = Self.readUInt32LE(raw, at: cursor + 24)
                let nameLen = Int(Self.readUInt16LE(raw, at: cursor + 28))
                let extraLen = Int(Self.readUInt16LE(raw, at: cursor + 30))
                let commentLen = Int(Self.readUInt16LE(raw, at: cursor + 32))
                let diskStart16 = Self.readUInt16LE(raw, at: cursor + 34)
                let localOffset32 = Self.readUInt32LE(raw, at: cursor + 42)

                if (flags & Self.encryptedFlagsMask) != 0 {
                    throw .encryptedDocument("Encrypted ZIP entries are not supported")
                }

                let cdRecordEnd = cursor + 46 + nameLen + extraLen + commentLen
                guard cdRecordEnd <= cdEnd else {
                    throw .invalidArchive("Central directory entry extends past central directory bounds")
                }

                let nameStart = cursor + 46
                let extraStart = nameStart + nameLen

                let resolved64 = try Self.resolveZIP64ExtraField(
                    raw,
                    offset: extraStart,
                    length: extraLen,
                    uncompSize32: uncompSize32,
                    compSize32: compSize32,
                    localOffset32: localOffset32,
                    diskStart16: diskStart16
                )

                if resolved64.diskStart != 0 {
                    throw .invalidArchive("Multi-disk ZIP entries are not supported")
                }

                let nameBytes = UnsafeRawBufferPointer(rebasing: raw[nameStart..<(nameStart + nameLen)])
                if nameBytes.contains(0) {
                    throw .securityLimitExceeded("ZIP entry path contains null byte")
                }
                let path = try Self.decodeEntryPath(
                    nameBytes,
                    rawArchive: raw,
                    extraOffset: extraStart,
                    extraLength: extraLen,
                    isUTF8FlagSet: (flags & Self.utf8LanguageFlag) != 0
                )
                try Self.validateEntryPath(path)

                cursor = cdRecordEnd

                guard method == Self.methodStored || method == Self.methodDeflate else {
                    throw .invalidArchive("Unsupported compression method \(method) for '\(path)'")
                }

                guard let compSize = Int(exactly: resolved64.compSize),
                      let uncompSize = Int(exactly: resolved64.uncompSize),
                      let localOffset = Int(exactly: resolved64.localOffset),
                      compSize >= 0, uncompSize >= 0 else {
                    throw .invalidArchive("ZIP entry size or offset exceeds platform address space")
                }

                if method == Self.methodStored && compSize != uncompSize {
                    throw .invalidArchive("Stored entry '\(path)' size mismatch (\(compSize) != \(uncompSize))")
                }

                if uncompSize > limits.maxEntryUncompressedSize {
                    throw .securityLimitExceeded(
                        "Entry '\(path)' uncompressed size (\(uncompSize) bytes) exceeds limit of \(limits.maxEntryUncompressedSize) bytes"
                    )
                }
                let (projectedTotal, totalOverflow) = totalUncompressed.addingReportingOverflow(uncompSize)
                if totalOverflow || projectedTotal > limits.maxTotalUncompressedSize {
                    throw .securityLimitExceeded(
                        "Total uncompressed size exceeds limit of \(limits.maxTotalUncompressedSize) bytes"
                    )
                }

                if method == Self.methodDeflate && limits.maxCompressionRatio > 0 {
                    let effectiveComp = max(compSize, 1)
                    let (entryLimit, entryOv) = effectiveComp.multipliedReportingOverflow(by: limits.maxCompressionRatio)
                    if !entryOv && uncompSize > Self.entryRatioGraceBytes && uncompSize > entryLimit {
                        throw .securityLimitExceeded(
                            "Compression ratio exceeds maximum allowed ratio of \(limits.maxCompressionRatio):1"
                        )
                    }

                    let (newDeflateComp, ov1) = totalDeflateCompressed.addingReportingOverflow(compSize)
                    let (newDeflateUncomp, ov2) = totalDeflateUncompressed.addingReportingOverflow(uncompSize)
                    if ov1 || ov2 {
                        throw .securityLimitExceeded("Cumulative DEFLATE size overflow")
                    }
                    totalDeflateCompressed = newDeflateComp
                    totalDeflateUncompressed = newDeflateUncomp

                    let (archiveLimit, archOv) = max(totalDeflateCompressed, 1)
                        .multipliedReportingOverflow(by: limits.maxCompressionRatio)
                    if !archOv
                        && totalDeflateUncompressed > Self.archiveRatioGraceBytes
                        && totalDeflateUncompressed > archiveLimit {
                        throw .securityLimitExceeded(
                            "Archive compression ratio exceeds maximum allowed ratio of \(limits.maxCompressionRatio):1"
                        )
                    }
                }

                if !seenLocalOffsets.insert(localOffset).inserted {
                    throw .invalidArchive("Duplicate local header offset in ZIP central directory")
                }
                guard localOffset >= 0, localOffset + 30 <= cdOffset else {
                    throw .invalidArchive("Local file header offset out of bounds for '\(path)'")
                }
                guard Self.readUInt32LE(raw, at: localOffset) == Self.localHeaderSignature else {
                    throw .invalidArchive("Invalid local file header signature for '\(path)'")
                }

                let localFlags = Self.readUInt16LE(raw, at: localOffset + 6)
                if (localFlags & Self.encryptedFlagsMask) != 0 {
                    throw .encryptedDocument("Encrypted ZIP entries are not supported")
                }

                let localMethod = Self.readUInt16LE(raw, at: localOffset + 8)
                guard localMethod == method else {
                    throw .invalidArchive("Compression method mismatch between local and central header for '\(path)'")
                }

                let localNameLen = Int(Self.readUInt16LE(raw, at: localOffset + 26))
                let localExtraLen = Int(Self.readUInt16LE(raw, at: localOffset + 28))
                let dataStart = localOffset + 30 + localNameLen + localExtraLen
                let (dataEnd, endOverflow) = dataStart.addingReportingOverflow(compSize)
                guard !endOverflow, dataStart >= 0, dataEnd <= cdOffset else {
                    throw .invalidArchive("Compressed data range out of bounds for '\(path)'")
                }

                localRanges.append((start: localOffset, end: dataEnd))
                totalUncompressed = projectedTotal

                let baseIndex = data.startIndex
                let rawSlice: Data = compSize > 0
                    ? data[(baseIndex + dataStart)..<(baseIndex + dataEnd)]
                    : Data()
                let slice = CompressedEntrySlice(
                    rawCompressed: rawSlice,
                    method: method,
                    crc32: expectedCRC,
                    uncompressedSize: uncompSize,
                    maxCompressionRatio: limits.maxCompressionRatio
                )
                result.append(
                    ZIPEntry(
                        path: path,
                        payload: .compressed(slice),
                        compress: method == Self.methodDeflate
                    )
                )
            }

            guard cursor == cdEnd else {
                throw .invalidArchive("Central directory size does not match parsed entries")
            }

            // Ensure no local header + compressed payload intervals overlap.
            if localRanges.count > 1 {
                localRanges.sort { $0.start < $1.start }
                for idx in 1..<localRanges.count where localRanges[idx - 1].end > localRanges[idx].start {
                    throw .invalidArchive("Overlapping local file entry ranges in ZIP archive")
                }
            }

            return result
        }

        self.entries = parsedEntries
    }

    public func serialize(
        deterministicTimestamps: Bool = true,
        forceZIP64: Bool = false,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Data {
        if entries.count > limits.maxEntryCount {
            throw .securityLimitExceeded(
                "Entry count (\(entries.count)) exceeds maximum limit of \(limits.maxEntryCount)"
            )
        }

        let (dosTime, dosDate) = deterministicTimestamps
            ? (Self.deterministicDOSTime, Self.deterministicDOSDate)
            : Self.dosTimestamp(for: Date())

        struct CentralRecord {
            var pathBytes: [UInt8]
            var flags: UInt16
            var method: UInt16
            var crc: UInt32
            var compressedSize: UInt64
            var uncompressedSize: UInt64
            var localHeaderOffset: UInt64
            var usedLocalZIP64: Bool
        }

        var output = Data()
        var centralRecords: [CentralRecord] = []
        centralRecords.reserveCapacity(entries.count)
        var totalUncompressed = 0

        for entry in entries {
            try Self.validateEntryPath(entry.path)

            let pathBytes = Array(entry.path.utf8)
            guard pathBytes.count <= Int(UInt16.max) else {
                throw .invalidArchive("Entry path exceeds maximum 65535-byte ZIP filename limit")
            }

            let uncompSize: Int
            let crc: UInt32
            let method: UInt16
            let payload: Data

            switch entry.payload {
            case .compressed(let slice):
                uncompSize = slice.uncompressedSize
                crc = slice.crc32
                method = slice.method
                payload = slice.rawCompressed

            case .uncompressed(let rawBytes):
                uncompSize = rawBytes.count
                crc = CRC32.checksum(rawBytes)
                method = entry.compress ? Self.methodDeflate : Self.methodStored
                payload = entry.compress ? try Compression.deflate(rawBytes) : rawBytes
            }

            if uncompSize > limits.maxEntryUncompressedSize {
                throw .securityLimitExceeded(
                    "Entry '\(entry.path)' uncompressed size (\(uncompSize) bytes) exceeds limit of \(limits.maxEntryUncompressedSize) bytes"
                )
            }
            let (newTotal, totalOverflow) = totalUncompressed.addingReportingOverflow(uncompSize)
            if totalOverflow || newTotal > limits.maxTotalUncompressedSize {
                throw .securityLimitExceeded(
                    "Total uncompressed size exceeds limit of \(limits.maxTotalUncompressedSize) bytes"
                )
            }
            totalUncompressed = newTotal

            let localHeaderOffset = UInt64(output.count)
            let compSize64 = UInt64(payload.count)
            let uncompSize64 = UInt64(uncompSize)
            let needsLocalZIP64 = forceZIP64
                || compSize64 >= UInt64(UInt32.max)
                || uncompSize64 >= UInt64(UInt32.max)

            let isNonASCII = pathBytes.contains { $0 >= 0x80 }
            let flags: UInt16 = isNonASCII ? Self.utf8LanguageFlag : 0
            let versionNeeded: UInt16 = needsLocalZIP64 ? 45 : ((method == Self.methodDeflate) ? 20 : 10)

            var localExtra = Data()
            if needsLocalZIP64 {
                Self.appendUInt16LE(0x0001, to: &localExtra)
                Self.appendUInt16LE(16, to: &localExtra)
                Self.appendUInt64LE(uncompSize64, to: &localExtra)
                Self.appendUInt64LE(compSize64, to: &localExtra)
            }

            // Local file header (30 bytes)
            Self.appendUInt32LE(Self.localHeaderSignature, to: &output)
            Self.appendUInt16LE(versionNeeded, to: &output)
            Self.appendUInt16LE(flags, to: &output)
            Self.appendUInt16LE(method, to: &output)
            Self.appendUInt16LE(dosTime, to: &output)
            Self.appendUInt16LE(dosDate, to: &output)
            Self.appendUInt32LE(crc, to: &output)
            Self.appendUInt32LE(needsLocalZIP64 ? 0xFFFF_FFFF : UInt32(compSize64), to: &output)
            Self.appendUInt32LE(needsLocalZIP64 ? 0xFFFF_FFFF : UInt32(uncompSize64), to: &output)
            Self.appendUInt16LE(UInt16(pathBytes.count), to: &output)
            Self.appendUInt16LE(UInt16(localExtra.count), to: &output)
            output.append(contentsOf: pathBytes)
            output.append(localExtra)
            output.append(payload)

            if output.count > limits.maxArchiveSize {
                throw .securityLimitExceeded(
                    "Serialized archive exceeds maximum size limit of \(limits.maxArchiveSize) bytes"
                )
            }

            centralRecords.append(
                CentralRecord(
                    pathBytes: pathBytes,
                    flags: flags,
                    method: method,
                    crc: crc,
                    compressedSize: compSize64,
                    uncompressedSize: uncompSize64,
                    localHeaderOffset: localHeaderOffset,
                    usedLocalZIP64: needsLocalZIP64
                )
            )
        }

        let cdOffset64 = UInt64(output.count)

        for record in centralRecords {
            let needUncomp64 = forceZIP64 || record.uncompressedSize >= UInt64(UInt32.max)
            let needComp64 = forceZIP64 || record.compressedSize >= UInt64(UInt32.max)
            let needOffset64 = forceZIP64 || record.localHeaderOffset >= UInt64(UInt32.max)
            let needsCDZIP64 = needUncomp64 || needComp64 || needOffset64

            var cdExtra = Data()
            if needsCDZIP64 {
                var payload64 = Data()
                if needUncomp64 { Self.appendUInt64LE(record.uncompressedSize, to: &payload64) }
                if needComp64 { Self.appendUInt64LE(record.compressedSize, to: &payload64) }
                if needOffset64 { Self.appendUInt64LE(record.localHeaderOffset, to: &payload64) }
                Self.appendUInt16LE(0x0001, to: &cdExtra)
                Self.appendUInt16LE(UInt16(payload64.count), to: &cdExtra)
                cdExtra.append(payload64)
            }

            let versionNeeded: UInt16 = (needsCDZIP64 || record.usedLocalZIP64)
                ? 45
                : ((record.method == Self.methodDeflate) ? 20 : 10)
            Self.appendUInt32LE(Self.centralDirSignature, to: &output)
            Self.appendUInt16LE(versionNeeded, to: &output)
            Self.appendUInt16LE(versionNeeded, to: &output)
            Self.appendUInt16LE(record.flags, to: &output)
            Self.appendUInt16LE(record.method, to: &output)
            Self.appendUInt16LE(dosTime, to: &output)
            Self.appendUInt16LE(dosDate, to: &output)
            Self.appendUInt32LE(record.crc, to: &output)
            Self.appendUInt32LE(needComp64 ? 0xFFFF_FFFF : UInt32(record.compressedSize), to: &output)
            Self.appendUInt32LE(needUncomp64 ? 0xFFFF_FFFF : UInt32(record.uncompressedSize), to: &output)
            Self.appendUInt16LE(UInt16(record.pathBytes.count), to: &output)
            Self.appendUInt16LE(UInt16(cdExtra.count), to: &output)
            Self.appendUInt16LE(0, to: &output)
            Self.appendUInt16LE(0, to: &output)
            Self.appendUInt16LE(0, to: &output)
            Self.appendUInt32LE(0, to: &output)
            Self.appendUInt32LE(needOffset64 ? 0xFFFF_FFFF : UInt32(record.localHeaderOffset), to: &output)
            output.append(contentsOf: record.pathBytes)
            output.append(cdExtra)
        }

        let cdByteCount64 = UInt64(output.count) - cdOffset64
        let needsArchiveZIP64 = forceZIP64
            || centralRecords.count >= Int(UInt16.max)
            || cdOffset64 >= UInt64(UInt32.max)
            || cdByteCount64 >= UInt64(UInt32.max)

        if needsArchiveZIP64 {
            let zip64EOCDOffset = UInt64(output.count)
            Self.appendUInt32LE(Self.zip64EOCDSignature, to: &output)
            Self.appendUInt64LE(44, to: &output)
            Self.appendUInt16LE(45, to: &output)
            Self.appendUInt16LE(45, to: &output)
            Self.appendUInt32LE(0, to: &output)
            Self.appendUInt32LE(0, to: &output)
            Self.appendUInt64LE(UInt64(centralRecords.count), to: &output)
            Self.appendUInt64LE(UInt64(centralRecords.count), to: &output)
            Self.appendUInt64LE(cdByteCount64, to: &output)
            Self.appendUInt64LE(cdOffset64, to: &output)

            Self.appendUInt32LE(Self.zip64LocatorSignature, to: &output)
            Self.appendUInt32LE(0, to: &output)
            Self.appendUInt64LE(zip64EOCDOffset, to: &output)
            Self.appendUInt32LE(1, to: &output)
        }

        let eocdEntries16: UInt16 = centralRecords.count >= Int(UInt16.max) || forceZIP64
            ? 0xFFFF : UInt16(centralRecords.count)
        let eocdSize32: UInt32 = cdByteCount64 >= UInt64(UInt32.max) || forceZIP64
            ? 0xFFFF_FFFF : UInt32(cdByteCount64)
        let eocdOffset32: UInt32 = cdOffset64 >= UInt64(UInt32.max) || forceZIP64
            ? 0xFFFF_FFFF : UInt32(cdOffset64)

        Self.appendUInt32LE(Self.eocdSignature, to: &output)
        Self.appendUInt16LE(0, to: &output)
        Self.appendUInt16LE(0, to: &output)
        Self.appendUInt16LE(eocdEntries16, to: &output)
        Self.appendUInt16LE(eocdEntries16, to: &output)
        Self.appendUInt32LE(eocdSize32, to: &output)
        Self.appendUInt32LE(eocdOffset32, to: &output)
        Self.appendUInt16LE(0, to: &output)

        if output.count > limits.maxArchiveSize {
            throw .securityLimitExceeded(
                "Serialized archive size (\(output.count) bytes) exceeds limit of \(limits.maxArchiveSize) bytes"
            )
        }

        return output
    }

    public subscript(path: String) -> Data? {
        let query = Self.normalizeLookupPath(path)
        for entry in entries where Self.normalizeLookupPath(entry.path) == query {
            return entry.data
        }
        for entry in entries where Self.asciiEqualsIgnoreCase(Self.normalizeLookupPath(entry.path), query) {
            return entry.data
        }
        return nil
    }

    static func validateEntryPath(_ path: String) throws(OfficeError) {
        for byte in path.utf8 {
            if byte == 0 {
                throw .securityLimitExceeded("ZIP entry path contains null byte")
            }
            if byte < 0x20 {
                throw .securityLimitExceeded("ZIP entry path contains control character")
            }
            if byte == 0x3A { // ':'
                throw .securityLimitExceeded("Drive or scheme colon is not permitted in ZIP entry path '\(path)'")
            }
        }
        if path.hasPrefix("\\\\") {
            throw .securityLimitExceeded("UNC path is not permitted in ZIP entry path '\(path)'")
        }
        let segments = path.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }
        if segments.contains("..") {
            throw .securityLimitExceeded("Unsafe '..' segment in ZIP entry path '\(path)'")
        }
    }

    static func stripLeadingSlashes(_ path: String) -> String {
        var idx = path.startIndex
        while idx < path.endIndex && (path[idx] == "/" || path[idx] == "\\") {
            idx = path.index(after: idx)
        }
        return idx == path.startIndex ? path : String(path[idx...])
    }

    private static func normalizeLookupPath(_ path: String) -> String {
        let stripped = stripLeadingSlashes(path)
        guard stripped.utf8.contains(0x5C) else { return stripped }
        return stripped.replacingOccurrences(of: "\\", with: "/")
    }

    static func asciiEqualsIgnoreCase(_ lhs: String, _ rhs: String) -> Bool {
        let a = lhs.utf8
        let b = rhs.utf8
        guard a.count == b.count else { return false }
        var i1 = a.startIndex
        var i2 = b.startIndex
        while i1 != a.endIndex {
            let c1 = a[i1]
            let c2 = b[i2]
            let lower1 = (c1 >= 0x41 && c1 <= 0x5A) ? (c1 + 32) : c1
            let lower2 = (c2 >= 0x41 && c2 <= 0x5A) ? (c2 + 32) : c2
            if lower1 != lower2 {
                return false
            }
            a.formIndex(after: &i1)
            b.formIndex(after: &i2)
        }
        return true
    }

    static func asciiLowercased(_ string: String) -> String {
        var hasUpper = false
        for byte in string.utf8 where byte >= 0x41 && byte <= 0x5A {
            hasUpper = true
            break
        }
        if !hasUpper { return string }
        var bytes = Array(string.utf8)
        for idx in bytes.indices where bytes[idx] >= 0x41 && bytes[idx] <= 0x5A {
            bytes[idx] += 32
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private struct EOCDResolution {
        var entryCount: Int
        var cdSize: Int
        var cdOffset: Int
    }

    private static func resolveEOCD(
        _ raw: UnsafeRawBufferPointer,
        eocdOffset: Int
    ) throws(OfficeError) -> EOCDResolution {
        let diskNumber = readUInt16LE(raw, at: eocdOffset + 4)
        let cdDiskNumber = readUInt16LE(raw, at: eocdOffset + 6)
        let diskEntries16 = readUInt16LE(raw, at: eocdOffset + 8)
        let totalEntries16 = readUInt16LE(raw, at: eocdOffset + 10)
        let cdSize32 = readUInt32LE(raw, at: eocdOffset + 12)
        let cdOffset32 = readUInt32LE(raw, at: eocdOffset + 16)

        let entryCount: Int
        let cdSize: Int
        let cdOffset: Int
        var centralDirLimitOffset = eocdOffset

        if eocdOffset >= 20 && readUInt32LE(raw, at: eocdOffset - 20) == zip64LocatorSignature {
            let locatorOffset = eocdOffset - 20
            let z64Disk = readUInt32LE(raw, at: locatorOffset + 4)
            let z64EOCDOffset64 = readUInt64LE(raw, at: locatorOffset + 8)
            let totalDisks = readUInt32LE(raw, at: locatorOffset + 16)
            if z64Disk != 0 || (totalDisks != 0 && totalDisks != 1) {
                throw .invalidArchive("Multi-disk ZIP64 archives are not supported")
            }
            guard let z64Offset = Int(exactly: z64EOCDOffset64),
                  z64Offset >= 0,
                  z64Offset + 56 <= locatorOffset,
                  readUInt32LE(raw, at: z64Offset) == zip64EOCDSignature else {
                throw .invalidArchive("Invalid or truncated ZIP64 end of central directory record")
            }
            let z64RecordSize = readUInt64LE(raw, at: z64Offset + 4)
            guard z64RecordSize >= 44,
                  let totalZ64Bytes = Int(exactly: z64RecordSize + 12),
                  z64Offset + totalZ64Bytes <= locatorOffset else {
                throw .invalidArchive("Invalid ZIP64 end of central directory record size")
            }

            let z64DiskNum = readUInt32LE(raw, at: z64Offset + 16)
            let z64CDDiskNum = readUInt32LE(raw, at: z64Offset + 20)
            let z64DiskEntries = readUInt64LE(raw, at: z64Offset + 24)
            let z64TotalEntries = readUInt64LE(raw, at: z64Offset + 32)
            let z64CDSize = readUInt64LE(raw, at: z64Offset + 40)
            let z64CDOffset = readUInt64LE(raw, at: z64Offset + 48)

            if z64DiskNum != 0 || z64CDDiskNum != 0 || z64DiskEntries != z64TotalEntries {
                throw .invalidArchive("Multi-disk ZIP64 archives are not supported")
            }
            guard let ec = Int(exactly: z64TotalEntries),
                  let cs = Int(exactly: z64CDSize),
                  let co = Int(exactly: z64CDOffset) else {
                throw .invalidArchive("ZIP64 central directory exceeds platform address space")
            }
            entryCount = ec
            cdSize = cs
            cdOffset = co
            centralDirLimitOffset = z64Offset
        } else {
            if diskNumber != 0 || cdDiskNumber != 0 || diskEntries16 != totalEntries16 {
                throw .invalidArchive("Multi-disk ZIP archives are not supported")
            }
            if totalEntries16 == 0xFFFF || cdSize32 == 0xFFFF_FFFF || cdOffset32 == 0xFFFF_FFFF {
                throw .invalidArchive("Missing ZIP64 locator for 0xFFFF/0xFFFFFFFF EOCD fields")
            }
            guard let cs = Int(exactly: cdSize32), let co = Int(exactly: cdOffset32) else {
                throw .invalidArchive("Central directory bounds exceed platform address space")
            }
            entryCount = Int(totalEntries16)
            cdSize = cs
            cdOffset = co
        }

        guard cdOffset >= 0, cdSize >= 0,
              cdOffset <= centralDirLimitOffset,
              cdSize <= centralDirLimitOffset - cdOffset else {
            throw .invalidArchive("Central directory bounds are out of range")
        }

        if entryCount > 0 {
            guard cdSize >= 46,
                  readUInt32LE(raw, at: cdOffset) == centralDirSignature else {
                throw .invalidArchive("Invalid central directory file header signature")
            }
        }

        return EOCDResolution(entryCount: entryCount, cdSize: cdSize, cdOffset: cdOffset)
    }

    // MARK: - OLE2 / MS-CFB Directory Inspection

    private static func classifyOLE2Container(
        _ raw: UnsafeRawBufferPointer,
        fullData: Data
    ) throws(OfficeError) {
        guard raw.count >= 512 else {
            throw .invalidArchive("Truncated OLE2 Compound File Binary header (< 512 bytes)")
        }

        let majorVersion = readUInt16LE(raw, at: 0x1A)
        let byteOrder = readUInt16LE(raw, at: 0x1C)
        let sectorShift = Int(readUInt16LE(raw, at: 0x1E))

        if byteOrder == 0xFFFE && ((majorVersion == 3 && sectorShift == 9) || (majorVersion == 4 && sectorShift == 12)) {
            let sectorSize = 1 << sectorShift
            let maxSectors = raw.count / sectorSize

            func sectorOffset(_ secID: UInt32) -> Int? {
                guard secID < 0xFFFF_FFFA else { return nil }
                let (off, ov) = (Int(secID) + 1).multipliedReportingOverflow(by: sectorSize)
                guard !ov, off >= 0, off + sectorSize <= raw.count else { return nil }
                return off
            }

            // Collect DIFAT (109 header entries + optional DIFAT sector chain)
            var difat: [UInt32] = []
            difat.reserveCapacity(128)
            for pos in stride(from: 0x4C, to: 0x200, by: 4) {
                let sec = readUInt32LE(raw, at: pos)
                if sec != 0xFFFF_FFFF {
                    difat.append(sec)
                }
            }

            var difatSec = readUInt32LE(raw, at: 0x44)
            let numDIFATSectors = min(Int(readUInt32LE(raw, at: 0x48)), maxSectors)
            var visitedDIFAT = 0
            while difatSec != 0xFFFF_FFFE && difatSec != 0xFFFF_FFFF && visitedDIFAT < numDIFATSectors {
                guard let off = sectorOffset(difatSec) else {
                    throw .invalidArchive("Truncated OLE2 DIFAT sector")
                }
                for pos in stride(from: off, to: off + sectorSize - 4, by: 4) {
                    let sec = readUInt32LE(raw, at: pos)
                    if sec != 0xFFFF_FFFF {
                        difat.append(sec)
                    }
                }
                difatSec = readUInt32LE(raw, at: off + sectorSize - 4)
                visitedDIFAT += 1
            }

            let entriesPerFAT = sectorSize / 4
            func nextFATSector(_ secID: UInt32) -> UInt32? {
                let idx = Int(secID) / entriesPerFAT
                guard idx >= 0, idx < difat.count,
                      let fatOff = sectorOffset(difat[idx]) else {
                    return nil
                }
                let slotOff = (Int(secID) % entriesPerFAT) * 4
                return readUInt32LE(raw, at: fatOff + slotOff)
            }

            var dirSec = readUInt32LE(raw, at: 0x30)
            var visitedDir = 0
            while dirSec != 0xFFFF_FFFE && dirSec != 0xFFFF_FFFF {
                guard visitedDir < maxSectors else {
                    throw .invalidArchive("Cyclic OLE2 directory sector chain")
                }
                guard let dirOff = sectorOffset(dirSec) else {
                    throw .invalidArchive("Truncated OLE2 directory sector")
                }
                visitedDir += 1

                for entryPos in stride(from: dirOff, to: dirOff + sectorSize, by: 128) {
                    let cbName = Int(readUInt16LE(raw, at: entryPos + 64))
                    let objType = raw[entryPos + 66]
                    guard objType == 1 || objType == 2 || objType == 5,
                          cbName >= 2, cbName <= 64, (cbName & 1) == 0 else {
                        continue
                    }
                    let unitCount = cbName / 2
                    var utf16Units: [UInt16] = []
                    utf16Units.reserveCapacity(unitCount)
                    for u in 0..<unitCount {
                        let code = readUInt16LE(raw, at: entryPos + u * 2)
                        if code == 0 { break }
                        utf16Units.append(code)
                    }
                    let name = String(decoding: utf16Units, as: UTF16.self)
                    if asciiEqualsIgnoreCase(name, "EncryptedPackage")
                        || asciiEqualsIgnoreCase(name, "EncryptionInfo")
                        || asciiEqualsIgnoreCase(name, "\u{0006}DataSpaces")
                        || asciiEqualsIgnoreCase(name, "DRMEncryptedDataSpace") {
                        throw .encryptedDocument("Password-encrypted OOXML Compound File container (MS-OFFCRYPTO)")
                    }
                }

                guard let nextSec = nextFATSector(dirSec) else {
                    throw .invalidArchive("Truncated OLE2 FAT sector")
                }
                dirSec = nextSec
            }

            guard visitedDir > 0 else {
                throw .invalidArchive("Invalid OLE2 directory sector chain")
            }
            throw .legacyBinaryFormat("OLE2 Compound File Binary (.doc/.xls/.ppt) is not an OOXML ZIP package")
        }

        // Synthetic CFB fallback when header byteOrder is uninitialized (e.g., synthetic test containers >= 512 bytes)
        if containsOLE2UTF16Marker(fullData, marker: "EncryptedPackage")
            || containsOLE2UTF16Marker(fullData, marker: "EncryptionInfo") {
            throw .encryptedDocument("Password-encrypted OOXML Compound File container (MS-OFFCRYPTO)")
        }
        throw .legacyBinaryFormat("OLE2 Compound File Binary (.doc/.xls/.ppt) is not an OOXML ZIP package")
    }

    private static func containsOLE2UTF16Marker(_ data: Data, marker: String) -> Bool {
        var needle = Data()
        for scalar in marker.utf16 {
            needle.append(UInt8(scalar & 0xFF))
            needle.append(UInt8((scalar >> 8) & 0xFF))
        }
        return data.range(of: needle) != nil
    }

    // MARK: - Entry Path Decoding & ZIP64 Extra Fields

    private static func decodeEntryPath(
        _ nameBytes: UnsafeRawBufferPointer,
        rawArchive: UnsafeRawBufferPointer,
        extraOffset: Int,
        extraLength: Int,
        isUTF8FlagSet: Bool
    ) throws(OfficeError) -> String {
        // 1. Check Info-ZIP Unicode Path Extra Field (0x7075): version(1) + nameCRC32(4) + utf8Name
        if let unicodeExtra = resolveUnicodePathExtraField(
            rawArchive,
            offset: extraOffset,
            length: extraLength,
            originalNameBytes: nameBytes
        ) {
            return unicodeExtra
        }

        let count = nameBytes.count
        if count == 0 {
            return ""
        }
        guard let base = nameBytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
            return ""
        }
        let buf = UnsafeBufferPointer(start: base, count: count)

        // 2. Pure ASCII fast path (valid regardless of Bit 11)
        var allASCII = true
        for byte in buf where byte >= 0x80 {
            allASCII = false
            break
        }
        if allASCII {
            return String(decoding: buf, as: UTF8.self)
        }

        // 3. Bit 11 set -> strict UTF-8
        if isUTF8FlagSet {
            guard let strictUTF8 = decodeStrictUTF8(buf) else {
                throw .invalidArchive("Invalid UTF-8 filename encoding in ZIP entry")
            }
            return strictUTF8
        }

        // 4. Bit 11 unset -> try strict UTF-8 if valid, otherwise IBM CP437
        if let validUTF8 = decodeStrictUTF8(buf) {
            return validUTF8
        }
        var utf16: [UInt16] = []
        utf16.reserveCapacity(count)
        for byte in buf {
            if byte < 0x80 {
                utf16.append(UInt16(byte))
            } else {
                utf16.append(cp437HighTable[Int(byte - 0x80)])
            }
        }
        return String(decoding: utf16, as: UTF16.self)
    }

    private static func resolveUnicodePathExtraField(
        _ raw: UnsafeRawBufferPointer,
        offset: Int,
        length: Int,
        originalNameBytes: UnsafeRawBufferPointer
    ) -> String? {
        guard length >= 9 else { return nil }
        let expectedCRC = CRC32.checksum(originalNameBytes)
        var pos = offset
        let end = offset + length
        while pos + 4 <= end {
            let headerID = readUInt16LE(raw, at: pos)
            let fieldSize = Int(readUInt16LE(raw, at: pos + 2))
            let fieldStart = pos + 4
            let fieldEnd = fieldStart + fieldSize
            guard fieldEnd <= end else { break }
            if headerID == 0x7075 && fieldSize >= 5 && raw[fieldStart] == 1 {
                let storedCRC = readUInt32LE(raw, at: fieldStart + 1)
                if storedCRC == expectedCRC {
                    let utf8Slice = UnsafeRawBufferPointer(rebasing: raw[(fieldStart + 5)..<fieldEnd])
                    if !utf8Slice.contains(0),
                       let base = utf8Slice.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                        let buf = UnsafeBufferPointer(start: base, count: utf8Slice.count)
                        if let str = decodeStrictUTF8(buf) {
                            return str
                        }
                    }
                }
            }
            pos = fieldEnd
        }
        return nil
    }

    private static func decodeStrictUTF8(_ buf: UnsafeBufferPointer<UInt8>) -> String? {
        var idx = 0
        let count = buf.count
        while idx < count {
            let b0 = buf[idx]
            if b0 < 0x80 {
                idx += 1
            } else if b0 >= 0xC2 && b0 <= 0xDF {
                guard idx + 1 < count, (buf[idx + 1] & 0xC0) == 0x80 else { return nil }
                idx += 2
            } else if b0 >= 0xE0 && b0 <= 0xEF {
                guard idx + 2 < count else { return nil }
                let b1 = buf[idx + 1]
                let b2 = buf[idx + 2]
                guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80 else { return nil }
                if b0 == 0xE0 && b1 < 0xA0 { return nil }
                if b0 == 0xED && b1 >= 0xA0 { return nil }
                idx += 3
            } else if b0 >= 0xF0 && b0 <= 0xF4 {
                guard idx + 3 < count else { return nil }
                let b1 = buf[idx + 1]
                let b2 = buf[idx + 2]
                let b3 = buf[idx + 3]
                guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80, (b3 & 0xC0) == 0x80 else { return nil }
                if b0 == 0xF0 && b1 < 0x90 { return nil }
                if b0 == 0xF4 && b1 >= 0x90 { return nil }
                idx += 4
            } else {
                return nil
            }
        }
        return String(decoding: buf, as: UTF8.self)
    }

    private static func resolveZIP64ExtraField(
        _ raw: UnsafeRawBufferPointer,
        offset: Int,
        length: Int,
        uncompSize32: UInt32,
        compSize32: UInt32,
        localOffset32: UInt32,
        diskStart16: UInt16
    ) throws(OfficeError) -> (uncompSize: UInt64, compSize: UInt64, localOffset: UInt64, diskStart: UInt32) {
        let needUncomp = uncompSize32 == 0xFFFF_FFFF
        let needComp = compSize32 == 0xFFFF_FFFF
        let needOffset = localOffset32 == 0xFFFF_FFFF
        let needDisk = diskStart16 == 0xFFFF

        if !needUncomp && !needComp && !needOffset && !needDisk {
            return (UInt64(uncompSize32), UInt64(compSize32), UInt64(localOffset32), UInt32(diskStart16))
        }

        let requiredBytes = (needUncomp ? 8 : 0)
            + (needComp ? 8 : 0)
            + (needOffset ? 8 : 0)
            + (needDisk ? 4 : 0)

        var pos = offset
        let end = offset + length
        while pos + 4 <= end {
            let headerID = readUInt16LE(raw, at: pos)
            let fieldSize = Int(readUInt16LE(raw, at: pos + 2))
            let fieldStart = pos + 4
            let fieldEnd = fieldStart + fieldSize
            guard fieldEnd <= end else {
                throw .invalidArchive("Truncated extra field in ZIP central directory")
            }
            if headerID == 0x0001 {
                var uncomp = UInt64(uncompSize32)
                var comp = UInt64(compSize32)
                var loc = UInt64(localOffset32)
                var disk = UInt32(diskStart16)

                // Handle non-strict writers that always emit a fixed 24- or 28-byte 0x0001 block
                // (uncomp64 + comp64 + offset64 [+ disk32]) even when some 32-bit fields < 0xFFFFFFFF.
                if fieldSize >= 24 && requiredBytes < 24 && (!needUncomp || !needComp) {
                    if needUncomp { uncomp = readUInt64LE(raw, at: fieldStart) }
                    if needComp { comp = readUInt64LE(raw, at: fieldStart + 8) }
                    if needOffset { loc = readUInt64LE(raw, at: fieldStart + 16) }
                    if needDisk {
                        guard fieldSize >= 28 else { throw .invalidArchive("Truncated ZIP64 disk start") }
                        disk = readUInt32LE(raw, at: fieldStart + 24)
                    }
                    return (uncomp, comp, loc, disk)
                }

                var cursor = fieldStart
                if needUncomp {
                    guard cursor + 8 <= fieldEnd else { throw .invalidArchive("Truncated ZIP64 uncompressed size") }
                    uncomp = readUInt64LE(raw, at: cursor)
                    cursor += 8
                }
                if needComp {
                    guard cursor + 8 <= fieldEnd else { throw .invalidArchive("Truncated ZIP64 compressed size") }
                    comp = readUInt64LE(raw, at: cursor)
                    cursor += 8
                }
                if needOffset {
                    guard cursor + 8 <= fieldEnd else { throw .invalidArchive("Truncated ZIP64 header offset") }
                    loc = readUInt64LE(raw, at: cursor)
                    cursor += 8
                }
                if needDisk {
                    guard cursor + 4 <= fieldEnd else { throw .invalidArchive("Truncated ZIP64 disk start") }
                    disk = readUInt32LE(raw, at: cursor)
                }
                return (uncomp, comp, loc, disk)
            }
            pos = fieldEnd
        }
        throw .invalidArchive("Missing required ZIP64 extra field (0x0001) for 0xFFFFFFFF entry size/offset")
    }

    private static func dosTimestamp(for date: Date) -> (time: UInt16, date: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = min(max(comps.year ?? 1980, 1980), 2107)
        let month = min(max(comps.month ?? 1, 1), 12)
        let day = min(max(comps.day ?? 1, 1), 31)
        let hour = min(max(comps.hour ?? 0, 0), 23)
        let minute = min(max(comps.minute ?? 0, 0), 59)
        let second = min(max(comps.second ?? 0, 0), 59)

        let dosDate = UInt16(((year - 1980) << 9) | (month << 5) | day)
        let dosTime = UInt16((hour << 11) | (minute << 5) | (second / 2))
        return (dosTime, dosDate)
    }

    private static func readUInt16LE(_ raw: UnsafeRawBufferPointer, at offset: Int) -> UInt16 {
        let b0 = UInt16(raw[offset])
        let b1 = UInt16(raw[offset + 1])
        return b0 | (b1 << 8)
    }

    private static func readUInt32LE(_ raw: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
        let b0 = UInt32(raw[offset])
        let b1 = UInt32(raw[offset + 1])
        let b2 = UInt32(raw[offset + 2])
        let b3 = UInt32(raw[offset + 3])
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }

    private static func readUInt64LE(_ raw: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(raw, at: offset))
        let hi = UInt64(readUInt32LE(raw, at: offset + 4))
        return lo | (hi << 32)
    }

    private static func appendUInt16LE(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    private static func appendUInt64LE(_ value: UInt64, to data: inout Data) {
        appendUInt32LE(UInt32(value & 0xFFFF_FFFF), to: &data)
        appendUInt32LE(UInt32((value >> 32) & 0xFFFF_FFFF), to: &data)
    }
}
