import SwiftOfficeCore

/// Tells formulas that need a mark in the file to be calculated as dynamic arrays.
///
/// Without the mark, Excel takes a formula for one from before 2019, which only looks at the cell of a range that is in
/// its own row or column. The present result says nothing: `IF(C1=2,A1:A2*2,0)` may give one value now and two later.
struct DynamicFormulas {
    /// Names in lower case with their formulas.
    private let names: [String: String]
    /// The names of single sheets, by the name of the sheet in lower case.
    private let sheetNames: [String: [String: String]]
    private let tables: Set<String>
    private let sheet: String

    /// For formulas on `sheet`, which has names of its own.
    init(book: Workbook? = nil, sheet: String = "") {
        func lowercased(_ names: [String: String]) -> [String: String] {
            Dictionary(names.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        }
        let sheets = book?.sheets ?? []
        names = lowercased(book?.allNames ?? [:])
        sheetNames = Dictionary(
            sheets.map { ($0.name.lowercased(), lowercased($0.allNames)) }.filter { !$0.1.isEmpty }, uniquingKeysWith: { first, _ in first }
        )
        tables = Set(sheets.flatMap(\.tables).map { $0.name.lowercased() })
        self.sheet = sheet.lowercased()
    }

    func on(_ sheet: String) -> DynamicFormulas { DynamicFormulas(self, sheet: sheet.lowercased()) }

    private init(_ other: DynamicFormulas, sheet: String) {
        (names, sheetNames, tables, self.sheet) = (other.names, other.sheetNames, other.tables, sheet)
    }

    /// Whether `formula` can give something else as a dynamic array than with implicit intersection.
    func contains(_ formula: String) -> Bool {
        if ExcelNameNormalizer.containsDynamicArrayFunction(formula) { return true }
        // Most formulas have no range, and do not have to be parsed for this.
        let hasNames = !names.isEmpty || !sheetNames.isEmpty || !tables.isEmpty
        guard hasNames || formula.utf8.contains(where: { $0 == UInt8(ascii: ":") || $0 == UInt8(ascii: "[") })
            || ["OFFSET", "INDIRECT", "INDEX"].contains(where: formula.uppercased().contains) else { return false }
        guard let parsed = try? FormulaParser().parse(formula) else { return false }
        return differs(parsed, takesRange: false, openNames: [])
    }

    /// `takesRange`: the function around the expression wants a range, so that none of its cells is picked.
    private func differs(_ ast: FormulaAST, takesRange: Bool, openNames: Set<String>) -> Bool {
        func scalar(_ operand: FormulaAST) -> Bool { differs(operand, takesRange: false, openNames: openNames) }
        switch ast {
        case .omitted, .number, .string, .boolean, .error: return false
        case .cell(let sheet, _, _, _):
            if case .range = sheet { return !takesRange }
            return false
        case .columnRange, .rowRange: return !takesRange
        case .structuredReference(let reference): return !takesRange && !isOneCell(reference)
        case .arrayLiteral, .spillRange: return true
        case .implicitIntersection(let operand): return differs(operand, takesRange: true, openNames: openNames)
        case .unary(_, let operand), .percent(let operand), .finalSum(let operand): return scalar(operand)
        case .binary(let op, let left, let right):
            guard op.joinsReferences else { return scalar(left) || scalar(right) }
            if case .cell(_, let start, _, _) = left, case .cell(_, let end, _, _) = right, start == end { return false }
            return !takesRange
        case .chain(let first, let links):
            guard links.contains(where: { $0.op.joinsReferences }) else { return scalar(first) || links.contains { scalar($0.rhs) } }
            return !takesRange
        case .named(let qualifier, let name):
            let key = ExcelNameNormalizer.normalizeIdentifier(name).lowercased()
            var home = sheet
            if case .single(let other)? = qualifier { home = other.lowercased() }
            guard !takesRange, !openNames.contains(home + "!" + key) else { return false }
            guard let expression = sheetNames[home]?[key] ?? names[key] else { return tables.contains(key) }
            guard let parsed = try? FormulaParser().parse(expression) else { return false }
            return on(home).differs(parsed, takesRange: false, openNames: openNames.union([home + "!" + key]))
        case .invocation(_, let arguments): return arguments.contains(where: scalar)
        case .functionCall(let name, let arguments):
            return differs(ExcelNameNormalizer.normalizeFunctionName(name), arguments, takesRange: takesRange, openNames: openNames)
        }
    }

    private func differs(_ function: String, _ arguments: [FormulaAST], takesRange: Bool, openNames: Set<String>) -> Bool {
        // These calculate with whole arrays in files of any age.
        if FormulaEvaluationEngine.arrayArguments.contains(function) { return false }
        if !takesRange {
            if function == "OFFSET" || function == "INDIRECT" { return true }
            // A row or column number of 0 stands for the whole row or column.
            if function == "INDEX", arguments.count < 2 || !arguments.dropFirst().allSatisfy(Self.isPositive) { return true }
        }
        return arguments.enumerated().contains { index, argument in
            let wantsRange = Self.givesArgument(function, index) ? takesRange : Self.wantsRange(function, index)
            return differs(argument, takesRange: wantsRange, openNames: openNames)
        }
    }

    /// Whether the number is above 0 whatever the cells hold.
    private static func isPositive(_ ast: FormulaAST) -> Bool {
        switch ast {
        case .number(let value): value >= 1
        case .functionCall(let name, _): positiveFunctions.contains(ExcelNameNormalizer.normalizeFunctionName(name))
        case .binary(.add, let left, let right), .binary(.multiply, let left, let right): isPositive(left) && isPositive(right)
        case .chain(let first, let links): isPositive(first) && links.allSatisfy { [.add, .multiply].contains($0.op) && isPositive($0.rhs) }
        default: false
        }
    }

    private static let positiveFunctions: Set<String> = ["COLUMN", "COLUMNS", "MATCH", "ROW", "ROWS", "XMATCH"]

    /// Headers and totals of one column, and the row of the formula.
    private func isOneCell(_ reference: StructuredReference) -> Bool {
        guard let column = reference.startColumn, (reference.endColumn ?? column) == column else { return false }
        return reference.items.contains(.thisRow) || reference.items == [.headers] || reference.items == [.totals]
    }

    /// Whether the function gives this argument back as it is, as `IF` does with its second.
    private static func givesArgument(_ function: String, _ index: Int) -> Bool {
        switch function {
        case "IF", "CHOOSE": index > 0
        case "IFERROR", "IFNA": true
        case "IFS": index % 2 == 1
        case "SWITCH": index > 1
        default: false
        }
    }

    private static func wantsRange(_ function: String, _ index: Int) -> Bool {
        if allArguments.contains(function) { return true }
        if firstArgument.contains(function) { return index == 0 }
        if secondArgument.contains(function) { return index == 1 }
        return switch function {
        case "SUBTOTAL", "NPV": index > 0
        case "AGGREGATE", "TEXTJOIN": index > 1
        case "SUMIF", "AVERAGEIF": index != 1
        case "COUNTIFS": index % 2 == 0
        case "SUMIFS", "AVERAGEIFS", "MAXIFS", "MINIFS": index == 0 || index % 2 == 1
        case "LOOKUP", "FORECAST", "FORECAST.ETS", "FORECAST.ETS.CONFINT", "FORECAST.LINEAR", "XNPV": index == 1 || index == 2
        case "FORECAST.ETS.SEASONALITY", "FORECAST.ETS.STAT": index < 2
        case "GETPIVOTDATA": index == 1
        case "NETWORKDAYS", "WORKDAY": index == 2
        case "NETWORKDAYS.INTL", "WORKDAY.INTL", "SERIESSUM": index == 3
        case "XIRR", "PROB": index < 2
        default: function.first == "D" && databaseFunctions.contains(function) && index != 1
        }
    }

    private static let allArguments: Set<String> = [
        "AND", "AREAS", "AVEDEV", "AVERAGE", "AVERAGEA", "COLUMNS", "CONCAT", "COUNT", "COUNTA", "COUNTBLANK", "DEVSQ", "GCD",
        "GEOMEAN", "HARMEAN", "ISREF", "KURT", "LCM", "MAX", "MAXA", "MEDIAN", "MIN", "MINA", "MULTINOMIAL", "N", "OR", "PRODUCT",
        "ROWS", "SKEW", "SKEW.P", "STDEV", "STDEV.P", "STDEV.S", "STDEVA", "STDEVP", "STDEVPA", "SUM", "SUMSQ", "T", "VAR", "VAR.P",
        "VAR.S", "VARA", "VARP", "VARPA", "XOR"
    ]
    private static let firstArgument: Set<String> = [
        "COUNTIF", "INDEX", "IRR", "LARGE", "MIRR", "OFFSET", "PERCENTILE", "PERCENTILE.EXC", "PERCENTILE.INC", "PERCENTRANK",
        "PERCENTRANK.EXC", "PERCENTRANK.INC", "PHONETIC", "QUARTILE", "QUARTILE.EXC", "QUARTILE.INC", "SMALL", "TRIMMEAN", "Z.TEST",
        "ZTEST"
    ]
    private static let secondArgument: Set<String> = [
        "CELL", "FVSCHEDULE", "GETPIVOTDATA", "HLOOKUP", "MATCH", "RANK", "RANK.AVG", "RANK.EQ", "VLOOKUP", "XMATCH"
    ]
    private static let databaseFunctions: Set<String> = [
        "DAVERAGE", "DCOUNT", "DCOUNTA", "DGET", "DMAX", "DMIN", "DPRODUCT", "DSTDEV", "DSTDEVP", "DSUM", "DVAR", "DVARP"
    ]
}

extension Worksheet {
    /// The cells as they are written: a formula that can fill more cells is marked, also while it gives one value, and one
    /// whose results something else covers now fills only its own cell, as after a calculation.
    func withDynamicFormulas(_ cells: [CellAddress: Cell], formulas: DynamicFormulas) -> [CellAddress: Cell] {
        var result = cells
        var spills: [CellRange] = []
        for (address, cell) in cells {
            guard let formula = cell.formula, !cell.usesImplicitIntersection, cell.legacyArrayRange == nil else { continue }
            if let range = cell.spillTargetRange {
                if range.start == address, range.start != range.end { spills.append(range) }
            } else if formulas.contains(formula) {
                result[address]?.spillTargetRange = CellRange(uncheckedStart: address, end: address)
            }
        }
        guard !spills.isEmpty else { return result }
        spills.sort { $0.start < $1.start }
        // The index only knows where ranges end, so each comes in when the cells have reached it.
        var index = SpillIndex(), next = 0
        var blocked = Set<CellAddress>()
        var results: [CellAddress: [CellAddress]] = [:]
        for address in cells.keys.sorted() {
            while next < spills.count, spills[next].start <= address {
                index.insert(spills[next])
                next += 1
            }
            guard let cell = cells[address], cell.value != .blank || cell.formula != nil,
                  let anchor = index.anchor(at: address), anchor != address else { continue }
            if cell.isSpilledValue, !isEdited(address) { results[anchor, default: []].append(address) } else { blocked.insert(anchor) }
        }
        for anchor in blocked {
            result[anchor]?.spillTargetRange = CellRange(uncheckedStart: anchor, end: anchor)
            result[anchor]?.value = .error(.spill)
            for address in results[anchor] ?? [] {
                guard let cell = result[address] else { continue }
                result[address] = cell.style == CellStyle() && cell.hyperlink == nil ? nil : Cell().looking(like: cell)
            }
        }
        return result
    }
}
