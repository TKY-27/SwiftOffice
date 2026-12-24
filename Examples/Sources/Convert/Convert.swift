import Foundation
import SwiftOffice

/// Converts a local Office document into HTML, Markdown, JSON, plain text, SVG, PDF, PNG, and JPEG.
@main
struct Convert {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else {
            print("Usage: Convert input.{docx,xlsx,pptx,odt,ods,odp} output-directory")
            return
        }
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let document = try OfficeDocument(contentsOf: input)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        func save(_ data: Data, _ name: String) throws {
            try data.write(to: output.appendingPathComponent(name), options: .atomic)
        }

        try save(try document.export(.html), "document.html")
        try save(Data(document.markdown().utf8), "document.md")
        try save(Data(document.plainText().utf8), "document.txt")
        try save(try JSONEncoder().encode(document), "document.json")
        if case .spreadsheet(let book) = document {
            for (index, sheet) in book.sheets.enumerated() where !sheet.isHidden {
                let csvText = try sheet.csv()
                try save(Data(csvText.utf8), "sheet-\(index + 1).csv")
            }
        }

        let pages = try document.pages()
        try save(try pages.export(.html), "layout.html")
        try pages.exportPages(.svg, to: output.appendingPathComponent("svg"))
        try save(try pages.export(.pdf), "document.pdf")
        if pages.count > 0 {
            try save(try pages.page(at: 0).export(.pdf), "first.pdf")
        }
        for format: OfficeExportFormat in [.png(), .jpeg(quality: 0.85)] {
            try pages.exportPages(format, to: output.appendingPathComponent(format.fileExtension))
        }

        let pageWord = pages.count == 1 ? "page" : "pages"
        print("Converted \(document.format.rawValue.uppercased()) — \(pages.count) \(pageWord)")
    }
}
