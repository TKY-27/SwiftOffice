import Foundation
import SwiftOfficeCore

public enum JPEGCodec: Sendable {
    public struct DecodedRGBAImage: Sendable, Equatable {
        public let width: Int
        public let height: Int
        public let rgba: [UInt8]
        public let dpiX: Double
        public let dpiY: Double

        public init(width: Int, height: Int, rgba: [UInt8], dpiX: Double = 72, dpiY: Double = 72) {
            self.width = width
            self.height = height
            self.rgba = rgba
            self.dpiX = dpiX
            self.dpiY = dpiY
        }
    }

    fileprivate static let maxRasterAxis = 16_384
    fileprivate static let maxRasterPixels = 32_000_000

    static let zigzagOrder: [Int] = [
        0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5,
        12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
        35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51,
        58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63
    ]

    private static let baseLuminanceQuant: [Int] = [
        16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55,
        14, 13, 16, 24, 40, 57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62,
        18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92,
        49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99
    ]

    private static let baseChrominanceQuant: [Int] = [
        17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99,
        24, 26, 56, 99, 99, 99, 99, 99, 47, 66, 99, 99, 99, 99, 99, 99,
        99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
        99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99
    ]

    private static let dcLumBits: [UInt8] = [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0]
    private static let dcLumVals: [UInt8] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
    private static let dcChrBits: [UInt8] = [0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0]
    private static let dcChrVals: [UInt8] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]

    private static let acLumBits: [UInt8] = [0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125]
    private static let acLumVals: [UInt8] = decodeHex([
        "01020300041105122131410613516107227114328191A1082342B1C11552D1F02433627282090A161718191A25262728292A34353637",
        "38393A434445464748494A535455565758595A636465666768696A737475767778797A838485868788898A92939495969798999AA2A3",
        "A4A5A6A7A8A9AAB2B3B4B5B6B7B8B9BAC2C3C4C5C6C7C8C9CAD2D3D4D5D6D7D8D9DAE1E2E3E4E5E6E7E8E9EAF1F2F3F4F5F6F7F8F9FA"
    ])

    private static let acChrBits: [UInt8] = [0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119]
    private static let acChrVals: [UInt8] = decodeHex([
        "000102031104052131061241510761711322328108144291A1B1C109233352F0156272D10A162434E125F11718191A262728292A3536",
        "3738393A434445464748494A535455565758595A636465666768696A737475767778797A82838485868788898A92939495969798999A",
        "A2A3A4A5A6A7A8A9AAB2B3B4B5B6B7B8B9BAC2C3C4C5C6C7C8C9CAD2D3D4D5D6D7D8D9DAE2E3E4E5E6E7E8E9EAF2F3F4F5F6F7F8F9FA"
    ])

    private static let cos1 = 0.9807852804032304
    private static let cos2 = 0.9238795325112867
    private static let cos3 = 0.8314696123025452
    private static let cos4 = 0.7071067811865476
    private static let cos5 = 0.5555702330196023
    private static let cos6 = 0.3826834323650898
    private static let cos7 = 0.19509032201612825

    private static func decodeHex(_ rows: [String]) -> [UInt8] {
        var out = [UInt8]()
        for row in rows {
            let utf8 = Array(row.utf8)
            var idx = 0
            while idx + 1 < utf8.count {
                let hi = utf8[idx] >= 65 ? (utf8[idx] - 55) : (utf8[idx] - 48)
                let lo = utf8[idx + 1] >= 65 ? (utf8[idx + 1] - 55) : (utf8[idx + 1] - 48)
                out.append((hi << 4) | lo)
                idx += 2
            }
        }
        return out
    }

    public static func decodeToRGBA(_ data: Data, limits: SecurityLimits = .standard) throws(OfficeError) -> DecodedRGBAImage {
        if data.count > limits.maxEntryUncompressedSize {
            throw .securityLimitExceeded("Image byte size exceeds security limits")
        }
        guard data.count >= 4 else { throw .unsupportedMediaFormat("Image payload is too short") }
        let sIdx = data.startIndex
        let (b0, b1) = (data[sIdx], data[sIdx + 1])
        if data.count >= 8, b0 == 0x89, b1 == 0x50, data[sIdx + 2] == 0x4E, data[sIdx + 3] == 0x47,
           data[sIdx + 4] == 0x0D, data[sIdx + 5] == 0x0A, data[sIdx + 6] == 0x1A, data[sIdx + 7] == 0x0A {
            return try decodePNGToRGBA(data, limits: limits)
        }
        if b0 == 0xFF, b1 == 0xD8 { return try JPEGDecoderEngine.decode([UInt8](data), limits: limits) }
        if b0 == 0x42, b1 == 0x4D { return try BMPDecoderEngine.decode([UInt8](data), limits: limits) }
        throw .unsupportedMediaFormat("Unsupported raster image format")
    }

    public static func encodeRGBA(
        width: Int, height: Int, rgba: [UInt8], quality: Double = 0.9, dpiX: Int = 72, dpiY: Int = 72
    ) throws(OfficeError) -> Data {
        guard width >= 1, height >= 1 else { throw .unsupportedMediaFormat("JPEG dimensions must be positive") }
        guard width <= maxRasterAxis, height <= maxRasterAxis else {
            throw .securityLimitExceeded("JPEG dimensions exceed 16384 pixels")
        }
        let (pixelCount, pxOv) = width.multipliedReportingOverflow(by: height)
        guard !pxOv, pixelCount <= maxRasterPixels else {
            throw .securityLimitExceeded("JPEG pixel count exceeds 32,000,000 pixels")
        }
        let (expectedBytes, byteOv) = pixelCount.multipliedReportingOverflow(by: 4)
        guard !byteOv, rgba.count == expectedBytes else {
            throw .unsupportedMediaFormat("RGBA buffer length does not match width * height * 4")
        }

        let safeQ = quality.isFinite ? min(1.0, max(0.01, quality)) : 0.9
        let use444 = safeQ >= 0.85
        let lumQ = scaleQuantTable(baseLuminanceQuant, quality: safeQ)
        let chrQ = scaleQuantTable(baseChrominanceQuant, quality: safeQ)

        var out = [UInt8]()
        out.reserveCapacity(min(expectedBytes, max(1_024, pixelCount / 2)))
        appendJFIFHeaders(
            width: width, height: height,
            dpiX: UInt16(clamping: max(1, min(65_535, dpiX))),
            dpiY: UInt16(clamping: max(1, min(65_535, dpiY))),
            use444: use444, lumQuant: lumQ, chrQuant: chrQ, into: &out
        )
        let planes = convertRGBAToYCbCrOverWhite(rgba: rgba, pixelCount: pixelCount)
        encodeScanData(planes: planes, width: width, height: height, use444: use444, lumQ: lumQ, chrQ: chrQ, into: &out)
        out.append(contentsOf: [0xFF, 0xD9])
        return Data(out)
    }

    private static func appendJFIFHeaders(
        width: Int, height: Int, dpiX: UInt16, dpiY: UInt16,
        use444: Bool, lumQuant: [Int], chrQuant: [Int], into out: inout [UInt8]
    ) {
        out.append(contentsOf: [
            0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x01,
            UInt8(dpiX >> 8), UInt8(dpiX & 0xFF), UInt8(dpiY >> 8), UInt8(dpiY & 0xFF), 0x00, 0x00,
            0xFF, 0xDB, 0x00, 132, 0x00
        ])
        for zIdx in 0..<64 { out.append(UInt8(lumQuant[zigzagOrder[zIdx]])) }
        out.append(0x01)
        for zIdx in 0..<64 { out.append(UInt8(chrQuant[zigzagOrder[zIdx]])) }

        let (h16, w16) = (UInt16(height), UInt16(width))
        out.append(contentsOf: [
            0xFF, 0xC0, 0x00, 0x11, 0x08, UInt8(h16 >> 8), UInt8(h16 & 0xFF), UInt8(w16 >> 8), UInt8(w16 & 0xFF),
            0x03, 0x01, use444 ? 0x11 : 0x22, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01
        ])
        let tables: [(UInt8, [UInt8], [UInt8])] = [
            (0x00, dcLumBits, dcLumVals), (0x10, acLumBits, acLumVals),
            (0x01, dcChrBits, dcChrVals), (0x11, acChrBits, acChrVals)
        ]
        let dhtLen = UInt16(tables.reduce(2) { $0 + 1 + $1.1.count + $1.2.count })
        out.append(contentsOf: [0xFF, 0xC4, UInt8(dhtLen >> 8), UInt8(dhtLen & 0xFF)])
        for (hdr, bits, vals) in tables {
            out.append(hdr)
            out.append(contentsOf: bits)
            out.append(contentsOf: vals)
        }
        out.append(contentsOf: [0xFF, 0xDA, 0x00, 0x0C, 0x03, 0x01, 0x00, 0x02, 0x11, 0x03, 0x11, 0x00, 0x3F, 0x00])
    }

    private static func convertRGBAToYCbCrOverWhite(rgba: [UInt8], pixelCount: Int) -> (y: [Double], cb: [Double], cr: [Double]) {
        var yPlane = [Double](repeating: 0, count: pixelCount)
        var cbPlane = [Double](repeating: 0, count: pixelCount)
        var crPlane = [Double](repeating: 0, count: pixelCount)
        for idx in 0..<pixelCount {
            let base = idx * 4
            let (rawR, rawG, rawB, rawA) = (Int(rgba[base]), Int(rgba[base + 1]), Int(rgba[base + 2]), Int(rgba[base + 3]))
            let (rVal, gVal, bVal): (Double, Double, Double)
            if rawA == 255 {
                (rVal, gVal, bVal) = (Double(rawR), Double(rawG), Double(rawB))
            } else if rawA == 0 {
                (rVal, gVal, bVal) = (255.0, 255.0, 255.0)
            } else {
                let inv = 255 - rawA
                rVal = Double((rawR * rawA + 255 * inv + 127) / 255)
                gVal = Double((rawG * rawA + 255 * inv + 127) / 255)
                bVal = Double((rawB * rawA + 255 * inv + 127) / 255)
            }
            yPlane[idx] = 0.299 * rVal + 0.587 * gVal + 0.114 * bVal - 128.0
            cbPlane[idx] = -0.168736 * rVal - 0.331264 * gVal + 0.5 * bVal
            crPlane[idx] = 0.5 * rVal - 0.418688 * gVal - 0.081312 * bVal
        }
        return (yPlane, cbPlane, crPlane)
    }

    private static func encodeScanData(
        planes: (y: [Double], cb: [Double], cr: [Double]),
        width: Int, height: Int, use444: Bool, lumQ: [Int], chrQ: [Int], into out: inout [UInt8]
    ) {
        let dcLumEnc = HuffmanEncoderTable(bits: dcLumBits, values: dcLumVals)
        let dcChrEnc = HuffmanEncoderTable(bits: dcChrBits, values: dcChrVals)
        let acLumEnc = HuffmanEncoderTable(bits: acLumBits, values: acLumVals)
        let acChrEnc = HuffmanEncoderTable(bits: acChrBits, values: acChrVals)
        var writer = StuffedBitWriter()
        var (dcY, dcCb, dcCr) = (0, 0, 0)
        var block = [Double](repeating: 0, count: 64)
        var scratch = [Double](repeating: 0, count: 64)
        var zz = [Int](repeating: 0, count: 64)

        if use444 {
            for my in 0..<((height + 7) / 8) {
                for mx in 0..<((width + 7) / 8) {
                    extractBlock8x8(planes.y, width: width, height: height, ox: mx * 8, oy: my * 8, into: &block)
                    dcY = encodeBlock(&block, &scratch, &zz, lumQ, dcY, dcLumEnc, acLumEnc, &writer, &out)
                    extractBlock8x8(planes.cb, width: width, height: height, ox: mx * 8, oy: my * 8, into: &block)
                    dcCb = encodeBlock(&block, &scratch, &zz, chrQ, dcCb, dcChrEnc, acChrEnc, &writer, &out)
                    extractBlock8x8(planes.cr, width: width, height: height, ox: mx * 8, oy: my * 8, into: &block)
                    dcCr = encodeBlock(&block, &scratch, &zz, chrQ, dcCr, dcChrEnc, acChrEnc, &writer, &out)
                }
            }
        } else {
            for my in 0..<((height + 15) / 16) {
                for mx in 0..<((width + 15) / 16) {
                    for subY in 0..<2 {
                        for subX in 0..<2 {
                            extractBlock8x8(planes.y, width: width, height: height, ox: mx * 16 + subX * 8, oy: my * 16 + subY * 8, into: &block)
                            dcY = encodeBlock(&block, &scratch, &zz, lumQ, dcY, dcLumEnc, acLumEnc, &writer, &out)
                        }
                    }
                    extractBox2x2Block8x8(planes.cb, width: width, height: height, ox: mx * 16, oy: my * 16, into: &block)
                    dcCb = encodeBlock(&block, &scratch, &zz, chrQ, dcCb, dcChrEnc, acChrEnc, &writer, &out)
                    extractBox2x2Block8x8(planes.cr, width: width, height: height, ox: mx * 16, oy: my * 16, into: &block)
                    dcCr = encodeBlock(&block, &scratch, &zz, chrQ, dcCr, dcChrEnc, acChrEnc, &writer, &out)
                }
            }
        }
        writer.flushWithOnes(to: &out)
    }

    fileprivate static func validateDimensions(width: Int, height: Int, limits: SecurityLimits) throws(OfficeError) -> Int {
        guard width >= 1, height >= 1 else { throw .unsupportedMediaFormat("Image dimensions must be positive") }
        let maxDim = min(maxRasterAxis, limits.maxImageDimension)
        guard width <= maxDim, height <= maxDim else {
            throw .securityLimitExceeded("Image dimensions exceed security limits")
        }
        let (pixels, pxOv) = width.multipliedReportingOverflow(by: height)
        guard !pxOv, pixels <= min(maxRasterPixels, limits.maxImagePixels) else {
            throw .securityLimitExceeded("Image pixel count exceeds security limits")
        }
        let (rgbaCount, byteOv) = pixels.multipliedReportingOverflow(by: 4)
        guard !byteOv, rgbaCount <= limits.maxEntryUncompressedSize else {
            throw .securityLimitExceeded("Decoded RGBA buffer exceeds security limits")
        }
        return pixels
    }

    private static func decodePNGToRGBA(_ data: Data, limits: SecurityLimits) throws(OfficeError) -> DecodedRGBAImage {
        let decoded = try PNGCodec.decode(data, limits: limits)
        let pixels = try validateDimensions(width: decoded.width, height: decoded.height, limits: limits)
        let comps = decoded.colorComponents
        guard comps == 1 || comps == 3 else {
            throw .unsupportedMediaFormat("Unsupported PNG channel count: \(comps)")
        }
        guard decoded.colorData.count >= pixels * comps else {
            throw .unsupportedMediaFormat("Truncated PNG color data")
        }
        if let alpha = decoded.alphaData, alpha.count < pixels {
            throw .unsupportedMediaFormat("Truncated PNG alpha data")
        }
        var rgba = [UInt8](repeating: 255, count: pixels * 4)
        let colorBytes = [UInt8](decoded.colorData)
        let alphaBytes = decoded.alphaData.map { [UInt8]($0) }
        for idx in 0..<pixels {
            let dst = idx * 4
            if comps == 1 {
                let lum = colorBytes[idx]
                (rgba[dst], rgba[dst + 1], rgba[dst + 2]) = (lum, lum, lum)
            } else {
                let src = idx * 3
                (rgba[dst], rgba[dst + 1], rgba[dst + 2]) = (colorBytes[src], colorBytes[src + 1], colorBytes[src + 2])
            }
            rgba[dst + 3] = alphaBytes?[idx] ?? 255
        }
        let meta = try? ImageAsset(data: data).inspectMetadata(limits: limits)
        return DecodedRGBAImage(
            width: decoded.width,
            height: decoded.height,
            rgba: rgba,
            dpiX: meta?.dpiX ?? 96.0,
            dpiY: meta?.dpiY ?? 96.0
        )
    }

    private static func scaleQuantTable(_ base: [Int], quality: Double) -> [Int] {
        let qInt = max(1, min(100, Int((quality * 100.0).rounded())))
        let scale = qInt < 50 ? (5_000 / qInt) : (200 - qInt * 2)
        return base.map { max(1, min(255, ($0 * scale + 50) / 100)) }
    }

    private static func extractBlock8x8(_ plane: [Double], width: Int, height: Int, ox: Int, oy: Int, into block: inout [Double]) {
        for dy in 0..<8 {
            let rowBase = min(height - 1, oy + dy) * width
            let dstBase = dy * 8
            for dx in 0..<8 { block[dstBase + dx] = plane[rowBase + min(width - 1, ox + dx)] }
        }
    }

    private static func extractBox2x2Block8x8(_ plane: [Double], width: Int, height: Int, ox: Int, oy: Int, into block: inout [Double]) {
        for dy in 0..<8 {
            let r0 = min(height - 1, oy + dy * 2) * width
            let r1 = min(height - 1, oy + dy * 2 + 1) * width
            let dstBase = dy * 8
            for dx in 0..<8 {
                let (x0, x1) = (min(width - 1, ox + dx * 2), min(width - 1, ox + dx * 2 + 1))
                block[dstBase + dx] = 0.25 * (plane[r0 + x0] + plane[r0 + x1] + plane[r1 + x0] + plane[r1 + x1])
            }
        }
    }

    @inline(__always)
    private static func fdct1DStrided(_ src: [Double], base: Int, stride: Int, into dst: inout [Double]) {
        let (v0, v1, v2, v3) = (src[base], src[base + stride], src[base + stride * 2], src[base + stride * 3])
        let (v4, v5, v6, v7) = (src[base + stride * 4], src[base + stride * 5], src[base + stride * 6], src[base + stride * 7])
        let (s0, s1, s2, s3) = (v0 + v7, v1 + v6, v2 + v5, v3 + v4)
        let (d0, d1, d2, d3) = (v0 - v7, v1 - v6, v2 - v5, v3 - v4)
        let (e0, e1, e2, e3) = (s0 + s3, s1 + s2, s0 - s3, s1 - s2)
        dst[base] = 0.5 * cos4 * (e0 + e1)
        dst[base + stride] = 0.5 * (d0 * cos1 + d1 * cos3 + d2 * cos5 + d3 * cos7)
        dst[base + stride * 2] = 0.5 * (cos2 * e2 + cos6 * e3)
        dst[base + stride * 3] = 0.5 * (d0 * cos3 - d1 * cos7 - d2 * cos1 - d3 * cos5)
        dst[base + stride * 4] = 0.5 * cos4 * (e0 - e1)
        dst[base + stride * 5] = 0.5 * (d0 * cos5 - d1 * cos1 + d2 * cos7 + d3 * cos3)
        dst[base + stride * 6] = 0.5 * (cos6 * e2 - cos2 * e3)
        dst[base + stride * 7] = 0.5 * (d0 * cos7 - d1 * cos5 + d2 * cos3 - d3 * cos1)
    }

    fileprivate static func forwardDCT8x8(_ block: inout [Double], scratch: inout [Double]) {
        for row in 0..<8 { fdct1DStrided(block, base: row * 8, stride: 1, into: &scratch) }
        for col in 0..<8 { fdct1DStrided(scratch, base: col, stride: 8, into: &block) }
    }

    fileprivate static func inverseDCT8x8(
        coeffs: UnsafeBufferPointer<Int16>, quant: [Int], scratch: inout [Double], output: inout [UInt8]
    ) {
        for row in 0..<8 {
            let base = row * 8
            let f0 = Double(coeffs[base]) * Double(quant[base])
            let f1 = Double(coeffs[base + 1]) * Double(quant[base + 1])
            let f2 = Double(coeffs[base + 2]) * Double(quant[base + 2])
            let f3 = Double(coeffs[base + 3]) * Double(quant[base + 3])
            let f4 = Double(coeffs[base + 4]) * Double(quant[base + 4])
            let f5 = Double(coeffs[base + 5]) * Double(quant[base + 5])
            let f6 = Double(coeffs[base + 6]) * Double(quant[base + 6])
            let f7 = Double(coeffs[base + 7]) * Double(quant[base + 7])
            let (t0, t1) = (cos4 * (f0 + f4), cos4 * (f0 - f4))
            let (t2, t3) = (f2 * cos2 + f6 * cos6, f2 * cos6 - f6 * cos2)
            let (e0, e3, e1, e2) = (t0 + t2, t0 - t2, t1 + t3, t1 - t3)
            let o0 = f1 * cos1 + f3 * cos3 + f5 * cos5 + f7 * cos7
            let o1 = f1 * cos3 - f3 * cos7 - f5 * cos1 - f7 * cos5
            let o2 = f1 * cos5 - f3 * cos1 + f5 * cos7 + f7 * cos3
            let o3 = f1 * cos7 - f3 * cos5 + f5 * cos3 - f7 * cos1
            scratch[base] = 0.5 * (e0 + o0)
            scratch[base + 1] = 0.5 * (e1 + o1)
            scratch[base + 2] = 0.5 * (e2 + o2)
            scratch[base + 3] = 0.5 * (e3 + o3)
            scratch[base + 4] = 0.5 * (e3 - o3)
            scratch[base + 5] = 0.5 * (e2 - o2)
            scratch[base + 6] = 0.5 * (e1 - o1)
            scratch[base + 7] = 0.5 * (e0 - o0)
        }
        for col in 0..<8 {
            let (f0, f1, f2, f3) = (scratch[col], scratch[col + 8], scratch[col + 16], scratch[col + 24])
            let (f4, f5, f6, f7) = (scratch[col + 32], scratch[col + 40], scratch[col + 48], scratch[col + 56])
            let (t0, t1) = (cos4 * (f0 + f4), cos4 * (f0 - f4))
            let (t2, t3) = (f2 * cos2 + f6 * cos6, f2 * cos6 - f6 * cos2)
            let (e0, e3, e1, e2) = (t0 + t2, t0 - t2, t1 + t3, t1 - t3)
            let o0 = f1 * cos1 + f3 * cos3 + f5 * cos5 + f7 * cos7
            let o1 = f1 * cos3 - f3 * cos7 - f5 * cos1 - f7 * cos5
            let o2 = f1 * cos5 - f3 * cos1 + f5 * cos7 + f7 * cos3
            let o3 = f1 * cos7 - f3 * cos5 + f5 * cos3 - f7 * cos1
            output[col] = clampByte(0.5 * (e0 + o0) + 128.0)
            output[col + 8] = clampByte(0.5 * (e1 + o1) + 128.0)
            output[col + 16] = clampByte(0.5 * (e2 + o2) + 128.0)
            output[col + 24] = clampByte(0.5 * (e3 + o3) + 128.0)
            output[col + 32] = clampByte(0.5 * (e3 - o3) + 128.0)
            output[col + 40] = clampByte(0.5 * (e2 - o2) + 128.0)
            output[col + 48] = clampByte(0.5 * (e1 - o1) + 128.0)
            output[col + 56] = clampByte(0.5 * (e0 - o0) + 128.0)
        }
    }

    @inline(__always)
    fileprivate static func clampByte(_ val: Double) -> UInt8 {
        val <= 0.0 ? 0 : (val >= 255.0 ? 255 : UInt8(val + 0.5))
    }

    private static func encodeBlock(
        _ block: inout [Double], _ scratch: inout [Double], _ zz: inout [Int],
        _ quant: [Int], _ prevDC: Int, _ dcTable: HuffmanEncoderTable, _ acTable: HuffmanEncoderTable,
        _ writer: inout StuffedBitWriter, _ out: inout [UInt8]
    ) -> Int {
        forwardDCT8x8(&block, scratch: &scratch)
        for zIdx in 0..<64 {
            let pos = zigzagOrder[zIdx]
            let qVal = Int((block[pos] / Double(quant[pos])).rounded())
            zz[zIdx] = zIdx == 0 ? max(-2_047, min(2_047, qVal)) : max(-1_023, min(1_023, qVal))
        }
        let dcDiff = max(-2_047, min(2_047, zz[0] - prevDC))
        let dcVal = prevDC + dcDiff
        let (dcCat, dcBits) = magnitudeCategory(dcDiff)
        writer.write(code: dcTable.codes[dcCat], length: dcTable.lengths[dcCat], to: &out)
        if dcCat > 0 { writer.write(code: dcBits, length: dcCat, to: &out) }

        var lastNonZero = 63
        while lastNonZero > 0 && zz[lastNonZero] == 0 { lastNonZero -= 1 }
        var zeroRun = 0
        if lastNonZero >= 1 {
            for kIdx in 1...lastNonZero {
                let coeff = zz[kIdx]
                if coeff == 0 {
                    zeroRun += 1
                } else {
                    while zeroRun >= 16 {
                        writer.write(code: acTable.codes[0xF0], length: acTable.lengths[0xF0], to: &out)
                        zeroRun -= 16
                    }
                    let (acCat, acBits) = magnitudeCategory(coeff)
                    let sym = (zeroRun << 4) | acCat
                    writer.write(code: acTable.codes[sym], length: acTable.lengths[sym], to: &out)
                    writer.write(code: acBits, length: acCat, to: &out)
                    zeroRun = 0
                }
            }
        }
        if lastNonZero < 63 {
            writer.write(code: acTable.codes[0x00], length: acTable.lengths[0x00], to: &out)
        }
        return dcVal
    }

    @inline(__always)
    private static func magnitudeCategory(_ value: Int) -> (category: Int, bits: UInt16) {
        guard value != 0 else { return (0, 0) }
        let absVal = value < 0 ? -value : value
        let cat = Int.bitWidth - absVal.leadingZeroBitCount
        let mask = (1 << cat) - 1
        return (cat, UInt16((value > 0 ? value : (value + mask)) & mask))
    }
}

private struct HuffmanEncoderTable {
    var codes = [UInt16](repeating: 0, count: 256)
    var lengths = [Int](repeating: 0, count: 256)

    init(bits: [UInt8], values: [UInt8]) {
        var code: UInt16 = 0
        var valIdx = 0
        for bitLen in 1...16 {
            for _ in 0..<Int(bits[bitLen - 1]) where valIdx < values.count {
                let sym = Int(values[valIdx])
                codes[sym] = code
                lengths[sym] = bitLen
                code &+= 1
                valIdx += 1
            }
            code <<= 1
        }
    }
}

private struct StuffedBitWriter {
    private var bitBuffer: UInt64 = 0
    private var bitCount: Int = 0

    @inline(__always)
    mutating func write(code: UInt16, length: Int, to out: inout [UInt8]) {
        guard length > 0 else { return }
        bitBuffer = (bitBuffer << UInt64(length)) | (UInt64(code) & ((UInt64(1) << UInt64(length)) - 1))
        bitCount += length
        while bitCount >= 8 {
            bitCount -= 8
            let byte = UInt8((bitBuffer >> UInt64(bitCount)) & 0xFF)
            out.append(byte)
            if byte == 0xFF { out.append(0x00) }
        }
    }

    mutating func flushWithOnes(to out: inout [UInt8]) {
        if bitCount > 0 {
            let pad = 8 - bitCount
            write(code: UInt16((1 << pad) - 1), length: pad, to: &out)
        }
    }
}

private enum JPEGDecoderEngine {
    private struct HuffmanDecoderTable {
        var fastSym = [UInt8](repeating: 0, count: 256)
        var fastLen = [UInt8](repeating: 0, count: 256)
        var maxCode = [Int](repeating: -1, count: 17)
        var valOffset = [Int](repeating: 0, count: 17)
        var values: [UInt8]

        init(bits: [UInt8], values: [UInt8]) {
            self.values = values
            var (code, valIdx) = (0, 0)
            for len in 1...16 {
                let cnt = Int(bits[len - 1])
                if cnt == 0 {
                    maxCode[len] = -1
                } else {
                    valOffset[len] = valIdx - code
                    for _ in 0..<cnt where valIdx < values.count {
                        if len <= 8 {
                            let shift = 8 - len
                            let (base, sym) = (code << shift, values[valIdx])
                            for fill in 0..<(1 << shift) {
                                fastSym[base + fill] = sym
                                fastLen[base + fill] = UInt8(len)
                            }
                        }
                        code += 1
                        valIdx += 1
                    }
                    maxCode[len] = code - 1
                }
                code <<= 1
            }
        }
    }

    private struct ComponentSpec {
        let id: UInt8
        let hSamp: Int
        let vSamp: Int
        let quantId: Int
        var strideBlocksX: Int = 0
        var strideBlocksY: Int = 0
        var sampledWidth: Int = 0
        var sampledHeight: Int = 0
        var coeffs: [Int16] = []
    }

    private struct EntropyReader {
        let bytes: [UInt8]
        var pos: Int
        var bitBuf: UInt64 = 0
        var bitCount: Int = 0
        var hitMarker: UInt8 = 0

        mutating func resetForRestart() {
            bitBuf = 0
            bitCount = 0
            if hitMarker >= 0xD0 && hitMarker <= 0xD7 {
                hitMarker = 0
                return
            }
            guard pos + 1 < bytes.count, bytes[pos] == 0xFF else { return }
            var mPos = pos + 1
            while mPos < bytes.count && bytes[mPos] == 0xFF { mPos += 1 }
            if mPos < bytes.count && bytes[mPos] >= 0xD0 && bytes[mPos] <= 0xD7 { pos = mPos + 1 }
        }

        @inline(__always)
        private mutating func refill(minBits: Int) {
            while bitCount < minBits {
                if hitMarker != 0 || pos >= bytes.count {
                    bitBuf <<= 8
                    bitCount += 8
                    continue
                }
                let byte = bytes[pos]
                pos += 1
                if byte != 0xFF {
                    bitBuf = (bitBuf << 8) | UInt64(byte)
                    bitCount += 8
                } else {
                    while pos < bytes.count && bytes[pos] == 0xFF { pos += 1 }
                    if pos >= bytes.count {
                        hitMarker = 0xD9
                        bitBuf <<= 8
                    } else if bytes[pos] == 0x00 {
                        pos += 1
                        bitBuf = (bitBuf << 8) | 0xFF
                    } else {
                        let next = bytes[pos]
                        pos += (next >= 0xD0 && next <= 0xD7) ? 1 : -1
                        hitMarker = next
                        bitBuf <<= 8
                    }
                    bitCount += 8
                }
            }
        }

        @inline(__always)
        mutating func readBits(_ count: Int) -> Int {
            guard count > 0 else { return 0 }
            refill(minBits: count)
            bitCount -= count
            return Int((bitBuf >> UInt64(bitCount)) & ((UInt64(1) << UInt64(count)) - 1))
        }

        @inline(__always)
        mutating func receiveSigned(_ count: Int) -> Int {
            guard count > 0 else { return 0 }
            let raw = readBits(count)
            return raw < (1 << (count - 1)) ? (raw - ((1 << count) - 1)) : raw
        }

        @inline(__always)
        mutating func decodeSymbol(_ table: HuffmanDecoderTable) throws(OfficeError) -> UInt8 {
            refill(minBits: 16)
            let peek8 = Int((bitBuf >> UInt64(bitCount - 8)) & 0xFF)
            let fastLen = Int(table.fastLen[peek8])
            if fastLen > 0 {
                bitCount -= fastLen
                return table.fastSym[peek8]
            }
            let peek16 = Int((bitBuf >> UInt64(bitCount - 16)) & 0xFFFF)
            for len in 9...16 {
                let code = peek16 >> (16 - len)
                if code <= table.maxCode[len] {
                    bitCount -= len
                    let idx = code + table.valOffset[len]
                    guard idx >= 0, idx < table.values.count else {
                        throw .unsupportedMediaFormat("Invalid JPEG Huffman symbol index")
                    }
                    return table.values[idx]
                }
            }
            throw .unsupportedMediaFormat("Corrupted JPEG Huffman bitstream")
        }
    }

    private struct FrameContext {
        var quantTables = [[Int]?](repeating: nil, count: 4)
        var dcTables = [HuffmanDecoderTable?](repeating: nil, count: 4)
        var acTables = [HuffmanDecoderTable?](repeating: nil, count: 4)
        var width = 0
        var height = 0
        var maxH = 1
        var maxV = 1
        var mcuCols = 0
        var mcuRows = 0
        var isProgressive = false
        var hasSOF = false
        var restartInterval = 0
        var dpiX = 72.0
        var dpiY = 72.0
        var adobeTransform: UInt8?
        var components = [ComponentSpec]()
    }

    static func decode(_ bytes: [UInt8], limits: SecurityLimits) throws(OfficeError) -> JPEGCodec.DecodedRGBAImage {
        guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else {
            throw .unsupportedMediaFormat("Invalid JPEG SOI header")
        }
        var ctx = FrameContext()
        var (pos, markerCount, scanCount) = (2, 0, 0)

        while pos < bytes.count {
            markerCount += 1
            if markerCount > 4_096 { throw .securityLimitExceeded("JPEG marker count exceeds limit") }
            while pos < bytes.count && bytes[pos] != 0xFF { pos += 1 }
            while pos < bytes.count && bytes[pos] == 0xFF { pos += 1 }
            guard pos < bytes.count else { break }
            let marker = bytes[pos]
            pos += 1
            if marker == 0xD9 { break }
            if marker == 0x00 || marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) { continue }
            guard pos + 2 <= bytes.count else { throw .unsupportedMediaFormat("Truncated JPEG marker length") }
            let segLen = (Int(bytes[pos]) << 8) | Int(bytes[pos + 1])
            guard segLen >= 2, pos + segLen <= bytes.count else {
                throw .unsupportedMediaFormat("JPEG segment extends past end of data")
            }
            let (pStart, pEnd) = (pos + 2, pos + segLen)
            pos = pEnd

            switch marker {
            case 0xE0:
                parseAPP0(bytes, start: pStart, end: pEnd, dpiX: &ctx.dpiX, dpiY: &ctx.dpiY)
            case 0xEE where pEnd - pStart >= 12:
                if bytes[pStart] == 0x41, bytes[pStart + 1] == 0x64, bytes[pStart + 2] == 0x6F,
                   bytes[pStart + 3] == 0x62, bytes[pStart + 4] == 0x65 {
                    ctx.adobeTransform = bytes[pStart + 11]
                }
            case 0xDB:
                try parseDQT(bytes, start: pStart, end: pEnd, into: &ctx.quantTables)
            case 0xC4:
                try parseDHT(bytes, start: pStart, end: pEnd, dc: &ctx.dcTables, ac: &ctx.acTables)
            case 0xDD:
                guard pEnd - pStart == 2 else { throw .unsupportedMediaFormat("Invalid JPEG DRI length") }
                ctx.restartInterval = (Int(bytes[pStart]) << 8) | Int(bytes[pStart + 1])
            case 0xC0, 0xC1, 0xC2:
                guard !ctx.hasSOF else { throw .unsupportedMediaFormat("Duplicate JPEG SOF marker") }
                ctx.isProgressive = marker == 0xC2
                ctx.hasSOF = true
                try parseSOF(bytes, start: pStart, end: pEnd, limits: limits, ctx: &ctx)
            case 0xDA:
                guard ctx.hasSOF else { throw .unsupportedMediaFormat("JPEG SOS before SOF") }
                scanCount += 1
                if scanCount > 64 { throw .securityLimitExceeded("JPEG scan count exceeds 64") }
                pos = try decodeSOS(bytes, pStart: pStart, pEnd: pEnd, ctx: &ctx)
            case 0xC3, 0xC5...0xCF:
                throw .unsupportedMediaFormat("Unsupported lossless or arithmetic JPEG SOF marker")
            default:
                break
            }
        }
        guard ctx.hasSOF, scanCount > 0 else {
            throw .unsupportedMediaFormat("JPEG contains no decodable image scan")
        }
        return try reconstructRGBA(ctx: ctx)
    }

    private static func parseAPP0(_ bytes: [UInt8], start: Int, end: Int, dpiX: inout Double, dpiY: inout Double) {
        guard end - start >= 12, bytes[start] == 0x4A, bytes[start + 1] == 0x46,
              bytes[start + 2] == 0x49, bytes[start + 3] == 0x46, bytes[start + 4] == 0x00 else { return }
        let units = bytes[start + 7]
        let xDen = (Int(bytes[start + 8]) << 8) | Int(bytes[start + 9])
        let yDen = (Int(bytes[start + 10]) << 8) | Int(bytes[start + 11])
        guard xDen > 0, yDen > 0 else { return }
        if units == 1 {
            (dpiX, dpiY) = (Double(xDen), Double(yDen))
        } else if units == 2 {
            (dpiX, dpiY) = (Double(xDen) * 2.54, Double(yDen) * 2.54)
        }
    }

    private static func parseDQT(_ bytes: [UInt8], start: Int, end: Int, into quantTables: inout [[Int]?]) throws(OfficeError) {
        var idx = start
        while idx < end {
            let info = bytes[idx]
            idx += 1
            let (precision, tableId) = (Int(info >> 4), Int(info & 0x0F))
            let entryBytes = precision == 0 ? 1 : 2
            guard tableId < 4, precision == 0 || precision == 1, idx + 64 * entryBytes <= end else {
                throw .unsupportedMediaFormat("Invalid or truncated JPEG DQT table")
            }
            var table = [Int](repeating: 1, count: 64)
            for zIdx in 0..<64 {
                let val = precision == 0 ? Int(bytes[idx]) : ((Int(bytes[idx]) << 8) | Int(bytes[idx + 1]))
                idx += entryBytes
                guard val > 0 else { throw .unsupportedMediaFormat("Zero factor in JPEG DQT") }
                table[JPEGCodec.zigzagOrder[zIdx]] = val
            }
            quantTables[tableId] = table
        }
    }

    private static func parseDHT(
        _ bytes: [UInt8], start: Int, end: Int, dc: inout [HuffmanDecoderTable?], ac: inout [HuffmanDecoderTable?]
    ) throws(OfficeError) {
        var idx = start
        while idx < end {
            guard idx + 17 <= end else { throw .unsupportedMediaFormat("Truncated JPEG DHT header") }
            let info = bytes[idx]
            idx += 1
            let (tableClass, tableId) = (Int(info >> 4), Int(info & 0x0F))
            guard tableClass == 0 || tableClass == 1, tableId < 4 else {
                throw .unsupportedMediaFormat("Invalid JPEG DHT table selector")
            }
            let counts = Array(bytes[idx..<(idx + 16)])
            idx += 16
            let totalSyms = counts.reduce(0) { $0 + Int($1) }
            guard totalSyms <= 256, idx + totalSyms <= end else {
                throw .unsupportedMediaFormat("Invalid JPEG DHT symbol count")
            }
            let table = HuffmanDecoderTable(bits: counts, values: Array(bytes[idx..<(idx + totalSyms)]))
            idx += totalSyms
            if tableClass == 0 { dc[tableId] = table } else { ac[tableId] = table }
        }
    }

    private static func parseSOF(
        _ bytes: [UInt8], start: Int, end: Int, limits: SecurityLimits, ctx: inout FrameContext
    ) throws(OfficeError) {
        guard end - start >= 6, bytes[start] == 8 else {
            throw .unsupportedMediaFormat("Unsupported or truncated JPEG SOF header")
        }
        ctx.height = (Int(bytes[start + 1]) << 8) | Int(bytes[start + 2])
        ctx.width = (Int(bytes[start + 3]) << 8) | Int(bytes[start + 4])
        _ = try JPEGCodec.validateDimensions(width: ctx.width, height: ctx.height, limits: limits)

        let numComps = Int(bytes[start + 5])
        guard [1, 3, 4].contains(numComps), end - start == 6 + numComps * 3 else {
            throw .unsupportedMediaFormat("Unsupported JPEG component count: \(numComps)")
        }
        var seen = Set<UInt8>()
        var mcuUnits = 0
        (ctx.maxH, ctx.maxV) = (1, 1)
        var parsed = [ComponentSpec]()

        for cIdx in 0..<numComps {
            let base = start + 6 + cIdx * 3
            let (cId, hSamp, vSamp, qId) = (bytes[base], Int(bytes[base + 1] >> 4), Int(bytes[base + 1] & 0x0F), Int(bytes[base + 2]))
            guard !seen.contains(cId), (1...4).contains(hSamp), (1...4).contains(vSamp), qId < 4 else {
                throw .unsupportedMediaFormat("Invalid JPEG component sampling factor")
            }
            seen.insert(cId)
            ctx.maxH = max(ctx.maxH, hSamp)
            ctx.maxV = max(ctx.maxV, vSamp)
            mcuUnits += hSamp * vSamp
            parsed.append(ComponentSpec(id: cId, hSamp: hSamp, vSamp: vSamp, quantId: qId))
        }
        guard mcuUnits <= 10 else { throw .unsupportedMediaFormat("JPEG MCU data units exceed ITU-T.81 limit") }

        ctx.mcuCols = (ctx.width + ctx.maxH * 8 - 1) / (ctx.maxH * 8)
        ctx.mcuRows = (ctx.height + ctx.maxV * 8 - 1) / (ctx.maxV * 8)
        var totalCoeffBytes = 0
        for idx in 0..<parsed.count {
            let (bx, by) = (ctx.mcuCols * parsed[idx].hSamp, ctx.mcuRows * parsed[idx].vSamp)
            (parsed[idx].strideBlocksX, parsed[idx].strideBlocksY) = (bx, by)
            parsed[idx].sampledWidth = (ctx.width * parsed[idx].hSamp + ctx.maxH - 1) / ctx.maxH
            parsed[idx].sampledHeight = (ctx.height * parsed[idx].vSamp + ctx.maxV - 1) / ctx.maxV
            let (blocks, o1) = bx.multipliedReportingOverflow(by: by)
            let (coeffsCount, o2) = blocks.multipliedReportingOverflow(by: 64)
            let (cBytes, o3) = coeffsCount.multipliedReportingOverflow(by: 2)
            let (acc, o4) = totalCoeffBytes.addingReportingOverflow(cBytes)
            guard !o1, !o2, !o3, !o4, acc <= max(limits.maxEntryUncompressedSize * 2, 67_108_864) else {
                throw .securityLimitExceeded("JPEG coefficient buffer exceeds memory limit")
            }
            totalCoeffBytes = acc
            parsed[idx].coeffs = [Int16](repeating: 0, count: coeffsCount)
        }
        ctx.components = parsed
    }

    private struct ScanBand {
        let isProgressive: Bool
        let ss: Int
        let se: Int
        let ah: Int
        let al: Int
    }

    private static func decodeSOS(_ bytes: [UInt8], pStart: Int, pEnd: Int, ctx: inout FrameContext) throws(OfficeError) -> Int {
        guard pEnd - pStart >= 4 else { throw .unsupportedMediaFormat("Truncated JPEG SOS header") }
        let ns = Int(bytes[pStart])
        guard ns >= 1, ns <= ctx.components.count, pEnd - pStart == 4 + ns * 2 else {
            throw .unsupportedMediaFormat("Invalid JPEG SOS component selector count")
        }
        var (compIndices, dcIds, acIds) = ([Int](), [Int](), [Int]())
        for idx in 0..<ns {
            let cs = bytes[pStart + 1 + idx * 2]
            let (td, ta) = (Int(bytes[pStart + 2 + idx * 2] >> 4), Int(bytes[pStart + 2 + idx * 2] & 0x0F))
            guard td < 4, ta < 4, let cIdx = ctx.components.firstIndex(where: { $0.id == cs }) else {
                throw .unsupportedMediaFormat("Unmatched JPEG SOS component selector")
            }
            compIndices.append(cIdx)
            dcIds.append(td)
            acIds.append(ta)
        }

        let spec = pStart + 1 + ns * 2
        let band = ScanBand(
            isProgressive: ctx.isProgressive, ss: Int(bytes[spec]), se: Int(bytes[spec + 1]),
            ah: Int(bytes[spec + 2] >> 4), al: Int(bytes[spec + 2] & 0x0F)
        )
        try validateBand(band, ns: ns)

        var reader = EntropyReader(bytes: bytes, pos: pEnd)
        var dcPred = [Int](repeating: 0, count: ctx.components.count)
        var (eobRun, restartsLeft) = (0, ctx.restartInterval)

        if ns == 1 {
            let cIdx = compIndices[0]
            let blocksX = (ctx.components[cIdx].sampledWidth + 7) / 8
            let blocksY = (ctx.components[cIdx].sampledHeight + 7) / 8
            let strideX = ctx.components[cIdx].strideBlocksX
            for by in 0..<blocksY {
                for bx in 0..<blocksX {
                    handleRestartIfNeeded(ctx.restartInterval, &restartsLeft, &reader, &dcPred, &eobRun)
                    try decodeBlock(
                        coeffs: &ctx.components[cIdx].coeffs, offset: (by * strideX + bx) * 64,
                        band: band, dcTable: ctx.dcTables[dcIds[0]], acTable: ctx.acTables[acIds[0]],
                        dcPred: &dcPred[cIdx], eobRun: &eobRun, reader: &reader
                    )
                    if ctx.restartInterval > 0 { restartsLeft -= 1 }
                }
            }
        } else {
            for my in 0..<ctx.mcuRows {
                for mx in 0..<ctx.mcuCols {
                    handleRestartIfNeeded(ctx.restartInterval, &restartsLeft, &reader, &dcPred, &eobRun)
                    for sIdx in 0..<ns {
                        let cIdx = compIndices[sIdx]
                        let (hSamp, vSamp, strideX) = (ctx.components[cIdx].hSamp, ctx.components[cIdx].vSamp, ctx.components[cIdx].strideBlocksX)
                        for vy in 0..<vSamp {
                            for hx in 0..<hSamp {
                                let off = ((my * vSamp + vy) * strideX + (mx * hSamp + hx)) * 64
                                try decodeBlock(
                                    coeffs: &ctx.components[cIdx].coeffs, offset: off, band: band,
                                    dcTable: ctx.dcTables[dcIds[sIdx]], acTable: ctx.acTables[acIds[sIdx]],
                                    dcPred: &dcPred[cIdx], eobRun: &eobRun, reader: &reader
                                )
                            }
                        }
                    }
                    if ctx.restartInterval > 0 { restartsLeft -= 1 }
                }
            }
        }
        return reader.pos
    }

    private static func validateBand(_ band: ScanBand, ns: Int) throws(OfficeError) {
        guard band.ss <= band.se, band.se < 64, band.ah <= 13, band.al <= 13 else {
            throw .unsupportedMediaFormat("Invalid JPEG SOS spectral selection")
        }
        if !band.isProgressive {
            guard band.ss == 0, band.se == 63, band.ah == 0, band.al == 0 else {
                throw .unsupportedMediaFormat("Invalid spectral parameters in baseline JPEG")
            }
        } else if band.ss > 0 {
            guard ns == 1 else { throw .unsupportedMediaFormat("Progressive AC scan requires 1 component") }
        } else if band.se != 0 {
            throw .unsupportedMediaFormat("Progressive DC scan cannot include AC")
        }
    }

    @inline(__always)
    private static func handleRestartIfNeeded(
        _ interval: Int, _ remaining: inout Int, _ reader: inout EntropyReader,
        _ dcPred: inout [Int], _ eobRun: inout Int
    ) {
        guard interval > 0, remaining == 0 else { return }
        reader.resetForRestart()
        for idx in 0..<dcPred.count { dcPred[idx] = 0 }
        eobRun = 0
        remaining = interval
    }

    private static func decodeBlock(
        coeffs: inout [Int16], offset: Int, band: ScanBand,
        dcTable: HuffmanDecoderTable?, acTable: HuffmanDecoderTable?,
        dcPred: inout Int, eobRun: inout Int, reader: inout EntropyReader
    ) throws(OfficeError) {
        if !band.isProgressive {
            guard let dcHuff = dcTable, let acHuff = acTable else {
                throw .unsupportedMediaFormat("Missing JPEG baseline Huffman table")
            }
            let dcSym = Int(try reader.decodeSymbol(dcHuff))
            guard dcSym <= 15 else { throw .unsupportedMediaFormat("Invalid JPEG DC category") }
            dcPred += reader.receiveSigned(dcSym)
            coeffs[offset] = Int16(clamping: dcPred)
            var kIdx = 1
            while kIdx < 64 {
                let rs = Int(try reader.decodeSymbol(acHuff))
                let (run, cat) = (rs >> 4, rs & 0x0F)
                if cat == 0 {
                    if run == 15 { kIdx += 16 } else { break }
                } else {
                    kIdx += run
                    guard kIdx < 64 else { throw .unsupportedMediaFormat("JPEG AC run overflow") }
                    coeffs[offset + JPEGCodec.zigzagOrder[kIdx]] = Int16(clamping: reader.receiveSigned(cat))
                    kIdx += 1
                }
            }
        } else if band.ss == 0 {
            if band.ah == 0 {
                guard let dcHuff = dcTable else { throw .unsupportedMediaFormat("Missing progressive DC table") }
                let dcSym = Int(try reader.decodeSymbol(dcHuff))
                guard dcSym <= 15 else { throw .unsupportedMediaFormat("Invalid progressive DC category") }
                dcPred += reader.receiveSigned(dcSym)
                coeffs[offset] = Int16(clamping: dcPred << band.al)
            } else if reader.readBits(1) != 0 {
                coeffs[offset] |= Int16(1 << band.al)
            }
        } else if band.ah == 0 {
            if eobRun > 0 {
                eobRun -= 1
                return
            }
            guard let acHuff = acTable else { throw .unsupportedMediaFormat("Missing progressive AC table") }
            var kIdx = band.ss
            while kIdx <= band.se {
                let rs = Int(try reader.decodeSymbol(acHuff))
                let (run, cat) = (rs >> 4, rs & 0x0F)
                if cat == 0 {
                    if run == 15 {
                        kIdx += 16
                    } else {
                        eobRun = (1 << run) - 1 + (run > 0 ? reader.readBits(run) : 0)
                        break
                    }
                } else {
                    kIdx += run
                    guard kIdx <= band.se else { throw .unsupportedMediaFormat("Progressive AC run overflow") }
                    coeffs[offset + JPEGCodec.zigzagOrder[kIdx]] = Int16(clamping: reader.receiveSigned(cat) << band.al)
                    kIdx += 1
                }
            }
        } else {
            try decodeACRefineBlock(
                coeffs: &coeffs, offset: offset, ss: band.ss, se: band.se, al: band.al,
                acTable: acTable, eobRun: &eobRun, reader: &reader
            )
        }
    }

    private static func decodeACRefineBlock(
        coeffs: inout [Int16], offset: Int, ss: Int, se: Int, al: Int,
        acTable: HuffmanDecoderTable?, eobRun: inout Int, reader: inout EntropyReader
    ) throws(OfficeError) {
        let (posBit, negBit) = (Int16(1 << al), Int16(-(1 << al)))
        var kIdx = ss
        if eobRun == 0 {
            guard let acHuff = acTable else {
                throw .unsupportedMediaFormat("Missing progressive AC refinement table")
            }
            while kIdx <= se {
                let rs = Int(try reader.decodeSymbol(acHuff))
                var zeros = rs >> 4
                let cat = rs & 0x0F
                var newVal: Int16 = 0
                if cat == 0 {
                    if zeros < 15 {
                        eobRun = (1 << zeros) + (zeros > 0 ? reader.readBits(zeros) : 0)
                        break
                    }
                } else if cat == 1 {
                    newVal = reader.readBits(1) != 0 ? posBit : negBit
                } else {
                    throw .unsupportedMediaFormat("Invalid progressive AC refinement category")
                }
                while kIdx <= se {
                    let pos = offset + JPEGCodec.zigzagOrder[kIdx]
                    let cur = coeffs[pos]
                    if cur != 0 {
                        if reader.readBits(1) != 0 { coeffs[pos] = cur > 0 ? (cur &+ posBit) : (cur &+ negBit) }
                    } else if zeros == 0 {
                        break
                    } else {
                        zeros -= 1
                    }
                    kIdx += 1
                }
                if newVal != 0 && kIdx <= se { coeffs[offset + JPEGCodec.zigzagOrder[kIdx]] = newVal }
                kIdx += 1
            }
        }
        if eobRun > 0 {
            while kIdx <= se {
                let pos = offset + JPEGCodec.zigzagOrder[kIdx]
                let cur = coeffs[pos]
                if cur != 0 && reader.readBits(1) != 0 { coeffs[pos] = cur > 0 ? (cur &+ posBit) : (cur &+ negBit) }
                kIdx += 1
            }
            eobRun -= 1
        }
    }

    private static func reconstructRGBA(ctx: FrameContext) throws(OfficeError) -> JPEGCodec.DecodedRGBAImage {
        var (planes, planeW) = ([[UInt8]](), [Int]())
        var scratch = [Double](repeating: 0, count: 64)
        var blockOut = [UInt8](repeating: 0, count: 64)

        for comp in ctx.components {
            guard let qTable = ctx.quantTables[comp.quantId] else {
                throw .unsupportedMediaFormat("Missing JPEG quantization table \(comp.quantId)")
            }
            let (pw, ph) = (comp.strideBlocksX * 8, comp.strideBlocksY * 8)
            var plane = [UInt8](repeating: 0, count: pw * ph)
            comp.coeffs.withUnsafeBufferPointer { buf in
                for by in 0..<comp.strideBlocksY {
                    for bx in 0..<comp.strideBlocksX {
                        let base = (by * comp.strideBlocksX + bx) * 64
                        let slice = UnsafeBufferPointer(start: buf.baseAddress.map { $0 + base }, count: 64)
                        JPEGCodec.inverseDCT8x8(coeffs: slice, quant: qTable, scratch: &scratch, output: &blockOut)
                        for dy in 0..<8 {
                            let (dstRow, srcRow) = ((by * 8 + dy) * pw + bx * 8, dy * 8)
                            for dx in 0..<8 { plane[dstRow + dx] = blockOut[srcRow + dx] }
                        }
                    }
                }
            }
            planes.append(plane)
            planeW.append(pw)
        }

        var rgba = [UInt8](repeating: 255, count: ctx.width * ctx.height * 4)
        if ctx.components.count == 1 {
            let (pw, yPlane) = (planeW[0], planes[0])
            for py in 0..<ctx.height {
                for px in 0..<ctx.width {
                    let lum = yPlane[py * pw + px]
                    let dst = (py * ctx.width + px) * 4
                    (rgba[dst], rgba[dst + 1], rgba[dst + 2], rgba[dst + 3]) = (lum, lum, lum, 255)
                }
            }
        } else {
            let isDirectRGB = ctx.components.count == 3 && (
                ctx.adobeTransform == 0
                || (ctx.components[0].id == 0x52 && ctx.components[1].id == 0x47 && ctx.components[2].id == 0x42)
            )
            for py in 0..<ctx.height {
                for px in 0..<ctx.width {
                    let c0 = samplePlane(planes[0], planeW[0], ctx.components[0], ctx.maxH, ctx.maxV, px, py)
                    let c1 = samplePlane(planes[1], planeW[1], ctx.components[1], ctx.maxH, ctx.maxV, px, py)
                    let c2 = samplePlane(planes[2], planeW[2], ctx.components[2], ctx.maxH, ctx.maxV, px, py)
                    let dst = (py * ctx.width + px) * 4
                    if isDirectRGB {
                        (rgba[dst], rgba[dst + 1], rgba[dst + 2]) = (
                            JPEGCodec.clampByte(c0), JPEGCodec.clampByte(c1), JPEGCodec.clampByte(c2)
                        )
                    } else if ctx.components.count == 4 {
                        let kVal = samplePlane(planes[3], planeW[3], ctx.components[3], ctx.maxH, ctx.maxV, px, py) / 255.0
                        if ctx.adobeTransform == 2 {
                            let (cb, cr) = (c1 - 128.0, c2 - 128.0)
                            let rInv = 255.0 - min(255.0, max(0.0, c0 + 1.402 * cr))
                            let gInv = 255.0 - min(255.0, max(0.0, c0 - 0.344136 * cb - 0.714136 * cr))
                            let bInv = 255.0 - min(255.0, max(0.0, c0 + 1.772 * cb))
                            (rgba[dst], rgba[dst + 1], rgba[dst + 2]) = (
                                JPEGCodec.clampByte(rInv * kVal), JPEGCodec.clampByte(gInv * kVal), JPEGCodec.clampByte(bInv * kVal)
                            )
                        } else {
                            (rgba[dst], rgba[dst + 1], rgba[dst + 2]) = (
                                JPEGCodec.clampByte(c0 * kVal), JPEGCodec.clampByte(c1 * kVal), JPEGCodec.clampByte(c2 * kVal)
                            )
                        }
                    } else {
                        let (cb, cr) = (c1 - 128.0, c2 - 128.0)
                        rgba[dst] = JPEGCodec.clampByte(c0 + 1.402 * cr)
                        rgba[dst + 1] = JPEGCodec.clampByte(c0 - 0.344136 * cb - 0.714136 * cr)
                        rgba[dst + 2] = JPEGCodec.clampByte(c0 + 1.772 * cb)
                    }
                }
            }
        }
        return JPEGCodec.DecodedRGBAImage(width: ctx.width, height: ctx.height, rgba: rgba, dpiX: ctx.dpiX, dpiY: ctx.dpiY)
    }

    @inline(__always)
    private static func samplePlane(
        _ plane: [UInt8], _ strideW: Int, _ comp: ComponentSpec, _ maxH: Int, _ maxV: Int, _ px: Int, _ py: Int
    ) -> Double {
        if comp.hSamp == maxH && comp.vSamp == maxV { return Double(plane[py * strideW + px]) }
        let fx = ((Double(px) + 0.5) * Double(comp.hSamp) / Double(maxH)) - 0.5
        let fy = ((Double(py) + 0.5) * Double(comp.vSamp) / Double(maxV)) - 0.5
        let (x0, y0) = (max(0, min(comp.sampledWidth - 1, Int(floor(fx)))), max(0, min(comp.sampledHeight - 1, Int(floor(fy)))))
        let (x1, y1) = (max(0, min(comp.sampledWidth - 1, x0 + 1)), max(0, min(comp.sampledHeight - 1, y0 + 1)))
        let (tx, ty) = (max(0.0, min(1.0, fx - floor(fx))), max(0.0, min(1.0, fy - floor(fy))))
        let top = Double(plane[y0 * strideW + x0]) * (1.0 - tx) + Double(plane[y0 * strideW + x1]) * tx
        let bot = Double(plane[y1 * strideW + x0]) * (1.0 - tx) + Double(plane[y1 * strideW + x1]) * tx
        return top + (bot - top) * ty
    }
}

private enum BMPDecoderEngine {
    private struct ChannelMasks {
        var rMask: UInt32
        var gMask: UInt32
        var bMask: UInt32
        var aMask: UInt32
    }

    static func decode(_ bytes: [UInt8], limits: SecurityLimits) throws(OfficeError) -> JPEGCodec.DecodedRGBAImage {
        guard bytes.count >= 26 else { throw .unsupportedMediaFormat("Truncated BMP header") }
        let (pixelOffset, dibSize) = (Int(u32LE(bytes, 10)), Int(u32LE(bytes, 14)))
        guard dibSize >= 12, 14 + dibSize <= bytes.count, pixelOffset <= bytes.count else {
            throw .unsupportedMediaFormat("Invalid BMP DIB header offset or size")
        }

        let width: Int
        let height: Int
        let topDown: Bool
        let (planes, bpp): (Int, Int)
        var (compression, clrUsed) = (UInt32(0), 0)
        var (dpiX, dpiY) = (72.0, 72.0)

        if dibSize == 12 {
            (width, height, topDown) = (Int(u16LE(bytes, 18)), Int(u16LE(bytes, 20)), false)
            (planes, bpp) = (Int(u16LE(bytes, 22)), Int(u16LE(bytes, 24)))
        } else {
            guard bytes.count >= 54 else { throw .unsupportedMediaFormat("Truncated BMP INFOHEADER") }
            let (rawW, rawH) = (Int64(i32LE(bytes, 18)), Int64(i32LE(bytes, 22)))
            guard rawW > 0, rawH != 0 else { throw .unsupportedMediaFormat("Invalid BMP dimensions") }
            width = Int(clamping: rawW)
            topDown = rawH < 0
            height = Int(clamping: rawH < 0 ? -rawH : rawH)
            (planes, bpp) = (Int(u16LE(bytes, 26)), Int(u16LE(bytes, 28)))
            compression = u32LE(bytes, 30)
            let (xPpm, yPpm) = (i32LE(bytes, 38), i32LE(bytes, 42))
            if xPpm > 0 { dpiX = Double(xPpm) * 0.0254 }
            if yPpm > 0 { dpiY = Double(yPpm) * 0.0254 }
            clrUsed = Int(u32LE(bytes, 46))
        }

        guard planes == 1,
              compression == 0 || ((compression == 3 || compression == 6) && (bpp == 16 || bpp == 32)),
              bpp == 1 || bpp == 4 || bpp == 8 || bpp == 16 || bpp == 24 || bpp == 32 else {
            throw .unsupportedMediaFormat("Unsupported BMP compression or bit depth")
        }

        let pixels = try JPEGCodec.validateDimensions(width: width, height: height, limits: limits)
        let (bitsPerRow, o1) = width.multipliedReportingOverflow(by: bpp)
        guard !o1 else { throw .securityLimitExceeded("BMP row stride overflow") }
        let rowStride = ((bitsPerRow + 31) / 32) * 4
        let (reqBytes, o2) = rowStride.multipliedReportingOverflow(by: height)
        guard !o2, pixelOffset + reqBytes <= bytes.count else {
            throw .unsupportedMediaFormat("BMP pixel data is truncated")
        }

        var masks = bpp == 16
            ? ChannelMasks(rMask: 0x7C00, gMask: 0x03E0, bMask: 0x001F, aMask: 0)
            : ChannelMasks(rMask: 0x00FF_0000, gMask: 0x0000_FF00, bMask: 0x0000_00FF, aMask: 0)
        if compression == 3 || compression == 6 {
            let mBase = dibSize >= 56 ? 54 : (14 + dibSize)
            guard mBase + 12 <= bytes.count else { throw .unsupportedMediaFormat("Truncated BMP bitfields") }
            let aMask = ((compression == 6 || dibSize >= 56) && mBase + 16 <= bytes.count) ? u32LE(bytes, mBase + 12) : 0
            masks = ChannelMasks(rMask: u32LE(bytes, mBase), gMask: u32LE(bytes, mBase + 4), bMask: u32LE(bytes, mBase + 8), aMask: aMask)
        }

        let palette = try readPalette(bytes, dibSize: dibSize, bpp: bpp, clrUsed: clrUsed, pixelOffset: pixelOffset)
        var rgba = [UInt8](repeating: 255, count: pixels * 4)
        var anyNonZeroAlpha = false

        for dy in 0..<height {
            let rowStart = pixelOffset + (topDown ? dy : (height - 1 - dy)) * rowStride
            unpackBMPRow(
                bytes, rowStart: rowStart, width: width, bpp: bpp, compression: compression,
                masks: masks, palette: palette, dstRow: dy * width * 4, rgba: &rgba, anyAlpha: &anyNonZeroAlpha
            )
        }
        if bpp == 32 && compression == 0 && !anyNonZeroAlpha {
            for idx in 0..<pixels { rgba[idx * 4 + 3] = 255 }
        }
        return JPEGCodec.DecodedRGBAImage(width: width, height: height, rgba: rgba, dpiX: dpiX, dpiY: dpiY)
    }

    private static func readPalette(
        _ bytes: [UInt8], dibSize: Int, bpp: Int, clrUsed: Int, pixelOffset: Int
    ) throws(OfficeError) -> [(UInt8, UInt8, UInt8)] {
        guard bpp <= 8 else { return [] }
        let (entrySize, maxEntries) = (dibSize == 12 ? 3 : 4, 1 << bpp)
        let count = (clrUsed > 0 && clrUsed <= maxEntries) ? clrUsed : maxEntries
        let palStart = 14 + dibSize
        guard palStart + count * entrySize <= pixelOffset else {
            throw .unsupportedMediaFormat("BMP palette overlaps pixel array")
        }
        var pal = [(UInt8, UInt8, UInt8)]()
        pal.reserveCapacity(maxEntries)
        for idx in 0..<count {
            let off = palStart + idx * entrySize
            pal.append((bytes[off + 2], bytes[off + 1], bytes[off]))
        }
        while pal.count < maxEntries { pal.append((0, 0, 0)) }
        return pal
    }

    private static func unpackBMPRow(
        _ bytes: [UInt8], rowStart: Int, width: Int, bpp: Int, compression: UInt32,
        masks: ChannelMasks, palette: [(UInt8, UInt8, UInt8)], dstRow: Int, rgba: inout [UInt8], anyAlpha: inout Bool
    ) {
        for dx in 0..<width {
            let dOff = dstRow + dx * 4
            switch bpp {
            case 24:
                let sOff = rowStart + dx * 3
                (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (bytes[sOff + 2], bytes[sOff + 1], bytes[sOff], 255)
            case 32 where compression == 0:
                let sOff = rowStart + dx * 4
                let alpha = bytes[sOff + 3]
                if alpha != 0 { anyAlpha = true }
                (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (bytes[sOff + 2], bytes[sOff + 1], bytes[sOff], alpha)
            case 32:
                let px = u32LE(bytes, rowStart + dx * 4)
                let alpha = masks.aMask != 0 ? extractChannel(px, masks.aMask) : 255
                (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (
                    extractChannel(px, masks.rMask), extractChannel(px, masks.gMask), extractChannel(px, masks.bMask), alpha
                )
            case 16:
                let px = UInt32(u16LE(bytes, rowStart + dx * 2))
                let alpha = masks.aMask != 0 ? extractChannel(px, masks.aMask) : 255
                (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (
                    extractChannel(px, masks.rMask), extractChannel(px, masks.gMask), extractChannel(px, masks.bMask), alpha
                )
            case 8:
                let clr = palette[Int(bytes[rowStart + dx])]
                (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (clr.0, clr.1, clr.2, 255)
            case 4:
                let raw = bytes[rowStart + (dx >> 1)]
                let clr = palette[(dx & 1) == 0 ? Int(raw >> 4) : Int(raw & 0x0F)]
                (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (clr.0, clr.1, clr.2, 255)
            default:
                let clr = palette[Int((bytes[rowStart + (dx >> 3)] >> UInt8(7 - (dx & 7))) & 1)]
                (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (clr.0, clr.1, clr.2, 255)
            }
        }
    }

    @inline(__always)
    private static func extractChannel(_ pixel: UInt32, _ mask: UInt32) -> UInt8 {
        guard mask != 0 else { return 0 }
        let shift = mask.trailingZeroBitCount
        let maxVal = mask >> shift
        let raw = (pixel & mask) >> shift
        return UInt8(clamping: (UInt64(raw) * 255 + UInt64(maxVal / 2)) / UInt64(maxVal))
    }

    @inline(__always)
    private static func u16LE(_ buf: [UInt8], _ off: Int) -> UInt16 { UInt16(buf[off]) | (UInt16(buf[off + 1]) << 8) }

    @inline(__always)
    private static func u32LE(_ buf: [UInt8], _ off: Int) -> UInt32 {
        UInt32(buf[off]) | (UInt32(buf[off + 1]) << 8) | (UInt32(buf[off + 2]) << 16) | (UInt32(buf[off + 3]) << 24)
    }

    @inline(__always)
    private static func i32LE(_ buf: [UInt8], _ off: Int) -> Int32 { Int32(bitPattern: u32LE(buf, off)) }
}
