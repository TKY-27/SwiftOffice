import Foundation
import SwiftOfficeCore

// MARK: - Evaluation Options, Tables, and Iterative Calculation

/// Allows formulas that refer to themselves, and says when to stop repeating them.
public struct IterativeCalculationOptions: Equatable, Codable, Sendable {
    /// At least 1.
    public var maxIterations: Int
    /// Stops when no result changes by more than this.
    public var maxChange: Double

    public init(maxIterations: Int = 100, maxChange: Double = 0.001) {
        self.maxIterations = max(1, maxIterations)
        self.maxChange = max(0.0, maxChange)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            maxIterations: min(32_767, try container.decode(Int.self, forKey: .maxIterations)),
            maxChange: try container.decode(Double.self, forKey: .maxChange)
        )
    }
}

/// An Excel table: a range with column names that formulas can use, as in `SUM(Sales[Amount])`.
public struct SpreadsheetTable: Equatable, Hashable, Codable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case name, sheetName, range, columnNames, hasHeaderRow, hasTotalsRow
    }

    /// Unique in the workbook. Renaming a table updates its structured references. Invalid characters become
    /// `_` on rename or save, and `validate()` warns.
    public var name: String
    /// Name of the worksheet that has the table. Formulas look there for its cells.
    public var sheetName: String
    /// All cells of the table, including the header and total rows.
    public var range: CellRange
    /// From left to right. In a workbook, editing a column name or its header cell updates both and rewrites
    /// structured references. A table without a header row keeps its first data row unchanged.
    public var columnNames: [String]
    public var hasHeaderRow: Bool
    /// Whether the last row of `range` holds totals.
    public var hasTotalsRow: Bool
    var sourceTableElement: SwiftOfficeCore.XMLElement?
    var sourcePath: String?
    var sanitizedFrom: String?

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
        lhs.name.isExactly(rhs.name)
            && lhs.sheetName.isExactly(rhs.sheetName)
            && lhs.range == rhs.range
            && lhs.columnNames.isExactly(rhs.columnNames)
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

/// Extra input for calculating formulas. The names and tables of the workbook are always known.
public struct FormulaEvaluationOptions: Sendable {
    package typealias TextFormatterHook = @Sendable (
        _ value: ScalarValue,
        _ formatCode: String,
        _ uses1904DateSystem: Bool
    ) -> String?

    /// More names, or other values for names of the workbook. The values are formulas.
    public var definedNames: [String: String]
    /// The same for single sheets: sheet name, then name.
    public var sheetDefinedNames: [String: [String: String]]
    /// More tables. They take precedence over tables of the workbook with the same name.
    public var tables: [SpreadsheetTable]
    /// Overrides the saved iteration settings. Without iteration, an imported plain or fixed array formula
    /// with a circular reference retains its last result or zero. Newly assigned formulas return `#CALC!`.
    public var iterativeCalculation: IterativeCalculationOptions?
    package var textFormatter: TextFormatterHook?
    /// The time for `NOW` and `TODAY`. Set it to get the same results every time.
    public var nowProvider: @Sendable () -> Date

    public init(
        definedNames: [String: String] = [:],
        sheetDefinedNames: [String: [String: String]] = [:],
        tables: [SpreadsheetTable] = [],
        iterativeCalculation: IterativeCalculationOptions? = nil,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.definedNames = definedNames
        self.sheetDefinedNames = sheetDefinedNames
        self.tables = tables
        self.iterativeCalculation = iterativeCalculation
        self.textFormatter = { scalar, formatCode, use1904 in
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

// MARK: - Runtime Evaluation Values and References

package enum ScalarValue: Equatable, Sendable {
    case blank
    case number(Double)
    case text(String)
    case boolean(Bool)
    case date(Date)
    case error(ExcelError)

    package init(_ cellValue: CellValue) {
        switch cellValue {
        case .blank: self = .blank
        case .text(let s): self = .text(s)
        case .number(let n): self = n.isFinite ? .number(n) : .error(.num)
        case .boolean(let b): self = .boolean(b)
        case .date(let d): self = .date(d)
        case .error(let code): self = .error(code)
        }
    }

    /// Excel gives `#VALUE!` for text that does not fit into a cell. The limit also keeps repeated joining bounded.
    static func limited(_ text: String) -> ScalarValue {
        text.utf16.count <= 32_767 ? .text(text) : .error(.value)
    }

    var error: ExcelError? { if case .error(let error) = self { error } else { nil } }

    package func toCellValue(treatBlankAsZero: Bool) -> CellValue {
        switch self {
        case .blank: return treatBlankAsZero ? .number(0.0) : .blank
        case .number(let n): return n.isFinite ? .number(n) : .error(.num)
        case .text(let s): return .text(s)
        case .boolean(let b): return .boolean(b)
        case .date(let d): return .date(d)
        case .error(let e): return .error(e)
        }
    }
}

package struct ReferenceArea: Equatable, Hashable, Sendable {
    package var startSheetIndex: Int
    package var endSheetIndex: Int
    package var rawRange: CellRange
    package var isFullColumn: Bool
    package var isFullRow: Bool

    package init(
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

    package var sheetRange: ClosedRange<Int> {
        min(startSheetIndex, endSheetIndex)...max(startSheetIndex, endSheetIndex)
    }

    package var is3D: Bool {
        startSheetIndex != endSheetIndex
    }
}

package struct EvaluatedReference: Equatable, Sendable {
    package var areas: [ReferenceArea]

    package init(areas: [ReferenceArea]) {
        self.areas = areas
    }

    package init(area: ReferenceArea) {
        self.areas = [area]
    }
}

/// The value of a name in `LET` or `LAMBDA`.
package struct BoundValue: Equatable, Sendable {
    package var value: FormulaValue
    /// See `MissingInput`. It only matters for formulas that use the name.
    var isProvisional = false
}

package struct LambdaClosure: Equatable, Sendable {
    package var parameters: [String]
    package var body: FormulaAST
    package var capturedSheetIndex: Int
    package var capturedBindings: [String: BoundValue]
    /// See `EvaluationContext.origin`.
    var capturedOrigin: CellAddress?

    package init(
        parameters: [String],
        body: FormulaAST,
        capturedSheetIndex: Int,
        capturedBindings: [String: BoundValue]
    ) {
        self.parameters = parameters
        self.body = body
        self.capturedSheetIndex = capturedSheetIndex
        self.capturedBindings = capturedBindings
    }
}

package indirect enum FormulaValue: Equatable, Sendable {
    case omitted
    case scalar(ScalarValue)
    case array([[ScalarValue]])
    case reference(EvaluatedReference)
    case lambda(LambdaClosure)
}

// MARK: - Workbook Formula API

extension Workbook {
    private func mergedFormulaOptions(_ base: FormulaEvaluationOptions) -> FormulaEvaluationOptions {
        var merged = base
        if merged.iterativeCalculation == nil { merged.iterativeCalculation = iteration }
        for (name, expr) in allNames where merged.definedNames[name] == nil {
            merged.definedNames[name] = expr
        }
        for sheet in sheets {
            for (name, expr) in sheet.allNames where merged.sheetDefinedNames[sheet.name]?[name] == nil {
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

    /// An engine for single formulas that takes the results of all cells as they are. `now` is what `NOW` gives.
    func engineForSavedResults(now: Date, workLimit: Int?) -> FormulaEvaluationEngine {
        let options = mergedFormulaOptions(FormulaEvaluationOptions { now })
        var engine = FormulaEvaluationEngine(workbook: self, options: options, prepareForFullRecalc: false, workLimit: workLimit)
        engine.usesSavedResults = true
        return engine
    }

    /// This workbook with results for the formulas that the file has none for, as openpyxl and other libraries write
    /// them. Saved results stay: the application that saved them may support more functions.
    ///
    /// Nobody asked for this calculation, so it ends after an amount of work that a file from a stranger could exceed on
    /// purpose. Results that are missing then stay missing.
    package func withMissingResults(workLimit: Int = 200_000_000) -> Workbook {
        func isMissing(_ cell: Cell) -> Bool {
            cell.value == .blank && FormulaEvaluationEngine.isNonEmptyFormula(cell.formula)
        }
        guard sheets.contains(where: { $0.cells.values.contains(where: isMissing) }) else { return self }
        let calculated = Self.recalculated(self, options: mergedFormulaOptions(.init()), workLimit: workLimit)
        var result = self
        for index in sheets.indices {
            for (address, cell) in calculated.sheets[index].cells where sheets[index].cells[address].map(isMissing) ?? true {
                result.sheets[index].cells[address] = cell
            }
        }
        return result
    }

    /// Calculates all formulas and writes the results into `Cell.value`.
    ///
    /// Never throws: a formula that cannot be calculated gets an error value such as `#NAME?`, and `formulaErrors()` lists
    /// them. Results that fill
    /// several cells spill below and to the right. Imported plain formulas return one value by implicit
    /// intersection. Imported fixed array formulas write only to their original range.
    public mutating func recalculate(options: FormulaEvaluationOptions = .init()) {
        let merged = mergedFormulaOptions(options)
        self = Self.recalculated(consume self, options: merged)
    }

    private static func recalculated(
        _ workbook: consuming Workbook, options: FormulaEvaluationOptions, workLimit: Int? = nil
    ) -> Workbook {
        let first = recalculated(
            workbook, options: options, stackLimit: FormulaEvaluationEngine.defaultStackLimit, workLimit: workLimit
        )
        #if !os(WASI)
        guard first.ranOutOfStack else { return first.workbook }
        return FormulaEvaluationEngine.onLargeStack {
            recalculated(
                first.workbook, options: options, stackLimit: FormulaEvaluationEngine.largeStackLimit, workLimit: workLimit
            ).workbook
        }
        #else
        return first.workbook
        #endif
    }

    private static func recalculated(
        _ workbook: consuming Workbook, options: FormulaEvaluationOptions, stackLimit: UInt, workLimit: Int?
    ) -> (workbook: Workbook, ranOutOfStack: Bool) {
        var engine = FormulaEvaluationEngine(workbook: workbook, options: options, prepareForFullRecalc: true, workLimit: workLimit)
        engine.stackLimit = stackLimit
        engine.recalculateAll()
        return (engine.workbook, engine.ranOutOfStack)
    }

    /// The result of one formula, with or without `=`, without changing the workbook.
    ///
    /// `sheetIndex` counts from 0. `address` is the cell in which the formula would stand, for functions such as
    /// `ROW()`. For a result of several cells this gives the first one. Errors are values, such as `.error(.name)`.
    public func evaluate(
        _ formula: String,
        onSheetAt sheetIndex: Int = 0,
        at address: CellAddress? = nil,
        options: FormulaEvaluationOptions = .init()
    ) -> CellValue {
        let topLeft = matrix(of: formula, onSheetAt: sheetIndex, at: address, options: options).first?.first ?? .blank
        return topLeft.toCellValue(treatBlankAsZero: true)
    }

    /// The same as `evaluate(_:onSheetAt:at:options:)` with all cells of the result, row by row.
    public func evaluateArray(
        _ formula: String,
        onSheetAt sheetIndex: Int = 0,
        at address: CellAddress? = nil,
        options: FormulaEvaluationOptions = .init()
    ) -> [[CellValue]] {
        matrix(of: formula, onSheetAt: sheetIndex, at: address, options: options).map { row in
            row.map { $0.toCellValue(treatBlankAsZero: true) }
        }
    }

    private func matrix(
        of formula: String, onSheetAt sheetIndex: Int, at address: CellAddress?, options: FormulaEvaluationOptions
    ) -> [[ScalarValue]] {
        let merged = mergedFormulaOptions(options)
        func calculated(stackLimit: UInt) -> (matrix: [[ScalarValue]], ranOutOfStack: Bool) {
            var engine = FormulaEvaluationEngine(workbook: self, options: merged, prepareForFullRecalc: false)
            engine.stackLimit = stackLimit
            let result = engine.evaluateAdHoc(formula: formula, sheetIndex: sheetIndex, address: address)
            return (engine.valueToMatrix(result), engine.ranOutOfStack)
        }
        let first = calculated(stackLimit: FormulaEvaluationEngine.defaultStackLimit)
        #if os(WASI)
        return first.matrix
        #else
        guard first.ranOutOfStack else { return first.matrix }
        return FormulaEvaluationEngine.onLargeStack {
            calculated(stackLimit: FormulaEvaluationEngine.largeStackLimit).matrix
        }
        #endif
    }
}

// MARK: - Dates and Serial Numbers

package enum ExcelDateConverter {
    package static func utcCalendar() -> Calendar {
        ExcelDateEngine.utcCalendar()
    }

    package static func dateToSerial(_ date: Date, uses1904: Bool) -> Double {
        ExcelDateEngine.dateToSerial(date, uses1904: uses1904)
    }

    package static func serialToDate(_ serial: Double, uses1904: Bool) -> Date? {
        ExcelDateEngine.serialToDate(serial, uses1904: uses1904)
    }

    package static func makeSerial(year: Int, month: Int, day: Int, uses1904: Bool) -> Result<Double, ExcelError> {
        ExcelDateEngine.makeSerial(year: year, month: month, day: day, uses1904: uses1904, numError: ExcelError.num)
    }

    package static func components(fromSerial serial: Double, uses1904: Bool) -> Result<ExcelDateEngine.DateTimeParts, ExcelError> {
        ExcelDateEngine.components(fromSerial: serial, uses1904: uses1904, numError: ExcelError.num)
    }

    package static func parseDateString(_ text: String, uses1904: Bool) -> Double? {
        ExcelDateEngine.parseDateString(text, uses1904: uses1904)
    }

    package static func parseTimeString(_ text: String) -> Double? {
        ExcelDateEngine.parseTimeString(text)
    }
}

// MARK: - Wildcards and Criteria

package enum ExcelMathHelpers {
    package static func roundHalfAwayFromZero(_ x: Double, digits: Int) -> Double {
        SpreadsheetFormat.roundDecimal(x, digits: digits, mode: .halfAwayFromZero)
    }

    package static func roundAwayFromZero(_ x: Double, digits: Int) -> Double {
        SpreadsheetFormat.roundDecimal(x, digits: digits, mode: .awayFromZero)
    }

    package static func roundTowardZero(_ x: Double, digits: Int) -> Double {
        SpreadsheetFormat.roundDecimal(x, digits: digits, mode: .towardZero)
    }
}

// MARK: - Core Engine Index Keys and Caches

struct CellCoordinate: Hashable, Sendable {
    let sheetIndex: Int
    let address: CellAddress
}

struct EvaluationContext: Sendable {
    let sheetIndex: Int
    let currentAddress: CellAddress?
    var localBindings: [String: BoundValue]
    var functions: [String: FunctionDomain] = [:]
    var usesImplicitIntersection = false
    /// The cell that relative references are written for, if it is not the current one: A1 in a defined name, and the
    /// first cell in a conditional format.
    var origin: CellAddress?
    var fixedArray: CellRange?

    // Relative coordinates are offsets from the origin, wrapping at the grid edges.
    func shiftedRow(_ row: Int, absolute: Bool) -> Int {
        guard !absolute, let origin, let currentAddress else { return row }
        return (currentAddress.row - origin.row + row - 1 + CellAddress.maxRow) % CellAddress.maxRow + 1
    }

    func shiftedColumn(_ column: Int, absolute: Bool) -> Int {
        guard !absolute, let origin, let currentAddress else { return column }
        return (currentAddress.column - origin.column + column - 1 + CellAddress.maxColumn) % CellAddress.maxColumn + 1
    }

    var arrayContext: Self {
        var copy = self
        copy.usesImplicitIntersection = false
        return copy
    }

    init(sheetIndex: Int, currentAddress: CellAddress?, localBindings: [String: BoundValue] = [:]) {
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
    var length: Int
    /// Where the slice starts in `scalars`. All rows below count from there.
    var offset = 0
    let scalars: [ScalarValue]
    let numericValues: [Double]
    let exactBuckets: [LookupKey: [Int]]
    let emptyOnlyRows: [Int]
    let emptyOrEmptyStringRows: [Int]
    let nonBlankAndNonEmptyStringCount: Int

    func scalar(at row: Int) -> ScalarValue { scalars[offset + row] }
    func number(at row: Int) -> Double { numericValues[offset + row] }

    /// Those of `rows`, which are in order, that belong to the slice.
    func rowsInSlice(_ rows: [Int]) -> [Int] {
        length < scalars.count ? slice(of: rows).map { $0 - offset } : rows
    }

    /// The same, but counted from the start of `scalars`.
    func slice(of rows: [Int]) -> ArraySlice<Int> {
        func firstIndex(from row: Int) -> Int {
            var (low, high) = (0, rows.count)
            while low < high {
                let middle = (low + high) / 2
                if rows[middle] < row { low = middle + 1 } else { high = middle }
            }
            return low
        }
        return rows[firstIndex(from: offset)..<firstIndex(from: offset + length)]
    }
}

struct ParsedExpression: Sendable {
    let ast: FormulaAST
    let functions: [String: FunctionDomain]
}

final class SharedFormulaASTCache: @unchecked Sendable {
    static let shared = SharedFormulaASTCache()
    private let lock = NSLock()
    private var cache: [ExactText: Result<ParsedExpression, ExcelError>] = [:]
    private let maxEntries = 16384
    private var keys: [ExactText] = []
    private var oldest = 0

    func parse(_ formula: String, using parser: FormulaParser) -> Result<ParsedExpression, ExcelError> {
        let key = ExactText(formula)
        lock.lock()
        if let hit = cache[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        let parsed: Result<ParsedExpression, ExcelError>
        do {
            parsed = .success(try parser.parseExpression(formula, forEngine: true))
        } catch let err as FormulaParseError {
            switch err {
            case .emptyFormula: parsed = .success(ParsedExpression(ast: .number(0.0), functions: [:]))
            case .invalidErrorLiteral(let s, _): parsed = .failure(ExcelError(code: s) ?? .name)
            default: parsed = .failure(.value)
            }
        } catch {
            parsed = .failure(.value)
        }

        lock.lock()
        // Another thread may have inserted the same key while we parsed outside the lock.
        if cache[key] == nil, formula.utf8.count <= 1024 {
            if keys.count == maxEntries {
                cache.removeValue(forKey: keys[oldest])
                keys[oldest] = key
                oldest = (oldest + 1) % maxEntries
            } else {
                keys.append(key)
            }
            cache[key] = parsed
        }
        lock.unlock()
        return parsed
    }
}

// MARK: - CriteriaMatcher

package struct CriteriaMatcher: Sendable {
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

    package init(criteria: ScalarValue, uses1904DateSystem: Bool = false) {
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

    package func matches(_ candidate: ScalarValue) -> Bool {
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
        case .text(let s) where op == .equal:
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
        if unescapedLower.isEmpty, op != .equal && op != .notEqual { return false }
        guard case .text(let candStr) = candidate else {
            if candidate == .blank && unescapedLower.isEmpty { return op == .equal }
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

    package static func containsUnescapedWildcard(_ pattern: String) -> Bool {
        let chars = Array(pattern)
        var i = 0
        while i < chars.count {
            if chars[i] == "~" && i + 1 < chars.count { i += 2; continue }
            if chars[i] == "*" || chars[i] == "?" { return true }
            i += 1
        }
        return false
    }

    package static func unescapeWildcards(_ pattern: String) -> String {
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

    package static func wildcardMatch(text: String, pattern: String) -> Bool {
        matchCompiledAtoms(text: text, atoms: compilePattern(pattern))
    }

    /// Non-exponential iterative substring wildcard search (1-based start index) for Excel `SEARCH`.
    /// Positions count code points, from 1.
    package static func wildcardSearchSubstring(
        findPattern: String,
        withinText: String,
        startOneBased: Int
    ) -> Int? {
        let textChars = withinText.unicodeScalars.map { scalar -> Character in
            let lower = scalar.properties.lowercaseMapping
            return lower.unicodeScalars.count == 1 ? Character(lower) : Character(scalar)
        }
        guard startOneBased >= 1 else { return nil }
        let startZero = startOneBased - 1
        if findPattern.isEmpty {
            return startZero <= textChars.count ? startOneBased : nil
        }
        guard startZero <= textChars.count else { return nil }
        let atoms = compilePattern(findPattern).flatMap { atom -> [PatternAtom] in
            guard case .literal(let character) = atom else { return [atom] }
            return character.unicodeScalars.map { .literal(Character($0)) }
        }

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
