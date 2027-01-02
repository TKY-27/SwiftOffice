import Foundation
import SwiftOfficeCore

// MARK: - Reading XML in Pieces

struct StreamingSheetContext: Sendable {
    let uses1904DateSystem: Bool
    let sharedStrings: [String]
    let dateFormats: [ParsedFormat?]
    var richErrors: [Int: RichError] = [:]
    var dynamicArrayCMIndices: Set<Int> = []
}

final class ChunkedXMLStreamBuffer {
    private let nextChunk: () throws(OfficeError) -> Data?
    let limits: SecurityLimits
    private(set) var buffer: [UInt8] = []
    var cursor: Int = 0
    private(set) var isEOF: Bool = false
    private let rootName: String
    private var seenRoot = false
    private var openTags: [String] = []
    var xmlDepth: Int { openTags.count }
    var xmlNodeCount: Int = 0

    private var maxAttributesPerElement: Int {
        max(256, min(limits.maxXMLNodeCount, 16_384))
    }

    init(root: String, limits: SecurityLimits, nextChunk: @escaping () throws(OfficeError) -> Data?) {
        rootName = root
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
        if !seenRoot, xmlNodeCount == 0, cursor == 0, buffer.isEmpty {
            while buffer.count < 3, try pullMore() {}
            if buffer.starts(with: [0xEF, 0xBB, 0xBF]) { pos = 3 }
        }
        while true {
            while pos < buffer.count {
                if buffer[pos] == 0x3C {
                    if discardSkippedBytes { cursor = pos }
                    return pos
                }
                if xmlDepth == 0, !WorksheetByteScannerPrimitives.isXMLWhitespace(buffer[pos]) {
                    throw .damaged("Text outside the XML root", part: rootName)
                }
                pos += 1
            }
            if discardSkippedBytes {
                buffer.removeAll(keepingCapacity: true)
                cursor = 0
                pos = 0
            }
            guard try pullMore() else {
                guard seenRoot, openTags.isEmpty else { throw .damaged("Incomplete XML document", part: rootName) }
                return nil
            }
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
            throw .damaged("Unterminated XML tag", part: rootName)
        }

        let second = buffer[ltPos + 1]
        if second == 0x3F {
            let end = try scanUntilSequence(0x3F, 0x3E, from: ltPos + 2)
            if xmlDepth == 0 {
                try buffer.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(OfficeError) in
                    let bytes = raw.bindMemory(to: UInt8.self)
                    try XMLTreeParser.validateUTF8Declaration(UnsafeBufferPointer(rebasing: bytes[ltPos..<end]), limits: limits)
                }
            }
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
                guard xmlDepth > 0 else { throw .damaged("CDATA outside the XML root", part: rootName) }
                let end = try scanUntilTriple(0x5D, 0x5D, 0x3E, from: ltPos + 9)
                return FramedConstruct(ltPos: ltPos, afterGt: end, kind: .special)
            }
            throw .limitExceeded("DOCTYPE and ENTITY declarations are forbidden in Office XML")
        }

        if second == 0x2F {
            let (localRange, afterName) = try scanLocalTagName(from: ltPos + 2)
            let afterGt = try scanCloseTagEnd(from: afterName)
            guard let name = openTags.popLast(), name.utf8.elementsEqual(buffer[(ltPos + 2)..<afterName]) else {
                throw .damaged("Mismatched XML closing tag", part: rootName)
            }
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
        if xmlDepth == 0 {
            guard !seenRoot, rootName.utf8.elementsEqual(buffer[localRange]) else {
                throw .damaged("Unexpected XML root", part: rootName)
            }
            seenRoot = true
        }
        if !isSelfClosing {
            openTags.append(String(decoding: buffer[(ltPos + 1)..<afterName], as: UTF8.self))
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
            if !(try pullMore()) { throw .damaged("Unterminated XML construct", part: rootName) }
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
            if !(try pullMore()) { throw .damaged("Unterminated XML construct", part: rootName) }
        }
    }

    private func scanLocalTagName(from start: Int) throws(OfficeError) -> (Range<Int>, Int) {
        var pos = start
        var localStart = start
        while true {
            while pos < buffer.count {
                let byte = buffer[pos]
                if WorksheetByteScannerPrimitives.isXMLWhitespace(byte) || byte == 0x3E || byte == 0x2F {
                    guard pos > localStart else { throw .damaged("Missing XML tag name", part: rootName) }
                    return (localStart..<pos, pos)
                }
                if byte == 0x3A, pos > start, localStart == start {
                    localStart = pos + 1
                } else if !Self.isNameByte(byte, first: pos == localStart) {
                    throw .damaged("Invalid XML tag name", part: rootName)
                }
                pos += 1
            }
            if !(try pullMore()) { throw .damaged("Unterminated XML tag", part: rootName) }
        }
    }

    private func scanCloseTagEnd(from start: Int) throws(OfficeError) -> Int {
        var pos = start
        while true {
            while pos < buffer.count {
                if buffer[pos] == 0x3E { return pos + 1 }
                guard WorksheetByteScannerPrimitives.isXMLWhitespace(buffer[pos]) else {
                    throw .damaged("Invalid XML closing tag", part: rootName)
                }
                pos += 1
            }
            if !(try pullMore()) { throw .damaged("Unterminated XML construct", part: rootName) }
        }
    }

    private static func isNameByte(_ byte: UInt8, first: Bool) -> Bool {
        switch byte {
        case 65...90, 97...122, 95, 128...255: true
        case 45, 46, 48...57: !first
        default: false
        }
    }

    private func scanOpenTagHeaderEnd(from start: Int) throws(OfficeError) -> (Bool, Int) {
        enum State { case gap, name, equals, quote, value, end, slash }
        var state = State.end
        var pos = start, count = 0
        var quote: UInt8 = 0
        let limit = maxAttributesPerElement
        while true {
            while pos < buffer.count {
                let byte = buffer[pos]
                pos += 1
                guard byte != 0x3C else { throw .damaged("Invalid XML start tag", part: rootName) }
                if state == .value {
                    if byte == quote { state = .end }
                    continue
                }
                if state == .slash {
                    guard byte == 0x3E else { throw .damaged("Invalid XML empty tag", part: rootName) }
                    return (true, pos)
                }
                if WorksheetByteScannerPrimitives.isXMLWhitespace(byte) {
                    if state == .end { state = .gap }
                    if state == .name { state = .equals }
                    continue
                }
                switch (state, byte) {
                case (.end, 0x3E), (.gap, 0x3E): return (false, pos)
                case (.end, 0x2F), (.gap, 0x2F): state = .slash
                case (.name, 0x3D), (.equals, 0x3D): state = .quote
                case (.quote, 0x22), (.quote, 0x27): quote = byte; state = .value
                case (.gap, _) where Self.isNameByte(byte, first: true):
                    count += 1
                    if count > limit { throw .limitExceeded("XML attribute count exceeds limit (\(limit))") }
                    state = .name
                case (.name, _) where byte == 0x3A || Self.isNameByte(byte, first: false): break
                default: throw .damaged("Invalid XML attribute", part: rootName)
                }
            }
            if !(try pullMore()) { throw .damaged("Unterminated XML start tag", part: rootName) }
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
        let stream = ChunkedXMLStreamBuffer(root: "sst", limits: limits, nextChunk: nextChunk)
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
                if stream.xmlDepth == (isSelfClosing ? 1 : 2),
                   stream.tagEquals(localRange, "si") || stream.tagEquals(localRange, "sstItem") {
                    // Earlier items are already discarded, so the node limit bounds one item, start tag included.
                    stream.xmlNodeCount = 1
                    defer { stream.xmlNodeCount = 0 }
                    if isSelfClosing {
                        strings.append("")
                        stream.cursor = afterGt
                    } else {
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
    private var closedSheetData = false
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
        self.stream = ChunkedXMLStreamBuffer(root: "worksheet", limits: limits, nextChunk: nextChunk)
        self.reopenPuller = reopenPuller
    }

    func nextRow() throws(OfficeError) -> StreamingRow? {
        if finishedSheetData { return nil }

        while true {
            stream.compactIfNeeded()
            guard let ltPos = try stream.findNextLessThan(from: stream.cursor, discardSkippedBytes: true) else {
                guard enteredSheetData, closedSheetData else { throw .damaged("Missing sheetData", part: "worksheet") }
                finishedSheetData = true
                return nil
            }
            let construct = try stream.frameConstruct(at: ltPos)
            switch construct.kind {
            case .special:
                stream.cursor = construct.afterGt

            case .closeTag(let closeRange, let afterGt):
                stream.cursor = afterGt
                // Continue to the root close and the ZIP stream's final CRC check.
                if stream.xmlDepth == 1, stream.tagEquals(closeRange, "sheetData") { closedSheetData = true }

            case .openTag(let localRange, _, let afterGt, let isSelfClosing):
                let parentDepth = stream.xmlDepth - (isSelfClosing ? 0 : 1)
                if parentDepth == 1, stream.tagEquals(localRange, "sheetData") {
                    guard !enteredSheetData else { throw .damaged("Duplicate sheetData", part: "worksheet") }
                    enteredSheetData = true
                    closedSheetData = isSelfClosing
                }
                guard enteredSheetData, !closedSheetData, parentDepth == 2, stream.tagEquals(localRange, "row") else {
                    stream.cursor = afterGt
                    continue
                }
                // Earlier rows are already discarded, so the node limit bounds one row, start tag included.
                stream.xmlNodeCount = 1
                defer { stream.xmlNodeCount = 0 }
                let attrStartRel = localRange.upperBound
                let rowDepth = stream.xmlDepth
                var scanPos = afterGt
                var rowEnd = afterGt
                while !isSelfClosing, let innerLt = try stream.findNextLessThan(from: scanPos, discardSkippedBytes: false) {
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
}

// MARK: - UTF-8 Byte Slice Row, Cell and Rich-Text Primitives

enum WorksheetByteScannerPrimitives {
    private struct ParsedCellHeader: Sendable {
        var row: Int
        var column: Int
        var cellType: String
        var styleIndex: Int?
        var isDynamic = false
        var valueMetadata: Int?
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
        var rawRowStyle: String?
        var customFormat: String?

        _ = scanAttributes(bytes, from: attrStart, limit: bodyStart) { nameRange, valRange in
            if sliceEqualsASCII(bytes, range: nameRange, ascii: "r") {
                rowIndex = XMLByteSliceDecoder.parseNonNegativeInt(bytes, range: valRange) ?? 0
            } else if sliceEqualsASCII(bytes, range: nameRange, ascii: "s") {
                rawRowStyle = XMLByteSliceDecoder.decodeEntities(bytes, range: valRange, unescapeXString: false)
            } else if sliceEqualsASCII(bytes, range: nameRange, ascii: "customFormat") {
                customFormat = XMLByteSliceDecoder.decodeEntities(bytes, range: valRange, unescapeXString: false)
            }
        }

        guard (1...CellAddress.maxRow).contains(rowIndex) else { throw .invalidAddress(String(rowIndex)) }
        let inheritedRowStyle = try Worksheet.rowStyle(
            rawRowStyle, customFormat: customFormat, count: context.dateFormats.count, row: rowIndex
        )
        var cells: [StreamingCell] = []
        var cursor = bodyStart
        var lastColumn = 0
        var unordered = false
        var emptyColumns: [Int] = []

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
                if outcome.resolvedColumn <= lastColumn { unordered = true }
                lastColumn = outcome.resolvedColumn
                cursor = outcome.nextCursor
                if let entry = outcome.entry {
                    cells.append(entry)
                } else {
                    emptyColumns.append(lastColumn)
                }
            } else {
                cursor = findTagEnd(bytes, from: tag.afterName, limit: limit)
            }
        }
        if unordered {
            var seen = Set(emptyColumns)
            guard seen.count == emptyColumns.count else { throw .invalidCell("Duplicate cell in row \(rowIndex)") }
            for cell in cells where !seen.insert(cell.column).inserted {
                throw .invalidCell(CellAddress(uncheckedRow: rowIndex, column: cell.column).description)
            }
            cells.sort { $0.column < $1.column }
        }
        return StreamingRow(rowIndex: rowIndex, cells: cells)
    }

    private static func parseCellElement(
        _ bytes: UnsafeBufferPointer<UInt8>,
        attrStart: Int,
        limit: Int,
        rowIndex: Int,
        fallbackColumn: Int,
        inheritedRowStyle: Int,
        context: StreamingSheetContext,
        sharedFormulas: inout [Int: (base: CellAddress, formula: String)],
        hadUnresolvedShared: inout Bool
    ) throws(OfficeError) -> (resolvedColumn: Int, entry: StreamingCell?, nextCursor: Int) {
        var header = ParsedCellHeader(
            row: rowIndex,
            column: fallbackColumn,
            cellType: "n",
            styleIndex: nil
        )
        let headerEnd = scanAttributes(bytes, from: attrStart, limit: limit) { nameRange, valRange in
            if sliceEqualsASCII(bytes, range: nameRange, ascii: "r") {
                let ref = UnsafeBufferPointer(rebasing: bytes[valRange])
                let address = CellAddress.parseA1UTF8(ref, trimWhitespace: false)?.address
                header.column = address?.column ?? 0
                header.row = address?.row ?? 0
            } else if sliceEqualsASCII(bytes, range: nameRange, ascii: "t") {
                header.cellType = String(decoding: bytes[valRange], as: UTF8.self)
            } else if sliceEqualsASCII(bytes, range: nameRange, ascii: "s") {
                header.styleIndex = XMLByteSliceDecoder.parseNonNegativeInt(bytes, range: valRange) ?? -1
            } else if sliceEqualsASCII(bytes, range: nameRange, ascii: "vm") {
                header.valueMetadata = XMLByteSliceDecoder.parseNonNegativeInt(bytes, range: valRange)
            } else if sliceEqualsASCII(bytes, range: nameRange, ascii: "cm") {
                if let index = XMLByteSliceDecoder.parseNonNegativeInt(bytes, range: valRange) {
                    header.isDynamic = context.dynamicArrayCMIndices.contains(index)
                }
            }
        }
        guard header.row == rowIndex, (1...CellAddress.maxColumn).contains(header.column) else {
            throw .invalidCell("Invalid cell reference in row \(rowIndex)")
        }
        header.styleIndex = try Worksheet.cellStyleID(
            header.styleIndex, inherited: inheritedRowStyle, count: context.dateFormats.count,
            address: CellAddress(uncheckedRow: rowIndex, column: header.column)
        )
        var children = scanCellChildren(bytes, from: headerEnd.afterGt, limit: headerEnd.isSelfClosing ? headerEnd.afterGt : limit)
        if let rawFormula = children.formula {
            let cleaned = ExcelNameNormalizer.stripXMLQualification(rawFormula)
            children.formula = cleaned
            if children.isSharedFormula,
               let si = children.sharedFormulaIndex {
                let baseAddr = CellAddress(uncheckedRow: header.row, column: header.column)
                sharedFormulas[si] = (base: baseAddr, formula: cleaned)
            }
        } else if children.isSharedFormula,
                  let si = children.sharedFormulaIndex {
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
                if sliceEqualsASCII(bytes, range: childTag.range, ascii: "v") { result.rawValue = "" }
                cursor = headerEnd.afterGt
                continue
            }
            if sliceEqualsASCII(bytes, range: childTag.range, ascii: "v") {
                let textEnd = scanSimpleElementText(bytes, from: headerEnd.afterGt, closeAscii: "v", limit: limit)
                result.rawValue = XMLByteSliceDecoder.decodeEntities(
                    bytes,
                    range: textEnd.textRange,
                    unescapeXString: false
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
        if children.formula != nil { cell.isDynamic = header.isDynamic }
        if !children.arrayAttributes.isEmpty {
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
        if header.cellType == "inlineStr" {
            return .text(children.inlineText ?? SpreadsheetXML.unescape(children.rawValue ?? ""))
        }
        if header.cellType == "s" {
            let value = SpreadsheetXML.trimmedValue(children.rawValue ?? "")
            guard !value.isEmpty else { return nil }
            guard let index = Int(value), context.sharedStrings.indices.contains(index) else {
                throw .invalidCell(CellAddress(uncheckedRow: header.row, column: header.column).description)
            }
            return .text(context.sharedStrings[index])
        }
        if header.cellType == "e", let vm = header.valueMetadata, let record = context.richErrors[vm] { return .error(record.error) }
        let index = header.styleIndex ?? 0
        let format = context.dateFormats.indices.contains(index) ? context.dateFormats[index] : nil
        let value = children.rawValue ?? (children.formula != nil || children.isSharedFormula ? nil : "")
        guard let scalar = SpreadsheetXML.scalar(header.cellType, value, dateFormat: format, epoch1904: context.uses1904DateSystem) else {
            throw .invalidCell(CellAddress(uncheckedRow: header.row, column: header.column).description)
        }
        if case .blank = scalar { return nil }
        return scalar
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
