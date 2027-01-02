import Foundation
import SwiftOfficeCore
#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import ImageIO
#endif

extension ImageAsset {
    /// Deterministic lowercase hexadecimal SHA-256 digest of `data`, computed in pure Swift.
    package var sha256Hex: String {
        SHA256Hasher.hashHex(data)
    }

    /// Reads format, size and orientation from the header, without decoding the picture.
    ///
    /// Throws `OfficeError.unsupportedPicture` for data that is not a known picture, and `.limitExceeded`
    /// for one that is too large.
    public func inspectMetadata(limits: SecurityLimits = .standard) throws -> ImageMetadata {
        try metadata(limits: limits)
    }

    package func metadata(limits: SecurityLimits = .standard) throws(OfficeError) -> ImageMetadata {
        if limits.maxEntryUncompressedSize > 0 && data.count > limits.maxEntryUncompressedSize {
            throw OfficeError.limitExceeded(
                "Image data size (\(data.count) bytes) exceeds limit (\(limits.maxEntryUncompressedSize) bytes)"
            )
        }
        guard !data.isEmpty else {
            throw OfficeError.unsupportedPicture("Image data is empty")
        }

        return try data.withTypedUnsafeBytes { (rawBuffer: UnsafeRawBufferPointer) throws(OfficeError) -> ImageMetadata in
            let reader = MediaByteReader(buffer: rawBuffer)
            let metadata = try MediaHeaderParser.parse(reader: reader)
            try Self.validateDimensions(
                width: metadata.pixelWidth,
                height: metadata.pixelHeight,
                limits: limits
            )
            return metadata
        }
    }

    /// The software painters can decode fewer formats than an Office package can store.
    func decodedForRendering() -> JPEGCodec.DecodedRGBAImage? {
        guard let metadata = try? metadata() else { return nil }
        switch metadata.format {
        case .png, .jpeg, .bmp:
            return try? JPEGCodec.decodeToRGBA(data)
        case .gif, .tiff, .webp, .heic, .svg:
            #if canImport(ImageIO) && canImport(CoreGraphics)
            guard let converted = try? normalizeWithImageIO(
                metadata: metadata, maxPixelDimension: nil, jpegQuality: 0.9, limits: .standard
            ) else { return nil }
            return try? JPEGCodec.decodeToRGBA(converted.asset.data)
            #else
            return nil
            #endif
        case .emf, .wmf, .unknown:
            return nil
        }
    }

    /// Normalizes the asset into an upright, natively embeddable OOXML image.
    ///
    /// Returns `(self, metadata)` untouched when the image is already natively embeddable, upright
    /// (`exifOrientation == 1`), and within `maxPixelDimension`.
    package func normalizedForEmbedding(
        maxPixelDimension: Int? = nil,
        jpegQuality: Double = 0.9,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> (asset: ImageAsset, metadata: ImageMetadata) {
        let metadata = try metadata(limits: limits)
        if metadata.format == .emf || metadata.format == .wmf {
            return (self, metadata)
        }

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
        return try normalizeWithImageIO(
            metadata: metadata,
            maxPixelDimension: maxPixelDimension,
            jpegQuality: jpegQuality,
            limits: limits
        )
        #else
        return try normalizeInPureSwift(
            metadata: metadata,
            maxPixelDimension: maxPixelDimension,
            exceedsMaxDimension: exceedsMaxDimension,
            jpegQuality: jpegQuality,
            limits: limits
        )
        #endif
    }

    #if canImport(ImageIO) && canImport(CoreGraphics)
    private func normalizeWithImageIO(
        metadata: ImageMetadata,
        maxPixelDimension: Int?,
        jpegQuality: Double,
        limits: SecurityLimits
    ) throws(OfficeError) -> (asset: ImageAsset, metadata: ImageMetadata) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw .unsupportedPicture("Format \(metadata.format.rawValue) could not be decoded for normalization")
        }

        let sourceMax = max(metadata.pixelWidth, metadata.pixelHeight)
        let targetMaxPixelSize = maxPixelDimension.map { min(sourceMax, max(1, $0)) } ?? sourceMax
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: targetMaxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            throw .unsupportedPicture("Failed to rasterize \(metadata.format.rawValue) image for embedding")
        }

        let encodeAsPNG = shouldEncodeAsPNG(source: source, metadata: metadata)
        let targetFormat: ImageFormat = encodeAsPNG ? .png : .jpeg
        let uti: CFString = encodeAsPNG ? "public.png" as CFString : "public.jpeg" as CFString
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(mutableData as CFMutableData, uti, 1, nil) else {
            throw .systemFailure("Failed to create image encoder for \(targetFormat.rawValue)")
        }

        let swapAxes = (5...8).contains(metadata.exifOrientation)
        var destProperties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: swapAxes ? metadata.dpiY : metadata.dpiX,
            kCGImagePropertyDPIHeight: swapAxes ? metadata.dpiX : metadata.dpiY,
            kCGImagePropertyOrientation: 1
        ]
        if !encodeAsPNG {
            let clampedQuality = min(max(jpegQuality.isFinite ? jpegQuality : 0.9, 0.0), 1.0)
            destProperties[kCGImageDestinationLossyCompressionQuality] = clampedQuality
        }

        CGImageDestinationAddImage(destination, cgImage, destProperties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw .systemFailure("Failed to finalize normalized \(targetFormat.rawValue) image")
        }

        let updatedFileName = rewrittenFileName(for: targetFormat)
        let normalizedAsset = ImageAsset(
            data: mutableData as Data,
            formatHint: targetFormat,
            suggestedFileName: updatedFileName
        )
        let normalizedMetadata = try normalizedAsset.metadata(limits: limits)
        return (normalizedAsset, normalizedMetadata)
    }

    private static let pngPreferredFormats: Set<ImageFormat> = [.png, .gif, .webp, .bmp, .tiff]

    private func shouldEncodeAsPNG(source: CGImageSource, metadata: ImageMetadata) -> Bool {
        if Self.pngPreferredFormats.contains(metadata.format) { return true }
        if metadata.format == .jpeg { return false }
        let sourceProps = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        if let propAlpha = (sourceProps?[kCGImagePropertyHasAlpha] as? NSNumber)?.boolValue {
            return propAlpha
        }
        guard let rawImage = CGImageSourceCreateImageAtIndex(
            source, 0, [kCGImageSourceShouldCache: false] as CFDictionary
        ) else { return false }
        let alphaMasks: Set<CGImageAlphaInfo> = [.first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly]
        return alphaMasks.contains(rawImage.alphaInfo)
    }
    #endif

    private func rewrittenFileName(for targetFormat: ImageFormat) -> String? {
        guard let existing = suggestedFileName, !existing.isEmpty else { return nil }
        let base = (existing as NSString).deletingPathExtension
        return base.isEmpty ? nil : "\(base).\(targetFormat.fileExtension)"
    }

    private func normalizeInPureSwift(
        metadata: ImageMetadata,
        maxPixelDimension: Int?,
        exceedsMaxDimension: Bool,
        jpegQuality: Double,
        limits: SecurityLimits
    ) throws(OfficeError) -> (asset: ImageAsset, metadata: ImageMetadata) {
        if !metadata.format.isNativelyEmbeddable {
            throw .unsupportedPicture(
                "Format \(metadata.format.rawValue) requires conversion to PNG or JPEG on non-Apple platforms"
            )
        }
        if metadata.format == .png, let maxPixelDimension, exceedsMaxDimension {
            let decoded = try JPEGCodec.decodeToRGBA(data, limits: limits)
            let resized = Self.downsampleRGBA(decoded, maxPixelDimension: maxPixelDimension)
            let encoded = try PNGCodec.encodeRGBA(
                width: resized.width,
                height: resized.height,
                rgba: resized.rgba,
                dpiX: resized.dpiX,
                dpiY: resized.dpiY
            )
            let normalizedAsset = ImageAsset(data: encoded, formatHint: .png, suggestedFileName: suggestedFileName)
            let normalizedMetadata = try normalizedAsset.metadata(limits: limits)
            return (normalizedAsset, normalizedMetadata)
        }
        if metadata.format == .jpeg, metadata.exifOrientation != 1 || exceedsMaxDimension {
            var decoded = try JPEGCodec.decodeToRGBA(data, limits: limits)
            if let maxPixelDimension, max(decoded.width, decoded.height) > max(1, maxPixelDimension) {
                decoded = Self.downsampleRGBA(decoded, maxPixelDimension: maxPixelDimension)
            }
            let encoded = try JPEGCodec.encodeRGBA(
                width: decoded.width,
                height: decoded.height,
                rgba: decoded.rgba,
                quality: jpegQuality,
                dpiX: max(1, Int(decoded.dpiX.rounded())),
                dpiY: max(1, Int(decoded.dpiY.rounded()))
            )
            let normalizedAsset = ImageAsset(
                data: encoded,
                formatHint: .jpeg,
                suggestedFileName: rewrittenFileName(for: .jpeg) ?? suggestedFileName
            )
            let normalizedMetadata = try normalizedAsset.metadata(limits: limits)
            return (normalizedAsset, normalizedMetadata)
        }
        return (self, metadata)
    }

    private static func downsampleRGBA(
        _ image: JPEGCodec.DecodedRGBAImage,
        maxPixelDimension: Int
    ) -> JPEGCodec.DecodedRGBAImage {
        let cap = max(1, maxPixelDimension)
        let scale = Double(cap) / Double(max(image.width, image.height))
        guard scale < 1.0 else { return image }
        let dstW = max(1, Int((Double(image.width) * scale).rounded()))
        let dstH = max(1, Int((Double(image.height) * scale).rounded()))
        var out = [UInt8](repeating: 0, count: dstW * dstH * 4)
        let xScale = Double(image.width) / Double(dstW)
        let yScale = Double(image.height) / Double(dstH)
        for dy in 0..<dstH {
            let sy = min(image.height - 1, Int((Double(dy) + 0.5) * yScale))
            for dx in 0..<dstW {
                let sx = min(image.width - 1, Int((Double(dx) + 0.5) * xScale))
                let sOff = (sy * image.width + sx) * 4
                let dOff = (dy * dstW + dx) * 4
                out[dOff] = image.rgba[sOff]
                out[dOff + 1] = image.rgba[sOff + 1]
                out[dOff + 2] = image.rgba[sOff + 2]
                out[dOff + 3] = image.rgba[sOff + 3]
            }
        }
        return JPEGCodec.DecodedRGBAImage(
            width: dstW,
            height: dstH,
            rgba: out,
            dpiX: image.dpiX,
            dpiY: image.dpiY
        )
    }

    /// Computes the resolved DrawingML frame and `a:srcRect` crop percentages for `placement`.
    package static func computePlacement(
        imageSize: (width: Int, height: Int),
        dpi: (x: Double, y: Double),
        targetFrame: OfficeFrame,
        placement: ImagePlacement,
        manualCrop: ImageCrop
    ) -> (frame: OfficeFrame, crop: ImageCrop) {
        let imgW = Double(max(1, imageSize.width))
        let imgH = Double(max(1, imageSize.height))
        let dpiX = (dpi.x.isFinite && dpi.x > 0) ? dpi.x : 96.0
        let dpiY = (dpi.y.isFinite && dpi.y > 0) ? dpi.y : 96.0
        let visH = max(1.0, 100.0 - manualCrop.leadingPercent - manualCrop.trailingPercent)
        let visV = max(1.0, 100.0 - manualCrop.topPercent - manualCrop.bottomPercent)

        switch placement {
        case .stretch:
            return (targetFrame, manualCrop)
        case .center:
            let emuPerInch = Double(Length.emusPerInch)
            let nativeW = Length.emu(Int64(((imgW * (visH / 100.0)) * emuPerInch / dpiX).rounded()))
            let nativeH = Length.emu(Int64(((imgH * (visV / 100.0)) * emuPerInch / dpiY).rounded()))
            let cx = Length.emu(targetFrame.x.emu + (targetFrame.width.emu - nativeW.emu) / 2)
            let cy = Length.emu(targetFrame.y.emu + (targetFrame.height.emu - nativeH.emu) / 2)
            return (OfficeFrame(x: cx, y: cy, width: nativeW, height: nativeH), manualCrop)
        case .fit:
            return computeFitPlacement(
                imgW: imgW, imgH: imgH, dpiX: dpiX, dpiY: dpiY,
                visHFrac: visH / 100.0, visVFrac: visV / 100.0,
                targetFrame: targetFrame, manualCrop: manualCrop
            )
        case .fill:
            return computeFillPlacement(
                imgW: imgW, imgH: imgH, dpiX: dpiX, dpiY: dpiY,
                visHPercent: visH, visVPercent: visV,
                targetFrame: targetFrame, manualCrop: manualCrop
            )
        }
    }

    private static func computeFitPlacement(
        imgW: Double, imgH: Double, dpiX: Double, dpiY: Double,
        visHFrac: Double, visVFrac: Double,
        targetFrame: OfficeFrame, manualCrop: ImageCrop
    ) -> (frame: OfficeFrame, crop: ImageCrop) {
        guard targetFrame.width > .zero, targetFrame.height > .zero else { return (targetFrame, manualCrop) }
        let targetW = Double(targetFrame.width.emu)
        let targetH = Double(targetFrame.height.emu)
        let sourceAspect = ((imgW * visHFrac) / dpiX) / ((imgH * visVFrac) / dpiY)
        let targetAspect = targetW / targetH

        let fittedW: Length
        let fittedH: Length
        if sourceAspect >= targetAspect {
            fittedW = targetFrame.width
            fittedH = targetFrame.width * (1 / sourceAspect)
        } else {
            fittedH = targetFrame.height
            fittedW = targetFrame.height * sourceAspect
        }
        let x = Length.emu(targetFrame.x.emu + (targetFrame.width.emu - fittedW.emu) / 2)
        let y = Length.emu(targetFrame.y.emu + (targetFrame.height.emu - fittedH.emu) / 2)
        return (OfficeFrame(x: x, y: y, width: fittedW, height: fittedH), manualCrop)
    }

    private static func computeFillPlacement(
        imgW: Double, imgH: Double, dpiX: Double, dpiY: Double,
        visHPercent: Double, visVPercent: Double,
        targetFrame: OfficeFrame, manualCrop: ImageCrop
    ) -> (frame: OfficeFrame, crop: ImageCrop) {
        guard targetFrame.width > .zero, targetFrame.height > .zero else { return (targetFrame, manualCrop) }
        let targetW = Double(targetFrame.width.emu)
        let targetH = Double(targetFrame.height.emu)
        let sourceAspect = ((imgW * (visHPercent / 100.0)) / dpiX) / ((imgH * (visVPercent / 100.0)) / dpiY)
        let targetAspect = targetW / targetH

        if abs(sourceAspect - targetAspect) <= 1e-9 {
            return (targetFrame, manualCrop)
        } else if sourceAspect > targetAspect {
            let keepRatio = min(max(targetAspect / sourceAspect, 0.0), 1.0)
            let extra = 0.5 * (1.0 - keepRatio) * visHPercent
            let crop = ImageCrop(
                leadingPercent: manualCrop.leadingPercent + extra,
                topPercent: manualCrop.topPercent,
                trailingPercent: manualCrop.trailingPercent + extra,
                bottomPercent: manualCrop.bottomPercent
            )
            return (targetFrame, crop)
        } else {
            let keepRatio = min(max(sourceAspect / targetAspect, 0.0), 1.0)
            let extra = 0.5 * (1.0 - keepRatio) * visVPercent
            let crop = ImageCrop(
                leadingPercent: manualCrop.leadingPercent,
                topPercent: manualCrop.topPercent + extra,
                trailingPercent: manualCrop.trailingPercent,
                bottomPercent: manualCrop.bottomPercent + extra
            )
            return (targetFrame, crop)
        }
    }

    private static func validateDimensions(
        width: Int,
        height: Int,
        limits: SecurityLimits
    ) throws(OfficeError) {
        guard width > 0, height > 0 else {
            throw .unsupportedPicture("Invalid image dimensions \(width)x\(height)")
        }
        if limits.maxImageDimension > 0 && (width > limits.maxImageDimension || height > limits.maxImageDimension) {
            throw .limitExceeded(
                "Image dimensions \(width)x\(height) exceed maximum allowed dimension \(limits.maxImageDimension)"
            )
        }
        let (pixelCount, overflow) = width.multipliedReportingOverflow(by: height)
        if overflow || (limits.maxImagePixels > 0 && pixelCount > limits.maxImagePixels) {
            throw .limitExceeded(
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

    private struct SHA256State {
        var h0: UInt32 = 0x6a09e667
        var h1: UInt32 = 0xbb67ae85
        var h2: UInt32 = 0x3c6ef372
        var h3: UInt32 = 0xa54ff53a
        var h4: UInt32 = 0x510e527f
        var h5: UInt32 = 0x9b05688c
        var h6: UInt32 = 0x1f83d9ab
        var h7: UInt32 = 0x5be0cd19
    }

    package static func hashHex(_ data: Data) -> String {
        var state = SHA256State()
        var w = [UInt32](repeating: 0, count: 64)

        data.withTypedUnsafeBytes { (rawBuffer: UnsafeRawBufferPointer) in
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
            tail.withTypedUnsafeBytes { (tailBuf: UnsafeRawBufferPointer) in
                processBlock(tailBuf, offset: 0, state: &state, schedule: &w)
                if tailLen == 128 {
                    processBlock(tailBuf, offset: 64, state: &state, schedule: &w)
                }
            }
        }

        let words = [
            state.h0, state.h1, state.h2, state.h3,
            state.h4, state.h5, state.h6, state.h7
        ]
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
        state: inout SHA256State,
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

        var (a, b, c, d) = (state.h0, state.h1, state.h2, state.h3)
        var (e, f, g, h) = (state.h4, state.h5, state.h6, state.h7)
        for i in 0..<64 {
            let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
            let ch = (e & f) ^ ((~e) & g)
            let temp1 = h &+ s1 &+ ch &+ k[i] &+ w[i]
            let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let temp2 = s0 &+ maj

            h = g; g = f; f = e
            e = d &+ temp1
            d = c; c = b; b = a
            a = temp1 &+ temp2
        }

        state.h0 = state.h0 &+ a; state.h1 = state.h1 &+ b
        state.h2 = state.h2 &+ c; state.h3 = state.h3 &+ d
        state.h4 = state.h4 &+ e; state.h5 = state.h5 &+ f
        state.h6 = state.h6 &+ g; state.h7 = state.h7 &+ h
    }

    @inline(__always)
    private static func rotr(_ value: UInt32, _ bits: UInt32) -> UInt32 {
        (value >> bits) | (value << (32 - bits))
    }
}
