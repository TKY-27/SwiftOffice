import Foundation

// MARK: - Core Text, Slice, Search, Join, Split and Regex Functions

extension FormulaEvaluationEngine {
    mutating func evaluateTextFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        if let basic = try evaluateCaseAndTrimTextFunction(name: name, arguments: arguments, context: context) {
            return basic
        }
        if let slice = try evaluateSliceAndSearchTextFunction(name: name, arguments: arguments, context: context) {
            return slice
        }
        if let dbcs = try evaluateDBCSOrEastAsianTextFunction(name: name, arguments: arguments, context: context) {
            return dbcs
        }
        if let fmt = try evaluateTextEncodingAndFormatFunction(name: name, arguments: arguments, context: context) {
            return fmt
        }
        return try evaluateJoinSplitAndRegexTextFunction(name: name, arguments: arguments, context: context)
    }

    // Excel maps one scalar at a time and leaves Greek Extended letters unchanged.
    private static func excelCase(_ text: String, upper: Bool) -> String {
        if text.utf8.allSatisfy({ $0 < 128 }) { return upper ? text.uppercased() : text.lowercased() }
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if (0x1F00...0x1FFF).contains(scalar.value) {
                result.append(scalar)
            } else if !upper && scalar == "İ" {
                result.append("i")
            } else if upper && "άέήίόύώ".unicodeScalars.contains(scalar) {
                result.append(contentsOf: scalar.properties.uppercaseMapping.decomposedStringWithCanonicalMapping.unicodeScalars.prefix(1))
            } else {
                let mapping = upper ? scalar.properties.uppercaseMapping : scalar.properties.lowercaseMapping
                let mapped = mapping.unicodeScalars
                // A case pair must fit in one scalar in both directions (ß and ligatures).
                if mapped.count == 1, let target = mapped.first,
                   upper || target.properties.uppercaseMapping.unicodeScalars.count == 1 {
                    result.append(target)
                } else {
                    result.append(scalar)
                }
            }
        }
        return String(result)
    }

    // MARK: - Case, Length, Trim, Clean, Repeat and Comparison

    private mutating func evaluateCaseAndTrimTextFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        let textUnit = self.textUnit
        switch name {
        case "LEN":
            return try liftUnaryString(arguments, context: context) { .number(Double(textUnit.count($0))) }
        case "LOWER":
            return try liftUnaryString(arguments, context: context) { text in
                let simple = text.contains("Σ")
                    ? text.replacingOccurrences(of: #"Σ(?!\p{L})"#, with: "ς", options: .regularExpression)
                    : text
                return .text(Self.excelCase(simple, upper: false))
            }
        case "UPPER":
            return try liftUnaryString(arguments, context: context) { .text(Self.excelCase($0, upper: true)) }
        case "PROPER":
            return try liftUnaryString(arguments, context: context) { .text(Self.toProperCase($0)) }
        case "TRIM":
            return try liftUnaryString(arguments, context: context) { .text(Self.excelTrimSpaces($0)) }
        case "CLEAN":
            return try liftUnaryString(arguments, context: context) { .text(Self.cleanControlChars($0)) }
        case "ENCODEURL":
            return try liftUnaryString(arguments, context: context) { .text(Self.percentEncoded($0)) }
        case "REPT":
            return try liftArgs(arguments, arity: 2...2, context: context) { a throws(ExcelError) in
                let s = try a.str(0), n = trunc(try a.num(1))
                guard (0...32_767).contains(n), Double(s.utf16.count) * n <= 32_767 else { throw .value }
                return .text(String(repeating: s, count: Int(n)))
            }
        case "EXACT":
            return try liftArgs(arguments, arity: 2...2, context: context) { a throws(ExcelError) in
                .boolean(try a.str(0).unicodeScalars.elementsEqual(try a.str(1).unicodeScalars))
            }
        default:
            return nil
        }
    }

    private static func percentEncoded(_ text: String) -> String {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: plain) ?? text
    }

    private static func toProperCase(_ str: String) -> String {
        var out = "", capNext = true
        for ch in str {
            if ch.isLetter {
                out += capNext ? String(ch).uppercased() : String(ch).lowercased()
                capNext = false
            } else {
                out.append(ch)
                capNext = true
            }
        }
        return out
    }

    private static func excelTrimSpaces(_ str: String) -> String {
        var out = "", inSpace = true
        for ch in str {
            if ch == " " {
                if !inSpace { out.append(" "); inSpace = true }
            } else {
                out.append(ch); inSpace = false
            }
        }
        if out.last == " " { out.removeLast() }
        return out
    }

    private static func cleanControlChars(_ str: String) -> String {
        var views = String.UnicodeScalarView()
        for s in str.unicodeScalars
            where s.value >= 32 && !(128...159).contains(s.value) {
            views.append(s)
        }
        return String(views)
    }

    // MARK: - Substring Slicing, Search and Replacement

    private mutating func evaluateSliceAndSearchTextFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        let textUnit = self.textUnit
        switch name {
        case "LEFT", "RIGHT":
            let isLeft = (name == "LEFT")
            return try liftArgs(arguments, arity: 1...2, defaults: [1: .number(1)], context: context) { a throws(ExcelError) in
                let s = try a.str(0), n = try a.int(1)
                guard n >= 0 else { throw .value }
                let start = isLeft ? 0 : FormulaTextUnit.codePoint.count(s) - n
                return .text(FormulaTextUnit.codePoint.slice(s, from: start, length: n + min(0, start)))
            }
        case "MID":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let s = try a.str(0), start = try a.int(1), len = try a.int(2)
                guard start >= 1, len >= 0 else { throw .value }
                return .text(textUnit.slice(s, from: start - 1, length: len))
            }
        case "FIND", "SEARCH":
            return try evalFindOrSearch(isSearch: name == "SEARCH", arguments: arguments, context: context)
        case "REPLACE":
            return try liftArgs(arguments, arity: 4...4, context: context) { a throws(ExcelError) in
                let oldText = try a.str(0), start = try a.int(1), count = try a.int(2), newText = try a.str(3)
                guard start >= 1, count >= 0 else { throw .value }
                let before = textUnit.slice(oldText, from: 0, length: start - 1)
                return .text(before + newText + textUnit.slice(oldText, from: start - 1 + count, length: .max))
            }
        case "SUBSTITUTE":
            return try evalSubstitute(arguments: arguments, context: context)
        default:
            return nil
        }
    }

    private mutating func evalFindOrSearch(
        isSearch: Bool,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        let textUnit = self.textUnit
        return try liftArgs(arguments, arity: 2...3, defaults: [2: .number(1)], context: context) { a throws(ExcelError) in
            let needle = try a.str(0), text = try a.str(1), start = try a.int(2)
            guard start >= 1 else { throw .value }
            guard isSearch else {
                guard let position = textUnit.position(of: needle, in: text, from: start) else { throw .value }
                return .number(Double(position))
            }
            guard let skipped = textUnit.codePoints(before: start, in: text),
                  let found = CriteriaMatcher.wildcardSearchSubstring(
                      findPattern: needle, withinText: text, startOneBased: skipped + 1
                  ) else { throw .value }
            let before = FormulaTextUnit.codePoint.slice(text, from: 0, length: found - 1)
            return .number(Double(textUnit.count(before) + 1))
        }
    }

    private mutating func evalSubstitute(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        let replaceAll = arguments.count < 4 || arguments[3] == .omitted
        return try liftArgs(arguments, arity: 3...4, context: context) { a throws(ExcelError) in
            let text = try a.str(0), oldStr = try a.str(1), newStr = try a.str(2)
            if oldStr.isEmpty { return .text(text) }
            if replaceAll {
                let parts = text.components(separatedBy: oldStr)
                guard (parts.count - 1) * newStr.utf16.count <= 32_767 else { throw .value }
                return .limited(parts.joined(separator: newStr))
            }
            let inst = try a.int(3)
            guard inst >= 1 else { throw .value }
            var searchStart = text.startIndex, seen = 0
            while let range = text.range(of: oldStr, range: searchStart..<text.endIndex) {
                seen += 1
                if seen == inst {
                    var copy = text
                    copy.replaceSubrange(range, with: newStr)
                    return .limited(copy)
                }
                searchStart = range.upperBound
            }
            return .text(text)
        }
    }

    // MARK: - Join, Split and Regular Expression Functions

    private mutating func evaluateJoinSplitAndRegexTextFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "CONCATENATE", "CONCAT":
            return try evalConcatOrConcatenate(isConcat: name == "CONCAT", arguments: arguments, context: context)
        case "TEXTJOIN":
            return try evalTextJoin(arguments: arguments, context: context)
        case "TEXTBEFORE", "TEXTAFTER":
            return try evalTextBeforeAfter(isBefore: name == "TEXTBEFORE", arguments: arguments, context: context)
        case "TEXTSPLIT":
            return try evalTextSplit(arguments: arguments, context: context)
        case "REGEXTEST":
            return try evalRegexTest(arguments: arguments, context: context)
        case "REGEXREPLACE":
            return try evalRegexReplace(arguments: arguments, context: context)
        case "REGEXEXTRACT":
            return try evalRegexExtract(arguments: arguments, context: context)
        default:
            return nil
        }
    }

    private mutating func evalConcatOrConcatenate(
        isConcat: Bool,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        guard !arguments.isEmpty else { throw .value }
        var out = ""
        for arg in arguments {
            if !isConcat {
                out += try argString([arg], 0, context: context)
            } else {
                for s in collectAllScalars(arguments: [arg], context: context, clampToUsedBounds: true) {
                    switch coerceToString(s) {
                    case .success(let str): out += str
                    case .failure(let e): throw e
                    }
                }
            }
        }
        return .scalar(.limited(out))
    }

    private mutating func evalTextJoin(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        guard arguments.count >= 3 else { throw .value }
        let delims = valueToMatrix(evaluateAST(arguments[0], context: context)).flatMap { $0 }
        let delimStrs = try coerceScalarListToStrings(delims, dropEmpty: false)
        let ignoreEmpty = try argBool(arguments, 1, context: context)
        var pieces: [String] = []
        for arg in arguments.dropFirst(2) {
            for s in collectAllScalars(arguments: [arg], context: context, clampToUsedBounds: true) {
                if ignoreEmpty && s == .blank { continue }
                switch coerceToString(s) {
                case .success(let str):
                    if ignoreEmpty && str.isEmpty { continue }
                    pieces.append(str)
                case .failure(let e):
                    throw e
                }
            }
        }
        if pieces.isEmpty { return .scalar(.text("")) }
        var out = pieces[0]
        for i in 1..<pieces.count {
            let sep = delimStrs.isEmpty ? "" : delimStrs[(i - 1) % delimStrs.count]
            out += sep + pieces[i]
        }
        return .scalar(.limited(out))
    }

    private mutating func evalTextBeforeAfter(
        isBefore: Bool,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        let defs: [Int: ScalarValue] = [
            2: .number(1), 3: .number(0), 4: .number(0), 5: .error(.na)
        ]
        return try liftArgs(arguments, arity: 2...6, defaults: defs, context: context) { a throws(ExcelError) in
            let text = try a.str(0), delim = try a.str(1)
            let instance = try a.int(2), matchMode = try a.int(3), matchEnd = try a.int(4)
            guard instance != 0,
                  matchMode == 0 || matchMode == 1,
                  matchEnd == 0 || matchEnd == 1 else {
                throw .value
            }
            if delim.isEmpty {
                let positiveOut = isBefore ? "" : text
                let negativeOut = isBefore ? text : ""
                return .text(instance > 0 ? positiveOut : negativeOut)
            }
            let ranges = Self.collectDelimiterRanges(in: text, delim: delim, caseInsensitive: matchMode == 1)
            let targetIdx = instance > 0 ? (instance - 1) : (ranges.count + instance)
            if targetIdx >= 0 && targetIdx < ranges.count {
                let hit = ranges[targetIdx]
                return .text(isBefore ? String(text[..<hit.lowerBound]) : String(text[hit.upperBound...]))
            }
            if matchEnd == 1 && abs(instance) == ranges.count + 1 {
                let positiveOut = isBefore ? text : ""
                let negativeOut = isBefore ? "" : text
                return .text(instance > 0 ? positiveOut : negativeOut)
            }
            return a.value(5)
        }
    }

    private static func collectDelimiterRanges(
        in text: String,
        delim: String,
        caseInsensitive: Bool
    ) -> [Range<String.Index>] {
        let opts: String.CompareOptions = caseInsensitive ? [.caseInsensitive] : []
        var ranges: [Range<String.Index>] = [], cur = text.startIndex
        while cur <= text.endIndex, let r = text.range(of: delim, options: opts, range: cur..<text.endIndex) {
            ranges.append(r)
            if r.isEmpty {
                if r.upperBound == text.endIndex { break }
                cur = text.index(after: r.upperBound)
            } else {
                cur = r.upperBound
            }
        }
        return ranges
    }

    func coerceScalarListToStrings(_ scalars: [ScalarValue], dropEmpty: Bool) throws(ExcelError) -> [String] {
        var out: [String] = []
        out.reserveCapacity(scalars.count)
        for item in scalars {
            switch coerceToString(item) {
            case .success(let str):
                if !dropEmpty || !str.isEmpty { out.append(str) }
            case .failure(let err):
                throw err
            }
        }
        return out
    }

    private mutating func evalTextSplit(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...6)
        let text = try argString(arguments, 0, context: context)
        let colDelims: [String] = if arguments[1] == .omitted {
            []
        } else {
            try coerceScalarListToStrings(
                valueToMatrix(evaluateAST(arguments[1], context: context)).flatMap { $0 },
                dropEmpty: true
            )
        }
        let rowDelims: [String] = if arguments.count >= 3 && arguments[2] != .omitted {
            try coerceScalarListToStrings(
                valueToMatrix(evaluateAST(arguments[2], context: context)).flatMap { $0 },
                dropEmpty: true
            )
        } else {
            []
        }
        guard !colDelims.isEmpty || !rowDelims.isEmpty else { throw .value }
        let ignoreEmpty = try argBool(arguments, 3, default: false, context: context)
        let matchMode = try argInt(arguments, 4, default: 0, context: context)
        guard matchMode == 0 || matchMode == 1 else { throw .value }
        let opts: String.CompareOptions = matchMode == 1 ? [.caseInsensitive] : []

        let rowStrings = rowDelims.isEmpty
            ? [text]
            : Self.splitStringByDelimiters(text, delims: rowDelims, options: opts, ignoreEmpty: ignoreEmpty)
        let splitRows = rowStrings.map { rowStr in
            colDelims.isEmpty
                ? [rowStr]
                : Self.splitStringByDelimiters(rowStr, delims: colDelims, options: opts, ignoreEmpty: ignoreEmpty)
        }
        let maxCols = splitRows.map(\.count).max() ?? 0
        if splitRows.isEmpty || maxCols == 0 { return .scalar(.text("")) }
        let pad = splitRows.contains { $0.count < maxCols } ? padding(arguments, 5, context: context) : .blank
        let out: [[ScalarValue]] = splitRows.map { r in
            (0..<maxCols).map { c in c < r.count ? .text(r[c]) : pad }
        }
        return (out.count == 1 && out[0].count == 1) ? .scalar(out[0][0]) : .array(out)
    }

    private static func splitStringByDelimiters(
        _ src: String,
        delims: [String],
        options: String.CompareOptions,
        ignoreEmpty: Bool
    ) -> [String] {
        guard !delims.isEmpty else { return [src] }
        var tokens: [String] = [], cur = src.startIndex
        while cur <= src.endIndex {
            if let hit = earliestDelimiterMatch(in: src, from: cur, delims: delims, options: options) {
                let piece = String(src[cur..<hit.lowerBound])
                if !(ignoreEmpty && piece.isEmpty) { tokens.append(piece) }
                cur = hit.upperBound
                if cur == src.endIndex {
                    if !ignoreEmpty { tokens.append("") }
                    break
                }
            } else {
                let tail = String(src[cur..<src.endIndex])
                if !(ignoreEmpty && tail.isEmpty) { tokens.append(tail) }
                break
            }
        }
        return tokens
    }

    private static func earliestDelimiterMatch(
        in src: String,
        from cur: String.Index,
        delims: [String],
        options: String.CompareOptions
    ) -> Range<String.Index>? {
        var best: Range<String.Index>?
        for d in delims {
            guard let r = src.range(of: d, options: options, range: cur..<src.endIndex) else { continue }
            if let b = best {
                let rLen = src.distance(from: r.lowerBound, to: r.upperBound)
                let bLen = src.distance(from: b.lowerBound, to: b.upperBound)
                if r.lowerBound < b.lowerBound || (r.lowerBound == b.lowerBound && rLen > bLen) {
                    best = r
                }
            } else {
                best = r
            }
        }
        return best
    }

    /// Excel uses PCRE2. For a pattern with syntax that only PCRE2 knows, the saved result stays.
    private static func regularExpression(
        _ pattern: String, options: NSRegularExpression.Options, missing: MissingInput
    ) throws(ExcelError) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern, options: options)
        } catch {
            if needsPCRE2(pattern) { missing.wasNeeded = true }
            throw .value
        }
    }

    /// Whether the pattern has verbs such as `(*SKIP)`, recursion, conditions, branch reset, other spellings of named groups,
    /// or escapes such as `\K`, which the regular expressions of Foundation lack.
    private static func needsPCRE2(_ pattern: String) -> Bool {
        let chars = Array(pattern)
        var index = 0, isInClass = false
        while index < chars.count {
            let next = index + 1 < chars.count ? chars[index + 1] : " "
            switch chars[index] {
            case "\\":
                if !isInClass, "KgkoCF".contains(next) { return true }
                index += 1
            case "[": isInClass = true
            case "]": isInClass = false
            case "(" where !isInClass:
                if next == "*" { return true }
                guard next == "?", index + 2 < chars.count else { break }
                let kind = chars[index + 2]
                if "|R&P(C'+".contains(kind) || kind.isNumber { return true }
                if kind == "-", index + 3 < chars.count, chars[index + 3].isNumber { return true }
            default: break
            }
            index += 1
        }
        return false
    }

    private mutating func evalRegexTest(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        let missing = missingInput
        return try liftArgs(arguments, arity: 2...3, defaults: [2: .number(0)], context: context) { a throws(ExcelError) in
            let text = try a.str(0), pat = try a.str(1), cm = try a.int(2)
            guard cm == 0 || cm == 1 else { throw .value }
            if pat.isEmpty { return .boolean(true) }
            let regOpts: NSRegularExpression.Options = cm == 1 ? [.caseInsensitive] : []
            let reg = try Self.regularExpression(pat, options: regOpts, missing: missing)
            let nr = NSRange(text.startIndex..<text.endIndex, in: text)
            return .boolean(reg.firstMatch(in: text, options: [], range: nr) != nil)
        }
    }

    private mutating func evalRegexReplace(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        let defs: [Int: ScalarValue] = [3: .number(0), 4: .number(0)], missing = missingInput
        return try liftArgs(arguments, arity: 3...5, defaults: defs, context: context) { a throws(ExcelError) in
            let text = try a.str(0), pat = try a.str(1), repl = try a.str(2)
            let occ = try a.int(3), cm = try a.int(4)
            guard cm == 0 || cm == 1 else { throw .value }
            if pat.isEmpty { return .text(text) }
            let regOpts: NSRegularExpression.Options = cm == 1 ? [.caseInsensitive] : []
            let reg = try Self.regularExpression(pat, options: regOpts, missing: missing)
            let nr = NSRange(text.startIndex..<text.endIndex, in: text)
            if occ == 0 {
                return .text(reg.stringByReplacingMatches(in: text, options: [], range: nr, withTemplate: repl))
            }
            let matches = reg.matches(in: text, options: [], range: nr)
            let idx = occ > 0 ? (occ - 1) : (matches.count + occ)
            guard idx >= 0 && idx < matches.count, let sr = Range(matches[idx].range, in: text) else {
                return .text(text)
            }
            let exp = reg.replacementString(for: matches[idx], in: text, offset: 0, template: repl)
            var res = text
            res.replaceSubrange(sr, with: exp)
            return .text(res)
        }
    }

    private mutating func evalRegexExtract(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...4)
        let returnMode = try argInt(arguments, 2, default: 0, context: context)
        let caseMode = try argInt(arguments, 3, default: 0, context: context)
        guard (0...2).contains(returnMode), caseMode == 0 || caseMode == 1 else { throw .value }
        let regOpts: NSRegularExpression.Options = caseMode == 1 ? [.caseInsensitive] : []
        if returnMode == 0 {
            let missing = missingInput
            return try liftArgs([arguments[0], arguments[1]], arity: 2...2, context: context) { a throws(ExcelError) in
                let text = try a.str(0), pat = try a.str(1)
                if pat.isEmpty { return .text("") }
                let reg = try Self.regularExpression(pat, options: regOpts, missing: missing)
                let nr = NSRange(text.startIndex..<text.endIndex, in: text)
                guard let hit = reg.firstMatch(in: text, options: [], range: nr),
                      let sr = Range(hit.range, in: text) else {
                    throw .na
                }
                return .text(String(text[sr]))
            }
        }
        return try evalRegexExtractArray(
            arguments: arguments,
            returnMode: returnMode,
            regOpts: regOpts,
            context: context
        )
    }

    private mutating func evalRegexExtractArray(
        arguments: [FormulaAST],
        returnMode: Int,
        regOpts: NSRegularExpression.Options,
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        let text = try argString(arguments, 0, context: context)
        let pat = try argString(arguments, 1, context: context)
        if pat.isEmpty {
            if returnMode == 2 { throw .na }
            return .array([[.text("")]])
        }
        let reg = try Self.regularExpression(pat, options: regOpts, missing: missingInput)
        let nr = NSRange(text.startIndex..<text.endIndex, in: text)
        if returnMode == 1 {
            let matches = reg.matches(in: text, options: [], range: nr)
            guard !matches.isEmpty else { throw .na }
            let row: [ScalarValue] = matches.map { m in
                Range(m.range, in: text).map { .text(String(text[$0])) } ?? .text("")
            }
            return .array([row])
        }
        guard reg.numberOfCaptureGroups > 0, let first = reg.firstMatch(in: text, options: [], range: nr) else {
            throw .na
        }
        let caps = (1...reg.numberOfCaptureGroups).map { grp -> ScalarValue in
            let r = first.range(at: grp)
            if r.location != NSNotFound, let sr = Range(r, in: text) {
                return .text(String(text[sr]))
            }
            return .text("")
        }
        return .array([caps])
    }
}
