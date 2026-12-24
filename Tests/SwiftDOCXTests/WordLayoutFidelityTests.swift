#if canImport(Dispatch)
import Dispatch
#endif
import Foundation
import Testing
@testable import SwiftDOCX
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender

/// Page geometry of imported documents, compared with what the specification and Word prescribe.
@Suite("DOCX layout follows Word")
struct WordLayoutFidelityTests {
    private struct Line {
        let text: String
        let frame: OfficeFrame
        let style: TextStyle
        var x: Double { frame.x.points }
        var y: Double { frame.y.points }
        var height: Double { frame.height.points }
    }

    /// No spacing, single line height and no widow control unless a test asks for them.
    private static let plainDefaults = """
    <w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Helvetica" w:hAnsi="Helvetica" w:eastAsia="Hiragino Mincho ProN"/>\
    <w:sz w:val="20"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr/></w:pPrDefault></w:docDefaults>\
    <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/>\
    <w:pPr><w:widowControl w:val="0"/></w:pPr></w:style>
    """

    /// 300 pt of text height on a 400 pt page, 200 pt wide.
    private static let smallPage = """
    <w:pgSz w:w="6000" w:h="8000"/><w:pgMar w:top="1000" w:right="1000" w:bottom="1000" w:left="1000" \
    w:header="0" w:footer="0" w:gutter="0"/>
    """

    private static func open(
        _ body: String,
        section: String = "",
        styles: String = "",
        numbering: String = WordFixtures.numbering,
        settings: String? = nil
    ) throws -> WordDocument {
        try WordDocument(data: WordFixtures.package(
            document: WordFixtures.wrap(body + "<w:sectPr>\(smallPage)\(section)</w:sectPr>"),
            styles: WordFixtures.wrapStyles(plainDefaults + styles),
            numbering: numbering,
            settings: settings.map { "<w:settings xmlns:w=\"\(WordFixtures.w)\">\($0)</w:settings>" }
        ))
    }

    private static func lines(_ page: OfficePage) -> [Line] {
        page.elements.compactMap { element in
            guard case .textBox(let box) = element, let run = box.text.paragraphs.first?.runs.first,
                  !box.text.plainText.isEmpty else { return nil }
            return Line(text: box.text.plainText, frame: box.frame, style: run.style)
        }.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
    }

    private static func pages(_ document: WordDocument) throws -> [[Line]] {
        try document.allPages().map(lines)
    }

    private static func paragraph(_ text: String, _ properties: String = "") -> String {
        "<w:p><w:pPr>\(properties)</w:pPr><w:r><w:t xml:space=\"preserve\">\(text)</w:t></w:r></w:p>"
    }

    /// `count` hard lines named `prefix1`, `prefix2`, ...
    private static func tall(_ prefix: String, _ count: Int, _ properties: String = "") -> String {
        let lines = (1...count).map { "<w:t>\(prefix)\($0)</w:t>" }.joined(separator: "<w:br/>")
        return "<w:p><w:pPr>\(properties)</w:pPr><w:r>\(lines)</w:r></w:p>"
    }

    private static func pitches(_ lines: [Line]) -> [Double] {
        zip(lines.dropFirst(), lines).map { ($0.y - $1.y).rounded(toPlaces: 2) }
    }

    // MARK: - Style cascade

    private static let toggleStyles = """
    <w:style w:type="paragraph" w:styleId="Head"><w:name w:val="heading 1"/><w:rPr><w:b/><w:caps/></w:rPr></w:style>\
    <w:style w:type="character" w:styleId="Strong"><w:name w:val="Strong"/><w:rPr><w:b/></w:rPr></w:style>\
    <w:style w:type="table" w:styleId="Grid"><w:name w:val="Grid"/><w:tblStylePr w:type="firstRow"><w:rPr><w:b/>\
    <w:color w:val="C00000"/></w:rPr></w:tblStylePr></w:style>
    """

    @Test("ISO 29500-1 §17.7.3: styles XOR a toggle, direct formatting sets it", arguments: [
        ("Head", "", true),
        ("Head", "<w:rStyle w:val=\"Strong\"/>", false),
        ("Normal", "<w:rStyle w:val=\"Strong\"/>", true),
        ("Head", "<w:rStyle w:val=\"Strong\"/><w:b/>", true),
        ("Head", "<w:b w:val=\"0\"/>", false)
    ])
    func toggleResolution(style: String, runProperties: String, bold: Bool) throws {
        let document = try Self.open("""
        <w:p><w:pPr><w:pStyle w:val="\(style)"/></w:pPr><w:r><w:rPr>\(runProperties)</w:rPr><w:t>PROBE</w:t></w:r></w:p>
        """, styles: Self.toggleStyles)
        let line = try #require(try Self.pages(document).first?.first)
        #expect((line.style.isBold == true) == bold)
    }

    @Test func turningOffAnInheritedToggleShowsInTheRendering() throws {
        var document = try Self.open(Self.paragraph("Head", "<w:pStyle w:val=\"Head\"/>"), styles: Self.toggleStyles)
        guard case .paragraph(var paragraph) = document.blocks[0], case .text(var run) = paragraph.content[0] else { return }
        #expect(try Self.pages(document)[0][0].text == "HEAD", "paragraph styles apply w:caps")
        run.format.isBold = false
        run.format.isAllCaps = false
        paragraph.content[0] = .text(run)
        document.sections[0].blocks[0] = .paragraph(paragraph)
        let line = try #require(try Self.pages(document).first?.first)
        #expect(line.text == "Head" && line.style.isBold != true)
    }

    @Test func tableStyleIsTheWeakestLevel() throws {
        let row = """
        <w:tc><w:p><w:r><w:t>a</w:t></w:r></w:p></w:tc>\
        <w:tc><w:p><w:r><w:rPr><w:b w:val="0"/><w:color w:val="00AA00"/></w:rPr><w:t>b</w:t></w:r></w:p></w:tc>
        """
        let document = try Self.open("""
        <w:tbl><w:tblPr><w:tblStyle w:val="Grid"/><w:tblLook w:firstRow="1"/></w:tblPr><w:tblGrid><w:gridCol w:w="2000"/>\
        <w:gridCol w:w="2000"/></w:tblGrid><w:tr>\(row)</w:tr></w:tbl>
        """, styles: Self.toggleStyles)
        let lines = try Self.pages(document)[0]
        #expect(lines.map { $0.style.isBold == true } == [true, false])
        #expect(lines.map(\.style.color) == [.hex("C00000"), .hex("00AA00")])
    }

    @Test func paragraphStyleResolvesByTheSourceStyleID() throws {
        let document = try Self.open(
            Self.paragraph("Derived", "<w:pStyle w:val=\"Derived\"/>") + Self.paragraph("Plain"),
            styles: """
            <w:style w:type="paragraph" w:styleId="a1"><w:name w:val="heading 1"/><w:rPr><w:sz w:val="40"/></w:rPr></w:style>\
            <w:style w:type="paragraph" w:styleId="Derived"><w:name w:val="Derived"/><w:basedOn w:val="a1"/>\
            <w:rPr><w:color w:val="112233"/></w:rPr></w:style>
            """
        )
        let lines = try Self.pages(document)[0]
        #expect(lines[0].style.color == .hex("112233") && lines[0].style.fontSize == 20)
        #expect(lines[1].style.fontSize == 10)
    }

    @Test func headerStyleTabStopsPlaceText() throws {
        let document = try Self.open(
            "<w:p><w:pPr><w:pStyle w:val=\"Tabbed\"/></w:pPr><w:r><w:t>L</w:t><w:tab/><w:t>R</w:t></w:r></w:p>",
            styles: """
            <w:style w:type="paragraph" w:styleId="Tabbed"><w:name w:val="Tabbed"/>\
            <w:pPr><w:tabs><w:tab w:val="right" w:pos="4000"/></w:tabs></w:pPr></w:style>
            """
        )
        let right = try #require(try Self.pages(document)[0].last)
        #expect(abs(right.frame.maxX.points - 250) < 1)
    }

    // MARK: - Lists

    private static func item(_ numID: Int, level: Int = 0, _ text: String = "x") -> String {
        paragraph(text, "<w:numPr><w:ilvl w:val=\"\(level)\"/><w:numId w:val=\"\(numID)\"/></w:numPr>")
    }

    private static func level(_ index: Int, start: Int = 1, text: String, extra: String = "", format: String = "decimal") -> String {
        """
        <w:lvl w:ilvl="\(index)"><w:start w:val="\(start)"/><w:numFmt w:val="\(format)"/>\(extra)<w:lvlText w:val="\(text)"/>\
        <w:pPr><w:ind w:left="\(720 * (index + 1))" w:hanging="360"/></w:pPr></w:lvl>
        """
    }

    private static let sharedNumbering = WordFixtures.wrapNumbering("""
    <w:abstractNum w:abstractNumId="1">\(level(0, text: "%1."))\(level(1, text: "%1.%2"))\
    \(level(2, text: "%3)", extra: "<w:lvlRestart w:val=\"0\"/>"))</w:abstractNum>\
    <w:abstractNum w:abstractNumId="2">\(level(0, start: 0, text: "%1."))</w:abstractNum>\
    <w:num w:numId="1"><w:abstractNumId w:val="1"/></w:num><w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num>\
    <w:num w:numId="3"><w:abstractNumId w:val="1"/><w:lvlOverride w:ilvl="0"><w:startOverride w:val="7"/></w:lvlOverride></w:num>\
    <w:num w:numId="4"><w:abstractNumId w:val="2"/></w:num>
    """)

    private static func markers(_ body: String) throws -> [String] {
        var options = PlainTextOptions()
        options.includesListMarkers = true
        return try open(body, numbering: sharedNumbering).plainText(options: options)
            .split(whereSeparator: { $0 == "\n" || $0 == "\t" }).map { String($0.prefix { $0 != " " }) }
    }

    @Test func instancesOfOneAbstractListShareTheirCount() throws {
        #expect(try Self.markers(Self.item(1) + Self.item(1) + Self.item(2) + Self.item(1)) == ["1.", "2.", "3.", "4."])
    }

    @Test func startOverrideAppliesOnceThenTheListContinues() throws {
        #expect(try Self.markers(Self.item(1) + Self.item(3) + Self.item(3) + Self.item(1)) == ["1.", "7.", "8.", "9."])
    }

    @Test func listMayStartAtZero() throws {
        #expect(try Self.markers(Self.item(4) + Self.item(4) + Self.item(4)) == ["0.", "1.", "2."])
    }

    @Test func lowerLevelsRestartUnlessLevelRestartForbidsIt() throws {
        let body = Self.item(1) + Self.item(1, level: 1) + Self.item(1, level: 2)
        #expect(try Self.markers(body + body) == ["1.", "1.1", "1)", "2.", "2.1", "2)"])
    }

    @Test func numberingRunsThroughTableCellsAndSections() throws {
        let cell = { "<w:tr><w:tc><w:p><w:pPr><w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"1\"/></w:numPr></w:pPr></w:p></w:tc></w:tr>" }
        let table = "<w:tbl><w:tblGrid><w:gridCol w:w=\"2000\"/></w:tblGrid>\(cell())\(cell())</w:tbl>"
        let sectionBreak = "<w:p><w:pPr><w:sectPr>\(Self.smallPage)</w:sectPr></w:pPr></w:p>"
        let body = Self.item(1) + table + sectionBreak + Self.item(1)
        #expect(try Self.markers(body) == ["1.", "2.", "3.", "4."])
        let rendered = try Self.pages(Self.open(body, numbering: Self.sharedNumbering))
            .flatMap { $0 }.map(\.text).filter { $0.hasSuffix(".") }
        #expect(rendered == ["1.", "2.", "3.", "4."])
    }

    @Test func listLevelIndentOverridesTheParagraphStyle() throws {
        let document = try Self.open(
            Self.paragraph("deep", """
            <w:pStyle w:val="ListParagraph"/><w:numPr><w:ilvl w:val="1"/><w:numId w:val="1"/></w:numPr>
            """),
            styles: """
            <w:style w:type="paragraph" w:styleId="ListParagraph"><w:name w:val="List Paragraph"/>\
            <w:pPr><w:ind w:left="720"/></w:pPr></w:style>
            """,
            numbering: Self.sharedNumbering
        )
        let lines = try Self.pages(document)[0]
        #expect(lines.map(\.text) == ["1.1", "deep"])
        #expect(lines.map { ($0.x - 50).rounded() } == [54, 72], "marker hangs 18 pt left of the 72 pt indent")
    }

    // MARK: - Line grid and spacing

    @Test("w:docGrid sets the line pitch", arguments: [
        ("<w:docGrid w:type=\"lines\" w:linePitch=\"360\"/>", "", 18.0),
        ("<w:docGrid w:type=\"linesAndChars\" w:linePitch=\"360\"/>", "", 18),
        ("<w:docGrid w:type=\"lines\" w:linePitch=\"360\"/>", "<w:spacing w:line=\"360\" w:lineRule=\"auto\"/>", 27),
        ("<w:docGrid w:type=\"lines\" w:linePitch=\"360\"/>", "<w:spacing w:line=\"280\" w:lineRule=\"exact\"/>", 14),
        ("<w:docGrid w:type=\"lines\" w:linePitch=\"200\"/>", "", 20),
        ("<w:docGrid w:type=\"lines\" w:linePitch=\"360\"/>", "<w:snapToGrid w:val=\"0\"/>", 12),
        ("<w:docGrid w:linePitch=\"360\"/>", "", 12)
    ])
    func documentGrid(grid: String, properties: String, pitch: Double) throws {
        let document = try Self.open(Self.tall("l", 4, properties), section: grid)
        #expect(Self.pitches(try Self.pages(document)[0]) == [pitch, pitch, pitch])
    }

    @Test("The grid reaches table cells only with adjustLineHeightInTable", arguments: [
        ("", 12.0), ("<w:compat><w:adjustLineHeightInTable/></w:compat>", 18)
    ])
    func gridInTables(settings: String, pitch: Double) throws {
        let table = "<w:tbl><w:tblGrid><w:gridCol w:w=\"2000\"/></w:tblGrid><w:tr><w:tc>\(Self.tall("l", 3))</w:tc></w:tr></w:tbl>"
        let document = try Self.open(
            table, section: "<w:docGrid w:type=\"lines\" w:linePitch=\"360\"/>", settings: settings
        )
        #expect(Self.pitches(try Self.pages(document)[0]) == [pitch, pitch])
    }

    @Test("Space between paragraphs", arguments: [
        ("", "", 20.0),
        ("<w:contextualSpacing/>", "", 0),
        ("", "<w:compat><w:doNotUseHTMLParagraphAutoSpacing/></w:compat>", 32)
    ])
    func paragraphSpacing(extra: String, settings: String, gap: Double) throws {
        let spacing = "<w:spacing w:before=\"240\" w:after=\"400\"/>" + extra
        let document = try Self.open(
            Self.paragraph("one", spacing) + Self.paragraph("two", spacing), settings: settings
        )
        #expect(Self.pitches(try Self.pages(document)[0]) == [12 + gap])
    }

    @Test func contextualSpacingNeedsTheSameStyle() throws {
        let spacing = "<w:spacing w:after=\"400\"/><w:contextualSpacing/>"
        let document = try Self.open(
            Self.paragraph("one", spacing) + Self.paragraph("two", "<w:pStyle w:val=\"Other\"/>" + spacing),
            styles: "<w:style w:type=\"paragraph\" w:styleId=\"Other\"><w:name w:val=\"Other\"/></w:style>"
        )
        #expect(Self.pitches(try Self.pages(document)[0]) == [32])
    }

    @Test func childStyleLineSpacingReplacesTheInheritedRule() throws {
        let document = try Self.open(Self.tall("l", 2, "<w:pStyle w:val=\"Child\"/>"), styles: """
        <w:style w:type="paragraph" w:styleId="Base"><w:name w:val="Base"/>\
        <w:pPr><w:spacing w:line="600" w:lineRule="exact"/></w:pPr></w:style>\
        <w:style w:type="paragraph" w:styleId="Child"><w:name w:val="Child"/><w:basedOn w:val="Base"/>\
        <w:pPr><w:spacing w:line="480" w:lineRule="auto"/></w:pPr></w:style>
        """)
        #expect(Self.pitches(try Self.pages(document)[0]) == [24])
    }

    /// 25 lines of 12 pt fill the page. `before` single-line paragraphs, then one of `length` lines.
    @Test("Widow and orphan control", arguments: [
        (23, 5, true, 2), (24, 5, true, 0), (24, 5, false, 1), (21, 5, true, 3), (21, 5, false, 4), (23, 3, true, 0)
    ])
    func widowControl(before: Int, length: Int, isOn: Bool, linesOnFirstPage: Int) throws {
        let filler = (1...before).map { Self.paragraph("f\($0)") }.joined()
        let document = try Self.open(filler + Self.tall("p", length, "<w:widowControl w:val=\"\(isOn ? 1 : 0)\"/>"))
        let first = try Self.pages(document)[0].filter { $0.text.hasPrefix("p") }
        #expect(first.count == linesOnFirstPage)
    }

    // MARK: - Line height and drawings

    @Test("Lines are as high as the font asks for", arguments: [("Arial", 11.5), ("Times New Roman", 11.5), ("Calibri", 12.21)])
    func fontLineHeight(font: String, pitch: Double) throws {
        let run = "<w:r><w:rPr><w:rFonts w:ascii=\"\(font)\" w:hAnsi=\"\(font)\"/></w:rPr><w:t>x</w:t></w:r>"
        let body = "<w:p>\(run)</w:p><w:p>\(run)</w:p>"
        #expect(Self.pitches(try Self.pages(Self.open(body))[0]) == [pitch])
    }

    private static func anchored(
        _ geometry: String, horizontal: String, vertical: String, size: (Int, Int) = (40, 20), transform: String = ""
    ) -> String {
        """
        <w:p><w:r><w:t>before</w:t></w:r><w:r><w:drawing><wp:anchor behindDoc="0" \
        xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing">\(horizontal)\(vertical)\
        <wp:extent cx="\(size.0 * 12_700)" cy="\(size.1 * 12_700)"/><wp:wrapNone/><wp:docPr id="1" name="s"/>\
        <a:graphic xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">\
        <a:graphicData uri="http://schemas.microsoft.com/office/word/2010/wordprocessingShape">\
        <wps:wsp xmlns:wps="http://schemas.microsoft.com/office/word/2010/wordprocessingShape"><wps:spPr>\
        <a:xfrm \(transform)/><a:prstGeom prst="\(geometry)"/></wps:spPr><wps:bodyPr/></wps:wsp>\
        </a:graphicData></a:graphic></wp:anchor></w:drawing></w:r></w:p>
        """
    }

    /// The page is 300 x 400 pt with margins of 50 pt.
    @Test("Anchored objects stand where the file puts them", arguments: [
        ("page", "<wp:posOffset>127000</wp:posOffset>", "page", "<wp:posOffset>254000</wp:posOffset>", 10.0, 20.0),
        ("page", "<wp:align>right</wp:align>", "page", "<wp:align>bottom</wp:align>", 260, 380),
        ("margin", "<wp:align>center</wp:align>", "margin", "<wp:posOffset>127000</wp:posOffset>", 130, 60),
        ("column", "<wp:posOffset>-254000</wp:posOffset>", "paragraph", "<wp:posOffset>0</wp:posOffset>", 30, 50)
    ])
    func anchoredPosition(
        fromH: String, h: String, fromV: String, v: String, x: Double, y: Double
    ) throws {
        let body = Self.anchored(
            "rect",
            horizontal: "<wp:positionH relativeFrom=\"\(fromH)\">\(h)</wp:positionH>",
            vertical: "<wp:positionV relativeFrom=\"\(fromV)\">\(v)</wp:positionV>"
        ) + Self.paragraph("after")
        let page = try #require(try Self.open(body).allPages().first)
        let shape = try #require(page.elements.compactMap { if case .shape(let shape) = $0 { shape } else { nil } }.first)
        #expect(abs(shape.frame.x.points - x) < 0.01 && abs(shape.frame.y.points - y) < 0.01)
        #expect(Self.pitches(Self.lines(page)) == [12], "an object in front of the text does not move it")
    }

    @Test func verticalConnectorIsALine() throws {
        let zero = "<wp:posOffset>0</wp:posOffset>"
        let body = Self.anchored(
            "straightConnector1", horizontal: "<wp:positionH relativeFrom=\"column\">\(zero)</wp:positionH>",
            vertical: "<wp:positionV relativeFrom=\"paragraph\">\(zero)</wp:positionV>", size: (0, 80), transform: "flipV=\"1\""
        )
        let page = try #require(try Self.open(body).allPages().first)
        let line = try #require(page.elements.compactMap { if case .connector(let line) = $0 { line } else { nil } }.first)
        #expect(line.frame.size == .pt(width: 0, height: 80) && line.isFlippedVertically)
    }

    @Test func connectorWithoutExtentDrawsNothing() throws {
        let zero = "<wp:posOffset>0</wp:posOffset>"
        let body = Self.anchored(
            "straightConnector1", horizontal: "<wp:positionH relativeFrom=\"column\">\(zero)</wp:positionH>",
            vertical: "<wp:positionV relativeFrom=\"paragraph\">\(zero)</wp:positionV>", size: (0, 0)
        )
        let page = try #require(try Self.open(body).allPages().first)
        #expect(Self.lines(page).map(\.text) == ["before"])
        #expect(!page.elements.contains { if case .connector = $0 { true } else { false } })
    }

    // MARK: - Decorated paragraphs

    @Test func bordersAndShadingContinueOnTheNextPage() throws {
        let edge = "w:val=\"single\" w:sz=\"8\" w:space=\"0\" w:color=\"FF0000\""
        let document = try Self.open(Self.tall("p", 30, """
        <w:pBdr><w:top \(edge)/><w:left \(edge)/><w:bottom \(edge)/><w:right \(edge)/></w:pBdr>\
        <w:shd w:val="clear" w:color="auto" w:fill="DDEEFF"/>
        """))
        let pages = try document.allPages()
        #expect(pages.count == 2)
        // The first line has the upper border above it, the last one the lower border below.
        for (page, lineCount) in zip(pages, [24, 6]) {
            let shapes = page.elements.compactMap { element -> AutoShape? in
                if case .shape(let shape) = element { shape } else { nil }
            }
            let shading = try #require(shapes.first { $0.fill == .solid(.hex("DDEEFF")) })
            #expect(abs(shading.frame.height.points - Double(lineCount) * 12 - 1) < 0.5)
            #expect(shading.frame.x.points == 49 && shading.frame.maxX.points == 251, "1 pt borders outside 200 pt of text")
            #expect(shapes.filter { $0.fill == .solid(.hex("FF0000")) }.count == 4)
        }
    }

    // MARK: - Tables

    private static func table(_ rows: String, columns: Int = 1) -> String {
        let grid = String(repeating: "<w:gridCol w:w=\"2000\"/>", count: columns)
        return "<w:tbl><w:tblPr/><w:tblGrid>\(grid)</w:tblGrid>\(rows)</w:tbl>"
    }

    @Test("A row that does not fit is split unless it says otherwise", arguments: [
        ("", 5), ("<w:trPr><w:cantSplit/></w:trPr>", 0), ("<w:trPr><w:cantSplit w:val=\"0\"/></w:trPr>", 5)
    ])
    func rowSplitting(properties: String, linesOnFirstPage: Int) throws {
        let filler = (1...20).map { Self.paragraph("f\($0)") }.joined()
        let row = "<w:tr>\(properties)<w:tc>\(Self.tall("c", 12))</w:tc><w:tc>\(Self.paragraph("side"))</w:tc></w:tr>"
        let pages = try Self.pages(Self.open(filler + Self.table(row, columns: 2)))
        #expect(pages.count == 2)
        #expect(pages[0].filter { $0.text.hasPrefix("c") }.count == linesOnFirstPage)
        let texts: [String] = pages.flatMap { $0 }.map(\.text)
        #expect(texts.filter { $0.hasPrefix("c") } == (1...12).map { "c\($0)" })
        for page in pages { #expect(page.allSatisfy { $0.frame.maxY.points <= 350.01 }) }
        #expect(texts.filter { $0 == "side" }.count == 1)
    }

    private static func mergedRows(merged: Int, rows: Int) -> String {
        (0..<rows).map { row in
            let merge = row == 0
                ? "<w:tcPr><w:vMerge w:val=\"restart\"/></w:tcPr>" + tall("m", merged)
                : "<w:tcPr><w:vMerge/></w:tcPr><w:p/>"
            return "<w:tr><w:tc>\(merge)</w:tc><w:tc>\(paragraph("r\(row)"))</w:tc></w:tr>"
        }.joined()
    }

    @Test("A merged cell's content is spread over the rows it covers", arguments: [
        (3, [12.0, 12, 12]), (6, [12, 12, 48])
    ])
    func verticalMerge(mergedLines: Int, heights: [Double]) throws {
        let body = Self.table(Self.mergedRows(merged: mergedLines, rows: 3), columns: 2) + Self.paragraph("after")
        let lines = try Self.pages(Self.open(body))[0]
        let rows = lines.filter { $0.text.hasPrefix("r") || $0.text == "after" }
        #expect(Self.pitches(rows) == heights)
        #expect(lines.filter { $0.text.hasPrefix("m") }.count == mergedLines)
    }

    @Test func mergedCellContinuesOnTheNextPage() throws {
        let filler = (1...22).map { Self.paragraph("f\($0)") }.joined()
        let pages = try Self.pages(Self.open(filler + Self.table(Self.mergedRows(merged: 5, rows: 6), columns: 2)))
        #expect(pages.count == 2)
        #expect(pages.map { page in page.map(\.text).filter { $0.hasPrefix("m") } } == [["m1", "m2", "m3"], ["m4", "m5"]])
        #expect(pages.map { page in page.map(\.text).filter { $0.hasPrefix("r") } } == [["r0", "r1", "r2"], ["r3", "r4", "r5"]])
        for page in pages { #expect(page.allSatisfy { $0.frame.maxY.points <= 350.01 }) }
    }

    @Test func mergeReachingFromTheHeaderIntoTheBodyKeepsItsText() throws {
        let merge = { (value: String, text: String) in
            "<w:tc><w:tcPr><w:vMerge w:val=\"\(value)\"/></w:tcPr>\(Self.paragraph(text))</w:tc>"
        }
        let rows = "<w:tr><w:trPr><w:tblHeader/></w:trPr>\(merge("restart", "corner"))<w:tc>\(Self.paragraph("H"))</w:tc></w:tr>"
            + "<w:tr>\(merge("continue", ""))<w:tc>\(Self.paragraph("r1"))</w:tc></w:tr>"
        #expect(try Self.pages(Self.open(Self.table(rows, columns: 2)))[0].map(\.text) == ["corner", "H", "r1"])
    }

    @Test func everyRowIsPlacedOnceBelowARepeatedHeader() throws {
        let header = "<w:tr><w:trPr><w:tblHeader/></w:trPr><w:tc>\(Self.paragraph("H"))</w:tc></w:tr>"
        let rows = (1...40).map { "<w:tr><w:tc>\(Self.paragraph("r\($0)"))</w:tc></w:tr>" }.joined()
        let pages = try Self.pages(Self.open(Self.table(header + rows)))
        #expect(pages.map { $0.first?.text } == ["H", "H"])
        #expect(pages.flatMap { $0 }.map(\.text).filter { $0 != "H" } == (1...40).map { "r\($0)" })
    }

    // MARK: - Justification

    @Test func lastLineOfADistributedParagraphIsStretched() throws {
        let document = try Self.open(Self.paragraph("氏名", "<w:jc w:val=\"distribute\"/>") + Self.paragraph("氏名", "<w:jc w:val=\"both\"/>"))
        let widths = try Self.pages(document)[0].map(\.frame.width.points)
        #expect(abs(widths[0] - 200) < 0.5)
        #expect(widths[1] < 30)
    }

    private static let latin = "Justified text ends flush at the right margin on every line but the last one of it."
    private static let japanese = "両端揃えの段落は、最後の行を除いて、すべての行が右の余白にぴったり揃うように組まれます。"

    /// Not a multiple of the font size, so that lines of full-width characters have room to spread.
    private static let margin = 245.0

    /// The first line of a justified paragraph.
    private static func justifiedPage(_ text: String) throws -> (page: OfficePage, line: Line) {
        let page = try #require(try open(
            paragraph(text, "<w:ind w:right=\"100\"/><w:jc w:val=\"both\"/>")
        ).allPages().first)
        let line = try #require(lines(page).first)
        #expect(abs(line.frame.maxX.points - margin) < 0.01)
        return (page, line)
    }

    @Test("PDF places the last glyph of a justified line at the margin", arguments: [latin, japanese])
    func justifiedPDF(text: String) throws {
        let (page, line) = try Self.justifiedPage(text)
        let baselines = try Self.pdfTextOrigins(page.export(.pdf))
        let firstLine = baselines.filter { abs($0.y - baselines[0].y) < 0.5 }
        // One text run per gap that was widened, spread up to the last word or character.
        let gaps = text == Self.latin ? line.text.split(separator: " ").count : line.text.count
        #expect(firstLine.count == gaps)
        let lastPiece = text == Self.latin ? line.text.split(separator: " ").last.map(String.init) ?? "" : String(line.text.suffix(1))
        let last = try #require(firstLine.map(\.x).max())
        let width = lastPiece.reduce(0.0) {
            $0 + PDFFontEmbedder.advanceFactor(for: $1, style: line.style, theme: .office, usesMajor: false) * 10
        }
        #expect(abs(last + width - Self.margin) < 0.5)
        let unjustified = try #require(try Self.pdfTextOrigins(Self.leftAligned(text).export(.pdf)).first)
        #expect(abs(unjustified.x - firstLine[0].x) < 0.01)
    }

    private static func leftAligned(_ text: String) throws -> OfficePage {
        try #require(try open(paragraph(text, "<w:ind w:right=\"100\"/>")).allPages().first)
    }

    /// Text origins (`Tm` operands) in drawing order.
    private static func pdfTextOrigins(_ pdf: Data) throws -> [(x: Double, y: Double)] {
        try pdfText(pdf).split(separator: "\n").filter { $0.hasSuffix(" Tm") }.compactMap { line in
            let numbers = line.split(separator: " ").compactMap { Double($0) }
            return numbers.count == 6 ? (numbers[4], numbers[5]) : nil
        }
    }

    /// Text operators of the page content streams.
    private static func pdfText(_ pdf: Data) throws -> String {
        var operators: [Substring] = []
        var rest = pdf[...]
        while let start = rest.range(of: Data("stream\n".utf8)) {
            guard let end = rest[start.upperBound...].range(of: Data("\nendstream".utf8)) else { break }
            let raw = Data(rest[start.upperBound..<end.lowerBound])
            let content = (try? Compression.zlibDecompress(raw)) ?? raw
            operators += String(decoding: content, as: UTF8.self).split(separator: "\n")
                .filter { $0.hasSuffix(" Tm") || $0.hasSuffix(" Tj") }
            rest = rest[end.upperBound...]
        }
        return operators.joined(separator: "\n")
    }

    @Test("SVG pins a justified line to the margin", arguments: [latin, japanese])
    func justifiedSVG(text: String) throws {
        let (page, _) = try Self.justifiedPage(text)
        let svg = String(decoding: try page.export(.svg), as: UTF8.self)
        #expect(svg.contains("textLength=\"195\""))
    }

    @Test("The software canvas fills a justified line to the margin", arguments: [latin, japanese])
    func justifiedCanvas(text: String) throws {
        let (page, line) = try Self.justifiedPage(text)
        func inkEdge(_ page: OfficePage) throws -> Double {
            let canvas = try page.softwareRasterize(scale: 2)
            let rows = Int(line.y * 2)..<Int((line.y + 12) * 2)
            let column = (0..<canvas.width).last { x in rows.contains { canvas.buffer[($0 * canvas.width + x) * 4 + 1] < 200 } }
            return Double(column ?? 0) / 2
        }
        #expect(abs(try inkEdge(page) - Self.margin) < 3)
        #expect(try inkEdge(Self.leftAligned(text)) < Self.margin - 3)
    }

    @Test func leadingSpacesOfAParagraphReachThePDF() throws {
        func shownText(_ text: String) throws -> String {
            try #require(try Self.pdfText(Self.leftAligned(text).export(.pdf)).split(separator: "\n").map(String.init)
                .first { $0.hasSuffix(" Tj") })
        }
        // Four more characters, one byte each or two in hexadecimal, inside the same operator.
        #expect(try shownText("    x").count >= shownText("x").count + 4)
    }

    @Test("Long paragraphs break the same way as short ones") func longParagraphKeepsItsBreaks() throws {
        // 13 five-letter words of varying width; the text repeats every 78 characters.
        let words = ["alpha", "bravo", "delta", "gamma", "kappa", "omega", "sigma", "theta", "wmwmw", "iliil", "tango", "whisk", "zebra"]
        let text = (0..<2_000).map { words[$0 % words.count] + " " }.joined()
        var typesetter = WordTypesetter([
            TextRun(String(text.prefix(5_001)), style: TextStyle(fontSize: 10)),
            TextRun(String(text.dropFirst(5_001)), style: TextStyle(fontSize: 10))
        ])
        var lines: [String] = []
        while !typesetter.finished { lines.append(typesetter.take(width: 200).runs.map(\.plainText).joined()) }
        #expect(lines.joined() == text)
        // Lines starting with the same word of the cycle must be equal, wherever they are.
        var expected: [Int: String] = [:]
        var position = 0
        for line in lines.dropLast() {
            #expect(expected[position % 78, default: line] == line)
            expected[position % 78] = line
            position += line.count
        }
    }

    // MARK: - Line breaking

    private static func breaks(_ text: String, width: Double) -> [String] {
        var breaker = WordLineBreaker([TextRun(text, style: TextStyle(fontSize: 10))])
        var rest = Array(text.utf16)
        var lines: [String] = []
        while !rest.isEmpty {
            let length = breaker.next(width: width).length
            lines.append(String(decoding: rest.prefix(length), as: UTF16.self))
            rest.removeFirst(length)
        }
        return lines
    }

    /// Layout keeps many of these values on the stack, and threads other than the main one often have only 512 KB.
    @Test func layoutValuesStaySmall() {
        #expect(MemoryLayout<OfficeColor>.size <= 9)
        #expect(MemoryLayout<WordRunFormat>.size <= 300)
        #expect(MemoryLayout<WordParagraph>.size <= 560)
        #expect(MemoryLayout<WordFlow>.size <= 1_600)
    }

    #if !os(WASI) // There are no threads.
    @Test("Tables nested to the limit of the reader are drawn on a thread with a small stack")
    func deeplyNestedTables() {
        nonisolated(unsafe) var drawn = false
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            var blocks: [WordBlock] = [.paragraph("innermost")]
            for _ in 0..<20 {
                blocks = [.table(WordTable(rows: [WordTableRow(cells: [WordTableCell(blocks: blocks)])]))]
            }
            let pages = try? WordDocument(blocks: blocks).pages()
            drawn = (try? pages?.export(.html)).map { String(decoding: $0, as: UTF8.self).contains("innermost") } == true
            done.signal()
        }
        #if DEBUG
        thread.stackSize = 2 * 1024 * 1024 // Frames are several times larger without optimization.
        #else
        thread.stackSize = 512 * 1024
        #endif
        thread.start()
        done.wait()
        #expect(drawn)
    }
    #endif

    #if canImport(Darwin)
    @Test("Scripts without spaces break between words", arguments: [
        ("ภาษาไทยเป็นภาษาที่ไม่มีการเว้นวรรค", ["ภาษา", "ไทย", "เป็น", "ที่", "ไม่", "มี", "การ", "เว้น", "วรรค"]),
        ("ພາສາລາວເປັນພາສາທີ່ໃຊ້ໃນປະເທດລາວ", ["ພາສາ", "ລາວ", "ເປັນ", "ທີ່", "ໃຊ້", "ໃນ", "ປະເທດ"])
    ])
    func dictionaryBreaks(text: String, words: [String]) {
        let lines = Self.breaks(text, width: 60)
        #expect(lines.count > 2 && lines.joined() == text)
        for line in lines.dropFirst() {
            #expect(words.contains { line.hasPrefix($0) }, "\(line) starts inside a word")
        }
    }
    #endif

    @Test("Lines break by kinsoku rules", arguments: [
        ("あいうえセかき", ["あいうえ", "セかき"]),
        ("あいうえ〙かき", ["あいう", "え〙かき"]),
        ("あいう〘えかき", ["あいう", "〘えかき"]),
        ("あい「う」。えお", ["あい", "「う」。", "えお"]),
        ("ab cd efgh ij", ["ab cd ", "efgh ij"]),
        ("日本語word", ["日本語", "word"]),
        ("ab/cdefgh", ["ab/", "cdefgh"]),
        ("ab 12/2026", ["ab ", "12/2026"]),
        ("a http://cd", ["a http://", "cd"])
    ])
    func kinsokuBreaks(text: String, expected: [String]) {
        #expect(Self.breaks(text, width: 40) == expected)
    }
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let factor = pow(10, Double(places))
        return (self * factor).rounded() / factor
    }
}
