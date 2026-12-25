import Foundation
import SwiftOffice
import Testing
#if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

@Suite("SwiftOffice public API")
struct OfficeDocumentTests {
    private var examples: [OfficeDocument] {
        [
            .word(WordDocument(blocks: [.heading("東京"), .paragraph("Summary")])),
            .spreadsheet(Workbook(sheets: [Worksheet(name: "Data", rows: [["東京", 123]])])),
            .presentation(Presentation(slides: [Slide(title: "東京")]))
        ]
    }

    @Test func automaticDetectionAndCommonExport() throws {
        for (model, expected) in zip(examples, [OfficeFormat.word, .spreadsheet, .presentation]) {
            let bytes = try model.data()
            #expect(try OfficeFormat.detect(in: bytes) == expected)
            let doc = try OfficeDocument(data: bytes)
            #expect(doc.format == expected)
            for text in [doc.plainText(), doc.markdown(), try doc.html()] {
                #expect(text.contains("東京"))
            }
            let pages = try doc.pages()
            #expect(pages.count == 1)
            let svg = try XMLTreeParser.parse(pages.export(.svg))
            #expect(svg.root.textContent.contains("東京"))
            #expect(throws: OfficeError.pageOutOfRange(1)) { try pages.page(at: 1) }
            #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
            let thumbnail = try doc.thumbnail(at: 0, maxPixelSize: 160)
            #expect(max(thumbnail.width, thumbnail.height) == 160)
            let data = try doc.export(.pdf)
            let provider = try #require(CGDataProvider(data: data as CFData))
            #expect(CGPDFDocument(provider)?.numberOfPages == 1)
            #endif
        }
    }

    @Test func jsonExcludesOriginalPackageAfterEditing() throws {
        let original = WordDocument(blocks: [.paragraph("Removed material")])
        var doc = try WordDocument(data: original.data())
        doc.sections[0].blocks = [.paragraph("Public text")]
        let json = try doc.jsonData()
        let fields = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
        #expect(Set(fields.keys) == ["sections"])
        let decoded = try JSONDecoder().decode(WordDocument.self, from: json)
        #expect(decoded.plainText() == "Public text")
    }

    #if !os(WASI) // The library opens and saves no files there.
    @Test func localFileDetectionIgnoresExtension() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pptx")
        defer { try? FileManager.default.removeItem(at: url) }
        try examples[0].data().write(to: url)
        #expect(try OfficeDocument(contentsOf: url).format == .word)
        #expect(throws: OfficeError.self) { try examples[0].write(to: url) }
        #expect(throws: OfficeError.self) {
            try OfficeDocument(contentsOf: url, limits: SecurityLimits(maxArchiveSize: 8))
        }
        let remote = try #require(URL(string: "https://example.invalid/remote.docx"))
        #expect(throws: OfficeError.invalidArgument("A local file URL is required")) {
            try OfficeDocument(contentsOf: remote)
        }
    }
    #endif

    @Test func rejectAmbiguousOrExternalMainPart() throws {
        var package = try OPCPackage(data: examples[0].data())
        let main = try #require(package.relationships(for: "/").first { $0.type.hasSuffix("/officeDocument") })
        package.relationshipsByPart["/"] = [main, main]
        #expect(throws: OfficeError.self) { try package.officeFormat() }
        var external = main
        external.isExternal = true
        package.relationshipsByPart["/"] = [external]
        #expect(throws: OfficeError.self) { try package.officeFormat() }
        package.relationshipsByPart["/"] = [main]
        package.overrideContentTypes[OPCPackage.resolveTarget(main.target, relativeTo: "/")] =
            "application/vnd.ms-word.document.macroEnabled.main+xml"
        #expect(throws: OfficeError.self) { try package.officeFormat() }
    }

    @Test func embeddedChartWorkbook() throws {
        let chart = OfficeChart(.line, categories: ["Apr", "May"], series: [ChartSeries(name: "Δ", values: [4, -8])])
        let deck = Presentation(slides: [Slide(elements: [
            .chart(ChartElement(chart, frame: .pt(x: 10, y: 10, width: 400, height: 250)))
        ])])
        let package = try OPCPackage(data: deck.data())
        let xlsx = try #require(package.parts.first { $0.key.hasSuffix(".xlsx") }?.value)
        let sheet = try #require(try Workbook(data: xlsx).sheets.first)
        #expect(try sheet.cell(at: "B1")?.value == .text("Δ"))
        #expect(try sheet.cell(at: "A2")?.value == .text("Apr"))
        #expect(try sheet.cell(at: "B3")?.value == .number(-8))
    }

    @Test func mixedPageSizes() throws {
        let pages = OfficePages([
            OfficePage(size: .pt(width: 612, height: 792), elements: []),
            OfficePage(size: .pt(width: 960, height: 540), elements: [])
        ])
        let pdfBytes = try pages.export(.pdf)
        let pdfAscii = String(decoding: pdfBytes.prefix(16), as: UTF8.self)
        #expect(pdfAscii.hasPrefix("%PDF-1."))
        #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
        let source = try #require(CGDataProvider(data: pdfBytes as CFData))
        let pdf = try #require(CGPDFDocument(source))
        #expect(pdf.page(at: 1)?.getBoxRect(.mediaBox).size == CGSize(width: 612, height: 792))
        #expect(pdf.page(at: 2)?.getBoxRect(.mediaBox).size == CGSize(width: 960, height: 540))
        #else
        let fullText = String(pdfBytes.map { Character(UnicodeScalar($0)) })
        #expect(fullText.contains("/MediaBox [0 0 612 792]"))
        #expect(fullText.contains("/MediaBox [0 0 960 540]"))
        #endif
    }
}
