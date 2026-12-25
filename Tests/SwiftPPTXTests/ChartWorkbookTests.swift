import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX

/// A chart shows a copy of data that stands in a workbook beside it.
@Suite("Chart workbooks")
struct ChartWorkbookTests {
    static let chartPath = "/ppt/charts/chart1.xml", workbookPath = "/ppt/embeddings/Microsoft_Excel_Worksheet1.xlsx"
    private var chartPath: String { Self.chartPath }
    private var workbookPath: String { Self.workbookPath }
    fileprivate static let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    fileprivate static let types = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"

    static let sheet = """
    <worksheet xmlns="\(main)"><dimension ref="A1:C8"/><sheetData>
    <row r="1" spans="1:3"><c r="A1" t="s"><v>0</v></c><c r="B1" s="4" t="s"><v>1</v></c><c r="C1" t="s"><v>2</v></c></row>
    <row r="2" spans="1:3" ht="30"><c r="A2" t="s"><v>3</v></c><c r="B2" s="7"><v>1</v></c><c r="C2"><v>4</v></c></row>
    <row r="3"><c r="A3" t="s"><v>4</v></c><c r="B3" s="7"><v>2</v></c><c r="C3"><v>5</v></c></row>
    <row r="8"><c r="A8" t="inlineStr"><is><t>To resize the range, drag its corner.</t></is></c></row>
    </sheetData><tableParts count="1"><tablePart r:id="rId1" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"/>
    </tableParts></worksheet>
    """
    fileprivate static let table = """
    <table xmlns="\(main)" id="1" name="Table1" displayName="Table1" ref="A1:C3"><autoFilter ref="A1:C3"/>
    <tableColumns count="3"><tableColumn id="1" name="Month"/><tableColumn id="2" name="North" dataDxfId="1"/>
    <tableColumn id="3" name="South"/></tableColumns><tableStyleInfo name="TableStyleLight9"/></table>
    """
    static let backup = """
    <worksheet xmlns="\(main)"><sheetData><row r="1"><c r="A1"><f>SUM(A4:A9)</f><v>10</v></c></row></sheetData></worksheet>
    """

    /// A deck with a chart whose workbook has a table, a second worksheet and formatted cells.
    static func deck(
        sheet: String = ChartWorkbookTests.sheet, table: String? = ChartWorkbookTests.table,
        backup: String = ChartWorkbookTests.backup, chart edit: (String) -> String = { $0 }
    ) throws -> Presentation {
        let chart = OfficeChart(.columnClustered, title: "Sales", categories: ["Jan", "Feb"], series: [
            ChartSeries(name: "North", values: [1, 2]), ChartSeries(name: "South", values: [4, 5])
        ])
        let element = ChartElement(chart, frame: .inches(x: 1, y: 1, width: 6, height: 4))
        var package = try OPCPackage(data: Presentation(slides: [Slide(elements: [.chart(element)])]).data())
        var workbook = try Self.workbook(package)
        let relationships = String(Self.types.dropLast())
        workbook.setBinaryPart("/xl/workbook.xml", data: Data("""
        <workbook xmlns="\(Self.main)" xmlns:r="\(relationships)"><sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/>
        <sheet name="Backup" sheetId="2" r:id="rId9"/></sheets><definedNames><definedName name="Total">Backup!$A$1</definedName>
        </definedNames></workbook>
        """.utf8))
        workbook.setBinaryPart("/xl/worksheets/sheet1.xml", data: Data(sheet.utf8))
        workbook.setBinaryPart("/xl/worksheets/sheet2.xml", data: Data(backup.utf8))
        workbook.addRelationship(
            from: "/xl/workbook.xml", type: Self.types + "worksheet", target: "worksheets/sheet2.xml", preferredId: "rId9"
        )
        workbook.addRelationship(from: "/xl/workbook.xml", type: Self.types + "sharedStrings", target: "sharedStrings.xml")
        let strings = ["Month", "North", "South", "Jan", "Feb"].map { "<si><t>\($0)</t></si>" }.joined()
        workbook.setBinaryPart("/xl/sharedStrings.xml", data: Data("<sst xmlns=\"\(Self.main)\">\(strings)</sst>".utf8))
        if let table {
            workbook.setBinaryPart("/xl/tables/table1.xml", data: Data(table.utf8))
            workbook.addRelationship(
                from: "/xl/worksheets/sheet1.xml", type: Self.types + "table", target: "../tables/table1.xml", preferredId: "rId1"
            )
        }
        package.setBinaryPart(workbookPath, data: try workbook.serialize())
        let xml = String(decoding: try #require(package.partData(chartPath)), as: UTF8.self)
            .replacingOccurrences(of: "<c:gapWidth val=\"150\"/>", with: "<c:gapWidth val=\"37\"/><c:overlap val=\"-5\"/>")
            .replacingOccurrences(of: "<c:invertIfNegative val=\"0\"/>", with: """
            <c:invertIfNegative val="0"/><c:dPt><c:idx val="1"/><c:spPr><a:noFill/></c:spPr></c:dPt>
            <c:dLbls><c:dLbl><c:idx val="0"/><c:delete val="1"/></c:dLbl><c:dLblPos val="outEnd"/><c:showVal val="1"/></c:dLbls>
            <c:trendline><c:trendlineType val="linear"/></c:trendline>
            <c:errBars><c:errBarType val="both"/><c:errValType val="fixedVal"/><c:val val="1"/></c:errBars>
            """)
            .replacingOccurrences(of: "</c:ser>", with: "<c:extLst><c:ext uri=\"urn:x\"/></c:extLst></c:ser>")
            .replacingOccurrences(of: "<c:orientation val=\"minMax\"/>", with: "<c:orientation val=\"minMax\"/><c:max val=\"77\"/>")
        package.setBinaryPart(chartPath, data: Data(edit(xml).utf8))
        for (name, type) in [("style1", "chartStyle"), ("colors1", "chartColorStyle")] {
            package.setBinaryPart("/ppt/charts/\(name).xml", data: Data("<x/>".utf8))
            package.addRelationship(
                from: chartPath, type: "http://schemas.microsoft.com/office/2011/relationships/\(type)", target: "\(name).xml"
            )
        }
        return try Presentation(data: package.serialize())
    }

    /// The chart with 3-D columns that stand behind each other.
    static func solid(_ xml: String) -> String {
        let depth = "<c:serAx><c:axId val=\"9\"/><c:scaling/><c:delete val=\"0\"/><c:axPos val=\"b\"/><c:crossAx val=\"100001\"/></c:serAx>"
        return xml.replacingOccurrences(of: "c:barChart>", with: "c:bar3DChart>")
            .replacingOccurrences(of: "<c:overlap val=\"-5\"/>", with: "")
            .replacingOccurrences(of: "<c:dLblPos val=\"outEnd\"/>", with: "")
            .replacingOccurrences(of: "<c:grouping val=\"clustered\"/>", with: "<c:grouping val=\"standard\"/>")
            .replacingOccurrences(of: "</c:bar3DChart>", with: "<c:axId val=\"9\"/></c:bar3DChart>")
            .replacingOccurrences(of: "</c:valAx>", with: "</c:valAx>" + depth)
            .replacingOccurrences(of: "<c:plotArea>", with: "<c:view3D/><c:floor/><c:plotArea>")
    }

    /// The chart with days for categories: 5 and 6 January 2002.
    static func dates(_ xml: String) -> String {
        let cache = "<c:numRef><c:f>Sheet1!$A$2:$A$3</c:f><c:numCache><c:formatCode>m/d/yyyy</c:formatCode><c:ptCount val=\"2\"/>"
            + "<c:pt idx=\"0\"><c:v>37261</c:v></c:pt><c:pt idx=\"1\"><c:v>37262</c:v></c:pt></c:numCache></c:numRef>"
        return xml.replacingOccurrences(
            of: "<c:strRef><c:f>Sheet1!\\$A\\$2:\\$A\\$3.*?</c:strRef>",
            with: NSRegularExpression.escapedTemplate(for: cache), options: .regularExpression
        ).replacingOccurrences(of: "c:catAx>", with: "c:dateAx>").replacingOccurrences(of: "<c:lblAlgn val=\"ctr\"/>", with: "")
            .replacingOccurrences(of: "<c:noMultiLvlLbl val=\"0\"/>", with: "<c:baseTimeUnit val=\"days\"/>")
    }

    private func edit(_ deck: inout Presentation, at index: Int = 0, _ change: (inout OfficeChart) -> Void) throws {
        guard case .chart(var element) = deck.slides[0].elements[index] else { Issue.record("Expected a chart"); return }
        change(&element.chart)
        deck.slides[0].elements[index] = .chart(element)
    }

    private static func workbook(_ package: OPCPackage, _ path: String? = nil) throws -> OPCPackage {
        let data = try #require(package.partData(path ?? workbookPath))
        return try OPCPackage(data: data)
    }

    private func text(_ package: OPCPackage, _ path: String) throws -> String {
        String(decoding: try #require(package.partData(path)), as: UTF8.self)
    }

    /// The deck shows the same chart after saving, and the workbook has its data.
    private func reopened(_ deck: Presentation, warns: Bool = false) throws -> (package: OPCPackage, chart: OfficeChart) {
        let warnings = deck.validate().issues.filter { $0.code == "PPTX_CHART_WORKBOOK_NOT_UPDATED" }
        #expect(warnings.isEmpty != warns, "\(warnings.map(\.message))")
        let package = try OPCPackage(data: deck.data())
        let saved = try Presentation(data: package.serialize())
        guard case .chart(let before)? = deck.slides[0].elements.first, case .chart(let after)? = saved.slides[0].elements.first else {
            Issue.record("Expected a chart")
            throw OfficeError.missingPart("chart")
        }
        var expected = before.chart
        // A pie has no axis that could keep its limits.
        if expected.kind == .pie { expected.valueAxisScale = ChartAxisScale() }
        #expect(after.chart == expected)
        if !warns, let path = after.source?.workbookPath, let root = try package.xmlPart(after.source?.path ?? "")?.root {
            let data = try #require(package.partData(path))
            let lookup = try #require(DrawingMLChartWorkbookCodec.makeLookup(workbookData: data))
            let inCells = try #require(DrawingMLChartReader.read(root, values: lookup))
            #expect(inCells.categories == after.chart.categories)
            #expect(inCells.series.map(\.name) == after.chart.series.map(\.name))
            #expect(inCells.series.map(\.values) == after.chart.series.map(\.values))
        }
        return (package, after.chart)
    }

    @Test func oneValueChangesOneCell() throws {
        var deck = try Self.deck()
        let source = try OPCPackage(data: deck.data()), old = try Self.workbook(source)
        try edit(&deck) { $0.series[0].values[0] = 9876.5 }
        let saved = try reopened(deck).package, new = try Self.workbook(saved)
        #expect(Set(saved.partPaths) == Set(source.partPaths))
        #expect(Set(new.partPaths) == Set(old.partPaths))
        for path in old.partPaths where path != "/xl/worksheets/sheet1.xml" {
            #expect(new.partData(path) == old.partData(path), "\(path)")
        }
        let cells = try XMLTreeParser.parse(Self.sheet.replacingOccurrences(of: "s=\"7\"><v>1<", with: "s=\"7\"><v>9876.5<")).root
        let kept = try #require(try new.xmlPart("/xl/worksheets/sheet1.xml")?.root)
        #expect(kept.firstChild(localName: "sheetData")?.elementChildren == cells.firstChild(localName: "sheetData")?.elementChildren)
        let expected = try text(source, chartPath).replacingOccurrences(
            of: "<c:pt idx=\"0\"><c:v>1</c:v>", with: "<c:pt idx=\"0\"><c:v>9876.5</c:v>"
        )
        #expect(try saved.xmlPart(chartPath)?.root == XMLTreeParser.parse(expected).root)
        #expect(saved.partData("/ppt/slides/slide1.xml") == source.partData("/ppt/slides/slide1.xml"))
    }

    @Test func namesAndCategoriesChangeInTheTableToo() throws {
        var deck = try Self.deck()
        #expect(deck.replaceText(["North": "West", "Feb": "Mai", "Sales": "Costs"]) == 3)
        let saved = try reopened(deck).package, book = try Self.workbook(saved)
        #expect(try text(book, "/xl/tables/table1.xml").contains("name=\"West\""))
        #expect(try text(book, "/xl/worksheets/sheet1.xml").contains("r=\"B1\" s=\"4\" t=\"inlineStr\""))
        #expect(try text(saved, chartPath).contains("max val=\"77\""))
    }

    @Test func newPointsExtendTheRangeAndTheTable() throws {
        var deck = try Self.deck()
        try edit(&deck) { chart in
            chart.categories.append("Mar")
            for index in chart.series.indices { chart.series[index].values.append(Double(7 + index)) }
        }
        let saved = try reopened(deck).package, book = try Self.workbook(saved)
        let chart = try text(saved, chartPath)
        for range in ["Sheet1!$A$2:$A$4", "Sheet1!$B$2:$B$4", "Sheet1!$C$2:$C$4"] { #expect(chart.contains(range)) }
        #expect(try text(book, "/xl/tables/table1.xml").contains("ref=\"A1:C4\""))
        #expect(!(try text(book, "/xl/tables/table1.xml")).contains("ref=\"A1:C3\""))
        #expect(try text(book, "/xl/worksheets/sheet1.xml").contains("<c r=\"B4\" s=\"7\"><v>7</v></c>"))
    }

    @Test func aNewSeriesTakesTheNextColumn() throws {
        var deck = try Self.deck()
        try edit(&deck) { $0.series.insert(ChartSeries(name: "East", values: [8, 9]), at: 1) }
        let saved = try reopened(deck).package, book = try Self.workbook(saved)
        #expect(try text(saved, chartPath).contains("Sheet1!$D$2:$D$3"))
        let table = try text(book, "/xl/tables/table1.xml")
        #expect(table.contains("ref=\"A1:D3\""))
        #expect(table.contains("<tableColumn id=\"4\" name=\"East\"/>"))
        #expect(table.contains("tableColumns count=\"4\""))
        #expect(try text(book, "/xl/worksheets/sheet1.xml").contains("ref=\"A1:D8\""))
    }

    @Test(arguments: [false, true])
    func renamedSeriesAreRecognizedWhenTheirNumberChanges(isRemoved: Bool) throws {
        var deck = try Self.deck()
        try edit(&deck) { chart in
            chart.series[0].name = "West"
            chart.series[1].name = "Mid"
            if isRemoved { chart.series.removeFirst() } else { chart.series.append(ChartSeries(name: "East", values: [8, 9])) }
        }
        let xml = try text(reopened(deck).package, chartPath)
        #expect(xml.components(separatedBy: "<c:trendline>").count == (isRemoved ? 2 : 3))
        #expect(xml.contains("Sheet1!$C$1") && xml.contains("Sheet1!$B$1") != isRemoved)
        #expect(xml.contains("Sheet1!$D$1") != isRemoved && !xml.contains("Sheet1!$E$1"))
    }

    /// Series that share their Y values are told apart by the rest of their data.
    @Test func aRenamedSeriesIsNotTakenForTheRemovedOne() {
        let left = ChartSeries(name: "Left", values: [1, 2], xValues: [0.7, 1.8], bubbleSizes: [1, 1])
        let right = ChartSeries(name: "Right", values: [1, 2], xValues: [10, 20], bubbleSizes: [1, 1])
        let bigger = ChartSeries(name: "Bigger", values: [1, 2], xValues: [10, 20], bubbleSizes: [5, 5])
        for index in 0..<3 {
            var survivor = [left, right, bigger][index]
            survivor.name = "Survivor"
            #expect(ChartPatch.matches(from: [left, right, bigger], to: [survivor]) == [index])
        }
        #expect(ChartPatch.matches(from: [left, right], to: [ChartSeries(name: "New", values: [1, 2], xValues: [5, 6])]) == [nil])
    }

    @Test func aSeriesThatGetsTheNameOfTheRemovedOneKeepsItsCells() throws {
        var deck = try Self.deck()
        try edit(&deck) { chart in
            chart.series.removeFirst()
            chart.series[0].name = "North"
        }
        let source = try Self.workbook(OPCPackage(data: Self.deck().data()))
        // The table has a column of this name already, so the workbook stays. The chart still shows the cells of the survivor.
        let saved = try reopened(deck, warns: true).package
        #expect(try text(saved, chartPath).contains("Sheet1!$C$2:$C$3") && !text(saved, chartPath).contains("Sheet1!$B$2:$B$3"))
        #expect(try text(Self.workbook(saved), "/xl/worksheets/sheet1.xml") == text(source, "/xl/worksheets/sheet1.xml"))
    }

    /// The years move on by one, and each series keeps its name, its look and its cells.
    @Test func seriesKeepTheirNamesWhenTheirDataMovesOn() {
        let old = [ChartSeries(name: "Last year", values: [1, 2]), ChartSeries(name: "This year", values: [3, 4])]
        let new = [ChartSeries(name: "Last year", values: [3, 4]), ChartSeries(name: "This year", values: [5, 6])]
        #expect(ChartPatch.matches(from: old, to: new) == [0, 1])
    }

    /// A chart can hold 15 digits of a number that has 17 in its cell.
    @Test func aCellWithMoreDigitsThanTheChartFollows() throws {
        let sheet = Self.sheet.replacingOccurrences(of: "s=\"7\"><v>1</v>", with: "s=\"7\"><v>0.12345678901234568</v>")
        var deck = try Self.deck(sheet: sheet) { $0.replacingOccurrences(of: "<c:v>1</c:v>", with: "<c:v>0.123456789012346</c:v>") }
        try edit(&deck) { $0.series[0].values[0] = 7 }
        let book = try Self.workbook(reopened(deck).package)
        #expect(try text(book, "/xl/worksheets/sheet1.xml").contains("<c r=\"B2\" s=\"7\"><v>7</v>"))
    }

    @Test func removedAndReorderedSeriesLeaveTheCellsAlone() throws {
        var deck = try Self.deck()
        let old = try Self.workbook(OPCPackage(data: deck.data()))
        try edit(&deck) { $0.series.swapAt(0, 1) }
        var saved = try reopened(deck).package
        #expect(try Self.workbook(saved) == old)
        #expect(try text(saved, chartPath).components(separatedBy: "max val=\"77\"").count == 3)
        try edit(&deck) { $0.series.removeFirst() }
        saved = try reopened(deck).package
        #expect(try Self.workbook(saved) == old)
        try edit(&deck) { $0.series[0].values.removeLast(); $0.categories.removeLast() }
        saved = try reopened(deck).package
        #expect(try Self.workbook(saved) == old)
        #expect(try text(saved, chartPath).contains("<c:f>Sheet1!$B$2</c:f>"))
    }

    @Test(arguments: [
        ("Sheet1!A1:C9", true), ("Sheet1!B:B", true), ("SUM('Sheet1'!2:2)", true), ("Sheet1!C2*2", false), ("\"Sheet1!B2\"&B2", false)
    ])
    func formulasThatReadTheCellAreCalculatedAgain(formula: String, isStale: Bool) throws {
        let escaped = formula.replacingOccurrences(of: "&", with: "&amp;")
        var deck = try Self.deck(backup: Self.backup.replacingOccurrences(of: "SUM(A4:A9)", with: escaped))
        try edit(&deck) { $0.series[0].values[0] = 3 }
        let book = try Self.workbook(reopened(deck).package)
        #expect(try text(book, "/xl/workbook.xml").contains("fullCalcOnLoad=\"1\"") == isStale)
    }

    /// In each case the workbook stays as it is, the chart shows the new data, and validation says so.
    @Test(arguments: [
        "formula", "sheet", "several", "file", "name", "binary", "occupied", "hidden", "total", "taken", "linked", "array", "merged",
        "other data", "more rows", "same cells", "missing"
    ])
    func aWorkbookThatCannotFollowIsKept(problem: String) throws {
        let formula = Self.sheet.replacingOccurrences(of: "<v>1</v></c><c r=\"C2\">", with: "<f>1</f><v>1</v></c><c r=\"C2\">")
        let occupied = Self.sheet.replacingOccurrences(of: "<row r=\"8\"><c r=\"A8\"", with: "<row r=\"4\"><c r=\"A4\"")
        let hidden = Self.sheet.replacingOccurrences(of: "<row r=\"3\">", with: "<row r=\"3\" hidden=\"1\">")
        let total = Self.table.replacingOccurrences(of: " ref=\"A1:C3\"><a", with: " totalsRowCount=\"1\" ref=\"A1:C4\"><a")
        let array = Self.sheet.replacingOccurrences(of: "s=\"7\"><v>2<", with: "s=\"7\"><f t=\"array\" ref=\"B2:B3\">C2:C3</f><v>2<")
        let merge = "<mergeCells><mergeCell ref=\"A4:C4\"/></mergeCells>"
        let merged = Self.sheet.replacingOccurrences(of: "</sheetData>", with: "</sheetData>" + merge)
        let otherData = Self.sheet.replacingOccurrences(of: "s=\"7\"><v>1<", with: "s=\"7\"><v>777<")
        let sheets = [
            "formula": formula, "occupied": occupied, "hidden": hidden, "array": array, "merged": merged, "other data": otherData,
            "more rows": occupied
        ]
        let references = [
            "sheet": "Gone!", "several": "Sheet1:Backup!", "file": "[1]Sheet1!", "name": "Sheet1!Data", "hidden": "Sheet1!"
        ]
        var deck = try Self.deck(sheet: sheets[problem] ?? Self.sheet, table: problem == "total" ? total : Self.table) { xml in
            if problem == "same cells" { return xml.replacingOccurrences(of: "$C$2:$C$3", with: "$B$2:$B$3") }
            if problem == "more rows" { return xml.replacingOccurrences(of: "\\$3</c:f>", with: "\\$4</c:f>", options: .regularExpression) }
            guard let reference = references[problem] else { return xml }
            let all = problem == "name" ? "Sheet1!Data" : problem == "hidden" ? "Sheet1!$B$2:$B$4" : reference + "$B$2:$B$3"
            return xml.replacingOccurrences(of: "Sheet1!$B$2:$B$3", with: all)
        }
        if problem == "binary" || problem == "linked" {
            var package = try OPCPackage(data: deck.data())
            if problem == "binary" {
                package.setBinaryPart(workbookPath, data: Data([0xD0, 0xCF, 0x11]))
            } else {
                let id = try #require(package.relationships(for: chartPath).first { $0.type.hasSuffix("/package") }?.id)
                package.relationshipsByPart[chartPath]?.removeAll { $0.id == id }
                package.addRelationship(
                    from: chartPath, type: Self.types + "oleObject", target: "https://example.org/a.xlsx", isExternal: true, preferredId: id
                )
            }
            deck = try Presentation(data: package.serialize())
        }
        if problem == "missing" {
            var package = try OPCPackage(data: deck.data())
            package.removePart(workbookPath)
            deck = try Presentation(data: package.serialize())
        }
        let source = try OPCPackage(data: deck.data())
        try edit(&deck) { chart in
            switch problem {
            case "occupied", "total", "merged", "more rows":
                chart.categories.append("Mar")
                for index in chart.series.indices { chart.series[index].values.append(3) }
            case "taken": chart.series[0].name = "south"
            default: chart.series[0].values[0] = 9876.5
            }
        }
        let saved = try reopened(deck, warns: true).package
        #expect(saved.partData(workbookPath) == source.partData(workbookPath))
    }

    /// PowerPoint wants to repair a file whose chart names a link that is gone.
    @Test(arguments: [
        "https://example.org/a.xlsx", "file:///C:\\Sales%20Data\\a.xlsx", "\\\\server\\share\\a.xlsx"
    ])
    func aLinkedWorkbookStaysLinked(target: String) throws {
        var package = try OPCPackage(data: Self.deck().data())
        let id = try #require(package.relationships(for: chartPath).first { $0.type.hasSuffix("/package") }?.id)
        package.relationshipsByPart[chartPath]?.removeAll { $0.id == id }
        package.addRelationship(from: chartPath, type: Self.types + "oleObject", target: target, isExternal: true, preferredId: id)
        var deck = try Presentation(data: package.serialize())
        deck.slides[0].isHidden = true
        let saved = try OPCPackage(data: deck.data())
        #expect(saved.relationships(for: chartPath) == package.relationships(for: chartPath))
        let chart = try #require(try saved.xmlPart(chartPath)).root
        #expect(chart.firstChild(localName: "externalData")?.attribute(localName: "id") == id)
    }

    /// Excel ignores case in the names of table columns, and marks some characters.
    @Test(arguments: ["Table1[North]", "Table1[north]", "Table1[[#This Row],[NORTH]]", "Table1[@north]"])
    func aColumnThatAFormulaNamesKeepsItsName(reference: String) throws {
        var deck = try Self.deck(backup: Self.backup.replacingOccurrences(of: "A4:A9", with: reference))
        let source = try OPCPackage(data: deck.data())
        try edit(&deck) { $0.series[0].name = "West" }
        #expect(try reopened(deck, warns: true).package.partData(workbookPath) == source.partData(workbookPath))
    }

    /// One point does not say whether the next one goes below or beside it. The name of the series does.
    @Test func aSinglePointInARowGrowsToTheRight() throws {
        let sheet = "<worksheet xmlns=\"\(Self.main)\"><sheetData><row r=\"1\"><c r=\"B1\" t=\"s\"><v>3</v></c></row>"
            + "<row r=\"2\"><c r=\"A2\" t=\"s\"><v>1</v></c><c r=\"B2\"><v>1</v></c></row></sheetData></worksheet>"
        var deck = try Self.deck(sheet: sheet, table: nil) { xml in
            let series = xml.components(separatedBy: "<c:ser>")
            let one = series[1].replacingOccurrences(of: "$B$1", with: "$A$2")
                .replacingOccurrences(of: "$A$2:$A$3", with: "$B$1")
                .replacingOccurrences(of: "$B$2:$B$3", with: "$B$2")
                .replacingOccurrences(of: "ptCount val=\"2\"", with: "ptCount val=\"1\"")
                .replacingOccurrences(of: "<c:pt idx=\"1\">.*?</c:pt>", with: "", options: .regularExpression)
            let end = series[2].range(of: "</c:ser>").map { String(series[2][$0.upperBound...]) } ?? ""
            return series[0] + "<c:ser>" + one + end
        }
        try edit(&deck) { $0.categories.append("Feb"); $0.series[0].values.append(6) }
        let saved = try reopened(deck).package
        #expect(try text(saved, chartPath).contains("Sheet1!$B$2:$C$2"))
        #expect(try text(Self.workbook(saved), "/xl/worksheets/sheet1.xml").contains("<c r=\"C2\"><v>6</v>"))
    }

    @Test func aChartKeepsItsDataWhenAnotherOneSharesItsWorkbook() throws {
        var package = try OPCPackage(data: SlideEditVariant.shared.deck().data())
        try SlideEditVariant.shared.finish(&package)
        var deck = try Presentation(data: package.serialize())
        try edit(&deck) { $0.series[0].values[0] = 50 }
        let saved = try Presentation(data: deck.data())
        let charts = saved.slides[0].elements.compactMap { if case .chart(let chart) = $0 { chart } else { nil } }
        #expect(charts.map(\.chart.series[0].values[0]) == [50, 1])
        let source = try #require(charts[0].source)
        let books = try charts.map { try Self.workbook(source.package, $0.source?.workbookPath) }
        #expect(try text(books[0], "/xl/worksheets/sheet1.xml").contains("<v>50</v>"))
        #expect(try books[1] == Self.workbook(package))
    }

    @Test(arguments: ["1", "4294967295", "9223372036854775807"])
    func aNewSeriesGetsANumberThatFits(last: String) throws {
        var deck = try Self.deck { $0.replacingOccurrences(of: "<c:idx val=\"1\"/><c:order", with: "<c:idx val=\"\(last)\"/><c:order") }
        try edit(&deck) {
            $0.series.append(ChartSeries(name: "A", values: [1, 2]))
            $0.series.append(ChartSeries(name: "B", values: [1, 2]))
        }
        let xml = try text(reopened(deck).package, chartPath)
        let numbers = xml.components(separatedBy: "<c:ser><c:idx val=\"").dropFirst().map { $0.prefix { $0 != "\"" } }
        #expect(numbers == ["0", last[...]] + (last == "1" ? ["2", "3"] : ["1", "2"]))
    }

    @Test(arguments: [ChartKind.barClustered, .columnStacked, .line, .area, .pie, .radar, .scatterLines])
    func solidAndFlatChartsStayValidInAnotherKind(kind: ChartKind) throws {
        for isSolid in [true, false] {
            var deck = try Self.deck { isSolid ? Self.solid($0) : $0 }
            try edit(&deck) { $0.kind = kind }
            let saved = try reopened(deck).package
            let root = try #require(try saved.xmlPart(chartPath)?.root), xml = try text(saved, chartPath)
            #expect(ChartStructure.problems(in: root) == [], "\(kind) \(isSolid)")
            #expect(xml.contains("bar3DChart") == (isSolid && [.barClustered, .columnStacked].contains(kind)))
            #expect(xml.components(separatedBy: "uri=\"urn:x\"").count == 3)
            let hasTrends = ![.pie, .radar].contains(kind)
            #expect(xml.contains("<c:trendline>") == hasTrends && xml.contains("<c:errBars>") == hasTrends, "\(kind) \(isSolid)")
        }
    }

    /// One text turns the axis into one of texts. The days beside it look as before.
    @Test(arguments: [true, false])
    func daysStayReadableBesideAText(isNew: Bool) throws {
        let sheet = Self.sheet.replacingOccurrences(of: "<c r=\"A2\" t=\"s\"><v>3</v>", with: "<c r=\"A2\"><v>37261</v>")
            .replacingOccurrences(of: "<c r=\"A3\" t=\"s\"><v>4</v>", with: "<c r=\"A3\"><v>37262</v>")
        var deck = try Self.deck(sheet: sheet, chart: Self.dates)
        try edit(&deck) { chart in
            #expect(chart.categories == ["37261", "37262"])
            guard isNew else { chart.categories[0] = "Start"; return }
            chart.categories.append("Later")
            for index in chart.series.indices { chart.series[index].values.append(1) }
        }
        #expect(!deck.validate().issues.contains { $0.code == "PPTX_CHART_WORKBOOK_NOT_UPDATED" })
        let package = try OPCPackage(data: deck.data())
        guard case .chart(let chart) = try Presentation(data: package.serialize()).slides[0].elements[0] else { return }
        #expect(chart.chart.categories == (isNew ? ["1/5/2002", "1/6/2002", "Later"] : ["Start", "1/6/2002"]))
        #expect(!(try text(package, chartPath)).contains("dateAx"))
        #expect(try text(Self.workbook(package), "/xl/worksheets/sheet1.xml").contains("<c r=\"A3\"><v>37262</v>"))
    }

    @Test(arguments: [
        (37_261.0, "m/d/yyyy", "1/5/2002"), (37_261, "[$-409]d\\-mmm\\-yy;@", "5-Jan-02"),
        (37_261, "dddd, mmmm dd", "Saturday, January 05"),
        (37_261.75, "yyyy-mm-dd hh:mm:ss", "2002-01-05 18:00:00"), (0.5, "h:mm AM/PM", "12:00 PM"), (1, "d.m.yy", "1.1.00"),
        (59, "m/d", "2/28"), (61, "m/d", "3/1"), (0.25, "0%", "25%"), (1234.5, "General", "1234.5"), (3, "\"Q\"0", "Q3"),
        (2.5, "[h]:mm", "60:00"), (0.0625, "[hh]:mm", "01:30"), (1.5, "[m]", "2160"), (1.25, "[mm]:ss", "1800:00"), (0.001, "[s]", "86"),
        (1.500005, "hh:mm:ss.000", "12:00:00.432"), (0.5, "ss.0", "00.0"),
        (1.500005, "[s].0\" s / \"hh:mm", "129600.4 s / 12:00"),
        (0.5, "ss.00000", "00.00000"), (0.99999999, "h:mm:ss", "0:00:00"),
        (60, "m/d/yyyy", "2/29/1900"), (0, "m/d/yyyy", "1/0/1900"), (1, "dddd", "Sunday"), (60, "ddd", "Wed"), (61, "ddd", "Thu")
    ])
    func numbersLookAsOnTheAxis(number: Double, format: String, text: String) {
        #expect(ChartLabel.text(number, format: format, uses1904DateSystem: false) == text)
    }

    @Test(arguments: [1e300, -1, 2_958_466, .infinity, .nan])
    func numbersThatAreNoDatesAreShownAsNumbers(number: Double) {
        let text = ChartLabel.text(number, format: "m/d/yyyy", uses1904DateSystem: false)
        #expect(text == DrawingMLChartWriter.formatNumericValue(number))
    }

    /// The chart shows 0, 1000000000 or a name, and the cell something close to it that is not the same.
    @Test(arguments: [
        ("0", "t=\"str\"><v>DO NOT DELETE</v>", "$B$2"), ("1000000000", "><v>1000000001</v>", "$B$2"),
        ("900000000000000", "><v>900000000000008</v>", "$B$2"), ("0.3", "><v>0.30000000000001</v>", "$B$2"),
        ("NOW HERE", "t=\"str\"><v>NOWHERE</v>", "$A$2")
    ])
    func aCellWithOtherDataIsKept(shown: String, cell: String, address: String) throws {
        let isName = address == "$A$2"
        let old = isName ? "<c r=\"A2\" t=\"s\"><v>3</v>" : "<c r=\"B2\" s=\"7\"><v>1</v>"
        let sheet = Self.sheet.replacingOccurrences(of: old, with: "<c r=\"\(isName ? "A2" : "B2")\" " + cell)
        #expect(sheet != Self.sheet)
        var deck = try Self.deck(sheet: sheet) {
            isName ? $0.replacingOccurrences(of: "<c:v>Jan</c:v>", with: "<c:v>\(shown)</c:v>")
                : $0.replacingOccurrences(of: "<c:v>1</c:v>", with: "<c:v>\(shown)</c:v>")
        }
        let source = try OPCPackage(data: deck.data())
        try edit(&deck) { chart in
            if isName {
                #expect(chart.categories[0] == shown)
                chart.categories[0] = "Label"
            } else {
                #expect(chart.series[0].values[0] == Double(shown))
                chart.series[0].values[0] = 4321.25
            }
        }
        #expect(try reopened(deck, warns: true).package.partData(workbookPath) == source.partData(workbookPath))
    }

    @Test func daysCanCountFrom1904() {
        #expect(ChartLabel.text(35_799, format: "m/d/yyyy", uses1904DateSystem: true) == "1/5/2002")
    }

    /// Styles, axis settings and labels of single points stay, whatever else about the chart changes.
    @Test func otherChangesKeepTheRestOfTheChart() throws {
        let changes: [(inout OfficeChart) -> Void] = [
            { $0.title = nil }, { $0.title = "New" }, { $0.legendPosition = .none }, { $0.legendPosition = .top },
            { $0.kind = .barStacked }, { $0.kind = .line }, { $0.series[1].seriesKind = .line },
            { $0.series[1].seriesKind = .line; $0.series[1].usesSecondaryAxis = true }, { $0.categoryAxisTitle = "Months" },
            { $0.valueAxisTitle = "Euro" }, { $0.numberFormat = "0.0" }, { $0.primaryAxisCrossesAt = 3 }, { $0.primaryAxisCrosses = .max },
            { $0.series[0].color = .rgb(1, 2, 3) }, { $0.showsDataLabels = true }
        ]
        for (number, change) in changes.enumerated() {
            var deck = try Self.deck()
            let old = try Self.workbook(OPCPackage(data: deck.data()))
            try edit(&deck, change)
            let saved = try reopened(deck).package
            #expect(try Self.workbook(saved) == old, "change \(number)")
            let xml = try text(saved, chartPath)
            #expect(xml.components(separatedBy: "max val=\"77\"").count >= 3, "change \(number)")
            #expect(saved.hasPart("/ppt/charts/style1.xml"))
            #expect(number == 5 || xml.contains("<c:gapWidth val=\"37\"/>"), "change \(number)")
        }
    }

    @Test func aPieBecomesColumnsAndBack() throws {
        for (from, to) in [(ChartKind.pie, ChartKind.columnClustered), (.columnClustered, .pie), (.line, .scatterLines)] {
            let chart = OfficeChart(from, categories: ["A", "B"], series: [ChartSeries(name: "S", values: [1, 2])])
            let element = ChartElement(chart, frame: .inches(x: 1, y: 1, width: 4, height: 3))
            var deck = try Presentation(data: Presentation(slides: [Slide(elements: [.chart(element)])]).data())
            try edit(&deck) { $0.kind = to }
            let result = try reopened(deck).chart
            #expect(result.kind == to)
            #expect(result.series[0].values == [1, 2])
        }
    }

    @Test func copiesHaveWorkbooksOfTheirOwn() throws {
        var deck = try Self.deck()
        let old = try Self.workbook(OPCPackage(data: deck.data()))
        deck.slides[0].elements.append(deck.slides[0].elements[0])
        deck.append(deck.slides[0])
        try edit(&deck, at: 1) { $0.series[0].values[0] = 50 }
        let saved = try OPCPackage(data: deck.data())
        let reopened = try Presentation(data: saved.serialize())
        let charts = reopened.slides.flatMap(\.elements).compactMap { element -> ChartElement? in
            if case .chart(let chart) = element { chart } else { nil }
        }
        #expect(charts.map(\.chart.series[0].values[0]) == [1, 50, 1, 1])
        for chart in charts {
            let path = try #require(chart.source?.workbookPath)
            let value = chart.chart.series[0].values[0]
            #expect(try text(Self.workbook(saved, path), "/xl/worksheets/sheet1.xml").contains("<c r=\"B2\" s=\"7\"><v>\(Int(value))</v>"))
            if value == 1 { #expect(try Self.workbook(saved, path) == old) }
        }
        #expect(charts[0].source?.path != charts[1].source?.path)
    }

    @Test func aChartInAGroupAndOneFromAnotherDeckKeepTheirWorkbooks() throws {
        var deck = try Self.deck()
        let old = try Self.workbook(OPCPackage(data: deck.data()))
        let group = ShapeGroup(frame: .inches(x: 1, y: 1, width: 6, height: 4), elements: deck.slides[0].elements)
        var other = try Presentation(data: Presentation(slides: [Slide(elements: [.group(group)])]).data())
        guard case .group(var copy) = other.slides[0].elements[0], case .chart(var chart) = copy.elements[0] else {
            Issue.record("Expected a group")
            return
        }
        chart.chart.series[1].values[1] = 60
        copy.elements[0] = .chart(chart)
        other.slides[0].elements[0] = .group(copy)
        deck.appendSlides(of: other)
        let saved = try OPCPackage(data: deck.data())
        guard case .group(let result) = try Presentation(data: saved.serialize()).slides[1].elements[0],
              case .chart(let after) = result.elements[0] else { Issue.record("Expected a group"); return }
        #expect(after.chart.series[1].values == [4, 60])
        let book = try Self.workbook(saved, after.source?.workbookPath)
        #expect(try text(book, "/xl/worksheets/sheet1.xml").contains("<c r=\"C3\"><v>60</v>"))
        #expect(book.partData("/xl/worksheets/sheet2.xml") == old.partData("/xl/worksheets/sheet2.xml"))
        #expect(try Self.workbook(saved) == old)
    }

    @Test func categoriesInSeveralLevelsAreRead() throws {
        let levels = """
        <c:multiLvlStrRef><c:f>Sheet1!$A$2:$A$3</c:f><c:multiLvlStrCache><c:ptCount val="2"/><c:lvl><c:pt idx="0"><c:v>Jan</c:v></c:pt>
        <c:pt idx="1"><c:v>Feb</c:v></c:pt></c:lvl><c:lvl><c:pt idx="0"><c:v>2024</c:v></c:pt></c:lvl></c:multiLvlStrCache>
        </c:multiLvlStrRef>
        """
        var deck = try Self.deck { xml in
            xml.replacingOccurrences(
                of: "<c:strRef><c:f>Sheet1!\\$A\\$2:\\$A\\$3.*?</c:strRef>",
                with: NSRegularExpression.escapedTemplate(for: levels), options: .regularExpression
            )
        }
        try edit(&deck) { $0.categories[1] = "Mai" }
        let xml = try text(reopened(deck).package, chartPath)
        #expect(xml.contains("<c:v>Mai</c:v>"))
        #expect(xml.contains("<c:v>2024</c:v>"))
    }
}
