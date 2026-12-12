import Foundation
import SwiftPPTX

/// macOS command-line example. Pass a local .pptx path and a new output directory.
@main
struct Convert {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else {
            print("Usage: Convert input.pptx output-directory")
            return
        }
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let deck = try Presentation(contentsOf: input)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for format: SlideExportFormat in [.pdf, .html, .markdown(), .json, .plainText()] {
            let file = output.appendingPathComponent("presentation." + format.fileExtension)
            try deck.export(format).write(to: file, options: .withoutOverwriting)
        }
        for format: SlideExportFormat in [.png(), .jpeg(quality: 0.85), .svg] {
            try deck.exportSlides(format, to: output.appendingPathComponent(format.fileExtension))
        }
        try deck.export(.pdf, slideAt: 0).write(
            to: output.appendingPathComponent("first.pdf"), options: .withoutOverwriting
        )
    }
}
