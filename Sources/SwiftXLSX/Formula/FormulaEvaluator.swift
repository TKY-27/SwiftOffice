import Foundation

// MARK: - Core Evaluation Engine (3-Color DFS, Dynamic Array Spill DAG, Vectorized Lookup/Criteria Caches)

struct FormulaEvaluationEngine {
    enum VisitState {
        case unvisited
        case visiting
        case visited
    }

    var workbook: Workbook
    let options: FormulaEvaluationOptions
    let parser = FormulaParser()

    var visitStates: [CellCoordinate: VisitState] = [:]
    var activeCycleNodes: Set<CellCoordinate> = []
    var activeNamedStack: Set<String> = []
    var spillRanges: [CellCoordinate: CellRange] = [:]
    var spilledCellsByAnchor: [CellCoordinate: [CellAddress: CellValue]] = [:]
    var spillOwnerByTarget: [CellCoordinate: CellCoordinate] = [:]
    var preExistingNonBlankStaticCells: Set<CellCoordinate> = []
    var sheetDimensions: [Int: SheetUsedDimensions] = [:]
    var formulaCoords: [CellCoordinate] = []
    var sheetFormulaCoords: [Int: [CellCoordinate]] = [:]
    var subtotalCells: Set<CellCoordinate> = []
    var sheetIndexByLowerName: [String: Int] = [:]
    var definedNamesByLower: [String: String] = [:]
    var sheetDefinedNamesByLower: [Int: [String: String]] = [:]
    var tablesByLowerName: [String: SpreadsheetTable] = [:]
    var tablesBySheetIndex: [Int: [SpreadsheetTable]] = [:]
    var columnLookupCache: [VectorSliceKey: ColumnLookupIndex] = [:]
    var columnCriteriaCache: [VectorSliceKey: ColumnCriteriaIndex] = [:]
    var isIterativePass: Bool = false
    var didMultiCellSpillInPass: Bool = false
    var lambdaCallDepth: Int = 0

    init(workbook: Workbook, options: FormulaEvaluationOptions, prepareForFullRecalc: Bool) {
        self.workbook = workbook
        self.options = options
        if prepareForFullRecalc {
            clearPreviousSpillArtifacts()
        }
        rebuildMetadataIndex()
    }

    private mutating func clearPreviousSpillArtifacts() {
        for sIdx in workbook.sheets.indices {
            var toRemove: [CellAddress] = []
            for (addr, var cell) in workbook.sheets[sIdx].cells {
                if cell.isSpilledValue && cell.formula == nil {
                    if cell.style == CellStyle() && cell.hyperlink == nil && cell.phoneticText == nil {
                        toRemove.append(addr)
                    } else {
                        cell.value = .blank
                        cell.isSpilledValue = false
                        workbook.sheets[sIdx].cells[addr] = cell
                    }
                } else if cell.spillTargetRange != nil {
                    cell.spillTargetRange = nil
                    workbook.sheets[sIdx].cells[addr] = cell
                }
            }
            for addr in toRemove {
                workbook.sheets[sIdx].cells.removeValue(forKey: addr)
            }
        }
        spillRanges.removeAll(keepingCapacity: true)
        spilledCellsByAnchor.removeAll(keepingCapacity: true)
        spillOwnerByTarget.removeAll(keepingCapacity: true)
    }

    mutating func retractSpillForAnchor(_ origin: CellCoordinate) {
        if let prevRange = spillRanges.removeValue(forKey: origin) {
            invalidateSliceCaches(onSheet: origin.sheetIndex, intersecting: prevRange)
        }
        if let prevSpilled = spilledCellsByAnchor.removeValue(forKey: origin) {
            for addr in prevSpilled.keys where addr != origin.address {
                let targetCoord = CellCoordinate(sheetIndex: origin.sheetIndex, address: addr)
                if spillOwnerByTarget[targetCoord] == origin {
                    spillOwnerByTarget.removeValue(forKey: targetCoord)
                }
                if var cell = workbook.sheets[origin.sheetIndex].cells[addr],
                   cell.isSpilledValue && cell.formula == nil {
                    if cell.style == CellStyle() && cell.hyperlink == nil && cell.phoneticText == nil {
                        workbook.sheets[origin.sheetIndex].cells.removeValue(forKey: addr)
                    } else {
                        cell.value = .blank
                        cell.isSpilledValue = false
                        workbook.sheets[origin.sheetIndex].cells[addr] = cell
                    }
                }
            }
        }
        workbook.sheets[origin.sheetIndex].cells[origin.address]?.spillTargetRange = nil
    }

    private mutating func rebuildMetadataIndex() {
        sheetDimensions.removeAll(keepingCapacity: true)
        preExistingNonBlankStaticCells.removeAll(keepingCapacity: true)
        formulaCoords.removeAll(keepingCapacity: true)
        sheetFormulaCoords.removeAll(keepingCapacity: true)
        subtotalCells.removeAll(keepingCapacity: true)
        sheetIndexByLowerName.removeAll(keepingCapacity: true)
        definedNamesByLower.removeAll(keepingCapacity: true)
        sheetDefinedNamesByLower.removeAll(keepingCapacity: true)
        tablesByLowerName.removeAll(keepingCapacity: true)
        tablesBySheetIndex.removeAll(keepingCapacity: true)

        for (name, expr) in options.definedNames {
            definedNamesByLower[name.lowercased()] = expr
        }
        for table in options.tables {
            let key = table.name.lowercased()
            if tablesByLowerName[key] == nil { tablesByLowerName[key] = table }
        }

        for (sIdx, sheet) in workbook.sheets.enumerated() {
            indexSheetMetadata(sIdx: sIdx, sheet: sheet)
        }
    }

    private mutating func indexSheetMetadata(sIdx: Int, sheet: Worksheet) {
        let lowerSheet = sheet.name.lowercased()
        if sheetIndexByLowerName[lowerSheet] == nil {
            sheetIndexByLowerName[lowerSheet] = sIdx
        }
        if let scopedEntry = options.sheetDefinedNames.first(where: {
            $0.key.caseInsensitiveCompare(sheet.name) == .orderedSame
        }) {
            var map: [String: String] = [:]
            for (k, v) in scopedEntry.value { map[k.lowercased()] = v }
            sheetDefinedNamesByLower[sIdx] = map
        }

        var sheetTables: [SpreadsheetTable] = sheet.tables
        for optTable in options.tables where optTable.sheetName.caseInsensitiveCompare(sheet.name) == .orderedSame {
            if !sheetTables.contains(where: { $0.name.caseInsensitiveCompare(optTable.name) == .orderedSame }) {
                sheetTables.append(optTable)
            }
            let tKey = optTable.name.lowercased()
            if tablesByLowerName[tKey] == nil { tablesByLowerName[tKey] = optTable }
        }
        for st in sheet.tables {
            let tKey = st.name.lowercased()
            if tablesByLowerName[tKey] == nil { tablesByLowerName[tKey] = st }
        }
        tablesBySheetIndex[sIdx] = sheetTables

        var maxR = 1, maxC = 1
        var sheetFormulas: [CellCoordinate] = []
        for (addr, cell) in sheet.cells {
            let hasF = Self.isNonEmptyFormula(cell.formula)
            if hasF {
                let coord = CellCoordinate(sheetIndex: sIdx, address: addr)
                sheetFormulas.append(coord)
                if let f = cell.formula, Self.containsSubtotalOrAggregateKeyword(f) {
                    subtotalCells.insert(coord)
                }
            }
            if hasF || cell.value != .blank {
                if addr.row > maxR { maxR = addr.row }
                if addr.column > maxC { maxC = addr.column }
            }
            if !hasF && cell.value != .blank && !cell.isSpilledValue {
                preExistingNonBlankStaticCells.insert(CellCoordinate(sheetIndex: sIdx, address: addr))
            }
            if let sr = cell.spillTargetRange, hasF {
                registerInitialSpill(sIdx: sIdx, anchorAddr: addr, spillRange: sr)
            }
        }
        sheetFormulas.sort { $0.address < $1.address }
        sheetFormulaCoords[sIdx] = sheetFormulas
        formulaCoords.append(contentsOf: sheetFormulas)

        for table in sheetTables {
            let norm = table.range.normalized
            if norm.end.row > maxR { maxR = norm.end.row }
            if norm.end.column > maxC { maxC = norm.end.column }
        }
        sheetDimensions[sIdx] = SheetUsedDimensions(maxRow: maxR, maxColumn: maxC)
    }

    private mutating func registerInitialSpill(sIdx: Int, anchorAddr: CellAddress, spillRange: CellRange) {
        let anchorCoord = CellCoordinate(sheetIndex: sIdx, address: anchorAddr)
        spillRanges[anchorCoord] = spillRange
        let norm = spillRange.normalized
        for r in norm.start.row...norm.end.row {
            for c in norm.start.column...norm.end.column {
                let a = CellAddress(uncheckedRow: r, column: c)
                if a != anchorAddr {
                    spillOwnerByTarget[CellCoordinate(sheetIndex: sIdx, address: a)] = anchorCoord
                }
            }
        }
    }

    static func isNonEmptyFormula(_ f: String?) -> Bool {
        guard let f, !f.isEmpty else { return false }
        return f.utf8.contains { $0 != 32 && $0 != 9 && $0 != 10 && $0 != 13 }
    }

    private static func containsSubtotalOrAggregateKeyword(_ formula: String) -> Bool {
        let bytes = Array(formula.uppercased().utf8)
        let subBytes = Array("SUBTOTAL".utf8)
        let aggBytes = Array("AGGREGATE".utf8)
        func hasCall(_ target: [UInt8]) -> Bool {
            let n = target.count
            guard bytes.count > n else { return false }
            for i in 0...(bytes.count - n - 1) {
                if i > 0 {
                    let prev = bytes[i - 1]
                    let isIdent = (prev >= 65 && prev <= 90) || (prev >= 48 && prev <= 57) || prev == 95
                    if isIdent { continue }
                }
                var match = true
                for j in 0..<n where bytes[i + j] != target[j] { match = false; break }
                if !match { continue }
                var k = i + n
                while k < bytes.count && (bytes[k] == 32 || bytes[k] == 9) { k += 1 }
                if k < bytes.count && bytes[k] == 40 { return true }
            }
            return false
        }
        return hasCall(subBytes) || hasCall(aggBytes)
    }

    func usedDimensions(forSheet sheetIndex: Int) -> SheetUsedDimensions {
        sheetDimensions[sheetIndex] ?? SheetUsedDimensions(maxRow: 1, maxColumn: 1)
    }

    func cellHasSubtotalOrAggregate(sheetIndex: Int, address: CellAddress) -> Bool {
        subtotalCells.contains(CellCoordinate(sheetIndex: sheetIndex, address: address))
    }

    mutating func ensureFormulasEvaluated(onSheet sheetIndex: Int, in range: CellRange) {
        guard !isIterativePass else { return }
        if !spillRanges.isEmpty {
            let overlappingAnchors = spillRanges.compactMap { entry -> CellCoordinate? in
                guard entry.key.sheetIndex == sheetIndex,
                      entry.value.intersection(with: range) != nil else { return nil }
                return entry.key
            }
            for anchor in overlappingAnchors {
                _ = ensureCellEvaluated(anchor)
            }
        }
        guard let list = sheetFormulaCoords[sheetIndex], !list.isEmpty else { return }
        for coord in list where range.contains(coord.address) {
            _ = ensureCellEvaluated(coord)
        }
    }
}

// MARK: - Vectorized Lookup/Criteria Caches, Recalculation & AST Evaluation

extension FormulaEvaluationEngine {
    mutating func cachedLookupIndex(for key: VectorSliceKey) -> ColumnLookupIndex {
        if let hit = columnLookupCache[key], !isIterativePass { return hit }
        let sliceRange = CellRange(
            uncheckedStart: CellAddress(uncheckedRow: key.startRow, column: key.startCol),
            end: CellAddress(uncheckedRow: key.endRow, column: key.endCol)
        )
        ensureFormulasEvaluated(onSheet: key.sheetIndex, in: sliceRange)

        let isVertical = (key.startCol == key.endCol)
        let count = isVertical ? (key.endRow - key.startRow + 1) : (key.endCol - key.startCol + 1)
        var values = [ScalarValue](repeating: .blank, count: max(0, count))
        var firstExact: [LookupKey: Int] = [:]
        var lastExact: [LookupKey: Int] = [:]
        let uses1904 = workbook.uses1904DateSystem
        let sheetCells = workbook.sheets[key.sheetIndex].cells

        if isVertical {
            let col = key.startCol
            let dims = usedDimensions(forSheet: key.sheetIndex)
            let scanEndRow = min(key.endRow, max(key.startRow, dims.maxRow))
            if scanEndRow >= key.startRow {
                if (scanEndRow - key.startRow + 1) > sheetCells.count * 2 {
                    for (addr, cell) in sheetCells
                    where addr.column == col && addr.row >= key.startRow && addr.row <= scanEndRow {
                        values[addr.row - key.startRow] = ScalarValue(cell.value)
                    }
                    for idx in 0...(scanEndRow - key.startRow) where values[idx] != .blank {
                        if let lk = LookupKey(scalar: values[idx], uses1904: uses1904) {
                            if firstExact[lk] == nil { firstExact[lk] = idx }
                            lastExact[lk] = idx
                        }
                    }
                } else {
                    for r in key.startRow...scanEndRow {
                        let idx = r - key.startRow
                        if let cell = sheetCells[CellAddress(uncheckedRow: r, column: col)] {
                            let sv = ScalarValue(cell.value)
                            values[idx] = sv
                            if let lk = LookupKey(scalar: sv, uses1904: uses1904) {
                                if firstExact[lk] == nil { firstExact[lk] = idx }
                                lastExact[lk] = idx
                            }
                        }
                    }
                }
            }
        } else {
            let row = key.startRow
            let dims = usedDimensions(forSheet: key.sheetIndex)
            let scanEndCol = min(key.endCol, max(key.startCol, dims.maxColumn))
            if scanEndCol >= key.startCol {
                for c in key.startCol...scanEndCol {
                    let idx = c - key.startCol
                    if let cell = sheetCells[CellAddress(uncheckedRow: row, column: c)] {
                        let sv = ScalarValue(cell.value)
                        values[idx] = sv
                        if let lk = LookupKey(scalar: sv, uses1904: uses1904) {
                            if firstExact[lk] == nil { firstExact[lk] = idx }
                            lastExact[lk] = idx
                        }
                    }
                }
            }
        }

        let built = ColumnLookupIndex(values: values, firstExact: firstExact, lastExact: lastExact)
        if !isIterativePass { columnLookupCache[key] = built }
        return built
    }

    mutating func cachedCriteriaIndex(for key: VectorSliceKey) -> ColumnCriteriaIndex {
        if let hit = columnCriteriaCache[key], !isIterativePass { return hit }
        let sliceRange = CellRange(
            uncheckedStart: CellAddress(uncheckedRow: key.startRow, column: key.startCol),
            end: CellAddress(uncheckedRow: key.endRow, column: key.endCol)
        )
        ensureFormulasEvaluated(onSheet: key.sheetIndex, in: sliceRange)

        let isVertical = (key.startCol == key.endCol)
        let count = max(0, isVertical ? (key.endRow - key.startRow + 1) : (key.endCol - key.startCol + 1))
        var scalars = [ScalarValue](repeating: .blank, count: count)
        let sheetCells = workbook.sheets[key.sheetIndex].cells

        if isVertical && count > sheetCells.count * 2 {
            let col = key.startCol
            for (addr, cell) in sheetCells where addr.column == col && addr.row >= key.startRow && addr.row <= key.endRow {
                scalars[addr.row - key.startRow] = ScalarValue(cell.value)
            }
        } else if isVertical {
            let col = key.startCol
            for idx in 0..<count {
                if let cell = sheetCells[CellAddress(uncheckedRow: key.startRow + idx, column: col)] {
                    scalars[idx] = ScalarValue(cell.value)
                }
            }
        } else {
            let row = key.startRow
            for idx in 0..<count {
                if let cell = sheetCells[CellAddress(uncheckedRow: row, column: key.startCol + idx)] {
                    scalars[idx] = ScalarValue(cell.value)
                }
            }
        }

        let built = Self.buildCriteriaBuckets(scalars: scalars, uses1904: workbook.uses1904DateSystem)
        if !isIterativePass { columnCriteriaCache[key] = built }
        return built
    }

    private static func buildCriteriaBuckets(scalars: [ScalarValue], uses1904: Bool) -> ColumnCriteriaIndex {
        let count = scalars.count
        var numericValues = [Double](repeating: .nan, count: count)
        var exactBuckets: [LookupKey: [Int]] = [:]
        var emptyOnlyRows: [Int] = []
        var emptyOrEmptyStringRows: [Int] = []
        var nonBlankCount = 0

        for idx in 0..<count {
            switch scalars[idx] {
            case .blank:
                emptyOnlyRows.append(idx)
                emptyOrEmptyStringRows.append(idx)
            case .number(let n) where n.isFinite:
                nonBlankCount += 1
                numericValues[idx] = n
                exactBuckets[.number(SpreadsheetFormat.canonical15DigitBits(n)), default: []].append(idx)
            case .date(let d):
                nonBlankCount += 1
                let serial = ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
                numericValues[idx] = serial
                exactBuckets[.number(SpreadsheetFormat.canonical15DigitBits(serial)), default: []].append(idx)
            case .text(let s):
                if s.isEmpty {
                    emptyOrEmptyStringRows.append(idx)
                } else {
                    nonBlankCount += 1
                    exactBuckets[.text(s.lowercased()), default: []].append(idx)
                    if let parsedNum = Double(s.trimmingCharacters(in: .whitespaces)), parsedNum.isFinite {
                        let bits = SpreadsheetFormat.canonical15DigitBits(parsedNum)
                        exactBuckets[.number(bits), default: []].append(idx)
                    }
                }
            case .boolean(let b):
                nonBlankCount += 1
                exactBuckets[.boolean(b), default: []].append(idx)
            case .error, .number:
                nonBlankCount += 1
            }
        }

        return ColumnCriteriaIndex(
            length: count, scalars: scalars, numericValues: numericValues, exactBuckets: exactBuckets,
            emptyOnlyRows: emptyOnlyRows, emptyOrEmptyStringRows: emptyOrEmptyStringRows,
            nonBlankAndNonEmptyStringCount: nonBlankCount
        )
    }

    mutating func invalidateSliceCaches(onSheet sheetIndex: Int, intersecting range: CellRange) {
        if !columnLookupCache.isEmpty {
            let drop = columnLookupCache.keys.filter { k in
                k.sheetIndex == sheetIndex &&
                k.startRow <= range.end.row && range.start.row <= k.endRow &&
                k.startCol <= range.end.column && range.start.column <= k.endCol
            }
            for k in drop { columnLookupCache.removeValue(forKey: k) }
        }
        if !columnCriteriaCache.isEmpty {
            let drop = columnCriteriaCache.keys.filter { k in
                k.sheetIndex == sheetIndex &&
                k.startRow <= range.end.row && range.start.row <= k.endRow &&
                k.startCol <= range.end.column && range.start.column <= k.endCol
            }
            for k in drop { columnCriteriaCache.removeValue(forKey: k) }
        }
    }

    // MARK: - Full Workbook Recalculation

    mutating func recalculateAll() {
        if let iterOpts = options.iterativeCalculation {
            runIterativeRecalculation(iterativeOptions: iterOpts)
            return
        }

        let maxPasses = 4
        for pass in 0..<maxPasses {
            visitStates.removeAll(keepingCapacity: true)
            activeCycleNodes.removeAll(keepingCapacity: true)
            columnLookupCache.removeAll(keepingCapacity: true)
            columnCriteriaCache.removeAll(keepingCapacity: true)
            isIterativePass = false
            didMultiCellSpillInPass = false

            let formulaSnapBefore = pass > 0 ? captureFormulaValuesSnapshot() : [:]
            let spillSnapBefore = pass > 0 ? spilledCellsByAnchor : [:]

            for coord in formulaCoords where visitStates[coord, default: .unvisited] == .unvisited {
                _ = evaluateFormulaCellDFS(coord)
            }

            if pass == 0 && !didMultiCellSpillInPass && spilledCellsByAnchor.isEmpty {
                break
            }
            if pass > 0 &&
               captureFormulaValuesSnapshot() == formulaSnapBefore &&
               spilledCellsByAnchor == spillSnapBefore {
                break
            }
        }
    }

    private func captureFormulaValuesSnapshot() -> [CellCoordinate: CellValue] {
        var snap: [CellCoordinate: CellValue] = [:]
        snap.reserveCapacity(formulaCoords.count)
        for coord in formulaCoords {
            snap[coord] = workbook.sheets[coord.sheetIndex].cells[coord.address]?.value ?? .blank
        }
        return snap
    }

    private mutating func runIterativeRecalculation(iterativeOptions: IterativeCalculationOptions) {
        isIterativePass = true
        for coord in formulaCoords {
            if let existingVal = workbook.sheets[coord.sheetIndex].cells[coord.address]?.value {
                if existingVal == .blank {
                    workbook.sheets[coord.sheetIndex].cells[coord.address]?.value = .number(0.0)
                } else if case .error = existingVal {
                    workbook.sheets[coord.sheetIndex].cells[coord.address]?.value = .number(0.0)
                }
            }
        }

        for _ in 0..<iterativeOptions.maxIterations {
            var maxDelta = 0.0
            var anyNonConverged = false
            columnLookupCache.removeAll(keepingCapacity: true)
            columnCriteriaCache.removeAll(keepingCapacity: true)

            for coord in formulaCoords {
                let prevVal = workbook.sheets[coord.sheetIndex].cells[coord.address]?.value ?? .blank
                guard let formulaStr = workbook.sheets[coord.sheetIndex].cells[coord.address]?.formula else { continue }
                let ctx = EvaluationContext(sheetIndex: coord.sheetIndex, currentAddress: coord.address)
                let evalResult = evaluateFormulaString(formulaStr, context: ctx)
                applyEvaluatedResultToCell(evalResult, at: coord)
                let newVal = workbook.sheets[coord.sheetIndex].cells[coord.address]?.value ?? .blank

                switch (prevVal, newVal) {
                case (.number(let a), .number(let b)):
                    let delta = abs(b - a)
                    if delta > maxDelta { maxDelta = delta }
                    if delta > iterativeOptions.maxChange { anyNonConverged = true }
                default:
                    if prevVal != newVal { anyNonConverged = true }
                }
            }
            if !anyNonConverged && maxDelta <= iterativeOptions.maxChange { break }
        }
        isIterativePass = false
    }

    mutating func evaluateAdHoc(formula: String, sheetIndex: Int, address: CellAddress?) -> FormulaValue {
        guard sheetIndex >= 0 && sheetIndex < workbook.sheets.count else {
            return .scalar(.error(.ref))
        }
        let ctx = EvaluationContext(sheetIndex: sheetIndex, currentAddress: address)
        return evaluateFormulaString(formula, context: ctx)
    }

    // MARK: - 3-Color DFS Evaluation & Dynamic Array Spill Placement

    @discardableResult
    mutating func ensureCellEvaluated(_ coord: CellCoordinate) -> Bool {
        guard coord.sheetIndex >= 0 && coord.sheetIndex < workbook.sheets.count else { return false }
        guard let cell = workbook.sheets[coord.sheetIndex].cells[coord.address],
              Self.isNonEmptyFormula(cell.formula) else {
            return true
        }
        if isIterativePass { return true }

        switch visitStates[coord, default: .unvisited] {
        case .visited:
            return true
        case .visiting:
            activeCycleNodes.insert(coord)
            return false
        case .unvisited:
            return evaluateFormulaCellDFS(coord)
        }
    }

    @discardableResult
    private mutating func evaluateFormulaCellDFS(_ coord: CellCoordinate) -> Bool {
        visitStates[coord] = .visiting
        guard let formulaStr = workbook.sheets[coord.sheetIndex].cells[coord.address]?.formula else {
            visitStates[coord] = .visited
            return true
        }

        let ctx = EvaluationContext(sheetIndex: coord.sheetIndex, currentAddress: coord.address)
        let cycleCountBefore = activeCycleNodes.count
        let result = evaluateFormulaString(formulaStr, context: ctx)

        if activeCycleNodes.contains(coord) || activeCycleNodes.count > cycleCountBefore {
            retractSpillForAnchor(coord)
            workbook.sheets[coord.sheetIndex].cells[coord.address]?.value = .error(ExcelError.calc.rawValue)
            workbook.sheets[coord.sheetIndex].cells[coord.address]?.spillTargetRange = nil
            activeCycleNodes.remove(coord)
            visitStates[coord] = .visited
            return false
        }

        applyEvaluatedResultToCell(result, at: coord)
        visitStates[coord] = .visited
        return true
    }

    private mutating func applyEvaluatedResultToCell(_ result: FormulaValue, at origin: CellCoordinate) {
        retractSpillForAnchor(origin)

        let matrix = valueToMatrix(result)
        let rows = matrix.count, cols = matrix.first?.count ?? 1

        if rows <= 1 && cols <= 1 {
            let scalar = matrix.first?.first ?? .blank
            let cellVal = scalar.toCellValue(treatBlankAsZero: true)
            let singleRange = CellRange(uncheckedStart: origin.address, end: origin.address)
            workbook.sheets[origin.sheetIndex].cells[origin.address]?.value = cellVal
            workbook.sheets[origin.sheetIndex].cells[origin.address]?.spillTargetRange = nil
            spillRanges[origin] = singleRange
            invalidateSliceCaches(onSheet: origin.sheetIndex, intersecting: singleRange)
            return
        }

        let endRow = origin.address.row + rows - 1, endCol = origin.address.column + cols - 1
        if endRow > CellAddress.maxRow || endCol > CellAddress.maxColumn {
            setSpillError(at: origin)
            return
        }

        let endAddr = CellAddress(uncheckedRow: endRow, column: endCol)
        let targetRange = CellRange(uncheckedStart: origin.address, end: endAddr)

        if isSpillRangeBlocked(origin: origin, rows: rows, cols: cols, targetRange: targetRange) {
            setSpillError(at: origin)
            return
        }

        commitMultiCellSpill(
            origin: origin, matrix: matrix, rows: rows, cols: cols,
            endRow: endRow, endCol: endCol, targetRange: targetRange
        )
    }

    private func isSpillRangeBlocked(
        origin: CellCoordinate, rows: Int, cols: Int, targetRange: CellRange
    ) -> Bool {
        let merged = workbook.sheets[origin.sheetIndex].mergedRanges
        if merged.contains(where: { $0.normalized.intersection(with: targetRange) != nil }) {
            return true
        }
        if let sheetTables = tablesBySheetIndex[origin.sheetIndex],
           sheetTables.contains(where: { $0.range.normalized.intersection(with: targetRange) != nil }) {
            return true
        }
        for rOffset in 0..<rows {
            for cOffset in 0..<cols where !(rOffset == 0 && cOffset == 0) {
                let targetAddr = CellAddress(
                    uncheckedRow: origin.address.row + rOffset, column: origin.address.column + cOffset
                )
                let targetCoord = CellCoordinate(sheetIndex: origin.sheetIndex, address: targetAddr)
                if preExistingNonBlankStaticCells.contains(targetCoord) { return true }
                if let existingOwner = spillOwnerByTarget[targetCoord], existingOwner != origin { return true }
                if let existing = workbook.sheets[origin.sheetIndex].cells[targetAddr] {
                    if Self.isNonEmptyFormula(existing.formula) ||
                       (existing.value != .blank && !existing.isSpilledValue) {
                        return true
                    }
                }
            }
        }
        return false
    }

    private mutating func commitMultiCellSpill(
        origin: CellCoordinate, matrix: [[ScalarValue]], rows: Int, cols: Int,
        endRow: Int, endCol: Int, targetRange: CellRange
    ) {
        didMultiCellSpillInPass = true
        spillRanges[origin] = targetRange
        workbook.sheets[origin.sheetIndex].cells[origin.address]?.spillTargetRange = targetRange

        let prevDims = sheetDimensions[origin.sheetIndex] ?? SheetUsedDimensions(maxRow: 1, maxColumn: 1)
        sheetDimensions[origin.sheetIndex] = SheetUsedDimensions(
            maxRow: max(prevDims.maxRow, endRow), maxColumn: max(prevDims.maxColumn, endCol)
        )

        var anchorMap: [CellAddress: CellValue] = [:]
        anchorMap.reserveCapacity(rows * cols)

        for rOffset in 0..<rows {
            for cOffset in 0..<cols {
                let targetAddr = CellAddress(
                    uncheckedRow: origin.address.row + rOffset, column: origin.address.column + cOffset
                )
                let cellVal = matrix[rOffset][cOffset].toCellValue(treatBlankAsZero: true)
                anchorMap[targetAddr] = cellVal
                if rOffset == 0 && cOffset == 0 {
                    workbook.sheets[origin.sheetIndex].cells[targetAddr]?.value = cellVal
                } else {
                    let targetCoord = CellCoordinate(sheetIndex: origin.sheetIndex, address: targetAddr)
                    spillOwnerByTarget[targetCoord] = origin
                    if workbook.sheets[origin.sheetIndex].cells[targetAddr] != nil {
                        workbook.sheets[origin.sheetIndex].cells[targetAddr]?.value = cellVal
                        workbook.sheets[origin.sheetIndex].cells[targetAddr]?.isSpilledValue = true
                    } else {
                        var spilledCell = Cell(cellVal)
                        spilledCell.isSpilledValue = true
                        workbook.sheets[origin.sheetIndex].cells[targetAddr] = spilledCell
                    }
                }
            }
        }
        spilledCellsByAnchor[origin] = anchorMap
        invalidateSliceCaches(onSheet: origin.sheetIndex, intersecting: targetRange)
    }

    private mutating func setSpillError(at origin: CellCoordinate) {
        let singleRange = CellRange(uncheckedStart: origin.address, end: origin.address)
        workbook.sheets[origin.sheetIndex].cells[origin.address]?.value = .error(ExcelError.spill.rawValue)
        workbook.sheets[origin.sheetIndex].cells[origin.address]?.spillTargetRange = nil
        spillRanges[origin] = singleRange
        invalidateSliceCaches(onSheet: origin.sheetIndex, intersecting: singleRange)
    }

    // MARK: - AST Caching & Expression Evaluation

    func parseCached(_ formula: String) -> Result<FormulaAST, ExcelError> {
        SharedFormulaASTCache.shared.parse(formula, using: parser)
    }

    mutating func evaluateFormulaString(_ formula: String, context: EvaluationContext) -> FormulaValue {
        switch parseCached(formula) {
        case .success(let ast): return evaluateAST(ast, context: context)
        case .failure(let err): return .scalar(.error(err))
        }
    }

    mutating func evaluateAST(_ ast: FormulaAST, context: EvaluationContext) -> FormulaValue {
        switch ast {
        case .omitted: return .omitted
        case .number(let n): return .scalar(n.isFinite ? .number(n) : .error(.num))
        case .string(let s): return .scalar(.text(s))
        case .boolean(let b): return .scalar(.boolean(b))
        case .error(let e): return .scalar(.error(e))
        case .cell, .columnRange, .rowRange, .named, .structuredReference:
            return evaluateReferenceAST(ast, context: context)
        case .arrayLiteral(let rowsAST):
            return .array(rowsAST.map { rowAST in
                rowAST.map { singleScalar(from: evaluateAST($0, context: context), context: context) }
            })
        case .spillRange(let inner):
            return resolveSpillOperator(on: evaluateAST(inner, context: context))
        case .implicitIntersection(let inner):
            return applyImplicitIntersection(on: evaluateAST(inner, context: context), context: context)
        case .unary(let op, let inner):
            return applyUnaryOperator(op, to: evaluateAST(inner, context: context))
        case .percent(let inner):
            let val = evaluateAST(inner, context: context)
            let uses1904 = workbook.uses1904DateSystem
            return liftUnary(val) { scalar in
                switch Self.staticCoerceNumber(scalar, uses1904: uses1904) {
                case .success(let n):
                    let res = n / 100.0
                    return res.isFinite ? .number(res) : .error(.num)
                case .failure(let err):
                    return .error(err)
                }
            }
        case .binary(let op, let lhsAST, let rhsAST):
            return applyBinaryOperator(
                op, lhs: evaluateAST(lhsAST, context: context), rhs: evaluateAST(rhsAST, context: context)
            )
        case .functionCall(let name, let args):
            return evaluateFunction(name: name, arguments: args, context: context)
        case .invocation(let calleeAST, let argASTs):
            let calleeVal = evaluateAST(calleeAST, context: context)
            if case .scalar(.error(let e)) = calleeVal { return .scalar(.error(e)) }
            guard case .lambda(let closure) = calleeVal else { return .scalar(.error(.value)) }
            let evaluatedArgs = argASTs.map { $0 == .omitted ? .omitted : evaluateAST($0, context: context) }
            return invokeLambda(closure, arguments: evaluatedArgs, currentAddress: context.currentAddress)
        }
    }

    private mutating func evaluateReferenceAST(_ ast: FormulaAST, context: EvaluationContext) -> FormulaValue {
        switch ast {
        case .cell(let sheetQual, let address, _, _):
            guard let (sStart, sEnd) = resolveSheetQualifier(sheetQual, defaultSheet: context.sheetIndex) else {
                return .scalar(.error(.ref))
            }
            return .reference(EvaluatedReference(area: ReferenceArea(
                startSheetIndex: sStart, endSheetIndex: sEnd,
                rawRange: CellRange(uncheckedStart: address, end: address)
            )))
        case .columnRange(let sheetQual, let c1, _, let c2, _):
            guard let (sStart, sEnd) = resolveSheetQualifier(sheetQual, defaultSheet: context.sheetIndex) else {
                return .scalar(.error(.ref))
            }
            let range = CellRange(
                uncheckedStart: CellAddress(uncheckedRow: 1, column: min(c1, c2)),
                end: CellAddress(uncheckedRow: CellAddress.maxRow, column: max(c1, c2))
            )
            return .reference(EvaluatedReference(area: ReferenceArea(
                startSheetIndex: sStart, endSheetIndex: sEnd, rawRange: range, isFullColumn: true, isFullRow: false
            )))
        case .rowRange(let sheetQual, let r1, _, let r2, _):
            guard let (sStart, sEnd) = resolveSheetQualifier(sheetQual, defaultSheet: context.sheetIndex) else {
                return .scalar(.error(.ref))
            }
            let range = CellRange(
                uncheckedStart: CellAddress(uncheckedRow: min(r1, r2), column: 1),
                end: CellAddress(uncheckedRow: max(r1, r2), column: CellAddress.maxColumn)
            )
            return .reference(EvaluatedReference(area: ReferenceArea(
                startSheetIndex: sStart, endSheetIndex: sEnd, rawRange: range, isFullColumn: false, isFullRow: true
            )))
        case .named(let sheetQual, let name):
            return resolveNamedIdentifier(sheetQual: sheetQual, name: name, context: context)
        case .structuredReference(let sref):
            return resolveStructuredReference(sref, context: context)
        default:
            return .scalar(.error(.ref))
        }
    }

    mutating func invokeLambda(
        _ closure: LambdaClosure,
        arguments: [FormulaValue],
        currentAddress: CellAddress?
    ) -> FormulaValue {
        guard arguments.count <= closure.parameters.count else { return .scalar(.error(.value)) }
        guard lambdaCallDepth < 48 else { return .scalar(.error(.num)) }
        var bindings = closure.capturedBindings
        for (idx, paramName) in closure.parameters.enumerated() {
            bindings[paramName] = idx < arguments.count ? arguments[idx] : .omitted
        }
        let callCtx = EvaluationContext(
            sheetIndex: closure.capturedSheetIndex,
            currentAddress: currentAddress,
            localBindings: bindings
        )
        lambdaCallDepth += 1
        defer { lambdaCallDepth -= 1 }
        return evaluateAST(closure.body, context: callCtx)
    }
}
