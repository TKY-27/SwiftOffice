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
        data.withUnsafeBytes { checksum($0) }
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
            return Data()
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
        if rawBuffer.isEmpty && (expectedSize ?? 0) == 0 && (expectedCRC32 ?? 0) == 0 {
            return Data()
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
            throw .invalidArchive("Truncated zlib stream")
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
            throw .invalidArchive("Failed to initialize compressor (status \(initStatus))")
        }
        defer {
            deflateEnd(&stream)
        }

        let maxSingleShot = Int(min(UInt64(uInt.max) - 1024, UInt64(Int.max)))
        if data.count <= maxSingleShot {
            let bound = Int(deflateBound(&stream, uLong(data.count))) + 32
            if bound <= maxSingleShot {
                var singleOut = Data(count: bound)
                let singleResult: (status: Int32, produced: Int) = data.withUnsafeBytes { rawIn in
                    singleOut.withUnsafeMutableBytes { rawOut in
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
            }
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
                    throw .invalidArchive("Compression failed (status \(status))")
                }
                if flush == Z_FINISH && produced == 0 && status == Z_BUF_ERROR {
                    throw .invalidArchive("Compressed stream terminated unexpectedly")
                }
            }
        }

        return output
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
            throw .securityLimitExceeded("Maximum uncompressed size limit (\(maxUncompressedSize)) exceeded")
        }
        guard !rawBuffer.isEmpty,
              let ptr = rawBuffer.baseAddress?.assumingMemoryBound(to: Bytef.self) else {
            throw .invalidArchive("Truncated compressed stream")
        }

        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            windowBits,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw .invalidArchive("Failed to initialize decompressor (status \(initStatus))")
        }
        defer {
            inflateEnd(&stream)
        }

        let compressedSize = max(rawBuffer.count, 1)
        let ratioLimit: Int? = {
            guard maxCompressionRatio > 0 else { return nil }
            let (product, overflow) = compressedSize.multipliedReportingOverflow(by: maxCompressionRatio)
            return overflow ? nil : product
        }()

        // Cap initial allocation so an untrusted header claiming 256 MB on a tiny payload cannot pre-allocate 256 MB.
        let safeCap: Int = {
            let hardMax = min(maxUncompressedSize, 4 * 1024 * 1024)
            let scaledComp = min(hardMax, max(chunkSize, compressedSize.saturatingMultiply(16)))
            if let expectedSize, expectedSize >= 0 {
                return min(expectedSize, scaledComp)
            }
            return min(hardMax, chunkSize)
        }()

        var capacity = max(64, safeCap)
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
                // Allow at least 1 extra byte beyond maxUncompressedSize so inflate can detect overflow vs Z_STREAM_END.
                let maxGrow = min(maxUncompressedSize.saturatingAdd(1), capacity.saturatingMultiply(2))
                let nextCap = max(totalOut + min(chunkSize, 4096), maxGrow)
                if nextCap <= capacity {
                    capacity = capacity.saturatingAdd(4096)
                } else {
                    capacity = nextCap
                }
                output.count = capacity
            }

            let availSpace = min(capacity - totalOut, maxFeed)
            let status: Int32 = output.withUnsafeMutableBytes { rawOut in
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
                let (newTotal, overflow) = totalOut.addingReportingOverflow(produced)
                if overflow || newTotal > maxUncompressedSize {
                    throw .securityLimitExceeded(
                        "Decompressed data exceeds maximum entry size of \(maxUncompressedSize) bytes"
                    )
                }
                if let expectedSize, newTotal > expectedSize {
                    throw .invalidArchive(
                        "Decompressed size mismatch: expected \(expectedSize), got \(newTotal)"
                    )
                }
                if let ratioLimit, newTotal > ratioGraceBytes, newTotal > ratioLimit {
                    throw .securityLimitExceeded(
                        "Compression ratio exceeds maximum allowed ratio of \(maxCompressionRatio):1"
                    )
                }
                totalOut = newTotal
            }

            if status == Z_STREAM_END {
                break
            }
            if status == Z_OK || status == Z_BUF_ERROR {
                if stream.avail_in == 0 && inputOffset >= inputTotal && produced == 0 {
                    throw .invalidArchive("Truncated compressed stream")
                }
                continue
            }
            throw .invalidArchive("Corrupted compressed stream (status \(status))")
        }

        output.count = totalOut

        if let expectedSize, totalOut != expectedSize {
            throw .invalidArchive(
                "Decompressed size mismatch: expected \(expectedSize), got \(totalOut)"
            )
        }
        if let expectedCRC32 {
            let actualCRC = UInt32(runningCRC & 0xFFFF_FFFF)
            if actualCRC != expectedCRC32 {
                throw .invalidArchive(
                    "CRC-32 mismatch: expected \(String(format: "0x%08X", expectedCRC32)), got \(String(format: "0x%08X", actualCRC))"
                )
            }
        }

        return output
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
        if data.isEmpty { return Data() }
        return try PureDeflateCodec.inflate(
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
        if rawBuffer.isEmpty && (expectedSize ?? 0) == 0 && (expectedCRC32 ?? 0) == 0 {
            return Data()
        }
        let output = try PureDeflateCodec.inflate(
            rawBuffer,
            maxUncompressedSize: maxUncompressedSize,
            maxCompressionRatio: maxCompressionRatio
        )
        if let expectedSize, output.count != expectedSize {
            throw .invalidArchive("Decompressed size mismatch: expected \(expectedSize), got \(output.count)")
        }
        if let expectedCRC32 {
            let actualCRC = PureCRC32.checksum(output)
            if actualCRC != expectedCRC32 {
                throw .invalidArchive(
                    "CRC-32 mismatch: expected \(String(format: "0x%08X", expectedCRC32)), got \(String(format: "0x%08X", actualCRC))"
                )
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
#endif
