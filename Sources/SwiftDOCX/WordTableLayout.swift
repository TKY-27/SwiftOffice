import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Table Style Cascade, Borderless Tables & Table-Cell Footnote Layout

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
        let style = resolvedStyles.resolvedTableStyle(for: table.styleID)
        self.tableStyle = style
        self.defaultPadding = table.cellPadding
            ?? style?.cellPadding
            ?? style?.baseCondition.padding
            ?? WordCellPadding(top: 3, bottom: 3, left: 4, right: 4)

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
                ? WordBorder(style: .single, widthPt: 0.5, colorHex: nil)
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
        return (border.style == .none || border.widthPt <= 0) ? nil : border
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

    static func applyConditionToBlocks(
        _ blocks: [WordBlock],
        condition: WordResolvedTableCondition
    ) -> [WordBlock] {
        let hasTextOverrides = condition.bold != nil || condition.italic != nil
            || condition.color != nil || condition.fontSize != nil
            || condition.fontName != nil || condition.eastAsianFontName != nil
            || condition.alignment != nil
        guard hasTextOverrides else { return blocks }

        return blocks.map { block in
            guard case .paragraph(var para) = block else { return block }
            if para.alignment == nil, let align = condition.alignment {
                para.alignment = align
            }
            para.content = para.content.map { inline in
                guard case .text(var run) = inline else { return inline }
                if condition.bold == true { run.format.bold = true }
                if condition.italic == true { run.format.italic = true }
                if run.format.color == nil, let col = condition.color { run.format.color = col }
                if run.format.fontSize == nil, let sz = condition.fontSize { run.format.fontSize = sz }
                if run.format.fontName == nil, let fn = condition.fontName { run.format.fontName = fn }
                if run.format.eastAsianFontName == nil, let ea = condition.eastAsianFontName {
                    run.format.eastAsianFontName = ea
                }
                return .text(run)
            }
            return .paragraph(para)
        }
    }
}

// MARK: - WordFlow Table Layout

extension WordFlow {
    private struct ActiveMergedStyle {
        let fill: FillStyle
        let left: WordBorder?
        let right: WordBorder?
        let bottom: WordBorder?
    }

    private struct MergedPageOrigin {
        let bgElementIndex: Int?
        let leftBorderIndex: Int?
        let rightBorderIndex: Int?
        let bottomBorderIndex: Int?
    }

    private struct CellLayoutSlice {
        let index: Int
        let colEnd: Int
        let x: Double
        let width: Double
        let pad: WordCellPadding
        let vAlign: WordVerticalAlignment
        let textDir: WordTextDirection?
        let fill: FillStyle
        let resolvedBorders: WordBorders
        let styledBlocks: [WordBlock]
        var columns: [WordColumn]
    }

    mutating func compose(_ table: WordTable) throws {
        let maxColumns = 256
        var count = table.columnWidths.count
        for row in table.rows {
            var columns = 0
            for cell in row.cells {
                guard cell.columnSpan > 0, cell.columnSpan <= maxColumns - columns else {
                    throw OfficeExportError.sceneTooComplex
                }
                columns += cell.columnSpan
            }
            count = max(count, columns)
        }
        guard count > 0 else { return }
        guard count <= maxColumns, height > 8 else { throw OfficeExportError.sceneTooComplex }

        let explicit = table.columnWidths
        let valid = explicit.count == count && explicit.allSatisfy { $0.isFinite && $0 > 0 }
        let total = valid ? explicit.reduce(0, +) : 0
        let factor = total > 0 ? min(1, width / total) : 1
        let widths = valid && total.isFinite
            ? explicit.map { $0 * factor }
            : Array(repeating: width / Double(count), count: count)

        let cascade = WordTableStyleCascade(table: table, resolvedStyles: resolvedStyles)
        var headers = WordColumn()
        var heading = true
        var pendingInitialHeader = false
        var activeMerges: [Int: ActiveMergedStyle] = [:]
        var mergeOrigins: [Int: MergedPageOrigin] = [:]

        let totalRows = table.rows.count
        for (rowIdx, row) in table.rows.enumerated() {
            let isLastRow = rowIdx == totalRows - 1
            if !row.isHeader { heading = false }
            let curMaxH = activeColumnMaxHeight
            let effectiveHeaderH = headers.height < curMaxH * 0.65 ? headers.height : 0
            let rowFnReserve = heading ? 0 : max(reservedFootnoteHeight, footnoteHeight(for: Self.collectRowFootnotes(row)))
            let available = max(16, curMaxH - effectiveHeaderH - rowFnReserve)

            var cells = try buildRowCellSlices(
                row: row,
                rowIdx: rowIdx,
                totalRows: totalRows,
                isLastRow: isLastRow,
                colCount: count,
                widths: widths,
                available: available,
                cascade: cascade,
                activeMerges: &activeMerges
            )

            if row.cantSplit {
                try reflowOversizedCantSplitRowIfNeeded(
                    row: row,
                    available: available,
                    cells: &cells
                )
            }

            let chunks = max(1, cells.map { $0.columns.count }.max() ?? 0)
            for chunkIdx in 0..<chunks {
                try emitTableRowChunk(
                    row: row,
                    cells: cells,
                    chunkIdx: chunkIdx,
                    available: available,
                    effectiveHeaderH: effectiveHeaderH,
                    heading: heading,
                    pendingInitialHeader: &pendingInitialHeader,
                    headers: &headers,
                    mergeOrigins: &mergeOrigins
                )
            }
        }
        if pendingInitialHeader && headers.height > 0 {
            try place(headers)
        }
        spacing = 6
    }

    private static func collectRowFootnotes(_ row: WordTableRow) -> [Int] {
        var ids: [Int] = []
        func scanBlocks(_ blocks: [WordBlock]) {
            for block in blocks {
                switch block {
                case .paragraph(let p):
                    for item in p.content {
                        if case .footnoteReference(let id) = item, !ids.contains(id) { ids.append(id) }
                        if case .shape(let s) = item { scanBlocks(s.textBlocks) }
                        if case .revision(let r) = item, r.type == .insertion {
                            scanBlocks([.paragraph(WordParagraph(content: r.content))])
                        }
                    }
                case .table(let t):
                    for r in t.rows { for c in r.cells { scanBlocks(c.blocks) } }
                default:
                    break
                }
            }
        }
        for cell in row.cells { scanBlocks(cell.blocks) }
        return ids
    }

    private func buildRowCellSlices(
        row: WordTableRow,
        rowIdx: Int,
        totalRows: Int,
        isLastRow: Bool,
        colCount: Int,
        widths: [Double],
        available: Double,
        cascade: WordTableStyleCascade,
        activeMerges: inout [Int: ActiveMergedStyle]
    ) throws -> [CellLayoutSlice] {
        var cells: [CellLayoutSlice] = []
        var position = 0
        var x = 0.0
        let cellComposeLimit = row.cantSplit ? max(available, 4_000) : available

        for cell in row.cells {
            let spanCols = max(1, cell.columnSpan)
            let colEnd = min(colCount, position + spanCols)
            let span = widths[position..<colEnd].reduce(0, +)
            let cond = cascade.resolveCondition(for: WordTableCellCascadeInput(
                rowIdx: rowIdx,
                totalRows: totalRows,
                isHeaderRow: row.isHeader,
                colStart: position,
                colEnd: colEnd,
                totalCols: colCount
            ))

            let pad = cell.padding ?? cond.padding ?? cascade.defaultPadding
            let hPad = pad.left + pad.right
            let vPad = pad.top + pad.bottom
            let effectiveDir = cell.textDirection ?? defaultCellTextDirection
            let isVertCell = effectiveDir == .topToBottomRightToLeft || effectiveDir == .bottomToTopLeftToRight
            let styledBlocks = WordTableStyleCascade.applyConditionToBlocks(cell.blocks, condition: cond)

            var flow = WordFlow(
                width: isVertCell ? max(2, available - vPad) : max(1, span - hPad),
                fullPageTextWidth: fullPageTextWidth,
                height: isVertCell ? max(1, span - hPad) : max(2, cellComposeLimit - vPad),
                depth: depth + 1,
                resolvedStyles: resolvedStyles,
                numberingMap: numberingMap,
                footnotesByID: footnotesByID,
                defaultCellTextDirection: effectiveDir,
                fieldContext: fieldContext
            )
            if cell.verticalMerge != .continue {
                try flow.compose(styledBlocks)
            }

            let fillHex = cell.backgroundColor ?? cond.shadingColor
            let fill: FillStyle = fillHex.map { .solid(.hex($0)) }
                ?? (cell.verticalMerge == .continue ? activeMerges[position]?.fill : nil)
                ?? .none

            let resolvedBorders = resolveCellBorders(
                cell: cell,
                condBorders: cond.borders,
                rowIdx: rowIdx,
                isLastRow: isLastRow,
                colStart: position,
                colEnd: colEnd,
                colCount: colCount,
                cascade: cascade,
                activeMerges: activeMerges
            )

            if cell.verticalMerge == .restart {
                activeMerges[position] = ActiveMergedStyle(
                    fill: fill,
                    left: resolvedBorders.left,
                    right: resolvedBorders.right,
                    bottom: resolvedBorders.bottom
                )
            } else if cell.verticalMerge == nil {
                activeMerges[position] = nil
            }

            var builtCols = flow.completed + [flow.current]
            if isVertCell {
                builtCols = Self.applyVerticalTextDirection(
                    to: builtCols,
                    direction: effectiveDir == .bottomToTopLeftToRight ? .rotate270 : .eastAsianVertical
                )
            }

            cells.append(CellLayoutSlice(
                index: position,
                colEnd: colEnd,
                x: x,
                width: span,
                pad: pad,
                vAlign: cell.verticalAlignment ?? cond.verticalAlignment ?? .top,
                textDir: effectiveDir,
                fill: fill,
                resolvedBorders: resolvedBorders,
                styledBlocks: styledBlocks,
                columns: builtCols
            ))
            x += span
            position = colEnd
        }
        return cells
    }

    private func resolveCellBorders(
        cell: WordTableCell,
        condBorders: WordBorders?,
        rowIdx: Int,
        isLastRow: Bool,
        colStart: Int,
        colEnd: Int,
        colCount: Int,
        cascade: WordTableStyleCascade,
        activeMerges: [Int: ActiveMergedStyle]
    ) -> WordBorders {
        let defaultTop = condBorders?.top ?? (rowIdx == 0 ? cascade.outerTop : cascade.insideH)
        let defaultBottom = condBorders?.bottom ?? (isLastRow ? cascade.outerBottom : cascade.insideH)
        let defaultLeft = condBorders?.left ?? (colStart == 0 ? cascade.outerLeft : cascade.insideV)
        let defaultRight = condBorders?.right ?? (colEnd == colCount ? cascade.outerRight : cascade.insideV)

        if cell.verticalMerge == .continue, let inherited = activeMerges[colStart] {
            return WordBorders(
                top: cell.borders?.top ?? defaultTop,
                bottom: cell.borders?.bottom ?? inherited.bottom ?? defaultBottom,
                left: cell.borders?.left ?? inherited.left ?? defaultLeft,
                right: cell.borders?.right ?? inherited.right ?? defaultRight
            )
        }
        if let explicit = cell.borders, cascade.table.borders == nil && cascade.tableStyle == nil {
            return explicit
        }
        return WordBorders(
            top: cell.borders?.top ?? defaultTop,
            bottom: cell.borders?.bottom ?? defaultBottom,
            left: cell.borders?.left ?? defaultLeft,
            right: cell.borders?.right ?? defaultRight
        )
    }

    private func reflowOversizedCantSplitRowIfNeeded(
        row: WordTableRow,
        available: Double,
        cells: inout [CellLayoutSlice]
    ) throws {
        let singleChunkH = cells.compactMap { slice -> Double? in
            guard let first = slice.columns.first else { return nil }
            return first.height + slice.pad.top + slice.pad.bottom
        }.max() ?? 0
        guard singleChunkH > available else { return }

        for idx in cells.indices {
            let slice = cells[idx]
            let model = row.cells[idx]
            var subFlow = WordFlow(
                width: max(1, slice.width - slice.pad.left - slice.pad.right),
                fullPageTextWidth: fullPageTextWidth,
                height: max(2, available - slice.pad.top - slice.pad.bottom),
                depth: depth + 1,
                resolvedStyles: resolvedStyles,
                numberingMap: numberingMap,
                footnotesByID: footnotesByID,
                defaultCellTextDirection: slice.textDir,
                fieldContext: fieldContext
            )
            if model.verticalMerge != .continue {
                try subFlow.compose(slice.styledBlocks)
            }
            cells[idx].columns = subFlow.completed + [subFlow.current]
        }
    }

    private mutating func emitTableRowChunk(
        row: WordTableRow,
        cells: [CellLayoutSlice],
        chunkIdx: Int,
        available: Double,
        effectiveHeaderH: Double,
        heading: Bool,
        pendingInitialHeader: inout Bool,
        headers: inout WordColumn,
        mergeOrigins: inout [Int: MergedPageOrigin]
    ) throws {
        let tallest = cells.compactMap { slice -> Double? in
            guard slice.columns.indices.contains(chunkIdx) else { return nil }
            return slice.columns[chunkIdx].height + slice.pad.top + slice.pad.bottom
        }.max() ?? 0
        let minRowH = row.height ?? 17
        let computedH = row.isExactHeight && row.height != nil ? minRowH : max(minRowH, tallest)
        let rowHeight = min(available, computedH)

        if heading && headers.height + rowHeight < activeColumnMaxHeight * 0.65 {
            var hdrFrag = WordColumn(height: rowHeight)
            var ignoredMerges: [Int: MergedPageOrigin] = [:]
            for (cell, model) in zip(cells, row.cells) {
                appendTableCellToRowFragment(
                    cell: cell, model: model, chunkIdx: chunkIdx,
                    rowHeight: rowHeight, baseCount: 0,
                    fragment: &hdrFrag, mergeOrigins: &ignoredMerges
                )
            }
            headers.backgroundElements += hdrFrag.backgroundTranslated(x: 0, y: headers.height)
            headers.elements += hdrFrag.translated(x: 0, y: headers.height)
            headers.height += rowHeight
            for fnID in hdrFrag.footnoteIDs where !headers.footnoteIDs.contains(fnID) {
                headers.footnoteIDs.append(fnID)
            }
            pendingInitialHeader = true
            return
        }

        var chunkFootnotes = pendingInitialHeader ? headers.footnoteIDs : []
        for slice in cells where slice.columns.indices.contains(chunkIdx) {
            for fnID in slice.columns[chunkIdx].footnoteIDs where !chunkFootnotes.contains(fnID) {
                chunkFootnotes.append(fnID)
            }
        }
        let headerOnThisPage = pendingInitialHeader ? headers.height : 0
        let pageLimit = effectiveColumnLimit(adding: chunkFootnotes)
        if current.height > 0, current.height + spacing + headerOnThisPage + rowHeight > pageLimit {
            try nextColumn()
            mergeOrigins.removeAll()
            pendingInitialHeader = false
            if effectiveHeaderH > 0 { try placeDirectly(headers) }
        } else if pendingInitialHeader {
            pendingInitialHeader = false
            if headers.height > 0 { try placeDirectly(headers) }
        }

        var fragment = WordColumn(height: rowHeight)
        let baseCount = current.elements.count
        for (cell, model) in zip(cells, row.cells) {
            appendTableCellToRowFragment(
                cell: cell, model: model, chunkIdx: chunkIdx,
                rowHeight: rowHeight, baseCount: baseCount,
                fragment: &fragment, mergeOrigins: &mergeOrigins
            )
        }
        try placeDirectly(fragment)
    }

    private mutating func appendTableCellToRowFragment(
        cell: CellLayoutSlice,
        model: WordTableCell,
        chunkIdx: Int,
        rowHeight: Double,
        baseCount: Int,
        fragment: inout WordColumn,
        mergeOrigins: inout [Int: MergedPageOrigin]
    ) {
        if model.verticalMerge == .continue,
           extendActiveVerticalMergeIfPossible(
               origin: mergeOrigins[cell.index],
               rowHeight: rowHeight
           ) {
            return
        }

        let bdrs = cell.resolvedBorders
        let topS = Self.borderStroke(bdrs.top)
        let bottomS = Self.borderStroke(bdrs.bottom)
        let leftS = Self.borderStroke(bdrs.left)
        let rightS = Self.borderStroke(bdrs.right)
        let isUniformBorder = topS == bottomS && bottomS == leftS && leftS == rightS

        let bgFrame = SlideFrame.pt(x: cell.x, y: 0, width: cell.width, height: rowHeight)
        var bgIdx: Int?
        if isUniformBorder {
            if cell.fill != .none || topS != nil {
                bgIdx = baseCount + fragment.elements.count
                fragment.elements.append(.shape(AutoShape(
                    .rectangle, frame: bgFrame, fill: cell.fill, stroke: topS
                )))
            }
        } else if cell.fill != .none {
            bgIdx = baseCount + fragment.elements.count
            fragment.elements.append(.shape(AutoShape(
                .rectangle, frame: bgFrame, fill: cell.fill, stroke: nil
            )))
        }

        if cell.columns.indices.contains(chunkIdx) {
            let contentCol = cell.columns[chunkIdx]
            let extraV = max(0, rowHeight - cell.pad.top - cell.pad.bottom - contentCol.height)
            let yInset: Double = switch cell.vAlign {
            case .top: cell.pad.top
            case .center: cell.pad.top + extraV / 2
            case .bottom: cell.pad.top + extraV
            }
            fragment.backgroundElements += contentCol.backgroundTranslated(x: cell.x + cell.pad.left, y: yInset)
            fragment.elements += contentCol.translated(x: cell.x + cell.pad.left, y: yInset)
            for fnID in contentCol.footnoteIDs where !fragment.footnoteIDs.contains(fnID) {
                fragment.footnoteIDs.append(fnID)
            }
        }

        var leftIdx: Int?
        var rightIdx: Int?
        var bottomIdx: Int?

        if !isUniformBorder {
            if let s = topS {
                fragment.elements.append(.connector(Connector(
                    frame: .pt(x: cell.x, y: 0, width: cell.width, height: 0),
                    stroke: s
                )))
            }
            if let s = bottomS {
                bottomIdx = baseCount + fragment.elements.count
                fragment.elements.append(.connector(Connector(
                    frame: .pt(x: cell.x, y: rowHeight, width: cell.width, height: 0),
                    stroke: s
                )))
            }
            if let s = leftS {
                leftIdx = baseCount + fragment.elements.count
                fragment.elements.append(.connector(Connector(
                    frame: .pt(x: cell.x, y: 0, width: 0, height: rowHeight),
                    stroke: s
                )))
            }
            if let s = rightS {
                rightIdx = baseCount + fragment.elements.count
                fragment.elements.append(.connector(Connector(
                    frame: .pt(x: cell.x + cell.width, y: 0, width: 0, height: rowHeight),
                    stroke: s
                )))
            }
        }

        if model.verticalMerge != nil {
            mergeOrigins[cell.index] = MergedPageOrigin(
                bgElementIndex: bgIdx,
                leftBorderIndex: leftIdx,
                rightBorderIndex: rightIdx,
                bottomBorderIndex: bottomIdx
            )
        } else {
            mergeOrigins[cell.index] = nil
        }
    }

    private mutating func extendActiveVerticalMergeIfPossible(
        origin: MergedPageOrigin?,
        rowHeight: Double
    ) -> Bool {
        guard let origin else { return false }
        var extended = false
        if let bgIdx = origin.bgElementIndex,
           current.elements.indices.contains(bgIdx),
           var frame = current.elements[bgIdx].frame {
            frame.height += .pt(rowHeight)
            current.elements[bgIdx].frame = frame
            extended = true
        }
        if let lIdx = origin.leftBorderIndex,
           current.elements.indices.contains(lIdx),
           var frame = current.elements[lIdx].frame {
            frame.height += .pt(rowHeight)
            current.elements[lIdx].frame = frame
            extended = true
        }
        if let rIdx = origin.rightBorderIndex,
           current.elements.indices.contains(rIdx),
           var frame = current.elements[rIdx].frame {
            frame.height += .pt(rowHeight)
            current.elements[rIdx].frame = frame
            extended = true
        }
        if let bIdx = origin.bottomBorderIndex,
           current.elements.indices.contains(bIdx),
           var frame = current.elements[bIdx].frame {
            frame.y += .pt(rowHeight)
            current.elements[bIdx].frame = frame
            extended = true
        }
        return extended
    }

    private static func borderStroke(_ border: WordBorder?) -> StrokeStyle? {
        guard let border, border.style != .none, border.widthPt > 0 else { return nil }
        let dash: LineDash = switch border.style {
        case .dashed: .dash
        case .dotted: .dot
        default: .solid
        }
        return StrokeStyle(
            width: .pt(max(0.5, border.widthPt)),
            color: border.colorHex.map(SlideColor.hex) ?? .black,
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
