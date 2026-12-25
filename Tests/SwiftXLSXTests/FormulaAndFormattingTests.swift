import Foundation
import Testing
@testable import SwiftXLSX

@Suite("Excel Formula Engine (160+ Functions), Dynamic Arrays, Custom Formats & Workbook Richness")
struct FormulaAndFormattingTests {
    private static let onePixelPNG = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    )!

    /// Results of Excel for Mac 16.
    @Test func subtotalsReadTextsAndPairsHaveOneError() throws {
        var book = Workbook(sheets: [Worksheet(name: "S", rows: [
            [10, -1000, 45000, Cell(formula: "SUBTOTAL(9,A1:A5)")],
            [Cell(formula: "IF(1=1,5,\"SUBTOTAL(\")"), 300, 45100, Cell(formula: "XIRR(B1:B3,C1:C2)")],
            [Cell(formula: "SUBTOTAL(9,A1)"), 900, 45300, Cell(formula: "XNPV(0.1,B1:B3,C1:C2)")],
            [Cell(formula: "LEN(\"AGGREGATE(9\")")], [7]
        ])])
        book.recalculate()
        #expect(book.sheets[0]["D1"]?.value == .number(33))
        #expect(book.sheets[0]["D2"]?.value == .error(.num) && book.sheets[0]["D3"]?.value == .error(.num))
    }

    @Test func uniqueKeepsEachKindOfErrorAndBlankCells() throws {
        // Excel counts 4: #N/A, #DIV/0!, the empty cell and the text.
        var book = Workbook(sheets: [Worksheet(name: "S", rows: [
            [Cell(formula: "NA()"), Cell(formula: "ROWS(UNIQUE(A1:A5))")], [Cell(formula: "1/0")], [], [Cell(formula: "NA()")], ["x"]
        ])])
        book.recalculate()
        #expect(book.sheets[0]["B1"]?.value == .number(4))
    }

    @Test func replacingTextLeavesResultsOfFormulasAlone() throws {
        var book = Workbook(sheets: [Worksheet(name: "S", rows: [["name", Cell(formula: "\"name\"&1")]])])
        book.recalculate()
        #expect(book.replaceText("name", with: "title") == 1)
        #expect(book.sheets[0]["A1"]?.value == .text("title"))
        #expect(book.sheets[0]["B1"]?.value == .text("name1"))
    }

    @Test func dynamicArraysXlookupFilterUniqueSortAndSpillCollisions() throws {
        var sheet = Worksheet(name: "Sales")
        let rows: [[Cell]] = [
            ["Region", "Rep", "Revenue"],
            ["APAC", "Sato", 400],
            ["EMEA", "Meyer", 250],
            ["APAC", "Tanaka", 600],
            ["AMER", "Smith", 500],
            ["EMEA", "Dubois", 350]
        ]
        for (rIdx, row) in rows.enumerated() {
            for (cIdx, cell) in row.enumerated() {
                sheet[rIdx + 1, cIdx + 1] = cell
            }
        }

        // XLOOKUP exact & fallback
        try sheet.set(Cell(.blank, formula: "XLOOKUP(\"Tanaka\", B2:B6, C2:C6, 0)"), at: "E1")
        try sheet.set(Cell(.blank, formula: "XLOOKUP(\"Nobody\", B2:B6, C2:C6, \"Missing\")"), at: "E2")

        // UNIQUE + SORT dynamic spill + spilled range `#` operator
        try sheet.set(Cell(.blank, formula: "SORT(UNIQUE(A2:A6))"), at: "G1")
        try sheet.set(Cell(.blank, formula: "COUNTA(G1#)"), at: "H1")

        // FILTER dynamic spill
        try sheet.set(Cell(.blank, formula: "FILTER(C2:C6, A2:A6=\"APAC\")"), at: "J1")
        try sheet.set(Cell(.blank, formula: "SUM(J1#)"), at: "K1")

        // SEQUENCE spill collision -> #SPILL!
        try sheet.set(Cell(.blank, formula: "SEQUENCE(3, 1, 10, 5)"), at: "M1")
        try sheet.set("Blocker", at: "M2")

        var wb = Workbook(sheets: [sheet])
        wb.recalculate()

        let evaluated = wb.sheets[0]
        #expect(try evaluated.cell(at: "E1")?.value == .number(600))
        #expect(try evaluated.cell(at: "E2")?.value == .text("Missing"))
        #expect(try evaluated.cell(at: "G1")?.value == .text("AMER"))
        #expect(try evaluated.cell(at: "G2")?.value == .text("APAC"))
        #expect(try evaluated.cell(at: "G3")?.value == .text("EMEA"))
        #expect(try evaluated.cell(at: "H1")?.value == .number(3))
        #expect(try evaluated.cell(at: "J1")?.value == .number(400))
        #expect(try evaluated.cell(at: "J2")?.value == .number(600))
        #expect(try evaluated.cell(at: "K1")?.value == .number(1000))
        #expect(try evaluated.cell(at: "M1")?.value == .error(.spill))

        // Clear blocker and re-evaluate
        try wb.sheets[0].set(nil, at: "M2")
        wb.recalculate()
        #expect(try wb.sheets[0].cell(at: "M1")?.value == .number(10))
        #expect(try wb.sheets[0].cell(at: "M2")?.value == .number(15))
        #expect(try wb.sheets[0].cell(at: "M3")?.value == .number(20))
    }

    @Test func letLambdaHigherOrderFinancialDateStatisticalAndTextFunctions() throws {
        var sheet = Worksheet(name: "Engine")
        try sheet.set(10, at: "A1")
        try sheet.set(20, at: "A2")
        try sheet.set(30, at: "A3")
        try sheet.set(40, at: "A4")

        let cases: [(String, String, (CellValue) -> Bool)] = [
            ("B1", "LET(x, 5, y, x*3, y+7)", { $0 == .number(22) }),
            ("B2", "LAMBDA(a, b, a^2 + b^2)(3, 4)", { $0 == .number(25) }),
            ("B3", "SUM(MAP(A1:A4, LAMBDA(v, v*2)))", { $0 == .number(200) }),
            ("B4", "REDUCE(0, A1:A4, LAMBDA(acc, v, acc + v))", { $0 == .number(100) }),
            ("B5", "INDEX(SCAN(0, A1:A4, LAMBDA(a, b, a+b)), 3)", { $0 == .number(60) }),
            ("B6", "SUM(BYROW(SEQUENCE(2, 3, 1, 1), LAMBDA(r, SUM(r))))", { $0 == .number(21) }),
            ("B7", "SUM(MAKEARRAY(2, 2, LAMBDA(r, c, r*10 + c)))", { $0 == .number(66) }),
            ("B8", "SUMIFS(A1:A4, A1:A4, \">=20\", A1:A4, \"<=30\")", { $0 == .number(50) }),
            ("B9", "MEDIAN(A1:A4)", { $0 == .number(25) }),
            ("B10", "ROUND(PMT(0.06/12, 360, -300000), 2)", {
                if case .number(let v) = $0 { return abs(v - 1798.65) < 0.02 }
                return false
            }),
            ("B11", "ROUND(NPV(0.1, -100, 60, 60), 4)", {
                if case .number(let v) = $0 { return abs(v - 3.7566) < 0.01 }
                return false
            }),
            ("B12", "TEXTJOIN(\"-\", TRUE, \"Swift\", \"\", \"Office\", \"6\")", { $0 == .text("Swift-Office-6") }),
            ("B13", "TEXTBEFORE(\"report_2026_final.xlsx\", \"_\", 2)", { $0 == .text("report_2026") }),
            ("B14", "TEXTAFTER(\"report_2026_final.xlsx\", \"_\")", { $0 == .text("2026_final.xlsx") }),
            ("B15", "NETWORKDAYS(DATE(2026,12,7), DATE(2026,12,11))", { $0 == .number(5) }),
            ("B16", "IFS(A1>50, \"High\", A2=20, \"Exact\", TRUE, \"Other\")", { $0 == .text("Exact") }),
            ("B17", "SWITCH(2, 1, \"One\", 2, \"Two\", \"Other\")", { $0 == .text("Two") }),
            ("B18", "TEXT(1234.5, \"$#,##0.00\")", { $0 == .text("$1,234.50") })
        ]

        for (ref, formula, _) in cases {
            try sheet.set(Cell(.blank, formula: formula), at: ref)
        }

        var wb = Workbook(sheets: [sheet])
        wb.recalculate()

        for (ref, formula, predicate) in cases {
            let val = try #require(wb.sheets[0].cell(at: ref)?.value)
            #expect(predicate(val), "Formula \(formula) at \(ref) produced \(val)")
        }
    }

    @Test func threeDSheetRangesStructuredTablesDefinedNamesAndIterativeSolver() throws {
        var jan = Worksheet(name: "Jan")
        try jan.set(100, at: "B2")
        var feb = Worksheet(name: "Feb")
        try feb.set(150, at: "B2")
        var mar = Worksheet(name: "Mar")
        try mar.set(250, at: "B2")

        var summary = Worksheet(name: "Summary")
        try summary.set("Product", at: "A1")
        try summary.set("Amount", at: "B1")
        try summary.set("Alpha", at: "A2")
        try summary.set(80, at: "B2")
        try summary.set("Beta", at: "A3")
        try summary.set(120, at: "B3")

        summary.tables = [
            SpreadsheetTable(
                name: "Deals",
                sheetName: "Summary",
                range: try CellRange("A1:B3"),
                columnNames: ["Product", "Amount"]
            )
        ]

        // 3D reference + Structured table reference + Defined Name
        try summary.set(Cell(.blank, formula: "SUM(Jan:Mar!B2)"), at: "D1")
        try summary.set(Cell(.blank, formula: "SUM(Deals[Amount]) * TaxMult"), at: "D2")

        var wb = Workbook(
            sheets: [jan, feb, mar, summary],
            definedNames: ["TaxMult": "1.1"]
        )
        wb.recalculate()

        #expect(try wb.sheets[3].cell(at: "D1")?.value == .number(500))
        if case .number(let taxed)? = try wb.sheets[3].cell(at: "D2")?.value {
            #expect(abs(taxed - 220.0) < 1e-9)
        } else {
            Issue.record("Expected numeric structured table result")
        }

        // Circular reference detection vs Gauss-Seidel iterative convergence: x = 0.5 * x + 10 -> x = 20
        var circSheet = Worksheet(name: "Iterative")
        try circSheet.set(Cell(.number(0), formula: "0.5 * A1 + 10"), at: "A1")
        var circWB = Workbook(sheets: [circSheet])
        circWB.recalculate()
        // Without iterative calculation enabled, circular reference flags error
        if case .error = try circWB.sheets[0].cell(at: "A1")?.value {
            // expected circular error
        } else {
            Issue.record("Expected circular reference error when iterative calculation is off")
        }

        circWB.recalculate(options: FormulaEvaluationOptions(
            iterativeCalculation: IterativeCalculationOptions(maxIterations: 100, maxChange: 1e-6)
        ))
        if case .number(let converged)? = try circWB.sheets[0].cell(at: "A1")?.value {
            #expect(abs(converged - 20.0) < 1e-3)
        } else {
            Issue.record("Expected iterative convergence to 20.0")
        }
    }

    @Test func ecma376CustomNumberDateWarekiAndDBNumFormatting() {
        // 1. 4-section format with negative parentheses, zero label, and text template
        let fourSec = "$#,##0.00;[Red]($#,##0.00);\"Nil\";\"Note: \"@"
        #expect(SpreadsheetFormat.formatValue(.number(1234.5), formatCode: fourSec).text == "$1,234.50")
        let neg = SpreadsheetFormat.formatValue(.number(-42.1), formatCode: fourSec)
        #expect(neg.text == "($42.10)")
        #expect(neg.colorHex == "FF0000")
        #expect(SpreadsheetFormat.formatValue(.number(0), formatCode: fourSec).text == "Nil")
        #expect(SpreadsheetFormat.formatValue(.text("OK"), formatCode: fourSec).text == "Note: OK")

        // 2. Conditional thresholds & scaling commas
        let scaled = "[>=1000000]0.0,,\"M\";[>=1000]0.0,\"K\";0"
        #expect(SpreadsheetFormat.formatValue(.number(2_500_000), formatCode: scaled).text == "2.5M")
        #expect(SpreadsheetFormat.formatValue(.number(18_400), formatCode: scaled).text == "18.4K")
        #expect(SpreadsheetFormat.formatValue(.number(45), formatCode: scaled).text == "45")

        // 3. Fractions (Stern-Brocot continued fractions) & elapsed durations
        #expect(SpreadsheetFormat.formatValue(.number(3.25), formatCode: "# ?/?").text == "3 1/4")
        #expect(SpreadsheetFormat.formatValue(.number(1.5), formatCode: "[h]:mm:ss").text == "36:00:00")

        // 4. Japanese Wareki / Gengo including Reiwa Gannen (2019-05-01) and Reiwa 8 (2026-12-13)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let reiwaStart = cal.date(from: DateComponents(year: 2019, month: 5, day: 1))!
        let reiwaStartSerial = SpreadsheetFormat.serial(reiwaStart, epoch1904: false)
        let wareki1 = SpreadsheetFormat.formatValue(
            .number(reiwaStartSerial),
            formatCode: "[$-411]ggge\"年\"m\"月\"d\"日\""
        ).text
        #expect(wareki1 == "令和元年5月1日" || wareki1 == "令和1年5月1日")

        let reiwa8 = cal.date(from: DateComponents(year: 2026, month: 12, day: 13))!
        let reiwa8Serial = SpreadsheetFormat.serial(reiwa8, epoch1904: false)
        #expect(
            SpreadsheetFormat.formatValue(.number(reiwa8Serial), formatCode: "[$-411]ggge\"年\"m\"月\"d\"日\"").text
            == "令和8年12月13日"
        )

        // 5. DBNum1 (Kanji), DBNum2 (Daiji), DBNum3 (Full-width)
        let db1Positional = SpreadsheetFormat.formatValue(.number(123), formatCode: "[DBNum1]General").text
        #expect(db1Positional == "百二十三")
        let db1Digits = SpreadsheetFormat.formatValue(.number(123), formatCode: "[DBNum1]0").text
        #expect(db1Digits == "一二三")
        let db2Positional = SpreadsheetFormat.formatValue(.number(123), formatCode: "[DBNum2]General").text
        #expect(db2Positional == "壱百弐拾参")
        let db3 = SpreadsheetFormat.formatValue(.number(2026), formatCode: "[DBNum3]0").text
        #expect(db3 == "２０２６")
    }

    @Test func workbookRichFeaturesDrawingsChartsRoundTripAndBenchmark() throws {
        var sheet = Worksheet(name: "Dashboard")
        sheet.tabColor = "1F4E79"
        sheet.columnWidths = [1: 14, 2: 18]
        sheet.freezePane = WorksheetFreezePane(frozenRows: 1, frozenColumns: 1)
        sheet.autoFilterRange = try CellRange("A1:C5")

        let headerStyle = CellStyle(
            fontName: "Calibri",
            fontSize: 12,
            fontColor: "FFFFFF",
            backgroundColor: "1F4E79",
            isBold: true,
            alignment: .center,
            verticalAlignment: .center,
            borders: .all(.medium, color: "000000")
        )
        try sheet.set(Cell(.text("Metric"), style: headerStyle), at: "A1")
        try sheet.set(Cell(.text("Value"), style: headerStyle), at: "B1")
        try sheet.set(
            Cell(
                .number(12500.75),
                style: CellStyle(
                    verticalAlignment: .bottom,
                    indent: 1,
                    borders: .all(.thin, color: "D9D9D9"),
                    numberFormat: "$#,##0.00;[Red]($#,##0.00)"
                ),
                hyperlink: "https://swift.org"
            ),
            at: "B2"
        )
        try sheet.set("ARR", at: "A2")
        sheet.comments[try CellAddress("B2")] = CellComment(author: "CFO", text: "Audited Q4 figure")

        sheet.addPicture(
            ImageAsset(data: Self.onePixelPNG),
            at: try CellAddress("D2"),
            size: .pt(width: 48, height: 48),
            name: "Logo",
            altText: "Company Logo"
        )
        sheet.addChart(
            OfficeChart(
                .columnClustered,
                title: "Quarterly ARR",
                categories: ["Q1", "Q2", "Q3", "Q4"],
                series: [ChartSeries(name: "ARR", values: [10, 14, 19, 25])]
            ),
            at: try CellAddress("D5"),
            size: .pt(width: 320, height: 200),
            altText: "ARR Chart"
        )

        let wb = Workbook(sheets: [sheet], definedNames: ["TargetARR": "Dashboard!$B$2"])
        #expect(!wb.validate().hasErrors)

        let bytes = try wb.data()
        let reread = try Workbook(data: bytes)
        let s = reread.sheets[0]
        #expect(s.tabColor == "1F4E79")
        #expect(s.freezePane == WorksheetFreezePane(frozenRows: 1, frozenColumns: 1))
        let expectedFilter = try CellRange("A1:C5")
        let b2Address = try CellAddress("B2")
        #expect(s.autoFilterRange == expectedFilter)
        #expect(try s.cell(at: "B2")?.hyperlink == "https://swift.org")
        #expect(s.comments[b2Address]?.text.contains("Audited Q4 figure") == true)
        #expect(s.drawings.count == 2)
        #expect(reread.definedNames["TargetARR"] == "Dashboard!$B$2")

        let layout = try reread.pages()
        let pages = try (0..<layout.count).map { try layout.page(at: $0) }
        #expect(!pages.isEmpty)
        let svg = try pages.map { String(decoding: try $0.export(.svg), as: UTF8.self) }.joined()
        #expect(svg.contains("Quarterly ARR"))
        #expect(svg.contains("$12,500.75"))

        // 1,501 chained and aggregate formula cells
        var benchSheet = Worksheet(name: "Bench")
        for r in 1...500 {
            benchSheet[r, 1] = Cell(.number(Double(r)))
            benchSheet[r, 2] = Cell(.blank, formula: "A\(r)*1.15 + 5")
            benchSheet[r, 3] = Cell(.blank, formula: "ROUND(B\(r)/3, 2)")
            benchSheet[r, 4] = Cell(.blank, formula: "IF(C\(r)>50, \"HIGH\", \"LOW\")")
        }
        try benchSheet.set(Cell(.blank, formula: "SUM(B1:B500)"), at: "F1")
        var benchWB = Workbook(sheets: [benchSheet])
        benchWB.recalculate()
        if case .number(let total)? = try benchWB.sheets[0].cell(at: "F1")?.value {
            // sum_{r=1..500} (1.15*r + 5) = 1.15 * 125250 + 2500 = 146537.5
            #expect(abs(total - 146_537.5) < 0.01)
        } else {
            Issue.record("Benchmark SUM failed")
        }
    }
}
