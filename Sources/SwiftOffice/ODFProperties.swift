import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftXLSX

private typealias Element = SwiftOfficeCore.XMLElement

extension ODFWriterRegistry {
    mutating func textProperties(_ run: WordRunFormat) -> [String: String] {
        var text: [String: String] = [:]
        for (key, font) in [("font-name", run.fontName), ("font-name-asian", run.eastAsianFontName),
                            ("font-name-complex", run.complexScriptFontName)] {
            if let font, !font.isEmpty {
                fontNames.insert(font)
                text["style:" + key] = font
            }
        }
        text["fo:font-size"] = run.fontSize.map(ODFXML.formatPoints)
        text["style:font-size-asian"] = text["fo:font-size"]
        text["fo:font-weight"] = run.isBold.map { $0 ? "bold" : "normal" }
        text["fo:font-style"] = run.isItalic.map { $0 ? "italic" : "normal" }
        for script in ["asian", "complex"] {
            text["style:font-weight-" + script] = text["fo:font-weight"]
            text["style:font-style-" + script] = text["fo:font-style"]
        }
        text["style:text-underline-style"] = run.isUnderlined.map { $0 ? "solid" : "none" }
        if run.underlineStyle == .double { text["style:text-underline-type"] = "double" }
        text["style:text-underline-color"] = run.underlineColor.flatMap { theme.resolveColor($0)?.hexDescription }
        text["style:text-line-through-style"] = run.isStrikethrough.map { $0 ? "solid" : "none" }
        if run.isDoubleStrikethrough == true { text["style:text-line-through-type"] = "double" }
        text["fo:font-variant"] = run.isSmallCaps.map { $0 ? "small-caps" : "normal" }
        text["fo:text-transform"] = run.isAllCaps.map { $0 ? "uppercase" : "none" }
        text["fo:letter-spacing"] = run.characterSpacing.map(ODFXML.formatOffset)
        if run.verticalPosition != .baseline {
            text["style:text-position"] = run.verticalPosition == .superscript ? "super 58%" : "sub 58%"
        }
        if run.isHidden == true { text["text:display"] = "none" }
        text["fo:color"] = run.color.flatMap { theme.resolveColor($0)?.hexDescription }
        text["fo:background-color"] = run.highlightColor.flatMap { theme.resolveColor($0)?.hexDescription }
        return text
    }

    func writeBorders(_ borders: WordBorders?, into props: inout [String: String]) {
        guard let borders else { return }
        for (side, border) in [("top", borders.top), ("bottom", borders.bottom), ("left", borders.left), ("right", borders.right)] {
            guard let border else { continue }
            let color = border.color?.resolved(in: theme).hexString ?? "000000"
            let style: String = switch border.style {
            case .double, .triple: "double"
            case .dotted: "dotted"
            case .dashed: "dashed"
            default: "solid"
            }
            if [.wave, .triple].contains(border.style) { report?.formatting("Wave and triple borders") }
            props["fo:border-" + side] = border.style == .none || border.width <= 0
                ? "none" : "\(ODFXML.formatPoints(border.width)) \(style) #\(color)"
            props["fo:padding-" + side] = ODFXML.formatPoints(border.space)
        }
    }

    mutating func wordCellStyle(_ cell: WordTableCell, table: WordTable, row: Int,
                                columns: Range<Int>, width: Int, rowSpan: Int) -> String? {
        var props: [String: String] = [:]
        props["fo:background-color"] = cell.backgroundColor.flatMap { theme.resolveColor($0)?.hexDescription }
        props["style:vertical-align"] = cell.verticalAlignment.map { $0 == .center ? "middle" : $0.rawValue }
        if table.hasBorders { props["fo:border"] = "0.5pt solid #000000" }
        if let edges = table.borders {
            writeBorders(WordBorders(
                top: row == 0 ? edges.top : edges.insideHorizontal,
                bottom: row + rowSpan == table.rows.count ? edges.bottom : edges.insideHorizontal,
                left: columns.lowerBound == 0 ? edges.left : edges.insideVertical,
                right: columns.upperBound == width ? edges.right : edges.insideVertical
            ), into: &props)
        }
        writeBorders(cell.borders, into: &props)
        guard !props.isEmpty else { return nil }
        let node = Element(odfName: "style:table-cell-properties", props)
        if let name = textStyles[node] { return name }
        let name = "Cell\(textStyles.count + 1)"
        textStyles[node] = name
        autoStyles.append(Element(odfName: "style:style", ["style:name": name, "style:family": "table-cell"], elements: [node]))
        return name
    }

    func cellProperties(_ style: CellStyle, background: String?) -> [SwiftOfficeCore.XMLElement] {
        var props: [String: String] = [:]
        var paragraph: [String: String] = [:]
        if let background { props["fo:background-color"] = "#" + background }
        if let alignment = style.alignment {
            if [.fill, .centerContinuous, .distributed].contains(alignment) { report?.formatting("Special cell alignment") }
            paragraph["fo:text-align"] = switch alignment {
            case .left, .fill: "start"
            case .right: "end"
            case .center, .centerContinuous: "center"
            case .justified, .distributed: "justify"
            }
        }
        if let vertical = style.verticalAlignment {
            if [.distributed, .justified].contains(vertical) { report?.formatting("Distributed or justified vertical alignment") }
            props["style:vertical-align"] = vertical == .center ? "middle" : vertical == .bottom ? "bottom" : "top"
        }
        if style.wrapsText { props["fo:wrap-option"] = "wrap" }
        if style.shrinksToFit { props["style:shrink-to-fit"] = "true" }
        if let rotation = style.textRotation {
            if rotation == 255 {
                props["style:direction"] = "ttb"
            } else {
                props["style:rotation-angle"] = String(rotation < 0 ? rotation + 360 : rotation)
            }
        }
        if let indent = style.indent { paragraph["fo:margin-left"] = ODFXML.formatPoints(Double(indent) * 9) }
        if let protection = style.protection {
            let locked = protection.isLocked
            props["style:cell-protect"] = protection.isHidden
                ? (locked ? "protected formula-hidden" : "formula-hidden") : (locked ? "protected" : "none")
        }
        if let borders = style.borders {
            if borders.diagonal != nil { report?.formatting("Diagonal cell borders") }
            for (side, edge) in [("top", borders.top), ("bottom", borders.bottom), ("left", borders.left), ("right", borders.right)] {
                guard let edge else { continue }
                let color = edge.color.flatMap { theme.resolveColor($0)?.hexDescription } ?? "#000000"
                props["fo:border-" + side] = edge.style == .none ? "none" : edge.style.odfBorder + " " + color
            }
        }
        var result: [Element] = []
        if !props.isEmpty { result.append(Element(odfName: "style:table-cell-properties", props)) }
        if !paragraph.isEmpty { result.append(Element(odfName: "style:paragraph-properties", paragraph)) }
        return result
    }
}

private extension CellBorderLineStyle {
    var odfBorder: String {
        switch self {
        case .none: "none"
        case .hair: "0.25pt solid"
        case .thin: "0.5pt solid"
        case .medium: "1pt solid"
        case .thick: "2.25pt solid"
        case .double: "1.5pt double"
        case .dotted: "0.5pt dotted"
        case .dashed: "0.5pt dashed"
        case .mediumDashed: "1pt dashed"
        case .dashDot: "0.5pt dash-dot"
        case .mediumDashDot, .slantDashDot: "1pt dash-dot"
        case .dashDotDot: "0.5pt dash-dot-dot"
        case .mediumDashDotDot: "1pt dash-dot-dot"
        }
    }
}

struct ODFProperties: Sendable {
    var values: [String: String] = [:]

    func applyRun(to text: inout WordRunFormat, inherited: WordRunFormat) {
        text.eastAsianFontName = values["font-name-asian"] ?? inherited.eastAsianFontName
        text.complexScriptFontName = values["font-name-complex"] ?? inherited.complexScriptFontName
        text.underlineStyle = values["text-underline-type"] == "double" ? .double : nil
        if values["text-underline-style"] == nil { text.underlineStyle = text.underlineStyle ?? inherited.underlineStyle }
        text.underlineColor = ODFXML.normalizeHexColor(values["text-underline-color"]).map(OfficeColor.hex) ?? inherited.underlineColor
        text.isStrikethrough = values["text-line-through-style"].map { $0 != "none" } ?? inherited.isStrikethrough
        text.isDoubleStrikethrough = values["text-line-through-type"].map { $0 == "double" } ?? inherited.isDoubleStrikethrough
        text.isSmallCaps = values["font-variant"].map { $0 == "small-caps" } ?? inherited.isSmallCaps
        text.isAllCaps = values["text-transform"].map { $0 == "uppercase" } ?? inherited.isAllCaps
        text.characterSpacing = ODFXML.parseLengthPoints(values["letter-spacing"]) ?? inherited.characterSpacing
        text.highlightColor = ODFXML.normalizeHexColor(values["background-color"]).map(OfficeColor.hex) ?? inherited.highlightColor
        text.verticalPosition = inherited.verticalPosition
        if let pos = values["text-position"]?.split(separator: " ").first {
            let offset = ODTParagraphFormat.percent(String(pos)) ?? 0
            text.verticalPosition = pos == "super" || offset > 0 ? .superscript : pos == "sub" || offset < 0 ? .subscript : .baseline
        }
    }

    func edge(_ side: String) -> CellBorderEdge? {
        guard let raw = values["border-" + side] ?? values["border"] else { return nil }
        let tokens = raw.split(separator: " ").map(String.init)
        let width = tokens.compactMap(ODFXML.parseLengthPoints).first ?? 0.5
        let style: CellBorderLineStyle = switch tokens.first(where: { !$0.hasPrefix("#") && ODFXML.parseLengthPoints($0) == nil }) {
        case "none": .none
        case "double": .double
        case "dotted": .dotted
        case "dashed": width >= 1 ? .mediumDashed : .dashed
        case "dash-dot": width >= 1 ? .mediumDashDot : .dashDot
        case "dash-dot-dot": width >= 1 ? .mediumDashDotDot : .dashDotDot
        default: width >= 2.25 ? .thick : width >= 1 ? .medium : width < 0.4 ? .hair : .thin
        }
        let color = tokens.compactMap(ODFXML.normalizeHexColor).first.map(OfficeColor.hex)
        return CellBorderEdge(style: style, color: color)
    }
}

extension ODFResolvedStyle {
    func apply(to cell: inout WordTableCell) {
        cell.backgroundColor = backgroundColor.map(OfficeColor.hex)
        if let vertical = extra.values["vertical-align"] {
            cell.verticalAlignment = vertical == "middle" ? .center : WordVerticalAlignment(rawValue: vertical)
        }
        let props = Element(odfName: "style:table-cell-properties", extra.values)
        let borders = WordBorders(top: props.border("top", over: nil), bottom: props.border("bottom", over: nil),
                                  left: props.border("left", over: nil), right: props.border("right", over: nil))
        if borders != WordBorders() { cell.borders = borders }
        if let alignment {
            for index in cell.blocks.indices {
                if case .paragraph(var p) = cell.blocks[index], p.alignment == nil {
                    p.alignment = alignment
                    cell.blocks[index] = .paragraph(p)
                }
            }
        }
    }

    var slideTextStyle: TextStyle {
        var run = WordRunFormat()
        extra.applyRun(to: &run, inherited: WordRunFormat())
        let position = extra.values["text-position"]?.split(separator: " ").first.map(String.init)
        let baseline: Double? = switch position {
        case "super": 30.0
        case "sub": -25.0
        default: ODTParagraphFormat.percent(position).map { $0 * 100 }
        }
        let fonts = FontSet(latin: fontName, eastAsian: run.eastAsianFontName, complexScript: run.complexScriptFontName)
        return TextStyle(fontSize: fontSize, isBold: isBold, isItalic: isItalic,
                         isUnderlined: explicitUnderline ?? (isUnderline ? true : nil),
                         isStrikethrough: run.isStrikethrough, color: fontColor.map(OfficeColor.hex), highlightColor: run.highlightColor,
                         fonts: fonts, characterSpacing: run.characterSpacing, baselineOffsetPercent: baseline)
    }

    var cellStyle: CellStyle {
        let props = extra.values
        var style = CellStyle(fontName: fontName, fontSize: fontSize, fontColor: fontColor.map(OfficeColor.hex),
                              backgroundColor: backgroundColor.map(OfficeColor.hex), isBold: isBold,
                              isItalic: isItalic, numberFormat: numberFormat)
        style.isUnderlined = isUnderline
        style.isStrikethrough = props["text-line-through-style"].map { $0 != "none" } ?? false
        style.wrapsText = props["wrap-option"] == "wrap"
        style.shrinksToFit = props["shrink-to-fit"] == "true"
        if let alignment { style.alignment = alignment == .justified ? .justified : CellStyle.Alignment(rawValue: alignment.rawValue) }
        if let vertical = props["vertical-align"] {
            style.verticalAlignment = vertical == "middle" ? .center : CellStyle.VerticalAlignment(rawValue: vertical)
        }
        if let indent = ODFXML.parseLengthPoints(props["margin-left"]), indent.isFinite {
            style.indent = Int(min(250, max(0, (indent / 9).rounded())))
        }
        if let raw = props["rotation-angle"], let angle = Int(raw.dropLast(raw.hasSuffix("deg") ? 3 : 0)),
           (-90...360).contains(angle) {
            style.textRotation = angle > 90 ? max(-90, angle - 360) : angle
        }
        if props["direction"] == "ttb" { style.textRotation = 255 }
        if let protection = props["cell-protect"] {
            style.protection = CellProtection(isLocked: protection.contains("protected") || protection == "hidden-and-protected",
                                              isHidden: protection.contains("hidden"))
        }
        let borders = CellBorders(top: extra.edge("top"), bottom: extra.edge("bottom"),
                                  left: extra.edge("left"), right: extra.edge("right"))
        if !borders.isEmpty { style.borders = borders }
        return style
    }
}
