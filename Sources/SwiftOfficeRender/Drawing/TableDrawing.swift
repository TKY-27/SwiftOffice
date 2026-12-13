import SwiftOfficeCore
import Foundation

extension VisualElements {
    private static let maxTableColumns = 256

    // MARK: - Table Lowering

    static func expandTable(_ tableElement: TableElement, theme: Theme, remaining: inout Int) throws -> [SlideElement] {
        let table = tableElement.table
        let grid = ResolvedTableGrid(table: table, maxColumns: maxTableColumns + 1)
        let rowCount = grid.rowCount
        let colCount = grid.colCount
        guard rowCount > 0 else { return [] }
        guard tableElement.frame.width >= .zero, tableElement.frame.height >= .zero else { return [] }
        guard colCount <= maxTableColumns, colCount <= remaining / rowCount else {
            throw OfficeExportError.sceneTooComplex
        }
        remaining -= colCount * rowCount
        guard colCount > 0 else { return [] }

        let builtInStyle = table.customStylePalette ?? BuiltInTableStyles.lookup(table.styleGUID)

        // Resolve column widths and scale to tableElement.frame.width when positive.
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
            return []
        }

        let colEdges = computeScaledEdges(
            origin: tableElement.frame.x,
            rawSegments: rawWidths,
            targetTotal: targetWidth
        )

        // Resolve row heights and scale to tableElement.frame.height when positive.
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

        let effectiveGridBorder: StrokeStyle?
        if let explicitBorder = table.gridBorder {
            effectiveGridBorder = explicitBorder
        } else if let builtInStyle {
            effectiveGridBorder = builtInStyle.gridBorder
        } else if table.styleGUID != nil {
            effectiveGridBorder = StrokeStyle(width: .pt(0.75), color: subtleGridColor(theme: theme))
        } else {
            effectiveGridBorder = nil
        }

        var fillElements: [SlideElement] = []
        var fallbackBorderElements: [SlideElement] = []
        var explicitBorderElements: [SlideElement] = []
        var textElements: [SlideElement] = []

        for r in 0..<rowCount {
            let isHeaderRow = table.hasHeaderRow && r == 0
            for c in 0..<colCount {
                let cell: TableCell
                let cSpan: Int
                let rSpan: Int
                switch grid.slots[r][c] {
                case .origin(let originCell, let cs, let rs):
                    cell = originCell
                    cSpan = cs
                    rSpan = rs
                case .empty:
                    cell = TableCell("")
                    cSpan = 1
                    rSpan = 1
                case .continuation:
                    continue
                }

                let cellX = colEdges[c]
                let cellY = rowEdges[r]
                let cellW = max(.zero, colEdges[c + cSpan] - cellX)
                let cellH = max(.zero, rowEdges[r + rSpan] - cellY)
                guard cellW > .zero, cellH > .zero else { continue }
                let cellFrame = SlideFrame(x: cellX, y: cellY, width: cellW, height: cellH)

                let (resolvedFill, usedHeaderFallback) = resolveTableCellFill(
                    cell: cell,
                    row: r,
                    column: c,
                    table: table,
                    builtInStyle: builtInStyle,
                    theme: theme
                )
                if resolvedFill != .none {
                    fillElements.append(.shape(AutoShape(
                        .rectangle,
                        frame: cellFrame,
                        fill: resolvedFill,
                        stroke: nil,
                        name: "TableCellFill_\(r)_\(c)"
                    )))
                }

                func appendBorder(
                    explicit: StrokeStyle?,
                    from start: SlidePoint,
                    to end: SlidePoint,
                    name: String
                ) {
                    if let stroke = sanitizeBorderStroke(explicit) {
                        explicitBorderElements.append(.connector(Connector(
                            from: start,
                            to: end,
                            presetGeometry: "line",
                            stroke: stroke,
                            name: name
                        )))
                    } else if explicit == nil, let stroke = sanitizeBorderStroke(effectiveGridBorder) {
                        fallbackBorderElements.append(.connector(Connector(
                            from: start,
                            to: end,
                            presetGeometry: "line",
                            stroke: stroke,
                            name: name
                        )))
                    }
                }

                appendBorder(
                    explicit: cell.borders.top,
                    from: SlidePoint(x: cellX, y: cellY),
                    to: SlidePoint(x: cellX + cellW, y: cellY),
                    name: "TableBorderT_\(r)_\(c)"
                )
                appendBorder(
                    explicit: cell.borders.bottom,
                    from: SlidePoint(x: cellX, y: cellY + cellH),
                    to: SlidePoint(x: cellX + cellW, y: cellY + cellH),
                    name: "TableBorderB_\(r)_\(c)"
                )
                appendBorder(
                    explicit: cell.borders.leading,
                    from: SlidePoint(x: cellX, y: cellY),
                    to: SlidePoint(x: cellX, y: cellY + cellH),
                    name: "TableBorderL_\(r)_\(c)"
                )
                appendBorder(
                    explicit: cell.borders.trailing,
                    from: SlidePoint(x: cellX + cellW, y: cellY),
                    to: SlidePoint(x: cellX + cellW, y: cellY + cellH),
                    name: "TableBorderR_\(r)_\(c)"
                )

                if !cell.text.plainText.isEmpty {
                    var body = cell.text
                    body.insets = SlideInsets(
                        top: max(.zero, cell.insets.top),
                        leading: max(.zero, cell.insets.leading),
                        bottom: max(.zero, cell.insets.bottom),
                        trailing: max(.zero, cell.insets.trailing)
                    )
                    body.verticalAnchor = cell.verticalAnchor

                    let fallbackColor: SlideColor?
                    if isHeaderRow {
                        if let explicitHeaderText = table.headerTextColor ?? builtInStyle?.headerTextColor {
                            fallbackColor = explicitHeaderText
                        } else if usedHeaderFallback, case .solid(let bg) = resolvedFill {
                            fallbackColor = contrastingTextColor(on: bg, theme: theme)
                        } else {
                            fallbackColor = nil
                        }
                    } else {
                        fallbackColor = .scheme(.tx1)
                    }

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

                    textElements.append(.textBox(TextBox(
                        body,
                        frame: cellFrame,
                        fill: .none,
                        stroke: nil,
                        name: "TableCellText_\(r)_\(c)"
                    )))
                }
            }
        }

        return fillElements + fallbackBorderElements + explicitBorderElements + textElements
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
        cell: TableCell,
        row: Int,
        column: Int,
        table: SlideTable,
        builtInStyle: ResolvedTableStylePalette?,
        theme: Theme
    ) -> (FillStyle, Bool) {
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

    private static func defaultBandedFill(theme: Theme) -> SlideColor {
        if theme.usesDarkMasterBackground {
            return .scheme(.tx1).withOpacity(10)
        }
        return .scheme(.accent1).tinted(15)
    }

    private static func sanitizeBorderStroke(_ stroke: StrokeStyle?) -> StrokeStyle? {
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
