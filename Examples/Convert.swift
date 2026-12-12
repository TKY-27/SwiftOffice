import Foundation
import SwiftOffice

/// Pass a local OOXML file and a fresh output directory.
@main
struct Convert {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else {
            print("Usage: Convert input.{docx,xlsx,pptx} output-directory")
            return
        }
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let document = try OfficeDocument(contentsOf: input)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        func save(_ data: Data, _ name: String) throws {
            try data.write(to: output.appendingPathComponent(name), options: .withoutOverwriting)
        }
        for format: OfficeExportFormat in [.html, .markdown(), .json, .plainText()] {
            try save(document.export(format), "document." + format.fileExtension)
        }
        if case .spreadsheet(let book) = document {
            for (index, sheet) in book.sheets.enumerated() where !sheet.isHidden {
                try save(Data(sheet.csv().utf8), "sheet-\(index + 1).csv")
            }
        }
        let pages = try document.pages()
        try save(pages.export(.html), "layout.html")
        try pages.exportPages(.svg, to: output.appendingPathComponent("svg"))
        #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
        try save(pages.export(.pdf), "document.pdf")
        try save(pages.page(at: 0).export(.pdf), "first.pdf")
        for format: OfficeExportFormat in [.png(), .jpeg(quality: 0.85)] {
            try pages.exportPages(format, to: output.appendingPathComponent(format.fileExtension))
        }
        #endif
        print("Converted \(document.format.rawValue.uppercased()) — \(pages.count) \(pages.count == 1 ? "page" : "pages")")
    }
}
