import SwiftOfficeCore
import Foundation

/// Borders of one cell in a slide table. A `nil` side uses `SlideTable.gridBorder`.
public struct SlideTableCellBorders: Sendable, Hashable, Codable {
    public var top: OfficeStrokeStyle?
    public var leading: OfficeStrokeStyle?
    public var bottom: OfficeStrokeStyle?
    public var trailing: OfficeStrokeStyle?

    public init(
        top: OfficeStrokeStyle? = nil,
        leading: OfficeStrokeStyle? = nil,
        bottom: OfficeStrokeStyle? = nil,
        trailing: OfficeStrokeStyle? = nil
    ) {
        self.top = top
        self.leading = leading
        self.bottom = bottom
        self.trailing = trailing
    }

    public static let none = SlideTableCellBorders()

    public static func all(_ stroke: OfficeStrokeStyle) -> SlideTableCellBorders {
        SlideTableCellBorders(top: stroke, leading: stroke, bottom: stroke, trailing: stroke)
    }
}

/// One cell of a slide table.
public struct SlideTableCell: Sendable, Hashable, Codable, ExpressibleByStringLiteral {
    public var text: TextBody
    /// `nil` takes the color of the header row or of the row bands.
    public var fill: OfficeFillStyle?
    public var borders: SlideTableCellBorders
    public var insets: OfficeInsets
    /// Where the text stands in the cell. The anchor inside `text` is not used.
    public var verticalAnchor: VerticalTextAnchor
    /// Number of columns that the cell covers. Leave out the cells that it covers.
    public var columnSpan: Int
    /// Number of rows that the cell covers. The rows below have no entry for the covered place.
    public var rowSpan: Int

    public init(
        text: TextBody,
        fill: OfficeFillStyle? = nil,
        borders: SlideTableCellBorders = .none,
        insets: OfficeInsets = .defaultText,
        verticalAnchor: VerticalTextAnchor = .middle,
        columnSpan: Int = 1,
        rowSpan: Int = 1
    ) {
        self.text = text
        self.fill = fill
        self.borders = borders
        self.insets = insets
        self.verticalAnchor = verticalAnchor
        self.columnSpan = max(1, columnSpan)
        self.rowSpan = max(1, rowSpan)
    }

    public init(
        _ plainText: String,
        style: TextStyle = TextStyle(fontSize: 14),
        alignment: OfficeTextAlignment? = nil,
        fill: OfficeFillStyle? = nil,
        borders: SlideTableCellBorders = .none,
        verticalAnchor: VerticalTextAnchor = .middle,
        columnSpan: Int = 1,
        rowSpan: Int = 1
    ) {
        let body = TextBody(
            plainText,
            style: style,
            alignment: alignment,
            verticalAnchor: verticalAnchor
        )
        self.init(
            text: body,
            fill: fill,
            borders: borders,
            verticalAnchor: verticalAnchor,
            columnSpan: columnSpan,
            rowSpan: rowSpan
        )
    }

    /// A cell with this text in 14 points.
    public init(stringLiteral value: String) {
        self.init(value)
    }
}

/// One row of a slide table.
public struct SlideTableRow: Sendable, Hashable, Codable {
    public var cells: [SlideTableCell]
    /// Smallest height. Office makes the row higher when the text needs it. The initializer uses at least 8 points.
    public var height: Length

    public init(cells: [SlideTableCell], height: Length = .inches(0.4)) {
        self.cells = cells
        self.height = max(.pt(8), height)
    }
}

/// A table on a slide. Place it with a `SlideTableElement`, or put it directly into a slide layout.
public struct SlideTable: Sendable, Hashable, Codable {
    /// Identifier of the table style Medium Style 2 - Accent 1.
    public static let defaultStyleGUID = "{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}"

    /// One width for each column. Missing ones repeat the last width.
    public var columnWidths: [Length]
    public var rows: [SlideTableRow]
    public var hasHeaderRow: Bool
    /// Gives every second row the color `bandedRowFill`.
    public var hasBandedRows: Bool
    /// Asks the table style for colored columns. No color is written into the cells.
    public var hasBandedColumns: Bool
    /// Identifier of a PowerPoint table style in braces, or `nil` for none.
    public var styleGUID: String?
    /// Background of the first row when `hasHeaderRow` is set. Written into the cells, so that every application shows
    /// it.
    public var headerFill: OfficeColor?
    /// For header text that has no color of its own.
    public var headerTextColor: OfficeColor?
    /// Background of every second row when `hasBandedRows` is set.
    public var bandedRowFill: OfficeColor?
    /// Line for all cell sides without a border of their own. `nil` leaves the lines to the table style.
    public var gridBorder: OfficeStrokeStyle?
    package var customStylePalette: ResolvedTableStylePalette?

    private enum CodingKeys: String, CodingKey {
        case columnWidths
        case rows
        case hasHeaderRow
        case hasBandedRows
        case hasBandedColumns
        case styleGUID
        case headerFill
        case headerTextColor
        case bandedRowFill
        case gridBorder
    }

    public init(
        columnWidths: [Length],
        rows: [SlideTableRow],
        hasHeaderRow: Bool = true,
        hasBandedRows: Bool = true,
        hasBandedColumns: Bool = false,
        styleGUID: String? = SlideTable.defaultStyleGUID,
        headerFill: OfficeColor? = .scheme(.accent1),
        headerTextColor: OfficeColor? = .white,
        bandedRowFill: OfficeColor? = .hex("F1F5F9"),
        gridBorder: OfficeStrokeStyle? = OfficeStrokeStyle(width: .pt(0.75), color: .hex("CBD5E1"))
    ) {
        self.columnWidths = columnWidths
        self.rows = rows
        self.hasHeaderRow = hasHeaderRow
        self.hasBandedRows = hasBandedRows
        self.hasBandedColumns = hasBandedColumns
        self.styleGUID = styleGUID
        self.headerFill = headerFill
        self.headerTextColor = headerTextColor
        self.bandedRowFill = bandedRowFill
        self.gridBorder = gridBorder
        self.customStylePalette = nil
    }

    public static func == (lhs: SlideTable, rhs: SlideTable) -> Bool {
        lhs.columnWidths == rhs.columnWidths
            && lhs.rows == rhs.rows
            && lhs.hasHeaderRow == rhs.hasHeaderRow
            && lhs.hasBandedRows == rhs.hasBandedRows
            && lhs.hasBandedColumns == rhs.hasBandedColumns
            && lhs.styleGUID == rhs.styleGUID
            && lhs.headerFill == rhs.headerFill
            && lhs.headerTextColor == rhs.headerTextColor
            && lhs.bandedRowFill == rhs.bandedRowFill
            && lhs.gridBorder == rhs.gridBorder
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(columnWidths)
        hasher.combine(rows)
        hasher.combine(hasHeaderRow)
        hasher.combine(hasBandedRows)
        hasher.combine(hasBandedColumns)
        hasher.combine(styleGUID)
        hasher.combine(headerFill)
        hasher.combine(headerTextColor)
        hasher.combine(bandedRowFill)
        hasher.combine(gridBorder)
    }

    /// A table from plain text. Short rows are filled with empty cells, and all columns get the same width. Pass no
    /// `headers` for a table without a header row.
    public init(
        headers: [String],
        rows: [[String]],
        totalWidth: Length = .inches(10),
        rowHeight: Length = .inches(0.42),
        headerFill: OfficeColor? = .scheme(.accent1),
        headerTextColor: OfficeColor? = .white,
        bandedRowFill: OfficeColor? = .hex("F1F5F9")
    ) {
        let colCount = max(headers.count, rows.map(\.count).max() ?? 1)
        let widths = Self.distributeWidth(totalWidth, across: colCount)
        var builtRows: [SlideTableRow] = []
        if !headers.isEmpty {
            let headerCells = (0..<colCount).map { idx -> SlideTableCell in
                let text = idx < headers.count ? headers[idx] : ""
                return SlideTableCell(
                    text,
                    style: TextStyle(fontSize: 14, isBold: true, color: headerTextColor)
                )
            }
            builtRows.append(SlideTableRow(cells: headerCells, height: rowHeight))
        }
        for row in rows {
            let cells = (0..<colCount).map { idx -> SlideTableCell in
                let text = idx < row.count ? row[idx] : ""
                return SlideTableCell(text, style: TextStyle(fontSize: 13, color: .scheme(.text1)))
            }
            builtRows.append(SlideTableRow(cells: cells, height: rowHeight))
        }
        self.init(
            columnWidths: widths,
            rows: builtRows,
            hasHeaderRow: !headers.isEmpty,
            hasBandedRows: true,
            headerFill: headerFill,
            headerTextColor: headerTextColor,
            bandedRowFill: bandedRowFill
        )
    }

    /// Equal column widths. The last column takes what is left after rounding.
    public static func distributeWidth(_ total: Length, across columns: Int) -> [Length] {
        guard columns > 0 else { return [] }
        let base = total.emu / Int64(columns)
        let remainder = total.emu - base * Int64(columns)
        var widths = Array(repeating: Length(emu: base), count: columns)
        widths[columns - 1] = Length(emu: base + remainder)
        return widths
    }

    public var totalHeight: Length {
        rows.reduce(.zero) { $0 + $1.height }
    }

    public var totalWidth: Length {
        columnWidths.reduce(.zero) { $0 + $1 }
    }
}

extension SlideTable {
    /// The table with rows and columns that fill `size`; a length of zero keeps what is there. A file has the size of the frame
    /// and of every row, and applications that see two different sizes disagree on which one counts.
    func fitted(to size: OfficeSize) -> SlideTable {
        rescalingColumns(to: size.width).rescalingRows(to: size.height)
    }

    private func rescalingColumns(to targetWidth: Length) -> SlideTable {
        guard targetWidth > .zero, !columnWidths.isEmpty else { return self }
        let currentTotal = totalWidth
        guard currentTotal != targetWidth else { return self }
        var updated = self
        if currentTotal <= .zero {
            updated.columnWidths = Self.distributeWidth(targetWidth, across: columnWidths.count)
            return updated
        }

        let count = columnWidths.count
        var scaled: [Length] = []
        scaled.reserveCapacity(count)
        var runningSum: Int64 = 0
        for idx in 0..<count {
            if idx == count - 1 {
                scaled.append(Length(emu: max(0, targetWidth.emu - runningSum)))
            } else {
                let ratio = Double(columnWidths[idx].emu) / Double(currentTotal.emu)
                let w = (targetWidth * ratio).emu
                scaled.append(Length(emu: max(0, w)))
                runningSum += max(0, w)
            }
        }
        updated.columnWidths = scaled
        return updated
    }

    private func rescalingRows(to targetHeight: Length) -> SlideTable {
        let total = totalHeight
        guard targetHeight > .zero, total > .zero, total != targetHeight else { return self }
        var updated = self
        var end = Length.zero, previous = Length.zero
        for index in rows.indices {
            end += rows[index].height
            let share = Double(end.emu) / Double(total.emu)
            let scaled = targetHeight * share
            updated.rows[index].height = max(.zero, scaled - previous)
            previous = scaled
        }
        return updated
    }
}

// MARK: - Shared 2D Merged-Cell Occupancy Grid

package struct ResolvedTableGrid: Sendable {
    package enum Slot: Sendable {
        case empty
        case origin(SlideTableCell, colSpan: Int, rowSpan: Int)
        case continuation(hMerge: Bool, vMerge: Bool, originCell: SlideTableCell)
    }

    package let rowCount: Int
    package let colCount: Int
    package let slots: [[Slot]]

    /// Without the grid itself, which one wide cell can make much larger than its file.
    package static func columnCount(of table: SlideTable, maxColumns: Int = 256) -> Int {
        let widestRow = table.rows.reduce(0) { best, row in
            let sum = row.cells.reduce(0) { acc, cell in
                min(maxColumns + 1, acc + max(1, min(cell.columnSpan, maxColumns + 1)))
            }
            return max(best, sum)
        }
        return min(maxColumns, max(table.columnWidths.count, widestRow))
    }

    package init(table: SlideTable, maxColumns: Int = 256) {
        let rowCount = table.rows.count
        let colCount = Self.columnCount(of: table, maxColumns: maxColumns)
        self.rowCount = rowCount
        self.colCount = colCount

        guard rowCount > 0, colCount > 0 else {
            self.slots = []
            return
        }

        var grid = Array(
            repeating: Array(repeating: Slot.empty, count: colCount),
            count: rowCount
        )

        for r in 0..<rowCount {
            let inputCells = table.rows[r].cells
            var cursor = 0
            for c in 0..<colCount {
                switch grid[r][c] {
                case .continuation:
                    let remainingEmpty = grid[r][c..<colCount].reduce(0) { acc, slot in
                        if case .empty = slot { return acc + 1 }
                        return acc
                    }
                    if cursor < inputCells.count,
                       (inputCells.count - cursor) > remainingEmpty,
                       inputCells[cursor].text.plainText.isEmpty,
                       inputCells[cursor].columnSpan <= 1,
                       inputCells[cursor].rowSpan <= 1 {
                        cursor += 1
                    }

                case .origin:
                    break

                case .empty:
                    let cell = cursor < inputCells.count ? inputCells[cursor] : SlideTableCell("")
                    cursor += 1

                    var maxAllowedColSpan = 1
                    while maxAllowedColSpan < cell.columnSpan, (c + maxAllowedColSpan) < colCount {
                        if case .empty = grid[r][c + maxAllowedColSpan] {
                            maxAllowedColSpan += 1
                        } else {
                            break
                        }
                    }
                    let cSpan = min(max(1, cell.columnSpan), maxAllowedColSpan)

                    var maxAllowedRowSpan = 1
                    while maxAllowedRowSpan < cell.rowSpan, (r + maxAllowedRowSpan) < rowCount {
                        let rowClear = (c..<(c + cSpan)).allSatisfy { colIdx in
                            if case .empty = grid[r + maxAllowedRowSpan][colIdx] { return true }
                            return false
                        }
                        if rowClear {
                            maxAllowedRowSpan += 1
                        } else {
                            break
                        }
                    }
                    let rSpan = min(max(1, cell.rowSpan), maxAllowedRowSpan)

                    grid[r][c] = .origin(cell, colSpan: cSpan, rowSpan: rSpan)
                    for dr in 0..<rSpan {
                        for dc in 0..<cSpan where !(dr == 0 && dc == 0) {
                            grid[r + dr][c + dc] = .continuation(
                                hMerge: dc > 0,
                                vMerge: dr > 0,
                                originCell: cell
                            )
                        }
                    }

                    if cSpan > 1 {
                        let remainingEmptyAfter = ((c + 1)..<colCount).reduce(0) { acc, colIdx in
                            if case .empty = grid[r][colIdx] { return acc + 1 }
                            return acc
                        }
                        while cursor < inputCells.count,
                              (inputCells.count - cursor) > remainingEmptyAfter,
                              inputCells[cursor].text.plainText.isEmpty,
                              inputCells[cursor].columnSpan <= 1,
                              inputCells[cursor].rowSpan <= 1 {
                            cursor += 1
                        }
                    }
                }
            }
        }

        self.slots = grid
    }
}

// MARK: - Built-In ECMA-376 PowerPoint Table Style Palette

package struct ResolvedTableStylePalette: Sendable, Hashable {
    package var wholeFill: OfficeColor?
    package var headerFill: OfficeColor?
    package var headerTextColor: OfficeColor?
    package var bandedFill: OfficeColor?
    package var gridBorder: OfficeStrokeStyle?

    package init(
        wholeFill: OfficeColor? = nil,
        headerFill: OfficeColor? = nil,
        headerTextColor: OfficeColor? = nil,
        bandedFill: OfficeColor? = nil,
        gridBorder: OfficeStrokeStyle? = nil
    ) {
        self.wholeFill = wholeFill
        self.headerFill = headerFill
        self.headerTextColor = headerTextColor
        self.bandedFill = bandedFill
        self.gridBorder = gridBorder
    }
}

package enum BuiltInTableStyles {
    private static let light1Accents: [String: SchemeColor] = [
        "{9D7B26C5-4107-4FEC-AEDC-1716B250A1EF}": .text1,
        "{3B4B98B0-60AC-42C2-AFA5-B58CD77FA1E5}": .accent1,
        "{0E3FDE45-AF77-4B5C-9715-49D594BDF05E}": .accent2,
        "{C083E6E3-FA7D-4D7B-A595-EF9FB25AFEA8}": .accent3,
        "{D2DE66D5-997A-4646-A377-4702673A728D}": .accent4,
        "{DCFD1FE4-F1D1-4848-96D2-4256982E5700}": .accent5,
        "{F2DE229C-5214-4C9D-81FB-1AA3E6D10A72}": .accent6
    ]

    private static let light2Accents: [String: SchemeColor] = [
        "{793D81CF-94F2-401A-BA57-92F5A7B2D0C5}": .text1,
        "{69012ECD-51FC-41F1-AA8D-1B2483CD663E}": .accent1,
        "{72833802-FEF1-4C79-8D5D-14CF1EAF98D9}": .accent2,
        "{F2BA0B09-DBA8-4451-8B27-FBCA2256E22F}": .accent3,
        "{ECCF4574-0A88-4FAF-B45B-EA3AB2A5DC37}": .accent4,
        "{68D230F3-CF80-4859-8CE7-A43EE81993B5}": .accent5,
        "{E8034E78-7F5D-4C2E-B375-FC64B27BC090}": .accent6
    ]

    private static let medium2Accents: [String: SchemeColor] = [
        "{D7AC3CCA-C797-4891-BE02-D94E43425B78}": .dark1,
        "{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}": .accent1,
        "{21E4AEA4-8DFA-4A89-87EB-49C32662AFE0}": .accent2,
        "{F5AB1C69-6EDB-4FF4-983F-18BD219EF322}": .accent3,
        "{00A15C55-8517-42AA-B614-E9B94910E393}": .accent4,
        "{7DF18680-E054-41AD-8BC1-D1AEF772440D}": .accent5,
        "{93296810-A885-4BE3-A3E7-6D9298E33216}": .accent6
    ]

    private static let medium1Accents: [String: SchemeColor] = [
        "{7E9639D4-E3E2-4D34-9284-5A2195B3D0D7}": .dark1,
        "{BC89EF96-8CEA-46FF-86C4-4CE0E7609802}": .accent1,
        "{5DA37D80-6434-44D0-A028-1B22A696006F}": .accent2,
        "{8799B23B-EC83-4686-B30A-512413B5E67A}": .accent3,
        "{ED083AE6-46FA-4A59-8FB0-9F97EB10719F}": .accent4,
        "{BDBED569-4797-4DF1-A0F4-6AAB3CD982D8}": .accent5,
        "{E8B1032C-EA38-4F05-BA0D-38AFFFC7BED3}": .accent6
    ]

    private static let dark1Accents: [String: SchemeColor] = [
        "{E8034E78-7F5D-4C2E-B375-FC64B27BC091}": .dark1,
        "{125E5076-3810-47DD-B79F-674D7AD40C01}": .accent1,
        "{37CE84F3-28C3-443E-9E96-99CF82512B78}": .accent2,
        "{D03447BB-5D67-496B-8E87-E561075AD55C}": .accent3,
        "{E929F9F4-4A8F-4326-A1B4-22849713DDAB}": .accent4,
        "{8FD4443E-F989-4FC4-A0C8-D5A2AF1F390B}": .accent5,
        "{AF606853-7671-496A-8E4F-DF71F8EC918B}": .accent6
    ]

    /// Resolves standard Microsoft PowerPoint built-in `tableStyleId` GUIDs into concrete scheme colors.
    package static func lookup(_ rawGUID: String?) -> ResolvedTableStylePalette? {
        guard let key = rawGUID?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              !key.isEmpty else {
            return nil
        }

        if key == "{2D5ABB26-0587-4C30-8999-92F81FD0307C}" {
            return ResolvedTableStylePalette()
        }
        if key == "{5940675A-B579-460E-94D1-54222C63F5DA}" {
            return ResolvedTableStylePalette(
                headerFill: .noneColorPlaceholder,
                headerTextColor: .scheme(.text1),
                gridBorder: OfficeStrokeStyle(width: .pt(1), color: .scheme(.text1))
            )
        }
        if let acc = light1Accents[key] {
            return ResolvedTableStylePalette(
                headerFill: .noneColorPlaceholder,
                headerTextColor: .scheme(acc),
                bandedFill: .scheme(acc).withOpacity(14),
                gridBorder: OfficeStrokeStyle(width: .pt(0.75), color: .scheme(acc).withOpacity(40))
            )
        }
        if let acc = light2Accents[key] {
            return ResolvedTableStylePalette(
                headerFill: .scheme(acc),
                headerTextColor: .scheme(.light1),
                bandedFill: .scheme(.background1),
                gridBorder: OfficeStrokeStyle(width: .pt(0.75), color: .scheme(acc).withOpacity(45))
            )
        }
        if let acc = medium2Accents[key] {
            return ResolvedTableStylePalette(
                wholeFill: .scheme(acc).tinted(20),
                headerFill: .scheme(acc),
                headerTextColor: .white,
                bandedFill: .scheme(acc).tinted(40),
                gridBorder: OfficeStrokeStyle(width: .pt(1), color: .white)
            )
        }
        if let acc = medium1Accents[key] {
            return ResolvedTableStylePalette(
                headerFill: .scheme(acc),
                headerTextColor: .white,
                bandedFill: .scheme(acc).tinted(20),
                gridBorder: OfficeStrokeStyle(width: .pt(0.75), color: .scheme(acc))
            )
        }
        if let acc = dark1Accents[key] {
            return ResolvedTableStylePalette(
                wholeFill: .scheme(acc).shaded(35),
                headerFill: .scheme(.dark1),
                headerTextColor: .white,
                bandedFill: .scheme(acc).shaded(55),
                gridBorder: OfficeStrokeStyle(width: .pt(0.75), color: .white.withOpacity(30))
            )
        }
        return nil
    }
}

extension OfficeColor {
    /// Sentinel transparent marker used by table style lookup when a built-in style explicitly suppresses header fill.
    package static let noneColorPlaceholder = OfficeColor.rgb(0, 0, 0).withOpacity(0)
}
