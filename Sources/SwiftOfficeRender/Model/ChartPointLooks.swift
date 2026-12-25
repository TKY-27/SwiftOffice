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
    private var points: [Int: Look] = [:]
    /// The color as read is that of the outline, because the file names no fill.
    private var isOutlineColor = false
    /// The color whose shades the style of the chart (`c:style`) gives to points without one.
    var styleColor: OfficeColor?
    /// `c:varyColors`: the points of an only series have different colors.
    private(set) var isVaried = false

    static func == (lhs: Self, rhs: Self) -> Bool { true }
    func hash(into hasher: inout Hasher) {}

    init() {}

    init(series node: SwiftOfficeCore.XMLElement, color: OfficeColor?, isVaried: Bool) {
        (seriesColor, self.isVaried, series) = (color, isVaried, Look(node))
        let properties = node.firstChild(localName: "spPr")
        isOutlineColor = properties?.firstChild(localName: "solidFill") == nil && properties?.firstChild(localName: "ln") != nil
        for point in node.children(localName: "dPt") {
            guard let index = point.firstChild(localName: "idx")?.attribute(localName: "val").flatMap(Int.init) else { continue }
            points[index] = Look(point)
        }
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

extension OfficeColor {
    /// One of `count` shades that run evenly from dark to light around the color itself.
    func styleShade(_ index: Int, of count: Int) -> OfficeColor {
        let step = -70 + 140 * Double(index + 1) / Double(count + 1)
        return step < -0.5 ? shaded(100 + step) : step > 0.5 ? tinted(100 - step) : self
    }
}

private struct ChartShapeReader: DrawingMLShapeReader {}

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
        explosion = node.firstChild(localName: "explosion")?.attribute(localName: "val").flatMap(Double.init)
            .flatMap { $0.isFinite ? min(400, max(0, $0)) / 100 : nil }
    }
}
