import Foundation
import SwiftXLSX
import Testing

@Suite struct CellChartTests {
    private func xml(_ book: Workbook) throws -> String {
        let package = try OPCPackage(data: book.data())
        let part = try #require(package.partData("/xl/charts/chart1.xml"))
        return String(decoding: part, as: UTF8.self)
    }

    private func rendered(_ book: Workbook) throws -> OfficeChart {
        let pages = try book.pages(ofSheetAt: 0)
        for index in 0..<pages.count {
            for element in try pages.page(at: index).elements {
                // A chart that crosses the end of a page is in a group that cuts it off there.
                var part = element
                if case .group(let group) = element, let content = group.elements.first { part = content }
                if case .chart(let drawing) = part { return drawing.chart }
            }
        }
        throw OfficeError.invalidWorkbook("Chart missing from rendered pages")
    }

    @Test(arguments: ChartKind.allCases)
    func linksAndCachesFollowRenamesAndRecalculation(_ kind: ChartKind) throws {
        let xy = [.scatter, .scatterLines, .bubble].contains(kind)
        var overview = Worksheet(name: "Summary")
        try overview.addChart(kind, from: "Data!A1:C3", title: "Sales", at: "A1")
        let data = Worksheet(name: "Data", rows: [
            ["Item", "Net", "Cost"], [xy ? 2 : "Oslo", 12, 4], [xy ? 7 : "Paris", Cell(formula: "B2*2"), 5]
        ])
        var book = Workbook(sheets: [overview, data])
        book.sheets[1].name = "O'Brien Data"
        book.recalculate()
        #expect(!book.validate().issues.contains { $0.code == "XLSX_EMPTY_CHART" })
        let first = try rendered(book)
        #expect(first.series.count == (kind == .bubble || kind == .pie ? 1 : 2))
        #expect(first.series.first?.values == [12, 24])
        if xy {
            #expect(first.series.first?.xValues == [2, 7])
            if kind == .bubble { #expect(first.series.first?.bubbleSizes == [4, 5]) }
        } else {
            #expect(first.categories == ["Oslo", "Paris"])
        }
        let saved = try xml(book)
        #expect(saved.contains("'O''Brien Data'!$B$2:$B$3"))
        #expect(saved.contains("<c:v>24</c:v>"))
        #expect(!saved.contains("Sheet1!") && !saved.contains("numLit"))
        var again = try Workbook(data: book.data())
        again.sheets[1].name = "New"
        again.sheets[1]["B2"] = 31
        again.recalculate()
        #expect(try rendered(again).series.first?.values == [31, 62])
        let changed = try xml(again)
        #expect(changed.contains("New!$B$2:$B$3") && changed.contains("<c:v>62</c:v>"))
        #expect(!changed.contains("<c:v>24</c:v>"))
    }

    /// The points that charts of a saved workbook store, by the reference they come from.
    private func storedPoints(_ book: Workbook) throws -> [String: [String]] {
        let package = try OPCPackage(data: book.data())
        var result: [String: [String]] = [:]
        for part in package.partPaths where part.hasPrefix("/xl/charts/chart") {
            let xml = String(decoding: try #require(package.partData(part)), as: UTF8.self)
            for series in xml.components(separatedBy: "<c:numRef>").dropFirst() {
                let reference = series.components(separatedBy: "<c:f>")[1].components(separatedBy: "</c:f>")[0]
                result[reference] = series.components(separatedBy: "</c:numRef>")[0].components(separatedBy: "<c:v>").dropFirst().map {
                    $0.components(separatedBy: "</c:v>")[0]
                }
            }
        }
        return result
    }

    @Test func chartsOfCopiedSheetsStoreTheirOwnValues() throws {
        var data = Worksheet(name: "Data", rows: [[10], [20]])
        try data.addChart(.line, from: "A1:A2", at: "D1")
        let base = try Workbook(data: Workbook(sheets: [data]).data())
        var copy = base.sheets[0]
        copy.name = "Second"
        copy["A1"] = 91

        for index in 0...1 {
            var book = base
            book.sheets.insert(copy, at: index)
            #expect(try storedPoints(book) == ["Data!$A$1:$A$2": ["10", "20"], "Second!$A$1:$A$2": ["91", "20"]])
        }
        var renamed = base
        renamed.sheets[0].name = "Old"
        var namesake = base.sheets[0]
        namesake["A1"] = 91
        renamed.sheets.append(namesake)
        #expect(try storedPoints(renamed) == ["Old!$A$1:$A$2": ["10", "20"], "Data!$A$1:$A$2": ["91", "20"]])

        // JSON has no references, but the values of the cells at that time.
        var edited = base
        edited.sheets[0]["A1"] = 91
        let decoded = try JSONDecoder().decode(Workbook.self, from: JSONEncoder().encode(edited))
        guard case .chart(let chart)? = decoded.sheets[0].drawings.first?.content else {
            Issue.record("No chart")
            return
        }
        #expect(chart.series.map(\.values) == [[91, 20]])

        // A new sheet that takes the name of the one behind a chart.
        var overview = Worksheet(name: "Overview")
        try overview.addChart(.line, from: "Data!A1:A2", at: "A1")
        var replaced = try Workbook(data: Workbook(sheets: [overview, Worksheet(name: "Data", rows: [[10], [20]])]).data())
        replaced.sheets[1] = Worksheet(name: "Data", rows: [[5], [6]])
        #expect(try storedPoints(replaced) == ["Data!$A$1:$A$2": ["5", "6"]])
    }

    @Test func aChartFollowsItsReferenceToAnotherSheetOfTheFile() throws {
        var report = Worksheet(name: "Report")
        try report.addChart(.columnClustered, from: "Data!A1:A2", at: "A1")
        let sheets = [report, Worksheet(name: "Data", rows: [[10], [20]]), Worksheet(name: "Forecast", rows: [[50], [60]])]
        let base = try Workbook(data: Workbook(sheets: sheets).data())
        let expected = ["Data!$A$1:$A$2": ["50", "60"]]

        var replaced = base
        var forecast = base.sheets[2]
        forecast.name = "Data"
        replaced.sheets[1] = forecast
        #expect(try storedPoints(replaced) == expected)

        var renamed = base
        renamed.sheets.remove(at: 1)
        renamed.sheets[1].name = "Data"
        #expect(try storedPoints(renamed) == expected)
        #expect(try rendered(renamed).series.map(\.values) == [[50, 60]])

        // Cleared cells leave no points, in the file, on pages and in JSON.
        var cleared = base
        cleared.sheets[1]["A1"] = nil
        cleared.sheets[1]["A2"] = nil
        #expect(try storedPoints(cleared) == ["Data!$A$1:$A$2": []])
        let decoded = try JSONDecoder().decode(Workbook.self, from: JSONEncoder().encode(cleared))
        for book in [cleared, decoded] {
            #expect(try rendered(book).series.allSatisfy { $0.values.allSatisfy { $0 == 0 || $0.isNaN } })
        }
        #expect(try !xml(decoded).contains("<c:v>10</c:v>"))

        // The same for the chart of a copy, and for charts with points in two directions.
        for kind in [ChartKind.line, .scatter, .bubble] {
            var data = Worksheet(name: "Data", rows: [[1, 10, 3], [2, 20, 4]])
            try data.addChart(kind, from: "A1:C2", at: "F1")
            var book = try Workbook(data: Workbook(sheets: [data]).data())
            var copy = book.sheets[0]
            copy.name = "Second"
            copy.cells = [:]
            book.sheets = [copy]
            for book in [book, Workbook(sheets: [copy])] {
                let values = try JSONDecoder().decode(Workbook.self, from: JSONEncoder().encode(book)).sheets[0].drawings.map(\.content)
                guard case .chart(let chart)? = values.first else {
                    Issue.record("No chart")
                    return
                }
                #expect(chart.series.allSatisfy { $0.values.allSatisfy { $0 == 0 } }, "\(kind)")
                #expect(try rendered(book).series.allSatisfy { $0.values.allSatisfy { $0 == 0 || $0.isNaN } }, "\(kind)")
            }
        }
    }

    @Test func picturesAndChartsTakeTheSameKindOfPlace() throws {
        let chart = OfficeChart(.line, categories: ["a"], series: [ChartSeries(name: "s", values: [1])])
        let picture = ImageAsset(data: try PNGCodec.encodeRGBA(width: 1, height: 1, rgba: [1, 2, 3, 255]), formatHint: .png)
        var sheet = Worksheet(name: "S", rows: [["a", 1]])
        try sheet.addChart(chart, at: "C2", altText: "one")
        try sheet.addChart(.line, from: "A1:B1", at: "C2", altText: "two")
        try sheet.addPicture(picture, at: "C2", size: .pt(width: 9, height: 9), altText: "three")
        #expect(sheet.drawings.map(\.altText) == ["one", "two", "three"])
        #expect(try sheet.drawings.allSatisfy { $0.from == (try CellAddress("C2")) } && sheet.drawings[0].size == sheet.drawings[1].size)
        #expect(throws: OfficeError.self) { try sheet.addPicture(picture, at: "A0", size: .pt(width: 9, height: 9)) }
    }

    @Test func separateColumns() throws {
        let rows: [[Cell]] = [["Month", "Sold", "Cost", "Profit"], ["Jan", 9, 4, 5], ["Feb", 8, 1, 7]]
        for (source, inRows) in [("'A, B'!A1:A3, 'A, B'!D1:D3", false), ("'A, B'!A1:C1,'A, B'!A4:C4", true)] {
            let cells = inRows ? (0..<4).map { column in rows.map { $0[column] } } : rows
            var sheet = Worksheet(name: "A, B", rows: cells)
            try sheet.addChart(.columnClustered, from: source, at: "F2", seriesInRows: inRows)
            let chart = try rendered(Workbook(sheets: [sheet]))
            #expect(chart.categories == ["Jan", "Feb"])
            #expect(chart.series.map(\.name) == ["Profit"] && chart.series.map(\.values) == [[5, 7]])
        }
        var sheet = Worksheet(name: "S", rows: rows)
        for source in ["A1:A3,D1:D2", "S!A1:A3,T!D1:D3", "A1:A3,", "A1:A3,x"] {
            #expect(throws: OfficeError.self) { try sheet.addChart(.line, from: source, at: "F2") }
        }
    }

    @Test func rowsSingleSeriesAndTableHeaders() throws {
        var sheet = Worksheet(name: "Data", rows: [["City", "Net"], ["Paris", 2], ["Rome", 3]],
                           tables: [.init(name: "Sales", sheetName: "Data", range: try CellRange("A1:B3"), columnNames: ["City", "Net"])])
        try sheet.addChart(.columnClustered, from: CellRange("A1:B3"), at: CellAddress("C1"))
        var book = Workbook(sheets: [sheet])
        book.sheets[0]["B1"] = "2026"
        #expect(try rendered(book).series.first?.name == "2026")
        book.sheets[0]["B1"] = "Gross"
        book.sheets[0].name = "Results"
        let saved = try xml(book)
        #expect(saved.contains("Results!$B$1") && saved.contains("<c:v>Gross</c:v>"))
        var restored = try Workbook(data: book.data())
        restored.sheets[0].tables[0].columnNames[1] = "Margin"
        #expect(try xml(restored).contains("<c:v>Margin</c:v>"))
        #expect(try rendered(restored).series.first?.name == "Margin")

        var rows = Worksheet(name: "Rows", rows: [["Year", "Jan", "Feb"], ["Net", 5, 7], ["Tax", 2, 3]])
        try rows.addChart(.line, from: "A1:C3", at: "E2", seriesInRows: true)
        let transposed = Workbook(sheets: [rows])
        let chart = try rendered(transposed)
        #expect(chart.categories == ["Jan", "Feb"])
        #expect(chart.series.map(\.name) == ["Net", "Tax"])
        #expect(chart.series.map(\.values) == [[5, 7], [2, 3]])
        #expect(try xml(transposed).contains("Rows!$B$2:$C$2"))
    }

    @Test("The value axis has the number format of its cells, unless the chart or the file has another")
    func numberFormatOfTheAxis() throws {
        var sheet = Worksheet(name: "Data", rows: [["Month", "Sales"], ["May", 1_200], ["June", 5_000]])
        for address in ["B2", "B3"] { sheet[address]?.style.numberFormat = "#,##0" }
        try sheet.addChart(.columnClustered, from: "A1:B3", at: "D1")
        let book = Workbook(sheets: [sheet])
        #expect(try rendered(book).numberFormat == "#,##0")
        let saved = try xml(book)
        #expect(saved.contains("<c:formatCode>#,##0</c:formatCode>"))
        #expect(saved.contains("<c:numFmt formatCode=\"General\" sourceLinked=\"1\"/>") && !saved.contains("sourceLinked=\"0\""))
        #expect(try rendered(Workbook(data: book.data())).numberFormat == "#,##0")

        guard case .chart(var chart) = sheet.drawings[0].content else { Issue.record("No chart"); return }
        chart.numberFormat = "0.0"
        sheet.drawings[0].content = .chart(chart)
        let own = Workbook(sheets: [sheet])
        #expect(try xml(own).contains("<c:numFmt formatCode=\"0.0\" sourceLinked=\"0\"/>"))
        #expect(try rendered(Workbook(data: own.data())).numberFormat == "0.0")
    }

    @Test func plainNumbersBlanksAndHiddenRows() throws {
        var sheet = Worksheet(name: "Data", rows: [[1], [2], [], ["9"], [4]])
        sheet.hiddenRows = [2]
        sheet["A5"]?.style.numberFormat = "@"
        try sheet.addChart(.line, from: "A1:A5", at: "B1")
        let book = Workbook(sheets: [sheet])
        let saved = try xml(book)
        #expect(saved.contains("Data!$A$1:$A$5") && !saved.contains("<c:cat>"))
        #expect(saved.contains("<c:plotVisOnly val=\"1\"") && saved.contains("<c:dispBlanksAs val=\"gap\""))
        #expect(saved.contains("<c:ptCount val=\"5\"") && !saved.contains("<c:pt idx=\"2\""))
        #expect(saved.contains("<c:pt idx=\"3\"><c:v>0</c:v>"))
        #expect(try rendered(book).series.first?.values == [1, 0, 0, 4])
        #expect(try rendered(Workbook(data: book.data())).series.first?.values == [1, 0, 0, 4])
    }

    @Test func aBlankBreaksTheLineButZeroDoesNot() throws {
        var page = Worksheet(name: "Plot")
        try page.addChart(.line, from: "Data!A1:A3", at: "A1")
        var book = Workbook(sheets: [page, Worksheet(name: "Data", rows: [[4], [], [3]])])
        func segments(_ book: Workbook) throws -> Int {
            let svg = String(decoding: try book.page(at: 0).export(.svg), as: UTF8.self)
            return svg.components(separatedBy: "stroke-width=\"2.25\"").count - 1
        }
        let blank = try segments(book)
        book.sheets[1]["A2"] = 0
        #expect(try segments(book) == blank + 2)
    }

    @Test func aNumericFirstColumnRemainsASeriesUnlessTheCornerIsBlank() throws {
        var sheet = Worksheet(name: "Data", rows: [["Year", "Cost"], [2024, 4], [2025, 7]])
        try sheet.addChart(.line, from: CellRange("A1:B3"), at: "D1")
        var book = Workbook(sheets: [sheet])
        #expect(try rendered(book).series.map(\.values) == [[2024, 2025], [4, 7]])
        book.sheets[0]["A1"] = nil
        #expect(try rendered(book).series.map(\.values) == [[4, 7]])
        #expect(try rendered(book).categories == ["2024", "2025"])
        let copy = try JSONDecoder().decode(Workbook.self, from: JSONEncoder().encode(book))
        #expect(try xml(copy).contains("Data!$A$2:$A$3"))
    }

    @Test func dateCategoriesUseTheWorkbookEpoch() throws {
        var sheet = Worksheet(name: "Data", rows: [["Date", "Sales"], [Cell(.date(Date(timeIntervalSince1970: 0))), 7],
                                                    [Cell(.date(Date(timeIntervalSince1970: 86400))), 8]])
        try sheet.addChart(.line, from: "A1:B3", at: "D1")
        let book = Workbook(sheets: [sheet], uses1904DateSystem: true)
        let saved = try xml(book)
        #expect(saved.contains("<c:date1904 val=\"1\"") && saved.contains("<c:cat><c:numRef>"))
        #expect(saved.contains("<c:v>24107</c:v>") && saved.contains("<c:v>24108</c:v>"))
        // An axis of dates needs the days themselves to draw them.
        #expect(try rendered(book).categories == ["24107", "24108"])
    }

    @Test func rejectInvalidRangesAndReportMissingSheets() throws {
        var sheet = Worksheet(name: "Page")
        #expect(throws: OfficeError.self) { try sheet.addChart(.line, from: "C2:A1", at: "A1") }
        #expect(throws: OfficeError.self) { try sheet.addChart(.bubble, from: "A1:B2", at: "A1") }
        #expect(throws: OfficeError.self) { try sheet.addChart(.line, from: "A1:XFD1048576", at: "A1") }
        try sheet.addChart(.line, from: "Missing!A1:A2", at: "A1")
        let book = Workbook(sheets: [sheet])
        #expect(book.validate().issues.contains { $0.code == "XLSX_MISSING_SHEET_REFERENCE" })
        for work in [{ _ = try book.data() }, { _ = try book.pages() }] {
            let error = officeError(of: work)
            #expect(error?.description.contains("the sheet 'Missing', which does not exist") == true)
        }
    }
}
