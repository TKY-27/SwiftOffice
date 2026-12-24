import Foundation

// MARK: - Top-Level Built-in Excel and Modern Excel 365 Function Dispatcher, Combinators, Logical and Information

extension FormulaEvaluationEngine {
    var textUnit: FormulaTextUnit { workbook.countsCodePoints ? .codePoint : .utf16 }

    mutating func evaluateFunction(
        name: String, domain: FunctionDomain, arguments: [FormulaAST], context: EvaluationContext
    ) -> FormulaValue {
        // Excel file format §3.2.3: array parameters force array evaluation throughout their expression.
        let context = context.usesImplicitIntersection && Self.arrayArguments.contains(name) ? context.arrayContext : context
        if domain == .lambdaFunctions {
            return evaluateHigherOrderFunction(name: name, arguments: arguments, context: context)
        }
        if !context.localBindings.isEmpty || !definedNamesByLower.isEmpty || !sheetDefinedNamesByLower.isEmpty,
           let result = evaluateBoundOrDefinedLambda(name: name, arguments: arguments, context: context) {
            return result
        }
        do throws(ExcelError) {
            let result: FormulaValue?
            switch domain {
            case .database: result = try evaluateExtendedExcel365Function(name: name, arguments: arguments, context: context)
            case .logical: result = try evaluateLogicalFunction(name: name, arguments: arguments, context: context)
            case .information: result = try evaluateInformationFunction(name: name, arguments: arguments, context: context)
            case .math: result = try evaluateMathTrigMatrixEngineeringFunction(name: name, arguments: arguments, context: context)
            case .statistics: result = try evaluateStatisticalFunction(name: name, arguments: arguments, context: context)
            case .distribution: result = try evaluateSpecialDistributionOrStatFunction(name: name, arguments: arguments, context: context)
            case .lookup: result = try evaluateLookupReferenceFunction(name: name, arguments: arguments, context: context)
            case .text: result = try evaluateTextFunction(name: name, arguments: arguments, context: context)
            case .date: result = try evaluateDateTimeFunction(name: name, arguments: arguments, context: context)
            case .financial: result = try evaluateFinancialFunction(name: name, arguments: arguments, context: context)
            case .bonds: result = try evaluateFixedIncomeFunction(name: name, arguments: arguments, context: context)
            case .lambdaFunctions, .unknown: result = nil
            }
            if let result { return result }
            missingInput.wasNeeded = true
            return .scalar(.error(.name))
        } catch {
            return .scalar(.error(error))
        }
    }

    static let arrayArguments: Set<String> = [
        "CHISQ.TEST", "CHITEST", "CORREL", "COVAR", "COVARIANCE.P", "COVARIANCE.S", "F.TEST", "FTEST", "GROWTH",
        "INTERCEPT", "LINEST", "LOGEST", "MDETERM", "MINVERSE", "MMULT", "MODE", "MODE.MULT", "MODE.SNGL",
        "PEARSON", "RSQ", "SLOPE", "STEYX", "SUMPRODUCT", "SUMX2MY2", "SUMX2PY2", "SUMXMY2",
        "T.TEST", "TTEST", "TRANSPOSE", "TREND", "FILTER", "SORT", "SORTBY", "UNIQUE"
    ]

    // MARK: - Typed Argument and N-Ary Dynamic-Array Broadcasting Combinators

    struct ScalarArgs {
        let values: [ScalarValue], uses1904: Bool

        func num(_ i: Int) throws(ExcelError) -> Double {
            switch FormulaEvaluationEngine.staticCoerceNumber(values[i], uses1904: uses1904) {
            case .success(let n): return n
            case .failure(let e): throw e
            }
        }

        func int(_ i: Int) throws(ExcelError) -> Int {
            let d = try num(i)
            guard d.isFinite, d >= Double(Int.min / 2) && d <= Double(Int.max / 2) else { throw .num }
            return Int(trunc(d))
        }

        func str(_ i: Int) throws(ExcelError) -> String {
            switch FormulaEvaluationEngine.staticCoerceString(values[i], uses1904: uses1904) {
            case .success(let s): return s
            case .failure(let e): throw e
            }
        }

        func bool(_ i: Int) throws(ExcelError) -> Bool {
            switch values[i] {
            case .error(let e): throw e
            case .blank: return false
            case .boolean(let b): return b
            case .number(let n):
                guard n.isFinite else { throw .num }
                return n != 0.0
            case .date(let d):
                return ExcelDateConverter.dateToSerial(d, uses1904: uses1904) != 0.0
            case .text(let s):
                let u = s.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                if u == "TRUE" { return true }
                if u == "FALSE" { return false }
                throw .value
            }
        }

        func date(_ i: Int) throws(ExcelError) -> Double {
            if case .text(let s) = values[i] {
                if let dt = ExcelDateConverter.parseDateString(s, uses1904: uses1904) { return dt }
                if let tm = ExcelDateConverter.parseTimeString(s) { return tm }
            }
            return try FormulaEvaluationEngine.dateSerial(try num(i))
        }
    }

    @inline(__always)
    mutating func requireArgs(_ args: [FormulaAST], _ count: Int) throws(ExcelError) {
        guard args.count == count else { throw .value }
    }

    @inline(__always)
    mutating func requireArgs(_ args: [FormulaAST], _ range: ClosedRange<Int>) throws(ExcelError) {
        guard range.contains(args.count) else { throw .value }
    }

    mutating func argScalar(_ args: [FormulaAST], _ idx: Int, context: EvaluationContext) -> ScalarValue {
        guard idx < args.count, args[idx] != .omitted else { return .blank }
        return singleScalar(from: evaluateAST(args[idx], context: context), context: context)
    }

    mutating func argNumber(
        _ args: [FormulaAST], _ idx: Int, default def: Double? = nil, context: EvaluationContext
    ) throws(ExcelError) -> Double {
        if idx >= args.count || args[idx] == .omitted { return def ?? 0.0 }
        switch coerceToNumber(argScalar(args, idx, context: context)) {
        case .success(let n): return n
        case .failure(let e): throw e
        }
    }

    mutating func argInt(
        _ args: [FormulaAST], _ idx: Int, default def: Int? = nil, context: EvaluationContext
    ) throws(ExcelError) -> Int {
        let d = try argNumber(args, idx, default: def.map(Double.init), context: context)
        guard d.isFinite, d >= Double(Int.min / 2) && d <= Double(Int.max / 2) else { throw .num }
        return Int(trunc(d))
    }

    mutating func argString(
        _ args: [FormulaAST], _ idx: Int, default def: String? = nil, context: EvaluationContext
    ) throws(ExcelError) -> String {
        if idx >= args.count || args[idx] == .omitted { return def ?? "" }
        switch coerceToString(argScalar(args, idx, context: context)) {
        case .success(let s): return s
        case .failure(let e): throw e
        }
    }

    mutating func argBool(
        _ args: [FormulaAST], _ idx: Int, default def: Bool? = nil, context: EvaluationContext
    ) throws(ExcelError) -> Bool {
        if idx >= args.count || args[idx] == .omitted { return def ?? false }
        switch coerceToBoolean(argScalar(args, idx, context: context)) {
        case .success(let b): return b
        case .failure(let e): throw e
        }
    }

    mutating func argDateSerial(_ args: [FormulaAST], _ idx: Int, context: EvaluationContext) throws(ExcelError) -> Double {
        let s = argScalar(args, idx, context: context)
        if case .text(let str) = s {
            if let dt = ExcelDateConverter.parseDateString(str, uses1904: workbook.uses1904DateSystem) { return dt }
            if let tm = ExcelDateConverter.parseTimeString(str) { return tm }
        }
        switch coerceToNumber(s) {
        case .success(let n): return try Self.dateSerial(n)
        case .failure(let e): throw e
        }
    }

    /// Dates end with the year 9999, so larger numbers cannot become whole days either.
    static func dateSerial(_ number: Double) throws(ExcelError) -> Double {
        guard abs(number) < 2_958_466 else { throw .num }
        return number
    }

    mutating func liftArgs(
        _ args: [FormulaAST], arity: ClosedRange<Int>, defaults: [Int: ScalarValue] = [:],
        context: EvaluationContext, kernel: (ScalarArgs) throws(ExcelError) -> ScalarValue
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(args, arity)
        let uses1904 = workbook.uses1904DateSystem, slotCount = arity.upperBound
        var matrices: [[[ScalarValue]]] = []
        matrices.reserveCapacity(slotCount)
        var maxRows = 1, maxCols = 1
        for idx in 0..<slotCount {
            let mat: [[ScalarValue]] = (idx < args.count && args[idx] != .omitted)
                ? valueToMatrix(evaluateOperand(args[idx], context: context)) : [[defaults[idx] ?? .blank]]
            maxRows = max(maxRows, mat.count); maxCols = max(maxCols, mat[0].count)
            matrices.append(mat)
        }
        if maxRows == 1 && maxCols == 1 {
            do throws(ExcelError) {
                return .scalar(try kernel(ScalarArgs(values: matrices.map { $0[0][0] }, uses1904: uses1904)))
            } catch { return .scalar(.error(error)) }
        }
        guard allowsArray(rows: maxRows, columns: maxCols) else { throw .num }
        var out: [[ScalarValue]] = []
        out.reserveCapacity(maxRows)
        var scratch = [ScalarValue](repeating: .blank, count: slotCount)
        for r in 0..<maxRows {
            var row: [ScalarValue] = []
            row.reserveCapacity(maxCols)
            for c in 0..<maxCols {
                var oob = false
                for idx in 0..<slotCount {
                    if let v = Self.broadcastElem(matrices[idx], r: r, c: c) { scratch[idx] = v } else { oob = true; break }
                }
                if oob {
                    row.append(.error(.na))
                } else {
                    do throws(ExcelError) {
                        row.append(try kernel(ScalarArgs(values: scratch, uses1904: uses1904)))
                    } catch { row.append(.error(error)) }
                }
            }
            out.append(row)
        }
        return .array(out)
    }

    mutating func liftUnaryNumber(
        _ args: [FormulaAST], context: EvaluationContext, kernel: (Double) throws(ExcelError) -> Double
    ) throws(ExcelError) -> FormulaValue {
        try liftArgs(args, arity: 1...1, context: context) { a throws(ExcelError) in
            let y = try kernel(try a.num(0))
            guard y.isFinite else { throw .num }
            return .number(y)
        }
    }

    mutating func liftBinaryNumber(
        _ args: [FormulaAST], minArgs: Int = 2, defaultSecond: Double = 0.0,
        context: EvaluationContext, kernel: (Double, Double) throws(ExcelError) -> Double
    ) throws(ExcelError) -> FormulaValue {
        let defs: [Int: ScalarValue] = [1: .number(defaultSecond)]
        return try liftArgs(args, arity: minArgs...2, defaults: defs, context: context) { a throws(ExcelError) in
            let y = try kernel(try a.num(0), try a.num(1))
            guard y.isFinite else { throw .num }
            return .number(y)
        }
    }

    mutating func liftUnaryString(
        _ args: [FormulaAST], context: EvaluationContext, kernel: (String) throws(ExcelError) -> ScalarValue
    ) throws(ExcelError) -> FormulaValue {
        try liftArgs(args, arity: 1...1, context: context) { a throws(ExcelError) in try kernel(try a.str(0)) }
    }

    // MARK: - LAMBDA, ISOMITTED, Higher-Order Array Functions and Bound Callables

    private mutating func evaluateHigherOrderFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) -> FormulaValue {
        switch name {
        case "LAMBDA":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            var paramNames: [String] = [], seen = Set<String>()
            for idx in 0..<(arguments.count - 1) {
                guard case .named(nil, let rawParam) = arguments[idx] else { return .scalar(.error(.value)) }
                let clean = ExcelNameNormalizer.normalizeIdentifier(rawParam).uppercased()
                guard !clean.isEmpty, seen.insert(clean).inserted else { return .scalar(.error(.value)) }
                paramNames.append(clean)
            }
            var closure = LambdaClosure(
                parameters: paramNames, body: arguments[arguments.count - 1],
                capturedSheetIndex: context.sheetIndex, capturedBindings: context.localBindings
            )
            closure.capturedOrigin = context.origin
            return .lambda(closure)
        case "ISOMITTED":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            if arguments[0] == .omitted { return .scalar(.boolean(true)) }
            if case .named(nil, let rawParam) = arguments[0] {
                let clean = ExcelNameNormalizer.normalizeIdentifier(rawParam).uppercased()
                if case .omitted? = context.localBindings[clean] { return .scalar(.boolean(true)) }
            }
            return .scalar(.boolean(false))
        case "MAP": return evalMapLambda(arguments: arguments, context: context)
        case "REDUCE", "SCAN": return evalReduceOrScanLambda(isReduce: name == "REDUCE", arguments: arguments, context: context)
        case "BYROW", "BYCOL": return evalByRowOrColLambda(byRow: name == "BYROW", arguments: arguments, context: context)
        case "MAKEARRAY": return evalMakeArrayLambda(arguments: arguments, context: context)
        default:
            return .scalar(.error(.name))
        }
    }

    private mutating func evalMapLambda(arguments: [FormulaAST], context: EvaluationContext) -> FormulaValue {
        guard arguments.count >= 2, let lambdaAST = arguments.last,
              case .lambda(let closure) = evaluateAST(lambdaAST, context: context),
              closure.parameters.count >= arguments.count - 1 else { return .scalar(.error(.value)) }
        var matrices: [[[ScalarValue]]] = []
        var maxRows = 1, maxCols = 1
        for idx in 0..<(arguments.count - 1) {
            let mat = valueToMatrix(evaluateAST(arguments[idx], context: context))
            matrices.append(mat); maxRows = max(maxRows, mat.count); maxCols = max(maxCols, mat[0].count)
        }
        return .array((0..<maxRows).map { r in
            (0..<maxCols).map { c in
                var callArgs: [FormulaValue] = []
                for mat in matrices {
                    guard let pick = Self.broadcastElem(mat, r: r, c: c) else { return .error(.value) }
                    callArgs.append(.scalar(pick))
                }
                return singleScalar(
                    from: invokeLambda(closure, arguments: callArgs, currentAddress: context.currentAddress), context: context
                )
            }
        })
    }

    private mutating func evalReduceOrScanLambda(
        isReduce: Bool, arguments: [FormulaAST], context: EvaluationContext
    ) -> FormulaValue {
        guard arguments.count == 3,
              case .lambda(let closure) = evaluateAST(arguments[2], context: context),
              closure.parameters.count >= 2 else { return .scalar(.error(.value)) }
        let rawInit = arguments[0] == .omitted ? FormulaValue.omitted : evaluateAST(arguments[0], context: context)
        let mat = valueToMatrix(evaluateAST(arguments[1], context: context))
        let omitInit: Bool
        var acc: FormulaValue
        if case .omitted = rawInit {
            omitInit = true
            acc = .scalar(mat[0][0])
        } else {
            omitInit = false
            acc = rawInit
        }
        if isReduce {
            var skipFirst = omitInit
            for row in mat {
                for cell in row {
                    if skipFirst { skipFirst = false; continue }
                    acc = invokeLambda(closure, arguments: [acc, .scalar(cell)], currentAddress: context.currentAddress)
                }
            }
            return acc
        }
        var skipFirst = omitInit
        return .array(mat.map { row in
            row.map { cell in
                if skipFirst {
                    skipFirst = false
                    return singleScalar(from: acc, context: context)
                }
                acc = invokeLambda(closure, arguments: [acc, .scalar(cell)], currentAddress: context.currentAddress)
                return singleScalar(from: acc, context: context)
            }
        })
    }

    private mutating func evalByRowOrColLambda(byRow: Bool, arguments: [FormulaAST], context: EvaluationContext) -> FormulaValue {
        guard arguments.count == 2,
              case .lambda(let closure) = evaluateAST(arguments[1], context: context),
              closure.parameters.count >= 1 else { return .scalar(.error(.value)) }
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        if byRow {
            return .array(mat.map { row in
                let res = valueToMatrix(invokeLambda(closure, arguments: [.array([row])], currentAddress: context.currentAddress))
                return [res.count > 1 || res[0].count > 1 ? .error(.calc) : res[0][0]]
            })
        }
        return .array([(0..<mat[0].count).map { c in
            let colVec = mat.map { [$0[c]] }
            let res = valueToMatrix(invokeLambda(closure, arguments: [.array(colVec)], currentAddress: context.currentAddress))
            return res.count > 1 || res[0].count > 1 ? .error(.calc) : res[0][0]
        }])
    }

    private mutating func evalMakeArrayLambda(arguments: [FormulaAST], context: EvaluationContext) -> FormulaValue {
        guard arguments.count == 3 else { return .scalar(.error(.value)) }
        let rows: Int, cols: Int
        do throws(ExcelError) {
            rows = try argInt(arguments, 0, context: context); cols = try argInt(arguments, 1, context: context)
        } catch { return .scalar(.error(error)) }
        guard allowsArray(rows: rows, columns: cols) else { return .scalar(.error(.num)) }
        guard rows >= 1, cols >= 1,
              case .lambda(let closure) = evaluateAST(arguments[2], context: context),
              closure.parameters.count >= 2 else { return .scalar(.error(.value)) }
        return .array((1...rows).map { r in
            (1...cols).map { c in
                let res = invokeLambda(
                    closure, arguments: [.scalar(.number(Double(r))), .scalar(.number(Double(c)))],
                    currentAddress: context.currentAddress
                )
                return singleScalar(from: res, context: context)
            }
        })
    }

    private mutating func evaluateBoundOrDefinedLambda(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) -> FormulaValue? {
        if let bound = context.localBindings[name],
           case .lambda(let closure) = bound {
            let evalArgs = arguments.map { $0 == .omitted ? FormulaValue.omitted : evaluateAST($0, context: context) }
            return invokeLambda(closure, arguments: evalArgs, currentAddress: context.currentAddress)
        }
        if let namedExpr = lookupDefinedNameFormula(name, scopedSheetIndex: context.sheetIndex) {
            let namedVal = evaluateFormulaString(
                namedExpr, context: EvaluationContext(sheetIndex: context.sheetIndex, currentAddress: context.currentAddress)
            )
            if case .lambda(let closure) = namedVal {
                let evalArgs = arguments.map { $0 == .omitted ? FormulaValue.omitted : evaluateAST($0, context: context) }
                return invokeLambda(closure, arguments: evalArgs, currentAddress: context.currentAddress)
            }
        }
        return nil
    }

    enum ExcludedRows {
        case none, filtered, hidden

        func inSheet(_ sheet: Worksheet) -> Set<Int> {
            switch self {
            case .none: return []
            case .filtered: return sheet.filteredRows.intersection(sheet.hiddenRows)
            case .hidden: return sheet.hiddenRows
            }
        }
    }

    // MARK: - Sparse Non-Empty Aggregate Collectors

    mutating func collectAggregateNumbers(
        arguments: [FormulaAST], context: EvaluationContext,
        includeLogicalAndTextInRefs: Bool = false, ignoreNestedSubtotal: Bool = false,
        excludedRows: ExcludedRows = .none, ignoreErrors: Bool = false, numericScalarsOnly: Bool = false
    ) -> Result<[Double], ExcelError> {
        var numbers: [Double] = []
        let uses1904 = workbook.uses1904DateSystem

        func appendRefScalar(_ s: ScalarValue) -> ExcelError? {
            switch s {
            case .error(let e): return ignoreErrors ? nil : e
            case .number(let n): numbers.append(n)
            case .date(let d): numbers.append(ExcelDateConverter.dateToSerial(d, uses1904: uses1904))
            case .boolean(let b) where includeLogicalAndTextInRefs: numbers.append(b ? 1.0 : 0.0)
            case .text where includeLogicalAndTextInRefs: numbers.append(0.0)
            default: break
            }
            return nil
        }

        for argAST in arguments {
            if argAST == .omitted { numbers.append(0.0); continue }
            switch evaluateAST(argAST, context: context) {
            case .omitted: numbers.append(0.0)
            case .lambda: if !ignoreErrors { return .failure(.calc) }
            case .scalar(let s):
                if numericScalarsOnly {
                    switch s {
                    case .number, .date, .error: break
                    default: return .failure(.value)
                    }
                }
                switch coerceToNumber(s) {
                case .success(let n): numbers.append(n)
                case .failure(let err): if !ignoreErrors { return .failure(err) }
                }
            case .array(let mat):
                for row in mat { for s in row { if let err = appendRefScalar(s) { return .failure(err) } } }
            case .reference(let ref):
                if numericScalarsOnly, ref.areas.count == 1, let area = ref.areas.first,
                   !area.is3D, area.rawRange.start == area.rawRange.end {
                    let scalar = readSingleCell(sheetIndex: area.startSheetIndex, address: area.rawRange.start)
                    switch scalar {
                    case .number, .date, .error: break
                    default: return .failure(.value)
                    }
                }
                if let err = collectNumbersFromReference(
                    ref, ignoreNestedSubtotal: ignoreNestedSubtotal,
                    excludedRows: excludedRows, ignoreErrors: ignoreErrors, appendRefScalar: appendRefScalar
                ) { return .failure(err) }
            }
        }
        return .success(numbers)
    }

    private mutating func collectNumbersFromReference(
        _ ref: EvaluatedReference, ignoreNestedSubtotal: Bool,
        excludedRows: ExcludedRows, ignoreErrors: Bool, appendRefScalar: (ScalarValue) -> ExcelError?
    ) -> ExcelError? {
        for area in ref.areas {
            for sIdx in area.sheetRange {
                guard sIdx >= 0 && sIdx < workbook.sheets.count else {
                    if !ignoreErrors { return .ref }
                    continue
                }
                let clamped = effectiveRange(for: area, onSheetAt: sIdx, clampToUsedBounds: true)
                ensureFormulasEvaluated(onSheetAt: sIdx, in: clamped)
                let sheetCells = workbook.sheets[sIdx].cells
                let hiddenSet = excludedRows.inSheet(workbook.sheets[sIdx])
                if !ignoreNestedSubtotal && clamped.cellCount > sheetCells.count * 2 {
                    var addrs = sheetCells.keys.filter {
                        clamped.contains($0) && !hiddenSet.contains($0.row)
                    }
                    addrs.sort()
                    for addr in addrs {
                        if let cell = sheetCells[addr], let err = appendRefScalar(ScalarValue(cell.value)) { return err }
                    }
                } else {
                    for r in clamped.start.row...clamped.end.row where !hiddenSet.contains(r) {
                        for c in clamped.start.column...clamped.end.column {
                            let addr = CellAddress(uncheckedRow: r, column: c)
                            if ignoreNestedSubtotal && cellHasSubtotalOrAggregate(sheetIndex: sIdx, address: addr) { continue }
                            if let cell = sheetCells[addr], let err = appendRefScalar(ScalarValue(cell.value)) { return err }
                        }
                    }
                }
            }
        }
        return nil
    }

    mutating func collectAllScalars(
        arguments: [FormulaAST], context: EvaluationContext,
        clampToUsedBounds: Bool = false, ignoreNestedSubtotal: Bool = false, excludedRows: ExcludedRows = .none
    ) -> [ScalarValue] {
        var out: [ScalarValue] = []
        for argAST in arguments {
            if argAST == .omitted { out.append(.blank); continue }
            switch evaluateAST(argAST, context: context) {
            case .omitted: out.append(.blank)
            case .lambda: out.append(.error(.calc))
            case .scalar(let s): out.append(s)
            case .array(let mat): for row in mat { out.append(contentsOf: row) }
            case .reference(let ref):
                collectScalarsFromReference(
                    ref, clampToUsedBounds: clampToUsedBounds,
                    ignoreNestedSubtotal: ignoreNestedSubtotal, excludedRows: excludedRows, into: &out
                )
            }
        }
        return out
    }

    private mutating func collectScalarsFromReference(
        _ ref: EvaluatedReference, clampToUsedBounds: Bool,
        ignoreNestedSubtotal: Bool, excludedRows: ExcludedRows, into out: inout [ScalarValue]
    ) {
        for area in ref.areas {
            for sIdx in area.sheetRange {
                guard sIdx >= 0 && sIdx < workbook.sheets.count else { out.append(.error(.ref)); continue }
                let clamped = effectiveRange(for: area, onSheetAt: sIdx, clampToUsedBounds: clampToUsedBounds)
                ensureFormulasEvaluated(onSheetAt: sIdx, in: clamped)
                let sheetCells = workbook.sheets[sIdx].cells
                let hiddenSet = excludedRows.inSheet(workbook.sheets[sIdx])
                let sparseFastPath = clampToUsedBounds && !ignoreNestedSubtotal
                    && clamped.cellCount > sheetCells.count * 2
                if sparseFastPath {
                    var addrs = sheetCells.keys.filter {
                        clamped.contains($0) && !hiddenSet.contains($0.row)
                    }
                    addrs.sort()
                    for addr in addrs { if let cell = sheetCells[addr] { out.append(ScalarValue(cell.value)) } }
                } else {
                    for r in clamped.start.row...clamped.end.row where !hiddenSet.contains(r) {
                        for c in clamped.start.column...clamped.end.column {
                            let addr = CellAddress(uncheckedRow: r, column: c)
                            if ignoreNestedSubtotal && cellHasSubtotalOrAggregate(sheetIndex: sIdx, address: addr) { continue }
                            out.append(sheetCells[addr].map { ScalarValue($0.value) } ?? .blank)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Logical Functions

    private mutating func evaluateLogicalFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "TRUE", "FALSE":
            try requireArgs(arguments, 0)
            return .scalar(.boolean(name == "TRUE"))
        case "NOT":
            return try liftArgs(arguments, arity: 1...1, context: context) { a throws(ExcelError) in
                .boolean(!(try a.bool(0)))
            }
        case "IF": return try evalLogicalIf(arguments: arguments, context: context)
        case "IFS": return try evalLogicalIfs(arguments: arguments, context: context)
        case "IFERROR", "IFNA":
            return try evalLogicalIfError(onlyNA: name == "IFNA", arguments: arguments, context: context)
        case "SWITCH": return try evalLogicalSwitch(arguments: arguments, context: context)
        case "AND", "OR", "XOR": return try evalLogicalAggregate(name: name, arguments: arguments, context: context)
        case "LET": return try evalLogicalLet(arguments: arguments, context: context)
        default: return nil
        }
    }

    private mutating func evalLogicalIf(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...3)
        let condMat = valueToMatrix(evaluateOperand(arguments[0], context: context))
        if condMat.count == 1 && condMat[0].count == 1 {
            switch coerceToBoolean(condMat[0][0]) {
            case .failure(let err): throw err
            case .success(true):
                return arguments[1] == .omitted ? .scalar(.number(0.0)) : evaluateAST(arguments[1], context: context)
            case .success(false):
                guard arguments.count == 3 else { return .scalar(.boolean(false)) }
                return arguments[2] == .omitted ? .scalar(.number(0.0)) : evaluateAST(arguments[2], context: context)
            }
        }
        var anyT = false, anyF = false
        let boolGrid = condMat.map { row in
            row.map { cell -> Result<Bool, ExcelError> in
                let b = coerceToBoolean(cell)
                if case .success(true) = b { anyT = true } else if case .success(false) = b { anyF = true }
                return b
            }
        }
        let tMat: [[ScalarValue]] = anyT
            ? (arguments[1] == .omitted ? [[.number(0.0)]] : valueToMatrix(evaluateAST(arguments[1], context: context))) : [[.blank]]
        let fMat: [[ScalarValue]] = if !anyF {
            [[.blank]]
        } else if arguments.count < 3 {
            [[.boolean(false)]]
        } else {
            arguments[2] == .omitted ? [[.number(0.0)]] : valueToMatrix(evaluateAST(arguments[2], context: context))
        }
        let rows = max(boolGrid.count, max(tMat.count, fMat.count))
        let cols = max(boolGrid[0].count, max(tMat[0].count, fMat[0].count))
        return .array((0..<rows).map { r in
            (0..<cols).map { c in
                guard let cRes = Self.broadcastElem(boolGrid, r: r, c: c),
                      let tv = Self.broadcastElem(tMat, r: r, c: c),
                      let fv = Self.broadcastElem(fMat, r: r, c: c) else { return .error(.na) }
                switch cRes {
                case .failure(let e): return .error(e)
                case .success(true): return tv
                case .success(false): return fv
                }
            }
        })
    }

    private mutating func evalLogicalIfs(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        guard arguments.count >= 2 && arguments.count % 2 == 0 else { throw .value }
        var pairs: [(cond: [[ScalarValue]], valAST: FormulaAST, valMat: [[ScalarValue]]?)] = []
        var maxRows = 1, maxCols = 1
        for idx in stride(from: 0, to: arguments.count, by: 2) {
            let cMat = valueToMatrix(evaluateOperand(arguments[idx], context: context))
            maxRows = max(maxRows, cMat.count); maxCols = max(maxCols, cMat[0].count)
            pairs.append((cMat, arguments[idx + 1], nil))
        }
        if maxRows == 1 && maxCols == 1 {
            for p in pairs {
                switch coerceToBoolean(p.cond[0][0]) {
                case .failure(let e): throw e
                case .success(true):
                    return p.valAST == .omitted ? .scalar(.number(0.0)) : evaluateAST(p.valAST, context: context)
                case .success(false): continue
                }
            }
            throw .na
        }
        for i in pairs.indices {
            let m = pairs[i].valAST == .omitted
                ? [[ScalarValue.number(0.0)]] : valueToMatrix(evaluateAST(pairs[i].valAST, context: context))
            maxRows = max(maxRows, m.count); maxCols = max(maxCols, m[0].count)
            pairs[i].valMat = m
        }
        return .array((0..<maxRows).map { r in
            (0..<maxCols).map { c in
                for p in pairs {
                    guard let cc = Self.broadcastElem(p.cond, r: r, c: c) else { return .error(.na) }
                    switch coerceToBoolean(cc) {
                    case .failure(let e): return .error(e)
                    case .success(true): return p.valMat.flatMap { Self.broadcastElem($0, r: r, c: c) } ?? .error(.na)
                    case .success(false): continue
                    }
                }
                return .error(.na)
            }
        })
    }

    private mutating func evalLogicalIfError(
        onlyNA: Bool, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2)
        let primary = evaluateOperand(arguments[0], context: context)
        let mat = valueToMatrix(primary)
        if mat.count == 1 && mat[0].count == 1 {
            if case .error(let e) = mat[0][0], !onlyNA || e == .na {
                return arguments[1] == .omitted ? .scalar(.number(0.0)) : evaluateAST(arguments[1], context: context)
            }
            return primary
        }
        let anyErr = mat.contains { row in row.contains { if case .error(let e) = $0 { return !onlyNA || e == .na }; return false } }
        guard anyErr else { return .array(mat) }
        let fb = arguments[1] == .omitted ? [[.number(0.0)]] : valueToMatrix(evaluateAST(arguments[1], context: context))
        return liftBinary(.array(mat), .array(fb)) { p, f in
            if case .error(let e) = p, !onlyNA || e == .na { return f }
            return p
        }
    }

    private mutating func evalLogicalSwitch(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        guard arguments.count >= 3 else { throw .value }
        let exprMat = valueToMatrix(evaluateOperand(arguments[0], context: context))
        let uses1904 = workbook.uses1904DateSystem
        let hasDefault = (arguments.count % 2 == 0), pairLimit = hasDefault ? (arguments.count - 1) : arguments.count
        if exprMat.count == 1 && exprMat[0].count == 1 {
            let target = exprMat[0][0]
            if case .error(let e) = target { throw e }
            for idx in stride(from: 1, to: pairLimit, by: 2) {
                let cand = argScalar(arguments, idx, context: context)
                if case .error(let e) = cand { throw e }
                if Self.excelScalarOrdering(target, cand, uses1904: uses1904) == .orderedSame {
                    let resAST = arguments[idx + 1]
                    return resAST == .omitted ? .scalar(.number(0.0)) : evaluateAST(resAST, context: context)
                }
            }
            if hasDefault, let defAST = arguments.last {
                return defAST == .omitted ? .scalar(.number(0.0)) : evaluateAST(defAST, context: context)
            }
            throw .na
        }
        var cases: [(m: [[ScalarValue]], v: [[ScalarValue]])] = []
        var maxRows = exprMat.count, maxCols = exprMat[0].count
        for idx in stride(from: 1, to: pairLimit, by: 2) {
            let mMat = valueToMatrix(evaluateOperand(arguments[idx], context: context))
            let vMat = arguments[idx + 1] == .omitted
                ? [[ScalarValue.number(0.0)]] : valueToMatrix(evaluateAST(arguments[idx + 1], context: context))
            maxRows = max(maxRows, max(mMat.count, vMat.count)); maxCols = max(maxCols, max(mMat[0].count, vMat[0].count))
            cases.append((mMat, vMat))
        }
        let lastAST = arguments[arguments.count - 1]
        let defMat: [[ScalarValue]]? = hasDefault
            ? (lastAST == .omitted ? [[.number(0.0)]] : valueToMatrix(evaluateAST(lastAST, context: context))) : nil
        if let dm = defMat { maxRows = max(maxRows, dm.count); maxCols = max(maxCols, dm[0].count) }
        return .array((0..<maxRows).map { r in
            (0..<maxCols).map { c in
                guard let target = Self.broadcastElem(exprMat, r: r, c: c) else { return .error(.na) }
                if case .error(let e) = target { return .error(e) }
                for cs in cases {
                    guard let cand = Self.broadcastElem(cs.m, r: r, c: c) else { return .error(.na) }
                    if case .error(let e) = cand { return .error(e) }
                    if Self.excelScalarOrdering(target, cand, uses1904: uses1904) == .orderedSame {
                        return Self.broadcastElem(cs.v, r: r, c: c) ?? .error(.na)
                    }
                }
                return defMat.flatMap { Self.broadcastElem($0, r: r, c: c) } ?? .error(.na)
            }
        })
    }

    private mutating func evalLogicalAggregate(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        guard !arguments.isEmpty else { throw .value }
        var bools: [Bool] = []
        let uses1904 = workbook.uses1904DateSystem
        for argAST in arguments {
            if argAST == .omitted { bools.append(false); continue }
            switch evaluateAST(argAST, context: context) {
            case .omitted: continue
            case .lambda: throw .calc
            case .scalar(let s) where s != .blank:
                switch coerceToBoolean(s) {
                case .success(let b): bools.append(b)
                case .failure(let e): throw e
                }
            case .scalar: continue
            default:
                for s in collectAllScalars(arguments: [argAST], context: context, clampToUsedBounds: true) {
                    switch s {
                    case .error(let e): throw e
                    case .boolean(let b): bools.append(b)
                    case .number(let n): bools.append(n != 0.0)
                    case .date(let d): bools.append(ExcelDateConverter.dateToSerial(d, uses1904: uses1904) != 0.0)
                    case .text, .blank: break
                    }
                }
            }
        }
        guard !bools.isEmpty else { throw .value }
        if name == "AND" { return .scalar(.boolean(bools.allSatisfy { $0 })) }
        if name == "OR" { return .scalar(.boolean(bools.contains(true))) }
        return .scalar(.boolean(bools.filter { $0 }.count % 2 == 1))
    }

    private mutating func evalLogicalLet(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        guard arguments.count >= 3 && arguments.count % 2 == 1 else { throw .value }
        var localCtx = context
        for idx in stride(from: 0, to: arguments.count - 1, by: 2) {
            guard case .named(nil, let rawName) = arguments[idx] else { throw .name }
            let cleanName = ExcelNameNormalizer.normalizeIdentifier(rawName).uppercased()
            localCtx.localBindings[cleanName] = evaluateAST(arguments[idx + 1], context: localCtx)
        }
        return evaluateAST(arguments[arguments.count - 1], context: localCtx)
    }

    // MARK: - Information Functions

    private static let unaryInfoNames: Set<String> = [
        "ISBLANK", "ISERR", "ISERROR", "ISNA", "ISLOGICAL", "ISNUMBER", "ISTEXT", "ISNONTEXT", "ERROR.TYPE"
    ]

    private static func applyUnaryInfoPredicate(name: String, scalar: ScalarValue) -> ScalarValue {
        switch name {
        case "ISBLANK": return .boolean(scalar == .blank)
        case "ISERR":
            if case .error(let e) = scalar { return .boolean(e != .na) }
            return .boolean(false)
        case "ISERROR":
            if case .error = scalar { return .boolean(true) }
            return .boolean(false)
        case "ISNA": return .boolean(scalar == .error(.na))
        case "ISLOGICAL":
            if case .boolean = scalar { return .boolean(true) }
            return .boolean(false)
        case "ISNUMBER":
            if case .number = scalar { return .boolean(true) }
            if case .date = scalar { return .boolean(true) }
            return .boolean(false)
        case "ISTEXT":
            if case .text = scalar { return .boolean(true) }
            return .boolean(false)
        case "ISNONTEXT":
            if case .text = scalar { return .boolean(false) }
            return .boolean(true)
        default:
            if case .error(let e) = scalar, let number = e.errorTypeNumber { return .number(Double(number)) }
            return .error(.na)
        }
    }

    private mutating func evaluateInformationFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        if Self.unaryInfoNames.contains(name) {
            try requireArgs(arguments, 1)
            return liftUnary(evaluateOperand(arguments[0], context: context)) { Self.applyUnaryInfoPredicate(name: name, scalar: $0) }
        }
        switch name {
        case "NA":
            try requireArgs(arguments, 0)
            return .scalar(.error(.na))
        case "ISREF":
            try requireArgs(arguments, 1)
            if case .reference(let ref) = evaluateAST(arguments[0], context: context), !ref.areas.isEmpty {
                return .scalar(.boolean(true))
            }
            return .scalar(.boolean(false))
        case "ISFORMULA", "FORMULATEXT", "TYPE":
            return try evalFormulaOrTypeInspection(name: name, arguments: arguments, context: context)
        case "ISEVEN", "ISODD":
            let wantEven = (name == "ISEVEN")
            return try liftArgs(arguments, arity: 1...1, context: context) { a throws(ExcelError) in
                if case .boolean = a.values[0] { throw .value }
                let x = try a.num(0)
                guard x.isFinite else { throw .num }
                let isEven = trunc(x).truncatingRemainder(dividingBy: 2.0) == 0.0
                return .boolean(wantEven ? isEven : !isEven)
            }
        case "N", "T":
            return try evalNOrTCoercion(name: name, arguments: arguments, context: context)
        case "SHEET", "SHEETS":
            return try evalSheetOrSheetsCount(name: name, arguments: arguments, context: context)
        case "CELL", "INFO":
            return try evalCellOrInfoMetadata(name: name, arguments: arguments, context: context)
        default:
            return nil
        }
    }

    private mutating func evalNOrTCoercion(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1)
        let s = argScalar(arguments, 0, context: context)
        if name == "T" {
            switch s {
            case .text(let str): return .scalar(.text(str))
            case .error(let e): throw e
            default: return .scalar(.text(""))
            }
        }
        switch s {
        case .number(let n): return .scalar(.number(n))
        case .date(let d): return .scalar(.number(ExcelDateConverter.dateToSerial(d, uses1904: workbook.uses1904DateSystem)))
        case .boolean(let b): return .scalar(.number(b ? 1.0 : 0.0))
        case .error(let e): throw e
        case .text, .blank: return .scalar(.number(0.0))
        }
    }

    private mutating func evalFormulaOrTypeInspection(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1)
        let val = evaluateAST(arguments[0], context: context)
        if name == "TYPE" {
            switch val {
            case .array(let mat):
                return .scalar(.number((mat.count > 1 || mat[0].count > 1) ? 64.0 : Self.excelTypeCode(for: mat[0][0])))
            case .reference(let ref):
                if ref.areas.count == 1, let area = ref.areas.first, !area.is3D {
                    let norm = area.rawRange.normalized
                    if norm.start != norm.end { return .scalar(.number(64.0)) }
                    let cell = readSingleCell(sheetIndex: area.startSheetIndex, address: norm.start)
                    return .scalar(.number(Self.excelTypeCode(for: cell)))
                }
                return .scalar(.number(16.0))
            case .scalar(let s): return .scalar(.number(Self.excelTypeCode(for: s)))
            case .omitted: return .scalar(.number(1.0))
            case .lambda: return .scalar(.number(128.0))
            }
        }
        if case .scalar(.error(let e)) = val { throw e }
        guard case .reference(let ref) = val, ref.areas.count == 1, let area = ref.areas.first, !area.is3D else { throw .value }
        let norm = effectiveRange(for: area, onSheetAt: area.startSheetIndex)
        let isText = (name == "FORMULATEXT"), sheetCells = workbook.sheets[area.startSheetIndex].cells
        func inspect(_ addr: CellAddress) -> ScalarValue {
            let f = sheetCells[addr]?.formula?.trimmingCharacters(in: .whitespaces) ?? ""
            return isText ? (f.isEmpty ? .error(.na) : .text("=" + f)) : .boolean(!f.isEmpty)
        }
        if norm.start == norm.end { return .scalar(inspect(norm.start)) }
        guard allowsArray(rows: norm.rowCount, columns: norm.columnCount) else { throw .num }
        return .array((norm.start.row...norm.end.row).map { r in
            (norm.start.column...norm.end.column).map { c in inspect(CellAddress(uncheckedRow: r, column: c)) }
        })
    }

    private mutating func evalSheetOrSheetsCount(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 0...1)
        if name == "SHEET" {
            if arguments.isEmpty || arguments[0] == .omitted {
                return .scalar(.number(Double(workbook.logicalTabNumber(forWorksheetIndex: context.sheetIndex))))
            }
            switch evaluateAST(arguments[0], context: context) {
            case .reference(let ref):
                guard let first = ref.areas.first else { throw .ref }
                return .scalar(.number(Double(workbook.logicalTabNumber(forWorksheetIndex: first.startSheetIndex))))
            case .scalar(.text(let sName)):
                guard let tabNum = workbook.logicalTabNumber(named: sName) else { throw .na }
                return .scalar(.number(Double(tabNum)))
            case .scalar(.error(let e)): throw e
            default: throw .na
            }
        }
        if arguments.isEmpty || arguments[0] == .omitted {
            return .scalar(.number(Double(workbook.interleavedLogicalTabNames.count)))
        }
        switch evaluateAST(arguments[0], context: context) {
        case .reference(let ref):
            var covered = Set<Int>()
            for area in ref.areas {
                let tStart = workbook.logicalTabNumber(forWorksheetIndex: area.startSheetIndex)
                let tEnd = workbook.logicalTabNumber(forWorksheetIndex: area.endSheetIndex)
                for tab in min(tStart, tEnd)...max(tStart, tEnd) { covered.insert(tab) }
            }
            return .scalar(.number(Double(covered.count)))
        case .scalar(.error(let e)): throw e
        default: throw .value
        }
    }

    private static func excelTypeCode(for scalar: ScalarValue) -> Double {
        switch scalar {
        case .number, .date, .blank: return 1.0
        case .text: return 2.0
        case .boolean: return 4.0
        case .error: return 16.0
        }
    }
}
