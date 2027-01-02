import Foundation
import SwiftOfficeCore
import SwiftXLSX

// MARK: - [MS-XLS] BIFF8 Importer and Split-String Decoder

struct BIFFFontRecord: Sendable {
    var name: String?
    var sizePoints: Double?
    var colorIndex: UInt16
    var isBold: Bool
    var isItalic: Bool
    var isUnderlined = false
    var isStrikethrough = false
}

struct BIFFXFRecord: Sendable {
    var fontIndex: UInt16
    var formatIndex: UInt16
    var protection: UInt16
    var alignment: UInt8
    var rotation: UInt8
    /// The depth of the text and whether it shrinks. Older files than BIFF8 have neither.
    var indent: UInt8 = 0
    /// Line style and color of the left, right, top and bottom edge and of the diagonals.
    var edges: [(style: Int, color: UInt16)]
    var diagonals: UInt32 = 0
    var fillPattern: UInt8
    var fillForeColor: UInt16

    init(_ reader: inout BinaryCursor, isBIFF8: Bool) throws(OfficeError) {
        fontIndex = try reader.readUInt16LE()
        formatIndex = try reader.readUInt16LE()
        protection = try reader.readUInt16LE()
        alignment = try reader.readUInt8()
        rotation = try reader.readUInt8()
        if isBIFF8 {
            indent = try reader.readUInt8()
            try reader.skip(1)
        } else {
            rotation = [0, 255, 90, 180][Int(rotation & 3)]
        }
        let first = try reader.readUInt32LE(), second = try reader.readUInt32LE()
        func bits(_ value: UInt32, _ shift: UInt32, _ mask: UInt32) -> Int { Int((value >> shift) & mask) }
        func color(_ value: UInt32, _ shift: UInt32) -> UInt16 { UInt16((value >> shift) & 0x7F) }
        if isBIFF8 {
            edges = [
                (bits(first, 0, 15), color(first, 16)), (bits(first, 4, 15), color(first, 23)),
                (bits(first, 8, 15), color(second, 0)), (bits(first, 12, 15), color(second, 7)),
                (bits(second, 21, 15), color(second, 14))
            ]
            diagonals = first >> 30
            fillPattern = UInt8(second >> 26)
            fillForeColor = try reader.readUInt16LE() & 0x7F
        } else {
            edges = [
                (bits(second, 3, 7), color(second, 16)), (bits(second, 6, 7), color(second, 23)),
                (bits(second, 0, 7), color(second, 9)), (bits(first, 22, 7), color(first, 25))
            ]
            fillPattern = UInt8(bits(first, 16, 0x3F))
            fillForeColor = color(first, 0)
        }
    }

    func borders(palette: [UInt16: String]) -> CellBorders {
        // The color after those of the palette is the automatic one.
        let lines = edges.map { LegacyCellLook.edge($0.style, color: $0.color == 64 ? nil : palette[$0.color]) }
        let hasDiagonal = lines.count > 4 && diagonals != 0
        return CellBorders(
            top: lines[2], bottom: lines[3], left: lines[0], right: lines[1], diagonal: hasDiagonal ? lines[4] : nil,
            hasDiagonalUp: hasDiagonal && diagonals & 2 != 0, hasDiagonalDown: hasDiagonal && diagonals & 1 != 0
        )
    }
}

struct BIFFBoundSheet: Sendable {
    var streamOffset: Int
    var hiddenState: UInt8
    var sheetType: UInt8
    var name: String

    var visibility: WorksheetVisibility {
        switch hiddenState & 3 {
        case 1: .hidden
        case 2: .veryHidden
        default: .visible
        }
    }
}

struct BIFFCellCoord: Sendable {
    var row: Int
    var col: Int
    var xfIndex: Int
}

struct BIFFGlobalsState: Sendable {
    var formulas = BIFFFormulaBook(wide: false)
    var preBIFF8 = false
    var uses1904DateSystem = false
    var precisionAsShown = false
    var codePage: UInt16 = 1200
    var palette: [UInt16: String] = BIFFSpec.defaultPalette()
    var formats: [UInt16: String] = BIFFSpec.builtInFormats
    var fonts: [BIFFFontRecord] = []
    var xfRecords: [BIFFXFRecord] = []
    var boundSheets: [BIFFBoundSheet] = []
    var sharedStrings: [String] = []
    var resolvedStyles: [CellStyle?] = []
    var dateFormats: [ParsedFormat?] = []
}

// MARK: - Segmented String Reader

struct BIFFSegmentedReader {
    let segments: [Data.SubSequence]
    let codePage: UInt16
    var segIndex: Int = 0
    var segOffset: Int = 0

    init(segments: [Data.SubSequence], codePage: UInt16 = 1200) {
        self.segments = segments
        self.codePage = codePage
    }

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
            throw .damaged("Unexpected end of segmented BIFF8 record")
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
        guard byteCount >= 0 else { throw .damaged("Negative skip count in BIFF8 stream") }
        var remaining = byteCount
        while remaining > 0 {
            guard advanceToNonEmptySegment() else {
                throw .damaged("Truncated rich/phonetic tail in BIFF8 SST")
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
        let extByteCount: Int
        if (flags & 0x04) != 0 {
            guard let exactExt = Int(exactly: try readRawUInt32LE()), exactExt >= 0 else {
                throw .damaged("BIFF8 extended string byte length overflows address space")
            }
            extByteCount = exactExt
        } else {
            extByteCount = 0
        }
        let output = try decodeSplitCharacters(charCount: charCount, isUTF16: &isUTF16)
        if runCount > 0 { try skipRawBytes(runCount * 4) }
        if extByteCount > 0 { try skipRawBytes(extByteCount) }
        return output
    }

    mutating func decodeSplitCharacters(
        charCount: Int,
        isUTF16: inout Bool
    ) throws(OfficeError) -> String {
        var utf16Units: [UInt16] = []
        var compressed = Data()
        var remainingChars = charCount
        func flushCompressed() {
            guard !compressed.isEmpty else { return }
            utf16Units.append(contentsOf: LegacyTextCodec.decode(compressed, codePage: codePage).utf16)
            compressed.removeAll(keepingCapacity: true)
        }

        while remainingChars > 0 {
            guard segIndex < segments.count else {
                throw .damaged("Truncated character payload in BIFF8 CONTINUE record")
            }
            if segOffset >= segments[segIndex].count {
                segIndex += 1
                segOffset = 0
                guard advanceToNonEmptySegment() else {
                    throw .damaged("Missing BIFF8 CONTINUE payload for split string")
                }
                isUTF16 = ((try readRawUInt8()) & 0x01) != 0
            }
            let seg = segments[segIndex]
            let availBytes = seg.count - segOffset
            if availBytes == 0 { continue }
            if isUTF16 {
                flushCompressed()
                let availChars = availBytes / 2
                if availChars > 0 {
                    let take = min(remainingChars, availChars)
                    let start = seg.startIndex + segOffset
                    var idx = start
                    for _ in 0 ..< take {
                        let low = UInt16(seg[idx])
                        let high = UInt16(seg[seg.index(after: idx)]) << 8
                        utf16Units.append(low | high)
                        idx = seg.index(idx, offsetBy: 2)
                    }
                    segOffset += take * 2
                    remainingChars -= take
                } else {
                    let lowByte = UInt16(try readRawUInt8())
                    segIndex += 1
                    segOffset = 0
                    guard advanceToNonEmptySegment() else {
                        throw .damaged("Missing BIFF8 CONTINUE payload for odd-boundary UTF-16 split")
                    }
                    let contFlags = try readRawUInt8()
                    isUTF16 = (contFlags & 0x01) != 0
                    let highByte = isUTF16 ? (UInt16(try readRawUInt8()) << 8) : 0
                    utf16Units.append(lowByte | highByte)
                    remainingChars -= 1
                }
            } else {
                let take = min(remainingChars, availBytes)
                let start = seg.startIndex + segOffset
                let slice = seg[start ..< (start + take)]
                segOffset += take
                remainingChars -= take
                if codePage != 1200 {
                    compressed.append(contentsOf: slice)
                } else if take == charCount {
                    // A complete ASCII string needs neither widening nor a continuation buffer.
                    return slice.withUnsafeBytes { bytes in
                        if bytes.allSatisfy({ $0 < 128 }) { return String(decoding: bytes, as: UTF8.self) }
                        return LegacyTextCodec.decodeLatin1(slice)
                    }
                } else {
                    utf16Units.append(contentsOf: slice.lazy.map(UInt16.init))
                }
            }
        }
        flushCompressed()
        return String(decoding: utf16Units, as: UTF16.self)
    }
}

// MARK: - BIFF8 Workbook and Worksheet Parsers

struct BIFF8WorkbookImporter {
    let cfb: CFBContainer
    let password: String?
    let limits: SecurityLimits
    var allowMacros: Bool = true

    func parse() throws(OfficeError) -> Workbook {
        guard let rawStream = LegacyCFBHelper.findStream(["Workbook", "Book"], in: cfb), rawStream.count >= 8 else {
            throw .damaged("Missing Workbook/Book stream in BIFF8 container")
        }
        let firstRec = try BinaryCursor.uint16LE(rawStream, at: 0)
        guard firstRec == 0x0809 || firstRec == 0x0409 || firstRec == 0x0209 else {
            throw .damaged("Invalid BIFF BOF signature in Workbook stream")
        }
        let stream = try BIFF8StreamDecryptor.decryptIfNeeded(stream: rawStream, password: password)

        let summaryAndCP = LegacyCFBHelper.readSummaryAndCodePage(from: cfb)
        var globals = BIFFGlobalsState()
        if let summaryCP = summaryAndCP.codePage {
            globals.codePage = summaryCP
        }
        try parseWorkbookGlobals(stream: stream, globals: &globals)
        globals.resolvedStyles = buildResolvedStyles(from: globals)
        globals.dateFormats = globals.resolvedStyles.map(BIFFSpec.calendarFormat)

        globals.formulas.sheets = globals.boundSheets.map(\.name)
        globals.formulas.resolveNames()
        let report = ConversionIssues()
        let sheetParser = BIFF8WorksheetParser(stream: stream, globals: globals, limits: limits)
        var worksheets: [Worksheet] = []
        for (index, bound) in globals.boundSheets.enumerated() where bound.sheetType == 0 || bound.sheetType == 2 {
            report.location = .sheet(worksheets.count, name: bound.name)
            var sheet: Worksheet
            if bound.sheetType == 2 {
                sheet = Worksheet(name: bound.name)
                sheet.visibility = bound.visibility
                report.dropped("Chart sheet definition")
            } else {
                sheet = try sheetParser.parse(bound: bound, report: report)
            }
            sheet.definedNames = globals.formulas.locals[index] ?? [:]
            worksheets.append(sheet)
        }
        let props = summaryAndCP.codePage != nil
            ? summaryAndCP.properties
            : LegacyCFBHelper.readSummaryProperties(from: cfb, fallbackCodePage: globals.codePage)
        var workbook = Workbook(
            sheets: worksheets,
            uses1904DateSystem: globals.uses1904DateSystem,
            definedNames: globals.formulas.globals,
            properties: props
        )
        workbook.importIssues = report.issues
        workbook.precisionAsShown = globals.precisionAsShown
        if let first = globals.boundSheets.first(where: { $0.sheetType == 0x00 }) {
            workbook.iteration = try Self.iteration(of: first, in: stream)
        }
        if let font = globals.fonts.first, let name = font.name, let size = font.sizePoints {
            workbook.setDefaultFont(name: name, size: size)
        }
        return workbook
    }

    /// Every sheet repeats the calculation settings of the workbook in front of its cells.
    private static func iteration(of sheet: BIFFBoundSheet, in stream: Data) throws(OfficeError) -> IterativeCalculationOptions? {
        var cursor = BinaryCursor(stream)
        cursor.offset = sheet.streamOffset
        var isOn = false
        var count = 100
        var delta = 0.001
        while cursor.hasBytes(4) {
            let type = try cursor.readUInt16LE()
            var record = BinaryCursor(try cursor.readSlice(Int(try cursor.readUInt16LE())))
            switch type {
            case 0x0011 where record.remaining >= 2: isOn = try record.readUInt16LE() != 0
            case 0x000C where record.remaining >= 2: count = Int(try record.readUInt16LE())
            case 0x0010 where record.remaining >= 8: delta = try record.readFloat64LE()
            case 0x000A, 0x0200: return isOn ? .init(maxIterations: count, maxChange: delta.isFinite ? delta : 0.001) : nil
            default: break
            }
        }
        return nil
    }

    private func parseWorkbookGlobals(stream: Data, globals: inout BIFFGlobalsState) throws(OfficeError) {
        var cursor = BinaryCursor(stream)
        let bofType = try cursor.readUInt16LE()
        let bofLen = Int(try cursor.readUInt16LE())
        guard bofType == 0x0809 || bofType == 0x0409 || bofType == 0x0209 else {
            throw .damaged("Workbook Globals does not begin with BOF")
        }
        var header = BinaryCursor(try cursor.readSlice(bofLen))
        let version = header.remaining >= 2 ? try header.readUInt16LE() : 0x0600
        globals.preBIFF8 = bofType != 0x0809 || version == 0x0500
        if globals.preBIFF8 && globals.codePage == 1200 { globals.codePage = 1252 }

        while cursor.hasBytes(4) {
            let recType = try cursor.readUInt16LE()
            let recLen = Int(try cursor.readUInt16LE())
            if recType == 0x002F { throw .passwordRequired }
            let payload = try cursor.readSlice(recLen)
            if recType == 0x000A { break }
            if recType == 0x00FC {
                let segments = try BIFFSpec.collectContinueSegments(first: payload, cursor: &cursor, limits: limits)
                globals.sharedStrings = try parseSST(segments: segments, codePage: globals.codePage)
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
        case 0x1AE, 0x17, 0x18, 0x23:
            if !globals.preBIFF8 { globals.formulas.record(Int(recType), payload: payload) }
        case 0x0042 where reader.remaining >= 2:
            globals.codePage = try reader.readUInt16LE()
        case 0x0022 where reader.remaining >= 2:
            globals.uses1904DateSystem = (try reader.readUInt16LE()) == 1
        case 0x000E where reader.remaining >= 2:
            globals.precisionAsShown = try reader.readUInt16LE() == 0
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
        case 0x041E where reader.remaining >= 3:
            let fmtIdx = try reader.readUInt16LE()
            let format: String?
            if globals.preBIFF8 {
                let length = Int(try reader.readUInt8())
                format = (try? reader.readSlice(length)).map { LegacyTextCodec.decode($0, codePage: globals.codePage) }
            } else {
                var text = BIFFSegmentedReader(segments: [payload.dropFirst(2)], codePage: globals.codePage)
                format = try? text.readXLUnicodeRichExtendedString()
            }
            // A malformed optional FORMAT must not discard the workbook or replace a built-in format.
            if let format, !format.isEmpty { globals.formats[fmtIdx] = format }
        case 0x00E0 where reader.remaining >= (globals.preBIFF8 ? 16 : 20):
            globals.xfRecords.append(try BIFFXFRecord(&reader, isBIFF8: !globals.preBIFF8))
        case 0x00D3:
            if !allowMacros {
                throw .macrosNotAllowed(
                    "Macro-enabled BIFF8 workbook blocked (set allowMacros: true to allow)"
                )
            }
        case 0x0085 where reader.remaining >= 7:
            guard let plyPos = Int(exactly: try reader.readUInt32LE()), plyPos >= 0 else {
                throw .damaged("BOUNDSHEET offset overflows address space")
            }
            let hsState = try reader.readUInt8()
            let sheetType = try reader.readUInt8()
            if !allowMacros && sheetType == 0x01 {
                throw .macrosNotAllowed(
                    "Excel 4.0 macro BIFF8 workbook blocked (set allowMacros: true to allow)"
                )
            }
            let name = try readShortUnicodeString(from: &reader, codePage: globals.codePage)
            globals.boundSheets.append(BIFFBoundSheet(
                streamOffset: plyPos,
                hiddenState: hsState,
                sheetType: sheetType,
                name: name.isEmpty ? "Sheet" : name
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
        try reader.skip(2)
        let underline = try reader.readUInt8()
        try reader.skip(3)
        let name = try readShortUnicodeString(from: &reader, codePage: globals.codePage)
        if globals.fonts.count == 4 {
            globals.fonts.append(BIFFFontRecord(colorIndex: 0x7FFF, isBold: false, isItalic: false))
        }
        globals.fonts.append(BIFFFontRecord(
            name: name.isEmpty ? nil : name,
            sizePoints: heightTwips > 0 ? Double(heightTwips) / 20.0 : nil,
            colorIndex: colorIdx,
            isBold: weight >= 700,
            isItalic: (grbit & 0x0002) != 0,
            isUnderlined: underline != 0,
            isStrikethrough: (grbit & 0x0008) != 0
        ))
    }

    private func parseSST(segments: [Data.SubSequence], codePage: UInt16) throws(OfficeError) -> [String] {
        var segReader = BIFFSegmentedReader(segments: segments, codePage: codePage)
        _ = try segReader.readRawUInt32LE()
        guard let uniqueCount = Int(exactly: try segReader.readRawUInt32LE()), uniqueCount >= 0 else {
            throw .damaged("Invalid SST entry count in BIFF8 workbook")
        }
        guard uniqueCount <= 65_536 || uniqueCount / 4 <= limits.maxXMLNodeCount else {
            throw .limitExceeded("BIFF8 SST entry count exceeds configured security limit")
        }
        let totalBytes = segments.reduce(0) { $0 + $1.count }
        var strings: [String] = []
        strings.reserveCapacity(min(uniqueCount, max(16, totalBytes / 3)))
        for _ in 0 ..< uniqueCount {
            strings.append(try segReader.readXLUnicodeRichExtendedString())
        }
        return strings
    }

    private func readShortUnicodeString(from reader: inout BinaryCursor, codePage: UInt16) throws(OfficeError) -> String {
        let charCount = Int(try reader.readUInt8())
        if charCount == 0 {
            if reader.hasBytes(1) { _ = try reader.readUInt8() }
            return ""
        }
        if codePage != 1200 && reader.remaining == charCount {
            return LegacyTextCodec.decode(try reader.readSlice(charCount), codePage: codePage)
        }
        let flags = try reader.readUInt8()
        let runCount = (flags & 0x08) != 0 ? Int(try reader.readUInt16LE()) : 0
        let extSize: Int
        if (flags & 0x04) != 0 {
            guard let exactExt = Int(exactly: try reader.readUInt32LE()), exactExt >= 0 else {
                throw .damaged("BIFF8 short string extension length overflows address space")
            }
            extSize = exactExt
        } else {
            extSize = 0
        }
        let result: String
        if (flags & 0x01) != 0 {
            result = LegacyTextCodec.decodeUTF16LE(try reader.readSlice(charCount * 2))
        } else {
            let slice = try reader.readSlice(charCount)
            result = codePage == 1200
                ? LegacyTextCodec.decodeLatin1(slice)
                : LegacyTextCodec.decode(slice, codePage: codePage)
        }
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
            let style = CellStyle(
                fontName: font?.name,
                fontSize: font?.sizePoints,
                fontColor: fontColor.map(OfficeColor.hex),
                backgroundColor: bgColor.map(OfficeColor.hex),
                isBold: font?.isBold ?? false,
                isItalic: font?.isItalic ?? false,
                isUnderlined: font?.isUnderlined ?? false,
                isStrikethrough: font?.isStrikethrough ?? false,
                wrapsText: xfRec.alignment & 0x08 != 0,
                shrinksToFit: xfRec.indent & 0x10 != 0,
                alignment: LegacyCellLook.alignment(Int(xfRec.alignment)),
                verticalAlignment: LegacyCellLook.verticalAlignment(Int(xfRec.alignment >> 4)),
                indent: xfRec.indent & 0x0F == 0 ? nil : Int(xfRec.indent & 0x0F),
                textRotation: LegacyCellLook.rotation(xfRec.rotation),
                borders: xfRec.borders(palette: globals.palette),
                protection: LegacyCellLook.protection(isLocked: xfRec.protection & 1 != 0, isHidden: xfRec.protection & 2 != 0),
                numberFormat: numFmt
            )
            return style == CellStyle() ? nil : style
        }
    }
}

struct BIFF8WorksheetParser {
    let stream: Data
    let globals: BIFFGlobalsState
    let limits: SecurityLimits

    private struct SheetState {
        let report: ConversionIssues
        var sheet: Worksheet
        var formulas: BIFFFormulaSheet
        var pendingFormulaStringCell: BIFFCellCoord?
        var hyperlinkPatches: [BIFFHyperlinkPatch] = []
        /// The sheet is made to fit pages instead of printed at its scale.
        var fitsToPage = false

        func reportMissingString() {
            report.warn("XLS_FORMULA_STRING", "A formula STRING record was missing. Its cached value was omitted.")
        }
    }

    func parse(bound: BIFFBoundSheet, report: ConversionIssues = ConversionIssues()) throws(OfficeError) -> Worksheet {
        guard BinaryCursor.canRead(stream, at: bound.streamOffset, length: 4) else {
            throw .damaged("BOUNDSHEET offset points outside Workbook stream")
        }
        var cursor = BinaryCursor(stream)
        cursor.offset = bound.streamOffset
        let bofType = try cursor.readUInt16LE()
        let bofLen = Int(try cursor.readUInt16LE())
        guard bofType == 0x0809 || bofType == 0x0409 || bofType == 0x0209 else {
            throw .damaged("Worksheet substream missing BOF header")
        }
        try cursor.skip(bofLen)

        var state = SheetState(
            report: report,
            sheet: Worksheet(name: bound.name),
            formulas: BIFFFormulaSheet(book: globals.formulas, byteLimit: limits.maxEntryUncompressedSize)
        )
        var comments = BIFFCellComments()
        var nestedBOF = 0

        while cursor.hasBytes(4) {
            let recType = try cursor.readUInt16LE()
            let recLen = Int(try cursor.readUInt16LE())
            if recType == 0x002F { throw .passwordRequired }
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
            switch recType {
            case 0x005D, 0x01B6, 0x001C:
                if globals.preBIFF8 {
                    if recType == 0x001C { report.dropped("Cell notes") }
                } else {
                    try comments.read(recType, payload, cursor: &cursor, limits: limits, report: report)
                }
            case 0x00B0: report.dropped("Pivot tables")
            case 0x01B0, 0x0879: report.dropped("Conditional formatting")
            case 0x01BE: report.dropped("Data validation")
            case 0x007F: report.dropped("Pictures")
            default: break
            }
            if recType == 0x0207, let pending = state.pendingFormulaStringCell {
                let segments = try BIFFSpec.collectContinueSegments(first: payload, cursor: &cursor, limits: limits)
                var segReader = BIFFSegmentedReader(segments: segments, codePage: globals.codePage)
                do {
                    state.sheet[pending.row, pending.col]?.value = .text(try segReader.readXLUnicodeRichExtendedString())
                } catch OfficeError.damaged {
                    report.warn("XLS_FORMULA_STRING", "A formula STRING record was damaged. Its cached value was omitted.")
                }
                state.pendingFormulaStringCell = nil
                continue
            }
            try applyRecord(recType: recType, payload: payload, state: &state)
        }
        if state.pendingFormulaStringCell != nil { state.reportMissingString() }
        comments.apply(to: &state.sheet, report: report)
        try BIFFSpec.applyHyperlinks(state.hyperlinkPatches, to: &state.sheet, report: report)
        if !state.fitsToPage {
            state.sheet.pageSetup?.fitToWidth = nil
            state.sheet.pageSetup?.fitToHeight = nil
        }
        state.sheet.visibility = bound.visibility
        return state.sheet
    }

    private func applyRecord(recType: UInt16, payload: Data.SubSequence, state: inout SheetState) throws(OfficeError) {
        var reader = BinaryCursor(payload)
        switch recType {
        case 0x04BC, 0x0221:
            state.formulas.group(payload, array: recType == 0x0221, sheet: &state.sheet)
        case 0x0208 where reader.remaining >= 14:
            let rowIdx = try BIFFSpec.validatedRow(Int(try reader.readUInt16LE()), label: "BIFF8 ROW")
            try reader.skip(4)
            let miyRw = try reader.readUInt16LE()
            try reader.skip(4)
            let grbit = try reader.readUInt16LE()
            if (grbit & 0x0020) != 0 {
                state.sheet.hiddenRows.insert(rowIdx)
                state.sheet.rowHeights[rowIdx] = 0
            } else if (miyRw & 0x8000) == 0, (miyRw & 0x7FFF) > 0 {
                state.sheet.rowHeights[rowIdx] = min(409.5, Double(miyRw & 0x7FFF) / 20.0)
            }
        case 0x007D where reader.remaining >= 10:
            let firstCol = Int(try reader.readUInt16LE())
            let rawLastCol = Int(try reader.readUInt16LE())
            guard firstCol < CellAddress.maxColumn, rawLastCol <= CellAddress.maxColumn else {
                throw .damaged("Out-of-bounds BIFF8 COLINFO column index")
            }
            let lastCol = min(rawLastCol, 255)
            let coldx = try reader.readUInt16LE()
            _ = try reader.readUInt16LE()
            let grbit = try reader.readUInt16LE()
            guard firstCol <= lastCol else { return }
            let isColHidden = (grbit & 0x0001) != 0
            let width = isColHidden ? 0.0 : min(255, Double(coldx) / 256.0)
            for col0 in firstCol ... lastCol {
                if isColHidden { state.sheet.hiddenColumns.insert(col0 + 1) }
                state.sheet.columnWidths[col0 + 1] = width
            }
        case 0x00E5 where reader.remaining >= 2:
            let mergeCount = min(Int(try reader.readUInt16LE()), reader.remaining / 8)
            for _ in 0 ..< mergeCount {
                let rFirst = try BIFFSpec.validatedRow(Int(try reader.readUInt16LE()), label: "BIFF8 MERGE")
                let rLast = try BIFFSpec.validatedRow(Int(try reader.readUInt16LE()), label: "BIFF8 MERGE")
                let cFirst = try BIFFSpec.validatedColumn(Int(try reader.readUInt16LE()), label: "BIFF8 MERGE")
                let cLast = try BIFFSpec.validatedColumn(Int(try reader.readUInt16LE()), label: "BIFF8 MERGE")
                guard rFirst <= rLast, cFirst <= cLast else {
                    throw .damaged("Reversed BIFF8 MERGECELLS coordinates")
                }
                if let range = try? CellRange(
                    start: CellAddress(row: rFirst, column: cFirst),
                    end: CellAddress(row: rLast, column: cLast)
                ) {
                    state.sheet.mergedRanges.append(range)
                }
            }
        case 0x0081 where reader.remaining >= 2:
            state.fitsToPage = try reader.readUInt16LE() & 0x0100 != 0
        case 0x00A1 where reader.remaining >= 12:
            state.sheet.pageSetup = try Self.pageSetup(&reader)
        case 0x01B8:
            if let patch = try parseBIFFHyperlink(payload: payload) { state.hyperlinkPatches.append(patch) }
        default:
            try applyCellRecord(recType: recType, payload: payload, state: &state)
        }
    }

    /// The SETUP record. Margins stay the usual ones.
    private static func pageSetup(_ reader: inout BinaryCursor) throws(OfficeError) -> WorksheetPageSetup {
        let (paper, scale) = (Int(try reader.readUInt16LE()), Int(try reader.readUInt16LE()))
        try reader.skip(2)
        let (fitWidth, fitHeight) = (Int(try reader.readUInt16LE()), Int(try reader.readUInt16LE()))
        let flags = try reader.readUInt16LE()
        var setup = WorksheetPageSetup(fitToWidth: min(32_767, fitWidth), fitToHeight: min(32_767, fitHeight))
        // Without a printer, the rest of the record means nothing.
        guard flags & 0x04 == 0 else { return setup }
        if flags & 0x40 == 0 { setup.orientation = flags & 0x02 == 0 ? .landscape : .portrait }
        if (1...118).contains(paper) { setup.paperSize = paper }
        if (10...400).contains(scale) { setup.scale = scale }
        return setup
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
            let row = try BIFFSpec.validatedRow(Int(try reader.readUInt16LE()), label: "BIFF8 MULBLANK")
            let colFirst = Int(try reader.readUInt16LE())
            for idx in 0 ..< ((reader.remaining - 2) / 2) {
                let col = try BIFFSpec.validatedColumn(colFirst + idx, label: "BIFF8 MULBLANK")
                let xfIdx = Int(try reader.readUInt16LE())
                if xfIdx < styles.count, styles[xfIdx] != nil {
                    setCell(
                        on: &state.sheet,
                        coord: BIFFCellCoord(row: row, col: col, xfIndex: xfIdx),
                        value: .blank
                    )
                }
            }
        case 0x0203 where reader.remaining >= 14:
            let coord = try readCellCoord(&reader)
            setCell(on: &state.sheet, coord: coord, value: BIFFSpec.cellValue(forNumber: try reader.readFloat64LE()))
        case 0x027E where reader.remaining >= 10:
            let coord = try readCellCoord(&reader)
            setCell(
                on: &state.sheet,
                coord: coord,
                value: BIFFSpec.cellValue(forNumber: BIFFSpec.decodeRK(try reader.readUInt32LE()))
            )
        case 0x00BD where reader.remaining >= 10:
            let row = try BIFFSpec.validatedRow(Int(try reader.readUInt16LE()), label: "BIFF8 MULRK")
            let colFirst = Int(try reader.readUInt16LE())
            for idx in 0 ..< ((reader.remaining - 2) / 6) {
                let col = try BIFFSpec.validatedColumn(colFirst + idx, label: "BIFF8 MULRK")
                let xfIdx = Int(try reader.readUInt16LE())
                let rkVal = BIFFSpec.decodeRK(try reader.readUInt32LE())
                let coord = BIFFCellCoord(row: row, col: col, xfIndex: xfIdx)
                setCell(on: &state.sheet, coord: coord, value: BIFFSpec.cellValue(forNumber: rkVal))
            }
        case 0x00FD where reader.remaining >= 10:
            let coord = try readCellCoord(&reader)
            let sstIdx = Int(exactly: try reader.readUInt32LE()) ?? -1
            guard globals.sharedStrings.indices.contains(sstIdx) else {
                state.report.warn("XLS_LABELSST", "A LABELSST index was outside the shared string table. Its value was omitted.")
                setCell(on: &state.sheet, coord: coord, value: .blank)
                return
            }
            setCell(on: &state.sheet, coord: coord, value: .text(globals.sharedStrings[sstIdx]))
        case 0x0204 where reader.remaining >= 8, 0x00D6 where reader.remaining >= 8:
            let coord = try readCellCoord(&reader)
            setCell(on: &state.sheet, coord: coord, value: .text(try readLabelPayload(payload: payload)))
        case 0x0205 where reader.remaining >= 8:
            let coord = try readCellCoord(&reader)
            let rawVal = try reader.readUInt8()
            let isErr = (try reader.readUInt8()) != 0
            let val: CellValue = isErr ? .error(BIFFSpec.excelError(for: rawVal)) : .boolean(rawVal != 0)
            setCell(on: &state.sheet, coord: coord, value: val)
        case 0x0006 where reader.remaining >= 14:
            let coord = try readCellCoord(&reader)
            try decodeFormulaResult(from: &reader, coord: coord, state: &state)
            if globals.preBIFF8 {
                state.sheet[coord.row, coord.col]?.lostLegacyFormula = true
            } else {
                state.formulas.cell(&reader, row: coord.row, col: coord.col, sheet: &state.sheet)
            }
        default:
            break
        }
    }

    private func readCellCoord(_ reader: inout BinaryCursor) throws(OfficeError) -> BIFFCellCoord {
        BIFFCellCoord(
            row: try BIFFSpec.validatedRow(Int(try reader.readUInt16LE()), label: "BIFF8 cell"),
            col: try BIFFSpec.validatedColumn(Int(try reader.readUInt16LE()), label: "BIFF8 cell"),
            xfIndex: Int(try reader.readUInt16LE())
        )
    }

    private func readLabelPayload(payload: Data.SubSequence) throws(OfficeError) -> String {
        let sub = payload[(payload.startIndex + 6)...]
        if sub.count == 2 { return "" }
        if globals.codePage != 1200, sub.count >= 3 {
            let byteLen = Int(UInt16(sub[sub.startIndex]) | (UInt16(sub[sub.index(after: sub.startIndex)]) << 8))
            if byteLen == sub.count - 2 {
                return LegacyTextCodec.decode(sub[(sub.startIndex + 2)...], codePage: globals.codePage)
            }
        }
        var segReader = BIFFSegmentedReader(segments: [sub], codePage: globals.codePage)
        if let str = try? segReader.readXLUnicodeRichExtendedString() { return str }
        var fallback = BinaryCursor(sub)
        let len = min(Int(try fallback.readUInt16LE()), fallback.remaining)
        let effectiveCP = globals.codePage == 1200 ? 1252 : globals.codePage
        return LegacyTextCodec.decode(try fallback.readSlice(len), codePage: effectiveCP)
    }

    private func decodeFormulaResult(
        from reader: inout BinaryCursor,
        coord: BIFFCellCoord,
        state: inout SheetState
    ) throws(OfficeError) {
        if state.pendingFormulaStringCell != nil { state.reportMissingString() }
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
            setCell(on: &state.sheet, coord: coord, value: .blank)
        case 0x01:
            setCell(on: &state.sheet, coord: coord, value: .boolean(code != 0))
        case 0x02:
            setCell(on: &state.sheet, coord: coord, value: .error(BIFFSpec.excelError(for: code)))
        case 0x03:
            setCell(on: &state.sheet, coord: coord, value: .text(""))
        default:
            setCell(on: &state.sheet, coord: coord, value: .blank)
        }
    }

    private func setCell(on sheet: inout Worksheet, coord: BIFFCellCoord, value: CellValue) {
        guard (1 ... CellAddress.maxRow).contains(coord.row),
              (1 ... CellAddress.maxColumn).contains(coord.col) else { return }
        let styles = globals.resolvedStyles
        if coord.xfIndex >= 0, coord.xfIndex < styles.count, let resolved = styles[coord.xfIndex] {
            var cell = Cell(value, style: resolved)
            if case .number(let serial) = value, globals.dateFormats[coord.xfIndex]?.isCalendarDate(serial) == true,
               let date = SpreadsheetFormat.date(serial, epoch1904: globals.uses1904DateSystem) {
                cell.value = .date(date)
            }
            sheet[coord.row, coord.col] = cell
        } else {
            sheet[coord.row, coord.col] = Cell(value)
        }
    }

    private func parseBIFFHyperlink(payload: Data.SubSequence) throws(OfficeError) -> BIFFHyperlinkPatch? {
        var reader = BinaryCursor(payload)
        guard reader.remaining >= 32 else { return nil }
        let startRow = try BIFFSpec.validatedRow(Int(try reader.readUInt16LE()), label: "BIFF8 HLINK")
        let endRow = try BIFFSpec.validatedRow(Int(try reader.readUInt16LE()), label: "BIFF8 HLINK")
        let startCol = try BIFFSpec.validatedColumn(Int(try reader.readUInt16LE()), label: "BIFF8 HLINK")
        let endCol = try BIFFSpec.validatedColumn(Int(try reader.readUInt16LE()), label: "BIFF8 HLINK")
        guard startRow <= endRow, startCol <= endCol else {
            throw .damaged("Reversed BIFF8 HLINK coordinates")
        }
        try reader.skip(20)
        let flags = try reader.readUInt32LE()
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
            startRow: startRow,
            endRow: endRow,
            startCol: startCol,
            endCol: endCol,
            target: resolved
        )
    }

    private func readNullUTF16(_ reader: inout BinaryCursor) -> String? {
        guard let count32 = try? reader.readUInt32LE(),
              let charCount = Int(exactly: count32),
              charCount >= 0, charCount <= reader.remaining / 2,
              let slice = try? reader.readSlice(charCount * 2) else {
            return nil
        }
        return LegacyTextCodec.trimNullTerminator(LegacyTextCodec.decodeUTF16LE(slice))
    }

    private func parseOLEMoniker(clsid: Data.SubSequence?, reader: inout BinaryCursor) -> String? {
        guard let clsidBytes = clsid, clsidBytes.count == 16 else { return nil }
        let head = clsidBytes[clsidBytes.startIndex]
        if head == 0xE0, let len32 = try? reader.readUInt32LE() {
            guard let byteLen = Int(exactly: len32),
                  byteLen >= 0, byteLen <= reader.remaining,
                  let slice = try? reader.readSlice(byteLen) else { return nil }
            return LegacyTextCodec.trimNullTerminator(LegacyTextCodec.decodeUTF16LE(slice))
        }
        if head == 0x03 {
            try? reader.skip(2)
            guard let len32 = try? reader.readUInt32LE(),
                  let ansiLen = Int(exactly: len32),
                  ansiLen >= 0, ansiLen <= reader.remaining,
                  let slice = try? reader.readSlice(ansiLen) else { return nil }
            let cp = globals.codePage == 1200 ? 1252 : globals.codePage
            return LegacyTextCodec.trimNullTerminator(LegacyTextCodec.decode(slice, codePage: cp))
        }
        return nil
    }
}
