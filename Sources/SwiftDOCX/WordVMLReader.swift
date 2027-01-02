import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - VML (`w:pict` and the preview in `w:object`), ECMA-376 Part 4 §19

/// The `style` attribute of a VML element.
struct WordVMLStyle {
    private var values: [String: String] = [:]

    init(_ element: SwiftOfficeCore.XMLElement) {
        for item in (element.attribute(localName: "style") ?? "").split(separator: ";").prefix(200) {
            guard let colon = item.firstIndex(of: ":") else { continue }
            let name = item[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            values[name] = item[item.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    subscript(_ name: String) -> String? { values[name] }

    func points(_ name: String) -> Double? { values[name].flatMap(Self.points) }

    /// A length with its unit in points. Numbers without one are pixels.
    static func points(_ text: String) -> Double? {
        let number = text.prefix { $0.isNumber || "+-.".contains($0) }
        guard let value = Double(number), value.isFinite, abs(value) < 1e9 else { return nil }
        return switch text.dropFirst(number.count).trimmingCharacters(in: .whitespaces).lowercased() {
        case "pt": value
        case "in": value * 72
        case "cm": value * 72 / 2.54
        case "mm": value * 72 / 25.4
        case "pc", "pi": value * 12
        case "emu": value / WordXML.emuPerPoint
        case "", "px": value * 0.75
        default: nil
        }
    }

    /// A share such as `.5`, `50%` or `32768f`.
    static func share(_ text: String?) -> Double? {
        guard let text else { return nil }
        let value: Double? = switch text.last {
        case "f": Double(text.dropLast()).map { $0 / 65_536 }
        case "%": Double(text.dropLast()).map { $0 / 100 }
        default: Double(text)
        }
        return value.flatMap { $0.isFinite ? $0 : nil }
    }
}

private struct WordVMLArea {
    let (x, y, width, height): (Double, Double, Double, Double)

    /// `coordorigin` and `coordsize`, by default 1000 units each way.
    init(_ element: SwiftOfficeCore.XMLElement) {
        func pair(_ name: String) -> (Double, Double)? {
            guard let numbers = element.attribute(localName: name)?.split(separator: ",", omittingEmptySubsequences: false)
                .map({ Double($0.trimmingCharacters(in: .whitespaces)) ?? 0 }), numbers.count == 2,
                numbers.allSatisfy({ $0.isFinite && abs($0) < 1e10 }) else { return nil }
            return (numbers[0], numbers[1])
        }
        let (origin, size) = (pair("coordorigin") ?? (0, 0), pair("coordsize") ?? (1_000, 1_000))
        (x, y) = origin
        (width, height) = (size.0 > 0 ? size.0 : 1_000, size.1 > 0 ? size.1 : 1_000)
    }
}

extension WordPartReader {
    private static let vmlShapes: Set<String> = ["group", "shape", "rect", "roundrect", "oval", "line"]

    func vmlObject(in element: SwiftOfficeCore.XMLElement) throws(OfficeError) -> WordDrawnObject? {
        var types: [String: SwiftOfficeCore.XMLElement] = [:]
        func collectTypes(_ element: SwiftOfficeCore.XMLElement) {
            for child in element.elementChildren {
                if child.localName == "shapetype" { types["#" + (child.attribute(localName: "id") ?? "")] = child }
                if child.localName == "group" { collectTypes(child) }
            }
        }
        collectTypes(element)
        for shape in element.elementChildren where Self.vmlShapes.contains(shape.localName) {
            let style = WordVMLStyle(shape)
            guard var root = try vmlPart(shape, style: style, types: types, parent: nil) else { continue }
            if isOn(shape.attribute(localName: "hr"), else: false) {
                root.height = max(0.5, root.height)
                return WordDrawnObject(root: root, isRule: true)
            }
            // Lines have their place in `from` and `to`.
            let offset = (root.x, root.y)
            (root.x, root.y) = (0, 0)
            guard style["position"] == "absolute" || (shape.localName == "line" && style["position"] != "static") else {
                return WordDrawnObject(root: root)
            }
            let wrap = shape.firstChild(localName: "wrap")
            guard let floating = WordFloatingObject(
                vml: style, wrap: wrap, outline: shape.attribute(localName: "wrapcoords"), offset: offset,
                size: (root.width, root.height), rotation: root.rotation
            ) else { return nil }
            return WordDrawnObject(root: root, floating: floating)
        }
        return nil
    }

    /// One element with its children. `parent` scales the units of the group around it to points.
    private func vmlPart(
        _ element: SwiftOfficeCore.XMLElement, style: WordVMLStyle, types: [String: SwiftOfficeCore.XMLElement],
        parent: (area: WordVMLArea, scaleX: Double, scaleY: Double)?
    ) throws(OfficeError) -> WordDrawnObject.Part? {
        guard style["visibility"] != "hidden", style["display"] != "none" else { return nil }
        func length(_ name: String, _ scale: Double?) -> Double? {
            guard let scale else { return style.points(name) }
            return style[name].flatMap(Double.init).flatMap { $0.isFinite ? $0 * scale : nil }
        }
        var part = WordDrawnObject.Part(
            x: (length("left", parent?.scaleX) ?? 0) + (length("margin-left", parent?.scaleX) ?? 0),
            y: (length("top", parent?.scaleY) ?? 0) + (length("margin-top", parent?.scaleY) ?? 0),
            width: length("width", parent?.scaleX) ?? 0, height: length("height", parent?.scaleY) ?? 0, content: .group([])
        )
        let flip = style["flip"] ?? ""
        (part.isFlippedHorizontally, part.isFlippedVertically) = (flip.contains("x"), flip.contains("y"))
        if element.localName == "line" { placeLine(element, in: &part, parent: parent) }
        if let parent { (part.x, part.y) = (part.x - parent.area.x * parent.scaleX, part.y - parent.area.y * parent.scaleY) }
        guard [part.x, part.y, part.width, part.height].allSatisfy({ $0.isFinite && abs($0) < 1e6 }), min(part.width, part.height) >= 0
        else { return nil }
        part.rotation = style["rotation"].flatMap { text in
            text.hasSuffix("fd") ? Double(text.dropLast(2)).map { $0 / 65_536 } : Double(text)
        }.flatMap { $0.isFinite ? $0.truncatingRemainder(dividingBy: 360) : nil } ?? 0

        // A single flip turns the direction of the rotation around.
        if part.isFlippedHorizontally != part.isFlippedVertically { part.rotation = -part.rotation }

        guard element.localName == "group" else {
            return try vmlContent(element, style: style, types: types, part: part).map { content in
                part.content = content
                return part
            }
        }
        guard part.width > 0, part.height > 0 else { return nil }
        let area = WordVMLArea(element)
        let own = (area: area, scaleX: part.width / area.width, scaleY: part.height / area.height)
        var children: [WordDrawnObject.Part] = []
        for child in element.elementChildren where Self.vmlShapes.contains(child.localName) {
            if let child = try vmlPart(child, style: WordVMLStyle(child), types: types, parent: own) { children.append(child) }
        }
        part.content = .group(children)
        return children.isEmpty ? nil : part
    }

    /// `v:line` runs between two points and can go to the left or up.
    private func placeLine(
        _ element: SwiftOfficeCore.XMLElement, in part: inout WordDrawnObject.Part,
        parent: (area: WordVMLArea, scaleX: Double, scaleY: Double)?
    ) {
        func point(_ name: String, _ standard: (Double, Double)) -> (x: Double, y: Double) {
            let texts = element.attribute(localName: name)?.split(separator: ",", omittingEmptySubsequences: false).map(String.init) ?? []
            func value(_ index: Int, _ scale: Double?) -> Double? {
                guard index < texts.count else { return nil }
                return scale.map { scale in Double(texts[index]).map { $0 * scale } } ?? WordVMLStyle.points(texts[index])
            }
            return (value(0, parent?.scaleX) ?? standard.0, value(1, parent?.scaleY) ?? standard.1)
        }
        let (start, end) = (point("from", (0, 0)), point("to", (10, 10)))
        part.x += min(start.x, end.x)
        part.y += min(start.y, end.y)
        (part.width, part.height) = (abs(end.x - start.x), abs(end.y - start.y))
        part.isFlippedHorizontally = part.isFlippedHorizontally != (end.x < start.x)
        part.isFlippedVertically = part.isFlippedVertically != (end.y < start.y)
    }

    private func vmlContent(
        _ element: SwiftOfficeCore.XMLElement, style: WordVMLStyle, types: [String: SwiftOfficeCore.XMLElement],
        part: WordDrawnObject.Part
    ) throws(OfficeError) -> WordDrawnObject.Content? {
        let typeName = element.attribute(localName: "type") ?? ""
        let type = types[typeName]
        let number = (type?.attribute(localName: "spt") ?? element.attribute(localName: "spt"))
            .flatMap(Double.init).map { clampedInt($0, min: 0, max: 100_000) }
            ?? typeName.range(of: "_t", options: .backwards).flatMap { Int(typeName[$0.upperBound...]) }
        func attribute(_ name: String) -> String? { element.attribute(localName: name) ?? type?.attribute(localName: name) }

        if let picture = element.firstChild(localName: "imagedata") {
            guard let asset = pictureAsset(picture) else { return nil }
            func percent(_ side: String) -> Double {
                (WordVMLStyle.share(picture.attribute(localName: "crop" + side)) ?? 0) * 100
            }
            // Word washes watermarks out with less contrast and more brightness.
            let gain = WordVMLStyle.share(picture.attribute(localName: "gain"))
            let isWashedOut = picture.attribute(localName: "blacklevel") != nil && (gain ?? 1) < 1
            return .picture(
                asset, crop: ImageCrop(
                    leadingPercent: percent("left"), topPercent: percent("top"),
                    trailingPercent: percent("right"), bottomPercent: percent("bottom")
                ), opacityPercent: isWashedOut ? max(10, (gain ?? 1) * 100) : 100
            )
        }

        let paint = vmlPaint(element, attribute: attribute, number: number)
        if let path = element.firstChild(localName: "textpath") ?? type?.firstChild(localName: "textpath"),
           let text = path.attribute(localName: "string"), !text.isEmpty {
            let font = WordVMLStyle(path)
            return .wordArt(String(text.prefix(1_000)), TextStyle(
                isBold: font["font-weight"] == "bold", isItalic: font["font-style"] == "italic",
                color: paint.fill ?? paint.stroke ?? .black,
                fonts: FontSet(latin: font["font-family"].map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) })
            ))
        }

        var look = WordShapeLook(
            isFlippedHorizontally: part.isFlippedHorizontally, isFlippedVertically: part.isFlippedVertically,
            headArrow: paint.headArrow, tailArrow: paint.tailArrow
        )
        var geometry = number.flatMap { Self.vmlGeometries[$0] }.map { PresetGeometry($0) }
        var outline: CustomGeometry?
        switch element.localName {
        case "oval": geometry = .ellipse
        case "line": geometry = PresetGeometry("line")
        case "rect": geometry = .rectangle
        case "roundrect":
            geometry = PresetGeometry("roundRect")
            let arc = min(0.5, max(0, WordVMLStyle.share(element.attribute(localName: "arcsize")) ?? 0.2))
            look.adjustments = ["adj": Int(arc * 100_000)]
        default:
            if let number, Self.vmlAdjustable.contains(number) {
                for (index, value) in (element.attribute(localName: "adj") ?? "").split(separator: ",", omittingEmptySubsequences: false)
                    .prefix(8).enumerated() {
                    guard let value = Double(value), value.isFinite else { continue }
                    let name = [2, 5].contains(number) ? "adj" : "adj\(index + 1)"
                    look.adjustments[name] = clampedInt(value / 21_600 * 100_000, min: -1_000_000_000, max: 1_000_000_000)
                }
            }
            if let path = element.attribute(localName: "path") ?? (geometry == nil ? type?.attribute(localName: "path") : nil) {
                let units = element.attribute(localName: "coordsize") == nil ? type ?? element : element
                outline = Self.vmlOutline(path, area: WordVMLArea(units))
                // An outline with formulas or arcs that no table knows is better left out than drawn wrong. Text gets a box.
                if outline == nil, geometry == nil, element.firstChild(localName: "textbox") == nil { return nil }
            }
        }

        let box = element.firstChild(localName: "textbox")
        let blocks = try box?.firstChild(localName: "txbxContent").map { content throws(OfficeError) in
            try self.blocks(in: content.elementChildren)
        } ?? []
        var padding = WordCellPadding(top: 3.6, bottom: 3.6, left: 7.2, right: 7.2)
        let insets = box?.attribute(localName: "inset")?.split(separator: ",", omittingEmptySubsequences: false).map {
            WordVMLStyle.points($0.trimmingCharacters(in: .whitespaces)).map { min(720, max(0, $0)) }
        } ?? []
        for (index, edge) in [\WordCellPadding.left, \.top, \.right, \.bottom].enumerated() where index < insets.count {
            padding[keyPath: edge] = insets[index] ?? padding[keyPath: edge]
        }
        let boxStyle = box.map(WordVMLStyle.init)
        if boxStyle?["layout-flow"]?.hasPrefix("vertical") == true {
            look.textRotation = boxStyle?["mso-layout-flow-alt"] == "bottom-to-top" ? 270 : 90
        }
        let anchor = style["v-text-anchor"] ?? "top"
        let shape = WordShape(
            geometry: geometry ?? .rectangle, customGeometry: outline, width: part.width, height: part.height,
            fillColor: paint.fill, fillImage: paint.image, strokeColor: paint.stroke, strokeWidth: paint.width, isDashed: paint.isDashed,
            rotation: part.rotation,
            verticalAlignment: anchor.hasPrefix("middle") ? .center : anchor.hasPrefix("bottom") ? .bottom : .top,
            padding: padding, textBlocks: blocks
        )
        guard shape.fillColor != nil || shape.fillImage != nil || shape.strokeColor != nil || !blocks.isEmpty else { return nil }
        return .shape(shape, look)
    }

    // MARK: - Fill, Line and Outline

    private struct VMLPaint {
        var fill: OfficeColor?
        var image: ImageAsset?
        var stroke: OfficeColor?
        var width = 0.75
        var isDashed = false
        var headArrow = ArrowHead.none
        var tailArrow = ArrowHead.none
    }

    private func isOn(_ text: String?, else standard: Bool) -> Bool {
        text.map { ["t", "true", "1", "on"].contains($0.lowercased()) } ?? standard
    }

    private func vmlPaint(
        _ element: SwiftOfficeCore.XMLElement, attribute: (String) -> String?, number: Int?
    ) -> VMLPaint {
        var paint = VMLPaint()
        let isOpen = element.localName == "line" || (number.map { (19...20).contains($0) || (32...40).contains($0) } ?? false)
        let fill = element.firstChild(localName: "fill")
        if isOn(attribute("filled"), else: !isOpen && number != 75), isOn(fill?.attribute(localName: "on"), else: true) {
            let first = Self.vmlColor(attribute("fillcolor") ?? fill?.attribute(localName: "color")) ?? RGBColor(r: 1, g: 1, b: 1)
            var color = first
            // The model has one color: the one in the middle.
            if fill?.attribute(localName: "type")?.hasPrefix("gradient") == true,
               let second = Self.vmlColor(fill?.attribute(localName: "color2")) {
                color = RGBColor(r: (first.r + second.r) / 2, g: (first.g + second.g) / 2, b: (first.b + second.b) / 2)
            }
            color.alpha = min(1, max(0, WordVMLStyle.share(fill?.attribute(localName: "opacity")) ?? 1))
            paint.fill = color.alpha > 0 ? OfficeColor(onPaper: color) : nil
            if ["frame", "tile"].contains(fill?.attribute(localName: "type")) { paint.image = fill.flatMap(pictureAsset) }
        }
        let stroke = element.firstChild(localName: "stroke")
        guard isOn(attribute("stroked"), else: number != 75), isOn(stroke?.attribute(localName: "on"), else: true) else { return paint }
        let color = Self.vmlColor(attribute("strokecolor") ?? stroke?.attribute(localName: "color"))
        paint.stroke = OfficeColor(onPaper: color ?? RGBColor(r: 0, g: 0, b: 0))
        if let weight = attribute("strokeweight") ?? stroke?.attribute(localName: "weight") {
            // A number without a unit is in EMU here.
            let width = Double(weight).map { $0 / WordXML.emuPerPoint } ?? WordVMLStyle.points(weight)
            paint.width = width.map { min(1_584, max(0, $0)) } ?? paint.width
        }
        paint.isDashed = ![nil, "solid"].contains(stroke?.attribute(localName: "dashstyle")?.lowercased())
        func arrow(_ name: String) -> ArrowHead {
            switch stroke?.attribute(localName: name)?.lowercased() {
            case "block": .triangle
            case "classic": .stealth
            case "diamond": .diamond
            case "oval": .oval
            case "open": .arrow
            default: .none
            }
        }
        (paint.headArrow, paint.tailArrow) = (arrow("startarrow"), arrow("endarrow"))
        return paint
    }

    /// `#4f81bd [3204]`, `#abc` or one of the names of HTML.
    private static func vmlColor(_ text: String?) -> RGBColor? {
        guard let name = text?.split(separator: " ").first?.lowercased() else { return nil }
        let names = [
            "black": "000000", "silver": "C0C0C0", "gray": "808080", "white": "FFFFFF", "maroon": "800000", "red": "FF0000",
            "purple": "800080", "fuchsia": "FF00FF", "green": "008000", "lime": "00FF00", "olive": "808000", "yellow": "FFFF00",
            "navy": "000080", "blue": "0000FF", "teal": "008080", "aqua": "00FFFF", "windowtext": "000000", "window": "FFFFFF"
        ]
        var digits = names[name] ?? (name.hasPrefix("#") ? String(name.dropFirst()) : "")
        if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
        return WordXML.hexColor(digits).flatMap { Theme.office.resolveColor(.hex($0)) }
    }

    /// The outline of a path that only has moves, lines and curves; `nil` for formulas and arcs.
    private static func vmlOutline(_ path: String, area: WordVMLArea) -> CustomGeometry? {
        var paths: [CustomPath] = []
        var commands: [PathCommand] = []
        var (current, start) = ((x: 0.0, y: 0.0), (x: 0.0, y: 0.0))
        var isFilled = true
        var isStroked = true
        func coordinate(_ value: Double) -> GeometryCoordinate {
            .constant(Int64(min(1e12, max(-1e12, value * 100))))
        }
        func point(_ point: (x: Double, y: Double)) -> GeometryPoint {
            GeometryPoint(x: coordinate(point.x - area.x), y: coordinate(point.y - area.y))
        }
        func finish() {
            guard !commands.isEmpty else { return }
            paths.append(CustomPath(
                width: Int64(min(1e12, area.width * 100)), height: Int64(min(1e12, area.height * 100)),
                fillMode: isFilled ? .norm : .none, isStroked: isStroked, commands: commands
            ))
            (commands, isFilled, isStroked) = ([], true, true)
        }
        var rest = path.prefix(200_000).lowercased()[...]
        while let letter = rest.first {
            guard letter.isLetter else { rest = rest.dropFirst(); continue }
            let isPair = rest.hasPrefix("nf") || rest.hasPrefix("ns")
            let command = isPair ? String(rest.prefix(2)) : String(letter)
            rest = rest.dropFirst(command.count)
            let text = rest.prefix { !$0.isLetter }
            rest = rest.dropFirst(text.count)
            guard !text.contains("@"), !text.contains("#") else { return nil }
            var numbers = text.trimmingCharacters(in: .whitespaces).isEmpty ? [] : text
                .split(separator: ",", omittingEmptySubsequences: false)
                .flatMap { $0.contains(" ") ? $0.split(separator: " ")[...] : [$0] }.map { Double($0) ?? 0 }
            guard numbers.allSatisfy({ $0.isFinite && abs($0) < 1e8 }) else { return nil }
            let step = command == "c" || command == "v" ? 6 : 2
            if "mlrcvt".contains(command) { while numbers.isEmpty || numbers.count % step != 0 { numbers.append(0) } }
            let isRelative = "rvt".contains(command)
            func pairs(_ index: Int) -> [(x: Double, y: Double)] {
                stride(from: index, to: index + step, by: 2).map {
                    (numbers[$0] + (isRelative ? current.x : 0), numbers[$0 + 1] + (isRelative ? current.y : 0))
                }
            }
            switch command {
            case "m", "t", "l", "r":
                for index in stride(from: 0, to: numbers.count, by: step) {
                    current = pairs(index)[0]
                    let isMove = command == "m" || command == "t"
                    if isMove { start = current }
                    commands.append(isMove ? .moveTo(point(current)) : .lineTo(point(current)))
                }
            case "c", "v":
                for index in stride(from: 0, to: numbers.count, by: step) {
                    let ends = pairs(index)
                    commands.append(.cubicBezTo(control1: point(ends[0]), control2: point(ends[1]), end: point(ends[2])))
                    current = ends[2]
                }
            case "x":
                commands.append(.close)
                current = start
            case "e": finish()
            case "nf": isFilled = false
            case "ns": isStroked = false
            default: return nil
            }
        }
        finish()
        return paths.isEmpty ? nil : CustomGeometry(paths: paths)
    }

    /// Types whose `adj` means the same as in DrawingML: corners, the tip of a triangle and the bends of connectors.
    private static let vmlAdjustable: Set<Int> = [2, 5, 34, 35, 36, 38, 39, 40]

    /// The shapes of DrawingML by the number of the VML type (`o:spt`), where both look the same without adjustments.
    private static let vmlGeometries: [Int: String] = [
        1: "rect", 2: "roundRect", 3: "ellipse", 4: "diamond", 5: "triangle", 6: "rtTriangle", 7: "parallelogram", 9: "hexagon",
        10: "octagon", 11: "plus", 12: "star5", 13: "rightArrow", 15: "homePlate", 16: "cube", 20: "line", 21: "plaque",
        22: "can", 23: "donut", 32: "straightConnector1", 33: "bentConnector2", 34: "bentConnector3", 35: "bentConnector4",
        36: "bentConnector5", 37: "curvedConnector2", 38: "curvedConnector3", 39: "curvedConnector4", 40: "curvedConnector5",
        53: "ribbon", 54: "ribbon2", 55: "chevron", 56: "pentagon", 57: "noSmoking", 58: "star8", 59: "star16", 60: "star32",
        61: "wedgeRectCallout", 62: "wedgeRoundRectCallout", 63: "wedgeEllipseCallout", 64: "wave", 65: "foldedCorner",
        66: "leftArrow", 67: "downArrow", 68: "upArrow", 69: "leftRightArrow", 70: "upDownArrow", 71: "irregularSeal1",
        72: "irregularSeal2", 73: "lightningBolt", 74: "heart", 75: "rect", 84: "bevel", 85: "leftBracket", 86: "rightBracket",
        87: "leftBrace", 88: "rightBrace", 92: "star24", 93: "stripedRightArrow", 94: "notchedRightArrow", 95: "blockArc",
        96: "smileyFace", 97: "verticalScroll", 98: "horizontalScroll", 106: "cloudCallout", 107: "ellipseRibbon",
        108: "ellipseRibbon2", 109: "flowChartProcess", 110: "flowChartDecision", 111: "flowChartInputOutput",
        112: "flowChartPredefinedProcess", 113: "flowChartInternalStorage", 114: "flowChartDocument",
        115: "flowChartMultidocument", 116: "flowChartTerminator", 117: "flowChartPreparation", 118: "flowChartManualInput",
        119: "flowChartManualOperation", 120: "flowChartConnector", 121: "flowChartPunchedCard", 122: "flowChartPunchedTape",
        123: "flowChartSummingJunction", 124: "flowChartOr", 125: "flowChartCollate", 126: "flowChartSort",
        127: "flowChartExtract", 128: "flowChartMerge", 130: "flowChartOnlineStorage", 131: "flowChartMagneticTape",
        132: "flowChartMagneticDisk", 133: "flowChartMagneticDrum", 134: "flowChartDisplay", 135: "flowChartDelay",
        176: "flowChartAlternateProcess", 177: "flowChartOffpageConnector", 183: "sun", 184: "moon", 185: "bracketPair",
        186: "bracePair", 187: "star4", 188: "doubleWave", 202: "rect"
    ]
}
