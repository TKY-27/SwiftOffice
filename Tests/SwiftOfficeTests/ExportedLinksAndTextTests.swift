import Foundation
import SwiftOffice
import SwiftOfficeCore
@testable import SwiftOfficeRender
import Testing
#if canImport(PDFKit)
import PDFKit
#endif

/// What a reader can copy, search and click in PDF, SVG and HTML files.
@Suite("Text and links in exported files")
struct ExportedLinksAndTextTests {
    private static func word(_ text: String, font: String = "Courier New", link: String? = nil, width: Double = 468) -> WordDocument {
        let run = WordRun(text, format: WordRunFormat(fontName: font, fontSize: 10), hyperlink: link)
        var page = WordPageSetup.letter
        page.margins.right = page.width - page.margins.left - width
        return WordDocument(blocks: [.paragraph(WordParagraph(content: [.text(run)]))], pageSetup: page)
    }

    private static func links(in html: String) -> [String] {
        html.components(separatedBy: "href=\"").dropFirst().map { String($0.prefix { $0 != "\"" }) }
    }

    /// The addresses that a PDF opens.
    private static func addresses(in pdf: Data) -> [String] {
        String(decoding: pdf, as: UTF8.self).components(separatedBy: "/URI (").dropFirst().map { String($0.prefix { $0 != ")" }) }
    }

    // MARK: - Text

    @Test func aLetterOfSeveralGlyphsIsInAPDFOnce() throws {
        #expect(ShapingTestFont.isRegistered)
        // A ligature and the vowel sign in it are two glyphs.
        let pdf = try PDFText(Self.word("\u{0644}\u{064E}\u{0627}", font: ShapingTestFont.family).export(.pdf))
        #expect(pdf.content.contains("/ActualText <FEFF0644064E0627>"))
        let texts = pdf.streams.joined().components(separatedBy: "<0644064E0627>").count - 1
        #expect(texts == 1, "only one of the glyphs stands for the text")
        #if canImport(PDFKit)
        let hindi = try Self.word("हिन्दी नमस्ते किताब", font: "Kohinoor Devanagari").export(.pdf)
        #expect(PDFDocument(data: hindi)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) == "हिन्दी नमस्ते किताब")
        #endif
    }

    @Test func softHyphensShowOnlyAtTheEndOfABrokenLine() throws {
        func lines(_ width: Double) throws -> [String] {
            try Self.word("A\u{AD}B cooper\u{AD}ate now", width: width).pages().page(at: 0).elements.compactMap { element in
                if case .textBox(let box) = element { box.text.plainText.trimmingCharacters(in: .whitespaces) } else { nil }
            }
        }
        // A character is 6 points wide.
        #expect(try lines(200) == ["AB cooperate now"])
        #expect(try lines(61) == ["AB cooper-", "ate now"])
        #expect(try lines(59) == ["AB", "cooperate", "now"], "there is no room for the hyphen")

        let style = TextStyle(fontSize: 10, fonts: FontSet(latin: "Courier New"))
        let body = TextBody("A\u{AD}B cooper\u{AD}ate now", style: style, insets: .zero)
        func shown(_ width: Double) -> [String] {
            KinsokuTextLayout.layoutLines(body: body, columnWidthPoints: width, theme: .office).map { $0.spans.map(\.text).joined() }
        }
        #expect(shown(200) == ["AB cooperate now"])
        #expect(shown(61) == ["AB cooper-", "ate now"])
        #expect(shown(59) == ["AB", "cooperate", "now"])
        // Also where nothing breaks lines, such as in the label of a chart.
        let font = OfficeTextFont.resolve(TextStyle(), theme: .office)
        #expect(PDFFontEmbedder.segmentText("A\u{AD}B", font: font).map(\.text) == ["AB"])
        #expect(font.advanceFactor("\u{AD}") == 0)
    }

    // MARK: - Links

    @Test func addressesAreASCIIInEveryFormat() throws {
        let written = "https://example.com/wiki/café?q=ä%20b%C3%A9#ß"
        let expected = "https://example.com/wiki/caf%C3%A9?q=%C3%A4%20b%C3%A9#%C3%9F"
        let document = Self.word("link", link: written)
        #expect(try Self.addresses(in: document.export(.pdf)) == [expected])
        #expect(try Self.links(in: document.html()) == [expected])
        #expect(try Self.links(in: String(decoding: document.export(.svg), as: UTF8.self)) == [expected])
        #if canImport(PDFKit)
        let annotation = try PDFDocument(data: document.export(.pdf))?.page(at: 0)?.annotations.first
        #expect(annotation?.url?.absoluteString == expected)
        #endif
        // A saved file keeps what its author wrote.
        guard case .paragraph(let paragraph) = try WordDocument(data: document.data()).sections[0].blocks[0],
              case .text(let run) = paragraph.content.first else {
            Issue.record("the link is missing")
            return
        }
        #expect(run.hyperlink == written)
    }

    @Test func linksBetweenSlidesLeadToThem() throws {
        let targets: [OfficeHyperlink] = [
            .nextSlide(), .previousSlide(), .firstSlide(), .lastSlide(), .slide("summary"), .slide("nowhere"),
            .url("https://example.com/a")
        ]
        func slide(_ id: SlideID) -> Slide {
            Slide(id: id, elements: targets.enumerated().map { index, target in
                let run = TextRun("link \(index)", hyperlink: target)
                return .textBox(TextBox(
                    TextBody(paragraphs: [.init(runs: [run])]), frame: .pt(x: 20, y: 20 + 40 * Double(index), width: 300, height: 30)
                ))
            })
        }
        let deck = Presentation(slides: [slide("start"), slide("middle"), slide("summary")])
        let html = try deck.html()
        #expect(Self.links(in: html) == [
            "#page2", "#page1", "#page3", "#page3", "https://example.com/a",
            "#page3", "#page1", "#page1", "#page3", "#page3", "https://example.com/a",
            "#page2", "#page1", "#page3", "#page3", "https://example.com/a"
        ])
        for number in 1...3 { #expect(html.components(separatedBy: "id=\"page\(number)\"").count == 2) }
        let svg = try String(decoding: deck.page(at: 1).export(.svg), as: UTF8.self)
        #expect(Self.links(in: svg) == ["https://example.com/a"], "a file with one slide has no others to lead to")
        #expect(svg.contains("link 0"))
    }

    @Test func linksOfCellsWork() throws {
        var sheet = Worksheet(name: "Sheet1")
        let links = [
            "A1": "https://example.com/page?a=1&b=é", "A2": "mailto:me@example.com", "A3": "javascript:alert(1)", "A4": "file:///etc/hosts",
            "A5": "other.xlsx#Sheet1!A1", "A6": "'Sheet1'!A1", "A7": "#Sheet1!A1", "A8": "Name"
        ]
        for (address, link) in links { try sheet.set(Cell(.text("to \(address)"), hyperlink: link), at: address) }
        let book = Workbook(sheets: [sheet])
        let expected = ["https://example.com/page?a=1&b=%C3%A9", "mailto:me@example.com"]
        #expect(try Self.addresses(in: book.export(.pdf)) == expected)
        let escaped = expected.map { $0.replacingOccurrences(of: "&", with: "&amp;") }
        #expect(try Self.links(in: book.html()) == escaped)
        let svg = try String(decoding: book.export(.svg), as: UTF8.self)
        #expect(Self.links(in: svg) == escaped)
        for address in links.keys { #expect(svg.contains("to \(address)")) }
    }

    /// A quote in an address ended the attribute, and the rest of the cell could have been a script.
    @Test func nothingInACellLeavesItsPlaceInTheMarkup() throws {
        let link = "https://example.com/\" onmouseover=\"alert(1)"
        var sheet = Worksheet(name: "S\"<", rows: [[Cell(.text("a\" onclick=\"x"), hyperlink: link)]])
        sheet["A2"] = Cell(.text("bell\u{7}\u{1}end"))
        let book = Workbook(sheets: [sheet])
        let html = try book.html(), svg = try String(decoding: book.export(.svg), as: UTF8.self)
        for page in [html, svg] {
            #expect(!page.contains("\" onmouseover"))
            #expect(page.contains("bellend"))
        }
    }

    @Test func mergedCellsAreOneCellInHTML() throws {
        var sheet = Worksheet(name: "S", rows: [["a", "", "b"], ["", "", "c"], ["d", "e", "f"]])
        sheet.mergedRanges = [try CellRange("A1:B2"), try CellRange("B3:XFD1048576")]
        let html = try Workbook(sheets: [sheet]).html()
        let rows = html.components(separatedBy: "<tr>").dropFirst().map { $0.components(separatedBy: "</tr>")[0] }
        #expect(rows == [
            "<td colspan=\"2\" rowspan=\"2\">a</td><td>b</td>", "<td>c</td>", "<td>d</td><td colspan=\"2\" rowspan=\"65534\">e</td>"
        ])
    }
}
