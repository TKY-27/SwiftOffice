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
        get { (try? decodedPayload()) ?? Data() }
        set { payload = .uncompressed(newValue) }
    }

    fileprivate func decodedPayload() throws(OfficeError) -> Data {
        switch payload {
        case .uncompressed(let bytes):
            return bytes
        case .compressed(let slice):
            return try Self.decodeSlice(
                slice, path: path, maxEntrySize: slice.uncompressedSize, maxRatio: slice.maxCompressionRatio
            )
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
        guard let left = try? lhs.decodedPayload(), let right = try? rhs.decodedPayload() else { return false }
        return left == right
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

    package static let methodStored: UInt16 = 0
    package static let methodDeflate: UInt16 = 8
    static let utf8LanguageFlag: UInt16 = 1 << 11
    static let encryptedFlagsMask: UInt16 = 0x0001 | 0x0040

    static let deterministicDOSDate: UInt16 = 0x0021 // 1980-01-01
    static let deterministicDOSTime: UInt16 = 0x0000 // 00:00:00

    static let entryRatioGraceBytes = 65_536

    package var entries: [ZIPEntry]

    package init(entries: [ZIPEntry] = []) {
        self.entries = entries
    }

    package init(data: Data, limits: SecurityLimits = .standard) throws(OfficeError) {
        let archive = try StreamingZIPArchive(data: data, limits: limits)
        self.entries = archive.orderedEntries.map { meta in
            // The shared index has checked the full range against this Data's size and adjacent entries.
            let start = data.startIndex + Int(meta.payloadOffset)
            let end = start + Int(meta.compressedSize)
            let slice = CompressedEntrySlice(
                rawCompressed: data[start..<end],
                method: meta.method,
                crc32: meta.crc32,
                uncompressedSize: Int(meta.uncompressedSize),
                maxCompressionRatio: limits.maxCompressionRatio
            )
            return ZIPEntry(path: meta.path, payload: .compressed(slice), compress: meta.method == Self.methodDeflate)
        }
    }

    package subscript(path: String) -> Data? {
        try? entry(for: path)?.decodedPayload()
    }

    package func entryData(_ path: String, limits: SecurityLimits = .standard) throws(OfficeError) -> Data? {
        try entry(for: path)?.decodedData(limits: limits)
    }

    private func entry(for path: String) -> ZIPEntry? {
        let key = OPCPackage.canonicalPartKey(path)
        return entries.first { OPCPackage.canonicalPartKey(OPCPackage.percentDecodePath($0.path)) == key }
            ?? entries.first { OPCPackage.canonicalPartKey($0.path) == key }
    }
}

// MARK: - Path Utilities and Central Directory Reader

extension ZIPArchive {
    static func validateEntryPath(_ path: String) throws(OfficeError) {
        guard !path.isEmpty else { throw .damaged("Empty ZIP entry filename") }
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

    static func recordEntryPath(_ path: String, size: Int, seen: inout Set<String>) throws(OfficeError) {
        if size == 0 && (path.hasSuffix("/") || path.hasSuffix("\\")) { return }
        guard seen.insert(OPCPackage.canonicalPartKey(path)).inserted else {
            throw .damaged("Duplicate normalized entry '\(path)' in ZIP archive")
        }
    }

    static func stripLeadingSlashes(_ path: String) -> String {
        var idx = path.startIndex
        while idx < path.endIndex && (path[idx] == "/" || path[idx] == "\\") {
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

    /// Zero-allocation ASCII case-insensitive substring (or suffix when `atEnd` is true) match
    /// against a lowercase ASCII literal.
    static func asciiContainsLower(_ haystack: String, needle: StaticString, atEnd: Bool = false) -> Bool {
        let needleLen = needle.utf8CodeUnitCount
        guard needleLen > 0 else { return true }
        var copy = haystack
        return copy.withUTF8 { hBuf in
            guard hBuf.count >= needleLen else { return false }
            let nPtr = needle.utf8Start
            let first = nPtr[0]
            let lastStart = hBuf.count - needleLen
            var i = atEnd ? lastStart : 0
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

    /// End record plus the longest comment.
    static let maxEOCDSearchLength = 22 + 65_535

    static func validateEntryRatio(compressed: Int, uncompressed: Int, maxRatio: Int) throws(OfficeError) {
        guard maxRatio > 0, uncompressed > entryRatioGraceBytes else { return }
        let (cap, overflow) = max(compressed, 1).multipliedReportingOverflow(by: maxRatio)
        if !overflow, uncompressed > cap {
            throw .limitExceeded("Compression ratio exceeds maximum allowed ratio of \(maxRatio):1")
        }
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
