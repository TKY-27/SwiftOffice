import Foundation
import SwiftOfficeCore
import SwiftXLSX

// MARK: - [MS-XLSB] Binary Workbook Importer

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
            throw .damaged("Malformed [MS-XLSB] record ID exceeds 2-byte varint limit")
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
            if idx == 3 { throw .damaged("Malformed [MS-XLSB] varint \(label)") }
            shift += 7
        }
        return acc
    }

    static func readWideString(_ cursor: inout BinaryCursor) throws(OfficeError) -> String {
        let rawCount = try cursor.readUInt32LE()
        guard UInt64(rawCount) <= UInt64(cursor.remaining / 2),
              let charCount = Int(exactly: rawCount) else {
            throw .damaged("XLWideString length exceeds [MS-XLSB] record bounds")
        }
        return LegacyTextCodec.decodeUTF16LE(try cursor.readSlice(charCount * 2))
    }

    static func readNullableWideString(_ cursor: inout BinaryCursor) throws(OfficeError) -> String? {
        let rawCount = try cursor.readUInt32LE()
        if rawCount == 0xFFFF_FFFF { return nil }
        guard UInt64(rawCount) <= UInt64(cursor.remaining / 2),
              let charCount = Int(exactly: rawCount) else {
            throw .damaged("XLNullableWideString length exceeds [MS-XLSB] record bounds")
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
        var isUnderlined: Bool
        var isStrikethrough: Bool
    }

    private struct SheetContext {
        var formulas: BIFFFormulaSheet
        var sharedStrings: [String]
        var styles: [CellStyle?]
        var dateFormats: [ParsedFormat?]
        var columnBudget = CellAddress.maxColumn * 4
        var uses1904DateSystem: Bool
        var sheetRels: [String: String]
    }

    func parse() throws(OfficeError) -> Workbook {
        if !allowMacros && package.containsMacroPayloadPartsOrRelationships() {
            throw .macrosNotAllowed(
                "Macro-enabled [MS-XLSB] workbook blocked (set allowMacros: true to allow)"
            )
        }
        guard let wbData = try package.partData("/xl/workbook.bin", limits: limits) else {
            throw .damaged("Missing /xl/workbook.bin in [MS-XLSB] package")
        }
        let relsMap = internalRelationshipTargets(for: "/xl/workbook.bin")
        let wbHeader = try parseWorkbookBin(wbData)
        let sharedStrings = try parseSharedStrings()
        let report = ConversionIssues()
        let styles = try parseStyles(report: report)
        let dateFormats = styles.map(BIFFSpec.calendarFormat)
        let chartIDs = Set(package.relationships(for: "/xl/workbook.bin").filter { $0.type.hasSuffix("/chartsheet") }.map(\.id))

        var sheets: [Worksheet] = []
        for (position, entry) in wbHeader.sheets.enumerated() {
            report.location = .sheet(sheets.count, name: entry.name)
            guard let targetPath = resolveSheetPath(relID: entry.relID, relsMap: relsMap, position: position) else {
                report.dropped("Worksheet")
                continue
            }
            if !allowMacros && targetPath.lowercased().contains("/macrosheets/") {
                throw .macrosNotAllowed(
                    "Macro-sheet [MS-XLSB] workbook blocked (set allowMacros: true to allow)"
                )
            }
            var parsed: Worksheet
            if chartIDs.contains(entry.relID) || targetPath.lowercased().contains("/chartsheets/") {
                parsed = Worksheet(name: entry.name)
                report.dropped("Chart sheet definition")
            } else if let sheetData = try package.partData(targetPath, limits: limits) {
                var ctx = SheetContext(
                    formulas: BIFFFormulaSheet(book: wbHeader.formulas, byteLimit: limits.maxEntryUncompressedSize),
                    sharedStrings: sharedStrings,
                    styles: styles,
                    dateFormats: dateFormats,
                    uses1904DateSystem: wbHeader.uses1904DateSystem,
                    sheetRels: relationshipTargets(for: targetPath)
                )
                parsed = try parseWorksheetBin(data: sheetData, name: entry.name, context: &ctx, report: report)
                try readObjects(targetPath, into: &parsed, report: report)
            } else {
                report.dropped("Worksheet")
                continue
            }
            parsed.definedNames = wbHeader.formulas.locals[position] ?? [:]
            switch entry.hiddenState {
            case 1: parsed.visibility = .hidden
            case 2: parsed.visibility = .veryHidden
            default: parsed.visibility = .visible
            }
            sheets.append(parsed)
        }
        var workbook = Workbook(
            sheets: sheets,
            uses1904DateSystem: wbHeader.uses1904DateSystem,
            definedNames: wbHeader.formulas.globals,
            properties: try parseCoreProperties()
        )
        workbook.importIssues = report.issues
        workbook.iteration = wbHeader.iteration
        workbook.precisionAsShown = wbHeader.precisionAsShown
        if let normal = styles.first ?? nil, let name = normal.fontName, let size = normal.fontSize {
            workbook.setDefaultFont(name: name, size: size)
        }
        return workbook
    }

    private struct WorkbookHeader {
        var uses1904DateSystem = false
        var precisionAsShown = false
        var iteration: IterativeCalculationOptions?
        var sheets: [BundleSheetEntry] = []
        var formulas = BIFFFormulaBook(wide: true)
    }

    private func parseWorkbookBin(_ data: Data) throws(OfficeError) -> WorkbookHeader {
        var stream = XLSBStreamReader(data)
        var earlyBundleLayout = false
        var header = WorkbookHeader()
        while let rec = try stream.nextRecord() {
            header.formulas.record(rec.recordID, payload: rec.payload)
            if rec.recordID == 0x001B { throw .unsupportedEncryption("Encrypted [MS-XLSB] binary workbook") }
            // The early 20-byte BrtFileVersion predates the variable-length version strings.
            if rec.recordID == 0x0080 { earlyBundleLayout = rec.payload.count == 20 }
            if rec.recordID == 0x0099, rec.payload.count >= 4 {
                var reader = BinaryCursor(rec.payload)
                header.uses1904DateSystem = ((try reader.readUInt32LE()) & 0x0000_0001) != 0
            } else if rec.recordID == 0x009D, rec.payload.count >= 26 {
                var reader = BinaryCursor(rec.payload)
                try reader.skip(8)
                let count = Int(min(32_767, try reader.readUInt32LE()))
                let delta = try reader.readFloat64LE()
                try reader.skip(4)
                let flags = try reader.readUInt16LE()
                header.precisionAsShown = flags & 0x08 == 0
                if flags & 0x04 != 0 {
                    header.iteration = .init(maxIterations: count, maxChange: delta.isFinite ? delta : 0.001)
                }
            } else if rec.recordID == 0x009C, rec.payload.count >= 12 {
                var reader = BinaryCursor(rec.payload)
                let hsState = try reader.readUInt32LE()
                if earlyBundleLayout { try reader.skip(4) }
                _ = try reader.readUInt32LE()
                let relID = try XLSBStreamReader.readNullableWideString(&reader) ?? ""
                let sheetName = try XLSBStreamReader.readWideString(&reader)
                header.sheets.append(BundleSheetEntry(name: sheetName, relID: relID, hiddenState: hsState))
            }
        }
        header.formulas.sheets = header.sheets.map(\.name)
        header.formulas.resolveNames()
        return header
    }

    private func parseSharedStrings() throws(OfficeError) -> [String] {
        guard let data = try package.partData("/xl/sharedStrings.bin", limits: limits) else { return [] }
        var stream = XLSBStreamReader(data)
        var strings: [String] = []
        while let rec = try stream.nextRecord() {
            guard rec.recordID == 0x0013, rec.payload.count >= 5 else { continue }
            guard strings.count < 65_536 || strings.count / 4 < limits.maxXMLNodeCount else {
                throw .limitExceeded("[MS-XLSB] sharedStrings count exceeds security limit")
            }
            var reader = BinaryCursor(rec.payload)
            _ = try reader.readUInt8()
            strings.append(try XLSBStreamReader.readWideString(&reader))
        }
        return strings
    }

    private func parseStyles(report: ConversionIssues) throws(OfficeError) -> [CellStyle?] {
        guard let data = try package.partData("/xl/styles.bin", limits: limits) else { return [] }
        var stream = XLSBStreamReader(data)
        var formats = BIFFSpec.builtInFormats
        var fonts: [XLSBFontInfo?] = []
        var fills: [String?] = []
        var borders: [CellBorders] = []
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
            case 0x002B:
                let info = try? decodeFont(rec.payload)
                if info == nil { report.warn("XLSB_FONT", "An unreadable font record was replaced with the default font.") }
                fonts.append(info)
            case 0x002D where rec.payload.count >= 12:
                fills.append(decodeFill(rec.payload))
            case 0x002E where rec.payload.count >= 51:
                borders.append(try decodeBorders(rec.payload))
            case 0x002F where rec.payload.count >= 12:
                let style = decodeXF(rec.payload, formats: formats, fonts: fonts, fills: fills, borders: borders)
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
        try reader.skip(2)
        let underline = try reader.readUInt8()
        try reader.skip(3)
        let colorSlice = try reader.readSlice(8)
        _ = try reader.readUInt8()
        let name = try XLSBStreamReader.readWideString(&reader)
        return XLSBFontInfo(
            name: name.isEmpty ? nil : name,
            size: heightTwips > 0 ? Double(heightTwips) / 20.0 : nil,
            color: decodeBrtColor(colorSlice),
            isBold: weight >= 700,
            isItalic: (grbit & 0x0002) != 0,
            isUnderlined: underline != 0,
            isStrikethrough: (grbit & 0x0008) != 0
        )
    }

    private func decodeBorders(_ payload: Data.SubSequence) throws(OfficeError) -> CellBorders {
        var reader = BinaryCursor(payload)
        let diagonals = try reader.readUInt8()
        func edge() throws(OfficeError) -> CellBorderEdge? {
            let style = Int(try reader.readUInt8())
            try reader.skip(1)
            return LegacyCellLook.edge(style, color: decodeBrtColor(try reader.readSlice(8)))
        }
        let (top, bottom, left, right, diagonal) = (try edge(), try edge(), try edge(), try edge(), try edge())
        return CellBorders(
            top: top, bottom: bottom, left: left, right: right, diagonal: diagonals & 3 == 0 ? nil : diagonal,
            hasDiagonalUp: diagonals & 2 != 0, hasDiagonalDown: diagonals & 1 != 0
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
        // The first bit says that the file holds the color itself, also next to a number in the theme. Kind 0 is automatic.
        let kind = slice[base] >> 1
        if kind == 1, slice[base] & 1 == 0 { return slice[base + 1] >= 64 ? nil : BIFFSpec.defaultPalette()[UInt16(slice[base + 1])] }
        guard kind == 2 || (kind != 0 && slice[base] & 1 != 0) else { return nil }
        return BIFFSpec.formatRGB(slice[base + 4], slice[base + 5], slice[base + 6])
    }

    private func decodeXF(
        _ payload: Data.SubSequence,
        formats: [UInt16: String],
        fonts: [XLSBFontInfo?],
        fills: [String?],
        borders: [CellBorders]
    ) -> CellStyle? {
        var reader = BinaryCursor(payload)
        guard (try? reader.readUInt16LE()) != nil,
              let fmtID = try? reader.readUInt16LE(),
              let fontID = try? reader.readUInt16LE(),
              let fillID = try? reader.readUInt16LE(),
              let borderID = try? reader.readUInt16LE(),
              let rotation = try? reader.readUInt8(), let indent = try? reader.readUInt8() else {
            return nil
        }
        // Bits: 0-2 across, 3-5 down, 6 wraps, 8 shrinks, 12 locked, 13 hidden. Locked is usual.
        let layout = (try? reader.readUInt16LE()) ?? 0x1010
        let font = Int(fontID) < fonts.count ? fonts[Int(fontID)] : nil
        let bgColor = Int(fillID) < fills.count ? fills[Int(fillID)] : nil
        let numFmt = fmtID == 0 ? nil : formats[fmtID]
        let style = CellStyle(
            fontName: font?.name,
            fontSize: font?.size,
            fontColor: (font?.color).map(OfficeColor.hex),
            backgroundColor: bgColor.map(OfficeColor.hex),
            isBold: font?.isBold ?? false,
            isItalic: font?.isItalic ?? false,
            isUnderlined: font?.isUnderlined ?? false,
            isStrikethrough: font?.isStrikethrough ?? false,
            wrapsText: layout & 0x40 != 0,
            shrinksToFit: layout & 0x100 != 0,
            alignment: LegacyCellLook.alignment(Int(layout)),
            verticalAlignment: LegacyCellLook.verticalAlignment(Int(layout >> 3)),
            indent: indent == 0 ? nil : Int(indent),
            textRotation: LegacyCellLook.rotation(rotation),
            borders: borders.indices.contains(Int(borderID)) ? borders[Int(borderID)] : nil,
            protection: LegacyCellLook.protection(isLocked: layout & 0x1000 != 0, isHidden: layout & 0x2000 != 0),
            numberFormat: numFmt
        )
        return style == CellStyle() ? nil : style
    }

    private func parseWorksheetBin(
        data: Data, name: String, context: inout SheetContext, report: ConversionIssues
    ) throws(OfficeError) -> Worksheet {
        var stream = XLSBStreamReader(data)
        var sheet = Worksheet(name: name.isEmpty ? "Sheet" : name)
        var currentRow = 0
        var hyperlinks: [BIFFHyperlinkPatch] = []

        while let rec = try stream.nextRecord() {
            if rec.recordID == 461 { report.dropped("Conditional formatting") } // BrtBeginConditionalFormatting
            if rec.recordID == 64 { report.dropped("Data validation") } // BrtDVal
            try applySheetRecord(rec: rec, context: &context, currentRow: &currentRow, links: &hyperlinks, sheet: &sheet)
        }
        try BIFFSpec.applyHyperlinks(hyperlinks, to: &sheet, report: report)
        return sheet
    }

    private func applySheetRecord(
        rec: XLSBRecord,
        context: inout SheetContext,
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
        case 426, 427:
            context.formulas.group(rec.payload, array: rec.recordID == 426, sheet: &sheet)
        case 0x003C where rec.payload.count >= 18:
            try applyXLSBColInfo(rec.payload, to: &sheet, context: &context)
        case 0x0001 ... 0x000B, 0x003E:
            guard (1 ... CellAddress.maxRow).contains(currentRow) else {
                throw .damaged("XLSB cell record encountered outside valid row")
            }
            try decodeCell(rec: rec, row: currentRow, context: &context, into: &sheet)
        case 0x00B0 where rec.payload.count >= 16:
            var reader = BinaryCursor(rec.payload)
            let rFirst = try BIFFSpec.validatedRow(Int(try reader.readInt32LE()), label: "XLSB merge")
            let rLast = try BIFFSpec.validatedRow(Int(try reader.readInt32LE()), label: "XLSB merge")
            let cFirst = try BIFFSpec.validatedColumn(Int(try reader.readInt32LE()), label: "XLSB merge")
            let cLast = try BIFFSpec.validatedColumn(Int(try reader.readInt32LE()), label: "XLSB merge")
            guard rFirst <= rLast, cFirst <= cLast else {
                throw .damaged("Reversed XLSB BrtMergeCell coordinates")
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

    private func applyXLSBColInfo(_ payload: Data.SubSequence, to sheet: inout Worksheet, context: inout SheetContext) throws(OfficeError) {
        var reader = BinaryCursor(payload)
        let cFirst = try BIFFSpec.validatedColumn(Int(try reader.readInt32LE()), label: "XLSB col")
        let cLast = try BIFFSpec.validatedColumn(Int(try reader.readInt32LE()), label: "XLSB col")
        let coldx = try reader.readUInt32LE()
        let xf = Int(exactly: try reader.readUInt32LE())
        let flags = try reader.readUInt16LE()
        guard cFirst <= cLast else {
            throw .damaged("Reversed XLSB BrtColInfo column range")
        }
        context.columnBudget -= cLast - cFirst + 1
        guard context.columnBudget >= 0 else { throw .limitExceeded("Repeated XLSB column ranges") }
        let isHidden = (flags & 0x0001) != 0
        let width = Double(coldx) / 256.0
        let style = xf.flatMap { context.styles.indices.contains($0) ? context.styles[$0] : nil }
        if style != nil || !sheet.importedColumnStyles.isEmpty {
            sheet.importedColumnStyles.append((cFirst...cLast, style))
        }
        for col in cFirst ... cLast {
            if isHidden { sheet.hiddenColumns.insert(col) } else { sheet.hiddenColumns.remove(col) }
            sheet.columnWidths[col] = width
        }
    }

    private func decodeCell(
        rec: XLSBRecord,
        row: Int,
        context: inout SheetContext,
        into sheet: inout Worksheet
    ) throws(OfficeError) {
        guard rec.payload.count >= 8 else { return }
        var reader = BinaryCursor(rec.payload)
        let col = try BIFFSpec.validatedColumn(Int(try reader.readInt32LE()), label: "XLSB cell")
        let styleRef = Int((try reader.readUInt32LE()) & 0x00FF_FFFF)
        let style = (styleRef >= 0 && styleRef < context.styles.count) ? context.styles[styleRef] : nil

        var value: CellValue
        switch rec.recordID {
        case 0x0001:
            guard style != nil else { return }
            value = .blank
        case 0x0002 where reader.remaining >= 4:
            value = BIFFSpec.cellValue(forNumber: BIFFSpec.decodeRK(try reader.readUInt32LE()))
        case 0x0003 where reader.remaining >= 1, 0x000B where reader.remaining >= 1:
            value = .error(BIFFSpec.excelError(for: try reader.readUInt8()))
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
        if case .number(let serial) = value, style != nil, context.dateFormats[styleRef]?.isCalendarDate(serial) == true,
           let date = SpreadsheetFormat.date(serial, epoch1904: context.uses1904DateSystem) {
            value = .date(date)
        }
        sheet[row, col] = Cell(value, style: style ?? CellStyle())
        if (8...11).contains(rec.recordID) {
            context.formulas.cell(&reader, row: row, col: col, sheet: &sheet)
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
            throw .damaged("Reversed XLSB BrtHLink coordinates")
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

    /// Internal-only relationship ID -> normalized package part path (never resolves external URLs).
    private func internalRelationshipTargets(for sourcePart: String) -> [String: String] {
        var map: [String: String] = [:]
        for rel in package.relationships(for: sourcePart) {
            if let internalTarget = OPCPackage.resolveInternalTarget(of: rel, relativeTo: sourcePart) {
                map[rel.id] = internalTarget
            }
        }
        return map
    }

    /// Relationship ID -> target. `OPCPackage` moves `.rels` parts out of `partData` into
    /// `relationshipsByPart`, so relationships must come from the package API, never from part bytes.
    private func relationshipTargets(for sourcePart: String) -> [String: String] {
        var map: [String: String] = [:]
        for rel in package.relationships(for: sourcePart) {
            map[rel.id] = OPCPackage.resolveInternalTarget(of: rel, relativeTo: sourcePart) ?? rel.target
        }
        return map
    }

    /// The positional `sheetN.bin` guess is only for packages with no workbook relationships at all.
    /// When relationships exist, an unresolved `r:id` skips the entry instead of attaching its name and
    /// visibility to another sheet's cells.
    private func resolveSheetPath(relID: String, relsMap: [String: String], position: Int) -> String? {
        if let mapped = relsMap[relID] { return package.hasPart(mapped) ? mapped : nil }
        guard relsMap.isEmpty else { return nil }
        let fallback = "/xl/worksheets/sheet\(position + 1).bin"
        return package.hasPart(fallback) ? fallback : nil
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
