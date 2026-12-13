import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftPPTX
import SwiftXLSX

/// Importers for legacy Microsoft Office binary formats (`[MS-XLS]`, `[MS-XLSB]`, `[MS-DOC]`, `[MS-PPT]`).
public enum LegacyBinaryImporter: Sendable {
    /// Imports a legacy BIFF8 `.xls` workbook from an OLE2/CFB container.
    public static func importXLS(
        from cfb: CFBContainer,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Workbook {
        try LegacyCFBHelper.rejectIfEncryptedContainer(cfb)
        return try BIFF8WorkbookImporter(cfb: cfb, limits: limits).parse()
    }

    /// Imports a binary `[MS-XLSB]` `.xlsb` workbook from an OPC package.
    public static func importXLSB(
        from package: OPCPackage,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Workbook {
        try XLSBWorkbookImporter(package: package, limits: limits).parse()
    }

    /// Imports a legacy Word 97-2003 `[MS-DOC]` `.doc` document from an OLE2/CFB container.
    public static func importDOC(
        from cfb: CFBContainer,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> WordDocument {
        try LegacyCFBHelper.rejectIfEncryptedContainer(cfb)
        return try DOCBinaryImporter(cfb: cfb, limits: limits).parse()
    }

    /// Imports a legacy PowerPoint 97-2003 `[MS-PPT]` `.ppt` presentation from an OLE2/CFB container.
    public static func importPPT(
        from cfb: CFBContainer,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Presentation {
        try LegacyCFBHelper.rejectIfEncryptedContainer(cfb)
        return try PPTBinaryImporter(cfb: cfb, limits: limits).parse()
    }
}

// MARK: - Overflow-Safe Binary Primitives & Text Codecs

private struct BinaryCursor: Sendable {
    let data: Data
    let base: Int
    let count: Int
    var offset: Int

    init(_ data: Data) {
        self.data = Data(data)
        self.base = 0
        self.count = self.data.count
        self.offset = 0
    }

    var remaining: Int { count - offset }

    func hasBytes(_ needed: Int) -> Bool {
        needed >= 0 && offset >= 0 && offset <= count && needed <= count - offset
    }

    mutating func skip(_ length: Int) throws(OfficeError) {
        guard hasBytes(length) else { throw .invalidArchive("Unexpected end of legacy binary stream") }
        offset += length
    }

    mutating func readSlice(_ length: Int) throws(OfficeError) -> Data.SubSequence {
        guard hasBytes(length) else { throw .invalidArchive("Unexpected end of legacy binary slice") }
        let start = base + offset
        offset += length
        return data[start ..< (start + length)]
    }

    mutating func readUInt8() throws(OfficeError) -> UInt8 {
        guard hasBytes(1) else { throw .invalidArchive("Unexpected end of stream reading UInt8") }
        let value = data[base + offset]
        offset += 1
        return value
    }

    mutating func readUInt16LE() throws(OfficeError) -> UInt16 {
        guard hasBytes(2) else { throw .invalidArchive("Unexpected end of stream reading UInt16") }
        let pos = base + offset
        offset += 2
        return UInt16(data[pos]) | (UInt16(data[pos + 1]) << 8)
    }

    mutating func readInt16LE() throws(OfficeError) -> Int16 {
        Int16(bitPattern: try readUInt16LE())
    }

    mutating func readUInt32LE() throws(OfficeError) -> UInt32 {
        guard hasBytes(4) else { throw .invalidArchive("Unexpected end of stream reading UInt32") }
        let pos = base + offset
        offset += 4
        let low = UInt32(data[pos]) | (UInt32(data[pos + 1]) << 8)
        let high = (UInt32(data[pos + 2]) << 16) | (UInt32(data[pos + 3]) << 24)
        return low | high
    }

    mutating func readInt32LE() throws(OfficeError) -> Int32 {
        Int32(bitPattern: try readUInt32LE())
    }

    mutating func readUInt64LE() throws(OfficeError) -> UInt64 {
        let low = UInt64(try readUInt32LE())
        let high = UInt64(try readUInt32LE())
        return low | (high << 32)
    }

    mutating func readFloat64LE() throws(OfficeError) -> Double {
        Double(bitPattern: try readUInt64LE())
    }

    static func canRead(_ data: Data, at offset: Int, length: Int) -> Bool {
        offset >= 0 && length >= 0 && offset <= data.count && length <= data.count - offset
    }

    static func uint16LE(_ data: Data, at offset: Int) throws(OfficeError) -> UInt16 {
        guard canRead(data, at: offset, length: 2) else {
            throw .invalidArchive("Out-of-bounds UInt16 read in binary stream")
        }
        let pos = data.startIndex + offset
        return UInt16(data[pos]) | (UInt16(data[pos + 1]) << 8)
    }

    static func uint32LE(_ data: Data, at offset: Int) throws(OfficeError) -> UInt32 {
        guard canRead(data, at: offset, length: 4) else {
            throw .invalidArchive("Out-of-bounds UInt32 read in binary stream")
        }
        let pos = data.startIndex + offset
        let low = UInt32(data[pos]) | (UInt32(data[pos + 1]) << 8)
        let high = (UInt32(data[pos + 2]) << 16) | (UInt32(data[pos + 3]) << 24)
        return low | high
    }

    static func int32LE(_ data: Data, at offset: Int) throws(OfficeError) -> Int32 {
        Int32(bitPattern: try uint32LE(data, at: offset))
    }

    static func slice(_ data: Data, at offset: Int, length: Int) throws(OfficeError) -> Data.SubSequence {
        guard canRead(data, at: offset, length: length) else {
            throw .invalidArchive("Out-of-bounds slice read in binary stream")
        }
        let start = data.startIndex + offset
        return data[start ..< (start + length)]
    }
}

private enum LegacyTextCodec {
    private static let cp1252Table: [UInt16] = [
        0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
        0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
        0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
        0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178
    ]

    static func decodeCP1252(_ bytes: Data.SubSequence) -> String {
        if bytes.isEmpty { return "" }
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count)
        for byte in bytes {
            units.append((byte >= 0x80 && byte <= 0x9F) ? cp1252Table[Int(byte - 0x80)] : UInt16(byte))
        }
        return String(decoding: units, as: UTF16.self)
    }

    static func decodeLatin1(_ bytes: Data.SubSequence) -> String {
        if bytes.isEmpty { return "" }
        let units = bytes.map { UInt16($0) }
        return String(decoding: units, as: UTF16.self)
    }

    static func decodeUTF16LE(_ bytes: Data.SubSequence) -> String {
        let pairCount = bytes.count / 2
        if pairCount == 0 { return "" }
        var units: [UInt16] = []
        units.reserveCapacity(pairCount)
        var idx = bytes.startIndex
        for _ in 0 ..< pairCount {
            let low = UInt16(bytes[idx])
            let high = UInt16(bytes[bytes.index(after: idx)]) << 8
            units.append(low | high)
            idx = bytes.index(idx, offsetBy: 2)
        }
        return String(decoding: units, as: UTF16.self)
    }

    static func trimNullTerminator(_ text: String) -> String {
        guard let nullIdx = text.firstIndex(of: "\0") else { return text }
        return String(text[..<nullIdx])
    }
}

private enum LegacyCFBHelper {
    static func rejectIfEncryptedContainer(_ cfb: CFBContainer) throws(OfficeError) {
        for entry in cfb.rootEntryNames {
            let lower = entry.lowercased()
            if lower == "encryptedpackage" || lower == "encryptioninfo" || lower == "encryptedsummary" {
                throw .encryptedDocument("Encrypted Office CFB container")
            }
        }
    }

    static func findStream(_ names: [String], in cfb: CFBContainer) -> Data? {
        for candidate in names {
            if let exact = cfb.streamData(atPath: candidate) { return exact }
        }
        let available = Array(cfb.rootEntryNames)
        for candidate in names {
            for entry in available where entry.caseInsensitiveCompare(candidate) == .orderedSame {
                if let matched = cfb.streamData(atPath: entry) { return matched }
            }
        }
        return nil
    }

    static func readSummaryProperties(from cfb: CFBContainer) -> DocumentProperties {
        var props = DocumentProperties()
        guard let stream = findStream(["\u{0005}SummaryInformation"], in: cfb), stream.count >= 48,
              let byteOrder = try? BinaryCursor.uint16LE(stream, at: 0), byteOrder == 0xFFFE,
              let sectionCount = try? BinaryCursor.uint32LE(stream, at: 24), sectionCount >= 1,
              let sectionOffset32 = try? BinaryCursor.uint32LE(stream, at: 44) else {
            return props
        }
        let secBase = Int(sectionOffset32)
        guard let propCount = try? BinaryCursor.uint32LE(stream, at: secBase + 4) else { return props }
        for idx in 0 ..< min(Int(propCount), 64) {
            let pairPos = secBase + 8 + idx * 8
            guard let propID = try? BinaryCursor.uint32LE(stream, at: pairPos),
                  let valRel = try? BinaryCursor.uint32LE(stream, at: pairPos + 4) else {
                break
            }
            if let text = readTypedPropertyString(stream, at: secBase + Int(valRel)), !text.isEmpty {
                applySummaryProperty(propID: propID, value: text, to: &props)
            }
        }
        return props
    }

    private static func readTypedPropertyString(_ stream: Data, at offset: Int) -> String? {
        guard let vtType = try? BinaryCursor.uint16LE(stream, at: offset),
              let count32 = try? BinaryCursor.uint32LE(stream, at: offset + 4) else {
            return nil
        }
        let rawCount = Int(count32)
        guard rawCount > 0, rawCount <= 65_536 else { return nil }
        if vtType == 0x001E, let slice = try? BinaryCursor.slice(stream, at: offset + 8, length: rawCount) {
            return LegacyTextCodec.trimNullTerminator(LegacyTextCodec.decodeCP1252(slice))
        }
        if vtType == 0x001F, let slice = try? BinaryCursor.slice(stream, at: offset + 8, length: rawCount * 2) {
            return LegacyTextCodec.trimNullTerminator(LegacyTextCodec.decodeUTF16LE(slice))
        }
        return nil
    }

    private static func applySummaryProperty(propID: UInt32, value: String, to props: inout DocumentProperties) {
        switch propID {
        case 2: props.title = value
        case 3: props.subject = value
        case 4: props.author = value
        case 5:
            props.keywords = value
                .split(whereSeparator: { $0 == "," || $0 == ";" })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        case 6: props.description = value
        case 8: props.lastModifiedBy = value
        default: break
        }
    }
}

// MARK: - Shared Spreadsheet Binary Helpers (BIFF8 & XLSB)

private struct BIFFHyperlinkPatch: Sendable {
    var startRow: Int
    var endRow: Int
    var startCol: Int
    var endCol: Int
    var target: String
}

private enum BIFFSpec {
    static func decodeRK(_ raw: UInt32) -> Double {
        let divideBy100 = (raw & 0x01) != 0
        let isSignedInt = (raw & 0x02) != 0
        var number = isSignedInt
            ? Double(Int32(bitPattern: raw) >> 2)
            : Double(bitPattern: UInt64(raw & 0xFFFF_FFFC) << 32)
        if divideBy100 { number /= 100.0 }
        return number
    }

    static func errorString(for code: UInt8) -> String {
        switch code {
        case 0x00: return "#NULL!"
        case 0x07: return "#DIV/0!"
        case 0x0F: return "#VALUE!"
        case 0x17: return "#REF!"
        case 0x1D: return "#NAME?"
        case 0x24: return "#NUM!"
        case 0x2A: return "#N/A"
        case 0x2B: return "#GETTING_DATA"
        default: return "#VALUE!"
        }
    }

    static func cellValue(forNumber value: Double) -> CellValue {
        (value.isNaN || value.isInfinite) ? .error("#NUM!") : .number(value)
    }

    static func applyHyperlinks(_ patches: [BIFFHyperlinkPatch], to sheet: inout Worksheet) {
        for patch in patches {
            for row in patch.startRow ... min(patch.endRow, patch.startRow + 256) {
                for col in patch.startCol ... min(patch.endCol, patch.startCol + 64) {
                    let prev = sheet[row, col] ?? Cell(.blank)
                    sheet[row, col] = Cell(prev.value, style: prev.style, formula: prev.formula, hyperlink: patch.target)
                }
            }
        }
    }

    static let builtInFormats: [UInt16: String] = [
        1: "0", 2: "0.00", 3: "#,##0", 4: "#,##0.00",
        5: "$#,##0_);($#,##0)", 6: "$#,##0_);[Red]($#,##0)",
        7: "$#,##0.00_);($#,##0.00)", 8: "$#,##0.00_);[Red]($#,##0.00)",
        9: "0%", 10: "0.00%", 11: "0.00E+00", 12: "# ?/?", 13: "# ??/??",
        14: "m/d/yy", 15: "d-mmm-yy", 16: "d-mmm", 17: "mmm-yy",
        18: "h:mm AM/PM", 19: "h:mm:ss AM/PM", 20: "h:mm", 21: "h:mm:ss",
        22: "m/d/yy h:mm", 37: "#,##0 ;(#,##0)", 38: "#,##0 ;[Red](#,##0)",
        39: "#,##0.00;(#,##0.00)", 40: "#,##0.00;[Red](#,##0.00)",
        45: "mm:ss", 46: "[h]:mm:ss", 47: "mmss.0", 48: "##0.0E+0", 49: "@"
    ]

    static func defaultPalette() -> [UInt16: String] {
        let hexColors: [String] = [
            "000000", "FFFFFF", "FF0000", "00FF00", "0000FF", "FFFF00", "FF00FF", "00FFFF",
            "800000", "008000", "000080", "808000", "800080", "008080", "C0C0C0", "808080",
            "9999FF", "993366", "FFFFCC", "CCFFFF", "660066", "FF8080", "0066CC", "CCCCFF",
            "000080", "FF00FF", "FFFF00", "00FFFF", "800080", "800000", "008080", "0000FF",
            "00CCFF", "CCFFFF", "CCFFCC", "FFFF99", "99CCFF", "FF99CC", "CC99FF", "FFCC99",
            "3366FF", "33CCCC", "99CC00", "FFCC00", "FF9900", "FF6600", "666699", "969696",
            "003366", "339966", "003300", "333300", "993300", "993366", "333399", "333333"
        ]
        var table: [UInt16: String] = [0: "000000", 1: "FFFFFF", 64: "000000"]
        for (idx, hex) in hexColors.enumerated() { table[UInt16(8 + idx)] = hex }
        return table
    }

    static func formatRGB(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> String {
        let digits: [UInt8] = Array("0123456789ABCDEF".utf8)
        let bytes: [UInt8] = [
            digits[Int(red >> 4)], digits[Int(red & 0x0F)],
            digits[Int(green >> 4)], digits[Int(green & 0x0F)],
            digits[Int(blue >> 4)], digits[Int(blue & 0x0F)]
        ]
        return String(decoding: bytes, as: UTF8.self)
    }

    static func collectContinueSegments(
        first: Data.SubSequence,
        cursor: inout BinaryCursor
    ) throws(OfficeError) -> [Data.SubSequence] {
        var segments: [Data.SubSequence] = [first]
        while cursor.hasBytes(4) {
            let saved = cursor.offset
            let nextType = try cursor.readUInt16LE()
            let nextLen = Int(try cursor.readUInt16LE())
            if nextType == 0x003C {
                segments.append(try cursor.readSlice(nextLen))
            } else {
                cursor.offset = saved
                break
            }
        }
        return segments
    }
}

// MARK: - 1. [MS-XLS] BIFF8 Importer

private struct BIFFFontRecord: Sendable {
    var name: String?
    var sizePoints: Double?
    var colorIndex: UInt16
    var isBold: Bool
    var isItalic: Bool
}

private struct BIFFXFRecord: Sendable {
    var fontIndex: UInt16
    var formatIndex: UInt16
    var fillPattern: UInt8
    var fillForeColor: UInt16
}

private struct BIFFBoundSheet: Sendable {
    var streamOffset: Int
    var hiddenState: UInt8
    var sheetType: UInt8
    var name: String
}

private struct BIFFCellCoord: Sendable {
    var row: Int
    var col: Int
    var xfIndex: Int
}

private struct BIFFGlobalsState: Sendable {
    var uses1904DateSystem = false
    var palette: [UInt16: String] = BIFFSpec.defaultPalette()
    var formats: [UInt16: String] = BIFFSpec.builtInFormats
    var fonts: [BIFFFontRecord] = []
    var xfRecords: [BIFFXFRecord] = []
    var boundSheets: [BIFFBoundSheet] = []
    var sharedStrings: [String] = []
    var resolvedStyles: [CellStyle?] = []
}

private struct BIFFSegmentedReader {
    let segments: [Data.SubSequence]
    var segIndex: Int = 0
    var segOffset: Int = 0

    private mutating func advanceToNonEmptySegment() -> Bool {
        while segIndex < segments.count {
            if segOffset < segments[segIndex].count { return true }
            segIndex += 1
            segOffset = 0
        }
        return false
    }

    mutating func readRawUInt8() throws(OfficeError) -> UInt8 {
        guard advanceToNonEmptySegment() else {
            throw .invalidArchive("Unexpected end of segmented BIFF8 record")
        }
        let seg = segments[segIndex]
        let byte = seg[seg.startIndex + segOffset]
        segOffset += 1
        return byte
    }

    mutating func readRawUInt16LE() throws(OfficeError) -> UInt16 {
        let low = UInt16(try readRawUInt8())
        let high = UInt16(try readRawUInt8()) << 8
        return low | high
    }

    mutating func readRawUInt32LE() throws(OfficeError) -> UInt32 {
        let low = UInt32(try readRawUInt16LE())
        let high = UInt32(try readRawUInt16LE()) << 16
        return low | high
    }

    mutating func skipRawBytes(_ byteCount: Int) throws(OfficeError) {
        guard byteCount >= 0 else { throw .invalidArchive("Negative skip count in BIFF8 stream") }
        var remaining = byteCount
        while remaining > 0 {
            guard advanceToNonEmptySegment() else {
                throw .invalidArchive("Truncated rich/phonetic tail in BIFF8 SST")
            }
            let step = min(remaining, segments[segIndex].count - segOffset)
            segOffset += step
            remaining -= step
        }
    }

    mutating func readXLUnicodeRichExtendedString() throws(OfficeError) -> String {
        let charCount = Int(try readRawUInt16LE())
        let flags = try readRawUInt8()
        var isUTF16 = (flags & 0x01) != 0
        let runCount = (flags & 0x08) != 0 ? Int(try readRawUInt16LE()) : 0
        let extByteCount = (flags & 0x04) != 0 ? Int(try readRawUInt32LE()) : 0
        let output = try decodeSplitCharacters(charCount: charCount, isUTF16: &isUTF16)
        if runCount > 0 { try skipRawBytes(runCount * 4) }
        if extByteCount > 0 { try skipRawBytes(extByteCount) }
        return output
    }

    private mutating func decodeSplitCharacters(
        charCount: Int,
        isUTF16: inout Bool
    ) throws(OfficeError) -> String {
        var output = ""
        var remainingChars = charCount
        while remainingChars > 0 {
            guard segIndex < segments.count else {
                throw .invalidArchive("Truncated character payload in BIFF8 CONTINUE record")
            }
            if segOffset >= segments[segIndex].count {
                segIndex += 1
                segOffset = 0
                guard advanceToNonEmptySegment() else {
                    throw .invalidArchive("Missing BIFF8 CONTINUE payload for split string")
                }
                isUTF16 = ((try readRawUInt8()) & 0x01) != 0
            }
            let seg = segments[segIndex]
            let availBytes = seg.count - segOffset
            if isUTF16 {
                let availChars = availBytes / 2
                if availChars == 0 {
                    _ = try readRawUInt8()
                    continue
                }
                let take = min(remainingChars, availChars)
                let start = seg.startIndex + segOffset
                output += LegacyTextCodec.decodeUTF16LE(seg[start ..< (start + take * 2)])
                segOffset += take * 2
                remainingChars -= take
            } else {
                let take = min(remainingChars, availBytes)
                let start = seg.startIndex + segOffset
                output += LegacyTextCodec.decodeCP1252(seg[start ..< (start + take)])
                segOffset += take
                remainingChars -= take
            }
        }
        return output
    }
}

private struct BIFF8WorkbookImporter {
    let cfb: CFBContainer
    let limits: SecurityLimits

    func parse() throws(OfficeError) -> Workbook {
        guard let stream = LegacyCFBHelper.findStream(["Workbook", "Book"], in: cfb), stream.count >= 8 else {
            throw .invalidArchive("Missing Workbook/Book stream in BIFF8 container")
        }
        let firstRec = try BinaryCursor.uint16LE(stream, at: 0)
        guard firstRec == 0x0809 || firstRec == 0x0409 || firstRec == 0x0209 else {
            throw .invalidArchive("Invalid BIFF BOF signature in Workbook stream")
        }
        var globals = BIFFGlobalsState()
        try parseWorkbookGlobals(stream: stream, globals: &globals)
        globals.resolvedStyles = buildResolvedStyles(from: globals)

        let sheetParser = BIFF8WorksheetParser(stream: stream, globals: globals)
        var worksheets: [Worksheet] = []
        for bound in globals.boundSheets where bound.sheetType == 0x00 {
            worksheets.append(try sheetParser.parse(bound: bound))
        }
        return Workbook(
            sheets: worksheets,
            uses1904DateSystem: globals.uses1904DateSystem,
            properties: LegacyCFBHelper.readSummaryProperties(from: cfb)
        )
    }

    private func parseWorkbookGlobals(stream: Data, globals: inout BIFFGlobalsState) throws(OfficeError) {
        var cursor = BinaryCursor(stream)
        let bofType = try cursor.readUInt16LE()
        let bofLen = Int(try cursor.readUInt16LE())
        guard bofType == 0x0809 || bofType == 0x0409 || bofType == 0x0209 else {
            throw .invalidArchive("Workbook Globals does not begin with BOF")
        }
        try cursor.skip(bofLen)

        while cursor.hasBytes(4) {
            let recType = try cursor.readUInt16LE()
            let recLen = Int(try cursor.readUInt16LE())
            if recType == 0x002F { throw .encryptedDocument("Legacy BIFF8 encrypted workbook") }
            let payload = try cursor.readSlice(recLen)
            if recType == 0x000A { break }
            if recType == 0x00FC {
                let segments = try BIFFSpec.collectContinueSegments(first: payload, cursor: &cursor)
                globals.sharedStrings = try parseSST(segments: segments)
            } else {
                try applyGlobalsRecord(recType: recType, payload: payload, globals: &globals)
            }
        }
    }

    private func applyGlobalsRecord(
        recType: UInt16,
        payload: Data.SubSequence,
        globals: inout BIFFGlobalsState
    ) throws(OfficeError) {
        var reader = BinaryCursor(payload)
        switch recType {
        case 0x0022 where reader.remaining >= 2:
            globals.uses1904DateSystem = (try reader.readUInt16LE()) == 1
        case 0x0092 where reader.remaining >= 2:
            let colorCount = min(Int(try reader.readUInt16LE()), reader.remaining / 4)
            for idx in 0 ..< colorCount {
                let red = try reader.readUInt8()
                let green = try reader.readUInt8()
                let blue = try reader.readUInt8()
                _ = try reader.readUInt8()
                globals.palette[UInt16(8 + idx)] = BIFFSpec.formatRGB(red, green, blue)
            }
        case 0x0031, 0x0231:
            try decodeFontRecord(reader: &reader, globals: &globals)
        case 0x041E where reader.remaining >= 5:
            let fmtIdx = try reader.readUInt16LE()
            var segReader = BIFFSegmentedReader(segments: [payload[(payload.startIndex + 2)...]])
            let fmtCode = try segReader.readXLUnicodeRichExtendedString()
            if !fmtCode.isEmpty { globals.formats[fmtIdx] = fmtCode }
        case 0x00E0 where reader.remaining >= 20:
            let fontIdx = try reader.readUInt16LE()
            let fmtIdx = try reader.readUInt16LE()
            try reader.skip(10)
            let border2 = try reader.readUInt32LE()
            let fillColors = try reader.readUInt16LE()
            globals.xfRecords.append(BIFFXFRecord(
                fontIndex: fontIdx,
                formatIndex: fmtIdx,
                fillPattern: UInt8((border2 >> 26) & 0x3F),
                fillForeColor: fillColors & 0x007F
            ))
        case 0x0085 where reader.remaining >= 7:
            let plyPos = Int(try reader.readUInt32LE())
            let hsState = try reader.readUInt8()
            let sheetType = try reader.readUInt8()
            let name = try readShortUnicodeString(from: &reader)
            globals.boundSheets.append(BIFFBoundSheet(
                streamOffset: plyPos,
                hiddenState: hsState,
                sheetType: sheetType,
                name: name
            ))
        default:
            break
        }
    }

    private func decodeFontRecord(reader: inout BinaryCursor, globals: inout BIFFGlobalsState) throws(OfficeError) {
        guard reader.remaining >= 15 else { return }
        let heightTwips = try reader.readUInt16LE()
        let grbit = try reader.readUInt16LE()
        let colorIdx = try reader.readUInt16LE()
        let weight = try reader.readUInt16LE()
        try reader.skip(6)
        let name = try readShortUnicodeString(from: &reader)
        if globals.fonts.count == 4 {
            globals.fonts.append(BIFFFontRecord(colorIndex: 0x7FFF, isBold: false, isItalic: false))
        }
        globals.fonts.append(BIFFFontRecord(
            name: name.isEmpty ? nil : name,
            sizePoints: heightTwips > 0 ? Double(heightTwips) / 20.0 : nil,
            colorIndex: colorIdx,
            isBold: weight >= 700,
            isItalic: (grbit & 0x0002) != 0
        ))
    }

    private func parseSST(segments: [Data.SubSequence]) throws(OfficeError) -> [String] {
        var segReader = BIFFSegmentedReader(segments: segments)
        _ = try segReader.readRawUInt32LE()
        let uniqueCount = Int(try segReader.readRawUInt32LE())
        guard uniqueCount >= 0 else { throw .invalidArchive("Invalid negative SST count in BIFF8 workbook") }
        guard uniqueCount <= max(65_536, limits.maxXMLNodeCount * 4) else {
            throw .securityLimitExceeded("BIFF8 SST entry count exceeds configured security limit")
        }
        let totalBytes = segments.reduce(0) { $0 + $1.count }
        var strings: [String] = []
        strings.reserveCapacity(min(uniqueCount, max(16, totalBytes / 3)))
        for _ in 0 ..< uniqueCount {
            strings.append(try segReader.readXLUnicodeRichExtendedString())
        }
        return strings
    }

    private func readShortUnicodeString(from reader: inout BinaryCursor) throws(OfficeError) -> String {
        let charCount = Int(try reader.readUInt8())
        if charCount == 0 {
            if reader.hasBytes(1) { _ = try reader.readUInt8() }
            return ""
        }
        let flags = try reader.readUInt8()
        let runCount = (flags & 0x08) != 0 ? Int(try reader.readUInt16LE()) : 0
        let extSize = (flags & 0x04) != 0 ? Int(try reader.readUInt32LE()) : 0
        let result = (flags & 0x01) != 0
            ? LegacyTextCodec.decodeUTF16LE(try reader.readSlice(charCount * 2))
            : LegacyTextCodec.decodeCP1252(try reader.readSlice(charCount))
        if runCount > 0, reader.hasBytes(runCount * 4) { try reader.skip(runCount * 4) }
        if extSize > 0, reader.hasBytes(extSize) { try reader.skip(extSize) }
        return result
    }

    private func buildResolvedStyles(from globals: BIFFGlobalsState) -> [CellStyle?] {
        globals.xfRecords.map { xfRec in
            let font = Int(xfRec.fontIndex) < globals.fonts.count ? globals.fonts[Int(xfRec.fontIndex)] : nil
            let fontColor = font.flatMap { globals.palette[$0.colorIndex] }
            let bgColor = xfRec.fillPattern == 1 ? globals.palette[xfRec.fillForeColor] : nil
            let numFmt = xfRec.formatIndex == 0 ? nil : globals.formats[xfRec.formatIndex]
            let isBold = font?.isBold ?? false
            let isItalic = font?.isItalic ?? false
            if font?.name == nil, font?.sizePoints == nil, fontColor == nil,
               bgColor == nil, !isBold, !isItalic, numFmt == nil {
                return nil
            }
            return CellStyle(
                fontName: font?.name,
                fontSize: font?.sizePoints,
                fontColor: fontColor,
                backgroundColor: bgColor,
                isBold: isBold,
                isItalic: isItalic,
                numberFormat: numFmt
            )
        }
    }
}

private struct BIFF8WorksheetParser {
    let stream: Data
    let globals: BIFFGlobalsState

    private struct SheetState {
        var sheet: Worksheet
        var pendingFormulaStringCell: BIFFCellCoord?
        var hyperlinkPatches: [BIFFHyperlinkPatch] = []
    }

    func parse(bound: BIFFBoundSheet) throws(OfficeError) -> Worksheet {
        guard BinaryCursor.canRead(stream, at: bound.streamOffset, length: 4) else {
            throw .invalidArchive("BOUNDSHEET offset points outside Workbook stream")
        }
        var cursor = BinaryCursor(stream)
        cursor.offset = bound.streamOffset
        let bofType = try cursor.readUInt16LE()
        let bofLen = Int(try cursor.readUInt16LE())
        guard bofType == 0x0809 || bofType == 0x0409 || bofType == 0x0209 else {
            throw .invalidArchive("Worksheet substream missing BOF header")
        }
        try cursor.skip(bofLen)

        var state = SheetState(sheet: Worksheet(name: bound.name.isEmpty ? "Sheet" : bound.name))
        var nestedBOF = 0

        while cursor.hasBytes(4) {
            let recType = try cursor.readUInt16LE()
            let recLen = Int(try cursor.readUInt16LE())
            if recType == 0x002F { throw .encryptedDocument("Legacy BIFF8 encrypted worksheet") }
            let payload = try cursor.readSlice(recLen)
            if recType == 0x0809 || recType == 0x0409 || recType == 0x0209 {
                nestedBOF += 1
                continue
            }
            if recType == 0x000A {
                if nestedBOF > 0 {
                    nestedBOF -= 1
                    continue
                }
                break
            }
            if nestedBOF > 0 { continue }
            if recType == 0x0207, let pending = state.pendingFormulaStringCell {
                let segments = try BIFFSpec.collectContinueSegments(first: payload, cursor: &cursor)
                var segReader = BIFFSegmentedReader(segments: segments)
                let strVal = (try? segReader.readXLUnicodeRichExtendedString()) ?? ""
                setCell(on: &state.sheet, coord: pending, value: .text(strVal))
                state.pendingFormulaStringCell = nil
                continue
            }
            try applyRecord(recType: recType, payload: payload, state: &state)
        }
        BIFFSpec.applyHyperlinks(state.hyperlinkPatches, to: &state.sheet)
        return state.sheet
    }

    private func applyRecord(recType: UInt16, payload: Data.SubSequence, state: inout SheetState) throws(OfficeError) {
        var reader = BinaryCursor(payload)
        switch recType {
        case 0x0208 where reader.remaining >= 14:
            let rowIdx = Int(try reader.readUInt16LE()) + 1
            try reader.skip(4)
            let miyRw = try reader.readUInt16LE()
            try reader.skip(4)
            let grbit = try reader.readUInt16LE()
            if (grbit & 0x0020) != 0 {
                state.sheet.rowHeights[rowIdx] = 0
            } else if (miyRw & 0x8000) == 0, (miyRw & 0x7FFF) > 0 {
                state.sheet.rowHeights[rowIdx] = Double(miyRw & 0x7FFF) / 20.0
            }
        case 0x007D where reader.remaining >= 10:
            let firstCol = Int(try reader.readUInt16LE())
            let lastCol = min(Int(try reader.readUInt16LE()), 255)
            let coldx = try reader.readUInt16LE()
            _ = try reader.readUInt16LE()
            let grbit = try reader.readUInt16LE()
            guard firstCol <= lastCol else { return }
            let width = (grbit & 0x0001) != 0 ? 0.0 : Double(coldx) / 256.0
            for col0 in firstCol ... lastCol { state.sheet.columnWidths[col0 + 1] = width }
        case 0x00E5 where reader.remaining >= 2:
            let mergeCount = min(Int(try reader.readUInt16LE()), reader.remaining / 8)
            for _ in 0 ..< mergeCount {
                let rFirst = Int(try reader.readUInt16LE()) + 1
                let rLast = Int(try reader.readUInt16LE()) + 1
                let cFirst = Int(try reader.readUInt16LE()) + 1
                let cLast = Int(try reader.readUInt16LE()) + 1
                if let range = try? CellRange(
                    start: CellAddress(row: rFirst, column: cFirst),
                    end: CellAddress(row: max(rFirst, rLast), column: max(cFirst, cLast))
                ) {
                    state.sheet.mergedRanges.append(range)
                }
            }
        case 0x01B8:
            if let patch = parseBIFFHyperlink(payload: payload) { state.hyperlinkPatches.append(patch) }
        default:
            try applyCellRecord(recType: recType, payload: payload, state: &state)
        }
    }

    private func applyCellRecord(
        recType: UInt16,
        payload: Data.SubSequence,
        state: inout SheetState
    ) throws(OfficeError) {
        var reader = BinaryCursor(payload)
        let styles = globals.resolvedStyles
        switch recType {
        case 0x0201 where reader.remaining >= 6:
            let coord = try readCellCoord(&reader)
            if coord.xfIndex < styles.count, styles[coord.xfIndex] != nil {
                setCell(on: &state.sheet, coord: coord, value: .blank)
            }
        case 0x00BE where reader.remaining >= 6:
            let row = Int(try reader.readUInt16LE()) + 1
            let colFirst = Int(try reader.readUInt16LE())
            for idx in 0 ..< ((reader.remaining - 2) / 2) {
                let xfIdx = Int(try reader.readUInt16LE())
                if xfIdx < styles.count, styles[xfIdx] != nil {
                    setCell(on: &state.sheet, coord: BIFFCellCoord(row: row, col: colFirst + idx + 1, xfIndex: xfIdx), value: .blank)
                }
            }
        case 0x0203 where reader.remaining >= 14:
            let coord = try readCellCoord(&reader)
            setCell(on: &state.sheet, coord: coord, value: BIFFSpec.cellValue(forNumber: try reader.readFloat64LE()))
        case 0x027E where reader.remaining >= 10:
            let coord = try readCellCoord(&reader)
            setCell(on: &state.sheet, coord: coord, value: BIFFSpec.cellValue(forNumber: BIFFSpec.decodeRK(try reader.readUInt32LE())))
        case 0x00BD where reader.remaining >= 10:
            let row = Int(try reader.readUInt16LE()) + 1
            let colFirst = Int(try reader.readUInt16LE())
            for idx in 0 ..< ((reader.remaining - 2) / 6) {
                let xfIdx = Int(try reader.readUInt16LE())
                let rkVal = BIFFSpec.decodeRK(try reader.readUInt32LE())
                let coord = BIFFCellCoord(row: row, col: colFirst + idx + 1, xfIndex: xfIdx)
                setCell(on: &state.sheet, coord: coord, value: BIFFSpec.cellValue(forNumber: rkVal))
            }
        case 0x00FD where reader.remaining >= 10:
            let coord = try readCellCoord(&reader)
            let sstIdx = Int(try reader.readUInt32LE())
            let str = (sstIdx >= 0 && sstIdx < globals.sharedStrings.count) ? globals.sharedStrings[sstIdx] : ""
            setCell(on: &state.sheet, coord: coord, value: .text(str))
        case 0x0204 where reader.remaining >= 8, 0x00D6 where reader.remaining >= 8:
            let coord = try readCellCoord(&reader)
            setCell(on: &state.sheet, coord: coord, value: .text(try readLabelPayload(payload: payload)))
        case 0x0205 where reader.remaining >= 8:
            let coord = try readCellCoord(&reader)
            let rawVal = try reader.readUInt8()
            let isErr = (try reader.readUInt8()) != 0
            setCell(on: &state.sheet, coord: coord, value: isErr ? .error(BIFFSpec.errorString(for: rawVal)) : .boolean(rawVal != 0))
        case 0x0006 where reader.remaining >= 14:
            let coord = try readCellCoord(&reader)
            try decodeFormulaResult(from: &reader, coord: coord, state: &state)
        default:
            break
        }
    }

    private func readCellCoord(_ reader: inout BinaryCursor) throws(OfficeError) -> BIFFCellCoord {
        BIFFCellCoord(
            row: Int(try reader.readUInt16LE()) + 1,
            col: Int(try reader.readUInt16LE()) + 1,
            xfIndex: Int(try reader.readUInt16LE())
        )
    }

    private func readLabelPayload(payload: Data.SubSequence) throws(OfficeError) -> String {
        let sub = payload[(payload.startIndex + 6)...]
        if sub.count == 2 { return "" }
        var segReader = BIFFSegmentedReader(segments: [sub])
        if let str = try? segReader.readXLUnicodeRichExtendedString() { return str }
        var fallback = BinaryCursor(sub)
        let len = min(Int(try fallback.readUInt16LE()), fallback.remaining)
        return LegacyTextCodec.decodeCP1252(try fallback.readSlice(len))
    }

    private func decodeFormulaResult(
        from reader: inout BinaryCursor,
        coord: BIFFCellCoord,
        state: inout SheetState
    ) throws(OfficeError) {
        state.pendingFormulaStringCell = nil
        let rawBytes = try reader.readSlice(8)
        let base = rawBytes.startIndex
        let marker = UInt16(rawBytes[base + 6]) | (UInt16(rawBytes[base + 7]) << 8)
        guard marker == 0xFFFF else {
            var numReader = BinaryCursor(rawBytes)
            setCell(on: &state.sheet, coord: coord, value: BIFFSpec.cellValue(forNumber: try numReader.readFloat64LE()))
            return
        }
        let kind = rawBytes[base]
        let code = rawBytes[base + 2]
        switch kind {
        case 0x00:
            state.pendingFormulaStringCell = coord
            setCell(on: &state.sheet, coord: coord, value: .text(""))
        case 0x01:
            setCell(on: &state.sheet, coord: coord, value: .boolean(code != 0))
        case 0x02:
            setCell(on: &state.sheet, coord: coord, value: .error(BIFFSpec.errorString(for: code)))
        case 0x03:
            setCell(on: &state.sheet, coord: coord, value: .text(""))
        default:
            setCell(on: &state.sheet, coord: coord, value: .blank)
        }
    }

    private func setCell(on sheet: inout Worksheet, coord: BIFFCellCoord, value: CellValue) {
        guard coord.row >= 1, coord.col >= 1 else { return }
        let styles = globals.resolvedStyles
        if coord.xfIndex >= 0, coord.xfIndex < styles.count, let resolved = styles[coord.xfIndex] {
            sheet[coord.row, coord.col] = Cell(value, style: resolved, formula: nil, hyperlink: nil)
        } else {
            sheet[coord.row, coord.col] = Cell(value)
        }
    }

    private func parseBIFFHyperlink(payload: Data.SubSequence) -> BIFFHyperlinkPatch? {
        var reader = BinaryCursor(payload)
        guard reader.remaining >= 32,
              let rFirst = try? reader.readUInt16LE(),
              let rLast = try? reader.readUInt16LE(),
              let cFirst = try? reader.readUInt16LE(),
              let cLast = try? reader.readUInt16LE() else {
            return nil
        }
        try? reader.skip(20)
        guard let flags = try? reader.readUInt32LE() else { return nil }
        if (flags & 0x0010) != 0 { _ = readNullUTF16(&reader) }
        if (flags & 0x0080) != 0 { _ = readNullUTF16(&reader) }

        var targetURL: String?
        if (flags & 0x0001) != 0 {
            if (flags & 0x0100) != 0 {
                targetURL = readNullUTF16(&reader)
            } else if reader.hasBytes(20) {
                targetURL = parseOLEMoniker(clsid: try? reader.readSlice(16), reader: &reader)
            }
        }
        if (flags & 0x0008) != 0, let loc = readNullUTF16(&reader), !loc.isEmpty {
            targetURL = (targetURL?.isEmpty == false) ? "\(targetURL ?? "")#\(loc)" : "#\(loc)"
        }
        guard let resolved = targetURL, !resolved.isEmpty else { return nil }
        return BIFFHyperlinkPatch(
            startRow: Int(rFirst) + 1,
            endRow: max(Int(rFirst), Int(rLast)) + 1,
            startCol: Int(cFirst) + 1,
            endCol: max(Int(cFirst), Int(cLast)) + 1,
            target: resolved
        )
    }

    private func readNullUTF16(_ reader: inout BinaryCursor) -> String? {
        guard let count32 = try? reader.readUInt32LE() else { return nil }
        let charCount = Int(count32)
        guard charCount >= 0, charCount <= reader.remaining / 2,
              let slice = try? reader.readSlice(charCount * 2) else {
            return nil
        }
        return LegacyTextCodec.trimNullTerminator(LegacyTextCodec.decodeUTF16LE(slice))
    }

    private func parseOLEMoniker(clsid: Data.SubSequence?, reader: inout BinaryCursor) -> String? {
        guard let clsidBytes = clsid, clsidBytes.count == 16 else { return nil }
        let head = clsidBytes[clsidBytes.startIndex]
        if head == 0xE0, let len32 = try? reader.readUInt32LE() {
            let byteLen = Int(len32)
            guard byteLen >= 0, byteLen <= reader.remaining,
                  let slice = try? reader.readSlice(byteLen) else { return nil }
            return LegacyTextCodec.trimNullTerminator(LegacyTextCodec.decodeUTF16LE(slice))
        }
        if head == 0x03 {
            try? reader.skip(2)
            guard let len32 = try? reader.readUInt32LE() else { return nil }
            let ansiLen = Int(len32)
            guard ansiLen >= 0, ansiLen <= reader.remaining,
                  let slice = try? reader.readSlice(ansiLen) else { return nil }
            return LegacyTextCodec.trimNullTerminator(LegacyTextCodec.decodeCP1252(slice))
        }
        return nil
    }
}

// MARK: - 2. [MS-XLSB] Binary Workbook Importer

private struct XLSBRecord: Sendable {
    var recordID: Int
    var payload: Data.SubSequence
}

private struct XLSBStreamReader {
    var cursor: BinaryCursor

    init(_ data: Data) { self.cursor = BinaryCursor(data) }

    mutating func nextRecord() throws(OfficeError) -> XLSBRecord? {
        guard cursor.remaining > 0 else { return nil }
        let recID = try readVarint(label: "record ID")
        let recLen = try readVarint(label: "record length")
        return XLSBRecord(recordID: recID, payload: try cursor.readSlice(recLen))
    }

    private mutating func readVarint(label: String) throws(OfficeError) -> Int {
        var acc = 0
        var shift = 0
        for idx in 0 ..< 4 {
            let byte = try cursor.readUInt8()
            acc |= Int(byte & 0x7F) << shift
            if (byte & 0x80) == 0 { return acc }
            if idx == 3 { throw .invalidArchive("Malformed [MS-XLSB] varint \(label)") }
            shift += 7
        }
        return acc
    }

    static func readWideString(_ cursor: inout BinaryCursor) throws(OfficeError) -> String {
        let charCount = Int(try cursor.readUInt32LE())
        guard charCount >= 0, charCount <= cursor.remaining / 2 else {
            throw .invalidArchive("XLWideString length exceeds [MS-XLSB] record bounds")
        }
        return LegacyTextCodec.decodeUTF16LE(try cursor.readSlice(charCount * 2))
    }

    static func readNullableWideString(_ cursor: inout BinaryCursor) throws(OfficeError) -> String? {
        let rawCount = try cursor.readUInt32LE()
        if rawCount == 0xFFFF_FFFF { return nil }
        let charCount = Int(rawCount)
        guard charCount >= 0, charCount <= cursor.remaining / 2 else {
            throw .invalidArchive("XLNullableWideString length exceeds [MS-XLSB] record bounds")
        }
        return LegacyTextCodec.decodeUTF16LE(try cursor.readSlice(charCount * 2))
    }
}

private struct XLSBWorkbookImporter {
    let package: OPCPackage
    let limits: SecurityLimits

    private struct BundleSheetEntry: Sendable {
        var name: String
        var relID: String
    }

    private struct XLSBFontInfo: Sendable {
        var name: String?
        var size: Double?
        var color: String?
        var isBold: Bool
        var isItalic: Bool
    }

    private struct SheetContext {
        var sharedStrings: [String]
        var styles: [CellStyle?]
        var sheetRels: [String: String]
    }

    func parse() throws(OfficeError) -> Workbook {
        guard let wbData = try package.partData("/xl/workbook.bin", limits: limits) else {
            throw .invalidArchive("Missing /xl/workbook.bin in [MS-XLSB] package")
        }
        let relsMap = try parseRelationships(at: "/xl/_rels/workbook.bin.rels", baseDir: "/xl")
        let wbHeader = try parseWorkbookBin(wbData)
        let sharedStrings = try parseSharedStrings()
        let styles = try parseStyles()

        var sheets: [Worksheet] = []
        for entry in wbHeader.sheets {
            guard let targetPath = resolveSheetPath(relID: entry.relID, relsMap: relsMap, index: sheets.count + 1),
                  !targetPath.lowercased().contains("/chartsheets/"),
                  let sheetData = try package.partData(targetPath, limits: limits) else {
                continue
            }
            let sheetRels = try parseRelationships(at: worksheetRelsPath(for: targetPath), baseDir: "/xl/worksheets")
            let ctx = SheetContext(sharedStrings: sharedStrings, styles: styles, sheetRels: sheetRels)
            sheets.append(try parseWorksheetBin(data: sheetData, name: entry.name, context: ctx))
        }
        return Workbook(
            sheets: sheets,
            uses1904DateSystem: wbHeader.uses1904DateSystem,
            properties: try parseCoreProperties()
        )
    }

    private func parseWorkbookBin(
        _ data: Data
    ) throws(OfficeError) -> (uses1904DateSystem: Bool, sheets: [BundleSheetEntry]) {
        var stream = XLSBStreamReader(data)
        var uses1904 = false
        var entries: [BundleSheetEntry] = []
        while let rec = try stream.nextRecord() {
            if rec.recordID == 0x001B { throw .encryptedDocument("Encrypted [MS-XLSB] binary workbook") }
            if rec.recordID == 0x0099, rec.payload.count >= 4 {
                var reader = BinaryCursor(rec.payload)
                uses1904 = ((try reader.readUInt32LE()) & 0x0000_0001) != 0
            } else if rec.recordID == 0x009C, rec.payload.count >= 12 {
                var reader = BinaryCursor(rec.payload)
                try reader.skip(8)
                let relID = try XLSBStreamReader.readNullableWideString(&reader) ?? ""
                let sheetName = try XLSBStreamReader.readWideString(&reader)
                entries.append(BundleSheetEntry(name: sheetName, relID: relID))
            }
        }
        return (uses1904, entries)
    }

    private func parseSharedStrings() throws(OfficeError) -> [String] {
        guard let data = try package.partData("/xl/sharedStrings.bin", limits: limits) else { return [] }
        var stream = XLSBStreamReader(data)
        var strings: [String] = []
        let maxCount = max(65_536, limits.maxXMLNodeCount * 4)
        while let rec = try stream.nextRecord() {
            guard rec.recordID == 0x0013, rec.payload.count >= 5 else { continue }
            guard strings.count < maxCount else {
                throw .securityLimitExceeded("[MS-XLSB] sharedStrings count exceeds security limit")
            }
            var reader = BinaryCursor(rec.payload)
            _ = try reader.readUInt8()
            strings.append(try XLSBStreamReader.readWideString(&reader))
        }
        return strings
    }

    private func parseStyles() throws(OfficeError) -> [CellStyle?] {
        guard let data = try package.partData("/xl/styles.bin", limits: limits) else { return [] }
        var stream = XLSBStreamReader(data)
        var formats = BIFFSpec.builtInFormats
        var fonts: [XLSBFontInfo] = []
        var fills: [String?] = []
        var cellXFs: [CellStyle?] = []
        var fallbackXFs: [CellStyle?] = []
        var insideCellXFs = false
        var sawCellXFsSection = false

        while let rec = try stream.nextRecord() {
            switch rec.recordID {
            case 0x0269:
                insideCellXFs = true
                sawCellXFsSection = true
            case 0x026A:
                insideCellXFs = false
            case 0x002C where rec.payload.count >= 6:
                var reader = BinaryCursor(rec.payload)
                let fmtID = try reader.readUInt16LE()
                let fmtCode = try XLSBStreamReader.readWideString(&reader)
                if !fmtCode.isEmpty { formats[fmtID] = fmtCode }
            case 0x002B where rec.payload.count >= 25:
                if let info = try? decodeFont(rec.payload) { fonts.append(info) }
            case 0x002D where rec.payload.count >= 12:
                fills.append(decodeFill(rec.payload))
            case 0x002F where rec.payload.count >= 12:
                let style = decodeXF(rec.payload, formats: formats, fonts: fonts, fills: fills)
                if insideCellXFs { cellXFs.append(style) } else { fallbackXFs.append(style) }
            default:
                break
            }
        }
        return sawCellXFsSection ? cellXFs : fallbackXFs
    }

    private func decodeFont(_ payload: Data.SubSequence) throws(OfficeError) -> XLSBFontInfo {
        var reader = BinaryCursor(payload)
        let heightTwips = try reader.readUInt16LE()
        let grbit = try reader.readUInt16LE()
        let weight = try reader.readUInt16LE()
        try reader.skip(6)
        let colorSlice = try reader.readSlice(8)
        _ = try reader.readUInt8()
        let name = try XLSBStreamReader.readWideString(&reader)
        return XLSBFontInfo(
            name: name.isEmpty ? nil : name,
            size: heightTwips > 0 ? Double(heightTwips) / 20.0 : nil,
            color: decodeBrtColor(colorSlice),
            isBold: weight >= 700,
            isItalic: (grbit & 0x0002) != 0
        )
    }

    private func decodeFill(_ payload: Data.SubSequence) -> String? {
        var reader = BinaryCursor(payload)
        guard let pattern = try? reader.readUInt32LE(), pattern == 1,
              let colorSlice = try? reader.readSlice(8) else { return nil }
        return decodeBrtColor(colorSlice)
    }

    private func decodeBrtColor(_ slice: Data.SubSequence) -> String? {
        guard slice.count >= 8 else { return nil }
        let base = slice.startIndex
        guard ((slice[base] >> 1) & 0x7F) == 2 else { return nil }
        return BIFFSpec.formatRGB(slice[base + 4], slice[base + 5], slice[base + 6])
    }

    private func decodeXF(
        _ payload: Data.SubSequence,
        formats: [UInt16: String],
        fonts: [XLSBFontInfo],
        fills: [String?]
    ) -> CellStyle? {
        var reader = BinaryCursor(payload)
        guard (try? reader.readUInt16LE()) != nil,
              let fmtID = try? reader.readUInt16LE(),
              let fontID = try? reader.readUInt16LE(),
              let fillID = try? reader.readUInt16LE() else {
            return nil
        }
        let font = Int(fontID) < fonts.count ? fonts[Int(fontID)] : nil
        let bgColor = Int(fillID) < fills.count ? fills[Int(fillID)] : nil
        let numFmt = fmtID == 0 ? nil : formats[fmtID]
        let isBold = font?.isBold ?? false
        let isItalic = font?.isItalic ?? false
        if font?.name == nil, font?.size == nil, font?.color == nil,
           bgColor == nil, !isBold, !isItalic, numFmt == nil {
            return nil
        }
        return CellStyle(
            fontName: font?.name,
            fontSize: font?.size,
            fontColor: font?.color,
            backgroundColor: bgColor,
            isBold: isBold,
            isItalic: isItalic,
            numberFormat: numFmt
        )
    }

    private func parseWorksheetBin(data: Data, name: String, context: SheetContext) throws(OfficeError) -> Worksheet {
        var stream = XLSBStreamReader(data)
        var sheet = Worksheet(name: name.isEmpty ? "Sheet" : name)
        var currentRow = 0
        var hyperlinks: [BIFFHyperlinkPatch] = []

        while let rec = try stream.nextRecord() {
            try applySheetRecord(rec: rec, context: context, currentRow: &currentRow, links: &hyperlinks, sheet: &sheet)
        }
        BIFFSpec.applyHyperlinks(hyperlinks, to: &sheet)
        return sheet
    }

    private func applySheetRecord(
        rec: XLSBRecord,
        context: SheetContext,
        currentRow: inout Int,
        links: inout [BIFFHyperlinkPatch],
        sheet: inout Worksheet
    ) throws(OfficeError) {
        switch rec.recordID {
        case 0x0000 where rec.payload.count >= 12:
            var reader = BinaryCursor(rec.payload)
            currentRow = Int(try reader.readInt32LE()) + 1
            _ = try reader.readUInt32LE()
            let heightTwips = try reader.readUInt16LE()
            if reader.remaining >= 2 {
                _ = try reader.readUInt8()
                let flags1 = try reader.readUInt8()
                if (flags1 & 0x10) != 0 {
                    sheet.rowHeights[currentRow] = 0
                } else if (flags1 & 0x20) != 0, heightTwips > 0 {
                    sheet.rowHeights[currentRow] = Double(heightTwips) / 20.0
                }
            }
        case 0x003C where rec.payload.count >= 18:
            try applyXLSBColInfo(rec.payload, to: &sheet)
        case 0x0001 ... 0x000B, 0x003E:
            if currentRow >= 1 { try decodeCell(rec: rec, row: currentRow, context: context, into: &sheet) }
        case 0x00B0 where rec.payload.count >= 16:
            var reader = BinaryCursor(rec.payload)
            let rFirst = max(1, Int(try reader.readInt32LE()) + 1)
            let rLast = max(rFirst, Int(try reader.readInt32LE()) + 1)
            let cFirst = max(1, Int(try reader.readInt32LE()) + 1)
            let cLast = max(cFirst, Int(try reader.readInt32LE()) + 1)
            if let range = try? CellRange(
                start: CellAddress(row: rFirst, column: cFirst),
                end: CellAddress(row: rLast, column: cLast)
            ) {
                sheet.mergedRanges.append(range)
            }
        case 0x01EE where rec.payload.count >= 20:
            if let patch = parseHyperlink(rec.payload, relsMap: context.sheetRels) { links.append(patch) }
        default:
            break
        }
    }

    private func applyXLSBColInfo(_ payload: Data.SubSequence, to sheet: inout Worksheet) throws(OfficeError) {
        var reader = BinaryCursor(payload)
        let cFirst = max(0, Int(try reader.readInt32LE()))
        let cLast = min(16_383, Int(try reader.readInt32LE()))
        let coldx = try reader.readUInt32LE()
        _ = try reader.readUInt32LE()
        let flags = try reader.readUInt16LE()
        guard cFirst <= cLast, cLast - cFirst <= 1024 else { return }
        let width = (flags & 0x0001) != 0 ? 0.0 : Double(coldx) / 256.0
        for col0 in cFirst ... cLast { sheet.columnWidths[col0 + 1] = width }
    }

    private func decodeCell(
        rec: XLSBRecord,
        row: Int,
        context: SheetContext,
        into sheet: inout Worksheet
    ) throws(OfficeError) {
        guard rec.payload.count >= 8 else { return }
        var reader = BinaryCursor(rec.payload)
        let col0 = Int(try reader.readInt32LE())
        guard col0 >= 0, col0 < 16_384 else { return }
        let styleRef = Int((try reader.readUInt32LE()) & 0x00FF_FFFF)
        let style = (styleRef >= 0 && styleRef < context.styles.count) ? context.styles[styleRef] : nil

        let value: CellValue
        switch rec.recordID {
        case 0x0001:
            guard style != nil else { return }
            value = .blank
        case 0x0002 where reader.remaining >= 4:
            value = BIFFSpec.cellValue(forNumber: BIFFSpec.decodeRK(try reader.readUInt32LE()))
        case 0x0003 where reader.remaining >= 1, 0x000B where reader.remaining >= 1:
            value = .error(BIFFSpec.errorString(for: try reader.readUInt8()))
        case 0x0004 where reader.remaining >= 1, 0x000A where reader.remaining >= 1:
            value = .boolean((try reader.readUInt8()) != 0)
        case 0x0005 where reader.remaining >= 8, 0x0009 where reader.remaining >= 8:
            value = BIFFSpec.cellValue(forNumber: try reader.readFloat64LE())
        case 0x0006 where reader.remaining >= 4, 0x0008 where reader.remaining >= 4:
            value = .text(try XLSBStreamReader.readWideString(&reader))
        case 0x0007 where reader.remaining >= 4:
            let idx = Int(try reader.readUInt32LE())
            value = .text((idx >= 0 && idx < context.sharedStrings.count) ? context.sharedStrings[idx] : "")
        case 0x003E where reader.remaining >= 5:
            _ = try reader.readUInt8()
            value = .text(try XLSBStreamReader.readWideString(&reader))
        default:
            return
        }
        if let resolved = style {
            sheet[row, col0 + 1] = Cell(value, style: resolved, formula: nil, hyperlink: nil)
        } else {
            sheet[row, col0 + 1] = Cell(value)
        }
    }

    private func parseHyperlink(_ payload: Data.SubSequence, relsMap: [String: String]) -> BIFFHyperlinkPatch? {
        var reader = BinaryCursor(payload)
        guard let rFirst = try? reader.readInt32LE(),
              let rLast = try? reader.readInt32LE(),
              let cFirst = try? reader.readInt32LE(),
              let cLast = try? reader.readInt32LE(),
              let relID = try? XLSBStreamReader.readWideString(&reader),
              let location = try? XLSBStreamReader.readWideString(&reader) else {
            return nil
        }
        var target = relsMap[relID] ?? ""
        if !location.isEmpty { target = target.isEmpty ? "#\(location)" : "\(target)#\(location)" }
        guard !target.isEmpty else { return nil }
        return BIFFHyperlinkPatch(
            startRow: max(1, Int(rFirst) + 1),
            endRow: max(1, max(Int(rFirst), Int(rLast)) + 1),
            startCol: max(1, Int(cFirst) + 1),
            endCol: max(1, max(Int(cFirst), Int(cLast)) + 1),
            target: target
        )
    }

    private func parseRelationships(at path: String, baseDir: String) throws(OfficeError) -> [String: String] {
        guard let relsData = try package.partData(path, limits: limits) else { return [:] }
        let doc = try XMLTreeParser.parse(relsData, partName: path, limits: limits)
        var map: [String: String] = [:]
        for child in doc.root.elementChildren {
            guard let relID = child[attribute: "Id"], let target = child[attribute: "Target"] else { continue }
            if (child[attribute: "TargetMode"] ?? "").caseInsensitiveCompare("External") == .orderedSame {
                map[relID] = target
            } else {
                map[relID] = target.hasPrefix("/") ? target : normalizeOPCPath("\(baseDir)/\(target)")
            }
        }
        return map
    }

    private func normalizeOPCPath(_ raw: String) -> String {
        var stack: [String] = []
        for piece in raw.replacingOccurrences(of: "\\", with: "/").split(separator: "/") {
            if piece == "." || piece.isEmpty { continue }
            if piece == ".." {
                if !stack.isEmpty { stack.removeLast() }
            } else {
                stack.append(String(piece))
            }
        }
        return "/" + stack.joined(separator: "/")
    }

    private func resolveSheetPath(relID: String, relsMap: [String: String], index: Int) -> String? {
        if let mapped = relsMap[relID], package.hasPart(mapped) { return mapped }
        let fallback = "/xl/worksheets/sheet\(index).bin"
        return package.hasPart(fallback) ? fallback : nil
    }

    private func worksheetRelsPath(for sheetPath: String) -> String {
        let parts = sheetPath.split(separator: "/")
        guard let fileName = parts.last else { return "" }
        return "/" + parts.dropLast().joined(separator: "/") + "/_rels/\(fileName).rels"
    }

    private func parseCoreProperties() throws(OfficeError) -> DocumentProperties {
        var props = DocumentProperties()
        guard let data = try package.partData("/docProps/core.xml", limits: limits) else { return props }
        let doc = try XMLTreeParser.parse(data, partName: "/docProps/core.xml", limits: limits)
        for child in doc.root.elementChildren {
            let text = child.textContent
            guard !text.isEmpty else { continue }
            switch child.name.split(separator: ":").last.map(String.init) ?? child.name {
            case "title": props.title = text
            case "subject": props.subject = text
            case "creator": props.author = text
            case "lastModifiedBy": props.lastModifiedBy = text
            case "description": props.description = text
            case "keywords":
                props.keywords = text
                    .split(whereSeparator: { $0 == "," || $0 == ";" })
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            default: break
            }
        }
        return props
    }
}

// MARK: - 3. [MS-DOC] Word 97-2003 Importer

private struct DOCBinaryImporter {
    let cfb: CFBContainer
    let limits: SecurityLimits

    private struct FIBInfo {
        var ccpText: Int
        var fcClx: Int
        var lcbClx: Int
    }

    private struct FieldFrame {
        var inInstruction = true
        var instruction = ""
        var resolvedLink: String?
    }

    private struct BlockBuilderState {
        var blocks: [WordBlock] = []
        var runBuffer = ""
        var activeLink: String?
        var currentInlines: [WordInline] = []
        var cellParagraphs: [WordBlock] = []
        var rowCells: [WordTableCell] = []
        var tableRows: [WordTableRow] = []
        var expectedTableCols = 0
        var fieldStack: [FieldFrame] = []

        mutating func flushRunBuffer() {
            guard !runBuffer.isEmpty else { return }
            currentInlines.append(.text(WordRun(runBuffer, format: WordRunFormat(), link: activeLink)))
            runBuffer = ""
        }

        mutating func flushTableIfNeeded() {
            if !rowCells.isEmpty {
                tableRows.append(WordTableRow(cells: rowCells, isHeader: tableRows.isEmpty))
                rowCells.removeAll()
            }
            if !tableRows.isEmpty {
                blocks.append(.table(WordTable(rows: tableRows)))
                tableRows.removeAll()
                expectedTableCols = 0
            }
        }
    }

    func parse() throws(OfficeError) -> WordDocument {
        guard let wordStream = LegacyCFBHelper.findStream(["WordDocument"], in: cfb), wordStream.count >= 68 else {
            throw .invalidArchive("Missing or truncated WordDocument stream in [MS-DOC] container")
        }
        guard (try BinaryCursor.uint16LE(wordStream, at: 0x0000)) == 0xA5EC else {
            throw .invalidArchive("Unsupported Word FIB identifier (expected 0xA5EC)")
        }
        let fibFlags = try BinaryCursor.uint16LE(wordStream, at: 0x000A)
        if (fibFlags & 0x0100) != 0 { throw .encryptedDocument("Legacy Word 97-2003 encrypted document") }

        let primaryTable = (fibFlags & 0x0200) != 0 ? "1Table" : "0Table"
        let secondaryTable = (fibFlags & 0x0200) != 0 ? "0Table" : "1Table"
        guard let tableStream = LegacyCFBHelper.findStream([primaryTable, secondaryTable], in: cfb) else {
            throw .invalidArchive("Missing \(primaryTable) stream in [MS-DOC] container")
        }

        let fibInfo = try parseDynamicFIBOffsets(wordStream)
        let rawText = try extractPieceTableText(wordStream: wordStream, tableStream: tableStream, fibInfo: fibInfo)
        return WordDocument(
            blocks: buildWordBlocks(from: rawText),
            properties: LegacyCFBHelper.readSummaryProperties(from: cfb)
        )
    }

    private func parseDynamicFIBOffsets(_ wordStream: Data) throws(OfficeError) -> FIBInfo {
        let csw = Int(try BinaryCursor.uint16LE(wordStream, at: 0x0020))
        let cslwOffset = 0x0022 + 2 * csw
        let cslw = Int(try BinaryCursor.uint16LE(wordStream, at: cslwOffset))
        guard cslw >= 4 else { throw .invalidArchive("Invalid FibRgLw97 length in Word FIB") }
        let lwStart = cslwOffset + 2
        let ccpText = max(0, Int(try BinaryCursor.int32LE(wordStream, at: lwStart + 12)))
        let cbRgFcLcbOffset = lwStart + 4 * cslw
        let pairCount = Int(try BinaryCursor.uint16LE(wordStream, at: cbRgFcLcbOffset))
        guard pairCount > 33 else { throw .invalidArchive("Word FIB FibRgFcLcb array too short for fcClx") }
        let clxEntryOffset = cbRgFcLcbOffset + 2 + 33 * 8
        return FIBInfo(
            ccpText: ccpText,
            fcClx: Int(try BinaryCursor.uint32LE(wordStream, at: clxEntryOffset)),
            lcbClx: Int(try BinaryCursor.uint32LE(wordStream, at: clxEntryOffset + 4))
        )
    }

    private func extractPieceTableText(
        wordStream: Data,
        tableStream: Data,
        fibInfo: FIBInfo
    ) throws(OfficeError) -> String {
        guard fibInfo.lcbClx > 0 else { return "" }
        let plcData = try locatePlcPcd(in: tableStream, fcClx: fibInfo.fcClx, lcbClx: fibInfo.lcbClx)
        let pieceCount = (plcData.count - 4) / 12
        let pcdArrayBase = (pieceCount + 1) * 4
        var assembled = ""
        var accumulatedCP = 0
        let targetCP = fibInfo.ccpText > 0 ? fibInfo.ccpText : Int.max

        for idx in 0 ..< pieceCount where accumulatedCP < targetCP {
            let cpStart = Int(try BinaryCursor.uint32LE(plcData, at: idx * 4))
            let cpEnd = Int(try BinaryCursor.uint32LE(plcData, at: (idx + 1) * 4))
            guard cpEnd >= cpStart else { throw .invalidArchive("Non-monotonic CP boundaries in PlcPcd") }
            let takeChars = min(cpEnd - cpStart, targetCP - accumulatedCP)
            if takeChars == 0 { continue }
            guard accumulatedCP + takeChars <= limits.maxEntryUncompressedSize else {
                throw .securityLimitExceeded("[MS-DOC] text length exceeds security limit")
            }
            let fcCompressed = try BinaryCursor.uint32LE(plcData, at: pcdArrayBase + idx * 8 + 2)
            let rawFC = Int(fcCompressed & 0x3FFF_FFFF)
            if (fcCompressed & 0x4000_0000) != 0 {
                assembled += LegacyTextCodec.decodeCP1252(try BinaryCursor.slice(wordStream, at: rawFC / 2, length: takeChars))
            } else {
                assembled += LegacyTextCodec.decodeUTF16LE(try BinaryCursor.slice(wordStream, at: rawFC, length: takeChars * 2))
            }
            accumulatedCP += takeChars
        }
        return assembled
    }

    private func locatePlcPcd(in tableStream: Data, fcClx: Int, lcbClx: Int) throws(OfficeError) -> Data {
        var clxCursor = BinaryCursor(try BinaryCursor.slice(tableStream, at: fcClx, length: lcbClx))
        var plcPcdSlice: Data.SubSequence?
        while clxCursor.remaining > 0 {
            let marker = try clxCursor.readUInt8()
            if marker == 0x01 {
                let grpprlSize = Int(try clxCursor.readInt16LE())
                guard grpprlSize >= 0 else { throw .invalidArchive("Invalid negative RgPrc cbGrpprl in Word Clx") }
                try clxCursor.skip(grpprlSize)
            } else if marker == 0x02 {
                plcPcdSlice = try clxCursor.readSlice(Int(try clxCursor.readUInt32LE()))
                break
            } else {
                throw .invalidArchive("Unexpected Clx block tag in [MS-DOC] piece table")
            }
        }
        guard let plcPcd = plcPcdSlice, plcPcd.count >= 16, (plcPcd.count - 4) % 12 == 0 else {
            throw .invalidArchive("Malformed PlcPcd piece descriptor array in [MS-DOC]")
        }
        return Data(plcPcd)
    }

    private func buildWordBlocks(from rawText: String) -> [WordBlock] {
        let chars = Array(rawText.unicodeScalars)
        var state = BlockBuilderState()
        var idx = 0
        while idx < chars.count {
            let scalar = chars[idx]
            idx += 1
            if !handleFieldScalar(scalar, state: &state) {
                processContentScalar(scalar, chars: chars, idx: &idx, state: &state)
            }
        }
        state.flushRunBuffer()
        if !state.cellParagraphs.isEmpty {
            if !state.currentInlines.isEmpty {
                state.cellParagraphs.append(.paragraph(WordParagraph(content: state.currentInlines)))
                state.currentInlines.removeAll()
            }
            state.rowCells.append(WordTableCell(blocks: state.cellParagraphs))
        }
        state.flushTableIfNeeded()
        if !state.currentInlines.isEmpty {
            state.blocks.append(.paragraph(WordParagraph(content: state.currentInlines)))
        }
        return state.blocks
    }

    private func handleFieldScalar(_ scalar: Unicode.Scalar, state: inout BlockBuilderState) -> Bool {
        switch scalar.value {
        case 0x13:
            state.flushRunBuffer()
            state.fieldStack.append(FieldFrame())
            return true
        case 0x14:
            if !state.fieldStack.isEmpty {
                let lastIdx = state.fieldStack.count - 1
                state.fieldStack[lastIdx].inInstruction = false
                state.fieldStack[lastIdx].resolvedLink = parseHyperlinkInstruction(state.fieldStack[lastIdx].instruction)
                state.activeLink = state.fieldStack.compactMap(\.resolvedLink).last
            }
            return true
        case 0x15:
            state.flushRunBuffer()
            if !state.fieldStack.isEmpty { _ = state.fieldStack.removeLast() }
            state.activeLink = state.fieldStack.compactMap(\.resolvedLink).last
            return true
        default:
            guard state.fieldStack.last?.inInstruction == true else { return false }
            state.fieldStack[state.fieldStack.count - 1].instruction.unicodeScalars.append(scalar)
            return true
        }
    }

    private func processContentScalar(
        _ scalar: Unicode.Scalar,
        chars: [Unicode.Scalar],
        idx: inout Int,
        state: inout BlockBuilderState
    ) {
        switch scalar.value {
        case 0x07:
            handleTableBell(chars: chars, idx: &idx, state: &state)
        case 0x0D:
            state.flushRunBuffer()
            if !state.rowCells.isEmpty || !state.cellParagraphs.isEmpty || peekBelongsToCell(chars: chars, from: idx) {
                state.cellParagraphs.append(.paragraph(WordParagraph(content: state.currentInlines)))
            } else {
                state.flushTableIfNeeded()
                state.blocks.append(.paragraph(WordParagraph(content: state.currentInlines)))
            }
            state.currentInlines.removeAll()
        case 0x0B:
            state.flushRunBuffer()
            state.currentInlines.append(.lineBreak)
        case 0x0C:
            state.flushRunBuffer()
            state.flushTableIfNeeded()
            state.currentInlines.append(.pageBreak)
            state.blocks.append(.paragraph(WordParagraph(content: state.currentInlines)))
            state.currentInlines.removeAll()
        case 0x09:
            state.flushRunBuffer()
            state.currentInlines.append(.tab)
        case 0x1E:
            state.runBuffer.append("-")
        case 0x00 ... 0x08, 0x0A, 0x0E ... 0x12, 0x16 ... 0x1D, 0x1F:
            break
        default:
            state.runBuffer.unicodeScalars.append(scalar)
        }
    }

    private func handleTableBell(chars: [Unicode.Scalar], idx: inout Int, state: inout BlockBuilderState) {
        state.flushRunBuffer()
        if !state.currentInlines.isEmpty || state.cellParagraphs.isEmpty {
            state.cellParagraphs.append(.paragraph(WordParagraph(content: state.currentInlines)))
            state.currentInlines.removeAll()
        }
        state.rowCells.append(WordTableCell(blocks: state.cellParagraphs))
        state.cellParagraphs.removeAll()

        var extraBells = 0
        while idx < chars.count, chars[idx].value == 0x07 {
            extraBells += 1
            idx += 1
        }
        guard extraBells > 0 else { return }
        if state.expectedTableCols > 0, state.rowCells.count < state.expectedTableCols {
            let fillNeeded = min(extraBells - 1, state.expectedTableCols - state.rowCells.count)
            if fillNeeded > 0 {
                for _ in 0 ..< fillNeeded {
                    state.rowCells.append(WordTableCell(blocks: [.paragraph(WordParagraph(content: []))]))
                }
                extraBells -= fillNeeded
            }
        }
        if extraBells >= 1 {
            if state.expectedTableCols == 0 { state.expectedTableCols = state.rowCells.count }
            state.tableRows.append(WordTableRow(cells: state.rowCells, isHeader: state.tableRows.isEmpty))
            state.rowCells.removeAll()
            extraBells -= 1
        }
        while extraBells > 0 {
            state.rowCells.append(WordTableCell(blocks: [.paragraph(WordParagraph(content: []))]))
            extraBells -= 1
            if state.expectedTableCols > 0, state.rowCells.count == state.expectedTableCols, extraBells > 0 {
                state.tableRows.append(WordTableRow(cells: state.rowCells, isHeader: false))
                state.rowCells.removeAll()
                extraBells -= 1
            }
        }
    }

    private func peekBelongsToCell(chars: [Unicode.Scalar], from start: Int) -> Bool {
        for pos in start ..< min(chars.count, start + 512) {
            let code = chars[pos].value
            if code == 0x07 { return true }
            if code == 0x0D || code == 0x0C { return false }
        }
        return false
    }

    private func parseHyperlinkInstruction(_ instruction: String) -> String? {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.uppercased().hasPrefix("HYPERLINK"),
              let firstQuote = trimmed.firstIndex(of: "\"") else { return nil }
        let rest = trimmed[trimmed.index(after: firstQuote)...]
        guard let endQuote = rest.firstIndex(of: "\"") else { return nil }
        let url = String(rest[..<endQuote])
        return url.isEmpty ? nil : url
    }
}

// MARK: - 4. [MS-PPT] PowerPoint 97-2003 Importer

private struct PPTBinaryImporter {
    let cfb: CFBContainer
    let limits: SecurityLimits

    private struct RecordHeader {
        var verAndInst: UInt16
        var recType: UInt16
        var body: Data.SubSequence
    }

    private struct TextBlock: Sendable {
        var textType: UInt32
        var text: String
        var frame: SlideFrame?
    }

    private struct SlideAccumulator: Sendable {
        var persistID: UInt32
        var slideID: UInt32
        var notesID: UInt32 = 0
        var texts: [TextBlock] = []
    }

    private struct StreamCollector {
        var listSlides: [SlideAccumulator] = []
        var listNotesByID: [UInt32: [String]] = [:]
        var containerSlides: [SlideAccumulator] = []
        var containerNotesBySlideID: [UInt32: [String]] = [:]
    }

    func parse() throws(OfficeError) -> Presentation {
        try checkCurrentUserEncryption()
        guard let stream = LegacyCFBHelper.findStream(["PowerPoint Document"], in: cfb), stream.count >= 8 else {
            throw .invalidArchive("Missing PowerPoint Document stream in [MS-PPT] container")
        }
        var collector = StreamCollector()
        try walkRecords(in: stream[stream.startIndex ..< stream.endIndex], depth: 0, collector: &collector)
        return Presentation(
            properties: LegacyCFBHelper.readSummaryProperties(from: cfb),
            slides: assembleSlides(from: collector)
        )
    }

    private func checkCurrentUserEncryption() throws(OfficeError) {
        guard let cuStream = LegacyCFBHelper.findStream(["Current User"], in: cfb), cuStream.count >= 16 else {
            return
        }
        if (try BinaryCursor.uint16LE(cuStream, at: 2)) == 0x0FF6,
           (try BinaryCursor.uint32LE(cuStream, at: 12)) == 0xF3D1_C4DF {
            throw .encryptedDocument("Legacy PowerPoint 97-2003 encrypted presentation")
        }
    }

    private func nextRecord(in slice: Data.SubSequence, pos: inout Int) -> RecordHeader? {
        let end = slice.endIndex
        guard end - pos >= 8 else { return nil }
        let verAndInst = UInt16(slice[pos]) | (UInt16(slice[pos + 1]) << 8)
        let recType = UInt16(slice[pos + 2]) | (UInt16(slice[pos + 3]) << 8)
        let lenLow = UInt32(slice[pos + 4]) | (UInt32(slice[pos + 5]) << 8)
        let lenHigh = (UInt32(slice[pos + 6]) << 16) | (UInt32(slice[pos + 7]) << 24)
        let recLen = Int(lenLow | lenHigh)
        let bodyStart = pos + 8
        guard recLen >= 0, recLen <= end - bodyStart else { return nil }
        pos = bodyStart + recLen
        return RecordHeader(verAndInst: verAndInst, recType: recType, body: slice[bodyStart ..< pos])
    }

    private func walkRecords(
        in slice: Data.SubSequence,
        depth: Int,
        collector: inout StreamCollector
    ) throws(OfficeError) {
        guard depth <= 64 else { throw .securityLimitExceeded("[MS-PPT] container nesting exceeds limit") }
        var pos = slice.startIndex
        while let header = nextRecord(in: slice, pos: &pos) {
            if header.recType == 0x2F14 {
                throw .encryptedDocument("Legacy PowerPoint CryptSession10Container encrypted stream")
            }
            if header.recType == 0x0FF5, header.body.count >= 32 {
                var reader = BinaryCursor(header.body)
                try reader.skip(28)
                if (try reader.readUInt32LE()) != 0 {
                    throw .encryptedDocument("Legacy PowerPoint UserEditAtom indicates encryption")
                }
                continue
            }
            switch header.recType {
            case 0x03F8:
                continue
            case 0x0FF0:
                parseSlideList(instance: header.verAndInst >> 4, payload: header.body, collector: &collector)
            case 0x03EE:
                collector.containerSlides.append(parseSlideContainer(payload: header.body))
            case 0x03F0:
                parseNotesContainer(payload: header.body, collector: &collector)
            default:
                if (header.verAndInst & 0x000F) == 0x000F {
                    try walkRecords(in: header.body, depth: depth + 1, collector: &collector)
                }
            }
        }
    }

    private func parseSlideList(instance: UInt16, payload: Data.SubSequence, collector: inout StreamCollector) {
        guard instance == 0 || instance == 2 else { return }
        var pos = payload.startIndex
        var current: SlideAccumulator?
        var activeType: UInt32 = instance == 2 ? 2 : 1

        while let header = nextRecord(in: payload, pos: &pos) {
            switch header.recType {
            case 0x03F3 where header.body.count >= 16:
                if instance == 0, let finished = current { collector.listSlides.append(finished) }
                var reader = BinaryCursor(header.body)
                let psrRef = (try? reader.readUInt32LE()) ?? 0
                try? reader.skip(8)
                current = SlideAccumulator(persistID: psrRef, slideID: (try? reader.readUInt32LE()) ?? 0)
            case 0x0F9F where header.body.count >= 4:
                var reader = BinaryCursor(header.body)
                activeType = (try? reader.readUInt32LE()) ?? 1
            case 0x0FA0:
                recordListText(LegacyTextCodec.decodeUTF16LE(header.body), type: activeType, instance: instance, current: &current, collector: &collector)
            case 0x0FA8:
                recordListText(LegacyTextCodec.decodeLatin1(header.body), type: activeType, instance: instance, current: &current, collector: &collector)
            default:
                break
            }
        }
        if instance == 0, let finished = current { collector.listSlides.append(finished) }
    }

    private func recordListText(
        _ text: String,
        type: UInt32,
        instance: UInt16,
        current: inout SlideAccumulator?,
        collector: inout StreamCollector
    ) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if instance == 2 {
            if type == 2 { collector.listNotesByID[current?.slideID ?? 0, default: []].append(text) }
        } else {
            if current == nil { current = SlideAccumulator(persistID: 0, slideID: 0) }
            current?.texts.append(TextBlock(textType: type, text: text, frame: nil))
        }
    }

    private func parseSlideContainer(payload: Data.SubSequence) -> SlideAccumulator {
        var acc = SlideAccumulator(persistID: 0, slideID: 0)
        var pos = payload.startIndex
        while let header = nextRecord(in: payload, pos: &pos) {
            if header.recType == 0x03EF, header.body.count >= 20 {
                var reader = BinaryCursor(header.body)
                try? reader.skip(16)
                acc.notesID = (try? reader.readUInt32LE()) ?? 0
            } else if header.recType == 0x040C {
                extractDrawingTexts(in: header.body, depth: 0, frame: nil, into: &acc.texts)
            }
        }
        return acc
    }

    private func parseNotesContainer(payload: Data.SubSequence, collector: inout StreamCollector) {
        var slideIDRef: UInt32 = 0
        var texts: [TextBlock] = []
        var pos = payload.startIndex
        while let header = nextRecord(in: payload, pos: &pos) {
            if header.recType == 0x03F1, header.body.count >= 4 {
                var reader = BinaryCursor(header.body)
                slideIDRef = (try? reader.readUInt32LE()) ?? 0
            } else if header.recType == 0x040C {
                extractDrawingTexts(in: header.body, depth: 0, frame: nil, into: &texts)
            }
        }
        let notes = texts.filter { $0.textType == 2 || texts.count == 1 }.map(\.text)
        if !notes.isEmpty { collector.containerNotesBySlideID[slideIDRef, default: []].append(contentsOf: notes) }
    }

    private func extractDrawingTexts(
        in slice: Data.SubSequence,
        depth: Int,
        frame: SlideFrame?,
        into output: inout [TextBlock]
    ) {
        guard depth <= 32 else { return }
        var pos = slice.startIndex
        var localFrame = frame
        var activeType: UInt32 = 1

        while let header = nextRecord(in: slice, pos: &pos) {
            switch header.recType {
            case 0xF010:
                localFrame = decodeClientAnchor(header.body) ?? localFrame
            case 0x0F9F where header.body.count >= 4:
                var reader = BinaryCursor(header.body)
                activeType = (try? reader.readUInt32LE()) ?? 1
            case 0x0FA0:
                let text = LegacyTextCodec.decodeUTF16LE(header.body)
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    output.append(TextBlock(textType: activeType, text: text, frame: localFrame))
                }
            case 0x0FA8:
                let text = LegacyTextCodec.decodeLatin1(header.body)
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    output.append(TextBlock(textType: activeType, text: text, frame: localFrame))
                }
            case 0xF004:
                extractDrawingTexts(in: header.body, depth: depth + 1, frame: nil, into: &output)
            default:
                if (header.verAndInst & 0x000F) == 0x000F || header.recType == 0xF00D {
                    extractDrawingTexts(in: header.body, depth: depth + 1, frame: localFrame, into: &output)
                }
            }
        }
    }

    private func decodeClientAnchor(_ body: Data.SubSequence) -> SlideFrame? {
        var reader = BinaryCursor(body)
        if body.count == 8 {
            guard let top = try? reader.readInt16LE(), let left = try? reader.readInt16LE(),
                  let right = try? reader.readInt16LE(), let bottom = try? reader.readInt16LE(),
                  right > left, bottom > top else { return nil }
            return SlideFrame.pt(
                x: Double(left) / 8.0,
                y: Double(top) / 8.0,
                width: Double(right - left) / 8.0,
                height: Double(bottom - top) / 8.0
            )
        }
        return decodeLongClientAnchor(body)
    }

    private func decodeLongClientAnchor(_ body: Data.SubSequence) -> SlideFrame? {
        var reader = BinaryCursor(body)
        guard body.count >= 16,
              let top = try? reader.readInt32LE(), let left = try? reader.readInt32LE(),
              let right = try? reader.readInt32LE(), let bottom = try? reader.readInt32LE(),
              right > left, bottom > top else { return nil }
        return SlideFrame.pt(
            x: Double(left) / 8.0,
            y: Double(top) / 8.0,
            width: Double(right - left) / 8.0,
            height: Double(bottom - top) / 8.0
        )
    }

    private func assembleSlides(from collector: StreamCollector) -> [Slide] {
        let count = max(collector.listSlides.count, collector.containerSlides.count)
        guard count > 0 else { return [] }
        return (0 ..< count).map { idx in
            let listPart = idx < collector.listSlides.count ? collector.listSlides[idx] : nil
            let contPart = idx < collector.containerSlides.count ? collector.containerSlides[idx] : nil
            var blocks = listPart?.texts ?? []
            var seen = Set(blocks.map { cleanPPTText($0.text) })
            for item in contPart?.texts ?? [] {
                let norm = cleanPPTText(item.text)
                if seen.insert(norm).inserted { blocks.append(item) }
            }
            let slideID = listPart?.slideID ?? 0
            let notesID = contPart?.notesID ?? 0
            let notes = collector.containerNotesBySlideID[slideID]
                ?? (notesID != 0 ? collector.containerNotesBySlideID[notesID] : nil)
                ?? collector.listNotesByID[slideID]
                ?? []
            return buildSlide(blocks: blocks, rawNotes: notes)
        }
    }

    private func buildSlide(blocks: [TextBlock], rawNotes: [String]) -> Slide {
        var titleText: String?
        var subtitleText: String?
        var elements: [SlideElement] = []
        var boxIdx = 0

        for block in blocks {
            let norm = cleanPPTText(block.text)
            guard !norm.isEmpty else { continue }
            if (block.textType == 0 || block.textType == 6) && titleText == nil {
                titleText = norm
            } else if block.textType == 5 && subtitleText == nil {
                subtitleText = norm
            } else {
                let defaultY = min(420.0, 120.0 + Double(boxIdx) * 110.0)
                let frame = block.frame ?? SlideFrame.pt(x: 64, y: defaultY, width: 832, height: 100)
                elements.append(.textBox(TextBox(makeTextBody(norm, fontSize: 18), frame: frame)))
                boxIdx += 1
            }
        }

        let joinedNotes = rawNotes.map(cleanPPTText).filter { !$0.isEmpty }.joined(separator: "\n")
        return Slide(
            layout: .titleAndContent,
            title: titleText,
            subtitle: subtitleText,
            elements: elements,
            notes: joinedNotes.isEmpty ? nil : SpeakerNotes(makeTextBody(joinedNotes, fontSize: 12))
        )
    }

    private func cleanPPTText(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{000B}", with: "\n")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
    }

    private func makeTextBody(_ text: String, fontSize: Double) -> TextBody {
        let style = TextStyle(fontSize: fontSize, isBold: false, isItalic: false)
        return TextBody(text, style: style)
    }
}
