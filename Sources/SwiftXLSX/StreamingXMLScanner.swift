import Foundation
import SwiftOfficeCore

// MARK: - Reading XML in Pieces

struct StreamingSheetContext: Sendable {
    let uses1904DateSystem: Bool
    let sharedStrings: [String]
    let dateFormats: [ParsedFormat?]
    var richErrors: [Int: RichError] = [:]
}

final class ChunkedXMLStreamBuffer {
    private let nextChunk: () throws(OfficeError) -> Data?
    let limits: SecurityLimits
    private(set) var buffer: [UInt8] = []
    var cursor: Int = 0
    private(set) var isEOF: Bool = false
    var xmlDepth: Int = 0
    var xmlNodeCount: Int = 0

    private var maxAttributesPerElement: Int {
        max(256, min(limits.maxXMLNodeCount, 16_384))
    }

    init(limits: SecurityLimits, nextChunk: @escaping () throws(OfficeError) -> Data?) {
        self.limits = limits
        self.nextChunk = nextChunk
        buffer.reserveCapacity(131_072)
    }

    func compactIfNeeded(pinnedIndex: Int? = nil) {
        let floor = pinnedIndex ?? cursor
        guard floor >= 65_536 else { return }
        buffer.removeFirst(floor)
        cursor -= floor
    }

    func pullMore() throws(OfficeError) -> Bool {
        while !isEOF {
            guard let chunk = try nextChunk() else {
                isEOF = true
                return false
            }
            if chunk.isEmpty { continue }
            let projected = buffer.count - cursor + chunk.count
            if projected > limits.maxEntryUncompressedSize {
                throw .limitExceeded(
                    "XML buffered element exceeds maximum uncompressed entry size (\(limits.maxEntryUncompressedSize))"
                )
            }
            buffer.append(contentsOf: chunk)
            return true
        }
        return false
    }

    /// Locates the next `<` at or after `from`, pulling chunks if needed.
    /// When `discardSkippedBytes` is true, unpinned prefix bytes before `<` are discarded immediately.
    func findNextLessThan(from start: Int, discardSkippedBytes: Bool) throws(OfficeError) -> Int? {
        var pos = start
        while true {
            while pos < buffer.count {
                if buffer[pos] == 0x3C {
                    if discardSkippedBytes { cursor = pos }
                    return pos
                }
                pos += 1
            }
            if discardSkippedBytes {
                buffer.removeAll(keepingCapacity: true)
                cursor = 0
                pos = 0
            }
            guard try pullMore() else { return nil }
        }
    }

    struct FramedConstruct {
        enum Kind {
            case special
            case openTag(localRange: Range<Int>, attrStart: Int, afterGt: Int, isSelfClosing: Bool)
            case closeTag(localRange: Range<Int>, afterGt: Int)
        }
        let ltPos: Int
        let afterGt: Int
        let kind: Kind
    }

    /// Frames the XML construct starting at `ltPos` (`buffer[ltPos] == '<'`), pulling chunks if it straddles a chunk boundary,
    /// and validates XML depth, node count, attribute count, and forbidden `<!DOCTYPE` / `<!ENTITY`.
    func frameConstruct(at ltPos: Int) throws(OfficeError) -> FramedConstruct {
        while ltPos + 2 > buffer.count {
            if !(try pullMore()) { break }
        }
        guard ltPos + 1 < buffer.count else {
            return FramedConstruct(ltPos: ltPos, afterGt: buffer.count, kind: .special)
        }

        let second = buffer[ltPos + 1]
        if second == 0x3F {
            let end = try scanUntilSequence(0x3F, 0x3E, from: ltPos + 2)
            return FramedConstruct(ltPos: ltPos, afterGt: end, kind: .special)
        }
        if second == 0x21 {
            while ltPos + 9 > buffer.count {
                if !(try pullMore()) { break }
            }
            if ltPos + 3 < buffer.count, buffer[ltPos + 2] == 0x2D, buffer[ltPos + 3] == 0x2D {
                let end = try scanUntilTriple(0x2D, 0x2D, 0x3E, from: ltPos + 4)
                return FramedConstruct(ltPos: ltPos, afterGt: end, kind: .special)
            }
            if ltPos + 8 < buffer.count,
               buffer[ltPos + 2] == 0x5B, buffer[ltPos + 3] == 0x43, buffer[ltPos + 4] == 0x44,
               buffer[ltPos + 5] == 0x41, buffer[ltPos + 6] == 0x54, buffer[ltPos + 7] == 0x41,
               buffer[ltPos + 8] == 0x5B {
                let end = try scanUntilTriple(0x5D, 0x5D, 0x3E, from: ltPos + 9)
                return FramedConstruct(ltPos: ltPos, afterGt: end, kind: .special)
            }
            throw .limitExceeded("DOCTYPE and ENTITY declarations are forbidden in Office XML")
        }

        if second == 0x2F {
            let (localRange, afterName) = try scanLocalTagName(from: ltPos + 2)
            let afterGt = try scanCloseTagEnd(from: afterName)
            if xmlDepth > 0 { xmlDepth -= 1 }
            return FramedConstruct(
                ltPos: ltPos,
                afterGt: afterGt,
                kind: .closeTag(localRange: localRange, afterGt: afterGt)
            )
        }

        xmlNodeCount += 1
        if limits.maxXMLNodeCount > 0 && xmlNodeCount > limits.maxXMLNodeCount {
            throw .limitExceeded("XML node count exceeds limit (\(limits.maxXMLNodeCount))")
        }

        let (localRange, afterName) = try scanLocalTagName(from: ltPos + 1)
        let (isSelfClosing, afterGt) = try scanOpenTagHeaderEnd(from: afterName)
        if !isSelfClosing {
            xmlDepth += 1
            if limits.maxXMLDepth > 0 && xmlDepth > limits.maxXMLDepth {
                throw .limitExceeded("XML nesting depth exceeds limit (\(limits.maxXMLDepth))")
            }
        }
        return FramedConstruct(
            ltPos: ltPos,
            afterGt: afterGt,
            kind: .openTag(
                localRange: localRange,
                attrStart: afterName,
                afterGt: afterGt,
                isSelfClosing: isSelfClosing
            )
        )
    }

    private func scanUntilSequence(_ b0: UInt8, _ b1: UInt8, from start: Int) throws(OfficeError) -> Int {
        var pos = start
        while true {
            while pos + 1 < buffer.count {
                if buffer[pos] == b0 && buffer[pos + 1] == b1 {
                    return pos + 2
                }
                pos += 1
            }
            if !(try pullMore()) { return buffer.count }
        }
    }

    private func scanUntilTriple(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, from start: Int) throws(OfficeError) -> Int {
        var pos = start
        while true {
            while pos + 2 < buffer.count {
                if buffer[pos] == b0 && buffer[pos + 1] == b1 && buffer[pos + 2] == b2 {
                    return pos + 3
                }
                pos += 1
            }
            if !(try pullMore()) { return buffer.count }
        }
    }

    private func scanLocalTagName(from start: Int) throws(OfficeError) -> (Range<Int>, Int) {
        var pos = start
        var localStart = start
        while true {
            while pos < buffer.count {
                let byte = buffer[pos]
                if WorksheetByteScannerPrimitives.isXMLWhitespace(byte) || byte == 0x3E || byte == 0x2F {
                    return (localStart..<pos, pos)
                }
                if byte == 0x3A {
                    localStart = pos + 1
                }
                pos += 1
            }
            if !(try pullMore()) { return (localStart..<pos, pos) }
        }
    }

    private func scanCloseTagEnd(from start: Int) throws(OfficeError) -> Int {
        var pos = start
        while true {
            while pos < buffer.count {
                if buffer[pos] == 0x3E { return pos + 1 }
                pos += 1
            }
            if !(try pullMore()) { return buffer.count }
        }
    }

    private func scanOpenTagHeaderEnd(from start: Int) throws(OfficeError) -> (Bool, Int) {
        var pos = start
        var activeQuote: UInt8 = 0
        var prevNonSpace: UInt8 = 0
        var attrEqualsCount = 0
        let attrLimit = maxAttributesPerElement

        while true {
            while pos < buffer.count {
                let byte = buffer[pos]
                if activeQuote != 0 {
                    if byte == activeQuote { activeQuote = 0 }
                } else if byte == 0x22 || byte == 0x27 {
                    activeQuote = byte
                    prevNonSpace = byte
                } else if byte == 0x3D {
                    attrEqualsCount += 1
                    if attrEqualsCount > attrLimit {
                        throw .limitExceeded("XML attribute count exceeds limit (\(attrLimit))")
                    }
                    prevNonSpace = byte
                } else if byte == 0x3E {
                    return (prevNonSpace == 0x2F, pos + 1)
                } else if !WorksheetByteScannerPrimitives.isXMLWhitespace(byte) {
                    prevNonSpace = byte
                }
                pos += 1
            }
            if !(try pullMore()) { return (false, buffer.count) }
        }
    }

    func tagEquals(_ range: Range<Int>, _ ascii: StaticString) -> Bool {
        buffer.withUnsafeBufferPointer { ptr in
            WorksheetByteScannerPrimitives.sliceEqualsASCII(ptr, range: range, ascii: ascii)
        }
    }
}

// MARK: - Incremental 64 KB SharedStrings (<sst>) Scanner

enum IncrementalSharedStringsScanner {
    static func scan(
        limits: SecurityLimits,
        nextChunk: @escaping () throws(OfficeError) -> Data?
    ) throws(OfficeError) -> [String] {
        let stream = ChunkedXMLStreamBuffer(limits: limits, nextChunk: nextChunk)
        var strings: [String] = []

        while true {
            stream.compactIfNeeded()
            guard let ltPos = try stream.findNextLessThan(from: stream.cursor, discardSkippedBytes: true) else {
                break
            }
            let construct = try stream.frameConstruct(at: ltPos)
            switch construct.kind {
            case .openTag(let localRange, _, let afterGt, let isSelfClosing):
                // Some early producers name the items <sstItem>.
                if stream.tagEquals(localRange, "si") || stream.tagEquals(localRange, "sstItem") {
                    // Earlier items are already discarded, so the node limit bounds one item, start tag included.
                    stream.xmlNodeCount = 1
                    defer { stream.xmlNodeCount = 0 }
                    if isSelfClosing {
                        strings.append("")
                        stream.cursor = afterGt
                    } else {
                        let siStart = ltPos
                        let siDepth = stream.xmlDepth
                        var scanPos = afterGt
                        var siEnd = afterGt
                        while let innerLt = try stream.findNextLessThan(from: scanPos, discardSkippedBytes: false) {
                            let inner = try stream.frameConstruct(at: innerLt)
                            scanPos = inner.afterGt
                            if case .closeTag(let closeRange, let closeAfterGt) = inner.kind,
                               stream.xmlDepth < siDepth,
                               stream.tagEquals(closeRange, "si") || stream.tagEquals(closeRange, "sstItem") {
                                siEnd = closeAfterGt
                                break
                            }
                        }
                        let decoded = stream.buffer.withUnsafeBufferPointer { ptr in
                            WorksheetByteScannerPrimitives.extractSharedStringItemText(
                                ptr,
                                from: afterGt,
                                limit: siEnd
                            )
                        }
                        _ = siStart
                        strings.append(decoded)
                        stream.cursor = siEnd
                    }
                } else {
                    stream.cursor = afterGt
                }
            case .closeTag, .special:
                stream.cursor = construct.afterGt
            }
        }
        return strings
    }
}

// MARK: - Pull-Based Incremental 64 KB Worksheet (<row>) Scanner

final class IncrementalWorksheetRowScanner {
    private let stream: ChunkedXMLStreamBuffer
    private let context: StreamingSheetContext
    private let reopenPuller: (() throws(OfficeError) -> (() throws(OfficeError) -> Data?))?
    private var enteredSheetData = false
    private var finishedSheetData = false
    private var didPreScanSharedMasters = false
    private var lastRowIndex = 0
    private var sharedFormulas: [Int: (base: CellAddress, formula: String)] = [:]

    init(
        context: StreamingSheetContext,
        limits: SecurityLimits,
        nextChunk: @escaping () throws(OfficeError) -> Data?,
        reopenPuller: (() throws(OfficeError) -> (() throws(OfficeError) -> Data?))? = nil
    ) {
        self.context = context
        self.stream = ChunkedXMLStreamBuffer(limits: limits, nextChunk: nextChunk)
        self.reopenPuller = reopenPuller
    }

    func nextRow() throws(OfficeError) -> StreamingRow? {
        if finishedSheetData { return nil }

        if !enteredSheetData {
            guard try advanceToSheetDataBody() else {
                finishedSheetData = true
                return nil
            }
            enteredSheetData = true
        }

        while !finishedSheetData {
            stream.compactIfNeeded()
            guard let ltPos = try stream.findNextLessThan(from: stream.cursor, discardSkippedBytes: true) else {
                finishedSheetData = true
                return nil
            }
            let construct = try stream.frameConstruct(at: ltPos)
            switch construct.kind {
            case .special:
                stream.cursor = construct.afterGt

            case .closeTag(let closeRange, let afterGt):
                stream.cursor = afterGt
                if stream.tagEquals(closeRange, "sheetData") {
                    finishedSheetData = true
                    return nil
                }

            case .openTag(let localRange, _, let afterGt, let isSelfClosing):
                guard stream.tagEquals(localRange, "row") else {
                    stream.cursor = afterGt
                    continue
                }
                // Earlier rows are already discarded, so the node limit bounds one row, start tag included.
                stream.xmlNodeCount = 1
                defer { stream.xmlNodeCount = 0 }
                let attrStartRel = localRange.upperBound
                if isSelfClosing {
                    let row = stream.buffer.withUnsafeBufferPointer { ptr in
                        WorksheetByteScannerPrimitives.parseSelfClosingRow(
                            ptr,
                            attrStart: attrStartRel,
                            limit: afterGt,
                            fallbackRowIndex: lastRowIndex + 1
                        )
                    }
                    lastRowIndex = row.rowIndex
                    stream.cursor = afterGt
                    return row
                }

                let rowDepth = stream.xmlDepth
                var scanPos = afterGt
                var rowEnd = afterGt
                while let innerLt = try stream.findNextLessThan(from: scanPos, discardSkippedBytes: false) {
                    let inner = try stream.frameConstruct(at: innerLt)
                    scanPos = inner.afterGt
                    if case .closeTag(let closeRange, let closeAfterGt) = inner.kind,
                       stream.xmlDepth < rowDepth,
                       stream.tagEquals(closeRange, "row") {
                        rowEnd = closeAfterGt
                        break
                    }
                }

                var unresolved = false
                var parsedRow = try stream.buffer.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(OfficeError) in
                    try WorksheetByteScannerPrimitives.parseRowSlice(
                        raw.bindMemory(to: UInt8.self),
                        attrStart: attrStartRel,
                        bodyStart: afterGt,
                        limit: rowEnd,
                        fallbackRowIndex: lastRowIndex + 1,
                        context: context,
                        sharedFormulas: &sharedFormulas,
                        hadUnresolvedShared: &unresolved
                    )
                }
                if unresolved {
                    try preScanAllSharedMastersIfNeeded()
                    var retryUnresolved = false
                    parsedRow = try stream.buffer.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(OfficeError) in
                        try WorksheetByteScannerPrimitives.parseRowSlice(
                            raw.bindMemory(to: UInt8.self),
                            attrStart: attrStartRel,
                            bodyStart: afterGt,
                            limit: rowEnd,
                            fallbackRowIndex: lastRowIndex + 1,
                            context: context,
                            sharedFormulas: &sharedFormulas,
                            hadUnresolvedShared: &retryUnresolved
                        )
                    }
                }
                lastRowIndex = parsedRow.rowIndex
                stream.cursor = rowEnd
                return parsedRow
            }
        }
        return nil
    }

    private func preScanAllSharedMastersIfNeeded() throws(OfficeError) {
        guard !didPreScanSharedMasters, let reopen = reopenPuller else { return }
        didPreScanSharedMasters = true
        let secondPuller = try reopen()
        let masterScanner = IncrementalWorksheetRowScanner(
            context: context,
            limits: stream.limits,
            nextChunk: secondPuller,
            reopenPuller: nil
        )
        while try masterScanner.nextRow() != nil {}
        for (si, master) in masterScanner.sharedFormulas {
            sharedFormulas[si] = master
        }
    }

    private func advanceToSheetDataBody() throws(OfficeError) -> Bool {
        while true {
            stream.compactIfNeeded()
            guard let ltPos = try stream.findNextLessThan(from: stream.cursor, discardSkippedBytes: true) else {
                return false
            }
            let construct = try stream.frameConstruct(at: ltPos)
            stream.cursor = construct.afterGt
            if case .openTag(let localRange, _, _, let isSelfClosing) = construct.kind,
               stream.tagEquals(localRange, "sheetData") {
                return !isSelfClosing
            }
        }
    }
}

// MARK: - UTF-8 Byte Slice Row, Cell and Rich-Text Primitives

enum WorksheetByteScannerPrimitives {
    private enum RawCellTypeTag: Sendable {
        case number, sharedString, inlineString, formulaString, boolean, error, isoDate
    }

    private struct ParsedCellHeader: Sendable {
        var row: Int
        var column: Int
        var cellType: RawCellTypeTag
        var styleIndex: Int?
        /// The attribute `cm`, which Excel only uses for dynamic arrays.
        var hasMetadata = false
        var valueMetadata: Int?
        var isSelfClosing: Bool
    }

    private struct ScannedCellChildren: Sendable {
        var rawValue: String?
        var formula: String?
        var isSharedFormula: Bool
        var sharedFormulaIndex: Int?
        /// For `t="array"` and `t="dataTable"`.
        var arrayAttributes: [XMLAttribute] = []
        var inlineText: String?
        var nextCursor: Int
    }

    static func parseSelfClosingRow(
        _ bytes: UnsafeBufferPointer<UInt8>,
        attrStart: Int,
        limit: Int,
        fallbackRowIndex: Int
    ) -> StreamingRow {
        var rowIndex = fallbackRowIndex
        _ = scanAttributes(bytes, from: attrStart, limit: limit) { nameRange, valRange in
            if sliceEqualsASCII(bytes, range: nameRange, ascii: "r"),
               let parsedRow = XMLByteSliceDecoder.parsePositiveInt(bytes, range: valRange) {
                rowIndex = parsedRow
            }
        }
        return StreamingRow(rowIndex: rowIndex, cells: [])
    }

    static func parseRowSlice(
        _ bytes: UnsafeBufferPointer<UInt8>,
        attrStart: Int,
        bodyStart: Int,
        limit: Int,
        fallbackRowIndex: Int,
        context: StreamingSheetContext,
        sharedFormulas: inout [Int: (base: CellAddress, formula: String)],
        hadUnresolvedShared: inout Bool
    ) throws(OfficeError) -> StreamingRow {
        var rowIndex = fallbackRowIndex
        var rawRowStyle: Int?
        var customFormatExplicitFalse = false

        _ = scanAttributes(bytes, from: attrStart, limit: bodyStart) { nameRange, valRange in
            if sliceEqualsASCII(bytes, range: nameRange, ascii: "r"),
               let parsedRow = XMLByteSliceDecoder.parsePositiveInt(bytes, range: valRange) {
                rowIndex = parsedRow
            } else if sliceEqualsASCII(bytes, range: nameRange, ascii: "s") {
                rawRowStyle = XMLByteSliceDecoder.parseNonNegativeInt(bytes, range: valRange)
            } else if sliceEqualsASCII(bytes, range: nameRange, ascii: "customFormat") {
                if sliceEqualsASCII(bytes, range: valRange, ascii: "0") ||
                   sliceEqualsASCII(bytes, range: valRange, ascii: "false") {
                    customFormatExplicitFalse = true
                }
            }
        }

        let inheritedRowStyle = customFormatExplicitFalse ? nil : rawRowStyle
        var cells: [StreamingCell] = []
        var cursor = bodyStart
        var lastColumn = 0

        while cursor < limit {
            guard let ltPos = findByte(0x3C, in: bytes, from: cursor, limit: limit) else { break }
            if let skipped = skipSpecialConstruct(bytes, at: ltPos, limit: limit) {
                cursor = skipped
                continue
            }
            if ltPos + 1 < limit, bytes[ltPos + 1] == 0x2F {
                let closeTag = parseLocalTagSlice(bytes, from: ltPos + 2, limit: limit)
                cursor = findTagEnd(bytes, from: closeTag.afterName, limit: limit)
                if sliceEqualsASCII(bytes, range: closeTag.range, ascii: "row") { break }
                continue
            }
            let tag = parseLocalTagSlice(bytes, from: ltPos + 1, limit: limit)
            if sliceEqualsASCII(bytes, range: tag.range, ascii: "c") {
                let outcome = try parseCellElement(
                    bytes,
                    attrStart: tag.afterName,
                    limit: limit,
                    rowIndex: rowIndex,
                    fallbackColumn: lastColumn + 1,
                    inheritedRowStyle: inheritedRowStyle,
                    context: context,
                    sharedFormulas: &sharedFormulas,
                    hadUnresolvedShared: &hadUnresolvedShared
                )
                lastColumn = outcome.resolvedColumn
                cursor = outcome.nextCursor
                if let entry = outcome.entry {
                    cells.append(entry)
                }
            } else {
                cursor = findTagEnd(bytes, from: tag.afterName, limit: limit)
            }
        }
        return StreamingRow(rowIndex: rowIndex, cells: cells)
    }

    private static func parseCellElement(
        _ bytes: UnsafeBufferPointer<UInt8>,
        attrStart: Int,
        limit: Int,
        rowIndex: Int,
        fallbackColumn: Int,
        inheritedRowStyle: Int?,
        context: StreamingSheetContext,
        sharedFormulas: inout [Int: (base: CellAddress, formula: String)],
        hadUnresolvedShared: inout Bool
    ) throws(OfficeError) -> (resolvedColumn: Int, entry: StreamingCell?, nextCursor: Int) {
        var header = ParsedCellHeader(
            row: rowIndex,
            column: fallbackColumn,
            cellType: .number,
            styleIndex: nil,
            isSelfClosing: false
        )
        let headerEnd = scanAttributes(bytes, from: attrStart, limit: limit) { nameRange, valRange in
            if sliceEqualsASCII(bytes, range: nameRange, ascii: "r") {
                if let coords = XMLByteSliceDecoder.parseA1Coordinates(bytes, range: valRange) {
                    header.column = coords.column
                    if let r = coords.row { header.row = r }
                }
            } else if sliceEqualsASCII(bytes, range: nameRange, ascii: "t") {
                header.cellType = parseCellTypeAttribute(bytes, range: valRange)
            } else if sliceEqualsASCII(bytes, range: nameRange, ascii: "s") {
                header.styleIndex = XMLByteSliceDecoder.parseNonNegativeInt(bytes, range: valRange)
            } else if sliceEqualsASCII(bytes, range: nameRange, ascii: "vm") {
                header.valueMetadata = XMLByteSliceDecoder.parseNonNegativeInt(bytes, range: valRange)
            } else if sliceEqualsASCII(bytes, range: nameRange, ascii: "cm") {
                header.hasMetadata = (XMLByteSliceDecoder.parseNonNegativeInt(bytes, range: valRange) ?? 0) > 0
            }
        }
        if header.styleIndex == nil {
            header.styleIndex = inheritedRowStyle
        }
        header.isSelfClosing = headerEnd.isSelfClosing
        if header.isSelfClosing {
            return (header.column, nil, headerEnd.afterGt)
        }

        var children = scanCellChildren(bytes, from: headerEnd.afterGt, limit: limit)
        if let rawFormula = children.formula {
            let cleaned = ExcelNameNormalizer.stripXMLQualification(rawFormula)
            children.formula = cleaned
            if children.isSharedFormula,
               let si = children.sharedFormulaIndex,
               (1...CellAddress.maxRow).contains(header.row),
               (1...CellAddress.maxColumn).contains(header.column) {
                let baseAddr = CellAddress(uncheckedRow: header.row, column: header.column)
                sharedFormulas[si] = (base: baseAddr, formula: cleaned)
            }
        } else if children.isSharedFormula,
                  let si = children.sharedFormulaIndex,
                  (1...CellAddress.maxRow).contains(header.row),
                  (1...CellAddress.maxColumn).contains(header.column) {
            if let master = sharedFormulas[si] {
                let targetAddr = CellAddress(uncheckedRow: header.row, column: header.column)
                children.formula = SpreadsheetXML.shiftSharedFormula(master.formula, from: master.base, to: targetAddr)
            } else {
                hadUnresolvedShared = true
            }
        }

        let materialized = try materializeCellEntry(header: header, children: children, context: context)
        return (header.column, materialized, children.nextCursor)
    }

    private static func parseCellTypeAttribute(
        _ bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>
    ) -> RawCellTypeTag {
        if sliceEqualsASCII(bytes, range: range, ascii: "s") { return .sharedString }
        if sliceEqualsASCII(bytes, range: range, ascii: "inlineStr") { return .inlineString }
        if sliceEqualsASCII(bytes, range: range, ascii: "str") { return .formulaString }
        if sliceEqualsASCII(bytes, range: range, ascii: "b") { return .boolean }
        if sliceEqualsASCII(bytes, range: range, ascii: "e") { return .error }
        if sliceEqualsASCII(bytes, range: range, ascii: "d") { return .isoDate }
        return .number
    }

    private static func scanCellChildren(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        limit: Int
    ) -> ScannedCellChildren {
        var result = ScannedCellChildren(
            rawValue: nil,
            formula: nil,
            isSharedFormula: false,
            sharedFormulaIndex: nil,
            inlineText: nil,
            nextCursor: start
        )
        var cursor = start

        while cursor < limit {
            guard let ltPos = findByte(0x3C, in: bytes, from: cursor, limit: limit) else {
                result.nextCursor = limit
                return result
            }
            if let skipped = skipSpecialConstruct(bytes, at: ltPos, limit: limit) {
                cursor = skipped
                continue
            }
            if ltPos + 1 < limit, bytes[ltPos + 1] == 0x2F {
                let closeTag = parseLocalTagSlice(bytes, from: ltPos + 2, limit: limit)
                cursor = findTagEnd(bytes, from: closeTag.afterName, limit: limit)
                if sliceEqualsASCII(bytes, range: closeTag.range, ascii: "c") {
                    result.nextCursor = cursor
                    return result
                }
                continue
            }

            let childTag = parseLocalTagSlice(bytes, from: ltPos + 1, limit: limit)
            if sliceEqualsASCII(bytes, range: childTag.range, ascii: "f") {
                var isShared = false
                var sharedIdx: Int?
                var attributes: [XMLAttribute] = []
                let fHeader = scanAttributes(bytes, from: childTag.afterName, limit: limit) { nameRange, valRange in
                    if attributes.count < 16 {
                        attributes.append(XMLAttribute(
                            XMLByteSliceDecoder.decodeEntities(bytes, range: nameRange, unescapeXString: false),
                            XMLByteSliceDecoder.decodeEntities(bytes, range: valRange, unescapeXString: false)
                        ))
                    }
                    if sliceEqualsASCII(bytes, range: nameRange, ascii: "t"),
                       sliceEqualsASCII(bytes, range: valRange, ascii: "shared") {
                        isShared = true
                    } else if sliceEqualsASCII(bytes, range: nameRange, ascii: "si") {
                        sharedIdx = XMLByteSliceDecoder.parseNonNegativeInt(bytes, range: valRange)
                    }
                }
                result.isSharedFormula = isShared
                if ["array", "dataTable"].contains(attributes.first { $0.name == "t" }?.value) { result.arrayAttributes = attributes }
                result.sharedFormulaIndex = sharedIdx
                if fHeader.isSelfClosing {
                    cursor = fHeader.afterGt
                } else {
                    let textEnd = scanSimpleElementText(bytes, from: fHeader.afterGt, closeAscii: "f", limit: limit)
                    if !textEnd.textRange.isEmpty {
                        result.formula = XMLByteSliceDecoder.decodeEntities(
                            bytes,
                            range: textEnd.textRange,
                            unescapeXString: false
                        )
                    }
                    cursor = textEnd.nextCursor
                }
                continue
            }

            let headerEnd = scanTagHeaderEnd(bytes, from: childTag.afterName, limit: limit)
            if headerEnd.isSelfClosing {
                cursor = headerEnd.afterGt
                continue
            }
            if sliceEqualsASCII(bytes, range: childTag.range, ascii: "v") {
                let textEnd = scanSimpleElementText(bytes, from: headerEnd.afterGt, closeAscii: "v", limit: limit)
                result.rawValue = XMLByteSliceDecoder.decodeEntities(
                    bytes,
                    range: textEnd.textRange,
                    unescapeXString: true
                )
                cursor = textEnd.nextCursor
            } else if sliceEqualsASCII(bytes, range: childTag.range, ascii: "is") {
                var assembled = ""
                cursor = scanInlineStringContainer(bytes, from: headerEnd.afterGt, limit: limit, into: &assembled)
                result.inlineText = assembled
            } else {
                cursor = skipElementSubtree(bytes, from: headerEnd.afterGt, limit: limit)
            }
        }
        result.nextCursor = limit
        return result
    }

    private static func materializeCellEntry(
        header: ParsedCellHeader,
        children: ScannedCellChildren,
        context: StreamingSheetContext
    ) throws(OfficeError) -> StreamingCell? {
        let value = try resolveCellValue(header: header, children: children, context: context)
        guard value != nil || children.formula != nil || !children.arrayAttributes.isEmpty else { return nil }
        var cell = StreamingCell(column: header.column, value: value ?? .blank, formula: children.formula)
        if children.formula != nil { cell.isDynamic = header.hasMetadata }
        if !children.arrayAttributes.isEmpty, (1...CellAddress.maxRow).contains(header.row),
           (1...CellAddress.maxColumn).contains(header.column) {
            let address = CellAddress(uncheckedRow: header.row, column: header.column)
            cell.array = StreamingArray(address: address, attributes: children.arrayAttributes)
        }
        return cell
    }

    private static func resolveCellValue(
        header: ParsedCellHeader,
        children: ScannedCellChildren,
        context: StreamingSheetContext
    ) throws(OfficeError) -> CellValue? {
        switch header.cellType {
        case .inlineString:
            return (children.inlineText ?? children.rawValue).map(CellValue.text)
        case .sharedString:
            let raw = (children.rawValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            guard let sstIndex = Int(raw), context.sharedStrings.indices.contains(sstIndex) else {
                throw .invalidCell("\(CellAddress(uncheckedRow: header.row, column: header.column))")
            }
            return .text(context.sharedStrings[sstIndex])
        case .formulaString:
            return children.rawValue.map(CellValue.text)
        case .boolean:
            guard let raw = children.rawValue else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return .boolean(trimmed == "1" || trimmed.lowercased() == "true")
        case .error:
            if let vm = header.valueMetadata, let record = context.richErrors[vm] { return .error(record.error) }
            return children.rawValue.map({ .error(ExcelError(cellText: $0)) })
        case .isoDate:
            guard let raw = children.rawValue else { return nil }
            if let parsedDate = StreamingDateCodec.parseISO8601(
                raw.trimmingCharacters(in: .whitespacesAndNewlines)
            ) {
                return .date(parsedDate)
            }
            return .text(raw)
        case .number:
            guard let raw = children.rawValue else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let numeric = Double(trimmed), numeric.isFinite else {
                return trimmed.isEmpty ? nil : .text(raw)
            }
            if let styleIdx = header.styleIndex,
               context.dateFormats.indices.contains(styleIdx),
               context.dateFormats[styleIdx]?.isCalendarDate(numeric) == true,
               let date = SpreadsheetFormat.date(numeric, epoch1904: context.uses1904DateSystem) {
                return .date(date)
            }
            return .number(numeric)
        }
    }

    /// Extracts display text from `<si>...</si>` or `<is>...</is>`, strictly excluding `<rPh>...</rPh>` phonetic runs.
    static func extractSharedStringItemText(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        limit: Int
    ) -> String {
        var out = ""
        _ = scanRichTextChildren(bytes, from: start, limit: limit, closeTagAscii: "si", into: &out)
        return out
    }

    static func scanInlineStringContainer(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        limit: Int,
        into output: inout String
    ) -> Int {
        scanRichTextChildren(bytes, from: start, limit: limit, closeTagAscii: "is", into: &output)
    }

    private static func scanRichTextChildren(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        limit: Int,
        closeTagAscii: StaticString,
        into output: inout String
    ) -> Int {
        var cursor = start
        while cursor < limit {
            guard let ltPos = findByte(0x3C, in: bytes, from: cursor, limit: limit) else { return limit }
            if let skipped = skipSpecialConstruct(bytes, at: ltPos, limit: limit) {
                cursor = skipped
                continue
            }
            if ltPos + 1 < limit, bytes[ltPos + 1] == 0x2F {
                let closeTag = parseLocalTagSlice(bytes, from: ltPos + 2, limit: limit)
                cursor = findTagEnd(bytes, from: closeTag.afterName, limit: limit)
                if sliceEqualsASCII(bytes, range: closeTag.range, ascii: closeTagAscii) {
                    return cursor
                }
                continue
            }
            let tag = parseLocalTagSlice(bytes, from: ltPos + 1, limit: limit)
            let headerEnd = scanTagHeaderEnd(bytes, from: tag.afterName, limit: limit)
            if headerEnd.isSelfClosing {
                cursor = headerEnd.afterGt
                continue
            }
            if sliceEqualsASCII(bytes, range: tag.range, ascii: "rPh") {
                cursor = skipElementSubtree(bytes, from: headerEnd.afterGt, limit: limit)
            } else if sliceEqualsASCII(bytes, range: tag.range, ascii: "t") {
                let textOutcome = scanSimpleElementText(bytes, from: headerEnd.afterGt, closeAscii: "t", limit: limit)
                output.append(
                    XMLByteSliceDecoder.decodeEntities(
                        bytes,
                        range: textOutcome.textRange,
                        unescapeXString: true
                    )
                )
                cursor = textOutcome.nextCursor
            } else if sliceEqualsASCII(bytes, range: tag.range, ascii: "r") {
                cursor = scanRichTextChildren(bytes, from: headerEnd.afterGt, limit: limit, closeTagAscii: "r", into: &output)
            } else {
                cursor = skipElementSubtree(bytes, from: headerEnd.afterGt, limit: limit)
            }
        }
        return limit
    }
}
