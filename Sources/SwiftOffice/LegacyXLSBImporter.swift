import Foundation
import SwiftOfficeCore
import SwiftXLSX

// MARK: - 2. [MS-XLSB] Binary Workbook Importer

struct XLSBRecord: Sendable {
    var recordID: Int
    var payload: Data.SubSequence
}

struct XLSBStreamReader {
    var cursor: BinaryCursor

    init(_ data: Data) { self.cursor = BinaryCursor(data) }

    mutating func nextRecord() throws(OfficeError) -> XLSBRecord? {
        guard cursor.remaining > 0 else { return nil }
        let recID = try readRecordID()
        let recLen = try readVarint(label: "record length")
        return XLSBRecord(recordID: recID, payload: try cursor.readSlice(recLen))
    }

    private mutating func readRecordID() throws(OfficeError) -> Int {
        let low = try cursor.readUInt8()
        if (low & 0x80) == 0 { return Int(low) }
        let high = try cursor.readUInt8()
        guard (high & 0x80) == 0 else {
            throw .invalidArchive("Malformed [MS-XLSB] record ID exceeds 2-byte varint limit")
        }
        return Int(low & 0x7F) | (Int(high & 0x7F) << 7)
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
        let rawCount = try cursor.readUInt32LE()
        guard UInt64(rawCount) <= UInt64(cursor.remaining / 2),
              let charCount = Int(exactly: rawCount) else {
            throw .invalidArchive("XLWideString length exceeds [MS-XLSB] record bounds")
        }
        return LegacyTextCodec.decodeUTF16LE(try cursor.readSlice(charCount * 2))
    }

    static func readNullableWideString(_ cursor: inout BinaryCursor) throws(OfficeError) -> String? {
        let rawCount = try cursor.readUInt32LE()
        if rawCount == 0xFFFF_FFFF { return nil }
        guard UInt64(rawCount) <= UInt64(cursor.remaining / 2),
              let charCount = Int(exactly: rawCount) else {
            throw .invalidArchive("XLNullableWideString length exceeds [MS-XLSB] record bounds")
        }
        return LegacyTextCodec.decodeUTF16LE(try cursor.readSlice(charCount * 2))
    }
}

struct XLSBWorkbookImporter {
    let package: OPCPackage
    let limits: SecurityLimits
    var allowMacros: Bool = true

    private struct BundleSheetEntry: Sendable {
        var name: String
        var relID: String
        var hiddenState: UInt32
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
        if !allowMacros && package.containsMacroPayloadPartsOrRelationships() {
            throw .securityLimitExceeded(
                "Macro-enabled [MS-XLSB] workbook blocked (set allowMacroAndTemplateVariants: true to allow)"
            )
        }
        guard let wbData = try package.partData("/xl/workbook.bin", limits: limits) else {
            throw .invalidArchive("Missing /xl/workbook.bin in [MS-XLSB] package")
        }
        let relsMap = try parseRelationships(at: "/xl/_rels/workbook.bin.rels", baseDir: "/xl")
        let wbHeader = try parseWorkbookBin(wbData)
        let sharedStrings = try parseSharedStrings()
        let styles = try parseStyles()

        var sheets: [Worksheet] = []
        for entry in wbHeader.sheets {
            guard let targetPath = resolveSheetPath(relID: entry.relID, relsMap: relsMap, index: sheets.count + 1) else {
                continue
            }
            if !allowMacros && targetPath.lowercased().contains("/macrosheets/") {
                throw .securityLimitExceeded(
                    "Macro-sheet [MS-XLSB] workbook blocked (set allowMacroAndTemplateVariants: true to allow)"
                )
            }
            guard !targetPath.lowercased().contains("/chartsheets/"),
                  let sheetData = try package.partData(targetPath, limits: limits) else {
                continue
            }
            let sheetRels = try parseRelationships(at: worksheetRelsPath(for: targetPath), baseDir: "/xl/worksheets")
            let ctx = SheetContext(sharedStrings: sharedStrings, styles: styles, sheetRels: sheetRels)
            var parsed = try parseWorksheetBin(data: sheetData, name: entry.name, context: ctx)
            switch entry.hiddenState {
            case 1: parsed.visibility = .hidden
            case 2: parsed.visibility = .veryHidden
            default: parsed.visibility = .visible
            }
            sheets.append(parsed)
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
                let hsState = try reader.readUInt32LE()
                _ = try reader.readUInt32LE()
                let relID = try XLSBStreamReader.readNullableWideString(&reader) ?? ""
                let sheetName = try XLSBStreamReader.readWideString(&reader)
                entries.append(BundleSheetEntry(name: sheetName, relID: relID, hiddenState: hsState))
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
        try BIFFSpec.applyHyperlinks(hyperlinks, to: &sheet)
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
            currentRow = try BIFFSpec.validatedRow(Int(try reader.readInt32LE()), label: "XLSB BrtRowHdr")
            _ = try reader.readUInt32LE()
            let heightTwips = try reader.readUInt16LE()
            if reader.remaining >= 2 {
                _ = try reader.readUInt8()
                let flags1 = try reader.readUInt8()
                if (flags1 & 0x10) != 0 {
                    sheet.hiddenRows.insert(currentRow)
                    sheet.rowHeights[currentRow] = 0
                } else if (flags1 & 0x20) != 0, heightTwips > 0 {
                    sheet.rowHeights[currentRow] = Double(heightTwips) / 20.0
                }
            }
        case 0x003C where rec.payload.count >= 18:
            try applyXLSBColInfo(rec.payload, to: &sheet)
        case 0x0001 ... 0x000B, 0x003E:
            guard (1 ... CellAddress.maxRow).contains(currentRow) else {
                throw .invalidArchive("XLSB cell record encountered outside valid row")
            }
            try decodeCell(rec: rec, row: currentRow, context: context, into: &sheet)
        case 0x00B0 where rec.payload.count >= 16:
            var reader = BinaryCursor(rec.payload)
            let rFirst = try BIFFSpec.validatedRow(Int(try reader.readInt32LE()), label: "XLSB merge")
            let rLast = try BIFFSpec.validatedRow(Int(try reader.readInt32LE()), label: "XLSB merge")
            let cFirst = try BIFFSpec.validatedColumn(Int(try reader.readInt32LE()), label: "XLSB merge")
            let cLast = try BIFFSpec.validatedColumn(Int(try reader.readInt32LE()), label: "XLSB merge")
            guard rFirst <= rLast, cFirst <= cLast else {
                throw .invalidArchive("Reversed XLSB BrtMergeCell coordinates")
            }
            if let range = try? CellRange(
                start: CellAddress(row: rFirst, column: cFirst),
                end: CellAddress(row: rLast, column: cLast)
            ) {
                sheet.mergedRanges.append(range)
            }
        case 0x01EE where rec.payload.count >= 20:
            if let patch = try parseHyperlink(rec.payload, relsMap: context.sheetRels) { links.append(patch) }
        default:
            break
        }
    }

    private func applyXLSBColInfo(_ payload: Data.SubSequence, to sheet: inout Worksheet) throws(OfficeError) {
        var reader = BinaryCursor(payload)
        let cFirst = try BIFFSpec.validatedColumn(Int(try reader.readInt32LE()), label: "XLSB col")
        let cLast = try BIFFSpec.validatedColumn(Int(try reader.readInt32LE()), label: "XLSB col")
        let coldx = try reader.readUInt32LE()
        _ = try reader.readUInt32LE()
        let flags = try reader.readUInt16LE()
        guard cFirst <= cLast else {
            throw .invalidArchive("Reversed XLSB BrtColInfo column range")
        }
        guard cLast - cFirst <= 1024 else { return }
        let isHidden = (flags & 0x0001) != 0
        let width = isHidden ? 0.0 : Double(coldx) / 256.0
        for col in cFirst ... cLast {
            if isHidden { sheet.hiddenColumns.insert(col) }
            sheet.columnWidths[col] = width
        }
    }

    private func decodeCell(
        rec: XLSBRecord,
        row: Int,
        context: SheetContext,
        into sheet: inout Worksheet
    ) throws(OfficeError) {
        guard rec.payload.count >= 8 else { return }
        var reader = BinaryCursor(rec.payload)
        let col = try BIFFSpec.validatedColumn(Int(try reader.readInt32LE()), label: "XLSB cell")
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
            let idx = Int(exactly: try reader.readUInt32LE()) ?? -1
            value = .text((idx >= 0 && idx < context.sharedStrings.count) ? context.sharedStrings[idx] : "")
        case 0x003E where reader.remaining >= 5:
            _ = try reader.readUInt8()
            value = .text(try XLSBStreamReader.readWideString(&reader))
        default:
            return
        }
        if let resolved = style {
            sheet[row, col] = Cell(value, style: resolved, formula: nil, hyperlink: nil)
        } else {
            sheet[row, col] = Cell(value)
        }
    }

    private func parseHyperlink(
        _ payload: Data.SubSequence,
        relsMap: [String: String]
    ) throws(OfficeError) -> BIFFHyperlinkPatch? {
        var reader = BinaryCursor(payload)
        let startRow = try BIFFSpec.validatedRow(Int(try reader.readInt32LE()), label: "XLSB BrtHLink")
        let endRow = try BIFFSpec.validatedRow(Int(try reader.readInt32LE()), label: "XLSB BrtHLink")
        let startCol = try BIFFSpec.validatedColumn(Int(try reader.readInt32LE()), label: "XLSB BrtHLink")
        let endCol = try BIFFSpec.validatedColumn(Int(try reader.readInt32LE()), label: "XLSB BrtHLink")
        guard startRow <= endRow, startCol <= endCol else {
            throw .invalidArchive("Reversed XLSB BrtHLink coordinates")
        }
        guard let relID = try? XLSBStreamReader.readWideString(&reader),
              let location = try? XLSBStreamReader.readWideString(&reader) else {
            return nil
        }
        var target = relsMap[relID] ?? ""
        if !location.isEmpty { target = target.isEmpty ? "#\(location)" : "\(target)#\(location)" }
        guard !target.isEmpty else { return nil }
        return BIFFHyperlinkPatch(
            startRow: startRow,
            endRow: endRow,
            startCol: startCol,
            endCol: endCol,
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
