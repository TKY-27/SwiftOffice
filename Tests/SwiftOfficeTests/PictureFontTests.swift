import Foundation
import SwiftDOCX
import SwiftOffice
import SwiftOfficeCore
@testable import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX
import Testing

/// Wingdings, Wingdings 2, Wingdings 3 and Webdings have pictures in the places of letters.
struct PictureFontTests {
    private static let fonts = ["Wingdings", "Wingdings 2", "Wingdings 3", "Webdings"]

    private static func signs(of font: String) -> [Unicode.Scalar] {
        (UInt32(0x21)...0xFF).compactMap { SymbolFont.unicode(Unicode.Scalar(0xF000 + $0)!, font: font) }
    }

    /// The document at unicode.org lists 867 signs, one of which is the sign of a company without a character. A sign too many or
    /// too few would move all that follow, so the last ones are compared too.
    @Test func theTableIsWhole() {
        #expect(Self.fonts.map { Self.signs(of: $0).count } == [221, 216, 207, 222])
        for font in Self.fonts {
            let signs = Self.signs(of: font)
            #expect(Set(signs).count == signs.count)
            // A letter must never stand for another sign, because text may be converted twice.
            #expect(signs.allSatisfy { $0.value > 0xFF })
        }
        for (font, place, sign) in [
            ("Wingdings", 0x21, "🖉"), ("Wingdings", 0x6C, "⚫"), ("Wingdings", 0xA7, "▪"), ("Wingdings", 0xD8, "⮚"),
            ("Wingdings", 0xE0, "🡪"), ("wingdings", 0xFE, "🗹"), ("Wingdings 2", 0x21, "🖊"), ("Wingdings 2", 0x50, "🗸"),
            ("Wingdings 2", 0xF9, "⁂"), ("Wingdings 3", 0x21, "⭠"), ("Wingdings 3", 0x70, "▲"), ("Webdings", 0x21, "🕷"),
            ("Webdings", 0x61, "✔"), ("Webdings", 0xFF, "🕊")
        ] as [(String, UInt32, Unicode.Scalar)] {
            #expect(SymbolFont.unicode(Unicode.Scalar(0xF000 + place)!, font: font) == sign)
            #expect(SymbolFont.unicode(Unicode.Scalar(place)!, font: font) == sign)
        }
        #expect(SymbolFont.text("J \u{F04A}", font: "Arial") == "J \u{F04A}")
    }

    /// The font itself has its signs at `F000` plus the place.
    @Test func aPictureFontDrawsItsSigns() throws {
        func u16(_ values: [Int]) -> [UInt8] { values.flatMap { [UInt8($0 >> 8 & 0xFF), UInt8($0 & 0xFF)] } }
        let name = "Wingdings".utf16.flatMap { u16([Int($0)]) }
        let names = u16([0, 1, 18, 3, 1, 0x409, 1, name.count, 0]) + name
        let map = u16([0, 1, 3, 10, 0, 12, 12, 0, 0, 28, 0, 0, 0, 1, 0, 0xF0FC, 0, 0xF0FC, 0, 7])
        let face = try #require(SFNTFontFace.parseFaces(
            from: ShapingTestFont.data(replacing: ["name": Data(names), "cmap": Data(map)])
        ).first)
        #expect(face.familyName == "Wingdings")
        #expect(face.glyphID(for: 0x2713) == 7)
        #expect(face.glyphID(for: 0x2714) == nil)
    }

    @Test func slidesShowTheSigns() throws {
        func line(_ text: String, _ fonts: FontSet, bullet: BulletStyle = .none) -> TextParagraph {
            TextParagraph(runs: [TextRun(text, style: TextStyle(fontSize: 20, fonts: fonts))], style: ParagraphStyle(bullet: bullet))
        }
        // PowerPoint keeps the font of the letters beside that of `F0xx`.
        let body = TextBody(paragraphs: [
            line("ü", FontSet(latin: "Wingdings"), bullet: .character("§", font: "Wingdings")),
            line("a\u{F0E0}b", FontSet(latin: "Arial", symbol: "Wingdings"), bullet: .character("\u{F0D8}", font: "Wingdings"))
        ])
        let deck = Presentation(slides: [Slide(elements: [.textBox(TextBox(body, frame: .pt(x: 20, y: 20, width: 600, height: 90)))])])
        let saved = try Presentation(data: deck.data())
        #expect(saved.plainText().contains("✓\na🡪b"))
        let svg = String(decoding: try saved.export(.svg), as: UTF8.self)
        for sign in ["✓", "▪", "→", "➢"] { #expect(svg.contains(sign)) }
        let slide = try #require(try OPCPackage(data: saved.data()).xmlPart("/ppt/slides/slide1.xml"))
        let xml = try XMLWriter.serializeElement(slide.root)
        #expect(xml.contains(">ü<") && xml.contains("\u{F0E0}") && xml.contains("char=\"§\""))
    }

    @Test func cellsShowTheSigns() throws {
        var sheet = Worksheet(name: "S")
        try sheet.set(Cell(.text("ü"), style: CellStyle(fontName: "Wingdings")), at: "A1")
        try sheet.set(Cell(.text("ü")), at: "A2")
        let book = Workbook(sheets: [sheet])
        #expect(book.plainText().contains("✓\nü"))
        #expect(String(decoding: try book.export(.svg), as: UTF8.self).contains("✓"))
        let saved = try Workbook(data: book.data())
        #expect(saved.sheets[0]["A1"]?.value == .text("ü"))
    }

    @Test func partsOfCellsShowTheSigns() throws {
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "S")]).data())
        package.setBinaryPart("/xl/worksheets/sheet1.xml", data: Data("""
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1" t="inlineStr"><is>\
        <r><rPr><rFont val="Wingdings"/></rPr><t>ü</t></r><r><rPr><rFont val="Arial"/></rPr><t>für</t></r></is></c></row></sheetData>\
        </worksheet>
        """.utf8))
        let book = try Workbook(data: package.serialize())
        #expect(book.plainText().hasSuffix("✓für"))
        #expect(book.sheets[0]["A1"]?.value == .text("üfür"))
    }

    /// Both work on the letters of the file, so what is found is also what is replaced.
    @Test func searchingAgreesWithReplacing() throws {
        let slideText = TextParagraph(runs: [TextRun("ü", style: TextStyle(fonts: FontSet(latin: "Wingdings"))), TextRun(" für")])
        let slide = Slide(elements: [.textBox(TextBox(TextBody(paragraphs: [slideText]), frame: .pt(x: 0, y: 0, width: 99, height: 99)))])
        let word = WordParagraph(content: [.text(WordRun("ü", format: WordRunFormat(fontName: "Wingdings"))), .text(WordRun(" für"))])
        var sheet = Worksheet(name: "S")
        try sheet.set(Cell(.text("ü für"), style: CellStyle(fontName: "Wingdings")), at: "A1")
        for document in [
            OfficeDocument(Presentation(slides: [slide])), OfficeDocument(WordDocument(blocks: [.paragraph(word)])),
            OfficeDocument(Workbook(sheets: [sheet]))
        ] {
            #expect(document.plainText().contains("✓"))
            for (text, count) in [("ü", 2), ("✓", 0)] {
                var edited = document
                #expect(document.search(text).count == count && edited.replaceText(text, with: "x") == count)
            }
        }
    }
}
