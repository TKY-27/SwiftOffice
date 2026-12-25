import Foundation
@testable import SwiftDOCX
import SwiftOfficeCore
import Testing

/// Fonts such as Wingdings show pictures in the places of letters. Before, only a dozen of them were known, and only in `w:sym`
/// and in bullets.
struct WordPictureFontTests {
    private static let fonts = "<w:rFonts w:ascii=\"Wingdings\" w:hAnsi=\"Wingdings\"/>"

    /// A list with the bullet `sign`, a check box as `w:sym`, one as `F0xx` and one as the letter that has its place.
    private static func document(bullet sign: String = "&#xF0D8;", font: String = "Wingdings") throws -> WordDocument {
        let level = """
        <w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/><w:lvlText w:val="\(sign)"/>\
        <w:rPr><w:rFonts w:ascii="\(font)" w:hAnsi="\(font)"/></w:rPr></w:lvl>
        """
        let body = """
        <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="7"/></w:numPr></w:pPr><w:r><w:t>Item</w:t></w:r></w:p>\
        <w:p><w:r><w:sym w:font="Wingdings" w:char="F0FE"/></w:r><w:r><w:rPr>\(fonts)</w:rPr><w:t>&#xF0FD;</w:t></w:r>\
        <w:r><w:rPr>\(fonts)</w:rPr><w:t>J</w:t></w:r><w:r><w:t>J</w:t></w:r></w:p>
        """
        return try WordDocument(data: WordFixtures.package(
            document: WordFixtures.wrap(body),
            numbering: WordFixtures.wrapNumbering(
                "<w:abstractNum w:abstractNumId=\"3\">\(level)</w:abstractNum><w:num w:numId=\"7\"><w:abstractNumId w:val=\"3\"/></w:num>"
            )
        ))
    }

    @Test func extractedTextHasTheSigns() throws {
        #expect(try Self.document().plainText().hasSuffix("🗹🗷☺J"))
        #expect(try Self.document().markdown().contains("🗹🗷☺J"))
    }

    /// Viewers draw SVG and HTML with fonts of their own, which rarely have the newer signs.
    @Test func drawingsForViewersHaveOlderSigns() throws {
        let svg = String(decoding: try Self.document().export(.svg), as: UTF8.self)
        #expect(svg.contains("➢") && svg.contains("☑") && svg.contains("☒") && svg.contains("☺"))
        #expect(!svg.unicodeScalars.contains { (0xE000...0xF8FF).contains($0.value) })
        let html = try Self.document().html()
        #expect(html.contains("☑") && html.contains("☒") && html.contains("☺"))
    }

    @Test(arguments: [
        ("\u{F075}", "Wingdings", "◆", "◆"), ("n", "Wingdings", "◼", "◼"), ("\u{F050}", "Wingdings 2", "🗸", "✓"),
        ("o", "Courier New", "◦", "◦")
    ])
    func bulletsAreThoseOfTheirFont(sign: String, font: String, shown: String, forViewers: String) throws {
        #expect(WordNumberingFormatter.bullet(sign, font: font) == shown)
        let svg = String(decoding: try Self.document(bullet: sign, font: font).export(.svg), as: UTF8.self)
        #expect(svg.contains(forViewers))
    }

    /// Only what is shown changes. The file keeps its letters, so that Word finds the signs in the font.
    @Test func savedFilesKeepTheLetters() throws {
        var document = try Self.document()
        document.append(.paragraph(WordParagraph("More")))
        let package = try OPCPackage(data: document.data())
        let text = try XMLWriter.serializeElement(#require(try package.xmlPart("/word/document.xml")).root)
        #expect(text.contains("w:char=\"F0FE\"") && text.contains(">\u{F0FD}<") && text.contains(">J<"))
        #expect(!text.contains("☺") && !text.contains("🗷"))
        let numbering = try XMLWriter.serializeElement(#require(try package.xmlPart("/word/numbering.xml")).root)
        #expect(numbering.contains("\u{F0D8}"))
    }
}
