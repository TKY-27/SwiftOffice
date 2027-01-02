import SwiftOfficeCore
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(CRT)
import CRT
#elseif canImport(ucrt)
import ucrt
#elseif canImport(WASILibc)
import WASILibc
#endif

// MARK: - Axes with Numbers

extension VisualElements {
    struct AxisScale: Equatable {
        let min: Double
        let max: Double
        let step: Double
        let ticks: [Double]
        /// Values of the thin lines between the labels.
        var minorTicks: [Double] = []
        /// Whether lines go through the plot at `minorTicks`.
        var hasMinorGrid = false
        var logBase: Double?
        /// Whether values run from top to bottom, or from right to left.
        var isReversed = false

        var span: Double {
            let d = max - min
            return (d.isFinite && d > 1e-12) ? d : 1.0
        }

        /// How far a value stands from the start of the axis, from 0 to 1. Values beyond the limits are outside of that.
        func fraction(_ value: Double) -> Double {
            guard logBase != nil else { return (value - min) / span }
            // An axis of this kind has no place for them, and Office puts them at its start.
            guard value > 0 else { return 0 }
            return (log(value) - log(min)) / (log(max) - log(min))
        }

        func shows(_ value: Double) -> Bool { (-1e-9...1 + 1e-9).contains(fraction(value)) }

        func isSame(_ value: Double, _ other: Double) -> Bool { abs(fraction(value) - fraction(other)) < 1e-7 }
    }

    /// The scale for data from `minData` to `maxData`. `positive` is the smallest value above 0, for logarithmic axes.
    /// `room` is how many steps the length of the axis allows. `isPadded` leaves some room beyond the data.
    static func computeAxisScale(
        minData: Double, maxData: Double, positive: Double? = nil, options: ChartAxisScale = ChartAxisScale(),
        minorGrid: ChartAxisLayout.MinorGrid? = nil, room: Double = 10, isPadded: Bool = true
    ) -> AxisScale {
        let options = options.checked
        if let base = options.logarithmBase {
            return logarithmicScale(base: base, maxData: maxData, positive: positive, options: options, minorGrid: minorGrid)
        }
        let usual = AxisScale(min: 0, max: 1, step: 0.25, ticks: [0, 0.25, 0.5, 0.75, 1.0])
        let data = automaticLimits(from: minData.isFinite ? minData : 0, to: maxData.isFinite ? maxData : 0, isPadded: isPadded)
        var (lo, hi) = (options.minimum ?? data.low, options.maximum ?? data.high)
        if hi - lo < 1e-12 {
            // All data is beyond a limit of the file.
            if options.maximum != nil { lo = hi - (options.majorUnit ?? 1) } else { hi = lo + (options.majorUnit ?? 1) }
        }
        guard (hi - lo).isFinite, hi > lo else { return usual }

        /// The limits in whole steps. Steps count from a limit that the file sets.
        func limits(_ step: Double) -> (first: Double, last: Double) {
            let first = options.minimum ?? floor(lo / step + 1e-9) * step
            if let last = options.maximum { return (first, last) }
            return (first, options.minimum == nil ? ceil(hi / step - 1e-9) * step : first + ceil((hi - first) / step - 1e-9) * step)
        }
        var step = automaticStep(for: hi - lo, room: room) { (limits($0).last - limits($0).first) / $0 }
        // A tiny unit in a file must not make millions of lines.
        if let unit = options.majorUnit, (hi - lo) / unit <= 1_000 { step = unit }
        guard step.isFinite, step > 0 else { return usual }
        let (first, last) = limits(step)
        guard first.isFinite, last.isFinite, (last - first).isFinite, last > first else { return usual }

        func places(_ step: Double) -> [Double] {
            (0...clampedInt(floor((last - first) / step + 1e-9), min: 0, max: 5_000)).map { index in
                let value = first + Double(index) * step
                return abs(value) < step * 1e-9 ? 0.0 : value
            }
        }
        var scale = AxisScale(min: first, max: last, step: step, ticks: places(step))
        if let minorGrid {
            scale.hasMinorGrid = minorGrid.hasLines
            let unit = minorGrid.unit.flatMap { $0 > 0 && $0 < step ? $0 : nil } ?? step / 5
            scale.minorTicks = places(unit).filter { value in !scale.ticks.contains { abs($0 - value) < unit * 1e-6 } }
        }
        return scale
    }

    /// Where Office ends an axis before it rounds to whole steps: 5 % beyond the data, and at 0 unless all data is far from it.
    private static func automaticLimits(from low: Double, to high: Double, isPadded: Bool) -> (low: Double, high: Double) {
        if low == 0, high == 0 { return (0, 1) }
        if high <= 0 {
            let (first, last) = automaticLimits(from: -high, to: -low, isPadded: isPadded)
            return (-last, -first)
        }
        let margin = isPadded ? 0.05 : 0
        if low < 0 { return (low - (high - low) * margin, high + (high - low) * margin) }
        let isFar = low < high && (high - low) / high <= 1.0 / 6
        return isFar ? (low - (high - low) / 2, high + (high - low) * margin) : (0, high * (1 + margin))
    }

    /// The smallest step of 1, 2 or 5 and zeros that makes at most ten of them and leaves room for the labels.
    private static func automaticStep(for range: Double, room: Double, steps: (Double) -> Double) -> Double {
        let start = floor(log10(range)) - 2
        for exponent in stride(from: start, through: start + 5, by: 1) {
            for digit in [1.0, 2, 5] {
                let step = digit * pow(10, exponent)
                guard step.isFinite, step > 0, range / step <= 10 + 1e-9 else { continue }
                if steps(step) <= max(1, room) + 1e-9 { return step }
            }
        }
        return range
    }

    private static func logarithmicScale(
        base: Double, maxData: Double, positive: Double?, options: ChartAxisScale, minorGrid: ChartAxisLayout.MinorGrid?
    ) -> AxisScale {
        func power(_ value: Double, _ round: (Double) -> Double) -> Double { pow(base, round(log(value) / log(base))) }
        // Office starts at 1 unless there is data below it.
        var low = options.minimum ?? min(1, positive.map { power($0) { floor($0 + 1e-9) } } ?? 1)
        var high = options.maximum ?? (maxData > 0 ? power(maxData) { ceil($0 - 1e-9) } : base)
        if low <= 0 || !low.isFinite { low = 1 }
        if high <= low || !high.isFinite { if options.maximum != nil { low = high / base } else { high = low * base } }
        let decades = log(high / low) / log(base)
        let factor = options.majorUnit.flatMap { log(high / low) / log($0) <= 100 ? $0 : nil } ?? pow(base, max(1, ceil(decades / 12)))
        let count = clampedInt(floor(log(high / low) / log(factor) + 1e-9), min: 0, max: 100)
        let ticks = (0...count).map { low * pow(factor, Double($0)) }
        var scale = AxisScale(min: low, max: high, step: low, ticks: ticks, logBase: base)
        if let minorGrid, factor == base, base <= 100 {
            scale.hasMinorGrid = minorGrid.hasLines
            scale.minorTicks = ticks.flatMap { tick in (2..<max(3, Int(base))).map { tick * Double($0) } }.filter { $0 < high }
        }
        return scale
    }

    /// The scale of the main or the second value axis for data between two values.
    static func valueScale(
        of chart: OfficeChart, from low: Double, to high: Double, isSecondary: Bool, length: Length, in room: Length? = nil,
        isHorizontal: Bool = false
    ) -> AxisScale {
        var (low, high) = (low, high)
        if let at = isSecondary ? chart.secondaryAxisCrossesAt : chart.primaryAxisCrossesAt, at.isFinite {
            (low, high) = (min(low, at), max(high, at))
        }
        let series = chart.series.filter { $0.usesSecondaryAxis == isSecondary }
        let isPercent = series.isEmpty ? chart.kind.isPercent : series.allSatisfy { ($0.seriesKind ?? chart.kind).isPercent }
        var scale = computeAxisScale(
            minData: low, maxData: high, positive: (series.isEmpty ? chart.series : series).lazy.flatMap(\.values).filter { $0 > 0 }.min(),
            options: isSecondary ? chart.secondaryValueAxisScale : chart.valueAxisScale,
            minorGrid: isSecondary ? chart.axes.secondaryMinorGrid : chart.axes.minorGrid,
            room: chart.look.steps(along: length, in: room, isHorizontal: isHorizontal),
            isPadded: !isPercent && chart.kind != .surface
        )
        scale.isReversed = isSecondary ? chart.axes.reversesSecondaryValues : chart.axes.reversesValues
        return scale
    }

    /// A number on an axis or in a label, in a number format of Excel.
    static func formatNumber(_ value: Double, format: String, in chart: OfficeChart) -> String {
        SpreadsheetFormat.formatValue(
            sanitizeValue(value), formatCode: format.isEmpty ? "General" : format, epoch1904: chart.axes.uses1904DateSystem
        ).text
    }
}

// MARK: - Places in the Plot and What Is Beyond Its Edges

extension VisualElements {
    /// The place of a value, at most at the edge of the plot.
    static func mapPlotValue(_ value: Double, scale: AxisScale, plotRect: OfficeFrame, isHorizontal: Bool) -> Length {
        place(at: clampDouble(scale.fraction(value), min: 0, max: 1), scale: scale, plotRect: plotRect, isHorizontal: isHorizontal)
    }

    /// The place of a value, which can be outside the plot. Lines run there and end at the edge.
    static func openPlotValue(_ value: Double, scale: AxisScale, plotRect: OfficeFrame, isHorizontal: Bool) -> Length {
        place(at: clampDouble(scale.fraction(value), min: -1_000, max: 1_000), scale: scale, plotRect: plotRect, isHorizontal: isHorizontal)
    }

    private static func place(at fraction: Double, scale: AxisScale, plotRect: OfficeFrame, isHorizontal: Bool) -> Length {
        let norm = scale.isReversed ? 1 - fraction : fraction
        if isHorizontal { return plotRect.x + Length.pt(norm * plotRect.width.points) }
        return plotRect.maxY - Length.pt(norm * plotRect.height.points)
    }

    private static let edge = Length.pt(0.01)

    private static func contains(_ point: OfficePoint, in plot: OfficeFrame) -> Bool {
        point.x >= plot.x - edge && point.x <= plot.maxX + edge && point.y >= plot.y - edge && point.y <= plot.maxY + edge
    }

    /// Where a line crosses the edges of the plot, as shares of its length in rising order.
    private static func crossings(_ start: OfficePoint, _ end: OfficePoint, _ plot: OfficeFrame) -> [Double] {
        let (dx, dy) = ((end.x - start.x).points, (end.y - start.y).points)
        let xs = dx == 0 ? [] : [plot.x, plot.maxX].map { ($0 - start.x).points / dx }
        let ys = dy == 0 ? [] : [plot.y, plot.maxY].map { ($0 - start.y).points / dy }
        return (xs + ys).filter { $0 > 0 && $0 < 1 }.sorted()
    }

    static func point(_ share: Double, from start: OfficePoint, to end: OfficePoint) -> OfficePoint {
        OfficePoint(
            x: start.x + .pt((end.x - start.x).points * share), y: start.y + .pt((end.y - start.y).points * share)
        )
    }

    /// The part of a line within the plot.
    static func clipped(from start: OfficePoint, to end: OfficePoint, in plot: OfficeFrame) -> (OfficePoint, OfficePoint)? {
        if contains(start, in: plot), contains(end, in: plot) { return (start, end) }
        let shares = [0] + crossings(start, end, plot) + [1]
        for (from, to) in zip(shares, shares.dropFirst()) where to - from > 1e-9 {
            guard contains(point((from + to) / 2, from: start, to: end), in: plot) else { continue }
            return (point(from, from: start, to: end), point(to, from: start, to: end))
        }
        return nil
    }

    /// An outline that runs along the edges of the plot where it would be outside.
    static func clamped(_ points: [OfficePoint], to plot: OfficeFrame) -> [OfficePoint] {
        guard points.contains(where: { !contains($0, in: plot) }) else { return points }
        var result: [OfficePoint] = []
        for (index, start) in points.enumerated() {
            result.append(start)
            guard index + 1 < points.count else { break }
            result += crossings(start, points[index + 1], plot).map { point($0, from: start, to: points[index + 1]) }
        }
        return result.map { OfficePoint(x: min(max($0.x, plot.x), plot.maxX), y: min(max($0.y, plot.y), plot.maxY)) }
    }
}

// MARK: - Axes with Categories or Dates

extension VisualElements {
    /// Where categories stand on their axis: one beside the other, or at their dates.
    struct CategoryAxis {
        private struct Calendar {
            let base: ChartDateAxis.Unit
            let major: ChartDateAxis.Step?
            /// The first place, in units of `base`.
            let first: Int
            let format: String
            let uses1904: Bool

            /// Days as cells count them, since 1904 where the file does so.
            private var offset: Int { uses1904 ? 1_462 : 0 }

            func date(_ day: Int) -> (year: Int, month: Int, day: Int) {
                SpreadsheetFormat.civilFromExcel1899Dec30Offset(day + offset + (day + offset < 60 ? 1 : 0))
            }

            func place(_ day: Double) -> Int {
                let day = Int(day), date = date(day)
                return switch base {
                case .days: day
                case .months: date.year * 12 + date.month - 1
                case .years: date.year
                }
            }

            func day(year: Int, month: Int, day: Int) -> Int {
                let months = year * 12 + month - 1
                let (year, month) = (months / 12, months % 12 + 1)
                let next = SpreadsheetFormat.daysSince1970(year: month == 12 ? year + 1 : year, month: month % 12 + 1, day: 1)
                let result = min(SpreadsheetFormat.daysSince1970(year: year, month: month, day: 1) + day, next) + 25_568
                return result - (result < 61 ? 1 : 0) - offset
            }
        }

        /// How many places the axis has. A date axis has one for each day, month or year.
        let places: Int
        /// The order in which a line goes through the categories.
        let order: [Int]
        private let names: [String]
        private let slots: [Int?]
        private let calendar: Calendar?
        private let isReversed: Bool

        /// `extra` places behind the last category have room for lines that go on.
        init(_ chart: OfficeChart, count categoryCount: Int, extra: Int = 0) {
            let count = categoryCount + (chart.axes.dates == nil ? extra : 0)
            isReversed = chart.reversesCategories
            names = (0..<count).map { categoryName(at: $0, in: chart) }
            let days = chart.categories.prefix(count).map(DrawingMLChartReader.number)
            let known = days.compactMap { $0 }
            guard let axis = chart.axes.dates, let earliest = known.min(), let latest = known.max(),
                  known.allSatisfy({ (0..<2_958_466).contains($0) }),
                  zip(days, chart.categories).allSatisfy({ $0 != nil || $1.isEmpty }) else {
                (places, order, slots, calendar) = (count, Array(0..<categoryCount), (0..<count).map { $0 }, nil)
                return
            }
            let limit = 2_958_465.0
            var (low, high) = (min(max(axis.minimum ?? earliest, 0), limit), min(max(axis.maximum ?? latest, 0), limit))
            if low > high { (low, high) = (earliest, latest) }
            let base = axis.base ?? Self.unit(of: known)
            func dated(from first: Int) -> Calendar {
                Calendar(
                    base: base, major: axis.major, first: first, format: chart.axes.categoryFormat ?? "General",
                    uses1904: chart.axes.uses1904DateSystem
                )
            }
            let first = dated(from: 0).place(low), last = dated(from: 0).place(high)
            let own = dated(from: first)
            places = last - first + 1 + (axis.maximum == nil ? extra : 0)
            slots = (0..<count).map { index in
                guard days.indices.contains(index), let day = days[index] else { return nil }
                let place = own.place(day)
                return (first...last).contains(place) ? place - first : nil
            }
            order = (0..<count).filter { days.indices.contains($0) && days[$0] != nil }.sorted { days[$0] ?? 0 < days[$1] ?? 0 }
            self.calendar = own
        }

        /// Months or years if no two dates are closer than that.
        private static func unit(of days: [Double]) -> ChartDateAxis.Unit {
            let sorted = Set(days.map { floor($0) }).sorted()
            let gap = zip(sorted, sorted.dropFirst()).map { $1 - $0 }.min() ?? 0
            return gap >= 365 ? .years : gap >= 28 ? .months : .days
        }

        /// The place of a category from the left, or from the top of a bar chart, which starts at the bottom.
        func slot(of index: Int, isHorizontal: Bool) -> Int? {
            slots[index].map { mirrored($0, isHorizontal: isHorizontal) }
        }

        private func mirrored(_ slot: Int, isHorizontal: Bool) -> Int { isReversed == isHorizontal ? slot : places - 1 - slot }

        /// How many places are before the value axis, given by the number of a category or by a day.
        func edge(at value: Double) -> Double {
            guard let calendar else { return value - 1 }
            return Double(calendar.place(min(max(value, 0), 2_958_465)) - calendar.first)
        }

        /// Texts as long as the labels will be.
        var samples: [String] {
            guard let calendar, calendar.base == .days else { return names }
            return names + (0..<min(places, 12)).map { text(at: $0 * places / 12) }
        }

        private func text(at slot: Int) -> String {
            guard let calendar else { return names[slot] }
            let place = calendar.first + slot
            let day = switch calendar.base {
            case .days: place
            case .months: calendar.day(year: place / 12, month: place % 12 + 1, day: 1)
            case .years: calendar.day(year: place, month: 1, day: 1)
            }
            return SpreadsheetFormat.formatValue(Double(day), formatCode: calendar.format, epoch1904: calendar.uses1904).text
        }

        /// The places with a label, counted from the start of the axis. `count` of them have room beside each other.
        func labelledSlots(fitting count: Double) -> [Int] {
            if let calendar { return dates(on: calendar, fitting: clampedInt(count, min: 2, max: 10_000)) }
            let interval = clampedInt(ceil(Double(places) / max(1e-6, count)), min: 1, max: max(1, places))
            return Array(stride(from: 0, to: places, by: interval))
        }

        /// Where marks stand between the categories, in places from the start of the axis. Those of dates stand at the labels.
        func markedSlots(every interval: Int, fitting count: Double) -> (major: [Int], minor: [Int]) {
            guard calendar != nil else { return (Array(stride(from: 0, through: places, by: interval)), []) }
            return (labelledSlots(fitting: count) + [places], Array(0...places))
        }

        /// The place of an X value, which is a day or the number of a category, from the start of the axis.
        func place(of x: Double) -> Double {
            guard let calendar else { return x - 1 }
            let day = min(max(x, 0), 2_958_465), date = calendar.date(Int(day)), whole = Double(calendar.place(day) - calendar.first)
            // Days beyond the calendar go on evenly.
            let beyond = x - day
            return switch calendar.base {
            case .days: whole + day - day.rounded(.down) + beyond
            case .months: whole + Double(date.day - 1) / 31 + beyond / 30.4
            case .years: whole + (Double(date.month - 1) + Double(date.day - 1) / 31) / 12 + beyond / 365.25
            }
        }

        /// A place from the left, or from the top of a bar chart, as `slot` gives it.
        func turned(_ place: Double, isHorizontal: Bool) -> Double {
            isReversed == isHorizontal ? place : Double(places - 1) - place
        }

        /// The days of one place of a date axis, for units that count places.
        var daysPerPlace: Double {
            switch calendar?.base {
            case .months: 30.4
            case .years: 365.25
            default: 1
            }
        }

        /// The labels with their numbers and places. `count` of them have room beside each other.
        func labels(fitting count: Double, isHorizontal: Bool) -> [(index: Int, slot: Int, text: String)] {
            labelledSlots(fitting: count).enumerated().compactMap { index, slot in
                let text = text(at: slot)
                return text.isEmpty ? nil : (calendar == nil ? slot : index, mirrored(slot, isHorizontal: isHorizontal), text)
            }
        }

        private func dates(on calendar: Calendar, fitting count: Int) -> [Int] {
            func number(of step: ChartDateAxis.Step) -> Int {
                let units: [ChartDateAxis.Unit: [ChartDateAxis.Unit: Double]] = [
                    .days: [.days: 1, .months: 30.4, .years: 365.25], .months: [.months: 1, .years: 12], .years: [.years: 1]
                ]
                return Int(Double(places - 1) / (Double(step.count) * (units[calendar.base]?[step.unit] ?? 1))) + 1
            }
            let usual: [ChartDateAxis.Step] = ([1, 2, 3, 7, 14].map { .init(count: $0, unit: .days) }
                + [1, 2, 3, 6].map { .init(count: $0, unit: .months) }
                + [1, 2, 5, 10, 20, 50, 100, 1_000].map { .init(count: $0, unit: .years) }).filter { $0.unit >= calendar.base }
            var step = usual.first { number(of: $0) <= count } ?? .init(count: 1_000, unit: .years)
            if let major = calendar.major { step = .init(count: major.count, unit: max(major.unit, calendar.base)) }
            // Units of a file can be too small for the room that the labels have.
            step.count *= max(1, (number(of: step) + count - 1) / count)
            let start = calendar.date(calendar.first)
            let slots = (0...min(number(of: step) + 1, 10_000)).lazy.map { index -> Int in
                let ahead = index * step.count
                switch (step.unit, calendar.base) {
                case (.days, _), (.months, .months), (.years, .years): return ahead
                case (.years, .months): return ahead * 12
                case (.months, _):
                    return calendar.day(year: start.year, month: start.month + ahead, day: start.day) - calendar.first
                case (.years, _):
                    return calendar.day(year: start.year + ahead, month: start.month, day: start.day) - calendar.first
                }
            }
            return Array(slots.prefix { $0 < places })
        }
    }
}
