#if !os(WASI)
import Dispatch
#endif
import Foundation

// MARK: - Evaluation, Spilling and Caches

/// Records that a formula used something this engine cannot provide: a function, argument or syntax it does not implement,
/// or another workbook. Its cell then keeps the saved result. A class, so that nonmutating lookups can record it.
final class MissingInput {
    var wasNeeded = false
    var arrayLimitFailures = 0
    /// Cells and operations that the calculation may still use, or `nil` for no limit.
    private(set) var remainingWork: Int?

    init(workLimit: Int? = nil) {
        remainingWork = workLimit
    }

    var isWorkUsedUp: Bool { remainingWork.map { $0 <= 0 } ?? false }

    /// The search for certain errors evaluates arguments again, which would take forever in functions that call themselves. So
    /// each cell has a limit for it. Beyond that, the saved result stays.
    struct Search {
        var depth = 0
        var remainingWork = 500_000
    }
    var search = Search()

    /// Nothing that is evaluated now counts any more.
    var isSearchUsedUp: Bool { search.depth > 0 && search.remainingWork <= 0 }

    func spend(_ work: Int) {
        if search.depth > 0 { search.remainingWork -= work }
        if let remainingWork, remainingWork > 0 { self.remainingWork = remainingWork - work }
    }

    /// For the number of steps of a calculation that has no closed form. Millions of steps are fast; more are refused.
    func stepCount(_ count: Double) throws(ExcelError) -> Int {
        guard count.isFinite, count <= 10_000_000 else {
            wasNeeded = true
            throw .num
        }
        return max(0, Int(count))
    }

    func recordExternalWorkbook(_ qualifier: SheetQualifier?) {
        func isExternal(_ name: String) -> Bool {
            name.contains("[") && !name.hasPrefix("[0]")
        }
        switch qualifier {
        case .single(let name):
            if isExternal(name) { wasNeeded = true }
        case .range(let start, let end):
            if isExternal(start) || isExternal(end) { wasNeeded = true }
        case nil: break
        }
    }
}

struct FormulaEvaluationEngine {
    enum VisitState {
        case unvisited
        /// Scheduled on the explicit dependency stack; its AST has not started.
        case pending
        case visiting
        case visited
    }

    var workbook: Workbook
    let options: FormulaEvaluationOptions
    let parser = FormulaParser()

    var visitStates: [CellCoordinate: VisitState] = [:]
    /// Ranges whose formula cells have all reached `.visited` in this pass.
    var completedPrecedentRanges: Set<PrecedentRangeKey> = []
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
    /// By the place of the pivot table in the workbook.
    var pivotDataCache: [Int: PivotData] = [:]
    /// Formula cells keep the value they have, even if it is out of date.
    var usesSavedResults = false
    /// Formula cells that are being calculated, outermost first.
    private var evaluatingCells: [CellCoordinate] = []
    /// Cells that turned out to depend on themselves.
    private var circularCells: Set<CellCoordinate> = []
    private var isIterating = false
    /// The circular cells of an iteration with their saved values.
    private var iteratedCells: [CellCoordinate: CellValue] = [:]
    var didMultiCellSpillInPass: Bool = false
    let missingInput: MissingInput
    /// Matrices still held by enclosing logical functions while another argument is evaluated.
    var retainedArrayCells = 0
    var lambdaCallDepth: Int = 0
    private var stackStart: UInt?
    var stackLimit = Self.defaultStackLimit
    private(set) var ranOutOfStack = false

    init(workbook: Workbook, options: FormulaEvaluationOptions, prepareForFullRecalc: Bool, workLimit: Int? = nil) {
        missingInput = MissingInput(workLimit: workLimit)
        self.workbook = workbook
        self.options = options
        indexSavedSpills(removingOrphans: prepareForFullRecalc)
        rebuildMetadataIndex()
    }

    /// Keep saved spills until their anchor produces a replacement. A sparse range can span the entire grid.
    private mutating func indexSavedSpills(removingOrphans: Bool) {
        for sIdx in workbook.sheets.indices {
            let addresses = workbook.sheets[sIdx].cells.compactMap { address, cell in
                cell.isSpilledValue || cell.spillTargetRange != nil ? address : nil
            }
            var index = Worksheet.SpillIndex()
            for address in addresses.sorted() {
                // A result that was pasted somewhere else, or over another result, is a value like any other.
                if workbook.sheets[sIdx].cells[address]?.isSpilledValue == true, workbook.sheets[sIdx].isEdited(address) {
                    workbook.sheets[sIdx].cells[address]?.isSpilledValue = false
                }
                guard let cell = workbook.sheets[sIdx].cells[address] else { continue }
                let coord = CellCoordinate(sheetIndex: sIdx, address: address)
                if let range = cell.spillTargetRange, range.start == address, Self.isNonEmptyFormula(cell.formula) {
                    spillRanges[coord] = range
                    if range.start != range.end { index.insert(range) }
                } else if cell.isSpilledValue && cell.formula == nil {
                    if let anchor = index.anchor(at: address) {
                        let owner = CellCoordinate(sheetIndex: sIdx, address: anchor)
                        spillOwnerByTarget[coord] = owner
                        spilledCellsByAnchor[owner, default: [:]][address] = cell.value
                    } else if removingOrphans {
                        clearSpilledCell(coord)
                    }
                } else if removingOrphans {
                    workbook.sheets[sIdx].cells[address]?.spillTargetRange = nil
                }
            }
        }
    }

    private mutating func clearSpilledCell(_ coord: CellCoordinate) {
        guard var cell = workbook.sheets[coord.sheetIndex].cells[coord.address],
              cell.isSpilledValue && cell.formula == nil else { return }
        workbook.sheets[coord.sheetIndex].formulaResults.removeValue(forKey: coord.address)
        if cell.style == CellStyle() && cell.hyperlink == nil && cell.phoneticText == nil {
            workbook.sheets[coord.sheetIndex].cells.removeValue(forKey: coord.address)
        } else {
            cell.value = .blank
            cell.isSpilledValue = false
            workbook.sheets[coord.sheetIndex].cells[coord.address] = cell
        }
    }

    mutating func retractSpillForAnchor(_ origin: CellCoordinate) {
        if let prevRange = spillRanges.removeValue(forKey: origin) {
            invalidateSliceCaches(onSheetAt: origin.sheetIndex, intersecting: prevRange)
        }
        if let prevSpilled = spilledCellsByAnchor.removeValue(forKey: origin) {
            for addr in prevSpilled.keys where addr != origin.address {
                let targetCoord = CellCoordinate(sheetIndex: origin.sheetIndex, address: addr)
                if spillOwnerByTarget[targetCoord] == origin {
                    spillOwnerByTarget.removeValue(forKey: targetCoord)
                }
                clearSpilledCell(targetCoord)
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
            var isInText = false
            for i in 0...(bytes.count - n - 1) {
                if bytes[i] == UInt8(ascii: "\"") { isInText.toggle() }
                if isInText { continue }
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

    /// Prepares the range for being read. `isScanned` is false if an index can make that unnecessary.
    mutating func ensureFormulasEvaluated(onSheetAt sheetIndex: Int, in range: CellRange, isScanned: Bool = true) {
        guard isScanned || !usesSavedResults else { return }
        let filled = workbook.sheets[sheetIndex].cells.count
        missingInput.spend(Int(min(range.cellCount, Int64(filled))) + spillRanges.count)
        guard !usesSavedResults else { return }
        if !spillRanges.isEmpty { // only real multi-cell spills are recorded
            let overlappingAnchors = spillRanges.compactMap { entry -> CellCoordinate? in
                guard entry.key.sheetIndex == sheetIndex,
                      entry.value.intersection(with: range) != nil else { return nil }
                return entry.key
            }
            for anchor in overlappingAnchors {
                _ = ensureCellEvaluated(anchor)
            }
        }
        for coord in formulaCoordinates(onSheetAt: sheetIndex, in: range) {
            _ = ensureCellEvaluated(coord)
        }
    }
}

// MARK: - Vectorized Lookup/Criteria Caches, Recalculation and AST Evaluation

extension FormulaEvaluationEngine {
    mutating func cachedLookupIndex(for key: VectorSliceKey) -> ColumnLookupIndex {
        if let hit = columnLookupCache[key] { return hit }
        let sliceRange = CellRange(
            uncheckedStart: CellAddress(uncheckedRow: key.startRow, column: key.startCol),
            end: CellAddress(uncheckedRow: key.endRow, column: key.endCol)
        )
        ensureFormulasEvaluated(onSheetAt: key.sheetIndex, in: sliceRange)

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
        columnLookupCache[key] = built
        return built
    }

    mutating func cachedCriteriaIndex(for key: VectorSliceKey) -> ColumnCriteriaIndex {
        if let hit = columnCriteriaCache[key] { return hit }
        let sliceRange = CellRange(
            uncheckedStart: CellAddress(uncheckedRow: key.startRow, column: key.startCol),
            end: CellAddress(uncheckedRow: key.endRow, column: key.endCol)
        )
        ensureFormulasEvaluated(onSheetAt: key.sheetIndex, in: sliceRange)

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
        columnCriteriaCache[key] = built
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

    mutating func invalidateSliceCaches(onSheetAt sheetIndex: Int, intersecting range: CellRange) {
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
        pivotDataCache = pivotDataCache.filter { _, data in
            sheetIndexByLowerName[data.pivot.sourceSheetName.lowercased()] != sheetIndex
                || data.pivot.sourceRange.normalized.intersection(with: range) == nil
        }
    }

    // MARK: - Full Workbook Recalculation

    mutating func recalculateAll() {
        guard let iteration = options.iterativeCalculation else { return calculateInOrder() }
        // Only formulas that depend on themselves are repeated. All others need their precedents first, as always.
        var ordinary = self
        ordinary.calculateInOrder()
        #if !os(WASI)
        // The caller starts again with more stack. A counter must not have moved by then.
        if ordinary.ranOutOfStack && stackLimit == Self.defaultStackLimit {
            ranOutOfStack = true
            return
        }
        #endif
        if ordinary.circularCells.isEmpty {
            self = ordinary
        } else {
            iterate(over: ordinary.circularCells, options: iteration)
        }
    }

    private mutating func startPass() {
        visitStates.removeAll(keepingCapacity: true)
        for coord in iteratedCells.keys { visitStates[coord] = .visited }
        completedPrecedentRanges.removeAll(keepingCapacity: true)
        activeCycleNodes.removeAll(keepingCapacity: true)
        columnLookupCache.removeAll(keepingCapacity: true)
        columnCriteriaCache.removeAll(keepingCapacity: true)
        pivotDataCache.removeAll()
    }

    private mutating func calculateRemaining() {
        for coord in formulaCoords where visitStates[coord, default: .unvisited] == .unvisited {
            evaluateFormulaCellDFS(coord)
        }
    }

    private mutating func calculateInOrder() {
        let maxPasses = 4
        for pass in 0..<maxPasses {
            startPass()
            didMultiCellSpillInPass = false

            let formulaSnapBefore = pass > 0 ? captureFormulaValuesSnapshot() : [:]
            let spillSnapBefore = pass > 0 ? spilledCellsByAnchor : [:]

            calculateRemaining()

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

    /// Repeats the circular cells in the order of their addresses, as Excel does. Each step first calculates what they need,
    /// and the last step what depends on them.
    private mutating func iterate(over circular: Set<CellCoordinate>, options: IterativeCalculationOptions) {
        isIterating = true
        defer { isIterating = false }
        circular.forEach { includeInIteration($0) }
        for _ in 0..<options.maxIterations {
            startPass()
            let count = iteratedCells.count
            var hasConverged = true
            for coord in formulaCoords where iteratedCells[coord] != nil {
                let before = value(at: coord)
                evaluateFormulaCellDFS(coord)
                evaluateFormulaCellAST(coord)
                switch (before, value(at: coord)) {
                case (.number(let old), .number(let new)): if abs(new - old) > options.maxChange { hasConverged = false }
                case (let old, let new): if old != new { hasConverged = false }
                }
            }
            // Another branch of an IF can close a cycle that was not there before.
            calculateRemaining()
            if hasConverged && iteratedCells.count == count { break }
        }
        calculateInOrder()
    }

    private func value(at coord: CellCoordinate) -> CellValue {
        workbook.sheets[coord.sheetIndex].cells[coord.address]?.value ?? .blank
    }

    /// An iteration starts from the saved value, or from zero.
    private mutating func includeInIteration(_ coord: CellCoordinate) {
        guard iteratedCells[coord] == nil else { return }
        let saved = value(at: coord)
        iteratedCells[coord] = saved
        switch saved {
        case .blank, .error: workbook.sheets[coord.sheetIndex].cells[coord.address]?.value = .number(0)
        default: break
        }
    }

    mutating func evaluateAdHoc(formula: String, sheetIndex: Int, address: CellAddress?) -> FormulaValue {
        guard sheetIndex >= 0 && sheetIndex < workbook.sheets.count else {
            return .scalar(.error(.ref))
        }
        let ctx = EvaluationContext(sheetIndex: sheetIndex, currentAddress: address)
        return evaluateFormulaString(formula, context: ctx)
    }

    // MARK: - Evaluation Order and Spilling

    @discardableResult
    mutating func ensureCellEvaluated(_ coord: CellCoordinate) -> Bool {
        guard coord.sheetIndex >= 0 && coord.sheetIndex < workbook.sheets.count else { return false }
        guard !usesSavedResults, let cell = workbook.sheets[coord.sheetIndex].cells[coord.address],
              Self.isNonEmptyFormula(cell.formula) else {
            return true
        }
        switch visitStates[coord, default: .unvisited] {
        case .visited:
            return true
        case .visiting:
            let cycle = evaluatingCells.lastIndex(of: coord).map { evaluatingCells[$0...] } ?? []
            if isIterating {
                cycle.forEach { includeInIteration($0) }
                return true
            }
            circularCells.formUnion(cycle)
            activeCycleNodes.insert(coord)
            return false
        case .unvisited, .pending:
            return evaluateFormulaCellDFS(coord)
        }
    }

    /// Evaluates one formula cell's AST; `evaluateFormulaCellDFS` schedules its static precedents first.
    @discardableResult
    mutating func evaluateFormulaCellAST(_ coord: CellCoordinate) -> Bool {
        visitStates[coord] = .visiting
        evaluatingCells.append(coord)
        defer { evaluatingCells.removeLast() }
        guard !missingInput.isWorkUsedUp, let formulaStr = workbook.sheets[coord.sheetIndex].cells[coord.address]?.formula else {
            visitStates[coord] = .visited
            return true
        }

        var ctx = EvaluationContext(sheetIndex: coord.sheetIndex, currentAddress: coord.address)
        let source = workbook.sheets[coord.sheetIndex].cells[coord.address]
        ctx.usesImplicitIntersection = source?.usesImplicitIntersection == true
        ctx.fixedArray = source?.arrayRange(at: coord.address)
        let cycleCountBefore = activeCycleNodes.count
        let outerMissedInput = missingInput.wasNeeded, outerSearch = missingInput.search
        missingInput.wasNeeded = false
        missingInput.search = .init()
        let raw = evaluateFormulaString(formulaStr, context: ctx, isFromFile: source?.isFormulaFromFile == true)
        let result = ctx.usesImplicitIntersection ? applyImplicitIntersection(on: raw, context: ctx) : raw
        // Reading a reference can itself enter a cycle or need an unavailable input.
        let matrix = valueToMatrix(result)
        let missedInput = missingInput.wasNeeded
        (missingInput.wasNeeded, missingInput.search) = (outerMissedInput, outerSearch)
        guard !missingInput.isWorkUsedUp else {
            visitStates[coord] = .visited
            return true
        }

        if activeCycleNodes.contains(coord) || activeCycleNodes.count > cycleCountBefore {
            activeCycleNodes.remove(coord)
            visitStates[coord] = .visited
            // Excel leaves the last calculated value (or zero) when iteration is disabled.
            if let cell = workbook.sheets[coord.sheetIndex].cells[coord.address],
               cell.usesImplicitIntersection || cell.legacyArrayRange != nil {
                if cell.value == .blank { workbook.sheets[coord.sheetIndex].cells[coord.address]?.value = .number(0) }
                return true
            }
            retractSpillForAnchor(coord)
            workbook.sheets[coord.sheetIndex].cells[coord.address]?.value = .error(.calc)
            return false
        }

        // The application that saved the value could calculate it, so an error here would replace good data.
        let saved = iteratedCells[coord] ?? value(at: coord)
        if missedInput && source?.hasSavedResult == true && (saved != .blank || spillRanges[coord] != nil) {
            // An iteration may have started from zero instead.
            if isIterating { workbook.sheets[coord.sheetIndex].cells[coord.address]?.value = saved }
        } else {
            applyEvaluatedResultToCell(matrix, at: coord)
        }
        visitStates[coord] = .visited
        return true
    }

    private mutating func applyEvaluatedResultToCell(_ matrix: [[ScalarValue]], at origin: CellCoordinate) {
        let fixed = workbook.sheets[origin.sheetIndex].cells[origin.address]?.arrayRange(at: origin.address)
        if let fixed, fixed.cellCount > 1_048_576 { return }
        retractSpillForAnchor(origin)

        let rows = fixed?.rowCount ?? matrix.count
        let cols = fixed?.columnCount ?? matrix.first?.count ?? 1

        if rows <= 1 && cols <= 1 {
            let scalar = matrix.first?.first ?? .blank
            var cellVal = scalar.toCellValue(treatBlankAsZero: true)
            if workbook.precisionAsShown, case .number(let value) = cellVal,
               let code = workbook.sheets[origin.sheetIndex].cells[origin.address]?.formatCode,
               let digits = SpreadsheetFormat.decimalPlaces(code) {
                cellVal = .number(SpreadsheetFormat.roundDecimal(value, digits: digits, mode: .halfAwayFromZero))
            }
            let singleRange = CellRange(uncheckedStart: origin.address, end: origin.address)
            workbook.sheets[origin.sheetIndex].cells[origin.address]?.value = cellVal
            workbook.sheets[origin.sheetIndex].cells[origin.address]?.spillTargetRange = nil
            invalidateSliceCaches(onSheetAt: origin.sheetIndex, intersecting: singleRange)
            return
        }

        let endRow = origin.address.row + rows - 1, endCol = origin.address.column + cols - 1
        if endRow > CellAddress.maxRow || endCol > CellAddress.maxColumn {
            setSpillError(at: origin, rows: rows, columns: cols)
            return
        }

        let endAddr = CellAddress(uncheckedRow: endRow, column: endCol)
        let targetRange = CellRange(uncheckedStart: origin.address, end: endAddr)

        if fixed == nil && isSpillRangeBlocked(origin: origin, rows: rows, cols: cols, targetRange: targetRange) {
            setSpillError(at: origin, rows: rows, columns: cols)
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
        let fixed = workbook.sheets[origin.sheetIndex].cells[origin.address]?.legacyArrayRange != nil
        if !fixed { workbook.sheets[origin.sheetIndex].cells[origin.address]?.spillTargetRange = targetRange }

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
                let scalar = Self.broadcastElem(matrix, r: rOffset, c: cOffset) ?? .error(.na)
                let cellVal = scalar.toCellValue(treatBlankAsZero: true)
                anchorMap[targetAddr] = cellVal
                if rOffset == 0 && cOffset == 0 {
                    workbook.sheets[origin.sheetIndex].cells[targetAddr]?.value = cellVal
                } else {
                    let targetCoord = CellCoordinate(sheetIndex: origin.sheetIndex, address: targetAddr)
                    let existing = workbook.sheets[origin.sheetIndex].cells[targetAddr]
                    if fixed, existing?.formula != nil || workbook.sheets[origin.sheetIndex].isEdited(targetAddr) { continue }
                    spillOwnerByTarget[targetCoord] = origin
                    if existing != nil {
                        workbook.sheets[origin.sheetIndex].cells[targetAddr]?.value = cellVal
                        workbook.sheets[origin.sheetIndex].cells[targetAddr]?.isSpilledValue = !fixed
                    } else {
                        var spilledCell = Cell(cellVal)
                        spilledCell.isSpilledValue = !fixed
                        workbook.sheets[origin.sheetIndex].cells[targetAddr] = spilledCell
                    }
                    workbook.sheets[origin.sheetIndex].formulaResults[targetAddr] = FormulaResult(Cell(cellVal))
                }
            }
        }
        spilledCellsByAnchor[origin] = anchorMap
        invalidateSliceCaches(onSheetAt: origin.sheetIndex, intersecting: targetRange)
    }

    private mutating func setSpillError(at origin: CellCoordinate, rows: Int, columns: Int) {
        let singleRange = CellRange(uncheckedStart: origin.address, end: origin.address)
        workbook.sheets[origin.sheetIndex].cells[origin.address]?.value = .error(.spill)
        workbook.sheets[origin.sheetIndex].cells[origin.address]?.richError = RichError(
            error: .spill, column: columns - 1, row: rows - 1, subtype: 1
        )
        workbook.sheets[origin.sheetIndex].cells[origin.address]?.spillTargetRange = nil
        invalidateSliceCaches(onSheetAt: origin.sheetIndex, intersecting: singleRange)
    }

    // MARK: - AST Caching and Expression Evaluation

    func parseCached(_ formula: String) -> Result<FormulaAST, ExcelError> {
        SharedFormulaASTCache.shared.parse(formula, using: parser).map(\.ast)
    }

    /// A formula from a file is correct, so if it cannot be parsed, the parser lacks its syntax.
    mutating func evaluateFormulaString(_ formula: String, context: EvaluationContext, isFromFile: Bool = false) -> FormulaValue {
        switch SharedFormulaASTCache.shared.parse(formula, using: parser) {
        case .success(let parsed):
            var resolved = context
            resolved.functions = parsed.functions
            return evaluateAST(parsed.ast, context: resolved)
        case .failure(let err):
            if isFromFile { missingInput.wasNeeded = true }
            return .scalar(.error(err))
        }
    }

    /// Functions need very different amounts of stack for each level, so this measures it instead of counting levels.
    private func usesTooMuchStack() -> Bool {
        guard let stackStart else { return false }
        let position = Self.stackPosition()
        return max(position, stackStart) - min(position, stackStart) > stackLimit
    }

    #if os(WASI)
    /// No other thread can go on with more stack. docs/COMPATIBILITY.md asks for 1 MB.
    static let defaultStackLimit: UInt = 640 * 1024
    #else
    /// Threads other than the main one often have only 512 KB in total.
    static let defaultStackLimit: UInt = 256 * 1024

    #if DEBUG && os(Windows)
    static let largeStackLimit: UInt = 24 * 1024 * 1024
    #else
    static let largeStackLimit: UInt = 12 * 1024 * 1024
    #endif

    /// For the rare workbook with a formula that needs more than `defaultStackLimit`. The caller waits.
    static func onLargeStack<T>(_ work: @escaping () -> T) -> T {
        nonisolated(unsafe) let work = work
        nonisolated(unsafe) var result: T?
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            result = work()
            done.signal()
        }
        thread.stackSize = Int(largeStackLimit) + 4 * 1024 * 1024
        thread.qualityOfService = Thread.current.qualityOfService
        thread.start()
        done.wait()
        guard let result else { preconditionFailure("The thread signals only after it has a result") }
        return result
    }
    #endif

    @inline(never)
    private static func stackPosition() -> UInt {
        var marker: UInt8 = 0
        return withUnsafeMutablePointer(to: &marker) { UInt(bitPattern: $0) }
    }

    mutating func evaluateAST(_ ast: FormulaAST, context: EvaluationContext) -> FormulaValue {
        if stackStart == nil {
            stackStart = Self.stackPosition()
            defer { stackStart = nil }
            return evaluateNode(ast, context: context)
        }
        guard !usesTooMuchStack() else {
            ranOutOfStack = true
            missingInput.wasNeeded = true
            return .scalar(.error(.num))
        }
        // An operation takes as long as reading several cells.
        missingInput.spend(4)
        guard !missingInput.isWorkUsedUp else { return .scalar(.error(.num)) }
        guard !missingInput.isSearchUsedUp else {
            missingInput.wasNeeded = true
            return .scalar(.error(.num))
        }
        return evaluateNode(ast, context: context)
    }

    private mutating func evaluateNode(_ ast: FormulaAST, context: EvaluationContext) -> FormulaValue {
        switch ast {
        case .omitted: return .omitted
        case .number(let n): return .scalar(n.isFinite ? .number(n) : .error(.num))
        case .string(let s): return .scalar(.text(s))
        case .boolean(let b): return .scalar(.boolean(b))
        case .error(let e): return .scalar(.error(e))
        case .cell(let sheet, _, _, _), .columnRange(let sheet, _, _, _, _),
             .rowRange(let sheet, _, _, _, _), .named(let sheet, _):
            // Only evaluated branches need their inputs. Static dependency scheduling also visits unused branches.
            missingInput.recordExternalWorkbook(sheet)
            return evaluateReferenceAST(ast, context: context)
        case .structuredReference(let reference):
            return resolveStructuredReference(reference, context: context)
        case .arrayLiteral(let rowsAST):
            guard allowsArray(rows: rowsAST.count, columns: rowsAST.first?.count ?? 0) else { return .scalar(.error(.num)) }
            return .array(rowsAST.map { rowAST in
                rowAST.map { singleScalar(from: evaluateAST($0, context: context), context: context) }
            })
        case .spillRange(let inner):
            return resolveSpillOperator(on: evaluateAST(inner, context: context))
        case .implicitIntersection(let inner):
            return applyImplicitIntersection(on: evaluateAST(inner, context: context), context: context)
        case .unary(let op, let inner):
            return applyUnaryOperator(op, to: evaluateOperand(inner, context: context))
        case .percent(let inner):
            let val = evaluateOperand(inner, context: context)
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
            return evaluateBinary(op, lhsAST, rhsAST, isFinal: false, context: context)
        case .chain(let first, let links):
            return evaluateChain(first, links, isFinal: false, context: context)
        case .finalSum(.binary(let op, let lhsAST, let rhsAST)):
            return evaluateBinary(op, lhsAST, rhsAST, isFinal: true, context: context)
        case .finalSum(.chain(let first, let links)):
            return evaluateChain(first, links, isFinal: true, context: context)
        case .finalSum(let other):
            return evaluateNode(other, context: context)
        case .functionCall(let name, let args):
            let domain = context.functions[name] ?? FunctionDomain(name)
            return evaluateFunction(name: name, domain: domain, arguments: args, context: context)
        case .invocation(let calleeAST, let argASTs):
            let calleeVal = evaluateAST(calleeAST, context: context)
            if case .scalar(.error(let e)) = calleeVal { return .scalar(.error(e)) }
            guard case .lambda(let closure) = calleeVal else { return .scalar(.error(.value)) }
            let evaluatedArgs = argASTs.map { evaluateProvisionally($0, context: context) }
            return invokeLambda(closure, arguments: evaluatedArgs, currentAddress: context.currentAddress)
        }
    }

    private mutating func evaluateBinary(
        _ op: FormulaBinaryOperator, _ lhs: FormulaAST, _ rhs: FormulaAST, isFinal: Bool, context: EvaluationContext
    ) -> FormulaValue {
        let left = evaluateProvisionally(lhs, context: context)
        return use(applyBinaryOperator(op, lhs: left, expression: lhs, rhs: rhs, isFinal: isFinal, context: context))
    }

    private mutating func evaluateChain(
        _ first: FormulaAST, _ links: [FormulaChainLink], isFinal: Bool, context: EvaluationContext
    ) -> FormulaValue {
        var value = evaluateProvisionally(first, context: context)
        for (index, link) in links.enumerated() {
            value = applyBinaryOperator(
                link.op, lhs: value, expression: index == 0 ? first : nil, rhs: link.rhs,
                isFinal: isFinal && index == links.count - 1, context: context
            )
        }
        return use(value)
    }

    private mutating func evaluateReferenceAST(_ ast: FormulaAST, context: EvaluationContext) -> FormulaValue {
        switch ast {
        case .cell(let sheetQual, let raw, let colAbs, let rowAbs):
            let address = CellAddress(
                uncheckedRow: context.shiftedRow(raw.row, absolute: rowAbs),
                column: context.shiftedColumn(raw.column, absolute: colAbs)
            )
            guard let (sStart, sEnd) = resolveSheetQualifier(sheetQual, defaultSheet: context.sheetIndex) else {
                return .scalar(.error(.ref))
            }
            return .reference(EvaluatedReference(area: ReferenceArea(
                startSheetIndex: sStart, endSheetIndex: sEnd,
                rawRange: CellRange(uncheckedStart: address, end: address)
            )))
        case .columnRange(let sheetQual, let first, let firstAbs, let last, let lastAbs):
            let c1 = context.shiftedColumn(first, absolute: firstAbs)
            let c2 = context.shiftedColumn(last, absolute: lastAbs)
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
        case .rowRange(let sheetQual, let first, let firstAbs, let last, let lastAbs):
            let r1 = context.shiftedRow(first, absolute: firstAbs)
            let r2 = context.shiftedRow(last, absolute: lastAbs)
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
        default:
            return .scalar(.error(.ref))
        }
    }

    /// Excel goes some thousand calls deep. Each needs stack, which `usesTooMuchStack()` measures as well.
    static let maxLambdaDepth = 256

    mutating func invokeLambda(
        _ closure: LambdaClosure, arguments: [FormulaValue], currentAddress: CellAddress?
    ) -> FormulaValue {
        invokeLambda(closure, arguments: arguments.map { BoundValue(value: $0) }, currentAddress: currentAddress)
    }

    mutating func invokeLambda(
        _ closure: LambdaClosure,
        arguments: [BoundValue],
        currentAddress: CellAddress?
    ) -> FormulaValue {
        guard arguments.count <= closure.parameters.count else { return .scalar(.error(.value)) }
        guard lambdaCallDepth < Self.maxLambdaDepth else {
            missingInput.wasNeeded = true
            return .scalar(.error(.num))
        }
        var bindings = closure.capturedBindings
        for (idx, paramName) in closure.parameters.enumerated() {
            bindings[paramName] = idx < arguments.count ? arguments[idx] : BoundValue(value: .omitted)
        }
        var callCtx = EvaluationContext(
            sheetIndex: closure.capturedSheetIndex,
            currentAddress: currentAddress,
            localBindings: bindings
        )
        callCtx.origin = closure.capturedOrigin
        // Every call copies the names that the function knows, and looks up the functions in it.
        missingInput.spend(400 + bindings.count)
        lambdaCallDepth += 1
        defer { lambdaCallDepth -= 1 }
        return evaluateAST(closure.body, context: callCtx)
    }
}
