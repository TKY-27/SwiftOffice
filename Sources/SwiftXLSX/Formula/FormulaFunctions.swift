import Foundation

// MARK: - 165+ Built-in Excel Standard Functions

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
        if let res = evaluateLogicalFunction(name: normalized, arguments: arguments, context: context) {
            return res
        }
        if let res = evaluateInformationFunction(name: normalized, arguments: arguments, context: context) {
            return res
        }
        if let res = evaluateMathTrigFunction(name: normalized, arguments: arguments, context: context) {
            return res
        }
        if let res = evaluateStatisticalFunction(name: normalized, arguments: arguments, context: context) {
            return res
        }
        if let res = evaluateLookupReferenceFunction(name: normalized, arguments: arguments, context: context) {
            return res
        }
        if let res = evaluateTextFunction(name: normalized, arguments: arguments, context: context) {
            return res
        }
        if let res = evaluateDateTimeFunction(name: normalized, arguments: arguments, context: context) {
            return res
        }
        if let res = evaluateFinancialFunction(name: normalized, arguments: arguments, context: context) {
            return res
        }

        return .scalar(.error(.name))
    }

    // MARK: - 0. LAMBDA, ISOMITTED, Higher-Order Array Functions & Lexical/Named Callables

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
            var seenParams = Set<String>()
            for idx in 0..<(arguments.count - 1) {
                guard case .named(nil, let rawParam) = arguments[idx] else {
                    return .scalar(.error(.value))
                }
                let clean = ExcelNameNormalizer.normalizeIdentifier(rawParam).uppercased()
                guard !clean.isEmpty, seenParams.insert(clean).inserted else {
                    return .scalar(.error(.value))
                }
                paramNames.append(clean)
            }
            let bodyAST = arguments[arguments.count - 1]
            return .lambda(LambdaClosure(
                parameters: paramNames,
                body: bodyAST,
                capturedSheetIndex: context.sheetIndex,
                capturedBindings: context.localBindings
            ))

        case "ISOMITTED":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            switch arguments[0] {
            case .omitted:
                return .scalar(.boolean(true))
            case .named(nil, let rawParam):
                let clean = ExcelNameNormalizer.normalizeIdentifier(rawParam).uppercased()
                if let bound = context.localBindings[clean], case .omitted = bound {
                    return .scalar(.boolean(true))
                }
                return .scalar(.boolean(false))
            default:
                return .scalar(.boolean(false))
            }

        case "MAP":
            guard arguments.count >= 2, let lambdaAST = arguments.last else {
                return .scalar(.error(.value))
            }
            let lambdaVal = evaluateAST(lambdaAST, context: context)
            guard case .lambda(let closure) = lambdaVal else {
                return .scalar(.error(.value))
            }
            let inputCount = arguments.count - 1
            guard closure.parameters.count >= inputCount else {
                return .scalar(.error(.value))
            }
            var matrices: [[[ScalarValue]]] = []
            var maxRows = 1
            var maxCols = 1
            for idx in 0..<inputCount {
                let mat = valueToMatrix(evaluateAST(arguments[idx], context: context))
                matrices.append(mat)
                maxRows = max(maxRows, mat.count)
                maxCols = max(maxCols, mat.first?.count ?? 1)
            }
            var out: [[ScalarValue]] = []
            out.reserveCapacity(maxRows)
            for r in 0..<maxRows {
                var row: [ScalarValue] = []
                row.reserveCapacity(maxCols)
                for c in 0..<maxCols {
                    var callArgs: [FormulaValue] = []
                    callArgs.reserveCapacity(inputCount)
                    var outOfBounds = false
                    for mat in matrices {
                        if mat.count == 1 && mat[0].count == 1 {
                            callArgs.append(.scalar(mat[0][0]))
                        } else if r < mat.count && c < mat[r].count {
                            callArgs.append(.scalar(mat[r][c]))
                        } else {
                            outOfBounds = true
                            break
                        }
                    }
                    if outOfBounds {
                        row.append(.error(.value))
                    } else {
                        let res = invokeLambda(closure, arguments: callArgs, currentAddress: context.currentAddress)
                        row.append(singleScalar(from: res, context: context))
                    }
                }
                out.append(row)
            }
            return .array(out)

        case "REDUCE":
            guard arguments.count == 3 else { return .scalar(.error(.value)) }
            let lambdaVal = evaluateAST(arguments[2], context: context)
            guard case .lambda(let closure) = lambdaVal, closure.parameters.count >= 2 else {
                return .scalar(.error(.value))
            }
            var acc: FormulaValue = arguments[0] == .omitted
                ? .scalar(.blank)
                : evaluateAST(arguments[0], context: context)
            let mat = valueToMatrix(evaluateAST(arguments[1], context: context))
            for row in mat {
                for cell in row {
                    acc = invokeLambda(
                        closure,
                        arguments: [acc, .scalar(cell)],
                        currentAddress: context.currentAddress
                    )
                }
            }
            return acc

        case "SCAN":
            guard arguments.count == 3 else { return .scalar(.error(.value)) }
            let lambdaVal = evaluateAST(arguments[2], context: context)
            guard case .lambda(let closure) = lambdaVal, closure.parameters.count >= 2 else {
                return .scalar(.error(.value))
            }
            var acc: FormulaValue = arguments[0] == .omitted
                ? .scalar(.blank)
                : evaluateAST(arguments[0], context: context)
            let mat = valueToMatrix(evaluateAST(arguments[1], context: context))
            var out: [[ScalarValue]] = []
            out.reserveCapacity(mat.count)
            for row in mat {
                var outRow: [ScalarValue] = []
                outRow.reserveCapacity(row.count)
                for cell in row {
                    acc = invokeLambda(
                        closure,
                        arguments: [acc, .scalar(cell)],
                        currentAddress: context.currentAddress
                    )
                    outRow.append(singleScalar(from: acc, context: context))
                }
                out.append(outRow)
            }
            return .array(out)

        case "BYROW":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            let lambdaVal = evaluateAST(arguments[1], context: context)
            guard case .lambda(let closure) = lambdaVal, closure.parameters.count >= 1 else {
                return .scalar(.error(.value))
            }
            let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
            var out: [[ScalarValue]] = []
            out.reserveCapacity(mat.count)
            for row in mat {
                let res = invokeLambda(closure, arguments: [.array([row])], currentAddress: context.currentAddress)
                let resMat = valueToMatrix(res)
                if resMat.count > 1 || (resMat.first?.count ?? 0) > 1 {
                    out.append([.error(.calc)])
                } else {
                    out.append([resMat.first?.first ?? .blank])
                }
            }
            return .array(out)

        case "BYCOL":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            let lambdaVal = evaluateAST(arguments[1], context: context)
            guard case .lambda(let closure) = lambdaVal, closure.parameters.count >= 1 else {
                return .scalar(.error(.value))
            }
            let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
            let cols = mat.first?.count ?? 0
            guard cols > 0 else { return .array([[.blank]]) }
            var outRow: [ScalarValue] = []
            outRow.reserveCapacity(cols)
            for c in 0..<cols {
                let colVec: [[ScalarValue]] = mat.map { [c < $0.count ? $0[c] : .blank] }
                let res = invokeLambda(closure, arguments: [.array(colVec)], currentAddress: context.currentAddress)
                let resMat = valueToMatrix(res)
                if resMat.count > 1 || (resMat.first?.count ?? 0) > 1 {
                    outRow.append(.error(.calc))
                } else {
                    outRow.append(resMat.first?.first ?? .blank)
                }
            }
            return .array([outRow])

        case "MAKEARRAY":
            guard arguments.count == 3 else { return .scalar(.error(.value)) }
            let rRes = evalIntArg(arguments[0], context: context)
            let cRes = evalIntArg(arguments[1], context: context)
            guard case .success(let rows) = rRes, case .success(let cols) = cRes else {
                if case .failure(let e) = rRes { return .scalar(.error(e)) }
                if case .failure(let e) = cRes { return .scalar(.error(e)) }
                return .scalar(.error(.value))
            }
            guard rows >= 1, cols >= 1, rows * cols <= 1_000_000 else {
                return .scalar(.error(.value))
            }
            let lambdaVal = evaluateAST(arguments[2], context: context)
            guard case .lambda(let closure) = lambdaVal, closure.parameters.count >= 2 else {
                return .scalar(.error(.value))
            }
            var out: [[ScalarValue]] = []
            out.reserveCapacity(rows)
            for r in 1...rows {
                var row: [ScalarValue] = []
                row.reserveCapacity(cols)
                for c in 1...cols {
                    let res = invokeLambda(
                        closure,
                        arguments: [.scalar(.number(Double(r))), .scalar(.number(Double(c)))],
                        currentAddress: context.currentAddress
                    )
                    row.append(singleScalar(from: res, context: context))
                }
                out.append(row)
            }
            return .array(out)

        default:
            break
        }

        // Check LET-bound callable or workbook/sheet defined-name LAMBDA
        let cleanIdent = ExcelNameNormalizer.normalizeIdentifier(rawName).uppercased()
        if let bound = context.localBindings[cleanIdent] ?? context.localBindings[name],
           case .lambda(let closure) = bound {
            let evalArgs = arguments.map { $0 == .omitted ? FormulaValue.omitted : evaluateAST($0, context: context) }
            return invokeLambda(closure, arguments: evalArgs, currentAddress: context.currentAddress)
        }
        if let namedExpr = options.definedNames.first(where: { $0.key.caseInsensitiveCompare(cleanIdent) == .orderedSame })?.value {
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

    // MARK: - Shared Argument Evaluation & Aggregate Helpers

    mutating func evalScalarArg(_ ast: FormulaAST, context: EvaluationContext) -> ScalarValue {
        if ast == .omitted { return .blank }
        let val = evaluateAST(ast, context: context)
        return singleScalar(from: val, context: context)
    }

    mutating func evalNumberArg(
        _ ast: FormulaAST,
        context: EvaluationContext,
        defaultIfOmitted: Double? = nil
    ) -> Result<Double, ExcelError> {
        if ast == .omitted {
            if let def = defaultIfOmitted { return .success(def) }
            return .success(0.0)
        }
        let s = evalScalarArg(ast, context: context)
        if s == .blank, let def = defaultIfOmitted {
            // Note: explicit blank cell reference coerces to 0, whereas `.omitted` uses default
            _ = def
        }
        return coerceToNumber(s)
    }

    mutating func evalIntArg(
        _ ast: FormulaAST,
        context: EvaluationContext,
        defaultIfOmitted: Int? = nil
    ) -> Result<Int, ExcelError> {
        switch evalNumberArg(ast, context: context, defaultIfOmitted: defaultIfOmitted.map(Double.init)) {
        case .success(let d):
            guard d.isFinite, d >= Double(Int.min / 2) && d <= Double(Int.max / 2) else {
                return .failure(.num)
            }
            return .success(Int(trunc(d)))
        case .failure(let e):
            return .failure(e)
        }
    }

    mutating func evalStringArg(
        _ ast: FormulaAST,
        context: EvaluationContext,
        defaultIfOmitted: String? = nil
    ) -> Result<String, ExcelError> {
        if ast == .omitted {
            return .success(defaultIfOmitted ?? "")
        }
        let s = evalScalarArg(ast, context: context)
        return coerceToString(s)
    }

    mutating func evalBoolArg(
        _ ast: FormulaAST,
        context: EvaluationContext,
        defaultIfOmitted: Bool? = nil
    ) -> Result<Bool, ExcelError> {
        if ast == .omitted {
            if let def = defaultIfOmitted { return .success(def) }
            return .success(false)
        }
        let s = evalScalarArg(ast, context: context)
        return coerceToBoolean(s)
    }

    func cellHasSubtotalOrAggregate(sheetIndex: Int, address: CellAddress) -> Bool {
        guard sheetIndex >= 0 && sheetIndex < workbook.sheets.count,
              let formula = workbook.sheets[sheetIndex].cells[address]?.formula else {
            return false
        }
        let upper = formula.uppercased()
        return upper.contains("SUBTOTAL(") || upper.contains("AGGREGATE(")
    }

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

        for argAST in arguments {
            if argAST == .omitted {
                numbers.append(0.0)
                continue
            }
            let val = evaluateAST(argAST, context: context)
            switch val {
            case .omitted:
                numbers.append(0.0)
            case .lambda:
                if !ignoreErrors { return .failure(.calc) }
            case .scalar(let s):
                switch coerceToNumber(s) {
                case .success(let n):
                    numbers.append(n)
                case .failure(let err):
                    if !ignoreErrors { return .failure(err) }
                }
            case .array(let mat):
                for row in mat {
                    for s in row {
                        switch s {
                        case .error(let e):
                            if !ignoreErrors { return .failure(e) }
                        case .number(let n):
                            numbers.append(n)
                        case .date(let d):
                            numbers.append(ExcelDateConverter.dateToSerial(d, uses1904: uses1904))
                        case .boolean(let b) where includeLogicalAndTextInRefs:
                            numbers.append(b ? 1.0 : 0.0)
                        case .text where includeLogicalAndTextInRefs:
                            numbers.append(0.0)
                        default:
                            break
                        }
                    }
                }
            case .reference(let ref):
                for area in ref.areas {
                    for sIdx in area.sheetRange {
                        guard sIdx >= 0 && sIdx < workbook.sheets.count else {
                            if !ignoreErrors { return .failure(.ref) }
                            continue
                        }
                        let clamped = effectiveRange(for: area, onSheet: sIdx)
                        let hiddenSet = workbook.sheets[sIdx].hiddenRows
                        for r in clamped.start.row...clamped.end.row {
                            if ignoreHiddenRows && hiddenSet.contains(r) {
                                continue
                            }
                            for c in clamped.start.column...clamped.end.column {
                                let addr = CellAddress(uncheckedRow: r, column: c)
                                if ignoreNestedSubtotal && cellHasSubtotalOrAggregate(sheetIndex: sIdx, address: addr) {
                                    continue
                                }
                                let cellVal = readSingleCell(sheetIndex: sIdx, address: addr)
                                switch cellVal {
                                case .error(let e):
                                    if !ignoreErrors { return .failure(e) }
                                case .number(let n):
                                    numbers.append(n)
                                case .date(let d):
                                    numbers.append(ExcelDateConverter.dateToSerial(d, uses1904: uses1904))
                                case .boolean(let b) where includeLogicalAndTextInRefs:
                                    numbers.append(b ? 1.0 : 0.0)
                                case .text where includeLogicalAndTextInRefs:
                                    numbers.append(0.0)
                                case .blank, .boolean, .text:
                                    break
                                }
                            }
                        }
                    }
                }
            }
        }
        return .success(numbers)
    }

    // Materializes any argument (reference, 3D reference, array, scalar) into a flat list of ScalarValues
    mutating func collectAllScalars(
        arguments: [FormulaAST],
        context: EvaluationContext,
        ignoreNestedSubtotal: Bool = false,
        ignoreHiddenRows: Bool = false
    ) -> [ScalarValue] {
        var out: [ScalarValue] = []
        for argAST in arguments {
            if argAST == .omitted {
                out.append(.blank)
                continue
            }
            let val = evaluateAST(argAST, context: context)
            switch val {
            case .omitted:
                out.append(.blank)
            case .lambda:
                out.append(.error(.calc))
            case .scalar(let s):
                out.append(s)
            case .array(let mat):
                for row in mat { out.append(contentsOf: row) }
            case .reference(let ref):
                for area in ref.areas {
                    for sIdx in area.sheetRange {
                        guard sIdx >= 0 && sIdx < workbook.sheets.count else {
                            out.append(.error(.ref))
                            continue
                        }
                        let clamped = effectiveRange(for: area, onSheet: sIdx)
                        let hiddenSet = workbook.sheets[sIdx].hiddenRows
                        for r in clamped.start.row...clamped.end.row {
                            if ignoreHiddenRows && hiddenSet.contains(r) { continue }
                            for c in clamped.start.column...clamped.end.column {
                                let addr = CellAddress(uncheckedRow: r, column: c)
                                if ignoreNestedSubtotal && cellHasSubtotalOrAggregate(sheetIndex: sIdx, address: addr) {
                                    continue
                                }
                                out.append(readSingleCell(sheetIndex: sIdx, address: addr))
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    // MARK: - 1. Logical Functions (IF, IFS, AND, OR, XOR, NOT, TRUE, FALSE, IFERROR, IFNA, SWITCH, LET)

    private mutating func evaluateLogicalFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) -> FormulaValue? {
        switch name {
        case "TRUE":
            guard arguments.isEmpty else { return .scalar(.error(.value)) }
            return .scalar(.boolean(true))

        case "FALSE":
            guard arguments.isEmpty else { return .scalar(.error(.value)) }
            return .scalar(.boolean(false))

        case "NOT":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let val = evaluateAST(arguments[0], context: context)
            let uses1904 = workbook.uses1904DateSystem
            return liftUnary(val) { s in
                switch s {
                case .error(let e): return .error(e)
                case .blank: return .boolean(true)
                case .boolean(let b): return .boolean(!b)
                case .number(let n): return n.isFinite ? .boolean(n == 0.0) : .error(.num)
                case .date(let d): return .boolean(ExcelDateConverter.dateToSerial(d, uses1904: uses1904) == 0.0)
                case .text(let str):
                    let u = str.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    if u == "TRUE" { return .boolean(false) }
                    if u == "FALSE" { return .boolean(true) }
                    return .error(.value)
                }
            }

        case "IF":
            guard arguments.count >= 2 && arguments.count <= 3 else {
                return .scalar(.error(.value))
            }
            let condVal = evaluateAST(arguments[0], context: context)
            let condMat = valueToMatrix(condVal)

            // Scalar short-circuit path (preserves `.reference` return and avoids evaluating untaken branch!)
            if condMat.count == 1 && condMat[0].count == 1 {
                switch coerceToBoolean(condMat[0][0]) {
                case .failure(let err):
                    return .scalar(.error(err))
                case .success(true):
                    if arguments[1] == .omitted { return .scalar(.number(0.0)) }
                    return evaluateAST(arguments[1], context: context)
                case .success(false):
                    if arguments.count < 3 { return .scalar(.boolean(false)) }
                    if arguments[2] == .omitted { return .scalar(.number(0.0)) }
                    return evaluateAST(arguments[2], context: context)
                }
            }

            // Dynamic-array broadcasting IF with branch laziness if no cell selects that branch
            var anyTrue = false
            var anyFalse = false
            var boolGrid: [[Result<Bool, ExcelError>]] = []
            for row in condMat {
                var bRow: [Result<Bool, ExcelError>] = []
                for cell in row {
                    let b = coerceToBoolean(cell)
                    if case .success(true) = b { anyTrue = true }
                    if case .success(false) = b { anyFalse = true }
                    bRow.append(b)
                }
                boolGrid.append(bRow)
            }

            let trueMat: [[ScalarValue]] = anyTrue
                ? (arguments[1] == .omitted ? [[.number(0.0)]] : valueToMatrix(evaluateAST(arguments[1], context: context)))
                : [[.blank]]
            let falseMat: [[ScalarValue]]
            if !anyFalse {
                falseMat = [[.blank]]
            } else if arguments.count < 3 {
                falseMat = [[.boolean(false)]]
            } else if arguments[2] == .omitted {
                falseMat = [[.number(0.0)]]
            } else {
                falseMat = valueToMatrix(evaluateAST(arguments[2], context: context))
            }

            let outRows = max(condMat.count, max(trueMat.count, falseMat.count))
            let outCols = max(condMat[0].count, max(trueMat[0].count, falseMat[0].count))
            var out: [[ScalarValue]] = []
            for r in 0..<outRows {
                var row: [ScalarValue] = []
                for c in 0..<outCols {
                    guard let cRes = Self.broadcastPick(boolGrid, r: r, c: c) else {
                        row.append(.error(.na))
                        continue
                    }
                    switch cRes {
                    case .failure(let e):
                        row.append(.error(e))
                    case .success(true):
                        row.append(Self.broadcastPick(trueMat, r: r, c: c) ?? .error(.na))
                    case .success(false):
                        row.append(Self.broadcastPick(falseMat, r: r, c: c) ?? .error(.na))
                    }
                }
                out.append(row)
            }
            return .array(out)

        case "IFS":
            guard arguments.count >= 2 && arguments.count % 2 == 0 else {
                return .scalar(.error(.value))
            }
            for idx in stride(from: 0, to: arguments.count, by: 2) {
                let condScalar = evalScalarArg(arguments[idx], context: context)
                switch coerceToBoolean(condScalar) {
                case .failure(let err):
                    return .scalar(.error(err))
                case .success(true):
                    let branch = arguments[idx + 1]
                    return branch == .omitted ? .scalar(.number(0.0)) : evaluateAST(branch, context: context)
                case .success(false):
                    continue
                }
            }
            return .scalar(.error(.na))

        case "IFERROR":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            let primary = evaluateAST(arguments[0], context: context)
            if case .reference = primary {
                // Check if single-cell reference holds an error; multi-cell array maps element-wise
                let mat = valueToMatrix(primary)
                if mat.count == 1 && mat[0].count == 1 {
                    if case .error = mat[0][0] {
                        return arguments[1] == .omitted ? .scalar(.number(0.0)) : evaluateAST(arguments[1], context: context)
                    }
                    return primary
                }
                let hasAnyError = mat.contains { row in row.contains { if case .error = $0 { return true } else { return false } } }
                if !hasAnyError { return .array(mat) }
                let fallbackMat = arguments[1] == .omitted ? [[.number(0.0)]] : valueToMatrix(evaluateAST(arguments[1], context: context))
                return Self.replaceErrorsInMatrix(mat, fallback: fallbackMat, onlyNA: false)
            }
            let mat = valueToMatrix(primary)
            if mat.count == 1 && mat[0].count == 1 {
                if case .error = mat[0][0] {
                    return arguments[1] == .omitted ? .scalar(.number(0.0)) : evaluateAST(arguments[1], context: context)
                }
                return primary
            }
            let hasAnyError = mat.contains { row in row.contains { if case .error = $0 { return true } else { return false } } }
            if !hasAnyError { return .array(mat) }
            let fallbackMat = arguments[1] == .omitted ? [[.number(0.0)]] : valueToMatrix(evaluateAST(arguments[1], context: context))
            return Self.replaceErrorsInMatrix(mat, fallback: fallbackMat, onlyNA: false)

        case "IFNA":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            let primary = evaluateAST(arguments[0], context: context)
            let mat = valueToMatrix(primary)
            if mat.count == 1 && mat[0].count == 1 {
                if case .error(.na) = mat[0][0] {
                    return arguments[1] == .omitted ? .scalar(.number(0.0)) : evaluateAST(arguments[1], context: context)
                }
                return primary
            }
            let hasNA = mat.contains { row in row.contains { $0 == .error(.na) } }
            if !hasNA { return .array(mat) }
            let fallbackMat = arguments[1] == .omitted ? [[.number(0.0)]] : valueToMatrix(evaluateAST(arguments[1], context: context))
            return Self.replaceErrorsInMatrix(mat, fallback: fallbackMat, onlyNA: true)

        case "SWITCH":
            guard arguments.count >= 3 else { return .scalar(.error(.value)) }
            let exprScalar = evalScalarArg(arguments[0], context: context)
            if case .error(let e) = exprScalar { return .scalar(.error(e)) }
            let uses1904 = workbook.uses1904DateSystem

            let hasDefault = (arguments.count % 2 == 0)
            let pairLimit = hasDefault ? (arguments.count - 1) : arguments.count
            var idx = 1
            while idx + 1 < pairLimit + 1 && idx + 1 < arguments.count {
                if hasDefault && idx == arguments.count - 1 { break }
                let candidate = evalScalarArg(arguments[idx], context: context)
                if case .error(let e) = candidate { return .scalar(.error(e)) }
                if Self.excelScalarOrdering(exprScalar, candidate, uses1904: uses1904) == .orderedSame {
                    let resAST = arguments[idx + 1]
                    return resAST == .omitted ? .scalar(.number(0.0)) : evaluateAST(resAST, context: context)
                }
                idx += 2
            }
            if hasDefault, let defAST = arguments.last {
                return defAST == .omitted ? .scalar(.number(0.0)) : evaluateAST(defAST, context: context)
            }
            return .scalar(.error(.na))

        case "AND", "OR", "XOR":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            var bools: [Bool] = []
            let uses1904 = workbook.uses1904DateSystem
            for argAST in arguments {
                if argAST == .omitted { continue }
                let val = evaluateAST(argAST, context: context)
                switch val {
                case .omitted:
                    continue
                case .lambda:
                    return .scalar(.error(.calc))
                case .scalar(let s):
                    if s == .blank { continue }
                    switch coerceToBoolean(s) {
                    case .success(let b): bools.append(b)
                    case .failure(let e): return .scalar(.error(e))
                    }
                case .array(let mat):
                    for row in mat {
                        for cell in row {
                            switch cell {
                            case .error(let e): return .scalar(.error(e))
                            case .boolean(let b): bools.append(b)
                            case .number(let n): bools.append(n != 0.0)
                            case .date(let d): bools.append(ExcelDateConverter.dateToSerial(d, uses1904: uses1904) != 0.0)
                            case .text, .blank: break
                            }
                        }
                    }
                case .reference(let ref):
                    for area in ref.areas {
                        for sIdx in area.sheetRange {
                            guard sIdx >= 0 && sIdx < workbook.sheets.count else { return .scalar(.error(.ref)) }
                            let clamped = effectiveRange(for: area, onSheet: sIdx)
                            for r in clamped.start.row...clamped.end.row {
                                for c in clamped.start.column...clamped.end.column {
                                    let cell = readSingleCell(sheetIndex: sIdx, address: CellAddress(uncheckedRow: r, column: c))
                                    switch cell {
                                    case .error(let e): return .scalar(.error(e))
                                    case .boolean(let b): bools.append(b)
                                    case .number(let n): bools.append(n != 0.0)
                                    case .date(let d): bools.append(ExcelDateConverter.dateToSerial(d, uses1904: uses1904) != 0.0)
                                    case .text, .blank: break
                                    }
                                }
                            }
                        }
                    }
                }
            }
            guard !bools.isEmpty else { return .scalar(.error(.value)) }
            switch name {
            case "AND":
                return .scalar(.boolean(bools.allSatisfy { $0 }))
            case "OR":
                return .scalar(.boolean(bools.contains(true)))
            default: // XOR
                let trueCount = bools.filter { $0 }.count
                return .scalar(.boolean(trueCount % 2 == 1))
            }

        case "LET":
            guard arguments.count >= 3 && arguments.count % 2 == 1 else {
                return .scalar(.error(.value))
            }
            var localCtx = context
            for idx in stride(from: 0, to: arguments.count - 1, by: 2) {
                guard case .named(nil, let rawName) = arguments[idx] else {
                    return .scalar(.error(.name))
                }
                let cleanName = ExcelNameNormalizer.normalizeIdentifier(rawName).uppercased()
                let boundValue = evaluateAST(arguments[idx + 1], context: localCtx)
                localCtx.localBindings[cleanName] = boundValue
            }
            return evaluateAST(arguments[arguments.count - 1], context: localCtx)

        default:
            return nil
        }
    }

    private static func broadcastPick<T>(_ matrix: [[T]], r: Int, c: Int) -> T? {
        let rows = matrix.count
        let cols = matrix[0].count
        if rows == 1 && cols == 1 { return matrix[0][0] }
        if rows == 1 && c < cols { return matrix[0][c] }
        if cols == 1 && r < rows { return matrix[r][0] }
        if r < rows && c < cols { return matrix[r][c] }
        return nil
    }

    private static func replaceErrorsInMatrix(
        _ primary: [[ScalarValue]],
        fallback: [[ScalarValue]],
        onlyNA: Bool
    ) -> FormulaValue {
        let outRows = max(primary.count, fallback.count)
        let outCols = max(primary[0].count, fallback[0].count)
        var out: [[ScalarValue]] = []
        for r in 0..<outRows {
            var row: [ScalarValue] = []
            for c in 0..<outCols {
                guard let p = broadcastPick(primary, r: r, c: c) else {
                    row.append(.error(.na))
                    continue
                }
                let shouldReplace: Bool
                if case .error(let e) = p {
                    shouldReplace = onlyNA ? (e == .na) : true
                } else {
                    shouldReplace = false
                }
                if shouldReplace {
                    row.append(broadcastPick(fallback, r: r, c: c) ?? .error(.na))
                } else {
                    row.append(p)
                }
            }
            out.append(row)
        }
        return .array(out)
    }

    // MARK: - 2. Math & Trig Functions (46 Functions)

    private mutating func evaluateMathTrigFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) -> FormulaValue? {
        switch name {
        case "SUM":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .success(let nums):
                let sum = nums.reduce(0.0, +)
                return .scalar(sum.isFinite ? .number(sum) : .error(.num))
            case .failure(let err):
                return .scalar(.error(err))
            }

        case "PRODUCT":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .success(let nums):
                if nums.isEmpty { return .scalar(.number(0.0)) }
                let prod = nums.reduce(1.0, *)
                return .scalar(prod.isFinite ? .number(prod) : .error(.num))
            case .failure(let err):
                return .scalar(.error(err))
            }

        case "SUMIF":
            guard arguments.count >= 2 && arguments.count <= 3 else {
                return .scalar(.error(.value))
            }
            return evalSumIfOrAverageIf(arguments: arguments, context: context, isAverage: false)

        case "SUMIFS":
            guard arguments.count >= 3 && arguments.count % 2 == 1 else {
                return .scalar(.error(.value))
            }
            return evalMultiCriteriaAggregate(arguments: arguments, context: context, mode: .sum)

        case "SUMPRODUCT":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            var matrices: [[[ScalarValue]]] = []
            for arg in arguments {
                let mat = valueToMatrix(evaluateAST(arg, context: context))
                matrices.append(mat)
            }
            let rows = matrices[0].count
            let cols = matrices[0][0].count
            for mat in matrices where mat.count != rows || mat[0].count != cols {
                return .scalar(.error(.value))
            }
            let uses1904 = workbook.uses1904DateSystem
            var total = 0.0
            for r in 0..<rows {
                for c in 0..<cols {
                    var prod = 1.0
                    for mat in matrices {
                        let cell = mat[r][c]
                        switch cell {
                        case .error(let e):
                            return .scalar(.error(e))
                        case .number(let n):
                            prod *= n
                        case .date(let d):
                            prod *= ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
                        default:
                            // SUMPRODUCT treats non-numeric array entries (text, bool, blank) as 0
                            prod = 0.0
                        }
                    }
                    total += prod
                }
            }
            return .scalar(total.isFinite ? .number(total) : .error(.num))

        case "ABS":
            return evalUnaryNumericFunction(arguments: arguments, context: context) { .number(abs($0)) }

        case "SIGN":
            return evalUnaryNumericFunction(arguments: arguments, context: context) { x in
                if x > 0 { return .number(1.0) }
                if x < 0 { return .number(-1.0) }
                return .number(0.0)
            }

        case "INT":
            return evalUnaryNumericFunction(arguments: arguments, context: context) { .number(floor($0)) }

        case "SQRT":
            return evalUnaryNumericFunction(arguments: arguments, context: context) { x in
                x < 0 ? .error(.num) : .number(sqrt(x))
            }

        case "EXP":
            return evalUnaryNumericFunction(arguments: arguments, context: context) { x in
                let r = exp(x)
                return r.isFinite ? .number(r) : .error(.num)
            }

        case "LN":
            return evalUnaryNumericFunction(arguments: arguments, context: context) { x in
                x <= 0 ? .error(.num) : .number(Foundation.log(x))
            }

        case "LOG10":
            return evalUnaryNumericFunction(arguments: arguments, context: context) { x in
                x <= 0 ? .error(.num) : .number(Foundation.log10(x))
            }

        case "LOG":
            guard arguments.count >= 1 && arguments.count <= 2 else { return .scalar(.error(.value)) }
            switch evalNumberArg(arguments[0], context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let num):
                let baseRes = arguments.count == 2
                    ? evalNumberArg(arguments[1], context: context, defaultIfOmitted: 10.0)
                    : .success(10.0)
                switch baseRes {
                case .failure(let e): return .scalar(.error(e))
                case .success(let base):
                    guard num > 0 && base > 0 && base != 1.0 else { return .scalar(.error(.num)) }
                    let r = Foundation.log(num) / Foundation.log(base)
                    return .scalar(r.isFinite ? .number(r) : .error(.num))
                }
            }

        case "PI":
            guard arguments.isEmpty else { return .scalar(.error(.value)) }
            return .scalar(.number(Double.pi))

        case "SIN":
            return evalUnaryNumericFunction(arguments: arguments, context: context) { .number(sin($0)) }

        case "COS":
            return evalUnaryNumericFunction(arguments: arguments, context: context) { .number(cos($0)) }

        case "TAN":
            return evalUnaryNumericFunction(arguments: arguments, context: context) { x in
                let r = tan(x)
                return r.isFinite ? .number(r) : .error(.num)
            }

        case "ASIN":
            return evalUnaryNumericFunction(arguments: arguments, context: context) { x in
                abs(x) > 1.0 ? .error(.num) : .number(asin(x))
            }

        case "ACOS":
            return evalUnaryNumericFunction(arguments: arguments, context: context) { x in
                abs(x) > 1.0 ? .error(.num) : .number(acos(x))
            }

        case "ATAN":
            return evalUnaryNumericFunction(arguments: arguments, context: context) { .number(atan($0)) }

        case "ATAN2":
            // Excel ATAN2(x_num, y_num): x first, y second; ATAN2(0, 0) -> #DIV/0!
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            switch evalNumberArg(arguments[0], context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let x):
                switch evalNumberArg(arguments[1], context: context) {
                case .failure(let e): return .scalar(.error(e))
                case .success(let y):
                    if x == 0.0 && y == 0.0 { return .scalar(.error(.div0)) }
                    return .scalar(.number(atan2(y, x)))
                }
            }

        case "RADIANS":
            return evalUnaryNumericFunction(arguments: arguments, context: context) { .number($0 * .pi / 180.0) }

        case "DEGREES":
            return evalUnaryNumericFunction(arguments: arguments, context: context) { .number($0 * 180.0 / .pi) }

        case "ROUND", "ROUNDUP", "ROUNDDOWN", "TRUNC":
            let maxArgs = 2
            let minArgs = (name == "TRUNC") ? 1 : 2
            guard arguments.count >= minArgs && arguments.count <= maxArgs else {
                return .scalar(.error(.value))
            }
            let numVal = evaluateAST(arguments[0], context: context)
            let digitsVal = arguments.count == 2
                ? evaluateAST(arguments[1], context: context)
                : .scalar(.number(0.0))
            let uses1904 = workbook.uses1904DateSystem
            return liftBinary(numVal, digitsVal) { a, b in
                switch Self.staticCoerceNumber(a, uses1904: uses1904) {
                case .failure(let e): return .error(e)
                case .success(let x):
                    switch Self.staticCoerceNumber(b, uses1904: uses1904) {
                    case .failure(let e): return .error(e)
                    case .success(let dRaw):
                        let d = Int(trunc(dRaw))
                        let r: Double
                        switch name {
                        case "ROUND":
                            r = ExcelMathHelpers.roundHalfAwayFromZero(x, digits: d)
                        case "ROUNDUP":
                            r = ExcelMathHelpers.roundAwayFromZero(x, digits: d)
                        default: // ROUNDDOWN and TRUNC
                            r = ExcelMathHelpers.roundTowardZero(x, digits: d)
                        }
                        return r.isFinite ? .number(r) : .error(.num)
                    }
                }
            }

        case "MROUND":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            switch (evalNumberArg(arguments[0], context: context), evalNumberArg(arguments[1], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let x), .success(let mult)):
                if mult == 0.0 || x == 0.0 { return .scalar(.number(0.0)) }
                if (x > 0 && mult < 0) || (x < 0 && mult > 0) { return .scalar(.error(.num)) }
                let q = ExcelMathHelpers.roundHalfAwayFromZero(x / mult, digits: 0)
                return .scalar(.number(q * mult))
            }

        case "CEILING":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            switch (evalNumberArg(arguments[0], context: context), evalNumberArg(arguments[1], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let x), .success(let sig)):
                if x == 0.0 || sig == 0.0 { return .scalar(.number(0.0)) }
                if x > 0 && sig < 0 { return .scalar(.error(.num)) }
                // Excel CEILING: if x < 0 && sig > 0, rounds toward zero (ceil(x / sig) * sig);
                // if x < 0 && sig < 0, rounds away from zero (ceil(x / sig) * sig since x/sig > 0!)
                let q = ceil((x / sig) - 1e-12)
                return .scalar(.number(q * sig))
            }

        case "CEILING.MATH":
            guard arguments.count >= 1 && arguments.count <= 3 else { return .scalar(.error(.value)) }
            switch evalNumberArg(arguments[0], context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let x):
                if x == 0.0 { return .scalar(.number(0.0)) }
                let sigRes = arguments.count >= 2
                    ? evalNumberArg(arguments[1], context: context, defaultIfOmitted: 1.0)
                    : .success(1.0)
                let modeRes = arguments.count >= 3
                    ? evalNumberArg(arguments[2], context: context, defaultIfOmitted: 0.0)
                    : .success(0.0)
                switch (sigRes, modeRes) {
                case (.failure(let e), _): return .scalar(.error(e))
                case (_, .failure(let e)): return .scalar(.error(e))
                case (.success(let rawSig), .success(let mode)):
                    let sig = abs(rawSig)
                    if sig == 0.0 { return .scalar(.number(0.0)) }
                    if x > 0 {
                        return .scalar(.number(ceil((x / sig) - 1e-12) * sig))
                    } else {
                        // Negative: mode == 0 rounds toward zero, mode != 0 rounds away from zero
                        if mode == 0.0 {
                            return .scalar(.number(ceil((x / sig) - 1e-12) * sig))
                        } else {
                            return .scalar(.number(floor((x / sig) + 1e-12) * sig))
                        }
                    }
                }
            }

        case "FLOOR":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            switch (evalNumberArg(arguments[0], context: context), evalNumberArg(arguments[1], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let x), .success(let sig)):
                if x == 0.0 { return .scalar(.number(0.0)) }
                if sig == 0.0 { return .scalar(.error(.div0)) }
                if x > 0 && sig < 0 { return .scalar(.error(.num)) }
                let q = floor((x / sig) + 1e-12)
                return .scalar(.number(q * sig))
            }

        case "FLOOR.MATH":
            guard arguments.count >= 1 && arguments.count <= 3 else { return .scalar(.error(.value)) }
            switch evalNumberArg(arguments[0], context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let x):
                if x == 0.0 { return .scalar(.number(0.0)) }
                let sigRes = arguments.count >= 2
                    ? evalNumberArg(arguments[1], context: context, defaultIfOmitted: 1.0)
                    : .success(1.0)
                let modeRes = arguments.count >= 3
                    ? evalNumberArg(arguments[2], context: context, defaultIfOmitted: 0.0)
                    : .success(0.0)
                switch (sigRes, modeRes) {
                case (.failure(let e), _): return .scalar(.error(e))
                case (_, .failure(let e)): return .scalar(.error(e))
                case (.success(let rawSig), .success(let mode)):
                    let sig = abs(rawSig)
                    if sig == 0.0 { return .scalar(.number(0.0)) }
                    if x > 0 {
                        return .scalar(.number(floor((x / sig) + 1e-12) * sig))
                    } else {
                        if mode == 0.0 {
                            return .scalar(.number(floor((x / sig) + 1e-12) * sig))
                        } else {
                            return .scalar(.number(ceil((x / sig) - 1e-12) * sig))
                        }
                    }
                }
            }

        case "MOD":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            let nVal = evaluateAST(arguments[0], context: context)
            let dVal = evaluateAST(arguments[1], context: context)
            let uses1904 = workbook.uses1904DateSystem
            return liftBinary(nVal, dVal) { a, b in
                switch (Self.staticCoerceNumber(a, uses1904: uses1904), Self.staticCoerceNumber(b, uses1904: uses1904)) {
                case (.failure(let e), _): return .error(e)
                case (_, .failure(let e)): return .error(e)
                case (.success(let n), .success(let d)):
                    if d == 0.0 { return .error(.div0) }
                    let r = n - d * floor(n / d)
                    return r.isFinite ? .number(r) : .error(.num)
                }
            }

        case "QUOTIENT":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            switch (evalNumberArg(arguments[0], context: context), evalNumberArg(arguments[1], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let n), .success(let d)):
                if d == 0.0 { return .scalar(.error(.div0)) }
                return .scalar(.number(trunc(n / d)))
            }

        case "POWER":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            let aVal = evaluateAST(arguments[0], context: context)
            let bVal = evaluateAST(arguments[1], context: context)
            let uses1904 = workbook.uses1904DateSystem
            return liftBinary(aVal, bVal) { a, b in
                switch (Self.staticCoerceNumber(a, uses1904: uses1904), Self.staticCoerceNumber(b, uses1904: uses1904)) {
                case (.failure(let e), _): return .error(e)
                case (_, .failure(let e)): return .error(e)
                case (.success(let base), .success(let exp)):
                    if base == 0.0 && exp == 0.0 { return .error(.num) }
                    if base == 0.0 && exp < 0.0 { return .error(.div0) }
                    if base < 0.0 && floor(exp) != exp { return .error(.num) }
                    let r = pow(base, exp)
                    return r.isFinite ? .number(r) : .error(.num)
                }
            }

        case "FACT":
            return evalUnaryNumericFunction(arguments: arguments, context: context) { x in
                if x < 0 { return .error(.num) }
                let n = Int(trunc(x))
                if n > 170 { return .error(.num) }
                if n <= 1 { return .number(1.0) }
                var acc = 1.0
                for k in 2...n { acc *= Double(k) }
                return acc.isFinite ? .number(acc) : .error(.num)
            }

        case "COMBIN":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            switch (evalNumberArg(arguments[0], context: context), evalNumberArg(arguments[1], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let nRaw), .success(let kRaw)):
                if nRaw < 0 || kRaw < 0 { return .scalar(.error(.num)) }
                let n = Int(trunc(nRaw))
                let k = Int(trunc(kRaw))
                if k > n { return .scalar(.error(.num)) }
                let effK = min(k, n - k)
                if effK == 0 { return .scalar(.number(1.0)) }
                var res = 1.0
                for i in 1...effK {
                    res = res * Double(n - effK + i) / Double(i)
                    if !res.isFinite { return .scalar(.error(.num)) }
                }
                return .scalar(.number(res.rounded()))
            }

        case "GCD":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let nums):
                if nums.isEmpty { return .scalar(.number(0.0)) }
                var g: Int64 = 0
                for d in nums {
                    if d < 0 || d > Double(Int64.max / 2) { return .scalar(.error(.num)) }
                    let v = Int64(trunc(d))
                    g = Self.gcd64(g, v)
                }
                return .scalar(.number(Double(g)))
            }

        case "LCM":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let nums):
                if nums.isEmpty { return .scalar(.number(0.0)) }
                var l: Double = 1.0
                for d in nums {
                    if d < 0 || d > Double(Int64.max / 2) { return .scalar(.error(.num)) }
                    let v = Int64(trunc(d))
                    if v == 0 { return .scalar(.number(0.0)) }
                    let g = Self.gcd64(Int64(l), v)
                    l = (l / Double(g)) * Double(v)
                    if !l.isFinite || l > 9.007199254740992e15 { return .scalar(.error(.num)) }
                }
                return .scalar(.number(l))
            }

        case "RAND":
            guard arguments.isEmpty else { return .scalar(.error(.value)) }
            return .scalar(.number(Double.random(in: 0.0..<1.0)))

        case "RANDBETWEEN":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            switch (evalNumberArg(arguments[0], context: context), evalNumberArg(arguments[1], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let lowRaw), .success(let highRaw)):
                let low = Int64(ceil(lowRaw))
                let high = Int64(floor(highRaw))
                guard low <= high else { return .scalar(.error(.num)) }
                return .scalar(.number(Double(Int64.random(in: low...high))))
            }

        case "SUBTOTAL":
            guard arguments.count >= 2 else { return .scalar(.error(.value)) }
            switch evalIntArg(arguments[0], context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let code):
                let ignoreHidden: Bool
                let baseFunc: Int
                if (1...11).contains(code) {
                    ignoreHidden = false
                    baseFunc = code
                } else if (101...111).contains(code) {
                    ignoreHidden = true
                    baseFunc = code - 100
                } else {
                    return .scalar(.error(.value))
                }
                let dataArgs = Array(arguments.dropFirst())
                return computeSubtotalOrAggregate(
                    functionCode: baseFunc,
                    dataArgs: dataArgs,
                    kParam: nil,
                    context: context,
                    ignoreNestedSubtotal: true,
                    ignoreHiddenRows: ignoreHidden,
                    ignoreErrors: false
                )
            }

        case "AGGREGATE":
            guard arguments.count >= 3 else { return .scalar(.error(.value)) }
            switch (evalIntArg(arguments[0], context: context), evalIntArg(arguments[1], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let funcNum), .success(let optCode)):
                guard (1...19).contains(funcNum), (0...7).contains(optCode) else {
                    return .scalar(.error(.value))
                }
                // Options 0..7 bitmask semantics in Excel:
                // 0: Ignore nested SUBTOTAL/AGGREGATE
                // 1: Ignore hidden rows + nested SUBTOTAL/AGGREGATE
                // 2: Ignore error values + nested SUBTOTAL/AGGREGATE
                // 3: Ignore hidden rows + error values + nested SUBTOTAL/AGGREGATE
                // 4: Ignore nothing
                // 5: Ignore hidden rows
                // 6: Ignore error values
                // 7: Ignore hidden rows + error values
                let ignoreNested = (0...3).contains(optCode)
                let ignoreHidden = (optCode == 1 || optCode == 3 || optCode == 5 || optCode == 7)
                let ignoreErrs = (optCode == 2 || optCode == 3 || optCode == 6 || optCode == 7)

                if funcNum >= 14 {
                    // Array form: AGGREGATE(func_num, options, array, k)
                    guard arguments.count == 4 else { return .scalar(.error(.value)) }
                    switch evalNumberArg(arguments[3], context: context) {
                    case .failure(let e): return .scalar(.error(e))
                    case .success(let kVal):
                        return computeSubtotalOrAggregate(
                            functionCode: funcNum,
                            dataArgs: [arguments[2]],
                            kParam: kVal,
                            context: context,
                            ignoreNestedSubtotal: ignoreNested,
                            ignoreHiddenRows: ignoreHidden,
                            ignoreErrors: ignoreErrs
                        )
                    }
                } else {
                    let dataArgs = Array(arguments.dropFirst(2))
                    return computeSubtotalOrAggregate(
                        functionCode: funcNum,
                        dataArgs: dataArgs,
                        kParam: nil,
                        context: context,
                        ignoreNestedSubtotal: ignoreNested,
                        ignoreHiddenRows: ignoreHidden,
                        ignoreErrors: ignoreErrs
                    )
                }
            }

        case "SEQUENCE":
            guard arguments.count >= 1 && arguments.count <= 4 else {
                return .scalar(.error(.value))
            }
            let rRes = evalIntArg(arguments[0], context: context, defaultIfOmitted: 1)
            let cRes = arguments.count >= 2 ? evalIntArg(arguments[1], context: context, defaultIfOmitted: 1) : .success(1)
            let sRes = arguments.count >= 3 ? evalNumberArg(arguments[2], context: context, defaultIfOmitted: 1.0) : .success(1.0)
            let stRes = arguments.count >= 4 ? evalNumberArg(arguments[3], context: context, defaultIfOmitted: 1.0) : .success(1.0)

            switch (rRes, cRes, sRes, stRes) {
            case (.failure(let e), _, _, _): return .scalar(.error(e))
            case (_, .failure(let e), _, _): return .scalar(.error(e))
            case (_, _, .failure(let e), _): return .scalar(.error(e))
            case (_, _, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let rows), .success(let cols), .success(let start), .success(let step)):
                guard rows >= 1 && cols >= 1 && rows <= CellAddress.maxRow && cols <= CellAddress.maxColumn else {
                    return .scalar(.error(.value))
                }
                var mat: [[ScalarValue]] = []
                mat.reserveCapacity(rows)
                var current = start
                for _ in 0..<rows {
                    var row: [ScalarValue] = []
                    row.reserveCapacity(cols)
                    for _ in 0..<cols {
                        row.append(.number(current))
                        current += step
                    }
                    mat.append(row)
                }
                return .array(mat)
            }

        case "MMULT":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            let aMat = valueToMatrix(evaluateAST(arguments[0], context: context))
            let bMat = valueToMatrix(evaluateAST(arguments[1], context: context))
            let m = aMat.count
            let n = aMat[0].count
            guard bMat.count == n else { return .scalar(.error(.value)) }
            let p = bMat[0].count
            let uses1904 = workbook.uses1904DateSystem

            var aNums = Array(repeating: Array(repeating: 0.0, count: n), count: m)
            for i in 0..<m {
                for k in 0..<n {
                    switch aMat[i][k] {
                    case .error(let e): return .scalar(.error(e))
                    case .number(let v): aNums[i][k] = v
                    case .date(let d): aNums[i][k] = ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
                    default: return .scalar(.error(.value))
                    }
                }
            }
            var bNums = Array(repeating: Array(repeating: 0.0, count: p), count: n)
            for k in 0..<n {
                for j in 0..<p {
                    switch bMat[k][j] {
                    case .error(let e): return .scalar(.error(e))
                    case .number(let v): bNums[k][j] = v
                    case .date(let d): bNums[k][j] = ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
                    default: return .scalar(.error(.value))
                    }
                }
            }

            var out: [[ScalarValue]] = []
            out.reserveCapacity(m)
            for i in 0..<m {
                var row: [ScalarValue] = []
                row.reserveCapacity(p)
                for j in 0..<p {
                    var sum = 0.0
                    for k in 0..<n {
                        sum += aNums[i][k] * bNums[k][j]
                    }
                    row.append(sum.isFinite ? .number(sum) : .error(.num))
                }
                out.append(row)
            }
            return .array(out)

        default:
            return nil
        }
    }

    private mutating func evalUnaryNumericFunction(
        arguments: [FormulaAST],
        context: EvaluationContext,
        op: (Double) -> ScalarValue
    ) -> FormulaValue {
        guard arguments.count == 1 else { return .scalar(.error(.value)) }
        let val = evaluateAST(arguments[0], context: context)
        let uses1904 = workbook.uses1904DateSystem
        return liftUnary(val) { scalar in
            switch Self.staticCoerceNumber(scalar, uses1904: uses1904) {
            case .success(let x): return op(x)
            case .failure(let e): return .error(e)
            }
        }
    }

    private static func gcd64(_ a: Int64, _ b: Int64) -> Int64 {
        var x = abs(a)
        var y = abs(b)
        while y != 0 {
            let t = x % y
            x = y
            y = t
        }
        return x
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
        if functionCode == 2 { // COUNT
            let scalars = collectAllScalars(
                arguments: dataArgs,
                context: context,
                ignoreNestedSubtotal: ignoreNestedSubtotal,
                ignoreHiddenRows: ignoreHiddenRows
            )
            var cnt = 0
            for s in scalars {
                switch s {
                case .number, .date: cnt += 1
                default: break
                }
            }
            return .scalar(.number(Double(cnt)))
        }
        if functionCode == 3 { // COUNTA
            let scalars = collectAllScalars(
                arguments: dataArgs,
                context: context,
                ignoreNestedSubtotal: ignoreNestedSubtotal,
                ignoreHiddenRows: ignoreHiddenRows
            )
            var cnt = 0
            for s in scalars {
                if ignoreErrors, case .error = s { continue }
                if s != .blank { cnt += 1 }
            }
            return .scalar(.number(Double(cnt)))
        }

        switch collectAggregateNumbers(
            arguments: dataArgs,
            context: context,
            includeLogicalAndTextInRefs: false,
            ignoreNestedSubtotal: ignoreNestedSubtotal,
            ignoreHiddenRows: ignoreHiddenRows,
            ignoreErrors: ignoreErrors
        ) {
        case .failure(let e):
            return .scalar(.error(e))
        case .success(let nums):
            switch functionCode {
            case 1: // AVERAGE
                guard !nums.isEmpty else { return .scalar(.error(.div0)) }
                return .scalar(.number(nums.reduce(0.0, +) / Double(nums.count)))
            case 4: // MAX
                return .scalar(.number(nums.max() ?? 0.0))
            case 5: // MIN
                return .scalar(.number(nums.min() ?? 0.0))
            case 6: // PRODUCT
                return .scalar(.number(nums.isEmpty ? 0.0 : nums.reduce(1.0, *)))
            case 7: // STDEV.S
                return .scalar(Self.computeVarianceOrStdev(nums, sample: true, stdev: true))
            case 8: // STDEV.P
                return .scalar(Self.computeVarianceOrStdev(nums, sample: false, stdev: true))
            case 9: // SUM
                return .scalar(.number(nums.reduce(0.0, +)))
            case 10: // VAR.S
                return .scalar(Self.computeVarianceOrStdev(nums, sample: true, stdev: false))
            case 11: // VAR.P
                return .scalar(Self.computeVarianceOrStdev(nums, sample: false, stdev: false))
            case 12: // MEDIAN
                return .scalar(Self.computeMedian(nums))
            case 13: // MODE.SNGL
                return .scalar(Self.computeModeSingle(nums))
            case 14: // LARGE
                return .scalar(Self.computeLargeOrSmall(nums, kRaw: kParam ?? 1.0, largest: true))
            case 15: // SMALL
                return .scalar(Self.computeLargeOrSmall(nums, kRaw: kParam ?? 1.0, largest: false))
            case 16: // PERCENTILE.INC
                return .scalar(Self.computePercentile(nums, k: kParam ?? 0.0, exclusive: false))
            case 17: // QUARTILE.INC
                return .scalar(Self.computeQuartile(nums, quartRaw: kParam ?? 0.0, exclusive: false))
            case 18: // PERCENTILE.EXC
                return .scalar(Self.computePercentile(nums, k: kParam ?? 0.0, exclusive: true))
            case 19: // QUARTILE.EXC
                return .scalar(Self.computeQuartile(nums, quartRaw: kParam ?? 0.0, exclusive: true))
            default:
                return .scalar(.error(.value))
            }
        }
    }

    // MARK: - 3. Statistical Functions (42 Functions)

    enum MultiCriteriaMode {
        case sum
        case average
        case count
        case max
        case min
    }

    private mutating func evaluateStatisticalFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) -> FormulaValue? {
        switch name {
        case "AVERAGE":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let nums):
                guard !nums.isEmpty else { return .scalar(.error(.div0)) }
                return .scalar(.number(nums.reduce(0.0, +) / Double(nums.count)))
            }

        case "AVERAGEA":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            switch collectAggregateNumbers(arguments: arguments, context: context, includeLogicalAndTextInRefs: true) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let nums):
                guard !nums.isEmpty else { return .scalar(.error(.div0)) }
                return .scalar(.number(nums.reduce(0.0, +) / Double(nums.count)))
            }

        case "AVERAGEIF":
            guard arguments.count >= 2 && arguments.count <= 3 else {
                return .scalar(.error(.value))
            }
            return evalSumIfOrAverageIf(arguments: arguments, context: context, isAverage: true)

        case "AVERAGEIFS":
            guard arguments.count >= 3 && arguments.count % 2 == 1 else {
                return .scalar(.error(.value))
            }
            return evalMultiCriteriaAggregate(arguments: arguments, context: context, mode: .average)

        case "COUNT":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            var cnt = 0
            for arg in arguments {
                if arg == .omitted { continue }
                let val = evaluateAST(arg, context: context)
                switch val {
                case .omitted:
                    break
                case .scalar(let s):
                    // Direct scalar argument in COUNT coerces numeric text/bool (`COUNT(1, "2", TRUE) == 3`)
                    if case .success = coerceToNumber(s), s != .blank {
                        cnt += 1
                    }
                case .lambda:
                    break
                case .array(let mat):
                    for row in mat {
                        for cell in row {
                            if case .number = cell { cnt += 1 } else if case .date = cell { cnt += 1 }
                        }
                    }
                case .reference(let ref):
                    for area in ref.areas {
                        for sIdx in area.sheetRange where sIdx >= 0 && sIdx < workbook.sheets.count {
                            let clamped = effectiveRange(for: area, onSheet: sIdx)
                            for r in clamped.start.row...clamped.end.row {
                                for c in clamped.start.column...clamped.end.column {
                                    let cell = readSingleCell(sheetIndex: sIdx, address: CellAddress(uncheckedRow: r, column: c))
                                    if case .number = cell { cnt += 1 } else if case .date = cell { cnt += 1 }
                                }
                            }
                        }
                    }
                }
            }
            return .scalar(.number(Double(cnt)))

        case "COUNTA":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            var cnt = 0
            for arg in arguments {
                if arg == .omitted {
                    cnt += 1
                    continue
                }
                let scalars = collectAllScalars(arguments: [arg], context: context)
                for s in scalars where s != .blank {
                    cnt += 1
                }
            }
            return .scalar(.number(Double(cnt)))

        case "COUNTBLANK":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let val = evaluateAST(arguments[0], context: context)
            var cnt = 0
            let mat = valueToMatrix(val)
            for row in mat {
                for cell in row {
                    if cell == .blank {
                        cnt += 1
                    } else if case .text(let s) = cell, s.isEmpty {
                        cnt += 1
                    }
                }
            }
            return .scalar(.number(Double(cnt)))

        case "COUNTIF":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            return evalMultiCriteriaAggregate(arguments: arguments, context: context, mode: .count)

        case "COUNTIFS":
            guard arguments.count >= 2 && arguments.count % 2 == 0 else {
                return .scalar(.error(.value))
            }
            return evalMultiCriteriaAggregate(arguments: arguments, context: context, mode: .count)

        case "MAX":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let nums): return .scalar(.number(nums.max() ?? 0.0))
            }

        case "MAXA":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            switch collectAggregateNumbers(arguments: arguments, context: context, includeLogicalAndTextInRefs: true) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let nums): return .scalar(.number(nums.max() ?? 0.0))
            }

        case "MAXIFS":
            guard arguments.count >= 3 && arguments.count % 2 == 1 else {
                return .scalar(.error(.value))
            }
            return evalMultiCriteriaAggregate(arguments: arguments, context: context, mode: .max)

        case "MIN":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let nums): return .scalar(.number(nums.min() ?? 0.0))
            }

        case "MINA":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            switch collectAggregateNumbers(arguments: arguments, context: context, includeLogicalAndTextInRefs: true) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let nums): return .scalar(.number(nums.min() ?? 0.0))
            }

        case "MINIFS":
            guard arguments.count >= 3 && arguments.count % 2 == 1 else {
                return .scalar(.error(.value))
            }
            return evalMultiCriteriaAggregate(arguments: arguments, context: context, mode: .min)

        case "MEDIAN":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let nums): return .scalar(Self.computeMedian(nums))
            }

        case "MODE", "MODE.SNGL":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let nums): return .scalar(Self.computeModeSingle(nums))
            }

        case "STDEV", "STDEV.S":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let nums): return .scalar(Self.computeVarianceOrStdev(nums, sample: true, stdev: true))
            }

        case "STDEVP", "STDEV.P":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let nums): return .scalar(Self.computeVarianceOrStdev(nums, sample: false, stdev: true))
            }

        case "VAR", "VAR.S":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let nums): return .scalar(Self.computeVarianceOrStdev(nums, sample: true, stdev: false))
            }

        case "VARP", "VAR.P":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let nums): return .scalar(Self.computeVarianceOrStdev(nums, sample: false, stdev: false))
            }

        case "PERCENTILE", "PERCENTILE.INC":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            switch (collectAggregateNumbers(arguments: [arguments[0]], context: context),
                    evalNumberArg(arguments[1], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let nums), .success(let k)):
                return .scalar(Self.computePercentile(nums, k: k, exclusive: false))
            }

        case "PERCENTILE.EXC":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            switch (collectAggregateNumbers(arguments: [arguments[0]], context: context),
                    evalNumberArg(arguments[1], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let nums), .success(let k)):
                return .scalar(Self.computePercentile(nums, k: k, exclusive: true))
            }

        case "QUARTILE", "QUARTILE.INC":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            switch (collectAggregateNumbers(arguments: [arguments[0]], context: context),
                    evalNumberArg(arguments[1], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let nums), .success(let q)):
                return .scalar(Self.computeQuartile(nums, quartRaw: q, exclusive: false))
            }

        case "QUARTILE.EXC":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            switch (collectAggregateNumbers(arguments: [arguments[0]], context: context),
                    evalNumberArg(arguments[1], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let nums), .success(let q)):
                return .scalar(Self.computeQuartile(nums, quartRaw: q, exclusive: true))
            }

        case "RANK", "RANK.EQ", "RANK.AVG":
            guard arguments.count >= 2 && arguments.count <= 3 else { return .scalar(.error(.value)) }
            switch (evalNumberArg(arguments[0], context: context),
                    collectAggregateNumbers(arguments: [arguments[1]], context: context),
                    arguments.count == 3 ? evalNumberArg(arguments[2], context: context, defaultIfOmitted: 0.0) : .success(0.0)) {
            case (.failure(let e), _, _): return .scalar(.error(e))
            case (_, .failure(let e), _): return .scalar(.error(e))
            case (_, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let target), .success(let nums), .success(let order)):
                guard !nums.isEmpty else { return .scalar(.error(.na)) }
                let ascending = (order != 0.0)
                let sorted = ascending ? nums.sorted(by: <) : nums.sorted(by: >)
                var matchIndices: [Int] = []
                for (i, v) in sorted.enumerated() where abs(v - target) <= 1e-12 * max(1.0, max(abs(v), abs(target))) {
                    matchIndices.append(i + 1)
                }
                guard let firstRank = matchIndices.first else {
                    return .scalar(.error(.na))
                }
                if name == "RANK.AVG" {
                    let avg = Double(matchIndices.reduce(0, +)) / Double(matchIndices.count)
                    return .scalar(.number(avg))
                }
                return .scalar(.number(Double(firstRank)))
            }

        case "LARGE", "SMALL":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            switch (collectAggregateNumbers(arguments: [arguments[0]], context: context),
                    evalNumberArg(arguments[1], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let nums), .success(let k)):
                return .scalar(Self.computeLargeOrSmall(nums, kRaw: k, largest: name == "LARGE"))
            }

        case "GEOMEAN":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let nums):
                guard !nums.isEmpty else { return .scalar(.error(.num)) }
                var logSum = 0.0
                for v in nums {
                    if v <= 0.0 { return .scalar(.error(.num)) }
                    logSum += Foundation.log(v)
                }
                return .scalar(.number(exp(logSum / Double(nums.count))))
            }

        case "HARMEAN":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let nums):
                guard !nums.isEmpty else { return .scalar(.error(.num)) }
                var invSum = 0.0
                for v in nums {
                    if v <= 0.0 { return .scalar(.error(.num)) }
                    invSum += 1.0 / v
                }
                return .scalar(.number(Double(nums.count) / invSum))
            }

        case "CORREL", "SLOPE", "INTERCEPT":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            let yMat = valueToMatrix(evaluateAST(arguments[0], context: context))
            let xMat = valueToMatrix(evaluateAST(arguments[1], context: context))
            let yFlat = yMat.flatMap { $0 }
            let xFlat = xMat.flatMap { $0 }
            guard yFlat.count == xFlat.count else { return .scalar(.error(.na)) }

            let uses1904 = workbook.uses1904DateSystem
            var xs: [Double] = []
            var ys: [Double] = []
            for idx in 0..<yFlat.count {
                if case .error(let e) = yFlat[idx] { return .scalar(.error(e)) }
                if case .error(let e) = xFlat[idx] { return .scalar(.error(e)) }
                let yn: Double?
                switch yFlat[idx] {
                case .number(let n): yn = n
                case .date(let d): yn = ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
                default: yn = nil
                }
                let xn: Double?
                switch xFlat[idx] {
                case .number(let n): xn = n
                case .date(let d): xn = ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
                default: xn = nil
                }
                if let xn, let yn {
                    xs.append(xn)
                    ys.append(yn)
                }
            }
            guard xs.count >= 2 else { return .scalar(.error(.div0)) }
            let meanX = xs.reduce(0.0, +) / Double(xs.count)
            let meanY = ys.reduce(0.0, +) / Double(ys.count)
            var sxx = 0.0
            var syy = 0.0
            var sxy = 0.0
            for idx in 0..<xs.count {
                let dx = xs[idx] - meanX
                let dy = ys[idx] - meanY
                sxx += dx * dx
                syy += dy * dy
                sxy += dx * dy
            }
            if name == "CORREL" {
                let denom = sqrt(sxx * syy)
                guard denom > 0.0 else { return .scalar(.error(.div0)) }
                return .scalar(.number(max(-1.0, min(1.0, sxy / denom))))
            }
            guard sxx > 0.0 else { return .scalar(.error(.div0)) }
            let slope = sxy / sxx
            if name == "SLOPE" {
                return .scalar(.number(slope))
            }
            return .scalar(.number(meanY - slope * meanX))

        default:
            return nil
        }
    }

    private mutating func evalSumIfOrAverageIf(
        arguments: [FormulaAST],
        context: EvaluationContext,
        isAverage: Bool
    ) -> FormulaValue {
        let rangeVal = evaluateAST(arguments[0], context: context)
        let criteriaScalar = evalScalarArg(arguments[1], context: context)
        if case .error(let e) = criteriaScalar { return .scalar(.error(e)) }

        let condMat = valueToMatrix(rangeVal)
        let rows = condMat.count
        let cols = condMat[0].count

        let targetMat: [[ScalarValue]]
        if arguments.count == 3 && arguments[2] != .omitted {
            let thirdVal = evaluateAST(arguments[2], context: context)
            // Excel SUMIF/AVERAGEIF quirk: if 3rd arg is a reference, anchor at its top-left with `range`'s rows x cols
            if case .reference(let ref) = thirdVal,
               ref.areas.count == 1,
               let area = ref.areas.first,
               !area.is3D {
                let origin = area.rawRange.normalized.start
                var custom: [[ScalarValue]] = []
                custom.reserveCapacity(rows)
                for rOff in 0..<rows {
                    var row: [ScalarValue] = []
                    row.reserveCapacity(cols)
                    for cOff in 0..<cols {
                        let r = origin.row + rOff
                        let c = origin.column + cOff
                        if r <= CellAddress.maxRow && c <= CellAddress.maxColumn {
                            row.append(readSingleCell(sheetIndex: area.startSheetIndex, address: CellAddress(uncheckedRow: r, column: c)))
                        } else {
                            row.append(.blank)
                        }
                    }
                    custom.append(row)
                }
                targetMat = custom
            } else {
                let m = valueToMatrix(thirdVal)
                guard m.count == rows && m[0].count == cols else {
                    return .scalar(.error(.value))
                }
                targetMat = m
            }
        } else {
            targetMat = condMat
        }

        let matcher = CriteriaMatcher(criteria: criteriaScalar, uses1904DateSystem: workbook.uses1904DateSystem)
        let uses1904 = workbook.uses1904DateSystem
        var sum = 0.0
        var count = 0
        for r in 0..<rows {
            for c in 0..<cols where matcher.matches(condMat[r][c]) {
                let tv = targetMat[r][c]
                switch tv {
                case .error(let e):
                    return .scalar(.error(e))
                case .number(let n):
                    sum += n
                    count += 1
                case .date(let d):
                    sum += ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
                    count += 1
                default:
                    break
                }
            }
        }
        if isAverage {
            guard count > 0 else { return .scalar(.error(.div0)) }
            return .scalar(.number(sum / Double(count)))
        }
        return .scalar(.number(sum))
    }

    private mutating func evalMultiCriteriaAggregate(
        arguments: [FormulaAST],
        context: EvaluationContext,
        mode: MultiCriteriaMode
    ) -> FormulaValue {
        let hasTargetRange = (mode != .count)
        let targetMat: [[ScalarValue]]
        let pairStartIdx: Int

        if hasTargetRange {
            targetMat = valueToMatrix(evaluateAST(arguments[0], context: context))
            pairStartIdx = 1
        } else {
            targetMat = valueToMatrix(evaluateAST(arguments[0], context: context))
            pairStartIdx = 0
        }

        let rows = targetMat.count
        let cols = targetMat[0].count
        let uses1904 = workbook.uses1904DateSystem

        var criteriaPairs: [(matrix: [[ScalarValue]], matcher: CriteriaMatcher)] = []
        for idx in stride(from: pairStartIdx, to: arguments.count, by: 2) {
            let cMat = (idx == 0 && !hasTargetRange)
                ? targetMat
                : valueToMatrix(evaluateAST(arguments[idx], context: context))
            guard cMat.count == rows && cMat[0].count == cols else {
                return .scalar(.error(.value))
            }
            let critVal = evalScalarArg(arguments[idx + 1], context: context)
            if case .error(let e) = critVal { return .scalar(.error(e)) }
            let matcher = CriteriaMatcher(criteria: critVal, uses1904DateSystem: uses1904)
            criteriaPairs.append((cMat, matcher))
        }

        var matchCount = 0
        var sum = 0.0
        var numericCount = 0
        var bestMax: Double?
        var bestMin: Double?

        for r in 0..<rows {
            for c in 0..<cols {
                var allMatched = true
                for pair in criteriaPairs where !pair.matcher.matches(pair.matrix[r][c]) {
                    allMatched = false
                    break
                }
                guard allMatched else { continue }
                matchCount += 1

                if hasTargetRange {
                    switch targetMat[r][c] {
                    case .error(let e):
                        return .scalar(.error(e))
                    case .number(let n):
                        sum += n
                        numericCount += 1
                        bestMax = bestMax.map { max($0, n) } ?? n
                        bestMin = bestMin.map { min($0, n) } ?? n
                    case .date(let d):
                        let n = ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
                        sum += n
                        numericCount += 1
                        bestMax = bestMax.map { max($0, n) } ?? n
                        bestMin = bestMin.map { min($0, n) } ?? n
                    default:
                        break
                    }
                }
            }
        }

        switch mode {
        case .count:
            return .scalar(.number(Double(matchCount)))
        case .sum:
            return .scalar(.number(sum))
        case .average:
            guard numericCount > 0 else { return .scalar(.error(.div0)) }
            return .scalar(.number(sum / Double(numericCount)))
        case .max:
            return .scalar(.number(bestMax ?? 0.0))
        case .min:
            return .scalar(.number(bestMin ?? 0.0))
        }
    }

    static func computeVarianceOrStdev(_ nums: [Double], sample: Bool, stdev: Bool) -> ScalarValue {
        let minCount = sample ? 2 : 1
        guard nums.count >= minCount else { return .error(.div0) }
        let mean = nums.reduce(0.0, +) / Double(nums.count)
        let sqSum = nums.reduce(0.0) { acc, v in
            let d = v - mean
            return acc + d * d
        }
        let denom = Double(sample ? (nums.count - 1) : nums.count)
        let variance = sqSum / denom
        let res = stdev ? sqrt(variance) : variance
        return res.isFinite ? .number(res) : .error(.num)
    }

    static func computeMedian(_ nums: [Double]) -> ScalarValue {
        guard !nums.isEmpty else { return .error(.num) }
        let sorted = nums.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return .number(sorted[mid])
        }
        return .number((sorted[mid - 1] + sorted[mid]) / 2.0)
    }

    static func computeModeSingle(_ nums: [Double]) -> ScalarValue {
        guard nums.count >= 2 else { return .error(.na) }
        var counts: [Double: Int] = [:]
        var firstSeen: [Double: Int] = [:]
        for (idx, v) in nums.enumerated() {
            counts[v, default: 0] += 1
            if firstSeen[v] == nil { firstSeen[v] = idx }
        }
        var bestVal: Double?
        var bestCount = 1 // Must appear at least twice
        var bestIdx = Int.max
        for (v, cnt) in counts where cnt > 1 {
            let fIdx = firstSeen[v] ?? Int.max
            if cnt > bestCount || (cnt == bestCount && fIdx < bestIdx) {
                bestCount = cnt
                bestVal = v
                bestIdx = fIdx
            }
        }
        guard let modeVal = bestVal else { return .error(.na) }
        return .number(modeVal)
    }

    static func computeLargeOrSmall(_ nums: [Double], kRaw: Double, largest: Bool) -> ScalarValue {
        guard !nums.isEmpty, kRaw >= 1.0 else { return .error(.num) }
        let k = Int(trunc(kRaw))
        guard k == Int(kRaw) || abs(kRaw - Double(k)) < 1e-12 else {
            // Excel truncates integer or requires integer k in 1...n; Excel actually rejects non-integer? No, LARGE(arr, 1)
            if k < 1 || k > nums.count { return .error(.num) }
            let sorted = largest ? nums.sorted(by: >) : nums.sorted(by: <)
            return .number(sorted[k - 1])
        }
        guard k >= 1 && k <= nums.count else { return .error(.num) }
        let sorted = largest ? nums.sorted(by: >) : nums.sorted(by: <)
        return .number(sorted[k - 1])
    }

    static func computePercentile(_ nums: [Double], k: Double, exclusive: Bool) -> ScalarValue {
        guard !nums.isEmpty else { return .error(.num) }
        let sorted = nums.sorted()
        let n = sorted.count
        if !exclusive {
            guard k >= 0.0 && k <= 1.0 else { return .error(.num) }
            if n == 1 { return .number(sorted[0]) }
            let pos = k * Double(n - 1)
            let low = Int(floor(pos))
            let high = min(n - 1, low + 1)
            let frac = pos - Double(low)
            return .number(sorted[low] + frac * (sorted[high] - sorted[low]))
        } else {
            let minK = 1.0 / Double(n + 1)
            let maxK = Double(n) / Double(n + 1)
            guard k >= minK - 1e-15 && k <= maxK + 1e-15 && k > 0.0 && k < 1.0 else {
                return .error(.num)
            }
            let pos = k * Double(n + 1) - 1.0
            let low = max(0, Int(floor(pos)))
            let high = min(n - 1, low + 1)
            let frac = max(0.0, pos - Double(low))
            return .number(sorted[low] + frac * (sorted[high] - sorted[low]))
        }
    }

    static func computeQuartile(_ nums: [Double], quartRaw: Double, exclusive: Bool) -> ScalarValue {
        let q = Int(trunc(quartRaw))
        if !exclusive {
            guard quartRaw >= 0.0 && q >= 0 && q <= 4 else { return .error(.num) }
            return computePercentile(nums, k: Double(q) * 0.25, exclusive: false)
        } else {
            guard quartRaw >= 1.0 && q >= 1 && q <= 3 else { return .error(.num) }
            return computePercentile(nums, k: Double(q) * 0.25, exclusive: true)
        }
    }
}

// MARK: - 4. Lookup, Reference & Dynamic Array Functions (25 Functions)

extension FormulaEvaluationEngine {
    mutating func evaluateLookupReferenceFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) -> FormulaValue? {
        switch name {
        case "CHOOSE":
            guard arguments.count >= 2 else { return .scalar(.error(.value)) }
            let idxVal = evaluateAST(arguments[0], context: context)
            let idxMat = valueToMatrix(idxVal)
            if idxMat.count == 1 && idxMat[0].count == 1 {
                switch coerceToNumber(idxMat[0][0]) {
                case .failure(let e): return .scalar(.error(e))
                case .success(let d):
                    let idx = Int(trunc(d))
                    guard idx >= 1 && idx < arguments.count else { return .scalar(.error(.value)) }
                    let chosen = arguments[idx]
                    return chosen == .omitted ? .scalar(.number(0.0)) : evaluateAST(chosen, context: context)
                }
            }
            // Array index_num (e.g. CHOOSE({1,2}, A1:A3, B1:B3))
            // Flatten 1D horizontal `{1,2}` or vertical `{1;2}` index selector
            let isHorizontal = (idxMat.count == 1 && idxMat[0].count > 1)
            let isVertical = (idxMat[0].count == 1 && idxMat.count > 1)
            if isHorizontal {
                var colMatrices: [[[ScalarValue]]] = []
                var maxRows = 1
                for cell in idxMat[0] {
                    switch coerceToNumber(cell) {
                    case .failure(let e): return .scalar(.error(e))
                    case .success(let d):
                        let k = Int(trunc(d))
                        guard k >= 1 && k < arguments.count else { return .scalar(.error(.value)) }
                        let m = valueToMatrix(evaluateAST(arguments[k], context: context))
                        maxRows = max(maxRows, m.count)
                        colMatrices.append(m)
                    }
                }
                var out = Array(repeating: Array(repeating: ScalarValue.blank, count: colMatrices.count), count: maxRows)
                for (cIdx, m) in colMatrices.enumerated() {
                    for r in 0..<maxRows {
                        out[r][cIdx] = m.count == 1 ? m[0][0] : (r < m.count ? m[r][0] : .error(.na))
                    }
                }
                return .array(out)
            } else if isVertical {
                var out: [[ScalarValue]] = []
                for row in idxMat {
                    switch coerceToNumber(row[0]) {
                    case .failure(let e): return .scalar(.error(e))
                    case .success(let d):
                        let k = Int(trunc(d))
                        guard k >= 1 && k < arguments.count else { return .scalar(.error(.value)) }
                        let m = valueToMatrix(evaluateAST(arguments[k], context: context))
                        out.append(m[0])
                    }
                }
                return .array(out)
            }
            return .scalar(.error(.value))

        case "VLOOKUP":
            guard arguments.count >= 3 && arguments.count <= 4 else { return .scalar(.error(.value)) }
            let lookupVal = evalScalarArg(arguments[0], context: context)
            if case .error(let e) = lookupVal { return .scalar(.error(e)) }
            let tableMat = valueToMatrix(evaluateAST(arguments[1], context: context))
            switch (evalIntArg(arguments[2], context: context),
                    arguments.count == 4 ? evalBoolArg(arguments[3], context: context, defaultIfOmitted: true) : .success(true)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let colIdx), .success(let approx)):
                if colIdx < 1 { return .scalar(.error(.value)) }
                if colIdx > tableMat[0].count { return .scalar(.error(.ref)) }
                let firstCol = tableMat.map { $0[0] }
                let matchMode = approx ? -1 : 0 // approx = exact or next smaller (sorted asc), exact = exact/wildcard
                let useWildcard = !approx && (ifTextHasWildcard(lookupVal))
                guard let rowFound = findVectorMatchIndex(
                    lookupValue: lookupVal,
                    vector: firstCol,
                    matchMode: useWildcard ? 2 : matchMode,
                    searchMode: approx ? 2 : 1,
                    legacyApproxScan: approx
                ) else {
                    return .scalar(.error(.na))
                }
                return .scalar(tableMat[rowFound][colIdx - 1])
            }

        case "HLOOKUP":
            guard arguments.count >= 3 && arguments.count <= 4 else { return .scalar(.error(.value)) }
            let lookupVal = evalScalarArg(arguments[0], context: context)
            if case .error(let e) = lookupVal { return .scalar(.error(e)) }
            let tableMat = valueToMatrix(evaluateAST(arguments[1], context: context))
            switch (evalIntArg(arguments[2], context: context),
                    arguments.count == 4 ? evalBoolArg(arguments[3], context: context, defaultIfOmitted: true) : .success(true)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let rowIdx), .success(let approx)):
                if rowIdx < 1 { return .scalar(.error(.value)) }
                if rowIdx > tableMat.count { return .scalar(.error(.ref)) }
                let firstRow = tableMat[0]
                let matchMode = approx ? -1 : 0
                let useWildcard = !approx && ifTextHasWildcard(lookupVal)
                guard let colFound = findVectorMatchIndex(
                    lookupValue: lookupVal,
                    vector: firstRow,
                    matchMode: useWildcard ? 2 : matchMode,
                    searchMode: approx ? 2 : 1,
                    legacyApproxScan: approx
                ) else {
                    return .scalar(.error(.na))
                }
                return .scalar(tableMat[rowIdx - 1][colFound])
            }

        case "MATCH":
            guard arguments.count >= 2 && arguments.count <= 3 else { return .scalar(.error(.value)) }
            let lookupVal = evalScalarArg(arguments[0], context: context)
            if case .error(let e) = lookupVal { return .scalar(.error(e)) }
            let arrMat = valueToMatrix(evaluateAST(arguments[1], context: context))
            guard arrMat.count == 1 || arrMat[0].count == 1 else {
                return .scalar(.error(.na))
            }
            let vector = arrMat.count == 1 ? arrMat[0] : arrMat.map { $0[0] }
            let typeRes = arguments.count == 3
                ? evalIntArg(arguments[2], context: context, defaultIfOmitted: 1)
                : .success(1)
            switch typeRes {
            case .failure(let e):
                return .scalar(.error(e))
            case .success(let matchType):
                let foundIdx: Int?
                if matchType == 0 {
                    let mode = ifTextHasWildcard(lookupVal) ? 2 : 0
                    foundIdx = findVectorMatchIndex(lookupValue: lookupVal, vector: vector, matchMode: mode, searchMode: 1, legacyApproxScan: false)
                } else if matchType > 0 {
                    foundIdx = findVectorMatchIndex(lookupValue: lookupVal, vector: vector, matchMode: -1, searchMode: 1, legacyApproxScan: true)
                } else {
                    foundIdx = findLegacyDescendingMatch(lookupValue: lookupVal, vector: vector)
                }
                guard let idx = foundIdx else { return .scalar(.error(.na)) }
                return .scalar(.number(Double(idx + 1)))
            }

        case "XMATCH":
            guard arguments.count >= 2 && arguments.count <= 4 else { return .scalar(.error(.value)) }
            let lookupVal = evalScalarArg(arguments[0], context: context)
            if case .error(let e) = lookupVal { return .scalar(.error(e)) }
            let arrMat = valueToMatrix(evaluateAST(arguments[1], context: context))
            guard arrMat.count == 1 || arrMat[0].count == 1 else {
                return .scalar(.error(.value))
            }
            let vector = arrMat.count == 1 ? arrMat[0] : arrMat.map { $0[0] }
            let mRes = arguments.count >= 3 ? evalIntArg(arguments[2], context: context, defaultIfOmitted: 0) : .success(0)
            let sRes = arguments.count >= 4 ? evalIntArg(arguments[3], context: context, defaultIfOmitted: 1) : .success(1)
            switch (mRes, sRes) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let matchMode), .success(let searchMode)):
                guard [-1, 0, 1, 2].contains(matchMode), [-2, -1, 1, 2].contains(searchMode) else {
                    return .scalar(.error(.value))
                }
                if matchMode == 2 && (searchMode == 2 || searchMode == -2) {
                    return .scalar(.error(.value))
                }
                guard let idx = findVectorMatchIndex(
                    lookupValue: lookupVal,
                    vector: vector,
                    matchMode: matchMode,
                    searchMode: searchMode,
                    legacyApproxScan: false
                ) else {
                    return .scalar(.error(.na))
                }
                return .scalar(.number(Double(idx + 1)))
            }

        case "XLOOKUP":
            guard arguments.count >= 3 && arguments.count <= 6 else { return .scalar(.error(.value)) }
            let lookupVal = evalScalarArg(arguments[0], context: context)
            if case .error(let e) = lookupVal { return .scalar(.error(e)) }
            let lookupArrVal = evaluateAST(arguments[1], context: context)
            let returnArrVal = evaluateAST(arguments[2], context: context)

            let lookupMat = valueToMatrix(lookupArrVal)
            let isVerticalLookup: Bool
            let vector: [ScalarValue]
            if lookupMat[0].count == 1 {
                isVerticalLookup = true
                vector = lookupMat.map { $0[0] }
            } else if lookupMat.count == 1 {
                isVerticalLookup = false
                vector = lookupMat[0]
            } else {
                return .scalar(.error(.value))
            }

            let mRes = arguments.count >= 5 ? evalIntArg(arguments[4], context: context, defaultIfOmitted: 0) : .success(0)
            let sRes = arguments.count >= 6 ? evalIntArg(arguments[5], context: context, defaultIfOmitted: 1) : .success(1)
            switch (mRes, sRes) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let matchMode), .success(let searchMode)):
                guard [-1, 0, 1, 2].contains(matchMode), [-2, -1, 1, 2].contains(searchMode) else {
                    return .scalar(.error(.value))
                }
                if matchMode == 2 && (searchMode == 2 || searchMode == -2) {
                    return .scalar(.error(.value))
                }

                guard let foundIdx = findVectorMatchIndex(
                    lookupValue: lookupVal,
                    vector: vector,
                    matchMode: matchMode,
                    searchMode: searchMode,
                    legacyApproxScan: false
                ) else {
                    if arguments.count >= 4 && arguments[3] != .omitted {
                        return evaluateAST(arguments[3], context: context)
                    }
                    return .scalar(.error(.na))
                }

                // If return_array is a Reference, return the sliced Reference!
                if case .reference(let retRef) = returnArrVal,
                   retRef.areas.count == 1,
                   let retArea = retRef.areas.first,
                   !retArea.is3D {
                    let clamped = effectiveRange(for: retArea, onSheet: retArea.startSheetIndex)
                    if isVerticalLookup {
                        guard clamped.rowCount == vector.count else { return .scalar(.error(.value)) }
                        let targetRow = clamped.start.row + foundIdx
                        let r = CellRange(
                            uncheckedStart: CellAddress(uncheckedRow: targetRow, column: clamped.start.column),
                            end: CellAddress(uncheckedRow: targetRow, column: clamped.end.column)
                        )
                        return .reference(EvaluatedReference(area: ReferenceArea(
                            startSheetIndex: retArea.startSheetIndex,
                            endSheetIndex: retArea.startSheetIndex,
                            rawRange: r
                        )))
                    } else {
                        guard clamped.columnCount == vector.count else { return .scalar(.error(.value)) }
                        let targetCol = clamped.start.column + foundIdx
                        let r = CellRange(
                            uncheckedStart: CellAddress(uncheckedRow: clamped.start.row, column: targetCol),
                            end: CellAddress(uncheckedRow: clamped.end.row, column: targetCol)
                        )
                        return .reference(EvaluatedReference(area: ReferenceArea(
                            startSheetIndex: retArea.startSheetIndex,
                            endSheetIndex: retArea.startSheetIndex,
                            rawRange: r
                        )))
                    }
                }

                let retMat = valueToMatrix(returnArrVal)
                if isVerticalLookup {
                    guard retMat.count == vector.count else { return .scalar(.error(.value)) }
                    let rowSlice = retMat[foundIdx]
                    return rowSlice.count == 1 ? .scalar(rowSlice[0]) : .array([rowSlice])
                } else {
                    guard retMat[0].count == vector.count else { return .scalar(.error(.value)) }
                    let colSlice = retMat.map { [$0[foundIdx]] }
                    return colSlice.count == 1 ? .scalar(colSlice[0][0]) : .array(colSlice)
                }
            }

        case "LOOKUP":
            guard arguments.count >= 2 && arguments.count <= 3 else { return .scalar(.error(.value)) }
            let lookupVal = evalScalarArg(arguments[0], context: context)
            if case .error(let e) = lookupVal { return .scalar(.error(e)) }
            let secondMat = valueToMatrix(evaluateAST(arguments[1], context: context))

            if arguments.count == 3 {
                // Vector form: LOOKUP(lookup_value, lookup_vector, result_vector)
                let lookupVec = secondMat.count == 1 ? secondMat[0] : secondMat.map { $0[0] }
                let resMat = valueToMatrix(evaluateAST(arguments[2], context: context))
                let resVec = resMat.count == 1 ? resMat[0] : resMat.map { $0[0] }
                guard let idx = findVectorMatchIndex(
                    lookupValue: lookupVal,
                    vector: lookupVec,
                    matchMode: -1,
                    searchMode: 1,
                    legacyApproxScan: true
                ) else {
                    return .scalar(.error(.na))
                }
                guard idx < resVec.count else { return .scalar(.error(.na)) }
                return .scalar(resVec[idx])
            } else {
                // Array form: if wider than tall -> search first row & return last row; else search first col & return last col
                let rows = secondMat.count
                let cols = secondMat[0].count
                if cols > rows {
                    let firstRow = secondMat[0]
                    guard let idx = findVectorMatchIndex(
                        lookupValue: lookupVal,
                        vector: firstRow,
                        matchMode: -1,
                        searchMode: 1,
                        legacyApproxScan: true
                    ) else {
                        return .scalar(.error(.na))
                    }
                    return .scalar(secondMat[rows - 1][idx])
                } else {
                    let firstCol = secondMat.map { $0[0] }
                    guard let idx = findVectorMatchIndex(
                        lookupValue: lookupVal,
                        vector: firstCol,
                        matchMode: -1,
                        searchMode: 1,
                        legacyApproxScan: true
                    ) else {
                        return .scalar(.error(.na))
                    }
                    return .scalar(secondMat[idx][cols - 1])
                }
            }

        case "INDEX":
            guard arguments.count >= 2 && arguments.count <= 4 else { return .scalar(.error(.value)) }
            let source = evaluateAST(arguments[0], context: context)
            if case .scalar(.error(let e)) = source { return .scalar(.error(e)) }

            let rowRes = evalIntArg(arguments[1], context: context, defaultIfOmitted: 0)
            let hasExplicitCol = arguments.count >= 3
            let colRes = hasExplicitCol ? evalIntArg(arguments[2], context: context, defaultIfOmitted: 0) : .success(1)
            let areaRes = arguments.count == 4 ? evalIntArg(arguments[3], context: context, defaultIfOmitted: 1) : .success(1)

            switch (rowRes, colRes, areaRes) {
            case (.failure(let e), _, _): return .scalar(.error(e))
            case (_, .failure(let e), _): return .scalar(.error(e))
            case (_, _, .failure(let e)): return .scalar(.error(e))
            case (.success(var rowNum), .success(var colNum), .success(let areaNum)):
                guard rowNum >= 0 && colNum >= 0 && areaNum >= 1 else {
                    return .scalar(.error(.value))
                }

                if case .reference(let ref) = source {
                    guard areaNum <= ref.areas.count else { return .scalar(.error(.ref)) }
                    let area = ref.areas[areaNum - 1]
                    guard !area.is3D else { return .scalar(.error(.value)) }
                    let norm = area.rawRange.normalized
                    let totalRows = norm.rowCount
                    let totalCols = norm.columnCount

                    // 1D horizontal vector convenience: INDEX(A1:E1, 3) -> row=1, col=3
                    if !hasExplicitCol && totalRows == 1 && totalCols > 1 && rowNum > 1 {
                        colNum = rowNum
                        rowNum = 1
                    } else if !hasExplicitCol && totalCols > 1 && totalRows > 1 && rowNum > 0 {
                        // 2D range without column_num -> #REF! in Excel
                        return .scalar(.error(.ref))
                    }

                    if rowNum > totalRows || colNum > totalCols {
                        return .scalar(.error(.ref))
                    }

                    let rStart = (rowNum == 0) ? norm.start.row : (norm.start.row + rowNum - 1)
                    let rEnd = (rowNum == 0) ? norm.end.row : rStart
                    let cStart = (colNum == 0) ? norm.start.column : (norm.start.column + colNum - 1)
                    let cEnd = (colNum == 0) ? norm.end.column : cStart

                    return .reference(EvaluatedReference(area: ReferenceArea(
                        startSheetIndex: area.startSheetIndex,
                        endSheetIndex: area.startSheetIndex,
                        rawRange: CellRange(
                            uncheckedStart: CellAddress(uncheckedRow: rStart, column: cStart),
                            end: CellAddress(uncheckedRow: rEnd, column: cEnd)
                        ),
                        isFullColumn: area.isFullColumn && rowNum == 0,
                        isFullRow: area.isFullRow && colNum == 0
                    )))
                }

                guard areaNum == 1 else { return .scalar(.error(.ref)) }
                let mat = valueToMatrix(source)
                let totalRows = mat.count
                let totalCols = mat[0].count

                if !hasExplicitCol && totalRows == 1 && totalCols > 1 && rowNum > 1 {
                    colNum = rowNum
                    rowNum = 1
                } else if !hasExplicitCol && totalCols > 1 && totalRows > 1 && rowNum > 0 {
                    return .scalar(.error(.ref))
                }
                if rowNum > totalRows || colNum > totalCols {
                    return .scalar(.error(.ref))
                }

                if rowNum > 0 && colNum > 0 {
                    return .scalar(mat[rowNum - 1][colNum - 1])
                } else if rowNum == 0 && colNum > 0 {
                    return .array(mat.map { [$0[colNum - 1]] })
                } else if rowNum > 0 && colNum == 0 {
                    return .array([mat[rowNum - 1]])
                } else {
                    return .array(mat)
                }
            }

        case "OFFSET":
            guard arguments.count >= 3 && arguments.count <= 5 else { return .scalar(.error(.value)) }
            let baseVal = evaluateAST(arguments[0], context: context)
            guard case .reference(let ref) = baseVal,
                  ref.areas.count == 1,
                  let area = ref.areas.first,
                  !area.is3D else {
                return .scalar(.error(.value))
            }
            let norm = area.rawRange.normalized
            let defaultH = norm.rowCount
            let defaultW = norm.columnCount

            let rOffRes = evalIntArg(arguments[1], context: context)
            let cOffRes = evalIntArg(arguments[2], context: context)
            let hRes = arguments.count >= 4 ? evalIntArg(arguments[3], context: context, defaultIfOmitted: defaultH) : .success(defaultH)
            let wRes = arguments.count >= 5 ? evalIntArg(arguments[4], context: context, defaultIfOmitted: defaultW) : .success(defaultW)

            switch (rOffRes, cOffRes, hRes, wRes) {
            case (.failure(let e), _, _, _): return .scalar(.error(e))
            case (_, .failure(let e), _, _): return .scalar(.error(e))
            case (_, _, .failure(let e), _): return .scalar(.error(e))
            case (_, _, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let rOff), .success(let cOff), .success(let h), .success(let w)):
                // Excel returns #REF! or #VALUE! if height/width <= 0 (modern Excel returns #REF! for 0 or negative, classic #VALUE! for 0 -> #REF! for <= 0)
                if h <= 0 || w <= 0 { return .scalar(.error(.ref)) }
                let newStartRow = norm.start.row + rOff
                let newStartCol = norm.start.column + cOff
                let newEndRow = newStartRow + h - 1
                let newEndCol = newStartCol + w - 1
                guard newStartRow >= 1 && newEndRow <= CellAddress.maxRow &&
                      newStartCol >= 1 && newEndCol <= CellAddress.maxColumn else {
                    return .scalar(.error(.ref))
                }
                return .reference(EvaluatedReference(area: ReferenceArea(
                    startSheetIndex: area.startSheetIndex,
                    endSheetIndex: area.startSheetIndex,
                    rawRange: CellRange(
                        uncheckedStart: CellAddress(uncheckedRow: newStartRow, column: newStartCol),
                        end: CellAddress(uncheckedRow: newEndRow, column: newEndCol)
                    )
                )))
            }

        case "INDIRECT":
            guard arguments.count >= 1 && arguments.count <= 2 else { return .scalar(.error(.value)) }
            let textRes = evalStringArg(arguments[0], context: context)
            let a1Res = arguments.count == 2
                ? evalBoolArg(arguments[1], context: context, defaultIfOmitted: true)
                : .success(true)
            switch (textRes, a1Res) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let refText), .success(let isA1)):
                let trimmed = refText.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { return .scalar(.error(.ref)) }
                if isA1 {
                    switch parseCached(trimmed) {
                    case .failure:
                        return .scalar(.error(.ref))
                    case .success(let refAST):
                        let resolved = evaluateAST(refAST, context: context)
                        if case .reference = resolved {
                            return resolved
                        }
                        return .scalar(.error(.ref))
                    }
                } else {
                    return resolveR1C1Indirect(trimmed, context: context)
                }
            }

        case "ROW":
            guard arguments.count <= 1 else { return .scalar(.error(.value)) }
            if arguments.isEmpty || arguments[0] == .omitted {
                guard let cur = context.currentAddress else { return .scalar(.error(.value)) }
                return .scalar(.number(Double(cur.row)))
            }
            let val = evaluateAST(arguments[0], context: context)
            if case .scalar(.error(let e)) = val { return .scalar(.error(e)) }
            guard case .reference(let ref) = val, ref.areas.count == 1, let area = ref.areas.first else {
                return .scalar(.error(.value))
            }
            let norm = effectiveRange(for: area, onSheet: area.startSheetIndex)
            if norm.start.row == norm.end.row {
                return .scalar(.number(Double(norm.start.row)))
            }
            let rows = (norm.start.row...norm.end.row).map { [ScalarValue.number(Double($0))] }
            return .array(rows)

        case "ROWS":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let val = evaluateAST(arguments[0], context: context)
            switch val {
            case .scalar(.error(let e)):
                return .scalar(.error(e))
            case .reference(let ref):
                guard ref.areas.count == 1, let area = ref.areas.first else {
                    return .scalar(.error(.value))
                }
                return .scalar(.number(Double(area.rawRange.normalized.rowCount)))
            default:
                let mat = valueToMatrix(val)
                return .scalar(.number(Double(mat.count)))
            }

        case "COLUMN":
            guard arguments.count <= 1 else { return .scalar(.error(.value)) }
            if arguments.isEmpty || arguments[0] == .omitted {
                guard let cur = context.currentAddress else { return .scalar(.error(.value)) }
                return .scalar(.number(Double(cur.column)))
            }
            let val = evaluateAST(arguments[0], context: context)
            if case .scalar(.error(let e)) = val { return .scalar(.error(e)) }
            guard case .reference(let ref) = val, ref.areas.count == 1, let area = ref.areas.first else {
                return .scalar(.error(.value))
            }
            let norm = effectiveRange(for: area, onSheet: area.startSheetIndex)
            if norm.start.column == norm.end.column {
                return .scalar(.number(Double(norm.start.column)))
            }
            let row = (norm.start.column...norm.end.column).map { ScalarValue.number(Double($0)) }
            return .array([row])

        case "COLUMNS":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let val = evaluateAST(arguments[0], context: context)
            switch val {
            case .scalar(.error(let e)):
                return .scalar(.error(e))
            case .reference(let ref):
                guard ref.areas.count == 1, let area = ref.areas.first else {
                    return .scalar(.error(.value))
                }
                return .scalar(.number(Double(area.rawRange.normalized.columnCount)))
            default:
                let mat = valueToMatrix(val)
                return .scalar(.number(Double(mat[0].count)))
            }

        case "ADDRESS":
            guard arguments.count >= 2 && arguments.count <= 5 else { return .scalar(.error(.value)) }
            let rRes = evalIntArg(arguments[0], context: context)
            let cRes = evalIntArg(arguments[1], context: context)
            let absRes = arguments.count >= 3 ? evalIntArg(arguments[2], context: context, defaultIfOmitted: 1) : .success(1)
            let a1Res = arguments.count >= 4 ? evalBoolArg(arguments[3], context: context, defaultIfOmitted: true) : .success(true)
            let sheetRes: Result<String?, ExcelError> = (arguments.count == 5 && arguments[4] != .omitted)
                ? evalStringArg(arguments[4], context: context).map { Optional($0) }
                : .success(nil)

            switch (rRes, cRes, absRes, a1Res) {
            case (.failure(let e), _, _, _): return .scalar(.error(e))
            case (_, .failure(let e), _, _): return .scalar(.error(e))
            case (_, _, .failure(let e), _): return .scalar(.error(e))
            case (_, _, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let row), .success(let col), .success(let absNum), .success(let isA1)):
                if case .failure(let e) = sheetRes { return .scalar(.error(e)) }
                let sheetName = (try? sheetRes.get()) ?? nil
                guard row >= 1 && row <= CellAddress.maxRow &&
                      col >= 1 && col <= CellAddress.maxColumn &&
                      (1...4).contains(absNum) else {
                    return .scalar(.error(.value))
                }
                let rowAbs = (absNum == 1 || absNum == 2)
                let colAbs = (absNum == 1 || absNum == 3)
                let cellPart: String
                if isA1 {
                    cellPart = CellAddress(uncheckedRow: row, column: col).formattedA1(columnAbsolute: colAbs, rowAbsolute: rowAbs)
                } else {
                    let rPart = rowAbs ? "R\(row)" : "R[\(row)]"
                    let cPart = colAbs ? "C\(col)" : "C[\(col)]"
                    cellPart = rPart + cPart
                }

                if let sName = sheetName, !sName.isEmpty {
                    let needsQuotes = sName.contains(where: { !$0.isLetter && !$0.isNumber && $0 != "_" }) ||
                                      (sName.first?.isNumber == true) ||
                                      CellAddress.parseA1Cell(sName) != nil
                    if needsQuotes {
                        let escaped = sName.replacingOccurrences(of: "'", with: "''")
                        return .scalar(.text("'\(escaped)'!\(cellPart)"))
                    } else {
                        return .scalar(.text("\(sName)!\(cellPart)"))
                    }
                }
                return .scalar(.text(cellPart))
            }

        case "TRANSPOSE":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
            let rows = mat.count
            let cols = mat[0].count
            var out = Array(repeating: Array(repeating: ScalarValue.blank, count: rows), count: cols)
            for r in 0..<rows {
                for c in 0..<cols {
                    out[c][r] = mat[r][c]
                }
            }
            return .array(out)

        case "FILTER":
            guard arguments.count >= 2 && arguments.count <= 3 else { return .scalar(.error(.value)) }
            let arrMat = valueToMatrix(evaluateAST(arguments[0], context: context))
            let incMat = valueToMatrix(evaluateAST(arguments[1], context: context))
            let rows = arrMat.count
            let cols = arrMat[0].count

            // Row filtering: include is rows x 1
            if incMat.count == rows && incMat[0].count == 1 {
                var filtered: [[ScalarValue]] = []
                for r in 0..<rows {
                    switch coerceToBoolean(incMat[r][0]) {
                    case .failure(let e): return .scalar(.error(e))
                    case .success(true): filtered.append(arrMat[r])
                    case .success(false): break
                    }
                }
                if filtered.isEmpty {
                    if arguments.count == 3 && arguments[2] != .omitted {
                        return evaluateAST(arguments[2], context: context)
                    }
                    return .scalar(.error(.calc))
                }
                return .array(filtered)
            }

            // Column filtering: include is 1 x cols
            if incMat.count == 1 && incMat[0].count == cols {
                var keptCols: [Int] = []
                for c in 0..<cols {
                    switch coerceToBoolean(incMat[0][c]) {
                    case .failure(let e): return .scalar(.error(e))
                    case .success(true): keptCols.append(c)
                    case .success(false): break
                    }
                }
                if keptCols.isEmpty {
                    if arguments.count == 3 && arguments[2] != .omitted {
                        return evaluateAST(arguments[2], context: context)
                    }
                    return .scalar(.error(.calc))
                }
                let filtered = arrMat.map { row in keptCols.map { row[$0] } }
                return .array(filtered)
            }

            return .scalar(.error(.value))

        case "SORT":
            guard arguments.count >= 1 && arguments.count <= 4 else { return .scalar(.error(.value)) }
            let arrMat = valueToMatrix(evaluateAST(arguments[0], context: context))
            let byColRes = arguments.count == 4
                ? evalBoolArg(arguments[3], context: context, defaultIfOmitted: false)
                : .success(false)
            guard case .success(let byCol) = byColRes else {
                if case .failure(let e) = byColRes { return .scalar(.error(e)) }
                return .scalar(.error(.value))
            }

            // Parse sort_index (scalar or 1D array, default [1]) and sort_order (scalar or 1D array, default [1])
            let sortIndices: [Int]
            if arguments.count >= 2 && arguments[1] != .omitted {
                let idxMat = valueToMatrix(evaluateAST(arguments[1], context: context)).flatMap { $0 }
                var parsed: [Int] = []
                for v in idxMat {
                    switch coerceToNumber(v) {
                    case .failure(let e): return .scalar(.error(e))
                    case .success(let d): parsed.append(Int(trunc(d)))
                    }
                }
                sortIndices = parsed
            } else {
                sortIndices = [1]
            }

            let sortOrders: [Int]
            if arguments.count >= 3 && arguments[2] != .omitted {
                let ordMat = valueToMatrix(evaluateAST(arguments[2], context: context)).flatMap { $0 }
                var parsed: [Int] = []
                for v in ordMat {
                    switch coerceToNumber(v) {
                    case .failure(let e): return .scalar(.error(e))
                    case .success(let d):
                        let o = Int(trunc(d))
                        guard o == 1 || o == -1 else { return .scalar(.error(.value)) }
                        parsed.append(o)
                    }
                }
                sortOrders = parsed
            } else {
                sortOrders = [1]
            }

            let working = byCol ? Self.transposeMatrix(arrMat) : arrMat
            let maxKeyCol = working[0].count
            for k in sortIndices where k < 1 || k > maxKeyCol {
                return .scalar(.error(.value))
            }

            let uses1904 = workbook.uses1904DateSystem
            let indexedRows = working.enumerated().map { ($0.offset, $0.element) }
            let sorted = indexedRows.sorted { lhs, rhs in
                for (pos, keyCol1Based) in sortIndices.enumerated() {
                    let order = pos < sortOrders.count ? sortOrders[pos] : (sortOrders.last ?? 1)
                    let a = lhs.1[keyCol1Based - 1]
                    let b = rhs.1[keyCol1Based - 1]
                    let cmp = Self.compareForExcelSort(a, b, ascending: order == 1, uses1904: uses1904)
                    if cmp != .orderedSame {
                        return cmp == .orderedAscending
                    }
                }
                return lhs.0 < rhs.0
            }.map { $0.1 }

            return .array(byCol ? Self.transposeMatrix(sorted) : sorted)

        case "UNIQUE":
            guard arguments.count >= 1 && arguments.count <= 3 else { return .scalar(.error(.value)) }
            let arrMat = valueToMatrix(evaluateAST(arguments[0], context: context))
            let byColRes = arguments.count >= 2 ? evalBoolArg(arguments[1], context: context, defaultIfOmitted: false) : .success(false)
            let exactOnceRes = arguments.count == 3 ? evalBoolArg(arguments[2], context: context, defaultIfOmitted: false) : .success(false)

            switch (byColRes, exactOnceRes) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let byCol), .success(let exactlyOnce)):
                let working = byCol ? Self.transposeMatrix(arrMat) : arrMat
                let uses1904 = workbook.uses1904DateSystem
                var groups: [(row: [ScalarValue], count: Int)] = []

                for candidate in working {
                    if let existingIdx = groups.firstIndex(where: { Self.rowsEqualExcel($0.row, candidate, uses1904: uses1904) }) {
                        groups[existingIdx].count += 1
                    } else {
                        groups.append((candidate, 1))
                    }
                }

                let selected = exactlyOnce
                    ? groups.filter { $0.count == 1 }.map { $0.row }
                    : groups.map { $0.row }

                if selected.isEmpty {
                    return .scalar(.error(.calc))
                }
                return .array(byCol ? Self.transposeMatrix(selected) : selected)
            }

        case "TAKE":
            guard arguments.count >= 2 && arguments.count <= 3 else { return .scalar(.error(.value)) }
            if arguments[1] == .omitted && (arguments.count < 3 || arguments[2] == .omitted) {
                return .scalar(.error(.value))
            }
            let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
            let totalRows = mat.count
            let totalCols = mat[0].count

            let rOpt: Int?
            if arguments[1] == .omitted {
                rOpt = nil
            } else {
                switch evalIntArg(arguments[1], context: context) {
                case .failure(let e): return .scalar(.error(e))
                case .success(let r):
                    if r == 0 { return .scalar(.error(.value)) }
                    rOpt = r
                }
            }

            let cOpt: Int?
            if arguments.count < 3 || arguments[2] == .omitted {
                cOpt = nil
            } else {
                switch evalIntArg(arguments[2], context: context) {
                case .failure(let e): return .scalar(.error(e))
                case .success(let c):
                    if c == 0 { return .scalar(.error(.value)) }
                    cOpt = c
                }
            }

            let rowSlice: ArraySlice<[ScalarValue]>
            if let r = rOpt {
                if r > 0 {
                    rowSlice = mat.prefix(min(r, totalRows))
                } else {
                    rowSlice = mat.suffix(min(-r, totalRows))
                }
            } else {
                rowSlice = mat[...]
            }

            let out: [[ScalarValue]] = rowSlice.map { row in
                if let c = cOpt {
                    return c > 0 ? Array(row.prefix(min(c, totalCols))) : Array(row.suffix(min(-c, totalCols)))
                }
                return row
            }
            return .array(out)

        case "DROP":
            guard arguments.count >= 2 && arguments.count <= 3 else { return .scalar(.error(.value)) }
            let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
            let totalRows = mat.count
            let totalCols = mat[0].count

            let rDropRes = arguments[1] == .omitted ? .success(0) : evalIntArg(arguments[1], context: context)
            let cDropRes = (arguments.count < 3 || arguments[2] == .omitted) ? .success(0) : evalIntArg(arguments[2], context: context)
            switch (rDropRes, cDropRes) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let rDrop), .success(let cDrop)):
                if abs(rDrop) >= totalRows || abs(cDrop) >= totalCols {
                    return .scalar(.error(.calc))
                }
                let rowSlice = rDrop >= 0 ? mat.dropFirst(rDrop) : mat.dropLast(-rDrop)
                let out: [[ScalarValue]] = rowSlice.map { row in
                    cDrop >= 0 ? Array(row.dropFirst(cDrop)) : Array(row.dropLast(-cDrop))
                }
                return .array(out)
            }

        case "HSTACK":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            var matrices: [[[ScalarValue]]] = []
            var maxRows = 1
            for arg in arguments {
                if arg == .omitted { continue }
                let m = valueToMatrix(evaluateAST(arg, context: context))
                maxRows = max(maxRows, m.count)
                matrices.append(m)
            }
            guard !matrices.isEmpty else { return .scalar(.error(.value)) }
            var out: [[ScalarValue]] = Array(repeating: [], count: maxRows)
            for m in matrices {
                let mRows = m.count
                let mCols = m[0].count
                for r in 0..<maxRows {
                    if r < mRows {
                        out[r].append(contentsOf: m[r])
                    } else {
                        out[r].append(contentsOf: Array(repeating: ScalarValue.error(.na), count: mCols))
                    }
                }
            }
            return .array(out)

        case "VSTACK":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            var matrices: [[[ScalarValue]]] = []
            var maxCols = 1
            for arg in arguments {
                if arg == .omitted { continue }
                let m = valueToMatrix(evaluateAST(arg, context: context))
                maxCols = max(maxCols, m[0].count)
                matrices.append(m)
            }
            guard !matrices.isEmpty else { return .scalar(.error(.value)) }
            var out: [[ScalarValue]] = []
            for m in matrices {
                let mCols = m[0].count
                for row in m {
                    if mCols == maxCols {
                        out.append(row)
                    } else {
                        out.append(row + Array(repeating: ScalarValue.error(.na), count: maxCols - mCols))
                    }
                }
            }
            return .array(out)

        case "CHOOSECOLS", "CHOOSEROWS":
            guard arguments.count >= 2 else { return .scalar(.error(.value)) }
            let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
            var indices: [Int] = []
            for arg in arguments.dropFirst() {
                let idxVals = valueToMatrix(evaluateAST(arg, context: context)).flatMap { $0 }
                for v in idxVals {
                    switch coerceToNumber(v) {
                    case .failure(let e): return .scalar(.error(e))
                    case .success(let d): indices.append(Int(trunc(d)))
                    }
                }
            }
            if name == "CHOOSEROWS" {
                let total = mat.count
                var out: [[ScalarValue]] = []
                for idx in indices {
                    let pos = idx > 0 ? (idx - 1) : (total + idx)
                    guard idx != 0 && pos >= 0 && pos < total else { return .scalar(.error(.value)) }
                    out.append(mat[pos])
                }
                return .array(out)
            } else {
                let total = mat[0].count
                var resolvedCols: [Int] = []
                for idx in indices {
                    let pos = idx > 0 ? (idx - 1) : (total + idx)
                    guard idx != 0 && pos >= 0 && pos < total else { return .scalar(.error(.value)) }
                    resolvedCols.append(pos)
                }
                return .array(mat.map { row in resolvedCols.map { row[$0] } })
            }

        default:
            return nil
        }
    }

    // MARK: - Lookup & Sort Helpers

    private func ifTextHasWildcard(_ s: ScalarValue) -> Bool {
        if case .text(let str) = s {
            return CriteriaMatcher.containsUnescapedWildcard(str)
        }
        return false
    }

    private func findVectorMatchIndex(
        lookupValue: ScalarValue,
        vector: [ScalarValue],
        matchMode: Int,   // 0: exact, -1: exact or next smaller, 1: exact or next larger, 2: wildcard
        searchMode: Int,  // 1: first-to-last, -1: last-to-first, 2: binary asc, -2: binary desc
        legacyApproxScan: Bool
    ) -> Int? {
        guard !vector.isEmpty else { return nil }
        let uses1904 = workbook.uses1904DateSystem

        if matchMode == 2 {
            let pattern: String
            switch coerceToString(lookupValue) {
            case .success(let s): pattern = s
            case .failure: return nil
            }
            let indices = (searchMode == -1) ? Array((0..<vector.count).reversed()) : Array(0..<vector.count)
            for idx in indices {
                if case .text(let cand) = vector[idx],
                   CriteriaMatcher.wildcardMatch(text: cand, pattern: pattern) {
                    return idx
                }
            }
            return nil
        }

        // Legacy Excel approximate VLOOKUP/HLOOKUP/MATCH(1)/LOOKUP over ascending-sorted same-type elements
        if legacyApproxScan {
            var bestIdx: Int?
            for idx in 0..<vector.count {
                let cand = vector[idx]
                if !Self.sameComparableFamily(lookupValue, cand) { continue }
                let cmp = Self.excelScalarOrdering(cand, lookupValue, uses1904: uses1904)
                if cmp == .orderedAscending || cmp == .orderedSame {
                    bestIdx = idx
                } else if cmp == .orderedDescending {
                    break
                }
            }
            return bestIdx
        }

        // Exact match pass
        let indices = (searchMode < 0) ? Array((0..<vector.count).reversed()) : Array(0..<vector.count)
        for idx in indices {
            let cand = vector[idx]
            if case .error = cand { continue }
            if Self.sameComparableFamily(lookupValue, cand) &&
               Self.excelScalarOrdering(cand, lookupValue, uses1904: uses1904) == .orderedSame {
                return idx
            }
        }

        if matchMode == 0 {
            return nil
        }

        // Next smaller (-1) or next larger (+1) across same-family elements
        var bestIdx: Int?
        var bestVal: ScalarValue?
        for idx in indices {
            let cand = vector[idx]
            if case .error = cand { continue }
            guard Self.sameComparableFamily(lookupValue, cand) else { continue }
            let cmp = Self.excelScalarOrdering(cand, lookupValue, uses1904: uses1904)
            if matchMode == -1 && cmp == .orderedAscending {
                if let bv = bestVal {
                    if Self.excelScalarOrdering(cand, bv, uses1904: uses1904) == .orderedDescending {
                        bestVal = cand
                        bestIdx = idx
                    }
                } else {
                    bestVal = cand
                    bestIdx = idx
                }
            } else if matchMode == 1 && cmp == .orderedDescending {
                if let bv = bestVal {
                    if Self.excelScalarOrdering(cand, bv, uses1904: uses1904) == .orderedAscending {
                        bestVal = cand
                        bestIdx = idx
                    }
                } else {
                    bestVal = cand
                    bestIdx = idx
                }
            }
        }
        return bestIdx
    }

    private func findLegacyDescendingMatch(lookupValue: ScalarValue, vector: [ScalarValue]) -> Int? {
        let uses1904 = workbook.uses1904DateSystem
        var bestIdx: Int?
        for idx in 0..<vector.count {
            let cand = vector[idx]
            guard Self.sameComparableFamily(lookupValue, cand) else { continue }
            let cmp = Self.excelScalarOrdering(cand, lookupValue, uses1904: uses1904)
            if cmp == .orderedSame { return idx }
            if cmp == .orderedDescending {
                bestIdx = idx
            } else {
                break
            }
        }
        return bestIdx
    }

    private static func sameComparableFamily(_ a: ScalarValue, _ b: ScalarValue) -> Bool {
        switch (a, b) {
        case (.number, .number), (.date, .date), (.number, .date), (.date, .number):
            return true
        case (.text, .text):
            return true
        case (.boolean, .boolean):
            return true
        case (.blank, .blank):
            return true
        default:
            return false
        }
    }

    private static func transposeMatrix(_ m: [[ScalarValue]]) -> [[ScalarValue]] {
        let rows = m.count
        let cols = m[0].count
        var out = Array(repeating: Array(repeating: ScalarValue.blank, count: rows), count: cols)
        for r in 0..<rows {
            for c in 0..<cols { out[c][r] = m[r][c] }
        }
        return out
    }

    // Excel SORT always places blanks at the very bottom regardless of ascending or descending order
    private static func compareForExcelSort(
        _ a: ScalarValue,
        _ b: ScalarValue,
        ascending: Bool,
        uses1904: Bool
    ) -> ComparisonResult {
        if a == .blank && b == .blank { return .orderedSame }
        if a == .blank { return .orderedDescending }
        if b == .blank { return .orderedAscending }

        if case .error(let ea) = a, case .error(let eb) = b {
            return ea == eb ? .orderedSame : .orderedSame
        }
        if case .error = a {
            return ascending ? .orderedDescending : .orderedAscending
        }
        if case .error = b {
            return ascending ? .orderedAscending : .orderedDescending
        }

        let ord = excelScalarOrdering(a, b, uses1904: uses1904)
        if ord == .orderedSame { return .orderedSame }
        if ascending { return ord }
        return ord == .orderedAscending ? .orderedDescending : .orderedAscending
    }

    private static func rowsEqualExcel(_ a: [ScalarValue], _ b: [ScalarValue], uses1904: Bool) -> Bool {
        guard a.count == b.count else { return false }
        for idx in 0..<a.count {
            let x = a[idx]
            let y = b[idx]
            if x == .blank && y == .blank { continue }
            if x == .blank || y == .blank { return false }
            if case .error(let ex) = x, case .error(let ey) = y {
                if ex != ey { return false }
                continue
            }
            if !sameComparableFamily(x, y) { return false }
            if excelScalarOrdering(x, y, uses1904: uses1904) != .orderedSame { return false }
        }
        return true
    }

    private func resolveR1C1Indirect(_ text: String, context: EvaluationContext) -> FormulaValue {
        var sheetIdx = context.sheetIndex
        var body = text
        if let bangIdx = text.lastIndex(of: "!") {
            var sName = String(text[..<bangIdx])
            if sName.hasPrefix("'") && sName.hasSuffix("'") && sName.count >= 2 {
                sName = String(sName.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
            }
            guard let foundSheet = findSheetIndex(named: sName) else {
                return .scalar(.error(.ref))
            }
            sheetIdx = foundSheet
            body = String(text[text.index(after: bangIdx)...])
        }

        let parts = body.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 1 && parts.count <= 2,
              let startAddr = parseSingleR1C1(parts[0], anchor: context.currentAddress) else {
            return .scalar(.error(.ref))
        }
        let endAddr: CellAddress
        if parts.count == 2 {
            guard let second = parseSingleR1C1(parts[1], anchor: context.currentAddress) else {
                return .scalar(.error(.ref))
            }
            endAddr = second
        } else {
            endAddr = startAddr
        }
        return .reference(EvaluatedReference(area: ReferenceArea(
            startSheetIndex: sheetIdx,
            endSheetIndex: sheetIdx,
            rawRange: CellRange(uncheckedStart: startAddr, end: endAddr)
        )))
    }

    private func parseSingleR1C1(_ token: String, anchor: CellAddress?) -> CellAddress? {
        let upper = token.trimmingCharacters(in: .whitespaces).uppercased()
        guard upper.hasPrefix("R"), let cPos = upper.firstIndex(of: "C") else { return nil }
        let rSpec = String(upper[upper.index(after: upper.startIndex)..<cPos])
        let cSpec = String(upper[upper.index(after: cPos)...])

        guard let row = resolveR1C1Coord(rSpec, anchorCoord: anchor?.row),
              let col = resolveR1C1Coord(cSpec, anchorCoord: anchor?.column),
              row >= 1 && row <= CellAddress.maxRow,
              col >= 1 && col <= CellAddress.maxColumn else {
            return nil
        }
        return CellAddress(uncheckedRow: row, column: col)
    }

    private func resolveR1C1Coord(_ spec: String, anchorCoord: Int?) -> Int? {
        if spec.isEmpty {
            return anchorCoord
        }
        if spec.hasPrefix("[") && spec.hasSuffix("]") {
            guard let base = anchorCoord,
                  let delta = Int(spec.dropFirst().dropLast()) else { return nil }
            return base + delta
        }
        return Int(spec)
    }
}

// MARK: - 5. Text Functions (29 Functions)

extension FormulaEvaluationEngine {
    mutating func evaluateTextFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) -> FormulaValue? {
        switch name {
        case "CONCAT":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            let scalars = collectAllScalars(arguments: arguments, context: context)
            var out = ""
            for s in scalars {
                switch coerceToString(s) {
                case .failure(let e): return .scalar(.error(e))
                case .success(let str): out.append(str)
                }
            }
            return .scalar(.text(out))

        case "CONCATENATE":
            guard !arguments.isEmpty else { return .scalar(.error(.value)) }
            var out = ""
            for arg in arguments {
                switch evalStringArg(arg, context: context) {
                case .failure(let e): return .scalar(.error(e))
                case .success(let str): out.append(str)
                }
            }
            return .scalar(.text(out))

        case "TEXTJOIN":
            guard arguments.count >= 3 else { return .scalar(.error(.value)) }
            switch (evalStringArg(arguments[0], context: context),
                    evalBoolArg(arguments[1], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let delim), .success(let ignoreEmpty)):
                let scalars = collectAllScalars(arguments: Array(arguments.dropFirst(2)), context: context)
                var pieces: [String] = []
                for s in scalars {
                    switch coerceToString(s) {
                    case .failure(let e): return .scalar(.error(e))
                    case .success(let str):
                        if ignoreEmpty && str.isEmpty { continue }
                        pieces.append(str)
                    }
                }
                return .scalar(.text(pieces.joined(separator: delim)))
            }

        case "LEFT", "RIGHT":
            guard arguments.count >= 1 && arguments.count <= 2 else { return .scalar(.error(.value)) }
            let sRes = evalStringArg(arguments[0], context: context)
            let nRes = arguments.count == 2 ? evalIntArg(arguments[1], context: context, defaultIfOmitted: 1) : .success(1)
            switch (sRes, nRes) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let str), .success(let n)):
                guard n >= 0 else { return .scalar(.error(.value)) }
                if name == "LEFT" {
                    return .scalar(.text(String(str.prefix(n))))
                } else {
                    return .scalar(.text(String(str.suffix(n))))
                }
            }

        case "MID":
            guard arguments.count == 3 else { return .scalar(.error(.value)) }
            switch (evalStringArg(arguments[0], context: context),
                    evalIntArg(arguments[1], context: context),
                    evalIntArg(arguments[2], context: context)) {
            case (.failure(let e), _, _): return .scalar(.error(e))
            case (_, .failure(let e), _): return .scalar(.error(e))
            case (_, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let str), .success(let startNum), .success(let numChars)):
                guard startNum >= 1 && numChars >= 0 else { return .scalar(.error(.value)) }
                let chars = Array(str)
                let startZero = startNum - 1
                if startZero >= chars.count || numChars == 0 {
                    return .scalar(.text(""))
                }
                let endZero = min(chars.count, startZero + numChars)
                return .scalar(.text(String(chars[startZero..<endZero])))
            }

        case "LEN":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let val = evaluateAST(arguments[0], context: context)
            let uses1904 = workbook.uses1904DateSystem
            return liftUnary(val) { s in
                switch Self.staticCoerceString(s, uses1904: uses1904) {
                case .success(let str): return .number(Double(str.count))
                case .failure(let e): return .error(e)
                }
            }

        case "FIND", "SEARCH":
            guard arguments.count >= 2 && arguments.count <= 3 else { return .scalar(.error(.value)) }
            let findRes = evalStringArg(arguments[0], context: context)
            let withinRes = evalStringArg(arguments[1], context: context)
            let startRes = arguments.count == 3 ? evalIntArg(arguments[2], context: context, defaultIfOmitted: 1) : .success(1)

            switch (findRes, withinRes, startRes) {
            case (.failure(let e), _, _): return .scalar(.error(e))
            case (_, .failure(let e), _): return .scalar(.error(e))
            case (_, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let findStr), .success(let withinStr), .success(let startNum)):
                let withinChars = Array(withinStr)
                guard startNum >= 1 && startNum <= withinChars.count + 1 else {
                    return .scalar(.error(.value))
                }
                if findStr.isEmpty {
                    return .scalar(.number(Double(startNum)))
                }
                guard startNum <= withinChars.count else {
                    return .scalar(.error(.value))
                }
                if name == "FIND" {
                    let findChars = Array(findStr)
                    let startZero = startNum - 1
                    guard findChars.count <= withinChars.count - startZero else {
                        return .scalar(.error(.value))
                    }
                    for pos in startZero...(withinChars.count - findChars.count)
                        where Array(withinChars[pos..<(pos + findChars.count)]) == findChars {
                        return .scalar(.number(Double(pos + 1)))
                    }
                    return .scalar(.error(.value))
                } else {
                    if let pos1Based = CriteriaMatcher.wildcardSearchSubstring(
                        findPattern: findStr,
                        withinText: withinStr,
                        startOneBased: startNum
                    ) {
                        return .scalar(.number(Double(pos1Based)))
                    }
                    return .scalar(.error(.value))
                }
            }

        case "SUBSTITUTE":
            guard arguments.count >= 3 && arguments.count <= 4 else { return .scalar(.error(.value)) }
            let tRes = evalStringArg(arguments[0], context: context)
            let oldRes = evalStringArg(arguments[1], context: context)
            let newRes = evalStringArg(arguments[2], context: context)
            let instOpt: Result<Int?, ExcelError> = (arguments.count == 4 && arguments[3] != .omitted)
                ? evalIntArg(arguments[3], context: context).map { Optional($0) }
                : .success(nil)

            switch (tRes, oldRes, newRes, instOpt) {
            case (.failure(let e), _, _, _): return .scalar(.error(e))
            case (_, .failure(let e), _, _): return .scalar(.error(e))
            case (_, _, .failure(let e), _): return .scalar(.error(e))
            case (_, _, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let text), .success(let oldText), .success(let newText), .success(let instNum)):
                if let n = instNum, n < 1 { return .scalar(.error(.value)) }
                if oldText.isEmpty { return .scalar(.text(text)) }
                guard let targetInstance = instNum else {
                    return .scalar(.text(text.replacingOccurrences(of: oldText, with: newText)))
                }
                let tChars = Array(text)
                let oChars = Array(oldText)
                guard oChars.count <= tChars.count else { return .scalar(.text(text)) }
                var out: [Character] = []
                var i = 0
                var seen = 0
                while i < tChars.count {
                    if i + oChars.count <= tChars.count &&
                       Array(tChars[i..<(i + oChars.count)]) == oChars {
                        seen += 1
                        if seen == targetInstance {
                            out.append(contentsOf: newText)
                            out.append(contentsOf: tChars[(i + oChars.count)...])
                            return .scalar(.text(String(out)))
                        } else {
                            out.append(contentsOf: oChars)
                            i += oChars.count
                        }
                    } else {
                        out.append(tChars[i])
                        i += 1
                    }
                }
                return .scalar(.text(String(out)))
            }

        case "REPLACE":
            guard arguments.count == 4 else { return .scalar(.error(.value)) }
            switch (evalStringArg(arguments[0], context: context),
                    evalIntArg(arguments[1], context: context),
                    evalIntArg(arguments[2], context: context),
                    evalStringArg(arguments[3], context: context)) {
            case (.failure(let e), _, _, _): return .scalar(.error(e))
            case (_, .failure(let e), _, _): return .scalar(.error(e))
            case (_, _, .failure(let e), _): return .scalar(.error(e))
            case (_, _, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let oldStr), .success(let startNum), .success(let numChars), .success(let newStr)):
                guard startNum >= 1 && numChars >= 0 else { return .scalar(.error(.value)) }
                var chars = Array(oldStr)
                let startZero = min(chars.count, startNum - 1)
                let endZero = min(chars.count, startZero + numChars)
                chars.replaceSubrange(startZero..<endZero, with: Array(newStr))
                return .scalar(.text(String(chars)))
            }

        case "TRIM":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            switch evalStringArg(arguments[0], context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let str):
                // Excel TRIM strips leading/trailing ASCII spaces (U+0020) and collapses internal runs of U+0020 to single space
                var out = ""
                var prevWasSpace = true
                for ch in str {
                    if ch == " " {
                        if !prevWasSpace {
                            out.append(" ")
                            prevWasSpace = true
                        }
                    } else {
                        out.append(ch)
                        prevWasSpace = false
                    }
                }
                if out.last == " " { out.removeLast() }
                return .scalar(.text(out))
            }

        case "CLEAN":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            switch evalStringArg(arguments[0], context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let str):
                let filtered = str.unicodeScalars.filter { $0.value >= 32 }
                return .scalar(.text(String(String.UnicodeScalarView(filtered))))
            }

        case "UPPER":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            switch evalStringArg(arguments[0], context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let str): return .scalar(.text(str.uppercased()))
            }

        case "LOWER":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            switch evalStringArg(arguments[0], context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let str): return .scalar(.text(str.lowercased()))
            }

        case "PROPER":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            switch evalStringArg(arguments[0], context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let str):
                var out = ""
                var capitalizeNext = true
                for ch in str {
                    if ch.isLetter {
                        out.append(contentsOf: capitalizeNext ? ch.uppercased() : ch.lowercased())
                        capitalizeNext = false
                    } else {
                        out.append(ch)
                        capitalizeNext = true
                    }
                }
                return .scalar(.text(out))
            }

        case "REPT":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            switch (evalStringArg(arguments[0], context: context),
                    evalIntArg(arguments[1], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let str), .success(let times)):
                guard times >= 0 else { return .scalar(.error(.value)) }
                if times == 0 || str.isEmpty { return .scalar(.text("")) }
                guard str.count * times <= 32_767 else { return .scalar(.error(.value)) }
                return .scalar(.text(String(repeating: str, count: times)))
            }

        case "VALUE":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let s = evalScalarArg(arguments[0], context: context)
            switch coerceToNumber(s) {
            case .success(let n): return .scalar(.number(n))
            case .failure(let e): return .scalar(.error(e))
            }

        case "NUMBERVALUE":
            guard arguments.count >= 1 && arguments.count <= 3 else { return .scalar(.error(.value)) }
            let tRes = evalStringArg(arguments[0], context: context)
            let dRes = arguments.count >= 2 ? evalStringArg(arguments[1], context: context, defaultIfOmitted: ".") : .success(".")
            let gRes = arguments.count == 3 ? evalStringArg(arguments[2], context: context, defaultIfOmitted: ",") : .success(",")

            switch (tRes, dRes, gRes) {
            case (.failure(let e), _, _): return .scalar(.error(e))
            case (_, .failure(let e), _): return .scalar(.error(e))
            case (_, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let rawText), .success(let decSepRaw), .success(let grpSepRaw)):
                let decSep = decSepRaw.isEmpty ? "." : String(decSepRaw.prefix(1))
                let grpSep = grpSepRaw.isEmpty ? "" : String(grpSepRaw.prefix(1))
                if !grpSep.isEmpty && decSep == grpSep { return .scalar(.error(.value)) }

                var cleaned = rawText.replacingOccurrences(of: " ", with: "")
                if cleaned.isEmpty { return .scalar(.number(0.0)) }

                var percentCount = 0
                while cleaned.hasSuffix("%") {
                    percentCount += 1
                    cleaned.removeLast()
                }
                // Group separator must not appear AFTER decimal separator
                if !grpSep.isEmpty {
                    if let decRange = cleaned.range(of: decSep),
                       cleaned[decRange.upperBound...].contains(grpSep) {
                        return .scalar(.error(.value))
                    }
                    cleaned = cleaned.replacingOccurrences(of: grpSep, with: "")
                }
                if decSep != "." {
                    let parts = cleaned.components(separatedBy: decSep)
                    if parts.count > 2 { return .scalar(.error(.value)) }
                    cleaned = parts.joined(separator: ".")
                }
                guard let val = Double(cleaned), val.isFinite else {
                    return .scalar(.error(.value))
                }
                let scaled = percentCount > 0 ? (val / pow(100.0, Double(percentCount))) : val
                return .scalar(.number(scaled))
            }

        case "FIXED":
            guard arguments.count >= 1 && arguments.count <= 3 else { return .scalar(.error(.value)) }
            let nRes = evalNumberArg(arguments[0], context: context)
            let dRes = arguments.count >= 2 ? evalIntArg(arguments[1], context: context, defaultIfOmitted: 2) : .success(2)
            let ncRes = arguments.count == 3 ? evalBoolArg(arguments[2], context: context, defaultIfOmitted: false) : .success(false)

            switch (nRes, dRes, ncRes) {
            case (.failure(let e), _, _): return .scalar(.error(e))
            case (_, .failure(let e), _): return .scalar(.error(e))
            case (_, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let num), .success(let decimals), .success(let noCommas)):
                let rounded = ExcelMathHelpers.roundHalfAwayFromZero(num, digits: decimals)
                let decPlaces = max(0, decimals)
                let basePattern = noCommas ? "0" : "#,##0"
                let pattern = decPlaces > 0
                    ? "\(basePattern).\(String(repeating: "0", count: decPlaces))"
                    : basePattern
                switch ExcelTextFormatter.format(value: .number(rounded), formatCode: pattern, uses1904: workbook.uses1904DateSystem) {
                case .success(let s): return .scalar(.text(s))
                case .failure(let e): return .scalar(.error(e))
                }
            }

        case "EXACT":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            switch (evalStringArg(arguments[0], context: context),
                    evalStringArg(arguments[1], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let a), .success(let b)):
                return .scalar(.boolean(a == b))
            }

        case "CHAR":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            switch evalIntArg(arguments[0], context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let code):
                guard code >= 1 && code <= 255, let scalar = UnicodeScalar(code) else {
                    return .scalar(.error(.value))
                }
                return .scalar(.text(String(Character(scalar))))
            }

        case "CODE", "UNICODE":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            switch evalStringArg(arguments[0], context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let str):
                guard let firstScalar = str.unicodeScalars.first else {
                    return .scalar(.error(.value))
                }
                return .scalar(.number(Double(firstScalar.value)))
            }

        case "UNICHAR":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            switch evalIntArg(arguments[0], context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let code):
                guard code >= 1, let scalar = UnicodeScalar(code) else {
                    return .scalar(.error(.value))
                }
                return .scalar(.text(String(Character(scalar))))
            }

        case "TEXTBEFORE", "TEXTAFTER":
            guard arguments.count >= 2 && arguments.count <= 6 else { return .scalar(.error(.value)) }
            let textRes = evalStringArg(arguments[0], context: context)
            let delimRes = evalStringArg(arguments[1], context: context)
            let instRes = arguments.count >= 3 ? evalIntArg(arguments[2], context: context, defaultIfOmitted: 1) : .success(1)
            let modeRes = arguments.count >= 4 ? evalIntArg(arguments[3], context: context, defaultIfOmitted: 0) : .success(0)
            let endRes = arguments.count >= 5 ? evalIntArg(arguments[4], context: context, defaultIfOmitted: 0) : .success(0)

            switch (textRes, delimRes, instRes, modeRes) {
            case (.failure(let e), _, _, _): return .scalar(.error(e))
            case (_, .failure(let e), _, _): return .scalar(.error(e))
            case (_, _, .failure(let e), _): return .scalar(.error(e))
            case (_, _, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let text), .success(let delim), .success(let instanceNum), .success(let matchMode)):
                guard case .success(let matchEnd) = endRes else {
                    if case .failure(let e) = endRes { return .scalar(.error(e)) }
                    return .scalar(.error(.value))
                }
                guard instanceNum != 0 && (matchMode == 0 || matchMode == 1) && (matchEnd == 0 || matchEnd == 1) else {
                    return .scalar(.error(.value))
                }
                if delim.isEmpty {
                    if name == "TEXTBEFORE" {
                        return .scalar(.text(instanceNum > 0 ? "" : text))
                    } else {
                        return .scalar(.text(instanceNum > 0 ? text : ""))
                    }
                }

                let ranges = Self.findAllNonOverlappingRanges(
                    in: text,
                    delimiters: [delim],
                    caseInsensitive: matchMode == 1,
                    fromEnd: instanceNum < 0
                )
                let absInst = abs(instanceNum)
                if absInst <= ranges.count {
                    let chosen = ranges[absInst - 1]
                    if name == "TEXTBEFORE" {
                        return .scalar(.text(String(text[..<chosen.lowerBound])))
                    } else {
                        return .scalar(.text(String(text[chosen.upperBound...])))
                    }
                }

                // Not found -> check match_end
                if matchEnd == 1 {
                    if name == "TEXTBEFORE" {
                        return .scalar(.text(instanceNum > 0 ? text : ""))
                    } else {
                        return .scalar(.text(instanceNum > 0 ? "" : text))
                    }
                }
                if arguments.count == 6 && arguments[5] != .omitted {
                    return .scalar(evalScalarArg(arguments[5], context: context))
                }
                return .scalar(.error(.na))
            }

        case "TEXTSPLIT":
            guard arguments.count >= 2 && arguments.count <= 6 else { return .scalar(.error(.value)) }
            if arguments[1] == .omitted && (arguments.count < 3 || arguments[2] == .omitted) {
                return .scalar(.error(.value))
            }
            let textRes = evalStringArg(arguments[0], context: context)
            guard case .success(let text) = textRes else {
                if case .failure(let e) = textRes { return .scalar(.error(e)) }
                return .scalar(.error(.value))
            }

            let colDelimsRes = extractDelimiters(from: arguments[1], context: context)
            let rowDelimsRes: Result<[String], ExcelError> = arguments.count >= 3 ? extractDelimiters(from: arguments[2], context: context) : .success([])
            let ignoreEmptyRes = arguments.count >= 4 ? evalBoolArg(arguments[3], context: context, defaultIfOmitted: false) : .success(false)
            let modeRes = arguments.count >= 5 ? evalIntArg(arguments[4], context: context, defaultIfOmitted: 0) : .success(0)
            let padScalar: ScalarValue = (arguments.count == 6 && arguments[5] != .omitted)
                ? evalScalarArg(arguments[5], context: context)
                : .error(.na)

            switch (colDelimsRes, rowDelimsRes, ignoreEmptyRes, modeRes) {
            case (.failure(let e), _, _, _): return .scalar(.error(e))
            case (_, .failure(let e), _, _): return .scalar(.error(e))
            case (_, _, .failure(let e), _): return .scalar(.error(e))
            case (_, _, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let colDelims), .success(let rowDelims), .success(let ignoreEmpty), .success(let matchMode)):
                guard matchMode == 0 || matchMode == 1 else { return .scalar(.error(.value)) }
                if text.isEmpty {
                    return ignoreEmpty ? .scalar(.error(.calc)) : .scalar(.text(""))
                }
                let ci = (matchMode == 1)
                var rawRows: [String]
                if rowDelims.isEmpty {
                    rawRows = [text]
                } else {
                    rawRows = Self.splitByDelimiters(text, delimiters: rowDelims, caseInsensitive: ci)
                    if ignoreEmpty { rawRows.removeAll { $0.isEmpty } }
                }

                var matrixStrings: [[String]] = []
                var maxCols = 0
                for rStr in rawRows {
                    var cols: [String]
                    if colDelims.isEmpty {
                        cols = [rStr]
                    } else {
                        cols = Self.splitByDelimiters(rStr, delimiters: colDelims, caseInsensitive: ci)
                        if ignoreEmpty { cols.removeAll { $0.isEmpty } }
                    }
                    if ignoreEmpty && cols.isEmpty { continue }
                    maxCols = max(maxCols, cols.count)
                    matrixStrings.append(cols)
                }

                if matrixStrings.isEmpty || maxCols == 0 {
                    return .scalar(.text(""))
                }

                var out: [[ScalarValue]] = []
                for cols in matrixStrings {
                    var row = cols.map { ScalarValue.text($0) }
                    if row.count < maxCols {
                        row.append(contentsOf: Array(repeating: padScalar, count: maxCols - row.count))
                    }
                    out.append(row)
                }
                return .array(out)
            }

        case "TEXT":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            let valScalar = evalScalarArg(arguments[0], context: context)
            if case .error(let e) = valScalar { return .scalar(.error(e)) }
            switch evalStringArg(arguments[1], context: context) {
            case .failure(let e):
                return .scalar(.error(e))
            case .success(let formatCode):
                let uses1904 = workbook.uses1904DateSystem
                if let hook = options.textFormatter,
                   let customFormatted = hook(valScalar, formatCode, uses1904) {
                    return .scalar(.text(customFormatted))
                }
                switch ExcelTextFormatter.format(value: valScalar, formatCode: formatCode, uses1904: uses1904) {
                case .success(let str): return .scalar(.text(str))
                case .failure(let e): return .scalar(.error(e))
                }
            }

        default:
            return nil
        }
    }

    private mutating func extractDelimiters(
        from ast: FormulaAST,
        context: EvaluationContext
    ) -> Result<[String], ExcelError> {
        if ast == .omitted { return .success([]) }
        let mat = valueToMatrix(evaluateAST(ast, context: context))
        var delims: [String] = []
        for row in mat {
            for cell in row {
                switch coerceToString(cell) {
                case .failure(let e): return .failure(e)
                case .success(let s):
                    if !s.isEmpty { delims.append(s) }
                }
            }
        }
        return .success(delims)
    }

    private static func findAllNonOverlappingRanges(
        in text: String,
        delimiters: [String],
        caseInsensitive: Bool,
        fromEnd: Bool
    ) -> [Range<String.Index>] {
        let nonEmpty = delimiters.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
        guard !nonEmpty.isEmpty else { return [] }
        let opts: String.CompareOptions = caseInsensitive ? [.caseInsensitive] : []

        if !fromEnd {
            var results: [Range<String.Index>] = []
            var cursor = text.startIndex
            while cursor < text.endIndex {
                var earliest: Range<String.Index>?
                for d in nonEmpty {
                    if let r = text.range(of: d, options: opts, range: cursor..<text.endIndex) {
                        if let curBest = earliest {
                            if r.lowerBound < curBest.lowerBound {
                                earliest = r
                            }
                        } else {
                            earliest = r
                        }
                    }
                }
                guard let match = earliest else { break }
                results.append(match)
                cursor = match.upperBound
            }
            return results
        } else {
            var results: [Range<String.Index>] = []
            var upperBound = text.endIndex
            let backOpts: String.CompareOptions = caseInsensitive ? [.caseInsensitive, .backwards] : [.backwards]
            while upperBound > text.startIndex {
                var latest: Range<String.Index>?
                for d in nonEmpty {
                    if let r = text.range(of: d, options: backOpts, range: text.startIndex..<upperBound) {
                        if let curBest = latest {
                            if r.upperBound > curBest.upperBound {
                                latest = r
                            }
                        } else {
                            latest = r
                        }
                    }
                }
                guard let match = latest else { break }
                results.append(match)
                upperBound = match.lowerBound
            }
            return results
        }
    }

    private static func splitByDelimiters(
        _ text: String,
        delimiters: [String],
        caseInsensitive: Bool
    ) -> [String] {
        let matches = findAllNonOverlappingRanges(in: text, delimiters: delimiters, caseInsensitive: caseInsensitive, fromEnd: false)
        guard !matches.isEmpty else { return [text] }
        var pieces: [String] = []
        var cursor = text.startIndex
        for m in matches {
            pieces.append(String(text[cursor..<m.lowerBound]))
            cursor = m.upperBound
        }
        pieces.append(String(text[cursor...]))
        return pieces
    }
}

// MARK: - 6. Date & Time Functions (25 Functions)

extension FormulaEvaluationEngine {
    mutating func evaluateDateTimeFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) -> FormulaValue? {
        let uses1904 = workbook.uses1904DateSystem

        switch name {
        case "DATE":
            guard arguments.count == 3 else { return .scalar(.error(.value)) }
            switch (evalIntArg(arguments[0], context: context),
                    evalIntArg(arguments[1], context: context),
                    evalIntArg(arguments[2], context: context)) {
            case (.failure(let e), _, _): return .scalar(.error(e))
            case (_, .failure(let e), _): return .scalar(.error(e))
            case (_, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let y), .success(let m), .success(let d)):
                switch ExcelDateConverter.makeSerial(year: y, month: m, day: d, uses1904: uses1904) {
                case .success(let serial): return .scalar(.number(serial))
                case .failure(let e): return .scalar(.error(e))
                }
            }

        case "DATEVALUE":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            switch evalStringArg(arguments[0], context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let str):
                guard let serial = ExcelDateConverter.parseDateString(str, uses1904: uses1904) else {
                    return .scalar(.error(.value))
                }
                return .scalar(.number(floor(serial + 1e-11)))
            }

        case "TIME":
            guard arguments.count == 3 else { return .scalar(.error(.value)) }
            switch (evalIntArg(arguments[0], context: context),
                    evalIntArg(arguments[1], context: context),
                    evalIntArg(arguments[2], context: context)) {
            case (.failure(let e), _, _): return .scalar(.error(e))
            case (_, .failure(let e), _): return .scalar(.error(e))
            case (_, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let h), .success(let m), .success(let s)):
                guard h <= 32_767 && m <= 32_767 && s <= 32_767 else {
                    return .scalar(.error(.num))
                }
                let totalSeconds = h * 3600 + m * 60 + s
                if totalSeconds < 0 { return .scalar(.error(.num)) }
                let modSeconds = totalSeconds % 86_400
                return .scalar(.number(Double(modSeconds) / 86_400.0))
            }

        case "TIMEVALUE":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            switch evalStringArg(arguments[0], context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let str):
                guard let frac = ExcelDateConverter.parseTimeString(str) else {
                    return .scalar(.error(.value))
                }
                return .scalar(.number(frac - floor(frac)))
            }

        case "YEAR", "MONTH", "DAY", "HOUR", "MINUTE", "SECOND":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            switch evalDateSerialArg(arguments[0], context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let serial):
                switch ExcelDateConverter.components(fromSerial: serial, uses1904: uses1904) {
                case .failure(let e): return .scalar(.error(e))
                case .success(let parts):
                    switch name {
                    case "YEAR": return .scalar(.number(Double(parts.year)))
                    case "MONTH": return .scalar(.number(Double(parts.month)))
                    case "DAY": return .scalar(.number(Double(parts.day)))
                    case "HOUR": return .scalar(.number(Double(parts.hour)))
                    case "MINUTE": return .scalar(.number(Double(parts.minute)))
                    default: return .scalar(.number(Double(parts.second)))
                    }
                }
            }

        case "TODAY":
            guard arguments.isEmpty else { return .scalar(.error(.value)) }
            let now = options.nowProvider()
            let serial = floor(ExcelDateConverter.dateToSerial(now, uses1904: uses1904))
            return .scalar(.number(serial))

        case "NOW":
            guard arguments.isEmpty else { return .scalar(.error(.value)) }
            let now = options.nowProvider()
            return .scalar(.number(ExcelDateConverter.dateToSerial(now, uses1904: uses1904)))

        case "WEEKDAY":
            guard arguments.count >= 1 && arguments.count <= 2 else { return .scalar(.error(.value)) }
            let sRes = evalDateSerialArg(arguments[0], context: context)
            let tRes = arguments.count == 2 ? evalIntArg(arguments[1], context: context, defaultIfOmitted: 1) : .success(1)
            switch (sRes, tRes) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let serial), .success(let returnType)):
                guard serial >= 0 else { return .scalar(.error(.num)) }
                let sunZero = Self.weekdaySundayZero(fromSerial: serial, uses1904: uses1904)
                switch returnType {
                case 1, 17: // 1 (Sun) .. 7 (Sat)
                    return .scalar(.number(Double(sunZero + 1)))
                case 2, 11: // 1 (Mon) .. 7 (Sun)
                    return .scalar(.number(Double(((sunZero + 6) % 7) + 1)))
                case 3:     // 0 (Mon) .. 6 (Sun)
                    return .scalar(.number(Double((sunZero + 6) % 7)))
                case 12:    // 1 (Tue) .. 7 (Mon)
                    return .scalar(.number(Double(((sunZero + 5) % 7) + 1)))
                case 13:    // 1 (Wed) .. 7 (Tue)
                    return .scalar(.number(Double(((sunZero + 4) % 7) + 1)))
                case 14:    // 1 (Thu) .. 7 (Wed)
                    return .scalar(.number(Double(((sunZero + 3) % 7) + 1)))
                case 15:    // 1 (Fri) .. 7 (Thu)
                    return .scalar(.number(Double(((sunZero + 2) % 7) + 1)))
                case 16:    // 1 (Sat) .. 7 (Fri)
                    return .scalar(.number(Double(((sunZero + 1) % 7) + 1)))
                default:
                    return .scalar(.error(.num))
                }
            }

        case "ISOWEEKNUM":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            switch evalDateSerialArg(arguments[0], context: context) {
            case .failure(let e): return .scalar(.error(e))
            case .success(let serial):
                guard let isoWeek = Self.computeISOWeekNumber(serial: serial, uses1904: uses1904) else {
                    return .scalar(.error(.num))
                }
                return .scalar(.number(Double(isoWeek)))
            }

        case "WEEKNUM":
            guard arguments.count >= 1 && arguments.count <= 2 else { return .scalar(.error(.value)) }
            let sRes = evalDateSerialArg(arguments[0], context: context)
            let tRes = arguments.count == 2 ? evalIntArg(arguments[1], context: context, defaultIfOmitted: 1) : .success(1)
            switch (sRes, tRes) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let serial), .success(let returnType)):
                if returnType == 21 {
                    guard let isoWeek = Self.computeISOWeekNumber(serial: serial, uses1904: uses1904) else {
                        return .scalar(.error(.num))
                    }
                    return .scalar(.number(Double(isoWeek)))
                }
                // Week start day (0=Sun, 1=Mon, ..., 6=Sat)
                let weekStartDay: Int
                switch returnType {
                case 1, 17: weekStartDay = 0 // Sunday
                case 2, 11: weekStartDay = 1 // Monday
                case 12: weekStartDay = 2    // Tuesday
                case 13: weekStartDay = 3    // Wednesday
                case 14: weekStartDay = 4    // Thursday
                case 15: weekStartDay = 5    // Friday
                case 16: weekStartDay = 6    // Saturday
                default: return .scalar(.error(.num))
                }
                guard case .success(let parts) = ExcelDateConverter.components(fromSerial: serial, uses1904: uses1904),
                      case .success(let jan1Serial) = ExcelDateConverter.makeSerial(year: parts.year, month: 1, day: 1, uses1904: uses1904) else {
                    return .scalar(.error(.num))
                }
                let daySerial = floor(serial + 1e-11)
                let dayOfYearZero = Int(daySerial - jan1Serial)
                let jan1Dow = Self.weekdaySundayZero(fromSerial: jan1Serial, uses1904: uses1904)
                let offset = (jan1Dow - weekStartDay + 7) % 7
                let weekNum = ((dayOfYearZero + offset) / 7) + 1
                return .scalar(.number(Double(weekNum)))
            }

        case "EDATE", "EOMONTH":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            switch (evalDateSerialArg(arguments[0], context: context),
                    evalIntArg(arguments[1], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let startSerial), .success(let monthsOffset)):
                guard case .success(let parts) = ExcelDateConverter.components(fromSerial: startSerial, uses1904: uses1904) else {
                    return .scalar(.error(.num))
                }
                let totalMonthsZero = (parts.year * 12 + (parts.month - 1)) + monthsOffset
                guard totalMonthsZero >= 0 else { return .scalar(.error(.num)) }
                let targetYear = totalMonthsZero / 12
                let targetMonth = (totalMonthsZero % 12) + 1
                let maxDay = Self.daysInMonth(year: targetYear, month: targetMonth)
                let targetDay = (name == "EOMONTH") ? maxDay : min(max(1, parts.day), maxDay)
                switch ExcelDateConverter.makeSerial(year: targetYear, month: targetMonth, day: targetDay, uses1904: uses1904) {
                case .success(let s): return .scalar(.number(s))
                case .failure(let e): return .scalar(.error(e))
                }
            }

        case "DAYS":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            switch (evalDateSerialArg(arguments[0], context: context),
                    evalDateSerialArg(arguments[1], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let endSerial), .success(let startSerial)):
                return .scalar(.number(floor(endSerial + 1e-11) - floor(startSerial + 1e-11)))
            }

        case "DAYS360":
            guard arguments.count >= 2 && arguments.count <= 3 else { return .scalar(.error(.value)) }
            let sRes = evalDateSerialArg(arguments[0], context: context)
            let eRes = evalDateSerialArg(arguments[1], context: context)
            let mRes = arguments.count == 3 ? evalBoolArg(arguments[2], context: context, defaultIfOmitted: false) : .success(false)
            switch (sRes, eRes, mRes) {
            case (.failure(let e), _, _): return .scalar(.error(e))
            case (_, .failure(let e), _): return .scalar(.error(e))
            case (_, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let s), .success(let e), .success(let european)):
                switch Self.computeDays360(startSerial: s, endSerial: e, european: european, uses1904: uses1904) {
                case .success(let days): return .scalar(.number(Double(days)))
                case .failure(let err): return .scalar(.error(err))
                }
            }

        case "DATEDIF":
            guard arguments.count == 3 else { return .scalar(.error(.value)) }
            switch (evalDateSerialArg(arguments[0], context: context),
                    evalDateSerialArg(arguments[1], context: context),
                    evalStringArg(arguments[2], context: context)) {
            case (.failure(let e), _, _): return .scalar(.error(e))
            case (_, .failure(let e), _): return .scalar(.error(e))
            case (_, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let sRaw), .success(let eRaw), .success(let unitRaw)):
                let s = floor(sRaw + 1e-11)
                let e = floor(eRaw + 1e-11)
                guard s >= 0 && e >= s,
                      case .success(let p1) = ExcelDateConverter.components(fromSerial: s, uses1904: uses1904),
                      case .success(let p2) = ExcelDateConverter.components(fromSerial: e, uses1904: uses1904) else {
                    return .scalar(.error(.num))
                }
                let unit = unitRaw.trimmingCharacters(in: .whitespaces).uppercased()
                switch unit {
                case "D":
                    return .scalar(.number(e - s))
                case "Y":
                    var yrs = p2.year - p1.year
                    if p2.month < p1.month || (p2.month == p1.month && p2.day < p1.day) {
                        yrs -= 1
                    }
                    return .scalar(.number(Double(max(0, yrs))))
                case "M":
                    var mos = (p2.year - p1.year) * 12 + (p2.month - p1.month)
                    if p2.day < p1.day { mos -= 1 }
                    return .scalar(.number(Double(max(0, mos))))
                case "YM":
                    var mos = (p2.year - p1.year) * 12 + (p2.month - p1.month)
                    if p2.day < p1.day { mos -= 1 }
                    return .scalar(.number(Double(max(0, mos) % 12)))
                case "MD":
                    if p2.day >= p1.day {
                        return .scalar(.number(Double(p2.day - p1.day)))
                    }
                    let prevMonth = (p2.month == 1) ? 12 : (p2.month - 1)
                    let prevYear = (p2.month == 1) ? (p2.year - 1) : p2.year
                    if case .success(let anchor) = ExcelDateConverter.makeSerial(year: prevYear, month: prevMonth, day: p1.day, uses1904: uses1904) {
                        return .scalar(.number(max(0.0, e - anchor)))
                    }
                    let dim = Self.daysInMonth(year: prevYear, month: prevMonth)
                    return .scalar(.number(Double(max(0, dim - p1.day) + p2.day)))
                case "YD":
                    let anchorYear = (p2.month > p1.month || (p2.month == p1.month && p2.day >= p1.day))
                        ? p2.year
                        : (p2.year - 1)
                    let clampedDay = min(p1.day, Self.daysInMonth(year: anchorYear, month: p1.month))
                    guard case .success(let anchorSerial) = ExcelDateConverter.makeSerial(
                        year: anchorYear,
                        month: p1.month,
                        day: clampedDay,
                        uses1904: uses1904
                    ) else {
                        return .scalar(.error(.num))
                    }
                    return .scalar(.number(max(0.0, e - anchorSerial)))
                default:
                    return .scalar(.error(.num))
                }
            }

        case "NETWORKDAYS":
            guard arguments.count >= 2 && arguments.count <= 3 else { return .scalar(.error(.value)) }
            let sRes = evalDateSerialArg(arguments[0], context: context)
            let eRes = evalDateSerialArg(arguments[1], context: context)
            let holRes: Result<Set<Int>, ExcelError> = arguments.count == 3 ? extractHolidaySet(from: arguments[2], context: context) : .success([])
            switch (sRes, eRes, holRes) {
            case (.failure(let e), _, _): return .scalar(.error(e))
            case (_, .failure(let e), _): return .scalar(.error(e))
            case (_, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let s), .success(let e), .success(let holidays)):
                // Default weekend = Saturday(6) & Sunday(0)
                let weekendDays: Set<Int> = [0, 6]
                return .scalar(.number(Double(Self.countNetworkDays(
                    start: Int(floor(s + 1e-11)),
                    end: Int(floor(e + 1e-11)),
                    weekendSunZero: weekendDays,
                    holidays: holidays,
                    uses1904: uses1904
                ))))
            }

        case "NETWORKDAYS.INTL":
            guard arguments.count >= 2 && arguments.count <= 4 else { return .scalar(.error(.value)) }
            let sRes = evalDateSerialArg(arguments[0], context: context)
            let eRes = evalDateSerialArg(arguments[1], context: context)
            let wRes: Result<Set<Int>, ExcelError> = arguments.count >= 3 ? parseWeekendSet(from: arguments[2], context: context) : .success([0, 6])
            let holRes: Result<Set<Int>, ExcelError> = arguments.count == 4 ? extractHolidaySet(from: arguments[3], context: context) : .success([])
            switch (sRes, eRes, wRes, holRes) {
            case (.failure(let e), _, _, _): return .scalar(.error(e))
            case (_, .failure(let e), _, _): return .scalar(.error(e))
            case (_, _, .failure(let e), _): return .scalar(.error(e))
            case (_, _, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let s), .success(let e), .success(let weekends), .success(let holidays)):
                return .scalar(.number(Double(Self.countNetworkDays(
                    start: Int(floor(s + 1e-11)),
                    end: Int(floor(e + 1e-11)),
                    weekendSunZero: weekends,
                    holidays: holidays,
                    uses1904: uses1904
                ))))
            }

        case "WORKDAY":
            guard arguments.count >= 2 && arguments.count <= 3 else { return .scalar(.error(.value)) }
            let sRes = evalDateSerialArg(arguments[0], context: context)
            let dRes = evalIntArg(arguments[1], context: context)
            let holRes: Result<Set<Int>, ExcelError> = arguments.count == 3 ? extractHolidaySet(from: arguments[2], context: context) : .success([])
            switch (sRes, dRes, holRes) {
            case (.failure(let e), _, _): return .scalar(.error(e))
            case (_, .failure(let e), _): return .scalar(.error(e))
            case (_, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let s), .success(let days), .success(let holidays)):
                guard let res = Self.addWorkdays(
                    start: Int(floor(s + 1e-11)),
                    offsetDays: days,
                    weekendSunZero: [0, 6],
                    holidays: holidays,
                    uses1904: uses1904
                ) else {
                    return .scalar(.error(.num))
                }
                return .scalar(.number(Double(res)))
            }

        case "WORKDAY.INTL":
            guard arguments.count >= 2 && arguments.count <= 4 else { return .scalar(.error(.value)) }
            let sRes = evalDateSerialArg(arguments[0], context: context)
            let dRes = evalIntArg(arguments[1], context: context)
            let wRes: Result<Set<Int>, ExcelError> = arguments.count >= 3 ? parseWeekendSet(from: arguments[2], context: context) : .success([0, 6])
            let holRes: Result<Set<Int>, ExcelError> = arguments.count == 4 ? extractHolidaySet(from: arguments[3], context: context) : .success([])
            switch (sRes, dRes, wRes, holRes) {
            case (.failure(let e), _, _, _): return .scalar(.error(e))
            case (_, .failure(let e), _, _): return .scalar(.error(e))
            case (_, _, .failure(let e), _): return .scalar(.error(e))
            case (_, _, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let s), .success(let days), .success(let weekends), .success(let holidays)):
                guard let res = Self.addWorkdays(
                    start: Int(floor(s + 1e-11)),
                    offsetDays: days,
                    weekendSunZero: weekends,
                    holidays: holidays,
                    uses1904: uses1904
                ) else {
                    return .scalar(.error(.num))
                }
                return .scalar(.number(Double(res)))
            }

        case "YEARFRAC":
            guard arguments.count >= 2 && arguments.count <= 3 else { return .scalar(.error(.value)) }
            let sRes = evalDateSerialArg(arguments[0], context: context)
            let eRes = evalDateSerialArg(arguments[1], context: context)
            let bRes = arguments.count == 3 ? evalIntArg(arguments[2], context: context, defaultIfOmitted: 0) : .success(0)
            switch (sRes, eRes, bRes) {
            case (.failure(let e), _, _): return .scalar(.error(e))
            case (_, .failure(let e), _): return .scalar(.error(e))
            case (_, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let d1Raw), .success(let d2Raw), .success(let basis)):
                guard (0...4).contains(basis) else { return .scalar(.error(.num)) }
                let s = min(floor(d1Raw + 1e-11), floor(d2Raw + 1e-11))
                let e = max(floor(d1Raw + 1e-11), floor(d2Raw + 1e-11))
                guard s >= 0 else { return .scalar(.error(.num)) }
                if s == e { return .scalar(.number(0.0)) }

                switch basis {
                case 0: // US 30/360
                    switch Self.computeDays360(startSerial: s, endSerial: e, european: false, uses1904: uses1904) {
                    case .success(let d): return .scalar(.number(Double(d) / 360.0))
                    case .failure(let err): return .scalar(.error(err))
                    }
                case 1: // Actual/Actual
                    guard case .success(let p1) = ExcelDateConverter.components(fromSerial: s, uses1904: uses1904),
                          case .success(let p2) = ExcelDateConverter.components(fromSerial: e, uses1904: uses1904) else {
                        return .scalar(.error(.num))
                    }
                    let actualDays = e - s
                    let withinOneYear = (p1.year == p2.year) ||
                        (p2.year == p1.year + 1 && (p2.month < p1.month || (p2.month == p1.month && p2.day <= p1.day)))
                    if withinOneYear {
                        var feb29Included = false
                        if p1.year == p2.year && Self.isLeapYear(p1.year) {
                            feb29Included = true
                        } else {
                            if Self.isLeapYear(p1.year),
                               case .success(let feb29) = ExcelDateConverter.makeSerial(year: p1.year, month: 2, day: 29, uses1904: uses1904),
                               s <= feb29 && feb29 <= e {
                                feb29Included = true
                            }
                            if Self.isLeapYear(p2.year),
                               case .success(let feb29) = ExcelDateConverter.makeSerial(year: p2.year, month: 2, day: 29, uses1904: uses1904),
                               s <= feb29 && feb29 <= e {
                                feb29Included = true
                            }
                        }
                        return .scalar(.number(actualDays / (feb29Included ? 366.0 : 365.0)))
                    } else {
                        var totalYearDays = 0
                        for yr in p1.year...p2.year {
                            totalYearDays += Self.isLeapYear(yr) ? 366 : 365
                        }
                        let avgDays = Double(totalYearDays) / Double(p2.year - p1.year + 1)
                        return .scalar(.number(actualDays / avgDays))
                    }
                case 2: // Actual/360
                    return .scalar(.number((e - s) / 360.0))
                case 3: // Actual/365
                    return .scalar(.number((e - s) / 365.0))
                default: // 4: European 30/360
                    switch Self.computeDays360(startSerial: s, endSerial: e, european: true, uses1904: uses1904) {
                    case .success(let d): return .scalar(.number(Double(d) / 360.0))
                    case .failure(let err): return .scalar(.error(err))
                    }
                }
            }

        default:
            return nil
        }
    }

    // MARK: - Date & Time Helpers

    private mutating func evalDateSerialArg(_ ast: FormulaAST, context: EvaluationContext) -> Result<Double, ExcelError> {
        let s = evalScalarArg(ast, context: context)
        if case .text(let str) = s {
            if let dt = ExcelDateConverter.parseDateString(str, uses1904: workbook.uses1904DateSystem) {
                return .success(dt)
            }
            if let tm = ExcelDateConverter.parseTimeString(str) {
                return .success(tm)
            }
        }
        return coerceToNumber(s)
    }

    static func isLeapYear(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
    }

    static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return isLeapYear(year) ? 29 : 28
        default: return 30
        }
    }

    // Returns 0 = Sunday, 1 = Monday, ..., 6 = Saturday
    static func weekdaySundayZero(fromSerial serial: Double, uses1904: Bool) -> Int {
        let whole = Int(floor(serial + 1e-11))
        if uses1904 {
            // Serial 0 (1904-01-01) was Friday (5)
            return ((whole + 5) % 7 + 7) % 7
        }
        // In Excel 1900 date system:
        // Serial 61 (1900-03-01) was Thursday (4): (61 - 1) % 7 = 60 % 7 = 4!
        // Serial 1 (1900-01-01): Excel returns WEEKDAY(1, 1) = 1 (Sunday -> 0) due to fictional 1900-02-29: (1 - 1) % 7 = 0!
        return (((whole - 1) % 7) + 7) % 7
    }

    static func computeISOWeekNumber(serial: Double, uses1904: Bool) -> Int? {
        guard serial >= 0, let dt = ExcelDateConverter.serialToDate(floor(serial + 1e-11), uses1904: uses1904) else {
            return nil
        }
        var isoCal = Calendar(identifier: .iso8601)
        isoCal.timeZone = TimeZone(secondsFromGMT: 0)!
        return isoCal.component(.weekOfYear, from: dt)
    }

    static func computeDays360(
        startSerial: Double,
        endSerial: Double,
        european: Bool,
        uses1904: Bool
    ) -> Result<Int, ExcelError> {
        guard case .success(let p1) = ExcelDateConverter.components(fromSerial: floor(startSerial + 1e-11), uses1904: uses1904),
              case .success(let p2) = ExcelDateConverter.components(fromSerial: floor(endSerial + 1e-11), uses1904: uses1904) else {
            return .failure(.num)
        }
        var d1 = p1.day
        var d2 = p2.day

        if european {
            if d1 == 31 { d1 = 30 }
            if d2 == 31 { d2 = 30 }
        } else {
            let isStartLastFeb = (p1.month == 2 && p1.day == daysInMonth(year: p1.year, month: 2))
            let isEndLastFeb = (p2.month == 2 && p2.day == daysInMonth(year: p2.year, month: 2))
            if isStartLastFeb && isEndLastFeb {
                d2 = 30
            }
            if d1 == 31 || isStartLastFeb {
                d1 = 30
            }
            if d2 == 31 && d1 == 30 {
                d2 = 30
            }
        }

        let total = (p2.year - p1.year) * 360 + (p2.month - p1.month) * 30 + (d2 - d1)
        return .success(total)
    }

    private mutating func extractHolidaySet(
        from ast: FormulaAST,
        context: EvaluationContext
    ) -> Result<Set<Int>, ExcelError> {
        if ast == .omitted { return .success([]) }
        let scalars = collectAllScalars(arguments: [ast], context: context)
        var set: Set<Int> = []
        for s in scalars {
            if s == .blank { continue }
            if case .text(let str) = s {
                if str.trimmingCharacters(in: .whitespaces).isEmpty { continue }
                if let dt = ExcelDateConverter.parseDateString(str, uses1904: workbook.uses1904DateSystem) {
                    set.insert(Int(floor(dt + 1e-11)))
                    continue
                }
            }
            switch coerceToNumber(s) {
            case .success(let n):
                set.insert(Int(floor(n + 1e-11)))
            case .failure(let e):
                return .failure(e)
            }
        }
        return .success(set)
    }

    private mutating func parseWeekendSet(
        from ast: FormulaAST,
        context: EvaluationContext
    ) -> Result<Set<Int>, ExcelError> {
        if ast == .omitted { return .success([0, 6]) }
        let s = evalScalarArg(ast, context: context)
        if case .error(let e) = s { return .failure(e) }

        if case .text(let mask) = s {
            guard mask.count == 7, mask.allSatisfy({ $0 == "0" || $0 == "1" }) else {
                return .failure(.value)
            }
            // Mask starts on Monday: [Mon(1), Tue(2), Wed(3), Thu(4), Fri(5), Sat(6), Sun(0)]
            let sunZeroMap = [1, 2, 3, 4, 5, 6, 0]
            var set: Set<Int> = []
            for (idx, ch) in mask.enumerated() where ch == "1" {
                set.insert(sunZeroMap[idx])
            }
            if set.count == 7 { return .failure(.value) }
            return .success(set)
        }

        switch coerceToNumber(s) {
        case .failure(let e): return .failure(e)
        case .success(let num):
            switch Int(trunc(num)) {
            case 1: return .success([6, 0]) // Sat, Sun
            case 2: return .success([0, 1]) // Sun, Mon
            case 3: return .success([1, 2]) // Mon, Tue
            case 4: return .success([2, 3]) // Tue, Wed
            case 5: return .success([3, 4]) // Wed, Thu
            case 6: return .success([4, 5]) // Thu, Fri
            case 7: return .success([5, 6]) // Fri, Sat
            case 11: return .success([0])   // Sun
            case 12: return .success([1])   // Mon
            case 13: return .success([2])   // Tue
            case 14: return .success([3])   // Wed
            case 15: return .success([4])   // Thu
            case 16: return .success([5])   // Fri
            case 17: return .success([6])   // Sat
            default: return .failure(.num)
            }
        }
    }

    static func countNetworkDays(
        start: Int,
        end: Int,
        weekendSunZero: Set<Int>,
        holidays: Set<Int>,
        uses1904: Bool
    ) -> Int {
        let sign = end >= start ? 1 : -1
        let lo = min(start, end)
        let hi = max(start, end)
        var count = 0
        for d in lo...hi {
            let dow = weekdaySundayZero(fromSerial: Double(d), uses1904: uses1904)
            if !weekendSunZero.contains(dow) && !holidays.contains(d) {
                count += 1
            }
        }
        return sign * count
    }

    static func addWorkdays(
        start: Int,
        offsetDays: Int,
        weekendSunZero: Set<Int>,
        holidays: Set<Int>,
        uses1904: Bool
    ) -> Int? {
        guard weekendSunZero.count < 7, start >= 0 else { return nil }
        if offsetDays == 0 { return start }
        let step = offsetDays > 0 ? 1 : -1
        var remaining = abs(offsetDays)
        var cur = start
        while remaining > 0 {
            cur += step
            if cur < 0 { return nil }
            let dow = weekdaySundayZero(fromSerial: Double(cur), uses1904: uses1904)
            if !weekendSunZero.contains(dow) && !holidays.contains(cur) {
                remaining -= 1
            }
        }
        return cur
    }
}

// MARK: - 7. Financial Functions (16 Functions)

extension FormulaEvaluationEngine {
    mutating func evaluateFinancialFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) -> FormulaValue? {
        switch name {
        case "PMT":
            guard arguments.count >= 3 && arguments.count <= 5 else { return .scalar(.error(.value)) }
            let rRes = evalNumberArg(arguments[0], context: context)
            let nRes = evalNumberArg(arguments[1], context: context)
            let pvRes = evalNumberArg(arguments[2], context: context)
            let fvRes = arguments.count >= 4 ? evalNumberArg(arguments[3], context: context, defaultIfOmitted: 0.0) : .success(0.0)
            let tRes = arguments.count == 5 ? evalNumberArg(arguments[4], context: context, defaultIfOmitted: 0.0) : .success(0.0)

            switch (rRes, nRes, pvRes, fvRes) {
            case (.failure(let e), _, _, _): return .scalar(.error(e))
            case (_, .failure(let e), _, _): return .scalar(.error(e))
            case (_, _, .failure(let e), _): return .scalar(.error(e))
            case (_, _, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let rate), .success(let nper), .success(let pv), .success(let fv)):
                if case .failure(let e) = tRes { return .scalar(.error(e)) }
                let typeVal = ((try? tRes.get()) ?? 0.0) != 0.0 ? 1.0 : 0.0
                guard let pmt = Self.calcPMT(rate: rate, nper: nper, pv: pv, fv: fv, type: typeVal) else {
                    return .scalar(.error(.num))
                }
                return .scalar(.number(pmt))
            }

        case "IPMT", "PPMT":
            guard arguments.count >= 4 && arguments.count <= 6 else { return .scalar(.error(.value)) }
            let rRes = evalNumberArg(arguments[0], context: context)
            let pRes = evalNumberArg(arguments[1], context: context)
            let nRes = evalNumberArg(arguments[2], context: context)
            let pvRes = evalNumberArg(arguments[3], context: context)
            let fvRes = arguments.count >= 5 ? evalNumberArg(arguments[4], context: context, defaultIfOmitted: 0.0) : .success(0.0)
            let tRes = arguments.count == 6 ? evalNumberArg(arguments[5], context: context, defaultIfOmitted: 0.0) : .success(0.0)

            switch (rRes, pRes, nRes, pvRes) {
            case (.failure(let e), _, _, _): return .scalar(.error(e))
            case (_, .failure(let e), _, _): return .scalar(.error(e))
            case (_, _, .failure(let e), _): return .scalar(.error(e))
            case (_, _, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let rate), .success(let per), .success(let nper), .success(let pv)):
                if case .failure(let e) = fvRes { return .scalar(.error(e)) }
                if case .failure(let e) = tRes { return .scalar(.error(e)) }
                let fv = (try? fvRes.get()) ?? 0.0
                let typeVal = ((try? tRes.get()) ?? 0.0) != 0.0 ? 1.0 : 0.0
                guard per >= 1.0 && per <= nper + 1e-9,
                      let pmt = Self.calcPMT(rate: rate, nper: nper, pv: pv, fv: fv, type: typeVal) else {
                    return .scalar(.error(.num))
                }
                let ipmt: Double
                if rate == 0.0 || (per == 1.0 && typeVal == 1.0) {
                    ipmt = 0.0
                } else if typeVal == 1.0 {
                    guard (1.0 + rate) != 0.0,
                          let fvPrev = Self.calcFV(rate: rate, nper: per - 1.0, pmt: pmt, pv: pv, type: 1.0) else {
                        return .scalar(.error(.num))
                    }
                    ipmt = (fvPrev / (1.0 + rate)) * rate
                } else {
                    guard let fvPrev = Self.calcFV(rate: rate, nper: per - 1.0, pmt: pmt, pv: pv, type: 0.0) else {
                        return .scalar(.error(.num))
                    }
                    ipmt = fvPrev * rate
                }
                let ans = (name == "IPMT") ? ipmt : (pmt - ipmt)
                return .scalar(ans.isFinite ? .number(ans) : .error(.num))
            }

        case "PV":
            guard arguments.count >= 3 && arguments.count <= 5 else { return .scalar(.error(.value)) }
            let rRes = evalNumberArg(arguments[0], context: context)
            let nRes = evalNumberArg(arguments[1], context: context)
            let pmtRes = evalNumberArg(arguments[2], context: context)
            let fvRes = arguments.count >= 4 ? evalNumberArg(arguments[3], context: context, defaultIfOmitted: 0.0) : .success(0.0)
            let tRes = arguments.count == 5 ? evalNumberArg(arguments[4], context: context, defaultIfOmitted: 0.0) : .success(0.0)

            switch (rRes, nRes, pmtRes, fvRes) {
            case (.failure(let e), _, _, _): return .scalar(.error(e))
            case (_, .failure(let e), _, _): return .scalar(.error(e))
            case (_, _, .failure(let e), _): return .scalar(.error(e))
            case (_, _, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let rate), .success(let nper), .success(let pmt), .success(let fv)):
                if case .failure(let e) = tRes { return .scalar(.error(e)) }
                let typeVal = ((try? tRes.get()) ?? 0.0) != 0.0 ? 1.0 : 0.0
                if rate == 0.0 {
                    return .scalar(.number(-(pmt * nper + fv)))
                }
                let g = pow(1.0 + rate, nper)
                guard g.isFinite && g != 0.0 else { return .scalar(.error(.num)) }
                let k = 1.0 + rate * typeVal
                let pv = -(pmt * k * ((g - 1.0) / rate) + fv) / g
                return .scalar(pv.isFinite ? .number(pv) : .error(.num))
            }

        case "FV":
            guard arguments.count >= 3 && arguments.count <= 5 else { return .scalar(.error(.value)) }
            let rRes = evalNumberArg(arguments[0], context: context)
            let nRes = evalNumberArg(arguments[1], context: context)
            let pmtRes = evalNumberArg(arguments[2], context: context)
            let pvRes = arguments.count >= 4 ? evalNumberArg(arguments[3], context: context, defaultIfOmitted: 0.0) : .success(0.0)
            let tRes = arguments.count == 5 ? evalNumberArg(arguments[4], context: context, defaultIfOmitted: 0.0) : .success(0.0)

            switch (rRes, nRes, pmtRes, pvRes) {
            case (.failure(let e), _, _, _): return .scalar(.error(e))
            case (_, .failure(let e), _, _): return .scalar(.error(e))
            case (_, _, .failure(let e), _): return .scalar(.error(e))
            case (_, _, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let rate), .success(let nper), .success(let pmt), .success(let pv)):
                if case .failure(let e) = tRes { return .scalar(.error(e)) }
                let typeVal = ((try? tRes.get()) ?? 0.0) != 0.0 ? 1.0 : 0.0
                guard let fv = Self.calcFV(rate: rate, nper: nper, pmt: pmt, pv: pv, type: typeVal) else {
                    return .scalar(.error(.num))
                }
                return .scalar(.number(fv))
            }

        case "NPER":
            guard arguments.count >= 3 && arguments.count <= 5 else { return .scalar(.error(.value)) }
            let rRes = evalNumberArg(arguments[0], context: context)
            let pmtRes = evalNumberArg(arguments[1], context: context)
            let pvRes = evalNumberArg(arguments[2], context: context)
            let fvRes = arguments.count >= 4 ? evalNumberArg(arguments[3], context: context, defaultIfOmitted: 0.0) : .success(0.0)
            let tRes = arguments.count == 5 ? evalNumberArg(arguments[4], context: context, defaultIfOmitted: 0.0) : .success(0.0)

            switch (rRes, pmtRes, pvRes, fvRes) {
            case (.failure(let e), _, _, _): return .scalar(.error(e))
            case (_, .failure(let e), _, _): return .scalar(.error(e))
            case (_, _, .failure(let e), _): return .scalar(.error(e))
            case (_, _, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let rate), .success(let pmt), .success(let pv), .success(let fv)):
                if case .failure(let e) = tRes { return .scalar(.error(e)) }
                let typeVal = ((try? tRes.get()) ?? 0.0) != 0.0 ? 1.0 : 0.0
                if rate == 0.0 {
                    guard pmt != 0.0 else { return .scalar(.error(.num)) }
                    return .scalar(.number(-(pv + fv) / pmt))
                }
                guard 1.0 + rate > 0.0 else { return .scalar(.error(.num)) }
                let k = 1.0 + rate * typeVal
                let num = pmt * k - fv * rate
                let den = pmt * k + pv * rate
                guard den != 0.0 && (num / den) > 0.0 else { return .scalar(.error(.num)) }
                let nper = Foundation.log(num / den) / Foundation.log(1.0 + rate)
                return .scalar(nper.isFinite ? .number(nper) : .error(.num))
            }

        case "RATE":
            guard arguments.count >= 3 && arguments.count <= 6 else { return .scalar(.error(.value)) }
            let nRes = evalNumberArg(arguments[0], context: context)
            let pmtRes = evalNumberArg(arguments[1], context: context)
            let pvRes = evalNumberArg(arguments[2], context: context)
            let fvRes = arguments.count >= 4 ? evalNumberArg(arguments[3], context: context, defaultIfOmitted: 0.0) : .success(0.0)
            let tRes = arguments.count >= 5 ? evalNumberArg(arguments[4], context: context, defaultIfOmitted: 0.0) : .success(0.0)
            let gRes = arguments.count == 6 ? evalNumberArg(arguments[5], context: context, defaultIfOmitted: 0.1) : .success(0.1)

            switch (nRes, pmtRes, pvRes, fvRes) {
            case (.failure(let e), _, _, _): return .scalar(.error(e))
            case (_, .failure(let e), _, _): return .scalar(.error(e))
            case (_, _, .failure(let e), _): return .scalar(.error(e))
            case (_, _, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let nper), .success(let pmt), .success(let pv), .success(let fv)):
                if case .failure(let e) = tRes { return .scalar(.error(e)) }
                if case .failure(let e) = gRes { return .scalar(.error(e)) }
                guard nper > 0.0 else { return .scalar(.error(.num)) }
                let typeVal = ((try? tRes.get()) ?? 0.0) != 0.0 ? 1.0 : 0.0
                let guess = (try? gRes.get()) ?? 0.1
                guard let solved = Self.solveRateNewton(nper: nper, pmt: pmt, pv: pv, fv: fv, type: typeVal, guess: guess) else {
                    return .scalar(.error(.num))
                }
                return .scalar(.number(solved))
            }

        case "NPV":
            guard arguments.count >= 2 else { return .scalar(.error(.value)) }
            switch (evalNumberArg(arguments[0], context: context),
                    collectAggregateNumbers(arguments: Array(arguments.dropFirst()), context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let rate), .success(let flows)):
                if rate <= -1.0 { return .scalar(.error(.div0)) }
                var npv = 0.0
                var discount = 1.0 + rate
                for cf in flows {
                    npv += cf / discount
                    discount *= (1.0 + rate)
                }
                return .scalar(npv.isFinite ? .number(npv) : .error(.num))
            }

        case "IRR":
            guard arguments.count >= 1 && arguments.count <= 2 else { return .scalar(.error(.value)) }
            let flowsRes = collectAggregateNumbers(arguments: [arguments[0]], context: context)
            let guessRes = arguments.count == 2 ? evalNumberArg(arguments[1], context: context, defaultIfOmitted: 0.1) : .success(0.1)
            switch (flowsRes, guessRes) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let flows), .success(let guess)):
                let hasPos = flows.contains { $0 > 0 }
                let hasNeg = flows.contains { $0 < 0 }
                guard hasPos && hasNeg else { return .scalar(.error(.num)) }
                guard let irr = Self.solveIRR(flows: flows, guess: guess) else {
                    return .scalar(.error(.num))
                }
                return .scalar(.number(irr))
            }

        case "XNPV":
            guard arguments.count == 3 else { return .scalar(.error(.value)) }
            switch (evalNumberArg(arguments[0], context: context),
                    extractPairedCashFlowsAndDates(valuesAST: arguments[1], datesAST: arguments[2], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let rate), .success(let pairs)):
                guard rate > -1.0, let d0 = pairs.first?.date else { return .scalar(.error(.num)) }
                var total = 0.0
                for p in pairs {
                    let expYears = (p.date - d0) / 365.0
                    total += p.flow / pow(1.0 + rate, expYears)
                }
                return .scalar(total.isFinite ? .number(total) : .error(.num))
            }

        case "XIRR":
            guard arguments.count >= 2 && arguments.count <= 3 else { return .scalar(.error(.value)) }
            let pairsRes = extractPairedCashFlowsAndDates(valuesAST: arguments[0], datesAST: arguments[1], context: context)
            let guessRes = arguments.count == 3 ? evalNumberArg(arguments[2], context: context, defaultIfOmitted: 0.1) : .success(0.1)
            switch (pairsRes, guessRes) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let pairs), .success(let guess)):
                let hasPos = pairs.contains { $0.flow > 0 }
                let hasNeg = pairs.contains { $0.flow < 0 }
                guard hasPos && hasNeg, let solved = Self.solveXIRR(pairs: pairs, guess: guess) else {
                    return .scalar(.error(.num))
                }
                return .scalar(.number(solved))
            }

        case "SLN":
            guard arguments.count == 3 else { return .scalar(.error(.value)) }
            switch (evalNumberArg(arguments[0], context: context),
                    evalNumberArg(arguments[1], context: context),
                    evalNumberArg(arguments[2], context: context)) {
            case (.failure(let e), _, _): return .scalar(.error(e))
            case (_, .failure(let e), _): return .scalar(.error(e))
            case (_, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let cost), .success(let salvage), .success(let life)):
                if life == 0.0 { return .scalar(.error(.div0)) }
                return .scalar(.number((cost - salvage) / life))
            }

        case "DB":
            guard arguments.count >= 4 && arguments.count <= 5 else { return .scalar(.error(.value)) }
            let cRes = evalNumberArg(arguments[0], context: context)
            let sRes = evalNumberArg(arguments[1], context: context)
            let lRes = evalNumberArg(arguments[2], context: context)
            let pRes = evalNumberArg(arguments[3], context: context)
            let mRes = arguments.count == 5 ? evalIntArg(arguments[4], context: context, defaultIfOmitted: 12) : .success(12)

            switch (cRes, sRes, lRes, pRes) {
            case (.failure(let e), _, _, _): return .scalar(.error(e))
            case (_, .failure(let e), _, _): return .scalar(.error(e))
            case (_, _, .failure(let e), _): return .scalar(.error(e))
            case (_, _, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let cost), .success(let salvage), .success(let life), .success(let periodRaw)):
                guard case .success(let month) = mRes else {
                    if case .failure(let e) = mRes { return .scalar(.error(e)) }
                    return .scalar(.error(.num))
                }
                let period = Int(trunc(periodRaw))
                let maxPeriod = (month == 12) ? Int(ceil(life)) : (Int(ceil(life)) + 1)
                guard cost >= 0 && salvage >= 0 && life > 0 && period >= 1 && period <= maxPeriod &&
                      (1...12).contains(month) else {
                    return .scalar(.error(.num))
                }
                if cost == 0.0 { return .scalar(.number(0.0)) }
                let rate = salvage == 0.0
                    ? 1.0
                    : ExcelMathHelpers.roundHalfAwayFromZero(1.0 - pow(salvage / cost, 1.0 / life), digits: 3)

                var depr = cost * rate * Double(month) / 12.0
                if period == 1 { return .scalar(.number(depr)) }
                var totalDepr = depr
                for p in 2...period {
                    if month < 12 && p == Int(trunc(life)) + 1 {
                        depr = (cost - totalDepr) * rate * Double(12 - month) / 12.0
                    } else {
                        depr = (cost - totalDepr) * rate
                    }
                    totalDepr += depr
                }
                return .scalar(.number(depr))
            }

        case "DDB":
            guard arguments.count >= 4 && arguments.count <= 5 else { return .scalar(.error(.value)) }
            let cRes = evalNumberArg(arguments[0], context: context)
            let sRes = evalNumberArg(arguments[1], context: context)
            let lRes = evalNumberArg(arguments[2], context: context)
            let pRes = evalNumberArg(arguments[3], context: context)
            let fRes = arguments.count == 5 ? evalNumberArg(arguments[4], context: context, defaultIfOmitted: 2.0) : .success(2.0)

            switch (cRes, sRes, lRes, pRes) {
            case (.failure(let e), _, _, _): return .scalar(.error(e))
            case (_, .failure(let e), _, _): return .scalar(.error(e))
            case (_, _, .failure(let e), _): return .scalar(.error(e))
            case (_, _, _, .failure(let e)): return .scalar(.error(e))
            case (.success(let cost), .success(let salvage), .success(let life), .success(let period)):
                guard case .success(let factor) = fRes else {
                    if case .failure(let e) = fRes { return .scalar(.error(e)) }
                    return .scalar(.error(.num))
                }
                guard cost >= 0 && salvage >= 0 && life > 0 && period > 0 && period <= life && factor > 0 else {
                    return .scalar(.error(.num))
                }
                let rate = min(1.0, factor / life)
                let wholePeriods = Int(floor(period))
                let frac = period - Double(wholePeriods)
                var book = cost
                var currentDepr = 0.0

                if wholePeriods == 0 {
                    currentDepr = min(book * rate * frac, max(0.0, book - salvage))
                    return .scalar(.number(currentDepr))
                }
                for _ in 1...wholePeriods {
                    currentDepr = min(book * rate, max(0.0, book - salvage))
                    book -= currentDepr
                }
                if frac > 1e-12 {
                    currentDepr = min(book * rate * frac, max(0.0, book - salvage))
                }
                return .scalar(.number(currentDepr))
            }

        case "EFFECT":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            switch (evalNumberArg(arguments[0], context: context),
                    evalIntArg(arguments[1], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let nominal), .success(let npery)):
                guard nominal > 0.0 && npery >= 1 else { return .scalar(.error(.num)) }
                let m = Double(npery)
                return .scalar(.number(pow(1.0 + nominal / m, m) - 1.0))
            }

        case "NOMINAL":
            guard arguments.count == 2 else { return .scalar(.error(.value)) }
            switch (evalNumberArg(arguments[0], context: context),
                    evalIntArg(arguments[1], context: context)) {
            case (.failure(let e), _): return .scalar(.error(e))
            case (_, .failure(let e)): return .scalar(.error(e))
            case (.success(let effect), .success(let npery)):
                guard effect > 0.0 && npery >= 1 else { return .scalar(.error(.num)) }
                let m = Double(npery)
                return .scalar(.number(m * (pow(1.0 + effect, 1.0 / m) - 1.0)))
            }

        default:
            return nil
        }
    }

    // MARK: - Financial Numerical Solvers

    private static func calcPMT(rate: Double, nper: Double, pv: Double, fv: Double, type: Double) -> Double? {
        guard nper != 0.0 else { return nil }
        if abs(rate) < 1e-14 {
            return -(pv + fv) / nper
        }
        let g = pow(1.0 + rate, nper)
        guard g.isFinite && (g - 1.0) != 0.0 else { return nil }
        let k = 1.0 + rate * type
        guard k != 0.0 else { return nil }
        let pmt = -(pv * g + fv) * rate / (k * (g - 1.0))
        return pmt.isFinite ? pmt : nil
    }

    private static func calcFV(rate: Double, nper: Double, pmt: Double, pv: Double, type: Double) -> Double? {
        if abs(rate) < 1e-14 {
            return -(pv + pmt * nper)
        }
        let g = pow(1.0 + rate, nper)
        guard g.isFinite else { return nil }
        let k = 1.0 + rate * type
        let fv = -(pv * g + pmt * k * ((g - 1.0) / rate))
        return fv.isFinite ? fv : nil
    }

    private static func tvmResidual(rate r: Double, nper: Double, pmt: Double, pv: Double, fv: Double, type: Double) -> Double {
        if abs(r) < 1e-10 {
            return pv + pmt * nper + fv
        }
        let g = pow(1.0 + r, nper)
        return pv * g + pmt * (1.0 + r * type) * ((g - 1.0) / r) + fv
    }

    private static func solveRateNewton(
        nper: Double,
        pmt: Double,
        pv: Double,
        fv: Double,
        type: Double,
        guess: Double
    ) -> Double? {
        var r = max(-0.9999, guess)
        for _ in 0..<100 {
            let f = tvmResidual(rate: r, nper: nper, pmt: pmt, pv: pv, fv: fv, type: type)
            if !f.isFinite { break }
            if abs(f) < 1e-10 { return r }
            let h = max(1e-7, abs(r) * 1e-6)
            let fp = (tvmResidual(rate: r + h, nper: nper, pmt: pmt, pv: pv, fv: fv, type: type) -
                      tvmResidual(rate: r - h, nper: nper, pmt: pmt, pv: pv, fv: fv, type: type)) / (2.0 * h)
            guard fp.isFinite && abs(fp) > 1e-15 else { break }
            let next = max(-0.999999, r - f / fp)
            if abs(next - r) < 1e-11 { return next }
            r = next
        }

        // Bracketed bisection fallback across [-0.99, 10.0]
        var lo = -0.99
        var hi = 10.0
        var fLo = tvmResidual(rate: lo, nper: nper, pmt: pmt, pv: pv, fv: fv, type: type)
        let fHi = tvmResidual(rate: hi, nper: nper, pmt: pmt, pv: pv, fv: fv, type: type)
        guard fLo.isFinite && fHi.isFinite && fLo * fHi <= 0.0 else { return nil }
        for _ in 0..<120 {
            let mid = 0.5 * (lo + hi)
            let fMid = tvmResidual(rate: mid, nper: nper, pmt: pmt, pv: pv, fv: fv, type: type)
            if abs(fMid) < 1e-10 || (hi - lo) < 1e-11 { return mid }
            if fLo * fMid <= 0.0 {
                hi = mid
            } else {
                lo = mid
                fLo = fMid
            }
        }
        return 0.5 * (lo + hi)
    }

    private static func solveIRR(flows: [Double], guess: Double) -> Double? {
        func npvAndDeriv(_ r: Double) -> (Double, Double) {
            var val = 0.0
            var deriv = 0.0
            let onePlus = 1.0 + r
            for (i, cf) in flows.enumerated() {
                let p = pow(onePlus, Double(i))
                val += cf / p
                if i > 0 {
                    deriv -= Double(i) * cf / (p * onePlus)
                }
            }
            return (val, deriv)
        }

        var r = max(-0.99, guess)
        for _ in 0..<100 {
            let (f, df) = npvAndDeriv(r)
            if !f.isFinite || !df.isFinite { break }
            if abs(f) < 1e-10 { return r }
            if abs(df) < 1e-15 { break }
            let next = max(-0.9999, r - f / df)
            if abs(next - r) < 1e-11 { return next }
            r = next
        }

        // Bisection scan across grid brackets
        let grid: [Double] = [-0.95, -0.75, -0.5, -0.25, -0.1, 0.0, 0.05, 0.1, 0.25, 0.5, 1.0, 2.0, 5.0, 10.0, 50.0]
        for idx in 0..<(grid.count - 1) {
            var lo = grid[idx]
            var hi = grid[idx + 1]
            var fLo = npvAndDeriv(lo).0
            let fHi = npvAndDeriv(hi).0
            if fLo.isFinite && fHi.isFinite && fLo * fHi <= 0.0 {
                for _ in 0..<100 {
                    let mid = 0.5 * (lo + hi)
                    let fMid = npvAndDeriv(mid).0
                    if abs(fMid) < 1e-10 || (hi - lo) < 1e-11 { return mid }
                    if fLo * fMid <= 0.0 { hi = mid } else { lo = mid; fLo = fMid }
                }
                return 0.5 * (lo + hi)
            }
        }
        return nil
    }

    private struct CashFlowDatePair {
        let flow: Double
        let date: Double
    }

    private mutating func extractPairedCashFlowsAndDates(
        valuesAST: FormulaAST,
        datesAST: FormulaAST,
        context: EvaluationContext
    ) -> Result<[CashFlowDatePair], ExcelError> {
        let vScalars = collectAllScalars(arguments: [valuesAST], context: context)
        let dScalars = collectAllScalars(arguments: [datesAST], context: context)
        guard vScalars.count == dScalars.count && !vScalars.isEmpty else {
            return .failure(.num)
        }
        let uses1904 = workbook.uses1904DateSystem
        var pairs: [CashFlowDatePair] = []
        for idx in 0..<vScalars.count {
            if case .error(let e) = vScalars[idx] { return .failure(e) }
            if case .error(let e) = dScalars[idx] { return .failure(e) }
            guard case .success(let cf) = coerceToNumber(vScalars[idx]) else {
                continue
            }
            let dNum: Double
            if case .text(let ds) = dScalars[idx],
               let parsed = ExcelDateConverter.parseDateString(ds, uses1904: uses1904) {
                dNum = floor(parsed + 1e-11)
            } else {
                switch coerceToNumber(dScalars[idx]) {
                case .success(let n): dNum = floor(n + 1e-11)
                case .failure(let e): return .failure(e)
                }
            }
            pairs.append(CashFlowDatePair(flow: cf, date: dNum))
        }
        guard !pairs.isEmpty else { return .failure(.num) }
        return .success(pairs)
    }

    private static func solveXIRR(pairs: [CashFlowDatePair], guess: Double) -> Double? {
        guard let d0 = pairs.first?.date else { return nil }
        func xnpvAndDeriv(_ r: Double) -> (Double, Double) {
            var val = 0.0
            var deriv = 0.0
            let onePlus = 1.0 + r
            for p in pairs {
                let t = (p.date - d0) / 365.0
                let disc = pow(onePlus, t)
                val += p.flow / disc
                if t != 0.0 {
                    deriv -= t * p.flow / (disc * onePlus)
                }
            }
            return (val, deriv)
        }

        var r = max(-0.99, guess)
        for _ in 0..<100 {
            let (f, df) = xnpvAndDeriv(r)
            if !f.isFinite || !df.isFinite { break }
            if abs(f) < 1e-9 { return r }
            if abs(df) < 1e-15 { break }
            let next = max(-0.9999, r - f / df)
            if abs(next - r) < 1e-10 { return next }
            r = next
        }

        let grid: [Double] = [-0.95, -0.5, -0.2, 0.0, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 15.0]
        for idx in 0..<(grid.count - 1) {
            var lo = grid[idx]
            var hi = grid[idx + 1]
            var fLo = xnpvAndDeriv(lo).0
            let fHi = xnpvAndDeriv(hi).0
            if fLo.isFinite && fHi.isFinite && fLo * fHi <= 0.0 {
                for _ in 0..<100 {
                    let mid = 0.5 * (lo + hi)
                    let fMid = xnpvAndDeriv(mid).0
                    if abs(fMid) < 1e-9 || (hi - lo) < 1e-10 { return mid }
                    if fLo * fMid <= 0.0 { hi = mid } else { lo = mid; fLo = fMid }
                }
                return 0.5 * (lo + hi)
            }
        }
        return nil
    }
}

// MARK: - 8. Information Functions (19 Functions)

extension FormulaEvaluationEngine {
    mutating func evaluateInformationFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) -> FormulaValue? {
        switch name {
        case "NA":
            guard arguments.isEmpty else { return .scalar(.error(.value)) }
            return .scalar(.error(.na))

        case "ISBLANK":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let val = evaluateAST(arguments[0], context: context)
            return liftUnary(val) { .boolean($0 == .blank) }

        case "ISERR":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let val = evaluateAST(arguments[0], context: context)
            return liftUnary(val) { s in
                if case .error(let e) = s { return .boolean(e != .na) }
                return .boolean(false)
            }

        case "ISERROR":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let val = evaluateAST(arguments[0], context: context)
            return liftUnary(val) { s in
                if case .error = s { return .boolean(true) }
                return .boolean(false)
            }

        case "ISNA":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let val = evaluateAST(arguments[0], context: context)
            return liftUnary(val) { .boolean($0 == .error(.na)) }

        case "ISLOGICAL":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let val = evaluateAST(arguments[0], context: context)
            return liftUnary(val) { s in
                if case .boolean = s { return .boolean(true) }
                return .boolean(false)
            }

        case "ISNUMBER":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let val = evaluateAST(arguments[0], context: context)
            return liftUnary(val) { s in
                switch s {
                case .number, .date: return .boolean(true)
                default: return .boolean(false)
                }
            }

        case "ISTEXT":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let val = evaluateAST(arguments[0], context: context)
            return liftUnary(val) { s in
                if case .text = s { return .boolean(true) }
                return .boolean(false)
            }

        case "ISNONTEXT":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let val = evaluateAST(arguments[0], context: context)
            return liftUnary(val) { s in
                if case .text = s { return .boolean(false) }
                return .boolean(true)
            }

        case "ISREF":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let val = evaluateAST(arguments[0], context: context)
            if case .reference(let ref) = val, !ref.areas.isEmpty {
                return .scalar(.boolean(true))
            }
            return .scalar(.boolean(false))

        case "ISFORMULA":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let val = evaluateAST(arguments[0], context: context)
            if case .scalar(.error(let e)) = val { return .scalar(.error(e)) }
            guard case .reference(let ref) = val,
                  ref.areas.count == 1,
                  let area = ref.areas.first,
                  !area.is3D else {
                return .scalar(.error(.value))
            }
            let norm = effectiveRange(for: area, onSheet: area.startSheetIndex)
            if norm.start == norm.end {
                let hasFormula = (workbook.sheets[area.startSheetIndex].cells[norm.start]?.formula?
                    .trimmingCharacters(in: .whitespaces).isEmpty == false)
                return .scalar(.boolean(hasFormula))
            }
            var out: [[ScalarValue]] = []
            for r in norm.start.row...norm.end.row {
                var row: [ScalarValue] = []
                for c in norm.start.column...norm.end.column {
                    let addr = CellAddress(uncheckedRow: r, column: c)
                    let hasFormula = (workbook.sheets[area.startSheetIndex].cells[addr]?.formula?
                        .trimmingCharacters(in: .whitespaces).isEmpty == false)
                    row.append(.boolean(hasFormula))
                }
                out.append(row)
            }
            return .array(out)

        case "ISEVEN", "ISODD":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let s = evalScalarArg(arguments[0], context: context)
            // Excel ISEVEN / ISODD return #VALUE! on logical TRUE/FALSE
            if case .boolean = s { return .scalar(.error(.value)) }
            switch coerceToNumber(s) {
            case .failure(let e):
                return .scalar(.error(e))
            case .success(let d):
                let truncated = Int64(trunc(d))
                let isEven = (truncated % 2 == 0)
                return .scalar(.boolean(name == "ISEVEN" ? isEven : !isEven))
            }

        case "ERROR.TYPE":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let val = evaluateAST(arguments[0], context: context)
            return liftUnary(val) { s in
                if case .error(let e) = s {
                    return .number(Double(e.errorTypeNumber))
                }
                return .error(.na)
            }

        case "TYPE":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let val = evaluateAST(arguments[0], context: context)
            switch val {
            case .array(let mat):
                if mat.count > 1 || (mat.first?.count ?? 0) > 1 {
                    return .scalar(.number(64.0))
                }
                return .scalar(.number(Self.excelTypeCode(for: mat.first?.first ?? .blank)))
            case .reference(let ref):
                if ref.areas.count == 1, let area = ref.areas.first, !area.is3D {
                    let norm = area.rawRange.normalized
                    if norm.start != norm.end {
                        return .scalar(.number(64.0))
                    }
                    let cell = readSingleCell(sheetIndex: area.startSheetIndex, address: norm.start)
                    return .scalar(.number(Self.excelTypeCode(for: cell)))
                }
                return .scalar(.number(16.0))
            case .scalar(let s):
                return .scalar(.number(Self.excelTypeCode(for: s)))
            case .omitted:
                return .scalar(.number(1.0))
            case .lambda:
                return .scalar(.number(128.0))
            }

        case "N":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let s = evalScalarArg(arguments[0], context: context)
            switch s {
            case .number(let n):
                return .scalar(.number(n))
            case .date(let d):
                return .scalar(.number(ExcelDateConverter.dateToSerial(d, uses1904: workbook.uses1904DateSystem)))
            case .boolean(let b):
                return .scalar(.number(b ? 1.0 : 0.0))
            case .error(let e):
                return .scalar(.error(e))
            case .text, .blank:
                return .scalar(.number(0.0))
            }

        case "T":
            guard arguments.count == 1 else { return .scalar(.error(.value)) }
            let s = evalScalarArg(arguments[0], context: context)
            switch s {
            case .text(let str):
                return .scalar(.text(str))
            case .error(let e):
                return .scalar(.error(e))
            default:
                return .scalar(.text(""))
            }

        case "SHEET":
            guard arguments.count <= 1 else { return .scalar(.error(.value)) }
            if arguments.isEmpty || arguments[0] == .omitted {
                return .scalar(.number(Double(context.sheetIndex + 1)))
            }
            let val = evaluateAST(arguments[0], context: context)
            switch val {
            case .reference(let ref):
                guard let first = ref.areas.first else { return .scalar(.error(.ref)) }
                return .scalar(.number(Double(first.startSheetIndex + 1)))
            case .scalar(.text(let sName)):
                if let idx = findSheetIndex(named: sName) {
                    return .scalar(.number(Double(idx + 1)))
                }
                return .scalar(.error(.na))
            case .scalar(.error(let e)):
                return .scalar(.error(e))
            default:
                return .scalar(.error(.na))
            }

        case "SHEETS":
            guard arguments.count <= 1 else { return .scalar(.error(.value)) }
            if arguments.isEmpty || arguments[0] == .omitted {
                return .scalar(.number(Double(workbook.sheets.count)))
            }
            let val = evaluateAST(arguments[0], context: context)
            switch val {
            case .reference(let ref):
                var covered: Set<Int> = []
                for area in ref.areas {
                    for sIdx in area.sheetRange { covered.insert(sIdx) }
                }
                return .scalar(.number(Double(covered.count)))
            case .scalar(.error(let e)):
                return .scalar(.error(e))
            default:
                return .scalar(.error(.value))
            }

        default:
            return nil
        }
    }

    private static func excelTypeCode(for scalar: ScalarValue) -> Double {
        switch scalar {
        case .number, .date, .blank:
            return 1.0
        case .text:
            return 2.0
        case .boolean:
            return 4.0
        case .error:
            return 16.0
        }
    }
}
