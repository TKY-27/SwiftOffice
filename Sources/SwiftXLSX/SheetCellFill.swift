import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

/// Pattern and gradient fills, which `CellStyle` keeps only in the element it was read from.
extension CellStyle {
    private var specialFill: SwiftOfficeCore.XMLElement? {
        // A background set after loading replaces the fill of the file.
        guard backgroundColor == nil, let source = sourceProvenance, source.baseline.backgroundColor == nil,
              let fill = source.fillElement?.elementChildren.first else { return nil }
        switch fill.localName {
        case "gradientFill": return fill
        case "patternFill":
            let pattern = fill[attribute: "patternType"] ?? "none"
            return pattern == "none" || pattern == "solid" ? nil : fill
        default: return nil
        }
    }

    var hasPatternFill: Bool { specialFill != nil }

    /// What the cell is painted with.
    func fill(palette: [String]) -> OfficeFillStyle {
        if let backgroundColor { return .solid(backgroundColor) }
        guard let special = specialFill else { return .none }
        return special.localName == "gradientFill"
            ? Self.gradient(special, palette: palette) : Self.pattern(special, palette: palette)
    }

    /// The fill of a conditional format. `nil` for a solid one, which has its color in `bgColor`.
    static func conditionalFill(_ node: SwiftOfficeCore.XMLElement, palette: [String]) -> OfficeFillStyle? {
        guard node.localName == "patternFill" else { return gradient(node, palette: palette) }
        switch node[attribute: "patternType"] {
        case "none": return OfficeFillStyle.none
        case nil, "solid": return nil
        default: return pattern(node, palette: palette)
        }
    }

    /// shortcut: a pattern is painted in the even colour it gives from a distance; draw its lines when prints are magnified.
    private static func pattern(_ node: SwiftOfficeCore.XMLElement, palette: [String]) -> OfficeFillStyle {
        let ink: Double = switch node[attribute: "patternType"] {
        case "gray0625": 0.0625
        case "gray125": 0.125
        case "lightGray", "lightHorizontal", "lightVertical", "lightDown", "lightUp": 0.25
        case "lightGrid", "lightTrellis": 0.4
        case "darkGray", "darkGrid", "darkTrellis": 0.75
        default: 0.5
        }
        func channels(_ name: String, standard: OfficeColor) -> [Double] {
            guard case .rgb(let red, let green, let blue) =
                SpreadsheetStyles.resolveColor(node.firstChild(localName: name), theme: palette) ?? standard else { return [0, 0, 0] }
            return [red, green, blue].map(Double.init)
        }
        let mixed = zip(channels("fgColor", standard: .black), channels("bgColor", standard: .white)).map { front, back in
            UInt8((front * ink + back * (1 - ink)).rounded())
        }
        return .solid(.rgb(mixed[0], mixed[1], mixed[2]))
    }

    private static func gradient(_ node: SwiftOfficeCore.XMLElement, palette: [String]) -> OfficeFillStyle {
        func number(_ name: String) -> Double {
            node[attribute: name].flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } ?? 0
        }
        let stops = node.children(localName: "stop").prefix(64).compactMap { stop -> GradientStop? in
            guard let position = stop[attribute: "position"].flatMap(Double.init),
                  let color = SpreadsheetStyles.resolveColor(stop.firstChild(localName: "color"), theme: palette) else { return nil }
            return GradientStop(position: position, color: color)
        }
        guard let first = stops.first else { return .none }
        guard stops.count > 1 else { return .solid(first.color) }
        guard node[attribute: "type"] == "path" else { return .linearGradient(stops: stops, angleDegrees: number("degree")) }
        return .radialGradient(
            stops: stops, centerX: (number("left") + number("right")) / 2, centerY: (number("top") + number("bottom")) / 2
        )
    }
}
