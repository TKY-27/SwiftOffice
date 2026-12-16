import Foundation
#if canImport(Darwin)
import zlib
#elseif canImport(CZLib)
import CZLib
#endif

// MARK: - Incremental Fixed-RAM Entry Inflater Stream

package final class StreamingZIPEntryStream {
    private let meta: StreamingZIPEntryMeta
    private let payloadStartOffset: UInt64
    private let readCompressedSlice: (UInt64, Int) throws(OfficeError) -> Data
    private let chunkSize: Int
    private let limits: SecurityLimits

    private var compressedConsumed: UInt64 = 0
    private var uncompressedProduced: UInt64 = 0
    private var runningCRC32: UInt32 = 0
    private var isFinished = false

    #if canImport(Darwin) || canImport(CZLib)
    private var zStream = z_stream()
    private var zInitialized = false
    private var inputBuffer = Data()
    private var inputCursor = 0
    #else
    private var fallbackMaterialized: Data?
    private var fallbackCursor = 0
    #endif

    init(
        meta: StreamingZIPEntryMeta,
        payloadStartOffset: UInt64,
        readCompressedSlice: @escaping (UInt64, Int) throws(OfficeError) -> Data,
        chunkSize: Int,
        limits: SecurityLimits
    ) throws(OfficeError) {
        self.meta = meta
        self.payloadStartOffset = payloadStartOffset
        self.readCompressedSlice = readCompressedSlice
        self.chunkSize = chunkSize
        self.limits = limits

        #if canImport(Darwin) || canImport(CZLib)
        if meta.method == ZIPArchive.methodDeflate && (meta.uncompressedSize > 0 || meta.compressedSize > 0) {
            let st = inflateInit2_(
                &zStream,
                -MAX_WBITS,
                ZLIB_VERSION,
                Int32(MemoryLayout<z_stream>.size)
            )
            guard st == Z_OK else {
                throw .invalidArchive("Failed to initialize incremental DEFLATE stream (status \(st))")
            }
            zInitialized = true
        }
        #endif
    }

    deinit {
        #if canImport(Darwin) || canImport(CZLib)
        if zInitialized {
            inflateEnd(&zStream)
        }
        #endif
    }

    package func nextChunk() throws(OfficeError) -> Data? {
        if isFinished { return nil }
        if meta.uncompressedSize == 0 && meta.compressedSize == 0 {
            if meta.crc32 != 0 {
                throw .invalidArchive("CRC-32 mismatch on empty entry '\(meta.path)'")
            }
            isFinished = true
            return nil
        }

        if meta.method == ZIPArchive.methodStored {
            return try nextStoredChunk()
        }
        return try nextDeflateChunk()
    }

    private func nextStoredChunk() throws(OfficeError) -> Data? {
        guard meta.compressedSize == meta.uncompressedSize else {
            throw .invalidArchive("Stored entry '\(meta.path)' compressed/uncompressed size mismatch")
        }
        let remaining = meta.compressedSize - compressedConsumed
        if remaining == 0 {
            try verifyFinalIntegrity()
            isFinished = true
            return nil
        }
        let step = Int(min(remaining, UInt64(chunkSize)))
        let chunk = try readCompressedSlice(payloadStartOffset + compressedConsumed, step)
        compressedConsumed += UInt64(step)
        try recordProducedChunk(chunk)
        if compressedConsumed == meta.compressedSize {
            try verifyFinalIntegrity()
            isFinished = true
        }
        return chunk
    }

    private func nextDeflateChunk() throws(OfficeError) -> Data? {
        #if canImport(Darwin) || canImport(CZLib)
        return try nextZlibDeflateChunk()
        #else
        return try nextFallbackDeflateChunk()
        #endif
    }

    #if canImport(Darwin) || canImport(CZLib)
    private func nextZlibDeflateChunk() throws(OfficeError) -> Data? {
        var outScratch = Data(count: chunkSize)
        var outCount = 0

        while outCount == 0 {
            if inputCursor >= inputBuffer.count && compressedConsumed < meta.compressedSize {
                let rem = meta.compressedSize - compressedConsumed
                let readLen = Int(min(rem, UInt64(chunkSize)))
                inputBuffer = try readCompressedSlice(payloadStartOffset + compressedConsumed, readLen)
                compressedConsumed += UInt64(readLen)
                inputCursor = 0
            }

            let feedCount = inputBuffer.count - inputCursor
            let availOutBefore = chunkSize - outCount

            let status: Int32 = inputBuffer.withTypedUnsafeBytes { (inRaw: UnsafeRawBufferPointer) -> Int32 in
                outScratch.withTypedUnsafeMutableBytes { (outRaw: UnsafeMutableRawBufferPointer) -> Int32 in
                    if feedCount > 0, let inBase = inRaw.baseAddress?.assumingMemoryBound(to: Bytef.self) {
                        zStream.next_in = UnsafeMutablePointer(mutating: inBase.advanced(by: inputCursor))
                    } else {
                        zStream.next_in = nil
                    }
                    zStream.avail_in = uInt(feedCount)
                    zStream.next_out = outRaw.baseAddress?.assumingMemoryBound(to: Bytef.self).advanced(by: outCount)
                    zStream.avail_out = uInt(availOutBefore)
                    return inflate(&zStream, Z_NO_FLUSH)
                }
            }

            let consumedNow = feedCount - Int(zStream.avail_in)
            inputCursor += consumedNow
            let producedNow = availOutBefore - Int(zStream.avail_out)
            outCount += producedNow

            if status == Z_STREAM_END {
                outScratch.count = outCount
                if outCount > 0 {
                    try recordProducedChunk(outScratch)
                }
                try verifyFinalIntegrity()
                isFinished = true
                return outCount > 0 ? outScratch : nil
            }

            if status == Z_OK || status == Z_BUF_ERROR {
                if producedNow == 0 && consumedNow == 0 && compressedConsumed >= meta.compressedSize {
                    throw .invalidArchive("Truncated DEFLATE stream for entry '\(meta.path)'")
                }
                continue
            }
            throw .invalidArchive("Corrupted DEFLATE stream for entry '\(meta.path)' (status \(status))")
        }

        outScratch.count = outCount
        try recordProducedChunk(outScratch)
        return outScratch
    }
    #else
    private func nextFallbackDeflateChunk() throws(OfficeError) -> Data? {
        if fallbackMaterialized == nil {
            guard let compLen = Int(exactly: meta.compressedSize),
                  let expectedInt = Int(exactly: meta.uncompressedSize) else {
                throw .securityLimitExceeded("Entry '\(meta.path)' exceeds 32-bit platform memory limits")
            }
            let compBytes = try readCompressedSlice(payloadStartOffset, compLen)
            compressedConsumed = meta.compressedSize
            let inflated = try compBytes.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(OfficeError) in
                try PureDeflateCodec.inflate(
                    raw,
                    expectedSize: expectedInt,
                    maxUncompressedSize: limits.maxEntryUncompressedSize,
                    maxCompressionRatio: limits.maxCompressionRatio
                )
            }
            fallbackMaterialized = inflated
            fallbackCursor = 0
        }
        guard let buf = fallbackMaterialized else { return nil }
        if fallbackCursor >= buf.count {
            try verifyFinalIntegrity()
            isFinished = true
            return nil
        }
        let end = min(fallbackCursor + chunkSize, buf.count)
        let slice = Data(buf[fallbackCursor..<end])
        fallbackCursor = end
        try recordProducedChunk(slice)
        if fallbackCursor >= buf.count {
            try verifyFinalIntegrity()
            isFinished = true
        }
        return slice
    }
    #endif

    private func recordProducedChunk(_ chunk: Data) throws(OfficeError) {
        let (nextTotal, ov) = uncompressedProduced.addingReportingOverflow(UInt64(chunk.count))
        if ov || nextTotal > UInt64(max(0, limits.maxEntryUncompressedSize)) {
            throw .securityLimitExceeded(
                "Entry '\(meta.path)' decompressed output exceeds limit (\(limits.maxEntryUncompressedSize) bytes)"
            )
        }
        if nextTotal > meta.uncompressedSize {
            let msg = "Entry '\(meta.path)' decompressed output (\(nextTotal)) exceeds declared size (\(meta.uncompressedSize))"
            throw .invalidArchive(msg)
        }
        if limits.maxCompressionRatio > 0 && nextTotal > 65_536 {
            let denom = max(1, compressedConsumed)
            let (prod, rOv) = denom.multipliedReportingOverflow(by: UInt64(limits.maxCompressionRatio))
            if !rOv && nextTotal > prod {
                throw .securityLimitExceeded(
                    "Entry '\(meta.path)' decompression ratio exceeds limit of \(limits.maxCompressionRatio):1"
                )
            }
        }
        uncompressedProduced = nextTotal
        chunk.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            runningCRC32 = CRC32.checksum(raw, initial: runningCRC32)
        }
    }

    private func verifyFinalIntegrity() throws(OfficeError) {
        if uncompressedProduced != meta.uncompressedSize {
            throw .invalidArchive(
                "Entry '\(meta.path)' size mismatch: expected \(meta.uncompressedSize), got \(uncompressedProduced)"
            )
        }
        if runningCRC32 != meta.crc32 {
            let expHex = String(format: "0x%08X", meta.crc32)
            let actHex = String(format: "0x%08X", runningCRC32)
            throw .invalidArchive("Entry '\(meta.path)' CRC-32 mismatch: expected \(expHex), got \(actHex)")
        }
    }
}
