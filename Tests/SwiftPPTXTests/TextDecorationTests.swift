import SwiftOfficeCore
import Testing
@testable import SwiftOfficeRender

struct TextDecorationTests {
    /// The columns in which a page is blue, from the row in which most of them are, which is that of the line.
    private func blueColumns(_ page: OfficePage, apple: Bool) throws -> ClosedRange<Int> {
        let (pixels, width): ([UInt8], Int)
        if apple {
            let image = try JPEGCodec.decodeToRGBA(page.export(.png(scale: 1)))
            (pixels, width) = (image.rgba, image.width)
        } else {
            (pixels, width) = (try page.softwareRasterize(scale: 1).toRGBABytes(), Int(page.size.width.points))
        }
        let rows = (0..<pixels.count / 4 / width).map { row in
            (0..<width).filter { column in
                let index = (row * width + column) * 4
                return pixels[index + 2] > 150 && pixels[index] < 100
            }
        }
        let line = try #require(rows.max { $0.count < $1.count })
        return try #require(line.first)...(try #require(line.last))
    }

    @Test("Underlines stand under their text, also with a substitute font", arguments: [true, false], [true, false])
    func underlinePosition(apple: Bool, strikes: Bool) throws {
        func page(_ decorated: Bool) -> OfficePage {
            func run(_ text: String, _ style: TextStyle) -> TextRun { TextRun(text, style: style) }
            var before = TextStyle(fontSize: 18, color: .hex("000000"), fonts: FontSet(latin: "No Such Font Condensed"))
            before.characterScale = 0.8
            var marked = before
            marked.color = .hex("0000FF")
            marked.isUnderlined = decorated && !strikes
            marked.isStrikethrough = decorated && strikes
            let runs = [run("Many words stand in front of this ", before), run("MMMMMM", marked)]
            let text = TextBody(paragraphs: [TextParagraph(runs: runs)])
            return OfficePage(
                size: .pt(width: 600, height: 50),
                elements: [.textBox(TextBox(text, frame: .pt(x: 0, y: 0, width: 600, height: 50)))], theme: .office
            )
        }
        let letters = try blueColumns(page(false), apple: apple)
        let line = try blueColumns(page(true), apple: apple)
        #expect(abs(letters.lowerBound - line.lowerBound) <= 4 && abs(letters.upperBound - line.upperBound) <= 4, "\(letters) \(line)")
    }
}
