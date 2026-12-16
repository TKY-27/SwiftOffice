import Foundation

// MARK: - Excel Error & Parse Error

public enum ExcelError: String, Error, LocalizedError, Equatable, Hashable, Sendable, CaseIterable {
    case null = "#NULL!"
    case div0 = "#DIV/0!"
    case value = "#VALUE!"
    case ref = "#REF!"
    case name = "#NAME?"
    case num = "#NUM!"
    case na = "#N/A"
    case gettingData = "#GETTING_DATA"
    case spill = "#SPILL!"
    case calc = "#CALC!"
    case connect = "#CONNECT!"
    case blocked = "#BLOCKED!"
    case unknown = "#UNKNOWN!"
    case field = "#FIELD!"
    case python = "#PYTHON!"

    public var errorDescription: String? {
        "Excel formula error: \(rawValue)"
    }

    public init?(code: String) {
        let upper = code.trimmingCharacters(in: .whitespaces).uppercased()
        if let match = Self.allCases.first(where: { $0.rawValue == upper }) {
            self = match
        } else {
            return nil
        }
    }

    public var errorTypeNumber: Int {
        switch self {
        case .null: return 1
        case .div0: return 2
        case .value: return 3
        case .ref: return 4
        case .name: return 5
        case .num: return 6
        case .na: return 7
        case .gettingData: return 8
        case .spill: return 9
        case .connect: return 10
        case .blocked: return 11
        case .unknown: return 12
        case .field: return 13
        case .calc: return 14
        case .python: return 17
        }
    }
}

public enum FormulaParseError: Error, Equatable, Sendable, LocalizedError {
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

    public var errorDescription: String? {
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
        }
    }
}

// MARK: - AST Types

public enum SheetQualifier: Equatable, Hashable, Sendable {
    case single(String)
    case range(start: String, end: String)
}

public struct StructuredReference: Equatable, Hashable, Sendable {
    public enum ItemSpecifier: String, Equatable, Hashable, Sendable {
        case all = "#ALL"
        case data = "#DATA"
        case headers = "#HEADERS"
        case totals = "#TOTALS"
        case thisRow = "#THIS ROW"
    }

    public var tableName: String?
    public var items: [ItemSpecifier]
    public var startColumn: String?
    public var endColumn: String?

    public init(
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

public enum FormulaUnaryOperator: String, Equatable, Hashable, Sendable {
    case plus = "+"
    case minus = "-"
}

public enum FormulaBinaryOperator: String, Equatable, Hashable, Sendable {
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
}

public indirect enum FormulaAST: Equatable, Sendable {
    case omitted
    case number(Double)
    case string(String)
    case boolean(Bool)
    case error(ExcelError)
    case cell(sheet: SheetQualifier?, address: CellAddress, columnAbsolute: Bool, rowAbsolute: Bool)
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
    case functionCall(name: String, arguments: [FormulaAST])
    case invocation(callee: FormulaAST, arguments: [FormulaAST])
}

// MARK: - Prefix Normalization & OOXML `_xlfn.` / `_xlws.` / `_xlpm.` / `_xlfn._xleta.` Qualification

public enum ExcelNameNormalizer {
    private static let prefixes: [String] = ["_XLFN.", "_XLWS.", "_XLPM.", "_XLETA.", "_XLUDF."]

    private static let xlfnXlwsFunctions: Set<String> = ["FILTER", "SORT"]

    private static let etaCapableFunctions: Set<String> = [
        "ABS", "AND", "ARRAYTOTEXT", "AVERAGE", "AVERAGEA", "CLEAN", "CONCAT", "COS", "COUNT",
        "COUNTA", "EVEN", "EXP", "INT", "LEN", "LENB", "LN", "LOG10", "LOWER", "MAX", "MAXA",
        "MEDIAN", "MIN", "MINA", "MODE.SNGL", "N", "ODD", "OR", "PERCENTOF", "PRODUCT",
        "PROPER", "SIGN", "SIN", "SINGLE", "SQRT", "STDEV", "STDEV.P", "STDEV.S", "STDEVP",
        "SUM", "T", "TAN", "TEXTJOIN", "TRIM", "UPPER", "VAR", "VAR.P", "VAR.S", "VARP", "XOR"
    ]

    public static func isEtaCapableFunction(_ upperName: String) -> Bool {
        etaCapableFunctions.contains(upperName)
    }

    private static let dynamicArrayProducerFunctions: Set<String> = [
        "BYCOL", "BYROW", "CHOOSECOLS", "CHOOSEROWS", "DROP", "EXPAND", "FILTER", "FREQUENCY",
        "GROUPBY", "GROWTH", "HSTACK", "LINEST", "LOGEST", "MAKEARRAY", "MAP", "MINVERSE",
        "MMULT", "MODE.MULT", "MUNIT", "PIVOTBY", "RANDARRAY", "REGEXEXTRACT", "SCAN",
        "SEQUENCE", "SORT", "SORTBY", "TAKE", "TEXTSPLIT", "TOCOL", "TOROW", "TRANSPOSE",
        "TREND", "UNIQUE", "VSTACK", "WRAPCOLS", "WRAPROWS", "XLOOKUP"
    ]

    public static func containsDynamicArrayFunction(_ raw: String) -> Bool {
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
        "CHISQ.DIST", "CHISQ.DIST.RT", "CHISQ.INV", "CHISQ.INV.RT", "CHOOSECOLS", "CHOOSEROWS",
        "COMBINA", "CONCAT", "CONFIDENCE.NORM", "CONFIDENCE.T", "COT", "COTH", "COVARIANCE.P",
        "COVARIANCE.S", "CSC", "CSCH", "DAYS", "DECIMAL", "DROP", "ERF.PRECISE", "ERFC.PRECISE",
        "EXPAND", "EXPON.DIST", "F.DIST", "F.DIST.RT", "F.INV", "F.INV.RT", "FLOOR.MATH",
        "FLOOR.PRECISE", "FORECAST.LINEAR", "FORMULATEXT", "GAMMA", "GAMMA.DIST", "GAMMA.INV",
        "GAMMALN.PRECISE", "GAUSS", "GROUPBY", "HSTACK", "HYPGEOM.DIST", "IFNA", "IFS",
        "IMCOSH", "IMCOT", "IMCSC", "IMEXP", "IMLN", "IMLOG10", "IMLOG2", "IMSEC", "IMSINH",
        "IMTAN", "ISFORMULA", "ISOMITTED", "ISOWEEKNUM", "LAMBDA", "LET", "LOGNORM.DIST",
        "LOGNORM.INV", "MAKEARRAY", "MAP", "MAXIFS", "MINIFS", "MODE.MULT", "MODE.SNGL",
        "MUNIT", "NEGBINOM.DIST", "NORM.DIST", "NORM.INV", "NORM.S.DIST", "NORM.S.INV",
        "NUMBERVALUE", "PDURATION", "PERCENTILE.EXC", "PERCENTILE.INC", "PERCENTOF",
        "PERCENTRANK.EXC", "PERCENTRANK.INC", "PERMUTATIONA", "PHI", "PIVOTBY", "POISSON.DIST",
        "QUARTILE.EXC", "QUARTILE.INC", "RANDARRAY", "RANK.AVG", "RANK.EQ", "REDUCE",
        "REGEXEXTRACT", "REGEXREPLACE", "REGEXTEST", "RRI", "SCAN", "SEC", "SECH", "SEQUENCE",
        "SHEET", "SHEETS", "SINGLE", "SKEW.P", "SORTBY", "STDEV.P", "STDEV.S", "SWITCH",
        "T.DIST", "T.DIST.2T", "T.DIST.RT", "T.INV", "T.INV.2T", "TAKE", "TEXTAFTER",
        "TEXTBEFORE", "TEXTJOIN", "TEXTSPLIT", "TOCOL", "TOROW", "UNICHAR", "UNICODE",
        "UNIQUE", "VALUETOTEXT", "VAR.P", "VAR.S", "VSTACK", "WEIBULL.DIST", "WRAPCOLS",
        "WRAPROWS", "XLOOKUP", "XMATCH", "XOR"
    ]

    /// Strips OOXML `_xlfn.`, `_xlws.`, `_xlpm.`, `_xleta.`, and `_xludf.` namespace prefixes outside string literals.
    public static func stripXMLQualification(_ raw: String) -> String {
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
            let prevIsIdent = i > 0 && (
                chars[i - 1].isLetter || chars[i - 1].isNumber ||
                chars[i - 1] == "_" || chars[i - 1] == "."
            )
            if ch == "_", !prevIsIdent {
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
                if strippedAny { continue }
            }
            out.append(ch)
            i += 1
        }
        return String(out)
    }

    public static func normalizeFunctionName(_ raw: String) -> String {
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

    public static func normalizeIdentifier(_ raw: String) -> String {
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

    /// Restores OOXML `_xlfn.`, `_xlws.`, `_xlpm.`, `_xlfn._xleta.`, and `_xlfn.SINGLE(...)` prefixes for `<f>`
    /// while leaving legacy formulas (`B2*2`, `SUM(A1:A10)`) character-for-character identical.
    public static func qualifyFormulaForXML(_ raw: String) -> String {
        guard needsXMLQualification(raw) else { return raw }
        guard let ast = try? FormulaParser().parse(raw) else { return raw }
        return serializeASTForXML(ast, boundParams: [], parentBP: 0)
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
            if ch == "@" { return true }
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

    private static func formatStructuredRef(_ sref: StructuredReference) -> String {
        let prefix = sref.tableName ?? ""
        if sref.items == [.thisRow], let c1 = sref.startColumn {
            if let c2 = sref.endColumn, c2 != c1 {
                return "\(prefix)[@[\(c1)]:[\(c2)]]"
            }
            let needsInner = c1.contains(where: { !$0.isLetter && !$0.isNumber && $0 != "_" })
            return needsInner ? "\(prefix)[@[\(c1)]]" : "\(prefix)[@\(c1)]"
        }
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
            return sp + addr.formattedA1(columnAbsolute: colAbs, rowAbsolute: rowAbs)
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
            return serializeASTForXML(inner, boundParams: boundParams, parentBP: 100) + "#"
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
        boundParams: Set<String>
    ) -> String {
        let norm = normalizeFunctionName(rawName)
        let xmlName: String
        if xlfnXlwsFunctions.contains(norm) {
            xmlName = "_xlfn._xlws." + norm
        } else if xlfnFunctions.contains(norm) {
            xmlName = "_xlfn." + norm
        } else if boundParams.contains(norm) {
            xmlName = "_xlpm." + norm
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
                if case .named(nil, let pRaw) = args[idx] {
                    let pClean = normalizeIdentifier(pRaw)
                    serializedArgs.append("_xlpm." + pClean)
                    lambdaBound.insert(pClean.uppercased())
                } else {
                    serializedArgs.append(serializeASTForXML(args[idx], boundParams: boundParams, parentBP: 0))
                }
            }
            serializedArgs.append(serializeASTForXML(args[args.count - 1], boundParams: lambdaBound, parentBP: 0))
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
            if idx == etaSlot, case .named(nil, let ident) = argAST {
                let clean = normalizeFunctionName(ident)
                if !boundParams.contains(clean) && etaCapableFunctions.contains(clean) {
                    return "_xlfn._xleta." + clean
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
            return addr.formattedA1(columnAbsolute: ca, rowAbsolute: ra)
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
        if !trimmed.contains("[") {
            let unescaped = unescapeToken(trimmed)
            if let spec = ItemSpecifier(rawValue: unescaped.uppercased()) {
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
            let upper = unescapeToken(unwrapped).uppercased()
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

    private static func unescapeToken(_ raw: String) -> String {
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
        for idx in 0..<chars.count {
            if chars[idx] == "'" { continue }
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
