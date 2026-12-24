import Foundation
import SwiftOfficeCore

// MARK: - Delimited Text (RFC-4180 CSV / TSV) Options and Extensions

/// How CSV and TSV text is read and written.
public struct DelimitedTextOptions: Sendable, Hashable {
    /// Line terminator sequence emitted when exporting delimited text.
    public enum LineEnding: String, Sendable, Hashable, Codable {
        case crlf = "\r\n"
        case lf = "\n"
    }

    /// Whether an apostrophe is put in front of text that a spreadsheet program would run as a formula, such as `=1+1`.
    public enum FormulaEscaping: Sendable, Hashable {
        /// Protect every formula-like text field, including signed numbers stored as text.
        case all
        /// Protect formula-like text but leave ordinary signed numbers unchanged.
        case formulasOnly
        /// Write text verbatim. Only use for files that will never open in a spreadsheet.
        case none
    }

    /// One character other than a quote or line break. Others throw `OfficeError.invalidArgument`.
    public var separator: Character
    /// Turns numbers, TRUE and FALSE, ISO 8601 dates and error codes into values. Numbers that would change, such as
    /// `007` or those with more than 15 digits, stay text. If `false`, everything stays text.
    public var infersTypes: Bool
    /// Removes the apostrophe that `formulaEscaping` adds.
    public var unescapesProtectedFormulas: Bool
    public var formulaEscaping: FormulaEscaping
    public var writesUTF8BOM: Bool
    public var lineEnding: LineEnding

    /// Commas, with types detected and formulas protected.
    public static let csv = DelimitedTextOptions()
    /// Like `csv`, with tabs.
    public static let tsv = DelimitedTextOptions(separator: "\t")

    public init(
        separator: Character = ",",
        infersTypes: Bool = true,
        unescapesProtectedFormulas: Bool = false,
        formulaEscaping: FormulaEscaping = .all,
        writesUTF8BOM: Bool = false,
        lineEnding: LineEnding = .crlf
    ) {
        self.separator = separator
        self.infersTypes = infersTypes
        self.unescapesProtectedFormulas = unescapesProtectedFormulas
        self.formulaEscaping = formulaEscaping
        self.writesUTF8BOM = writesUTF8BOM
        self.lineEnding = lineEnding
    }

    func checkedSeparator() throws -> UnicodeScalar {
        guard separator.unicodeScalars.count == 1, let scalar = separator.unicodeScalars.first,
              scalar != "\"", scalar != "\n", scalar != "\r" else { throw OfficeError.invalidCSV }
        return scalar
    }
}

extension Workbook {
    /// A workbook with one sheet named `Sheet1`. Throws `OfficeError.damaged` for a quote that is not closed.
    public init(csv: String, options: DelimitedTextOptions = .csv) throws {
        self.init(sheets: [try Worksheet(csv: csv, options: options)])
    }

    /// The same for data, whose text encoding is detected. See `Worksheet.init(csv:options:)`.
    public init(csv: Data, options: DelimitedTextOptions = .csv) throws {
        self.init(sheets: [try Worksheet(csv: csv, options: options)])
    }

    /// The first worksheet as text, also when it is hidden. Formulas without a result are calculated. Throws
    /// `OfficeError.invalidArgument` for a workbook without sheets.
    public func csv(options: DelimitedTextOptions = .csv) throws -> String {
        guard let sheet = withMissingResults().sheets.first else { throw OfficeError.sheetOutOfRange(0) }
        return try sheet.csv(options: options)
    }
}

enum DelimitedTextCodec {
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

    /// Western text also forms valid Shift_JIS by accident, so this looks for adjacent double-byte characters, a pair
    /// that is typical of Japanese, or a word of half-width kana. The whole file must be valid as well.
    private static func isShiftJIS(_ raw: Data) -> Bool {
        guard String(data: raw, encoding: .utf8) == nil else { return false }
        let bytes = [UInt8](raw)
        func isLetter(at position: Int) -> Bool {
            guard bytes.indices.contains(position) else { return false }
            return (0x41...0x5A).contains(bytes[position] & 0xDF) && bytes[position] < 0x80
        }
        var index = 0, pairs = 0
        var likelyJapanese = false
        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case 0x01...0x7F:
                pairs = 0
                index += 1
            case 0xA1...0xDF:
                // Capitals such as those in "AÇÃO" have the same bytes, but stand next to unaccented letters.
                let start = index
                while index < bytes.count, (0xA1...0xDF).contains(bytes[index]) { index += 1 }
                if index - start >= 2 && !isLetter(at: start - 1) && !isLetter(at: index) || pairs > 0 { likelyJapanese = true }
                pairs = 0
            case 0x81...0x84, 0x87...0x9F, 0xE0...0xEA, 0xED, 0xEE, 0xF0...0xFC:
                guard index + 1 < bytes.count, (0x40...0xFC).contains(bytes[index + 1]), bytes[index + 1] != 0x7F else { return false }
                // A curly apostrophe before an accent also has a high second byte, as in "l’école".
                let isApostrophe = byte == 0x92 && pairs == 0 && isLetter(at: index - 1)
                if byte < 0xA0 && !isApostrophe {
                    pairs += 1
                    if pairs >= 2 || bytes[index + 1] >= 0x80 || byte == 0x82 || byte == 0x83 { likelyJapanese = true }
                } else {
                    pairs = 0
                }
                index += 2
            default:
                // Not used by Shift_JIS. 0x85 is the ellipsis in Western text.
                return false
            }
        }
        return likelyJapanese
    }

    static func decodeAutoDetectedText(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        if isShiftJIS(data) { return LegacyTextCodec.decode(data, codePage: 932) }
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

    private static func shouldEscapeFormulaInjection(
        _ str: String, mode: DelimitedTextOptions.FormulaEscaping
    ) -> Bool {
        guard mode != .none else { return false }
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
        if mode == .formulasOnly, sig == "+" || sig == "-" {
            let trimmed = str.trimmingCharacters(in: CharacterSet(charactersIn: " "))
            if parseInferredNumber(trimmed) != nil { return false }
        }
        return true
    }

    static func convertField(_ raw: String, options: DelimitedTextOptions) -> CellValue {
        guard !raw.isEmpty else { return options.infersTypes ? .blank : .text("") }
        if options.unescapesProtectedFormulas, let unescaped = stripFormulaEscapePrefix(raw) {
            return .text(unescaped)
        }
        guard options.infersTypes else { return .text(raw) }
        if knownErrors.contains(raw), let error = ExcelError(rawValue: raw) { return .error(error) }
        if raw.count == 4 && raw.uppercased() == "TRUE" { return .boolean(true) }
        if raw.count == 5 && raw.uppercased() == "FALSE" { return .boolean(false) }
        if let parsedNumber = parseInferredNumber(raw) { return .number(parsedNumber) }
        if let parsedDate = StreamingDateCodec.parseISO8601Date(raw) { return .date(parsedDate) }
        return .text(raw)
    }

    private static func stripFormulaEscapePrefix(_ raw: String) -> String? {
        guard raw.unicodeScalars.first == "'", raw.unicodeScalars.count >= 2 else { return nil }
        let restStr = String(raw.unicodeScalars.dropFirst())
        return shouldEscapeFormulaInjection(restStr, mode: .all) ? restStr : nil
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
        if idx < utf8.count && utf8[idx] == 0x2E {
            idx += 1
            while idx < utf8.count && utf8[idx] >= 0x30 && utf8[idx] <= 0x39 {
                fracDigits += 1
                idx += 1
            }
        }
        guard intDigits > 0 || fracDigits > 0 else { return nil }

        let mantissaEnd = idx
        if idx < utf8.count && (utf8[idx] == 0x65 || utf8[idx] == 0x45) {
            idx += 1
            if idx < utf8.count && (utf8[idx] == 0x2B || utf8[idx] == 0x2D) { idx += 1 }
            let expStart = idx
            while idx < utf8.count && utf8[idx] >= 0x30 && utf8[idx] <= 0x39 { idx += 1 }
            guard idx > expStart else { return nil }
        }
        guard idx == utf8.count else { return nil }
        guard intDigits <= 15, let val = Double(raw), val.isFinite else { return nil }
        if intDigits + fracDigits > 15 || !val.isNormal {
            let digits = utf8[sigStart..<mantissaEnd].filter { $0 != 0x2E }
            guard let first = digits.firstIndex(where: { $0 != 0x30 }),
                  let last = digits.lastIndex(where: { $0 != 0x30 }) else { return 0 }
            guard val.isNormal, last - first < 15 else { return nil }
        }
        return val
    }

    /// Write only populated cells and intervening separators, including for sparse sheets.
    static func serialize(_ sheet: Worksheet, options: DelimitedTextOptions) throws -> String {
        _ = try options.checkedSeparator()
        let delimiter = options.separator
        let lineEnd = options.lineEnding.rawValue
        var output = options.writesUTF8BOM ? "\u{FEFF}" : ""
        guard !sheet.cells.isEmpty else { return output }
        var maxRow = 0
        var maxCol = 0
        for address in sheet.cells.keys {
            if address.row > maxRow { maxRow = address.row }
            if address.column > maxCol { maxCol = address.column }
        }
        guard maxRow > 0 && maxCol > 0 else { return "" }

        let delimStr = String(delimiter)
        if sheet.cells.count <= Int.max / 12 { output.reserveCapacity(sheet.cells.count * 12) }

        // If padding alone would exceed the part limit, omit trailing empty fields.
        // Keep leading columns and empty records so populated cells retain their coordinates.
        let paddingLimit = SecurityLimits.standard.maxEntryUncompressedSize / delimStr.utf8.count
        let rectangular = maxCol - 1 <= paddingLimit / maxRow
        var row = 1, column = 1
        for address in sheet.cells.keys.sorted() {
            guard let cell = sheet.cells[address] else { continue }
            if address.row > row {
                if rectangular {
                    output += String(repeating: delimStr, count: maxCol - column)
                    let gap = address.row - row - 1
                    if gap > 0 {
                        let emptyRow = lineEnd + String(repeating: delimStr, count: maxCol - 1)
                        output += String(repeating: emptyRow, count: gap)
                    }
                    output += lineEnd
                } else {
                    output += String(repeating: lineEnd, count: address.row - row)
                }
                row = address.row
                column = 1
            }
            if address.column > column { output += String(repeating: delimStr, count: address.column - column) }
            column = address.column
            appendEscapedField(try formatCellForCSV(cell.value, options: options), delimiter: delimiter, to: &output)
        }
        if rectangular { output += String(repeating: delimStr, count: maxCol - column) }
        return output
    }

    private static func formatCellForCSV(_ value: CellValue, options: DelimitedTextOptions) throws -> String {
        switch value {
        case .blank:
            return ""
        case .text(let str):
            if shouldEscapeFormulaInjection(str, mode: options.formulaEscaping) {
                return "'" + str
            }
            return str
        case .number(let num):
            return StreamingDateCodec.formatCleanNumber(num)
        case .boolean(let flag):
            return flag ? "TRUE" : "FALSE"
        case .date(let date):
            guard (-62_135_596_800.0..<253_402_300_800.0).contains(date.timeIntervalSince1970) else {
                throw OfficeError.invalidCell("Date outside the supported calendar")
            }
            return ExcelDateEngine.formatISO8601UTC(date)
        case .error(let error):
            return error.rawValue
        }
    }

    private static func appendEscapedField(_ field: String, delimiter: Character, to output: inout String) {
        guard !field.isEmpty else { return }
        let separator = delimiter.unicodeScalars.first
        let needsQuoting = field.unicodeScalars.contains { $0 == separator || $0 == "\"" || $0 == "\n" || $0 == "\r" }
        guard needsQuoting else {
            output.append(field)
            return
        }
        output.append("\"")
        for scalar in field.unicodeScalars {
            if scalar == "\"" { output.append("\"") }
            output.unicodeScalars.append(scalar)
        }
        output.append("\"")
    }
}

// MARK: - Deterministic UTC Date Codec

enum StreamingDateCodec {
    static func formatCleanNumber(_ num: Double) -> String {
        guard num.isFinite else { return "#NUM!" }
        if num.rounded(.towardZero) == num, abs(num) < 9_007_199_254_740_992.0 {
            return String(Int64(num))
        }
        return SpreadsheetFormat.canonicalNumberString(num)
    }

    static func parseISO8601Date(_ text: String) -> Date? {
        guard let date = parseISO8601(text) else { return nil }
        if let dot = text.utf8.firstIndex(of: 46) {
            let digits = text.utf8[text.utf8.index(after: dot)...].prefix { (48...57).contains($0) }
            if digits.dropFirst(6).contains(where: { $0 != 48 }) { return nil }
        }
        return date
    }

    static func parseISO8601(_ text: String) -> Date? {
        ExcelDateEngine.parseISO8601Date(text)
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
