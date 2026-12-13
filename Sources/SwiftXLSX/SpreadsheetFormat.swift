import Foundation

// MARK: - Formatted Output & Cell Models

/// Result of formatting a spreadsheet cell or value with an ECMA-376 number format code.
public struct FormattedDisplay: Sendable, Equatable, Hashable, CustomStringConvertible {
    public let text: String
    public let colorHex: String?

    public init(text: String, colorHex: String? = nil) {
        self.text = text
        self.colorHex = colorHex
    }

    public var description: String { text }
}

/// Typed value stored in a spreadsheet cell or passed to Excel's `TEXT(value, format_text)`.
public enum SpreadsheetValue: Sendable, Equatable, Hashable {
    case empty
    case number(Double)
    case text(String)
    case boolean(Bool)
    case error(String)
}

extension SpreadsheetValue: ExpressibleByFloatLiteral,
                            ExpressibleByIntegerLiteral,
                            ExpressibleByStringLiteral,
                            ExpressibleByBooleanLiteral {
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(stringLiteral value: String) { self = .text(value) }
    public init(booleanLiteral value: Bool) { self = .boolean(value) }
}

/// Protocol allowing any spreadsheet cell model to be formatted by `SpreadsheetFormat`.
public protocol SpreadsheetCellRepresentable: Sendable {
    var formatValue: SpreadsheetValue { get }
    var numFmtId: Int? { get }
    var formatCode: String? { get }
    var epoch1904: Bool { get }
}

extension SpreadsheetCellRepresentable {
    public var epoch1904: Bool { false }
}

// MARK: - Thread-Safe ParsedFormat Cache

private final class ParsedFormatCache: @unchecked Sendable {
    static let shared = ParsedFormatCache()
    private let lock = NSLock()
    private var entries: [String: ParsedFormat] = [:]
    private let maxEntries = 2048

    func get(_ code: String) -> ParsedFormat {
        lock.lock()
        if let hit = entries[code] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        let parsed = ParsedFormat.parseUncached(code)

        lock.lock()
        if entries.count >= maxEntries {
            entries.removeAll(keepingCapacity: true)
        }
        entries[code] = parsed
        lock.unlock()
        return parsed
    }
}

// MARK: - ECMA-376 / MS-OE376 Spreadsheet Custom Formatter

/// Complete ECMA-376 & MS-OE376 compliant Excel custom number, date, time, Japanese era,
/// scientific, fraction, conditional, and color formatter.
public struct SpreadsheetFormat: Sendable, Equatable {
    public var customFormats: [Int: String]
    public var epoch1904: Bool

    public init(customFormats: [Int: String] = [:], epoch1904: Bool = false) {
        self.customFormats = customFormats
        self.epoch1904 = epoch1904
    }

    public func format<C: SpreadsheetCellRepresentable>(_ cell: C) -> FormattedDisplay {
        formatCell(cell)
    }

    public func display<C: SpreadsheetCellRepresentable>(_ cell: C) -> String {
        formatCell(cell).text
    }

    public func resolveFormatCode(numFmtId: Int?, explicitFormatCode: String?) -> String {
        if let explicit = explicitFormatCode, !explicit.isEmpty {
            return explicit
        }
        if let id = numFmtId {
            if let custom = customFormats[id], !custom.isEmpty {
                return custom
            }
            if let builtIn = Self.builtInFormatCode(for: id) {
                return builtIn
            }
        }
        return "General"
    }

    private func formatCell<C: SpreadsheetCellRepresentable>(_ cell: C) -> FormattedDisplay {
        let code = resolveFormatCode(numFmtId: cell.numFmtId, explicitFormatCode: cell.formatCode)
        let use1904 = self.epoch1904 || cell.epoch1904
        return Self.formatValue(cell.formatValue, formatCode: code, epoch1904: use1904)
    }

    public static func format<C: SpreadsheetCellRepresentable>(_ cell: C) -> FormattedDisplay {
        SpreadsheetFormat(epoch1904: cell.epoch1904).format(cell)
    }

    public static func display<C: SpreadsheetCellRepresentable>(_ cell: C) -> String {
        format(cell).text
    }

    public static func formatValue(
        _ value: SpreadsheetValue,
        formatCode: String,
        epoch1904: Bool = false,
        fillWidth: Int? = nil
    ) -> FormattedDisplay {
        switch value {
        case .empty:
            return FormattedDisplay(text: "", colorHex: nil)

        case .error(let code):
            return FormattedDisplay(text: code, colorHex: nil)

        case .boolean(let flag):
            let literal = flag ? "TRUE" : "FALSE"
            if formatCode.isEmpty {
                return FormattedDisplay(text: "", colorHex: nil)
            }
            let parsed = ParsedFormat.parse(formatCode)
            if parsed.sections.count >= 4 {
                return renderTextSection(parsed.sections[3], text: literal, fillWidth: fillWidth)
            }
            if parsed.sections.count == 1,
               parsed.sections[0].containsTextPlaceholder,
               parsed.sections[0].condition == nil {
                return renderTextSection(parsed.sections[0], text: literal, fillWidth: fillWidth)
            }
            return FormattedDisplay(text: literal, colorHex: nil)

        case .text(let string):
            if formatCode.isEmpty {
                return FormattedDisplay(text: "", colorHex: nil)
            }
            let parsed = ParsedFormat.parse(formatCode)
            if parsed.sections.count >= 4 {
                return renderTextSection(parsed.sections[3], text: string, fillWidth: fillWidth)
            }
            if parsed.sections.count == 1 {
                let sec = parsed.sections[0]
                if sec.condition == nil && (sec.containsTextPlaceholder || sec.isGeneralOnly) {
                    if sec.isGeneralOnly && !sec.containsTextPlaceholder {
                        return renderGeneralSection(sec, renderedValue: string, prependMinus: false, fillWidth: fillWidth)
                    }
                    return renderTextSection(sec, text: string, fillWidth: fillWidth)
                }
            }
            return FormattedDisplay(text: string, colorHex: nil)

        case .number(let rawNumber):
            guard !rawNumber.isNaN && !rawNumber.isInfinite else {
                return FormattedDisplay(text: "#NUM!", colorHex: nil)
            }
            if formatCode.isEmpty {
                return FormattedDisplay(text: "", colorHex: nil)
            }
            let number = (rawNumber == 0.0) ? 0.0 : rawNumber
            let parsed = ParsedFormat.parse(formatCode)
            return formatNumericValue(number, parsed: parsed, epoch1904: epoch1904, fillWidth: fillWidth)
        }
    }

    public static func formatValue(
        _ value: Double,
        formatCode: String,
        epoch1904: Bool = false,
        fillWidth: Int? = nil
    ) -> FormattedDisplay {
        formatValue(.number(value), formatCode: formatCode, epoch1904: epoch1904, fillWidth: fillWidth)
    }

    public static func formatValue(
        _ value: Int,
        formatCode: String,
        epoch1904: Bool = false,
        fillWidth: Int? = nil
    ) -> FormattedDisplay {
        formatValue(.number(Double(value)), formatCode: formatCode, epoch1904: epoch1904, fillWidth: fillWidth)
    }

    public static func formatValue(
        _ value: String,
        formatCode: String,
        epoch1904: Bool = false,
        fillWidth: Int? = nil
    ) -> FormattedDisplay {
        formatValue(.text(value), formatCode: formatCode, epoch1904: epoch1904, fillWidth: fillWidth)
    }

    public static func formatValue(
        _ value: Bool,
        formatCode: String,
        epoch1904: Bool = false,
        fillWidth: Int? = nil
    ) -> FormattedDisplay {
        formatValue(.boolean(value), formatCode: formatCode, epoch1904: epoch1904, fillWidth: fillWidth)
    }

    public static func formatText(
        _ value: SpreadsheetValue,
        formatCode: String,
        epoch1904: Bool = false
    ) -> String {
        formatValue(value, formatCode: formatCode, epoch1904: epoch1904).text
    }
}

// MARK: - Built-in Number Format Table (ECMA-376 & MS-OE376 Japanese/East Asian 0...58)

extension SpreadsheetFormat {
    public static let builtInFormats: [Int: String] = [
        0: "General",
        1: "0",
        2: "0.00",
        3: "#,##0",
        4: "#,##0.00",
        5: "\"$\"#,##0_);(\"$\"#,##0)",
        6: "\"$\"#,##0_);[Red](\"$\"#,##0)",
        7: "\"$\"#,##0.00_);(\"$\"#,##0.00)",
        8: "\"$\"#,##0.00_);[Red](\"$\"#,##0.00)",
        9: "0%",
        10: "0.00%",
        11: "0.00E+00",
        12: "# ?/?",
        13: "# ??/??",
        14: "m/d/yy",
        15: "d-mmm-yy",
        16: "d-mmm",
        17: "mmm-yy",
        18: "h:mm AM/PM",
        19: "h:mm:ss AM/PM",
        20: "h:mm",
        21: "h:mm:ss",
        22: "m/d/yy h:mm",
        23: "\"$\"#,##0_);(\"$\"#,##0)",
        24: "\"$\"#,##0_);[Red](\"$\"#,##0)",
        25: "\"$\"#,##0.00_);(\"$\"#,##0.00)",
        26: "\"$\"#,##0.00_);[Red](\"$\"#,##0.00)",
        27: "[$-411]ge.m.d",
        28: "[$-411]ggge\"年\"m\"月\"d\"日\"",
        29: "[$-411]ggge\"年\"m\"月\"d\"日\"",
        30: "m/d/yy",
        31: "yyyy\"年\"m\"月\"d\"日\"",
        32: "h\"時\"mm\"分\"",
        33: "h\"時\"mm\"分\"ss\"秒\"",
        34: "yyyy\"年\"m\"月\"",
        35: "m\"月\"d\"日\"",
        36: "[$-411]ge.m.d",
        37: "#,##0_);(#,##0)",
        38: "#,##0_);[Red](#,##0)",
        39: "#,##0.00_);(#,##0.00)",
        40: "#,##0.00_);[Red](#,##0.00)",
        41: "_(* #,##0_);_(* (#,##0);_(* \"-\"_);_(@_)",
        42: "_(\"$\"* #,##0_);_(\"$\"* (#,##0);_(\"$\"* \"-\"_);_(@_)",
        43: "_(* #,##0.00_);_(* (#,##0.00);_(* \"-\"??_);_(@_)",
        44: "_(\"$\"* #,##0.00_);_(\"$\"* (#,##0.00);_(\"$\"* \"-\"??_);_(@_)",
        45: "mm:ss",
        46: "[h]:mm:ss",
        47: "mm:ss.0",
        48: "##0.0E+0",
        49: "@",
        50: "[$-411]ge.m.d",
        51: "[$-411]ggge\"年\"m\"月\"d\"日\"",
        52: "yyyy\"年\"m\"月\"",
        53: "m\"月\"d\"日\"",
        54: "[$-411]ggge\"年\"m\"月\"d\"日\"",
        55: "yyyy\"年\"m\"月\"",
        56: "m\"月\"d\"日\"",
        57: "[$-411]ge.m.d",
        58: "[$-411]ggge\"年\"m\"月\"d\"日\""
    ]

    /// Deterministic lowest-ID reverse lookup (`"m/d/yy"` -> `14`, `"[$-411]ge.m.d"` -> `27`).
    package static let canonicalBuiltInCodeToID: [String: Int] = {
        var map: [String: Int] = [:]
        for id in 0...58 {
            if let code = builtInFormats[id], map[code] == nil {
                map[code] = id
            }
        }
        return map
    }()

    public static func builtInFormatCode(for numFmtId: Int) -> String? {
        builtInFormats[numFmtId]
    }
}

// MARK: - Excel 56-Color Indexed Palette & Named Color Resolution

extension SpreadsheetFormat {
    public static let excel56ColorPalette: [String] = [
        "000000", "FFFFFF", "FF0000", "00FF00", "0000FF", "FFFF00", "FF00FF", "00FFFF",
        "800000", "008000", "000080", "808000", "800080", "008080", "C0C0C0", "808080",
        "9999FF", "993366", "FFFFCC", "CCFFFF", "660066", "FF8080", "0066CC", "CCCCFF",
        "000080", "FF00FF", "FFFF00", "00FFFF", "800080", "800000", "008080", "0000FF",
        "00CCFF", "CCFFFF", "CCFFCC", "FFFF99", "99CCFF", "FF99CC", "CC99FF", "FFCC99",
        "3366FF", "33CCCC", "99CC00", "FFCC00", "FF9900", "FF6600", "666699", "969696",
        "003366", "339966", "003300", "333300", "993300", "993366", "333399", "333333"
    ]

    private static let namedColorMap: [String: String] = [
        "black": "000000", "黒": "000000",
        "white": "FFFFFF", "白": "FFFFFF",
        "red": "FF0000", "赤": "FF0000",
        "green": "00FF00", "緑": "00FF00",
        "blue": "0000FF", "青": "0000FF",
        "yellow": "FFFF00", "黄": "FFFF00",
        "magenta": "FF00FF", "紫": "FF00FF",
        "cyan": "00FFFF", "水": "00FFFF"
    ]

    public static func colorHex(forToken rawToken: String) -> String? {
        let trimmed = rawToken.trimmingCharacters(in: .whitespaces)
        let lower = trimmed.lowercased()
        if let named = namedColorMap[lower] {
            return named
        }
        let digitsPart: String?
        if lower.hasPrefix("color") {
            digitsPart = String(lower.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        } else if lower.hasPrefix("色") {
            digitsPart = String(lower.dropFirst(1)).trimmingCharacters(in: .whitespaces)
        } else {
            digitsPart = nil
        }
        if let digits = digitsPart, let idx = Int(digits), (1...56).contains(idx) {
            return excel56ColorPalette[idx - 1]
        }
        return nil
    }
}

// MARK: - Format AST & Section Tokenizer

private enum ComparisonOperator: Sendable, Equatable {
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

private struct SectionCondition: Sendable, Equatable {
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

private enum NumeralTransliteration: Sendable, Equatable {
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

    func formatPositionalGeneral(_ absValue: Double, fallback: String) -> String {
        if self == .dbNum3 { return apply(to: fallback) }
        guard absValue.isFinite, absValue >= 0, absValue < 1e16,
              absValue.truncatingRemainder(dividingBy: 1) == 0 else {
            return apply(to: fallback)
        }
        let n = Int64(absValue)
        if n == 0 { return "〇" }
        let isDaiji = (self == .dbNum2)
        let digits = isDaiji
            ? ["", "壱", "弐", "参", "四", "伍", "六", "七", "八", "九"]
            : ["", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
        let smallUnits = isDaiji ? ["", "拾", "百", "阡"] : ["", "十", "百", "千"]
        let largeUnits = isDaiji ? ["", "萬", "億", "兆"] : ["", "万", "億", "兆"]

        var remaining = n
        var groupIndex = 0
        var groups: [String] = []
        while remaining > 0 && groupIndex < largeUnits.count {
            let chunk = Int(remaining % 10_000)
            remaining /= 10_000
            if chunk > 0 {
                var s = ""
                for (d, uIdx) in [(chunk / 1000, 3), ((chunk / 100) % 10, 2), ((chunk / 10) % 10, 1), (chunk % 10, 0)] where d > 0 {
                    if uIdx > 0 && d == 1 && !isDaiji {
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
}

private enum RawToken: Sendable, Equatable {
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

private enum DateToken: Sendable, Equatable {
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

private enum SectionKind: Sendable, Equatable {
    case general
    case dateTime(tokens: [DateToken], is12Hour: Bool, fractionalSecondDigits: Int)
    case scientific(ScientificSpec)
    case fraction(FractionSpec)
    case decimal(DecimalSpec)
    case literalOrTextOnly
}

private enum PlaceholderKind: Sendable, Equatable {
    case zero, hash, question
}

private enum AffixPiece: Sendable, Equatable {
    case literal(String)
    case padding(Character)
    case repeatFill(Character)
    case percent
    case textPlaceholder
}

private struct DecimalSpec: Sendable, Equatable {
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

private struct ScientificSpec: Sendable, Equatable {
    let prefix: [AffixPiece]
    let integerPlaceholders: [PlaceholderKind]
    let hasDecimalPoint: Bool
    let fractionalPlaceholders: [PlaceholderKind]
    let exponentChar: Character
    let alwaysShowExponentSign: Bool
    let exponentPlaceholders: [PlaceholderKind]
    let suffix: [AffixPiece]
    let useGrouping: Bool
    let percentCount: Int
    let hasExplicitMinusInPrefix: Bool
}

private struct FractionSpec: Sendable, Equatable {
    let prefix: [AffixPiece]
    let integerPlaceholders: [PlaceholderKind]
    let separatorBetweenIntAndNum: [AffixPiece]
    let numeratorPlaceholders: [PlaceholderKind]
    let preSlashAffix: [AffixPiece]
    let postSlashAffix: [AffixPiece]
    let fixedDenominator: Int?
    let denominatorPlaceholders: [PlaceholderKind]
    let suffix: [AffixPiece]
    let useGrouping: Bool
    let percentCount: Int
    let hasExplicitMinusInPrefix: Bool
}

private struct FormatSection: Sendable, Equatable {
    let colorHex: String?
    let condition: SectionCondition?
    let localeCodeHex: String?
    let useJapaneseGannen: Bool
    let transliteration: NumeralTransliteration?
    let rawTokens: [RawToken]
    let kind: SectionKind
    let containsTextPlaceholder: Bool
    let isGeneralOnly: Bool
}

private struct ParsedFormat: Sendable, Equatable {
    let sections: [FormatSection]

    static func parse(_ formatCode: String) -> ParsedFormat {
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
                        if i + 1 < chars.count && chars[i + 1] == "\"" {
                            lit.append("\""); i += 2; continue
                        }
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

        if rawTokens.isEmpty && transliteration != nil {
            rawTokens.append(.general)
        }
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
            isGeneralOnly: isGeneralOnly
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
            if let matched = targets.first(where: { i + $0.count <= chars.count && Array(lower[i..<(i + $0.count)]) == $0 }) {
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
                let localePart = String(afterDollar[afterDollar.index(after: dashIdx)...]).trimmingCharacters(in: .whitespaces)
                if !currencySymbol.isEmpty { rawTokens.append(.literal(currencySymbol)) }
                if !localePart.isEmpty {
                    localeCodeHex = localePart
                    if let lcid = UInt64(localePart, radix: 16), (lcid & 0x0008_0000) != 0 {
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
            let c0 = chars[index], c1 = chars[index + 1], c2 = chars[index + 2], c3 = chars[index + 3], c4 = chars[index + 4]
            if c0.lowercased() == "a" && c1.lowercased() == "m" && c2 == "/" && c3.lowercased() == "p" && c4.lowercased() == "m" {
                return (5, String([c0, c1]), String([c3, c4]))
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

    /// Single-pass Date/Time recognizer & builder (disambiguates scientific `0.00E+00` from Japanese era `e`).
    private static func tryBuildDateTimeSectionKind(_ rawTokens: [RawToken]) -> SectionKind? {
        var tokens: [DateToken] = []
        var is12Hour = false
        var maxFracSecondDigits = 0
        var hasDateOrElapsedField = false
        var seenDigitPlaceholder = false

        func canPrecedeSubseconds(_ last: DateToken?) -> Bool {
            guard let last else { return false }
            switch last {
            case .second, .elapsedSeconds: return true
            default: return false
            }
        }

        for raw in rawTokens {
            switch raw {
            case .literal(let s): tokens.append(.literal(s))
            case .padding(let c): tokens.append(.padding(c))
            case .repeatFill(let c): tokens.append(.repeatFill(c))
            case .textPlaceholder: break
            case .general: tokens.append(.literal("General"))
            case .elapsedHours(let n):
                hasDateOrElapsedField = true; tokens.append(.elapsedHours(n))
            case .elapsedMinutes(let n):
                hasDateOrElapsedField = true; tokens.append(.elapsedMinutes(n))
            case .elapsedSeconds(let n):
                hasDateOrElapsedField = true; tokens.append(.elapsedSeconds(n))
            case .unquoted(let str):
                let chars = Array(str)
                var i = 0
                var literalBuf = String()
                func flushLit() {
                    if !literalBuf.isEmpty {
                        tokens.append(.literal(literalBuf))
                        literalBuf.removeAll(keepingCapacity: true)
                    }
                }

                while i < chars.count {
                    let ch = chars[i]
                    let lower = ch.lowercased()

                    if ch == "0" || ch == "#" || ch == "?" {
                        seenDigitPlaceholder = true
                    }

                    // Scientific E+ / E- after digit placeholders is NOT Japanese era `e`
                    if (ch == "E" || ch == "e") && seenDigitPlaceholder &&
                       i + 1 < chars.count && (chars[i + 1] == "+" || chars[i + 1] == "-") &&
                       !hasDateOrElapsedField {
                        return nil
                    }

                    if ch == "." && literalBuf.isEmpty && canPrecedeSubseconds(tokens.last) {
                        var zeroCount = 0
                        while i + 1 + zeroCount < chars.count && chars[i + 1 + zeroCount] == "0" {
                            zeroCount += 1
                        }
                        if zeroCount > 0 {
                            let clamped = min(zeroCount, 9)
                            tokens.append(.fractionalSecond(clamped))
                            if clamped > maxFracSecondDigits { maxFracSecondDigits = clamped }
                            i += 1 + zeroCount
                            continue
                        }
                    }

                    if lower == "a" {
                        if let ampm = matchesAmPm(chars, at: i) {
                            flushLit()
                            is12Hour = true
                            hasDateOrElapsedField = true
                            tokens.append(.amPm(amText: ampm.am, pmText: ampm.pm))
                            i += ampm.length
                            continue
                        }
                        var run = 1
                        while i + run < chars.count && chars[i + run].lowercased() == "a" { run += 1 }
                        if run >= 3 {
                            flushLit()
                            hasDateOrElapsedField = true
                            tokens.append(.japaneseWeekday(min(run, 4)))
                        } else {
                            literalBuf.append(String(chars[i..<(i + run)]))
                        }
                        i += run
                        continue
                    }

                    if lower == "y" || lower == "m" || lower == "d" || lower == "h" || lower == "s" || lower == "g" || lower == "e" {
                        flushLit()
                        hasDateOrElapsedField = true
                        var run = 1
                        while i + run < chars.count && chars[i + run].lowercased() == lower { run += 1 }
                        switch lower {
                        case "y": tokens.append(.year(run))
                        case "m": tokens.append(.month(run))
                        case "d": tokens.append(.day(run))
                        case "h": tokens.append(.hour(run))
                        case "s": tokens.append(.second(run))
                        case "g": tokens.append(.eraName(run))
                        case "e": tokens.append(.eraYear(run))
                        default: break
                        }
                        i += run
                        continue
                    }

                    literalBuf.append(ch)
                    i += 1
                }
                flushLit()
            }
        }

        guard hasDateOrElapsedField else { return nil }

        func isDateTimeField(_ tok: DateToken) -> Bool {
            switch tok {
            case .year, .month, .day, .japaneseWeekday, .eraName, .eraYear,
                 .hour, .minute, .second, .elapsedHours, .elapsedMinutes, .elapsedSeconds:
                return true
            case .literal, .padding, .repeatFill, .fractionalSecond, .amPm:
                return false
            }
        }

        for idx in tokens.indices {
            guard case .month(let count) = tokens[idx], count <= 2 else { continue }
            var prevField: DateToken?
            if idx > 0 {
                for j in stride(from: idx - 1, through: 0, by: -1) where isDateTimeField(tokens[j]) {
                    prevField = tokens[j]; break
                }
            }
            var nextField: DateToken?
            if idx + 1 < tokens.count {
                for j in (idx + 1)..<tokens.count where isDateTimeField(tokens[j]) {
                    nextField = tokens[j]; break
                }
            }
            let precededByHour: Bool = {
                if case .hour = prevField { return true }
                if case .elapsedHours = prevField { return true }
                return false
            }()
            let followedBySecond: Bool = {
                if case .second = nextField { return true }
                if case .elapsedSeconds = nextField { return true }
                return false
            }()
            if precededByHour || followedBySecond {
                tokens[idx] = .minute(count)
            }
        }

        return .dateTime(tokens: tokens, is12Hour: is12Hour, fractionalSecondDigits: maxFracSecondDigits)
    }

    // MARK: Numeric Flat Stream Helpers

    private enum FlatNumItem: Sendable, Equatable {
        case placeholder(PlaceholderKind)
        case digitLiteral(Character)
        case dot
        case comma
        case percent
        case slash
        case exponent(char: Character, alwaysPlus: Bool)
        case affix(AffixPiece)
    }

    private static func flattenNumericItems(_ rawTokens: [RawToken], allowFixedDigitsAfterSlash: Bool) -> [FlatNumItem] {
        var items: [FlatNumItem] = []
        var seenSlash = false
        var seenPlaceholderBeforeExp = false

        for raw in rawTokens {
            switch raw {
            case .literal(let s): items.append(.affix(.literal(s)))
            case .padding(let c): items.append(.affix(.padding(c)))
            case .repeatFill(let c): items.append(.affix(.repeatFill(c)))
            case .textPlaceholder: items.append(.affix(.textPlaceholder))
            case .general: items.append(.affix(.literal("General")))
            case .elapsedHours, .elapsedMinutes, .elapsedSeconds: break
            case .unquoted(let str):
                let chars = Array(str)
                var i = 0
                while i < chars.count {
                    let ch = chars[i]
                    switch ch {
                    case "0":
                        if allowFixedDigitsAfterSlash && seenSlash {
                            items.append(.digitLiteral("0"))
                        } else {
                            items.append(.placeholder(.zero)); seenPlaceholderBeforeExp = true
                        }
                        i += 1
                    case "#":
                        items.append(.placeholder(.hash)); seenPlaceholderBeforeExp = true; i += 1
                    case "?":
                        items.append(.placeholder(.question)); seenPlaceholderBeforeExp = true; i += 1
                    case "1"..."9":
                        if allowFixedDigitsAfterSlash && seenSlash {
                            items.append(.digitLiteral(ch))
                        } else {
                            items.append(.affix(.literal(String(ch))))
                        }
                        i += 1
                    case ".": items.append(.dot); i += 1
                    case ",": items.append(.comma); i += 1
                    case "%": items.append(.percent); i += 1
                    case "/": items.append(.slash); seenSlash = true; i += 1
                    case "E", "e":
                        if seenPlaceholderBeforeExp && i + 1 < chars.count && (chars[i + 1] == "+" || chars[i + 1] == "-") {
                            let hasExpPlaceholder = chars[(i + 2)...].contains { $0 == "0" || $0 == "#" || $0 == "?" }
                            if hasExpPlaceholder {
                                items.append(.exponent(char: ch, alwaysPlus: chars[i + 1] == "+"))
                                i += 2
                                continue
                            }
                        }
                        items.append(.affix(.literal(String(ch)))); i += 1
                    default:
                        items.append(.affix(.literal(String(ch)))); i += 1
                    }
                }
            }
        }
        return items
    }

    private static func appendItemAsAffix(_ item: FlatNumItem, into target: inout [AffixPiece], percentCount: inout Int) {
        switch item {
        case .affix(let piece): target.append(piece)
        case .percent: percentCount += 1; target.append(.percent)
        case .comma: target.append(.literal(","))
        case .slash: target.append(.literal("/"))
        case .dot: target.append(.literal("."))
        case .digitLiteral(let ch): target.append(.literal(String(ch)))
        case .placeholder, .exponent: break
        }
    }

    private static func hasExplicitLeadingMinus(_ prefix: [AffixPiece]) -> Bool {
        for piece in prefix {
            if case .literal(let s) = piece, s.contains("-") { return true }
        }
        return false
    }

    // MARK: Scientific Spec Builder

    private static func tryBuildScientificSpec(_ rawTokens: [RawToken]) -> ScientificSpec? {
        let items = flattenNumericItems(rawTokens, allowFixedDigitsAfterSlash: false)
        guard let expIdx = items.firstIndex(where: { if case .exponent = $0 { return true } else { return false } }),
              case .exponent(let expChar, let alwaysPlus) = items[expIdx] else {
            return nil
        }

        let beforeExp = Array(items[..<expIdx])
        let afterExp = Array(items[(expIdx + 1)...])

        var prefix: [AffixPiece] = []
        var intPlaceholders: [PlaceholderKind] = []
        var fracPlaceholders: [PlaceholderKind] = []
        var seenDot = false
        var seenMantissaPlaceholder = false
        var useGrouping = false
        var percentCount = 0

        for idx in beforeExp.indices {
            let item = beforeExp[idx]
            switch item {
            case .placeholder(let p):
                seenMantissaPlaceholder = true
                if seenDot { fracPlaceholders.append(p) } else { intPlaceholders.append(p) }
            case .dot:
                seenDot = true
            case .comma where seenMantissaPlaceholder && !seenDot:
                let hasLaterInt = beforeExp[(idx + 1)...].contains {
                    if case .dot = $0 { return false }
                    if case .placeholder = $0 { return true }
                    return false
                }
                if hasLaterInt { useGrouping = true }
            default:
                if !seenMantissaPlaceholder && !seenDot {
                    appendItemAsAffix(item, into: &prefix, percentCount: &percentCount)
                }
            }
        }

        var expPlaceholders: [PlaceholderKind] = []
        var suffix: [AffixPiece] = []
        var finishedExp = false
        for item in afterExp {
            if case .placeholder(let p) = item, !finishedExp {
                expPlaceholders.append(p)
            } else if case .placeholder = item {
                break
            } else {
                if !expPlaceholders.isEmpty { finishedExp = true }
                appendItemAsAffix(item, into: &suffix, percentCount: &percentCount)
            }
        }

        guard (!intPlaceholders.isEmpty || !fracPlaceholders.isEmpty) && !expPlaceholders.isEmpty else {
            return nil
        }
        return ScientificSpec(
            prefix: prefix,
            integerPlaceholders: intPlaceholders,
            hasDecimalPoint: seenDot,
            fractionalPlaceholders: fracPlaceholders,
            exponentChar: expChar,
            alwaysShowExponentSign: alwaysPlus,
            exponentPlaceholders: expPlaceholders,
            suffix: suffix,
            useGrouping: useGrouping,
            percentCount: percentCount,
            hasExplicitMinusInPrefix: hasExplicitLeadingMinus(prefix)
        )
    }

    // MARK: Fraction Spec Builder

    private static func tryBuildFractionSpec(_ rawTokens: [RawToken]) -> FractionSpec? {
        let items = flattenNumericItems(rawTokens, allowFixedDigitsAfterSlash: true)
        guard let slashIdx = items.firstIndex(of: .slash), !items.contains(.dot) else { return nil }

        let beforeSlash = Array(items[..<slashIdx])
        let afterSlash = Array(items[(slashIdx + 1)...])
        let preIndices = beforeSlash.indices.filter { if case .placeholder = beforeSlash[$0] { return true } else { return false } }
        guard let firstPreIdx = preIndices.first, let lastPreIdx = preIndices.last else { return nil }

        var postSlashAffix: [AffixPiece] = []
        var denomPlaceholders: [PlaceholderKind] = []
        var fixedDigits = String()
        var suffix: [AffixPiece] = []
        var percentCount = 0

        enum DenomState: Sendable { case beforeDenom, inPlaceholders, inFixedDigits, inSuffix }
        var state: DenomState = .beforeDenom

        for item in afterSlash {
            switch state {
            case .beforeDenom:
                switch item {
                case .placeholder(let p): denomPlaceholders.append(p); state = .inPlaceholders
                case .digitLiteral(let d): fixedDigits.append(d); state = .inFixedDigits
                default: appendItemAsAffix(item, into: &postSlashAffix, percentCount: &percentCount)
                }
            case .inPlaceholders:
                if case .placeholder(let p) = item {
                    denomPlaceholders.append(p)
                } else {
                    state = .inSuffix
                    appendItemAsAffix(item, into: &suffix, percentCount: &percentCount)
                }
            case .inFixedDigits:
                if case .digitLiteral(let d) = item {
                    fixedDigits.append(d)
                } else if case .placeholder(let p) = item, fixedDigits.allSatisfy({ $0 == "0" }) {
                    for _ in fixedDigits { denomPlaceholders.append(.zero) }
                    fixedDigits = ""
                    denomPlaceholders.append(p)
                    state = .inPlaceholders
                } else {
                    state = .inSuffix
                    appendItemAsAffix(item, into: &suffix, percentCount: &percentCount)
                }
            case .inSuffix:
                appendItemAsAffix(item, into: &suffix, percentCount: &percentCount)
            }
        }

        let fixedDenominator: Int?
        if !fixedDigits.isEmpty {
            if fixedDigits.allSatisfy({ $0 == "0" }) {
                for _ in fixedDigits { denomPlaceholders.append(.zero) }
                fixedDenominator = nil
            } else if let val = Int(fixedDigits), val > 0 {
                fixedDenominator = val
            } else {
                return nil
            }
        } else if !denomPlaceholders.isEmpty {
            fixedDenominator = nil
        } else {
            return nil
        }

        var prefix: [AffixPiece] = []
        for idx in 0..<firstPreIdx { appendItemAsAffix(beforeSlash[idx], into: &prefix, percentCount: &percentCount) }

        var preSlashAffix: [AffixPiece] = []
        if lastPreIdx + 1 < beforeSlash.count {
            for idx in (lastPreIdx + 1)..<beforeSlash.count {
                appendItemAsAffix(beforeSlash[idx], into: &preSlashAffix, percentCount: &percentCount)
            }
        }

        var numStart = lastPreIdx
        while numStart > firstPreIdx {
            if case .placeholder = beforeSlash[numStart - 1] { numStart -= 1 } else { break }
        }

        var numeratorPlaceholders: [PlaceholderKind] = []
        for idx in numStart...lastPreIdx {
            if case .placeholder(let p) = beforeSlash[idx] { numeratorPlaceholders.append(p) }
        }

        var intPlaceholders: [PlaceholderKind] = []
        var separator: [AffixPiece] = []
        var useGrouping = false

        if numStart > firstPreIdx {
            let intIndices = (firstPreIdx..<numStart).filter {
                if case .placeholder = beforeSlash[$0] { return true }
                return false
            }
            if let lastIntIdx = intIndices.last {
                for idx in firstPreIdx...lastIntIdx {
                    switch beforeSlash[idx] {
                    case .placeholder(let p): intPlaceholders.append(p)
                    case .comma: useGrouping = true
                    default: break
                    }
                }
                if lastIntIdx + 1 < numStart {
                    for idx in (lastIntIdx + 1)..<numStart {
                        appendItemAsAffix(beforeSlash[idx], into: &separator, percentCount: &percentCount)
                    }
                }
            }
        }

        return FractionSpec(
            prefix: prefix,
            integerPlaceholders: intPlaceholders,
            separatorBetweenIntAndNum: separator,
            numeratorPlaceholders: numeratorPlaceholders,
            preSlashAffix: preSlashAffix,
            postSlashAffix: postSlashAffix,
            fixedDenominator: fixedDenominator,
            denominatorPlaceholders: denomPlaceholders,
            suffix: suffix,
            useGrouping: useGrouping,
            percentCount: percentCount,
            hasExplicitMinusInPrefix: hasExplicitLeadingMinus(prefix)
        )
    }

    // MARK: Standard Decimal Spec Builder

    private static func tryBuildDecimalSpec(_ rawTokens: [RawToken]) -> DecimalSpec? {
        let items = flattenNumericItems(rawTokens, allowFixedDigitsAfterSlash: false)
        guard items.contains(where: { if case .placeholder = $0 { return true } else { return false } }) else {
            return nil
        }

        let dotIndex = items.firstIndex(of: .dot)
        let intSlice = dotIndex.map { Array(items[..<$0]) } ?? items
        let fracSlice = dotIndex.map { Array(items[($0 + 1)...]) } ?? []

        var prefix: [AffixPiece] = []
        var intPlaceholders: [PlaceholderKind] = []
        var intInterleaved: [[AffixPiece]] = []
        var useGrouping = false
        var thousandScaleCount = 0
        var percentCount = 0

        let intPositions = intSlice.indices.filter { if case .placeholder = intSlice[$0] { return true } else { return false } }
        if let first = intPositions.first, let last = intPositions.last {
            var idx = 0
            while idx < intSlice.count {
                let item = intSlice[idx]
                if idx < first {
                    appendItemAsAffix(item, into: &prefix, percentCount: &percentCount)
                    idx += 1
                } else if idx <= last {
                    if case .placeholder(let p) = item {
                        intPlaceholders.append(p)
                        intInterleaved.append([])
                    } else if item == .comma {
                        useGrouping = true
                    } else {
                        appendItemAsAffix(item, into: &intInterleaved[intInterleaved.count - 1], percentCount: &percentCount)
                    }
                    idx += 1
                } else if idx == last + 1 && item == .comma {
                    while idx < intSlice.count && intSlice[idx] == .comma {
                        thousandScaleCount += 1; idx += 1
                    }
                } else {
                    appendItemAsAffix(item, into: &intInterleaved[intInterleaved.count - 1], percentCount: &percentCount)
                    idx += 1
                }
            }
        } else {
            for item in intSlice { appendItemAsAffix(item, into: &prefix, percentCount: &percentCount) }
        }

        var affixAfterDot: [AffixPiece] = []
        var fracPlaceholders: [PlaceholderKind] = []
        var fracInterleaved: [[AffixPiece]] = []
        var suffix: [AffixPiece] = []

        if dotIndex != nil {
            let fracPositions = fracSlice.indices.filter { if case .placeholder = fracSlice[$0] { return true } else { return false } }
            if let firstFrac = fracPositions.first, let lastFrac = fracPositions.last {
                var fIdx = 0
                while fIdx < fracSlice.count {
                    let item = fracSlice[fIdx]
                    if fIdx < firstFrac {
                        appendItemAsAffix(item, into: &affixAfterDot, percentCount: &percentCount)
                        fIdx += 1
                    } else if fIdx <= lastFrac {
                        if case .placeholder(let p) = item {
                            fracPlaceholders.append(p)
                            fracInterleaved.append([])
                        } else {
                            appendItemAsAffix(item, into: &fracInterleaved[fracInterleaved.count - 1], percentCount: &percentCount)
                        }
                        fIdx += 1
                    } else if fIdx == lastFrac + 1 && item == .comma {
                        while fIdx < fracSlice.count && fracSlice[fIdx] == .comma {
                            thousandScaleCount += 1; fIdx += 1
                        }
                    } else {
                        appendItemAsAffix(item, into: &suffix, percentCount: &percentCount)
                        fIdx += 1
                    }
                }
            } else {
                var fIdx = 0
                while fIdx < fracSlice.count && fracSlice[fIdx] == .comma {
                    thousandScaleCount += 1; fIdx += 1
                }
                while fIdx < fracSlice.count {
                    appendItemAsAffix(fracSlice[fIdx], into: &suffix, percentCount: &percentCount)
                    fIdx += 1
                }
            }
        } else if !intInterleaved.isEmpty {
            suffix = intInterleaved[intInterleaved.count - 1]
            intInterleaved[intInterleaved.count - 1] = []
        }

        return DecimalSpec(
            prefix: prefix,
            integerPlaceholders: intPlaceholders,
            integerInterleavedAfter: intInterleaved,
            hasDecimalPoint: dotIndex != nil,
            affixImmediatelyAfterDot: affixAfterDot,
            fractionalPlaceholders: fracPlaceholders,
            fractionalInterleavedAfter: fracInterleaved,
            suffix: suffix,
            useGrouping: useGrouping,
            thousandScaleCount: thousandScaleCount,
            percentCount: percentCount,
            hasExplicitMinusInPrefix: hasExplicitLeadingMinus(prefix)
        )
    }
}

// MARK: - Section Selection & Rendering Dispatch

extension SpreadsheetFormat {
    private static func formatNumericValue(
        _ value: Double,
        parsed: ParsedFormat,
        epoch1904: Bool,
        fillWidth: Int?
    ) -> FormattedDisplay {
        let sections = parsed.sections
        guard !sections.isEmpty else {
            return FormattedDisplay(text: formatGeneralNumber(value), colorHex: nil)
        }

        let numericSectionCount = sections.count == 4 ? 3 : sections.count
        let hasExplicitConditions = sections[0..<numericSectionCount].contains { $0.condition != nil }

        let selectedSection: FormatSection
        let effectiveMagnitude: Double
        let prependMinus: Bool

        if hasExplicitConditions {
            var matchedIndex: Int?
            var allPriorExcludedNegatives = true

            for idx in 0..<numericSectionCount {
                if let cond = sections[idx].condition {
                    if cond.matches(value) { matchedIndex = idx; break }
                    if !cond.excludesAllNegatives { allPriorExcludedNegatives = false }
                } else {
                    matchedIndex = idx; break
                }
            }

            guard let chosenIdx = matchedIndex else {
                if numericSectionCount == 1 {
                    return FormattedDisplay(text: formatGeneralNumber(value), colorHex: nil)
                }
                return FormattedDisplay(text: "#####", colorHex: nil)
            }

            selectedSection = sections[chosenIdx]
            if value < 0 {
                let sectionHasExplicitMinus = sectionContainsExplicitMinus(selectedSection)
                let isDedicatedNegativeBranch = selectedSection.condition?.isExclusivelyNegative
                    ?? (chosenIdx >= 1 && allPriorExcludedNegatives)
                effectiveMagnitude = abs(value)
                prependMinus = !(isDedicatedNegativeBranch || sectionHasExplicitMinus)
            } else {
                effectiveMagnitude = value
                prependMinus = false
            }
        } else {
            switch sections.count {
            case 1:
                selectedSection = sections[0]
                effectiveMagnitude = abs(value)
                prependMinus = (value < 0)
            case 2:
                selectedSection = value >= 0 ? sections[0] : sections[1]
                effectiveMagnitude = abs(value)
                prependMinus = false
            default:
                if value > 0 {
                    selectedSection = sections[0]; effectiveMagnitude = value
                } else if value < 0 {
                    selectedSection = sections[1]; effectiveMagnitude = abs(value)
                } else {
                    selectedSection = sections[2]; effectiveMagnitude = 0.0
                }
                prependMinus = false
            }
        }

        if case .dateTime(let tokens, let is12Hour, let fracDigits) = selectedSection.kind {
            let signedCandidate = prependMinus ? -effectiveMagnitude : (value < 0 && sections.count == 1 ? value : effectiveMagnitude)
            if (value < 0 && sections.count == 1) || signedCandidate < 0 {
                return FormattedDisplay(text: "#####", colorHex: selectedSection.colorHex)
            }
            let rendered = renderDateTimeSection(
                serial: effectiveMagnitude,
                tokens: tokens,
                is12Hour: is12Hour,
                fractionalSecondDigits: fracDigits,
                epoch1904: epoch1904,
                useGannen: selectedSection.useJapaneseGannen,
                transliteration: selectedSection.transliteration,
                fillWidth: fillWidth
            )
            return FormattedDisplay(text: rendered, colorHex: selectedSection.colorHex)
        }

        switch selectedSection.kind {
        case .general:
            let rawGeneral = formatGeneralNumber(effectiveMagnitude)
            let generalStr = selectedSection.transliteration?.formatPositionalGeneral(
                effectiveMagnitude, fallback: rawGeneral
            ) ?? rawGeneral
            return renderGeneralSection(selectedSection, renderedValue: generalStr, prependMinus: prependMinus, fillWidth: fillWidth)

        case .decimal(let spec):
            return FormattedDisplay(
                text: renderDecimal(
                    absValue: effectiveMagnitude, spec: spec, prependMinus: prependMinus,
                    transliteration: selectedSection.transliteration, fillWidth: fillWidth
                ),
                colorHex: selectedSection.colorHex
            )

        case .scientific(let spec):
            return FormattedDisplay(
                text: renderScientific(
                    absValue: effectiveMagnitude, spec: spec, prependMinus: prependMinus,
                    transliteration: selectedSection.transliteration, fillWidth: fillWidth
                ),
                colorHex: selectedSection.colorHex
            )

        case .fraction(let spec):
            return FormattedDisplay(
                text: renderFraction(
                    absValue: effectiveMagnitude, spec: spec, prependMinus: prependMinus,
                    transliteration: selectedSection.transliteration, fillWidth: fillWidth
                ),
                colorHex: selectedSection.colorHex
            )

        case .literalOrTextOnly:
            if selectedSection.containsTextPlaceholder {
                let numText = (prependMinus ? "-" : "") + formatGeneralNumber(effectiveMagnitude)
                return renderTextSection(selectedSection, text: numText, fillWidth: fillWidth)
            }
            return renderLiteralOnlySection(selectedSection, prependMinus: prependMinus, fillWidth: fillWidth)

        case .dateTime:
            return FormattedDisplay(text: "#####", colorHex: selectedSection.colorHex)
        }
    }

    private static func sectionContainsExplicitMinus(_ section: FormatSection) -> Bool {
        switch section.kind {
        case .decimal(let s): return s.hasExplicitMinusInPrefix
        case .scientific(let s): return s.hasExplicitMinusInPrefix
        case .fraction(let s): return s.hasExplicitMinusInPrefix
        default:
            return section.rawTokens.contains {
                switch $0 {
                case .literal(let s), .unquoted(let s): return s.contains("-")
                default: return false
                }
            }
        }
    }

    private static func renderTextSection(_ section: FormatSection, text: String, fillWidth: Int?) -> FormattedDisplay {
        var out = FillCollector()
        for tok in section.rawTokens {
            switch tok {
            case .literal(let s), .unquoted(let s): out.append(s)
            case .padding: out.append(" ")
            case .repeatFill(let ch): out.setFill(ch)
            case .textPlaceholder, .general: out.append(text)
            case .elapsedHours(let n): out.append("[" + String(repeating: "h", count: n) + "]")
            case .elapsedMinutes(let n): out.append("[" + String(repeating: "m", count: n) + "]")
            case .elapsedSeconds(let n): out.append("[" + String(repeating: "s", count: n) + "]")
            }
        }
        let assembled = out.build(fillWidth: fillWidth)
        return FormattedDisplay(text: section.transliteration?.apply(to: assembled) ?? assembled, colorHex: section.colorHex)
    }

    private static func renderLiteralOnlySection(_ section: FormatSection, prependMinus: Bool, fillWidth: Int?) -> FormattedDisplay {
        var out = FillCollector()
        for tok in section.rawTokens {
            switch tok {
            case .literal(let s), .unquoted(let s): out.append(s)
            case .padding: out.append(" ")
            case .repeatFill(let ch): out.setFill(ch)
            default: break
            }
        }
        var assembled = out.build(fillWidth: fillWidth)
        if prependMinus && !assembled.isEmpty { assembled = "-" + assembled }
        return FormattedDisplay(text: section.transliteration?.apply(to: assembled) ?? assembled, colorHex: section.colorHex)
    }

    private static func renderGeneralSection(
        _ section: FormatSection,
        renderedValue: String,
        prependMinus: Bool,
        fillWidth: Int?
    ) -> FormattedDisplay {
        var out = FillCollector()
        var insertedMinus = false
        for tok in section.rawTokens {
            switch tok {
            case .literal(let s), .unquoted(let s): out.append(s)
            case .padding: out.append(" ")
            case .repeatFill(let ch): out.setFill(ch)
            case .general, .textPlaceholder:
                out.append((prependMinus && !insertedMinus ? "-" : "") + renderedValue)
                insertedMinus = true
            default: break
            }
        }
        let assembled = out.build(fillWidth: fillWidth)
        return FormattedDisplay(text: section.transliteration?.apply(to: assembled) ?? assembled, colorHex: section.colorHex)
    }
}

// MARK: - Exact 15-Significant-Digit Decimal Engine & General Number Formatter

package enum DecimalRoundingMode: Sendable {
    case halfAwayFromZero
    case awayFromZero
    case towardZero
}

private struct DecimalDigits: Sendable, Equatable {
    var digits: [Int]
    var exponent: Int

    var isZero: Bool { digits.count == 1 && digits[0] == 0 }

    init(_ absValue: Double) {
        if absValue == 0.0 || absValue.isNaN || absValue.isInfinite {
            self.digits = [0]; self.exponent = 0; return
        }
        let formatted = String(format: "%.14e", abs(absValue)).lowercased()
        let parts = formatted.split(separator: "e", maxSplits: 1)
        var parsedDigits: [Int] = []
        parsedDigits.reserveCapacity(15)
        if let mantissa = parts.first {
            for ch in mantissa {
                if let ascii = ch.asciiValue, ascii >= 48, ascii <= 57 {
                    parsedDigits.append(Int(ascii - 48))
                }
            }
        }
        let exp = parts.count == 2 ? (Int(parts[1]) ?? 0) : 0
        while parsedDigits.count > 1 && parsedDigits.last == 0 {
            parsedDigits.removeLast()
        }
        if parsedDigits.isEmpty || (parsedDigits.count == 1 && parsedDigits[0] == 0) {
            self.digits = [0]; self.exponent = 0
        } else {
            self.digits = parsedDigits; self.exponent = exp
        }
    }

    init(digits: [Int], exponent: Int) {
        self.digits = digits
        self.exponent = exponent
        normalize()
    }

    mutating func shiftExponent(by delta: Int) {
        guard !isZero else { return }
        exponent += delta
    }

    private mutating func normalize() {
        while digits.count > 1 && digits.first == 0 {
            digits.removeFirst(); exponent -= 1
        }
        while digits.count > 1 && digits.last == 0 {
            digits.removeLast()
        }
        if digits.isEmpty || (digits.count == 1 && digits[0] == 0) {
            digits = [0]; exponent = 0
        }
    }

    func roundedToSignificantDigits(_ significantDigits: Int, mode: DecimalRoundingMode = .halfAwayFromZero) -> DecimalDigits {
        guard !isZero, significantDigits >= 1 else { return self }
        if digits.count <= significantDigits { return self }
        var kept = Array(digits.prefix(significantDigits))
        let shouldIncrement: Bool
        switch mode {
        case .halfAwayFromZero:
            shouldIncrement = digits[significantDigits] >= 5
        case .awayFromZero:
            shouldIncrement = digits[significantDigits...].contains { $0 > 0 }
        case .towardZero:
            shouldIncrement = false
        }
        var exp = exponent
        if shouldIncrement {
            var carry = 1
            for i in stride(from: kept.count - 1, through: 0, by: -1) {
                let sum = kept[i] + carry
                kept[i] = sum % 10
                carry = sum / 10
                if carry == 0 { break }
            }
            if carry > 0 {
                kept.insert(carry, at: 0)
                kept.removeLast()
                exp += 1
            }
        }
        return DecimalDigits(digits: kept, exponent: exp)
    }

    func roundedFixed(decimalPlaces: Int, mode: DecimalRoundingMode = .halfAwayFromZero) -> (integerDigits: String, fractionalDigits: [Int]) {
        let places = max(0, decimalPlaces)
        if isZero { return ("", Array(repeating: 0, count: places)) }

        let keptCount = exponent + places + 1
        if keptCount <= 0 {
            var frac = Array(repeating: 0, count: places)
            let shouldBump: Bool
            switch mode {
            case .halfAwayFromZero:
                shouldBump = (keptCount == 0 && digits[0] >= 5)
            case .awayFromZero:
                shouldBump = true
            case .towardZero:
                shouldBump = false
            }
            if shouldBump {
                if places == 0 { return ("1", []) }
                frac[places - 1] = 1
            }
            return ("", frac)
        }

        let rounded = keptCount < digits.count ? roundedToSignificantDigits(keptCount, mode: mode) : self
        if rounded.isZero { return ("", Array(repeating: 0, count: places)) }

        func digit(atPower power: Int) -> Int {
            let idx = rounded.exponent - power
            return (idx >= 0 && idx < rounded.digits.count) ? rounded.digits[idx] : 0
        }

        var intStr = String()
        if rounded.exponent >= 0 {
            intStr.reserveCapacity(rounded.exponent + 1)
            for p in stride(from: rounded.exponent, through: 0, by: -1) {
                intStr.append(Character(UnicodeScalar(UInt8(48 + digit(atPower: p)))))
            }
        }
        var frac: [Int] = []
        frac.reserveCapacity(places)
        if places > 0 {
            for p in 1...places { frac.append(digit(atPower: -p)) }
        }
        return (intStr, frac)
    }

    func toDouble() -> Double {
        if isZero { return 0.0 }
        var s = String(digits[0])
        if digits.count > 1 {
            s.append(".")
            for d in digits.dropFirst() {
                s.append(Character(UnicodeScalar(UInt8(48 + d))))
            }
        }
        s.append("e\(exponent)")
        return Double(s) ?? 0.0
    }
}

extension SpreadsheetFormat {
    /// Exact 15-significant-digit base-10 rounding for `ROUND`, `ROUNDUP`, `ROUNDDOWN`, and `TRUNC`.
    package static func roundDecimal(_ value: Double, digits: Int, mode: DecimalRoundingMode) -> Double {
        guard value.isFinite, value != 0.0 else { return value == 0.0 ? 0.0 : value }
        if digits > 15 { return value }
        let sign = value < 0 ? -1.0 : 1.0
        let dec = DecimalDigits(abs(value))
        let keptCount = dec.exponent + digits + 1
        if keptCount <= 0 {
            switch mode {
            case .halfAwayFromZero:
                if keptCount == 0 && dec.digits[0] >= 5 {
                    return sign * DecimalDigits(digits: [1], exponent: -digits).toDouble()
                }
                return 0.0
            case .awayFromZero:
                return sign * DecimalDigits(digits: [1], exponent: -digits).toDouble()
            case .towardZero:
                return 0.0
            }
        }
        if keptCount >= dec.digits.count {
            let quantized = dec.toDouble()
            return quantized == 0.0 ? 0.0 : sign * quantized
        }
        let rounded = dec.roundedToSignificantDigits(keptCount, mode: mode).toDouble()
        return rounded == 0.0 ? 0.0 : sign * rounded
    }

    /// Quantizes a finite `Double` to Excel's 15-significant-digit identity (so `0.1 + 0.2` and `0.3` share the same bit pattern).
    package static func canonical15DigitBits(_ value: Double) -> UInt64 {
        guard value.isFinite, value != 0.0 else { return 0 }
        let sign = value < 0 ? -1.0 : 1.0
        let q = sign * DecimalDigits(abs(value)).toDouble()
        return (q == 0.0 ? 0.0 : q).bitPattern
    }

    /// Exact 15-significant-digit string serializer for `<v>`, CSV, chart caches, and formula `coerceToString`
    /// (eliminating IEEE-754 artifacts such as `"0.30000000000000004"`).
    package static func canonicalNumberString(_ value: Double) -> String {
        guard value.isFinite else { return "#NUM!" }
        if value == 0.0 { return "0" }
        let sign = value < 0 ? "-" : ""
        let dec = DecimalDigits(abs(value))
        if dec.isZero { return "0" }
        if dec.exponent >= 0 && dec.exponent < 15 {
            let maxFrac = max(0, 14 - dec.exponent)
            let (intStr, frac) = dec.roundedFixed(decimalPlaces: maxFrac)
            let trimmed = trimTrailingZeroDigits(frac)
            let base = intStr.isEmpty ? "0" : intStr
            return trimmed.isEmpty ? (sign + base) : (sign + base + "." + trimmed)
        }
        if dec.exponent >= -4 && dec.exponent < 0 {
            let maxFrac = min(18, 14 - dec.exponent)
            let (_, frac) = dec.roundedFixed(decimalPlaces: maxFrac)
            let trimmed = trimTrailingZeroDigits(frac)
            return trimmed.isEmpty ? "0" : (sign + "0." + trimmed)
        }
        let lead = String(dec.digits[0])
        let rest = trimTrailingZeroDigits(Array(dec.digits.dropFirst()))
        let expSign = dec.exponent >= 0 ? "+" : "-"
        let expDigits = zeroPad(abs(dec.exponent), minDigits: 2)
        return rest.isEmpty ? "\(sign)\(lead)E\(expSign)\(expDigits)" : "\(sign)\(lead).\(rest)E\(expSign)\(expDigits)"
    }

    static func formatGeneralNumber(_ value: Double) -> String {
        guard !value.isNaN && !value.isInfinite else { return "#NUM!" }
        if value == 0.0 { return "0" }
        let sign = value < 0 ? "-" : ""
        let dec = DecimalDigits(abs(value))
        if dec.isZero { return "0" }
        let exp = dec.exponent

        if exp >= 0 && exp <= 10 {
            if exp == 10 {
                let rounded = dec.roundedToSignificantDigits(11)
                if rounded.exponent >= 11 { return sign + formatGeneralScientific(rounded) }
                let (intStr, _) = rounded.roundedFixed(decimalPlaces: 0)
                return sign + (intStr.isEmpty ? "0" : intStr)
            } else {
                let rounded = dec.roundedToSignificantDigits(10)
                if rounded.exponent == 10 {
                    let (intStr, _) = rounded.roundedFixed(decimalPlaces: 0)
                    return sign + intStr
                }
                let maxFrac = max(0, 9 - rounded.exponent)
                let (intStr, frac) = rounded.roundedFixed(decimalPlaces: maxFrac)
                let trimmedFrac = trimTrailingZeroDigits(frac)
                let baseInt = intStr.isEmpty ? "0" : intStr
                return trimmedFrac.isEmpty ? (sign + baseInt) : (sign + baseInt + "." + trimmedFrac)
            }
        }

        if exp >= -4 && exp <= -1 {
            let sigDigits = max(1, 10 + exp)
            let rounded = dec.roundedToSignificantDigits(sigDigits)
            if rounded.exponent >= 0 {
                let (intStr, _) = rounded.roundedFixed(decimalPlaces: 0)
                return sign + (intStr.isEmpty ? "1" : intStr)
            }
            let (_, frac) = rounded.roundedFixed(decimalPlaces: 9)
            let trimmedFrac = trimTrailingZeroDigits(frac)
            return trimmedFrac.isEmpty ? "0" : (sign + "0." + trimmedFrac)
        }

        if exp >= -9 && exp <= -5 {
            let maxSigThatFits11Chars = 10 + exp
            if dec.digits.count <= maxSigThatFits11Chars {
                let (_, frac) = dec.roundedFixed(decimalPlaces: 9)
                let trimmedFrac = trimTrailingZeroDigits(frac)
                if !trimmedFrac.isEmpty && (2 + trimmedFrac.count) <= 11 {
                    return sign + "0." + trimmedFrac
                }
            }
        }
        return sign + formatGeneralScientific(dec)
    }

    private static func formatGeneralScientific(_ dec: DecimalDigits) -> String {
        let prelimExpDigits = String(abs(dec.exponent)).count
        let expWidth = max(2, prelimExpDigits) + 2
        let sigBudget = max(1, 11 - expWidth - 1)
        let rounded = dec.roundedToSignificantDigits(sigBudget)
        let lead = String(rounded.digits[0])
        let trimmedFrac = trimTrailingZeroDigits(Array(rounded.digits.dropFirst()))
        let expSign = rounded.exponent >= 0 ? "+" : "-"
        let absExpStr = zeroPad(abs(rounded.exponent), minDigits: 2)
        return trimmedFrac.isEmpty ? "\(lead)E\(expSign)\(absExpStr)" : "\(lead).\(trimmedFrac)E\(expSign)\(absExpStr)"
    }

    private static func trimTrailingZeroDigits(_ digits: [Int]) -> String {
        var lastNonZero = digits.count - 1
        while lastNonZero >= 0 && digits[lastNonZero] == 0 { lastNonZero -= 1 }
        guard lastNonZero >= 0 else { return "" }
        var out = String()
        out.reserveCapacity(lastNonZero + 1)
        for idx in 0...lastNonZero {
            out.append(Character(UnicodeScalar(UInt8(48 + digits[idx]))))
        }
        return out
    }

    fileprivate static func zeroPad(_ value: Int, minDigits: Int) -> String {
        let raw = String(abs(value))
        return raw.count >= minDigits ? raw : String(repeating: "0", count: minDigits - raw.count) + raw
    }

    fileprivate static func zeroPad64(_ value: Int64, minDigits: Int) -> String {
        let raw = String(abs(value))
        return raw.count >= minDigits ? raw : String(repeating: "0", count: minDigits - raw.count) + raw
    }
}

// MARK: - Decimal, Scientific & Fraction Renderers

extension SpreadsheetFormat {
    private struct FillCollector: Sendable {
        var before = String()
        var after = String()
        var fillChar: Character?

        mutating func append(_ text: String) {
            if fillChar == nil { before.append(text) } else { after.append(text) }
        }

        mutating func setFill(_ ch: Character) {
            if fillChar == nil { fillChar = ch }
        }

        mutating func appendAffixes(_ pieces: [AffixPiece], textReplacement: String = "") {
            for piece in pieces {
                switch piece {
                case .literal(let s): append(s)
                case .padding: append(" ")
                case .repeatFill(let ch): setFill(ch)
                case .percent: append("%")
                case .textPlaceholder: append(textReplacement)
                }
            }
        }

        func build(fillWidth: Int?) -> String {
            guard let fillChar, let width = fillWidth else { return before + after }
            let repeatCount = max(0, width - before.count - after.count)
            return repeatCount == 0 ? (before + after) : (before + String(repeating: fillChar, count: repeatCount) + after)
        }
    }

    private static func renderDecimal(
        absValue: Double,
        spec: DecimalSpec,
        prependMinus: Bool,
        transliteration: NumeralTransliteration?,
        fillWidth: Int?
    ) -> String {
        var dec = DecimalDigits(absValue)
        if spec.percentCount > 0 { dec.shiftExponent(by: 2 * spec.percentCount) }
        if spec.thousandScaleCount > 0 { dec.shiftExponent(by: -3 * spec.thousandScaleCount) }
        let (intDigitsStr, fracDigits) = dec.roundedFixed(decimalPlaces: spec.fractionalPlaceholders.count)

        var out = FillCollector()
        if prependMinus { out.append("-") }
        out.appendAffixes(spec.prefix)
        renderIntegerPlaceholders(
            digitsString: intDigitsStr, placeholders: spec.integerPlaceholders,
            interleavedAfter: spec.integerInterleavedAfter, useGrouping: spec.useGrouping, into: &out
        )
        if spec.hasDecimalPoint {
            out.append(".")
            out.appendAffixes(spec.affixImmediatelyAfterDot)
            renderFractionalPlaceholders(
                fracDigits: fracDigits, placeholders: spec.fractionalPlaceholders,
                interleavedAfter: spec.fractionalInterleavedAfter, into: &out
            )
        }
        out.appendAffixes(spec.suffix)
        let built = out.build(fillWidth: fillWidth)
        return transliteration?.apply(to: built) ?? built
    }

    private static func renderIntegerPlaceholders(
        digitsString: String,
        placeholders: [PlaceholderKind],
        interleavedAfter: [[AffixPiece]]?,
        useGrouping: Bool,
        into out: inout FillCollector
    ) {
        guard !placeholders.isEmpty else {
            if !digitsString.isEmpty { out.append(useGrouping ? groupDigits3(digitsString) : digitsString) }
            return
        }
        let digitChars = Array(digitsString)
        let pCount = placeholders.count
        let firstForcedZeroIdx = placeholders.firstIndex(of: .zero)
        let forcedZeroDigitsCount = firstForcedZeroIdx.map { pCount - $0 } ?? 0
        let totalActiveDigits = max(digitChars.count, forcedZeroDigitsCount)

        func formatDigit(_ ch: Character, rem: Int) -> String {
            (useGrouping && rem > 0 && rem % 3 == 0) ? (String(ch) + ",") : String(ch)
        }

        if digitChars.count > pCount {
            let overflowCount = digitChars.count - pCount
            for idx in 0..<pCount {
                if idx == 0 {
                    for dIdx in 0...overflowCount {
                        out.append(formatDigit(digitChars[dIdx], rem: digitChars.count - 1 - dIdx))
                    }
                } else {
                    let dIdx = overflowCount + idx
                    out.append(formatDigit(digitChars[dIdx], rem: digitChars.count - 1 - dIdx))
                }
                if let interleaved = interleavedAfter, idx < interleaved.count {
                    out.appendAffixes(interleaved[idx])
                }
            }
        } else {
            let padSlots = pCount - digitChars.count
            for idx in 0..<pCount {
                if idx < padSlots {
                    let dist = pCount - 1 - idx
                    let active = dist < totalActiveDigits
                    switch placeholders[idx] {
                    case .zero: out.append(formatDigit("0", rem: dist))
                    case .question: out.append(active ? formatDigit("0", rem: dist) : " ")
                    case .hash: if active { out.append(formatDigit("0", rem: dist)) }
                    }
                } else {
                    let dIdx = idx - padSlots
                    out.append(formatDigit(digitChars[dIdx], rem: digitChars.count - 1 - dIdx))
                }
                if let interleaved = interleavedAfter, idx < interleaved.count {
                    out.appendAffixes(interleaved[idx])
                }
            }
        }
    }

    private static func renderFractionalPlaceholders(
        fracDigits: [Int],
        placeholders: [PlaceholderKind],
        interleavedAfter: [[AffixPiece]]?,
        into out: inout FillCollector
    ) {
        var lastNonZero = -1
        for i in fracDigits.indices where fracDigits[i] != 0 { lastNonZero = i }
        for idx in placeholders.indices {
            let d = idx < fracDigits.count ? fracDigits[idx] : 0
            if idx <= lastNonZero {
                out.append(String(d))
            } else {
                switch placeholders[idx] {
                case .zero: out.append("0")
                case .question: out.append(" ")
                case .hash: break
                }
            }
            if let interleaved = interleavedAfter, idx < interleaved.count {
                out.appendAffixes(interleaved[idx])
            }
        }
    }

    private static func groupDigits3(_ digits: String) -> String {
        let chars = Array(digits)
        guard chars.count > 3 else { return digits }
        var out = String()
        out.reserveCapacity(chars.count + chars.count / 3)
        for (i, ch) in chars.enumerated() {
            out.append(ch)
            let rem = chars.count - 1 - i
            if rem > 0 && rem % 3 == 0 { out.append(",") }
        }
        return out
    }

    private static func renderScientific(
        absValue: Double,
        spec: ScientificSpec,
        prependMinus: Bool,
        transliteration: NumeralTransliteration?,
        fillWidth: Int?
    ) -> String {
        var dec = DecimalDigits(absValue)
        if spec.percentCount > 0 { dec.shiftExponent(by: 2 * spec.percentCount) }
        let intPCount = spec.integerPlaceholders.count
        let fracPCount = spec.fractionalPlaceholders.count
        let hasFlexibleIntBlock = spec.integerPlaceholders.contains { $0 == .hash || $0 == .question }

        var chosenExp = 0
        var mantissa = dec
        if !dec.isZero {
            if intPCount == 0 {
                chosenExp = dec.exponent + 1; mantissa.exponent = -1
            } else if hasFlexibleIntBlock && intPCount > 1 {
                chosenExp = floorDiv(dec.exponent, intPCount) * intPCount
                mantissa.exponent = dec.exponent - chosenExp
            } else {
                chosenExp = dec.exponent - (intPCount - 1)
                mantissa.exponent = intPCount - 1
            }
            let (prelimInt, _) = mantissa.roundedFixed(decimalPlaces: fracPCount)
            if intPCount == 0 && !prelimInt.isEmpty {
                mantissa.shiftExponent(by: -1); chosenExp += 1
            } else if intPCount > 0 && prelimInt.count > max(1, intPCount) {
                let step = (hasFlexibleIntBlock && intPCount > 1) ? intPCount : 1
                mantissa.shiftExponent(by: -step); chosenExp += step
            }
        }

        let (intDigitsStr, fracDigits) = mantissa.roundedFixed(decimalPlaces: fracPCount)
        var out = FillCollector()
        if prependMinus { out.append("-") }
        out.appendAffixes(spec.prefix)
        renderIntegerPlaceholders(
            digitsString: intDigitsStr, placeholders: spec.integerPlaceholders,
            interleavedAfter: nil, useGrouping: spec.useGrouping, into: &out
        )
        if spec.hasDecimalPoint {
            out.append(".")
            renderFractionalPlaceholders(fracDigits: fracDigits, placeholders: spec.fractionalPlaceholders, interleavedAfter: nil, into: &out)
        }
        out.append(String(spec.exponentChar))
        if chosenExp < 0 { out.append("-") } else if spec.alwaysShowExponentSign { out.append("+") }
        renderIntegerPlaceholders(
            digitsString: chosenExp == 0 ? "" : String(abs(chosenExp)),
            placeholders: spec.exponentPlaceholders, interleavedAfter: nil, useGrouping: false, into: &out
        )
        out.appendAffixes(spec.suffix)
        let built = out.build(fillWidth: fillWidth)
        return transliteration?.apply(to: built) ?? built
    }

    private static func floorDiv(_ a: Int, _ b: Int) -> Int {
        let q = a / b
        let r = a % b
        return (r != 0 && ((r < 0) != (b < 0))) ? (q - 1) : q
    }

    private static func renderFraction(
        absValue: Double,
        spec: FractionSpec,
        prependMinus: Bool,
        transliteration: NumeralTransliteration?,
        fillWidth: Int?
    ) -> String {
        var scaled = absValue
        for _ in 0..<spec.percentCount { scaled *= 100.0 }

        let hasIntegerPart = !spec.integerPlaceholders.isEmpty
        var wholePart: Int64 = 0
        var numerator: Int64 = 0
        var denominator: Int64 = 1

        if let fixedDen = spec.fixedDenominator {
            let d = Int64(fixedDen)
            denominator = d
            if hasIntegerPart {
                let w = scaled.rounded(.down)
                wholePart = Int64(w)
                numerator = Int64((max(0.0, scaled - w) * Double(d) + 0.5 + 1e-11).rounded(.down))
                if numerator >= d { wholePart += 1; numerator -= d }
            } else {
                numerator = Int64((scaled * Double(d) + 0.5 + 1e-11).rounded(.down))
            }
        } else {
            let denomDigits = max(1, min(spec.denominatorPlaceholders.count, 7))
            var maxDen = 1
            for _ in 0..<denomDigits { maxDen *= 10 }
            maxDen -= 1
            let w = scaled.rounded(.down)
            let baseWhole = Int64(w)
            let (p, q) = bestRationalApproximation(of: max(0.0, scaled - w), maxDenominator: maxDen)
            if hasIntegerPart {
                if p >= q { wholePart = baseWhole + 1; numerator = 0; denominator = 1 } else {
                    wholePart = baseWhole; numerator = Int64(p); denominator = Int64(q)
                }
            } else {
                denominator = Int64(q); numerator = baseWhole * Int64(q) + Int64(p)
            }
        }

        var out = FillCollector()
        if prependMinus { out.append("-") }
        out.appendAffixes(spec.prefix)

        if hasIntegerPart {
            if numerator == 0 && !spec.numeratorPlaceholders.contains(.zero) {
                let intStr = wholePart == 0 ? "0" : String(wholePart)
                if wholePart == 0 && !spec.integerPlaceholders.contains(.zero) {
                    let padSpaces = spec.integerPlaceholders.dropLast().filter { $0 == .question }.count
                    if padSpaces > 0 { out.append(String(repeating: " ", count: padSpaces)) }
                    out.append("0")
                } else {
                    renderIntegerPlaceholders(
                        digitsString: wholePart == 0 ? "" : intStr, placeholders: spec.integerPlaceholders,
                        interleavedAfter: nil, useGrouping: spec.useGrouping, into: &out
                    )
                }
                let qNum = spec.numeratorPlaceholders.filter { $0 == .question }.count
                let qDen = spec.fixedDenominator.map { qNum > 0 ? String($0).count : 0 }
                    ?? spec.denominatorPlaceholders.filter { $0 == .question }.count
                if qNum > 0 || qDen > 0 {
                    out.appendAffixes(spec.separatorBetweenIntAndNum)
                    out.appendAffixes(spec.preSlashAffix)
                    out.append(String(repeating: " ", count: qNum + 1 + qDen))
                    out.appendAffixes(spec.postSlashAffix)
                }
            } else {
                renderIntegerPlaceholders(
                    digitsString: wholePart == 0 ? "" : String(wholePart), placeholders: spec.integerPlaceholders,
                    interleavedAfter: nil, useGrouping: spec.useGrouping, into: &out
                )
                out.appendAffixes(spec.separatorBetweenIntAndNum)
                renderNumeratorAndDenominator(numerator: numerator, denominator: denominator, spec: spec, into: &out)
            }
        } else {
            renderNumeratorAndDenominator(numerator: numerator, denominator: denominator, spec: spec, into: &out)
        }

        out.appendAffixes(spec.suffix)
        let built = out.build(fillWidth: fillWidth)
        return transliteration?.apply(to: built) ?? built
    }

    private static func renderNumeratorAndDenominator(
        numerator: Int64,
        denominator: Int64,
        spec: FractionSpec,
        into out: inout FillCollector
    ) {
        if numerator == 0 && !spec.numeratorPlaceholders.contains(.zero) {
            let leadSpaces = max(0, spec.numeratorPlaceholders.filter { $0 == .question }.count - 1)
            if leadSpaces > 0 { out.append(String(repeating: " ", count: leadSpaces)) }
            out.append("0")
        } else {
            renderIntegerPlaceholders(
                digitsString: numerator == 0 ? "" : String(numerator), placeholders: spec.numeratorPlaceholders,
                interleavedAfter: nil, useGrouping: false, into: &out
            )
        }
        out.appendAffixes(spec.preSlashAffix)
        out.append("/")
        out.appendAffixes(spec.postSlashAffix)

        if let fixed = spec.fixedDenominator {
            out.append(String(fixed))
        } else {
            let denStr = String(denominator)
            let pList = spec.denominatorPlaceholders
            if denStr.count >= pList.count {
                out.append(denStr)
            } else {
                var leadingZeros = 0, trailingSpaces = 0
                for idx in 0..<(pList.count - denStr.count) {
                    switch pList[idx] {
                    case .zero: leadingZeros += 1
                    case .question: trailingSpaces += 1
                    case .hash: break
                    }
                }
                if leadingZeros > 0 { out.append(String(repeating: "0", count: leadingZeros)) }
                out.append(denStr)
                if trailingSpaces > 0 { out.append(String(repeating: " ", count: trailingSpaces)) }
            }
        }
    }

    static func bestRationalApproximation(of x: Double, maxDenominator: Int) -> (numerator: Int, denominator: Int) {
        let maxDen = max(1, maxDenominator)
        if x <= 0.0 { return (0, 1) }
        if x >= 1.0 { return (1, 1) }
        var p0 = 0, q0 = 1, p1 = 1, q1 = 0
        var r = x
        for _ in 0..<64 {
            let aDouble = r.rounded(.down)
            if aDouble > Double(Int.max / 2) { break }
            let a = Int(aDouble)
            if q1 > 0 && a > (maxDen - q0) / q1 {
                let k = (maxDen - q0) / q1
                if k > 0 {
                    let pk = k * p1 + p0, qk = k * q1 + q0
                    if abs(x - Double(pk) / Double(qk)) < abs(x - Double(p1) / Double(q1)) - 1e-15 {
                        return (pk, qk)
                    }
                }
                return (p1, max(1, q1))
            }
            let p2 = a * p1 + p0, q2 = a * q1 + q0
            if q2 > maxDen { break }
            p0 = p1; q0 = q1; p1 = p2; q1 = q2
            let rem = r - Double(a)
            if rem < 1e-12 { break }
            r = 1.0 / rem
        }
        return (p1, max(1, q1))
    }
}

// MARK: - Unified O(1) Hinnant Civil Date, Lotus 1900 Bug & Japanese Era Engine

private struct JapaneseEra: Sendable, Equatable {
    let latinInitial: String
    let shortKanji: String
    let fullKanji: String
    let startYear: Int
    let startMonth: Int
    let startDay: Int

    func contains(year: Int, month: Int, day: Int) -> Bool {
        if year != startYear { return year > startYear }
        if month != startMonth { return month > startMonth }
        return day >= startDay
    }
}

private struct ExcelCalendarDate: Sendable, Equatable {
    let year: Int
    let month: Int
    let day: Int
    let weekdayIndex: Int
    let hour24: Int
    let minute: Int
    let second: Int
    let fractionalTicks: Int
    let fractionalScale: Int
    let totalTicks: Int64
}

extension SpreadsheetFormat {
    private static let japaneseEras: [JapaneseEra] = [
        JapaneseEra(latinInitial: "R", shortKanji: "令", fullKanji: "令和", startYear: 2019, startMonth: 5, startDay: 1),
        JapaneseEra(latinInitial: "H", shortKanji: "平", fullKanji: "平成", startYear: 1989, startMonth: 1, startDay: 8),
        JapaneseEra(latinInitial: "S", shortKanji: "昭", fullKanji: "昭和", startYear: 1926, startMonth: 12, startDay: 25),
        JapaneseEra(latinInitial: "T", shortKanji: "大", fullKanji: "大正", startYear: 1912, startMonth: 7, startDay: 30),
        JapaneseEra(latinInitial: "M", shortKanji: "明", fullKanji: "明治", startYear: 1868, startMonth: 9, startDay: 8)
    ]

    fileprivate static let shortMonthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    fileprivate static let fullMonthNames = [
        "January", "February", "March", "April", "May", "June",
        "July", "August", "September", "October", "November", "December"
    ]
    private static let narrowMonthNames = ["J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D"]
    private static let shortWeekdayNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private static let fullWeekdayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    private static let shortJapaneseWeekdays = ["日", "月", "火", "水", "木", "金", "土"]
    private static let fullJapaneseWeekdays = ["日曜日", "月曜日", "火曜日", "水曜日", "木曜日", "金曜日", "土曜日"]

    private static func resolveJapaneseEra(year: Int, month: Int, day: Int) -> (era: JapaneseEra, eraYear: Int)? {
        for era in japaneseEras where era.contains(year: year, month: day == 0 ? 1 : month, day: max(1, day)) {
            return (era, year - era.startYear + 1)
        }
        return nil
    }

    private static func decodeExcelSerial(_ serial: Double, fractionalSecondDigits: Int, epoch1904: Bool) -> ExcelCalendarDate? {
        guard serial >= 0.0, serial.isFinite else { return nil }

        var scale = 1
        for _ in 0..<max(0, min(fractionalSecondDigits, 9)) { scale *= 10 }
        let ticksPerSecond = Int64(scale)
        let ticksPerDay = Int64(86_400) * ticksPerSecond

        let wholeDaysFloor = serial.rounded(.down)
        guard wholeDaysFloor < Double(Int64.max / ticksPerDay) else { return nil }
        let wholeDays = Int64(wholeDaysFloor)
        let dayTicks = Int64((max(0.0, serial - wholeDaysFloor) * Double(ticksPerDay) + 0.5 + 1e-9).rounded(.down))
        let carryDays = dayTicks / ticksPerDay
        let remTicks = dayTicks % ticksPerDay
        let totalTicks = wholeDays * ticksPerDay + dayTicks
        let daySerial = Int(wholeDays + carryDays)

        let totalSecondsInDay = Int(remTicks / ticksPerSecond)
        let fractionalTicks = Int(remTicks % ticksPerSecond)
        let hour24 = totalSecondsInDay / 3600
        let minute = (totalSecondsInDay % 3600) / 60
        let second = totalSecondsInDay % 60

        let year: Int, month: Int, day: Int, weekdayIndex: Int
        if epoch1904 {
            let eff = daySerial + 1462
            (year, month, day) = civilFromExcel1899Dec30Offset(eff)
            weekdayIndex = ((eff % 7) + 6) % 7
        } else {
            if daySerial == 0 {
                year = 1900; month = 1; day = 0; weekdayIndex = 6
            } else if daySerial < 60 {
                if daySerial <= 31 { year = 1900; month = 1; day = daySerial } else { year = 1900; month = 2; day = daySerial - 31 }
                weekdayIndex = ((daySerial % 7) + 6) % 7
            } else if daySerial == 60 {
                year = 1900; month = 2; day = 29; weekdayIndex = 3
            } else {
                (year, month, day) = civilFromExcel1899Dec30Offset(daySerial)
                weekdayIndex = ((daySerial % 7) + 6) % 7
            }
        }
        return ExcelCalendarDate(
            year: year, month: month, day: day, weekdayIndex: weekdayIndex,
            hour24: hour24, minute: minute, second: second,
            fractionalTicks: fractionalTicks, fractionalScale: scale, totalTicks: totalTicks
        )
    }

    /// Howard Hinnant's O(1) proleptic Gregorian `civil_from_days`, anchored at `1899-12-30` (`offset == 0`).
    static func civilFromExcel1899Dec30Offset(_ daysSince1899Dec30: Int) -> (year: Int, month: Int, day: Int) {
        let z = daysSince1899Dec30 - 25_569 + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp + (mp < 10 ? 3 : -9)
        return (y + (m <= 2 ? 1 : 0), m, d)
    }

    /// Howard Hinnant's O(1) `days_from_civil`, returning days relative to `1970-01-01` (`0`).
    static func daysSince1970(year: Int, month: Int, day: Int) -> Int {
        let y = year - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    private static func renderDateTimeSection(
        serial: Double,
        tokens: [DateToken],
        is12Hour: Bool,
        fractionalSecondDigits: Int,
        epoch1904: Bool,
        useGannen: Bool,
        transliteration: NumeralTransliteration?,
        fillWidth: Int?
    ) -> String {
        guard let dt = decodeExcelSerial(serial, fractionalSecondDigits: fractionalSecondDigits, epoch1904: epoch1904) else {
            return "#####"
        }
        let eraInfo = resolveJapaneseEra(year: dt.year, month: dt.month, day: max(1, dt.day))
        let ticksPerSecond = Int64(dt.fractionalScale)
        var out = FillCollector()

        let hasFullEraName = tokens.contains {
            if case .eraName(let c) = $0 { return c >= 3 }
            return false
        }
        for token in tokens {
            switch token {
            case .literal(let s): out.append(s)
            case .padding: out.append(" ")
            case .repeatFill(let ch): out.setFill(ch)
            case .year(let count):
                out.append(count <= 2 ? zeroPad(dt.year % 100, minDigits: 2) : zeroPad(dt.year, minDigits: 4))
            case .month(let count):
                let mIndex = max(0, min(11, dt.month - 1))
                switch count {
                case 1: out.append(String(dt.month))
                case 2: out.append(zeroPad(dt.month, minDigits: 2))
                case 3: out.append(shortMonthNames[mIndex])
                case 4: out.append(fullMonthNames[mIndex])
                default: out.append(narrowMonthNames[mIndex])
                }
            case .day(let count):
                switch count {
                case 1: out.append(String(dt.day))
                case 2: out.append(zeroPad(dt.day, minDigits: 2))
                case 3: out.append(shortWeekdayNames[dt.weekdayIndex])
                default: out.append(fullWeekdayNames[dt.weekdayIndex])
                }
            case .japaneseWeekday(let count):
                out.append(count <= 3 ? shortJapaneseWeekdays[dt.weekdayIndex] : fullJapaneseWeekdays[dt.weekdayIndex])
            case .eraName(let count):
                if let (era, _) = eraInfo {
                    switch count {
                    case 1: out.append(era.latinInitial)
                    case 2: out.append(era.shortKanji)
                    default: out.append(era.fullKanji)
                    }
                }
            case .eraYear(let count):
                if let (_, eraYear) = eraInfo {
                    if (useGannen || (hasFullEraName && count == 1)) && eraYear == 1 {
                        out.append("元")
                    } else {
                        out.append(count == 1 ? String(eraYear) : zeroPad(eraYear, minDigits: 2))
                    }
                } else {
                    out.append(count == 1 ? String(dt.year) : zeroPad(dt.year, minDigits: 4))
                }
            case .hour(let count):
                let displayHour = is12Hour ? ((dt.hour24 % 12 == 0) ? 12 : (dt.hour24 % 12)) : dt.hour24
                out.append(count == 1 ? String(displayHour) : zeroPad(displayHour, minDigits: 2))
            case .minute(let count):
                out.append(count == 1 ? String(dt.minute) : zeroPad(dt.minute, minDigits: 2))
            case .second(let count):
                out.append(count == 1 ? String(dt.second) : zeroPad(dt.second, minDigits: 2))
            case .fractionalSecond(let digits):
                var divisor = 1
                if fractionalSecondDigits > digits {
                    for _ in 0..<(fractionalSecondDigits - digits) { divisor *= 10 }
                }
                out.append("." + zeroPad(dt.fractionalTicks / divisor, minDigits: digits))
            case .elapsedHours(let width):
                out.append(zeroPad64(dt.totalTicks / (Int64(3600) * ticksPerSecond), minDigits: width))
            case .elapsedMinutes(let width):
                out.append(zeroPad64(dt.totalTicks / (Int64(60) * ticksPerSecond), minDigits: width))
            case .elapsedSeconds(let width):
                out.append(zeroPad64(dt.totalTicks / ticksPerSecond, minDigits: width))
            case .amPm(let amText, let pmText):
                out.append(dt.hour24 < 12 ? amText : pmText)
            }
        }
        let built = out.build(fillWidth: fillWidth)
        return transliteration?.apply(to: built) ?? built
    }
}

// MARK: - O(1) Civil Date/Serial Engine (Shared by Reader, Writer, Formatter & Formula Engine)

public enum ExcelDateEngine {
    public struct DateTimeParts: Equatable, Sendable {
        public let year: Int
        public let month: Int
        public let day: Int
        public let hour: Int
        public let minute: Int
        public let second: Int
    }

    private static let secondsPerDay: Double = 86_400.0
    private static let epoch1900ZeroTimestamp: TimeInterval = -2_209_075_200.0 // 1899-12-31 00:00:00 UTC
    private static let epoch1904ZeroTimestamp: TimeInterval = -2_082_844_800.0 // 1904-01-01 00:00:00 UTC

    public static func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return cal
    }

    public static func dateToSerial(_ date: Date, uses1904: Bool) -> Double {
        let ts = date.timeIntervalSince1970
        if uses1904 {
            return (ts - epoch1904ZeroTimestamp) / secondsPerDay
        }
        let rawDays = (ts - epoch1900ZeroTimestamp) / secondsPerDay
        return rawDays >= 60.0 ? (rawDays + 1.0) : rawDays
    }

    public static func serialToDate(_ serial: Double, uses1904: Bool) -> Date? {
        guard serial.isFinite, serial >= 0 else { return nil }
        if uses1904 {
            return Date(timeIntervalSince1970: epoch1904ZeroTimestamp + serial * secondsPerDay)
        }
        let adjusted = serial >= 61.0 ? (serial - 1.0) : (serial >= 60.0 ? 59.0 + (serial - 60.0) : serial)
        return Date(timeIntervalSince1970: epoch1900ZeroTimestamp + adjusted * secondsPerDay)
    }

    /// Exact O(1) Excel `DATE(year, month, day)` supporting 1900 fictional leap day rollover
    /// (`DATE(1900, 1, 60) == 60`, `DATE(1900, 3, 0) == 60`, `DATE(1900, 2, 29) == 60`).
    public static func makeSerial<E: Error>(
        year: Int,
        month: Int,
        day: Int,
        uses1904: Bool,
        numError: E
    ) -> Result<Double, E> {
        var y = year
        if y >= 0 && y < 1900 { y += 1900 }
        guard y >= 1900 && y <= 9999 else { return .failure(numError) }

        let totalMonths = y * 12 + (month - 1)
        let normYear = totalMonths >= 0 ? (totalMonths / 12) : ((totalMonths - 11) / 12)
        let normMonth = totalMonths - normYear * 12 + 1
        guard normYear >= 1899 && normYear <= 9999 else { return .failure(numError) }

        if uses1904 {
            // 1904-01-01 is -24107 days since 1970-01-01
            let firstOfMonth = SpreadsheetFormat.daysSince1970(year: normYear, month: normMonth, day: 1) + 24_107
            let serial = firstOfMonth + (day - 1)
            guard serial >= 0, normYear < 9999 || serial <= 2_957_003 else { return .failure(numError) }
            return .success(Double(serial))
        } else {
            // 1899-12-31 is -25568 days since 1970-01-01
            let gDays1st = SpreadsheetFormat.daysSince1970(year: normYear, month: normMonth, day: 1) + 25_568
            let serial: Int
            if normYear < 1900 || (normYear == 1900 && normMonth <= 2) {
                serial = gDays1st + (day - 1)
            } else {
                // On/after 1900-03-01, Excel's fictional 1900-02-29 shifts the 1st of the month by +1
                serial = (gDays1st + 1) + (day - 1)
            }
            guard serial >= 0 && serial <= 2_958_465 else { return .failure(numError) }
            return .success(Double(serial))
        }
    }

    public static func components<E: Error>(
        fromSerial serial: Double,
        uses1904: Bool,
        numError: E
    ) -> Result<DateTimeParts, E> {
        guard serial.isFinite && serial >= 0 else { return .failure(numError) }
        var wholeDays = Int(floor(serial + 1e-11))
        let frac = max(0.0, serial - Double(wholeDays))
        var totalSeconds = Int((frac * secondsPerDay).rounded())
        if totalSeconds >= 86_400 {
            wholeDays += 1
            totalSeconds -= 86_400
        }
        let hour = (totalSeconds / 3600) % 24
        let minute = (totalSeconds % 3600) / 60
        let second = totalSeconds % 60

        if uses1904 {
            let (y, m, d) = SpreadsheetFormat.civilFromExcel1899Dec30Offset(wholeDays + 1462)
            return .success(DateTimeParts(year: y, month: m, day: d, hour: hour, minute: minute, second: second))
        } else {
            if wholeDays == 0 {
                return .success(DateTimeParts(year: 1900, month: 1, day: 0, hour: hour, minute: minute, second: second))
            }
            if wholeDays == 60 {
                return .success(DateTimeParts(year: 1900, month: 2, day: 29, hour: hour, minute: minute, second: second))
            }
            if wholeDays < 60 {
                let m = wholeDays <= 31 ? 1 : 2
                let d = wholeDays <= 31 ? wholeDays : (wholeDays - 31)
                return .success(DateTimeParts(year: 1900, month: 2 == m ? 2 : 1, day: d, hour: hour, minute: minute, second: second))
            }
            let (y, m, d) = SpreadsheetFormat.civilFromExcel1899Dec30Offset(wholeDays)
            return .success(DateTimeParts(year: y, month: m, day: d, hour: hour, minute: minute, second: second))
        }
    }

    /// Fast pure-Swift ISO-8601 parser for SpreadsheetML `t="d"` cells (`YYYY-MM-DD`, optional `THH:MM[:SS[.sss]]`, optional `Z`/`±HH:MM`).
    package static func parseISO8601Date(_ text: String) -> Date? {
        var copy = text
        return copy.withUTF8 { buf in
            var i = 0
            var end = buf.count
            while i < end && (buf[i] == 32 || buf[i] == 9 || buf[i] == 10 || buf[i] == 13) { i += 1 }
            while end > i && (buf[end - 1] == 32 || buf[end - 1] == 9 || buf[end - 1] == 10 || buf[end - 1] == 13) { end -= 1 }
            guard end - i >= 10 else { return nil }

            func readDigits(_ count: Int) -> Int? {
                guard i + count <= end else { return nil }
                var val = 0
                for _ in 0..<count {
                    let b = buf[i]
                    guard b >= 48 && b <= 57 else { return nil }
                    val = val * 10 + Int(b - 48)
                    i += 1
                }
                return val
            }

            guard let year = readDigits(4), i < end, buf[i] == 45 else { return nil }
            i += 1
            guard let month = readDigits(2), (1...12).contains(month), i < end, buf[i] == 45 else { return nil }
            i += 1
            guard let day = readDigits(2), (1...Self.daysInCivilMonth(year: year, month: month)).contains(day) else { return nil }

            let days = SpreadsheetFormat.daysSince1970(year: year, month: month, day: day)
            if i == end {
                return Date(timeIntervalSince1970: Double(days) * secondsPerDay)
            }
            guard buf[i] == 84 || buf[i] == 116 || buf[i] == 32 else { return nil } // 'T', 't', or ' '
            i += 1
            guard let hour = readDigits(2), (0...23).contains(hour), i < end, buf[i] == 58 else { return nil }
            i += 1
            guard let minute = readDigits(2), (0...59).contains(minute) else { return nil }

            var second = 0
            var fracSeconds = 0.0
            if i < end && buf[i] == 58 {
                i += 1
                guard let sec = readDigits(2), (0...60).contains(sec) else { return nil }
                second = min(59, sec)
                if i < end && buf[i] == 46 {
                    i += 1
                    var scale = 0.1
                    var sawDigit = false
                    while i < end && buf[i] >= 48 && buf[i] <= 57 {
                        sawDigit = true
                        fracSeconds += Double(buf[i] - 48) * scale
                        scale *= 0.1
                        i += 1
                    }
                    guard sawDigit else { return nil }
                }
            }

            var tzOffsetSeconds = 0
            if i < end {
                let tz = buf[i]
                if tz == 90 || tz == 122 { // 'Z' or 'z'
                    i += 1
                } else if tz == 43 || tz == 45 { // '+' or '-'
                    let sign = (tz == 43) ? 1 : -1
                    i += 1
                    guard let tzH = readDigits(2), (0...23).contains(tzH) else { return nil }
                    var tzM = 0
                    if i < end {
                        if buf[i] == 58 { i += 1 }
                        guard let m = readDigits(2), (0...59).contains(m) else { return nil }
                        tzM = m
                    }
                    tzOffsetSeconds = sign * (tzH * 3600 + tzM * 60)
                } else {
                    return nil
                }
            }
            guard i == end else { return nil }
            let total = Double(days) * secondsPerDay + Double(hour * 3600 + minute * 60 + second - tzOffsetSeconds) + fracSeconds
            return Date(timeIntervalSince1970: total)
        }
    }

    package static func formatISO8601UTC(_ date: Date) -> String {
        let totalSecs = Int64(floor(date.timeIntervalSince1970))
        let dayOffset = Int(totalSecs >= 0 ? (totalSecs / 86_400) : ((totalSecs - 86_399) / 86_400))
        let secInDay = Int(totalSecs - Int64(dayOffset) * 86_400)
        let (y, m, d) = SpreadsheetFormat.civilFromExcel1899Dec30Offset(dayOffset + 25_569)
        let hr = secInDay / 3600
        let mn = (secInDay % 3600) / 60
        let sc = secInDay % 60
        let yStr = SpreadsheetFormat.zeroPad(y, minDigits: 4)
        let mStr = SpreadsheetFormat.zeroPad(m, minDigits: 2)
        let dStr = SpreadsheetFormat.zeroPad(d, minDigits: 2)
        let hStr = SpreadsheetFormat.zeroPad(hr, minDigits: 2)
        let minStr = SpreadsheetFormat.zeroPad(mn, minDigits: 2)
        let sStr = SpreadsheetFormat.zeroPad(sc, minDigits: 2)
        return "\(yStr)-\(mStr)-\(dStr)T\(hStr):\(minStr):\(sStr)Z"
    }

    private static func daysInCivilMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return ((year % 4 == 0 && year % 100 != 0) || year % 400 == 0) ? 29 : 28
        default: return 30
        }
    }

    private static func monthIndexFromName(_ raw: String) -> Int? {
        let lower = raw.lowercased()
        for (idx, name) in SpreadsheetFormat.shortMonthNames.enumerated() where name.lowercased() == lower {
            return idx + 1
        }
        for (idx, name) in SpreadsheetFormat.fullMonthNames.enumerated() where name.lowercased() == lower {
            return idx + 1
        }
        return nil
    }

    public static func parseDateString(_ text: String, uses1904: Bool) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Separate optional trailing time (`YYYY-MM-DD HH:MM:SS` or `YYYY-MM-DDTHH:MM:SS`)
        let datePart: String
        var timeFraction = 0.0
        if let tSep = trimmed.firstIndex(where: { $0 == "T" || $0 == "t" }),
           trimmed.distance(from: trimmed.startIndex, to: tSep) >= 8 {
            datePart = String(trimmed[..<tSep])
            let timeStr = String(trimmed[trimmed.index(after: tSep)...])
            guard let tf = parsePureTimeTokens(timeStr) else { return nil }
            timeFraction = tf
        } else if let spaceIdx = trimmed.firstIndex(of: " "),
                  trimmed[trimmed.index(after: spaceIdx)...].contains(":") {
            datePart = String(trimmed[..<spaceIdx]).trimmingCharacters(in: .whitespaces)
            let timeStr = String(trimmed[trimmed.index(after: spaceIdx)...]).trimmingCharacters(in: .whitespaces)
            guard let tf = parsePureTimeTokens(timeStr) else { return nil }
            timeFraction = tf
        } else {
            datePart = trimmed
        }

        guard let (y, m, d) = parseDateOnlyTokens(datePart) else { return nil }
        if !uses1904 && y == 1900 && m == 2 && d == 29 {
            return 60.0 + timeFraction
        }
        guard (1...daysInCivilMonth(year: y, month: m)).contains(d) else { return nil }
        struct DummyErr: Error {}
        guard case .success(let baseSerial) = makeSerial(year: y, month: m, day: d, uses1904: uses1904, numError: DummyErr()) else {
            return nil
        }
        return baseSerial + timeFraction
    }

    private static func parseDateOnlyTokens(_ s: String) -> (Int, Int, Int)? {
        if s.contains("-") && !s.contains(",") {
            let parts = s.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { return nil }
            if let y = Int(parts[0]), parts[0].count == 4, let m = Int(parts[1]), let d = Int(parts[2]),
               (1...12).contains(m) {
                return (y, m, d)
            }
            if let d = Int(parts[0]), let m = monthIndexFromName(parts[1]), let y = Int(parts[2]) {
                let fullY = (y >= 0 && y < 100) ? (y < 30 ? 2000 + y : 1900 + y) : y
                return (fullY, m, d)
            }
            return nil
        }
        if s.contains("/") {
            let parts = s.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3,
                  let a = Int(parts[0]), let b = Int(parts[1]), let c = Int(parts[2]) else { return nil }
            if parts[0].count == 4 {
                guard (1...12).contains(b) else { return nil }
                return (a, b, c)
            }
            let fullY = (c >= 0 && c < 100) ? (c < 30 ? 2000 + c : 1900 + c) : c
            guard (1...12).contains(a) else { return nil }
            return (fullY, a, b)
        }
        if let commaIdx = s.firstIndex(of: ",") {
            let left = s[..<commaIdx].trimmingCharacters(in: .whitespaces)
            let right = s[s.index(after: commaIdx)...].trimmingCharacters(in: .whitespaces)
            let leftParts = left.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard leftParts.count == 2,
                  let m = monthIndexFromName(leftParts[0]),
                  let d = Int(leftParts[1]),
                  let y = Int(right) else { return nil }
            return (y, m, d)
        }
        return nil
    }

    public static func parseTimeString(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let spaceIdx = trimmed.firstIndex(of: " "),
           trimmed[trimmed.index(after: spaceIdx)...].contains(":") {
            let dateCandidate = String(trimmed[..<spaceIdx]).trimmingCharacters(in: .whitespaces)
            if parseDateOnlyTokens(dateCandidate) != nil {
                let timePart = String(trimmed[trimmed.index(after: spaceIdx)...]).trimmingCharacters(in: .whitespaces)
                return parsePureTimeTokens(timePart)
            }
        }
        return parsePureTimeTokens(trimmed)
    }

    private static func parsePureTimeTokens(_ raw: String) -> Double? {
        var body = raw.trimmingCharacters(in: .whitespaces)
        var ampm: Int? // 0 = AM, 1 = PM
        let upper = body.uppercased()
        if upper.hasSuffix("AM") {
            ampm = 0
            body = String(body.dropLast(2)).trimmingCharacters(in: .whitespaces)
        } else if upper.hasSuffix("PM") {
            ampm = 1
            body = String(body.dropLast(2)).trimmingCharacters(in: .whitespaces)
        }
        guard body.contains(":") else { return nil }
        let parts = body.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 || parts.count == 3,
              var hr = Int(parts[0]),
              let mn = Int(parts[1]),
              hr >= 0, mn >= 0, mn < 60 else { return nil }

        if let ampm {
            guard hr >= 1 && hr <= 12 else { return nil }
            if ampm == 0 {
                if hr == 12 { hr = 0 }
            } else if hr < 12 {
                hr += 12
            }
        } else {
            guard hr < 24 else { return nil }
        }

        var sec = 0.0
        if parts.count == 3 {
            guard let sVal = Double(parts[2]), sVal >= 0.0 && sVal < 60.0 else { return nil }
            sec = sVal
        }
        return (Double(hr * 3600 + mn * 60) + sec) / secondsPerDay
    }
}

// MARK: - SwiftXLSX Cell & Compatibility Helpers

extension Cell: SpreadsheetCellRepresentable {
    public var formatValue: SpreadsheetValue {
        switch value {
        case .blank: return .empty
        case .text(let s): return .text(s)
        case .number(let n): return .number(n)
        case .boolean(let b): return .boolean(b)
        case .date(let d): return .number(SpreadsheetFormat.serial(d, epoch1904: false))
        case .error(let e): return .error(e)
        }
    }

    public var numFmtId: Int? { nil }

    public var formatCode: String? {
        if let nf = style.numberFormat, !nf.isEmpty { return nf }
        if case .date = value { return SpreadsheetFormat.dateFormat }
        return nil
    }
}

extension SpreadsheetFormat {
    static let builtIn: [Int: String] = builtInFormats
    static let dateFormat = "yyyy-mm-dd hh:mm:ss"

    static func code(for id: Int) -> String? {
        builtInFormats[id]
    }

    static func isDate(_ code: String?) -> Bool {
        guard let code, !code.isEmpty else { return false }
        let parsed = ParsedFormat.parse(code)
        guard let first = parsed.sections.first else { return false }
        if case .dateTime = first.kind { return true }
        return false
    }

    /// Excel pretends that 1900 was a leap year. Serial 60 has no corresponding Gregorian Date; negative serials are invalid dates.
    public static func date(_ serial: Double, epoch1904: Bool) -> Date? {
        guard serial.isFinite, serial >= 0.0, serial < 4_000_000,
              epoch1904 || !(60..<61).contains(serial) else { return nil }
        let offset: Double = epoch1904 ? 24_107 : (serial < 60 ? 25_568 : 25_569)
        return Date(timeIntervalSince1970: (serial - offset) * 86_400)
    }

    public static func serial(_ date: Date, epoch1904: Bool) -> Double {
        let days = date.timeIntervalSince1970 / 86_400
        return days + (epoch1904 ? 24_107 : (days < -25_508 ? 25_568 : 25_569))
    }

    public static func display(_ cell: Cell, epoch1904: Bool = false) -> String {
        format(cell, epoch1904: epoch1904).text
    }

    public static func format(_ cell: Cell, epoch1904: Bool) -> FormattedDisplay {
        if case .blank = cell.value {
            if let f = cell.formula { return FormattedDisplay(text: "=" + f, colorHex: nil) }
            return FormattedDisplay(text: "", colorHex: nil)
        }
        let code: String
        if let nf = cell.style.numberFormat, !nf.isEmpty {
            code = nf
        } else if case .date = cell.value {
            code = dateFormat
        } else {
            code = "General"
        }
        let val: SpreadsheetValue
        switch cell.value {
        case .blank: val = .empty
        case .text(let s): val = .text(s)
        case .number(let n): val = .number(n)
        case .boolean(let b): val = .boolean(b)
        case .date(let d): val = .number(serial(d, epoch1904: epoch1904))
        case .error(let e): val = .error(e)
        }
        return formatValue(val, formatCode: code, epoch1904: epoch1904)
    }

    static func general(_ value: Double) -> String {
        canonicalNumberString(value)
    }
}
