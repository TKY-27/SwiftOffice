import Foundation
import SwiftOfficeCore

/// The trendlines and error bars that a file gives a series.
///
/// Saving keeps them in the chart part, so they take no part in comparisons and are not in JSON; they only make pages look
/// like the file.
struct ChartStatistics: Sendable {
    var trendlines: [ChartTrendline] = []
    var errorBars: [ChartErrorBars] = []
}

/// A line that shows where the points of a series go (`c:trendline`).
struct ChartTrendline: Sendable {
    enum Kind: String, Sendable {
        case linear, exponential = "exp", logarithmic = "log", polynomial = "poly", power, movingAverage = "movingAvg"
    }

    var kind = Kind.linear
    var name: String?
    /// The highest power of a polynomial, from 2 to 6.
    var order = 2
    /// How many points a moving average takes together.
    var period = 2
    /// How far the line goes on beyond the last and before the first point, in units of the X axis.
    var forward = 0.0
    var backward = 0.0
    /// The value at 0 that the line has to meet.
    var intercept: Double?
    var showsEquation = false
    var showsRSquared = false
    /// What stands in the label in place of the equation.
    var labelText: String?
    var labelFormat: String?
    /// `nil` for a line that is not drawn.
    var stroke: OfficeStrokeStyle?

    /// The name in the legend.
    func title(of series: String) -> String {
        if let name { return name }
        let type = switch kind {
        case .linear: "Linear"
        case .exponential: "Expon."
        case .logarithmic: "Log."
        case .polynomial: "Poly."
        case .power: "Power"
        case .movingAverage: "\(period) per. Mov. Avg."
        }
        return "\(type) (\(series))"
    }

    /// The function through some points, or `nil` if they do not determine one. A moving average has none.
    func fit(_ points: [(x: Double, y: Double)]) -> ChartFit? {
        let isLogX = kind == .logarithmic || kind == .power, isLogY = kind == .exponential || kind == .power
        guard kind != .movingAverage, points.count >= 2, points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
              !isLogX || points.allSatisfy({ $0.x > 0 }), !isLogY || points.allSatisfy({ $0.y > 0 }) else { return nil }
        let xs = points.map { isLogX ? log($0.x) : $0.x }, ys = points.map { isLogY ? log($0.y) : $0.y }
        // Only these meet the axis at 0.
        let fixed: Double? = switch kind {
        case .linear, .polynomial: intercept
        case .exponential: intercept.flatMap { $0 > 0 ? log($0) : nil }
        default: nil
        }
        let degree = kind == .polynomial ? min(max(order, 2), 6, points.count - 1) : 1
        return ChartFit(kind: kind, degree: degree, xs: xs, ys: ys, fixed: fixed)
    }

    /// The mean of each point and those before it.
    func averages(_ points: [(x: Double, y: Double)]) -> [(x: Double, y: Double)] {
        guard period >= 2, points.count >= period else { return [] }
        return (period - 1..<points.count).map { last in
            let sum = points[(last - period + 1)...last].reduce(0) { $0 + $1.y / Double(period) }
            return (points[last].x, sum)
        }
    }
}

/// A function that lies as close to some points as possible, by the squares of the distances.
struct ChartFit {
    let kind: ChartTrendline.Kind
    /// Factors of the powers of x from 0 on. Those of an exponential or power function give the logarithm of y.
    let factors: [Double]
    let rSquared: Double
    /// The same function of `(x - center) / scale`, which keeps its precision where x is large, as for dates.
    private let center: Double
    private let scale: Double
    private let inner: [Double]

    init?(kind: ChartTrendline.Kind, degree: Int, xs: [Double], ys: [Double], fixed: Double?) {
        guard let low = xs.min(), let high = xs.max(), high > low, degree >= 1 else { return nil }
        // A fixed value at 0 needs powers of x itself.
        let center = fixed == nil ? (low + high) / 2 : 0
        let scale = fixed == nil ? (high - low) / 2 : max(abs(low), abs(high))
        let units = xs.map { ($0 - center) / scale }
        let powers = (fixed == nil ? 0 : 1)...degree
        let columns = powers.map { power in units.map { Self.power($0, power) } }
        guard let solution = Self.leastSquares(columns, ys.map { $0 - (fixed ?? 0) }) else { return nil }
        let inner = fixed.map { [$0] + solution } ?? solution
        (self.kind, self.center, self.scale, self.inner) = (kind, center, scale, inner)

        // (x - c)^k in powers of x.
        var factors = [Double](repeating: 0, count: degree + 1), binomials = [1.0]
        for (power, factor) in inner.enumerated() {
            let share = factor / Self.power(scale, power)
            for index in 0...power { factors[index] += share * binomials[index] * Self.power(-center, power - index) }
            binomials = zip([0] + binomials, binomials + [0]).map(+)
        }
        // What is left of a power that the points do not have.
        let reach = max(abs(low), abs(high)), size = ys.map(abs).max() ?? 0
        for power in factors.indices where abs(factors[power]) * Self.power(reach, power) < size * 1e-13 { factors[power] = 0 }
        self.factors = factors

        let mean = ys.reduce(0) { $0 + $1 / Double(ys.count) }
        let total = ys.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
        let rest = zip(units, ys).reduce(0) { sum, point in
            let distance = point.1 - Self.value(of: inner, at: point.0)
            return sum + distance * distance
        }
        rSquared = total > 0 ? 1 - rest / total : 1
        guard factors.allSatisfy(\.isFinite), rSquared.isFinite else { return nil }
    }

    /// The value at a place of the axis, or `nil` where the function has none.
    func value(at x: Double) -> Double? {
        let isLogX = kind == .logarithmic || kind == .power
        guard !isLogX || x > 0 else { return nil }
        let result = Self.value(of: inner, at: ((isLogX ? log(x) : x) - center) / scale)
        let value = kind == .exponential || kind == .power ? exp(result) : result
        return value.isFinite ? value : nil
    }

    private static func value(of factors: [Double], at x: Double) -> Double { factors.reversed().reduce(0) { $0 * x + $1 } }

    private static func power(_ base: Double, _ exponent: Int) -> Double { (0..<exponent).reduce(1.0) { result, _ in result * base } }

    /// Gram-Schmidt with a second pass, which keeps the columns at right angles.
    private static func leastSquares(_ columns: [[Double]], _ values: [Double]) -> [Double]? {
        func product(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } }
        var basis: [[Double]] = [], triangle: [[Double]] = []
        for column in columns {
            var rest = column, row = [Double](repeating: 0, count: basis.count)
            for _ in 0..<2 {
                for (index, other) in basis.enumerated() {
                    let share = product(other, rest)
                    row[index] += share
                    rest = zip(rest, other).map { $0 - share * $1 }
                }
            }
            let length = product(rest, rest).squareRoot()
            guard length > 1e-10 * product(column, column).squareRoot() else { return nil }
            basis.append(rest.map { $0 / length })
            triangle.append(row + [length])
        }
        var result = [Double](repeating: 0, count: columns.count)
        for index in columns.indices.reversed() {
            var value = product(basis[index], values)
            for later in columns.indices where later > index { value -= triangle[later][index] * result[later] }
            result[index] = value / triangle[index][index]
        }
        return result
    }

    // MARK: Label

    /// The function as Office writes it. Exponents that stand above the line come as separate pieces. Empty where the factor in front
    /// of an exponential or power function is too large or too small for a number.
    func equation(number: (Double) -> String) -> [(text: String, isRaised: Bool)] {
        let front = kind == .exponential || kind == .power ? exp(factors[0]) : 1
        guard front.isFinite, front > 0 else { return [] }
        switch kind {
        case .exponential:
            return [("y = " + number(front) + "e", false), (number(factors[1]) + "x", true)]
        case .power:
            return [("y = " + number(front) + "x", false), (number(factors[1]), true)]
        case .logarithmic:
            return [("y = " + number(factors[1]) + "ln(x)" + Self.signed(factors[0], number), false)]
        default:
            var pieces: [(text: String, isRaised: Bool)] = []
            for power in factors.indices.reversed() {
                let factor = factors[power]
                if power == 0, factor == 0 { break }
                let isFirst = pieces.isEmpty
                // A factor of 1 is not written in front of x.
                let amount = power > 0 && number(abs(factor)) == "1" ? "" : number(abs(factor))
                let sign = isFirst ? (factor < 0 ? "-" : "") : (factor < 0 ? " - " : " + ")
                pieces.append(((isFirst ? "y = " : "") + sign + amount + (power > 0 ? "x" : ""), false))
                if power > 1 { pieces.append((String(power), true)) }
            }
            return pieces
        }
    }

    private static func signed(_ value: Double, _ number: (Double) -> String) -> String {
        (value < 0 ? " - " : " + ") + number(abs(value))
    }

    /// Five digits, at most four of them behind the point, as in the labels of Excel.
    static func short(_ value: Double) -> String {
        guard value != 0, value.isFinite else { return "0" }
        let size = abs(value)
        if size < 0.00005 || size >= 1e5 {
            let parts = String(format: size < 1 ? "%.0E" : "%.4E", value).split(separator: "E")
            guard size < 1 || size >= 1e10, parts.count == 2 else { return String(format: "%.0f", value) }
            return trimmed(String(parts[0])) + "E" + parts[1]
        }
        let digits = Int(log10(size).rounded(.down)) + 1
        return trimmed(String(format: "%.\(min(4, max(0, 5 - digits)))f", value))
    }

    private static func trimmed(_ text: String) -> String {
        guard text.contains(".") else { return text }
        var result = text
        while result.hasSuffix("0") { result.removeLast() }
        if result.hasSuffix(".") { result.removeLast() }
        return result
    }
}

/// Lines from each point that show how far the real value can be away (`c:errBars`).
struct ChartErrorBars: Sendable {
    enum Amount: Sendable {
        case fixed(Double)
        /// Percent of each value.
        case percentage(Double)
        /// This many standard deviations around the mean of the series.
        case standardDeviation(Double)
        case standardError
        /// Amounts for each point.
        case custom(plus: [Double], minus: [Double])
    }

    /// Whether the bars run along the X axis of a scatter chart.
    var isAlongX = false
    var showsPlus = true
    var showsMinus = true
    var amount = Amount.fixed(0)
    var hasCaps = true
    var stroke: OfficeStrokeStyle?

    /// A bar from `middle` to one or two ends.
    struct Span: Equatable {
        let middle: Double
        let ends: [Double]
    }

    /// The bar of each of `values`, or `nil` for a point without one.
    func spans(of values: [Double], blanks: Set<Int> = []) -> [Span?] {
        let known = values.indices.filter { !blanks.contains($0) }.map { values[$0] }, count = Double(known.count)
        let mean = known.reduce(0) { $0 + $1 / max(1, count) }
        let squares = known.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
        let deviation = count > 1 ? (squares / (count - 1)).squareRoot() : 0
        // One amount stands for all points.
        func amount(_ list: [Double], at index: Int) -> Double { list.count == 1 ? list[0] : index < list.count ? list[index] : 0 }
        return values.indices.map { index in
            guard !blanks.contains(index) else { return nil }
            var middle = values[index]
            let (plus, minus): (Double, Double)
            switch self.amount {
            case .fixed(let value): (plus, minus) = (value, value)
            case .percentage(let percent): (plus, minus) = (abs(middle) * percent / 100, abs(middle) * percent / 100)
            case .standardDeviation(let factor): (middle, plus, minus) = (mean, deviation * factor, deviation * factor)
            case .standardError: (plus, minus) = (deviation / max(1, count).squareRoot(), deviation / max(1, count).squareRoot())
            case .custom(let above, let below): (plus, minus) = (amount(above, at: index), amount(below, at: index))
            }
            let ends = (showsPlus && plus != 0 ? [middle + plus] : []) + (showsMinus && minus != 0 ? [middle - minus] : [])
            return ends.isEmpty || !ends.allSatisfy(\.isFinite) ? nil : Span(middle: middle, ends: ends)
        }
    }
}

// MARK: - Reading

extension ChartStatistics {
    init(series node: SwiftOfficeCore.XMLElement, resolver: DrawingMLChartReader.ValueResolver, isXY: Bool) {
        trendlines = node.children(localName: "trendline").map(ChartTrendline.init)
        errorBars = node.children(localName: "errBars").compactMap { ChartErrorBars($0, resolver: resolver) }
        // Only these charts have bars along X.
        if !isXY { errorBars.removeAll(where: \.isAlongX) }
    }
}

private extension SwiftOfficeCore.XMLElement {
    func text(_ name: String) -> String? { firstChild(localName: name)?.attribute(localName: "val") }

    func number(_ name: String) -> Double? { text(name).flatMap(DrawingMLChartReader.number) }

    func flag(_ name: String) -> Bool {
        firstChild(localName: name).map { DrawingMLChartReader.parseOptionalBool($0.attribute(localName: "val")) ?? true } ?? false
    }
}

private extension ChartTrendline {
    init(_ node: SwiftOfficeCore.XMLElement) {
        kind = node.text("trendlineType").flatMap(Kind.init) ?? .linear
        name = DrawingMLChartReader.nonEmpty(node.firstChild(localName: "name")?.textContent)
        order = clampedInt(node.number("order") ?? 2, min: 2, max: 6)
        period = clampedInt(node.number("period") ?? 2, min: 2, max: 255)
        (forward, backward) = (max(0, node.number("forward") ?? 0), max(0, node.number("backward") ?? 0))
        intercept = node.number("intercept")
        (showsEquation, showsRSquared) = (node.flag("dispEq"), node.flag("dispRSqr"))
        let label = node.firstChild(localName: "trendlineLbl")
        labelText = DrawingMLChartReader.parseChartTitle(label)
        labelFormat = DrawingMLChartReader.ownNumberFormat(of: label).flatMap { $0 == "General" ? nil : $0 }
        stroke = ChartLook.line(in: node)
    }
}

private extension ChartErrorBars {
    init?(_ node: SwiftOfficeCore.XMLElement, resolver: DrawingMLChartReader.ValueResolver) {
        isAlongX = node.text("errDir") == "x"
        let type = node.text("errBarType") ?? "both"
        (showsPlus, showsMinus) = (type != "minus", type != "plus")
        hasCaps = !node.flag("noEndCap")
        stroke = ChartLook.line(in: node)
        let value = node.number("val") ?? 0
        switch node.text("errValType") ?? "fixedVal" {
        case "percentage": amount = .percentage(value)
        case "stdDev": amount = .standardDeviation(value)
        case "stdErr": amount = .standardError
        case "cust":
            func list(_ name: String) -> [Double] {
                resolver.points(node.firstChild(localName: name)).values.map { DrawingMLChartReader.number($0) ?? 0 }
            }
            amount = .custom(plus: list("plus"), minus: list("minus"))
        case "fixedVal": amount = .fixed(value)
        default: return nil
        }
    }
}
