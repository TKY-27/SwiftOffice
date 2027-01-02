import Foundation

// MARK: - Formula Token

/// Large cases are boxed, because the parser holds several tokens in every level of its recursion.
package enum FormulaToken: Equatable, Sendable {
    case number(Double)
    case string(String)
    case boolean(Bool)
    case error(ExcelError)
    indirect case sheetPrefix(SheetQualifier)
    case cellRef(address: CellAddress, isColumnAbsolute: Bool, isRowAbsolute: Bool)
    indirect case columnRange(startColumn: Int, startAbsolute: Bool, endColumn: Int, endAbsolute: Bool)
    indirect case rowRange(startRow: Int, startAbsolute: Bool, endRow: Int, endAbsolute: Bool)
    case functionName(String)
    case identifier(String)
    indirect case structuredRef(StructuredReference)
    /// Whole columns or rows such as `A:.B`.
    indirect case trimmedRange(TrimmedEdges, FormulaToken)
    case leftParen, rightParen, leftBrace, rightBrace, semicolon, comma, colon, trimmedColon(TrimmedEdges)
    case intersect, spillHash, atSign, percent, caret, star, slash, plus, minus, ampersand
    case equal, notEqual, lessThan, lessOrEqual, greaterThan, greaterOrEqual, eof

    var canEndReference: Bool {
        switch self {
        case .cellRef, .columnRange, .rowRange, .trimmedRange, .identifier, .structuredRef, .spillHash, .rightParen: return true
        default: return false
        }
    }

    var canStartReference: Bool {
        switch self {
        case .functionName, .sheetPrefix, .cellRef, .columnRange, .rowRange, .trimmedRange, .identifier, .structuredRef, .leftParen,
             .atSign: return true
        default: return false
        }
    }
}

// MARK: - Lexer

package struct FormulaLexer: Sendable {
    package init() {}

    package func tokenize(_ formula: String) throws -> [FormulaToken] {
        let chars = Array(formula), count = chars.count
        var i = 0
        while i < count && chars[i].isWhitespace { i += 1 }
        if i < count && chars[i] == "=" { i += 1 }

        var rawTokens: [(token: FormulaToken, hadLeadingWhitespace: Bool)] = []
        var sawWhitespace = false, braceDepth = 0

        while i < count {
            if chars[i].isWhitespace { sawWhitespace = true; i += 1; continue }
            let leadingWS = sawWhitespace
            sawWhitespace = false
            let prevCanEndRef = rawTokens.last?.token.canEndReference ?? false
            let (tok, nextIdx) = try Self.scanNextToken(
                chars, from: i, braceDepth: &braceDepth, prevCanEndRef: prevCanEndRef, leadingWS: leadingWS
            )
            rawTokens.append((tok, leadingWS))
            i = nextIdx
        }

        var finalTokens: [FormulaToken] = []
        finalTokens.reserveCapacity(rawTokens.count + 2)
        for entry in rawTokens {
            if entry.hadLeadingWhitespace, let prev = finalTokens.last,
               prev.canEndReference && entry.token.canStartReference {
                finalTokens.append(.intersect)
            }
            finalTokens.append(entry.token)
        }
        finalTokens.append(.eof)
        return finalTokens
    }

    static func scanNextToken(
        _ chars: [Character], from i: Int, braceDepth: inout Int, prevCanEndRef: Bool, leadingWS: Bool
    ) throws -> (FormulaToken, Int) {
        let ch = chars[i], count = chars.count
        switch ch {
        case "\"": return try scanStringLiteral(chars, from: i)
        case "'": return try scanQuotedSheetToken(chars, from: i)
        case "[": return try scanBracketToken(chars, from: i, braceDepth: braceDepth)
        case "#":
            return try scanHashToken(
                chars, from: i, braceDepth: braceDepth, prevCanEndRef: prevCanEndRef, leadingWS: leadingWS
            )
        case "@" where braceDepth == 0: return (.atSign, i + 1)
        default: break
        }

        if braceDepth == 0 {
            if let hit = tryScanRowRange(chars, from: i) { return hit }
            if let hit = tryScanColumnRange(chars, from: i) { return hit }
            if ch == "$" {
                if let hit = tryScanCellReference(chars, from: i) { return hit }
                throw FormulaParseError.unexpectedCharacter(ch, position: i)
            }
        }

        if braceDepth == 0, let (edges, next) = scanRangeColon(chars, from: i), let edges { return (.trimmedColon(edges), next) }
        if isASCIIDigit(ch) || (ch == "." && i + 1 < count && isASCIIDigit(chars[i + 1])) {
            return try scanNumberLiteral(chars, from: i)
        }
        if let hit = tryScanPunctuationOrOperator(chars, from: i, braceDepth: &braceDepth) {
            return hit
        }
        if isIdentifierStart(ch) {
            return try scanIdentifierWordToken(chars, from: i, braceDepth: braceDepth)
        }
        throw FormulaParseError.unexpectedCharacter(ch, position: i)
    }

    private static func scanStringLiteral(_ chars: [Character], from startPos: Int) throws -> (FormulaToken, Int) {
        var i = startPos + 1, buf = ""
        while i < chars.count {
            if chars[i] == "\"" {
                if i + 1 < chars.count && chars[i + 1] == "\"" {
                    buf.append("\""); i += 2
                } else {
                    return (.string(buf), i + 1)
                }
            } else {
                buf.append(chars[i]); i += 1
            }
        }
        throw FormulaParseError.unterminatedString(position: startPos)
    }

    private static func scanQuotedSheetToken(_ chars: [Character], from startPos: Int) throws -> (FormulaToken, Int) {
        let count = chars.count
        let (firstSheet, idx) = try scanQuotedSheetName(chars, from: startPos)
        if idx < count && chars[idx] == ":" && idx + 1 < count && chars[idx + 1] == "'" {
            let (secondSheet, afterSecond) = try scanQuotedSheetName(chars, from: idx + 1)
            guard afterSecond < count && chars[afterSecond] == "!" else {
                throw FormulaParseError.unterminatedSheetQuote(position: startPos)
            }
            return (.sheetPrefix(.range(start: firstSheet, end: secondSheet)), afterSecond + 1)
        }
        guard idx < count && chars[idx] == "!" else {
            throw FormulaParseError.unterminatedSheetQuote(position: startPos)
        }
        if let (rangeStart, rangeEnd) = splitQuoted3DSheetRange(firstSheet) {
            return (.sheetPrefix(.range(start: rangeStart, end: rangeEnd)), idx + 1)
        }
        return (.sheetPrefix(.single(firstSheet)), idx + 1)
    }

    private static func scanBracketToken(
        _ chars: [Character], from start: Int, braceDepth: Int
    ) throws -> (FormulaToken, Int) {
        if braceDepth == 0, let (extQual, afterBang) = tryScanExternalWorkbookSheetPrefix(chars, from: start) {
            return (.sheetPrefix(extQual), afterBang)
        }
        let (sref, nextIdx) = try scanStructuredReference(chars, from: start, tableName: nil)
        return (.structuredRef(sref), nextIdx)
    }

    private static func scanHashToken(
        _ chars: [Character], from start: Int, braceDepth: Int, prevCanEndRef: Bool, leadingWS: Bool
    ) throws -> (FormulaToken, Int) {
        let prevCanSpill = (braceDepth == 0) && prevCanEndRef && !leadingWS
        if prevCanSpill && scanErrorLiteral(chars, from: start) == nil {
            return (.spillHash, start + 1)
        }
        if let (err, nextIdx) = scanErrorLiteral(chars, from: start) {
            return (.error(err), nextIdx)
        }
        if prevCanSpill { return (.spillHash, start + 1) }
        let snippet = String(chars[start..<min(chars.count, start + 14)])
        throw FormulaParseError.invalidErrorLiteral(snippet, position: start)
    }

    private static func scanNumberLiteral(_ chars: [Character], from startPos: Int) throws -> (FormulaToken, Int) {
        let count = chars.count
        var i = startPos
        while i < count && isASCIIDigit(chars[i]) { i += 1 }
        if i < count && chars[i] == "." {
            i += 1
            while i < count && isASCIIDigit(chars[i]) { i += 1 }
        }
        if i < count && (chars[i] == "e" || chars[i] == "E") {
            let expCheck = i + 1
            if expCheck < count && (chars[expCheck] == "+" || chars[expCheck] == "-"),
               expCheck + 1 < count && isASCIIDigit(chars[expCheck + 1]) {
                i = expCheck + 1
                while i < count && isASCIIDigit(chars[i]) { i += 1 }
            } else if expCheck < count && isASCIIDigit(chars[expCheck]) {
                i = expCheck
                while i < count && isASCIIDigit(chars[i]) { i += 1 }
            }
        }
        // Excel keeps the first 15 significant digits of a typed literal, before binary conversion.
        var literal = chars[startPos..<i]
        if literal.count > 15 {
            var digits = 0
            for index in literal.indices {
                let ch = literal[index]
                if ch == "e" || ch == "E" { break }
                if ch == "." || (ch == "0" && digits == 0) { continue }
                digits += 1
                if digits > 15 { literal[index] = "0" }
            }
        }
        let numStr = String(literal)
        guard let value = Double(numStr), value.isFinite else {
            throw FormulaParseError.invalidNumberLiteral(numStr, position: startPos)
        }
        return (.number(value), i)
    }

    private static let singleCharTokens: [Character: FormulaToken] = [
        "(": .leftParen, ")": .rightParen, ";": .semicolon, ",": .comma, ":": .colon,
        "%": .percent, "^": .caret, "*": .star, "/": .slash, "+": .plus, "-": .minus,
        "&": .ampersand, "=": .equal
    ]

    private static func tryScanPunctuationOrOperator(
        _ chars: [Character], from i: Int, braceDepth: inout Int
    ) -> (FormulaToken, Int)? {
        let ch = chars[i], count = chars.count
        if let single = singleCharTokens[ch] { return (single, i + 1) }
        switch ch {
        case "{": braceDepth += 1; return (.leftBrace, i + 1)
        case "}": braceDepth = max(0, braceDepth - 1); return (.rightBrace, i + 1)
        case "<":
            if i + 1 < count && chars[i + 1] == ">" { return (.notEqual, i + 2) }
            if i + 1 < count && chars[i + 1] == "=" { return (.lessOrEqual, i + 2) }
            return (.lessThan, i + 1)
        case ">":
            if i + 1 < count && chars[i + 1] == "=" { return (.greaterOrEqual, i + 2) }
            return (.greaterThan, i + 1)
        default: return nil
        }
    }

    private static func scanIdentifierWordToken(
        _ chars: [Character], from start: Int, braceDepth: Int
    ) throws -> (FormulaToken, Int) {
        let count = chars.count
        if braceDepth == 0, let (sheetQual, afterBang) = tryScanUnquotedSheetPrefix(chars, from: start) {
            return (.sheetPrefix(sheetQual), afterBang)
        }
        let idEnd = scanIdentifierEnd(chars, from: start)
        if braceDepth == 0 && idEnd < count && chars[idEnd] == "$",
           let hit = tryScanCellReference(chars, from: start) {
            return hit
        }
        let word = String(chars[start..<idEnd])
        if braceDepth == 0 && idEnd < count && chars[idEnd] == "[" {
            let normTable = ExcelNameNormalizer.normalizeIdentifier(word)
            let (sref, nextIdx) = try scanStructuredReference(chars, from: idEnd, tableName: normTable)
            return (.structuredRef(sref), nextIdx)
        }
        if braceDepth == 0 && idEnd < count && chars[idEnd] == "(" {
            return (.functionName(ExcelNameNormalizer.normalizeFunctionName(word)), idEnd)
        }
        let upper = word.uppercased()
        if upper == "TRUE" { return (.boolean(true), idEnd) }
        if upper == "FALSE" { return (.boolean(false), idEnd) }
        var afterWS = idEnd
        if braceDepth == 0 {
            while afterWS < count && (chars[afterWS] == " " || chars[afterWS] == "\t") { afterWS += 1 }
            if afterWS > idEnd && afterWS < count && chars[afterWS] == "(" &&
               ExcelNameNormalizer.normalizeFunctionName(word) == "LOG10" {
                return (.functionName("LOG10"), afterWS)
            }
        }
        if braceDepth == 0, let parsed = CellAddress.parseA1Cell(word) {
            return (
                .cellRef(address: parsed.address, isColumnAbsolute: parsed.isColumnAbsolute, isRowAbsolute: parsed.isRowAbsolute),
                idEnd
            )
        }
        if braceDepth == 0 && afterWS > idEnd && afterWS < count && chars[afterWS] == "(" {
            return (.functionName(ExcelNameNormalizer.normalizeFunctionName(word)), afterWS)
        }
        return (.identifier(ExcelNameNormalizer.normalizeIdentifier(word)), idEnd)
    }

    // MARK: - Lexer Scanning Helpers

    private static func splitQuoted3DSheetRange(_ text: String) -> (String, String)? {
        let chars = Array(text)
        var bracketDepth = 0, colonPos: Int?
        for idx in chars.indices {
            if chars[idx] == "[" {
                bracketDepth += 1
            } else if chars[idx] == "]" {
                bracketDepth = max(0, bracketDepth - 1)
            } else if chars[idx] == ":" && bracketDepth == 0 {
                if colonPos != nil { return nil }
                colonPos = idx
            }
        }
        guard let pos = colonPos, pos > 0 && pos + 1 < chars.count else { return nil }
        return (String(chars[..<pos]), String(chars[(pos + 1)...]))
    }

    private static func isASCIIDigit(_ ch: Character) -> Bool {
        guard let a = ch.asciiValue else { return false }
        return a >= 48 && a <= 57
    }

    private static func isASCIILetter(_ ch: Character) -> Bool {
        guard let a = ch.asciiValue else { return false }
        return (a >= 65 && a <= 90) || (a >= 97 && a <= 122)
    }

    private static func isIdentifierStart(_ ch: Character) -> Bool {
        ch == "_" || ch == "\\" || isASCIILetter(ch) || ch.isLetter
    }

    private static func isIdentifierContinue(_ ch: Character) -> Bool {
        isIdentifierStart(ch) || isASCIIDigit(ch) || ch == "." || ch == "?" || ch.isNumber
    }

    private static func scanIdentifierEnd(_ chars: [Character], from start: Int) -> Int {
        var idx = start
        while idx < chars.count && isIdentifierContinue(chars[idx]) && !isTrimmingDot(chars, at: idx) { idx += 1 }
        return idx
    }

    /// The dot in front of the colon in `A1.:A9`.
    private static func isTrimmingDot(_ chars: [Character], at idx: Int) -> Bool {
        idx + 1 < chars.count && chars[idx] == "." && chars[idx + 1] == ":"
    }

    /// The colon between two references, with a dot on each side that is trimmed.
    private static func scanRangeColon(_ chars: [Character], from start: Int) -> (edges: TrimmedEdges?, next: Int)? {
        let isLeading = isTrimmingDot(chars, at: start)
        let colon = isLeading ? start + 1 : start
        guard colon < chars.count, chars[colon] == ":" else { return nil }
        guard colon + 1 < chars.count, chars[colon + 1] == "." else { return (isLeading ? .leading : nil, colon + 1) }
        return (isLeading ? .all : .trailing, colon + 2)
    }

    private static func scanQuotedSheetName(_ chars: [Character], from start: Int) throws -> (String, Int) {
        var idx = start + 1, name = ""
        while idx < chars.count {
            if chars[idx] == "'" {
                if idx + 1 < chars.count && chars[idx + 1] == "'" {
                    name.append("'"); idx += 2
                } else {
                    return (name, idx + 1)
                }
            } else {
                name.append(chars[idx]); idx += 1
            }
        }
        throw FormulaParseError.unterminatedSheetQuote(position: start)
    }

    private static func tryScanExternalWorkbookSheetPrefix(_ chars: [Character], from start: Int) -> (SheetQualifier, Int)? {
        guard start < chars.count && chars[start] == "[" else { return nil }
        var idx = start + 1
        while idx < chars.count && chars[idx] != "]" && chars[idx] != "[" { idx += 1 }
        guard idx < chars.count && chars[idx] == "]" else { return nil }
        idx += 1
        let sheetStart = idx, sheetEnd = scanSheetNameToken(chars, from: sheetStart)
        guard sheetEnd < chars.count, chars[sheetEnd] == "!" else { return nil }
        if sheetEnd == sheetStart {
            let book = chars[(start + 1)..<(idx - 1)]
            guard !book.isEmpty, book.allSatisfy(isASCIIDigit) else { return nil }
        }
        return (.single(String(chars[start..<sheetEnd])), sheetEnd + 1)
    }

    private static func tryScanUnquotedSheetPrefix(_ chars: [Character], from start: Int) -> (SheetQualifier, Int)? {
        let firstEnd = scanSheetNameToken(chars, from: start)
        guard firstEnd > start, firstEnd < chars.count else { return nil }
        let firstName = String(chars[start..<firstEnd])
        if chars[firstEnd] == "!" { return (.single(firstName), firstEnd + 1) }
        if chars[firstEnd] == ":" && firstEnd + 1 < chars.count && isIdentifierStart(chars[firstEnd + 1]) {
            let secondStart = firstEnd + 1, secondEnd = scanSheetNameToken(chars, from: secondStart)
            if secondEnd > secondStart && secondEnd < chars.count && chars[secondEnd] == "!" {
                return (.range(start: firstName, end: String(chars[secondStart..<secondEnd])), secondEnd + 1)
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
        (Array("#GETTING_DATA".utf8), .gettingData), (Array("#CONNECT!".utf8), .connect),
        (Array("#BLOCKED!".utf8), .blocked), (Array("#UNKNOWN!".utf8), .unknown),
        (Array("#PYTHON!".utf8), .python), (Array("#DIV/0!".utf8), .div0),
        (Array("#VALUE!".utf8), .value), (Array("#SPILL!".utf8), .spill),
        (Array("#FIELD!".utf8), .field), (Array("#NAME?".utf8), .name),
        (Array("#NULL!".utf8), .null), (Array("#CALC!".utf8), .calc),
        (Array("#NUM!".utf8), .num), (Array("#REF!".utf8), .ref), (Array("#N/A".utf8), .na)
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
        var idx = start, colAbs = false, rowAbs = false
        let count = chars.count
        if idx < count && chars[idx] == "$" { colAbs = true; idx += 1 }
        let colStart = idx
        while idx < count && isASCIILetter(chars[idx]) { idx += 1 }
        let colLen = idx - colStart
        guard colLen >= 1 && colLen <= 3 else { return nil }
        if idx < count && chars[idx] == "$" { rowAbs = true; idx += 1 }
        let rowStart = idx
        while idx < count && isASCIIDigit(chars[idx]) { idx += 1 }
        guard idx > rowStart, chars[rowStart] != "0" else { return nil }
        if idx < count, !isTrimmingDot(chars, at: idx),
           isIdentifierContinue(chars[idx]) || chars[idx] == "(" || chars[idx] == "[" || chars[idx] == "!" {
            return nil
        }
        let colStr = String(chars[colStart..<(colStart + colLen)])
        guard let col = CellAddress.columnIndex(from: colStr[...]),
              let row = Int(String(chars[rowStart..<idx])),
              row >= 1 && row <= CellAddress.maxRow else { return nil }
        return (.cellRef(address: CellAddress(uncheckedRow: row, column: col), isColumnAbsolute: colAbs, isRowAbsolute: rowAbs), idx)
    }

    private static func tryScanColumnRange(_ chars: [Character], from start: Int) -> (FormulaToken, Int)? {
        var idx = start, startAbs = false, endAbs = false
        let count = chars.count
        if idx < count && chars[idx] == "$" { startAbs = true; idx += 1 }
        let c1Start = idx
        while idx < count && isASCIILetter(chars[idx]) { idx += 1 }
        let c1Len = idx - c1Start
        guard c1Len >= 1 && c1Len <= 3, let (edges, afterColon) = scanRangeColon(chars, from: idx) else { return nil }
        idx = afterColon
        if idx < count && chars[idx] == "$" { endAbs = true; idx += 1 }
        let c2Start = idx
        while idx < count && isASCIILetter(chars[idx]) { idx += 1 }
        let c2Len = idx - c2Start
        guard c2Len >= 1 && c2Len <= 3 else { return nil }
        if idx < count && (
            isIdentifierContinue(chars[idx]) || chars[idx] == "$" ||
            chars[idx] == "!" || chars[idx] == "(" || chars[idx] == "["
        ) { return nil }
        let s1 = String(chars[c1Start..<(c1Start + c1Len)]), s2 = String(chars[c2Start..<(c2Start + c2Len)])
        guard let col1 = CellAddress.columnIndex(from: s1[...]),
              let col2 = CellAddress.columnIndex(from: s2[...]) else { return nil }
        let range = FormulaToken.columnRange(startColumn: col1, startAbsolute: startAbs, endColumn: col2, endAbsolute: endAbs)
        return (edges.map { .trimmedRange($0, range) } ?? range, idx)
    }

    private static func tryScanRowRange(_ chars: [Character], from start: Int) -> (FormulaToken, Int)? {
        var idx = start, startAbs = false, endAbs = false
        let count = chars.count
        if idx < count && chars[idx] == "$" { startAbs = true; idx += 1 }
        let r1Start = idx
        while idx < count && isASCIIDigit(chars[idx]) { idx += 1 }
        let r1End = idx
        guard r1End > r1Start, chars[r1Start] != "0", let (edges, afterColon) = scanRangeColon(chars, from: idx) else { return nil }
        idx = afterColon
        if idx < count && chars[idx] == "$" { endAbs = true; idx += 1 }
        let r2Start = idx
        while idx < count && isASCIIDigit(chars[idx]) { idx += 1 }
        guard idx > r2Start, chars[r2Start] != "0" else { return nil }
        if idx < count && (isIdentifierContinue(chars[idx]) || chars[idx] == "!") { return nil }
        guard let row1 = Int(String(chars[r1Start..<r1End])),
              let row2 = Int(String(chars[r2Start..<idx])),
              row1 >= 1 && row1 <= CellAddress.maxRow,
              row2 >= 1 && row2 <= CellAddress.maxRow else { return nil }
        let range = FormulaToken.rowRange(startRow: row1, startAbsolute: startAbs, endRow: row2, endAbsolute: endAbs)
        return (edges.map { .trimmedRange($0, range) } ?? range, idx)
    }

    private static func scanStructuredReference(
        _ chars: [Character], from start: Int, tableName: String?
    ) throws -> (StructuredReference, Int) {
        var idx = start, depth = 0, bodyChars: [Character] = []
        let count = chars.count
        guard idx < count && chars[idx] == "[" else {
            throw FormulaParseError.unterminatedStructuredReference(position: start)
        }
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
                    return (StructuredReference.parseLexicalBody(String(bodyChars), tableName: tableName), idx)
                }
                bodyChars.append(c)
            } else {
                bodyChars.append(c); idx += 1
            }
        }
        throw FormulaParseError.unterminatedStructuredReference(position: start)
    }
}

// MARK: - Pratt Parser

package struct FormulaParser: Sendable {
    /// Excel allows 64 nested functions. Parentheses and signs also count here.
    static let maxNesting = 256

    package init() {}

    package func parse(_ formula: String) throws -> FormulaAST {
        try parseExpression(formula, forEngine: false).ast
    }

    /// The engine also has to know the functions, and which sums are the last step. So has the writer of files.
    func parseExpression(_ formula: String, forEngine: Bool) throws -> ParsedExpression {
        let tokens = try FormulaLexer().tokenize(formula)
        if tokens.count == 1 && tokens[0] == .eof { throw FormulaParseError.emptyFormula }
        var stream = TokenStream(tokens: tokens, marksFinalSums: forEngine)
        let ast = try parseExpression(&stream, minBP: 0, allowUnionComma: true)
        guard stream.peek() == .eof else {
            throw FormulaParseError.unexpectedToken(String(describing: stream.peek()))
        }
        var functions: [String: FunctionDomain] = [:]
        if forEngine {
            for case .functionName(let name) in tokens where functions[name] == nil {
                functions[name] = FunctionDomain(name)
            }
        }
        return ParsedExpression(ast: stream.markingFinalSum(ast), functions: functions)
    }

    private struct TokenStream {
        let tokens: [FormulaToken]
        let marksFinalSums: Bool
        var index: Int = 0
        var nesting = 0
        /// Whether the expression that was read last ends with `+` or `-` outside of parentheses.
        var endsWithSum = false

        func markingFinalSum(_ ast: FormulaAST) -> FormulaAST { marksFinalSums && endsWithSum ? .finalSum(ast) : ast }

        func peek() -> FormulaToken { index < tokens.count ? tokens[index] : .eof }
        mutating func advance() -> FormulaToken {
            let tok = peek()
            if index < tokens.count { index += 1 }
            return tok
        }
    }

    private func parseExpression(_ stream: inout TokenStream, minBP: Int, allowUnionComma: Bool) throws -> FormulaAST {
        stream.nesting += 1
        defer { stream.nesting -= 1 }
        guard stream.nesting <= Self.maxNesting else { throw FormulaParseError.nestedTooDeeply }
        var lhs = try parsePrefix(&stream, allowUnionComma: allowUnionComma)
        var postfixCount = 0, operatorCount = 0
        // Kept apart until the end, because adding to the array inside `lhs` would copy it.
        var links: [FormulaChainLink] = []
        var endsWithSum = false
        while true {
            let tok = stream.peek()
            if case .trimmedColon(let edges) = tok {
                guard links.isEmpty else { throw FormulaParseError.unexpectedToken(edges.symbol) }
                lhs = try parseTrimmedRange(&stream, from: lhs, edges: edges)
                continue
            }
            if let postBP = postfixBindingPower(for: tok) {
                if postBP < minBP { break }
                postfixCount += 1
                guard postfixCount <= Self.maxNesting else { throw FormulaParseError.nestedTooDeeply }
                endsWithSum = false
                if !links.isEmpty {
                    lhs = .chain(lhs, links)
                    links = []
                }
                switch tok {
                case .leftParen: lhs = .invocation(callee: lhs, arguments: try parseCallArguments(&stream))
                case .spillHash: _ = stream.advance(); lhs = .spillRange(lhs)
                case .percent: _ = stream.advance(); lhs = .percent(lhs)
                default: _ = stream.advance()
                }
                continue
            }
            guard let (op, lBP, rBP) = infixBindingPower(for: tok, allowUnionComma: allowUnionComma),
                  lBP >= minBP else { break }
            _ = stream.advance()
            let rhs = try parseExpression(&stream, minBP: rBP, allowUnionComma: allowUnionComma)
            operatorCount += 1
            endsWithSum = op == .add || op == .subtract
            if operatorCount > 1 {
                links.append(FormulaChainLink(op: op, rhs: rhs))
            } else {
                lhs = mergeRangeSheetQualification(op: op, lhs: lhs, rhs: rhs)
            }
        }
        stream.endsWithSum = endsWithSum
        return links.isEmpty ? lhs : .chain(lhs, links)
    }

    /// Excel accepts only cells around `.:`, `:.` and `.:.`, and whole columns or rows, which are one token.
    private func parseTrimmedRange(
        _ stream: inout TokenStream, from start: FormulaAST, edges: TrimmedEdges
    ) throws -> FormulaAST {
        _ = stream.advance()
        let end = try parsePrefix(&stream, allowUnionComma: false)
        guard case .cell = start, case .cell = end else { throw FormulaParseError.unexpectedToken(edges.symbol) }
        return .functionCall(name: edges.rawValue, arguments: [mergeRangeSheetQualification(op: .range, lhs: start, rhs: end)])
    }

    /// Kept small for the same reason: only the cases that nest are here.
    private func parsePrefix(_ stream: inout TokenStream, allowUnionComma: Bool) throws -> FormulaAST {
        if let operand = Self.operand(for: stream.peek()) {
            _ = stream.advance()
            return operand
        }
        switch stream.advance() {
        case .sheetPrefix(let sheetQual): return try parseSheetQualifiedTarget(&stream, sheetQual: sheetQual)
        case .atSign:
            return .implicitIntersection(try parseExpression(&stream, minBP: 75, allowUnionComma: allowUnionComma))
        case .plus:
            return .unary(.plus, try parseExpression(&stream, minBP: 60, allowUnionComma: allowUnionComma))
        case .minus:
            return .unary(.minus, try parseExpression(&stream, minBP: 60, allowUnionComma: allowUnionComma))
        case .leftParen:
            let inner = try parseExpression(&stream, minBP: 0, allowUnionComma: true)
            try expectRightParen(stream.advance())
            return inner
        case .leftBrace: return try parseArrayLiteral(&stream)
        case .functionName(let name): return try parseFunctionCall(name, &stream)
        case let other: throw FormulaParseError.unexpectedToken(String(describing: other))
        }
    }

    private func parseFunctionCall(_ name: String, _ stream: inout TokenStream) throws -> FormulaAST {
        var arguments = try parseCallArguments(&stream)
        // The body of a function is a formula of its own.
        if name == "LAMBDA", let body = arguments.last, body != .omitted {
            arguments[arguments.count - 1] = stream.markingFinalSum(body)
        }
        return .functionCall(name: name, arguments: arguments)
    }

    private func expectRightParen(_ token: FormulaToken) throws {
        guard token == .rightParen else {
            throw FormulaParseError.expectedToken(")", got: String(describing: token))
        }
    }

    private static func operand(for token: FormulaToken) -> FormulaAST? {
        switch token {
        case .number(let n): return .number(n)
        case .string(let s): return .string(s)
        case .boolean(let b): return .boolean(b)
        case .error(let e): return .error(e)
        case .cellRef(let addr, let colAbs, let rowAbs):
            return .cell(sheet: nil, address: addr, isColumnAbsolute: colAbs, isRowAbsolute: rowAbs)
        case .columnRange(let c1, let a1, let c2, let a2):
            return .columnRange(sheet: nil, startColumn: c1, startAbsolute: a1, endColumn: c2, endAbsolute: a2)
        case .rowRange(let r1, let a1, let r2, let a2):
            return .rowRange(sheet: nil, startRow: r1, startAbsolute: a1, endRow: r2, endAbsolute: a2)
        case .trimmedRange(let edges, let range):
            return operand(for: range).map { .functionCall(name: edges.rawValue, arguments: [$0]) }
        case .identifier(let ident): return .named(sheet: nil, name: ident)
        case .structuredRef(let sref): return .structuredReference(sref)
        default: return nil
        }
    }

    private func parseSheetQualifiedTarget(_ stream: inout TokenStream, sheetQual: SheetQualifier) throws -> FormulaAST {
        let nextTok = stream.advance()
        guard case .trimmedRange(let edges, let range) = nextTok else {
            return try parseSheetQualifiedTarget(nextTok, &stream, sheetQual: sheetQual)
        }
        let target = try parseSheetQualifiedTarget(range, &stream, sheetQual: sheetQual)
        return .functionCall(name: edges.rawValue, arguments: [target])
    }

    private func parseSheetQualifiedTarget(
        _ nextTok: FormulaToken, _ stream: inout TokenStream, sheetQual: SheetQualifier
    ) throws -> FormulaAST {
        switch nextTok {
        case .cellRef(let addr, let colAbs, let rowAbs):
            return .cell(sheet: sheetQual, address: addr, isColumnAbsolute: colAbs, isRowAbsolute: rowAbs)
        case .columnRange(let c1, let a1, let c2, let a2):
            return .columnRange(sheet: sheetQual, startColumn: c1, startAbsolute: a1, endColumn: c2, endAbsolute: a2)
        case .rowRange(let r1, let a1, let r2, let a2):
            return .rowRange(sheet: sheetQual, startRow: r1, startAbsolute: a1, endRow: r2, endAbsolute: a2)
        case .identifier(let ident): return .named(sheet: sheetQual, name: ident)
        case .functionName(let name):
            let callee = FormulaAST.named(sheet: sheetQual, name: name)
            return .invocation(callee: callee, arguments: try parseCallArguments(&stream))
        case .error(let err): return .error(err)
        default: throw FormulaParseError.unexpectedToken(String(describing: nextTok))
        }
    }

    private func parseArrayLiteral(_ stream: inout TokenStream) throws -> FormulaAST {
        var rows: [[FormulaAST]] = [], currentRow: [FormulaAST] = []
        if stream.peek() == .rightBrace {
            throw FormulaParseError.invalidArrayLiteral("Empty array literal '{}' is not allowed.")
        }
        while true {
            // Some producers encode a zero in an array constant with adjacent separators.
            if stream.peek() == .comma || stream.peek() == .semicolon || stream.peek() == .rightBrace {
                currentRow.append(.number(0))
            } else {
                currentRow.append(try parseArrayElement(&stream))
            }
            let sep = stream.advance()
            switch sep {
            case .comma: continue
            case .semicolon: rows.append(currentRow); currentRow = []
            case .rightBrace:
                rows.append(currentRow)
                guard let expectedCols = rows.first?.count, expectedCols > 0 else {
                    throw FormulaParseError.invalidArrayLiteral("Array literal has empty row.")
                }
                for row in rows where row.count != expectedCols {
                    throw FormulaParseError.invalidArrayLiteral("Array literal rows must all have the same column count.")
                }
                return .arrayLiteral(rows)
            case .eof: throw FormulaParseError.unterminatedArrayLiteral(position: stream.index)
            default: throw FormulaParseError.unexpectedToken(String(describing: sep))
            }
        }
    }

    private func parseArrayElement(_ stream: inout TokenStream) throws -> FormulaAST {
        stream.nesting += 1
        defer { stream.nesting -= 1 }
        guard stream.nesting <= Self.maxNesting else { throw FormulaParseError.nestedTooDeeply }
        let tok = stream.advance()
        switch tok {
        case .number(let n): return .number(n)
        case .string(let s): return .string(s)
        case .boolean(let b): return .boolean(b)
        case .error(let e): return .error(e)
        case .plus:
            if case .number(let n) = try parseArrayElement(&stream) { return .number(n) }
            throw FormulaParseError.invalidArrayLiteral("Unary '+' in array literal requires a numeric literal.")
        case .minus:
            if case .number(let n) = try parseArrayElement(&stream) { return .number(-n) }
            throw FormulaParseError.invalidArrayLiteral("Unary '-' in array literal requires a numeric literal.")
        default:
            throw FormulaParseError.invalidArrayLiteral("Unsupported element '\(tok)' in array literal.")
        }
    }

    private func parseCallArguments(_ stream: inout TokenStream) throws -> [FormulaAST] {
        let open = stream.advance()
        guard open == .leftParen else { throw FormulaParseError.expectedToken("(", got: String(describing: open)) }
        var args: [FormulaAST] = []
        if stream.peek() == .rightParen { _ = stream.advance(); return [] }
        while true {
            if stream.peek() == .comma {
                args.append(.omitted)
            } else if stream.peek() == .rightParen {
                args.append(.omitted); _ = stream.advance(); break
            } else {
                args.append(try parseExpression(&stream, minBP: 0, allowUnionComma: false))
            }
            let sep = stream.advance()
            if sep == .comma { continue }
            if sep == .rightParen { break }
            throw FormulaParseError.expectedToken(")", got: String(describing: sep))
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
        for token: FormulaToken, allowUnionComma: Bool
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

    private func mergeRangeSheetQualification(op: FormulaBinaryOperator, lhs: FormulaAST, rhs: FormulaAST) -> FormulaAST {
        guard op == .range else { return .binary(op, lhs, rhs) }
        let lhsSheet: SheetQualifier? = switch lhs {
        case .cell(let s, _, _, _), .columnRange(let s, _, _, _, _),
             .rowRange(let s, _, _, _, _), .named(let s, _): s
        default: nil
        }
        guard let sheet = lhsSheet else { return .binary(.range, lhs, rhs) }
        let adjustedRHS: FormulaAST = switch rhs {
        case .cell(nil, let addr, let ca, let ra):
            .cell(sheet: sheet, address: addr, isColumnAbsolute: ca, isRowAbsolute: ra)
        case .columnRange(nil, let c1, let a1, let c2, let a2):
            .columnRange(sheet: sheet, startColumn: c1, startAbsolute: a1, endColumn: c2, endAbsolute: a2)
        case .rowRange(nil, let r1, let a1, let r2, let a2):
            .rowRange(sheet: sheet, startRow: r1, startAbsolute: a1, endRow: r2, endAbsolute: a2)
        default: rhs
        }
        return .binary(.range, lhs, adjustedRHS)
    }
}
