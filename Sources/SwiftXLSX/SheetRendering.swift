import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension Workbook: PaginatedDocument {
    /// Lay out the visible worksheets in workbook order, skipping empty page tiles.
    /// A sheet can span multiple pages. Formula cells use their cached display values.
    public func renderedPages() throws -> [OfficePage] {
        try layout(sheets.lazy.filter { !$0.isHidden })
    }

    /// Lay out one sheet by zero-based workbook index, including hidden sheets
    /// when explicitly selected. Charts may still reference other worksheets.
    public func pages(forSheetAt index: Int) throws -> OfficePages {
        guard sheets.indices.contains(index) else { throw SpreadsheetError.sheetOutOfRange(index) }
        return try OfficePages(layout([sheets[index]]))
    }

    private func layout(_ selected: some Sequence<Worksheet>) throws -> [OfficePage] {
        var pages: [OfficePage] = []
        var remaining = SecurityLimits.standard.maxXMLNodeCount
        let references = WorksheetReferences(
            sheets: sheets, limits: source?.limits ?? .standard, epoch1904: uses1904DateSystem
        )
        for sheet in selected {
            guard sheet.cells.count + sheet.drawings.count <= remaining else {
                throw SpreadsheetError.outputTooLarge
            }
            remaining -= sheet.cells.count + sheet.drawings.count
            try SheetLayout(sheet: sheet, epoch1904: uses1904DateSystem)
                .appendPages(to: &pages, references: references)
        }
        return pages
    }
}

private struct SheetLayout {
    let sheet: Worksheet
    let epoch1904: Bool

    private struct Tile: Hashable, Comparable {
        let row: Int
        let column: Int
        static func < (lhs: Tile, rhs: Tile) -> Bool {
            (lhs.row, lhs.column) < (rhs.row, rhs.column)
        }
    }

    /// Only store boundaries used by a cell, an explicit dimension or a merge.
    /// Coordinates such as XFD1048576 must not allocate a rectangular grid.
    private struct Axis {
        let positions: [Int: Double]
        let spans: [Int: Int]

        init(spans: [Int: Int], ends: Set<Int>, sizes: [Int: Double], hidden: Set<Int>, standard: Double) {
            self.spans = spans
            var boundaries = Set(spans.keys)
            for end in ends { boundaries.insert(end + 1) }
            boundaries.formUnion(sizes.keys)
            boundaries.formUnion(hidden)
            var positions: [Int: Double] = [:]
            var cursor = 0.0
            var next = 1
            for index in boundaries.sorted() where index >= 1 && index <= CellAddress.maxRow + 1 {
                cursor += Double(index - next) * standard
                positions[index] = cursor
                if !hidden.contains(index) { cursor += sizes[index] ?? standard }
                next = index + 1
            }
            self.positions = positions
        }

        func length(from start: Int, to end: Int) -> Double {
            (positions[end + 1] ?? 0) - (positions[start] ?? 0)
        }

        func bands(limit: Double, drawingSpans: [Int: Double]) -> [Int: (page: Int, offset: Double)] {
            var page = 0
            var origin = 0.0
            var result: [Int: (Int, Double)] = [:]
            for index in spans.keys.sorted() {
                guard let start = positions[index], let last = spans[index] else { continue }
                let needed = max(length(from: index, to: last), drawingSpans[index] ?? 0)
                if start > origin && start + needed > origin + limit {
                    origin = start
                    page += 1
                }
                result[index] = (page, start - origin)
            }
            return result
        }
    }

    private func resolvedPageMetrics(
        contentRight: Double
    ) -> (size: SlideSize, leftMargin: Double, topMargin: Double, rightMargin: Double, bottomMargin: Double) {
        let ps = sheet.pageSetup
        let portraitBase: SlideSize
        if ps?.paperSize == 1 {
            portraitBase = .pt(width: 612, height: 792) // US Letter
        } else {
            portraitBase = .a4Portrait
        }
        let landscapeBase = SlideSize(width: portraitBase.height, height: portraitBase.width)

        let leftM: Double
        let rightM: Double
        let topM: Double
        let bottomM: Double
        if let m = ps?.margins {
            leftM = max(4, min(144, m.left * 72.0))
            rightM = max(4, min(144, m.right * 72.0))
            topM = max(4, min(144, m.top * 72.0))
            bottomM = max(4, min(144, m.bottom * 72.0))
        } else {
            leftM = 28.0; rightM = 28.0; topM = 28.0; bottomM = 28.0
        }

        let size: SlideSize
        switch ps?.orientation ?? .default {
        case .portrait:
            size = portraitBase
        case .landscape:
            size = landscapeBase
        case .default:
            let wide = contentRight > portraitBase.width.points - leftM - rightM
            size = wide ? landscapeBase : portraitBase
        }
        return (size, leftM, topM, rightM, bottomM)
    }

    func appendPages(to pages: inout [OfficePage], references: WorksheetReferences) throws {
        let heading = 25.0
        let visible = try visibleCells()
        var rowEnds: [Int: Int] = [:]
        var columnEnds: [Int: Int] = [:]
        let widths = sheet.columnWidths.mapValues { value in
            value.isFinite ? min(790, max(4, (value * 7 + 5).rounded() * 0.75)) : 48
        }
        var heights = sheet.rowHeights.mapValues { value in
            value.isFinite ? min(410, max(4, value)) : 15
        }
        for (address, end) in visible {
            rowEnds[address.row] = max(rowEnds[address.row] ?? 0, end.row)
            columnEnds[address.column] = max(columnEnds[address.column] ?? 0, end.column)
        }
        var columnBoundaries = Set(visible.map { $0.1.column })
        var rowBoundaries = Set(visible.map { $0.1.row })
        for drawing in sheet.drawings {
            let start = drawing.from
            rowEnds[start.row] = rowEnds[start.row] ?? start.row
            columnEnds[start.column] = columnEnds[start.column] ?? start.column
            rowBoundaries.insert(start.row)
            columnBoundaries.insert(start.column)
            if let end = drawing.to {
                columnBoundaries.insert(end.column - 1)
                rowBoundaries.insert(end.row - 1)
            }
        }
        let columns = Axis(
            spans: columnEnds, ends: columnBoundaries, sizes: widths, hidden: sheet.hiddenColumns, standard: 48
        )
        var right = columnEnds.values.max().flatMap { columns.positions[$0 + 1] } ?? 0
        var drawingWidths: [Int: Double] = [:]
        for drawing in sheet.drawings {
            let start = drawing.from.column
            let span = drawing.width(columns.positions) + drawing.fromOffset.x.points
            drawingWidths[start] = max(drawingWidths[start] ?? 0, span)
            right = max(right, (columns.positions[start] ?? 0) + span)
        }
        let metrics = resolvedPageMetrics(contentRight: right)
        let size = metrics.size
        let leftMargin = metrics.leftMargin
        let topMargin = metrics.topMargin
        let width = max(72, size.width.points - leftMargin - metrics.rightMargin)
        let height = max(72, size.height.points - topMargin - metrics.bottomMargin - heading)
        let horizontal = columns.bands(limit: width, drawingSpans: drawingWidths)
        var contents: [CellAddress: TextBody] = [:]
        for (address, end) in visible {
            guard let cell = sheet.cells[address] else { continue }
            let span = min(width, columns.length(from: address.column, to: end.column))
            let body = cell.renderedBody(width: span, epoch1904: epoch1904)
            contents[address] = body
            if sheet.rowHeights[address.row] == nil, address.row == end.row {
                let base = cell.style.fontSize ?? 11
                var needed = base * 1.2 + 2
                if body.wrapsText || body.paragraphs.count > 1 {
                    let metrics = DefaultTextMeasurer.shared.measure(
                        body, availableWidth: .pt(span), defaultFontSize: 11
                    )
                    needed = max(needed, metrics.requiredHeight.points + 1)
                }
                heights[address.row] = min(height, max(heights[address.row] ?? 15, needed))
            }
        }
        let rows = Axis(spans: rowEnds, ends: rowBoundaries, sizes: heights, hidden: sheet.hiddenRows, standard: 15)
        var drawingHeights: [Int: Double] = [:]
        for drawing in sheet.drawings {
            let start = drawing.from.row
            let span = drawing.height(rows.positions) + drawing.fromOffset.y.points
            drawingHeights[start] = max(drawingHeights[start] ?? 0, span)
        }
        let vertical = rows.bands(limit: height, drawingSpans: drawingHeights)
        let title = TextBody(sheet.name, style: TextStyle(fontSize: 13, isBold: true), insets: .zero)
        let label = SlideElement.textBox(
            TextBox(title, frame: .pt(x: leftMargin, y: topMargin, width: width, height: heading))
        )
        var tiles: [Tile: [SlideElement]] = [:]
        var borderOverlays: [Tile: [SlideElement]] = [:]
        let grid = StrokeStyle(width: .pt(0.5), color: .hex("D4D4D4"))
        for (address, end) in visible {
            guard let x = horizontal[address.column], let y = vertical[address.row],
                  let body = contents[address], let cell = sheet.cells[address] else { continue }
            let tile = Tile(row: y.page, column: x.page)
            let cellX = leftMargin + x.offset
            let cellY = topMargin + heading + y.offset
            let cellW = min(width - x.offset, columns.length(from: address.column, to: end.column))
            let cellH = min(height - y.offset, rows.length(from: address.row, to: end.row))
            let frame = SlideFrame.pt(x: cellX, y: cellY, width: cellW, height: cellH)
            let fill = cell.style.backgroundColor.map { FillStyle.solid(.hex($0)) } ?? .none
            let box = TextBox(body, frame: frame, fill: fill, stroke: grid, name: address.description)
            tiles[tile, default: []].append(.textBox(box))

            if let borders = cell.style.borders, !borders.isEmpty {
                func addEdge(_ edge: CellBorderEdge?, x1: Double, y1: Double, x2: Double, y2: Double) {
                    guard let edge, let stroke = edge.strokeStyle else { return }
                    let conn = Connector(
                        from: SlidePoint(x: .pt(x1), y: .pt(y1)),
                        to: SlidePoint(x: .pt(x2), y: .pt(y2)),
                        stroke: stroke
                    )
                    borderOverlays[tile, default: []].append(.connector(conn))
                }
                addEdge(borders.top, x1: cellX, y1: cellY, x2: cellX + cellW, y2: cellY)
                addEdge(borders.bottom, x1: cellX, y1: cellY + cellH, x2: cellX + cellW, y2: cellY + cellH)
                addEdge(borders.left, x1: cellX, y1: cellY, x2: cellX, y2: cellY + cellH)
                addEdge(borders.right, x1: cellX + cellW, y1: cellY, x2: cellX + cellW, y2: cellY + cellH)
            }
        }
        for (tile, overlays) in borderOverlays {
            tiles[tile, default: []].append(contentsOf: overlays)
        }
        for drawing in sheet.drawings {
            guard let x = horizontal[drawing.from.column], let y = vertical[drawing.from.row] else { continue }
            let left = max(0, x.offset + drawing.fromOffset.x.points)
            let top = max(0, y.offset + drawing.fromOffset.y.points)
            let w = drawing.width(columns.positions)
            let h = drawing.height(rows.positions)
            guard w > 0, h > 0, left < width, top < height else { continue }
            let scale = min(1, (width - left) / w, (height - top) / h)
            let frame = SlideFrame.pt(
                x: leftMargin + left, y: topMargin + heading + top, width: w * scale, height: h * scale
            )
            let element: SlideElement
            switch drawing.content {
            case .picture(let asset):
                element = .picture(Picture(
                    asset, frame: frame, placement: .stretch, crop: drawing.crop,
                    name: drawing.name, altText: drawing.altText
                ))
            case .chart(let snapshot):
                let chart = try drawing.chartXML.flatMap { try references.chart($0, on: sheet) } ?? snapshot
                element = .chart(ChartElement(chart, frame: frame, name: drawing.name, altText: drawing.altText))
            }
            tiles[Tile(row: y.page, column: x.page), default: []].append(element)
        }
        if tiles.isEmpty { tiles[Tile(row: 0, column: 0)] = [] }
        guard tiles.count <= SecurityLimits.standard.maxSlideCount - pages.count else {
            throw SpreadsheetError.outputTooLarge
        }
        for key in tiles.keys.sorted() {
            pages.append(OfficePage(size: size, elements: [label] + (tiles[key] ?? [])))
        }
    }

    private func visibleCells() throws -> [(CellAddress, CellAddress)] {
        let ranges = sheet.mergedRanges.sorted { $0.start < $1.start }
        var pending = ranges[...]
        var coveredUntil: [Int: Int] = [:]
        var budget = CellAddress.maxRow
        var cells: [(CellAddress, CellAddress)] = []
        for address in sheet.cells.keys.sorted() {
            var end = address
            while let range = pending.first, range.start <= address {
                let count = range.end.column - range.start.column + 1
                guard count <= budget else { throw SpreadsheetError.outputTooLarge }
                budget -= count
                if range.start == range.end { pending = pending.dropFirst(); continue }
                if range.start == address { end = range.end }
                for column in range.start.column...range.end.column {
                    coveredUntil[column] = max(coveredUntil[column] ?? 0, range.end.row)
                }
                pending = pending.dropFirst()
            }
            guard !sheet.hiddenRows.contains(address.row), !sheet.hiddenColumns.contains(address.column),
                  end != address || address.row > (coveredUntil[address.column] ?? 0) else { continue }
            cells.append((address, end))
        }
        return cells
    }
}

private extension CellBorderEdge {
    var strokeStyle: StrokeStyle? {
        guard style != .none else { return nil }
        let lineWidth: Double
        let dash: LineDash
        switch style {
        case .none: return nil
        case .hair: (lineWidth, dash) = (0.35, .solid)
        case .dotted: (lineWidth, dash) = (0.75, .dot)
        case .dashed: (lineWidth, dash) = (0.75, .dash)
        case .thin: (lineWidth, dash) = (0.75, .solid)
        case .medium: (lineWidth, dash) = (1.5, .solid)
        case .double: (lineWidth, dash) = (1.75, .solid)
        case .thick: (lineWidth, dash) = (2.25, .solid)
        }
        let col = color.map(SlideColor.hex) ?? .black
        return StrokeStyle(width: .pt(lineWidth), color: col, dash: dash)
    }
}

private extension Cell {
    func renderedBody(width: Double, epoch1904: Bool) -> TextBody {
        let alignment: TextAlignment
        switch style.alignment {
        case .center, .centerContinuous: alignment = .center
        case .left, .fill: alignment = .leading
        case .right: alignment = .trailing
        case .justify: alignment = .justified
        case .distributed: alignment = .distributed
        case nil:
            switch value {
            case .date, .number: alignment = .trailing
            case .boolean, .error: alignment = .center
            default: alignment = .leading
            }
        }
        let verticalAnchor: VerticalTextAnchor
        switch style.verticalAlignment {
        case .top: verticalAnchor = .top
        case .center, .justify, .distributed: verticalAnchor = .middle
        case .bottom, nil: verticalAnchor = .bottom
        }
        let formatted = SpreadsheetFormat.format(self, epoch1904: epoch1904)
        let resolvedColor: SlideColor
        if let formatColor = formatted.colorHex {
            resolvedColor = .hex(formatColor)
        } else if let explicitColor = style.fontColor {
            resolvedColor = .hex(explicitColor)
        } else if hyperlink != nil {
            resolvedColor = .hex("0563C1")
        } else {
            resolvedColor = .black
        }
        let font = TextStyle(
            fontSize: min(409, max(1, style.fontSize ?? 11)),
            isBold: style.isBold,
            isItalic: style.isItalic,
            isUnderlined: style.isUnderlined || hyperlink != nil,
            isStrikethrough: style.isStrikethrough,
            color: resolvedColor,
            fonts: FontSet(latin: style.fontName)
        )
        let text = formatted.text
        let indentPts = Double(max(0, style.indent ?? 0)) * 7.0
        let leftInset = alignment == .leading ? 2.0 + indentPts : 2.0
        let rightInset = alignment == .trailing ? 2.0 + indentPts : 2.0
        let insets = SlideInsets(
            top: .pt(1), leading: .pt(leftInset), bottom: .pt(1), trailing: .pt(rightInset)
        )
        var body = TextBody(
            text,
            style: font,
            alignment: alignment,
            verticalAnchor: verticalAnchor,
            insets: insets,
            autofit: .shrinkText()
        )
        body.wrapsText = style.wrapsText
        let available = max(1, width - leftInset - rightInset)
        if !style.wrapsText, Double(text.utf16.count) * (font.fontSize ?? 11) >= available {
            let measured = DefaultTextMeasurer.shared.measure(
                body, availableWidth: .pt(width), defaultFontSize: 11
            )
            if measured.widestLine.points > available {
                let scale = Int(100 * available / measured.widestLine.points)
                if style.shrinkToFit {
                    body.autofit = .shrinkText(fontScalePercent: max(25, scale))
                } else if scale >= 70 {
                    body.autofit = .shrinkText(fontScalePercent: scale)
                } else {
                    body.wrapsText = true
                }
            }
        }
        return body
    }
}

private extension WorksheetDrawing {
    func width(_ positions: [Int: Double]) -> Double {
        if let size { return size.width.points }
        guard let to, let first = positions[from.column], let last = positions[to.column] else { return 0 }
        return last - first + toOffset.x.points - fromOffset.x.points
    }

    func height(_ positions: [Int: Double]) -> Double {
        if let size { return size.height.points }
        guard let to, let first = positions[from.row], let last = positions[to.row] else { return 0 }
        return last - first + toOffset.y.points - fromOffset.y.points
    }
}
