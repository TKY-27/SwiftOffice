import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

enum SpreadsheetSchemaOrder {
    static let workbook: [String: Int] = [
        "fileVersion": 10, "fileSharing": 20, "workbookPr": 30,
        "workbookProtection": 40, "bookViews": 50, "sheets": 60,
        "functionGroups": 70, "externalReferences": 80, "definedNames": 90,
        "calcPr": 100, "oleSize": 110, "customWorkbookViews": 120,
        "pivotCaches": 130, "smartTagPr": 140, "smartTagTypes": 150,
        "webPublishing": 160, "fileRecoveryPr": 170, "webPublishObjects": 180,
        "extLst": 190
    ]

    static let worksheet: [String: Int] = [
        "sheetPr": 10, "dimension": 20, "sheetViews": 30, "sheetFormatPr": 40,
        "cols": 50, "sheetData": 60, "sheetCalcPr": 70, "sheetProtection": 80,
        "protectedRanges": 90, "scenarios": 100, "autoFilter": 110,
        "sortState": 120, "dataConsolidate": 130, "customSheetViews": 140,
        "mergeCells": 150, "phoneticPr": 160, "conditionalFormatting": 170,
        "dataValidations": 180, "hyperlinks": 190, "printOptions": 200,
        "pageMargins": 210, "pageSetup": 220, "headerFooter": 230,
        "rowBreaks": 240, "colBreaks": 250, "customProperties": 260,
        "cellWatches": 270, "ignoredErrors": 280, "smartTags": 290,
        "drawing": 300, "legacyDrawing": 310, "legacyDrawingHF": 320,
        "drawingHF": 330, "picture": 340, "oleObjects": 350,
        "controls": 360, "webPublishItems": 370, "tableParts": 380,
        "extLst": 390
    ]

    static let styleSheet: [String: Int] = [
        "numFmts": 10, "fonts": 20, "fills": 30, "borders": 40,
        "cellStyleXfs": 50, "cellXfs": 60, "cellStyles": 70,
        "dxfs": 80, "tableStyles": 90, "colors": 100, "extLst": 110
    ]

    static let sheetPr: [String: Int] = [
        "tabColor": 10, "outlinePr": 20, "pageSetUpPr": 30
    ]

    static let sheetView: [String: Int] = [
        "pane": 10, "selection": 20, "pivotSelection": 30, "extLst": 40
    ]

    static let xf: [String: Int] = [
        "alignment": 10, "protection": 20, "extLst": 30
    ]

    static let font: [String: Int] = [
        "b": 10, "i": 20, "strike": 30, "condense": 40, "extend": 50,
        "outline": 60, "shadow": 70, "u": 80, "vertAlign": 90,
        "sz": 100, "color": 110, "name": 120, "family": 130,
        "charset": 140, "scheme": 150
    ]

    static func effectiveRank(of element: SwiftOfficeCore.XMLElement, in order: [String: Int]) -> Int? {
        if let direct = order[element.localName] {
            return direct
        }
        if element.localName == "AlternateContent",
           let inner = element.firstChild(localName: "Choice")?.elementChildren.first {
            if let mapped = order[inner.localName] {
                return mapped
            }
            if inner.localName == "absPath" && order["workbookPr"] != nil {
                return 35
            }
        }
        return nil
    }
}

extension SwiftOfficeCore.XMLElement {
    /// Insert, replace, or remove a single SpreadsheetML child strictly in ECMA-376 XSD sequence,
    /// preserving `<mc:AlternateContent>` and vendor extensions in their schema positions.
    mutating func replaceOrderedChild(
        _ key: String,
        with child: SwiftOfficeCore.XMLElement?,
        order: [String: Int]
    ) {
        if let index = children.firstIndex(where: {
            if case .element(let element) = $0 { return element.localName == key }
            return false
        }) {
            if let child { children[index] = .element(child) } else { children.remove(at: index) }
            return
        }
        guard let child else { return }
        let targetRank = order[key] ?? Int.max
        var insertIndex = 0
        for (idx, node) in children.enumerated() {
            guard case .element(let existing) = node else { continue }
            if let rank = SpreadsheetSchemaOrder.effectiveRank(of: existing, in: order) {
                if rank <= targetRank {
                    insertIndex = idx + 1
                } else {
                    break
                }
            }
        }
        children.insert(.element(child), at: insertIndex)
    }

    /// Replace zero or more repeating SpreadsheetML children (such as `<conditionalFormatting>`) in XSD order.
    mutating func replaceAllOrderedChildren(
        _ key: String,
        with newElements: [SwiftOfficeCore.XMLElement],
        order: [String: Int]
    ) {
        children.removeAll {
            if case .element(let el) = $0 { return el.localName == key }
            return false
        }
        guard !newElements.isEmpty else { return }
        let targetRank = order[key] ?? Int.max
        var insertIndex = 0
        for (idx, node) in children.enumerated() {
            guard case .element(let existing) = node else { continue }
            if let rank = SpreadsheetSchemaOrder.effectiveRank(of: existing, in: order) {
                if rank <= targetRank {
                    insertIndex = idx + 1
                } else {
                    break
                }
            }
        }
        let wrapped = newElements.map(SwiftOfficeCore.XMLChild.element)
        children.insert(contentsOf: wrapped, at: insertIndex)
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
    var styleCount: Int { xfs.count }
    private var parentXFs: [SwiftOfficeCore.XMLElement]
    private var formatCodes: [Int: String]
    private var dxfs: [SwiftOfficeCore.XMLElement]
    private var styleIDs: [CellStyle: Int] = [:]
    private var dxfIDs: [SwiftOfficeCore.XMLElement: Int] = [:]
    private let home: SpreadsheetImport?
    private let themePalette: [String]
    private let indexed: [String]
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
        let orderedTags = [
            "lt1", "dk1", "lt2", "dk2",
            "accent1", "accent2", "accent3", "accent4", "accent5", "accent6",
            "hlink", "folHlink"
        ]
        return zip(orderedTags, defaultThemePalette).map { slotHex($0, fallback: $1) }
    }

    static func resolvedIndexedPalette(_ root: SwiftOfficeCore.XMLElement?) -> [String] {
        var indexed = defaultIndexedPalette
        if let customIndexed = root?.firstChild(localName: "colors")?
            .firstChild(localName: "indexedColors")?
            .children(localName: "rgbColor"), !customIndexed.isEmpty {
            for (idx, item) in customIndexed.enumerated() {
                if let val = item[attribute: "rgb"], [6, 8].contains(val.count), val.allSatisfy(\.isHexDigit) {
                    let hex = String(val.suffix(6)).uppercased()
                    if idx < indexed.count { indexed[idx] = hex } else { indexed.append(hex) }
                }
            }
        }
        return indexed
    }

    static func decodeTextRotation(_ raw: Int) -> Int? {
        if raw == 0 { return nil }
        if (1...90).contains(raw) || raw == 255 { return raw }
        if (91...180).contains(raw) { return -(raw - 90) }
        return nil
    }

    static func encodeTextRotation(_ angle: Int) throws -> String {
        if (1...90).contains(angle) || angle == 255 { return String(angle) }
        if (-90 ... -1).contains(angle) { return String(90 - angle) }
        throw OfficeError.invalidCell("Invalid text rotation \(angle)")
    }

    /// The entries of a table such as `cellXfs` in the order that indices count, which includes the selected branches.
    static func entries(_ table: String, _ name: String, in root: SwiftOfficeCore.XMLElement?) -> [SwiftOfficeCore.XMLElement] {
        guard let root, let group = root.firstChild(localName: table) else { return [] }
        guard group.firstChild(localName: "AlternateContent") != nil else { return group.children(localName: name) }
        return MarkupCompatibility.unwrap(group, inScopeNamespaces: MarkupCompatibility.collectNamespaces(on: root))
            .first?.children(localName: name) ?? []
    }

    static func numberFormatCodes(in root: SwiftOfficeCore.XMLElement) -> [Int: String] {
        var codes = [Int: String]()
        for node in root.firstChild(localName: "numFmts")?.children(localName: "numFmt") ?? [] {
            if let id = node[attribute: "numFmtId"].flatMap(Int.init) {
                codes[id] = node[attribute: "formatCode"]
            }
        }
        return codes
    }

    static func read(
        _ root: SwiftOfficeCore.XMLElement?, themePalette: [String] = defaultThemePalette, home: SpreadsheetImport? = nil
    ) -> [CellStyle] {
        guard let root else { return [CellStyle()] }
        let codes = numberFormatCodes(in: root)
        let indexed = home?.indexed ?? resolvedIndexedPalette(root)
        let fonts = entries("fonts", "font", in: root)
        let fills = entries("fills", "fill", in: root)
        let borders = entries("borders", "border", in: root)
        let parents = entries("cellStyleXfs", "xf", in: root).map { xf in
            func entry(_ key: String, in table: [SwiftOfficeCore.XMLElement]) -> SwiftOfficeCore.XMLElement? {
                let index = xf[attribute: key].flatMap(Int.init) ?? 0
                return table.indices.contains(index) ? table[index] : nil
            }
            let id = xf[attribute: "numFmtId"].flatMap(Int.init) ?? 0
            return ParentStyle(
                xf: xf, format: codes[id] ?? SpreadsheetFormat.code(for: id),
                font: entry("fontId", in: fonts), fill: entry("fillId", in: fills), border: entry("borderId", in: borders)
            )
        }
        let xfs = entries("cellXfs", "xf", in: root)
        guard !xfs.isEmpty else { return [CellStyle()] }
        return xfs.enumerated().map { idx, original in
            let parent = original[attribute: "xfId"].flatMap(Int.init).flatMap { parents.indices.contains($0) ? parents[$0] : nil }
            let xf = effectiveXF(original, parent: parent)
            var style = CellStyle()
            let format = xf[attribute: "numFmtId"].flatMap(Int.init) ?? 0
            style.numberFormat = codes[format] ?? SpreadsheetFormat.code(for: format)
            let fontID = xf[attribute: "fontId"].flatMap(Int.init) ?? 0
            let fontNode = fonts.indices.contains(fontID) ? fonts[fontID] : nil
            if let fontNode {
                readFont(fontNode, into: &style, theme: themePalette, indexed: indexed)
            }
            let fillID = xf[attribute: "fillId"].flatMap(Int.init) ?? 0
            let fillNode = fills.indices.contains(fillID) ? fills[fillID] : nil
            if let pattern = fillNode?.firstChild(localName: "patternFill"),
               pattern[attribute: "patternType"] == "solid" {
                style.backgroundColor = resolveColor(
                    pattern.firstChild(localName: "fgColor"),
                    theme: themePalette,
                    indexed: indexed
                )
            }
            let borderID = xf[attribute: "borderId"].flatMap(Int.init) ?? 0
            let borderNode = borders.indices.contains(borderID) ? borders[borderID] : nil
            if let borderNode {
                let parsedBorders = readBorders(borderNode, theme: themePalette, indexed: indexed)
                if !parsedBorders.isEmpty { style.borders = parsedBorders }
            }
            if let align = xf.firstChild(localName: "alignment") {
                style.alignment = align[attribute: "horizontal"].flatMap(CellStyle.Alignment.init(rawValue:))
                style.verticalAlignment = align[attribute: "vertical"].flatMap(CellStyle.VerticalAlignment.init(rawValue:))
                style.wrapsText = SpreadsheetXML.flag(align[attribute: "wrapText"])
                style.shrinksToFit = SpreadsheetXML.flag(align[attribute: "shrinkToFit"])
                if let ind = align[attribute: "indent"].flatMap(Int.init), ind > 0 { style.indent = ind }
                if let rawRot = align[attribute: "textRotation"].flatMap(Int.init) {
                    style.textRotation = decodeTextRotation(rawRot)
                }
            }
            if let prot = xf.firstChild(localName: "protection") {
                let locked = prot[attribute: "locked"].map(SpreadsheetXML.flag) ?? true
                let hidden = prot[attribute: "hidden"].map(SpreadsheetXML.flag) ?? false
                style.protection = CellProtection(isLocked: locked, isHidden: hidden)
            }
            style.sourceProvenance = StyleProvenance(
                xfIndex: idx, xfElement: original,
                fontElement: fontNode, fillElement: fillNode, borderElement: borderNode,
                baseline: style.snapshot,
                parent: parent,
                home: home
            )
            return style
        }
    }

    static func readDXFs(_ root: SwiftOfficeCore.XMLElement?, home: SpreadsheetImport) -> [CellStyle] {
        let dxfNodes = root.map { entries("dxfs", "dxf", in: $0) } ?? []
        return dxfNodes.enumerated().map { style(ofDXF: $1, index: $0, home: home) }
    }

    static func style(ofDXF dxf: SwiftOfficeCore.XMLElement, index: Int, home: SpreadsheetImport) -> CellStyle {
        let (themePalette, indexed) = (home.theme, home.indexed)
        var style = CellStyle()
        let fontNode = dxf.firstChild(localName: "font")
        if let fontNode {
            readFont(fontNode, into: &style, theme: themePalette, indexed: indexed)
        }
        let fillNode = dxf.firstChild(localName: "fill")
        if let pattern = fillNode?.firstChild(localName: "patternFill") {
            style.backgroundColor = resolveColor(
                pattern.firstChild(localName: "bgColor") ?? pattern.firstChild(localName: "fgColor"),
                theme: themePalette,
                indexed: indexed
            )
        }
        let borderNode = dxf.firstChild(localName: "border")
        if let borderNode {
            let b = readBorders(borderNode, theme: themePalette, indexed: indexed)
            if !b.isEmpty { style.borders = b }
        }
        if let numFmt = dxf.firstChild(localName: "numFmt") {
            style.numberFormat = numFmt[attribute: "formatCode"]
        }
        if let prot = dxf.firstChild(localName: "protection") {
            let locked = prot[attribute: "locked"].map(SpreadsheetXML.flag) ?? true
            let hidden = prot[attribute: "hidden"].map(SpreadsheetXML.flag) ?? false
            style.protection = CellProtection(isLocked: locked, isHidden: hidden)
        }
        style.sourceProvenance = StyleProvenance(
            xfIndex: index, xfElement: dxf,
            fontElement: fontNode, fillElement: fillNode, borderElement: borderNode,
            baseline: style.snapshot,
            differential: DifferentialFormat(dxf, style: style, home: home), home: home
        )
        return style
    }

    private static func readFont(
        _ font: SwiftOfficeCore.XMLElement,
        into style: inout CellStyle,
        theme: [String],
        indexed: [String]
    ) {
        func enabled(_ key: String) -> Bool {
            guard let node = font.firstChild(localName: key) else { return false }
            return !["0", "false", "none"].contains(node[attribute: "val"] ?? "")
        }
        style.fontName = font.firstChild(localName: "name")?[attribute: "val"]
        if let size = font.firstChild(localName: "sz")?[attribute: "val"].flatMap(Double.init),
           size.isFinite, size > 0 { style.fontSize = min(409, size) }
        style.fontColor = resolveColor(font.firstChild(localName: "color"), theme: theme, indexed: indexed)
        style.isBold = enabled("b")
        style.isItalic = enabled("i")
        style.isUnderlined = enabled("u")
        style.isStrikethrough = enabled("strike")
    }

    static func resolveColor(
        _ node: SwiftOfficeCore.XMLElement?,
        theme: [String] = defaultThemePalette,
        indexed: [String] = defaultIndexedPalette
    ) -> OfficeColor? {
        resolveHex(node, theme: theme, indexed: indexed).map(OfficeColor.hex)
    }

    private static func resolveHex(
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
        let maxC = max(r, g, b), minC = min(r, g, b)
        var l = (maxC + minC) / 2.0
        let delta = maxC - minC
        var h = 0.0, s = 0.0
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
        l = clampedTint < 0 ? (l * (1.0 + clampedTint)) : (l * (1.0 - clampedTint) + clampedTint)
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
            guard rawStyle != "none", let lineStyle = CellBorderLineStyle(rawValue: rawStyle) else { return nil }
            let col = resolveColor(el.firstChild(localName: "color"), theme: theme, indexed: indexed)
            return CellBorderEdge(style: lineStyle, color: col)
        }
        return CellBorders(
            top: edge("top"), bottom: edge("bottom"),
            left: edge("left") ?? edge("start"), right: edge("right") ?? edge("end"),
            diagonal: edge("diagonal"),
            hasDiagonalUp: SpreadsheetXML.flag(node[attribute: "diagonalUp"]),
            hasDiagonalDown: SpreadsheetXML.flag(node[attribute: "diagonalDown"])
        )
    }

    /// Colors of the theme are replaced before a workbook is written, see `Workbook.withResolvedColors`.
    static func argb(_ color: OfficeColor) throws -> String {
        guard color.invalidValue == nil, let rgb = color.hexString else {
            throw OfficeError.invalidContent(OfficeColor.message(forInvalid: color.invalidValue ?? ""), code: "XLSX_INVALID_COLOR")
        }
        return "FF" + rgb
    }

    /// Whether elements that were read from `home` can be written as they are.
    func owns(_ home: SpreadsheetImport?) -> Bool { home != nil && home === self.home }

    init(_ existing: SwiftOfficeCore.XMLElement?, themePalette: [String] = defaultThemePalette, home: SpreadsheetImport? = nil) {
        self.home = home
        self.themePalette = themePalette
        indexed = home?.indexed ?? Self.resolvedIndexedPalette(existing)
        root = existing ?? SwiftOfficeCore.XMLElement("styleSheet", [("xmlns", SpreadsheetXML.namespace)])
        fonts = Self.entries("fonts", "font", in: root)
        fills = Self.entries("fills", "fill", in: root)
        borders = Self.entries("borders", "border", in: root)
        formats = root.firstChild(localName: "numFmts")?.children(localName: "numFmt") ?? []
        xfs = Self.entries("cellXfs", "xf", in: root)
        formatCodes = Self.numberFormatCodes(in: root)
        parentXFs = Self.entries("cellStyleXfs", "xf", in: root)
        if parentXFs.isEmpty {
            var normal = Self.baseXF
            normal[attribute: "xfId"] = nil
            parentXFs.append(normal)
        }
        dxfs = Self.entries("dxfs", "dxf", in: root)

        if fonts.isEmpty { fonts = [Self.defaultFont] }
        if fills.isEmpty {
            fills = ["none", "gray125"].map {
                SwiftOfficeCore.XMLElement("fill", elements: [SwiftOfficeCore.XMLElement("patternFill", [("patternType", $0)])])
            }
        }
        if borders.isEmpty { borders = [Self.emptyBorder] }
        if xfs.isEmpty { xfs = [Self.baseXF] }

        for (i, style) in Self.read(existing, themePalette: themePalette).enumerated() where styleIDs[style] == nil {
            let fillID = xfs.indices.contains(i) ? (xfs[i][attribute: "fillId"].flatMap(Int.init) ?? 0) : 0
            let hasUnmodeledFill: Bool = {
                guard fillID > 0, fills.indices.contains(fillID) else { return false }
                if fills[fillID].firstChild(localName: "gradientFill") != nil { return true }
                let pat = fills[fillID].firstChild(localName: "patternFill")?[attribute: "patternType"] ?? "none"
                return pat != "none" && pat != "solid"
            }()
            if !hasUnmodeledFill {
                styleIDs[style] = i
            }
        }
        if styleIDs[CellStyle()] == nil { styleIDs[CellStyle()] = 0 }

        for (i, dxf) in dxfs.enumerated() where dxfIDs[dxf] == nil { dxfIDs[dxf] = i }
        for dxf in dxfs {
            if let numFmt = dxf.firstChild(localName: "numFmt"),
               let id = numFmt[attribute: "numFmtId"].flatMap(Int.init), (0...65535).contains(id) {
                nextID = max(nextID, id + 1)
            }
        }

        for (i, font) in fonts.enumerated() { fontIDs[font] = i }
        for (i, fill) in fills.enumerated() {
            if let pattern = fill.firstChild(localName: "patternFill"),
               pattern[attribute: "patternType"] == "solid",
               let color = Self.resolveColor(pattern.firstChild(localName: "fgColor"), theme: themePalette, indexed: indexed),
               let argbKey = try? Self.argb(color) {
                if fillIDs[argbKey] == nil { fillIDs[argbKey] = i }
            }
        }
        for (i, borderNode) in borders.enumerated() {
            let parsed = Self.readBorders(borderNode, theme: themePalette, indexed: indexed)
            if !parsed.isEmpty, borderIDs[parsed] == nil { borderIDs[parsed] = i }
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
        SwiftOfficeCore.XMLElement("sz", [("val", "11")]), SwiftOfficeCore.XMLElement("name", [("val", "Calibri")])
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
        if let prov = style.sourceProvenance {
            return try resolveProvenanceXF(for: style, provenance: prov)
        }
        if let id = styleIDs[style] { return id }
        guard xfs.count < 65_490, nextID <= 65_535 else {
            throw OfficeError.invalidWorkbook("Too many cell formats")
        }
        var xf = Self.baseXF
        let fontNode = try Self.makeFontElement(for: style, baseFont: nil, baseSnap: nil)
        xf[attribute: "fontId"] = String(internFont(fontNode))
        xf[attribute: "applyFont"] = "1"

        if let color = style.backgroundColor {
            xf[attribute: "fillId"] = String(try internSolidFill(color))
            xf[attribute: "applyFill"] = "1"
        }
        if let cellBorders = style.borders, !cellBorders.isEmpty {
            xf[attribute: "borderId"] = String(try internBorder(cellBorders))
            xf[attribute: "applyBorder"] = "1"
        }
        if let code = style.numberFormat, !code.isEmpty {
            xf[attribute: "numFmtId"] = String(internNumberFormat(code))
            xf[attribute: "applyNumberFormat"] = "1"
        }
        if let alignment = try Self.makeAlignmentElement(style) {
            xf[attribute: "applyAlignment"] = "1"
            xf.replaceOrderedChild("alignment", with: alignment, order: SpreadsheetSchemaOrder.xf)
        }
        if let prot = Self.makeProtectionElement(style.protection) {
            xf[attribute: "applyProtection"] = "1"
            xf.replaceOrderedChild("protection", with: prot, order: SpreadsheetSchemaOrder.xf)
        }

        let id = xfs.count
        styleIDs[style] = id
        xfs.append(xf)
        return id
    }

    mutating func dxfID(for style: CellStyle, format: DifferentialFormat?) throws -> Int {
        if let prov = style.sourceProvenance,
           owns(prov.home),
           style.snapshot == prov.baseline,
           dxfs.indices.contains(prov.xfIndex),
           dxfs[prov.xfIndex] == prov.xfElement {
            return prov.xfIndex
        }
        let element = try dxfElement(for: style, format: format)
        if let existing = dxfIDs[element] { return existing }
        let id = dxfs.count
        dxfs.append(element)
        dxfIDs[element] = id
        return id
    }

    /// The element for the look of a conditional format.
    mutating func dxfElement(for style: CellStyle, format: DifferentialFormat?) throws -> SwiftOfficeCore.XMLElement {
        var element: SwiftOfficeCore.XMLElement
        if let source = style.sourceProvenance, let differential = source.differential, owns(source.home) {
            element = try differential.element(for: style, original: source.xfElement)
        } else {
            element = try format?.element(for: style) ?? Self.plainDXF(for: style)
        }
        if var number = element.firstChild(localName: "numFmt"), let code = number[attribute: "formatCode"],
           number[attribute: "numFmtId"] == nil {
            number.attributes.insert(XMLAttribute("numFmtId", String(internNumberFormat(code))), at: 0)
            element.replaceOrderedChild("numFmt", with: number, order: [:])
        }
        return element
    }

    /// What the properties alone say. A number format has no number yet.
    static func plainDXF(for style: CellStyle) throws -> SwiftOfficeCore.XMLElement {
        var children: [SwiftOfficeCore.XMLElement] = []

        var fontChildren: [SwiftOfficeCore.XMLElement] = []
        if style.isBold { fontChildren.append(SwiftOfficeCore.XMLElement("b")) }
        if style.isItalic { fontChildren.append(SwiftOfficeCore.XMLElement("i")) }
        if style.isStrikethrough { fontChildren.append(SwiftOfficeCore.XMLElement("strike")) }
        if style.isUnderlined { fontChildren.append(SwiftOfficeCore.XMLElement("u")) }
        if let size = style.fontSize {
            fontChildren.append(SwiftOfficeCore.XMLElement("sz", [("val", String(size))]))
        }
        if let color = style.fontColor {
            fontChildren.append(SwiftOfficeCore.XMLElement("color", [("rgb", try Self.argb(color))]))
        }
        if let name = style.fontName {
            fontChildren.append(SwiftOfficeCore.XMLElement("name", [("val", name)]))
        }
        if !fontChildren.isEmpty {
            children.append(SwiftOfficeCore.XMLElement("font", elements: fontChildren))
        }

        if let code = style.numberFormat, !code.isEmpty {
            children.append(SwiftOfficeCore.XMLElement("numFmt", [("formatCode", code)]))
        }

        if let bg = style.backgroundColor {
            let argb = try Self.argb(bg)
            children.append(SwiftOfficeCore.XMLElement("fill", elements: [
                SwiftOfficeCore.XMLElement("patternFill", [("patternType", "solid")], elements: [
                    SwiftOfficeCore.XMLElement("fgColor", [("rgb", argb)]),
                    SwiftOfficeCore.XMLElement("bgColor", [("rgb", argb)])
                ])
            ]))
        }

        if let b = style.borders, !b.isEmpty {
            var border = try Self.makeBorderElement(b)
            // Here, a side without a line would remove that of the cell.
            border.children.removeAll { if case .element(let side) = $0 { side.attributes.isEmpty } else { false } }
            children.append(border)
        }
        if let prot = Self.makeProtectionElement(style.protection) {
            children.append(prot)
        }
        return SwiftOfficeCore.XMLElement("dxf", elements: children)
    }

    static func makeBorderElement(_ cellBorders: CellBorders) throws -> SwiftOfficeCore.XMLElement {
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
        var attrs: [(String, String)] = []
        if cellBorders.hasDiagonalUp { attrs.append(("diagonalUp", "1")) }
        if cellBorders.hasDiagonalDown { attrs.append(("diagonalDown", "1")) }
        return SwiftOfficeCore.XMLElement("border", attrs, elements: [
            try makeEdge("left", cellBorders.left),
            try makeEdge("right", cellBorders.right),
            try makeEdge("top", cellBorders.top),
            try makeEdge("bottom", cellBorders.bottom),
            try makeEdge("diagonal", cellBorders.diagonal)
        ])
    }

}

extension SpreadsheetStyles {
    func document() -> SwiftOfficeCore.XMLDocument {
        var result = root
        if result[attribute: "xmlns"] == nil { result[attribute: "xmlns"] = SpreadsheetXML.namespace }
        let order = SpreadsheetSchemaOrder.styleSheet
        func add(_ key: String, _ nodes: [SwiftOfficeCore.XMLElement], preserve: Bool = false) {
            let source = result.firstChild(localName: key)
            guard !nodes.isEmpty, !preserve || source == nil else { return }
            var group = source ?? SwiftOfficeCore.XMLElement(key)
            // Existing entries only grow. Keep vendor attributes, AlternateContent branches and extensions.
            let existing = nodes.first.map { Self.entries(key, $0.localName, in: root).count } ?? 0
            let end = group.children.firstIndex {
                if case .element(let node) = $0 { return node.localName == "extLst" }
                return false
            } ?? group.children.count
            group.children.insert(contentsOf: nodes.dropFirst(existing).map(XMLChild.element), at: end)
            group[attribute: "count"] = String(nodes.count)
            result.replaceOrderedChild(key, with: group, order: order)
        }
        add("numFmts", formats)
        add("fonts", fonts)
        add("fills", fills)
        add("borders", borders)
        add("cellStyleXfs", parentXFs)
        add("cellXfs", xfs)
        add("cellStyles", [
            SwiftOfficeCore.XMLElement("cellStyle", [("name", "Normal"), ("xfId", "0"), ("builtinId", "0")])
        ], preserve: true)
        add("dxfs", dxfs)
        return SwiftOfficeCore.XMLDocument(root: result)
    }
}

extension SpreadsheetStyles {
    /// Keep the source XF for round trips, but make inherited fields explicit when only Normal will be written.
    private static func effectiveXF(_ original: SwiftOfficeCore.XMLElement, parent: ParentStyle?) -> SwiftOfficeCore.XMLElement {
        guard let parent, original[attribute: "xfId"].flatMap(Int.init) != 0 else { return original }
        var xf = original
        for (field, flag) in [("fontId", "applyFont"), ("fillId", "applyFill"), ("borderId", "applyBorder"),
                              ("numFmtId", "applyNumberFormat")] {
            let parentApplies = parent.xf[attribute: flag].map(SpreadsheetXML.flag) ?? true
            let childExplicit = original[attribute: field].flatMap(Int.init).map { $0 != 0 } ?? false
            guard parentApplies, !childExplicit, !SpreadsheetXML.flag(original[attribute: flag]),
                  let id = parent.xf[attribute: field], id != "0" else { continue }
            xf[attribute: field] = id
            xf[attribute: flag] = "1"
        }
        for (field, flag) in [("alignment", "applyAlignment"), ("protection", "applyProtection")] {
            let parentApplies = parent.xf[attribute: flag].map(SpreadsheetXML.flag) ?? true
            guard parentApplies, original.firstChild(localName: field) == nil, !SpreadsheetXML.flag(original[attribute: flag]),
                  let child = parent.xf.firstChild(localName: field) else { continue }
            xf.replaceOrderedChild(field, with: child, order: SpreadsheetSchemaOrder.xf)
            xf[attribute: flag] = "1"
        }
        return xf
    }

    mutating func internFont(_ font: SwiftOfficeCore.XMLElement) -> Int {
        if let existing = fontIDs[font] { return existing }
        let idx = fonts.count
        fontIDs[font] = idx
        fonts.append(font)
        return idx
    }

    mutating func internRawFill(_ fill: SwiftOfficeCore.XMLElement) -> Int {
        if let existing = fills.firstIndex(of: fill) { return existing }
        fills.append(fill)
        return fills.count - 1
    }

    mutating func internSolidFill(_ color: OfficeColor) throws -> Int {
        let rgb = try Self.argb(color)
        if let existing = fillIDs[rgb] { return existing }
        let idx = fills.count
        fillIDs[rgb] = idx
        fills.append(SwiftOfficeCore.XMLElement("fill", elements: [
            SwiftOfficeCore.XMLElement("patternFill", [("patternType", "solid")], elements: [
                SwiftOfficeCore.XMLElement("fgColor", [("rgb", rgb)]),
                SwiftOfficeCore.XMLElement("bgColor", [("indexed", "64")])
            ])
        ]))
        return idx
    }

    mutating func internRawBorder(_ border: SwiftOfficeCore.XMLElement) -> Int {
        if let existing = borders.firstIndex(of: border) { return existing }
        borders.append(border)
        return borders.count - 1
    }

    mutating func internBorder(_ cellBorders: CellBorders) throws -> Int {
        if let existing = borderIDs[cellBorders] { return existing }
        let borderNode = try Self.makeBorderElement(cellBorders)
        let idx = borders.count
        borderIDs[cellBorders] = idx
        borders.append(borderNode)
        return idx
    }

    mutating func internNumberFormat(_ code: String) -> Int {
        if let known = customIDs[code], formatCodes[known] == code { return known }
        if let builtIn = SpreadsheetFormat.canonicalBuiltInCodeToID[code], formatCodes[builtIn] == nil { return builtIn }
        let id = nextID
        nextID += 1
        customIDs[code] = id
        formatCodes[id] = code
        formats.append(SwiftOfficeCore.XMLElement("numFmt", [("numFmtId", String(id)), ("formatCode", code)]))
        return id
    }

    private func isSameEntry(_ id: String?, _ source: SwiftOfficeCore.XMLElement?, in table: [SwiftOfficeCore.XMLElement]) -> Bool {
        let index = id.flatMap(Int.init) ?? 0
        return source == nil || table.indices.contains(index) && table[index] == source
    }

    private func format(of xf: SwiftOfficeCore.XMLElement) -> String? {
        let id = xf[attribute: "numFmtId"].flatMap(Int.init) ?? 0
        return formatCodes[id] ?? SpreadsheetFormat.code(for: id)
    }

    private mutating func parentID(for parent: ParentStyle, index: Int) throws -> Int {
        // A rebuilt workbook keeps the cell's formatting but starts with just the Normal style.
        guard home != nil else { return 0 }
        var xf = parent.xf
        if parentXFs.indices.contains(index), parentXFs[index] == xf, format(of: xf) == parent.format,
           isSameEntry(xf[attribute: "fontId"], parent.font, in: fonts),
           isSameEntry(xf[attribute: "fillId"], parent.fill, in: fills),
           isSameEntry(xf[attribute: "borderId"], parent.border, in: borders) { return index }
        if let font = parent.font { xf[attribute: "fontId"] = String(internFont(font)) }
        if let fill = parent.fill { xf[attribute: "fillId"] = String(internRawFill(fill)) }
        if let border = parent.border { xf[attribute: "borderId"] = String(internRawBorder(border)) }
        if let code = parent.format, format(of: xf) != code {
            guard nextID <= 65_535 else { throw OfficeError.invalidWorkbook("Too many number formats") }
            xf[attribute: "numFmtId"] = String(internNumberFormat(code))
        }
        if let id = parentXFs.firstIndex(of: xf) { return id }
        guard parentXFs.count < 65_490 else { throw OfficeError.invalidWorkbook("Too many parent styles") }
        parentXFs.append(xf)
        return parentXFs.count - 1
    }

    private func matchingColors(_ prov: StyleProvenance) -> StyleProvenance {
        guard let source = prov.home, !owns(source), source.theme != themePalette || source.indexed != indexed else { return prov }
        func converted(_ element: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement {
            var copy = element
            if ["color", "fgColor", "bgColor"].contains(element.localName),
               let hex = Self.resolveHex(element, theme: source.theme, indexed: source.indexed),
               hex != Self.resolveHex(element, theme: themePalette, indexed: indexed) {
                copy.attributes.removeAll { ["theme", "indexed", "tint"].contains($0.name) }
                copy[attribute: "rgb"] = "FF" + hex
            }
            copy.children = element.children.map { child in
                guard case .element(let inner) = child else { return child }
                return .element(converted(inner))
            }
            return copy
        }
        return StyleProvenance(
            xfIndex: prov.xfIndex, xfElement: prov.xfElement, fontElement: prov.fontElement.map(converted),
            fillElement: prov.fillElement.map(converted), borderElement: prov.borderElement.map(converted),
            baseline: prov.baseline, parent: prov.parent.map {
                ParentStyle(xf: $0.xf, format: $0.format, font: $0.font.map(converted),
                            fill: $0.fill.map(converted), border: $0.border.map(converted))
            }, home: prov.home
        )
    }

    mutating func resolveProvenanceXF(for style: CellStyle, provenance: StyleProvenance) throws -> Int {
        let prov = matchingColors(provenance)
        let snap = style.snapshot
        // A cell can come from another workbook, where the same numbers mean other entries.
        let originalParent = prov.xfElement[attribute: "xfId"].flatMap(Int.init)
        let parent = try prov.parent.map { try parentID(for: $0, index: originalParent ?? 0) }
        let effective = Self.effectiveXF(prov.xfElement, parent: prov.parent)
        let sameTable = parent == originalParent && format(of: effective) == prov.baseline.numberFormat
            && xfs.indices.contains(prov.xfIndex) && xfs[prov.xfIndex] == prov.xfElement
            && isSameEntry(effective[attribute: "fontId"], prov.fontElement, in: fonts)
            && isSameEntry(effective[attribute: "fillId"], prov.fillElement, in: fills)
            && isSameEntry(effective[attribute: "borderId"], prov.borderElement, in: borders)
        if snap == prov.baseline && sameTable {
            return prov.xfIndex
        }
        guard xfs.count < 65_490, nextID <= 65_535 else {
            throw OfficeError.invalidWorkbook("Too many cell formats")
        }
        var xf = home == nil ? effective : prov.xfElement
        if !sameTable, xf[attribute: "xfId"] != nil { xf[attribute: "xfId"] = String(parent ?? 0) }
        if snap.font == prov.baseline.font {
            if !sameTable, let fElem = prov.fontElement {
                xf[attribute: "fontId"] = String(internFont(fElem))
            }
        } else {
            let fontNode = try Self.makeFontElement(for: style, baseFont: prov.fontElement, baseSnap: prov.baseline.font)
            xf[attribute: "fontId"] = String(internFont(fontNode))
            xf[attribute: "applyFont"] = "1"
        }

        if snap.backgroundColor == prov.baseline.backgroundColor {
            if !sameTable, let flElem = prov.fillElement {
                xf[attribute: "fillId"] = String(internRawFill(flElem))
            }
        } else if let bg = snap.backgroundColor {
            xf[attribute: "fillId"] = String(try internSolidFill(bg))
            xf[attribute: "applyFill"] = "1"
        } else {
            xf[attribute: "fillId"] = "0"
            xf[attribute: "applyFill"] = nil
        }

        if snap.borders == prov.baseline.borders {
            if !sameTable, let bdElem = prov.borderElement {
                xf[attribute: "borderId"] = String(internRawBorder(bdElem))
            }
        } else if let b = snap.borders, !b.isEmpty {
            xf[attribute: "borderId"] = String(try internBorder(b))
            xf[attribute: "applyBorder"] = "1"
        } else {
            xf[attribute: "borderId"] = "0"
            xf[attribute: "applyBorder"] = nil
        }

        if snap.numberFormat == prov.baseline.numberFormat {
            if !sameTable, let code = snap.numberFormat, !code.isEmpty {
                xf[attribute: "numFmtId"] = String(internNumberFormat(code))
            }
        } else if let code = snap.numberFormat, !code.isEmpty {
            xf[attribute: "numFmtId"] = String(internNumberFormat(code))
            xf[attribute: "applyNumberFormat"] = "1"
        } else {
            xf[attribute: "numFmtId"] = "0"
            xf[attribute: "applyNumberFormat"] = nil
        }

        if snap.alignment != prov.baseline.alignment {
            let al = try Self.makeAlignmentElement(style)
            xf.replaceOrderedChild("alignment", with: al, order: SpreadsheetSchemaOrder.xf)
            xf[attribute: "applyAlignment"] = al != nil ? "1" : nil
        }
        if snap.protection != prov.baseline.protection {
            let pr = Self.makeProtectionElement(snap.protection)
            xf.replaceOrderedChild("protection", with: pr, order: SpreadsheetSchemaOrder.xf)
            xf[attribute: "applyProtection"] = pr != nil ? "1" : nil
        }
        if let existing = xfs.firstIndex(of: xf) { return existing }
        xfs.append(xf)
        return xfs.count - 1
    }

    static func makeFontElement(
        for style: CellStyle,
        baseFont: SwiftOfficeCore.XMLElement?,
        baseSnap: CellStyleFontSnapshot?
    ) throws -> SwiftOfficeCore.XMLElement {
        if let size = style.fontSize, !(1...409).contains(size) {
            throw OfficeError.invalidCell("Invalid font size")
        }
        let order = SpreadsheetSchemaOrder.font
        var font = baseFont ?? defaultFont
        if style.fontName != baseSnap?.fontName {
            let nameNode = style.fontName.map { SwiftOfficeCore.XMLElement("name", [("val", $0)]) }
            font.replaceOrderedChild("name", with: nameNode, order: order)
        }
        if style.fontSize != baseSnap?.fontSize {
            let szNode = style.fontSize.map { SwiftOfficeCore.XMLElement("sz", [("val", String($0))]) }
            font.replaceOrderedChild("sz", with: szNode, order: order)
        }
        if style.isBold != (baseSnap?.isBold ?? false) {
            font.replaceOrderedChild("b", with: style.isBold ? SwiftOfficeCore.XMLElement("b") : nil, order: order)
        }
        if style.isItalic != (baseSnap?.isItalic ?? false) {
            font.replaceOrderedChild("i", with: style.isItalic ? SwiftOfficeCore.XMLElement("i") : nil, order: order)
        }
        if style.isUnderlined != (baseSnap?.isUnderlined ?? false) {
            font.replaceOrderedChild("u", with: style.isUnderlined ? SwiftOfficeCore.XMLElement("u") : nil, order: order)
        }
        if style.isStrikethrough != (baseSnap?.isStrikethrough ?? false) {
            font.replaceOrderedChild("strike", with: style.isStrikethrough ? SwiftOfficeCore.XMLElement("strike") : nil, order: order)
        }
        if style.fontColor != baseSnap?.fontColor {
            let colNode = try style.fontColor.map { SwiftOfficeCore.XMLElement("color", [("rgb", try argb($0))]) }
            font.replaceOrderedChild("color", with: colNode, order: order)
        }
        // Other programs write the properties in an order of their own.
        let ranks = font.children.map { child in
            if case .element(let element) = child { order[element.localName] ?? Int.max } else { Int.max }
        }
        font.children = ranks.indices.sorted { (ranks[$0], $0) < (ranks[$1], $1) }.map { font.children[$0] }
        return font
    }

    static func makeAlignmentElement(_ style: CellStyle) throws -> SwiftOfficeCore.XMLElement? {
        guard style.wrapsText || style.shrinksToFit || style.alignment != nil || style.verticalAlignment != nil
            || (style.indent ?? 0) > 0 || (style.textRotation ?? 0) != 0 else {
            return nil
        }
        var alignment = SwiftOfficeCore.XMLElement("alignment")
        alignment[attribute: "horizontal"] = style.alignment?.rawValue
        alignment[attribute: "vertical"] = style.verticalAlignment?.rawValue
        if style.wrapsText { alignment[attribute: "wrapText"] = "1" }
        if style.shrinksToFit { alignment[attribute: "shrinkToFit"] = "1" }
        if let ind = style.indent, ind > 0 { alignment[attribute: "indent"] = String(ind) }
        if let rot = style.textRotation, rot != 0 {
            alignment[attribute: "textRotation"] = try encodeTextRotation(rot)
        }
        return alignment
    }

    static func makeProtectionElement(_ protection: CellProtection?) -> SwiftOfficeCore.XMLElement? {
        guard let protection else { return nil }
        return SwiftOfficeCore.XMLElement("protection", [
            ("locked", protection.isLocked ? "1" : "0"),
            ("hidden", protection.isHidden ? "1" : "0")
        ])
    }
}
