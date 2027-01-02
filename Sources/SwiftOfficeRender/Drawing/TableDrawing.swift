import SwiftOfficeCore
import Foundation

extension VisualElements {
    private static let maxTableColumns = 256

    // MARK: - Table Charts

    private struct TableLayerElements {
        var fills: [PageElement] = []
        var fallbackBorders: [PageElement] = []
        var explicitBorders: [PageElement] = []
        var texts: [PageElement] = []

        var flattened: [PageElement] {
            fills + fallbackBorders + explicitBorders + texts
        }
    }

    private struct TableRenderContext {
        let table: SlideTable
        let builtInStyle: ResolvedTableStylePalette?
        let effectiveGridBorder: OfficeStrokeStyle?
        let colEdges: [Length]
        let rowEdges: [Length]
        let theme: Theme
    }

    static func expandTable(_ tableElement: SlideTableElement, theme: Theme, remaining: inout Int) throws -> [PageElement] {
        let table = tableElement.table
        let rowCount = table.rows.count
        let colCount = ResolvedTableGrid.columnCount(of: table, maxColumns: maxTableColumns + 1)
        guard rowCount > 0 else { return [] }
        guard tableElement.frame.width >= .zero, tableElement.frame.height >= .zero else { return [] }
        guard colCount <= maxTableColumns, colCount <= remaining / rowCount else {
            throw OfficeError.sceneTooComplex
        }
        remaining -= colCount * rowCount
        guard colCount > 0 else { return [] }
        let grid = ResolvedTableGrid(table: table, maxColumns: maxTableColumns + 1)

        let builtInStyle = table.customStylePalette ?? BuiltInTableStyles.lookup(table.styleGUID)
        guard let (colEdges, rowEdges) = resolveTableGridGeometry(
            tableElement: tableElement, table: table, rowCount: rowCount, colCount: colCount
        ) else {
            return []
        }

        let context = TableRenderContext(
            table: table,
            builtInStyle: builtInStyle,
            effectiveGridBorder: resolveEffectiveGridBorder(table: table, builtInStyle: builtInStyle, theme: theme),
            colEdges: colEdges,
            rowEdges: rowEdges,
            theme: theme
        )

        var layers = TableLayerElements()
        for r in 0..<rowCount {
            for c in 0..<colCount {
                appendExpandedTableCell(slot: grid.slots[r][c], row: r, col: c, context: context, into: &layers)
            }
        }
        return layers.flattened
    }

    private static func appendExpandedTableCell(
        slot: ResolvedTableGrid.Slot,
        row r: Int,
        col c: Int,
        context: TableRenderContext,
        into layers: inout TableLayerElements
    ) {
        let cell: SlideTableCell
        let cSpan: Int
        let rSpan: Int
        switch slot {
        case .origin(let originCell, let cs, let rs):
            (cell, cSpan, rSpan) = (originCell, cs, rs)
        case .empty:
            (cell, cSpan, rSpan) = (SlideTableCell(""), 1, 1)
        case .continuation:
            return
        }

        let cellX = context.colEdges[c]
        let cellY = context.rowEdges[r]
        let cellW = max(.zero, context.colEdges[c + cSpan] - cellX)
        let cellH = max(.zero, context.rowEdges[r + rSpan] - cellY)
        guard cellW > .zero, cellH > .zero else { return }
        let cellFrame = OfficeFrame(x: cellX, y: cellY, width: cellW, height: cellH)

        let (resolvedFill, usedHeaderFallback) = resolveTableCellFill(
            cell: cell, row: r, column: c, table: context.table, builtInStyle: context.builtInStyle, theme: context.theme
        )
        if resolvedFill != .none {
            layers.fills.append(.shape(AutoShape(
                .rectangle, frame: cellFrame, fill: resolvedFill, stroke: nil, name: "TableCellFill_\(r)_\(c)"
            )))
        }

        appendTableCellBorders(
            cell: cell, row: r, col: c, frame: cellFrame,
            effectiveGridBorder: context.effectiveGridBorder,
            explicitOut: &layers.explicitBorders,
            fallbackOut: &layers.fallbackBorders
        )

        if let textEl = makeTableCellTextElement(
            cell: cell, row: r, col: c, frame: cellFrame,
            isHeaderRow: context.table.hasHeaderRow && r == 0,
            resolvedFill: resolvedFill,
            usedHeaderFallback: usedHeaderFallback,
            context: context
        ) {
            layers.texts.append(textEl)
        }
    }

    private static func resolveTableGridGeometry(
        tableElement: SlideTableElement,
        table: SlideTable,
        rowCount: Int,
        colCount: Int
    ) -> (colEdges: [Length], rowEdges: [Length])? {
        let rawWidths = resolveTableColumnWidths(
            table: table,
            colCount: colCount,
            frameWidth: tableElement.frame.width
        )
        let rawTotalWidth = rawWidths.reduce(.zero, +)
        let targetWidth: Length
        if tableElement.frame.width > .zero {
            targetWidth = tableElement.frame.width
        } else if rawTotalWidth > .zero {
            targetWidth = rawTotalWidth
        } else {
            return nil
        }

        let colEdges = computeScaledEdges(
            origin: tableElement.frame.x,
            rawSegments: rawWidths,
            targetTotal: targetWidth
        )

        let rawHeights = table.rows.map { max(.zero, $0.height) }
        let rawTotalHeight = rawHeights.reduce(.zero, +)
        let targetHeight: Length
        if tableElement.frame.height > .zero {
            targetHeight = tableElement.frame.height
        } else if rawTotalHeight > .zero {
            targetHeight = rawTotalHeight
        } else {
            targetHeight = Length.inches(0.4) * rowCount
        }

        let effectiveRawHeights: [Length] = rawTotalHeight > .zero
            ? rawHeights
            : Array(repeating: targetHeight / rowCount, count: rowCount)
        let rowEdges = computeScaledEdges(
            origin: tableElement.frame.y,
            rawSegments: effectiveRawHeights,
            targetTotal: targetHeight
        )
        return (colEdges, rowEdges)
    }

    private static func resolveEffectiveGridBorder(
        table: SlideTable,
        builtInStyle: ResolvedTableStylePalette?,
        theme: Theme
    ) -> OfficeStrokeStyle? {
        if let explicitBorder = table.gridBorder {
            return explicitBorder
        }
        if let builtInStyle {
            return builtInStyle.gridBorder
        }
        if table.styleGUID != nil {
            return OfficeStrokeStyle(width: .pt(0.75), color: subtleGridColor(theme: theme))
        }
        return nil
    }

    private static func appendTableCellBorders(
        cell: SlideTableCell,
        row r: Int,
        col c: Int,
        frame: OfficeFrame,
        effectiveGridBorder: OfficeStrokeStyle?,
        explicitOut: inout [PageElement],
        fallbackOut: inout [PageElement]
    ) {
        func appendBorder(
            explicit: OfficeStrokeStyle?,
            from start: OfficePoint,
            to end: OfficePoint,
            name: String
        ) {
            if let stroke = sanitizeBorderStroke(explicit) {
                explicitOut.append(.connector(Connector(
                    from: start, to: end, geometry: "line", stroke: stroke, name: name
                )))
            } else if explicit == nil, let stroke = sanitizeBorderStroke(effectiveGridBorder) {
                fallbackOut.append(.connector(Connector(
                    from: start, to: end, geometry: "line", stroke: stroke, name: name
                )))
            }
        }

        let (cellX, cellY, maxX, maxY) = (frame.x, frame.y, frame.maxX, frame.maxY)
        appendBorder(
            explicit: cell.borders.top,
            from: OfficePoint(x: cellX, y: cellY),
            to: OfficePoint(x: maxX, y: cellY),
            name: "TableBorderT_\(r)_\(c)"
        )
        appendBorder(
            explicit: cell.borders.bottom,
            from: OfficePoint(x: cellX, y: maxY),
            to: OfficePoint(x: maxX, y: maxY),
            name: "TableBorderB_\(r)_\(c)"
        )
        appendBorder(
            explicit: cell.borders.leading,
            from: OfficePoint(x: cellX, y: cellY),
            to: OfficePoint(x: cellX, y: maxY),
            name: "TableBorderL_\(r)_\(c)"
        )
        appendBorder(
            explicit: cell.borders.trailing,
            from: OfficePoint(x: maxX, y: cellY),
            to: OfficePoint(x: maxX, y: maxY),
            name: "TableBorderR_\(r)_\(c)"
        )
    }

    private static func makeTableCellTextElement(
        cell: SlideTableCell,
        row r: Int,
        col c: Int,
        frame: OfficeFrame,
        isHeaderRow: Bool,
        resolvedFill: OfficeFillStyle,
        usedHeaderFallback: Bool,
        context: TableRenderContext
    ) -> PageElement? {
        guard !cell.text.plainText.isEmpty else { return nil }
        var body = cell.text
        body.insets = OfficeInsets(
            top: max(.zero, cell.insets.top),
            leading: max(.zero, cell.insets.leading),
            bottom: max(.zero, cell.insets.bottom),
            trailing: max(.zero, cell.insets.trailing)
        )
        body.verticalAnchor = cell.verticalAnchor

        let fallbackColor = resolveTableCellFallbackTextColor(
            isHeaderRow: isHeaderRow,
            resolvedFill: resolvedFill,
            usedHeaderFallback: usedHeaderFallback,
            table: context.table,
            builtInStyle: context.builtInStyle,
            theme: context.theme
        )
        let fallbackFontSize: Double = isHeaderRow ? 14.0 : 13.0

        for pIdx in body.paragraphs.indices {
            if body.paragraphs[pIdx].endParagraphStyle?.fontSize == nil {
                var endStyle = body.paragraphs[pIdx].endParagraphStyle ?? TextStyle()
                endStyle.fontSize = fallbackFontSize
                if endStyle.color == nil, let fallbackColor {
                    endStyle.color = fallbackColor
                }
                body.paragraphs[pIdx].endParagraphStyle = endStyle
            }
            for rIdx in body.paragraphs[pIdx].runs.indices {
                if body.paragraphs[pIdx].runs[rIdx].style.color == nil, let fallbackColor {
                    body.paragraphs[pIdx].runs[rIdx].style.color = fallbackColor
                }
                if body.paragraphs[pIdx].runs[rIdx].style.fontSize == nil {
                    body.paragraphs[pIdx].runs[rIdx].style.fontSize = fallbackFontSize
                }
            }
        }

        return .textBox(TextBox(
            body,
            frame: frame,
            fill: .none,
            stroke: nil,
            name: "TableCellText_\(r)_\(c)"
        )).enclosed(in: SemanticTable.path(row: r, column: c))
    }

    private static func resolveTableCellFallbackTextColor(
        isHeaderRow: Bool,
        resolvedFill: OfficeFillStyle,
        usedHeaderFallback: Bool,
        table: SlideTable,
        builtInStyle: ResolvedTableStylePalette?,
        theme: Theme
    ) -> OfficeColor? {
        guard isHeaderRow else { return .scheme(.text1) }
        if let explicitHeaderText = table.headerTextColor ?? builtInStyle?.headerTextColor {
            return explicitHeaderText
        }
        if usedHeaderFallback, case .solid(let bg) = resolvedFill {
            return contrastingTextColor(on: bg, theme: theme)
        }
        return nil
    }

    private static func resolveTableColumnWidths(
        table: SlideTable,
        colCount: Int,
        frameWidth: Length
    ) -> [Length] {
        let fallbackTotal = frameWidth > .zero ? frameWidth : .inches(10)
        if table.columnWidths.isEmpty {
            return SlideTable.distributeWidth(fallbackTotal, across: colCount)
        }
        var raw = table.columnWidths.prefix(colCount).map { max(.zero, $0) }
        if raw.count < colCount {
            let lastPositive = raw.last(where: { $0 > .zero }) ?? .inches(1.5)
            while raw.count < colCount {
                raw.append(lastPositive)
            }
        }
        if raw.reduce(.zero, +) <= .zero {
            return SlideTable.distributeWidth(fallbackTotal, across: colCount)
        }
        return raw
    }

    private static func computeScaledEdges(
        origin: Length,
        rawSegments: [Length],
        targetTotal: Length
    ) -> [Length] {
        let count = rawSegments.count
        var edges: [Length] = [origin]
        edges.reserveCapacity(count + 1)
        let rawSum = rawSegments.reduce(0.0) { $0 + Double(max(0, $1.emu)) }
        guard count > 0, targetTotal.emu > 0 else {
            return Array(repeating: origin, count: count + 1)
        }
        let targetEmu = Double(targetTotal.emu)
        if !rawSum.isFinite || rawSum <= 0 {
            for i in 1...count {
                let offset = safeInt64((targetEmu * Double(i) / Double(count)).rounded())
                edges.append(origin + Length(emu: offset))
            }
            return edges
        }
        let scale = targetEmu / rawSum
        var cumulative: Double = 0
        for i in 0..<count {
            cumulative += Double(max(0, rawSegments[i].emu)) * scale
            let offset = (i == count - 1) ? targetTotal.emu : safeInt64(cumulative.rounded())
            edges.append(origin + Length(emu: offset))
        }
        return edges
    }

    private static func resolveTableCellFill(
        cell: SlideTableCell,
        row: Int,
        column: Int,
        table: SlideTable,
        builtInStyle: ResolvedTableStylePalette?,
        theme: Theme
    ) -> (OfficeFillStyle, Bool) {
        if let explicit = cell.fill {
            return (explicit, false)
        }
        if table.hasHeaderRow && row == 0 {
            if let headerFill = table.headerFill ?? builtInStyle?.headerFill {
                if headerFill == .noneColorPlaceholder {
                    return (.none, false)
                }
                return (.solid(headerFill), true)
            }
            if table.styleGUID != nil {
                return (.solid(.scheme(.accent1)), true)
            }
            return (.none, false)
        }
        if table.hasBandedRows {
            let isBandedRow = (table.hasHeaderRow ? row : row + 1) % 2 == 1
            if isBandedRow {
                if let bandedFill = table.bandedRowFill ?? builtInStyle?.bandedFill {
                    return (.solid(bandedFill), false)
                }
                if table.styleGUID != nil {
                    return (.solid(defaultBandedFill(theme: theme)), false)
                }
            }
        }
        if table.hasBandedColumns && (column % 2 == 1) {
            if let bandedFill = table.bandedRowFill ?? builtInStyle?.bandedFill {
                return (.solid(bandedFill), false)
            }
            if table.styleGUID != nil {
                return (.solid(defaultBandedFill(theme: theme)), false)
            }
        }
        if let wholeFill = builtInStyle?.wholeFill {
            return (.solid(wholeFill), false)
        }
        return (.none, false)
    }

    private static func defaultBandedFill(theme: Theme) -> OfficeColor {
        if theme.usesDarkMasterBackground {
            return .scheme(.text1).withOpacity(10)
        }
        return .scheme(.accent1).tinted(15)
    }

    private static func sanitizeBorderStroke(_ stroke: OfficeStrokeStyle?) -> OfficeStrokeStyle? {
        guard var stroke, stroke.width > .zero else { return nil }
        stroke.headArrow = .none
        stroke.tailArrow = .none
        return stroke
    }

    @inline(__always)
    private static func safeInt64(_ value: Double) -> Int64 {
        guard value.isFinite else { return 0 }
        let clamped = min(Double(Length.maxCoordinate), max(Double(-Length.maxCoordinate), value))
        return Int64(clamped)
    }
}

extension SlideTable {
    var semantics: SemanticTable {
        SemanticTable {
            ResolvedTableGrid(table: self).slots.enumerated().flatMap { row, slots in
                slots.enumerated().compactMap { column, slot -> SemanticTable.Cell? in
                    let scope: SemanticRole.HeaderScope? = hasHeaderRow && row == 0 ? .column : nil
                    switch slot {
                    case .origin(_, let columnSpan, let rowSpan):
                        return SemanticTable.Cell(
                            rows: row...(row + max(1, rowSpan) - 1), columns: column...(column + max(1, columnSpan) - 1), scope: scope
                        )
                    case .empty: return SemanticTable.Cell(rows: row...row, columns: column...column, scope: scope)
                    case .continuation: return nil
                    }
                }
            }
        }
    }
}
