import Foundation
import SwiftOfficeCore

/// Type of chart. Columns are vertical and bars are horizontal. Percent-stacked charts show each category as 100
/// percent.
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
    /// Points only.
    case scatter
    /// Points joined by lines.
    case scatterLines
    case bubble
    case radar
    case radarFilled
    /// High, low and close of each day, in this order, or open, high, low and close. Volumes are columns in a series of their
    /// own kind.
    case stock
    /// Values over an area of categories and series. Pages show it from above, with a color for each step of the value axis.
    case surface

    var isPercent: Bool {
        [.columnPercentStacked, .barPercentStacked, .linePercentStacked, .areaPercentStacked].contains(self)
    }
    /// Whether both axes have numbers.
    var isXY: Bool { self == .scatter || self == .scatterLines || self == .bubble }
    var isHorizontalBar: Bool { self == .barClustered || self == .barStacked || self == .barPercentStacked }
    var isBarOrColumn: Bool { isHorizontalBar || self == .columnClustered || self == .columnStacked || self == .columnPercentStacked }
    var isArea: Bool { self == .area || self == .areaStacked || self == .areaPercentStacked }
    var isStacked: Bool { isPercent || [.columnStacked, .barStacked, .lineStacked, .areaStacked].contains(self) }
}

/// Where the legend is. `none` hides it.
public enum ChartLegendPosition: String, Sendable, Hashable, Codable, CaseIterable {
    case none
    case bottom = "b"
    case top = "t"
    case right = "r"
    case left = "l"
}

/// Where the category axis meets the value axis.
public enum ChartAxisCrosses: String, Sendable, Hashable, Codable, CaseIterable {
    /// At zero, or at the nearest end of the axis when zero is not on it.
    case autoZero
    /// At the smallest value.
    case min
    /// At the largest value.
    case max
}

/// What a file says about the axes of a chart beyond the properties of `OfficeChart`.
struct ChartAxisLayout: Sendable, Hashable {
    /// Where the labels stand, or that the axis has none or is not shown at all.
    enum Labels: String, Sendable { case nextTo, low, high, none, deleted }

    /// Whether the value axis runs from top to bottom, or from right to left in a bar chart.
    var reversesValues = false
    var reversesSecondaryValues = false
    /// Where the value axis meets the category axis, or the X axis.
    var valueAxisCrosses = ChartAxisCrosses.autoZero
    /// The number of a category from 1, or a value on the X axis.
    var valueAxisCrossesAt: Double?
    var categoryLabels = Labels.nextTo
    var valueLabels = Labels.nextTo
    var secondaryValueLabels = Labels.nextTo
    /// The steps between the labels of an axis, if lines or marks show them. Without a unit, there are four of them.
    struct MinorGrid: Sendable, Hashable {
        var unit: Double?
        var hasLines: Bool

        init?(_ axis: SwiftOfficeCore.XMLElement?) {
            guard let axis else { return nil }
            hasLines = axis.firstChild(localName: "minorGridlines") != nil
            guard hasLines || TickMarks(axis).minor != .none else { return nil }
            unit = DrawingMLChartReader.number(axis.firstChild(localName: "minorUnit")?.attribute(localName: "val") ?? "")
        }
    }

    var minorGrid: MinorGrid?
    var secondaryMinorGrid: MinorGrid?
    var xMinorGrid: MinorGrid?

    /// The short lines on an axis at its steps (`c:majorTickMark`, `c:minorTickMark`).
    struct TickMarks: Sendable, Hashable {
        enum Side: String, Sendable { case none, inside = "in", outside = "out", cross }

        var major = Side.none
        var minor = Side.none

        init() {}

        /// Measured in Excel 16.112: an axis without these elements has marks on its outer side and none between them. The schema
        /// has marks on both sides for an element without a value.
        init(_ axis: SwiftOfficeCore.XMLElement?) {
            guard let axis, DrawingMLChartReader.labels(of: axis) != .deleted else { return }
            func side(_ name: String, _ usual: Side) -> Side {
                axis.firstChild(localName: name).map { $0.attribute(localName: "val").flatMap(Side.init) ?? .cross } ?? usual
            }
            (major, minor) = (side("majorTickMark", .outside), side("minorTickMark", .none))
        }
    }

    /// Those of the category axis, or of the X axis.
    var categoryTicks = TickMarks()
    var valueTicks = TickMarks()
    var secondaryValueTicks = TickMarks()
    /// How many categories stand between two marks.
    var categoryTickInterval = 1

    /// The number format of categories that are numbers, or of X values.
    var categoryFormat: String?
    var secondaryFormat: String?
    var dates: ChartDateAxis?
    var uses1904DateSystem = false
    var blanks = ChartBlanks.gap

    /// The X axis of the second pair, if it is to be seen.
    struct SecondaryX: Sendable, Hashable {
        var scale: ChartAxisScale
        var isReversed: Bool
        var labels: Labels
        var format: String?
    }

    var secondaryX: SecondaryX?
}

/// What `OfficeChart` said about labels when it was read. Later changes go before the labels of single points.
struct ChartLabelState: Sendable, Hashable {
    let showsValues: Bool
    let showsPercent: Bool
    let numberFormat: String
}

/// Something that no public property shows and JSON does not keep, so it does not make values different.
package struct FromFile<Value: Sendable>: Sendable, Hashable {
    package var value: Value

    package init(value: Value) { self.value = value }

    package static func == (lhs: Self, rhs: Self) -> Bool { true }
    package func hash(into hasher: inout Hasher) {}
}

extension OfficeChart {
    /// A line or area shares the orientation of the bars, even when it comes first in the plot.
    var usesHorizontalBars: Bool {
        if kind.isBarOrColumn { return kind.isHorizontalBar }
        return series.contains { $0.seriesKind?.isHorizontalBar == true }
    }

    /// The kind includes the grouping (clustered, stacked or percent-stacked). Keep the source order within each axis.
    struct PlotGroup {
        let kind: ChartKind
        let usesSecondaryAxis: Bool
        var indices: [Int]
    }

    func effectiveKind(of series: ChartSeries) -> ChartKind {
        kind == .pie || kind == .doughnut ? kind : series.seriesKind ?? kind
    }

    func plotGroups() -> [PlotGroup] {
        let radial = kind == .pie || kind == .doughnut
        var groups: [PlotGroup] = []
        for (index, item) in series.enumerated() {
            let type = effectiveKind(of: item)
            let secondary = !radial && item.usesSecondaryAxis
            if let group = groups.firstIndex(where: { $0.kind == type && $0.usesSecondaryAxis == secondary }) {
                groups[group].indices.append(index)
            } else {
                groups.append(PlotGroup(kind: type, usesSecondaryAxis: secondary, indices: [index]))
            }
        }
        return groups.isEmpty ? [PlotGroup(kind: kind, usesSecondaryAxis: false, indices: [])] : groups
    }

    /// The chart as a file can have it: a stock chart needs three or four series on an axis, so others become lines. Excel has no
    /// second axis in a chart with a surface.
    func savable() -> OfficeChart {
        var copy = self
        let surfaces = series.indices.filter { effectiveKind(of: series[$0]) == .surface }
        if !surfaces.isEmpty {
            for index in series.indices { copy.series[index].usesSecondaryAxis = false }
            if surfaces.count == series.count { copy.useKind(.surface) }
        }
        return copy.withLines { $0.kind == .stock && !(3...4).contains($0.indices.count) }
    }

    /// The chart as pages show it. From above, a surface would cover the other series, so together with them it is lines.
    func drawable() -> OfficeChart {
        let chart = savable()
        return chart.plotGroups().count > 1 ? chart.withLines { $0.kind == .surface } : chart
    }

    private func withLines(where isLines: (PlotGroup) -> Bool) -> OfficeChart {
        let indices = plotGroups().filter(isLines).flatMap(\.indices)
        guard !indices.isEmpty else { return self }
        var copy = self
        for index in indices { copy.series[index].seriesKind = .line }
        // The kind of the chart is that of one of its series.
        copy.useKind(copy.series.contains { copy.effectiveKind(of: $0) == kind } ? kind : .line)
        return copy
    }

    private mutating func useKind(_ kind: ChartKind) {
        self.kind = kind
        for index in series.indices where series[index].seriesKind == kind { series[index].seriesKind = nil }
    }

    /// Gives new stock charts the look that their file will have: no lines, and a dash at each close where no bar ends at it.
    mutating func markNewStock() {
        for group in plotGroups() where group.kind == .stock {
            for index in group.indices where series[index].looks.marker == nil {
                let hasDash = group.indices.count == 3 && index == group.indices.last
                var marker = ChartMarker(symbol: hasDash ? "dash" : "none", size: 7)
                marker.color = .scheme(.text1)
                (series[index].looks.marker, series[index].looks.hidesLine) = (marker, true)
            }
        }
    }

    /// Gives everything without a colour of its own a shade of the style of the chart: the points of a pie or of an only
    /// series whose points differ, otherwise the series.
    mutating func shadeByStyle() {
        guard let base = look.styleColor else { return }
        let variesPoints = kind == .pie || kind == .doughnut || VisualElements.variesBars(of: self)
        for index in series.indices {
            if variesPoints {
                series[index].looks.styleColor = base
            } else {
                series[index].looks.automaticColor = base.styleShade(index, of: series.count)
            }
        }
    }
}

/// One row of numbers in a chart. The initializer replaces values that are not finite with 0.
public struct ChartSeries: Sendable, Hashable, Codable {
    public var name: String
    /// One number for each entry of `OfficeChart.categories`. For scatter and bubble charts, the Y values.
    public var values: [Double] {
        didSet {
            if !blankPoints.isEmpty { blankPoints = blankPoints.filter { values.indices.contains($0) && values[$0] == 0 } }
        }
    }
    /// Assign once so that normalizing a whole series checks the blank points only once.
    mutating func normalizePercent(by totals: [Double], scales: [Double]) {
        values = values.enumerated().map { point, value in
            totals[point] > 0 && value.isFinite ? (value / scales[point]) / totals[point] : 0
        }
    }

    func xValue(at index: Int, categories: [String]) -> Double {
        if let xValues, xValues.indices.contains(index) { return xValues[index].isFinite ? xValues[index] : 0 }
        return (index < categories.count ? DrawingMLChartReader.number(categories[index]) : nil) ?? Double(index + 1)
    }

    /// Places in `values` without a number, such as an empty cell. The value there is 0, and lines have a gap.
    ///
    /// Setting a value other than 0 removes its place from here. To show the value 0 itself, remove the place.
    public var blankPoints: Set<Int>
    /// What single points look like in the file that the chart was read from.
    var looks = ChartPointLooks()
    var labels = ChartPointLabels()
    var statistics: ChartStatistics {
        get { fileStatistics.value }
        set { fileStatistics.value = newValue }
    }
    private var fileStatistics = FromFile(value: ChartStatistics())
    /// Optional X values for XY scatter and bubble charts.
    public var xValues: [Double]?
    /// Optional bubble sizes for bubble charts.
    public var bubbleSizes: [Double]?
    /// `nil` takes the next accent color of the theme. Pie charts then use one for each slice.
    public var color: OfficeColor?
    /// Optional per-series chart kind override for combo charts (e.g. `.line` overlaid on `.columnClustered`).
    public var seriesKind: ChartKind?
    /// Whether this series plots against the secondary right-hand value axis.
    public var usesSecondaryAxis: Bool

    private enum CodingKeys: String, CodingKey {
        case name, values, xValues, bubbleSizes, color, seriesKind, usesSecondaryAxis, blankPoints
    }

    public init(
        name: String,
        values: [Double],
        xValues: [Double]? = nil,
        bubbleSizes: [Double]? = nil,
        color: OfficeColor? = nil,
        seriesKind: ChartKind? = nil,
        usesSecondaryAxis: Bool = false,
        blankPoints: Set<Int> = []
    ) {
        self.name = name
        self.values = values.map { $0.isFinite ? $0 : 0.0 }
        self.xValues = xValues?.map { $0.isFinite ? $0 : 0.0 }
        self.bubbleSizes = bubbleSizes?.map { $0.isFinite ? max(0, $0) : 0.0 }
        self.color = color
        self.seriesKind = seriesKind
        self.usesSecondaryAxis = usesSecondaryAxis
        self.blankPoints = blankPoints.filter { values.indices.contains($0) && !(abs(values[$0]) > 0) }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let name = try container.decode(String.self, forKey: .name)
        let values = try container.decode([Double].self, forKey: .values)
        let xValues = try container.decodeIfPresent([Double].self, forKey: .xValues)
        let bubbleSizes = try container.decodeIfPresent([Double].self, forKey: .bubbleSizes)
        let color = try container.decodeIfPresent(OfficeColor.self, forKey: .color)
        let seriesKind = try container.decodeIfPresent(ChartKind.self, forKey: .seriesKind)
        let usesSecondaryAxis = try container.decodeIfPresent(Bool.self, forKey: .usesSecondaryAxis) ?? false
        self.init(
            name: name,
            values: values,
            xValues: xValues,
            bubbleSizes: bubbleSizes,
            color: color,
            seriesKind: seriesKind,
            usesSecondaryAxis: usesSecondaryAxis,
            blankPoints: Set(try container.decodeIfPresent([Int].self, forKey: .blankPoints) ?? [])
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
        if !blankPoints.isEmpty { try container.encode(blankPoints.sorted(), forKey: .blankPoints) }
    }

    /// Also false for text that only differs in how its characters are encoded.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.name.isExactly(rhs.name), lhs.values == rhs.values, lhs.blankPoints == rhs.blankPoints else { return false }
        guard lhs.xValues == rhs.xValues, lhs.bubbleSizes == rhs.bubbleSizes, lhs.color == rhs.color else { return false }
        return lhs.seriesKind == rhs.seriesKind && lhs.usesSecondaryAxis == rhs.usesSecondaryAxis
    }
}

/// A chart with its data. Slides, worksheets and Word documents share this type.
public struct OfficeChart: Sendable, Hashable, Codable {
    public var kind: ChartKind
    public var title: String?
    /// Labels of the category axis, or of the slices of a pie. Not used by scatter and bubble charts.
    public var categories: [String]
    public var series: [ChartSeries]
    public var legendPosition: ChartLegendPosition
    /// Shows the value of each point, or the size of a bubble. In a chart from a file, it is also `true` if only some series
    /// have labels, or if they show names. Pages show what the file says until you change this.
    public var showsDataLabels: Bool
    /// Shows the share of each slice. For pie and doughnut charts only.
    public var showsPercentDataLabels: Bool
    /// Excel number format for the value axis and the data labels, such as `0.0%` or `#,##0`. `General` shows plain
    /// numbers.
    public var numberFormat: String
    public var categoryAxisTitle: String?
    public var valueAxisTitle: String?
    public var secondaryValueAxisTitle: String?
    /// Where the category axis meets the main value axis. Ignored when `primaryAxisCrossesAt` is set.
    public var primaryAxisCrosses: ChartAxisCrosses
    /// An exact value on the main value axis at which the category axis meets it.
    public var primaryAxisCrossesAt: Double?
    /// The same as `primaryAxisCrosses`, for the axis of series with `usesSecondaryAxis`.
    public var secondaryAxisCrosses: ChartAxisCrosses
    public var secondaryAxisCrossesAt: Double?
    /// Whether categories run the other way: from top to bottom in a bar chart, from right to left in others. For scatter
    /// and bubble charts, this turns the X axis around.
    ///
    /// Office starts bar charts at the bottom, so `true` puts the first category on top. This is "Categories in reverse
    /// order" in Excel, and also moves the value axis to the other side.
    public var reversesCategories: Bool
    /// Limits and steps of the main value axis. The 100% of a percent-stacked chart is 1. A pie has no axes and loses them when
    /// it is saved.
    public var valueAxisScale: ChartAxisScale
    /// The same for the axis of series with `usesSecondaryAxis`.
    public var secondaryValueAxisScale: ChartAxisScale
    /// The same for the X axis of scatter and bubble charts. Not used by others.
    public var xAxisScale: ChartAxisScale
    var axes: ChartAxisLayout {
        get { fileAxes.value }
        set { fileAxes.value = newValue }
    }
    private var fileAxes = FromFile(value: ChartAxisLayout())
    package var look: ChartLook {
        get { fileLook.value ?? ChartLook(new: kind) }
        set { fileLook.value = newValue }
    }
    private var fileLook = FromFile<ChartLook?>(value: nil)
    private var fileLabels = FromFile<ChartLabelState?>(value: nil)

    private var labelState: ChartLabelState {
        ChartLabelState(showsValues: showsDataLabels, showsPercent: showsPercentDataLabels, numberFormat: numberFormat)
    }

    /// Whether labels look as in the file that the chart was read from.
    var hasLabelsOfFile: Bool { fileLabels.value == labelState }

    mutating func keepLabelsOfFile() { fileLabels.value = labelState }

    private enum CodingKeys: String, CodingKey {
        case kind, title, categories, series, legendPosition, showsDataLabels
        case showsPercentDataLabels, numberFormat, categoryAxisTitle, valueAxisTitle, secondaryValueAxisTitle
        case primaryAxisCrosses, primaryAxisCrossesAt, secondaryAxisCrosses, secondaryAxisCrossesAt
        case reversesCategories, valueAxisScale, secondaryValueAxisScale, xAxisScale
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
        secondaryAxisCrossesAt: Double? = nil,
        reversesCategories: Bool = false,
        valueAxisScale: ChartAxisScale = ChartAxisScale(),
        secondaryValueAxisScale: ChartAxisScale = ChartAxisScale(),
        xAxisScale: ChartAxisScale = ChartAxisScale()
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
        self.reversesCategories = reversesCategories
        self.valueAxisScale = valueAxisScale
        self.secondaryValueAxisScale = secondaryValueAxisScale
        self.xAxisScale = xAxisScale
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
        self.reversesCategories = try container.decodeIfPresent(Bool.self, forKey: .reversesCategories) ?? false
        self.valueAxisScale = try container.decodeIfPresent(ChartAxisScale.self, forKey: .valueAxisScale) ?? ChartAxisScale()
        self.secondaryValueAxisScale = try container.decodeIfPresent(ChartAxisScale.self, forKey: .secondaryValueAxisScale)
            ?? ChartAxisScale()
        self.xAxisScale = try container.decodeIfPresent(ChartAxisScale.self, forKey: .xAxisScale) ?? ChartAxisScale()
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
        if reversesCategories { try container.encode(true, forKey: .reversesCategories) }
        for (scale, key) in [
            (valueAxisScale, CodingKeys.valueAxisScale), (secondaryValueAxisScale, .secondaryValueAxisScale), (xAxisScale, .xAxisScale)
        ] where scale != ChartAxisScale() {
            try container.encode(scale, forKey: key)
        }
    }

    /// Also false for text that only differs in how its characters are encoded.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.kind == rhs.kind, lhs.title.isExactly(rhs.title), lhs.categories.isExactly(rhs.categories) else { return false }
        guard lhs.series == rhs.series, lhs.legendPosition == rhs.legendPosition else { return false }
        guard lhs.showsDataLabels == rhs.showsDataLabels, lhs.showsPercentDataLabels == rhs.showsPercentDataLabels else { return false }
        guard lhs.numberFormat.isExactly(rhs.numberFormat), lhs.categoryAxisTitle.isExactly(rhs.categoryAxisTitle) else { return false }
        guard lhs.valueAxisTitle.isExactly(rhs.valueAxisTitle) else { return false }
        guard lhs.secondaryValueAxisTitle.isExactly(rhs.secondaryValueAxisTitle) else { return false }
        guard lhs.primaryAxisCrosses == rhs.primaryAxisCrosses else { return false }
        guard lhs.primaryAxisCrossesAt == rhs.primaryAxisCrossesAt else { return false }
        guard lhs.secondaryAxisCrosses == rhs.secondaryAxisCrosses else { return false }
        guard lhs.reversesCategories == rhs.reversesCategories, lhs.valueAxisScale == rhs.valueAxisScale else { return false }
        guard lhs.secondaryValueAxisScale == rhs.secondaryValueAxisScale, lhs.xAxisScale == rhs.xAxisScale else { return false }
        return lhs.secondaryAxisCrossesAt == rhs.secondaryAxisCrossesAt
    }
}
