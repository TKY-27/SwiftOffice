import Foundation
@testable import SwiftDOCX
import SwiftOfficeCore
import Testing

@Suite("HTML, Markdown and text of Word documents say what pages show")
struct WordTextExportTests {
    private static let kinds = ["styles", "numbering", "settings", "footnotes", "endnotes"]

    /// A document of these parts. `more` has further parts by the ID of their relationship, such as headers.
    private static func document(
        _ body: String, _ parts: [String: String] = [:], more: [(id: String, type: String, xml: String)] = []
    ) throws -> WordDocument {
        let main = "/word/document.xml"
        var package = OPCPackage()
        func add(_ path: String, _ type: String, _ root: String, _ xml: String) {
            let text = "<w:\(root) xmlns:w=\"\(WordFixtures.w)\" xmlns:r=\"\(WordFixtures.r)\">\(xml)</w:\(root)>"
            let kind = "application/vnd.openxmlformats-officedocument.wordprocessingml.\(type)+xml"
            package.setBinaryPart(path, contentType: kind, data: Data(text.utf8))
        }
        package.addRelationship(from: "/", type: WordFixtures.rels + "officeDocument", target: "word/document.xml")
        add(main, "document.main", "document", "<w:body>\(body)</w:body>")
        for kind in kinds {
            guard let xml = parts[kind] else { continue }
            add("/word/\(kind).xml", kind, kind, xml)
            package.addRelationship(from: main, type: WordFixtures.rels + kind, target: "\(kind).xml")
        }
        for part in more {
            add("/word/\(part.id).xml", part.type, part.type == "header" ? "hdr" : "ftr", part.xml)
            package.addRelationship(from: main, type: WordFixtures.rels + part.type, target: "\(part.id).xml", preferredId: part.id)
        }
        return try WordDocument(data: package.serialize())
    }

    private static func paragraph(_ text: String, _ properties: String = "", run: String = "") -> String {
        "<w:p><w:pPr>\(properties)</w:pPr><w:r><w:rPr>\(run)</w:rPr><w:t xml:space=\"preserve\">\(text)</w:t></w:r></w:p>"
    }

    private static func style(_ id: String, _ properties: String) -> String { style(id, "paragraph", properties) }

    private static func style(_ id: String, _ type: String, _ properties: String) -> String {
        "<w:style w:type=\"\(type)\" w:styleId=\"\(id)\"><w:name w:val=\"\(id)\"/>\(properties)</w:style>"
    }

    private static func body(_ html: String) -> String {
        guard let start = html.range(of: "<body>\n"), let end = html.range(of: "</body>") else { return html }
        return String(html[start.upperBound..<end.lowerBound])
    }

    // MARK: Text

    @Test func stylesDecideWhatIsBoldItalicStruckAndHidden() throws {
        let styles = Self.style("Loud", "<w:rPr><w:b/><w:i/></w:rPr>") + Self.style("Quiet", "<w:rPr><w:vanish/></w:rPr>")
            + Self.style("Strong", "character", "<w:rPr><w:b/></w:rPr>") + Self.style("Old", "character", "<w:rPr><w:strike/></w:rPr>")
            + Self.style("Gone", "character", "<w:rPr><w:vanish/></w:rPr>")
        func runs(_ list: (String, String)...) -> String {
            list.map { "<w:r><w:rPr><w:rStyle w:val=\"\($0.1)\"/></w:rPr><w:t xml:space=\"preserve\">\($0.0)</w:t></w:r>" }.joined()
        }
        let document = try Self.document(
            Self.paragraph("one", "<w:pStyle w:val=\"Loud\"/>")
                + "<w:p>\(runs(("a", "Strong"), ("b", "Strong"), ("c", "Old"), ("no", "Gone")))</w:p>"
                // Two styles that switch the same thing on cancel out.
                + "<w:p><w:pPr><w:pStyle w:val=\"Quiet\"/></w:pPr>\(runs(("no", "None"), ("seen", "Gone")))</w:p>",
            ["styles": styles]
        )
        #expect(document.plainText() == "one\nabc\nseen")
        #expect(document.markdown() == "***one***\n\n**ab**~~c~~\n\nseen")
        #expect(try Self.body(document.html()) == """
        <main>
        <p><strong><em>one</em></strong></p>
        <p><strong>ab</strong><s>c</s></p>
        <p>seen</p>
        </main>

        """)
        // Everything can still be found and replaced.
        #expect(document.searchText { $0.contains("no") }.count == 2)
    }

    @Test func markdownJoinsRunsThatItCannotTellApart() {
        let runs = [WordRun("a", format: WordRunFormat(isBold: true)), WordRun("b", format: WordRunFormat(isBold: true, color: "FF0000"))]
        let document = WordDocument(blocks: [.paragraph(WordParagraph(content: runs.map { .text($0) } + [.text(WordRun("c"))]))])
        #expect(document.markdown() == "**ab**c")
    }

    @Test func headingsAreAsBoldAsTheirStyle() throws {
        let heading = "<w:style w:type=\"paragraph\" w:styleId=\"Heading"
        let styles = heading + "1\"><w:name w:val=\"heading 1\"/><w:rPr><w:b/></w:rPr></w:style>"
            + heading + "2\"><w:name w:val=\"heading 2\"/><w:rPr><w:i/></w:rPr></w:style>"
        let document = try Self.document(
            Self.paragraph("A", "<w:pStyle w:val=\"Heading1\"/>")
                + Self.paragraph("B", "<w:pStyle w:val=\"Heading1\"/>", run: "<w:b w:val=\"0\"/>")
                + Self.paragraph("C", "<w:pStyle w:val=\"Heading2\"/>"),
            ["styles": styles]
        )
        #expect(document.markdown() == "# A\n\n# B\n\n## *C*")
        let html = try document.html()
        #expect(html.contains("<h1>A</h1>") && html.contains("<h1><span style=\"font-weight: normal\">B</span></h1>"))
        #expect(html.contains("<h2 style=\"font-weight: normal\"><em>C</em></h2>"))
    }

    @Test func neighboursWithTheSameLinesShareABox() throws {
        let side = "w:sz=\"8\" w:space=\"4\" w:color=\"00FF00\"/>"
        let box = "<w:pPr><w:pBdr><w:top w:val=\"single\" \(side)<w:bottom w:val=\"double\" \(side)</w:pBdr></w:pPr>"
        let boxed = "<w:pStyle w:val=\"Box\"/>"
        let document = try Self.document(
            Self.paragraph("a", boxed) + Self.paragraph("b", boxed) + Self.paragraph("c") + Self.paragraph("d", boxed),
            ["styles": Self.style("Box", box)]
        )
        let html = try document.html()
        let top = "border-top: 1pt solid #00FF00; padding-top: 4pt", bottom = "border-bottom: 3pt double #00FF00; padding-bottom: 4pt"
        #expect(html.contains("<p style=\"\(top); margin-bottom: 0\">a</p>\n<p style=\"margin-top: 0; \(bottom)\">b</p>\n<p>c</p>"))
        #expect(html.contains("<p style=\"\(top); \(bottom)\">d</p>"))
    }

    // MARK: Lists

    private static func level(_ index: Int, _ format: String, _ text: String) -> String {
        "<w:lvl w:ilvl=\"\(index)\"><w:start w:val=\"1\"/><w:numFmt w:val=\"\(format)\"/><w:lvlText w:val=\"\(text)\"/></w:lvl>"
    }

    private static func item(_ text: String, _ list: Int, level: Int = 0) -> String {
        paragraph(text, "<w:numPr><w:ilvl w:val=\"\(level)\"/><w:numId w:val=\"\(list)\"/></w:numPr>")
    }

    private static func numbering(_ lists: String...) -> [String: String] {
        let definitions = lists.enumerated().map { "<w:abstractNum w:abstractNumId=\"\($0.offset)\">\($0.element)</w:abstractNum>" }
        let instances = lists.indices.map { "<w:num w:numId=\"\($0 + 1)\"><w:abstractNumId w:val=\"\($0)\"/></w:num>" }
        return ["numbering": (definitions + instances).joined()]
    }

    @Test func listsHaveTheMarkersOfPages() throws {
        let document = try Self.document(
            Self.item("a", 1) + Self.item("b", 1, level: 1) + Self.item("c", 1, level: 1) + Self.paragraph("x") + Self.item("d", 1)
                + Self.item("e", 2) + Self.item("f", 3) + Self.item("g", 4) + Self.item("h", 5),
            Self.numbering(
                Self.level(0, "decimal", "%1.") + Self.level(1, "decimal", "%1.%2"), Self.level(0, "lowerRoman", "%1."),
                Self.level(0, "none", ""), Self.level(0, "decimal", "%1)"), Self.level(0, "bullet", "–")
            )
        )
        #expect(document.markdown() == """
        1. a
           - 1.1 b
           - 1.2 c

        x

        2. d
        - i. e

        f

        1) g
        - h
        """)
        #expect(try Self.body(document.html()) == """
        <main>
        <ol>
        <li>a<ol>
        <li style="list-style-type: '1.1 '">b</li>
        <li style="list-style-type: '1.2 '">c</li></ol>
        </li></ol>
        <p>x</p>
        <ol start="2">
        <li>d</li>
        <li value="1" style="list-style-type: lower-roman">e</li></ol>
        <ul>
        <li style="list-style-type: none">f</li></ul>
        <ol>
        <li style="list-style-type: '1) '">g</li></ol>
        <ul>
        <li style="list-style-type: '– '">h</li></ul>
        </main>

        """)
    }

    @Test func aMarkerCannotLeaveItsPlace() throws {
        let attack = "&quot;'\\&lt;/style&gt;;&#10;%1"
        let html = try Self.document(Self.item("a", 1), Self.numbering(Self.level(0, "decimal", attack))).html()
        let line = try #require(html.split(separator: "\n").first { $0.hasPrefix("<li") })
        #expect(line == "<li style=\"list-style-type: '\\22 \\27 \\5c \\3c \\2f style\\3e \\3b \\a 1 '\">a</li></ol>")
    }

    @Test func aHeadingIsOneLineOfMarkdown() {
        let heading = WordParagraph(content: [.text(WordRun("a")), .lineBreak, .text(WordRun("b"))], style: .heading(2))
        #expect(WordDocument(blocks: [.paragraph(heading)]).markdown() == "## a b")
    }

    @Test func numberedHeadingsStayHeadingsAndCellsShowNumbers() throws {
        let numbered = "<w:pStyle w:val=\"Heading1\"/><w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"1\"/></w:numPr>"
        var parts = Self.numbering(Self.level(0, "upperRoman", "%1."))
        parts["styles"] = "<w:style w:type=\"paragraph\" w:styleId=\"Heading1\"><w:name w:val=\"heading 1\"/>"
            + "<w:rPr><w:b/></w:rPr></w:style>"
        let table = "<w:tbl><w:tr><w:tc>\(Self.item("cell", 1))</w:tc></w:tr></w:tbl>"
        let document = try Self.document(Self.paragraph("Start", numbered) + table + Self.item("end", 1), parts)
        #expect(document.markdown() == "# I. Start\n\n| II. cell |\n| --- |\n\n- III. end")
        let html = try document.html()
        #expect(html.contains("<h1>I. Start</h1>"))
        #expect(html.contains("<ol start=\"2\">\n<li style=\"list-style-type: upper-roman\">cell</li></ol>"))
        #expect(html.contains("<ol start=\"3\">\n<li style=\"list-style-type: upper-roman\">end</li></ol>"))
    }

    @Test(arguments: [
        ("lowerRoman", "iv", "value=\"4\" style=\"list-style-type: lower-roman\""), ("none", "*", "style=\"list-style-type:none\"")
    ])
    func notesHaveTheNumbersOfTheSettings(format: String, mark: String, attributes: String) throws {
        let document = try Self.document("<w:p><w:r><w:endnoteReference w:id=\"4\"/></w:r></w:p>", [
            "settings": "<w:endnotePr><w:numFmt w:val=\"\(format)\"/><w:numStart w:val=\"4\"/></w:endnotePr>",
            "endnotes": "<w:endnote w:id=\"4\">\(Self.paragraph("note"))</w:endnote>"
        ])
        let html = try document.html()
        #expect(html.contains("<a href=\"#en-4\">[\(mark)]</a>"))
        #expect(html.contains("<li id=\"en-4\" \(attributes)>"))
    }

    // MARK: Tables

    private static func table(_ properties: String, _ rows: String...) -> String {
        "<w:tbl><w:tblPr>\(properties)</w:tblPr>\(rows.joined())</w:tbl>"
    }

    private static func row(_ properties: String, _ cells: String...) -> String {
        "<w:tr><w:trPr>\(properties)</w:trPr>\(cells.map { "<w:tc>\(paragraph($0))</w:tc>" }.joined())</w:tr>"
    }

    @Test func skippedColumnsStayEmpty() throws {
        let document = try Self.document(Self.table(
            "", Self.row("", "a", "b", "c"), Self.row("<w:gridBefore w:val=\"2\"/>", "d"), Self.row("<w:gridAfter w:val=\"1\"/>", "e", "f")
        ))
        #expect(document.markdown() == "| a | b | c |\n| --- | --- | --- |\n|  |  | d |\n| e | f |  |")
        let html = try document.html()
        #expect(html.contains("<tr><td colspan=\"2\" style=\"border: none\"></td><td><p>d</p>\n</td></tr>"))
        #expect(html.contains("<td><p>f</p>\n</td><td style=\"border: none\"></td></tr>"))
    }

    @Test("The style colours the first row only if the table asks for it, also if that row is repeated", arguments: [true, false])
    func fillsOfTableStyles(isFirstRowSpecial: Bool) throws {
        let first = "<w:tblStylePr w:type=\"firstRow\"><w:rPr><w:b/><w:color w:val=\"FFFFFF\"/></w:rPr>"
            + "<w:tcPr><w:shd w:val=\"clear\" w:fill=\"800080\"/></w:tcPr></w:tblStylePr>"
        let look = "<w:tblStyle w:val=\"T\"/><w:tblLook w:firstRow=\"\(isFirstRowSpecial ? 1 : 0)\" w:firstColumn=\"0\" w:noVBand=\"1\"/>"
        let document = try Self.document(
            Self.table(look, Self.row("<w:tblHeader/>", "head"), Self.row("", "cell")),
            ["styles": Self.style("T", "table", "<w:tcPr><w:shd w:val=\"clear\" w:fill=\"00FF00\"/></w:tcPr>" + first)]
        )
        let html = try document.html()
        #expect(html.contains("<td style=\"background-color: #00FF00\"><p>cell</p>"))
        #expect(html.contains("<th style=\"background-color: #800080; color: #FFFFFF\"><p><strong>head</strong></p>") == isFirstRowSpecial)
        #expect(html.contains("<th style=\"background-color: #00FF00\"><p>head</p>") != isFirstRowSpecial)
        #expect(document.markdown().contains("**head**") == isFirstRowSpecial)
        let page = try String(decoding: document.export(.svg), as: UTF8.self)
        #expect(page.contains("800080") == isFirstRowSpecial)
    }

    // MARK: Headers and footers

    @Test func everyHeaderAndFooterIsThereOnce() throws {
        func references(_ ids: String...) -> String {
            ids.map { id in
                let kind = id.hasPrefix("h") ? "header" : "footer", type = id.hasSuffix("First") ? "first" : "default"
                return "<w:\(kind)Reference w:type=\"\(type)\" r:id=\"\(id)\"/>"
            }.joined()
        }
        let ids = ["h1", "h1First", "f1", "f1First", "h2"]
        let body = Self.paragraph("one", "<w:sectPr>\(references("h1", "h1First", "f1", "f1First"))<w:titlePg/></w:sectPr>")
            // Takes over everything but the look of its first page, which does not count without `titlePg`.
            + Self.paragraph("two", "<w:sectPr/>")
            + Self.paragraph("three") + "<w:sectPr>\(references("h2"))</w:sectPr>"
        let document = try Self.document(
            body, more: ids.map { ($0, $0.hasPrefix("h") ? "header" : "footer", Self.paragraph($0)) }
        )
        #expect(try Self.body(document.html()) == """
        <header class="first-page">
        <p>h1First</p>
        </header>
        <header>
        <p>h1</p>
        </header>
        <main>
        <p>one</p>
        <footer class="first-page">
        <p>f1First</p>
        </footer>
        <p>two</p>
        <header>
        <p>h2</p>
        </header>
        <p>three</p>
        </main>
        <footer>
        <p>f1</p>
        </footer>

        """)
    }

    // MARK: Imported files

    @Test func aFileInsideTheTextGivesAWarning() throws {
        var package = try OPCPackage(data: WordDocument(blocks: [.paragraph("x")]).data())
        #expect(try WordDocument(data: package.serialize()).validate().issues.isEmpty)
        package.setBinaryPart("/word/chunk.htm", contentType: "text/html", data: Data("<p>y</p>".utf8))
        package.addRelationship(from: "/word/document.xml", type: WordFixtures.rels + "aFChunk", target: "chunk.htm")
        let issues = try WordDocument(data: package.serialize()).validate().issues
        #expect(issues.map(\.code) == ["IMPORT_CONTENT_DROPPED"] && issues.first?.severity == .warning)
    }
}
