import Foundation
import SwiftOfficeCore
#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import ImageIO
#endif

extension ImageAsset {
    /// Deterministic lowercase hexadecimal SHA-256 digest of `data`, computed in pure Swift.
    public var sha256Hex: String {
        SHA256Hasher.hashHex(data)
    }

    /// Parses image container headers without decoding pixels and validates dimensions against `limits`.
    ///
    /// Raw coded dimensions are reported in `pixelWidth` and `pixelHeight` alongside `exifOrientation` (`1...8`).
    /// Call `normalizedForEmbedding(maxPixelDimension:jpegQuality:limits:)` to bake non-upright orientations
    /// into upright pixel data (`exifOrientation == 1`) with swapped visual dimensions for orientations `5...8`.
    public func inspectMetadata(limits: SecurityLimits = .standard) throws(OfficeError) -> ImageMetadata {
        if limits.maxEntryUncompressedSize > 0 && data.count > limits.maxEntryUncompressedSize {
            throw .securityLimitExceeded(
                "Image data size (\(data.count) bytes) exceeds limit (\(limits.maxEntryUncompressedSize) bytes)"
            )
        }
        guard !data.isEmpty else {
            throw .unsupportedMediaFormat("Image data is empty")
        }

        return try data.withTypedUnsafeBytes { rawBuffer throws(OfficeError) -> ImageMetadata in
            let reader = ByteReader(buffer: rawBuffer)
            let metadata = try MediaHeaderParser.parse(reader: reader)
            try Self.validateDimensions(
                width: metadata.pixelWidth,
                height: metadata.pixelHeight,
                limits: limits
            )
            return metadata
        }
    }

    /// Normalizes the asset into an upright, natively embeddable OOXML image (PNG or JPEG).
    ///
    /// Returns `(self, metadata)` untouched when the image is already natively embeddable, upright
    /// (`exifOrientation == 1`), and within `maxPixelDimension`.
    public func normalizedForEmbedding(
        maxPixelDimension: Int? = nil,
        jpegQuality: Double = 0.9,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> (asset: ImageAsset, metadata: ImageMetadata) {
        let metadata = try inspectMetadata(limits: limits)
        let exceedsMaxDimension: Bool
        if let maxPixelDimension {
            exceedsMaxDimension = max(metadata.pixelWidth, metadata.pixelHeight) > max(1, maxPixelDimension)
        } else {
            exceedsMaxDimension = false
        }

        if metadata.format.isNativelyEmbeddable && metadata.exifOrientation == 1 && !exceedsMaxDimension {
            return (self, metadata)
        }

        #if canImport(ImageIO) && canImport(CoreGraphics)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw .unsupportedMediaFormat("Format \(metadata.format.rawValue) could not be decoded for normalization")
        }

        let sourceMax = max(metadata.pixelWidth, metadata.pixelHeight)
        let targetMaxPixelSize: Int
        if let maxPixelDimension {
            targetMaxPixelSize = min(sourceMax, max(1, maxPixelDimension))
        } else {
            targetMaxPixelSize = sourceMax
        }

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: targetMaxPixelSize
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            throw .unsupportedMediaFormat("Failed to rasterize \(metadata.format.rawValue) image for embedding")
        }

        let sourceProps = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let hasAlpha: Bool
        if let propAlpha = (sourceProps?[kCGImagePropertyHasAlpha] as? NSNumber)?.boolValue {
            hasAlpha = propAlpha
        } else if metadata.format == .jpeg {
            hasAlpha = false
        } else if let rawImage = CGImageSourceCreateImageAtIndex(
            source,
            0,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ) {
            let alpha = rawImage.alphaInfo
            hasAlpha = alpha == .first || alpha == .last || alpha == .premultipliedFirst
                || alpha == .premultipliedLast || alpha == .alphaOnly
        } else {
            hasAlpha = false
        }
        let encodeAsPNG = hasAlpha
            || metadata.format == .png
            || metadata.format == .gif
            || metadata.format == .webp
            || metadata.format == .bmp
            || metadata.format == .tiff

        let targetFormat: ImageFormat = encodeAsPNG ? .png : .jpeg
        let uti: CFString = encodeAsPNG ? "public.png" as CFString : "public.jpeg" as CFString
        let mutableData = NSMutableData()

        guard let destination = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            uti,
            1,
            nil
        ) else {
            throw .ioError("Failed to create image encoder for \(targetFormat.rawValue)")
        }

        var destProperties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: metadata.dpiX,
            kCGImagePropertyDPIHeight: metadata.dpiY,
            kCGImagePropertyOrientation: 1
        ]
        if !encodeAsPNG {
            let clampedQuality = min(max(jpegQuality.isFinite ? jpegQuality : 0.9, 0.0), 1.0)
            destProperties[kCGImageDestinationLossyCompressionQuality] = clampedQuality
        }

        CGImageDestinationAddImage(destination, cgImage, destProperties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw .ioError("Failed to finalize normalized \(targetFormat.rawValue) image")
        }

        let updatedFileName: String?
        if let existing = suggestedFileName, !existing.isEmpty {
            let base = (existing as NSString).deletingPathExtension
            updatedFileName = base.isEmpty ? nil : "\(base).\(targetFormat.fileExtension)"
        } else {
            updatedFileName = nil
        }

        let normalizedAsset = ImageAsset(
            data: mutableData as Data,
            formatHint: targetFormat,
            suggestedFileName: updatedFileName
        )
        let normalizedMetadata = try normalizedAsset.inspectMetadata(limits: limits)
        return (normalizedAsset, normalizedMetadata)
        #else
        if !metadata.format.isNativelyEmbeddable {
            throw .unsupportedMediaFormat(
                "Format \(metadata.format.rawValue) requires conversion to PNG or JPEG on non-Apple platforms"
            )
        }
        if metadata.format == .png, let maxPixelDimension, exceedsMaxDimension {
            let decoded = try PNGCodec.decode(data, limits: limits)
            let scale = Double(max(1, maxPixelDimension)) / Double(max(decoded.width, decoded.height))
            let dstW = max(1, Int((Double(decoded.width) * scale).rounded()))
            let dstH = max(1, Int((Double(decoded.height) * scale).rounded()))
            let resizedRGBA = Self.downsamplePNG(decoded: decoded, targetWidth: dstW, targetHeight: dstH)
            let encoded = try PNGCodec.encodeRGBA(width: dstW, height: dstH, rgba: resizedRGBA)
            let normalizedAsset = ImageAsset(data: encoded, formatHint: .png, suggestedFileName: suggestedFileName)
            let normalizedMetadata = try normalizedAsset.inspectMetadata(limits: limits)
            return (normalizedAsset, normalizedMetadata)
        }
        return (self, metadata)
        #endif
    }

    #if !(canImport(ImageIO) && canImport(CoreGraphics))
    private static func downsamplePNG(decoded: PNGDecodedImage, targetWidth: Int, targetHeight: Int) -> [UInt8] {
        let srcW = decoded.width
        let srcH = decoded.height
        let colorBytes = Array(decoded.colorData)
        let alphaBytes = decoded.alphaData.map(Array.init)
        var srcRGBA = [UInt8](repeating: 255, count: srcW * srcH * 4)
        for idx in 0..<(srcW * srcH) {
            if decoded.colorComponents == 3 {
                srcRGBA[idx * 4] = colorBytes[idx * 3]
                srcRGBA[idx * 4 + 1] = colorBytes[idx * 3 + 1]
                srcRGBA[idx * 4 + 2] = colorBytes[idx * 3 + 2]
            } else {
                let g = colorBytes[idx]
                srcRGBA[idx * 4] = g
                srcRGBA[idx * 4 + 1] = g
                srcRGBA[idx * 4 + 2] = g
            }
            if let alpha = alphaBytes {
                srcRGBA[idx * 4 + 3] = alpha[idx]
            }
        }
        var out = [UInt8](repeating: 0, count: targetWidth * targetHeight * 4)
        let xScale = Double(srcW) / Double(targetWidth)
        let yScale = Double(srcH) / Double(targetHeight)
        for dy in 0..<targetHeight {
            let sy = min(srcH - 1, Int((Double(dy) + 0.5) * yScale))
            for dx in 0..<targetWidth {
                let sx = min(srcW - 1, Int((Double(dx) + 0.5) * xScale))
                let sOff = (sy * srcW + sx) * 4
                let dOff = (dy * targetWidth + dx) * 4
                out[dOff] = srcRGBA[sOff]
                out[dOff + 1] = srcRGBA[sOff + 1]
                out[dOff + 2] = srcRGBA[sOff + 2]
                out[dOff + 3] = srcRGBA[sOff + 3]
            }
        }
        return out
    }
    #endif

    /// Computes the resolved DrawingML frame and `a:srcRect` crop percentages for `placement`.
    public static func computePlacement(
        imageSize: (width: Int, height: Int),
        dpi: (x: Double, y: Double),
        targetFrame: SlideFrame,
        placement: ImagePlacement,
        manualCrop: ImageCrop
    ) -> (frame: SlideFrame, crop: ImageCrop) {
        let imgW = Double(max(1, imageSize.width))
        let imgH = Double(max(1, imageSize.height))
        let dpiX = (dpi.x.isFinite && dpi.x > 0) ? dpi.x : 96.0
        let dpiY = (dpi.y.isFinite && dpi.y > 0) ? dpi.y : 96.0

        let visibleHorizPercent = max(1.0, 100.0 - manualCrop.leadingPercent - manualCrop.trailingPercent)
        let visibleVertPercent = max(1.0, 100.0 - manualCrop.topPercent - manualCrop.bottomPercent)
        let visibleHorizFrac = visibleHorizPercent / 100.0
        let visibleVertFrac = visibleVertPercent / 100.0

        switch placement {
        case .stretch:
            return (targetFrame, manualCrop)

        case .center:
            let emuPerInch = Double(Length.emusPerInch)
            let nativeW = Length.emu(Int64(((imgW * visibleHorizFrac) * emuPerInch / dpiX).rounded()))
            let nativeH = Length.emu(Int64(((imgH * visibleVertFrac) * emuPerInch / dpiY).rounded()))
            let centeredX = Length.emu(targetFrame.x.emu + (targetFrame.width.emu - nativeW.emu) / 2)
            let centeredY = Length.emu(targetFrame.y.emu + (targetFrame.height.emu - nativeH.emu) / 2)
            let frame = SlideFrame(x: centeredX, y: centeredY, width: nativeW, height: nativeH)
            return (frame, manualCrop)

        case .fit:
            guard targetFrame.width > .zero, targetFrame.height > .zero else {
                return (targetFrame, manualCrop)
            }
            let targetW = Double(targetFrame.width.emu)
            let targetH = Double(targetFrame.height.emu)
            let sourceAspect = ((imgW * visibleHorizFrac) / dpiX) / ((imgH * visibleVertFrac) / dpiY)
            let targetAspect = targetW / targetH

            let fittedW: Length
            let fittedH: Length
            if sourceAspect >= targetAspect {
                fittedW = targetFrame.width
                fittedH = Length.emu(Int64((targetW / sourceAspect).rounded()))
            } else {
                fittedH = targetFrame.height
                fittedW = Length.emu(Int64((targetH * sourceAspect).rounded()))
            }
            let x = Length.emu(targetFrame.x.emu + (targetFrame.width.emu - fittedW.emu) / 2)
            let y = Length.emu(targetFrame.y.emu + (targetFrame.height.emu - fittedH.emu) / 2)
            return (SlideFrame(x: x, y: y, width: fittedW, height: fittedH), manualCrop)

        case .fill:
            guard targetFrame.width > .zero, targetFrame.height > .zero else {
                return (targetFrame, manualCrop)
            }
            let targetW = Double(targetFrame.width.emu)
            let targetH = Double(targetFrame.height.emu)
            let sourceAspect = ((imgW * visibleHorizFrac) / dpiX) / ((imgH * visibleVertFrac) / dpiY)
            let targetAspect = targetW / targetH

            if abs(sourceAspect - targetAspect) <= 1e-9 {
                return (targetFrame, manualCrop)
            } else if sourceAspect > targetAspect {
                let keepRatio = min(max(targetAspect / sourceAspect, 0.0), 1.0)
                let extraEachSide = 0.5 * (1.0 - keepRatio) * visibleHorizPercent
                let crop = ImageCrop(
                    leadingPercent: manualCrop.leadingPercent + extraEachSide,
                    topPercent: manualCrop.topPercent,
                    trailingPercent: manualCrop.trailingPercent + extraEachSide,
                    bottomPercent: manualCrop.bottomPercent
                )
                return (targetFrame, crop)
            } else {
                let keepRatio = min(max(sourceAspect / targetAspect, 0.0), 1.0)
                let extraEachSide = 0.5 * (1.0 - keepRatio) * visibleVertPercent
                let crop = ImageCrop(
                    leadingPercent: manualCrop.leadingPercent,
                    topPercent: manualCrop.topPercent + extraEachSide,
                    trailingPercent: manualCrop.trailingPercent,
                    bottomPercent: manualCrop.bottomPercent + extraEachSide
                )
                return (targetFrame, crop)
            }
        }
    }

    private static func validateDimensions(
        width: Int,
        height: Int,
        limits: SecurityLimits
    ) throws(OfficeError) {
        guard width > 0, height > 0 else {
            throw .unsupportedMediaFormat("Invalid image dimensions \(width)x\(height)")
        }
        if limits.maxImageDimension > 0 && (width > limits.maxImageDimension || height > limits.maxImageDimension) {
            throw .securityLimitExceeded(
                "Image dimensions \(width)x\(height) exceed maximum allowed dimension \(limits.maxImageDimension)"
            )
        }
        let (pixelCount, overflow) = width.multipliedReportingOverflow(by: height)
        if overflow || (limits.maxImagePixels > 0 && pixelCount > limits.maxImagePixels) {
            throw .securityLimitExceeded(
                "Image pixel count (\(width)x\(height)) exceeds maximum allowed (\(limits.maxImagePixels) pixels)"
            )
        }
    }
}

// MARK: - Zero-Copy Streaming SHA-256

package enum SHA256Hasher {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]

    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    package static func hashHex(_ data: Data) -> String {
        var state: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) = (
            0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
            0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
        )
        var w = [UInt32](repeating: 0, count: 64)

        data.withUnsafeBytes { rawBuffer in
            let byteCount = rawBuffer.count
            let fullBlockLimit = (byteCount / 64) * 64
            var blockOffset = 0
            while blockOffset < fullBlockLimit {
                processBlock(rawBuffer, offset: blockOffset, state: &state, schedule: &w)
                blockOffset += 64
            }

            let remainder = byteCount - fullBlockLimit
            let tailLen = remainder < 56 ? 64 : 128
            var tail = [UInt8](repeating: 0, count: tailLen)
            for idx in 0..<remainder {
                tail[idx] = rawBuffer[fullBlockLimit + idx]
            }
            tail[remainder] = 0x80
            let bitLength = UInt64(byteCount) &* 8
            for idx in 0..<8 {
                tail[tailLen - 8 + idx] = UInt8((bitLength >> (56 - idx * 8)) & 0xFF)
            }
            tail.withUnsafeBytes { tailBuf in
                processBlock(tailBuf, offset: 0, state: &state, schedule: &w)
                if tailLen == 128 {
                    processBlock(tailBuf, offset: 64, state: &state, schedule: &w)
                }
            }
        }

        let words = [state.0, state.1, state.2, state.3, state.4, state.5, state.6, state.7]
        var hexBytes = [UInt8]()
        hexBytes.reserveCapacity(64)
        for word in words {
            for shift in stride(from: 28, through: 0, by: -4) {
                let nibble = Int((word >> UInt32(shift)) & 0x0F)
                hexBytes.append(hexDigits[nibble])
            }
        }
        return String(decoding: hexBytes, as: UTF8.self)
    }

    @inline(__always)
    private static func processBlock(
        _ buffer: UnsafeRawBufferPointer,
        offset: Int,
        state: inout (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32),
        schedule w: inout [UInt32]
    ) {
        for i in 0..<16 {
            let idx = offset + i * 4
            w[i] = (UInt32(buffer[idx]) << 24)
                | (UInt32(buffer[idx + 1]) << 16)
                | (UInt32(buffer[idx + 2]) << 8)
                | UInt32(buffer[idx + 3])
        }
        for i in 16..<64 {
            let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
            let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
        }

        var a = state.0
        var b = state.1
        var c = state.2
        var d = state.3
        var e = state.4
        var f = state.5
        var g = state.6
        var h = state.7

        for i in 0..<64 {
            let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
            let ch = (e & f) ^ ((~e) & g)
            let temp1 = h &+ s1 &+ ch &+ k[i] &+ w[i]
            let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let temp2 = s0 &+ maj

            h = g
            g = f
            f = e
            e = d &+ temp1
            d = c
            c = b
            b = a
            a = temp1 &+ temp2
        }

        state.0 = state.0 &+ a
        state.1 = state.1 &+ b
        state.2 = state.2 &+ c
        state.3 = state.3 &+ d
        state.4 = state.4 &+ e
        state.5 = state.5 &+ f
        state.6 = state.6 &+ g
        state.7 = state.7 &+ h
    }

    @inline(__always)
    private static func rotr(_ value: UInt32, _ bits: UInt32) -> UInt32 {
        (value >> bits) | (value << (32 - bits))
    }
}

// MARK: - Bounds-Checked Binary Reader

private struct ByteReader {
    let base: UnsafeRawBufferPointer
    let startOffset: Int
    let count: Int

    init(buffer: UnsafeRawBufferPointer, startOffset: Int = 0, count: Int? = nil) {
        self.base = buffer
        let clampedStart = min(max(startOffset, 0), buffer.count)
        self.startOffset = clampedStart
        let maxRemaining = buffer.count - clampedStart
        if let count {
            self.count = min(max(count, 0), maxRemaining)
        } else {
            self.count = maxRemaining
        }
    }

    func slice(offset: Int, length: Int) -> ByteReader? {
        guard offset >= 0, length >= 0, offset <= count, length <= count - offset else {
            return nil
        }
        return ByteReader(buffer: base, startOffset: startOffset + offset, count: length)
    }

    func u8(at offset: Int) -> UInt8? {
        guard offset >= 0, offset < count else { return nil }
        return base[startOffset + offset]
    }

    func u16BE(at offset: Int) -> UInt16? {
        guard offset >= 0, offset <= count - 2 else { return nil }
        let idx = startOffset + offset
        return (UInt16(base[idx]) << 8) | UInt16(base[idx + 1])
    }

    func u16LE(at offset: Int) -> UInt16? {
        guard offset >= 0, offset <= count - 2 else { return nil }
        let idx = startOffset + offset
        return UInt16(base[idx]) | (UInt16(base[idx + 1]) << 8)
    }

    func u24LE(at offset: Int) -> Int? {
        guard offset >= 0, offset <= count - 3 else { return nil }
        let idx = startOffset + offset
        return Int(base[idx]) | (Int(base[idx + 1]) << 8) | (Int(base[idx + 2]) << 16)
    }

    func u32BE(at offset: Int) -> UInt32? {
        guard offset >= 0, offset <= count - 4 else { return nil }
        let idx = startOffset + offset
        return (UInt32(base[idx]) << 24)
            | (UInt32(base[idx + 1]) << 16)
            | (UInt32(base[idx + 2]) << 8)
            | UInt32(base[idx + 3])
    }

    func u32LE(at offset: Int) -> UInt32? {
        guard offset >= 0, offset <= count - 4 else { return nil }
        let idx = startOffset + offset
        return UInt32(base[idx])
            | (UInt32(base[idx + 1]) << 8)
            | (UInt32(base[idx + 2]) << 16)
            | (UInt32(base[idx + 3]) << 24)
    }

    func u64BE(at offset: Int) -> UInt64? {
        guard let hi = u32BE(at: offset), let lo = u32BE(at: offset + 4) else { return nil }
        return (UInt64(hi) << 32) | UInt64(lo)
    }

    func matches(_ expected: [UInt8], at offset: Int = 0) -> Bool {
        guard offset >= 0, offset <= count, expected.count <= count - offset else {
            return false
        }
        for i in 0..<expected.count where base[startOffset + offset + i] != expected[i] {
            return false
        }
        return true
    }

    func ascii(at offset: Int, count length: Int) -> String? {
        guard offset >= 0, length >= 0, offset <= count, length <= count - offset else {
            return nil
        }
        let sub = UnsafeRawBufferPointer(
            rebasing: base[(startOffset + offset)..<(startOffset + offset + length)]
        )
        return String(decoding: sub, as: UTF8.self)
    }
}

// MARK: - Container Header Parsers

private enum MediaHeaderParser {
    private static let maxSegmentIterations = 1_000
    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let gif87a: [UInt8] = [0x47, 0x49, 0x46, 0x38, 0x37, 0x61]
    private static let gif89a: [UInt8] = [0x47, 0x49, 0x46, 0x38, 0x39, 0x61]

    private static let tagIHDR: UInt32 = 0x49484452 // "IHDR"
    private static let tagPHYs: UInt32 = 0x70485973 // "pHYs"
    private static let tagIDAT: UInt32 = 0x49444154 // "IDAT"
    private static let tagIEND: UInt32 = 0x49454E44 // "IEND"
    private static let tagRIFF: UInt32 = 0x52494646 // "RIFF"
    private static let tagWEBP: UInt32 = 0x57454250 // "WEBP"
    private static let tagVP8X: UInt32 = 0x56503858 // "VP8X"
    private static let tagVP8L: UInt32 = 0x5650384C // "VP8L"
    private static let tagVP8S: UInt32 = 0x56503820 // "VP8 "
    private static let tagEXIF: UInt32 = 0x45584946 // "EXIF"
    private static let tagFtyp: UInt32 = 0x66747970 // "ftyp"
    private static let tagMeta: UInt32 = 0x6D657461 // "meta"
    private static let tagPitm: UInt32 = 0x7069746D // "pitm"
    private static let tagIprp: UInt32 = 0x69707270 // "iprp"
    private static let tagIpco: UInt32 = 0x6970636F // "ipco"
    private static let tagIpma: UInt32 = 0x69706D61 // "ipma"
    private static let tagIspe: UInt32 = 0x69737065 // "ispe"
    private static let tagIrot: UInt32 = 0x69726F74 // "irot"

    private static let heicBrands: Set<UInt32> = [
        0x68656963, // "heic"
        0x68656978, // "heix"
        0x6D696631, // "mif1"
        0x68657663, // "hevc"
        0x68657678, // "hevx"
        0x6D736631  // "msf1"
    ]

    static func parse(reader: ByteReader) throws(OfficeError) -> ImageMetadata {
        if reader.matches(pngSignature) {
            return try parsePNG(reader)
        }
        if reader.matches([0xFF, 0xD8]) {
            return try parseJPEG(reader)
        }
        if reader.matches(gif87a) || reader.matches(gif89a) {
            return try parseGIF(reader)
        }
        if reader.matches([0x42, 0x4D]) {
            return try parseBMP(reader)
        }
        if reader.matches([0x49, 0x49, 0x2A, 0x00]) || reader.matches([0x4D, 0x4D, 0x00, 0x2A]) {
            return try parseTIFF(reader)
        }
        if reader.u32BE(at: 0) == tagRIFF && reader.u32BE(at: 8) == tagWEBP {
            return try parseWebP(reader)
        }
        if isHEICContainer(reader) {
            return try parseHEIC(reader)
        }
        if let svgMeta = try parseSVGIfApplicable(reader) {
            return svgMeta
        }
        throw .unsupportedMediaFormat("Unrecognized or unsupported image header")
    }

    // MARK: PNG

    private static func parsePNG(_ reader: ByteReader) throws(OfficeError) -> ImageMetadata {
        guard reader.count >= 33 else {
            throw .unsupportedMediaFormat("Truncated PNG header")
        }

        var width: Int?
        var height: Int?
        var dpiX = 96.0
        var dpiY = 96.0
        var offset = 8

        for iteration in 0..<maxSegmentIterations {
            guard offset + 12 <= reader.count,
                  let len32 = reader.u32BE(at: offset),
                  let chunkTag = reader.u32BE(at: offset + 4)
            else {
                if width != nil { break }
                throw .unsupportedMediaFormat("Malformed PNG chunk header")
            }

            guard len32 <= UInt32(Int32.max) else {
                throw .unsupportedMediaFormat("PNG chunk length exceeds specification maximum")
            }
            let chunkLen = Int(len32)
            guard chunkLen <= reader.count - (offset + 12) else {
                if width != nil { break }
                throw .unsupportedMediaFormat("Truncated PNG chunk")
            }

            let payloadOffset = offset + 8
            if iteration == 0 {
                guard chunkTag == tagIHDR, chunkLen >= 13,
                      let w32 = reader.u32BE(at: payloadOffset),
                      let h32 = reader.u32BE(at: payloadOffset + 4),
                      w32 > 0, h32 > 0,
                      w32 <= UInt32(Int32.max), h32 <= UInt32(Int32.max)
                else {
                    throw .unsupportedMediaFormat("PNG missing valid initial IHDR chunk")
                }
                width = Int(w32)
                height = Int(h32)
            } else if chunkTag == tagPHYs && chunkLen == 9 {
                if let ppuX = reader.u32BE(at: payloadOffset),
                   let ppuY = reader.u32BE(at: payloadOffset + 4),
                   let unit = reader.u8(at: payloadOffset + 8),
                   unit == 1 {
                    if ppuX > 0 { dpiX = Double(ppuX) * 0.0254 }
                    if ppuY > 0 { dpiY = Double(ppuY) * 0.0254 }
                }
            } else if chunkTag == tagIDAT || chunkTag == tagIEND {
                break
            }

            offset += 12 + chunkLen
            if offset >= reader.count { break }
        }

        guard let w = width, let h = height else {
            throw .unsupportedMediaFormat("PNG missing IHDR dimensions")
        }
        return ImageMetadata(format: .png, pixelWidth: w, pixelHeight: h, dpiX: dpiX, dpiY: dpiY)
    }

    // MARK: JPEG

    private static func parseJPEG(_ reader: ByteReader) throws(OfficeError) -> ImageMetadata {
        var width: Int?
        var height: Int?
        var dpiX = 96.0
        var dpiY = 96.0
        var hasJFIFDensity = false
        var orientation = 1

        var offset = 2
        for _ in 0..<maxSegmentIterations {
            guard offset < reader.count else { break }
            guard reader.u8(at: offset) == 0xFF else { break }

            while offset < reader.count, reader.u8(at: offset) == 0xFF {
                offset += 1
            }
            guard let marker = reader.u8(at: offset) else { break }
            offset += 1

            if marker == 0x00 || marker == 0xD9 || marker == 0xDA {
                break
            }
            if marker == 0xD8 || marker == 0x01 || (0xD0...0xD7).contains(marker) {
                continue
            }

            guard let segLen16 = reader.u16BE(at: offset), segLen16 >= 2 else {
                throw .unsupportedMediaFormat("Malformed JPEG segment length")
            }
            let payloadLength = Int(segLen16) - 2
            let payloadStart = offset + 2
            guard let payload = reader.slice(offset: payloadStart, length: payloadLength) else {
                if width != nil { break }
                throw .unsupportedMediaFormat("Truncated JPEG segment")
            }

            if marker == 0xE0 {
                if payload.count >= 12,
                   payload.matches([0x4A, 0x46, 0x49, 0x46, 0x00], at: 0),
                   let units = payload.u8(at: 7),
                   let xDen = payload.u16BE(at: 8),
                   let yDen = payload.u16BE(at: 10),
                   xDen > 0, yDen > 0 {
                    if units == 1 {
                        dpiX = Double(xDen)
                        dpiY = Double(yDen)
                        hasJFIFDensity = true
                    } else if units == 2 {
                        dpiX = Double(xDen) * 2.54
                        dpiY = Double(yDen) * 2.54
                        hasJFIFDensity = true
                    }
                }
            } else if marker == 0xE1 {
                if payload.count >= 14,
                   payload.matches([0x45, 0x78, 0x69, 0x66, 0x00, 0x00], at: 0),
                   let tiffSlice = payload.slice(offset: 6, length: payload.count - 6),
                   let tiffInfo = try? parseTIFFFields(tiffSlice, requireDimensions: false) {
                    orientation = tiffInfo.orientation
                    if !hasJFIFDensity, let rx = tiffInfo.dpiX, let ry = tiffInfo.dpiY {
                        dpiX = rx
                        dpiY = ry
                    }
                }
            } else if isSOFMarker(marker) {
                guard payload.count >= 5,
                      let h16 = payload.u16BE(at: 1),
                      let w16 = payload.u16BE(at: 3),
                      w16 > 0, h16 > 0
                else {
                    throw .unsupportedMediaFormat("Malformed JPEG SOF segment")
                }
                width = Int(w16)
                height = Int(h16)
            }

            offset = payloadStart + payloadLength
        }

        guard let w = width, let h = height else {
            throw .unsupportedMediaFormat("JPEG missing SOF frame dimensions")
        }
        return ImageMetadata(
            format: .jpeg,
            pixelWidth: w,
            pixelHeight: h,
            dpiX: dpiX,
            dpiY: dpiY,
            exifOrientation: orientation
        )
    }

    private static func isSOFMarker(_ marker: UInt8) -> Bool {
        switch marker {
        case 0xC0...0xC3, 0xC5...0xC7, 0xC9...0xCB, 0xCD...0xCF:
            return true
        default:
            return false
        }
    }

    // MARK: GIF

    private static func parseGIF(_ reader: ByteReader) throws(OfficeError) -> ImageMetadata {
        guard reader.count >= 10,
              let w16 = reader.u16LE(at: 6),
              let h16 = reader.u16LE(at: 8),
              w16 > 0, h16 > 0
        else {
            throw .unsupportedMediaFormat("Malformed GIF logical screen descriptor")
        }
        return ImageMetadata(format: .gif, pixelWidth: Int(w16), pixelHeight: Int(h16))
    }

    // MARK: BMP

    private static func parseBMP(_ reader: ByteReader) throws(OfficeError) -> ImageMetadata {
        guard reader.count >= 22,
              let dibSize = reader.u32LE(at: 14)
        else {
            throw .unsupportedMediaFormat("Truncated BMP header")
        }

        var width = 0
        var height = 0
        var dpiX = 96.0
        var dpiY = 96.0

        if dibSize == 12 {
            guard reader.count >= 22,
                  let w16 = reader.u16LE(at: 18),
                  let h16 = reader.u16LE(at: 20)
            else {
                throw .unsupportedMediaFormat("Truncated BMP OS/2 core header")
            }
            width = Int(w16)
            height = Int(h16)
        } else if dibSize >= 16 {
            guard reader.count >= 26,
                  let rawW32 = reader.u32LE(at: 18),
                  let rawH32 = reader.u32LE(at: 22)
            else {
                throw .unsupportedMediaFormat("Truncated BMP DIB info header")
            }
            let signedW = Int32(bitPattern: rawW32)
            let signedH = Int32(bitPattern: rawH32)
            guard signedW > 0, signedH != 0, signedH != Int32.min else {
                throw .unsupportedMediaFormat("Invalid BMP dimensions")
            }
            width = Int(signedW)
            height = Int(abs(signedH))

            if dibSize >= 40, reader.count >= 46,
               let xPPM32 = reader.u32LE(at: 38),
               let yPPM32 = reader.u32LE(at: 42) {
                let xPPM = Int32(bitPattern: xPPM32)
                let yPPM = Int32(bitPattern: yPPM32)
                if xPPM > 0 { dpiX = Double(xPPM) * 0.0254 }
                if yPPM > 0 { dpiY = Double(yPPM) * 0.0254 }
            }
        } else {
            throw .unsupportedMediaFormat("Unsupported BMP DIB header size \(dibSize)")
        }

        return ImageMetadata(format: .bmp, pixelWidth: width, pixelHeight: height, dpiX: dpiX, dpiY: dpiY)
    }

    // MARK: TIFF

    private struct TIFFParsedFields {
        var width: Int?
        var height: Int?
        var orientation: Int = 1
        var dpiX: Double?
        var dpiY: Double?
    }

    private static func parseTIFF(_ reader: ByteReader) throws(OfficeError) -> ImageMetadata {
        let parsed = try parseTIFFFields(reader, requireDimensions: true)
        guard let w = parsed.width, let h = parsed.height else {
            throw .unsupportedMediaFormat("TIFF IFD0 missing ImageWidth or ImageLength")
        }
        return ImageMetadata(
            format: .tiff,
            pixelWidth: w,
            pixelHeight: h,
            dpiX: parsed.dpiX ?? 96.0,
            dpiY: parsed.dpiY ?? 96.0,
            exifOrientation: parsed.orientation
        )
    }

    private static func parseTIFFFields(
        _ reader: ByteReader,
        requireDimensions: Bool
    ) throws(OfficeError) -> TIFFParsedFields {
        let isLittleEndian: Bool
        if reader.matches([0x49, 0x49, 0x2A, 0x00]) {
            isLittleEndian = true
        } else if reader.matches([0x4D, 0x4D, 0x00, 0x2A]) {
            isLittleEndian = false
        } else {
            throw .unsupportedMediaFormat("Invalid TIFF byte-order header")
        }

        func readU16(at offset: Int) -> UInt16? {
            isLittleEndian ? reader.u16LE(at: offset) : reader.u16BE(at: offset)
        }

        func readU32(at offset: Int) -> UInt32? {
            isLittleEndian ? reader.u32LE(at: offset) : reader.u32BE(at: offset)
        }

        guard let ifdOffset32 = readU32(at: 4),
              ifdOffset32 >= 8,
              ifdOffset32 <= UInt32(Int32.max)
        else {
            throw .unsupportedMediaFormat("Invalid TIFF IFD0 offset")
        }
        let ifdOffset = Int(ifdOffset32)
        guard ifdOffset <= reader.count - 2,
              let rawEntryCount = readU16(at: ifdOffset)
        else {
            throw .unsupportedMediaFormat("Truncated TIFF IFD0 header")
        }

        let entryCount = min(Int(rawEntryCount), maxSegmentIterations)
        var fields = TIFFParsedFields()
        var xRes: Double?
        var yRes: Double?
        var resUnit: Int = 2

        let entriesStart = ifdOffset + 2
        for i in 0..<entryCount {
            let entryPos = entriesStart + i * 12
            guard entryPos <= reader.count - 12,
                  let tag = readU16(at: entryPos),
                  let fieldType = readU16(at: entryPos + 2),
                  let count = readU32(at: entryPos + 4)
            else {
                if requireDimensions && (fields.width == nil || fields.height == nil) {
                    throw .unsupportedMediaFormat("Truncated TIFF IFD0 entry")
                }
                break
            }

            func readScalarInt() -> Int? {
                guard count >= 1 else { return nil }
                switch fieldType {
                case 1:
                    return reader.u8(at: entryPos + 8).map(Int.init)
                case 3:
                    return readU16(at: entryPos + 8).map(Int.init)
                case 4:
                    guard let v = readU32(at: entryPos + 8), v <= UInt32(Int32.max) else { return nil }
                    return Int(v)
                default:
                    return nil
                }
            }

            func readRational() -> Double? {
                guard fieldType == 5, count >= 1,
                      let valOff32 = readU32(at: entryPos + 8),
                      valOff32 <= UInt32(Int32.max)
                else { return nil }
                let valOff = Int(valOff32)
                guard valOff <= reader.count - 8,
                      let num = readU32(at: valOff),
                      let den = readU32(at: valOff + 4),
                      den > 0
                else { return nil }
                return Double(num) / Double(den)
            }

            switch tag {
            case 0x0100:
                if let v = readScalarInt(), v > 0 { fields.width = v }
            case 0x0101:
                if let v = readScalarInt(), v > 0 { fields.height = v }
            case 0x0112:
                if let v = readScalarInt(), (1...8).contains(v) { fields.orientation = v }
            case 0x011A:
                if let r = readRational(), r > 0 { xRes = r }
            case 0x011B:
                if let r = readRational(), r > 0 { yRes = r }
            case 0x0128:
                if let v = readScalarInt() { resUnit = v }
            default:
                break
            }
        }

        if let rx = xRes, let ry = yRes {
            if resUnit == 2 {
                fields.dpiX = rx
                fields.dpiY = ry
            } else if resUnit == 3 {
                fields.dpiX = rx * 2.54
                fields.dpiY = ry * 2.54
            }
        }

        return fields
    }

    // MARK: WebP

    private static func parseWebP(_ reader: ByteReader) throws(OfficeError) -> ImageMetadata {
        guard reader.count >= 20 else {
            throw .unsupportedMediaFormat("Truncated WebP container")
        }

        var width: Int?
        var height: Int?
        var orientation = 1
        var offset = 12

        for _ in 0..<maxSegmentIterations {
            guard offset <= reader.count - 8,
                  let fourCC = reader.u32BE(at: offset),
                  let chunkLen32 = reader.u32LE(at: offset + 4),
                  chunkLen32 <= UInt32(Int32.max)
            else {
                break
            }

            let chunkLen = Int(chunkLen32)
            let payloadStart = offset + 8
            guard let payload = reader.slice(offset: payloadStart, length: chunkLen) else {
                if width != nil { break }
                throw .unsupportedMediaFormat("Truncated WebP chunk")
            }

            if width == nil {
                if fourCC == tagVP8X {
                    guard payload.count >= 10,
                          let wMinus1 = payload.u24LE(at: 4),
                          let hMinus1 = payload.u24LE(at: 7)
                    else {
                        throw .unsupportedMediaFormat("Malformed WebP VP8X chunk")
                    }
                    width = wMinus1 + 1
                    height = hMinus1 + 1
                } else if fourCC == tagVP8L {
                    guard payload.count >= 5,
                          payload.u8(at: 0) == 0x2F,
                          let bits = payload.u32LE(at: 1)
                    else {
                        throw .unsupportedMediaFormat("Malformed WebP VP8L chunk")
                    }
                    width = Int(bits & 0x3FFF) + 1
                    height = Int((bits >> 14) & 0x3FFF) + 1
                } else if fourCC == tagVP8S {
                    guard payload.count >= 10,
                          let frameTag0 = payload.u8(at: 0),
                          (frameTag0 & 0x01) == 0,
                          payload.matches([0x9D, 0x01, 0x2A], at: 3),
                          let rawW = payload.u16LE(at: 6),
                          let rawH = payload.u16LE(at: 8)
                    else {
                        throw .unsupportedMediaFormat("Malformed WebP VP8 keyframe")
                    }
                    width = Int(rawW & 0x3FFF)
                    height = Int(rawH & 0x3FFF)
                }
            }

            if fourCC == tagEXIF {
                let tiffSlice: ByteReader?
                if payload.matches([0x45, 0x78, 0x69, 0x66, 0x00, 0x00]) {
                    tiffSlice = payload.slice(offset: 6, length: payload.count - 6)
                } else {
                    tiffSlice = payload
                }
                if let tiffSlice, let info = try? parseTIFFFields(tiffSlice, requireDimensions: false) {
                    orientation = info.orientation
                }
            }

            let paddedLen = chunkLen + (chunkLen & 1)
            guard paddedLen <= reader.count - payloadStart else { break }
            offset = payloadStart + paddedLen
        }

        guard let w = width, let h = height else {
            throw .unsupportedMediaFormat("WebP missing VP8/VP8L/VP8X dimensions")
        }
        return ImageMetadata(format: .webp, pixelWidth: w, pixelHeight: h, exifOrientation: orientation)
    }

    // MARK: HEIC (ISO BMFF)

    private static func isHEICContainer(_ reader: ByteReader) -> Bool {
        guard reader.count >= 12,
              reader.u32BE(at: 4) == tagFtyp,
              let boxHeader = readISOBMFFBox(in: reader, at: 0),
              boxHeader.payload.count >= 4
        else {
            return false
        }

        if let majorBrand = boxHeader.payload.u32BE(at: 0), heicBrands.contains(majorBrand) {
            return true
        }
        var off = 8
        var checked = 0
        while off <= boxHeader.payload.count - 4 && checked < 64 {
            if let compat = boxHeader.payload.u32BE(at: off), heicBrands.contains(compat) {
                return true
            }
            off += 4
            checked += 1
        }
        return false
    }

    private struct ISOBMFFBox {
        let type: UInt32
        let payload: ByteReader
        let nextOffset: Int
    }

    private static func readISOBMFFBox(in reader: ByteReader, at offset: Int) -> ISOBMFFBox? {
        guard offset <= reader.count - 8,
              let size32 = reader.u32BE(at: offset),
              let boxType = reader.u32BE(at: offset + 4)
        else {
            return nil
        }

        let headerSize: Int
        let totalSize: Int
        if size32 == 1 {
            guard offset <= reader.count - 16,
                  let size64 = reader.u64BE(at: offset + 8),
                  size64 >= 16,
                  size64 <= UInt64(reader.count - offset)
            else {
                return nil
            }
            headerSize = 16
            totalSize = Int(size64)
        } else if size32 == 0 {
            headerSize = 8
            totalSize = reader.count - offset
        } else {
            guard size32 >= 8, Int(size32) <= reader.count - offset else {
                return nil
            }
            headerSize = 8
            totalSize = Int(size32)
        }

        guard let payload = reader.slice(offset: offset + headerSize, length: totalSize - headerSize) else {
            return nil
        }
        return ISOBMFFBox(type: boxType, payload: payload, nextOffset: offset + totalSize)
    }

    private static func parseHEIC(_ reader: ByteReader) throws(OfficeError) -> ImageMetadata {
        var topOffset = 0
        var metaPayload: ByteReader?

        for _ in 0..<maxSegmentIterations {
            guard topOffset <= reader.count - 8,
                  let box = readISOBMFFBox(in: reader, at: topOffset)
            else {
                break
            }
            if box.type == tagMeta {
                metaPayload = box.payload
                break
            }
            guard box.nextOffset > topOffset else { break }
            topOffset = box.nextOffset
        }

        guard let rawMeta = metaPayload, rawMeta.count >= 12 else {
            throw .unsupportedMediaFormat("HEIC container missing meta box")
        }

        let metaChildren: ByteReader
        if let afterFullBox = rawMeta.slice(offset: 4, length: rawMeta.count - 4),
           readISOBMFFBox(in: afterFullBox, at: 0) != nil {
            metaChildren = afterFullBox
        } else {
            metaChildren = rawMeta
        }

        var primaryItemID: UInt32?
        var iprpPayload: ByteReader?
        var mOff = 0
        for _ in 0..<maxSegmentIterations {
            guard mOff <= metaChildren.count - 8,
                  let box = readISOBMFFBox(in: metaChildren, at: mOff)
            else {
                break
            }
            if box.type == tagPitm, let version = box.payload.u8(at: 0) {
                if version == 0, let id16 = box.payload.u16BE(at: 4) {
                    primaryItemID = UInt32(id16)
                } else if version >= 1, let id32 = box.payload.u32BE(at: 4) {
                    primaryItemID = id32
                }
            } else if box.type == tagIprp {
                iprpPayload = box.payload
            }
            guard box.nextOffset > mOff else { break }
            mOff = box.nextOffset
        }

        guard let iprp = iprpPayload else {
            throw .unsupportedMediaFormat("HEIC meta box missing item properties (iprp)")
        }

        enum PropertyEntry {
            case ispe(width: Int, height: Int)
            case irot(exifOrientation: Int)
            case other
        }

        var properties: [PropertyEntry] = []
        var ipmaPayload: ByteReader?
        var pOff = 0
        for _ in 0..<maxSegmentIterations {
            guard pOff <= iprp.count - 8,
                  let box = readISOBMFFBox(in: iprp, at: pOff)
            else {
                break
            }
            if box.type == tagIpco {
                var cOff = 0
                for _ in 0..<maxSegmentIterations {
                    guard cOff <= box.payload.count - 8,
                          let propBox = readISOBMFFBox(in: box.payload, at: cOff)
                    else {
                        break
                    }
                    if propBox.type == tagIspe,
                       propBox.payload.count >= 12,
                       let w32 = propBox.payload.u32BE(at: 4),
                       let h32 = propBox.payload.u32BE(at: 8),
                       w32 > 0, h32 > 0,
                       w32 <= UInt32(Int32.max), h32 <= UInt32(Int32.max) {
                        properties.append(.ispe(width: Int(w32), height: Int(h32)))
                    } else if propBox.type == tagIrot,
                              let angleByte = propBox.payload.u8(at: 0) {
                        let ccw90 = angleByte & 0x03
                        let exif: Int
                        switch ccw90 {
                        case 1: exif = 8
                        case 2: exif = 3
                        case 3: exif = 6
                        default: exif = 1
                        }
                        properties.append(.irot(exifOrientation: exif))
                    } else {
                        properties.append(.other)
                    }
                    guard propBox.nextOffset > cOff else { break }
                    cOff = propBox.nextOffset
                }
            } else if box.type == tagIpma {
                ipmaPayload = box.payload
            }
            guard box.nextOffset > pOff else { break }
            pOff = box.nextOffset
        }

        var resolvedWidth: Int?
        var resolvedHeight: Int?
        var resolvedOrientation = 1

        if let targetID = primaryItemID, let ipma = ipmaPayload, ipma.count >= 8,
           let version = ipma.u8(at: 0),
           let flagByte3 = ipma.u8(at: 3),
           let entryCount = ipma.u32BE(at: 4) {
            let largeIndex = (flagByte3 & 0x01) != 0
            var cursor = 8
            let cappedEntries = min(Int(min(entryCount, UInt32(maxSegmentIterations))), maxSegmentIterations)
            for _ in 0..<cappedEntries {
                let itemID: UInt32?
                if version < 1 {
                    itemID = ipma.u16BE(at: cursor).map(UInt32.init)
                    cursor += 2
                } else {
                    itemID = ipma.u32BE(at: cursor)
                    cursor += 4
                }
                guard let itemID, let assocCount = ipma.u8(at: cursor) else { break }
                cursor += 1
                for _ in 0..<Int(assocCount) {
                    let propIndex: Int
                    if largeIndex {
                        guard let raw = ipma.u16BE(at: cursor) else { cursor = ipma.count; break }
                        propIndex = Int(raw & 0x7FFF)
                        cursor += 2
                    } else {
                        guard let raw = ipma.u8(at: cursor) else { cursor = ipma.count; break }
                        propIndex = Int(raw & 0x7F)
                        cursor += 1
                    }
                    if itemID == targetID, propIndex >= 1, propIndex <= properties.count {
                        switch properties[propIndex - 1] {
                        case .ispe(let w, let h):
                            resolvedWidth = w
                            resolvedHeight = h
                        case .irot(let o):
                            resolvedOrientation = o
                        case .other:
                            break
                        }
                    }
                }
                if itemID == targetID && resolvedWidth != nil { break }
            }
        }

        if resolvedWidth == nil || resolvedHeight == nil {
            for prop in properties {
                if case .ispe(let w, let h) = prop {
                    if let curW = resolvedWidth, let curH = resolvedHeight {
                        if Int64(w) * Int64(h) > Int64(curW) * Int64(curH) {
                            resolvedWidth = w
                            resolvedHeight = h
                        }
                    } else {
                        resolvedWidth = w
                        resolvedHeight = h
                    }
                } else if case .irot(let o) = prop, resolvedOrientation == 1 {
                    resolvedOrientation = o
                }
            }
        }

        guard let w = resolvedWidth, let h = resolvedHeight else {
            throw .unsupportedMediaFormat("HEIC header missing spatial extents (ispe)")
        }
        return ImageMetadata(format: .heic, pixelWidth: w, pixelHeight: h, exifOrientation: resolvedOrientation)
    }

    // MARK: SVG

    private static func parseSVGIfApplicable(_ reader: ByteReader) throws(OfficeError) -> ImageMetadata? {
        var start = 0
        if reader.matches([0xEF, 0xBB, 0xBF], at: 0) {
            start = 3
        }
        while start < reader.count, start < 1024, let b = reader.u8(at: start) {
            if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                start += 1
            } else {
                break
            }
        }

        let inspectLen = min(reader.count - start, 8192)
        guard inspectLen >= 4,
              let prefix = reader.ascii(at: start, count: inspectLen)
        else {
            return nil
        }

        let lower = prefix.lowercased()
        let startsLikeXMLOrSVG = lower.hasPrefix("<svg")
            || lower.hasPrefix("<?xml")
            || lower.hasPrefix("<!doctype")
            || lower.hasPrefix("<!--")
        guard startsLikeXMLOrSVG, let svgRange = lower.range(of: "<svg") else { return nil }

        let afterSVG = lower[svgRange.upperBound...]
        if let nextChar = afterSVG.first {
            guard nextChar.isWhitespace || nextChar == ">" || nextChar == "/" else {
                return nil
            }
        }

        let fromSVG = prefix[svgRange.lowerBound...]
        let openTag: Substring
        if let closeIdx = fromSVG.firstIndex(of: ">") {
            openTag = fromSVG[...closeIdx]
        } else {
            openTag = fromSVG
        }

        let attrWidth = extractXMLAttribute("width", in: openTag).flatMap(parseSVGLengthInPixels)
        let attrHeight = extractXMLAttribute("height", in: openTag).flatMap(parseSVGLengthInPixels)

        var viewBoxSize: (Double, Double)?
        if let vb = extractXMLAttribute("viewBox", in: openTag) ?? extractXMLAttribute("viewbox", in: openTag) {
            let parts = vb.split { $0.isWhitespace || $0 == "," }.compactMap { Double($0) }
            if parts.count == 4, parts[2] > 0, parts[3] > 0, parts[2].isFinite, parts[3].isFinite {
                viewBoxSize = (parts[2], parts[3])
            }
        }

        let finalW = attrWidth ?? viewBoxSize?.0 ?? 300.0
        let finalH = attrHeight ?? viewBoxSize?.1 ?? 150.0
        guard finalW.isFinite, finalH.isFinite, finalW > 0, finalH > 0,
              finalW <= Double(Int32.max), finalH <= Double(Int32.max)
        else {
            throw .unsupportedMediaFormat("Invalid SVG dimensions")
        }

        return ImageMetadata(
            format: .svg,
            pixelWidth: max(1, Int(finalW.rounded())),
            pixelHeight: max(1, Int(finalH.rounded()))
        )
    }

    private static func extractXMLAttribute(_ name: String, in tag: Substring) -> String? {
        var searchStart = tag.startIndex
        while searchStart < tag.endIndex,
              let range = tag[searchStart...].range(of: name) {
            let beforeOK: Bool
            if range.lowerBound == tag.startIndex {
                beforeOK = false
            } else {
                let prev = tag[tag.index(before: range.lowerBound)]
                beforeOK = prev.isWhitespace || prev == "\"" || prev == "'"
            }

            var cursor = range.upperBound
            while cursor < tag.endIndex && tag[cursor].isWhitespace {
                cursor = tag.index(after: cursor)
            }

            if beforeOK, cursor < tag.endIndex, tag[cursor] == "=" {
                cursor = tag.index(after: cursor)
                while cursor < tag.endIndex && tag[cursor].isWhitespace {
                    cursor = tag.index(after: cursor)
                }
                guard cursor < tag.endIndex, tag[cursor] == "\"" || tag[cursor] == "'" else {
                    return nil
                }
                let quote = tag[cursor]
                let valStart = tag.index(after: cursor)
                if let valEnd = tag[valStart...].firstIndex(of: quote) {
                    return String(tag[valStart..<valEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return nil
            }
            searchStart = range.upperBound
        }
        return nil
    }

    private static func parseSVGLengthInPixels(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, !trimmed.hasSuffix("%"), !trimmed.hasSuffix("em") else {
            return nil
        }

        let units: [(String, Double)] = [
            ("px", 1.0),
            ("pt", 96.0 / 72.0),
            ("pc", 16.0),
            ("in", 96.0),
            ("cm", 96.0 / 2.54),
            ("mm", 96.0 / 25.4)
        ]

        for (suffix, scale) in units where trimmed.hasSuffix(suffix) {
            let numPart = trimmed.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
            if let val = Double(numPart), val.isFinite, val > 0 {
                return val * scale
            }
            return nil
        }

        if let val = Double(trimmed), val.isFinite, val > 0 {
            return val
        }
        return nil
    }
}
