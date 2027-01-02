import Foundation
import SwiftOffice
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftXLSX
import Testing

@Suite("Printed sheets look like Excel's")
struct SheetPrintTests {
    // MARK: - Headers and footers

    /// 2023-11-14 22:13:20 on the wall clock.
    private static let moment = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func headerAndFooterCodes() throws {
        let header = "&amp;L&amp;\"Arial,Bold Italic\"&amp;14&amp;KFF0000&amp;A &amp;&amp; Co&amp;C&amp;D &amp;T&amp;RPage &amp;P of &amp;N"
        let footer = "&amp;Lfile &amp;F&amp;Z.&amp;R&amp;P+9"
        var workbook = try PrintFixture(sheet: PrintFixture.rows(60) + """
        <headerFooter><oddHeader>\(header)</oddHeader><oddFooter>\(footer)</oddFooter></headerFooter>
        """).workbook()
        let pages = try SheetPrintClock.$fixed.withValue(Self.moment) { try workbook.checkedPages() }
        try #require(pages.count == 2)
        try #require(pages[0].marginTexts == ["Data & Co", "11/14/2023 10:13 PM", "Page 1 of 2", "file .", "10"])
        #expect(pages[1].marginTexts.suffix(3) == ["Page 2 of 2", "file .", "11"])

        let boxes = pages[0].marginBoxes
        #expect(boxes.map { $0.text.paragraphs[0].style.alignment } == [.leading, .center, .trailing, .leading, .trailing])
        let style = try #require(boxes[0].text.paragraphs[0].runs.first?.style)
        #expect(style.fonts.latin == "Arial" && style.isBold == true && style.isItalic == true)
        #expect(style.fontSize == 14 && style.color == .rgb(255, 0, 0))
        #expect(boxes[1].text.paragraphs[0].runs[0].style.fontSize == 11, "each section starts plain")
        #expect(abs(boxes[0].frame.y.points - 21.6) < 0.01, "0.3 inches from the top")
        #expect(abs(boxes[3].frame.maxY.points - (pages[0].size.height.points - 21.6)) < 0.01)

        workbook.fileName = "Report.xlsx"
        #expect(try workbook.pages().page(at: 0).marginTexts[3] == "file Report.xlsx.", "never the folder")
    }

    @Test func themeColorsAndToggledStylesInHeaders() throws {
        let header = "&amp;K04+000blue&amp;K04+040light&amp;Bbold&amp;Bplain&amp;X2&amp;X&amp;Uline"
        let page = try PrintFixture(
            sheet: PrintFixture.rows(1) + "<headerFooter><oddHeader>\(header)</oddHeader></headerFooter>"
        ).workbook().checkedPages()[0]
        let runs = try #require(page.marginBoxes.first).text.paragraphs[0].runs
        try #require(runs.map(\.content) == ["blue", "light", "bold", "plain", "2", "line"].map(TextRun.Content.text))
        #expect(runs[0].style.color == .rgb(0x44, 0x72, 0xC4))
        #expect(runs[1].style.color != runs[0].style.color)
        #expect(runs.map { $0.style.isBold == true } == [false, false, true, false, false, false])
        #expect(runs[4].style.baselineOffsetPercent != nil && runs[5].style.baselineOffsetPercent == nil)
        #expect(runs[5].style.isUnderlined == true)
    }

    /// [MS-OI29500] 2.1.38
    @Test func theFirstOfSuperscriptAndSubscriptWinsAndTotalsHaveOffsets() throws {
        let header = "&amp;L&amp;X&amp;Yup&amp;C&amp;Y&amp;Xdown&amp;R&amp;P/&amp;N+4"
        let page = try PrintFixture(
            sheet: PrintFixture.rows(1) + "<headerFooter><oddHeader>\(header)</oddHeader></headerFooter>"
        ).workbook().checkedPages()[0]
        #expect(page.marginTexts == ["up", "down", "1/5"])
        let shifts = page.marginBoxes.map { $0.text.paragraphs[0].runs[0].style.baselineOffsetPercent ?? 0 }
        try #require(shifts.count == 3)
        #expect(shifts[0] > 0 && shifts[1] < 0 && shifts[2] == 0)
    }

    @Test func firstEvenAndOddPagesHaveHeadersOfTheirOwn() throws {
        func headers(_ flags: String, setup: String = "") throws -> [String] {
            try PrintFixture(sheet: PrintFixture.rows(180) + setup + """
            <headerFooter \(flags)><oddHeader>odd</oddHeader><evenHeader>even</evenHeader><firstHeader>first</firstHeader></headerFooter>
            """).workbook().checkedPages().flatMap(\.marginTexts)
        }
        #expect(try headers("") == ["odd", "odd", "odd", "odd"])
        #expect(try headers("differentOddEven=\"1\"") == ["odd", "even", "odd", "even"])
        #expect(try headers("differentFirst=\"1\" differentOddEven=\"1\"") == ["first", "even", "odd", "even"])
        let setup = "<pageSetup firstPageNumber=\"6\" useFirstPageNumber=\"1\"/>"
        #expect(try headers("differentOddEven=\"1\"", setup: setup) == ["even", "odd", "even", "odd"])
    }

    @Test func headersScaleWithTheSheetAndFollowItsMargins() throws {
        func box(_ flags: String) throws -> TextBox {
            let page = try PrintFixture(sheet: PrintFixture.rows(1) + """
            <pageMargins left="1.5" right="1.5" top="1" bottom="1" header="0.5" footer="0.5"/><pageSetup scale="50"/>\
            <headerFooter \(flags)><oddHeader>&amp;Lx</oddHeader></headerFooter>
            """).workbook().checkedPages()[0]
            return try #require(page.marginBoxes.first)
        }
        let standard = try box("")
        #expect(standard.frame.origin == .pt(x: 108, y: 36))
        #expect(standard.text.paragraphs[0].runs[0].style.fontSize == 5.5)
        let fixed = try box("scaleWithDoc=\"0\" alignWithMargins=\"0\"")
        #expect(fixed.frame.origin == .pt(x: 50.4, y: 36))
        #expect(fixed.text.paragraphs[0].runs[0].style.fontSize == 11)
    }

    @Test func headerPicturesComeFromTheDrawingOfTheSheet() throws {
        var fixture = PrintFixture(sheet: PrintFixture.rows(1) + """
        <headerFooter><oddHeader>&amp;R&amp;G</oddHeader></headerFooter><legacyDrawingHF r:id="rIdHF"/>
        """)
        let relations = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        fixture.parts["/xl/drawings/vmlDrawing1.vml"] = """
        <xml xmlns:v="urn:schemas-microsoft-com:vml" xmlns:o="urn:schemas-microsoft-com:office:office">\
        <v:shape id="LH" style="width:9pt;height:9pt"><v:imagedata o:relid="rId1"/></v:shape>\
        <v:shape id="RH" style="position:absolute;width:60pt;height:20pt"><v:imagedata o:relid="rId1"/></v:shape></xml>
        """
        fixture.parts["/xl/media/logo.png"] = "a logo"
        fixture.relations = [
            ("/xl/worksheets/sheet1.xml", "\(relations)/vmlDrawing", "../drawings/vmlDrawing1.vml", "rIdHF"),
            ("/xl/drawings/vmlDrawing1.vml", "\(relations)/image", "../media/logo.png", "rId1")
        ]
        let page = try fixture.workbook().checkedPages()[0]
        let pictures = page.elements.compactMap { if case .picture(let picture) = $0 { picture } else { nil } }
        #expect(pictures.count == 1, "the text names only one of the two")
        #expect(pictures.first?.image.data == Data("a logo".utf8))
        let frame = try #require(pictures.first?.frame)
        #expect(frame.size == .pt(width: 60, height: 20))
        #expect(abs(frame.maxX.points - (page.size.width.points - 50.4)) < 0.01 && abs(frame.y.points - 21.6) < 0.01)
    }

    // MARK: - Tables

    @Test func builtInTableStyles() throws {
        let info = """
        <tableStyleInfo name="TableStyleMedium2" showFirstColumn="1" showLastColumn="0" showRowStripes="1" showColumnStripes="0"/>
        """
        // B3 has a fill of its own, C4 is not stored.
        let page = try PrintFixture.table(info: info).workbook().checkedPages()[0]
        func fill(_ name: String) -> OfficeFillStyle? { page.fill(name) }
        func style(_ name: String) -> TextStyle? { page.box(name)?.text.paragraphs[0].runs.first?.style }
        #expect(fill("A1") == .hex("4472C4") && fill("C1") == .hex("4472C4"))
        #expect(style("B1")?.isBold == true && style("B1")?.color == .hex("FFFFFF"))
        let stripe = try #require(fill("A2"))
        #expect(stripe != .none && stripe != fill("A1"))
        #expect(fill("B2") == stripe && fill("B4") == stripe && fill("C4") == stripe, "also where no cell is stored")
        #expect(fill("A3") == OfficeFillStyle.none)
        #expect(fill("B3") == .hex("FF0000"), "the cell's own fill wins")
        #expect(style("A2")?.isBold == true && style("B2")?.isBold == false, "first column")
        #expect(style("B5")?.isBold == true && fill("B5") == OfficeFillStyle.none, "total row")
        #expect(fill("D2") == nil && page.fill("A6") == OfficeFillStyle.none, "outside of the table")
        #expect(page.lines.contains { $0.stroke.color == .hex("4472C4") }, "borders")

        let plain = try PrintFixture.table(info: "").workbook().checkedPages()[0]
        #expect(plain.fill("A1") == OfficeFillStyle.none)
    }

    @Test func conditionalFormatsLieOverTheTableStyle() throws {
        let info = "<tableStyleInfo name=\"TableStyleMedium2\" showRowStripes=\"1\"/>"
        var fixture = PrintFixture.table(info: info)
        fixture.sheet += """
        <conditionalFormatting sqref="A2"><cfRule type="cellIs" dxfId="0" priority="1" operator="equal"><formula>1</formula></cfRule>\
        </conditionalFormatting>
        """
        let page = try fixture.workbook().checkedPages()[0]
        #expect(page.fill("A2") == .hex("00FF00"))
        #expect(page.fill("B2") != OfficeFillStyle.none && page.fill("B2") != page.fill("A2"))
    }

    @Test func customTableStyles() throws {
        let info = "<tableStyleInfo name=\"Mine\" showLastColumn=\"1\" showRowStripes=\"1\" showColumnStripes=\"0\"/>"
        let page = try PrintFixture.table(info: info).workbook().checkedPages()[0]
        let green = OfficeFillStyle.hex("00FF00"), blue = OfficeFillStyle.hex("0000FF")
        #expect(["A2", "A3", "A4"].map { page.fill($0) } == [green, green, blue], "stripes of two rows and one")
        #expect(page.box("C2")?.text.paragraphs.count == 1)
        #expect(page.fill("C3") == .hex("FFFF00"), "last column")
        #expect(page.fill("C1") == blue && page.fill("C5") == green, "corners of the last column")
        #expect(page.fill("A1") == OfficeFillStyle.none, "the first column is not shown")
    }

    @Test func tablesBuiltInCodeLookAsTheyAreSaved() throws {
        var sheet = Worksheet(name: "Data", rows: [["Name", "Sum"], ["a", 1], ["b", 2]])
        sheet.tables = [
            SpreadsheetTable(name: "T", sheetName: "Data", range: try CellRange("A1:B3"), columnNames: ["Name", "Sum"])
        ]
        let workbook = Workbook(sheets: [sheet])
        let saved = try Workbook(data: workbook.data())
        for book in [workbook, saved] {
            let page = try book.checkedPages()[0]
            #expect(page.fill("A1") == .hex("156082"), "the theme of new workbooks")
            #expect(page.fill("A2") != OfficeFillStyle.none && page.fill("A3") == OfficeFillStyle.none)
        }
    }

    /// Whether two colours are the same but for rounding.
    private static func isNear(_ color: OfficeColor?, _ hex: String) -> Bool {
        guard case .rgb(let red, let green, let blue)? = color, let value = Int(hex, radix: 16) else { return false }
        return zip([red, green, blue], [value >> 16, value >> 8 & 0xFF, value & 0xFF]).allSatisfy { abs(Int($0) - $1) <= 1 }
    }

    private static func isFilled(_ page: OfficePage, _ cell: String, _ hex: String?) -> Bool {
        guard let hex else { return page.fill(cell) == OfficeFillStyle.none }
        guard case .solid(let color)? = page.fill(cell) else { return false }
        return isNear(color, hex)
    }

    private static func hasLine(_ page: OfficePage, at edge: Length?, _ hex: String, width: Double) -> Bool {
        page.lines.contains {
            $0.frame.y == edge && $0.frame.height == .zero && isNear($0.stroke.color, hex) && $0.stroke.width == .pt(width)
        }
    }

    /// Expected values: ECMA-376 presetTableStyles.xml in the colours of the standard theme.
    @Test("One preset of every group of table styles", arguments: [
        ("TableStyleLight9", ["A1": "4472C4", "C2": nil, "C3": nil, "B5": nil], "FFFFFF", "000000"),
        ("TableStyleMedium2", ["A1": "4472C4", "C2": "DAE3F3", "C3": nil, "B5": nil], "FFFFFF", "000000"),
        ("TableStyleDark3", ["A1": "000000", "C2": "C55A11", "C3": "ED7D31", "A3": "C55A11", "B5": "843C0B"], "FFFFFF", "FFFFFF")
    ])
    func tablePresets(name: String, fills: [String: String?], header: String, body: String) throws {
        let info = "<tableStyleInfo name=\"\(name)\" showFirstColumn=\"1\" showRowStripes=\"1\"/>"
        let page = try PrintFixture.table(info: info).workbook().checkedPages()[0]
        for (cell, fill) in fills { #expect(Self.isFilled(page, cell, fill), "\(name) \(cell)") }
        func style(_ cell: String) -> TextStyle? { page.box(cell)?.text.paragraphs[0].runs.first?.style }
        #expect(style("B1")?.isBold == true && Self.isNear(style("B1")?.color, header))
        #expect(style("C2")?.isBold == false && Self.isNear(style("C2")?.color, body))
        #expect(style("A2")?.isBold == true && style("B5")?.isBold == true)
        let edges = (stripe: page.box("C3")?.frame.y, total: page.box("B5")?.frame.y)
        switch name {
        case "TableStyleLight9": #expect(Self.hasLine(page, at: edges.stripe, "4472C4", width: 0.75))
        case "TableStyleMedium2": #expect(Self.hasLine(page, at: edges.stripe, "8FAADC", width: 0.75))
        default: #expect(Self.hasLine(page, at: edges.total, "FFFFFF", width: 1.5))
        }
    }

    @Test("One preset of every group of pivot table styles", arguments: [
        ("PivotStyleLight16", ["DAE3F3", "D9D9D9", nil, "DAE3F3"], "000000"),
        ("PivotStyleMedium9", ["4472C4", nil, nil, nil], "FFFFFF"),
        ("PivotStyleDark2", ["203864", "B4C7E7", "8FAADC", "203864"], "FFFFFF")
    ])
    func pivotPresets(name: String, fills: [String?], header: String) throws {
        let page = try PrintFixture.pivot(info: "name=\"\(name)\" showRowHeaders=\"1\" showColHeaders=\"1\" showRowStripes=\"1\"")
            .workbook().checkedPages()[0]
        for (row, fill) in fills.enumerated() { #expect(Self.isFilled(page, "B\(row + 1)", fill), "\(name) row \(row + 1)") }
        let style = page.box("B1")?.text.paragraphs[0].runs.first?.style
        #expect(style?.isBold == true && Self.isNear(style?.color, header))
        if name == "PivotStyleMedium9" { #expect(Self.hasLine(page, at: page.box("B1")?.frame.y, "2F5597", width: 1.5)) }
    }

    @Test func pivotHeadersAreFormattedOnRequest() throws {
        func bold(_ flags: String) throws -> [Bool?] {
            let page = try PrintFixture.pivot(info: "name=\"PivotStyleLight16\" \(flags)", rows: "<i><x/></i><i r=\"1\"><x/></i>")
                .workbook().checkedPages()[0]
            return ["A1", "A2", "A3"].map { page.box($0)?.text.paragraphs[0].runs.first?.style.isBold }
        }
        #expect(try bold("showRowHeaders=\"1\" showColHeaders=\"1\"") == [true, true, false], "header and subheading")
        #expect(try bold("showColHeaders=\"1\"") == [true, false, false])
        #expect(try bold("showRowHeaders=\"1\"") == [false, true, false])
    }

    @Test func stripesSkipHiddenRows() throws {
        var fixture = PrintFixture.table(info: "<tableStyleInfo name=\"TableStyleMedium2\" showRowStripes=\"1\"/>")
        #expect(Self.isFilled(try fixture.workbook().checkedPages()[0], "A4", "DAE3F3"))
        fixture.sheet = fixture.sheet.replacingOccurrences(of: "<row r=\"3\">", with: "<row r=\"3\" hidden=\"1\">")
        #expect(Self.isFilled(try fixture.workbook().checkedPages()[0], "A4", nil))
    }

    // MARK: - Pages

    @Test func titlesRepeatOnEveryPageBehindThem() throws {
        let titles = PrintFixture.name("Print_Titles", "Data!$A:$A,Data!$1:$2")
        let pages = try PrintFixture(sheet: PrintFixture.rows(100, columns: 14), names: titles).workbook().checkedPages()
        try #require(pages.count == 6)
        for page in pages {
            for name in ["A1", "A2"] {
                #expect(page.box(name)?.frame.origin == .pt(x: 50.4, y: name == "A1" ? 54 : 69))
            }
            #expect(Set(page.boxes.map { "\($0.frame.x.points) \($0.frame.y.points)" }).count == page.boxes.count, "nothing overlaps")
        }
        let second = try #require(pages[1].cellNames.first { $0.hasPrefix("A") && $0 != "A1" && $0 != "A2" })
        #expect(pages[1].box(second)?.frame.y == .pt(84), "directly below the titles")
        #expect(pages[1].box("B1") != nil)
        #expect(pages[3].box("B1") == nil && pages[3].box("A3") != nil, "columns repeat, too")
    }

    @Test func titleColumnsOfLongSheetsRepeatOnlyWhereTheyArePrinted() throws {
        let titles = PrintFixture.name("Print_Titles", "Data!$A:$B,Data!$1:$20")
        let pages = try PrintFixture(sheet: PrintFixture.rows(4_500, columns: 14), names: titles).workbook().checkedPages()
        #expect(pages.count > 300)
        #expect(pages.allSatisfy { $0.box("B20") != nil && $0.boxes.count <= 48 * 10 })
    }

    @Test func titlesOutsideThePrintArea() throws {
        let names = PrintFixture.name("Print_Titles", "Data!$1:$1") + PrintFixture.name("Print_Area", "Data!$B$10:$C$80")
        let pages = try PrintFixture(sheet: PrintFixture.rows(100, columns: 5), names: names).workbook().checkedPages()
        try #require(pages.count == 2)
        #expect(pages[0].box("B10")?.frame.origin == .pt(x: 50.4, y: 69), "the area starts at its own corner, below the titles")
        for page in pages {
            #expect(page.box("B1")?.frame.origin == .pt(x: 50.4, y: 54) && page.box("A1") == nil && page.box("D1") == nil)
        }
    }

    @Test func manualBreaksAndPageOrder() throws {
        let breaks = """
        <rowBreaks count="2"><brk id="3" max="16383" man="1"/><brk id="5" max="16383"/></rowBreaks>\
        <colBreaks count="1"><brk id="2" max="1048575" man="1"/></colBreaks>
        """
        func firstCells(_ order: String) throws -> [String?] {
            try PrintFixture(sheet: PrintFixture.rows(6, columns: 3) + "<pageSetup pageOrder=\"\(order)\"/>" + breaks)
                .workbook().checkedPages().map(\.cellNames.first)
        }
        #expect(try firstCells("downThenOver") == ["A1", "A4", "C1", "C4"], "the break Excel made itself does not count")
        #expect(try firstCells("overThenDown") == ["A1", "C1", "A4", "C4"])
    }

    @Test func centeredSheets() throws {
        let page = try PrintFixture(
            sheet: PrintFixture.rows(2, columns: 2) + "<printOptions horizontalCentered=\"1\" verticalCentered=\"1\"/>"
        ).workbook().checkedPages()[0]
        let first = try #require(page.box("A1")?.frame), last = try #require(page.box("B2")?.frame)
        #expect(abs(first.x.points + last.maxX.points - page.size.width.points) < 0.01)
        #expect(abs(first.y.points + last.maxY.points - page.size.height.points) < 0.01)
    }

    @Test("Print areas of whole rows and columns, and names with every kind of quoting", arguments: [
        ("Data!$B:$C", ["B1", "C1", "B2", "C2", "B3", "C3"]), ("Data!$2:$2", ["A2", "B2", "C2", "D2"]),
        ("'Data'!$A$1,'Data'!$C:$C", ["A1", "C1", "C2", "C3"]), ("Data!$D$3", ["D3"])
    ])
    func printAreas(area: String, cells: [String]) throws {
        let fixture = PrintFixture(sheet: PrintFixture.rows(3, columns: 4), names: PrintFixture.name("Print_Area", area))
        #expect(try fixture.workbook().checkedPages().flatMap(\.cellNames) == cells)
    }

    @Test func allPrintAreasAreRenderedAndInvalidAreasFailClosed() throws {
        let cells = (1...18).map { "A\($0)" }
        let areas = cells.map { "Data!" + $0 }.joined(separator: ",")
        let fixture = PrintFixture(sheet: PrintFixture.rows(18), names: PrintFixture.name("Print_Area", areas))
        #expect(try fixture.workbook().checkedPages().map(\.cellNames) == cells.map { [$0] })
        let invalid = PrintFixture(sheet: PrintFixture.rows(2), names: PrintFixture.name("Print_Area", "Data!A1,Data!#REF!"))
        let book = try invalid.workbook()
        do {
            _ = try book.pages()
            Issue.record("Expected the invalid print area to be rejected")
        } catch OfficeError.invalidContent(let report) {
            #expect(report.errors.map(\.code) == ["XLSX_INVALID_PRINT_AREA"])
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func sheetsFromRightToLeft() throws {
        let page = try PrintFixture(sheet: """
        <sheetViews><sheetView rightToLeft="1" workbookViewId="0"/></sheetViews>\
        <sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>אב</t></is></c><c r="B1"><v>5</v></c>\
        <c r="C1" t="inlineStr"><is><t>ab</t></is></c></row></sheetData>
        """).workbook().checkedPages()[0]
        let right = page.size.width.points - 50.4
        #expect(page.box("A1").map { abs($0.frame.maxX.points - right) < 0.01 } == true)
        #expect(page.box("B1").map { abs($0.frame.maxX.points - (right - 48)) < 0.01 } == true)
        let styles = ["A1", "B1", "C1"].map { page.box($0)?.text.paragraphs[0].style }
        #expect(styles.map { $0?.alignment } == [.trailing, .trailing, .leading], "text on the side it starts from, numbers on the right")
        #expect(styles.map { $0?.isRightToLeft } == [true, false, false])
    }

    @Test func rowAndColumnHeadings() throws {
        let page = try PrintFixture(sheet: PrintFixture.rows(2, columns: 2) + "<printOptions headings=\"1\"/>")
            .workbook().checkedPages()[0]
        let headings = page.boxes.filter { $0.name == nil }
        try #require(headings.map(\.text.plainText) == ["A", "B", "1", "2"])
        let first = try #require(page.box("A1")?.frame)
        #expect(headings[0].frame.x == first.x && headings[0].frame.maxY == first.y)
        #expect(headings[2].frame.y == first.y && headings[2].frame.maxX == first.x)
        #expect(headings[2].frame.x == .pt(50.4) && headings[0].frame.y == .pt(54))
    }

    // MARK: - Cells

    @Test func richTextKeepsItsRuns() throws {
        let page = try PrintFixture(sheet: """
        <sheetData><row r="1"><c r="A1" t="inlineStr"><is><r><rPr><b/><sz val="11"/><color rgb="FFFF0000"/></rPr><t>red</t></r>\
        <r><rPr><i/><sz val="8"/></rPr><t xml:space="preserve"> it</t></r></is></c></row></sheetData>
        """).workbook().checkedPages()[0]
        let runs = try #require(page.box("A1")).text.paragraphs[0].runs
        try #require(runs.map(\.content) == ["red", " it"].map(TextRun.Content.text))
        #expect(runs[0].style.isBold == true && runs[0].style.color == .hex("FF0000"))
        #expect(runs[1].style.isItalic == true && runs[1].style.fontSize == 8)
    }

    @Test func patternAndGradientFills() throws {
        let page = try PrintFixture(sheet: """
        <sheetData><row r="1"><c r="A1" s="2"/><c r="B1" s="3"/></row></sheetData>
        """).workbook().checkedPages()[0]
        #expect(page.fill("A1") == .solid(.rgb(255, 128, 128)), "half red dots on white")
        let stops = [GradientStop(position: 0, color: .hex("FFFFFF")), GradientStop(position: 1, color: .hex("4472C4"))]
        #expect(page.fill("B1") == .linearGradient(stops: stops, angleDegrees: 90))
    }

    @Test func rotatedTextWrapsAndSelectionsAreCentered() throws {
        let page = try PrintFixture(sheet: """
        <sheetData><row r="1" ht="60" customHeight="1"><c r="A1" s="4" t="inlineStr"><is><t>turned around</t></is></c>\
        <c r="B1" s="5" t="inlineStr"><is><t>centred</t></is></c><c r="C1" s="5"/><c r="D1" s="5"/></row></sheetData>
        """).workbook().checkedPages()[0]
        #expect(page.box("A1")?.text.direction == .rotate270)
        #expect(page.box("A1")?.text.wrapsText == true)
        #expect(page.box("B1")?.frame.size == .pt(width: 144, height: 60), "three columns")
    }

    @Test func chartsUseTheThemeOfTheWorkbookAndTheirStyle() throws {
        var sheet = Worksheet(name: "Data", rows: [["a", 1], ["b", 2]])
        let chart = OfficeChart(.columnClustered, categories: ["a", "b"], series: [ChartSeries(name: "One", values: [1, 2])])
        sheet.addChart(chart, at: try CellAddress("A4"), size: .pt(width: 200, height: 120))
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let path = try #require(package.partPaths.first { $0.hasPrefix("/xl/charts/") && $0.hasSuffix(".xml") })
        // Series without a colour of their own.
        let source = String(decoding: try #require(package.partData(path)), as: UTF8.self)
            .replacingOccurrences(of: "<c:spPr>.*?</c:spPr>", with: "", options: .regularExpression)
        func svg(style: String) throws -> String {
            var package = package
            package.setBinaryPart(path, data: Data(source.replacingOccurrences(of: "<c:chart>", with: style + "<c:chart>").utf8))
            let page = try Workbook(data: package.serialize()).checkedPages()[0]
            return String(decoding: try page.export(.svg), as: UTF8.self).uppercased()
        }
        package.setBinaryPart("/xl/theme/theme1.xml", data: Data(PrintFixture.theme(accent1: "123456", accent2: "ABCDEF").utf8))
        package.addRelationship(
            from: "/xl/workbook.xml", type: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme",
            target: "theme/theme1.xml"
        )
        #expect(try svg(style: "").contains("#123456"))
        #expect(try svg(style: "<c:style val=\"4\"/>").contains("#ABCDEF"), "shades of the second accent")
    }

    /// The colour of Excel's window is part of the theme, which some files change.
    @Test func paperIsWhite() throws {
        let window = PrintFixture.theme(accent1: "123456", accent2: "ABCDEF").replacingOccurrences(of: "FFFFFF", with: "C8ECCC")
        var fixture = PrintFixture(sheet: PrintFixture.rows(1))
        fixture.parts["/xl/theme/theme1.xml"] = window
        fixture.relations = [(
            "/xl/workbook.xml", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme", "theme/theme1.xml", "rId77"
        )]
        let page = try fixture.workbook().checkedPages()[0]
        #expect(page.theme.palette.light1 == .hex("C8ECCC"), "charts still use the theme")
        #expect(try Array(page.softwareRasterize(scale: 0.1).toRGBABytes().prefix(4)) == [255, 255, 255, 255])
        let restored = try JSONDecoder().decode(OfficePage.self, from: JSONEncoder().encode(page))
        #expect(restored == page)
    }

    @Test func theSameFileGivesTheSameBytes() throws {
        let workbook = try PrintFixture(
            sheet: PrintFixture.rows(60, columns: 3) + "<headerFooter><oddHeader>&amp;D &amp;T</oddHeader></headerFooter>"
        ).workbook()
        func pdf() throws -> Data { try SheetPrintClock.$fixed.withValue(Self.moment) { try workbook.export(.pdf) } }
        #expect(try pdf() == pdf())
        #expect(SheetPrintClock.moment(fromEpoch: "1700000000") == Self.moment)
        #expect(["", "-1", "today", "99999999999999"].allSatisfy { SheetPrintClock.moment(fromEpoch: $0) == nil })
    }

    // MARK: - Other formats

    /// A workbook of one sheet with the number 8 in A1 and B1, in Times New Roman 10.
    private static func xls(sheetRecords: [UInt8] = []) throws -> Workbook {
        let bof = record(0x809, [0, 6, 5, 0]), eof = record(10, [])
        let name = Array("Times New Roman".utf8)
        var font: [UInt8] = Bytes.u16(200) + [0, 0, 255, 127] + Bytes.u16(400)
        font += [0, 0, 0, 0, 0, 0, UInt8(name.count), 0]
        let globals = bof + record(0x31, font + name)
        let tab = record(0x85, Bytes.u32(UInt32(globals.count + 13 + eof.count)) + [0, 0, 1, 0, 83])
        let sheet = record(0x809, [0, 6, 16, 0]) + sheetRecords + record(0x27E, [0, 0, 1, 0, 0, 0, 34, 0, 0, 0]) + eof
        var container = CFBContainer()
        container.setStream(Data(globals + tab + eof + sheet), atPath: "Workbook")
        return try LegacyBinaryImporter.importXLS(from: container)
    }

    private static func record(_ id: UInt16, _ payload: [UInt8]) -> [UInt8] {
        Bytes.u16(id) + Bytes.u16(UInt16(payload.count)) + payload
    }

    /// Times New Roman 10 has digits of 6 pixels, which makes standard columns 42 points wide.
    @Test func columnsOfXLSFilesCountDigitsOfTheirDefaultFont() throws {
        #expect(try Self.xls().checkedPages()[0].box("B1")?.frame.width == .pt(42))
    }

    @Test func pageSetupOfXLSFiles() throws {
        func setup(flags: UInt16, sheetFlags: UInt16 = 0) throws -> WorksheetPageSetup? {
            // Paper, scale, first page, pages to fit, flags.
            let values = [5, 80, 1, 1, 0, flags].flatMap(Bytes.u16)
            return try Self.xls(sheetRecords: Self.record(0x81, Bytes.u16(sheetFlags)) + Self.record(0xA1, values)).sheets[0].pageSetup
        }
        #expect(try setup(flags: 0) == WorksheetPageSetup(orientation: .landscape, paperSize: 5, scale: 80))
        #expect(try setup(flags: 2)?.orientation == .portrait)
        #expect(try setup(flags: 4)?.orientation == .default, "nothing is known without a printer")
        let fitted = try setup(flags: 0, sheetFlags: 0x100)
        #expect(fitted?.fitToWidth == 1 && fitted?.fitToHeight == 0)
        let size = try Self.xls(sheetRecords: Self.record(0xA1, [1, 100, 1, 1, 1, 0].flatMap(Bytes.u16))).pages().page(at: 0).size
        #expect(size == .pt(width: 792, height: 612))
    }

    // MARK: - Limits and saving

    @Test func printSettingsSurviveSaving() throws {
        let settings = """
        <printOptions horizontalCentered="1" headings="1"/><pageMargins left="1" right="1" top="1" bottom="1" header="0.2" footer="0.4"/>\
        <pageSetup pageOrder="overThenDown" firstPageNumber="3" useFirstPageNumber="1"/>\
        <headerFooter differentFirst="1" alignWithMargins="0"><oddHeader>&amp;C&amp;K04+000&amp;A&amp;F</oddHeader>\
        <firstFooter>&amp;Zx</firstFooter></headerFooter>\
        <rowBreaks count="1" manualBreakCount="1"><brk id="3" max="16383" man="1"/></rowBreaks>
        """
        let names = PrintFixture.name("Print_Titles", "Data!$1:$1") + PrintFixture.name("Print_Area", "Data!$A:$B")
        var workbook = try PrintFixture(sheet: PrintFixture.rows(5, columns: 3) + settings, names: names).workbook()
        workbook.fileName = "Secret name.xlsx"
        let before = try workbook.checkedPages().map(\.marginTexts)
        workbook.sheets[0]["A2"] = 7
        let data = try workbook.data()
        let package = try OPCPackage(data: data)
        let sheet = String(decoding: try #require(package.partData("/xl/worksheets/sheet1.xml")), as: UTF8.self)
        let elements = settings.components(separatedBy: "><").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "<>/")) }
        for element in elements where !element.hasPrefix("/") {
            #expect(sheet.contains(element), "\(element)")
        }
        let main = String(decoding: try #require(package.partData("/xl/workbook.xml")), as: UTF8.self)
        #expect(main.contains("Data!$1:$1") && main.contains("Data!$A:$B"))
        #expect(!main.contains("Secret") && !sheet.contains("Secret"))
        var reopened = try Workbook(data: data)
        reopened.fileName = "Secret name.xlsx"
        #expect(try reopened.checkedPages().map(\.marginTexts) == before)
    }

    @Test("Extreme print settings neither crash nor run away", stopsEndlessLoops, arguments: [
        ("<printOptions headings=\"1\" gridLines=\"1\"/>", "Data!$1:$1048576,Data!$A:$XFD", "Data!$A:$XFD"),
        ("<pageSetup scale=\"10\"/>", "Data!$1048576:$1", "Data!$XFD$1048576"),
        ("<pageMargins left='99' right='-1' top='NaN' bottom='1e300' header='inf' footer='-9'/>", "Data!$1:$4", "Data!$Z$9:$A$1"),
        ("<headerFooter><oddHeader>&amp;</oddHeader><oddFooter>&amp;K&amp;\"x&amp;9&amp;P+</oddFooter></headerFooter>", "#REF!", "Other!A1")
    ])
    func hostileSettings(settings: String, titles: String, area: String) throws {
        let names = PrintFixture.name("Print_Titles", titles) + PrintFixture.name("Print_Area", area)
        let rows = PrintFixture.rows(300, columns: 30)
        let hidden = "<cols><col min=\"2\" max=\"16384\" width=\"0\" hidden=\"1\"/></cols>"
        for sheet in [rows, hidden + rows] {
            let breaks = (1...2_000).map { "<brk id=\"\($0)\" man=\"1\"/>" }.joined()
            let workbook = try PrintFixture(sheet: sheet + settings + "<rowBreaks>\(breaks)</rowBreaks>", names: names).workbook()
            let pages = try workbook.checkedPages()
            #expect(!pages.isEmpty)
            #expect(pages.reduce(0) { $0 + $1.elements.count } < 9_000 * 4, "cells, and what is printed beside them")
        }
    }

    @Test func linesAndHeadingsTooCloseToSeeAreLeftOut() throws {
        // 40 pages beside each other, each with 40,000 rows of a thousandth of a point.
        let cells = (1...40).map { "<c r=\"\(CellAddress(uncheckedRow: 1, column: $0))\"><v>1</v></c>" }.joined()
        let breaks = (1...40).map { "<brk id=\"\($0)\" man=\"1\"/>" }.joined()
        let pages = try PrintFixture(sheet: """
        <sheetFormatPr defaultRowHeight="0.001"/><sheetData><row r="1">\(cells)</row>\
        <row r="40000"><c r="A40000"><v>1</v></c></row></sheetData>\
        <printOptions headings="1" gridLines="1"/><colBreaks>\(breaks)</colBreaks>
        """).workbook().checkedPages()
        #expect(pages.count == 40)
        #expect(pages.allSatisfy { $0.elements.count < 100 })
    }

    @Test func whatPagesAddToTheCellsIsLimited() throws {
        func workbook(_ settings: String, pages: Int) throws -> Workbook {
            let breaks = (1...pages).map { "<brk id=\"\($0)\" man=\"1\"/>" }.joined()
            return try PrintFixture(sheet: PrintFixture.rows(pages) + settings + "<rowBreaks>\(breaks)</rowBreaks>").workbook()
        }
        let lines = String(repeating: "x&#10;", count: 250)
        let header = "<headerFooter><oddHeader>&amp;L\(lines)&amp;R\(lines)</oddHeader><oddFooter>\(lines)</oddFooter></headerFooter>"
        let page = try workbook(header, pages: 1).checkedPages()[0]
        let height = page.size.height.points
        #expect(page.marginBoxes.count == 3)
        #expect(page.marginBoxes.allSatisfy { Double($0.text.paragraphs.count) * 13.2 < height + 13.2 }, "a page holds no more")

        let long = try workbook(header, pages: 4_000)
        #expect(throws: OfficeError.outputTooLarge) { try long.pages() }
        #expect(throws: OfficeError.outputTooLarge) { try long.pageCount() }
        #expect(try workbook("<headerFooter><oddHeader>&amp;P</oddHeader></headerFooter>", pages: 4_000).pageCount() == 4_000)
    }
}

// MARK: - Helpers

/// A workbook of one sheet, `Data`, made of the given XML.
private struct PrintFixture {
    static let namespace = """
    xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" \
    xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    """

    var sheet: String
    var names = ""
    var parts: [String: String] = [:]
    var relations: [(from: String, type: String, target: String, id: String)] = []

    /// Cells that hold their row number, 15 points high.
    static func rows(_ count: Int, columns: Int = 1) -> String {
        let rows = (1...count).map { row -> String in
            let cells = (1...columns).map { "<c r=\"\(CellAddress(uncheckedRow: row, column: $0))\"><v>\(row)</v></c>" }
            return "<row r=\"\(row)\" ht=\"15\" customHeight=\"1\">" + cells.joined() + "</row>"
        }
        return "<sheetData>\(rows.joined())</sheetData>"
    }

    static func name(_ name: String, _ value: String) -> String {
        "<definedName name=\"_xlnm.\(name)\" localSheetId=\"0\">\(value)</definedName>"
    }

    /// A table in A1:C5 with header and total row. B3 has a fill, C4 is missing, and row 6 is below it.
    static func table(info: String) -> PrintFixture {
        func row(_ number: Int, _ cells: [String]) -> String { "<row r=\"\(number)\">\(cells.joined())</row>" }
        func number(_ reference: String, _ value: Int, style: Int = 0) -> String {
            "<c r=\"\(reference)\" s=\"\(style)\"><v>\(value)</v></c>"
        }
        let header = ["A", "B", "C"].map { "<c r=\"\($0)1\" t=\"inlineStr\"><is><t>\($0)</t></is></c>" }
        var rows = [row(1, header), row(2, [number("A2", 1), number("B2", 2), number("C2", 3)])]
        rows.append(row(3, [number("A3", 4), number("B3", 5, style: 1), number("C3", 6)]))
        rows.append(row(4, [number("A4", 7), number("B4", 8)]))
        rows.append(row(5, [number("A5", 12), number("B5", 15), number("C5", 9)]))
        rows.append(row(6, [number("A6", 1)]))
        var fixture = PrintFixture(sheet: "<sheetData>\(rows.joined())</sheetData><tableParts><tablePart r:id=\"rId7\"/></tableParts>")
        fixture.parts["/xl/tables/table1.xml"] = """
        <table \(namespace) id="1" name="T" displayName="T" ref="A1:C5" totalsRowCount="1"><tableColumns count="3">\
        <tableColumn id="1" name="A"/><tableColumn id="2" name="B"/><tableColumn id="3" name="C"/></tableColumns>\(info)</table>
        """
        fixture.relations = [(
            "/xl/worksheets/sheet1.xml", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/table",
            "../tables/table1.xml", "rId7"
        )]
        return fixture
    }

    /// A pivot table in A1:B4 with a header row and, unless `rows` say otherwise, two items and the grand total.
    static func pivot(info: String, rows: String = "<i><x/></i><i><x v=\"1\"/></i><i t=\"grand\"><x/></i>") -> PrintFixture {
        var fixture = PrintFixture(sheet: PrintFixture.rows(5, columns: 2))
        let fields = rows.contains(" r=") ? "<rowFields count=\"2\"><field x=\"0\"/><field x=\"1\"/></rowFields>" : ""
        fixture.parts["/xl/pivotTables/pivotTable1.xml"] = """
        <pivotTableDefinition \(namespace) name="P" cacheId="1"><location ref="A1:B4" firstHeaderRow="1" firstDataRow="1" \
        firstDataCol="1"/>\(fields)<rowItems>\(rows)</rowItems><pivotTableStyleInfo \(info)/></pivotTableDefinition>
        """
        fixture.relations = [(
            "/xl/worksheets/sheet1.xml", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/pivotTable",
            "../pivotTables/pivotTable1.xml", "rId9"
        )]
        return fixture
    }

    static func theme(accent1: String, accent2: String) -> String {
        let colors = [
            ("dk1", "000000"), ("lt1", "FFFFFF"), ("dk2", "44546A"), ("lt2", "E7E6E6"), ("accent1", accent1), ("accent2", accent2),
            ("accent3", "A5A5A5"), ("accent4", "FFC000"), ("accent5", "5B9BD5"), ("accent6", "70AD47"), ("hlink", "0563C1"),
            ("folHlink", "954F72")
        ].map { "<a:\($0.0)><a:srgbClr val=\"\($0.1)\"/></a:\($0.0)>" }
        return """
        <a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="T"><a:themeElements>\
        <a:clrScheme name="C">\(colors.joined())</a:clrScheme></a:themeElements></a:theme>
        """
    }

    private static let styles = """
    <styleSheet \(namespace)><fonts><font><sz val="11"/><name val="Calibri"/></font></fonts>\
    <fills><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill>\
    <fill><patternFill patternType="solid"><fgColor rgb="FFFF0000"/></patternFill></fill>\
    <fill><patternFill patternType="mediumGray"><fgColor rgb="FFFF0000"/><bgColor rgb="FFFFFFFF"/></patternFill></fill>\
    <fill><gradientFill degree="90"><stop position="0"><color rgb="FFFFFFFF"/></stop>\
    <stop position="1"><color theme="4"/></stop></gradientFill></fill></fills>\
    <cellXfs><xf/><xf fillId="2" applyFill="1"/><xf fillId="3" applyFill="1"/><xf fillId="4" applyFill="1"/>\
    <xf applyAlignment="1"><alignment textRotation="90" wrapText="1"/></xf>\
    <xf applyAlignment="1"><alignment horizontal="centerContinuous"/></xf></cellXfs>\
    <dxfs count="3"><dxf><fill><patternFill><bgColor rgb="FF00FF00"/></patternFill></fill></dxf>\
    <dxf><fill><patternFill><bgColor rgb="FF0000FF"/></patternFill></fill></dxf>\
    <dxf><fill><patternFill><bgColor rgb="FFFFFF00"/></patternFill></fill></dxf></dxfs>\
    <tableStyles count="1"><tableStyle name="Mine" pivot="0" count="6">\
    <tableStyleElement type="firstHeaderCell" dxfId="0"/><tableStyleElement type="lastHeaderCell" dxfId="1"/>\
    <tableStyleElement type="lastTotalCell" dxfId="0"/>\
    <tableStyleElement type="lastColumn" dxfId="2"/>\
    <tableStyleElement type="firstRowStripe" size="2" dxfId="0"/>\
    <tableStyleElement type="secondRowStripe" dxfId="1"/>\
    </tableStyle></tableStyles></styleSheet>
    """

    func workbook() throws -> Workbook {
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "Data")]).data())
        package.setBinaryPart("/xl/styles.xml", data: Data(Self.styles.utf8))
        package.removePart("/xl/theme/theme1.xml") // The expected colours are those of files without a theme.
        package.setBinaryPart(
            "/xl/worksheets/sheet1.xml", data: Data("<worksheet \(Self.namespace)>\(sheet)</worksheet>".utf8)
        )
        for (path, text) in parts { package.setBinaryPart(path, contentType: "application/octet-stream", data: Data(text.utf8)) }
        for relation in relations {
            package.addRelationship(from: relation.from, type: relation.type, target: relation.target, preferredId: relation.id)
        }
        if !names.isEmpty, let main = package.partData("/xl/workbook.xml") {
            let text = String(decoding: main, as: UTF8.self)
                .replacingOccurrences(of: "</sheets>", with: "</sheets><definedNames>\(names)</definedNames>")
            package.setBinaryPart("/xl/workbook.xml", data: Data(text.utf8))
        }
        return try Workbook(data: package.serialize())
    }
}

private extension Workbook {
    /// The rendered pages, whose number `pageCount()` must know.
    func checkedPages() throws -> [OfficePage] {
        let layout = try self.pages()
        let pages = try (0..<layout.count).map(layout.page)
        #expect(try pageCount() == pages.count)
        return pages
    }
}

private extension OfficePage {
    var boxes: [TextBox] { elements.compactMap { if case .textBox(let box) = $0 { box } else { nil } } }
    var lines: [Connector] { elements.compactMap { if case .connector(let line) = $0 { line } else { nil } } }
    var cellNames: [String] { boxes.compactMap(\.name) }
    /// Headers and footers: text that no cell holds.
    var marginBoxes: [TextBox] { boxes.filter { $0.name == nil } }
    var marginTexts: [String] { marginBoxes.map(\.text.plainText) }

    func box(_ name: String) -> TextBox? { boxes.first { $0.name == name } }

    /// What a cell is painted with. Below text that may run out of its cell, the fill is a shape of its own.
    func fill(_ name: String) -> OfficeFillStyle? {
        guard let box = box(name), box.fill == .none else { return box(name)?.fill }
        let shapes = elements.compactMap { if case .shape(let shape) = $0 { shape } else { nil } }
        return shapes.first { $0.frame == box.frame }?.fill ?? OfficeFillStyle.none
    }
}
