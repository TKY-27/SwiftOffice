import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftPPTX
import SwiftXLSX

/// Importers for legacy Microsoft Office binary formats (`[MS-XLS]`, `[MS-XLSB]`, `[MS-DOC]`, `[MS-PPT]`).
package enum LegacyBinaryImporter: Sendable {
    /// Imports a legacy BIFF8 `.xls` workbook from an OLE2/CFB container.
    /// Supports unencrypted streams, read-only `"VelvetSweatshop"` default obfuscation when `password` is `nil`,
    /// and explicit password decryption for XOR / Binary RC4 / CryptoAPI RC4 `FILEPASS` streams.
    package static func importXLS(
        from cfb: CFBContainer,
        password: String? = nil,
        limits: SecurityLimits = .standard,
        allowMacros: Bool = true
    ) throws(OfficeError) -> Workbook {
        try LegacyCFBHelper.rejectIfEncryptedContainer(cfb)
        return try BIFF8WorkbookImporter(
            cfb: cfb,
            password: password,
            limits: limits,
            allowMacros: allowMacros
        ).parse()
    }

    /// Imports a binary `[MS-XLSB]` `.xlsb` workbook from an OPC package.
    package static func importXLSB(
        from package: OPCPackage,
        limits: SecurityLimits = .standard,
        allowMacros: Bool = true
    ) throws(OfficeError) -> Workbook {
        if !allowMacros && package.containsMacroPayloadPartsOrRelationships() {
            throw .macrosNotAllowed(
                "Macro-enabled [MS-XLSB] workbook blocked (set allowMacros: true to allow)"
            )
        }
        return try XLSBWorkbookImporter(package: package, limits: limits, allowMacros: allowMacros).parse()
    }

    /// Imports a legacy Word 97-2003 `[MS-DOC]` `.doc` document from an OLE2/CFB container.
    package static func importDOC(
        from cfb: CFBContainer,
        limits: SecurityLimits = .standard,
        allowMacros: Bool = true
    ) throws(OfficeError) -> WordDocument {
        try LegacyCFBHelper.rejectIfEncryptedContainer(cfb)
        let rootLower = Set(cfb.rootEntryNames.map { $0.lowercased() })
        if !allowMacros && OfficeDocument.cfbHasVBAMacros(cfb, rootLower: rootLower) {
            throw .macrosNotAllowed(
                "Macro-enabled legacy [MS-DOC] document blocked (set allowMacros: true to allow)"
            )
        }
        return try DOCBinaryImporter(cfb: cfb, limits: limits, allowMacros: allowMacros).parse()
    }

    /// Imports a legacy PowerPoint 97-2003 `[MS-PPT]` `.ppt` presentation from an OLE2/CFB container.
    package static func importPPT(
        from cfb: CFBContainer,
        limits: SecurityLimits = .standard,
        allowMacros: Bool = true
    ) throws(OfficeError) -> Presentation {
        try LegacyCFBHelper.rejectIfEncryptedContainer(cfb)
        let rootLower = Set(cfb.rootEntryNames.map { $0.lowercased() })
        if !allowMacros && OfficeDocument.cfbHasVBAMacros(cfb, rootLower: rootLower) {
            throw .macrosNotAllowed(
                "Macro-enabled legacy [MS-PPT] presentation blocked (set allowMacros: true to allow)"
            )
        }
        return try PPTBinaryImporter(cfb: cfb, limits: limits, allowMacros: allowMacros).parse()
    }
}

// MARK: - Overflow-Safe Binary Primitives

struct BinaryCursor: Sendable {
    let data: Data
    let base: Int
    let count: Int
    var offset: Int

    init(_ data: Data) {
        self.data = data
        self.base = data.startIndex
        self.count = data.count
        self.offset = 0
    }

    var remaining: Int { count - offset }

    func hasBytes(_ needed: Int) -> Bool {
        needed >= 0 && offset >= 0 && offset <= count && needed <= count - offset
    }

    mutating func skip(_ length: Int) throws(OfficeError) {
        guard hasBytes(length) else { throw .damaged("Unexpected end of legacy binary stream") }
        offset += length
    }

    mutating func readSlice(_ length: Int) throws(OfficeError) -> Data.SubSequence {
        guard hasBytes(length) else { throw .damaged("Unexpected end of legacy binary slice") }
        let start = base + offset
        offset += length
        return data[start ..< (start + length)]
    }

    mutating func readUInt8() throws(OfficeError) -> UInt8 {
        guard hasBytes(1) else { throw .damaged("Unexpected end of stream reading UInt8") }
        let value = data[base + offset]
        offset += 1
        return value
    }

    mutating func readUInt16LE() throws(OfficeError) -> UInt16 {
        guard hasBytes(2) else { throw .damaged("Unexpected end of stream reading UInt16") }
        let pos = base + offset
        offset += 2
        return UInt16(data[pos]) | (UInt16(data[pos + 1]) << 8)
    }

    mutating func readInt16LE() throws(OfficeError) -> Int16 {
        Int16(bitPattern: try readUInt16LE())
    }

    mutating func readUInt32LE() throws(OfficeError) -> UInt32 {
        guard hasBytes(4) else { throw .damaged("Unexpected end of stream reading UInt32") }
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
            throw .damaged("Out-of-bounds UInt16 read in binary stream")
        }
        let pos = data.startIndex + offset
        return UInt16(data[pos]) | (UInt16(data[pos + 1]) << 8)
    }

    static func uint32LE(_ data: Data, at offset: Int) throws(OfficeError) -> UInt32 {
        guard canRead(data, at: offset, length: 4) else {
            throw .damaged("Out-of-bounds UInt32 read in binary stream")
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
            throw .damaged("Out-of-bounds slice read in binary stream")
        }
        let start = data.startIndex + offset
        return data[start ..< (start + length)]
    }
}

// MARK: - OLE2/CFB Container and PropertySet Helpers

enum LegacyCFBHelper {
    static func rejectIfEncryptedContainer(_ cfb: CFBContainer) throws(OfficeError) {
        for entry in cfb.rootEntryNames {
            let lower = entry.lowercased()
            if lower == "encryptedpackage" || lower == "encryptioninfo" || lower == "encryptedsummary" {
                throw .unsupportedEncryption("Encrypted Office CFB container")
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

    static func readSummaryProperties(from cfb: CFBContainer, fallbackCodePage: UInt16 = 1252) -> DocumentProperties {
        readSummaryAndCodePage(from: cfb, fallbackCodePage: fallbackCodePage).properties
    }

    static func readSummaryAndCodePage(
        from cfb: CFBContainer,
        fallbackCodePage: UInt16 = 1252
    ) -> (properties: DocumentProperties, codePage: UInt16?) {
        var props = DocumentProperties()
        guard let stream = findStream(["\u{0005}SummaryInformation"], in: cfb), stream.count >= 48,
              let byteOrder = try? BinaryCursor.uint16LE(stream, at: 0), byteOrder == 0xFFFE,
              let sectionCount = try? BinaryCursor.uint32LE(stream, at: 24), sectionCount >= 1,
              let sectionOffset32 = try? BinaryCursor.uint32LE(stream, at: 44),
              UInt64(sectionOffset32) <= UInt64(stream.count - 8),
              let secBase = Int(exactly: sectionOffset32) else {
            return (props, readDocumentSummaryCodePage(from: cfb))
        }
        guard let propCount32 = try? BinaryCursor.uint32LE(stream, at: secBase + 4) else {
            return (props, readDocumentSummaryCodePage(from: cfb))
        }
        let count = Int(min(propCount32, 64))

        // Pass 1: discover PIDSI_CODEPAGE (propID == 1)
        var detectedCodePage: UInt16?
        for idx in 0 ..< count {
            let pairPos = secBase + 8 + idx * 8
            guard let propID = try? BinaryCursor.uint32LE(stream, at: pairPos),
                  propID == 1,
                  let valRel = try? BinaryCursor.uint32LE(stream, at: pairPos + 4),
                  UInt64(valRel) <= UInt64(stream.count - secBase),
                  let valRelInt = Int(exactly: valRel) else {
                continue
            }
            detectedCodePage = readTypedCodePage(stream, at: secBase + valRelInt)
            break
        }
        if detectedCodePage == nil {
            detectedCodePage = readDocumentSummaryCodePage(from: cfb)
        }
        let effectiveCP = detectedCodePage ?? fallbackCodePage

        // Pass 2: decode string properties using effective codepage
        for idx in 0 ..< count {
            let pairPos = secBase + 8 + idx * 8
            guard let propID = try? BinaryCursor.uint32LE(stream, at: pairPos),
                  let valRel = try? BinaryCursor.uint32LE(stream, at: pairPos + 4) else {
                break
            }
            if propID == 1 { continue }
            guard UInt64(valRel) <= UInt64(stream.count - secBase),
                  let valRelInt = Int(exactly: valRel) else {
                continue
            }
            if let text = readTypedPropertyString(stream, at: secBase + valRelInt, codePage: effectiveCP),
               !text.isEmpty {
                applySummaryProperty(propID: propID, value: text, to: &props)
            }
        }
        return (props, detectedCodePage)
    }

    private static func readDocumentSummaryCodePage(from cfb: CFBContainer) -> UInt16? {
        guard let stream = findStream(["\u{0005}DocumentSummaryInformation"], in: cfb), stream.count >= 48,
              let byteOrder = try? BinaryCursor.uint16LE(stream, at: 0), byteOrder == 0xFFFE,
              let sectionCount = try? BinaryCursor.uint32LE(stream, at: 24), sectionCount >= 1,
              let sectionOffset32 = try? BinaryCursor.uint32LE(stream, at: 44),
              UInt64(sectionOffset32) <= UInt64(stream.count - 8),
              let secBase = Int(exactly: sectionOffset32) else {
            return nil
        }
        guard let propCount32 = try? BinaryCursor.uint32LE(stream, at: secBase + 4) else { return nil }
        for idx in 0 ..< Int(min(propCount32, 64)) {
            let pairPos = secBase + 8 + idx * 8
            if (try? BinaryCursor.uint32LE(stream, at: pairPos)) == 1,
               let valRel = try? BinaryCursor.uint32LE(stream, at: pairPos + 4),
               UInt64(valRel) <= UInt64(stream.count - secBase),
               let valRelInt = Int(exactly: valRel) {
                return readTypedCodePage(stream, at: secBase + valRelInt)
            }
        }
        return nil
    }

    private static func readTypedCodePage(_ stream: Data, at offset: Int) -> UInt16? {
        guard let vtType = try? BinaryCursor.uint16LE(stream, at: offset) else { return nil }
        switch vtType {
        case 0x0002, 0x0012: // VT_I2 / VT_UI2 (signed -535 == 0xFDE9 == 65001 UTF-8)
            return try? BinaryCursor.uint16LE(stream, at: offset + 4)
        case 0x0003, 0x0013: // VT_I4 / VT_UI4
            if let raw32 = try? BinaryCursor.uint32LE(stream, at: offset + 4) {
                return UInt16(truncatingIfNeeded: raw32)
            }
            return nil
        default:
            return nil
        }
    }

    private static func readTypedPropertyString(_ stream: Data, at offset: Int, codePage: UInt16) -> String? {
        guard let vtType = try? BinaryCursor.uint16LE(stream, at: offset),
              let count32 = try? BinaryCursor.uint32LE(stream, at: offset + 4),
              count32 > 0, count32 <= 65_536 else {
            return nil
        }
        let rawCount = Int(count32)
        if vtType == 0x001E, let slice = try? BinaryCursor.slice(stream, at: offset + 8, length: rawCount) {
            return LegacyTextCodec.trimNullTerminator(LegacyTextCodec.decode(slice, codePage: codePage))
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

// MARK: - Shared Spreadsheet Binary Helpers (BIFF8 and XLSB)

struct BIFFHyperlinkPatch: Sendable {
    var startRow: Int
    var endRow: Int
    var startCol: Int
    var endCol: Int
    var target: String
}

enum BIFFSpec {
    static func calendarFormat(_ style: CellStyle?) -> ParsedFormat? {
        guard let format = style?.numberFormat.map(ParsedFormat.parse), format.canBeCalendarDate else { return nil }
        return format
    }

    static func decodeRK(_ raw: UInt32) -> Double {
        let divideBy100 = (raw & 0x01) != 0
        let isSignedInt = (raw & 0x02) != 0
        var number = isSignedInt
            ? Double(Int32(bitPattern: raw) >> 2)
            : Double(bitPattern: UInt64(raw & 0xFFFF_FFFC) << 32)
        if divideBy100 { number /= 100.0 }
        return number
    }

    static func excelError(for code: UInt8) -> ExcelError {
        switch code {
        case 0x00: return .null
        case 0x07: return .div0
        case 0x0F: return .value
        case 0x17: return .ref
        case 0x1D: return .name
        case 0x24: return .num
        case 0x2A: return .na
        case 0x2B: return .gettingData
        default: return .value
        }
    }

    static func cellValue(forNumber value: Double) -> CellValue {
        (value.isNaN || value.isInfinite) ? .error(.num) : .number(value)
    }

    static func validatedRow(_ zeroBasedRow: Int, label: String) throws(OfficeError) -> Int {
        guard zeroBasedRow >= 0 && zeroBasedRow < CellAddress.maxRow else {
            throw .damaged("Out-of-bounds \(label) row index \(zeroBasedRow) in legacy spreadsheet")
        }
        return zeroBasedRow + 1
    }

    static func validatedColumn(_ zeroBasedCol: Int, label: String) throws(OfficeError) -> Int {
        guard zeroBasedCol >= 0 && zeroBasedCol < CellAddress.maxColumn else {
            throw .damaged("Out-of-bounds \(label) column index \(zeroBasedCol) in legacy spreadsheet")
        }
        return zeroBasedCol + 1
    }

    static func applyHyperlinks(
        _ patches: [BIFFHyperlinkPatch], to sheet: inout Worksheet, report: ConversionIssues
    ) throws(OfficeError) {
        for patch in patches {
            guard patch.startRow >= 1, patch.startRow <= CellAddress.maxRow,
                  patch.endRow >= patch.startRow, patch.endRow <= CellAddress.maxRow,
                  patch.startCol >= 1, patch.startCol <= CellAddress.maxColumn,
                  patch.endCol >= patch.startCol, patch.endCol <= CellAddress.maxColumn else {
                throw .damaged("Out-of-bounds hyperlink coordinates in legacy spreadsheet")
            }
            let maxRow = min(patch.endRow, min(CellAddress.maxRow, patch.startRow + 256))
            let maxCol = min(patch.endCol, min(CellAddress.maxColumn, patch.startCol + 64))
            if maxRow < patch.endRow || maxCol < patch.endCol {
                report.warn("IMPORT_HYPERLINK_TRUNCATED", "Only part of a hyperlink range fit the cell expansion limit.")
            }
            for row in patch.startRow ... maxRow {
                for col in patch.startCol ... maxCol {
                    var cell = sheet[row, col] ?? Cell(.blank)
                    cell.hyperlink = patch.target
                    sheet[row, col] = cell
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
        cursor: inout BinaryCursor,
        limits: SecurityLimits
    ) throws(OfficeError) -> [Data.SubSequence] {
        var segments: [Data.SubSequence] = [first]
        while cursor.hasBytes(4) {
            let saved = cursor.offset
            let nextType = try cursor.readUInt16LE()
            let nextLen = Int(try cursor.readUInt16LE())
            if nextType == 0x003C {
                guard segments.count <= limits.maxXMLNodeCount else { throw .limitExceeded("Too many XLS continuation records") }
                segments.append(try cursor.readSlice(nextLen))
            } else {
                cursor.offset = saved
                break
            }
        }
        return segments
    }
}
