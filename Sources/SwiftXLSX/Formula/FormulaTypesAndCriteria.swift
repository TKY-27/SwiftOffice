import Foundation
import SwiftOfficeCore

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
    private enum CodingKeys: String, CodingKey {
        case name, sheetName, range, columnNames, hasHeaderRow, hasTotalsRow
    }

    public var name: String
    public var sheetName: String
    public var range: CellRange
    public var columnNames: [String]
    public var hasHeaderRow: Bool
    public var hasTotalsRow: Bool
    var sourceTableElement: SwiftOfficeCore.XMLElement?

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
        self.sourceTableElement = nil
    }

    public static func == (lhs: SpreadsheetTable, rhs: SpreadsheetTable) -> Bool {
        lhs.name == rhs.name
            && lhs.sheetName == rhs.sheetName
            && lhs.range == rhs.range
            && lhs.columnNames == rhs.columnNames
            && lhs.hasHeaderRow == rhs.hasHeaderRow
            && lhs.hasTotalsRow == rhs.hasTotalsRow
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(name)
        hasher.combine(sheetName)
        hasher.combine(range)
        hasher.combine(columnNames)
        hasher.combine(hasHeaderRow)
        hasher.combine(hasTotalsRow)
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
        var engine = FormulaEvaluationEngine(
            workbook: self,
            options: mergedFormulaOptions(options),
            prepareForFullRecalc: true
        )
        engine.recalculateAll()
        self = engine.workbook
    }

    public func evaluate(
        formula: String,
        onSheet sheetIndex: Int = 0,
        at address: CellAddress? = nil,
        options: FormulaEvaluationOptions = .init()
    ) -> CellValue {
        var engine = FormulaEvaluationEngine(
            workbook: self,
            options: mergedFormulaOptions(options),
            prepareForFullRecalc: false
        )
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
        var engine = FormulaEvaluationEngine(
            workbook: self,
            options: mergedFormulaOptions(options),
            prepareForFullRecalc: false
        )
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

// MARK: - Core Engine Index Keys & Caches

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

/// Vectorized 1D column/row slice index enabling `O(N)` construction and `O(K)` exact criteria queries
/// across 50,000+ row `SUMIF`/`SUMIFS`/`COUNTIF`/`COUNTIFS`/`AVERAGEIFS`/`MAXIFS`/`MINIFS` workloads.
struct ColumnCriteriaIndex: Sendable {
    let length: Int
    let scalars: [ScalarValue]
    let numericValues: [Double]
    let exactBuckets: [LookupKey: [Int]]
    let emptyOnlyRows: [Int]
    let emptyOrEmptyStringRows: [Int]
    let nonBlankAndNonEmptyStringCount: Int
}

final class SharedFormulaASTCache: @unchecked Sendable {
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

// MARK: - CriteriaMatcher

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
        case dateOrText(Double, unescapedLower: String)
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

    var exactLookupKeys: [LookupKey]? {
        guard op == .equal else { return nil }
        switch target {
        case .number(let n) where n.isFinite:
            return [.number(SpreadsheetFormat.canonical15DigitBits(n))]
        case .dateOrText(let n, let unescapedLower) where n.isFinite:
            return [
                .number(SpreadsheetFormat.canonical15DigitBits(n)),
                .text(unescapedLower)
            ]
        case .boolean(let b):
            return [.boolean(b)]
        case .text(let unescapedLower, nil) where !unescapedLower.isEmpty:
            return [.text(unescapedLower)]
        default:
            return nil
        }
    }

    var isEmptyOnlyCriterion: Bool {
        if case .emptyOnly = target { return true }
        return false
    }

    var isEmptyOrEmptyStringCriterion: Bool {
        if op == .equal, case .emptyOrEmptyString = target { return true }
        if op == .equal, case .text(let lower, nil) = target, lower.isEmpty { return true }
        return false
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
            let parsed = Self.parseTextCriterion(raw, uses1904: uses1904DateSystem)
            self.op = parsed.0
            self.target = parsed.1
        }
    }

    private static func parseTextCriterion(_ raw: String, uses1904: Bool) -> (OperatorKind, Target) {
        if raw.isEmpty {
            return (.equal, .emptyOrEmptyString)
        }
        let (parsedOp, rhsRaw, hadExplicitOperator) = splitOperatorPrefix(raw)
        if hadExplicitOperator && rhsRaw.isEmpty {
            switch parsedOp {
            case .equal: return (parsedOp, .emptyOnly)
            case .notEqual: return (parsedOp, .nonEmptyOnly)
            default: return (parsedOp, .text(unescapedLower: "", compiledAtoms: nil))
            }
        }

        let trimmedRHS = rhsRaw.trimmingCharacters(in: .whitespaces)
        let upperRHS = trimmedRHS.uppercased()
        if upperRHS == "TRUE" { return (parsedOp, .boolean(true)) }
        if upperRHS == "FALSE" { return (parsedOp, .boolean(false)) }
        if let err = ExcelError(code: trimmedRHS) { return (parsedOp, .error(err)) }
        if let num = parsePureCriteriaNumber(trimmedRHS) {
            return (parsedOp, .number(num))
        }
        let pat = hadExplicitOperator ? rhsRaw : raw
        let hasWC = containsUnescapedWildcard(pat)
        if !hasWC, let dt = ExcelDateConverter.parseDateString(trimmedRHS, uses1904: uses1904) {
            if !hadExplicitOperator {
                return (parsedOp, .dateOrText(dt, unescapedLower: unescapeWildcards(pat).lowercased()))
            }
            return (parsedOp, .number(dt))
        }
        let target = Target.text(
            unescapedLower: unescapeWildcards(pat).lowercased(),
            compiledAtoms: hasWC ? compilePattern(pat) : nil
        )
        return (parsedOp, target)
    }

    private static func splitOperatorPrefix(_ raw: String) -> (OperatorKind, String, Bool) {
        let ltrimmed = trimLeadingSpaces(raw)
        if ltrimmed.hasPrefix(">=") { return (.greaterOrEqual, String(ltrimmed.dropFirst(2)), true) }
        if ltrimmed.hasPrefix("<=") { return (.lessOrEqual, String(ltrimmed.dropFirst(2)), true) }
        if ltrimmed.hasPrefix("<>") { return (.notEqual, String(ltrimmed.dropFirst(2)), true) }
        if ltrimmed.hasPrefix(">") { return (.greaterThan, String(ltrimmed.dropFirst(1)), true) }
        if ltrimmed.hasPrefix("<") { return (.lessThan, String(ltrimmed.dropFirst(1)), true) }
        if ltrimmed.hasPrefix("=") { return (.equal, String(ltrimmed.dropFirst(1)), true) }
        return (.equal, raw, false)
    }

    public func matches(_ candidate: ScalarValue) -> Bool {
        switch target {
        case .emptyOnly:
            return candidate == .blank
        case .nonEmptyOnly:
            return candidate != .blank
        case .emptyOrEmptyString:
            if candidate == .blank { return true }
            if case .text(let s) = candidate { return s.isEmpty }
            return false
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
            return matchesNumberTarget(targetNum, candidate: candidate)
        case .dateOrText(let targetNum, let unescapedLower):
            if case .text(let s) = candidate, s.lowercased() == unescapedLower {
                return op == .equal
            }
            return matchesNumberTarget(targetNum, candidate: candidate)
        case .text(let unescapedLower, let compiledAtoms):
            return matchesTextTarget(unescapedLower: unescapedLower, compiledAtoms: compiledAtoms, candidate: candidate)
        }
    }

    private func matchesNumberTarget(_ targetNum: Double, candidate: ScalarValue) -> Bool {
        let candNumOpt: Double?
        switch candidate {
        case .number(let n):
            candNumOpt = n
        case .date(let d):
            candNumOpt = ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
        case .text(let s) where op == .equal || op == .notEqual:
            candNumOpt = Double(s.trimmingCharacters(in: .whitespaces))
        default:
            candNumOpt = nil
        }
        guard let candNum = candNumOpt else { return op == .notEqual }
        return compareNumbers(candNum, targetNum)
    }

    private func matchesTextTarget(
        unescapedLower: String,
        compiledAtoms: [PatternAtom]?,
        candidate: ScalarValue
    ) -> Bool {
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

    private func compareNumbers(_ a: Double, _ b: Double) -> Bool {
        let eq = (a == b) || (((a > 0 && b > 0) || (a < 0 && b < 0)) && abs(a - b) <= 1e-14 * max(abs(a), abs(b)))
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

    private static func parsePureCriteriaNumber(_ s: String) -> Double? {
        guard !s.isEmpty else { return nil }
        if s.hasSuffix("%"),
           let pct = Double(s.dropLast().trimmingCharacters(in: .whitespaces)),
           pct.isFinite {
            return pct / 100.0
        }
        if let n = Double(s), n.isFinite { return n }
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
                out.append(chars[i + 1]); i += 2
            } else {
                out.append(chars[i]); i += 1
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
                atoms.append(.literal(chars[i + 1])); i += 2
            } else if chars[i] == "*" {
                if atoms.last.map({ if case .star = $0 { return true } else { return false } }) != true {
                    atoms.append(.star)
                }
                i += 1
            } else if chars[i] == "?" {
                atoms.append(.anyOne); i += 1
            } else {
                atoms.append(.literal(chars[i])); i += 1
            }
        }
        return atoms
    }

    package static func matchCompiledAtoms(text: String, atoms: [PatternAtom]) -> Bool {
        let t = Array(text.lowercased())
        var ti = 0, pi = 0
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
                pi = sIdx + 1; matchAfterStar += 1; ti = matchAfterStar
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
        var ti = start, pi = 0
        var starIdx: Int?
        var matchAfterStar = start

        while pi < atoms.count {
            switch atoms[pi] {
            case .star:
                if pi + 1 == atoms.count { return true }
                starIdx = pi; matchAfterStar = ti; pi += 1
            case .anyOne:
                if ti < text.count {
                    ti += 1; pi += 1
                } else if let sIdx = starIdx, matchAfterStar < text.count {
                    matchAfterStar += 1; ti = matchAfterStar; pi = sIdx + 1
                } else {
                    return false
                }
            case .literal(let ch):
                if ti < text.count && text[ti] == ch {
                    ti += 1; pi += 1
                } else if let sIdx = starIdx, matchAfterStar < text.count {
                    matchAfterStar += 1; ti = matchAfterStar; pi = sIdx + 1
                } else {
                    return false
                }
            }
        }
        return true
    }
}
