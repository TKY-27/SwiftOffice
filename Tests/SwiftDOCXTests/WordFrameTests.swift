import Foundation
@testable import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import Testing

@Suite("Paragraph frames, and what objects are placed relative to")
struct WordFrameTests {
    private static let namespaces = """
    xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:v="urn:schemas-microsoft-com:vml" \
    xmlns:w10="urn:schemas-microsoft-com:office:word" \
    xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" \
    xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" \
    xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" \
    xmlns:wps="http://schemas.microsoft.com/office/word/2010/wordprocessingShape"
    """

    /// The first line of a paragraph on the pages, in points from the corner of the text.
    private struct Line: Equatable {
        let page: Int
        let x: Double
        let y: Double
    }

    private static func pages(
        _ blocks: String, section: String = "", styles: String = "", header: String = "", compatibility: Int = 15
    ) throws -> OfficePages {
        var package = try OPCPackage(data: WordDocument(blocks: [.paragraph("x")]).data())
        var section = section
        if !header.isEmpty {
            package.addRelationship(from: "/word/document.xml", type: WordFixtures.rels + "header", target: "header9.xml")
            let relationships = package.relationships(for: "/word/document.xml")
            let id = try #require(relationships.first { $0.target == "header9.xml" }).id
            package.setBinaryPart("/word/header9.xml", data: Data("<w:hdr \(namespaces)>\(header)</w:hdr>".utf8))
            section = "<w:headerReference w:type=\"default\" r:id=\"\(id)\"/>" + section
        }
        package.addRelationship(from: "/word/document.xml", type: WordFixtures.rels + "settings", target: "settings.xml")
        package.setBinaryPart("/word/settings.xml", data: Data("""
        <w:settings \(namespaces)><w:compat><w:compatSetting w:name="compatibilityMode" \
        w:uri="http://schemas.microsoft.com/office/word" w:val="\(compatibility)"/></w:compat></w:settings>
        """.utf8))
        package.setBinaryPart("/word/document.xml", data: Data("""
        <w:document \(namespaces)><w:body>\(blocks)<w:sectPr><w:pgSz w:w="12240" w:h="15840"/><w:pgMar w:top="1440" \
        w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/>\(section)</w:sectPr>\
        </w:body></w:document>
        """.utf8))
        if !styles.isEmpty {
            package.setBinaryPart("/word/styles.xml", data: Data("<w:styles \(namespaces)>\(styles)</w:styles>".utf8))
        }
        return try WordDocument(data: package.serialize()).pages()
    }

    private static func paragraph(
        _ text: String, _ properties: String = "", before: Double = 0, after: Double = 0, runs: String = ""
    ) -> String {
        """
        <w:p><w:pPr>\(properties)<w:spacing w:before="\(Int(before * 20))" w:after="\(Int(after * 20))"/></w:pPr>\(runs)\
        <w:r><w:t xml:space="preserve">\(text)</w:t></w:r></w:p>
        """
    }

    /// Texts with their places, also those in groups.
    private static func lines(on pages: OfficePages) throws -> [String: Line] {
        var result: [String: Line] = [:]
        func add(_ elements: [PageElement], page: Int, x: Double, y: Double) {
            for element in elements {
                let place = (x: x + (element.frame?.x.points ?? 0), y: y + (element.frame?.y.points ?? 0))
                let text: TextBody? = switch element {
                case .textBox(let box): box.text
                case .shape(let shape): shape.text
                default: nil
                }
                if case .group(let group) = element { add(group.elements, page: page, x: place.x, y: place.y) }
                guard let word = text?.plainText.split(separator: " ").first.map(String.init), result[word] == nil else { continue }
                result[word] = Line(page: page, x: place.x - 72, y: place.y - 72)
            }
        }
        for index in 0..<pages.count { add(try pages.page(at: index).elements, page: index, x: 0, y: 0) }
        return result
    }

    // MARK: - Space before the paragraph

    private static let objects = [
        "DrawingML": """
        <w:r><w:drawing><wp:anchor behindDoc="0"><wp:positionH relativeFrom="column"><wp:posOffset>3810000</wp:posOffset></wp:positionH>\
        <wp:positionV relativeFrom="paragraph"><wp:posOffset>63500</wp:posOffset></wp:positionV><wp:extent cx="762000" cy="254000"/>\
        <wp:wrapSquare wrapText="bothSides"/><a:graphic><a:graphicData \
        uri="http://schemas.microsoft.com/office/word/2010/wordprocessingShape"><wps:wsp><wps:spPr><a:prstGeom prst="rect"/></wps:spPr>\
        <wps:txbx><w:txbxContent>\(paragraph("Object"))</w:txbxContent></wps:txbx>\
        <wps:bodyPr anchor="t" lIns="0" tIns="0" rIns="0" bIns="0"/></wps:wsp></a:graphicData></a:graphic></wp:anchor></w:drawing></w:r>
        """,
        "VML": """
        <w:r><w:pict><v:rect style="position:absolute;margin-left:300pt;margin-top:5pt;width:60pt;height:20pt;z-index:1">\
        <v:textbox inset="0,0,0,0"><w:txbxContent>\(paragraph("Object"))</w:txbxContent></v:textbox></v:rect></w:pict></w:r>
        """
    ]

    @Test("Offsets count from above the space before a paragraph", arguments: ["DrawingML", "VML"])
    func offsetsIgnoreTheSpaceBefore(kind: String) throws {
        let object = try #require(Self.objects[kind])
        func offset(_ above: String, _ properties: String = "", isOnNextPage: Bool = false) throws -> Double {
            let lines = try Self.lines(on: Self.pages(above + Self.paragraph("Text", properties, before: 30, after: 10, runs: object)))
            let (own, text) = (try #require(lines["Object"]), try #require(lines["Text"]))
            #expect(own.page == text.page && (own.page == 1) == isOnNextPage)
            return ((text.y - own.y) * 100).rounded() / 100
        }
        #expect(try offset("") == 25)
        #expect(try offset(Self.paragraph("Above")) == 25)
        #expect(try offset(Self.paragraph("Above", after: 10)) == 15, "20 of the 30 points are the space of the paragraph")
        #expect(try offset(Self.paragraph("Above", after: 40)) == -5, "the space after the paragraph above is larger")
        let contextual = "<w:contextualSpacing/>"
        #expect(try offset(Self.paragraph("Above", contextual, after: 10), contextual) == -5, "there is no space between them")
        #expect(try offset(Self.paragraph("Above"), "<w:pageBreakBefore/>", isOnNextPage: true) == 25)
        let full = Self.paragraph("Above", after: 640)
        #expect(try offset(full, isOnNextPage: true) == -5, "after an automatic break there is no space before")
    }

    // MARK: - Frames

    private static let base = "w:w=\"2000\" w:h=\"1000\" w:hRule=\"exact\" w:wrap=\"around\" w:vAnchor=\"text\" w:x=\"1000\" w:y=\"200\""
    private static let long = (0..<120).map { "word\($0)" }.joined(separator: " ")

    private static func frame(_ text: String, _ attributes: String, properties: String = "") -> String {
        paragraph(text, "<w:framePr \(attributes)/>" + properties)
    }

    /// Every line of text on a page: where it starts and ends, and its top.
    private static func boxes(_ blocks: String) throws -> [(text: String, left: Double, right: Double, top: Double)] {
        try pages(blocks).page(at: 0).elements.compactMap { element in
            guard case .textBox(let box) = element else { return nil }
            return (box.text.plainText, box.frame.x.points - 72, box.frame.maxX.points - 72, box.frame.y.points - 72)
        }
    }

    /// Text around a frame that covers 50 to 150 points across and starts 10 points below the first of three paragraphs.
    @Test("Text goes around a frame", arguments: [
        ("around", 0.0, 150.0), ("tight", 0, 150), ("auto", 150, 150), ("through", 150, 150), ("notBeside", nil, nil), ("none", 0, nil)
    ] as [(String, Double?, Double?)])
    func wraps(wrap: String, first: Double?, second: Double?) throws {
        let frame = Self.frame("Framed", Self.base.replacingOccurrences(of: "around", with: wrap))
        let blocks = Self.paragraph("Above") + frame + Self.paragraph(Self.long)
        let above = try #require(try Self.boxes(blocks).first { $0.text == "Above" })
        let lines = try Self.lines(on: Self.pages(blocks))
        let (own, text) = (try #require(lines["Framed"]), try #require(lines["word0"]))
        let pitch = try #require(Self.boxes(Self.paragraph("One") + Self.paragraph("Two")).last).top
        #expect(above.top == 0 && abs(own.x - 50) < 0.01 && abs(own.y - pitch - 10) < 0.01)
        let beside = try Self.boxes(blocks).filter { $0.top > own.y && $0.top < own.y + 36 }
        #expect(beside.map(\.left).min().map { ($0 * 10).rounded() / 10 } == first)
        if let second {
            #expect(beside.contains { abs($0.left - second) < 0.1 } && beside.allSatisfy { $0.right <= 50.1 || $0.left >= 149.9 })
        }
        if wrap == "notBeside" { #expect(abs(text.y - own.y - 50) < 0.01) }
    }

    @Test("Where a frame stands", arguments: [
        // The page is 612 by 792 points with margins of 72.
        ("w:hAnchor=\"margin\" w:vAnchor=\"margin\" w:xAlign=\"right\" w:yAlign=\"bottom\"", 368.0, 598.0),
        ("w:hAnchor=\"page\" w:vAnchor=\"page\" w:xAlign=\"center\" w:yAlign=\"center\"", 184, 299),
        ("w:hAnchor=\"page\" w:vAnchor=\"page\" w:x=\"2000\" w:y=\"3000\"", 28, 78),
        ("w:x=\"600\" w:y=\"3000\"", 30, 150),
        ("w:x=\"600\" w:xAlign=\"right\" w:y=\"3000\" w:yAlign=\"top\"", 368, 0),
        ("w:vAnchor=\"page\" w:y=\"-400\" w:hAnchor=\"page\" w:x=\"-400\"", -72, -72)
    ])
    func places(attributes: String, x: Double, y: Double) throws {
        for direction in ["", "<w:bidi/>"] {
            let frame = Self.frame("Framed", "w:w=\"2000\" w:h=\"1000\" " + attributes)
            let blocks = Self.paragraph("Above") + frame + Self.paragraph("Text", direction)
            let line = try #require(try Self.lines(on: Self.pages(blocks))["Framed"])
            #expect(abs(line.x - x) < 0.01 && abs(line.y - y) < 0.01, "\(line)")
        }
    }

    @Test func paragraphsWithTheSameSettingsShareAFrame() throws {
        let other = Self.base.replacingOccurrences(of: "w:x=\"1000\"", with: "w:x=\"5000\"")
        let blocks = Self.frame("One", Self.base) + Self.frame("Two", Self.base) + Self.frame("Three", other) + Self.paragraph("Text")
        let lines = try Self.lines(on: Self.pages(blocks))
        let (one, two, three) = (try #require(lines["One"]), try #require(lines["Two"]), try #require(lines["Three"]))
        #expect(one.x == two.x && two.y > one.y && three.x == 250 && three.y == one.y)
        // Right at the text, frames do not cover each other.
        let title = "w:w=\"9000\" w:wrap=\"notBeside\" w:vAnchor=\"text\" w:y=\"1\""
        let stacked = try Self.lines(on: Self.pages(
            Self.frame("Title", title) + Self.frame("Author", title + " w:hAnchor=\"margin\"") + Self.paragraph("Text")
        ))
        let tops = try ["Title", "Author", "Text"].map { try #require(stacked[$0]).y }
        #expect(tops == tops.sorted() && tops[1] - tops[0] > 10 && tops[2] - tops[1] > 10)
        let row = (0..<50).map { Self.frame("Frame\($0)", title + " w:h=\"400\" w:hSpace=\"\($0)\"") }.joined()
        let places = try Self.lines(on: Self.pages(Self.paragraph("Above") + row + Self.paragraph("Text")))
        let last = try #require(places["Frame49"])
        #expect(last.page == 1 && last.y < 400 && places.values.allSatisfy { $0.y < 648 }, "as many as fit on each page")
    }

    @Test func aFrameIsAsLargeAsItsContentOrAsTheFileSays() throws {
        func right(_ attributes: String, _ text: String = "Framed text", properties: String = "") throws -> Double {
            let box = "<w:pBdr><w:right w:val=\"single\" w:sz=\"8\"/><w:bottom w:val=\"single\" w:sz=\"8\"/></w:pBdr>" + properties
            let page = try Self.pages(Self.frame(text, attributes, properties: box) + Self.paragraph("Text")).page(at: 0)
            return try #require(Self.shapes(page.elements).map(\.frame.maxX.points).max())
        }
        let automatic = try right("w:wrap=\"around\"")
        #expect(automatic > 40 && automatic < 80)
        #expect(try abs(right("w:wrap=\"around\"", properties: "<w:jc w:val=\"center\"/>") - automatic) < 0.01)
        #expect(try right("w:wrap=\"around\"", properties: "<w:bidi/>") < 80)
        #expect(try abs(right("w:w=\"3000\"") - 151) < 0.01)
        // The frame ends with its longest line, so its exact width depends on the fonts of the computer.
        let full = try right("w:wrap=\"around\"", Self.long)
        #expect(full > 400 && full < 470, "no wider than the column")

        func height(_ attributes: String, lines: Int = 1) throws -> Double {
            let frame = Self.frame("Line", "w:w=\"2000\" w:wrap=\"notBeside\" w:vAnchor=\"text\" w:y=\"1\" " + attributes)
            let blocks = String(repeating: frame, count: lines) + Self.paragraph("Text")
            return try #require(try Self.lines(on: Self.pages(blocks))["Text"]).y - 0.05
        }
        let line = try height("")
        #expect(try abs(height("w:h=\"1000\"") - 50) < 0.01 && abs(height("w:h=\"1000\" w:hRule=\"auto\"") - line) < 0.01)
        #expect(try abs(height("w:h=\"1000\"", lines: 9) - 9 * line) < 0.01)
        #expect(try abs(height("w:h=\"1000\" w:hRule=\"exact\"", lines: 9) - 50) < 0.01)
        let exact = Self.frame("Line", Self.base)
        let clipped = try Self.pages(String(repeating: exact, count: 9) + Self.paragraph("Text")).page(at: 0)
        #expect(Self.groups(clipped.elements).contains { $0.clipsToFrame })
        let whole = try Self.pages(exact + Self.paragraph("Text")).page(at: 0)
        #expect(!Self.groups(whole.elements).contains { $0.clipsToFrame })
    }

    private static func groups(_ elements: [PageElement]) -> [ShapeGroup] {
        elements.flatMap { element -> [ShapeGroup] in if case .group(let group) = element { [group] + groups(group.elements) } else { [] } }
    }

    private static func shapes(_ elements: [PageElement]) -> [AutoShape] {
        (elements + groups(elements).flatMap(\.elements)).compactMap { if case .shape(let shape) = $0 { shape } else { nil } }
    }

    @Test func stylesBringFrames() throws {
        let style = { (id: String, base: String, frame: String) in
            """
            <w:style w:type="paragraph" w:styleId="\(id)"><w:name w:val="\(id)"/>\(base.isEmpty ? "" : "<w:basedOn w:val=\"\(base)\"/>")\
            <w:pPr>\(frame)</w:pPr></w:style>
            """
        }
        let styles = style("Address", "", "<w:framePr w:w=\"2000\" w:wrap=\"around\" w:vAnchor=\"text\" w:xAlign=\"right\" w:y=\"400\"/>")
            + style("Child", "Address", "")
        func line(_ properties: String) throws -> Line {
            try #require(try Self.lines(on: Self.pages(
                Self.paragraph("Framed", properties) + Self.paragraph("Text"), styles: styles
            ))["Framed"])
        }
        #expect(try line("<w:pStyle w:val=\"Child\"/>") == Line(page: 0, x: 368, y: 20))
        #expect(try line("<w:pStyle w:val=\"Child\"/><w:framePr w:wrap=\"around\"/>") == Line(page: 0, x: 368, y: 20))
        #expect(try line("<w:pStyle w:val=\"Child\"/><w:framePr w:x=\"200\"/>") == Line(page: 0, x: 10, y: 20), "instead of the alignment")
        let cancelled = """
        <w:pStyle w:val="Address"/><w:framePr w:w="0" w:wrap="auto" w:vAnchor="margin" w:hAnchor="text" w:xAlign="left" w:yAlign="inline"/>
        """
        #expect(try line(cancelled) == Line(page: 0, x: 0, y: 0))
        let text = try Self.lines(on: Self.pages(Self.paragraph("Framed", cancelled) + Self.paragraph("Text"), styles: styles))["Text"]
        #expect(try #require(text).y > 10, "the paragraph takes its line")
    }

    @Test func dropCapsStandBesideOrBeforeTheText() throws {
        func cap(_ kind: String) -> String {
            """
            <w:p><w:pPr><w:framePr w:dropCap="\(kind)" w:lines="3" w:hSpace="100" w:wrap="around" w:vAnchor="text" w:hAnchor="text"/>\
            <w:spacing w:before="0" w:after="0" w:line="720" w:lineRule="exact"/></w:pPr><w:r><w:rPr><w:sz w:val="90"/></w:rPr>\
            <w:t>D</w:t></w:r></w:p>
            """
        }
        let text = """
        <w:p><w:pPr><w:spacing w:before="0" w:after="0" w:line="240" w:lineRule="exact"/></w:pPr><w:r><w:t>\(Self.long)</w:t></w:r></w:p>
        """
        let drop = try Self.boxes(cap("drop") + text)
        #expect(drop.filter { $0.left > 25 }.count == 3 && drop.count > 4, "three lines stand beside the letter")
        let margin = cap("margin") + text
        let beside = try Self.boxes(margin)
        #expect(beside.allSatisfy { $0.left == 0 })
        let letter = try #require(try Self.lines(on: Self.pages(margin))["D"])
        #expect(letter.x < -25)
    }

    @Test func framesMoveWithTheParagraphBelowThem() throws {
        let frame = Self.frame("Framed", Self.base)
        func lines(_ blocks: String) throws -> [String: Line] { try Self.lines(on: Self.pages(blocks)) }
        let spaced = try lines(Self.paragraph("Above") + frame + Self.paragraph("Text", before: 30))
        #expect(try abs(#require(spaced["Text"]).y - #require(spaced["Framed"]).y - 20) < 0.01, "from above the space before")
        let broken = try lines(Self.paragraph("Above") + frame + Self.paragraph("Text", "<w:pageBreakBefore/>"))
        #expect(broken["Framed"] == Line(page: 1, x: 50, y: 10))
        let run = "<w:r><w:br w:type=\"page\"/></w:r>"
        #expect(try lines(Self.paragraph("Above") + frame + Self.paragraph("Text", runs: run))["Framed"] == Line(page: 1, x: 50, y: 10))
        let filled = try lines(Self.paragraph("Above", after: 640) + frame + Self.paragraph("Text"))
        #expect(filled["Framed"] == Line(page: 1, x: 50, y: 10))
        // Without a paragraph below, frames stand where one would start.
        let last = try lines(Self.paragraph("Above") + frame)
        let above = try #require(try lines(Self.paragraph("One") + Self.paragraph("Two"))["Two"]).y
        #expect(try abs(#require(last["Framed"]).y - above - 10) < 0.01)
        let table = """
        <w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w="5000"/></w:tblGrid><w:tr><w:tc>\(Self.paragraph("Cell"))</w:tc></w:tr></w:tbl>
        """
        let below = try lines(frame + table + Self.paragraph("End"))
        #expect(try #require(below["Cell"]).y >= 60, "a table goes below the frame")
    }

    @Test func framesInColumnsCountFromTheColumnOrThePage() throws {
        let breaks = "<w:r><w:br w:type=\"column\"/></w:r>"
        let columns = "<w:cols w:num=\"2\" w:space=\"720\"/>"
        for (anchor, x) in [("text", 302.0), ("margin", 50), ("page", -22)] {
            let frame = Self.frame("Framed", Self.base + " w:hAnchor=\"\(anchor)\"")
            let blocks = Self.paragraph("One") + Self.paragraph("", runs: breaks) + frame + Self.paragraph("Text")
            let line = try #require(try Self.lines(on: Self.pages(blocks, section: columns))["Framed"])
            #expect(abs(line.x - x) < 0.01, "\(anchor): \(line)")
        }
    }

    @Test("Text of a header", arguments: [(12, 0.0), (15, 100)])
    func headers(compatibility: Int, left: Double) throws {
        let size = "w:w=\"2000\" w:h=\"1400\" w:hRule=\"exact\""
        let frame = Self.frame("Framed", size + " w:wrap=\"around\" w:vAnchor=\"text\" w:x=\"1\" w:y=\"1\"")
        let header = frame + Self.paragraph("Head") + Self.paragraph("Second")
        let lines = try Self.lines(on: Self.pages(Self.paragraph("Body"), header: header, compatibility: compatibility))
        #expect(try abs(#require(lines["Framed"]).y + 36) < 0.1)
        #expect(try abs(#require(lines["Head"]).x - left) < 0.1 && #require(lines["Head"]).y == -36)
        #expect(try #require(lines["Second"]).x == 0, "only the paragraph below the frame makes way")
        #expect(try abs(#require(lines["Body"]).x - 100) < 0.1, "and the text of the page")
    }

    @Test func framesInCellsAndTallOnesStayInTheText() throws {
        let cell = Self.frame("Framed", Self.base) + Self.paragraph("Cell")
        let table = "<w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w=\"5000\"/></w:tblGrid><w:tr><w:tc>\(cell)</w:tc></w:tr></w:tbl>"
        let inTable = try Self.lines(on: Self.pages(table + Self.paragraph("End")))
        #expect(try #require(inTable["Framed"]).x == #require(inTable["Cell"]).x && #require(inTable["Cell"]).y > 10)
        let tall = Self.paragraph("Above") + String(repeating: Self.frame("Framed", "w:w=\"2000\" w:wrap=\"around\""), count: 80)
        #expect(try Self.pages(tall + Self.paragraph("Text")).count == 2)
    }

    @Test func headingsInFramesAreOnThePageOfTheFrame() throws {
        var package = try OPCPackage(data: WordDocument(blocks: [.paragraph("x")]).data())
        let blocks = Self.paragraph("Above") + Self.paragraph("In a frame", "<w:pStyle w:val=\"Heading1\"/><w:framePr \(Self.base)/>")
            + Self.paragraph("Next", "<w:pStyle w:val=\"Heading1\"/><w:pageBreakBefore/>")
        package.setBinaryPart("/word/document.xml", data: Data("""
        <w:document \(Self.namespaces)><w:body>\(blocks)</w:body></w:document>
        """.utf8))
        package.setBinaryPart("/word/styles.xml", data: Data("""
        <w:styles \(Self.namespaces)><w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/>\
        <w:pPr><w:outlineLvl w:val="0"/></w:pPr></w:style></w:styles>
        """.utf8))
        let document = try WordDocument(data: package.serialize())
        var flow = WordFlow(width: 468, height: 648, resolvedStyles: document.resolvedStyles.completed(home: nil), pageSetup: .letter)
        try flow.compose(document.sections[0].blocks)
        #expect(flow.recordedHeadings.map(\.title) == ["In a frame", "Next"])
        #expect(flow.recordedHeadings.map(\.columnIndex) == [1, 1])
    }

    @Test("Numbers no frame can have", arguments: ["1e308", "-1e308", "nan", "inf", "99999999999999999999", "-31680", "", "x"])
    func hostileNumbers(value: String) throws {
        for anchor in ["text", "margin", "page"] {
            for wrap in ["around", "notBeside", "none"] {
                let numbers = ["w", "h", "x", "y", "hSpace", "vSpace", "lines"].map { "w:\($0)=\"\(value)\" " }.joined()
                let anchors = "w:wrap=\"\(wrap)\" w:hAnchor=\"\(anchor)\" w:vAnchor=\"\(anchor)\" w:hRule=\"exact\""
                let frame = Self.frame("Framed", numbers + anchors)
                let pages = try Self.pages(Self.paragraph("Above") + frame + Self.paragraph(Self.long))
                #expect((1...3).contains(pages.count))
                let line = try Self.lines(on: pages)["word0"]
                #expect(line != nil)
            }
        }
    }

    @Test func savingKeepsFrames() throws {
        var package = try OPCPackage(data: WordDocument(blocks: [.paragraph("x")]).data())
        let frame = "<w:framePr \(Self.base)/>"
        package.setBinaryPart("/word/document.xml", data: Data("""
        <w:document \(Self.namespaces)><w:body>\(Self.paragraph("Framed", frame))\(Self.paragraph("Text"))</w:body></w:document>
        """.utf8))
        var document = try WordDocument(data: package.serialize())
        _ = try document.pages()
        document.append(.paragraph("More"))
        let saved = try OPCPackage(data: document.data())
        #expect(String(decoding: try #require(saved.partData("/word/document.xml")), as: UTF8.self).contains(frame))
    }
}
