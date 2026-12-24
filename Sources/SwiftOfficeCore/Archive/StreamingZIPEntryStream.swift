import Foundation
#if canImport(Darwin)
import zlib
#elseif canImport(CZLib)
import CZLib
#endif

// MARK: - Incremental Entry Inflater Stream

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
    static let zlibUnavailable = false
    #else
    static let zlibUnavailable = true
    #endif

    /// Set when zlib is unavailable (Windows, WASI): inflates in bounded chunks with a 32 KB window.
    private let pureInflater: PureDeflateStream?
    #if canImport(Darwin) || canImport(CZLib)
    private var zStream = z_stream()
    private var zInitialized = false
    private var inputBuffer = Data()
    private var inputCursor = 0
    #endif

    /// - Parameter usePureSwiftInflater: defaults to `true` only where zlib is unavailable; tests set it
    ///   to exercise the Windows/WASI path on zlib platforms.
    init(
        meta: StreamingZIPEntryMeta,
        payloadStartOffset: UInt64,
        readCompressedSlice: @escaping (UInt64, Int) throws(OfficeError) -> Data,
        chunkSize: Int,
        limits: SecurityLimits,
        usePureSwiftInflater: Bool = StreamingZIPEntryStream.zlibUnavailable
    ) throws(OfficeError) {
        self.meta = meta
        self.payloadStartOffset = payloadStartOffset
        self.readCompressedSlice = readCompressedSlice
        self.chunkSize = chunkSize
        self.limits = limits
        let needsInflater = meta.method == ZIPArchive.methodDeflate
            && (meta.uncompressedSize > 0 || meta.compressedSize > 0)
        self.pureInflater = needsInflater && usePureSwiftInflater ? PureDeflateStream() : nil

        #if canImport(Darwin) || canImport(CZLib)
        if needsInflater && pureInflater == nil {
            let st = inflateInit2_(
                &zStream,
                -MAX_WBITS,
                ZLIB_VERSION,
                Int32(MemoryLayout<z_stream>.size)
            )
            guard st == Z_OK else {
                throw .damaged("Failed to initialize incremental DEFLATE stream (status \(st))")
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
                throw .damaged("CRC-32 mismatch on empty entry '\(meta.path)'")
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
            throw .damaged("Stored entry '\(meta.path)' compressed/uncompressed size mismatch")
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
        if let pureInflater {
            return try nextPureDeflateChunk(pureInflater)
        }
        #if canImport(Darwin) || canImport(CZLib)
        return try nextZlibDeflateChunk()
        #else
        throw .damaged("No DEFLATE decoder available for entry '\(meta.path)'")
        #endif
    }

    /// Pulls at most one `chunkSize` slice of compressed input per refill, so memory stays O(chunkSize).
    private func nextPureDeflateChunk(_ inflater: PureDeflateStream) throws(OfficeError) -> Data? {
        var out = Data()
        while out.count < chunkSize && !inflater.isFinished {
            let produced = try inflater.read(maxCount: chunkSize - out.count)
            out.append(produced)
            guard produced.isEmpty, !inflater.isFinished else { continue }
            if compressedConsumed >= meta.compressedSize {
                inflater.endInput()
                continue
            }
            let readLen = Int(min(meta.compressedSize - compressedConsumed, UInt64(chunkSize)))
            inflater.feed(try readCompressedSlice(payloadStartOffset + compressedConsumed, readLen))
            compressedConsumed += UInt64(readLen)
        }
        if !out.isEmpty {
            try recordProducedChunk(out)
        }
        if !inflater.isFinished && uncompressedProduced == meta.uncompressedSize {
            try drainPureDeflateEndOfStream(inflater)
        }
        if inflater.isFinished {
            try verifyFinalIntegrity()
            isFinished = true
        }
        return out.isEmpty ? nil : out
    }

    private func drainPureDeflateEndOfStream(_ inflater: PureDeflateStream) throws(OfficeError) {
        while !inflater.isFinished {
            let extra = try inflater.read(maxCount: 1)
            if !extra.isEmpty {
                throw .damaged(
                    "Entry '\(meta.path)' decompressed output exceeds declared size (\(meta.uncompressedSize))"
                )
            }
            guard !inflater.isFinished else { break }
            if compressedConsumed >= meta.compressedSize {
                inflater.endInput()
                continue
            }
            let readLen = Int(min(meta.compressedSize - compressedConsumed, UInt64(chunkSize)))
            inflater.feed(try readCompressedSlice(payloadStartOffset + compressedConsumed, readLen))
            compressedConsumed += UInt64(readLen)
        }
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
                    throw .damaged("Truncated DEFLATE stream for entry '\(meta.path)'")
                }
                continue
            }
            throw .damaged("Corrupted DEFLATE stream for entry '\(meta.path)' (status \(status))")
        }

        outScratch.count = outCount
        try recordProducedChunk(outScratch)
        if uncompressedProduced == meta.uncompressedSize {
            try drainZlibEndOfStream()
        }
        return outScratch
    }

    private func drainZlibEndOfStream() throws(OfficeError) {
        var probe = Data(count: 1)
        while !isFinished {
            if inputCursor >= inputBuffer.count && compressedConsumed < meta.compressedSize {
                let rem = meta.compressedSize - compressedConsumed
                let readLen = Int(min(rem, UInt64(chunkSize)))
                inputBuffer = try readCompressedSlice(payloadStartOffset + compressedConsumed, readLen)
                compressedConsumed += UInt64(readLen)
                inputCursor = 0
            }
            let feedCount = inputBuffer.count - inputCursor
            let status: Int32 = inputBuffer.withTypedUnsafeBytes { (inRaw: UnsafeRawBufferPointer) -> Int32 in
                probe.withTypedUnsafeMutableBytes { (outRaw: UnsafeMutableRawBufferPointer) -> Int32 in
                    if feedCount > 0, let inBase = inRaw.baseAddress?.assumingMemoryBound(to: Bytef.self) {
                        zStream.next_in = UnsafeMutablePointer(mutating: inBase.advanced(by: inputCursor))
                    } else {
                        zStream.next_in = nil
                    }
                    zStream.avail_in = uInt(feedCount)
                    zStream.next_out = outRaw.baseAddress?.assumingMemoryBound(to: Bytef.self)
                    zStream.avail_out = 1
                    return inflate(&zStream, Z_NO_FLUSH)
                }
            }
            let consumedNow = feedCount - Int(zStream.avail_in)
            inputCursor += consumedNow
            let producedNow = 1 - Int(zStream.avail_out)
            if producedNow > 0 {
                throw .damaged(
                    "Entry '\(meta.path)' decompressed output exceeds declared size (\(meta.uncompressedSize))"
                )
            }
            if status == Z_STREAM_END {
                try verifyFinalIntegrity()
                isFinished = true
                return
            }
            if status == Z_OK || status == Z_BUF_ERROR {
                if consumedNow == 0 && compressedConsumed >= meta.compressedSize {
                    throw .damaged("Truncated DEFLATE stream for entry '\(meta.path)'")
                }
                continue
            }
            throw .damaged("Corrupted DEFLATE stream for entry '\(meta.path)' (status \(status))")
        }
    }
    #endif

    private func recordProducedChunk(_ chunk: Data) throws(OfficeError) {
        let (nextTotal, ov) = uncompressedProduced.addingReportingOverflow(UInt64(chunk.count))
        if ov || nextTotal > UInt64(max(0, limits.maxEntryUncompressedSize)) {
            throw .limitExceeded(
                "Entry '\(meta.path)' decompressed output exceeds limit (\(limits.maxEntryUncompressedSize) bytes)"
            )
        }
        if nextTotal > meta.uncompressedSize {
            let msg = "Entry '\(meta.path)' decompressed output (\(nextTotal)) exceeds declared size (\(meta.uncompressedSize))"
            throw .damaged(msg)
        }
        if limits.maxCompressionRatio > 0 && nextTotal > 65_536 {
            // Declared compressed size, as in `ZIPArchive`: the verdict must not depend on chunk boundaries.
            let denom = max(1, meta.compressedSize)
            let (prod, rOv) = denom.multipliedReportingOverflow(by: UInt64(limits.maxCompressionRatio))
            if !rOv && nextTotal > prod {
                throw .limitExceeded(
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
            throw .damaged(
                "Entry '\(meta.path)' size mismatch: expected \(meta.uncompressedSize), got \(uncompressedProduced)"
            )
        }
        if let pureInflater {
            if compressedConsumed != meta.compressedSize || pureInflater.unconsumedByteCount > 0 {
                throw .damaged("Entry '\(meta.path)' contains unconsumed trailing compressed bytes")
            }
        }
        #if canImport(Darwin) || canImport(CZLib)
        if zInitialized {
            if compressedConsumed != meta.compressedSize || inputCursor != inputBuffer.count {
                throw .damaged("Entry '\(meta.path)' contains unconsumed trailing compressed bytes")
            }
        }
        #endif
        if runningCRC32 != meta.crc32 {
            let expHex = String(format: "0x%08X", meta.crc32)
            let actHex = String(format: "0x%08X", runningCRC32)
            throw .damaged("Entry '\(meta.path)' CRC-32 mismatch: expected \(expHex), got \(actHex)")
        }
    }
}
