import Foundation
import SwiftOfficeCore
import struct SwiftOfficeCore.XMLElement
import struct SwiftOfficeCore.XMLDocument

extension XMLElement {
    /// Retain unknown children and insert new SpreadsheetML nodes in schema order.
    mutating func replaceSpreadsheetChild(_ key: String, with child: XMLElement?, after predecessors: [String]) {
        if let index = children.firstIndex(where: {
            if case .element(let element) = $0 { return element.localName == key }
            return false
        }) {
            if let child { children[index] = .element(child) }
            else { children.remove(at: index) }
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
    private var root: XMLElement
    private var fonts: [XMLElement]
    private var fills: [XMLElement]
    private var formats: [XMLElement]
    private var xfs: [XMLElement]
    private var styleIDs: [CellStyle: Int] = [:]
    private var customIDs: [String: Int] = [:]
    private var nextID = 164
    private var fontIDs: [XMLElement: Int] = [:]
    private var fillIDs: [String: Int] = [:]

    static func read(_ root: XMLElement?) -> [CellStyle] {
        guard let root else { return [CellStyle()] }
        var codes = [Int: String]()
        for node in root.firstChild(localName: "numFmts")?.children(localName: "numFmt") ?? [] {
            if let id = node[attribute: "numFmtId"].flatMap(Int.init) { codes[id] = node[attribute: "formatCode"] }
        }
        let fonts = root.firstChild(localName: "fonts")?.children(localName: "font") ?? []
        let fills = root.firstChild(localName: "fills")?.children(localName: "fill") ?? []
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
                style.fontColor = rgb(font.firstChild(localName: "color"))
                style.isBold = enabled("b")
                style.isItalic = enabled("i")
                style.isUnderlined = enabled("u")
            }
            let fillID = xf[attribute: "fillId"].flatMap(Int.init) ?? 0
            if fills.indices.contains(fillID), let pattern = fills[fillID].firstChild(localName: "patternFill"),
               pattern[attribute: "patternType"] == "solid" {
                style.backgroundColor = rgb(pattern.firstChild(localName: "fgColor"))
            }
            if let align = xf.firstChild(localName: "alignment") {
                style.alignment = align[attribute: "horizontal"].flatMap(CellStyle.Alignment.init(rawValue:))
                style.wrapsText = SpreadsheetXML.flag(align[attribute: "wrapText"])
            }
            return style
        }
    }

    private static func rgb(_ node: XMLElement?) -> String? {
        guard let rgb = node?[attribute: "rgb"], [6, 8].contains(rgb.count), rgb.allSatisfy(\.isHexDigit) else {
            return nil
        }
        return String(rgb.suffix(6)).uppercased()
    }

    private static func argb(_ value: String) throws -> String {
        let rgb = value.hasPrefix("#") ? String(value.dropFirst()) : value
        guard rgb.count == 6, rgb.allSatisfy(\.isHexDigit) else {
            throw SpreadsheetError.invalidCell("Expected six-digit RGB color")
        }
        return "FF" + rgb.uppercased()
    }

    init(_ existing: XMLElement?) {
        root = existing ?? XMLElement("styleSheet", [("xmlns", SpreadsheetXML.namespace)])
        fonts = root.firstChild(localName: "fonts")?.children(localName: "font") ?? []
        fills = root.firstChild(localName: "fills")?.children(localName: "fill") ?? []
        formats = root.firstChild(localName: "numFmts")?.children(localName: "numFmt") ?? []
        xfs = root.firstChild(localName: "cellXfs")?.children(localName: "xf") ?? []
        if fonts.isEmpty { fonts = [Self.defaultFont] }
        if fills.isEmpty {
            fills = ["none", "gray125"].map { XMLElement("fill", elements: [XMLElement("patternFill", [("patternType", $0)])]) }
        }
        if xfs.isEmpty { xfs = [Self.baseXF] }
        for (i, style) in Self.read(existing).enumerated() where styleIDs[style] == nil { styleIDs[style] = i }
        styleIDs[CellStyle()] = 0
        for (i, font) in fonts.enumerated() { fontIDs[font] = i }
        for format in formats {
            if let id = format[attribute: "numFmtId"].flatMap(Int.init), (0...65535).contains(id),
               let code = format[attribute: "formatCode"] {
                customIDs[code] = id
                nextID = max(nextID, id + 1)
            }
        }
    }

    private static let defaultFont = XMLElement("font", elements: [
        XMLElement("name", [("val", "Calibri")]), XMLElement("sz", [("val", "11")])
    ])
    private static let baseXF = XMLElement("xf", [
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
        if let name = style.fontName { font.children[0] = .element(XMLElement("name", [("val", name)])) }
        if let size = style.fontSize {
            guard (1...409).contains(size) else { throw SpreadsheetError.invalidCell("Invalid font size") }
            font.children[1] = .element(XMLElement("sz", [("val", String(size))]))
        }
        if style.isBold { font.append(XMLElement("b")) }
        if style.isItalic { font.append(XMLElement("i")) }
        if style.isUnderlined { font.append(XMLElement("u")) }
        if let color = style.fontColor { font.append(XMLElement("color", [("rgb", try Self.argb(color))])) }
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
                fills.append(XMLElement("fill", elements: [
                    XMLElement("patternFill", [("patternType", "solid")], elements: [
                        XMLElement("fgColor", [("rgb", rgb)]), XMLElement("bgColor", [("indexed", "64")])
                    ])
                ]))
            }
            xf[attribute: "fillId"] = String(fillIDs[rgb] ?? 0)
            xf[attribute: "applyFill"] = "1"
        }
        if let code = style.numberFormat, !code.isEmpty {
            let id: Int
            if let known = customIDs[code] ?? SpreadsheetFormat.builtIn.first(where: { $0.value == code })?.key {
                id = known
            } else {
                id = nextID
                nextID += 1
                customIDs[code] = id
                formats.append(XMLElement("numFmt", [("numFmtId", String(id)), ("formatCode", code)]))
            }
            xf[attribute: "numFmtId"] = String(id)
            xf[attribute: "applyNumberFormat"] = "1"
        }
        if style.wrapsText || style.alignment != nil {
            var alignment = XMLElement("alignment")
            alignment[attribute: "horizontal"] = style.alignment?.rawValue
            if style.wrapsText { alignment[attribute: "wrapText"] = "1" }
            xf[attribute: "applyAlignment"] = "1"
            xf.append(alignment)
        }
        let id = xfs.count
        styleIDs[style] = id
        xfs.append(xf)
        return id
    }

    func document() -> XMLDocument {
        var result = root
        if result[attribute: "xmlns"] == nil { result[attribute: "xmlns"] = SpreadsheetXML.namespace }
        var previous = [String]()
        func add(_ key: String, _ nodes: [XMLElement], preserve: Bool = false) {
            if !nodes.isEmpty, !preserve || result.firstChild(localName: key) == nil {
                let group = XMLElement(key, [("count", String(nodes.count))], elements: nodes)
                result.replaceSpreadsheetChild(key, with: group, after: previous)
            }
            previous.append(key)
        }
        add("numFmts", formats)
        add("fonts", fonts)
        add("fills", fills)
        add("borders", [XMLElement("border")], preserve: true)
        var normal = Self.baseXF
        normal[attribute: "xfId"] = nil
        add("cellStyleXfs", [normal], preserve: true)
        add("cellXfs", xfs)
        add("cellStyles", [XMLElement("cellStyle", [("name", "Normal"), ("xfId", "0"), ("builtinId", "0")])], preserve: true)
        return XMLDocument(root: result)
    }
}
