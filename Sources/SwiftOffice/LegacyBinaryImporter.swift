#if os(macOS) || os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
import CoreFoundation
#elseif canImport(WinSDK)
import WinSDK
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftPPTX
import SwiftXLSX

/// Importers for legacy Microsoft Office binary formats (`[MS-XLS]`, `[MS-XLSB]`, `[MS-DOC]`, `[MS-PPT]`).
public enum LegacyBinaryImporter: Sendable {
    /// Imports a legacy BIFF8 `.xls` workbook from an OLE2/CFB container.
    /// Supports unencrypted streams, read-only `"VelvetSweatshop"` default obfuscation when `password` is `nil`,
    /// and explicit password decryption for XOR / Binary RC4 / CryptoAPI RC4 `FILEPASS` streams.
    public static func importXLS(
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
    public static func importXLSB(
        from package: OPCPackage,
        limits: SecurityLimits = .standard,
        allowMacros: Bool = true
    ) throws(OfficeError) -> Workbook {
        if !allowMacros && package.containsMacroPayloadPartsOrRelationships() {
            throw .securityLimitExceeded(
                "Macro-enabled [MS-XLSB] workbook blocked (set allowMacroAndTemplateVariants: true to allow)"
            )
        }
        return try XLSBWorkbookImporter(package: package, limits: limits, allowMacros: allowMacros).parse()
    }

    /// Imports a legacy Word 97-2003 `[MS-DOC]` `.doc` document from an OLE2/CFB container.
    public static func importDOC(
        from cfb: CFBContainer,
        limits: SecurityLimits = .standard,
        allowMacros: Bool = true
    ) throws(OfficeError) -> WordDocument {
        try LegacyCFBHelper.rejectIfEncryptedContainer(cfb)
        let rootLower = Set(cfb.rootEntryNames.map { $0.lowercased() })
        if !allowMacros && OfficeDocument.cfbHasVBAMacros(cfb, rootLower: rootLower) {
            throw .securityLimitExceeded(
                "Macro-enabled legacy [MS-DOC] document blocked (set allowMacroAndTemplateVariants: true to allow)"
            )
        }
        return try DOCBinaryImporter(cfb: cfb, limits: limits, allowMacros: allowMacros).parse()
    }

    /// Imports a legacy PowerPoint 97-2003 `[MS-PPT]` `.ppt` presentation from an OLE2/CFB container.
    public static func importPPT(
        from cfb: CFBContainer,
        limits: SecurityLimits = .standard,
        allowMacros: Bool = true
    ) throws(OfficeError) -> Presentation {
        try LegacyCFBHelper.rejectIfEncryptedContainer(cfb)
        let rootLower = Set(cfb.rootEntryNames.map { $0.lowercased() })
        if !allowMacros && OfficeDocument.cfbHasVBAMacros(cfb, rootLower: rootLower) {
            throw .securityLimitExceeded(
                "Macro-enabled legacy [MS-PPT] presentation blocked (set allowMacroAndTemplateVariants: true to allow)"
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

// MARK: - Multi-Codepage Legacy Text Codec (CP1250..1258, CP874, CP932/936/949/950, UTF-8, UTF-16)

enum LegacyTextCodec {
    private static let cp1250High: [UInt16] = [
        0x20AC, 0xFFFD, 0x201A, 0xFFFD, 0x201E, 0x2026, 0x2020, 0x2021, 0xFFFD, 0x2030, 0x0160, 0x2039, 0x015A, 0x0164, 0x017D, 0x0179,
        0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0xFFFD, 0x2122, 0x0161, 0x203A, 0x015B, 0x0165, 0x017E, 0x017A,
        0x00A0, 0x02C7, 0x02D8, 0x0141, 0x00A4, 0x0104, 0x00A6, 0x00A7, 0x00A8, 0x00A9, 0x015E, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x017B,
        0x00B0, 0x00B1, 0x02DB, 0x0142, 0x00B4, 0x00B5, 0x00B6, 0x00B7, 0x00B8, 0x0105, 0x015F, 0x00BB, 0x013D, 0x02DD, 0x013E, 0x017C,
        0x0154, 0x00C1, 0x00C2, 0x0102, 0x00C4, 0x0139, 0x0106, 0x00C7, 0x010C, 0x00C9, 0x0118, 0x00CB, 0x011A, 0x00CD, 0x00CE, 0x010E,
        0x0110, 0x0143, 0x0147, 0x00D3, 0x00D4, 0x0150, 0x00D6, 0x00D7, 0x0158, 0x016E, 0x00DA, 0x0170, 0x00DC, 0x00DD, 0x0162, 0x00DF,
        0x0155, 0x00E1, 0x00E2, 0x0103, 0x00E4, 0x013A, 0x0107, 0x00E7, 0x010D, 0x00E9, 0x0119, 0x00EB, 0x011B, 0x00ED, 0x00EE, 0x010F,
        0x0111, 0x0144, 0x0148, 0x00F3, 0x00F4, 0x0151, 0x00F6, 0x00F7, 0x0159, 0x016F, 0x00FA, 0x0171, 0x00FC, 0x00FD, 0x0163, 0x02D9
    ]

    private static let cp1251High: [UInt16] = [
        0x0402, 0x0403, 0x201A, 0x0453, 0x201E, 0x2026, 0x2020, 0x2021, 0x20AC, 0x2030, 0x0409, 0x2039, 0x040A, 0x040C, 0x040B, 0x040F,
        0x0452, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0xFFFD, 0x2122, 0x0459, 0x203A, 0x045A, 0x045C, 0x045B, 0x045F,
        0x00A0, 0x040E, 0x045E, 0x0408, 0x00A4, 0x0490, 0x00A6, 0x00A7, 0x0401, 0x00A9, 0x0404, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x0407,
        0x00B0, 0x00B1, 0x0406, 0x0456, 0x0491, 0x00B5, 0x00B6, 0x00B7, 0x0451, 0x2116, 0x0454, 0x00BB, 0x0458, 0x0405, 0x0455, 0x0457,
        0x0410, 0x0411, 0x0412, 0x0413, 0x0414, 0x0415, 0x0416, 0x0417, 0x0418, 0x0419, 0x041A, 0x041B, 0x041C, 0x041D, 0x041E, 0x041F,
        0x0420, 0x0421, 0x0422, 0x0423, 0x0424, 0x0425, 0x0426, 0x0427, 0x0428, 0x0429, 0x042A, 0x042B, 0x042C, 0x042D, 0x042E, 0x042F,
        0x0430, 0x0431, 0x0432, 0x0433, 0x0434, 0x0435, 0x0436, 0x0437, 0x0438, 0x0439, 0x043A, 0x043B, 0x043C, 0x043D, 0x043E, 0x043F,
        0x0440, 0x0441, 0x0442, 0x0443, 0x0444, 0x0445, 0x0446, 0x0447, 0x0448, 0x0449, 0x044A, 0x044B, 0x044C, 0x044D, 0x044E, 0x044F
    ]

    private static let cp1252High: [UInt16] = [
        0x20AC, 0xFFFD, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0xFFFD, 0x017D, 0xFFFD,
        0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0xFFFD, 0x017E, 0x0178,
        0x00A0, 0x00A1, 0x00A2, 0x00A3, 0x00A4, 0x00A5, 0x00A6, 0x00A7, 0x00A8, 0x00A9, 0x00AA, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x00AF,
        0x00B0, 0x00B1, 0x00B2, 0x00B3, 0x00B4, 0x00B5, 0x00B6, 0x00B7, 0x00B8, 0x00B9, 0x00BA, 0x00BB, 0x00BC, 0x00BD, 0x00BE, 0x00BF,
        0x00C0, 0x00C1, 0x00C2, 0x00C3, 0x00C4, 0x00C5, 0x00C6, 0x00C7, 0x00C8, 0x00C9, 0x00CA, 0x00CB, 0x00CC, 0x00CD, 0x00CE, 0x00CF,
        0x00D0, 0x00D1, 0x00D2, 0x00D3, 0x00D4, 0x00D5, 0x00D6, 0x00D7, 0x00D8, 0x00D9, 0x00DA, 0x00DB, 0x00DC, 0x00DD, 0x00DE, 0x00DF,
        0x00E0, 0x00E1, 0x00E2, 0x00E3, 0x00E4, 0x00E5, 0x00E6, 0x00E7, 0x00E8, 0x00E9, 0x00EA, 0x00EB, 0x00EC, 0x00ED, 0x00EE, 0x00EF,
        0x00F0, 0x00F1, 0x00F2, 0x00F3, 0x00F4, 0x00F5, 0x00F6, 0x00F7, 0x00F8, 0x00F9, 0x00FA, 0x00FB, 0x00FC, 0x00FD, 0x00FE, 0x00FF
    ]

    private static let cp1253High: [UInt16] = [
        0x20AC, 0xFFFD, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0xFFFD, 0x2030, 0xFFFD, 0x2039, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD,
        0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0xFFFD, 0x2122, 0xFFFD, 0x203A, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD,
        0x00A0, 0x0385, 0x0386, 0x00A3, 0x00A4, 0x00A5, 0x00A6, 0x00A7, 0x00A8, 0x00A9, 0xFFFD, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x2015,
        0x00B0, 0x00B1, 0x00B2, 0x00B3, 0x0384, 0x00B5, 0x00B6, 0x00B7, 0x0388, 0x0389, 0x038A, 0x00BB, 0x038C, 0x00BD, 0x038E, 0x038F,
        0x0390, 0x0391, 0x0392, 0x0393, 0x0394, 0x0395, 0x0396, 0x0397, 0x0398, 0x0399, 0x039A, 0x039B, 0x039C, 0x039D, 0x039E, 0x039F,
        0x03A0, 0x03A1, 0xFFFD, 0x03A3, 0x03A4, 0x03A5, 0x03A6, 0x03A7, 0x03A8, 0x03A9, 0x03AA, 0x03AB, 0x03AC, 0x03AD, 0x03AE, 0x03AF,
        0x03B0, 0x03B1, 0x03B2, 0x03B3, 0x03B4, 0x03B5, 0x03B6, 0x03B7, 0x03B8, 0x03B9, 0x03BA, 0x03BB, 0x03BC, 0x03BD, 0x03BE, 0x03BF,
        0x03C0, 0x03C1, 0x03C2, 0x03C3, 0x03C4, 0x03C5, 0x03C6, 0x03C7, 0x03C8, 0x03C9, 0x03CA, 0x03CB, 0x03CC, 0x03CD, 0x03CE, 0xFFFD
    ]

    private static let cp1254High: [UInt16] = [
        0x20AC, 0xFFFD, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0xFFFD, 0xFFFD, 0xFFFD,
        0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0xFFFD, 0xFFFD, 0x0178,
        0x00A0, 0x00A1, 0x00A2, 0x00A3, 0x00A4, 0x00A5, 0x00A6, 0x00A7, 0x00A8, 0x00A9, 0x00AA, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x00AF,
        0x00B0, 0x00B1, 0x00B2, 0x00B3, 0x00B4, 0x00B5, 0x00B6, 0x00B7, 0x00B8, 0x00B9, 0x00BA, 0x00BB, 0x00BC, 0x00BD, 0x00BE, 0x00BF,
        0x00C0, 0x00C1, 0x00C2, 0x00C3, 0x00C4, 0x00C5, 0x00C6, 0x00C7, 0x00C8, 0x00C9, 0x00CA, 0x00CB, 0x00CC, 0x00CD, 0x00CE, 0x00CF,
        0x011E, 0x00D1, 0x00D2, 0x00D3, 0x00D4, 0x00D5, 0x00D6, 0x00D7, 0x00D8, 0x00D9, 0x00DA, 0x00DB, 0x00DC, 0x0130, 0x015E, 0x00DF,
        0x00E0, 0x00E1, 0x00E2, 0x00E3, 0x00E4, 0x00E5, 0x00E6, 0x00E7, 0x00E8, 0x00E9, 0x00EA, 0x00EB, 0x00EC, 0x00ED, 0x00EE, 0x00EF,
        0x011F, 0x00F1, 0x00F2, 0x00F3, 0x00F4, 0x00F5, 0x00F6, 0x00F7, 0x00F8, 0x00F9, 0x00FA, 0x00FB, 0x00FC, 0x0131, 0x015F, 0x00FF
    ]

    private static let cp1255High: [UInt16] = [
        0x20AC, 0xFFFD, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0xFFFD, 0x2039, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD,
        0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0xFFFD, 0x203A, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD,
        0x00A0, 0x00A1, 0x00A2, 0x00A3, 0x20AA, 0x00A5, 0x00A6, 0x00A7, 0x00A8, 0x00A9, 0x00D7, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x00AF,
        0x00B0, 0x00B1, 0x00B2, 0x00B3, 0x00B4, 0x00B5, 0x00B6, 0x00B7, 0x00B8, 0x00B9, 0x00F7, 0x00BB, 0x00BC, 0x00BD, 0x00BE, 0x00BF,
        0x05B0, 0x05B1, 0x05B2, 0x05B3, 0x05B4, 0x05B5, 0x05B6, 0x05B7, 0x05B8, 0x05B9, 0xFFFD, 0x05BB, 0x05BC, 0x05BD, 0x05BE, 0x05BF,
        0x05C0, 0x05C1, 0x05C2, 0x05C3, 0x05F0, 0x05F1, 0x05F2, 0x05F3, 0x05F4, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD,
        0x05D0, 0x05D1, 0x05D2, 0x05D3, 0x05D4, 0x05D5, 0x05D6, 0x05D7, 0x05D8, 0x05D9, 0x05DA, 0x05DB, 0x05DC, 0x05DD, 0x05DE, 0x05DF,
        0x05E0, 0x05E1, 0x05E2, 0x05E3, 0x05E4, 0x05E5, 0x05E6, 0x05E7, 0x05E8, 0x05E9, 0x05EA, 0xFFFD, 0xFFFD, 0x200E, 0x200F, 0xFFFD
    ]

    private static let cp1256High: [UInt16] = [
        0x20AC, 0x067E, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0679, 0x2039, 0x0152, 0x0686, 0x0698, 0x0688,
        0x06AF, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x06A9, 0x2122, 0x0691, 0x203A, 0x0153, 0x200C, 0x200D, 0x06BA,
        0x00A0, 0x060C, 0x00A2, 0x00A3, 0x00A4, 0x00A5, 0x00A6, 0x00A7, 0x00A8, 0x00A9, 0x06BE, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x00AF,
        0x00B0, 0x00B1, 0x00B2, 0x00B3, 0x00B4, 0x00B5, 0x00B6, 0x00B7, 0x00B8, 0x00B9, 0x061B, 0x00BB, 0x00BC, 0x00BD, 0x00BE, 0x061F,
        0x06C1, 0x0621, 0x0622, 0x0623, 0x0624, 0x0625, 0x0626, 0x0627, 0x0628, 0x0629, 0x062A, 0x062B, 0x062C, 0x062D, 0x062E, 0x062F,
        0x0630, 0x0631, 0x0632, 0x0633, 0x0634, 0x0635, 0x0636, 0x00D7, 0x0637, 0x0638, 0x0639, 0x063A, 0x0640, 0x0641, 0x0642, 0x0643,
        0x00E0, 0x0644, 0x00E2, 0x0645, 0x0646, 0x0647, 0x0648, 0x00E7, 0x00E8, 0x00E9, 0x00EA, 0x00EB, 0x0649, 0x064A, 0x00EE, 0x00EF,
        0x064B, 0x064C, 0x064D, 0x064E, 0x00F4, 0x064F, 0x0650, 0x00F7, 0x0651, 0x00F9, 0x0652, 0x00FB, 0x00FC, 0x200E, 0x200F, 0x06D2
    ]

    private static let cp1257High: [UInt16] = [
        0x20AC, 0xFFFD, 0x201A, 0xFFFD, 0x201E, 0x2026, 0x2020, 0x2021, 0xFFFD, 0x2030, 0xFFFD, 0x2039, 0xFFFD, 0x00A8, 0x02C7, 0x00B8,
        0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0xFFFD, 0x2122, 0xFFFD, 0x203A, 0xFFFD, 0x00AF, 0x02DB, 0xFFFD,
        0x00A0, 0xFFFD, 0x00A2, 0x00A3, 0x00A4, 0xFFFD, 0x00A6, 0x00A7, 0x00D8, 0x00A9, 0x0156, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x00C6,
        0x00B0, 0x00B1, 0x00B2, 0x00B3, 0x00B4, 0x00B5, 0x00B6, 0x00B7, 0x00F8, 0x00B9, 0x0157, 0x00BB, 0x00BC, 0x00BD, 0x00BE, 0x00E6,
        0x0104, 0x012E, 0x0100, 0x0106, 0x00C4, 0x00C5, 0x0118, 0x0112, 0x010C, 0x00C9, 0x0179, 0x0116, 0x0122, 0x0136, 0x012A, 0x013B,
        0x0160, 0x0143, 0x0145, 0x00D3, 0x014C, 0x00D5, 0x00D6, 0x00D7, 0x0172, 0x0141, 0x015A, 0x016A, 0x00DC, 0x017B, 0x017D, 0x00DF,
        0x0105, 0x012F, 0x0101, 0x0107, 0x00E4, 0x00E5, 0x0119, 0x0113, 0x010D, 0x00E9, 0x017A, 0x0117, 0x0123, 0x0137, 0x012B, 0x013C,
        0x0161, 0x0144, 0x0146, 0x00F3, 0x014D, 0x00F5, 0x00F6, 0x00F7, 0x0173, 0x0142, 0x015B, 0x016B, 0x00FC, 0x017C, 0x017E, 0x02D9
    ]

    private static let cp1258High: [UInt16] = [
        0x20AC, 0xFFFD, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0xFFFD, 0x2039, 0x0152, 0xFFFD, 0xFFFD, 0xFFFD,
        0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0xFFFD, 0x203A, 0x0153, 0xFFFD, 0xFFFD, 0x0178,
        0x00A0, 0x00A1, 0x00A2, 0x00A3, 0x00A4, 0x00A5, 0x00A6, 0x00A7, 0x00A8, 0x00A9, 0x00AA, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x00AF,
        0x00B0, 0x00B1, 0x00B2, 0x00B3, 0x00B4, 0x00B5, 0x00B6, 0x00B7, 0x00B8, 0x00B9, 0x00BA, 0x00BB, 0x00BC, 0x00BD, 0x00BE, 0x00BF,
        0x00C0, 0x00C1, 0x00C2, 0x0102, 0x00C4, 0x00C5, 0x00C6, 0x00C7, 0x00C8, 0x00C9, 0x00CA, 0x00CB, 0x0300, 0x00CD, 0x00CE, 0x00CF,
        0x0110, 0x00D1, 0x0309, 0x00D3, 0x00D4, 0x01A0, 0x00D6, 0x00D7, 0x00D8, 0x00D9, 0x00DA, 0x00DB, 0x00DC, 0x01AF, 0x0303, 0x00DF,
        0x00E0, 0x00E1, 0x00E2, 0x0103, 0x00E4, 0x00E5, 0x00E6, 0x00E7, 0x00E8, 0x00E9, 0x00EA, 0x00EB, 0x0301, 0x00ED, 0x00EE, 0x00EF,
        0x0111, 0x00F1, 0x0323, 0x00F3, 0x00F4, 0x01A1, 0x00F6, 0x00F7, 0x00F8, 0x00F9, 0x00FA, 0x00FB, 0x00FC, 0x01B0, 0x20AB, 0x00FF
    ]

    private static let cp874High: [UInt16] = [
        0x20AC, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0x2026, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD,
        0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD,
        0x00A0, 0x0E01, 0x0E02, 0x0E03, 0x0E04, 0x0E05, 0x0E06, 0x0E07, 0x0E08, 0x0E09, 0x0E0A, 0x0E0B, 0x0E0C, 0x0E0D, 0x0E0E, 0x0E0F,
        0x0E10, 0x0E11, 0x0E12, 0x0E13, 0x0E14, 0x0E15, 0x0E16, 0x0E17, 0x0E18, 0x0E19, 0x0E1A, 0x0E1B, 0x0E1C, 0x0E1D, 0x0E1E, 0x0E1F,
        0x0E20, 0x0E21, 0x0E22, 0x0E23, 0x0E24, 0x0E25, 0x0E26, 0x0E27, 0x0E28, 0x0E29, 0x0E2A, 0x0E2B, 0x0E2C, 0x0E2D, 0x0E2E, 0x0E2F,
        0x0E30, 0x0E31, 0x0E32, 0x0E33, 0x0E34, 0x0E35, 0x0E36, 0x0E37, 0x0E38, 0x0E39, 0x0E3A, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0x0E3F,
        0x0E40, 0x0E41, 0x0E42, 0x0E43, 0x0E44, 0x0E45, 0x0E46, 0x0E47, 0x0E48, 0x0E49, 0x0E4A, 0x0E4B, 0x0E4C, 0x0E4D, 0x0E4E, 0x0E4F,
        0x0E50, 0x0E51, 0x0E52, 0x0E53, 0x0E54, 0x0E55, 0x0E56, 0x0E57, 0x0E58, 0x0E59, 0x0E5A, 0x0E5B, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD
    ]

    static func codePageForLCID(_ lid: UInt16) -> UInt16 {
        switch lid & 0x03FF {
        case 0x11: return 932 // Japanese
        case 0x04:
            // Chinese: 0x0804 / 0x1004 Simplified (936), 0x0404 / 0x0C04 / 0x1404 Traditional (950)
            return (lid == 0x0804 || lid == 0x1004) ? 936 : 950
        case 0x12: return 949 // Korean
        case 0x1E: return 874 // Thai
        case 0x08: return 1253 // Greek
        case 0x1F: return 1254 // Turkish
        case 0x0D: return 1255 // Hebrew
        case 0x01, 0x29: return 1256 // Arabic / Persian
        case 0x25, 0x26, 0x27: return 1257 // Baltic
        case 0x2A: return 1258 // Vietnamese
        case 0x02, 0x19, 0x22, 0x23: return 1251 // Cyrillic
        case 0x05, 0x0E, 0x15, 0x18, 0x1A, 0x1B, 0x24: return 1250 // Central European
        default: return 1252
        }
    }

    static func decode(_ bytes: Data.SubSequence, codePage: UInt16) -> String {
        if bytes.isEmpty { return "" }
        switch codePage {
        case 65001:
            return String(decoding: bytes, as: UTF8.self)
        case 1200:
            return decodeUTF16LE(bytes)
        case 1201:
            return decodeUTF16BE(bytes)
        case 20127, 28591, 367, 819:
            return decodeLatin1(bytes)
        case 1250: return decodeSingleByteTable(bytes, highTable: cp1250High)
        case 1251: return decodeSingleByteTable(bytes, highTable: cp1251High)
        case 1252, 0: return decodeSingleByteTable(bytes, highTable: cp1252High)
        case 1253: return decodeSingleByteTable(bytes, highTable: cp1253High)
        case 1254: return decodeSingleByteTable(bytes, highTable: cp1254High)
        case 1255: return decodeSingleByteTable(bytes, highTable: cp1255High)
        case 1256: return decodeSingleByteTable(bytes, highTable: cp1256High)
        case 1257: return decodeSingleByteTable(bytes, highTable: cp1257High)
        case 1258: return decodeSingleByteTable(bytes, highTable: cp1258High)
        case 874: return decodeSingleByteTable(bytes, highTable: cp874High)
        default:
            return decodeMultiByteOrExtended(bytes, codePage: codePage)
        }
    }

    private static func decodeSingleByteTable(_ bytes: Data.SubSequence, highTable: [UInt16]) -> String {
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count)
        for byte in bytes {
            units.append(byte < 0x80 ? UInt16(byte) : highTable[Int(byte - 0x80)])
        }
        return String(decoding: units, as: UTF16.self)
    }

    private static func decodeMultiByteOrExtended(_ bytes: Data.SubSequence, codePage: UInt16) -> String {
        let rawData = Data(bytes)
        #if os(macOS) || os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
        let cfEnc = CFStringConvertWindowsCodepageToEncoding(UInt32(codePage))
        if cfEnc != kCFStringEncodingInvalidId {
            let nsEnc = CFStringConvertEncodingToNSStringEncoding(cfEnc)
            if let decoded = String(data: rawData, encoding: String.Encoding(rawValue: nsEnc)) {
                return decoded
            }
        }
        #elseif canImport(WinSDK)
        if let decoded = decodeWithWinSDK(rawData, codePage: codePage) {
            return decoded
        }
        #elseif canImport(Glibc)
        if let decoded = decodeWithGlibcIconv(rawData, codePage: codePage) {
            return decoded
        }
        #endif

        switch codePage {
        case 932, 10001:
            if let sjis = String(data: rawData, encoding: .shiftJIS) { return sjis }
            if let dosJP = String(data: rawData, encoding: String.Encoding(rawValue: 0x8000_0420)) { return dosJP }
            return decodeShiftJISFallback(bytes)
        case 20932, 51932:
            if let euc = String(data: rawData, encoding: .japaneseEUC) { return euc }
        case 936, 54936:
            if let gb18030 = String(data: rawData, encoding: String.Encoding(rawValue: 0x8000_0632)) { return gb18030 }
            if let gbk = String(data: rawData, encoding: String.Encoding(rawValue: 0x8000_0421)) { return gbk }
        case 949:
            if let kor = String(data: rawData, encoding: String.Encoding(rawValue: 0x8000_0422)) { return kor }
        case 950:
            if let big5 = String(data: rawData, encoding: String.Encoding(rawValue: 0x8000_0423)) { return big5 }
            if let big5hk = String(data: rawData, encoding: String.Encoding(rawValue: 0x8000_0A06)) { return big5hk }
        case 10000:
            if let mac = String(data: rawData, encoding: .macOSRoman) { return mac }
        case 28592:
            if let latin2 = String(data: rawData, encoding: .isoLatin2) { return latin2 }
        default:
            break
        }
        return decodeSingleByteTable(bytes, highTable: cp1252High)
    }

    #if canImport(WinSDK)
    private static func decodeWithWinSDK(_ rawData: Data, codePage: UInt16) -> String? {
        if rawData.isEmpty { return "" }
        guard let byteCount = Int32(exactly: rawData.count) else { return nil }
        return rawData.withUnsafeBytes { rawBuf -> String? in
            guard let basePtr = rawBuf.baseAddress?.assumingMemoryBound(to: CHAR.self) else { return nil }
            let needed = MultiByteToWideChar(UINT(codePage), 0, basePtr, byteCount, nil, 0)
            guard needed > 0 else { return nil }
            var wide = [WCHAR](repeating: 0, count: Int(needed))
            let written = wide.withUnsafeMutableBufferPointer { wideBuf in
                MultiByteToWideChar(UINT(codePage), 0, basePtr, byteCount, wideBuf.baseAddress, needed)
            }
            guard written > 0 else { return nil }
            let units = wide.prefix(Int(written)).map { UInt16(truncatingIfNeeded: $0) }
            return String(decoding: units, as: UTF16.self)
        }
    }
    #endif

    #if canImport(Glibc)
    private static func iconvCharsets(for codePage: UInt16) -> [String] {
        switch codePage {
        case 932, 10001: return ["CP932", "SHIFT_JIS"]
        case 20932, 51932: return ["EUC-JP"]
        case 936, 54936: return ["GB18030", "CP936", "GBK"]
        case 949: return ["CP949", "EUC-KR"]
        case 950: return ["CP950", "BIG5"]
        case 10000: return ["MACINTOSH"]
        case 28592: return ["ISO-8859-2"]
        default: return ["CP\(codePage)"]
        }
    }

    private static func decodeWithGlibcIconv(_ rawData: Data, codePage: UInt16) -> String? {
        if rawData.isEmpty { return "" }
        let invalidHandle = iconv_t(bitPattern: -1)
        for charset in iconvCharsets(for: codePage) {
            let descriptor = "UTF-8".withCString { toPtr in
                charset.withCString { fromPtr in iconv_open(toPtr, fromPtr) }
            }
            guard let cd = descriptor, cd != invalidHandle else { continue }
            defer { _ = iconv_close(cd) }

            var inBytes = [CChar](repeating: 0, count: rawData.count)
            for (idx, b) in rawData.enumerated() { inBytes[idx] = CChar(bitPattern: b) }
            var outBytes = [CChar](repeating: 0, count: rawData.count * 4 + 8)
            let outCap = outBytes.count
            var inLeft = inBytes.count
            var outLeft = outCap

            let rc = inBytes.withUnsafeMutableBufferPointer { inBuf in
                outBytes.withUnsafeMutableBufferPointer { outBuf -> Int in
                    var inPtr: UnsafeMutablePointer<CChar>? = inBuf.baseAddress
                    var outPtr: UnsafeMutablePointer<CChar>? = outBuf.baseAddress
                    return iconv(cd, &inPtr, &inLeft, &outPtr, &outLeft)
                }
            }
            if rc != Int(bitPattern: ~0) && inLeft == 0 {
                let written = outCap - outLeft
                let utf8 = outBytes.prefix(written).map { UInt8(bitPattern: $0) }
                return String(decoding: utf8, as: UTF8.self)
            }
        }
        return nil
    }
    #endif

    /// Pure-Swift Shift-JIS fallback covering ASCII, JIS X 0201 half-width Katakana, and JIS X 0208 Hiragana/Katakana.
    private static func decodeShiftJISFallback(_ bytes: Data.SubSequence) -> String {
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count)
        var idx = bytes.startIndex
        while idx < bytes.endIndex {
            let b1 = bytes[idx]
            idx = bytes.index(after: idx)
            if b1 < 0x80 {
                units.append(UInt16(b1))
            } else if b1 >= 0xA1 && b1 <= 0xDF {
                units.append(0xFF61 + UInt16(b1 - 0xA1))
            } else if idx < bytes.endIndex {
                let b2 = bytes[idx]
                idx = bytes.index(after: idx)
                if b1 == 0x82 && b2 >= 0x9F && b2 <= 0xF1 {
                    units.append(0x3041 + UInt16(b2 - 0x9F))
                } else if b1 == 0x83 && b2 >= 0x40 && b2 <= 0x96 && b2 != 0x7F {
                    let offset = b2 < 0x7F ? UInt16(b2 - 0x40) : UInt16(b2 - 0x41)
                    units.append(0x30A1 + offset)
                } else if b1 == 0x81 && b2 == 0x40 {
                    units.append(0x3000)
                } else if b1 == 0x81 && b2 == 0x5B {
                    units.append(0x30FC)
                } else {
                    units.append(0xFFFD)
                }
            } else {
                units.append(0xFFFD)
            }
        }
        return String(decoding: units, as: UTF16.self)
    }

    static func decodeCP1252(_ bytes: Data.SubSequence) -> String {
        decodeSingleByteTable(bytes, highTable: cp1252High)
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

    static func decodeUTF16BE(_ bytes: Data.SubSequence) -> String {
        let pairCount = bytes.count / 2
        if pairCount == 0 { return "" }
        var units: [UInt16] = []
        units.reserveCapacity(pairCount)
        var idx = bytes.startIndex
        for _ in 0 ..< pairCount {
            let high = UInt16(bytes[idx]) << 8
            let low = UInt16(bytes[bytes.index(after: idx)])
            units.append(high | low)
            idx = bytes.index(idx, offsetBy: 2)
        }
        return String(decoding: units, as: UTF16.self)
    }

    static func trimNullTerminator(_ text: String) -> String {
        guard let nullIdx = text.firstIndex(of: "\0") else { return text }
        return String(text[..<nullIdx])
    }
}

// MARK: - OLE2/CFB Container & PropertySet Helpers

enum LegacyCFBHelper {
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

// MARK: - Shared Spreadsheet Binary Helpers (BIFF8 & XLSB)

struct BIFFHyperlinkPatch: Sendable {
    var startRow: Int
    var endRow: Int
    var startCol: Int
    var endCol: Int
    var target: String
}

enum BIFFSpec {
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

    static func validatedRow(_ zeroBasedRow: Int, label: String) throws(OfficeError) -> Int {
        guard zeroBasedRow >= 0 && zeroBasedRow < CellAddress.maxRow else {
            throw .invalidArchive("Out-of-bounds \(label) row index \(zeroBasedRow) in legacy spreadsheet")
        }
        return zeroBasedRow + 1
    }

    static func validatedColumn(_ zeroBasedCol: Int, label: String) throws(OfficeError) -> Int {
        guard zeroBasedCol >= 0 && zeroBasedCol < CellAddress.maxColumn else {
            throw .invalidArchive("Out-of-bounds \(label) column index \(zeroBasedCol) in legacy spreadsheet")
        }
        return zeroBasedCol + 1
    }

    static func applyHyperlinks(_ patches: [BIFFHyperlinkPatch], to sheet: inout Worksheet) throws(OfficeError) {
        for patch in patches {
            guard patch.startRow >= 1, patch.startRow <= CellAddress.maxRow,
                  patch.endRow >= patch.startRow, patch.endRow <= CellAddress.maxRow,
                  patch.startCol >= 1, patch.startCol <= CellAddress.maxColumn,
                  patch.endCol >= patch.startCol, patch.endCol <= CellAddress.maxColumn else {
                throw .invalidArchive("Out-of-bounds hyperlink coordinates in legacy spreadsheet")
            }
            let maxRow = min(patch.endRow, min(CellAddress.maxRow, patch.startRow + 256))
            let maxCol = min(patch.endCol, min(CellAddress.maxColumn, patch.startCol + 64))
            for row in patch.startRow ... maxRow {
                for col in patch.startCol ... maxCol {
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
