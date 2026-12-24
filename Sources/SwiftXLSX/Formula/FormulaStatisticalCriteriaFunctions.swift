import Foundation

// MARK: - Criteria Functions over Whole Columns

extension FormulaEvaluationEngine {
    enum MultiCriteriaMode {
        case sum, average, count, max, min
    }

    enum CriteriaGrid {
        case sheet(sheetIndex: Int, startRow: Int, startCol: Int, rows: Int, cols: Int)
        case matrix([[ScalarValue]])

        var rows: Int {
            switch self {
            case .sheet(_, _, _, let r, _): return r
            case .matrix(let m): return m.count
            }
        }

        var cols: Int {
            switch self {
            case .sheet(_, _, _, _, let c): return c
            case .matrix(let m): return m[0].count
            }
        }

        var cellCount: Int64 { Int64(rows) * Int64(cols) }
    }

    private struct MultiCriteriaSetup {
        let hasTargetRange: Bool
        let targetGrid: CriteriaGrid
        let rows: Int
        let cols: Int
        let scanRows: Int
        let scanCols: Int
        let criteriaGrids: [CriteriaGrid]
        let criteriaMatrices: [[[ScalarValue]]]
        let outRows: Int
        let outCols: Int
        let targetColIdx: ColumnCriteriaIndex?
        let critColIndices: [ColumnCriteriaIndex?]
        let allVerticalIndexed: Bool
    }

    private struct CriteriaAccumulator {
        var matchCount: Int64 = 0
        var sum = 0.0
        var numericCount = 0
        var bestMax: Double?
        var bestMin: Double?

        mutating func recordNumber(_ n: Double) {
            sum += n
            numericCount += 1
            bestMax = bestMax.map { max($0, n) } ?? n
            bestMin = bestMin.map { min($0, n) } ?? n
        }

        func result(for mode: MultiCriteriaMode) throws(ExcelError) -> ScalarValue {
            switch mode {
            case .count:
                return .number(Double(matchCount))
            case .sum:
                return .number(sum)
            case .average:
                guard numericCount > 0 else { throw .div0 }
                return .number(sum / Double(numericCount))
            case .max:
                return .number(bestMax ?? 0.0)
            case .min:
                return .number(bestMin ?? 0.0)
            }
        }
    }

    /// Preserves the true geometric span (`area.rawRange.normalized`) for `A:A` / `1:1` whole-column and whole-row
    /// references while evaluating formulas only inside `usedDimensions`.
    mutating func makeCriteriaGrid(_ val: FormulaValue) throws(ExcelError) -> CriteriaGrid {
        if case .scalar(.error(let e)) = val { throw e }
        if case .reference(let ref) = val, ref.areas.count == 1, let area = ref.areas.first, !area.is3D {
            let geom = area.rawRange.normalized
            let evalBound = effectiveRange(for: area, onSheetAt: area.startSheetIndex, clampToUsedBounds: true)
            ensureFormulasEvaluated(onSheetAt: area.startSheetIndex, in: evalBound, isScanned: false)
            return .sheet(
                sheetIndex: area.startSheetIndex,
                startRow: geom.start.row,
                startCol: geom.start.column,
                rows: geom.rowCount,
                cols: geom.columnCount
            )
        }
        return .matrix(valueToMatrix(val))
    }

    func gridCell(_ grid: CriteriaGrid, r: Int, c: Int) -> ScalarValue {
        switch grid {
        case .matrix(let m):
            return m[r][c]
        case .sheet(let sIdx, let r0, let c0, _, _):
            let rAbs = r0 + r, cAbs = c0 + c
            guard rAbs <= CellAddress.maxRow && cAbs <= CellAddress.maxColumn,
                  let cell = workbook.sheets[sIdx].cells[CellAddress(uncheckedRow: rAbs, column: cAbs)] else {
                return .blank
            }
            return ScalarValue(cell.value)
        }
    }

    func gridUsedRowSpan(_ grid: CriteriaGrid) -> Int {
        switch grid {
        case .matrix(let m):
            return m.count
        case .sheet(let sIdx, let r0, _, let rows, _):
            return min(rows, max(0, usedDimensions(forSheet: sIdx).maxRow - r0 + 1))
        }
    }

    func gridUsedColSpan(_ grid: CriteriaGrid) -> Int {
        switch grid {
        case .matrix(let m):
            return m[0].count
        case .sheet(let sIdx, _, let c0, _, let cols):
            return min(cols, max(0, usedDimensions(forSheet: sIdx).maxColumn - c0 + 1))
        }
    }

    mutating func evalCountBlankGrid(_ grid: CriteriaGrid) -> FormulaValue {
        let totalCells = grid.cellCount
        switch grid {
        case .matrix(let mat):
            var cnt = 0
            for row in mat {
                for v in row {
                    if v == .blank { cnt += 1 } else if case .text(let s) = v, s.isEmpty { cnt += 1 }
                }
            }
            return .scalar(.number(Double(cnt)))
        case .sheet(let sIdx, let r0, let c0, _, _):
            let scanRows = gridUsedRowSpan(grid)
            let scanCols = gridUsedColSpan(grid)
            if scanRows <= 0 || scanCols <= 0 {
                return .scalar(.number(Double(totalCells)))
            }
            if scanCols == 1 && grid.cols == 1 {
                let key = VectorSliceKey(
                    sheetIndex: sIdx,
                    startRow: r0,
                    endRow: r0 + scanRows - 1,
                    startCol: c0,
                    endCol: c0
                )
                let idx = cachedCriteriaIndex(for: key)
                return .scalar(.number(Double(totalCells - Int64(idx.nonBlankAndNonEmptyStringCount))))
            }
            let nonBlank = countNonBlankCellsOnSheet(
                grid: grid,
                sheetIndex: sIdx,
                r0: r0,
                c0: c0,
                scanRows: scanRows,
                scanCols: scanCols
            )
            return .scalar(.number(Double(totalCells - Int64(nonBlank))))
        }
    }

    private func countNonBlankCellsOnSheet(
        grid: CriteriaGrid,
        sheetIndex: Int,
        r0: Int,
        c0: Int,
        scanRows: Int,
        scanCols: Int
    ) -> Int {
        let sheetCells = workbook.sheets[sheetIndex].cells
        let bound = CellRange(
            uncheckedStart: CellAddress(uncheckedRow: r0, column: c0),
            end: CellAddress(uncheckedRow: r0 + scanRows - 1, column: c0 + scanCols - 1)
        )
        if bound.cellCount > sheetCells.count * 2 {
            var nonBlank = 0
            for (addr, cell) in sheetCells where bound.contains(addr) {
                let sv = ScalarValue(cell.value)
                if sv == .blank { continue }
                if case .text(let s) = sv, s.isEmpty { continue }
                nonBlank += 1
            }
            return nonBlank
        }
        var nonBlank = 0
        for r in 0..<scanRows {
            for c in 0..<scanCols {
                let v = gridCell(grid, r: r, c: c)
                if v == .blank { continue }
                if case .text(let s) = v, s.isEmpty { continue }
                nonBlank += 1
            }
        }
        return nonBlank
    }

    // MARK: - Indexed Slice Helpers

    private mutating func columnIndexFor1DGrid(_ grid: CriteriaGrid, scanRows: Int) -> ColumnCriteriaIndex? {
        guard scanRows > 0, case .sheet(let sIdx, let r0, let c0, _, let cols) = grid, cols == 1 else {
            return nil
        }
        guard usesSavedResults else {
            return cachedCriteriaIndex(for: VectorSliceKey(
                sheetIndex: sIdx, startRow: r0, endRow: r0 + scanRows - 1, startCol: c0, endCol: c0
            ))
        }
        // The ranges of COUNTIF($A$1:A1,A1) are different in every cell. Without cells that wait for their result, one index of
        // the column serves them all.
        let last = max(usedDimensions(forSheet: sIdx).maxRow, r0 + scanRows - 1)
        var index = cachedCriteriaIndex(for: VectorSliceKey(sheetIndex: sIdx, startRow: 1, endRow: last, startCol: c0, endCol: c0))
        (index.offset, index.length) = (r0 - 1, scanRows)
        return index
    }

    private func indexedCandidateRows(matcher: CriteriaMatcher, index: ColumnCriteriaIndex) -> [Int]? {
        if let keys = matcher.exactLookupKeys {
            if keys.count == 1 {
                return index.rowsInSlice(index.exactBuckets[keys[0]] ?? [])
            }
            var out: [Int] = []
            for k in keys {
                if let bucket = index.exactBuckets[k] { out.append(contentsOf: index.rowsInSlice(bucket)) }
            }
            return out
        }
        if matcher.isEmptyOnlyCriterion {
            return index.rowsInSlice(index.emptyOnlyRows)
        }
        if matcher.isEmptyOrEmptyStringCriterion {
            return index.rowsInSlice(index.emptyOrEmptyStringRows)
        }
        return nil
    }

    // MARK: - `SUMIF` and `AVERAGEIF`

    mutating func evalSumIfOrAverageIf(
        arguments: [FormulaAST],
        context: EvaluationContext,
        isAverage: Bool
    ) throws(ExcelError) -> FormulaValue {
        let condGrid = try makeCriteriaGrid(evaluateAST(arguments[0], context: context))
        let targetGrid = try resolveSumIfTargetGrid(condGrid: condGrid, arguments: arguments, context: context)
        let critMat = valueToMatrix(evaluateOperand(arguments[1], context: context))
        let uses1904 = workbook.uses1904DateSystem
        let condUsed = gridUsedRowSpan(condGrid)
        let targetUsed = gridUsedRowSpan(targetGrid)
        let maxScan = min(condGrid.rows, max(condUsed, targetUsed))

        let condIdx = condGrid.cols == 1 ? columnIndexFor1DGrid(condGrid, scanRows: maxScan) : nil
        let targetIdx = condGrid.cols == 1 ? columnIndexFor1DGrid(targetGrid, scanRows: maxScan) : nil

        let outMat: [[ScalarValue]] = critMat.map { critRow in
            critRow.map { critScalar in
                let matcher = CriteriaMatcher(criteria: critScalar, uses1904DateSystem: uses1904)
                let scanRows = matcher.canMatchBlank ? maxScan : min(maxScan, condUsed)
                if let cIdx = condIdx, let tIdx = targetIdx, scanRows > 0 {
                    return evalIndexedSumIfCriterion(
                        matcher: matcher,
                        condIdx: cIdx,
                        targetIdx: tIdx,
                        scanRows: scanRows,
                        isAverage: isAverage
                    )
                }
                return evalGridSumIfCriterion(
                    matcher: matcher,
                    condGrid: condGrid,
                    targetGrid: targetGrid,
                    scanRows: scanRows,
                    uses1904: uses1904,
                    isAverage: isAverage
                )
            }
        }
        return (outMat.count == 1 && outMat[0].count == 1) ? .scalar(outMat[0][0]) : .array(outMat)
    }

    private mutating func resolveSumIfTargetGrid(
        condGrid: CriteriaGrid,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> CriteriaGrid {
        guard arguments.count == 3 && arguments[2] != .omitted else {
            return condGrid
        }
        let rows = condGrid.rows, cols = condGrid.cols
        let thirdVal = evaluateAST(arguments[2], context: context)
        if case .reference(let ref) = thirdVal, ref.areas.count == 1, let area = ref.areas.first, !area.is3D {
            let origin = area.rawRange.normalized.start
            let endAddr = CellAddress(
                uncheckedRow: min(CellAddress.maxRow, origin.row + rows - 1),
                column: min(CellAddress.maxColumn, origin.column + cols - 1)
            )
            let rawSpan = CellRange(uncheckedStart: origin, end: endAddr)
            let refArea = ReferenceArea(
                startSheetIndex: area.startSheetIndex,
                endSheetIndex: area.startSheetIndex,
                rawRange: rawSpan
            )
            let evalRange = effectiveRange(for: refArea, onSheetAt: area.startSheetIndex, clampToUsedBounds: true)
            ensureFormulasEvaluated(onSheetAt: area.startSheetIndex, in: evalRange, isScanned: false)
            return .sheet(
                sheetIndex: area.startSheetIndex,
                startRow: origin.row,
                startCol: origin.column,
                rows: rawSpan.rowCount,
                cols: rawSpan.columnCount
            )
        }
        let tg = try makeCriteriaGrid(thirdVal)
        guard tg.rows == rows && tg.cols == cols else { throw .value }
        return tg
    }

    private func evalIndexedSumIfCriterion(
        matcher: CriteriaMatcher,
        condIdx: ColumnCriteriaIndex,
        targetIdx: ColumnCriteriaIndex,
        scanRows: Int,
        isAverage: Bool
    ) -> ScalarValue {
        var sum = 0.0, count = 0
        if let cands = indexedCandidateRows(matcher: matcher, index: condIdx) {
            missingInput.spend(cands.count)
            for r in cands where r < scanRows && matcher.matches(condIdx.scalar(at: r)) {
                let nv = targetIdx.number(at: r)
                if !nv.isNaN {
                    sum += nv; count += 1
                } else if case .error(let e) = targetIdx.scalar(at: r) {
                    return .error(e)
                }
            }
        } else {
            missingInput.spend(scanRows)
            for r in 0..<scanRows where matcher.matches(condIdx.scalar(at: r)) {
                let nv = targetIdx.number(at: r)
                if !nv.isNaN {
                    sum += nv; count += 1
                } else if case .error(let e) = targetIdx.scalar(at: r) {
                    return .error(e)
                }
            }
        }
        return isAverage ? (count > 0 ? .number(sum / Double(count)) : .error(.div0)) : .number(sum)
    }

    private func evalGridSumIfCriterion(
        matcher: CriteriaMatcher,
        condGrid: CriteriaGrid,
        targetGrid: CriteriaGrid,
        scanRows: Int,
        uses1904: Bool,
        isAverage: Bool
    ) -> ScalarValue {
        var sum = 0.0, count = 0
        let condColSpan = gridUsedColSpan(condGrid)
        let scanCols = matcher.canMatchBlank ? max(condColSpan, gridUsedColSpan(targetGrid)) : condColSpan
        missingInput.spend(scanRows * scanCols)
        for r in 0..<scanRows {
            for c in 0..<scanCols where matcher.matches(gridCell(condGrid, r: r, c: c)) {
                switch gridCell(targetGrid, r: r, c: c) {
                case .error(let e):
                    return .error(e)
                case .number(let n):
                    sum += n; count += 1
                case .date(let d):
                    sum += ExcelDateConverter.dateToSerial(d, uses1904: uses1904); count += 1
                default:
                    break
                }
            }
        }
        return isAverage ? (count > 0 ? .number(sum / Double(count)) : .error(.div0)) : .number(sum)
    }

    // MARK: - `COUNTIF`, `SUMIFS`, `COUNTIFS`, `AVERAGEIFS`, `MAXIFS` and `MINIFS`

    mutating func evalMultiCriteriaAggregate(
        arguments: [FormulaAST],
        context: EvaluationContext,
        mode: MultiCriteriaMode
    ) throws(ExcelError) -> FormulaValue {
        let hasTargetRange = (mode != .count)
        let targetGrid = try makeCriteriaGrid(evaluateAST(arguments[0], context: context))
        if !hasTargetRange && arguments.count == 2 {
            return evalFastSingleCountIf(
                targetGrid: targetGrid,
                criteriaAST: arguments[1],
                context: context
            )
        }
        let setup = try buildMultiCriteriaSetup(
            hasTargetRange: hasTargetRange,
            targetGrid: targetGrid,
            arguments: arguments,
            context: context
        )
        return try evaluateMultiCriteriaSetup(setup, mode: mode)
    }

    private mutating func evalFastSingleCountIf(
        targetGrid: CriteriaGrid,
        criteriaAST: FormulaAST,
        context: EvaluationContext
    ) -> FormulaValue {
        let cols = targetGrid.cols
        let uses1904 = workbook.uses1904DateSystem
        let critMat = valueToMatrix(evaluateOperand(criteriaAST, context: context))
        let usedRows = gridUsedRowSpan(targetGrid)
        let usedCols = gridUsedColSpan(targetGrid)
        let colIdx = cols == 1 ? columnIndexFor1DGrid(targetGrid, scanRows: usedRows) : nil

        let outMat: [[ScalarValue]] = critMat.map { critRow in
            critRow.map { critScalar in
                let matcher = CriteriaMatcher(criteria: critScalar, uses1904DateSystem: uses1904)
                let matchCount = countSingleCriterionMatches(
                    matcher: matcher,
                    targetGrid: targetGrid,
                    colIdx: colIdx,
                    usedRows: usedRows,
                    usedCols: usedCols
                )
                return .number(Double(matchCount))
            }
        }
        return (outMat.count == 1 && outMat[0].count == 1) ? .scalar(outMat[0][0]) : .array(outMat)
    }

    private func countSingleCriterionMatches(
        matcher: CriteriaMatcher,
        targetGrid: CriteriaGrid,
        colIdx: ColumnCriteriaIndex?,
        usedRows: Int,
        usedCols: Int
    ) -> Int64 {
        var matchCount: Int64 = 0
        if let cIdx = colIdx {
            // Every row that an index gives for one exact value matches, so a saved column needs no look at them.
            if usesSavedResults, let keys = matcher.exactLookupKeys, keys.count == 1 {
                matchCount = Int64(cIdx.slice(of: cIdx.exactBuckets[keys[0]] ?? []).count)
            } else if let cands = indexedCandidateRows(matcher: matcher, index: cIdx) {
                missingInput.spend(cands.count)
                for r in cands where matcher.matches(cIdx.scalar(at: r)) { matchCount += 1 }
            } else {
                missingInput.spend(cIdx.length)
                for r in 0..<cIdx.length where matcher.matches(cIdx.scalar(at: r)) { matchCount += 1 }
            }
            if matcher.canMatchBlank && targetGrid.rows > usedRows {
                matchCount += Int64(targetGrid.rows - usedRows)
            }
            return matchCount
        }
        missingInput.spend(usedRows * usedCols)
        for r in 0..<usedRows {
            for c in 0..<usedCols where matcher.matches(gridCell(targetGrid, r: r, c: c)) {
                matchCount += 1
            }
        }
        if matcher.canMatchBlank {
            let scannedCells = Int64(usedRows) * Int64(usedCols)
            let totalCells = targetGrid.cellCount
            if totalCells > scannedCells { matchCount += (totalCells - scannedCells) }
        }
        return matchCount
    }

    private mutating func buildMultiCriteriaSetup(
        hasTargetRange: Bool,
        targetGrid: CriteriaGrid,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> MultiCriteriaSetup {
        let rows = targetGrid.rows, cols = targetGrid.cols
        let startIdx = hasTargetRange ? 1 : 0
        let pairCount = (arguments.count - startIdx) / 2
        var criteriaGrids: [CriteriaGrid] = []
        criteriaGrids.reserveCapacity(pairCount)
        var criteriaMatrices: [[[ScalarValue]]] = []
        criteriaMatrices.reserveCapacity(pairCount)
        var outRows = 1, outCols = 1
        var maxUsedRows = hasTargetRange ? gridUsedRowSpan(targetGrid) : 0
        var maxUsedCols = hasTargetRange ? gridUsedColSpan(targetGrid) : 0

        for idx in stride(from: startIdx, to: arguments.count, by: 2) {
            let cGrid = (idx == 0 && !hasTargetRange)
                ? targetGrid
                : try makeCriteriaGrid(evaluateAST(arguments[idx], context: context))
            guard cGrid.rows == rows && cGrid.cols == cols else { throw .value }
            maxUsedRows = max(maxUsedRows, gridUsedRowSpan(cGrid))
            maxUsedCols = max(maxUsedCols, gridUsedColSpan(cGrid))
            criteriaGrids.append(cGrid)

            let cMat = valueToMatrix(evaluateOperand(arguments[idx + 1], context: context))
            outRows = max(outRows, cMat.count)
            outCols = max(outCols, cMat[0].count)
            criteriaMatrices.append(cMat)
        }

        let scanRows = min(rows, maxUsedRows)
        let scanCols = min(cols, maxUsedCols)
        let targetColIdx = (hasTargetRange && cols == 1)
            ? columnIndexFor1DGrid(targetGrid, scanRows: scanRows)
            : nil
        let critColIndices: [ColumnCriteriaIndex?] = criteriaGrids.map {
            cols == 1 ? columnIndexFor1DGrid($0, scanRows: scanRows) : nil
        }
        let allVerticalIndexed = (cols == 1) &&
            (!hasTargetRange || targetColIdx != nil) &&
            critColIndices.allSatisfy { $0 != nil }

        return MultiCriteriaSetup(
            hasTargetRange: hasTargetRange,
            targetGrid: targetGrid,
            rows: rows,
            cols: cols,
            scanRows: scanRows,
            scanCols: scanCols,
            criteriaGrids: criteriaGrids,
            criteriaMatrices: criteriaMatrices,
            outRows: outRows,
            outCols: outCols,
            targetColIdx: targetColIdx,
            critColIndices: critColIndices,
            allVerticalIndexed: allVerticalIndexed
        )
    }

    private func evaluateMultiCriteriaSetup(
        _ setup: MultiCriteriaSetup,
        mode: MultiCriteriaMode
    ) throws(ExcelError) -> FormulaValue {
        let uses1904 = workbook.uses1904DateSystem
        let pairCount = setup.criteriaMatrices.count
        if setup.outRows == 1 && setup.outCols == 1 {
            var matchers: [CriteriaMatcher] = []
            matchers.reserveCapacity(pairCount)
            for p in 0..<pairCount {
                let cv = setup.criteriaMatrices[p][0][0]
                if case .error(let e) = cv { throw e }
                matchers.append(CriteriaMatcher(criteria: cv, uses1904DateSystem: uses1904))
            }
            return .scalar(try evalSingleCriteriaTuple(matchers: matchers, setup: setup, mode: mode))
        }

        var resultMat: [[ScalarValue]] = []
        resultMat.reserveCapacity(setup.outRows)
        for r in 0..<setup.outRows {
            var rowOut: [ScalarValue] = []
            rowOut.reserveCapacity(setup.outCols)
            for c in 0..<setup.outCols {
                rowOut.append(evalBroadcastedCriteriaCell(
                    r: r,
                    c: c,
                    setup: setup,
                    uses1904: uses1904,
                    mode: mode
                ))
            }
            resultMat.append(rowOut)
        }
        return .array(resultMat)
    }

    private func evalBroadcastedCriteriaCell(
        r: Int,
        c: Int,
        setup: MultiCriteriaSetup,
        uses1904: Bool,
        mode: MultiCriteriaMode
    ) -> ScalarValue {
        let pairCount = setup.criteriaMatrices.count
        var matchers: [CriteriaMatcher] = []
        matchers.reserveCapacity(pairCount)
        for p in 0..<pairCount {
            guard let cv = Self.broadcastElem(setup.criteriaMatrices[p], r: r, c: c) else {
                return .error(.na)
            }
            if case .error(let e) = cv { return .error(e) }
            matchers.append(CriteriaMatcher(criteria: cv, uses1904DateSystem: uses1904))
        }
        do throws(ExcelError) {
            return try evalSingleCriteriaTuple(matchers: matchers, setup: setup, mode: mode)
        } catch {
            return .error(error)
        }
    }

    private func evalSingleCriteriaTuple(
        matchers: [CriteriaMatcher],
        setup: MultiCriteriaSetup,
        mode: MultiCriteriaMode
    ) throws(ExcelError) -> ScalarValue {
        let anyRejectsBlank = matchers.contains { !$0.canMatchBlank }
        var acc = CriteriaAccumulator()
        if setup.allVerticalIndexed && setup.scanRows > 0 {
            try accumulateVerticalIndexedTuple(
                matchers: matchers,
                setup: setup,
                anyRejectsBlank: anyRejectsBlank,
                acc: &acc
            )
        } else {
            try accumulate2DGridTuple(
                matchers: matchers,
                setup: setup,
                anyRejectsBlank: anyRejectsBlank,
                acc: &acc
            )
        }
        return try acc.result(for: mode)
    }

    private func accumulateVerticalIndexedTuple(
        matchers: [CriteriaMatcher],
        setup: MultiCriteriaSetup,
        anyRejectsBlank: Bool,
        acc: inout CriteriaAccumulator
    ) throws(ExcelError) {
        let pairCount = matchers.count
        var bestCandidates: [Int]?
        for p in 0..<pairCount {
            guard let cIdx = setup.critColIndices[p],
                  let cands = indexedCandidateRows(matcher: matchers[p], index: cIdx) else { continue }
            if bestCandidates == nil || cands.count < (bestCandidates?.count ?? Int.max) {
                bestCandidates = cands
                if cands.isEmpty { break }
            }
        }

        let rowsToCheck: [Int] = bestCandidates ?? Array(0..<setup.scanRows)
        missingInput.spend(rowsToCheck.count * pairCount)
        for r in rowsToCheck where indexedRowMatchesAll(row: r, matchers: matchers, indices: setup.critColIndices) {
            acc.matchCount += 1
            if setup.hasTargetRange, let tIdx = setup.targetColIdx {
                let nv = tIdx.number(at: r)
                if !nv.isNaN {
                    acc.recordNumber(nv)
                } else if case .error(let e) = tIdx.scalar(at: r) {
                    throw e
                }
            }
        }
        if !anyRejectsBlank && setup.rows > setup.scanRows {
            acc.matchCount += Int64(setup.rows - setup.scanRows)
        }
    }

    private func indexedRowMatchesAll(
        row: Int,
        matchers: [CriteriaMatcher],
        indices: [ColumnCriteriaIndex?]
    ) -> Bool {
        for p in 0..<matchers.count {
            guard let cIdx = indices[p], matchers[p].matches(cIdx.scalar(at: row)) else {
                return false
            }
        }
        return true
    }

    private func accumulate2DGridTuple(
        matchers: [CriteriaMatcher],
        setup: MultiCriteriaSetup,
        anyRejectsBlank: Bool,
        acc: inout CriteriaAccumulator
    ) throws(ExcelError) {
        let uses1904 = workbook.uses1904DateSystem
        missingInput.spend(setup.scanRows * setup.scanCols)
        for r in 0..<setup.scanRows {
            for c in 0..<setup.scanCols
                where gridCellMatchesAll(r: r, c: c, matchers: matchers, grids: setup.criteriaGrids) {
                acc.matchCount += 1
                guard setup.hasTargetRange else { continue }
                switch gridCell(setup.targetGrid, r: r, c: c) {
                case .error(let e):
                    throw e
                case .number(let n):
                    acc.recordNumber(n)
                case .date(let d):
                    acc.recordNumber(ExcelDateConverter.dateToSerial(d, uses1904: uses1904))
                default:
                    break
                }
            }
        }
        if !anyRejectsBlank {
            let scannedCells = Int64(setup.scanRows) * Int64(setup.scanCols)
            let totalCells = Int64(setup.rows) * Int64(setup.cols)
            if totalCells > scannedCells { acc.matchCount += (totalCells - scannedCells) }
        }
    }

    private func gridCellMatchesAll(
        r: Int,
        c: Int,
        matchers: [CriteriaMatcher],
        grids: [CriteriaGrid]
    ) -> Bool {
        for p in 0..<matchers.count where !matchers[p].matches(gridCell(grids[p], r: r, c: c)) {
            return false
        }
        return true
    }
}
