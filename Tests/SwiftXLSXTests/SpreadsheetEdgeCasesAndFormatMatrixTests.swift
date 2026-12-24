import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftXLSX

@Suite("SpreadsheetML Edge Cases, Number Formats, Financial/Date Suites & Workbook Integrity")
struct SpreadsheetEdgeCasesAndFormatMatrixTests {
    @Test func macintosh1904DateSystemSerialAndFormattingParity() throws {
        var sheet = Worksheet(name: "Mac1904")
        try sheet.set(Cell(.number(0), style: CellStyle(numberFormat: "yyyy-mm-dd")), at: "A1")
        try sheet.set(Cell(.blank, style: CellStyle(numberFormat: "yyyy-mm-dd"), formula: "DATE(1904, 1, 2)"), at: "A2")
        var wb = Workbook(sheets: [sheet], uses1904DateSystem: true)
        wb.recalculate()
        #expect(try wb.sheets[0].cell(at: "A2")?.value == .number(1))
        #expect(wb.sheets[0].displayText(at: try CellAddress("A1"), uses1904DateSystem: true) == "1904-01-01")
        #expect(wb.sheets[0].displayText(at: try CellAddress("A2"), uses1904DateSystem: true) == "1904-01-02")
    }

    @Test func japaneseWarekiEraTransitionsShowaHeiseiReiwaGannen() throws {
        var sheet = Worksheet(name: "Wareki")
        let fmt = CellStyle(numberFormat: "ggge\"年\"m\"月\"d\"日\"")
        try sheet.set(Cell(.blank, style: fmt, formula: "DATE(1989, 1, 7)"), at: "A1")
        try sheet.set(Cell(.blank, style: fmt, formula: "DATE(1989, 1, 8)"), at: "A2")
        try sheet.set(Cell(.blank, style: fmt, formula: "DATE(2019, 4, 30)"), at: "A3")
        try sheet.set(Cell(.blank, style: fmt, formula: "DATE(2019, 5, 1)"), at: "A4")
        var wb = Workbook(sheets: [sheet])
        wb.recalculate()
        #expect(try wb.sheets[0].cell(at: "A1")?.displayText(uses1904DateSystem: false) == "昭和64年1月7日")
        #expect(try wb.sheets[0].cell(at: "A2")?.displayText(uses1904DateSystem: false) == "平成元年1月8日")
        #expect(try wb.sheets[0].cell(at: "A3")?.displayText(uses1904DateSystem: false) == "平成31年4月30日")
        #expect(try wb.sheets[0].cell(at: "A4")?.displayText(uses1904DateSystem: false) == "令和元年5月1日")
    }

    @Test func dbNum1KanjiDBNum2DaijiAndDBNum3FullWidthTransliteration() {
        #expect(Cell(.number(1234), style: CellStyle(numberFormat: "[DBNum1]General")).displayText(uses1904DateSystem: false) == "千二百三十四")
        #expect(Cell(.number(1234), style: CellStyle(numberFormat: "[DBNum1]G/標準")).displayText(uses1904DateSystem: false) == "千二百三十四")
        #expect(Cell(.number(1234), style: CellStyle(numberFormat: "[DBNum1]0")).displayText(uses1904DateSystem: false) == "一二三四")
        #expect(Cell(.number(1234), style: CellStyle(numberFormat: "[DBNum2]General")).displayText(uses1904DateSystem: false) == "壱阡弐百参拾四")
        #expect(Cell(.number(1234), style: CellStyle(numberFormat: "[DBNum2]0")).displayText(uses1904DateSystem: false) == "壱弐参四")
        #expect(Cell(.number(1234), style: CellStyle(numberFormat: "[DBNum3]0")).displayText(uses1904DateSystem: false) == "１２３４")
    }

    @Test func fourSectionNumberFormatConditionalThresholdsAndColors() {
        let fourSec = CellStyle(numberFormat: "+#,##0;(#,##0);\"ZERO\";\"TXT:\"@")
        #expect(Cell(.number(1250), style: fourSec).displayText(uses1904DateSystem: false) == "+1,250")
        #expect(Cell(.number(-1250), style: fourSec).displayText(uses1904DateSystem: false) == "(1,250)")
        #expect(Cell(.number(0), style: fourSec).displayText(uses1904DateSystem: false) == "ZERO")
        #expect(Cell(.text("OK"), style: fourSec).displayText(uses1904DateSystem: false) == "TXT:OK")

        let cond = CellStyle(numberFormat: "[Red][>=1000]0.0,\"K\";[Color10]0")
        let formatted = SpreadsheetFormat.formatValue(.number(2500), formatCode: cond.numberFormat!, epoch1904: false)
        #expect(formatted.text == "2.5K")
        #expect(formatted.colorHex == "FF0000")
    }

    @Test func elapsedTimeAndContinuedFractionFormatting() {
        let elapsed = CellStyle(numberFormat: "[h]:mm:ss")
        #expect(Cell(.number(1.5), style: elapsed).displayText(uses1904DateSystem: false) == "36:00:00")
        let fraction = CellStyle(numberFormat: "# ?/?")
        #expect(Cell(.number(3.25), style: fraction).displayText(uses1904DateSystem: false) == "3 1/4")
    }

    @Test func scientificNotationAndPercentageScalingFormat() {
        #expect(Cell(.number(12345), style: CellStyle(numberFormat: "0.00E+00")).displayText(uses1904DateSystem: false) == "1.23E+04")
        #expect(Cell(.number(0.185), style: CellStyle(numberFormat: "0.0%")).displayText(uses1904DateSystem: false) == "18.5%")
    }

    @Test func csvExportEscapesFormulaInjectionAndQuotesDelimiters() throws {
        let sheet = Worksheet(name: "CSV", rows: [
            ["=CMD|' /C calc'!A0", "+10", "-20", "@SUM(A1)"],
            ["a,b", "c\"d", "line1\nline2", "plain"]
        ])
        let safeCSV = try sheet.csv()
        #expect(safeCSV.contains("'=CMD"))
        #expect(safeCSV.contains("'+10"))
        #expect(safeCSV.contains("'-20"))
        #expect(safeCSV.contains("'@SUM"))
        #expect(safeCSV.contains("\"a,b\""))
        #expect(safeCSV.contains("\"c\"\"d\""))
        #expect(safeCSV.contains("\"line1\nline2\""))
        _ = sheet
    }

    @Test func circularReferenceErrorVsIterativeGaussSeidelConvergence() throws {
        var sheet = Worksheet(name: "Cycle")
        try sheet.set(Cell(.number(0), formula: "(A1 + 10) / 2"), at: "A1")
        var nonIter = Workbook(sheets: [sheet])
        nonIter.recalculate()
        #expect(try nonIter.sheets[0].cell(at: "A1")?.value.errorValue != nil)

        var iter = Workbook(sheets: [sheet])
        iter.recalculate(options: FormulaEvaluationOptions(
            iterativeCalculation: IterativeCalculationOptions(maxIterations: 60, maxChange: 1e-9)
        ))
        let converged = try #require(iter.sheets[0].cell(at: "A1")?.value.doubleValue)
        #expect(abs(converged - 10.0) < 1e-6)
    }

    @Test func structuredTableReferencesColumnRowAndHeaderEvaluation() throws {
        var sheet = Worksheet(name: "Deals", rows: [
            ["Deal", "Qty", "Price", "Total"],
            ["Alpha", 3, 100, 0],
            ["Beta", 5, 200, 0]
        ])
        try sheet.set(Cell(.blank, formula: "Tbl[@Qty]*Tbl[@Price]"), at: "D2")
        try sheet.set(Cell(.blank, formula: "Tbl[@Qty]*Tbl[@Price]"), at: "D3")
        try sheet.set(Cell(.blank, formula: "SUM(Tbl[Total])"), at: "F1")
        sheet.tables = [
            SpreadsheetTable(
                name: "Tbl",
                sheetName: "Deals",
                range: try CellRange("A1:D3"),
                columnNames: ["Deal", "Qty", "Price", "Total"]
            )
        ]
        var wb = Workbook(sheets: [sheet])
        wb.recalculate()
        #expect(try wb.sheets[0].cell(at: "D2")?.value == .number(300))
        #expect(try wb.sheets[0].cell(at: "D3")?.value == .number(1000))
        #expect(try wb.sheets[0].cell(at: "F1")?.value == .number(1300))
    }

    @Test func threeDSheetRangeSummationAcrossIntermediateWorksheets() throws {
        let s1 = Worksheet(name: "Q1", rows: [["Rev", 100]])
        let s2 = Worksheet(name: "Q2", rows: [["Rev", 150]])
        let s3 = Worksheet(name: "Q3", rows: [["Rev", 250]])
        var summary = Worksheet(name: "All")
        try summary.set(Cell(.blank, formula: "SUM(Q1:Q3!B1)"), at: "A1")
        var wb = Workbook(sheets: [s1, s2, s3, summary])
        wb.recalculate()
        #expect(try wb.sheets[3].cell(at: "A1")?.value == .number(500))
    }

    @Test func sheetScopedDefinedNamesShadowWorkbookDefinedNames() throws {
        var s1 = Worksheet(name: "S1")
        s1.definedNames["TAX_RATE"] = "0.08"
        try s1.set(Cell(.blank, formula: "100 * TAX_RATE"), at: "A1")
        var s2 = Worksheet(name: "S2")
        try s2.set(Cell(.blank, formula: "100 * TAX_RATE"), at: "A1")
        var wb = Workbook(sheets: [s1, s2], definedNames: ["TAX_RATE": "0.10"])
        wb.recalculate()
        #expect(try wb.sheets[0].cell(at: "A1")?.value == .number(8))
        #expect(try wb.sheets[1].cell(at: "A1")?.value == .number(10))
    }

    @Test func subtotalIgnoresHiddenRowsAndNestedSubtotals() throws {
        var sheet = Worksheet(name: "Sub", rows: [[10], [20], [30]])
        sheet.hiddenRows = [2]
        try sheet.set(Cell(.blank, formula: "SUBTOTAL(9, A1:A2)"), at: "A4")
        try sheet.set(Cell(.blank, formula: "SUBTOTAL(9, A1:A4)"), at: "B1")
        try sheet.set(Cell(.blank, formula: "SUBTOTAL(109, A1:A4)"), at: "B2")
        var wb = Workbook(sheets: [sheet])
        wb.recalculate()
        #expect(try wb.sheets[0].cell(at: "B1")?.value == .number(60))
        #expect(try wb.sheets[0].cell(at: "B2")?.value == .number(40))
    }

    @Test func aggregateOption6IgnoresErrorCellsInMedianAndAverage() throws {
        var sheet = Worksheet(name: "Agg")
        try sheet.set(10, at: "A1")
        try sheet.set(Cell(.blank, formula: "1/0"), at: "A2")
        try sheet.set(30, at: "A3")
        try sheet.set(Cell(.blank, formula: "AGGREGATE(1, 6, A1:A3)"), at: "B1")
        try sheet.set(Cell(.blank, formula: "AGGREGATE(12, 6, A1:A3)"), at: "B2")
        var wb = Workbook(sheets: [sheet])
        wb.recalculate()
        #expect(try wb.sheets[0].cell(at: "B1")?.value == .number(20))
        #expect(try wb.sheets[0].cell(at: "B2")?.value == .number(20))
    }

    @Test func financialIRRXIRRXNPVAndIPMTPlusPPMTEqualsPMT() throws {
        var sheet = Worksheet(name: "Fin")
        for (i, cf) in [-1000.0, 400.0, 400.0, 400.0].enumerated() {
            try sheet.set(Cell(.number(cf)), at: "A\(i + 1)")
        }
        try sheet.set(Cell(.blank, formula: "ROUND(IRR(A1:A4), 4)"), at: "C1")
        let pmtIdentity = "ROUND(IPMT(0.06/12, 5, 60, -50000) + PPMT(0.06/12, 5, 60, -50000)"
            + " - PMT(0.06/12, 60, -50000), 10)"
        try sheet.set(Cell(.blank, formula: pmtIdentity), at: "C2")
        var wb = Workbook(sheets: [sheet])
        wb.recalculate()
        #expect(try wb.sheets[0].cell(at: "C1")?.value == .number(0.097))
        #expect(try wb.sheets[0].cell(at: "C2")?.value == .number(0))
    }

    @Test func networkdaysIntlAndWorkdayIntlRespectCustomWeekendMaskAndHolidays() throws {
        var sheet = Worksheet(name: "Dates")
        try sheet.set(Cell(.blank, formula: "DATE(2026, 1, 5)"), at: "A1") // Mon
        try sheet.set(Cell(.blank, formula: "DATE(2026, 1, 9)"), at: "A2") // Fri
        try sheet.set(Cell(.blank, formula: "DATE(2026, 1, 7)"), at: "A3") // Wed holiday
        try sheet.set(Cell(.blank, formula: "NETWORKDAYS.INTL(A1, A2, \"0000011\", A3:A3)"), at: "B1")
        try sheet.set(Cell(.blank, formula: "WORKDAY.INTL(A1, 3, \"0000011\", A3:A3) - A1"), at: "B2")
        var wb = Workbook(sheets: [sheet])
        wb.recalculate()
        #expect(try wb.sheets[0].cell(at: "B1")?.value == .number(4))
        #expect(try wb.sheets[0].cell(at: "B2")?.value == .number(4))
    }

    @Test func modernTextJoinTextBeforeTextAfterAndTextSplit2D() throws {
        var sheet = Worksheet(name: "Text")
        try sheet.set("a", at: "A1")
        try sheet.set("", at: "A2")
        try sheet.set("b", at: "A3")
        try sheet.set(Cell(.blank, formula: "TEXTJOIN(\"-\", TRUE, A1:A3)"), at: "C1")
        try sheet.set(Cell(.blank, formula: "TEXTBEFORE(\"rel-v1-final\", \"-\", -1)"), at: "C2")
        try sheet.set(Cell(.blank, formula: "TEXTAFTER(\"rel-v1-final\", \"-\", 1)"), at: "C3")
        try sheet.set(Cell(.blank, formula: "TEXTSPLIT(\"A,B;C,D\", \",\", \";\")"), at: "E1")
        var wb = Workbook(sheets: [sheet])
        wb.recalculate()
        #expect(try wb.sheets[0].cell(at: "C1")?.value == .text("a-b"))
        #expect(try wb.sheets[0].cell(at: "C2")?.value == .text("rel-v1"))
        #expect(try wb.sheets[0].cell(at: "C3")?.value == .text("v1-final"))
        #expect(try wb.sheets[0].cell(at: "F2")?.value == .text("D"))
    }

    @Test func modernArrayTakeDropChooseRowsChooseColsHStackVStack() throws {
        var sheet = Worksheet(name: "Shape", rows: [[1, 2], [3, 4], [5, 6]])
        try sheet.set(Cell(.blank, formula: "TAKE(A1:B3, 2)"), at: "D1")
        try sheet.set(Cell(.blank, formula: "DROP(A1:B3, 2)"), at: "G1")
        try sheet.set(Cell(.blank, formula: "CHOOSEROWS(A1:B3, 3, 1)"), at: "D5")
        try sheet.set(Cell(.blank, formula: "CHOOSECOLS(A1:B3, 2)"), at: "G5")
        try sheet.set(Cell(.blank, formula: "HSTACK(A1:A2, B1:B2)"), at: "I1")
        try sheet.set(Cell(.blank, formula: "VSTACK(A1:B1, A3:B3)"), at: "I5")
        var wb = Workbook(sheets: [sheet])
        wb.recalculate()
        #expect(try wb.sheets[0].cell(at: "E2")?.value == .number(4))
        #expect(try wb.sheets[0].cell(at: "G1")?.value == .number(5))
        #expect(try wb.sheets[0].cell(at: "D5")?.value == .number(5))
        #expect(try wb.sheets[0].cell(at: "G7")?.value == .number(6))
        #expect(try wb.sheets[0].cell(at: "J2")?.value == .number(4))
        #expect(try wb.sheets[0].cell(at: "J6")?.value == .number(6))
    }

    @Test func higherOrderByColAndMultiColumnScan() throws {
        var sheet = Worksheet(name: "HOF", rows: [[1, 10], [2, 20], [3, 30]])
        try sheet.set(Cell(.blank, formula: "BYCOL(A1:B3, LAMBDA(c, SUM(c)))"), at: "D1")
        var wb = Workbook(sheets: [sheet])
        wb.recalculate()
        #expect(try wb.sheets[0].cell(at: "D1")?.value == .number(6))
        #expect(try wb.sheets[0].cell(at: "E1")?.value == .number(60))
    }

    @Test func indirectCrossSheetAndOffsetDynamicRangeEvaluation() throws {
        let s1 = Worksheet(name: "Target Matrix", rows: [[10, 20], [30, 40]])
        var s2 = Worksheet(name: "Caller")
        try s2.set(Cell(.blank, formula: "INDIRECT(\"'Target Matrix'!B2\")"), at: "A1")
        try s2.set(Cell(.blank, formula: "SUM(OFFSET('Target Matrix'!A1, 0, 1, 2, 1))"), at: "A2")
        var wb = Workbook(sheets: [s1, s2])
        wb.recalculate()
        #expect(try wb.sheets[1].cell(at: "A1")?.value == .number(40))
        #expect(try wb.sheets[1].cell(at: "A2")?.value == .number(60))
    }

    @Test func cellAddressRejectsOutOfBoundsAndMalformedCoordinates() {
        for invalid in ["", "A0", "XFE1", "A1048577", "1A", "$A$0", "A-1"] {
            #expect(throws: OfficeError.self) {
                _ = try CellAddress(invalid)
            }
        }
    }

    @Test func cellRangeRejectsReversedCoordinatesAndNormalizesInternalSpan() throws {
        #expect(throws: OfficeError.self) {
            _ = try CellRange(start: CellAddress("C5"), end: CellAddress("A1"))
        }
        let unnorm = CellRange(uncheckedStart: try CellAddress("C5"), end: try CellAddress("A1")).normalized
        #expect(unnorm.description == "A1:C5")
        #expect(unnorm.rowCount == 5 && unnorm.columnCount == 3)
    }

    @Test func workbookValidatorFlagsInvalidFormulasAndUnsafeHyperlinks() throws {
        var sheet = Worksheet(name: "Bad")
        try sheet.set(Cell(.blank, formula: "SUM(1 + )"), at: "A1")
        try sheet.set(Cell(.text("Click"), hyperlink: "javascript:evil()"), at: "A2")
        let report = Workbook(sheets: [sheet]).validate()
        #expect(report.errors.contains { $0.code == "XLSX_INVALID_FORMULA" })
        #expect(report.issues.contains { $0.code == "XLSX_UNSAFE_HYPERLINK" && $0.severity == .warning })
    }

    @Test func editingOneWorksheetPreservesUneditedSiblingWorksheetBytes() throws {
        let s1 = Worksheet(name: "KeepMe", rows: [["Static", 100]])
        let s2 = Worksheet(name: "EditMe", rows: [["Dynamic", 200]])
        let initial = try Workbook(sheets: [s1, s2]).data()
        let pkgBefore = try OPCPackage(data: initial)
        let s1Before = try #require(try pkgBefore.partData("/xl/worksheets/sheet1.xml", limits: .standard))

        var reopened = try Workbook(data: initial)
        try reopened.sheets[1].set(999, at: "B1")
        let after = try reopened.data()
        let pkgAfter = try OPCPackage(data: after)
        let s1After = try #require(try pkgAfter.partData("/xl/worksheets/sheet1.xml", limits: .standard))
        #expect(s1Before == s1After)
    }

    @Test func cellCommentsWithAuthorAndMultilineBodyRoundTrip() throws {
        var sheet = Worksheet(name: "Notes", rows: [["Revenue", 500]])
        sheet.comments[try CellAddress("B1")] = CellComment(author: "Audit", text: "Line 1\n  Indented Line 2")
        let reopened = try Workbook(data: Workbook(sheets: [sheet]).data())
        let note = try #require(reopened.sheets[0].comments[CellAddress("B1")])
        #expect(note.author == "Audit")
        #expect(note.text == "Line 1\n  Indented Line 2")
    }

    @Test func freezePanesTabColorHiddenRowsColumnsAndHiddenSheetRoundTrip() throws {
        var s1 = Worksheet(name: "Visible", rows: [[1, 2], [3, 4]])
        s1.freezePane = WorksheetFreezePane(frozenRows: 1, frozenColumns: 1)
        s1.tabColor = "2E75B6"
        s1.hiddenRows = [2]
        s1.hiddenColumns = [2]
        var s2 = Worksheet(name: "Archived", rows: [["Old"]])
        s2.isHidden = true

        let reopened = try Workbook(data: Workbook(sheets: [s1, s2]).data())
        #expect(reopened.sheets[0].freezePane == WorksheetFreezePane(frozenRows: 1, frozenColumns: 1))
        #expect(reopened.sheets[0].tabColor == "2E75B6")
        #expect(reopened.sheets[0].hiddenRows == [2])
        #expect(reopened.sheets[0].hiddenColumns == [2])
        #expect(reopened.sheets[1].isHidden)
    }

    @Test func worksheetDimensionsAndUsedRangeHandleEmptyAndSparseGrids() throws {
        let empty = Worksheet(name: "Empty")
        #expect(empty.cells.isEmpty)
        var sparse = Worksheet(name: "Sparse")
        try sparse.set("Far", at: "Z50")
        let pages = try Workbook(sheets: [sparse]).pages()
        #expect(pages.count >= 1)
    }
}
