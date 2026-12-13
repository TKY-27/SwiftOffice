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

    // MARK: Instance Cell Formatting API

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

    // MARK: Static Cell & TEXT() Formatting API

    public static func format<C: SpreadsheetCellRepresentable>(_ cell: C) -> FormattedDisplay {
        SpreadsheetFormat(epoch1904: cell.epoch1904).format(cell)
    }

    public static func display<C: SpreadsheetCellRepresentable>(_ cell: C) -> String {
        format(cell).text
    }

    /// Formats a typed spreadsheet value using an ECMA-376 custom format string.
    /// Directly callable from Excel's `TEXT(value, format_text)` evaluation or rendering pipelines.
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
            if parsed.sections.count == 1, parsed.sections[0].containsTextPlaceholder, parsed.sections[0].condition == nil {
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
    /// Complete built-in `numFmtId` mapping (`0...58`), including ECMA-376 standard IDs (`0...49`)
    /// and MS-OE376 Japanese (`0x0411`) / East Asian reserved IDs (`27...36`, `50...58`).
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

    public static func builtInFormatCode(for numFmtId: Int) -> String? {
        builtInFormats[numFmtId]
    }
}

// MARK: - Excel 56-Color Indexed Palette & Named Color Resolution

extension SpreadsheetFormat {
    /// Excel standard 56-color `ColorIndex` RGB palette (`1...56`, 0-indexed array).
    public static let excel56ColorPalette: [String] = [
        "#000000", // 1: Black
        "#FFFFFF", // 2: White
        "#FF0000", // 3: Red
        "#00FF00", // 4: Green
        "#0000FF", // 5: Blue
        "#FFFF00", // 6: Yellow
        "#FF00FF", // 7: Magenta
        "#00FFFF", // 8: Cyan
        "#800000", // 9
        "#008000", // 10
        "#000080", // 11
        "#808000", // 12
        "#800080", // 13
        "#008080", // 14
        "#C0C0C0", // 15
        "#808080", // 16
        "#9999FF", // 17
        "#993366", // 18
        "#FFFFCC", // 19
        "#CCFFFF", // 20
        "#660066", // 21
        "#FF8080", // 22
        "#0066CC", // 23
        "#CCCCFF", // 24
        "#000080", // 25
        "#FF00FF", // 26
        "#FFFF00", // 27
        "#00FFFF", // 28
        "#800080", // 29
        "#800000", // 30
        "#008080", // 31
        "#0000FF", // 32
        "#00CCFF", // 33
        "#CCFFFF", // 34
        "#CCFFCC", // 35
        "#FFFF99", // 36
        "#99CCFF", // 37
        "#FF99CC", // 38
        "#CC99FF", // 39
        "#FFCC99", // 40
        "#3366FF", // 41
        "#33CCCC", // 42
        "#99CC00", // 43
        "#FFCC00", // 44
        "#FF9900", // 45
        "#FF6600", // 46
        "#666699", // 47
        "#969696", // 48
        "#003366", // 49
        "#339966", // 50
        "#003300", // 51
        "#333300", // 52
        "#993300", // 53
        "#993366", // 54
        "#333399", // 55
        "#333333"  // 56
    ]

    private static let namedColorMap: [String: String] = [
        "black": "#000000", "黒": "#000000",
        "white": "#FFFFFF", "白": "#FFFFFF",
        "red": "#FF0000", "赤": "#FF0000",
        "green": "#00FF00", "緑": "#00FF00",
        "blue": "#0000FF", "青": "#0000FF",
        "yellow": "#FFFF00", "黄": "#FFFF00",
        "magenta": "#FF00FF", "紫": "#FF00FF",
        "cyan": "#00FFFF", "水": "#00FFFF"
    ]

    /// Resolves a bracketed color token name (without `[` and `]`, e.g. `"Red"`, `"Color1"`, `"Color 56"`, `"赤"`, `"色3"`)
    /// to an `#RRGGBB` hex string.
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
    case equal
    case notEqual
    case lessThan
    case lessOrEqual
    case greaterThan
    case greaterOrEqual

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

    /// True if every value matching `value <op> threshold` is strictly negative.
    func isExclusivelyNegative(threshold: Double) -> Bool {
        switch self {
        case .lessThan: return threshold <= 0.0
        case .lessOrEqual: return threshold < 0.0
        case .equal: return threshold < 0.0
        case .notEqual, .greaterThan, .greaterOrEqual: return false
        }
    }

    /// True if no negative value can ever match `value <op> threshold`.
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

    func matches(_ value: Double) -> Bool {
        op.evaluate(value, threshold)
    }

    var isExclusivelyNegative: Bool {
        op.isExclusivelyNegative(threshold: threshold)
    }

    var excludesAllNegatives: Bool {
        op.excludesAllNegatives(threshold: threshold)
    }

    static func parse(_ content: String) -> SectionCondition? {
        let s = content.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }

        let op: ComparisonOperator
        let rest: Substring
        if s.hasPrefix("<>") {
            op = .notEqual
            rest = s.dropFirst(2)
        } else if s.hasPrefix("<=") {
            op = .lessOrEqual
            rest = s.dropFirst(2)
        } else if s.hasPrefix(">=") {
            op = .greaterOrEqual
            rest = s.dropFirst(2)
        } else if s.hasPrefix("<") {
            op = .lessThan
            rest = s.dropFirst(1)
        } else if s.hasPrefix(">") {
            op = .greaterThan
            rest = s.dropFirst(1)
        } else if s.hasPrefix("=") {
            op = .equal
            rest = s.dropFirst(1)
        } else {
            return nil
        }

        let numStr = rest.trimmingCharacters(in: .whitespaces)
        guard let value = Double(numStr), !value.isNaN, !value.isInfinite else {
            return nil
        }
        return SectionCondition(op: op, threshold: value)
    }
}

private enum NumeralTransliteration: Sendable, Equatable {
    case dbNum1 // 漢数字 (〇一二三四五六七八九)
    case dbNum2 // 大字 (〇壱弐参四伍六七八九)
    case dbNum3 // 全角 (０１２３４５６７８９)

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
        let smallUnits = isDaiji ? ["", "拾", "百", "千"] : ["", "十", "百", "千"]
        let largeUnits = isDaiji ? ["", "萬", "億", "兆"] : ["", "万", "億", "兆"]

        var remaining = n
        var groupIndex = 0
        var groups: [String] = []
        while remaining > 0 && groupIndex < largeUnits.count {
            let chunk = Int(remaining % 10_000)
            remaining /= 10_000
            if chunk > 0 {
                var s = ""
                let d3 = chunk / 1000
                let d2 = (chunk / 100) % 10
                let d1 = (chunk / 10) % 10
                let d0 = chunk % 10
                for (d, uIdx) in [(d3, 3), (d2, 2), (d1, 1), (d0, 0)] where d > 0 {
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
    case padding(Character)     // _x -> 1 space
    case repeatFill(Character)  // *x -> empty in TEXT(), repeated to fillWidth if provided
    case textPlaceholder        // @
    case general                // General
    case elapsedHours(Int)      // [h], [hh], ...
    case elapsedMinutes(Int)    // [m], [mm], ...
    case elapsedSeconds(Int)    // [s], [ss], ...
    case unquoted(String)       // Raw unquoted characters to be classified by Date vs Number analyzer
}

private enum DateToken: Sendable, Equatable {
    case literal(String)
    case padding(Character)
    case repeatFill(Character)
    case year(Int)                          // y, yy, yyy, yyyy
    case month(Int)                         // m, mm, mmm, mmmm, mmmmm
    case day(Int)                           // d, dd, ddd, dddd
    case japaneseWeekday(Int)               // aaa (3), aaaa (4)
    case eraName(Int)                       // g (1), gg (2), ggg (3)
    case eraYear(Int)                       // e (1), ee (2)
    case hour(Int)                          // h (1), hh (2)
    case minute(Int)                        // m (1), mm (2) when disambiguated as minute
    case second(Int)                        // s (1), ss (2)
    case fractionalSecond(Int)              // .0, .00, .000 (digit count)
    case elapsedHours(Int)                  // [h], [hh]
    case elapsedMinutes(Int)                // [m], [mm]
    case elapsedSeconds(Int)                // [s], [ss]
    case amPm(amText: String, pmText: String) // AM/PM, am/pm, A/P, a/p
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
    case zero       // 0
    case hash       // #
    case question   // ?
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
        let rawSections = splitSections(formatCode)
        let limited = Array(rawSections.prefix(4))
        let parsedSections = limited.map { parseSection($0) }
        return ParsedFormat(sections: parsedSections)
    }

    /// Splits a format code on top-level `;` while respecting `"..."`, `\x`, `_x`, `*x`, and `[...]`.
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
                        current.append("\"")
                        i += 2
                        continue
                    }
                    inQuotes = false
                }
                i += 1
                continue
            }

            if inBrackets {
                current.append(ch)
                if ch == "]" {
                    inBrackets = false
                }
                i += 1
                continue
            }

            switch ch {
            case "\"":
                inQuotes = true
                current.append(ch)
                i += 1
            case "[":
                inBrackets = true
                current.append(ch)
                i += 1
            case "\\", "_", "*":
                current.append(ch)
                if i + 1 < chars.count {
                    current.append(chars[i + 1])
                    i += 2
                } else {
                    i += 1
                }
            case ";":
                result.append(current)
                current = ""
                i += 1
            default:
                current.append(ch)
                i += 1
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
                            lit.append("\"")
                            i += 2
                            continue
                        }
                        i += 1
                        break
                    }
                    lit.append(chars[i])
                    i += 1
                }
                if !lit.isEmpty {
                    rawTokens.append(.literal(lit))
                }
            } else if ch == "\\" {
                flushUnquoted()
                if i + 1 < chars.count {
                    rawTokens.append(.literal(String(chars[i + 1])))
                    i += 2
                } else {
                    i += 1
                }
            } else if ch == "_" {
                flushUnquoted()
                if i + 1 < chars.count {
                    rawTokens.append(.padding(chars[i + 1]))
                    i += 2
                } else {
                    i += 1
                }
            } else if ch == "*" {
                flushUnquoted()
                if i + 1 < chars.count {
                    rawTokens.append(.repeatFill(chars[i + 1]))
                    i += 2
                } else {
                    i += 1
                }
            } else if ch == "@" {
                flushUnquoted()
                rawTokens.append(.textPlaceholder)
                i += 1
            } else if ch == "[" {
                flushUnquoted()
                var end = i + 1
                while end < chars.count && chars[end] != "]" {
                    end += 1
                }
                if end < chars.count {
                    let content = String(chars[(i + 1)..<end])
                    classifyBracketContent(
                        content,
                        colorHex: &colorHex,
                        condition: &condition,
                        localeCodeHex: &localeCodeHex,
                        useGannen: &useGannen,
                        transliteration: &transliteration,
                        rawTokens: &rawTokens
                    )
                    i = end + 1
                } else {
                    unquotedBuffer.append(ch)
                    i += 1
                }
            } else {
                unquotedBuffer.append(ch)
                i += 1
            }
        }
        flushUnquoted()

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
        let target: [Character] = ["g", "e", "n", "e", "r", "a", "l"]
        var i = 0
        var runStart = 0

        while i <= chars.count - target.count {
            if Array(lower[i..<(i + target.count)]) == target {
                if runStart < i {
                    tokens.append(.unquoted(String(chars[runStart..<i])))
                }
                tokens.append(.general)
                i += target.count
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

        // 1. Elapsed time: [h], [hh], [m], [mm], [s], [ss]
        let lower = trimmed.lowercased()
        if lower.allSatisfy({ $0 == "h" }) {
            rawTokens.append(.elapsedHours(lower.count))
            return
        }
        if lower.allSatisfy({ $0 == "m" }) {
            rawTokens.append(.elapsedMinutes(lower.count))
            return
        }
        if lower.allSatisfy({ $0 == "s" }) {
            rawTokens.append(.elapsedSeconds(lower.count))
            return
        }

        // 2. Currency & Locale tag: [$¥-411], [$$-409], [$EUR], [$-411], [$-80411]
        if content.hasPrefix("$") {
            let afterDollar = content.dropFirst()
            if let dashIdx = afterDollar.firstIndex(of: "-") {
                let currencySymbol = String(afterDollar[..<dashIdx])
                let localePart = String(afterDollar[afterDollar.index(after: dashIdx)...]).trimmingCharacters(in: .whitespaces)
                if !currencySymbol.isEmpty {
                    rawTokens.append(.literal(currencySymbol))
                }
                if !localePart.isEmpty {
                    localeCodeHex = localePart
                    if let lcid = UInt64(localePart, radix: 16), (lcid & 0x0008_0000) != 0 {
                        useGannen = true
                    }
                }
            } else {
                let currencySymbol = String(afterDollar)
                if !currencySymbol.isEmpty {
                    rawTokens.append(.literal(currencySymbol))
                }
            }
            return
        }

        // 3. East Asian DBNum numeral modifiers
        if lower == "dbnum1" {
            transliteration = .dbNum1
            return
        }
        if lower == "dbnum2" {
            transliteration = .dbNum2
            return
        }
        if lower == "dbnum3" {
            transliteration = .dbNum3
            return
        }

        // 4. Named or indexed color: [Red], [Color1]..[Color56], [赤], [色1]..[色56]
        if let resolvedColor = SpreadsheetFormat.colorHex(forToken: trimmed) {
            colorHex = resolvedColor
            return
        }

        // 5. Conditional expression: [>100], [<=0], [<>0], [=0]
        if condition == nil, let parsedCond = SectionCondition.parse(trimmed) {
            condition = parsedCond
            return
        }
    }

    // MARK: Section Classification (Date/Time vs Scientific vs Fraction vs Decimal vs General)

    private static func classifySectionKind(_ rawTokens: [RawToken]) -> SectionKind {
        var hasGeneral = false
        var hasElapsedTime = false
        for token in rawTokens {
            switch token {
            case .general:
                hasGeneral = true
            case .elapsedHours, .elapsedMinutes, .elapsedSeconds:
                hasElapsedTime = true
            default:
                break
            }
        }
        if hasGeneral {
            return .general
        }

        if hasElapsedTime || containsDateTimeTokens(rawTokens) {
            return buildDateTimeSectionKind(rawTokens)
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

    private static func containsDateTimeTokens(_ rawTokens: [RawToken]) -> Bool {
        var seenDigitPlaceholder = false
        for token in rawTokens {
            switch token {
            case .elapsedHours, .elapsedMinutes, .elapsedSeconds:
                return true
            case .unquoted(let str):
                let chars = Array(str)
                var i = 0
                while i < chars.count {
                    let ch = chars[i]
                    let lower = ch.lowercased()

                    if ch == "0" || ch == "#" || ch == "?" {
                        seenDigitPlaceholder = true
                        i += 1
                        continue
                    }

                    // Scientific E+ / E- with preceding and succeeding placeholders is NOT Japanese era `e`
                    if (ch == "E" || ch == "e") && seenDigitPlaceholder {
                        if i + 1 < chars.count && (chars[i + 1] == "+" || chars[i + 1] == "-") {
                            i += 2
                            continue
                        }
                    }

                    if lower == "a" {
                        if matchesAmPm(chars, at: i) != nil {
                            return true
                        }
                        var run = 1
                        while i + run < chars.count && chars[i + run].lowercased() == "a" {
                            run += 1
                        }
                        if run >= 3 {
                            return true
                        }
                        i += run
                        continue
                    }

                    if lower == "y" || lower == "m" || lower == "d" || lower == "h" || lower == "s" || lower == "g" || lower == "e" {
                        return true
                    }
                    i += 1
                }
            default:
                break
            }
        }
        return false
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

    private static func buildDateTimeSectionKind(_ rawTokens: [RawToken]) -> SectionKind {
        var tokens: [DateToken] = []
        var is12Hour = false
        var maxFracSecondDigits = 0

        func canPrecedeSubseconds(_ last: DateToken?) -> Bool {
            guard let last else { return false }
            switch last {
            case .second, .elapsedSeconds: return true
            default: return false
            }
        }

        for raw in rawTokens {
            switch raw {
            case .literal(let s):
                tokens.append(.literal(s))
            case .padding(let c):
                tokens.append(.padding(c))
            case .repeatFill(let c):
                tokens.append(.repeatFill(c))
            case .textPlaceholder:
                break
            case .general:
                tokens.append(.literal("General"))
            case .elapsedHours(let n):
                tokens.append(.elapsedHours(n))
            case .elapsedMinutes(let n):
                tokens.append(.elapsedMinutes(n))
            case .elapsedSeconds(let n):
                tokens.append(.elapsedSeconds(n))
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

                    if ch == "." && literalBuf.isEmpty && canPrecedeSubseconds(tokens.last) {
                        var zeroCount = 0
                        while i + 1 + zeroCount < chars.count && chars[i + 1 + zeroCount] == "0" {
                            zeroCount += 1
                        }
                        if zeroCount > 0 {
                            let clamped = min(zeroCount, 9)
                            tokens.append(.fractionalSecond(clamped))
                            if clamped > maxFracSecondDigits {
                                maxFracSecondDigits = clamped
                            }
                            i += 1 + zeroCount
                            continue
                        }
                    }

                    if lower == "a" {
                        if let ampm = matchesAmPm(chars, at: i) {
                            flushLit()
                            is12Hour = true
                            tokens.append(.amPm(amText: ampm.am, pmText: ampm.pm))
                            i += ampm.length
                            continue
                        }
                        var run = 1
                        while i + run < chars.count && chars[i + run].lowercased() == "a" {
                            run += 1
                        }
                        if run >= 3 {
                            flushLit()
                            tokens.append(.japaneseWeekday(min(run, 4)))
                        } else {
                            literalBuf.append(String(chars[i..<(i + run)]))
                        }
                        i += run
                        continue
                    }

                    if lower == "y" || lower == "m" || lower == "d" || lower == "h" || lower == "s" || lower == "g" || lower == "e" {
                        flushLit()
                        var run = 1
                        while i + run < chars.count && chars[i + run].lowercased() == lower {
                            run += 1
                        }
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

        // Disambiguate `m` and `mm` (Month vs Minute):
        // Minute when the immediately preceding date/time field token is `h`/`hh`/`[h]`
        // OR the immediately following date/time field token is `s`/`ss`/`[s]`.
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
                    prevField = tokens[j]
                    break
                }
            }

            var nextField: DateToken?
            if idx + 1 < tokens.count {
                for j in (idx + 1)..<tokens.count where isDateTimeField(tokens[j]) {
                    nextField = tokens[j]
                    break
                }
            }

            let precededByHour: Bool = {
                guard let prevField else { return false }
                switch prevField {
                case .hour, .elapsedHours: return true
                default: return false
                }
            }()

            let followedBySecond: Bool = {
                guard let nextField else { return false }
                switch nextField {
                case .second, .elapsedSeconds: return true
                default: return false
                }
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
            case .literal(let s):
                items.append(.affix(.literal(s)))
            case .padding(let c):
                items.append(.affix(.padding(c)))
            case .repeatFill(let c):
                items.append(.affix(.repeatFill(c)))
            case .textPlaceholder:
                items.append(.affix(.textPlaceholder))
            case .general:
                items.append(.affix(.literal("General")))
            case .elapsedHours, .elapsedMinutes, .elapsedSeconds:
                break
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
                            items.append(.placeholder(.zero))
                            seenPlaceholderBeforeExp = true
                        }
                        i += 1
                    case "#":
                        items.append(.placeholder(.hash))
                        seenPlaceholderBeforeExp = true
                        i += 1
                    case "?":
                        items.append(.placeholder(.question))
                        seenPlaceholderBeforeExp = true
                        i += 1
                    case "1"..."9":
                        if allowFixedDigitsAfterSlash && seenSlash {
                            items.append(.digitLiteral(ch))
                        } else {
                            items.append(.affix(.literal(String(ch))))
                        }
                        i += 1
                    case ".":
                        items.append(.dot)
                        i += 1
                    case ",":
                        items.append(.comma)
                        i += 1
                    case "%":
                        items.append(.percent)
                        i += 1
                    case "/":
                        items.append(.slash)
                        seenSlash = true
                        i += 1
                    case "E", "e":
                        if seenPlaceholderBeforeExp && i + 1 < chars.count && (chars[i + 1] == "+" || chars[i + 1] == "-") {
                            let hasExpPlaceholder = chars[(i + 2)...].contains(where: { $0 == "0" || $0 == "#" || $0 == "?" })
                            if hasExpPlaceholder {
                                items.append(.exponent(char: ch, alwaysPlus: chars[i + 1] == "+"))
                                i += 2
                                continue
                            }
                        }
                        items.append(.affix(.literal(String(ch))))
                        i += 1
                    default:
                        items.append(.affix(.literal(String(ch))))
                        i += 1
                    }
                }
            }
        }
        return items
    }

    private static func hasExplicitLeadingMinus(_ prefix: [AffixPiece]) -> Bool {
        for piece in prefix {
            if case .literal(let s) = piece, s.contains("-") {
                return true
            }
        }
        return false
    }

    // MARK: Scientific Spec Builder

    private static func tryBuildScientificSpec(_ rawTokens: [RawToken]) -> ScientificSpec? {
        let items = flattenNumericItems(rawTokens, allowFixedDigitsAfterSlash: false)
        guard let expIdx = items.firstIndex(where: {
            if case .exponent = $0 { return true }
            return false
        }) else {
            return nil
        }

        guard case .exponent(let expChar, let alwaysPlus) = items[expIdx] else { return nil }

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
                if seenDot {
                    fracPlaceholders.append(p)
                } else {
                    intPlaceholders.append(p)
                }
            case .dot:
                if !seenDot {
                    seenDot = true
                }
            case .comma:
                if seenMantissaPlaceholder && !seenDot {
                    let hasLaterIntPlaceholder = beforeExp[(idx + 1)...].contains {
                        if case .dot = $0 { return false }
                        if case .placeholder = $0 { return true }
                        return false
                    }
                    if hasLaterIntPlaceholder {
                        useGrouping = true
                    }
                } else if !seenMantissaPlaceholder && !seenDot {
                    prefix.append(.literal(","))
                }
            case .percent:
                percentCount += 1
                if !seenMantissaPlaceholder && !seenDot {
                    prefix.append(.percent)
                }
            case .slash:
                if !seenMantissaPlaceholder && !seenDot {
                    prefix.append(.literal("/"))
                }
            case .affix(let piece):
                if !seenMantissaPlaceholder && !seenDot {
                    prefix.append(piece)
                }
            case .digitLiteral(let d):
                if !seenMantissaPlaceholder && !seenDot {
                    prefix.append(.literal(String(d)))
                }
            case .exponent:
                break
            }
        }

        var expPlaceholders: [PlaceholderKind] = []
        var suffix: [AffixPiece] = []
        var finishedExpPlaceholders = false
        for item in afterExp {
            switch item {
            case .placeholder(let p) where !finishedExpPlaceholders:
                expPlaceholders.append(p)
            case .placeholder:
                break
            case .percent:
                finishedExpPlaceholders = !expPlaceholders.isEmpty
                percentCount += 1
                suffix.append(.percent)
            case .dot:
                finishedExpPlaceholders = !expPlaceholders.isEmpty
                suffix.append(.literal("."))
            case .comma:
                finishedExpPlaceholders = !expPlaceholders.isEmpty
                suffix.append(.literal(","))
            case .slash:
                finishedExpPlaceholders = !expPlaceholders.isEmpty
                suffix.append(.literal("/"))
            case .affix(let piece):
                if !expPlaceholders.isEmpty {
                    finishedExpPlaceholders = true
                }
                suffix.append(piece)
            case .digitLiteral(let d):
                finishedExpPlaceholders = !expPlaceholders.isEmpty
                suffix.append(.literal(String(d)))
            case .exponent:
                break
            }
        }

        guard !intPlaceholders.isEmpty || !fracPlaceholders.isEmpty, !expPlaceholders.isEmpty else {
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
        guard let slashIdx = items.firstIndex(of: .slash) else { return nil }
        if items.contains(.dot) { return nil }

        let beforeSlash = Array(items[..<slashIdx])
        let afterSlash = Array(items[(slashIdx + 1)...])

        let prePlaceholderIndices = beforeSlash.indices.filter {
            if case .placeholder = beforeSlash[$0] { return true }
            return false
        }
        guard let firstPreIdx = prePlaceholderIndices.first, let lastPreIdx = prePlaceholderIndices.last else {
            return nil
        }

        var postSlashAffix: [AffixPiece] = []
        var denomPlaceholders: [PlaceholderKind] = []
        var fixedDigits = String()
        var suffix: [AffixPiece] = []
        var percentCount = 0

        enum DenomState: Sendable { case beforeDenom, inPlaceholders, inFixedDigits, inSuffix }
        var state: DenomState = .beforeDenom

        func itemToAffix(_ item: FlatNumItem) -> AffixPiece? {
            switch item {
            case .affix(let p): return p
            case .percent:
                percentCount += 1
                return .percent
            case .comma: return .literal(",")
            case .slash: return .literal("/")
            case .dot: return .literal(".")
            case .digitLiteral(let c): return .literal(String(c))
            case .placeholder, .exponent: return nil
            }
        }

        for item in afterSlash {
            switch state {
            case .beforeDenom:
                switch item {
                case .placeholder(let p):
                    denomPlaceholders.append(p)
                    state = .inPlaceholders
                case .digitLiteral(let d):
                    fixedDigits.append(d)
                    state = .inFixedDigits
                default:
                    if let aff = itemToAffix(item) {
                        postSlashAffix.append(aff)
                    }
                }
            case .inPlaceholders:
                if case .placeholder(let p) = item {
                    denomPlaceholders.append(p)
                } else {
                    state = .inSuffix
                    if let aff = itemToAffix(item) {
                        suffix.append(aff)
                    }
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
                    if let aff = itemToAffix(item) {
                        suffix.append(aff)
                    }
                }
            case .inSuffix:
                if let aff = itemToAffix(item) {
                    suffix.append(aff)
                }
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
        for idx in 0..<firstPreIdx {
            if let aff = itemToAffix(beforeSlash[idx]) {
                prefix.append(aff)
            }
        }

        var preSlashAffix: [AffixPiece] = []
        if lastPreIdx + 1 < beforeSlash.count {
            for idx in (lastPreIdx + 1)..<beforeSlash.count {
                if let aff = itemToAffix(beforeSlash[idx]) {
                    preSlashAffix.append(aff)
                }
            }
        }

        var numStart = lastPreIdx
        while numStart > firstPreIdx {
            if case .placeholder = beforeSlash[numStart - 1] {
                numStart -= 1
            } else {
                break
            }
        }

        var numeratorPlaceholders: [PlaceholderKind] = []
        for idx in numStart...lastPreIdx {
            if case .placeholder(let p) = beforeSlash[idx] {
                numeratorPlaceholders.append(p)
            }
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
                    case .placeholder(let p):
                        intPlaceholders.append(p)
                    case .comma:
                        useGrouping = true
                    default:
                        break
                    }
                }
                if lastIntIdx + 1 < numStart {
                    for idx in (lastIntIdx + 1)..<numStart {
                        if let aff = itemToAffix(beforeSlash[idx]) {
                            separator.append(aff)
                        }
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
        let hasAnyPlaceholder = items.contains {
            if case .placeholder = $0 { return true }
            return false
        }
        guard hasAnyPlaceholder else { return nil }

        let dotIndex = items.firstIndex(of: .dot)
        let intSlice = dotIndex.map { Array(items[..<$0]) } ?? items
        let fracSlice = dotIndex.map { Array(items[($0 + 1)...]) } ?? []

        var prefix: [AffixPiece] = []
        var intPlaceholders: [PlaceholderKind] = []
        var intInterleaved: [[AffixPiece]] = []
        var useGrouping = false
        var thousandScaleCount = 0
        var percentCount = 0

        let intPlaceholderPositions = intSlice.indices.filter {
            if case .placeholder = intSlice[$0] { return true }
            return false
        }
        let firstIntPos = intPlaceholderPositions.first
        let lastIntPos = intPlaceholderPositions.last

        var idx = 0
        while idx < intSlice.count {
            let item = intSlice[idx]
            if let first = firstIntPos, let last = lastIntPos {
                if idx < first {
                    switch item {
                    case .affix(let p): prefix.append(p)
                    case .percent:
                        percentCount += 1
                        prefix.append(.percent)
                    case .comma: prefix.append(.literal(","))
                    case .slash: prefix.append(.literal("/"))
                    default: break
                    }
                    idx += 1
                    continue
                }
                if idx <= last {
                    switch item {
                    case .placeholder(let p):
                        intPlaceholders.append(p)
                        intInterleaved.append([])
                    case .comma:
                        useGrouping = true
                    case .percent:
                        percentCount += 1
                        intInterleaved[intInterleaved.count - 1].append(.percent)
                    case .slash:
                        intInterleaved[intInterleaved.count - 1].append(.literal("/"))
                    case .affix(let piece):
                        intInterleaved[intInterleaved.count - 1].append(piece)
                    default:
                        break
                    }
                    idx += 1
                    continue
                }
                if idx == last + 1 && item == .comma {
                    while idx < intSlice.count && intSlice[idx] == .comma {
                        thousandScaleCount += 1
                        idx += 1
                    }
                    continue
                }
                switch item {
                case .affix(let p):
                    intInterleaved[intInterleaved.count - 1].append(p)
                case .percent:
                    percentCount += 1
                    intInterleaved[intInterleaved.count - 1].append(.percent)
                case .comma:
                    intInterleaved[intInterleaved.count - 1].append(.literal(","))
                case .slash:
                    intInterleaved[intInterleaved.count - 1].append(.literal("/"))
                default:
                    break
                }
                idx += 1
            } else {
                switch item {
                case .affix(let p): prefix.append(p)
                case .percent:
                    percentCount += 1
                    prefix.append(.percent)
                case .comma: prefix.append(.literal(","))
                case .slash: prefix.append(.literal("/"))
                default: break
                }
                idx += 1
            }
        }

        var affixAfterDot: [AffixPiece] = []
        var fracPlaceholders: [PlaceholderKind] = []
        var fracInterleaved: [[AffixPiece]] = []
        var suffix: [AffixPiece] = []

        if dotIndex != nil {
            let fracPositions = fracSlice.indices.filter {
                if case .placeholder = fracSlice[$0] { return true }
                return false
            }
            if let firstFrac = fracPositions.first, let lastFrac = fracPositions.last {
                var fIdx = 0
                while fIdx < fracSlice.count {
                    let item = fracSlice[fIdx]
                    if fIdx < firstFrac {
                        switch item {
                        case .affix(let p): affixAfterDot.append(p)
                        case .percent:
                            percentCount += 1
                            affixAfterDot.append(.percent)
                        case .comma: affixAfterDot.append(.literal(","))
                        case .slash: affixAfterDot.append(.literal("/"))
                        case .dot: affixAfterDot.append(.literal("."))
                        default: break
                        }
                        fIdx += 1
                        continue
                    }
                    if fIdx <= lastFrac {
                        switch item {
                        case .placeholder(let p):
                            fracPlaceholders.append(p)
                            fracInterleaved.append([])
                        case .affix(let piece):
                            fracInterleaved[fracInterleaved.count - 1].append(piece)
                        case .percent:
                            percentCount += 1
                            fracInterleaved[fracInterleaved.count - 1].append(.percent)
                        case .comma:
                            fracInterleaved[fracInterleaved.count - 1].append(.literal(","))
                        case .slash:
                            fracInterleaved[fracInterleaved.count - 1].append(.literal("/"))
                        case .dot:
                            fracInterleaved[fracInterleaved.count - 1].append(.literal("."))
                        default:
                            break
                        }
                        fIdx += 1
                        continue
                    }
                    if fIdx == lastFrac + 1 && item == .comma {
                        while fIdx < fracSlice.count && fracSlice[fIdx] == .comma {
                            thousandScaleCount += 1
                            fIdx += 1
                        }
                        continue
                    }
                    switch item {
                    case .affix(let p): suffix.append(p)
                    case .percent:
                        percentCount += 1
                        suffix.append(.percent)
                    case .comma: suffix.append(.literal(","))
                    case .slash: suffix.append(.literal("/"))
                    case .dot: suffix.append(.literal("."))
                    default: break
                    }
                    fIdx += 1
                }
            } else {
                var fIdx = 0
                if fIdx < fracSlice.count && fracSlice[fIdx] == .comma {
                    while fIdx < fracSlice.count && fracSlice[fIdx] == .comma {
                        thousandScaleCount += 1
                        fIdx += 1
                    }
                }
                while fIdx < fracSlice.count {
                    switch fracSlice[fIdx] {
                    case .affix(let p): suffix.append(p)
                    case .percent:
                        percentCount += 1
                        suffix.append(.percent)
                    case .comma: suffix.append(.literal(","))
                    case .slash: suffix.append(.literal("/"))
                    case .dot: suffix.append(.literal("."))
                    default: break
                    }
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
                    if cond.matches(value) {
                        matchedIndex = idx
                        break
                    }
                    if !cond.excludesAllNegatives {
                        allPriorExcludedNegatives = false
                    }
                } else {
                    matchedIndex = idx
                    break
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
                let isDedicatedNegativeBranch: Bool
                if let cond = selectedSection.condition {
                    isDedicatedNegativeBranch = cond.isExclusivelyNegative
                } else {
                    isDedicatedNegativeBranch = (chosenIdx >= 1 && allPriorExcludedNegatives)
                }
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
                if value >= 0 {
                    selectedSection = sections[0]
                    effectiveMagnitude = value
                    prependMinus = false
                } else {
                    selectedSection = sections[1]
                    effectiveMagnitude = abs(value)
                    prependMinus = false
                }
            default:
                if value > 0 {
                    selectedSection = sections[0]
                    effectiveMagnitude = value
                    prependMinus = false
                } else if value < 0 {
                    selectedSection = sections[1]
                    effectiveMagnitude = abs(value)
                    prependMinus = false
                } else {
                    selectedSection = sections[2]
                    effectiveMagnitude = 0.0
                    prependMinus = false
                }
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
            return renderGeneralSection(
                selectedSection,
                renderedValue: generalStr,
                prependMinus: prependMinus,
                fillWidth: fillWidth
            )

        case .decimal(let spec):
            let text = renderDecimal(
                absValue: effectiveMagnitude,
                spec: spec,
                prependMinus: prependMinus,
                transliteration: selectedSection.transliteration,
                fillWidth: fillWidth
            )
            return FormattedDisplay(text: text, colorHex: selectedSection.colorHex)

        case .scientific(let spec):
            let text = renderScientific(
                absValue: effectiveMagnitude,
                spec: spec,
                prependMinus: prependMinus,
                transliteration: selectedSection.transliteration,
                fillWidth: fillWidth
            )
            return FormattedDisplay(text: text, colorHex: selectedSection.colorHex)

        case .fraction(let spec):
            let text = renderFraction(
                absValue: effectiveMagnitude,
                spec: spec,
                prependMinus: prependMinus,
                transliteration: selectedSection.transliteration,
                fillWidth: fillWidth
            )
            return FormattedDisplay(text: text, colorHex: selectedSection.colorHex)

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
            for tok in section.rawTokens {
                switch tok {
                case .literal(let s) where s.contains("-"): return true
                case .unquoted(let s) where s.contains("-"): return true
                default: break
                }
            }
            return false
        }
    }

    // MARK: Text, Literal & General Section Renderers

    private static func renderTextSection(_ section: FormatSection, text: String, fillWidth: Int?) -> FormattedDisplay {
        var out = FillCollector()
        for tok in section.rawTokens {
            switch tok {
            case .literal(let s), .unquoted(let s):
                out.append(s)
            case .padding:
                out.append(" ")
            case .repeatFill(let ch):
                out.setFill(ch)
            case .textPlaceholder, .general:
                out.append(text)
            case .elapsedHours(let n):
                out.append("[" + String(repeating: "h", count: n) + "]")
            case .elapsedMinutes(let n):
                out.append("[" + String(repeating: "m", count: n) + "]")
            case .elapsedSeconds(let n):
                out.append("[" + String(repeating: "s", count: n) + "]")
            }
        }
        let assembled = out.build(fillWidth: fillWidth)
        let final = section.transliteration?.apply(to: assembled) ?? assembled
        return FormattedDisplay(text: final, colorHex: section.colorHex)
    }

    private static func renderLiteralOnlySection(_ section: FormatSection, prependMinus: Bool, fillWidth: Int?) -> FormattedDisplay {
        var out = FillCollector()
        for tok in section.rawTokens {
            switch tok {
            case .literal(let s), .unquoted(let s):
                out.append(s)
            case .padding:
                out.append(" ")
            case .repeatFill(let ch):
                out.setFill(ch)
            default:
                break
            }
        }
        var assembled = out.build(fillWidth: fillWidth)
        if prependMinus && !assembled.isEmpty {
            assembled = "-" + assembled
        }
        let final = section.transliteration?.apply(to: assembled) ?? assembled
        return FormattedDisplay(text: final, colorHex: section.colorHex)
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
            case .literal(let s), .unquoted(let s):
                out.append(s)
            case .padding:
                out.append(" ")
            case .repeatFill(let ch):
                out.setFill(ch)
            case .general, .textPlaceholder:
                let val = (prependMinus && !insertedMinus ? "-" : "") + renderedValue
                insertedMinus = true
                out.append(val)
            default:
                break
            }
        }

        let assembled = out.build(fillWidth: fillWidth)
        let final = section.transliteration?.apply(to: assembled) ?? assembled
        return FormattedDisplay(text: final, colorHex: section.colorHex)
    }
}

// MARK: - Exact 15-Significant-Digit Decimal Engine & General Number Formatter

/// Base-10 floating-point representation matching Excel's 15-significant-digit precision model.
/// Avoids binary64 `Double * pow(10, k)` overflow and midpoint rounding drift (e.g. `1.005 -> 1.01`).
private struct DecimalDigits: Sendable, Equatable {
    var digits: [Int]
    var exponent: Int

    var isZero: Bool { digits.count == 1 && digits[0] == 0 }

    init(_ absValue: Double) {
        if absValue == 0.0 || absValue.isNaN || absValue.isInfinite {
            self.digits = [0]
            self.exponent = 0
            return
        }
        let formatted = String(format: "%.14e", abs(absValue))
        let lower = formatted.lowercased()
        let parts = lower.split(separator: "e", maxSplits: 1)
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
            self.digits = [0]
            self.exponent = 0
        } else {
            self.digits = parsedDigits
            self.exponent = exp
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
            digits.removeFirst()
            exponent -= 1
        }
        while digits.count > 1 && digits.last == 0 {
            digits.removeLast()
        }
        if digits.isEmpty || (digits.count == 1 && digits[0] == 0) {
            digits = [0]
            exponent = 0
        }
    }

    func roundedToSignificantDigits(_ significantDigits: Int) -> DecimalDigits {
        guard !isZero, significantDigits >= 1 else { return self }
        if digits.count <= significantDigits {
            return self
        }
        var kept = Array(digits.prefix(significantDigits))
        let nextDigit = digits[significantDigits]
        var exp = exponent
        if nextDigit >= 5 {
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

    func roundedFixed(decimalPlaces: Int) -> (integerDigits: String, fractionalDigits: [Int]) {
        let places = max(0, decimalPlaces)
        if isZero {
            return ("", Array(repeating: 0, count: places))
        }

        let keptCount = exponent + places + 1
        if keptCount <= 0 {
            var frac = Array(repeating: 0, count: places)
            if keptCount == 0 && digits[0] >= 5 {
                if places == 0 {
                    return ("1", [])
                } else {
                    frac[places - 1] = 1
                }
            }
            return ("", frac)
        }

        let rounded: DecimalDigits
        if keptCount < digits.count {
            rounded = roundedToSignificantDigits(keptCount)
        } else {
            rounded = self
        }

        if rounded.isZero {
            return ("", Array(repeating: 0, count: places))
        }

        func digit(atPower power: Int) -> Int {
            let idx = rounded.exponent - power
            if idx >= 0 && idx < rounded.digits.count {
                return rounded.digits[idx]
            }
            return 0
        }

        var intStr = String()
        if rounded.exponent >= 0 {
            intStr.reserveCapacity(rounded.exponent + 1)
            for p in stride(from: rounded.exponent, through: 0, by: -1) {
                intStr.append(Character(UnicodeScalar(48 + digit(atPower: p))!))
            }
        }

        var frac: [Int] = []
        frac.reserveCapacity(places)
        if places > 0 {
            for p in 1...places {
                frac.append(digit(atPower: -p))
            }
        }
        return (intStr, frac)
    }
}

extension SpreadsheetFormat {
    /// Formats a number according to Excel's `General` rules (11-character unsigned display budget,
    /// automatic scientific switching, 2-digit minimum exponent, and trailing zero stripping).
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
                if rounded.exponent >= 11 {
                    return sign + formatGeneralScientific(rounded)
                }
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
                if trimmedFrac.isEmpty {
                    return sign + baseInt
                }
                return sign + baseInt + "." + trimmedFrac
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
            if trimmedFrac.isEmpty {
                return "0"
            }
            return sign + "0." + trimmedFrac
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
        let restDigits = Array(rounded.digits.dropFirst())
        let trimmedFrac = trimTrailingZeroDigits(restDigits)
        let expSign = rounded.exponent >= 0 ? "+" : "-"
        let absExpStr = zeroPad(abs(rounded.exponent), minDigits: 2)

        if trimmedFrac.isEmpty {
            return "\(lead)E\(expSign)\(absExpStr)"
        }
        return "\(lead).\(trimmedFrac)E\(expSign)\(absExpStr)"
    }

    private static func trimTrailingZeroDigits(_ digits: [Int]) -> String {
        var lastNonZero = digits.count - 1
        while lastNonZero >= 0 && digits[lastNonZero] == 0 {
            lastNonZero -= 1
        }
        guard lastNonZero >= 0 else { return "" }
        var out = String()
        out.reserveCapacity(lastNonZero + 1)
        for idx in 0...lastNonZero {
            out.append(Character(UnicodeScalar(48 + digits[idx])!))
        }
        return out
    }

    fileprivate static func zeroPad(_ value: Int, minDigits: Int) -> String {
        let raw = String(abs(value))
        if raw.count >= minDigits { return raw }
        return String(repeating: "0", count: minDigits - raw.count) + raw
    }

    fileprivate static func zeroPad64(_ value: Int64, minDigits: Int) -> String {
        let raw = String(abs(value))
        if raw.count >= minDigits { return raw }
        return String(repeating: "0", count: minDigits - raw.count) + raw
    }
}

// MARK: - Decimal, Scientific & Fraction Renderers

extension SpreadsheetFormat {
    private struct FillCollector: Sendable {
        var before = String()
        var after = String()
        var fillChar: Character?

        mutating func append(_ text: String) {
            if fillChar == nil {
                before.append(text)
            } else {
                after.append(text)
            }
        }

        mutating func setFill(_ ch: Character) {
            if fillChar == nil {
                fillChar = ch
            }
        }

        mutating func appendAffixes(_ pieces: [AffixPiece], textReplacement: String = "") {
            for piece in pieces {
                switch piece {
                case .literal(let s):
                    append(s)
                case .padding:
                    append(" ")
                case .repeatFill(let ch):
                    setFill(ch)
                case .percent:
                    append("%")
                case .textPlaceholder:
                    append(textReplacement)
                }
            }
        }

        func build(fillWidth: Int?) -> String {
            guard let fillChar, let width = fillWidth else {
                return before + after
            }
            let repeatCount = max(0, width - before.count - after.count)
            if repeatCount == 0 { return before + after }
            return before + String(repeating: fillChar, count: repeatCount) + after
        }
    }

    // MARK: Standard Decimal Renderer

    private static func renderDecimal(
        absValue: Double,
        spec: DecimalSpec,
        prependMinus: Bool,
        transliteration: NumeralTransliteration?,
        fillWidth: Int?
    ) -> String {
        var dec = DecimalDigits(absValue)
        if spec.percentCount > 0 {
            dec.shiftExponent(by: 2 * spec.percentCount)
        }
        if spec.thousandScaleCount > 0 {
            dec.shiftExponent(by: -3 * spec.thousandScaleCount)
        }

        let fracCount = spec.fractionalPlaceholders.count
        let (intDigitsStr, fracDigits) = dec.roundedFixed(decimalPlaces: fracCount)

        var out = FillCollector()
        if prependMinus {
            out.append("-")
        }
        out.appendAffixes(spec.prefix)

        renderIntegerPlaceholders(
            digitsString: intDigitsStr,
            placeholders: spec.integerPlaceholders,
            interleavedAfter: spec.integerInterleavedAfter,
            useGrouping: spec.useGrouping,
            into: &out
        )

        if spec.hasDecimalPoint {
            out.append(".")
            out.appendAffixes(spec.affixImmediatelyAfterDot)
            renderFractionalPlaceholders(
                fracDigits: fracDigits,
                placeholders: spec.fractionalPlaceholders,
                interleavedAfter: spec.fractionalInterleavedAfter,
                into: &out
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
            if !digitsString.isEmpty {
                out.append(useGrouping ? groupDigits3(digitsString) : digitsString)
            }
            return
        }

        let digitChars = Array(digitsString)
        let pCount = placeholders.count

        let firstForcedZeroIdx = placeholders.firstIndex(of: .zero)
        let forcedZeroDigitsCount = firstForcedZeroIdx.map { pCount - $0 } ?? 0
        let totalActiveDigits = max(digitChars.count, forcedZeroDigitsCount)

        func formatDigitWithGrouping(_ ch: Character, remainingDigitsToRight: Int) -> String {
            if useGrouping && remainingDigitsToRight > 0 && remainingDigitsToRight % 3 == 0 {
                return String(ch) + ","
            }
            return String(ch)
        }

        if digitChars.count > pCount {
            let overflowCount = digitChars.count - pCount
            for idx in 0..<pCount {
                if idx == 0 {
                    for dIdx in 0...overflowCount {
                        let rem = digitChars.count - 1 - dIdx
                        out.append(formatDigitWithGrouping(digitChars[dIdx], remainingDigitsToRight: rem))
                    }
                } else {
                    let dIdx = overflowCount + idx
                    let rem = digitChars.count - 1 - dIdx
                    out.append(formatDigitWithGrouping(digitChars[dIdx], remainingDigitsToRight: rem))
                }
                if let interleaved = interleavedAfter, idx < interleaved.count {
                    out.appendAffixes(interleaved[idx])
                }
            }
        } else {
            let padSlots = pCount - digitChars.count
            for idx in 0..<pCount {
                if idx < padSlots {
                    let distanceToUnits = pCount - 1 - idx
                    let withinActiveZeroSpan = distanceToUnits < totalActiveDigits
                    switch placeholders[idx] {
                    case .zero:
                        out.append(formatDigitWithGrouping("0", remainingDigitsToRight: distanceToUnits))
                    case .question:
                        if withinActiveZeroSpan {
                            out.append(formatDigitWithGrouping("0", remainingDigitsToRight: distanceToUnits))
                        } else {
                            out.append(" ")
                        }
                    case .hash:
                        if withinActiveZeroSpan {
                            out.append(formatDigitWithGrouping("0", remainingDigitsToRight: distanceToUnits))
                        }
                    }
                } else {
                    let dIdx = idx - padSlots
                    let rem = digitChars.count - 1 - dIdx
                    out.append(formatDigitWithGrouping(digitChars[dIdx], remainingDigitsToRight: rem))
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
        for i in fracDigits.indices where fracDigits[i] != 0 {
            lastNonZero = i
        }

        for idx in placeholders.indices {
            let d = idx < fracDigits.count ? fracDigits[idx] : 0
            if idx <= lastNonZero {
                out.append(String(d))
            } else {
                switch placeholders[idx] {
                case .zero:
                    out.append("0")
                case .question:
                    out.append(" ")
                case .hash:
                    break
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
            if rem > 0 && rem % 3 == 0 {
                out.append(",")
            }
        }
        return out
    }

    // MARK: Scientific / Engineering Notation Renderer

    private static func renderScientific(
        absValue: Double,
        spec: ScientificSpec,
        prependMinus: Bool,
        transliteration: NumeralTransliteration?,
        fillWidth: Int?
    ) -> String {
        var dec = DecimalDigits(absValue)
        if spec.percentCount > 0 {
            dec.shiftExponent(by: 2 * spec.percentCount)
        }

        let intPCount = spec.integerPlaceholders.count
        let fracPCount = spec.fractionalPlaceholders.count
        let hasFlexibleIntBlock = spec.integerPlaceholders.contains { $0 == .hash || $0 == .question }

        var chosenExp = 0
        var mantissa = dec

        if !dec.isZero {
            if intPCount == 0 {
                chosenExp = dec.exponent + 1
                mantissa.exponent = -1
            } else if hasFlexibleIntBlock && intPCount > 1 {
                let block = intPCount
                let q = floorDiv(dec.exponent, block)
                chosenExp = q * block
                mantissa.exponent = dec.exponent - chosenExp
            } else {
                chosenExp = dec.exponent - (intPCount - 1)
                mantissa.exponent = intPCount - 1
            }

            let (prelimInt, _) = mantissa.roundedFixed(decimalPlaces: fracPCount)
            let maxAllowedIntDigits = max(1, intPCount)
            if intPCount == 0 {
                if !prelimInt.isEmpty {
                    mantissa.shiftExponent(by: -1)
                    chosenExp += 1
                }
            } else if prelimInt.count > maxAllowedIntDigits {
                let step = (hasFlexibleIntBlock && intPCount > 1) ? intPCount : 1
                mantissa.shiftExponent(by: -step)
                chosenExp += step
            }
        }

        let (intDigitsStr, fracDigits) = mantissa.roundedFixed(decimalPlaces: fracPCount)

        var out = FillCollector()
        if prependMinus {
            out.append("-")
        }
        out.appendAffixes(spec.prefix)

        renderIntegerPlaceholders(
            digitsString: intDigitsStr,
            placeholders: spec.integerPlaceholders,
            interleavedAfter: nil,
            useGrouping: spec.useGrouping,
            into: &out
        )

        if spec.hasDecimalPoint {
            out.append(".")
            renderFractionalPlaceholders(
                fracDigits: fracDigits,
                placeholders: spec.fractionalPlaceholders,
                interleavedAfter: nil,
                into: &out
            )
        }

        out.append(String(spec.exponentChar))
        if chosenExp < 0 {
            out.append("-")
        } else if spec.alwaysShowExponentSign {
            out.append("+")
        }

        let expDigitsStr = chosenExp == 0 ? "" : String(abs(chosenExp))
        renderIntegerPlaceholders(
            digitsString: expDigitsStr,
            placeholders: spec.exponentPlaceholders,
            interleavedAfter: nil,
            useGrouping: false,
            into: &out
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

    // MARK: Fraction Renderer (Stern-Brocot / Continued-Fraction Mediant + Fixed Denominator)

    private static func renderFraction(
        absValue: Double,
        spec: FractionSpec,
        prependMinus: Bool,
        transliteration: NumeralTransliteration?,
        fillWidth: Int?
    ) -> String {
        var scaled = absValue
        if spec.percentCount > 0 {
            for _ in 0..<spec.percentCount { scaled *= 100.0 }
        }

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
                let rem = max(0.0, scaled - w)
                numerator = Int64((rem * Double(d) + 0.5 + 1e-11).rounded(.down))
                if numerator >= d {
                    wholePart += 1
                    numerator -= d
                }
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
            let rem = max(0.0, scaled - w)
            let (p, q) = bestRationalApproximation(of: rem, maxDenominator: maxDen)

            if hasIntegerPart {
                if p >= q {
                    wholePart = baseWhole + 1
                    numerator = 0
                    denominator = 1
                } else {
                    wholePart = baseWhole
                    numerator = Int64(p)
                    denominator = Int64(q)
                }
            } else {
                denominator = Int64(q)
                numerator = baseWhole * Int64(q) + Int64(p)
            }
        }

        var out = FillCollector()
        if prependMinus {
            out.append("-")
        }
        out.appendAffixes(spec.prefix)

        if hasIntegerPart {
            let numeratorHasZeroPlaceholder = spec.numeratorPlaceholders.contains(.zero)

            if numerator == 0 && !numeratorHasZeroPlaceholder {
                let intStr = wholePart == 0 ? "0" : String(wholePart)
                if wholePart == 0 && !spec.integerPlaceholders.contains(.zero) {
                    let padSpaces = spec.integerPlaceholders.dropLast().filter { $0 == .question }.count
                    if padSpaces > 0 {
                        out.append(String(repeating: " ", count: padSpaces))
                    }
                    out.append("0")
                } else {
                    renderIntegerPlaceholders(
                        digitsString: wholePart == 0 ? "" : intStr,
                        placeholders: spec.integerPlaceholders,
                        interleavedAfter: nil,
                        useGrouping: spec.useGrouping,
                        into: &out
                    )
                }

                let questionSpacesInNum = spec.numeratorPlaceholders.filter { $0 == .question }.count
                let questionSpacesInDen: Int
                if let fixed = spec.fixedDenominator {
                    questionSpacesInDen = questionSpacesInNum > 0 ? String(fixed).count : 0
                } else {
                    questionSpacesInDen = spec.denominatorPlaceholders.filter { $0 == .question }.count
                }
                if questionSpacesInNum > 0 || questionSpacesInDen > 0 {
                    out.appendAffixes(spec.separatorBetweenIntAndNum)
                    out.appendAffixes(spec.preSlashAffix)
                    let blankCount = questionSpacesInNum + 1 + questionSpacesInDen
                    out.append(String(repeating: " ", count: blankCount))
                    out.appendAffixes(spec.postSlashAffix)
                }
            } else {
                let intDigitsStr = wholePart == 0 ? "" : String(wholePart)
                renderIntegerPlaceholders(
                    digitsString: intDigitsStr,
                    placeholders: spec.integerPlaceholders,
                    interleavedAfter: nil,
                    useGrouping: spec.useGrouping,
                    into: &out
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
            if leadSpaces > 0 {
                out.append(String(repeating: " ", count: leadSpaces))
            }
            out.append("0")
        } else {
            renderIntegerPlaceholders(
                digitsString: numerator == 0 ? "" : String(numerator),
                placeholders: spec.numeratorPlaceholders,
                interleavedAfter: nil,
                useGrouping: false,
                into: &out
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
                let deficit = pList.count - denStr.count
                var leadingZeros = 0
                var trailingSpaces = 0
                for idx in 0..<deficit {
                    switch pList[idx] {
                    case .zero: leadingZeros += 1
                    case .question: trailingSpaces += 1
                    case .hash: break
                    }
                }
                if leadingZeros > 0 {
                    out.append(String(repeating: "0", count: leadingZeros))
                }
                out.append(denStr)
                if trailingSpaces > 0 {
                    out.append(String(repeating: " ", count: trailingSpaces))
                }
            }
        }
    }

    /// Continued-fraction / Stern-Brocot best rational approximation of `x` in `[0, 1]`
    /// among all fractions `p / q` with `1 <= q <= maxDenominator`.
    static func bestRationalApproximation(of x: Double, maxDenominator: Int) -> (numerator: Int, denominator: Int) {
        let maxDen = max(1, maxDenominator)
        if x <= 0.0 { return (0, 1) }
        if x >= 1.0 { return (1, 1) }

        var p0 = 0, q0 = 1
        var p1 = 1, q1 = 0
        var r = x

        for _ in 0..<64 {
            let aDouble = r.rounded(.down)
            if aDouble > Double(Int.max / 2) { break }
            let a = Int(aDouble)

            if q1 > 0 && a > (maxDen - q0) / q1 {
                let k = (maxDen - q0) / q1
                if k > 0 {
                    let pk = k * p1 + p0
                    let qk = k * q1 + q0
                    let errSemi = abs(x - Double(pk) / Double(qk))
                    let errConv = abs(x - Double(p1) / Double(q1))
                    if errSemi < errConv - 1e-15 {
                        return (pk, qk)
                    }
                }
                return (p1, max(1, q1))
            }

            let p2 = a * p1 + p0
            let q2 = a * q1 + q0
            if q2 > maxDen {
                break
            }

            p0 = p1; q0 = q1
            p1 = p2; q1 = q2

            let rem = r - Double(a)
            if rem < 1e-12 {
                break
            }
            r = 1.0 / rem
        }

        return (p1, max(1, q1))
    }
}

// MARK: - Date, Time, Elapsed Time, Lotus 1900 Bug & Japanese Era (Wareki) Engine

private struct JapaneseEra: Sendable, Equatable {
    let latinInitial: String // g:   M, T, S, H, R
    let shortKanji: String   // gg:  明, 大, 昭, 平, 令
    let fullKanji: String    // ggg: 明治, 大正, 昭和, 平成, 令和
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
    /// `0 = Sunday ... 6 = Saturday`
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

    private static let shortMonthNames = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"
    ]

    private static let fullMonthNames = [
        "January", "February", "March", "April", "May", "June",
        "July", "August", "September", "October", "November", "December"
    ]

    private static let narrowMonthNames = [
        "J", "F", "M", "A", "M", "J",
        "J", "A", "S", "O", "N", "D"
    ]

    private static let shortWeekdayNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private static let fullWeekdayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    private static let shortJapaneseWeekdays = ["日", "月", "火", "水", "木", "金", "土"]
    private static let fullJapaneseWeekdays = ["日曜日", "月曜日", "火曜日", "水曜日", "木曜日", "金曜日", "土曜日"]

    private static func resolveJapaneseEra(year: Int, month: Int, day: Int) -> (era: JapaneseEra, eraYear: Int)? {
        for era in japaneseEras where era.contains(year: year, month: month, day: day) {
            return (era, year - era.startYear + 1)
        }
        return nil
    }

    /// Converts an Excel serial number into date/time components with exact sub-second rounding carry-over
    /// across seconds -> minutes -> hours -> days -> months -> years, supporting both the 1900 date system
    /// (including Lotus 1-2-3's `serial == 60` -> `1900-02-29` bug) and the 1904 date system.
    private static func decodeExcelSerial(_ serial: Double, fractionalSecondDigits: Int, epoch1904: Bool) -> ExcelCalendarDate? {
        guard serial >= 0.0, !serial.isNaN, !serial.isInfinite else { return nil }

        var scale = 1
        for _ in 0..<max(0, min(fractionalSecondDigits, 9)) {
            scale *= 10
        }

        let ticksPerSecond = Int64(scale)
        let ticksPerDay = Int64(86_400) * ticksPerSecond

        let wholeDaysFloor = serial.rounded(.down)
        guard wholeDaysFloor < Double(Int64.max / ticksPerDay) else { return nil }
        let wholeDays = Int64(wholeDaysFloor)
        let dayFraction = max(0.0, serial - wholeDaysFloor)

        let dayTicks = Int64((dayFraction * Double(ticksPerDay) + 0.5 + 1e-9).rounded(.down))
        let carryDays = dayTicks / ticksPerDay
        let remTicks = dayTicks % ticksPerDay
        let totalTicks = wholeDays * ticksPerDay + dayTicks
        let daySerial = Int(wholeDays + carryDays)

        let totalSecondsInDay = Int(remTicks / ticksPerSecond)
        let fractionalTicks = Int(remTicks % ticksPerSecond)

        let hour24 = totalSecondsInDay / 3600
        let minute = (totalSecondsInDay % 3600) / 60
        let second = totalSecondsInDay % 60

        let year: Int
        let month: Int
        let day: Int
        let weekdayIndex: Int // 0 = Sun ... 6 = Sat

        if epoch1904 {
            let effective1900Serial = daySerial + 1462
            (year, month, day) = civilFromExcel1899Dec30Offset(effective1900Serial)
            weekdayIndex = ((effective1900Serial % 7) + 6) % 7
        } else {
            if daySerial == 0 {
                year = 1900; month = 1; day = 0
                weekdayIndex = 6
            } else if daySerial < 60 {
                if daySerial <= 31 {
                    year = 1900; month = 1; day = daySerial
                } else {
                    year = 1900; month = 2; day = daySerial - 31
                }
                weekdayIndex = ((daySerial % 7) + 6) % 7
            } else if daySerial == 60 {
                year = 1900; month = 2; day = 29
                weekdayIndex = 3
            } else {
                (year, month, day) = civilFromExcel1899Dec30Offset(daySerial)
                weekdayIndex = ((daySerial % 7) + 6) % 7
            }
        }

        return ExcelCalendarDate(
            year: year,
            month: month,
            day: day,
            weekdayIndex: weekdayIndex,
            hour24: hour24,
            minute: minute,
            second: second,
            fractionalTicks: fractionalTicks,
            fractionalScale: scale,
            totalTicks: totalTicks
        )
    }

    /// Howard Hinnant's O(1) proleptic Gregorian `civil_from_days`, anchored at `1899-12-30` (`offset == 0`).
    private static func civilFromExcel1899Dec30Offset(_ daysSince1899Dec30: Int) -> (year: Int, month: Int, day: Int) {
        let z = daysSince1899Dec30 - 25_569 + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp + (mp < 10 ? 3 : -9)
        let year = y + (m <= 2 ? 1 : 0)
        return (year, m, d)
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

        for token in tokens {
            switch token {
            case .literal(let s):
                out.append(s)
            case .padding:
                out.append(" ")
            case .repeatFill(let ch):
                out.setFill(ch)

            case .year(let count):
                if count <= 2 {
                    out.append(zeroPad(dt.year % 100, minDigits: 2))
                } else {
                    out.append(zeroPad(dt.year, minDigits: 4))
                }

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
                if count <= 3 {
                    out.append(shortJapaneseWeekdays[dt.weekdayIndex])
                } else {
                    out.append(fullJapaneseWeekdays[dt.weekdayIndex])
                }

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
                    if useGannen && eraYear == 1 {
                        out.append("元")
                    } else if count == 1 {
                        out.append(String(eraYear))
                    } else {
                        out.append(zeroPad(eraYear, minDigits: 2))
                    }
                } else {
                    out.append(count == 1 ? String(dt.year) : zeroPad(dt.year, minDigits: 4))
                }

            case .hour(let count):
                let displayHour: Int
                if is12Hour {
                    let mod = dt.hour24 % 12
                    displayHour = (mod == 0) ? 12 : mod
                } else {
                    displayHour = dt.hour24
                }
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
                let subVal = dt.fractionalTicks / divisor
                out.append("." + zeroPad(subVal, minDigits: digits))

            case .elapsedHours(let width):
                let totalHours = dt.totalTicks / (Int64(3600) * ticksPerSecond)
                out.append(zeroPad64(totalHours, minDigits: width))

            case .elapsedMinutes(let width):
                let totalMinutes = dt.totalTicks / (Int64(60) * ticksPerSecond)
                out.append(zeroPad64(totalMinutes, minDigits: width))

            case .elapsedSeconds(let width):
                let totalSeconds = dt.totalTicks / ticksPerSecond
                out.append(zeroPad64(totalSeconds, minDigits: width))

            case .amPm(let amText, let pmText):
                out.append(dt.hour24 < 12 ? amText : pmText)
            }
        }

        let built = out.build(fillWidth: fillWidth)
        return transliteration?.apply(to: built) ?? built
    }
}

// MARK: - SwiftXLSX Cell & Compatibility Helpers

extension Cell: SpreadsheetCellRepresentable {
    public var formatValue: SpreadsheetValue {
        switch value {
        case .blank:
            return .empty
        case .text(let s):
            return .text(s)
        case .number(let n):
            return .number(n)
        case .boolean(let b):
            return .boolean(b)
        case .date(let d):
            return .number(SpreadsheetFormat.serial(d, epoch1904: false))
        case .error(let e):
            return .error(e)
        }
    }

    public var numFmtId: Int? { nil }

    public var formatCode: String? {
        if let nf = style.numberFormat, !nf.isEmpty {
            return nf
        }
        if case .date = value {
            return SpreadsheetFormat.dateFormat
        }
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
        if case .dateTime = first.kind {
            return true
        }
        return false
    }

    /// Excel pretends that 1900 was a leap year. Serial 60 has no corresponding Gregorian Date.
    public static func date(_ serial: Double, epoch1904: Bool) -> Date? {
        guard serial.isFinite, abs(serial) < 4_000_000,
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
        let s = String(value)
        return s.hasSuffix(".0") ? String(s.dropLast(2)) : s
    }
}
