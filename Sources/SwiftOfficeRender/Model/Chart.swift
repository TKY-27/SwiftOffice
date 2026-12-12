import SwiftOfficeCore
import Foundation

public enum ChartKind: String, Sendable, Hashable, Codable, CaseIterable {
    case columnClustered
    case columnStacked
    case barClustered
    case barStacked
    case line
    case area
    case pie
    case doughnut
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
    public var color: SlideColor?

    public init(name: String, values: [Double], color: SlideColor? = nil) {
        self.name = name
        self.values = values.map { $0.isFinite ? $0 : 0.0 }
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

    public init(
        _ kind: ChartKind,
        title: String? = nil,
        categories: [String],
        series: [ChartSeries],
        legendPosition: ChartLegendPosition = .bottom,
        showsDataLabels: Bool = false,
        numberFormat: String = "General"
    ) {
        self.kind = kind
        self.title = title
        self.categories = categories
        self.series = series
        self.legendPosition = legendPosition
        self.showsDataLabels = showsDataLabels
        self.numberFormat = numberFormat
    }
}
