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
    package var maxEndOffset: UInt64 = .max
}

final class ArchiveCloseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false

    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    func markClosed() {
        lock.lock()
        closed = true
        lock.unlock()
    }
}

#if !os(WASI)
final class StreamingFileBacking: @unchecked Sendable {
    let url: URL
    let size: UInt64
    private let handle: FileHandle
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    private let fd: Int32
    #endif
    private let lock = NSLock()
    private var isClosed = false
    private var activeReaders = 0

    init(url: URL, handle: FileHandle, size: UInt64) {
        self.url = url
        self.handle = handle
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        self.fd = handle.fileDescriptor
        #endif
        self.size = size
    }

    func close() {
        var shouldCloseNow = false
        lock.lock()
        if !isClosed {
            isClosed = true
            shouldCloseNow = (activeReaders == 0)
        }
        lock.unlock()
        if shouldCloseNow {
            try? handle.close()
        }
    }

    func readSlice(offset: UInt64, count: Int) throws(OfficeError) -> Data {
        guard offset <= size, UInt64(count) <= size - offset else {
            throw .damaged("Out-of-bounds read in ZIP archive file")
        }
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        guard let pos = off_t(exactly: offset) else {
            throw .damaged("ZIP file offset exceeds platform off_t range")
        }
        lock.lock()
        if isClosed {
            lock.unlock()
            throw .invalidArgument("ZIP archive has been closed")
        }
        activeReaders += 1
        let descriptor = fd
        lock.unlock()

        defer {
            var shouldCloseAfterRead = false
            lock.lock()
            activeReaders -= 1
            if isClosed && activeReaders == 0 {
                shouldCloseAfterRead = true
            }
            lock.unlock()
            if shouldCloseAfterRead {
                try? handle.close()
            }
        }

        var buffer = Data(count: count)
        var totalRead = 0
        var ioErrNo: Int32 = 0
        buffer.withUnsafeMutableBytes { (rawBuf: UnsafeMutableRawBufferPointer) in
            guard let base = rawBuf.baseAddress else { return }
            while totalRead < count {
                let got = pread(descriptor, base.advanced(by: totalRead), count - totalRead, pos + off_t(totalRead))
                if got > 0 {
                    totalRead += got
                } else if got == 0 {
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    ioErrNo = errno
                    break
                }
            }
        }
        if ioErrNo != 0 {
            let msg = String(cString: strerror(ioErrNo))
            throw .fileAccess("I/O error while reading ZIP archive: \(msg)")
        }
        guard totalRead == count else {
            throw .damaged("Unexpected EOF while reading ZIP archive")
        }
        return buffer
        #else
        lock.lock()
        defer { lock.unlock() }
        if isClosed {
            throw .invalidArgument("ZIP archive has been closed")
        }
        do {
            try handle.seek(toOffset: offset)
            let slice = try handle.read(upToCount: count) ?? Data()
            guard slice.count == count else {
                throw OfficeError.damaged("Unexpected EOF while reading ZIP archive")
            }
            return slice
        } catch let officeErr as OfficeError {
            throw officeErr
        } catch {
            throw .fileAccess("I/O error while reading ZIP archive: \(error.localizedDescription)")
        }
        #endif
    }
}
#endif

/// Random-access, bounded-memory ZIP reader that parses only the Central Directory and
/// inflates entries incrementally in fixed-size chunks (default 64 KB).
package final class StreamingZIPArchive {
    enum BackingSource {
        #if !os(WASI)
        case file(StreamingFileBacking)
        #endif
        case memory(Data, ArchiveCloseGate)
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
    /// OPC part-name key (percent-decoded once, like `OPCPackage`) -> raw canonical key, for entries whose
    /// ZIP name contains escapes. Raw names stay authoritative for local-header validation.
    var rawKeyByDecodedKey: [String: String] = [:]

    package init(url: URL, limits: SecurityLimits = .standard) throws(OfficeError) {
        guard limits.maxArchiveSize >= 0 else {
            throw .limitExceeded("Invalid negative maxArchiveSize (\(limits.maxArchiveSize))")
        }
        guard url.isFileURL else {
            throw .invalidArgument("Only local file:// URLs are supported (received scheme '\(url.scheme ?? "nil")')")
        }
        #if os(WASI)
        self.backing = .memory(Data(), ArchiveCloseGate())
        self.limits = limits
        throw .fileAccess("FileHandle streaming is unavailable on WASI; use StreamingZIPArchive(data:limits:)")
        #else
        let fileSize = try Self.validateRegularLocalFileAndSize(at: url, maxArchiveSize: limits.maxArchiveSize)
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw .fileAccess("Failed to open archive '\(url.path)': \(error.localizedDescription)")
        }

        let fileBacking = StreamingFileBacking(url: url, handle: handle, size: fileSize)
        self.backing = .file(fileBacking)
        self.limits = limits
        do throws(OfficeError) {
            try parseArchiveStructure(totalSize: fileSize)
        } catch {
            fileBacking.close()
            throw error
        }
        #endif
    }

    package init(data: Data, limits: SecurityLimits = .standard) throws(OfficeError) {
        guard limits.maxArchiveSize >= 0 else {
            throw .limitExceeded("Invalid negative maxArchiveSize (\(limits.maxArchiveSize))")
        }
        if data.count > limits.maxArchiveSize {
            throw .limitExceeded(
                "Archive size (\(data.count) bytes) exceeds maximum limit of \(limits.maxArchiveSize) bytes"
            )
        }
        self.backing = .memory(data, ArchiveCloseGate())
        self.limits = limits
        try parseArchiveStructure(totalSize: UInt64(data.count))
    }

    deinit {
        close()
    }

    package func close() {
        switch backing {
        #if !os(WASI)
        case .file(let fileBacking):
            fileBacking.close()
        #endif
        case .memory(_, let gate):
            gate.markClosed()
        }
    }

    package var entryPaths: [String] {
        orderedEntries.map(\.normalizedPath)
    }

    package func hasEntry(_ path: String) -> Bool {
        entryMeta(path) != nil
    }

    /// Looks up `path` as an already-decoded OPC part name first (matching `OPCPackage`, so `sheet 1.xml`
    /// finds `sheet%201.xml` and `/a%20b.xml` finds `a%2520b.xml`), falling back to raw ZIP entry names.
    /// The query itself is never percent-decoded, so literal `%` in a part name cannot be double-decoded.
    package func entryMeta(_ path: String) -> StreamingZIPEntryMeta? {
        let key = OPCPackage.canonicalKey(OPCPackage.normalizePartPath(path))
        if let rawKey = rawKeyByDecodedKey[key], let meta = entriesByCanonicalKey[rawKey] {
            return meta
        }
        return entriesByCanonicalKey[key]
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
            throw .missingPart(path)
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

// MARK: - Random-Access Slice Reader and Central Directory Parsing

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
        let localOffset: UInt64
        let minLocalEnd: UInt64
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let nextCursor: Int
    }

    static func readSlice(
        from backing: BackingSource,
        offset: UInt64,
        count: Int
    ) throws(OfficeError) -> Data {
        switch backing {
        case .memory(let fullData, let gate):
            if gate.isClosed {
                throw .invalidArgument("ZIP archive has been closed")
            }
            if count <= 0 { return Data() }
            let (endOffset, endOv) = offset.addingReportingOverflow(UInt64(count))
            guard !endOv,
                  let start = Int(exactly: offset),
                  let end = Int(exactly: endOffset),
                  start >= 0, end <= fullData.count else {
                throw .damaged("Out-of-bounds read in ZIP archive")
            }
            return Data(fullData[start..<end])

        #if !os(WASI)
        case .file(let fileBacking):
            if count <= 0 {
                _ = try fileBacking.readSlice(offset: offset, count: 0)
                return Data()
            }
            return try fileBacking.readSlice(offset: offset, count: count)
        #endif
        }
    }

    static func validateRegularLocalFileAndSize(
        at url: URL,
        maxArchiveSize: Int
    ) throws(OfficeError) -> UInt64 {
        #if os(WASI)
        throw .fileAccess("Local file system reads are disabled on WASI targets")
        #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        var linkStat = stat()
        if lstat(url.path, &linkStat) != 0 {
            let msg = String(cString: strerror(errno))
            throw .fileAccess("Failed to stat '\(url.path)': \(msg)")
        }
        if (linkStat.st_mode & S_IFMT) == S_IFLNK {
            throw .limitExceeded("Refusing to follow symbolic link at '\(url.path)'")
        }
        guard (linkStat.st_mode & S_IFMT) == S_IFREG else {
            throw .fileAccess("Path '\(url.path)' is not a regular file")
        }
        let fileSize = UInt64(max(0, linkStat.st_size))
        if fileSize > UInt64(maxArchiveSize) {
            throw .limitExceeded(
                "Archive size (\(fileSize) bytes) exceeds maximum limit of \(maxArchiveSize) bytes"
            )
        }
        return fileSize
        #else
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            if let fileType = attrs[.type] as? FileAttributeType {
                if fileType == .typeSymbolicLink {
                    throw OfficeError.limitExceeded("Refusing to follow symbolic link at '\(url.path)'")
                }
                if fileType != .typeRegular {
                    throw OfficeError.fileAccess("Path '\(url.path)' is not a regular file")
                }
            }
            let sizeNum = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            if sizeNum > UInt64(maxArchiveSize) {
                throw OfficeError.limitExceeded(
                    "Archive size (\(sizeNum) bytes) exceeds maximum limit of \(maxArchiveSize) bytes"
                )
            }
            return sizeNum
        } catch let officeErr as OfficeError {
            throw officeErr
        } catch {
            throw .fileAccess("Failed to inspect '\(url.path)': \(error.localizedDescription)")
        }
        #endif
    }

    private func parseArchiveStructure(totalSize: UInt64) throws(OfficeError) {
        try rejectLegacyOrEncryptedHeader(totalSize: totalSize)
        guard totalSize >= 22 else {
            throw .damaged("The file is too short to be a ZIP archive")
        }

        // 20 more bytes hold the ZIP64 locator that may precede the end record.
        let tailSize = Int(min(totalSize, UInt64(ZIPArchive.maxEOCDSearchLength + 20)))
        let tailBaseOffset = totalSize - UInt64(tailSize)
        let tailData = try Self.readSlice(from: backing, offset: tailBaseOffset, count: tailSize)
        let eocd = try resolveEOCDFromTail(
            tailData: tailData,
            tailBaseOffset: tailBaseOffset,
            totalSize: totalSize
        )

        if eocd.entryCount > limits.maxEntryCount {
            throw .limitExceeded(
                "Archive entry count (\(eocd.entryCount)) exceeds maximum limit of \(limits.maxEntryCount)"
            )
        }
        guard limits.maxEntryUncompressedSize >= 0, limits.maxTotalUncompressedSize >= 0 else {
            throw .limitExceeded("Invalid negative uncompressed size limit")
        }

        let maxCDBound = max(64 * 1024 * 1024, limits.maxEntryCount.saturatingMultiplyCore(1024))
        guard let cdSizeInt = Int(exactly: eocd.cdSize), cdSizeInt <= maxCDBound else {
            throw .limitExceeded("Central directory size (\(eocd.cdSize)) exceeds memory bounds")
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
            throw .passwordRequired
        }
        throw .binaryOffice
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
        var localRanges: [(start: UInt64, minEnd: UInt64)] = []
        localRanges.reserveCapacity(eocd.entryCount)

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
            localRanges.append((start: parsed.localOffset, minEnd: parsed.minLocalEnd))

            let (nextTotal, totalOv) = totalUncompressed.addingReportingOverflow(parsed.uncompressedSize)
            if totalOv || nextTotal > UInt64(limits.maxTotalUncompressedSize) {
                throw .limitExceeded(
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
                    throw .damaged("Duplicate normalized entry '\(meta.normalizedPath)' in archive")
                }
                byCanon[canon] = meta
                entries.append(meta)
            }
            cursor = parsed.nextCursor
        }

        guard cursor == cdRaw.count else {
            throw .damaged("Central directory size does not match parsed entries")
        }

        let nextBoundaryByStart = try Self.verifyAndMapLocalBoundaries(
            ranges: &localRanges,
            cdOffset: eocd.cdOffset
        )
        for idx in entries.indices {
            if let bound = nextBoundaryByStart[entries[idx].localHeaderOffset] {
                entries[idx].maxEndOffset = bound
                let canon = OPCPackage.canonicalKey(entries[idx].normalizedPath)
                byCanon[canon] = entries[idx]
            }
        }

        try validateAggregateRatio(
            totalDeflateCompressed: totalDeflateCompressed,
            totalDeflateUncompressed: totalDeflateUncompressed
        )

        self.rawKeyByDecodedKey = try Self.buildDecodedKeyIndex(entries: entries)
        self.orderedEntries = entries
        self.entriesByCanonicalKey = byCanon
    }

    private static func buildDecodedKeyIndex(
        entries: [StreamingZIPEntryMeta]
    ) throws(OfficeError) -> [String: String] {
        var index: [String: String] = [:]
        index.reserveCapacity(entries.count)
        for meta in entries {
            let rawKey = OPCPackage.canonicalKey(meta.normalizedPath)
            let decoded = OPCPackage.normalizePartPath(OPCPackage.percentDecodePath(meta.path))
            let decodedKey = OPCPackage.canonicalKey(decoded)
            if index[decodedKey] != nil {
                throw .damaged("Duplicate normalized part '\(decoded)' in OPC package")
            }
            index[decodedKey] = rawKey
        }
        return index
    }

    private static func verifyAndMapLocalBoundaries(
        ranges: inout [(start: UInt64, minEnd: UInt64)],
        cdOffset: UInt64
    ) throws(OfficeError) -> [UInt64: UInt64] {
        guard !ranges.isEmpty else { return [:] }
        ranges.sort { $0.start < $1.start }
        var boundaryByStart: [UInt64: UInt64] = [:]
        boundaryByStart.reserveCapacity(ranges.count)
        for idx in ranges.indices {
            if idx + 1 < ranges.count {
                if ranges[idx].minEnd > ranges[idx + 1].start {
                    throw .damaged("Overlapping local file entry ranges in ZIP archive")
                }
                boundaryByStart[ranges[idx].start] = ranges[idx + 1].start
            } else {
                if ranges[idx].minEnd > cdOffset {
                    throw .damaged("Local file entry range overlaps central directory")
                }
                boundaryByStart[ranges[idx].start] = cdOffset
            }
        }
        return boundaryByStart
    }

    private func parseSingleCDEntry(
        cdRaw: UnsafeRawBufferPointer,
        cursor: Int,
        cdOffset: UInt64,
        seenLocalOffsets: inout Set<UInt64>
    ) throws(OfficeError) -> ParsedCDEntry {
        guard cursor + 46 <= cdRaw.count else {
            throw .damaged("Truncated central directory header")
        }
        guard Self.readUInt32LE(cdRaw, at: cursor) == Self.centralDirSignature else {
            throw .damaged("Invalid central directory file header signature")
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
            throw .damaged("Truncated central directory variable fields")
        }

        if (flags & Self.encryptedFlagsMask) != 0 || method == 99 {
            throw .unsupportedEncryption("Password-encrypted ZIP entry is not supported without decryption")
        }
        guard method == ZIPArchive.methodStored || method == ZIPArchive.methodDeflate else {
            throw .damaged("Unsupported ZIP compression method \(method)")
        }

        var rawPath = try Self.decodeAndValidateCDFilename(
            cdRaw: cdRaw,
            nameStart: nameStart,
            extraStart: extraStart,
            extraLen: extraLen,
            flags: flags
        )
        let resolved64 = try ZIPArchive.resolveZIP64ExtraField(
            cdRaw,
            offset: extraStart,
            length: extraLen,
            uncompSize32: uncompSize32,
            compSize32: compSize32,
            localOffset32: localHeaderOffset32,
            diskStart16: diskStart16,
            cdOffset: cdOffset,
            isValidLocalHeaderOffset: { [backing] loc in
                let (end30, ov) = loc.addingReportingOverflow(30)
                guard !ov, end30 <= cdOffset,
                      let head4 = try? Self.readSlice(from: backing, offset: loc, count: 4) else {
                    return false
                }
                return head4.withTypedUnsafeBytes { Self.readUInt32LE($0, at: 0) == Self.localHeaderSignature }
            }
        )
        let zip64 = ZIP64Resolved(
            uncompressedSize: resolved64.uncompSize,
            compressedSize: resolved64.compSize,
            localHeaderOffset: resolved64.localOffset,
            diskStart: resolved64.diskStart
        )

        guard zip64.diskStart == 0 else {
            throw .damaged("Multi-disk ZIP entries are not supported")
        }
        let (lfhNameEnd, lfhOv1) = zip64.localHeaderOffset.addingReportingOverflow(30 + UInt64(nameLen))
        let (minLocalEnd, lfhOv2) = lfhNameEnd.addingReportingOverflow(zip64.compressedSize)
        guard !lfhOv1, !lfhOv2, minLocalEnd <= cdOffset else {
            throw .damaged("Local header or compressed data overlaps central directory")
        }
        guard seenLocalOffsets.insert(zip64.localHeaderOffset).inserted else {
            throw .damaged("Duplicate local header offset in central directory (overlapping entry bomb)")
        }

        try validateEntrySizeAndRatio(
            rawPath: rawPath,
            method: method,
            compressedSize: zip64.compressedSize,
            uncompressedSize: zip64.uncompressedSize
        )

        if !rawPath.hasSuffix("/"), ZIPArchive.isUnmarkedDirectory(cdRaw, cursor: cursor, size: zip64.uncompressedSize) { rawPath += "/" }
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
            localOffset: zip64.localHeaderOffset,
            minLocalEnd: minLocalEnd,
            compressedSize: zip64.compressedSize,
            uncompressedSize: zip64.uncompressedSize,
            nextCursor: nextCursor
        )
    }

    private static func decodeAndValidateCDFilename(
        cdRaw: UnsafeRawBufferPointer,
        nameStart: Int,
        extraStart: Int,
        extraLen: Int,
        flags: UInt16
    ) throws(OfficeError) -> String {
        guard extraStart > nameStart else {
            throw .damaged("Empty ZIP entry filename")
        }
        let nameSlice = UnsafeRawBufferPointer(rebasing: cdRaw[nameStart..<extraStart])
        guard !nameSlice.contains(0) else {
            throw .damaged("ZIP entry filename contains NUL byte")
        }
        let rawPath = try ZIPArchive.decodeEntryPath(
            nameSlice,
            rawArchive: cdRaw,
            extraOffset: extraStart,
            extraLength: extraLen,
            isUTF8FlagSet: (flags & utf8LanguageFlag) != 0
        )
        try validateEntryPath(rawPath)
        return rawPath
    }

    /// Same per-entry rules and order as `ZIPArchive`: stored sizes must match, ratio applies to DEFLATE only.
    private func validateEntrySizeAndRatio(
        rawPath: String,
        method: UInt16,
        compressedSize: UInt64,
        uncompressedSize: UInt64
    ) throws(OfficeError) {
        if method == ZIPArchive.methodStored && compressedSize != uncompressedSize {
            throw .damaged("Stored entry '\(rawPath)' size mismatch (\(compressedSize) != \(uncompressedSize))")
        }
        let maxEntry = limits.maxEntryUncompressedSize
        if uncompressedSize > UInt64(maxEntry) {
            throw .limitExceeded(
                "Entry '\(rawPath)' uncompressed size (\(uncompressedSize)) exceeds limit (\(maxEntry))"
            )
        }
        if method == ZIPArchive.methodDeflate && limits.maxCompressionRatio > 0
            && uncompressedSize > Self.entryRatioGraceBytes {
            let denom = max(1, compressedSize)
            let (prod, ov) = denom.multipliedReportingOverflow(by: UInt64(limits.maxCompressionRatio))
            if !ov && uncompressedSize > prod {
                throw .limitExceeded(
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
            throw .limitExceeded(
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
            var firstError: OfficeError?
            for allowsTrailingBytes in [false, true] {
                for scan in stride(from: raw.count - 22, through: max(0, raw.count - ZIPArchive.maxEOCDSearchLength), by: -1)
                where Self.readUInt32LE(raw, at: scan) == Self.eocdSignature {
                    let end = scan + 22 + Int(Self.readUInt16LE(raw, at: scan + 20))
                    guard allowsTrailingBytes ? end < raw.count : end == raw.count else { continue }
                    do throws(OfficeError) {
                        return try resolveSingleEOCDCandidate(
                            tailRaw: raw,
                            eocdTailOffset: scan,
                            tailBaseOffset: tailBaseOffset,
                            totalSize: totalSize
                        )
                    } catch {
                        firstError = firstError ?? error
                    }
                }
            }
            if let firstError { throw firstError }
            throw .damaged("The end of the ZIP archive is missing. The file may be incomplete")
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
            throw .damaged("EOCD offset overflow in ZIP archive")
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
                throw .damaged("Multi-disk ZIP archives are not supported")
            }
            if totalEntries16 == 0xFFFF || cdSize32 == 0xFFFF_FFFF || cdOffset32 == 0xFFFF_FFFF {
                throw .damaged("Missing ZIP64 locator for 0xFFFF/0xFFFFFFFF EOCD fields")
            }
            entryCount = Int(totalEntries16)
            cdSize = UInt64(cdSize32)
            cdOffset = UInt64(cdOffset32)
        }

        guard cdOffset <= cdLimitOffset, cdSize <= cdLimitOffset - cdOffset, cdOffset <= totalSize else {
            throw .damaged("Central directory bounds are out of range")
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
            throw .damaged("Multi-disk ZIP64 archives are not supported")
        }
        let (locatorAbsOffset, locOv) = tailBaseOffset.addingReportingOverflow(UInt64(locOff))
        let (z64HeaderEnd, z64Ov) = z64EOCDOffset.addingReportingOverflow(56)
        guard !locOv, !z64Ov, z64HeaderEnd <= locatorAbsOffset else {
            throw .damaged("Invalid ZIP64 EOCD offset")
        }
        let z64Header = try Self.readSlice(from: backing, offset: z64EOCDOffset, count: 56)
        let parsed: (Int, UInt64, UInt64) = try z64Header.withTypedUnsafeBytes { (zRaw: UnsafeRawBufferPointer) throws(OfficeError) in
            guard Self.readUInt32LE(zRaw, at: 0) == Self.zip64EOCDSignature else {
                throw .damaged("Invalid ZIP64 EOCD signature")
            }
            let recSize = Self.readUInt64LE(zRaw, at: 4)
            let (recTotal, recOv) = recSize.addingReportingOverflow(12)
            guard recSize >= 44, !recOv, recTotal <= locatorAbsOffset - z64EOCDOffset else {
                throw .damaged("Invalid ZIP64 EOCD record size")
            }
            let zDisk = Self.readUInt32LE(zRaw, at: 16)
            let zCDDisk = Self.readUInt32LE(zRaw, at: 20)
            let zDiskEntries = Self.readUInt64LE(zRaw, at: 24)
            let zTotalEntries = Self.readUInt64LE(zRaw, at: 32)
            let zCDSize = Self.readUInt64LE(zRaw, at: 40)
            let zCDOffset = Self.readUInt64LE(zRaw, at: 48)
            if zDisk != 0 || zCDDisk != 0 || zDiskEntries != zTotalEntries {
                throw .damaged("Multi-disk ZIP64 archives are not supported")
            }
            guard let entryCount = Int(exactly: zTotalEntries) else {
                throw .damaged("ZIP64 entry count exceeds platform Int")
            }
            return (entryCount, zCDSize, zCDOffset)
        }
        return (parsed.0, parsed.1, parsed.2, z64EOCDOffset)
    }

    private func resolveAndValidateLocalHeader(for meta: StreamingZIPEntryMeta) throws(OfficeError) -> UInt64 {
        let lfh = try Self.readSlice(from: backing, offset: meta.localHeaderOffset, count: 30)
        let (lfhFlags, nameLen, extraLen): (UInt16, Int, Int) = try lfh.withTypedUnsafeBytes { raw throws(OfficeError) in
            guard Self.readUInt32LE(raw, at: 0) == Self.localHeaderSignature else {
                throw .damaged("Invalid local file header signature for '\(meta.path)'")
            }
            let flags = Self.readUInt16LE(raw, at: 6)
            let lfhMethod = Self.readUInt16LE(raw, at: 8)
            if (flags & Self.encryptedFlagsMask) != 0 || lfhMethod == 99 {
                throw .unsupportedEncryption("Password-encrypted local ZIP header")
            }
            guard lfhMethod == meta.method else {
                throw .damaged("Local file header compression method mismatch for '\(meta.path)'")
            }
            return (flags, Int(Self.readUInt16LE(raw, at: 26)), Int(Self.readUInt16LE(raw, at: 28)))
        }
        guard nameLen > 0 else {
            throw .damaged("Empty local file header filename for '\(meta.path)'")
        }
        let (nameOffset, nameOv) = meta.localHeaderOffset.addingReportingOverflow(30)
        let (payloadOffset, payOv) = nameOffset.addingReportingOverflow(UInt64(nameLen + extraLen))
        let (payloadEnd, endOv) = payloadOffset.addingReportingOverflow(meta.compressedSize)
        guard !nameOv, !payOv, !endOv, payloadEnd <= meta.maxEndOffset else {
            throw .damaged("Local file header or compressed data overlaps adjacent entry for '\(meta.path)'")
        }
        let lfhVarData = try Self.readSlice(from: backing, offset: nameOffset, count: nameLen + extraLen)
        let lfhRawName: String = try lfhVarData.withTypedUnsafeBytes { varRaw throws(OfficeError) in
            let nameSlice = UnsafeRawBufferPointer(rebasing: varRaw[0..<nameLen])
            return try ZIPArchive.decodeEntryPath(
                nameSlice,
                rawArchive: varRaw,
                extraOffset: nameLen,
                extraLength: extraLen,
                isUTF8FlagSet: (lfhFlags & Self.utf8LanguageFlag) != 0
            )
        }
        let lfhNorm = OPCPackage.normalizePartPath(ZIPArchive.stripLeadingSlashes(lfhRawName))
        guard OPCPackage.canonicalKey(lfhNorm) == OPCPackage.canonicalKey(meta.normalizedPath) else {
            let msg = "Local file header filename '\(lfhRawName)' does not match central directory '\(meta.path)'"
            throw .damaged(msg)
        }
        return payloadOffset
    }

    private static func validateEntryPath(_ path: String) throws(OfficeError) {
        if path.isEmpty || path == "/" || path == "\\" {
            throw .damaged("Empty or root ZIP entry path")
        }
        if path.hasPrefix("/") || path.hasPrefix("\\") {
            throw .limitExceeded("Absolute path '\(path)' is forbidden in ZIP archives")
        }
        for scalar in path.unicodeScalars where scalar.value < 0x20 || scalar.value == 0x7F {
            throw .damaged("Control character in ZIP entry path")
        }
        let bytes = Array(path.utf8)
        if bytes.count >= 2 && bytes[1] == 0x3A {
            throw .limitExceeded("Drive-qualified path '\(path)' is forbidden")
        }
        let segments = path.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }
        for segment in segments where segment == ".." {
            throw .limitExceeded("Path traversal '..' in ZIP entry '\(path)'")
        }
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
