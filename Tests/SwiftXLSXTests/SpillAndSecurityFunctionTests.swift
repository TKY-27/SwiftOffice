import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftXLSX

@Suite("Spilled results, large ranges, double-byte text and bond functions")
struct SpillAndSecurityFunctionTests {

    // MARK: - 1. Multi-Pass Dynamic Array Spill DAG & Chained `#` Spill Propagation

    @Test func multiPassDynamicArraySpillDAGAndChainedSpillReferences() throws {
        var sheet = Worksheet(name: "SpillDAG")
        // Both upstream-address (`A1`) and downstream-address (`H1`) dependents of `B1 = SEQUENCE(3, 5)`
        try sheet.set(Cell(.blank, formula: "SUM(B2:F2)"), at: "A1")
        try sheet.set(Cell(.blank, formula: "SEQUENCE(3, 5)"), at: "B1")
        try sheet.set(Cell(.blank, formula: "SUM(B2:F2)"), at: "H1")

        // Chained dynamic array spill (`C6 = B1# * 2` -> `C6:G8`, plus upstream `A2` and downstream `J6`)
        try sheet.set(Cell(.blank, formula: "SUM(C6#)"), at: "A2")
        try sheet.set(Cell(.blank, formula: "B1# * 2"), at: "C6")
        try sheet.set(Cell(.blank, formula: "SUM(C6#)"), at: "J6")
        try sheet.set(Cell(.blank, formula: "SUM(C7:G7)"), at: "A3")

        var wb = Workbook(sheets: [sheet])
        wb.recalculate()
        let s = wb.sheets[0]

        // Row 2 of SEQUENCE(3, 5) is 6, 7, 8, 9, 10 -> sum == 40
        #expect(try s.cell(at: "A1")?.value == .number(40))
        #expect(try s.cell(at: "H1")?.value == .number(40))

        // SEQUENCE(3, 5) sum is 120 -> B1# * 2 sum is 240; row 2 doubled is 80
        #expect(try s.cell(at: "A2")?.value == .number(240))
        #expect(try s.cell(at: "J6")?.value == .number(240))
        #expect(try s.cell(at: "A3")?.value == .number(80))
    }

    // MARK: - 2. `#SPILL!` Obstruction Rules (Static Cells, `mergedRanges` & `SpreadsheetTable`)

    @Test func spillObstructionDetectsMergedRangesAndExcelTables() throws {
        // Case A: Merged range intersecting target spill rectangle
        var mergedSheet = Worksheet(name: "MergedSpill")
        mergedSheet.mergedRanges = [try CellRange("C2:D3")]
        try mergedSheet.set(Cell(.blank, formula: "SEQUENCE(3, 3)"), at: "B1")

        // Case B: Spilling from outside into an Excel Table
        var tableOutsideSheet = Worksheet(name: "TableOutsideSpill")
        tableOutsideSheet.tables = [
            SpreadsheetTable(
                name: "OrdersTable",
                sheetName: "TableOutsideSpill",
                range: try CellRange("C2:D5"),
                columnNames: ["ID", "Amount"]
            )
        ]
        try tableOutsideSheet.set(Cell(.blank, formula: "SEQUENCE(3, 3)"), at: "B1")

        // Case C: Dynamic array formula authored inside an Excel Table
        var tableInsideSheet = Worksheet(name: "TableInsideSpill")
        tableInsideSheet.tables = [
            SpreadsheetTable(
                name: "InlineTable",
                sheetName: "TableInsideSpill",
                range: try CellRange("A1:B4"),
                columnNames: ["Col1", "Col2"]
            )
        ]
        try tableInsideSheet.set(Cell(.text("Col1")), at: "A1")
        try tableInsideSheet.set(Cell(.text("Col2")), at: "B1")
        try tableInsideSheet.set(Cell(.blank, formula: "SEQUENCE(2, 1)"), at: "A2")

        var wb = Workbook(sheets: [mergedSheet, tableOutsideSheet, tableInsideSheet])
        wb.recalculate()

        #expect(try wb.sheets[0].cell(at: "B1")?.value == .error(.spill))
        #expect(try wb.sheets[1].cell(at: "B1")?.value == .error(.spill))
        #expect(try wb.sheets[2].cell(at: "A2")?.value == .error(.spill))
    }

    // MARK: - 3. Sparse Whole-Column `COUNTBLANK(A:A)` & 50,000-Row Vectorized `SUMIFS`/`XLOOKUP`/`MATCH`

    /// Recalculates whole-range criteria and lookup formulas, checks the results, and returns the fastest of three runs.
    private static func fastestVectorRecalculation(rowCount: Int) throws -> Double {
        var sheet = Worksheet(name: "Vector")
        sheet.cells.reserveCapacity(rowCount * 4 + 4)
        var expectedSum = 0.0
        var expectedCount = 0.0
        for row in 1...rowCount {
            let city = (row % 5 == 0) ? "Tokyo" : ((row % 5 == 1) ? "Osaka" : "Kyoto")
            let quarter = (row % 4 == 0) ? "Q4" : "Q1"
            if city == "Tokyo" && quarter == "Q4" {
                expectedSum += Double(row)
                expectedCount += 1
            }
            sheet.cells[CellAddress(uncheckedRow: row, column: 1)] = Cell(.text(city))
            sheet.cells[CellAddress(uncheckedRow: row, column: 2)] = Cell(.text(quarter))
            sheet.cells[CellAddress(uncheckedRow: row, column: 3)] = Cell(.number(Double(row)))
            sheet.cells[CellAddress(uncheckedRow: row, column: 4)] = Cell(.text("ID-\(row)"))
        }
        let end = rowCount
        let target = rowCount - 1
        try sheet.set(Cell(.blank, formula: "SUMIFS(C1:C\(end),A1:A\(end),\"Tokyo\",B1:B\(end),\"Q4\")"), at: "F1")
        try sheet.set(Cell(.blank, formula: "COUNTIFS(A1:A\(end),\"Tokyo\",B1:B\(end),\"Q4\")"), at: "F2")
        try sheet.set(Cell(.blank, formula: "XLOOKUP(\"ID-\(target)\",D1:D\(end),C1:C\(end))"), at: "F3")
        try sheet.set(Cell(.blank, formula: "MATCH(\"ID-\(target)\",D1:D\(end),0)"), at: "F4")

        let original = Workbook(sheets: [sheet])
        var fastest = Double.infinity
        for _ in 0..<3 {
            var book = original
            let elapsed = ContinuousClock().measure { book.recalculate() }
            fastest = min(fastest, elapsed / .seconds(1))
            #expect(try book.sheets[0].cell(at: "F1")?.value == .number(expectedSum))
            #expect(try book.sheets[0].cell(at: "F2")?.value == .number(expectedCount))
            #expect(try book.sheets[0].cell(at: "F3")?.value == .number(Double(target)))
            #expect(try book.sheets[0].cell(at: "F4")?.value == .number(Double(target)))
        }
        return fastest
    }

    @Test func wholeColumnVirtualizationAnd50kRowVectorizedThroughput() throws {
        var sparseSheet = Worksheet(name: "WholeColumn")
        try sparseSheet.set(Cell(.text("OnlyCell")), at: "A10")
        try sparseSheet.set(Cell(.blank, formula: "\"\""), at: "A20")
        try sparseSheet.set(Cell(.blank, formula: "COUNTBLANK(A:A)"), at: "B1")
        try sparseSheet.set(Cell(.blank, formula: "COUNTIF(A:A, \"\")"), at: "B2")
        try sparseSheet.set(Cell(.blank, formula: "COUNTIF(A:A, \"=\")"), at: "B3")

        var sparseWB = Workbook(sheets: [sparseSheet])
        sparseWB.recalculate()
        #expect(try sparseWB.sheets[0].cell(at: "B1")?.value == .number(1_048_575))
        #expect(try sparseWB.sheets[0].cell(at: "B2")?.value == .number(1_048_575))
        #expect(try sparseWB.sheets[0].cell(at: "B3")?.value == .number(1_048_574))

        // Four times the rows must take about four times as long. A ratio holds on slow or busy machines, where a
        // fixed time budget does not; a quadratic evaluator takes about sixteen times as long.
        let small = try Self.fastestVectorRecalculation(rowCount: 12_500)
        let large = try Self.fastestVectorRecalculation(rowCount: 50_000)
        #expect(large / small < 10)
    }

    // MARK: - 4. Japanese / CJK CP932 DBCS `*B` Functions & `PHONETIC` SST `<rPh>` Round-Trip

    @Test func japaneseDBCSByteFunctionsAndPhoneticFuriganaRoundTrip() throws {
        var sheet = Worksheet(name: "JapaneseDBCS")
        try sheet.set(Cell(.text("東京"), phoneticText: "トウキョウ"), at: "A1")
        try sheet.set(Cell(.text("赤坂")), at: "A2")

        let cases: [(String, String, CellValue)] = [
            ("B1", "LENB(\"東京\")", .number(4)),
            ("B2", "LENB(\"ABC東京\")", .number(7)),
            ("B3", "LENB(\"ｶﾀｶﾅ\")", .number(4)),
            ("B4", "LENB(\"カタカナ\")", .number(8)),
            ("B5", "LEFTB(\"東京\", 3)", .text("東 ")),
            ("B6", "LEFTB(\"東京\", 1)", .text(" ")),
            ("B7", "RIGHTB(\"東京\", 3)", .text(" 京")),
            ("B8", "MIDB(\"東京\", 2, 2)", .text("  ")),
            ("B9", "MIDB(\"東京\", 3, 2)", .text("京")),
            ("B10", "FINDB(\"京\", \"東京\")", .number(3)),
            ("B11", "FINDB(\"東\", \"ABC東京\")", .number(4)),
            ("B12", "SEARCHB(\"?京\", \"ABC東京\")", .number(4)),
            ("B13", "REPLACEB(\"東京\", 1, 2, \"大\")", .text("大京")),
            ("B14", "REPLACEB(\"東京\", 2, 2, \"X\")", .text(" X ")),
            ("B15", "PHONETIC(A1)", .text("トウキョウ")),
            ("B16", "PHONETIC(A2)", .text("赤坂")),
            ("B17", "PHONETIC(A1:A2)", .text("トウキョウ赤坂"))
        ]
        for (addr, expr, _) in cases {
            try sheet.set(Cell(.blank, formula: expr), at: addr)
        }

        var wb = Workbook(sheets: [sheet])
        wb.recalculate()
        for (addr, expr, expected) in cases {
            let actual = try wb.sheets[0].cell(at: addr)?.value
            #expect(
                actual == expected,
                "\(expr) at \(addr) yielded \(String(describing: actual)), expected \(expected)"
            )
        }

        // Persist to .xlsx and verify SST `<rPh>` round-trips cleanly without polluting A1's display value
        let archiveBytes = try wb.data()
        var reopened = try Workbook(data: archiveBytes)
        #expect(try reopened.sheets[0].cell(at: "A1")?.value == .text("東京"))
        #expect(try reopened.sheets[0].cell(at: "A1")?.phoneticText == "トウキョウ")
        reopened.recalculate()
        #expect(try reopened.sheets[0].cell(at: "B15")?.value == .text("トウキョウ"))
    }

    // MARK: - 5. Multi-Area `AREAS`/`INDEX`, `liftArgs` Broadcasting, `GROUPBY` Date Coalescing & Tiny-Cashflow `IRR`

    @Test func multiAreaRefsArrayBroadcastingGroupByDateCoalescingAndScaleInvariantIRR() throws {
        var sheet = Worksheet(name: "Advanced")
        try sheet.set(Cell(.number(11)), at: "A1")
        try sheet.set(Cell(.number(22)), at: "B2")
        try sheet.set(Cell(.number(99)), at: "E2")

        // Mixed `.date` and `.number` with equivalent serial 46023 (2026-01-01 in 1900 date system)
        let jan1Date = try #require(ExcelDateConverter.serialToDate(46023, uses1904: false))
        try sheet.set(Cell(.date(jan1Date)), at: "G1")
        try sheet.set(Cell(.number(46023)), at: "G2")
        try sheet.set(Cell(.number(100)), at: "H1")
        try sheet.set(Cell(.number(250)), at: "H2")

        try sheet.set(Cell(.blank, formula: "AREAS((A1, C3, D1:E2))"), at: "J1")
        try sheet.set(Cell(.blank, formula: "INDEX((A1:B2, D1:E2), 2, 2, 2)"), at: "J2")
        try sheet.set(Cell(.blank, formula: "ROUND(IRR({-1e-12, 1.1e-12}), 10)"), at: "J3")
        // GROUPBY over G1:G2 (.date(46023) and .number(46023)) with totalDepth = 0 -> single row summing to 350
        try sheet.set(Cell(.blank, formula: "ROWS(GROUPBY(G1:G2, H1:H2, SUM, 0, 0))"), at: "J4")
        try sheet.set(Cell(.blank, formula: "INDEX(GROUPBY(G1:G2, H1:H2, SUM, 0, 0), 1, 2)"), at: "J5")

        // `liftArgs` array broadcasting on special math, complex, East-Asian & financial functions
        try sheet.set(Cell(.blank, formula: "SUM(GAMMA({3, 4}))"), at: "J6")
        try sheet.set(Cell(.blank, formula: "SUM(IMREAL({\"3+4i\", \"7-2i\"}))"), at: "J7")
        try sheet.set(Cell(.blank, formula: "CONCAT(ASC({\"ＡＢ\", \"１２\"}))"), at: "J8")
        try sheet.set(Cell(.blank, formula: "SUM(SLN({1000, 2000}, 0, 10))"), at: "J9")
        try sheet.set(Cell(.blank, formula: "ROUND(SUM(FISHERINV(FISHER({-0.5, 0.25, 0.75}))), 10)"), at: "J10")

        var wb = Workbook(sheets: [sheet])
        wb.recalculate()
        let s = wb.sheets[0]

        #expect(try s.cell(at: "J1")?.value == .number(3))
        #expect(try s.cell(at: "J2")?.value == .number(99))
        #expect(try s.cell(at: "J3")?.value == .number(0.1))
        #expect(try s.cell(at: "J4")?.value == .number(1))
        #expect(try s.cell(at: "J5")?.value == .number(350))
        #expect(try s.cell(at: "J6")?.value == .number(8))
        #expect(try s.cell(at: "J7")?.value == .number(10))
        #expect(try s.cell(at: "J8")?.value == .text("AB12"))
        #expect(try s.cell(at: "J9")?.value == .number(300))
        #expect(try s.cell(at: "J10")?.value == .number(0.5))
    }

    // MARK: - 6. Complete 26-Function Fixed-Income & Treasury Bond Suite Across Bases `0..4`

    @Test func completeFixedIncomeAndTreasuryBondSuiteAcrossAllDayCountBases() throws {
        let wb = Workbook(sheets: [Worksheet(name: "Treasury")])

        func evalDouble(_ expr: String) throws -> Double {
            let val = wb.evaluate(expr)
            guard case .number(let n) = val else {
                Issue.record("Expected numeric result for \(expr), got \(val)")
                throw OfficeError.damaged(expr)
            }
            return n
        }

        // 1. Coupon schedule functions (Settlement: 2026-02-15, Maturity: 2028-05-15, Semi-Annual, Basis 0..4)
        #expect(try evalDouble("COUPNUM(DATE(2026,2,15), DATE(2028,5,15), 2, 0)") == 5)
        #expect(try evalDouble("COUPPCD(DATE(2026,2,15), DATE(2028,5,15), 2, 0)") == evalDouble("DATE(2025,11,15)"))
        #expect(try evalDouble("COUPNCD(DATE(2026,2,15), DATE(2028,5,15), 2, 0)") == evalDouble("DATE(2026,5,15)"))
        #expect(try evalDouble("COUPDAYBS(DATE(2026,2,15), DATE(2028,5,15), 2, 0)") == 90)
        #expect(try evalDouble("COUPDAYS(DATE(2026,2,15), DATE(2028,5,15), 2, 0)") == 180)
        #expect(try evalDouble("COUPDAYSNC(DATE(2026,2,15), DATE(2028,5,15), 2, 0)") == 90)

        // 2. Multi-period PRICE and YIELD are inverses. A single coupon can use different denominators.
        for basis in 0...4 {
            let multiPrice = try evalDouble(
                "PRICE(DATE(2026,2,15), DATE(2030,11,15), 0.0575, 0.065, 100, 2, \(basis))"
            )
            #expect(multiPrice > 90.0 && multiPrice < 100.0)
            let recoveredMultiYield = try evalDouble(
                "YIELD(DATE(2026,2,15), DATE(2030,11,15), 0.0575, \(multiPrice), 100, 2, \(basis))"
            )
            #expect(abs(recoveredMultiYield - 0.065) < 1e-10)

            let shortPrice = try evalDouble(
                "PRICE(DATE(2026,2,15), DATE(2026,5,15), 0.05, 0.045, 100, 2, \(basis))"
            )
            let recoveredShortYield = try evalDouble(
                "YIELD(DATE(2026,2,15), DATE(2026,5,15), 0.05, \(shortPrice), 100, 2, \(basis))"
            )
            // 92 days accrued, 89 left. Excel discounts PRICE on a nominal period but YIELD on all 181 days.
            let expectedYield: Double = switch basis {
            case 2: 0.04502792753033462
            case 3: 0.044958623685494505
            default: 0.045
            }
            #expect(abs(recoveredShortYield - expectedYield) < 1e-10)
        }

        // 3. DURATION & MDURATION exact relationship: MDURATION == DURATION / (1 + yld / freq)
        let dur = try evalDouble("DURATION(DATE(2026,1,1), DATE(2034,1,1), 0.08, 0.09, 2, 1)")
        let mdur = try evalDouble("MDURATION(DATE(2026,1,1), DATE(2034,1,1), 0.08, 0.09, 2, 1)")
        #expect(dur > 5.5 && dur < 6.5)
        #expect(abs(mdur - (dur / (1.0 + 0.09 / 2.0))) < 1e-12)

        // 4. ACCRINT (single & multi-period) & ACCRINTM
        let accr = try evalDouble("ACCRINT(DATE(2026,3,1), DATE(2026,8,31), DATE(2026,5,1), 0.1, 1000, 2, 0)")
        #expect(abs(accr - (1000.0 * 0.1 * (60.0 / 360.0))) < 1e-9)
        let accrm = try evalDouble("ACCRINTM(DATE(2026,4,1), DATE(2026,6,15), 0.1, 1000, 3)")
        #expect(abs(accrm - (1000.0 * 0.1 * (75.0 / 365.0))) < 1e-9)

        // 5. Discount securities: DISC, PRICEDISC, YIELDDISC, INTRATE, RECEIVED consistency
        let pdisc = try evalDouble("PRICEDISC(DATE(2026,2,16), DATE(2026,3,1), 0.0525, 100, 2)")
        let discBack = try evalDouble("DISC(DATE(2026,2,16), DATE(2026,3,1), \(pdisc), 100, 2)")
        #expect(abs(discBack - 0.0525) < 1e-11)
        let ydisc = try evalDouble("YIELDDISC(DATE(2026,2,16), DATE(2026,3,1), \(pdisc), 100, 2)")
        let intrate = try evalDouble("INTRATE(DATE(2026,2,16), DATE(2026,3,1), \(pdisc), 100, 2)")
        #expect(abs(ydisc - intrate) < 1e-12)
        let recv = try evalDouble("RECEIVED(DATE(2026,2,16), DATE(2026,3,1), \(pdisc), 0.0525, 2)")
        #expect(abs(recv - 100.0) < 1e-10)

        // 6. Treasury Bills: TBILLPRICE, TBILLYIELD, TBILLEQ (both <= 182 days and > 182 days)
        let tbPrice90 = try evalDouble("TBILLPRICE(DATE(2026,1,1), DATE(2026,4,1), 0.045)")
        #expect(abs(tbPrice90 - 100.0 * (1.0 - 0.045 * 90.0 / 360.0)) < 1e-10)
        let tbYield90 = try evalDouble("TBILLYIELD(DATE(2026,1,1), DATE(2026,4,1), \(tbPrice90))")
        #expect(abs(tbYield90 - (((100.0 - tbPrice90) / tbPrice90) * (360.0 / 90.0))) < 1e-11)
        let tbEq90 = try evalDouble("TBILLEQ(DATE(2026,1,1), DATE(2026,4,1), 0.045)")
        #expect(abs(tbEq90 - ((365.0 * 0.045) / (360.0 - 0.045 * 90.0))) < 1e-11)

        // Long T-Bill (270 days, 182 < DSM <= 365 quadratic bond-equivalent yield branch)
        let tbEq270 = try evalDouble("TBILLEQ(DATE(2026,1,1), DATE(2026,9,28), 0.05)")
        let pFrac270 = 1.0 - (0.05 * 270.0) / 360.0
        let lhs270 = (1.0 + 0.5 * tbEq270) * (1.0 + ((270.0 / 365.0) - 0.5) * tbEq270)
        #expect(abs(lhs270 - (1.0 / pFrac270)) < 1e-12)
    }

    @Test func maturityAndOddCouponBondFunctionsMatchExcelReferenceValuesAcrossBases() throws {
        let wb = Workbook(sheets: [Worksheet(name: "OddAndMaturityBonds")])

        func evalDouble(_ expr: String) throws -> Double {
            let val = wb.evaluate(expr)
            guard case .number(let n) = val else {
                Issue.record("Expected numeric result for \(expr), got \(val)")
                throw OfficeError.damaged(expr)
            }
            return n
        }

        // 1. Exact published Microsoft Excel reference values (8-decimal precision)
        let priceMatRef = try evalDouble(
            "PRICEMAT(DATE(2008,2,15), DATE(2008,4,13), DATE(2007,11,11), 0.061, 0.061, 0)"
        )
        #expect(abs(priceMatRef - 99.98449888) < 1e-7)

        let yieldMatRef = try evalDouble(
            "YIELDMAT(DATE(2008,3,15), DATE(2008,11,3), DATE(2007,11,8), 0.0625, 100.0123, 0)"
        )
        #expect(abs(yieldMatRef - 0.06095433) < 1e-7)

        let oddLPriceRef = try evalDouble(
            "ODDLPRICE(DATE(2008,2,7), DATE(2008,6,15), DATE(2007,10,15), 0.0375, 0.0405, 100, 2, 0)"
        )
        #expect(abs(oddLPriceRef - 99.87828601) < 1e-7)

        let oddLYieldRef = try evalDouble(
            "ODDLYIELD(DATE(2008,4,20), DATE(2008,6,15), DATE(2007,12,24), 0.0375, 99.875, 100, 2, 0)"
        )
        #expect(abs(oddLYieldRef - 0.04519224) < 1e-7)

        let oddFPriceRef = try evalDouble(
            "ODDFPRICE(DATE(2008,11,11), DATE(2021,3,1), DATE(2008,10,15), DATE(2009,3,1),"
                + " 0.0785, 0.0625, 100, 2, 1)"
        )
        #expect(abs(oddFPriceRef - 113.59771747) < 1e-7)

        let oddFYieldRef = try evalDouble(
            "ODDFYIELD(DATE(2008,11,11), DATE(2021,3,1), DATE(2008,10,15), DATE(2009,3,1),"
                + " 0.0575, 84.50, 100, 2, 0)"
        )
        #expect(abs(oddFYieldRef - 0.07724554) < 1e-7)

        // 2. Price <-> Yield inversion round-trips across all 5 day-count bases (0..4)
        for basis in 0...4 {
            let pm = try evalDouble(
                "PRICEMAT(DATE(2026,3,15), DATE(2026,11,3), DATE(2025,11,8), 0.055, 0.061, \(basis))"
            )
            let ym = try evalDouble(
                "YIELDMAT(DATE(2026,3,15), DATE(2026,11,3), DATE(2025,11,8), 0.055, \(pm), \(basis))"
            )
            #expect(abs(ym - 0.061) < 1e-9)

            let olp = try evalDouble(
                "ODDLPRICE(DATE(2026,2,10), DATE(2026,9,15), DATE(2025,10,15), 0.0425, 0.048, 100, 2, \(basis))"
            )
            let oly = try evalDouble(
                "ODDLYIELD(DATE(2026,2,10), DATE(2026,9,15), DATE(2025,10,15), 0.0425, \(olp), 100, 2, \(basis))"
            )
            #expect(abs(oly - 0.048) < 1e-9)

            // Short odd first coupon (DFC < E)
            let ofpShort = try evalDouble(
                "ODDFPRICE(DATE(2025,11,11), DATE(2031,3,1), DATE(2025,10,15), DATE(2026,3,1),"
                    + " 0.065, 0.058, 100, 2, \(basis))"
            )
            let ofyShort = try evalDouble(
                "ODDFYIELD(DATE(2025,11,11), DATE(2031,3,1), DATE(2025,10,15), DATE(2026,3,1),"
                    + " 0.065, \(ofpShort), 100, 2, \(basis))"
            )
            #expect(abs(ofyShort - 0.058) < 1e-9)

            // Long odd first coupon (DFC > E: issue 2025-06-01 -> first coupon 2026-03-01, semi-annual)
            let ofpLong = try evalDouble(
                "ODDFPRICE(DATE(2025,11,11), DATE(2031,3,1), DATE(2025,6,1), DATE(2026,3,1),"
                    + " 0.072, 0.064, 100, 2, \(basis))"
            )
            let ofyLong = try evalDouble(
                "ODDFYIELD(DATE(2025,11,11), DATE(2031,3,1), DATE(2025,6,1), DATE(2026,3,1),"
                    + " 0.072, \(ofpLong), 100, 2, \(basis))"
            )
            #expect(abs(ofyLong - 0.064) < 1e-9)
        }

        // 3. Domain & chronology error guards (#NUM!)
        #expect(
            wb.evaluate("PRICEMAT(DATE(2026,5,1), DATE(2026,4,1), DATE(2026,1,1), 0.05, 0.05, 0)")
                == .error(.num)
        )
        #expect(
            wb.evaluate(
                "ODDFPRICE(DATE(2026,4,1), DATE(2030,3,1), DATE(2025,10,15), DATE(2026,3,1),"
                    + " 0.05, 0.05, 100, 2, 0)"
            ) == .error(.num)
        )
    }
}
