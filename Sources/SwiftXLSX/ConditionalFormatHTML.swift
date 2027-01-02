import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// Conditional formats on the web page of a workbook. The page has no other styles of cells.

extension ConditionalLook {
    /// The look as CSS, without the icon and the number format. Empty if there is nothing to say.
    var css: String {
        var rules: [String] = []
        switch fill {
        case .solid(let color): rules.append("background-color:" + color.css)
        case .linearGradient(let stops, let angle):
            let colors = stops.map { "\($0.color.css) \(Self.percent($0.position))" }.joined(separator: ",")
            rules.append("background-image:linear-gradient(\(angle + 90)deg,\(colors))")
        case .radialGradient(let stops, _, _), .pathGradient(let stops, _, _, _):
            rules.append("background-image:radial-gradient(\(stops.map(\.color.css).joined(separator: ",")))")
        default: break
        }
        if let bar { rules.append("background-image:" + bar.css) }
        if let fontColor { rules.append("color:" + fontColor.css) }
        if let isBold { rules.append("font-weight:" + (isBold ? "bold" : "normal")) }
        if let isItalic { rules.append("font-style:" + (isItalic ? "italic" : "normal")) }
        let lines = (isUnderlined == true ? ["underline"] : []) + (isStrikethrough == true ? ["line-through"] : [])
        if !lines.isEmpty { rules.append("text-decoration:" + lines.joined(separator: " ")) }
        for (side, edge) in [("top", top), ("bottom", bottom), ("left", left), ("right", right)] {
            if let edge, edge.style != .none { rules.append("border-\(side):\(edge.css)") }
        }
        return rules.joined(separator: ";")
    }

    fileprivate static func percent(_ share: Double) -> String { "\((share * 10_000).rounded() / 100)%" }
}

extension CellBorderEdge {
    fileprivate var css: String {
        let line = switch style {
        case .none, .thin, .hair: "1px solid"
        case .dotted: "1px dotted"
        case .dashed, .dashDot, .dashDotDot: "1px dashed"
        case .medium: "2px solid"
        case .mediumDashed, .mediumDashDot, .mediumDashDotDot, .slantDashDot: "2px dashed"
        case .thick: "3px solid"
        case .double: "3px double"
        }
        return line + " " + (color ?? .black).css
    }
}

extension OfficeColor {
    fileprivate var css: String { "#" + (hexString ?? "000000") }
}

extension DataBar {
    fileprivate var css: String {
        let direction = style.runsFromRight == true ? "270deg" : "90deg"
        func layer(from start: String, to end: String, _ first: OfficeColor, _ last: OfficeColor) -> String {
            "linear-gradient(\(direction),transparent \(start),\(first.css) \(start),\(last.css) \(end),transparent \(end))"
        }
        var layers: [String] = []
        if let axis {
            let place = ConditionalLook.percent(axis)
            layers.append(layer(from: place, to: "calc(\(place) + 1px)", style.axisColor, style.axisColor))
        }
        if end > start {
            let color = isNegative ? style.negativeColor : style.color
            let faded = style.isGradient ? color.mixedWithWhite(DataBar.fading) : color
            let (first, last) = runsBackwards ? (faded, color) : (color, faded)
            layers.append(layer(from: ConditionalLook.percent(start), to: ConditionalLook.percent(end), first, last))
        }
        return layers.isEmpty ? "none" : layers.joined(separator: ",")
    }
}

extension Workbook {
    /// The rows of a table with the cells of a sheet. `icons` collects those that the rows refer to.
    func htmlRows(ofSheetAt index: Int, looks: [CellAddress: ConditionalLook], icons: inout Set<ConditionalIcon>) -> String {
        var sheet = sheets[index]
        for (address, look) in looks { sheet.cells[address] = look.applied(to: sheet.cells[address] ?? Cell()) }
        var result = ""
        var row = 0
        // Very large sheets are lists of addresses and values.
        let isGrid = sheet.hasTextGrid
        var nextMerges = isGrid ? sheet.mergedRanges.map(\.normalized).sorted { $0.start < $1.start }[...] : []
        var merges: [CellRange] = []
        sheet.forEachTextRow(epoch1904: uses1904DateSystem) { texts in
            row += 1
            result += "<tr>"
            merges.removeAll { $0.end.row < row }
            while let merge = nextMerges.first, merge.start.row <= row {
                merges.append(nextMerges.removeFirst())
                if merges.count > 1 { merges.sort { $0.start.column < $1.start.column } }
            }
            var passed = 0
            for (column, text) in texts.enumerated() {
                let address = isGrid ? CellAddress(uncheckedRow: row, column: column + 1)
                    : column == 1 ? try? CellAddress(texts[0]) : nil
                while passed < merges.count, merges[passed].end.column <= column { passed += 1 }
                var span = ""
                if passed < merges.count, let address, merges[passed].contains(address) {
                    let merge = merges[passed]
                    guard merge.start == address else { continue }
                    let columns = min(merge.end.column, texts.count) - column, rows = min(65_534, merge.rowCount)
                    span = (columns > 1 ? " colspan=\"\(columns)\"" : "") + (rows > 1 ? " rowspan=\"\(rows)\"" : "")
                }
                let look = address.flatMap { looks[$0] }
                let css = look?.css ?? ""
                result += css.isEmpty ? "<td\(span)>" : "<td\(span) style=\"\(css)\">"
                if let icon = look?.icon, icon.isKnown {
                    icons.insert(icon)
                    result += "<svg width=\"1em\" height=\"1em\"><use href=\"#\(icon.htmlID)\"/></svg> "
                }
                let escaped = Self.htmlEscape(text)
                let link = text.isEmpty ? nil : address.flatMap { sheet.cells[$0]?.webAddress }
                result += link.map { "<a href=\"\(Self.htmlEscape($0))\">\(escaped)</a>" } ?? escaped
                result += "</td>"
            }
            result += "</tr>"
        }
        return result
    }
}
