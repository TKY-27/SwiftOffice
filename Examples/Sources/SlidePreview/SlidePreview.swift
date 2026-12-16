import Foundation
import SwiftOfficeRender
import SwiftPPTX
#if canImport(SwiftUI) && canImport(CoreGraphics)
import CoreGraphics
import SwiftUI

/// Renders a slide thumbnail `CGImage` inside SwiftUI with an accessibility label.
struct SlidePreviewView: View {
    let image: CGImage
    let label: String

    var body: some View {
        SwiftUI.Image(image, scale: 1, label: Text(label))
            .resizable()
            .scaledToFit()
    }
}
#endif

@main
struct SlidePreview {
    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        let deck: Presentation
        if let inputPath = args.first {
            deck = try Presentation(contentsOf: URL(fileURLWithPath: inputPath))
        } else {
            deck = Presentation {
                Slide(title: "Quarterly Architecture Review", subtitle: "Cross-platform vector & raster previews")
                Slide(title: "Zero-Dependency Rendering", subtitle: "Pure-Swift PNG, JPEG, SVG, and PDF 1.4 pipelines")
            }
        }

        let outDir: URL? = if args.count >= 2 {
            URL(fileURLWithPath: args[1], isDirectory: true)
        } else {
            nil
        }
        if let outDir {
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        }

        let pages = deck.pages()
        for idx in 0 ..< pages.count {
            let page = try pages.page(at: idx)
            let svgBytes = try page.export(.svg)
            let pngBytes = try page.export(.png(scale: 1.0))
            let rawText = Presentation(slides: [deck.slides[idx]]).extractPlainText(includeNotes: false)
            let label = rawText
                .replacingOccurrences(of: "\n", with: " — ")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            if let outDir {
                try svgBytes.write(to: outDir.appendingPathComponent("slide-\(idx + 1).svg"), options: .atomic)
                try pngBytes.write(to: outDir.appendingPathComponent("slide-\(idx + 1).png"), options: .atomic)
            }

            #if canImport(SwiftUI) && canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
            let cgThumb = try deck.thumbnail(at: idx, maxPixelSize: 320)
            _ = SlidePreviewView(image: cgThumb, label: label)
            print("Slide \(idx + 1): \(cgThumb.width)x\(cgThumb.height) thumb, \(pngBytes.count)B PNG, \(svgBytes.count)B SVG [\(label)]")
            #else
            print("Slide \(idx + 1): \(pngBytes.count)B PNG, \(svgBytes.count)B SVG [\(label)]")
            #endif
        }
    }
}
