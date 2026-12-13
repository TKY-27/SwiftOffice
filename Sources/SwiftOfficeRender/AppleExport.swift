import SwiftOfficeCore
#if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO

extension OfficePage {
    /// Render a page in an sRGB bitmap suitable for SwiftUI, UIKit or AppKit.
    /// Scale is measured in pixels per slide point, independent of display density.
    public func render(scale: Double = 2) throws -> CGImage {
        guard size.width > .zero, size.height > .zero else { throw OfficeExportError.invalidPageSize }
        let width = (size.width.points * scale).rounded()
        let height = (size.height.points * scale).rounded()
        guard (1...16384).contains(width), (1...16384).contains(height),
              width * height <= 32_000_000 else { throw OfficeExportError.invalidImageSize }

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
        else { throw OfficeExportError.encodingFailed }
        context.scaleBy(x: width / size.width.points, y: height / size.height.points)
        try draw(in: context, linkRecorder: nil)
        guard let image = context.makeImage() else { throw OfficeExportError.encodingFailed }
        return image
    }

    /// Render directly at thumbnail resolution. The longer edge is maxPixelSize.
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
        switch format {
        case .png(let factor):
            scale = factor
            type = "public.png"
        case .jpeg(let factor, let quality):
            guard (0...1).contains(quality) else { throw OfficeExportError.invalidQuality }
            scale = factor
            type = "public.jpeg"
            properties[kCGImageDestinationLossyCompressionQuality] = quality
        default:
            throw OfficeExportError.encodingFailed
        }
        let image = try render(scale: scale)
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil)
        else { throw OfficeExportError.encodingFailed }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw OfficeExportError.encodingFailed }
        return data as Data
    }
}

extension OfficePages {
    func pdfData() throws -> Data {
        var resolvedPages: [OfficePage] = []
        resolvedPages.reserveCapacity(count)
        var slideIDToIndex: [SlideID: Int] = [:]
        for index in 0..<count {
            let p = try page(at: index)
            guard p.size.width > .zero, p.size.height > .zero else {
                throw OfficeExportError.invalidPageSize
            }
            if let pageID = p.pageID {
                slideIDToIndex[pageID] = index
            }
            resolvedPages.append(p)
        }

        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil)
        else { throw OfficeExportError.encodingFailed }

        for (index, page) in resolvedPages.enumerated() {
            try autoreleasepool {
                let size = page.size
                var rect = CGRect(x: 0, y: 0, width: size.width.points, height: size.height.points)
                let box = Data(bytes: &rect, count: MemoryLayout<CGRect>.size)
                context.beginPDFPage([kCGPDFContextMediaBox: box] as CFDictionary)
                defer { context.endPDFPage() }
                context.addDestination(
                    ApplePDFLinkRecorder.destinationName(for: index),
                    at: CGPoint(x: 0, y: size.height.points)
                )
                let recorder = ApplePDFLinkRecorder(
                    pageIndex: index,
                    pageCount: resolvedPages.count,
                    slideIDToIndex: slideIDToIndex
                )
                try page.draw(in: context, linkRecorder: recorder)
            }
        }
        context.closePDF()
        return data as Data
    }
}
#endif
