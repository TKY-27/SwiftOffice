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
        // Some programs write numbers and formulas only for Excel 2007.
        let olderStops = details?.graphic?.children(localName: "cfvo").compactMap(ColorScaleStop.init) ?? []
        func stop(_ index: Int) -> ColorScaleStop {
            let needsValue = ![.min, .max, .autoMin, .autoMax].contains(stops[index].kind)
            return needsValue && stops[index].value == nil && olderStops.count > index ? olderStops[index] : stops[index]
        }
        if stops.count > 1 { (start, end) = (stop(0), stop(1)) }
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

    /// Without an axis, all bars start at the same side.
    var runsBackwards: Bool { isNegative && style.axis != .none }

    /// How much white the far end of a gradient has.
    static let fading = 0.9

    init(of value: Double, from lowest: Double, to highest: Double, style: DataBarStyle) {
        self.style = style
        let (shortest, longest) = style.lengths
        /// How far `value` is on the way from `first` to `last`, as the length of a bar.
        func length(from first: Double, to last: Double, isDownwards: Bool = false) -> Double {
            var share = (value - first) / (last - first)
            if first == last { share = (isDownwards ? value < first : value > first) ? 1 : 0 }
            return shortest + (longest - shortest) * (share.isFinite ? min(1, max(0, share)) : 0)
        }
        isNegative = value < 0
        guard style.axis != .none else {
            (start, end, axis) = (0, length(from: lowest, to: highest), nil)
            return
        }
        let zero = style.axis == .middle ? 0.5 : lowest >= 0 ? 0 : highest <= 0 ? 1 : -lowest / (highest - lowest)
        let place = zero.isFinite ? zero : 0.5
        start = isNegative ? place - place * length(from: min(0, highest), to: lowest, isDownwards: true) : place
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
                fill = .linearGradient(stops: stops, angleDegrees: runsFromRight != runsBackwards ? 180 : 0)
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
    /// All cells with the icon share its outlines. Empty for a set that no version of Excel had.
    private let shapes: [AutoShape]

    init(set: String, index: Int) {
        (self.set, self.index) = (set, index)
        shapes = Self.parts(of: set, index).map { part in
            let geometry = CustomGeometry(paths: [CustomPath(width: 10_000, height: 10_000, commands: part.outlines.flatMap(\.commands))])
            return AutoShape(customGeometry: geometry, fill: .hex(part.color), stroke: nil, isDecorative: true)
        }
    }

    static func == (first: Self, second: Self) -> Bool { first.set == second.set && first.index == second.index }

    func hash(into hasher: inout Hasher) {
        hasher.combine(set)
        hasher.combine(index)
    }

    var isKnown: Bool { !shapes.isEmpty }

    /// The elements of the icon. Each has the whole `frame`, so that turning a page around keeps them together.
    func elements(in frame: OfficeFrame) -> [PageElement] {
        shapes.map { shape in
            var shape = shape
            shape.frame = frame
            return .shape(shape)
        }
    }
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

    /// In a square of 100 by 100.
    private enum Outline {
        case polygon([Point])
        /// Around the middle, with this radius.
        case circle(Double)

        var commands: [PathCommand] {
            func point(_ x: Double, _ y: Double) -> GeometryPoint { GeometryPoint(x: number(x), y: number(y)) }
            func number(_ value: Double) -> GeometryCoordinate { .constant(Int64((value * 100).rounded())) }
            switch self {
            case .polygon(let points):
                return points.enumerated().map { $0 == 0 ? .moveTo(point($1.x, $1.y)) : .lineTo(point($1.x, $1.y)) } + [.close]
            case .circle(let radius):
                let arc = PathCommand.arcTo(wR: number(radius), hR: number(radius), stAng: 0, swAng: 21_600_000)
                return [.moveTo(point(50 + radius, 50)), arc, .close]
            }
        }

        var svg: String {
            func text(_ value: Double) -> String { String((value * 10).rounded() / 10) }
            switch self {
            case .polygon(let points): return "M" + points.map { text($0.x) + " " + text($0.y) }.joined(separator: "L") + "Z"
            case .circle(let radius):
                let half = "a\(text(radius)) \(text(radius)) 0 0 0 "
                return "M\(text(50 - radius)) 50" + half + text(radius * 2) + " 0" + half + text(-radius * 2) + " 0Z"
            }
        }
    }

    private struct Part {
        let outlines: [Outline]
        let color: String
    }

    private static let red = "D65532", yellow = "EAC282", green = "68A490", gray = "7F7F7F", black = "404040", pink = "F2A493"
    private static let pale = "D0D0D0", blue = "4472C4", white = "FFFFFF"

    /// Only for known icons, because the name of others can be any text.
    var htmlID: String { "icon-\(set)-\(index)" }

    var htmlSymbol: String {
        let paths = Self.parts(of: set, index).map { "<path fill=\"#\($0.color)\" d=\"\($0.outlines.map(\.svg).joined())\"/>" }
        return "<symbol id=\"\(htmlID)\" viewBox=\"0 0 100 100\">" + paths.joined() + "</symbol>"
    }

    private static func parts(of set: String, _ index: Int) -> [Part] {
        func pick<T>(_ choices: [T]) -> T { choices[min(choices.count - 1, max(0, index))] }
        func light(_ colors: [String]) -> Part { Part(outlines: [.circle(44)], color: pick(colors)) }
        func arrow(_ angles: [Double], _ colors: [String]) -> [Part] {
            let upwards: [Point] = [(50, 6), (92, 50), (66, 50), (66, 94), (34, 94), (34, 50), (8, 50)]
            return [Part(outlines: [.polygon(turned(upwards, by: pick(angles)))], color: pick(colors))]
        }
        let signals = [red, yellow, green]
        switch set {
        case "3Arrows": return arrow([180, 90, 0], signals)
        case "3ArrowsGray": return arrow([180, 90, 0], [gray])
        case "4Arrows": return arrow([180, 135, 45, 0], [red, yellow, yellow, green])
        case "4ArrowsGray": return arrow([180, 135, 45, 0], [gray])
        case "5Arrows": return arrow([180, 135, 90, 45, 0], [red, yellow, yellow, yellow, green])
        case "5ArrowsGray": return arrow([180, 135, 90, 45, 0], [gray])
        case "3Flags":
            let flag: [Point] = [(24, 8), (90, 32), (24, 58)]
            return [Part(outlines: [box(16, 6, 24, 96)], color: black), Part(outlines: [.polygon(flag)], color: pick(signals))]
        case "3TrafficLights1": return [light(signals)]
        case "3TrafficLights2":
            return [Part(outlines: [box(4, 4, 96, 96)], color: black), Part(outlines: [.circle(36)], color: pick(signals))]
        case "4TrafficLights": return [light([black] + signals)]
        case "4RedToBlack": return [light([black, gray, pink, red])]
        case "3Signs":
            let outlines: [Outline] = [
                .polygon([(50, 4), (96, 50), (50, 96), (4, 50)]), .polygon([(50, 8), (97, 92), (3, 92)]), .circle(44)
            ]
            return [Part(outlines: [pick(outlines)], color: pick(signals))]
        case "3Symbols":
            return [
                Part(outlines: [.circle(46)], color: pick(signals)),
                Part(outlines: pick(symbols(scale: 0.65)), color: white)
            ]
        case "3Symbols2": return [Part(outlines: pick(symbols(scale: 1)), color: pick(signals))]
        case "3Triangles":
            let outlines: [Outline] = [
                .polygon([(4, 20), (96, 20), (50, 84)]), box(6, 38, 94, 62), .polygon([(50, 16), (96, 80), (4, 80)])
            ]
            return [Part(outlines: [pick(outlines)], color: pick(signals))]
        case "3Stars":
            let outside = Part(outlines: [.polygon(star(48))], color: pick([gray, "E3A21A"]))
            let hole = index <= 0 ? star(28) : star(28).map { (max(50, $0.x), $0.y) }
            return index > 1 ? [outside] : [outside, Part(outlines: [.polygon(hole)], color: white)]
        case "4Rating": return filled(bars, count: index + 1)
        case "5Rating": return filled(bars, count: index)
        case "5Boxes":
            let boxes = [box(4, 52, 48, 96), box(52, 52, 96, 96), box(4, 4, 48, 48), box(52, 4, 96, 48)]
            return filled(boxes, count: index)
        case "5Quarters": return quarters(index)
        default: return []
        }
    }

    private static func quarters(_ index: Int) -> [Part] {
        let circle = Part(outlines: [.circle(46)], color: black)
        guard index < 4 else { return [circle] }
        let inside = Part(outlines: [.circle(38)], color: white)
        guard index > 0 else { return [circle, inside] }
        let sector = [(50, 50)] + arc(38, from: 0, to: Double(index) * 90)
        return [circle, inside, Part(outlines: [.polygon(sector)], color: black)]
    }

    private static func box(_ left: Double, _ top: Double, _ right: Double, _ bottom: Double) -> Outline {
        .polygon([(left, top), (right, top), (right, bottom), (left, bottom)])
    }

    private static var bars: [Outline] {
        [box(4, 76, 23, 96), box(28, 54, 47, 96), box(52, 32, 71, 96), box(76, 10, 95, 96)]
    }

    /// Points on a circle around the middle. Angles run clockwise from the top.
    private static func arc(_ radius: Double, from start: Double, to end: Double, step: Double = 10) -> [Point] {
        stride(from: start, through: end, by: step).map { angle in
            let radians = angle * .pi / 180
            return (50 + radius * sin(radians), 50 - radius * cos(radians))
        }
    }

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
    private static func symbols(scale: Double) -> [[Outline]] {
        let plus: [Point] = [
            (40, 0), (60, 0), (60, 40), (100, 40), (100, 60), (60, 60), (60, 100), (40, 100), (40, 60), (0, 60), (0, 40), (40, 40)
        ]
        let tick: [Point] = [(8, 54), (22, 40), (40, 58), (78, 14), (93, 27), (41, 88)]
        let marks: [[Point]] = [[(40, 6), (60, 6), (60, 64), (40, 64)], [(40, 74), (60, 74), (60, 94), (40, 94)]]
        func scaled(_ points: [Point], by degrees: Double = 0) -> Outline { .polygon(turned(points, by: degrees, scale: scale)) }
        return [[scaled(plus, by: 45)], marks.map { scaled($0) }, [scaled(tick)]]
    }

    private static func filled(_ shapes: [Outline], count: Int) -> [Part] {
        let count = min(shapes.count, max(0, count))
        return [Part(outlines: Array(shapes[..<count]), color: blue), Part(outlines: Array(shapes[count...]), color: pale)]
            .filter { !$0.outlines.isEmpty }
    }
}
