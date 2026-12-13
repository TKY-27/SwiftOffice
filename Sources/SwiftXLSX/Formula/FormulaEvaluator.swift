import Foundation

// MARK: - Evaluation Options, Tables, and Iterative Calculation

public struct IterativeCalculationOptions: Equatable, Sendable {
    public var maxIterations: Int
    public var maxChange: Double

    public init(maxIterations: Int = 100, maxChange: Double = 0.001) {
        self.maxIterations = max(1, maxIterations)
        self.maxChange = max(0.0, maxChange)
    }
}

public struct SpreadsheetTable: Equatable, Hashable, Codable, Sendable {
    public var name: String
    public var sheetName: String
    public var range: CellRange
    public var columnNames: [String]
    public var hasHeaderRow: Bool
    public var hasTotalsRow: Bool

    public init(
        name: String,
        sheetName: String,
        range: CellRange,
        columnNames: [String],
        hasHeaderRow: Bool = true,
        hasTotalsRow: Bool = false
    ) {
        self.name = name
        self.sheetName = sheetName
        self.range = range.normalized
        self.columnNames = columnNames
        self.hasHeaderRow = hasHeaderRow
        self.hasTotalsRow = hasTotalsRow
    }
}

public struct FormulaEvaluationOptions: Sendable {
    public typealias TextFormatterHook = @Sendable (
        _ value: ScalarValue,
        _ formatCode: String,
        _ uses1904DateSystem: Bool
    ) -> String?

    public var definedNames: [String: String]
    public var sheetDefinedNames: [String: [String: String]]
    public var tables: [SpreadsheetTable]
    public var iterativeCalculation: IterativeCalculationOptions?
    public var textFormatter: TextFormatterHook?
    public var nowProvider: @Sendable () -> Date

    public init(
        definedNames: [String: String] = [:],
        sheetDefinedNames: [String: [String: String]] = [:],
        tables: [SpreadsheetTable] = [],
        iterativeCalculation: IterativeCalculationOptions? = nil,
        textFormatter: TextFormatterHook? = nil,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.definedNames = definedNames
        self.sheetDefinedNames = sheetDefinedNames
        self.tables = tables
        self.iterativeCalculation = iterativeCalculation
        self.textFormatter = textFormatter ?? { scalar, formatCode, use1904 in
            let sv: SpreadsheetValue
            switch scalar {
            case .blank: sv = .number(0)
            case .number(let n): sv = .number(n)
            case .text(let s): sv = .text(s)
            case .boolean(let b): sv = .boolean(b)
            case .date(let d): sv = .number(SpreadsheetFormat.serial(d, epoch1904: use1904))
            case .error(let e): sv = .error(e.rawValue)
            }
            return SpreadsheetFormat.formatValue(sv, formatCode: formatCode, epoch1904: use1904).text
        }
        self.nowProvider = nowProvider
    }
}

// MARK: - Runtime Evaluation Values & References

public enum ScalarValue: Equatable, Sendable {
    case blank
    case number(Double)
    case text(String)
    case boolean(Bool)
    case date(Date)
    case error(ExcelError)

    public init(_ cellValue: CellValue) {
        switch cellValue {
        case .blank: self = .blank
        case .text(let s): self = .text(s)
        case .number(let n): self = n.isFinite ? .number(n) : .error(.num)
        case .boolean(let b): self = .boolean(b)
        case .date(let d): self = .date(d)
        case .error(let code): self = .error(ExcelError(code: code) ?? .value)
        }
    }

    public func toCellValue(treatBlankAsZero: Bool) -> CellValue {
        switch self {
        case .blank: return treatBlankAsZero ? .number(0.0) : .blank
        case .number(let n): return n.isFinite ? .number(n) : .error(ExcelError.num.rawValue)
        case .text(let s): return .text(s)
        case .boolean(let b): return .boolean(b)
        case .date(let d): return .date(d)
        case .error(let e): return .error(e.rawValue)
        }
    }
}

public struct ReferenceArea: Equatable, Hashable, Sendable {
    public var startSheetIndex: Int
    public var endSheetIndex: Int
    public var rawRange: CellRange
    public var isFullColumn: Bool
    public var isFullRow: Bool

    public init(
        startSheetIndex: Int,
        endSheetIndex: Int,
        rawRange: CellRange,
        isFullColumn: Bool = false,
        isFullRow: Bool = false
    ) {
        self.startSheetIndex = startSheetIndex
        self.endSheetIndex = endSheetIndex
        self.rawRange = rawRange.normalized
        self.isFullColumn = isFullColumn
        self.isFullRow = isFullRow
    }

    public var sheetRange: ClosedRange<Int> {
        min(startSheetIndex, endSheetIndex)...max(startSheetIndex, endSheetIndex)
    }

    public var is3D: Bool {
        startSheetIndex != endSheetIndex
    }
}

public struct EvaluatedReference: Equatable, Sendable {
    public var areas: [ReferenceArea]

    public init(areas: [ReferenceArea]) {
        self.areas = areas
    }

    public init(area: ReferenceArea) {
        self.areas = [area]
    }
}

public struct LambdaClosure: Equatable, Sendable {
    public var parameters: [String]
    public var body: FormulaAST
    public var capturedSheetIndex: Int
    public var capturedBindings: [String: FormulaValue]

    public init(
        parameters: [String],
        body: FormulaAST,
        capturedSheetIndex: Int,
        capturedBindings: [String: FormulaValue]
    ) {
        self.parameters = parameters
        self.body = body
        self.capturedSheetIndex = capturedSheetIndex
        self.capturedBindings = capturedBindings
    }
}

public indirect enum FormulaValue: Equatable, Sendable {
    case omitted
    case scalar(ScalarValue)
    case array([[ScalarValue]])
    case reference(EvaluatedReference)
    case lambda(LambdaClosure)
}

// MARK: - Workbook Public Formula API

extension Workbook {
    private func mergedFormulaOptions(_ base: FormulaEvaluationOptions) -> FormulaEvaluationOptions {
        var merged = base
        for (name, expr) in definedNames where merged.definedNames[name] == nil {
            merged.definedNames[name] = expr
        }
        for sheet in sheets {
            for (name, expr) in sheet.definedNames where merged.sheetDefinedNames[sheet.name]?[name] == nil {
                merged.sheetDefinedNames[sheet.name, default: [:]][name] = expr
            }
            for table in sheet.tables where !merged.tables.contains(where: {
                $0.name.caseInsensitiveCompare(table.name) == .orderedSame
            }) {
                merged.tables.append(table)
            }
        }
        return merged
    }

    public mutating func recalculate(options: FormulaEvaluationOptions = .init()) {
        var engine = FormulaEvaluationEngine(workbook: self, options: mergedFormulaOptions(options), prepareForFullRecalc: true)
        engine.recalculateAll()
        self = engine.workbook
    }

    public func evaluate(
        formula: String,
        onSheet sheetIndex: Int = 0,
        at address: CellAddress? = nil,
        options: FormulaEvaluationOptions = .init()
    ) -> CellValue {
        var engine = FormulaEvaluationEngine(workbook: self, options: mergedFormulaOptions(options), prepareForFullRecalc: false)
        let result = engine.evaluateAdHoc(formula: formula, sheetIndex: sheetIndex, address: address)
        let matrix = engine.valueToMatrix(result)
        let topLeft = matrix.first?.first ?? .blank
        return topLeft.toCellValue(treatBlankAsZero: true)
    }

    public func evaluateArray(
        formula: String,
        onSheet sheetIndex: Int = 0,
        at address: CellAddress? = nil,
        options: FormulaEvaluationOptions = .init()
    ) -> [[CellValue]] {
        var engine = FormulaEvaluationEngine(workbook: self, options: mergedFormulaOptions(options), prepareForFullRecalc: false)
        let result = engine.evaluateAdHoc(formula: formula, sheetIndex: sheetIndex, address: address)
        let matrix = engine.valueToMatrix(result)
        return matrix.map { row in
            row.map { $0.toCellValue(treatBlankAsZero: true) }
        }
    }
}

// MARK: - Excel Date Serial Converter (Unified O(1) Civil Facade)

public enum ExcelDateConverter {
    public typealias DateTimeParts = ExcelDateEngine.DateTimeParts

    public static func utcCalendar() -> Calendar {
        ExcelDateEngine.utcCalendar()
    }

    public static func dateToSerial(_ date: Date, uses1904: Bool) -> Double {
        ExcelDateEngine.dateToSerial(date, uses1904: uses1904)
    }

    public static func serialToDate(_ serial: Double, uses1904: Bool) -> Date? {
        ExcelDateEngine.serialToDate(serial, uses1904: uses1904)
    }

    public static func makeSerial(year: Int, month: Int, day: Int, uses1904: Bool) -> Result<Double, ExcelError> {
        ExcelDateEngine.makeSerial(year: year, month: month, day: day, uses1904: uses1904, numError: ExcelError.num)
    }

    public static func components(fromSerial serial: Double, uses1904: Bool) -> Result<DateTimeParts, ExcelError> {
        ExcelDateEngine.components(fromSerial: serial, uses1904: uses1904, numError: ExcelError.num)
    }

    public static func parseDateString(_ text: String, uses1904: Bool) -> Double? {
        ExcelDateEngine.parseDateString(text, uses1904: uses1904)
    }

    public static func parseTimeString(_ text: String) -> Double? {
        ExcelDateEngine.parseTimeString(text)
    }
}

// MARK: - Shared Math & Pre-Compiled Wildcard Criteria Engine

public enum ExcelMathHelpers {
    public static func roundHalfAwayFromZero(_ x: Double, digits: Int) -> Double {
        SpreadsheetFormat.roundDecimal(x, digits: digits, mode: .halfAwayFromZero)
    }

    public static func roundAwayFromZero(_ x: Double, digits: Int) -> Double {
        SpreadsheetFormat.roundDecimal(x, digits: digits, mode: .awayFromZero)
    }

    public static func roundTowardZero(_ x: Double, digits: Int) -> Double {
        SpreadsheetFormat.roundDecimal(x, digits: digits, mode: .towardZero)
    }
}

public struct CriteriaMatcher: Sendable {
    package enum PatternAtom: Sendable {
        case star
        case anyOne
        case literal(Character)
    }

    private enum OperatorKind: Sendable {
        case equal, notEqual, lessThan, lessOrEqual, greaterThan, greaterOrEqual
    }

    private enum Target: Sendable {
        case emptyOnly
        case nonEmptyOnly
        case emptyOrEmptyString
        case number(Double)
        case boolean(Bool)
        case error(ExcelError)
        case text(unescapedLower: String, compiledAtoms: [PatternAtom]?)
    }

    private let op: OperatorKind
    private let target: Target
    private let uses1904: Bool

    package var canMatchBlank: Bool {
        matches(.blank)
    }

    public init(criteria: ScalarValue, uses1904DateSystem: Bool = false) {
        self.uses1904 = uses1904DateSystem
        switch criteria {
        case .blank:
            self.op = .equal
            self.target = .number(0.0)
        case .number(let n):
            self.op = .equal
            self.target = .number(n)
        case .date(let d):
            self.op = .equal
            self.target = .number(ExcelDateConverter.dateToSerial(d, uses1904: uses1904DateSystem))
        case .boolean(let b):
            self.op = .equal
            self.target = .boolean(b)
        case .error(let e):
            self.op = .equal
            self.target = .error(e)
        case .text(let raw):
            if raw.isEmpty {
                self.op = .equal
                self.target = .emptyOrEmptyString
                return
            }
            let ltrimmed = Self.trimLeadingSpaces(raw)
            let parsedOp: OperatorKind
            let rhsRaw: String
            let hadExplicitOperator: Bool

            if ltrimmed.hasPrefix(">=") {
                parsedOp = .greaterOrEqual; rhsRaw = String(ltrimmed.dropFirst(2)); hadExplicitOperator = true
            } else if ltrimmed.hasPrefix("<=") {
                parsedOp = .lessOrEqual; rhsRaw = String(ltrimmed.dropFirst(2)); hadExplicitOperator = true
            } else if ltrimmed.hasPrefix("<>") {
                parsedOp = .notEqual; rhsRaw = String(ltrimmed.dropFirst(2)); hadExplicitOperator = true
            } else if ltrimmed.hasPrefix(">") {
                parsedOp = .greaterThan; rhsRaw = String(ltrimmed.dropFirst(1)); hadExplicitOperator = true
            } else if ltrimmed.hasPrefix("<") {
                parsedOp = .lessThan; rhsRaw = String(ltrimmed.dropFirst(1)); hadExplicitOperator = true
            } else if ltrimmed.hasPrefix("=") {
                parsedOp = .equal; rhsRaw = String(ltrimmed.dropFirst(1)); hadExplicitOperator = true
            } else {
                parsedOp = .equal; rhsRaw = raw; hadExplicitOperator = false
            }

            self.op = parsedOp
            if hadExplicitOperator && rhsRaw.isEmpty {
                switch parsedOp {
                case .equal: self.target = .emptyOnly
                case .notEqual: self.target = .nonEmptyOnly
                default: self.target = .text(unescapedLower: "", compiledAtoms: nil)
                }
                return
            }

            let trimmedRHS = rhsRaw.trimmingCharacters(in: .whitespaces)
            let upperRHS = trimmedRHS.uppercased()
            if upperRHS == "TRUE" {
                self.target = .boolean(true)
            } else if upperRHS == "FALSE" {
                self.target = .boolean(false)
            } else if let err = ExcelError(code: trimmedRHS) {
                self.target = .error(err)
            } else if let num = Self.parseCriteriaNumber(trimmedRHS, uses1904: uses1904DateSystem) {
                self.target = .number(num)
            } else {
                let pat = hadExplicitOperator ? rhsRaw : raw
                let hasWC = Self.containsUnescapedWildcard(pat)
                self.target = .text(
                    unescapedLower: Self.unescapeWildcards(pat).lowercased(),
                    compiledAtoms: hasWC ? Self.compilePattern(pat) : nil
                )
            }
        }
    }

    public func matches(_ candidate: ScalarValue) -> Bool {
        switch target {
        case .emptyOnly:
            return candidate == .blank
        case .nonEmptyOnly:
            return candidate != .blank
        case .emptyOrEmptyString:
            switch candidate {
            case .blank: return true
            case .text(let s): return s.isEmpty
            default: return false
            }
        case .error(let targetErr):
            if case .error(let candErr) = candidate {
                return op == .notEqual ? (candErr != targetErr) : (candErr == targetErr)
            }
            return op == .notEqual
        case .boolean(let targetBool):
            if case .boolean(let candBool) = candidate {
                return compareBooleans(candBool, targetBool)
            }
            return op == .notEqual
        case .number(let targetNum):
            let candNumOpt: Double?
            switch candidate {
            case .number(let n): candNumOpt = n
            case .date(let d): candNumOpt = ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
            case .text(let s) where op == .equal || op == .notEqual:
                candNumOpt = Double(s.trimmingCharacters(in: .whitespaces))
            default: candNumOpt = nil
            }
            guard let candNum = candNumOpt else { return op == .notEqual }
            return compareNumbers(candNum, targetNum)
        case .text(let unescapedLower, let compiledAtoms):
            if let atoms = compiledAtoms, op == .equal || op == .notEqual {
                guard case .text(let candStr) = candidate else { return op == .notEqual }
                let matched = Self.matchCompiledAtoms(text: candStr, atoms: atoms)
                return op == .equal ? matched : !matched
            }
            guard case .text(let candStr) = candidate else {
                if candidate == .blank && unescapedLower.isEmpty {
                    return op == .equal || op == .lessOrEqual || op == .greaterOrEqual
                }
                return op == .notEqual
            }
            let cmp = candStr.lowercased().compare(unescapedLower)
            switch op {
            case .equal: return cmp == .orderedSame
            case .notEqual: return cmp != .orderedSame
            case .lessThan: return cmp == .orderedAscending
            case .lessOrEqual: return cmp == .orderedAscending || cmp == .orderedSame
            case .greaterThan: return cmp == .orderedDescending
            case .greaterOrEqual: return cmp == .orderedDescending || cmp == .orderedSame
            }
        }
    }

    private func compareNumbers(_ a: Double, _ b: Double) -> Bool {
        let eq = abs(a - b) <= 1e-14 * max(1.0, max(abs(a), abs(b)))
        switch op {
        case .equal: return eq
        case .notEqual: return !eq
        case .lessThan: return !eq && a < b
        case .lessOrEqual: return eq || a < b
        case .greaterThan: return !eq && a > b
        case .greaterOrEqual: return eq || a > b
        }
    }

    private func compareBooleans(_ a: Bool, _ b: Bool) -> Bool {
        let ai = a ? 1 : 0, bi = b ? 1 : 0
        switch op {
        case .equal: return ai == bi
        case .notEqual: return ai != bi
        case .lessThan: return ai < bi
        case .lessOrEqual: return ai <= bi
        case .greaterThan: return ai > bi
        case .greaterOrEqual: return ai >= bi
        }
    }

    private static func trimLeadingSpaces(_ s: String) -> String {
        var idx = s.startIndex
        while idx < s.endIndex && s[idx] == " " { idx = s.index(after: idx) }
        return String(s[idx...])
    }

    private static func parseCriteriaNumber(_ s: String, uses1904: Bool) -> Double? {
        guard !s.isEmpty else { return nil }
        if s.hasSuffix("%"), let pct = Double(s.dropLast().trimmingCharacters(in: .whitespaces)), pct.isFinite {
            return pct / 100.0
        }
        if let n = Double(s), n.isFinite { return n }
        if let dt = ExcelDateConverter.parseDateString(s, uses1904: uses1904) { return dt }
        return nil
    }

    public static func containsUnescapedWildcard(_ pattern: String) -> Bool {
        let chars = Array(pattern)
        var i = 0
        while i < chars.count {
            if chars[i] == "~" && i + 1 < chars.count { i += 2; continue }
            if chars[i] == "*" || chars[i] == "?" { return true }
            i += 1
        }
        return false
    }

    public static func unescapeWildcards(_ pattern: String) -> String {
        let chars = Array(pattern)
        var out = ""
        out.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            if chars[i] == "~" && i + 1 < chars.count {
                out.append(chars[i + 1])
                i += 2
            } else {
                out.append(chars[i])
                i += 1
            }
        }
        return out
    }

    package static func compilePattern(_ pattern: String) -> [PatternAtom] {
        let chars = Array(pattern.lowercased())
        var atoms: [PatternAtom] = []
        atoms.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            if chars[i] == "~" && i + 1 < chars.count {
                atoms.append(.literal(chars[i + 1]))
                i += 2
            } else if chars[i] == "*" {
                if atoms.last.map({ if case .star = $0 { return true } else { return false } }) != true {
                    atoms.append(.star)
                }
                i += 1
            } else if chars[i] == "?" {
                atoms.append(.anyOne)
                i += 1
            } else {
                atoms.append(.literal(chars[i]))
                i += 1
            }
        }
        return atoms
    }

    package static func matchCompiledAtoms(text: String, atoms: [PatternAtom]) -> Bool {
        let t = Array(text.lowercased())
        var ti = 0
        var pi = 0
        var starIdx: Int?
        var matchAfterStar = 0

        while ti < t.count {
            if pi < atoms.count {
                switch atoms[pi] {
                case .anyOne:
                    ti += 1; pi += 1; continue
                case .literal(let ch) where ch == t[ti]:
                    ti += 1; pi += 1; continue
                case .star:
                    starIdx = pi; matchAfterStar = ti; pi += 1; continue
                default:
                    break
                }
            }
            if let sIdx = starIdx {
                pi = sIdx + 1
                matchAfterStar += 1
                ti = matchAfterStar
            } else {
                return false
            }
        }
        while pi < atoms.count {
            if case .star = atoms[pi] { pi += 1 } else { break }
        }
        return pi == atoms.count
    }

    public static func wildcardMatch(text: String, pattern: String) -> Bool {
        matchCompiledAtoms(text: text, atoms: compilePattern(pattern))
    }

    /// Non-exponential iterative substring wildcard search (1-based start index) for Excel `SEARCH`.
    public static func wildcardSearchSubstring(
        findPattern: String,
        withinText: String,
        startOneBased: Int
    ) -> Int? {
        let textChars = Array(withinText.lowercased())
        guard startOneBased >= 1 else { return nil }
        let startZero = startOneBased - 1
        if findPattern.isEmpty {
            return startZero <= textChars.count ? startOneBased : nil
        }
        guard startZero <= textChars.count else { return nil }
        let atoms = compilePattern(findPattern)

        for candidateStart in startZero...textChars.count
            where matchesPrefixIterative(text: textChars, from: candidateStart, atoms: atoms) {
            return candidateStart + 1
        }
        return nil
    }

    private static func matchesPrefixIterative(
        text: [Character],
        from start: Int,
        atoms: [PatternAtom]
    ) -> Bool {
        var ti = start
        var pi = 0
        var starIdx: Int?
        var matchAfterStar = start

        while pi < atoms.count {
            switch atoms[pi] {
            case .star:
                if pi + 1 == atoms.count { return true }
                starIdx = pi
                matchAfterStar = ti
                pi += 1
            case .anyOne:
                if ti < text.count {
                    ti += 1; pi += 1
                } else if let sIdx = starIdx, matchAfterStar < text.count {
                    matchAfterStar += 1
                    ti = matchAfterStar
                    pi = sIdx + 1
                } else {
                    return false
                }
            case .literal(let ch):
                if ti < text.count && text[ti] == ch {
                    ti += 1; pi += 1
                } else if let sIdx = starIdx, matchAfterStar < text.count {
                    matchAfterStar += 1
                    ti = matchAfterStar
                    pi = sIdx + 1
                } else {
                    return false
                }
            }
        }
        return true
    }
}

// MARK: - Thread-Safe Shared Formula AST Cache

private final class SharedFormulaASTCache: @unchecked Sendable {
    static let shared = SharedFormulaASTCache()
    private let lock = NSLock()
    private var cache: [String: Result<FormulaAST, ExcelError>] = [:]
    private let maxEntries = 4096

    func parse(_ formula: String, using parser: FormulaParser) -> Result<FormulaAST, ExcelError> {
        lock.lock()
        if let hit = cache[formula] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        let parsed: Result<FormulaAST, ExcelError>
        do {
            parsed = .success(try parser.parse(formula))
        } catch let err as FormulaParseError {
            switch err {
            case .emptyFormula: parsed = .success(.number(0.0))
            case .invalidErrorLiteral(let s, _): parsed = .failure(ExcelError(code: s) ?? .name)
            default: parsed = .failure(.value)
            }
        } catch {
            parsed = .failure(.value)
        }

        lock.lock()
        if cache.count >= maxEntries { cache.removeAll(keepingCapacity: true) }
        cache[formula] = parsed
        lock.unlock()
        return parsed
    }
}

// MARK: - Core Evaluation Engine (3-Color DFS, Column Lookup Index, Iterative Convergence & Spilling)

struct CellCoordinate: Hashable, Sendable {
    let sheetIndex: Int
    let address: CellAddress
}

struct EvaluationContext: Sendable {
    let sheetIndex: Int
    let currentAddress: CellAddress?
    var localBindings: [String: FormulaValue]

    init(sheetIndex: Int, currentAddress: CellAddress?, localBindings: [String: FormulaValue] = [:]) {
        self.sheetIndex = sheetIndex
        self.currentAddress = currentAddress
        self.localBindings = localBindings
    }
}

struct SheetUsedDimensions: Sendable {
    var maxRow: Int
    var maxColumn: Int
}

struct VectorSliceKey: Hashable, Sendable {
    let sheetIndex: Int
    let startRow: Int
    let endRow: Int
    let startCol: Int
    let endCol: Int
}

enum LookupKey: Hashable, Sendable {
    case number(UInt64)
    case text(String)
    case boolean(Bool)

    init?(scalar: ScalarValue, uses1904: Bool) {
        switch scalar {
        case .number(let n) where n.isFinite:
            self = .number(SpreadsheetFormat.canonical15DigitBits(n))
        case .date(let d):
            let s = ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
            self = .number(SpreadsheetFormat.canonical15DigitBits(s))
        case .text(let s):
            self = .text(s.lowercased())
        case .boolean(let b):
            self = .boolean(b)
        default:
            return nil
        }
    }
}

struct ColumnLookupIndex: Sendable {
    let values: [ScalarValue]
    let firstExact: [LookupKey: Int]
    let lastExact: [LookupKey: Int]
}

struct FormulaEvaluationEngine {
    enum VisitState {
        case unvisited
        case visiting
        case visited
    }

    var workbook: Workbook
    let options: FormulaEvaluationOptions
    private let parser = FormulaParser()

    private var visitStates: [CellCoordinate: VisitState] = [:]
    private var activeCycleNodes: Set<CellCoordinate> = []
    private var activeNamedStack: Set<String> = []
    private var spillRanges: [CellCoordinate: CellRange] = [:]
    private var spilledTargets: Set<CellCoordinate> = []
    private var preExistingNonBlankStaticCells: Set<CellCoordinate> = []
    private var sheetDimensions: [Int: SheetUsedDimensions] = [:]
    private var formulaCoords: [CellCoordinate] = []
    private var sheetFormulaCoords: [Int: [CellCoordinate]] = [:]
    private var subtotalCells: Set<CellCoordinate> = []
    private var sheetIndexByLowerName: [String: Int] = [:]
    private var definedNamesByLower: [String: String] = [:]
    private var sheetDefinedNamesByLower: [Int: [String: String]] = [:]
    private var tablesByLowerName: [String: SpreadsheetTable] = [:]
    private var columnLookupCache: [VectorSliceKey: ColumnLookupIndex] = [:]
    private var isIterativePass: Bool = false
    private var didMultiCellSpillInPass: Bool = false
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
                    if cell.style == CellStyle() && cell.hyperlink == nil {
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

        for (name, expr) in options.definedNames {
            definedNamesByLower[name.lowercased()] = expr
        }
        for table in options.tables {
            let key = table.name.lowercased()
            if tablesByLowerName[key] == nil {
                tablesByLowerName[key] = table
            }
        }

        for (sIdx, sheet) in workbook.sheets.enumerated() {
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

            var maxR = 1
            var maxC = 1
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
                if hasF || (cell.value != .blank && !cell.isSpilledValue) {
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

            for table in options.tables where table.sheetName.caseInsensitiveCompare(sheet.name) == .orderedSame {
                let norm = table.range.normalized
                if norm.end.row > maxR { maxR = norm.end.row }
                if norm.end.column > maxC { maxC = norm.end.column }
            }
            sheetDimensions[sIdx] = SheetUsedDimensions(maxRow: maxR, maxColumn: maxC)
        }
    }

    private static func isNonEmptyFormula(_ f: String?) -> Bool {
        guard let f, !f.isEmpty else { return false }
        return f.utf8.contains { $0 != 32 && $0 != 9 && $0 != 10 && $0 != 13 }
    }

    private static func containsSubtotalOrAggregateKeyword(_ formula: String) -> Bool {
        let upper = formula.uppercased()
        return upper.contains("SUBTOTAL(") || upper.contains("AGGREGATE(")
    }

    func usedDimensions(forSheet sheetIndex: Int) -> SheetUsedDimensions {
        sheetDimensions[sheetIndex] ?? SheetUsedDimensions(maxRow: 1, maxColumn: 1)
    }

    func cellHasSubtotalOrAggregate(sheetIndex: Int, address: CellAddress) -> Bool {
        subtotalCells.contains(CellCoordinate(sheetIndex: sheetIndex, address: address))
    }

    /// Evaluates only formula cells on `sheetIndex` whose coordinates fall within `range` (`O(F_sheet)` instead of `O(R*C)`).
    mutating func ensureFormulasEvaluated(onSheet sheetIndex: Int, in range: CellRange) {
        guard !isIterativePass, let list = sheetFormulaCoords[sheetIndex], !list.isEmpty else { return }
        for coord in list where range.contains(coord.address) {
            _ = ensureCellEvaluated(coord)
        }
    }

    // MARK: - Column Lookup Index Cache (`O(1)` Exact + `O(log N)` Binary Search)

    mutating func cachedLookupIndex(for key: VectorSliceKey) -> ColumnLookupIndex {
        if let hit = columnLookupCache[key], !isIterativePass {
            return hit
        }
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
                    for (addr, cell) in sheetCells where addr.column == col && addr.row >= key.startRow && addr.row <= scanEndRow {
                        let idx = addr.row - key.startRow
                        let sv = ScalarValue(cell.value)
                        values[idx] = sv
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
        if !isIterativePass {
            columnLookupCache[key] = built
        }
        return built
    }

    private mutating func invalidateLookupCache(onSheet sheetIndex: Int, intersecting range: CellRange) {
        guard !columnLookupCache.isEmpty else { return }
        let keysToDrop = columnLookupCache.keys.filter { k in
            guard k.sheetIndex == sheetIndex else { return false }
            return k.startRow <= range.end.row && range.start.row <= k.endRow &&
                   k.startCol <= range.end.column && range.start.column <= k.endCol
        }
        for k in keysToDrop { columnLookupCache.removeValue(forKey: k) }
    }

    // MARK: - Full Workbook Recalculation

    mutating func recalculateAll() {
        if let iterOpts = options.iterativeCalculation {
            runIterativeRecalculation(iterativeOptions: iterOpts)
            return
        }

        // Up to 3 passes when multi-cell dynamic arrays spill so formulas evaluated before a downstream
        // spill producer (e.g. `A1: =SUM(C1:C10)` before `C1: =SEQUENCE(10)`) converge to exact values.
        let maxPasses = 3
        for pass in 0..<maxPasses {
            if pass > 0 {
                clearPreviousSpillArtifacts()
            }
            visitStates.removeAll(keepingCapacity: true)
            activeCycleNodes.removeAll(keepingCapacity: true)
            spillRanges.removeAll(keepingCapacity: true)
            spilledTargets.removeAll(keepingCapacity: true)
            columnLookupCache.removeAll(keepingCapacity: true)
            isIterativePass = false
            didMultiCellSpillInPass = false

            let snapshotBefore = pass > 0 ? captureFormulaValuesSnapshot() : [:]
            for coord in formulaCoords where visitStates[coord, default: .unvisited] == .unvisited {
                _ = evaluateFormulaCellDFS(coord)
            }
            if !didMultiCellSpillInPass { break }
            if pass > 0 && captureFormulaValuesSnapshot() == snapshotBefore { break }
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

            clearPreviousSpillArtifacts()
            spillRanges.removeAll(keepingCapacity: true)
            spilledTargets.removeAll(keepingCapacity: true)
            columnLookupCache.removeAll(keepingCapacity: true)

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

    // MARK: - 3-Color DFS Evaluation of a Formula Cell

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
        let matrix = valueToMatrix(result)
        let rows = matrix.count
        let cols = matrix.first?.count ?? 1

        if rows <= 1 && cols <= 1 {
            let scalar = matrix.first?.first ?? .blank
            let cellVal = scalar.toCellValue(treatBlankAsZero: true)
            let singleRange = CellRange(uncheckedStart: origin.address, end: origin.address)
            workbook.sheets[origin.sheetIndex].cells[origin.address]?.value = cellVal
            workbook.sheets[origin.sheetIndex].cells[origin.address]?.spillTargetRange = nil
            spillRanges[origin] = singleRange
            invalidateLookupCache(onSheet: origin.sheetIndex, intersecting: singleRange)
            return
        }

        let endRow = origin.address.row + rows - 1
        let endCol = origin.address.column + cols - 1
        if endRow > CellAddress.maxRow || endCol > CellAddress.maxColumn {
            workbook.sheets[origin.sheetIndex].cells[origin.address]?.value = .error(ExcelError.spill.rawValue)
            workbook.sheets[origin.sheetIndex].cells[origin.address]?.spillTargetRange = nil
            return
        }

        for rOffset in 0..<rows {
            for cOffset in 0..<cols {
                if rOffset == 0 && cOffset == 0 { continue }
                let targetAddr = CellAddress(uncheckedRow: origin.address.row + rOffset, column: origin.address.column + cOffset)
                let targetCoord = CellCoordinate(sheetIndex: origin.sheetIndex, address: targetAddr)
                if preExistingNonBlankStaticCells.contains(targetCoord) || spilledTargets.contains(targetCoord) {
                    workbook.sheets[origin.sheetIndex].cells[origin.address]?.value = .error(ExcelError.spill.rawValue)
                    workbook.sheets[origin.sheetIndex].cells[origin.address]?.spillTargetRange = nil
                    return
                }
                if let existing = workbook.sheets[origin.sheetIndex].cells[targetAddr] {
                    if Self.isNonEmptyFormula(existing.formula) || (existing.value != .blank && !existing.isSpilledValue) {
                        workbook.sheets[origin.sheetIndex].cells[origin.address]?.value = .error(ExcelError.spill.rawValue)
                        workbook.sheets[origin.sheetIndex].cells[origin.address]?.spillTargetRange = nil
                        return
                    }
                }
            }
        }

        didMultiCellSpillInPass = true
        let endAddr = CellAddress(uncheckedRow: endRow, column: endCol)
        let targetRange = CellRange(uncheckedStart: origin.address, end: endAddr)
        spillRanges[origin] = targetRange
        workbook.sheets[origin.sheetIndex].cells[origin.address]?.spillTargetRange = targetRange

        var maxR = sheetDimensions[origin.sheetIndex]?.maxRow ?? 1
        var maxC = sheetDimensions[origin.sheetIndex]?.maxColumn ?? 1
        if endRow > maxR { maxR = endRow }
        if endCol > maxC { maxC = endCol }
        sheetDimensions[origin.sheetIndex] = SheetUsedDimensions(maxRow: maxR, maxColumn: maxC)
        invalidateLookupCache(onSheet: origin.sheetIndex, intersecting: targetRange)

        for rOffset in 0..<rows {
            for cOffset in 0..<cols {
                let targetAddr = CellAddress(uncheckedRow: origin.address.row + rOffset, column: origin.address.column + cOffset)
                let cellVal = matrix[rOffset][cOffset].toCellValue(treatBlankAsZero: true)
                if rOffset == 0 && cOffset == 0 {
                    workbook.sheets[origin.sheetIndex].cells[targetAddr]?.value = cellVal
                } else {
                    let targetCoord = CellCoordinate(sheetIndex: origin.sheetIndex, address: targetAddr)
                    spilledTargets.insert(targetCoord)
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
        case .omitted:
            return .omitted
        case .number(let n):
            return .scalar(n.isFinite ? .number(n) : .error(.num))
        case .string(let s):
            return .scalar(.text(s))
        case .boolean(let b):
            return .scalar(.boolean(b))
        case .error(let e):
            return .scalar(.error(e))

        case .cell(let sheetQual, let address, _, _):
            guard let (sStart, sEnd) = resolveSheetQualifier(sheetQual, defaultSheet: context.sheetIndex) else {
                return .scalar(.error(.ref))
            }
            let area = ReferenceArea(
                startSheetIndex: sStart,
                endSheetIndex: sEnd,
                rawRange: CellRange(uncheckedStart: address, end: address)
            )
            return .reference(EvaluatedReference(area: area))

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

        case .arrayLiteral(let rowsAST):
            var matrix: [[ScalarValue]] = []
            matrix.reserveCapacity(rowsAST.count)
            for rowAST in rowsAST {
                var rowVals: [ScalarValue] = []
                rowVals.reserveCapacity(rowAST.count)
                for elemAST in rowAST {
                    let v = evaluateAST(elemAST, context: context)
                    rowVals.append(singleScalar(from: v, context: context))
                }
                matrix.append(rowVals)
            }
            return .array(matrix)

        case .spillRange(let inner):
            let evaluated = evaluateAST(inner, context: context)
            return resolveSpillOperator(on: evaluated)

        case .implicitIntersection(let inner):
            let evaluated = evaluateAST(inner, context: context)
            return applyImplicitIntersection(on: evaluated, context: context)

        case .unary(let op, let inner):
            let val = evaluateAST(inner, context: context)
            return applyUnaryOperator(op, to: val)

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
            let lhs = evaluateAST(lhsAST, context: context)
            let rhs = evaluateAST(rhsAST, context: context)
            return applyBinaryOperator(op, lhs: lhs, rhs: rhs)

        case .functionCall(let name, let args):
            return evaluateFunction(name: name, arguments: args, context: context)

        case .invocation(let calleeAST, let argASTs):
            let calleeVal = evaluateAST(calleeAST, context: context)
            if case .scalar(.error(let e)) = calleeVal { return .scalar(.error(e)) }
            guard case .lambda(let closure) = calleeVal else { return .scalar(.error(.value)) }
            let evaluatedArgs = argASTs.map { arg -> FormulaValue in
                arg == .omitted ? .omitted : evaluateAST(arg, context: context)
            }
            return invokeLambda(closure, arguments: evaluatedArgs, currentAddress: context.currentAddress)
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

    // MARK: - Sheet, Named Range, Structured Reference, Spill & Implicit Intersection

    func findSheetIndex(named name: String) -> Int? {
        sheetIndexByLowerName[name.lowercased()]
    }

    func resolveSheetQualifier(_ qualifier: SheetQualifier?, defaultSheet: Int) -> (Int, Int)? {
        guard let qualifier else {
            guard defaultSheet >= 0 && defaultSheet < workbook.sheets.count else { return nil }
            return (defaultSheet, defaultSheet)
        }
        switch qualifier {
        case .single(let name):
            if let exact = findSheetIndex(named: name) {
                return (exact, exact)
            }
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

    func lookupDefinedNameFormula(_ name: String, scopedSheetIndex: Int?) -> String? {
        let lower = name.lowercased()
        if let sIdx = scopedSheetIndex, let expr = sheetDefinedNamesByLower[sIdx]?[lower] {
            return expr
        }
        return definedNamesByLower[lower]
    }

    private mutating func resolveNamedIdentifier(
        sheetQual: SheetQualifier?,
        name: String,
        context: EvaluationContext
    ) -> FormulaValue {
        let upper = name.uppercased()
        if sheetQual == nil, let bound = context.localBindings[upper] {
            return bound
        }

        let targetSheetIndex: Int
        if let sheetQual {
            guard case .single(let sName) = sheetQual, let sIdx = findSheetIndex(named: sName) else {
                return .scalar(.error(.name))
            }
            targetSheetIndex = sIdx
        } else {
            targetSheetIndex = context.sheetIndex
        }

        let cycleKey = "\(targetSheetIndex)::\(upper)"
        if activeNamedStack.contains(cycleKey) {
            return .scalar(.error(.calc))
        }

        let lower = name.lowercased()
        var foundFormula = sheetDefinedNamesByLower[targetSheetIndex]?[lower]
        if foundFormula == nil, sheetQual == nil {
            foundFormula = definedNamesByLower[lower]
        }

        if let expr = foundFormula {
            activeNamedStack.insert(cycleKey)
            let namedCtx = EvaluationContext(sheetIndex: targetSheetIndex, currentAddress: context.currentAddress)
            let value = evaluateFormulaString(expr, context: namedCtx)
            activeNamedStack.remove(cycleKey)
            return value
        }

        if sheetQual == nil, tablesByLowerName[lower] != nil {
            return resolveStructuredReference(
                StructuredReference(tableName: name, items: [.data], startColumn: nil, endColumn: nil),
                context: context
            )
        }

        return .scalar(.error(.name))
    }

    private func resolveStructuredReference(
        _ sref: StructuredReference,
        context: EvaluationContext
    ) -> FormulaValue {
        let matchedTable: SpreadsheetTable?
        if let tName = sref.tableName {
            matchedTable = tablesByLowerName[tName.lowercased()]
        } else if let curAddr = context.currentAddress,
                  context.sheetIndex >= 0 && context.sheetIndex < workbook.sheets.count {
            let curSheetName = workbook.sheets[context.sheetIndex].name
            matchedTable = options.tables.first {
                $0.sheetName.caseInsensitiveCompare(curSheetName) == .orderedSame && $0.range.contains(curAddr)
            }
        } else {
            matchedTable = nil
        }

        guard let table = matchedTable,
              let tableSheetIdx = findSheetIndex(named: table.sheetName) else {
            return .scalar(.error(.ref))
        }

        let norm = table.range.normalized
        let headerRowCount = table.hasHeaderRow ? 1 : 0
        let totalsRowCount = table.hasTotalsRow ? 1 : 0
        let firstDataRow = norm.start.row + headerRowCount
        let lastDataRow = norm.end.row - totalsRowCount

        let colStart: Int
        let colEnd: Int
        if let startColName = sref.startColumn {
            guard let c1Offset = table.columnNames.firstIndex(where: { $0.caseInsensitiveCompare(startColName) == .orderedSame }) else {
                return .scalar(.error(.ref))
            }
            let endColName = sref.endColumn ?? startColName
            guard let c2Offset = table.columnNames.firstIndex(where: { $0.caseInsensitiveCompare(endColName) == .orderedSame }) else {
                return .scalar(.error(.ref))
            }
            colStart = norm.start.column + min(c1Offset, c2Offset)
            colEnd = norm.start.column + max(c1Offset, c2Offset)
        } else {
            colStart = norm.start.column
            colEnd = norm.end.column
        }

        let items = sref.items.isEmpty ? [.data] : sref.items
        if items.contains(.thisRow) {
            guard let curAddr = context.currentAddress,
                  curAddr.row >= firstDataRow && curAddr.row <= lastDataRow else {
                return .scalar(.error(.value))
            }
            let r = CellRange(
                uncheckedStart: CellAddress(uncheckedRow: curAddr.row, column: colStart),
                end: CellAddress(uncheckedRow: curAddr.row, column: colEnd)
            )
            return .reference(EvaluatedReference(area: ReferenceArea(
                startSheetIndex: tableSheetIdx, endSheetIndex: tableSheetIdx, rawRange: r
            )))
        }

        var rowMin = Int.max
        var rowMax = Int.min
        for spec in items {
            switch spec {
            case .all:
                rowMin = min(rowMin, norm.start.row); rowMax = max(rowMax, norm.end.row)
            case .data:
                guard firstDataRow <= lastDataRow else { return .scalar(.error(.ref)) }
                rowMin = min(rowMin, firstDataRow); rowMax = max(rowMax, lastDataRow)
            case .headers:
                guard table.hasHeaderRow else { return .scalar(.error(.ref)) }
                rowMin = min(rowMin, norm.start.row); rowMax = max(rowMax, norm.start.row)
            case .totals:
                guard table.hasTotalsRow else { return .scalar(.error(.ref)) }
                rowMin = min(rowMin, norm.end.row); rowMax = max(rowMax, norm.end.row)
            case .thisRow:
                break
            }
        }

        guard rowMin <= rowMax else { return .scalar(.error(.ref)) }
        let resolvedRange = CellRange(
            uncheckedStart: CellAddress(uncheckedRow: rowMin, column: colStart),
            end: CellAddress(uncheckedRow: rowMax, column: colEnd)
        )
        return .reference(EvaluatedReference(area: ReferenceArea(
            startSheetIndex: tableSheetIdx, endSheetIndex: tableSheetIdx, rawRange: resolvedRange
        )))
    }

    private mutating func resolveSpillOperator(on base: FormulaValue) -> FormulaValue {
        if case .scalar(.error(let err)) = base { return .scalar(.error(err)) }
        guard case .reference(let ref) = base,
              ref.areas.count == 1,
              let area = ref.areas.first,
              !area.is3D else {
            return .scalar(.error(.ref))
        }

        let originAddr = area.rawRange.start
        let coord = CellCoordinate(sheetIndex: area.startSheetIndex, address: originAddr)
        if !ensureCellEvaluated(coord) { return .scalar(.error(.calc)) }

        if let cellVal = workbook.sheets[area.startSheetIndex].cells[originAddr]?.value,
           case .error(let code) = cellVal,
           let err = ExcelError(code: code) {
            return .scalar(.error(err))
        }

        let spilled = spillRanges[coord]
            ?? workbook.sheets[area.startSheetIndex].cells[originAddr]?.spillTargetRange
            ?? CellRange(uncheckedStart: originAddr, end: originAddr)

        return .reference(EvaluatedReference(area: ReferenceArea(
            startSheetIndex: area.startSheetIndex,
            endSheetIndex: area.startSheetIndex,
            rawRange: spilled
        )))
    }

    /// Explicit `@` / `_xlfn.SINGLE` implicit intersection semantics (ECMA-376 / Excel 365).
    mutating func applyImplicitIntersection(on value: FormulaValue, context: EvaluationContext) -> FormulaValue {
        switch value {
        case .omitted:
            return .scalar(.blank)
        case .scalar(let s):
            return .scalar(s)
        case .array(let mat):
            return .scalar(mat.first?.first ?? .blank)
        case .lambda:
            return .scalar(.error(.calc))
        case .reference(let ref):
            guard ref.areas.count == 1, let area = ref.areas.first, !area.is3D else {
                return .scalar(.error(.value))
            }
            let norm = area.rawRange.normalized
            if norm.start == norm.end {
                return value
            }
            guard let cur = context.currentAddress else {
                return .scalar(.error(.value))
            }
            if norm.start.column == norm.end.column && cur.row >= norm.start.row && cur.row <= norm.end.row {
                let target = CellAddress(uncheckedRow: cur.row, column: norm.start.column)
                return .reference(EvaluatedReference(area: ReferenceArea(
                    startSheetIndex: area.startSheetIndex,
                    endSheetIndex: area.startSheetIndex,
                    rawRange: CellRange(uncheckedStart: target, end: target)
                )))
            }
            if norm.start.row == norm.end.row && cur.column >= norm.start.column && cur.column <= norm.end.column {
                let target = CellAddress(uncheckedRow: norm.start.row, column: cur.column)
                return .reference(EvaluatedReference(area: ReferenceArea(
                    startSheetIndex: area.startSheetIndex,
                    endSheetIndex: area.startSheetIndex,
                    rawRange: CellRange(uncheckedStart: target, end: target)
                )))
            }
            return .scalar(.error(.value))
        }
    }

    // MARK: - Reference Clamping & Cell Reading

    func effectiveRange(for area: ReferenceArea, onSheet sheetIndex: Int, clampToUsedBounds: Bool = false) -> CellRange {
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
        case .omitted:
            return [[.blank]]
        case .scalar(let s):
            return [[s]]
        case .array(let mat):
            return mat.isEmpty ? [[.blank]] : mat
        case .lambda:
            return [[.error(.calc)]]
        case .reference(let ref):
            guard ref.areas.count == 1, let area = ref.areas.first, !area.is3D else {
                return [[.error(.value)]]
            }
            let clamped = effectiveRange(for: area, onSheet: area.startSheetIndex)
            ensureFormulasEvaluated(onSheet: area.startSheetIndex, in: clamped)
            let rCount = clamped.rowCount
            let cCount = clamped.columnCount
            let sheetCells = workbook.sheets[area.startSheetIndex].cells

            if rCount * cCount > sheetCells.count * 2 {
                var matrix = Array(repeating: Array(repeating: ScalarValue.blank, count: cCount), count: rCount)
                for (addr, cell) in sheetCells where clamped.contains(addr) {
                    matrix[addr.row - clamped.start.row][addr.column - clamped.start.column] = ScalarValue(cell.value)
                }
                return matrix
            }

            var matrix: [[ScalarValue]] = []
            matrix.reserveCapacity(rCount)
            for r in clamped.start.row...clamped.end.row {
                var row: [ScalarValue] = []
                row.reserveCapacity(cCount)
                for c in clamped.start.column...clamped.end.column {
                    if let cell = sheetCells[CellAddress(uncheckedRow: r, column: c)] {
                        row.append(ScalarValue(cell.value))
                    } else {
                        row.append(.blank)
                    }
                }
                matrix.append(row)
            }
            return matrix
        }
    }

    mutating func singleScalar(from value: FormulaValue, context: EvaluationContext? = nil) -> ScalarValue {
        switch value {
        case .omitted:
            return .blank
        case .scalar(let s):
            return s
        case .array(let mat):
            return mat.first?.first ?? .blank
        case .lambda:
            return .error(.calc)
        case .reference(let ref):
            guard ref.areas.count == 1, let area = ref.areas.first, !area.is3D else {
                return .error(.value)
            }
            let norm = area.rawRange.normalized
            if norm.start == norm.end {
                return readSingleCell(sheetIndex: area.startSheetIndex, address: norm.start)
            }
            if let cur = context?.currentAddress, area.startSheetIndex == context?.sheetIndex {
                if norm.start.column == norm.end.column && cur.row >= norm.start.row && cur.row <= norm.end.row {
                    return readSingleCell(
                        sheetIndex: area.startSheetIndex,
                        address: CellAddress(uncheckedRow: cur.row, column: norm.start.column)
                    )
                }
                if norm.start.row == norm.end.row && cur.column >= norm.start.column && cur.column <= norm.end.column {
                    return readSingleCell(
                        sheetIndex: area.startSheetIndex,
                        address: CellAddress(uncheckedRow: norm.start.row, column: cur.column)
                    )
                }
                return .error(.value)
            }
            return readSingleCell(sheetIndex: area.startSheetIndex, address: norm.start)
        }
    }

    // MARK: - Type Coercion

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
        var s = trimmed
        var negative = false
        if s.hasPrefix("(") && s.hasSuffix(")") {
            negative = true
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        if s.hasPrefix("-") {
            negative.toggle()
            s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces)
        } else if s.hasPrefix("+") {
            s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        if s.hasPrefix("$") || s.hasPrefix("¥") || s.hasPrefix("€") || s.hasPrefix("£") {
            s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        if s.contains(",") {
            let parts = s.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count <= 2 else { return nil }
            let groups = parts[0].split(separator: ",", omittingEmptySubsequences: false)
            guard let first = groups.first, !first.isEmpty && first.count <= 3,
                  first.allSatisfy(\.isNumber) else { return nil }
            for g in groups.dropFirst() {
                guard g.count == 3 && g.allSatisfy(\.isNumber) else { return nil }
            }
            s = s.replacingOccurrences(of: ",", with: "")
        }
        guard let val = Double(s), val.isFinite else { return nil }
        return negative ? -val : val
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
            if trimmed.hasSuffix("%") {
                let sub = trimmed.dropLast().trimmingCharacters(in: .whitespaces)
                if let n = Double(sub), n.isFinite { return .success(n / 100.0) }
            }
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
        case .number(let n): return n.isFinite ? .success(SpreadsheetFormat.canonicalNumberString(n)) : .failure(.num)
        case .date(let d):
            let serial = ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
            return .success(SpreadsheetFormat.canonicalNumberString(serial))
        }
    }

    // MARK: - Operators & Array Broadcasting

    mutating func liftUnary(
        _ input: FormulaValue,
        transform: (ScalarValue) -> ScalarValue
    ) -> FormulaValue {
        let mat = valueToMatrix(input)
        if mat.count == 1 && mat[0].count == 1 {
            return .scalar(transform(mat[0][0]))
        }
        return .array(mat.map { row in row.map(transform) })
    }

    mutating func liftBinary(
        _ lhs: FormulaValue,
        _ rhs: FormulaValue,
        combine: (ScalarValue, ScalarValue) -> ScalarValue
    ) -> FormulaValue {
        let a = valueToMatrix(lhs)
        let b = valueToMatrix(rhs)
        let aRows = a.count, aCols = a[0].count
        let bRows = b.count, bCols = b[0].count

        if aRows == 1 && aCols == 1 && bRows == 1 && bCols == 1 {
            return .scalar(combine(a[0][0], b[0][0]))
        }

        let outRows = max(aRows, bRows)
        let outCols = max(aCols, bCols)
        var out: [[ScalarValue]] = []
        out.reserveCapacity(outRows)

        for r in 0..<outRows {
            var row: [ScalarValue] = []
            row.reserveCapacity(outCols)
            for c in 0..<outCols {
                let av = Self.broadcastElem(a, r: r, c: c)
                let bv = Self.broadcastElem(b, r: r, c: c)
                if let av, let bv {
                    row.append(combine(av, bv))
                } else {
                    row.append(.error(.na))
                }
            }
            out.append(row)
        }
        return .array(out)
    }

    static func broadcastElem<T>(_ m: [[T]], r: Int, c: Int) -> T? {
        let rows = m.count, cols = m[0].count
        if rows == 1 && cols == 1 { return m[0][0] }
        if rows == 1 && c < cols { return m[0][c] }
        if cols == 1 && r < rows { return m[r][0] }
        if r < rows && c < cols { return m[r][c] }
        return nil
    }

    private mutating func applyUnaryOperator(_ op: FormulaUnaryOperator, to operand: FormulaValue) -> FormulaValue {
        let uses1904 = workbook.uses1904DateSystem
        return liftUnary(operand) { scalar in
            switch Self.staticCoerceNumber(scalar, uses1904: uses1904) {
            case .success(let n):
                let res = (op == .minus) ? -n : n
                return res.isFinite ? .number(res) : .error(.num)
            case .failure(let err):
                return .error(err)
            }
        }
    }

    private mutating func applyBinaryOperator(
        _ op: FormulaBinaryOperator,
        lhs: FormulaValue,
        rhs: FormulaValue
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
                    case .add: result = na + nb
                    case .subtract: result = na - nb
                    case .multiply: result = na * nb
                    case .divide:
                        if nb == 0.0 { return .error(.div0) }
                        result = na / nb
                    case .power:
                        if na == 0.0 && nb == 0.0 { return .error(.num) }
                        if na == 0.0 && nb < 0.0 { return .error(.div0) }
                        if na < 0.0 && floor(nb) != nb { return .error(.num) }
                        result = pow(na, nb)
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
                case (.success(let sa), .success(let sb)): return .text(sa + sb)
                }
            }
        case .equal, .notEqual, .lessThan, .lessOrEqual, .greaterThan, .greaterOrEqual:
            let uses1904 = workbook.uses1904DateSystem
            return liftBinary(lhs, rhs) { a, b in
                Self.compareScalars(a, b, op: op, uses1904: uses1904)
            }
        }
    }

    private func applyRangeOperator(lhs: FormulaValue, rhs: FormulaValue) -> FormulaValue {
        if case .scalar(.error(let e)) = lhs { return .scalar(.error(e)) }
        if case .scalar(.error(let e)) = rhs { return .scalar(.error(e)) }
        guard case .reference(let r1) = lhs,
              case .reference(let r2) = rhs,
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
        guard case .reference(let r1) = lhs, case .reference(let r2) = rhs else {
            return .scalar(.error(.value))
        }
        var intersections: [ReferenceArea] = []
        for a1 in r1.areas {
            for a2 in r2.areas {
                guard !a1.is3D && !a2.is3D && a1.startSheetIndex == a2.startSheetIndex else { continue }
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
        guard case .reference(let r1) = lhs, case .reference(let r2) = rhs else {
            return .scalar(.error(.value))
        }
        return .reference(EvaluatedReference(areas: r1.areas + r2.areas))
    }

    static func compareScalars(
        _ lhs: ScalarValue,
        _ rhs: ScalarValue,
        op: FormulaBinaryOperator,
        uses1904: Bool
    ) -> ScalarValue {
        if case .error(let e) = lhs { return .error(e) }
        if case .error(let e) = rhs { return .error(e) }
        let ord = excelScalarOrdering(lhs, rhs, uses1904: uses1904)
        let result: Bool
        switch op {
        case .equal: result = (ord == .orderedSame)
        case .notEqual: result = (ord != .orderedSame)
        case .lessThan: result = (ord == .orderedAscending)
        case .lessOrEqual: result = (ord == .orderedAscending || ord == .orderedSame)
        case .greaterThan: result = (ord == .orderedDescending)
        case .greaterOrEqual: result = (ord == .orderedDescending || ord == .orderedSame)
        default: result = false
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
        if abs(a - b) <= 1e-14 * max(1.0, max(abs(a), abs(b))) {
            return .orderedSame
        }
        return a < b ? .orderedAscending : .orderedDescending
    }
}
