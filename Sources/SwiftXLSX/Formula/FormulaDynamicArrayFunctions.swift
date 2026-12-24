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

private struct GroupEntry: Sendable {
    let displayKey: [ScalarValue]
    var rowIndices: [Int]
}

private struct GroupByConfig: Sendable {
    let rowFields: [[ScalarValue]], values: [[ScalarValue]], aggregator: CallableAggregator
    let showHeaders: Bool, rowHeaders: [ScalarValue], valHeaders: [ScalarValue]
    let totalDepth: Int, sortSpecs: [Int]
}

private struct PivotByConfig: Sendable {
    let rowFields: [[ScalarValue]], colFields: [[ScalarValue]], values: [[ScalarValue]]
    let aggregator: CallableAggregator, showHeaders: Bool
    let rowHeaders: [ScalarValue], colHeaders: [ScalarValue], valHeaders: [ScalarValue]
    let rowTotalDepth: Int, rowSortSpecs: [Int], colTotalDepth: Int, colSortSpecs: [Int]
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
        case "EXPAND": return try evalExpand(arguments: arguments, context: context)
        case "PERCENTOF": return try evalPercentOf(arguments: arguments, context: context)
        case "GROUPBY": return try evalGroupBy(arguments: arguments, context: context)
        case "PIVOTBY": return try evalPivotBy(arguments: arguments, context: context)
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
        let maxIdx = byCol ? mat[0].count : mat.count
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
            if idx + 1 < arguments.count {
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
        var counts: [[LookupKey?]: Int] = [:]
        var orderedKeys: [(key: [LookupKey?], slice: [ScalarValue])] = []
        for s in slices {
            let k = s.map { LookupKey(scalar: $0, uses1904: uses1904) }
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
        let mats = arguments.map { valueToMatrix(evaluateAST($0, context: context)) }
        if horizontal {
            let maxRows = mats.map(\.count).max() ?? 1
            guard allowsArray(rows: maxRows, columns: mats.reduce(0) { $0 + $1[0].count }) else { throw .num }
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
        guard allowsArray(rows: mats.reduce(0) { $0 + $1.count }, columns: maxCols) else { throw .num }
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
        let pad: ScalarValue = (arguments.count >= 3 && arguments[2] != .omitted)
            ? argScalar(arguments, 2, context: context) : .error(.na)
        let vec = mat.flatMap { $0 }.map { $0 == .blank ? ScalarValue.number(0.0) : $0 }
        let chunks = (vec.count + wrapCount - 1) / wrapCount
        guard allowsArray(rows: chunks, columns: wrapCount) else { throw .num }
        if byRows {
            return .array((0..<chunks).map { r in
                (0..<wrapCount).map { c in (r * wrapCount + c) < vec.count ? vec[r * wrapCount + c] : pad }
            })
        }
        return .array((0..<wrapCount).map { r in
            (0..<chunks).map { c in (c * wrapCount + r) < vec.count ? vec[c * wrapCount + r] : pad }
        })
    }

    private mutating func evalExpand(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...4)
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        let r0 = mat.count, c0 = mat[0].count
        let newRows = arguments[1] == .omitted ? r0 : try argInt(arguments, 1, context: context)
        let newCols = (arguments.count >= 3 && arguments[2] != .omitted) ? try argInt(arguments, 2, context: context) : c0
        guard newRows >= r0 && newCols >= c0 else { throw .value }
        guard allowsArray(rows: newRows, columns: newCols) else { throw .num }
        let pad: ScalarValue = (arguments.count >= 4 && arguments[3] != .omitted)
            ? argScalar(arguments, 3, context: context) : .error(.na)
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
                guard Self.supportedEtaNames.contains(stripped) else { throw .value }
                return .etaFunction(stripped)
            }
            if let bound = context.localBindings[ExcelNameNormalizer.normalizeIdentifier(rawName).uppercased()],
               case .lambda(let closure) = bound {
                return .lambda(closure)
            }
            if Self.supportedEtaNames.contains(stripped) { return .etaFunction(stripped) }
            if case .lambda(let closure) = evaluateAST(ast, context: context) { return .lambda(closure) }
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

    private mutating func evalGroupBy(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 3...7)
        let rawRowFields = valueToMatrix(evaluateAST(arguments[0], context: context))
        let rawValues = valueToMatrix(evaluateAST(arguments[1], context: context))
        let totalRows = rawRowFields.count
        guard totalRows >= 1, rawValues.count == totalRows, !rawRowFields[0].isEmpty, !rawValues[0].isEmpty else {
            throw .value
        }
        let rowWidth = rawRowFields[0].count, valWidth = rawValues[0].count
        let aggregator = try resolveCallableOrEta(arguments[2], context: context)
        let headerMode = try resolveFieldHeadersMode(args: arguments, idx: 3, values: rawValues, context: context)
        let totalDepth = try argInt(arguments, 4, default: 1, context: context)
        guard [-2, -1, 0, 1, 2].contains(totalDepth), !(abs(totalDepth) == 2 && rowWidth < 2) else { throw .value }
        let sortSpecs = try parseSortOrderSpecs(
            args: arguments, idx: 5, maxColumn: rowWidth + valWidth, defaultCols: rowWidth, context: context
        )
        let filterKeep = try parseFilterMask(args: arguments, idx: 6, expectedCount: totalRows, context: context)

        let hasInputHeader = (headerMode == 1 || headerMode == 3), showHeaders = (headerMode == 2 || headerMode == 3)
        let startRow = hasInputHeader ? 1 : 0
        guard startRow < totalRows else { throw .calc }

        var filteredRowFields: [[ScalarValue]] = [], filteredValues: [[ScalarValue]] = []
        for rIdx in startRow..<totalRows where filterKeep[rIdx] {
            filteredRowFields.append(rawRowFields[rIdx]); filteredValues.append(rawValues[rIdx])
        }
        guard !filteredRowFields.isEmpty else { throw .calc }

        let rowHeaders = hasInputHeader ? rawRowFields[0] : (1...rowWidth).map { .text("Row Field \($0)") }
        let valHeaders = hasInputHeader ? rawValues[0] : (1...valWidth).map { .text("Value \($0)") }
        let config = GroupByConfig(
            rowFields: filteredRowFields, values: filteredValues, aggregator: aggregator,
            showHeaders: showHeaders, rowHeaders: rowHeaders, valHeaders: valHeaders,
            totalDepth: totalDepth, sortSpecs: sortSpecs
        )
        return .array(buildGroupByMatrix(config: config, context: context))
    }

    private mutating func buildGroupByMatrix(config: GroupByConfig, context: EvaluationContext) -> [[ScalarValue]] {
        let uses1904 = workbook.uses1904DateSystem
        let rowWidth = config.rowFields[0].count, valWidth = config.values[0].count
        let allIndices = Array(0..<config.rowFields.count)
        let allCols: [[ScalarValue]] = (0..<valWidth).map { col in config.values.map { $0[col] } }
        let entries = Self.collectUniqueGroups(fields: config.rowFields, uses1904: uses1904)

        var computedRows: [(key: [ScalarValue], vals: [ScalarValue], full: [ScalarValue])] = []
        computedRows.reserveCapacity(entries.count)
        for entry in entries {
            let aggVals = (0..<valWidth).map { vCol in
                let subset = entry.rowIndices.map { config.values[$0][vCol] }
                return applyAggregator(config.aggregator, subset: subset, allValues: allCols[vCol], context: context)
            }
            computedRows.append((entry.displayKey, aggVals, entry.displayKey + aggVals))
        }
        computedRows.sort {
            Self.compareRowsBySpecs(lhs: $0.full, rhs: $1.full, specs: config.sortSpecs, uses1904: uses1904)
        }

        var output: [[ScalarValue]] = []
        if config.showHeaders { output.append(config.rowHeaders + config.valHeaders) }

        let grandTotalRow: [ScalarValue]? = config.totalDepth != 0 ? {
            var gt = [ScalarValue](repeating: .text(""), count: rowWidth); gt[0] = .text("Total")
            for vCol in 0..<valWidth {
                gt.append(applyAggregator(config.aggregator, subset: allCols[vCol], allValues: allCols[vCol], context: context))
            }
            return gt
        }() : nil

        if config.totalDepth < 0, let gt = grandTotalRow { output.append(gt) }
        if abs(config.totalDepth) == 2 && rowWidth >= 2 {
            appendHierarchicalGroupBySubtotals(
                computedRows: computedRows, allIndices: allIndices, allCols: allCols,
                config: config, uses1904: uses1904, context: context, into: &output
            )
        } else {
            for item in computedRows { output.append(item.full) }
        }
        if config.totalDepth > 0, let gt = grandTotalRow { output.append(gt) }
        return output
    }

    private mutating func appendHierarchicalGroupBySubtotals(
        computedRows: [(key: [ScalarValue], vals: [ScalarValue], full: [ScalarValue])],
        allIndices: [Int],
        allCols: [[ScalarValue]],
        config: GroupByConfig,
        uses1904: Bool,
        context: EvaluationContext,
        into output: inout [[ScalarValue]]
    ) {
        let rowWidth = config.rowFields[0].count, valWidth = config.values[0].count
        var outerDataIndices: [NormalizedKeyAtom: [Int]] = [:]
        for idx in allIndices {
            outerDataIndices[Self.normalizeKeyAtom(config.rowFields[idx][0], uses1904: uses1904), default: []].append(idx)
        }
        var outerOrder: [NormalizedKeyAtom] = []
        var outerComputedRows: [NormalizedKeyAtom: [[ScalarValue]]] = [:]
        var outerDisplayKey: [NormalizedKeyAtom: ScalarValue] = [:]
        for item in computedRows {
            let atom = Self.normalizeKeyAtom(item.key[0], uses1904: uses1904)
            if outerComputedRows[atom] == nil {
                outerOrder.append(atom)
                outerDisplayKey[atom] = item.key[0]
            }
            outerComputedRows[atom, default: []].append(item.full)
        }
        let outerSpecs = config.sortSpecs.filter { colSpec in
            let idx = abs(colSpec) - 1
            return idx == 0 || idx >= rowWidth
        }
        var groups: [(subRow: [ScalarValue], sortRow: [ScalarValue], members: [[ScalarValue]])] = []
        groups.reserveCapacity(outerOrder.count)
        for atom in outerOrder {
            let disp = outerDisplayKey[atom] ?? .text("")
            var subRow = [ScalarValue](repeating: .text(""), count: rowWidth)
            subRow[0] = disp; subRow[1] = .text("Total")
            var sortRow = [ScalarValue](repeating: .text(""), count: rowWidth)
            sortRow[0] = disp
            let memberIndices = outerDataIndices[atom] ?? []
            for vCol in 0..<valWidth {
                let agg = applyAggregator(
                    config.aggregator, subset: memberIndices.map { config.values[$0][vCol] },
                    allValues: allCols[vCol], context: context
                )
                subRow.append(agg); sortRow.append(agg)
            }
            groups.append((subRow, sortRow, outerComputedRows[atom] ?? []))
        }
        let effOuterSpecs = outerSpecs.isEmpty ? [1] : outerSpecs
        groups.sort {
            Self.compareRowsBySpecs(lhs: $0.sortRow, rhs: $1.sortRow, specs: effOuterSpecs, uses1904: uses1904)
        }
        for grp in groups {
            if config.totalDepth < 0 { output.append(grp.subRow) }
            output.append(contentsOf: grp.members)
            if config.totalDepth > 0 { output.append(grp.subRow) }
        }
    }

    private mutating func evalPivotBy(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 4...10)
        let rowOmitted = arguments.isEmpty || arguments[0] == .omitted
        let colOmitted = arguments.count < 2 || arguments[1] == .omitted
        guard !(rowOmitted && colOmitted) else { throw .value }

        let rawValues = valueToMatrix(evaluateAST(arguments[2], context: context))
        let totalRows = rawValues.count
        guard totalRows >= 1, !rawValues[0].isEmpty else { throw .value }

        let rawRowFields: [[ScalarValue]] = rowOmitted
            ? Array(repeating: [], count: totalRows) : valueToMatrix(evaluateAST(arguments[0], context: context))
        let rawColFields: [[ScalarValue]] = colOmitted
            ? Array(repeating: [], count: totalRows) : valueToMatrix(evaluateAST(arguments[1], context: context))
        guard rawRowFields.count == totalRows, rawColFields.count == totalRows else { throw .value }
        let rowWidth = rowOmitted ? 0 : rawRowFields[0].count
        let colWidth = colOmitted ? 0 : rawColFields[0].count, valWidth = rawValues[0].count
        let aggregator = try resolveCallableOrEta(arguments[3], context: context)
        let headerMode = try resolveFieldHeadersMode(args: arguments, idx: 4, values: rawValues, context: context)
        let rowTotalDepth = try argInt(arguments, 5, default: rowWidth > 0 ? 1 : 0, context: context)
        let rowSortSpecs = try parseSortOrderSpecs(
            args: arguments, idx: 6, maxColumn: max(1, rowWidth + valWidth), defaultCols: rowWidth, context: context
        )
        let colTotalDepth = try argInt(arguments, 7, default: colWidth > 0 ? 1 : 0, context: context)
        let colSortSpecs = try parseSortOrderSpecs(
            args: arguments, idx: 8, maxColumn: max(1, colWidth + valWidth), defaultCols: colWidth, context: context
        )
        guard [-2, -1, 0, 1, 2].contains(rowTotalDepth), [-2, -1, 0, 1, 2].contains(colTotalDepth) else { throw .value }
        let filterKeep = try parseFilterMask(args: arguments, idx: 9, expectedCount: totalRows, context: context)

        let hasInputHeader = (headerMode == 1 || headerMode == 3), showHeaders = (headerMode == 2 || headerMode == 3)
        let startRow = hasInputHeader ? 1 : 0
        guard startRow < totalRows else { throw .calc }

        var filtRows: [[ScalarValue]] = [], filtCols: [[ScalarValue]] = [], filtVals: [[ScalarValue]] = []
        for rIdx in startRow..<totalRows where filterKeep[rIdx] {
            filtRows.append(rawRowFields[rIdx]); filtCols.append(rawColFields[rIdx]); filtVals.append(rawValues[rIdx])
        }
        guard !filtVals.isEmpty else { throw .calc }

        let config = PivotByConfig(
            rowFields: filtRows, colFields: filtCols, values: filtVals,
            aggregator: aggregator, showHeaders: showHeaders,
            rowHeaders: hasInputHeader ? rawRowFields[0] : (0..<rowWidth).map { .text("Row Field \($0 + 1)") },
            colHeaders: hasInputHeader ? rawColFields[0] : (0..<colWidth).map { .text("Col Field \($0 + 1)") },
            valHeaders: hasInputHeader ? rawValues[0] : (0..<valWidth).map { .text("Value \($0 + 1)") },
            rowTotalDepth: rowWidth > 0 ? rowTotalDepth : 0, rowSortSpecs: rowSortSpecs,
            colTotalDepth: colWidth > 0 ? colTotalDepth : 0, colSortSpecs: colSortSpecs
        )
        return .array(buildPivotByMatrix(config: config, context: context))
    }

    private mutating func buildPivotByMatrix(config: PivotByConfig, context: EvaluationContext) -> [[ScalarValue]] {
        let uses1904 = workbook.uses1904DateSystem
        let valWidth = config.valHeaders.count, numData = config.values.count
        let allCols: [[ScalarValue]] = (0..<valWidth).map { vCol in config.values.map { $0[vCol] } }

        let (rowGroups, colGroups, rowTotalsByGroup) = prepareSortedPivotGroups(
            config: config, allCols: allCols, uses1904: uses1904, context: context
        )
        let cellBuckets = Self.buildPivotCellBuckets(
            config: config, rowGroups: rowGroups, colGroups: colGroups, numData: numData, uses1904: uses1904
        )
        var output: [[ScalarValue]] = []
        appendPivotHeaders(config: config, colGroups: colGroups, into: &output)

        if config.rowTotalDepth < 0 {
            output.append(makePivotRow(
                rPosOpt: nil, config: config, rowGroups: rowGroups, colGroups: colGroups,
                rowTotalsByGroup: rowTotalsByGroup, cellBuckets: cellBuckets, allCols: allCols, context: context
            ))
        }
        for rPos in 0..<rowGroups.count {
            output.append(makePivotRow(
                rPosOpt: rPos, config: config, rowGroups: rowGroups, colGroups: colGroups,
                rowTotalsByGroup: rowTotalsByGroup, cellBuckets: cellBuckets, allCols: allCols, context: context
            ))
        }
        if config.rowTotalDepth > 0 {
            output.append(makePivotRow(
                rPosOpt: nil, config: config, rowGroups: rowGroups, colGroups: colGroups,
                rowTotalsByGroup: rowTotalsByGroup, cellBuckets: cellBuckets, allCols: allCols, context: context
            ))
        }
        return output
    }

    private mutating func prepareSortedPivotGroups(
        config: PivotByConfig, allCols: [[ScalarValue]], uses1904: Bool, context: EvaluationContext
    ) -> (rowGroups: [GroupEntry], colGroups: [GroupEntry], rowTotals: [[ScalarValue]]) {
        let rowWidth = config.rowHeaders.count, colWidth = config.colHeaders.count
        let valWidth = config.valHeaders.count, numData = config.values.count
        var rowGroups = rowWidth > 0
            ? Self.collectUniqueGroups(fields: config.rowFields, uses1904: uses1904)
            : [GroupEntry(displayKey: [], rowIndices: Array(0..<numData))]
        var colGroups = colWidth > 0
            ? Self.collectUniqueGroups(fields: config.colFields, uses1904: uses1904)
            : [GroupEntry(displayKey: [], rowIndices: Array(0..<numData))]

        var rowTotals: [[ScalarValue]] = rowGroups.map { entry in
            (0..<valWidth).map { vCol in
                applyAggregator(
                    config.aggregator, subset: entry.rowIndices.map { config.values[$0][vCol] },
                    allValues: allCols[vCol], context: context
                )
            }
        }
        if rowWidth > 0 {
            var order = Array(0..<rowGroups.count)
            order.sort {
                Self.compareRowsBySpecs(
                    lhs: rowGroups[$0].displayKey + rowTotals[$0],
                    rhs: rowGroups[$1].displayKey + rowTotals[$1],
                    specs: config.rowSortSpecs, uses1904: uses1904
                )
            }
            rowGroups = order.map { rowGroups[$0] }; rowTotals = order.map { rowTotals[$0] }
        }
        if colWidth > 0 {
            let colTotals: [[ScalarValue]] = colGroups.map { entry in
                (0..<valWidth).map { vCol in
                    applyAggregator(
                        config.aggregator, subset: entry.rowIndices.map { config.values[$0][vCol] },
                        allValues: allCols[vCol], context: context
                    )
                }
            }
            var order = Array(0..<colGroups.count)
            order.sort {
                Self.compareRowsBySpecs(
                    lhs: colGroups[$0].displayKey + colTotals[$0],
                    rhs: colGroups[$1].displayKey + colTotals[$1],
                    specs: config.colSortSpecs, uses1904: uses1904
                )
            }
            colGroups = order.map { colGroups[$0] }
        }
        return (rowGroups, colGroups, rowTotals)
    }

    private static func buildPivotCellBuckets(
        config: PivotByConfig, rowGroups: [GroupEntry], colGroups: [GroupEntry], numData: Int, uses1904: Bool
    ) -> [Int: [Int]] {
        var cellBuckets: [Int: [Int]] = [:]
        guard !config.rowHeaders.isEmpty && !config.colHeaders.isEmpty else { return cellBuckets }
        var rKeyToPos: [GroupKey: Int] = [:], cKeyToPos: [GroupKey: Int] = [:]
        for (pos, grp) in rowGroups.enumerated() { rKeyToPos[makeGroupKey(grp.displayKey, uses1904: uses1904)] = pos }
        for (pos, grp) in colGroups.enumerated() { cKeyToPos[makeGroupKey(grp.displayKey, uses1904: uses1904)] = pos }
        let cCount = colGroups.count
        for idx in 0..<numData {
            if let rPos = rKeyToPos[makeGroupKey(config.rowFields[idx], uses1904: uses1904)],
               let cPos = cKeyToPos[makeGroupKey(config.colFields[idx], uses1904: uses1904)] {
                cellBuckets[rPos * cCount + cPos, default: []].append(idx)
            }
        }
        return cellBuckets
    }

    private mutating func makePivotRow(
        rPosOpt: Int?, config: PivotByConfig, rowGroups: [GroupEntry], colGroups: [GroupEntry],
        rowTotalsByGroup: [[ScalarValue]], cellBuckets: [Int: [Int]],
        allCols: [[ScalarValue]], context: EvaluationContext
    ) -> [ScalarValue] {
        let rowWidth = config.rowHeaders.count, colWidth = config.colHeaders.count, valWidth = config.valHeaders.count
        var line: [ScalarValue] = []
        if let rPos = rPosOpt {
            line.append(contentsOf: rowGroups[rPos].displayKey)
        } else if rowWidth > 0 {
            var gt = [ScalarValue](repeating: .text(""), count: rowWidth); gt[0] = .text("Total")
            line.append(contentsOf: gt)
        }
        let colTotalsSlice: [ScalarValue] = (0..<valWidth).map { vCol in
            if let rPos = rPosOpt { return rowTotalsByGroup[rPos][vCol] }
            return applyAggregator(config.aggregator, subset: allCols[vCol], allValues: allCols[vCol], context: context)
        }
        if config.colTotalDepth < 0 { line.append(contentsOf: colTotalsSlice) }
        for (cPos, cGrp) in colGroups.enumerated() {
            let indices: [Int] = if let rPos = rPosOpt {
                colWidth > 0 ? (cellBuckets[rPos * colGroups.count + cPos] ?? []) : rowGroups[rPos].rowIndices
            } else {
                cGrp.rowIndices
            }
            for vCol in 0..<valWidth {
                if indices.isEmpty {
                    line.append(.text(""))
                } else {
                    let sub = indices.map { config.values[$0][vCol] }
                    line.append(applyAggregator(config.aggregator, subset: sub, allValues: allCols[vCol], context: context))
                }
            }
        }
        if config.colTotalDepth > 0 { line.append(contentsOf: colTotalsSlice) }
        return line
    }

    private func appendPivotHeaders(
        config: PivotByConfig, colGroups: [GroupEntry], into output: inout [[ScalarValue]]
    ) {
        let rowWidth = config.rowHeaders.count, colWidth = config.colHeaders.count, valWidth = config.valHeaders.count
        let needValHeaderRow = config.showHeaders && (valWidth > 1 || colWidth == 0)
        if colWidth > 0 {
            for level in 0..<colWidth {
                let isBottom = (level == colWidth - 1) && !needValHeaderRow
                var hRow: [ScalarValue] = isBottom && config.showHeaders
                    ? config.rowHeaders : Array(repeating: .text(""), count: rowWidth)
                if config.colTotalDepth < 0 {
                    for vIdx in 0..<valWidth { hRow.append((level == 0 && vIdx == 0) ? .text("Total") : .text("")) }
                }
                for grp in colGroups {
                    for vIdx in 0..<valWidth { hRow.append(vIdx == 0 ? grp.displayKey[level] : .text("")) }
                }
                if config.colTotalDepth > 0 {
                    for vIdx in 0..<valWidth { hRow.append((level == 0 && vIdx == 0) ? .text("Total") : .text("")) }
                }
                output.append(hRow)
            }
        }
        if needValHeaderRow {
            var vRow: [ScalarValue] = config.showHeaders ? config.rowHeaders : Array(repeating: .text(""), count: rowWidth)
            let slotCount = colGroups.count + (config.colTotalDepth != 0 ? 1 : 0)
            for _ in 0..<slotCount { vRow.append(contentsOf: config.valHeaders) }
            output.append(vRow)
        }
    }

    mutating func applyAggregator(
        _ aggregator: CallableAggregator, subset: [ScalarValue], allValues: [ScalarValue], context: EvaluationContext
    ) -> ScalarValue {
        switch aggregator {
        case .lambda(let closure):
            let subArr = FormulaValue.array(subset.map { [$0] })
            let firstTry = invokeLambda(closure, arguments: [subArr], currentAddress: context.currentAddress)
            if case .scalar(.error(.value)) = firstTry, !subset.contains(.error(.value)) {
                let allArr = FormulaValue.array(allValues.map { [$0] })
                let secondTry = invokeLambda(closure, arguments: [subArr, allArr], currentAddress: context.currentAddress)
                return singleScalar(from: secondTry, context: context)
            }
            return singleScalar(from: firstTry, context: context)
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
        case "SUM": return .number(nums.reduce(0.0, +))
        case "AVERAGE": return nums.isEmpty ? .error(.div0) : .number(nums.reduce(0.0, +) / Double(nums.count))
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

    private static func collectUniqueGroups(fields: [[ScalarValue]], uses1904: Bool) -> [GroupEntry] {
        var entries: [GroupEntry] = []
        var lookup: [GroupKey: Int] = [:]
        for (rIdx, row) in fields.enumerated() {
            let key = makeGroupKey(row, uses1904: uses1904)
            if let existing = lookup[key] {
                entries[existing].rowIndices.append(rIdx)
            } else {
                lookup[key] = entries.count
                entries.append(GroupEntry(displayKey: row, rowIndices: [rIdx]))
            }
        }
        return entries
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
