import SwiftOfficeCore

/// Fill and line of a series and of its single points as an opened chart has them (`c:spPr`, `c:dPt`).
///
/// The model has one color for a series. Saving keeps the rest in the chart part, so it takes no part in comparisons
/// and is not in JSON; it only makes pages look like the file.
struct ChartPointLooks: Sendable, Hashable {
    struct Look: Sendable {
        var fill: OfficeFillStyle?
        /// `.some(nil)` for `a:noFill`: no line at all.
        var line: OfficeStrokeStyle??
        /// How far a slice moves out, as a share of the radius.
        var explosion: Double?
    }

    /// The color of the series as read. A new one replaces the look of the series, but not that of its points.
    private var seriesColor: OfficeColor?
    private var series = Look()
    fileprivate var points: [Int: Look] = [:]
    /// The color as read is that of the outline, because the file names no fill.
    private var isOutlineColor = false
    /// The color whose shades the style of the chart (`c:style`) gives to points without one.
    var styleColor: OfficeColor?
    /// The shade that the style of the chart gives to a series without a color.
    var automaticColor: OfficeColor?
    /// `c:varyColors`: the points of an only series have different colors.
    private(set) var isVaried = false
    /// `nil` for a new series.
    var marker: ChartMarker?
    private(set) var isSmooth = false
    /// A new stock chart, whose series have no lines of their own.
    var hidesLine = false
    /// Negative bars are empty, with a black outline.
    private(set) var invertsNegatives = false
    /// Points. The line of a series can have a width and no color.
    private var lineWidth: Double?

    static func == (lhs: Self, rhs: Self) -> Bool { true }
    func hash(into hasher: inout Hasher) {}

    init() {}

    init(series node: SwiftOfficeCore.XMLElement, color: OfficeColor?, isVaried: Bool, kind: ChartKind) {
        (seriesColor, self.isVaried, series, marker) = (color, isVaried, Look(node), ChartMarker(series: node))
        // Office takes both for true if the file says nothing.
        func flag(_ name: String) -> Bool {
            node.firstChild(localName: name).map { DrawingMLChartReader.parseOptionalBool($0.attribute(localName: "val")) ?? true } ?? true
        }
        switch kind {
        case .line, .lineStacked, .linePercentStacked, .scatter, .scatterLines: isSmooth = flag("smooth")
        case .columnClustered, .columnStacked, .columnPercentStacked, .barClustered, .barStacked, .barPercentStacked:
            invertsNegatives = flag("invertIfNegative")
        default: break
        }
        lineWidth = node.firstChild(localName: "spPr")?.firstChild(localName: "ln")?.attribute(localName: "w")
            .flatMap(DrawingMLChartReader.number).map { min(max($0 / 12_700, 0), 1_584) }
        let properties = node.firstChild(localName: "spPr")
        isOutlineColor = properties?.firstChild(localName: "solidFill") == nil && properties?.firstChild(localName: "ln") != nil
        for point in node.children(localName: "dPt") {
            guard let index = point.firstChild(localName: "idx")?.attribute(localName: "val").flatMap(Int.init) else { continue }
            points[index] = Look(point)
        }
    }

    /// The line through the points of a series, or `nil` if the file has it without one.
    func line(color: OfficeColor?, automatic: OfficeColor, width: Double = 2.25) -> OfficeStrokeStyle? {
        guard !hidesLine else { return nil }
        // PowerPoint draws a line without a width of its own thinner than those that it saves.
        let usual = OfficeStrokeStyle(width: .pt(lineWidth ?? (marker == nil ? width : 1.5)), color: color ?? automatic)
        guard color == seriesColor, let own = series.line else { return usual }
        return own.map { OfficeStrokeStyle(width: usual.width, color: $0.color, dash: $0.dash) }
    }

    /// The color of areas, if the series has one.
    func fillColor(_ color: OfficeColor?) -> OfficeColor? { isOutlineColor && color == seriesColor ? nil : color }

    func look(at index: Int, color: OfficeColor?) -> Look {
        var result = points[index] ?? Look()
        result.explosion = result.explosion ?? series.explosion
        guard color == seriesColor else { return result }
        result.fill = result.fill ?? series.fill
        result.line = result.line ?? series.line
        return result
    }
}

extension ChartSeries {
    package subscript(pointColor index: Int) -> OfficeColor? {
        get {
            guard case .solid(let color) = looks.points[index]?.fill else { return nil }
            return color
        }
        set { looks.points[index, default: ChartPointLooks.Look()].fill = newValue.map(OfficeFillStyle.solid) }
    }

    package func sliceColor(at index: Int) -> OfficeColor {
        let accents = DrawingMLChartWriter.accentCycle
        return self[pointColor: index] ?? color ?? .scheme(accents[index % accents.count])
    }
}

extension OfficeColor {
    /// One of `count` shades that run evenly from dark to light around the color itself. The color of text, mostly black, has
    /// no darker shades and takes the greys that ECMA-376-1 §21.2.3.46 lists.
    func styleShade(_ index: Int, of count: Int) -> OfficeColor {
        if self == .scheme(.text1) { return tinted([88.5, 55, 78, 92.5, 70, 30][index % 6]) }
        let step = -70 + 140 * Double(index + 1) / Double(count + 1)
        return step < -0.5 ? shaded(100 + step) : step > 0.5 ? tinted(100 - step) : self
    }
}

struct ChartShapeReader: DrawingMLShapeReader {}

private extension ChartPointLooks.Look {
    init(_ node: SwiftOfficeCore.XMLElement) {
        let properties = node.firstChild(localName: "spPr")
        if ["noFill", "solidFill", "gradFill", "pattFill"].contains(where: { properties?.firstChild(localName: $0) != nil }) {
            fill = ChartShapeReader.parseFill(in: properties, styleEl: nil)
        }
        // A line without a fill of its own only has a width or a dash.
        if let own = properties?.firstChild(localName: "ln"),
           own.firstChild(localName: "noFill") != nil || own.firstChild(localName: "solidFill") != nil {
            line = .some(ChartShapeReader.parseStroke(own, styleEl: nil))
        }
        explosion = node.firstChild(localName: "explosion")?.attribute(localName: "val").flatMap(DrawingMLChartReader.number)
            .flatMap { $0.isFinite ? min(400, max(0, $0)) / 100 : nil }
    }
}
