import Foundation

// MARK: - Excel Error & Parse Error

public enum ExcelError: String, Error, Equatable, Hashable, Sendable, CaseIterable {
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

// MARK: - Prefix Normalization & OOXML `_xlfn.` / `_xlws.` / `_xlpm.` Qualification

public enum ExcelNameNormalizer {
    private static let prefixes: [String] = ["_XLFN.", "_XLWS.", "_XLPM.", "_XLETA.", "_XLUDF."]

    private static let xlfnXlwsFunctions: Set<String> = ["FILTER", "SORT"]

    private static let etaCapableFunctions: Set<String> = [
        "ARRAYTOTEXT", "AVERAGE", "AVERAGEA", "CONCAT", "COUNT", "COUNTA", "MAX", "MAXA",
        "MEDIAN", "MIN", "MINA", "MODE.SNGL", "PERCENTOF", "PRODUCT", "STDEV", "STDEV.P",
        "STDEV.S", "STDEVP", "SUM", "TEXTJOIN", "VAR", "VAR.P", "VAR.S", "VARP"
    ]

    private static let dynamicArrayProducerFunctions: Set<String> = [
        "BYCOL", "BYROW", "CHOOSECOLS", "CHOOSEROWS", "DROP", "EXPAND", "FILTER", "FREQUENCY",
        "GROUPBY", "HSTACK", "LINEST", "MAKEARRAY", "MAP", "MINVERSE", "MMULT", "MODE.MULT",
        "MUNIT", "PIVOTBY", "RANDARRAY", "REGEXEXTRACT", "SCAN", "SEQUENCE", "SORT", "SORTBY",
        "TAKE", "TEXTSPLIT", "TOCOL", "TOROW", "TRANSPOSE", "TREND", "UNIQUE", "VSTACK",
        "WRAPCOLS", "WRAPROWS", "XLOOKUP"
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
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_" || chars[i] == "." || chars[i] == "\\") {
                    i += 1
                }
                if i < chars.count && chars[i] == "(" {
                    let norm = normalizeFunctionName(String(chars[start..<i]))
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
        "IMCOSH", "IMCOT", "IMCSC", "IMSEC", "IMSINH", "IMTAN", "ISFORMULA", "ISOMITTED",
        "ISOWEEKNUM", "LAMBDA", "LET", "LOGNORM.DIST", "LOGNORM.INV", "MAKEARRAY", "MAP",
        "MAXIFS", "MINIFS", "MODE.MULT", "MODE.SNGL", "MUNIT", "NEGBINOM.DIST", "NORM.DIST",
        "NORM.INV", "NORM.S.DIST", "NORM.S.INV", "NUMBERVALUE", "PDURATION", "PERCENTILE.EXC",
        "PERCENTILE.INC", "PERCENTOF", "PERCENTRANK.EXC", "PERCENTRANK.INC", "PERMUTATIONA",
        "PHI", "PIVOTBY", "POISSON.DIST", "QUARTILE.EXC", "QUARTILE.INC", "RANDARRAY",
        "RANK.AVG", "RANK.EQ", "REDUCE", "REGEXEXTRACT", "REGEXREPLACE", "REGEXTEST", "RRI",
        "SCAN", "SEC", "SECH", "SEQUENCE", "SHEET", "SHEETS", "SINGLE", "SKEW.P", "SORTBY",
        "STDEV.P", "STDEV.S", "SWITCH", "T.DIST", "T.DIST.2T", "T.DIST.RT", "T.INV",
        "T.INV.2T", "TAKE", "TEXTAFTER", "TEXTBEFORE", "TEXTJOIN", "TEXTSPLIT", "TOCOL",
        "TOROW", "UNICHAR", "UNICODE", "UNIQUE", "VALUETOTEXT", "VAR.P", "VAR.S", "VSTACK",
        "WEIBULL.DIST", "WRAPCOLS", "WRAPROWS", "XLOOKUP", "XMATCH", "XOR"
    ]

    /// Strips OOXML `_xlfn.`, `_xlws.`, `_xlpm.`, and `_xludf.` namespace prefixes outside string literals
    /// so imported Excel 365 formulas expose clean, user-readable expressions.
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
            if ch == "_", i == 0 || !(chars[i - 1].isLetter || chars[i - 1].isNumber || chars[i - 1] == "_" || chars[i - 1] == ".") {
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

    /// Restores OOXML `_xlfn.`, `_xlws.`, `_xlpm.`, and `_xlfn.SINGLE(...)` prefixes for `<f>` serialization
    /// while leaving legacy formulas (`B2*2`, `SUM(A1:A10)`) character-for-character identical.
    public static func qualifyFormulaForXML(_ raw: String) -> String {
        guard needsXMLQualification(raw) else { return raw }
        guard let ast = try? FormulaParser().parse(raw) else { return raw }
        return serializeASTForXML(ast, boundParams: [], parentBP: 0)
    }

    private static func needsXMLQualification(_ raw: String) -> Bool {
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
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_" || chars[i] == "." || chars[i] == "\\") {
                    i += 1
                }
                if i < chars.count && chars[i] == "(" {
                    let token = String(chars[start..<i]).uppercased()
                    if !token.hasPrefix("_XLFN.") &&
                       (xlfnXlwsFunctions.contains(token) || xlfnFunctions.contains(token)) {
                        return true
                    }
                }
                continue
            }
            i += 1
        }
        return false
    }

    private static func formatSheetPrefix(_ qual: SheetQualifier) -> String {
        func quoteIfNeeded(_ name: String) -> String {
            let needsQuote = name.isEmpty ||
                name.contains(where: { !$0.isLetter && !$0.isNumber && $0 != "_" && $0 != "." }) ||
                (name.first?.isNumber == true) ||
                CellAddress.parseA1Cell(name) != nil
            if needsQuote {
                return "'" + name.replacingOccurrences(of: "'", with: "''") + "'"
            }
            return name
        }
        switch qual {
        case .single(let s):
            return quoteIfNeeded(s) + "!"
        case .range(let a, let b):
            let qa = a.contains(" ") || b.contains(" ")
            if qa {
                let escA = a.replacingOccurrences(of: "'", with: "''")
                let escB = b.replacingOccurrences(of: "'", with: "''")
                return "'\(escA)': '\(escB)'!".replacingOccurrences(of: "': '", with: "':'")
            }
            return "\(quoteIfNeeded(a)):\(quoteIfNeeded(b))!"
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
        var parts: [String] = sref.items.map { "[\($0.rawValue.capitalized)]".replacingOccurrences(of: "#This row", with: "#This Row") }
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

    private static func serializeASTForXML(_ ast: FormulaAST, boundParams: Set<String>, parentBP: Int) -> String {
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
            if boundParams.contains(clean.uppercased()) {
                return "_xlpm." + clean
            }
            return clean
        case .structuredReference(let sref):
            return formatStructuredRef(sref)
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
            let bp: Int
            switch op {
            case .range: bp = 90
            case .intersect: bp = 80
            case .union: bp = 70
            case .power: bp = 50
            case .multiply, .divide: bp = 40
            case .add, .subtract: bp = 30
            case .concat: bp = 20
            default: bp = 10
            }
            let lStr = serializeASTForXML(lhs, boundParams: boundParams, parentBP: bp)
            let rStr = (op == .range)
                ? serializeRangeRHS(lhs: lhs, rhs: rhs, boundParams: boundParams, bp: bp + 1)
                : serializeASTForXML(rhs, boundParams: boundParams, parentBP: bp + 1)
            let combined = "\(lStr)\(op.rawValue)\(rStr)"
            return (op == .union || parentBP > bp) ? "(\(combined))" : combined
        case .functionCall(let rawName, let args):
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
                        return "_xleta." + clean
                    }
                }
                return serializeASTForXML(argAST, boundParams: boundParams, parentBP: 0)
            }.joined(separator: ",")
            return "\(xmlName)(\(argList))"

        case .invocation(let callee, let args):
            let calleeStr = serializeASTForXML(callee, boundParams: boundParams, parentBP: 105)
            let argList = args.map { serializeASTForXML($0, boundParams: boundParams, parentBP: 0) }.joined(separator: ",")
            return "\(calleeStr)(\(argList))"
        }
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
            return "\((a1 ? "$" : "") + CellAddress.columnName(for: c1)):\((a2 ? "$" : "") + CellAddress.columnName(for: c2))"
        case .rowRange(let s, let r1, let a1, let r2, let a2) where s == lhsSheet:
            return "\(a1 ? "$" : "")\(r1):\(a2 ? "$" : "")\(r2)"
        default:
            return serializeASTForXML(rhs, boundParams: boundParams, parentBP: bp)
        }
    }
}

// MARK: - Formula Token

public enum FormulaToken: Equatable, Sendable {
    case number(Double)
    case string(String)
    case boolean(Bool)
    case error(ExcelError)
    case sheetPrefix(SheetQualifier)
    case cellRef(address: CellAddress, columnAbsolute: Bool, rowAbsolute: Bool)
    case columnRange(startColumn: Int, startAbsolute: Bool, endColumn: Int, endAbsolute: Bool)
    case rowRange(startRow: Int, startAbsolute: Bool, endRow: Int, endAbsolute: Bool)
    case functionName(String)
    case identifier(String)
    case structuredRef(StructuredReference)
    case leftParen
    case rightParen
    case leftBrace
    case rightBrace
    case semicolon
    case comma
    case colon
    case intersect
    case spillHash
    case atSign
    case percent
    case caret
    case star
    case slash
    case plus
    case minus
    case ampersand
    case equal
    case notEqual
    case lessThan
    case lessOrEqual
    case greaterThan
    case greaterOrEqual
    case eof

    var canEndReference: Bool {
        switch self {
        case .cellRef, .columnRange, .rowRange, .identifier, .structuredRef, .spillHash, .rightParen:
            return true
        default:
            return false
        }
    }

    var canStartReference: Bool {
        switch self {
        case .sheetPrefix, .cellRef, .columnRange, .rowRange, .identifier, .structuredRef, .leftParen, .atSign:
            return true
        default:
            return false
        }
    }
}

// MARK: - Lexer

public struct FormulaLexer: Sendable {
    public init() {}

    public func tokenize(_ formula: String) throws -> [FormulaToken] {
        let chars = Array(formula)
        var i = 0
        let count = chars.count

        while i < count && chars[i].isWhitespace { i += 1 }
        if i < count && chars[i] == "=" { i += 1 }

        var rawTokens: [(token: FormulaToken, hadLeadingWhitespace: Bool)] = []
        var sawWhitespace = false
        var braceDepth = 0

        while i < count {
            if chars[i].isWhitespace {
                sawWhitespace = true
                i += 1
                continue
            }

            let leadingWS = sawWhitespace
            sawWhitespace = false
            let ch = chars[i]

            // 1. String literal
            if ch == "\"" {
                let startPos = i
                i += 1
                var buf = ""
                var closed = false
                while i < count {
                    if chars[i] == "\"" {
                        if i + 1 < count && chars[i + 1] == "\"" {
                            buf.append("\""); i += 2
                        } else {
                            i += 1; closed = true; break
                        }
                    } else {
                        buf.append(chars[i]); i += 1
                    }
                }
                if !closed { throw FormulaParseError.unterminatedString(position: startPos) }
                rawTokens.append((.string(buf), leadingWS))
                continue
            }

            // 2. Quoted sheet reference: 'Sales 2026'! or 'Sheet 1':'Sheet 3'! or 'Sheet1:Sheet3'!
            if ch == "'" {
                let startPos = i
                let (firstSheet, nextIdx) = try Self.scanQuotedSheetName(chars, from: i)
                i = nextIdx
                if i < count && chars[i] == ":" && i + 1 < count && chars[i + 1] == "'" {
                    let (secondSheet, afterSecond) = try Self.scanQuotedSheetName(chars, from: i + 1)
                    guard afterSecond < count && chars[afterSecond] == "!" else {
                        throw FormulaParseError.unterminatedSheetQuote(position: startPos)
                    }
                    i = afterSecond + 1
                    rawTokens.append((.sheetPrefix(.range(start: firstSheet, end: secondSheet)), leadingWS))
                    continue
                } else if i < count && chars[i] == "!" {
                    i += 1
                    rawTokens.append((.sheetPrefix(.single(firstSheet)), leadingWS))
                    continue
                } else {
                    throw FormulaParseError.unterminatedSheetQuote(position: startPos)
                }
            }

            // 3. External workbook prefix (`[1]Sheet1!A1`, `[Book.xlsx]Sheet1!A1`) vs Unqualified structured ref (`[Amount]`)
            if ch == "[" {
                if braceDepth == 0, let (extQual, afterBang) = Self.tryScanExternalWorkbookSheetPrefix(chars, from: i) {
                    i = afterBang
                    rawTokens.append((.sheetPrefix(extQual), leadingWS))
                    continue
                }
                let (sref, nextIdx) = try Self.scanStructuredReference(chars, from: i, tableName: nil)
                i = nextIdx
                rawTokens.append((.structuredRef(sref), leadingWS))
                continue
            }

            // 4. Spill operator `#` vs Error literal `#DIV/0!`, `#N/A`, etc.
            if ch == "#" {
                let prevCanSpill = (braceDepth == 0) && (rawTokens.last?.token.canEndReference ?? false) && !leadingWS
                if prevCanSpill && Self.scanErrorLiteral(chars, from: i) == nil {
                    i += 1
                    rawTokens.append((.spillHash, leadingWS))
                    continue
                }
                if let (err, nextIdx) = Self.scanErrorLiteral(chars, from: i) {
                    i = nextIdx
                    rawTokens.append((.error(err), leadingWS))
                    continue
                }
                if prevCanSpill {
                    i += 1
                    rawTokens.append((.spillHash, leadingWS))
                    continue
                }
                let snippet = String(chars[i..<min(count, i + 14)])
                throw FormulaParseError.invalidErrorLiteral(snippet, position: i)
            }

            // 5. Implicit intersection `@`
            if ch == "@" && braceDepth == 0 {
                i += 1
                rawTokens.append((.atSign, leadingWS))
                continue
            }

            // 6. Row range (`1:5`), Column range (`A:A`), or `$A$1`
            if braceDepth == 0 {
                if let (rowTok, nextIdx) = Self.tryScanRowRange(chars, from: i) {
                    i = nextIdx; rawTokens.append((rowTok, leadingWS)); continue
                }
                if let (colTok, nextIdx) = Self.tryScanColumnRange(chars, from: i) {
                    i = nextIdx; rawTokens.append((colTok, leadingWS)); continue
                }
                if ch == "$" {
                    if let (cellTok, nextIdx) = Self.tryScanCellReference(chars, from: i) {
                        i = nextIdx; rawTokens.append((cellTok, leadingWS)); continue
                    }
                    throw FormulaParseError.unexpectedCharacter(ch, position: i)
                }
            }

            // 7. Number literal
            if Self.isASCIIDigit(ch) || (ch == "." && i + 1 < count && Self.isASCIIDigit(chars[i + 1])) {
                let startPos = i
                while i < count && Self.isASCIIDigit(chars[i]) { i += 1 }
                if i < count && chars[i] == "." {
                    i += 1
                    while i < count && Self.isASCIIDigit(chars[i]) { i += 1 }
                }
                if i < count && (chars[i] == "e" || chars[i] == "E") {
                    let expCheck = i + 1
                    if expCheck < count && (chars[expCheck] == "+" || chars[expCheck] == "-") {
                        if expCheck + 1 < count && Self.isASCIIDigit(chars[expCheck + 1]) {
                            i = expCheck + 1
                            while i < count && Self.isASCIIDigit(chars[i]) { i += 1 }
                        }
                    } else if expCheck < count && Self.isASCIIDigit(chars[expCheck]) {
                        i = expCheck
                        while i < count && Self.isASCIIDigit(chars[i]) { i += 1 }
                    }
                }
                let numStr = String(chars[startPos..<i])
                guard let value = Double(numStr), value.isFinite else {
                    throw FormulaParseError.invalidNumberLiteral(numStr, position: startPos)
                }
                rawTokens.append((.number(value), leadingWS))
                continue
            }

            // 8. Punctuation & Operators
            switch ch {
            case "(": i += 1; rawTokens.append((.leftParen, leadingWS)); continue
            case ")": i += 1; rawTokens.append((.rightParen, leadingWS)); continue
            case "{": braceDepth += 1; i += 1; rawTokens.append((.leftBrace, leadingWS)); continue
            case "}": braceDepth = max(0, braceDepth - 1); i += 1; rawTokens.append((.rightBrace, leadingWS)); continue
            case ";": i += 1; rawTokens.append((.semicolon, leadingWS)); continue
            case ",": i += 1; rawTokens.append((.comma, leadingWS)); continue
            case ":": i += 1; rawTokens.append((.colon, leadingWS)); continue
            case "%": i += 1; rawTokens.append((.percent, leadingWS)); continue
            case "^": i += 1; rawTokens.append((.caret, leadingWS)); continue
            case "*": i += 1; rawTokens.append((.star, leadingWS)); continue
            case "/": i += 1; rawTokens.append((.slash, leadingWS)); continue
            case "+": i += 1; rawTokens.append((.plus, leadingWS)); continue
            case "-": i += 1; rawTokens.append((.minus, leadingWS)); continue
            case "&": i += 1; rawTokens.append((.ampersand, leadingWS)); continue
            case "=": i += 1; rawTokens.append((.equal, leadingWS)); continue
            case "<":
                if i + 1 < count && chars[i + 1] == ">" {
                    i += 2; rawTokens.append((.notEqual, leadingWS))
                } else if i + 1 < count && chars[i + 1] == "=" {
                    i += 2; rawTokens.append((.lessOrEqual, leadingWS))
                } else {
                    i += 1; rawTokens.append((.lessThan, leadingWS))
                }
                continue
            case ">":
                if i + 1 < count && chars[i + 1] == "=" {
                    i += 2; rawTokens.append((.greaterOrEqual, leadingWS))
                } else {
                    i += 1; rawTokens.append((.greaterThan, leadingWS))
                }
                continue
            default:
                break
            }

            // 9. Identifier, Unquoted Sheet Prefix, Structured Ref, Function Call, Boolean, or Cell Ref
            if Self.isIdentifierStart(ch) {
                if braceDepth == 0, let (sheetQual, afterBang) = Self.tryScanUnquotedSheetPrefix(chars, from: i) {
                    i = afterBang
                    rawTokens.append((.sheetPrefix(sheetQual), leadingWS))
                    continue
                }

                let idEnd = Self.scanIdentifierEnd(chars, from: i)
                if braceDepth == 0 && idEnd < count && chars[idEnd] == "$" {
                    if let (cellTok, nextIdx) = Self.tryScanCellReference(chars, from: i) {
                        i = nextIdx
                        rawTokens.append((cellTok, leadingWS))
                        continue
                    }
                }

                let word = String(chars[i..<idEnd])
                i = idEnd

                if braceDepth == 0 && i < count && chars[i] == "[" {
                    let normTable = ExcelNameNormalizer.normalizeIdentifier(word)
                    let (sref, nextIdx) = try Self.scanStructuredReference(chars, from: i, tableName: normTable)
                    i = nextIdx
                    rawTokens.append((.structuredRef(sref), leadingWS))
                    continue
                }

                if braceDepth == 0 && i < count && chars[i] == "(" {
                    let normalized = ExcelNameNormalizer.normalizeFunctionName(word)
                    rawTokens.append((.functionName(normalized), leadingWS))
                    continue
                }

                let upper = word.uppercased()
                if upper == "TRUE" { rawTokens.append((.boolean(true), leadingWS)); continue }
                if upper == "FALSE" { rawTokens.append((.boolean(false), leadingWS)); continue }

                if braceDepth == 0, let parsed = CellAddress.parseA1Cell(word) {
                    rawTokens.append((
                        .cellRef(
                            address: parsed.address,
                            columnAbsolute: parsed.columnAbsolute,
                            rowAbsolute: parsed.rowAbsolute
                        ),
                        leadingWS
                    ))
                    continue
                }

                let normIdent = ExcelNameNormalizer.normalizeIdentifier(word)
                rawTokens.append((.identifier(normIdent), leadingWS))
                continue
            }

            throw FormulaParseError.unexpectedCharacter(ch, position: i)
        }

        var finalTokens: [FormulaToken] = []
        finalTokens.reserveCapacity(rawTokens.count + 2)
        for entry in rawTokens {
            if entry.hadLeadingWhitespace,
               let prev = finalTokens.last,
               prev.canEndReference && entry.token.canStartReference {
                finalTokens.append(.intersect)
            }
            finalTokens.append(entry.token)
        }
        finalTokens.append(.eof)
        return finalTokens
    }

    // MARK: - Lexer Scanning Helpers

    private static func isASCIIDigit(_ ch: Character) -> Bool {
        guard let a = ch.asciiValue else { return false }
        return a >= 48 && a <= 57
    }

    private static func isASCIILetter(_ ch: Character) -> Bool {
        guard let a = ch.asciiValue else { return false }
        return (a >= 65 && a <= 90) || (a >= 97 && a <= 122)
    }

    private static func isIdentifierStart(_ ch: Character) -> Bool {
        if ch == "_" || ch == "\\" { return true }
        if isASCIILetter(ch) { return true }
        return ch.isLetter
    }

    private static func isIdentifierContinue(_ ch: Character) -> Bool {
        if isIdentifierStart(ch) || isASCIIDigit(ch) || ch == "." || ch == "?" {
            return true
        }
        return ch.isNumber
    }

    private static func scanIdentifierEnd(_ chars: [Character], from start: Int) -> Int {
        var idx = start
        while idx < chars.count && isIdentifierContinue(chars[idx]) { idx += 1 }
        return idx
    }

    private static func scanQuotedSheetName(_ chars: [Character], from start: Int) throws -> (String, Int) {
        var idx = start + 1
        var name = ""
        while idx < chars.count {
            if chars[idx] == "'" {
                if idx + 1 < chars.count && chars[idx + 1] == "'" {
                    name.append("'"); idx += 2
                } else {
                    idx += 1; return (name, idx)
                }
            } else {
                name.append(chars[idx]); idx += 1
            }
        }
        throw FormulaParseError.unterminatedSheetQuote(position: start)
    }

    /// Scans unquoted external workbook sheet qualifier `[1]Sheet1!` or `[Budget.xlsx]Sales:Summary!`.
    private static func tryScanExternalWorkbookSheetPrefix(_ chars: [Character], from start: Int) -> (SheetQualifier, Int)? {
        guard start < chars.count && chars[start] == "[" else { return nil }
        var idx = start + 1
        while idx < chars.count && chars[idx] != "]" && chars[idx] != "[" {
            idx += 1
        }
        guard idx < chars.count && chars[idx] == "]" else { return nil }
        idx += 1
        let sheetStart = idx
        let sheetEnd = scanSheetNameToken(chars, from: sheetStart)
        guard sheetEnd > sheetStart && sheetEnd < chars.count else { return nil }
        if chars[sheetEnd] == "!" {
            return (.single(String(chars[start..<sheetEnd])), sheetEnd + 1)
        }
        return nil
    }

    private static func tryScanUnquotedSheetPrefix(_ chars: [Character], from start: Int) -> (SheetQualifier, Int)? {
        let firstEnd = scanSheetNameToken(chars, from: start)
        guard firstEnd > start, firstEnd < chars.count else { return nil }
        let firstName = String(chars[start..<firstEnd])
        if chars[firstEnd] == "!" {
            return (.single(firstName), firstEnd + 1)
        }
        if chars[firstEnd] == ":" && firstEnd + 1 < chars.count && isIdentifierStart(chars[firstEnd + 1]) {
            let secondStart = firstEnd + 1
            let secondEnd = scanSheetNameToken(chars, from: secondStart)
            if secondEnd > secondStart && secondEnd < chars.count && chars[secondEnd] == "!" {
                let secondName = String(chars[secondStart..<secondEnd])
                return (.range(start: firstName, end: secondName), secondEnd + 1)
            }
        }
        return nil
    }

    private static func scanSheetNameToken(_ chars: [Character], from start: Int) -> Int {
        guard start < chars.count && isIdentifierStart(chars[start]) else { return start }
        var idx = start
        while idx < chars.count && (isIdentifierContinue(chars[idx]) || chars[idx] == "$") { idx += 1 }
        return idx
    }

    private static let errorCandidates: [([UInt8], ExcelError)] = [
        (Array("#GETTING_DATA".utf8), .gettingData),
        (Array("#CONNECT!".utf8), .connect),
        (Array("#BLOCKED!".utf8), .blocked),
        (Array("#UNKNOWN!".utf8), .unknown),
        (Array("#PYTHON!".utf8), .python),
        (Array("#DIV/0!".utf8), .div0),
        (Array("#VALUE!".utf8), .value),
        (Array("#SPILL!".utf8), .spill),
        (Array("#FIELD!".utf8), .field),
        (Array("#NAME?".utf8), .name),
        (Array("#NULL!".utf8), .null),
        (Array("#CALC!".utf8), .calc),
        (Array("#NUM!".utf8), .num),
        (Array("#REF!".utf8), .ref),
        (Array("#N/A".utf8), .na)
    ]

    private static func scanErrorLiteral(_ chars: [Character], from start: Int) -> (ExcelError, Int)? {
        let remaining = chars.count - start
        for (bytes, err) in errorCandidates where remaining >= bytes.count {
            var matched = true
            for k in 0..<bytes.count {
                guard let ascii = chars[start + k].asciiValue else { matched = false; break }
                let upper = (ascii >= 97 && ascii <= 122) ? (ascii - 32) : ascii
                if upper != bytes[k] { matched = false; break }
            }
            if matched { return (err, start + bytes.count) }
        }
        return nil
    }

    private static func tryScanCellReference(_ chars: [Character], from start: Int) -> (FormulaToken, Int)? {
        var idx = start
        let count = chars.count
        var colAbs = false
        if idx < count && chars[idx] == "$" { colAbs = true; idx += 1 }
        let colStart = idx
        while idx < count && isASCIILetter(chars[idx]) { idx += 1 }
        let colLen = idx - colStart
        guard colLen >= 1 && colLen <= 3 else { return nil }

        var rowAbs = false
        if idx < count && chars[idx] == "$" { rowAbs = true; idx += 1 }
        let rowStart = idx
        while idx < count && isASCIIDigit(chars[idx]) { idx += 1 }
        guard idx > rowStart else { return nil }
        if idx < count && (isIdentifierContinue(chars[idx]) || chars[idx] == "(" || chars[idx] == "[" || chars[idx] == "!") {
            return nil
        }
        if chars[rowStart] == "0" { return nil }

        let colStr = String(chars[colStart..<(colStart + colLen)])
        guard let col = CellAddress.columnIndex(from: colStr[...]),
              let row = Int(String(chars[rowStart..<idx])),
              row >= 1 && row <= CellAddress.maxRow else {
            return nil
        }
        return (
            .cellRef(
                address: CellAddress(uncheckedRow: row, column: col),
                columnAbsolute: colAbs,
                rowAbsolute: rowAbs
            ),
            idx
        )
    }

    private static func tryScanColumnRange(_ chars: [Character], from start: Int) -> (FormulaToken, Int)? {
        var idx = start
        let count = chars.count
        var startAbs = false
        if idx < count && chars[idx] == "$" { startAbs = true; idx += 1 }
        let c1Start = idx
        while idx < count && isASCIILetter(chars[idx]) { idx += 1 }
        let c1Len = idx - c1Start
        guard c1Len >= 1 && c1Len <= 3, idx < count && chars[idx] == ":" else { return nil }
        idx += 1

        var endAbs = false
        if idx < count && chars[idx] == "$" { endAbs = true; idx += 1 }
        let c2Start = idx
        while idx < count && isASCIILetter(chars[idx]) { idx += 1 }
        let c2Len = idx - c2Start
        guard c2Len >= 1 && c2Len <= 3 else { return nil }
        if idx < count && (isIdentifierContinue(chars[idx]) || chars[idx] == "$" || chars[idx] == "!" || chars[idx] == "(" || chars[idx] == "[") {
            return nil
        }

        let s1 = String(chars[c1Start..<(c1Start + c1Len)])
        let s2 = String(chars[c2Start..<(c2Start + c2Len)])
        guard let col1 = CellAddress.columnIndex(from: s1[...]),
              let col2 = CellAddress.columnIndex(from: s2[...]) else { return nil }
        return (
            .columnRange(startColumn: col1, startAbsolute: startAbs, endColumn: col2, endAbsolute: endAbs),
            idx
        )
    }

    private static func tryScanRowRange(_ chars: [Character], from start: Int) -> (FormulaToken, Int)? {
        var idx = start
        let count = chars.count
        var startAbs = false
        if idx < count && chars[idx] == "$" { startAbs = true; idx += 1 }
        let r1Start = idx
        while idx < count && isASCIIDigit(chars[idx]) { idx += 1 }
        guard idx > r1Start, chars[r1Start] != "0", idx < count && chars[idx] == ":" else { return nil }
        idx += 1

        var endAbs = false
        if idx < count && chars[idx] == "$" { endAbs = true; idx += 1 }
        let r2Start = idx
        while idx < count && isASCIIDigit(chars[idx]) { idx += 1 }
        guard idx > r2Start, chars[r2Start] != "0" else { return nil }
        if idx < count && (isIdentifierContinue(chars[idx]) || chars[idx] == "!") { return nil }

        guard let row1 = Int(String(chars[r1Start..<(r2Start - (endAbs ? 2 : 1))])),
              let row2 = Int(String(chars[r2Start..<idx])),
              row1 >= 1 && row1 <= CellAddress.maxRow,
              row2 >= 1 && row2 <= CellAddress.maxRow else { return nil }
        return (
            .rowRange(startRow: row1, startAbsolute: startAbs, endRow: row2, endAbsolute: endAbs),
            idx
        )
    }

    private static func scanStructuredReference(
        _ chars: [Character],
        from start: Int,
        tableName: String?
    ) throws -> (StructuredReference, Int) {
        var idx = start
        let count = chars.count
        guard idx < count && chars[idx] == "[" else {
            throw FormulaParseError.unterminatedStructuredReference(position: start)
        }
        var depth = 0
        var bodyChars: [Character] = []
        while idx < count {
            let c = chars[idx]
            if c == "'" && idx + 1 < count {
                bodyChars.append(c); bodyChars.append(chars[idx + 1]); idx += 2; continue
            }
            if c == "[" {
                if depth > 0 { bodyChars.append(c) }
                depth += 1; idx += 1
            } else if c == "]" {
                depth -= 1; idx += 1
                if depth == 0 {
                    return (parseStructuredBody(String(bodyChars), tableName: tableName), idx)
                }
                bodyChars.append(c)
            } else {
                bodyChars.append(c); idx += 1
            }
        }
        throw FormulaParseError.unterminatedStructuredReference(position: start)
    }

    private static func unescapeStructuredToken(_ raw: String) -> String {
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

    private static func parseStructuredBody(_ rawBody: String, tableName: String?) -> StructuredReference {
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
            let unescaped = unescapeStructuredToken(trimmed)
            if let spec = StructuredReference.ItemSpecifier(rawValue: unescaped.uppercased()) {
                return StructuredReference(tableName: tableName, items: [spec], startColumn: nil, endColumn: nil)
            }
            return StructuredReference(tableName: tableName, items: [], startColumn: unescaped, endColumn: unescaped)
        }

        let segments = splitTopLevelStructured(trimmed, delimiter: ",")
        var items: [StructuredReference.ItemSpecifier] = []
        var startCol: String?
        var endCol: String?
        for seg in segments {
            let s = seg.trimmingCharacters(in: .whitespaces)
            guard !s.isEmpty else { continue }
            let unwrapped = stripSingleBracketPair(s)
            let upper = unescapeStructuredToken(unwrapped).uppercased()
            if let spec = StructuredReference.ItemSpecifier(rawValue: upper) {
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

    private static func parseColumnSpan(_ segment: String) -> (String?, String?) {
        let parts = splitTopLevelStructured(segment, delimiter: ":")
        if parts.count == 2 {
            let c1 = unescapeStructuredToken(stripSingleBracketPair(parts[0].trimmingCharacters(in: .whitespaces)))
            let c2 = unescapeStructuredToken(stripSingleBracketPair(parts[1].trimmingCharacters(in: .whitespaces)))
            return (c1, c2)
        }
        let single = unescapeStructuredToken(stripSingleBracketPair(segment.trimmingCharacters(in: .whitespaces)))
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

    private static func splitTopLevelStructured(_ s: String, delimiter: Character) -> [String] {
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

// MARK: - Pratt Parser

public struct FormulaParser: Sendable {
    public init() {}

    public func parse(_ formula: String) throws -> FormulaAST {
        let tokens = try FormulaLexer().tokenize(formula)
        if tokens.count == 1 && tokens[0] == .eof {
            throw FormulaParseError.emptyFormula
        }
        var stream = TokenStream(tokens: tokens)
        let ast = try parseExpression(&stream, minBP: 0, allowUnionComma: true)
        guard stream.peek() == .eof else {
            throw FormulaParseError.unexpectedToken(String(describing: stream.peek()))
        }
        return ast
    }

    private struct TokenStream {
        let tokens: [FormulaToken]
        var index: Int = 0

        func peek() -> FormulaToken {
            index < tokens.count ? tokens[index] : .eof
        }

        mutating func advance() -> FormulaToken {
            let tok = peek()
            if index < tokens.count { index += 1 }
            return tok
        }
    }

    private func parseExpression(
        _ stream: inout TokenStream,
        minBP: Int,
        allowUnionComma: Bool
    ) throws -> FormulaAST {
        var lhs = try parsePrefix(&stream, allowUnionComma: allowUnionComma)

        while true {
            let tok = stream.peek()

            if let postBP = postfixBindingPower(for: tok) {
                if postBP < minBP { break }
                switch tok {
                case .leftParen:
                    let args = try parseCallArguments(&stream)
                    lhs = .invocation(callee: lhs, arguments: args)
                case .spillHash:
                    _ = stream.advance()
                    lhs = .spillRange(lhs)
                case .percent:
                    _ = stream.advance()
                    lhs = .percent(lhs)
                default:
                    _ = stream.advance()
                }
                continue
            }

            guard let (op, lBP, rBP) = infixBindingPower(for: tok, allowUnionComma: allowUnionComma) else {
                break
            }
            if lBP < minBP { break }

            _ = stream.advance()
            let rhs = try parseExpression(&stream, minBP: rBP, allowUnionComma: allowUnionComma)
            lhs = mergeRangeSheetQualification(op: op, lhs: lhs, rhs: rhs)
        }

        return lhs
    }

    private func parsePrefix(_ stream: inout TokenStream, allowUnionComma: Bool) throws -> FormulaAST {
        let tok = stream.advance()
        switch tok {
        case .number(let n):
            return .number(n)
        case .string(let s):
            return .string(s)
        case .boolean(let b):
            return .boolean(b)
        case .error(let e):
            return .error(e)
        case .cellRef(let addr, let colAbs, let rowAbs):
            return .cell(sheet: nil, address: addr, columnAbsolute: colAbs, rowAbsolute: rowAbs)
        case .columnRange(let c1, let a1, let c2, let a2):
            return .columnRange(sheet: nil, startColumn: c1, startAbsolute: a1, endColumn: c2, endAbsolute: a2)
        case .rowRange(let r1, let a1, let r2, let a2):
            return .rowRange(sheet: nil, startRow: r1, startAbsolute: a1, endRow: r2, endAbsolute: a2)
        case .identifier(let ident):
            return .named(sheet: nil, name: ident)
        case .structuredRef(let sref):
            return .structuredReference(sref)
        case .sheetPrefix(let sheetQual):
            let nextTok = stream.advance()
            switch nextTok {
            case .cellRef(let addr, let colAbs, let rowAbs):
                return .cell(sheet: sheetQual, address: addr, columnAbsolute: colAbs, rowAbsolute: rowAbs)
            case .columnRange(let c1, let a1, let c2, let a2):
                return .columnRange(sheet: sheetQual, startColumn: c1, startAbsolute: a1, endColumn: c2, endAbsolute: a2)
            case .rowRange(let r1, let a1, let r2, let a2):
                return .rowRange(sheet: sheetQual, startRow: r1, startAbsolute: a1, endRow: r2, endAbsolute: a2)
            case .identifier(let ident):
                return .named(sheet: sheetQual, name: ident)
            case .error(let err):
                return .error(err)
            default:
                throw FormulaParseError.unexpectedToken(String(describing: nextTok))
            }
        case .atSign:
            // `@` binds tighter than unary `+/-` (60), looser than `:` (90), ` ` (80), and `#` (100)
            let operand = try parseExpression(&stream, minBP: 75, allowUnionComma: allowUnionComma)
            return .implicitIntersection(operand)
        case .plus:
            let operand = try parseExpression(&stream, minBP: 60, allowUnionComma: allowUnionComma)
            return .unary(.plus, operand)
        case .minus:
            let operand = try parseExpression(&stream, minBP: 60, allowUnionComma: allowUnionComma)
            return .unary(.minus, operand)
        case .leftParen:
            let inner = try parseExpression(&stream, minBP: 0, allowUnionComma: true)
            let close = stream.advance()
            guard close == .rightParen else {
                throw FormulaParseError.expectedToken(")", got: String(describing: close))
            }
            return inner
        case .leftBrace:
            return try parseArrayLiteral(&stream)
        case .functionName(let name):
            let args = try parseCallArguments(&stream)
            return .functionCall(name: name, arguments: args)
        default:
            throw FormulaParseError.unexpectedToken(String(describing: tok))
        }
    }

    private func parseArrayLiteral(_ stream: inout TokenStream) throws -> FormulaAST {
        var rows: [[FormulaAST]] = []
        var currentRow: [FormulaAST] = []
        if stream.peek() == .rightBrace {
            throw FormulaParseError.invalidArrayLiteral("Empty array literal '{}' is not allowed.")
        }
        while true {
            let elem = try parseArrayElement(&stream)
            currentRow.append(elem)
            let sep = stream.advance()
            switch sep {
            case .comma:
                continue
            case .semicolon:
                rows.append(currentRow)
                currentRow = []
            case .rightBrace:
                rows.append(currentRow)
                guard let expectedCols = rows.first?.count, expectedCols > 0 else {
                    throw FormulaParseError.invalidArrayLiteral("Array literal has empty row.")
                }
                for row in rows where row.count != expectedCols {
                    throw FormulaParseError.invalidArrayLiteral("Array literal rows must all have the same column count.")
                }
                return .arrayLiteral(rows)
            case .eof:
                throw FormulaParseError.unterminatedArrayLiteral(position: stream.index)
            default:
                throw FormulaParseError.unexpectedToken(String(describing: sep))
            }
        }
    }

    private func parseArrayElement(_ stream: inout TokenStream) throws -> FormulaAST {
        let tok = stream.advance()
        switch tok {
        case .number(let n): return .number(n)
        case .string(let s): return .string(s)
        case .boolean(let b): return .boolean(b)
        case .error(let e): return .error(e)
        case .plus:
            let inner = try parseArrayElement(&stream)
            if case .number(let n) = inner { return .number(n) }
            throw FormulaParseError.invalidArrayLiteral("Unary '+' in array literal requires a numeric literal.")
        case .minus:
            let inner = try parseArrayElement(&stream)
            if case .number(let n) = inner { return .number(-n) }
            throw FormulaParseError.invalidArrayLiteral("Unary '-' in array literal requires a numeric literal.")
        default:
            throw FormulaParseError.invalidArrayLiteral("Unsupported element '\(tok)' in array literal.")
        }
    }

    private func parseCallArguments(_ stream: inout TokenStream) throws -> [FormulaAST] {
        let open = stream.advance()
        guard open == .leftParen else {
            throw FormulaParseError.expectedToken("(", got: String(describing: open))
        }
        var args: [FormulaAST] = []
        if stream.peek() == .rightParen {
            _ = stream.advance()
            return []
        }
        while true {
            if stream.peek() == .comma {
                args.append(.omitted)
            } else if stream.peek() == .rightParen {
                args.append(.omitted)
                _ = stream.advance()
                break
            } else {
                let arg = try parseExpression(&stream, minBP: 0, allowUnionComma: false)
                args.append(arg)
            }
            let sep = stream.advance()
            if sep == .comma {
                continue
            } else if sep == .rightParen {
                break
            } else {
                throw FormulaParseError.expectedToken(")", got: String(describing: sep))
            }
        }
        return args
    }

    private func postfixBindingPower(for token: FormulaToken) -> Int? {
        switch token {
        case .leftParen: return 105
        case .spillHash: return 100
        case .percent: return 55
        default: return nil
        }
    }

    private func infixBindingPower(
        for token: FormulaToken,
        allowUnionComma: Bool
    ) -> (FormulaBinaryOperator, Int, Int)? {
        switch token {
        case .colon: return (.range, 90, 91)
        case .intersect: return (.intersect, 80, 81)
        case .comma where allowUnionComma: return (.union, 70, 71)
        case .caret: return (.power, 50, 51)
        case .star: return (.multiply, 40, 41)
        case .slash: return (.divide, 40, 41)
        case .plus: return (.add, 30, 31)
        case .minus: return (.subtract, 30, 31)
        case .ampersand: return (.concat, 20, 21)
        case .equal: return (.equal, 10, 11)
        case .notEqual: return (.notEqual, 10, 11)
        case .lessThan: return (.lessThan, 10, 11)
        case .lessOrEqual: return (.lessOrEqual, 10, 11)
        case .greaterThan: return (.greaterThan, 10, 11)
        case .greaterOrEqual: return (.greaterOrEqual, 10, 11)
        default: return nil
        }
    }

    private func mergeRangeSheetQualification(
        op: FormulaBinaryOperator,
        lhs: FormulaAST,
        rhs: FormulaAST
    ) -> FormulaAST {
        guard op == .range else { return .binary(op, lhs, rhs) }
        let lhsSheet: SheetQualifier?
        switch lhs {
        case .cell(let s, _, _, _), .columnRange(let s, _, _, _, _),
             .rowRange(let s, _, _, _, _), .named(let s, _):
            lhsSheet = s
        default:
            lhsSheet = nil
        }
        guard let sheet = lhsSheet else { return .binary(.range, lhs, rhs) }
        let adjustedRHS: FormulaAST
        switch rhs {
        case .cell(nil, let addr, let ca, let ra):
            adjustedRHS = .cell(sheet: sheet, address: addr, columnAbsolute: ca, rowAbsolute: ra)
        case .columnRange(nil, let c1, let a1, let c2, let a2):
            adjustedRHS = .columnRange(sheet: sheet, startColumn: c1, startAbsolute: a1, endColumn: c2, endAbsolute: a2)
        case .rowRange(nil, let r1, let a1, let r2, let a2):
            adjustedRHS = .rowRange(sheet: sheet, startRow: r1, startAbsolute: a1, endRow: r2, endAbsolute: a2)
        default:
            adjustedRHS = rhs
        }
        return .binary(.range, lhs, adjustedRHS)
    }
}
