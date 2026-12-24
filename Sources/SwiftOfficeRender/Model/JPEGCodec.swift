import Foundation
import SwiftOfficeCore

package enum JPEGCodec: Sendable {
    package struct DecodedRGBAImage: Sendable, Equatable {
        package let width: Int
        package let height: Int
        package let rgba: [UInt8]
        package let dpiX: Double
        package let dpiY: Double

        package init(width: Int, height: Int, rgba: [UInt8], dpiX: Double = 72, dpiY: Double = 72) {
            self.width = width
            self.height = height
            self.rgba = rgba
            self.dpiX = dpiX
            self.dpiY = dpiY
        }
    }

    static let maxRasterAxis = 16_384
    static let maxRasterPixels = 32_000_000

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

    package static func decodeToRGBA(
        _ data: Data,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> DecodedRGBAImage {
        if data.count > limits.maxEntryUncompressedSize {
            throw .limitExceeded("Image byte size exceeds security limits")
        }
        guard data.count >= 4 else { throw .unsupportedPicture("Image payload is too short") }
        let sIdx = data.startIndex
        let (b0, b1) = (data[sIdx], data[sIdx + 1])
        if data.count >= 8, b0 == 0x89, b1 == 0x50, data[sIdx + 2] == 0x4E, data[sIdx + 3] == 0x47,
           data[sIdx + 4] == 0x0D, data[sIdx + 5] == 0x0A, data[sIdx + 6] == 0x1A, data[sIdx + 7] == 0x0A {
            return try decodePNGToRGBA(data, limits: limits)
        }
        if b0 == 0xFF, b1 == 0xD8 { return try JPEGDecoderEngine.decode([UInt8](data), limits: limits) }
        if b0 == 0x42, b1 == 0x4D { return try BMPDecoderEngine.decode([UInt8](data), limits: limits) }
        throw .unsupportedPicture("Unsupported raster image format")
    }

    package static func encodeRGBA(
        width: Int,
        height: Int,
        rgba: [UInt8],
        quality: Double = 0.9,
        dpiX: Int = 72,
        dpiY: Int = 72
    ) throws(OfficeError) -> Data {
        guard width >= 1, height >= 1 else { throw .unsupportedPicture("JPEG dimensions must be positive") }
        guard width <= maxRasterAxis, height <= maxRasterAxis else {
            throw .limitExceeded("JPEG dimensions exceed 16384 pixels")
        }
        let (pixelCount, pxOv) = width.multipliedReportingOverflow(by: height)
        guard !pxOv, pixelCount <= maxRasterPixels else {
            throw .limitExceeded("JPEG pixel count exceeds 32,000,000 pixels")
        }
        let (expectedBytes, byteOv) = pixelCount.multipliedReportingOverflow(by: 4)
        guard !byteOv, rgba.count == expectedBytes else {
            throw .unsupportedPicture("RGBA buffer length does not match width * height * 4")
        }

        let safeQ = quality.isFinite ? min(1.0, max(0.01, quality)) : 0.9
        let use444 = safeQ >= 0.85
        let lumQ = scaleQuantTable(baseLuminanceQuant, quality: safeQ)
        let chrQ = scaleQuantTable(baseChrominanceQuant, quality: safeQ)

        var out = [UInt8]()
        out.reserveCapacity(min(expectedBytes, max(1_024, pixelCount / 2)))
        appendJFIFHeaders(
            width: width,
            height: height,
            dpiX: UInt16(clamping: max(1, min(65_535, dpiX))),
            dpiY: UInt16(clamping: max(1, min(65_535, dpiY))),
            use444: use444,
            lumQuant: lumQ,
            chrQuant: chrQ,
            into: &out
        )
        let planes = convertRGBAToYCbCrOverWhite(rgba: rgba, pixelCount: pixelCount)
        encodeScanData(
            planes: planes,
            width: width,
            height: height,
            use444: use444,
            lumQ: lumQ,
            chrQ: chrQ,
            into: &out
        )
        out.append(contentsOf: [0xFF, 0xD9])
        return Data(out)
    }

    static func validateDimensions(width: Int, height: Int, limits: SecurityLimits) throws(OfficeError) -> Int {
        guard width >= 1, height >= 1 else { throw .unsupportedPicture("Image dimensions must be positive") }
        let maxDim = min(maxRasterAxis, limits.maxImageDimension)
        guard width <= maxDim, height <= maxDim else {
            throw .limitExceeded("Image dimensions exceed security limits")
        }
        let (pixels, pxOv) = width.multipliedReportingOverflow(by: height)
        guard !pxOv, pixels <= min(maxRasterPixels, limits.maxImagePixels) else {
            throw .limitExceeded("Image pixel count exceeds security limits")
        }
        let (rgbaCount, byteOv) = pixels.multipliedReportingOverflow(by: 4)
        guard !byteOv, rgbaCount <= limits.maxEntryUncompressedSize else {
            throw .limitExceeded("Decoded RGBA buffer exceeds security limits")
        }
        return pixels
    }

    /// Transforms an RGBA image according to EXIF orientation `1...8`, swapping dimensions and DPI for `5...8`.
    package static func applyExifOrientation(
        _ image: DecodedRGBAImage,
        orientation: Int
    ) -> DecodedRGBAImage {
        guard (2...8).contains(orientation), image.width > 0, image.height > 0 else {
            return image
        }
        let srcW = image.width
        let srcH = image.height
        let swapAxes = orientation >= 5
        let dstW = swapAxes ? srcH : srcW
        let dstH = swapAxes ? srcW : srcH
        var out = [UInt8](repeating: 255, count: dstW * dstH * 4)

        for dy in 0..<dstH {
            for dx in 0..<dstW {
                let (sx, sy): (Int, Int)
                switch orientation {
                case 2: (sx, sy) = (srcW - 1 - dx, dy)
                case 3: (sx, sy) = (srcW - 1 - dx, srcH - 1 - dy)
                case 4: (sx, sy) = (dx, srcH - 1 - dy)
                case 5: (sx, sy) = (dy, dx)
                case 6: (sx, sy) = (dy, srcH - 1 - dx)
                case 7: (sx, sy) = (srcW - 1 - dy, srcH - 1 - dx)
                case 8: (sx, sy) = (srcW - 1 - dy, dx)
                default: (sx, sy) = (dx, dy)
                }
                let sOff = (sy * srcW + sx) * 4
                let dOff = (dy * dstW + dx) * 4
                out[dOff] = image.rgba[sOff]
                out[dOff + 1] = image.rgba[sOff + 1]
                out[dOff + 2] = image.rgba[sOff + 2]
                out[dOff + 3] = image.rgba[sOff + 3]
            }
        }
        return DecodedRGBAImage(
            width: dstW,
            height: dstH,
            rgba: out,
            dpiX: swapAxes ? image.dpiY : image.dpiX,
            dpiY: swapAxes ? image.dpiX : image.dpiY
        )
    }
}

// MARK: - JPEG Encoder and DCT Helpers

extension JPEGCodec {
    private static func appendJFIFHeaders(
        width: Int,
        height: Int,
        dpiX: UInt16,
        dpiY: UInt16,
        use444: Bool,
        lumQuant: [Int],
        chrQuant: [Int],
        into out: inout [UInt8]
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
        let dhtByteCount: Int = tables.reduce(2) { (acc: Int, table: (UInt8, [UInt8], [UInt8])) -> Int in
            acc + 1 + table.1.count + table.2.count
        }
        let dhtLen = UInt16(dhtByteCount)
        out.append(contentsOf: [0xFF, 0xC4, UInt8(dhtLen >> 8), UInt8(dhtLen & 0xFF)])
        for (hdr, bits, vals) in tables {
            out.append(hdr)
            out.append(contentsOf: bits)
            out.append(contentsOf: vals)
        }
        out.append(contentsOf: [0xFF, 0xDA, 0x00, 0x0C, 0x03, 0x01, 0x00, 0x02, 0x11, 0x03, 0x11, 0x00, 0x3F, 0x00])
    }

    private static func convertRGBAToYCbCrOverWhite(
        rgba: [UInt8],
        pixelCount: Int
    ) -> (y: [Double], cb: [Double], cr: [Double]) {
        var yPlane = [Double](repeating: 0, count: pixelCount)
        var cbPlane = [Double](repeating: 0, count: pixelCount)
        var crPlane = [Double](repeating: 0, count: pixelCount)
        for idx in 0..<pixelCount {
            let base = idx * 4
            let (rawR, rawG, rawB, rawA) = (
                Int(rgba[base]), Int(rgba[base + 1]), Int(rgba[base + 2]), Int(rgba[base + 3])
            )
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
        width: Int,
        height: Int,
        use444: Bool,
        lumQ: [Int],
        chrQ: [Int],
        into out: inout [UInt8]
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
                            extractBlock8x8(
                                planes.y, width: width, height: height,
                                ox: mx * 16 + subX * 8, oy: my * 16 + subY * 8, into: &block
                            )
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

    private static func decodePNGToRGBA(_ data: Data, limits: SecurityLimits) throws(OfficeError) -> DecodedRGBAImage {
        let decoded = try PNGCodec.decode(data, limits: limits)
        let pixels = try validateDimensions(width: decoded.width, height: decoded.height, limits: limits)
        let comps = decoded.colorComponents
        guard comps == 1 || comps == 3 else {
            throw .unsupportedPicture("Unsupported PNG channel count: \(comps)")
        }
        guard decoded.colorData.count >= pixels * comps else {
            throw .unsupportedPicture("Truncated PNG color data")
        }
        if let alpha = decoded.alphaData, alpha.count < pixels {
            throw .unsupportedPicture("Truncated PNG alpha data")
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
        let meta = try? ImageAsset(data: data).metadata(limits: limits)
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

    private static func extractBlock8x8(
        _ plane: [Double], width: Int, height: Int, ox: Int, oy: Int, into block: inout [Double]
    ) {
        for dy in 0..<8 {
            let rowBase = min(height - 1, oy + dy) * width
            let dstBase = dy * 8
            for dx in 0..<8 { block[dstBase + dx] = plane[rowBase + min(width - 1, ox + dx)] }
        }
    }

    private static func extractBox2x2Block8x8(
        _ plane: [Double], width: Int, height: Int, ox: Int, oy: Int, into block: inout [Double]
    ) {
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

    static func forwardDCT8x8(_ block: inout [Double], scratch: inout [Double]) {
        for row in 0..<8 { fdct1DStrided(block, base: row * 8, stride: 1, into: &scratch) }
        for col in 0..<8 { fdct1DStrided(scratch, base: col, stride: 8, into: &block) }
    }

    static func inverseDCT8x8(
        coeffs: UnsafeBufferPointer<Int16>,
        quant: [Int],
        scratch: inout [Double],
        output: inout [UInt8]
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
    static func clampByte(_ val: Double) -> UInt8 {
        val <= 0.0 ? 0 : (val >= 255.0 ? 255 : UInt8(val + 0.5))
    }

    private static func encodeBlock(
        _ block: inout [Double],
        _ scratch: inout [Double],
        _ zz: inout [Int],
        _ quant: [Int],
        _ prevDC: Int,
        _ dcTable: HuffmanEncoderTable,
        _ acTable: HuffmanEncoderTable,
        _ writer: inout StuffedBitWriter,
        _ out: inout [UInt8]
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
