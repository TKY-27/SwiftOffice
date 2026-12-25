import Foundation
import SwiftOfficeCore
@testable import SwiftOfficeRender
import SwiftPPTX
import Testing

@Suite("The euro sign in the fonts of PDF viewers")
struct PDFEuroSignTests {
    /// The fonts of a PDF with `text` in a font that PDF viewers have.
    private static func fonts(_ text: String, font: String) throws -> String {
        let run = TextRun(text, style: TextStyle(fontSize: 20, fonts: FontSet(latin: font)))
        let body = TextBody(paragraphs: [TextParagraph(runs: [run])])
        let slide = Slide(elements: [.textBox(TextBox(body, frame: .pt(x: 20, y: 20, width: 600, height: 60)))])
        let pdf = try PDFFontEmbedder.$disableSystemFontFallback.withValue(true) { try Presentation(slides: [slide]).export(.pdf) }
        return String(decoding: pdf, as: UTF8.self).components(separatedBy: "endobj").filter { $0.contains("/BaseFont") }.joined()
    }

    @Test func onlyTextWithAEuroSignNeedsWidths() throws {
        #expect(try !Self.fonts("$5 and more", font: "Arial").contains("/Widths"))
        let arial = try Self.fonts("€5 and more", font: "Arial")
        #expect(arial.contains("/BaseFont /Helvetica ") && arial.contains(" 720 ") && arial.contains("/FontDescriptor "))
        let courier = try Self.fonts("€5", font: "Courier New")
        #expect(courier.contains("/BaseFont /Courier") && !courier.contains("/Widths"))
    }

    @Test func theEuroSignHasRoom() throws {
        #expect(Standard14Metrics.advance(byte: 0x80, baseFont: "Courier-Bold") == 0.6)
        for font in ["Helvetica", "Helvetica-BoldOblique", "Times-Roman", "Times-BoldItalic"] {
            #expect(Standard14Metrics.advance(byte: 0x80, baseFont: font) == 0.72)
            let (entries, descriptor) = Standard14Metrics.widthEntries(baseFont: font)
            let widths = entries.split(separator: "[")[1].dropLast().split(separator: " ").compactMap { Double($0) }
            #expect(widths.count == 224 && widths[0x80 - 32] == 720 && widths[95] == 0)
            #expect(widths[65 - 32] == Standard14Metrics.advance(byte: 65, baseFont: font) * 1000)
            #expect(descriptor.contains("/FontName /\(font) "))
        }
    }

    @Test func hex16AndOctalLiteralWritersCoverBoundaryCodes() {
        let hexCases: [(UInt16, String)] = [
            (0x0000, "0000"),
            (0x0009, "0009"),
            (0x000A, "000A"),
            (0xFFFF, "FFFF")
        ]
        for (code, expected) in hexCases {
            var buf: [UInt8] = []
            PDFPageContext.appendHex16(code, into: &buf)
            #expect(String(decoding: buf, as: UTF8.self) == expected)
        }

        // Plain ASCII with PDF special characters.
        #expect(PDFWinAnsiEncoder.encodeLiteral("a(b)\\c") == "(a\\(b\\)\\\\c)")
        // WinAnsi bytes above 0x7E are written as 3-digit octal escapes.
        #expect(PDFWinAnsiEncoder.encodeLiteral("€") == "(\\200)")
        #expect(PDFWinAnsiEncoder.encodeLiteral("é") == "(\\351)")
        #expect(PDFWinAnsiEncoder.encodeLiteral("ÿ") == "(\\377)")
        #expect(PDFWinAnsiEncoder.encodeLiteral("A€é(ÿ)") == "(A\\200\\351\\(\\377\\))")
    }
}
