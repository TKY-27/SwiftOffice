import Foundation

// MARK: - Lookup, Reference, Multi-Area `AREAS` and `INDEX` Functions

extension FormulaEvaluationEngine {
    mutating func evaluateLookupReferenceFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        if let shaped = try evaluateDynamicArrayShapingFunction(name: name, arguments: arguments, context: context) {
            return shaped
        }
        if let res = try evaluateCoreLookupFunction(name: name, arguments: arguments, context: context) {
            return res
        }
        return try evaluateReferenceGeometryFunction(name: name, arguments: arguments, context: context)
    }

    private mutating func evaluateCoreLookupFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "CHOOSE": return try evalChoose(arguments: arguments, context: context)
        case "VLOOKUP", "HLOOKUP":
            return try evalVHLookup(arguments: arguments, vertical: name == "VLOOKUP", context: context)
        case "MATCH", "XMATCH":
            return try evalMatchOrXMatch(isX: name == "XMATCH", arguments: arguments, context: context)
        case "XLOOKUP": return try evalXLookup(arguments: arguments, context: context)
        case "LOOKUP": return try evalClassicLookup(arguments: arguments, context: context)
        case "INDEX": return try evalIndex(arguments: arguments, context: context)
        default: return nil
        }
    }

    private mutating func evaluateReferenceGeometryFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "GETPIVOTDATA": return try evalGetPivotData(arguments: arguments, context: context)
        case "AREAS":
            try requireArgs(arguments, 1)
            return .scalar(.number(Double(try countReferenceAreas(arguments[0], context: context))))
        case "SINGLE":
            try requireArgs(arguments, 1)
            return applyImplicitIntersection(on: evaluateAST(arguments[0], context: context), context: context)
        case "HYPERLINK":
            try requireArgs(arguments, 1...2)
            if arguments.count == 2 && arguments[1] != .omitted { return evaluateAST(arguments[1], context: context) }
            return try liftUnaryString(arguments, context: context) { .text($0) }
        case "OFFSET": return try evalOffset(arguments: arguments, context: context)
        case "INDIRECT": return try evalIndirect(arguments: arguments, context: context)
        case "ROW", "COLUMN": return try evalRowOrColumn(isRow: name == "ROW", arguments: arguments, context: context)
        case "ROWS", "COLUMNS": return try evalRowsOrColumnsCount(isRows: name == "ROWS", arguments: arguments, context: context)
        case "ADDRESS": return try evalAddress(arguments: arguments, context: context)
        case "TRANSPOSE":
            try requireArgs(arguments, 1)
            let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
            let rows = mat.count, cols = mat[0].count
            let out = (0..<cols).map { c in
                (0..<rows).map { r in mat[r][c] == .blank ? ScalarValue.number(0.0) : mat[r][c] }
            }
            return (cols == 1 && rows == 1) ? .scalar(out[0][0]) : .array(out)
        default:
            return nil
        }
    }

    private mutating func evalChoose(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        guard arguments.count >= 2 else { throw .value }
        let idxMat = valueToMatrix(evaluateOperand(arguments[0], context: context))
        let uses1904 = workbook.uses1904DateSystem
        if idxMat.count == 1 && idxMat[0].count == 1 {
            switch Self.staticCoerceNumber(idxMat[0][0], uses1904: uses1904) {
            case .failure(let e): throw e
            case .success(let d):
                guard d.isFinite, d >= 1.0, d < Double(arguments.count) else { throw .value }
                let idx = Int(trunc(d))
                return arguments[idx] == .omitted ? .scalar(.number(0.0)) : evaluateAST(arguments[idx], context: context)
            }
        }
        var choices: [Int: [[ScalarValue]]] = [:]
        for row in idxMat {
            for cell in row {
                if case .success(let d) = Self.staticCoerceNumber(cell, uses1904: uses1904),
                   d.isFinite, d >= 1.0, d < Double(arguments.count) {
                    let idx = Int(trunc(d))
                    if choices[idx] == nil {
                        let mat = arguments[idx] == .omitted
                            ? [[ScalarValue.number(0.0)]] : valueToMatrix(evaluateAST(arguments[idx], context: context))
                        choices[idx] = mat
                    }
                }
            }
        }
        guard let (outRows, outCols) = broadcastDimensions([idxMat] + choices.values) else { throw .num }
        return .array((0..<outRows).map { r in
            (0..<outCols).map { c in
                guard let s = Self.broadcastElem(idxMat, r: r, c: c) else { return .error(.na) }
                switch Self.staticCoerceNumber(s, uses1904: uses1904) {
                case .failure(let e): return .error(e)
                case .success(let d):
                    guard d.isFinite, d >= 1.0, d < Double(arguments.count),
                          let chosen = choices[Int(trunc(d))] else { return .error(.value) }
                    return Self.broadcastElem(chosen, r: r, c: c) ?? .error(.na)
                }
            }
        })
    }

    private mutating func evalMatchOrXMatch(
        isX: Bool, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, isX ? 2...4 : 2...3)
        let lookupVal = evaluateOperand(arguments[0], context: context)
        if let error = decidingError(lookupVal) { throw error }
        let arrayVal = evaluateAST(arguments[1], context: context)
        let mMode: Int, sMode: Int, wildcards: Bool, sameCat: Bool
        if isX {
            mMode = try argInt(arguments, 2, default: 0, context: context)
            sMode = try argInt(arguments, 3, default: 1, context: context)
            keepSavedResult(ifRegularExpression: mMode)
            guard [-1, 0, 1, 2].contains(mMode), [-2, -1, 1, 2].contains(sMode), !(mMode == 2 && abs(sMode) == 2) else {
                throw .value
            }
            wildcards = (mMode == 2); sameCat = false
        } else {
            let mt = try argInt(arguments, 2, default: 1, context: context)
            if mt > 0 {
                mMode = -1; sMode = 2; wildcards = false; sameCat = true
            } else if mt == 0 {
                mMode = 0; sMode = 1; wildcards = true; sameCat = false
            } else {
                mMode = 1; sMode = -2; wildcards = false; sameCat = true
            }
        }
        guard let (indexObj, _) = extract1DLookupIndex(from: arrayVal) else { throw isX ? .value : .na }
        let uses1904 = workbook.uses1904DateSystem
        return liftUnary(lookupVal) { needle in
            switch Self.findInLookupIndex(
                needle: needle, index: indexObj, matchMode: mMode, searchMode: sMode,
                allowWildcardsInExact: wildcards, sameCategoryApprox: sameCat, uses1904: uses1904
            ) {
            case .failure(let e): return .error(e)
            case .success(nil): return .error(.na)
            case .success(let hit?): return .number(Double(hit + 1))
            }
        }
    }

    /// Match mode 3 takes patterns in the syntax of PCRE2, which the regular expressions of Foundation do not share.
    private func keepSavedResult(ifRegularExpression matchMode: Int) {
        if matchMode == 3 { missingInput.wasNeeded = true }
    }

    private mutating func evalRowOrColumn(
        isRow: Bool, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 0...1)
        let norm: CellRange
        if arguments.isEmpty || arguments[0] == .omitted {
            guard let cur = context.currentAddress else { throw .value }
            norm = context.fixedArray ?? CellRange(uncheckedStart: cur, end: cur)
        } else {
            let target = evaluateAST(arguments[0], context: context)
            if case .scalar(.error(let e)) = target { throw e }
            guard case .reference(let ref) = target, ref.areas.count == 1, let area = ref.areas.first else { throw .value }
            norm = area.rawRange.normalized
        }
        if context.usesImplicitIntersection { return .scalar(.number(Double(isRow ? norm.start.row : norm.start.column))) }
        if isRow {
            return norm.rowCount == 1
                ? .scalar(.number(Double(norm.start.row)))
                : .array((norm.start.row...norm.end.row).map { [.number(Double($0))] })
        }
        return norm.columnCount == 1
            ? .scalar(.number(Double(norm.start.column)))
            : .array([(norm.start.column...norm.end.column).map { .number(Double($0)) }])
    }

    private mutating func evalRowsOrColumnsCount(
        isRows: Bool, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1)
        let v = evaluateAST(arguments[0], context: context)
        if case .scalar(.error(let e)) = v { throw e }
        if case .reference(let ref) = v {
            guard ref.areas.count == 1, let area = ref.areas.first else { throw .value }
            return .scalar(.number(Double(isRows ? area.rawRange.rowCount : area.rawRange.columnCount)))
        }
        let mat = valueToMatrix(v)
        return .scalar(.number(Double(isRows ? mat.count : mat[0].count)))
    }

    private mutating func evalAddress(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        let defs: [Int: ScalarValue] = [2: .number(1), 3: .boolean(true), 4: .text("")]
        return try liftArgs(arguments, arity: 2...5, defaults: defs, context: context) { a throws(ExcelError) in
            let row = try a.int(0), col = try a.int(1), absNum = try a.int(2), a1 = try a.bool(3)
            guard (1...CellAddress.maxRow).contains(row),
                  (1...CellAddress.maxColumn).contains(col),
                  (1...4).contains(absNum) else { throw .value }
            let rowAbs = (absNum == 1 || absNum == 2), colAbs = (absNum == 1 || absNum == 3)
            let body = a1
                ? CellAddress(uncheckedRow: row, column: col).formattedA1(isColumnAbsolute: colAbs, isRowAbsolute: rowAbs)
                : (rowAbs ? "R\(row)" : "R[\(row)]") + (colAbs ? "C\(col)" : "C[\(col)]")
            let sheetText = try a.str(4)
            if sheetText.hasPrefix("["), sheetText.contains("]"),
               sheetText.allSatisfy({ $0.isLetter || $0.isNumber || "[]_.".contains($0) }) {
                return .text(sheetText + "!" + body)
            }
            return .text(sheetText.isEmpty ? body : "\(Self.formatSheetPrefix(sheetText))!\(body)")
        }
    }

    private mutating func countReferenceAreas(_ ast: FormulaAST, context: EvaluationContext) throws(ExcelError) -> Int {
        switch evaluateAST(ast, context: context) {
        case .scalar(.error(let err)): throw err
        case .reference(let ref):
            guard !ref.areas.isEmpty else { throw .value }
            return ref.areas.count
        default: throw .value
        }
    }

    // MARK: - Lookup by Hash and Binary Search

    mutating func extract1DLookupIndex(from value: FormulaValue) -> (index: ColumnLookupIndex, isVertical: Bool)? {
        if case .reference(let ref) = value {
            guard let area = singleArea(of: ref) else { return nil }
            let c = effectiveRange(for: area, onSheetAt: area.startSheetIndex)
            if c.columnCount == 1 {
                let k = VectorSliceKey(
                    sheetIndex: area.startSheetIndex, startRow: c.start.row, endRow: c.end.row,
                    startCol: c.start.column, endCol: c.start.column
                )
                return (cachedLookupIndex(for: k), true)
            }
            if c.rowCount == 1 {
                let k = VectorSliceKey(
                    sheetIndex: area.startSheetIndex, startRow: c.start.row, endRow: c.start.row,
                    startCol: c.start.column, endCol: c.end.column
                )
                return (cachedLookupIndex(for: k), false)
            }
            return nil
        }
        let mat = valueToMatrix(value)
        if mat[0].count == 1 {
            return (Self.buildInMemoryLookupIndex(mat.map { $0[0] }, uses1904: workbook.uses1904DateSystem), true)
        }
        if mat.count == 1 {
            return (Self.buildInMemoryLookupIndex(mat[0], uses1904: workbook.uses1904DateSystem), false)
        }
        return nil
    }

    static func buildInMemoryLookupIndex(_ values: [ScalarValue], uses1904: Bool) -> ColumnLookupIndex {
        var firstExact: [LookupKey: Int] = [:], lastExact: [LookupKey: Int] = [:]
        for (idx, sv) in values.enumerated() where sv != .blank {
            if let lk = LookupKey(scalar: sv, uses1904: uses1904) {
                if firstExact[lk] == nil { firstExact[lk] = idx }
                lastExact[lk] = idx
            }
        }
        return ColumnLookupIndex(values: values, firstExact: firstExact, lastExact: lastExact)
    }

    private static func lookupCategory(_ s: ScalarValue) -> Int {
        switch s {
        case .number, .date: return 1
        case .text: return 2
        case .boolean: return 3
        case .blank, .error: return 0
        }
    }

    static func findInLookupIndex(
        needle: ScalarValue, index: ColumnLookupIndex, matchMode: Int, searchMode: Int,
        allowWildcardsInExact: Bool, sameCategoryApprox: Bool, uses1904: Bool, matchBlank: Bool = false
    ) -> Result<Int?, ExcelError> {
        if case .error(let e) = needle { return .failure(e) }
        let values = index.values
        guard !values.isEmpty else { return .success(nil) }
        if matchBlank && needle == .blank {
            return .success(searchMode > 0 ? values.firstIndex(of: .blank) : values.lastIndex(of: .blank))
        }
        let effNeedle: ScalarValue = needle == .blank ? .number(0.0) : needle
        let needleCat = lookupCategory(effNeedle)

        if matchMode == 2 || (matchMode == 0 && allowWildcardsInExact),
           case .text(let pat) = effNeedle,
           matchMode == 2 || pat.contains("~") || CriteriaMatcher.containsUnescapedWildcard(pat) {
            return .success(findWildcardMatch(pattern: pat, values: values, forward: searchMode >= 0))
        }

        if (matchMode == 0 || matchMode == 2) && abs(searchMode) == 1 {
            guard let lk = LookupKey(scalar: effNeedle, uses1904: uses1904) else { return .success(nil) }
            return .success(searchMode >= 0 ? index.firstExact[lk] : index.lastExact[lk])
        }
        if abs(searchMode) == 1, let lk = LookupKey(scalar: effNeedle, uses1904: uses1904),
           let exactHit = (searchMode >= 0 ? index.firstExact[lk] : index.lastExact[lk]) {
            return .success(exactHit)
        }

        let cmpCandidate: (ScalarValue) -> ComparisonResult? = { cand in
            let cat = lookupCategory(cand)
            if cat == 0 || (sameCategoryApprox && cat != needleCat) { return nil }
            return excelScalarOrdering(cand, effNeedle, uses1904: uses1904)
        }
        if abs(searchMode) == 2 {
            return .success(binarySearchLookup(
                values: values, ascending: searchMode == 2, matchMode: matchMode,
                sameCategoryApprox: sameCategoryApprox, cmpCandidate: cmpCandidate
            ))
        }
        return .success(linearApproxLookup(
            values: values, forward: searchMode >= 0, matchMode: matchMode,
            uses1904: uses1904, cmpCandidate: cmpCandidate
        ))
    }

    private static func findWildcardMatch(pattern: String, values: [ScalarValue], forward: Bool) -> Int? {
        let atoms = CriteriaMatcher.compilePattern(pattern)
        if forward {
            for i in 0..<values.count {
                if case .text(let cand) = values[i], CriteriaMatcher.matchCompiledAtoms(text: cand, atoms: atoms) {
                    return i
                }
            }
        } else {
            for i in stride(from: values.count - 1, through: 0, by: -1) {
                if case .text(let cand) = values[i], CriteriaMatcher.matchCompiledAtoms(text: cand, atoms: atoms) {
                    return i
                }
            }
        }
        return nil
    }

    private static func binarySearchLookup(
        values: [ScalarValue], ascending: Bool, matchMode: Int,
        sameCategoryApprox: Bool, cmpCandidate: (ScalarValue) -> ComparisonResult?
    ) -> Int? {
        var lo = 0, hi = values.count - 1, bestApprox: Int?
        while lo <= hi {
            let mid = (lo + hi) >> 1
            var probe = mid
            while probe <= hi && cmpCandidate(values[probe]) == nil { probe += 1 }
            if probe > hi {
                probe = mid - 1
                while probe >= lo && cmpCandidate(values[probe]) == nil { probe -= 1 }
                if probe < lo { break }
            }
            guard let ord = cmpCandidate(values[probe]) else { break }
            if ord == .orderedSame {
                var best = probe
                if sameCategoryApprox {
                    while best + 1 < values.count, cmpCandidate(values[best + 1]) == .orderedSame { best += 1 }
                }
                return best
            }
            let goRight = ascending ? (ord == .orderedAscending) : (ord == .orderedDescending)
            if goRight {
                if matchMode == (ascending ? -1 : 1) { bestApprox = probe }
                lo = max(mid + 1, probe + 1)
            } else {
                if matchMode == (ascending ? 1 : -1) { bestApprox = probe }
                hi = min(mid - 1, probe - 1)
            }
        }
        return matchMode == 0 ? nil : bestApprox
    }

    private static func linearApproxLookup(
        values: [ScalarValue], forward: Bool, matchMode: Int,
        uses1904: Bool, cmpCandidate: (ScalarValue) -> ComparisonResult?
    ) -> Int? {
        var bestIdx: Int?, bestVal: ScalarValue?
        let indices: StrideThrough<Int> = forward
            ? stride(from: 0, through: values.count - 1, by: 1)
            : stride(from: values.count - 1, through: 0, by: -1)
        for i in indices {
            let cand = values[i]
            guard let ord = cmpCandidate(cand) else { continue }
            if matchMode == -1 && ord == .orderedAscending {
                if bestVal == nil || excelScalarOrdering(cand, bestVal!, uses1904: uses1904) == .orderedDescending {
                    bestVal = cand; bestIdx = i
                }
            } else if matchMode == 1 && ord == .orderedDescending {
                if bestVal == nil || excelScalarOrdering(cand, bestVal!, uses1904: uses1904) == .orderedAscending {
                    bestVal = cand; bestIdx = i
                }
            }
        }
        return bestIdx
    }

    // MARK: - VLOOKUP, HLOOKUP, XLOOKUP, LOOKUP, INDEX, OFFSET, INDIRECT

    private mutating func evalVHLookup(
        arguments: [FormulaAST], vertical: Bool, context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 3...4)
        let lookupVal = evaluateOperand(arguments[0], context: context)
        if let error = decidingError(lookupVal) { throw error }
        let tableVal = evaluateAST(arguments[1], context: context)
        let rangeLookup = try argBool(arguments, 3, default: arguments.count < 4, context: context)
        let column = argScalar(arguments, 2, context: context)
        guard case .success(let offset) = coerceToNumber(column), offset < Double(Int.max) else { throw .ref }
        guard offset >= 1 else { throw .value }
        let offsetOneBased = Int(offset)

        let uses1904 = workbook.uses1904DateSystem
        let mMode = rangeLookup ? -1 : 0, sMode = rangeLookup ? 2 : 1

        if case .reference(let ref) = tableVal, let area = singleArea(of: ref) {
            let clamped = effectiveRange(for: area, onSheetAt: area.startSheetIndex)
            let span = vertical ? area.rawRange.normalized.columnCount : area.rawRange.normalized.rowCount
            guard offsetOneBased <= span else { throw .ref }
            let keySlice = vertical
                ? VectorSliceKey(
                    sheetIndex: area.startSheetIndex, startRow: clamped.start.row, endRow: clamped.end.row,
                    startCol: clamped.start.column, endCol: clamped.start.column
                )
                : VectorSliceKey(
                    sheetIndex: area.startSheetIndex, startRow: clamped.start.row, endRow: clamped.start.row,
                    startCol: clamped.start.column, endCol: clamped.end.column
                )
            let idxObj = cachedLookupIndex(for: keySlice)
            let targetCol = clamped.start.column + (vertical ? (offsetOneBased - 1) : 0)
            let targetRow = clamped.start.row + (vertical ? 0 : (offsetOneBased - 1))

            let lookupMat = valueToMatrix(lookupVal)
            var out: [[ScalarValue]] = []
            out.reserveCapacity(lookupMat.count)
            for row in lookupMat {
                var outRow: [ScalarValue] = []
                outRow.reserveCapacity(row.count)
                for needle in row {
                    switch Self.findInLookupIndex(
                        needle: needle, index: idxObj, matchMode: mMode, searchMode: sMode,
                        allowWildcardsInExact: !rangeLookup, sameCategoryApprox: rangeLookup, uses1904: uses1904
                    ) {
                    case .failure(let e): outRow.append(.error(e))
                    case .success(nil): outRow.append(.error(.na))
                    case .success(let hit?):
                        let addr = vertical
                            ? CellAddress(uncheckedRow: clamped.start.row + hit, column: targetCol)
                            : CellAddress(uncheckedRow: targetRow, column: clamped.start.column + hit)
                        let v = readSingleCell(sheetIndex: area.startSheetIndex, address: addr)
                        outRow.append(v == .blank ? .number(0.0) : v)
                    }
                }
                out.append(outRow)
            }
            return (out.count == 1 && out[0].count == 1) ? .scalar(out[0][0]) : .array(out)
        }

        let mat = valueToMatrix(tableVal)
        let span = vertical ? mat[0].count : mat.count
        guard offsetOneBased <= span else { throw .ref }
        let idxObj = Self.buildInMemoryLookupIndex(vertical ? mat.map { $0[0] } : mat[0], uses1904: uses1904)
        return liftUnary(lookupVal) { needle in
            switch Self.findInLookupIndex(
                needle: needle, index: idxObj, matchMode: mMode, searchMode: sMode,
                allowWildcardsInExact: !rangeLookup, sameCategoryApprox: rangeLookup, uses1904: uses1904
            ) {
            case .failure(let e): return .error(e)
            case .success(nil): return .error(.na)
            case .success(let hit?):
                let v = vertical ? mat[hit][offsetOneBased - 1] : mat[offsetOneBased - 1][hit]
                return v == .blank ? .number(0.0) : v
            }
        }
    }

    private mutating func evalXLookup(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 3...6)
        let lookupVal = evaluateOperand(arguments[0], context: context)
        if let error = decidingError(lookupVal) { throw error }
        let lookupArrVal = evaluateAST(arguments[1], context: context)
        let returnArrVal = evaluateAST(arguments[2], context: context)
        if case .scalar(.error(let e)) = lookupArrVal { throw e }
        if case .scalar(.error(let e)) = returnArrVal { throw e }

        let mMode = try argInt(arguments, 4, default: 0, context: context)
        let sMode = try argInt(arguments, 5, default: 1, context: context)
        keepSavedResult(ifRegularExpression: mMode)
        guard [-1, 0, 1, 2].contains(mMode), [-2, -1, 1, 2].contains(sMode), !(mMode == 2 && abs(sMode) == 2) else {
            throw .value
        }

        guard let (indexObj, isVertical) = extract1DLookupIndex(from: lookupArrVal) else { throw .value }
        let len = indexObj.values.count, uses1904 = workbook.uses1904DateSystem
        let lookupMat = valueToMatrix(lookupVal)

        if lookupMat.count == 1 && lookupMat[0].count == 1 {
            let found = try resolveSingleXLookup(
                needle: lookupMat[0][0], indexObj: indexObj, isVertical: isVertical, len: len,
                returnArrVal: returnArrVal, mMode: mMode, sMode: sMode, uses1904: uses1904
            )
            if let found { return found }
            return try notFoundXLookup(arguments, context: context)
        }
        return try resolveBatchXLookup(
            lookupMat: lookupMat, indexObj: indexObj, isVertical: isVertical, len: len,
            returnArrVal: returnArrVal, mMode: mMode, sMode: sMode, uses1904: uses1904
        ) { engine throws(ExcelError) in
            engine.singleScalar(from: try engine.notFoundXLookup(arguments, context: context), context: context)
        }
    }

    /// The fourth argument, which only counts when something was not found.
    private mutating func notFoundXLookup(
        _ arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        guard arguments.count >= 4, arguments[3] != .omitted else { throw .na }
        return evaluateAST(arguments[3], context: context)
    }

    private mutating func resolveSingleXLookup(
        needle: ScalarValue, indexObj: ColumnLookupIndex, isVertical: Bool, len: Int,
        returnArrVal: FormulaValue, mMode: Int, sMode: Int, uses1904: Bool
    ) throws(ExcelError) -> FormulaValue? {
        switch Self.findInLookupIndex(
            needle: needle, index: indexObj, matchMode: mMode, searchMode: sMode,
            allowWildcardsInExact: mMode == 2, sameCategoryApprox: false, uses1904: uses1904, matchBlank: true
        ) {
        case .failure(let e): throw e
        case .success(nil): return nil
        case .success(let hit?):
            if case .reference(let rRef) = returnArrVal, let rArea = singleArea(of: rRef) {
                let rc = effectiveRange(for: rArea, onSheetAt: rArea.startSheetIndex)
                if isVertical {
                    guard rc.rowCount == len else { throw .value }
                    let row = rc.start.row + hit
                    return .reference(EvaluatedReference(area: ReferenceArea(
                        startSheetIndex: rArea.startSheetIndex, endSheetIndex: rArea.startSheetIndex,
                        rawRange: CellRange(
                            uncheckedStart: CellAddress(uncheckedRow: row, column: rc.start.column),
                            end: CellAddress(uncheckedRow: row, column: rc.end.column)
                        )
                    )))
                }
                guard rc.columnCount == len else { throw .value }
                let col = rc.start.column + hit
                return .reference(EvaluatedReference(area: ReferenceArea(
                    startSheetIndex: rArea.startSheetIndex, endSheetIndex: rArea.startSheetIndex,
                    rawRange: CellRange(
                        uncheckedStart: CellAddress(uncheckedRow: rc.start.row, column: col),
                        end: CellAddress(uncheckedRow: rc.end.row, column: col)
                    )
                )))
            }
            let rMat = valueToMatrix(returnArrVal)
            if isVertical {
                guard rMat.count == len else { throw .value }
                let row = rMat[hit].map { $0 == .blank ? ScalarValue.number(0.0) : $0 }
                return row.count == 1 ? .scalar(row[0]) : .array([row])
            }
            guard rMat[0].count == len else { throw .value }
            let col = rMat.map { [$0[hit] == .blank ? ScalarValue.number(0.0) : $0[hit]] }
            return col.count == 1 ? .scalar(col[0][0]) : .array(col)
        }
    }

    private mutating func resolveBatchXLookup(
        lookupMat: [[ScalarValue]], indexObj: ColumnLookupIndex, isVertical: Bool, len: Int,
        returnArrVal: FormulaValue, mMode: Int, sMode: Int, uses1904: Bool,
        notFound: (inout Self) throws(ExcelError) -> ScalarValue
    ) throws(ExcelError) -> FormulaValue {
        let hits = lookupMat.map { row in
            row.map { needle in
                Self.findInLookupIndex(
                    needle: needle, index: indexObj, matchMode: mMode, searchMode: sMode,
                    allowWildcardsInExact: mMode == 2, sameCategoryApprox: false, uses1904: uses1904, matchBlank: true
                )
            }
        }
        var fallback = ScalarValue.error(.na)
        if hits.contains(where: { $0.contains(.success(nil)) }) {
            do throws(ExcelError) { fallback = try notFound(&self) } catch { fallback = .error(error) }
        }
        if case .reference(let rRef) = returnArrVal, let rArea = singleArea(of: rRef) {
            let rc = effectiveRange(for: rArea, onSheetAt: rArea.startSheetIndex)
            guard (isVertical ? rc.rowCount : rc.columnCount) == len else { throw .value }
            return .array(hits.map { row in
                row.map { hit in
                    switch hit {
                    case .failure(let e): return .error(e)
                    case .success(nil): return fallback
                    case .success(let hit?):
                        let addr = isVertical
                            ? CellAddress(uncheckedRow: rc.start.row + hit, column: rc.start.column)
                            : CellAddress(uncheckedRow: rc.start.row, column: rc.start.column + hit)
                        let v = readSingleCell(sheetIndex: rArea.startSheetIndex, address: addr)
                        return v == .blank ? .number(0.0) : v
                    }
                }
            })
        }
        let rMat = valueToMatrix(returnArrVal)
        guard (isVertical ? rMat.count : rMat[0].count) == len else { throw .value }
        return .array(hits.map { row in
            row.map { hit in
                switch hit {
                case .failure(let e): return .error(e)
                case .success(nil): return fallback
                case .success(let hit?):
                    let v = isVertical ? rMat[hit][0] : rMat[0][hit]
                    return v == .blank ? .number(0.0) : v
                }
            }
        })
    }

    private mutating func evalClassicLookup(
        arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...3)
        let lookupVal = evaluateOperand(arguments[0], context: context)
        if let error = decidingError(lookupVal) { throw error }
        let uses1904 = workbook.uses1904DateSystem
        let context = context.arrayContext
        if arguments.count == 2 {
            let mat = valueToMatrix(evaluateAST(arguments[1], context: context))
            let rows = mat.count, cols = mat[0].count, searchByCol = rows >= cols
            let sVec = searchByCol ? mat.map { $0[0] } : mat[0]
            let rVec = searchByCol ? mat.map { $0[cols - 1] } : mat[rows - 1]
            let idxObj = Self.buildInMemoryLookupIndex(sVec, uses1904: uses1904)
            return liftUnary(lookupVal) { needle in
                switch Self.findInLookupIndex(
                    needle: needle, index: idxObj, matchMode: -1, searchMode: 2,
                    allowWildcardsInExact: false, sameCategoryApprox: true, uses1904: uses1904
                ) {
                case .failure(let e): return .error(e)
                case .success(nil): return .error(.na)
                case .success(let hit?): return rVec[hit] == .blank ? .number(0.0) : rVec[hit]
                }
            }
        }
        guard let (sIdx, _) = extract1DLookupIndex(from: evaluateAST(arguments[1], context: context)) else { throw .na }
        let results = evaluateAST(arguments[2], context: context)
        // Only the selected result is a dependency. The rest of the vector may include this formula.
        let matrix: [[ScalarValue]]
        if case .reference = results { matrix = [] } else { matrix = valueToMatrix(results) }
        let out = valueToMatrix(lookupVal).map { row in
            row.map { needle -> ScalarValue in
                switch Self.findInLookupIndex(
                    needle: needle, index: sIdx, matchMode: -1, searchMode: 2,
                    allowWildcardsInExact: false, sameCategoryApprox: true, uses1904: uses1904
                ) {
                case .failure(let e): return .error(e)
                case .success(nil): return .error(.na)
                case .success(let hit?):
                    let v: ScalarValue
                    if case .reference(let ref) = results {
                        guard let area = singleArea(of: ref) else { return .error(.na) }
                        let range = area.rawRange
                        guard min(range.rowCount, range.columnCount) == 1,
                              hit < max(range.rowCount, range.columnCount) else { return .error(.na) }
                        let row = range.start.row + (range.columnCount == 1 ? hit : 0)
                        let col = range.start.column + (range.rowCount == 1 ? hit : 0)
                        v = readSingleCell(sheetIndex: area.startSheetIndex, address: CellAddress(uncheckedRow: row, column: col))
                    } else if matrix.count == 1, hit < matrix[0].count {
                        v = matrix[0][hit]
                    } else if hit < matrix.count, matrix[hit].count == 1 {
                        v = matrix[hit][0]
                    } else { return .error(.na) }
                    return v == .blank ? .number(0) : v
                }
            }
        }
        return out.count == 1 && out[0].count == 1 ? .scalar(out[0][0]) : .array(out)
    }

    private mutating func evalIndex(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...4)
        let base = evaluateAST(arguments[0], context: context.arrayContext)
        if case .scalar(.error(let e)) = base { throw e }
        let areaNum = try argInt(arguments, 3, default: 1, context: context)
        guard areaNum >= 1 else { throw .value }

        let rowMat = arguments[1] == .omitted
            ? [[ScalarValue.number(0)]] : valueToMatrix(evaluateOperand(arguments[1], context: context))
        let hasColSlot = arguments.count >= 3
        let colMat: [[ScalarValue]] = if !hasColSlot {
            [[ScalarValue.number(1)]]
        } else if arguments[2] == .omitted {
            [[ScalarValue.number(0)]]
        } else {
            valueToMatrix(evaluateOperand(arguments[2], context: context))
        }
        let singleIdx = rowMat.count == 1 && rowMat[0].count == 1 && colMat.count == 1 && colMat[0].count == 1

        if case .reference(let ref) = base {
            guard areaNum <= ref.areas.count else { throw .ref }
            let area = ref.areas[areaNum - 1]
            guard singleArea(of: EvaluatedReference(area: area)) != nil else { throw .value }
            if singleIdx {
                return try sliceReferenceIndex(
                    area: area, rScalar: rowMat[0][0], cScalar: colMat[0][0], hasColSlot: hasColSlot
                )
            }
        }
        if areaNum > 1 { throw .ref }
        let mat = valueToMatrix(base)
        if singleIdx {
            return try sliceSingleMatrixIndex(
                mat: mat, rScalar: rowMat[0][0], cScalar: colMat[0][0], hasColSlot: hasColSlot
            )
        }
        return sliceBroadcastMatrixIndex(mat: mat, rowMat: rowMat, colMat: colMat, hasColSlot: hasColSlot)
    }

    private func sliceReferenceIndex(
        area: ReferenceArea, rScalar: ScalarValue, cScalar: ScalarValue, hasColSlot: Bool
    ) throws(ExcelError) -> FormulaValue {
        let norm = area.rawRange.normalized, uses1904 = workbook.uses1904DateSystem
        var rNum = try ScalarArgs(values: [rScalar], uses1904: uses1904).int(0)
        var cNum = hasColSlot ? try ScalarArgs(values: [cScalar], uses1904: uses1904).int(0) : 1
        if !hasColSlot {
            if norm.rowCount > 1 && norm.columnCount > 1 { throw rNum < 0 ? .value : .ref }
            if norm.rowCount == 1 && norm.columnCount > 1 { cNum = rNum; rNum = 1 }
        }
        guard rNum >= 0 && cNum >= 0 else { throw .value }
        guard (rNum == 0 || rNum <= norm.rowCount) && (cNum == 0 || cNum <= norm.columnCount) else { throw .ref }
        let rStart = rNum == 0 ? norm.start.row : (norm.start.row + rNum - 1)
        let rEnd = rNum == 0 ? norm.end.row : rStart
        let cStart = cNum == 0 ? norm.start.column : (norm.start.column + cNum - 1)
        let cEnd = cNum == 0 ? norm.end.column : cStart
        return .reference(EvaluatedReference(area: ReferenceArea(
            startSheetIndex: area.startSheetIndex, endSheetIndex: area.startSheetIndex,
            rawRange: CellRange(
                uncheckedStart: CellAddress(uncheckedRow: rStart, column: cStart),
                end: CellAddress(uncheckedRow: rEnd, column: cEnd)
            )
        )))
    }

    private func sliceSingleMatrixIndex(
        mat: [[ScalarValue]], rScalar: ScalarValue, cScalar: ScalarValue, hasColSlot: Bool
    ) throws(ExcelError) -> FormulaValue {
        let mRows = mat.count, mCols = mat[0].count, uses1904 = workbook.uses1904DateSystem
        var rNum = try ScalarArgs(values: [rScalar], uses1904: uses1904).int(0)
        var cNum = hasColSlot ? try ScalarArgs(values: [cScalar], uses1904: uses1904).int(0) : 1
        if !hasColSlot {
            if mRows > 1 && mCols > 1 { cNum = 0 }
            if mRows == 1 && mCols > 1 { cNum = rNum; rNum = 1 }
        }
        guard rNum >= 0 && cNum >= 0 else { throw .value }
        guard (rNum == 0 || rNum <= mRows) && (cNum == 0 || cNum <= mCols) else { throw .ref }
        if rNum == 0 && cNum == 0 { return .array(mat) }
        if rNum == 0 { return .array(mat.map { [$0[cNum - 1]] }) }
        if cNum == 0 { return .array([mat[rNum - 1]]) }
        let v = mat[rNum - 1][cNum - 1]
        return .scalar(v == .blank ? .number(0.0) : v)
    }

    private func sliceBroadcastMatrixIndex(
        mat: [[ScalarValue]], rowMat: [[ScalarValue]], colMat: [[ScalarValue]], hasColSlot: Bool
    ) -> FormulaValue {
        let mRows = mat.count, mCols = mat[0].count, uses1904 = workbook.uses1904DateSystem
        guard let (outRows, outCols) = broadcastDimensions([rowMat, colMat]) else { return .scalar(.error(.num)) }
        return .array((0..<outRows).map { r in
            (0..<outCols).map { c in
                guard let rv = Self.broadcastElem(rowMat, r: r, c: c),
                      let cv = Self.broadcastElem(colMat, r: r, c: c) else { return .error(.na) }
                do throws(ExcelError) {
                    let sa = ScalarArgs(values: [rv, cv], uses1904: uses1904)
                    var rNum = try sa.int(0), cNum = hasColSlot ? try sa.int(1) : 1
                    if !hasColSlot {
                        if mRows > 1 && mCols > 1 { throw .ref }
                        if mRows == 1 && mCols > 1 { cNum = rNum; rNum = 1 }
                    }
                    guard rNum >= 1 && cNum >= 1 else { throw .value }
                    guard rNum <= mRows && cNum <= mCols else { throw .ref }
                    let v = mat[rNum - 1][cNum - 1]
                    return v == .blank ? .number(0.0) : v
                } catch { return .error(error) }
            }
        })
    }

    private mutating func evalOffset(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 3...5)
        let base = evaluateAST(arguments[0], context: context)
        if case .scalar(.error(let e)) = base { throw e }
        guard case .reference(let ref) = base, let area = singleArea(of: ref) else { throw .value }
        let dRows = try argInt(arguments, 1, context: context), dCols = try argInt(arguments, 2, context: context)
        let norm = area.rawRange.normalized
        let h = (arguments.count >= 4 && arguments[3] != .omitted) ? try argInt(arguments, 3, context: context) : norm.rowCount
        let w = (arguments.count >= 5 && arguments[4] != .omitted) ? try argInt(arguments, 4, context: context) : norm.columnCount
        // Larger numbers leave the sheet, and their sum could leave `Int`.
        guard h != 0, w != 0, [dRows, dCols, h, w].allSatisfy({ abs($0) <= CellAddress.maxRow }) else { throw .ref }
        let startRow = norm.start.row + dRows + (h < 0 ? (h + 1) : 0), endRow = startRow + abs(h) - 1
        let startCol = norm.start.column + dCols + (w < 0 ? (w + 1) : 0), endCol = startCol + abs(w) - 1
        guard startRow >= 1 && endRow <= CellAddress.maxRow && startCol >= 1 && endCol <= CellAddress.maxColumn else {
            throw .ref
        }
        return .reference(EvaluatedReference(area: ReferenceArea(
            startSheetIndex: area.startSheetIndex, endSheetIndex: area.startSheetIndex,
            rawRange: CellRange(
                uncheckedStart: CellAddress(uncheckedRow: startRow, column: startCol),
                end: CellAddress(uncheckedRow: endRow, column: endCol)
            )
        )))
    }

    private mutating func evalIndirect(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1...2)
        let refText = try argString(arguments, 0, context: context).trimmingCharacters(in: .whitespaces)
        let a1Style = try argBool(arguments, 1, default: true, context: context)
        guard !refText.isEmpty else { throw .ref }
        if !a1Style { return try resolveR1C1Indirect(refText, context: context) }

        if let expr = lookupDefinedNameFormula(refText, scopedSheetIndex: context.sheetIndex) {
            let evalCtx = EvaluationContext(sheetIndex: context.sheetIndex, currentAddress: context.currentAddress)
            let v = evaluateFormulaString(expr, context: evalCtx)
            if case .reference = v { return v }
        }
        switch parseCached(refText) {
        case .failure: throw .ref
        case .success(let ast):
            switch ast {
            case .cell, .columnRange, .rowRange, .named, .structuredReference, .spillRange,
                 .binary(.range, _, _), .binary(.union, _, _), .binary(.intersect, _, _):
                let v = evaluateAST(ast, context: context)
                guard case .reference = v else { throw .ref }
                return v
            case .chain(_, let links) where links.last?.op.joinsReferences == true:
                let v = evaluateAST(ast, context: context)
                guard case .reference = v else { throw .ref }
                return v
            case .functionCall(let name, _) where TrimmedEdges(rawValue: name) != nil:
                return evaluateAST(ast, context: context)
            default: throw .ref
            }
        }
    }

    private func resolveR1C1Indirect(_ text: String, context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        var sheetIdx = context.sheetIndex, body = text
        if let bangIdx = text.lastIndex(of: "!") {
            var sName = String(text[..<bangIdx])
            if sName.hasPrefix("'") && sName.hasSuffix("'") && sName.count >= 2 {
                sName = String(sName.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
            }
            missingInput.recordExternalWorkbook(.single(sName))
            guard let found = findSheetIndex(named: sName) else { throw .ref }
            sheetIdx = found
            body = String(text[text.index(after: bangIdx)...])
        }
        let parts = body.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let cur = context.currentAddress ?? CellAddress(uncheckedRow: 1, column: 1)
        guard let a1 = Self.parseSingleR1C1(parts[0], origin: cur) else { throw .ref }
        let a2: CellAddress
        if parts.count == 2 {
            guard let parsed2 = Self.parseSingleR1C1(parts[1], origin: cur) else { throw .ref }
            a2 = parsed2
        } else {
            a2 = a1
        }
        return .reference(EvaluatedReference(area: ReferenceArea(
            startSheetIndex: sheetIdx, endSheetIndex: sheetIdx,
            rawRange: CellRange(uncheckedStart: a1, end: a2)
        )))
    }

    private static func parseSingleR1C1(_ s: String, origin: CellAddress) -> CellAddress? {
        let u = s.trimmingCharacters(in: .whitespaces).uppercased()
        guard u.hasPrefix("R"), let cPos = u.firstIndex(of: "C") else { return nil }
        let rPart = String(u[u.index(after: u.startIndex)..<cPos])
        let cPart = String(u[u.index(after: cPos)...])

        func decodeAxis(_ part: String, base: Int, maxVal: Int) -> Int? {
            if part.isEmpty { return base }
            if part.hasPrefix("[") && part.hasSuffix("]") {
                guard let delta = Int(part.dropFirst().dropLast()) else { return nil }
                return (1 - base...maxVal - base).contains(delta) ? base + delta : nil
            }
            guard let absVal = Int(part), (1...maxVal).contains(absVal) else { return nil }
            return absVal
        }
        guard let r = decodeAxis(rPart, base: origin.row, maxVal: CellAddress.maxRow),
              let c = decodeAxis(cPart, base: origin.column, maxVal: CellAddress.maxColumn) else { return nil }
        return CellAddress(uncheckedRow: r, column: c)
    }
}
