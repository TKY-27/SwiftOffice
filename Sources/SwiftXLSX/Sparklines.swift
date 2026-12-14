import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

private typealias XMLElement = SwiftOfficeCore.XMLElement

// MARK: - First-Class SparklineGroup Model, [MS-XLSX] x14 Codec & Vector Renderer

/// First-class `[MS-XLSX]` `x14:sparklineGroup` specification for in-cell data visualizations.
public struct SparklineGroup: Sendable, Hashable, Codable {
    /// Sparkline chart geometry (`line`, `column`, or win/loss `stacked`).
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        case line
        case column
        case stacked
    }

    public typealias SparklineType = Kind

    /// Treatment of blank or missing cells in a sparkline source series.
    public enum EmptyCellDisplay: String, Sendable, Hashable, Codable, CaseIterable {
        case gap
        case zero
        case span
    }

    /// Individual sparkline cell placement and source data range formula.
    public struct Item: Sendable, Hashable, Codable {
        private enum CodingKeys: String, CodingKey {
            case location
            case formula
        }

        public var location: CellAddress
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

    public var type: Kind
    public var items: [Item]
    public var seriesColor: String
    public var negativeColor: String
    public var axisColor: String
    public var markersColor: String
    public var firstPointColor: String
    public var lastPointColor: String
    public var highPointColor: String
    public var lowPointColor: String
    public var showMarkers: Bool
    public var showHighPoint: Bool
    public var showLowPoint: Bool
    public var showFirstPoint: Bool
    public var showLastPoint: Bool
    public var showNegativePoints: Bool
    public var showAxis: Bool
    public var displayHidden: Bool
    public var rightToLeft: Bool
    public var lineWeight: Double
    public var displayEmptyCellsAs: EmptyCellDisplay

    public init(
        type: Kind = .line,
        items: [Item],
        seriesColor: String = "376092",
        negativeColor: String = "D00000",
        axisColor: String = "000000",
        markersColor: String = "D00000",
        firstPointColor: String = "D00000",
        lastPointColor: String = "D00000",
        highPointColor: String = "D00000",
        lowPointColor: String = "D00000",
        showMarkers: Bool = false,
        showHighPoint: Bool = false,
        showLowPoint: Bool = false,
        showFirstPoint: Bool = false,
        showLastPoint: Bool = false,
        showNegativePoints: Bool = false,
        showAxis: Bool = false,
        displayHidden: Bool = false,
        rightToLeft: Bool = false,
        lineWeight: Double = 0.75,
        displayEmptyCellsAs: EmptyCellDisplay = .gap
    ) {
        self.type = type
        self.items = items
        self.seriesColor = seriesColor
        self.negativeColor = negativeColor
        self.axisColor = axisColor
        self.markersColor = markersColor
        self.firstPointColor = firstPointColor
        self.lastPointColor = lastPointColor
        self.highPointColor = highPointColor
        self.lowPointColor = lowPointColor
        self.showMarkers = showMarkers
        self.showHighPoint = showHighPoint
        self.showLowPoint = showLowPoint
        self.showFirstPoint = showFirstPoint
        self.showLastPoint = showLastPoint
        self.showNegativePoints = showNegativePoints
        self.showAxis = showAxis
        self.displayHidden = displayHidden
        self.rightToLeft = rightToLeft
        self.lineWeight = lineWeight
        self.displayEmptyCellsAs = displayEmptyCellsAs
    }
}

// MARK: - [MS-XLSX] x14:sparklineGroups XML Codec

/// Serializer and parser for worksheet `<ext uri="{05C60535-1F16-4FD2-B633-F4F36F0B64E0}">` sparkline extensions.
public enum SparklineXMLCodec {
    public static let extensionURI = "{05C60535-1F16-4FD2-B633-F4F36F0B64E0}"
    public static let x14Namespace = "http://schemas.microsoft.com/office/spreadsheetml/2009/9/main"
    public static let xmNamespace = "http://schemas.microsoft.com/office/excel/2006/main"

    /// Serializes sparkline groups into a worksheet `<ext>` `XMLElement`.
    public static func serializeExtension(
        _ groups: [SparklineGroup]
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let xml = serializeExtensionXML(groups)
        return try XMLTreeParser.parse(xml).root
    }

    /// Serializes sparkline groups into the `[MS-XLSX]` `<ext uri="{05C60535-1F16-4FD2-B633-F4F36F0B64E0}">` XML string.
    public static func serializeExtensionXML(_ groups: [SparklineGroup]) -> String {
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
    public static func parse(from element: SwiftOfficeCore.XMLElement) -> [SparklineGroup] {
        var collected: [SparklineGroup] = []
        collectSparklineGroups(in: element, into: &collected)
        return collected
    }

    private static func buildGroupXML(_ group: SparklineGroup) -> String {
        var attrs = ""
        if group.type != .line {
            attrs += " type=\"\(group.type.rawValue)\""
        }
        if abs(group.lineWeight - 0.75) > 0.0001 {
            attrs += " lineWeight=\"\(pivotFormatNumber(group.lineWeight))\""
        }
        attrs += " displayEmptyCellsAs=\"\(group.displayEmptyCellsAs.rawValue)\""
        if group.showMarkers { attrs += " markers=\"1\"" }
        if group.showHighPoint { attrs += " high=\"1\"" }
        if group.showLowPoint { attrs += " low=\"1\"" }
        if group.showFirstPoint { attrs += " first=\"1\"" }
        if group.showLastPoint { attrs += " last=\"1\"" }
        if group.showNegativePoints { attrs += " negative=\"1\"" }
        if group.showAxis { attrs += " displayXAxis=\"1\"" }
        if group.displayHidden { attrs += " displayHidden=\"1\"" }
        if group.rightToLeft { attrs += " rightToLeft=\"1\"" }

        var xml = "<x14:sparklineGroup\(attrs)>"
        xml += "<x14:colorSeries rgb=\"\(toARGBHex(group.seriesColor))\"/>"
        xml += "<x14:colorNegative rgb=\"\(toARGBHex(group.negativeColor))\"/>"
        xml += "<x14:colorAxis rgb=\"\(toARGBHex(group.axisColor))\"/>"
        xml += "<x14:colorMarkers rgb=\"\(toARGBHex(group.markersColor))\"/>"
        xml += "<x14:colorFirst rgb=\"\(toARGBHex(group.firstPointColor))\"/>"
        xml += "<x14:colorLast rgb=\"\(toARGBHex(group.lastPointColor))\"/>"
        xml += "<x14:colorHigh rgb=\"\(toARGBHex(group.highPointColor))\"/>"
        xml += "<x14:colorLow rgb=\"\(toARGBHex(group.lowPointColor))\"/>"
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
            type: kind,
            items: [],
            showMarkers: flagAttr(elem, "markers"),
            showHighPoint: flagAttr(elem, "high"),
            showLowPoint: flagAttr(elem, "low"),
            showFirstPoint: flagAttr(elem, "first"),
            showLastPoint: flagAttr(elem, "last"),
            showNegativePoints: flagAttr(elem, "negative"),
            showAxis: flagAttr(elem, "displayXAxis"),
            displayHidden: flagAttr(elem, "displayHidden"),
            rightToLeft: flagAttr(elem, "rightToLeft"),
            lineWeight: weight,
            displayEmptyCellsAs: emptyMode
        )

        for child in elem.children {
            guard case .element(let sub) = child else { continue }
            let tag = pivotLocalTag(sub.name)
            if tag == "sparklines" {
                group.items = parseSparklineItems(sub)
            } else if let rgb = sub.attribute(localName: "rgb").map(fromARGBHex) {
                applyParsedColor(tag: tag, rgb: rgb, into: &group)
            }
        }
        return group.items.isEmpty ? nil : group
    }

    private static func applyParsedColor(tag: Substring, rgb: String, into group: inout SparklineGroup) {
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

    static func toRGBHex(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).uppercased()
        if trimmed.count == 8 {
            return String(trimmed.dropFirst(2))
        }
        return trimmed.count == 6 ? trimmed : "376092"
    }

    private static func toARGBHex(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).uppercased()
        if trimmed.count == 8 {
            return trimmed
        }
        return "FF\(toRGBHex(trimmed))"
    }

    private static func fromARGBHex(_ raw: String) -> String {
        let upper = raw.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).uppercased()
        if upper.count == 8, upper.hasPrefix("FF") {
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
public func renderSparklineElements(
    group: SparklineGroup,
    item: SparklineGroup.Item,
    values: [Double?],
    cellFrame: SlideFrame
) -> [SlideElement] {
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

    static func render(group: SparklineGroup, values: [Double?], cellFrame: SlideFrame) -> [SlideElement] {
        let summary = summarize(values: values, emptyMode: group.displayEmptyCellsAs)
        guard summary.firstIdx != nil else { return [] }

        let padX = min(2.5, cellFrame.width.points * 0.08)
        let padY = min(2.5, cellFrame.height.points * 0.14)
        let plotX = cellFrame.x.points + padX
        let plotY = cellFrame.y.points + padY
        let plotW = max(1.0, cellFrame.width.points - padX * 2.0)
        let plotH = max(1.0, cellFrame.height.points - padY * 2.0)
        let box = (x: plotX, y: plotY, w: plotW, h: plotH)

        var elements: [SlideElement] = []
        switch group.type {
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
        rightToLeft: Bool,
        box: (x: Double, y: Double, w: Double, h: Double)
    ) -> Double {
        guard count > 1 else { return box.x + box.w * 0.5 }
        let visualIdx = rightToLeft ? (count - 1 - index) : index
        return box.x + (Double(visualIdx) / Double(count - 1)) * box.w
    }

    private static func appendAxisLine(
        yPos: Double,
        group: SparklineGroup,
        box: (x: Double, y: Double, w: Double, h: Double),
        into out: inout [SlideElement]
    ) {
        guard group.showAxis else { return }
        let frame = SlideFrame(x: .pt(box.x), y: .pt(yPos), width: .pt(box.w), height: .pt(0.0))
        let stroke = StrokeStyle(width: .pt(0.5), color: .hex(SparklineXMLCodec.toRGBHex(group.axisColor)))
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
        into out: inout [SlideElement]
    ) {
        let minBound = group.showAxis ? min(0.0, summary.lowVal) : summary.lowVal
        let maxBound = group.showAxis ? max(0.0, summary.highVal) : summary.highVal
        let span = maxBound - minBound
        let mapY = { (val: Double) -> Double in
            span <= 1e-12 ? (box.y + box.h * 0.5) : (box.y + box.h - ((val - minBound) / span) * box.h)
        }
        appendAxisLine(yPos: mapY(0.0), group: group, box: box, into: &out)

        let count = summary.normalized.count
        let stroke = StrokeStyle(
            width: .pt(max(0.5, group.lineWeight)),
            color: .hex(SparklineXMLCodec.toRGBHex(group.seriesColor))
        )
        var prevPoint: (x: Double, y: Double)?

        for (idx, entry) in summary.normalized.enumerated() {
            guard let val = entry else {
                if group.displayEmptyCellsAs == .gap { prevPoint = nil }
                continue
            }
            let cur = (x: slotX(index: idx, count: count, rightToLeft: group.rightToLeft, box: box), y: mapY(val))
            if let prev = prevPoint {
                let segFrame = SlideFrame(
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
                  let markerHex = resolveHighlightColor(
                      index: idx,
                      value: val,
                      group: group,
                      summary: summary,
                      forLineMarker: true
                  ) else {
                continue
            }
            let centerX = slotX(index: idx, count: count, rightToLeft: group.rightToLeft, box: box)
            let centerY = mapY(val)
            let dotFrame = SlideFrame(
                x: .pt(centerX - dotRadius),
                y: .pt(centerY - dotRadius),
                width: .pt(dotRadius * 2.0),
                height: .pt(dotRadius * 2.0)
            )
            out.append(.shape(AutoShape(frame: dotFrame, fill: .solid(.hex(markerHex)))))
        }
    }

    private static func appendColumnSparkline(
        group: SparklineGroup,
        summary: PointSummary,
        box: (x: Double, y: Double, w: Double, h: Double),
        into out: inout [SlideElement]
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
            let visualIdx = group.rightToLeft ? (count - 1 - idx) : idx
            let barX = box.x + Double(visualIdx) * slotStep + (slotStep - barWidth) * 0.5
            let valY = box.y + box.h - ((val - minBound) / span) * box.h
            let topY = min(zeroY, valY)
            let rawHeight = abs(valY - zeroY)
            let barH = val == 0.0 ? 0.5 : max(1.0, rawHeight)
            let colorHex = resolveHighlightColor(
                index: idx,
                value: val,
                group: group,
                summary: summary,
                forLineMarker: false
            ) ?? SparklineXMLCodec.toRGBHex(group.seriesColor)
            let frame = SlideFrame(x: .pt(barX), y: .pt(topY), width: .pt(barWidth), height: .pt(barH))
            out.append(.shape(AutoShape(frame: frame, fill: .solid(.hex(colorHex)))))
        }
    }

    private static func appendStackedSparkline(
        group: SparklineGroup,
        summary: PointSummary,
        box: (x: Double, y: Double, w: Double, h: Double),
        into out: inout [SlideElement]
    ) {
        let midY = box.y + box.h * 0.5
        appendAxisLine(yPos: midY, group: group, box: box, into: &out)

        let count = summary.normalized.count
        let slotStep = box.w / Double(max(count, 1))
        let barWidth = max(1.0, slotStep * 0.68)
        let bandHeight = max(1.5, box.h * 0.42)

        for (idx, entry) in summary.normalized.enumerated() {
            guard let val = entry, abs(val) > 1e-12 else { continue }
            let visualIdx = group.rightToLeft ? (count - 1 - idx) : idx
            let barX = box.x + Double(visualIdx) * slotStep + (slotStep - barWidth) * 0.5
            let topY = val > 0.0 ? (midY - bandHeight) : midY
            let colorHex = resolveHighlightColor(
                index: idx,
                value: val,
                group: group,
                summary: summary,
                forLineMarker: false
            ) ?? SparklineXMLCodec.toRGBHex(val < 0.0 ? group.negativeColor : group.seriesColor)
            let frame = SlideFrame(x: .pt(barX), y: .pt(topY), width: .pt(barWidth), height: .pt(bandHeight))
            out.append(.shape(AutoShape(frame: frame, fill: .solid(.hex(colorHex)))))
        }
    }

    private static func resolveHighlightColor(
        index: Int,
        value: Double,
        group: SparklineGroup,
        summary: PointSummary,
        forLineMarker: Bool
    ) -> String? {
        if group.showHighPoint, abs(value - summary.highVal) <= 1e-12 {
            return SparklineXMLCodec.toRGBHex(group.highPointColor)
        }
        if group.showLowPoint, abs(value - summary.lowVal) <= 1e-12 {
            return SparklineXMLCodec.toRGBHex(group.lowPointColor)
        }
        if group.showFirstPoint, summary.firstIdx == index {
            return SparklineXMLCodec.toRGBHex(group.firstPointColor)
        }
        if group.showLastPoint, summary.lastIdx == index {
            return SparklineXMLCodec.toRGBHex(group.lastPointColor)
        }
        if group.showNegativePoints, value < 0.0 {
            return SparklineXMLCodec.toRGBHex(group.negativeColor)
        }
        if forLineMarker, group.showMarkers {
            return SparklineXMLCodec.toRGBHex(group.markersColor)
        }
        return nil
    }
}
