import Foundation

// MARK: - Excel Error and Parse Error

/// An error value of Excel. The raw value is the text in the cell, such as `#N/A`.
///
/// Files of newer versions can contain others than those below, such as `#BUSY!`. They keep their text.
public struct ExcelError: RawRepresentable, Error, LocalizedError, Hashable, Sendable, Codable {
    public let rawValue: String

    /// `nil` when the text is not an error to Excel: `#`, then capital letters, digits, `/` or `_`, and at most one `!` or
    /// `?` at the end.
    public init?(rawValue: String) {
        guard rawValue.count <= 32, rawValue.range(of: "^#[A-Z0-9/_]+[!?]?$", options: .regularExpression) != nil,
              !rawValue.contains("\n") else { return nil }
        self.rawValue = rawValue
    }

    private init(known rawValue: String) { self.rawValue = rawValue }

    /// Two ranges in a formula have no cell in common.
    public static let null = ExcelError(known: "#NULL!")
    /// Division by zero.
    public static let div0 = ExcelError(known: "#DIV/0!")
    /// An argument has the wrong type, or the formula cannot be read.
    public static let value = ExcelError(known: "#VALUE!")
    /// A reference points to nothing.
    public static let ref = ExcelError(known: "#REF!")
    /// A name or function is unknown.
    public static let name = ExcelError(known: "#NAME?")
    /// A number is out of range or cannot be calculated.
    public static let num = ExcelError(known: "#NUM!")
    /// A value was not found.
    public static let na = ExcelError(known: "#N/A")
    /// External data is still loading.
    public static let gettingData = ExcelError(known: "#GETTING_DATA")
    /// Cells are in the way of a result that needs several cells.
    public static let spill = ExcelError(known: "#SPILL!")
    /// The result cannot be calculated. A circular reference gives it as well.
    public static let calc = ExcelError(known: "#CALC!")
    /// An online service cannot be reached.
    public static let connect = ExcelError(known: "#CONNECT!")
    /// The function is not allowed.
    public static let blocked = ExcelError(known: "#BLOCKED!")
    /// The value comes from a newer version of Excel.
    public static let unknown = ExcelError(known: "#UNKNOWN!")
    /// A field of a linked data type does not exist.
    public static let field = ExcelError(known: "#FIELD!")
    /// Python code in a cell failed.
    public static let python = ExcelError(known: "#PYTHON!")

    /// What a cell of a file may hold. Excel wants to repair a workbook with any other error, `#SPILL!` and `#CALC!`
    /// included, and stores those as `#VALUE!` as well.
    var savedValue: String {
        let known: [ExcelError] = [.null, .div0, .value, .ref, .name, .num, .na, .gettingData]
        return known.contains(self) ? rawValue : ExcelError.value.rawValue
    }

    public var errorDescription: String? {
        "Excel formula error: \(rawValue)"
    }

    /// All errors above, in the order of the numbers that `ERROR.TYPE` gives. That function knows no number for others.
    private static let numbers: [ExcelError: Int] = [
        .null: 1, .div0: 2, .value: 3, .ref: 4, .name: 5, .num: 6, .na: 7, .gettingData: 8, .spill: 9, .connect: 10,
        .blocked: 11, .unknown: 12, .field: 13, .calc: 14, .python: 17
    ]

    /// The known error for a text such as `#N/A`, ignoring case and spaces, or `nil`.
    package init?(code: String) {
        self.init(known: code.trimmingCharacters(in: .whitespaces).uppercased())
        guard Self.numbers[self] != nil else { return nil }
    }

    /// The error of a cell that a file marks as one. Text that does not look like an error reads as `#VALUE!`.
    package init(cellText: String) {
        let text = cellText.trimmingCharacters(in: .whitespaces)
        self = Self(code: text) ?? Self(rawValue: text) ?? .value
    }

    /// The number that the function `ERROR.TYPE` gives.
    package var errorTypeNumber: Int? { Self.numbers[self] }
}

package enum FormulaParseError: Error, Equatable, Sendable, LocalizedError {
    case emptyFormula
    case unexpectedCharacter(Character, position: Int)
    case unterminatedString(position: Int)
    case unterminatedSheetQuote(position: Int)
    case unterminatedStructuredReference(position: Int)
    case unterminatedArrayLiteral(position: Int)
    case invalidArrayLiteral(String)
    case invalidErrorLiteral(String, position: Int)
    case invalidNumberLiteral(String, position: Int)
    case invalidCellReference(String)
    case unexpectedToken(String)
    case expectedToken(String, got: String)
    case nestedTooDeeply

    package var errorDescription: String? {
        switch self {
        case .emptyFormula:
            return "Formula is empty."
        case .unexpectedCharacter(let ch, let pos):
            return "Unexpected character '\(ch)' at offset \(pos)."
        case .unterminatedString(let pos):
            return "Unterminated string literal starting at offset \(pos)."
        case .unterminatedSheetQuote(let pos):
            return "Unterminated quoted sheet reference starting at offset \(pos)."
        case .unterminatedStructuredReference(let pos):
            return "Unterminated structured reference starting at offset \(pos)."
        case .unterminatedArrayLiteral(let pos):
            return "Unterminated array literal starting at offset \(pos)."
        case .invalidArrayLiteral(let msg):
            return "Invalid array literal: \(msg)"
        case .invalidErrorLiteral(let lit, let pos):
            return "Invalid error literal '\(lit)' at offset \(pos)."
        case .invalidNumberLiteral(let lit, let pos):
            return "Invalid number literal '\(lit)' at offset \(pos)."
        case .invalidCellReference(let ref):
            return "Invalid cell reference '\(ref)'."
        case .unexpectedToken(let tok):
            return "Unexpected token '\(tok)'."
        case .expectedToken(let expected, let got):
            return "Expected '\(expected)', got '\(got)'."
        case .nestedTooDeeply:
            return "Formula is nested more than \(FormulaParser.maxNesting) levels deep."
        }
    }
}

// MARK: - AST Types

package enum SheetQualifier: Equatable, Hashable, Sendable {
    case single(String)
    case range(start: String, end: String)
}

package struct StructuredReference: Equatable, Hashable, Sendable {
    package enum ItemSpecifier: String, Equatable, Hashable, Sendable {
        case all = "#ALL"
        case data = "#DATA"
        case headers = "#HEADERS"
        case totals = "#TOTALS"
        case thisRow = "#THIS ROW"
    }

    package var tableName: String?
    package var items: [ItemSpecifier]
    package var startColumn: String?
    package var endColumn: String?

    package init(
        tableName: String? = nil,
        items: [ItemSpecifier] = [],
        startColumn: String? = nil,
        endColumn: String? = nil
    ) {
        self.tableName = tableName
        self.items = items
        self.startColumn = startColumn
        self.endColumn = endColumn
    }
}

package enum FormulaUnaryOperator: String, Equatable, Hashable, Sendable {
    case plus = "+"
    case minus = "-"
}

package enum FormulaBinaryOperator: String, Equatable, Hashable, Sendable {
    case range = ":"
    case intersect = " "
    case union = ","
    case power = "^"
    case multiply = "*"
    case divide = "/"
    case add = "+"
    case subtract = "-"
    case concat = "&"
    case equal = "="
    case notEqual = "<>"
    case lessThan = "<"
    case lessOrEqual = "<="
    case greaterThan = ">"
    case greaterOrEqual = ">="

    var joinsReferences: Bool { self == .range || self == .union || self == .intersect }
}

/// The blank edges that `A1.:A9`, `A1:.A9` and `A1.:.A9` leave out. The raw value is the function that a file has for it.
package enum TrimmedEdges: String, Equatable, Sendable {
    case leading = "_TRO_LEADING"
    case trailing = "_TRO_TRAILING"
    case all = "_TRO_ALL"

    /// What stands between the two cells.
    var symbol: String {
        switch self {
        case .leading: ".:"
        case .trailing: ":."
        case .all: ".:."
        }
    }
}

package struct FormulaChainLink: Equatable, Sendable {
    let op: FormulaBinaryOperator
    let rhs: FormulaAST
}

package indirect enum FormulaAST: Equatable, Sendable {
    case omitted
    case number(Double)
    case string(String)
    case boolean(Bool)
    case error(ExcelError)
    case cell(sheet: SheetQualifier?, address: CellAddress, isColumnAbsolute: Bool, isRowAbsolute: Bool)
    case columnRange(sheet: SheetQualifier?, startColumn: Int, startAbsolute: Bool, endColumn: Int, endAbsolute: Bool)
    case rowRange(sheet: SheetQualifier?, startRow: Int, startAbsolute: Bool, endRow: Int, endAbsolute: Bool)
    case named(sheet: SheetQualifier?, name: String)
    case structuredReference(StructuredReference)
    case arrayLiteral([[FormulaAST]])
    case spillRange(FormulaAST)
    case implicitIntersection(FormulaAST)
    case unary(FormulaUnaryOperator, FormulaAST)
    case percent(FormulaAST)
    case binary(FormulaBinaryOperator, FormulaAST, FormulaAST)
    /// A run such as `1+1+1+…`, applied from left to right. As nested `binary` nodes, some thousand terms would
    /// overflow the stack, even when the tree is only freed.
    case chain(FormulaAST, [FormulaChainLink])
    /// A `binary` or `chain` whose sum or difference is the last step of a formula or a `LAMBDA`. Excel rounds only this one
    /// to zero. The parser adds it for the engine and for writing files, never for `FormulaParser.parse(_:)`.
    case finalSum(FormulaAST)
    case functionCall(name: String, arguments: [FormulaAST])
    case invocation(callee: FormulaAST, arguments: [FormulaAST])
}

extension FormulaAST {
    var lambdaParameter: (name: String, optional: Bool)? {
        switch self {
        case .named(nil, let raw):
            let optional = raw.uppercased().hasPrefix("_XLOP.")
            return (ExcelNameNormalizer.normalizeIdentifier(optional ? String(raw.dropFirst(6)) : raw), optional)
        case .structuredReference(let ref) where ref.tableName == nil && ref.items.isEmpty && ref.startColumn == ref.endColumn:
            return ref.startColumn.map { ($0, true) }
        default: return nil
        }
    }
}

// MARK: - Prefix Normalization and OOXML `_xlfn.` / `_xlws.` / `_xlpm.` / `_xleta.` Qualification

package enum ExcelNameNormalizer {
    private static let prefixes: [String] = ["_XLFN.", "_XLWS.", "_XLPM.", "_XLETA."]

    private static let xlfnXlwsFunctions: Set<String> = ["FILTER", "SORT"]

    private static let etaCapableFunctions: Set<String> = [
        "ABS", "AND", "ARRAYTOTEXT", "AVERAGE", "AVERAGEA", "CLEAN", "CONCAT", "COS", "COUNT",
        "COUNTA", "EVEN", "EXP", "INT", "LEN", "LENB", "LN", "LOG10", "LOWER", "MAX", "MAXA",
        "MEDIAN", "MIN", "MINA", "MODE.SNGL", "N", "ODD", "OR", "PERCENTOF", "PRODUCT",
        "PROPER", "SIGN", "SIN", "SINGLE", "SQRT", "STDEV", "STDEV.P", "STDEV.S", "STDEVP",
        "SUM", "T", "TAN", "TEXTJOIN", "TRIM", "UPPER", "VAR", "VAR.P", "VAR.S", "VARP", "XOR"
    ]

    package static func isEtaCapableFunction(_ upperName: String) -> Bool {
        etaCapableFunctions.contains(upperName)
    }

    private static let dynamicArrayProducerFunctions: Set<String> = [
        "BYCOL", "BYROW", "CHOOSECOLS", "CHOOSEROWS", "DROP", "EXPAND", "FILTER", "FREQUENCY",
        "GROUPBY", "GROWTH", "HSTACK", "LINEST", "LOGEST", "MAKEARRAY", "MAP", "MINVERSE",
        "MMULT", "MODE.MULT", "MUNIT", "PIVOTBY", "RANDARRAY", "REGEXEXTRACT", "SCAN",
        "SEQUENCE", "SORT", "SORTBY", "TAKE", "TEXTSPLIT", "TOCOL", "TOROW", "TRANSPOSE",
        "TREND", "TRIMRANGE", "UNIQUE", "VSTACK", "WRAPCOLS", "WRAPROWS", "XLOOKUP"
    ]

    package static func containsDynamicArrayFunction(_ raw: String) -> Bool {
        let chars = Array(raw)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\"" || ch == "'" {
                let q = ch
                i += 1
                while i < chars.count {
                    if chars[i] == q {
                        if i + 1 < chars.count && chars[i + 1] == q { i += 2; continue }
                        i += 1; break
                    }
                    i += 1
                }
                continue
            }
            if ch == "#" && i > 0 {
                let prev = chars[i - 1]
                if prev.isNumber || prev == ")" || prev == "]" {
                    return true
                }
            }
            if ch == "{" {
                return true
            }
            if ch.isLetter || ch == "_" || ch == "\\" {
                let start = i
                while i < chars.count && (
                    chars[i].isLetter || chars[i].isNumber ||
                    chars[i] == "_" || chars[i] == "." || chars[i] == "\\"
                ) {
                    i += 1
                }
                let wordEnd = i
                while i < chars.count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
                if i < chars.count && chars[i] == "(" {
                    let norm = normalizeFunctionName(String(chars[start..<wordEnd]))
                    if dynamicArrayProducerFunctions.contains(norm) { return true }
                }
                continue
            }
            i += 1
        }
        return false
    }

    private static let xlfnFunctions: Set<String> = [
        "ACOT", "ACOTH", "AGGREGATE", "ARABIC", "ARRAYTOTEXT", "BASE", "BETA.DIST", "BETA.INV",
        "BINOM.DIST", "BINOM.DIST.RANGE", "BINOM.INV", "BITAND", "BITLSHIFT", "BITOR",
        "BITRSHIFT", "BITXOR", "BYCOL", "BYROW", "CEILING.MATH", "CEILING.PRECISE",
        "CHISQ.DIST", "CHISQ.DIST.RT", "CHISQ.INV", "CHISQ.INV.RT", "CHISQ.TEST", "CHOOSECOLS", "CHOOSEROWS",
        "COMBINA", "CONCAT", "CONFIDENCE.NORM", "CONFIDENCE.T", "COT", "COTH", "COVARIANCE.P",
        "COVARIANCE.S", "CSC", "CSCH", "DAYS", "DECIMAL", "DROP", "ENCODEURL", "ERF.PRECISE", "ERFC.PRECISE",
        "EXPAND", "EXPON.DIST", "F.DIST", "F.DIST.RT", "F.INV", "F.INV.RT", "F.TEST", "FIELDVALUE",
        "FILTERXML", "FLOOR.MATH",
        "FLOOR.PRECISE", "FORECAST.ETS", "FORECAST.ETS.CONFINT",
        "FORECAST.ETS.SEASONALITY", "FORECAST.ETS.STAT", "FORECAST.LINEAR", "FORMULATEXT", "GAMMA", "GAMMA.DIST", "GAMMA.INV",
        "GAMMALN.PRECISE", "GAUSS", "GROUPBY", "HSTACK", "HYPGEOM.DIST", "IFNA", "IFS",
        "IMCOSH", "IMCOT", "IMCSC", "IMCSCH", "IMSEC", "IMSECH", "IMSINH",
        "IMTAN", "ISFORMULA", "ISOMITTED", "ISOWEEKNUM", "LAMBDA", "LET", "LOGNORM.DIST",
        "LOGNORM.INV", "MAKEARRAY", "MAP", "MAXIFS", "MINIFS", "MODE.MULT", "MODE.SNGL",
        "MUNIT", "NEGBINOM.DIST", "NORM.DIST", "NORM.INV", "NORM.S.DIST", "NORM.S.INV",
        "NUMBERVALUE", "PDURATION", "PERCENTILE.EXC", "PERCENTILE.INC", "PERCENTOF",
        "PERCENTRANK.EXC", "PERCENTRANK.INC", "PERMUTATIONA", "PHI", "PIVOTBY", "POISSON.DIST",
        "QUARTILE.EXC", "QUARTILE.INC", "RANDARRAY", "RANK.AVG", "RANK.EQ", "REDUCE",
        "REGEXEXTRACT", "REGEXREPLACE", "REGEXTEST", "RRI", "SCAN", "SEC", "SECH", "SEQUENCE",
        "SHEET", "SHEETS", "SINGLE", "SKEW.P", "SORTBY", "STDEV.P", "STDEV.S", "SWITCH",
        "T.DIST", "T.DIST.2T", "T.DIST.RT", "T.INV", "T.INV.2T", "T.TEST", "TAKE", "TEXTAFTER",
        "TEXTBEFORE", "TEXTJOIN", "TEXTSPLIT", "TOCOL", "TOROW", "TRIMRANGE", "UNICHAR", "UNICODE",
        "UNIQUE", "VALUETOTEXT", "VAR.P", "VAR.S", "VSTACK", "WEBSERVICE", "WEIBULL.DIST", "WRAPCOLS",
        "WRAPROWS", "XLOOKUP", "XMATCH", "XOR", "Z.TEST",
        TrimmedEdges.leading.rawValue, TrimmedEdges.trailing.rawValue, TrimmedEdges.all.rawValue
    ]

    /// Strips OOXML `_xlfn.`, `_xlws.`, `_xlpm.`, and `_xleta.` namespace prefixes outside string literals.
    package static func stripXMLQualification(_ raw: String) -> String {
        guard raw.contains("_") else { return raw }
        let chars = Array(raw)
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\"" || ch == "'" {
                let quote = ch
                out.append(ch)
                i += 1
                while i < chars.count {
                    out.append(chars[i])
                    if chars[i] == quote {
                        if i + 1 < chars.count && chars[i + 1] == quote {
                            out.append(chars[i + 1])
                            i += 2
                            continue
                        }
                        i += 1
                        break
                    }
                    i += 1
                }
                continue
            }
            if ch == "[" {
                var depth = 0
                while i < chars.count {
                    let c = chars[i]
                    if c == "'" && i + 1 < chars.count {
                        out.append(c); out.append(chars[i + 1]); i += 2; continue
                    }
                    out.append(c)
                    if c == "[" { depth += 1 } else if c == "]" {
                        depth -= 1
                        if depth <= 0 { i += 1; break }
                    }
                    i += 1
                }
                continue
            }

            let prevIsIdent = i > 0 && (
                chars[i - 1].isLetter || chars[i - 1].isNumber ||
                chars[i - 1] == "_" || chars[i - 1] == "." || chars[i - 1] == "\\"
            )
            if ch == "_", !prevIsIdent {
                if let end = optionalParameter(chars, at: i, into: &out) {
                    i = end
                    continue
                }
                var strippedAny = false
                var scanning = true
                while scanning {
                    scanning = false
                    for prefix in prefixes where i + prefix.count < chars.count {
                        let slice = String(chars[i..<(i + prefix.count)]).uppercased()
                        if slice == prefix {
                            i += prefix.count
                            strippedAny = true
                            scanning = true
                            break
                        }
                    }
                }
                if strippedAny {
                    if let range = spillReference(chars, from: i) {
                        out.append(contentsOf: chars[range])
                        out.append("#")
                        i = range.upperBound + 1
                    } else if let (reference, end) = trimmedReference(chars, from: i) {
                        out.append(contentsOf: reference)
                        i = end
                    }
                    continue
                }
            }
            out.append(ch)
            i += 1
        }
        return String(out)
    }

    private static func optionalParameter(_ chars: [Character], at i: Int, into out: inout [Character]) -> Int? {
        let start = i + 6
        guard start < chars.count, String(chars[i..<start]).uppercased() == "_XLOP." else { return nil }
        var end = start
        while end < chars.count, chars[end].isLetter || chars[end].isNumber || chars[end] == "_" || chars[end] == "\\" {
            end += 1
        }
        guard end > start else { return nil }
        out.append(contentsOf: "[\(String(chars[start..<end]))]")
        return end
    }

    private static func spillReference(_ chars: [Character], from start: Int) -> Range<Int>? {
        let prefix = "ANCHORARRAY("
        let first = start + prefix.count
        guard first < chars.count, String(chars[start..<first]).uppercased() == prefix,
              let end = chars[first...].firstIndex(of: ")") else { return nil }
        let reference = chars[first..<end]
        let address = reference.lastIndex(of: "!").map { reference.index(after: $0) } ?? first
        return CellAddress.parseA1Cell(String(chars[address..<end])) == nil ? nil : first..<end
    }

    /// `_TRO_TRAILING(A1:A9)` as `A1:.A9`, with the position after it.
    private static func trimmedReference(_ chars: [Character], from start: Int) -> (text: String, end: Int)? {
        for edges in [TrimmedEdges.leading, .trailing, .all] {
            let first = start + edges.rawValue.count + 1
            guard first < chars.count, String(chars[start..<first]).uppercased() == edges.rawValue + "(",
                  let end = chars[first...].firstIndex(of: ")"), let colon = chars[first..<end].lastIndex(of: ":") else { continue }
            let text = String(chars[first..<colon]) + edges.symbol + String(chars[(colon + 1)..<end])
            guard case .functionCall(edges.rawValue, _)? = try? FormulaParser().parse(text) else { return nil }
            return (text, end + 1)
        }
        return nil
    }

    package static func normalizeFunctionName(_ raw: String) -> String {
        var result = raw.trimmingCharacters(in: .whitespaces).uppercased()
        var stripped = true
        while stripped {
            stripped = false
            for prefix in prefixes where result.hasPrefix(prefix) {
                result.removeFirst(prefix.count)
                stripped = true
            }
        }
        return result
    }

    package static func normalizeIdentifier(_ raw: String) -> String {
        var current = raw.trimmingCharacters(in: .whitespaces)
        var stripped = true
        while stripped {
            stripped = false
            let upper = current.uppercased()
            for prefix in prefixes where upper.hasPrefix(prefix) {
                let idx = current.index(current.startIndex, offsetBy: prefix.count)
                current = String(current[idx...])
                stripped = true
            }
        }
        return current
    }
}

extension ExcelNameNormalizer {
    /// Restores OOXML `_xlfn.`, `_xlws.`, `_xlpm.`, `_xleta.`, and `_xlfn.SINGLE(...)` prefixes for `<f>`
    /// while leaving legacy formulas (`B2*2`, `SUM(A1:A10)`) character-for-character identical.
    package static func qualifyFormulaForXML(_ raw: String) -> String {
        guard needsXMLQualification(raw) else { return raw }
        guard let ast = try? FormulaParser().parseExpression(raw, forEngine: true).ast else { return raw }
        return serializeFormulaForXML(ast, boundParams: [])
    }

    /// A whole formula or the body of a `LAMBDA`. Excel rounds `1.1-1-0.1` to 0, but not `(1.1-1-0.1)`. The parser marks the
    /// first kind, so a last sum without the mark had parentheses.
    private static func serializeFormulaForXML(_ ast: FormulaAST, boundParams: Set<String>) -> String {
        let text = serializeASTForXML(ast, boundParams: boundParams, parentBP: 0)
        let last: FormulaBinaryOperator? = switch ast {
        case .binary(let op, _, _): op
        case .chain(_, let links): links.last?.op
        default: nil
        }
        return last == .add || last == .subtract ? "(\(text))" : text
    }

    private static func needsXMLQualification(_ raw: String) -> Bool {
        if raw.contains("':'") { return true }
        let chars = Array(raw)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\"" {
                i += 1
                while i < chars.count {
                    if chars[i] == "\"" {
                        if i + 1 < chars.count && chars[i + 1] == "\"" { i += 2; continue }
                        i += 1; break
                    }
                    i += 1
                }
                continue
            }
            if ch == "'" {
                i += 1
                while i < chars.count {
                    if chars[i] == "'" {
                        if i + 1 < chars.count && chars[i + 1] == "'" { i += 2; continue }
                        i += 1; break
                    }
                    i += 1
                }
                continue
            }
            if ch == "[" {
                if chars[(i + 1)...].first(where: { $0 != " " }) == "@" { return true }
                var depth = 0
                while i < chars.count {
                    if chars[i] == "'" && i + 1 < chars.count { i += 2; continue }
                    if chars[i] == "[" { depth += 1 } else if chars[i] == "]" {
                        depth -= 1
                        if depth <= 0 { i += 1; break }
                    }
                    i += 1
                }
                continue
            }
            if ch == "@" || (ch == "#" && i > 0 && chars[i - 1].isNumber) { return true }
            if ch == ":", i > 0, i + 1 < chars.count, chars[i - 1] == "." || chars[i + 1] == "." { return true }
            if ch.isLetter || ch == "_" || ch == "\\" {
                let start = i
                while i < chars.count && (
                    chars[i].isLetter || chars[i].isNumber ||
                    chars[i] == "_" || chars[i] == "." || chars[i] == "\\"
                ) {
                    i += 1
                }
                let token = String(chars[start..<i]).uppercased()
                while i < chars.count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
                if i < chars.count && chars[i] == "(" {
                    if !token.hasPrefix("_XLFN.") &&
                       (xlfnXlwsFunctions.contains(token) || xlfnFunctions.contains(token)) {
                        return true
                    }
                } else if token.hasPrefix("_XLETA.") && !token.hasPrefix("_XLFN._XLETA.") {
                    return true
                }
                continue
            }
            i += 1
        }
        return false
    }

    private static func sheetNeedsQuotes(_ name: String) -> Bool {
        name.isEmpty ||
            name.contains(where: { !$0.isLetter && !$0.isNumber && $0 != "_" && $0 != "." }) ||
            (name.first?.isNumber == true) ||
            CellAddress.parseA1Cell(name) != nil
    }

    static func formatSheetPrefix(_ qual: SheetQualifier) -> String {
        switch qual {
        case .single(let s):
            if sheetNeedsQuotes(s) {
                return "'" + s.replacingOccurrences(of: "'", with: "''") + "'!"
            }
            return s + "!"
        case .range(let a, let b):
            if sheetNeedsQuotes(a) || sheetNeedsQuotes(b) {
                let escA = a.replacingOccurrences(of: "'", with: "''")
                let escB = b.replacingOccurrences(of: "'", with: "''")
                return "'\(escA):\(escB)'!"
            }
            return "\(a):\(b)!"
        }
    }

    /// `Table[@Column]` is only how Excel shows `Table[[#This Row],[Column]]`; it refuses files with the short form.
    private static func formatStructuredRef(_ sref: StructuredReference) -> String {
        let prefix = sref.tableName ?? ""
        var sref = sref
        sref.startColumn = sref.startColumn.map(StructuredReference.escapeColumn)
        sref.endColumn = sref.endColumn.map(StructuredReference.escapeColumn)
        if sref.items.isEmpty, let c1 = sref.startColumn {
            if let c2 = sref.endColumn, c2 != c1 {
                return "\(prefix)[[\(c1)]:[\(c2)]]"
            }
            return "\(prefix)[\(c1)]"
        }
        var parts: [String] = sref.items.map {
            "[\($0.rawValue.capitalized)]".replacingOccurrences(of: "#This row", with: "#This Row")
        }
        if let c1 = sref.startColumn {
            if let c2 = sref.endColumn, c2 != c1 {
                parts.append("[\(c1)]:[\(c2)]")
            } else {
                parts.append("[\(c1)]")
            }
        }
        if parts.count == 1 && sref.startColumn == nil {
            return "\(prefix)\(parts[0])"
        }
        return "\(prefix)[\(parts.joined(separator: ","))]"
    }

    private static func binaryBindingPower(_ op: FormulaBinaryOperator) -> Int {
        switch op {
        case .range: return 90
        case .intersect: return 80
        case .union: return 70
        case .power: return 50
        case .multiply, .divide: return 40
        case .add, .subtract: return 30
        case .concat: return 20
        default: return 10
        }
    }

    private static func serializeBinaryForXML(
        op: FormulaBinaryOperator,
        lhs: FormulaAST,
        rhs: FormulaAST,
        boundParams: Set<String>,
        parentBP: Int
    ) -> String {
        let bp = binaryBindingPower(op)
        let lStr = serializeASTForXML(lhs, boundParams: boundParams, parentBP: bp)
        let rStr = (op == .range)
            ? serializeRangeRHS(lhs: lhs, rhs: rhs, boundParams: boundParams, bp: bp + 1)
            : serializeASTForXML(rhs, boundParams: boundParams, parentBP: bp + 1)
        let combined = "\(lStr)\(op.rawValue)\(rStr)"
        return (op == .union || parentBP > bp) ? "(\(combined))" : combined
    }

    private static func serializeReferenceForXML(
        _ ast: FormulaAST,
        boundParams: Set<String>
    ) -> String {
        switch ast {
        case .cell(let sheet, let addr, let colAbs, let rowAbs):
            let sp = sheet.map(formatSheetPrefix) ?? ""
            return sp + addr.formattedA1(isColumnAbsolute: colAbs, isRowAbsolute: rowAbs)
        case .columnRange(let sheet, let c1, let a1, let c2, let a2):
            let sp = sheet.map(formatSheetPrefix) ?? ""
            let s1 = (a1 ? "$" : "") + CellAddress.columnName(for: c1)
            let s2 = (a2 ? "$" : "") + CellAddress.columnName(for: c2)
            return "\(sp)\(s1):\(s2)"
        case .rowRange(let sheet, let r1, let a1, let r2, let a2):
            let sp = sheet.map(formatSheetPrefix) ?? ""
            return "\(sp)\(a1 ? "$" : "")\(r1):\(a2 ? "$" : "")\(r2)"
        case .named(let sheet, let name):
            if let sheet {
                return formatSheetPrefix(sheet) + name
            }
            let clean = normalizeIdentifier(name)
            return boundParams.contains(clean.uppercased()) ? "_xlpm." + clean : clean
        case .structuredReference(let sref):
            return formatStructuredRef(sref)
        default:
            return ""
        }
    }

    private static func serializeASTForXML(
        _ ast: FormulaAST,
        boundParams: Set<String>,
        parentBP: Int
    ) -> String {
        switch ast {
        case .omitted:
            return ""
        case .number(let n):
            return SpreadsheetFormat.canonicalNumberString(n)
        case .string(let s):
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        case .boolean(let b):
            return b ? "TRUE" : "FALSE"
        case .error(let e):
            return e.rawValue
        case .cell, .columnRange, .rowRange, .named, .structuredReference:
            return serializeReferenceForXML(ast, boundParams: boundParams)
        case .arrayLiteral(let rows):
            let rowStrings = rows.map { row in
                row.map { serializeASTForXML($0, boundParams: boundParams, parentBP: 0) }.joined(separator: ",")
            }
            return "{" + rowStrings.joined(separator: ";") + "}"
        case .spillRange(let inner):
            return "_xlfn.ANCHORARRAY(" + serializeASTForXML(inner, boundParams: boundParams, parentBP: 0) + ")"
        case .implicitIntersection(let inner):
            return "_xlfn.SINGLE(" + serializeASTForXML(inner, boundParams: boundParams, parentBP: 0) + ")"
        case .unary(let op, let inner):
            let s = op.rawValue + serializeASTForXML(inner, boundParams: boundParams, parentBP: 60)
            return parentBP > 60 ? "(\(s))" : s
        case .percent(let inner):
            return serializeASTForXML(inner, boundParams: boundParams, parentBP: 55) + "%"
        case .binary(let op, let lhs, let rhs):
            return serializeBinaryForXML(
                op: op, lhs: lhs, rhs: rhs, boundParams: boundParams, parentBP: parentBP
            )
        case .chain(let first, let links):
            // Operators of a run never bind more tightly than those before them, so only the whole can need parentheses.
            guard let last = links.last, let next = links.first else {
                return serializeASTForXML(first, boundParams: boundParams, parentBP: parentBP)
            }
            var text = serializeASTForXML(first, boundParams: boundParams, parentBP: binaryBindingPower(next.op))
            for link in links {
                text += link.op.rawValue
                text += serializeASTForXML(
                    link.rhs, boundParams: boundParams, parentBP: binaryBindingPower(link.op) + 1
                )
            }
            return last.op == .union || parentBP > binaryBindingPower(last.op) ? "(\(text))" : text
        case .finalSum(let sum):
            return serializeASTForXML(sum, boundParams: boundParams, parentBP: parentBP)
        case .functionCall(let rawName, let args):
            return serializeFunctionCallForXML(rawName: rawName, args: args, boundParams: boundParams)
        case .invocation(let callee, let args):
            let calleeStr = serializeASTForXML(callee, boundParams: boundParams, parentBP: 105)
            let argList = args.map {
                serializeASTForXML($0, boundParams: boundParams, parentBP: 0)
            }.joined(separator: ",")
            return "\(calleeStr)(\(argList))"
        }
    }

    private static func serializeFunctionCallForXML(
        rawName: String,
        args: [FormulaAST],
        boundParams: Set<String>,
        aggregationVector: Bool = false
    ) -> String {
        let norm = normalizeFunctionName(rawName)
        let xmlName: String
        if boundParams.contains(norm) {
            xmlName = "_xlpm." + norm
        } else if xlfnXlwsFunctions.contains(norm) {
            xmlName = "_xlfn._xlws." + norm
        } else if xlfnFunctions.contains(norm) {
            xmlName = "_xlfn." + norm
        } else {
            xmlName = norm
        }

        if norm == "LET" && args.count >= 3 && args.count % 2 == 1 {
            var currentBound = boundParams
            var serializedArgs: [String] = []
            for idx in stride(from: 0, to: args.count - 1, by: 2) {
                if case .named(nil, let pRaw) = args[idx] {
                    let pClean = normalizeIdentifier(pRaw)
                    serializedArgs.append("_xlpm." + pClean)
                    serializedArgs.append(serializeASTForXML(args[idx + 1], boundParams: currentBound, parentBP: 0))
                    currentBound.insert(pClean.uppercased())
                } else {
                    serializedArgs.append(serializeASTForXML(args[idx], boundParams: currentBound, parentBP: 0))
                    serializedArgs.append(serializeASTForXML(args[idx + 1], boundParams: currentBound, parentBP: 0))
                }
            }
            serializedArgs.append(serializeASTForXML(args[args.count - 1], boundParams: currentBound, parentBP: 0))
            return "\(xmlName)(\(serializedArgs.joined(separator: ",")))"
        }

        if norm == "LAMBDA" && !args.isEmpty {
            var lambdaBound = boundParams
            var serializedArgs: [String] = []
            for idx in 0..<(args.count - 1) {
                if let parameter = args[idx].lambdaParameter {
                    serializedArgs.append((parameter.optional ? "_xlop." : "_xlpm.") + parameter.name)
                    lambdaBound.insert(parameter.name.uppercased())
                } else {
                    serializedArgs.append(serializeASTForXML(args[idx], boundParams: boundParams, parentBP: 0))
                }
            }
            serializedArgs.append(serializeFormulaForXML(args[args.count - 1], boundParams: lambdaBound))
            return "\(xmlName)(\(serializedArgs.joined(separator: ",")))"
        }

        let etaSlot: Int? = switch norm {
        case "BYROW", "BYCOL": 1
        case "REDUCE", "SCAN", "GROUPBY": 2
        case "PIVOTBY": 3
        case "MAP": args.isEmpty ? nil : args.count - 1
        default: nil
        }
        let argList = args.enumerated().map { idx, argAST -> String in
            if idx == etaSlot, norm == "GROUPBY" || norm == "PIVOTBY", case .functionCall(let name, let items) = argAST {
                let stack = normalizeFunctionName(name)
                if (stack == "HSTACK" || stack == "VSTACK") && !boundParams.contains(stack) {
                    return serializeFunctionCallForXML(rawName: name, args: items, boundParams: boundParams, aggregationVector: true)
                }
            }
            if idx == etaSlot || aggregationVector, case .named(nil, let ident) = argAST {
                let clean = normalizeFunctionName(ident)
                if !boundParams.contains(clean) && etaCapableFunctions.contains(clean) {
                    return "_xleta." + clean
                }
            }
            return serializeASTForXML(argAST, boundParams: boundParams, parentBP: 0)
        }.joined(separator: ",")
        return "\(xmlName)(\(argList))"
    }

    private static func serializeRangeRHS(
        lhs: FormulaAST,
        rhs: FormulaAST,
        boundParams: Set<String>,
        bp: Int
    ) -> String {
        let lhsSheet: SheetQualifier?
        switch lhs {
        case .cell(let s, _, _, _), .columnRange(let s, _, _, _, _), .rowRange(let s, _, _, _, _):
            lhsSheet = s
        default:
            lhsSheet = nil
        }
        guard let lhsSheet else {
            return serializeASTForXML(rhs, boundParams: boundParams, parentBP: bp)
        }
        switch rhs {
        case .cell(let s, let addr, let ca, let ra) where s == lhsSheet:
            return addr.formattedA1(isColumnAbsolute: ca, isRowAbsolute: ra)
        case .columnRange(let s, let c1, let a1, let c2, let a2) where s == lhsSheet:
            let s1 = (a1 ? "$" : "") + CellAddress.columnName(for: c1)
            let s2 = (a2 ? "$" : "") + CellAddress.columnName(for: c2)
            return "\(s1):\(s2)"
        case .rowRange(let s, let r1, let a1, let r2, let a2) where s == lhsSheet:
            return "\(a1 ? "$" : "")\(r1):\(a2 ? "$" : "")\(r2)"
        default:
            return serializeASTForXML(rhs, boundParams: boundParams, parentBP: bp)
        }
    }
}

// MARK: - Structured Reference Body Lexical Parser

extension StructuredReference {
    static func parseLexicalBody(_ rawBody: String, tableName: String?) -> StructuredReference {
        let trimmed = rawBody.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            return StructuredReference(tableName: tableName, items: [.data], startColumn: nil, endColumn: nil)
        }
        if trimmed.hasPrefix("@") {
            let afterAt = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            if afterAt.isEmpty {
                return StructuredReference(tableName: tableName, items: [.thisRow], startColumn: nil, endColumn: nil)
            }
            let (col1, col2) = parseColumnSpan(afterAt)
            return StructuredReference(tableName: tableName, items: [.thisRow], startColumn: col1, endColumn: col2)
        }
        if !trimmed.hasPrefix("[") {
            let unescaped = unescapeToken(rawBody)
            if let spec = ItemSpecifier(rawValue: trimmed.uppercased()) {
                return StructuredReference(tableName: tableName, items: [spec], startColumn: nil, endColumn: nil)
            }
            return StructuredReference(tableName: tableName, items: [], startColumn: unescaped, endColumn: unescaped)
        }

        let segments = splitTopLevel(trimmed, delimiter: ",")
        var items: [ItemSpecifier] = []
        var startCol: String?
        var endCol: String?
        for seg in segments {
            let s = seg.trimmingCharacters(in: .whitespaces)
            guard !s.isEmpty else { continue }
            let unwrapped = stripSingleBracketPair(s)
            let upper = unwrapped.uppercased()
            if let spec = ItemSpecifier(rawValue: upper) {
                items.append(spec)
            } else if unwrapped == "@" {
                items.append(.thisRow)
            } else {
                let (c1, c2) = parseColumnSpan(s)
                if startCol == nil { startCol = c1; endCol = c2 } else if let c2 { endCol = c2 }
            }
        }
        return StructuredReference(tableName: tableName, items: items, startColumn: startCol, endColumn: endCol)
    }

    static func escapeColumn(_ name: String) -> String {
        var text = ""
        for ch in name {
            if "[]#'@".contains(ch) { text.append("'") }
            text.append(ch)
        }
        return text
    }

    static func unescapeToken(_ raw: String) -> String {
        let chars = Array(raw)
        var out = ""
        var i = 0
        while i < chars.count {
            if chars[i] == "'" && i + 1 < chars.count {
                out.append(chars[i + 1]); i += 2
            } else {
                out.append(chars[i]); i += 1
            }
        }
        return out
    }

    private static func parseColumnSpan(_ segment: String) -> (String?, String?) {
        let parts = splitTopLevel(segment, delimiter: ":")
        if parts.count == 2 {
            let c1 = unescapeToken(stripSingleBracketPair(parts[0].trimmingCharacters(in: .whitespaces)))
            let c2 = unescapeToken(stripSingleBracketPair(parts[1].trimmingCharacters(in: .whitespaces)))
            return (c1, c2)
        }
        let single = unescapeToken(stripSingleBracketPair(segment.trimmingCharacters(in: .whitespaces)))
        return single.isEmpty ? (nil, nil) : (single, single)
    }

    private static func stripSingleBracketPair(_ s: String) -> String {
        guard s.first == "[" && s.last == "]" else { return s }
        let chars = Array(s)
        var depth = 0
        var escaped = false
        for idx in 0..<chars.count {
            if escaped { escaped = false; continue }
            if chars[idx] == "'" { escaped = true; continue }
            if chars[idx] == "[" { depth += 1 }
            if chars[idx] == "]" {
                depth -= 1
                if depth == 0 && idx < chars.count - 1 { return s }
            }
        }
        return String(s.dropFirst().dropLast())
    }

    private static func splitTopLevel(_ s: String, delimiter: Character) -> [String] {
        let chars = Array(s)
        var parts: [String] = []
        var current: [Character] = []
        var depth = 0
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "'" && i + 1 < chars.count {
                current.append(c); current.append(chars[i + 1]); i += 2; continue
            }
            if c == "[" { depth += 1; current.append(c) } else if c == "]" {
                depth = max(0, depth - 1); current.append(c)
            } else if c == delimiter && depth == 0 {
                parts.append(String(current)); current.removeAll(keepingCapacity: true)
            } else {
                current.append(c)
            }
            i += 1
        }
        parts.append(String(current))
        return parts
    }
}
