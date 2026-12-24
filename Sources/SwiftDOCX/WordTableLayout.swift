import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Table Style Cascade, Borderless Tables and Table-Cell Footnote Layout

struct WordTableCellCascadeInput {
    let rowIdx: Int
    let totalRows: Int
    let isHeaderRow: Bool
    let colStart: Int
    let colEnd: Int
    let totalCols: Int
}

struct WordTableStyleCascade {
    let table: WordTable
    let tableStyle: WordResolvedTableStyle?
    let outerTop: WordBorder?
    let outerBottom: WordBorder?
    let outerLeft: WordBorder?
    let outerRight: WordBorder?
    let insideH: WordBorder?
    let insideV: WordBorder?
    let defaultPadding: WordCellPadding

    init(table: WordTable, resolvedStyles: WordResolvedStyleSheet) {
        self.table = table
        // The model does not name the grid style, which most tables have and saving gives to new ones.
        let source = table.source.value?.properties("tblPr").first { $0.localName == "tblStyle" }
        let unnamedID = table.source.value == nil ? "TableGrid" : source?.attribute(localName: "val")
        let token = table.source.value?.token
        let style = resolvedStyles.resolvedTableStyle(for: table.styleID, readBy: token)
            ?? resolvedStyles.resolvedTableStyle(for: unnamedID, readBy: token)
        self.tableStyle = style
        self.defaultPadding = table.cellPadding
            ?? style?.cellPadding
            ?? style?.baseCondition.padding
            ?? .wordDefault

        let explicit = table.borders
        if let style {
            if !table.hasBorders && explicit == nil {
                outerTop = nil
                outerBottom = nil
                outerLeft = nil
                outerRight = nil
                insideH = nil
                insideV = nil
            } else {
                let styleB = style.borders ?? style.baseCondition.borders
                outerTop = Self.activeBorder(explicit?.top ?? styleB?.top)
                outerBottom = Self.activeBorder(explicit?.bottom ?? styleB?.bottom)
                outerLeft = Self.activeBorder(explicit?.left ?? styleB?.left)
                outerRight = Self.activeBorder(explicit?.right ?? styleB?.right)
                insideH = Self.activeBorder(explicit?.insideHorizontal ?? styleB?.insideHorizontal)
                insideV = Self.activeBorder(explicit?.insideVertical ?? styleB?.insideVertical)
            }
        } else {
            let fallbackGrid = table.hasBorders
                ? WordBorder(style: .single, width: 0.5, color: nil)
                : nil
            outerTop = Self.activeBorder(explicit?.top ?? fallbackGrid)
            outerBottom = Self.activeBorder(explicit?.bottom ?? fallbackGrid)
            outerLeft = Self.activeBorder(explicit?.left ?? fallbackGrid)
            outerRight = Self.activeBorder(explicit?.right ?? fallbackGrid)
            insideH = Self.activeBorder(explicit?.insideHorizontal ?? fallbackGrid)
            insideV = Self.activeBorder(explicit?.insideVertical ?? fallbackGrid)
        }
    }

    private static func activeBorder(_ border: WordBorder?) -> WordBorder? {
        guard let border else { return nil }
        return (border.style == .none || border.width <= 0) ? nil : border
    }

    func resolveCondition(for pos: WordTableCellCascadeInput) -> WordResolvedTableCondition {
        guard let style = tableStyle else { return WordResolvedTableCondition() }
        var cond = style.baseCondition
        if cond.shadingColor == nil { cond.shadingColor = style.shadingColor }

        let look = table.tableLook
        let isFirstRow = pos.rowIdx == 0 && (look.firstRow || pos.isHeaderRow)
        let isLastRow = pos.rowIdx == pos.totalRows - 1 && pos.totalRows > 1 && look.lastRow
        let isFirstCol = pos.colStart == 0 && look.firstColumn
        let isLastCol = pos.colEnd == pos.totalCols && pos.totalCols > 1 && look.lastColumn

        applyBandingConditions(
            pos: pos,
            style: style,
            isFirstRow: isFirstRow,
            isLastRow: isLastRow,
            isFirstCol: isFirstCol,
            isLastCol: isLastCol,
            into: &cond
        )
        applyEdgeAndCornerConditions(
            style: style,
            isFirstRow: isFirstRow,
            isLastRow: isLastRow,
            isFirstCol: isFirstCol,
            isLastCol: isLastCol,
            into: &cond
        )
        return cond
    }

    private func applyBandingConditions(
        pos: WordTableCellCascadeInput,
        style: WordResolvedTableStyle,
        isFirstRow: Bool,
        isLastRow: Bool,
        isFirstCol: Bool,
        isLastCol: Bool,
        into cond: inout WordResolvedTableCondition
    ) {
        let look = table.tableLook
        if !look.noVBand && !isFirstCol && !isLastCol {
            let colOffset = (look.firstColumn && style.conditions[.firstCol] != nil) ? 1 : 0
            let bandIdx = max(0, pos.colStart - colOffset) / max(1, style.colBandSize ?? 1)
            let key: WordTableStyleConditionType = (bandIdx % 2 == 0) ? .band1Vert : .band2Vert
            if let c = style.conditions[key] { cond.merge(from: c) }
        }
        if !look.noHBand && !isFirstRow && !isLastRow {
            let rowOffset = (look.firstRow && style.conditions[.firstRow] != nil) ? 1 : 0
            let bandIdx = max(0, pos.rowIdx - rowOffset) / max(1, style.rowBandSize ?? 1)
            let key: WordTableStyleConditionType = (bandIdx % 2 == 0) ? .band1Horz : .band2Horz
            if let c = style.conditions[key] { cond.merge(from: c) }
        }
    }

    private func applyEdgeAndCornerConditions(
        style: WordResolvedTableStyle,
        isFirstRow: Bool,
        isLastRow: Bool,
        isFirstCol: Bool,
        isLastCol: Bool,
        into cond: inout WordResolvedTableCondition
    ) {
        if isFirstCol, let c = style.conditions[.firstCol] { cond.merge(from: c) }
        if isLastCol, let c = style.conditions[.lastCol] { cond.merge(from: c) }
        if isFirstRow, let c = style.conditions[.firstRow] { cond.merge(from: c) }
        if isLastRow, let c = style.conditions[.lastRow] { cond.merge(from: c) }

        if isFirstRow && isFirstCol, let c = style.conditions[.nwCell] { cond.merge(from: c) }
        if isFirstRow && isLastCol, let c = style.conditions[.neCell] { cond.merge(from: c) }
        if isLastRow && isFirstCol, let c = style.conditions[.swCell] { cond.merge(from: c) }
        if isLastRow && isLastCol, let c = style.conditions[.seCell] { cond.merge(from: c) }
    }
}

// MARK: - WordFlow Table Layout

extension WordFlow {
    /// What a cell needs to lay its blocks out, possibly several times with different page heights.
    private struct CellContent {
        let blocks: [WordBlock]
        let width: Double
        let direction: WordTextDirection?
        let textStyle: [WordResolvedStyle]
        /// List counts before the cell.
        let counters: WordListCounters

        var isVertical: Bool {
            direction == .topToBottomRightToLeft || direction == .bottomToTopLeftToRight
        }
    }

    private struct CellSlice {
        let column: Int
        let x: Double
        let width: Double
        let padding: WordCellPadding
        let verticalAlignment: WordVerticalAlignment
        let fill: OfficeFillStyle
        let borders: WordBorders
        let content: CellContent
        let merge: WordVerticalMerge?
        /// The cell's content per page chunk; empty for cells that belong to a vertical merge.
        var chunks: [WordColumn]
        /// Height of the line above the row, below which the content starts.
        var ruleAbove = 0.0

        var verticalPadding: Double { ruleAbove + padding.top + padding.bottom }
    }

    /// A vertically merged cell whose rows are being placed.
    private struct OpenMerge {
        let slice: CellSlice
        let lastRow: Int
        var bottomBorder: WordBorder?
        /// Top edge and height of the rows covered so far on the current page.
        var top: Double
        var height = 0.0
        /// Content heights already filled on earlier pages.
        var filledPages: [Double] = []
        /// Where its elements go among the page's, so that text keeps its reading order.
        var elementIndex: Int
    }

    /// Rows that have to stand on one page with the row below them.
    private struct KeptRows {
        /// The layout above the first of them; empty if they cannot go anywhere.
        let start: [WordFlow]
        let merges: [Int: OpenMerge]
        let hasPendingHeader: Bool
        let index: Int
        let column: Int
    }

    private struct TableGeometry {
        var x: Double
        let columnWidths: [Double]
        let cascade: WordTableStyleCascade
        /// Per row and grid column: the last row of the vertical merge starting there.
        let mergeEnds: [[Int: Int]]
        /// Heights of the lines above each row, and of the one below the last. Word makes room for them.
        var rules: [Double] = []
    }

    mutating func compose(_ table: WordTable) throws {
        guard let geometry = try makeGeometry(table) else { return }
        skipAreas(from: geometry.x, to: geometry.x + geometry.columnWidths.reduce(0, +))
        try compose(table, geometry: geometry)
    }

    /// Lays out a table from the left edge, whatever its alignment, and returns its width.
    mutating func composeAtEdge(_ table: WordTable) throws -> Double? {
        guard var geometry = try makeGeometry(table) else { return nil }
        let tableWidth = geometry.columnWidths.reduce(0, +)
        geometry.x = table.isRightToLeft ? width - tableWidth : 0
        try compose(table, geometry: geometry)
        return tableWidth
    }

    private mutating func compose(_ table: WordTable, geometry: TableGeometry) throws {
        let headerCount = table.rows.prefix { $0.isHeader }.count
        var header = WordColumn()
        var firstRow = 0
        if headerCount > 0, headerCount < table.rows.count {
            var sub = self
            sub.completed = []
            sub.completedElementCount = 0
            sub.current = WordColumn()
            sub.currentFootnoteSet = []
            sub.leadingPageHeights = []
            sub.spacing = 0
            try sub.composeRows(0..<headerCount, of: table, geometry: geometry, header: WordColumn())
            // A header taking up most of the page is not repeated.
            if sub.completed.isEmpty, sub.current.height < activeColumnMaxHeight * 0.65 {
                header = sub.current
                counters = sub.counters
                firstRow = headerCount
            } else if sub.completed.isEmpty, !isAtTop {
                // It stays together with the row below it all the same.
                let needed = sub.current.height + (table.rows[headerCount].height ?? 0)
                if current.height + spacing + needed > effectiveColumnLimit(adding: []) { try nextColumn() }
            }
        }
        try composeRows(firstRow..<table.rows.count, of: table, geometry: geometry, header: header)
        current.height += geometry.rules[table.rows.count]
        spacing = 0
    }

    private func makeGeometry(_ table: WordTable) throws -> TableGeometry? {
        let maxColumns = 256
        var count = table.columnWidths.count
        for row in table.rows {
            var columns = row.gridBefore
            for cell in row.cells {
                guard cell.columnSpan <= maxColumns - columns else {
                    throw OfficeError.sceneTooComplex
                }
                columns += cell.columnSpan
            }
            count = max(count, columns)
        }
        guard count > 0 else { return nil }
        guard count <= maxColumns, height > 8 else { throw OfficeError.sceneTooComplex }

        let explicit = table.columnWidths
        let valid = explicit.count == count && explicit.allSatisfy { $0.isFinite && $0 > 0 }
        let total = valid ? explicit.reduce(0, +) : 0
        // Word keeps the columns of the file where they are wider than the text. A table can have 22 inches.
        let factor = total > 0 ? min(1, 1_584 / total) : 1
        let widths = valid && total.isFinite
            ? explicit.map { $0 * factor }
            : Array(repeating: width / Double(count), count: count)

        let slack = width - widths.reduce(0, +)
        let indent = table.source.value?.firstChild("tblPr")?.firstChild(localName: "tblInd")
        let cascade = WordTableStyleCascade(table: table, resolvedStyles: resolvedStyles)
        // Until Word 2010 the text of the first column stands where the text of the page does. Since then the edge does.
        let firstPadding = table.rows.first?.cells.first?.padding ?? cascade.defaultPadding
        let outdent = resolvedStyles.layout.compatibilityMode < 15 ? firstPadding.left : 0
        let x: Double = switch table.alignment {
        case .center: slack / 2
        case .right: slack
        default: (indent?.attribute(localName: "type") == "pct" ? 0 : indent?.points("w") ?? 0) - outdent
        }

        // Walk upwards so that each `restart` knows how far the `continue` cells below it reach.
        var mergeEnds = Array(repeating: [Int: Int](), count: table.rows.count)
        var reach: [Int: Int] = [:]
        for index in table.rows.indices.reversed() {
            var next: [Int: Int] = [:]
            var column = table.rows[index].gridBefore
            for cell in table.rows[index].cells {
                switch cell.verticalMerge {
                case .continue: next[column] = reach[column] ?? index
                case .restart: mergeEnds[index][column] = reach[column] ?? index
                case nil: break
                }
                column += cell.columnSpan
            }
            reach = next
        }
        var geometry = TableGeometry(
            x: x, columnWidths: widths, cascade: cascade, mergeEnds: mergeEnds
        )
        geometry.rules = ruleHeights(of: table, geometry: geometry)
        return geometry
    }

    private func ruleHeights(of table: WordTable, geometry: TableGeometry) -> [Double] {
        var rules = Array(repeating: 0.0, count: table.rows.count + 1)
        for (index, row) in table.rows.enumerated() {
            var column = min(geometry.columnWidths.count, row.gridBefore)
            for cell in row.cells {
                let end = min(geometry.columnWidths.count, column + cell.columnSpan)
                let (_, borders) = look(of: cell, in: row, at: index, columns: column..<end, geometry: geometry)
                if cell.verticalMerge != .continue { rules[index] = max(rules[index], WordBorder.thickness(borders.top)) }
                if geometry.mergeEnds[index][column] ?? index == index {
                    rules[index + 1] = max(rules[index + 1], WordBorder.thickness(borders.bottom))
                }
                column = end
            }
        }
        return rules
    }

    /// What the table style and its borders give a cell.
    private func look(
        of cell: WordTableCell, in row: WordTableRow, at index: Int, columns: Range<Int>, geometry: TableGeometry
    ) -> (condition: WordResolvedTableCondition, borders: WordBorders) {
        let (rowCount, columnCount) = (geometry.mergeEnds.count, geometry.columnWidths.count)
        let condition = geometry.cascade.resolveCondition(for: WordTableCellCascadeInput(
            rowIdx: index, totalRows: rowCount, isHeaderRow: row.isHeader,
            colStart: columns.lowerBound, colEnd: columns.upperBound, totalCols: columnCount
        ))
        return (condition, resolveCellBorders(
            cell: cell, condBorders: condition.borders, rowIdx: index, isLastRow: index == rowCount - 1,
            colStart: columns.lowerBound, colEnd: columns.upperBound, colCount: columnCount, cascade: geometry.cascade
        ))
    }

    private mutating func composeRows(
        _ range: Range<Int>,
        of table: WordTable,
        geometry: TableGeometry,
        header: WordColumn
    ) throws {
        var merges: [Int: OpenMerge] = [:]
        var pendingHeader = header.height > 0
        var kept: KeptRows?
        var index = range.lowerBound
        while index < range.upperBound {
            let row = table.rows[index]
            // LibreOffice found in documents of Word that the first paragraph decides for the whole row.
            let keepsWithNext = depth == 0 && index + 1 < range.upperBound
                && row.cells.first?.blocks.first.map(self.keepsWithNext) == true
            if keepsWithNext, kept == nil {
                kept = KeptRows(
                    start: isAtTop ? [] : [self], merges: merges, hasPendingHeader: pendingHeader, index: index, column: completed.count
                )
            }
            let startCounters = counters
            let footnotes = Self.collectRowFootnotes(row) + (pendingHeader ? header.footnoteIDs : [])
            let freshPage = max(16, height - header.height - noteHeightOnNextPage(footnotes))
            func slices(pageHeights: [Double]) throws -> [CellSlice] {
                try makeSlices(
                    row, at: index, of: table, geometry: geometry, openMerges: Set(merges.keys),
                    pageHeights: pageHeights, height: freshPage
                )
            }
            var cells = try slices(pageHeights: [])

            var room: Double {
                effectiveColumnLimit(adding: footnotes) - current.height - spacing - (pendingHeader ? header.height : 0)
            }
            let needed = try rowHeight(row, cells: cells, merges: merges, index: index, room: .infinity)
            let isSingle = cells.allSatisfy { $0.chunks.count <= 1 }
            // At the top of a column, `spacing` is what an object above the table takes.
            if !isAtTop || spacing > 0, !isSingle || needed.height > room + 0.01 {
                // Word breaks a row across pages by default, as long as every cell gets a line in.
                counters = startCounters
                let split = row.keepsTogether || row.isExactHeight || room < 8 ? nil : try slices(pageHeights: [room])
                let grows = isSingle && cells.allSatisfy { $0.merge != nil || $0.chunks[0].height + $0.verticalPadding <= room }
                if let split, split.allSatisfy({ slice in
                    slice.merge != nil || (slice.chunks[0].height + slice.verticalPadding <= room + 0.01
                        && (slice.chunks[0].height > 0 || slice.chunks.count == 1))
                }), split.contains(where: { $0.chunks.count > 1 }) || (grows && !merges.isEmpty && needed.isDrivenByMerge) {
                    cells = split
                } else {
                    if let rows = kept, let start = rows.start.first, rows.index < index, rows.column == completed.count {
                        // The rows above belong to the one that does not fit, so all of them go to the next page.
                        (self, merges, index) = (start, rows.merges, rows.index)
                        try breakTable(merges: &merges, header: rows.hasPendingHeader ? WordColumn() : header, geometry: geometry)
                        pendingHeader = rows.hasPendingHeader
                        kept = KeptRows(start: [], merges: [:], hasPendingHeader: false, index: index, column: completed.count)
                        continue
                    }
                    try breakTable(merges: &merges, header: header, geometry: geometry)
                    pendingHeader = false
                    counters = startCounters
                    cells = try slices(pageHeights: [])
                }
            }
            firstTableColumn = firstTableColumn ?? completed.count
            if pendingHeader {
                pendingHeader = false
                try placeDirectly(header)
            }
            for cell in cells where cell.merge == .restart {
                merges[cell.column] = OpenMerge(
                    slice: cell,
                    // A repeated header ends the merges that would reach into the body.
                    lastRow: min(range.upperBound - 1, geometry.mergeEnds[index][cell.column] ?? index),
                    bottomBorder: cell.borders.bottom, top: current.height + spacing, elementIndex: current.elements.count
                )
            }
            for cell in cells where cell.merge == .continue {
                merges[cell.column]?.bottomBorder = cell.borders.bottom
            }
            try placeRow(row, index: index, cells: cells, merges: &merges, header: header, geometry: geometry, footnotes: footnotes)
            if !keepsWithNext { kept = nil }
            index += 1
        }
    }

    /// Places one row, continuing it on further pages while any cell has content left.
    private mutating func placeRow(
        _ row: WordTableRow,
        index: Int,
        cells: [CellSlice],
        merges: inout [Int: OpenMerge],
        header: WordColumn,
        geometry: TableGeometry,
        footnotes: [Int]
    ) throws {
        let chunkCount = max(1, cells.map(\.chunks.count).max() ?? 1)
        var chunk = 0
        while true {
            let room = max(16, effectiveColumnLimit(adding: footnotes) - current.height - spacing)
            let size = try rowHeight(row, cells: cells, merges: merges, index: index, chunk: chunk, room: room)
            var fragment = WordColumn(height: size.height)
            for cell in cells {
                if cell.merge == nil {
                    draw(
                        cell, content: cell.chunks.indices.contains(chunk) ? cell.chunks[chunk] : nil,
                        borders: cell.borders, height: size.height, into: &fragment
                    )
                } else if cell.merge == .restart, chunk == 0 {
                    // The note goes with the page its cell starts on.
                    fragment.footnoteIDs += Self.collectFootnotes(in: cell.content.blocks)
                    merges[cell.column]?.elementIndex += fragment.elements.count
                }
            }
            for column in merges.keys { merges[column]?.height += size.height }
            try placeDirectly(fragment)
            chunk += 1
            guard chunk < chunkCount || size.leavesMergedContent else { break }
            try breakTable(merges: &merges, header: header, geometry: geometry)
        }
        for column in merges.keys.sorted() {
            guard let merge = merges[column], merge.lastRow <= index else { continue }
            merges[column] = nil
            try close(merge, others: &merges)
        }
        if merges.isEmpty { endRow() }
    }

    /// Ends the page in the middle of the table: merged cells get the part that fits, then go on below.
    private mutating func breakTable(
        merges: inout [Int: OpenMerge],
        header: WordColumn,
        geometry: TableGeometry
    ) throws {
        for column in merges.keys.sorted() {
            guard let merge = merges[column], merge.height > 0 else { continue }
            try close(merge, others: &merges)
            merges[column]?.filledPages.append(max(2, merge.height - merge.slice.verticalPadding))
        }
        try nextColumn()
        if header.height > 0 { try placeDirectly(header) }
        for column in merges.keys {
            merges[column]?.top = current.height
            merges[column]?.height = 0
            merges[column]?.elementIndex = current.elements.count
        }
    }

    /// Height of one chunk of a row. A merged cell ending here stretches the row to what its content
    /// still needs, up to `room`.
    private func rowHeight(
        _ row: WordTableRow,
        cells: [CellSlice],
        merges: [Int: OpenMerge],
        index: Int,
        chunk: Int = 0,
        room: Double
    ) throws -> (height: Double, isDrivenByMerge: Bool, leavesMergedContent: Bool) {
        // The line above a row is part of an exact height, but comes on top of one that is only a minimum.
        if row.isExactHeight, let exact = row.height { return (exact, false, false) }
        let rule = cells.first?.ruleAbove ?? 0
        let tallest = cells.map { cell -> Double in
            cell.chunks.indices.contains(chunk) ? cell.chunks[chunk].height + cell.verticalPadding : 0
        }.max() ?? 0
        var height = max(tallest, chunk == 0 ? min((row.height ?? 0) + rule, room) : 0)
        if tallest == 0, row.height == nil { height = max(height, 14) }
        var isDrivenByMerge = false
        var leavesContent = false
        for merge in merges.values where merge.lastRow == index {
            let content = try remainingContent(of: merge)
            let needed = content + (content > 0 ? merge.slice.verticalPadding : 0) - merge.height
            guard needed > height else { continue }
            isDrivenByMerge = true
            leavesContent = leavesContent || needed > room + 0.01
            height = max(height, min(needed, room))
        }
        return (min(height, max(room, tallest)), isDrivenByMerge, leavesContent)
    }

    private func remainingContent(of merge: OpenMerge) throws -> Double {
        let chunks = try layOut(merge.slice.content, pageHeights: merge.filledPages, height: self.height).columns
        return chunks.dropFirst(merge.filledPages.count).reduce(0) { $0 + $1.height }
    }

    /// Draws a merged cell over the rows it covers on this page.
    private mutating func close(_ merge: OpenMerge, others: inout [Int: OpenMerge]) throws {
        guard merge.height > 0 else { return }
        let slice = merge.slice
        let heights = merge.filledPages + [max(2, merge.height - slice.verticalPadding)]
        let chunks = try layOut(slice.content, pageHeights: heights, height: self.height).columns
        let page = merge.filledPages.count
        var borders = slice.borders
        borders.bottom = merge.bottomBorder
        var fragment = WordColumn(height: merge.height)
        draw(
            slice, content: chunks.indices.contains(page) ? chunks[page] : nil,
            borders: borders, height: merge.height, into: &fragment
        )
        current.backgroundElements += fragment.backgroundTranslated(x: 0, y: merge.top)
        current.elements.insert(contentsOf: fragment.translated(x: 0, y: merge.top), at: merge.elementIndex)
        for (column, other) in others where other.elementIndex > merge.elementIndex
            || (other.elementIndex == merge.elementIndex && column > merge.slice.column) {
            others[column]?.elementIndex += fragment.elements.count
        }
    }

    private static func collectRowFootnotes(_ row: WordTableRow) -> [Int] {
        collectFootnotes(in: row.cells.flatMap(\.blocks))
    }

    private static func collectFootnotes(in blocks: [WordBlock]) -> [Int] {
        var ids: [Int] = []
        WordNoteNumbers.visitReferences(in: blocks) { reference in
            if case .footnoteReference(let note) = reference, !ids.contains(note.id) { ids.append(note.id) }
        }
        return ids
    }

    /// Lays a cell's content out in pages of `pageHeights`, then of `height`.
    private func layOut(
        _ content: CellContent,
        pageHeights: [Double],
        height: Double,
        isBelowRows: Bool = false
    ) throws -> (columns: [WordColumn], counters: WordListCounters) {
        var flow = WordFlow(
            width: content.isVertical ? max(2, height) : content.width,
            fullPageTextWidth: fullPageTextWidth,
            height: content.isVertical ? content.width : max(2, height),
            leadingPageHeights: content.isVertical ? [] : pageHeights,
            depth: depth + 1,
            resolvedStyles: resolvedStyles,
            numberingMap: numberingMap,
            noteNumbers: noteNumbers,
            defaultCellTextDirection: content.direction,
            fieldContext: fieldContext,
            linePitch: resolvedStyles.layout.gridAppliesInTables ? linePitch : nil,
            isInCell: true,
            tableStyle: content.textStyle,
            counters: content.counters
        )
        flow.fieldContext.columnsPerPage = 1
        // What does not fit into the rest of a page can go to the next one as a whole.
        if isBelowRows { flow.spacingAbove = 0 }
        try flow.composeCell(content.blocks)
        var columns = flow.completed + [flow.current]
        if content.isVertical {
            columns = Self.applyVerticalTextDirection(
                to: columns,
                direction: content.direction == .bottomToTopLeftToRight ? .rotate270 : .eastAsianVertical
            )
        }
        return (columns, flow.counters)
    }

    private mutating func makeSlices(
        _ row: WordTableRow,
        at index: Int,
        of table: WordTable,
        geometry: TableGeometry,
        openMerges: Set<Int>,
        pageHeights: [Double],
        height: Double
    ) throws -> [CellSlice] {
        let columnCount = geometry.columnWidths.count
        var slices: [CellSlice] = []
        var column = min(columnCount, row.gridBefore)
        var x = geometry.x + geometry.columnWidths[..<column].reduce(0, +)
        for cell in row.cells {
            let end = min(columnCount, column + cell.columnSpan)
            let cellWidth = geometry.columnWidths[column..<end].reduce(0, +)
            let (condition, borders) = look(of: cell, in: row, at: index, columns: column..<end, geometry: geometry)
            let padding = cell.padding ?? condition.padding ?? geometry.cascade.defaultPadding
            let content = CellContent(
                blocks: cell.blocks,
                width: max(1, cellWidth - padding.left - padding.right),
                direction: cell.textDirection ?? defaultCellTextDirection,
                textStyle: condition.text,
                counters: counters
            )
            // A merge of a single row is an ordinary cell, a continuation without a start an empty one.
            let spansRows = switch cell.verticalMerge {
            case .restart: geometry.mergeEnds[index][column] != index
            case .continue: openMerges.contains(column)
            case nil: false
            }
            var chunks: [WordColumn] = spansRows ? [] : [WordColumn()]
            if cell.verticalMerge != .continue {
                let vertical = geometry.rules[index] + padding.top + padding.bottom
                let result = try layOut(
                    content, pageHeights: spansRows ? [] : pageHeights.map { max(2, $0 - vertical) },
                    height: max(2, height - vertical), isBelowRows: !spansRows && !pageHeights.isEmpty
                )
                counters = result.counters
                if !spansRows { chunks = result.columns }
            }
            let fillColor = cell.backgroundColor ?? condition.shadingColor
            slices.append(CellSlice(
                column: column, x: table.isRightToLeft ? width - x - cellWidth : x, width: cellWidth, padding: padding,
                verticalAlignment: cell.verticalAlignment ?? condition.verticalAlignment ?? .top,
                fill: fillColor.map { .solid($0) } ?? .none,
                borders: borders.mirrored(table.isRightToLeft),
                content: content, merge: spansRows ? cell.verticalMerge : nil, chunks: chunks, ruleAbove: geometry.rules[index]
            ))
            x += cellWidth
            column = end
        }
        return slices
    }

    private func resolveCellBorders(
        cell: WordTableCell,
        condBorders: WordBorders?,
        rowIdx: Int,
        isLastRow: Bool,
        colStart: Int,
        colEnd: Int,
        colCount: Int,
        cascade: WordTableStyleCascade
    ) -> WordBorders {
        if let explicit = cell.borders, cascade.table.borders == nil && cascade.tableStyle == nil {
            return explicit
        }
        return WordBorders(
            top: cell.borders?.top ?? condBorders?.top ?? (rowIdx == 0 ? cascade.outerTop : cascade.insideH),
            bottom: cell.borders?.bottom ?? condBorders?.bottom ?? (isLastRow ? cascade.outerBottom : cascade.insideH),
            left: cell.borders?.left ?? condBorders?.left ?? (colStart == 0 ? cascade.outerLeft : cascade.insideV),
            right: cell.borders?.right ?? condBorders?.right
                ?? (colEnd == colCount ? cascade.outerRight : cascade.insideV)
        )
    }

    /// Adds a cell's fill, content and borders to `fragment`, whose origin is the top left of the table row.
    private func draw(
        _ cell: CellSlice,
        content: WordColumn?,
        borders: WordBorders,
        height: Double,
        into fragment: inout WordColumn
    ) {
        let top = Self.borderStroke(borders.top)
        let bottom = Self.borderStroke(borders.bottom)
        let left = Self.borderStroke(borders.left)
        let right = Self.borderStroke(borders.right)
        let isUniform = top == bottom && bottom == left && left == right
        if cell.fill != .none || (isUniform && top != nil) {
            fragment.elements.append(.shape(AutoShape(
                .rectangle, frame: .pt(x: cell.x, y: 0, width: cell.width, height: height),
                fill: cell.fill, stroke: isUniform ? top : nil
            )))
        }

        if let content {
            let free = max(0, height - cell.verticalPadding - content.height)
            let top = cell.ruleAbove + cell.padding.top
            let y: Double = switch cell.verticalAlignment {
            case .top: top
            case .center: top + free / 2
            case .bottom: top + free
            }
            fragment.backgroundElements += content.backgroundTranslated(x: cell.x + cell.padding.left, y: y)
            fragment.elements += content.translated(x: cell.x + cell.padding.left, y: y)
            for id in content.footnoteIDs where !fragment.footnoteIDs.contains(id) { fragment.footnoteIDs.append(id) }
        }

        guard !isUniform else { return }
        func edge(_ stroke: OfficeStrokeStyle?, _ frame: OfficeFrame) {
            guard let stroke else { return }
            fragment.elements.append(.connector(Connector(frame: frame, stroke: stroke)))
        }
        edge(top, .pt(x: cell.x, y: 0, width: cell.width, height: 0))
        edge(bottom, .pt(x: cell.x, y: height, width: cell.width, height: 0))
        edge(left, .pt(x: cell.x, y: 0, width: 0, height: height))
        edge(right, .pt(x: cell.x + cell.width, y: 0, width: 0, height: height))
    }

    private static func borderStroke(_ border: WordBorder?) -> OfficeStrokeStyle? {
        guard let border, border.style != .none, border.width > 0 else { return nil }
        let dash: LineDash = switch border.style {
        case .dashed: .dash
        case .dotted: .dot
        default: .solid
        }
        return OfficeStrokeStyle(
            width: .pt(max(0.5, border.width)),
            color: border.color ?? .black,
            dash: dash
        )
    }

    private static func applyVerticalTextDirection(
        to columns: [WordColumn],
        direction: TextDirection
    ) -> [WordColumn] {
        columns.map { col in
            var copy = col
            copy.elements = col.elements.map { el in
                guard case .textBox(var box) = el else { return el }
                box.text.direction = direction
                return .textBox(box)
            }
            return copy
        }
    }
}

private extension WordBorders {
    /// In a table that runs from right to left, the left side is where rows start.
    func mirrored(_ isMirrored: Bool) -> WordBorders {
        var result = self
        if isMirrored { (result.left, result.right) = (right, left) }
        return result
    }
}
