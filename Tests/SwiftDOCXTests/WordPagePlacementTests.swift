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

    private static func open(
        _ body: String, section: String = section(), settings: String = mode(15), notes: [[String]] = [], moreStyles: String = ""
    ) throws -> WordDocument {
        let footnotes = notes.enumerated().map { index, lines in
            "<w:footnote w:id=\"\(index + 1)\">\(lines.map { paragraph($0) }.joined())</w:footnote>"
        }.joined()
        return try WordDocument(data: WordFixtures.package(
            document: WordFixtures.wrap(body + section), styles: WordFixtures.wrapStyles(styles + moreStyles),
            settings: "<w:settings xmlns:w=\"\(WordFixtures.w)\">\(settings)</w:settings>",
            footnotes: notes.isEmpty ? nil : "<w:footnotes xmlns:w=\"\(WordFixtures.w)\">\(footnotes)</w:footnotes>"
        ))
    }

    /// The mark of note `id` at the end of a paragraph.
    private static func noted(_ paragraph: String, _ id: Int) -> String {
        paragraph.replacingOccurrences(of: "</w:p>", with: "<w:r><w:footnoteReference w:id=\"\(id)\"/></w:r></w:p>")
    }

    /// Page and top left corner of every text, by the text.
    private static func places(_ document: WordDocument) throws -> [String: Place] {
        var result: [String: Place] = [:]
        func collect(_ elements: [PageElement], page: Int, x: Double, y: Double) {
            for element in elements {
                if case .group(let group) = element {
                    let inner = group.childCoordinateFrame ?? group.frame
                    collect(
                        group.elements, page: page, x: x + group.frame.x.points - inner.x.points,
                        y: y + group.frame.y.points - inner.y.points
                    )
                }
                guard case .textBox(let box) = element, result[box.text.plainText] == nil else { continue }
                result[box.text.plainText] = Place(page: page, x: x + box.frame.x.points, y: y + box.frame.y.points)
            }
        }
        for (index, page) in try document.allPages().enumerated() { collect(page.elements, page: index + 1, x: 0, y: 0) }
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

    @Test("A line above a row is part of an exact height only", arguments: [("exact", 30.0), ("atLeast", 36.0)])
    func rowHeight(rule: String, height: Double) throws {
        let borders = "<w:tblBorders><w:insideH w:val=\"single\" w:sz=\"48\"/></w:tblBorders>"
        let table = Self.table(["one", "two", "three"], borders)
            .replacingOccurrences(of: "<w:tr>", with: "<w:tr><w:trPr><w:trHeight w:val=\"600\" w:hRule=\"\(rule)\"/></w:trPr>")
        let places = try Self.places(table)
        #expect(isClose((places["three"]?.y ?? 0) - (places["two"]?.y ?? 0), height))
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

    @Test func aPositionedTableKeepsItsOwnDistanceOnEverySide() throws {
        func beside(_ distances: String) throws -> Place? {
            let position = "<w:tblpPr w:vertAnchor=\"text\" w:horzAnchor=\"margin\" w:tblpY=\"1\" \(distances)/>"
            return try Self.places(Self.table(["cell"], position) + Self.paragraph("beside"))["beside"]
        }
        let near = try beside("")?.x ?? 0
        #expect(try isClose(beside("w:rightFromText=\"400\"")?.x, near + 20))
        #expect(try isClose(beside("w:leftFromText=\"400\"")?.x, near), "nothing stands on that side")
    }

    @Test func anEmptyParagraphBehindANestedTableHasNoHeight() throws {
        let nested = Self.table(["inner"], "")
        let outer = "<w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w=\"3000\"/></w:tblGrid><w:tr><w:tc>\(nested)<w:p/></w:tc></w:tr></w:tbl>"
        #expect(try isClose(Self.places(outer + Self.paragraph("below"))["below"]?.y, 50 + Self.line))
    }

    @Test func aPageBreakInACellIsIgnored() throws {
        let table = Self.table(["one"], "").replacingOccurrences(of: "<w:r><w:rPr>", with: "<w:r><w:br w:type=\"page\"/></w:r><w:r><w:rPr>")
        let places = try Self.places(table + Self.paragraph("below"))
        #expect(places["one"].map { $0.page == 1 && isClose($0.y, 50) } == true)
        #expect(isClose(places["below"]?.y, 50 + Self.line))
    }

    /// A table with one cell in each row, whose paragraphs have the properties behind the text.
    private static func rows(_ cells: [[(String, String)]]) -> String {
        let rows = cells.map { cell in "<w:tr><w:tc>\(cell.map { paragraph($0.0, $0.1) }.joined())</w:tc></w:tr>" }.joined()
        return "<w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w=\"2000\"/></w:tblGrid>\(rows)</w:tbl>"
    }

    @Test func rowsThatAreKeptWithTheNextOneMoveTogether() throws {
        // 26 lines fit on a page.
        let above = Self.paragraphs("x", 24)
        let kept = Self.rows([[("one", "<w:keepNext/>")], [("two", "<w:keepNext/>")], [("three", "")], [("four", "")]])
        let places = try Self.places(above + kept)
        #expect(["x24", "one", "two", "three", "four"].map { places[$0]?.page } == [1, 2, 2, 2, 2])
        #expect(isClose(places["one"]?.y, 50))
        let loose = try Self.places(above + Self.rows([[("one", "")], [("two", "")], [("three", "")]]))
        #expect(["one", "two", "three"].map { loose[$0]?.page } == [1, 1, 2])
        let long = try Self.places(above + Self.rows((1...60).map { [("r\($0)", "<w:keepNext/>")] }))
        #expect(["r1", "r26", "r27", "r60"].map { long[$0]?.page } == [2, 2, 3, 4], "more than a page holds breaks where it is full")
    }

    @Test func aRowMovesIfNothingInItMayBreak() throws {
        let above = Self.paragraphs("x", 24)
        let lines = (1...30).map { ("r\($0)", "<w:keepNext/>") }
        let places = try Self.places(above + Self.rows([lines]))
        #expect(["r1", "r26", "r27"].map { places[$0]?.page } == [2, 2, 3])
        let loose = try Self.places(above + Self.rows([lines.map { ($0.0, "") }]))
        #expect(["r1", "r2", "r3"].map { loose[$0]?.page } == [1, 1, 2])
    }

    // MARK: - Paragraphs

    @Test func distancesInLinesCountInLinesOfTheGrid() throws {
        let spaced = "<w:spacing w:before=\"20\" w:beforeLines=\"50\"/>"
        let body = Self.paragraph("one") + Self.paragraph("two", spaced)
        #expect(try isClose(Self.places(body)["two"]?.y, 50 + Self.line + 6), "without a grid, a line has 12 points")
        let grid = Self.section("<w:docGrid w:type=\"lines\" w:linePitch=\"400\"/>")
        let places = try Self.places(body, section: grid)
        #expect(isClose((places["two"]?.y ?? 0) - (places["one"]?.y ?? 0), 20 + 10))
    }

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

    @Test func aLineBreakAtTheEndMakesAnEmptyLine() throws {
        let broken = Self.paragraph("one").replacingOccurrences(of: "</w:p>", with: "<w:r><w:br/></w:r></w:p>")
        #expect(try isClose(Self.places(broken + Self.paragraph("two"))["two"]?.y, 50 + 2 * Self.line))
    }

    @Test func whatLineSpacingAddsBelowTheLastLineMayStandInTheMargin() throws {
        // 13 lines of 22.66 points need 294.6 of the 300 points. For another line there are 5.4, and for its text alone too few.
        let double = "<w:spacing w:line=\"480\" w:lineRule=\"auto\"/>"
        let text = (1...14).map { Self.paragraph("x\($0)", double) }.joined()
        #expect(try Self.places(text)["x14"]?.page == 2)
        // Behind one single line there are 16.7 points, enough for the text of a double one.
        #expect(try Self.places(Self.paragraph("first") + text)["x13"]?.page == 1)
    }

    @Test func aDrawingThatCannotBeShownKeepsItsRoom() throws {
        let drawing = """
        <w:p><w:r><w:drawing><wp:inline><wp:extent cx="1270000" cy="635000"/><wp:docPr id="1" name="D"/><a:graphic>\
        <a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/diagram"/></a:graphic></wp:inline></w:drawing></w:r></w:p>
        """
        #expect(try isClose(Self.places(drawing + Self.paragraph("below"))["below"]?.y, 50 + 50))
    }

    @Test func aPictureWiderThanTheTextKeepsItsSizeButNotInACell() throws {
        let picture = WordParagraph(content: [.image(WordImage(image: ImageAsset(data: WordFixtures.png), width: 500, height: 100))])
        let cell = WordTable(rows: [WordTableRow(cells: [WordTableCell(blocks: [.paragraph(picture)])])], columnWidths: [200])
        let page = try WordDocument(blocks: [.paragraph(picture), .table(cell)], pageSetup: .letter).pages().page(at: 0)
        let frames = page.elements.compactMap { if case .picture(let picture) = $0 { picture.frame } else { nil } }
        #expect(frames.count == 2)
        #expect(frames.first.map { $0.x.points == 72 && $0.width.points == 500 && $0.height.points == 100 } == true)
        #expect(frames.last.map { $0.width.points < 200 && $0.height.points < 40 } == true)
    }

    @Test func neighbouringPunctuationStandsCloserIfTheFileSaysSo() throws {
        // 20 characters of 10 pt fill a line. Two pairs of marks save one character.
        let text = "\u{300C}\u{4E00}\u{300D}\u{3002}\u{4E00}\u{FF09}\u{FF08}" + String(repeating: "\u{4E00}", count: 14)
        let body = Self.paragraph(text) + Self.paragraph("below")
        let compressed = "<w:characterSpacingControl w:val=\"compressPunctuation\"/>"
        #expect(try isClose(Self.places(body, settings: compressed)["below"]?.y, 50 + 12))
        #expect(try isClose(Self.places(body, settings: "")["below"]?.y, 50 + 24))
    }

    @Test func aPictureBesideTextStandsOnItsBaseline() throws {
        let picture = WordInline.image(WordImage(image: ImageAsset(data: WordFixtures.png), width: 40, height: 50))
        func next(_ content: [WordInline]) throws -> Double {
            let first = WordParagraph(content: content, spacingAfter: 0, lineSpacing: 1)
            return try Self.places(WordDocument(blocks: [.paragraph(first), .paragraph("next")]))["next"]?.y ?? 0
        }
        let (alone, beside) = (try next([picture]), try next([picture, .text(WordRun("text"))]))
        #expect(isClose(alone, 72 + 50))
        #expect(beside > alone + 1.5 && beside < alone + 4, "the letters reach below the picture")
    }

    @Test func aFullStopMayStandInTheMargin() throws {
        // 20 characters of 10 pt fill a line.
        let text = String(repeating: "\u{4E00}", count: 20) + "\u{3002}"
        let places = try Self.places(Self.paragraph(text) + Self.paragraph("below"))
        #expect(places[text] != nil, "all on one line")
    }

    @Test("Without `w:overflowPunct`, punctuation goes to the next line with the character before it", arguments: [true, false])
    func punctuationThatMayNotHang(isInStyle: Bool) throws {
        let off = "<w:overflowPunct w:val=\"0\"/>"
        let style = "<w:style w:type=\"paragraph\" w:styleId=\"S\"><w:name w:val=\"S\"/><w:pPr>\(off)</w:pPr></w:style>"
        let text = String(repeating: "\u{4E00}", count: 20) + "\u{3002}"
        let paragraph = Self.paragraph(text, isInStyle ? "<w:pStyle w:val=\"S\"/>" : off)
        #expect(try Self.places(Self.open(paragraph, moreStyles: style))["\u{4E00}\u{3002}"] != nil)
    }

    /// Measured with 40 pt in lines of 10 pt, alike in the modes of Word 2007, 2010 and 2013.
    @Test("Large spaces and tabs do not make a line higher, but no-break spaces do", arguments: [12, 14, 15])
    func largeSpaces(version: Int) throws {
        func large(_ text: String) -> String { "<w:r><w:rPr><w:sz w:val=\"80\"/></w:rPr>\(text)</w:r>" }
        func height(_ content: String) throws -> Double {
            let first = "<w:p>\(content)</w:p>"
            return try (Self.places(first + Self.paragraph("below"), settings: Self.mode(version))["below"]?.y ?? 0) - 50
        }
        let (word, space) = ("<w:r><w:t>word</w:t></w:r>", large("<w:t xml:space=\"preserve\"> </w:t>"))
        for content in [word + space + word, word + space, space + word, space, word + large("<w:tab/>") + word] {
            #expect(try isClose(height(content), Self.line), "\(content)")
        }
        #expect(try height(word + large("<w:t>\u{A0}</w:t>") + word) > 40)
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

    @Test func aContinuousSectionGoesAroundTheObjectsAbove() throws {
        let position = "<w:tblpPr w:vertAnchor=\"text\" w:horzAnchor=\"margin\" w:tblpY=\"1\"/>"
        let wide = Self.table(["one", "two"], position).replacingOccurrences(of: "w:w=\"2000\"", with: "w:w=\"3900\"")
        let places = try Self.places(
            wide + Self.paragraph("", Self.section()) + Self.paragraph("below"), section: Self.section(type: Self.continuous)
        )
        #expect(places["below"].map { $0.page == 1 && isClose($0.y, 50 + 2 * Self.line) } == true)
    }

    @Test func aContinuousSectionWithANoteStaysOnThePage() throws {
        let first = WordSection(blocks: [.paragraph("one")], pageSetup: .letter)
        let reference = WordInline.footnoteReference(WordReference(1))
        let second = WordSection(
            blocks: [.paragraph(WordParagraph(content: [.text(WordRun("two")), reference]))], pageSetup: .letter, breakType: .continuous
        )
        let document = WordDocument(sections: [first, second], footnotes: [WordNote(id: 1, text: "note")])
        #expect(try document.pageCount() == 1)
        let texts = try document.pages().page(at: 0).elements.compactMap { element -> String? in
            if case .textBox(let box) = element { box.text.plainText } else { nil }
        }
        #expect(texts.contains { $0.contains("note") })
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

    @Test func aColumnThatEndsLevelKeepsTheHeightOfItsLines() throws {
        let columns = Self.section("<w:cols w:num=\"2\" w:space=\"200\"/>")
        let places = try Self.places(
            Self.paragraph("one") + Self.paragraph("last", "<w:pageBreakBefore/>" + columns) + Self.paragraph("below"),
            section: Self.section(type: Self.continuous)
        )
        #expect(places["below"].map { $0.page == 2 && isClose($0.y, 50 + Self.line) } == true)
    }

    @Test func columnsAreFilledOneAfterTheOtherWithoutBalance() throws {
        let columns = Self.section("<w:cols w:num=\"2\" w:space=\"200\"/>")
        let places = try Self.places(
            Self.paragraphs("x", 6) + Self.paragraph("", columns) + Self.paragraph("below"), section: Self.section(type: Self.continuous),
            settings: "<w:compat><w:noColumnBalance/></w:compat>"
        )
        #expect(places["x6"].map { isClose($0.x, 50) && isClose($0.y, 50 + 5 * Self.line) } == true)
        #expect(isClose(places["below"]?.y, 50 + 6 * Self.line))
    }

    @Test func aContinuousSectionHasTheMirroredMarginsOfItsPage() throws {
        let inner = Self.margins.replacingOccurrences(of: "w:left=\"1000\"", with: "w:left=\"400\"")
        let places = try Self.places(
            Self.paragraph("one") + Self.paragraph("two", "<w:pageBreakBefore/>" + Self.section(margins: inner)) + Self.paragraph("three"),
            section: Self.section(margins: inner, type: Self.continuous), settings: "<w:mirrorMargins/>"
        )
        #expect(places["three"]?.page == 2)
        #expect(isClose(places["two"]?.x, 50))
        #expect(isClose(places["three"]?.x, 50))
    }

    // MARK: - Footnotes

    /// Body lines by page and column, for a note on one of them, as Word laid out documents with 56 lines on a page.
    /// `notes` are the line of each reference and the number of lines of the note.
    struct RecordedNotes: Sendable, CustomTestStringConvertible {
        let testDescription: String
        var columns = 1
        let body: Int
        let notes: [(line: Int, count: Int)]
        let lines: [(page: Int, column: Int, last: Int)]
    }

    private static let recordedNotes = [
        RecordedNotes(testDescription: "long", body: 120, notes: [(5, 100)], lines: [(1, 1, 5), (2, 1, 10), (3, 1, 66), (4, 1, 120)]),
        RecordedNotes(testDescription: "longer", body: 120, notes: [(5, 250)], lines: [(1, 1, 5), (5, 1, 25), (6, 1, 81), (7, 1, 120)]),
        RecordedNotes(
            testDescription: "two", body: 120, notes: [(5, 30), (10, 60)], lines: [(1, 1, 10), (2, 1, 20), (3, 1, 76), (4, 1, 120)]
        ),
        RecordedNotes(testDescription: "late", body: 120, notes: [(50, 20)], lines: [(1, 1, 50), (2, 1, 90), (3, 1, 120)]),
        RecordedNotes(testDescription: "last", body: 120, notes: [(55, 3)], lines: [(1, 1, 54), (2, 1, 106), (3, 1, 120)]),
        RecordedNotes(
            testDescription: "columns", columns: 2, body: 120, notes: [(5, 10)], lines: [(1, 1, 50), (1, 2, 100), (2, 1, 120)]
        ),
        RecordedNotes(
            testDescription: "second column", columns: 2, body: 150, notes: [(70, 10)], lines: [(1, 1, 50), (1, 2, 100), (2, 1, 150)]
        ),
        RecordedNotes(testDescription: "odd", columns: 2, body: 150, notes: [(5, 7)], lines: [(1, 1, 51), (1, 2, 102), (2, 1, 150)]),
        RecordedNotes(testDescription: "one", columns: 2, body: 150, notes: [(70, 1)], lines: [(1, 1, 54), (1, 2, 108), (2, 1, 150)]),
        RecordedNotes(
            testDescription: "long in columns", columns: 2, body: 150, notes: [(5, 250)],
            lines: [(1, 1, 3), (1, 2, 6), (3, 1, 43), (3, 2, 80), (4, 1, 136), (4, 2, 150)]
        )
    ]

    @Test("Notes take the room that they have in Word", arguments: recordedNotes)
    func notesTakeTheRoomOfWord(recorded: RecordedNotes) throws {
        let body = (1...recorded.body).map { line in
            let index = recorded.notes.firstIndex { $0.line == line }
            return index.map { Self.noted(Self.paragraph("x\(line)."), $0 + 1) } ?? Self.paragraph("x\(line).")
        }.joined()
        // 56 lines and 5 points between the margins of 50.
        let section = """
        <w:sectPr><w:pgSz w:w="6000" w:h="14790"/><w:pgMar \(Self.margins)/><w:cols w:num="\(recorded.columns)" w:space="200"/></w:sectPr>
        """
        let notes = recorded.notes.enumerated().map { index, note in (1...note.count).map { "n\(index)-\($0)" } }
        // Numbers of notes stand in the same text.
        func mark(_ line: Int) -> String { recorded.notes.firstIndex { $0.line == line }.map { "\($0 + 1)" } ?? "" }
        let places = try Self.places(Self.open(body, section: section, notes: notes))
        var first = 1
        for end in recorded.lines {
            let x = end.column == 1 ? 50.0 : 155
            for line in first...end.last {
                let place = places["x\(line).\(mark(line))"]
                #expect(place?.page == end.page && isClose(place?.x, x), "line \(line)")
            }
            #expect(isClose(places["x\(first).\(mark(first))"]?.y, 50))
            first = end.last + 1
        }
        let missing = notes.enumerated().flatMap { index, lines in ["\(index + 1) \(lines[0])"] + lines.dropFirst() }
            .filter { places[$0] == nil }
        #expect(missing.isEmpty)
    }

    @Test("Word leaves the text of a page with a note at the top", arguments: ["center", "bottom"])
    func verticalAlignmentWithANote(value: String) throws {
        let body = Self.noted(Self.paragraph("one"), 1)
        let places = try Self.places(Self.open(body, section: Self.section("<w:vAlign w:val=\"\(value)\"/>"), notes: [["note"]]))
        #expect(isClose(places["one1"]?.y, 50))
        #expect(isClose(places["1 note"]?.y, 350 - Self.line))
    }

    @Test func aSectionInTheNextColumnHasItsNoteThere() throws {
        let columns = "<w:cols w:num=\"2\" w:space=\"200\"/>"
        let first = Self.paragraph("one", Self.section(columns))
        let next = Self.section(columns, type: "<w:type w:val=\"nextColumn\"/>")
        let places = try Self.places(Self.open(first + Self.noted(Self.paragraph("two"), 1), section: next, notes: [["note"]]))
        #expect(places["two1"].map { $0.page == 1 && isClose($0.x, 155) } == true)
        #expect(places["1 note"].map { $0.page == 1 && $0.x >= 155 && isClose($0.y, 350 - Self.line) } == true)
    }

    @Test func notesInManyWidthsTakeAsLongAsInOne() throws {
        func seconds(alternating: Bool) throws -> Double {
            let count = 160
            let wide = Self.margins.replacingOccurrences(of: "w:right=\"1000\"", with: "w:right=\"400\"")
            let body = (1...count).map { index in
                let section = Self.section(margins: alternating && index % 2 == 0 ? wide : Self.margins)
                return Self.noted(Self.paragraph("x\(index)", index < count ? section : ""), index)
            }.joined()
            let document = try Self.open(body, notes: (1...count).map { ["n\($0)"] })
            let start = Date()
            #expect(try document.pageCount() == count)
            return Date().timeIntervalSince(start)
        }
        _ = try seconds(alternating: false)
        // Laying out all notes for each section took more than 40 times as long.
        #expect(try seconds(alternating: true) < 8 * seconds(alternating: false))
    }

    /// 50 and 130 pt with 20 pt between them.
    private static let uneven = """
    <w:cols w:num="2" w:equalWidth="0"><w:col w:w="1000" w:space="400"/><w:col w:w="2600"/></w:cols>
    """

    @Test func columnsHaveTheirOwnWidths() throws {
        let places = try Self.places(Self.paragraphs("x", 60), section: Self.section(Self.uneven))
        #expect(places["x26"].map { $0.page == 1 && isClose($0.x, 50) } == true)
        #expect(places["x27"].map { $0.page == 1 && isClose($0.x, 120) && isClose($0.y, 50) } == true)
        #expect(places["x53"].map { $0.page == 2 && isClose($0.x, 50) } == true)
    }

    @Test("A paragraph goes on in lines of the next column", arguments: [false, true])
    func aParagraphInTwoWidths(hasBreaks: Bool) throws {
        // One word fits into a line of the first column, four into one of the second.
        let words = (100..<140).map { "w\($0)" }
        let text = Self.paragraph(words.joined(separator: " "))
        let paragraph = hasBreaks
            ? text.replacingOccurrences(of: " w105 ", with: "</w:t></w:r><w:r><w:br/></w:r><w:r><w:t xml:space=\"preserve\">w105 ") : text
        let document = try Self.open(Self.paragraphs("x", 24) + paragraph + Self.paragraph("after"), section: Self.section(Self.uneven))
        let places = try Self.places(document)
        #expect(isClose(places["w100 "]?.x, 50) && isClose(places["w101 "]?.x, 50))
        #expect(places[hasBreaks ? "w102 w103 w104" : "w102 w103 w104 w105 "].map { isClose($0.x, 120) && isClose($0.y, 50) } == true)
        #expect(isClose(places["after"]?.y, 50 + 10 * Self.line))
        #expect(isClose(places["after"]?.x, 120))
        let shown = places.keys.flatMap { $0.split(separator: " ").map(String.init) }.filter { $0.hasPrefix("w") }
        #expect(shown.sorted() == words)
    }

    @Test func allColumnsBeginBelowTheSpaceAboveTheSection() throws {
        let above = Self.paragraph("above", "<w:spacing w:after=\"400\"/>" + Self.section())
        let columns = Self.section(Self.uneven, type: Self.continuous)
        let places = try Self.places(
            above + Self.paragraphs("x", 2) + Self.paragraph("", columns) + Self.paragraph("below"),
            section: Self.section(type: Self.continuous)
        )
        #expect(isClose(places["x1"]?.y, 50 + Self.line + 20))
        #expect(places["x2"].map { isClose($0.x, 120) && isClose($0.y, 50 + Self.line + 20) } == true)
    }

    @Test func unevenColumnsEndLevelToo() throws {
        let text = (1...6).map { Self.paragraph("a\($0)aa b\($0)bb") }.joined()
        let places = try Self.places(
            text + Self.paragraph("", Self.section(Self.uneven)) + Self.paragraph("below"), section: Self.section(type: Self.continuous)
        )
        // Two lines for each paragraph in the first column and one in the second: 4 and 4.
        #expect(places["a3aa b3bb"].map { isClose($0.x, 120) && isClose($0.y, 50) } == true)
        #expect(isClose(places["below"]?.y, 50 + 4 * Self.line))
    }

    @Test("Vertical alignment of the page", arguments: [("center", 194.3), ("bottom", 338.7), ("top", 50)])
    func verticalAlignment(value: String, y: Double) throws {
        let section = Self.section("<w:vAlign w:val=\"\(value)\"/>")
        #expect(try isClose(Self.places(Self.paragraph("one"), section: section)["one"]?.y, y))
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
