import Foundation
import Testing
@testable import SwiftDOCX

/// What a table of contents shows that the file already has entries for.
@Suite("Stored entries of a table of contents")
struct WordStoredContentsTests {
    private static let styles = """
    <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style>\
    <w:style w:type="paragraph" w:styleId="H"><w:name w:val="heading 1"/></w:style>
    """
    private static let page = """
    <w:sectPr><w:pgSz w:w="6000" w:h="8000"/><w:pgMar w:top="1000" w:right="1000" w:bottom="1000" w:left="1000" \
    w:header="0" w:footer="0"/></w:sectPr>
    """

    private static func character(_ type: String) -> String { "<w:r><w:fldChar w:fldCharType=\"\(type)\"/></w:r>" }

    /// Tabs are written as `|`, and a page number in a field as `{number:bookmark}`. Its digits are runs of their own.
    private static func runs(_ entry: String) -> String {
        guard let start = entry.firstIndex(of: "{") else {
            return entry.split(separator: "|", omittingEmptySubsequences: false).map { "<w:r><w:t>\($0)</w:t></w:r>" }
                .joined(separator: "<w:r><w:tab/></w:r>")
        }
        let field = entry[start...].dropFirst().dropLast().split(separator: ":")
        return runs(String(entry[..<start])) + character("begin") + "<w:r><w:instrText> PAGEREF \(field[1]) \\h </w:instrText></w:r>"
            + character("separate") + field[0].map { "<w:r><w:t>\($0)</w:t></w:r>" }.joined() + character("end")
    }

    /// The table on the first page and every heading on a page of its own, with the bookmark behind `#`.
    private static func open(_ entries: [String], options: String = "", headings: [String]) throws -> WordDocument {
        let tabs = "<w:pPr><w:tabs><w:tab w:val=\"right\" w:pos=\"3000\"/></w:tabs></w:pPr>"
        let start = character("begin") + "<w:r><w:instrText>TOC \\o \"1-3\" \(options)</w:instrText></w:r>" + character("separate")
        let table = entries.enumerated().map { index, entry in
            "<w:p>\(tabs)\(index == 0 ? start : "")\(runs(entry))\(index == entries.count - 1 ? character("end") : "")</w:p>"
        }.joined()
        let text = headings.enumerated().map { index, heading in
            let parts = heading.split(separator: "#")
            let mark = parts.count > 1
                ? "<w:bookmarkStart w:id=\"\(index)\" w:name=\"\(parts[1])\"/><w:bookmarkEnd w:id=\"\(index)\"/>" : ""
            return "<w:p><w:pPr><w:pStyle w:val=\"H\"/><w:pageBreakBefore/></w:pPr>\(mark)<w:r><w:t>\(parts[0])</w:t></w:r></w:p>"
        }.joined()
        return try WordDocument(data: WordFixtures.package(
            document: WordFixtures.wrap(table + text + page), styles: WordFixtures.wrapStyles(styles)
        ))
    }

    /// The lines of the first page from top to bottom, with `|` between the texts of a line.
    private static func lines(_ document: WordDocument) throws -> [String] {
        let boxes = try document.pages().page(at: 0).elements.compactMap { element -> (y: Double, x: Double, text: String)? in
            guard case .textBox(let box) = element else { return nil }
            return (box.frame.y.points.rounded(), box.frame.x.points, box.text.plainText)
        }
        return Set(boxes.map(\.y)).sorted().map { y in
            boxes.filter { $0.y == y }.sorted { $0.x < $1.x }.map(\.text).joined(separator: "|")
        }
    }

    @Test("Only the page number of an entry changes, to the page of its heading", arguments: [
        (["First|9", "Other|9"], "", ["First"], ["First|2", "Other|9"]),
        (["Second|9", "First|9"], "", ["First", "Second"], ["Second|3", "First|2"]),
        (["Same|9", "Same|9"], "", ["Same", "Same"], ["Same|2", "Same|3"]),
        // The number of the heading stands in the file as text.
        (["1|Title|9"], "", ["1", "Title"], ["1|Title|3"]),
        (["1. Title|9"], "", ["1.", "Title"], ["1. Title|3"]),
        // Without page numbers, nothing is one.
        (["1|Title"], "\\n", ["Title"], ["1|Title"]),
        (["Title|2"], "\\n", ["Title"], ["Title|2"]),
        (["1|Title"], "", ["1", "Title"], ["1|Title"]),
        (["Title|9"], "\\n \"2-3\"", ["Title"], ["Title|2"]),
        (["Title|9"], "\\n \"1-2\"", ["Title"], ["Title|9"]),
        // Letters can be a number or a word.
        (["1|Mix"], "", ["1"], ["1|Mix"]),
        (["Title|xii"], "", ["Title"], ["Title|xii"]),
        // The bookmark says where an entry leads, whatever its words are.
        (["Title|{xii:_Toc42}"], "", ["Title#_Toc42"], ["Title|2"]),
        (["1|Title|{12:_Toc42}"], "", ["1", "Title", "Title#_Toc42"], ["1|Title|4"]),
        (["Title|{9:_Toc42}", "Title|9"], "", ["Title", "Title#_Toc42"], ["Title|3", "Title|2"])
    ])
    func pageNumbers(entries: [String], options: String, headings: [String], expected: [String]) throws {
        #expect(try Self.lines(Self.open(entries, options: options, headings: headings)) == expected)
    }

    @Test func replacedTextShowsAtOnce() throws {
        var document = try Self.open(["First|9", "Other|9"], headings: ["First"])
        #expect(document.replaceText("Other", with: "Updated") == 1)
        let shown = try Self.lines(document)
        #expect(shown == ["First|2", "Updated|9"])
        #expect(try Self.lines(WordDocument(data: document.data())) == shown)
    }

    @Test func aParagraphThatBecomesAHeadingIsInTheTable() throws {
        var document = try Self.open(["First|9"], headings: ["First", "Second"])
        guard case .paragraph(var paragraph) = document.sections[0].blocks.last else {
            Issue.record("the last block is a heading")
            return
        }
        let end = document.sections[0].blocks.count - 1
        paragraph.style = .normal
        document.sections[0].blocks[end] = .paragraph(paragraph)
        document = try WordDocument(data: document.data())
        #expect(try Self.lines(document) == ["First|2"])
        paragraph.style = .heading(1)
        guard case .paragraph(var read) = document.sections[0].blocks[end] else { return }
        read.style = paragraph.style
        document.sections[0].blocks[end] = .paragraph(read)
        #expect(try Self.lines(document).joined().contains("Second"), "the table is built from the headings then")
    }
}
