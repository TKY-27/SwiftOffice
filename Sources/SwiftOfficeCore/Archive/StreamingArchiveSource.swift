import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Metadata for a single entry in a `StreamingZIPArchive`, parsed from the Central Directory
/// without loading or decompressing the archive payload into memory.
package struct StreamingZIPEntryMeta: Sendable, Equatable {
    package let path: String
    package let normalizedPath: String
    package let flags: UInt16
    package let method: UInt16
    package let crc32: UInt32
    package let compressedSize: UInt64
    package let uncompressedSize: UInt64
    package let localHeaderOffset: UInt64
}

/// Random-access, bounded-memory ZIP reader that parses only the Central Directory and
/// inflates entries incrementally in fixed-size chunks (default 64 KB).
package final class StreamingZIPArchive {
    enum BackingSource {
        #if !os(WASI)
        case file(url: URL, handle: FileHandle, size: UInt64)
        #endif
        case memory(Data)
    }

    static let localHeaderSignature: UInt32 = 0x0403_4B50
    static let centralDirSignature: UInt32 = 0x0201_4B50
    static let eocdSignature: UInt32 = 0x0605_4B50
    static let zip64EOCDSignature: UInt32 = 0x0606_4B50
    static let zip64LocatorSignature: UInt32 = 0x0706_4B50
    static let ole2SignatureLE: UInt64 = 0xE11A_B1A1_E011_CFD0
    static let encryptedFlagsMask: UInt16 = 0x0001 | 0x0040
    static let utf8LanguageFlag: UInt16 = 1 << 11

    static let entryRatioGraceBytes: UInt64 = 65_536
    static let archiveRatioGraceBytes: UInt64 = 262_144

    let backing: BackingSource
    package let limits: SecurityLimits
    package private(set) var orderedEntries: [StreamingZIPEntryMeta] = []
    var entriesByCanonicalKey: [String: StreamingZIPEntryMeta] = [:]

    package init(url: URL, limits: SecurityLimits = .standard) throws(OfficeError) {
        guard limits.maxArchiveSize >= 0 else {
            throw .securityLimitExceeded("Invalid negative maxArchiveSize (\(limits.maxArchiveSize))")
        }
        guard url.isFileURL else {
            throw .ioError("Only local file:// URLs are supported (received scheme '\(url.scheme ?? "nil")')")
        }
        #if os(WASI)
        self.backing = .memory(Data())
        self.limits = limits
        throw .ioError("FileHandle streaming is unavailable on WASI; use StreamingZIPArchive(data:limits:)")
        #else
        let fileSize = try Self.validateRegularLocalFileAndSize(at: url, maxArchiveSize: limits.maxArchiveSize)
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw .ioError("Failed to open archive '\(url.path)': \(error.localizedDescription)")
        }

        self.backing = .file(url: url, handle: handle, size: fileSize)
        self.limits = limits
        do throws(OfficeError) {
            try parseArchiveStructure(totalSize: fileSize)
        } catch {
            try? handle.close()
            throw error
        }
        #endif
    }

    package init(data: Data, limits: SecurityLimits = .standard) throws(OfficeError) {
        guard limits.maxArchiveSize >= 0 else {
            throw .securityLimitExceeded("Invalid negative maxArchiveSize (\(limits.maxArchiveSize))")
        }
        if data.count > limits.maxArchiveSize {
            throw .securityLimitExceeded(
                "Archive size (\(data.count) bytes) exceeds maximum limit of \(limits.maxArchiveSize) bytes"
            )
        }
        self.backing = .memory(data)
        self.limits = limits
        try parseArchiveStructure(totalSize: UInt64(data.count))
    }

    deinit {
        #if !os(WASI)
        if case .file(_, let handle, _) = backing {
            try? handle.close()
        }
        #endif
    }

    package func close() {
        #if !os(WASI)
        if case .file(_, let handle, _) = backing {
            try? handle.close()
        }
        #endif
    }

    package var entryPaths: [String] {
        orderedEntries.map(\.normalizedPath)
    }

    package func hasEntry(_ path: String) -> Bool {
        entryMeta(path) != nil
    }

    package func entryMeta(_ path: String) -> StreamingZIPEntryMeta? {
        let norm = OPCPackage.normalizePartPath(path)
        return entriesByCanonicalKey[OPCPackage.canonicalKey(norm)]
    }

    package func readAllData(path: String, chunkSize: Int = 65_536) throws(OfficeError) -> Data {
        let stream = try openEntryByteStream(path: path, chunkSize: chunkSize)
        var out = Data()
        if let meta = entryMeta(path), let exact = Int(exactly: min(meta.uncompressedSize, 4 * 1024 * 1024)) {
            out.reserveCapacity(exact)
        }
        while let chunk = try stream.nextChunk() {
            out.append(chunk)
        }
        return out
    }

    package func openEntryByteStream(
        path: String,
        chunkSize: Int = 65_536
    ) throws(OfficeError) -> StreamingZIPEntryStream {
        guard let meta = entryMeta(path) else {
            throw .missingRequiredPart(path)
        }
        let payloadOffset = try resolveAndValidateLocalHeader(for: meta)
        let readerClosure: (UInt64, Int) throws(OfficeError) -> Data = { [backing] offset, count throws(OfficeError) in
            try Self.readSlice(from: backing, offset: offset, count: count)
        }
        return try StreamingZIPEntryStream(
            meta: meta,
            payloadStartOffset: payloadOffset,
            readCompressedSlice: readerClosure,
            chunkSize: max(4096, chunkSize),
            limits: limits
        )
    }
}

// MARK: - Low-Level Random-Access Slice Reader & Central Directory Parsing

extension StreamingZIPArchive {
    private struct EOCDInfo {
        let entryCount: Int
        let cdSize: UInt64
        let cdOffset: UInt64
        let cdLimitOffset: UInt64
    }

    private struct ZIP64Resolved {
        let uncompressedSize: UInt64
        let compressedSize: UInt64
        let localHeaderOffset: UInt64
        let diskStart: UInt32
    }

    private struct ParsedCDEntry {
        let meta: StreamingZIPEntryMeta?
        let method: UInt16
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let nextCursor: Int
    }

    static func readSlice(
        from backing: BackingSource,
        offset: UInt64,
        count: Int
    ) throws(OfficeError) -> Data {
        if count <= 0 { return Data() }
        switch backing {
        case .memory(let fullData):
            let (endOffset, endOv) = offset.addingReportingOverflow(UInt64(count))
            guard !endOv,
                  let start = Int(exactly: offset),
                  let end = Int(exactly: endOffset),
                  start >= 0, end <= fullData.count else {
                throw .invalidArchive("Out-of-bounds read in ZIP archive")
            }
            return Data(fullData[start..<end])

        #if !os(WASI)
        case .file(_, let handle, let fileSize):
            guard offset <= fileSize, UInt64(count) <= fileSize - offset else {
                throw .invalidArchive("Out-of-bounds read in ZIP archive file")
            }
            do {
                try handle.seek(toOffset: offset)
                let slice = try handle.read(upToCount: count) ?? Data()
                guard slice.count == count else {
                    throw OfficeError.invalidArchive("Unexpected EOF while reading ZIP archive")
                }
                return slice
            } catch let officeErr as OfficeError {
                throw officeErr
            } catch {
                throw .ioError("I/O error while reading ZIP archive: \(error.localizedDescription)")
            }
        #endif
        }
    }

    static func validateRegularLocalFileAndSize(
        at url: URL,
        maxArchiveSize: Int
    ) throws(OfficeError) -> UInt64 {
        #if os(WASI)
        throw .ioError("Local file system reads are disabled on WASI targets")
        #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        var linkStat = stat()
        if lstat(url.path, &linkStat) != 0 {
            let msg = String(cString: strerror(errno))
            throw .ioError("Failed to stat '\(url.path)': \(msg)")
        }
        if (linkStat.st_mode & S_IFMT) == S_IFLNK {
            throw .securityLimitExceeded("Refusing to follow symbolic link at '\(url.path)'")
        }
        guard (linkStat.st_mode & S_IFMT) == S_IFREG else {
            throw .ioError("Path '\(url.path)' is not a regular file")
        }
        let fileSize = UInt64(max(0, linkStat.st_size))
        if fileSize > UInt64(maxArchiveSize) {
            throw .securityLimitExceeded(
                "Archive size (\(fileSize) bytes) exceeds maximum limit of \(maxArchiveSize) bytes"
            )
        }
        return fileSize
        #else
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            if let fileType = attrs[.type] as? FileAttributeType {
                if fileType == .typeSymbolicLink {
                    throw OfficeError.securityLimitExceeded("Refusing to follow symbolic link at '\(url.path)'")
                }
                if fileType != .typeRegular {
                    throw OfficeError.ioError("Path '\(url.path)' is not a regular file")
                }
            }
            let sizeNum = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            if sizeNum > UInt64(maxArchiveSize) {
                throw OfficeError.securityLimitExceeded(
                    "Archive size (\(sizeNum) bytes) exceeds maximum limit of \(maxArchiveSize) bytes"
                )
            }
            return sizeNum
        } catch let officeErr as OfficeError {
            throw officeErr
        } catch {
            throw .ioError("Failed to inspect '\(url.path)': \(error.localizedDescription)")
        }
        #endif
    }

    private func parseArchiveStructure(totalSize: UInt64) throws(OfficeError) {
        try rejectLegacyOrEncryptedHeader(totalSize: totalSize)
        guard totalSize >= 22 else {
            throw .invalidArchive("Archive is smaller than minimum 22-byte ZIP EOCD record")
        }

        let tailSize = Int(min(totalSize, 65_557 + 20))
        let tailBaseOffset = totalSize - UInt64(tailSize)
        let tailData = try Self.readSlice(from: backing, offset: tailBaseOffset, count: tailSize)
        let eocd = try resolveEOCDFromTail(
            tailData: tailData,
            tailBaseOffset: tailBaseOffset,
            totalSize: totalSize
        )

        if eocd.entryCount > limits.maxEntryCount {
            throw .securityLimitExceeded(
                "Archive entry count (\(eocd.entryCount)) exceeds maximum limit of \(limits.maxEntryCount)"
            )
        }
        guard limits.maxEntryUncompressedSize >= 0, limits.maxTotalUncompressedSize >= 0 else {
            throw .securityLimitExceeded("Invalid negative uncompressed size limit")
        }

        let maxCDBound = max(64 * 1024 * 1024, limits.maxEntryCount.saturatingMultiplyCore(1024))
        guard let cdSizeInt = Int(exactly: eocd.cdSize), cdSizeInt <= maxCDBound else {
            throw .securityLimitExceeded("Central directory size (\(eocd.cdSize)) exceeds memory bounds")
        }

        let cdData = try Self.readSlice(from: backing, offset: eocd.cdOffset, count: cdSizeInt)
        try cdData.withTypedUnsafeBytes { (cdRaw: UnsafeRawBufferPointer) throws(OfficeError) in
            try parseCentralDirectory(cdRaw: cdRaw, eocd: eocd)
        }
    }

    private func rejectLegacyOrEncryptedHeader(totalSize: UInt64) throws(OfficeError) {
        guard totalSize >= 8 else { return }
        let head = try Self.readSlice(from: backing, offset: 0, count: Int(min(totalSize, 512)))
        let sig = head.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            Self.readUInt64LE(raw, at: 0)
        }
        guard sig == Self.ole2SignatureLE else { return }

        let sampleLen = Int(min(totalSize, UInt64(min(limits.maxArchiveSize, 4 * 1024 * 1024))))
        let sample = try Self.readSlice(from: backing, offset: 0, count: sampleLen)
        if OOXMLCrypto.isEncryptedOOXML(sample, limits: limits) {
            throw .encryptedDocument("Password-encrypted OOXML Compound File container (MS-OFFCRYPTO)")
        }
        throw .legacyBinaryFormat("OLE2 Compound File Binary (.doc/.xls/.ppt) is not an OOXML ZIP package")
    }

    private func parseCentralDirectory(
        cdRaw: UnsafeRawBufferPointer,
        eocd: EOCDInfo
    ) throws(OfficeError) {
        var cursor = 0
        var entries: [StreamingZIPEntryMeta] = []
        entries.reserveCapacity(eocd.entryCount)
        var byCanon: [String: StreamingZIPEntryMeta] = [:]
        byCanon.reserveCapacity(eocd.entryCount)
        var seenLocalOffsets = Set<UInt64>()
        seenLocalOffsets.reserveCapacity(eocd.entryCount)

        var totalUncompressed: UInt64 = 0
        var totalDeflateCompressed: UInt64 = 0
        var totalDeflateUncompressed: UInt64 = 0

        for _ in 0..<eocd.entryCount {
            let parsed = try parseSingleCDEntry(
                cdRaw: cdRaw,
                cursor: cursor,
                cdOffset: eocd.cdOffset,
                seenLocalOffsets: &seenLocalOffsets
            )

            let (nextTotal, totalOv) = totalUncompressed.addingReportingOverflow(parsed.uncompressedSize)
            if totalOv || nextTotal > UInt64(limits.maxTotalUncompressedSize) {
                throw .securityLimitExceeded(
                    "Total uncompressed archive size exceeds limit of \(limits.maxTotalUncompressedSize) bytes"
                )
            }
            totalUncompressed = nextTotal

            if parsed.method == ZIPArchive.methodDeflate {
                totalDeflateCompressed = totalDeflateCompressed
                    .addingReportingOverflow(parsed.compressedSize).partialValue
                totalDeflateUncompressed = totalDeflateUncompressed
                    .addingReportingOverflow(parsed.uncompressedSize).partialValue
            }

            if let meta = parsed.meta {
                let canon = OPCPackage.canonicalKey(meta.normalizedPath)
                if byCanon[canon] != nil {
                    throw .invalidArchive("Duplicate normalized entry '\(meta.normalizedPath)' in archive")
                }
                byCanon[canon] = meta
                entries.append(meta)
            }
            cursor = parsed.nextCursor
        }

        try validateAggregateRatio(
            totalDeflateCompressed: totalDeflateCompressed,
            totalDeflateUncompressed: totalDeflateUncompressed
        )

        self.orderedEntries = entries
        self.entriesByCanonicalKey = byCanon
    }

    private func parseSingleCDEntry(
        cdRaw: UnsafeRawBufferPointer,
        cursor: Int,
        cdOffset: UInt64,
        seenLocalOffsets: inout Set<UInt64>
    ) throws(OfficeError) -> ParsedCDEntry {
        guard cursor + 46 <= cdRaw.count else {
            throw .invalidArchive("Truncated central directory header")
        }
        guard Self.readUInt32LE(cdRaw, at: cursor) == Self.centralDirSignature else {
            throw .invalidArchive("Invalid central directory file header signature")
        }

        let flags = Self.readUInt16LE(cdRaw, at: cursor + 8)
        let method = Self.readUInt16LE(cdRaw, at: cursor + 10)
        let expectedCRC = Self.readUInt32LE(cdRaw, at: cursor + 16)
        let compSize32 = Self.readUInt32LE(cdRaw, at: cursor + 20)
        let uncompSize32 = Self.readUInt32LE(cdRaw, at: cursor + 24)
        let nameLen = Int(Self.readUInt16LE(cdRaw, at: cursor + 28))
        let extraLen = Int(Self.readUInt16LE(cdRaw, at: cursor + 30))
        let commentLen = Int(Self.readUInt16LE(cdRaw, at: cursor + 32))
        let diskStart16 = Self.readUInt16LE(cdRaw, at: cursor + 34)
        let localHeaderOffset32 = Self.readUInt32LE(cdRaw, at: cursor + 42)

        let nameStart = cursor + 46
        let extraStart = nameStart + nameLen
        let nextCursor = extraStart + extraLen + commentLen
        guard nextCursor <= cdRaw.count else {
            throw .invalidArchive("Truncated central directory variable fields")
        }

        if (flags & Self.encryptedFlagsMask) != 0 || method == 99 {
            throw .encryptedDocument("Password-encrypted ZIP entry is not supported without decryption")
        }
        guard method == ZIPArchive.methodStored || method == ZIPArchive.methodDeflate else {
            throw .invalidArchive("Unsupported ZIP compression method \(method)")
        }

        let rawPath = try Self.decodeAndValidateCDFilename(cdRaw: cdRaw, start: nameStart, end: extraStart)
        let zip64 = try Self.resolveZIP64Fields(
            cdRaw,
            extraOffset: extraStart,
            extraLength: extraLen,
            uncomp32: uncompSize32,
            comp32: compSize32,
            offset32: localHeaderOffset32,
            disk16: diskStart16
        )

        guard zip64.diskStart == 0 else {
            throw .invalidArchive("Multi-disk ZIP entries are not supported")
        }
        let (lfhEnd, lfhOv) = zip64.localHeaderOffset.addingReportingOverflow(30)
        guard !lfhOv, lfhEnd <= cdOffset else {
            throw .invalidArchive("Local header offset overlaps central directory")
        }
        guard seenLocalOffsets.insert(zip64.localHeaderOffset).inserted else {
            throw .invalidArchive("Duplicate local header offset in central directory (overlapping entry bomb)")
        }

        try validateEntrySizeAndRatio(
            rawPath: rawPath,
            compressedSize: zip64.compressedSize,
            uncompressedSize: zip64.uncompressedSize
        )

        let meta = Self.makeEntryMetaIfFile(
            rawPath: rawPath,
            flags: flags,
            method: method,
            crc32: expectedCRC,
            zip64: zip64
        )
        return ParsedCDEntry(
            meta: meta,
            method: method,
            compressedSize: zip64.compressedSize,
            uncompressedSize: zip64.uncompressedSize,
            nextCursor: nextCursor
        )
    }

    private static func decodeAndValidateCDFilename(
        cdRaw: UnsafeRawBufferPointer,
        start: Int,
        end: Int
    ) throws(OfficeError) -> String {
        guard end > start else {
            throw .invalidArchive("Empty ZIP entry filename")
        }
        let nameSlice = UnsafeRawBufferPointer(rebasing: cdRaw[start..<end])
        guard !nameSlice.contains(0),
              let base = nameSlice.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
            throw .invalidArchive("ZIP entry filename contains NUL byte")
        }
        let rawPath = String(decoding: UnsafeBufferPointer(start: base, count: nameSlice.count), as: UTF8.self)
        try validateEntryPath(rawPath)
        return rawPath
    }

    private func validateEntrySizeAndRatio(
        rawPath: String,
        compressedSize: UInt64,
        uncompressedSize: UInt64
    ) throws(OfficeError) {
        let maxEntry = limits.maxEntryUncompressedSize
        if uncompressedSize > UInt64(maxEntry) {
            throw .securityLimitExceeded(
                "Entry '\(rawPath)' uncompressed size (\(uncompressedSize)) exceeds limit (\(maxEntry))"
            )
        }
        if limits.maxCompressionRatio > 0 && uncompressedSize > Self.entryRatioGraceBytes {
            let denom = max(1, compressedSize)
            let (prod, ov) = denom.multipliedReportingOverflow(by: UInt64(limits.maxCompressionRatio))
            if !ov && uncompressedSize > prod {
                throw .securityLimitExceeded(
                    "Entry '\(rawPath)' compression ratio exceeds limit of \(limits.maxCompressionRatio):1"
                )
            }
        }
    }

    private func validateAggregateRatio(
        totalDeflateCompressed: UInt64,
        totalDeflateUncompressed: UInt64
    ) throws(OfficeError) {
        guard limits.maxCompressionRatio > 0,
              totalDeflateUncompressed > Self.archiveRatioGraceBytes else {
            return
        }
        let denom = max(1, totalDeflateCompressed)
        let (prod, ov) = denom.multipliedReportingOverflow(by: UInt64(limits.maxCompressionRatio))
        if !ov && totalDeflateUncompressed > prod {
            throw .securityLimitExceeded(
                "Aggregate compression ratio exceeds limit of \(limits.maxCompressionRatio):1"
            )
        }
    }

    private static func makeEntryMetaIfFile(
        rawPath: String,
        flags: UInt16,
        method: UInt16,
        crc32: UInt32,
        zip64: ZIP64Resolved
    ) -> StreamingZIPEntryMeta? {
        let trimmed = ZIPArchive.stripLeadingSlashes(rawPath)
        let isEmptyDir = (trimmed.hasSuffix("/") || trimmed.hasSuffix("\\")) && zip64.uncompressedSize == 0
        guard !isEmptyDir else { return nil }
        let norm = OPCPackage.normalizePartPath(trimmed)
        guard norm != "/" else { return nil }
        return StreamingZIPEntryMeta(
            path: trimmed,
            normalizedPath: norm,
            flags: flags,
            method: method,
            crc32: crc32,
            compressedSize: zip64.compressedSize,
            uncompressedSize: zip64.uncompressedSize,
            localHeaderOffset: zip64.localHeaderOffset
        )
    }
}

extension StreamingZIPArchive {
    private func resolveEOCDFromTail(
        tailData: Data,
        tailBaseOffset: UInt64,
        totalSize: UInt64
    ) throws(OfficeError) -> EOCDInfo {
        try tailData.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(OfficeError) in
            var scan = raw.count - 22
            var firstError: OfficeError?
            while scan >= 0 {
                if Self.readUInt32LE(raw, at: scan) == Self.eocdSignature {
                    let commentLen = Int(Self.readUInt16LE(raw, at: scan + 20))
                    if scan + 22 + commentLen == raw.count {
                        do throws(OfficeError) {
                            return try resolveSingleEOCDCandidate(
                                tailRaw: raw,
                                eocdTailOffset: scan,
                                tailBaseOffset: tailBaseOffset,
                                totalSize: totalSize
                            )
                        } catch {
                            if firstError == nil { firstError = error }
                        }
                    }
                }
                scan -= 1
            }
            if let firstError { throw firstError }
            throw .invalidArchive("End of central directory record (EOCD) not found")
        }
    }

    private func resolveSingleEOCDCandidate(
        tailRaw: UnsafeRawBufferPointer,
        eocdTailOffset: Int,
        tailBaseOffset: UInt64,
        totalSize: UInt64
    ) throws(OfficeError) -> EOCDInfo {
        let (eocdAbsOffset, eocdOv) = tailBaseOffset.addingReportingOverflow(UInt64(eocdTailOffset))
        guard !eocdOv else {
            throw .invalidArchive("EOCD offset overflow in ZIP archive")
        }
        let entryCount: Int
        let cdSize: UInt64
        let cdOffset: UInt64
        var cdLimitOffset = eocdAbsOffset

        if eocdTailOffset >= 20
            && Self.readUInt32LE(tailRaw, at: eocdTailOffset - 20) == Self.zip64LocatorSignature {
            let z64 = try parseZIP64EOCD(
                locatorOffset: eocdTailOffset - 20,
                tailRaw: tailRaw,
                tailBaseOffset: tailBaseOffset
            )
            entryCount = z64.count
            cdSize = z64.size
            cdOffset = z64.offset
            cdLimitOffset = z64.eocdOffset
        } else {
            let diskNumber = Self.readUInt16LE(tailRaw, at: eocdTailOffset + 4)
            let cdDiskNumber = Self.readUInt16LE(tailRaw, at: eocdTailOffset + 6)
            let diskEntries16 = Self.readUInt16LE(tailRaw, at: eocdTailOffset + 8)
            let totalEntries16 = Self.readUInt16LE(tailRaw, at: eocdTailOffset + 10)
            let cdSize32 = Self.readUInt32LE(tailRaw, at: eocdTailOffset + 12)
            let cdOffset32 = Self.readUInt32LE(tailRaw, at: eocdTailOffset + 16)

            if diskNumber != 0 || cdDiskNumber != 0 || diskEntries16 != totalEntries16 {
                throw .invalidArchive("Multi-disk ZIP archives are not supported")
            }
            if totalEntries16 == 0xFFFF || cdSize32 == 0xFFFF_FFFF || cdOffset32 == 0xFFFF_FFFF {
                throw .invalidArchive("Missing ZIP64 locator for 0xFFFF/0xFFFFFFFF EOCD fields")
            }
            entryCount = Int(totalEntries16)
            cdSize = UInt64(cdSize32)
            cdOffset = UInt64(cdOffset32)
        }

        guard cdOffset <= cdLimitOffset, cdSize <= cdLimitOffset - cdOffset, cdOffset <= totalSize else {
            throw .invalidArchive("Central directory bounds are out of range")
        }
        return EOCDInfo(
            entryCount: entryCount,
            cdSize: cdSize,
            cdOffset: cdOffset,
            cdLimitOffset: cdLimitOffset
        )
    }

    private func parseZIP64EOCD(
        locatorOffset locOff: Int,
        tailRaw: UnsafeRawBufferPointer,
        tailBaseOffset: UInt64
    ) throws(OfficeError) -> (count: Int, size: UInt64, offset: UInt64, eocdOffset: UInt64) {
        let z64Disk = Self.readUInt32LE(tailRaw, at: locOff + 4)
        let z64EOCDOffset = Self.readUInt64LE(tailRaw, at: locOff + 8)
        let totalDisks = Self.readUInt32LE(tailRaw, at: locOff + 16)
        if z64Disk != 0 || (totalDisks != 0 && totalDisks != 1) {
            throw .invalidArchive("Multi-disk ZIP64 archives are not supported")
        }
        let (locatorAbsOffset, locOv) = tailBaseOffset.addingReportingOverflow(UInt64(locOff))
        let (z64HeaderEnd, z64Ov) = z64EOCDOffset.addingReportingOverflow(56)
        guard !locOv, !z64Ov, z64HeaderEnd <= locatorAbsOffset else {
            throw .invalidArchive("Invalid ZIP64 EOCD offset")
        }
        let z64Header = try Self.readSlice(from: backing, offset: z64EOCDOffset, count: 56)
        let parsed: (Int, UInt64, UInt64) = try z64Header.withTypedUnsafeBytes { (zRaw: UnsafeRawBufferPointer) throws(OfficeError) in
            guard Self.readUInt32LE(zRaw, at: 0) == Self.zip64EOCDSignature else {
                throw .invalidArchive("Invalid ZIP64 EOCD signature")
            }
            let recSize = Self.readUInt64LE(zRaw, at: 4)
            let (recTotal, recOv) = recSize.addingReportingOverflow(12)
            guard recSize >= 44, !recOv, recTotal <= locatorAbsOffset - z64EOCDOffset else {
                throw .invalidArchive("Invalid ZIP64 EOCD record size")
            }
            let zDisk = Self.readUInt32LE(zRaw, at: 16)
            let zCDDisk = Self.readUInt32LE(zRaw, at: 20)
            let zDiskEntries = Self.readUInt64LE(zRaw, at: 24)
            let zTotalEntries = Self.readUInt64LE(zRaw, at: 32)
            let zCDSize = Self.readUInt64LE(zRaw, at: 40)
            let zCDOffset = Self.readUInt64LE(zRaw, at: 48)
            if zDisk != 0 || zCDDisk != 0 || zDiskEntries != zTotalEntries {
                throw .invalidArchive("Multi-disk ZIP64 archives are not supported")
            }
            guard let entryCount = Int(exactly: zTotalEntries) else {
                throw .invalidArchive("ZIP64 entry count exceeds platform Int")
            }
            return (entryCount, zCDSize, zCDOffset)
        }
        return (parsed.0, parsed.1, parsed.2, z64EOCDOffset)
    }

    private func resolveAndValidateLocalHeader(for meta: StreamingZIPEntryMeta) throws(OfficeError) -> UInt64 {
        let lfh = try Self.readSlice(from: backing, offset: meta.localHeaderOffset, count: 30)
        let (nameLen, extraLen) = try lfh.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(OfficeError) -> (Int, Int) in
            guard Self.readUInt32LE(raw, at: 0) == Self.localHeaderSignature else {
                throw .invalidArchive("Invalid local file header signature for '\(meta.path)'")
            }
            let lfhFlags = Self.readUInt16LE(raw, at: 6)
            let lfhMethod = Self.readUInt16LE(raw, at: 8)
            if (lfhFlags & Self.encryptedFlagsMask) != 0 || lfhMethod == 99 {
                throw .encryptedDocument("Password-encrypted local ZIP header")
            }
            guard lfhMethod == meta.method else {
                throw .invalidArchive("Local file header compression method mismatch for '\(meta.path)'")
            }
            return (Int(Self.readUInt16LE(raw, at: 26)), Int(Self.readUInt16LE(raw, at: 28)))
        }
        guard nameLen > 0 else {
            throw .invalidArchive("Empty local file header filename for '\(meta.path)'")
        }
        let (nameOffset, nameOv) = meta.localHeaderOffset.addingReportingOverflow(30)
        guard !nameOv else {
            throw .invalidArchive("Local file header offset overflow for '\(meta.path)'")
        }
        let lfhNameData = try Self.readSlice(from: backing, offset: nameOffset, count: nameLen)
        let lfhRawName = String(decoding: lfhNameData, as: UTF8.self)
        let lfhNorm = OPCPackage.normalizePartPath(ZIPArchive.stripLeadingSlashes(lfhRawName))
        guard OPCPackage.canonicalKey(lfhNorm) == OPCPackage.canonicalKey(meta.normalizedPath) else {
            let msg = "Local file header filename '\(lfhRawName)' does not match central directory '\(meta.path)'"
            throw .invalidArchive(msg)
        }
        let (payloadOffset, payOv) = nameOffset.addingReportingOverflow(UInt64(nameLen + extraLen))
        guard !payOv else {
            throw .invalidArchive("Local file header payload offset overflow for '\(meta.path)'")
        }
        return payloadOffset
    }

    private static func validateEntryPath(_ path: String) throws(OfficeError) {
        if path.isEmpty || path == "/" || path == "\\" {
            throw .invalidArchive("Empty or root ZIP entry path")
        }
        if path.hasPrefix("/") || path.hasPrefix("\\") {
            throw .securityLimitExceeded("Absolute path '\(path)' is forbidden in ZIP archives")
        }
        for scalar in path.unicodeScalars where scalar.value < 0x20 || scalar.value == 0x7F {
            throw .invalidArchive("Control character in ZIP entry path")
        }
        let bytes = Array(path.utf8)
        if bytes.count >= 2 && bytes[1] == 0x3A {
            throw .securityLimitExceeded("Drive-qualified path '\(path)' is forbidden")
        }
        let segments = path.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }
        for segment in segments where segment == ".." {
            throw .securityLimitExceeded("Path traversal '..' in ZIP entry '\(path)'")
        }
    }

    private static func resolveZIP64Fields(
        _ raw: UnsafeRawBufferPointer,
        extraOffset: Int,
        extraLength: Int,
        uncomp32: UInt32,
        comp32: UInt32,
        offset32: UInt32,
        disk16: UInt16
    ) throws(OfficeError) -> ZIP64Resolved {
        let defaults = ZIP64Resolved(
            uncompressedSize: UInt64(uncomp32),
            compressedSize: UInt64(comp32),
            localHeaderOffset: UInt64(offset32),
            diskStart: UInt32(disk16)
        )
        let needUncomp = uncomp32 == 0xFFFF_FFFF
        let needComp = comp32 == 0xFFFF_FFFF
        let needOffset = offset32 == 0xFFFF_FFFF
        let needDisk = disk16 == 0xFFFF
        guard needUncomp || needComp || needOffset || needDisk else {
            return defaults
        }

        var pos = extraOffset
        let end = extraOffset + extraLength
        while pos + 4 <= end {
            let headerID = readUInt16LE(raw, at: pos)
            let fieldSize = Int(readUInt16LE(raw, at: pos + 2))
            let fieldStart = pos + 4
            let fieldEnd = fieldStart + fieldSize
            guard fieldEnd <= end else { break }
            if headerID == 0x0001 {
                return try decodeZIP64ExtraPayload(
                    raw,
                    fieldStart: fieldStart,
                    fieldSize: fieldSize,
                    defaults: defaults,
                    flags: (needUncomp, needComp, needOffset, needDisk)
                )
            }
            pos = fieldEnd
        }
        throw .invalidArchive("Missing required ZIP64 extra field (0x0001)")
    }

    private static func decodeZIP64ExtraPayload(
        _ raw: UnsafeRawBufferPointer,
        fieldStart: Int,
        fieldSize: Int,
        defaults: ZIP64Resolved,
        flags: (uncomp: Bool, comp: Bool, offset: Bool, disk: Bool)
    ) throws(OfficeError) -> ZIP64Resolved {
        var neededBytes = 0
        if flags.uncomp { neededBytes += 8 }
        if flags.comp { neededBytes += 8 }
        if flags.offset { neededBytes += 8 }
        if flags.disk { neededBytes += 4 }
        guard fieldSize >= neededBytes else {
            throw .invalidArchive("Truncated ZIP64 extra field")
        }

        let isFixedLayout = fieldSize == 28
            || (fieldSize == 24 && !flags.disk)
            || (fieldSize == 16 && !flags.offset && !flags.disk)
        if isFixedLayout {
            var res = defaults
            let uncomp = flags.uncomp ? readUInt64LE(raw, at: fieldStart) : res.uncompressedSize
            let comp = flags.comp ? readUInt64LE(raw, at: fieldStart + 8) : res.compressedSize
            let off = flags.offset ? readUInt64LE(raw, at: fieldStart + 16) : res.localHeaderOffset
            let disk = flags.disk ? readUInt32LE(raw, at: fieldStart + 24) : res.diskStart
            res = ZIP64Resolved(
                uncompressedSize: uncomp,
                compressedSize: comp,
                localHeaderOffset: off,
                diskStart: disk
            )
            return res
        }

        var cursor = fieldStart
        var uncomp = defaults.uncompressedSize
        var comp = defaults.compressedSize
        var off = defaults.localHeaderOffset
        var disk = defaults.diskStart
        if flags.uncomp { uncomp = readAndAdvance64(raw, cursor: &cursor) }
        if flags.comp { comp = readAndAdvance64(raw, cursor: &cursor) }
        if flags.offset { off = readAndAdvance64(raw, cursor: &cursor) }
        if flags.disk { disk = readUInt32LE(raw, at: cursor) }
        return ZIP64Resolved(
            uncompressedSize: uncomp,
            compressedSize: comp,
            localHeaderOffset: off,
            diskStart: disk
        )
    }

    @inline(__always)
    private static func readAndAdvance64(_ raw: UnsafeRawBufferPointer, cursor: inout Int) -> UInt64 {
        defer { cursor += 8 }
        return readUInt64LE(raw, at: cursor)
    }

    @inline(__always)
    private static func readUInt16LE(_ raw: UnsafeRawBufferPointer, at offset: Int) -> UInt16 {
        UInt16(raw[offset]) | (UInt16(raw[offset + 1]) << 8)
    }

    @inline(__always)
    private static func readUInt32LE(_ raw: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
        UInt32(raw[offset]) | (UInt32(raw[offset + 1]) << 8)
            | (UInt32(raw[offset + 2]) << 16) | (UInt32(raw[offset + 3]) << 24)
    }

    @inline(__always)
    private static func readUInt64LE(_ raw: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
        UInt64(readUInt32LE(raw, at: offset)) | (UInt64(readUInt32LE(raw, at: offset + 4)) << 32)
    }
}

private extension Int {
    @inline(__always)
    func saturatingMultiplyCore(_ factor: Int) -> Int {
        let (product, overflow) = multipliedReportingOverflow(by: factor)
        return overflow ? Int.max : product
    }
}
