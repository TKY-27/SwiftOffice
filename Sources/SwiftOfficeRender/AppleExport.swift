import SwiftOfficeCore
#if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO

extension OfficePage {
    /// Draws the page as an sRGB picture for SwiftUI, UIKit or AppKit. `scale` is in pixels for each point: 1 gives 72
    /// dpi, independent of the display.
    ///
    /// Throws `OfficeError.invalidArgument` when a side would be 0 or more than 16,384 pixels, or the picture would have more
    /// than 32 million pixels, and `.invalidContent` for a page without a size.
    public func render(scale: Double = 2) throws -> CGImage {
        guard size.width > .zero, size.height > .zero else { throw OfficeError.invalidPageSize }
        let width = (size.width.points * scale).rounded()
        let height = (size.height.points * scale).rounded()
        guard (1...16384).contains(width), (1...16384).contains(height),
              width * height <= 32_000_000 else { throw OfficeError.invalidImageSize }

        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: Int(width),
                  height: Int(height),
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { throw OfficeError.encodingFailed }
        context.scaleBy(x: width / size.width.points, y: height / size.height.points)
        try draw(in: context, linkRecorder: nil)
        guard let image = context.makeImage() else { throw OfficeError.encodingFailed }
        return image
    }

    /// Draws the page so that its longer side has `maxPixelSize` pixels.
    public func thumbnail(maxPixelSize: Int = 320) throws -> CGImage {
        let longest = max(size.width.points, size.height.points)
        return try render(scale: Double(maxPixelSize) / longest)
    }

    fileprivate func draw(in context: CGContext, linkRecorder: ApplePDFLinkRecorder?) throws {
        let elements = try drawingElements()
        context.translateBy(x: 0, y: size.height.points)
        context.scaleBy(x: 1, y: -1)
        AppleDrawing(context: context, theme: theme, linkRecorder: linkRecorder).draw(elements)
    }

    func imageData(format: OfficeExportFormat) throws -> Data {
        let type: String
        let scale: Double
        var properties: [CFString: Any] = [:]
        switch format.kind {
        case .png(let factor):
            scale = factor
            type = "public.png"
        case .jpeg(let factor, let quality):
            guard (0...1).contains(quality) else { throw OfficeError.invalidQuality }
            scale = factor
            type = "public.jpeg"
            properties[kCGImageDestinationLossyCompressionQuality] = quality
        default:
            throw OfficeError.encodingFailed
        }
        let image = try render(scale: scale)
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil)
        else { throw OfficeError.encodingFailed }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw OfficeError.encodingFailed }
        return data as Data
    }
}
#endif
