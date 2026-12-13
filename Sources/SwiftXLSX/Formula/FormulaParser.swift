import Foundation

// MARK: - SwiftXLSX Prerequisite Models (Standalone Fallback)
// Compile standalone out-of-the-box, or pass `-DSWIFTXLSX_EXTERNAL_MODELS` when linking against an existing SwiftXLSX target.

// MARK: - CellAddress & CellRange Helpers

extension CellAddress {
    public struct ParsedA1: Equatable, Sendable {
        public let address: CellAddress
        public let columnAbsolute: Bool
        public let rowAbsolute: Bool
    }

    public static func columnIndex(from letters: Substring) -> Int? {
        guard !letters.isEmpty && letters.count <= 3 else { return nil }
        var result = 0
        for scalar in letters.unicodeScalars {
            let upper: UInt32
            if scalar.value >= 65 && scalar.value <= 90 {
                upper = scalar.value
            } else if scalar.value >= 97 && scalar.value <= 122 {
                upper = scalar.value - 32
            } else {
                return nil
            }
            result = result * 26 + Int(upper - 64)
        }
        guard result >= 1 && result <= Self.maxColumn else { return nil }
        return result
    }

    public static func columnName(for index: Int) -> String {
        guard index >= 1 else { return "" }
        var n = index
        var chars: [Character] = []
        while n > 0 {
            let rem = (n - 1) % 26
            chars.append(Character(UnicodeScalar(65 + rem)!))
            n = (n - 1) / 26
        }
        return String(chars.reversed())
    }

    public static func parseA1Cell(_ text: String) -> ParsedA1? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        var idx = trimmed.startIndex
        let end = trimmed.endIndex

        var colAbs = false
        if idx < end && trimmed[idx] == "$" {
            colAbs = true
            idx = trimmed.index(after: idx)
        }

        let colStart = idx
        while idx < end, let ascii = trimmed[idx].asciiValue,
              (ascii >= 65 && ascii <= 90) || (ascii >= 97 && ascii <= 122) {
            idx = trimmed.index(after: idx)
        }
        guard colStart < idx, let col = columnIndex(from: trimmed[colStart..<idx]) else {
            return nil
        }

        var rowAbs = false
        if idx < end && trimmed[idx] == "$" {
            rowAbs = true
            idx = trimmed.index(after: idx)
        }

        let rowStart = idx
        while idx < end, let ascii = trimmed[idx].asciiValue, ascii >= 48 && ascii <= 57 {
            idx = trimmed.index(after: idx)
        }
        guard rowStart < idx, idx == end else { return nil }
        // Reject leading zero like A01
        if trimmed[rowStart] == "0" { return nil }
        guard let row = Int(trimmed[rowStart..<idx]), row >= 1 && row <= Self.maxRow else {
            return nil
        }

        return ParsedA1(
            address: CellAddress(uncheckedRow: row, column: col),
            columnAbsolute: colAbs,
            rowAbsolute: rowAbs
        )
    }

    public func formattedA1(columnAbsolute: Bool = false, rowAbsolute: Bool = false) -> String {
        let colPrefix = columnAbsolute ? "$" : ""
        let rowPrefix = rowAbsolute ? "$" : ""
        return "\(colPrefix)\(Self.columnName(for: column))\(rowPrefix)\(row)"
    }
}

extension CellRange {
    public var normalized: CellRange {
        let minRow = min(start.row, end.row)
        let maxRow = max(start.row, end.row)
        let minCol = min(start.column, end.column)
        let maxCol = max(start.column, end.column)
        return CellRange(
            uncheckedStart: CellAddress(uncheckedRow: minRow, column: minCol),
            end: CellAddress(uncheckedRow: maxRow, column: maxCol)
        )
    }

    public var rowCount: Int {
        abs(end.row - start.row) + 1
    }

    public var columnCount: Int {
        abs(end.column - start.column) + 1
    }

    public func contains(_ address: CellAddress) -> Bool {
        let norm = normalized
        return address.row >= norm.start.row && address.row <= norm.end.row &&
               address.column >= norm.start.column && address.column <= norm.end.column
    }

    public func intersection(with other: CellRange) -> CellRange? {
        let a = self.normalized
        let b = other.normalized
        let minR = max(a.start.row, b.start.row)
        let maxR = min(a.end.row, b.end.row)
        let minC = max(a.start.column, b.start.column)
        let maxC = min(a.end.column, b.end.column)
        guard minR <= maxR && minC <= maxC else { return nil }
        return CellRange(
            uncheckedStart: CellAddress(uncheckedRow: minR, column: minC),
            end: CellAddress(uncheckedRow: maxR, column: maxC)
        )
    }

    public func boundingUnion(with other: CellRange) -> CellRange {
        let a = self.normalized
        let b = other.normalized
        return CellRange(
            uncheckedStart: CellAddress(uncheckedRow: min(a.start.row, b.start.row), column: min(a.start.column, b.start.column)),
            end: CellAddress(uncheckedRow: max(a.end.row, b.end.row), column: max(a.end.column, b.end.column))
        )
    }
}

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
        case .calc: return 14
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
    case unary(FormulaUnaryOperator, FormulaAST)
    case percent(FormulaAST)
    case binary(FormulaBinaryOperator, FormulaAST, FormulaAST)
    case functionCall(name: String, arguments: [FormulaAST])
    case invocation(callee: FormulaAST, arguments: [FormulaAST])
}

// MARK: - Prefix Normalization (_xlfn., _xlws., _xlpm.)

public enum ExcelNameNormalizer {
    private static let prefixes: [String] = ["_XLFN.", "_XLWS.", "_XLPM.", "_XLUDF."]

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
        case .sheetPrefix, .cellRef, .columnRange, .rowRange, .identifier, .structuredRef, .leftParen:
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

        while i < count && chars[i].isWhitespace {
            i += 1
        }
        if i < count && chars[i] == "=" {
            i += 1
        }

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
                            buf.append("\"")
                            i += 2
                        } else {
                            i += 1
                            closed = true
                            break
                        }
                    } else {
                        buf.append(chars[i])
                        i += 1
                    }
                }
                if !closed {
                    throw FormulaParseError.unterminatedString(position: startPos)
                }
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

            // 3. Unqualified structured reference starting with `[`
            if ch == "[" {
                let (sref, nextIdx) = try Self.scanStructuredReference(chars, from: i, tableName: nil)
                i = nextIdx
                rawTokens.append((.structuredRef(sref), leadingWS))
                continue
            }

            // 4. Spill operator `#` vs Error literal `#DIV/0!`, `#N/A`, etc.
            if ch == "#" {
                let prevCanSpill = (braceDepth == 0) && (rawTokens.last?.token.canEndReference ?? false) && !leadingWS
                if prevCanSpill && !Self.matchesErrorLiteral(chars, from: i) {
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

            // 5. Row range (`1:5`, `$1:$5`, `1:$5`, `$1:5`) or Column range (`A:A`, `$A:$C`) or `$A$1`
            if braceDepth == 0 {
                if let (rowTok, nextIdx) = Self.tryScanRowRange(chars, from: i) {
                    i = nextIdx
                    rawTokens.append((rowTok, leadingWS))
                    continue
                }
                if let (colTok, nextIdx) = Self.tryScanColumnRange(chars, from: i) {
                    i = nextIdx
                    rawTokens.append((colTok, leadingWS))
                    continue
                }
                if ch == "$" {
                    if let (cellTok, nextIdx) = Self.tryScanCellReference(chars, from: i) {
                        i = nextIdx
                        rawTokens.append((cellTok, leadingWS))
                        continue
                    }
                    throw FormulaParseError.unexpectedCharacter(ch, position: i)
                }
            }

            // 6. Number literal (digits or leading `.` followed by digit)
            if Self.isASCIIDigit(ch) || (ch == "." && i + 1 < count && Self.isASCIIDigit(chars[i + 1])) {
                let startPos = i
                while i < count && Self.isASCIIDigit(chars[i]) {
                    i += 1
                }
                if i < count && chars[i] == "." {
                    i += 1
                    while i < count && Self.isASCIIDigit(chars[i]) {
                        i += 1
                    }
                }
                if i < count && (chars[i] == "e" || chars[i] == "E") {
                    let expCheck = i + 1
                    if expCheck < count && (chars[expCheck] == "+" || chars[expCheck] == "-") {
                        if expCheck + 1 < count && Self.isASCIIDigit(chars[expCheck + 1]) {
                            i = expCheck + 1
                            while i < count && Self.isASCIIDigit(chars[i]) {
                                i += 1
                            }
                        }
                    } else if expCheck < count && Self.isASCIIDigit(chars[expCheck]) {
                        i = expCheck
                        while i < count && Self.isASCIIDigit(chars[i]) {
                            i += 1
                        }
                    }
                }
                let numStr = String(chars[startPos..<i])
                guard let value = Double(numStr), value.isFinite else {
                    throw FormulaParseError.invalidNumberLiteral(numStr, position: startPos)
                }
                rawTokens.append((.number(value), leadingWS))
                continue
            }

            // 7. Punctuation & Operators
            switch ch {
            case "(":
                i += 1
                rawTokens.append((.leftParen, leadingWS))
                continue
            case ")":
                i += 1
                rawTokens.append((.rightParen, leadingWS))
                continue
            case "{":
                braceDepth += 1
                i += 1
                rawTokens.append((.leftBrace, leadingWS))
                continue
            case "}":
                braceDepth = max(0, braceDepth - 1)
                i += 1
                rawTokens.append((.rightBrace, leadingWS))
                continue
            case ";":
                i += 1
                rawTokens.append((.semicolon, leadingWS))
                continue
            case ",":
                i += 1
                rawTokens.append((.comma, leadingWS))
                continue
            case ":":
                i += 1
                rawTokens.append((.colon, leadingWS))
                continue
            case "%":
                i += 1
                rawTokens.append((.percent, leadingWS))
                continue
            case "^":
                i += 1
                rawTokens.append((.caret, leadingWS))
                continue
            case "*":
                i += 1
                rawTokens.append((.star, leadingWS))
                continue
            case "/":
                i += 1
                rawTokens.append((.slash, leadingWS))
                continue
            case "+":
                i += 1
                rawTokens.append((.plus, leadingWS))
                continue
            case "-":
                i += 1
                rawTokens.append((.minus, leadingWS))
                continue
            case "&":
                i += 1
                rawTokens.append((.ampersand, leadingWS))
                continue
            case "=":
                i += 1
                rawTokens.append((.equal, leadingWS))
                continue
            case "<":
                if i + 1 < count && chars[i + 1] == ">" {
                    i += 2
                    rawTokens.append((.notEqual, leadingWS))
                } else if i + 1 < count && chars[i + 1] == "=" {
                    i += 2
                    rawTokens.append((.lessOrEqual, leadingWS))
                } else {
                    i += 1
                    rawTokens.append((.lessThan, leadingWS))
                }
                continue
            case ">":
                if i + 1 < count && chars[i + 1] == "=" {
                    i += 2
                    rawTokens.append((.greaterOrEqual, leadingWS))
                } else {
                    i += 1
                    rawTokens.append((.greaterThan, leadingWS))
                }
                continue
            default:
                break
            }

            // 8. Identifier, Unquoted Sheet Prefix, Structured Ref (`Table1[...]`), Function Call, Boolean, or Cell Ref
            if Self.isIdentifierStart(ch) {
                // First check unquoted sheet prefix: `Sheet1!` or `Sheet1:Sheet3!`
                if braceDepth == 0, let (sheetQual, afterBang) = Self.tryScanUnquotedSheetPrefix(chars, from: i) {
                    i = afterBang
                    rawTokens.append((.sheetPrefix(sheetQual), leadingWS))
                    continue
                }

                // Check cell reference with `$` inside like `A$1` before generic identifier scan
                let idEnd = Self.scanIdentifierEnd(chars, from: i)

                // If `A$1` (contains `$` right after column letters)
                if braceDepth == 0 && idEnd < count && chars[idEnd] == "$" {
                    if let (cellTok, nextIdx) = Self.tryScanCellReference(chars, from: i) {
                        i = nextIdx
                        rawTokens.append((cellTok, leadingWS))
                        continue
                    }
                }

                let word = String(chars[i..<idEnd])
                i = idEnd

                // Structured reference `Table1[...]` (immediately followed by `[`)
                if braceDepth == 0 && i < count && chars[i] == "[" {
                    let normTable = ExcelNameNormalizer.normalizeIdentifier(word)
                    let (sref, nextIdx) = try Self.scanStructuredReference(chars, from: i, tableName: normTable)
                    i = nextIdx
                    rawTokens.append((.structuredRef(sref), leadingWS))
                    continue
                }

                // Function call `FUNC(` (immediately followed by `(`; TRUE( / FALSE( are also functions!)
                if braceDepth == 0 && i < count && chars[i] == "(" {
                    let normalized = ExcelNameNormalizer.normalizeFunctionName(word)
                    rawTokens.append((.functionName(normalized), leadingWS))
                    continue
                }

                // Boolean literal `TRUE` / `FALSE`
                let upper = word.uppercased()
                if upper == "TRUE" {
                    rawTokens.append((.boolean(true), leadingWS))
                    continue
                }
                if upper == "FALSE" {
                    rawTokens.append((.boolean(false), leadingWS))
                    continue
                }

                // Valid A1 cell reference (`A1`, `XFD1048576`)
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

                // Named range / LET variable identifier (normalize `_xlpm.`)
                let normIdent = ExcelNameNormalizer.normalizeIdentifier(word)
                rawTokens.append((.identifier(normIdent), leadingWS))
                continue
            }

            throw FormulaParseError.unexpectedCharacter(ch, position: i)
        }

        // Synthesize intersection tokens (` `) where whitespace separates two reference expressions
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
        // Support Unicode letters (e.g. Japanese sheet/named ranges `売上`, `消費税率`)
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
        while idx < chars.count && isIdentifierContinue(chars[idx]) {
            idx += 1
        }
        return idx
    }

    private static func scanQuotedSheetName(_ chars: [Character], from start: Int) throws -> (String, Int) {
        var idx = start + 1 // skip opening `'`
        var name = ""
        while idx < chars.count {
            if chars[idx] == "'" {
                if idx + 1 < chars.count && chars[idx + 1] == "'" {
                    name.append("'")
                    idx += 2
                } else {
                    idx += 1
                    return (name, idx)
                }
            } else {
                name.append(chars[idx])
                idx += 1
            }
        }
        throw FormulaParseError.unterminatedSheetQuote(position: start)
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
        while idx < chars.count && (isIdentifierContinue(chars[idx]) || chars[idx] == "$") {
            idx += 1
        }
        return idx
    }

    private static func matchesErrorLiteral(_ chars: [Character], from start: Int) -> Bool {
        scanErrorLiteral(chars, from: start) != nil
    }

    private static func scanErrorLiteral(_ chars: [Character], from start: Int) -> (ExcelError, Int)? {
        // Order longest prefixes first where prefixes overlap (`#NAME?` / `#N/A` / `#NULL!` / `#NUM!`)
        let candidates: [(String, ExcelError)] = [
            ("#GETTING_DATA", .gettingData),
            ("#DIV/0!", .div0),
            ("#VALUE!", .value),
            ("#SPILL!", .spill),
            ("#NAME?", .name),
            ("#NULL!", .null),
            ("#CALC!", .calc),
            ("#NUM!", .num),
            ("#REF!", .ref),
            ("#N/A", .na)
        ]
        let remaining = chars.count - start
        for (lit, err) in candidates where remaining >= lit.count {
            let slice = String(chars[start..<(start + lit.count)]).uppercased()
            if slice == lit {
                return (err, start + lit.count)
            }
        }
        return nil
    }

    private static func tryScanCellReference(_ chars: [Character], from start: Int) -> (FormulaToken, Int)? {
        var idx = start
        let count = chars.count
        var colAbs = false
        if idx < count && chars[idx] == "$" {
            colAbs = true
            idx += 1
        }
        let colStart = idx
        while idx < count && isASCIILetter(chars[idx]) {
            idx += 1
        }
        let colLen = idx - colStart
        guard colLen >= 1 && colLen <= 3 else { return nil }

        var rowAbs = false
        if idx < count && chars[idx] == "$" {
            rowAbs = true
            idx += 1
        }
        let rowStart = idx
        while idx < count && isASCIIDigit(chars[idx]) {
            idx += 1
        }
        guard idx > rowStart else { return nil }
        // Ensure token doesn't continue as an identifier or function call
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
        if idx < count && chars[idx] == "$" {
            startAbs = true
            idx += 1
        }
        let c1Start = idx
        while idx < count && isASCIILetter(chars[idx]) {
            idx += 1
        }
        let c1Len = idx - c1Start
        guard c1Len >= 1 && c1Len <= 3, idx < count && chars[idx] == ":" else { return nil }
        idx += 1 // consume `:`

        var endAbs = false
        if idx < count && chars[idx] == "$" {
            endAbs = true
            idx += 1
        }
        let c2Start = idx
        while idx < count && isASCIILetter(chars[idx]) {
            idx += 1
        }
        let c2Len = idx - c2Start
        guard c2Len >= 1 && c2Len <= 3 else { return nil }

        // Must NOT be followed by digits (which would be `A:B1` invalid or `Sheet1:Sheet2!A1`), `!`, `(`, or identifier chars
        if idx < count && (isIdentifierContinue(chars[idx]) || chars[idx] == "$" || chars[idx] == "!" || chars[idx] == "(" || chars[idx] == "[") {
            return nil
        }

        let s1 = String(chars[c1Start..<(c1Start + c1Len)])
        let s2 = String(chars[c2Start..<(c2Start + c2Len)])
        guard let col1 = CellAddress.columnIndex(from: s1[...]),
              let col2 = CellAddress.columnIndex(from: s2[...]) else {
            return nil
        }
        return (
            .columnRange(startColumn: col1, startAbsolute: startAbs, endColumn: col2, endAbsolute: endAbs),
            idx
        )
    }

    private static func tryScanRowRange(_ chars: [Character], from start: Int) -> (FormulaToken, Int)? {
        var idx = start
        let count = chars.count
        var startAbs = false
        if idx < count && chars[idx] == "$" {
            startAbs = true
            idx += 1
        }
        let r1Start = idx
        while idx < count && isASCIIDigit(chars[idx]) {
            idx += 1
        }
        guard idx > r1Start, chars[r1Start] != "0", idx < count && chars[idx] == ":" else { return nil }
        idx += 1 // consume `:`

        var endAbs = false
        if idx < count && chars[idx] == "$" {
            endAbs = true
            idx += 1
        }
        let r2Start = idx
        while idx < count && isASCIIDigit(chars[idx]) {
            idx += 1
        }
        guard idx > r2Start, chars[r2Start] != "0" else { return nil }

        // Must not be followed by `.` (float), `e`/`E`, `!` (numeric sheet name `'1:5'!` is quoted, unquoted `1:5!` rejected), or identifier letters
        if idx < count && (isIdentifierContinue(chars[idx]) || chars[idx] == "!") {
            return nil
        }

        guard let row1 = Int(String(chars[r1Start..<(r2Start - (endAbs ? 2 : 1))])),
              let row2 = Int(String(chars[r2Start..<idx])),
              row1 >= 1 && row1 <= CellAddress.maxRow,
              row2 >= 1 && row2 <= CellAddress.maxRow else {
            return nil
        }
        return (
            .rowRange(startRow: row1, startAbsolute: startAbs, endRow: row2, endAbsolute: endAbs),
            idx
        )
    }

    // Structured Reference Scanner:
    // Handles:
    // - `Table1[Amount]`
    // - `Table1[[#This Row],[Price]]`
    // - `Table1[[#Headers],[Col1]:[Col2]]`
    // - `Table1[#All]`, `Table1[#Totals]`, `Table1[#Data]`, `Table1[#Headers]`
    // - `Table1[@Amount]`, `Table1[@[Unit Price]]`, `[@Amount]`, `Table1[]`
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
            // `'` escapes `[`, `]`, `'`, `#`, `@` inside structured references
            if c == "'" && idx + 1 < count {
                bodyChars.append(c)
                bodyChars.append(chars[idx + 1])
                idx += 2
                continue
            }
            if c == "[" {
                if depth > 0 { bodyChars.append(c) }
                depth += 1
                idx += 1
            } else if c == "]" {
                depth -= 1
                idx += 1
                if depth == 0 {
                    let parsed = parseStructuredBody(String(bodyChars), tableName: tableName)
                    return (parsed, idx)
                }
                bodyChars.append(c)
            } else {
                bodyChars.append(c)
                idx += 1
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
                out.append(chars[i + 1])
                i += 2
            } else {
                out.append(chars[i])
                i += 1
            }
        }
        return out
    }

    private static func parseStructuredBody(_ rawBody: String, tableName: String?) -> StructuredReference {
        let trimmed = rawBody.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            return StructuredReference(tableName: tableName, items: [.data], startColumn: nil, endColumn: nil)
        }

        // Shorthand `@`: `[@]`, `[@Amount]`, `[@[Unit Price]]`, `[@[Col1]:[Col2]]`
        if trimmed.hasPrefix("@") {
            let afterAt = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            if afterAt.isEmpty {
                return StructuredReference(tableName: tableName, items: [.thisRow], startColumn: nil, endColumn: nil)
            }
            let (col1, col2) = parseColumnSpan(afterAt)
            return StructuredReference(tableName: tableName, items: [.thisRow], startColumn: col1, endColumn: col2)
        }

        // If body does not contain nested `[...]`, it's either a single item `#All` or a single column `Amount`
        if !trimmed.contains("[") {
            let unescaped = unescapeStructuredToken(trimmed)
            if let spec = StructuredReference.ItemSpecifier(rawValue: unescaped.uppercased()) {
                return StructuredReference(tableName: tableName, items: [spec], startColumn: nil, endColumn: nil)
            }
            return StructuredReference(tableName: tableName, items: [], startColumn: unescaped, endColumn: unescaped)
        }

        // Split top-level comma-separated segments inside outer `[...]`, e.g. `[#This Row], [Price]` or `[#Headers], [Col1]:[Col2]`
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
                if startCol == nil {
                    startCol = c1
                    endCol = c2
                } else if let c2 {
                    endCol = c2
                }
            }
        }

        return StructuredReference(
            tableName: tableName,
            items: items,
            startColumn: startCol,
            endColumn: endCol
        )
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
        // Verify opening `[` matches the final `]` rather than `[Col1]:[Col2]`
        let chars = Array(s)
        var depth = 0
        for idx in 0..<chars.count {
            if chars[idx] == "'" {
                continue
            }
            if chars[idx] == "[" { depth += 1 }
            if chars[idx] == "]" {
                depth -= 1
                if depth == 0 && idx < chars.count - 1 {
                    return s
                }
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
                current.append(c)
                current.append(chars[i + 1])
                i += 2
                continue
            }
            if c == "[" {
                depth += 1
                current.append(c)
            } else if c == "]" {
                depth = max(0, depth - 1)
                current.append(c)
            } else if c == delimiter && depth == 0 {
                parts.append(String(current))
                current.removeAll(keepingCapacity: true)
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

    // Precedence hierarchy (binding powers):
    // 1. Spill postfix `#`        : lBP = 100
    // 2. Range `:`                : lBP = 90, rBP = 91
    // 3. Intersection ` `         : lBP = 80, rBP = 81
    // 4. Union `,` (in parens/ref): lBP = 70, rBP = 71
    // 5. Unary `-` / `+`          : prefix rBP = 60  (Higher than `^` so `-2^2 == (-2)^2 == 4`, while `2^-2 == 2^(-2) == 0.25`)
    // 6. Percent postfix `%`      : lBP = 55
    // 7. Exponentiation `^`       : lBP = 50, rBP = 51
    // 8. Multiply/Divide `*` `/`  : lBP = 40, rBP = 41
    // 9. Add/Subtract `+` `-`     : lBP = 30, rBP = 31
    // 10. Concat `&`              : lBP = 20, rBP = 21
    // 11. Comparisons `=` `<>` .. : lBP = 10, rBP = 11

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

            // Postfix operators (including immediate LAMBDA/expression invocation `expr(args)`)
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

            // Infix operators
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
            case .error(.ref):
                return .error(.ref)
            default:
                throw FormulaParseError.unexpectedToken(String(describing: nextTok))
            }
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
        case .number(let n):
            return .number(n)
        case .string(let s):
            return .string(s)
        case .boolean(let b):
            return .boolean(b)
        case .error(let e):
            return .error(e)
        case .plus:
            let inner = try parseArrayElement(&stream)
            if case .number(let n) = inner {
                return .number(n)
            }
            throw FormulaParseError.invalidArrayLiteral("Unary '+' in array literal requires a numeric literal.")
        case .minus:
            let inner = try parseArrayElement(&stream)
            if case .number(let n) = inner {
                return .number(-n)
            }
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
        case .colon:
            return (.range, 90, 91)
        case .intersect:
            return (.intersect, 80, 81)
        case .comma where allowUnionComma:
            return (.union, 70, 71)
        case .caret:
            return (.power, 50, 51)
        case .star:
            return (.multiply, 40, 41)
        case .slash:
            return (.divide, 40, 41)
        case .plus:
            return (.add, 30, 31)
        case .minus:
            return (.subtract, 30, 31)
        case .ampersand:
            return (.concat, 20, 21)
        case .equal:
            return (.equal, 10, 11)
        case .notEqual:
            return (.notEqual, 10, 11)
        case .lessThan:
            return (.lessThan, 10, 11)
        case .lessOrEqual:
            return (.lessOrEqual, 10, 11)
        case .greaterThan:
            return (.greaterThan, 10, 11)
        case .greaterOrEqual:
            return (.greaterOrEqual, 10, 11)
        default:
            return nil
        }
    }

    // Propagate sheet qualifier from LHS to unqualified RHS across `:` (`Sheet1!A1:B5` -> both on `Sheet1`)
    private func mergeRangeSheetQualification(
        op: FormulaBinaryOperator,
        lhs: FormulaAST,
        rhs: FormulaAST
    ) -> FormulaAST {
        guard op == .range else {
            return .binary(op, lhs, rhs)
        }
        let lhsSheet: SheetQualifier?
        switch lhs {
        case .cell(let s, _, _, _): lhsSheet = s
        case .columnRange(let s, _, _, _, _): lhsSheet = s
        case .rowRange(let s, _, _, _, _): lhsSheet = s
        case .named(let s, _): lhsSheet = s
        default: lhsSheet = nil
        }

        guard let sheet = lhsSheet else {
            return .binary(.range, lhs, rhs)
        }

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
