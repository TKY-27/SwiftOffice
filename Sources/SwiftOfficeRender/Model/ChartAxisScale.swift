import Foundation
import SwiftOfficeCore

/// Limits and steps of an axis with numbers. `nil` leaves the choice to the program that shows the chart.
///
/// Limits that are not below each other, units that are not above 0, and bases outside 2 to 1000 count as `nil`.
public struct ChartAxisScale: Sendable, Hashable, Codable {
    /// The value at which the axis starts. Data below it is cut off.
    public var minimum: Double?
    /// The value at which the axis ends. Data above it is cut off.
    public var maximum: Double?
    /// The distance between two labels, or on a logarithmic axis the factor between them.
    public var majorUnit: Double?
    /// The base of a logarithmic axis, such as 10. Such an axis cannot show 0 or negative values.
    public var logarithmBase: Double?

    public init(minimum: Double? = nil, maximum: Double? = nil, majorUnit: Double? = nil, logarithmBase: Double? = nil) {
        self.minimum = minimum
        self.maximum = maximum
        self.majorUnit = majorUnit
        self.logarithmBase = logarithmBase
    }

    /// Without what Office does not accept.
    var checked: Self {
        func finite(_ value: Double?) -> Double? { value.flatMap { $0.isFinite ? $0 : nil } }
        var result = Self(
            minimum: finite(minimum), maximum: finite(maximum), majorUnit: finite(majorUnit).flatMap { $0 > 0 ? $0 : nil },
            logarithmBase: finite(logarithmBase).flatMap { (2...1_000).contains($0) ? $0 : nil }
        )
        if result.logarithmBase != nil {
            if let low = result.minimum, low <= 0 { result.minimum = nil }
            if let high = result.maximum, high <= 0 { result.maximum = nil }
            if let factor = result.majorUnit, factor <= 1 { result.majorUnit = nil }
        }
        if let low = result.minimum, let high = result.maximum, low >= high { (result.minimum, result.maximum) = (nil, nil) }
        return result
    }
}

/// An axis on which categories stand at their dates (`c:dateAx`).
struct ChartDateAxis: Sendable, Hashable {
    enum Unit: String, Sendable, Comparable {
        case days, months, years

        private var rank: Int { self == .days ? 0 : self == .months ? 1 : 2 }
        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
    }

    struct Step: Sendable, Hashable {
        var count: Int
        var unit: Unit
    }

    /// `nil` takes the unit that the dates have in common.
    var base: Unit?
    var major: Step?
    /// Days, as in cells.
    var minimum: Double?
    var maximum: Double?
}

/// How a chart shows points without a value (`c:dispBlanksAs`).
enum ChartBlanks: String, Sendable {
    case gap, zero, span

    /// What Office does in a chart of this kind, after [MS-OI29500] 2.1.1452.
    func supported(by kind: ChartKind) -> Self {
        switch kind {
        case .lineStacked, .linePercentStacked, .areaStacked, .areaPercentStacked: .zero
        case .line, .scatter, .scatterLines, .bubble, .radar, .radarFilled: self
        default: self == .span ? .gap : self
        }
    }
}
