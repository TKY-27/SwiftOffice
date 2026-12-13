import Foundation

// MARK: - 240+ Built-in Excel & Modern Excel 365 Functions

extension FormulaEvaluationEngine {
    mutating func evaluateFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) -> FormulaValue {
        let normalized = ExcelNameNormalizer.normalizeFunctionName(name)
        if let res = evaluateHigherOrderOrBoundLambda(name: normalized, rawName: name, arguments: arguments, context: context) {
            return res
        }
        do throws(ExcelError) {
            if let res = try evaluateExtendedExcel365Function(name: normalized, arguments: arguments, context: context) { return res }
            if let res = try evaluateLogicalFunction(name: normalized, arguments: arguments, context: context) { return res }
            if let res = try evaluateInformationFunction(name: normalized, arguments: arguments, context: context) { return res }
            if let res = try evaluateMathTrigMatrixEngineeringFunction(name: normalized, arguments: arguments, context: context) { return res }
            if let res = try evaluateStatisticalFunction(name: normalized, arguments: arguments, context: context) { return res }
            if let res = try evaluateLookupReferenceFunction(name: normalized, arguments: arguments, context: context) { return res }
            if let res = try evaluateTextFunction(name: normalized, arguments: arguments, context: context) { return res }
            if let res = try evaluateDateTimeFunction(name: normalized, arguments: arguments, context: context) { return res }
            if let res = try evaluateFinancialFunction(name: normalized, arguments: arguments, context: context) { return res }
        } catch {
            return .scalar(.error(error))
        }
        return .scalar(.error(.name))
    }

    // MARK: - Typed Argument & N-Ary Dynamic-Array Broadcasting Combinators

    struct ScalarArgs {
        let values: [ScalarValue]
        let uses1904: Bool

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
            return try num(i)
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

    mutating func argNumber(_ args: [FormulaAST], _ idx: Int, default def: Double? = nil, context: EvaluationContext) throws(ExcelError) -> Double {
        if idx >= args.count || args[idx] == .omitted { return def ?? 0.0 }
        switch coerceToNumber(argScalar(args, idx, context: context)) {
        case .success(let n): return n
        case .failure(let e): throw e
        }
    }

    mutating func argInt(_ args: [FormulaAST], _ idx: Int, default def: Int? = nil, context: EvaluationContext) throws(ExcelError) -> Int {
        let d = try argNumber(args, idx, default: def.map(Double.init), context: context)
        guard d.isFinite, d >= Double(Int.min / 2) && d <= Double(Int.max / 2) else { throw .num }
        return Int(trunc(d))
    }

    mutating func argString(_ args: [FormulaAST], _ idx: Int, default def: String? = nil, context: EvaluationContext) throws(ExcelError) -> String {
        if idx >= args.count || args[idx] == .omitted { return def ?? "" }
        switch coerceToString(argScalar(args, idx, context: context)) {
        case .success(let s): return s
        case .failure(let e): throw e
        }
    }

    mutating func argBool(_ args: [FormulaAST], _ idx: Int, default def: Bool? = nil, context: EvaluationContext) throws(ExcelError) -> Bool {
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
        case .success(let n): return n
        case .failure(let e): throw e
        }
    }

    mutating func liftArgs(
        _ args: [FormulaAST],
        arity: ClosedRange<Int>,
        defaults: [Int: ScalarValue] = [:],
        context: EvaluationContext,
        kernel: (ScalarArgs) throws(ExcelError) -> ScalarValue
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(args, arity)
        let uses1904 = workbook.uses1904DateSystem
        let slotCount = arity.upperBound
        var matrices: [[[ScalarValue]]] = []
        matrices.reserveCapacity(slotCount)
        var maxRows = 1, maxCols = 1
        for idx in 0..<slotCount {
            let mat: [[ScalarValue]]
            if idx < args.count && args[idx] != .omitted {
                mat = valueToMatrix(evaluateAST(args[idx], context: context))
            } else {
                mat = [[defaults[idx] ?? .blank]]
            }
            maxRows = max(maxRows, mat.count)
            maxCols = max(maxCols, mat[0].count)
            matrices.append(mat)
        }
        if maxRows == 1 && maxCols == 1 {
            do throws(ExcelError) {
                return .scalar(try kernel(ScalarArgs(values: matrices.map { $0[0][0] }, uses1904: uses1904)))
            } catch {
                return .scalar(.error(error))
            }
        }
        var out: [[ScalarValue]] = []
        out.reserveCapacity(maxRows)
        var scratch = [ScalarValue](repeating: .blank, count: slotCount)
        for r in 0..<maxRows {
            var row: [ScalarValue] = []
            row.reserveCapacity(maxCols)
            for c in 0..<maxCols {
                var oob = false
                for idx in 0..<slotCount {
                    if let v = Self.broadcastElem(matrices[idx], r: r, c: c) {
                        scratch[idx] = v
                    } else {
                        oob = true; break
                    }
                }
                if oob {
                    row.append(.error(.na))
                } else {
                    do throws(ExcelError) {
                        row.append(try kernel(ScalarArgs(values: scratch, uses1904: uses1904)))
                    } catch {
                        row.append(.error(error))
                    }
                }
            }
            out.append(row)
        }
        return .array(out)
    }

    mutating func liftUnaryNumber(
        _ args: [FormulaAST],
        context: EvaluationContext,
        kernel: (Double) throws(ExcelError) -> Double
    ) throws(ExcelError) -> FormulaValue {
        try liftArgs(args, arity: 1...1, context: context) { a throws(ExcelError) in
            let y = try kernel(try a.num(0))
            guard y.isFinite else { throw .num }
            return .number(y)
        }
    }

    mutating func liftBinaryNumber(
        _ args: [FormulaAST],
        minArgs: Int = 2,
        defaultSecond: Double = 0.0,
        context: EvaluationContext,
        kernel: (Double, Double) throws(ExcelError) -> Double
    ) throws(ExcelError) -> FormulaValue {
        try liftArgs(args, arity: minArgs...2, defaults: [1: .number(defaultSecond)], context: context) { a throws(ExcelError) in
            let y = try kernel(try a.num(0), try a.num(1))
            guard y.isFinite else { throw .num }
            return .number(y)
        }
    }

    mutating func liftUnaryString(
        _ args: [FormulaAST],
        context: EvaluationContext,
        kernel: (String) throws(ExcelError) -> ScalarValue
    ) throws(ExcelError) -> FormulaValue {
        try liftArgs(args, arity: 1...1, context: context) { a throws(ExcelError) in
            try kernel(try a.str(0))
        }
    }

    // MARK: - 0. LAMBDA, ISOMITTED, Higher-Order Array Functions & Bound Callables

    private mutating func evaluateHigherOrderOrBoundLambda(
        name: String,
        rawName: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) -> FormulaValue? {
        switch name {
        case "LAMBDA":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            var paramNames: [String] = []
            var seen = Set<String>()
            for idx in 0..<(arguments.count - 1) {
                guard case .named(nil, let rawParam) = arguments[idx] else { return .scalar(.error(.value)) }
                let clean = ExcelNameNormalizer.normalizeIdentifier(rawParam).uppercased()
                guard !clean.isEmpty, seen.insert(clean).inserted else { return .scalar(.error(.value)) }
                paramNames.append(clean)
            }
            return .lambda(LambdaClosure(
                parameters: paramNames,
                body: arguments[arguments.count - 1],
                capturedSheetIndex: context.sheetIndex,
                capturedBindings: context.localBindings
            ))

        case "ISOMITTED":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            if arguments[0] == .omitted { return .scalar(.boolean(true)) }
            if case .named(nil, let rawParam) = arguments[0] {
                let clean = ExcelNameNormalizer.normalizeIdentifier(rawParam).uppercased()
                if case .omitted? = context.localBindings[clean] { return .scalar(.boolean(true)) }
            }
            return .scalar(.boolean(false))

        case "MAP":
            guard arguments.count >= 2, let lambdaAST = arguments.last,
                  case .lambda(let closure) = evaluateAST(lambdaAST, context: context),
                  closure.parameters.count >= arguments.count - 1 else { return .scalar(.error(.value)) }
            let inputCount = arguments.count - 1
            var matrices: [[[ScalarValue]]] = []
            var maxRows = 1, maxCols = 1
            for idx in 0..<inputCount {
                let mat = valueToMatrix(evaluateAST(arguments[idx], context: context))
                matrices.append(mat)
                maxRows = max(maxRows, mat.count)
                maxCols = max(maxCols, mat[0].count)
            }
            var out: [[ScalarValue]] = []
            out.reserveCapacity(maxRows)
            for r in 0..<maxRows {
                var row: [ScalarValue] = []
                row.reserveCapacity(maxCols)
                for c in 0..<maxCols {
                    var callArgs: [FormulaValue] = []
                    var oob = false
                    for mat in matrices {
                        if let pick = Self.broadcastElem(mat, r: r, c: c) {
                            callArgs.append(.scalar(pick))
                        } else {
                            oob = true; break
                        }
                    }
                    if oob {
                        row.append(.error(.value))
                    } else {
                        let invoked = invokeLambda(closure, arguments: callArgs, currentAddress: context.currentAddress)
                        row.append(singleScalar(from: invoked, context: context))
                    }
                }
                out.append(row)
            }
            return .array(out)

        case "REDUCE", "SCAN":
            guard arguments.count == 3,
                  case .lambda(let closure) = evaluateAST(arguments[2], context: context),
                  closure.parameters.count >= 2 else { return .scalar(.error(.value)) }
            var acc: FormulaValue = arguments[0] == .omitted ? .scalar(.blank) : evaluateAST(arguments[0], context: context)
            let mat = valueToMatrix(evaluateAST(arguments[1], context: context))
            if name == "REDUCE" {
                for row in mat {
                    for cell in row { acc = invokeLambda(closure, arguments: [acc, .scalar(cell)], currentAddress: context.currentAddress) }
                }
                return acc
            }
            return .array(mat.map { row in
                row.map { cell in
                    acc = invokeLambda(closure, arguments: [acc, .scalar(cell)], currentAddress: context.currentAddress)
                    return singleScalar(from: acc, context: context)
                }
            })

        case "BYROW", "BYCOL":
            guard arguments.count == 2,
                  case .lambda(let closure) = evaluateAST(arguments[1], context: context),
                  closure.parameters.count >= 1 else { return .scalar(.error(.value)) }
            let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
            if name == "BYROW" {
                return .array(mat.map { row in
                    let res = valueToMatrix(invokeLambda(closure, arguments: [.array([row])], currentAddress: context.currentAddress))
                    return [res.count > 1 || res[0].count > 1 ? .error(.calc) : res[0][0]]
                })
            }
            let cols = mat[0].count
            return .array([(0..<cols).map { c in
                let colVec = mat.map { [$0[c]] }
                let res = valueToMatrix(invokeLambda(closure, arguments: [.array(colVec)], currentAddress: context.currentAddress))
                return res.count > 1 || res[0].count > 1 ? .error(.calc) : res[0][0]
            }])

        case "MAKEARRAY":
            guard arguments.count == 3 else { return .scalar(.error(.value)) }
            let rows: Int, cols: Int
            do throws(ExcelError) {
                rows = try argInt(arguments, 0, context: context)
                cols = try argInt(arguments, 1, context: context)
            } catch { return .scalar(.error(error)) }
            guard rows >= 1, cols >= 1, rows * cols <= 1_000_000,
                  case .lambda(let closure) = evaluateAST(arguments[2], context: context),
                  closure.parameters.count >= 2 else { return .scalar(.error(.value)) }
            return .array((1...rows).map { r in
                (1...cols).map { c in
                    let res = invokeLambda(
                        closure,
                        arguments: [.scalar(.number(Double(r))), .scalar(.number(Double(c)))],
                        currentAddress: context.currentAddress
                    )
                    return singleScalar(from: res, context: context)
                }
            })

        default:
            break
        }

        let cleanIdent = ExcelNameNormalizer.normalizeIdentifier(rawName).uppercased()
        if let bound = context.localBindings[cleanIdent] ?? context.localBindings[name],
           case .lambda(let closure) = bound {
            let evalArgs = arguments.map { $0 == .omitted ? FormulaValue.omitted : evaluateAST($0, context: context) }
            return invokeLambda(closure, arguments: evalArgs, currentAddress: context.currentAddress)
        }
        if let namedExpr = lookupDefinedNameFormula(cleanIdent, scopedSheetIndex: context.sheetIndex) {
            let namedVal = evaluateFormulaString(
                namedExpr,
                context: EvaluationContext(sheetIndex: context.sheetIndex, currentAddress: context.currentAddress)
            )
            if case .lambda(let closure) = namedVal {
                let evalArgs = arguments.map { $0 == .omitted ? FormulaValue.omitted : evaluateAST($0, context: context) }
                return invokeLambda(closure, arguments: evalArgs, currentAddress: context.currentAddress)
            }
        }
        return nil
    }

    // MARK: - Sparse Non-Empty Aggregate Collectors

    mutating func collectAggregateNumbers(
        arguments: [FormulaAST],
        context: EvaluationContext,
        includeLogicalAndTextInRefs: Bool = false,
        ignoreNestedSubtotal: Bool = false,
        ignoreHiddenRows: Bool = false,
        ignoreErrors: Bool = false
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
            case .omitted:
                numbers.append(0.0)
            case .lambda:
                if !ignoreErrors { return .failure(.calc) }
            case .scalar(let s):
                switch coerceToNumber(s) {
                case .success(let n): numbers.append(n)
                case .failure(let err): if !ignoreErrors { return .failure(err) }
                }
            case .array(let mat):
                for row in mat {
                    for s in row {
                        if let err = appendRefScalar(s) { return .failure(err) }
                    }
                }
            case .reference(let ref):
                for area in ref.areas {
                    for sIdx in area.sheetRange {
                        guard sIdx >= 0 && sIdx < workbook.sheets.count else {
                            if !ignoreErrors { return .failure(.ref) }
                            continue
                        }
                        let clamped = effectiveRange(for: area, onSheet: sIdx, clampToUsedBounds: true)
                        ensureFormulasEvaluated(onSheet: sIdx, in: clamped)
                        let sheetCells = workbook.sheets[sIdx].cells
                        let hiddenSet = workbook.sheets[sIdx].hiddenRows
                        if !ignoreNestedSubtotal && clamped.rowCount * clamped.columnCount > sheetCells.count * 2 {
                            var addrs = sheetCells.keys.filter {
                                clamped.contains($0) && (!ignoreHiddenRows || !hiddenSet.contains($0.row))
                            }
                            addrs.sort()
                            for addr in addrs {
                                if let cell = sheetCells[addr], let err = appendRefScalar(ScalarValue(cell.value)) {
                                    return .failure(err)
                                }
                            }
                        } else {
                            for r in clamped.start.row...clamped.end.row where !(ignoreHiddenRows && hiddenSet.contains(r)) {
                                for c in clamped.start.column...clamped.end.column {
                                    let addr = CellAddress(uncheckedRow: r, column: c)
                                    if ignoreNestedSubtotal && cellHasSubtotalOrAggregate(sheetIndex: sIdx, address: addr) {
                                        continue
                                    }
                                    if let cell = sheetCells[addr], let err = appendRefScalar(ScalarValue(cell.value)) {
                                        return .failure(err)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return .success(numbers)
    }

    mutating func collectAllScalars(
        arguments: [FormulaAST],
        context: EvaluationContext,
        clampToUsedBounds: Bool = false,
        ignoreNestedSubtotal: Bool = false,
        ignoreHiddenRows: Bool = false
    ) -> [ScalarValue] {
        var out: [ScalarValue] = []
        for argAST in arguments {
            if argAST == .omitted { out.append(.blank); continue }
            switch evaluateAST(argAST, context: context) {
            case .omitted: out.append(.blank)
            case .lambda: out.append(.error(.calc))
            case .scalar(let s): out.append(s)
            case .array(let mat):
                for row in mat { out.append(contentsOf: row) }
            case .reference(let ref):
                for area in ref.areas {
                    for sIdx in area.sheetRange {
                        guard sIdx >= 0 && sIdx < workbook.sheets.count else { out.append(.error(.ref)); continue }
                        let clamped = effectiveRange(for: area, onSheet: sIdx, clampToUsedBounds: clampToUsedBounds)
                        ensureFormulasEvaluated(onSheet: sIdx, in: clamped)
                        let sheetCells = workbook.sheets[sIdx].cells
                        let hiddenSet = workbook.sheets[sIdx].hiddenRows
                        if clampToUsedBounds && !ignoreNestedSubtotal && clamped.rowCount * clamped.columnCount > sheetCells.count * 2 {
                            var addrs = sheetCells.keys.filter {
                                clamped.contains($0) && (!ignoreHiddenRows || !hiddenSet.contains($0.row))
                            }
                            addrs.sort()
                            for addr in addrs {
                                if let cell = sheetCells[addr] { out.append(ScalarValue(cell.value)) }
                            }
                        } else {
                            for r in clamped.start.row...clamped.end.row where !(ignoreHiddenRows && hiddenSet.contains(r)) {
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
        }
        return out
    }

    // MARK: - 1. Logical Functions

    private mutating func evaluateLogicalFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "TRUE", "FALSE":
            try requireArgs(arguments, 0)
            return .scalar(.boolean(name == "TRUE"))

        case "NOT":
            return try liftArgs(arguments, arity: 1...1, context: context) { a throws(ExcelError) in
                .boolean(!(try a.bool(0)))
            }

        case "IF":
            try requireArgs(arguments, 2...3)
            let condMat = valueToMatrix(evaluateAST(arguments[0], context: context))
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
            let tMat: [[ScalarValue]]
            if anyT {
                tMat = arguments[1] == .omitted ? [[.number(0.0)]] : valueToMatrix(evaluateAST(arguments[1], context: context))
            } else {
                tMat = [[.blank]]
            }
            let fMat: [[ScalarValue]]
            if !anyF {
                fMat = [[.blank]]
            } else if arguments.count < 3 {
                fMat = [[.boolean(false)]]
            } else {
                fMat = arguments[2] == .omitted ? [[.number(0.0)]] : valueToMatrix(evaluateAST(arguments[2], context: context))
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

        case "IFS":
            guard arguments.count >= 2 && arguments.count % 2 == 0 else { throw .value }
            var pairs: [(cond: [[ScalarValue]], valAST: FormulaAST, valMat: [[ScalarValue]]?)] = []
            var maxRows = 1, maxCols = 1
            for idx in stride(from: 0, to: arguments.count, by: 2) {
                let cMat = valueToMatrix(evaluateAST(arguments[idx], context: context))
                maxRows = max(maxRows, cMat.count); maxCols = max(maxCols, cMat[0].count)
                pairs.append((cMat, arguments[idx + 1], nil))
            }
            if maxRows == 1 && maxCols == 1 {
                for p in pairs {
                    switch coerceToBoolean(p.cond[0][0]) {
                    case .failure(let e): throw e
                    case .success(true): return p.valAST == .omitted ? .scalar(.number(0.0)) : evaluateAST(p.valAST, context: context)
                    case .success(false): continue
                    }
                }
                throw .na
            }
            for i in pairs.indices {
                let m = pairs[i].valAST == .omitted ? [[ScalarValue.number(0.0)]] : valueToMatrix(evaluateAST(pairs[i].valAST, context: context))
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

        case "IFERROR", "IFNA":
            try requireArgs(arguments, 2)
            let onlyNA = (name == "IFNA")
            let primary = evaluateAST(arguments[0], context: context)
            let mat = valueToMatrix(primary)
            if mat.count == 1 && mat[0].count == 1 {
                if case .error(let e) = mat[0][0], !onlyNA || e == .na {
                    return arguments[1] == .omitted ? .scalar(.number(0.0)) : evaluateAST(arguments[1], context: context)
                }
                return primary
            }
            let anyErr = mat.contains { $0.contains { if case .error(let e) = $0 { return !onlyNA || e == .na } else { return false } } }
            guard anyErr else { return .array(mat) }
            let fb = arguments[1] == .omitted ? [[.number(0.0)]] : valueToMatrix(evaluateAST(arguments[1], context: context))
            return liftBinary(.array(mat), .array(fb)) { p, f in
                if case .error(let e) = p, !onlyNA || e == .na { return f }
                return p
            }

        case "SWITCH":
            guard arguments.count >= 3 else { throw .value }
            let exprMat = valueToMatrix(evaluateAST(arguments[0], context: context))
            let uses1904 = workbook.uses1904DateSystem
            let hasDefault = (arguments.count % 2 == 0)
            let pairLimit = hasDefault ? (arguments.count - 1) : arguments.count
            if exprMat.count == 1 && exprMat[0].count == 1 {
                let target = exprMat[0][0]
                if case .error(let e) = target { throw e }
                for idx in stride(from: 1, to: pairLimit, by: 2) {
                    let cand = argScalar(arguments, idx, context: context)
                    if case .error(let e) = cand { throw e }
                    if Self.excelScalarOrdering(target, cand, uses1904: uses1904) == .orderedSame {
                        return arguments[idx + 1] == .omitted ? .scalar(.number(0.0)) : evaluateAST(arguments[idx + 1], context: context)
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
                let mMat = valueToMatrix(evaluateAST(arguments[idx], context: context))
                let vMat = arguments[idx + 1] == .omitted
                    ? [[ScalarValue.number(0.0)]]
                    : valueToMatrix(evaluateAST(arguments[idx + 1], context: context))
                maxRows = max(maxRows, max(mMat.count, vMat.count))
                maxCols = max(maxCols, max(mMat[0].count, vMat[0].count))
                cases.append((mMat, vMat))
            }
            let lastAST = arguments[arguments.count - 1]
            let defMat: [[ScalarValue]]? = hasDefault
                ? (lastAST == .omitted ? [[.number(0.0)]] : valueToMatrix(evaluateAST(lastAST, context: context)))
                : nil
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

        case "AND", "OR", "XOR":
            guard !arguments.isEmpty else { throw .value }
            var bools: [Bool] = []
            let uses1904 = workbook.uses1904DateSystem
            for argAST in arguments where argAST != .omitted {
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

        case "LET":
            guard arguments.count >= 3 && arguments.count % 2 == 1 else { throw .value }
            var localCtx = context
            for idx in stride(from: 0, to: arguments.count - 1, by: 2) {
                guard case .named(nil, let rawName) = arguments[idx] else { throw .name }
                let cleanName = ExcelNameNormalizer.normalizeIdentifier(rawName).uppercased()
                localCtx.localBindings[cleanName] = evaluateAST(arguments[idx + 1], context: localCtx)
            }
            return evaluateAST(arguments[arguments.count - 1], context: localCtx)

        default:
            return nil
        }
    }

    // MARK: - 2. Information Functions

    private mutating func evaluateInformationFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        let unaryPred: ((ScalarValue) -> ScalarValue)? = switch name {
        case "ISBLANK": { .boolean($0 == .blank) }
        case "ISERR": { if case .error(let e) = $0 { return .boolean(e != .na) } else { return .boolean(false) } }
        case "ISERROR": { if case .error = $0 { return .boolean(true) } else { return .boolean(false) } }
        case "ISNA": { .boolean($0 == .error(.na)) }
        case "ISLOGICAL": { if case .boolean = $0 { return .boolean(true) } else { return .boolean(false) } }
        case "ISNUMBER": {
            switch $0 {
            case .number, .date: return .boolean(true)
            default: return .boolean(false)
            }
        }
        case "ISTEXT": { if case .text = $0 { return .boolean(true) } else { return .boolean(false) } }
        case "ISNONTEXT": { if case .text = $0 { return .boolean(false) } else { return .boolean(true) } }
        case "ERROR.TYPE": { if case .error(let e) = $0 { return .number(Double(e.errorTypeNumber)) } else { return .error(.na) } }
        default: nil
        }
        if let pred = unaryPred {
            try requireArgs(arguments, 1)
            return liftUnary(evaluateAST(arguments[0], context: context), transform: pred)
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

        case "ISFORMULA", "FORMULATEXT":
            try requireArgs(arguments, 1)
            let val = evaluateAST(arguments[0], context: context)
            if case .scalar(.error(let e)) = val { throw e }
            guard case .reference(let ref) = val, ref.areas.count == 1, let area = ref.areas.first, !area.is3D else { throw .value }
            let norm = effectiveRange(for: area, onSheet: area.startSheetIndex)
            let isText = (name == "FORMULATEXT")
            let sheetCells = workbook.sheets[area.startSheetIndex].cells
            func inspect(_ addr: CellAddress) -> ScalarValue {
                let f = sheetCells[addr]?.formula?.trimmingCharacters(in: .whitespaces) ?? ""
                return isText ? (f.isEmpty ? .error(.na) : .text("=" + f)) : .boolean(!f.isEmpty)
            }
            if norm.start == norm.end { return .scalar(inspect(norm.start)) }
            return .array((norm.start.row...norm.end.row).map { r in
                (norm.start.column...norm.end.column).map { c in inspect(CellAddress(uncheckedRow: r, column: c)) }
            })

        case "ISEVEN", "ISODD":
            let wantEven = (name == "ISEVEN")
            return try liftArgs(arguments, arity: 1...1, context: context) { a throws(ExcelError) in
                if case .boolean = a.values[0] { throw .value }
                let isEven = (Int64(trunc(try a.num(0))) % 2 == 0)
                return .boolean(wantEven ? isEven : !isEven)
            }

        case "TYPE":
            try requireArgs(arguments, 1)
            switch evaluateAST(arguments[0], context: context) {
            case .array(let mat):
                return .scalar(.number((mat.count > 1 || mat[0].count > 1) ? 64.0 : Self.excelTypeCode(for: mat[0][0])))
            case .reference(let ref):
                if ref.areas.count == 1, let area = ref.areas.first, !area.is3D {
                    let norm = area.rawRange.normalized
                    if norm.start != norm.end { return .scalar(.number(64.0)) }
                    return .scalar(.number(Self.excelTypeCode(for: readSingleCell(sheetIndex: area.startSheetIndex, address: norm.start))))
                }
                return .scalar(.number(16.0))
            case .scalar(let s): return .scalar(.number(Self.excelTypeCode(for: s)))
            case .omitted: return .scalar(.number(1.0))
            case .lambda: return .scalar(.number(128.0))
            }

        case "N":
            try requireArgs(arguments, 1)
            switch argScalar(arguments, 0, context: context) {
            case .number(let n): return .scalar(.number(n))
            case .date(let d): return .scalar(.number(ExcelDateConverter.dateToSerial(d, uses1904: workbook.uses1904DateSystem)))
            case .boolean(let b): return .scalar(.number(b ? 1.0 : 0.0))
            case .error(let e): throw e
            case .text, .blank: return .scalar(.number(0.0))
            }

        case "T":
            try requireArgs(arguments, 1)
            switch argScalar(arguments, 0, context: context) {
            case .text(let str): return .scalar(.text(str))
            case .error(let e): throw e
            default: return .scalar(.text(""))
            }

        case "SHEET":
            try requireArgs(arguments, 0...1)
            if arguments.isEmpty || arguments[0] == .omitted { return .scalar(.number(Double(context.sheetIndex + 1))) }
            switch evaluateAST(arguments[0], context: context) {
            case .reference(let ref):
                guard let first = ref.areas.first else { throw .ref }
                return .scalar(.number(Double(first.startSheetIndex + 1)))
            case .scalar(.text(let sName)):
                guard let idx = findSheetIndex(named: sName) else { throw .na }
                return .scalar(.number(Double(idx + 1)))
            case .scalar(.error(let e)): throw e
            default: throw .na
            }

        case "SHEETS":
            try requireArgs(arguments, 0...1)
            if arguments.isEmpty || arguments[0] == .omitted { return .scalar(.number(Double(workbook.sheets.count))) }
            switch evaluateAST(arguments[0], context: context) {
            case .reference(let ref):
                var covered = Set<Int>()
                for area in ref.areas { for s in area.sheetRange { covered.insert(s) } }
                return .scalar(.number(Double(covered.count)))
            case .scalar(.error(let e)): throw e
            default: throw .value
            }

        default:
            return nil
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

    // MARK: - 3. Math, Trig, Matrix, Base, Bitwise & Engineering Functions

    mutating func evaluateMathTrigMatrixEngineeringFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        let unaryKernel: ((Double) throws(ExcelError) -> Double)? = switch name {
        case "ABS": { abs($0) }
        case "SIGN": { $0 > 0 ? 1.0 : ($0 < 0 ? -1.0 : 0.0) }
        case "INT": { floor($0) }
        case "SQRT": { x throws(ExcelError) in guard x >= 0 else { throw .num }; return sqrt(x) }
        case "EXP": { exp($0) }
        case "LN": { x throws(ExcelError) in guard x > 0 else { throw .num }; return Foundation.log(x) }
        case "LOG10": { x throws(ExcelError) in guard x > 0 else { throw .num }; return Foundation.log10(x) }
        case "SIN": { sin($0) }
        case "COS": { cos($0) }
        case "TAN": { tan($0) }
        case "COT": { x throws(ExcelError) in let t = tan(x); guard t != 0 else { throw .div0 }; return 1.0 / t }
        case "CSC": { x throws(ExcelError) in let s = sin(x); guard s != 0 else { throw .div0 }; return 1.0 / s }
        case "SEC": { x throws(ExcelError) in let c = cos(x); guard c != 0 else { throw .div0 }; return 1.0 / c }
        case "ASIN": { x throws(ExcelError) in guard abs(x) <= 1.0 else { throw .num }; return asin(x) }
        case "ACOS": { x throws(ExcelError) in guard abs(x) <= 1.0 else { throw .num }; return acos(x) }
        case "ATAN": { atan($0) }
        case "ACOT": { (.pi / 2.0) - atan($0) }
        case "SINH": { sinh($0) }
        case "COSH": { cosh($0) }
        case "TANH": { tanh($0) }
        case "COTH": { x throws(ExcelError) in guard x != 0 else { throw .div0 }; return 1.0 / tanh(x) }
        case "CSCH": { x throws(ExcelError) in guard x != 0 else { throw .div0 }; return 1.0 / sinh(x) }
        case "SECH": { 1.0 / cosh($0) }
        case "ASINH": { asinh($0) }
        case "ACOSH": { x throws(ExcelError) in guard x >= 1.0 else { throw .num }; return acosh(x) }
        case "ATANH": { x throws(ExcelError) in guard x > -1.0 && x < 1.0 else { throw .num }; return atanh(x) }
        case "ACOTH": { x throws(ExcelError) in guard abs(x) > 1.0 else { throw .num }; return 0.5 * Foundation.log((x + 1.0) / (x - 1.0)) }
        case "RADIANS": { $0 * .pi / 180.0 }
        case "DEGREES": { $0 * 180.0 / .pi }
        case "EVEN": { x in
            if x == 0.0 { return 0.0 }
            let up = ceil(abs(x) - 1e-14)
            return (x < 0 ? -1.0 : 1.0) * (Int64(up) % 2 == 0 ? up : up + 1.0)
        }
        case "ODD": { x in
            if x == 0.0 { return 1.0 }
            let up = ceil(abs(x) - 1e-14)
            return (x < 0 ? -1.0 : 1.0) * (Int64(up) % 2 == 1 ? up : up + 1.0)
        }
        case "FACT": { x throws(ExcelError) in
            guard x >= 0 else { throw .num }
            let n = Int(trunc(x))
            guard n <= 170 else { throw .num }
            return n <= 1 ? 1.0 : (2...n).reduce(1.0) { $0 * Double($1) }
        }
        case "FACTDOUBLE": { x throws(ExcelError) in
            guard x >= -1 else { throw .num }
            let n = Int(trunc(x))
            guard n <= 300 else { throw .num }
            if n <= 1 { return 1.0 }
            var prod = 1.0
            for k in stride(from: n, through: 2, by: -2) {
                prod *= Double(k)
                guard prod.isFinite else { throw .num }
            }
            return prod
        }
        default: nil
        }
        if let kernel = unaryKernel {
            return try liftUnaryNumber(arguments, context: context, kernel: kernel)
        }

        switch name {
        case "PI":
            try requireArgs(arguments, 0)
            return .scalar(.number(Double.pi))

        case "RAND":
            try requireArgs(arguments, 0)
            return .scalar(.number(Double.random(in: 0.0..<1.0)))

        case "RANDBETWEEN":
            return try liftBinaryNumber(arguments, context: context) { loRaw, hiRaw throws(ExcelError) in
                let lo = Int64(ceil(loRaw)), hi = Int64(floor(hiRaw))
                guard lo <= hi else { throw .num }
                return Double(Int64.random(in: lo...hi))
            }

        case "RANDARRAY":
            try requireArgs(arguments, 0...5)
            let rows = try argInt(arguments, 0, default: 1, context: context)
            let cols = try argInt(arguments, 1, default: 1, context: context)
            let lo = try argNumber(arguments, 2, default: 0.0, context: context)
            let hi = try argNumber(arguments, 3, default: 1.0, context: context)
            let whole = try argBool(arguments, 4, default: false, context: context)
            guard rows >= 1, cols >= 1, rows * cols <= 1_000_000, lo <= hi else { throw .value }
            if whole {
                let ilo = Int64(ceil(lo)), ihi = Int64(floor(hi))
                guard ilo <= ihi else { throw .value }
                return .array((0..<rows).map { _ in (0..<cols).map { _ in .number(Double(Int64.random(in: ilo...ihi))) } })
            }
            return .array((0..<rows).map { _ in (0..<cols).map { _ in .number(lo == hi ? lo : Double.random(in: lo..<hi)) } })

        case "SUM", "PRODUCT", "SUMSQ":
            guard !arguments.isEmpty else { throw .value }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let err): throw err
            case .success(let nums):
                let res: Double = switch name {
                case "SUM": nums.reduce(0.0, +)
                case "PRODUCT": nums.isEmpty ? 0.0 : nums.reduce(1.0, *)
                default: nums.reduce(0.0) { $0 + $1 * $1 }
                }
                return .scalar(res.isFinite ? .number(res) : .error(.num))
            }

        case "SUMX2MY2", "SUMX2PY2", "SUMXMY2":
            try requireArgs(arguments, 2)
            let pairs = try extractPairedMatrixNumbers(arguments[0], arguments[1], requireSameShape: true, context: context)
            let total = pairs.reduce(0.0) { acc, p in
                switch name {
                case "SUMX2MY2": return acc + (p.0 * p.0 - p.1 * p.1)
                case "SUMX2PY2": return acc + (p.0 * p.0 + p.1 * p.1)
                default: let d = p.0 - p.1; return acc + d * d
                }
            }
            return .scalar(total.isFinite ? .number(total) : .error(.num))

        case "SUMIF":
            try requireArgs(arguments, 2...3)
            return try evalSumIfOrAverageIf(arguments: arguments, context: context, isAverage: false)

        case "SUMIFS":
            guard arguments.count >= 3 && arguments.count % 2 == 1 else { throw .value }
            return try evalMultiCriteriaAggregate(arguments: arguments, context: context, mode: .sum)

        case "SUMPRODUCT":
            guard !arguments.isEmpty else { throw .value }
            let matrices = arguments.map { valueToMatrix(evaluateAST($0, context: context)) }
            let rows = matrices[0].count, cols = matrices[0][0].count
            for mat in matrices where mat.count != rows || mat[0].count != cols { throw .value }
            let uses1904 = workbook.uses1904DateSystem
            var total = 0.0
            for r in 0..<rows {
                for c in 0..<cols {
                    var prod = 1.0
                    for mat in matrices {
                        switch mat[r][c] {
                        case .error(let e): throw e
                        case .number(let n): prod *= n
                        case .date(let d): prod *= ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
                        default: prod = 0.0
                        }
                    }
                    total += prod
                }
            }
            return .scalar(total.isFinite ? .number(total) : .error(.num))

        case "LOG":
            return try liftBinaryNumber(arguments, minArgs: 1, defaultSecond: 10.0, context: context) { num, base throws(ExcelError) in
                guard num > 0 && base > 0 && base != 1.0 else { throw .num }
                return Foundation.log(num) / Foundation.log(base)
            }

        case "ATAN2":
            return try liftBinaryNumber(arguments, context: context) { x, y throws(ExcelError) in
                guard x != 0.0 || y != 0.0 else { throw .div0 }
                return atan2(y, x)
            }

        case "ROUND", "ROUNDUP", "ROUNDDOWN", "TRUNC":
            return try liftBinaryNumber(arguments, minArgs: name == "TRUNC" ? 1 : 2, defaultSecond: 0.0, context: context) { x, dRaw in
                let d = Int(trunc(dRaw))
                if name == "ROUND" { return ExcelMathHelpers.roundHalfAwayFromZero(x, digits: d) }
                if name == "ROUNDUP" { return ExcelMathHelpers.roundAwayFromZero(x, digits: d) }
                return ExcelMathHelpers.roundTowardZero(x, digits: d)
            }

        case "MROUND":
            return try liftBinaryNumber(arguments, context: context) { x, mult throws(ExcelError) in
                if mult == 0.0 || x == 0.0 { return 0.0 }
                if (x > 0 && mult < 0) || (x < 0 && mult > 0) { throw .num }
                return ExcelMathHelpers.roundHalfAwayFromZero(x / mult, digits: 0) * mult
            }

        case "CEILING", "FLOOR":
            let isFloor = (name == "FLOOR")
            return try liftBinaryNumber(arguments, context: context) { x, sig throws(ExcelError) in
                if x == 0.0 { return 0.0 }
                if sig == 0.0 { if isFloor { throw .div0 } else { return 0.0 } }
                if x > 0 && sig < 0 { throw .num }
                let towardZero = isFloor ? !(x < 0 && sig > 0) : (x < 0 && sig > 0)
                return SpreadsheetFormat.roundDecimal(x / sig, digits: 0, mode: towardZero ? .towardZero : .awayFromZero) * sig
            }

        case "CEILING.MATH", "CEILING.PRECISE", "ISO.CEILING", "FLOOR.MATH", "FLOOR.PRECISE":
            let isPrecise = name.hasSuffix(".PRECISE") || name == "ISO.CEILING"
            let isFloor = name.hasPrefix("FLOOR")
            return try liftArgs(
                arguments, arity: 1...(isPrecise ? 2 : 3),
                defaults: [1: .number(1.0), 2: .number(0.0)], context: context
            ) { a throws(ExcelError) in
                let x = try a.num(0)
                let sig = abs(try a.num(1))
                if x == 0.0 || sig == 0.0 { return .number(0.0) }
                if isPrecise {
                    return .number((isFloor ? floor(x / sig + 1e-14) : ceil(x / sig - 1e-14)) * sig)
                }
                let mode = isPrecise ? 0.0 : try a.num(2)
                let away: Bool = !isFloor ? (x > 0 || mode != 0.0) : (x < 0 && mode == 0.0)
                return .number(SpreadsheetFormat.roundDecimal(x / sig, digits: 0, mode: away ? .awayFromZero : .towardZero) * sig)
            }

        case "MOD":
            return try liftBinaryNumber(arguments, context: context) { n, d throws(ExcelError) in
                guard d != 0.0 else { throw .div0 }
                return n - d * floor(n / d)
            }

        case "QUOTIENT":
            return try liftBinaryNumber(arguments, context: context) { n, d throws(ExcelError) in
                guard d != 0.0 else { throw .div0 }
                return trunc(n / d)
            }

        case "POWER":
            return try liftBinaryNumber(arguments, context: context) { base, exp throws(ExcelError) in
                if base == 0.0 && exp == 0.0 { throw .num }
                if base == 0.0 && exp < 0.0 { throw .div0 }
                if base < 0.0 && floor(exp) != exp { throw .num }
                return pow(base, exp)
            }

        case "COMBIN", "COMBINA":
            let withRep = (name == "COMBINA")
            return try liftBinaryNumber(arguments, context: context) { nRaw, kRaw throws(ExcelError) in
                guard nRaw >= 0 && kRaw >= 0 else { throw .num }
                let n0 = Int(trunc(nRaw)), k = Int(trunc(kRaw))
                if withRep && n0 == 0 && k == 0 { return 1.0 }
                let n = withRep ? (n0 + k - 1) : n0
                guard !withRep || n0 >= 1, k <= n else { throw .num }
                let effK = min(k, n - k)
                if effK == 0 { return 1.0 }
                var res = 1.0
                for i in 1...effK {
                    res = res * Double(n - effK + i) / Double(i)
                    guard res.isFinite else { throw .num }
                }
                return res.rounded()
            }

        case "GCD", "LCM":
            guard !arguments.isEmpty else { throw .value }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let e): throw e
            case .success(let nums):
                if nums.isEmpty { return .scalar(.number(0.0)) }
                if name == "GCD" {
                    var g: Int64 = 0
                    for d in nums {
                        guard d >= 0 && d <= Double(Int64.max / 2) else { throw .num }
                        g = Self.gcd64(g, Int64(trunc(d)))
                    }
                    return .scalar(.number(Double(g)))
                }
                var l = 1.0
                for d in nums {
                    guard d >= 0 && d <= Double(Int64.max / 2) else { throw .num }
                    let v = Int64(trunc(d))
                    if v == 0 { return .scalar(.number(0.0)) }
                    l = (l / Double(Self.gcd64(Int64(l), v))) * Double(v)
                    guard l.isFinite && l <= 9.007199254740992e15 else { throw .num }
                }
                return .scalar(.number(l))
            }

        case "SUBTOTAL":
            guard arguments.count >= 2 else { throw .value }
            let code = try argInt(arguments, 0, context: context)
            guard (1...11).contains(code) || (101...111).contains(code) else { throw .value }
            return computeSubtotalOrAggregate(
                functionCode: code > 100 ? code - 100 : code, dataArgs: Array(arguments.dropFirst()), kParam: nil,
                context: context, ignoreNestedSubtotal: true, ignoreHiddenRows: code > 100, ignoreErrors: false
            )

        case "AGGREGATE":
            guard arguments.count >= 3 else { throw .value }
            let fn = try argInt(arguments, 0, context: context)
            let opt = try argInt(arguments, 1, context: context)
            guard (1...19).contains(fn), (0...7).contains(opt) else { throw .value }
            let kVal: Double? = fn >= 14 ? (try requireArgs(arguments, 4), try argNumber(arguments, 3, context: context)).1 : nil
            return computeSubtotalOrAggregate(
                functionCode: fn, dataArgs: fn >= 14 ? [arguments[2]] : Array(arguments.dropFirst(2)), kParam: kVal,
                context: context, ignoreNestedSubtotal: opt <= 3,
                ignoreHiddenRows: opt % 2 == 1, ignoreErrors: (opt & 2) != 0
            )

        case "SEQUENCE":
            try requireArgs(arguments, 1...4)
            let rows = try argInt(arguments, 0, default: 1, context: context)
            let cols = try argInt(arguments, 1, default: 1, context: context)
            var cur = try argNumber(arguments, 2, default: 1.0, context: context)
            let step = try argNumber(arguments, 3, default: 1.0, context: context)
            guard rows >= 1 && cols >= 1 && rows <= CellAddress.maxRow && cols <= CellAddress.maxColumn else { throw .value }
            return .array((0..<rows).map { _ in (0..<cols).map { _ in defer { cur += step }; return .number(cur) } })

        case "MUNIT":
            try requireArgs(arguments, 1)
            let n = try argInt(arguments, 0, context: context)
            guard n >= 1 && n <= 2048 else { throw .value }
            return .array((0..<n).map { r in (0..<n).map { c in .number(r == c ? 1.0 : 0.0) } })

        case "MMULT":
            try requireArgs(arguments, 2)
            let a = try extractNumericMatrix(arguments[0], context: context)
            let b = try extractNumericMatrix(arguments[1], context: context)
            let m = a.count, n = a[0].count, p = b[0].count
            guard b.count == n else { throw .value }
            return .array((0..<m).map { i in
                (0..<p).map { j in
                    let s = (0..<n).reduce(0.0) { $0 + a[i][$1] * b[$1][j] }
                    return s.isFinite ? .number(s) : .error(.num)
                }
            })

        case "MDETERM":
            try requireArgs(arguments, 1)
            let mat = try extractNumericMatrix(arguments[0], context: context)
            guard mat.count == mat[0].count else { throw .value }
            return .scalar(.number(try Self.matrixDeterminant(mat)))

        case "MINVERSE":
            try requireArgs(arguments, 1)
            let mat = try extractNumericMatrix(arguments[0], context: context)
            guard mat.count == mat[0].count else { throw .value }
            return .array((try Self.matrixInverse(mat)).map { $0.map(ScalarValue.number) })

        case "ROMAN":
            return try liftArgs(arguments, arity: 1...2, defaults: [1: .number(0)], context: context) { a throws(ExcelError) in
                let num = try a.int(0)
                guard num >= 0 && num <= 3999 else { throw .value }
                if num == 0 { return .text("") }
                let form: Int = if case .boolean(let b) = a.values[1] { b ? 0 : 4 } else { try a.int(1) }
                guard (0...4).contains(form) else { throw .value }
                return .text(Self.formatRoman(num, form: form))
            }

        case "ARABIC":
            return try liftUnaryString(arguments, context: context) { raw throws(ExcelError) in
                let s = raw.trimmingCharacters(in: .whitespaces).uppercased()
                guard s.count <= 255 else { throw .value }
                if s.isEmpty { return .number(0.0) }
                let neg = s.hasPrefix("-")
                let body = neg ? String(s.dropFirst()).trimmingCharacters(in: .whitespaces) : s
                guard !body.isEmpty, let val = Self.parseRoman(body) else { throw .value }
                return .number(Double(neg ? -val : val))
            }

        case "BASE":
            return try liftArgs(arguments, arity: 2...3, defaults: [2: .number(0)], context: context) { a throws(ExcelError) in
                let nRaw = try a.num(0), radix = try a.int(1), minLen = try a.int(2)
                guard nRaw >= 0 && nRaw < 9.007199254740992e15, (2...36).contains(radix), (0...255).contains(minLen) else {
                    throw .num
                }
                let raw = String(UInt64(trunc(nRaw)), radix: radix, uppercase: true)
                return .text(raw.count < minLen ? String(repeating: "0", count: minLen - raw.count) + raw : raw)
            }

        case "DECIMAL":
            return try liftArgs(arguments, arity: 2...2, context: context) { a throws(ExcelError) in
                let text = try a.str(0).trimmingCharacters(in: .whitespaces).uppercased()
                let radix = try a.int(1)
                guard !text.isEmpty, text.count <= 255, (2...36).contains(radix) else { throw .num }
                var sign = 1.0
                var slice = text[...]
                if slice.hasPrefix("-") { sign = -1.0; slice = slice.dropFirst() } else if slice.hasPrefix("+") { slice = slice.dropFirst() }
                guard !slice.isEmpty else { throw .num }
                var acc = 0.0
                for ch in slice {
                    guard let ascii = ch.asciiValue else { throw .num }
                    let d = (ascii >= 48 && ascii <= 57) ? Int(ascii - 48) : ((ascii >= 65 && ascii <= 90) ? Int(ascii - 55) : 99)
                    guard d < radix else { throw .num }
                    acc = acc * Double(radix) + Double(d)
                    guard acc.isFinite else { throw .num }
                }
                return .number(sign * acc)
            }

        case "BITAND", "BITOR", "BITXOR":
            return try liftBinaryNumber(arguments, context: context) { aRaw, bRaw throws(ExcelError) in
                let a = try Self.validateBitOperand(aRaw), b = try Self.validateBitOperand(bRaw)
                if name == "BITAND" { return Double(a & b) }
                if name == "BITOR" { return Double(a | b) }
                return Double(a ^ b)
            }

        case "BITLSHIFT", "BITRSHIFT":
            return try liftBinaryNumber(arguments, context: context) { nRaw, sRaw throws(ExcelError) in
                let n = try Self.validateBitOperand(nRaw)
                guard sRaw == trunc(sRaw), abs(sRaw) <= 53 else { throw .num }
                let left = (name == "BITLSHIFT") ? Int(sRaw) : -Int(sRaw)
                if left == 0 { return Double(n) }
                if left > 0 {
                    guard left < 48, n <= (((UInt64(1) << 48) - 1) >> left) else { throw .num }
                    return Double(n << left)
                }
                return (-left >= 48) ? 0.0 : Double(n >> (-left))
            }

        case "BIN2DEC", "BIN2HEX", "BIN2OCT", "DEC2BIN", "DEC2HEX", "DEC2OCT",
             "HEX2BIN", "HEX2DEC", "HEX2OCT", "OCT2BIN", "OCT2DEC", "OCT2HEX":
            return try evalRadixEngineeringConversion(name: name, arguments: arguments, context: context)

        case "CONVERT":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                .number(try Self.convertEngineeringUnit(try a.num(0), from: try a.str(1), to: try a.str(2)))
            }

        case "DELTA", "GESTEP":
            return try liftArgs(arguments, arity: 1...2, defaults: [1: .number(0.0)], context: context) { a throws(ExcelError) in
                let x = try a.num(0), y = try a.num(1)
                if name == "DELTA" {
                    return .number(SpreadsheetFormat.canonical15DigitBits(x) == SpreadsheetFormat.canonical15DigitBits(y) ? 1.0 : 0.0)
                }
                return .number(x >= y ? 1.0 : 0.0)
            }

        case "MULTINOMIAL":
            guard !arguments.isEmpty else { throw .value }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let e): throw e
            case .success(let nums):
                var sum = 0
                var logFactSum = 0.0
                for d in nums {
                    guard d >= 0, d <= 170 else { throw .num }
                    let k = Int(trunc(d))
                    sum += k
                    if k > 1 {
                        for j in 2...k { logFactSum += Foundation.log(Double(j)) }
                    }
                }
                guard sum <= 170 else { throw .num }
                var logTotal = 0.0
                if sum > 1 {
                    for j in 2...sum { logTotal += Foundation.log(Double(j)) }
                }
                let res = exp(logTotal - logFactSum).rounded()
                guard res.isFinite else { throw .num }
                return .scalar(.number(res))
            }

        case "SERIESSUM":
            try requireArgs(arguments, 4)
            let x = try argNumber(arguments, 0, context: context)
            let n = try argNumber(arguments, 1, context: context)
            let m = try argNumber(arguments, 2, context: context)
            let coeffs = try extractNumericMatrix(arguments[3], context: context).flatMap { $0 }
            guard !coeffs.isEmpty else { throw .value }
            var total = 0.0
            for (idx, c) in coeffs.enumerated() {
                let expVal = n + Double(idx) * m
                if x == 0.0 && expVal < 0.0 { throw .num }
                total += c * pow(x, expVal)
            }
            guard total.isFinite else { throw .num }
            return .scalar(.number(total))

        case "COMPLEX", "IMREAL", "IMAGINARY", "IMABS", "IMARGUMENT", "IMCONJUGATE",
             "IMSUM", "IMSUB", "IMPRODUCT", "IMDIV", "IMPOWER", "IMSQRT":
            return try evalComplexEngineeringFunction(name: name, arguments: arguments, context: context)

        default:
            return nil
        }
    }

    private mutating func evalComplexEngineeringFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        switch name {
        case "COMPLEX":
            return try liftArgs(arguments, arity: 2...3, defaults: [2: .text("i")], context: context) { a throws(ExcelError) in
                let re = try a.num(0), im = try a.num(1), sfx = try a.str(2)
                guard sfx == "i" || sfx == "j" else { throw .value }
                return .text(Self.formatComplex(re: re, im: im, suffix: sfx.first ?? "i"))
            }
        case "IMREAL", "IMAGINARY", "IMABS", "IMARGUMENT", "IMCONJUGATE", "IMSQRT":
            return try liftArgs(arguments, arity: 1...1, context: context) { a throws(ExcelError) in
                let c = try Self.parseComplex(try a.str(0))
                switch name {
                case "IMREAL": return .number(c.re)
                case "IMAGINARY": return .number(c.im)
                case "IMABS": return .number(hypot(c.re, c.im))
                case "IMARGUMENT":
                    guard c.re != 0 || c.im != 0 else { throw .div0 }
                    return .number(atan2(c.im, c.re))
                case "IMCONJUGATE":
                    return .text(Self.formatComplex(re: c.re, im: -c.im, suffix: c.suffix))
                default:
                    let r = hypot(c.re, c.im), theta = atan2(c.im, c.re)
                    let sr = sqrt(r)
                    return .text(Self.formatComplex(re: sr * cos(theta / 2.0), im: sr * sin(theta / 2.0), suffix: c.suffix))
                }
            }
        case "IMSUM", "IMPRODUCT":
            guard !arguments.isEmpty else { throw .value }
            let isProd = (name == "IMPRODUCT")
            var accRe = isProd ? 1.0 : 0.0
            var accIm = 0.0
            var suffix: Character = "i"
            for arg in arguments {
                let mat = valueToMatrix(evaluateAST(arg, context: context))
                for row in mat {
                    for cell in row {
                        if case .error(let e) = cell { throw e }
                        if case .blank = cell { continue }
                        let s: String
                        switch coerceToString(cell) {
                        case .success(let str): s = str
                        case .failure(let e): throw e
                        }
                        let c = try Self.parseComplex(s)
                        if c.im != 0 { suffix = c.suffix }
                        if isProd {
                            (accRe, accIm) = (accRe * c.re - accIm * c.im, accRe * c.im + accIm * c.re)
                        } else {
                            accRe += c.re; accIm += c.im
                        }
                    }
                }
            }
            return .scalar(.text(Self.formatComplex(re: accRe, im: accIm, suffix: suffix)))
        case "IMSUB", "IMDIV":
            return try liftArgs(arguments, arity: 2...2, context: context) { a throws(ExcelError) in
                let c1 = try Self.parseComplex(try a.str(0)), c2 = try Self.parseComplex(try a.str(1))
                let sfx = c1.im != 0 ? c1.suffix : c2.suffix
                if name == "IMSUB" {
                    return .text(Self.formatComplex(re: c1.re - c2.re, im: c1.im - c2.im, suffix: sfx))
                }
                let denom = c2.re * c2.re + c2.im * c2.im
                guard denom != 0 else { throw .num }
                return .text(Self.formatComplex(
                    re: (c1.re * c2.re + c1.im * c2.im) / denom,
                    im: (c1.im * c2.re - c1.re * c2.im) / denom,
                    suffix: sfx
                ))
            }
        default: // IMPOWER
            return try liftArgs(arguments, arity: 2...2, context: context) { a throws(ExcelError) in
                let c = try Self.parseComplex(try a.str(0)), p = try a.num(1)
                let r = hypot(c.re, c.im)
                if r == 0.0 {
                    if p <= 0.0 { throw .num }
                    return .text("0")
                }
                let theta = atan2(c.im, c.re)
                let rp = pow(r, p)
                guard rp.isFinite else { throw .num }
                return .text(Self.formatComplex(re: rp * cos(p * theta), im: rp * sin(p * theta), suffix: c.suffix))
            }
        }
    }

    private static func parseComplex(_ raw: String) throws(ExcelError) -> (re: Double, im: Double, suffix: Character) {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { throw .num }
        if let pureReal = Double(s), pureReal.isFinite {
            return (pureReal, 0.0, "i")
        }
        guard let last = s.last, last == "i" || last == "j" else { throw .num }
        let body = String(s.dropLast())
        if body.isEmpty || body == "+" { return (0.0, 1.0, last) }
        if body == "-" { return (0.0, -1.0, last) }
        let chars = Array(body)
        var splitIdx: Int?
        for idx in stride(from: chars.count - 1, through: 1, by: -1) {
            if (chars[idx] == "+" || chars[idx] == "-") && chars[idx - 1] != "e" && chars[idx - 1] != "E" {
                splitIdx = idx
                break
            }
        }
        if let splitIdx {
            let reStr = String(chars[0..<splitIdx])
            let imStr = String(chars[splitIdx..<chars.count])
            guard let re = Double(reStr), re.isFinite else { throw .num }
            let im: Double
            if imStr == "+" { im = 1.0 } else if imStr == "-" { im = -1.0 } else {
                guard let parsedIm = Double(imStr), parsedIm.isFinite else { throw .num }
                im = parsedIm
            }
            return (re, im, last)
        }
        guard let pureIm = Double(body), pureIm.isFinite else { throw .num }
        return (0.0, pureIm, last)
    }

    private static func formatComplex(re: Double, im: Double, suffix: Character) -> String {
        let r = abs(re) < 1e-15 ? 0.0 : re
        let m = abs(im) < 1e-15 ? 0.0 : im
        if m == 0.0 { return SpreadsheetFormat.canonicalNumberString(r) }
        let signedIm = (m == 1.0)
            ? "\(suffix)"
            : ((m == -1.0) ? "-\(suffix)" : "\(SpreadsheetFormat.canonicalNumberString(m))\(suffix)")
        if r == 0.0 { return signedIm }
        if m > 0 {
            let posIm = (m == 1.0) ? "\(suffix)" : "\(SpreadsheetFormat.canonicalNumberString(m))\(suffix)"
            return "\(SpreadsheetFormat.canonicalNumberString(r))+\(posIm)"
        }
        return "\(SpreadsheetFormat.canonicalNumberString(r))\(signedIm)"
    }

    // MARK: - Matrix, Roman, Radix & Engineering Unit Helpers

    private static func gcd64(_ a: Int64, _ b: Int64) -> Int64 {
        var x = abs(a), y = abs(b)
        while y != 0 { (x, y) = (y, x % y) }
        return x
    }

    private static func validateBitOperand(_ x: Double) throws(ExcelError) -> UInt64 {
        let max48 = Double((UInt64(1) << 48) - 1)
        guard x.isFinite, x >= 0.0, x <= max48, abs(x - x.rounded()) <= 1e-9 else { throw .num }
        return UInt64(x.rounded())
    }

    mutating func extractNumericMatrix(_ ast: FormulaAST, context: EvaluationContext) throws(ExcelError) -> [[Double]] {
        let mat = valueToMatrix(evaluateAST(ast, context: context))
        let uses1904 = workbook.uses1904DateSystem
        return try mat.map { row throws(ExcelError) in
            try row.map { cell throws(ExcelError) in
                switch cell {
                case .error(let e): throw e
                case .number(let v): return v
                case .date(let d): return ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
                default: throw .value
                }
            }
        }
    }

    mutating func extractPairedMatrixNumbers(
        _ astA: FormulaAST,
        _ astB: FormulaAST,
        requireSameShape: Bool,
        context: EvaluationContext
    ) throws(ExcelError) -> [(Double, Double)] {
        let aMat = valueToMatrix(evaluateAST(astA, context: context))
        let bMat = valueToMatrix(evaluateAST(astB, context: context))
        if requireSameShape { guard aMat.count == bMat.count && aMat[0].count == bMat[0].count else { throw .na } }
        let aFlat = aMat.flatMap { $0 }, bFlat = bMat.flatMap { $0 }
        guard aFlat.count == bFlat.count else { throw .na }
        let uses1904 = workbook.uses1904DateSystem
        var pairs: [(Double, Double)] = []
        for idx in aFlat.indices {
            if case .error(let e) = aFlat[idx] { throw e }
            if case .error(let e) = bFlat[idx] { throw e }
            let an: Double? = switch aFlat[idx] {
            case .number(let n): n
            case .date(let d): ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
            default: nil
            }
            let bn: Double? = switch bFlat[idx] {
            case .number(let n): n
            case .date(let d): ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
            default: nil
            }
            if let an, let bn { pairs.append((an, bn)) }
        }
        return pairs
    }

    private static func matrixDeterminant(_ matrix: [[Double]]) throws(ExcelError) -> Double {
        let n = matrix.count
        var a = matrix
        var sign = 1.0
        for col in 0..<n {
            var pivotRow = col
            for r in (col + 1)..<n where abs(a[r][col]) > abs(a[pivotRow][col]) { pivotRow = r }
            if abs(a[pivotRow][col]) < 1e-15 { return 0.0 }
            if pivotRow != col { a.swapAt(col, pivotRow); sign = -sign }
            let pivot = a[col][col]
            for r in (col + 1)..<n {
                let factor = a[r][col] / pivot
                for c in (col + 1)..<n { a[r][c] -= factor * a[col][c] }
            }
        }
        let det = (0..<n).reduce(sign) { $0 * a[$1][$1] }
        guard det.isFinite else { throw .num }
        return det
    }

    private static func matrixInverse(_ matrix: [[Double]]) throws(ExcelError) -> [[Double]] {
        let n = matrix.count
        var aug = (0..<n).map { r -> [Double] in
            var row = matrix[r] + [Double](repeating: 0.0, count: n)
            row[n + r] = 1.0
            return row
        }
        for col in 0..<n {
            var pivotRow = col
            for r in (col + 1)..<n where abs(aug[r][col]) > abs(aug[pivotRow][col]) { pivotRow = r }
            guard abs(aug[pivotRow][col]) >= 1e-13 else { throw .num }
            if pivotRow != col { aug.swapAt(col, pivotRow) }
            let pivot = aug[col][col]
            for c in col..<(2 * n) { aug[col][c] /= pivot }
            for r in 0..<n where r != col && aug[r][col] != 0.0 {
                let factor = aug[r][col]
                for c in col..<(2 * n) { aug[r][c] -= factor * aug[col][c] }
            }
        }
        return aug.map { Array($0[n..<(2 * n)]) }
    }

    private static func formatRoman(_ number: Int, form: Int) -> String {
        let tables: [[(Int, String)]] = [
            [
                (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"),
                (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")
            ],
            [
                (1000, "M"), (950, "LM"), (900, "CM"), (500, "D"), (450, "LD"), (400, "CD"), (100, "C"),
                (95, "VC"), (90, "XC"), (50, "L"), (45, "VL"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")
            ],
            [
                (1000, "M"), (990, "XM"), (950, "LM"), (900, "CM"), (500, "D"), (490, "XD"), (450, "LD"),
                (400, "CD"), (100, "C"), (99, "IC"), (95, "VC"), (90, "XC"), (50, "L"), (49, "XLIX"),
                (45, "VL"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")
            ],
            [
                (1000, "M"), (995, "VM"), (990, "XM"), (950, "LM"), (900, "CM"), (500, "D"), (495, "VD"),
                (490, "XD"), (450, "LD"), (400, "CD"), (100, "C"), (99, "IC"), (95, "VC"), (90, "XC"),
                (50, "L"), (45, "VL"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")
            ],
            [
                (1000, "M"), (999, "IM"), (995, "VM"), (990, "XM"), (950, "LM"), (900, "CM"), (500, "D"),
                (499, "ID"), (495, "VD"), (490, "XD"), (450, "LD"), (400, "CD"), (100, "C"), (99, "IC"),
                (95, "VC"), (90, "XC"), (50, "L"), (49, "IL"), (45, "VL"), (40, "XL"), (10, "X"), (9, "IX"),
                (5, "V"), (4, "IV"), (1, "I")
            ]
        ]
        var rem = number, out = ""
        for (val, sym) in tables[form] {
            while rem >= val { out += sym; rem -= val }
        }
        return out
    }

    private static func parseRoman(_ s: String) -> Int? {
        let map: [Character: Int] = ["I": 1, "V": 5, "X": 10, "L": 50, "C": 100, "D": 500, "M": 1000]
        var vals: [Int] = []
        vals.reserveCapacity(s.count)
        for ch in s {
            guard let v = map[ch] else { return nil }
            vals.append(v)
        }
        var total = 0
        for i in vals.indices {
            total += (i + 1 < vals.count && vals[i] < vals[i + 1]) ? -vals[i] : vals[i]
        }
        return total > 0 ? total : nil
    }

    private static func radixSpec(_ tag: String) -> (radix: Int, bits: Int) {
        switch tag {
        case "BIN": return (2, 10)
        case "OCT": return (8, 30)
        default: return (16, 40)
        }
    }

    private mutating func evalRadixEngineeringConversion(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        let parts = name.components(separatedBy: "2")
        let src = parts[0], dst = parts[1]
        let hasPlaces = dst != "DEC"
        return try liftArgs(arguments, arity: 1...(hasPlaces ? 2 : 1), context: context) { a throws(ExcelError) in
            let signed: Int64
            if src == "DEC" {
                let d = try a.num(0)
                guard d.isFinite, abs(d) <= 1e15 else { throw .num }
                signed = Int64(trunc(d))
            } else {
                let (radix, bits) = Self.radixSpec(src)
                let s = try a.str(0).trimmingCharacters(in: .whitespaces).uppercased()
                guard !s.isEmpty, s.count <= 10, let u = UInt64(s, radix: radix) else { throw .num }
                let fullMask = (UInt64(1) << bits) - 1
                guard u <= fullMask else { throw .num }
                let signBit = UInt64(1) << (bits - 1)
                signed = (u & signBit) != 0 ? (Int64(u) - Int64(UInt64(1) << bits)) : Int64(u)
            }
            if dst == "DEC" { return .number(Double(signed)) }
            let (radix, bits) = Self.radixSpec(dst)
            let half = Int64(1) << (bits - 1)
            guard signed >= -half && signed < half else { throw .num }
            if signed < 0 {
                return .text(String(UInt64(Int64(UInt64(1) << bits) + signed), radix: radix, uppercase: true))
            }
            let raw = String(signed, radix: radix, uppercase: true)
            if arguments.count == 2 && arguments[1] != .omitted {
                let p = try a.int(1)
                guard p >= 1 && p <= 10 && raw.count <= p else { throw .num }
                return .text(String(repeating: "0", count: p - raw.count) + raw)
            }
            return .text(raw)
        }
    }

    private enum UnitCategory: Equatable {
        case mass, distance, time, pressure, force, energy, power, magnetism, temperature, volume, area, information, speed
    }

    private struct UnitDef {
        let category: UnitCategory
        let toBase: Double
        let si: Bool
        let bin: Bool
        init(_ c: UnitCategory, _ b: Double, si: Bool = false, bin: Bool = false) {
            self.category = c; self.toBase = b; self.si = si; self.bin = bin
        }
    }

    private static let siPrefixes: [(String, Double)] = [
        ("da", 1e1), ("Y", 1e24), ("Z", 1e21), ("E", 1e18), ("P", 1e15), ("T", 1e12), ("G", 1e9),
        ("M", 1e6), ("k", 1e3), ("h", 1e2), ("d", 1e-1), ("c", 1e-2), ("m", 1e-3), ("u", 1e-6),
        ("µ", 1e-6), ("n", 1e-9), ("p", 1e-12), ("f", 1e-15), ("a", 1e-18), ("z", 1e-21), ("y", 1e-24)
    ]

    private static let binaryPrefixes: [(String, Double)] = [
        ("Yi", pow(2.0, 80)), ("Zi", pow(2.0, 70)), ("Ei", pow(2.0, 60)), ("Pi", pow(2.0, 50)),
        ("Ti", pow(2.0, 40)), ("Gi", pow(2.0, 30)), ("Mi", pow(2.0, 20)), ("ki", pow(2.0, 10))
    ]

    private static let baseUnits: [String: UnitDef] = [
        "g": .init(.mass, 1.0, si: true), "sg": .init(.mass, 14_593.90293720636), "lbm": .init(.mass, 453.59237),
        "u": .init(.mass, 1.660538921e-24, si: true), "ozm": .init(.mass, 28.349523125), "grain": .init(.mass, 0.06479891),
        "cwt": .init(.mass, 45_359.237), "shweight": .init(.mass, 45_359.237), "uk_cwt": .init(.mass, 50_802.34544),
        "lcwt": .init(.mass, 50_802.34544), "stone": .init(.mass, 6_350.29318), "ton": .init(.mass, 907_184.74),
        "uk_ton": .init(.mass, 1_016_046.9088), "LTON": .init(.mass, 1_016_046.9088),
        "m": .init(.distance, 1.0, si: true), "mi": .init(.distance, 1_609.344), "Nmi": .init(.distance, 1_852.0),
        "in": .init(.distance, 0.0254), "ft": .init(.distance, 0.3048), "yd": .init(.distance, 0.9144),
        "ang": .init(.distance, 1e-10, si: true), "ell": .init(.distance, 1.143), "ly": .init(.distance, 9.4607304725808e15),
        "parsec": .init(.distance, 3.08567758149137e16, si: true), "pc": .init(.distance, 3.08567758149137e16, si: true),
        "Picapt": .init(.distance, 0.0254 / 72.0), "pica": .init(.distance, 0.0254 / 6.0), "survey_mi": .init(.distance, 1609.3472186944373),
        "yr": .init(.time, 31_557_600.0), "day": .init(.time, 86_400.0), "d": .init(.time, 86_400.0),
        "hr": .init(.time, 3_600.0), "mn": .init(.time, 60.0), "min": .init(.time, 60.0),
        "sec": .init(.time, 1.0, si: true), "s": .init(.time, 1.0, si: true),
        "Pa": .init(.pressure, 1.0, si: true), "p": .init(.pressure, 1.0, si: true), "atm": .init(.pressure, 101_325.0, si: true),
        "at": .init(.pressure, 101_325.0, si: true), "mmHg": .init(.pressure, 133.322387415),
        "Torr": .init(.pressure, 101_325.0 / 760.0), "psi": .init(.pressure, 6_894.757293168361),
        "N": .init(.force, 1.0, si: true), "dyn": .init(.force, 1e-5, si: true), "dy": .init(.force, 1e-5, si: true),
        "pond": .init(.force, 0.00980665, si: true), "lbf": .init(.force, 4.4482216152605),
        "J": .init(.energy, 1.0, si: true), "e": .init(.energy, 1e-7, si: true), "c": .init(.energy, 4.184, si: true),
        "cal": .init(.energy, 4.1868, si: true), "eV": .init(.energy, 1.602176565e-19, si: true),
        "ev": .init(.energy, 1.602176565e-19, si: true), "HPh": .init(.energy, 2_684_519.5376961728),
        "hh": .init(.energy, 2_684_519.5376961728), "Wh": .init(.energy, 3_600.0, si: true), "wh": .init(.energy, 3_600.0, si: true),
        "flb": .init(.energy, 0.0421401100938048), "BTU": .init(.energy, 1_055.05585262, si: true), "btu": .init(.energy, 1_055.05585262, si: true),
        "W": .init(.power, 1.0, si: true), "w": .init(.power, 1.0, si: true), "HP": .init(.power, 745.69987158227022),
        "h": .init(.power, 745.69987158227022), "PS": .init(.power, 735.49875),
        "T": .init(.magnetism, 1.0, si: true), "ga": .init(.magnetism, 1e-4, si: true),
        "l": .init(.volume, 1.0, si: true), "L": .init(.volume, 1.0, si: true), "lt": .init(.volume, 1.0, si: true),
        "tsp": .init(.volume, 0.0295735295625 / 6.0), "tspm": .init(.volume, 0.005), "tbs": .init(.volume, 0.0295735295625 / 2.0),
        "oz": .init(.volume, 0.0295735295625), "cup": .init(.volume, 0.2365882365), "pt": .init(.volume, 0.473176473),
        "us_pt": .init(.volume, 0.473176473), "uk_pt": .init(.volume, 0.56826125), "qt": .init(.volume, 0.946352946),
        "uk_qt": .init(.volume, 1.1365225), "gal": .init(.volume, 3.785411784), "uk_gal": .init(.volume, 4.54609),
        "m3": .init(.volume, 1_000.0), "in3": .init(.volume, 0.016387064), "ft3": .init(.volume, 28.316846592),
        "yd3": .init(.volume, 764.554857984), "mi3": .init(.volume, 4.16818182544058e12),
        "barrel": .init(.volume, 158.987294928), "bushel": .init(.volume, 35.23907016688),
        "m2": .init(.area, 1.0), "ha": .init(.area, 10_000.0), "ar": .init(.area, 100.0, si: true),
        "acre": .init(.area, 4_046.8564224), "us_stat_acre": .init(.area, 4_046.8564224), "uk_acre": .init(.area, 4_046.8564224),
        "ft2": .init(.area, 0.09290304), "in2": .init(.area, 0.00064516), "yd2": .init(.area, 0.83612736),
        "mi2": .init(.area, 2_589_988.110336), "Nmi2": .init(.area, 3_429_904.0), "Morgen": .init(.area, 2_500.0),
        "bit": .init(.information, 1.0, si: true, bin: true), "byte": .init(.information, 8.0, si: true, bin: true),
        "m/s": .init(.speed, 1.0), "m/sec": .init(.speed, 1.0), "m/h": .init(.speed, 1.0 / 3_600.0),
        "m/hr": .init(.speed, 1.0 / 3_600.0), "mph": .init(.speed, 1_609.344 / 3_600.0),
        "kn": .init(.speed, 1_852.0 / 3_600.0), "admkn": .init(.speed, 1_853.184 / 3_600.0)
    ]

    private static func resolveUnit(_ code: String) -> (category: UnitCategory, scale: Double, tempKind: String?)? {
        switch code {
        case "C", "cel": return (.temperature, 1.0, "C")
        case "F", "fah": return (.temperature, 1.0, "F")
        case "K", "kel": return (.temperature, 1.0, "K")
        case "Rank", "Reau": return (.temperature, 1.0, code)
        default: break
        }
        if let exact = baseUnits[code] { return (exact.category, exact.toBase, nil) }
        for (pfx, mult) in binaryPrefixes where code.hasPrefix(pfx) {
            if let u = baseUnits[String(code.dropFirst(pfx.count))], u.bin { return (u.category, u.toBase * mult, nil) }
        }
        for (pfx, mult) in siPrefixes where code.hasPrefix(pfx) {
            if let u = baseUnits[String(code.dropFirst(pfx.count))], u.si { return (u.category, u.toBase * mult, nil) }
        }
        return nil
    }

    private static func convertEngineeringUnit(_ value: Double, from: String, to: String) throws(ExcelError) -> Double {
        guard let uFrom = resolveUnit(from), let uTo = resolveUnit(to), uFrom.category == uTo.category else { throw .na }
        if uFrom.category == .temperature, let tf = uFrom.tempKind, let tt = uTo.tempKind {
            let kelvin: Double = switch tf {
            case "C": value + 273.15
            case "F": (value - 32.0) * 5.0 / 9.0 + 273.15
            case "K": value
            case "Rank": value * 5.0 / 9.0
            default: value * 1.25 + 273.15
            }
            guard kelvin >= -1e-9 else { throw .num }
            let out: Double = switch tt {
            case "C": kelvin - 273.15
            case "F": (kelvin - 273.15) * 9.0 / 5.0 + 32.0
            case "K": kelvin
            case "Rank": kelvin * 9.0 / 5.0
            default: (kelvin - 273.15) * 0.8
            }
            guard out.isFinite else { throw .num }
            return out
        }
        let res = value * (uFrom.scale / uTo.scale)
        guard res.isFinite else { throw .num }
        return res
    }

    private mutating func computeSubtotalOrAggregate(
        functionCode: Int,
        dataArgs: [FormulaAST],
        kParam: Double?,
        context: EvaluationContext,
        ignoreNestedSubtotal: Bool,
        ignoreHiddenRows: Bool,
        ignoreErrors: Bool
    ) -> FormulaValue {
        if functionCode == 2 || functionCode == 3 {
            let scalars = collectAllScalars(
                arguments: dataArgs, context: context, clampToUsedBounds: true,
                ignoreNestedSubtotal: ignoreNestedSubtotal, ignoreHiddenRows: ignoreHiddenRows
            )
            var cnt = 0
            for s in scalars {
                if functionCode == 2 {
                    if case .number = s { cnt += 1 } else if case .date = s { cnt += 1 }
                } else {
                    if ignoreErrors, case .error = s { continue }
                    if s != .blank { cnt += 1 }
                }
            }
            return .scalar(.number(Double(cnt)))
        }
        switch collectAggregateNumbers(
            arguments: dataArgs, context: context, includeLogicalAndTextInRefs: false,
            ignoreNestedSubtotal: ignoreNestedSubtotal, ignoreHiddenRows: ignoreHiddenRows, ignoreErrors: ignoreErrors
        ) {
        case .failure(let e): return .scalar(.error(e))
        case .success(let nums):
            let res: ScalarValue = switch functionCode {
            case 1:
                if nums.isEmpty {
                    .error(.div0)
                } else {
                    .number(nums.reduce(0.0, +) / Double(nums.count))
                }
            case 4: .number(nums.max() ?? 0.0)
            case 5: .number(nums.min() ?? 0.0)
            case 6: .number(nums.isEmpty ? 0.0 : nums.reduce(1.0, *))
            case 7: Self.computeVarianceOrStdev(nums, sample: true, stdev: true)
            case 8: Self.computeVarianceOrStdev(nums, sample: false, stdev: true)
            case 9: .number(nums.reduce(0.0, +))
            case 10: Self.computeVarianceOrStdev(nums, sample: true, stdev: false)
            case 11: Self.computeVarianceOrStdev(nums, sample: false, stdev: false)
            case 12: Self.computeMedian(nums)
            case 13: Self.computeModeSingle(nums)
            case 14: Self.computeLargeOrSmall(nums, kRaw: kParam ?? 1.0, largest: true)
            case 15: Self.computeLargeOrSmall(nums, kRaw: kParam ?? 1.0, largest: false)
            case 16: Self.computePercentile(nums, k: kParam ?? 0.0, exclusive: false)
            case 17: Self.computeQuartile(nums, quartRaw: kParam ?? 0.0, exclusive: false)
            case 18: Self.computePercentile(nums, k: kParam ?? 0.0, exclusive: true)
            case 19: Self.computeQuartile(nums, quartRaw: kParam ?? 0.0, exclusive: true)
            default: .error(.value)
            }
            return .scalar(res)
        }
    }

    // MARK: - 4. Statistical & Forecasting Functions

    enum MultiCriteriaMode { case sum, average, count, max, min }

    private enum CriteriaGrid {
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
    }

    private mutating func makeCriteriaGrid(_ val: FormulaValue) throws(ExcelError) -> CriteriaGrid {
        if case .scalar(.error(let e)) = val { throw e }
        if case .reference(let ref) = val, ref.areas.count == 1, let area = ref.areas.first, !area.is3D {
            let clamped = effectiveRange(for: area, onSheet: area.startSheetIndex)
            let evalBound = effectiveRange(for: area, onSheet: area.startSheetIndex, clampToUsedBounds: true)
            ensureFormulasEvaluated(onSheet: area.startSheetIndex, in: evalBound)
            return .sheet(
                sheetIndex: area.startSheetIndex, startRow: clamped.start.row, startCol: clamped.start.column,
                rows: clamped.rowCount, cols: clamped.columnCount
            )
        }
        return .matrix(valueToMatrix(val))
    }

    private func gridCell(_ grid: CriteriaGrid, r: Int, c: Int) -> ScalarValue {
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

    private func gridUsedRowSpan(_ grid: CriteriaGrid) -> Int {
        switch grid {
        case .matrix(let m): return m.count
        case .sheet(let sIdx, let r0, _, let rows, _): return min(rows, max(0, usedDimensions(forSheet: sIdx).maxRow - r0 + 1))
        }
    }

    mutating func evaluateStatisticalFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        let includeAll = (name == "AVERAGEA" || name == "MAXA" || name == "MINA")
        let aggKernel: (([Double]) -> ScalarValue)? = switch name {
        case "AVERAGE", "AVERAGEA": { $0.isEmpty ? .error(.div0) : .number($0.reduce(0.0, +) / Double($0.count)) }
        case "MAX", "MAXA": { .number($0.max() ?? 0.0) }
        case "MIN", "MINA": { .number($0.min() ?? 0.0) }
        case "MEDIAN": { Self.computeMedian($0) }
        case "MODE", "MODE.SNGL": { Self.computeModeSingle($0) }
        case "STDEV", "STDEV.S": { Self.computeVarianceOrStdev($0, sample: true, stdev: true) }
        case "STDEVP", "STDEV.P": { Self.computeVarianceOrStdev($0, sample: false, stdev: true) }
        case "VAR", "VAR.S": { Self.computeVarianceOrStdev($0, sample: true, stdev: false) }
        case "VARP", "VAR.P": { Self.computeVarianceOrStdev($0, sample: false, stdev: false) }
        case "GEOMEAN": { nums in
            guard !nums.isEmpty, nums.allSatisfy({ $0 > 0.0 }) else { return .error(.num) }
            return .number(exp(nums.reduce(0.0) { $0 + Foundation.log($1) } / Double(nums.count)))
        }
        case "HARMEAN": { nums in
            guard !nums.isEmpty, nums.allSatisfy({ $0 > 0.0 }) else { return .error(.num) }
            return .number(Double(nums.count) / nums.reduce(0.0) { $0 + 1.0 / $1 })
        }
        case "AVEDEV": { nums in
            guard !nums.isEmpty else { return .error(.num) }
            let mean = nums.reduce(0.0, +) / Double(nums.count)
            return .number(nums.reduce(0.0) { $0 + abs($1 - mean) } / Double(nums.count))
        }
        case "DEVSQ": { nums in
            if nums.isEmpty { return .number(0.0) }
            let mean = nums.reduce(0.0, +) / Double(nums.count)
            return .number(nums.reduce(0.0) { let d = $1 - mean; return $0 + d * d })
        }
        default: nil
        }
        if let kernel = aggKernel {
            guard !arguments.isEmpty else { throw .value }
            switch collectAggregateNumbers(arguments: arguments, context: context, includeLogicalAndTextInRefs: includeAll) {
            case .failure(let e): throw e
            case .success(let nums): return .scalar(kernel(nums))
            }
        }

        switch name {
        case "MODE.MULT":
            guard !arguments.isEmpty else { throw .value }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let e): throw e
            case .success(let nums):
                let modes = Self.computeModesMulti(nums)
                guard !modes.isEmpty else { throw .na }
                return modes.count == 1 ? .scalar(.number(modes[0])) : .array(modes.map { [.number($0)] })
            }

        case "AVERAGEIF":
            try requireArgs(arguments, 2...3)
            return try evalSumIfOrAverageIf(arguments: arguments, context: context, isAverage: true)

        case "AVERAGEIFS", "MAXIFS", "MINIFS":
            guard arguments.count >= 3 && arguments.count % 2 == 1 else { throw .value }
            let mode: MultiCriteriaMode = name == "AVERAGEIFS" ? .average : (name == "MAXIFS" ? .max : .min)
            return try evalMultiCriteriaAggregate(arguments: arguments, context: context, mode: mode)

        case "COUNTIF":
            try requireArgs(arguments, 2)
            return try evalMultiCriteriaAggregate(arguments: arguments, context: context, mode: .count)

        case "COUNTIFS":
            guard arguments.count >= 2 && arguments.count % 2 == 0 else { throw .value }
            return try evalMultiCriteriaAggregate(arguments: arguments, context: context, mode: .count)

        case "COUNT":
            guard !arguments.isEmpty else { throw .value }
            var cnt = 0
            for arg in arguments where arg != .omitted {
                switch evaluateAST(arg, context: context) {
                case .omitted, .lambda: break
                case .scalar(let s): if s != .blank, case .success = coerceToNumber(s) { cnt += 1 }
                default:
                    for s in collectAllScalars(arguments: [arg], context: context, clampToUsedBounds: true) {
                        if case .number = s { cnt += 1 } else if case .date = s { cnt += 1 }
                    }
                }
            }
            return .scalar(.number(Double(cnt)))

        case "COUNTA":
            guard !arguments.isEmpty else { throw .value }
            var cnt = 0
            for arg in arguments {
                if arg == .omitted { cnt += 1; continue }
                for s in collectAllScalars(arguments: [arg], context: context, clampToUsedBounds: true) where s != .blank { cnt += 1 }
            }
            return .scalar(.number(Double(cnt)))

        case "COUNTBLANK":
            try requireArgs(arguments, 1)
            let grid = try makeCriteriaGrid(evaluateAST(arguments[0], context: context))
            let scanRows = gridUsedRowSpan(grid)
            var cnt = (grid.rows - scanRows) * grid.cols
            for r in 0..<scanRows {
                for c in 0..<grid.cols {
                    let v = gridCell(grid, r: r, c: c)
                    if v == .blank { cnt += 1 } else if case .text(let s) = v, s.isEmpty { cnt += 1 }
                }
            }
            return .scalar(.number(Double(cnt)))

        case "PERCENTILE", "PERCENTILE.INC", "PERCENTILE.EXC", "QUARTILE", "QUARTILE.INC", "QUARTILE.EXC", "LARGE", "SMALL":
            try requireArgs(arguments, 2)
            switch collectAggregateNumbers(arguments: [arguments[0]], context: context) {
            case .failure(let e): throw e
            case .success(let nums):
                let exc = name.hasSuffix(".EXC")
                return try liftArgs([arguments[1]], arity: 1...1, context: context) { a throws(ExcelError) in
                    let param = try a.num(0)
                    if name == "LARGE" || name == "SMALL" {
                        return Self.computeLargeOrSmall(nums, kRaw: param, largest: name == "LARGE")
                    }
                    if name.hasPrefix("QUARTILE") {
                        return Self.computeQuartile(nums, quartRaw: param, exclusive: exc)
                    }
                    return Self.computePercentile(nums, k: param, exclusive: exc)
                }
            }

        case "RANK", "RANK.EQ", "RANK.AVG":
            try requireArgs(arguments, 2...3)
            let target = try argNumber(arguments, 0, context: context)
            let order = try argNumber(arguments, 2, default: 0.0, context: context)
            switch collectAggregateNumbers(arguments: [arguments[1]], context: context) {
            case .failure(let e): throw e
            case .success(let nums):
                guard !nums.isEmpty else { throw .na }
                let sorted = (order != 0.0) ? nums.sorted(by: <) : nums.sorted(by: >)
                let matches = sorted.enumerated().compactMap { i, v in
                    Self.compareDoublesExcel(v, target) == .orderedSame ? (i + 1) : nil
                }
                guard let first = matches.first else { throw .na }
                return .scalar(.number(name == "RANK.AVG" ? Double(matches.reduce(0, +)) / Double(matches.count) : Double(first)))
            }

        case "PERMUT", "PERMUTATIONA":
            let withRep = (name == "PERMUTATIONA")
            return try liftBinaryNumber(arguments, context: context) { nRaw, kRaw throws(ExcelError) in
                guard nRaw >= 0 && kRaw >= 0 else { throw .num }
                let n = Int(trunc(nRaw)), k = Int(trunc(kRaw))
                if withRep {
                    if n == 0 && k == 0 { return 1.0 }
                    guard n >= 0 else { throw .num }
                    return pow(Double(n), Double(k))
                }
                guard k <= n else { throw .num }
                return k == 0 ? 1.0 : (0..<k).reduce(1.0) { $0 * Double(n - $1) }
            }

        case "CORREL", "SLOPE", "INTERCEPT", "RSQ", "STEYX", "COVARIANCE.P", "COVARIANCE.S":
            try requireArgs(arguments, 2)
            let pairs = try extractPairedMatrixNumbers(arguments[0], arguments[1], requireSameShape: false, context: context)
            let minN = (name == "STEYX") ? 3 : ((name == "COVARIANCE.P") ? 1 : 2)
            guard pairs.count >= minN else { throw .div0 }
            let n = Double(pairs.count)
            let meanY = pairs.reduce(0.0) { $0 + $1.0 } / n
            let meanX = pairs.reduce(0.0) { $0 + $1.1 } / n
            var sxx = 0.0, syy = 0.0, sxy = 0.0
            for (yv, xv) in pairs {
                let dx = xv - meanX, dy = yv - meanY
                sxx += dx * dx; syy += dy * dy; sxy += dx * dy
            }
            if name.hasPrefix("COVARIANCE") {
                return .scalar(.number(sxy / (name == "COVARIANCE.S" ? (n - 1.0) : n)))
            }
            if name == "CORREL" || name == "RSQ" {
                let denom = sqrt(sxx * syy)
                guard denom > 0.0 else { throw .div0 }
                let r = max(-1.0, min(1.0, sxy / denom))
                return .scalar(.number(name == "RSQ" ? (r * r) : r))
            }
            guard sxx > 0.0 else { throw .div0 }
            let slope = sxy / sxx
            if name == "SLOPE" { return .scalar(.number(slope)) }
            if name == "INTERCEPT" { return .scalar(.number(meanY - slope * meanX)) }
            return .scalar(.number(sqrt(max(0.0, syy - (sxy * sxy) / sxx) / (n - 2.0))))

        case "FORECAST", "FORECAST.LINEAR":
            try requireArgs(arguments, 3)
            let pairs = try extractPairedMatrixNumbers(arguments[1], arguments[2], requireSameShape: false, context: context)
            guard pairs.count >= 2 else { throw .div0 }
            let n = Double(pairs.count)
            let meanY = pairs.reduce(0.0) { $0 + $1.0 } / n
            let meanX = pairs.reduce(0.0) { $0 + $1.1 } / n
            var sxx = 0.0, sxy = 0.0
            for (yv, xv) in pairs { let dx = xv - meanX; sxx += dx * dx; sxy += dx * (yv - meanY) }
            guard sxx > 0.0 else { throw .div0 }
            let slope = sxy / sxx, intercept = meanY - slope * meanX
            return try liftUnaryNumber([arguments[0]], context: context) { intercept + slope * $0 }

        case "NORM.S.DIST", "NORMSDIST":
            let isModern = (name == "NORM.S.DIST")
            return try liftArgs(arguments, arity: (isModern ? 2...2 : 1...1), defaults: [1: .boolean(true)], context: context) { a throws(ExcelError) in
                let z = try a.num(0), cum = isModern ? try a.bool(1) : true
                return .number(cum ? Self.standardNormalCDF(z) : Self.standardNormalPDF(z))
            }

        case "NORM.S.INV", "NORMSINV":
            return try liftUnaryNumber(arguments, context: context) { p throws(ExcelError) in
                guard p > 0.0 && p < 1.0 else { throw .num }
                return Self.standardNormalInv(p)
            }

        case "NORM.DIST", "NORMDIST":
            return try liftArgs(arguments, arity: 4...4, context: context) { a throws(ExcelError) in
                let x = try a.num(0), mean = try a.num(1), sd = try a.num(2), cum = try a.bool(3)
                guard sd > 0.0 else { throw .num }
                let z = (x - mean) / sd
                return .number(cum ? Self.standardNormalCDF(z) : (Self.standardNormalPDF(z) / sd))
            }

        case "NORM.INV", "NORMINV":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let p = try a.num(0), mean = try a.num(1), sd = try a.num(2)
                guard p > 0.0 && p < 1.0 && sd > 0.0 else { throw .num }
                return .number(mean + sd * Self.standardNormalInv(p))
            }

        case "CONFIDENCE.NORM", "CONFIDENCE":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let alpha = try a.num(0), sd = try a.num(1), n = Int(trunc(try a.num(2)))
                guard alpha > 0.0 && alpha < 1.0 && sd > 0.0 && n >= 1 else { throw .num }
                return .number(Self.standardNormalInv(1.0 - alpha / 2.0) * sd / sqrt(Double(n)))
            }

        case "EXPON.DIST", "EXPONDIST":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let x = try a.num(0), lambda = try a.num(1), cum = try a.bool(2)
                guard x >= 0.0 && lambda > 0.0 else { throw .num }
                return .number(cum ? (1.0 - exp(-lambda * x)) : (lambda * exp(-lambda * x)))
            }

        case "BINOM.DIST", "BINOMDIST":
            return try liftArgs(arguments, arity: 4...4, context: context) { a throws(ExcelError) in
                let s = try a.int(0), n = try a.int(1), p = try a.num(2), cum = try a.bool(3)
                guard s >= 0 && n >= s && p >= 0.0 && p <= 1.0 else { throw .num }
                func pmf(_ k: Int) -> Double {
                    if p == 0.0 { return k == 0 ? 1.0 : 0.0 }
                    if p == 1.0 { return k == n ? 1.0 : 0.0 }
                    let effK = min(k, n - k)
                    var logC = 0.0
                    if effK > 0 {
                        for i in 1...effK { logC += Foundation.log(Double(n - effK + i)) - Foundation.log(Double(i)) }
                    }
                    return exp(logC + Double(k) * Foundation.log(p) + Double(n - k) * Foundation.log(1.0 - p))
                }
                if !cum { return .number(pmf(s)) }
                return .number(min(1.0, (0...s).reduce(0.0) { $0 + pmf($1) }))
            }

        case "POISSON.DIST", "POISSON":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let k = try a.int(0), mean = try a.num(1), cum = try a.bool(2)
                guard k >= 0 && mean >= 0.0 else { throw .num }
                if mean == 0.0 { return .number(cum || k == 0 ? 1.0 : 0.0) }
                func pmf(_ x: Int) -> Double {
                    var logF = 0.0
                    if x > 1 { for i in 2...x { logF += Foundation.log(Double(i)) } }
                    return exp(Double(x) * Foundation.log(mean) - mean - logF)
                }
                if !cum { return .number(pmf(k)) }
                return .number(min(1.0, (0...k).reduce(0.0) { $0 + pmf($1) }))
            }

        default:
            return nil
        }
    }

    private static func standardNormalPDF(_ z: Double) -> Double {
        exp(-0.5 * z * z) / sqrt(2.0 * .pi)
    }

    private static func standardNormalCDF(_ z: Double) -> Double {
        0.5 * erfc(-z / sqrt(2.0))
    }

    /// Acklam rational approximation polished with one Halley step for full IEEE-754 double precision.
    private static func standardNormalInv(_ p: Double) -> Double {
        let a1 = -3.969683028665376e+01, a2 = 2.209460984245205e+02, a3 = -2.759285104469687e+02
        let a4 = 1.383577518672690e+02, a5 = -3.066479806614716e+01, a6 = 2.506628277459239e+00
        let b1 = -5.447609879822406e+01, b2 = 1.615858368580409e+02, b3 = -1.556989798598866e+02
        let b4 = 6.680131188771972e+01, b5 = -1.328068155288572e+01
        let c1 = -7.784894002430293e-03, c2 = -3.223964580411365e-01, c3 = -2.400758277161838e+00
        let c4 = -2.549732539343734e+00, c5 = 4.374664141464968e+00, c6 = 2.938163982698783e+00
        let d1 = 7.784695709041462e-03, d2 = 3.224671290700398e-01, d3 = 2.445134137142996e+00
        let d4 = 3.754408661907416e+00
        let pLow = 0.02425, pHigh = 1.0 - pLow
        var z: Double
        if p < pLow {
            let q = sqrt(-2.0 * Foundation.log(p))
            let num = ((((c1 * q + c2) * q + c3) * q + c4) * q + c5) * q + c6
            let den = (((d1 * q + d2) * q + d3) * q + d4) * q + 1.0
            z = num / den
        } else if p <= pHigh {
            let q = p - 0.5, r = q * q
            let num = (((((a1 * r + a2) * r + a3) * r + a4) * r + a5) * r + a6) * q
            let den = ((((b1 * r + b2) * r + b3) * r + b4) * r + b5) * r + 1.0
            z = num / den
        } else {
            let q = sqrt(-2.0 * Foundation.log(1.0 - p))
            let num = ((((c1 * q + c2) * q + c3) * q + c4) * q + c5) * q + c6
            let den = (((d1 * q + d2) * q + d3) * q + d4) * q + 1.0
            z = -(num / den)
        }
        let err = standardNormalCDF(z) - p
        let pdf = standardNormalPDF(z)
        if pdf > 0 {
            let u = err / pdf
            z -= u / (1.0 + 0.5 * z * u)
        }
        return z
    }

    private mutating func evalSumIfOrAverageIf(
        arguments: [FormulaAST],
        context: EvaluationContext,
        isAverage: Bool
    ) throws(ExcelError) -> FormulaValue {
        let condGrid = try makeCriteriaGrid(evaluateAST(arguments[0], context: context))
        let rows = condGrid.rows, cols = condGrid.cols
        let targetGrid: CriteriaGrid
        if arguments.count == 3 && arguments[2] != .omitted {
            let thirdVal = evaluateAST(arguments[2], context: context)
            if case .reference(let ref) = thirdVal, ref.areas.count == 1, let area = ref.areas.first, !area.is3D {
                let origin = area.rawRange.normalized.start
                let endAddr = CellAddress(
                    uncheckedRow: min(CellAddress.maxRow, origin.row + rows - 1),
                    column: min(CellAddress.maxColumn, origin.column + cols - 1)
                )
                let rawSpan = CellRange(uncheckedStart: origin, end: endAddr)
                let evalRange = effectiveRange(
                    for: ReferenceArea(startSheetIndex: area.startSheetIndex, endSheetIndex: area.startSheetIndex, rawRange: rawSpan),
                    onSheet: area.startSheetIndex, clampToUsedBounds: true
                )
                ensureFormulasEvaluated(onSheet: area.startSheetIndex, in: evalRange)
                targetGrid = .sheet(
                    sheetIndex: area.startSheetIndex, startRow: origin.row, startCol: origin.column, rows: rows, cols: cols
                )
            } else {
                let tg = try makeCriteriaGrid(thirdVal)
                guard tg.rows == rows && tg.cols == cols else { throw .value }
                targetGrid = tg
            }
        } else {
            targetGrid = condGrid
        }

        let critMat = valueToMatrix(evaluateAST(arguments[1], context: context))
        let uses1904 = workbook.uses1904DateSystem
        let outMat: [[ScalarValue]] = critMat.map { critRow in
            critRow.map { critScalar in
                if case .error(let e) = critScalar { return .error(e) }
                let matcher = CriteriaMatcher(criteria: critScalar, uses1904DateSystem: uses1904)
                let condUsed = gridUsedRowSpan(condGrid)
                let scanRows = matcher.canMatchBlank ? max(condUsed, gridUsedRowSpan(targetGrid)) : condUsed
                var sum = 0.0, count = 0
                for r in 0..<scanRows {
                    for c in 0..<cols where matcher.matches(gridCell(condGrid, r: r, c: c)) {
                        switch gridCell(targetGrid, r: r, c: c) {
                        case .error(let e): return .error(e)
                        case .number(let n): sum += n; count += 1
                        case .date(let d): sum += ExcelDateConverter.dateToSerial(d, uses1904: uses1904); count += 1
                        default: break
                        }
                    }
                }
                return isAverage ? (count > 0 ? .number(sum / Double(count)) : .error(.div0)) : .number(sum)
            }
        }
        return (outMat.count == 1 && outMat[0].count == 1) ? .scalar(outMat[0][0]) : .array(outMat)
    }

    private mutating func evalMultiCriteriaAggregate(
        arguments: [FormulaAST],
        context: EvaluationContext,
        mode: MultiCriteriaMode
    ) throws(ExcelError) -> FormulaValue {
        let hasTargetRange = (mode != .count)
        let targetGrid = try makeCriteriaGrid(evaluateAST(arguments[0], context: context))
        let rows = targetGrid.rows, cols = targetGrid.cols
        let uses1904 = workbook.uses1904DateSystem

        if !hasTargetRange && arguments.count == 2 {
            let critMat = valueToMatrix(evaluateAST(arguments[1], context: context))
            let usedRows = gridUsedRowSpan(targetGrid)
            let outMat: [[ScalarValue]] = critMat.map { critRow in
                critRow.map { critScalar in
                    if case .error(let e) = critScalar { return .error(e) }
                    let matcher = CriteriaMatcher(criteria: critScalar, uses1904DateSystem: uses1904)
                    var matchCount = 0
                    for r in 0..<usedRows {
                        for c in 0..<cols where matcher.matches(gridCell(targetGrid, r: r, c: c)) { matchCount += 1 }
                    }
                    if matcher.canMatchBlank && rows > usedRows { matchCount += (rows - usedRows) * cols }
                    return .number(Double(matchCount))
                }
            }
            return (outMat.count == 1 && outMat[0].count == 1) ? .scalar(outMat[0][0]) : .array(outMat)
        }

        var criteriaPairs: [(grid: CriteriaGrid, matcher: CriteriaMatcher)] = []
        var anyRejectsBlank = false
        var maxUsedRows = hasTargetRange ? gridUsedRowSpan(targetGrid) : 0
        for idx in stride(from: hasTargetRange ? 1 : 0, to: arguments.count, by: 2) {
            let cGrid = (idx == 0 && !hasTargetRange) ? targetGrid : try makeCriteriaGrid(evaluateAST(arguments[idx], context: context))
            guard cGrid.rows == rows && cGrid.cols == cols else { throw .value }
            let critVal = argScalar(arguments, idx + 1, context: context)
            if case .error(let e) = critVal { throw e }
            let matcher = CriteriaMatcher(criteria: critVal, uses1904DateSystem: uses1904)
            if !matcher.canMatchBlank { anyRejectsBlank = true }
            maxUsedRows = max(maxUsedRows, gridUsedRowSpan(cGrid))
            criteriaPairs.append((cGrid, matcher))
        }

        let scanRows = min(rows, maxUsedRows)
        var matchCount = 0, sum = 0.0, numericCount = 0
        var bestMax: Double?, bestMin: Double?
        for r in 0..<scanRows {
            for c in 0..<cols {
                guard criteriaPairs.allSatisfy({ $0.matcher.matches(gridCell($0.grid, r: r, c: c)) }) else { continue }
                matchCount += 1
                if hasTargetRange {
                    switch gridCell(targetGrid, r: r, c: c) {
                    case .error(let e): throw e
                    case .number(let n):
                        sum += n; numericCount += 1
                        bestMax = bestMax.map { max($0, n) } ?? n; bestMin = bestMin.map { min($0, n) } ?? n
                    case .date(let d):
                        let n = ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
                        sum += n; numericCount += 1
                        bestMax = bestMax.map { max($0, n) } ?? n; bestMin = bestMin.map { min($0, n) } ?? n
                    default: break
                    }
                }
            }
        }
        if !anyRejectsBlank && rows > scanRows { matchCount += (rows - scanRows) * cols }
        switch mode {
        case .count: return .scalar(.number(Double(matchCount)))
        case .sum: return .scalar(.number(sum))
        case .average:
            guard numericCount > 0 else { throw .div0 }
            return .scalar(.number(sum / Double(numericCount)))
        case .max: return .scalar(.number(bestMax ?? 0.0))
        case .min: return .scalar(.number(bestMin ?? 0.0))
        }
    }

    static func computeVarianceOrStdev(_ nums: [Double], sample: Bool, stdev: Bool) -> ScalarValue {
        guard nums.count >= (sample ? 2 : 1) else { return .error(.div0) }
        let mean = nums.reduce(0.0, +) / Double(nums.count)
        let variance = nums.reduce(0.0) { let d = $1 - mean; return $0 + d * d } / Double(sample ? (nums.count - 1) : nums.count)
        let res = stdev ? sqrt(variance) : variance
        return res.isFinite ? .number(res) : .error(.num)
    }

    static func computeMedian(_ nums: [Double]) -> ScalarValue {
        guard !nums.isEmpty else { return .error(.num) }
        let s = nums.sorted(), mid = s.count / 2
        return .number(s.count % 2 == 1 ? s[mid] : ((s[mid - 1] + s[mid]) / 2.0))
    }

    static func computeModesMulti(_ nums: [Double]) -> [Double] {
        guard nums.count >= 2 else { return [] }
        var counts: [UInt64: Int] = [:]
        var firstSeen: [UInt64: (idx: Int, val: Double)] = [:]
        for (idx, v) in nums.enumerated() {
            let key = SpreadsheetFormat.canonical15DigitBits(v)
            counts[key, default: 0] += 1
            if firstSeen[key] == nil { firstSeen[key] = (idx, v) }
        }
        guard let maxCount = counts.values.max(), maxCount >= 2 else { return [] }
        return counts
            .compactMap { k, cnt -> (Int, Double)? in
                guard cnt == maxCount, let info = firstSeen[k] else { return nil }
                return (info.idx, info.val)
            }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
    }

    static func computeModeSingle(_ nums: [Double]) -> ScalarValue {
        computeModesMulti(nums).first.map(ScalarValue.number) ?? .error(.na)
    }

    static func computeLargeOrSmall(_ nums: [Double], kRaw: Double, largest: Bool) -> ScalarValue {
        guard !nums.isEmpty, kRaw >= 1.0 else { return .error(.num) }
        let k = Int(trunc(kRaw))
        guard k >= 1 && k <= nums.count else { return .error(.num) }
        let sorted = largest ? nums.sorted(by: >) : nums.sorted(by: <)
        return .number(sorted[k - 1])
    }

    static func computePercentile(_ nums: [Double], k: Double, exclusive: Bool) -> ScalarValue {
        guard !nums.isEmpty else { return .error(.num) }
        let sorted = nums.sorted(), n = sorted.count
        if !exclusive {
            guard k >= 0.0 && k <= 1.0 else { return .error(.num) }
            if n == 1 { return .number(sorted[0]) }
            let pos = k * Double(n - 1), low = Int(floor(pos)), high = min(n - 1, low + 1)
            return .number(sorted[low] + (pos - Double(low)) * (sorted[high] - sorted[low]))
        }
        let minK = 1.0 / Double(n + 1), maxK = Double(n) / Double(n + 1)
        guard k >= minK - 1e-15 && k <= maxK + 1e-15 && k > 0.0 && k < 1.0 else { return .error(.num) }
        let pos = k * Double(n + 1) - 1.0, low = max(0, Int(floor(pos))), high = min(n - 1, low + 1)
        return .number(sorted[low] + max(0.0, pos - Double(low)) * (sorted[high] - sorted[low]))
    }

    static func computeQuartile(_ nums: [Double], quartRaw: Double, exclusive: Bool) -> ScalarValue {
        let q = Int(trunc(quartRaw))
        let valid = exclusive ? (quartRaw >= 1.0 && (1...3).contains(q)) : (quartRaw >= 0.0 && (0...4).contains(q))
        guard valid else { return .error(.num) }
        return computePercentile(nums, k: Double(q) * 0.25, exclusive: exclusive)
    }
}

// MARK: - 5. Lookup, Reference & Modern Excel 365 Dynamic Array Functions

extension FormulaEvaluationEngine {
    mutating func evaluateLookupReferenceFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "SINGLE":
            try requireArgs(arguments, 1)
            return applyImplicitIntersection(on: evaluateAST(arguments[0], context: context), context: context)

        case "HYPERLINK":
            try requireArgs(arguments, 1...2)
            if arguments.count == 2 && arguments[1] != .omitted {
                return evaluateAST(arguments[1], context: context)
            }
            return try liftUnaryString(arguments, context: context) { .text($0) }

        case "CHOOSE":
            guard arguments.count >= 2 else { throw .value }
            let idxMat = valueToMatrix(evaluateAST(arguments[0], context: context))
            let uses1904 = workbook.uses1904DateSystem
            if idxMat.count == 1 && idxMat[0].count == 1 {
                switch Self.staticCoerceNumber(idxMat[0][0], uses1904: uses1904) {
                case .failure(let e): throw e
                case .success(let d):
                    let idx = Int(trunc(d))
                    guard idx >= 1 && idx < arguments.count else { throw .value }
                    return arguments[idx] == .omitted ? .scalar(.number(0.0)) : evaluateAST(arguments[idx], context: context)
                }
            }
            var choices: [Int: [[ScalarValue]]] = [:]
            var outRows = idxMat.count, outCols = idxMat[0].count
            for row in idxMat {
                for cell in row {
                    if case .success(let d) = Self.staticCoerceNumber(cell, uses1904: uses1904) {
                        let idx = Int(trunc(d))
                        if idx >= 1 && idx < arguments.count && choices[idx] == nil {
                            let mat = arguments[idx] == .omitted
                                ? [[ScalarValue.number(0.0)]]
                                : valueToMatrix(evaluateAST(arguments[idx], context: context))
                            choices[idx] = mat
                            outRows = max(outRows, mat.count); outCols = max(outCols, mat[0].count)
                        }
                    }
                }
            }
            return .array((0..<outRows).map { r in
                (0..<outCols).map { c in
                    guard let s = Self.broadcastElem(idxMat, r: r, c: c) else { return .error(.na) }
                    switch Self.staticCoerceNumber(s, uses1904: uses1904) {
                    case .failure(let e): return .error(e)
                    case .success(let d):
                        guard let chosen = choices[Int(trunc(d))] else { return .error(.value) }
                        return Self.broadcastElem(chosen, r: r, c: c) ?? .error(.na)
                    }
                }
            })

        case "VLOOKUP", "HLOOKUP":
            return try evalVHLookup(arguments: arguments, vertical: name == "VLOOKUP", context: context)

        case "MATCH", "XMATCH":
            let isX = (name == "XMATCH")
            try requireArgs(arguments, isX ? 2...4 : 2...3)
            let lookupVal = evaluateAST(arguments[0], context: context)
            let arrayVal = evaluateAST(arguments[1], context: context)
            let mMode: Int, sMode: Int, wildcards: Bool, sameCat: Bool
            if isX {
                mMode = try argInt(arguments, 2, default: 0, context: context)
                sMode = try argInt(arguments, 3, default: 1, context: context)
                guard [-1, 0, 1, 2].contains(mMode), [-2, -1, 1, 2].contains(sMode), !(mMode == 2 && abs(sMode) == 2) else {
                    throw .value
                }
                wildcards = false; sameCat = false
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
            guard let (indexObj, _) = extract1DLookupIndex(from: arrayVal) else {
                throw isX ? .value : .na
            }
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

        case "XLOOKUP":
            return try evalXLookup(arguments: arguments, context: context)

        case "LOOKUP":
            return try evalClassicLookup(arguments: arguments, context: context)

        case "INDEX":
            return try evalIndex(arguments: arguments, context: context)

        case "OFFSET":
            return try evalOffset(arguments: arguments, context: context)

        case "INDIRECT":
            return try evalIndirect(arguments: arguments, context: context)

        case "ROW", "COLUMN":
            try requireArgs(arguments, 0...1)
            let isRow = (name == "ROW")
            if arguments.isEmpty || arguments[0] == .omitted {
                guard let cur = context.currentAddress else { throw .value }
                return .scalar(.number(Double(isRow ? cur.row : cur.column)))
            }
            let target = evaluateAST(arguments[0], context: context)
            if case .scalar(.error(let e)) = target { throw e }
            guard case .reference(let ref) = target, ref.areas.count == 1, let area = ref.areas.first else { throw .value }
            let norm = area.rawRange.normalized
            if isRow {
                return norm.rowCount == 1
                    ? .scalar(.number(Double(norm.start.row)))
                    : .array((norm.start.row...norm.end.row).map { [.number(Double($0))] })
            }
            return norm.columnCount == 1
                ? .scalar(.number(Double(norm.start.column)))
                : .array([(norm.start.column...norm.end.column).map { .number(Double($0)) }])

        case "ROWS", "COLUMNS":
            try requireArgs(arguments, 1)
            let isRows = (name == "ROWS")
            let v = evaluateAST(arguments[0], context: context)
            if case .scalar(.error(let e)) = v { throw e }
            if case .reference(let ref) = v {
                guard ref.areas.count == 1, let area = ref.areas.first else { throw .value }
                return .scalar(.number(Double(isRows ? area.rawRange.rowCount : area.rawRange.columnCount)))
            }
            let mat = valueToMatrix(v)
            return .scalar(.number(Double(isRows ? mat.count : mat[0].count)))

        case "ADDRESS":
            return try liftArgs(
                arguments, arity: 2...5,
                defaults: [2: .number(1), 3: .boolean(true), 4: .text("")], context: context
            ) { a throws(ExcelError) in
                let row = try a.int(0), col = try a.int(1), absNum = try a.int(2), a1 = try a.bool(3)
                guard (1...CellAddress.maxRow).contains(row), (1...CellAddress.maxColumn).contains(col), (1...4).contains(absNum) else {
                    throw .value
                }
                let rowAbs = (absNum == 1 || absNum == 2), colAbs = (absNum == 1 || absNum == 3)
                let body = a1
                    ? CellAddress(uncheckedRow: row, column: col).formattedA1(columnAbsolute: colAbs, rowAbsolute: rowAbs)
                    : (rowAbs ? "R\(row)" : "R[\(row)]") + (colAbs ? "C\(col)" : "C[\(col)]")
                let sheetText = try a.str(4)
                return .text(sheetText.isEmpty ? body : "\(Self.formatSheetPrefix(sheetText))!\(body)")
            }

        case "TRANSPOSE":
            try requireArgs(arguments, 1)
            let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
            let rows = mat.count, cols = mat[0].count
            let out = (0..<cols).map { c in (0..<rows).map { r in mat[r][c] == .blank ? ScalarValue.number(0.0) : mat[r][c] } }
            return (cols == 1 && rows == 1) ? .scalar(out[0][0]) : .array(out)

        case "FILTER": return try evalFilter(arguments: arguments, context: context)
        case "SORT": return try evalSort(arguments: arguments, context: context)
        case "SORTBY": return try evalSortBy(arguments: arguments, context: context)
        case "UNIQUE": return try evalUnique(arguments: arguments, context: context)
        case "TAKE", "DROP": return try evalTakeDrop(arguments: arguments, isTake: name == "TAKE", context: context)
        case "HSTACK", "VSTACK": return try evalStack(arguments: arguments, horizontal: name == "HSTACK", context: context)
        case "CHOOSECOLS", "CHOOSEROWS": return try evalChooseSlices(arguments: arguments, byColumns: name == "CHOOSECOLS", context: context)
        case "TOCOL", "TOROW": return try evalToVector(arguments: arguments, asColumn: name == "TOCOL", context: context)
        case "WRAPROWS", "WRAPCOLS": return try evalWrapVector(arguments: arguments, byRows: name == "WRAPROWS", context: context)
        case "EXPAND": return try evalExpand(arguments: arguments, context: context)
        default: return nil
        }
    }

    // MARK: - Column-Sliced Lookup & O(log N) Binary Search Engine

    private mutating func extract1DLookupIndex(from value: FormulaValue) -> (index: ColumnLookupIndex, isVertical: Bool)? {
        if case .reference(let ref) = value {
            guard ref.areas.count == 1, let area = ref.areas.first, !area.is3D else { return nil }
            let c = effectiveRange(for: area, onSheet: area.startSheetIndex)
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
        needle: ScalarValue,
        index: ColumnLookupIndex,
        matchMode: Int,
        searchMode: Int,
        allowWildcardsInExact: Bool,
        sameCategoryApprox: Bool,
        uses1904: Bool
    ) -> Result<Int?, ExcelError> {
        if case .error(let e) = needle { return .failure(e) }
        let values = index.values
        guard !values.isEmpty else { return .success(nil) }

        if matchMode == 2 || (matchMode == 0 && allowWildcardsInExact) {
            if case .text(let pat) = needle {
                if matchMode == 2 || CriteriaMatcher.containsUnescapedWildcard(pat) {
                    let atoms = CriteriaMatcher.compilePattern(pat)
                    let order = searchMode >= 0 ? Array(0..<values.count) : Array((0..<values.count).reversed())
                    for idx in order {
                        if case .text(let cand) = values[idx], CriteriaMatcher.matchCompiledAtoms(text: cand, atoms: atoms) {
                            return .success(idx)
                        }
                    }
                    return .success(nil)
                }
                let unescaped = pat.contains("~") ? CriteriaMatcher.unescapeWildcards(pat) : pat
                let effNeedle = ScalarValue.text(unescaped)
                if abs(searchMode) == 2 {
                    let hit = binarySearchLookup(
                        needle: effNeedle, values: values, matchMode: 0,
                        ascending: searchMode == 2, sameCategoryOnly: false, uses1904: uses1904
                    )
                    return .success(hit)
                }
                guard let key = LookupKey(scalar: effNeedle, uses1904: uses1904) else { return .success(nil) }
                return .success(searchMode >= 0 ? index.firstExact[key] : index.lastExact[key])
            }
            if matchMode == 2 {
                switch staticCoerceString(needle, uses1904: uses1904) {
                case .failure(let e): return .failure(e)
                case .success(let pat):
                    let atoms = CriteriaMatcher.compilePattern(pat)
                    let order = searchMode >= 0 ? Array(0..<values.count) : Array((0..<values.count).reversed())
                    for idx in order {
                        if values[idx] != .blank, case .success(let cs) = staticCoerceString(values[idx], uses1904: uses1904),
                           CriteriaMatcher.matchCompiledAtoms(text: cs, atoms: atoms) {
                            return .success(idx)
                        }
                    }
                    return .success(nil)
                }
            }
        }

        if matchMode == 0 && abs(searchMode) == 1 {
            if needle == .blank {
                return .success(searchMode >= 0 ? values.firstIndex(of: .blank) : values.lastIndex(of: .blank))
            }
            guard let key = LookupKey(scalar: needle, uses1904: uses1904) else { return .success(nil) }
            return .success(searchMode >= 0 ? index.firstExact[key] : index.lastExact[key])
        }

        if abs(searchMode) == 2 {
            return .success(binarySearchLookup(
                needle: needle, values: values, matchMode: matchMode,
                ascending: searchMode == 2, sameCategoryOnly: sameCategoryApprox, uses1904: uses1904
            ))
        }

        if needle != .blank, let key = LookupKey(scalar: needle, uses1904: uses1904),
           let exact = (searchMode >= 0 ? index.firstExact[key] : index.lastExact[key]) {
            return .success(exact)
        }
        var bestIdx: Int?, bestVal: ScalarValue?
        let needleCat = lookupCategory(needle)
        let order = searchMode >= 0 ? Array(0..<values.count) : Array((0..<values.count).reversed())
        for idx in order {
            let cand = values[idx], cat = lookupCategory(cand)
            if cat == 0 || (sameCategoryApprox && cat != needleCat) { continue }
            let ord = excelScalarOrdering(cand, needle, uses1904: uses1904)
            if ord == .orderedSame { return .success(idx) }
            if matchMode == -1 && ord == .orderedAscending {
                if bestVal == nil || excelScalarOrdering(cand, bestVal ?? .blank, uses1904: uses1904) == .orderedDescending {
                    bestVal = cand; bestIdx = idx
                }
            } else if matchMode == 1 && ord == .orderedDescending {
                if bestVal == nil || excelScalarOrdering(cand, bestVal ?? .blank, uses1904: uses1904) == .orderedAscending {
                    bestVal = cand; bestIdx = idx
                }
            }
        }
        return .success(bestIdx)
    }

    private static func binarySearchLookup(
        needle: ScalarValue,
        values: [ScalarValue],
        matchMode: Int,
        ascending: Bool,
        sameCategoryOnly: Bool,
        uses1904: Bool
    ) -> Int? {
        let needleCat = lookupCategory(needle)
        if sameCategoryOnly && needleCat == 0 { return nil }
        func ok(_ s: ScalarValue) -> Bool {
            let c = lookupCategory(s)
            return c != 0 && (!sameCategoryOnly || c == needleCat)
        }
        var lo = 0, hi = values.count - 1
        var exactHit: Int?, bestSmaller: Int?, bestLarger: Int?
        while lo <= hi {
            let mid = lo + (hi - lo) / 2
            var probe = mid, leftGap = mid, rightGap = mid
            if !ok(values[mid]) {
                var off = 1, found: Int?
                while mid - off >= lo || mid + off <= hi {
                    if mid - off >= lo { leftGap = mid - off; if ok(values[mid - off]) { found = mid - off; break } }
                    if mid + off <= hi { rightGap = mid + off; if ok(values[mid + off]) { found = mid + off; break } }
                    off += 1
                }
                guard let valid = found else { break }
                probe = valid
            }
            let ord = excelScalarOrdering(values[probe], needle, uses1904: uses1904)
            if ord == .orderedSame {
                exactHit = probe
                if sameCategoryOnly { lo = max(probe, rightGap) + 1 } else { hi = min(probe, leftGap) - 1 }
            } else if (ascending && ord == .orderedAscending) || (!ascending && ord == .orderedDescending) {
                if ascending { bestSmaller = probe } else { bestLarger = probe }
                lo = max(probe, rightGap) + 1
            } else {
                if ascending { bestLarger = probe } else { bestSmaller = probe }
                hi = min(probe, leftGap) - 1
            }
        }
        return exactHit ?? (matchMode == -1 ? bestSmaller : (matchMode == 1 ? bestLarger : nil))
    }

    private mutating func evalVHLookup(
        arguments: [FormulaAST],
        vertical: Bool,
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 3...4)
        let lookupVal = evaluateAST(arguments[0], context: context)
        let tableVal = evaluateAST(arguments[1], context: context)
        let targetIdx = try argInt(arguments, 2, context: context)
        let approx = try argBool(arguments, 3, default: true, context: context)
        guard targetIdx >= 1 else { throw .value }
        let uses1904 = workbook.uses1904DateSystem
        let mMode = approx ? -1 : 0, sMode = approx ? 2 : 1

        if case .reference(let ref) = tableVal, ref.areas.count == 1, let area = ref.areas.first, !area.is3D {
            let clamped = effectiveRange(for: area, onSheet: area.startSheetIndex)
            guard targetIdx <= (vertical ? clamped.columnCount : clamped.rowCount) else { throw .ref }
            let key = vertical
                ? VectorSliceKey(
                    sheetIndex: area.startSheetIndex, startRow: clamped.start.row, endRow: clamped.end.row,
                    startCol: clamped.start.column, endCol: clamped.start.column
                )
                : VectorSliceKey(
                    sheetIndex: area.startSheetIndex, startRow: clamped.start.row, endRow: clamped.start.row,
                    startCol: clamped.start.column, endCol: clamped.end.column
                )
            let lookupIdx = cachedLookupIndex(for: key)
            let lookupMat = valueToMatrix(lookupVal)
            let out: [[ScalarValue]] = lookupMat.map { row in
                row.map { needle in
                    switch Self.findInLookupIndex(
                        needle: needle, index: lookupIdx, matchMode: mMode, searchMode: sMode,
                        allowWildcardsInExact: !approx, sameCategoryApprox: approx, uses1904: uses1904
                    ) {
                    case .failure(let e): return .error(e)
                    case .success(nil): return .error(.na)
                    case .success(let hit?):
                        let addr = vertical
                            ? CellAddress(uncheckedRow: clamped.start.row + hit, column: clamped.start.column + targetIdx - 1)
                            : CellAddress(uncheckedRow: clamped.start.row + targetIdx - 1, column: clamped.start.column + hit)
                        let v = readSingleCell(sheetIndex: area.startSheetIndex, address: addr)
                        return v == .blank ? .number(0.0) : v
                    }
                }
            }
            return (out.count == 1 && out[0].count == 1) ? .scalar(out[0][0]) : .array(out)
        }

        let mat = valueToMatrix(tableVal)
        guard targetIdx <= (vertical ? mat[0].count : mat.count) else { throw .ref }
        let lookupIdx = Self.buildInMemoryLookupIndex(vertical ? mat.map { $0[0] } : mat[0], uses1904: uses1904)
        return liftUnary(lookupVal) { needle in
            switch Self.findInLookupIndex(
                needle: needle, index: lookupIdx, matchMode: mMode, searchMode: sMode,
                allowWildcardsInExact: !approx, sameCategoryApprox: approx, uses1904: uses1904
            ) {
            case .failure(let e): return .error(e)
            case .success(nil): return .error(.na)
            case .success(let hit?):
                let v = vertical ? mat[hit][targetIdx - 1] : mat[targetIdx - 1][hit]
                return v == .blank ? .number(0.0) : v
            }
        }
    }

    private mutating func evalXLookup(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 3...6)
        let lookupVal = evaluateAST(arguments[0], context: context)
        let lookupArrVal = evaluateAST(arguments[1], context: context)
        let returnArrVal = evaluateAST(arguments[2], context: context)
        let matchMode = try argInt(arguments, 4, default: 0, context: context)
        let searchMode = try argInt(arguments, 5, default: 1, context: context)
        guard [-1, 0, 1, 2].contains(matchMode), [-2, -1, 1, 2].contains(searchMode), !(matchMode == 2 && abs(searchMode) == 2),
              let (lookupIdx, isVert) = extract1DLookupIndex(from: lookupArrVal) else { throw .value }
        let lookupLen = lookupIdx.values.count
        let uses1904 = workbook.uses1904DateSystem
        let lookupMat = valueToMatrix(lookupVal)

        if lookupMat.count == 1 && lookupMat[0].count == 1 {
            let hitOpt: Int?
            switch Self.findInLookupIndex(
                needle: lookupMat[0][0], index: lookupIdx, matchMode: matchMode, searchMode: searchMode,
                allowWildcardsInExact: false, sameCategoryApprox: false, uses1904: uses1904
            ) {
            case .failure(let e): throw e
            case .success(let h): hitOpt = h
            }

            if case .reference(let ref) = returnArrVal, ref.areas.count == 1, let rArea = ref.areas.first, !rArea.is3D {
                let rc = effectiveRange(for: rArea, onSheet: rArea.startSheetIndex)
                let byRow: Bool
                if (isVert && rc.rowCount == lookupLen) || (rc.columnCount == 1 && rc.rowCount == lookupLen) {
                    byRow = true
                } else if (!isVert && rc.columnCount == lookupLen) || (rc.rowCount == 1 && rc.columnCount == lookupLen) {
                    byRow = false
                } else {
                    throw .value
                }
                guard let hit = hitOpt else {
                    if arguments.count >= 4 && arguments[3] != .omitted {
                        return evaluateAST(arguments[3], context: context)
                    }
                    return .scalar(.error(.na))
                }
                let sliced: CellRange
                if byRow {
                    sliced = CellRange(
                        uncheckedStart: CellAddress(uncheckedRow: rc.start.row + hit, column: rc.start.column),
                        end: CellAddress(uncheckedRow: rc.start.row + hit, column: rc.end.column)
                    )
                } else {
                    sliced = CellRange(
                        uncheckedStart: CellAddress(uncheckedRow: rc.start.row, column: rc.start.column + hit),
                        end: CellAddress(uncheckedRow: rc.end.row, column: rc.start.column + hit)
                    )
                }
                let outArea = ReferenceArea(startSheetIndex: rArea.startSheetIndex, endSheetIndex: rArea.startSheetIndex, rawRange: sliced)
                return .reference(EvaluatedReference(area: outArea))
            }

            let retMat = valueToMatrix(returnArrVal)
            let rRows = retMat.count, rCols = retMat[0].count
            let byRow: Bool
            if (isVert && rRows == lookupLen) || (rCols == 1 && rRows == lookupLen) {
                byRow = true
            } else if (!isVert && rCols == lookupLen) || (rRows == 1 && rCols == lookupLen) {
                byRow = false
            } else {
                throw .value
            }
            guard let hit = hitOpt else {
                return (arguments.count >= 4 && arguments[3] != .omitted) ? evaluateAST(arguments[3], context: context) : .scalar(.error(.na))
            }
            if byRow {
                let rowVals = retMat[hit].map { $0 == .blank ? ScalarValue.number(0.0) : $0 }
                return rowVals.count == 1 ? .scalar(rowVals[0]) : .array([rowVals])
            }
            let colVals = retMat.map { [$0[hit] == .blank ? ScalarValue.number(0.0) : $0[hit]] }
            return colVals.count == 1 ? .scalar(colVals[0][0]) : .array(colVals)
        }

        guard let (retIdx, _) = extract1DLookupIndex(from: returnArrVal), retIdx.values.count == lookupLen else { throw .value }
        let fb: ScalarValue = (arguments.count >= 4 && arguments[3] != .omitted) ? argScalar(arguments, 3, context: context) : .error(.na)
        return .array(lookupMat.map { row in
            row.map { needle in
                switch Self.findInLookupIndex(
                    needle: needle, index: lookupIdx, matchMode: matchMode, searchMode: searchMode,
                    allowWildcardsInExact: false, sameCategoryApprox: false, uses1904: uses1904
                ) {
                case .failure(let e): return .error(e)
                case .success(nil): return fb
                case .success(let hit?):
                    let v = retIdx.values[hit]
                    return v == .blank ? .number(0.0) : v
                }
            }
        })
    }

    private mutating func evalClassicLookup(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...3)
        let lookupVal = evaluateAST(arguments[0], context: context)
        let uses1904 = workbook.uses1904DateSystem
        let lookIdx: ColumnLookupIndex
        let resultValues: [ScalarValue]
        if arguments.count == 3 {
            guard let (lIdx, _) = extract1DLookupIndex(from: evaluateAST(arguments[1], context: context)),
                  let (rIdx, _) = extract1DLookupIndex(from: evaluateAST(arguments[2], context: context)) else { throw .na }
            lookIdx = lIdx; resultValues = rIdx.values
        } else {
            let mat = valueToMatrix(evaluateAST(arguments[1], context: context))
            let byCol = mat[0].count > mat.count
            lookIdx = Self.buildInMemoryLookupIndex(byCol ? mat[0] : mat.map { $0[0] }, uses1904: uses1904)
            resultValues = byCol ? mat[mat.count - 1] : mat.map { $0[mat[0].count - 1] }
        }
        return liftUnary(lookupVal) { needle in
            switch Self.findInLookupIndex(
                needle: needle, index: lookIdx, matchMode: -1, searchMode: 2,
                allowWildcardsInExact: false, sameCategoryApprox: true, uses1904: uses1904
            ) {
            case .failure(let e): return .error(e)
            case .success(nil): return .error(.na)
            case .success(let hit?):
                guard hit < resultValues.count else { return .error(.na) }
                return resultValues[hit] == .blank ? .number(0.0) : resultValues[hit]
            }
        }
    }

    private mutating func evalIndex(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...4)
        let targetVal = evaluateAST(arguments[0], context: context)
        if case .scalar(.error(let e)) = targetVal { throw e }
        let areaNum = try argInt(arguments, 3, default: 1, context: context)
        guard areaNum >= 1 else { throw .value }
        let rowMat = arguments[1] == .omitted ? [[ScalarValue.number(0.0)]] : valueToMatrix(evaluateAST(arguments[1], context: context))
        let hasCol = arguments.count >= 3 && arguments[2] != .omitted
        let colMat = hasCol ? valueToMatrix(evaluateAST(arguments[2], context: context)) : [[ScalarValue.number(0.0)]]

        func resolveIndexCoords(rNum: Int, cNum: Int, rCount: Int, cCount: Int) throws(ExcelError) -> (Int, Int) {
            guard rNum >= 0 && (!hasCol || cNum >= 0) else { throw .value }
            let effR = (!hasCol && rCount == 1 && rNum >= 1) ? 1 : rNum
            let effC = hasCol ? cNum : ((rCount == 1 && rNum >= 1) ? rNum : (cCount == 1 ? 1 : 0))
            guard effR <= rCount && effC <= cCount else { throw .ref }
            return (effR, effC)
        }

        if rowMat.count == 1 && rowMat[0].count == 1 && colMat.count == 1 && colMat[0].count == 1 {
            let rNum = try argInt(arguments, 1, default: 0, context: context)
            let cNum = hasCol ? try argInt(arguments, 2, default: 0, context: context) : 0
            if case .reference(let ref) = targetVal {
                guard areaNum <= ref.areas.count else { throw .ref }
                let area = ref.areas[areaNum - 1]
                guard !area.is3D else { throw .value }
                let norm = area.rawRange.normalized
                let (effR, effC) = try resolveIndexCoords(rNum: rNum, cNum: cNum, rCount: norm.rowCount, cCount: norm.columnCount)
                let rs = effR == 0 ? norm.start.row : (norm.start.row + effR - 1)
                let re = effR == 0 ? norm.end.row : rs
                let cs = effC == 0 ? norm.start.column : (norm.start.column + effC - 1)
                let ce = effC == 0 ? norm.end.column : cs
                return .reference(EvaluatedReference(area: ReferenceArea(
                    startSheetIndex: area.startSheetIndex, endSheetIndex: area.startSheetIndex,
                    rawRange: CellRange(uncheckedStart: CellAddress(uncheckedRow: rs, column: cs), end: CellAddress(uncheckedRow: re, column: ce))
                )))
            }
            guard areaNum == 1 else { throw .ref }
            let mat = valueToMatrix(targetVal)
            let (effR, effC) = try resolveIndexCoords(rNum: rNum, cNum: cNum, rCount: mat.count, cCount: mat[0].count)
            let rIndices = effR == 0 ? Array(0..<mat.count) : [effR - 1]
            let cIndices = effC == 0 ? Array(0..<mat[0].count) : [effC - 1]
            let sliced = rIndices.map { r in cIndices.map { c in mat[r][c] == .blank ? ScalarValue.number(0.0) : mat[r][c] } }
            return (sliced.count == 1 && sliced[0].count == 1) ? .scalar(sliced[0][0]) : .array(sliced)
        }

        let mat = valueToMatrix(targetVal)
        let uses1904 = workbook.uses1904DateSystem
        return liftBinary(.array(rowMat), .array(colMat)) { rS, cS in
            switch (Self.staticCoerceNumber(rS, uses1904: uses1904), Self.staticCoerceNumber(cS, uses1904: uses1904)) {
            case (.failure(let e), _): return .error(e)
            case (_, .failure(let e)): return .error(e)
            case (.success(let rd), .success(let cd)):
                do throws(ExcelError) {
                    let (effR, effC) = try resolveIndexCoords(rNum: Int(trunc(rd)), cNum: Int(trunc(cd)), rCount: mat.count, cCount: mat[0].count)
                    guard effR >= 1 && effC >= 1 else { return .error(.ref) }
                    let v = mat[effR - 1][effC - 1]
                    return v == .blank ? .number(0.0) : v
                } catch {
                    return .error(error)
                }
            }
        }
    }

    private mutating func evalOffset(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 3...5)
        let baseVal = evaluateAST(arguments[0], context: context)
        if case .scalar(.error(let e)) = baseVal { throw e }
        guard case .reference(let ref) = baseVal, ref.areas.count == 1, let area = ref.areas.first, !area.is3D else { throw .value }
        let dRows = try argInt(arguments, 1, context: context)
        let dCols = try argInt(arguments, 2, context: context)
        let norm = area.rawRange.normalized
        let h = (arguments.count >= 4 && arguments[3] != .omitted) ? try argInt(arguments, 3, context: context) : norm.rowCount
        let w = (arguments.count >= 5 && arguments[4] != .omitted) ? try argInt(arguments, 4, context: context) : norm.columnCount
        guard h != 0 && w != 0 else { throw .ref }
        let ar = norm.start.row + dRows, ac = norm.start.column + dCols
        let sr = h > 0 ? ar : (ar + h + 1), er = h > 0 ? (ar + h - 1) : ar
        let sc = w > 0 ? ac : (ac + w + 1), ec = w > 0 ? (ac + w - 1) : ac
        guard sr >= 1 && er <= CellAddress.maxRow && sc >= 1 && ec <= CellAddress.maxColumn else { throw .ref }
        return .reference(EvaluatedReference(area: ReferenceArea(
            startSheetIndex: area.startSheetIndex, endSheetIndex: area.startSheetIndex,
            rawRange: CellRange(uncheckedStart: CellAddress(uncheckedRow: sr, column: sc), end: CellAddress(uncheckedRow: er, column: ec))
        )))
    }

    private mutating func evalIndirect(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1...2)
        let refText = try argString(arguments, 0, context: context).trimmingCharacters(in: .whitespacesAndNewlines)
        let isA1 = try argBool(arguments, 1, default: true, context: context)
        guard !refText.isEmpty else { throw .ref }
        if !isA1 {
            guard let resolved = resolveR1C1Indirect(refText, context: context) else { throw .ref }
            return .reference(resolved)
        }
        switch parseCached(refText) {
        case .failure: throw .ref
        case .success(let ast):
            switch ast {
            case .cell, .columnRange, .rowRange, .named, .structuredReference, .spillRange, .binary(.range, _, _):
                let v = evaluateAST(ast, context: context)
                if case .scalar(.error) = v { throw .ref }
                return v
            default: throw .ref
            }
        }
    }

    private func resolveR1C1Indirect(_ raw: String, context: EvaluationContext) -> EvaluatedReference? {
        var sheetIdx = context.sheetIndex
        var body = raw
        if let bangIdx = raw.lastIndex(of: "!") {
            var sp = String(raw[..<bangIdx])
            if sp.hasPrefix("'") && sp.hasSuffix("'") && sp.count >= 2 {
                sp = String(sp.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
            }
            guard let sIdx = findSheetIndex(named: sp) else { return nil }
            sheetIdx = sIdx
            body = String(raw[raw.index(after: bangIdx)...])
        }
        let parts = body.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (1...2).contains(parts.count), let r1 = Self.parseSingleR1C1(parts[0], anchor: context.currentAddress) else { return nil }
        if parts.count == 2 {
            guard let r2 = Self.parseSingleR1C1(parts[1], anchor: context.currentAddress) else { return nil }
            return EvaluatedReference(area: ReferenceArea(startSheetIndex: sheetIdx, endSheetIndex: sheetIdx, rawRange: r1.boundingUnion(with: r2)))
        }
        return EvaluatedReference(area: ReferenceArea(startSheetIndex: sheetIdx, endSheetIndex: sheetIdx, rawRange: r1))
    }

    private static func parseSingleR1C1(_ token: String, anchor: CellAddress?) -> CellRange? {
        let chars = Array(token.trimmingCharacters(in: .whitespaces).uppercased())
        guard !chars.isEmpty else { return nil }
        var i = 0
        func parseAxis(_ prefix: Character, base: Int?, maxVal: Int) -> Int?? {
            guard i < chars.count && chars[i] == prefix else { return nil }
            i += 1
            if i < chars.count && chars[i] == "[" {
                i += 1
                var sign = 1
                if i < chars.count && (chars[i] == "-" || chars[i] == "+") { if chars[i] == "-" { sign = -1 }; i += 1 }
                let s = i
                while i < chars.count && chars[i].isNumber { i += 1 }
                guard i > s, i < chars.count && chars[i] == "]", let d = Int(String(chars[s..<i])), let b = base else { return .some(nil) }
                i += 1
                let v = b + sign * d
                return (1...maxVal).contains(v) ? .some(v) : .some(nil)
            }
            if i < chars.count && chars[i].isNumber {
                let s = i
                while i < chars.count && chars[i].isNumber { i += 1 }
                guard let v = Int(String(chars[s..<i])), (1...maxVal).contains(v) else { return .some(nil) }
                return .some(v)
            }
            return .some(base)
        }
        let rP = parseAxis("R", base: anchor?.row, maxVal: CellAddress.maxRow)
        let cP = parseAxis("C", base: anchor?.column, maxVal: CellAddress.maxColumn)
        guard i == chars.count else { return nil }
        switch (rP, cP) {
        case (.some(.some(let r)), .some(.some(let c))):
            let a = CellAddress(uncheckedRow: r, column: c)
            return CellRange(uncheckedStart: a, end: a)
        case (.some(.some(let r)), nil):
            return CellRange(uncheckedStart: CellAddress(uncheckedRow: r, column: 1), end: CellAddress(uncheckedRow: r, column: CellAddress.maxColumn))
        case (nil, .some(.some(let c))):
            return CellRange(uncheckedStart: CellAddress(uncheckedRow: 1, column: c), end: CellAddress(uncheckedRow: CellAddress.maxRow, column: c))
        default: return nil
        }
    }

    private static func formatSheetPrefix(_ sheetName: String) -> String {
        let needsQuotes = sheetName.isEmpty
            || sheetName.first?.isNumber == true
            || CellAddress.parseA1Cell(sheetName) != nil
            || sheetName.contains(where: { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == ".") })
        return needsQuotes ? "'\(sheetName.replacingOccurrences(of: "'", with: "''"))'" : sheetName
    }

    // MARK: - Dynamic Array Reshaping, Filtering & Sorting Helpers

    private mutating func evalFilter(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...3)
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        let incMat = valueToMatrix(evaluateAST(arguments[1], context: context))
        let rows = mat.count, cols = mat[0].count
        if incMat[0].count == 1 && incMat.count == rows {
            var kept: [[ScalarValue]] = []
            for r in 0..<rows {
                switch coerceToBoolean(incMat[r][0]) {
                case .failure(let e): throw e
                case .success(true): kept.append(mat[r].map { $0 == .blank ? .number(0.0) : $0 })
                case .success(false): break
                }
            }
            if kept.isEmpty {
                if arguments.count == 3 && arguments[2] != .omitted { return evaluateAST(arguments[2], context: context) }
                throw .calc
            }
            return (kept.count == 1 && kept[0].count == 1) ? .scalar(kept[0][0]) : .array(kept)
        }
        if incMat.count == 1 && incMat[0].count == cols {
            var keptCols: [Int] = []
            for c in 0..<cols {
                switch coerceToBoolean(incMat[0][c]) {
                case .failure(let e): throw e
                case .success(true): keptCols.append(c)
                case .success(false): break
                }
            }
            if keptCols.isEmpty {
                if arguments.count == 3 && arguments[2] != .omitted { return evaluateAST(arguments[2], context: context) }
                throw .calc
            }
            let out = mat.map { row in keptCols.map { c in row[c] == .blank ? ScalarValue.number(0.0) : row[c] } }
            return (out.count == 1 && out[0].count == 1) ? .scalar(out[0][0]) : .array(out)
        }
        throw .value
    }

    private mutating func evalSort(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1...4)
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        let byCol = try argBool(arguments, 3, default: false, context: context)
        let keySpan = byCol ? mat.count : mat[0].count
        let itemCount = byCol ? mat[0].count : mat.count

        var sortIndices = [1]
        if arguments.count >= 2 && arguments[1] != .omitted {
            let idxMat = valueToMatrix(evaluateAST(arguments[1], context: context))
            guard idxMat.count == 1 || idxMat[0].count == 1 else { throw .value }
            sortIndices = try idxMat.flatMap { $0 }.map { cell throws(ExcelError) in
                guard case .success(let d) = coerceToNumber(cell) else {
                    if case .failure(let e) = coerceToNumber(cell) { throw e }
                    throw .value
                }
                let k = Int(trunc(d))
                guard (1...keySpan).contains(k) else { throw .value }
                return k
            }
        }
        var sortOrders = [1]
        if arguments.count >= 3 && arguments[2] != .omitted {
            let ordMat = valueToMatrix(evaluateAST(arguments[2], context: context))
            guard ordMat.count == 1 || ordMat[0].count == 1 else { throw .value }
            sortOrders = try ordMat.flatMap { $0 }.map { cell throws(ExcelError) in
                guard case .success(let d) = coerceToNumber(cell) else {
                    if case .failure(let e) = coerceToNumber(cell) { throw e }
                    throw .value
                }
                let o = Int(trunc(d))
                guard o == 1 || o == -1 else { throw .value }
                return o
            }
        }
        guard sortOrders.count == 1 || sortOrders.count == sortIndices.count else { throw .value }
        let uses1904 = workbook.uses1904DateSystem
        var perm = Array(0..<itemCount)
        perm.sort { a, b in
            for (pos, sIdx) in sortIndices.enumerated() {
                let asc = (sortOrders.count == 1 ? sortOrders[0] : sortOrders[pos]) == 1
                let va = byCol ? mat[sIdx - 1][a] : mat[a][sIdx - 1]
                let vb = byCol ? mat[sIdx - 1][b] : mat[b][sIdx - 1]
                let cmp = Self.sortScalarCompare(va, vb, ascending: asc, uses1904: uses1904)
                if cmp != .orderedSame { return cmp == .orderedAscending }
            }
            return a < b
        }
        return Self.permuteMatrix(mat, perm: perm, byColumns: byCol)
    }

    private mutating func evalSortBy(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        guard arguments.count >= 2 else { throw .value }
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        let rows = mat.count, cols = mat[0].count
        let k1 = valueToMatrix(evaluateAST(arguments[1], context: context))
        let byCol: Bool
        if k1[0].count == 1 && k1.count == rows {
            byCol = false
        } else if k1.count == 1 && k1[0].count == cols {
            byCol = true
        } else {
            throw .value
        }

        let itemCount = byCol ? cols : rows
        var specs: [(keys: [ScalarValue], asc: Bool)] = []
        var i = 1
        while i < arguments.count {
            let km = (i == 1) ? k1 : valueToMatrix(evaluateAST(arguments[i], context: context))
            let vec: [ScalarValue]
            if !byCol {
                guard km[0].count == 1 && km.count == itemCount else { throw .value }
                vec = km.map { $0[0] }
            } else {
                guard km.count == 1 && km[0].count == itemCount else { throw .value }
                vec = km[0]
            }
            var asc = true
            if i + 1 < arguments.count {
                if arguments[i + 1] != .omitted {
                    let ord = try argInt(arguments, i + 1, context: context)
                    guard ord == 1 || ord == -1 else { throw .value }
                    asc = (ord == 1)
                }
                i += 2
            } else {
                i += 1
            }
            specs.append((vec, asc))
        }
        let uses1904 = workbook.uses1904DateSystem
        var perm = Array(0..<itemCount)
        perm.sort { a, b in
            for sp in specs {
                let cmp = Self.sortScalarCompare(sp.keys[a], sp.keys[b], ascending: sp.asc, uses1904: uses1904)
                if cmp != .orderedSame { return cmp == .orderedAscending }
            }
            return a < b
        }
        return Self.permuteMatrix(mat, perm: perm, byColumns: byCol)
    }

    private static func sortScalarCompare(_ a: ScalarValue, _ b: ScalarValue, ascending: Bool, uses1904: Bool) -> ComparisonResult {
        if a == .blank && b == .blank { return .orderedSame }
        if a == .blank { return .orderedDescending }
        if b == .blank { return .orderedAscending }
        let ord = excelScalarOrdering(a, b, uses1904: uses1904)
        return (ord == .orderedSame || ascending) ? ord : (ord == .orderedAscending ? .orderedDescending : .orderedAscending)
    }

    private static func permuteMatrix(_ mat: [[ScalarValue]], perm: [Int], byColumns: Bool) -> FormulaValue {
        let out: [[ScalarValue]] = !byColumns
            ? perm.map { r in mat[r].map { $0 == .blank ? ScalarValue.number(0.0) : $0 } }
            : mat.map { row in perm.map { c in row[c] == .blank ? ScalarValue.number(0.0) : row[c] } }
        return (out.count == 1 && out[0].count == 1) ? .scalar(out[0][0]) : .array(out)
    }

    private mutating func evalUnique(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1...3)
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        let byCol = try argBool(arguments, 1, default: false, context: context)
        let exactlyOnce = try argBool(arguments, 2, default: false, context: context)
        let uses1904 = workbook.uses1904DateSystem
        struct SliceKey: Hashable { let elements: [LookupKey?] }
        let itemCount = byCol ? mat[0].count : mat.count
        var counts: [SliceKey: Int] = [:], ordered: [Int] = [], keys: [SliceKey] = []
        for idx in 0..<itemCount {
            let slice = byCol ? mat.map { $0[idx] } : mat[idx]
            let sk = SliceKey(elements: slice.map {
                if case .error(let e) = $0 { return .text("__ERR__\(e.rawValue)") }
                return LookupKey(scalar: $0, uses1904: uses1904)
            })
            keys.append(sk)
            if counts[sk, default: 0] == 0 { ordered.append(idx) }
            counts[sk, default: 0] += 1
        }
        let kept = exactlyOnce ? ordered.filter { counts[keys[$0]] == 1 } : ordered
        guard !kept.isEmpty else { throw .calc }
        return Self.permuteMatrix(mat, perm: kept, byColumns: byCol)
    }

    private mutating func evalTakeDrop(arguments: [FormulaAST], isTake: Bool, context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...3)
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        let rows = mat.count, cols = mat[0].count
        let hasR = arguments[1] != .omitted, hasC = arguments.count >= 3 && arguments[2] != .omitted
        guard hasR || hasC else { throw .value }
        let rp = hasR ? try argInt(arguments, 1, context: context) : (isTake ? rows : 0)
        let cp = hasC ? try argInt(arguments, 2, context: context) : (isTake ? cols : 0)
        let rr: Range<Int>, cr: Range<Int>
        if isTake {
            if (hasR && rp == 0) || (hasC && cp == 0) { throw .calc }
            rr = rp >= 0 ? 0..<min(rows, rp) : max(0, rows + rp)..<rows
            cr = cp >= 0 ? 0..<min(cols, cp) : max(0, cols + cp)..<cols
        } else {
            if abs(rp) >= rows || abs(cp) >= cols { throw .calc }
            rr = rp >= 0 ? rp..<rows : 0..<(rows + rp)
            cr = cp >= 0 ? cp..<cols : 0..<(cols + cp)
        }
        guard !rr.isEmpty && !cr.isEmpty else { throw .calc }
        let out = rr.map { r in cr.map { c in mat[r][c] == .blank ? ScalarValue.number(0.0) : mat[r][c] } }
        return (out.count == 1 && out[0].count == 1) ? .scalar(out[0][0]) : .array(out)
    }

    private mutating func evalStack(arguments: [FormulaAST], horizontal: Bool, context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        let matrices = arguments.filter { $0 != .omitted }.map { valueToMatrix(evaluateAST($0, context: context)) }
        guard !matrices.isEmpty else { throw .value }
        let maxR = matrices.map(\.count).max() ?? 1, maxC = matrices.map { $0[0].count }.max() ?? 1
        if horizontal {
            var out = Array(repeating: [ScalarValue](), count: maxR)
            for m in matrices {
                let mc = m[0].count
                for r in 0..<maxR {
                    if r < m.count {
                        out[r].append(contentsOf: m[r].map { $0 == .blank ? .number(0.0) : $0 })
                    } else {
                        out[r].append(contentsOf: repeatElement(ScalarValue.error(.na), count: mc))
                    }
                }
            }
            return (out.count == 1 && out[0].count == 1) ? .scalar(out[0][0]) : .array(out)
        }
        var out: [[ScalarValue]] = []
        for m in matrices {
            for row in m {
                var p = row.map { $0 == .blank ? ScalarValue.number(0.0) : $0 }
                if p.count < maxC { p.append(contentsOf: repeatElement(.error(.na), count: maxC - p.count)) }
                out.append(p)
            }
        }
        return (out.count == 1 && out[0].count == 1) ? .scalar(out[0][0]) : .array(out)
    }

    private mutating func evalChooseSlices(arguments: [FormulaAST], byColumns: Bool, context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        guard arguments.count >= 2 else { throw .value }
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        let span = byColumns ? mat[0].count : mat.count
        var selected: [Int] = []
        for idx in 1..<arguments.count {
            guard arguments[idx] != .omitted else { throw .value }
            let im = valueToMatrix(evaluateAST(arguments[idx], context: context))
            guard im.count == 1 || im[0].count == 1 else { throw .value }
            for cell in im.flatMap({ $0 }) {
                switch coerceToNumber(cell) {
                case .failure(let e): throw e
                case .success(let d):
                    let raw = Int(trunc(d))
                    guard raw != 0 && abs(raw) <= span else { throw .value }
                    selected.append(raw > 0 ? (raw - 1) : (span + raw))
                }
            }
        }
        guard !selected.isEmpty else { throw .value }
        return Self.permuteMatrix(mat, perm: selected, byColumns: byColumns)
    }

    private mutating func evalToVector(arguments: [FormulaAST], asColumn: Bool, context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1...3)
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        let ignore = try argInt(arguments, 1, default: 0, context: context)
        let byCol = try argBool(arguments, 2, default: false, context: context)
        guard (0...3).contains(ignore) else { throw .value }
        let dropBlank = (ignore & 1) != 0, dropErr = (ignore & 2) != 0
        var flat: [ScalarValue] = []
        let rows = mat.count, cols = mat[0].count
        for outer in 0..<(byCol ? cols : rows) {
            for inner in 0..<(byCol ? rows : cols) {
                let v = byCol ? mat[inner][outer] : mat[outer][inner]
                if v == .blank { if !dropBlank { flat.append(.number(0.0)) }; continue }
                if dropErr, case .error = v { continue }
                flat.append(v)
            }
        }
        guard !flat.isEmpty else { throw .calc }
        if flat.count == 1 { return .scalar(flat[0]) }
        return asColumn ? .array(flat.map { [$0] }) : .array([flat])
    }

    private mutating func evalWrapVector(arguments: [FormulaAST], byRows: Bool, context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...3)
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        guard mat.count == 1 || mat[0].count == 1 else { throw .value }
        let wc = try argInt(arguments, 1, context: context)
        guard wc >= 1 else { throw .num }
        let pad: ScalarValue = (arguments.count == 3 && arguments[2] != .omitted) ? argScalar(arguments, 2, context: context) : .error(.na)
        let vec = (mat.count == 1 ? mat[0] : mat.map { $0[0] }).map { $0 == .blank ? ScalarValue.number(0.0) : $0 }
        let tracks = (vec.count + wc - 1) / wc
        var out = byRows
            ? Array(repeating: Array(repeating: pad, count: wc), count: tracks)
            : Array(repeating: Array(repeating: pad, count: tracks), count: wc)
        for (i, v) in vec.enumerated() {
            if byRows { out[i / wc][i % wc] = v } else { out[i % wc][i / wc] = v }
        }
        return (out.count == 1 && out[0].count == 1) ? .scalar(out[0][0]) : .array(out)
    }

    private mutating func evalExpand(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...4)
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        let sr = mat.count, sc = mat[0].count
        let tr = arguments[1] == .omitted ? sr : try argInt(arguments, 1, context: context)
        let tc = (arguments.count >= 3 && arguments[2] != .omitted) ? try argInt(arguments, 2, context: context) : sc
        guard tr >= sr && tc >= sc else { throw .value }
        let pad: ScalarValue = (arguments.count == 4 && arguments[3] != .omitted) ? argScalar(arguments, 3, context: context) : .error(.na)
        var out = Array(repeating: Array(repeating: pad, count: tc), count: tr)
        for r in 0..<sr { for c in 0..<sc { out[r][c] = mat[r][c] == .blank ? .number(0.0) : mat[r][c] } }
        return (out.count == 1 && out[0].count == 1) ? .scalar(out[0][0]) : .array(out)
    }
}

// MARK: - 6. Text Functions (Array-Broadcasted & Unified with SpreadsheetFormat)

extension FormulaEvaluationEngine {
    mutating func evaluateTextFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        let uses1904 = workbook.uses1904DateSystem
        switch name {
        case "LEN", "LENB":
            return try liftUnaryString(arguments, context: context) { .number(Double($0.count)) }
        case "LOWER":
            return try liftUnaryString(arguments, context: context) { .text($0.lowercased()) }
        case "UPPER":
            return try liftUnaryString(arguments, context: context) { .text($0.uppercased()) }
        case "PROPER":
            return try liftUnaryString(arguments, context: context) { str in
                var out = "", cap = true
                out.reserveCapacity(str.count)
                for ch in str {
                    if ch.isLetter {
                        out.append(cap ? ch.uppercased() : ch.lowercased()); cap = false
                    } else {
                        out.append(ch); cap = true
                    }
                }
                return .text(out)
            }
        case "TRIM":
            return try liftUnaryString(arguments, context: context) { str in
                var out = "", inSpace = true
                out.reserveCapacity(str.count)
                for ch in str {
                    if ch == " " {
                        if !inSpace { out.append(" "); inSpace = true }
                    } else {
                        out.append(ch); inSpace = false
                    }
                }
                if out.last == " " { out.removeLast() }
                return .text(out)
            }
        case "CLEAN":
            return try liftUnaryString(arguments, context: context) { str in
                var u = String.UnicodeScalarView()
                for s in str.unicodeScalars where s.value >= 32 { u.append(s) }
                return .text(String(u))
            }
        case "CODE", "UNICODE":
            return try liftUnaryString(arguments, context: context) { str throws(ExcelError) in
                guard let first = str.unicodeScalars.first else { throw .value }
                return .number(Double(first.value))
            }
        case "CHAR", "UNICHAR":
            let limit = (name == "CHAR") ? 255 : 0x10FFFF
            return try liftArgs(arguments, arity: 1...1, context: context) { a throws(ExcelError) in
                let code = try a.int(0)
                guard (1...limit).contains(code), let scalar = UnicodeScalar(code) else { throw .value }
                return .text(String(scalar))
            }
        case "VALUE":
            return try liftArgs(arguments, arity: 1...1, context: context) { a throws(ExcelError) in
                if case .boolean = a.values[0] { throw .value }
                return .number(try a.num(0))
            }
        case "LEFT", "LEFTB", "RIGHT", "RIGHTB":
            let isLeft = name.hasPrefix("LEFT")
            return try liftArgs(arguments, arity: 1...2, defaults: [1: .number(1)], context: context) { a throws(ExcelError) in
                let s = try a.str(0), n = try a.int(1)
                guard n >= 0 else { throw .value }
                return .text(isLeft ? String(s.prefix(n)) : String(s.suffix(n)))
            }
        case "MID", "MIDB":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let s = try a.str(0), start = try a.int(1), count = try a.int(2)
                guard start >= 1 && count >= 0 else { throw .value }
                if start > s.count || count == 0 { return .text("") }
                let sIdx = s.index(s.startIndex, offsetBy: start - 1)
                let eIdx = s.index(sIdx, offsetBy: min(count, s.count - start + 1))
                return .text(String(s[sIdx..<eIdx]))
            }
        case "REPT":
            return try liftArgs(arguments, arity: 2...2, context: context) { a throws(ExcelError) in
                let s = try a.str(0), times = try a.int(1)
                guard times >= 0 && s.count * max(0, times) <= 32_767 else { throw .value }
                return .text(String(repeating: s, count: times))
            }
        case "EXACT":
            return try liftArgs(arguments, arity: 2...2, context: context) { a throws(ExcelError) in
                .boolean(try a.str(0) == (try a.str(1)))
            }
        case "FIND", "FINDB", "SEARCH", "SEARCHB":
            let isWildcard = name.hasPrefix("SEARCH")
            return try liftArgs(arguments, arity: 2...3, defaults: [2: .number(1)], context: context) { a throws(ExcelError) in
                let findStr = try a.str(0), withinStr = try a.str(1), start = try a.int(2)
                guard start >= 1 && start <= withinStr.count + 1 else { throw .value }
                if isWildcard {
                    guard let pos = CriteriaMatcher.wildcardSearchSubstring(findPattern: findStr, withinText: withinStr, startOneBased: start) else {
                        throw .value
                    }
                    return .number(Double(pos))
                }
                if findStr.isEmpty { return .number(Double(start)) }
                guard start <= withinStr.count else { throw .value }
                let from = withinStr.index(withinStr.startIndex, offsetBy: start - 1)
                guard let rng = withinStr.range(of: findStr, range: from..<withinStr.endIndex) else { throw .value }
                return .number(Double(withinStr.distance(from: withinStr.startIndex, to: rng.lowerBound) + 1))
            }
        case "SUBSTITUTE":
            let hasInst = arguments.count == 4 && arguments[3] != .omitted
            return try liftArgs(arguments, arity: 3...4, defaults: [3: .number(0)], context: context) { a throws(ExcelError) in
                let text = try a.str(0), oldStr = try a.str(1), newStr = try a.str(2)
                if hasInst {
                    let target = try a.int(3)
                    guard target >= 1 else { throw .value }
                    if oldStr.isEmpty { return .text(text) }
                    var cur = text.startIndex, seen = 0
                    while let rng = text.range(of: oldStr, range: cur..<text.endIndex) {
                        seen += 1
                        if seen == target {
                            var out = text; out.replaceSubrange(rng, with: newStr); return .text(out)
                        }
                        cur = rng.upperBound
                    }
                    return .text(text)
                }
                return .text(oldStr.isEmpty ? text : text.replacingOccurrences(of: oldStr, with: newStr))
            }
        case "REPLACE", "REPLACEB":
            return try liftArgs(arguments, arity: 4...4, context: context) { a throws(ExcelError) in
                let oldStr = try a.str(0), start = try a.int(1), count = try a.int(2), newStr = try a.str(3)
                guard start >= 1 && count >= 0 else { throw .value }
                let chars = Array(oldStr), s0 = min(chars.count, start - 1), e0 = min(chars.count, s0 + count)
                return .text(String(chars[..<s0]) + newStr + String(chars[e0...]))
            }
        case "CONCAT", "CONCATENATE":
            guard !arguments.isEmpty else { throw .value }
            var acc = ""
            if name == "CONCATENATE" {
                for idx in arguments.indices { acc += try argString(arguments, idx, context: context) }
            } else {
                for s in collectAllScalars(arguments: arguments, context: context, clampToUsedBounds: true) {
                    switch coerceToString(s) {
                    case .failure(let e): throw e
                    case .success(let p): acc += p
                    }
                }
            }
            return .scalar(.text(acc))
        case "TEXTJOIN":
            guard arguments.count >= 3 else { throw .value }
            var delims = try extractDelimiters(arguments[0], context: context)
            if delims.isEmpty { delims = [""] }
            let ignoreEmpty = try argBool(arguments, 1, context: context)
            let items = collectAllScalars(arguments: Array(arguments.dropFirst(2)), context: context, clampToUsedBounds: ignoreEmpty)
            var pieces: [String] = []
            for item in items {
                if ignoreEmpty && item == .blank { continue }
                switch coerceToString(item) {
                case .failure(let e): throw e
                case .success(let s): if !(ignoreEmpty && s.isEmpty) { pieces.append(s) }
                }
            }
            var out = ""
            for (i, p) in pieces.enumerated() {
                if i > 0 { out += delims[(i - 1) % delims.count] }
                out += p
            }
            return .scalar(.text(out))
        case "TEXT":
            let hook = options.textFormatter
            return try liftArgs(arguments, arity: 2...2, context: context) { a throws(ExcelError) in
                if case .error(let e) = a.values[0] { throw e }
                let code = try a.str(1)
                if let formatted = hook?(a.values[0], code, uses1904) { return .text(formatted) }
                let sv: SpreadsheetValue = switch a.values[0] {
                case .blank: .number(0)
                case .number(let n): .number(n)
                case .text(let s): .text(s)
                case .boolean(let b): .boolean(b)
                case .date(let d): .number(SpreadsheetFormat.serial(d, epoch1904: uses1904))
                case .error(let e): .error(e.rawValue)
                }
                return .text(SpreadsheetFormat.formatValue(sv, formatCode: code, epoch1904: uses1904).text)
            }
        case "DOLLAR":
            return try liftArgs(arguments, arity: 1...2, defaults: [1: .number(2)], context: context) { a throws(ExcelError) in
                let num = try a.num(0), dec = min(127, max(-127, try a.int(1)))
                let rounded = ExcelMathHelpers.roundHalfAwayFromZero(num, digits: dec)
                let suffix = dec > 0 ? ".\(String(repeating: "0", count: dec))" : ""
                let fmt = "$#,##0\(suffix);($#,##0\(suffix))"
                return .text(SpreadsheetFormat.formatValue(.number(rounded), formatCode: fmt, epoch1904: uses1904).text)
            }
        case "FIXED":
            return try liftArgs(arguments, arity: 1...3, defaults: [1: .number(2), 2: .boolean(false)], context: context) { a throws(ExcelError) in
                let num = try a.num(0), dec = min(127, max(-127, try a.int(1))), noCommas = try a.bool(2)
                let rounded = ExcelMathHelpers.roundHalfAwayFromZero(num, digits: dec)
                let baseFmt = noCommas ? "0" : "#,##0"
                let fmt = dec > 0 ? "\(baseFmt).\(String(repeating: "0", count: dec))" : baseFmt
                return .text(SpreadsheetFormat.formatValue(.number(rounded), formatCode: fmt, epoch1904: uses1904).text)
            }
        case "NUMBERVALUE":
            return try liftArgs(arguments, arity: 1...3, defaults: [1: .text("."), 2: .text(",")], context: context) { a throws(ExcelError) in
                let raw = try a.str(0), decStr = try a.str(1), grpStr = try a.str(2)
                let hasValidGrp = arguments.count < 3 || arguments[2] == .omitted || !grpStr.isEmpty
                guard let decCh = decStr.first, hasValidGrp else { throw .value }
                let grpCh = grpStr.first
                if grpCh == decCh { throw .value }
                var cleaned = raw.filter { !$0.isWhitespace }
                if cleaned.isEmpty { return .number(0.0) }
                var pct = 0
                while cleaned.last == "%" { cleaned.removeLast(); pct += 1 }
                if let grpCh {
                    if let dp = cleaned.firstIndex(of: decCh), cleaned[dp...].contains(grpCh) { throw .value }
                    cleaned.removeAll { $0 == grpCh }
                }
                if decCh != "." {
                    var dots = 0
                    cleaned = String(cleaned.map { ch in if ch == decCh { dots += 1; return "." } else { return ch } })
                    if dots > 1 { throw .value }
                }
                guard let parsed = Double(cleaned), parsed.isFinite else { throw .value }
                let scaled = pct == 0 ? parsed : (parsed / pow(100.0, Double(pct)))
                guard scaled.isFinite else { throw .num }
                return .number(scaled)
            }
        case "TEXTBEFORE", "TEXTAFTER":
            return try evalTextBeforeAfter(arguments: arguments, isBefore: name == "TEXTBEFORE", context: context)
        case "TEXTSPLIT":
            return try evalTextSplit(arguments: arguments, context: context)
        case "VALUETOTEXT":
            return try liftArgs(arguments, arity: 1...2, defaults: [1: .number(0)], context: context) { a throws(ExcelError) in
                if case .error(let e) = a.values[1] { throw e }
                let fmt: Int
                switch FormulaEvaluationEngine.staticCoerceNumber(a.values[1], uses1904: uses1904) {
                case .failure(let e): throw e
                case .success(let d): fmt = Int(trunc(d))
                }
                guard fmt == 0 || fmt == 1 else { throw .value }
                return .text(Self.formatValueToText(a.values[0], strict: fmt == 1, uses1904: uses1904))
            }
        case "ARRAYTOTEXT":
            try requireArgs(arguments, 1...2)
            let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
            let fmt = try argInt(arguments, 1, default: 0, context: context)
            guard fmt == 0 || fmt == 1 else { throw .value }
            if fmt == 0 {
                let items = mat.flatMap { $0.map { Self.formatValueToText($0, strict: false, uses1904: uses1904) } }
                return .scalar(.text(items.joined(separator: ", ")))
            }
            let rows = mat.map { row in
                row.map { $0 == .blank ? "\"\"" : Self.formatValueToText($0, strict: true, uses1904: uses1904) }.joined(separator: ",")
            }
            return .scalar(.text("{\(rows.joined(separator: ";"))}"))
        default:
            return nil
        }
    }

    private static func formatValueToText(_ scalar: ScalarValue, strict: Bool, uses1904: Bool) -> String {
        switch scalar {
        case .blank: return ""
        case .text(let s): return strict ? "\"\(s.replacingOccurrences(of: "\"", with: "\"\""))\"" : s
        case .number(let n): return n.isFinite ? SpreadsheetFormat.canonicalNumberString(n) : ExcelError.num.rawValue
        case .date(let d): return SpreadsheetFormat.canonicalNumberString(ExcelDateConverter.dateToSerial(d, uses1904: uses1904))
        case .boolean(let b): return b ? "TRUE" : "FALSE"
        case .error(let e): return e.rawValue
        }
    }

    private mutating func extractDelimiters(_ ast: FormulaAST, context: EvaluationContext) throws(ExcelError) -> [String] {
        try valueToMatrix(evaluateAST(ast, context: context)).flatMap { $0 }.map { cell throws(ExcelError) in
            switch coerceToString(cell) {
            case .failure(let e): throw e
            case .success(let s): return s
            }
        }
    }

    private mutating func evalTextBeforeAfter(
        arguments: [FormulaAST],
        isBefore: Bool,
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...6)
        let text = try argString(arguments, 0, context: context)
        if arguments[1] == .omitted { throw .value }
        let delims = try extractDelimiters(arguments[1], context: context)
        let inst = try argInt(arguments, 2, default: 1, context: context)
        let matchMode = try argInt(arguments, 3, default: 0, context: context)
        let matchEnd = try argInt(arguments, 4, default: 0, context: context)
        guard inst != 0, (0...1).contains(matchMode), (0...1).contains(matchEnd) else { throw .value }
        if delims.contains("") {
            return .scalar(.text((inst > 0) == isBefore ? "" : text))
        }
        let opts: String.CompareOptions = matchMode == 1 ? [.caseInsensitive] : []
        var matches: [Range<String.Index>] = []
        var cursor = text.startIndex
        let activeDelims = delims.filter { !$0.isEmpty }
        while cursor < text.endIndex, !activeDelims.isEmpty {
            var best: Range<String.Index>?
            for d in activeDelims {
                if let r = text.range(of: d, options: opts, range: cursor..<text.endIndex) {
                    if let b = best {
                        let rLen = text.distance(from: r.lowerBound, to: r.upperBound)
                        let bLen = text.distance(from: b.lowerBound, to: b.upperBound)
                        if r.lowerBound < b.lowerBound || (r.lowerBound == b.lowerBound && rLen > bLen) {
                            best = r
                        }
                    } else {
                        best = r
                    }
                }
            }
            guard let hit = best else { break }
            matches.append(hit); cursor = hit.upperBound
        }
        let targetIdx = inst > 0 ? (inst - 1) : (matches.count + inst)
        if targetIdx >= 0 && targetIdx < matches.count {
            let hit = matches[targetIdx]
            return .scalar(.text(isBefore ? String(text[..<hit.lowerBound]) : String(text[hit.upperBound...])))
        }
        if matchEnd == 1 && abs(inst) == matches.count + 1 {
            return .scalar(.text((inst > 0) == isBefore ? text : ""))
        }
        if arguments.count == 6 && arguments[5] != .omitted { return evaluateAST(arguments[5], context: context) }
        throw .na
    }

    private mutating func evalTextSplit(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...6)
        let text = try argString(arguments, 0, context: context)
        let hasCol = arguments[1] != .omitted, hasRow = arguments.count >= 3 && arguments[2] != .omitted
        guard hasCol || hasRow else { throw .value }
        let colDelims = hasCol ? try extractDelimiters(arguments[1], context: context).filter { !$0.isEmpty } : []
        let rowDelims = hasRow ? try extractDelimiters(arguments[2], context: context).filter { !$0.isEmpty } : []
        let ignoreEmpty = try argBool(arguments, 3, default: false, context: context)
        let matchMode = try argInt(arguments, 4, default: 0, context: context)
        guard (0...1).contains(matchMode) else { throw .value }
        let pad: ScalarValue = (arguments.count == 6 && arguments[5] != .omitted) ? argScalar(arguments, 5, context: context) : .error(.na)
        let opts: String.CompareOptions = matchMode == 1 ? [.caseInsensitive] : []

        func splitBy(_ input: String, delims: [String]) -> [String] {
            guard !delims.isEmpty else { return [input] }
            var parts: [String] = [], seg = input.startIndex
            while seg <= input.endIndex {
                var best: Range<String.Index>?
                for d in delims {
                    if let r = input.range(of: d, options: opts, range: seg..<input.endIndex),
                       best == nil || r.lowerBound < (best?.lowerBound ?? input.endIndex) { best = r }
                }
                guard let hit = best else {
                    let tail = String(input[seg..<input.endIndex])
                    if !(ignoreEmpty && tail.isEmpty) { parts.append(tail) }
                    break
                }
                let piece = String(input[seg..<hit.lowerBound])
                if !(ignoreEmpty && piece.isEmpty) { parts.append(piece) }
                seg = hit.upperBound
            }
            return parts
        }

        var grid: [[ScalarValue]] = [], maxCols = 0
        for rowStr in (hasRow ? splitBy(text, delims: rowDelims) : [text]) {
            let cols = hasCol ? splitBy(rowStr, delims: colDelims) : [rowStr]
            if ignoreEmpty && cols.isEmpty { continue }
            maxCols = max(maxCols, cols.count)
            grid.append(cols.map(ScalarValue.text))
        }
        guard !grid.isEmpty && maxCols > 0 else { throw .calc }
        for r in grid.indices where grid[r].count < maxCols {
            grid[r].append(contentsOf: repeatElement(pad, count: maxCols - grid[r].count))
        }
        return (grid.count == 1 && maxCols == 1) ? .scalar(grid[0][0]) : .array(grid)
    }
}

// MARK: - 7. Date & Time Functions (O(1) Civil Math, 1900 Leap-Year Accurate & Array-Broadcasted)

extension FormulaEvaluationEngine {
    mutating func evaluateDateTimeFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        let uses1904 = workbook.uses1904DateSystem
        switch name {
        case "TODAY", "NOW":
            try requireArgs(arguments, 0)
            let s = ExcelDateConverter.dateToSerial(options.nowProvider(), uses1904: uses1904)
            return .scalar(.number(name == "TODAY" ? floor(s) : s))

        case "DATE":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                switch ExcelDateConverter.makeSerial(year: try a.int(0), month: try a.int(1), day: try a.int(2), uses1904: uses1904) {
                case .success(let s): return .number(s)
                case .failure(let e): throw e
                }
            }

        case "TIME":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let h = try a.int(0), m = try a.int(1), s = try a.int(2)
                guard h <= 32_767 && m <= 32_767 && s <= 32_767 else { throw .num }
                let total = h * 3600 + m * 60 + s
                guard total >= 0 else { throw .num }
                return .number(Double(total % 86_400) / 86_400.0)
            }

        case "DATEVALUE", "TIMEVALUE":
            let isDate = (name == "DATEVALUE")
            return try liftArgs(arguments, arity: 1...1, context: context) { a throws(ExcelError) in
                if case .error(let e) = a.values[0] { throw e }
                guard case .text(let str) = a.values[0] else { throw .value }
                if isDate {
                    guard let s = ExcelDateConverter.parseDateString(str, uses1904: uses1904) else { throw .value }
                    return .number(floor(s))
                }
                if let tf = ExcelDateConverter.parseTimeString(str) { return .number(tf - floor(tf)) }
                if let ds = ExcelDateConverter.parseDateString(str, uses1904: uses1904) { return .number(ds - floor(ds)) }
                throw .value
            }

        case "YEAR", "MONTH", "DAY", "HOUR", "MINUTE", "SECOND":
            return try liftArgs(arguments, arity: 1...1, context: context) { a throws(ExcelError) in
                switch ExcelDateConverter.components(fromSerial: try a.date(0), uses1904: uses1904) {
                case .failure(let e): throw e
                case .success(let p):
                    let v = switch name {
                    case "YEAR": p.year
                    case "MONTH": p.month
                    case "DAY": p.day
                    case "HOUR": p.hour
                    case "MINUTE": p.minute
                    default: p.second
                    }
                    return .number(Double(v))
                }
            }

        case "WEEKDAY":
            return try liftArgs(arguments, arity: 1...2, defaults: [1: .number(1)], context: context) { a throws(ExcelError) in
                let serial = try a.date(0), rt = try a.int(1)
                guard serial >= 0 else { throw .num }
                let dow = Self.excelDayOfWeek0Sun(serial: serial, uses1904: uses1904)
                switch rt {
                case 1: return .number(Double(dow + 1))
                case 2: return .number(Double(((dow + 6) % 7) + 1))
                case 3: return .number(Double((dow + 6) % 7))
                case 11...17: return .number(Double(((dow - ((rt - 10) % 7) + 7) % 7) + 1))
                default: throw .num
                }
            }

        case "ISOWEEKNUM":
            return try liftArgs(arguments, arity: 1...1, context: context) { a throws(ExcelError) in
                .number(Double(try Self.isoWeekNumber(serial: try a.date(0), uses1904: uses1904)))
            }

        case "WEEKNUM":
            return try liftArgs(arguments, arity: 1...2, defaults: [1: .number(1)], context: context) { a throws(ExcelError) in
                let serial = try a.date(0), rt = try a.int(1)
                if rt == 21 { return .number(Double(try Self.isoWeekNumber(serial: serial, uses1904: uses1904))) }
                let ws0: Int = switch rt {
                case 1, 17: 0
                case 2, 11: 1
                case 12...16: rt - 10
                default: throw ExcelError.num
                }
                guard case .success(let p) = ExcelDateConverter.components(fromSerial: serial, uses1904: uses1904),
                      case .success(let jan1) = ExcelDateConverter.makeSerial(year: p.year, month: 1, day: 1, uses1904: uses1904) else {
                    throw .num
                }
                let doy0 = Int(floor(serial)) - Int(floor(jan1))
                let lead = (Self.excelDayOfWeek0Sun(serial: jan1, uses1904: uses1904) - ws0 + 7) % 7
                return .number(Double((doy0 + lead) / 7 + 1))
            }

        case "EDATE", "EOMONTH":
            let isEOM = (name == "EOMONTH")
            return try liftArgs(arguments, arity: 2...2, context: context) { a throws(ExcelError) in
                let startSerial = try a.date(0), delta = try a.int(1)
                guard case .success(let p) = ExcelDateConverter.components(fromSerial: startSerial, uses1904: uses1904) else { throw .num }
                let totalM = p.year * 12 + (p.month - 1) + delta
                let ty = totalM >= 0 ? (totalM / 12) : ((totalM - 11) / 12), tm = totalM - ty * 12 + 1
                let maxD = Self.excelMonthLength(year: ty, month: tm, uses1904: uses1904)
                switch ExcelDateConverter.makeSerial(year: ty, month: tm, day: isEOM ? maxD : min(max(1, p.day), maxD), uses1904: uses1904) {
                case .success(let res): return .number(res)
                case .failure(let e): throw e
                }
            }

        case "DAYS":
            return try liftArgs(arguments, arity: 2...2, context: context) { a throws(ExcelError) in
                .number(floor(try a.date(0)) - floor(try a.date(1)))
            }

        case "DAYS360":
            return try liftArgs(arguments, arity: 2...3, defaults: [2: .boolean(false)], context: context) { a throws(ExcelError) in
                .number(Double(try Self.computeDays360(start: try a.date(0), end: try a.date(1), european: try a.bool(2), uses1904: uses1904)))
            }

        case "DATEDIF":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let s = floor(try a.date(0)), e = floor(try a.date(1))
                let unit = try a.str(2).trimmingCharacters(in: .whitespaces).uppercased()
                guard s >= 0 && s <= e,
                      case .success(let sp) = ExcelDateConverter.components(fromSerial: s, uses1904: uses1904),
                      case .success(let ep) = ExcelDateConverter.components(fromSerial: e, uses1904: uses1904) else { throw .num }
                let sy = sp.year, sm = sp.month, sd = max(1, sp.day)
                let ey = ep.year, em = ep.month, ed = max(1, ep.day)
                switch unit {
                case "D": return .number(e - s)
                case "Y": return .number(Double(max(0, ey - sy - ((em < sm || (em == sm && ed < sd)) ? 1 : 0))))
                case "M": return .number(Double(max(0, (ey - sy) * 12 + (em - sm) - (ed < sd ? 1 : 0))))
                case "YM":
                    var mos = em - sm - (ed < sd ? 1 : 0)
                    if mos < 0 { mos += 12 }
                    return .number(Double(mos))
                case "MD":
                    if ed >= sd { return .number(Double(ed - sd)) }
                    let py = em == 1 ? ey - 1 : ey, pm = em == 1 ? 12 : em - 1
                    let clampedD = min(sd, Self.excelMonthLength(year: py, month: pm, uses1904: uses1904))
                    guard case .success(let anchor) = ExcelDateConverter.makeSerial(year: py, month: pm, day: clampedD, uses1904: uses1904) else {
                        throw .num
                    }
                    return .number(max(0.0, e - anchor))
                case "YD":
                    let ay = (em < sm || (em == sm && ed < sd)) ? (ey - 1) : ey
                    let clampedD = min(sd, Self.excelMonthLength(year: ay, month: sm, uses1904: uses1904))
                    guard case .success(let anchor) = ExcelDateConverter.makeSerial(year: ay, month: sm, day: clampedD, uses1904: uses1904) else {
                        throw .num
                    }
                    return .number(max(0.0, e - anchor))
                default: throw .num
                }
            }

        case "NETWORKDAYS", "NETWORKDAYS.INTL":
            let isIntl = (name == "NETWORKDAYS.INTL")
            try requireArgs(arguments, isIntl ? 2...4 : 2...3)
            let s = Int(floor(try argDateSerial(arguments, 0, context: context)))
            let e = Int(floor(try argDateSerial(arguments, 1, context: context)))
            let mask = try parseWeekendMask(argAST: (isIntl && arguments.count >= 3) ? arguments[2] : nil, context: context)
            let holIdx = isIntl ? 3 : 2
            let hols = try parseHolidaySet(
                argAST: arguments.count > holIdx ? arguments[holIdx] : nil, uses1904: uses1904, context: context
            )
            if mask == 0b1111111 { return .scalar(.number(0.0)) }
            var workdays = 0
            for day in min(s, e)...max(s, e) {
                let mon0 = (Self.excelDayOfWeek0Sun(serial: Double(day), uses1904: uses1904) + 6) % 7
                if (mask & (1 << mon0)) == 0 && !hols.contains(day) { workdays += 1 }
            }
            return .scalar(.number(Double((e >= s ? 1 : -1) * workdays)))

        case "WORKDAY", "WORKDAY.INTL":
            let isIntl = (name == "WORKDAY.INTL")
            try requireArgs(arguments, isIntl ? 2...4 : 2...3)
            var cur = Int(floor(try argDateSerial(arguments, 0, context: context)))
            var rem = try argInt(arguments, 1, context: context)
            let mask = try parseWeekendMask(argAST: (isIntl && arguments.count >= 3) ? arguments[2] : nil, context: context)
            if mask == 0b1111111 { throw .value }
            let holIdx = isIntl ? 3 : 2
            let hols = try parseHolidaySet(
                argAST: arguments.count > holIdx ? arguments[holIdx] : nil, uses1904: uses1904, context: context
            )
            let step = rem >= 0 ? 1 : -1
            rem = abs(rem)
            while rem > 0 {
                cur += step
                if cur < 0 || cur > 2_958_465 { throw .num }
                let mon0 = (Self.excelDayOfWeek0Sun(serial: Double(cur), uses1904: uses1904) + 6) % 7
                if (mask & (1 << mon0)) == 0 && !hols.contains(cur) { rem -= 1 }
            }
            return .scalar(.number(Double(cur)))

        case "YEARFRAC":
            return try liftArgs(arguments, arity: 2...3, defaults: [2: .number(0)], context: context) { a throws(ExcelError) in
                var s = floor(try a.date(0)), e = floor(try a.date(1))
                let basis = try a.int(2)
                guard (0...4).contains(basis), s >= 0 && e >= 0 else { throw .num }
                if s > e { swap(&s, &e) }
                if s == e { return .number(0.0) }
                switch basis {
                case 0: return .number(Double(try Self.computeDays360(start: s, end: e, european: false, uses1904: uses1904)) / 360.0)
                case 2: return .number((e - s) / 360.0)
                case 3: return .number((e - s) / 365.0)
                case 4: return .number(Double(try Self.computeDays360(start: s, end: e, european: true, uses1904: uses1904)) / 360.0)
                default:
                    guard case .success(let sp) = ExcelDateConverter.components(fromSerial: s, uses1904: uses1904),
                          case .success(let ep) = ExcelDateConverter.components(fromSerial: e, uses1904: uses1904) else { throw .num }
                    let denom: Double
                    if sp.year == ep.year {
                        denom = Self.isActualLeapYear(sp.year) ? 366.0 : 365.0
                    } else if ep.year == sp.year + 1 && (ep.month < sp.month || (ep.month == sp.month && ep.day <= sp.day)) {
                        let feb29 = (Self.isActualLeapYear(sp.year) && (sp.month < 2 || (sp.month == 2 && sp.day <= 29)))
                            || (Self.isActualLeapYear(ep.year) && (ep.month > 2 || (ep.month == 2 && ep.day == 29)))
                        denom = feb29 ? 366.0 : 365.0
                    } else {
                        let sumDays = (sp.year...ep.year).reduce(0) { $0 + (Self.isActualLeapYear($1) ? 366 : 365) }
                        denom = Double(sumDays) / Double(ep.year - sp.year + 1)
                    }
                    return .number((e - s) / denom)
                }
            }

        default:
            return nil
        }
    }

    private static func isActualLeapYear(_ y: Int) -> Bool {
        (y % 4 == 0 && y % 100 != 0) || (y % 400 == 0)
    }

    private static func excelMonthLength(year: Int, month: Int, uses1904: Bool) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return (!uses1904 && year == 1900) ? 29 : (isActualLeapYear(year) ? 29 : 28)
        default: return 30
        }
    }

    private static func excelDayOfWeek0Sun(serial: Double, uses1904: Bool) -> Int {
        let d = Int(floor(serial + 1e-11))
        return uses1904 ? (((d + 5) % 7 + 7) % 7) : (((d + 6) % 7 + 7) % 7)
    }

    private static func isoWeekNumber(serial: Double, uses1904: Bool) throws(ExcelError) -> Int {
        guard serial >= 0, case .success(let p) = ExcelDateConverter.components(fromSerial: serial, uses1904: uses1904) else {
            throw .num
        }
        let gregDays = SpreadsheetFormat.daysSince1970(year: p.year, month: p.month, day: max(1, p.day))
        let isoDowMon0 = ((gregDays + 3) % 7 + 7) % 7
        let thursdayDays = gregDays + (3 - isoDowMon0)
        let (isoYear, _, _) = SpreadsheetFormat.civilFromExcel1899Dec30Offset(thursdayDays + 25_569)
        let jan1IsoYear = SpreadsheetFormat.daysSince1970(year: isoYear, month: 1, day: 1)
        return (thursdayDays - jan1IsoYear) / 7 + 1
    }

    private static func computeDays360(start: Double, end: Double, european: Bool, uses1904: Bool) throws(ExcelError) -> Int {
        guard case .success(let sp) = ExcelDateConverter.components(fromSerial: start, uses1904: uses1904),
              case .success(let ep) = ExcelDateConverter.components(fromSerial: end, uses1904: uses1904) else { throw .num }
        var sd = sp.day, ed = ep.day
        if european {
            if sd == 31 { sd = 30 }
            if ed == 31 { ed = 30 }
        } else {
            let sLastFeb = (sp.month == 2 && sd == excelMonthLength(year: sp.year, month: 2, uses1904: uses1904))
            let eLastFeb = (ep.month == 2 && ed == excelMonthLength(year: ep.year, month: 2, uses1904: uses1904))
            if sLastFeb && eLastFeb { ed = 30 }
            if sd == 31 || sLastFeb { sd = 30 }
            if ed == 31 && sd == 30 { ed = 30 }
        }
        return (ep.year - sp.year) * 360 + (ep.month - sp.month) * 30 + (ed - sd)
    }

    /// Bitmask over `bit 0 = Monday ... bit 5 = Saturday, bit 6 = Sunday` (`1` = weekend).
    private mutating func parseWeekendMask(argAST: FormulaAST?, context: EvaluationContext) throws(ExcelError) -> Int {
        guard let argAST, argAST != .omitted else { return (1 << 5) | (1 << 6) }
        let s = singleScalar(from: evaluateAST(argAST, context: context), context: context)
        if case .error(let e) = s { throw e }
        if case .text(let str) = s {
            guard str.count == 7 else { throw .value }
            var mask = 0
            for (idx, ch) in str.enumerated() {
                if ch == "1" { mask |= (1 << idx) } else if ch != "0" { throw .value }
            }
            return mask
        }
        switch coerceToNumber(s) {
        case .failure(let e): throw e
        case .success(let d):
            let code = Int(trunc(d))
            switch code {
            case 1...7: return (1 << ((code + 4) % 7)) | (1 << ((code + 5) % 7))
            case 11...17: return 1 << ((code - 5) % 7) // 11=Sun(bit 6), 12=Mon(bit 0)..17=Sat(bit 5)
            default: throw .num
            }
        }
    }

    private mutating func parseHolidaySet(argAST: FormulaAST?, uses1904: Bool, context: EvaluationContext) throws(ExcelError) -> Set<Int> {
        guard let argAST, argAST != .omitted else { return [] }
        var set = Set<Int>()
        for s in collectAllScalars(arguments: [argAST], context: context, clampToUsedBounds: true) where s != .blank {
            let d = try ScalarArgs(values: [s], uses1904: uses1904).date(0)
            set.insert(Int(floor(d)))
        }
        return set
    }
}

// MARK: - 8. Financial Functions (Unified TVM & Damped Newton-Bisection Root Solver)

extension FormulaEvaluationEngine {
    mutating func evaluateFinancialFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "PMT":
            return try liftArgs(arguments, arity: 3...5, defaults: [3: .number(0), 4: .number(0)], context: context) { a throws(ExcelError) in
                let t = (try a.num(4) == 0) ? 0 : 1
                return .number(try Self.calcPMT(rate: try a.num(0), nper: try a.num(1), pv: try a.num(2), fv: try a.num(3), type: t))
            }

        case "PV":
            return try liftArgs(arguments, arity: 3...5, defaults: [3: .number(0), 4: .number(0)], context: context) { a throws(ExcelError) in
                let r = try a.num(0), n = try a.num(1), pmt = try a.num(2), fv = try a.num(3), t = (try a.num(4) == 0) ? 0.0 : 1.0
                if abs(r) < 1e-14 { return .number(-fv - pmt * n) }
                guard r > -1.0 || floor(n) == n else { throw .num }
                let fac = pow(1.0 + r, n)
                guard fac.isFinite && fac != 0.0 else { throw .num }
                let res = -(fv + pmt * (1.0 + r * t) * (fac - 1.0) / r) / fac
                guard res.isFinite else { throw .num }
                return .number(res)
            }

        case "FV":
            return try liftArgs(arguments, arity: 3...5, defaults: [3: .number(0), 4: .number(0)], context: context) { a throws(ExcelError) in
                let t = (try a.num(4) == 0) ? 0 : 1
                return .number(try Self.calcFV(rate: try a.num(0), nper: try a.num(1), pmt: try a.num(2), pv: try a.num(3), type: t))
            }

        case "NPER":
            return try liftArgs(arguments, arity: 3...5, defaults: [3: .number(0), 4: .number(0)], context: context) { a throws(ExcelError) in
                let r = try a.num(0), pmt = try a.num(1), pv = try a.num(2), fv = try a.num(3), t = (try a.num(4) == 0) ? 0.0 : 1.0
                if abs(r) < 1e-14 {
                    guard pmt != 0.0 else { throw .num }
                    return .number(-(pv + fv) / pmt)
                }
                guard r > -1.0 else { throw .num }
                let adj = pmt * (1.0 + r * t), num = adj - fv * r, den = pv * r + adj
                guard den != 0.0, num / den > 0.0 else { throw .num }
                let res = Foundation.log(num / den) / Foundation.log(1.0 + r)
                guard res.isFinite else { throw .num }
                return .number(res)
            }

        case "IPMT", "PPMT":
            let wantInt = (name == "IPMT")
            return try liftArgs(arguments, arity: 4...6, defaults: [4: .number(0), 5: .number(0)], context: context) { a throws(ExcelError) in
                let r = try a.num(0), per = try a.num(1), nper = try a.num(2), pv = try a.num(3), fv = try a.num(4), t = try a.num(5) == 0 ? 0 : 1
                guard per >= 1.0 && per < nper + 1.0 else { throw .num }
                let pmt = try Self.calcPMT(rate: r, nper: nper, pv: pv, fv: fv, type: t)
                let ip = try Self.calcIPMT(rate: r, per: per, pmt: pmt, pv: pv, type: t)
                return .number(wantInt ? ip : (pmt - ip))
            }

        case "CUMIPMT", "CUMPRINC":
            let wantInt = (name == "CUMIPMT")
            return try liftArgs(arguments, arity: 6...6, context: context) { a throws(ExcelError) in
                let r = try a.num(0), nper = try a.num(1), pv = try a.num(2)
                let sPer = try a.int(3), ePer = try a.int(4), type = try a.int(5)
                guard r > 0.0 && nper > 0.0 && pv > 0.0 && sPer >= 1 && ePer >= sPer && Double(ePer) <= ceil(nper) && (type == 0 || type == 1) else {
                    throw .num
                }
                let pmt = try Self.calcPMT(rate: r, nper: nper, pv: pv, fv: 0.0, type: type)
                var total = 0.0
                for p in sPer...ePer {
                    let ip = try Self.calcIPMT(rate: r, per: Double(p), pmt: pmt, pv: pv, type: type)
                    total += wantInt ? ip : (pmt - ip)
                }
                return .number(total)
            }

        case "RATE":
            try requireArgs(arguments, 3...6)
            let nper = try argNumber(arguments, 0, context: context)
            let pmt = try argNumber(arguments, 1, context: context)
            let pv = try argNumber(arguments, 2, context: context)
            let fv = try argNumber(arguments, 3, default: 0.0, context: context)
            let t = (try argNumber(arguments, 4, default: 0.0, context: context)) == 0.0 ? 0.0 : 1.0
            let guess = try argNumber(arguments, 5, default: 0.1, context: context)
            guard nper > 0.0, let root = Self.solveRoot1D(guess: guess, minX: -0.9999, maxX: 100.0, f: { r in
                guard r > -0.999999999 else { return nil }
                if abs(r) < 1e-12 { return pv + pmt * nper + fv }
                let fac = pow(1.0 + r, nper)
                return fac.isFinite ? (pv * fac + pmt * (1.0 + r * t) * (fac - 1.0) / r + fv) : nil
            }) else { throw .num }
            return .scalar(.number(root))

        case "NPV":
            guard arguments.count >= 2 else { throw .value }
            let rate = try argNumber(arguments, 0, context: context)
            guard rate != -1.0 else { throw .div0 }
            switch collectAggregateNumbers(arguments: Array(arguments.dropFirst()), context: context) {
            case .failure(let e): throw e
            case .success(let flows):
                let step = 1.0 + rate
                var sum = 0.0, den = step
                for cf in flows {
                    guard den != 0.0 else { throw .div0 }
                    sum += cf / den; den *= step
                }
                guard sum.isFinite else { throw .num }
                return .scalar(.number(sum))
            }

        case "IRR":
            try requireArgs(arguments, 1...2)
            let flows: [Double]
            switch collectAggregateNumbers(arguments: [arguments[0]], context: context) {
            case .failure(let e): throw e
            case .success(let arr): flows = arr
            }
            let guess = try argNumber(arguments, 1, default: 0.1, context: context)
            guard flows.contains(where: { $0 > 0 }), flows.contains(where: { $0 < 0 }),
                  let root = Self.solveRoot1D(guess: guess, minX: -0.999, maxX: 1000.0, f: { r in
                      guard r > -0.999999999 else { return nil }
                      var sum = 0.0, den = 1.0
                      for cf in flows {
                          sum += cf / den; den *= (1.0 + r)
                          if !sum.isFinite || den == 0.0 { return nil }
                      }
                      return sum
                  }) else { throw .num }
            return .scalar(.number(root))

        case "MIRR":
            try requireArgs(arguments, 3)
            let flows: [Double]
            switch collectAggregateNumbers(arguments: [arguments[0]], context: context) {
            case .failure(let e): throw e
            case .success(let arr): flows = arr
            }
            let fr = try argNumber(arguments, 1, context: context), rr = try argNumber(arguments, 2, context: context)
            guard flows.count >= 2, flows.contains(where: { $0 > 0 }), flows.contains(where: { $0 < 0 }), fr != -1.0, rr != -1.0 else {
                throw .div0
            }
            let n = flows.count
            var pvNeg = 0.0, fvPos = 0.0
            for (i, cf) in flows.enumerated() {
                if cf < 0 {
                    pvNeg += cf / pow(1.0 + fr, Double(i))
                } else if cf > 0 {
                    fvPos += cf * pow(1.0 + rr, Double(n - 1 - i))
                }
            }
            guard pvNeg < 0.0 && fvPos > 0.0 else { throw .div0 }
            let mirr = pow(fvPos / (-pvNeg), 1.0 / Double(n - 1)) - 1.0
            guard mirr.isFinite else { throw .num }
            return .scalar(.number(mirr))

        case "XNPV", "XIRR":
            let isXIRR = (name == "XIRR")
            try requireArgs(arguments, isXIRR ? (2...3) : (3...3))
            let rate = isXIRR ? 0.0 : try argNumber(arguments, 0, context: context)
            let vals = collectAllScalars(arguments: [arguments[isXIRR ? 0 : 1]], context: context)
            let dates = collectAllScalars(arguments: [arguments[isXIRR ? 1 : 2]], context: context)
            guard vals.count == dates.count && !vals.isEmpty else { throw .num }
            let uses1904 = workbook.uses1904DateSystem
            var pairs: [(cf: Double, day: Double)] = []
            for (vs, ds) in zip(vals, dates) where !(vs == .blank && ds == .blank) {
                let sa = ScalarArgs(values: [vs, ds], uses1904: uses1904)
                pairs.append((try sa.num(0), floor(try sa.date(1))))
            }
            guard !pairs.isEmpty else { throw .num }
            let d0 = pairs[0].day
            if !isXIRR {
                guard rate > -1.0, let res = Self.calcXNPV(rate: rate, pairs: pairs, d0: d0) else { throw .num }
                return .scalar(.number(res))
            }
            let guess = try argNumber(arguments, 2, default: 0.1, context: context)
            guard pairs.contains(where: { $0.cf > 0 }), pairs.contains(where: { $0.cf < 0 }),
                  let root = Self.solveRoot1D(guess: guess, minX: -0.999, maxX: 1000.0, f: { Self.calcXNPV(rate: $0, pairs: pairs, d0: d0) }) else {
                throw .num
            }
            return .scalar(.number(root))

        case "SLN":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let cost = try a.num(0), salvage = try a.num(1), life = try a.num(2)
                guard life != 0.0 else { throw .div0 }
                return .number((cost - salvage) / life)
            }

        case "SYD":
            return try liftArgs(arguments, arity: 4...4, context: context) { a throws(ExcelError) in
                let cost = try a.num(0), salvage = try a.num(1), life = try a.num(2), per = try a.num(3)
                guard life > 0.0 && per > 0.0 && per <= life else { throw .num }
                return .number((cost - salvage) * (life - per + 1.0) * 2.0 / (life * (life + 1.0)))
            }

        case "DB":
            return try liftArgs(arguments, arity: 4...5, defaults: [4: .number(12)], context: context) { a throws(ExcelError) in
                let cost = try a.num(0), salvage = try a.num(1), life = try a.num(2), period = try a.num(3), mInt = try a.int(4)
                guard cost >= 0.0 && salvage >= 0.0 && life > 0.0 && period >= 1.0 && (1...12).contains(mInt),
                      period <= life + (mInt == 12 ? 0.0 : 1.0) else { throw .num }
                if cost == 0.0 { return .number(0.0) }
                let rate = ExcelMathHelpers.roundHalfAwayFromZero(1.0 - pow(salvage / cost, 1.0 / life), digits: 3)
                let pEnd = Int(trunc(period)), lifeInt = Int(trunc(life))
                var dep = cost * rate * Double(mInt) / 12.0
                if pEnd == 1 { return .number(dep) }
                var totalDep = dep
                for p in 2...pEnd {
                    if p == lifeInt + 1 && mInt < 12 {
                        dep = (cost - totalDep) * rate * Double(12 - mInt) / 12.0
                    } else {
                        dep = (cost - totalDep) * rate
                    }
                    totalDep += dep
                }
                return .number(dep)
            }

        case "DDB":
            return try liftArgs(arguments, arity: 4...5, defaults: [4: .number(2)], context: context) { a throws(ExcelError) in
                let cost = try a.num(0), salvage = try a.num(1), life = try a.num(2), period = try a.num(3), factor = try a.num(4)
                guard cost >= 0.0 && salvage >= 0.0 && life > 0.0 && period > 0.0 && period <= life && factor > 0.0 else { throw .num }
                let rate = min(1.0, factor / life), full = Int(floor(period)), frac = period - Double(full)
                var book = max(salvage, cost), dep = 0.0
                if full >= 1 {
                    for _ in 1...full { dep = min(book * rate, max(0.0, book - salvage)); book -= dep }
                }
                if frac > 0.0 { dep = min(book * rate * frac, max(0.0, book - salvage)) }
                return .number(dep)
            }

        case "EFFECT", "NOMINAL":
            let isEff = (name == "EFFECT")
            return try liftBinaryNumber(arguments, context: context) { r, nRaw throws(ExcelError) in
                let n = floor(nRaw)
                guard r > 0.0 && n >= 1.0 else { throw .num }
                return isEff ? (pow(1.0 + r / n, n) - 1.0) : (n * (pow(r + 1.0, 1.0 / n) - 1.0))
            }

        case "DOLLARDE", "DOLLARFR":
            let isDE = (name == "DOLLARDE")
            return try liftBinaryNumber(arguments, context: context) { x, fRaw throws(ExcelError) in
                guard fRaw >= 0.0 else { throw .num }
                let f = Int(trunc(fRaw))
                guard f > 0 else { throw .div0 }
                let scale = pow(10.0, Double(f == 1 ? 0 : Int(ceil(Foundation.log10(Double(f))))))
                let ip = trunc(x), rem = x - ip
                return isDE ? (ip + rem * scale / Double(f)) : (ip + rem * Double(f) / scale)
            }

        case "PDURATION":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let r = try a.num(0), pv = try a.num(1), fv = try a.num(2)
                guard r > 0.0 && pv > 0.0 && fv > 0.0 else { throw .num }
                return .number((Foundation.log(fv) - Foundation.log(pv)) / Foundation.log(1.0 + r))
            }

        case "RRI":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let nper = try a.num(0), pv = try a.num(1), fv = try a.num(2)
                guard nper > 0.0 && pv != 0.0 && (fv / pv) >= 0.0 else { throw .num }
                return .number(pow(fv / pv, 1.0 / nper) - 1.0)
            }

        default:
            return nil
        }
    }

    private static func calcPMT(rate: Double, nper: Double, pv: Double, fv: Double, type: Int) throws(ExcelError) -> Double {
        if abs(rate) < 1e-14 {
            guard nper != 0.0 else { throw .num }
            return -(pv + fv) / nper
        }
        guard rate > -1.0 || floor(nper) == nper else { throw .num }
        let fac = pow(1.0 + rate, nper), den = (1.0 + rate * Double(type)) * (fac - 1.0)
        guard fac.isFinite && den != 0.0 else { throw .num }
        let res = -rate * (pv * fac + fv) / den
        guard res.isFinite else { throw .num }
        return res
    }

    private static func calcFV(rate: Double, nper: Double, pmt: Double, pv: Double, type: Int) throws(ExcelError) -> Double {
        if abs(rate) < 1e-14 { return -pv - pmt * nper }
        guard rate > -1.0 || floor(nper) == nper else { throw .num }
        let fac = pow(1.0 + rate, nper)
        guard fac.isFinite else { throw .num }
        let res = -pv * fac - pmt * (1.0 + rate * Double(type)) * (fac - 1.0) / rate
        guard res.isFinite else { throw .num }
        return res
    }

    private static func calcIPMT(rate: Double, per: Double, pmt: Double, pv: Double, type: Int) throws(ExcelError) -> Double {
        if type == 1 && per < 2.0 { return 0.0 }
        let fvPrior = try calcFV(rate: rate, nper: type == 1 ? (per - 2.0) : (per - 1.0), pmt: pmt, pv: pv, type: type)
        return (type == 1 ? (fvPrior - pmt) : fvPrior) * rate
    }

    private static func calcXNPV(rate: Double, pairs: [(cf: Double, day: Double)], d0: Double) -> Double? {
        guard rate > -0.999999999 else { return nil }
        let base = 1.0 + rate
        var sum = 0.0
        for p in pairs {
            let disc = pow(base, (p.day - d0) / 365.0)
            guard disc.isFinite && disc != 0.0 else { return nil }
            sum += p.cf / disc
            if !sum.isFinite { return nil }
        }
        return sum
    }

    private static func solveRoot1D(guess: Double, minX: Double, maxX: Double, f: (Double) -> Double?) -> Double? {
        var x = min(maxX, max(minX, guess))
        for _ in 0..<60 {
            guard let fx = f(x) else { break }
            if abs(fx) <= 1e-11 { return x }
            let h = max(1e-7, abs(x) * 1e-6), xm = max(minX, x - h)
            guard let fp = f(x + h), let fm = f(xm) else { break }
            let deriv = (fp - fm) / ((x + h) - xm)
            guard deriv.isFinite && abs(deriv) > 1e-14 else { break }
            let next = x - fx / deriv
            if next < minX || next > maxX || !next.isFinite {
                x = 0.5 * (x + min(maxX, max(minX, next.isFinite ? next : 0.0)))
            } else {
                if abs(next - x) <= 1e-12 * max(1.0, abs(x)) { return next }
                x = next
            }
        }
        let probes: [Double] = [
            -0.99, -0.9, -0.75, -0.5, -0.25, -0.1, -0.05, 0.0,
            0.01, 0.05, 0.1, 0.2, 0.35, 0.5, 0.75, 1.0, 2.0, 5.0, 10.0, 50.0, 200.0
        ].filter { $0 >= minX && $0 <= maxX }
        for idx in 0..<(probes.count - 1) {
            var a = probes[idx], b = probes[idx + 1]
            guard var fa = f(a), let fb = f(b) else { continue }
            if abs(fa) <= 1e-11 { return a }
            if abs(fb) <= 1e-11 { return b }
            guard (fa < 0 && fb > 0) || (fa > 0 && fb < 0) else { continue }
            for _ in 0..<80 {
                let mid = 0.5 * (a + b)
                guard let fm = f(mid) else { break }
                if abs(fm) <= 1e-11 || abs(b - a) <= 1e-12 * max(1.0, abs(mid)) { return mid }
                if (fa < 0 && fm < 0) || (fa > 0 && fm > 0) { a = mid; fa = fm } else { b = mid }
            }
            return 0.5 * (a + b)
        }
        return nil
    }
}
