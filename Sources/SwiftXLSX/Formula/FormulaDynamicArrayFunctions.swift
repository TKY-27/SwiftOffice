import Foundation

// MARK: - Excel 365 Dynamic Array Shaping, `PERCENTOF`, `GROUPBY` and `PIVOTBY`

enum CallableAggregator: Sendable {
    case lambda(LambdaClosure)
    case etaFunction(String)
}

private struct GroupKey: Hashable, Sendable { let normalized: [NormalizedKeyAtom] }

private enum NormalizedKeyAtom: Hashable, Sendable {
    case blank, number(UInt64), text(String), boolean(Bool), error(ExcelError)
}

private struct GroupEntry {
    var displayKey: [ScalarValue]
    var rowIndices: [Int]
    let parent: [Int]
}

private struct Aggregation {
    let function: CallableAggregator
    let label: ScalarValue
    let vertical: Bool
}

private struct GroupData {
    let values: [[ScalarValue]]
    let indices: [Int]
    let functions: [Aggregation]
    let relative: Int
}

private struct GroupHeadings {
    let show: Bool
    let rows: [ScalarValue], columns: [ScalarValue], values: [ScalarValue]
}

private extension CallableAggregator {
    var needsTotal: Bool {
        switch self {
        case .etaFunction(let name): name == "PERCENTOF"
        case .lambda(let closure): closure.parameters.count == 2
        }
    }
}

extension FormulaEvaluationEngine.StackPart {
    /// Whole columns and rows have more cells than those in use.
    mutating func reach(rows: Int, columns: Int) {
        if area?.isFullColumn == true { self.rows = max(self.rows, rows) }
        if area?.isFullRow == true { self.columns = max(self.columns, columns) }
    }
}

extension FormulaEvaluationEngine {
    static let supportedEtaNames: Set<String> = [
        "SUM", "AVERAGE", "COUNT", "COUNTA", "MAX", "MIN", "PRODUCT", "MEDIAN",
        "STDEV", "STDEV.S", "STDEVP", "STDEV.P", "VAR", "VAR.S", "VARP", "VAR.P",
        "PERCENTOF", "ARRAYTOTEXT", "CONCAT", "SINGLE"
    ]

    mutating func evaluateDynamicArrayShapingFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "FILTER": return try evalFilter(arguments: arguments, context: context)
        case "SORT": return try evalSort(arguments: arguments, context: context)
        case "SORTBY": return try evalSortBy(arguments: arguments, context: context)
        case "UNIQUE": return try evalUnique(arguments: arguments, context: context)
        case "TAKE", "DROP": return try evalTakeDrop(arguments: arguments, isTake: name == "TAKE", context: context)
        case "HSTACK", "VSTACK": return try evalStack(arguments: arguments, horizontal: name == "HSTACK", context: context)
        case "CHOOSECOLS", "CHOOSEROWS":
            return try evalChooseSlices(arguments: arguments, byColumns: name == "CHOOSECOLS", context: context)
        case "TOCOL", "TOROW": return try evalToVector(arguments: arguments, asColumn: name == "TOCOL", context: context)
        case "WRAPROWS", "WRAPCOLS":
            return try evalWrapVector(arguments: arguments, byRows: name == "WRAPROWS", context: context)
        case "TRIMRANGE", "_TRO_ALL", "_TRO_LEADING", "_TRO_TRAILING":
            return try evalTrimRange(name: name, arguments: arguments, context: context)
        case "EXPAND": return try evalExpand(arguments: arguments, context: context)
        case "PERCENTOF": return try evalPercentOf(arguments: arguments, context: context)
        case "GROUPBY", "PIVOTBY": return try evalGrouping(arguments, pivot: name == "PIVOTBY", context: context)
        default: return nil
        }
    }

    static func sortCompareBlanksLast(_ a: ScalarValue, _ b: ScalarValue, ascending: Bool, uses1904: Bool) -> Int {
        if a == .blank && b == .blank { return 0 }
        if a == .blank { return 1 }
        if b == .blank { return -1 }
        if case .error = a, case .error = b { return 0 }
        if case .error = a { return ascending ? 1 : -1 }
        if case .error = b { return ascending ? -1 : 1 }
        let ord = excelScalarOrdering(a, b, uses1904: uses1904)
        let raw = ord == .orderedSame ? 0 : (ord == .orderedAscending ? -1 : 1)
        return ascending ? raw : -raw
    }

    private mutating func evalFilter(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...3)
        let arr = valueToMatrix(evaluateAST(arguments[0], context: context))
        let inc = valueToMatrix(evaluateAST(arguments[1], context: context))
        let rows = arr.count, cols = arr[0].count
        let byRow = (inc.count == rows && inc[0].count == 1)
        let byCol = (inc.count == 1 && inc[0].count == cols)
        guard byRow || byCol else { throw .value }
        let out: [[ScalarValue]]
        if byRow {
            var kept: [[ScalarValue]] = []
            for r in 0..<rows {
                switch coerceToBoolean(inc[r][0]) {
                case .failure(let e): throw e
                case .success(true): kept.append(arr[r].map { $0 == .blank ? .number(0.0) : $0 })
                case .success(false): break
                }
            }
            out = kept
        } else {
            var keptCols: [Int] = []
            for c in 0..<cols {
                switch coerceToBoolean(inc[0][c]) {
                case .failure(let e): throw e
                case .success(true): keptCols.append(c)
                case .success(false): break
                }
            }
            out = keptCols.isEmpty ? [] : arr.map { row in keptCols.map { row[$0] == .blank ? .number(0.0) : row[$0] } }
        }
        if out.isEmpty {
            if arguments.count == 3 && arguments[2] != .omitted { return evaluateAST(arguments[2], context: context) }
            throw .calc
        }
        return (out.count == 1 && out[0].count == 1) ? .scalar(out[0][0]) : .array(out)
    }

    private mutating func evalSort(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1...4)
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        let byCol = try argBool(arguments, 3, default: false, context: context)
        // Rows are sorted by one of the columns, and columns by one of the rows.
        let maxIdx = byCol ? mat.count : mat[0].count
        let idxVec = (arguments.count >= 2 && arguments[1] != .omitted)
            ? valueToMatrix(evaluateAST(arguments[1], context: context)).flatMap { $0 } : [.number(1)]
        let ordVec = (arguments.count >= 3 && arguments[2] != .omitted)
            ? valueToMatrix(evaluateAST(arguments[2], context: context)).flatMap { $0 } : [.number(1)]

        var specs: [(idx: Int, asc: Bool)] = []
        for pos in 0..<idxVec.count {
            let k = try ScalarArgs(values: [idxVec[pos]], uses1904: workbook.uses1904DateSystem).int(0)
            let ordScalar = ordVec[min(pos, ordVec.count - 1)]
            let ord = try ScalarArgs(values: [ordScalar], uses1904: workbook.uses1904DateSystem).int(0)
            guard k >= 1 && k <= maxIdx && (ord == 1 || ord == -1) else { throw .value }
            specs.append((k - 1, ord == 1))
        }
        let uses1904 = workbook.uses1904DateSystem
        if !byCol {
            var order = Array(0..<mat.count)
            order.sort { a, b in
                for sp in specs {
                    let cmp = Self.sortCompareBlanksLast(mat[a][sp.idx], mat[b][sp.idx], ascending: sp.asc, uses1904: uses1904)
                    if cmp != 0 { return cmp < 0 }
                }
                return a < b
            }
            return .array(order.map { r in mat[r].map { $0 == .blank ? .number(0.0) : $0 } })
        }
        var order = Array(0..<mat[0].count)
        order.sort { a, b in
            for sp in specs {
                let cmp = Self.sortCompareBlanksLast(mat[sp.idx][a], mat[sp.idx][b], ascending: sp.asc, uses1904: uses1904)
                if cmp != 0 { return cmp < 0 }
            }
            return a < b
        }
        return .array(mat.map { row in order.map { c in row[c] == .blank ? .number(0.0) : row[c] } })
    }

    private mutating func evalSortBy(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        guard arguments.count >= 2 else { throw .value }
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        let rows = mat.count, cols = mat[0].count
        var keys: [(vec: [ScalarValue], asc: Bool)] = []
        var byRow: Bool?
        var idx = 1
        while idx < arguments.count {
            let kMat = valueToMatrix(evaluateAST(arguments[idx], context: context))
            let vec: [ScalarValue]
            if kMat.count == rows && kMat[0].count == 1 {
                if byRow == false { throw .value }
                byRow = true; vec = kMat.map { $0[0] }
            } else if kMat.count == 1 && kMat[0].count == cols {
                if byRow == true { throw .value }
                byRow = false; vec = kMat[0]
            } else {
                throw .value
            }
            var ord = 1
            if idx + 1 < arguments.count && arguments[idx + 1] == .omitted {
                idx += 2
            } else if idx + 1 < arguments.count {
                let nMat = valueToMatrix(evaluateAST(arguments[idx + 1], context: context))
                if nMat.count == 1 && nMat[0].count == 1 {
                    ord = try ScalarArgs(values: [nMat[0][0]], uses1904: workbook.uses1904DateSystem).int(0)
                    guard ord == 1 || ord == -1 else { throw .value }
                    idx += 2
                } else {
                    idx += 1
                }
            } else {
                idx += 1
            }
            keys.append((vec, ord == 1))
        }
        let uses1904 = workbook.uses1904DateSystem
        let count = (byRow ?? true) ? rows : cols
        var order = Array(0..<count)
        order.sort { a, b in
            for k in keys {
                let cmp = Self.sortCompareBlanksLast(k.vec[a], k.vec[b], ascending: k.asc, uses1904: uses1904)
                if cmp != 0 { return cmp < 0 }
            }
            return a < b
        }
        if byRow ?? true {
            return .array(order.map { r in mat[r].map { $0 == .blank ? .number(0.0) : $0 } })
        }
        return .array(mat.map { row in order.map { c in row[c] == .blank ? .number(0.0) : row[c] } })
    }

    private mutating func evalUnique(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1...3)
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        let byCol = try argBool(arguments, 1, default: false, context: context)
        let exactlyOnce = try argBool(arguments, 2, default: false, context: context)
        let uses1904 = workbook.uses1904DateSystem

        let slices: [[ScalarValue]] = byCol ? (0..<mat[0].count).map { c in mat.map { $0[c] } } : mat
        enum Key: Hashable { case value(LookupKey), error(ExcelError), blank }
        var counts: [[Key]: Int] = [:]
        var orderedKeys: [(key: [Key], slice: [ScalarValue])] = []
        for s in slices {
            let k = s.map { scalar -> Key in
                if case .error(let error) = scalar { return .error(error) }
                return LookupKey(scalar: scalar, uses1904: uses1904).map(Key.value) ?? .blank
            }
            if counts[k] == nil { orderedKeys.append((k, s)) }
            counts[k, default: 0] += 1
        }
        let filtered = orderedKeys.compactMap { item -> [ScalarValue]? in
            if exactlyOnce && counts[item.key] != 1 { return nil }
            return item.slice.map { $0 == .blank ? .number(0.0) : $0 }
        }
        if filtered.isEmpty { throw .calc }
        if !byCol {
            return (filtered.count == 1 && filtered[0].count == 1) ? .scalar(filtered[0][0]) : .array(filtered)
        }
        let out = (0..<mat.count).map { r in filtered.map { $0[r] } }
        return (out.count == 1 && out[0].count == 1) ? .scalar(out[0][0]) : .array(out)
    }

    private mutating func evalTakeDrop(
        arguments: [FormulaAST], isTake: Bool, context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...3)
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        let rows = mat.count, cols = mat[0].count
        let rSpec: Int? = arguments[1] == .omitted ? nil : try argInt(arguments, 1, context: context)
        let cSpec: Int? = (arguments.count >= 3 && arguments[2] != .omitted) ? try argInt(arguments, 2, context: context) : nil

        func sliceRange(total: Int, spec: Int?) throws(ExcelError) -> Range<Int> {
            guard let n = spec else { return 0..<total }
            if isTake {
                if n == 0 { throw .calc }
                return n > 0 ? (0..<min(total, n)) : (max(0, total + n)..<total)
            }
            if abs(n) >= total { throw .calc }
            return n >= 0 ? (n..<total) : (0..<(total + n))
        }
        let rRange = try sliceRange(total: rows, spec: rSpec), cRange = try sliceRange(total: cols, spec: cSpec)
        let out = rRange.map { r in cRange.map { c in mat[r][c] == .blank ? ScalarValue.number(0.0) : mat[r][c] } }
        return (out.count == 1 && out[0].count == 1) ? .scalar(out[0][0]) : .array(out)
    }

    private mutating func evalStack(
        arguments: [FormulaAST], horizontal: Bool, context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        guard !arguments.isEmpty else { throw .value }
        let parts = try stackParts(arguments, horizontal: horizontal, context: context)
        let mats = parts.map { valueToMatrix($0.value) }
        if horizontal {
            let maxRows = mats.map(\.count).max() ?? 1
            var out = Array(repeating: [ScalarValue](), count: maxRows)
            for m in mats {
                let w = m[0].count
                for r in 0..<maxRows {
                    if r < m.count {
                        out[r].append(contentsOf: m[r].map { $0 == .blank ? .number(0.0) : $0 })
                    } else {
                        out[r].append(contentsOf: Array(repeating: .error(.na), count: w))
                    }
                }
            }
            return .array(out)
        }
        let maxCols = mats.map { $0[0].count }.max() ?? 1
        var out: [[ScalarValue]] = []
        for m in mats {
            let pad = maxCols - m[0].count
            for row in m {
                let clean = row.map { $0 == .blank ? ScalarValue.number(0.0) : $0 }
                out.append(clean + (pad > 0 ? Array(repeating: .error(.na), count: pad) : []))
            }
        }
        return .array(out)
    }

    fileprivate struct StackPart {
        var value: FormulaValue
        var rows = 1, columns = 1
        /// For a reference. Whole columns and rows reach to the last cell in use.
        var area: ReferenceArea?
    }

    /// The arguments of `HSTACK` or `VSTACK` with their sizes. A reference to several sheets, as in `Jan:Dec!A1:B9`, gives a
    /// part for each sheet, in the order of the tabs. Throws before any cell of a reference is copied if the result is too
    /// large.
    private mutating func stackParts(
        _ arguments: [FormulaAST], horizontal: Bool, context: EvaluationContext
    ) throws(ExcelError) -> [StackPart] {
        let outer = retainedArrayCells
        defer { retainedArrayCells = outer }
        var groups: [[StackPart]] = []
        for argument in arguments {
            let value = evaluateAST(argument, context: context)
            if case .array(let matrix) = value, let width = matrix.first?.count {
                // The next arguments have to fit next to this one.
                retainedArrayCells += matrix.count * width
                groups.append([StackPart(value: value, rows: matrix.count, columns: width)])
            } else if case .reference(let ref) = value, ref.areas.count == 1, let area = ref.areas.first {
                groups.append(area.sheetRange.map { index in
                    let sheetArea = ReferenceArea(
                        startSheetIndex: index, endSheetIndex: index, rawRange: area.rawRange,
                        isFullColumn: area.isFullColumn, isFullRow: area.isFullRow
                    )
                    return StackPart(value: value, area: sheetArea)
                })
            } else {
                groups.append([StackPart(value: value)])
            }
        }
        retainedArrayCells = outer
        // Results that fill several cells can make a sheet larger, so the sizes come after all of them.
        for case let area? in groups.joined().map(\.area) {
            ensureFormulasEvaluated(onSheetAt: area.startSheetIndex, in: effectiveRange(for: area, onSheetAt: area.startSheetIndex))
        }
        for group in groups.indices {
            for part in groups[group].indices {
                guard let area = groups[group][part].area else { continue }
                let range = effectiveRange(for: area, onSheetAt: area.startSheetIndex)
                (groups[group][part].rows, groups[group][part].columns) = (range.rowCount, range.columnCount)
            }
            // A whole column is equally long on every sheet. What one of them does not use is empty.
            let rows = groups[group].map(\.rows).max() ?? 1, columns = groups[group].map(\.columns).max() ?? 1
            for part in groups[group].indices { groups[group][part].reach(rows: rows, columns: columns) }
        }
        var parts = Array(groups.joined())
        let height = parts.map(\.rows).max() ?? 1, width = parts.map(\.columns).max() ?? 1
        for index in parts.indices {
            parts[index].reach(rows: horizontal ? height : 1, columns: horizontal ? 1 : width)
        }
        let rows = horizontal ? height : parts.reduce(0) { $0 + $1.rows }
        let columns = horizontal ? parts.reduce(0) { $0 + $1.columns } : width
        guard allowsArray(rows: rows, columns: columns) else { throw .num }
        for index in parts.indices {
            guard let area = parts[index].area else { continue }
            let start = area.rawRange.start
            let end = CellAddress(
                uncheckedRow: start.row + parts[index].rows - 1, column: start.column + parts[index].columns - 1
            )
            parts[index].value = .reference(EvaluatedReference(area: ReferenceArea(
                startSheetIndex: area.startSheetIndex, endSheetIndex: area.startSheetIndex,
                rawRange: CellRange(uncheckedStart: start, end: end)
            )))
        }
        return parts
    }

    /// `TRIMRANGE(A1:B9)` and `A1:.B9`: the range without its blank edges.
    private mutating func evalTrimRange(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        // 1 stands for the edge at the start, 2 for the one at the end.
        let rowEdges: Int, columnEdges: Int
        if let edges = TrimmedEdges(rawValue: name) {
            try requireArgs(arguments, 1)
            rowEdges = edges == .leading ? 1 : edges == .trailing ? 2 : 3
            columnEdges = rowEdges
        } else {
            try requireArgs(arguments, 1...3)
            rowEdges = try argInt(arguments, 1, default: 3, context: context)
            columnEdges = try argInt(arguments, 2, default: 3, context: context)
        }
        guard (0...3).contains(rowEdges), (0...3).contains(columnEdges) else { throw .value }
        let value = evaluateAST(arguments[0], context: context)
        if case .scalar(.error(let error)) = value { throw error }
        if rowEdges == 0 && columnEdges == 0 { return value }

        func trimmed(_ all: ClosedRange<Int>, _ filled: ClosedRange<Int>?, edges: Int) throws(ExcelError) -> ClosedRange<Int> {
            guard edges > 0 else { return all }
            guard let filled else { throw .ref }
            return (edges & 1 != 0 ? filled.lowerBound : all.lowerBound)...(edges & 2 != 0 ? filled.upperBound : all.upperBound)
        }
        guard case .reference(let ref) = value else {
            let matrix = valueToMatrix(value)
            let filled = Self.filledBounds(matrix.indices.flatMap { r in
                matrix[r].indices.compactMap { c in matrix[r][c] == .blank ? nil : (r, c) }
            })
            let rows = try trimmed(0...(matrix.count - 1), filled?.rows, edges: rowEdges)
            let columns = try trimmed(0...(matrix[0].count - 1), filled?.columns, edges: columnEdges)
            return .array(matrix[rows].map { Array($0[columns]) })
        }
        guard let area = singleArea(of: ref) else { throw .value }
        let sheet = area.startSheetIndex, range = area.rawRange
        ensureFormulasEvaluated(onSheetAt: sheet, in: effectiveRange(for: area, onSheetAt: sheet, clampToUsedBounds: true))
        // Spills can have made the used part of the sheet larger.
        let used = effectiveRange(for: area, onSheetAt: sheet, clampToUsedBounds: true)
        let filled = filledBounds(onSheetAt: sheet, in: used)
        let rows = try trimmed(range.start.row...range.end.row, filled?.rows, edges: rowEdges)
        let columns = try trimmed(range.start.column...range.end.column, filled?.columns, edges: columnEdges)
        return .reference(EvaluatedReference(area: ReferenceArea(
            startSheetIndex: sheet, endSheetIndex: sheet,
            rawRange: CellRange(
                uncheckedStart: CellAddress(uncheckedRow: rows.lowerBound, column: columns.lowerBound),
                end: CellAddress(uncheckedRow: rows.upperBound, column: columns.upperBound)
            ),
            isFullColumn: area.isFullColumn && rowEdges & 2 == 0, isFullRow: area.isFullRow && columnEdges & 2 == 0
        )))
    }

    private typealias Bounds = (rows: ClosedRange<Int>, columns: ClosedRange<Int>)

    private func filledBounds(onSheetAt index: Int, in range: CellRange) -> Bounds? {
        let cells = workbook.sheets[index].cells
        func isFilled(_ cell: Cell?) -> Bool { (cell?.value ?? .blank) != .blank }
        if range.cellCount > cells.count {
            let filled = cells.lazy.filter { range.contains($0.key) && isFilled($0.value) }
            return Self.filledBounds(filled.map { ($0.key.row, $0.key.column) })
        }
        return Self.filledBounds((range.start.row...range.end.row).lazy.flatMap { row in
            (range.start.column...range.end.column).lazy
                .filter { isFilled(cells[CellAddress(uncheckedRow: row, column: $0)]) }.map { (row, $0) }
        })
    }

    /// The smallest rectangle around the positions, or `nil` without any.
    private static func filledBounds(_ positions: some Sequence<(Int, Int)>) -> Bounds? {
        var bounds: Bounds?
        for (row, column) in positions {
            guard let known = bounds else {
                bounds = (row...row, column...column)
                continue
            }
            bounds = (
                min(known.rows.lowerBound, row)...max(known.rows.upperBound, row),
                min(known.columns.lowerBound, column)...max(known.columns.upperBound, column)
            )
        }
        return bounds
    }

    private mutating func evalChooseSlices(
        arguments: [FormulaAST], byColumns: Bool, context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        guard arguments.count >= 2 else { throw .value }
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        let limit = byColumns ? mat[0].count : mat.count
        var indices: [Int] = []
        for arg in arguments.dropFirst() {
            for cell in valueToMatrix(evaluateAST(arg, context: context)).flatMap({ $0 }) {
                let raw = try ScalarArgs(values: [cell], uses1904: workbook.uses1904DateSystem).int(0)
                guard raw != 0 && abs(raw) <= limit else { throw .value }
                indices.append(raw > 0 ? (raw - 1) : (limit + raw))
            }
        }
        guard !indices.isEmpty else { throw .value }
        guard allowsArray(rows: indices.count, columns: byColumns ? mat.count : mat[0].count) else { throw .num }
        if byColumns {
            return .array(mat.map { row in indices.map { row[$0] == .blank ? .number(0.0) : row[$0] } })
        }
        return .array(indices.map { r in mat[r].map { $0 == .blank ? .number(0.0) : $0 } })
    }

    private mutating func evalToVector(
        arguments: [FormulaAST], asColumn: Bool, context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1...3)
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        let ignore = try argInt(arguments, 1, default: 0, context: context)
        let byCol = try argBool(arguments, 2, default: false, context: context)
        guard (0...3).contains(ignore) else { throw .value }
        var flat: [ScalarValue] = []
        let rows = mat.count, cols = mat[0].count
        let outer = byCol ? cols : rows, inner = byCol ? rows : cols
        for o in 0..<outer {
            for i in 0..<inner {
                let v = byCol ? mat[i][o] : mat[o][i]
                if (ignore == 1 || ignore == 3) && v == .blank { continue }
                if ignore == 2 || ignore == 3, case .error = v { continue }
                flat.append(v == .blank ? .number(0.0) : v)
            }
        }
        guard !flat.isEmpty else { throw .calc }
        if flat.count == 1 { return .scalar(flat[0]) }
        return asColumn ? .array(flat.map { [$0] }) : .array([flat])
    }

    private mutating func evalWrapVector(
        arguments: [FormulaAST], byRows: Bool, context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...3)
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        guard mat.count == 1 || mat[0].count == 1 else { throw .value }
        let wrapCount = try argInt(arguments, 1, context: context)
        guard wrapCount >= 1 else { throw .num }
        let vec = mat.flatMap { $0 }.map { $0 == .blank ? ScalarValue.number(0.0) : $0 }
        let chunks = (vec.count + wrapCount - 1) / wrapCount
        guard allowsArray(rows: chunks, columns: wrapCount) else { throw .num }
        let pad = vec.count < chunks * wrapCount ? padding(arguments, 2, context: context) : .blank
        if byRows {
            return .array((0..<chunks).map { r in
                (0..<wrapCount).map { c in (r * wrapCount + c) < vec.count ? vec[r * wrapCount + c] : pad }
            })
        }
        return .array((0..<wrapCount).map { r in
            (0..<chunks).map { c in (c * wrapCount + r) < vec.count ? vec[c * wrapCount + r] : pad }
        })
    }

    /// What fills the gaps, `#N/A` by default. Only for functions that have gaps to fill.
    mutating func padding(_ arguments: [FormulaAST], _ index: Int, context: EvaluationContext) -> ScalarValue {
        guard index < arguments.count, arguments[index] != .omitted else { return .error(.na) }
        return argScalar(arguments, index, context: context)
    }

    private mutating func evalExpand(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...4)
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        let r0 = mat.count, c0 = mat[0].count
        let newRows = arguments[1] == .omitted ? r0 : try argInt(arguments, 1, context: context)
        let newCols = (arguments.count >= 3 && arguments[2] != .omitted) ? try argInt(arguments, 2, context: context) : c0
        guard newRows >= r0 && newCols >= c0 else { throw .value }
        try checkArrayDimensions(rows: newRows, columns: newCols)
        let pad = newRows > r0 || newCols > c0 ? padding(arguments, 3, context: context) : .blank
        return .array((0..<newRows).map { r in
            (0..<newCols).map { c in (r < r0 && c < c0) ? (mat[r][c] == .blank ? .number(0.0) : mat[r][c]) : pad }
        })
    }

    // MARK: - `PERCENTOF`, `GROUPBY` and `PIVOTBY`

    mutating func resolveCallableOrEta(_ ast: FormulaAST, context: EvaluationContext) throws(ExcelError) -> CallableAggregator {
        if case .named(let sheet, let rawName) = ast, sheet == nil {
            let hasExplicitEta = rawName.uppercased().contains("_XLETA.")
            let stripped = ExcelNameNormalizer.normalizeFunctionName(rawName)
            if hasExplicitEta {
                guard Self.supportedEtaNames.contains(stripped) else {
                    missingInput.wasNeeded = true
                    throw .value
                }
                return .etaFunction(stripped)
            }
            if let bound = context.localBindings[ExcelNameNormalizer.normalizeIdentifier(rawName).uppercased()],
               case .lambda(let closure) = bound.value {
                if bound.isProvisional { missingInput.wasNeeded = true }
                return .lambda(closure)
            }
            if Self.supportedEtaNames.contains(stripped) { return .etaFunction(stripped) }
            if case .lambda(let closure) = evaluateAST(ast, context: context) { return .lambda(closure) }
            if FunctionDomain(stripped) != .unknown { missingInput.wasNeeded = true }
            throw .value
        }
        switch evaluateAST(ast, context: context) {
        case .lambda(let closure): return .lambda(closure)
        case .scalar(.error(let err)): throw err
        default: throw .value
        }
    }

    private mutating func evalPercentOf(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2)
        let subSum: Double, allSum: Double
        switch collectAggregateNumbers(arguments: [arguments[0]], context: context) {
        case .failure(let e): throw e
        case .success(let ns): subSum = ns.reduce(0.0, +)
        }
        switch collectAggregateNumbers(arguments: [arguments[1]], context: context) {
        case .failure(let e): throw e
        case .success(let ns): allSum = ns.reduce(0.0, +)
        }
        guard allSum != 0.0 else { throw .div0 }
        return .scalar(.number(subSum / allSum))
    }

    private mutating func evalGrouping(
        _ args: [FormulaAST], pivot: Bool, context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(args, pivot ? 4...11 : 3...8)
        let valueIndex = pivot ? 2 : 1
        let values = valueToMatrix(evaluateAST(args[valueIndex], context: context))
        let count = values.count
        guard count > 0, !values[0].isEmpty else { throw .value }
        let empty = Array(repeating: [ScalarValue](), count: count)
        let rows = args[0] == .omitted ? empty : valueToMatrix(evaluateAST(args[0], context: context))
        let cols = !pivot || args[1] == .omitted ? empty : valueToMatrix(evaluateAST(args[1], context: context))
        guard rows.count == count, cols.count == count, !rows[0].isEmpty || !cols[0].isEmpty else { throw .value }
        let functions = try aggregationFunctions(args[valueIndex + 1], width: values[0].count, context: context)
        let mode = try resolveFieldHeadersMode(args: args, idx: valueIndex + 2, values: values, context: context)
        let hasHeaders = mode == 1 || mode == 3
        let relationship = pivot ? 0 : try argInt(args, 7, default: 0, context: context)
        let relative = pivot ? try argInt(args, 10, default: 0, context: context) : 0
        guard (0...1).contains(relationship), (0...4).contains(relative) else { throw .value }
        let filter = try parseFilterMask(args: args, idx: pivot ? 9 : 6, expectedCount: count, context: context)
        let indices = values.indices.filter { (!hasHeaders || $0 > 0) && filter[$0] }
        guard !indices.isEmpty else { throw .calc }
        let data = GroupData(values: values, indices: indices, functions: functions, relative: relative)
        let rowAxis = try groupingAxis(rows, args: args, depthIndex: valueIndex + 3, table: relationship == 1,
                                       data: data, context: context)
        let colAxis = try groupingAxis(cols, args: args, depthIndex: 7, table: false, data: data, context: context)
        func headers(_ fields: [[ScalarValue]], _ name: String) -> [ScalarValue] {
            hasHeaders ? fields[0] : fields[0].indices.map { .text("\(name) \($0 + 1)") }
        }
        let headings = GroupHeadings(show: mode >= 2, rows: headers(rows, "Row Field"), columns: headers(cols, "Column Field"),
                                     values: headers(values, "Value"))
        return try groupedMatrix(data, rows: rowAxis, cols: colAxis, headers: headings, context: context)
    }

    private mutating func aggregationFunctions(
        _ ast: FormulaAST, width: Int, context: EvaluationContext
    ) throws(ExcelError) -> [Aggregation] {
        var items = [ast], vertical = false
        if case .functionCall(let raw, let args) = ast {
            let name = ExcelNameNormalizer.normalizeFunctionName(raw)
            if (name == "HSTACK" || name == "VSTACK") && context.localBindings[name] == nil {
                items = args
                vertical = name == "VSTACK" && args.count > 1
            }
        }
        guard !items.isEmpty, width == 1 || items.count == 1 || items.count == width else { throw .value }
        var functions: [Aggregation] = []
        for (index, item) in items.enumerated() {
            let function = try resolveCallableOrEta(item, context: context)
            let name: String = switch function {
            case .etaFunction(let name): name
            case .lambda: "Custom\(index + 1)"
            }
            functions.append(Aggregation(function: function, label: .text(name), vertical: vertical))
        }
        return functions
    }

    /// Each level sorts siblings, including by their aggregate. Table mode sorts complete keys just once.
    private mutating func groupingAxis(
        _ fields: [[ScalarValue]], args: [FormulaAST], depthIndex: Int, table: Bool, data: GroupData, context: EvaluationContext
    ) throws(ExcelError) -> [GroupEntry] {
        let width = fields[0].count
        let root = GroupEntry(displayKey: [], rowIndices: data.indices, parent: data.indices)
        guard width > 0 else { return [root] }
        let depth = try argInt(args, depthIndex, default: 1, context: context)
        guard abs(depth) <= (table ? 1 : width) else { throw .value }
        guard abs(depth) <= Self.maxArrayCells / width else { throw .num }
        let specs = try parseSortOrderSpecs(
            args: args, idx: depthIndex + 1, maxColumn: width + data.values[0].count, defaultCols: width, context: context
        )
        let uses1904 = workbook.uses1904DateSystem
        var output: [GroupEntry] = []
        var pending = [(entry: root, level: 0, emit: false)]
        while let (entry, level, emit) = pending.popLast() {
            if emit || level == width {
                guard output.count < Self.maxArrayCells / width else { throw .num }
                var result = entry
                if level == 0 { result.displayKey = [.text(abs(depth) > 1 ? "Grand Total" : "Total")] }
                result.displayKey += Array(repeating: .text(""), count: width - result.displayKey.count)
                output.append(result)
                continue
            }
            let show = level < abs(depth)
            if show && depth > 0 { pending.append((entry, level, true)) }
            let next = table ? width : level + 1
            var groups: [GroupEntry] = [], positions: [GroupKey: Int] = [:]
            for index in entry.rowIndices {
                let key = table ? fields[index] : [fields[index][level]]
                let normalized = Self.makeGroupKey(key, uses1904: uses1904)
                if let position = positions[normalized] {
                    groups[position].rowIndices.append(index)
                } else {
                    positions[normalized] = groups.count
                    groups.append(GroupEntry(displayKey: entry.displayKey + key, rowIndices: [index], parent: entry.rowIndices))
                }
            }
            let order = table ? specs : specs.filter { abs($0) == next || abs($0) > width }
            let sortSpecs = order.isEmpty ? [next] : order
            var keys = groups.map(\.displayKey)
            if sortSpecs.contains(where: { abs($0) > width }) {
                for i in groups.indices {
                    keys[i] += Array(repeating: .text(""), count: width - next)
                    for column in data.values[0].indices {
                        let fn = data.functions[data.functions.count == 1 ? 0 : column].function
                        keys[i].append(aggregate(fn, data: data, column: column, indices: groups[i].rowIndices,
                                                 total: data.indices, context: context))
                    }
                }
            }
            let sorted = groups.indices.sorted {
                Self.compareRowsBySpecs(lhs: keys[$0], rhs: keys[$1], specs: sortSpecs, uses1904: uses1904)
            }
            for i in sorted.reversed() { pending.append((groups[i], next, false)) }
            if show && depth < 0 { pending.append((entry, level, true)) }
        }
        return output
    }

    private mutating func aggregate(
        _ fn: CallableAggregator, data: GroupData, column: Int, indices: [Int], total: [Int], context: EvaluationContext
    ) -> ScalarValue {
        let subset = indices.map { data.values[$0][column] }
        let all = fn.needsTotal ? total.map { data.values[$0][column] } : []
        return applyAggregator(fn, subset: subset, allValues: all, context: context)
    }

    private mutating func groupedMatrix(
        _ data: GroupData, rows: [GroupEntry], cols: [GroupEntry], headers: GroupHeadings, context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        let vertical = data.functions[0].vertical
        let width = vertical ? 1 : max(data.functions.count, headers.values.count)
        let height = vertical ? data.functions.count : 1
        let valueLabels = vertical && headers.show && headers.values.count > 1
        let offset = headers.rows.count + (vertical ? 1 : 0) + (valueLabels ? 1 : 0)
        let columns = offset + cols.count * width
        let extraRows = headers.columns.count + (headers.show && !headers.columns.isEmpty ? 1 : 0)
            + (headers.show && (!valueLabels || headers.columns.isEmpty) ? 1 : 0) + (!vertical && data.functions.count > 1 ? 1 : 0)
        guard allowsArray(rows: rows.count * height + extraRows, columns: columns) else { throw .num }
        var output = groupingHeaders(headers, data: data, cols: cols, width: width, offset: offset, valueLabels: valueLabels)
        // A source row belongs to one leaf column and possibly several subtotals.
        var memberships = Array(repeating: [Int](), count: data.values.count)
        for (pos, col) in cols.enumerated() {
            for index in col.rowIndices { memberships[index].append(pos) }
        }
        for row in rows {
            var buckets: [Int: [Int]] = [:]
            for index in row.rowIndices {
                for pos in memberships[index] { buckets[pos, default: []].append(index) }
            }
            for r in 0..<height {
                var line = row.displayKey
                if vertical { line.append(data.functions[r].label) }
                if valueLabels { line.append(headers.values[r]) }
                for (pos, col) in cols.enumerated() {
                    guard let subset = buckets[pos] else {
                        line += Array(repeating: .text(""), count: width)
                        continue
                    }
                    let total: [Int]
                    switch data.relative {
                    case 1: total = row.rowIndices
                    case 2: total = data.indices
                    case 3: total = Self.intersection(row.rowIndices, col.parent)
                    case 4: total = Self.intersection(col.rowIndices, row.parent)
                    default: total = col.rowIndices
                    }
                    for c in 0..<width {
                        let slot = vertical ? r : c
                        let fn = data.functions[data.functions.count == 1 ? 0 : slot].function
                        let column = headers.values.count == 1 ? 0 : slot
                        line.append(aggregate(fn, data: data, column: column, indices: subset, total: total, context: context))
                    }
                }
                output.append(line)
            }
        }
        return .array(output)
    }

    private static func intersection(_ lhs: [Int], _ rhs: [Int]) -> [Int] {
        let set = Set(rhs)
        return lhs.filter { set.contains($0) }
    }

    private func groupingHeaders(
        _ headers: GroupHeadings, data: GroupData, cols: [GroupEntry], width: Int, offset: Int, valueLabels: Bool
    ) -> [[ScalarValue]] {
        let blanks = [ScalarValue](repeating: .text(""), count: offset + cols.count * width)
        var output: [[ScalarValue]] = []
        if headers.show && !headers.columns.isEmpty {
            var line = blanks
            line[offset] = headers.columns.count == 1 ? headers.columns[0]
                : .text(headers.columns.map { (try? coerceToString($0).get()) ?? "" }.joined(separator: ", "))
            output.append(line)
        }
        for level in headers.columns.indices {
            var line = blanks
            for (pos, col) in cols.enumerated() {
                for c in 0..<width { line[offset + pos * width + c] = col.displayKey[level] }
            }
            output.append(line)
        }
        if data.functions.count > 1 && !data.functions[0].vertical {
            var line = blanks
            for c in offset..<line.count { line[c] = data.functions[(c - offset) % width].label }
            output.append(line)
        }
        if headers.show {
            if !valueLabels || output.isEmpty { output.append(blanks) }
            let last = output.count - 1
            for i in headers.rows.indices { output[last][i] = headers.rows[i] }
            if !valueLabels {
                for c in offset..<blanks.count { output[last][c] = headers.values[(c - offset) % headers.values.count] }
            }
        }
        return output
    }

    mutating func applyAggregator(
        _ aggregator: CallableAggregator, subset: [ScalarValue], allValues: [ScalarValue], context: EvaluationContext
    ) -> ScalarValue {
        switch aggregator {
        case .lambda(let closure):
            var arguments = [FormulaValue.array(subset.map { [$0] })]
            if aggregator.needsTotal { arguments.append(.array(allValues.map { [$0] })) }
            let result = invokeLambda(closure, arguments: arguments, currentAddress: context.currentAddress)
            return singleScalar(from: result, context: context)
        case .etaFunction(let fnName):
            return evaluateBuiltInEta(fnName: fnName, subset: subset, allValues: allValues)
        }
    }

    mutating func evaluateBuiltInEta(
        fnName: String, subset: [ScalarValue], allValues: [ScalarValue]
    ) -> ScalarValue {
        let uses1904 = workbook.uses1904DateSystem
        func numOpt(_ cell: ScalarValue) -> Double? {
            switch cell {
            case .number(let n) where n.isFinite: return n
            case .date(let d): return ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
            default: return nil
            }
        }
        if fnName == "COUNT" { return .number(Double(subset.reduce(0) { $0 + (numOpt($1) != nil ? 1 : 0) })) }
        if fnName == "COUNTA" { return .number(Double(subset.reduce(0) { $0 + ($1 != .blank ? 1 : 0) })) }
        for item in subset { if case .error(let err) = item { return .error(err) } }
        if fnName == "ARRAYTOTEXT" || fnName == "CONCAT" {
            var parts: [String] = []
            for item in subset {
                switch coerceToString(item) {
                case .success(let str): parts.append(str)
                case .failure(let err): return .error(err)
                }
            }
            return .text(parts.joined(separator: fnName == "ARRAYTOTEXT" ? ", " : ""))
        }
        if fnName == "SINGLE" { return subset.count == 1 ? subset[0] : .error(.value) }
        return Self.evaluateNumericEta(fnName: fnName, nums: subset.compactMap(numOpt), allValues: allValues, numOpt: numOpt)
    }

    private static func evaluateNumericEta(
        fnName: String, nums: [Double], allValues: [ScalarValue], numOpt: (ScalarValue) -> Double?
    ) -> ScalarValue {
        switch fnName {
        case "SUM": return .number(sum(nums))
        case "AVERAGE": return nums.isEmpty ? .error(.div0) : .number(sum(nums) / Double(nums.count))
        case "MAX": return .number(nums.max() ?? 0.0)
        case "MIN": return .number(nums.min() ?? 0.0)
        case "PRODUCT": return .number(nums.isEmpty ? 0.0 : nums.reduce(1.0, *))
        case "MEDIAN": return computeMedian(nums)
        case "VAR", "VAR.S": return computeVarianceOrStdev(nums, sample: true, stdev: false)
        case "STDEV", "STDEV.S": return computeVarianceOrStdev(nums, sample: true, stdev: true)
        case "VARP", "VAR.P": return computeVarianceOrStdev(nums, sample: false, stdev: false)
        case "STDEVP", "STDEV.P": return computeVarianceOrStdev(nums, sample: false, stdev: true)
        case "PERCENTOF":
            for item in allValues { if case .error(let err) = item { return .error(err) } }
            let allSum = allValues.compactMap(numOpt).reduce(0.0, +)
            return allSum == 0.0 ? .error(.div0) : .number(nums.reduce(0.0, +) / allSum)
        default:
            return .error(.value)
        }
    }

    private mutating func resolveFieldHeadersMode(
        args: [FormulaAST], idx: Int, values: [[ScalarValue]], context: EvaluationContext
    ) throws(ExcelError) -> Int {
        if idx < args.count && args[idx] != .omitted {
            let mode = try argInt(args, idx, context: context)
            guard (0...3).contains(mode) else { throw .value }
            return mode
        }
        if values.count >= 2 {
            let firstHasText = values[0].contains { if case .text = $0 { return true }; return false }
            let isNumOrDate: (ScalarValue) -> Bool = {
                if case .number = $0 { return true }
                if case .date = $0 { return true }
                return false
            }
            if firstHasText && !values[0].contains(where: isNumOrDate) && values[1].contains(where: isNumOrDate) {
                return 1
            }
        }
        return 0
    }

    private mutating func parseSortOrderSpecs(
        args: [FormulaAST], idx: Int, maxColumn: Int, defaultCols: Int, context: EvaluationContext
    ) throws(ExcelError) -> [Int] {
        guard idx < args.count && args[idx] != .omitted else {
            return defaultCols > 0 ? Array(1...defaultCols) : []
        }
        let cells = valueToMatrix(evaluateAST(args[idx], context: context)).flatMap { $0 }
        return try cells.map { cell throws(ExcelError) in
            let num = try ScalarArgs(values: [cell], uses1904: workbook.uses1904DateSystem).int(0)
            guard num != 0, abs(num) <= maxColumn else { throw .value }
            return num
        }
    }

    private mutating func parseFilterMask(
        args: [FormulaAST], idx: Int, expectedCount: Int, context: EvaluationContext
    ) throws(ExcelError) -> [Bool] {
        guard idx < args.count && args[idx] != .omitted else {
            return Array(repeating: true, count: expectedCount)
        }
        let flat = valueToMatrix(evaluateAST(args[idx], context: context)).flatMap { $0 }
        guard flat.count == expectedCount else { throw .value }
        return try flat.map { cell throws(ExcelError) in
            if cell == .blank { return false }
            switch coerceToBoolean(cell) {
            case .success(let b): return b
            case .failure(let e): throw e
            }
        }
    }

    private static func normalizeKeyAtom(_ val: ScalarValue, uses1904: Bool) -> NormalizedKeyAtom {
        switch val {
        case .blank: return .blank
        case .number(let num): return .number(SpreadsheetFormat.canonical15DigitBits(num))
        case .date(let date):
            let serial = ExcelDateConverter.dateToSerial(date, uses1904: uses1904)
            return .number(SpreadsheetFormat.canonical15DigitBits(serial))
        case .text(let str): return .text(str.lowercased())
        case .boolean(let flag): return .boolean(flag)
        case .error(let err): return .error(err)
        }
    }

    private static func makeGroupKey(_ tuple: [ScalarValue], uses1904: Bool) -> GroupKey {
        GroupKey(normalized: tuple.map { normalizeKeyAtom($0, uses1904: uses1904) })
    }

    private static func compareRowsBySpecs(
        lhs: [ScalarValue], rhs: [ScalarValue], specs: [Int], uses1904: Bool
    ) -> Bool {
        for spec in specs {
            let colIdx = abs(spec) - 1
            guard colIdx < lhs.count, colIdx < rhs.count else { continue }
            let cmp = sortCompareBlanksLast(lhs[colIdx], rhs[colIdx], ascending: spec > 0, uses1904: uses1904)
            if cmp != 0 { return cmp < 0 }
        }
        return false
    }
}
