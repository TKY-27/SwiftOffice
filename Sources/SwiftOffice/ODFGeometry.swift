import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

private typealias XMLElement = SwiftOfficeCore.XMLElement

/// A place on a slide in points. OpenDocument gives a turned object by its size and a `draw:transform`, which first
/// turns it around the origin, counterclockwise in radians, and then moves it.
struct ODFPlacement {
    var centerX: Double
    var centerY: Double
    var width: Double
    var height: Double
    /// In degrees, clockwise.
    var rotation = 0.0

    var frame: OfficeFrame {
        .pt(x: centerX - width / 2, y: centerY - height / 2, width: width, height: height)
    }

    var attributes: [String: String] {
        let (shownWidth, shownHeight) = (max(1, width), max(1, height))
        var result = ["svg:width": ODFXML.formatPoints(shownWidth), "svg:height": ODFXML.formatPoints(shownHeight)]
        let angle = rotation.truncatingRemainder(dividingBy: 360)
        guard angle.isFinite, abs(angle) > 0.001 else {
            result["svg:x"] = ODFXML.formatOffset(centerX - width / 2)
            result["svg:y"] = ODFXML.formatOffset(centerY - height / 2)
            return result
        }
        let radians = -angle * .pi / 180
        let turned = Self.turn(x: shownWidth / 2, y: shownHeight / 2, by: radians)
        let offset = ODFXML.formatOffset(centerX - turned.x) + " " + ODFXML.formatOffset(centerY - turned.y)
        result["draw:transform"] = "rotate(\(radians)) translate(\(offset))"
        return result
    }

    static func turn(x: Double, y: Double, by radians: Double) -> (x: Double, y: Double) {
        (x * cos(radians) + y * sin(radians), y * cos(radians) - x * sin(radians))
    }
}

extension ODFPlacement {
    /// `x` and `y` stand for missing positions.
    init(_ element: SwiftOfficeCore.XMLElement, x: Double = 48, y: Double = 96) {
        func length(_ name: String) -> Double? {
            ODFXML.parseLengthPoints(ODFXML.attr(element, "svg:" + name, local: name)).map { min(1e6, max(-1e6, $0)) }
        }
        width = max(1, length("width") ?? 600)
        height = max(1, length("height") ?? 120)
        let steps = ODFXML.attr(element, "draw:transform", local: "transform").map(Self.steps) ?? []
        centerX = (length("x") ?? (steps.isEmpty ? x : 0)) + width / 2
        centerY = (length("y") ?? (steps.isEmpty ? y : 0)) + height / 2
        for step in steps {
            switch (step.name, step.values.count) {
            case ("rotate", 1):
                (centerX, centerY) = Self.turn(x: centerX, y: centerY, by: step.values[0])
                rotation -= step.values[0] * 180 / .pi
            case ("translate", 1...2):
                centerX += step.values[0]
                centerY += step.values.count == 2 ? step.values[1] : 0
            case ("scale", 1...2):
                let (scaleX, scaleY) = (step.values[0], step.values.last ?? 1)
                (centerX, centerY) = (centerX * scaleX, centerY * scaleY)
                (width, height) = (max(1, width * abs(scaleX)), max(1, height * abs(scaleY)))
            default: break
            }
        }
        rotation = rotation.truncatingRemainder(dividingBy: 360)
        if abs(rotation) < 0.001 { rotation = 0 }
        if ![centerX, centerY, width, height, rotation].allSatisfy({ $0.isFinite && abs($0) < 1e7 }) {
            (centerX, centerY, width, height, rotation) = (x + 300, y + 60, 600, 120, 0)
        }
    }

    /// The functions of a `draw:transform`, with lengths in points.
    private static func steps(_ transform: String) -> [(name: String, values: [Double])] {
        transform.split(separator: ")").prefix(16).compactMap { part in
            let pieces = part.split(separator: "(")
            guard pieces.count == 2 else { return nil }
            let name = pieces[0].trimmingCharacters(in: CharacterSet(charactersIn: " ,\t\n"))
            let values = pieces[1].split { $0.isWhitespace || $0 == "," }.compactMap { ODFXML.parseLengthPoints(String($0)) }
            return (name, values)
        }
    }
}

extension ShapeGroup {
    /// The elements in the coordinates of the slide. A group of OpenDocument has no coordinates of its own.
    var placedElements: [PageElement] {
        let child = childCoordinateFrame ?? frame
        if child == frame, rotation == 0, !isFlippedHorizontally, !isFlippedVertically { return elements }
        let scaleX = child.width > .zero ? frame.width.points / child.width.points : 1
        let scaleY = child.height > .zero ? frame.height.points / child.height.points : 1
        let middle = (x: frame.x.points + frame.width.points / 2, y: frame.y.points + frame.height.points / 2)
        return elements.map { element in
            guard let old = element.frame, old != .zero else { return element }
            let (width, height) = (old.width.points * scaleX, old.height.points * scaleY)
            var x = (old.x.points - child.x.points) * scaleX + frame.x.points + width / 2 - middle.x
            var y = (old.y.points - child.y.points) * scaleY + frame.y.points + height / 2 - middle.y
            if isFlippedHorizontally { x = -x }
            if isFlippedVertically { y = -y }
            let turned = ODFPlacement.turn(x: x, y: y, by: -rotation * .pi / 180)
            var result = element
            if case .group(var group) = element, group.childCoordinateFrame == nil {
                group.childCoordinateFrame = old
                result = .group(group)
            }
            result.frame = .pt(x: middle.x + turned.x - width / 2, y: middle.y + turned.y - height / 2, width: width, height: height)
            result.turn(by: rotation, flipsX: isFlippedHorizontally, flipsY: isFlippedVertically)
            return result
        }
    }
}

extension PageElement {
    fileprivate mutating func turn(by angle: Double, flipsX: Bool, flipsY: Bool) {
        func turned(_ own: Double) -> Double { (flipsX != flipsY ? -own : own) + angle }
        switch self {
        case .textBox(var item):
            item.rotation = turned(item.rotation)
            self = .textBox(item)
        case .shape(var item):
            item.rotation = turned(item.rotation)
            item.isFlippedHorizontally = item.isFlippedHorizontally != flipsX
            item.isFlippedVertically = item.isFlippedVertically != flipsY
            self = .shape(item)
        case .picture(var item):
            item.rotation = turned(item.rotation)
            self = .picture(item)
        case .connector(var item):
            item.rotation = turned(item.rotation)
            item.isFlippedHorizontally = item.isFlippedHorizontally != flipsX
            item.isFlippedVertically = item.isFlippedVertically != flipsY
            self = .connector(item)
        case .group(var item):
            item.rotation = turned(item.rotation)
            item.isFlippedHorizontally = item.isFlippedHorizontally != flipsX
            item.isFlippedVertically = item.isFlippedVertically != flipsY
            self = .group(item)
        case .table, .chart, .preserved: break
        }
    }
}

extension Connector {
    /// Start and end on the slide in points.
    var endpoints: (start: (x: Double, y: Double), end: (x: Double, y: Double)) {
        let (width, height) = (frame.width.points / 2, frame.height.points / 2)
        let end = (x: isFlippedHorizontally ? -width : width, y: isFlippedVertically ? -height : height)
        let turned = ODFPlacement.turn(x: end.x, y: end.y, by: -rotation * .pi / 180)
        let middle = (x: frame.x.points + width, y: frame.y.points + height)
        return ((middle.x - turned.x, middle.y - turned.y), (middle.x + turned.x, middle.y + turned.y))
    }
}

extension ODFWriterRegistry {
    /// Without a style, applications use a fill, a line and a height of their own.
    mutating func internGraphicStyle(fill: OfficeFillStyle, stroke: OfficeStrokeStyle?) -> String {
        var properties = ["draw:fill": "none", "draw:stroke": "none", "draw:auto-grow-height": "false"]
        switch fill {
        case .none: break
        case .solid(let color): paint(color, into: &properties)
        case .linearGradient(let stops, let angle): gradient(stops, angle: angle, into: &properties)
        case .radialGradient(let stops, _, _), .pathGradient(let stops, _, _, _):
            report?.formatting("Radial and path gradients")
            if let first = stops.first { paint(first.color, into: &properties) }
        case .pattern(_, let front, _):
            dropped("Pattern fills")
            paint(front, into: &properties)
        case .picture: dropped("Picture fills")
        }
        if let stroke, stroke.width > .zero, let color = theme.resolveColor(stroke.color) {
            properties["draw:stroke"] = "solid"
            properties["svg:stroke-width"] = ODFXML.formatPoints(stroke.width.points)
            properties["svg:stroke-color"] = color.hexDescription
            decorate(stroke, into: &properties)
        }
        let signature = "G|" + properties.map { $0 + "=" + $1 }.sorted().joined(separator: "|")
        if let existing = styleKeys[signature] { return existing }
        let name = "gr\(styleKeys.count + 1)"
        styleKeys[signature] = name
        autoStyles.append(XMLElement(odfName: "style:style", ["style:name": name, "style:family": "graphic"], elements: [
            XMLElement(odfName: "style:graphic-properties", properties)
        ]))
        return name
    }

    private func paint(_ color: OfficeColor, into properties: inout [String: String]) {
        guard let resolved = theme.resolveColor(color) else { return }
        properties["draw:fill"] = "solid"
        properties["draw:fill-color"] = resolved.hexDescription
        if resolved.alpha < 1 { properties["draw:opacity"] = "\(Int((resolved.alpha * 100).rounded()))%" }
    }
}
