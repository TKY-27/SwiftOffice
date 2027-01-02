import Foundation

// MARK: - Dependency Scheduling and Row-Band Formula Lookup

struct PrecedentRangeKey: Hashable, Sendable {
    let sheetIndex: Int
    let range: CellRange
}

extension FormulaEvaluationEngine {
    /// Lazy row-band cursor into `sheetFormulaCoords[key.sheetIndex]`, avoiding O(K) coordinate arrays per frame.
    private struct RangeBandCursor {
        let key: PrecedentRangeKey
        var listIndex: Int
        let endRow: Int
        let minCol: Int
        let maxCol: Int
        var skippedOnStack = false
    }

    /// One node of the explicit DFS: a formula cell, its direct cell precedents, and lazy range-band cursors.
    private struct PendingFrame {
        let coord: CellCoordinate
        let cells: [CellCoordinate]
        var nextCell = 0
        var ranges: [RangeBandCursor]
        var nextRange = 0
    }

    /// Evaluates `root` after its static precedents, deepest first, on a heap stack.
    ///
    /// AST evaluation still reaches precedents through `ensureCellEvaluated`, but they are already `.visited`,
    /// so the native call stack stays shallow for chains such as `A1 = A2 + 1, ..., A15000 = 1`.
    /// Scheduled cells are `.pending`, not `.visiting`: only a cell whose AST is running can close a cycle,
    /// which keeps cycle detection identical to purely dynamic evaluation. References discovered only at run
    /// time (`INDIRECT`, `OFFSET`, names) fall back to the recursive path.
    @discardableResult
    mutating func evaluateFormulaCellDFS(_ root: CellCoordinate) -> Bool {
        var stack = [makePendingFrame(for: root)]
        var onStack: Set<CellCoordinate> = [root]
        // A cell of an iteration keeps its value for now. Only its precedents are calculated here.
        if visitStates[root] != .visited { visitStates[root] = .pending }
        var rootResult = true
        outer: while !stack.isEmpty {
            let top = stack.count - 1
            if stack[top].nextCell < stack[top].cells.count {
                let dep = stack[top].cells[stack[top].nextCell]
                stack[top].nextCell += 1
                guard !onStack.contains(dep), needsScheduling(dep) else { continue }
                visitStates[dep] = .pending
                onStack.insert(dep)
                stack.append(makePendingFrame(for: dep))
                continue
            }
            while stack[top].nextRange < stack[top].ranges.count {
                let rIdx = stack[top].nextRange
                let cursor = stack[top].ranges[rIdx]
                if completedPrecedentRanges.contains(cursor.key) {
                    stack[top].nextRange += 1
                    continue
                }
                if let list = sheetFormulaCoords[cursor.key.sheetIndex] {
                    var idx = cursor.listIndex
                    while idx < list.count, list[idx].address.row <= cursor.endRow {
                        let dep = list[idx]
                        let col = dep.address.column
                        idx += 1
                        guard col >= cursor.minCol && col <= cursor.maxCol else { continue }
                        if onStack.contains(dep) {
                            stack[top].ranges[rIdx].skippedOnStack = true
                            continue
                        }
                        if needsScheduling(dep) {
                            stack[top].ranges[rIdx].listIndex = idx
                            visitStates[dep] = .pending
                            onStack.insert(dep)
                            stack.append(makePendingFrame(for: dep))
                            continue outer
                        }
                    }
                }
                if !stack[top].ranges[rIdx].skippedOnStack {
                    completedPrecedentRanges.insert(cursor.key)
                }
                stack[top].nextRange += 1
            }
            let frame = stack.removeLast()
            onStack.remove(frame.coord)
            // An inner recursive evaluation may already have finished this cell.
            guard visitStates[frame.coord] == .pending else { continue }
            let ok = evaluateFormulaCellAST(frame.coord)
            if frame.coord == root { rootResult = ok }
        }
        return rootResult
    }

    private func needsScheduling(_ coord: CellCoordinate) -> Bool {
        switch visitStates[coord, default: .unvisited] {
        case .unvisited, .pending:
            guard coord.sheetIndex >= 0, coord.sheetIndex < workbook.sheets.count else { return false }
            return Self.isNonEmptyFormula(workbook.sheets[coord.sheetIndex].cells[coord.address]?.formula)
        case .visiting, .visited:
            return false
        }
    }

    /// Direct cell precedents and lazy range-band cursors for `coord`'s formula.
    private mutating func makePendingFrame(for coord: CellCoordinate) -> PendingFrame {
        guard let formula = workbook.sheets[coord.sheetIndex].cells[coord.address]?.formula,
              case .success(let ast) = parseCached(formula) else {
            return PendingFrame(coord: coord, cells: [], ranges: [])
        }
        var cells: [CellCoordinate] = []
        var ranges: [RangeBandCursor] = []
        collectPrecedents(ast, defaultSheet: coord.sheetIndex, cells: &cells, ranges: &ranges)
        return PendingFrame(coord: coord, cells: cells, ranges: ranges)
    }

    private mutating func collectPrecedents(
        _ ast: FormulaAST,
        defaultSheet: Int,
        cells: inout [CellCoordinate],
        ranges: inout [RangeBandCursor]
    ) {
        switch ast {
        case .cell(let sheet, let address, _, _):
            appendPrecedents(sheet: sheet, defaultSheet: defaultSheet, deps: &cells) { sIdx, out in
                let coord = CellCoordinate(sheetIndex: sIdx, address: address)
                if let anchor = spillOwnerByTarget[coord] { out.append(anchor) }
                out.append(coord)
            }
        case .binary(.range, .cell(let lhsSheet, let start, _, _), .cell(let rhsSheet, let end, _, _)):
            let range = CellRange(uncheckedStart: start, end: end).normalized
            appendRangePrecedents(sheet: lhsSheet ?? rhsSheet, range: range, defaultSheet: defaultSheet, ranges: &ranges)
        case .columnRange(let sheet, let startColumn, _, let endColumn, _):
            let range = CellRange(
                uncheckedStart: CellAddress(uncheckedRow: 1, column: min(startColumn, endColumn)),
                end: CellAddress(uncheckedRow: CellAddress.maxRow, column: max(startColumn, endColumn))
            )
            appendRangePrecedents(sheet: sheet, range: range, defaultSheet: defaultSheet, ranges: &ranges)
        case .rowRange(let sheet, let startRow, _, let endRow, _):
            let range = CellRange(
                uncheckedStart: CellAddress(uncheckedRow: min(startRow, endRow), column: 1),
                end: CellAddress(uncheckedRow: max(startRow, endRow), column: CellAddress.maxColumn)
            )
            appendRangePrecedents(sheet: sheet, range: range, defaultSheet: defaultSheet, ranges: &ranges)
        case .arrayLiteral(let rows):
            for row in rows {
                for item in row {
                    collectPrecedents(item, defaultSheet: defaultSheet, cells: &cells, ranges: &ranges)
                }
            }
        case .spillRange(let inner), .implicitIntersection(let inner), .unary(_, let inner), .percent(let inner),
             .finalSum(let inner):
            collectPrecedents(inner, defaultSheet: defaultSheet, cells: &cells, ranges: &ranges)
        case .binary(_, let lhs, let rhs):
            collectPrecedents(lhs, defaultSheet: defaultSheet, cells: &cells, ranges: &ranges)
            collectPrecedents(rhs, defaultSheet: defaultSheet, cells: &cells, ranges: &ranges)
        case .chain(let first, let links):
            collectPrecedents(first, defaultSheet: defaultSheet, cells: &cells, ranges: &ranges)
            for link in links {
                collectPrecedents(link.rhs, defaultSheet: defaultSheet, cells: &cells, ranges: &ranges)
            }
        case .functionCall(let name, let arguments):
            let skipStaticRefs = Self.isMetadataOnlyReferenceFunction(name)
            for arg in arguments {
                if skipStaticRefs && Self.isPureStaticReference(arg) { continue }
                collectPrecedents(arg, defaultSheet: defaultSheet, cells: &cells, ranges: &ranges)
            }
        case .invocation(let callee, let arguments):
            collectPrecedents(callee, defaultSheet: defaultSheet, cells: &cells, ranges: &ranges)
            for arg in arguments {
                collectPrecedents(arg, defaultSheet: defaultSheet, cells: &cells, ranges: &ranges)
            }
        case .omitted, .number, .string, .boolean, .error, .named, .structuredReference:
            break
        }
    }

    private static func isMetadataOnlyReferenceFunction(_ name: String) -> Bool {
        switch name {
        case "ROWS", "COLUMNS", "AREAS", "ROW", "COLUMN", "SHEET", "SHEETS", "ISREF", "FORMULATEXT":
            return true
        default:
            return false
        }
    }

    private static func isPureStaticReference(_ ast: FormulaAST) -> Bool {
        switch ast {
        case .cell, .columnRange, .rowRange:
            return true
        case .binary(.range, let lhs, let rhs), .binary(.union, let lhs, let rhs),
             .binary(.intersect, let lhs, let rhs):
            return isPureStaticReference(lhs) && isPureStaticReference(rhs)
        case .chain(let first, let links):
            return isPureStaticReference(first)
                && links.allSatisfy { $0.op.joinsReferences && isPureStaticReference($0.rhs) }
        default:
            return false
        }
    }

    private func appendPrecedents(
        sheet: SheetQualifier?,
        defaultSheet: Int,
        deps: inout [CellCoordinate],
        _ body: (Int, inout [CellCoordinate]) -> Void
    ) {
        guard let (first, last) = resolveSheetQualifier(sheet, defaultSheet: defaultSheet), first <= last else { return }
        for sIdx in first...last { body(sIdx, &deps) }
    }

    /// Appends O(1) lazy row-band cursors for ranges not yet marked complete in this pass.
    private func appendRangePrecedents(
        sheet: SheetQualifier?, range: CellRange, defaultSheet: Int, ranges: inout [RangeBandCursor]
    ) {
        guard let (first, last) = resolveSheetQualifier(sheet, defaultSheet: defaultSheet), first <= last else { return }
        let norm = range.normalized
        for sIdx in first...last {
            let key = PrecedentRangeKey(sheetIndex: sIdx, range: norm)
            guard !completedPrecedentRanges.contains(key),
                  let startIdx = lowerBoundFormulaIndex(onSheetAt: sIdx, firstAddress: norm.start) else {
                continue
            }
            ranges.append(RangeBandCursor(
                key: key,
                listIndex: startIdx,
                endRow: norm.end.row,
                minCol: norm.start.column,
                maxCol: norm.end.column
            ))
        }
    }

    private func lowerBoundFormulaIndex(onSheetAt sheetIndex: Int, firstAddress: CellAddress) -> Int? {
        guard let list = sheetFormulaCoords[sheetIndex], !list.isEmpty else { return nil }
        var low = 0, high = list.count
        while low < high {
            let mid = (low + high) / 2
            if list[mid].address < firstAddress { low = mid + 1 } else { high = mid }
        }
        return low < list.count ? low : nil
    }

    /// Formula cells on `sheetIndex` inside `range`, in `O(log F + K)` where K is the formula count of the
    /// range's row band: `sheetFormulaCoords` is sorted row-major, so binary-search the first row.
    func formulaCoordinates(onSheetAt sheetIndex: Int, in range: CellRange) -> [CellCoordinate] {
        let norm = range.normalized
        guard let list = sheetFormulaCoords[sheetIndex],
              let low = lowerBoundFormulaIndex(onSheetAt: sheetIndex, firstAddress: norm.start) else {
            return []
        }
        var hits: [CellCoordinate] = []
        var idx = low
        while idx < list.count, list[idx].address.row <= norm.end.row {
            let column = list[idx].address.column
            if column >= norm.start.column && column <= norm.end.column { hits.append(list[idx]) }
            idx += 1
        }
        return hits
    }
}
