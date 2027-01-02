import Foundation
import Testing
@testable import SwiftXLSX

@Suite("Precision of sums, logarithms, statistics, regression and payments")
struct FormulaPrecisionTests {
    private static let book: Workbook = {
        var data = Worksheet(name: "Data")
        // 1 and a few units in the last place more or less.
        for (row, units) in [2.0, 7, 8, 24].enumerated() { data[row + 1, 1] = Cell(.number(1 + units * 0x1p-52)) }
        for (row, units) in [7.0, 8, 15, 16].enumerated() { data[row + 1, 2] = Cell(.number(1 - units * 0x1p-53)) }
        for (row, value) in [0.1, 0.2, -0.3].enumerated() { data[row + 1, 3] = Cell(.number(value)) }
        return Workbook(sheets: [data], definedNames: ["Difference": "Data!$A$1-1"])
    }()

    private static func value(_ formula: String) -> CellValue { book.evaluate(formula) }

    private static func number(_ formula: String) throws -> Double {
        try #require(value(formula).doubleValue, "\(formula) gave \(value(formula))")
    }

    // MARK: - Sums close to zero

    /// Recorded in Excel 16.112 for Mac.
    @Test("The last sum of a formula, and SUM everywhere, give 0 for what rounding leaves", arguments: [
        "SUM(0.1,0.2,-0.3)", "0.1+0.2-0.3", "1.1-1-0.1", "-0.5+0.4+0.1", "1.333+1.225-1.333-1.225", "(4/3-1)*3-1", "SUM(0.1,0.2)+-0.3",
        "SUM(1E15,0.1,-1E15)", "SUM(Data!C1:C3)", "SUM(Data!C1:C9)", "SUM(Data!A1,-1)*1", "ABS(SUM(Data!A1,-1))", "AVERAGE(Data!C1:C3)",
        "AVERAGEA(0.1,0.2,-0.3)", "SUBTOTAL(9,Data!C1:C3)", "AGGREGATE(9,4,Data!C1:C3)", "Data!A1-1", "Data!A2-1", "Data!B1-1",
        "1-Data!B3", "SUM(1,-Data!B3)", "INDEX(Data!A1-{1,2},1)*0+Data!A1-1",
        // The body of a function is a formula of its own.
        "LAMBDA(x,Data!A1-x)(1)", "MAP(Data!A1,LAMBDA(x,x-1))", "LET(f,LAMBDA(x,Data!A1-x),f(1))", "LET(f,LAMBDA(x,Data!A1-x),f(1)+0)"
    ])
    func roundedToZero(formula: String) {
        #expect(Self.value(formula) == .number(0))
    }

    @Test("Other sums keep what is left", arguments: [
        ("(1.1-1-0.1)", 8.32667268468867e-17), ("((4/3-1)*3-1)", -2.22044604925031e-16), ("1*(0.5-0.4-0.1)", -2.77555756156289e-17),
        ("1000.1-1000-0.1", 2.27318164292001e-14), ("SUM(1000.1,-1000,-0.1)", 2.27318164292001e-14), ("5-4.9-0.1", -3.60822483003176e-16),
        ("SUM(0.1,0.2,-0.3,0)", 5.55111512312578e-17), ("SUM(0.1,0.2,-0.3,1E-17)", 6.55111512312578e-17),
        ("SUMPRODUCT({0.1,0.2,-0.3})", 5.55111512312578e-17), ("SUMIF(Data!C1:C3,\"<>x\")", 5.55111512312578e-17),
        ("Data!A3-1", 1.77635683940025e-15), ("Data!A4-1", 5.32907051820075e-15), ("Data!B2-1", -8.88178419700125e-16),
        ("1-Data!B4", 1.77635683940025e-15), ("SUM(Data!B3,-1)", -1.66533453693773e-15), ("(Data!A1-1)*1", 4.44089209850063e-16),
        ("-(Data!A1-1)", -4.44089209850063e-16), ("ABS(Data!A1-1)", 4.44089209850063e-16), ("Data!A1-1+0", 4.44089209850063e-16),
        ("IF(TRUE,Data!A1-1)", 4.44089209850063e-16), ("SUM(Data!A1-1)", 4.44089209850063e-16),
        ("LET(x,1,Data!A1-x)", 4.44089209850063e-16),
        ("LAMBDA(x,(Data!A1-x))(1)", 4.44089209850063e-16), ("MAP(Data!A1,LAMBDA(x,LET(y,2,x-1)))", 4.44089209850063e-16)
    ] as [(String, Double)])
    func keptDifference(formula: String, excel: Double) throws {
        let result = try Self.number(formula)
        #expect(abs(result / excel - 1) < 1e-13, "\(formula) gave \(result)")
    }

    @Test("Comparisons follow the same rule") func comparisons() {
        #expect(Self.value("IF(SUM(0.1,0.2,-0.3)=0,\"zero\",\"nonzero\")") == .text("zero"))
        #expect(Self.value("IF(1.1-1-0.1=0,\"zero\",\"nonzero\")") == .text("nonzero"))
    }

    @Test("The parentheses that decide about rounding stay in the file", arguments: [
        "(SUM(B1:.B2)*0+1.1-1-0.1)", "SUM(B1:.B2)*0+1.1-1-0.1", "LAMBDA(x,(1.1-1-x))(0.1)", "LAMBDA(x,1.1-1-x)(0.1)",
        "MAP(0.1,LAMBDA(x,((1.1-1)-x)))", "LET(f,LAMBDA(x,(1.1-1-x)),f(0.1))", "(@B1*0+(1.1-1-0.1))", "-(SUM(B1:.B2)*0+1.1-1-0.1)"
    ])
    func savedParentheses(formula: String) throws {
        var book = Workbook(sheets: [Worksheet(name: "Data", rows: [[Cell(formula: formula), 1]])])
        book.recalculate()
        let first = try #require(book.sheets[0]["A1"]?.value.doubleValue)
        for _ in 0..<2 {
            book = try Workbook(data: book.data())
            book.recalculate()
            #expect(book.sheets[0]["A1"]?.value.doubleValue == first, "\(book.sheets[0]["A1"]?.formula ?? "")")
        }
        #expect((first == 0) == ["SUM(B1:.B2)*0+1.1-1-0.1", "LAMBDA(x,1.1-1-x)(0.1)"].contains(formula))
    }

    @Test("Numbers too small for rounding errors are added exactly", arguments: [
        ("SUM(5E-324)", Double.leastNonzeroMagnitude),
        ("SUM(1E-323,1E-323)", Double.leastNonzeroMagnitude * 4),
        ("SUM(1E-323,-5E-324)", Double.leastNonzeroMagnitude),
        ("SUM(-5E-324,0)", -Double.leastNonzeroMagnitude),
        ("0+5E-324", Double.leastNonzeroMagnitude),
        ("AVERAGE(1E-323,1E-323)", Double.leastNonzeroMagnitude * 2),
        ("SUM(1E-300,-9.9E-301)", 1e-300 - 9.9e-301),
        ("SUM(0.1,0.2,-0.3)", 0)
    ] as [(String, Double)])
    func subnormalSums(formula: String, expected: Double) {
        #expect(Self.value(formula) == .number(expected))
    }

    @Test("Saving a formula does not change its parentheses") func serialization() throws {
        for formula in ["@A1-1", "(@A1-1)", "LAMBDA(x,x-1)(@A1)"] {
            let parsed = try FormulaParser().parse(formula)
            if case .finalSum = parsed { Issue.record("The parser marked \(formula) for a caller other than the engine") }
        }
        #expect(ExcelNameNormalizer.qualifyFormulaForXML("@A1-(1-2)") == "_xlfn.SINGLE(A1)-(1-2)")
    }

    // MARK: - Logarithms

    @Test("LOG is exact for powers of 10 and 2") func logarithms() throws {
        for exponent in -300...300 { #expect(try Self.number("LOG(1E\(exponent))") == Double(exponent)) }
        for exponent in -50...50 { #expect(try Self.number("LOG(2^\(exponent),2)") == Double(exponent)) }
        #expect(Self.value("INT(LOG(1000))+1") == .number(4) && Self.value("INT(LOG(1E15))") == .number(15))
        #expect(abs(try Self.number("LOG(125,5)") - 3) < 1e-15)
    }

    // MARK: - Statistics

    @Test("Equal numbers have no deviation, whatever their mean rounds to", arguments: [
        "SKEW({0.1,0.1,0.1})", "SKEW.P({0.1,0.1,0.1})", "KURT({0.1,0.1,0.1,0.1})", "CORREL({0.1,0.1,0.1},{1,2,3})",
        "CORREL({1,2,3},{0.1,0.1,0.1})", "PEARSON({0.1,0.1,0.1},{1,2,3})", "RSQ({1,2,3},{0.1,0.1,0.1})", "SLOPE({1,2,3},{0.1,0.1,0.1})",
        "INTERCEPT({1,2,3},{0.1,0.1,0.1})", "STEYX({1,2,3},{0.1,0.1,0.1})", "FORECAST(1,{1,2,3},{0.1,0.1,0.1})"
    ])
    func equalNumbers(formula: String) {
        #expect(Self.value(formula) == .error(.div0))
    }

    @Test("Equal numbers have no variance", arguments: [
        "VAR.S({0.1,0.1,0.1})", "VAR.P({0.1,0.1,0.1})", "STDEV.S({0.1,0.1,0.1})", "STDEV.P({0.1,0.1,0.1})", "SLOPE({0.1,0.1,0.1},{1,2,3})",
        "COVARIANCE.P({0.1,0.1,0.1},{1,2,3})", "COVARIANCE.S({1,2,3},{0.1,0.1,0.1})", "STEYX({0.1,0.1,0.1},{1,2,3})"
    ])
    func noVariance(formula: String) {
        #expect(Self.value(formula) == .number(0))
    }

    /// Calculated with 60 digits.
    @Test("Distances, products and quotients beyond the range of a number", arguments: [
        ("COVARIANCE.P({1E-300,-1E-300},{1E308,-1E308})", 1e8), ("COVARIANCE.S({1E-300,-1E-300},{1E308,-1E308})", 2e8),
        ("CORREL({1.7E308,-1.7E308,-1.7E308},{1,2,3})", -0.8660254037844386), ("RSQ({1.7E308,-1.7E308,-1.7E308},{1,2,3})", 0.75),
        ("SLOPE({0;1E200;0},{-1E-200;0;1E-200})", 0), ("SLOPE({1E-200,2E-200,3E-200},{1E200,2E200,3E200})", 0),
        ("SLOPE({1E300,2E300},{1E-5,2E-5})", 1e305), ("SLOPE({1.7E308,-1.7E308},{1E10,-1E10})", 1.7e298),
        ("INTERCEPT({1E200,2E200,4E200},{-1E-200,0,1E-200})", 7e200 / 3), ("FORECAST(1E10,{1.7E308,-1.7E308},{1E10,-1E10})", 1.7e308),
        ("STEYX({1E200,2E200,4E200},{1,2,3})", 4.0824829046386304e199), ("STDEV.P({1.7E308,-1.7E308})", 1.7e308),
        ("SKEW({1.7E308,-1.7E308,-1.7E308})", 1.7320508075688772),
        ("STDEV.P({5E-324,1.5E-323})", Double.leastNonzeroMagnitude),
        ("VAR.P({1E200,3E200})", .nan)
    ] as [(String, Double)])
    func beyondRange(formula: String, expected: Double) throws {
        guard !expected.isNaN else { return #expect(Self.value(formula) == .error(.num)) }
        let result = try Self.number(formula)
        #expect(abs(result - expected) <= 1e-14 * abs(expected), "\(formula) gave \(result)")
    }

    @Test("Squares of very large and small numbers stay in range", arguments: [
        ("CORREL({1E200,2E200,3E200},{1,2,3})", 1), ("PEARSON({1E-200,2E-200,3E-200},{3,2,1})", -1),
        ("RSQ({1E200,2E200,3E200},{1,2,3})", 1),
        ("SLOPE({1E200,2E200,3E200},{1,2,3})", 1e200), ("SLOPE({1,2,3},{1E-200,2E-200,3E-200})", 1e200),
        ("STDEV.S({1E200,2E200,3E200})", 1e200),
        ("STDEV.P({1E-200,3E-200})", 1e-200), ("STDEV.S({1.5E308,1.6E308,1.7E308})", 1e307),
        ("SKEW({1E200,2E200,4E200})", 0.9352195295828245),
        ("KURT({1E-200,2E-200,3E-200,9E-200})", 3.014360041623309), ("FORECAST(4,{1E200,2E200,3E200},{1,2,3})", 4e200),
        ("COVARIANCE.P({1E200,2E200,3E200},{1E-200,2E-200,3E-200})", 2.0 / 3)
    ] as [(String, Double)])
    func extremeSizes(formula: String, expected: Double) throws {
        #expect(abs(try Self.number(formula) / expected - 1) < 1e-14)
    }

    // MARK: - Regression

    @Test("Large predictors that differ little have an exact fit", arguments: [1e6, 1e9, 1e11, 1e14])
    func shiftedPredictors(shift: Double) throws {
        let x = "{1;2;3;4;5}+\(shift)"
        #expect(try Self.number("INDEX(LINEST({1;2;3;4;5},\(x)),1)") == 1)
        #expect(try Self.number("INDEX(LINEST({1;2;3;4;5},\(x)),2)") == -shift)
        #expect(abs(try Self.number("INDEX(LOGEST({2;4;8;16;32},\(x)),1)") - 2) < 1e-14)
        #expect(try Self.number("TREND({1;2;3;4;5},\(x),6+\(shift))") == 6)
        #expect(abs(try Self.number("GROWTH({2;4;8;16;32},\(x),6+\(shift))") - 64) < 1e-12)
    }

    /// The statistics of a fit do not depend on where the predictor starts, except for the intercept and its error.
    @Test("LINEST gives the same statistics for a shifted predictor") func shiftedStatistics() throws {
        func statistics(_ shift: Double) throws -> [[Double?]] {
            Self.book.evaluateArray("LINEST({1.1;1.9;3.2;3.9;5.1},{1;2;3;4;5}+\(shift),TRUE,TRUE)").map { $0.map(\.doubleValue) }
        }
        let plain = try statistics(0), shifted = try statistics(1_000)
        for (row, column) in [(0, 0), (1, 0), (2, 0), (2, 1), (3, 0), (3, 1), (4, 0), (4, 1)] {
            let (a, b) = (try #require(plain[row][column]), try #require(shifted[row][column]))
            #expect(abs(a - b) <= 1e-11 * abs(a), "row \(row), column \(column): \(a), \(b)")
        }
        // Textbook formula: error of the slope times the root of the mean of x^2.
        for (values, squares) in [(plain, 11.0), (shifted, 1_006_011)] {
            let (slope, intercept) = (try #require(values[1][0]), try #require(values[1][1]))
            #expect(abs(intercept / (slope * squares.squareRoot()) - 1) < 1e-11)
        }
    }

    // MARK: - Payments

    /// Calculated with 60 digits.
    @Test("Payments for tiny rates", arguments: [
        ("PMT(1E-15,360,100000)", -277.7777777778279), ("PMT(1E-9,360,100000)", -277.77782791666965),
        ("PMT(1E-9,360,100000,5000,1)", -291.6667140208364), ("PV(1E-15,360,-100)", 35_999.9999999935),
        ("PV(1E-9,360,-100)", 35_999.99350200078), ("FV(1E-15,360,-100)", 36_000.00000000646), ("FV(1E-9,360,-100)", 36_000.00646200077),
        ("NPER(1E-15,-100,10000)", 100.00000000000504), ("NPER(1E-9,-100,10000)", 100.00000505000034),
        ("IPMT(1E-15,5,360,100000)", -9.888888888888909e-11), ("PPMT(1E-15,5,360,100000)", -277.777777777729),
        ("PPMT(1E-9,5,360,100000)", -277.7777290277806)
    ] as [(String, Double)])
    func tinyRates(formula: String, expected: Double) throws {
        let result = try Self.number(formula)
        #expect(abs(result / expected - 1) < 1e-14, "\(formula) gave \(result)")
    }

    @Test("Payments for negative rates", arguments: [
        ("PV(-0.5,60,0,-1)", 0x1p60), ("FV(-0.5,60,0,-1)", 0x1p-60), ("PMT(-0.5,60,1)", -4.336808689942018e-19),
        ("FV(-0.99,20,0,-1)", 1e-40), ("PV(-0.9,30,-1,-1)", 2.1111111111111112e30), ("FV(-1E-15,360,-100)", 35_999.99999999354),
        ("PMT(-0.01,12,1000,-500)", -34.00822386528802), ("IPMT(-0.5,1,60,1)", 0.5), ("NPER(-0.5,0,-1,0.25)", 2)
    ] as [(String, Double)])
    func negativeRates(formula: String, expected: Double) throws {
        let result = try Self.number(formula)
        #expect(abs(result / expected - 1) < 1e-13, "\(formula) gave \(result)")
    }

    @Test("Payments out of range are errors, also inside of other functions", arguments: [
        "PV(-0.5,2000,0,-1)", "FV(1,2000,-1)", "PMT(1E300,2,1E300)", "IPMT(1,2000,2000,1E300)", "PPMT(1E200,2,2,1E200)",
        "NPER(1E-300,-1E-300,1E300)", "STDEV.P(HSTACK(1,PV(-0.5,2000,0,-1)))", "STDEV.S(1,PV(-0.5,{2000,2},0,-1))",
        "CORREL(HSTACK(1,2,PV(-0.5,2000,0,-1)),{1,2,3})", "KURT(HSTACK(1,2,3,FV(1,2000,-1)))", "VAR.P(PV(-0.5,{1,2000},0,-1))",
        "FORECAST(1,HSTACK(1,FV(1,2000,-1)),{1,2})", "SUM(PV(-0.5,{1,2000},0,-1))", "MMULT(PV(-0.5,{1,2000},0,-1),{1;1})"
    ])
    func outOfRange(formula: String) {
        #expect(Self.value(formula) == .error(.num))
    }

    @Test("Deviations refuse what is no finite number", arguments: [Double.infinity, -.infinity, .nan]) func deviations(value: Double) {
        #expect(throws: ExcelError.num) { try Deviations([1, value]) }
        #expect(FormulaEvaluationEngine.computeVarianceOrStdev([1, value], sample: false, stdev: true) == .error(.num))
    }

    @Test("Forecasts far outside of the known range", arguments: [
        ("FORECAST.LINEAR(1E300,{-1E-100;1E-100},{-1E-100;1E-100})", 1e300),
        ("FORECAST.LINEAR(1E-300,{-1E100;1E100},{-1E100;1E100})", 1e-300),
        ("FORECAST.LINEAR(1E300,{7;7},{-1E-100;1E-100})", 7), ("FORECAST(-1E300,{2E-100;4E-100},{1E-100;2E-100})", -2e300),
        ("FORECAST(1.7E308,{-1;1},{-1.7E308;1.7E308})", 1),
        ("FORECAST(0,{-1E100;1E100},{-1E-200;1E-200})", 0), ("FORECAST(4,{1,2,3},{1,2,3})", 4)
    ] as [(String, Double)])
    func distantForecasts(formula: String, expected: Double) throws {
        let result = try Self.number(formula)
        #expect(abs(result - expected) <= 1e-14 * abs(expected), "\(formula) gave \(result)")
    }

    @Test("Payments for ordinary rates", arguments: [
        ("PMT(0.05/12,360,200000)", -1073.643246024278), ("FV(1,10,-1)", 1023), ("PV(1,1,0,-10)", 5), ("NPER(1,0,-1,1024)", 10),
        ("FV(-0.5,2,0,-16)", 4), ("PMT(0,4,100)", -25)
    ] as [(String, Double)])
    func ordinaryRates(formula: String, expected: Double) throws {
        #expect(abs(try Self.number(formula) / expected - 1) < 1e-13)
    }
}
