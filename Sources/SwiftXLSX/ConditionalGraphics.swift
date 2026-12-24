import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Data Bars

/// The look that all bars of a rule share.
struct DataBarStyle {
    enum Axis { case automatic, middle, none }

    var start = ColorScaleStop(kind: .min)
    var end = ColorScaleStop(kind: .max)
    /// Shortest and longest bar, as a share of the cell.
    var lengths = (shortest: 0.1, longest: 0.9)
    var color = Self.standardColor
    var negativeColor = Self.standardColor
    var border: OfficeColor?
    var negativeBorder: OfficeColor?
    var axisColor = OfficeColor.black
    /// `nil` follows the direction of the sheet.
    var runsFromRight: Bool?
    var isGradient = true
    var showsValue = true
    var axis = Axis.none

    private static let standardColor = OfficeColor.hex("638EC6")

    static func standardElement() throws -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement("dataBar", elements: [
            SwiftOfficeCore.XMLElement("cfvo", [("type", "min")]), SwiftOfficeCore.XMLElement("cfvo", [("type", "max")]),
            SwiftOfficeCore.XMLElement("color", [("rgb", try SpreadsheetStyles.argb(standardColor))])
        ])
    }

    init(_ details: ConditionalFormatDetails?, palette: [String]) {
        guard let node = details?.extendedGraphic ?? details?.graphic else { return }
        func color(_ name: String, in node: SwiftOfficeCore.XMLElement? = node) -> OfficeColor? {
            SpreadsheetStyles.resolveColor(node?.firstChild(localName: name), theme: palette)
        }
        func flag(_ name: String, _ standard: Bool) -> Bool { node[attribute: name].map(SpreadsheetXML.flag) ?? standard }
        func share(_ name: String, _ standard: Double) -> Double {
            node[attribute: name].flatMap(Double.init).map { min(100, max(0, $0.isFinite ? $0 : 0)) / 100 } ?? standard
        }
        let stops = node.children(localName: "cfvo").compactMap(ColorScaleStop.init)
        if stops.count > 1 { (start, end) = (stops[0], stops[1]) }
        lengths = (share("minLength", 0.1), share("maxLength", 0.9))
        showsValue = flag("showValue", true)
        self.color = color("fillColor") ?? color("color", in: details?.graphic) ?? Self.standardColor
        negativeColor = self.color
        guard details?.extendedGraphic != nil else { return }

        isGradient = flag("gradient", true)
        if !flag("negativeBarColorSameAsPositive", false) { negativeColor = color("negativeFillColor") ?? .hex("FF0000") }
        if flag("border", false) {
            border = color("borderColor") ?? self.color
            negativeBorder = flag("negativeBarBorderColorSameAsPositive", true) ? border : color("negativeBorderColor") ?? border
        }
        axisColor = color("axisColor") ?? .black
        axis = switch node[attribute: "axisPosition"] {
        case "none": .none
        case "middle": .middle
        default: .automatic
        }
        runsFromRight = switch node[attribute: "direction"] {
        case "leftToRight": false
        case "rightToLeft": true
        default: nil
        }
    }
}

/// The bar of one cell. Places are shares of the width of the cell, counted from where the bars of the rule start.
struct DataBar {
    let style: DataBarStyle
    let isNegative: Bool
    let start: Double
    let end: Double
    /// Where a line stands between negative and positive bars.
    let axis: Double?

    /// How much white the far end of a gradient has.
    static let fading = 0.9

    init(of value: Double, from lowest: Double, to highest: Double, style: DataBarStyle) {
        self.style = style
        let (shortest, longest) = style.lengths
        /// How far `value` is on the way from `first` to `last`, as the length of a bar.
        func length(from first: Double, to last: Double) -> Double {
            let share = (value - first) / (last - first)
            return shortest + (longest - shortest) * (share.isFinite ? min(1, max(0, share)) : 0)
        }
        guard style.axis != .none else {
            (isNegative, start, end, axis) = (false, 0, length(from: lowest, to: highest), nil)
            return
        }
        let zero = style.axis == .middle ? 0.5 : lowest >= 0 ? 0 : highest <= 0 ? 1 : -lowest / (highest - lowest)
        let place = zero.isFinite ? zero : 0.5
        isNegative = value < 0
        start = isNegative ? place - place * length(from: min(0, highest), to: lowest) : place
        end = isNegative ? place : place + (1 - place) * length(from: max(0, lowest), to: highest)
        axis = place > 0 && place < 1 ? place : nil
    }

    /// `isMirrored`: the finished page is turned around, because the sheet runs from right to left.
    func elements(in frame: OfficeFrame, zoom: Double, isMirrored: Bool) -> [PageElement] {
        let runsFromRight = style.runsFromRight ?? isMirrored
        // Excel leaves a pixel between the bar and the edges of the cell.
        let gap = min(0.75 * zoom, frame.width.points / 4, frame.height.points / 4)
        let width = frame.width.points - 2 * gap
        func x(_ place: Double) -> Double {
            frame.x.points + gap + width * (runsFromRight != isMirrored ? 1 - place : place)
        }
        var result: [PageElement] = []
        if end > start {
            let color = isNegative ? style.negativeColor : style.color
            var fill = OfficeFillStyle.solid(color)
            if style.isGradient {
                let stops = [GradientStop(position: 0, color: color), GradientStop(position: 1, color: color.mixedWithWhite(Self.fading))]
                fill = .linearGradient(stops: stops, angleDegrees: runsFromRight != isNegative ? 180 : 0)
            }
            let bar = OfficeFrame.pt(
                x: min(x(start), x(end)), y: frame.y.points + gap, width: width * (end - start), height: frame.height.points - 2 * gap
            )
            let border = isNegative ? style.negativeBorder : style.border
            let stroke = border.map { OfficeStrokeStyle(width: .pt(0.75 * zoom), color: $0) }
            result.append(.shape(AutoShape(.rectangle, frame: bar, fill: fill, stroke: stroke, isDecorative: true)))
        }
        if let axis {
            let (top, bottom) = (frame.y.points, frame.y.points + frame.height.points)
            result.append(.connector(Connector(
                from: OfficePoint(x: .pt(x(axis)), y: .pt(top)), to: OfficePoint(x: .pt(x(axis)), y: .pt(bottom)),
                stroke: OfficeStrokeStyle(width: .pt(0.5 * zoom), color: style.axisColor, dash: .dash)
            )))
        }
        return result
    }
}

extension OfficeColor {
    func mixedWithWhite(_ share: Double) -> OfficeColor {
        guard let hex = hexString, let number = UInt32(hex, radix: 16) else { return self }
        let parts = [16, 8, 0].map { shift -> UInt8 in
            let part = Double((number >> shift) & 0xFF)
            return UInt8((part + (255 - part) * share).rounded())
        }
        return .rgb(parts[0], parts[1], parts[2])
    }
}

// MARK: - Icon Sets

/// One icon of a built-in set. `index` counts from the icon for the lowest values.
struct ConditionalIcon: Hashable {
    let set: String
    let index: Int
}

struct IconSetFormat {
    struct Threshold {
        let stop: ColorScaleStop
        /// The icon also stands for the threshold itself.
        let isIncluded: Bool
    }

    private static let standardName = "3TrafficLights1"

    private(set) var thresholds: [Threshold] = []
    private(set) var showsValue = true
    /// From the lowest values to the highest. `nil` shows no icon.
    private var icons: [ConditionalIcon?] = []

    static var standardElement: SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement("iconSet", elements: ["0", "33", "67"].map {
            SwiftOfficeCore.XMLElement("cfvo", [("type", "percent"), ("val", $0)])
        })
    }

    init(_ details: ConditionalFormatDetails?) {
        let node = details?.extendedGraphic ?? details?.graphic ?? Self.standardElement
        showsValue = node[attribute: "showValue"].map(SpreadsheetXML.flag) ?? true
        thresholds = node.children(localName: "cfvo").prefix(5).compactMap { item in
            ColorScaleStop(item).map { Threshold(stop: $0, isIncluded: item[attribute: "gte"].map(SpreadsheetXML.flag) ?? true) }
        }
        let name = node[attribute: "iconSet"] ?? Self.standardName
        icons = thresholds.indices.map { ConditionalIcon(set: name, index: $0) }
        if SpreadsheetXML.flag(node[attribute: "reverse"]) { icons.reverse() }
        let own = node.children(localName: "cfIcon").map { item -> ConditionalIcon? in
            guard let set = item[attribute: "iconSet"], set != "NoIcons" else { return nil }
            return ConditionalIcon(set: set, index: item[attribute: "iconId"].flatMap(Int.init) ?? 0)
        }
        if own.count == icons.count { icons = own }
    }

    func icon(at place: Int) -> ConditionalIcon? { icons.indices.contains(place) ? icons[place] : nil }
}

// MARK: - Drawing Icons

extension ConditionalIcon {
    /// Width and height of an icon beside text of this size, and with the space around it.
    static func size(fontSize: Double) -> (icon: Double, column: Double) { (fontSize * 12 / 11, fontSize * 14 / 11) }

    private typealias Point = (x: Double, y: Double)

    /// Filled outlines in a square of 100 by 100.
    private struct Part {
        let outlines: [[Point]]
        let color: String
    }

    private static let red = "D65532", yellow = "EAC282", green = "68A490", gray = "7F7F7F", black = "404040", pink = "F2A493"
    private static let pale = "D0D0D0", blue = "4472C4", white = "FFFFFF"

    /// The elements of the icon. Each has the whole `frame`, so that turning a page around keeps them together.
    func elements(in frame: OfficeFrame) -> [PageElement] {
        parts.map { part in
            let commands = part.outlines.flatMap { outline -> [PathCommand] in
                let points = outline.map { GeometryPoint(x: .constant(Int64($0.x * 100)), y: .constant(Int64($0.y * 100))) }
                return points.enumerated().map { $0 == 0 ? .moveTo($1) : .lineTo($1) } + [.close]
            }
            let geometry = CustomGeometry(paths: [CustomPath(width: 10_000, height: 10_000, commands: commands)])
            return .shape(AutoShape(customGeometry: geometry, frame: frame, fill: .hex(part.color), stroke: nil, isDecorative: true))
        }
    }

    var isKnown: Bool { !parts.isEmpty }

    /// Only for known icons, because the name of others can be any text.
    var htmlID: String { "icon-\(set)-\(index)" }

    var htmlSymbol: String {
        let paths = parts.map { part in
            let outlines = part.outlines.map { outline in
                "M" + outline.map { "\(($0.x * 10).rounded() / 10) \(($0.y * 10).rounded() / 10)" }.joined(separator: "L") + "Z"
            }
            return "<path fill=\"#\(part.color)\" d=\"\(outlines.joined())\"/>"
        }
        return "<symbol id=\"\(htmlID)\" viewBox=\"0 0 100 100\">" + paths.joined() + "</symbol>"
    }

    /// Empty for a set that no version of Excel had.
    private var parts: [Part] {
        func pick<T>(_ choices: [T]) -> T { choices[min(choices.count - 1, max(0, index))] }
        func light(_ colors: [String]) -> Part { Part(outlines: [Self.circle(44)], color: pick(colors)) }
        func arrow(_ angles: [Double], _ colors: [String]) -> [Part] {
            let upwards: [Point] = [(50, 6), (92, 50), (66, 50), (66, 94), (34, 94), (34, 50), (8, 50)]
            return [Part(outlines: [Self.turned(upwards, by: pick(angles))], color: pick(colors))]
        }
        let signals = [Self.red, Self.yellow, Self.green]
        switch set {
        case "3Arrows": return arrow([180, 90, 0], signals)
        case "3ArrowsGray": return arrow([180, 90, 0], [Self.gray])
        case "4Arrows": return arrow([180, 135, 45, 0], [Self.red, Self.yellow, Self.yellow, Self.green])
        case "4ArrowsGray": return arrow([180, 135, 45, 0], [Self.gray])
        case "5Arrows": return arrow([180, 135, 90, 45, 0], [Self.red, Self.yellow, Self.yellow, Self.yellow, Self.green])
        case "5ArrowsGray": return arrow([180, 135, 90, 45, 0], [Self.gray])
        case "3Flags":
            let flag: [Point] = [(24, 8), (90, 32), (24, 58)]
            return [Part(outlines: [Self.box(16, 6, 24, 96)], color: Self.black), Part(outlines: [flag], color: pick(signals))]
        case "3TrafficLights1": return [light(signals)]
        case "3TrafficLights2":
            return [Part(outlines: [Self.box(4, 4, 96, 96)], color: Self.black), Part(outlines: [Self.circle(36)], color: pick(signals))]
        case "4TrafficLights": return [light([Self.black] + signals)]
        case "4RedToBlack": return [light([Self.black, Self.gray, Self.pink, Self.red])]
        case "3Signs":
            let outlines: [[Point]] = [[(50, 4), (96, 50), (50, 96), (4, 50)], [(50, 8), (97, 92), (3, 92)], Self.circle(44)]
            return [Part(outlines: [pick(outlines)], color: pick(signals))]
        case "3Symbols":
            return [
                Part(outlines: [Self.circle(46)], color: pick(signals)),
                Part(outlines: pick(Self.symbols).map { Self.turned($0, by: 0, scale: 0.65) }, color: Self.white)
            ]
        case "3Symbols2": return [Part(outlines: pick(Self.symbols), color: pick(signals))]
        case "3Triangles":
            let outlines: [[Point]] = [[(4, 20), (96, 20), (50, 84)], Self.box(6, 38, 94, 62), [(50, 16), (96, 80), (4, 80)]]
            return [Part(outlines: [pick(outlines)], color: pick(signals))]
        case "3Stars":
            let outside = Part(outlines: [Self.star(48)], color: pick([Self.gray, "E3A21A"]))
            let hole = index <= 0 ? Self.star(28) : Self.star(28).map { (max(50, $0.x), $0.y) }
            return index > 1 ? [outside] : [outside, Part(outlines: [hole], color: Self.white)]
        case "4Rating": return Self.filled(Self.bars, count: index + 1)
        case "5Rating": return Self.filled(Self.bars, count: index)
        case "5Boxes":
            let boxes = [Self.box(4, 52, 48, 96), Self.box(52, 52, 96, 96), Self.box(4, 4, 48, 48), Self.box(52, 4, 96, 48)]
            return Self.filled(boxes, count: index)
        case "5Quarters": return quarters
        default: return []
        }
    }

    private var quarters: [Part] {
        let circle = Part(outlines: [Self.circle(46)], color: Self.black)
        guard index < 4 else { return [circle] }
        let inside = Part(outlines: [Self.circle(38)], color: Self.white)
        guard index > 0 else { return [circle, inside] }
        let sector = [(50, 50)] + Self.arc(38, from: 0, to: Double(index) * 90)
        return [circle, inside, Part(outlines: [sector], color: Self.black)]
    }

    private static func box(_ left: Double, _ top: Double, _ right: Double, _ bottom: Double) -> [Point] {
        [(left, top), (right, top), (right, bottom), (left, bottom)]
    }

    private static var bars: [[Point]] {
        [box(4, 76, 23, 96), box(28, 54, 47, 96), box(52, 32, 71, 96), box(76, 10, 95, 96)]
    }

    /// Points on a circle around the middle. Angles run clockwise from the top.
    private static func arc(_ radius: Double, from start: Double, to end: Double, step: Double = 10) -> [Point] {
        stride(from: start, through: end, by: step).map { angle in
            let radians = angle * .pi / 180
            return (50 + radius * sin(radians), 50 - radius * cos(radians))
        }
    }

    private static func circle(_ radius: Double) -> [Point] { arc(radius, from: 0, to: 350) }

    private static func star(_ radius: Double) -> [Point] {
        let (outer, inner) = (arc(radius, from: 0, to: 288, step: 72), arc(radius * 0.4, from: 36, to: 324, step: 72))
        return zip(outer, inner).flatMap { [$0, $1] }
    }

    private static func turned(_ points: [Point], by degrees: Double, scale: Double = 1) -> [Point] {
        let radians = degrees * .pi / 180
        let (sine, cosine) = (sin(radians) * scale, cos(radians) * scale)
        return points.map { point in
            let (x, y) = (point.x - 50, point.y - 50)
            return (50 + x * cosine - y * sine, 50 + x * sine + y * cosine)
        }
    }

    /// A cross, an exclamation mark and a tick.
    private static var symbols: [[[Point]]] {
        let plus: [Point] = [
            (40, 0), (60, 0), (60, 40), (100, 40), (100, 60), (60, 60), (60, 100), (40, 100), (40, 60), (0, 60), (0, 40), (40, 40)
        ]
        let tick: [Point] = [(8, 54), (22, 40), (40, 58), (78, 14), (93, 27), (41, 88)]
        return [[turned(plus, by: 45)], [box(40, 6, 60, 64), box(40, 74, 60, 94)], [tick]]
    }

    private static func filled(_ shapes: [[Point]], count: Int) -> [Part] {
        let count = min(shapes.count, max(0, count))
        return [Part(outlines: Array(shapes[..<count]), color: blue), Part(outlines: Array(shapes[count...]), color: pale)]
            .filter { !$0.outlines.isEmpty }
    }
}
