import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX

// MARK: - OpenFormula <-> Excel Formula Converter

/// The names of a spreadsheet as Excel can have them. Two names stay two names.
struct OpenFormulaNames {
    private var renamed: [String: String] = [:]
    private var taken: Set<String> = []
    /// The last number behind each name, so that many equal ones do not take long.
    private var numbers: [String: Int] = [:]

    init(_ names: [String]) {
        var changed: [String: String] = [:]
        for name in names {
            let clean = Workbook.sanitizeTableIdentifier(name, fallbackIndex: 1)
            if clean == name {
                taken.insert(name.lowercased())
            } else if changed[name.lowercased()] == nil {
                changed[name.lowercased()] = clean
            }
        }
        for name in changed.keys.sorted() {
            guard let clean = changed[name] else { continue }
            let unique = free(clean)
            taken.insert(unique.name.lowercased())
            numbers[clean.lowercased()] = unique.number
            renamed[name] = unique.name
        }
    }

    private func free(_ clean: String) -> (name: String, number: Int) {
        var (name, number) = (clean, numbers[clean.lowercased()] ?? 1)
        while taken.contains(name.lowercased()) {
            number += 1
            name = "\(clean.prefix(240))_\(number)"
        }
        return (name, number)
    }

    /// A name that the file does not define must not become one that it does.
    func excelName(_ name: String) -> String {
        if let known = renamed[name.lowercased()] { return known }
        let clean = Workbook.sanitizeTableIdentifier(name, fallbackIndex: 1)
        return clean == name ? name : free(clean).name
    }
}

extension OpenFormulaConverter {
    /// Excel holds 8,192 characters, so it is not worth the time to change a longer part of a formula.
    private static let longestPart = 3 * 8192

    /// `BETADIST(x;α;β;a;b;cumulative)` is `BETA.DIST(x,α,β,cumulative,a,b)` in Excel, whose own `BETADIST` has five arguments.
    fileprivate static func moveCumulative(of call: FormulaCalls.Call, in output: inout String) {
        guard call.function == "BETADIST", call.separators.count == 5, output.utf8.count - call.start <= longestPart else { return }
        func index(_ offset: Int) -> String.Index { output.utf8.index(output.startIndex, offsetBy: offset) }
        let start = index(call.start), shape = index(call.start + "BETADIST".utf8.count)
        let bounds = index(call.separators[2]), cumulative = index(call.separators[4])
        let moved = "BETA.DIST" + output[shape..<bounds] + output[cumulative...] + output[bounds..<cumulative]
        output.replaceSubrange(start..., with: moved)
    }

    /// `AREAS([.A1]~[.B2])` has one argument, which Excel writes as `AREAS((A1,B2))`.
    fileprivate static func closeUnion(of call: FormulaCalls.Call, in output: inout String) {
        guard call.isUnion, output.utf8.count - call.argument <= longestPart else { return }
        output.insert("(", at: output.utf8.index(output.startIndex, offsetBy: call.argument))
        output.append(")")
    }
}

package enum OpenFormulaConverter {
    package static func toExcelFormula(_ raw: String, currentSheet: String? = nil) -> String {
        toExcelFormula(raw, currentSheet: currentSheet, names: OpenFormulaNames([]))
    }

    static func toExcelFormula(_ raw: String, currentSheet: String? = nil, names: OpenFormulaNames) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var namespace = "of:"
        for prefix in ["of:", "oooc:", "msoxl:"] where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
            namespace = prefix
            break
        }
        while text.hasPrefix("=") { text.removeFirst() }
        guard !text.isEmpty else { return "" }

        let chars = Array(text)
        var output = ""
        var idx = 0
        var inQuotes = false
        var inArray = false
        var calls = FormulaCalls()

        while idx < chars.count {
            let chr = chars[idx]
            if chr == "\"" {
                output.append(chr)
                if inQuotes, idx + 1 < chars.count, chars[idx + 1] == "\"" {
                    output.append("\"")
                    idx += 2
                    continue
                }
                inQuotes.toggle()
                idx += 1
            } else if !inQuotes, chr == "$", let (name, end) = markedName(chars, at: idx) {
                output += names.excelName(name)
                idx = end
            } else if !inQuotes && chr == "'" {
                let start = idx
                guard quotedName(chars, at: &idx) != nil else { return output + String(chars[start...]) }
                output += chars[start..<idx]
            } else if !inQuotes, let end = scanUnquotedSheetIdent(chars, at: idx) {
                let token = String(chars[idx..<end])
                idx = end
                if end < chars.count, chars[end] == "(" {
                    let differs = !calls.isName(token)
                        && (namespace == "of:" || namespace == "oooc:" && ODFFunctionNames.isOldDifference(token))
                    let (name, start) = (differs ? ODFFunctionNames.excelName(token) : token, output.utf8.count)
                    output += name + "("
                    calls.begin(token.uppercased(), isTranslated: differs, start: start, argument: output.utf8.count)
                    idx += 1
                } else {
                    let isParameter = FormulaCalls.isNext([";", ","], in: chars, from: end) && calls.name(token)
                    // `2E5` is a number. Any other word outside brackets is a name, even if Excel has a cell called so.
                    let isName = namespace != "msoxl:" && output.last?.isNumber != true && output.last != "."
                    output += isName && !isParameter && !calls.isName(token) ? names.excelName(token) : token
                }
            } else if !inQuotes && chr == "(" {
                let isCall = output.last == ")"
                output.append(chr)
                calls.begin(isCall ? "" : nil, start: output.utf8.count, argument: output.utf8.count)
                idx += 1
            } else if !inQuotes && chr == ")" {
                if let call = calls.end(), let function = call.function {
                    closeUnion(of: call, in: &output)
                    let isEmpty = call.separators.isEmpty && output.utf8.count == call.argument
                    if call.isTranslated, !isEmpty {
                        let missing = ODFFunctionNames.missingArguments(of: function, count: call.separators.count + 1)
                        output += missing.map { "," + $0 }.joined()
                        moveCumulative(of: call, in: &output)
                    }
                }
                output.append(chr)
                idx += 1
            } else if !inQuotes && (chr == "{" || chr == "}") {
                inArray = chr == "{"
                output.append(chr)
                idx += 1
            } else if !inQuotes && inArray && chr == "|" {
                output.append(";")
                idx += 1
            } else if !inQuotes && (chr == ";" || chr == "~") {
                if chr == "~" {
                    calls.markUnion()
                } else if !inArray, let call = calls.open.last {
                    if call.function != nil { closeUnion(of: call, in: &output) }
                    calls.separate(at: output.utf8.count, next: output.utf8.count + 1)
                }
                output.append(",")
                idx += 1
            } else if !inQuotes, chr == "[", let endIdx = findClosingBracket(chars, from: idx + 1) {
                output += convertBracketRef(String(chars[(idx + 1) ..< endIdx]), currentSheet: currentSheet)
                idx = endIdx + 1
            } else {
                output.append(chr)
                idx += 1
            }
        }
        return output
    }

    /// `$$name` or `$$'any name'`.
    private static func markedName(_ chars: [Character], at start: Int) -> (name: String, end: Int)? {
        var end = start + 2
        guard end < chars.count, chars[start + 1] == "$" else { return nil }
        if let name = quotedName(chars, at: &end) { return (name, end) }
        return scanUnquotedSheetIdent(chars, at: start + 2).map { (String(chars[(start + 2)..<$0]), $0) }
    }

    private static func findClosingBracket(_ chars: [Character], from start: Int) -> Int? {
        var inQuote = false
        var pos = start
        while pos < chars.count {
            if chars[pos] == "'" {
                if inQuote, pos + 1 < chars.count, chars[pos + 1] == "'" {
                    pos += 2
                    continue
                }
                inQuote.toggle()
            } else if chars[pos] == "]" && !inQuote {
                return pos
            }
            pos += 1
        }
        return nil
    }

    private struct ParsedODFEndpoint {
        var sheet: String?
        var cell: String
    }

    private static func convertBracketRef(_ inner: String, currentSheet: String?) -> String {
        let parts = splitUnquotedColon(inner)
        if parts.count == 1 {
            let ep = parseODFEndpoint(parts[0])
            guard let sheet = ep.sheet else { return ep.cell }
            return ep.cell.isEmpty ? formatExcelSheetName(sheet) : "\(formatExcelSheetName(sheet))!\(ep.cell)"
        }
        if parts.count == 2 {
            let lhs = parseODFEndpoint(parts[0])
            let rhs = parseODFEndpoint(parts[1])
            switch (lhs.sheet, rhs.sheet) {
            case (nil, nil):
                return "\(lhs.cell):\(rhs.cell)"
            case (let s1?, nil):
                return "\(formatExcelSheetName(s1))!\(lhs.cell):\(rhs.cell)"
            case (let s1?, let s2?):
                if s1.caseInsensitiveCompare(s2) == .orderedSame {
                    return "\(formatExcelSheetName(s1))!\(lhs.cell):\(rhs.cell)"
                }
                return "\(formatExcel3DSheetRange(s1, s2))!\(lhs.cell):\(rhs.cell)"
            case (nil, let s2?):
                let startSheet = currentSheet ?? "Sheet1"
                if startSheet.caseInsensitiveCompare(s2) == .orderedSame {
                    return "\(formatExcelSheetName(s2))!\(lhs.cell):\(rhs.cell)"
                }
                return "\(formatExcel3DSheetRange(startSheet, s2))!\(lhs.cell):\(rhs.cell)"
            }
        }
        return inner
    }

    private static func splitUnquotedColon(_ text: String) -> [String] {
        var segments: [String] = []
        var current = ""
        let chars = Array(text)
        var inQuote = false
        var idx = 0
        while idx < chars.count {
            let ch = chars[idx]
            if ch == "'" {
                current.append(ch)
                if inQuote, idx + 1 < chars.count, chars[idx + 1] == "'" {
                    current.append("'")
                    idx += 2
                    continue
                }
                inQuote.toggle()
            } else if ch == ":" && !inQuote {
                segments.append(current)
                current = ""
            } else {
                current.append(ch)
            }
            idx += 1
        }
        segments.append(current)
        return segments
    }

    private static func parseODFEndpoint(_ raw: String) -> ParsedODFEndpoint {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix(".") {
            return ParsedODFEndpoint(sheet: nil, cell: String(trimmed.dropFirst()))
        }
        guard let dotIdx = findUnquotedDot(in: trimmed) else {
            return ParsedODFEndpoint(sheet: nil, cell: trimmed)
        }
        var rawSheet = String(trimmed[..<dotIdx]).trimmingCharacters(in: .whitespaces)
        if rawSheet.hasPrefix("$") { rawSheet.removeFirst() }
        let unquotedSheet = unquoteSheetToken(rawSheet)
        let cell = String(trimmed[trimmed.index(after: dotIdx)...]).trimmingCharacters(in: .whitespaces)
        return ParsedODFEndpoint(sheet: unquotedSheet.isEmpty ? nil : unquotedSheet, cell: cell)
    }

    private static func unquoteSheetToken(_ token: String) -> String {
        if token.count >= 2, token.hasPrefix("'"), token.hasSuffix("'") {
            let body = String(token.dropFirst().dropLast())
            return body.replacingOccurrences(of: "''", with: "'")
        }
        return token
    }

    private static func sheetNeedsQuotes(_ name: String) -> Bool {
        guard let first = name.first else { return true }
        if first.isNumber || isValidExcelA1Token(name) { return true }
        for ch in name where !(ch.isLetter || ch.isNumber || ch == "_") {
            return true
        }
        return false
    }

    private static func formatExcelSheetName(_ name: String) -> String {
        guard sheetNeedsQuotes(name) else { return name }
        let escaped = name.replacingOccurrences(of: "'", with: "''")
        return "'\(escaped)'"
    }

    private static func formatExcel3DSheetRange(_ start: String, _ end: String) -> String {
        if sheetNeedsQuotes(start) || sheetNeedsQuotes(end) {
            let s1 = start.replacingOccurrences(of: "'", with: "''")
            let s2 = end.replacingOccurrences(of: "'", with: "''")
            return "'\(s1):\(s2)'"
        }
        return "\(start):\(end)"
    }

    private static func formatODFSheetName(_ name: String, forceQuote: Bool = false) -> String {
        if forceQuote || sheetNeedsQuotes(name) {
            let escaped = name.replacingOccurrences(of: "'", with: "''")
            return "'\(escaped)'"
        }
        return name
    }

    private static func findUnquotedDot(in text: String) -> String.Index? {
        var inQuote = false
        var idx = text.startIndex
        while idx < text.endIndex {
            if text[idx] == "'" {
                let next = text.index(after: idx)
                if inQuote, next < text.endIndex, text[next] == "'" {
                    idx = text.index(after: next)
                    continue
                }
                inQuote.toggle()
            } else if text[idx] == "." && !inQuote {
                return idx
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    /// `upperNames` holds the defined names in capitals. One set serves all formulas of a sheet.
    package static func toOpenFormula(_ excelFormula: String, upperNames: Set<String> = []) -> String {
        var trimmed = excelFormula.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("=") { trimmed.removeFirst() }
        guard !trimmed.isEmpty else { return "" }

        let chars = Array(trimmed)
        var out = "of:="
        var idx = 0
        var inQuotes = false
        var inArray = false
        var calls = FormulaCalls()

        while idx < chars.count {
            let chr = chars[idx]
            if chr == "\"" {
                out.append(chr)
                if inQuotes, idx + 1 < chars.count, chars[idx + 1] == "\"" {
                    out.append("\"")
                    idx += 2
                    continue
                }
                inQuotes.toggle()
                idx += 1
            } else if inQuotes {
                out.append(chr)
                idx += 1
            } else if chr == "'" {
                if let match = matchQuotedSheetRef(chars, at: idx) {
                    out += match.openFormula
                    idx = match.nextIndex
                } else {
                    out.append(chr)
                    idx += 1
                }
            } else if chr == "{" || chr == "}" {
                inArray = chr == "{"
                out.append(chr)
                idx += 1
            } else if inArray && chr == ";" {
                out.append("|")
                idx += 1
            } else if chr == "," {
                // In parentheses that only group, a comma joins references.
                let isUnion = !inArray && calls.open.last.map { $0.function == nil } == true
                if !inArray, !isUnion { calls.separate() }
                out.append(isUnion ? "~" : ";")
                idx += 1
            } else if chr == "(" {
                calls.begin(out.last == ")" ? "" : nil)
                out.append(chr)
                idx += 1
            } else if chr == ")" {
                _ = calls.end()
                out.append(chr)
                idx += 1
            } else if isTokenBoundary(chars, before: idx), let end = scanUnquotedSheetIdent(chars, at: idx), end < chars.count,
                      FormulaCalls.isNext(["(", ","], in: chars, from: end), chars[end] == "(" || calls.isInCall {
                let word = String(chars[idx..<end])
                if chars[end] == "(" {
                    // `SKEW.P` is `SKEWP` in OpenDocument, which can be a name of `LET` here.
                    let name = ODFFunctionNames.openFormulaName(word)
                    out += (calls.isName(word) ? word : calls.isName(name) ? "COM.MICROSOFT." + word.uppercased() : name) + "("
                    calls.begin(word.uppercased())
                    idx = end + 1
                    continue
                }
                calls.name(word)
                if let reference = matchSimpleA1Range(chars, at: idx, upperDefinedNames: upperNames), !calls.isName(word) {
                    out += reference.openFormula
                    idx = reference.nextIndex
                } else {
                    out += word
                    idx = end
                }
            } else if let sheetMatch = matchUnquotedSheetRef(chars, at: idx) {
                out += sheetMatch.openFormula
                idx = sheetMatch.nextIndex
            } else if let refMatch = matchSimpleA1Range(chars, at: idx, upperDefinedNames: upperNames) {
                out += refMatch.openFormula
                idx = refMatch.nextIndex
            } else {
                out.append(chr)
                idx += 1
            }
        }
        return out
    }

    private static func isTokenBoundary(_ chars: [Character], before index: Int) -> Bool {
        guard index > 0 else { return true }
        let prev = chars[index - 1]
        return !(prev.isLetter || prev.isNumber || prev == "_" || prev == "." || prev == "!" || prev == "'" || prev == "$")
    }

    private static func isValidRefFollower(_ chars: [Character], at index: Int) -> Bool {
        guard index < chars.count else { return true }
        let next = chars[index]
        return !(next.isLetter || next.isNumber || next == "_" || next == "(" || next == "." || next == "!" || next == "$")
    }

    private static func matchQuotedSheetRef(
        _ chars: [Character],
        at start: Int
    ) -> (openFormula: String, nextIndex: Int)? {
        guard isTokenBoundary(chars, before: start), chars[start] == "'" else { return nil }
        var pos = start
        guard let rawInside = quotedName(chars, at: &pos), !rawInside.isEmpty,
              pos < chars.count, chars[pos] == "!" else { return nil }
        let cellStart = pos + 1
        let sheetPair = split3DSheetSpec(rawInside)
        let quotedStart = formatODFSheetName(sheetPair.start, forceQuote: true)
        let quotedEnd = sheetPair.end.map { formatODFSheetName($0, forceQuote: true) }
        return matchSheetTargetAfterBang(
            chars,
            at: cellStart,
            formattedStartSheet: quotedStart,
            formattedEndSheet: quotedEnd
        )
    }

    private static func split3DSheetSpec(_ raw: String) -> (start: String, end: String?) {
        guard let colon = raw.firstIndex(of: ":") else { return (raw, nil) }
        let lhs = String(raw[..<colon])
        let rhs = String(raw[raw.index(after: colon)...])
        if !lhs.isEmpty && !rhs.isEmpty && !rhs.contains(":") {
            return (lhs, rhs)
        }
        return (raw, nil)
    }

    private static func matchUnquotedSheetRef(
        _ chars: [Character],
        at start: Int
    ) -> (openFormula: String, nextIndex: Int)? {
        guard isTokenBoundary(chars, before: start) else { return nil }
        guard let s1End = scanUnquotedSheetIdent(chars, at: start) else { return nil }
        let sheet1 = String(chars[start ..< s1End])
        var pos = s1End
        var sheet2: String?
        if pos < chars.count, chars[pos] == ":",
           let s2End = scanUnquotedSheetIdent(chars, at: pos + 1) {
            sheet2 = String(chars[(pos + 1) ..< s2End])
            pos = s2End
        }
        guard pos < chars.count, chars[pos] == "!" else { return nil }
        return matchSheetTargetAfterBang(
            chars,
            at: pos + 1,
            formattedStartSheet: formatODFSheetName(sheet1),
            formattedEndSheet: sheet2.map { formatODFSheetName($0) }
        )
    }

    private static func matchSheetTargetAfterBang(
        _ chars: [Character],
        at cellStart: Int,
        formattedStartSheet: String,
        formattedEndSheet: String?
    ) -> (openFormula: String, nextIndex: Int)? {
        if let firstEnd = scanValidA1Cell(chars, at: cellStart) {
            let cell1 = String(chars[cellStart ..< firstEnd])
            if firstEnd < chars.count, chars[firstEnd] == ":",
               let secondEnd = scanValidA1Cell(chars, at: firstEnd + 1),
               isValidRefFollower(chars, at: secondEnd) {
                let cell2 = String(chars[(firstEnd + 1) ..< secondEnd])
                if let endSheet = formattedEndSheet {
                    return ("[\(formattedStartSheet).\(cell1):\(endSheet).\(cell2)]", secondEnd)
                }
                return ("[\(formattedStartSheet).\(cell1):.\(cell2)]", secondEnd)
            }
            guard isValidRefFollower(chars, at: firstEnd) else { return nil }
            if let endSheet = formattedEndSheet {
                return ("[\(formattedStartSheet).\(cell1):\(endSheet).\(cell1)]", firstEnd)
            }
            return ("[\(formattedStartSheet).\(cell1)]", firstEnd)
        }
        if let range = scanColOrRowRange(chars, at: cellStart) {
            if let endSheet = formattedEndSheet {
                return ("[\(formattedStartSheet).\(range.lhs):\(endSheet).\(range.rhs)]", range.nextIndex)
            }
            return ("[\(formattedStartSheet).\(range.lhs):.\(range.rhs)]", range.nextIndex)
        }
        return nil
    }

    private static func scanUnquotedSheetIdent(_ chars: [Character], at start: Int) -> Int? {
        guard start < chars.count else { return nil }
        let first = chars[start]
        guard first.isLetter || first == "_" else { return nil }
        var pos = start + 1
        while pos < chars.count {
            let ch = chars[pos]
            if ch.isLetter || ch.isNumber || ch == "_" || ch == "." {
                pos += 1
            } else {
                break
            }
        }
        return pos
    }

    private static func matchSimpleA1Range(
        _ chars: [Character],
        at start: Int,
        upperDefinedNames: Set<String>
    ) -> (openFormula: String, nextIndex: Int)? {
        guard isTokenBoundary(chars, before: start) else { return nil }
        if let firstEnd = scanValidA1Cell(chars, at: start) {
            let token1 = String(chars[start ..< firstEnd])
            if upperDefinedNames.contains(token1.uppercased()) {
                return nil
            }
            if firstEnd < chars.count, chars[firstEnd] == ":",
               let secondEnd = scanValidA1Cell(chars, at: firstEnd + 1),
               isValidRefFollower(chars, at: secondEnd) {
                let token2 = String(chars[(firstEnd + 1) ..< secondEnd])
                if upperDefinedNames.contains(token2.uppercased()) {
                    return nil
                }
                return ("[.\(token1):.\(token2)]", secondEnd)
            }
            guard isValidRefFollower(chars, at: firstEnd) else { return nil }
            return ("[.\(token1)]", firstEnd)
        }
        if let range = scanColOrRowRange(chars, at: start),
           !upperDefinedNames.contains(range.lhs.uppercased()),
           !upperDefinedNames.contains(range.rhs.uppercased()) {
            return ("[.\(range.lhs):.\(range.rhs)]", range.nextIndex)
        }
        return nil
    }

    private static func scanColOrRowRange(
        _ chars: [Character],
        at start: Int
    ) -> (lhs: String, rhs: String, nextIndex: Int)? {
        if let col1End = scanValidColOnly(chars, at: start),
           col1End < chars.count, chars[col1End] == ":",
           let col2End = scanValidColOnly(chars, at: col1End + 1),
           isValidRefFollower(chars, at: col2End) {
            return (String(chars[start ..< col1End]), String(chars[(col1End + 1) ..< col2End]), col2End)
        }
        if let row1End = scanValidRowOnly(chars, at: start),
           row1End < chars.count, chars[row1End] == ":",
           let row2End = scanValidRowOnly(chars, at: row1End + 1),
           isValidRefFollower(chars, at: row2End) {
            return (String(chars[start ..< row1End]), String(chars[(row1End + 1) ..< row2End]), row2End)
        }
        return nil
    }

    private static func scanValidColOnly(_ chars: [Character], at start: Int) -> Int? {
        var pos = start
        if pos < chars.count, chars[pos] == "$" { pos += 1 }
        let colStart = pos
        while pos < chars.count, chars[pos].isASCII && chars[pos].isLetter { pos += 1 }
        let colLen = pos - colStart
        guard (1 ... 3).contains(colLen),
              let colIndex = CellAddress.columnIndex(from: Substring(String(chars[colStart ..< pos]))),
              (1 ... CellAddress.maxColumn).contains(colIndex) else {
            return nil
        }
        if pos < chars.count && (chars[pos].isNumber || chars[pos] == "$" || chars[pos] == "_") {
            return nil
        }
        return pos
    }

    private static func scanValidRowOnly(_ chars: [Character], at start: Int) -> Int? {
        var pos = start
        if pos < chars.count, chars[pos] == "$" { pos += 1 }
        guard pos < chars.count, chars[pos].isASCII, chars[pos] >= "1", chars[pos] <= "9" else { return nil }
        var rowValue = 0
        while pos < chars.count, chars[pos].isASCII && chars[pos].isNumber {
            guard let digit = chars[pos].wholeNumberValue else { return nil }
            rowValue = rowValue * 10 + digit
            if rowValue > CellAddress.maxRow { return nil }
            pos += 1
        }
        if pos < chars.count && (chars[pos].isLetter || chars[pos] == "$" || chars[pos] == "_" || chars[pos] == ".") {
            return nil
        }
        guard (1 ... CellAddress.maxRow).contains(rowValue) else { return nil }
        return pos
    }

    private static func scanValidA1Cell(_ chars: [Character], at start: Int) -> Int? {
        var pos = start
        if pos < chars.count, chars[pos] == "$" { pos += 1 }
        let colStart = pos
        while pos < chars.count, chars[pos].isASCII && chars[pos].isLetter { pos += 1 }
        let colLen = pos - colStart
        guard (1 ... 3).contains(colLen) else { return nil }
        let colSlice = String(chars[colStart ..< pos])
        guard let colIndex = CellAddress.columnIndex(from: Substring(colSlice)),
              (1 ... CellAddress.maxColumn).contains(colIndex) else {
            return nil
        }

        if pos < chars.count, chars[pos] == "$" { pos += 1 }
        let rowStart = pos
        guard rowStart < chars.count, chars[rowStart].isASCII, chars[rowStart] >= "1", chars[rowStart] <= "9" else {
            return nil
        }
        var rowValue = 0
        while pos < chars.count, chars[pos].isASCII && chars[pos].isNumber {
            guard let digit = chars[pos].wholeNumberValue else { return nil }
            rowValue = rowValue * 10 + digit
            if rowValue > CellAddress.maxRow { return nil }
            pos += 1
        }
        guard (1 ... CellAddress.maxRow).contains(rowValue) else { return nil }
        return pos
    }

    private static func isValidExcelA1Token(_ token: String) -> Bool {
        let chars = Array(token)
        guard let end = scanValidA1Cell(chars, at: 0) else { return false }
        return end == chars.count
    }
}

extension OpenFormulaConverter {
    /// Calc's automatic labels are contextual. Resolve unique row and column headings only after
    /// the entire sheet is available, including labels below the formula and repeated cells.
    static func resolveLabels(in sheet: inout Worksheet) {
        let candidates = sheet.cells.compactMap { address, cell in
            cell.formula?.contains("'") == true ? address : nil
        }
        guard !candidates.isEmpty else { return }
        var headings: [String: CellAddress] = [:]
        var ambiguous: Set<String> = []
        for (address, cell) in sheet.cells where address.row == 1 || address.column == 1 {
            guard cell.formula == nil, case .text(let name) = cell.value, !name.isEmpty else { continue }
            if headings.updateValue(address, forKey: name) != nil { ambiguous.insert(name) }
        }
        for name in ambiguous { headings.removeValue(forKey: name) }
        let parser = FormulaParser()
        for address in candidates {
            guard let original = sheet.cells[address]?.formula else { continue }
            let updated = resolveLabels(original, at: address, headings: headings, sheet: sheet)
            if updated == original { continue }
            if let updated, (try? parser.parse(updated)) != nil {
                let range = sheet.cells[address]?.legacyArrayRange
                sheet.cells[address]?.formula = updated
                sheet.cells[address]?.legacyArrayRange = range
                sheet.cells[address]?.usesImplicitIntersection = range == nil
            } else {
                sheet.cells[address]?.formula = nil
                sheet.cells[address]?.lostLegacyFormula = true
            }
        }
    }

    private static func resolveLabels(
        _ formula: String, at address: CellAddress, headings: [String: CellAddress], sheet: Worksheet
    ) -> String? {
        let chars = Array(formula)
        var output = ""
        var quoted = false
        var i = 0
        while i < chars.count {
            if chars[i] == "\"" { quoted.toggle() }
            guard !quoted, chars[i] == "'" else {
                output.append(chars[i])
                i += 1
                continue
            }
            let start = i
            guard let label = quotedName(chars, at: &i) else { return nil }
            if i < chars.count, chars[i] == "!", i + 1 == chars.count || chars[i + 1] != "!" {
                output += chars[start..<i]
                continue
            }
            guard let heading = headings[label] else { return nil }
            let target: CellAddress
            if i + 1 < chars.count, chars[i] == "!", chars[i + 1] == "!" {
                i += 2
                guard let other = quotedName(chars, at: &i), let second = headings[other],
                      heading.row == 1, second.column == 1 else { return nil }
                target = CellAddress(uncheckedRow: second.row, column: heading.column)
            } else if output.suffix(6).uppercased() == "INDEX(" {
                guard heading.column == 1, heading.row > 1 else { return nil }
                var end = 1
                while end < CellAddress.maxColumn, let cell = sheet[heading.row, end + 1], cell.value != .blank { end += 1 }
                guard end > 1 else { return nil }
                let last = CellAddress(uncheckedRow: heading.row, column: end)
                output += "B\(heading.row):\(last)"
                continue
            } else if output.last == "(" || output.last == "," {
                // A function may consume a range instead of the intersecting cell.
                return nil
            } else if heading.row == 1, address.row > 1 {
                // A1 can be a row or a column label. Require neighboring column headings.
                if heading.column == 1, sheet[1, 2]?.value.stringValue == nil { return nil }
                target = CellAddress(uncheckedRow: address.row, column: heading.column)
            } else if heading.column == 1, address.column > 1 {
                target = CellAddress(uncheckedRow: heading.row, column: address.column)
            } else {
                return nil
            }
            guard target != address, sheet.cells[target] != nil else { return nil }
            output += target.description
        }
        return output
    }

    private static func quotedName(_ chars: [Character], at index: inout Int) -> String? {
        guard index < chars.count, chars[index] == "'" else { return nil }
        index += 1
        var value = ""
        while index < chars.count {
            let ch = chars[index]
            index += 1
            if ch == "'" {
                guard index < chars.count, chars[index] == "'" else { return value }
                index += 1
            }
            value.append(ch)
        }
        return nil
    }
}

// MARK: - ODF Style Sheet Model and Parser

enum ODFBreak: String, Sendable {
    case auto, page, column
}

struct ODFStyleDefinition: Sendable {
    var isCommon = false
    var displayName: String?
    var paragraph: SwiftOfficeCore.XMLElement?
    var listStyle: String?
    var fontPercent: Double?
    var masterPage: String?
    var breakBefore: ODFBreak?
    var breakAfter: ODFBreak?
    var name: String
    var family: String
    var parentName: String?
    var dataStyleName: String?
    var defaultOutlineLevel: Int?
    var fontName: String?
    var fontSize: Double?
    var fontColor: String?
    var isBold: Bool?
    var isItalic: Bool?
    var isUnderline: Bool?
    var alignment: WordAlignment?
    var backgroundColor: String?
    var columnWidthPoints: Double?
    var rowHeightPoints: Double?
    var tableDisplay: Bool?
}

struct ODFResolvedStyle: Sendable {
    var paragraph = ODTParagraphFormat()
    var masterPage: String?
    var breakBefore: ODFBreak?
    var breakAfter: ODFBreak?
    var fontName: String?
    var fontSize: Double?
    var fontColor: String?
    var isBold = false
    var isItalic = false
    var isUnderline = false
    var explicitBold: Bool?
    var explicitItalic: Bool?
    var explicitUnderline: Bool?
    var alignment: WordAlignment?
    var outlineLevel: Int?
    var isTitle = false
    var backgroundColor: String?
    var columnWidthPoints: Double?
    var rowHeightPoints: Double?
    var tableDisplay: Bool?
    var numberFormat: String?
}

struct ODFStyleCatalog: Sendable {
    var listIndents: [String: [Int: ODTListIndent]] = [:]
    var addsSpacing = true
    var relativeTabs = true
    var fontFaces: [String: String] = [:]
    var stylesByKey: [String: ODFStyleDefinition] = [:]
    var stylesByName: [String: ODFStyleDefinition] = [:]
    var dataFormats: [String: String] = [:]
    var listLevelNumbered: [String: [Int: Bool]] = [:]
    private var listStarts: [String: [Int: Int]] = [:]

    mutating func absorb(documentRoot: SwiftOfficeCore.XMLElement) {
        for child in documentRoot.elementChildren {
            let local = ODFXML.localName(of: child.name)
            if local == "font-face-decls" {
                for face in child.elementChildren where ODFXML.hasLocalName(face, "font-face") {
                    guard let name = ODFXML.attr(face, "style:name", local: "name") else { continue }
                    let fam = ODFXML.attr(face, "svg:font-family", local: "font-family") ?? name
                    if let family = Self.firstFamily(fam) { fontFaces[name] = family }
                }
            } else if local == "styles" || local == "automatic-styles" {
                parseStyleContainer(in: child)
            }
        }
    }

    private mutating func parseStyleContainer(in container: SwiftOfficeCore.XMLElement) {
        for node in container.elementChildren {
            let local = ODFXML.localName(of: node.name)
            switch local {
            case "style", "default-style":
                parseSingleStyle(node, isDefault: local == "default-style", common: container.localName == "styles")
            case "list-style":
                parseListStyle(node)
            case "number-style":
                if let name = ODFXML.attr(node, "style:name", local: "name") {
                    dataFormats[name] = inferNumericFormat(from: node, suffix: "")
                }
            case "percentage-style":
                if let name = ODFXML.attr(node, "style:name", local: "name") {
                    dataFormats[name] = inferNumericFormat(from: node, suffix: "%")
                }
            case "currency-style":
                if let name = ODFXML.attr(node, "style:name", local: "name") { dataFormats[name] = "$#,##0.00" }
            case "date-style":
                if let name = ODFXML.attr(node, "style:name", local: "name") { dataFormats[name] = "yyyy-mm-dd" }
            case "time-style":
                if let name = ODFXML.attr(node, "style:name", local: "name") { dataFormats[name] = "hh:mm:ss" }
            default:
                break
            }
        }
    }

    private func inferNumericFormat(from node: SwiftOfficeCore.XMLElement, suffix: String) -> String {
        for child in node.elementChildren where ODFXML.hasLocalName(child, "number") {
            let decimals = max(0, min(10, Int(ODFXML.attr(child, "number:decimal-places", local: "decimal-places") ?? "0") ?? 0))
            let grouped = ODFXML.attr(child, "number:grouping", local: "grouping") == "true"
            let frac = decimals > 0 ? "." + String(repeating: "0", count: decimals) : ""
            return (grouped ? "#,##0" : "0") + frac + suffix
        }
        return "0" + suffix
    }

    private mutating func parseSingleStyle(_ element: SwiftOfficeCore.XMLElement, isDefault: Bool, common: Bool) {
        let family = ODFXML.attr(element, "style:family", local: "family") ?? ""
        let rawName = ODFXML.attr(element, "style:name", local: "name") ?? ""
        let name = isDefault ? "__default_\(family)" : rawName
        guard !name.isEmpty else { return }

        var def = ODFStyleDefinition(name: name, family: family)
        def.isCommon = common && !isDefault
        def.displayName = element.attribute(localName: "display-name")
        def.listStyle = element.attribute(localName: "list-style-name")
        def.masterPage = ODFXML.attr(element, "style:master-page-name", local: "master-page-name")
        def.parentName = ODFXML.attr(element, "style:parent-style-name", local: "parent-style-name")
        def.dataStyleName = ODFXML.attr(element, "style:data-style-name", local: "data-style-name")
        if let lvl = Int(ODFXML.attr(element, "style:default-outline-level", local: "default-outline-level") ?? ""),
           lvl >= 1 {
            def.defaultOutlineLevel = min(9, lvl)
        }

        for prop in element.elementChildren {
            let local = ODFXML.localName(of: prop.name)
            if local == "paragraph-properties" || local == "table-properties" {
                def.breakBefore = ODFXML.attr(prop, "fo:break-before", local: "break-before").flatMap(ODFBreak.init(rawValue:))
                def.breakAfter = ODFXML.attr(prop, "fo:break-after", local: "break-after").flatMap(ODFBreak.init(rawValue:))
            }
            switch local {
            case "text-properties":
                applyTextProps(prop, into: &def)
            case "paragraph-properties":
                if family == "paragraph" { def.paragraph = prop }
                applyParagraphProps(prop, into: &def)
            case "table-cell-properties":
                def.backgroundColor = ODFXML.normalizeHexColor(ODFXML.attr(prop, "fo:background-color", local: "background-color"))
            case "table-column-properties":
                def.columnWidthPoints = ODFXML.parseLengthPoints(ODFXML.attr(prop, "style:column-width", local: "column-width"))
            case "table-row-properties":
                def.rowHeightPoints = ODFXML.parseLengthPoints(ODFXML.attr(prop, "style:row-height", local: "row-height"))
            case "table-properties":
                if let disp = ODFXML.attr(prop, "table:display", local: "display")?.lowercased() {
                    def.tableDisplay = disp != "false"
                }
            default:
                break
            }
        }
        stylesByKey["\(family)|\(name)"] = def
        if !isDefault {
            stylesByName[name] = def
        }
    }

    private func applyTextProps(_ prop: SwiftOfficeCore.XMLElement, into def: inout ODFStyleDefinition) {
        if let weight = ODFXML.attr(prop, "fo:font-weight", local: "font-weight")?.lowercased() {
            if weight == "bold" || (Int(weight) ?? 0) >= 600 { def.isBold = true }
            if weight == "normal" { def.isBold = false }
        }
        if let slant = ODFXML.attr(prop, "fo:font-style", local: "font-style")?.lowercased() {
            if slant == "italic" || slant == "oblique" { def.isItalic = true }
            if slant == "normal" { def.isItalic = false }
        }
        if let uline = ODFXML.attr(prop, "style:text-underline-style", local: "text-underline-style") {
            def.isUnderline = uline.lowercased() != "none" && !uline.isEmpty
        }
        if let hex = ODFXML.normalizeHexColor(ODFXML.attr(prop, "fo:color", local: "color")) { def.fontColor = hex }
        def.fontPercent = ODTParagraphFormat.percent(prop.attribute(localName: "font-size"))
        if let sizePt = ODFXML.parseLengthPoints(ODFXML.attr(prop, "fo:font-size", local: "font-size")) { def.fontSize = sizePt }
        if let logical = ODFXML.attr(prop, "style:font-name", local: "font-name") {
            def.fontName = fontFaces[logical] ?? logical
        } else if let direct = ODFXML.attr(prop, "fo:font-family", local: "font-family") {
            if let family = Self.firstFamily(direct) { def.fontName = family }
        }
    }

    /// `'Liberation Serif', 'Times New Roman'` is a list of fonts to try. Word and Excel store one name.
    private static func firstFamily(_ list: String) -> String? {
        list.split(separator: ",").lazy
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'\" ")) }.first { !$0.isEmpty }
    }

    private func applyParagraphProps(_ prop: SwiftOfficeCore.XMLElement, into def: inout ODFStyleDefinition) {
        switch ODFXML.attr(prop, "fo:text-align", local: "text-align")?.lowercased() {
        case "left", "start": def.alignment = .left
        case "center": def.alignment = .center
        case "right", "end": def.alignment = .right
        case "justify": def.alignment = .justified
        default: break
        }
    }

    private mutating func parseListStyle(_ node: SwiftOfficeCore.XMLElement) {
        guard let listName = ODFXML.attr(node, "style:name", local: "name") else { return }
        var levels: [Int: Bool] = [:]
        for child in node.elementChildren {
            let local = ODFXML.localName(of: child.name)
            let lvl = max(1, Int(ODFXML.attr(child, "text:level", local: "level") ?? "1") ?? 1)
            if let props = child.firstChild(localName: "list-level-properties") {
                listIndents[listName, default: [:]][lvl] = ODTListIndent(props)
            }
            if local == "list-level-style-number" {
                levels[lvl] = true
                let start = ODFXML.attr(child, "text:start-value", local: "start-value").flatMap(Int.init)
                if let start, start != 1 { listStarts[listName, default: [:]][lvl] = start }
            }
            if local == "list-level-style-bullet" { levels[lvl] = false }
        }
        listLevelNumbered[listName] = levels
    }

    func resolve(styleName: String?, family: String) -> ODFResolvedStyle {
        var resolved = ODFResolvedStyle()
        if family != "text", let defStyle = stylesByKey["\(family)|__default_\(family)"] {
            applyDefinition(defStyle, into: &resolved, recordExplicitFlags: false)
        }
        guard let initial = styleName, !initial.isEmpty else { return resolved }
        var chain: [ODFStyleDefinition] = []
        var visited: Set<String> = []
        var cursorName: String? = initial

        while let active = cursorName, !visited.contains(active), chain.count < 16 {
            visited.insert(active)
            if let exact = stylesByKey["\(family)|\(active)"] ?? stylesByName[active] {
                chain.append(exact)
                cursorName = exact.parentName
            } else {
                applyBuiltInStyleName(active, into: &resolved)
                break
            }
        }
        for item in chain.reversed() {
            applyDefinition(item, into: &resolved, recordExplicitFlags: true)
        }
        return resolved
    }

    private func applyDefinition(
        _ item: ODFStyleDefinition,
        into resolved: inout ODFResolvedStyle,
        recordExplicitFlags: Bool
    ) {
        applyBuiltInStyleName(item.name, into: &resolved)
        if let masterPage = item.masterPage { resolved.masterPage = masterPage }
        if let before = item.breakBefore { resolved.breakBefore = before }
        if let after = item.breakAfter { resolved.breakAfter = after }
        if let lvl = item.defaultOutlineLevel { resolved.outlineLevel = lvl }
        if let font = item.fontName { resolved.fontName = font }
        if let size = item.fontSize { resolved.fontSize = size }
        if let ratio = item.fontPercent { resolved.fontSize = min(1638, (resolved.fontSize ?? 12) * ratio) }
        if item.family == "paragraph" {
            resolved.paragraph.apply(item, fontSize: resolved.fontSize, relativeTabs: relativeTabs)
        }
        if let color = item.fontColor { resolved.fontColor = color }
        if let bold = item.isBold {
            resolved.isBold = bold
            if recordExplicitFlags { resolved.explicitBold = bold }
        }
        if let italic = item.isItalic {
            resolved.isItalic = italic
            if recordExplicitFlags { resolved.explicitItalic = italic }
        }
        if let uline = item.isUnderline {
            resolved.isUnderline = uline
            if recordExplicitFlags { resolved.explicitUnderline = uline }
        }
        if let align = item.alignment { resolved.alignment = align }
        if let bgVal = item.backgroundColor { resolved.backgroundColor = bgVal }
        if let colW = item.columnWidthPoints { resolved.columnWidthPoints = colW }
        if let rowH = item.rowHeightPoints { resolved.rowHeightPoints = rowH }
        if let disp = item.tableDisplay { resolved.tableDisplay = disp }
        if let dataName = item.dataStyleName, let fmt = dataFormats[dataName] { resolved.numberFormat = fmt }
    }

    private func applyBuiltInStyleName(_ name: String, into resolved: inout ODFResolvedStyle) {
        let norm = name.replacingOccurrences(of: "_20_", with: " ").lowercased()
        if norm == "title" {
            resolved.isTitle = true
        } else if norm.hasPrefix("heading "),
                  let lvl = Int(norm.dropFirst("heading ".count).trimmingCharacters(in: .whitespaces)),
                  (1 ... 9).contains(lvl) {
            resolved.outlineLevel = lvl
        }
    }

    func listStart(styleName: String?, level: Int) -> Int {
        styleName.flatMap { listStarts[$0]?[level + 1] } ?? 1
    }

    func isNumberedList(styleName: String?, level: Int) -> Bool {
        guard let name = styleName, let map = listLevelNumbered[name] else { return false }
        return map[level + 1] ?? map[1] ?? false
    }
}
