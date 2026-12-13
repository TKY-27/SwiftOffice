import Foundation

public struct ZIPEntry: Sendable, Equatable {
    public var path: String
    public var data: Data
    public var compress: Bool

    public init(path: String, data: Data, compress: Bool = true) {
        self.path = path
        self.data = data
        self.compress = compress
    }
}

public struct ZIPArchive: Sendable, Equatable {
    private static let localHeaderSignature: UInt32 = 0x0403_4B50
    private static let centralDirSignature: UInt32 = 0x0201_4B50
    private static let eocdSignature: UInt32 = 0x0605_4B50
    private static let zip64EOCDSignature: UInt32 = 0x0606_4B50
    private static let zip64LocatorSignature: UInt32 = 0x0706_4B50
    private static let ole2Signature: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]

    private static let methodStored: UInt16 = 0
    private static let methodDeflate: UInt16 = 8
    private static let utf8LanguageFlag: UInt16 = 1 << 11
    private static let encryptedFlagsMask: UInt16 = 0x0001 | 0x0040

    private static let deterministicDOSDate: UInt16 = 0x0021 // 1980-01-01
    private static let deterministicDOSTime: UInt16 = 0x0000 // 00:00:00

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

        // Detect OLE2 Compound File Binary (CFB) containers before ZIP EOCD scanning:
        // Microsoft Office stores password-encrypted OOXML files (`EncryptionInfo` + `EncryptedPackage`)
        // and legacy `.doc`/`.xls`/`.ppt` files in OLE2 containers.
        if data.count >= 8 {
            let prefix = Array(data.prefix(8))
            if prefix == Self.ole2Signature {
                if Self.containsOLE2UTF16Marker(data, marker: "EncryptedPackage")
                    || Self.containsOLE2UTF16Marker(data, marker: "EncryptionInfo") {
                    throw .encryptedDocument("Password-encrypted OOXML Compound File container (MS-OFFCRYPTO)")
                }
                throw .legacyBinaryFormat("OLE2 Compound File Binary (.doc/.xls/.ppt) is not an OOXML ZIP package")
            }
        }

        guard data.count >= 22 else {
            throw .invalidArchive("Archive is smaller than minimum 22-byte ZIP EOCD record")
        }

        let parsedEntries: [ZIPEntry] = try data.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(OfficeError) in
            let totalSize = raw.count
            let minEOCDOffset = max(0, totalSize - 65_557)
            var foundEOCDOffset: Int?

            var scan = totalSize - 22
            while scan >= minEOCDOffset {
                if Self.readUInt32LE(raw, at: scan) == Self.eocdSignature {
                    let commentLen = Int(Self.readUInt16LE(raw, at: scan + 20))
                    if scan + 22 + commentLen == totalSize {
                        foundEOCDOffset = scan
                        break
                    }
                }
                scan -= 1
            }

            guard let eocdOffset = foundEOCDOffset else {
                throw .invalidArchive("End of central directory record (EOCD) not found")
            }

            let diskNumber = Self.readUInt16LE(raw, at: eocdOffset + 4)
            let cdDiskNumber = Self.readUInt16LE(raw, at: eocdOffset + 6)
            let diskEntries16 = Self.readUInt16LE(raw, at: eocdOffset + 8)
            let totalEntries16 = Self.readUInt16LE(raw, at: eocdOffset + 10)
            let cdSize32 = Self.readUInt32LE(raw, at: eocdOffset + 12)
            let cdOffset32 = Self.readUInt32LE(raw, at: eocdOffset + 16)

            var entryCount: Int
            var cdSize: Int
            var cdOffset: Int
            var centralDirLimitOffset = eocdOffset

            if eocdOffset >= 20 && Self.readUInt32LE(raw, at: eocdOffset - 20) == Self.zip64LocatorSignature {
                let locatorOffset = eocdOffset - 20
                let z64Disk = Self.readUInt32LE(raw, at: locatorOffset + 4)
                let z64EOCDOffset64 = Self.readUInt64LE(raw, at: locatorOffset + 8)
                let totalDisks = Self.readUInt32LE(raw, at: locatorOffset + 16)
                if z64Disk != 0 || (totalDisks != 0 && totalDisks != 1) {
                    throw .invalidArchive("Multi-disk ZIP64 archives are not supported")
                }
                guard let z64Offset = Int(exactly: z64EOCDOffset64),
                      z64Offset >= 0,
                      z64Offset + 56 <= locatorOffset,
                      Self.readUInt32LE(raw, at: z64Offset) == Self.zip64EOCDSignature else {
                    throw .invalidArchive("Invalid or truncated ZIP64 end of central directory record")
                }
                let z64DiskNum = Self.readUInt32LE(raw, at: z64Offset + 16)
                let z64CDDiskNum = Self.readUInt32LE(raw, at: z64Offset + 20)
                let z64DiskEntries = Self.readUInt64LE(raw, at: z64Offset + 24)
                let z64TotalEntries = Self.readUInt64LE(raw, at: z64Offset + 32)
                let z64CDSize = Self.readUInt64LE(raw, at: z64Offset + 40)
                let z64CDOffset = Self.readUInt64LE(raw, at: z64Offset + 48)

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

            if entryCount > limits.maxEntryCount {
                throw .securityLimitExceeded(
                    "Archive entry count (\(entryCount)) exceeds maximum limit of \(limits.maxEntryCount)"
                )
            }

            guard cdOffset >= 0, cdSize >= 0,
                  cdOffset <= centralDirLimitOffset,
                  cdSize <= centralDirLimitOffset - cdOffset else {
                throw .invalidArchive("Central directory bounds are out of range")
            }

            let cdEnd = cdOffset + cdSize
            var result: [ZIPEntry] = []
            result.reserveCapacity(entryCount)
            var seenLocalOffsets = Set<Int>()
            seenLocalOffsets.reserveCapacity(entryCount)

            let archiveRatioGraceBytes = limits.maxCompressionRatio >= 200 ? 1_048_576 : 65_536
            let archiveRatioLimit: Int? = {
                guard limits.maxCompressionRatio > 0 else { return nil }
                let (product, overflow) = max(data.count, 1).multipliedReportingOverflow(by: limits.maxCompressionRatio)
                return overflow ? nil : product
            }()

            var cursor = cdOffset
            var totalUncompressed = 0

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
                let path = try Self.decodeEntryPath(nameBytes, isUTF8FlagSet: (flags & Self.utf8LanguageFlag) != 0)
                try Self.validateEntryPath(path)

                cursor = cdRecordEnd

                guard let compSize = Int(exactly: resolved64.compSize),
                      let uncompSize = Int(exactly: resolved64.uncompSize),
                      let localOffset = Int(exactly: resolved64.localOffset) else {
                    throw .invalidArchive("ZIP entry size or offset exceeds platform address space")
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

                let localNameLen = Int(Self.readUInt16LE(raw, at: localOffset + 26))
                let localExtraLen = Int(Self.readUInt16LE(raw, at: localOffset + 28))
                let dataStart = localOffset + 30 + localNameLen + localExtraLen
                let (dataEnd, endOverflow) = dataStart.addingReportingOverflow(compSize)
                guard !endOverflow, dataStart >= 0, dataEnd <= cdOffset else {
                    throw .invalidArchive("Compressed data range out of bounds for '\(path)'")
                }

                let payloadSlice: Data
                if compSize > 0, let base = raw.baseAddress {
                    payloadSlice = Data(bytes: base.advanced(by: dataStart), count: compSize)
                } else {
                    payloadSlice = Data()
                }

                let entryData: Data
                let isCompressed: Bool
                switch method {
                case Self.methodStored:
                    guard compSize == uncompSize else {
                        throw .invalidArchive("Stored entry '\(path)' size mismatch (\(compSize) != \(uncompSize))")
                    }
                    entryData = compSize == 0 ? Data() : payloadSlice
                    isCompressed = false

                case Self.methodDeflate:
                    let remainingTotalBudget = limits.maxTotalUncompressedSize - totalUncompressed
                    let maxAllowedForEntry = min(limits.maxEntryUncompressedSize, remainingTotalBudget)
                    entryData = try Compression.inflate(
                        payloadSlice,
                        maxUncompressedSize: maxAllowedForEntry,
                        maxCompressionRatio: limits.maxCompressionRatio
                    )
                    guard entryData.count == uncompSize else {
                        throw .invalidArchive(
                            "Decompressed size mismatch for '\(path)': expected \(uncompSize), got \(entryData.count)"
                        )
                    }
                    isCompressed = true

                default:
                    throw .invalidArchive("Unsupported compression method \(method) for '\(path)'")
                }

                let actualCRC = CRC32.checksum(entryData)
                guard actualCRC == expectedCRC else {
                    throw .invalidArchive(
                        "CRC-32 mismatch for '\(path)': expected \(String(format: "0x%08X", expectedCRC)), got \(String(format: "0x%08X", actualCRC))"
                    )
                }

                totalUncompressed = projectedTotal
                if let archiveRatioLimit, totalUncompressed > archiveRatioGraceBytes, totalUncompressed > archiveRatioLimit {
                    throw .securityLimitExceeded(
                        "Archive compression ratio exceeds maximum allowed ratio of \(limits.maxCompressionRatio):1"
                    )
                }
                result.append(ZIPEntry(path: path, data: entryData, compress: isCompressed))
            }

            guard cursor == cdEnd else {
                throw .invalidArchive("Central directory size does not match parsed entries")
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

            let uncompSize = entry.data.count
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

            let crc = CRC32.checksum(entry.data)
            let method: UInt16 = entry.compress ? Self.methodDeflate : Self.methodStored
            let payload: Data = entry.compress ? try Compression.deflate(entry.data) : entry.data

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
            Self.appendUInt16LE(versionNeeded, to: &output) // version made by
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
            Self.appendUInt16LE(0, to: &output) // file comment length
            Self.appendUInt16LE(0, to: &output) // disk number start
            Self.appendUInt16LE(0, to: &output) // internal file attributes
            Self.appendUInt32LE(0, to: &output) // external file attributes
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
            // ZIP64 End of Central Directory Record (56 bytes)
            Self.appendUInt32LE(Self.zip64EOCDSignature, to: &output)
            Self.appendUInt64LE(44, to: &output) // size of remaining record
            Self.appendUInt16LE(45, to: &output) // version made by
            Self.appendUInt16LE(45, to: &output) // version needed to extract
            Self.appendUInt32LE(0, to: &output)  // number of this disk
            Self.appendUInt32LE(0, to: &output)  // disk with start of central directory
            Self.appendUInt64LE(UInt64(centralRecords.count), to: &output)
            Self.appendUInt64LE(UInt64(centralRecords.count), to: &output)
            Self.appendUInt64LE(cdByteCount64, to: &output)
            Self.appendUInt64LE(cdOffset64, to: &output)

            // ZIP64 End of Central Directory Locator (20 bytes)
            Self.appendUInt32LE(Self.zip64LocatorSignature, to: &output)
            Self.appendUInt32LE(0, to: &output) // disk with ZIP64 EOCD
            Self.appendUInt64LE(zip64EOCDOffset, to: &output)
            Self.appendUInt32LE(1, to: &output) // total number of disks
        }

        // End of central directory record (22 bytes)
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
        let query = Self.stripLeadingSlashes(path)
        for entry in entries where Self.stripLeadingSlashes(entry.path) == query {
            return entry.data
        }
        for entry in entries where Self.asciiEqualsIgnoreCase(Self.stripLeadingSlashes(entry.path), query) {
            return entry.data
        }
        return nil
    }

    static func validateEntryPath(_ path: String) throws(OfficeError) {
        if path.utf8.contains(0) {
            throw .securityLimitExceeded("ZIP entry path contains null byte")
        }
        let segments = path.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }
        if segments.contains("..") {
            throw .securityLimitExceeded("Unsafe '..' segment in ZIP entry path '\(path)'")
        }
    }

    static func stripLeadingSlashes(_ path: String) -> String {
        var idx = path.startIndex
        while idx < path.endIndex && path[idx] == "/" {
            idx = path.index(after: idx)
        }
        return idx == path.startIndex ? path : String(path[idx...])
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

    private static func containsOLE2UTF16Marker(_ data: Data, marker: String) -> Bool {
        var needle = Data()
        for scalar in marker.utf16 {
            needle.append(UInt8(scalar & 0xFF))
            needle.append(UInt8((scalar >> 8) & 0xFF))
        }
        let scanRange = 0..<min(data.count, 131_072)
        return data.range(of: needle, options: [], in: scanRange) != nil
    }

    private static func decodeEntryPath(
        _ bytes: UnsafeRawBufferPointer,
        isUTF8FlagSet: Bool
    ) throws(OfficeError) -> String {
        let data = bytes.baseAddress.map { Data(bytes: $0, count: bytes.count) } ?? Data()
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if !isUTF8FlagSet, let latin1 = String(data: data, encoding: .isoLatin1) {
            return latin1
        }
        throw .invalidArchive("Invalid filename encoding in ZIP entry")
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
                var cursor = fieldStart
                var uncomp = UInt64(uncompSize32)
                var comp = UInt64(compSize32)
                var loc = UInt64(localOffset32)
                var disk = UInt32(diskStart16)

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
