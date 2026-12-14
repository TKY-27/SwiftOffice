import SwiftOfficeCore
import Foundation

public enum ChartKind: String, Sendable, Hashable, Codable, CaseIterable {
    case columnClustered
    case columnStacked
    case columnPercentStacked
    case barClustered
    case barStacked
    case barPercentStacked
    case line
    case lineStacked
    case linePercentStacked
    case area
    case areaStacked
    case areaPercentStacked
    case pie
    case doughnut
    case scatter
    case scatterLines
    case bubble
    case radar
    case radarFilled
}

public enum ChartLegendPosition: String, Sendable, Hashable, Codable, CaseIterable {
    case none
    case bottom = "b"
    case top = "t"
    case right = "r"
    case left = "l"
}

public enum ChartAxisCrosses: String, Sendable, Hashable, Codable, CaseIterable {
    case autoZero
    case min
    case max
}

public struct ChartSeries: Sendable, Hashable, Codable {
    public var name: String
    public var values: [Double]
    /// Optional X values for XY scatter and bubble charts.
    public var xValues: [Double]?
    /// Optional bubble sizes for bubble charts.
    public var bubbleSizes: [Double]?
    public var color: SlideColor?
    /// Optional per-series chart kind override for combo charts (e.g. `.line` overlaid on `.columnClustered`).
    public var seriesKind: ChartKind?
    /// Whether this series plots against the secondary right-hand value axis.
    public var usesSecondaryAxis: Bool

    private enum CodingKeys: String, CodingKey {
        case name, values, xValues, bubbleSizes, color, seriesKind, usesSecondaryAxis
    }

    public init(
        name: String,
        values: [Double],
        xValues: [Double]? = nil,
        bubbleSizes: [Double]? = nil,
        color: SlideColor? = nil,
        seriesKind: ChartKind? = nil,
        usesSecondaryAxis: Bool = false
    ) {
        self.name = name
        self.values = values.map { $0.isFinite ? $0 : 0.0 }
        self.xValues = xValues?.map { $0.isFinite ? $0 : 0.0 }
        self.bubbleSizes = bubbleSizes?.map { $0.isFinite ? max(0, $0) : 0.0 }
        self.color = color
        self.seriesKind = seriesKind
        self.usesSecondaryAxis = usesSecondaryAxis
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let name = try container.decode(String.self, forKey: .name)
        let values = try container.decode([Double].self, forKey: .values)
        let xValues = try container.decodeIfPresent([Double].self, forKey: .xValues)
        let bubbleSizes = try container.decodeIfPresent([Double].self, forKey: .bubbleSizes)
        let color = try container.decodeIfPresent(SlideColor.self, forKey: .color)
        let seriesKind = try container.decodeIfPresent(ChartKind.self, forKey: .seriesKind)
        let usesSecondaryAxis = try container.decodeIfPresent(Bool.self, forKey: .usesSecondaryAxis) ?? false
        self.init(
            name: name,
            values: values,
            xValues: xValues,
            bubbleSizes: bubbleSizes,
            color: color,
            seriesKind: seriesKind,
            usesSecondaryAxis: usesSecondaryAxis
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(values, forKey: .values)
        try container.encodeIfPresent(xValues, forKey: .xValues)
        try container.encodeIfPresent(bubbleSizes, forKey: .bubbleSizes)
        try container.encodeIfPresent(color, forKey: .color)
        try container.encodeIfPresent(seriesKind, forKey: .seriesKind)
        if usesSecondaryAxis {
            try container.encode(true, forKey: .usesSecondaryAxis)
        }
    }
}

public struct SlideChart: Sendable, Hashable, Codable {
    public var kind: ChartKind
    public var title: String?
    public var categories: [String]
    public var series: [ChartSeries]
    public var legendPosition: ChartLegendPosition
    public var showsDataLabels: Bool
    public var showsPercentDataLabels: Bool
    public var numberFormat: String
    public var categoryAxisTitle: String?
    public var valueAxisTitle: String?
    public var secondaryValueAxisTitle: String?
    public var primaryAxisCrosses: ChartAxisCrosses
    public var primaryAxisCrossesAt: Double?
    public var secondaryAxisCrosses: ChartAxisCrosses
    public var secondaryAxisCrossesAt: Double?

    private enum CodingKeys: String, CodingKey {
        case kind, title, categories, series, legendPosition, showsDataLabels
        case showsPercentDataLabels, numberFormat, categoryAxisTitle, valueAxisTitle, secondaryValueAxisTitle
        case primaryAxisCrosses, primaryAxisCrossesAt, secondaryAxisCrosses, secondaryAxisCrossesAt
    }

    public init(
        _ kind: ChartKind,
        title: String? = nil,
        categories: [String] = [],
        series: [ChartSeries],
        legendPosition: ChartLegendPosition = .bottom,
        showsDataLabels: Bool = false,
        numberFormat: String = "General",
        categoryAxisTitle: String? = nil,
        valueAxisTitle: String? = nil,
        secondaryValueAxisTitle: String? = nil,
        showsPercentDataLabels: Bool = false,
        primaryAxisCrosses: ChartAxisCrosses = .autoZero,
        primaryAxisCrossesAt: Double? = nil,
        secondaryAxisCrosses: ChartAxisCrosses = .autoZero,
        secondaryAxisCrossesAt: Double? = nil
    ) {
        self.kind = kind
        self.title = title
        self.categories = categories
        self.series = series
        self.legendPosition = legendPosition
        self.showsDataLabels = showsDataLabels
        self.showsPercentDataLabels = showsPercentDataLabels
        self.numberFormat = numberFormat
        self.categoryAxisTitle = categoryAxisTitle
        self.valueAxisTitle = valueAxisTitle
        self.secondaryValueAxisTitle = secondaryValueAxisTitle
        self.primaryAxisCrosses = primaryAxisCrosses
        self.primaryAxisCrossesAt = primaryAxisCrossesAt.flatMap { $0.isFinite ? $0 : nil }
        self.secondaryAxisCrosses = secondaryAxisCrosses
        self.secondaryAxisCrossesAt = secondaryAxisCrossesAt.flatMap { $0.isFinite ? $0 : nil }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = try container.decode(ChartKind.self, forKey: .kind)
        self.title = try container.decodeIfPresent(String.self, forKey: .title)
        self.categories = try container.decode([String].self, forKey: .categories)
        self.series = try container.decode([ChartSeries].self, forKey: .series)
        self.legendPosition = try container.decode(ChartLegendPosition.self, forKey: .legendPosition)
        self.showsDataLabels = try container.decode(Bool.self, forKey: .showsDataLabels)
        self.showsPercentDataLabels = try container.decodeIfPresent(Bool.self, forKey: .showsPercentDataLabels) ?? false
        self.numberFormat = try container.decode(String.self, forKey: .numberFormat)
        self.categoryAxisTitle = try container.decodeIfPresent(String.self, forKey: .categoryAxisTitle)
        self.valueAxisTitle = try container.decodeIfPresent(String.self, forKey: .valueAxisTitle)
        self.secondaryValueAxisTitle = try container.decodeIfPresent(String.self, forKey: .secondaryValueAxisTitle)
        self.primaryAxisCrosses = try container.decodeIfPresent(ChartAxisCrosses.self, forKey: .primaryAxisCrosses) ?? .autoZero
        self.primaryAxisCrossesAt = try container.decodeIfPresent(Double.self, forKey: .primaryAxisCrossesAt)
        self.secondaryAxisCrosses = try container.decodeIfPresent(ChartAxisCrosses.self, forKey: .secondaryAxisCrosses) ?? .autoZero
        self.secondaryAxisCrossesAt = try container.decodeIfPresent(Double.self, forKey: .secondaryAxisCrossesAt)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encode(categories, forKey: .categories)
        try container.encode(series, forKey: .series)
        try container.encode(legendPosition, forKey: .legendPosition)
        try container.encode(showsDataLabels, forKey: .showsDataLabels)
        if showsPercentDataLabels {
            try container.encode(true, forKey: .showsPercentDataLabels)
        }
        try container.encode(numberFormat, forKey: .numberFormat)
        try container.encodeIfPresent(categoryAxisTitle, forKey: .categoryAxisTitle)
        try container.encodeIfPresent(valueAxisTitle, forKey: .valueAxisTitle)
        try container.encodeIfPresent(secondaryValueAxisTitle, forKey: .secondaryValueAxisTitle)
        if primaryAxisCrosses != .autoZero {
            try container.encode(primaryAxisCrosses, forKey: .primaryAxisCrosses)
        }
        try container.encodeIfPresent(primaryAxisCrossesAt, forKey: .primaryAxisCrossesAt)
        if secondaryAxisCrosses != .autoZero {
            try container.encode(secondaryAxisCrosses, forKey: .secondaryAxisCrosses)
        }
        try container.encodeIfPresent(secondaryAxisCrossesAt, forKey: .secondaryAxisCrossesAt)
    }
}
