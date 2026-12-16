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
            try SheetLayout(sheet: sheet, allSheets: sheets, epoch1904: uses1904DateSystem)
                .appendPages(to: &pages, references: references)
        }
        return pages
    }
}

private struct SheetLayout {
    let sheet: Worksheet
    let allSheets: [Worksheet]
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

    private struct PageMetrics {
        let size: SlideSize
        let leftMargin: Double
        let topMargin: Double
        let rightMargin: Double
        let bottomMargin: Double
    }

    private struct LayoutGridContext {
        let heading: Double
        let leftMargin: Double
        let topMargin: Double
        let width: Double
        let height: Double
        let visible: [(CellAddress, CellAddress)]
        let rowEnds: [Int: Int]
        let columnEnds: [Int: Int]
        let columns: Axis
        let rows: Axis
        let horizontal: [Int: (page: Int, offset: Double)]
        let vertical: [Int: (page: Int, offset: Double)]
        let cfOverrides: [CellAddress: CellStyle]
        let contents: [CellAddress: TextBody]
    }

    private func resolvedPageMetrics(contentRight: Double) -> PageMetrics {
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
        return PageMetrics(
            size: size, leftMargin: leftM, topMargin: topM, rightMargin: rightM, bottomMargin: bottomM
        )
    }

    func appendPages(to pages: inout [OfficePage], references: WorksheetReferences) throws {
        let heading = 25.0
        let (metrics, ctx) = try buildLayoutGrid(heading: heading)
        let title = TextBody(sheet.name, style: TextStyle(fontSize: 13, isBold: true), insets: .zero)
        let label = SlideElement.textBox(
            TextBox(title, frame: .pt(x: ctx.leftMargin, y: ctx.topMargin, width: ctx.width, height: heading))
        )
        var tiles: [Tile: [SlideElement]] = [:]
        appendCellAndBorderElements(in: ctx, into: &tiles)
        appendSparklineElements(in: ctx, into: &tiles)
        try appendDrawingElements(in: ctx, references: references, into: &tiles)

        if tiles.isEmpty { tiles[Tile(row: 0, column: 0)] = [] }
        guard tiles.count <= SecurityLimits.standard.maxSlideCount - pages.count else {
            throw SpreadsheetError.outputTooLarge
        }
        for key in tiles.keys.sorted() {
            pages.append(OfficePage(size: metrics.size, elements: [label] + (tiles[key] ?? [])))
        }
    }

    private func collectGridSpans(
        visible: [(CellAddress, CellAddress)]
    ) -> (rowEnds: [Int: Int], columnEnds: [Int: Int], rowBoundaries: Set<Int>, columnBoundaries: Set<Int>) {
        var rowEnds: [Int: Int] = [:]
        var columnEnds: [Int: Int] = [:]
        for (address, end) in visible {
            rowEnds[address.row] = max(rowEnds[address.row] ?? 0, end.row)
            columnEnds[address.column] = max(columnEnds[address.column] ?? 0, end.column)
        }
        var columnBoundaries = Set(visible.map { $0.1.column })
        var rowBoundaries = Set(visible.map { $0.1.row })
        for group in sheet.sparklineGroups {
            for item in group.items
            where !sheet.hiddenRows.contains(item.location.row)
                && !sheet.hiddenColumns.contains(item.location.column) {
                let loc = item.location
                rowEnds[loc.row] = max(rowEnds[loc.row] ?? 0, loc.row)
                columnEnds[loc.column] = max(columnEnds[loc.column] ?? 0, loc.column)
                rowBoundaries.insert(loc.row)
                columnBoundaries.insert(loc.column)
            }
        }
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
        return (rowEnds, columnEnds, rowBoundaries, columnBoundaries)
    }

    private func buildLayoutGrid(
        heading: Double
    ) throws -> (metrics: PageMetrics, context: LayoutGridContext) {
        let visible = try visibleCells()
        let spans = collectGridSpans(visible: visible)
        let widths = sheet.columnWidths.mapValues { value in
            value.isFinite ? min(790, max(4, (value * 7 + 5).rounded() * 0.75)) : 48
        }
        var heights = sheet.rowHeights.mapValues { value in
            value.isFinite ? min(410, max(4, value)) : 15
        }
        let columns = Axis(
            spans: spans.columnEnds,
            ends: spans.columnBoundaries,
            sizes: widths,
            hidden: sheet.hiddenColumns,
            standard: 48
        )
        var right = spans.columnEnds.values.max().flatMap { columns.positions[$0 + 1] } ?? 0
        var drawingWidths: [Int: Double] = [:]
        for drawing in sheet.drawings {
            let start = drawing.from.column
            let span = drawing.width(columns.positions) + drawing.fromOffset.x.points
            drawingWidths[start] = max(drawingWidths[start] ?? 0, span)
            right = max(right, (columns.positions[start] ?? 0) + span)
        }
        let metrics = resolvedPageMetrics(contentRight: right)
        let width = max(72, metrics.size.width.points - metrics.leftMargin - metrics.rightMargin)
        let height = max(72, metrics.size.height.points - metrics.topMargin - metrics.bottomMargin - heading)
        let horizontal = columns.bands(limit: width, drawingSpans: drawingWidths)
        let cfOverrides = evaluateConditionalStyleOverrides()
        var contents: [CellAddress: TextBody] = [:]
        for (address, end) in visible {
            guard var cell = sheet.cells[address] else { continue }
            if let overrideStyle = cfOverrides[address] {
                cell.style = Self.mergeConditionalStyle(base: cell.style, override: overrideStyle)
            }
            let span = min(width, columns.length(from: address.column, to: end.column))
            let body = cell.renderedBody(width: span, epoch1904: epoch1904)
            contents[address] = body
            if sheet.rowHeights[address.row] == nil, address.row == end.row {
                let base = cell.style.fontSize ?? 11
                var needed = base * 1.2 + 2
                if body.wrapsText || body.paragraphs.count > 1 {
                    let measured = DefaultTextMeasurer.shared.measure(
                        body, availableWidth: .pt(span), defaultFontSize: 11
                    )
                    needed = max(needed, measured.requiredHeight.points + 1)
                }
                heights[address.row] = min(height, max(heights[address.row] ?? 15, needed))
            }
        }
        let rows = Axis(
            spans: spans.rowEnds,
            ends: spans.rowBoundaries,
            sizes: heights,
            hidden: sheet.hiddenRows,
            standard: 15
        )
        var drawingHeights: [Int: Double] = [:]
        for drawing in sheet.drawings {
            let start = drawing.from.row
            let span = drawing.height(rows.positions) + drawing.fromOffset.y.points
            drawingHeights[start] = max(drawingHeights[start] ?? 0, span)
        }
        let vertical = rows.bands(limit: height, drawingSpans: drawingHeights)
        let ctx = LayoutGridContext(
            heading: heading,
            leftMargin: metrics.leftMargin,
            topMargin: metrics.topMargin,
            width: width,
            height: height,
            visible: visible,
            rowEnds: spans.rowEnds,
            columnEnds: spans.columnEnds,
            columns: columns,
            rows: rows,
            horizontal: horizontal,
            vertical: vertical,
            cfOverrides: cfOverrides,
            contents: contents
        )
        return (metrics, ctx)
    }

    private func appendCellAndBorderElements(
        in ctx: LayoutGridContext,
        into tiles: inout [Tile: [SlideElement]]
    ) {
        var borderOverlays: [Tile: [SlideElement]] = [:]
        let grid = StrokeStyle(width: .pt(0.5), color: .hex("D4D4D4"))
        for (address, end) in ctx.visible {
            guard let x = ctx.horizontal[address.column], let y = ctx.vertical[address.row],
                  let body = ctx.contents[address], var cell = sheet.cells[address] else { continue }
            if let overrideStyle = ctx.cfOverrides[address] {
                cell.style = Self.mergeConditionalStyle(base: cell.style, override: overrideStyle)
            }
            let tile = Tile(row: y.page, column: x.page)
            let cellX = ctx.leftMargin + x.offset
            let cellY = ctx.topMargin + ctx.heading + y.offset
            let cellW = min(ctx.width - x.offset, ctx.columns.length(from: address.column, to: end.column))
            let cellH = min(ctx.height - y.offset, ctx.rows.length(from: address.row, to: end.row))
            let frame = SlideFrame.pt(x: cellX, y: cellY, width: cellW, height: cellH)
            let fill = cell.style.backgroundColor.map { FillStyle.solid(.hex($0)) } ?? .none
            let box = TextBox(body, frame: frame, fill: fill, stroke: grid, name: address.description)
            tiles[tile, default: []].append(.textBox(box))

            if let borders = cell.style.borders, !borders.isEmpty {
                Self.appendBorderConnectors(
                    borders, x: cellX, y: cellY, width: cellW, height: cellH,
                    tile: tile, into: &borderOverlays
                )
            }
        }
        for (tile, overlays) in borderOverlays {
            tiles[tile, default: []].append(contentsOf: overlays)
        }
    }

    private static func appendBorderConnectors(
        _ borders: CellBorders,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        tile: Tile,
        into borderOverlays: inout [Tile: [SlideElement]]
    ) {
        func addEdge(_ edge: CellBorderEdge?, x1: Double, y1: Double, x2: Double, y2: Double) {
            guard let edge, let stroke = edge.strokeStyle else { return }
            let conn = Connector(
                from: SlidePoint(x: .pt(x1), y: .pt(y1)),
                to: SlidePoint(x: .pt(x2), y: .pt(y2)),
                stroke: stroke
            )
            borderOverlays[tile, default: []].append(.connector(conn))
        }
        addEdge(borders.top, x1: x, y1: y, x2: x + width, y2: y)
        addEdge(borders.bottom, x1: x, y1: y + height, x2: x + width, y2: y + height)
        addEdge(borders.left, x1: x, y1: y, x2: x, y2: y + height)
        addEdge(borders.right, x1: x + width, y1: y, x2: x + width, y2: y + height)
        if borders.diagonalDown {
            addEdge(borders.diagonal, x1: x, y1: y, x2: x + width, y2: y + height)
        }
        if borders.diagonalUp {
            addEdge(borders.diagonal, x1: x, y1: y + height, x2: x + width, y2: y)
        }
    }

    private func appendSparklineElements(
        in ctx: LayoutGridContext,
        into tiles: inout [Tile: [SlideElement]]
    ) {
        let grid = StrokeStyle(width: .pt(0.5), color: .hex("D4D4D4"))
        for group in sheet.sparklineGroups {
            for item in group.items {
                guard !sheet.hiddenRows.contains(item.location.row),
                      !sheet.hiddenColumns.contains(item.location.column),
                      let x = ctx.horizontal[item.location.column],
                      let y = ctx.vertical[item.location.row] else { continue }
                let cellX = ctx.leftMargin + x.offset
                let cellY = ctx.topMargin + ctx.heading + y.offset
                let endCol = ctx.columnEnds[item.location.column] ?? item.location.column
                let endRow = ctx.rowEnds[item.location.row] ?? item.location.row
                let cellW = min(ctx.width - x.offset, ctx.columns.length(from: item.location.column, to: endCol))
                let cellH = min(ctx.height - y.offset, ctx.rows.length(from: item.location.row, to: endRow))
                let frame = SlideFrame.pt(x: cellX, y: cellY, width: cellW, height: cellH)
                let values = resolveSparklineValues(formula: item.formula, includeHidden: group.displayHidden)
                let sparkEls = renderSparklineElements(group: group, item: item, values: values, cellFrame: frame)
                if !sparkEls.isEmpty {
                    let tile = Tile(row: y.page, column: x.page)
                    if sheet.cells[item.location] == nil {
                        let bgBox = TextBox(
                            TextBody(""), frame: frame, fill: .none, stroke: grid, name: item.location.description
                        )
                        tiles[tile, default: []].append(.textBox(bgBox))
                    }
                    tiles[tile, default: []].append(contentsOf: sparkEls)
                }
            }
        }
    }

    private func appendDrawingElements(
        in ctx: LayoutGridContext,
        references: WorksheetReferences,
        into tiles: inout [Tile: [SlideElement]]
    ) throws {
        for drawing in sheet.drawings {
            guard let x = ctx.horizontal[drawing.from.column], let y = ctx.vertical[drawing.from.row] else { continue }
            let left = max(0, x.offset + drawing.fromOffset.x.points)
            let top = max(0, y.offset + drawing.fromOffset.y.points)
            let w = drawing.width(ctx.columns.positions)
            let h = drawing.height(ctx.rows.positions)
            guard w > 0, h > 0, left < ctx.width, top < ctx.height else { continue }
            let scale = min(1, (ctx.width - left) / w, (ctx.height - top) / h)
            let frame = SlideFrame.pt(
                x: ctx.leftMargin + left, y: ctx.topMargin + ctx.heading + top, width: w * scale, height: h * scale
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

    private static func mergeConditionalStyle(base: CellStyle, override: CellStyle) -> CellStyle {
        var merged = base
        if let bg = override.backgroundColor { merged.backgroundColor = bg }
        if let fg = override.fontColor { merged.fontColor = fg }
        if override.isBold { merged.isBold = true }
        if override.isItalic { merged.isItalic = true }
        if override.isUnderlined { merged.isUnderlined = true }
        if override.isStrikethrough { merged.isStrikethrough = true }
        if let numFmt = override.numberFormat { merged.numberFormat = numFmt }
        if let borders = override.borders, !borders.isEmpty { merged.borders = borders }
        return merged
    }

    private func resolveSparklineValues(
        formula: String,
        includeHidden: Bool
    ) -> [Double?] {
        let trimmed = formula.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetSheet: Worksheet
        let refPart: String
        if let bangIdx = trimmed.lastIndex(of: "!") {
            var rawSheet = String(trimmed[..<bangIdx])
            if rawSheet.hasPrefix("'") && rawSheet.hasSuffix("'") && rawSheet.count >= 2 {
                rawSheet = String(rawSheet.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
            }
            targetSheet = allSheets.first { $0.name.caseInsensitiveCompare(rawSheet) == .orderedSame } ?? sheet
            refPart = String(trimmed[trimmed.index(after: bangIdx)...])
        } else {
            targetSheet = sheet
            refPart = trimmed
        }
        let cleanRef = refPart.replacingOccurrences(of: "$", with: "")
        let range: CellRange
        if let r = try? CellRange(cleanRef) {
            range = r.normalized
        } else if let a = try? CellAddress(cleanRef) {
            range = CellRange(uncheckedStart: a, end: a)
        } else {
            return []
        }
        guard range.rowCount * range.columnCount <= 4_096 else { return [] }
        var out: [Double?] = []
        for r in range.start.row...range.end.row {
            if !includeHidden && targetSheet.hiddenRows.contains(r) { continue }
            for c in range.start.column...range.end.column {
                if !includeHidden && targetSheet.hiddenColumns.contains(c) { continue }
                let addr = CellAddress(uncheckedRow: r, column: c)
                out.append(Self.numericValue(of: targetSheet.cells[addr], epoch1904: epoch1904))
            }
        }
        return out
    }

    private static func numericValue(of cell: Cell?, epoch1904: Bool) -> Double? {
        guard let val = cell?.value else { return nil }
        switch val {
        case .number(let n): return n.isFinite ? n : nil
        case .date(let d): return SpreadsheetFormat.serial(d, epoch1904: epoch1904)
        default: return nil
        }
    }
}

extension SheetLayout {
    private func evaluateConditionalStyleOverrides() -> [CellAddress: CellStyle] {
        guard !sheet.conditionalFormats.isEmpty else { return [:] }
        var overrides: [CellAddress: CellStyle] = [:]
        // Apply lowest priority first (higher priority number -> lower precedence) so priority 1 wins
        let sortedRules = sheet.conditionalFormats.sorted { $0.priority > $1.priority }
        for rule in sortedRules {
            var targetAddrs: [CellAddress] = []
            for addr in sheet.cells.keys where rule.ranges.contains(where: { $0.contains(addr) }) {
                targetAddrs.append(addr)
            }
            guard !targetAddrs.isEmpty else { continue }

            if rule.type == .colorScale, rule.colorScaleColors.count >= 2 {
                let nums: [(CellAddress, Double)] = targetAddrs.compactMap { addr in
                    guard let n = Self.numericValue(of: sheet.cells[addr], epoch1904: epoch1904) else { return nil }
                    return (addr, n)
                }
                guard let minV = nums.map(\.1).min(), let maxV = nums.map(\.1).max() else { continue }
                for (addr, val) in nums {
                    let t = maxV > minV ? (val - minV) / (maxV - minV) : 0.5
                    let hex = Self.interpolateColorScale(colors: rule.colorScaleColors, t: t)
                    var cur = overrides[addr] ?? CellStyle()
                    cur.backgroundColor = hex
                    overrides[addr] = cur
                }
                continue
            }

            guard let ruleStyle = rule.style else { continue }
            let numericMap: [CellAddress: Double] = Dictionary(uniqueKeysWithValues: targetAddrs.compactMap { addr in
                Self.numericValue(of: sheet.cells[addr], epoch1904: epoch1904).map { (addr, $0) }
            })
            let textMap: [CellAddress: String] = Dictionary(uniqueKeysWithValues: targetAddrs.map { addr in
                (addr, sheet.displayText(at: addr, epoch1904: epoch1904))
            })

            var valueCounts: [String: Int] = [:]
            if rule.type == .duplicateValues || rule.type == .uniqueValues {
                for (_, txt) in textMap where !txt.isEmpty {
                    valueCounts[txt.lowercased(), default: 0] += 1
                }
            }
            let avgValue: Double? = numericMap.isEmpty ? nil : (numericMap.values.reduce(0, +) / Double(numericMap.count))
            let sortedNums = rule.type == .top10 ? numericMap.values.sorted(by: rule.bottom ? (<) : (>)) : []

            for addr in targetAddrs where evaluateRule(
                rule, at: addr, numericMap: numericMap, textMap: textMap,
                valueCounts: valueCounts, avgValue: avgValue, sortedNums: sortedNums
            ) {
                let existing = overrides[addr] ?? CellStyle()
                overrides[addr] = Self.mergeConditionalStyle(base: existing, override: ruleStyle)
            }
        }
        return overrides
    }

    private func evaluateRule(
        _ rule: ConditionalFormatRule,
        at addr: CellAddress,
        numericMap: [CellAddress: Double],
        textMap: [CellAddress: String],
        valueCounts: [String: Int],
        avgValue: Double?,
        sortedNums: [Double]
    ) -> Bool {
        let cell = sheet.cells[addr]
        let txt = textMap[addr] ?? ""
        switch rule.type {
        case .blanks:
            return cell == nil || cell?.value == .blank || txt.trimmingCharacters(in: .whitespaces).isEmpty
        case .notBlanks:
            return cell != nil && cell?.value != .blank && !txt.trimmingCharacters(in: .whitespaces).isEmpty
        case .containsErrors:
            if case .error? = cell?.value { return true }
            return false
        case .notContainsErrors:
            if case .error? = cell?.value { return false }
            return true
        case .containsText:
            let needle = rule.text ?? Self.unquoteLiteral(rule.formulas.first)
            return !needle.isEmpty && txt.localizedCaseInsensitiveContains(needle)
        case .notContainsText:
            let needle = rule.text ?? Self.unquoteLiteral(rule.formulas.first)
            return !needle.isEmpty && !txt.localizedCaseInsensitiveContains(needle)
        case .beginsWith:
            let needle = rule.text ?? Self.unquoteLiteral(rule.formulas.first)
            return !needle.isEmpty && txt.lowercased().hasPrefix(needle.lowercased())
        case .endsWith:
            let needle = rule.text ?? Self.unquoteLiteral(rule.formulas.first)
            return !needle.isEmpty && txt.lowercased().hasSuffix(needle.lowercased())
        case .duplicateValues:
            return !txt.isEmpty && (valueCounts[txt.lowercased()] ?? 0) > 1
        case .uniqueValues:
            return !txt.isEmpty && (valueCounts[txt.lowercased()] ?? 0) == 1
        case .aboveAverage:
            guard let v = numericMap[addr], let avg = avgValue else { return false }
            return rule.bottom ? (v < avg) : (v > avg)
        case .top10:
            guard let v = numericMap[addr], !sortedNums.isEmpty else { return false }
            let rawRank = max(1, rule.rank ?? 10)
            let take = rule.percent
                ? max(1, min(sortedNums.count, Int((Double(sortedNums.count) * Double(rawRank) / 100.0).rounded(.up))))
                : min(sortedNums.count, rawRank)
            let cutoff = sortedNums[take - 1]
            return rule.bottom ? (v <= cutoff) : (v >= cutoff)
        case .cellIs:
            let op = rule.operator ?? .equal
            let f1 = rule.formulas.first
            let f2 = rule.formulas.count > 1 ? rule.formulas[1] : nil
            if let v = numericMap[addr], let n1 = resolveLiteralNumber(f1) {
                let n2 = resolveLiteralNumber(f2)
                return Self.compareNumbers(v, op: op, n1: n1, n2: n2)
            }
            let s1 = Self.unquoteLiteral(f1)
            if op == .equal { return txt.caseInsensitiveCompare(s1) == .orderedSame }
            if op == .notEqual { return txt.caseInsensitiveCompare(s1) != .orderedSame }
            return false
        case .expression, .colorScale:
            return false
        }
    }

    private func resolveLiteralNumber(_ expr: String?) -> Double? {
        guard var raw = expr?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("=") { raw.removeFirst() }
        if let d = Double(raw), d.isFinite { return d }
        let cleanRef = raw.replacingOccurrences(of: "$", with: "")
        if let addr = try? CellAddress(cleanRef) {
            return Self.numericValue(of: sheet.cells[addr], epoch1904: epoch1904)
        }
        return nil
    }

    private static func unquoteLiteral(_ expr: String?) -> String {
        guard var raw = expr?.trimmingCharacters(in: .whitespacesAndNewlines) else { return "" }
        if raw.hasPrefix("=") { raw.removeFirst() }
        if raw.hasPrefix("\"") && raw.hasSuffix("\"") && raw.count >= 2 {
            return String(raw.dropFirst().dropLast()).replacingOccurrences(of: "\"\"", with: "\"")
        }
        return raw
    }

    private static func compareNumbers(_ v: Double, op: DataValidation.Operator, n1: Double, n2: Double?) -> Bool {
        switch op {
        case .between:
            guard let n2 else { return false }
            return v >= min(n1, n2) && v <= max(n1, n2)
        case .notBetween:
            guard let n2 else { return false }
            return v < min(n1, n2) || v > max(n1, n2)
        case .equal: return abs(v - n1) <= 1e-12
        case .notEqual: return abs(v - n1) > 1e-12
        case .greaterThan: return v > n1
        case .greaterThanOrEqual: return v >= n1 - 1e-12
        case .lessThan: return v < n1
        case .lessThanOrEqual: return v <= n1 + 1e-12
        }
    }

    private static func interpolateColorScale(colors: [String], t: Double) -> String {
        let clamped = min(1.0, max(0.0, t))
        func parseRGB(_ hex: String) -> (Double, Double, Double) {
            let clean = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).uppercased()
            let rgb = clean.count == 8 ? String(clean.dropFirst(2)) : clean
            guard rgb.count == 6, let val = UInt32(rgb, radix: 16) else { return (255, 255, 255) }
            return (Double((val >> 16) & 0xFF), Double((val >> 8) & 0xFF), Double(val & 0xFF))
        }
        if colors.count == 2 {
            let c0 = parseRGB(colors[0]), c1 = parseRGB(colors[1])
            return String(
                format: "%02X%02X%02X",
                Int((c0.0 + (c1.0 - c0.0) * clamped).rounded()),
                Int((c0.1 + (c1.1 - c0.1) * clamped).rounded()),
                Int((c0.2 + (c1.2 - c0.2) * clamped).rounded())
            )
        }
        let c0 = parseRGB(colors[0]), c1 = parseRGB(colors[1]), c2 = parseRGB(colors[2])
        if clamped <= 0.5 {
            let u = clamped * 2.0
            return String(
                format: "%02X%02X%02X",
                Int((c0.0 + (c1.0 - c0.0) * u).rounded()),
                Int((c0.1 + (c1.1 - c0.1) * u).rounded()),
                Int((c0.2 + (c1.2 - c0.2) * u).rounded())
            )
        }
        let u = (clamped - 0.5) * 2.0
        return String(
            format: "%02X%02X%02X",
            Int((c1.0 + (c2.0 - c1.0) * u).rounded()),
            Int((c1.1 + (c2.1 - c1.1) * u).rounded()),
            Int((c1.2 + (c2.2 - c1.2) * u).rounded())
        )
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
        case .dashed, .dashDot, .dashDotDot: (lineWidth, dash) = (0.75, .dash)
        case .thin: (lineWidth, dash) = (0.75, .solid)
        case .medium: (lineWidth, dash) = (1.5, .solid)
        case .mediumDashed, .mediumDashDot, .mediumDashDotDot, .slantDashDot:
            (lineWidth, dash) = (1.5, .dash)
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
