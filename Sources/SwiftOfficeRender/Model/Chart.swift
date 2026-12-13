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

public struct ChartSeries: Sendable, Hashable, Codable {
    public var name: String
    public var values: [Double]
    /// Optional X values for XY scatter and bubble charts.
    public var xValues: [Double]?
    /// Optional bubble sizes for bubble charts.
    public var bubbleSizes: [Double]?
    public var color: SlideColor?

    public init(
        name: String,
        values: [Double],
        xValues: [Double]? = nil,
        bubbleSizes: [Double]? = nil,
        color: SlideColor? = nil
    ) {
        self.name = name
        self.values = values.map { $0.isFinite ? $0 : 0.0 }
        self.xValues = xValues?.map { $0.isFinite ? $0 : 0.0 }
        self.bubbleSizes = bubbleSizes?.map { $0.isFinite ? max(0, $0) : 0.0 }
        self.color = color
    }
}

public struct SlideChart: Sendable, Hashable, Codable {
    public var kind: ChartKind
    public var title: String?
    public var categories: [String]
    public var series: [ChartSeries]
    public var legendPosition: ChartLegendPosition
    public var showsDataLabels: Bool
    public var numberFormat: String
    public var categoryAxisTitle: String?
    public var valueAxisTitle: String?

    public init(
        _ kind: ChartKind,
        title: String? = nil,
        categories: [String] = [],
        series: [ChartSeries],
        legendPosition: ChartLegendPosition = .bottom,
        showsDataLabels: Bool = false,
        numberFormat: String = "General",
        categoryAxisTitle: String? = nil,
        valueAxisTitle: String? = nil
    ) {
        self.kind = kind
        self.title = title
        self.categories = categories
        self.series = series
        self.legendPosition = legendPosition
        self.showsDataLabels = showsDataLabels
        self.numberFormat = numberFormat
        self.categoryAxisTitle = categoryAxisTitle
        self.valueAxisTitle = valueAxisTitle
    }
}
