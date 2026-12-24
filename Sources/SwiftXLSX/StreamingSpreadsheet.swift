import Foundation
import SwiftOfficeCore

private typealias XMLElement = SwiftOfficeCore.XMLElement
private typealias XMLDocument = SwiftOfficeCore.XMLDocument

// MARK: - Pull-Based Streaming XLSX Row and Incremental Row Stream

/// The attributes of `<f>` for an array formula or a data table, and the cell that had them.
struct StreamingArray: Sendable, Equatable {
    let address: CellAddress
    let attributes: [XMLAttribute]

    /// `ref`, moved along with the cell.
    func range(startingAt start: CellAddress) -> String {
        let ref = attributes.first { $0.name == "ref" }?.value
        guard let range = ref.flatMap({ try? CellRange($0) })?.normalized, range.start == address else { return start.description }
        let row = start.row + range.rowCount - 1, column = start.column + range.columnCount - 1
        guard row <= CellAddress.maxRow, column <= CellAddress.maxColumn else { return start.description }
        return "\(start):\(CellAddress(uncheckedRow: row, column: column))"
    }
}

/// One populated cell in a streamed row. Column numbers start at one.
public struct StreamingCell: Sendable, Equatable {
    public let column: Int
    public let value: CellValue
    /// With or without `=` when writing. A reader gives it without.
    public let formula: String?
    /// Set by the reader for a formula that fills several cells, so that writing the cell again keeps that.
    var array: StreamingArray?
    /// Set by the reader: whether the file marks the formula as a dynamic array. `nil` for a formula of the caller.
    var isDynamic: Bool?

    public init(column: Int, value: CellValue, formula: String? = nil) {
        self.column = column
        self.value = value
        self.formula = formula
    }
}

/// One row of a worksheet, with only the cells that have content.
public struct StreamingRow: Sendable, Equatable {
    /// Row number, counted from 1. Empty rows are left out, so numbers can be missing.
    public let rowIndex: Int
    /// From left to right.
    public let cells: [StreamingCell]

    public init(rowIndex: Int, cells: [StreamingCell]) {
        self.rowIndex = rowIndex
        self.cells = cells
    }

    /// The value in a column counted from 1, or `.blank` when the row has none.
    public func value(atColumn column: Int) -> CellValue {
        for entry in cells where entry.column == column {
            return entry.value
        }
        return .blank
    }

    /// The formula in a column counted from 1, without `=`, or `nil`.
    public func formula(atColumn column: Int) -> String? {
        for entry in cells where entry.column == column {
            return entry.formula
        }
        return nil
    }
}

/// The rows of one worksheet, read one at a time. Use `nextRow()` or `for try await`. It can be read only once.
public final class StreamingRowStream: AsyncSequence, AsyncIteratorProtocol, @unchecked Sendable {
    public typealias Element = StreamingRow

    private let lock = NSLock()
    private let archive: LockedStreamingArchive?
    private let scanner: IncrementalWorksheetRowScanner

    init(scanner: IncrementalWorksheetRowScanner, archive: LockedStreamingArchive? = nil) {
        self.scanner = scanner
        self.archive = archive
    }

    /// The next row, or `nil` after the last one. Throws `OfficeError` when the file is damaged or too large.
    public func nextRow() throws -> StreamingRow? {
        lock.lock()
        defer { lock.unlock() }
        return try scanner.nextRow()
    }

    public func next() async throws -> StreamingRow? {
        try nextRow()
    }

    public func makeAsyncIterator() -> StreamingRowStream {
        self
    }
}

// MARK: - True Bounded-Memory Pull-Based Streaming XLSX Reader

/// Reads large `.xlsx` files row by row, so that memory use does not grow with the number of rows. The table of shared
/// strings is kept in memory.
///
/// Files with a password cannot be read. Files with macros are accepted, and their macros are ignored.
public struct StreamingXLSXReader: Sendable {
    private let archive: LockedStreamingArchive
    private let limits: SecurityLimits
    /// In tab order.
    public let sheetNames: [String]
    private let sheetPartPaths: [String]
    public let uses1904DateSystem: Bool
    private let sharedStrings: [String]
    private let dateStyleFlags: [Bool]
    private let richErrors: [Int: RichError]

    public var sheetCount: Int {
        sheetNames.count
    }

    /// Reads the list of sheets and the shared strings. Throws `OfficeError` when the file cannot be read.
    public init(url: URL, limits: SecurityLimits = .standard) throws {
        let zip = try StreamingZIPArchive(url: url, limits: limits)
        let backing = LockedStreamingArchive(zip: zip, limits: limits)
        try self.init(backing: backing, limits: limits)
    }

    public init(data: Data, limits: SecurityLimits = .standard) throws {
        let zip = try StreamingZIPArchive(data: data, limits: limits)
        let backing = LockedStreamingArchive(zip: zip, limits: limits)
        try self.init(backing: backing, limits: limits)
    }

    package init(package: OPCPackage, limits: SecurityLimits = .standard) throws(OfficeError) {
        let backing = LockedStreamingArchive(package: package, limits: limits)
        try self.init(backing: backing, limits: limits)
    }

    private init(backing: LockedStreamingArchive, limits: SecurityLimits) throws(OfficeError) {
        self.archive = backing
        self.limits = limits
        let metadata = try StreamingPackageMetadataLoader.load(from: backing, limits: limits)
        self.sheetNames = metadata.sheetNames
        self.sheetPartPaths = metadata.sheetPartPaths
        self.uses1904DateSystem = metadata.uses1904DateSystem
        self.sharedStrings = metadata.sharedStrings
        self.dateStyleFlags = metadata.dateStyleFlags
        self.richErrors = metadata.richErrors
    }

    /// The rows of the sheet with this zero-based index. Throws `OfficeError.invalidArgument` when there is none.
    public func rows(ofSheetAt sheetIndex: Int = 0) throws -> StreamingRowStream {
        guard sheetPartPaths.indices.contains(sheetIndex) else {
            throw OfficeError.sheetOutOfRange(sheetIndex)
        }
        let partPath = sheetPartPaths[sheetIndex]
        let puller = try archive.openChunkPuller(path: partPath)
        let context = StreamingSheetContext(
            uses1904DateSystem: uses1904DateSystem,
            sharedStrings: sharedStrings,
            dateStyleFlags: dateStyleFlags, richErrors: richErrors
        )
        let scanner = IncrementalWorksheetRowScanner(
            context: context,
            limits: limits,
            nextChunk: puller,
            reopenPuller: { [archive] () throws(OfficeError) in
                try archive.openChunkPuller(path: partPath)
            }
        )
        return StreamingRowStream(scanner: scanner, archive: archive)
    }

    /// The rows of the sheet with this name, matching case. Throws `OfficeError.invalidArgument` when there is
    /// none.
    public func rows(ofSheetNamed sheetName: String) throws -> StreamingRowStream {
        guard let targetIndex = sheetNames.firstIndex(of: sheetName) else {
            throw OfficeError.unknownSheet(sheetName)
        }
        return try rows(ofSheetAt: targetIndex)
    }

    /// Calls `body` for each row of the sheet with this zero-based index, until it gives `false`.
    public func forEachRow(
        ofSheetAt sheetIndex: Int = 0,
        _ body: (StreamingRow) throws -> Bool
    ) throws {
        let stream = try rows(ofSheetAt: sheetIndex)
        while let row = try stream.nextRow() {
            let keepGoing = try body(row)
            if !keepGoing {
                return
            }
        }
    }

    /// Calls `body` for each row of the sheet with this name, until it gives `false`.
    public func forEachRow(
        ofSheetNamed sheetName: String,
        _ body: (StreamingRow) throws -> Bool
    ) throws {
        guard let targetIndex = sheetNames.firstIndex(of: sheetName) else {
            throw OfficeError.unknownSheet(sheetName)
        }
        try forEachRow(ofSheetAt: targetIndex, body)
    }
}

// MARK: - Thread-Safe Locked Streaming Archive Backing

final class LockedStreamingArchive: @unchecked Sendable {
    private enum Storage {
        case zip(StreamingZIPArchive)
        case opc(OPCPackage)
    }

    private let lock = NSLock()
    private let storage: Storage
    private let limits: SecurityLimits
    private var cumulativeUncompressedBytes: UInt64 = 0

    init(zip: StreamingZIPArchive, limits: SecurityLimits) {
        self.storage = .zip(zip)
        self.limits = limits
    }

    init(package: OPCPackage, limits: SecurityLimits) {
        self.storage = .opc(package)
        self.limits = limits
    }

    func hasEntry(_ path: String) -> Bool {
        let normalized = OPCPackage.normalizePartPath(path)
        lock.lock()
        defer { lock.unlock() }
        switch storage {
        case .zip(let zip):
            return zip.hasEntry(normalized)
        case .opc(let pkg):
            return pkg.hasPart(normalized)
        }
    }

    private func recordCumulativeBytes(_ added: Int) throws(OfficeError) {
        guard added > 0 else { return }
        let (next, ov) = cumulativeUncompressedBytes.addingReportingOverflow(UInt64(added))
        if ov || next > UInt64(max(0, limits.maxTotalUncompressedSize)) {
            throw .limitExceeded(
                "Total decompressed archive output exceeds limit (\(limits.maxTotalUncompressedSize) bytes)"
            )
        }
        cumulativeUncompressedBytes = next
    }

    func readSmallXMLDocument(_ path: String) throws(OfficeError) -> SwiftOfficeCore.XMLDocument? {
        let normalized = OPCPackage.normalizePartPath(path)
        let data: Data
        lock.lock()
        switch storage {
        case .zip(let zip):
            guard zip.hasEntry(normalized) else {
                lock.unlock()
                return nil
            }
            do throws(OfficeError) {
                data = try zip.readAllData(path: normalized, chunkSize: 65_536)
                try recordCumulativeBytes(data.count)
            } catch {
                lock.unlock()
                throw error
            }
            lock.unlock()
        case .opc(let pkg):
            guard pkg.hasPart(normalized) else {
                lock.unlock()
                return nil
            }
            do throws(OfficeError) {
                guard let bytes = try pkg.partData(normalized, limits: limits) else {
                    lock.unlock()
                    return nil
                }
                data = bytes
                try recordCumulativeBytes(data.count)
            } catch {
                lock.unlock()
                throw error
            }
            lock.unlock()
        }
        return try XMLTreeParser.parse(data, limits: limits)
    }

    func openChunkPuller(
        path: String,
        chunkSize: Int = 65_536
    ) throws(OfficeError) -> (() throws(OfficeError) -> Data?) {
        let normalized = OPCPackage.normalizePartPath(path)
        lock.lock()
        switch storage {
        case .zip(let zip):
            let stream: StreamingZIPEntryStream
            do throws(OfficeError) {
                stream = try zip.openEntryByteStream(path: normalized, chunkSize: chunkSize)
            } catch {
                lock.unlock()
                throw error
            }
            lock.unlock()
            return { [self] () throws(OfficeError) -> Data? in
                self.lock.lock()
                defer { self.lock.unlock() }
                guard let chunk = try stream.nextChunk() else { return nil }
                try self.recordCumulativeBytes(chunk.count)
                return chunk
            }

        case .opc(let pkg):
            let data: Data
            do throws(OfficeError) {
                guard let partBytes = try pkg.partData(normalized, limits: limits) else {
                    throw .missingPart(normalized)
                }
                data = partBytes
            } catch {
                lock.unlock()
                throw error
            }
            lock.unlock()
            var offset = 0
            return { [self] () throws(OfficeError) -> Data? in
                guard offset < data.count else { return nil }
                let end = min(offset + chunkSize, data.count)
                let slice = Data(data[offset..<end])
                offset = end
                self.lock.lock()
                defer { self.lock.unlock() }
                try self.recordCumulativeBytes(slice.count)
                return slice
            }
        }
    }
}

// MARK: - Dynamic OPC Metadata and Incremental SharedStrings Loader

private struct LoadedStreamingMetadata: Sendable {
    let sheetNames: [String]
    let sheetPartPaths: [String]
    let uses1904DateSystem: Bool
    let sharedStrings: [String]
    let dateStyleFlags: [Bool]
    let richErrors: [Int: RichError]
}

private enum StreamingPackageMetadataLoader {
    private struct ParsedRel {
        let id: String
        let type: String
        let target: String
        let isExternal: Bool
    }

    static func load(
        from archive: LockedStreamingArchive,
        limits: SecurityLimits
    ) throws(OfficeError) -> LoadedStreamingMetadata {
        let workbookPath = try discoverWorkbookPartPath(in: archive)
        guard let workbookDoc = try archive.readSmallXMLDocument(workbookPath) else {
            throw .missingPart(workbookPath)
        }
        guard workbookDoc.root.localName == "workbook" else { throw .wrongFileType("Expected a workbook") }

        let wbRels = try readRelationships(for: workbookPath, in: archive)
        var relTargetsById: [String: String] = [:]
        var externalRelIds: Set<String> = []
        for rel in wbRels {
            if rel.isExternal || rel.target.contains("://") {
                externalRelIds.insert(rel.id)
            } else {
                relTargetsById[rel.id] = OPCPackage.resolveTarget(rel.target, relativeTo: workbookPath)
            }
        }

        let workbookInfo = try parseWorkbookRoot(
            workbookDoc.root,
            workbookPath: workbookPath,
            relTargetsById: relTargetsById,
            externalRelIds: externalRelIds
        )

        let sstPath = findPartPath(
            relationships: wbRels,
            relativeTo: workbookPath,
            typeSuffix: "/sharedStrings"
        )
        let stylesPath = findPartPath(
            relationships: wbRels,
            relativeTo: workbookPath,
            typeSuffix: "/styles"
        ) ?? "/xl/styles.xml"

        let sharedStrings: [String]
        if let sstPath, archive.hasEntry(sstPath) {
            let puller = try archive.openChunkPuller(path: sstPath)
            sharedStrings = try IncrementalSharedStringsScanner.scan(limits: limits, nextChunk: puller)
        } else {
            sharedStrings = []
        }

        let dateStyleFlags = try loadDateStyleFlags(from: archive, path: stylesPath)
        func part(_ suffix: String) throws(OfficeError) -> XMLElement? {
            guard let path = findPartPath(relationships: wbRels, relativeTo: workbookPath, typeSuffix: suffix) else { return nil }
            return try archive.readSmallXMLDocument(path)?.root
        }
        let richErrors = try RichError.read(
            metadata: part("/sheetMetadata"), structures: part("/rdRichValueStructure"), values: part("/rdRichValue")
        )
        return LoadedStreamingMetadata(
            sheetNames: workbookInfo.names,
            sheetPartPaths: workbookInfo.paths,
            uses1904DateSystem: workbookInfo.uses1904,
            sharedStrings: sharedStrings,
            dateStyleFlags: dateStyleFlags, richErrors: richErrors
        )
    }

    private static func discoverWorkbookPartPath(
        in archive: LockedStreamingArchive
    ) throws(OfficeError) -> String {
        let rootRels = try readRelationships(for: "/", in: archive)
        for rel in rootRels where !rel.isExternal {
            if rel.type == OPCRelationshipTypes.officeDocument || rel.type.hasSuffix("/officeDocument") {
                return OPCPackage.resolveTarget(rel.target, relativeTo: "/")
            }
        }
        if archive.hasEntry("/xl/workbook.xml") {
            return "/xl/workbook.xml"
        }
        throw .missingPart("/_rels/.rels")
    }

    private static func relationshipsPartPath(for partPath: String) -> String {
        let normalized = OPCPackage.normalizePartPath(partPath)
        if normalized == "/" || normalized.isEmpty {
            return "/_rels/.rels"
        }
        if let slashIdx = normalized.lastIndex(of: "/") {
            let dir = String(normalized[..<slashIdx])
            let file = String(normalized[normalized.index(after: slashIdx)...])
            return dir.isEmpty ? "/_rels/\(file).rels" : "\(dir)/_rels/\(file).rels"
        }
        return "/_rels/\(normalized).rels"
    }

    private static func readRelationships(
        for partPath: String,
        in archive: LockedStreamingArchive
    ) throws(OfficeError) -> [ParsedRel] {
        let relsPath = relationshipsPartPath(for: partPath)
        guard let relsDoc = try archive.readSmallXMLDocument(relsPath) else {
            return []
        }
        var list: [ParsedRel] = []
        for child in relsDoc.root.children {
            guard case .element(let elem) = child,
                  localTagName(elem.name) == "Relationship" else {
                continue
            }
            guard let id = elem.attribute(localName: "Id"),
                  let type = elem.attribute(localName: "Type"),
                  let target = elem.attribute(localName: "Target") else {
                continue
            }
            let mode = elem.attribute(localName: "TargetMode") ?? ""
            let isExt = mode.caseInsensitiveCompare("External") == .orderedSame
            list.append(ParsedRel(id: id, type: type, target: target, isExternal: isExt))
        }
        return list
    }

    private static func findPartPath(
        relationships: [ParsedRel],
        relativeTo basePath: String,
        typeSuffix: String
    ) -> String? {
        for rel in relationships where !rel.isExternal && rel.type.hasSuffix(typeSuffix) {
            return OPCPackage.resolveTarget(rel.target, relativeTo: basePath)
        }
        return nil
    }

    private static func parseWorkbookRoot(
        _ root: XMLElement,
        workbookPath: String,
        relTargetsById: [String: String],
        externalRelIds: Set<String>
    ) throws(OfficeError) -> (names: [String], paths: [String], uses1904: Bool) {
        var uses1904 = false
        var names: [String] = []
        var paths: [String] = []

        let wbDir: String = {
            if let slashIdx = workbookPath.lastIndex(of: "/") {
                let prefix = String(workbookPath[..<slashIdx])
                return prefix.isEmpty ? "/xl" : prefix
            }
            return "/xl"
        }()

        for child in root.children {
            guard case .element(let element) = child else { continue }
            let tag = localTagName(element.name)
            if tag == "workbookPr" {
                if let dateAttr = element.attribute(localName: "date1904") {
                    uses1904 = dateAttr == "1" || dateAttr.lowercased() == "true"
                }
            } else if tag == "sheets" {
                var fallbackIndex = 1
                for sheetChild in element.children {
                    guard case .element(let sheetElem) = sheetChild,
                          localTagName(sheetElem.name) == "sheet" else {
                        continue
                    }
                    let sheetName = sheetElem.attribute(localName: "name") ?? "Sheet\(fallbackIndex)"
                    let relId = sheetElem.attribute(localName: "id") ?? ""
                    if externalRelIds.contains(relId) {
                        throw .damaged("Worksheet '\(sheetName)' cannot reference external relationship '\(relId)'", part: workbookPath)
                    }
                    let resolved = relTargetsById[relId] ?? "\(wbDir)/worksheets/sheet\(fallbackIndex).xml"
                    names.append(sheetName)
                    paths.append(resolved)
                    fallbackIndex += 1
                }
            }
        }
        return (names, paths, uses1904)
    }

    private static func loadDateStyleFlags(
        from archive: LockedStreamingArchive,
        path: String
    ) throws(OfficeError) -> [Bool] {
        guard archive.hasEntry(path),
              let stylesDoc = try archive.readSmallXMLDocument(path) else {
            return []
        }
        var customFormats: [Int: String] = [:]
        var xfElements: [XMLElement] = []

        for child in stylesDoc.root.children {
            guard case .element(let section) = child else { continue }
            let sectionTag = localTagName(section.name)
            if sectionTag == "numFmts" {
                for fmtChild in section.children {
                    guard case .element(let fmtElem) = fmtChild,
                          localTagName(fmtElem.name) == "numFmt" else {
                        continue
                    }
                    if let idStr = fmtElem.attribute(localName: "numFmtId"),
                       let fmtId = Int(idStr),
                       let code = fmtElem.attribute(localName: "formatCode") {
                        customFormats[fmtId] = code
                    }
                }
            } else if sectionTag == "cellXfs" {
                for xfChild in section.children {
                    if case .element(let xfElem) = xfChild,
                       localTagName(xfElem.name) == "xf" {
                        xfElements.append(xfElem)
                    }
                }
            }
        }

        return xfElements.map { xfElem in
            guard let idText = xfElem.attribute(localName: "numFmtId"),
                  let fmtId = Int(idText) else {
                return false
            }
            if isBuiltInDateFormatId(fmtId) {
                return true
            }
            if let formatCode = customFormats[fmtId] {
                return SpreadsheetFormat.isDate(formatCode)
            }
            return false
        }
    }

    private static func isBuiltInDateFormatId(_ fmtId: Int) -> Bool {
        (14...22).contains(fmtId) || (27...36).contains(fmtId)
            || (45...47).contains(fmtId) || (50...58).contains(fmtId)
    }

    private static func localTagName(_ qualifiedName: String) -> Substring {
        if let colonIndex = qualifiedName.firstIndex(of: ":") {
            return qualifiedName[qualifiedName.index(after: colonIndex)...]
        }
        return Substring(qualifiedName)
    }
}
