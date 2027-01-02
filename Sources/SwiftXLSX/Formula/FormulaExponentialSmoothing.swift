import Foundation
import SwiftOfficeCore

/// Exponential smoothing with an additive error, trend and season (AAA), as `FORECAST.ETS` uses it.
///
/// The recursion, the start values, the confidence intervals and the statistics were measured in Excel 16.112 and agree with it
/// for the same smoothing factors. Excel looks for the factors in few steps and can stop before the best ones. Here they are the
/// best of those that Excel stops at, so forecasts can differ a little.
struct ExponentialSmoothing {
    /// How strongly the level, the trend and the seasons follow a new value.
    struct Factors: Equatable {
        let level: Double
        let trend: Double
        let season: Double
    }

    let values: [Double]
    let seasonLength: Int
    let factors: Factors
    /// The distance between each value and its forecast from those before it.
    let errors: [Double]
    private let level: Double
    private let trend: Double
    /// The season of the first value and those after it.
    private let seasons: [Double]
    /// The mean of the squared errors.
    private let variance: Double

    /// The hours of a leap year. Excel 16.112 refuses longer seasons, although its help says 8,760.
    static let longestSeason = 8_784

    /// A `seasonLength` of 1 is a series without seasons. So is one that is shorter than most of two seasons. Values whose squares
    /// are too large for a number give `#NUM!`.
    init(_ values: [Double], seasonLength: Int) throws(ExcelError) {
        let length = seasonLength > 1 && values.count * 4 >= seasonLength * 7 ? seasonLength : 1
        let seasons = length > 1 ? Self.startSeasons(of: values, length: length) : [0]
        let rest = values.indices.map { values[$0] - seasons[$0 % length] }
        let slope = Self.line(through: rest).slope
        var best: (sum: Double, factors: Factors, run: Run)?
        for factors in length > 1 ? Self.seasonalFactors : Self.plainFactors {
            let run = Run(values, factors: factors, level: rest[0] - slope, trend: slope, seasons: seasons)
            let sum = run.errors.reduce(0) { $0 + $1 * $1 }
            if sum.isFinite, best.map({ sum < $0.sum * (1 - 1e-12) }) ?? true { best = (sum, factors, run) }
        }
        guard let (sum, factors, run) = best, sum.isFinite, run.level.isFinite, run.trend.isFinite,
              run.seasons.allSatisfy(\.isFinite) else { throw .num }
        (self.values, self.seasonLength, self.factors) = (values, length, factors)
        (errors, level, trend, self.seasons) = (run.errors, run.level, run.trend, run.seasons)
        variance = Self.mean(run.errors.map { $0 * $0 })
    }

    private struct Run {
        var errors: [Double] = []
        var level: Double
        var trend: Double
        var seasons: [Double]

        init(_ values: [Double], factors: Factors, level: Double, trend: Double, seasons: [Double]) {
            (self.level, self.trend, self.seasons) = (level, trend, seasons)
            errors.reserveCapacity(values.count)
            for (index, value) in values.enumerated() {
                let place = index % seasons.count
                let error = value - self.level - self.trend - self.seasons[place]
                errors.append(error)
                self.level += self.trend + factors.level * error
                self.trend += factors.trend * error
                self.seasons[place] += factors.season * error
            }
        }
    }

    fileprivate static let plainFactors = factors(
        levels: [0.002, 0.1, 0.126, 0.25, 0.5, 0.75, 0.9, 0.998], trends: [0.001, 0.099, 0.249, 0.499], seasons: [0]
    )
    fileprivate static let seasonalFactors = factors(
        levels: [0.002, 0.126, 0.251, 0.501, 0.751, 0.9, 0.998], trends: [0.001, 0.25, 0.499], seasons: [0.001, 0.099, 0.125, 0.249, 0.499]
    )

    private static func factors(levels: [Double], trends: [Double], seasons: [Double]) -> [Factors] {
        var result: [Factors] = []
        for level in levels {
            for trend in trends where trend < level {
                for season in seasons where season < 1 - level + 1e-9 {
                    result.append(Factors(level: level, trend: trend, season: season))
                }
            }
        }
        return result
    }

    private static func mean(_ values: some Collection<Double>) -> Double {
        let count = Double(values.count)
        return values.reduce(0) { $0 + $1 / count }
    }

    /// The straight line through values at 1, 2, 3 and so on.
    private static func line(through values: [Double]) -> (start: Double, slope: Double) {
        guard values.count > 1 else { return (values.first ?? 0, 0) }
        let middle = Double(values.count + 1) / 2, mean = mean(values)
        var (products, squares) = (0.0, 0.0)
        for (index, value) in values.enumerated() {
            let distance = Double(index + 1) - middle
            products += distance * (value - mean)
            squares += distance * distance
        }
        return (mean - products / squares * middle, products / squares)
    }

    /// How far each place of a season lies above or below the mean of two seasons, in at most the first three seasons.
    private static func startSeasons(of values: [Double], length: Int) -> [Double] {
        var sums = [Double](repeating: 0, count: length), counts = sums
        if values.count >= 4 * length {
            let used = min(3, values.count / length - 2), shift = length / 2 - 1
            var window = values[..<(2 * length)].reduce(0, +)
            for index in 0..<used * length {
                sums[(index + shift) % length] += values[index + shift] - window / Double(2 * length)
                counts[(index + shift) % length] += 1
                window += values[index + 2 * length] - values[index]
            }
        } else {
            // shortcut: Excel has a rule of its own for fewer than four seasons, which is not known. This takes the distance from a
            // straight line.
            let line = line(through: values)
            for (index, value) in values.enumerated() {
                sums[index % length] += value - line.start - line.slope * Double(index + 1)
                counts[index % length] += 1
            }
        }
        let seasons = zip(sums, counts).map { $1 > 0 ? $0 / $1 : 0 }, middle = mean(seasons)
        return seasons.map { $0 - middle }
    }

    /// The value `steps` after the last one. Excel goes on along the same line before it, too.
    func forecast(_ steps: Int) -> Double {
        let place = (values.count - 1 + steps) % seasonLength
        return level + Double(steps) * trend + seasons[place < 0 ? place + seasonLength : place]
    }

    /// The standard deviation of a forecast `steps` after the last value.
    func deviation(_ steps: Int) -> Double {
        // The sum of (level + trend * step + season in each whole season)² over the steps before, without a loop.
        let count = Double(max(0, steps - 1)), cycles = Double(max(0, steps - 1) / seasonLength), length = Double(seasonLength)
        let levels = count * factors.level * factors.level
        let both = factors.level * factors.trend * count * (count + 1)
        let trends = factors.trend * factors.trend * count * (count + 1) * (2 * count + 1) / 6
        let seasons = cycles * factors.season * (2 * factors.level + factors.season)
        let late = factors.season * factors.trend * length * cycles * (cycles + 1)
        return (variance * (1 + levels + both + trends + seasons + late)).squareRoot()
    }

    /// The last values, whose errors the statistics show.
    private var tested: Range<Int> {
        let count = values.count <= 10 ? values.count : min(max(10, 2 * seasonLength), values.count * 2 / 5)
        return values.count - count..<values.count
    }

    var meanAbsoluteError: Double { Self.mean(errors[tested].map(abs)) }
    var rootMeanSquaredError: Double { Self.mean(errors[tested].map { $0 * $0 }).squareRoot() }

    /// Compared with taking each value as the forecast of the next.
    var meanAbsoluteScaledError: Double {
        let known = tested.lowerBound == 0 ? values[...] : values[..<tested.lowerBound]
        let usual = Self.mean(zip(known, known.dropFirst()).map { abs($1 - $0) })
        return meanAbsoluteError == 0 ? 0 : meanAbsoluteError / usual
    }

    var symmetricMeanAbsolutePercentageError: Double {
        Self.mean(tested.map { index in
            let size = abs(values[index]) + abs(values[index] - errors[index])
            return size > 0 ? abs(errors[index]) / (size / 2) : 0
        })
    }

    /// The length of the season that the values repeat, or 0 if they do not: the distance at which what remains without the trend
    /// is most like itself. A longer season has to be clearly better. This takes `searchWork(for:)` steps.
    static func seasonLength(of values: [Double]) -> Int {
        let count = values.count, longest = longestSearched(for: count)
        guard longest >= 2 else { return 0 }
        let line = line(through: values)
        let rest = values.enumerated().map { $1 - line.start - line.slope * Double($0 + 1) }
        let total = rest.reduce(0) { $0 + $1 * $1 }, size = values.reduce(0) { $0 + $1 * $1 }
        guard total > size * 1e-24 else { return 0 }
        func likeness(_ distance: Int) -> Double {
            var sum = 0.0
            for index in 0..<count - distance { sum += rest[index] * rest[index + distance] }
            return sum / total * Double(count) / Double(count - distance)
        }
        let found = (1...longest + 1).map(likeness)
        var best = (length: 0, likeness: 0.4)
        for length in 2...found.count - 1 where found[length - 1] > found[length - 2] && found[length - 1] > found[length] {
            if found[length - 1] > best.likeness + (best.length == 0 ? 0 : 0.2) { best = (length, found[length - 1]) }
        }
        return best.length
    }
}

extension ExponentialSmoothing {
    private static func longestSearched(for count: Int) -> Int { min(count * 2 / 5, longestSeason) }

    /// How many steps the search for a season takes, and then the one for the factors. As numbers, because `Int` can be too small.
    static func searchWork(for count: Int) -> Double { Double(count) * Double(longestSearched(for: count) + 1) }
    static func fitWork(for count: Int) -> Double { Double(count) * Double(max(plainFactors.count, seasonalFactors.count)) }
}

/// The values of a series at even steps of time.
private struct ForecastTimeline {
    let values: [Double]
    /// The usual distance between two points, which `FORECAST.ETS.STAT` shows.
    let step: Double
    private let last: Double
    private let calendar: Months?

    /// A timeline of one day in each month, or in every second month and so on.
    private struct Months {
        let day: Int
        let count: Int
        let uses1904: Bool

        /// `nil` if the points are not on the same day, or on the last day, of their months.
        init?(_ days: [Double], uses1904: Bool) {
            guard days.count > 1, days.allSatisfy({ $0 == $0.rounded() && (61..<2_950_000).contains($0) }) else { return nil }
            let dates = days.map { Self.date($0, uses1904: uses1904) }, latest = dates.map(\.day).max() ?? 0
            guard dates.allSatisfy({ $0.day == min(latest, Self.length(of: $0.month)) }) else { return nil }
            let gaps = zip(dates, dates.dropFirst()).map { $1.month - $0.month }
            guard let shortest = gaps.min(), shortest >= 1, gaps.allSatisfy({ $0 % shortest == 0 }) else { return nil }
            (day, count, self.uses1904) = (dates[dates.count - 1].day, shortest, uses1904)
        }

        /// The number of a month since year 0, and the day in it.
        static func date(_ serial: Double, uses1904: Bool) -> (month: Int, day: Int) {
            let date = SpreadsheetFormat.civilFromExcel1899Dec30Offset(Int(serial) + (uses1904 ? 1_462 : 0))
            return (date.year * 12 + date.month - 1, date.day)
        }

        static func length(of month: Int) -> Int { start(of: month + 1) - start(of: month) }

        private static func start(of month: Int) -> Int {
            SpreadsheetFormat.daysSince1970(year: month / 12, month: month % 12 + 1, day: 1)
        }

        func serial(month: Int) -> Double {
            Double(Self.start(of: month) + min(day, Self.length(of: month)) + 25_568 - (uses1904 ? 1_462 : 0))
        }
    }

    init(_ pairs: [(value: Double, time: Double)], interpolates: Bool, aggregation: Int, uses1904: Bool) throws(ExcelError) {
        guard pairs.count > 1 else { throw .div0 }
        let groups = Dictionary(grouping: pairs, by: \.time).mapValues { $0.map(\.value) }
        let times = groups.keys.sorted()
        guard times.count > 1 else { throw .num }
        // Hours and minutes are fractions of a day, so their distances differ in the last digits.
        let last = times[times.count - 1], span = last - times[0]
        guard span.isFinite else { throw .num }
        let gaps = Dictionary(grouping: zip(times, times.dropFirst()).map { $1 - $0 }) { ($0 / span * 1e9).rounded() }
        guard let common = gaps.max(by: { ($0.value.count, $1.key) < ($1.value.count, $0.key) })?.value else { throw .num }
        let usual = common.reduce(0, +) / Double(common.count)
        calendar = Months(times, uses1904: uses1904)
        (step, self.last) = (usual, last)

        let places: [Int]
        if let calendar {
            let months = times.map { Months.date($0, uses1904: uses1904).month }
            places = months.map { ($0 - months[0]) / calendar.count }
        } else {
            // Measured in Excel 16.112: steps count back from the last point, and a point halfway between two belongs to the later
            // one. Values that come to the same step are combined.
            let steps = times.map { ((last - $0) / usual - 0.5 - 1e-9).rounded(.up) }
            guard let first = steps.first, first < 10_000_000 else { throw .num }
            places = steps.map { Int(first - $0) }
        }
        var collected: [Int: [Double]] = [:]
        for (place, time) in zip(places, times) { collected[place, default: []] += groups[time] ?? [] }
        let count = (places.last ?? 0) + 1
        // Excel refuses a timeline with 30 percent of its points missing.
        guard (count - collected.count) * 10 < count * 3 else { throw .num }
        var result = [Double](repeating: 0, count: count), previous = 0
        for place in collected.keys.sorted() {
            result[place] = Self.combined(collected[place] ?? [], by: aggregation)
            if interpolates, place > previous + 1 {
                for missing in previous + 1..<place {
                    let share = Double(missing - previous) / Double(place - previous)
                    result[missing] = result[previous] + (result[place] - result[previous]) * share
                }
            }
            previous = place
        }
        guard result.allSatisfy(\.isFinite) else { throw .num }
        values = result
    }

    private static func combined(_ values: [Double], by aggregation: Int) -> Double {
        let sorted = values.sorted(), half = sorted.count / 2
        return switch aggregation {
        case 2, 3: Double(values.count)
        case 4: sorted[sorted.count - 1]
        case 5: sorted.count % 2 == 1 ? sorted[half] : (sorted[half - 1] + sorted[half]) / 2
        case 6: sorted[0]
        case 7: values.reduce(0, +)
        default: values.reduce(0) { $0 + $1 / Double(values.count) }
        }
    }

    /// Whole steps from the last point to a time, and the share of the next step.
    func steps(to time: Double) throws(ExcelError) -> (whole: Int, share: Double) {
        guard let calendar, (61..<2_950_000).contains(time) else {
            let steps = (time - last) / step
            guard abs(steps) < 2_000_000_000 else { throw .num }
            return (Int(steps.rounded(.down)), steps - steps.rounded(.down))
        }
        let month = Months.date(last, uses1904: calendar.uses1904).month
        var whole = (Months.date(time.rounded(.down), uses1904: calendar.uses1904).month - month) / calendar.count + 1
        while calendar.serial(month: month + whole * calendar.count) > time { whole -= 1 }
        let start = calendar.serial(month: month + whole * calendar.count)
        return (whole, (time - start) / (calendar.serial(month: month + (whole + 1) * calendar.count) - start))
    }
}

extension FormulaEvaluationEngine {
    /// `FORECAST.ETS` and the functions that go with it. They share the last arguments: length of the season, what stands for
    /// missing points, and what to do with several values at one time.
    mutating func evalExponentialSmoothing(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        let arity: ClosedRange<Int>, data: Int, settings: Int
        switch name {
        case "FORECAST.ETS": (arity, data, settings) = (3...6, 1, 3)
        case "FORECAST.ETS.CONFINT": (arity, data, settings) = (3...7, 1, 4)
        case "FORECAST.ETS.STAT": (arity, data, settings) = (3...6, 0, 3)
        default: (arity, data, settings) = (2...4, 0, 1)
        }
        try requireArgs(arguments, arity)
        let hasSeason = name != "FORECAST.ETS.SEASONALITY"
        let season = hasSeason ? try argNumber(arguments, settings, default: 1, context: context) : 1
        let completion = try argInt(arguments, settings + 1, default: 1, context: context)
        let aggregation = try argInt(arguments, settings + 2, default: 1, context: context)
        guard (0...Double(ExponentialSmoothing.longestSeason)).contains(season), season == season.rounded(),
              (0...1).contains(completion), (1...7).contains(aggregation) else { throw .num }
        let pairs = try extractPairedMatrixNumbers(
            arguments[data], arguments[data + 1], requireSameShape: false, context: context.arrayContext
        )
        let timeline = try ForecastTimeline(
            pairs.map { ($0.0, $0.1) }, interpolates: completion == 1, aggregation: aggregation, uses1904: workbook.uses1904DateSystem
        )
        let isAutomatic = season == 1, count = timeline.values.count
        let work = (isAutomatic ? ExponentialSmoothing.searchWork(for: count) : 0)
            + (hasSeason ? ExponentialSmoothing.fitWork(for: count) : 0)
        // A hundred of these steps take as long as one of most others.
        _ = try missingInput.stepCount(work / 100)
        missingInput.spend(clampedInt(work, min: 0, max: Int(Int32.max)))
        guard !missingInput.isWorkUsedUp, !missingInput.isSearchUsedUp else { throw .num }
        let length = isAutomatic ? ExponentialSmoothing.seasonLength(of: timeline.values) : Int(season)
        guard hasSeason else { return .scalar(.number(Double(length))) }
        let model = try ExponentialSmoothing(timeline.values, seasonLength: length)
        func between(_ time: Double, _ value: (Int) -> Double) throws(ExcelError) -> Double {
            let (whole, share) = try timeline.steps(to: time)
            return share > 0 ? value(whole) * (1 - share) + value(whole + 1) * share : value(whole)
        }
        switch name {
        case "FORECAST.ETS":
            return try liftUnaryNumber([arguments[0]], context: context) { time throws(ExcelError) in
                try between(time, model.forecast)
            }
        case "FORECAST.ETS.CONFINT":
            let confidence = try argNumber(arguments, 3, default: 0.95, context: context)
            // Excel's help excludes 0, but Excel 16.112 gives 0 for it.
            guard (0..<1).contains(confidence) else { throw .num }
            let width = SpecialMath.standardNormalInv((1 + confidence) / 2)
            return try liftUnaryNumber([arguments[0]], context: context) { time throws(ExcelError) in
                let (whole, share) = try timeline.steps(to: time)
                guard whole >= 1 || whole == 0 && share > 0 else { throw .num }
                return try between(time) { width * model.deviation(max(1, $0)) }
            }
        default:
            return try liftUnaryNumber([arguments[2]], context: context) { kind throws(ExcelError) in
                switch kind {
                case 1: return model.factors.level
                case 2: return model.factors.trend
                case 3: return model.factors.season
                case 4: return model.meanAbsoluteScaledError
                case 5: return model.symmetricMeanAbsolutePercentageError
                case 6: return model.meanAbsoluteError
                case 7: return model.rootMeanSquaredError
                case 8: return timeline.step
                default: throw .num
                }
            }
        }
    }
}
