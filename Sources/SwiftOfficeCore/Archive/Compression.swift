import Foundation
#if canImport(Darwin)
import zlib
#else
import CZLib
#endif

@inline(__always)
private func c_crc32(_ crc: uLong, _ buf: UnsafePointer<Bytef>?, _ len: uInt) -> uLong {
    crc32(crc, buf, len)
}

@inline(__always)
private func c_deflate(_ stream: z_streamp, _ flush: Int32) -> Int32 {
    deflate(stream, flush)
}

@inline(__always)
private func c_inflate(_ stream: z_streamp, _ flush: Int32) -> Int32 {
    inflate(stream, flush)
}

enum CRC32 {
    static func checksum(_ data: Data) -> UInt32 {
        if data.isEmpty {
            return 0
        }
        return data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.bindMemory(to: Bytef.self).baseAddress else {
                return 0
            }
            var crc = c_crc32(0, nil, 0)
            var offset = 0
            let total = rawBuffer.count
            let maxChunk = Int(min(UInt64(uInt.max), UInt64(Int.max)))
            while offset < total {
                let step = min(total - offset, maxChunk)
                crc = c_crc32(crc, base.advanced(by: offset), uInt(step))
                offset += step
            }
            return UInt32(crc & 0xFFFF_FFFF)
        }
    }
}

enum Compression {
    private static let chunkSize = 64 * 1024

    static func deflate(_ data: Data, level: Int32 = Z_DEFAULT_COMPRESSION) throws(OfficeError) -> Data {
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            level,
            Z_DEFLATED,
            -MAX_WBITS,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw .invalidArchive("Failed to initialize DEFLATE compressor (status \(initStatus))")
        }
        defer {
            deflateEnd(&stream)
        }

        var output = Data()
        output.reserveCapacity(max(64, min(data.count, chunkSize)))
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var emptyByte: Bytef = 0

        try data.withTypedUnsafeBytes { (rawBuffer: UnsafeRawBufferPointer) throws(OfficeError) in
            let inputBase: UnsafeMutablePointer<Bytef>
            if let ptr = rawBuffer.bindMemory(to: Bytef.self).baseAddress {
                inputBase = UnsafeMutablePointer(mutating: ptr)
            } else {
                inputBase = withUnsafeMutablePointer(to: &emptyByte) { $0 }
            }

            var inputOffset = 0
            let inputTotal = rawBuffer.count
            let maxAvail = Int(min(UInt64(uInt.max), UInt64(Int.max)))

            while true {
                if stream.avail_in == 0 && inputOffset < inputTotal {
                    let feed = min(inputTotal - inputOffset, maxAvail)
                    stream.next_in = inputBase.advanced(by: inputOffset)
                    stream.avail_in = uInt(feed)
                    inputOffset += feed
                }

                let flush: Int32 = (inputOffset >= inputTotal) ? Z_FINISH : Z_NO_FLUSH
                let status: Int32 = buffer.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return c_deflate(&stream, flush)
                }

                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    buffer.withUnsafeBufferPointer { outBuf in
                        if let base = outBuf.baseAddress {
                            output.append(base, count: produced)
                        }
                    }
                }

                if status == Z_STREAM_END {
                    break
                }
                if status != Z_OK && status != Z_BUF_ERROR {
                    throw .invalidArchive("DEFLATE compression failed (status \(status))")
                }
                if flush == Z_FINISH && produced == 0 && status == Z_BUF_ERROR {
                    throw .invalidArchive("DEFLATE stream terminated unexpectedly")
                }
            }
        }

        return output
    }

    static func inflate(
        _ data: Data,
        maxUncompressedSize: Int = SecurityLimits.standard.maxEntryUncompressedSize,
        maxCompressionRatio: Int = SecurityLimits.standard.maxCompressionRatio
    ) throws(OfficeError) -> Data {
        if data.isEmpty {
            return Data()
        }
        if maxUncompressedSize < 0 {
            throw .securityLimitExceeded("Maximum uncompressed size limit (\(maxUncompressedSize)) exceeded")
        }

        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            -MAX_WBITS,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw .invalidArchive("Failed to initialize DEFLATE decompressor (status \(initStatus))")
        }
        defer {
            inflateEnd(&stream)
        }

        let compressedSize = max(data.count, 1)
        let ratioGraceBytes = maxCompressionRatio >= 200 ? 1_048_576 : 65_536
        let ratioLimit: Int? = {
            guard maxCompressionRatio > 0 else { return nil }
            let (product, overflow) = compressedSize.multipliedReportingOverflow(by: maxCompressionRatio)
            return overflow ? nil : product
        }()

        var output = Data()
        var totalOut = 0
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        try data.withTypedUnsafeBytes { (rawBuffer: UnsafeRawBufferPointer) throws(OfficeError) in
            guard let ptr = rawBuffer.bindMemory(to: Bytef.self).baseAddress else {
                return
            }
            let inputBase = UnsafeMutablePointer(mutating: ptr)
            var inputOffset = 0
            let inputTotal = rawBuffer.count

            while true {
                if stream.avail_in == 0 && inputOffset < inputTotal {
                    let feed = min(inputTotal - inputOffset, chunkSize)
                    stream.next_in = inputBase.advanced(by: inputOffset)
                    stream.avail_in = uInt(feed)
                    inputOffset += feed
                }

                let status: Int32 = buffer.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return c_inflate(&stream, Z_NO_FLUSH)
                }

                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    let (newTotal, overflow) = totalOut.addingReportingOverflow(produced)
                    if overflow || newTotal > maxUncompressedSize {
                        throw .securityLimitExceeded(
                            "Decompressed data exceeds maximum entry size of \(maxUncompressedSize) bytes"
                        )
                    }
                    if let ratioLimit, newTotal > ratioGraceBytes, newTotal > ratioLimit {
                        throw .securityLimitExceeded(
                            "Compression ratio exceeds maximum allowed ratio of \(maxCompressionRatio):1"
                        )
                    }
                    totalOut = newTotal
                    buffer.withUnsafeBufferPointer { outBuf in
                        if let base = outBuf.baseAddress {
                            output.append(base, count: produced)
                        }
                    }
                }

                if status == Z_STREAM_END {
                    break
                }
                if status == Z_OK {
                    if stream.avail_in == 0 && inputOffset >= inputTotal && produced == 0 {
                        throw .invalidArchive("Truncated DEFLATE stream")
                    }
                    continue
                }
                if status == Z_BUF_ERROR {
                    if stream.avail_in == 0 && inputOffset >= inputTotal && produced == 0 {
                        throw .invalidArchive("Truncated DEFLATE stream")
                    }
                    continue
                }
                throw .invalidArchive("Corrupted DEFLATE stream (status \(status))")
            }
        }

        return output
    }
}
