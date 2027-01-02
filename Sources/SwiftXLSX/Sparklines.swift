import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

private typealias XMLElement = SwiftOfficeCore.XMLElement

// MARK: - SparklineGroup Model, [MS-XLSX] x14 Codec and Vector Renderer

/// Small charts inside cells that share one look. Colors are six hexadecimal digits with an optional `#`.
public struct SparklineGroup: Sendable, Hashable, Codable {
    /// `stacked` shows only gains and losses, as Win/Loss in Excel.
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        case line
        case column
        case stacked
    }

    /// How empty cells are plotted: as a break (`gap`), as zero (`zero`), or connected across neighbors (`span`).
    public enum EmptyCellDisplay: String, Sendable, Hashable, Codable, CaseIterable {
        case gap
        case zero
        case span
    }

    /// One sparkline: the cell that shows it and the cells with its numbers.
    public struct Item: Sendable, Hashable, Codable {
        private enum CodingKeys: String, CodingKey {
            case location
            case formula
        }

        public var location: CellAddress
        /// The range with the numbers, with sheet name and with or without `=`, such as `Data!B2:M2`.
        public var formula: String

        public init(location: CellAddress, formula: String) {
            self.location = location
            self.formula = formula
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let locString = try container.decode(String.self, forKey: .location)
            self.location = try CellAddress(locString)
            self.formula = try container.decode(String.self, forKey: .formula)
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(location.description, forKey: .location)
            try container.encode(formula, forKey: .formula)
        }
    }

    public var kind: Kind
    public var items: [Item]
    public var seriesColor: OfficeColor
    public var negativeColor: OfficeColor
    public var axisColor: OfficeColor
    public var markersColor: OfficeColor
    public var firstPointColor: OfficeColor
    public var lastPointColor: OfficeColor
    public var highPointColor: OfficeColor
    public var lowPointColor: OfficeColor
    public var showsMarkers: Bool
    public var showsHighPoint: Bool
    public var showsLowPoint: Bool
    public var showsFirstPoint: Bool
    public var showsLastPoint: Bool
    public var showsNegativePoints: Bool
    /// Draws a line at zero.
    public var showsAxis: Bool
    /// Also uses hidden rows and columns.
    public var includesHiddenCells: Bool
    public var isRightToLeft: Bool
    /// Line width in points.
    public var lineWeight: Double
    public var emptyCellDisplay: EmptyCellDisplay

    public init(
        kind: Kind = .line,
        items: [Item],
        seriesColor: OfficeColor = "376092",
        negativeColor: OfficeColor = "D00000",
        axisColor: OfficeColor = "000000",
        markersColor: OfficeColor = "D00000",
        firstPointColor: OfficeColor = "D00000",
        lastPointColor: OfficeColor = "D00000",
        highPointColor: OfficeColor = "D00000",
        lowPointColor: OfficeColor = "D00000",
        showsMarkers: Bool = false,
        showsHighPoint: Bool = false,
        showsLowPoint: Bool = false,
        showsFirstPoint: Bool = false,
        showsLastPoint: Bool = false,
        showsNegativePoints: Bool = false,
        showsAxis: Bool = false,
        includesHiddenCells: Bool = false,
        isRightToLeft: Bool = false,
        lineWeight: Double = 0.75,
        emptyCellDisplay: EmptyCellDisplay = .gap
    ) {
        self.kind = kind
        self.items = items
        self.seriesColor = seriesColor
        self.negativeColor = negativeColor
        self.axisColor = axisColor
        self.markersColor = markersColor
        self.firstPointColor = firstPointColor
        self.lastPointColor = lastPointColor
        self.highPointColor = highPointColor
        self.lowPointColor = lowPointColor
        self.showsMarkers = showsMarkers
        self.showsHighPoint = showsHighPoint
        self.showsLowPoint = showsLowPoint
        self.showsFirstPoint = showsFirstPoint
        self.showsLastPoint = showsLastPoint
        self.showsNegativePoints = showsNegativePoints
        self.showsAxis = showsAxis
        self.includesHiddenCells = includesHiddenCells
        self.isRightToLeft = isRightToLeft
        self.lineWeight = lineWeight
        self.emptyCellDisplay = emptyCellDisplay
    }
}

// MARK: - [MS-XLSX] x14:sparklineGroups XML Codec

/// Serializer and parser for worksheet `<ext uri="{05C60535-1F16-4FD2-B633-F4F36F0B64E0}">` sparkline extensions.
package enum SparklineXMLCodec {
    package static let extensionURI = "{05C60535-1F16-4FD2-B633-F4F36F0B64E0}"
    package static let x14Namespace = "http://schemas.microsoft.com/office/spreadsheetml/2009/9/main"
    package static let xmNamespace = "http://schemas.microsoft.com/office/excel/2006/main"

    /// Serializes sparkline groups into a worksheet `<ext>` `XMLElement`.
    package static func serializeExtension(
        _ groups: [SparklineGroup]
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let xml = serializeExtensionXML(groups)
        return try XMLTreeParser.parse(xml).root
    }

    /// Serializes sparkline groups into the `[MS-XLSX]` `<ext uri="{05C60535-1F16-4FD2-B633-F4F36F0B64E0}">` XML string.
    package static func serializeExtensionXML(_ groups: [SparklineGroup]) -> String {
        var xml = "<ext xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" "
            + "uri=\"\(extensionURI)\" "
            + "xmlns:x14=\"\(x14Namespace)\" xmlns:xm=\"\(xmNamespace)\">"
            + "<x14:sparklineGroups xmlns:xm=\"\(xmNamespace)\">"
        for group in groups where !group.items.isEmpty {
            xml += buildGroupXML(group)
        }
        xml += "</x14:sparklineGroups></ext>"
        return xml
    }

    /// Parses all ``SparklineGroup`` definitions from a `<worksheet>`, `<extLst>`, `<ext>`, or `<x14:sparklineGroups>` element.
    package static func parse(from element: SwiftOfficeCore.XMLElement) -> [SparklineGroup] {
        var collected: [SparklineGroup] = []
        collectSparklineGroups(in: element, into: &collected)
        return collected
    }

    private static func buildGroupXML(_ group: SparklineGroup) -> String {
        var attrs = ""
        if group.kind != .line {
            attrs += " type=\"\(group.kind.rawValue)\""
        }
        if abs(group.lineWeight - 0.75) > 0.0001 {
            attrs += " lineWeight=\"\(pivotFormatNumber(group.lineWeight))\""
        }
        attrs += " displayEmptyCellsAs=\"\(group.emptyCellDisplay.rawValue)\""
        if group.showsMarkers { attrs += " markers=\"1\"" }
        if group.showsHighPoint { attrs += " high=\"1\"" }
        if group.showsLowPoint { attrs += " low=\"1\"" }
        if group.showsFirstPoint { attrs += " first=\"1\"" }
        if group.showsLastPoint { attrs += " last=\"1\"" }
        if group.showsNegativePoints { attrs += " negative=\"1\"" }
        if group.showsAxis { attrs += " displayXAxis=\"1\"" }
        if group.includesHiddenCells { attrs += " displayHidden=\"1\"" }
        if group.isRightToLeft { attrs += " rightToLeft=\"1\"" }

        var xml = "<x14:sparklineGroup\(attrs)>"
        xml += "<x14:colorSeries rgb=\"\(argb(group.seriesColor))\"/>"
        xml += "<x14:colorNegative rgb=\"\(argb(group.negativeColor))\"/>"
        xml += "<x14:colorAxis rgb=\"\(argb(group.axisColor))\"/>"
        xml += "<x14:colorMarkers rgb=\"\(argb(group.markersColor))\"/>"
        xml += "<x14:colorFirst rgb=\"\(argb(group.firstPointColor))\"/>"
        xml += "<x14:colorLast rgb=\"\(argb(group.lastPointColor))\"/>"
        xml += "<x14:colorHigh rgb=\"\(argb(group.highPointColor))\"/>"
        xml += "<x14:colorLow rgb=\"\(argb(group.lowPointColor))\"/>"
        xml += "<x14:sparklines>"
        for item in group.items {
            let cleanFormula = item.formula.hasPrefix("=") ? String(item.formula.dropFirst()) : item.formula
            xml += "<x14:sparkline>"
                + "<xm:f>\(escapeXMLBody(cleanFormula))</xm:f>"
                + "<xm:sqref>\(item.location.description)</xm:sqref>"
                + "</x14:sparkline>"
        }
        xml += "</x14:sparklines></x14:sparklineGroup>"
        return xml
    }

    private static func collectSparklineGroups(in node: XMLElement, into output: inout [SparklineGroup]) {
        let local = pivotLocalTag(node.name)
        if local == "sparklineGroup" {
            if let parsed = parseSingleGroup(node) {
                output.append(parsed)
            }
            return
        }
        if local == "ext",
           let uri = node.attribute(localName: "uri"),
           uri.caseInsensitiveCompare(extensionURI) != .orderedSame {
            return
        }
        for child in node.children {
            if case .element(let sub) = child {
                collectSparklineGroups(in: sub, into: &output)
            }
        }
    }

    private static func parseSingleGroup(_ elem: XMLElement) -> SparklineGroup? {
        let kind = SparklineGroup.Kind(rawValue: elem.attribute(localName: "type") ?? "line") ?? .line
        let emptyMode = SparklineGroup.EmptyCellDisplay(
            rawValue: elem.attribute(localName: "displayEmptyCellsAs") ?? "gap"
        ) ?? .gap
        let weight = elem.attribute(localName: "lineWeight").flatMap(Double.init) ?? 0.75

        var group = SparklineGroup(
            kind: kind,
            items: [],
            showsMarkers: flagAttr(elem, "markers"),
            showsHighPoint: flagAttr(elem, "high"),
            showsLowPoint: flagAttr(elem, "low"),
            showsFirstPoint: flagAttr(elem, "first"),
            showsLastPoint: flagAttr(elem, "last"),
            showsNegativePoints: flagAttr(elem, "negative"),
            showsAxis: flagAttr(elem, "displayXAxis"),
            includesHiddenCells: flagAttr(elem, "displayHidden"),
            isRightToLeft: flagAttr(elem, "rightToLeft"),
            lineWeight: weight,
            emptyCellDisplay: emptyMode
        )

        for child in elem.children {
            guard case .element(let sub) = child else { continue }
            let tag = pivotLocalTag(sub.name)
            if tag == "sparklines" {
                group.items = parseSparklineItems(sub)
            } else if let rgb = sub.attribute(localName: "rgb").map(fromARGBHex) {
                applyParsedColor(tag: tag, rgb: .hex(rgb), into: &group)
            }
        }
        return group.items.isEmpty ? nil : group
    }

    private static func applyParsedColor(tag: Substring, rgb: OfficeColor, into group: inout SparklineGroup) {
        switch tag {
        case "colorSeries": group.seriesColor = rgb
        case "colorNegative": group.negativeColor = rgb
        case "colorAxis": group.axisColor = rgb
        case "colorMarkers": group.markersColor = rgb
        case "colorFirst": group.firstPointColor = rgb
        case "colorLast": group.lastPointColor = rgb
        case "colorHigh": group.highPointColor = rgb
        case "colorLow": group.lowPointColor = rgb
        default: break
        }
    }

    private static func parseSparklineItems(_ container: XMLElement) -> [SparklineGroup.Item] {
        var items: [SparklineGroup.Item] = []
        for child in container.children {
            guard case .element(let spElem) = child, pivotLocalTag(spElem.name) == "sparkline" else {
                continue
            }
            var formulaText = ""
            var sqrefText = ""
            for node in spElem.children {
                guard case .element(let leaf) = node else { continue }
                let leafTag = pivotLocalTag(leaf.name)
                if leafTag == "f" {
                    formulaText = directText(of: leaf).trimmingCharacters(in: .whitespacesAndNewlines)
                } else if leafTag == "sqref" {
                    sqrefText = directText(of: leaf).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            let firstToken = sqrefText.split(separator: " ").first.map(String.init) ?? sqrefText
            if !formulaText.isEmpty, let addr = try? CellAddress(firstToken) {
                items.append(SparklineGroup.Item(location: addr, formula: formulaText))
            }
        }
        return items
    }

    private static func directText(of elem: XMLElement) -> String {
        var text = ""
        for child in elem.children {
            if case .text(let chunk) = child {
                text.append(chunk)
            }
        }
        return text
    }

    private static func flagAttr(_ elem: XMLElement, _ name: String) -> Bool {
        guard let raw = elem.attribute(localName: name) else { return false }
        return raw == "1" || raw.lowercased() == "true"
    }

    private static func argb(_ color: OfficeColor) -> String { "FF" + (color.hexString ?? "376092") }

    private static func fromARGBHex(_ raw: String) -> String {
        let upper = raw.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).uppercased()
        if upper.count == 8 {
            return String(upper.dropFirst(2))
        }
        return upper
    }

    private static func escapeXMLBody(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out.append("&amp;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}

// MARK: - Sparkline Vector Cell Renderer

/// Renders a single sparkline cell into crisp `SwiftOfficeRender` vector primitives inside `cellFrame`.
func renderSparklineElements(
    group: SparklineGroup,
    item: SparklineGroup.Item,
    values: [Double?],
    cellFrame: OfficeFrame
) -> [PageElement] {
    _ = item
    let totalWidth = cellFrame.width.points
    let totalHeight = cellFrame.height.points
    guard totalWidth > 2.0, totalHeight > 2.0, !values.isEmpty else {
        return []
    }
    return SparklineVectorPlotter.render(group: group, values: values, cellFrame: cellFrame)
}

private enum SparklineVectorPlotter {
    struct PointSummary {
        let normalized: [Double?]
        let firstIdx: Int?
        let lastIdx: Int?
        let highVal: Double
        let lowVal: Double
    }

    static func render(group: SparklineGroup, values: [Double?], cellFrame: OfficeFrame) -> [PageElement] {
        let summary = summarize(values: values, emptyMode: group.emptyCellDisplay)
        guard summary.firstIdx != nil else { return [] }

        let padX = min(2.5, cellFrame.width.points * 0.08)
        let padY = min(2.5, cellFrame.height.points * 0.14)
        let plotX = cellFrame.x.points + padX
        let plotY = cellFrame.y.points + padY
        let plotW = max(1.0, cellFrame.width.points - padX * 2.0)
        let plotH = max(1.0, cellFrame.height.points - padY * 2.0)
        let box = (x: plotX, y: plotY, w: plotW, h: plotH)

        var elements: [PageElement] = []
        switch group.kind {
        case .line:
            appendLineSparkline(group: group, summary: summary, box: box, into: &elements)
        case .column:
            appendColumnSparkline(group: group, summary: summary, box: box, into: &elements)
        case .stacked:
            appendStackedSparkline(group: group, summary: summary, box: box, into: &elements)
        }
        return elements
    }

    private static func summarize(
        values: [Double?],
        emptyMode: SparklineGroup.EmptyCellDisplay
    ) -> PointSummary {
        let normalized: [Double?] = values.map { raw in
            if let num = raw, num.isFinite {
                return num
            }
            return emptyMode == .zero ? 0.0 : nil
        }
        var firstIdx: Int?
        var lastIdx: Int?
        var highVal = -Double.greatestFiniteMagnitude
        var lowVal = Double.greatestFiniteMagnitude

        for (idx, entry) in normalized.enumerated() {
            guard let val = entry else { continue }
            if firstIdx == nil { firstIdx = idx }
            lastIdx = idx
            highVal = max(highVal, val)
            lowVal = min(lowVal, val)
        }
        return PointSummary(
            normalized: normalized,
            firstIdx: firstIdx,
            lastIdx: lastIdx,
            highVal: highVal,
            lowVal: lowVal
        )
    }

    private static func slotX(
        index: Int,
        count: Int,
        isRightToLeft: Bool,
        box: (x: Double, y: Double, w: Double, h: Double)
    ) -> Double {
        guard count > 1 else { return box.x + box.w * 0.5 }
        let visualIdx = isRightToLeft ? (count - 1 - index) : index
        return box.x + (Double(visualIdx) / Double(count - 1)) * box.w
    }

    private static func appendAxisLine(
        yPos: Double,
        group: SparklineGroup,
        box: (x: Double, y: Double, w: Double, h: Double),
        into out: inout [PageElement]
    ) {
        guard group.showsAxis else { return }
        let frame = OfficeFrame(x: .pt(box.x), y: .pt(yPos), width: .pt(box.w), height: .pt(0.0))
        let stroke = OfficeStrokeStyle(width: .pt(0.5), color: group.axisColor)
        out.append(
            .connector(
                Connector(frame: frame, stroke: stroke, isFlippedHorizontally: false, isFlippedVertically: false)
            )
        )
    }

    private static func appendLineSparkline(
        group: SparklineGroup,
        summary: PointSummary,
        box: (x: Double, y: Double, w: Double, h: Double),
        into out: inout [PageElement]
    ) {
        let minBound = group.showsAxis ? min(0.0, summary.lowVal) : summary.lowVal
        let maxBound = group.showsAxis ? max(0.0, summary.highVal) : summary.highVal
        let span = maxBound - minBound
        let mapY = { (val: Double) -> Double in
            span <= 1e-12 ? (box.y + box.h * 0.5) : (box.y + box.h - ((val - minBound) / span) * box.h)
        }
        appendAxisLine(yPos: mapY(0.0), group: group, box: box, into: &out)

        let count = summary.normalized.count
        let stroke = OfficeStrokeStyle(
            width: .pt(max(0.5, group.lineWeight)),
            color: group.seriesColor
        )
        var prevPoint: (x: Double, y: Double)?

        for (idx, entry) in summary.normalized.enumerated() {
            guard let val = entry else {
                if group.emptyCellDisplay == .gap { prevPoint = nil }
                continue
            }
            let cur = (x: slotX(index: idx, count: count, isRightToLeft: group.isRightToLeft, box: box), y: mapY(val))
            if let prev = prevPoint {
                let segFrame = OfficeFrame(
                    x: .pt(min(prev.x, cur.x)),
                    y: .pt(min(prev.y, cur.y)),
                    width: .pt(abs(cur.x - prev.x)),
                    height: .pt(abs(cur.y - prev.y))
                )
                out.append(
                    .connector(
                        Connector(
                            frame: segFrame,
                            stroke: stroke,
                            isFlippedHorizontally: cur.x < prev.x,
                            isFlippedVertically: cur.y < prev.y
                        )
                    )
                )
            }
            prevPoint = cur
        }

        let dotRadius = max(1.2, group.lineWeight * 1.25)
        for (idx, entry) in summary.normalized.enumerated() {
            guard let val = entry,
                  let marker = resolveHighlightColor(
                      index: idx,
                      value: val,
                      group: group,
                      summary: summary,
                      forLineMarker: true
                  ) else {
                continue
            }
            let centerX = slotX(index: idx, count: count, isRightToLeft: group.isRightToLeft, box: box)
            let centerY = mapY(val)
            let dotFrame = OfficeFrame(
                x: .pt(centerX - dotRadius),
                y: .pt(centerY - dotRadius),
                width: .pt(dotRadius * 2.0),
                height: .pt(dotRadius * 2.0)
            )
            out.append(.shape(AutoShape(frame: dotFrame, fill: .solid(marker))))
        }
    }

    private static func appendColumnSparkline(
        group: SparklineGroup,
        summary: PointSummary,
        box: (x: Double, y: Double, w: Double, h: Double),
        into out: inout [PageElement]
    ) {
        let minBound = min(0.0, summary.lowVal)
        let maxBound = max(0.0, summary.highVal)
        let span = max(maxBound - minBound, 1e-12)
        let zeroY = box.y + box.h - ((0.0 - minBound) / span) * box.h
        appendAxisLine(yPos: zeroY, group: group, box: box, into: &out)

        let count = summary.normalized.count
        let slotStep = box.w / Double(max(count, 1))
        let barWidth = max(1.0, slotStep * 0.68)

        for (idx, entry) in summary.normalized.enumerated() {
            guard let val = entry else { continue }
            let visualIdx = group.isRightToLeft ? (count - 1 - idx) : idx
            let barX = box.x + Double(visualIdx) * slotStep + (slotStep - barWidth) * 0.5
            let valY = box.y + box.h - ((val - minBound) / span) * box.h
            let topY = min(zeroY, valY)
            let rawHeight = abs(valY - zeroY)
            let barH = val == 0.0 ? 0.5 : max(1.0, rawHeight)
            let color = resolveHighlightColor(
                index: idx,
                value: val,
                group: group,
                summary: summary,
                forLineMarker: false
            ) ?? group.seriesColor
            let frame = OfficeFrame(x: .pt(barX), y: .pt(topY), width: .pt(barWidth), height: .pt(barH))
            out.append(.shape(AutoShape(frame: frame, fill: .solid(color))))
        }
    }

    private static func appendStackedSparkline(
        group: SparklineGroup,
        summary: PointSummary,
        box: (x: Double, y: Double, w: Double, h: Double),
        into out: inout [PageElement]
    ) {
        let midY = box.y + box.h * 0.5
        appendAxisLine(yPos: midY, group: group, box: box, into: &out)

        let count = summary.normalized.count
        let slotStep = box.w / Double(max(count, 1))
        let barWidth = max(1.0, slotStep * 0.68)
        let bandHeight = max(1.5, box.h * 0.42)

        for (idx, entry) in summary.normalized.enumerated() {
            guard let val = entry, abs(val) > 1e-12 else { continue }
            let visualIdx = group.isRightToLeft ? (count - 1 - idx) : idx
            let barX = box.x + Double(visualIdx) * slotStep + (slotStep - barWidth) * 0.5
            let topY = val > 0.0 ? (midY - bandHeight) : midY
            let color = resolveHighlightColor(
                index: idx,
                value: val,
                group: group,
                summary: summary,
                forLineMarker: false
            ) ?? (val < 0.0 ? group.negativeColor : group.seriesColor)
            let frame = OfficeFrame(x: .pt(barX), y: .pt(topY), width: .pt(barWidth), height: .pt(bandHeight))
            out.append(.shape(AutoShape(frame: frame, fill: .solid(color))))
        }
    }

    private static func resolveHighlightColor(
        index: Int,
        value: Double,
        group: SparklineGroup,
        summary: PointSummary,
        forLineMarker: Bool
    ) -> OfficeColor? {
        if group.showsHighPoint, abs(value - summary.highVal) <= 1e-12 {
            return group.highPointColor
        }
        if group.showsLowPoint, abs(value - summary.lowVal) <= 1e-12 {
            return group.lowPointColor
        }
        if group.showsFirstPoint, summary.firstIdx == index {
            return group.firstPointColor
        }
        if group.showsLastPoint, summary.lastIdx == index {
            return group.lastPointColor
        }
        if group.showsNegativePoints, value < 0.0 {
            return group.negativeColor
        }
        if forLineMarker, group.showsMarkers {
            return group.markersColor
        }
        return nil
    }
}
