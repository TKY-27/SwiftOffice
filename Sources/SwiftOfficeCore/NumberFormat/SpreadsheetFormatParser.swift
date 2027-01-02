import Foundation

// MARK: - Format AST and Section Tokenizer

enum ComparisonOperator: Sendable, Equatable {
    case equal, notEqual, lessThan, lessOrEqual, greaterThan, greaterOrEqual

    func evaluate(_ lhs: Double, _ rhs: Double) -> Bool {
        switch self {
        case .equal: return lhs == rhs
        case .notEqual: return lhs != rhs
        case .lessThan: return lhs < rhs
        case .lessOrEqual: return lhs <= rhs
        case .greaterThan: return lhs > rhs
        case .greaterOrEqual: return lhs >= rhs
        }
    }

    func isExclusivelyNegative(threshold: Double) -> Bool {
        switch self {
        case .lessThan: return threshold <= 0.0
        case .lessOrEqual: return threshold < 0.0
        case .equal: return threshold < 0.0
        case .notEqual, .greaterThan, .greaterOrEqual: return false
        }
    }

    func excludesAllNegatives(threshold: Double) -> Bool {
        switch self {
        case .greaterThan, .greaterOrEqual, .equal: return threshold >= 0.0
        case .lessThan, .lessOrEqual, .notEqual: return false
        }
    }
}

struct SectionCondition: Sendable, Equatable {
    let op: ComparisonOperator
    let threshold: Double

    func matches(_ value: Double) -> Bool { op.evaluate(value, threshold) }
    var isExclusivelyNegative: Bool { op.isExclusivelyNegative(threshold: threshold) }
    var excludesAllNegatives: Bool { op.excludesAllNegatives(threshold: threshold) }

    static func parse(_ content: String) -> SectionCondition? {
        let s = content.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        let op: ComparisonOperator
        let rest: Substring
        if s.hasPrefix("<>") {
            op = .notEqual; rest = s.dropFirst(2)
        } else if s.hasPrefix("<=") {
            op = .lessOrEqual; rest = s.dropFirst(2)
        } else if s.hasPrefix(">=") {
            op = .greaterOrEqual; rest = s.dropFirst(2)
        } else if s.hasPrefix("<") {
            op = .lessThan; rest = s.dropFirst(1)
        } else if s.hasPrefix(">") {
            op = .greaterThan; rest = s.dropFirst(1)
        } else if s.hasPrefix("=") {
            op = .equal; rest = s.dropFirst(1)
        } else {
            return nil
        }
        guard let value = Double(rest.trimmingCharacters(in: .whitespaces)), value.isFinite else {
            return nil
        }
        return SectionCondition(op: op, threshold: value)
    }
}

enum NumeralTransliteration: Sendable, Equatable {
    case dbNum1, dbNum2, dbNum3

    func apply(to text: String) -> String {
        let table: [Character]
        switch self {
        case .dbNum1: table = ["〇", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
        case .dbNum2: table = ["〇", "壱", "弐", "参", "四", "伍", "六", "七", "八", "九"]
        case .dbNum3: table = ["０", "１", "２", "３", "４", "５", "６", "７", "８", "９"]
        }
        var out = String()
        out.reserveCapacity(text.count)
        for ch in text {
            if let ascii = ch.asciiValue, ascii >= 48, ascii <= 57 {
                out.append(table[Int(ascii - 48)])
            } else {
                out.append(ch)
            }
        }
        return out
    }

    /// Positional Kanji for a grouped integer part; `nil` keeps digit placeholders (DBNum3, zero, overflow).
    func positionalGroupedInteger(_ digits: String) -> String? {
        guard self != .dbNum3, let value = Int64(digits), value > 0, value < 10_000_000_000_000_000 else { return nil }
        return formatPositionalInteger(value)
    }

    func formatPositionalInteger(_ n: Int64) -> String {
        if n == 0 { return self == .dbNum3 ? "０" : "〇" }
        if self == .dbNum3 && abs(n) < 10_000 { return apply(to: String(abs(n))) }
        let digits: [String]
        let smallUnits: [String]
        let largeUnits: [String]
        let omitOneBeforeSmallUnit: Bool
        switch self {
        case .dbNum1:
            digits = ["", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
            smallUnits = ["", "十", "百", "千"]
            largeUnits = ["", "万", "億", "兆"]
            omitOneBeforeSmallUnit = true
        case .dbNum2:
            digits = ["", "壱", "弐", "参", "四", "伍", "六", "七", "八", "九"]
            smallUnits = ["", "拾", "百", "阡"]
            largeUnits = ["", "萬", "億", "兆"]
            omitOneBeforeSmallUnit = false
        case .dbNum3:
            digits = ["", "１", "２", "３", "４", "５", "６", "７", "８", "９"]
            smallUnits = ["", "十", "百", "千"]
            largeUnits = ["", "万", "億", "兆"]
            omitOneBeforeSmallUnit = false
        }

        var remaining = abs(n)
        var groupIndex = 0
        var groups: [String] = []
        while remaining > 0 && groupIndex < largeUnits.count {
            let chunk = Int(remaining % 10_000)
            remaining /= 10_000
            if chunk > 0 {
                var s = ""
                let positions = [
                    (chunk / 1000, 3),
                    ((chunk / 100) % 10, 2),
                    ((chunk / 10) % 10, 1),
                    (chunk % 10, 0)
                ]
                for (d, uIdx) in positions where d > 0 {
                    if uIdx > 0 && d == 1 && omitOneBeforeSmallUnit {
                        s += smallUnits[uIdx]
                    } else {
                        s += digits[d] + smallUnits[uIdx]
                    }
                }
                s += largeUnits[groupIndex]
                groups.append(s)
            }
            groupIndex += 1
        }
        return groups.reversed().joined()
    }

    func formatPositionalGeneral(_ absValue: Double, fallback: String) -> String {
        guard absValue.isFinite, absValue >= 0, absValue < 1e16 else {
            return apply(to: fallback)
        }
        let canon = SpreadsheetFormat.canonicalNumberString(absValue)
        if !canon.contains("E") && !canon.contains("e") {
            let parts = canon.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
            if let intVal = Int64(parts[0]) {
                let intStr = formatPositionalInteger(intVal)
                if parts.count == 2 && !parts[1].isEmpty {
                    return intStr + "." + apply(to: String(parts[1]))
                }
                return intStr
            }
        } else if absValue >= 1.0 && absValue.truncatingRemainder(dividingBy: 1) == 0 {
            return formatPositionalInteger(Int64(absValue))
        }
        return apply(to: fallback)
    }
}

enum RawToken: Sendable, Equatable {
    case literal(String)
    case padding(Character)
    case repeatFill(Character)
    case textPlaceholder
    case general
    case elapsedHours(Int)
    case elapsedMinutes(Int)
    case elapsedSeconds(Int)
    case unquoted(String)
}

package enum DateToken: Sendable, Equatable {
    case literal(String)
    case padding(Character)
    case repeatFill(Character)
    case year(Int)
    case month(Int)
    case day(Int)
    case japaneseWeekday(Int)
    case eraName(Int)
    case eraYear(Int)
    case hour(Int)
    case minute(Int)
    case second(Int)
    case fractionalSecond(Int)
    case elapsedHours(Int)
    case elapsedMinutes(Int)
    case elapsedSeconds(Int)
    case amPm(amText: String, pmText: String)
}

enum SectionKind: Sendable, Equatable {
    case general
    case dateTime(tokens: [DateToken], is12Hour: Bool, fractionalSecondDigits: Int)
    case scientific(ScientificSpec)
    case fraction(FractionSpec)
    case decimal(DecimalSpec)
    case literalOrTextOnly
}

enum PlaceholderKind: Sendable, Equatable {
    case zero, hash, question
}

enum AffixPiece: Sendable, Equatable {
    case literal(String)
    case padding(Character)
    case repeatFill(Character)
    case percent
    case textPlaceholder
}

struct DecimalSpec: Sendable, Equatable {
    let prefix: [AffixPiece]
    let integerPlaceholders: [PlaceholderKind]
    let integerInterleavedAfter: [[AffixPiece]]
    let hasDecimalPoint: Bool
    let affixImmediatelyAfterDot: [AffixPiece]
    let fractionalPlaceholders: [PlaceholderKind]
    let fractionalInterleavedAfter: [[AffixPiece]]
    let suffix: [AffixPiece]
    let useGrouping: Bool
    let thousandScaleCount: Int
    let percentCount: Int
    let hasExplicitMinusInPrefix: Bool
}

struct ScientificSpec: Sendable, Equatable {
    let mantissa: DecimalSpec
    let exponentChar: Character
    let alwaysShowExponentSign: Bool
    let exponent: DecimalSpec
}

struct FractionSpec: Sendable, Equatable {
    let prefix: [AffixPiece]
    let integerPlaceholders: [PlaceholderKind]
    let integerInterleavedAfter: [[AffixPiece]]
    let separatorBetweenIntAndNum: [AffixPiece]
    let numeratorPlaceholders: [PlaceholderKind]
    let preSlashAffix: [AffixPiece]
    let postSlashAffix: [AffixPiece]
    let fixedDenominator: Int64?
    let denominatorPlaceholders: [PlaceholderKind]
    let suffix: [AffixPiece]
    let useGrouping: Bool
    let percentCount: Int
    let hasExplicitMinusInPrefix: Bool
}

struct FormatSection: Sendable, Equatable {
    let colorHex: String?
    let condition: SectionCondition?
    let localeCodeHex: String?
    let useJapaneseGannen: Bool
    let transliteration: NumeralTransliteration?
    let rawTokens: [RawToken]
    let kind: SectionKind
    let containsTextPlaceholder: Bool
    let isGeneralOnly: Bool
    let isDirectiveOnly: Bool
}

extension SpreadsheetFormat {
    /// The parts of a format for positive and negative numbers, zero and text, as they are written.
    package static func sections(of code: String) -> [String] { ParsedFormat.splitSections(code) }

    /// The fields of one section and its language, such as `411` or `ja-JP`. `nil` if it is not for dates or times.
    package static func dateTokens(in section: String) -> (tokens: [DateToken], language: String?)? {
        guard let parsed = ParsedFormat.parse(section).sections.first, case .dateTime(let tokens, _, _) = parsed.kind else { return nil }
        return (tokens, parsed.localeCodeHex)
    }
}

package struct ParsedFormat: Sendable, Equatable {
    let sections: [FormatSection]
    private let calendarDateMask: UInt8

    init(sections: [FormatSection]) {
        self.sections = sections
        var mask: UInt8 = 0
        for (index, section) in sections.prefix(3).enumerated() {
            if case .dateTime(let tokens, _, _) = section.kind, tokens.contains(where: Self.isCalendarDateToken) {
                mask |= 1 << index
            }
        }
        calendarDateMask = mask
    }

    func numericSection(for value: Double) -> (index: Int, conditional: Bool)? {
        let numeric = sections.prefix(3)
        guard !numeric.isEmpty else { return nil }
        if numeric.contains(where: { $0.condition != nil }) {
            guard let index = numeric.firstIndex(where: { $0.condition?.matches(value) ?? true }) else { return nil }
            return (index, true)
        }
        if value < 0 && numeric.count > 1 { return (1, false) }
        return (value == 0 && numeric.count == 3 ? 2 : 0, false)
    }

    /// A literal such as the accounting dash is visible. Ignore only whitespace, padding and repeat fill.
    package func masks(_ value: SpreadsheetValue) -> Bool {
        func blankNumber(_ section: FormatSection) -> Bool {
            guard section.kind == .literalOrTextOnly, !section.containsTextPlaceholder else { return false }
            return SpreadsheetFormat.renderLiteralOnlySection(section, prependMinus: false, fillWidth: nil).text.allSatisfy(\.isWhitespace)
        }
        switch value {
        case .number(let number):
            guard let chosen = numericSection(for: number) else { return false }
            return blankNumber(sections[chosen.index])
        case .empty:
            // An uncached formula can return text or a number of either sign.
            guard sections.prefix(3).allSatisfy(blankNumber) else { return false }
            fallthrough
        case .text, .boolean:
            guard sections.count == 4 else { return false }
            return SpreadsheetFormat.renderTextSection(sections[3], text: "x", fillWidth: nil).text.allSatisfy(\.isWhitespace)
        case .error:
            return false
        }
    }

    private static func isCalendarDateToken(_ token: DateToken) -> Bool {
        switch token {
        case .year, .month, .day, .japaneseWeekday, .eraName, .eraYear: return true
        default: return false
        }
    }

    /// True if any section can format a numeric value as a calendar date.
    package var canBeCalendarDate: Bool { calendarDateMask != 0 }

    // A clock or elapsed time is measured in days from zero, independent of the workbook epoch.
    package func isCalendarDate(_ value: Double) -> Bool {
        guard canBeCalendarDate, let chosen = numericSection(for: value) else { return false }
        return calendarDateMask & (1 << chosen.index) != 0
    }

    package static func parse(_ formatCode: String) -> ParsedFormat {
        ParsedFormatCache.shared.get(formatCode)
    }

    static func parseUncached(_ formatCode: String) -> ParsedFormat {
        let rawSections = splitSections(formatCode)
        let limited = Array(rawSections.prefix(4))
        return ParsedFormat(sections: limited.map { parseSection($0) })
    }

    static func splitSections(_ formatCode: String) -> [String] {
        var result: [String] = []
        var current = String()
        let chars = Array(formatCode)
        var i = 0
        var inQuotes = false
        var inBrackets = false

        while i < chars.count {
            let ch = chars[i]
            if inQuotes {
                current.append(ch)
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        current.append("\""); i += 2; continue
                    }
                    inQuotes = false
                }
                i += 1
                continue
            }
            if inBrackets {
                current.append(ch)
                if ch == "]" { inBrackets = false }
                i += 1
                continue
            }
            switch ch {
            case "\"":
                inQuotes = true; current.append(ch); i += 1
            case "[":
                inBrackets = true; current.append(ch); i += 1
            case "\\", "_", "*":
                current.append(ch)
                if i + 1 < chars.count { current.append(chars[i + 1]); i += 2 } else { i += 1 }
            case ";":
                result.append(current); current = ""; i += 1
            default:
                current.append(ch); i += 1
            }
        }
        result.append(current)
        return result
    }

    private static func parseSection(_ sectionString: String) -> FormatSection {
        let chars = Array(sectionString)
        var i = 0
        var colorHex: String?
        var condition: SectionCondition?
        var localeCodeHex: String?
        var useGannen = false
        var transliteration: NumeralTransliteration?
        var rawTokens: [RawToken] = []
        var unquotedBuffer = String()

        func flushUnquoted() {
            guard !unquotedBuffer.isEmpty else { return }
            appendUnquotedWithGeneralSplit(unquotedBuffer, into: &rawTokens)
            unquotedBuffer.removeAll(keepingCapacity: true)
        }

        while i < chars.count {
            let ch = chars[i]
            if ch == "\"" {
                flushUnquoted()
                i += 1
                var lit = String()
                while i < chars.count {
                    if chars[i] == "\"" {
                        i += 1; break
                    }
                    lit.append(chars[i]); i += 1
                }
                if !lit.isEmpty { rawTokens.append(.literal(lit)) }
            } else if ch == "\\" {
                flushUnquoted()
                if i + 1 < chars.count { rawTokens.append(.literal(String(chars[i + 1]))); i += 2 } else { i += 1 }
            } else if ch == "_" {
                flushUnquoted()
                if i + 1 < chars.count { rawTokens.append(.padding(chars[i + 1])); i += 2 } else { i += 1 }
            } else if ch == "*" {
                flushUnquoted()
                if i + 1 < chars.count { rawTokens.append(.repeatFill(chars[i + 1])); i += 2 } else { i += 1 }
            } else if ch == "@" {
                flushUnquoted(); rawTokens.append(.textPlaceholder); i += 1
            } else if ch == "[" {
                flushUnquoted()
                var end = i + 1
                while end < chars.count && chars[end] != "]" { end += 1 }
                if end < chars.count {
                    classifyBracketContent(
                        String(chars[(i + 1)..<end]),
                        colorHex: &colorHex,
                        condition: &condition,
                        localeCodeHex: &localeCodeHex,
                        useGannen: &useGannen,
                        transliteration: &transliteration,
                        rawTokens: &rawTokens
                    )
                    i = end + 1
                } else {
                    unquotedBuffer.append(ch); i += 1
                }
            } else {
                unquotedBuffer.append(ch); i += 1
            }
        }
        flushUnquoted()

        let isDirectiveOnly = rawTokens.isEmpty && (colorHex != nil || condition != nil) && !sectionString.contains("\"")
        if rawTokens.isEmpty && (transliteration != nil || isDirectiveOnly) { rawTokens.append(.general) }
        let hasTextPlaceholder = rawTokens.contains(.textPlaceholder)
        let hasGeneral = rawTokens.contains(.general)
        let kind = classifySectionKind(rawTokens)
        let isGeneralOnly: Bool = {
            guard hasGeneral else { return false }
            if case .general = kind { return true }
            return false
        }()

        return FormatSection(
            colorHex: colorHex,
            condition: condition,
            localeCodeHex: localeCodeHex,
            useJapaneseGannen: useGannen,
            transliteration: transliteration,
            rawTokens: rawTokens,
            kind: kind,
            containsTextPlaceholder: hasTextPlaceholder,
            isGeneralOnly: isGeneralOnly,
            isDirectiveOnly: isDirectiveOnly
        )
    }

    private static func appendUnquotedWithGeneralSplit(_ text: String, into tokens: inout [RawToken]) {
        let chars = Array(text)
        let lower = Array(text.lowercased())
        let targets: [[Character]] = [
            ["g", "e", "n", "e", "r", "a", "l"],
            ["g", "/", "標", "準"],
            ["g", "/", "通", "用", "格", "式"],
            ["g", "/", "표", "준"]
        ]
        var i = 0
        var runStart = 0
        while i < chars.count {
            if let matched = targets.first(where: {
                i + $0.count <= chars.count && Array(lower[i..<(i + $0.count)]) == $0
            }) {
                if runStart < i { tokens.append(.unquoted(String(chars[runStart..<i]))) }
                tokens.append(.general)
                i += matched.count
                runStart = i
            } else {
                i += 1
            }
        }
        if runStart < chars.count {
            tokens.append(.unquoted(String(chars[runStart..<chars.count])))
        }
    }

    private static func classifyBracketContent(
        _ content: String,
        colorHex: inout String?,
        condition: inout SectionCondition?,
        localeCodeHex: inout String?,
        useGannen: inout Bool,
        transliteration: inout NumeralTransliteration?,
        rawTokens: inout [RawToken]
    ) {
        let trimmed = content.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let lower = trimmed.lowercased()

        if lower.allSatisfy({ $0 == "h" }) { rawTokens.append(.elapsedHours(lower.count)); return }
        if lower.allSatisfy({ $0 == "m" }) { rawTokens.append(.elapsedMinutes(lower.count)); return }
        if lower.allSatisfy({ $0 == "s" }) { rawTokens.append(.elapsedSeconds(lower.count)); return }

        if content.hasPrefix("$") {
            let afterDollar = content.dropFirst()
            if let dashIdx = afterDollar.firstIndex(of: "-") {
                let currencySymbol = String(afterDollar[..<dashIdx])
                let localePart = String(afterDollar[afterDollar.index(after: dashIdx)...])
                    .trimmingCharacters(in: .whitespaces)
                if !currencySymbol.isEmpty { rawTokens.append(.literal(currencySymbol)) }
                if !localePart.isEmpty {
                    localeCodeHex = localePart
                    if let lcid = UInt64(localePart, radix: 16), (lcid & 0x0008_0000) != 0 {
                        useGannen = true
                    } else if localePart.lowercased().contains("-x-gannen") {
                        useGannen = true
                    }
                }
            } else if !afterDollar.isEmpty {
                rawTokens.append(.literal(String(afterDollar)))
            }
            return
        }

        switch lower {
        case "dbnum1": transliteration = .dbNum1; return
        case "dbnum2": transliteration = .dbNum2; return
        case "dbnum3": transliteration = .dbNum3; return
        default: break
        }

        if let resolvedColor = SpreadsheetFormat.colorHex(forToken: trimmed) {
            colorHex = resolvedColor
            return
        }
        if condition == nil, let parsedCond = SectionCondition.parse(trimmed) {
            condition = parsedCond
        }
    }

    // MARK: Section Classification

    private static func classifySectionKind(_ rawTokens: [RawToken]) -> SectionKind {
        if rawTokens.contains(.general) {
            return .general
        }
        if let dt = tryBuildDateTimeSectionKind(rawTokens) {
            return dt
        }
        if let sci = tryBuildScientificSpec(rawTokens) {
            return .scientific(sci)
        }
        if let frac = tryBuildFractionSpec(rawTokens) {
            return .fraction(frac)
        }
        if let dec = tryBuildDecimalSpec(rawTokens) {
            return .decimal(dec)
        }
        return .literalOrTextOnly
    }

    private static func matchesAmPm(_ chars: [Character], at index: Int) -> (length: Int, am: String, pm: String)? {
        if index + 5 <= chars.count {
            let c0 = chars[index], c1 = chars[index + 1], c2 = chars[index + 2]
            let c3 = chars[index + 3], c4 = chars[index + 4]
            if c0.lowercased() == "a" && c1.lowercased() == "m" && c2 == "/" &&
               c3.lowercased() == "p" && c4.lowercased() == "m" {
                return (5, "AM", "PM")
            }
        }
        if index + 3 <= chars.count {
            let c0 = chars[index], c1 = chars[index + 1], c2 = chars[index + 2]
            if c0.lowercased() == "a" && c1 == "/" && c2.lowercased() == "p" {
                return (3, String(c0), String(c2))
            }
        }
        return nil
    }

    private struct DateTimeScanState {
        var tokens: [DateToken] = []
        var is12Hour = false
        var maxFracSecondDigits = 0
        var hasDateOrElapsedField = false
        var seenDigitPlaceholder = false
    }

    /// Single-pass Date/Time recognizer & builder (disambiguates scientific `0.00E+00` from Japanese era `e`).
    private static func tryBuildDateTimeSectionKind(_ rawTokens: [RawToken]) -> SectionKind? {
        var state = DateTimeScanState()

        for raw in rawTokens {
            switch raw {
            case .literal(let s): state.tokens.append(.literal(s))
            case .padding(let c): state.tokens.append(.padding(c))
            case .repeatFill(let c): state.tokens.append(.repeatFill(c))
            case .textPlaceholder: break
            case .general: state.tokens.append(.literal("General"))
            case .elapsedHours(let n):
                state.hasDateOrElapsedField = true; state.tokens.append(.elapsedHours(n))
            case .elapsedMinutes(let n):
                state.hasDateOrElapsedField = true; state.tokens.append(.elapsedMinutes(n))
            case .elapsedSeconds(let n):
                state.hasDateOrElapsedField = true; state.tokens.append(.elapsedSeconds(n))
            case .unquoted(let str):
                guard scanUnquotedDateTime(str, state: &state) else { return nil }
            }
        }

        guard state.hasDateOrElapsedField else { return nil }
        disambiguateMinutes(in: &state.tokens)
        let hours = rawTokens.contains { if case .elapsedHours = $0 { return true }; return false }
        let minutes = rawTokens.contains { if case .elapsedMinutes = $0 { return true }; return false }
        let seconds = rawTokens.contains { if case .elapsedSeconds = $0 { return true }; return false }
        if hours || minutes || seconds {
            for (index, token) in state.tokens.enumerated() {
                switch token {
                case .hour(let n) where hours: state.tokens[index] = .elapsedHours(n)
                case .second(let n) where seconds: state.tokens[index] = .elapsedSeconds(n)
                case .minute(let n) where minutes: state.tokens[index] = .elapsedMinutes(n)
                default: break
                }
            }
        }
        return .dateTime(
            tokens: state.tokens,
            is12Hour: state.is12Hour,
            fractionalSecondDigits: state.maxFracSecondDigits
        )
    }

    private static func canPrecedeSubseconds(_ last: DateToken?) -> Bool {
        guard let last else { return false }
        switch last {
        case .second, .elapsedSeconds: return true
        default: return false
        }
    }

    private static func isScientificExponentStart(
        _ chars: [Character],
        at index: Int,
        state: DateTimeScanState
    ) -> Bool {
        let ch = chars[index]
        guard ch == "E" || ch == "e" else { return false }
        return state.seenDigitPlaceholder
            && index + 1 < chars.count
            && (chars[index + 1] == "+" || chars[index + 1] == "-")
            && !state.hasDateOrElapsedField
    }

    private static func scanUnquotedDateTime(
        _ str: String,
        state: inout DateTimeScanState
    ) -> Bool {
        let chars = Array(str)
        var i = 0
        var literalBuf = String()

        while i < chars.count {
            let ch = chars[i]
            let lower = ch.lowercased()
            if ch == "0" || ch == "#" || ch == "?" {
                state.seenDigitPlaceholder = true
            }
            if isScientificExponentStart(chars, at: i, state: state) {
                return false
            }
            if ch == "." && literalBuf.isEmpty && canPrecedeSubseconds(state.tokens.last) {
                let zeroCount = countFollowingZeros(chars, after: i)
                if zeroCount > 0 {
                    let clamped = min(zeroCount, 9)
                    state.tokens.append(.fractionalSecond(clamped))
                    state.maxFracSecondDigits = max(state.maxFracSecondDigits, clamped)
                    i += 1 + zeroCount
                    continue
                }
            }
            if lower == "a" {
                consumeADateToken(chars, at: &i, literalBuf: &literalBuf, state: &state)
                continue
            }
            if let (tok, length) = matchRepeatedDateField(chars, at: i, lower: lower) {
                flushDateLiteral(&literalBuf, into: &state)
                state.hasDateOrElapsedField = true
                state.tokens.append(tok)
                i += length
                continue
            }
            literalBuf.append(ch)
            i += 1
        }
        flushDateLiteral(&literalBuf, into: &state)
        return true
    }

    private static func flushDateLiteral(_ literalBuf: inout String, into state: inout DateTimeScanState) {
        guard !literalBuf.isEmpty else { return }
        state.tokens.append(.literal(literalBuf))
        literalBuf.removeAll(keepingCapacity: true)
    }

    private static func countFollowingZeros(_ chars: [Character], after dotIndex: Int) -> Int {
        var zeroCount = 0
        while dotIndex + 1 + zeroCount < chars.count && chars[dotIndex + 1 + zeroCount] == "0" {
            zeroCount += 1
        }
        return zeroCount
    }

    private static func consumeADateToken(
        _ chars: [Character],
        at index: inout Int,
        literalBuf: inout String,
        state: inout DateTimeScanState
    ) {
        if let ampm = matchesAmPm(chars, at: index) {
            flushDateLiteral(&literalBuf, into: &state)
            state.is12Hour = true
            state.hasDateOrElapsedField = true
            state.tokens.append(.amPm(amText: ampm.am, pmText: ampm.pm))
            index += ampm.length
            return
        }
        var run = 1
        while index + run < chars.count && chars[index + run].lowercased() == "a" { run += 1 }
        if run >= 3 {
            flushDateLiteral(&literalBuf, into: &state)
            state.hasDateOrElapsedField = true
            state.tokens.append(.japaneseWeekday(min(run, 4)))
        } else {
            literalBuf.append(String(chars[index..<(index + run)]))
        }
        index += run
    }

    private static func matchRepeatedDateField(
        _ chars: [Character],
        at index: Int,
        lower: String
    ) -> (DateToken, Int)? {
        var run = 1
        while index + run < chars.count && chars[index + run].lowercased() == lower { run += 1 }
        let token: DateToken
        switch lower {
        case "y": token = .year(run)
        case "m": token = .month(run)
        case "d": token = .day(run)
        case "h": token = .hour(run)
        case "s": token = .second(run)
        case "g": token = .eraName(run)
        case "e": token = .eraYear(run)
        default: return nil
        }
        return (token, run)
    }

    private static func disambiguateMinutes(in tokens: inout [DateToken]) {
        func isDateTimeField(_ tok: DateToken) -> Bool {
            switch tok {
            case .year, .month, .day, .japaneseWeekday, .eraName, .eraYear,
                 .hour, .minute, .second, .elapsedHours, .elapsedMinutes, .elapsedSeconds:
                return true
            case .literal, .padding, .repeatFill, .fractionalSecond, .amPm:
                return false
            }
        }

        var afterHour = false
        for index in tokens.indices {
            switch tokens[index] {
            case .hour, .elapsedHours: afterHour = true
            case .year, .eraYear, .elapsedMinutes: afterHour = false
            case .month(let count):
                defer { afterHour = false }
                guard count <= 2 else { continue }
                let next = tokens[(index + 1)...].first(where: isDateTimeField)
                let afterSeconds = index >= 2 && tokens[index - 1] == .literal(":") && {
                    if case .second = tokens[index - 2] { return true }
                    return false
                }()
                if afterHour || afterSeconds {
                    tokens[index] = .minute(count)
                } else if case .second = next {
                    tokens[index] = .minute(count)
                }
            default: break
            }
        }
    }
}
