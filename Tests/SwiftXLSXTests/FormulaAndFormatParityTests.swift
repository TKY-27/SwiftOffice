import Foundation
import Testing
@testable import SwiftXLSX

@Suite("Formulas and number formats compared with Excel and SciPy")
struct FormulaAndFormatParityTests {
    private func evalFormulas(_ pairs: [(String, String)], setup: ((inout Worksheet) -> Void)? = nil) -> Worksheet {
        var sheet = Worksheet(name: "Calc")
        setup?(&sheet)
        for (ref, expr) in pairs {
            sheet[ref] = Cell(formula: expr)
        }
        var wb = Workbook(sheets: [sheet])
        wb.recalculate()
        return wb.sheets[0]
    }

    @Test func isEvenIsOddLargeMagnitudeAndIntegerOverflowGuards() {
        let sheet = evalFormulas([
            ("A1", "ISEVEN(1E20)"),
            ("A2", "ISODD(1E20)"),
            ("A3", "ISEVEN(-1E20)"),
            ("A4", "RANDBETWEEN(1, 1E25)"),
            ("A5", "COMBIN(1E25, 2)"),
            ("A6", "COMBINA(1E25, 2)"),
            ("A7", "GCD(1E25, 10)"),
            ("A8", "LCM(1E25, 10)"),
            ("A9", "DEC2HEX(-1, -2)"),
            ("A10", "DEC2BIN(-1, 0)"),
            ("A11", "PERMUT(1E25, 2)"),
            ("A12", "CHOOSE(1E25, 10, 20)"),
            ("A13", "BESSELK(2.5, 1E25)"),
            ("A14", "ROUND(1.2345, 1E25)")
        ])
        #expect(sheet["A1"]?.value == .boolean(true))
        #expect(sheet["A2"]?.value == .boolean(false))
        #expect(sheet["A3"]?.value == .boolean(true))
        for row in [4, 5, 6, 7, 8, 9, 10, 11, 13, 14] {
            #expect(sheet["A\(row)"]?.value == .error(.num))
        }
        #expect(sheet["A12"]?.value == .error(.value))

        let errDesc: any LocalizedError = ExcelError.div0
        #expect(errDesc.errorDescription?.contains("#DIV/0!") == true)
        let parts = ExcelDateEngine.DateTimeParts(
            year: 2026, month: 12, day: 15, hour: 3, minute: 0, second: 0
        )
        #expect(parts.year == 2026 && parts.month == 12 && parts.day == 15)
    }

    @Test func threeDistinct30360RulesAndOptionalAccrintParMatchExcel16() throws {
        let sheet = evalFormulas([
            ("A1", "YEARFRAC(DATE(2024,2,29), DATE(2024,3,31), 0)"),
            ("A2", "YEARFRAC(DATE(2024,2,29), DATE(2025,2,28), 0)"),
            ("A3", "COUPDAYBS(DATE(2024,2,29), DATE(2025,2,28), 1, 0)"),
            ("A4", "COUPDAYSNC(DATE(2024,2,29), DATE(2025,2,28), 1, 0)"),
            ("A5", "COUPDAYBS(DATE(2025,2,28), DATE(2026,8,31), 2, 0)"),
            ("A6", "COUPDAYSNC(DATE(2025,2,28), DATE(2026,8,31), 2, 0)"),
            ("A7", "PRICE(DATE(2025,2,28), DATE(2026,8,31), 0.05, 0.04, 100, 2, 0)"),
            ("A8", "COUPDAYBS(DATE(2023,8,31), DATE(2024,2,29), 1, 0)"),
            ("A9", "DAYS360(DATE(2024,2,29), DATE(2025,2,28), FALSE)"),
            ("A10", "DAYS360(DATE(2024,2,29), DATE(2024,3,31), FALSE)"),
            ("A11", "DAYS360(DATE(2025,2,28), DATE(2025,2,28), FALSE)"),
            ("A12", "ACCRINTM(DATE(2024,1,1), DATE(2024,7,1), 0.06)"),
            ("A13", "ACCRINTM(DATE(2024,1,1), DATE(2024,7,1), 0.06, , 0)"),
            ("A14", "ACCRINT(DATE(2024,1,1), DATE(2024,7,1), DATE(2024,4,1), 0.08, , 2, 0)")
        ])
        let yf1 = try #require(sheet["A1"]?.value.doubleValue)
        #expect(abs(yf1 - (31.0 / 360.0)) < 1e-15)
        #expect(sheet["A2"]?.value == .number(1.0))
        #expect(sheet["A3"]?.value == .number(0.0))
        #expect(sheet["A4"]?.value == .number(360.0))
        #expect(sheet["A5"]?.value == .number(0.0))
        #expect(sheet["A6"]?.value == .number(180.0))
        let price = try #require(sheet["A7"]?.value.doubleValue)
        #expect(abs(price - 101.441941636324) < 1e-9)
        #expect(sheet["A8"]?.value == .number(181.0))
        #expect(sheet["A9"]?.value == .number(358.0))
        #expect(sheet["A10"]?.value == .number(30.0))
        #expect(sheet["A11"]?.value == .number(-2.0))
        #expect(sheet["A12"]?.value == .number(30.0))
        #expect(sheet["A13"]?.value == .number(30.0))
        #expect(sheet["A14"]?.value == .number(20.0))
    }

    @Test func relativeFloatComparisonWhitespaceCallsReduceScanAndDatedifLogestGrowth() throws {
        let sheet = evalFormulas([
            ("B1", "1E-15 = 0"),
            ("B2", "1E-15 > 0"),
            ("B3", "5E-15 = -5E-15"),
            ("B4", "(0.1 + 0.2) = 0.3"),
            ("B5", "COUNTIF(A1:A3, \">0\")"),
            ("B6", "SUM (A4:A6)"),
            ("B7", "LOG10 (100)"),
            ("B8", "SUBTOTAL (9, A4:A7)"),
            ("B9", "SUM(A4:A5 (A5:A6))"),
            ("B10", "REDUCE(, {2,3,4}, LAMBDA(a,b, a*b))"),
            ("C1", "SCAN(, {2,3,4}, LAMBDA(a,b, a*b))"),
            ("B11", "DATEDIF(DATE(2020,2,29), DATE(2024,2,28), \"Y\")"),
            ("B12", "DATEDIF(DATE(2020,2,29), DATE(2024,2,28), \"M\")"),
            ("B13", "DATEDIF(DATE(2020,2,29), DATE(2024,2,28), \"D\")"),
            ("B14", "DATEDIF(DATE(2020,2,29), DATE(2024,2,28), \"YM\")"),
            ("B15", "DATEDIF(DATE(2020,2,29), DATE(2024,2,28), \"MD\")"),
            ("B16", "DATEDIF(DATE(2020,2,29), DATE(2024,2,28), \"YD\")"),
            ("B17", "DATEDIF(DATE(2025,1,2), DATE(2025,1,1), \"D\")"),
            ("F1", "LOGEST({2,4,8,16}, {1,2,3,4}, TRUE, TRUE)"),
            ("I1", "GROWTH({2,4,8}, {1,2,3}, 5)")
        ]) { ws in
            ws["A1"] = Cell(.number(1e-15))
            ws["A2"] = Cell(.number(0.0))
            ws["A3"] = Cell(.number(-1e-15))
            ws["A4"] = Cell(.number(10))
            ws["A5"] = Cell(.number(20))
            ws["A6"] = Cell(.number(30))
            ws["A7"] = Cell(formula: "SUBTOTAL (9, A4:A6)")
        }

        #expect(sheet["B1"]?.value == .boolean(false))
        #expect(sheet["B2"]?.value == .boolean(true))
        #expect(sheet["B3"]?.value == .boolean(false))
        #expect(sheet["B4"]?.value == .boolean(true))
        #expect(sheet["B5"]?.value == .number(1))
        #expect(sheet["B6"]?.value == .number(60))
        #expect(sheet["B7"]?.value == .number(2))
        #expect(sheet["B8"]?.value == .number(60))
        #expect(sheet["B9"]?.value == .number(20))
        #expect(sheet["B10"]?.value == .number(24))
        #expect(sheet["C1"]?.value == .number(2))
        #expect(sheet["D1"]?.value == .number(6))
        #expect(sheet["E1"]?.value == .number(24))

        #expect(sheet["B11"]?.value == .number(3))
        #expect(sheet["B12"]?.value == .number(47))
        #expect(sheet["B13"]?.value == .number(1460))
        #expect(sheet["B14"]?.value == .number(11))
        #expect(sheet["B15"]?.value == .number(30))
        #expect(sheet["B16"]?.value == .number(365))
        #expect(sheet["B17"]?.value == .error(.num))

        let slopeM = try #require(sheet["F1"]?.value.doubleValue)
        let baseB = try #require(sheet["G1"]?.value.doubleValue)
        let r2Val = try #require(sheet["F3"]?.value.doubleValue)
        let growth5 = try #require(sheet["I1"]?.value.doubleValue)
        #expect(abs(slopeM - 2.0) < 1e-12)
        #expect(abs(baseB - 1.0) < 1e-12)
        #expect(abs(r2Val - 1.0) < 1e-12)
        #expect(sheet["F4"]?.value == .error(.div0))
        #expect(abs(growth5 - 32.0) < 1e-11)
    }

    @Test func indexCountNegativeOddRootCountifDateBesselKGroupbyTextAndDBNumGannen() throws {
        let sheet = evalFormulas([
            ("E1", "SUM(INDEX(A1:C2, 2, ))"),
            ("E2", "INDEX(A1:C2, 2)"),
            ("E3", "INDEX(A1:C1, 2)"),
            ("E4", "COUNT(1, , 3)"),
            ("E5", "COUNTA(1, , 3)"),
            ("E6", "(-8)^(1/3)"),
            ("E7", "POWER(-8, 1/3)"),
            ("E8", "(-8)^0.5"),
            ("E9", "(-8)^SQRT(2)"),
            ("E10", "COUNTIF(D1:D3, \"2024-01-15\")"),
            ("E11", "BESSELK(2.5, 0)"),
            ("E12", "TEXT(\"123.456\", \"0.00\")"),
            ("E13", "TEXT(\"2024-01-15\", \"yyyy/mm/dd\")"),
            ("H1", "GROUPBY(A4:B7, C4:C7, SUM, 0, 2, -3)"),
            ("M1", "PIVOTBY(A4:A6, B4:B6, C4:C6, SUM, 0, 1)")
        ]) { ws in
            ws["A1"] = Cell(.number(1)); ws["B1"] = Cell(.number(2)); ws["C1"] = Cell(.number(3))
            ws["A2"] = Cell(.number(4)); ws["B2"] = Cell(.number(5)); ws["C2"] = Cell(.number(6))
            ws["D1"] = Cell(.text("2024-01-15"))
            ws["D2"] = Cell(formula: "DATE(2024,1,15)")
            ws["D3"] = Cell(.text("2024-01-16"))
            ws["A4"] = Cell(.text("G1")); ws["B4"] = Cell(.text("S1")); ws["C4"] = Cell(.number(10))
            ws["A5"] = Cell(.text("G1")); ws["B5"] = Cell(.text("S2")); ws["C5"] = Cell(.number(50))
            ws["A6"] = Cell(.text("G2")); ws["B6"] = Cell(.text("S1")); ws["C6"] = Cell(.number(30))
            ws["A7"] = Cell(.text("G2")); ws["B7"] = Cell(.text("S3")); ws["C7"] = Cell(.number(25))
        }

        #expect(sheet["E1"]?.value == .number(15))
        #expect(sheet["E2"]?.value == .error(.ref))
        #expect(sheet["E3"]?.value == .number(2))
        #expect(sheet["E4"]?.value == .number(3))
        #expect(sheet["E5"]?.value == .number(3))
        #expect(sheet["E6"]?.value == .number(-2))
        #expect(sheet["E7"]?.value == .number(-2))
        #expect(sheet["E8"]?.value == .error(.num))
        #expect(sheet["E9"]?.value == .error(.num))
        #expect(sheet["E10"]?.value == .number(2))
        let k0 = try #require(sheet["E11"]?.value.doubleValue)
        #expect(abs(k0 - 0.06234755320036618) / 0.06234755320036618 < 1e-13)
        #expect(sheet["E12"]?.value == .text("123.46"))
        #expect(sheet["E13"]?.value == .text("2024/01/15"))

        var g1Subtotals = 0
        for r in 1...7 where sheet["H\(r)"]?.value == .text("G1") && sheet["I\(r)"]?.value == .text("") {
            g1Subtotals += 1
            #expect(sheet["J\(r)"]?.value == .number(60))
        }
        #expect(g1Subtotals == 1)
        #expect(sheet["H7"]?.value == .text("Grand Total") && sheet["I7"]?.value == .text(""))
        #expect(sheet["M1"]?.value == .text(""))
        #expect(sheet["O3"]?.value == .text(""))

        let reiwaStart = Date(timeIntervalSince1970: 1_556_668_800)
        let gannenCell = Cell(.date(reiwaStart), style: CellStyle(numberFormat: "[$-ja-JP-x-gannen]ggge\"年\"m\"月\"d\"日\""))
        #expect(gannenCell.displayText(uses1904DateSystem: false) == "令和元年5月1日")
        #expect(Cell(.number(1234.56), style: CellStyle(numberFormat: "[DBNum1]General"))
            .displayText(uses1904DateSystem: false) == "千二百三十四.五六")
        #expect(Cell(.number(123), style: CellStyle(numberFormat: "[DBNum3]G/標準")).displayText(uses1904DateSystem: false) == "１２３")
        #expect(Cell(.number(1_020_300_000_000), style: CellStyle(numberFormat: "[DBNum3]General"))
            .displayText(uses1904DateSystem: false) == "１兆２百３億")
        #expect(Cell(.number(1234), style: CellStyle(numberFormat: "[DBNum1]0")).displayText(uses1904DateSystem: false) == "一二三四")
        let d2026 = Date(timeIntervalSince1970: 1_797_206_400)
        let dbDate = Cell(.date(d2026), style: CellStyle(numberFormat: "[DBNum1]yyyy\"年\"m\"月\"d\"日\""))
        #expect(dbDate.displayText(uses1904DateSystem: false) == "二〇二六年十二月十四日")
    }

    @Test func chiSquareDistTruncationZeroBoundaryCumulativeAndDensity() throws {
        let sheet = evalFormulas([
            ("A1", "CHISQ.DIST(0, 1.9, FALSE)"),
            ("A2", "CHISQ.DIST(0, 2.9, FALSE)"),
            ("A3", "CHISQ.DIST(0, 3.9, FALSE)"),
            ("A4", "CHISQ.DIST(3.841458820694124, 1.8, TRUE)"),
            ("A5", "CHISQ.DIST(2.0, 4.7, FALSE)"),
            ("A6", "CHISQ.DIST(-0.1, 2, TRUE)"),
            ("A7", "CHISQ.DIST(1.0, 0.9, TRUE)")
        ])
        #expect(sheet["A1"]?.value == .error(.num))
        #expect(sheet["A2"]?.value == .number(0.5))
        #expect(sheet["A3"]?.value == .number(0.0))
        let cdf = try #require(sheet["A4"]?.value.doubleValue)
        #expect(abs(cdf - 0.95) < 1e-11)
        let pdf = try #require(sheet["A5"]?.value.doubleValue)
        // df=trunc(4.7)=4 -> f(2; 4) = 0.5 * exp(-1) * (2/2)^1 = 0.5 / e
        #expect(abs(pdf - (0.5 * Foundation.exp(-1.0))) < 1e-14)
        #expect(sheet["A6"]?.value == .error(.num))
        #expect(sheet["A7"]?.value == .error(.num))
    }
}
