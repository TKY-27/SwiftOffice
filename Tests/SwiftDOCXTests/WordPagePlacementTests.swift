import Foundation
import Testing
@testable import SwiftDOCX
@testable import SwiftOfficeRender

/// Where paragraphs stand on the page. Each rule was measured in documents that Word 16.112 for Mac laid out.
@Suite("Places on the page follow Word")
struct WordPagePlacementTests {
    private struct Place: Equatable {
        let page: Int
        let x: Double
        let y: Double
    }

    /// 10 pt lines of Courier New, which every platform measures alike, are 11.33 pt high.
    private static let line = 11.33
    private static let styles = """
    <w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Courier New" w:hAnsi="Courier New"/><w:sz w:val="20"/></w:rPr></w:rPrDefault>\
    <w:pPrDefault/></w:docDefaults><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/>\
    <w:pPr><w:widowControl w:val="0"/></w:pPr></w:style>
    """
    private static let margins = "w:top=\"1000\" w:right=\"1000\" w:bottom=\"1000\" w:left=\"1000\" w:header=\"0\" w:footer=\"0\""

    /// A section of pages that are 300 pt wide and 400 pt high.
    private static func section(_ rest: String = "", margins: String = margins, type: String = "") -> String {
        "<w:sectPr>\(type)<w:pgSz w:w=\"6000\" w:h=\"8000\"/><w:pgMar \(margins)/>\(rest)</w:sectPr>"
    }

    private static func mode(_ version: Int, _ rest: String = "") -> String {
        """
        \(rest)<w:compat><w:compatSetting w:name="compatibilityMode" w:uri="http://schemas.microsoft.com/office/word" \
        w:val="\(version)"/></w:compat>
        """
    }

    private static func open(_ body: String, section: String = section(), settings: String = mode(15)) throws -> WordDocument {
        try WordDocument(data: WordFixtures.package(
            document: WordFixtures.wrap(body + section), styles: WordFixtures.wrapStyles(styles),
            settings: "<w:settings xmlns:w=\"\(WordFixtures.w)\">\(settings)</w:settings>"
        ))
    }

    /// Page and top left corner of every text, by the text.
    private static func places(_ document: WordDocument) throws -> [String: Place] {
        var result: [String: Place] = [:]
        for (index, page) in try document.allPages().enumerated() {
            for case .textBox(let box) in page.elements where result[box.text.plainText] == nil {
                result[box.text.plainText] = Place(page: index + 1, x: box.frame.x.points, y: box.frame.y.points)
            }
        }
        return result
    }

    private static func places(_ body: String, section: String = section(), settings: String = mode(15)) throws -> [String: Place] {
        try places(open(body, section: section, settings: settings))
    }

    private static func paragraph(_ text: String, _ properties: String = "", run: String = "") -> String {
        let content = text.isEmpty ? "" : "<w:r><w:rPr>\(run)</w:rPr><w:t xml:space=\"preserve\">\(text)</w:t></w:r>"
        return "<w:p><w:pPr>\(properties)</w:pPr>\(content)</w:p>"
    }

    private static func paragraphs(_ prefix: String, _ count: Int) -> String {
        (1...count).map { paragraph("\(prefix)\($0)") }.joined()
    }

    private static func table(_ rows: [String], _ properties: String) -> String {
        let cells = rows.map { "<w:tr><w:tc>\(paragraph($0))</w:tc></w:tr>" }.joined()
        return "<w:tbl><w:tblPr>\(properties)</w:tblPr><w:tblGrid><w:gridCol w:w=\"2000\"/></w:tblGrid>\(cells)</w:tbl>"
    }

    private func isClose(_ value: Double?, _ expected: Double) -> Bool { abs((value ?? .infinity) - expected) < 0.1 }

    // MARK: - Tables

    @Test func linesBetweenRowsNeedRoom() throws {
        let borders = ["top", "bottom", "insideH"].map { "<w:\($0) w:val=\"single\" w:sz=\"48\"/>" }.joined()
        let table = Self.table(["one", "two"], "<w:tblBorders>\(borders)</w:tblBorders>")
        let places = try Self.places(Self.paragraph("above") + table + Self.paragraph("below"))
        #expect(isClose(places["one"]?.y, 50 + Self.line + 6))
        #expect(isClose(places["two"]?.y, 50 + 2 * (Self.line + 6)))
        #expect(isClose(places["below"]?.y, 50 + 3 * (Self.line + 6)))
    }

    @Test("Up to Word 2010 the text of a table is in line with the page, since then its edge is", arguments: [(14, 50.0), (15, 55.4)])
    func tableEdge(version: Int, x: Double) throws {
        let places = try Self.places(Self.table(["cell"], ""), settings: Self.mode(version))
        #expect(isClose(places["cell"]?.x, x))
    }

    @Test func aDoubleLineIsThreeTimesAsThick() throws {
        let table = Self.table(["one"], "<w:tblBorders><w:top w:val=\"double\" w:sz=\"16\"/></w:tblBorders>")
        #expect(try isClose(Self.places(table)["one"]?.y, 50 + 6))
    }

    @Test func columnsKeepTheirWidthWhereATableIsWiderThanTheText() throws {
        let cells = ["left", "right"].map { "<w:tc>\(Self.paragraph($0))</w:tc>" }.joined()
        let grid = "<w:tblGrid><w:gridCol w:w=\"3000\"/><w:gridCol w:w=\"2000\"/></w:tblGrid>"
        #expect(try isClose(Self.places("<w:tbl><w:tblPr/>\(grid)<w:tr>\(cells)</w:tr></w:tbl>")["right"]?.x, 55.4 + 150))
    }

    @Test func aPositionedTableStandsWhereItSaysAndTextGoesAroundIt() throws {
        let position = "<w:tblpPr w:vertAnchor=\"text\" w:horzAnchor=\"margin\" w:tblpY=\"200\"/>"
        let places = try Self.places(
            Self.paragraph("above") + Self.table(["cell"], position) + Self.paragraph("beside", "<w:spacing w:before=\"300\"/>")
        )
        #expect(isClose(places["cell"]?.y, 50 + Self.line + 10))
        #expect(isClose(places["beside"]?.y, 50 + Self.line + 15))
        #expect((places["beside"]?.x ?? 0) >= 150)
    }

    // MARK: - Paragraphs

    @Test func bordersNeedRoomAndEqualNeighboursShareThem() throws {
        let sides = ["top", "bottom"].map { "<w:\($0) w:val=\"single\" w:sz=\"16\" w:space=\"4\"/>" }.joined()
        let boxed = "<w:pBdr>\(sides)</w:pBdr>"
        let places = try Self.places(Self.paragraph("one", boxed) + Self.paragraph("two", boxed) + Self.paragraph("below"))
        #expect(isClose(places["one"]?.y, 50 + 6))
        #expect(isClose(places["two"]?.y, 50 + 6 + Self.line))
        #expect(isClose(places["below"]?.y, 50 + 6 + 2 * Self.line + 6))
    }

    @Test func automaticDistancesAre14PointsButNotAtTheStart() throws {
        let web = "<w:spacing w:before=\"100\" w:beforeAutospacing=\"1\" w:after=\"100\" w:afterAutospacing=\"1\"/>"
        let places = try Self.places(["one", "two", "three"].map { Self.paragraph($0, web) }.joined())
        #expect(isClose(places["one"]?.y, 50))
        #expect(isClose(places["two"]?.y, 50 + Self.line + 14))
        #expect(isClose(places["three"]?.y, 50 + 2 * (Self.line + 14)))
    }

    @Test func automaticDistancesAreLeftOutInAList() throws {
        let web = """
        <w:numPr><w:ilvl w:val="0"/><w:numId w:val="9"/></w:numPr><w:spacing w:beforeAutospacing="1" w:afterAutospacing="1"/>
        """
        let places = try Self.places(Self.paragraph("one", web) + Self.paragraph("two", web) + Self.paragraph("below"))
        #expect(isClose(places["two"]?.y, 50 + Self.line))
        #expect(isClose(places["below"]?.y, 50 + 2 * Self.line + 14))
    }

    @Test func anEmptyParagraphIsAsHighAsItsMark() throws {
        let places = try Self.places(Self.paragraph("", "<w:rPr><w:sz w:val=\"40\"/></w:rPr>") + Self.paragraph("below"))
        #expect(isClose(places["below"]?.y, 50 + 2 * Self.line))
    }

    // MARK: - Lines

    @Test func aFullStopMayStandInTheMargin() throws {
        // 20 characters of 10 pt fill a line.
        let text = String(repeating: "\u{4E00}", count: 20) + "\u{3002}"
        let places = try Self.places(Self.paragraph(text) + Self.paragraph("below"))
        #expect(places[text] != nil, "all on one line")
    }

    @Test("Large spaces make a line higher only up to Word 2010", arguments: [(14, 22.66), (15, 11.33)])
    func spaces(version: Int, height: Double) throws {
        let large = "<w:r><w:rPr><w:sz w:val=\"40\"/></w:rPr><w:t xml:space=\"preserve\"> </w:t></w:r>"
        let first = Self.paragraph("one").replacingOccurrences(of: "</w:p>", with: large + "</w:p>")
        let places = try Self.places(first + Self.paragraph("two"), settings: Self.mode(version))
        #expect(isClose(places["two"]?.y, 50 + height))
    }

    // MARK: - Page breaks

    @Test func spaceBeforeIsDroppedBelowABreakInTheTextAbove() throws {
        let spaced = "<w:spacing w:before=\"400\"/>"
        let places = try Self.places(
            Self.paragraph("one", spaced) + "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>" + Self.paragraph("two", spaced)
                + Self.paragraph("three", spaced + "<w:pageBreakBefore/>")
        )
        #expect(isClose(places["one"]?.y, 70), "the document starts here")
        #expect(places["two"].map { $0.page == 2 && isClose($0.y, 50) } == true)
        #expect(places["three"].map { $0.page == 3 && isClose($0.y, 70) } == true, "the paragraph asks for the page itself")
    }

    @Test func allParagraphsThatAreKeptTogetherMove() throws {
        let kept = "<w:keepNext/>"
        // 26 lines fit on a page.
        let places = try Self.places(
            Self.paragraphs("x", 24) + Self.paragraph("title", kept) + Self.paragraph("subtitle", kept) + Self.paragraph("text")
        )
        #expect(places["x24"]?.page == 1)
        #expect(["title", "subtitle", "text"].map { places[$0]?.page } == [2, 2, 2])
        let fitting = try Self.places(
            Self.paragraphs("x", 23) + Self.paragraph("title", kept) + Self.paragraph("subtitle", kept) + Self.paragraph("text")
        )
        #expect(["title", "subtitle", "text"].map { fitting[$0]?.page } == [1, 1, 1])
    }

    @Test func aPageFullOfKeptParagraphsBreaksWhereItIsFull() throws {
        let body = (1...60).map { Self.paragraph("x\($0)", "<w:keepNext/>") }.joined()
        let places = try Self.places(body)
        #expect(["x26", "x27", "x52", "x53"].map { places[$0]?.page } == [1, 2, 2, 3])
    }

    // MARK: - Sections

    private static let continuous = "<w:type w:val=\"continuous\"/>"

    @Test func aContinuousSectionGoesOnBelowWithItsOwnMargins() throws {
        let wide = Self.margins.replacingOccurrences(of: "w:left=\"1000\"", with: "w:left=\"400\"")
        let places = try Self.places(
            Self.paragraph("one", "<w:spacing w:after=\"200\"/>") + Self.paragraph("", Self.section())
                + Self.paragraph("two", "<w:spacing w:before=\"300\"/>"),
            section: Self.section(margins: wide, type: Self.continuous)
        )
        #expect(places["two"]?.page == 1)
        #expect(isClose(places["two"]?.x, 20))
        #expect(isClose(places["two"]?.y, 50 + Self.line + 15), "the larger of the two distances, as between other paragraphs")
    }

    @Test func columnsEndLevelBeforeAContinuousSection() throws {
        let columns = Self.section("<w:cols w:num=\"2\" w:space=\"200\"/>")
        let places = try Self.places(
            Self.paragraphs("x", 6) + Self.paragraph("", columns) + Self.paragraph("below"), section: Self.section(type: Self.continuous)
        )
        #expect(isClose(places["x3"]?.x, 50))
        #expect(isClose(places["x4"]?.x, 155))
        #expect(isClose(places["x4"]?.y, 50))
        #expect(places["below"].map { $0.page == 1 && isClose($0.y, 50 + 3 * Self.line) } == true)
    }

    // MARK: - Margins

    /// The header is as high as six lines and starts at the top edge.
    private static func withHeader(section rest: String = "", margins: String = margins) throws -> WordDocument {
        var document = try open(paragraphs("x", 30), section: section(rest, margins: margins))
        document.sections[0].header = (1...6).map { .paragraph(WordParagraph("header\($0)")) }
        return document
    }

    @Test func aHighHeaderPushesTheTextDownUnlessTheMarginIsNegative() throws {
        #expect(try isClose(Self.places(Self.withHeader())["x1"]?.y, 6 * Self.line))
        let fixed = Self.margins.replacingOccurrences(of: "w:top=\"", with: "w:top=\"-")
        #expect(try isClose(Self.places(Self.withHeader(margins: fixed))["x1"]?.y, 50))
    }

    @Test func aHighHeaderOfTheFirstPageLeavesTheOthersAlone() throws {
        var document = try Self.withHeader()
        document.sections[0].hasDifferentFirstPage = true
        document.sections[0].firstPageHeader = document.sections[0].header
        document.sections[0].header = nil
        let places = try Self.places(document)
        // 24 lines fit below the header.
        #expect(places["x24"]?.page == 1)
        #expect(places["x25"].map { $0.page == 2 && isClose($0.y, 50) } == true)
    }

    @Test func theGutterIsBesideOrAboveTheText() throws {
        let gutter = Self.section(margins: Self.margins + " w:gutter=\"400\"")
        #expect(try Self.places(Self.paragraph("one"), section: gutter)["one"].map { isClose($0.x, 70) && isClose($0.y, 50) } == true)
        let above = try Self.places(Self.paragraph("one"), section: gutter, settings: "<w:gutterAtTop/>")["one"]
        #expect(above.map { isClose($0.x, 50) && isClose($0.y, 70) } == true)
    }

    @Test func mirroredMarginsChangeSidesOnEvenPages() throws {
        let inner = Self.margins.replacingOccurrences(of: "w:left=\"1000\"", with: "w:left=\"400\"")
        let places = try Self.places(Self.paragraphs("x", 30), section: Self.section(margins: inner), settings: "<w:mirrorMargins/>")
        #expect(isClose(places["x1"]?.x, 20))
        #expect(isClose(places["x30"]?.x, 50))
    }
}
