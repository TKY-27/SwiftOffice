import Foundation
import SwiftOfficeCore

private typealias XMLElement = SwiftOfficeCore.XMLElement
private typealias XMLDocument = SwiftOfficeCore.XMLDocument

// MARK: - Pull-Based Streaming XLSX Row & Incremental Row Stream

/// A single worksheet row emitted by ``StreamingXLSXReader`` in O(1) row memory.
public struct StreamingRow: Sendable, Equatable {
    public let rowIndex: Int
    public let cells: [(column: Int, value: CellValue, formula: String?)]

    public init(rowIndex: Int, cells: [(column: Int, value: CellValue, formula: String?)]) {
        self.rowIndex = rowIndex
        self.cells = cells
    }

    public static func == (lhs: StreamingRow, rhs: StreamingRow) -> Bool {
        guard lhs.rowIndex == rhs.rowIndex, lhs.cells.count == rhs.cells.count else {
            return false
        }
        for index in lhs.cells.indices {
            let leftCell = lhs.cells[index]
            let rightCell = rhs.cells[index]
            if leftCell.column != rightCell.column
                || leftCell.value != rightCell.value
                || leftCell.formula != rightCell.formula {
                return false
            }
        }
        return true
    }

    /// Returns the cell value at the 1-based column index, or `.blank` if absent.
    public func value(atColumn column: Int) -> CellValue {
        for entry in cells where entry.column == column {
            return entry.value
        }
        return .blank
    }

    /// Returns the formula string at the 1-based column index, if present.
    public func formula(atColumn column: Int) -> String? {
        for entry in cells where entry.column == column {
            return entry.formula
        }
        return nil
    }
}

/// Pull-based incremental worksheet `<row>` stream backed by 64 KB `StreamingZIPEntryStream` chunks.
/// Supports both synchronous `while let row = try stream.nextRow()` and `for try await row in stream`.
public final class StreamingRowStream: AsyncSequence, AsyncIteratorProtocol, @unchecked Sendable {
    public typealias Element = StreamingRow

    private let lock = NSLock()
    private let archive: LockedStreamingArchive?
    private let scanner: IncrementalWorksheetRowScanner

    init(scanner: IncrementalWorksheetRowScanner, archive: LockedStreamingArchive? = nil) {
        self.scanner = scanner
        self.archive = archive
    }

    /// Pulls and parses the next `<row>...</row>` from the underlying 64 KB deflate stream in O(1) memory.
    public func nextRow() throws(OfficeError) -> StreamingRow? {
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

// MARK: - True O(1) Bounded-Memory Pull-Based Streaming XLSX Reader

/// Pull-based `.xlsx` worksheet reader backed by `StreamingZIPArchive` and 64 KB incremental
/// DEFLATE decompression without loading the archive or worksheet XML into memory.
public struct StreamingXLSXReader: Sendable {
    private let archive: LockedStreamingArchive
    private let limits: SecurityLimits
    public let sheetNames: [String]
    private let sheetPartPaths: [String]
    public let uses1904DateSystem: Bool
    private let sharedStrings: [String]
    private let dateStyleFlags: [Bool]

    public var sheetCount: Int {
        sheetNames.count
    }

    public init(url: URL, limits: SecurityLimits = .standard) throws(OfficeError) {
        let zip = try StreamingZIPArchive(url: url, limits: limits)
        let backing = LockedStreamingArchive(zip: zip, limits: limits)
        try self.init(backing: backing, limits: limits)
    }

    public init(data: Data, limits: SecurityLimits = .standard) throws(OfficeError) {
        let zip = try StreamingZIPArchive(data: data, limits: limits)
        let backing = LockedStreamingArchive(zip: zip, limits: limits)
        try self.init(backing: backing, limits: limits)
    }

    public init(package: OPCPackage, limits: SecurityLimits = .standard) throws(OfficeError) {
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
    }

    /// Opens a pull-based incremental 64 KB row stream for the worksheet at `sheetIndex` (0-based).
    public func rows(sheetIndex: Int = 0) throws(OfficeError) -> StreamingRowStream {
        guard sheetPartPaths.indices.contains(sheetIndex) else {
            throw .missingRequiredPart("Worksheet index \(sheetIndex) out of bounds (0..<\(sheetCount))")
        }
        let partPath = sheetPartPaths[sheetIndex]
        let puller = try archive.openChunkPuller(path: partPath)
        let context = StreamingSheetContext(
            uses1904DateSystem: uses1904DateSystem,
            sharedStrings: sharedStrings,
            dateStyleFlags: dateStyleFlags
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

    /// Convenience alias for ``rows(sheetIndex:)``.
    public func openRowStream(inSheet sheetIndex: Int = 0) throws(OfficeError) -> StreamingRowStream {
        try rows(sheetIndex: sheetIndex)
    }

    /// Opens a pull-based incremental 64 KB row stream for the worksheet named `sheetName`.
    public func rows(named sheetName: String) throws(OfficeError) -> StreamingRowStream {
        guard let targetIndex = sheetNames.firstIndex(of: sheetName) else {
            throw .missingRequiredPart("Worksheet named '\(sheetName)' not found")
        }
        return try rows(sheetIndex: targetIndex)
    }

    /// Streams rows of the worksheet at `sheetIndex` (0-based) in document order in O(1) bounded memory.
    /// Returning `false` from `body` stops iteration immediately without inflating remaining chunks.
    public func forEachRow(
        inSheet sheetIndex: Int = 0,
        _ body: (StreamingRow) throws -> Bool
    ) throws {
        let stream = try rows(sheetIndex: sheetIndex)
        while let row = try stream.nextRow() {
            let keepGoing = try body(row)
            if !keepGoing {
                return
            }
        }
    }

    /// Streams rows of the worksheet matching `sheetName` in O(1) bounded memory.
    public func forEachRow(
        named sheetName: String,
        _ body: (StreamingRow) throws -> Bool
    ) throws {
        guard let targetIndex = sheetNames.firstIndex(of: sheetName) else {
            throw OfficeError.missingRequiredPart("Worksheet named '\(sheetName)' not found")
        }
        try forEachRow(inSheet: targetIndex, body)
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
            throw .securityLimitExceeded(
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
                    throw .missingRequiredPart(normalized)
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

// MARK: - Dynamic OPC Metadata & Incremental SharedStrings Loader

private struct LoadedStreamingMetadata: Sendable {
    let sheetNames: [String]
    let sheetPartPaths: [String]
    let uses1904DateSystem: Bool
    let sharedStrings: [String]
    let dateStyleFlags: [Bool]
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
            throw .missingRequiredPart(workbookPath)
        }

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
        return LoadedStreamingMetadata(
            sheetNames: workbookInfo.names,
            sheetPartPaths: workbookInfo.paths,
            uses1904DateSystem: workbookInfo.uses1904,
            sharedStrings: sharedStrings,
            dateStyleFlags: dateStyleFlags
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
        throw .missingRequiredPart("/_rels/.rels")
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
                        throw .malformedXML(
                            part: workbookPath,
                            reason: "Worksheet '\(sheetName)' cannot reference external relationship '\(relId)'"
                        )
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
