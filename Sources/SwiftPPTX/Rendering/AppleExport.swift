#if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO

extension Presentation {
    /// Render a slide in an sRGB bitmap suitable for SwiftUI, UIKit or AppKit.
    /// Scale is measured in pixels per slide point, independent of display density.
    public func renderSlide(at index: Int, scale: Double = 2) throws -> CGImage {
        guard slides.indices.contains(index) else { throw SlideExportError.slideOutOfRange(index) }
        guard slideSize.width > .zero, slideSize.height > .zero else { throw SlideExportError.invalidSlideSize }
        let width = (slideSize.width.points * scale).rounded()
        let height = (slideSize.height.points * scale).rounded()
        guard (1...16384).contains(width), (1...16384).contains(height),
              width * height <= 32_000_000 else { throw SlideExportError.invalidImageSize }

        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(width), height: Int(height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw SlideExportError.encodingFailed }
        context.scaleBy(x: width / slideSize.width.points, y: height / slideSize.height.points)
        try drawSlide(at: index, in: context)
        guard let image = context.makeImage() else { throw SlideExportError.encodingFailed }
        return image
    }

    /// Render directly at thumbnail resolution. The longer edge is maxPixelSize.
    public func thumbnail(at index: Int, maxPixelSize: Int = 320) throws -> CGImage {
        let longest = max(slideSize.width.points, slideSize.height.points)
        return try renderSlide(at: index, scale: Double(maxPixelSize) / longest)
    }

    private func drawSlide(at index: Int, in context: CGContext) throws {
        let elements = try drawingElements(at: index)
        context.translateBy(x: 0, y: slideSize.height.points)
        context.scaleBy(x: 1, y: -1)
        AppleDrawing(context: context, theme: theme).draw(elements)
    }

    func pdfData(_ indices: Range<Int>) throws -> Data {
        guard slideSize.width > .zero, slideSize.height > .zero else { throw SlideExportError.invalidSlideSize }
        var rect = CGRect(x: 0, y: 0, width: slideSize.width.points, height: slideSize.height.points)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &rect, nil)
        else { throw SlideExportError.encodingFailed }
        for index in indices {
            try autoreleasepool {
                context.beginPDFPage(nil)
                defer { context.endPDFPage() }
                try drawSlide(at: index, in: context)
            }
        }
        context.closePDF()
        return data as Data
    }

    func imageData(at index: Int, format: SlideExportFormat) throws -> Data {
        let type: String
        let scale: Double
        var properties: [CFString: Any] = [:]
        switch format {
        case .png(let factor):
            scale = factor
            type = "public.png"
        case .jpeg(let factor, let quality):
            guard (0...1).contains(quality) else { throw SlideExportError.invalidQuality }
            scale = factor
            type = "public.jpeg"
            properties[kCGImageDestinationLossyCompressionQuality] = quality
        default: throw SlideExportError.encodingFailed
        }
        let image = try renderSlide(at: index, scale: scale)
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil)
        else { throw SlideExportError.encodingFailed }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw SlideExportError.encodingFailed }
        return data as Data
    }
}
#endif
