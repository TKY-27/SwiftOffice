import Foundation
import SwiftOfficeCore
import Testing
@testable import SwiftXLSX

/// All numbers were calculated by Excel 16.112.1. Its search for the smoothing factors can stop early, so these series are some
/// for which it found the best ones; for the same factors, all results agree.
@Suite("Exponential smoothing as in Excel")
struct ForecastFunctionTests {
    private static let sixMonths = [
        53.38, 46.56, 59.34, 40.66, 50.92, 48.35, 57.94, 54.3, 58.18, 38.57, 50.11, 49.33, 56.34, 55.06, 54.96, 44.35, 54.95, 46.77,
        55.45, 55.14, 55.69, 40.65, 50.04, 52.43, 60.33, 56.4, 58.09, 47.27, 54.22, 51.32, 64.47, 53.38, 59.08, 50.65, 51.69, 51.68
    ]
    private static let quarters = [
        41.86, 49.54, 44.36, 41.26, 42.98, 49.62, 44.32, 41.76, 43.07, 49.63, 44.05, 42.4, 42.59, 49.77, 44.23, 41.97, 43.52, 49.9, 44.02,
        42, 42.72, 49.77, 43.87, 41.61
    ]
    private static let pairs = [51.07, 49.64, 51.54, 49.93, 50.55, 49.48, 50.68, 48.96]
    private static let short = [10.0, 20, 30, 40, 12, 23, 31, 44, 15, 24, 35, 47, 16, 28, 38, 50]

    private static func book(_ values: [Double], times: [Double]? = nil) -> Workbook {
        var sheet = Worksheet(name: "S")
        for (index, value) in values.enumerated() {
            sheet[index + 1, 1] = Cell(.number(value))
            sheet[index + 1, 2] = Cell(.number(times?[index] ?? Double(index + 1)))
        }
        return Workbook(sheets: [sheet])
    }

    private static func value(_ formula: String, _ values: [Double], times: [Double]? = nil) -> CellValue {
        let area = "A1:A\(values.count),B1:B\(values.count)"
        return book(values, times: times).evaluate(formula.replacing("#", with: area), onSheetAt: 0)
    }

    private static func number(_ formula: String, _ values: [Double], times: [Double]? = nil) -> Double {
        guard case .number(let number) = value(formula, values, times: times) else { return .nan }
        return number
    }

    private static func isNear(_ value: Double, _ expected: Double) -> Bool { abs(value - expected) <= 2e-8 * max(1, abs(expected)) }

    @Test(arguments: [
        (sixMonths, 6, [0.002, 0.001, 0.125, 0.311019175, 0.044161577, 2.356849216, 2.999848737, 1],
         [61.109947783, 57.713605772, 62.22065015], [5.260489851, 5.260513523, 5.307164274]),
        (quarters, 4, [0.501, 0.001, 0.001, 0.062635195, 0.006115032, 0.269286599, 0.326516538, 1],
         [42.734690013, 49.521194243, 42.786463186], [0.743863641, 0.832331229, 1.055936643]),
        (pairs, 2, [0.251, 0.001, 0.001, 0.169716943, 0.004595604, 0.2315424, 0.316045058, 1],
         [50.343604681, 48.880843881, 50.113257689], [0.619436931, 0.638802576, 0.657893347])
    ])
    func seasonsAgreeWithExcel(values: [Double], season: Int, statistics: [Double], forecasts: [Double], widths: [Double]) {
        for (index, expected) in statistics.enumerated() {
            #expect(Self.isNear(Self.number("FORECAST.ETS.STAT(#,\(index + 1),\(season))", values), expected), "statistic \(index + 1)")
        }
        for (step, (forecast, width)) in zip([1, 2, season + 1], zip(forecasts, widths)) {
            let time = values.count + step
            #expect(Self.isNear(Self.number("FORECAST.ETS(\(time),#,\(season))", values), forecast), "step \(step)")
            #expect(Self.isNear(Self.number("FORECAST.ETS.CONFINT(\(time),#,0.95,\(season))", values), width), "step \(step)")
        }
    }

    @Test func aSeriesWithoutSeasonsAgreesWithExcel() {
        let values = [5.0, 7, 6, 8, 9, 11, 10, 12, 13, 15]
        #expect(Self.isNear(Self.number("FORECAST.ETS(11,#,0)", values), 15.3002804))
        #expect(Self.number("FORECAST.ETS.STAT(#,3,0)", values) == 0)
        #expect(Self.isNear(Self.number("FORECAST.ETS.STAT(#,7,0)", values), 0.696640782746))
        #expect(Self.isNear(Self.number("FORECAST.ETS.CONFINT(15,#,0.95,0)", values), 1.3654495548))
        #expect(Self.number("FORECAST.ETS(17,#)", [Double](repeating: 7, count: 16)) == 7)
        #expect(Self.number("FORECAST.ETS(3,#)", [10, 20]) == 30 && Self.number("FORECAST.ETS(4,#)", [10, 20, 30]) == 40)
    }

    @Test func timesBetweenAndBeforeThePoints() {
        let whole = [16, 17, 18, 21].map { Self.number("FORECAST.ETS(\($0),#,4)", Self.short) }
        #expect(Self.isNear(Self.number("FORECAST.ETS(17.5,#,4)", Self.short), (whole[1] + whole[2]) / 2))
        #expect(Self.isNear(Self.number("FORECAST.ETS(16.5,#,4)", Self.short), (whole[0] + whole[1]) / 2))
        let slope = (whole[3] - whole[1]) / 4
        #expect(Self.isNear(Self.number("FORECAST.ETS(5,#,4)", Self.short), whole[1] - 12 * slope), "back along the same line")
        #expect(Self.isNear(Self.number("FORECAST.ETS.CONFINT(17,#,0.5,4)", Self.short) / Self.number("FORECAST.ETS.CONFINT(17,#,0.95,4)",
                                                                                                          Self.short), 0.344133746))
    }

    /// Excel takes points that stand one month apart as even, although months are not equally long.
    @Test func monthsAreEvenSteps() {
        let starts = [
            43_831.0, 43_862, 43_891, 43_922, 43_952, 43_983, 44_013, 44_044, 44_075, 44_105,
            44_136, 44_166, 44_197, 44_228, 44_256, 44_287
        ]
        let next = Self.number("FORECAST.ETS(17,#,4)", Self.short), second = Self.number("FORECAST.ETS(18,#,4)", Self.short)
        #expect(Self.number("FORECAST.ETS(44317,#,4)", Self.short, times: starts) == next)
        #expect(Self.number("FORECAST.ETS(44348,#,4)", Self.short, times: starts) == second)
        #expect(Self.isNear(Self.number("FORECAST.ETS(44331,#,4)", Self.short, times: starts), next + (second - next) * 14 / 31))
        #expect(Self.number("FORECAST.ETS.STAT(#,8,4)", Self.short, times: starts) == 31)
        let ends = starts.dropFirst().map { $0 - 1 } + [44_316]
        #expect(Self.isNear(Self.number("FORECAST.ETS(44347,#,4)", Self.short, times: ends), next + (second - next) / 31))
    }

    @Test func pointsCanBeMissingTwiceOrUnsorted() {
        let gaps: [Double] = (1...18).map { Double($0) }.filter { $0 != 5 && $0 != 11 }
        var filled = Self.short, zeros = Self.short
        filled.insert((Self.short[3] + Self.short[4]) / 2, at: 4)
        filled.insert((Self.short[8] + Self.short[9]) / 2, at: 10)
        zeros.insert(0, at: 4)
        zeros.insert(0, at: 10)
        #expect(Self.number("FORECAST.ETS(19,#,4)", Self.short, times: gaps) == Self.number("FORECAST.ETS(19,#,4)", filled))
        #expect(Self.number("FORECAST.ETS(19,#,4,0)", Self.short, times: gaps) == Self.number("FORECAST.ETS(19,#,4)", zeros))

        let twice: [Double] = [1.0, 2.0, 2.0] + (3...15).map { Double($0) }
        for (aggregation, value) in [(1, 25.0), (2, 2), (3, 2), (4, 30), (5, 25), (6, 20), (7, 50)] {
            var merged = Self.short
            // A count applies to every point.
            if aggregation == 2 || aggregation == 3 { merged = [Double](repeating: 1, count: 16) }
            merged.replaceSubrange(1...2, with: [value])
            #expect(Self.number("FORECAST.ETS(16,#,4,1,\(aggregation))", Self.short, times: twice)
                == Self.number("FORECAST.ETS(16,#,4)", merged), "aggregation \(aggregation)")
        }
        let turned = Array(Self.short.reversed()), times: [Double] = (1...16).reversed().map { Double($0) }
        #expect(Self.number("FORECAST.ETS(17,#,4)", turned, times: times) == Self.number("FORECAST.ETS(17,#,4)", Self.short))
    }

    @Test func seasonsAreFound() {
        for (values, season) in [(Self.sixMonths, 6), (Self.quarters, 4), (Self.pairs, 2), (Self.short, 4)] {
            #expect(Self.number("FORECAST.ETS.SEASONALITY(#)", values) == Double(season))
            #expect(Self.number("FORECAST.ETS(99,#)", values) == Self.number("FORECAST.ETS(99,#,\(season))", values))
        }
        #expect(Self.number("FORECAST.ETS.SEASONALITY(#)", (1...20).map { Double($0) * 3 }) == 0, "a straight line")
    }

    @Test(arguments: [
        ("FORECAST.ETS(17,#,-1)", ExcelError.num), ("FORECAST.ETS(17,#,2.7)", .num), ("FORECAST.ETS(17,#,4,2)", .num),
        ("FORECAST.ETS(17,#,4,1,0)", .num), ("FORECAST.ETS(17,#,4,1,8)", .num), ("FORECAST.ETS.STAT(#,0)", .num),
        ("FORECAST.ETS.STAT(#,9)", .num), ("FORECAST.ETS.STAT(#,8.9)", .num), ("FORECAST.ETS(17,#,8785)", .num),
        ("FORECAST.ETS(17,#,1E+300)", .num), ("FORECAST.ETS.CONFINT(17,#,-0.1,4)", .num),
        ("FORECAST.ETS(17,A1:A16,B1:B15)", .na), ("FORECAST.ETS(\"x\",#)", .value),
        ("FORECAST.ETS(17,#,\"a\")", .value), ("FORECAST.ETS(2,A1,B1)", .div0), ("FORECAST.ETS.CONFINT(17,#,1,4)", .num),
        ("FORECAST.ETS.CONFINT(16,#,0.95,4)", .num)
    ])
    func errorsAreThoseOfExcel(formula: String, error: ExcelError) {
        #expect(Self.value(formula, Self.short) == .error(error))
    }

    @Test func damagedTimelinesAreErrors() {
        #expect(Self.value("FORECAST.ETS(17,#)", Self.short, times: [Double](repeating: 1, count: 16)) == .error(.num))
        let sparse = [1.0, 2, 3, 4, 10, 11, 12, 20, 21, 22, 23, 30, 31, 32, 33, 34]
        #expect(Self.value("FORECAST.ETS(35,#,4)", Self.short, times: sparse) == .error(.num), "more than 30 percent are missing")
        #expect(Self.value("FORECAST.ETS(3,#)", [1, 2, 3], times: [0, 1e-9, 1e300]) == .error(.num))
        #expect(Self.value("FORECAST.ETS(1E+300,#)", Self.short) == .error(.num))
    }

    private static let eight = [3.0, 5, 4, 8, 7, 9, 12, 10]

    /// Steps count back from the last point, and points that come to the same one are combined.
    @Test(arguments: [
        ([1, 2, 3, 4.5, 5, 6, 7, 8], "FORECAST.ETS(9,#,0)", 12.5866626), ([1, 2, 3, 4.5, 5, 6, 7, 8], "FORECAST.ETS(9,#,0,0)", 12.4866484),
        ([1, 2, 3, 4, 5, 6.5, 7.5, 8], "FORECAST.ETS(10,#,0)", 12.3362282),
        ([1, 2, 3, 4, 5, 6, 7, 8.4], "FORECAST.ETS(10.4,#,0)", 13.5098916),
        ([1, 2, 4, 6, 8, 10, 12, 14], "FORECAST.ETS(30,#,0)", 21.4968534), ([1, 2, 3, 4, 5, 6, 7.1, 8], "FORECAST.ETS(9,#,0)", 12.3419118),
        ([1, 2, 4, 6, 7, 9, 10, 11], "FORECAST.ETS(12,#,0)", 11.5557995), ([1, 2, 4, 6, 7, 9, 10, 11], "FORECAST.ETS.STAT(#,8,0)", 1)
    ])
    func pointsBetweenTheStepsAgreeWithExcel(times: [Double], formula: String, expected: Double) {
        #expect(abs(Self.number(formula, Self.eight, times: times) - expected) < 1e-7)
    }

    /// Excel combines the first two points too. Its forecast for the mean is 9.109, because it stops at other factors.
    @Test func irregularStepsAreAligned() {
        let times = [1.0, 2, 4, 6, 8]
        #expect(Self.number("FORECAST.ETS(9,#,0)", times, times: times) == Self.number("FORECAST.ETS(4.5,#,0)", [1.5, 4, 6, 8]))
        #expect(Self.isNear(Self.number("FORECAST.ETS(9,#,0,1,4)", times, times: times), 9), "the largest of the two is on the line")
        #expect(Self.number("FORECAST.ETS.STAT(#,8,0)", times, times: times) == 2)
    }

    /// Three of ten are already too many.
    @Test(arguments: [[1, 2, 4, 5, 7, 8, 10], [1, 2, 4, 7], [1, 1.3, 2.1, 4, 5.7, 8]])
    func timelinesWithManyGapsAreErrors(times: [Double]) {
        #expect(Self.value("FORECAST.ETS(11,#,0)", times, times: times) == .error(.num))
    }

    /// Also far away, and where Excel does not do what its help says.
    @Test func limitsAgreeWithExcel() {
        #expect(Self.number("FORECAST.ETS.CONFINT(9,#,0,0)", Self.eight) == 0)
        #expect(abs(Self.number("FORECAST.ETS.CONFINT(1E+6,#,0.95,0)", Self.eight) / 1_301_183.93 - 1) < 1e-8)
        #expect(abs(Self.number("FORECAST.ETS.CONFINT(1E+9,#,0.95,0)", Self.eight) / 4.1147e10 - 1) < 1e-4)
        #expect(abs(Self.number("FORECAST.ETS(1E+9,#,0)", Self.eight) / 1_167_979_784 - 1) < 1e-8)
        #expect(abs(Self.number("FORECAST.ETS.CONFINT(9,#,0.95,8762)", Self.eight) - 2.25373865) < 1e-7)
        #expect(Self.number("FORECAST.ETS(9,#,8784)", Self.eight) == Self.number("FORECAST.ETS(9,#,0)", Self.eight))
    }

    @Test(arguments: ["FORECAST.ETS(17,#)", "FORECAST.ETS(17,#,0)", "FORECAST.ETS.CONFINT(17,#)", "FORECAST.ETS.STAT(#,5)"])
    func hugeValuesAreErrors(formula: String) {
        #expect(Self.value(formula, (0..<16).map { $0.isMultiple(of: 2) ? 1e308 : -1e308 }) == .error(.num))
    }

    /// The closed form gives the same as adding up all steps.
    @Test func intervalsAreTheSumOverTheirSteps() throws {
        let model = try ExponentialSmoothing(Self.sixMonths, seasonLength: 6), factors = model.factors
        var variance = 1.0
        for step in 1...40 {
            #expect(Self.isNear(model.deviation(step) / model.deviation(1), variance.squareRoot()), "step \(step)")
            let weight = factors.level + factors.trend * Double(step) + (step.isMultiple(of: 6) ? factors.season : 0)
            variance += weight * weight
        }
    }

    /// A search for the season of 2,000 values takes 1.6 million steps, which have to count before they are done.
    @Test func longSeriesUseTheWorkOfTheWorkbook() {
        var book = Self.book((0..<2_000).map { Double($0 % 7) })
        for row in 1...20 { book.sheets[0][row, 3] = Cell(formula: "FORECAST.ETS(\(2_000 + row),A1:A2000,B1:B2000)") }
        func numbers(_ work: Int) -> Int {
            let cells = book.withMissingResults(workLimit: work).sheets[0]
            return (1...20).count { if case .number = cells[$0, 3]?.value { true } else { false } }
        }
        #expect(numbers(1_000_000) == 0 && (1...3).contains(numbers(5_000_000)) && numbers(200_000_000) == 20)
    }

    /// Excel on a Mac has `YEN` only in files. There, `DOLLAR` gives these texts where the region is Japan.
    @Test(arguments: [
        ("YEN(1234.567)", "¥1,235"), ("YEN(-1234.567)", "¥-1,235"), ("YEN(1234.567,-2)", "¥1,200"), ("YEN(-1234.567,2)", "¥-1,234.57"),
        ("YEN(0.4,0)", "¥0"), ("YEN(-0.001)", "¥-0"), ("YEN(1234567.891,1)", "¥1,234,567.9")
    ])
    func yen(formula: String, expected: String) {
        #expect(Self.value(formula, [1]) == .text(expected))
    }

    /// Measured in Excel: numbers that are too large after rounding, and texts that do not fit into 255 letters.
    @Test(arguments: [
        "YEN(1.79E+308,-308)", "FIXED(1.79E+307,-307)", "FIXED(9E+307,-308)", "DOLLAR(9E+307,-308)", "FIXED(1E+200,0)", "FIXED(1E+150,127)"
    ])
    func textsOfHugeNumbersAreErrors(formula: String) {
        #expect(Self.value(formula, [1]) == .error(.value))
    }

    @Test func longTextsThatFitAreKept() {
        #expect(Self.number("LEN(FIXED(1E+100,0))", [1]) == 134 && Self.number("LEN(FIXED(1,127))", [1]) == 129)
    }

    @Test func yenRefusesWhatDollarRefuses() {
        #expect(Self.value("YEN(\"x\")", [1]) == .error(.value) && Self.value("YEN(1,128)", [1]) == .error(.value))
        #expect(Self.value("YEN(1/0)", [1]) == .error(.div0))
        #expect(Self.value("DOLLAR(-1234.567)", [1]) == .text("($1,234.57)"))
    }
}
