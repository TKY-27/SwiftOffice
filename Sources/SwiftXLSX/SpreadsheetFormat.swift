import Foundation

// MARK: - Formatted Output and Cell Models

/// Result of formatting a spreadsheet cell or value with an ECMA-376 number format code.
package struct FormattedDisplay: Sendable, Equatable, Hashable, CustomStringConvertible {
    package let text: String
    package let colorHex: String?

    package init(text: String, colorHex: String? = nil) {
        self.text = text
        self.colorHex = colorHex
    }

    package var description: String { text }
}

/// Typed value stored in a spreadsheet cell or passed to Excel's `TEXT(value, format_text)`.
package enum SpreadsheetValue: Sendable, Equatable, Hashable {
    case empty
    case number(Double)
    case text(String)
    case boolean(Bool)
    case error(ExcelError)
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
package protocol SpreadsheetCellRepresentable: Sendable {
    var formatValue: SpreadsheetValue { get }
    var numFmtId: Int? { get }
    var formatCode: String? { get }
    var epoch1904: Bool { get }
}

extension SpreadsheetCellRepresentable {
    package var epoch1904: Bool { false }
}

// MARK: - Thread-Safe ParsedFormat Cache

final class ParsedFormatCache: @unchecked Sendable {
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
package struct SpreadsheetFormat: Sendable, Equatable {
    package var customFormats: [Int: String]
    package var epoch1904: Bool

    package init(customFormats: [Int: String] = [:], epoch1904: Bool = false) {
        self.customFormats = customFormats
        self.epoch1904 = epoch1904
    }

    package func format<C: SpreadsheetCellRepresentable>(_ cell: C) -> FormattedDisplay {
        formatCell(cell)
    }

    package func display<C: SpreadsheetCellRepresentable>(_ cell: C) -> String {
        formatCell(cell).text
    }

    package func resolveFormatCode(numFmtId: Int?, explicitFormatCode: String?) -> String {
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

    package static func format<C: SpreadsheetCellRepresentable>(_ cell: C) -> FormattedDisplay {
        SpreadsheetFormat(epoch1904: cell.epoch1904).format(cell)
    }

    package static func display<C: SpreadsheetCellRepresentable>(_ cell: C) -> String {
        format(cell).text
    }

    package static func formatValue(
        _ value: SpreadsheetValue,
        formatCode: String,
        epoch1904: Bool = false,
        fillWidth: Int? = nil
    ) -> FormattedDisplay {
        switch value {
        case .empty:
            return FormattedDisplay(text: "", colorHex: nil)

        case .error(let code):
            return FormattedDisplay(text: code.rawValue, colorHex: nil)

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
                        return renderGeneralSection(
                            sec,
                            renderedValue: string,
                            prependMinus: false,
                            fillWidth: fillWidth
                        )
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

    package static func formatValue(
        _ value: Double,
        formatCode: String,
        epoch1904: Bool = false,
        fillWidth: Int? = nil
    ) -> FormattedDisplay {
        formatValue(.number(value), formatCode: formatCode, epoch1904: epoch1904, fillWidth: fillWidth)
    }

    package static func formatValue(
        _ value: Int,
        formatCode: String,
        epoch1904: Bool = false,
        fillWidth: Int? = nil
    ) -> FormattedDisplay {
        formatValue(.number(Double(value)), formatCode: formatCode, epoch1904: epoch1904, fillWidth: fillWidth)
    }

    package static func formatValue(
        _ value: String,
        formatCode: String,
        epoch1904: Bool = false,
        fillWidth: Int? = nil
    ) -> FormattedDisplay {
        formatValue(.text(value), formatCode: formatCode, epoch1904: epoch1904, fillWidth: fillWidth)
    }

    package static func formatValue(
        _ value: Bool,
        formatCode: String,
        epoch1904: Bool = false,
        fillWidth: Int? = nil
    ) -> FormattedDisplay {
        formatValue(.boolean(value), formatCode: formatCode, epoch1904: epoch1904, fillWidth: fillWidth)
    }

    package static func formatText(
        _ value: SpreadsheetValue,
        formatCode: String,
        epoch1904: Bool = false
    ) -> String {
        formatValue(value, formatCode: formatCode, epoch1904: epoch1904).text
    }
}

// MARK: - Built-in Number Format Table (ECMA-376 and MS-OE376 Japanese/East Asian 0...58)

extension SpreadsheetFormat {
    package static let builtInFormats: [Int: String] = [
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

    package static func builtInFormatCode(for numFmtId: Int) -> String? {
        builtInFormats[numFmtId]
    }
}

// MARK: - Excel 56-Color Indexed Palette and Named Color Resolution

extension SpreadsheetFormat {
    package static let excel56ColorPalette: [String] = [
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

    package static func colorHex(forToken rawToken: String) -> String? {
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

// MARK: - SwiftXLSX Cell and Compatibility Helpers

extension Cell: SpreadsheetCellRepresentable {
    package var formatValue: SpreadsheetValue {
        switch value {
        case .blank: return .empty
        case .text(let s): return .text(s)
        case .number(let n): return .number(n)
        case .boolean(let b): return .boolean(b)
        case .date(let d): return .number(SpreadsheetFormat.serial(d, epoch1904: false))
        case .error(let e): return .error(e)
        }
    }

    package var numFmtId: Int? { nil }

    package var formatCode: String? {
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

    package static func isPureTextFormat(_ code: String) -> Bool {
        guard !code.isEmpty else { return false }
        let parsed = ParsedFormat.parse(code)
        guard parsed.sections.count == 1 else { return false }
        let sec = parsed.sections[0]
        return sec.condition == nil && sec.containsTextPlaceholder && !sec.isGeneralOnly
    }

    /// Excel pretends that 1900 was a leap year. Serial 60 has no corresponding Gregorian Date;
    /// negative serials are invalid dates.
    package static func date(_ serial: Double, epoch1904: Bool) -> Date? {
        guard serial.isFinite, serial >= 0.0, serial < 4_000_000,
              epoch1904 || !(60..<61).contains(serial) else { return nil }
        let offset: Double = epoch1904 ? 24_107 : (serial < 60 ? 25_568 : 25_569)
        return Date(timeIntervalSince1970: (serial - offset) * 86_400)
    }

    package static func serial(_ date: Date, epoch1904: Bool) -> Double {
        let days = date.timeIntervalSince1970 / 86_400
        return days + (epoch1904 ? 24_107 : (days < -25_508 ? 25_568 : 25_569))
    }

    package static func display(_ cell: Cell, epoch1904: Bool = false) -> String {
        format(cell, epoch1904: epoch1904).text
    }

    package static func format(_ cell: Cell, epoch1904: Bool, fillWidth: Int? = nil) -> FormattedDisplay {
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
        return formatValue(val, formatCode: code, epoch1904: epoch1904, fillWidth: fillWidth)
    }

    static func general(_ value: Double) -> String {
        canonicalNumberString(value)
    }

    /// Shortest text that parses back to the same `Double`, for `<v>` (Excel writes `0.30000000000000004`).
    /// Display text and formula coercion keep the 15-digit `canonicalNumberString`.
    package static func losslessXMLNumberString(_ value: Double) -> String {
        guard value.isFinite else { return "#NUM!" }
        if value == 0.0 { return "0" } // also folds -0.0
        if value.rounded(.towardZero) == value, abs(value) <= 9_007_199_254_740_992.0 {
            return String(Int64(value))
        }
        let text = String(value) // Swift's shortest round-trip printer, e.g. "1e-05", "1.5e+300"
        guard let expIndex = text.firstIndex(of: "e") else { return text }
        return text.replacingCharacters(in: expIndex...expIndex, with: "E")
    }
}
