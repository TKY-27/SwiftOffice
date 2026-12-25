import Foundation
import SwiftOfficeCore

// MARK: - CRC-32, DEFLATE and ZIP64 for Streamed Workbooks

struct IncrementalCRC32: Sendable {
    private static let lookupTable: [UInt32] = (0..<256).map { entry -> UInt32 in
        var value = UInt32(entry)
        for _ in 0..<8 {
            value = (value & 1) != 0 ? (value >> 1) ^ 0xEDB8_8320 : (value >> 1)
        }
        return value
    }

    private var state: UInt32 = 0xFFFF_FFFF

    var checksum: UInt32 {
        state ^ 0xFFFF_FFFF
    }

    mutating func update(_ bytes: [UInt8]) {
        var current = state
        for byte in bytes {
            let tableIndex = Int((current ^ UInt32(byte)) & 0xFF)
            current = (current >> 8) ^ Self.lookupTable[tableIndex]
        }
        state = current
    }
}

struct IncrementalRawDeflater {
    private static let windowCapacity = 65_536
    private static let lookbackDistance = 32_768
    private static let hashSize = 32_768
    private static let hashMask = 32_767
    private static let lengthBases = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27,
        31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
    ]
    private static let lengthExtra = [
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2,
        2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
    ]
    private static let distanceBases = [
        1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129,
        193, 257, 385, 513, 769, 1_025, 1_537, 2_049, 3_073, 4_097,
        6_145, 8_193, 12_289, 16_385, 24_577
    ]
    private static let distanceExtra = [
        0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6,
        6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
    ]

    private var window: [UInt8] = []
    private var cursor: Int = 0
    private var head: [Int] = Array(repeating: -1, count: hashSize)
    private var prev: [Int] = Array(repeating: -1, count: windowCapacity)
    private var bitAccumulator: UInt32 = 0
    private var bitCount: Int = 0
    private var outBytes: [UInt8] = []
    private var wroteHeader = false

    init() {
        window.reserveCapacity(Self.windowCapacity)
        outBytes.reserveCapacity(32_768)
    }

    mutating func compress(_ chunk: [UInt8], emit: (Data) throws -> Void) throws {
        ensureHeader()
        var offset = 0
        while offset < chunk.count {
            if window.count == Self.windowCapacity {
                try drainCompressibleLookahead(keepTail: 258, emit: emit)
                slideWindowIfNeeded()
            }
            let space = Self.windowCapacity - window.count
            let take = min(space, chunk.count - offset)
            window.append(contentsOf: chunk[offset..<(offset + take)])
            offset += take
            if window.count - cursor >= 16_384 {
                try drainCompressibleLookahead(keepTail: 258, emit: emit)
            }
        }
    }

    mutating func finish(emit: (Data) throws -> Void) throws {
        ensureHeader()
        try drainCompressibleLookahead(keepTail: 0, emit: emit)
        writeFixedLiteralOrLength(256)
        if bitCount > 0 {
            outBytes.append(UInt8(bitAccumulator & 0xFF))
            bitAccumulator = 0
            bitCount = 0
        }
        if !outBytes.isEmpty {
            try emit(Data(outBytes))
            outBytes.removeAll(keepingCapacity: true)
        }
    }

    private mutating func ensureHeader() {
        if !wroteHeader {
            writeBitsLSB(0b011, count: 3)
            wroteHeader = true
        }
    }

    private mutating func slideWindowIfNeeded() {
        guard cursor >= Self.lookbackDistance else { return }
        window.removeFirst(Self.lookbackDistance)
        cursor -= Self.lookbackDistance
        for idx in 0..<Self.hashSize {
            head[idx] = head[idx] >= Self.lookbackDistance ? head[idx] - Self.lookbackDistance : -1
        }
        for idx in 0..<Self.lookbackDistance {
            let shifted = prev[idx + Self.lookbackDistance]
            prev[idx] = shifted >= Self.lookbackDistance ? shifted - Self.lookbackDistance : -1
        }
        for idx in Self.lookbackDistance..<Self.windowCapacity {
            prev[idx] = -1
        }
    }

    private mutating func drainCompressibleLookahead(keepTail: Int, emit: (Data) throws -> Void) throws {
        let endLimit = window.count - keepTail
        while cursor < endLimit {
            let maxLen = min(258, window.count - cursor)
            if maxLen >= 3, let match = findLongestMatch(at: cursor, maxLength: maxLen) {
                emitLengthDistance(length: match.length, distance: match.distance)
                let stepEnd = min(cursor + match.length, window.count - 2)
                var pos = cursor
                while pos < stepEnd {
                    insertHash(at: pos)
                    pos += 1
                }
                cursor += match.length
            } else {
                if cursor + 2 < window.count {
                    insertHash(at: cursor)
                }
                writeFixedLiteralOrLength(Int(window[cursor]))
                cursor += 1
            }
            if outBytes.count >= 32_768 {
                try emit(Data(outBytes))
                outBytes.removeAll(keepingCapacity: true)
            }
        }
    }

    private mutating func insertHash(at pos: Int) {
        let hash = ((Int(window[pos]) << 10) ^ (Int(window[pos + 1]) << 5) ^ Int(window[pos + 2])) & Self.hashMask
        prev[pos] = head[hash]
        head[hash] = pos
    }

    private mutating func findLongestMatch(at pos: Int, maxLength: Int) -> (length: Int, distance: Int)? {
        let hash = ((Int(window[pos]) << 10) ^ (Int(window[pos + 1]) << 5) ^ Int(window[pos + 2])) & Self.hashMask
        var candidate = head[hash]
        let minCandidate = max(0, pos - Self.lookbackDistance)
        var bestLength = 2
        var bestDistance = 0
        var chainRemaining = 20

        while candidate >= minCandidate, chainRemaining > 0 {
            if window[candidate + bestLength] == window[pos + bestLength] {
                var len = 0
                while len < maxLength, window[candidate + len] == window[pos + len] {
                    len += 1
                }
                if len > bestLength {
                    bestLength = len
                    bestDistance = pos - candidate
                    if len == maxLength { break }
                }
            }
            candidate = prev[candidate]
            chainRemaining -= 1
        }
        return bestLength >= 3 ? (bestLength, bestDistance) : nil
    }

    private mutating func emitLengthDistance(length: Int, distance: Int) {
        var lenIdx = Self.lengthBases.count - 1
        while lenIdx > 0, Self.lengthBases[lenIdx] > length { lenIdx -= 1 }
        writeFixedLiteralOrLength(257 + lenIdx)
        let lenExtraBits = Self.lengthExtra[lenIdx]
        if lenExtraBits > 0 {
            writeBitsLSB(UInt32(length - Self.lengthBases[lenIdx]), count: lenExtraBits)
        }

        var distIdx = Self.distanceBases.count - 1
        while distIdx > 0, Self.distanceBases[distIdx] > distance { distIdx -= 1 }
        writeBitsMSB(UInt32(distIdx), count: 5)
        let distExtraBits = Self.distanceExtra[distIdx]
        if distExtraBits > 0 {
            writeBitsLSB(UInt32(distance - Self.distanceBases[distIdx]), count: distExtraBits)
        }
    }

    private mutating func writeFixedLiteralOrLength(_ symbol: Int) {
        if symbol <= 143 {
            writeBitsMSB(UInt32(0x30 + symbol), count: 8)
        } else if symbol <= 255 {
            writeBitsMSB(UInt32(0x190 + (symbol - 144)), count: 9)
        } else if symbol <= 279 {
            writeBitsMSB(UInt32(symbol - 256), count: 7)
        } else {
            writeBitsMSB(UInt32(0xC0 + (symbol - 280)), count: 8)
        }
    }

    private mutating func writeBitsLSB(_ value: UInt32, count: Int) {
        bitAccumulator |= (value << bitCount)
        bitCount += count
        while bitCount >= 8 {
            outBytes.append(UInt8(bitAccumulator & 0xFF))
            bitAccumulator >>= 8
            bitCount -= 8
        }
    }

    private mutating func writeBitsMSB(_ code: UInt32, count: Int) {
        var shift = count - 1
        while shift >= 0 {
            let bit = (code >> shift) & 1
            bitAccumulator |= (bit << bitCount)
            bitCount += 1
            if bitCount == 8 {
                outBytes.append(UInt8(bitAccumulator & 0xFF))
                bitAccumulator = 0
                bitCount = 0
            }
            shift -= 1
        }
    }
}

// MARK: - Streaming XLSX Writer

/// Writes large `.xlsx` files row by row, so that memory use does not grow with the number of rows. Cells have no
/// styles, except a date format. A number that is not finite becomes `#NUM!`. Call `finish()` at the end.
public final class StreamingXLSXWriter: @unchecked Sendable {
    fileprivate struct ZipCentralEntry {
        let name: String
        let gpbf: UInt16
        let crc32: UInt32
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
    }

    fileprivate struct ActiveSheetState {
        let sheetName: String
        let entryName: String
        let localHeaderOffset: UInt64
        let usesDataDescriptor: Bool
        var nextRowIndex: Int
        var crc: IncrementalCRC32
        var deflater: IncrementalRawDeflater
        var uncompressedBytes: UInt64
        var compressedBytes: UInt64
        var xmlBuffer: [UInt8]
    }

    private let lock = NSLock()
    #if !os(WASI)
    private let fileHandle: FileHandle?
    /// Rows go to `partial`, which takes the place of `destination` when the workbook is complete.
    private let files: (partial: URL, destination: URL)?
    #endif
    private let sink: ((Data) throws -> Void)?
    public let uses1904DateSystem: Bool
    private let defaultSheetName: String
    fileprivate var currentOffset: UInt64 = 0
    fileprivate var centralEntries: [ZipCentralEntry] = []
    fileprivate var sheetNames: [String] = []
    fileprivate var hasDynamicArrays = false
    fileprivate let richErrors = RichErrorWriter()
    fileprivate var activeSheet: ActiveSheetState?
    private var isFinished = false
    /// Some bytes are missing from the output, so it can no longer become a workbook.
    fileprivate var hasFailed = false

    #if !os(WASI)
    /// Writes to a local file. It appears, or replaces an existing one, only when `finish()` returns. Throws
    /// `OfficeError.invalidArgument`, or `OfficeError.fileAccess` when the folder is not writable.
    public init(url: URL, sheetName: String = "Sheet1", uses1904DateSystem: Bool = false) throws {
        try Self.validateSheetNameSyntax(sheetName)
        let partial = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: partial.path, contents: nil) else {
            throw OfficeError.fileAccess("Failed to create file at '\(url.path)'")
        }
        self.fileHandle = try OfficeError.accessingFile("Cannot write '\(url.path)'") { try FileHandle(forWritingTo: partial) }
        self.files = (partial, url)
        self.sink = nil
        self.uses1904DateSystem = uses1904DateSystem
        self.defaultSheetName = sheetName
    }
    #endif

    /// Hands the bytes of the file to `sink` in order. The sheet name is checked with the first row.
    public init(
        sheetName: String = "Sheet1",
        uses1904DateSystem: Bool = false,
        sink: @escaping (Data) throws -> Void
    ) {
        #if !os(WASI)
        self.fileHandle = nil
        self.files = nil
        #endif
        self.sink = sink
        self.uses1904DateSystem = uses1904DateSystem
        self.defaultSheetName = sheetName
    }

    private var hasSeekableFileHandle: Bool {
        #if !os(WASI)
        return fileHandle != nil
        #else
        return false
        #endif
    }

    private static func validateSheetNameSyntax(_ name: String) throws {
        guard !name.isEmpty,
              name.utf16.count <= 31,
              !name.hasPrefix("'"),
              !name.hasSuffix("'"),
              name.lowercased() != "history",
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "[]:*?/\\\r\n")) == nil else {
            throw OfficeError.invalidSheetName(name)
        }
    }

    /// Ends the current sheet and starts a new one. Throws `OfficeError.invalidArgument` for a bad or used name.
    public func startSheet(named name: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try startSheetUnlocked(named: name)
    }

    private func startSheetUnlocked(named name: String) throws {
        guard !isFinished else {
            throw OfficeError.invalidArgument("Cannot start a worksheet after finish() has been called")
        }
        try Self.validateSheetNameSyntax(name)
        if sheetNames.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            throw OfficeError.invalidSheetName(name)
        }
        try closeActiveSheetIfNeeded()
        let nextNumber = sheetNames.count + 1
        let cleanName = name
        let entryPath = "xl/worksheets/sheet\(nextNumber).xml"
        let headerOffset = currentOffset
        let useDescriptor = !hasSeekableFileHandle

        if useDescriptor {
            try writeLocalFileHeader(
                name: entryPath,
                gpbf: 0x0808
            )
        } else {
            try writeLocalFileHeader(
                name: entryPath,
                versionNeeded: 20,
                gpbf: 0x0800,
                crc32: 0,
                compressed: 0,
                uncompressed: 0,
                extra: Self.makeReservedSeekablePlaceholderExtra()
            )
        }

        var state = ActiveSheetState(
            sheetName: cleanName,
            entryName: entryPath,
            localHeaderOffset: headerOffset,
            usesDataDescriptor: useDescriptor,
            nextRowIndex: 1,
            crc: IncrementalCRC32(),
            deflater: IncrementalRawDeflater(),
            uncompressedBytes: 0,
            compressedBytes: 0,
            xmlBuffer: []
        )
        state.xmlBuffer.reserveCapacity(65_536)
        let preamble = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>"
        state.xmlBuffer.append(contentsOf: preamble.utf8)
        sheetNames.append(cleanName)
        activeSheet = state
    }

    /// Writes the next row, starting in column A. Throws when the row does not fit the grid, or after `finish()`.
    public func writeRow(_ values: [CellValue]) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished else {
            throw OfficeError.invalidArgument("Cannot write row after finish() has been called")
        }
        if activeSheet == nil {
            try startSheetUnlocked(named: defaultSheetName)
        }
        guard var sheet = activeSheet else { return }
        let rowIdx = sheet.nextRowIndex
        guard (1...CellAddress.maxRow).contains(rowIdx) else {
            throw OfficeError.invalidAddress(String(rowIdx))
        }
        guard values.count <= CellAddress.maxColumn else {
            throw OfficeError.invalidAddress("Column \(values.count)")
        }
        sheet.nextRowIndex = rowIdx + 1
        appendRowOpenTag(rowIndex: rowIdx, into: &sheet.xmlBuffer)
        for (offset, value) in values.enumerated() {
            try appendCellXML(row: rowIdx, column: offset + 1, value: value, formula: nil, into: &sheet.xmlBuffer)
        }
        sheet.xmlBuffer.append(contentsOf: "</row>".utf8)
        try flushSheetXMLIfThresholdReached(&sheet)
        activeSheet = sheet
    }

    /// Writes cells at given columns, in increasing order. `rowIndex` counts from 1 and can skip rows, but not go back.
    public func writeRow(
        _ cells: [StreamingCell],
        rowIndex: Int? = nil
    ) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished else {
            throw OfficeError.invalidArgument("Cannot write row after finish() has been called")
        }
        if activeSheet == nil {
            try startSheetUnlocked(named: defaultSheetName)
        }
        guard var sheet = activeSheet else { return }
        let resolvedRow = rowIndex ?? sheet.nextRowIndex
        guard resolvedRow >= sheet.nextRowIndex, resolvedRow <= CellAddress.maxRow else {
            throw OfficeError.invalidAddress(String(resolvedRow))
        }
        var prevCol = 0
        for cell in cells {
            guard (1...CellAddress.maxColumn).contains(cell.column) else {
                throw OfficeError.invalidAddress("Column \(cell.column)")
            }
            guard cell.column > prevCol else {
                throw OfficeError.invalidCell("Columns must be strictly increasing without duplicates")
            }
            prevCol = cell.column
        }
        sheet.nextRowIndex = resolvedRow + 1
        appendRowOpenTag(rowIndex: resolvedRow, into: &sheet.xmlBuffer)
        for cell in cells {
            try appendCellXML(
                row: resolvedRow,
                column: cell.column,
                value: cell.value,
                formula: cell.formula,
                array: cell.array,
                isDynamic: cell.isDynamic,
                into: &sheet.xmlBuffer
            )
        }
        sheet.xmlBuffer.append(contentsOf: "</row>".utf8)
        try flushSheetXMLIfThresholdReached(&sheet)
        activeSheet = sheet
    }

    /// Appends a ``StreamingRow`` directly to the active worksheet.
    public func writeRow(_ row: StreamingRow) throws {
        try writeRow(row.cells, rowIndex: row.rowIndex)
    }

    /// Completes the file. A workbook without rows gets one empty sheet. Calling it again does nothing, or throws if the
    /// output has failed before.
    public func finish() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished else { return }
        defer { hasFailed = !isFinished }
        if activeSheet == nil, sheetNames.isEmpty {
            try startSheetUnlocked(named: defaultSheetName)
        }
        try closeActiveSheetIfNeeded()
        try emitOPCPackageMetadataParts()
        try emitCentralDirectoryAndEndRecord()
        #if !os(WASI)
        if let handle = fileHandle, let files {
            try OfficeError.accessingFile("Cannot write '\(files.destination.path)'") { try handle.close() }
            try SharedAtomicFileWriter.move(files.partial, to: files.destination)
        }
        #endif
        isFinished = true
    }

    #if !os(WASI)
    deinit {
        guard !isFinished, let files else { return }
        try? fileHandle?.close()
        try? FileManager.default.removeItem(at: files.partial)
    }
    #endif
}

// MARK: - StreamingXLSXWriter XML and ZIP64 Packaging Helpers

private extension StreamingXLSXWriter {
    func appendRowOpenTag(rowIndex: Int, into buffer: inout [UInt8]) {
        buffer.append(contentsOf: "<row r=\"".utf8)
        buffer.append(contentsOf: String(rowIndex).utf8)
        buffer.append(contentsOf: "\">".utf8)
    }

    func appendCellXML(
        row: Int,
        column: Int,
        value: CellValue,
        formula: String? = nil,
        array: StreamingArray? = nil,
        isDynamic: Bool? = nil,
        into buffer: inout [UInt8]
    ) throws {
        let address = CellAddress(uncheckedRow: row, column: column)
        let isDynamic = isDynamic ?? (array == nil && formula.map { DynamicFormulas().contains($0) } == true)
        let formulaXML = formulaElement(normalizeFormula(formula), array: array, isDynamic: isDynamic, at: address)
        if case .blank = value, formulaXML == nil { return }
        let name = "\(CellAddress.columnName(for: column))\(row)"
        if let formula { try Cell.checkFormula(formula, at: name, externalLinks: 0) }
        // Every cell element below starts with the address, which the mark of a dynamic array follows.
        let cellRef = isDynamic && formulaXML != nil ? name + "\" cm=\"1" : name
        if isDynamic, formulaXML != nil { hasDynamicArrays = true }

        switch value {
        case .blank:
            buffer.append(contentsOf: "<c r=\"\(cellRef)\">".utf8)
            buffer.append(contentsOf: (formulaXML ?? "").utf8)
            buffer.append(contentsOf: "</c>".utf8)
        case .text(let text):
            guard text.utf16.count <= 32_767 else {
                throw OfficeError.invalidCell("Text too long at \(name)")
            }
            appendTextCellXML(cellRef: cellRef, text: text, formulaXML: formulaXML, into: &buffer)
        case .number(let numeric):
            if numeric.isFinite {
                buffer.append(contentsOf: "<c r=\"\(cellRef)\">".utf8)
                buffer.append(contentsOf: (formulaXML ?? "").utf8)
                buffer.append(contentsOf: "<v>\(formatNumericLiteral(numeric))</v></c>".utf8)
            } else {
                buffer.append(contentsOf: "<c r=\"\(cellRef)\" t=\"e\">".utf8)
                buffer.append(contentsOf: (formulaXML ?? "").utf8)
                buffer.append(contentsOf: "<v>#NUM!</v></c>".utf8)
            }
        case .boolean(let flag):
            buffer.append(contentsOf: "<c r=\"\(cellRef)\" t=\"b\">".utf8)
            buffer.append(contentsOf: (formulaXML ?? "").utf8)
            buffer.append(contentsOf: (flag ? "<v>1</v></c>" : "<v>0</v></c>").utf8)
        case .date(let date):
            let serial = SpreadsheetFormat.serial(date, epoch1904: uses1904DateSystem)
            guard serial.isFinite else {
                throw OfficeError.invalidContent("The date in \(name) is infinite or not a number.", code: "XLSX_INVALID_NUMBER")
            }
            buffer.append(contentsOf: "<c r=\"\(cellRef)\" s=\"1\">".utf8)
            buffer.append(contentsOf: (formulaXML ?? "").utf8)
            // Date -> serial conversion is inexact, so dates keep the 15-digit form instead of float noise.
            buffer.append(contentsOf: "<v>\(SpreadsheetFormat.general(serial))</v></c>".utf8)
        case .error(let errCode):
            let vm = richErrors.index(for: RichError(error: errCode)).map { " vm=\"\($0)\"" } ?? ""
            buffer.append(contentsOf: "<c r=\"\(cellRef)\" t=\"e\"\(vm)>".utf8)
            buffer.append(contentsOf: (formulaXML ?? "").utf8)
            buffer.append(contentsOf: "<v>\(errCode.savedValue)</v></c>".utf8)
        }
    }

    func appendTextCellXML(
        cellRef: String,
        text: String,
        formulaXML: String?,
        into buffer: inout [UInt8]
    ) {
        if let formulaXML {
            buffer.append(contentsOf: "<c r=\"\(cellRef)\" t=\"str\">".utf8)
            buffer.append(contentsOf: formulaXML.utf8)
            buffer.append(contentsOf: "<v>".utf8)
            OOXMLXStringCodec.appendEscapedXMLText(text, into: &buffer)
            buffer.append(contentsOf: "</v></c>".utf8)
            return
        }
        buffer.append(contentsOf: "<c r=\"\(cellRef)\" t=\"inlineStr\"><is>".utf8)
        if OOXMLXStringCodec.needsXMLSpacePreserve(text) {
            buffer.append(contentsOf: "<t xml:space=\"preserve\">".utf8)
        } else {
            buffer.append(contentsOf: "<t>".utf8)
        }
        OOXMLXStringCodec.appendEscapedXMLText(text, into: &buffer)
        buffer.append(contentsOf: "</t></is></c>".utf8)
    }

    /// Normalizes formula text and qualifies Excel 365 functions (`_xlfn.`, `_xlws.`, `_xlpm.`, `_xleta.`).
    func normalizeFormula(_ rawFormula: String?) -> String? {
        guard let rawFormula else { return nil }
        let stripped = rawFormula.hasPrefix("=") ? String(rawFormula.dropFirst()) : rawFormula
        let trimmed = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return ExcelNameNormalizer.qualifyFormulaForXML(trimmed)
    }

    /// `<f>` for a formula, with the range that it fills if the cell was read with one.
    func formulaElement(_ formula: String?, array: StreamingArray?, isDynamic: Bool, at address: CellAddress) -> String? {
        var attributes = array == nil && isDynamic ? " t=\"array\" ref=\"\(address)\"" : ""
        if let array {
            let isTable = array.attributes.contains { $0.name == "t" && $0.value == "dataTable" }
            // The input cells of a data table stay where they are, so it only means the same in its old place.
            if isTable && array.address != address || !isTable && formula == nil { return nil }
            for attribute in array.attributes where Self.arrayAttributes.contains(attribute.name) {
                let value = attribute.name == "ref" ? array.range(startingAt: address) : attribute.value
                guard value.utf8.allSatisfy({ Self.plainBytes.contains($0) }) else { continue }
                attributes += " \(attribute.name)=\"\(value)\""
            }
        } else if formula == nil {
            return nil
        }
        var text: [UInt8] = []
        if let formula { OOXMLXStringCodec.appendEscapedXMLText(formula, escapeXString: false, into: &text) }
        return "<f\(attributes)>" + String(decoding: text, as: UTF8.self) + "</f>"
    }

    private static let arrayAttributes: Set<String> = ["t", "ref", "aca", "ca", "bx", "dt2D", "dtr", "del1", "del2", "r1", "r2"]
    private static let plainBytes = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789:$".utf8)

    func formatNumericLiteral(_ number: Double) -> String {
        SpreadsheetFormat.losslessXMLNumberString(number)
    }

    func flushSheetXMLIfThresholdReached(_ sheet: inout ActiveSheetState) throws {
        guard sheet.xmlBuffer.count >= 65_536 else { return }
        try compressSheetChunk(sheet.xmlBuffer, into: &sheet)
        sheet.xmlBuffer.removeAll(keepingCapacity: true)
    }

    func compressSheetChunk(_ bytes: [UInt8], into sheet: inout ActiveSheetState) throws {
        guard !bytes.isEmpty else { return }
        sheet.crc.update(bytes)
        sheet.uncompressedBytes += UInt64(bytes.count)
        var addedCompressed: UInt64 = 0
        try sheet.deflater.compress(bytes) { compressedChunk in
            try self.writeRawBytes(compressedChunk)
            addedCompressed += UInt64(compressedChunk.count)
        }
        sheet.compressedBytes += addedCompressed
    }

    func closeActiveSheetIfNeeded() throws {
        guard var sheet = activeSheet else { return }
        activeSheet = nil
        var isClosed = false
        defer { if !isClosed { hasFailed = true } }
        sheet.xmlBuffer.append(contentsOf: "</sheetData></worksheet>".utf8)
        try compressSheetChunk(sheet.xmlBuffer, into: &sheet)
        sheet.xmlBuffer.removeAll(keepingCapacity: false)

        var tailCompressed: UInt64 = 0
        try sheet.deflater.finish { compressedChunk in
            try self.writeRawBytes(compressedChunk)
            tailCompressed += UInt64(compressedChunk.count)
        }
        sheet.compressedBytes += tailCompressed

        let finalCRC = sheet.crc.checksum
        if sheet.usesDataDescriptor {
            try writeDataDescriptor(
                crc32: finalCRC,
                compressed: sheet.compressedBytes,
                uncompressed: sheet.uncompressedBytes
            )
        } else {
            try patchSeekableLocalHeader(sheet: sheet, crc32: finalCRC)
        }

        centralEntries.append(
            ZipCentralEntry(
                name: sheet.entryName,
                gpbf: sheet.usesDataDescriptor ? 0x0808 : 0x0800,
                crc32: finalCRC,
                compressedSize: sheet.compressedBytes,
                uncompressedSize: sheet.uncompressedBytes,
                localHeaderOffset: sheet.localHeaderOffset
            )
        )
        isClosed = true
    }

    func emitOPCPackageMetadataParts() throws {
        try writeBufferedXMLPart(name: "[Content_Types].xml", xml: buildContentTypesXML())
        try writeBufferedXMLPart(name: "_rels/.rels", xml: buildRootRelsXML())
        try writeBufferedXMLPart(name: "xl/styles.xml", xml: buildStylesXML())
        if hasDynamicArrays || !richErrors.isEmpty {
            var document = Workbook.resolveOrPlanXLDAPRMetadata(existingRoot: nil).mergedDocument
            if !richErrors.isEmpty {
                var parts = [RichErrorWriter.Part: SwiftOfficeCore.XMLElement]()
                richErrors.append(to: &document.root, parts: &parts)
                for part in RichErrorWriter.Part.allCases {
                    let bytes = try XMLWriter.serialize(.init(root: parts[part] ?? part.root()))
                    try writeBufferedXMLPart(name: "xl/" + part.target, xml: String(decoding: bytes, as: UTF8.self))
                }
            }
            let metadata = try XMLWriter.serialize(document)
            try writeBufferedXMLPart(name: "xl/metadata.xml", xml: String(decoding: metadata, as: UTF8.self))
        }
        try writeBufferedXMLPart(name: "xl/workbook.xml", xml: buildWorkbookXML())
        try writeBufferedXMLPart(name: "xl/_rels/workbook.xml.rels", xml: buildWorkbookRelsXML())
    }

    func buildContentTypesXML() -> String {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
            + "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
            + "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
            + "<Override PartName=\"/xl/workbook.xml\" "
            + "ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>"
            + "<Override PartName=\"/xl/styles.xml\" "
            + "ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/>"
        for idx in 1...sheetNames.count {
            xml += "<Override PartName=\"/xl/worksheets/sheet\(idx).xml\" "
                + "ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
        }
        if hasDynamicArrays || !richErrors.isEmpty {
            xml += "<Override PartName=\"/xl/metadata.xml\" "
                + "ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheetMetadata+xml\"/>"
        }
        if !richErrors.isEmpty {
            for part in RichErrorWriter.Part.allCases {
                xml += "<Override PartName=\"/xl/\(part.target)\" ContentType=\"\(part.contentType)\"/>"
            }
        }
        xml += "</Types>"
        return xml
    }

    func buildRootRelsXML() -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            + "<Relationship Id=\"rId1\" "
            + "Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" "
            + "Target=\"xl/workbook.xml\"/>"
            + "</Relationships>"
    }

    func buildStylesXML() -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<styleSheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
            + "<numFmts count=\"1\"><numFmt numFmtId=\"164\" formatCode=\"yyyy-mm-dd\"/></numFmts>"
            + "<fonts count=\"1\"><font><sz val=\"11\"/><name val=\"Calibri\"/></font></fonts>"
            + "<fills count=\"2\"><fill><patternFill patternType=\"none\"/></fill>"
            + "<fill><patternFill patternType=\"gray125\"/></fill></fills>"
            + "<borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders>"
            + "<cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs>"
            + "<cellXfs count=\"2\">"
            + "<xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\"/>"
            + "<xf numFmtId=\"164\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyNumberFormat=\"1\"/>"
            + "</cellXfs>"
            + "<cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles>"
            + "</styleSheet>"
    }

    func buildWorkbookXML() -> String {
        var bytes: [UInt8] = []
        let header = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" "
            + "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">"
            + "<workbookPr date1904=\"\(uses1904DateSystem ? "1" : "0")\"/>"
            + "<sheets>"
        bytes.append(contentsOf: header.utf8)
        for (offset, name) in sheetNames.enumerated() {
            let sheetNumber = offset + 1
            bytes.append(contentsOf: "<sheet name=\"".utf8)
            OOXMLXStringCodec.appendEscapedXMLAttribute(name, into: &bytes)
            bytes.append(contentsOf: "\" sheetId=\"\(sheetNumber)\" r:id=\"rId\(sheetNumber)\"/>".utf8)
        }
        bytes.append(contentsOf: "</sheets></workbook>".utf8)
        return String(decoding: bytes, as: UTF8.self)
    }

    func buildWorkbookRelsXML() -> String {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        for idx in 1...sheetNames.count {
            xml += "<Relationship Id=\"rId\(idx)\" "
                + "Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" "
                + "Target=\"worksheets/sheet\(idx).xml\"/>"
        }
        let stylesRelId = sheetNames.count + 1
        xml += "<Relationship Id=\"rId\(stylesRelId)\" "
            + "Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" "
            + "Target=\"styles.xml\"/>"
        if hasDynamicArrays || !richErrors.isEmpty {
            xml += "<Relationship Id=\"rId\(stylesRelId + 1)\" "
                + "Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/sheetMetadata\" "
                + "Target=\"metadata.xml\"/>"
        }
        if !richErrors.isEmpty {
            for (index, part) in RichErrorWriter.Part.allCases.enumerated() {
                xml += "<Relationship Id=\"rId\(stylesRelId + index + 2)\" Type=\"\(part.relationship)\" Target=\"\(part.target)\"/>"
            }
        }
        return xml + "</Relationships>"
    }
}

// MARK: - StreamingXLSXWriter Binary ZIP32 / ZIP64 Framing

private extension StreamingXLSXWriter {
    /// 20-byte vendor placeholder reserved in seekable file mode so the LFH can be upgraded in-place to ZIP64 if >4 GiB.
    static func makeReservedSeekablePlaceholderExtra() -> Data {
        var extra = Data(capacity: 20)
        appendUInt16LE(0x5853, into: &extra)
        appendUInt16LE(16, into: &extra)
        extra.append(Data(repeating: 0, count: 16))
        return extra
    }

    func writeBufferedXMLPart(name: String, xml: String) throws {
        let rawBytes = Array(xml.utf8)
        var crc = IncrementalCRC32()
        crc.update(rawBytes)
        var deflater = IncrementalRawDeflater()
        var compressed = Data()
        try deflater.compress(rawBytes) { compressed.append($0) }
        try deflater.finish { compressed.append($0) }

        let headerOffset = currentOffset
        let crcVal = crc.checksum
        try writeLocalFileHeader(
            name: name,
            versionNeeded: 20,
            gpbf: 0x0800,
            crc32: crcVal,
            compressed: UInt32(compressed.count),
            uncompressed: UInt32(rawBytes.count),
            extra: Data()
        )
        try writeRawBytes(compressed)
        centralEntries.append(
            ZipCentralEntry(
                name: name,
                gpbf: 0x0800,
                crc32: crcVal,
                compressedSize: UInt64(compressed.count),
                uncompressedSize: UInt64(rawBytes.count),
                localHeaderOffset: headerOffset
            )
        )
    }

    func writeLocalFileHeader(
        name: String,
        versionNeeded: UInt16 = 20,
        gpbf: UInt16,
        crc32: UInt32 = 0,
        compressed: UInt32 = 0,
        uncompressed: UInt32 = 0,
        extra: Data = Data()
    ) throws {
        let nameBytes = Data(name.utf8)
        var header = Data(capacity: 30 + nameBytes.count + extra.count)
        Self.appendUInt32LE(0x0403_4B50, into: &header)
        Self.appendUInt16LE(versionNeeded, into: &header)
        Self.appendUInt16LE(gpbf, into: &header)
        Self.appendUInt16LE(8, into: &header)
        Self.appendUInt16LE(0x0000, into: &header)
        Self.appendUInt16LE(0x0021, into: &header)
        Self.appendUInt32LE(crc32, into: &header)
        Self.appendUInt32LE(compressed, into: &header)
        Self.appendUInt32LE(uncompressed, into: &header)
        Self.appendUInt16LE(UInt16(nameBytes.count), into: &header)
        Self.appendUInt16LE(UInt16(extra.count), into: &header)
        header.append(nameBytes)
        header.append(extra)
        try writeRawBytes(header)
    }

    func patchSeekableLocalHeader(sheet: ActiveSheetState, crc32: UInt32) throws {
        #if !os(WASI)
        guard let handle = fileHandle else { return }
        try OfficeError.accessingFile("Cannot write the workbook") {
            try patchLocalHeader(sheet: sheet, crc32: crc32, with: handle)
        }
        #else
        _ = (sheet, crc32)
        #endif
    }

    #if !os(WASI)
    private func patchLocalHeader(sheet: ActiveSheetState, crc32: UInt32, with handle: FileHandle) throws {
        let endPosition = currentOffset
        let needsZip64 = sheet.uncompressedBytes >= 0xFFFF_FFFF || sheet.compressedBytes >= 0xFFFF_FFFF
        if needsZip64 {
            var verBuf = Data()
            Self.appendUInt16LE(45, into: &verBuf)
            try handle.seek(toOffset: sheet.localHeaderOffset + 4)
            try handle.write(contentsOf: verBuf)

            var sizesBuf = Data(capacity: 12)
            Self.appendUInt32LE(crc32, into: &sizesBuf)
            Self.appendUInt32LE(0xFFFF_FFFF, into: &sizesBuf)
            Self.appendUInt32LE(0xFFFF_FFFF, into: &sizesBuf)
            try handle.seek(toOffset: sheet.localHeaderOffset + 14)
            try handle.write(contentsOf: sizesBuf)

            var zip64Extra = Data(capacity: 20)
            Self.appendUInt16LE(0x0001, into: &zip64Extra)
            Self.appendUInt16LE(16, into: &zip64Extra)
            Self.appendUInt64LE(sheet.uncompressedBytes, into: &zip64Extra)
            Self.appendUInt64LE(sheet.compressedBytes, into: &zip64Extra)
            let extraOffset = sheet.localHeaderOffset + 30 + UInt64(sheet.entryName.utf8.count)
            try handle.seek(toOffset: extraOffset)
            try handle.write(contentsOf: zip64Extra)
        } else {
            var patch = Data(capacity: 12)
            Self.appendUInt32LE(crc32, into: &patch)
            Self.appendUInt32LE(UInt32(sheet.compressedBytes), into: &patch)
            Self.appendUInt32LE(UInt32(sheet.uncompressedBytes), into: &patch)
            try handle.seek(toOffset: sheet.localHeaderOffset + 14)
            try handle.write(contentsOf: patch)
        }
        try handle.seek(toOffset: endPosition)
    }
    #endif

    /// The sizes that follow a worksheet when its header is already gone. Excel refuses the ZIP64 form for a sheet of any size.
    func writeDataDescriptor(crc32: UInt32, compressed: UInt64, uncompressed: UInt64) throws {
        guard let compressed = UInt32(exactly: compressed), let uncompressed = UInt32(exactly: uncompressed),
              uncompressed != .max, compressed != .max else {
            throw OfficeError.limitExceeded("A worksheet of 4 GB or more needs a file as its destination")
        }
        var descriptor = Data(capacity: 16)
        Self.appendUInt32LE(0x0807_4B50, into: &descriptor)
        Self.appendUInt32LE(crc32, into: &descriptor)
        Self.appendUInt32LE(compressed, into: &descriptor)
        Self.appendUInt32LE(uncompressed, into: &descriptor)
        try writeRawBytes(descriptor)
    }

    func emitCentralDirectoryAndEndRecord() throws {
        let cdStart = currentOffset
        for entry in centralEntries {
            try writeCentralDirectoryEntry(entry)
        }
        let cdSize = currentOffset - cdStart
        let totalCount = UInt64(centralEntries.count)
        let requiresZip64 = totalCount >= 0xFFFF || cdSize >= 0xFFFF_FFFF || cdStart >= 0xFFFF_FFFF

        if requiresZip64 {
            let zip64EocdOffset = currentOffset
            var eocd64 = Data(capacity: 76)
            Self.appendUInt32LE(0x0606_4B50, into: &eocd64)
            Self.appendUInt64LE(44, into: &eocd64)
            Self.appendUInt16LE(45, into: &eocd64)
            Self.appendUInt16LE(45, into: &eocd64)
            Self.appendUInt32LE(0, into: &eocd64)
            Self.appendUInt32LE(0, into: &eocd64)
            Self.appendUInt64LE(totalCount, into: &eocd64)
            Self.appendUInt64LE(totalCount, into: &eocd64)
            Self.appendUInt64LE(cdSize, into: &eocd64)
            Self.appendUInt64LE(cdStart, into: &eocd64)
            Self.appendUInt32LE(0x0706_4B50, into: &eocd64)
            Self.appendUInt32LE(0, into: &eocd64)
            Self.appendUInt64LE(zip64EocdOffset, into: &eocd64)
            Self.appendUInt32LE(1, into: &eocd64)
            try writeRawBytes(eocd64)
        }

        var eocd = Data(capacity: 22)
        Self.appendUInt32LE(0x0605_4B50, into: &eocd)
        Self.appendUInt16LE(0, into: &eocd)
        Self.appendUInt16LE(0, into: &eocd)
        let count16 = totalCount >= 0xFFFF ? UInt16.max : UInt16(totalCount)
        Self.appendUInt16LE(count16, into: &eocd)
        Self.appendUInt16LE(count16, into: &eocd)
        Self.appendUInt32LE(cdSize >= 0xFFFF_FFFF ? UInt32.max : UInt32(cdSize), into: &eocd)
        Self.appendUInt32LE(cdStart >= 0xFFFF_FFFF ? UInt32.max : UInt32(cdStart), into: &eocd)
        Self.appendUInt16LE(0, into: &eocd)
        try writeRawBytes(eocd)
    }

    func writeCentralDirectoryEntry(_ entry: ZipCentralEntry) throws {
        let overUncomp = entry.uncompressedSize >= 0xFFFF_FFFF
        let overComp = entry.compressedSize >= 0xFFFF_FFFF
        let overOffset = entry.localHeaderOffset >= 0xFFFF_FFFF
        var extraPayload = Data()
        if overUncomp {
            Self.appendUInt64LE(entry.uncompressedSize, into: &extraPayload)
        }
        if overComp {
            Self.appendUInt64LE(entry.compressedSize, into: &extraPayload)
        }
        if overOffset {
            Self.appendUInt64LE(entry.localHeaderOffset, into: &extraPayload)
        }
        var extra = Data()
        if !extraPayload.isEmpty {
            Self.appendUInt16LE(0x0001, into: &extra)
            Self.appendUInt16LE(UInt16(extraPayload.count), into: &extra)
            extra.append(extraPayload)
        }

        let nameBytes = Data(entry.name.utf8)
        let version: UInt16 = extra.isEmpty ? 20 : 45
        var record = Data(capacity: 46 + nameBytes.count + extra.count)
        Self.appendUInt32LE(0x0201_4B50, into: &record)
        Self.appendUInt16LE(version, into: &record)
        Self.appendUInt16LE(version, into: &record)
        Self.appendUInt16LE(entry.gpbf, into: &record)
        Self.appendUInt16LE(8, into: &record)
        Self.appendUInt16LE(0x0000, into: &record)
        Self.appendUInt16LE(0x0021, into: &record)
        Self.appendUInt32LE(entry.crc32, into: &record)
        Self.appendUInt32LE(overComp ? UInt32.max : UInt32(entry.compressedSize), into: &record)
        Self.appendUInt32LE(overUncomp ? UInt32.max : UInt32(entry.uncompressedSize), into: &record)
        Self.appendUInt16LE(UInt16(nameBytes.count), into: &record)
        Self.appendUInt16LE(UInt16(extra.count), into: &record)
        Self.appendUInt16LE(0, into: &record)
        Self.appendUInt16LE(0, into: &record)
        Self.appendUInt16LE(0, into: &record)
        Self.appendUInt32LE(0, into: &record)
        Self.appendUInt32LE(overOffset ? UInt32.max : UInt32(entry.localHeaderOffset), into: &record)
        record.append(nameBytes)
        record.append(extra)
        try writeRawBytes(record)
    }

    func writeRawBytes(_ data: Data) throws {
        guard !data.isEmpty else { return }
        guard !hasFailed else { throw OfficeError.fileAccess("The workbook is not complete, because writing it failed before") }
        hasFailed = true
        #if !os(WASI)
        if let handle = fileHandle {
            try OfficeError.accessingFile("Cannot write the workbook") { try handle.write(contentsOf: data) }
        }
        #endif
        try sink?(data)
        hasFailed = false
        currentOffset += UInt64(data.count)
    }

    static func appendUInt16LE(_ value: UInt16, into data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    static func appendUInt32LE(_ value: UInt32, into data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    static func appendUInt64LE(_ value: UInt64, into data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
}
