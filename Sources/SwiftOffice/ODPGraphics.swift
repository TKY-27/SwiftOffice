import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX

private typealias Element = SwiftOfficeCore.XMLElement

enum ODPGraphics {
    private static let types: [String: String] = [
        "rect": "rectangle", "roundRect": "round-rectangle", "ellipse": "ellipse", "triangle": "isosceles-triangle",
        "rtTriangle": "right-triangle", "diamond": "diamond", "pentagon": "pentagon", "hexagon": "hexagon",
        "rightArrow": "right-arrow", "leftArrow": "left-arrow", "upArrow": "up-arrow", "downArrow": "down-arrow",
        "chevron": "chevron", "wedgeRoundRectCallout": "round-rectangular-callout", "wedgeRectCallout": "rectangular-callout"
    ]

    static func geometry(_ shape: AutoShape, report: ConversionIssues?) -> SwiftOfficeCore.XMLElement {
        let raw = shape.geometry.ooxmlName
        let preset = DrawingMLPresetShape(rawValue: raw)
        if preset == nil || shape.customGeometry != nil { report?.formatting("Custom slide geometry") }
        let type = types[raw] ?? (raw.hasPrefix("star") ? "star" + raw.dropFirst(4) : "ooxml-" + raw)
        let path = (preset ?? .rect).svgPathData(width: 21_600, height: 21_600, adjustValues: shape.adjustments.mapValues(Double.init),
                                                 precision: 0)
        var attrs = ["draw:type": type, "svg:viewBox": "0 0 21600 21600", "draw:enhanced-path": path + " N"]
        if shape.isFlippedHorizontally { attrs["draw:mirror-horizontal"] = "true" }
        if shape.isFlippedVertically { attrs["draw:mirror-vertical"] = "true" }
        return Element(odfName: "draw:enhanced-geometry", attrs)
    }

    static func preset(_ raw: String, report: ConversionIssues) -> PresetGeometry {
        if let key = types.first(where: { $0.value == raw })?.key { return PresetGeometry(key) }
        if raw == "circle" { return .ellipse }
        if raw == "caption" { return .callout }
        let name = raw.hasPrefix("ooxml-") ? String(raw.dropFirst(6)) : raw
        if DrawingMLPresetShape(rawValue: name) != nil { return PresetGeometry(name) }
        if name.hasPrefix("star") { return .star5 }
        report.formatting("Unrecognized slide geometry")
        return .rectangle
    }

    static func placeholder(_ role: String) -> PlaceholderDescriptor? {
        switch role {
        case "title": PlaceholderDescriptor(kind: .title)
        case "subtitle": PlaceholderDescriptor(kind: .subtitle, index: 1)
        default: nil
        }
    }

    static func annotation(_ comment: SlideComment) -> SwiftOfficeCore.XMLElement {
        var content = [Element.odfText("dc:creator", [:], comment.author)]
        if let date = comment.date { content.append(.odfText("dc:date", [:], OPCPackage.formatW3CDTF(date))) }
        if !comment.initials.isEmpty { content.append(.odfText("meta:creator-initials", [:], comment.initials)) }
        content += comment.text.components(separatedBy: "\n").map { .odfText("text:p", [:], $0) }
        return Element(odfName: "office:annotation", [
            "svg:x": ODFXML.formatOffset(comment.position.x.points), "svg:y": ODFXML.formatOffset(comment.position.y.points)
        ], elements: content)
    }

    static func comment(_ node: SwiftOfficeCore.XMLElement) -> SlideComment {
        let x = node.length("x") ?? 0, y = node.length("y") ?? 0
        var link: String?
        let lines = ODFXML.paragraphs(in: node).map { ODFXML.extractPlainParagraphText($0, firstLink: &link) }
        return SlideComment(author: node.firstChild(localName: "creator")?.textContent ?? "",
                            initials: node.firstChild(localName: "creator-initials")?.textContent ?? "",
                            text: lines.joined(separator: "\n"), position: .pt(x: x, y: y),
                            date: node.firstChild(localName: "date").flatMap { OPCPackage.parseW3CDTF($0.textContent) })
    }
}

extension ODFWriterRegistry {
    private mutating func resource(_ tag: String, _ name: String, attributes: [String: String]) -> String {
        let key = tag + "|" + name
        if let existing = styleKeys[key] { return existing }
        styleKeys[key] = name
        var attrs = attributes
        attrs["draw:name"] = name
        sharedStyles.append(Element(odfName: tag, attrs))
        return name
    }

    mutating func gradient(_ stops: [GradientStop], angle: Double, into props: inout [String: String]) {
        guard let first = stops.first, let last = stops.last, let a = theme.resolveColor(first.color),
              let b = theme.resolveColor(last.color), angle.isFinite else { report?.formatting("Invalid gradients"); return }
        if stops.count != 2 || first.position != 0 || last.position != 1 {
            report?.formatting("Intermediate gradient stops")
        }
        let degrees = (450 - angle.truncatingRemainder(dividingBy: 360)).truncatingRemainder(dividingBy: 360)
        props["draw:fill"] = "gradient"
        props["draw:fill-gradient-name"] = resource("draw:gradient", "Gradient\(sharedStyles.count + 1)", attributes: [
            "draw:style": "linear", "draw:angle": String(Int((degrees * 10).rounded())),
            "draw:start-color": a.hexDescription, "draw:end-color": b.hexDescription
        ])
    }

    mutating func decorate(_ stroke: OfficeStrokeStyle, into props: inout [String: String]) {
        if stroke.dash != .solid {
            let long = stroke.dash.rawValue.hasPrefix("lg")
            let dot = stroke.dash == .dot || stroke.dash == .systemDot
            var attrs = ["draw:style": "rect", "draw:dots1": "1", "draw:distance": "200%",
                         "draw:dots1-length": dot ? "100%" : long ? "800%" : "400%"]
            if stroke.dash.rawValue.contains("Dot") && !dot {
                attrs["draw:dots2"] = stroke.dash == .longDashDotDot ? "2" : "1"
                attrs["draw:dots2-length"] = "100%"
            }
            props["draw:stroke"] = "dash"
            props["draw:stroke-dash"] = resource("draw:stroke-dash", stroke.dash.rawValue, attributes: attrs)
        }
        for (side, arrow) in [("start", stroke.headArrow), ("end", stroke.tailArrow)] where arrow != .none {
            let path = switch arrow {
            case .diamond: "M10 0L20 10 10 20 0 10Z"
            case .oval: "M10 0C23 0 23 20 10 20C-3 20 -3 0 10 0Z"
            case .stealth: "M10 0L20 20 10 15 0 20Z"
            case .arrow: "M10 0L20 20 10 6 0 20Z"
            default: "M10 0L20 20 0 20Z"
            }
            let key = "draw:marker-" + side
            props[key] = resource("draw:marker", arrow.rawValue, attributes: ["svg:viewBox": "0 0 20 20", "svg:d": path])
            props[key + "-width"] = ODFXML.formatPoints(max(3, stroke.width.points * 3))
        }
    }
}

extension ODFStyleCatalog {
    func appearance(_ node: SwiftOfficeCore.XMLElement, report: ConversionIssues) -> (fill: OfficeFillStyle, stroke: OfficeStrokeStyle?) {
        var props = resolve(styleName: node.attribute(localName: "style-name"), family: "graphic").extra.values
        for attr in node.attributes { props[ODFXML.localName(of: attr.name)] = attr.value }
        var fill = OfficeFillStyle.none
        if props["fill"] == "gradient", let name = props["fill-gradient-name"], let gradient = resources["gradient|" + name],
           let start = ODFXML.normalizeHexColor(gradient.attribute(localName: "start-color")),
           let end = ODFXML.normalizeHexColor(gradient.attribute(localName: "end-color")) {
            if gradient.attribute(localName: "style") != "linear" { report.formatting("Nonlinear gradients") }
            let raw = gradient.attribute(localName: "angle") ?? "0"
            let angle = raw.hasSuffix("deg") ? Double(raw.dropLast(3)) ?? 0 : (Double(raw) ?? 0) / 10
            let degrees = (450 - angle.truncatingRemainder(dividingBy: 360)).truncatingRemainder(dividingBy: 360)
            fill = .linearGradient(stops: [GradientStop(position: 0, color: .hex(start)), GradientStop(position: 1, color: .hex(end))],
                                   angleDegrees: degrees.isFinite ? degrees : 0)
        } else if props["fill"] != "none", let hex = ODFXML.normalizeHexColor(props["fill-color"]) {
            var color = OfficeColor.hex(hex)
            if let opacity = ODTParagraphFormat.percent(props["opacity"]), opacity < 1 { color = color.withOpacity(opacity * 100) }
            fill = .solid(color)
        }
        guard props["stroke"] != "none", props["stroke"] != nil || props["stroke-color"] != nil else { return (fill, nil) }
        var dash = LineDash.solid
        if props["stroke"] == "dash" {
            let name = props["stroke-dash"] ?? ""
            let node = resources["stroke-dash|" + name]
            let dots = node?.attribute(localName: "dots2") != nil
            let short = node?.attribute(localName: "dots1-length") == "100%"
            dash = LineDash(rawValue: name) ?? (dots ? .dashDot : short ? .dot : .dash)
        }
        func arrow(_ side: String) -> ArrowHead {
            guard let raw = props["marker-" + side], !raw.isEmpty else { return .none }
            let name = raw.lowercased()
            if name.contains("circle") { return .oval }
            if name.contains("diamond") { return .diamond }
            return ArrowHead(rawValue: name) ?? .triangle
        }
        let color = ODFXML.normalizeHexColor(props["stroke-color"]).map(OfficeColor.hex) ?? .black
        let width = ODFXML.parseLengthPoints(props["stroke-width"]) ?? 1
        return (fill, OfficeStrokeStyle(width: .pt(min(1_000, max(0, width))), color: color, dash: dash,
                                        headArrow: arrow("start"), tailArrow: arrow("end")))
    }
}
