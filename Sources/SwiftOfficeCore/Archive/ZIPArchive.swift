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

package struct ZIPEntry: Sendable, Equatable {
    package var path: String
    package var compress: Bool
    package var payload: ZIPEntryPayload

    package init(path: String, data: Data, compress: Bool = true) {
        self.path = path
        self.compress = compress
        self.payload = .uncompressed(data)
    }

    package init(path: String, payload: ZIPEntryPayload, compress: Bool = true) {
        self.path = path
        self.compress = compress
        self.payload = payload
    }

    package var uncompressedSize: Int {
        switch payload {
        case .uncompressed(let bytes):
            return bytes.count
        case .compressed(let slice):
            return slice.uncompressedSize
        }
    }

    /// The entry's uncompressed bytes, decoded lazily for entries read from an archive.
    ///
    /// This accessor cannot report failures: a CRC-32 mismatch, corrupt DEFLATE stream, or size-limit
    /// violation yields empty `Data`, indistinguishable from a genuinely empty entry. Use
    /// ``decodedData(limits:)`` whenever the content must be trusted (conversion, validation, signing).
    /// Setting this property replaces the payload with uncompressed bytes.
    package var data: Data {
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

    /// The entry's uncompressed bytes, verifying size limits, CRC-32, and DEFLATE integrity.
    ///
    /// An empty entry returns empty `Data`; any decode failure throws instead of being masked as empty.
    package func decodedData(limits: SecurityLimits = .standard) throws(OfficeError) -> Data {
        switch payload {
        case .uncompressed(let bytes):
            if bytes.count > limits.maxEntryUncompressedSize {
                let maxLim = limits.maxEntryUncompressedSize
                throw .limitExceeded(
                    "Entry '\(path)' uncompressed size (\(bytes.count) bytes) exceeds limit of \(maxLim) bytes"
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

    package static func == (lhs: Self, rhs: Self) -> Bool {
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
            let uncomp = slice.uncompressedSize
            throw .limitExceeded(
                "Entry '\(path)' uncompressed size (\(uncomp) bytes) exceeds limit of \(maxEntrySize) bytes"
            )
        }
        switch slice.method {
        case ZIPArchive.methodStored:
            guard slice.rawCompressed.count == slice.uncompressedSize else {
                let rawLen = slice.rawCompressed.count
                throw .damaged(
                    "Stored entry '\(path)' size mismatch (\(rawLen) != \(slice.uncompressedSize))"
                )
            }
            let actualCRC = CRC32.checksum(slice.rawCompressed)
            guard actualCRC == slice.crc32 else {
                let expHex = String(format: "0x%08X", slice.crc32)
                let actHex = String(format: "0x%08X", actualCRC)
                throw .damaged("CRC-32 mismatch for '\(path)': expected \(expHex), got \(actHex)")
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
            throw .damaged("Unsupported compression method \(slice.method) for '\(path)'")
        }
    }
}

package struct ZIPArchive: Sendable, Equatable {
    static let localHeaderSignature: UInt32 = 0x0403_4B50
    static let centralDirSignature: UInt32 = 0x0201_4B50
    static let eocdSignature: UInt32 = 0x0605_4B50
    static let zip64EOCDSignature: UInt32 = 0x0606_4B50
    static let zip64LocatorSignature: UInt32 = 0x0706_4B50
    static let ole2SignatureLE: UInt64 = 0xE11A_B1A1_E011_CFD0

    package static let methodStored: UInt16 = 0
    package static let methodDeflate: UInt16 = 8
    static let utf8LanguageFlag: UInt16 = 1 << 11
    static let encryptedFlagsMask: UInt16 = 0x0001 | 0x0040

    static let deterministicDOSDate: UInt16 = 0x0021 // 1980-01-01
    static let deterministicDOSTime: UInt16 = 0x0000 // 00:00:00

    static let entryRatioGraceBytes = 65_536
    static let archiveRatioGraceBytes = 262_144

    package var entries: [ZIPEntry]

    package init(entries: [ZIPEntry] = []) {
        self.entries = entries
    }

    package init(data: Data, limits: SecurityLimits = .standard) throws(OfficeError) {
        if data.count > limits.maxArchiveSize {
            throw .limitExceeded(
                "Archive size (\(data.count) bytes) exceeds maximum limit of \(limits.maxArchiveSize) bytes"
            )
        }

        self.entries = try data.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(OfficeError) in
            let cdInfo = try Self.locateAndResolveCentralDirectory(raw, fullData: data, limits: limits)
            return try Self.parseAllEntries(raw, fullData: data, cdInfo: cdInfo, limits: limits)
        }
    }

    package subscript(path: String) -> Data? {
        let query = Self.normalizeLookupPath(path)
        for entry in entries where Self.normalizeLookupPath(entry.path) == query {
            return entry.data
        }
        for entry in entries where Self.asciiEqualsIgnoreCase(Self.normalizeLookupPath(entry.path), query) {
            return entry.data
        }
        return nil
    }
}

// MARK: - Path Utilities and Central Directory Reader

extension ZIPArchive {
    private struct EOCDResolution {
        var entryCount: Int
        var cdSize: Int
        var cdOffset: Int
    }

    private struct ArchiveParseState {
        var seenLocalOffsets = Set<Int>()
        var seenNormalizedPaths = Set<String>()
        var localRanges: [(start: Int, end: Int)] = []
        var totalUncompressed = 0
        var totalDeflateCompressed = 0
        var totalDeflateUncompressed = 0
    }

    static func validateEntryPath(_ path: String) throws(OfficeError) {
        for byte in path.utf8 {
            if byte == 0 {
                throw .limitExceeded("ZIP entry path contains null byte")
            }
            if byte < 0x20 || byte == 0x7F {
                throw .limitExceeded("ZIP entry path contains control character")
            }
            if byte == 0x3A { // ':'
                throw .limitExceeded("Drive or scheme colon is not permitted in ZIP entry path '\(path)'")
            }
        }
        if path.hasPrefix("/") || path.hasPrefix("\\") {
            throw .limitExceeded("Leading slash or UNC path is not permitted in ZIP entry path '\(path)'")
        }
        let segments = path.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }
        if segments.contains("..") {
            throw .limitExceeded("Unsafe '..' segment in ZIP entry path '\(path)'")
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

    /// Zero-allocation ASCII case-insensitive substring match against a lowercase ASCII literal.
    static func asciiContainsLower(_ haystack: String, needle: StaticString) -> Bool {
        let needleLen = needle.utf8CodeUnitCount
        guard needleLen > 0 else { return true }
        var copy = haystack
        return copy.withUTF8 { hBuf in
            guard hBuf.count >= needleLen else { return false }
            let nPtr = needle.utf8Start
            let first = nPtr[0]
            let lastStart = hBuf.count - needleLen
            var i = 0
            while i <= lastStart {
                let b = hBuf[i]
                let lb = (b >= 0x41 && b <= 0x5A) ? (b + 32) : b
                if lb == first {
                    var j = 1
                    while j < needleLen {
                        let hb = hBuf[i + j]
                        let lhb = (hb >= 0x41 && hb <= 0x5A) ? (hb + 32) : hb
                        if lhb != nPtr[j] { break }
                        j += 1
                    }
                    if j == needleLen { return true }
                }
                i += 1
            }
            return false
        }
    }

    static func asciiHasSuffixLower(_ haystack: String, suffix: StaticString) -> Bool {
        let suffixLen = suffix.utf8CodeUnitCount
        var copy = haystack
        return copy.withUTF8 { hBuf in
            guard hBuf.count >= suffixLen else { return false }
            let start = hBuf.count - suffixLen
            let sPtr = suffix.utf8Start
            for j in 0..<suffixLen {
                let b = hBuf[start + j]
                let lb = (b >= 0x41 && b <= 0x5A) ? (b + 32) : b
                if lb != sPtr[j] { return false }
            }
            return true
        }
    }

    static func asciiHasPrefixLower(_ haystack: String, prefix: StaticString) -> Bool {
        let prefixLen = prefix.utf8CodeUnitCount
        var copy = haystack
        return copy.withUTF8 { hBuf in
            guard hBuf.count >= prefixLen else { return false }
            let pPtr = prefix.utf8Start
            for j in 0..<prefixLen {
                let b = hBuf[j]
                let lb = (b >= 0x41 && b <= 0x5A) ? (b + 32) : b
                if lb != pPtr[j] { return false }
            }
            return true
        }
    }

    /// End record plus the longest comment. Both ZIP readers search this range, so they accept the same archives.
    static let maxEOCDSearchLength = 22 + 65_535

    private static func locateAndResolveCentralDirectory(
        _ raw: UnsafeRawBufferPointer,
        fullData: Data,
        limits: SecurityLimits
    ) throws(OfficeError) -> EOCDResolution {
        let totalSize = raw.count
        if totalSize >= 8 && readUInt64LE(raw, at: 0) == ole2SignatureLE {
            try classifyOLE2Container(raw, fullData: fullData, limits: limits)
        }
        guard totalSize >= 22 else {
            throw .damaged("The file is too short to be a ZIP archive")
        }

        let minEOCDOffset = max(0, totalSize - maxEOCDSearchLength)
        var firstCandidateError: OfficeError?
        // Word and other producers leave stray bytes after the archive, so fall back to a record that ends early.
        for allowsTrailingBytes in [false, true] {
            for scan in stride(from: totalSize - 22, through: minEOCDOffset, by: -1)
            where readUInt32LE(raw, at: scan) == eocdSignature {
                let end = scan + 22 + Int(readUInt16LE(raw, at: scan + 20))
                guard allowsTrailingBytes ? end < totalSize : end == totalSize else { continue }
                do throws(OfficeError) {
                    return try resolveEOCD(raw, eocdOffset: scan)
                } catch {
                    firstCandidateError = firstCandidateError ?? error
                }
            }
        }

        if let firstCandidateError {
            throw firstCandidateError
        }
        throw .damaged("The end of the ZIP archive is missing. The file may be incomplete")
    }

    private static func parseAllEntries(
        _ raw: UnsafeRawBufferPointer,
        fullData: Data,
        cdInfo: EOCDResolution,
        limits: SecurityLimits
    ) throws(OfficeError) -> [ZIPEntry] {
        if cdInfo.entryCount > limits.maxEntryCount {
            throw .limitExceeded(
                "Archive entry count (\(cdInfo.entryCount)) exceeds maximum limit of \(limits.maxEntryCount)"
            )
        }

        let cdEnd = cdInfo.cdOffset + cdInfo.cdSize
        var result: [ZIPEntry] = []
        result.reserveCapacity(cdInfo.entryCount)
        var state = ArchiveParseState()
        state.seenLocalOffsets.reserveCapacity(cdInfo.entryCount)
        state.localRanges.reserveCapacity(cdInfo.entryCount)

        var cursor = cdInfo.cdOffset
        for _ in 0..<cdInfo.entryCount {
            let parsed = try parseSingleCentralEntry(
                raw,
                fullData: fullData,
                cursor: cursor,
                cdInfo: cdInfo,
                limits: limits,
                state: &state
            )
            result.append(parsed.entry)
            cursor = parsed.nextCursor
        }

        guard cursor == cdEnd else {
            throw .damaged("Central directory size does not match parsed entries")
        }
        try validateAggregateRatio(state: state, limits: limits)
        try verifyNonOverlappingLocalRanges(&state.localRanges)
        return result
    }

    private struct RawCentralHeader {
        let flags: UInt16
        let method: UInt16
        let expectedCRC: UInt32
        let nameStart: Int
        let nameLen: Int
        let extraStart: Int
        let extraLen: Int
        let cdRecordEnd: Int
        let compSize64: UInt64
        let uncompSize64: UInt64
        let localOffset64: UInt64
    }

    private static func readCentralHeader(
        _ raw: UnsafeRawBufferPointer,
        cursor: Int,
        cdOffset: Int,
        cdEnd: Int
    ) throws(OfficeError) -> RawCentralHeader {
        guard cursor + 46 <= cdEnd else {
            throw .damaged("Truncated central directory header")
        }
        guard readUInt32LE(raw, at: cursor) == centralDirSignature else {
            throw .damaged("Invalid central directory file header signature")
        }

        let flags = readUInt16LE(raw, at: cursor + 8)
        if (flags & encryptedFlagsMask) != 0 {
            throw .unsupportedEncryption("Encrypted ZIP entries are not supported")
        }
        let method = readUInt16LE(raw, at: cursor + 10)
        let expectedCRC = readUInt32LE(raw, at: cursor + 16)
        let compSize32 = readUInt32LE(raw, at: cursor + 20)
        let uncompSize32 = readUInt32LE(raw, at: cursor + 24)
        let nameLen = Int(readUInt16LE(raw, at: cursor + 28))
        let extraLen = Int(readUInt16LE(raw, at: cursor + 30))
        let commentLen = Int(readUInt16LE(raw, at: cursor + 32))
        let diskStart16 = readUInt16LE(raw, at: cursor + 34)
        let localOffset32 = readUInt32LE(raw, at: cursor + 42)

        let (cdNameEnd, cdOv1) = (cursor + 46).addingReportingOverflow(nameLen)
        let (cdExtraEnd, cdOv2) = cdNameEnd.addingReportingOverflow(extraLen)
        let (cdRecordEnd, cdOv3) = cdExtraEnd.addingReportingOverflow(commentLen)
        guard !cdOv1, !cdOv2, !cdOv3, cdRecordEnd <= cdEnd else {
            throw .damaged("Central directory entry extends past central directory bounds")
        }

        let nameStart = cursor + 46
        let extraStart = cdNameEnd
        let resolved64 = try resolveZIP64ExtraField(
            raw,
            offset: extraStart,
            length: extraLen,
            uncompSize32: uncompSize32,
            compSize32: compSize32,
            localOffset32: localOffset32,
            diskStart16: diskStart16,
            cdOffset: UInt64(cdOffset),
            isValidLocalHeaderOffset: { loc in
                guard let idx = Int(exactly: loc), idx >= 0, idx + 30 <= cdOffset else { return false }
                return readUInt32LE(raw, at: idx) == localHeaderSignature
            }
        )
        if resolved64.diskStart != 0 {
            throw .damaged("Multi-disk ZIP entries are not supported")
        }

        return RawCentralHeader(
            flags: flags,
            method: method,
            expectedCRC: expectedCRC,
            nameStart: nameStart,
            nameLen: nameLen,
            extraStart: extraStart,
            extraLen: extraLen,
            cdRecordEnd: cdRecordEnd,
            compSize64: resolved64.compSize,
            uncompSize64: resolved64.uncompSize,
            localOffset64: resolved64.localOffset
        )
    }

    /// Some exporters mark folders only with the MS-DOS directory attribute and leave out the trailing slash.
    /// Kept as a part, the folder "xl" collides with the parts inside it, and LibreOffice refuses the package.
    static func isUnmarkedDirectory(_ raw: UnsafeRawBufferPointer, cursor: Int, size: UInt64) -> Bool {
        size == 0 && readUInt32LE(raw, at: cursor + 38) & 0x10 != 0
    }

    private static func parseSingleCentralEntry(
        _ raw: UnsafeRawBufferPointer,
        fullData: Data,
        cursor: Int,
        cdInfo: EOCDResolution,
        limits: SecurityLimits,
        state: inout ArchiveParseState
    ) throws(OfficeError) -> (entry: ZIPEntry, nextCursor: Int) {
        let hdr = try readCentralHeader(
            raw,
            cursor: cursor,
            cdOffset: cdInfo.cdOffset,
            cdEnd: cdInfo.cdOffset + cdInfo.cdSize
        )
        let flags = hdr.flags
        let method = hdr.method
        let expectedCRC = hdr.expectedCRC
        let nameStart = hdr.nameStart
        let nameLen = hdr.nameLen
        let extraStart = hdr.extraStart
        let extraLen = hdr.extraLen
        let cdRecordEnd = hdr.cdRecordEnd
        let resolved64 = (
            compSize: hdr.compSize64,
            uncompSize: hdr.uncompSize64,
            localOffset: hdr.localOffset64
        )

        let nameBytes = UnsafeRawBufferPointer(rebasing: raw[nameStart..<(nameStart + nameLen)])
        if nameBytes.contains(0) {
            throw .limitExceeded("ZIP entry path contains null byte")
        }
        var path = try decodeEntryPath(
            nameBytes,
            rawArchive: raw,
            extraOffset: extraStart,
            extraLength: extraLen,
            isUTF8FlagSet: (flags & utf8LanguageFlag) != 0
        )
        try validateEntryPath(path)
        if !path.hasSuffix("/"), isUnmarkedDirectory(raw, cursor: cursor, size: resolved64.uncompSize) { path += "/" }

        guard let compSize = Int(exactly: resolved64.compSize),
              let uncompSize = Int(exactly: resolved64.uncompSize),
              let localOffset = Int(exactly: resolved64.localOffset),
              compSize >= 0, uncompSize >= 0 else {
            throw .damaged("ZIP entry size or offset exceeds platform address space")
        }

        let trimmed = stripLeadingSlashes(path)
        let isDirectoryEntry = (trimmed.hasSuffix("/") || trimmed.hasSuffix("\\")) && uncompSize == 0
        if !isDirectoryEntry {
            let normKey = OPCPackage.canonicalKey(OPCPackage.normalizePartPath(trimmed))
            if !state.seenNormalizedPaths.insert(normKey).inserted {
                throw .damaged("Duplicate normalized entry '\(path)' in ZIP archive")
            }
        }

        try validateEntryLimitsAndRatio(
            path: path,
            method: method,
            compSize: compSize,
            uncompSize: uncompSize,
            limits: limits,
            state: &state
        )

        if !state.seenLocalOffsets.insert(localOffset).inserted {
            throw .damaged("Duplicate local header offset in ZIP central directory")
        }

        let dataRange = try validateLocalHeaderAndDataRange(
            raw,
            path: path,
            method: method,
            nameStart: nameStart,
            nameLen: nameLen,
            localOffset: localOffset,
            compSize: compSize,
            cdOffset: cdInfo.cdOffset
        )
        state.localRanges.append((start: localOffset, end: dataRange.end))

        let baseIndex = fullData.startIndex
        let rawSlice: Data = compSize > 0
            ? fullData[(baseIndex + dataRange.start)..<(baseIndex + dataRange.end)]
            : Data()
        let slice = CompressedEntrySlice(
            rawCompressed: rawSlice,
            method: method,
            crc32: expectedCRC,
            uncompressedSize: uncompSize,
            maxCompressionRatio: limits.maxCompressionRatio
        )
        let entry = ZIPEntry(
            path: path,
            payload: .compressed(slice),
            compress: method == methodDeflate
        )
        return (entry, cdRecordEnd)
    }

    private static func validateEntryLimitsAndRatio(
        path: String,
        method: UInt16,
        compSize: Int,
        uncompSize: Int,
        limits: SecurityLimits,
        state: inout ArchiveParseState
    ) throws(OfficeError) {
        guard method == methodStored || method == methodDeflate else {
            throw .damaged("Unsupported compression method \(method) for '\(path)'")
        }
        if method == methodStored && compSize != uncompSize {
            throw .damaged("Stored entry '\(path)' size mismatch (\(compSize) != \(uncompSize))")
        }
        if uncompSize > limits.maxEntryUncompressedSize {
            let maxEntry = limits.maxEntryUncompressedSize
            throw .limitExceeded(
                "Entry '\(path)' uncompressed size (\(uncompSize) bytes) exceeds limit of \(maxEntry) bytes"
            )
        }
        let (projectedTotal, totalOverflow) = state.totalUncompressed.addingReportingOverflow(uncompSize)
        if totalOverflow || projectedTotal > limits.maxTotalUncompressedSize {
            throw .limitExceeded(
                "Total uncompressed size exceeds limit of \(limits.maxTotalUncompressedSize) bytes"
            )
        }

        if method == methodDeflate && limits.maxCompressionRatio > 0 {
            let effectiveComp = max(compSize, 1)
            let (entryLimit, entryOv) = effectiveComp.multipliedReportingOverflow(by: limits.maxCompressionRatio)
            if !entryOv && uncompSize > entryRatioGraceBytes && uncompSize > entryLimit {
                throw .limitExceeded(
                    "Compression ratio exceeds maximum allowed ratio of \(limits.maxCompressionRatio):1"
                )
            }

            let (newDeflateComp, ov1) = state.totalDeflateCompressed.addingReportingOverflow(compSize)
            let (newDeflateUncomp, ov2) = state.totalDeflateUncompressed.addingReportingOverflow(uncompSize)
            if ov1 || ov2 {
                throw .limitExceeded("Cumulative DEFLATE size overflow")
            }
            state.totalDeflateCompressed = newDeflateComp
            state.totalDeflateUncompressed = newDeflateUncomp
        }

        state.totalUncompressed = projectedTotal
    }

    /// Evaluated once after every entry is counted, so the verdict never depends on entry order
    /// (matches `StreamingZIPArchive`).
    private static func validateAggregateRatio(state: ArchiveParseState, limits: SecurityLimits) throws(OfficeError) {
        guard limits.maxCompressionRatio > 0 else { return }
        let (archiveLimit, archOv) = max(state.totalDeflateCompressed, 1)
            .multipliedReportingOverflow(by: limits.maxCompressionRatio)
        if !archOv
            && state.totalDeflateUncompressed > archiveRatioGraceBytes
            && state.totalDeflateUncompressed > archiveLimit {
            throw .limitExceeded(
                "Archive compression ratio exceeds maximum allowed ratio of \(limits.maxCompressionRatio):1"
            )
        }
    }

    private static func validateLocalHeaderAndDataRange(
        _ raw: UnsafeRawBufferPointer,
        path: String,
        method: UInt16,
        nameStart: Int,
        nameLen: Int,
        localOffset: Int,
        compSize: Int,
        cdOffset: Int
    ) throws(OfficeError) -> (start: Int, end: Int) {
        let (localHeaderEnd, hdrOv) = localOffset.addingReportingOverflow(30)
        guard localOffset >= 0, !hdrOv, localHeaderEnd <= cdOffset else {
            throw .damaged("Local file header offset out of bounds for '\(path)'")
        }
        guard readUInt32LE(raw, at: localOffset) == localHeaderSignature else {
            throw .damaged("Invalid local file header signature for '\(path)'")
        }

        let localFlags = readUInt16LE(raw, at: localOffset + 6)
        if (localFlags & encryptedFlagsMask) != 0 {
            throw .unsupportedEncryption("Encrypted ZIP entries are not supported")
        }

        let localMethod = readUInt16LE(raw, at: localOffset + 8)
        guard localMethod == method else {
            throw .damaged("Compression method mismatch between local and central header for '\(path)'")
        }

        let localNameLen = Int(readUInt16LE(raw, at: localOffset + 26))
        let localExtraLen = Int(readUInt16LE(raw, at: localOffset + 28))
        let (localNameEnd, nameOv) = localHeaderEnd.addingReportingOverflow(localNameLen)
        let (dataStart, extraOv) = localNameEnd.addingReportingOverflow(localExtraLen)
        let (dataEnd, endOverflow) = dataStart.addingReportingOverflow(compSize)
        guard !nameOv, !extraOv, !endOverflow,
              dataStart >= 0, localNameEnd <= cdOffset, dataEnd <= cdOffset else {
            throw .damaged("Compressed data range out of bounds for '\(path)'")
        }
        if localNameLen > 0 {
            guard localNameLen == nameLen else {
                throw .damaged("Local and central directory filename length mismatch for '\(path)'")
            }
            for nIdx in 0..<nameLen where raw[localOffset + 30 + nIdx] != raw[nameStart + nIdx] {
                throw .damaged("Local and central directory filename mismatch for '\(path)'")
            }
        }
        return (dataStart, dataEnd)
    }

    private static func verifyNonOverlappingLocalRanges(_ ranges: inout [(start: Int, end: Int)]) throws(OfficeError) {
        guard ranges.count > 1 else { return }
        ranges.sort { $0.start < $1.start }
        for idx in 1..<ranges.count where ranges[idx - 1].end > ranges[idx].start {
            throw .damaged("Overlapping local file entry ranges in ZIP archive")
        }
    }

    private static func resolveEOCD(
        _ raw: UnsafeRawBufferPointer,
        eocdOffset: Int
    ) throws(OfficeError) -> EOCDResolution {
        let entryCount: Int
        let cdSize: Int
        let cdOffset: Int
        var centralDirLimitOffset = eocdOffset

        if eocdOffset >= 20 && readUInt32LE(raw, at: eocdOffset - 20) == zip64LocatorSignature {
            let z64 = try resolveZIP64EOCD(raw, locatorOffset: eocdOffset - 20)
            entryCount = z64.entryCount
            cdSize = z64.cdSize
            cdOffset = z64.cdOffset
            centralDirLimitOffset = z64.z64Offset
        } else {
            let diskNumber = readUInt16LE(raw, at: eocdOffset + 4)
            let cdDiskNumber = readUInt16LE(raw, at: eocdOffset + 6)
            let diskEntries16 = readUInt16LE(raw, at: eocdOffset + 8)
            let totalEntries16 = readUInt16LE(raw, at: eocdOffset + 10)
            let cdSize32 = readUInt32LE(raw, at: eocdOffset + 12)
            let cdOffset32 = readUInt32LE(raw, at: eocdOffset + 16)

            if diskNumber != 0 || cdDiskNumber != 0 || diskEntries16 != totalEntries16 {
                throw .damaged("Multi-disk ZIP archives are not supported")
            }
            if totalEntries16 == 0xFFFF || cdSize32 == 0xFFFF_FFFF || cdOffset32 == 0xFFFF_FFFF {
                throw .damaged("Missing ZIP64 locator for 0xFFFF/0xFFFFFFFF EOCD fields")
            }
            guard let cs = Int(exactly: cdSize32), let co = Int(exactly: cdOffset32) else {
                throw .damaged("Central directory bounds exceed platform address space")
            }
            entryCount = Int(totalEntries16)
            cdSize = cs
            cdOffset = co
        }

        guard cdOffset >= 0, cdSize >= 0,
              cdOffset <= centralDirLimitOffset,
              cdSize <= centralDirLimitOffset - cdOffset else {
            throw .damaged("Central directory bounds are out of range")
        }

        if entryCount > 0 {
            guard cdSize >= 46,
                  readUInt32LE(raw, at: cdOffset) == centralDirSignature else {
                throw .damaged("Invalid central directory file header signature")
            }
        }

        return EOCDResolution(entryCount: entryCount, cdSize: cdSize, cdOffset: cdOffset)
    }

    private static func resolveZIP64EOCD(
        _ raw: UnsafeRawBufferPointer,
        locatorOffset: Int
    ) throws(OfficeError) -> (entryCount: Int, cdSize: Int, cdOffset: Int, z64Offset: Int) {
        let z64Disk = readUInt32LE(raw, at: locatorOffset + 4)
        let z64EOCDOffset64 = readUInt64LE(raw, at: locatorOffset + 8)
        let totalDisks = readUInt32LE(raw, at: locatorOffset + 16)
        if z64Disk != 0 || (totalDisks != 0 && totalDisks != 1) {
            throw .damaged("Multi-disk ZIP64 archives are not supported")
        }
        guard let z64Offset = Int(exactly: z64EOCDOffset64),
              z64Offset >= 0,
              z64Offset + 56 <= locatorOffset,
              readUInt32LE(raw, at: z64Offset) == zip64EOCDSignature else {
            throw .damaged("Invalid or truncated ZIP64 end of central directory record")
        }
        let z64RecordSize = readUInt64LE(raw, at: z64Offset + 4)
        let (totalZ64Bytes64, z64Ov) = z64RecordSize.addingReportingOverflow(12)
        guard z64RecordSize >= 44,
              !z64Ov,
              let totalZ64Bytes = Int(exactly: totalZ64Bytes64),
              totalZ64Bytes <= locatorOffset - z64Offset else {
            throw .damaged("Invalid ZIP64 end of central directory record size")
        }

        let z64DiskNum = readUInt32LE(raw, at: z64Offset + 16)
        let z64CDDiskNum = readUInt32LE(raw, at: z64Offset + 20)
        let z64DiskEntries = readUInt64LE(raw, at: z64Offset + 24)
        let z64TotalEntries = readUInt64LE(raw, at: z64Offset + 32)
        let z64CDSize = readUInt64LE(raw, at: z64Offset + 40)
        let z64CDOffset = readUInt64LE(raw, at: z64Offset + 48)

        if z64DiskNum != 0 || z64CDDiskNum != 0 || z64DiskEntries != z64TotalEntries {
            throw .damaged("Multi-disk ZIP64 archives are not supported")
        }
        guard let ec = Int(exactly: z64TotalEntries),
              let cs = Int(exactly: z64CDSize),
              let co = Int(exactly: z64CDOffset) else {
            throw .damaged("ZIP64 central directory exceeds platform address space")
        }
        return (ec, cs, co, z64Offset)
    }

    static func readUInt16LE(_ raw: UnsafeRawBufferPointer, at offset: Int) -> UInt16 {
        let b0 = UInt16(raw[offset])
        let b1 = UInt16(raw[offset + 1])
        return b0 | (b1 << 8)
    }

    static func readUInt32LE(_ raw: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
        let b0 = UInt32(raw[offset])
        let b1 = UInt32(raw[offset + 1])
        let b2 = UInt32(raw[offset + 2])
        let b3 = UInt32(raw[offset + 3])
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }

    static func readUInt64LE(_ raw: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(raw, at: offset))
        let hi = UInt64(readUInt32LE(raw, at: offset + 4))
        return lo | (hi << 32)
    }
}
