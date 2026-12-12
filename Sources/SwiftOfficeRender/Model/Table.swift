import SwiftOfficeCore
import Foundation

public struct CellBorders: Sendable, Hashable, Codable {
    public var top: StrokeStyle?
    public var leading: StrokeStyle?
    public var bottom: StrokeStyle?
    public var trailing: StrokeStyle?

    public init(
        top: StrokeStyle? = nil,
        leading: StrokeStyle? = nil,
        bottom: StrokeStyle? = nil,
        trailing: StrokeStyle? = nil
    ) {
        self.top = top
        self.leading = leading
        self.bottom = bottom
        self.trailing = trailing
    }

    public static let none = CellBorders()

    public static func all(_ stroke: StrokeStyle) -> CellBorders {
        CellBorders(top: stroke, leading: stroke, bottom: stroke, trailing: stroke)
    }
}

public struct TableCell: Sendable, Hashable, Codable, ExpressibleByStringLiteral {
    public var text: TextBody
    public var fill: FillStyle?
    public var borders: CellBorders
    public var insets: SlideInsets
    public var verticalAnchor: VerticalTextAnchor
    public var columnSpan: Int
    public var rowSpan: Int

    public init(
        text: TextBody,
        fill: FillStyle? = nil,
        borders: CellBorders = .none,
        insets: SlideInsets = .defaultText,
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
        alignment: TextAlignment? = nil,
        fill: FillStyle? = nil,
        borders: CellBorders = .none,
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

    public init(stringLiteral value: String) {
        self.init(value)
    }
}

public struct TableRow: Sendable, Hashable, Codable {
    public var cells: [TableCell]
    public var height: Length

    public init(cells: [TableCell], height: Length = .inches(0.4)) {
        self.cells = cells
        self.height = max(.pt(8), height)
    }
}

public struct SlideTable: Sendable, Hashable, Codable {
    /// Standard Office Medium Style 2 - Accent 1 table style GUID.
    public static let defaultStyleGUID = "{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}"

    public var columnWidths: [Length]
    public var rows: [TableRow]
    public var hasHeaderRow: Bool
    public var hasBandedRows: Bool
    public var hasBandedColumns: Bool
    public var styleGUID: String?
    /// Explicit fallback fills/borders emitted on cells so Keynote, LibreOffice, and QuickLook render styled tables identically to PowerPoint.
    public var headerFill: SlideColor?
    public var headerTextColor: SlideColor?
    public var bandedRowFill: SlideColor?
    public var gridBorder: StrokeStyle?

    public init(
        columnWidths: [Length],
        rows: [TableRow],
        hasHeaderRow: Bool = true,
        hasBandedRows: Bool = true,
        hasBandedColumns: Bool = false,
        styleGUID: String? = SlideTable.defaultStyleGUID,
        headerFill: SlideColor? = .scheme(.accent1),
        headerTextColor: SlideColor? = .white,
        bandedRowFill: SlideColor? = .hex("F1F5F9"),
        gridBorder: StrokeStyle? = StrokeStyle(width: .pt(0.75), color: .hex("CBD5E1"))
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
    }

    public init(
        headers: [String],
        rows: [[String]],
        totalWidth: Length = .inches(10),
        rowHeight: Length = .inches(0.42),
        headerFill: SlideColor? = .scheme(.accent1),
        headerTextColor: SlideColor? = .white,
        bandedRowFill: SlideColor? = .hex("F1F5F9")
    ) {
        let colCount = max(headers.count, rows.map(\.count).max() ?? 1)
        let widths = Self.distributeWidth(totalWidth, across: colCount)
        var builtRows: [TableRow] = []
        if !headers.isEmpty {
            let headerCells = (0..<colCount).map { idx -> TableCell in
                let text = idx < headers.count ? headers[idx] : ""
                return TableCell(
                    text,
                    style: TextStyle(fontSize: 14, isBold: true, color: headerTextColor)
                )
            }
            builtRows.append(TableRow(cells: headerCells, height: rowHeight))
        }
        for row in rows {
            let cells = (0..<colCount).map { idx -> TableCell in
                let text = idx < row.count ? row[idx] : ""
                return TableCell(text, style: TextStyle(fontSize: 13, color: .scheme(.tx1)))
            }
            builtRows.append(TableRow(cells: cells, height: rowHeight))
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

    /// Divides `total` across `columns` columns, placing any EMU division remainder in the final column.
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
