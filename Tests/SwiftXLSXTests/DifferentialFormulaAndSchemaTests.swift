import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftXLSX

@Suite("Excel 365 Differential Formula Suite, XLDAPR Metadata, Lookup Index & XSD Schema Order")
struct DifferentialFormulaAndSchemaTests {

    // MARK: - 1. IEEE-754 15-Digit Rounding & 1900 Leap-Year Rollover Parity

    @Test func ieee754FifteenDigitRoundingAnd1900LeapYearBoundary() throws {
        var sheet = Worksheet(name: "Precision")
        let formulas: [(String, String, CellValue)] = [
            ("A1", "ROUND(0.1+0.2, 15)", .number(0.3)),
            ("A2", "ROUND(1.4-1.3, 15)", .number(0.1)),
            ("A3", "(0.1+0.2)=0.3", .boolean(true)),
            ("A4", "(1.4-1.3)=0.1", .boolean(true)),
            ("B1", "DATE(1900, 1, 59)", .number(59)),
            ("B2", "DATE(1900, 1, 60)", .number(60)),
            ("B3", "DATE(1900, 1, 61)", .number(61)),
            ("B4", "DATE(1900, 2, 28)", .number(59)),
            ("B5", "DATE(1900, 2, 29)", .number(60)),
            ("B6", "DATE(1900, 3, 1)", .number(61)),
            ("B7", "YEAR(60)&\"-\"&MONTH(60)&\"-\"&DAY(60)", .text("1900-2-29")),
            ("B8", "DATE(2024, 1, 32)", .number(45323))
        ]
        for (addr, expr, _) in formulas {
            try sheet.set(Cell(.blank, formula: expr), at: addr)
        }
        var wb = Workbook(sheets: [sheet])
        wb.recalculate()
        for (addr, expr, expected) in formulas {
            let actual = try wb.sheets[0].cell(at: addr)?.value
            #expect(actual == expected, "Formula \(expr) at \(addr) produced \(String(describing: actual)), expected \(expected)")
        }
    }

    // MARK: - 2. 65+ Expanded Excel 365 & Classic Functions Differential Suite

    @Test(arguments: [
        // Base conversion, Roman & bitwise
        ("ROMAN(1999)", CellValue.text("MCMXCIX")),
        ("ARABIC(\"MCMXCIX\")", .number(1999)),
        ("BASE(255, 16, 4)", .text("00FF")),
        ("DECIMAL(\"00FF\", 16)", .number(255)),
        ("BITAND(13, 11)", .number(9)),
        ("BITOR(13, 11)", .number(15)),
        ("BITXOR(13, 11)", .number(6)),
        ("BITLSHIFT(5, 3)", .number(40)),
        ("BITRSHIFT(40, 3)", .number(5)),
        ("DEC2HEX(255, 4)", .text("00FF")),
        ("HEX2DEC(\"00FF\")", .number(255)),
        ("DEC2BIN(13, 6)", .text("001101")),
        ("BIN2DEC(\"001101\")", .number(13)),
        ("DEC2OCT(64, 4)", .text("0100")),
        ("OCT2DEC(\"0100\")", .number(64)),
        ("BIN2HEX(\"11110000\")", .text("F0")),
        ("HEX2BIN(\"F0\", 8)", .text("11110000")),
        ("OCT2HEX(\"377\")", .text("FF")),
        ("HEX2OCT(\"FF\")", .text("377")),
        ("BIN2OCT(\"111111\")", .text("77")),
        ("OCT2BIN(\"77\")", .text("111111")),
        // Engineering & complex numbers
        ("COMPLEX(3, -4)", .text("3-4i")),
        ("IMREAL(\"3-4i\")", .number(3)),
        ("IMAGINARY(\"3-4i\")", .number(-4)),
        ("IMABS(\"3-4i\")", .number(5)),
        ("IMSUM(\"2+3i\", \"4-i\")", .text("6+2i")),
        ("IMSUB(\"5+2i\", \"2-3i\")", .text("3+5i")),
        ("IMPRODUCT(\"1+2i\", \"3-4i\")", .text("11+2i")),
        ("IMDIV(\"11+2i\", \"3-4i\")", .text("1+2i")),
        ("ROUND(IMABS(IMPOWER(\"1+i\", 4)), 6)", .number(4)),
        ("CONVERT(100, \"C\", \"F\")", .number(212)),
        ("CONVERT(1, \"km\", \"m\")", .number(1000)),
        ("DELTA(5, 5)", .number(1)),
        ("GESTEP(4, 5)", .number(0)),
        // Combinatorics, trig & series
        ("FACTDOUBLE(7)", .number(105)),
        ("MULTINOMIAL(2, 3, 4)", .number(1260)),
        ("COMBINA(4, 3)", .number(20)),
        ("PERMUT(6, 2)", .number(30)),
        ("PERMUTATIONA(3, 4)", .number(81)),
        ("ROUND(COT(1) * TAN(1), 10)", .number(1)),
        ("ROUND(SEC(0.5) * COS(0.5), 10)", .number(1)),
        ("ROUND(CSC(0.5) * SIN(0.5), 10)", .number(1)),
        ("ROUND(COTH(1) * TANH(1), 10)", .number(1)),
        ("ROUND(SECH(1) * COSH(1), 10)", .number(1)),
        ("ROUND(CSCH(1) * SINH(1), 10)", .number(1)),
        ("ROUND(TAN(ACOT(2)), 10)", .number(0.5)),
        ("ROUND(TANH(ACOTH(2)), 10)", .number(0.5)),
        // Text, coercion & inspection
        ("NUMBERVALUE(\"1.234,56\", \",\", \".\")", .number(1234.56)),
        ("VALUETOTEXT(\"Tokyo\", 1)", .text("\"Tokyo\"")),
        ("FIXED(1234.567, 1, TRUE)", .text("1234.6")),
        ("DOLLAR(1234.5, 2)", .text("$1,234.50")),
        ("CLEAN(\"A\u{0007}B\")", .text("AB")),
        ("T(\"hello\")", .text("hello")),
        ("T(99)", .text("")),
        ("N(TRUE)", .number(1)),
        ("N(\"hello\")", .number(0)),
        ("TYPE(\"abc\")", .number(2)),
        ("ERROR.TYPE(#N/A)", .number(7))
    ])
    func scalarExcelFunctionsParity(expression: String, expected: CellValue) throws {
        var sheet = Worksheet(name: "Scalar")
        try sheet.set(Cell(.blank, formula: expression), at: "A1")
        var wb = Workbook(sheets: [sheet])
        wb.recalculate()
        #expect(try wb.sheets[0].cell(at: "A1")?.value == expected)
    }

    @Test func dynamicArrayShapeMatrixAndStatisticalFunctions() throws {
        var sheet = Worksheet(name: "Arrays")
        // 2x2 matrix in A1:B2 = [[4, 2], [1, 3]] -> det = 10
        try sheet.set(4, at: "A1")
        try sheet.set(2, at: "B1")
        try sheet.set(1, at: "A2")
        try sheet.set(3, at: "B2")

        // Paired X/Y data in D1:E5
        let xs: [Double] = [1, 2, 3, 4, 5]
        let ys: [Double] = [3, 5, 7, 9, 11]
        for i in 0..<5 {
            try sheet.set(Cell(.number(xs[i])), at: "D\(i + 1)")
            try sheet.set(Cell(.number(ys[i])), at: "E\(i + 1)")
        }

        // Dynamic array & matrix formulas
        try sheet.set(Cell(.blank, formula: "TOCOL(A1:B2)"), at: "G1")
        try sheet.set(Cell(.blank, formula: "TOROW(A1:B2)"), at: "G6")
        try sheet.set(Cell(.blank, formula: "WRAPROWS(D1:D5, 2, 0)"), at: "L1")
        try sheet.set(Cell(.blank, formula: "WRAPCOLS(D1:D5, 2, 0)"), at: "O1")
        try sheet.set(Cell(.blank, formula: "EXPAND(A1:B2, 3, 3, -1)"), at: "G10")
        try sheet.set(Cell(.blank, formula: "SORTBY(E1:E5, D1:D5, -1)"), at: "K10")
        try sheet.set(Cell(.blank, formula: "MUNIT(3)"), at: "M10")
        try sheet.set(Cell(.blank, formula: "MMULT(A1:B2, MINVERSE(A1:B2))"), at: "Q10")

        // Scalar reductions over matrix & statistical functions
        try sheet.set(Cell(.blank, formula: "MDETERM(A1:B2)"), at: "A4")
        try sheet.set(Cell(.blank, formula: "SUMX2MY2(D1:D3, E1:E3)"), at: "A5")
        try sheet.set(Cell(.blank, formula: "SUMX2PY2(D1:D3, E1:E3)"), at: "A6")
        try sheet.set(Cell(.blank, formula: "SUMXMY2(D1:D3, E1:E3)"), at: "A7")
        try sheet.set(Cell(.blank, formula: "SLOPE(E1:E5, D1:D5)"), at: "A8")
        try sheet.set(Cell(.blank, formula: "INTERCEPT(E1:E5, D1:D5)"), at: "A9")
        try sheet.set(Cell(.blank, formula: "RSQ(E1:E5, D1:D5)"), at: "A10")
        try sheet.set(Cell(.blank, formula: "FORECAST.LINEAR(6, E1:E5, D1:D5)"), at: "A11")
        try sheet.set(Cell(.blank, formula: "STEYX(E1:E5, D1:D5)"), at: "A12")
        try sheet.set(Cell(.blank, formula: "COVARIANCE.P(D1:D5, E1:E5)"), at: "A13")
        try sheet.set(Cell(.blank, formula: "COVARIANCE.S(D1:D5, E1:E5)"), at: "A14")
        try sheet.set(Cell(.blank, formula: "ROUND(NORM.S.INV(NORM.S.DIST(1.96, TRUE)), 6)"), at: "A15")
        try sheet.set(Cell(.blank, formula: "ROUND(BINOM.DIST(3, 5, 0.5, FALSE), 6)"), at: "A16")
        try sheet.set(Cell(.blank, formula: "ROUND(POISSON.DIST(2, 2, FALSE), 6)"), at: "A17")
        try sheet.set(Cell(.blank, formula: "ROUND(EXPON.DIST(1, 2, TRUE), 6)"), at: "A18")
        try sheet.set(Cell(.blank, formula: "ARRAYTOTEXT(A1:B2, 1)"), at: "A19")
        try sheet.set(Cell(.blank, formula: "SINGLE(42)"), at: "A20")
        try sheet.set(Cell(.blank, formula: "ROWS(RANDARRAY(3, 2, 1, 10, TRUE))"), at: "A21")

        var wb = Workbook(sheets: [sheet])
        wb.recalculate()
        let s = wb.sheets[0]

        // TOCOL & TOROW
        #expect(try s.cell(at: "G1")?.value == .number(4))
        #expect(try s.cell(at: "G2")?.value == .number(2))
        #expect(try s.cell(at: "G3")?.value == .number(1))
        #expect(try s.cell(at: "G4")?.value == .number(3))
        #expect(try s.cell(at: "G6")?.value == .number(4))
        #expect(try s.cell(at: "J6")?.value == .number(3))

        // WRAPROWS & WRAPCOLS padding
        #expect(try s.cell(at: "L3")?.value == .number(5))
        #expect(try s.cell(at: "M3")?.value == .number(0))
        #expect(try s.cell(at: "Q2")?.value == .number(0))

        // EXPAND, SORTBY, MUNIT & MMULT(A, A^-1) == I_2
        #expect(try s.cell(at: "I12")?.value == .number(-1))
        #expect(try s.cell(at: "K10")?.value == .number(11))
        #expect(try s.cell(at: "K14")?.value == .number(3))
        #expect(try s.cell(at: "M10")?.value == .number(1))
        #expect(try s.cell(at: "N11")?.value == .number(1))
        #expect(try abs((s.cell(at: "Q10")?.value.doubleValue ?? 0) - 1.0) < 1e-12)
        #expect(try abs(s.cell(at: "R10")?.value.doubleValue ?? 1) < 1e-12)
        #expect(try abs((s.cell(at: "R11")?.value.doubleValue ?? 0) - 1.0) < 1e-12)

        // Scalar reductions & statistics
        #expect(try s.cell(at: "A4")?.value == .number(10))
        #expect(try s.cell(at: "A5")?.value == .number(-69))
        #expect(try s.cell(at: "A6")?.value == .number(97))
        #expect(try s.cell(at: "A7")?.value == .number(29))
        #expect(try s.cell(at: "A8")?.value == .number(2))
        #expect(try s.cell(at: "A9")?.value == .number(1))
        #expect(try s.cell(at: "A10")?.value == .number(1))
        #expect(try s.cell(at: "A11")?.value == .number(13))
        #expect(try s.cell(at: "A12")?.value == .number(0))
        #expect(try s.cell(at: "A13")?.value == .number(4))
        #expect(try s.cell(at: "A14")?.value == .number(5))
        #expect(try s.cell(at: "A15")?.value == .number(1.96))
        #expect(try s.cell(at: "A16")?.value == .number(0.3125))
        #expect(try s.cell(at: "A17")?.value == .number(0.270671))
        #expect(try s.cell(at: "A18")?.value == .number(0.864665))
        #expect(try s.cell(at: "A19")?.value == .text("{4,2;1,3}"))
        #expect(try s.cell(at: "A20")?.value == .number(42))
        #expect(try s.cell(at: "A21")?.value == .number(3))
    }

    // MARK: - 3. [MS-XLSX] XLDAPR Dynamic Array Metadata & _xlfn./_xlws./_xlpm. Round-Trip

    @Test func xldaprMetadataGuidSingleCellRefAndXlfnQualificationRoundTrip() throws {
        var sheet = Worksheet(name: "Dynamic")
        try sheet.set("EMEA", at: "A1")
        try sheet.set("APAC", at: "A2")
        try sheet.set("EMEA", at: "A3")
        try sheet.set(10, at: "B1")
        try sheet.set(20, at: "B2")
        try sheet.set(30, at: "B3")

        // Single-cell array formula (XLOOKUP) + multi-cell spill formula (SORT(UNIQUE)) + LET(_xlpm.)
        try sheet.set(Cell(.blank, formula: "XLOOKUP(\"EMEA\", A1:A3, B1:B3, 0, 0, -1)"), at: "D1")
        try sheet.set(Cell(.blank, formula: "SORT(UNIQUE(A1:A3))"), at: "F1")
        try sheet.set(Cell(.blank, formula: "LET(val, SUM(B1:B3), val * 2)"), at: "D2")

        var wb = Workbook(sheets: [sheet])
        wb.recalculate()
        let data = try wb.data()

        let package = try OPCPackage(data: data)
        let metadataXML = try String(decoding: #require(try package.partData("/xl/metadata.xml", limits: .standard)), as: UTF8.self)
        #expect(metadataXML.contains("name=\"XLDAPR\""))
        #expect(metadataXML.contains("{bdbb8cdc-fa1e-496e-a857-3c3f30c029c3}"))

        let sheetXML = try String(decoding: #require(try package.partData("/xl/worksheets/sheet1.xml", limits: .standard)), as: UTF8.self)
        #expect(sheetXML.contains("cm=\"1\""))
        #expect(sheetXML.contains("t=\"array\" ref=\"D1:D1\""))
        #expect(sheetXML.contains("t=\"array\" ref=\"F1:F2\""))
        #expect(sheetXML.contains("_xlfn.XLOOKUP"))
        #expect(sheetXML.contains("_xlfn._xlws.SORT(_xlfn.UNIQUE"))
        #expect(sheetXML.contains("_xlfn.LET(_xlpm.val"))

        // Reopen and verify clean invariant formula strings (prefixes stripped transparently)
        let reopened = try Workbook(data: data)
        #expect(try reopened.sheets[0].cell(at: "D1")?.formula == "XLOOKUP(\"EMEA\",A1:A3,B1:B3,0,0,-1)")
        #expect(try reopened.sheets[0].cell(at: "F1")?.formula == "SORT(UNIQUE(A1:A3))")
        #expect(try reopened.sheets[0].cell(at: "D2")?.formula == "LET(val,SUM(B1:B3),val*2)")
        #expect(try reopened.sheets[0].cell(at: "D1")?.value == .number(30))
        #expect(try reopened.sheets[0].cell(at: "F1")?.value == .text("APAC"))
        #expect(try reopened.sheets[0].cell(at: "F2")?.value == .text("EMEA"))
        #expect(try reopened.sheets[0].cell(at: "D2")?.value == .number(120))
    }

    // MARK: - 4. ColumnLookupIndex Binary Search & Reverse Lookup Modes

    @Test func columnLookupIndexExactReverseBinaryAndWildcardModes() throws {
        var sheet = Worksheet(name: "Lookup")
        let keys = [10, 20, 30, 30, 50]
        let vals = ["A", "B", "C1", "C2", "E"]
        for i in 0..<keys.count {
            try sheet.set(Cell(.number(Double(keys[i]))), at: "A\(i + 1)")
            try sheet.set(Cell(.text(vals[i])), at: "B\(i + 1)")
        }
        // Descending sorted column C for searchMode = -2
        let desc = [100, 80, 60, 40, 20]
        for i in 0..<desc.count {
            try sheet.set(Cell(.number(Double(desc[i]))), at: "C\(i + 1)")
        }

        // searchMode: 1 (first), -1 (last), 2 (asc binary), -2 (desc binary); matchMode: 0, -1, 1, 2 (wildcard)
        try sheet.set(Cell(.blank, formula: "XLOOKUP(30, A1:A5, B1:B5, \"?\", 0, 1)"), at: "E1")
        try sheet.set(Cell(.blank, formula: "XLOOKUP(30, A1:A5, B1:B5, \"?\", 0, -1)"), at: "E2")
        try sheet.set(Cell(.blank, formula: "XLOOKUP(25, A1:A5, B1:B5, \"?\", -1, 2)"), at: "E3")
        try sheet.set(Cell(.blank, formula: "XLOOKUP(25, A1:A5, B1:B5, \"?\", 1, 2)"), at: "E4")
        try sheet.set(Cell(.blank, formula: "XMATCH(65, C1:C5, -1, -2)"), at: "E5")
        try sheet.set(Cell(.blank, formula: "XLOOKUP(\"C*\", B1:B5, A1:A5, 0, 2, -1)"), at: "E6")

        var wb = Workbook(sheets: [sheet])
        wb.recalculate()
        let s = wb.sheets[0]
        #expect(try s.cell(at: "E1")?.value == .text("C1"))
        #expect(try s.cell(at: "E2")?.value == .text("C2"))
        #expect(try s.cell(at: "E3")?.value == .text("B"))
        #expect(try s.cell(at: "E4")?.value == .text("C1"))
        #expect(try s.cell(at: "E5")?.value == .number(3))
        #expect(try s.cell(at: "E6")?.value == .number(30))
    }

    // MARK: - 5. SharedStringTable, DataValidation, ConditionalFormatting, PageSetup & XSD Order

    @Test func sharedStringTableValidationsConditionalFormatsPageSetupAndNegativeRotation() throws {
        var sheet = Worksheet(name: "Styled")
        try sheet.set(Cell(.text("Repeated"), style: CellStyle(textRotation: -30)), at: "A1")
        try sheet.set(Cell(.text("Repeated"), style: CellStyle(textRotation: 45)), at: "A2")
        try sheet.set(Cell(.text("  padded  ")), at: "A3")

        sheet.pageSetup = WorksheetPageSetup(
            orientation: .landscape,
            paperSize: 9,
            scale: 85,
            fitToWidth: 1,
            fitToHeight: 0,
            margins: WorksheetPageMargins(left: 0.5, right: 0.5, top: 0.6, bottom: 0.6, header: 0.25, footer: 0.25)
        )
        sheet.dataValidations = [
            DataValidation(
                ranges: [try CellRange("B1:B10")],
                type: .list,
                formula1: "\"Open,Closed\"",
                promptTitle: "Status",
                prompt: "Choose status"
            )
        ]
        sheet.conditionalFormats = [
            ConditionalFormatRule(
                ranges: [try CellRange("C1:C10")],
                type: .cellIs,
                priority: 1,
                operator: .greaterThan,
                formulas: ["100"],
                style: CellStyle(fontColor: "9C0006", backgroundColor: "FFC7CE", isBold: true)
            )
        ]
        sheet.autoFilterRange = try CellRange("A1:C10")
        sheet.mergedRanges = [try CellRange("D1:E2")]

        let wb = Workbook(sheets: [sheet], variant: .xltx)
        let bytes = try wb.data()
        let package = try OPCPackage(data: bytes)

        // SharedStringTable deduplicates "Repeated" and preserves spaces on "  padded  "
        let sstDoc = try XMLTreeParser.parse(#require(try package.partData("/xl/sharedStrings.xml", limits: .standard)))
        #expect(sstDoc.root.children(localName: "si").count == 2)

        // Verify strict ECMA-376 worksheet child element sequence
        let wsDoc = try XMLTreeParser.parse(#require(try package.partData("/xl/worksheets/sheet1.xml", limits: .standard)))
        let childNames = wsDoc.root.elementChildren.map(\.localName)
        var prevRank = -1
        for name in childNames {
            let rank = try #require(SpreadsheetSchemaOrder.worksheet[name], "Unranked worksheet element \(name)")
            #expect(rank >= prevRank, "Out-of-order worksheet child '\(name)' in \(childNames)")
            prevRank = rank
        }

        // Round-trip all properties
        let reopened = try Workbook(data: bytes)
        #expect(reopened.variant == .xltx)
        let rs = reopened.sheets[0]
        #expect(try rs.cell(at: "A1")?.style.textRotation == -30)
        #expect(try rs.cell(at: "A2")?.style.textRotation == 45)
        #expect(try rs.cell(at: "A3")?.value == .text("  padded  "))
        #expect(rs.pageSetup?.orientation == .landscape)
        #expect(rs.pageSetup?.paperSize == 9)
        #expect(rs.dataValidations.count == 1)
        #expect(rs.dataValidations[0].formula1 == "\"Open,Closed\"")
        #expect(rs.conditionalFormats.count == 1)
        #expect(rs.conditionalFormats[0].formulas == ["100"])
    }
}
