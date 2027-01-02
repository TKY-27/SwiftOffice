import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX

// MARK: - [MS-DOC] Word 97-2003 Importer

struct DOCBinaryImporter {
    let cfb: CFBContainer
    let limits: SecurityLimits
    var allowMacros: Bool = true

    private struct FIBInfo {
        var stories: [Range<Int>]
        var pairs: Data
        var fcClx: Int
        var lcbClx: Int
        var fcCmds: UInt32
        var lcbCmds: UInt32
        func part(_ index: Int, in table: Data) -> Data {
            guard let offset = try? BinaryCursor.uint32LE(pairs, at: index * 8),
                  let size = try? BinaryCursor.uint32LE(pairs, at: index * 8 + 4),
                  let pos = Int(exactly: offset), let count = Int(exactly: size),
                  let data = try? BinaryCursor.slice(table, at: pos, length: count) else { return Data() }
            return data
        }
    }

    private struct FieldFrame {
        var inInstruction = true
        var instruction = ""
        let previousLink: String?
    }

    private struct BlockBuilderState {
        var blocks: [WordBlock] = []
        var runBuffer = ""
        var format = WordRunFormat()
        var paragraph = LegacyWordFormatting.Paragraph()
        var activeLink: String?

        var currentParagraph: WordBlock {
            .paragraph(WordParagraph(content: currentInlines, style: paragraph.style, alignment: paragraph.alignment))
        }
        var currentInlines: [WordInline] = []
        var cellParagraphs: [WordBlock] = []
        var rowCells: [WordTableCell] = []
        var tableRows: [WordTableRow] = []
        var expectedTableCols = 0
        var fieldStack: [FieldFrame] = []
        var skippedDepth = 0

        mutating func flushRunBuffer() {
            guard !runBuffer.isEmpty else { return }
            currentInlines.append(.text(WordRun(runBuffer, format: format, hyperlink: activeLink)))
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
            throw .damaged("Missing or truncated WordDocument stream in [MS-DOC] container")
        }
        let wIdent = try BinaryCursor.uint16LE(wordStream, at: 0x0000)
        guard wIdent == 0xA5EC else {
            guard wIdent == 0xA5DC || wIdent == 0xA699 else { throw .damaged("The WordDocument stream has no Word header") }
            throw .wrongFileType("Word 6.0 and Word 95 files cannot be opened. Word can save them as .docx")
        }
        let fibLid = try BinaryCursor.uint16LE(wordStream, at: 0x0006)
        let fibFlags = try BinaryCursor.uint16LE(wordStream, at: 0x000A)
        if (fibFlags & 0x0100) != 0 { throw .unsupportedEncryption("Legacy Word 97-2003 encrypted document") }
        let primaryTable = (fibFlags & 0x0200) != 0 ? "1Table" : "0Table"
        let secondaryTable = (fibFlags & 0x0200) != 0 ? "0Table" : "1Table"
        guard let tableStream = LegacyCFBHelper.findStream([primaryTable, secondaryTable], in: cfb) else {
            throw .damaged("Missing \(primaryTable) stream in [MS-DOC] container")
        }

        let lidCodePage = LegacyTextCodec.codePageForLCID(fibLid)
        let properties = LegacyCFBHelper.readSummaryProperties(from: cfb, fallbackCodePage: lidCodePage)

        let fibInfo = try parseDynamicFIBOffsets(wordStream, tableCount: tableStream.count)
        if !allowMacros && hasWordBasicMacroTable(in: tableStream, fcCmds: fibInfo.fcCmds, lcbCmds: fibInfo.lcbCmds) {
            throw .macrosNotAllowed(
                "Macro-enabled legacy [MS-DOC] WordBasic command table blocked"
            )
        }
        let extracted = try extractPieceTableText(wordStream: wordStream, tableStream: tableStream, fibInfo: fibInfo)
        let formatting = LegacyWordFormatting(
            word: wordStream, papx: fibInfo.part(13, in: tableStream),
            chpx: fibInfo.part(12, in: tableStream), fonts: fibInfo.part(15, in: tableStream)
        )
        var document = WordDocument(properties: properties)
        let report = ConversionIssues()
        report.location = .section(0)
        if extracted.units.contains(1) { report.dropped("Pictures or embedded objects") }
        if extracted.units.contains(8) { report.dropped("Drawing appearance") }
        if cfb.rootEntryNames.contains(where: { $0.lowercased() == "objectpool" }) { report.dropped("Embedded objects") }
        try populateStories(&document, report: report, extracted: extracted, fib: fibInfo, table: tableStream, formatting: formatting)
        document.importIssues = report.issues
        document.adoptReferences()
        return document
    }

    private func populateStories(
        _ doc: inout WordDocument, report: ConversionIssues, extracted: WordPieceTable,
        fib: FIBInfo, table: Data, formatting: LegacyWordFormatting
    ) throws(OfficeError) {
        var references: [Int: WordInline] = [:]
        func blocks(_ range: Range<Int>) -> [WordBlock] {
            buildWordBlocks(from: extracted, range: range, formatting: formatting, references: references, report: report)
        }
        func positions(_ index: Int) -> [Int] {
            let plc = fib.part(index, in: table)
            var result: [Int] = []
            for i in 0..<(plc.count / 4) {
                guard let cp = try? BinaryCursor.int32LE(plc, at: 4 * i), cp >= (result.last ?? 0) else { return [] }
                result.append(Int(cp))
            }
            return result
        }
        func notes(_ story: Int, _ index: Int, endnotes: Bool) -> [WordNote] {
            let range = fib.stories[story]
            guard !range.isEmpty else { return [] }
            let refs = fib.part(index, in: table)
            let cp = positions(index + 1)
            let count = min((refs.count - 4) / 6, cp.count - 1)
            guard count > 0 else {
                let storyUnits = extracted.units[range.clamped(to: extracted.units.indices)]
                if storyUnits.contains(where: { $0 > 0x20 }) { report.dropped("Notes without references") }
                return []
            }
            var result: [WordNote] = []
            for i in 0..<count where cp[i] < cp[i + 1] && cp[i + 1] <= range.count {
                let id = i + 1
                let content = blocks((range.lowerBound + cp[i])..<(range.lowerBound + cp[i + 1]))
                result.append(WordNote(id: id, blocks: content))
                if let ref = try? BinaryCursor.int32LE(refs, at: i * 4), fib.stories[0].contains(Int(ref)) {
                    references[Int(ref)] = endnotes ? .endnoteReference(id) : .footnoteReference(id)
                }
            }
            return result
        }
        doc.footnotes = notes(1, 2, endnotes: false)
        doc.endnotes = notes(5, 46, endnotes: true)
        if !fib.stories[4].isEmpty {
            let marks = fib.part(4, in: table)
            let annotations = try LegacyAnnotations(
                marks: marks, positions: positions(5), owners: fib.part(36, in: table),
                story: fib.stories[4], limits: limits, report: report
            )
            for annotation in annotations.entries {
                let id = doc.comments.count + 1
                let content = blocks(annotation.range)
                doc.comments.append(WordComment(id: id, author: annotation.author, initials: annotation.initials, blocks: content))
                if fib.stories[0].contains(annotation.position), references[annotation.position] == nil {
                    references[annotation.position] = .commentReference(id)
                } else {
                    report.dropped("Comment anchors")
                }
            }
        }
        var section = WordSection(blocks: blocks(fib.stories[0]) + blocks(fib.stories[6]), pageSetup: .letter)
        let headers = fib.stories[2]
        let cp = positions(11)
        let slots: [WritableKeyPath<WordSection, [WordBlock]?>] = [
            \.evenPageHeader, \.header, \.evenPageFooter, \.footer, \.firstPageHeader, \.firstPageFooter
        ]
        // PlcfHdd starts with six note separators, then six header/footer stories per section.
        if cp.count >= 13 {
            for i in 6..<(cp.count - 1) where cp[i] < cp[i + 1] && cp[i + 1] <= headers.count {
                let range = (headers.lowerBound + cp[i])..<(headers.lowerBound + cp[i + 1] - 1)
                let content = blocks(range)
                guard !content.isEmpty else { continue }
                let key = slots[i % 6]
                section[keyPath: key] = (section[keyPath: key] ?? []) + content
            }
        }
        let boxes = blocks(fib.stories[7])
        if !boxes.isEmpty { section.header = (section.header ?? []) + boxes }
        section.hasDifferentFirstPage = section.firstPageHeader != nil || section.firstPageFooter != nil
        doc.hasDifferentEvenPages = section.evenPageHeader != nil || section.evenPageFooter != nil
        doc.sections = [section]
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
        guard cslw >= 4 else { throw .damaged("Invalid FibRgLw97 length in Word FIB") }
        let lwStart = cslwOffset + 2
        var stories: [Range<Int>] = []
        var start = 0
        for index in 3...10 {
            let raw = index < cslw ? try BinaryCursor.int32LE(wordStream, at: lwStart + index * 4) : 0
            if index == 3, raw <= 0 { throw .damaged("Missing or invalid ccpText in Word FIB") }
            let count = max(0, Int(raw))
            guard count <= limits.maxEntryUncompressedSize - start else {
                throw .limitExceeded("[MS-DOC] story lengths exceed security limit")
            }
            stories.append(start..<(start + count))
            start += count
        }
        let cbRgFcLcbOffset = lwStart + 4 * cslw
        let pairCount = Int(try BinaryCursor.uint16LE(wordStream, at: cbRgFcLcbOffset))
        guard pairCount > 33 else { throw .damaged("Word FIB FibRgFcLcb array too short for fcClx") }
        let pairs = try BinaryCursor.slice(wordStream, at: cbRgFcLcbOffset + 2, length: pairCount * 8)
        let cmdsEntryOffset = cbRgFcLcbOffset + 2 + 24 * 8
        let fcCmds = try BinaryCursor.uint32LE(wordStream, at: cmdsEntryOffset)
        let lcbCmds = try BinaryCursor.uint32LE(wordStream, at: cmdsEntryOffset + 4)

        let clxEntryOffset = cbRgFcLcbOffset + 2 + 33 * 8
        let rawFcClx = try BinaryCursor.uint32LE(wordStream, at: clxEntryOffset)
        let rawLcbClx = try BinaryCursor.uint32LE(wordStream, at: clxEntryOffset + 4)
        guard UInt64(rawFcClx) + UInt64(rawLcbClx) <= UInt64(tableCount),
              let fcClx = Int(exactly: rawFcClx),
              let lcbClx = Int(exactly: rawLcbClx) else {
            throw .damaged("Out-of-bounds Clx offset in Word FIB")
        }
        return FIBInfo(
            stories: stories, pairs: pairs,
            fcClx: fcClx,
            lcbClx: lcbClx,
            fcCmds: fcCmds,
            lcbCmds: lcbCmds
        )
    }

    private func extractPieceTableText(
        wordStream: Data,
        tableStream: Data,
        fibInfo: FIBInfo
    ) throws(OfficeError) -> WordPieceTable {
        guard fibInfo.lcbClx >= 21 else { throw .damaged("Missing or truncated Clx in Word FIB (lcbClx)") }
        let plcData = try locatePlcPcd(in: tableStream, fcClx: fibInfo.fcClx, lcbClx: fibInfo.lcbClx)
        let pieceCount = (plcData.count - 4) / 12
        let pcdArrayBase = (pieceCount + 1) * 4
        var result = WordPieceTable()
        var accumulatedCP = 0
        let targetCP = fibInfo.stories.last?.upperBound ?? 0

        for idx in 0 ..< pieceCount where accumulatedCP < targetCP {
            let rawStart = try BinaryCursor.uint32LE(plcData, at: idx * 4)
            let rawEnd = try BinaryCursor.uint32LE(plcData, at: (idx + 1) * 4)
            guard rawStart == accumulatedCP, rawEnd >= rawStart,
                  let span = Int(exactly: rawEnd - rawStart) else {
                throw .damaged("Non-monotonic CP boundaries in PlcPcd")
            }
            let takeChars = min(span, targetCP - accumulatedCP)
            if takeChars == 0 { continue }
            guard takeChars <= Int.max / 2, takeChars <= limits.maxEntryUncompressedSize - accumulatedCP else {
                throw .limitExceeded("[MS-DOC] text length exceeds security limit")
            }
            let fcCompressed = try BinaryCursor.uint32LE(plcData, at: pcdArrayBase + idx * 8 + 2)
            let rawFC = Int(fcCompressed & 0x3FFF_FFFF)
            let compressed = fcCompressed & 0x4000_0000 != 0
            let start = compressed ? rawFC / 2 : rawFC
            let slice = try BinaryCursor.slice(wordStream, at: start, length: compressed ? takeChars : takeChars * 2)
            result.pieces.append(.init(range: accumulatedCP..<(accumulatedCP + takeChars), fileOffset: start, compressed: compressed))
            if compressed {
                // [MS-DOC] FcCompressed uses a fixed mapping independent of the document language.
                result.units.append(contentsOf: LegacyTextCodec.decodeCP1252(slice).utf16)
            } else {
                for pos in stride(from: slice.startIndex, to: slice.endIndex, by: 2) {
                    result.units.append(UInt16(slice[pos]) | (UInt16(slice[pos + 1]) << 8))
                }
            }
            accumulatedCP += takeChars
        }
        guard result.units.count >= fibInfo.stories[0].count else {
            throw .damaged("Word piece table ends before the body character count declared by ccpText")
        }
        return result
    }

    private func locatePlcPcd(in tableStream: Data, fcClx: Int, lcbClx: Int) throws(OfficeError) -> Data {
        var clxCursor = BinaryCursor(try BinaryCursor.slice(tableStream, at: fcClx, length: lcbClx))
        var plcPcdSlice: Data.SubSequence?
        while clxCursor.remaining > 0 {
            let marker = try clxCursor.readUInt8()
            if marker == 0x01 {
                let grpprlSize = Int(try clxCursor.readInt16LE())
                guard grpprlSize >= 0 else { throw .damaged("Invalid negative RgPrc cbGrpprl in Word Clx") }
                try clxCursor.skip(grpprlSize)
            } else if marker == 0x02 {
                let rawSize = try clxCursor.readUInt32LE()
                guard UInt64(rawSize) <= UInt64(clxCursor.remaining),
                      let plcSize = Int(exactly: rawSize) else {
                    throw .damaged("Out-of-bounds PlcPcd size in [MS-DOC] Clx")
                }
                plcPcdSlice = try clxCursor.readSlice(plcSize)
                break
            } else {
                throw .damaged("Unexpected Clx block tag in [MS-DOC] piece table")
            }
        }
        guard let plcPcd = plcPcdSlice, plcPcd.count >= 16, (plcPcd.count - 4) % 12 == 0 else {
            throw .damaged("Malformed PlcPcd piece descriptor array in [MS-DOC]")
        }
        return plcPcd
    }

    private func buildWordBlocks(
        from extracted: WordPieceTable, range: Range<Int>,
        formatting: LegacyWordFormatting, references: [Int: WordInline], report: ConversionIssues
    ) -> [WordBlock] {
        let units = extracted.units[range.clamped(to: extracted.units.indices)]
        var state = BlockBuilderState()
        var cp = units.startIndex
        var run: Int?
        var character = LegacyWordFormatting.Character()
        let hasFormatting = !formatting.characters.entries.isEmpty || !formatting.paragraphs.entries.isEmpty
        while cp < units.endIndex {
            let currentCP = cp
            let scalar = WordPieceTable.nextScalar(units, at: &cp)
            let fc = hasFormatting ? extracted.fileOffset(at: currentCP) ?? -1 : -1
            let next = formatting.characters.index(at: fc)
            if run != next {
                state.flushRunBuffer()
                run = next
                character = next.map { formatting.characters.entries[$0].value } ?? .init()
                state.format = character.format
            }
            let shown = character.resolved(scalar)
            if handleFieldScalar(shown, state: &state, report: report) { continue }
            if let reference = references[currentCP] {
                state.flushRunBuffer()
                state.currentInlines.append(reference)
                if scalar.value == 2 || scalar.value == 5 { continue }
            }
            if scalar.value == 7 || scalar.value == 13 || scalar.value == 12 {
                let paragraph = formatting.paragraphs.index(at: fc)
                state.paragraph = paragraph.map { formatting.paragraphs.entries[$0].value } ?? .init()
            }
            let inTable = formatting.paragraphs.entries.isEmpty ? nil : state.paragraph.inTable
            processContentScalar(shown, chars: units, idx: &cp, papxInTable: inTable, state: &state)
        }
        state.flushRunBuffer()
        if !state.cellParagraphs.isEmpty {
            if !state.currentInlines.isEmpty {
                state.cellParagraphs.append(state.currentParagraph)
                state.currentInlines.removeAll()
            }
            state.rowCells.append(WordTableCell(blocks: state.cellParagraphs))
        }
        state.flushTableIfNeeded()
        if !state.currentInlines.isEmpty {
            state.blocks.append(state.currentParagraph)
        }
        return state.blocks
    }

    private func handleFieldScalar(_ scalar: Unicode.Scalar, state: inout BlockBuilderState, report: ConversionIssues) -> Bool {
        if state.skippedDepth > 0 {
            if scalar.value == 0x13 { state.skippedDepth += 1 }
            if scalar.value == 0x15 { state.skippedDepth -= 1 }
            return true
        }
        switch scalar.value {
        case 0x13:
            state.flushRunBuffer()
            guard state.fieldStack.count < min(64, limits.maxXMLDepth) else {
                report.dropped("Field nested beyond the depth limit")
                state.skippedDepth = 1
                return true
            }
            state.fieldStack.append(FieldFrame(previousLink: state.activeLink))
        case 0x14:
            guard state.fieldStack.last?.inInstruction == true else { return true }
            let index = state.fieldStack.count - 1
            state.fieldStack[index].inInstruction = false
            let target = WordField.parseHyperlinkFieldTarget(state.fieldStack[index].instruction)
            state.activeLink = target ?? state.activeLink
        case 0x15:
            state.flushRunBuffer()
            if let frame = state.fieldStack.popLast() { state.activeLink = frame.previousLink }
        default:
            guard state.fieldStack.last?.inInstruction == true else { return false }
            if scalar.value >= 0x20 || scalar.value == 9 {
                state.fieldStack[state.fieldStack.count - 1].instruction.unicodeScalars.append(scalar)
            }
        }
        return true
    }

    private func processContentScalar(
        _ scalar: Unicode.Scalar,
        chars: ArraySlice<UInt16>,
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
                state.cellParagraphs.append(state.currentParagraph)
            } else {
                state.flushTableIfNeeded()
                state.blocks.append(state.currentParagraph)
            }
            state.currentInlines.removeAll()
        case 0x0B:
            state.flushRunBuffer()
            state.currentInlines.append(.lineBreak)
        case 0x0C:
            state.flushRunBuffer()
            state.flushTableIfNeeded()
            state.currentInlines.append(.pageBreak)
            state.blocks.append(state.currentParagraph)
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

    private func handleTableBell(chars: ArraySlice<UInt16>, idx: inout Int, state: inout BlockBuilderState) {
        state.flushRunBuffer()
        if !state.currentInlines.isEmpty || state.cellParagraphs.isEmpty {
            state.cellParagraphs.append(state.currentParagraph)
            state.currentInlines.removeAll()
        }
        state.rowCells.append(WordTableCell(blocks: state.cellParagraphs))
        state.cellParagraphs.removeAll()

        var extraBells = 0
        while idx < chars.endIndex, chars[idx] == 0x07 {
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

    private func peekBelongsToCell(chars: ArraySlice<UInt16>, from start: Int) -> Bool {
        for pos in start ..< min(chars.endIndex, start + 512) {
            let code = chars[pos]
            if code == 0x07 { return true }
            if code == 0x0D || code == 0x0C { return false }
        }
        return false
    }
}

// MARK: - [MS-PPT] PowerPoint 97-2003 Importer

struct PPTBinaryImporter {
    static let maxRecordDepth = 64
    let cfb: CFBContainer
    let limits: SecurityLimits
    var allowMacros: Bool = true

    struct RecordHeader {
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
        ["PowerPoint Document", "PP97_DUALSTORAGE/PowerPoint Document"].contains { path in
            guard let stream = cfb.streamData(atPath: path) else { return false }
            return containsMacros(stream)
        }
    }

    private static func containsMacros(_ stream: Data) -> Bool {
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
        guard depth <= maxRecordDepth else { return }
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

    struct TextBlock: Sendable {
        var textType: UInt32
        var text: String
        var frame: OfficeFrame?
        var tableRows: [[String]]?
        var outlineIndex: Int?
    }

    struct SlideAccumulator: Sendable {
        var persistID: UInt32
        var slideID: UInt32
        var notesID: UInt32 = 0
        var texts: [TextBlock] = []
        var headers: [String]?
        var drawing: Data?
        var hasComments = false
        var hasTransition = false
        var isHidden = false
    }

    struct StreamCollector {
        var hasSounds = false
        var drawingGroup: Data?
        var size: OfficeSize?
        var slideHeaders: [String] = []
        var notesHeaders: [String] = []
        var listSlides: [SlideAccumulator] = []
        var listNotesByID: [UInt32: [TextBlock]] = [:]
        var containerSlides: [SlideAccumulator] = []
        var containerNotesBySlideID: [UInt32: [TextBlock]] = [:]
    }

    func parse() throws(OfficeError) -> Presentation {
        try checkCurrentUserEncryption()
        if !allowMacros && Self.streamContainsVBAMacros(cfb) {
            throw .macrosNotAllowed(
                "Macro-enabled legacy [MS-PPT] presentation blocked (set allowMacros: true to allow)"
            )
        }
        let dual = cfb.streamData(atPath: "PP97_DUALSTORAGE/PowerPoint Document")
        guard let stream = dual ?? cfb.streamData(atPath: "PowerPoint Document"), stream.count >= 8 else {
            throw .damaged("Missing PowerPoint Document stream in [MS-PPT] container")
        }
        // Its slides are in other records, and the text is in this stream.
        if dual == nil, cfb.streamData(atPath: "Text_Content") != nil {
            throw .wrongFileType("PowerPoint 95 files cannot be opened")
        }
        let properties = LegacyCFBHelper.readSummaryProperties(from: cfb)
        var collector = StreamCollector()
        // The full scan always runs: it enforces the encryption checks and is the fallback when the
        // CurrentUser -> UserEditAtom -> PersistDirectory chain is absent or unusable.
        try walkRecords(in: stream[stream.startIndex ..< stream.endIndex], depth: 0, collector: &collector)
        let pictures = PPTPictures(self)
        let slides: [Slide]
        if let live = try assembleFromPersistDirectory(stream: stream, pictures: pictures) {
            slides = live
        } else {
            if collector.hasSounds { pictures.report.dropped("Sounds") }
            pictures.size = collector.size
            try pictures.readStore(collector.drawingGroup)
            slides = try assembleSlides(from: collector, pictures: pictures)
            pictures.report.location = nil
            pictures.report.warn(
                "PPT_PERSIST_DIRECTORY_FALLBACK",
                "The Persist Directory was unavailable. Stream order may include older slide revisions."
            )
        }
        var deck = Presentation(slideSize: pictures.size ?? .widescreen16x9, properties: properties, slides: slides)
        deck.importIssues = pictures.report.issues
        return deck
    }

    private func checkCurrentUserEncryption() throws(OfficeError) {
        guard let cuStream = currentUserStream, cuStream.count >= 16 else {
            return
        }
        if (try BinaryCursor.uint16LE(cuStream, at: 2)) == 0x0FF6,
           (try BinaryCursor.uint32LE(cuStream, at: 12)) == 0xF3D1_C4DF {
            throw .unsupportedEncryption("Legacy PowerPoint 97-2003 encrypted presentation")
        }
    }

    static func readRecordHeader(in slice: Data.SubSequence, pos: inout Int) -> RecordHeader? {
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
        guard depth <= min(Self.maxRecordDepth, limits.maxXMLDepth) else {
            throw .limitExceeded("[MS-PPT] container nesting exceeds limit")
        }
        var pos = slice.startIndex
        while let header = nextRecord(in: slice, pos: &pos) {
            if header.recType == 0x2F14 {
                throw .unsupportedEncryption("Legacy PowerPoint CryptSession10Container encrypted stream")
            }
            if header.recType == 0x0FF5, header.body.count >= 32 {
                var reader = BinaryCursor(header.body)
                try reader.skip(28)
                if (try reader.readUInt32LE()) != 0 {
                    throw .unsupportedEncryption("Legacy PowerPoint UserEditAtom indicates encryption")
                }
                continue
            }
            switch header.recType {
            case 0x07E7:
                collector.hasSounds = true
            case 0x03E9:
                collector.size = PPTPictures.slideSize(header.body)
            case 0x040B:
                collector.drawingGroup = header.body
            case 0x0FD9:
                readDocumentHeaders(header, into: &collector)
            case 0x03F8:
                continue
            case 0x0FF0:
                parseSlideList(instance: header.verAndInst >> 4, payload: header.body, collector: &collector)
            case 0x03EE:
                collector.containerSlides.append(try parseSlideContainer(payload: header.body))
            case 0x03F0:
                try parseNotesContainer(payload: header.body, collector: &collector)
            default:
                if (header.verAndInst & 0x000F) == 0x000F {
                    try walkRecords(in: header.body, depth: depth + 1, collector: &collector)
                }
            }
        }
    }

    func parseSlideList(instance: UInt16, payload: Data.SubSequence, collector: inout StreamCollector) {
        guard instance == 0 || instance == 2 else { return }
        var pos = payload.startIndex
        var current: SlideAccumulator?
        var block: TextBlock?
        var units: [UInt16] = []

        func finishText() {
            guard var text = block else { return }
            text.text = String(decoding: units, as: UTF16.self)
            units.removeAll(keepingCapacity: true)
            if instance == 2 {
                collector.listNotesByID[current?.slideID ?? 0, default: []].append(text)
            } else {
                if current == nil { current = SlideAccumulator(persistID: 0, slideID: 0) }
                current?.texts.append(text)
            }
            block = nil
        }

        while let header = nextRecord(in: payload, pos: &pos) {
            switch header.recType {
            case 0x03F3 where header.body.count >= 16:
                finishText()
                if instance == 0, let finished = current { collector.listSlides.append(finished) }
                var reader = BinaryCursor(header.body)
                let psrRef = (try? reader.readUInt32LE()) ?? 0
                try? reader.skip(8)
                current = SlideAccumulator(persistID: psrRef, slideID: (try? reader.readUInt32LE()) ?? 0)
            case 0x0F9F:
                // Even empty TextHeader atoms occupy an OutlineTextRef index.
                finishText()
                var reader = BinaryCursor(header.body)
                block = TextBlock(textType: (try? reader.readUInt32LE()) ?? 1, text: "", frame: nil)
            case 0x0FA0, 0x0FA8:
                if block == nil { block = TextBlock(textType: instance == 2 ? 2 : 1, text: "", frame: nil) }
                if header.recType == 0x0FA8 {
                    units.append(contentsOf: header.body.lazy.map(UInt16.init))
                } else {
                    let body = header.body
                    for i in stride(from: body.startIndex, to: body.endIndex - 1, by: 2) {
                        units.append(UInt16(body[i]) | (UInt16(body[i + 1]) << 8))
                    }
                }
            default:
                break
            }
        }
        finishText()
        if instance == 0, let finished = current { collector.listSlides.append(finished) }
    }

    private static func textAtom(_ header: RecordHeader) -> String {
        // TextBytesAtom stores the low byte of each UTF-16 code unit.
        header.recType == 0x0FA8 ? LegacyTextCodec.decodeLatin1(header.body) : LegacyTextCodec.decodeUTF16LE(header.body)
    }

    func parseSlideContainer(payload: Data.SubSequence) throws(OfficeError) -> SlideAccumulator {
        var acc = SlideAccumulator(persistID: 0, slideID: 0)
        var pos = payload.startIndex
        while let header = nextRecord(in: payload, pos: &pos) {
            if header.recType == 0x03EF, header.body.count >= 20 {
                var reader = BinaryCursor(header.body)
                try? reader.skip(16)
                acc.notesID = (try? reader.readUInt32LE()) ?? 0
            } else if header.recType == 0x03F9 {
                // SlideShowSlideInfoAtom stores direction and effect before the flags. Speed alone is not an effect.
                if header.body.count >= 10 {
                    let start = header.body.startIndex
                    acc.hasTransition = header.body[start + 9] != 0 || header.body[start + 8] == 1
                    acc.isHidden = header.body.count > 10 && header.body[start + 10] & 0x04 != 0
                }
            } else if header.recType == 0x1388 {
                acc.hasComments = PPTPictures.containsComment(header.body)
            } else if header.recType == 0x0FD9 {
                acc.headers = headersAndFooters(header.body)
            } else if header.recType == 0x040C {
                acc.drawing = header.body
                try extractDrawingTexts(in: header.body, depth: 0, frame: nil, into: &acc.texts)
            }
        }
        return acc
    }

    func parseNotesContainer(payload: Data.SubSequence, collector: inout StreamCollector) throws(OfficeError) {
        var slideIDRef: UInt32 = 0
        var texts: [TextBlock] = []
        var pos = payload.startIndex
        while let header = nextRecord(in: payload, pos: &pos) {
            if header.recType == 0x03F1, header.body.count >= 4 {
                var reader = BinaryCursor(header.body)
                slideIDRef = (try? reader.readUInt32LE()) ?? 0
            } else if header.recType == 0x040C {
                try extractDrawingTexts(in: header.body, depth: 0, frame: nil, into: &texts)
            }
        }
        if !texts.isEmpty { collector.containerNotesBySlideID[slideIDRef, default: []].append(contentsOf: texts) }
    }

    func extractDrawingTexts(
        in slice: Data.SubSequence,
        depth: Int,
        frame: OfficeFrame?,
        inCell: Bool = false,
        into output: inout [TextBlock]
    ) throws(OfficeError) {
        guard depth <= min(Self.maxRecordDepth, limits.maxXMLDepth) else {
            throw .limitExceeded("[MS-PPT] drawing nesting exceeds limit")
        }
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
            case 0x0F9E:
                var reader = BinaryCursor(header.body)
                if let raw = try? reader.readUInt32LE(), let index = Int(exactly: raw) {
                    output.append(TextBlock(textType: activeType, text: "", frame: localFrame, outlineIndex: index))
                }
            case 0x0FA0, 0x0FA8:
                let text = Self.textAtom(header)
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    output.append(TextBlock(textType: activeType, text: text, frame: localFrame))
                }
            case 0xF003:
                if !inCell, let table = try readTable(header.body, depth: depth + 1) {
                    output.append(table)
                } else {
                    try extractDrawingTexts(
                        in: header.body, depth: depth + 1, frame: localFrame, inCell: inCell, into: &output
                    )
                }
            case 0xF004:
                try extractDrawingTexts(in: header.body, depth: depth + 1, frame: nil, inCell: inCell, into: &output)
            default:
                if (header.verAndInst & 0x000F) == 0x000F || header.recType == 0xF00D {
                    try extractDrawingTexts(
                        in: header.body, depth: depth + 1, frame: localFrame, inCell: inCell, into: &output
                    )
                }
            }
        }
    }

    func decodeClientAnchor(_ body: Data.SubSequence) -> OfficeFrame? {
        var reader = BinaryCursor(body)
        if body.count == 8 {
            guard let top = try? reader.readInt16LE(), let left = try? reader.readInt16LE(),
                  let right = try? reader.readInt16LE(), let bottom = try? reader.readInt16LE(),
                  right > left, bottom > top else { return nil }
            return OfficeFrame.pt(
                x: Double(left) / 8.0,
                y: Double(top) / 8.0,
                width: (Double(right) - Double(left)) / 8.0,
                height: (Double(bottom) - Double(top)) / 8.0
            )
        }
        return decodeLongClientAnchor(body)
    }

    private func decodeLongClientAnchor(_ body: Data.SubSequence) -> OfficeFrame? {
        var reader = BinaryCursor(body)
        guard body.count >= 16,
              let top = try? reader.readInt32LE(), let left = try? reader.readInt32LE(),
              let right = try? reader.readInt32LE(), let bottom = try? reader.readInt32LE(),
              right > left, bottom > top else { return nil }
        return OfficeFrame.pt(
            x: Double(left) / 8.0,
            y: Double(top) / 8.0,
            width: (Double(right) - Double(left)) / 8.0,
            height: (Double(bottom) - Double(top)) / 8.0
        )
    }

    private func assembleSlides(from collector: StreamCollector, pictures: PPTPictures) throws(OfficeError) -> [Slide] {
        let count = max(collector.listSlides.count, collector.containerSlides.count)
        guard count <= limits.maxSlideCount else { throw .limitExceeded("Too many slides") }
        var slides: [Slide] = []
        for idx in 0 ..< count {
            let listPart = idx < collector.listSlides.count ? collector.listSlides[idx] : nil
            let contPart = idx < collector.containerSlides.count ? collector.containerSlides[idx] : nil
            let blocks = mergedBlocks(listTexts: listPart?.texts ?? [], drawingTexts: contPart?.texts ?? [])
            let slideID = listPart?.slideID ?? 0
            let notesID = contPart?.notesID ?? 0
            let drawingNotes = collector.containerNotesBySlideID[slideID]
                ?? (notesID != 0 ? collector.containerNotesBySlideID[notesID] : nil) ?? []
            let listNotes = collector.listNotesByID[notesID] ?? collector.listNotesByID[slideID] ?? []
            let notes = mergedBlocks(listTexts: listNotes, drawingTexts: drawingNotes).map(\.text)
            var slide = buildSlide(
                blocks: blocks, rawNotes: notes + collector.notesHeaders, headers: contPart?.headers ?? collector.slideHeaders
            )
            slide.isHidden = contPart?.isHidden ?? false
            try pictures.add(contPart, to: &slide, index: idx)
            slides.append(slide)
        }
        return slides
    }

    /// OutlineTextRefAtom points to a TextHeader in this slide's list. Independent shapes can have identical text.
    func mergedBlocks(listTexts: [TextBlock], drawingTexts: [TextBlock]) -> [TextBlock] {
        var blocks = listTexts
        for item in drawingTexts {
            if let index = item.outlineIndex {
                if listTexts.indices.contains(index) { blocks[index].frame = item.frame }
            } else {
                blocks.append(item)
            }
        }
        return blocks.filter { $0.tableRows != nil || !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    func buildSlide(blocks: [TextBlock], rawNotes: [String], headers: [String]) -> Slide {
        var titleText: String?
        var subtitleText: String?
        var elements: [PageElement] = []
        var boxIdx = 0

        for block in blocks {
            if let rows = block.tableRows {
                let frame = block.frame ?? OfficeFrame.pt(x: 64, y: 120, width: 600, height: 300)
                let table = SlideTable(headers: [], rows: rows, totalWidth: frame.width)
                elements.append(.table(SlideTableElement(table, frame: frame)))
                continue
            }
            let norm = cleanPPTText(block.text)
            guard !norm.isEmpty else { continue }
            if (block.textType == 0 || block.textType == 6) && titleText == nil {
                titleText = norm
            } else if block.textType == 5 && subtitleText == nil {
                subtitleText = norm
            } else {
                let defaultY = min(420.0, 120.0 + Double(boxIdx) * 110.0)
                let frame = block.frame ?? OfficeFrame.pt(x: 64, y: defaultY, width: 832, height: 100)
                elements.append(.textBox(TextBox(makeTextBody(norm, fontSize: 18), frame: frame)))
                boxIdx += 1
            }
        }

        for text in headers where !text.isEmpty && !blocks.contains(where: { $0.text == text }) {
            let frame = OfficeFrame.pt(x: 32, y: 500, width: 640, height: 24)
            elements.append(.textBox(TextBox(makeTextBody(text, fontSize: 12), frame: frame)))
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

    func cleanPPTText(_ raw: String) -> String {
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
