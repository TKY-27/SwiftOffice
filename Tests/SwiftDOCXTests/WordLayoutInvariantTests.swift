import Foundation
import Testing
@testable import SwiftDOCX
@testable import SwiftOfficeRender

/// What holds for every document, whatever stands beside or below its text.
@Suite("Every document keeps its text")
struct WordLayoutInvariantTests {
    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// A document in which every word occurs once. The first letter says what it belongs to: `b`ody, `c`ell, `n`ote, or `f`rame
    /// and positioned table, which may stand anywhere.
    private struct Sample {
        var random: Generator
        var words: [String] = []
        var notes: [String] = []
        let hasLongNotes: Bool

        init(seed: UInt64) {
            random = Generator(state: seed)
            hasLongNotes = seed % 2 == 1
        }

        mutating func chance(_ one: Int) -> Bool { Int.random(in: 0..<one, using: &random) == 0 }

        mutating func text(_ kind: String, _ count: ClosedRange<Int>) -> String {
            let own = (0..<Int.random(in: count, using: &random)).map { "\(kind)\(words.count + $0)." }
            words += own
            return own.joined(separator: " ")
        }

        mutating func reference() -> String {
            let paragraphs = hasLongNotes && chance(3) ? 30...70 : 1...3
            let content = (0..<Int.random(in: paragraphs, using: &random)).map { _ in
                "<w:p><w:r><w:t>\(text("n", 1...12))</w:t></w:r></w:p>"
            }.joined()
            notes.append("<w:footnote w:id=\"\(notes.count + 1)\">\(content)</w:footnote>")
            return "<w:r><w:footnoteReference w:id=\"\(notes.count)\"/></w:r>"
        }

        mutating func paragraph(_ kind: String, _ properties: String = "", hasNotes: Bool = false) -> String {
            var own = properties
            if chance(5) { own += "<w:jc w:val=\"\(["center", "right", "both"].randomElement(using: &random) ?? "both")\"/>" }
            let content = "<w:r><w:t>\(text(kind, 1...30))</w:t></w:r>" + (hasNotes && chance(5) ? reference() : "")
            return "<w:p><w:pPr>\(own)</w:pPr>\(content)</w:p>"
        }

        mutating func table(
            _ kind: String, _ properties: String = "", rows: ClosedRange<Int>, hasNotes: Bool = false
        ) -> String {
            let rows = (0..<Int.random(in: rows, using: &random)).map { _ in
                "<w:tr>" + (0..<2).map { _ in "<w:tc>\(paragraph(kind, hasNotes: hasNotes))</w:tc>" }.joined() + "</w:tr>"
            }.joined()
            let grid = "<w:gridCol w:w=\"1000\"/><w:gridCol w:w=\"1000\"/>"
            return "<w:tbl><w:tblPr>\(properties)</w:tblPr><w:tblGrid>\(grid)</w:tblGrid>\(rows)</w:tbl>"
        }

        mutating func block() -> String {
            switch Int.random(in: 0..<14, using: &random) {
            case 0: return table("c", rows: 1...8, hasNotes: true)
            case 1:
                let place = "<w:tblpPr w:vertAnchor=\"text\" w:horzAnchor=\"margin\" w:tblpY=\"100\" w:rightFromText=\"120\"/>"
                return table("f", place, rows: 1...2)
            case 2:
                return paragraph("f", "<w:framePr w:w=\"1200\" w:hSpace=\"100\" w:wrap=\"around\" w:vAnchor=\"text\" w:hAnchor=\"text\"/>")
            case 3: return paragraph("b", "<w:keepNext/>")
            case 4: return paragraph("b", "<w:pageBreakBefore/>")
            default: return paragraph("b", hasNotes: true)
            }
        }

        mutating func section(isFirst: Bool) -> String {
            let type = ["continuous", "continuous", "nextPage", "nextColumn"].randomElement(using: &random) ?? "nextPage"
            let align = ["top", "center", "bottom", "both"].randomElement(using: &random) ?? "top"
            let count = Int.random(in: 1...3, using: &random)
            let widths = [1300, 2000, 1000].map { "<w:col w:w=\"\($0)\" w:space=\"300\"/>" }.prefix(count).joined()
            let columns = count > 1 && chance(2)
                ? "<w:cols w:num=\"\(count)\" w:equalWidth=\"0\">\(widths)</w:cols>" : "<w:cols w:num=\"\(count)\" w:space=\"200\"/>"
            return """
            <w:sectPr>\(isFirst ? "" : "<w:type w:val=\"\(type)\"/>")<w:pgSz w:w="8000" w:h="8000"/>\
            <w:pgMar w:top="800" w:right="1000" w:bottom="800" w:left="600" w:header="0" w:footer="0"/>\
            \(columns)<w:vAlign w:val="\(align)"/></w:sectPr>
            """
        }

        mutating func document() throws -> WordDocument {
            var body = ""
            let count = Int.random(in: 1...5, using: &random)
            for index in 0..<count {
                for _ in 0..<Int.random(in: 1...14, using: &random) { body += block() }
                let properties = section(isFirst: index == 0)
                body += index == count - 1 ? paragraph("b") + properties : paragraph("b", properties)
            }
            let settings = chance(2) ? "<w:mirrorMargins/>" : ""
            let styles = """
            <w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Courier New" w:hAnsi="Courier New"/><w:sz w:val="20"/></w:rPr>\
            </w:rPrDefault></w:docDefaults><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style>
            """
            return try WordDocument(data: WordFixtures.package(
                document: WordFixtures.wrap(body), styles: WordFixtures.wrapStyles(styles),
                settings: "<w:settings xmlns:w=\"\(WordFixtures.w)\">\(settings)</w:settings>",
                footnotes: "<w:footnotes xmlns:w=\"\(WordFixtures.w)\">\(notes.joined())</w:footnotes>"
            ))
        }
    }

    private struct Line {
        let text: String
        let frame: (left: Double, right: Double, top: Double, bottom: Double)
        /// Lines of 10 pt need 11.33 pt, and no text is made smaller.
        let hasFullSize: Bool

        var kind: Character { text.first ?? " " }
    }

    private static func lines(_ elements: [PageElement], x: Double = 0, y: Double = 0) -> [Line] {
        elements.flatMap { element -> [Line] in
            switch element {
            case .group(let group):
                let inner = group.childCoordinateFrame ?? group.frame
                return lines(
                    group.elements, x: x + group.frame.x.points - inner.x.points, y: y + group.frame.y.points - inner.y.points
                )
            case .textBox(let box):
                let (left, top) = (x + box.frame.x.points, y + box.frame.y.points)
                let isWhole = if case .shrinkText = box.text.autofit { false } else { true }
                let isMark = box.text.plainText.allSatisfy { $0.isNumber || $0 == " " }
                return [Line(
                    text: box.text.plainText,
                    frame: (left, left + box.frame.width.points, top, top + box.frame.height.points),
                    hasFullSize: isWhole && (isMark || box.frame.height.points > 11.3)
                )]
            default: return []
            }
        }
    }

    @Test("Text is on the pages once, in its size, and not below the footnotes", arguments: 0..<300)
    func textIsKept(seed: Int) throws {
        var sample = Sample(seed: UInt64(seed))
        let document = try sample.document()
        var found: [String: Int] = [:]
        for (index, page) in try document.allPages().enumerated() {
            let lines = Self.lines(page.elements)
            #expect(!lines.isEmpty, "page \(index + 1) is blank")
            for line in lines {
                // The number of a note follows the word that refers to it.
                for match in line.text.matches(of: /[bcnf]\d+\./) { found[String(match.output), default: 0] += 1 }
            }
            let small = lines.filter { !$0.hasFullSize }.map(\.text)
            #expect(small.isEmpty, "page \(index + 1): \(small)")
            // The number of a note stands on its first line.
            let notes = lines.filter { $0.text.contains("n") }
            let body = lines.filter { ["b", "c"].contains($0.kind) }
            for note in notes {
                let covered = body.first {
                    $0.frame.left < note.frame.right - 0.1 && note.frame.left < $0.frame.right - 0.1
                        && $0.frame.top < note.frame.bottom - 0.1 && note.frame.top < $0.frame.bottom - 0.1
                }
                #expect(covered == nil, "page \(index + 1): \(note.text) and \(covered?.text ?? "")")
            }
            let outside = lines.filter { $0.frame.bottom > page.size.height.points + 0.1 && $0.kind != "f" }.map(\.text)
            #expect(outside.isEmpty, "page \(index + 1): \(outside)")
        }
        let wrong = sample.words.filter { found[$0] != 1 }.map { "\($0) \(found[$0] ?? 0)" }
        #expect(wrong.isEmpty, "\(wrong.count) words are missing or repeated: \(wrong.prefix(12))")
    }

    /// A page has 26 lines, one of them for the line above the notes.
    @Test("A note of any length up to three pages is there once, and no page is blank", arguments: [1, 2, 3])
    func notesOfEveryLength(columns: Int) throws {
        let style = "<w:rFonts w:ascii=\"Courier New\" w:hAnsi=\"Courier New\"/><w:sz w:val=\"20\"/>"
        for count in 1...(75 * columns) {
            let note = (1...count).map { "<w:p><w:r><w:t>n\($0).</w:t></w:r></w:p>" }.joined()
            let document = try WordDocument(data: WordFixtures.package(
                document: WordFixtures.wrap("""
                <w:p><w:r><w:t>b0.</w:t></w:r><w:r><w:footnoteReference w:id="1"/></w:r></w:p><w:sectPr><w:pgSz w:w="8000" w:h="8000"/>\
                <w:pgMar w:top="1000" w:right="1000" w:bottom="1000" w:left="1000" w:header="0" w:footer="0"/>\
                <w:cols w:num="\(columns)" w:space="200"/></w:sectPr>
                """),
                styles: WordFixtures.wrapStyles("""
                <w:docDefaults><w:rPrDefault><w:rPr>\(style)</w:rPr></w:rPrDefault></w:docDefaults>\
                <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style>
                """),
                footnotes: "<w:footnotes xmlns:w=\"\(WordFixtures.w)\"><w:footnote w:id=\"1\">\(note)</w:footnote></w:footnotes>"
            ))
            let pages = try document.allPages().map { Self.lines($0.elements).map(\.text).joined(separator: " ") }
            let found = pages.joined(separator: " ").matches(of: /n\d+\./).map { String($0.output) }
            #expect(found == (1...count).map { "n\($0)." }, "\(count) lines")
            // The text takes one line of the first page in every column.
            #expect(pages.count == (count + columns + 25 * columns - 1) / (25 * columns), "\(count) lines")
        }
    }
}
