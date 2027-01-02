import Foundation

// MARK: - Reference Resolution, Coercion, Array Broadcasting and Operators

extension FormulaEvaluationEngine {
    func findSheetIndex(named name: String) -> Int? {
        if name.hasPrefix("[0]") {
            return sheetIndexByLowerName[name.dropFirst(3).lowercased()]
        }
        return sheetIndexByLowerName[name.lowercased()]
    }

    func resolveSheetQualifier(_ qualifier: SheetQualifier?, defaultSheet: Int) -> (Int, Int)? {
        guard let qualifier else {
            guard defaultSheet >= 0 && defaultSheet < workbook.sheets.count else { return nil }
            return (defaultSheet, defaultSheet)
        }
        switch qualifier {
        case .single(let name):
            if let exact = findSheetIndex(named: name) { return (exact, exact) }
            if let colonIdx = name.firstIndex(of: ":") {
                let first = String(name[..<colonIdx])
                let second = String(name[name.index(after: colonIdx)...])
                if let s1 = findSheetIndex(named: first), let s2 = findSheetIndex(named: second) {
                    return (s1, s2)
                }
            }
            return nil
        case .range(let startName, let endName):
            guard let s1 = findSheetIndex(named: startName),
                  let s2 = findSheetIndex(named: endName) else { return nil }
            return (s1, s2)
        }
    }

    func isNameFromFile(_ expression: String) -> Bool {
        guard let source = workbook.source else { return false }
        return source.originalNames.values.contains(expression)
            || source.originals.values.contains { $0.definedNames.values.contains(expression) }
    }

    /// Evaluates an argument that the result may not depend on. See `BoundValue`.
    mutating func evaluateProvisionally(_ ast: FormulaAST, context: EvaluationContext) -> BoundValue {
        provisionally { $0.evaluateAST(ast, context: context) }
    }

    /// The value, for a formula that depends on it.
    func use(_ bound: BoundValue) -> FormulaValue {
        if bound.isProvisional { missingInput.wasNeeded = true }
        return bound.value
    }

    /// Runs a step that can find out itself that something is missing.
    private mutating func provisionally(_ step: (inout Self) -> FormulaValue) -> BoundValue {
        let before = missingInput.wasNeeded
        defer { missingInput.wasNeeded = before }
        missingInput.wasNeeded = false
        let value = step(&self)
        return BoundValue(value: value, isProvisional: missingInput.wasNeeded)
    }

    /// The error that a function certainly gives because of one argument, although another one needs something missing. It
    /// does not matter then what Excel knows about the other.
    ///
    /// This evaluates arguments again, two levels deep for functions in functions. See `MissingInput.Search`.
    mutating func certainError(
        in arguments: [FormulaAST], of name: String, domain: FunctionDomain, context: EvaluationContext
    ) -> ExcelError? {
        let search = missingInput.search
        guard search.depth < 2, search.remainingWork > 0, !ranOutOfStack, domain.passesErrors(name) else { return nil }
        missingInput.search.depth += 1
        defer { missingInput.search.depth -= 1 }
        for (index, argument) in arguments.enumerated() where argument != .omitted {
            let use = FunctionDomain.use(ofArgument: index, in: name)
            guard use != .fallback else { continue }
            var error: ExcelError?
            let value = provisionally { engine in
                let value = engine.evaluateAST(argument, context: context)
                switch use {
                case .value: error = engine.decidingError(value)
                case .everyCell: error = engine.valueToMatrix(value).joined().lazy.compactMap(\.error).first
                case .reference, .fallback: if case .scalar(let scalar) = value { error = scalar.error }
                }
                return value
            }
            if let error, !value.isProvisional { return error }
        }
        return nil
    }

    /// The error that an operand gives to every calculation with it.
    mutating func decidingError(_ operand: FormulaValue) -> ExcelError? {
        switch operand {
        case .scalar(.error(let error)): return error
        case .reference(let ref):
            guard ref.areas.count == 1, let area = ref.areas.first, !area.is3D, area.rawRange.start == area.rawRange.end,
                  case .error(let error) = readSingleCell(sheetIndex: area.startSheetIndex, address: area.rawRange.start) else {
                return nil
            }
            return error
        default: return nil
        }
    }

    private static let nameOrigin = CellAddress(uncheckedRow: 1, column: 1)

    func lookupDefinedNameFormula(_ name: String, scopedSheetIndex: Int?) -> String? {
        let lower = name.lowercased()
        if let sIdx = scopedSheetIndex, let expr = sheetDefinedNamesByLower[sIdx]?[lower] {
            return expr
        }
        return definedNamesByLower[lower]
    }

    mutating func resolveNamedIdentifier(
        sheetQual: SheetQualifier?,
        name: String,
        context: EvaluationContext
    ) -> FormulaValue {
        let cleanIdent = ExcelNameNormalizer.normalizeIdentifier(name)
        let upper = cleanIdent.uppercased()
        if sheetQual == nil, let bound = context.localBindings[upper] {
            return use(bound)
        }

        let rawUpper = name.trimmingCharacters(in: .whitespaces).uppercased()
        if sheetQual == nil, rawUpper.hasPrefix("_XLFN._XLETA.") || rawUpper.hasPrefix("_XLETA.") {
            return makeEtaLambda(forFunctionName: upper, sheetIndex: context.sheetIndex)
        }

        let targetSheetIndex: Int
        if let sheetQual {
            if case .single(let book) = sheetQual, book.hasPrefix("["), book.hasSuffix("]") {
                guard book == "[0]" else { return .scalar(.error(.ref)) }
                guard let expression = definedNamesByLower[cleanIdent.lowercased()] else { return .scalar(.error(.name)) }
                let key = "[0]::" + upper
                guard activeNamedStack.insert(key).inserted else { return .scalar(.error(.calc)) }
                defer { activeNamedStack.remove(key) }
                var named = context.arrayContext
                named.origin = Self.nameOrigin
                return evaluateFormulaString(expression, context: named, isFromFile: isNameFromFile(expression))
            }
            guard case .single(let sName) = sheetQual, let sIdx = findSheetIndex(named: sName) else {
                return .scalar(.error(.name))
            }
            targetSheetIndex = sIdx
        } else {
            targetSheetIndex = context.sheetIndex
        }

        let cycleKey = "\(targetSheetIndex)::\(upper)"
        if activeNamedStack.contains(cycleKey) { return .scalar(.error(.calc)) }

        let lower = cleanIdent.lowercased()
        var foundFormula = sheetDefinedNamesByLower[targetSheetIndex]?[lower]
        if foundFormula == nil, sheetQual == nil {
            foundFormula = definedNamesByLower[lower]
        }

        if let expr = foundFormula {
            activeNamedStack.insert(cycleKey)
            var namedCtx = EvaluationContext(sheetIndex: targetSheetIndex, currentAddress: context.currentAddress)
            namedCtx.origin = Self.nameOrigin
            let value = evaluateFormulaString(expr, context: namedCtx, isFromFile: isNameFromFile(expr))
            activeNamedStack.remove(cycleKey)
            return value
        }

        if sheetQual == nil, tablesByLowerName[lower] != nil {
            return resolveStructuredReference(
                StructuredReference(tableName: cleanIdent, items: [.data], startColumn: nil, endColumn: nil),
                context: context
            )
        }

        if sheetQual == nil, ExcelNameNormalizer.isEtaCapableFunction(upper) {
            return makeEtaLambda(forFunctionName: upper, sheetIndex: context.sheetIndex)
        }

        // A function given by its name, such as `BYROW(A1:B2,GEOMEAN)`.
        if sheetQual == nil, FunctionDomain(upper) != .unknown { missingInput.wasNeeded = true }
        return .scalar(.error(.name))
    }

    func makeEtaLambda(forFunctionName fnUpper: String, sheetIndex: Int) -> FormulaValue {
        let binaryFunctions: Set<String> = [
            "MOD", "POWER", "ATAN2", "LOG", "ROUND", "ROUNDUP", "ROUNDDOWN", "MROUND",
            "CEILING", "CEILING.MATH", "FLOOR", "FLOOR.MATH", "QUOTIENT", "GCD", "LCM",
            "COMBIN", "COMBINA", "PERMUT", "BITAND", "BITOR", "BITXOR", "BITLSHIFT", "BITRSHIFT",
            "EXACT", "LEFT", "RIGHT", "LEFTB", "RIGHTB", "REPT", "COMPLEX", "IMDIV", "IMPOWER",
            "IMSUB", "PERCENTOF"
        ]
        if binaryFunctions.contains(fnUpper) {
            return .lambda(LambdaClosure(
                parameters: ["__ETA_A", "__ETA_B"],
                body: .functionCall(
                    name: fnUpper,
                    arguments: [.named(sheet: nil, name: "__ETA_A"), .named(sheet: nil, name: "__ETA_B")]
                ),
                capturedSheetIndex: sheetIndex,
                capturedBindings: [:]
            ))
        }
        return .lambda(LambdaClosure(
            parameters: ["__ETA_A", "__ETA_B"],
            body: .functionCall(
                name: "IF",
                arguments: [
                    .functionCall(name: "ISOMITTED", arguments: [.named(sheet: nil, name: "__ETA_B")]),
                    .functionCall(name: fnUpper, arguments: [.named(sheet: nil, name: "__ETA_A")]),
                    .functionCall(
                        name: fnUpper,
                        arguments: [.named(sheet: nil, name: "__ETA_A"), .named(sheet: nil, name: "__ETA_B")]
                    )
                ]
            ),
            capturedSheetIndex: sheetIndex,
            capturedBindings: [:]
        ))
    }

    func resolveStructuredReference(_ sref: StructuredReference, context: EvaluationContext) -> FormulaValue {
        let matchedTable: SpreadsheetTable?
        if let tName = sref.tableName {
            matchedTable = tablesByLowerName[tName.lowercased()]
        } else if let curAddr = context.currentAddress,
                  let sheetTables = tablesBySheetIndex[context.sheetIndex] {
            matchedTable = sheetTables.first { $0.range.contains(curAddr) }
        } else {
            matchedTable = nil
        }

        guard let table = matchedTable,
              let tableSheetIdx = findSheetIndex(named: table.sheetName) else {
            return .scalar(.error(.ref))
        }

        switch table.cells(of: sref, row: context.currentAddress?.row) {
        case .failure(let failure): return .scalar(.error(failure.error))
        case .success(let range):
            return .reference(EvaluatedReference(area: ReferenceArea(
                startSheetIndex: tableSheetIdx, endSheetIndex: tableSheetIdx, rawRange: range
            )))
        }
    }

    mutating func resolveSpillOperator(on base: FormulaValue) -> FormulaValue {
        if case .scalar(.error(let err)) = base { return .scalar(.error(err)) }
        guard case .reference(let ref) = base, let area = singleArea(of: ref) else {
            return .scalar(.error(.ref))
        }

        let originAddr = area.rawRange.start
        let coord = CellCoordinate(sheetIndex: area.startSheetIndex, address: originAddr)
        if !ensureCellEvaluated(coord) { return .scalar(.error(.calc)) }

        if let cellVal = workbook.sheets[area.startSheetIndex].cells[originAddr]?.value,
           case .error(let err) = cellVal {
            return .scalar(.error(err))
        }

        // Legacy array outputs occupy fixed cells, not a dynamic spill range.
        if workbook.sheets[area.startSheetIndex].cells[originAddr]?.legacyArrayRange != nil { return base }
        let spilled = spillRanges[coord]
            ?? workbook.sheets[area.startSheetIndex].cells[originAddr]?.spillTargetRange
            ?? CellRange(uncheckedStart: originAddr, end: originAddr)

        return .reference(EvaluatedReference(area: ReferenceArea(
            startSheetIndex: area.startSheetIndex,
            endSheetIndex: area.startSheetIndex,
            rawRange: spilled
        )))
    }

    mutating func evaluateOperand(_ ast: FormulaAST, context: EvaluationContext) -> FormulaValue {
        scalarOperand(evaluateAST(ast, context: context), expression: ast, context: context)
    }

    func scalarOperand(_ value: FormulaValue, expression: FormulaAST?, context: EvaluationContext) -> FormulaValue {
        guard context.usesImplicitIntersection else { return value }
        // A named array is scalar here. Literal arrays and array functions can feed an outer aggregate.
        if case .array = value {
            guard case .named = expression else { return value }
        }
        return applyImplicitIntersection(on: value, context: context)
    }

    func applyImplicitIntersection(on value: FormulaValue, context: EvaluationContext) -> FormulaValue {
        switch value {
        case .omitted: return .scalar(.blank)
        case .scalar(let s): return .scalar(s)
        case .array(let mat): return .scalar(mat.first?.first ?? .blank)
        case .lambda: return .scalar(.error(.calc))
        case .reference(let ref):
            guard let area = singleArea(of: ref) else { return .scalar(.error(.value)) }
            let norm = area.rawRange.normalized
            if norm.start == norm.end { return value }
            guard let cur = context.currentAddress else { return .scalar(.error(.value)) }
            let target = CellAddress(
                uncheckedRow: norm.rowCount == 1 ? norm.start.row : cur.row,
                column: norm.columnCount == 1 ? norm.start.column : cur.column
            )
            guard norm.contains(target) else { return .scalar(.error(.value)) }
            return .reference(EvaluatedReference(area: ReferenceArea(
                startSheetIndex: area.startSheetIndex, endSheetIndex: area.startSheetIndex,
                rawRange: CellRange(uncheckedStart: target, end: target)
            )))
        }
    }

    // MARK: - Reference Clamping and Cell Reading

    /// The only area of a reference. Few functions accept several sheets, as in `Jan:Dec!A1`. For the others this records that
    /// the saved result has to stay.
    func singleArea(of reference: EvaluatedReference) -> ReferenceArea? {
        guard reference.areas.count == 1, let area = reference.areas.first else { return nil }
        guard !area.is3D else {
            missingInput.wasNeeded = true
            return nil
        }
        return area
    }

    func effectiveRange(for area: ReferenceArea, onSheetAt sheetIndex: Int, clampToUsedBounds: Bool = false) -> CellRange {
        let dims = usedDimensions(forSheet: sheetIndex)
        let norm = area.rawRange.normalized
        let startRow = norm.start.row
        let endRow = (area.isFullColumn || clampToUsedBounds)
            ? min(norm.end.row, max(startRow, dims.maxRow))
            : norm.end.row
        let startCol = norm.start.column
        let endCol = (area.isFullRow || clampToUsedBounds)
            ? min(norm.end.column, max(startCol, dims.maxColumn))
            : norm.end.column
        return CellRange(
            uncheckedStart: CellAddress(uncheckedRow: startRow, column: startCol),
            end: CellAddress(uncheckedRow: endRow, column: endCol)
        )
    }

    mutating func readSingleCell(sheetIndex: Int, address: CellAddress) -> ScalarValue {
        guard sheetIndex >= 0 && sheetIndex < workbook.sheets.count,
              address.row >= 1 && address.row <= CellAddress.maxRow,
              address.column >= 1 && address.column <= CellAddress.maxColumn else {
            return .error(.ref)
        }
        let coord = CellCoordinate(sheetIndex: sheetIndex, address: address)
        if let anchor = spillOwnerByTarget[coord], !ensureCellEvaluated(anchor) {
            return .error(.calc)
        }
        if !ensureCellEvaluated(coord) {
            return .error(.calc)
        }
        guard let cell = workbook.sheets[sheetIndex].cells[address] else {
            return .blank
        }
        return ScalarValue(cell.value)
    }

    mutating func valueToMatrix(_ value: FormulaValue) -> [[ScalarValue]] {
        switch value {
        case .omitted: return [[.blank]]
        case .scalar(let s): return [[s]]
        case .array(let mat): return mat.isEmpty ? [[.blank]] : mat
        case .lambda: return [[.error(.calc)]]
        case .reference(let ref):
            guard let area = singleArea(of: ref) else { return [[.error(.value)]] }
            let clamped = effectiveRange(for: area, onSheetAt: area.startSheetIndex)
            ensureFormulasEvaluated(onSheetAt: area.startSheetIndex, in: clamped)
            let rCount = clamped.rowCount, cCount = clamped.columnCount
            guard allowsArray(rows: rCount, columns: cCount) else { return [[.error(.num)]] }
            let sheetCells = workbook.sheets[area.startSheetIndex].cells

            if rCount * cCount > sheetCells.count * 2 {
                var matrix = Array(repeating: Array(repeating: ScalarValue.blank, count: cCount), count: rCount)
                for (addr, cell) in sheetCells where clamped.contains(addr) {
                    matrix[addr.row - clamped.start.row][addr.column - clamped.start.column] = ScalarValue(cell.value)
                }
                return matrix
            }

            return (clamped.start.row...clamped.end.row).map { r in
                (clamped.start.column...clamped.end.column).map { c in
                    sheetCells[CellAddress(uncheckedRow: r, column: c)].map { ScalarValue($0.value) } ?? .blank
                }
            }
        }
    }

    mutating func singleScalar(from value: FormulaValue, context: EvaluationContext? = nil) -> ScalarValue {
        switch value {
        case .omitted: return .blank
        case .scalar(let s): return s
        case .array(let mat): return mat.first?.first ?? .blank
        case .lambda: return .error(.calc)
        case .reference(let ref):
            guard let area = singleArea(of: ref) else { return .error(.value) }
            let norm = area.rawRange.normalized
            if norm.start == norm.end {
                return readSingleCell(sheetIndex: area.startSheetIndex, address: norm.start)
            }
            if let context, context.usesImplicitIntersection {
                return singleScalar(from: applyImplicitIntersection(on: value, context: context))
            }
            if let context, let cur = context.currentAddress, area.startSheetIndex == context.sheetIndex {
                if norm.start.column == norm.end.column && cur.row >= norm.start.row && cur.row <= norm.end.row {
                    let addr = CellAddress(uncheckedRow: cur.row, column: norm.start.column)
                    return readSingleCell(sheetIndex: area.startSheetIndex, address: addr)
                }
                if norm.start.row == norm.end.row && cur.column >= norm.start.column && cur.column <= norm.end.column {
                    let addr = CellAddress(uncheckedRow: norm.start.row, column: cur.column)
                    return readSingleCell(sheetIndex: area.startSheetIndex, address: addr)
                }
                return .error(.value)
            }
            return readSingleCell(sheetIndex: area.startSheetIndex, address: norm.start)
        }
    }

    // MARK: - Type Coercion

    /// Infinity and values that are no number must not get into another calculation.
    static func inRange(_ result: ScalarValue) -> ScalarValue {
        if case .number(let number) = result, !number.isFinite { return .error(.num) }
        return result
    }

    func coerceToNumber(_ scalar: ScalarValue) -> Result<Double, ExcelError> {
        Self.staticCoerceNumber(scalar, uses1904: workbook.uses1904DateSystem)
    }

    func coerceToString(_ scalar: ScalarValue) -> Result<String, ExcelError> {
        Self.staticCoerceString(scalar, uses1904: workbook.uses1904DateSystem)
    }

    func coerceToBoolean(_ scalar: ScalarValue) -> Result<Bool, ExcelError> {
        switch scalar {
        case .error(let e): return .failure(e)
        case .blank: return .success(false)
        case .boolean(let b): return .success(b)
        case .number(let n): return n.isFinite ? .success(n != 0.0) : .failure(.num)
        case .date(let d): return .success(ExcelDateConverter.dateToSerial(d, uses1904: workbook.uses1904DateSystem) != 0.0)
        case .text(let s):
            let upper = s.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if upper == "TRUE" { return .success(true) }
            if upper == "FALSE" { return .success(false) }
            return .failure(.value)
        }
    }

    static func parseFormattedNumber(_ trimmed: String) -> Double? {
        var s = trimmed.unicodeScalars.contains { $0.value >= 0xFF01 } ? EastAsianTextTables.convertToASC(trimmed) : trimmed
        var negative = false
        if s.hasPrefix("(") && s.hasSuffix(")") {
            negative = true
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        let percent = s.hasSuffix("%")
        if percent { s = String(s.dropLast()).trimmingCharacters(in: .whitespaces) }
        if s.hasPrefix("-") {
            negative.toggle()
            s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces)
        } else if s.hasPrefix("+") {
            s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        if s.hasPrefix("$") || s.hasPrefix("¥") || s.hasPrefix("€") || s.hasPrefix("£") {
            s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        if s.contains("/") {
            guard !percent else { return nil }
            let parts = s.split(separator: " ")
            guard parts.count == 2, let whole = UInt(parts[0]) else { return nil }
            let fraction = parts[1].split(separator: "/", omittingEmptySubsequences: false)
            guard fraction.count == 2, let numerator = UInt(fraction[0]),
                  let denominator = UInt(fraction[1]), denominator > 0 else { return nil }
            let value = Double(whole) + Double(numerator) / Double(denominator)
            return negative ? -value : value
        }
        if s.contains(",") {
            let parts = s.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count <= 2, !parts.dropFirst().contains(where: { $0.contains(",") }) else { return nil }
            let groups = parts[0].split(separator: ",", omittingEmptySubsequences: false)
            guard let first = groups.first, !first.isEmpty && first.count <= 3,
                  first.allSatisfy(\.isNumber) else { return nil }
            for g in groups.dropFirst() {
                guard g.count == 3 && g.allSatisfy(\.isNumber) else { return nil }
            }
            s = s.replacingOccurrences(of: ",", with: "")
        }
        guard let val = Double(s), val.isFinite else { return nil }
        return (negative ? -val : val) / (percent ? 100 : 1)
    }

    static func staticCoerceNumber(_ scalar: ScalarValue, uses1904: Bool) -> Result<Double, ExcelError> {
        switch scalar {
        case .error(let e): return .failure(e)
        case .blank: return .success(0.0)
        case .number(let n): return n.isFinite ? .success(n) : .failure(.num)
        case .boolean(let b): return .success(b ? 1.0 : 0.0)
        case .date(let d): return .success(ExcelDateConverter.dateToSerial(d, uses1904: uses1904))
        case .text(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .failure(.value) }
            if let d = Double(trimmed), d.isFinite { return .success(d) }
            if let f = parseFormattedNumber(trimmed) { return .success(f) }
            if let ds = ExcelDateConverter.parseDateString(trimmed, uses1904: uses1904) { return .success(ds) }
            if let ts = ExcelDateConverter.parseTimeString(trimmed) { return .success(ts) }
            return .failure(.value)
        }
    }

    static func staticCoerceString(_ scalar: ScalarValue, uses1904: Bool) -> Result<String, ExcelError> {
        switch scalar {
        case .error(let e): return .failure(e)
        case .blank: return .success("")
        case .text(let s): return .success(s)
        case .boolean(let b): return .success(b ? "TRUE" : "FALSE")
        case .number(let n):
            guard n.isFinite else { return .failure(.num) }
            return .success(SpreadsheetFormat.formulaNumberString(n))
        case .date(let d):
            let serial = ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
            return .success(SpreadsheetFormat.canonicalNumberString(serial))
        }
    }

    // MARK: - Array Broadcasting and Operators

    /// One short formula over a whole sheet would otherwise need several gigabytes. Four full columns fit.
    static let maxArrayCells = 4 * CellAddress.maxRow

    /// Reject invalid arguments before the array budget can mark a saved result for preservation.
    func checkArrayDimensions(rows: Int, columns: Int) throws(ExcelError) {
        guard rows > 0, columns > 0 else { throw .value }
        guard rows <= CellAddress.maxRow, columns <= CellAddress.maxColumn,
              allowsArray(rows: rows, columns: columns) else { throw .num }
    }

    /// A cell keeps its saved value when its formula needs a larger array.
    func allowsArray(rows: Int, columns: Int) -> Bool {
        let (count, overflow) = rows.multipliedReportingOverflow(by: columns)
        if rows > 0, columns > 0, !overflow, count <= Self.maxArrayCells - retainedArrayCells {
            missingInput.spend(count)
            return true
        }
        missingInput.wasNeeded = true
        missingInput.arrayLimitFailures += 1
        return false
    }

    /// A row and a column can each fit the budget while their outer product does not.
    func broadcastDimensions(_ inputs: [[[ScalarValue]]]) -> (rows: Int, columns: Int)? {
        var rows = 1, columns = 1
        for matrix in inputs {
            guard let first = matrix.first, !first.isEmpty else { return nil }
            rows = max(rows, matrix.count)
            columns = max(columns, first.count)
        }
        guard (rows == 1 && columns == 1) || allowsArray(rows: rows, columns: columns) else { return nil }
        return (rows, columns)
    }

    mutating func liftUnary(_ input: FormulaValue, transform: (ScalarValue) -> ScalarValue) -> FormulaValue {
        let mat = valueToMatrix(input)
        guard let shape = broadcastDimensions([mat]) else { return .scalar(.error(.num)) }
        if shape.rows == 1 && shape.columns == 1 { return .scalar(transform(mat[0][0])) }
        return .array(mat.map { row in row.map(transform) })
    }

    mutating func liftBinary(
        _ lhs: FormulaValue,
        _ rhs: FormulaValue,
        combine: (ScalarValue, ScalarValue) -> ScalarValue
    ) -> FormulaValue {
        let a = valueToMatrix(lhs), b = valueToMatrix(rhs)
        guard let (outRows, outCols) = broadcastDimensions([a, b]) else { return .scalar(.error(.num)) }
        if outRows == 1 && outCols == 1 {
            return .scalar(combine(a[0][0], b[0][0]))
        }
        return .array((0..<outRows).map { r in
            (0..<outCols).map { c in
                if let av = Self.broadcastElem(a, r: r, c: c), let bv = Self.broadcastElem(b, r: r, c: c) {
                    return combine(av, bv)
                }
                return .error(.na)
            }
        })
    }

    static func broadcastElem<T>(_ m: [[T]], r: Int, c: Int) -> T? {
        let row = m.count == 1 ? 0 : r
        guard m.indices.contains(row) else { return nil }
        let column = m[row].count == 1 ? 0 : c
        return m[row].indices.contains(column) ? m[row][column] : nil
    }

    mutating func applyUnaryOperator(_ op: FormulaUnaryOperator, to operand: FormulaValue) -> FormulaValue {
        let uses1904 = workbook.uses1904DateSystem
        return liftUnary(operand) { scalar in
            if op == .plus, scalar != .blank { return scalar }
            switch Self.staticCoerceNumber(scalar, uses1904: uses1904) {
            case .success(let n):
                let res = (op == .minus) ? -n : n
                return res.isFinite ? .number(res) : .error(.num)
            case .failure(let err):
                return .error(err)
            }
        }
    }

    mutating func applyBinaryOperator(
        _ op: FormulaBinaryOperator, lhs left: BoundValue, expression: FormulaAST?,
        rhs right: FormulaAST, isFinal: Bool, context: EvaluationContext
    ) -> BoundValue {
        var lhs = left, rhs = evaluateProvisionally(right, context: context)
        if !op.joinsReferences {
            lhs = calculable(lhs, expression: expression, context: context)
            rhs = calculable(rhs, expression: right, context: context)
        }
        let result = provisionally { $0.combine(op, lhs: lhs.value, rhs: rhs.value, isFinal: isFinal) }
        guard lhs.isProvisional != rhs.isProvisional else {
            return BoundValue(value: result.value, isProvisional: lhs.isProvisional || result.isProvisional)
        }
        // An error in the operand that is known is the result, whatever Excel knows about the other.
        let known = lhs.isProvisional ? rhs.value : lhs.value
        if op.joinsReferences {
            if case .scalar(.error) = known { return BoundValue(value: known) }
            return BoundValue(value: result.value, isProvisional: true)
        }
        return withErrors(of: known, in: result.value)
    }

    /// An operand of a calculation with values. References to several sheets have none that this engine could take.
    private mutating func calculable(
        _ operand: BoundValue, expression: FormulaAST?, context: EvaluationContext
    ) -> BoundValue {
        var result = provisionally { $0.scalarOperand(operand.value, expression: expression, context: context) }
        if case .reference(let ref) = result.value, ref.areas.count == 1, ref.areas[0].is3D { result.isProvisional = true }
        if operand.isProvisional { result.isProvisional = true }
        return result
    }

    private mutating func withErrors(of known: FormulaValue, in result: FormulaValue) -> BoundValue {
        let before = missingInput.wasNeeded
        defer { missingInput.wasNeeded = before }
        let errors = valueToMatrix(known), values = valueToMatrix(result)
        guard errors.contains(where: { $0.contains { $0.error != nil } }) else {
            return BoundValue(value: result, isProvisional: true)
        }
        var isProvisional = false
        let rows = max(errors.count, values.count), columns = max(errors[0].count, values[0].count)
        let matrix = (0..<rows).map { r in
            (0..<columns).map { c -> ScalarValue in
                if let scalar = Self.broadcastElem(errors, r: r, c: c), scalar.error != nil { return scalar }
                isProvisional = true
                return Self.broadcastElem(values, r: r, c: c) ?? .error(.na)
            }
        }
        let value: FormulaValue = rows == 1 && columns == 1 ? .scalar(matrix[0][0]) : .array(matrix)
        return BoundValue(value: value, isProvisional: isProvisional)
    }

    private mutating func combine(
        _ op: FormulaBinaryOperator, lhs: FormulaValue, rhs: FormulaValue, isFinal: Bool
    ) -> FormulaValue {
        switch op {
        case .range: return applyRangeOperator(lhs: lhs, rhs: rhs)
        case .intersect: return applyIntersectOperator(lhs: lhs, rhs: rhs)
        case .union: return applyUnionOperator(lhs: lhs, rhs: rhs)
        case .add, .subtract, .multiply, .divide, .power:
            let uses1904 = workbook.uses1904DateSystem
            return liftBinary(lhs, rhs) { a, b in
                switch (Self.staticCoerceNumber(a, uses1904: uses1904), Self.staticCoerceNumber(b, uses1904: uses1904)) {
                case (.failure(let e), _): return .error(e)
                case (_, .failure(let e)): return .error(e)
                case (.success(let na), .success(let nb)):
                    let result: Double
                    switch op {
                    case .add: result = Self.sum(na, nb, isFinal: isFinal)
                    case .subtract: result = Self.sum(na, -nb, isFinal: isFinal)
                    case .multiply: result = na * nb
                    case .divide:
                        if nb == 0.0 { return .error(.div0) }
                        result = na / nb
                    case .power:
                        do throws(ExcelError) {
                            result = try SpecialMath.excelPower(na, nb)
                        } catch {
                            return .error(error)
                        }
                    default: result = 0.0
                    }
                    return result.isFinite ? .number(result) : .error(.num)
                }
            }
        case .concat:
            let uses1904 = workbook.uses1904DateSystem
            return liftBinary(lhs, rhs) { a, b in
                switch (Self.staticCoerceString(a, uses1904: uses1904), Self.staticCoerceString(b, uses1904: uses1904)) {
                case (.failure(let e), _): return .error(e)
                case (_, .failure(let e)): return .error(e)
                case (.success(let sa), .success(let sb)): return .limited(sa + sb)
                }
            }
        case .equal, .notEqual, .lessThan, .lessOrEqual, .greaterThan, .greaterOrEqual:
            let uses1904 = workbook.uses1904DateSystem
            return liftBinary(lhs, rhs) { a, b in Self.compareScalars(a, b, op: op, uses1904: uses1904) }
        }
    }

    /// Excel gives 0 for `1.1-1-0.1`, where binary fractions leave 8E-17, but only as the last step of a formula and in `SUM`.
    /// Measured in Excel 16.112: what is left must be less than 8 units in the last place of the first operand, or 2^-49 of
    /// its power of two. Near zero the units are larger than that, and sums are exact.
    static func sum(_ first: Double, _ second: Double, isFinal: Bool) -> Double {
        let result = first + second
        guard isFinal, first < 0 && second > 0 || first > 0 && second < 0 else { return result }
        return result.exponent < first.exponent - 49 ? 0 : result
    }

    /// The sum of `SUM`, which rounds its last addition like the last step of a formula.
    static func sum(_ numbers: [Double]) -> Double {
        sum(numbers.dropLast().reduce(0, +), numbers.last ?? 0, isFinal: true)
    }

    private func applyRangeOperator(lhs: FormulaValue, rhs: FormulaValue) -> FormulaValue {
        if case .scalar(.error(let e)) = lhs { return .scalar(.error(e)) }
        if case .scalar(.error(let e)) = rhs { return .scalar(.error(e)) }
        guard case .reference(let r1) = lhs, case .reference(let r2) = rhs,
              !r1.areas.isEmpty, !r2.areas.isEmpty else {
            return .scalar(.error(.value))
        }
        var minSheet = Int.max, maxSheet = Int.min
        var combinedRange = r1.areas[0].rawRange
        var fullCol = true, fullRow = true
        for area in r1.areas + r2.areas {
            minSheet = min(minSheet, min(area.startSheetIndex, area.endSheetIndex))
            maxSheet = max(maxSheet, max(area.startSheetIndex, area.endSheetIndex))
            combinedRange = combinedRange.boundingUnion(with: area.rawRange)
            fullCol = fullCol && area.isFullColumn
            fullRow = fullRow && area.isFullRow
        }
        return .reference(EvaluatedReference(area: ReferenceArea(
            startSheetIndex: minSheet, endSheetIndex: maxSheet, rawRange: combinedRange,
            isFullColumn: fullCol, isFullRow: fullRow
        )))
    }

    private func applyIntersectOperator(lhs: FormulaValue, rhs: FormulaValue) -> FormulaValue {
        if case .scalar(.error(let e)) = lhs { return .scalar(.error(e)) }
        if case .scalar(.error(let e)) = rhs { return .scalar(.error(e)) }
        guard case .reference(let r1) = lhs, case .reference(let r2) = rhs else { return .scalar(.error(.value)) }
        var intersections: [ReferenceArea] = []
        for a1 in r1.areas {
            for a2 in r2.areas {
                guard !a1.is3D && !a2.is3D else {
                    missingInput.wasNeeded = true
                    continue
                }
                guard a1.startSheetIndex == a2.startSheetIndex else { continue }
                if let overlap = a1.rawRange.intersection(with: a2.rawRange) {
                    intersections.append(ReferenceArea(
                        startSheetIndex: a1.startSheetIndex, endSheetIndex: a1.startSheetIndex,
                        rawRange: overlap, isFullColumn: a1.isFullColumn && a2.isFullColumn,
                        isFullRow: a1.isFullRow && a2.isFullRow
                    ))
                }
            }
        }
        guard !intersections.isEmpty else { return .scalar(.error(.null)) }
        return .reference(EvaluatedReference(areas: intersections))
    }

    private func applyUnionOperator(lhs: FormulaValue, rhs: FormulaValue) -> FormulaValue {
        if case .scalar(.error(let e)) = lhs { return .scalar(.error(e)) }
        if case .scalar(.error(let e)) = rhs { return .scalar(.error(e)) }
        guard case .reference(let r1) = lhs, case .reference(let r2) = rhs else { return .scalar(.error(.value)) }
        return .reference(EvaluatedReference(areas: r1.areas + r2.areas))
    }

    static func compareScalars(_ lhs: ScalarValue, _ rhs: ScalarValue, op: FormulaBinaryOperator, uses1904: Bool) -> ScalarValue {
        if case .error(let e) = lhs { return .error(e) }
        if case .error(let e) = rhs { return .error(e) }
        let ord = excelScalarOrdering(lhs, rhs, uses1904: uses1904)
        let result: Bool = switch op {
        case .equal: ord == .orderedSame
        case .notEqual: ord != .orderedSame
        case .lessThan: ord == .orderedAscending
        case .lessOrEqual: ord == .orderedAscending || ord == .orderedSame
        case .greaterThan: ord == .orderedDescending
        case .greaterOrEqual: ord == .orderedDescending || ord == .orderedSame
        default: false
        }
        return .boolean(result)
    }

    static func excelScalarOrdering(_ rawA: ScalarValue, _ rawB: ScalarValue, uses1904: Bool) -> ComparisonResult {
        if rawA == .blank && rawB == .blank { return .orderedSame }
        let a: ScalarValue, b: ScalarValue
        if rawA == .blank {
            switch rawB {
            case .number, .date: a = .number(0.0); b = rawB
            case .text: a = .text(""); b = rawB
            case .boolean: a = .boolean(false); b = rawB
            default: a = .number(0.0); b = rawB
            }
        } else if rawB == .blank {
            switch rawA {
            case .number, .date: a = rawA; b = .number(0.0)
            case .text: a = rawA; b = .text("")
            case .boolean: a = rawA; b = .boolean(false)
            default: a = rawA; b = .number(0.0)
            }
        } else {
            a = rawA; b = rawB
        }

        func rank(_ s: ScalarValue) -> Int {
            switch s {
            case .number, .date, .blank: return 1
            case .text: return 2
            case .boolean: return 3
            case .error: return 4
            }
        }
        let rA = rank(a), rB = rank(b)
        if rA != rB { return rA < rB ? .orderedAscending : .orderedDescending }

        switch (a, b) {
        case (.number(let na), .number(let nb)):
            return compareDoublesExcel(na, nb)
        case (.date(let da), .date(let db)):
            return compareDoublesExcel(
                ExcelDateConverter.dateToSerial(da, uses1904: uses1904),
                ExcelDateConverter.dateToSerial(db, uses1904: uses1904)
            )
        case (.number(let na), .date(let db)):
            return compareDoublesExcel(na, ExcelDateConverter.dateToSerial(db, uses1904: uses1904))
        case (.date(let da), .number(let nb)):
            return compareDoublesExcel(ExcelDateConverter.dateToSerial(da, uses1904: uses1904), nb)
        case (.text(let sa), .text(let sb)):
            return sa.lowercased().compare(sb.lowercased())
        case (.boolean(let ba), .boolean(let bb)):
            return ba == bb ? .orderedSame : ((!ba && bb) ? .orderedAscending : .orderedDescending)
        default:
            return .orderedSame
        }
    }

    static func compareDoublesExcel(_ a: Double, _ b: Double) -> ComparisonResult {
        if a == b { return .orderedSame }
        let magnitude = max(abs(a), abs(b))
        let delta = abs(a - b)
        if delta <= 2e-15 * magnitude || (delta <= 1e-14 * magnitude &&
            SpreadsheetFormat.canonical15DigitBits(a) == SpreadsheetFormat.canonical15DigitBits(b)) {
            return .orderedSame
        }
        return a < b ? .orderedAscending : .orderedDescending
    }
}
