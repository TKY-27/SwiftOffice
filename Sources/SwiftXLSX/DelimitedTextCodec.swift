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
    /// Infers numbers, booleans, ISO 8601 dates and errors. Integers with leading zeros or more than 15 digits
    /// and decimals that would lose significant digits stay text. If `false`, everything stays text.
    public var infersTypes: Bool
    /// Removes the apostrophe that `formulaEscaping` adds. Text that was written with `.all` or `.formulasOnly` comes back
    /// exactly, also if it had apostrophes of its own.
    public var unescapesProtectedFormulas: Bool
    public var formulaEscaping: FormulaEscaping
    public var writesUTF8BOM: Bool
    public var lineEnding: LineEnding
    /// Takes a first line such as `sep=;` for the separator, as Excel does, instead of a row of data.
    public var readsSeparatorLine: Bool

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
        readsSeparatorLine = false
    }

    /// The same with `readsSeparatorLine`. Without that label, the name `DelimitedTextOptions.init` means the other one.
    @_disfavoredOverload
    public init(
        separator: Character = ",",
        infersTypes: Bool = true,
        unescapesProtectedFormulas: Bool = false,
        formulaEscaping: FormulaEscaping = .all,
        writesUTF8BOM: Bool = false,
        lineEnding: LineEnding = .crlf,
        readsSeparatorLine: Bool
    ) {
        self.init(
            separator: separator, infersTypes: infersTypes, unescapesProtectedFormulas: unescapesProtectedFormulas,
            formulaEscaping: formulaEscaping, writesUTF8BOM: writesUTF8BOM, lineEnding: lineEnding
        )
        self.readsSeparatorLine = readsSeparatorLine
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

extension Worksheet {
    /// A file's stem as a legal Excel tab name, without splitting a character at the UTF-16 limit.
    package static func delimitedSheetName(_ fileStem: String) -> String {
        var name = ""
        for character in fileStem {
            let text = String(character)
            let part = text.rangeOfCharacter(from: SheetName.forbidden) == nil && XMLWriter.containsInvalidXMLCharacters(text) == nil
                ? text : "_"
            guard name.utf16.count + part.utf16.count <= SheetName.limit else { break }
            name += part
        }
        if name.hasPrefix("'") { name.replaceSubrange(...name.startIndex, with: "_") }
        if name.hasSuffix("'") { name.removeLast(); name.append("_") }
        if SheetName(name).reserved { name += "_" }
        return SheetName(name).valid ? name : "Sheet1"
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
        // UInt8 has size/alignment 1; count >= 3 and count >= 2 guard prefix indices and rebased tail slices.
        let bomOrUTF16: String? = data.withUnsafeBytes { (rawBuf: UnsafeRawBufferPointer) -> String? in
            let bytes = rawBuf.bindMemory(to: UInt8.self)
            let count = bytes.count
            if count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
                return String(data: data.dropFirst(3), encoding: .utf8)
                    ?? decodeLatin1OrCP1252(UnsafeBufferPointer(rebasing: bytes[3..<count]))
            }
            if count >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE {
                return decodeUTF16(UnsafeBufferPointer(rebasing: bytes[2..<count]), littleEndian: true)
            }
            if count >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF {
                return decodeUTF16(UnsafeBufferPointer(rebasing: bytes[2..<count]), littleEndian: false)
            }
            return detectAndDecodeBOMLessUTF16(bytes)
        }
        if let bomOrUTF16 { return bomOrUTF16 }
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if isShiftJIS(data) { return LegacyTextCodec.decode(data, codePage: 932) }
        // UInt8 has size/alignment 1; bindMemory covers exactly data.count bytes.
        return data.withUnsafeBytes { (rawBuf: UnsafeRawBufferPointer) -> String in
            decodeLatin1OrCP1252(rawBuf.bindMemory(to: UInt8.self))
        }
    }

    private static func detectAndDecodeBOMLessUTF16(_ bytes: UnsafeBufferPointer<UInt8>) -> String? {
        let count = bytes.count
        guard count >= 4 && count.isMultiple(of: 2) else { return nil }
        let pairCount = min(count, 512) / 2
        var evenZeroCount = 0, oddZeroCount = 0
        var littleSeparators = 0, bigSeparators = 0
        func separator(_ byte: UInt8) -> Bool {
            byte == 44 || byte == 9 || byte == 59 || byte == 10 || byte == 13
        }
        // pairCount <= count / 2, so pairIdx * 2 + 1 < count for every pairIdx in 0..<pairCount.
        for pairIdx in 0..<pairCount {
            let a = bytes[pairIdx * 2], b = bytes[pairIdx * 2 + 1]
            if a == 0 {
                evenZeroCount += 1
                if separator(b) { bigSeparators += 1 }
            }
            if b == 0 {
                oddZeroCount += 1
                if separator(a) { littleSeparators += 1 }
            }
        }
        // In a CJK table the delimiters and line breaks may be the only ASCII characters.
        if littleSeparators >= 2 && bigSeparators == 0 || oddZeroCount > pairCount / 2 && evenZeroCount == 0 {
            return decodeUTF16(bytes, littleEndian: true)
        }
        if bigSeparators >= 2 && littleSeparators == 0 || evenZeroCount > pairCount / 2 && oddZeroCount == 0 {
            return decodeUTF16(bytes, littleEndian: false)
        }
        return nil
    }

    private static func decodeUTF16(_ bytes: UnsafeBufferPointer<UInt8>, littleEndian: Bool) -> String {
        let pairCount = bytes.count / 2
        var units: [UInt16] = []
        units.reserveCapacity(pairCount)
        // pairCount == bytes.count / 2, so pairIdx * 2 + 1 < bytes.count for every pairIdx in 0..<pairCount.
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

    /// The text after a first line such as `sep=;`, with the separator that it names.
    static func readSeparatorLine(_ text: String) -> (separator: Character, rest: String)? {
        var scalars = text.unicodeScalars[...]
        if scalars.first == "\u{FEFF}" { scalars.removeFirst() }
        guard String(String.UnicodeScalarView(scalars.prefix(4))).lowercased() == "sep=" else { return nil }
        scalars = scalars.dropFirst(4)
        guard let separator = scalars.popFirst(), !"\"\r\n".unicodeScalars.contains(separator) else { return nil }
        if let end = scalars.popFirst() {
            guard end == "\r" || end == "\n" else { return nil }
            if end == "\r", scalars.first == "\n" { scalars.removeFirst() }
        }
        return (Character(separator), String(String.UnicodeScalarView(scalars)))
    }

    /// Whether the text gets an apostrophe. Text that already looks like a protected formula gets one more, so that taking
    /// one away always gives the original.
    private static func needsApostrophe(_ text: String, mode: DelimitedTextOptions.FormulaEscaping) -> Bool {
        mode != .none && (isProtectedFormula(text) || looksLikeFormula(text, mode: mode))
    }

    /// Whether the text is a formula with apostrophes in front, as `needsApostrophe(_:mode:)` leads to.
    private static func isProtectedFormula(_ text: String) -> Bool {
        guard text.utf8.first == 0x27 else { return false }
        let formula = text.unicodeScalars.drop { $0 == "'" }
        return looksLikeFormula(String(String.UnicodeScalarView(formula)), mode: .all)
    }

    private static func looksLikeFormula(_ str: String, mode: DelimitedTextOptions.FormulaEscaping) -> Bool {
        let utf8 = str.utf8
        guard let b0 = utf8.first else { return false }
        // Fast path: ordinary printable ASCII that is neither whitespace nor a formula trigger.
        if b0 >= 0x21 && b0 < 0x80 {
            if b0 != 0x3D && b0 != 0x2B && b0 != 0x2D && b0 != 0x40 && b0 != 0x7C {
                return false
            }
        }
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

    private static let pow10Table: [Double] = [
        1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7,
        1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15
    ]

    static func convertUTF8Field(
        _ bytes: UnsafeBufferPointer<UInt8>,
        options: DelimitedTextOptions
    ) -> CellValue {
        let len = bytes.count
        guard len > 0 else { return options.infersTypes ? .blank : .text("") }
        let b0 = bytes[0]
        if options.unescapesProtectedFormulas && b0 == 0x27 {
            let raw = String(decoding: bytes, as: UTF8.self)
            return .text(isProtectedFormula(raw) ? String(raw.unicodeScalars.dropFirst()) : raw)
        }
        guard options.infersTypes else {
            return .text(String(decoding: bytes, as: UTF8.self))
        }
        if b0 == 0x23 { // '#'
            let raw = String(decoding: bytes, as: UTF8.self)
            if knownErrors.contains(raw), let error = ExcelError(rawValue: raw) { return .error(error) }
            return .text(raw)
        }
        // len == 4 guards bytes[1...3], len == 5 guards bytes[1...4], len >= 10 guards bytes[4].
        if len == 4 && (b0 == 0x54 || b0 == 0x74)
            && (bytes[1] | 0x20) == 0x72 && (bytes[2] | 0x20) == 0x75 && (bytes[3] | 0x20) == 0x65 {
            return .boolean(true)
        }
        if len == 5 && (b0 == 0x46 || b0 == 0x66)
            && (bytes[1] | 0x20) == 0x61 && (bytes[2] | 0x20) == 0x6C
            && (bytes[3] | 0x20) == 0x73 && (bytes[4] | 0x20) == 0x65 {
            return .boolean(false)
        }
        if (b0 >= 0x30 && b0 <= 0x39) || b0 == 0x2B || b0 == 0x2D || b0 == 0x2E {
            if let parsed = parseInferredNumberUTF8(bytes) {
                return .number(parsed)
            }
            if b0 >= 0x30 && b0 <= 0x39 && len >= 10 && bytes[4] == 0x2D {
                let raw = String(decoding: bytes, as: UTF8.self)
                if let parsedDate = StreamingDateCodec.parseISO8601Date(raw) { return .date(parsedDate) }
                return .text(raw)
            }
        }
        return .text(String(decoding: bytes, as: UTF8.self))
    }

    static func convertField(_ raw: String, options: DelimitedTextOptions) -> CellValue {
        var copy = raw
        return copy.withUTF8 { convertUTF8Field($0, options: options) }
    }

    private static func parseInferredNumber(_ raw: String) -> Double? {
        var copy = raw
        return copy.withUTF8 { parseInferredNumberUTF8($0) }
    }

    private static func parseInferredNumberUTF8(_ utf8: UnsafeBufferPointer<UInt8>) -> Double? {
        let end = utf8.count
        guard end > 0 else { return nil }
        var idx = 0
        let isNegative = utf8[idx] == 0x2D
        if isNegative || utf8[idx] == 0x2B { idx += 1 }
        guard idx < end else { return nil }

        let sigStart = idx
        var intDigits = 0
        var mantissa: UInt64 = 0
        while idx < end && utf8[idx] >= 0x30 && utf8[idx] <= 0x39 {
            intDigits += 1
            if intDigits <= 15 {
                mantissa = mantissa * 10 + UInt64(utf8[idx] - 0x30)
            }
            idx += 1
        }
        if intDigits > 1 && utf8[sigStart] == 0x30 { return nil }
        if intDigits > 15 && idx == end { return nil }

        var fracDigits = 0
        if idx < end && utf8[idx] == 0x2E {
            idx += 1
            while idx < end && utf8[idx] >= 0x30 && utf8[idx] <= 0x39 {
                fracDigits += 1
                if intDigits + fracDigits <= 15 {
                    mantissa = mantissa * 10 + UInt64(utf8[idx] - 0x30)
                }
                idx += 1
            }
        }
        guard intDigits > 0 || fracDigits > 0 else { return nil }

        // Exact single-rounding IEEE-754 fast path: both mantissa (< 10^15 < 2^53) and 10^fracDigits are exact.
        if idx == end && intDigits + fracDigits <= 15 {
            let absVal = fracDigits == 0 ? Double(mantissa) : (Double(mantissa) / pow10Table[fracDigits])
            return isNegative ? -absVal : absVal
        }

        if idx < end && (utf8[idx] == 0x65 || utf8[idx] == 0x45) {
            idx += 1
            if idx < end && (utf8[idx] == 0x2B || utf8[idx] == 0x2D) { idx += 1 }
            let expStart = idx
            while idx < end && utf8[idx] >= 0x30 && utf8[idx] <= 0x39 { idx += 1 }
            guard idx > expStart else { return nil }
        }
        guard idx == end else { return nil }
        let raw = String(decoding: utf8, as: UTF8.self)
        guard let val = Double(raw), val.isFinite else { return nil }
        if intDigits + fracDigits > 15 || !val.isNormal {
            guard significantDigits(raw) == significantDigits(String(val)) else { return nil }
        }
        return val
    }

    // The parsed value fixes the scale. Compare the digits independently of decimal point and exponent spelling.
    private static func significantDigits(_ text: String) -> [UInt8] {
        let mantissa = text.utf8.prefix { $0 != 69 && $0 != 101 }
        guard let first = mantissa.firstIndex(where: { (49...57).contains($0) }),
              let last = mantissa.lastIndex(where: { (49...57).contains($0) }) else { return [] }
        // The shortest Double has at most 17 digits. Keep one extra to detect longer inputs, plus a possible dot.
        return mantissa[first...last].prefix(19).filter { $0 != 46 }
    }

    /// Write only populated cells and intervening separators, including for sparse sheets.
    static func serialize(_ sheet: Worksheet, options: DelimitedTextOptions) throws -> String {
        var losses: DelimitedTextLosses?
        return try serialize(sheet, options: options, losses: &losses)
    }

    /// Also counts what reading the text again does not give back, unless `losses` is `nil`.
    static func serialize(
        _ sheet: Worksheet, options: DelimitedTextOptions, losses: inout DelimitedTextLosses?
    ) throws -> String {
        let sepScalar = try options.checkedSeparator()
        let sepBytes = Array(String(sepScalar).utf8)
        let lineEndBytes = Array(options.lineEnding.rawValue.utf8)
        var out: [UInt8] = []
        if options.writesUTF8BOM { out.append(contentsOf: [0xEF, 0xBB, 0xBF]) }
        guard !sheet.cells.isEmpty else { return String(decoding: out, as: UTF8.self) }

        var sortedAddrs = Array(sheet.cells.keys)
        sortedAddrs.sort()
        let maxRow = sortedAddrs.last?.row ?? 0
        var maxCol = 0
        for address in sortedAddrs where address.column > maxCol { maxCol = address.column }
        guard maxRow > 0 && maxCol > 0 else { return "" }

        if sortedAddrs.count <= Int.max / 12 { out.reserveCapacity(sortedAddrs.count * 12) }

        // If padding alone would exceed the part limit, omit trailing empty fields.
        // Keep leading columns and empty records so populated cells retain their coordinates.
        let paddingLimit = SecurityLimits.standard.maxEntryUncompressedSize / sepBytes.count
        let rectangular = maxCol - 1 <= paddingLimit / maxRow
        let asciiSep: UInt8? = sepBytes.count == 1 ? sepBytes[0] : nil
        var row = 1, column = 1
        for address in sortedAddrs {
            guard let cell = sheet.cells[address] else { continue }
            if address.row > row {
                if rectangular {
                    appendRepeated(sepBytes, count: maxCol - column, into: &out)
                    let gap = address.row - row - 1
                    if gap > 0 {
                        var emptyRow = lineEndBytes
                        appendRepeated(sepBytes, count: maxCol - 1, into: &emptyRow)
                        appendRepeated(emptyRow, count: gap, into: &out)
                    }
                    out.append(contentsOf: lineEndBytes)
                } else {
                    appendRepeated(lineEndBytes, count: address.row - row, into: &out)
                }
                row = address.row
                column = 1
            }
            if address.column > column {
                if let asciiSep, address.column - column == 1 {
                    out.append(asciiSep)
                } else {
                    appendRepeated(sepBytes, count: address.column - column, into: &out)
                }
            }
            column = address.column
            let field = try formatCellForCSV(cell.value, options: options)
            appendEscapedFieldUTF8(field, asciiSep: asciiSep, sepScalar: sepScalar, into: &out)
            losses?.check(cell.value, at: address, writtenAs: field, options: options)
        }
        // A last line without any character would not be a line.
        if column == 1, !rectangular || maxCol == 1, sheet[row, 1]?.value == .text("") { out.append(contentsOf: [0x22, 0x22]) }
        if rectangular { appendRepeated(sepBytes, count: maxCol - column, into: &out) }
        return String(decoding: out, as: UTF8.self)
    }

    @inline(__always)
    private static func appendRepeated(_ bytes: [UInt8], count: Int, into out: inout [UInt8]) {
        guard count > 0, !bytes.isEmpty else { return }
        if bytes.count == 1 {
            let b = bytes[0]
            for _ in 0..<count { out.append(b) }
            return
        }
        for _ in 0..<count { out.append(contentsOf: bytes) }
    }

    private static func appendEscapedFieldUTF8(
        _ field: String,
        asciiSep: UInt8?,
        sepScalar: UnicodeScalar,
        into out: inout [UInt8]
    ) {
        guard !field.isEmpty else { return }
        // Where the comma is the decimal separator, Excel splits a .csv file at semicolons, and `x;=cmd` would give a formula.
        // Quotes only help at the start of a line: a program that splits elsewhere takes later ones for text. A tab means the
        // same everywhere.
        let quotesOthers = asciiSep != 0x09
        var copy = field
        copy.withUTF8 { buf in
            // At the start of the text, U+FEFF would be taken for a byte order mark.
            var needsQuoting = buf.starts(with: [0xEF, 0xBB, 0xBF]) || asciiSep == nil && field.unicodeScalars.contains(sepScalar)
            for b in buf where b == asciiSep || b == 0x22 || b == 0x0A || b == 0x0D
                || quotesOthers && (b == 0x2C || b == 0x3B || b == 0x09) {
                needsQuoting = true
                break
            }
            guard needsQuoting else {
                out.append(contentsOf: buf)
                return
            }
            out.append(0x22) // '"'
            for b in buf {
                if b == 0x22 { out.append(0x22) }
                out.append(b)
            }
            out.append(0x22) // '"'
        }
    }

    /// Such as `1.234567890123456e+15`. Long identifiers look like plain digits, so those read as text.
    private static func scientificInteger(_ number: Double) -> String {
        let text = String(number)
        guard !text.contains("e") else { return text }
        let digits = text.dropLast(2).drop { $0 == "-" }
        let fraction = digits.dropFirst().reversed().drop { $0 == "0" }.reversed()
        return (number < 0 ? "-" : "") + digits.prefix(1) + (fraction.isEmpty ? "" : "." + String(fraction))
            + "e+\(digits.count - 1)"
    }

    /// What stands in the text for the value, without quotes.
    static func formatCellForCSV(_ value: CellValue, options: DelimitedTextOptions) throws -> String {
        switch value {
        case .blank:
            return ""
        case .text(let str):
            return needsApostrophe(str, mode: options.formulaEscaping) ? "'" + str : str
        case .number(let num):
            if num.isZero && num.sign == .minus { return "-0" }
            guard let integer = Int64(exactly: num) else { return SpreadsheetFormat.losslessXMLNumberString(num) }
            return abs(num) < 1e15 ? String(integer) : scientificInteger(num)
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
}

/// Cells that plain CSV or TSV does not give back as they were, when it is read with the same options.
package struct DelimitedTextLosses: Sendable {
    package struct Cells: Sendable {
        package private(set) var count = 0
        /// The first one in the order of rows.
        package private(set) var first: CellAddress?

        mutating func add(_ address: CellAddress) {
            count += 1
            first = first.map { min($0, address) } ?? address
        }
    }

    /// For example the text `007` stays, but the text `12` becomes a number.
    package var changedType = Cells()
    /// Text that got an apostrophe because a spreadsheet program would run it as a formula.
    package var protectedText = Cells()

    fileprivate mutating func check(
        _ value: CellValue, at address: CellAddress, writtenAs field: String, options: DelimitedTextOptions
    ) {
        // An empty text looks like no content anywhere.
        guard !field.isEmpty else { return }
        switch value {
        case .text(let text) where !field.isExactly(text): protectedText.add(address)
        // The same to the microsecond.
        case .date: if options.infersTypes { break } else { changedType.add(address) }
        default: if DelimitedTextCodec.convertField(field, options: options) != value { changedType.add(address) }
        }
    }
}

extension Worksheet {
    /// The text of `csv(options:)` with what it cannot give back.
    package func csvWithLosses(options: DelimitedTextOptions) throws -> (csv: String, losses: DelimitedTextLosses) {
        var losses: DelimitedTextLosses? = DelimitedTextLosses()
        let text = try DelimitedTextCodec.serialize(self, options: options, losses: &losses)
        return (text, losses ?? DelimitedTextLosses())
    }
}

// MARK: - Deterministic UTC Date Codec

enum StreamingDateCodec {
    static func parseISO8601Date(_ text: String) -> Date? {
        guard let date = ExcelDateEngine.parseISO8601Date(text) else { return nil }
        if let dot = text.utf8.firstIndex(of: 46) {
            let digits = text.utf8[text.utf8.index(after: dot)...].prefix { (48...57).contains($0) }
            if digits.dropFirst(6).contains(where: { $0 != 48 }) { return nil }
        }
        return date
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
