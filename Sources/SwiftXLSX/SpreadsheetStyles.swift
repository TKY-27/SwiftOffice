import Foundation
import SwiftOfficeCore

extension SwiftOfficeCore.XMLElement {
    /// Retain unknown children and insert new SpreadsheetML nodes in schema order.
    mutating func replaceSpreadsheetChild(_ key: String, with child: SwiftOfficeCore.XMLElement?, after predecessors: [String]) {
        if let index = children.firstIndex(where: {
            if case .element(let element) = $0 { return element.localName == key }
            return false
        }) {
            if let child { children[index] = .element(child) } else { children.remove(at: index) }
        } else if let child {
            let position = children.firstIndex {
                if case .element(let element) = $0 { return !predecessors.contains(element.localName) }
                return false
            } ?? children.count
            children.insert(.element(child), at: position)
        }
    }
}

/// Append style definitions without renumbering existing references, e.g. pivot tables or conditional styles.
struct SpreadsheetStyles {
    private var root: SwiftOfficeCore.XMLElement
    private var fonts: [SwiftOfficeCore.XMLElement]
    private var fills: [SwiftOfficeCore.XMLElement]
    private var borders: [SwiftOfficeCore.XMLElement]
    private var formats: [SwiftOfficeCore.XMLElement]
    private var xfs: [SwiftOfficeCore.XMLElement]
    private var styleIDs: [CellStyle: Int] = [:]
    private var customIDs: [String: Int] = [:]
    private var nextID = 164
    private var fontIDs: [SwiftOfficeCore.XMLElement: Int] = [:]
    private var fillIDs: [String: Int] = [:]
    private var borderIDs: [CellBorders: Int] = [:]

    /// Standard Office theme palette ordered by Excel's zero-based `theme` attribute:
    /// 0=lt1, 1=dk1, 2=lt2, 3=dk2, 4..9=accent1..6, 10=hlink, 11=folHlink.
    static let defaultThemePalette: [String] = [
        "FFFFFF", "000000", "E7E6E6", "44546A",
        "4472C4", "ED7D31", "A5A5A5", "FFC000", "5B9BD5", "70AD47",
        "0563C1", "954F72"
    ]

    /// Classic 64-entry BIFF8 indexed color palette (indices 0...63).
    static let defaultIndexedPalette: [String] = [
        "000000", "FFFFFF", "FF0000", "00FF00", "0000FF", "FFFF00", "FF00FF", "00FFFF",
        "000000", "FFFFFF", "FF0000", "00FF00", "0000FF", "FFFF00", "FF00FF", "00FFFF",
        "800000", "008000", "000080", "808000", "800080", "008080", "C0C0C0", "808080",
        "9999FF", "993366", "FFFFCC", "CCFFFF", "660066", "FF8080", "0066CC", "CCCCFF",
        "000080", "FF00FF", "FFFF00", "00FFFF", "800080", "800000", "008080", "0000FF",
        "00CCFF", "CCFFFF", "CCFFCC", "FFFF99", "99CCFF", "FF99CC", "CC99FF", "FFCC99",
        "3366FF", "33CCCC", "99CC00", "FFCC00", "FF9900", "FF6600", "666699", "969696",
        "003366", "339966", "003300", "333300", "993300", "993366", "333399", "333333"
    ]

    /// Extract the 12-slot SpreadsheetML theme palette from `xl/theme/theme1.xml`.
    static func parseThemePalette(_ themeRoot: SwiftOfficeCore.XMLElement?) -> [String] {
        guard let scheme = themeRoot?
            .firstChild(localName: "themeElements")?
            .firstChild(localName: "clrScheme") else {
            return defaultThemePalette
        }
        func slotHex(_ tag: String, fallback: String) -> String {
            guard let node = scheme.firstChild(localName: tag) else { return fallback }
            if let srgb = node.firstChild(localName: "srgbClr")?[attribute: "val"],
               srgb.count == 6, srgb.allSatisfy(\.isHexDigit) {
                return srgb.uppercased()
            }
            if let sys = node.firstChild(localName: "sysClr")?[attribute: "lastClr"],
               sys.count == 6, sys.allSatisfy(\.isHexDigit) {
                return sys.uppercased()
            }
            return fallback
        }
        // SpreadsheetML swaps lt1/dk1 (0/1) and lt2/dk2 (2/3) relative to DrawingML clrScheme order.
        let orderedTags = [
            "lt1", "dk1", "lt2", "dk2",
            "accent1", "accent2", "accent3", "accent4", "accent5", "accent6",
            "hlink", "folHlink"
        ]
        return zip(orderedTags, defaultThemePalette).map { slotHex($0, fallback: $1) }
    }

    static func read(_ root: SwiftOfficeCore.XMLElement?, themePalette: [String] = defaultThemePalette) -> [CellStyle] {
        guard let root else { return [CellStyle()] }
        var codes = [Int: String]()
        for node in root.firstChild(localName: "numFmts")?.children(localName: "numFmt") ?? [] {
            if let id = node[attribute: "numFmtId"].flatMap(Int.init) {
                codes[id] = node[attribute: "formatCode"]
            }
        }
        var indexed = defaultIndexedPalette
        if let customIndexed = root.firstChild(localName: "colors")?
            .firstChild(localName: "indexedColors")?
            .children(localName: "rgbColor"), !customIndexed.isEmpty {
            for (idx, item) in customIndexed.enumerated() {
                if let val = item[attribute: "rgb"], [6, 8].contains(val.count), val.allSatisfy(\.isHexDigit) {
                    let hex = String(val.suffix(6)).uppercased()
                    if idx < indexed.count { indexed[idx] = hex } else { indexed.append(hex) }
                }
            }
        }
        let fonts = root.firstChild(localName: "fonts")?.children(localName: "font") ?? []
        let fills = root.firstChild(localName: "fills")?.children(localName: "fill") ?? []
        let borders = root.firstChild(localName: "borders")?.children(localName: "border") ?? []
        let xfs = root.firstChild(localName: "cellXfs")?.children(localName: "xf") ?? []
        guard !xfs.isEmpty else { return [CellStyle()] }
        return xfs.map { xf in
            var style = CellStyle()
            let format = xf[attribute: "numFmtId"].flatMap(Int.init) ?? 0
            style.numberFormat = codes[format] ?? SpreadsheetFormat.code(for: format)
            let fontID = xf[attribute: "fontId"].flatMap(Int.init) ?? 0
            if fonts.indices.contains(fontID) {
                let font = fonts[fontID]
                func enabled(_ key: String) -> Bool {
                    guard let node = font.firstChild(localName: key) else { return false }
                    return !["0", "false", "none"].contains(node[attribute: "val"] ?? "")
                }
                style.fontName = font.firstChild(localName: "name")?[attribute: "val"]
                if let size = font.firstChild(localName: "sz")?[attribute: "val"].flatMap(Double.init),
                   size.isFinite, size > 0 { style.fontSize = min(409, size) }
                style.fontColor = resolveColor(font.firstChild(localName: "color"), theme: themePalette, indexed: indexed)
                style.isBold = enabled("b")
                style.isItalic = enabled("i")
                style.isUnderlined = enabled("u")
                style.isStrikethrough = enabled("strike")
            }
            let fillID = xf[attribute: "fillId"].flatMap(Int.init) ?? 0
            if fills.indices.contains(fillID), let pattern = fills[fillID].firstChild(localName: "patternFill"),
               pattern[attribute: "patternType"] == "solid" {
                style.backgroundColor = resolveColor(
                    pattern.firstChild(localName: "fgColor"),
                    theme: themePalette,
                    indexed: indexed
                )
            }
            let borderID = xf[attribute: "borderId"].flatMap(Int.init) ?? 0
            if borders.indices.contains(borderID) {
                let parsedBorders = readBorders(borders[borderID], theme: themePalette, indexed: indexed)
                if !parsedBorders.isEmpty {
                    style.borders = parsedBorders
                }
            }
            if let align = xf.firstChild(localName: "alignment") {
                style.alignment = align[attribute: "horizontal"].flatMap(CellStyle.Alignment.init(rawValue:))
                style.verticalAlignment = align[attribute: "vertical"].flatMap(CellStyle.VerticalAlignment.init(rawValue:))
                style.wrapsText = SpreadsheetXML.flag(align[attribute: "wrapText"])
                style.shrinkToFit = SpreadsheetXML.flag(align[attribute: "shrinkToFit"])
                if let ind = align[attribute: "indent"].flatMap(Int.init), ind > 0 {
                    style.indent = ind
                }
                if let rot = align[attribute: "textRotation"].flatMap(Int.init), rot != 0 {
                    style.textRotation = rot
                }
            }
            return style
        }
    }

    static func resolveColor(
        _ node: SwiftOfficeCore.XMLElement?,
        theme: [String] = defaultThemePalette,
        indexed: [String] = defaultIndexedPalette
    ) -> String? {
        guard let node else { return nil }
        var baseHex: String?
        if let rgb = node[attribute: "rgb"], [6, 8].contains(rgb.count), rgb.allSatisfy(\.isHexDigit) {
            baseHex = String(rgb.suffix(6)).uppercased()
        } else if let themeIdx = node[attribute: "theme"].flatMap(Int.init), theme.indices.contains(themeIdx) {
            baseHex = theme[themeIdx]
        } else if let idx = node[attribute: "indexed"].flatMap(Int.init), indexed.indices.contains(idx) {
            baseHex = indexed[idx]
        }
        guard let hex = baseHex else { return nil }
        if let tint = node[attribute: "tint"].flatMap(Double.init), tint.isFinite, abs(tint) > 1e-9 {
            return applySpreadsheetTint(tint, toHex: hex)
        }
        return hex
    }

    private static func applySpreadsheetTint(_ tint: Double, toHex hex: String) -> String {
        guard let val = UInt32(hex, radix: 16) else { return hex }
        let r = Double((val >> 16) & 0xFF) / 255.0
        let g = Double((val >> 8) & 0xFF) / 255.0
        let b = Double(val & 0xFF) / 255.0
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        var l = (maxC + minC) / 2.0
        let delta = maxC - minC
        var h = 0.0
        var s = 0.0
        if delta > 1e-9 {
            s = l > 0.5 ? delta / (2.0 - maxC - minC) : delta / (maxC + minC)
            if maxC == r {
                h = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
                if h < 0 { h += 6.0 }
            } else if maxC == g {
                h = ((b - r) / delta) + 2.0
            } else {
                h = ((r - g) / delta) + 4.0
            }
            h /= 6.0
        }
        let clampedTint = min(max(tint, -1.0), 1.0)
        if clampedTint < 0 {
            l *= (1.0 + clampedTint)
        } else {
            l = l * (1.0 - clampedTint) + clampedTint
        }
        l = min(max(l, 0.0), 1.0)
        let outR: Double, outG: Double, outB: Double
        if s <= 1e-9 {
            (outR, outG, outB) = (l, l, l)
        } else {
            func hueToRGB(_ p: Double, _ q: Double, _ tIn: Double) -> Double {
                var t = tIn
                if t < 0 { t += 1 }
                if t > 1 { t -= 1 }
                if t < 1.0 / 6.0 { return p + (q - p) * 6.0 * t }
                if t < 1.0 / 2.0 { return q }
                if t < 2.0 / 3.0 { return p + (q - p) * (2.0 / 3.0 - t) * 6.0 }
                return p
            }
            let q = l < 0.5 ? l * (1.0 + s) : l + s - l * s
            let p = 2.0 * l - q
            outR = hueToRGB(p, q, h + 1.0 / 3.0)
            outG = hueToRGB(p, q, h)
            outB = hueToRGB(p, q, h - 1.0 / 3.0)
        }
        return String(
            format: "%02X%02X%02X",
            Int((min(max(outR, 0), 1) * 255.0).rounded()),
            Int((min(max(outG, 0), 1) * 255.0).rounded()),
            Int((min(max(outB, 0), 1) * 255.0).rounded())
        )
    }

    private static func readBorders(_ node: SwiftOfficeCore.XMLElement, theme: [String], indexed: [String]) -> CellBorders {
        func edge(_ name: String) -> CellBorderEdge? {
            guard let el = node.firstChild(localName: name) else { return nil }
            let rawStyle = el[attribute: "style"] ?? "none"
            guard rawStyle != "none", let lineStyle = CellBorderLineStyle(rawValue: rawStyle) else {
                return nil
            }
            let col = resolveColor(el.firstChild(localName: "color"), theme: theme, indexed: indexed)
            return CellBorderEdge(style: lineStyle, color: col)
        }
        return CellBorders(
            top: edge("top"),
            bottom: edge("bottom"),
            left: edge("left"),
            right: edge("right")
        )
    }

    static func argb(_ value: String) throws -> String {
        let rgb = value.hasPrefix("#") ? String(value.dropFirst()) : value
        guard rgb.count == 6, rgb.allSatisfy(\.isHexDigit) else {
            throw SpreadsheetError.invalidCell("Expected six-digit RGB color")
        }
        return "FF" + rgb.uppercased()
    }

    init(_ existing: SwiftOfficeCore.XMLElement?, themePalette: [String] = defaultThemePalette) {
        root = existing ?? SwiftOfficeCore.XMLElement("styleSheet", [("xmlns", SpreadsheetXML.namespace)])
        fonts = root.firstChild(localName: "fonts")?.children(localName: "font") ?? []
        fills = root.firstChild(localName: "fills")?.children(localName: "fill") ?? []
        borders = root.firstChild(localName: "borders")?.children(localName: "border") ?? []
        formats = root.firstChild(localName: "numFmts")?.children(localName: "numFmt") ?? []
        xfs = root.firstChild(localName: "cellXfs")?.children(localName: "xf") ?? []
        if fonts.isEmpty { fonts = [Self.defaultFont] }
        if fills.isEmpty {
            fills = ["none", "gray125"].map {
                SwiftOfficeCore.XMLElement("fill", elements: [SwiftOfficeCore.XMLElement("patternFill", [("patternType", $0)])])
            }
        }
        if borders.isEmpty {
            borders = [Self.emptyBorder]
        }
        if xfs.isEmpty { xfs = [Self.baseXF] }
        for (i, style) in Self.read(existing, themePalette: themePalette).enumerated() where styleIDs[style] == nil {
            styleIDs[style] = i
        }
        styleIDs[CellStyle()] = 0
        for (i, font) in fonts.enumerated() { fontIDs[font] = i }
        for (i, borderNode) in borders.enumerated() {
            let parsed = Self.readBorders(borderNode, theme: themePalette, indexed: Self.defaultIndexedPalette)
            if !parsed.isEmpty, borderIDs[parsed] == nil {
                borderIDs[parsed] = i
            }
        }
        for format in formats {
            if let id = format[attribute: "numFmtId"].flatMap(Int.init), (0...65535).contains(id),
               let code = format[attribute: "formatCode"] {
                customIDs[code] = id
                nextID = max(nextID, id + 1)
            }
        }
    }

    private static let defaultFont = SwiftOfficeCore.XMLElement("font", elements: [
        SwiftOfficeCore.XMLElement("name", [("val", "Calibri")]), SwiftOfficeCore.XMLElement("sz", [("val", "11")])
    ])
    private static let emptyBorder = SwiftOfficeCore.XMLElement("border", elements: [
        SwiftOfficeCore.XMLElement("left"), SwiftOfficeCore.XMLElement("right"),
        SwiftOfficeCore.XMLElement("top"), SwiftOfficeCore.XMLElement("bottom"),
        SwiftOfficeCore.XMLElement("diagonal")
    ])
    private static let baseXF = SwiftOfficeCore.XMLElement("xf", [
        ("numFmtId", "0"), ("fontId", "0"), ("fillId", "0"), ("borderId", "0"), ("xfId", "0")
    ])

    mutating func id(for cell: Cell) throws -> Int {
        var style = cell.style
        if case .date = cell.value, !SpreadsheetFormat.isDate(style.numberFormat) {
            style.numberFormat = SpreadsheetFormat.dateFormat
        }
        if let id = styleIDs[style] { return id }
        guard xfs.count < 65_490, nextID <= 65_535 else {
            throw SpreadsheetError.invalidWorkbook("Too many cell formats")
        }
        var xf = Self.baseXF
        var font = Self.defaultFont
        if let name = style.fontName { font.children[0] = .element(SwiftOfficeCore.XMLElement("name", [("val", name)])) }
        if let size = style.fontSize {
            guard (1...409).contains(size) else { throw SpreadsheetError.invalidCell("Invalid font size") }
            font.children[1] = .element(SwiftOfficeCore.XMLElement("sz", [("val", String(size))]))
        }
        if style.isBold { font.append(SwiftOfficeCore.XMLElement("b")) }
        if style.isItalic { font.append(SwiftOfficeCore.XMLElement("i")) }
        if style.isUnderlined { font.append(SwiftOfficeCore.XMLElement("u")) }
        if style.isStrikethrough { font.append(SwiftOfficeCore.XMLElement("strike")) }
        if let color = style.fontColor { font.append(SwiftOfficeCore.XMLElement("color", [("rgb", try Self.argb(color))])) }
        if fontIDs[font] == nil {
            fontIDs[font] = fonts.count
            fonts.append(font)
        }
        xf[attribute: "fontId"] = String(fontIDs[font] ?? 0)
        xf[attribute: "applyFont"] = "1"
        if let color = style.backgroundColor {
            let rgb = try Self.argb(color)
            if fillIDs[rgb] == nil {
                fillIDs[rgb] = fills.count
                fills.append(SwiftOfficeCore.XMLElement("fill", elements: [
                    SwiftOfficeCore.XMLElement("patternFill", [("patternType", "solid")], elements: [
                        SwiftOfficeCore.XMLElement("fgColor", [("rgb", rgb)]), SwiftOfficeCore.XMLElement("bgColor", [("indexed", "64")])
                    ])
                ]))
            }
            xf[attribute: "fillId"] = String(fillIDs[rgb] ?? 0)
            xf[attribute: "applyFill"] = "1"
        }
        if let cellBorders = style.borders, !cellBorders.isEmpty {
            let bID: Int
            if let existing = borderIDs[cellBorders] {
                bID = existing
            } else {
                func makeEdge(_ name: String, _ edge: CellBorderEdge?) throws -> SwiftOfficeCore.XMLElement {
                    guard let edge, edge.style != .none else { return SwiftOfficeCore.XMLElement(name) }
                    var el = SwiftOfficeCore.XMLElement(name, [("style", edge.style.rawValue)])
                    if let col = edge.color {
                        el.append(SwiftOfficeCore.XMLElement("color", [("rgb", try Self.argb(col))]))
                    } else {
                        el.append(SwiftOfficeCore.XMLElement("color", [("indexed", "64")]))
                    }
                    return el
                }
                // SpreadsheetML CT_Border strict sequence: left, right, top, bottom, diagonal
                let borderNode = SwiftOfficeCore.XMLElement("border", elements: [
                    try makeEdge("left", cellBorders.left),
                    try makeEdge("right", cellBorders.right),
                    try makeEdge("top", cellBorders.top),
                    try makeEdge("bottom", cellBorders.bottom),
                    SwiftOfficeCore.XMLElement("diagonal")
                ])
                bID = borders.count
                borderIDs[cellBorders] = bID
                borders.append(borderNode)
            }
            xf[attribute: "borderId"] = String(bID)
            xf[attribute: "applyBorder"] = "1"
        }
        if let code = style.numberFormat, !code.isEmpty {
            let id: Int
            if let known = customIDs[code] ?? SpreadsheetFormat.builtIn.first(where: { $0.value == code })?.key {
                id = known
            } else {
                id = nextID
                nextID += 1
                customIDs[code] = id
                formats.append(SwiftOfficeCore.XMLElement("numFmt", [("numFmtId", String(id)), ("formatCode", code)]))
            }
            xf[attribute: "numFmtId"] = String(id)
            xf[attribute: "applyNumberFormat"] = "1"
        }
        if style.wrapsText || style.shrinkToFit || style.alignment != nil || style.verticalAlignment != nil
            || (style.indent ?? 0) > 0 || (style.textRotation ?? 0) != 0 {
            var alignment = SwiftOfficeCore.XMLElement("alignment")
            alignment[attribute: "horizontal"] = style.alignment?.rawValue
            alignment[attribute: "vertical"] = style.verticalAlignment?.rawValue
            if style.wrapsText { alignment[attribute: "wrapText"] = "1" }
            if style.shrinkToFit { alignment[attribute: "shrinkToFit"] = "1" }
            if let ind = style.indent, ind > 0 { alignment[attribute: "indent"] = String(ind) }
            if let rot = style.textRotation, rot != 0 { alignment[attribute: "textRotation"] = String(rot) }
            xf[attribute: "applyAlignment"] = "1"
            xf.append(alignment)
        }
        let id = xfs.count
        styleIDs[style] = id
        xfs.append(xf)
        return id
    }

    func document() -> SwiftOfficeCore.XMLDocument {
        var result = root
        if result[attribute: "xmlns"] == nil { result[attribute: "xmlns"] = SpreadsheetXML.namespace }
        var previous = [String]()
        func add(_ key: String, _ nodes: [SwiftOfficeCore.XMLElement], preserve: Bool = false) {
            if !nodes.isEmpty, !preserve || result.firstChild(localName: key) == nil {
                let group = SwiftOfficeCore.XMLElement(key, [("count", String(nodes.count))], elements: nodes)
                result.replaceSpreadsheetChild(key, with: group, after: previous)
            }
            previous.append(key)
        }
        add("numFmts", formats)
        add("fonts", fonts)
        add("fills", fills)
        add("borders", borders)
        var normal = Self.baseXF
        normal[attribute: "xfId"] = nil
        add("cellStyleXfs", [normal], preserve: true)
        add("cellXfs", xfs)
        add("cellStyles", [SwiftOfficeCore.XMLElement("cellStyle", [("name", "Normal"), ("xfId", "0"), ("builtinId", "0")])], preserve: true)
        return SwiftOfficeCore.XMLDocument(root: result)
    }
}
