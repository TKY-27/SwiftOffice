import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

private typealias XMLElement = SwiftOfficeCore.XMLElement
private typealias XMLDocument = SwiftOfficeCore.XMLDocument
private typealias XMLChild = SwiftOfficeCore.XMLChild

// MARK: - Delimited Text (RFC-4180 CSV / TSV) Options & Extensions

/// Configuration options for RFC-4180 CSV and TSV import and export.
public struct DelimitedTextOptions: Sendable, Hashable {
    /// Line terminator sequence emitted when exporting delimited text.
    public enum LineEnding: String, Sendable, Hashable, Codable {
        case crlf = "\r\n"
        case lf = "\n"
    }

    public var delimiter: Character
    public var inferTypes: Bool
    public var unescapeProtectedFormulas: Bool
    public var escapeFormulaInjectionOnWrite: Bool
    public var includeUTF8BOMOnWrite: Bool
    public var lineEnding: LineEnding
    public var uses1904DateSystem: Bool

    public static let csv = DelimitedTextOptions()
    public static let tsv = DelimitedTextOptions(delimiter: "\t")

    public init(
        delimiter: Character = ",",
        inferTypes: Bool = true,
        unescapeProtectedFormulas: Bool = false,
        escapeFormulaInjectionOnWrite: Bool = false,
        includeUTF8BOMOnWrite: Bool = false,
        lineEnding: LineEnding = .crlf,
        uses1904DateSystem: Bool = false
    ) {
        self.delimiter = delimiter
        self.inferTypes = inferTypes
        self.unescapeProtectedFormulas = unescapeProtectedFormulas
        self.escapeFormulaInjectionOnWrite = escapeFormulaInjectionOnWrite
        self.includeUTF8BOMOnWrite = includeUTF8BOMOnWrite
        self.lineEnding = lineEnding
        self.uses1904DateSystem = uses1904DateSystem
    }
}

extension Worksheet {
    /// Parses an RFC-4180 delimited text string into a `Worksheet`.
    public static func fromCSV(
        _ text: String,
        name: String = "Sheet1",
        delimiter: Character = ",",
        inferTypes: Bool = true,
        unescapeProtectedFormulas: Bool = false
    ) -> Worksheet {
        let options = DelimitedTextOptions(
            delimiter: delimiter,
            inferTypes: inferTypes,
            unescapeProtectedFormulas: unescapeProtectedFormulas
        )
        return fromCSV(text, name: name, options: options)
    }

    /// Parses raw delimited text bytes (auto-detecting UTF-8, UTF-8 BOM, UTF-16LE, UTF-16BE, or Latin-1/CP1252).
    public static func fromCSV(
        _ data: Data,
        name: String = "Sheet1",
        delimiter: Character = ",",
        inferTypes: Bool = true,
        unescapeProtectedFormulas: Bool = false
    ) -> Worksheet {
        let decoded = DelimitedTextCodec.decodeAutoDetectedText(data)
        return fromCSV(
            decoded,
            name: name,
            delimiter: delimiter,
            inferTypes: inferTypes,
            unescapeProtectedFormulas: unescapeProtectedFormulas
        )
    }

    /// Parses an RFC-4180 delimited text string using explicit `DelimitedTextOptions`.
    public static func fromCSV(_ text: String, name: String = "Sheet1", options: DelimitedTextOptions) -> Worksheet {
        DelimitedTextCodec.parseWorksheet(text, name: name, options: options)
    }

    /// Parses raw delimited text bytes using explicit `DelimitedTextOptions`.
    public static func fromCSV(_ data: Data, name: String = "Sheet1", options: DelimitedTextOptions) -> Worksheet {
        let decoded = DelimitedTextCodec.decodeAutoDetectedText(data)
        return DelimitedTextCodec.parseWorksheet(decoded, name: name, options: options)
    }

    /// Parses a tab-separated values (TSV) string into a `Worksheet`.
    public static func fromTSV(
        _ text: String,
        name: String = "Sheet1",
        inferTypes: Bool = true,
        unescapeProtectedFormulas: Bool = false
    ) -> Worksheet {
        fromCSV(text, name: name, delimiter: "\t", inferTypes: inferTypes, unescapeProtectedFormulas: unescapeProtectedFormulas)
    }

    /// Parses raw tab-separated values (TSV) bytes into a `Worksheet`.
    public static func fromTSV(
        _ data: Data,
        name: String = "Sheet1",
        inferTypes: Bool = true,
        unescapeProtectedFormulas: Bool = false
    ) -> Worksheet {
        fromCSV(data, name: name, delimiter: "\t", inferTypes: inferTypes, unescapeProtectedFormulas: unescapeProtectedFormulas)
    }

    /// Serializes this worksheet to an RFC-4180 CSV (or custom-delimited) string.
    public func toCSV(delimiter: Character = ",", options: DelimitedTextOptions? = nil) -> String {
        let resolved = options ?? DelimitedTextOptions(delimiter: delimiter)
        return DelimitedTextCodec.serializeWorksheet(self, options: resolved)
    }

    /// Serializes this worksheet to a tab-separated values (TSV) string.
    public func toTSV(options: DelimitedTextOptions? = nil) -> String {
        var resolved = options ?? .tsv
        resolved.delimiter = "\t"
        return DelimitedTextCodec.serializeWorksheet(self, options: resolved)
    }

    /// Serializes this worksheet to UTF-8 CSV/TSV `Data` (with optional UTF-8 BOM).
    public func csvData(options: DelimitedTextOptions = .csv) -> Data {
        let rendered = DelimitedTextCodec.serializeWorksheet(self, options: options)
        var out = Data()
        if options.includeUTF8BOMOnWrite {
            out.append(contentsOf: [0xEF, 0xBB, 0xBF])
        }
        out.append(contentsOf: rendered.utf8)
        return out
    }
}

extension Workbook {
    /// Creates a single-sheet `Workbook` from an RFC-4180 CSV/TSV string.
    public static func fromCSV(
        _ text: String,
        sheetName: String = "Sheet1",
        delimiter: Character = ",",
        inferTypes: Bool = true,
        unescapeProtectedFormulas: Bool = false
    ) -> Workbook {
        let sheet = Worksheet.fromCSV(
            text,
            name: sheetName,
            delimiter: delimiter,
            inferTypes: inferTypes,
            unescapeProtectedFormulas: unescapeProtectedFormulas
        )
        return Workbook(sheets: [sheet])
    }

    /// Creates a single-sheet `Workbook` from raw CSV/TSV bytes with encoding auto-detection.
    public static func fromCSV(
        _ data: Data,
        sheetName: String = "Sheet1",
        delimiter: Character = ",",
        inferTypes: Bool = true,
        unescapeProtectedFormulas: Bool = false
    ) -> Workbook {
        let sheet = Worksheet.fromCSV(
            data,
            name: sheetName,
            delimiter: delimiter,
            inferTypes: inferTypes,
            unescapeProtectedFormulas: unescapeProtectedFormulas
        )
        return Workbook(sheets: [sheet])
    }

    /// Creates a single-sheet `Workbook` from raw CSV/TSV bytes using `DelimitedTextOptions`.
    public static func fromCSV(_ data: Data, sheetName: String = "Sheet1", options: DelimitedTextOptions) -> Workbook {
        let sheet = Worksheet.fromCSV(data, name: sheetName, options: options)
        return Workbook(sheets: [sheet], uses1904DateSystem: options.uses1904DateSystem)
    }

    /// Exports the worksheet at `sheetIndex` as an RFC-4180 CSV/TSV string.
    public func toCSV(sheetIndex: Int = 0, options: DelimitedTextOptions = .csv) -> String {
        guard sheets.indices.contains(sheetIndex) else { return "" }
        var effective = options
        effective.uses1904DateSystem = uses1904DateSystem
        return DelimitedTextCodec.serializeWorksheet(sheets[sheetIndex], options: effective)
    }

    /// Exports the worksheet at `sheetIndex` as UTF-8 CSV/TSV `Data`.
    public func csvData(sheetIndex: Int = 0, options: DelimitedTextOptions = .csv) -> Data {
        guard sheets.indices.contains(sheetIndex) else { return Data() }
        var effective = options
        effective.uses1904DateSystem = uses1904DateSystem
        return sheets[sheetIndex].csvData(options: effective)
    }
}

// MARK: - Internal RFC-4180 Codec & Encoding Auto-Detection

private enum DelimitedTextCodec {
    private enum ParseState {
        case fieldStart
        case inUnquoted
        case inQuoted
        case quoteInQuoted
    }

    private struct CSVParseCursor {
        var records: [[String]] = []
        var row: [String] = []
        var field: String = ""
        var state: ParseState = .fieldStart
        var hasContent: Bool = false
    }

    private static let knownErrors: Set<String> = [
        "#NULL!", "#DIV/0!", "#VALUE!", "#REF!", "#NAME?",
        "#NUM!", "#N/A", "#GETTING_DATA", "#SPILL!", "#CALC!",
        "#CONNECT!", "#BLOCKED!", "#UNKNOWN!", "#FIELD!", "#PYTHON!"
    ]

    private static let cp1252Table: [UInt32] = [
        0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
        0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
        0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
        0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178
    ]

    static func decodeAutoDetectedText(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        return data.withUnsafeBytes { rawBuf in
            let bytes = rawBuf.bindMemory(to: UInt8.self)
            let count = bytes.count
            if count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
                let slice = UnsafeBufferPointer(rebasing: bytes[3..<count])
                return decodeStrictUTF8(slice) ?? decodeLatin1OrCP1252(slice)
            }
            if count >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE {
                return decodeUTF16(UnsafeBufferPointer(rebasing: bytes[2..<count]), littleEndian: true)
            }
            if count >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF {
                return decodeUTF16(UnsafeBufferPointer(rebasing: bytes[2..<count]), littleEndian: false)
            }
            if let bomlessUTF16 = detectAndDecodeBOMLessUTF16(bytes) {
                return bomlessUTF16
            }
            return decodeStrictUTF8(bytes) ?? decodeLatin1OrCP1252(bytes)
        }
    }

    private static func detectAndDecodeBOMLessUTF16(_ bytes: UnsafeBufferPointer<UInt8>) -> String? {
        let count = bytes.count
        guard count >= 4 && count.isMultiple(of: 2) else { return nil }
        let pairCount = min(count, 512) / 2
        var evenZeroCount = 0
        var oddZeroCount = 0
        for pairIdx in 0..<pairCount {
            if bytes[pairIdx * 2] == 0 { evenZeroCount += 1 }
            if bytes[pairIdx * 2 + 1] == 0 { oddZeroCount += 1 }
        }
        if oddZeroCount > pairCount / 2 && evenZeroCount == 0 {
            return decodeUTF16(bytes, littleEndian: true)
        }
        if evenZeroCount > pairCount / 2 && oddZeroCount == 0 {
            return decodeUTF16(bytes, littleEndian: false)
        }
        return nil
    }

    private static func decodeStrictUTF8(_ bytes: UnsafeBufferPointer<UInt8>) -> String? {
        var iterator = bytes.makeIterator()
        var codec = UTF8()
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(bytes.count)
        while true {
            switch codec.decode(&iterator) {
            case .scalarValue(let scalar): scalars.append(scalar)
            case .emptyInput: return String(scalars)
            case .error: return nil
            }
        }
    }

    private static func decodeUTF16(_ bytes: UnsafeBufferPointer<UInt8>, littleEndian: Bool) -> String {
        let pairCount = bytes.count / 2
        var units: [UInt16] = []
        units.reserveCapacity(pairCount)
        for pairIdx in 0..<pairCount {
            let first = UInt16(bytes[pairIdx * 2])
            let second = UInt16(bytes[pairIdx * 2 + 1])
            units.append(littleEndian ? (first | (second << 8)) : ((first << 8) | second))
        }
        var iterator = units.makeIterator()
        var codec = UTF16()
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(pairCount)
        while true {
            switch codec.decode(&iterator) {
            case .scalarValue(let scalar): scalars.append(scalar)
            case .emptyInput: return String(scalars)
            case .error:
                if let replacement = UnicodeScalar(0xFFFD) { scalars.append(replacement) }
            }
        }
    }

    private static func decodeLatin1OrCP1252(_ bytes: UnsafeBufferPointer<UInt8>) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(bytes.count)
        for byte in bytes {
            let codePoint = (byte >= 0x80 && byte <= 0x9F) ? cp1252Table[Int(byte - 0x80)] : UInt32(byte)
            if let scalar = UnicodeScalar(codePoint) { scalars.append(scalar) }
        }
        return String(scalars)
    }

    static func parseWorksheet(_ text: String, name: String, options: DelimitedTextOptions) -> Worksheet {
        var sheet = Worksheet(name: name)
        guard !text.isEmpty else { return sheet }
        let rows = parseRawRecords(text, delimiter: options.delimiter)
        for (rowOffset, fields) in rows.enumerated() {
            let rowNumber = rowOffset + 1
            guard rowNumber <= 1_048_576 else { break }
            for (colOffset, rawField) in fields.enumerated() {
                let colNumber = colOffset + 1
                guard colNumber <= 16_384 else { break }
                let cellVal = convertField(rawField, options: options)
                if cellVal != .blank, let addr = try? CellAddress(row: rowNumber, column: colNumber) {
                    sheet.cells[addr] = Cell(cellVal)
                }
            }
        }
        return sheet
    }

    private static func parseRawRecords(_ text: String, delimiter: Character) -> [[String]] {
        var cursor = CSVParseCursor()
        var chars = text.makeIterator()
        var pendingChar: Character?

        while true {
            let nextChar: Character?
            if let buffered = pendingChar {
                nextChar = buffered
                pendingChar = nil
            } else {
                nextChar = chars.next()
            }
            guard let chr = nextChar else { break }

            if chr == "\r\n" {
                handleNewline("\r\n", cursor: &cursor)
            } else if chr == "\r" || chr == "\n" {
                var literal = String(chr)
                if chr == "\r", let peek = chars.next() {
                    if peek == "\n" { literal = "\r\n" } else { pendingChar = peek }
                }
                handleNewline(literal, cursor: &cursor)
            } else {
                stepCharacter(chr, delimiter: delimiter, cursor: &cursor)
            }
        }

        if cursor.hasContent || cursor.state != .fieldStart || !cursor.field.isEmpty || !cursor.row.isEmpty {
            cursor.row.append(cursor.field)
            cursor.records.append(cursor.row)
        }
        return cursor.records
    }

    private static func handleNewline(_ literalNewline: String, cursor: inout CSVParseCursor) {
        if cursor.state == .inQuoted {
            cursor.field.append(literalNewline)
        } else {
            cursor.row.append(cursor.field)
            cursor.records.append(cursor.row)
            cursor.row.removeAll(keepingCapacity: true)
            cursor.field.removeAll(keepingCapacity: true)
            cursor.state = .fieldStart
            cursor.hasContent = false
        }
    }

    private static func stepCharacter(_ chr: Character, delimiter: Character, cursor: inout CSVParseCursor) {
        switch cursor.state {
        case .fieldStart:
            cursor.hasContent = true
            if chr == delimiter {
                cursor.row.append("")
            } else if chr == "\"" {
                cursor.state = .inQuoted
            } else {
                cursor.field.append(chr)
                cursor.state = .inUnquoted
            }
        case .inUnquoted:
            if chr == delimiter {
                cursor.row.append(cursor.field)
                cursor.field.removeAll(keepingCapacity: true)
                cursor.state = .fieldStart
            } else {
                cursor.field.append(chr)
            }
        case .inQuoted:
            if chr == "\"" { cursor.state = .quoteInQuoted } else { cursor.field.append(chr) }
        case .quoteInQuoted:
            if chr == "\"" {
                cursor.field.append("\"")
                cursor.state = .inQuoted
            } else if chr == delimiter {
                cursor.row.append(cursor.field)
                cursor.field.removeAll(keepingCapacity: true)
                cursor.state = .fieldStart
            } else {
                cursor.field.append(chr)
                cursor.state = .inUnquoted
            }
        }
    }

    private static func convertField(_ raw: String, options: DelimitedTextOptions) -> CellValue {
        guard !raw.isEmpty else { return .blank }
        if options.unescapeProtectedFormulas, let unescaped = stripFormulaEscapePrefix(raw) {
            return .text(unescaped)
        }
        guard options.inferTypes else { return .text(raw) }
        if knownErrors.contains(raw) { return .error(raw) }
        if raw.count == 4 && raw.uppercased() == "TRUE" { return .boolean(true) }
        if raw.count == 5 && raw.uppercased() == "FALSE" { return .boolean(false) }
        if let parsedNumber = parseInferredNumber(raw) { return .number(parsedNumber) }
        if let parsedDate = StreamingDateCodec.parseISO8601Date(raw) { return .date(parsedDate) }
        return .text(raw)
    }

    private static func stripFormulaEscapePrefix(_ raw: String) -> String? {
        guard raw.first == "'", raw.count >= 2 else { return nil }
        let rest = raw.dropFirst()
        guard let trigger = rest.first else { return nil }
        if trigger == "=" || trigger == "+" || trigger == "-" || trigger == "@" || trigger == "\t" || trigger == "\r" {
            return String(rest)
        }
        return nil
    }

    private static func parseInferredNumber(_ raw: String) -> Double? {
        let utf8 = Array(raw.utf8)
        guard !utf8.isEmpty else { return nil }
        var idx = (utf8[0] == 0x2B || utf8[0] == 0x2D) ? 1 : 0
        guard idx < utf8.count else { return nil }
        let sigStart = idx
        var intDigits = 0
        while idx < utf8.count && utf8[idx] >= 0x30 && utf8[idx] <= 0x39 {
            intDigits += 1
            idx += 1
        }
        if intDigits > 1 && utf8[sigStart] == 0x30 { return nil }

        var fracDigits = 0
        var hasDecimal = false
        if idx < utf8.count && utf8[idx] == 0x2E {
            hasDecimal = true
            idx += 1
            while idx < utf8.count && utf8[idx] >= 0x30 && utf8[idx] <= 0x39 {
                fracDigits += 1
                idx += 1
            }
        }
        guard intDigits > 0 || fracDigits > 0 else { return nil }

        var hasExponent = false
        if idx < utf8.count && (utf8[idx] == 0x65 || utf8[idx] == 0x45) {
            hasExponent = true
            idx += 1
            if idx < utf8.count && (utf8[idx] == 0x2B || utf8[idx] == 0x2D) { idx += 1 }
            let expStart = idx
            while idx < utf8.count && utf8[idx] >= 0x30 && utf8[idx] <= 0x39 { idx += 1 }
            guard idx > expStart else { return nil }
        }
        guard idx == utf8.count else { return nil }
        if !hasDecimal && !hasExponent && intDigits > 15 { return nil }
        guard let val = Double(raw), val.isFinite else { return nil }
        return val
    }

    static func serializeWorksheet(_ sheet: Worksheet, options: DelimitedTextOptions) -> String {
        guard !sheet.cells.isEmpty else { return "" }
        var maxRow = 0
        var maxCol = 0
        for address in sheet.cells.keys {
            if address.row > maxRow { maxRow = address.row }
            if address.column > maxCol { maxCol = address.column }
        }
        guard maxRow > 0 && maxCol > 0 else { return "" }

        let delimStr = String(options.delimiter)
        let lineEnd = options.lineEnding.rawValue
        var output = ""
        output.reserveCapacity(sheet.cells.count * 12)

        for rowIdx in 1...maxRow {
            if rowIdx > 1 { output.append(lineEnd) }
            for colIdx in 1...maxCol {
                if colIdx > 1 { output.append(delimStr) }
                guard let addr = try? CellAddress(row: rowIdx, column: colIdx),
                      let cell = sheet.cells[addr] else {
                    continue
                }
                let rawText = formatCellForCSV(cell.value, options: options)
                appendEscapedField(rawText, delimiter: options.delimiter, to: &output)
            }
        }
        return output
    }

    private static func formatCellForCSV(_ value: CellValue, options: DelimitedTextOptions) -> String {
        switch value {
        case .blank:
            return ""
        case .text(let str):
            if options.escapeFormulaInjectionOnWrite,
               let first = str.first,
               first == "=" || first == "+" || first == "-" || first == "@" || first == "\t" || first == "\r" {
                return "'" + str
            }
            return str
        case .number(let num):
            return StreamingDateCodec.formatCleanNumber(num)
        case .boolean(let flag):
            return flag ? "TRUE" : "FALSE"
        case .date(let date):
            return StreamingDateCodec.formatISO8601Date(date)
        case .error(let code):
            return code
        }
    }

    private static func appendEscapedField(_ field: String, delimiter: Character, to output: inout String) {
        guard !field.isEmpty else { return }
        let needsQuoting = field.contains { $0 == delimiter || $0 == "\"" || $0 == "\n" || $0 == "\r" }
        guard needsQuoting else {
            output.append(field)
            return
        }
        output.append("\"")
        for chr in field {
            if chr == "\"" { output.append("\"\"") } else { output.append(chr) }
        }
        output.append("\"")
    }
}

// MARK: - Deterministic UTC Date Codec

private enum StreamingDateCodec {
    private static let secondsPerDay: Double = 86_400.0
    private static let epoch1900BeforeLeapBugOffset: Int = 25_568
    private static let epoch1900AfterLeapBugOffset: Int = 25_569
    private static let epoch1904DaysBefore1970: Int = 24_107

    static func formatCleanNumber(_ num: Double) -> String {
        guard num.isFinite else { return "#NUM!" }
        if num.rounded(.towardZero) == num, abs(num) < 9_007_199_254_740_992.0 {
            return String(Int64(num))
        }
        return String(num)
    }

    static func formatISO8601Date(_ date: Date) -> String {
        formatISO8601(date, includeTimeIfNonZero: true)
    }

    static func parseISODate(_ text: String) -> Date? {
        parseISO8601(text)
    }

    static func parseISO8601Date(_ text: String) -> Date? {
        parseISO8601(text)
    }

    static func parseISO8601(_ text: String) -> Date? {
        let bytes = Array(text.utf8)
        guard bytes.count >= 10 else {
            return nil
        }
        guard bytes[4] == 0x2D, bytes[7] == 0x2D else {
            return nil
        }
        guard
            let year = parseFixedDigits(bytes, offset: 0, length: 4),
            let month = parseFixedDigits(bytes, offset: 5, length: 2),
            let day = parseFixedDigits(bytes, offset: 8, length: 2),
            isValidCalendarDate(year: year, month: month, day: day)
        else {
            return nil
        }

        let baseDays = daysFromCivil(year: year, month: month, day: day)
        if bytes.count == 10 {
            return Date(timeIntervalSince1970: Double(baseDays) * secondsPerDay)
        }

        let separator = bytes[10]
        guard separator == 0x54 || separator == 0x74 || separator == 0x20 else {
            return nil
        }
        return parseTimeSuffix(bytes, startIndex: 11, baseDays: baseDays)
    }

    private static func parseTimeSuffix(_ bytes: [UInt8], startIndex: Int, baseDays: Int) -> Date? {
        guard bytes.count >= startIndex + 8 else {
            return nil
        }
        guard bytes[startIndex + 2] == 0x3A, bytes[startIndex + 5] == 0x3A else {
            return nil
        }
        guard
            let hour = parseFixedDigits(bytes, offset: startIndex, length: 2),
            let minute = parseFixedDigits(bytes, offset: startIndex + 3, length: 2),
            let second = parseFixedDigits(bytes, offset: startIndex + 6, length: 2),
            (0...23).contains(hour),
            (0...59).contains(minute),
            (0...60).contains(second)
        else {
            return nil
        }

        var cursor = startIndex + 8
        var fractionalSeconds = 0.0
        if cursor < bytes.count, bytes[cursor] == 0x2E {
            cursor += 1
            let fractionStart = cursor
            var scale = 0.1
            while cursor < bytes.count, bytes[cursor] >= 0x30, bytes[cursor] <= 0x39 {
                fractionalSeconds += Double(bytes[cursor] - 0x30) * scale
                scale *= 0.1
                cursor += 1
            }
            if cursor == fractionStart {
                return nil
            }
        }

        guard let tzOffsetSeconds = parseTimezoneOffset(bytes, cursor: cursor) else {
            return nil
        }
        let clampedSecond = min(second, 59)
        let daySeconds = Double(hour * 3_600 + minute * 60 + clampedSecond) + fractionalSeconds
        let timestamp = Double(baseDays) * secondsPerDay + daySeconds - Double(tzOffsetSeconds)
        return Date(timeIntervalSince1970: timestamp)
    }

    private static func parseTimezoneOffset(_ bytes: [UInt8], cursor: Int) -> Int? {
        if cursor == bytes.count {
            return 0
        }
        let marker = bytes[cursor]
        if marker == 0x5A || marker == 0x7A {
            return cursor + 1 == bytes.count ? 0 : nil
        }
        guard marker == 0x2B || marker == 0x2D else {
            return nil
        }
        let sign = marker == 0x2D ? -1 : 1
        let remaining = bytes.count - (cursor + 1)
        if remaining == 5, bytes[cursor + 3] == 0x3A {
            guard
                let tzHour = parseFixedDigits(bytes, offset: cursor + 1, length: 2),
                let tzMinute = parseFixedDigits(bytes, offset: cursor + 4, length: 2),
                (0...23).contains(tzHour),
                (0...59).contains(tzMinute)
            else {
                return nil
            }
            return sign * (tzHour * 3_600 + tzMinute * 60)
        }
        if remaining == 4 {
            guard
                let tzHour = parseFixedDigits(bytes, offset: cursor + 1, length: 2),
                let tzMinute = parseFixedDigits(bytes, offset: cursor + 3, length: 2),
                (0...23).contains(tzHour),
                (0...59).contains(tzMinute)
            else {
                return nil
            }
            return sign * (tzHour * 3_600 + tzMinute * 60)
        }
        return nil
    }

    static func formatISODate(_ date: Date) -> String {
        formatISO8601(date, includeTimeIfNonZero: true)
    }

    static func iso8601String(from date: Date) -> String {
        formatISO8601(date, includeTimeIfNonZero: true)
    }

    static func formatISO8601(_ date: Date, includeTimeIfNonZero: Bool = true) -> String {
        let totalMilliseconds = Int64((date.timeIntervalSince1970 * 1_000.0).rounded())
        let msPerDay: Int64 = 86_400_000
        var days = Int(totalMilliseconds / msPerDay)
        var remainderMs = Int(totalMilliseconds % msPerDay)
        if remainderMs < 0 {
            days -= 1
            remainderMs += Int(msPerDay)
        }

        let civil = civilFromDays(days)
        let datePart = formatDateComponents(year: civil.year, month: civil.month, day: civil.day)
        let totalSeconds = remainderMs / 1_000
        if !includeTimeIfNonZero || totalSeconds == 0 {
            return datePart
        }

        let hour = totalSeconds / 3_600
        let minute = (totalSeconds % 3_600) / 60
        let second = totalSeconds % 60
        return "\(datePart)T\(twoDigits(hour)):\(twoDigits(minute)):\(twoDigits(second))Z"
    }

    static func date(fromExcelSerial serial: Double, uses1904DateSystem: Bool) -> Date {
        let wholeDays = Int(floor(serial))
        let fraction = serial - floor(serial)
        let daysSince1970: Int
        if uses1904DateSystem {
            daysSince1970 = wholeDays - epoch1904DaysBefore1970
        } else if wholeDays >= 61 {
            daysSince1970 = wholeDays - epoch1900AfterLeapBugOffset
        } else if wholeDays == 60 {
            daysSince1970 = -25_509
        } else {
            daysSince1970 = wholeDays - epoch1900BeforeLeapBugOffset
        }
        let fractionalSeconds = (fraction * 86_400_000.0).rounded() / 1_000.0
        return Date(timeIntervalSince1970: Double(daysSince1970) * secondsPerDay + fractionalSeconds)
    }

    static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let adjustedYear = year - (month <= 2 ? 1 : 0)
        let era = (adjustedYear >= 0 ? adjustedYear : adjustedYear - 399) / 400
        let yoe = adjustedYear - era * 400
        let monthPrime = month + (month > 2 ? -3 : 9)
        let doy = (153 * monthPrime + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    static func civilFromDays(_ daysSince1970: Int) -> (year: Int, month: Int, day: Int) {
        let shifted = daysSince1970 + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let doe = shifted - era * 146_097
        let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365
        let yearBase = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let monthPrime = (5 * doy + 2) / 153
        let day = doy - (153 * monthPrime + 2) / 5 + 1
        let month = monthPrime + (monthPrime < 10 ? 3 : -9)
        let year = yearBase + (month <= 2 ? 1 : 0)
        return (year, month, day)
    }

    private static func parseFixedDigits(_ bytes: [UInt8], offset: Int, length: Int) -> Int? {
        guard offset + length <= bytes.count else {
            return nil
        }
        var accumulator = 0
        for index in offset..<(offset + length) {
            let byte = bytes[index]
            guard byte >= 0x30, byte <= 0x39 else {
                return nil
            }
            accumulator = accumulator * 10 + Int(byte - 0x30)
        }
        return accumulator
    }

    private static func isValidCalendarDate(year: Int, month: Int, day: Int) -> Bool {
        guard (1...9_999).contains(year), (1...12).contains(month), day >= 1 else {
            return false
        }
        let monthLengths = [31, isLeapYear(year) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return day <= monthLengths[month - 1]
    }

    private static func isLeapYear(_ year: Int) -> Bool {
        (year.isMultiple(of: 4) && !year.isMultiple(of: 100)) || year.isMultiple(of: 400)
    }

    private static func formatDateComponents(year: Int, month: Int, day: Int) -> String {
        let absYear = abs(year)
        let prefix = year < 0 ? "-" : ""
        let yearText: String
        if absYear < 10 {
            yearText = "000\(absYear)"
        } else if absYear < 100 {
            yearText = "00\(absYear)"
        } else if absYear < 1_000 {
            yearText = "0\(absYear)"
        } else {
            yearText = "\(absYear)"
        }
        return "\(prefix)\(yearText)-\(twoDigits(month))-\(twoDigits(day))"
    }

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}

// MARK: - Pull-Based Streaming XLSX Row

/// A single worksheet row emitted by ``StreamingXLSXReader`` in O(1) row memory.
public struct StreamingRow: Sendable, Equatable {
    public let rowIndex: Int
    public let cells: [(column: Int, value: CellValue, formula: String?)]

    public init(rowIndex: Int, cells: [(column: Int, value: CellValue, formula: String?)]) {
        self.rowIndex = rowIndex
        self.cells = cells
    }

    public static func == (lhs: StreamingRow, rhs: StreamingRow) -> Bool {
        guard lhs.rowIndex == rhs.rowIndex, lhs.cells.count == rhs.cells.count else {
            return false
        }
        for index in lhs.cells.indices {
            let leftCell = lhs.cells[index]
            let rightCell = rhs.cells[index]
            if leftCell.column != rightCell.column
                || leftCell.value != rightCell.value
                || leftCell.formula != rightCell.formula {
                return false
            }
        }
        return true
    }

    /// Returns the cell value at the 1-based column index, or `.blank` if absent.
    public func value(atColumn column: Int) -> CellValue {
        for entry in cells where entry.column == column {
            return entry.value
        }
        return .blank
    }

    /// Returns the formula string at the 1-based column index, if present.
    public func formula(atColumn column: Int) -> String? {
        for entry in cells where entry.column == column {
            return entry.formula
        }
        return nil
    }
}

// MARK: - O(1)-Row-Memory Pull-Based Streaming XLSX Reader

/// Pull-based `.xlsx` worksheet reader that scans raw UTF-8 `<sheetData>` XML directly
/// without constructing an `XMLDocument` DOM tree or `[CellAddress: Cell]` dictionary.
public struct StreamingXLSXReader: Sendable {
    private let package: OPCPackage
    private let limits: SecurityLimits
    public let sheetNames: [String]
    private let sheetPartPaths: [String]
    public let uses1904DateSystem: Bool
    private let sharedStrings: [String]
    private let dateStyleFlags: [Bool]

    public var sheetCount: Int {
        sheetNames.count
    }

    public init(data: Data, limits: SecurityLimits = .standard) throws(OfficeError) {
        let openedPackage = try OPCPackage(data: data, limits: limits)
        try self.init(package: openedPackage, limits: limits)
    }

    public init(url: URL, limits: SecurityLimits = .standard) throws(OfficeError) {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw OfficeError.ioError("Failed to read XLSX file at \(url.path): \(error.localizedDescription)")
        }
        try self.init(data: data, limits: limits)
    }

    public init(package: OPCPackage, limits: SecurityLimits = .standard) throws(OfficeError) {
        self.package = package
        self.limits = limits
        let metadata = try StreamingPackageMetadataLoader.load(from: package, limits: limits)
        self.sheetNames = metadata.sheetNames
        self.sheetPartPaths = metadata.sheetPartPaths
        self.uses1904DateSystem = metadata.uses1904DateSystem
        self.sharedStrings = metadata.sharedStrings
        self.dateStyleFlags = metadata.dateStyleFlags
    }

    /// Streams rows of the worksheet at `sheetIndex` (0-based) in document order.
    /// Returning `false` from `body` stops iteration immediately without scanning remaining rows.
    public func forEachRow(
        inSheet sheetIndex: Int = 0,
        _ body: (StreamingRow) throws -> Bool
    ) throws {
        guard sheetPartPaths.indices.contains(sheetIndex) else {
            throw OfficeError.missingRequiredPart("Worksheet index \(sheetIndex) out of bounds (0..<\(sheetCount))")
        }
        let partPath = sheetPartPaths[sheetIndex]
        guard let rawXML = try package.partData(partPath, limits: limits) else {
            throw OfficeError.missingRequiredPart("Missing worksheet XML part at \(partPath)")
        }
        let context = StreamingSheetContext(
            uses1904DateSystem: uses1904DateSystem,
            sharedStrings: sharedStrings,
            dateStyleFlags: dateStyleFlags
        )
        try rawXML.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            try WorksheetByteCursorScanner.scanSheet(bytes: bytes, context: context, body: body)
        }
    }

    /// Streams rows of the worksheet matching `sheetName`.
    public func forEachRow(
        named sheetName: String,
        _ body: (StreamingRow) throws -> Bool
    ) throws {
        guard let targetIndex = sheetNames.firstIndex(of: sheetName) else {
            throw OfficeError.missingRequiredPart("Worksheet named '\(sheetName)' not found")
        }
        try forEachRow(inSheet: targetIndex, body)
    }
}

// MARK: - Streaming Package Metadata Loader

private struct StreamingSheetContext: Sendable {
    let uses1904DateSystem: Bool
    let sharedStrings: [String]
    let dateStyleFlags: [Bool]
}

private struct LoadedStreamingMetadata: Sendable {
    let sheetNames: [String]
    let sheetPartPaths: [String]
    let uses1904DateSystem: Bool
    let sharedStrings: [String]
    let dateStyleFlags: [Bool]
}

private enum StreamingPackageMetadataLoader {
    private static let workbookPath = "/xl/workbook.xml"

    static func load(from package: OPCPackage, limits: SecurityLimits) throws(OfficeError) -> LoadedStreamingMetadata {
        guard let workbookDoc = try package.xmlPart(workbookPath, limits: limits) else {
            throw OfficeError.missingRequiredPart(workbookPath)
        }
        let relationships = package.relationships(for: workbookPath)
        var relTargetsById: [String: String] = [:]
        for rel in relationships where !rel.isExternal {
            relTargetsById[rel.id] = OPCPackage.resolveTarget(rel.target, relativeTo: workbookPath)
        }

        let workbookInfo = parseWorkbookRoot(workbookDoc.root, relTargetsById: relTargetsById)
        let sstPath = findPartPath(
            relationships: relationships,
            typeSuffix: "/sharedStrings",
            fallback: "/xl/sharedStrings.xml"
        )
        let stylesPath = findPartPath(
            relationships: relationships,
            typeSuffix: "/styles",
            fallback: "/xl/styles.xml"
        )

        let sharedStrings = try loadSharedStrings(from: package, path: sstPath, limits: limits)
        let dateStyleFlags = try loadDateStyleFlags(from: package, path: stylesPath, limits: limits)
        return LoadedStreamingMetadata(
            sheetNames: workbookInfo.names,
            sheetPartPaths: workbookInfo.paths,
            uses1904DateSystem: workbookInfo.uses1904,
            sharedStrings: sharedStrings,
            dateStyleFlags: dateStyleFlags
        )
    }

    private static func findPartPath(
        relationships: [OPCRelationship],
        typeSuffix: String,
        fallback: String
    ) -> String {
        for rel in relationships where !rel.isExternal && rel.type.hasSuffix(typeSuffix) {
            return OPCPackage.resolveTarget(rel.target, relativeTo: workbookPath)
        }
        return fallback
    }

    private static func parseWorkbookRoot(
        _ root: XMLElement,
        relTargetsById: [String: String]
    ) -> (names: [String], paths: [String], uses1904: Bool) {
        var uses1904 = false
        var names: [String] = []
        var paths: [String] = []

        for child in root.children {
            guard case .element(let element) = child else {
                continue
            }
            let tag = localTagName(element.name)
            if tag == "workbookPr" {
                if let dateAttr = element.attribute(localName: "date1904") {
                    uses1904 = dateAttr == "1" || dateAttr.lowercased() == "true"
                }
            } else if tag == "sheets" {
                var fallbackIndex = 1
                for sheetChild in element.children {
                    guard case .element(let sheetElem) = sheetChild, localTagName(sheetElem.name) == "sheet" else {
                        continue
                    }
                    let sheetName = sheetElem.attribute(localName: "name") ?? "Sheet\(fallbackIndex)"
                    let relId = sheetElem.attribute(localName: "id") ?? ""
                    let resolved = relTargetsById[relId] ?? "/xl/worksheets/sheet\(fallbackIndex).xml"
                    names.append(sheetName)
                    paths.append(resolved)
                    fallbackIndex += 1
                }
            }
        }
        return (names, paths, uses1904)
    }

    private static func loadSharedStrings(
        from package: OPCPackage,
        path: String,
        limits: SecurityLimits
    ) throws(OfficeError) -> [String] {
        guard package.hasPart(path), let sstDoc = try package.xmlPart(path, limits: limits) else {
            return []
        }
        var result: [String] = []
        for child in sstDoc.root.children {
            guard case .element(let itemElem) = child, localTagName(itemElem.name) == "si" else {
                continue
            }
            result.append(extractStructuredText(from: itemElem))
        }
        return result
    }

    private static func extractStructuredText(from itemElem: XMLElement) -> String {
        var buffer = ""
        for child in itemElem.children {
            guard case .element(let subElem) = child else {
                continue
            }
            let tag = localTagName(subElem.name)
            if tag == "t" {
                appendDirectText(of: subElem, into: &buffer)
            } else if tag == "r" {
                for runChild in subElem.children {
                    if case .element(let runSub) = runChild, localTagName(runSub.name) == "t" {
                        appendDirectText(of: runSub, into: &buffer)
                    }
                }
            }
        }
        return OOXMLXStringCodec.unescape(buffer)
    }

    private static func appendDirectText(of element: XMLElement, into output: inout String) {
        for child in element.children {
            if case .text(let chunk) = child {
                output.append(chunk)
            }
        }
    }

    private static func loadDateStyleFlags(
        from package: OPCPackage,
        path: String,
        limits: SecurityLimits
    ) throws(OfficeError) -> [Bool] {
        guard package.hasPart(path), let stylesDoc = try package.xmlPart(path, limits: limits) else {
            return []
        }
        var customFormats: [Int: String] = [:]
        var xfElements: [XMLElement] = []

        for child in stylesDoc.root.children {
            guard case .element(let section) = child else {
                continue
            }
            let sectionTag = localTagName(section.name)
            if sectionTag == "numFmts" {
                for fmtChild in section.children {
                    guard case .element(let fmtElem) = fmtChild, localTagName(fmtElem.name) == "numFmt" else {
                        continue
                    }
                    if let idStr = fmtElem.attribute(localName: "numFmtId"),
                       let fmtId = Int(idStr),
                       let code = fmtElem.attribute(localName: "formatCode") {
                        customFormats[fmtId] = code
                    }
                }
            } else if sectionTag == "cellXfs" {
                for xfChild in section.children {
                    if case .element(let xfElem) = xfChild, localTagName(xfElem.name) == "xf" {
                        xfElements.append(xfElem)
                    }
                }
            }
        }

        return xfElements.map { xfElem in
            guard let idText = xfElem.attribute(localName: "numFmtId"), let fmtId = Int(idText) else {
                return false
            }
            if isBuiltInDateFormatId(fmtId) {
                return true
            }
            if let formatCode = customFormats[fmtId] {
                return looksLikeDateFormatCode(formatCode)
            }
            return false
        }
    }

    private static func isBuiltInDateFormatId(_ fmtId: Int) -> Bool {
        (14...22).contains(fmtId) || (27...36).contains(fmtId) || (45...47).contains(fmtId) || (50...58).contains(fmtId)
    }

    private static func looksLikeDateFormatCode(_ rawCode: String) -> Bool {
        let primarySection = rawCode.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first ?? Substring(rawCode)
        var cleaned = ""
        var insideQuotes = false
        var insideBrackets = false
        var escapedNext = false

        for char in primarySection {
            if escapedNext {
                escapedNext = false
                continue
            }
            if char == "\\" {
                escapedNext = true
                continue
            }
            if char == "\"" {
                insideQuotes.toggle()
                continue
            }
            if insideQuotes {
                continue
            }
            if char == "[" {
                insideBrackets = true
                continue
            }
            if char == "]" {
                insideBrackets = false
                continue
            }
            if !insideBrackets {
                cleaned.append(char)
            }
        }

        let lower = cleaned.lowercased()
        let hasNumericToken = lower.contains("0") || lower.contains("#") || lower.contains("?")
        if hasNumericToken {
            return false
        }
        return lower.contains("y") || lower.contains("d") || lower.contains("h") || lower.contains("s")
    }

    private static func localTagName(_ qualifiedName: String) -> Substring {
        if let colonIndex = qualifiedName.firstIndex(of: ":") {
            return qualifiedName[qualifiedName.index(after: colonIndex)...]
        }
        return Substring(qualifiedName)
    }
}

// MARK: - OOXML ST_Xstring Codec & Zero-DOM Worksheet UTF-8 Byte Cursor

private enum OOXMLXStringCodec {
    private static let uppercaseHex: [UInt8] = Array("0123456789ABCDEF".utf8)

    static func unescape(_ input: String) -> String {
        guard input.contains("_x") || input.contains("_X") else {
            return input
        }
        let bytes = Array(input.utf8)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var index = 0

        while index < bytes.count {
            if let codeUnit = parseEscapeAt(bytes, index: index) {
                if (0xD800...0xDBFF).contains(codeUnit),
                   let lowSurrogate = parseEscapeAt(bytes, index: index + 7),
                   (0xDC00...0xDFFF).contains(lowSurrogate) {
                    let highOffset = UInt32(codeUnit - 0xD800) << 10
                    let lowOffset = UInt32(lowSurrogate - 0xDC00)
                    let scalarValue = 0x10000 + highOffset + lowOffset
                    appendScalarBytes(scalarValue, into: &output)
                    index += 14
                    continue
                }
                appendScalarBytes(UInt32(codeUnit), into: &output)
                index += 7
            } else {
                output.append(bytes[index])
                index += 1
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    static func needsXMLSpacePreserve(_ text: String) -> Bool {
        guard let firstByte = text.utf8.first, let lastByte = text.utf8.last else {
            return false
        }
        if firstByte == 0x20 || lastByte == 0x20 {
            return true
        }
        for byte in text.utf8 {
            if byte == 0x09 || byte == 0x0A || byte == 0x0D {
                return true
            }
        }
        return false
    }

    static func appendEscapedXMLText(_ text: String, into buffer: inout [UInt8]) {
        let bytes = Array(text.utf8)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case 0x26:
                buffer.append(contentsOf: [0x26, 0x61, 0x6D, 0x70, 0x3B]) // &amp;
            case 0x3C:
                buffer.append(contentsOf: [0x26, 0x6C, 0x74, 0x3B]) // &lt;
            case 0x3E:
                buffer.append(contentsOf: [0x26, 0x67, 0x74, 0x3B]) // &gt;
            case 0x09, 0x0A, 0x0D:
                buffer.append(byte)
            case 0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F:
                appendXStringControlEscape(byte, into: &buffer)
            case 0x5F:
                if isLiteralXStringEscape(bytes, at: index) {
                    buffer.append(contentsOf: [0x5F, 0x78, 0x30, 0x30, 0x35, 0x46, 0x5F]) // _x005F_
                } else {
                    buffer.append(0x5F)
                }
            default:
                buffer.append(byte)
            }
            index += 1
        }
    }

    static func appendEscapedXMLAttribute(_ text: String, into buffer: inout [UInt8]) {
        for byte in text.utf8 {
            switch byte {
            case 0x26:
                buffer.append(contentsOf: [0x26, 0x61, 0x6D, 0x70, 0x3B]) // &amp;
            case 0x3C:
                buffer.append(contentsOf: [0x26, 0x6C, 0x74, 0x3B]) // &lt;
            case 0x3E:
                buffer.append(contentsOf: [0x26, 0x67, 0x74, 0x3B]) // &gt;
            case 0x22:
                buffer.append(contentsOf: [0x26, 0x71, 0x75, 0x6F, 0x74, 0x3B]) // &quot;
            case 0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F:
                appendXStringControlEscape(byte, into: &buffer)
            default:
                buffer.append(byte)
            }
        }
    }

    private static func appendXStringControlEscape(_ byte: UInt8, into buffer: inout [UInt8]) {
        let highNibble = uppercaseHex[Int(byte >> 4)]
        let lowNibble = uppercaseHex[Int(byte & 0x0F)]
        buffer.append(contentsOf: [0x5F, 0x78, 0x30, 0x30, highNibble, lowNibble, 0x5F])
    }

    private static func isLiteralXStringEscape(_ bytes: [UInt8], at index: Int) -> Bool {
        guard index + 6 < bytes.count else {
            return false
        }
        guard bytes[index] == 0x5F, bytes[index + 1] == 0x78 || bytes[index + 1] == 0x58, bytes[index + 6] == 0x5F else {
            return false
        }
        return hexValue(bytes[index + 2]) != nil
            && hexValue(bytes[index + 3]) != nil
            && hexValue(bytes[index + 4]) != nil
            && hexValue(bytes[index + 5]) != nil
    }

    private static func parseEscapeAt(_ bytes: [UInt8], index: Int) -> UInt16? {
        guard index + 6 < bytes.count else {
            return nil
        }
        guard bytes[index] == 0x5F, bytes[index + 1] == 0x78 || bytes[index + 1] == 0x58, bytes[index + 6] == 0x5F else {
            return nil
        }
        guard
            let nib0 = hexValue(bytes[index + 2]),
            let nib1 = hexValue(bytes[index + 3]),
            let nib2 = hexValue(bytes[index + 4]),
            let nib3 = hexValue(bytes[index + 5])
        else {
            return nil
        }
        return (nib0 << 12) | (nib1 << 8) | (nib2 << 4) | nib3
    }

    private static func hexValue(_ byte: UInt8) -> UInt16? {
        switch byte {
        case 0x30...0x39:
            return UInt16(byte - 0x30)
        case 0x41...0x46:
            return UInt16(byte - 0x41 + 10)
        case 0x61...0x66:
            return UInt16(byte - 0x61 + 10)
        default:
            return nil
        }
    }

    private static func appendScalarBytes(_ scalarValue: UInt32, into output: inout [UInt8]) {
        if let scalar = UnicodeScalar(scalarValue) {
            for utf8Byte in String(scalar).utf8 {
                output.append(utf8Byte)
            }
        } else {
            output.append(contentsOf: [0xEF, 0xBF, 0xBD])
        }
    }
}

// MARK: - XML Byte Slice Decoder

private enum XMLByteSliceDecoder {
    static func decodeEntities(
        _ bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>,
        unescapeXString: Bool
    ) -> String {
        guard !range.isEmpty else {
            return ""
        }
        var hasAmpersand = false
        for pos in range where bytes[pos] == 0x26 {
            hasAmpersand = true
            break
        }

        let rawString: String
        if !hasAmpersand {
            let slice = UnsafeBufferPointer(rebasing: bytes[range])
            rawString = String(decoding: slice, as: UTF8.self)
        } else {
            rawString = decodeEntitiesSlow(bytes, range: range)
        }
        return unescapeXString ? OOXMLXStringCodec.unescape(rawString) : rawString
    }

    private static func decodeEntitiesSlow(
        _ bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>
    ) -> String {
        var decoded: [UInt8] = []
        decoded.reserveCapacity(range.count)
        var cursor = range.lowerBound

        while cursor < range.upperBound {
            if bytes[cursor] == 0x26,
               let semiPos = findSemicolon(bytes, from: cursor + 1, limit: min(range.upperBound, cursor + 12)) {
                if appendResolvedEntity(bytes, entityRange: (cursor + 1)..<semiPos, into: &decoded) {
                    cursor = semiPos + 1
                    continue
                }
            }
            decoded.append(bytes[cursor])
            cursor += 1
        }
        return String(decoding: decoded, as: UTF8.self)
    }

    private static func findSemicolon(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        limit: Int
    ) -> Int? {
        var pos = start
        while pos < limit {
            if bytes[pos] == 0x3B {
                return pos
            }
            pos += 1
        }
        return nil
    }

    private static func appendResolvedEntity(
        _ bytes: UnsafeBufferPointer<UInt8>,
        entityRange: Range<Int>,
        into output: inout [UInt8]
    ) -> Bool {
        let len = entityRange.count
        let start = entityRange.lowerBound
        if len == 2, bytes[start] == 0x6C, bytes[start + 1] == 0x74 {
            output.append(0x3C) // lt
            return true
        }
        if len == 2, bytes[start] == 0x67, bytes[start + 1] == 0x74 {
            output.append(0x3E) // gt
            return true
        }
        if len == 3, bytes[start] == 0x61, bytes[start + 1] == 0x6D, bytes[start + 2] == 0x70 {
            output.append(0x26) // amp
            return true
        }
        if len == 4, bytes[start] == 0x71, bytes[start + 1] == 0x75, bytes[start + 2] == 0x6F, bytes[start + 3] == 0x74 {
            output.append(0x22) // quot
            return true
        }
        if len == 4, bytes[start] == 0x61, bytes[start + 1] == 0x70, bytes[start + 2] == 0x6F, bytes[start + 3] == 0x73 {
            output.append(0x27) // apos
            return true
        }
        if len >= 2, bytes[start] == 0x23 {
            return appendNumericCharacterReference(bytes, range: (start + 1)..<entityRange.upperBound, into: &output)
        }
        return false
    }

    private static func appendNumericCharacterReference(
        _ bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>,
        into output: inout [UInt8]
    ) -> Bool {
        guard !range.isEmpty else {
            return false
        }
        var pos = range.lowerBound
        var codePoint: UInt32 = 0
        if bytes[pos] == 0x78 || bytes[pos] == 0x58 {
            pos += 1
            guard pos < range.upperBound else {
                return false
            }
            while pos < range.upperBound {
                let byte = bytes[pos]
                let digit: UInt32
                if byte >= 0x30, byte <= 0x39 {
                    digit = UInt32(byte - 0x30)
                } else if byte >= 0x41, byte <= 0x46 {
                    digit = UInt32(byte - 0x41 + 10)
                } else if byte >= 0x61, byte <= 0x66 {
                    digit = UInt32(byte - 0x61 + 10)
                } else {
                    return false
                }
                codePoint = (codePoint << 4) | digit
                if codePoint > 0x10FFFF {
                    return false
                }
                pos += 1
            }
        } else {
            while pos < range.upperBound {
                let byte = bytes[pos]
                guard byte >= 0x30, byte <= 0x39 else {
                    return false
                }
                codePoint = codePoint * 10 + UInt32(byte - 0x30)
                if codePoint > 0x10FFFF {
                    return false
                }
                pos += 1
            }
        }
        guard let scalar = UnicodeScalar(codePoint) else {
            return false
        }
        for utf8Byte in String(scalar).utf8 {
            output.append(utf8Byte)
        }
        return true
    }

    static func parsePositiveInt(_ bytes: UnsafeBufferPointer<UInt8>, range: Range<Int>) -> Int? {
        guard !range.isEmpty else {
            return nil
        }
        var value = 0
        for pos in range {
            let byte = bytes[pos]
            guard byte >= 0x30, byte <= 0x39 else {
                return nil
            }
            if value > 100_000_000 {
                return nil
            }
            value = value * 10 + Int(byte - 0x30)
        }
        return value
    }

    static func parseColumnFromA1Ref(_ bytes: UnsafeBufferPointer<UInt8>, range: Range<Int>) -> Int? {
        var col = 0
        var pos = range.lowerBound
        while pos < range.upperBound {
            let byte = bytes[pos]
            if byte == 0x24 {
                pos += 1
                continue
            }
            if byte >= 0x41, byte <= 0x5A {
                col = col * 26 + Int(byte - 0x41) + 1
            } else if byte >= 0x61, byte <= 0x7A {
                col = col * 26 + Int(byte - 0x61) + 1
            } else {
                break
            }
            if col > 16_384 {
                return nil
            }
            pos += 1
        }
        return col > 0 ? col : nil
    }
}

// MARK: - Worksheet Zero-DOM UTF-8 Byte Cursor Scanner

private enum RawCellTypeTag: Sendable {
    case number
    case sharedString
    case inlineString
    case formulaString
    case boolean
    case error
    case isoDate
}

private struct ParsedCellHeader: Sendable {
    var column: Int
    var cellType: RawCellTypeTag
    var styleIndex: Int?
    var isSelfClosing: Bool
}

private enum WorksheetByteCursorScanner {
    static func scanSheet(
        bytes: UnsafeBufferPointer<UInt8>,
        context: StreamingSheetContext,
        body: (StreamingRow) throws -> Bool
    ) throws {
        let count = bytes.count
        guard let sheetDataStart = locateSheetDataBody(bytes, count: count) else {
            return
        }

        var cursor = sheetDataStart
        var lastRowIndex = 0

        while cursor < count {
            guard let ltPos = findByte(0x3C, in: bytes, from: cursor, limit: count) else {
                break
            }
            if let skipped = skipSpecialConstruct(bytes, at: ltPos, limit: count) {
                cursor = skipped
                continue
            }
            if bytes[ltPos + 1] == 0x2F {
                let closeTag = parseLocalTagSlice(bytes, from: ltPos + 2, limit: count)
                if sliceEqualsASCII(bytes, range: closeTag.range, ascii: "sheetData") {
                    break
                }
                cursor = findTagEnd(bytes, from: closeTag.afterName, limit: count)
                continue
            }

            let openTag = parseLocalTagSlice(bytes, from: ltPos + 1, limit: count)
            if sliceEqualsASCII(bytes, range: openTag.range, ascii: "row") {
                let rowResult = parseRowElement(
                    bytes,
                    attrStart: openTag.afterName,
                    limit: count,
                    fallbackRowIndex: lastRowIndex + 1,
                    context: context
                )
                lastRowIndex = rowResult.row.rowIndex
                cursor = rowResult.nextCursor
                let keepGoing = try body(rowResult.row)
                if !keepGoing {
                    return
                }
            } else {
                cursor = findTagEnd(bytes, from: openTag.afterName, limit: count)
            }
        }
    }

    private static func locateSheetDataBody(_ bytes: UnsafeBufferPointer<UInt8>, count: Int) -> Int? {
        var cursor = 0
        while cursor < count {
            guard let ltPos = findByte(0x3C, in: bytes, from: cursor, limit: count) else {
                return nil
            }
            if let skipped = skipSpecialConstruct(bytes, at: ltPos, limit: count) {
                cursor = skipped
                continue
            }
            if ltPos + 1 < count, bytes[ltPos + 1] == 0x2F {
                cursor = findTagEnd(bytes, from: ltPos + 2, limit: count)
                continue
            }
            let tag = parseLocalTagSlice(bytes, from: ltPos + 1, limit: count)
            if sliceEqualsASCII(bytes, range: tag.range, ascii: "sheetData") {
                let headerEnd = scanTagHeaderEnd(bytes, from: tag.afterName, limit: count)
                return headerEnd.isSelfClosing ? nil : headerEnd.afterGt
            }
            cursor = findTagEnd(bytes, from: tag.afterName, limit: count)
        }
        return nil
    }

    private static func parseRowElement(
        _ bytes: UnsafeBufferPointer<UInt8>,
        attrStart: Int,
        limit: Int,
        fallbackRowIndex: Int,
        context: StreamingSheetContext
    ) -> (row: StreamingRow, nextCursor: Int) {
        var rowIndex = fallbackRowIndex
        let headerEnd = scanAttributes(bytes, from: attrStart, limit: limit) { nameRange, valRange in
            if sliceEqualsASCII(bytes, range: nameRange, ascii: "r"),
               let parsedRow = XMLByteSliceDecoder.parsePositiveInt(bytes, range: valRange),
               parsedRow > 0 {
                rowIndex = parsedRow
            }
        }
        if headerEnd.isSelfClosing {
            return (StreamingRow(rowIndex: rowIndex, cells: []), headerEnd.afterGt)
        }

        var cells: [(column: Int, value: CellValue, formula: String?)] = []
        var cursor = headerEnd.afterGt
        var lastColumn = 0

        while cursor < limit {
            guard let ltPos = findByte(0x3C, in: bytes, from: cursor, limit: limit) else {
                cursor = limit
                break
            }
            if let skipped = skipSpecialConstruct(bytes, at: ltPos, limit: limit) {
                cursor = skipped
                continue
            }
            if ltPos + 1 < limit, bytes[ltPos + 1] == 0x2F {
                let closeTag = parseLocalTagSlice(bytes, from: ltPos + 2, limit: limit)
                cursor = findTagEnd(bytes, from: closeTag.afterName, limit: limit)
                if sliceEqualsASCII(bytes, range: closeTag.range, ascii: "row") {
                    break
                }
                continue
            }
            let tag = parseLocalTagSlice(bytes, from: ltPos + 1, limit: limit)
            if sliceEqualsASCII(bytes, range: tag.range, ascii: "c") {
                let cellOutcome = parseCellElement(
                    bytes,
                    attrStart: tag.afterName,
                    limit: limit,
                    fallbackColumn: lastColumn + 1,
                    context: context
                )
                lastColumn = cellOutcome.resolvedColumn
                cursor = cellOutcome.nextCursor
                if let entry = cellOutcome.entry {
                    cells.append(entry)
                }
            } else {
                cursor = findTagEnd(bytes, from: tag.afterName, limit: limit)
            }
        }
        return (StreamingRow(rowIndex: rowIndex, cells: cells), cursor)
    }

    private static func parseCellElement(
        _ bytes: UnsafeBufferPointer<UInt8>,
        attrStart: Int,
        limit: Int,
        fallbackColumn: Int,
        context: StreamingSheetContext
    ) -> (resolvedColumn: Int, entry: (column: Int, value: CellValue, formula: String?)?, nextCursor: Int) {
        var header = ParsedCellHeader(column: fallbackColumn, cellType: .number, styleIndex: nil, isSelfClosing: false)
        let headerEnd = scanAttributes(bytes, from: attrStart, limit: limit) { nameRange, valRange in
            if sliceEqualsASCII(bytes, range: nameRange, ascii: "r") {
                if let parsedCol = XMLByteSliceDecoder.parseColumnFromA1Ref(bytes, range: valRange) {
                    header.column = parsedCol
                }
            } else if sliceEqualsASCII(bytes, range: nameRange, ascii: "t") {
                header.cellType = parseCellTypeAttribute(bytes, range: valRange)
            } else if sliceEqualsASCII(bytes, range: nameRange, ascii: "s") {
                header.styleIndex = XMLByteSliceDecoder.parsePositiveInt(bytes, range: valRange)
            }
        }
        header.isSelfClosing = headerEnd.isSelfClosing
        if header.isSelfClosing {
            return (header.column, nil, headerEnd.afterGt)
        }

        let bodyOutcome = scanCellChildren(bytes, from: headerEnd.afterGt, limit: limit)
        let materialized = materializeCellEntry(header: header, children: bodyOutcome, context: context)
        return (header.column, materialized, bodyOutcome.nextCursor)
    }

    private static func parseCellTypeAttribute(_ bytes: UnsafeBufferPointer<UInt8>, range: Range<Int>) -> RawCellTypeTag {
        if sliceEqualsASCII(bytes, range: range, ascii: "s") {
            return .sharedString
        }
        if sliceEqualsASCII(bytes, range: range, ascii: "inlineStr") {
            return .inlineString
        }
        if sliceEqualsASCII(bytes, range: range, ascii: "str") {
            return .formulaString
        }
        if sliceEqualsASCII(bytes, range: range, ascii: "b") {
            return .boolean
        }
        if sliceEqualsASCII(bytes, range: range, ascii: "e") {
            return .error
        }
        if sliceEqualsASCII(bytes, range: range, ascii: "d") {
            return .isoDate
        }
        return .number
    }

    private struct ScannedCellChildren: Sendable {
        var rawValue: String?
        var formula: String?
        var inlineText: String?
        var nextCursor: Int
    }

    private static func scanCellChildren(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        limit: Int
    ) -> ScannedCellChildren {
        var result = ScannedCellChildren(rawValue: nil, formula: nil, inlineText: nil, nextCursor: start)
        var cursor = start

        while cursor < limit {
            guard let ltPos = findByte(0x3C, in: bytes, from: cursor, limit: limit) else {
                result.nextCursor = limit
                return result
            }
            if let skipped = skipSpecialConstruct(bytes, at: ltPos, limit: limit) {
                cursor = skipped
                continue
            }
            if ltPos + 1 < limit, bytes[ltPos + 1] == 0x2F {
                let closeTag = parseLocalTagSlice(bytes, from: ltPos + 2, limit: limit)
                cursor = findTagEnd(bytes, from: closeTag.afterName, limit: limit)
                if sliceEqualsASCII(bytes, range: closeTag.range, ascii: "c") {
                    result.nextCursor = cursor
                    return result
                }
                continue
            }

            let childTag = parseLocalTagSlice(bytes, from: ltPos + 1, limit: limit)
            let headerEnd = scanTagHeaderEnd(bytes, from: childTag.afterName, limit: limit)
            if headerEnd.isSelfClosing {
                cursor = headerEnd.afterGt
                continue
            }

            if sliceEqualsASCII(bytes, range: childTag.range, ascii: "v") {
                let textEnd = scanSimpleElementText(bytes, from: headerEnd.afterGt, closeAscii: "v", limit: limit)
                result.rawValue = XMLByteSliceDecoder.decodeEntities(bytes, range: textEnd.textRange, unescapeXString: true)
                cursor = textEnd.nextCursor
            } else if sliceEqualsASCII(bytes, range: childTag.range, ascii: "f") {
                let textEnd = scanSimpleElementText(bytes, from: headerEnd.afterGt, closeAscii: "f", limit: limit)
                if !textEnd.textRange.isEmpty {
                    result.formula = XMLByteSliceDecoder.decodeEntities(bytes, range: textEnd.textRange, unescapeXString: false)
                }
                cursor = textEnd.nextCursor
            } else if sliceEqualsASCII(bytes, range: childTag.range, ascii: "is") {
                var assembled = ""
                cursor = scanInlineStringContainer(bytes, from: headerEnd.afterGt, limit: limit, into: &assembled)
                result.inlineText = assembled
            } else {
                cursor = headerEnd.afterGt
            }
        }
        result.nextCursor = limit
        return result
    }

    private static func materializeCellEntry(
        header: ParsedCellHeader,
        children: ScannedCellChildren,
        context: StreamingSheetContext
    ) -> (column: Int, value: CellValue, formula: String?)? {
        let resolvedValue = resolveCellValue(header: header, children: children, context: context)
        if let value = resolvedValue {
            return (header.column, value, children.formula)
        }
        if let formula = children.formula {
            return (header.column, .blank, formula)
        }
        return nil
    }

    private static func resolveCellValue(
        header: ParsedCellHeader,
        children: ScannedCellChildren,
        context: StreamingSheetContext
    ) -> CellValue? {
        switch header.cellType {
        case .inlineString:
            if let inlineText = children.inlineText {
                return .text(inlineText)
            }
            return children.rawValue.map(CellValue.text)
        case .sharedString:
            guard let raw = children.rawValue,
                  let sstIndex = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                  context.sharedStrings.indices.contains(sstIndex) else {
                return children.rawValue.map(CellValue.text)
            }
            return .text(context.sharedStrings[sstIndex])
        case .formulaString:
            return children.rawValue.map(CellValue.text)
        case .boolean:
            guard let raw = children.rawValue else {
                return nil
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return .boolean(trimmed == "1" || trimmed.lowercased() == "true")
        case .error:
            return children.rawValue.map(CellValue.error)
        case .isoDate:
            guard let raw = children.rawValue else {
                return nil
            }
            if let parsedDate = StreamingDateCodec.parseISO8601(raw.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return .date(parsedDate)
            }
            return .text(raw)
        case .number:
            guard let raw = children.rawValue else {
                return nil
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let numeric = Double(trimmed), numeric.isFinite else {
                return trimmed.isEmpty ? nil : .text(raw)
            }
            if let styleIdx = header.styleIndex,
               context.dateStyleFlags.indices.contains(styleIdx),
               context.dateStyleFlags[styleIdx] {
                return .date(StreamingDateCodec.date(fromExcelSerial: numeric, uses1904DateSystem: context.uses1904DateSystem))
            }
            return .number(numeric)
        }
    }
}

// MARK: - Low-Level UTF-8 XML Cursor Primitives

private extension WorksheetByteCursorScanner {
    static func scanSimpleElementText(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        closeAscii: StaticString,
        limit: Int
    ) -> (textRange: Range<Int>, nextCursor: Int) {
        var cursor = start
        while cursor < limit {
            guard let ltPos = findByte(0x3C, in: bytes, from: cursor, limit: limit) else {
                return (start..<limit, limit)
            }
            if let skipped = skipSpecialConstruct(bytes, at: ltPos, limit: limit) {
                cursor = skipped
                continue
            }
            if ltPos + 1 < limit, bytes[ltPos + 1] == 0x2F {
                let closeTag = parseLocalTagSlice(bytes, from: ltPos + 2, limit: limit)
                let afterClose = findTagEnd(bytes, from: closeTag.afterName, limit: limit)
                if sliceEqualsASCII(bytes, range: closeTag.range, ascii: closeAscii) {
                    return (start..<ltPos, afterClose)
                }
                cursor = afterClose
            } else {
                cursor = findTagEnd(bytes, from: ltPos + 1, limit: limit)
            }
        }
        return (start..<limit, limit)
    }

    static func scanInlineStringContainer(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        limit: Int,
        into output: inout String
    ) -> Int {
        var cursor = start
        while cursor < limit {
            guard let ltPos = findByte(0x3C, in: bytes, from: cursor, limit: limit) else {
                return limit
            }
            if let skipped = skipSpecialConstruct(bytes, at: ltPos, limit: limit) {
                cursor = skipped
                continue
            }
            if ltPos + 1 < limit, bytes[ltPos + 1] == 0x2F {
                let closeTag = parseLocalTagSlice(bytes, from: ltPos + 2, limit: limit)
                cursor = findTagEnd(bytes, from: closeTag.afterName, limit: limit)
                if sliceEqualsASCII(bytes, range: closeTag.range, ascii: "is") {
                    return cursor
                }
                continue
            }
            let tag = parseLocalTagSlice(bytes, from: ltPos + 1, limit: limit)
            let headerEnd = scanTagHeaderEnd(bytes, from: tag.afterName, limit: limit)
            if headerEnd.isSelfClosing {
                cursor = headerEnd.afterGt
                continue
            }
            if sliceEqualsASCII(bytes, range: tag.range, ascii: "t") {
                let textOutcome = scanSimpleElementText(bytes, from: headerEnd.afterGt, closeAscii: "t", limit: limit)
                output.append(XMLByteSliceDecoder.decodeEntities(bytes, range: textOutcome.textRange, unescapeXString: true))
                cursor = textOutcome.nextCursor
            } else {
                cursor = headerEnd.afterGt
            }
        }
        return limit
    }

    static func findByte(
        _ target: UInt8,
        in bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        limit: Int
    ) -> Int? {
        var pos = start
        while pos < limit {
            if bytes[pos] == target {
                return pos
            }
            pos += 1
        }
        return nil
    }

    static func skipSpecialConstruct(
        _ bytes: UnsafeBufferPointer<UInt8>,
        at ltPos: Int,
        limit: Int
    ) -> Int? {
        guard ltPos + 1 < limit else {
            return limit
        }
        let second = bytes[ltPos + 1]
        if second == 0x3F {
            var pos = ltPos + 2
            while pos + 1 < limit {
                if bytes[pos] == 0x3F, bytes[pos + 1] == 0x3E {
                    return pos + 2
                }
                pos += 1
            }
            return limit
        }
        guard second == 0x21 else {
            return nil
        }
        if ltPos + 3 < limit, bytes[ltPos + 2] == 0x2D, bytes[ltPos + 3] == 0x2D {
            var pos = ltPos + 4
            while pos + 2 < limit {
                if bytes[pos] == 0x2D, bytes[pos + 1] == 0x2D, bytes[pos + 2] == 0x3E {
                    return pos + 3
                }
                pos += 1
            }
            return limit
        }
        if ltPos + 8 < limit,
           bytes[ltPos + 2] == 0x5B,
           bytes[ltPos + 3] == 0x43,
           bytes[ltPos + 4] == 0x44,
           bytes[ltPos + 5] == 0x41,
           bytes[ltPos + 6] == 0x54,
           bytes[ltPos + 7] == 0x41,
           bytes[ltPos + 8] == 0x5B {
            var pos = ltPos + 9
            while pos + 2 < limit {
                if bytes[pos] == 0x5D, bytes[pos + 1] == 0x5D, bytes[pos + 2] == 0x3E {
                    return pos + 3
                }
                pos += 1
            }
            return limit
        }
        return findTagEnd(bytes, from: ltPos + 2, limit: limit)
    }

    static func parseLocalTagSlice(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        limit: Int
    ) -> (range: Range<Int>, afterName: Int) {
        var pos = start
        var localStart = start
        while pos < limit {
            let byte = bytes[pos]
            if isXMLWhitespace(byte) || byte == 0x3E || byte == 0x2F {
                break
            }
            if byte == 0x3A {
                localStart = pos + 1
            }
            pos += 1
        }
        return (localStart..<pos, pos)
    }

    static func scanTagHeaderEnd(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        limit: Int
    ) -> (isSelfClosing: Bool, afterGt: Int) {
        var pos = start
        var activeQuote: UInt8 = 0
        var prevNonSpace: UInt8 = 0
        while pos < limit {
            let byte = bytes[pos]
            if activeQuote != 0 {
                if byte == activeQuote {
                    activeQuote = 0
                }
            } else if byte == 0x22 || byte == 0x27 {
                activeQuote = byte
                prevNonSpace = byte
            } else if byte == 0x3E {
                return (prevNonSpace == 0x2F, pos + 1)
            } else if !isXMLWhitespace(byte) {
                prevNonSpace = byte
            }
            pos += 1
        }
        return (false, limit)
    }

    static func findTagEnd(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        limit: Int
    ) -> Int {
        scanTagHeaderEnd(bytes, from: start, limit: limit).afterGt
    }

    static func scanAttributes(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        limit: Int,
        onAttribute: (Range<Int>, Range<Int>) -> Void
    ) -> (isSelfClosing: Bool, afterGt: Int) {
        var pos = start
        var isSelfClosing = false
        while pos < limit {
            while pos < limit, isXMLWhitespace(bytes[pos]) {
                pos += 1
            }
            guard pos < limit else {
                break
            }
            if bytes[pos] == 0x3E {
                return (isSelfClosing, pos + 1)
            }
            if bytes[pos] == 0x2F {
                isSelfClosing = true
                pos += 1
                continue
            }

            var localNameStart = pos
            while pos < limit {
                let byte = bytes[pos]
                if isXMLWhitespace(byte) || byte == 0x3D || byte == 0x3E || byte == 0x2F {
                    break
                }
                if byte == 0x3A {
                    localNameStart = pos + 1
                }
                pos += 1
            }
            let nameRange = localNameStart..<pos
            while pos < limit, isXMLWhitespace(bytes[pos]) {
                pos += 1
            }
            guard pos < limit, bytes[pos] == 0x3D else {
                continue
            }
            pos += 1
            while pos < limit, isXMLWhitespace(bytes[pos]) {
                pos += 1
            }
            guard pos < limit else {
                break
            }
            let quote = bytes[pos]
            if quote == 0x22 || quote == 0x27 {
                pos += 1
                let valStart = pos
                while pos < limit, bytes[pos] != quote {
                    pos += 1
                }
                onAttribute(nameRange, valStart..<pos)
                if pos < limit {
                    pos += 1
                }
            }
        }
        return (isSelfClosing, limit)
    }

    static func sliceEqualsASCII(
        _ bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>,
        ascii: StaticString
    ) -> Bool {
        guard range.count == ascii.utf8CodeUnitCount else {
            return false
        }
        return ascii.withUTF8Buffer { target in
            var offset = 0
            while offset < range.count {
                if bytes[range.lowerBound + offset] != target[offset] {
                    return false
                }
                offset += 1
            }
            return true
        }
    }

    static func isXMLWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }
}

// MARK: - Incremental CRC-32, Raw DEFLATE & O(1)-Memory Streaming XLSX Writer

private struct IncrementalCRC32: Sendable {
    private static let lookupTable: [UInt32] = (0..<256).map { entry -> UInt32 in
        var value = UInt32(entry)
        for _ in 0..<8 {
            value = (value & 1) != 0 ? (value >> 1) ^ 0xEDB8_8320 : (value >> 1)
        }
        return value
    }

    private var state: UInt32 = 0xFFFF_FFFF

    var checksum: UInt32 {
        state ^ 0xFFFF_FFFF
    }

    mutating func update(_ bytes: [UInt8]) {
        var current = state
        for byte in bytes {
            let tableIndex = Int((current ^ UInt32(byte)) & 0xFF)
            current = (current >> 8) ^ Self.lookupTable[tableIndex]
        }
        state = current
    }
}

private struct IncrementalRawDeflater {
    private static let windowCapacity = 65_536
    private static let lookbackDistance = 32_768
    private static let hashSize = 32_768
    private static let hashMask = 32_767
    private static let lengthBases = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27,
        31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
    ]
    private static let lengthExtra = [
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2,
        2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
    ]
    private static let distanceBases = [
        1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129,
        193, 257, 385, 513, 769, 1_025, 1_537, 2_049, 3_073, 4_097,
        6_145, 8_193, 12_289, 16_385, 24_577
    ]
    private static let distanceExtra = [
        0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6,
        6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
    ]

    private var window: [UInt8] = []
    private var cursor: Int = 0
    private var head: [Int] = Array(repeating: -1, count: hashSize)
    private var prev: [Int] = Array(repeating: -1, count: windowCapacity)
    private var bitAccumulator: UInt32 = 0
    private var bitCount: Int = 0
    private var outBytes: [UInt8] = []
    private var wroteHeader = false

    init() {
        window.reserveCapacity(Self.windowCapacity)
        outBytes.reserveCapacity(32_768)
    }

    mutating func compress(_ chunk: [UInt8], emit: (Data) throws -> Void) throws {
        ensureHeader()
        var offset = 0
        while offset < chunk.count {
            if window.count == Self.windowCapacity {
                try drainCompressibleLookahead(keepTail: 258, emit: emit)
                slideWindowIfNeeded()
            }
            let space = Self.windowCapacity - window.count
            let take = min(space, chunk.count - offset)
            window.append(contentsOf: chunk[offset..<(offset + take)])
            offset += take
            if window.count - cursor >= 16_384 {
                try drainCompressibleLookahead(keepTail: 258, emit: emit)
            }
        }
    }

    mutating func finish(emit: (Data) throws -> Void) throws {
        ensureHeader()
        try drainCompressibleLookahead(keepTail: 0, emit: emit)
        writeFixedLiteralOrLength(256)
        if bitCount > 0 {
            outBytes.append(UInt8(bitAccumulator & 0xFF))
            bitAccumulator = 0
            bitCount = 0
        }
        if !outBytes.isEmpty {
            try emit(Data(outBytes))
            outBytes.removeAll(keepingCapacity: true)
        }
    }

    private mutating func ensureHeader() {
        if !wroteHeader {
            writeBitsLSB(0b011, count: 3)
            wroteHeader = true
        }
    }

    private mutating func slideWindowIfNeeded() {
        guard cursor >= Self.lookbackDistance else {
            return
        }
        window.removeFirst(Self.lookbackDistance)
        cursor -= Self.lookbackDistance
        for idx in 0..<Self.hashSize {
            head[idx] = head[idx] >= Self.lookbackDistance ? head[idx] - Self.lookbackDistance : -1
        }
        for idx in 0..<Self.lookbackDistance {
            let shifted = prev[idx + Self.lookbackDistance]
            prev[idx] = shifted >= Self.lookbackDistance ? shifted - Self.lookbackDistance : -1
        }
        for idx in Self.lookbackDistance..<Self.windowCapacity {
            prev[idx] = -1
        }
    }

    private mutating func drainCompressibleLookahead(keepTail: Int, emit: (Data) throws -> Void) throws {
        let endLimit = window.count - keepTail
        while cursor < endLimit {
            let maxLen = min(258, window.count - cursor)
            if maxLen >= 3, let match = findLongestMatch(at: cursor, maxLength: maxLen) {
                emitLengthDistance(length: match.length, distance: match.distance)
                let stepEnd = min(cursor + match.length, window.count - 2)
                var pos = cursor
                while pos < stepEnd {
                    insertHash(at: pos)
                    pos += 1
                }
                cursor += match.length
            } else {
                if cursor + 2 < window.count {
                    insertHash(at: cursor)
                }
                writeFixedLiteralOrLength(Int(window[cursor]))
                cursor += 1
            }
            if outBytes.count >= 32_768 {
                try emit(Data(outBytes))
                outBytes.removeAll(keepingCapacity: true)
            }
        }
    }

    private mutating func insertHash(at pos: Int) {
        let hash = ((Int(window[pos]) << 10) ^ (Int(window[pos + 1]) << 5) ^ Int(window[pos + 2])) & Self.hashMask
        prev[pos] = head[hash]
        head[hash] = pos
    }

    private mutating func findLongestMatch(at pos: Int, maxLength: Int) -> (length: Int, distance: Int)? {
        let hash = ((Int(window[pos]) << 10) ^ (Int(window[pos + 1]) << 5) ^ Int(window[pos + 2])) & Self.hashMask
        var candidate = head[hash]
        let minCandidate = max(0, pos - Self.lookbackDistance)
        var bestLength = 2
        var bestDistance = 0
        var chainRemaining = 20

        while candidate >= minCandidate, chainRemaining > 0 {
            if window[candidate + bestLength] == window[pos + bestLength] {
                var len = 0
                while len < maxLength, window[candidate + len] == window[pos + len] {
                    len += 1
                }
                if len > bestLength {
                    bestLength = len
                    bestDistance = pos - candidate
                    if len == maxLength {
                        break
                    }
                }
            }
            candidate = prev[candidate]
            chainRemaining -= 1
        }
        return bestLength >= 3 ? (bestLength, bestDistance) : nil
    }

    private mutating func emitLengthDistance(length: Int, distance: Int) {
        var lenIdx = Self.lengthBases.count - 1
        while lenIdx > 0, Self.lengthBases[lenIdx] > length {
            lenIdx -= 1
        }
        writeFixedLiteralOrLength(257 + lenIdx)
        let lenExtraBits = Self.lengthExtra[lenIdx]
        if lenExtraBits > 0 {
            writeBitsLSB(UInt32(length - Self.lengthBases[lenIdx]), count: lenExtraBits)
        }

        var distIdx = Self.distanceBases.count - 1
        while distIdx > 0, Self.distanceBases[distIdx] > distance {
            distIdx -= 1
        }
        writeBitsMSB(UInt32(distIdx), count: 5)
        let distExtraBits = Self.distanceExtra[distIdx]
        if distExtraBits > 0 {
            writeBitsLSB(UInt32(distance - Self.distanceBases[distIdx]), count: distExtraBits)
        }
    }

    private mutating func writeFixedLiteralOrLength(_ symbol: Int) {
        if symbol <= 143 {
            writeBitsMSB(UInt32(0x30 + symbol), count: 8)
        } else if symbol <= 255 {
            writeBitsMSB(UInt32(0x190 + (symbol - 144)), count: 9)
        } else if symbol <= 279 {
            writeBitsMSB(UInt32(symbol - 256), count: 7)
        } else {
            writeBitsMSB(UInt32(0xC0 + (symbol - 280)), count: 8)
        }
    }

    private mutating func writeBitsLSB(_ value: UInt32, count: Int) {
        bitAccumulator |= (value << bitCount)
        bitCount += count
        while bitCount >= 8 {
            outBytes.append(UInt8(bitAccumulator & 0xFF))
            bitAccumulator >>= 8
            bitCount -= 8
        }
    }

    private mutating func writeBitsMSB(_ code: UInt32, count: Int) {
        var shift = count - 1
        while shift >= 0 {
            let bit = (code >> shift) & 1
            bitAccumulator |= (bit << bitCount)
            bitCount += 1
            if bitCount == 8 {
                outBytes.append(UInt8(bitAccumulator & 0xFF))
                bitAccumulator = 0
                bitCount = 0
            }
            shift -= 1
        }
    }
}

// MARK: - O(1)-Row-Memory Streaming XLSX Writer

/// Incremental `.xlsx` package writer capable of streaming millions of rows to disk or a byte sink
/// in O(1) row memory using `inlineStr` cells and streaming raw DEFLATE compression.
public final class StreamingXLSXWriter {
    fileprivate struct ZipCentralEntry {
        let name: String
        let gpbf: UInt16
        let crc32: UInt32
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
    }

    fileprivate struct ActiveSheetState {
        let sheetName: String
        let entryName: String
        let localHeaderOffset: UInt64
        let usesDataDescriptor: Bool
        var nextRowIndex: Int
        var crc: IncrementalCRC32
        var deflater: IncrementalRawDeflater
        var uncompressedBytes: UInt64
        var compressedBytes: UInt64
        var xmlBuffer: [UInt8]
    }

    private let fileHandle: FileHandle?
    private let sink: ((Data) throws -> Void)?
    public let uses1904DateSystem: Bool
    private let defaultSheetName: String
    fileprivate var currentOffset: UInt64 = 0
    fileprivate var centralEntries: [ZipCentralEntry] = []
    fileprivate var sheetNames: [String] = []
    fileprivate var activeSheet: ActiveSheetState?
    private var isFinished = false

    public init(url: URL, sheetName: String = "Sheet1", uses1904DateSystem: Bool = false) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        self.fileHandle = try FileHandle(forWritingTo: url)
        self.sink = nil
        self.uses1904DateSystem = uses1904DateSystem
        self.defaultSheetName = sheetName.isEmpty ? "Sheet1" : sheetName
    }

    public init(
        sheetName: String = "Sheet1",
        uses1904DateSystem: Bool = false,
        sink: @escaping (Data) throws -> Void
    ) {
        self.fileHandle = nil
        self.sink = sink
        self.uses1904DateSystem = uses1904DateSystem
        self.defaultSheetName = sheetName.isEmpty ? "Sheet1" : sheetName
    }

    /// Closes any currently open worksheet and begins streaming a new worksheet.
    public func startSheet(named name: String) throws {
        guard !isFinished else {
            throw OfficeError.ioError("Cannot start a worksheet after finish() has been called")
        }
        try closeActiveSheetIfNeeded()
        let nextNumber = sheetNames.count + 1
        let cleanName = name.isEmpty ? "Sheet\(nextNumber)" : name
        let entryPath = "xl/worksheets/sheet\(nextNumber).xml"
        let headerOffset = currentOffset
        let useDescriptor = (fileHandle == nil)
        let gpbf: UInt16 = useDescriptor ? 0x0808 : 0x0800
        let extraPlaceholder = useDescriptor ? Data() : Self.makeReservedZip64PlaceholderExtra()

        try writeLocalFileHeader(
            name: entryPath,
            versionNeeded: 20,
            gpbf: gpbf,
            crc32: 0,
            compressed: 0,
            uncompressed: 0,
            extra: extraPlaceholder
        )

        var state = ActiveSheetState(
            sheetName: cleanName,
            entryName: entryPath,
            localHeaderOffset: headerOffset,
            usesDataDescriptor: useDescriptor,
            nextRowIndex: 1,
            crc: IncrementalCRC32(),
            deflater: IncrementalRawDeflater(),
            uncompressedBytes: 0,
            compressedBytes: 0,
            xmlBuffer: []
        )
        state.xmlBuffer.reserveCapacity(65_536)
        let preamble = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>"
        state.xmlBuffer.append(contentsOf: preamble.utf8)
        sheetNames.append(cleanName)
        activeSheet = state
    }

    /// Appends a dense row of cell values starting at column A (`1`).
    public func writeRow(_ values: [CellValue]) throws {
        guard !isFinished else {
            throw OfficeError.ioError("Cannot write row after finish() has been called")
        }
        if activeSheet == nil {
            try startSheet(named: defaultSheetName)
        }
        guard var sheet = activeSheet else {
            return
        }
        let rowIdx = sheet.nextRowIndex
        sheet.nextRowIndex = rowIdx + 1
        appendRowOpenTag(rowIndex: rowIdx, into: &sheet.xmlBuffer)
        for (offset, value) in values.enumerated() {
            appendCellXML(row: rowIdx, column: offset + 1, value: value, formula: nil, into: &sheet.xmlBuffer)
        }
        sheet.xmlBuffer.append(contentsOf: "</row>".utf8)
        try flushSheetXMLIfThresholdReached(&sheet)
        activeSheet = sheet
    }

    /// Appends a sparse row with explicit 1-based columns and optional formulas.
    public func writeRow(
        _ cells: [(column: Int, value: CellValue, formula: String?)],
        rowIndex: Int? = nil
    ) throws {
        guard !isFinished else {
            throw OfficeError.ioError("Cannot write row after finish() has been called")
        }
        if activeSheet == nil {
            try startSheet(named: defaultSheetName)
        }
        guard var sheet = activeSheet else {
            return
        }
        let resolvedRow = max(rowIndex ?? sheet.nextRowIndex, sheet.nextRowIndex)
        sheet.nextRowIndex = resolvedRow + 1
        appendRowOpenTag(rowIndex: resolvedRow, into: &sheet.xmlBuffer)
        for cell in cells where cell.column >= 1 {
            appendCellXML(row: resolvedRow, column: cell.column, value: cell.value, formula: cell.formula, into: &sheet.xmlBuffer)
        }
        sheet.xmlBuffer.append(contentsOf: "</row>".utf8)
        try flushSheetXMLIfThresholdReached(&sheet)
        activeSheet = sheet
    }

    /// Appends a ``StreamingRow`` directly to the active worksheet.
    public func writeRow(_ row: StreamingRow) throws {
        try writeRow(row.cells, rowIndex: row.rowIndex)
    }

    /// Finalizes all worksheets, emits OPC metadata parts and ZIP/ZIP64 Central Directory, and closes the output stream.
    public func finish() throws {
        guard !isFinished else {
            return
        }
        if activeSheet == nil, sheetNames.isEmpty {
            try startSheet(named: defaultSheetName)
        }
        try closeActiveSheetIfNeeded()
        try emitOPCPackageMetadataParts()
        try emitCentralDirectoryAndEndRecord()
        if let handle = fileHandle {
            try handle.close()
        }
        isFinished = true
    }
}

// MARK: - StreamingXLSXWriter XML & ZIP64 Packaging Helpers

private extension StreamingXLSXWriter {
    func appendRowOpenTag(rowIndex: Int, into buffer: inout [UInt8]) {
        buffer.append(contentsOf: "<row r=\"".utf8)
        buffer.append(contentsOf: String(rowIndex).utf8)
        buffer.append(contentsOf: "\">".utf8)
    }

    func appendCellXML(
        row: Int,
        column: Int,
        value: CellValue,
        formula: String? = nil,
        into buffer: inout [UInt8]
    ) {
        let cleanedFormula = normalizeFormula(formula)
        if case .blank = value, cleanedFormula == nil {
            return
        }
        let cellRef = "\(CellAddress.columnName(for: column))\(row)"

        switch value {
        case .blank:
            buffer.append(contentsOf: "<c r=\"\(cellRef)\">".utf8)
            appendFormulaElement(cleanedFormula, into: &buffer)
            buffer.append(contentsOf: "</c>".utf8)
        case .text(let text):
            appendTextCellXML(cellRef: cellRef, text: text, formula: cleanedFormula, into: &buffer)
        case .number(let numeric):
            if numeric.isFinite {
                buffer.append(contentsOf: "<c r=\"\(cellRef)\">".utf8)
                appendFormulaElement(cleanedFormula, into: &buffer)
                buffer.append(contentsOf: "<v>\(formatNumericLiteral(numeric))</v></c>".utf8)
            } else {
                buffer.append(contentsOf: "<c r=\"\(cellRef)\" t=\"e\">".utf8)
                appendFormulaElement(cleanedFormula, into: &buffer)
                buffer.append(contentsOf: "<v>#NUM!</v></c>".utf8)
            }
        case .boolean(let flag):
            buffer.append(contentsOf: "<c r=\"\(cellRef)\" t=\"b\">".utf8)
            appendFormulaElement(cleanedFormula, into: &buffer)
            buffer.append(contentsOf: (flag ? "<v>1</v></c>" : "<v>0</v></c>").utf8)
        case .date(let date):
            let serial = SpreadsheetFormat.serial(date, epoch1904: uses1904DateSystem)
            buffer.append(contentsOf: "<c r=\"\(cellRef)\" s=\"1\">".utf8)
            appendFormulaElement(cleanedFormula, into: &buffer)
            buffer.append(contentsOf: "<v>\(formatNumericLiteral(serial))</v></c>".utf8)
        case .error(let errCode):
            buffer.append(contentsOf: "<c r=\"\(cellRef)\" t=\"e\">".utf8)
            appendFormulaElement(cleanedFormula, into: &buffer)
            buffer.append(contentsOf: "<v>".utf8)
            OOXMLXStringCodec.appendEscapedXMLText(errCode, into: &buffer)
            buffer.append(contentsOf: "</v></c>".utf8)
        }
    }

    func appendTextCellXML(
        cellRef: String,
        text: String,
        formula: String?,
        into buffer: inout [UInt8]
    ) {
        if let formulaText = formula {
            buffer.append(contentsOf: "<c r=\"\(cellRef)\" t=\"str\">".utf8)
            appendFormulaElement(formulaText, into: &buffer)
            buffer.append(contentsOf: "<v>".utf8)
            OOXMLXStringCodec.appendEscapedXMLText(text, into: &buffer)
            buffer.append(contentsOf: "</v></c>".utf8)
            return
        }
        buffer.append(contentsOf: "<c r=\"\(cellRef)\" t=\"inlineStr\"><is>".utf8)
        if OOXMLXStringCodec.needsXMLSpacePreserve(text) {
            buffer.append(contentsOf: "<t xml:space=\"preserve\">".utf8)
        } else {
            buffer.append(contentsOf: "<t>".utf8)
        }
        OOXMLXStringCodec.appendEscapedXMLText(text, into: &buffer)
        buffer.append(contentsOf: "</t></is></c>".utf8)
    }

    func normalizeFormula(_ rawFormula: String?) -> String? {
        guard let rawFormula else {
            return nil
        }
        let trimmed = rawFormula.hasPrefix("=") ? String(rawFormula.dropFirst()) : rawFormula
        return trimmed.isEmpty ? nil : trimmed
    }

    func appendFormulaElement(_ formula: String?, into buffer: inout [UInt8]) {
        guard let formula else {
            return
        }
        buffer.append(contentsOf: "<f>".utf8)
        OOXMLXStringCodec.appendEscapedXMLText(formula, into: &buffer)
        buffer.append(contentsOf: "</f>".utf8)
    }

    func formatNumericLiteral(_ number: Double) -> String {
        if number.rounded(.towardZero) == number, abs(number) < 9_007_199_254_740_992.0 {
            return String(Int64(number))
        }
        return String(number)
    }

    func flushSheetXMLIfThresholdReached(_ sheet: inout ActiveSheetState) throws {
        guard sheet.xmlBuffer.count >= 65_536 else {
            return
        }
        try compressSheetChunk(sheet.xmlBuffer, into: &sheet)
        sheet.xmlBuffer.removeAll(keepingCapacity: true)
    }

    func compressSheetChunk(_ bytes: [UInt8], into sheet: inout ActiveSheetState) throws {
        guard !bytes.isEmpty else {
            return
        }
        sheet.crc.update(bytes)
        sheet.uncompressedBytes += UInt64(bytes.count)
        var addedCompressed: UInt64 = 0
        try sheet.deflater.compress(bytes) { compressedChunk in
            try self.writeRawBytes(compressedChunk)
            addedCompressed += UInt64(compressedChunk.count)
        }
        sheet.compressedBytes += addedCompressed
    }

    func closeActiveSheetIfNeeded() throws {
        guard var sheet = activeSheet else {
            return
        }
        activeSheet = nil
        sheet.xmlBuffer.append(contentsOf: "</sheetData></worksheet>".utf8)
        try compressSheetChunk(sheet.xmlBuffer, into: &sheet)
        sheet.xmlBuffer.removeAll(keepingCapacity: false)

        var tailCompressed: UInt64 = 0
        try sheet.deflater.finish { compressedChunk in
            try self.writeRawBytes(compressedChunk)
            tailCompressed += UInt64(compressedChunk.count)
        }
        sheet.compressedBytes += tailCompressed

        let finalCRC = sheet.crc.checksum
        if sheet.usesDataDescriptor {
            try writeDataDescriptor(
                crc32: finalCRC,
                compressed: sheet.compressedBytes,
                uncompressed: sheet.uncompressedBytes
            )
        } else {
            try patchSeekableLocalHeader(sheet: sheet, crc32: finalCRC)
        }

        centralEntries.append(
            ZipCentralEntry(
                name: sheet.entryName,
                gpbf: sheet.usesDataDescriptor ? 0x0808 : 0x0800,
                crc32: finalCRC,
                compressedSize: sheet.compressedBytes,
                uncompressedSize: sheet.uncompressedBytes,
                localHeaderOffset: sheet.localHeaderOffset
            )
        )
    }

    func emitOPCPackageMetadataParts() throws {
        try writeBufferedXMLPart(name: "[Content_Types].xml", xml: buildContentTypesXML())
        try writeBufferedXMLPart(name: "_rels/.rels", xml: buildRootRelsXML())
        try writeBufferedXMLPart(name: "xl/styles.xml", xml: buildStylesXML())
        try writeBufferedXMLPart(name: "xl/workbook.xml", xml: buildWorkbookXML())
        try writeBufferedXMLPart(name: "xl/_rels/workbook.xml.rels", xml: buildWorkbookRelsXML())
    }

    func buildContentTypesXML() -> String {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
            + "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
            + "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
            + "<Override PartName=\"/xl/workbook.xml\" "
            + "ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>"
            + "<Override PartName=\"/xl/styles.xml\" "
            + "ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/>"
        for idx in 1...sheetNames.count {
            xml += "<Override PartName=\"/xl/worksheets/sheet\(idx).xml\" "
                + "ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
        }
        xml += "</Types>"
        return xml
    }

    func buildRootRelsXML() -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            + "<Relationship Id=\"rId1\" "
            + "Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" "
            + "Target=\"xl/workbook.xml\"/>"
            + "</Relationships>"
    }

    func buildStylesXML() -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<styleSheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
            + "<numFmts count=\"1\"><numFmt numFmtId=\"164\" formatCode=\"yyyy-mm-dd\"/></numFmts>"
            + "<fonts count=\"1\"><font><sz val=\"11\"/><name val=\"Calibri\"/></font></fonts>"
            + "<fills count=\"2\"><fill><patternFill patternType=\"none\"/></fill>"
            + "<fill><patternFill patternType=\"gray125\"/></fill></fills>"
            + "<borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders>"
            + "<cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs>"
            + "<cellXfs count=\"2\">"
            + "<xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\"/>"
            + "<xf numFmtId=\"164\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyNumberFormat=\"1\"/>"
            + "</cellXfs>"
            + "<cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles>"
            + "</styleSheet>"
    }

    func buildWorkbookXML() -> String {
        var bytes: [UInt8] = []
        let header = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" "
            + "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">"
            + "<workbookPr date1904=\"\(uses1904DateSystem ? "1" : "0")\"/>"
            + "<sheets>"
        bytes.append(contentsOf: header.utf8)
        for (offset, name) in sheetNames.enumerated() {
            let sheetNumber = offset + 1
            bytes.append(contentsOf: "<sheet name=\"".utf8)
            OOXMLXStringCodec.appendEscapedXMLAttribute(name, into: &bytes)
            bytes.append(contentsOf: "\" sheetId=\"\(sheetNumber)\" r:id=\"rId\(sheetNumber)\"/>".utf8)
        }
        bytes.append(contentsOf: "</sheets></workbook>".utf8)
        return String(decoding: bytes, as: UTF8.self)
    }

    func buildWorkbookRelsXML() -> String {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        for idx in 1...sheetNames.count {
            xml += "<Relationship Id=\"rId\(idx)\" "
                + "Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" "
                + "Target=\"worksheets/sheet\(idx).xml\"/>"
        }
        let stylesRelId = sheetNames.count + 1
        xml += "<Relationship Id=\"rId\(stylesRelId)\" "
            + "Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" "
            + "Target=\"styles.xml\"/>"
            + "</Relationships>"
        return xml
    }
}

// MARK: - StreamingXLSXWriter Binary ZIP32 / ZIP64 Framing

private extension StreamingXLSXWriter {
    static func makeReservedZip64PlaceholderExtra() -> Data {
        var extra = Data(capacity: 20)
        appendUInt16LE(0x5853, into: &extra)
        appendUInt16LE(16, into: &extra)
        extra.append(Data(repeating: 0, count: 16))
        return extra
    }

    func writeBufferedXMLPart(name: String, xml: String) throws {
        let rawBytes = Array(xml.utf8)
        var crc = IncrementalCRC32()
        crc.update(rawBytes)
        var deflater = IncrementalRawDeflater()
        var compressed = Data()
        try deflater.compress(rawBytes) { compressed.append($0) }
        try deflater.finish { compressed.append($0) }

        let headerOffset = currentOffset
        let crcVal = crc.checksum
        try writeLocalFileHeader(
            name: name,
            versionNeeded: 20,
            gpbf: 0x0800,
            crc32: crcVal,
            compressed: UInt32(compressed.count),
            uncompressed: UInt32(rawBytes.count),
            extra: Data()
        )
        try writeRawBytes(compressed)
        centralEntries.append(
            ZipCentralEntry(
                name: name,
                gpbf: 0x0800,
                crc32: crcVal,
                compressedSize: UInt64(compressed.count),
                uncompressedSize: UInt64(rawBytes.count),
                localHeaderOffset: headerOffset
            )
        )
    }

    func writeLocalFileHeader(
        name: String,
        versionNeeded: UInt16 = 20,
        gpbf: UInt16,
        crc32: UInt32 = 0,
        compressed: UInt32 = 0,
        uncompressed: UInt32 = 0,
        extra: Data = Data()
    ) throws {
        let nameBytes = Data(name.utf8)
        var header = Data(capacity: 30 + nameBytes.count + extra.count)
        Self.appendUInt32LE(0x0403_4B50, into: &header)
        Self.appendUInt16LE(versionNeeded, into: &header)
        Self.appendUInt16LE(gpbf, into: &header)
        Self.appendUInt16LE(8, into: &header)
        Self.appendUInt16LE(0x0000, into: &header)
        Self.appendUInt16LE(0x0021, into: &header)
        Self.appendUInt32LE(crc32, into: &header)
        Self.appendUInt32LE(compressed, into: &header)
        Self.appendUInt32LE(uncompressed, into: &header)
        Self.appendUInt16LE(UInt16(nameBytes.count), into: &header)
        Self.appendUInt16LE(UInt16(extra.count), into: &header)
        header.append(nameBytes)
        header.append(extra)
        try writeRawBytes(header)
    }

    func patchSeekableLocalHeader(sheet: ActiveSheetState, crc32: UInt32) throws {
        guard let handle = fileHandle else {
            return
        }
        let endPosition = currentOffset
        let needsZip64 = sheet.uncompressedBytes >= 0xFFFF_FFFF || sheet.compressedBytes >= 0xFFFF_FFFF
        if needsZip64 {
            var verBuf = Data()
            Self.appendUInt16LE(45, into: &verBuf)
            try handle.seek(toOffset: sheet.localHeaderOffset + 4)
            try handle.write(contentsOf: verBuf)

            var sizesBuf = Data(capacity: 12)
            Self.appendUInt32LE(crc32, into: &sizesBuf)
            Self.appendUInt32LE(0xFFFF_FFFF, into: &sizesBuf)
            Self.appendUInt32LE(0xFFFF_FFFF, into: &sizesBuf)
            try handle.seek(toOffset: sheet.localHeaderOffset + 14)
            try handle.write(contentsOf: sizesBuf)

            var zip64Extra = Data(capacity: 20)
            Self.appendUInt16LE(0x0001, into: &zip64Extra)
            Self.appendUInt16LE(16, into: &zip64Extra)
            Self.appendUInt64LE(sheet.uncompressedBytes, into: &zip64Extra)
            Self.appendUInt64LE(sheet.compressedBytes, into: &zip64Extra)
            let extraOffset = sheet.localHeaderOffset + 30 + UInt64(sheet.entryName.utf8.count)
            try handle.seek(toOffset: extraOffset)
            try handle.write(contentsOf: zip64Extra)
        } else {
            var patch = Data(capacity: 12)
            Self.appendUInt32LE(crc32, into: &patch)
            Self.appendUInt32LE(UInt32(sheet.compressedBytes), into: &patch)
            Self.appendUInt32LE(UInt32(sheet.uncompressedBytes), into: &patch)
            try handle.seek(toOffset: sheet.localHeaderOffset + 14)
            try handle.write(contentsOf: patch)
        }
        try handle.seek(toOffset: endPosition)
    }

    func writeDataDescriptor(crc32: UInt32, compressed: UInt64, uncompressed: UInt64) throws {
        var descriptor = Data(capacity: 16)
        Self.appendUInt32LE(0x0807_4B50, into: &descriptor)
        Self.appendUInt32LE(crc32, into: &descriptor)
        Self.appendUInt32LE(UInt32(truncatingIfNeeded: compressed), into: &descriptor)
        Self.appendUInt32LE(UInt32(truncatingIfNeeded: uncompressed), into: &descriptor)
        try writeRawBytes(descriptor)
    }

    func emitCentralDirectoryAndEndRecord() throws {
        let cdStart = currentOffset
        for entry in centralEntries {
            try writeCentralDirectoryEntry(entry)
        }
        let cdSize = currentOffset - cdStart
        let totalCount = UInt64(centralEntries.count)
        let requiresZip64 = totalCount >= 0xFFFF || cdSize >= 0xFFFF_FFFF || cdStart >= 0xFFFF_FFFF

        if requiresZip64 {
            let zip64EocdOffset = currentOffset
            var eocd64 = Data(capacity: 76)
            Self.appendUInt32LE(0x0606_4B50, into: &eocd64)
            Self.appendUInt64LE(44, into: &eocd64)
            Self.appendUInt16LE(45, into: &eocd64)
            Self.appendUInt16LE(45, into: &eocd64)
            Self.appendUInt32LE(0, into: &eocd64)
            Self.appendUInt32LE(0, into: &eocd64)
            Self.appendUInt64LE(totalCount, into: &eocd64)
            Self.appendUInt64LE(totalCount, into: &eocd64)
            Self.appendUInt64LE(cdSize, into: &eocd64)
            Self.appendUInt64LE(cdStart, into: &eocd64)
            Self.appendUInt32LE(0x0706_4B50, into: &eocd64)
            Self.appendUInt32LE(0, into: &eocd64)
            Self.appendUInt64LE(zip64EocdOffset, into: &eocd64)
            Self.appendUInt32LE(1, into: &eocd64)
            try writeRawBytes(eocd64)
        }

        var eocd = Data(capacity: 22)
        Self.appendUInt32LE(0x0605_4B50, into: &eocd)
        Self.appendUInt16LE(0, into: &eocd)
        Self.appendUInt16LE(0, into: &eocd)
        let count16 = totalCount >= 0xFFFF ? UInt16.max : UInt16(totalCount)
        Self.appendUInt16LE(count16, into: &eocd)
        Self.appendUInt16LE(count16, into: &eocd)
        Self.appendUInt32LE(cdSize >= 0xFFFF_FFFF ? UInt32.max : UInt32(cdSize), into: &eocd)
        Self.appendUInt32LE(cdStart >= 0xFFFF_FFFF ? UInt32.max : UInt32(cdStart), into: &eocd)
        Self.appendUInt16LE(0, into: &eocd)
        try writeRawBytes(eocd)
    }

    func writeCentralDirectoryEntry(_ entry: ZipCentralEntry) throws {
        let overUncomp = entry.uncompressedSize >= 0xFFFF_FFFF
        let overComp = entry.compressedSize >= 0xFFFF_FFFF
        let overOffset = entry.localHeaderOffset >= 0xFFFF_FFFF
        var extraPayload = Data()
        if overUncomp {
            Self.appendUInt64LE(entry.uncompressedSize, into: &extraPayload)
        }
        if overComp {
            Self.appendUInt64LE(entry.compressedSize, into: &extraPayload)
        }
        if overOffset {
            Self.appendUInt64LE(entry.localHeaderOffset, into: &extraPayload)
        }
        var extra = Data()
        if !extraPayload.isEmpty {
            Self.appendUInt16LE(0x0001, into: &extra)
            Self.appendUInt16LE(UInt16(extraPayload.count), into: &extra)
            extra.append(extraPayload)
        }

        let nameBytes = Data(entry.name.utf8)
        let version: UInt16 = extra.isEmpty ? 20 : 45
        var record = Data(capacity: 46 + nameBytes.count + extra.count)
        Self.appendUInt32LE(0x0201_4B50, into: &record)
        Self.appendUInt16LE(version, into: &record)
        Self.appendUInt16LE(version, into: &record)
        Self.appendUInt16LE(entry.gpbf, into: &record)
        Self.appendUInt16LE(8, into: &record)
        Self.appendUInt16LE(0x0000, into: &record)
        Self.appendUInt16LE(0x0021, into: &record)
        Self.appendUInt32LE(entry.crc32, into: &record)
        Self.appendUInt32LE(overComp ? UInt32.max : UInt32(entry.compressedSize), into: &record)
        Self.appendUInt32LE(overUncomp ? UInt32.max : UInt32(entry.uncompressedSize), into: &record)
        Self.appendUInt16LE(UInt16(nameBytes.count), into: &record)
        Self.appendUInt16LE(UInt16(extra.count), into: &record)
        Self.appendUInt16LE(0, into: &record)
        Self.appendUInt16LE(0, into: &record)
        Self.appendUInt16LE(0, into: &record)
        Self.appendUInt32LE(0, into: &record)
        Self.appendUInt32LE(overOffset ? UInt32.max : UInt32(entry.localHeaderOffset), into: &record)
        record.append(nameBytes)
        record.append(extra)
        try writeRawBytes(record)
    }

    func writeRawBytes(_ data: Data) throws {
        guard !data.isEmpty else {
            return
        }
        if let handle = fileHandle {
            try handle.write(contentsOf: data)
        } else if let outputSink = sink {
            try outputSink(data)
        }
        currentOffset += UInt64(data.count)
    }

    static func appendUInt16LE(_ value: UInt16, into data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    static func appendUInt32LE(_ value: UInt32, into data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    static func appendUInt64LE(_ value: UInt64, into data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
}
