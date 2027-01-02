import SwiftOfficeCore

/// Sizes, distances and lines of a chart that no public property shows.
///
/// The values here are those that `DrawingMLChartWriter` gives a new chart, so that its pages look like the saved file. The
/// reader fills in what a file says, and what Office does where the file says nothing. Saving keeps all of it in the chart
/// part.
package struct ChartLook: Sendable, Hashable {
    /// Points. Office takes 10 where a file has no size.
    var fontSize = 10.0
    var titleSize = 14.0
    var isTitleBold = true
    var valueSize: Double?
    var categorySize: Double?
    var legendSize: Double?

    /// Bars of one axis.
    struct Bars: Sendable, Hashable {
        /// The room between categories, as a share of the breadth of a bar.
        var gap = 1.5
        /// How much of a bar the next one covers. `nil` puts stacks on each other and the bars of a group side by side.
        var overlap: Double?
    }

    var holeSize = 55
    var bars = Bars()
    var secondaryBars = Bars()

    static let thinLine = OfficeStrokeStyle(
        width: .pt(0.75), color: .modified(.scheme(.text1), [.luminanceModulation(15), .luminanceOffset(85)])
    )
    /// Whether the file says how large the plot is.
    var hasPlotLayout = false
    /// The lines at the steps of the value axis, of the axis itself and of the category axis. `nil` for none.
    package var valueGrid: OfficeStrokeStyle? = thinLine
    package var categoryGrid: OfficeStrokeStyle?
    var valueLine: OfficeStrokeStyle?
    var categoryLine: OfficeStrokeStyle? = thinLine
    var secondaryValueLine: OfficeStrokeStyle?

    /// One `lineChart`, `stockChart` and so on of a plot.
    struct PlotKey: Sendable, Hashable {
        let kind: ChartKind
        let isSecondary: Bool
    }

    /// Lines and bars between the series of a line or stock chart, at each category.
    struct RangeMarks: Sendable, Hashable {
        struct Bar: Sendable, Hashable {
            var fill: OfficeFillStyle
            var line: OfficeStrokeStyle?
        }

        /// From the highest to the lowest value.
        var highLow: OfficeStrokeStyle?
        /// From the first to the last series, for a last value above the first one and below it.
        var up: Bar?
        var down: Bar?
        /// The room between two bars, as a share of their breadth.
        var gap = 1.5

        static let usualLine = OfficeStrokeStyle(width: .pt(0.75), color: .scheme(.text1))

        /// Those of a new stock chart. The bars need the opening values.
        init(seriesCount: Int) {
            highLow = Self.usualLine
            guard seriesCount >= 4 else { return }
            (up, down) = (Bar(fill: .scheme(.background1), line: Self.usualLine), Bar(fill: .scheme(.text1), line: Self.usualLine))
        }

        init?(_ plot: XMLElement) {
            highLow = plot.firstChild(localName: "hiLowLines").flatMap(ChartLook.line)
            if let bars = plot.firstChild(localName: "upDownBars") {
                let usual = Self(seriesCount: 4)
                func bar(_ name: String, _ usual: Bar?) -> Bar? {
                    guard let node = bars.firstChild(localName: name) else { return nil }
                    let properties = node.firstChild(localName: "spPr")
                    let fill = ChartShapeReader.parseFill(in: properties, styleEl: nil)
                    let hasFill = properties?.elementChildren.contains { $0.localName.hasSuffix("Fill") } == true
                    return Bar(fill: hasFill ? fill : usual?.fill ?? fill, line: ChartLook.line(in: node))
                }
                (up, down) = (bar("upBars", usual.up), bar("downBars", usual.down))
                let width = bars.firstChild(localName: "gapWidth")?.attribute(localName: "val")
                gap = min(max(width.flatMap { DrawingMLChartReader.number($0.replacing("%", with: "")) } ?? 150, 0), 500) / 100
            }
            if highLow == nil, up == nil, down == nil, plot.localName != "stockChart" { return nil }
        }
    }

    /// Those of a file. A stock chart is always here, also without any.
    var rangeMarks: [PlotKey: RangeMarks] = [:]

    func rangeMarks(of key: PlotKey, seriesCount: Int) -> RangeMarks? {
        rangeMarks[key] ?? (key.kind == .stock ? RangeMarks(seriesCount: seriesCount) : nil)
    }

    /// The entries that someone deleted from the legend: numbers of series, then of trendlines, or of points.
    var hiddenLegendEntries: Set<Int> = []

    /// The colors that a file gives the steps of a surface.
    var bandFills: [Int: OfficeFillStyle] = [:]
    /// A surface that is only lines.
    var isWireframe = false

    /// The color whose shades the style of the chart gives to everything without one. `nil` for the row of accent colors.
    var styleColor: OfficeColor?

    /// Sizes of the file times this are sizes on the page. Sheets print charts smaller or larger.
    package var zoom = 1.0

    /// A size of the file, or the usual one, in points of the page.
    func points(_ size: Double? = nil) -> Double { max(1, (size ?? fontSize) * zoom) }

    /// How many steps of a value axis have room. Measured in PowerPoint: labels above each other need a little more than
    /// their height, and labels beside each other the same width for short and long numbers.
    ///
    /// PowerPoint counts before it knows the size of the plot, unless the file gives it: without the last line of text in
    /// the height, and with the names of the categories in the width. `room` is the plot with everything around it.
    func steps(along length: Length, in room: Length? = nil, isHorizontal: Bool) -> Double {
        let size = valueSize ?? fontSize
        let length = hasPlotLayout ? length.points / zoom
            : isHorizontal ? (room ?? length).points / zoom : length.points / zoom - size * 1.2
        return length / (isHorizontal ? 42 : max(4, 1.4 * size - 2.4))
    }

    /// Of a new chart.
    init(new kind: ChartKind) {
        if kind.isXY { categoryLine = nil }
    }

    init(of space: XMLElement, plotArea: XMLElement, category: XMLElement?, value: XMLElement?, secondValue: XMLElement?) {
        styleColor = Self.styleColor(space)
        fontSize = Self.textSize(space) ?? fontSize
        let title = space.firstChild(localName: "chart")?.firstChild(localName: "title")
        // The usual title is larger than the other texts.
        titleSize = Self.titleSize(title) ?? (Self.textSize(space).map { $0 * 1.2 } ?? 18)
        isTitleBold = title.flatMap(Self.titleProperties)?.attribute(localName: "b").map { $0 == "1" || $0 == "true" } ?? true
        let legend = space.firstChild(localName: "chart")?.firstChild(localName: "legend")
        legendSize = Self.textSize(legend)
        hiddenLegendEntries = Set((legend?.children(localName: "legendEntry") ?? []).compactMap { entry in
            guard let delete = entry.firstChild(localName: "delete"),
                  DrawingMLChartReader.parseOptionalBool(delete.attribute(localName: "val")) ?? true else { return nil }
            return entry.firstChild(localName: "idx")?.attribute(localName: "val").flatMap(Int.init)
        })

        (valueSize, categorySize) = (Self.textSize(value), Self.textSize(category))
        (valueGrid, categoryGrid) = (Self.grid(value), Self.grid(category))
        (valueLine, categoryLine, secondaryValueLine) = (Self.line(of: value), Self.line(of: category), Self.line(of: secondValue))
        if let surface = plotArea.elementChildren.first(where: { $0.localName == "surfaceChart" || $0.localName == "surface3DChart" }) {
            isWireframe = surface.firstChild(localName: "wireframe").map {
                DrawingMLChartReader.parseOptionalBool($0.attribute(localName: "val")) ?? true
            } ?? true
            for band in surface.firstChild(localName: "bandFmts")?.children(localName: "bandFmt") ?? [] {
                guard let index = band.firstChild(localName: "idx")?.attribute(localName: "val").flatMap(Int.init) else { continue }
                let fill = ChartShapeReader.parseFill(in: band.firstChild(localName: "spPr"), styleEl: nil)
                if fill != .none { bandFills[index] = fill }
            }
        }

        hasPlotLayout = plotArea.firstChild(localName: "layout")?.firstChild(localName: "manualLayout") != nil
        if let raw = plotArea.firstChild(localName: "doughnutChart")?.firstChild(localName: "holeSize")?.attribute(localName: "val"),
           let percent = DrawingMLChartReader.number(raw.replacing("%", with: "")) {
            holeSize = clampedInt(percent.rounded(), min: 10, max: 90)
        }
        let groups = plotArea.children(localName: "barChart").map { group in
            func number(_ name: String) -> Double? {
                let text = group.firstChild(localName: name)?.attribute(localName: "val")
                return text.flatMap { DrawingMLChartReader.number($0.replacing("%", with: "")) }
            }
            // Without `c:overlap`, Office puts the parts of a stack beside each other as well.
            return Bars(
                gap: min(max(number("gapWidth") ?? 150, 0), 500) / 100, overlap: min(max(number("overlap") ?? 0, -100), 100) / 100
            )
        }
        bars = groups.first ?? bars
        secondaryBars = groups.dropFirst().first ?? bars
    }

    /// The style of a chart is a number (`c:style`, ECMA-376-1 §21.2.2.227). Of every eight styles the first is grey, the
    /// second uses all accents and the others shades of a single one.
    private static func styleColor(_ space: XMLElement) -> OfficeColor? {
        // Newer versions of Office put it beside a number of their own.
        let node = space.firstChild(localName: "style")
            ?? space.children(localName: "AlternateContent").lazy
                .compactMap { $0.firstChild(localName: "Fallback")?.firstChild(localName: "style") }.first
        guard let number = node?.attribute(localName: "val").flatMap(Int.init), (1...48).contains(number), number % 8 != 2 else {
            return nil
        }
        let accents: [SchemeColor] = [.accent1, .accent2, .accent3, .accent4, .accent5, .accent6]
        return .scheme(number % 8 == 1 ? .text1 : accents[(number + 5) % 8])
    }

    /// The size of the texts in an element of a chart.
    static func textSize(_ node: XMLElement?) -> Double? {
        size(textProperties(node))
    }

    static func textProperties(_ node: XMLElement?) -> XMLElement? {
        node?.firstChild(localName: "txPr")?.firstChild(localName: "p")?.firstChild(localName: "pPr")?.firstChild(localName: "defRPr")
    }

    private static func size(_ properties: XMLElement?) -> Double? {
        properties?.attribute(localName: "sz").flatMap(DrawingMLChartReader.number)
            .flatMap { (100...400_000).contains($0) ? $0 / 100 : nil }
    }

    private static func titleSize(_ title: XMLElement?) -> Double? { size(title.flatMap(titleProperties)) ?? textSize(title) }

    /// The format of the first piece of a title, or of its paragraph.
    private static func titleProperties(_ title: XMLElement) -> XMLElement? {
        guard let paragraph = title.firstChild(localName: "tx")?.firstChild(localName: "rich")?.firstChild(localName: "p") else {
            return textProperties(title)
        }
        let run = paragraph.firstChild(localName: "r")?.firstChild(localName: "rPr")
        return size(run) != nil ? run : paragraph.firstChild(localName: "pPr")?.firstChild(localName: "defRPr") ?? run
    }

    private static func grid(_ axis: XMLElement?) -> OfficeStrokeStyle? {
        axis?.firstChild(localName: "majorGridlines").flatMap { line(in: $0) }
    }

    private static func line(of axis: XMLElement?) -> OfficeStrokeStyle? {
        guard let axis, DrawingMLChartReader.labels(of: axis) != .deleted else { return nil }
        return line(in: axis)
    }

    /// Black and thin where the file does not say more.
    static func line(in node: XMLElement) -> OfficeStrokeStyle? {
        let usual = OfficeStrokeStyle(width: .pt(0.75), color: .scheme(.text1))
        guard let own = node.firstChild(localName: "spPr")?.firstChild(localName: "ln") else { return usual }
        guard own.firstChild(localName: "noFill") == nil else { return nil }
        guard own.firstChild(localName: "solidFill") != nil else { return usual }
        var stroke = ChartShapeReader.parseStroke(own, styleEl: nil) ?? usual
        if own.attribute(localName: "w") == nil { stroke.width = .pt(0.75) }
        return stroke
    }
}

/// The marks on the points of a line.
struct ChartMarker: Sendable, Hashable {
    /// `c:symbol`, or `nil` for the one that Office gives a series by its number.
    var symbol: String?
    var size = 5.0
    var color: OfficeColor?

    /// What a new chart is saved with.
    static func usual(for kind: ChartKind) -> ChartMarker {
        switch kind {
        case .scatter, .scatterLines: ChartMarker(symbol: "circle", size: 6)
        case .radar: ChartMarker(symbol: "circle")
        default: ChartMarker(symbol: "none")
        }
    }

    init(symbol: String?, size: Double = 5) { (self.symbol, self.size) = (symbol, size) }

    /// Without a symbol in the file, Office shows its own, whatever `c:marker` of the plot says.
    init(series node: XMLElement) {
        let marker = node.firstChild(localName: "marker")
        let name = marker?.firstChild(localName: "symbol")?.attribute(localName: "val")
        symbol = name == "auto" ? nil : name
        let own = marker?.firstChild(localName: "size")?.attribute(localName: "val").flatMap(DrawingMLChartReader.number)
        size = min(max(own ?? (symbol == nil ? 7 : 5), 2), 72)
        color = marker?.firstChild(localName: "spPr")?.firstChild(localName: "solidFill").flatMap(DrawingMLColorReader.read)
    }

    private static let automatic = ["diamond", "square", "triangle", "x", "star", "circle", "plus", "dot", "dash"]

    func symbol(forSeries index: Int) -> String { symbol ?? Self.automatic[index % Self.automatic.count] }
}
