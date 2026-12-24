import Foundation
#if canImport(Darwin)
import zlib
#elseif canImport(CZLib)
import CZLib
#endif

#if canImport(Darwin) || canImport(CZLib)
@inline(__always)
private func c_deflate(_ stream: z_streamp, _ flush: Int32) -> Int32 {
    deflate(stream, flush)
}

@inline(__always)
private func c_inflate(_ stream: z_streamp, _ flush: Int32) -> Int32 {
    inflate(stream, flush)
}

package enum CRC32 {
    package static func checksum(_ data: Data) -> UInt32 {
        data.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            checksum(raw)
        }
    }

    package static func checksum(_ rawBuffer: UnsafeRawBufferPointer, initial: UInt32 = 0) -> UInt32 {
        guard !rawBuffer.isEmpty,
              let base = rawBuffer.baseAddress?.assumingMemoryBound(to: Bytef.self) else {
            return initial
        }
        var crc: uLong = initial == 0 ? crc32(0, nil, 0) : uLong(initial)
        var offset = 0
        let total = rawBuffer.count
        let maxChunk = Int(min(UInt64(uInt.max), UInt64(Int.max)))
        while offset < total {
            let step = min(total - offset, maxChunk)
            crc = crc32(crc, base.advanced(by: offset), uInt(step))
            offset += step
        }
        return UInt32(crc & 0xFFFF_FFFF)
    }
}

package enum Compression {
    private static let chunkSize = 64 * 1024
    private static let ratioGraceBytes = 65_536

    package static func deflate(
        _ data: Data,
        level: Int32 = Z_DEFAULT_COMPRESSION
    ) throws(OfficeError) -> Data {
        try compress(data, level: level, windowBits: -MAX_WBITS)
    }

    /// RFC 1950 zlib-wrapped compression (`+MAX_WBITS`), suitable for PDF `/FlateDecode` and PNG `IDAT`.
    package static func zlibCompress(
        _ data: Data,
        level: Int32 = 6
    ) throws(OfficeError) -> Data {
        try compress(data, level: level, windowBits: MAX_WBITS)
    }

    package static func inflate(
        _ data: Data,
        maxUncompressedSize: Int = SecurityLimits.standard.maxEntryUncompressedSize,
        maxCompressionRatio: Int = SecurityLimits.standard.maxCompressionRatio
    ) throws(OfficeError) -> Data {
        if data.isEmpty {
            throw .damaged("Empty DEFLATE stream")
        }
        return try data.withTypedUnsafeBytes { (rawBuffer: UnsafeRawBufferPointer) throws(OfficeError) in
            try decompress(
                rawBuffer,
                windowBits: -MAX_WBITS,
                expectedSize: nil,
                expectedCRC32: nil,
                maxUncompressedSize: maxUncompressedSize,
                maxCompressionRatio: maxCompressionRatio
            )
        }
    }

    package static func inflate(
        _ rawBuffer: UnsafeRawBufferPointer,
        expectedSize: Int? = nil,
        expectedCRC32: UInt32? = nil,
        maxUncompressedSize: Int = SecurityLimits.standard.maxEntryUncompressedSize,
        maxCompressionRatio: Int = SecurityLimits.standard.maxCompressionRatio
    ) throws(OfficeError) -> Data {
        if rawBuffer.isEmpty && expectedSize == 0 && (expectedCRC32 ?? 0) == 0 {
            return Data()
        }
        if rawBuffer.isEmpty {
            throw .damaged("Empty DEFLATE stream")
        }
        return try decompress(
            rawBuffer,
            windowBits: -MAX_WBITS,
            expectedSize: expectedSize,
            expectedCRC32: expectedCRC32,
            maxUncompressedSize: maxUncompressedSize,
            maxCompressionRatio: maxCompressionRatio
        )
    }

    /// RFC 1950 zlib-wrapped decompression (`+MAX_WBITS`), suitable for PDF `/FlateDecode` and PNG `IDAT`.
    package static func zlibDecompress(
        _ data: Data,
        maxUncompressedSize: Int = SecurityLimits.standard.maxEntryUncompressedSize,
        maxCompressionRatio: Int = SecurityLimits.standard.maxCompressionRatio
    ) throws(OfficeError) -> Data {
        if data.isEmpty {
            throw .damaged("Truncated zlib stream")
        }
        return try data.withTypedUnsafeBytes { (rawBuffer: UnsafeRawBufferPointer) throws(OfficeError) in
            try decompress(
                rawBuffer,
                windowBits: MAX_WBITS,
                expectedSize: nil,
                expectedCRC32: nil,
                maxUncompressedSize: maxUncompressedSize,
                maxCompressionRatio: maxCompressionRatio
            )
        }
    }
}

extension Compression {
    private static func compress(
        _ data: Data,
        level: Int32,
        windowBits: Int32
    ) throws(OfficeError) -> Data {
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            level,
            Z_DEFLATED,
            windowBits,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw .damaged("Failed to initialize compressor (status \(initStatus))")
        }
        defer {
            deflateEnd(&stream)
        }

        if let singleShot = trySingleShotCompress(data, stream: &stream) {
            return singleShot
        }

        var output = Data()
        output.reserveCapacity(max(64, data.count / 2))
        var scratch = [UInt8](repeating: 0, count: chunkSize)

        try data.withTypedUnsafeBytes { (rawBuffer: UnsafeRawBufferPointer) throws(OfficeError) in
            let inputBase = rawBuffer.baseAddress?.assumingMemoryBound(to: Bytef.self)
            var inputOffset = 0
            let inputTotal = rawBuffer.count
            let maxAvail = Int(min(UInt64(uInt.max), UInt64(Int.max)))

            while true {
                if stream.avail_in == 0 && inputOffset < inputTotal, let inputBase {
                    let feed = min(inputTotal - inputOffset, maxAvail)
                    stream.next_in = UnsafeMutablePointer(mutating: inputBase.advanced(by: inputOffset))
                    stream.avail_in = uInt(feed)
                    inputOffset += feed
                }

                let flush: Int32 = inputOffset >= inputTotal ? Z_FINISH : Z_NO_FLUSH
                let status: Int32 = scratch.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return c_deflate(&stream, flush)
                }

                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    scratch.withUnsafeBufferPointer { outBuf in
                        if let base = outBuf.baseAddress {
                            output.append(base, count: produced)
                        }
                    }
                }

                if status == Z_STREAM_END {
                    break
                }
                if status != Z_OK && status != Z_BUF_ERROR {
                    throw .damaged("Compression failed (status \(status))")
                }
                if flush == Z_FINISH && produced == 0 && status == Z_BUF_ERROR {
                    throw .damaged("Compressed stream terminated unexpectedly")
                }
            }
        }

        return output
    }

    private static func trySingleShotCompress(_ data: Data, stream: inout z_stream) -> Data? {
        let maxSingleShot = Int(min(UInt64(uInt.max) - 1024, UInt64(Int.max)))
        guard data.count <= maxSingleShot else { return nil }
        let bound = Int(deflateBound(&stream, uLong(data.count))) + 32
        guard bound <= maxSingleShot else { return nil }

        var singleOut = Data(count: bound)
        let singleResult: (status: Int32, produced: Int) = data.withTypedUnsafeBytes { (rawIn: UnsafeRawBufferPointer) in
            singleOut.withTypedUnsafeMutableBytes { (rawOut: UnsafeMutableRawBufferPointer) in
                if let inPtr = rawIn.baseAddress?.assumingMemoryBound(to: Bytef.self) {
                    stream.next_in = UnsafeMutablePointer(mutating: inPtr)
                } else {
                    stream.next_in = nil
                }
                stream.avail_in = uInt(rawIn.count)
                stream.next_out = rawOut.baseAddress?.assumingMemoryBound(to: Bytef.self)
                stream.avail_out = uInt(bound)
                let st = c_deflate(&stream, Z_FINISH)
                return (st, bound - Int(stream.avail_out))
            }
        }
        if singleResult.status == Z_STREAM_END {
            singleOut.count = singleResult.produced
            return singleOut
        }
        deflateReset(&stream)
        return nil
    }

    private static func decompress(
        _ rawBuffer: UnsafeRawBufferPointer,
        windowBits: Int32,
        expectedSize: Int?,
        expectedCRC32: UInt32?,
        maxUncompressedSize: Int,
        maxCompressionRatio: Int
    ) throws(OfficeError) -> Data {
        if maxUncompressedSize < 0 {
            throw .limitExceeded("Maximum uncompressed size limit (\(maxUncompressedSize)) exceeded")
        }
        guard !rawBuffer.isEmpty,
              let ptr = rawBuffer.baseAddress?.assumingMemoryBound(to: Bytef.self) else {
            throw .damaged("Truncated compressed stream")
        }

        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            windowBits,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw .damaged("Failed to initialize decompressor (status \(initStatus))")
        }
        defer {
            inflateEnd(&stream)
        }

        let compressedSize = max(rawBuffer.count, 1)
        let ratioLimit = computeRatioLimit(
            compressedSize: compressedSize,
            maxCompressionRatio: maxCompressionRatio
        )
        let safeCap = computeSafeInitialCapacity(
            compressedSize: compressedSize,
            expectedSize: expectedSize,
            maxUncompressedSize: maxUncompressedSize
        )

        let (output, runningCRC) = try runInflateLoop(
            stream: &stream,
            rawBuffer: rawBuffer,
            ptr: ptr,
            initialCapacity: max(64, safeCap),
            expectedSize: expectedSize,
            expectedCRC32: expectedCRC32,
            maxUncompressedSize: maxUncompressedSize,
            maxCompressionRatio: maxCompressionRatio,
            ratioLimit: ratioLimit
        )

        try verifyDecompressedIntegrity(
            outputCount: output.count,
            runningCRC: runningCRC,
            expectedSize: expectedSize,
            expectedCRC32: expectedCRC32
        )
        return output
    }

    private static func computeRatioLimit(compressedSize: Int, maxCompressionRatio: Int) -> Int? {
        guard maxCompressionRatio > 0 else { return nil }
        let (product, overflow) = compressedSize.multipliedReportingOverflow(by: maxCompressionRatio)
        return overflow ? nil : product
    }

    private static func computeSafeInitialCapacity(
        compressedSize: Int,
        expectedSize: Int?,
        maxUncompressedSize: Int
    ) -> Int {
        // Cap initial allocation so an untrusted header claiming 256 MB on a tiny payload cannot pre-allocate 256 MB.
        let hardMax = min(maxUncompressedSize, 4 * 1024 * 1024)
        let scaledComp = min(hardMax, max(chunkSize, compressedSize.saturatingMultiply(16)))
        if let expectedSize, expectedSize >= 0 {
            return min(expectedSize, scaledComp)
        }
        return min(hardMax, chunkSize)
    }

    private static func runInflateLoop(
        stream: inout z_stream,
        rawBuffer: UnsafeRawBufferPointer,
        ptr: UnsafePointer<Bytef>,
        initialCapacity: Int,
        expectedSize: Int?,
        expectedCRC32: UInt32?,
        maxUncompressedSize: Int,
        maxCompressionRatio: Int,
        ratioLimit: Int?
    ) throws(OfficeError) -> (Data, uLong) {
        var capacity = initialCapacity
        var output = Data(count: capacity)
        var totalOut = 0
        var runningCRC: uLong = expectedCRC32 != nil ? crc32(0, nil, 0) : 0

        let inputBase = UnsafeMutablePointer(mutating: ptr)
        var inputOffset = 0
        let inputTotal = rawBuffer.count
        let maxFeed = Int(min(UInt64(uInt.max), UInt64(Int.max)))

        while true {
            if stream.avail_in == 0 && inputOffset < inputTotal {
                let feed = min(inputTotal - inputOffset, maxFeed)
                stream.next_in = inputBase.advanced(by: inputOffset)
                stream.avail_in = uInt(feed)
                inputOffset += feed
            }

            if totalOut == capacity {
                capacity = grownCapacity(current: capacity, totalOut: totalOut, maxUncompressedSize: maxUncompressedSize)
                output.count = capacity
            }

            let availSpace = min(capacity - totalOut, maxFeed)
            let status: Int32 = output.withTypedUnsafeMutableBytes { (rawOut: UnsafeMutableRawBufferPointer) -> Int32 in
                let outPtr = rawOut.baseAddress?.assumingMemoryBound(to: Bytef.self).advanced(by: totalOut)
                stream.next_out = outPtr
                stream.avail_out = uInt(availSpace)
                let st = c_inflate(&stream, Z_NO_FLUSH)
                let produced = availSpace - Int(stream.avail_out)
                if produced > 0, expectedCRC32 != nil, let outPtr {
                    runningCRC = crc32(runningCRC, outPtr, uInt(produced))
                }
                return st
            }

            let produced = availSpace - Int(stream.avail_out)
            if produced > 0 {
                totalOut = try validatedNewTotal(
                    currentTotal: totalOut,
                    produced: produced,
                    expectedSize: expectedSize,
                    maxUncompressedSize: maxUncompressedSize,
                    maxCompressionRatio: maxCompressionRatio,
                    ratioLimit: ratioLimit
                )
            }

            if status == Z_STREAM_END {
                let unconsumed = Int(stream.avail_in) + (inputTotal - inputOffset)
                if unconsumed > 0 {
                    throw .damaged("Trailing data (\(unconsumed) bytes) after compressed stream end")
                }
                break
            }
            if status == Z_OK || status == Z_BUF_ERROR {
                if stream.avail_in == 0 && inputOffset >= inputTotal && produced == 0 {
                    throw .damaged("Truncated compressed stream")
                }
                continue
            }
            throw .damaged("Corrupted compressed stream (status \(status))")
        }

        output.count = totalOut
        return (output, runningCRC)
    }

    private static func grownCapacity(current: Int, totalOut: Int, maxUncompressedSize: Int) -> Int {
        // Allow at least 1 extra byte beyond maxUncompressedSize so inflate can detect overflow vs Z_STREAM_END.
        let maxGrow = min(maxUncompressedSize.saturatingAdd(1), current.saturatingMultiply(2))
        let nextCap = max(totalOut + min(chunkSize, 4096), maxGrow)
        return nextCap <= current ? current.saturatingAdd(4096) : nextCap
    }

    private static func validatedNewTotal(
        currentTotal: Int,
        produced: Int,
        expectedSize: Int?,
        maxUncompressedSize: Int,
        maxCompressionRatio: Int,
        ratioLimit: Int?
    ) throws(OfficeError) -> Int {
        let (newTotal, overflow) = currentTotal.addingReportingOverflow(produced)
        if overflow || newTotal > maxUncompressedSize {
            throw .limitExceeded(
                "Decompressed data exceeds maximum entry size of \(maxUncompressedSize) bytes"
            )
        }
        if let expectedSize, newTotal > expectedSize {
            throw .damaged(
                "Decompressed size mismatch: expected \(expectedSize), got \(newTotal)"
            )
        }
        if let ratioLimit, newTotal > ratioGraceBytes, newTotal > ratioLimit {
            throw .limitExceeded(
                "Compression ratio exceeds maximum allowed ratio of \(maxCompressionRatio):1"
            )
        }
        return newTotal
    }

    private static func verifyDecompressedIntegrity(
        outputCount: Int,
        runningCRC: uLong,
        expectedSize: Int?,
        expectedCRC32: UInt32?
    ) throws(OfficeError) {
        if let expectedSize, outputCount != expectedSize {
            throw .damaged(
                "Decompressed size mismatch: expected \(expectedSize), got \(outputCount)"
            )
        }
        if let expectedCRC32 {
            let actualCRC = UInt32(runningCRC & 0xFFFF_FFFF)
            if actualCRC != expectedCRC32 {
                let expHex = String(format: "0x%08X", expectedCRC32)
                let actHex = String(format: "0x%08X", actualCRC)
                throw .damaged("CRC-32 mismatch: expected \(expHex), got \(actHex)")
            }
        }
    }
}

/// Incremental raw-DEFLATE (RFC 1951) compressor that computes CRC-32 and uncompressed byte count on the fly.
package final class StreamingDeflater {
    private static let chunkSize = 64 * 1024
    private var stream = z_stream()
    private var crc: uLong = crc32(0, nil, 0)
    private var uncompressedSize = 0
    private var output = Data()
    private var scratch = [UInt8](repeating: 0, count: StreamingDeflater.chunkSize)
    private var finished = false

    package init(level: Int32 = Z_DEFAULT_COMPRESSION) throws(OfficeError) {
        let status = deflateInit2_(
            &stream, level, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)
        )
        guard status == Z_OK else {
            finished = true
            throw .damaged("Failed to initialize streaming compressor (status \(status))")
        }
    }

    deinit {
        if !finished {
            deflateEnd(&stream)
        }
    }

    package func write(_ bytes: [UInt8]) throws(OfficeError) {
        guard !bytes.isEmpty else { return }
        try bytes.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(OfficeError) in
            try write(raw)
        }
    }

    package func write(_ data: Data) throws(OfficeError) {
        guard !data.isEmpty else { return }
        try data.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(OfficeError) in
            try write(raw)
        }
    }

    package func write(_ raw: UnsafeRawBufferPointer) throws(OfficeError) {
        guard !finished else { throw .damaged("StreamingDeflater already finished") }
        // Bytef is UInt8 (size 1, alignment 1), so binding any non-empty raw buffer is valid.
        guard !raw.isEmpty, let base = raw.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return }
        let total = raw.count
        let (nextSize, overflow) = uncompressedSize.addingReportingOverflow(total)
        guard !overflow else { throw .damaged("Uncompressed stream size overflow") }
        uncompressedSize = nextSize
        var offset = 0
        let maxFeed = Int(min(UInt64(uInt.max), UInt64(Int.max)))
        while offset < total {
            let step = min(total - offset, maxFeed)
            // 0 <= offset < total and offset + step <= total == raw.count, so [ptr, ptr + step) is in bounds.
            let ptr = UnsafeMutablePointer(mutating: base.advanced(by: offset))
            crc = crc32(crc, ptr, uInt(step))
            stream.next_in = ptr
            stream.avail_in = uInt(step)
            offset += step
            while stream.avail_in > 0 {
                try pump(flush: Z_NO_FLUSH)
            }
        }
    }

    package func finish(
        maxCompressionRatio: Int = SecurityLimits.standard.maxCompressionRatio
    ) throws(OfficeError) -> CompressedEntrySlice {
        guard !finished else { throw .damaged("StreamingDeflater already finished") }
        defer {
            deflateEnd(&stream)
            finished = true
        }
        if uncompressedSize == 0 {
            return CompressedEntrySlice(
                rawCompressed: Data(),
                method: ZIPArchive.methodStored,
                crc32: 0,
                uncompressedSize: 0,
                maxCompressionRatio: maxCompressionRatio
            )
        }
        stream.next_in = nil
        stream.avail_in = 0
        while true {
            let status = try pump(flush: Z_FINISH)
            if status == Z_STREAM_END { break }
        }
        return CompressedEntrySlice(
            rawCompressed: output,
            method: ZIPArchive.methodDeflate,
            crc32: UInt32(crc & 0xFFFF_FFFF),
            uncompressedSize: uncompressedSize,
            maxCompressionRatio: maxCompressionRatio
        )
    }

    @discardableResult
    private func pump(flush: Int32) throws(OfficeError) -> Int32 {
        // scratch is allocated with Self.chunkSize bytes and never resized, so avail_out == outBuf.count.
        let status: Int32 = scratch.withUnsafeMutableBufferPointer { outBuf in
            stream.next_out = outBuf.baseAddress
            stream.avail_out = uInt(Self.chunkSize)
            return c_deflate(&stream, flush)
        }
        let produced = Self.chunkSize - Int(stream.avail_out)
        if produced > 0 && produced <= Self.chunkSize {
            // 0 < produced <= Self.chunkSize == outBuf.count, so [base, base + produced) is in bounds.
            scratch.withUnsafeBufferPointer { outBuf in
                if let base = outBuf.baseAddress {
                    output.append(base, count: produced)
                }
            }
        }
        if status != Z_OK && status != Z_STREAM_END && status != Z_BUF_ERROR {
            throw .damaged("Streaming compression failed (status \(status))")
        }
        if flush == Z_FINISH && produced == 0 && status == Z_BUF_ERROR {
            throw .damaged("Streaming compression terminated unexpectedly")
        }
        return status
    }
}

private extension Int {
    @inline(__always)
    func saturatingMultiply(_ factor: Int) -> Int {
        let (product, overflow) = multipliedReportingOverflow(by: factor)
        return overflow ? Int.max : product
    }

    @inline(__always)
    func saturatingAdd(_ delta: Int) -> Int {
        let (sum, overflow) = addingReportingOverflow(delta)
        return overflow ? Int.max : sum
    }
}
#else
package enum CRC32 {
    package static func checksum(_ data: Data) -> UInt32 {
        PureCRC32.checksum(data)
    }

    package static func checksum(_ rawBuffer: UnsafeRawBufferPointer, initial: UInt32 = 0) -> UInt32 {
        PureCRC32.checksum(rawBuffer, initial: initial)
    }
}

package enum Compression {
    package static func deflate(_ data: Data, level: Int32 = -1) throws(OfficeError) -> Data {
        _ = level
        return PureDeflateCodec.deflate(data)
    }

    package static func zlibCompress(_ data: Data, level: Int32 = 6) throws(OfficeError) -> Data {
        _ = level
        return PureDeflateCodec.zlibCompress(data)
    }

    package static func inflate(
        _ data: Data,
        maxUncompressedSize: Int = SecurityLimits.standard.maxEntryUncompressedSize,
        maxCompressionRatio: Int = SecurityLimits.standard.maxCompressionRatio
    ) throws(OfficeError) -> Data {
        try PureDeflateCodec.inflate(
            data,
            maxUncompressedSize: maxUncompressedSize,
            maxCompressionRatio: maxCompressionRatio
        )
    }

    package static func inflate(
        _ rawBuffer: UnsafeRawBufferPointer,
        expectedSize: Int? = nil,
        expectedCRC32: UInt32? = nil,
        maxUncompressedSize: Int = SecurityLimits.standard.maxEntryUncompressedSize,
        maxCompressionRatio: Int = SecurityLimits.standard.maxCompressionRatio
    ) throws(OfficeError) -> Data {
        if rawBuffer.isEmpty && expectedSize == 0 && (expectedCRC32 ?? 0) == 0 {
            return Data()
        }
        let output = try PureDeflateCodec.inflate(
            rawBuffer,
            expectedSize: expectedSize,
            maxUncompressedSize: maxUncompressedSize,
            maxCompressionRatio: maxCompressionRatio
        )
        if let expectedSize, output.count != expectedSize {
            throw .damaged("Decompressed size mismatch: expected \(expectedSize), got \(output.count)")
        }
        if let expectedCRC32 {
            let actualCRC = PureCRC32.checksum(output)
            if actualCRC != expectedCRC32 {
                let expHex = String(format: "0x%08X", expectedCRC32)
                let actHex = String(format: "0x%08X", actualCRC)
                throw .damaged("CRC-32 mismatch: expected \(expHex), got \(actHex)")
            }
        }
        return output
    }

    package static func zlibDecompress(
        _ data: Data,
        maxUncompressedSize: Int = SecurityLimits.standard.maxEntryUncompressedSize,
        maxCompressionRatio: Int = SecurityLimits.standard.maxCompressionRatio
    ) throws(OfficeError) -> Data {
        try PureDeflateCodec.zlibDecompress(
            data,
            maxUncompressedSize: maxUncompressedSize,
            maxCompressionRatio: maxCompressionRatio
        )
    }
}

package final class StreamingDeflater {
    private var buffer = Data()
    private var finished = false

    package init(level: Int32 = -1) throws(OfficeError) {
        _ = level
    }

    package func write(_ bytes: [UInt8]) throws(OfficeError) {
        guard !finished else { throw .damaged("StreamingDeflater already finished") }
        if !bytes.isEmpty { buffer.append(contentsOf: bytes) }
    }

    package func write(_ data: Data) throws(OfficeError) {
        guard !finished else { throw .damaged("StreamingDeflater already finished") }
        if !data.isEmpty { buffer.append(data) }
    }

    package func write(_ raw: UnsafeRawBufferPointer) throws(OfficeError) {
        guard !finished else { throw .damaged("StreamingDeflater already finished") }
        // UInt8 has size 1 and alignment 1, so binding raw.count bytes from raw.baseAddress is in bounds.
        if !raw.isEmpty, let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
            buffer.append(base, count: raw.count)
        }
    }

    package func finish(
        maxCompressionRatio: Int = SecurityLimits.standard.maxCompressionRatio
    ) throws(OfficeError) -> CompressedEntrySlice {
        guard !finished else { throw .damaged("StreamingDeflater already finished") }
        finished = true
        let crc = PureCRC32.checksum(buffer)
        let compressed = buffer.isEmpty ? Data() : PureDeflateCodec.deflate(buffer)
        let method = buffer.isEmpty ? ZIPArchive.methodStored : ZIPArchive.methodDeflate
        return CompressedEntrySlice(
            rawCompressed: compressed,
            method: method,
            crc32: crc,
            uncompressedSize: buffer.count,
            maxCompressionRatio: maxCompressionRatio
        )
    }
}
#endif
