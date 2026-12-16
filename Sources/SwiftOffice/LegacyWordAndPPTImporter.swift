import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX

// MARK: - 3. [MS-DOC] Word 97-2003 Importer

struct DOCBinaryImporter {
    let cfb: CFBContainer
    let limits: SecurityLimits
    var allowMacros: Bool = true

    private struct FIBInfo {
        var ccpText: Int
        var fcClx: Int
        var lcbClx: Int
        var fcCmds: UInt32
        var lcbCmds: UInt32
        var fcPlcfBtePapx: UInt32
        var lcbPlcfBtePapx: UInt32
    }

    private struct ExtractedPieceStream {
        var text: String
        var hasPapxTableFlags: Bool
        var scalarInTable: [Bool]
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
        let wIdent = try BinaryCursor.uint16LE(wordStream, at: 0x0000)
        guard wIdent == 0xA5EC else {
            throw .invalidArchive("Unsupported Word FIB identifier (expected 0xA5EC)")
        }
        let fibLid = try BinaryCursor.uint16LE(wordStream, at: 0x0006)
        let fibFlags = try BinaryCursor.uint16LE(wordStream, at: 0x000A)
        if (fibFlags & 0x0100) != 0 { throw .encryptedDocument("Legacy Word 97-2003 encrypted document") }
        if !allowMacros && (fibFlags & 0x0001) != 0 {
            throw .securityLimitExceeded(
                "Legacy Word 97-2003 template (.dot) blocked (set allowMacroAndTemplateVariants: true to allow)"
            )
        }

        let primaryTable = (fibFlags & 0x0200) != 0 ? "1Table" : "0Table"
        let secondaryTable = (fibFlags & 0x0200) != 0 ? "0Table" : "1Table"
        guard let tableStream = LegacyCFBHelper.findStream([primaryTable, secondaryTable], in: cfb) else {
            throw .invalidArchive("Missing \(primaryTable) stream in [MS-DOC] container")
        }

        let lidCodePage = LegacyTextCodec.codePageForLCID(fibLid)
        let summaryAndCP = LegacyCFBHelper.readSummaryAndCodePage(from: cfb, fallbackCodePage: lidCodePage)

        let fibInfo = try parseDynamicFIBOffsets(wordStream, tableCount: tableStream.count)
        if !allowMacros && hasWordBasicMacroTable(in: tableStream, fcCmds: fibInfo.fcCmds, lcbCmds: fibInfo.lcbCmds) {
            throw .securityLimitExceeded(
                "Macro-enabled legacy [MS-DOC] WordBasic command table blocked"
            )
        }
        let extracted = try extractPieceTableText(
            wordStream: wordStream,
            tableStream: tableStream,
            fibInfo: fibInfo
        )
        return WordDocument(
            blocks: buildWordBlocks(from: extracted),
            properties: summaryAndCP.properties
        )
    }

    private func hasWordBasicMacroTable(in tableStream: Data, fcCmds: UInt32, lcbCmds: UInt32) -> Bool {
        guard lcbCmds > 0 else { return false }
        if lcbCmds == 2,
           UInt64(fcCmds) + 2 <= UInt64(tableStream.count),
           let off = Int(exactly: fcCmds) {
            let b0 = tableStream[tableStream.startIndex + off]
            let b1 = tableStream[tableStream.startIndex + off + 1]
            if b0 == 0xFF && b1 == 0x40 {
                return false
            }
        }
        return true
    }

    private func parseDynamicFIBOffsets(_ wordStream: Data, tableCount: Int) throws(OfficeError) -> FIBInfo {
        let csw = Int(try BinaryCursor.uint16LE(wordStream, at: 0x0020))
        let cslwOffset = 0x0022 + 2 * csw
        let cslw = Int(try BinaryCursor.uint16LE(wordStream, at: cslwOffset))
        guard cslw >= 4 else { throw .invalidArchive("Invalid FibRgLw97 length in Word FIB") }
        let lwStart = cslwOffset + 2
        let ccpText = max(0, Int(try BinaryCursor.int32LE(wordStream, at: lwStart + 12)))
        let cbRgFcLcbOffset = lwStart + 4 * cslw
        let pairCount = Int(try BinaryCursor.uint16LE(wordStream, at: cbRgFcLcbOffset))
        guard pairCount > 33 else { throw .invalidArchive("Word FIB FibRgFcLcb array too short for fcClx") }
        let papxEntryOffset = cbRgFcLcbOffset + 2 + 13 * 8
        let fcPapx = try BinaryCursor.uint32LE(wordStream, at: papxEntryOffset)
        let lcbPapx = try BinaryCursor.uint32LE(wordStream, at: papxEntryOffset + 4)

        let cmdsEntryOffset = cbRgFcLcbOffset + 2 + 24 * 8
        let fcCmds = try BinaryCursor.uint32LE(wordStream, at: cmdsEntryOffset)
        let lcbCmds = try BinaryCursor.uint32LE(wordStream, at: cmdsEntryOffset + 4)

        let clxEntryOffset = cbRgFcLcbOffset + 2 + 33 * 8
        let rawFcClx = try BinaryCursor.uint32LE(wordStream, at: clxEntryOffset)
        let rawLcbClx = try BinaryCursor.uint32LE(wordStream, at: clxEntryOffset + 4)
        guard UInt64(rawFcClx) + UInt64(rawLcbClx) <= UInt64(max(tableCount, 1)),
              let fcClx = Int(exactly: rawFcClx),
              let lcbClx = Int(exactly: rawLcbClx) else {
            throw .invalidArchive("Out-of-bounds Clx offset in Word FIB")
        }
        return FIBInfo(
            ccpText: ccpText,
            fcClx: fcClx,
            lcbClx: lcbClx,
            fcCmds: fcCmds,
            lcbCmds: lcbCmds,
            fcPlcfBtePapx: fcPapx,
            lcbPlcfBtePapx: lcbPapx
        )
    }

    private func extractPieceTableText(
        wordStream: Data,
        tableStream: Data,
        fibInfo: FIBInfo
    ) throws(OfficeError) -> ExtractedPieceStream {
        guard fibInfo.lcbClx > 0 else {
            return ExtractedPieceStream(text: "", hasPapxTableFlags: false, scalarInTable: [])
        }
        let tableIntervals = parseTableFCIntervals(wordStream: wordStream, tableStream: tableStream, fibInfo: fibInfo)
        let plcData = try locatePlcPcd(in: tableStream, fcClx: fibInfo.fcClx, lcbClx: fibInfo.lcbClx)
        let pieceCount = (plcData.count - 4) / 12
        let pcdArrayBase = (pieceCount + 1) * 4
        var utf16Units: [UInt16] = []
        var unitFCs: [Int] = []
        var accumulatedCP = 0
        let targetCP = fibInfo.ccpText > 0 ? fibInfo.ccpText : Int.max

        for idx in 0 ..< pieceCount where accumulatedCP < targetCP {
            let rawStart = try BinaryCursor.uint32LE(plcData, at: idx * 4)
            let rawEnd = try BinaryCursor.uint32LE(plcData, at: (idx + 1) * 4)
            guard rawEnd >= rawStart,
                  let span = Int(exactly: rawEnd - rawStart) else {
                throw .invalidArchive("Non-monotonic CP boundaries in PlcPcd")
            }
            let takeChars = min(span, targetCP - accumulatedCP)
            if takeChars == 0 { continue }
            guard accumulatedCP + takeChars <= limits.maxEntryUncompressedSize else {
                throw .securityLimitExceeded("[MS-DOC] text length exceeds security limit")
            }
            let fcCompressed = try BinaryCursor.uint32LE(plcData, at: pcdArrayBase + idx * 8 + 2)
            let rawFC = Int(fcCompressed & 0x3FFF_FFFF)
            if (fcCompressed & 0x4000_0000) != 0 {
                let byteStart = rawFC / 2
                let slice = try BinaryCursor.slice(wordStream, at: byteStart, length: takeChars)
                let decoded = LegacyTextCodec.decodeCP1252(slice)
                var charOff = 0
                for unit in decoded.utf16 {
                    utf16Units.append(unit)
                    unitFCs.append(byteStart + min(charOff, takeChars - 1))
                    charOff += 1
                }
            } else {
                let slice = try BinaryCursor.slice(wordStream, at: rawFC, length: takeChars * 2)
                var pos = slice.startIndex
                for unitIdx in 0 ..< takeChars {
                    let low = UInt16(slice[pos])
                    let high = UInt16(slice[slice.index(after: pos)]) << 8
                    utf16Units.append(low | high)
                    unitFCs.append(rawFC + unitIdx * 2)
                    pos = slice.index(pos, offsetBy: 2)
                }
            }
            accumulatedCP += takeChars
        }
        return assembleExtractedStream(utf16Units: utf16Units, unitFCs: unitFCs, tableIntervals: tableIntervals)
    }

    private func assembleExtractedStream(
        utf16Units: [UInt16],
        unitFCs: [Int],
        tableIntervals: (hasPapx: Bool, ranges: [(start: Int, end: Int)])
    ) -> ExtractedPieceStream {
        let assembled = String(decoding: utf16Units, as: UTF16.self)
        guard tableIntervals.hasPapx else {
            return ExtractedPieceStream(text: assembled, hasPapxTableFlags: false, scalarInTable: [])
        }
        var scalarFlags: [Bool] = []
        scalarFlags.reserveCapacity(utf16Units.count)
        var uIdx = 0
        while uIdx < utf16Units.count {
            let unit = utf16Units[uIdx]
            let fc = unitFCs[uIdx]
            let inTbl = tableIntervals.ranges.contains { fc >= $0.start && fc < $0.end }
            scalarFlags.append(inTbl)
            if (0xD800 ... 0xDBFF).contains(unit),
               uIdx + 1 < utf16Units.count,
               (0xDC00 ... 0xDFFF).contains(utf16Units[uIdx + 1]) {
                uIdx += 2
            } else {
                uIdx += 1
            }
        }
        return ExtractedPieceStream(
            text: assembled,
            hasPapxTableFlags: scalarFlags.count == assembled.unicodeScalars.count,
            scalarInTable: scalarFlags
        )
    }

    private func parseTableFCIntervals(
        wordStream: Data,
        tableStream: Data,
        fibInfo: FIBInfo
    ) -> (hasPapx: Bool, ranges: [(start: Int, end: Int)]) {
        guard fibInfo.lcbPlcfBtePapx >= 12,
              UInt64(fibInfo.fcPlcfBtePapx) + UInt64(fibInfo.lcbPlcfBtePapx) <= UInt64(tableStream.count),
              let fcPapx = Int(exactly: fibInfo.fcPlcfBtePapx),
              let lcbPapx = Int(exactly: fibInfo.lcbPlcfBtePapx),
              (lcbPapx - 4).isMultiple(of: 8),
              let plc = try? BinaryCursor.slice(tableStream, at: fcPapx, length: lcbPapx) else {
            return (false, [])
        }
        let plcData = Data(plc)
        let entryCount = (lcbPapx - 4) / 8
        let pnBase = (entryCount + 1) * 4
        var ranges: [(start: Int, end: Int)] = []

        for idx in 0 ..< entryCount {
            guard let rawPn = try? BinaryCursor.uint32LE(plcData, at: pnBase + idx * 4) else { continue }
            let pageOffset = Int(rawPn & 0x003F_FFFF) * 512
            guard BinaryCursor.canRead(wordStream, at: pageOffset, length: 512),
                  let pageSlice = try? BinaryCursor.slice(wordStream, at: pageOffset, length: 512) else {
                continue
            }
            let page = Data(pageSlice)
            let cpara = Int(page[511])
            guard cpara >= 1, (cpara + 1) * 4 + cpara * 13 <= 511 else { continue }
            let bxBase = (cpara + 1) * 4
            for pIdx in 0 ..< cpara {
                guard let fc0 = try? BinaryCursor.uint32LE(page, at: pIdx * 4),
                      let fc1 = try? BinaryCursor.uint32LE(page, at: (pIdx + 1) * 4),
                      fc1 > fc0 else { continue }
                let wordOff = Int(page[bxBase + pIdx * 13]) * 2
                if wordOff > 0, wordOff < 511, papxInFkpIndicatesTable(page: page, offset: wordOff) {
                    ranges.append((Int(fc0), Int(fc1)))
                }
            }
        }
        return (true, ranges)
    }

    private func papxInFkpIndicatesTable(page: Data, offset: Int) -> Bool {
        let cb = Int(page[offset])
        let grpStart: Int
        let grpLen: Int
        if cb == 0 {
            guard offset + 2 <= 511 else { return false }
            grpStart = offset + 2
            grpLen = Int(page[offset + 1]) * 2
        } else {
            grpStart = offset + 1
            grpLen = cb * 2 - 1
        }
        guard grpLen >= 2, grpStart + grpLen <= 511 else { return false }
        var pos = grpStart + 2
        let end = grpStart + grpLen
        while pos + 2 <= end {
            let sprm = UInt16(page[pos]) | (UInt16(page[pos + 1]) << 8)
            pos += 2
            let operandLen: Int
            switch sprm >> 13 {
            case 0, 1: operandLen = 1
            case 2, 4, 5: operandLen = 2
            case 3: operandLen = 4
            case 7: operandLen = 3
            case 6:
                if sprm == 0xD608 || sprm == 0xD609 {
                    guard pos + 2 <= end else { return false }
                    operandLen = Int(UInt16(page[pos]) | (UInt16(page[pos + 1]) << 8)) + 1
                } else {
                    guard pos < end else { return false }
                    operandLen = Int(page[pos]) + 1
                }
            default: return false
            }
            guard pos + operandLen <= end else { return false }
            if sprm == 0x2416 && page[pos] != 0 { return true }
            if sprm == 0x6649, operandLen == 4 {
                let itap = Int32(bitPattern: (try? BinaryCursor.uint32LE(page, at: pos)) ?? 0)
                if itap > 0 { return true }
            }
            pos += operandLen
        }
        return false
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
                let rawSize = try clxCursor.readUInt32LE()
                guard UInt64(rawSize) <= UInt64(clxCursor.remaining),
                      let plcSize = Int(exactly: rawSize) else {
                    throw .invalidArchive("Out-of-bounds PlcPcd size in [MS-DOC] Clx")
                }
                plcPcdSlice = try clxCursor.readSlice(plcSize)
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

    private func buildWordBlocks(from extracted: ExtractedPieceStream) -> [WordBlock] {
        let chars = Array(extracted.text.unicodeScalars)
        var state = BlockBuilderState()
        var idx = 0
        while idx < chars.count {
            let curPos = idx
            let scalar = chars[idx]
            idx += 1
            if !handleFieldScalar(scalar, state: &state) {
                let papxInTable: Bool? = extracted.hasPapxTableFlags ? extracted.scalarInTable[curPos] : nil
                processContentScalar(scalar, chars: chars, idx: &idx, papxInTable: papxInTable, state: &state)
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
        papxInTable: Bool?,
        state: inout BlockBuilderState
    ) {
        switch scalar.value {
        case 0x07:
            handleTableBell(chars: chars, idx: &idx, state: &state)
        case 0x0D:
            state.flushRunBuffer()
            let belongsToCell: Bool = if let explicitTableFlag = papxInTable {
                explicitTableFlag
            } else {
                !state.rowCells.isEmpty || !state.cellParagraphs.isEmpty || peekBelongsToCell(chars: chars, from: idx)
            }
            if belongsToCell {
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

struct PPTBinaryImporter {
    let cfb: CFBContainer
    let limits: SecurityLimits
    var allowMacros: Bool = true

    private struct RecordHeader {
        var verAndInst: UInt16
        var recType: UInt16
        var body: Data.SubSequence
    }

    private struct VBAScanState {
        var sawVBAInfoContainer = false
        var sawExplicitZeroMacros = false
        var sawPositiveMacroFlag = false
        var vbaPersistRef: UInt32 = 0
        var sawExOleObjStg = false
    }

    static func streamContainsVBAMacros(_ cfb: CFBContainer) -> Bool {
        guard let stream = LegacyCFBHelper.findStream(["PowerPoint Document"], in: cfb),
              stream.count >= 8 else {
            return false
        }
        var state = VBAScanState()
        scanVBARecords(in: stream[stream.startIndex ..< stream.endIndex], depth: 0, state: &state)
        if state.sawPositiveMacroFlag { return true }
        if state.vbaPersistRef != 0 && state.sawExOleObjStg { return true }
        if state.sawVBAInfoContainer && !state.sawExplicitZeroMacros && state.vbaPersistRef != 0 {
            return true
        }
        return false
    }

    private static func scanVBARecords(
        in slice: Data.SubSequence,
        depth: Int,
        state: inout VBAScanState
    ) {
        guard depth <= 64 else { return }
        var pos = slice.startIndex
        while let header = readRecordHeader(in: slice, pos: &pos) {
            if header.recType == 0x03FF {
                state.sawVBAInfoContainer = true
                scanVBARecords(in: header.body, depth: depth + 1, state: &state)
                continue
            }
            if header.recType == 0x0400 {
                inspectVBAInfoAtom(header.body, state: &state)
                if state.sawPositiveMacroFlag { return }
                continue
            }
            if header.recType == 0x1011 {
                state.sawExOleObjStg = true
                continue
            }
            if (header.verAndInst & 0x000F) == 0x000F {
                scanVBARecords(in: header.body, depth: depth + 1, state: &state)
                if state.sawPositiveMacroFlag { return }
            }
        }
    }

    private static func inspectVBAInfoAtom(_ body: Data.SubSequence, state: inout VBAScanState) {
        let raw = Data(body)
        if raw.count >= 8 {
            let persistRef = (try? BinaryCursor.uint32LE(raw, at: 0)) ?? 0
            let hasMacros = (try? BinaryCursor.uint32LE(raw, at: 4)) ?? 0
            if hasMacros != 0 {
                state.sawPositiveMacroFlag = true
            } else if persistRef != 0 {
                state.vbaPersistRef = persistRef
            } else {
                state.sawExplicitZeroMacros = true
            }
        } else if raw.count >= 4 {
            if ((try? BinaryCursor.uint32LE(raw, at: 0)) ?? 0) != 0 {
                state.sawPositiveMacroFlag = true
            } else {
                state.sawExplicitZeroMacros = true
            }
        } else {
            state.sawPositiveMacroFlag = true
        }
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
        var codePage: UInt16
        var listSlides: [SlideAccumulator] = []
        var listNotesByID: [UInt32: [String]] = [:]
        var containerSlides: [SlideAccumulator] = []
        var containerNotesBySlideID: [UInt32: [String]] = [:]
    }

    func parse() throws(OfficeError) -> Presentation {
        try checkCurrentUserEncryption()
        if !allowMacros && Self.streamContainsVBAMacros(cfb) {
            throw .securityLimitExceeded(
                "Macro-enabled legacy [MS-PPT] presentation blocked (set allowMacroAndTemplateVariants: true to allow)"
            )
        }
        guard let stream = LegacyCFBHelper.findStream(["PowerPoint Document"], in: cfb), stream.count >= 8 else {
            throw .invalidArchive("Missing PowerPoint Document stream in [MS-PPT] container")
        }
        let summaryAndCP = LegacyCFBHelper.readSummaryAndCodePage(from: cfb)
        let effectiveCP: UInt16 = {
            if let cp = summaryAndCP.codePage, cp != 0, cp != 1200 { return cp }
            return 1252
        }()
        var collector = StreamCollector(codePage: effectiveCP)
        try walkRecords(in: stream[stream.startIndex ..< stream.endIndex], depth: 0, collector: &collector)
        return Presentation(
            properties: summaryAndCP.properties,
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

    private static func readRecordHeader(in slice: Data.SubSequence, pos: inout Int) -> RecordHeader? {
        let end = slice.endIndex
        guard end - pos >= 8 else { return nil }
        let verAndInst = UInt16(slice[pos]) | (UInt16(slice[pos + 1]) << 8)
        let recType = UInt16(slice[pos + 2]) | (UInt16(slice[pos + 3]) << 8)
        let lenLow = UInt32(slice[pos + 4]) | (UInt32(slice[pos + 5]) << 8)
        let lenHigh = (UInt32(slice[pos + 6]) << 16) | (UInt32(slice[pos + 7]) << 24)
        let rawLen = lenLow | lenHigh
        let bodyStart = pos + 8
        guard UInt64(rawLen) <= UInt64(end - bodyStart),
              let recLen = Int(exactly: rawLen) else {
            return nil
        }
        pos = bodyStart + recLen
        return RecordHeader(verAndInst: verAndInst, recType: recType, body: slice[bodyStart ..< pos])
    }

    private func nextRecord(in slice: Data.SubSequence, pos: inout Int) -> RecordHeader? {
        Self.readRecordHeader(in: slice, pos: &pos)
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
                collector.containerSlides.append(parseSlideContainer(payload: header.body, codePage: collector.codePage))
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
                recordListText(
                    LegacyTextCodec.decodeUTF16LE(header.body),
                    type: activeType,
                    instance: instance,
                    current: &current,
                    collector: &collector
                )
            case 0x0FA8:
                let decoded = LegacyTextCodec.decodeCP1252(header.body)
                recordListText(decoded, type: activeType, instance: instance, current: &current, collector: &collector)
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

    private func parseSlideContainer(payload: Data.SubSequence, codePage: UInt16) -> SlideAccumulator {
        var acc = SlideAccumulator(persistID: 0, slideID: 0)
        var pos = payload.startIndex
        while let header = nextRecord(in: payload, pos: &pos) {
            if header.recType == 0x03EF, header.body.count >= 20 {
                var reader = BinaryCursor(header.body)
                try? reader.skip(16)
                acc.notesID = (try? reader.readUInt32LE()) ?? 0
            } else if header.recType == 0x040C {
                extractDrawingTexts(in: header.body, depth: 0, frame: nil, codePage: codePage, into: &acc.texts)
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
                extractDrawingTexts(in: header.body, depth: 0, frame: nil, codePage: collector.codePage, into: &texts)
            }
        }
        let notes = texts.filter { $0.textType == 2 || texts.count == 1 }.map(\.text)
        if !notes.isEmpty { collector.containerNotesBySlideID[slideIDRef, default: []].append(contentsOf: notes) }
    }

    private func extractDrawingTexts(
        in slice: Data.SubSequence,
        depth: Int,
        frame: SlideFrame?,
        codePage: UInt16,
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
                let text = LegacyTextCodec.decodeCP1252(header.body)
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    output.append(TextBlock(textType: activeType, text: text, frame: localFrame))
                }
            case 0xF004:
                extractDrawingTexts(in: header.body, depth: depth + 1, frame: nil, codePage: codePage, into: &output)
            default:
                if (header.verAndInst & 0x000F) == 0x000F || header.recType == 0xF00D {
                    extractDrawingTexts(in: header.body, depth: depth + 1, frame: localFrame, codePage: codePage, into: &output)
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
            let drawingBlocks = contPart?.texts ?? []
            var blocks: [TextBlock] = []
            if drawingBlocks.isEmpty {
                blocks = listPart?.texts ?? []
            } else {
                var remainingInDrawing: [String: Int] = [:]
                for item in drawingBlocks {
                    remainingInDrawing[cleanPPTText(item.text), default: 0] += 1
                }
                for listItem in listPart?.texts ?? [] {
                    let norm = cleanPPTText(listItem.text)
                    if let count = remainingInDrawing[norm], count > 0 {
                        remainingInDrawing[norm] = count - 1
                    } else {
                        blocks.append(listItem)
                    }
                }
                blocks.append(contentsOf: drawingBlocks)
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
