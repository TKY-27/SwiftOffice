import Testing
import SwiftXLSX

@Suite("Excel formula compatibility")
struct FormulaOracleTests {
    @Test("ACCRINT with FALSE omits whole coupons but keeps the reference period")
    func firstCoupon() {
        // Excel 16.112, with each half-year worth 50. FALSE measures from July 2021 even for earlier settlements.
        var sheet = Worksheet(name: "Bonds")
        let dates = ["2020,7,1", "2022,1,1", "2022,7,1", "2022,7,1"]
        for (index, date) in dates.enumerated() {
            let method = index == 3 ? "TRUE" : "FALSE"
            let args = "DATE(2020,1,1),DATE(2022,1,1),DATE(\(date)),0.1,1000,2,0,\(method)"
            sheet[index + 1, 1] = Cell(.blank, formula: "ACCRINT(\(args))")
        }
        var workbook = Workbook(sheets: [sheet])
        workbook.recalculate()
        #expect((1...4).map { workbook.sheets[0][$0, 1]?.value } == [.number(-100), .number(50), .number(100), .number(250)])
    }

    @Test("Excel serial weekdays include the fictitious leap day only under the 1900 system")
    func serialWeekdays() {
        var sheet = Worksheet(name: "Calendar")
        let formulas = ["WEEKDAY(1)", "WEEKDAY(59)", "WEEKDAY(60)", "WEEKDAY(61)", "DAY(60)", "DATE(1904,1,1)"]
        for (index, formula) in formulas.enumerated() { sheet[index + 1, 1] = Cell(.blank, formula: formula) }
        for uses1904 in [false, true] {
            var workbook = Workbook(sheets: [sheet], uses1904DateSystem: uses1904)
            workbook.recalculate()
            let expected: [Double] = uses1904 ? [7, 2, 3, 4, 1, 0] : [1, 3, 4, 5, 29, 1462]
            #expect((1...6).compactMap { workbook.sheets[0][$0, 1]?.value } == expected.map(CellValue.number))
        }
    }
}

extension FormulaOracleTests {
    @Test("ACCRINT with an empty first-interest cell uses the NASD interval between issue and settlement")
    func emptyFirstCoupon() {
        // LibreOffice's Accrint.xls H5 cache and formulas 1.3.4 both give 936/360 years.
        let workbook = Workbook(sheets: [Worksheet(name: "Bonds")])
        let formula = "ACCRINT(DATE(2009,1,28),B5,DATE(2011,9,4),0.1,11325,4,0)"
        #expect(workbook.evaluate(formula) == .number(2944.5))
    }
}

extension FormulaOracleTests {
    @Test("Literal coercion, cell types, escaped wildcards and errors survive recalculation")
    func mixedArguments() {
        var sheet = Worksheet(name: "Mixed")
        let inputs: [CellValue] = [.number(3), .text("2"), .boolean(true), .blank, .text("A*"), .text("ab"), .error(.na)]
        for (index, input) in inputs.enumerated() { sheet[index + 1, 1] = Cell(input) }
        let book = Workbook(sheets: [sheet])
        #expect(book.evaluate(#"sum(TRUE,"2",3)"#) == .number(6))
        #expect(book.evaluate("sum(A1:A6)") == .number(3))
        #expect(book.evaluate("count(A1:A7)") == .number(1))
        #expect(book.evaluate("countblank(A1:A7)") == .number(1))
        #expect(book.evaluate("sum(A1:A7)") == .error(.na))
        #expect(book.evaluate(#"countif(A1:A7,"a~*")"#) == .number(1))
        #expect(book.evaluate(#"countif(A1:A7,"a?")"#) == .number(2))
        #expect(book.evaluate("_xlfn.let(sum,lambda(x,x*2),sum(7))") == .number(14))
        #expect(book.evaluate("sum(7)") == .number(7))
    }

    @Test("Small distribution tails agree with scipy.stats without cancellation")
    func tails() throws {
        let book = Workbook(sheets: [Worksheet(name: "Tails")])
        let cases = [
            ("NORM.S.DIST(-8,TRUE)", 6.22096057427174e-16),
            ("T.DIST.RT(10,100)", 4.9508444922970646e-17),
            ("CHISQ.DIST.RT(100,5)", 5.285148360943219e-20),
            ("F.DIST.RT(20,4,80)", 1.9099388737231493e-11)
        ]
        for (formula, expected) in cases {
            let result = try #require(book.evaluate(formula).doubleValue)
            #expect(abs(result / expected - 1) < 1e-12)
        }
    }
}

extension FormulaOracleTests {
    @Test("Workbook-qualified names and add-ins cannot bind to a local name or built-in")
    func externalNamesAndIntersection() throws {
        let book = Workbook(sheets: [Worksheet(name: "Data", rows: [[2, 5]])], definedNames: ["Tax": "1"])
        let parser = FormulaParser()
        #expect(book.evaluate("[0]!Tax") == .number(1))
        _ = try parser.parse("[1]!Tax")
        _ = try parser.parse("[1]!SUM(1,2)")
        #expect(book.evaluate("[1]!Tax") == .error(.ref))
        #expect(book.evaluate("[1]!SUM(1,2)") == .error(.ref))
        #expect(book.evaluate(#"SUM(INDIRECT("A1:B1") INDIRECT("B1"))"#) == .number(5))
    }

    @Test("A saved value survives when its formula needs an unknown function or another workbook")
    func savedValuesOfUncalculableFormulasAreKept() throws {
        var sheet = Worksheet(name: "S")
        sheet["A1"] = Cell(.number(44_255), formula: "com.sun.star.sheet.addin.Analysis.getEomonth(B1,1)")
        sheet["A2"] = Cell(.number(7), formula: "[1]Other!A1")
        sheet["A3"] = Cell(.number(9), formula: "IFERROR(VENDORFUNCTION(1),0)")
        sheet["A4"] = Cell(.number(0), formula: "A1+A2")
        sheet["A5"] = Cell(.number(1), formula: "IF(TRUE,2,VENDORFUNCTION(1))")
        sheet["A6"] = Cell(.blank, formula: "VENDORFUNCTION(1)")
        var book = Workbook(sheets: [sheet])
        book.recalculate()
        let values = (1...6).map { book.sheets[0][$0, 1]?.value }
        #expect(values == [.number(44_255), .number(7), .number(9), .number(44_262), .number(2), .error(.name)])
    }
}

extension FormulaOracleTests {
    @Test func externalNamesAndReferencesKeepSavedResults() {
        var sheet = Worksheet(name: "S")
        let formulas = [
            "[1]!Rate", "[1]Other!Rate", "[1]!SUM(1,2)", "IFERROR('[Book.xlsx]Other'!Rate,0)",
            #"INDIRECT("[1]Other!R1C1",FALSE)"#, "SUM('[1]Jan:Mar'!A1)"
        ]
        for (index, formula) in formulas.enumerated() {
            sheet[index + 1, 1] = Cell(.number(7), formula: formula)
        }
        sheet["B1"] = Cell(.number(7), formula: "[0]!Rate")
        sheet["B2"] = Cell(.number(7), formula: "[0]S!B1")
        sheet["B3"] = Cell(.number(7), formula: "[0]Missing!B1")
        sheet["B4"] = Cell(.number(7), formula: "IF(TRUE,2,[1]!Rate)")
        var book = Workbook(sheets: [sheet], definedNames: ["Rate": "3"])
        book.recalculate()
        for row in 1...formulas.count {
            #expect(book.sheets[0][row, 1]?.value == .number(7))
        }
        #expect(book.sheets[0]["B1"]?.value == .number(3))
        #expect(book.sheets[0]["B2"]?.value == .number(3))
        #expect(book.sheets[0]["B3"]?.value == .error(.ref))
        #expect(book.sheets[0]["B4"]?.value == .number(2))
    }

    @Test func iterativeCalculationRespectsSavedAndAbsentResults() {
        var sheet = Worksheet(name: "S")
        sheet["A1"] = Cell(.number(7), formula: "VENDORFUNCTION(1)")
        sheet["A2"] = Cell(.number(8), formula: "[1]Other!A1")
        sheet["A3"] = Cell(formula: "VENDORFUNCTION(1)")
        sheet["A4"] = Cell(.error(.na), formula: "VENDORFUNCTION(1)")
        sheet["A5"] = Cell(formula: "A1+A2")
        sheet["A6"] = Cell(.number(9), formula: "IF(TRUE,2,VENDORFUNCTION(1))")
        var book = Workbook(sheets: [sheet])
        book.recalculate(options: FormulaEvaluationOptions(iterativeCalculation: .init()))
        let values = (1...6).map { book.sheets[0][$0, 1]?.value }
        #expect(values == [.number(7), .number(8), .error(.name), .error(.na), .number(15), .number(2)])
    }

    @Test(arguments: [false, true])
    func uncalculableSpillSurvivesRecalculation(iterative: Bool) throws {
        var sheet = Worksheet(name: "S")
        sheet["B1"] = Cell(formula: "SEQUENCE(2,2)")
        var book = Workbook(sheets: [sheet])
        book.recalculate()
        book.sheets[0]["B1"]?.formula = "VENDORFUNCTION(1)"
        book.sheets[0]["A1"] = Cell(formula: "SUM(B1#)")
        book.sheets[0]["D1"] = Cell(formula: "C2+1")
        book = try Workbook(data: book.data())
        let options = FormulaEvaluationOptions(iterativeCalculation: iterative ? .init() : nil)
        book.recalculate(options: options)
        let saved = try Workbook(data: book.data()).sheets[0]
        #expect(saved["B1"]?.value == .number(1))
        #expect(try saved["B1"]?.spillTargetRange == CellRange("B1:C2"))
        #expect(saved["C2"]?.isSpilledValue == true)
        #expect(saved["C2"]?.value == .number(4))
        #expect(saved["A1"]?.value == .number(10))
        #expect(saved["D1"]?.value == .number(5))

        book.sheets[0]["B1"]?.formula = "42"
        book.recalculate(options: options)
        #expect((book.sheets[0]["C2"]?.value ?? .blank) == .blank)
        #expect(book.sheets[0]["C2"]?.isSpilledValue != true)
        #expect(book.sheets[0]["D1"]?.value == .number(1))
    }
}

extension FormulaOracleTests {
    @Test func neighboringExcelBoundaries() {
        let book = Workbook(sheets: [Worksheet(name: "S")])
        // [MS-OI29500] 2.1.1075(d). The issue date must precede settlement.
        #expect(book.evaluate("YIELDMAT(39522,39755,39522,0.0625,100,1)") == .error(.num))
        #expect(book.evaluate("BETA.DIST(1,3,1,FALSE,-2,2)") == .error(.num))
        #expect(book.evaluate("BETA.DIST(0,3,1,FALSE,-2,2)").doubleValue.map { abs($0 - 0.1875) < 1e-12 } == true)
        #expect(book.evaluate("CONVERT(1,\"us_acre\",\"m^2\")").doubleValue.map { abs($0 - 4_046.87261) < 1e-5 } == true)
        #expect(book.evaluate("DAYS360(59,60)") == .number(1))
        #expect(book.evaluate("DAYS360(60,91)") == .number(30))
        #expect(book.evaluate("DAYS360(60,60)") == .number(-1))
        #expect(book.evaluate(#"VALUE("1:120:30")"#) == .number(10_830.0 / 86_400))
        #expect(book.evaluate(#"VALUE("1:60 PM")"#) == .error(.value))
        #expect(book.evaluate(#"UPPER("άέήίόύώϊϋἀὀὰ")"#) == .text("ΑΕΗΙΟΥΩΪΫἀὀὰ"))
        #expect(book.evaluate(#"LOWER("ẞὈἈΆᾺῼΑΒΓ")"#) == .text("ẞὈἈάᾺῼαβγ"))
        #expect(book.evaluate("SMALL({3,1,2},1.5)") == .number(1))
        #expect(book.evaluate("AMORDEGRC(1000,39000,39300,0,1E20,1E-25,1)") == .error(.num))
        #expect(book.evaluate("1234567890123456-1234567890123450") == .number(0))
        #expect(book.evaluate("CONVERT(1,\"m^3\",\"cm3\")").doubleValue.map { abs($0 - 1e6) < 1e-8 } == true)
        #expect(book.evaluate("MROUND(7.05,0.1)").doubleValue.map { abs($0 - 7.1) < 1e-12 } == true)
        for name in ["SIN", "COS", "TAN", "SEC", "CSC", "COT"] {
            #expect(book.evaluate("\(name)(-134217728)") == .error(.num))
            #expect(book.evaluate("\(name)(134217727)").doubleValue != nil)
        }
        #expect(book.evaluate("NETWORKDAYS.INTL(1,5,\"1111111\")") == .number(0))
        #expect(book.evaluate("WORKDAY.INTL(1,5,\"1111111\")") == .error(.value))
        #expect(book.evaluate("VALUE(\"-2 1/4\")") == .number(-2.25))
        #expect(book.evaluate("VALUE(\"1 1/0\")") == .error(.value))
    }
}
