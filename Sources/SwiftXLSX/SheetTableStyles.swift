import Foundation
import SwiftOfficeCore

/// Parts of a table or pivot table that a style formats, named as in `BuiltInTableStyles`.
enum TableStyleRegion: String, Sendable {
    case wholeTable = "W", headerRow = "H", totalRow = "T", firstColumn = "F", lastColumn = "L"
    case firstRowStripe = "r", secondRowStripe = "R", firstColumnStripe = "c", secondColumnStripe = "C"
    case firstSubtotalRow = "s", secondSubtotalRow = "S", firstRowSubheading = "p", secondRowSubheading = "P"
    // Only custom styles of tables use the corners.
    case firstHeaderCell, lastHeaderCell, firstTotalCell, lastTotalCell
}

struct TableStyleFormat: Sendable {
    var isBold = false
    var isItalic = false
    var fontColor: OfficeColor?
    var fillColor: OfficeColor?
    var top: CellBorderEdge?
    var bottom: CellBorderEdge?
    var left: CellBorderEdge?
    var right: CellBorderEdge?
    /// Between the rows and between the columns of the part.
    var horizontal: CellBorderEdge?
    var vertical: CellBorderEdge?

    mutating func setEdge(_ edge: CellBorderEdge, side: Character) {
        switch side {
        case "t": top = edge
        case "b": bottom = edge
        case "l": left = edge
        case "r": right = edge
        case "h": horizontal = edge
        case "v": vertical = edge
        default: break
        }
    }
}

struct TableStyleDefinition: Sendable {
    var formats: [TableStyleRegion: TableStyleFormat] = [:]
    /// Rows or columns per stripe, where it is not one.
    var stripeSizes: [TableStyleRegion: Int] = [:]
}

/// The table styles a workbook can name: its own, and the built-in ones in the colours of its theme.
struct TableStyleSheet: Sendable {
    private var custom: [String: TableStyleDefinition] = [:]
    private let palette: [String]

    init(palette: [String]) { self.palette = palette }

    init(styles: SwiftOfficeCore.XMLElement?, dxfs: [CellStyle], palette: [String]) {
        self.palette = palette
        for node in styles?.firstChild(localName: "tableStyles")?.children(localName: "tableStyle") ?? [] {
            guard let name = node[attribute: "name"] else { continue }
            var definition = TableStyleDefinition()
            for element in node.children(localName: "tableStyleElement") {
                guard let type = element[attribute: "type"], let region = Self.regions[type] else { continue }
                if let size = element[attribute: "size"].flatMap(Int.init), (2...9).contains(size) {
                    definition.stripeSizes[region] = size
                }
                guard let id = element[attribute: "dxfId"].flatMap(Int.init), dxfs.indices.contains(id) else { continue }
                definition.formats[region] = Self.format(dxfs[id], palette: palette)
            }
            custom[name] = definition
        }
    }

    subscript(name name: String) -> TableStyleDefinition? {
        custom[name] ?? BuiltInTableStyles.style(named: name, palette: palette)
    }

    private static let regions: [String: TableStyleRegion] = [
        "wholeTable": .wholeTable, "headerRow": .headerRow, "totalRow": .totalRow,
        "firstColumn": .firstColumn, "lastColumn": .lastColumn,
        "firstRowStripe": .firstRowStripe, "secondRowStripe": .secondRowStripe,
        "firstColumnStripe": .firstColumnStripe, "secondColumnStripe": .secondColumnStripe,
        "firstSubtotalRow": .firstSubtotalRow, "secondSubtotalRow": .secondSubtotalRow,
        "firstRowSubheading": .firstRowSubheading, "secondRowSubheading": .secondRowSubheading,
        "firstHeaderCell": .firstHeaderCell, "lastHeaderCell": .lastHeaderCell,
        "firstTotalCell": .firstTotalCell, "lastTotalCell": .lastTotalCell
    ]

    private static func format(_ style: CellStyle, palette: [String]) -> TableStyleFormat {
        // `CellBorders` has no place for the lines inside a part.
        func inner(_ name: String) -> CellBorderEdge? {
            guard let node = style.sourceProvenance?.borderElement?.firstChild(localName: name),
                  let line = node[attribute: "style"].flatMap(CellBorderLineStyle.init(rawValue:)), line != .none else { return nil }
            return CellBorderEdge(
                style: line, color: SpreadsheetStyles.resolveColor(node.firstChild(localName: "color"), theme: palette)
            )
        }
        return TableStyleFormat(
            isBold: style.isBold, isItalic: style.isItalic, fontColor: style.fontColor, fillColor: style.backgroundColor,
            top: style.borders?.top, bottom: style.borders?.bottom, left: style.borders?.left, right: style.borders?.right,
            horizontal: inner("horizontal"), vertical: inner("vertical")
        )
    }
}

// MARK: - Styled areas of a sheet

/// A table or pivot table on the sheet, with what its style needs to know about its rows and columns.
struct TableStyleArea: Sendable {
    let range: CellRange
    let style: TableStyleDefinition
    var headerRows = 0
    /// Whether the header rows, which are no data in any case, get their format.
    var showsHeaderRows = true
    var hasTotalRow = false
    var showsFirstColumn = false
    var showsLastColumn = false
    var showsRowStripes = false
    var showsColumnStripes = false
    /// Subtotals and subheadings of a pivot table, by row of the sheet.
    var rowRegions: [Int: TableStyleRegion] = [:]

    /// What decides the format of all cells of a row or of a column alike.
    fileprivate struct Position: Hashable {
        var isFirst = false
        var isLast = false
        /// Header, total or data; header and total stay `nil` for columns.
        var region: TableStyleRegion?
        var isFirstOfPart = false
        var isLastOfPart = false
        /// The stripe, and whether the row or column is at its edges.
        var stripe: TableStyleRegion?
        var startsStripe = false
        var endsStripe = false
    }

    fileprivate func rowPosition(_ row: Int, hiddenRows: [Int]) -> Position {
        let firstData = range.start.row + headerRows
        let lastData = range.end.row - (hasTotalRow ? 1 : 0)
        var position = Position(isFirst: row == range.start.row, isLast: row == range.end.row)
        if row < firstData {
            position.region = .headerRow
            (position.isFirstOfPart, position.isLastOfPart) = (position.isFirst, row == firstData - 1)
        } else if row > lastData {
            position.region = .totalRow
        } else {
            position.region = rowRegions[row]
            (position.isFirstOfPart, position.isLastOfPart) = (row == firstData, row == lastData)
            if showsRowStripes {
                // Hidden rows do not count, so that a filtered table keeps its stripes.
                let hidden = hiddenRows.countBelow(row) - hiddenRows.countBelow(firstData)
                setStripe(of: &position, index: row - firstData - hidden, first: .firstRowStripe, second: .secondRowStripe)
            }
        }
        return position
    }

    fileprivate func columnPosition(_ column: Int) -> Position {
        var position = Position(isFirst: column == range.start.column, isLast: column == range.end.column)
        if showsColumnStripes {
            setStripe(
                of: &position, index: column - range.start.column, first: .firstColumnStripe, second: .secondColumnStripe
            )
        }
        return position
    }

    private func setStripe(of position: inout Position, index: Int, first: TableStyleRegion, second: TableStyleRegion) {
        let (firstSize, secondSize) = (style.stripeSizes[first] ?? 1, style.stripeSizes[second] ?? 1)
        let place = index % (firstSize + secondSize)
        position.stripe = place < firstSize ? first : second
        position.startsStripe = place == 0 || place == firstSize
        position.endsStripe = place == firstSize - 1 || place == firstSize + secondSize - 1
    }

    /// The formats of all parts that a cell belongs to; later parts win (ECMA-376-1 §18.8.83).
    fileprivate func format(row: Position, column: Position) -> CellStyle {
        var result = CellStyle()
        var borders = CellBorders()
        func apply(_ region: TableStyleRegion, top: Bool, bottom: Bool, left: Bool, right: Bool) {
            guard let format = style.formats[region] else { return }
            if format.isBold { result.isBold = true }
            if format.isItalic { result.isItalic = true }
            if let color = format.fontColor { result.fontColor = color }
            if let color = format.fillColor { result.backgroundColor = color }
            borders.top = (top ? format.top : format.horizontal) ?? borders.top
            borders.bottom = (bottom ? format.bottom : format.horizontal) ?? borders.bottom
            borders.left = (left ? format.left : format.vertical) ?? borders.left
            borders.right = (right ? format.right : format.vertical) ?? borders.right
        }
        apply(.wholeTable, top: row.isFirst, bottom: row.isLast, left: column.isFirst, right: column.isLast)
        if row.region != .headerRow, row.region != .totalRow {
            if let stripe = column.stripe {
                apply(
                    stripe, top: row.isFirstOfPart, bottom: row.isLastOfPart,
                    left: column.startsStripe, right: column.endsStripe
                )
            }
            if let stripe = row.stripe {
                apply(stripe, top: row.startsStripe, bottom: row.endsStripe, left: column.isFirst, right: column.isLast)
            }
            if showsFirstColumn, column.isFirst {
                apply(.firstColumn, top: row.isFirstOfPart, bottom: row.isLastOfPart, left: true, right: true)
            }
            if showsLastColumn, column.isLast {
                apply(.lastColumn, top: row.isFirstOfPart, bottom: row.isLastOfPart, left: true, right: true)
            }
        }
        if let region = row.region, region != .headerRow || showsHeaderRows {
            let isHeader = region == .headerRow
            apply(
                region, top: !isHeader || row.isFirstOfPart, bottom: !isHeader || row.isLastOfPart,
                left: column.isFirst, right: column.isLast
            )
            // Corners belong to the first and last column as much as to their row.
            if isHeader || region == .totalRow {
                func corner(_ part: TableStyleRegion) {
                    apply(part, top: !isHeader || row.isFirstOfPart, bottom: !isHeader || row.isLastOfPart, left: true, right: true)
                }
                if showsFirstColumn, column.isFirst { corner(isHeader ? .firstHeaderCell : .firstTotalCell) }
                if showsLastColumn, column.isLast { corner(isHeader ? .lastHeaderCell : .lastTotalCell) }
            }
        }
        if !borders.isEmpty { result.borders = borders }
        return result
    }
}

private extension [Int] {
    /// How many elements of this ascending array are smaller than `value`.
    func countBelow(_ value: Int) -> Int {
        var (low, high) = (0, count)
        while low < high {
            let middle = (low + high) / 2
            if self[middle] < value { low = middle + 1 } else { high = middle }
        }
        return low
    }
}

/// Finds the table format of cells visited in reading order.
struct TableStyleCursor {
    private struct Key: Hashable {
        let area: Int
        let row: TableStyleArea.Position
        let column: TableStyleArea.Position
    }

    private let areas: [TableStyleArea]
    private let hiddenRows: [Int]
    private var next = 0
    private var row = 0
    /// Areas that cover the current row, from left to right.
    private var active: [(area: Int, position: TableStyleArea.Position)] = []
    /// Cells with the same place in their stripes share one style.
    private var formats: [Key: CellStyle] = [:]

    init(_ areas: [TableStyleArea], hiddenRows: Set<Int>) {
        self.areas = areas.sorted { $0.range.start < $1.range.start }
        self.hiddenRows = areas.isEmpty ? [] : hiddenRows.sorted()
    }

    mutating func format(at address: CellAddress) -> CellStyle? {
        if address.row != row {
            row = address.row
            active.removeAll { areas[$0.area].range.end.row < row }
            let count = active.count
            while next < areas.count, areas[next].range.start.row <= row {
                if areas[next].range.end.row >= row { active.append((next, .init())) }
                next += 1
            }
            if active.count > count { active.sort { areas[$0.area].range.start.column < areas[$1.area].range.start.column } }
            for index in active.indices {
                active[index].position = areas[active[index].area].rowPosition(row, hiddenRows: hiddenRows)
            }
        }
        // Tables cannot overlap, so only the last one that starts before the cell can contain it.
        var (low, high) = (0, active.count)
        while low < high {
            let middle = (low + high) / 2
            if areas[active[middle].area].range.start.column <= address.column { low = middle + 1 } else { high = middle }
        }
        guard low > 0, areas[active[low - 1].area].range.end.column >= address.column else { return nil }
        let (index, position) = active[low - 1]
        let key = Key(area: index, row: position, column: areas[index].columnPosition(address.column))
        if let known = formats[key] { return known }
        let format = areas[index].format(row: key.row, column: key.column)
        formats[key] = format
        return format
    }
}

extension CellStyle {
    /// This style over the one of a table: whatever the cell sets itself wins.
    func over(table: CellStyle, normalFontColor: OfficeColor?) -> CellStyle {
        var merged = self
        if merged.backgroundColor == nil, !hasPatternFill { merged.backgroundColor = table.backgroundColor }
        if table.isBold { merged.isBold = true }
        if table.isItalic { merged.isItalic = true }
        // Cells always name a colour; the one of the Normal style means that they have none of their own.
        if let color = table.fontColor, fontColor == nil || fontColor == normalFontColor { merged.fontColor = color }
        if let lines = table.borders {
            var borders = merged.borders ?? CellBorders()
            borders.top = borders.top ?? lines.top
            borders.bottom = borders.bottom ?? lines.bottom
            borders.left = borders.left ?? lines.left
            borders.right = borders.right ?? lines.right
            merged.borders = borders
        }
        return merged
    }
}
