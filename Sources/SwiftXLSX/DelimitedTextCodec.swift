import Foundation
import SwiftOfficeCore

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
        fromCSV(
            text,
            name: name,
            delimiter: "\t",
            inferTypes: inferTypes,
            unescapeProtectedFormulas: unescapeProtectedFormulas
        )
    }

    /// Parses raw tab-separated values (TSV) bytes into a `Worksheet`.
    public static func fromTSV(
        _ data: Data,
        name: String = "Sheet1",
        inferTypes: Bool = true,
        unescapeProtectedFormulas: Bool = false
    ) -> Worksheet {
        fromCSV(
            data,
            name: name,
            delimiter: "\t",
            inferTypes: inferTypes,
            unescapeProtectedFormulas: unescapeProtectedFormulas
        )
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

enum DelimitedTextCodec {
    private enum ParseState {
        case fieldStart
        case inUnquoted
        case inQuoted
        case quoteInQuoted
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
        return data.withUnsafeBytes { (rawBuf: UnsafeRawBufferPointer) -> String in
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

    private struct CSVScalarCursor {
        var records: [[String]] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var state: ParseState = .fieldStart
        var hasContent: Bool = false
    }

    private static func parseRawRecords(_ text: String, delimiter: Character) -> [[String]] {
        var scalars = text.unicodeScalars[...]
        if scalars.first?.value == 0xFEFF { scalars = scalars.dropFirst() }
        guard !scalars.isEmpty else { return [] }
        let delimScalar: UnicodeScalar = delimiter.unicodeScalars.first ?? ","
        var cursor = CSVScalarCursor()

        while let sc = scalars.popFirst() {
            if sc == "\r" {
                if scalars.first == "\n" {
                    scalars.removeFirst()
                    handleScalarNewline("\r\n", cursor: &cursor)
                } else {
                    handleScalarNewline("\r", cursor: &cursor)
                }
            } else if sc == "\n" {
                handleScalarNewline("\n", cursor: &cursor)
            } else {
                stepScalar(sc, delimiter: delimScalar, cursor: &cursor)
            }
        }
        if cursor.hasContent || cursor.state != .fieldStart || !cursor.field.isEmpty || !cursor.row.isEmpty {
            cursor.row.append(String(cursor.field))
            cursor.records.append(cursor.row)
        }
        return cursor.records
    }

    private static func handleScalarNewline(_ nl: String, cursor: inout CSVScalarCursor) {
        if cursor.state == .inQuoted {
            cursor.field.append(contentsOf: nl.unicodeScalars)
        } else {
            cursor.row.append(String(cursor.field))
            cursor.records.append(cursor.row)
            cursor.row.removeAll(keepingCapacity: true)
            cursor.field.removeAll(keepingCapacity: true)
            cursor.state = .fieldStart
            cursor.hasContent = false
        }
    }

    private static func stepScalar(_ sc: UnicodeScalar, delimiter: UnicodeScalar, cursor: inout CSVScalarCursor) {
        switch cursor.state {
        case .fieldStart:
            cursor.hasContent = true
            if sc == delimiter {
                cursor.row.append("")
            } else if sc == "\"" {
                cursor.state = .inQuoted
            } else {
                cursor.field.append(sc)
                cursor.state = .inUnquoted
            }
        case .inUnquoted:
            if sc == delimiter {
                cursor.row.append(String(cursor.field))
                cursor.field.removeAll(keepingCapacity: true)
                cursor.state = .fieldStart
            } else {
                cursor.field.append(sc)
            }
        case .inQuoted:
            if sc == "\"" { cursor.state = .quoteInQuoted } else { cursor.field.append(sc) }
        case .quoteInQuoted:
            if sc == "\"" {
                cursor.field.append("\"")
                cursor.state = .inQuoted
            } else if sc == delimiter {
                cursor.row.append(String(cursor.field))
                cursor.field.removeAll(keepingCapacity: true)
                cursor.state = .fieldStart
            } else {
                cursor.field.append(sc)
                cursor.state = .inUnquoted
            }
        }
    }

    static func shouldEscapeFormulaInjection(_ str: String) -> Bool {
        guard let firstScalar = str.unicodeScalars.first else { return false }
        let v0 = firstScalar.value
        if v0 == 0x09 || v0 == 0x0A || v0 == 0x0D || v0 == 0x0B || v0 == 0x0C {
            return true
        }
        guard let sig = str.unicodeScalars.first(where: {
            !$0.properties.isWhitespace && $0.value != 0xFEFF
        }) else {
            return false
        }
        guard "=+-@|＝＋－＠｜".unicodeScalars.contains(sig) else { return false }
        if sig == "+" || sig == "-" {
            let trimmed = str.trimmingCharacters(in: CharacterSet(charactersIn: " "))
            if parseInferredNumber(trimmed) != nil { return false }
        }
        return true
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
        guard raw.unicodeScalars.first == "'", raw.unicodeScalars.count >= 2 else { return nil }
        let restStr = String(raw.unicodeScalars.dropFirst())
        if shouldEscapeFormulaInjection(restStr) {
            return restStr
        }
        if let trigger = restStr.unicodeScalars.first, trigger == "+" || trigger == "-" {
            return restStr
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
            if options.escapeFormulaInjectionOnWrite, shouldEscapeFormulaInjection(str) {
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

enum StreamingDateCodec {
    private static let secondsPerDay: Double = 86_400.0
    private static let epoch1900BeforeLeapBugOffset: Int = 25_568
    private static let epoch1900AfterLeapBugOffset: Int = 25_569
    private static let epoch1904DaysBefore1970: Int = 24_107

    static func formatCleanNumber(_ num: Double) -> String {
        guard num.isFinite else { return "#NUM!" }
        if num.rounded(.towardZero) == num, abs(num) < 9_007_199_254_740_992.0 {
            return String(Int64(num))
        }
        return SpreadsheetFormat.canonicalNumberString(num)
    }

    static func formatISO8601Date(_ date: Date) -> String {
        formatISO8601(date, includeTimeIfNonZero: true)
    }

    static func parseISO8601Date(_ text: String) -> Date? {
        parseISO8601(text)
    }

    static func parseISO8601(_ text: String) -> Date? {
        ExcelDateEngine.parseISO8601Date(text)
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

        let (year, month, day) = SpreadsheetFormat.civilFromExcel1899Dec30Offset(days + 25_569)
        let datePart = formatDateComponents(year: year, month: month, day: day)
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

    private static func formatDateComponents(year: Int, month: Int, day: Int) -> String {
        let absYear = abs(year)
        let prefix = year < 0 ? "-" : ""
        let yearText = SpreadsheetFormat.zeroPad(absYear, minDigits: 4)
        return "\(prefix)\(yearText)-\(twoDigits(month))-\(twoDigits(day))"
    }

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}

// MARK: - OOXML ST_Xstring Codec

enum OOXMLXStringCodec {
    private static let uppercaseHex: [UInt8] = Array("0123456789ABCDEF".utf8)

    static func unescape(_ input: String) -> String {
        guard input.contains("_x") else {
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
        let ws: (UInt8) -> Bool = { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }
        return ws(firstByte) || ws(lastByte)
    }

    static func appendEscapedXMLText(
        _ text: String,
        escapeXString: Bool = true,
        into buffer: inout [UInt8]
    ) {
        let bytes = Array(text.utf8)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case 0x26:
                buffer.append(contentsOf: [0x26, 0x61, 0x6D, 0x70, 0x3B])
            case 0x3C:
                buffer.append(contentsOf: [0x26, 0x6C, 0x74, 0x3B])
            case 0x3E:
                buffer.append(contentsOf: [0x26, 0x67, 0x74, 0x3B])
            case 0x09, 0x0A:
                buffer.append(byte)
            case 0x0D:
                if escapeXString {
                    appendXStringControlEscape(0x0D, into: &buffer)
                } else {
                    buffer.append(0x0D)
                }
            case 0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F:
                appendXStringControlEscape(byte, into: &buffer)
            case 0x5F:
                if escapeXString && isLiteralXStringEscape(bytes, at: index) {
                    buffer.append(contentsOf: [0x5F, 0x78, 0x30, 0x30, 0x35, 0x46, 0x5F])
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
        let bytes = Array(text.utf8)
        for (index, byte) in bytes.enumerated() {
            switch byte {
            case 0x26:
                buffer.append(contentsOf: [0x26, 0x61, 0x6D, 0x70, 0x3B])
            case 0x3C:
                buffer.append(contentsOf: [0x26, 0x6C, 0x74, 0x3B])
            case 0x3E:
                buffer.append(contentsOf: [0x26, 0x67, 0x74, 0x3B])
            case 0x22:
                buffer.append(contentsOf: [0x26, 0x71, 0x75, 0x6F, 0x74, 0x3B])
            case 0x00...0x08, 0x0B, 0x0C, 0x0D, 0x0E...0x1F:
                appendXStringControlEscape(byte, into: &buffer)
            case 0x5F:
                if isLiteralXStringEscape(bytes, at: index) {
                    buffer.append(contentsOf: [0x5F, 0x78, 0x30, 0x30, 0x35, 0x46, 0x5F])
                } else {
                    buffer.append(0x5F)
                }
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
        guard index + 6 < bytes.count else { return false }
        guard bytes[index] == 0x5F,
              bytes[index + 1] == 0x78,
              bytes[index + 6] == 0x5F else {
            return false
        }
        return hexValue(bytes[index + 2]) != nil
            && hexValue(bytes[index + 3]) != nil
            && hexValue(bytes[index + 4]) != nil
            && hexValue(bytes[index + 5]) != nil
    }

    private static func parseEscapeAt(_ bytes: [UInt8], index: Int) -> UInt16? {
        guard index + 6 < bytes.count else { return nil }
        guard bytes[index] == 0x5F,
              bytes[index + 1] == 0x78,
              bytes[index + 6] == 0x5F else {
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
        case 0x30...0x39: return UInt16(byte - 0x30)
        case 0x41...0x46: return UInt16(byte - 0x41 + 10)
        case 0x61...0x66: return UInt16(byte - 0x61 + 10)
        default: return nil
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
