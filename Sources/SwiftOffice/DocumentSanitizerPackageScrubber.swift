import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftPPTX
import SwiftXLSX

// MARK: - Package-Level Scrubber

/// Enforces the requested options on the serialized package, so that content the models only carry along
/// (unmodeled parts, both branches of `mc:AlternateContent`, embedded documents) obeys them too.
struct DocumentSanitizerPackageScrubber {
    /// An embedded document may embed another one; deeper nesting than this is refused.
    static let maxEmbeddingDepth = 4

    let options: SanitizeOptions
    let limits: SecurityLimits
    let depth: Int
    let redactions: WorkbookRedactions

    private(set) var report = SanitizeReport()
    private var package = OPCPackage()
    private var format = OfficeFormat.word
    private var modified = false
    private var embeddedRedactions = [String: WorkbookRedactions]()
    /// Lowercased names of the parts that lost their printer settings, which can name printers and computers.
    private var partsWithPrinters = Set<String>()

    var stripsHidden: Bool { options.removesHiddenContent }

    init(options: SanitizeOptions, limits: SecurityLimits, depth: Int, redactions: WorkbookRedactions = WorkbookRedactions()) {
        self.options = options
        self.limits = limits
        self.depth = depth
        self.redactions = redactions
    }

    /// Returns `nil` when every eligible part was checked and nothing had to change.
    mutating func scrub(_ data: Data) throws -> Data? {
        package = try OPCPackage(data: data, limits: limits)
        format = try package.officeFormat(allowMacros: true)
        let hiddenTabIDs = try stripsHidden && format == .spreadsheet ? removeHiddenTabs() : [:]
        try removeRelationships(alsoRemoving: hiddenTabIDs)
        pruneUnreachable()
        try sanitizeEmbeddedDocuments(in: package.partPaths)
        try scrubMarkup(in: package.partPaths)
        if report.removedHiddenShapes > 0 { pruneUnreachable() }
        return modified ? try package.serialize(limits: limits) : nil
    }

    private mutating func pruneUnreachable() {
        for path in Set(package.partPaths).subtracting(package.reachableParts()) {
            package.removePart(path)
            modified = true
        }
    }

    // A rebuild creates new workbooks from the chart caches. Clean those caches while their sources are still available.
    mutating func prepareCharts(in original: inout OPCPackage) throws -> Bool {
        guard options.rebuildsFile, stripsHidden || options.removesExternalLinks else { return false }
        var charts = [String]()
        var books = Set<String>()
        for (source, links) in original.relationshipsByPart {
            guard original.contentType(forPart: source)?.lowercased().contains("chart") == true else { continue }
            charts.append(source)
            for link in links where link.type.hasSuffix("/package") || link.type.hasSuffix("/oleObject") {
                if let path = OPCPackage.resolveInternalTarget(of: link, relativeTo: source) {
                    books.insert(path)
                }
            }
        }
        guard !charts.isEmpty else { return false }
        package = original
        try sanitizeEmbeddedDocuments(in: Array(books))
        try scrubMarkup(in: charts)
        guard report.scrubbedDerivedCaches > 0 else { return false }
        original = package
        return true
    }

    mutating func prepareSlides(from data: Data) throws -> Data? {
        var package = try OPCPackage(data: data, limits: limits)
        var modified = try prepareCharts(in: &package)
        for path in package.partPaths {
            guard var document = try package.sanitizerXMLPart(path, limits: limits) else { continue }
            let decoys = SanitizerDecoys.remove(from: &document.root)
            var removed = 0
            // The presentation model can lose the frame before we can find its indirectly linked SmartArt drawing.
            if stripsHidden, package.relationships(for: path).contains(where: { $0.type.hasSuffix("/diagramData") }) {
                removed = try package.stripHiddenDrawings(in: &document.root, path: path, limits: limits)
                report.removedHiddenShapes += removed
            }
            guard decoys || removed > 0 else { continue }
            try package.setXMLPart(path, contentType: nil, document: document)
            modified = true
        }
        return modified ? try package.serialize(limits: limits) : nil
    }

    // MARK: Relationships

    private static let metadataTypes: Set<String> = ["custom-properties", "customproperties", "thumbnail", "printersettings"]
    /// PowerPoint regenerates these two parts from the cleared model on every save.
    private static let regeneratedMetadataTypes: Set<String> = [
        "core-properties", "coreproperties", "extended-properties", "extendedproperties"
    ]
    private static let annotationTypes: Set<String> = [
        "comments", "commentsextended", "commentsids", "commentsextensible", "people", "commentauthors", "authors",
        "threadedcomment", "person", "revisionheaders", "revisionlog", "usernames", "changesinfo", "revisioninfo"
    ]
    private static let linkTypes: Set<String> = [
        "attachedtemplate", "mailmergesource", "mailmergeheadersource", "recipientdata", "odso", "subdocument", "afchunk",
        "frame", "externallink", "externallinkpath", "connections", "querytable", "volatiledependencies", "webextension",
        "webextensiontaskpanes", "powerpivotdata"
    ]
    private static let hiddenTypes: Set<String> = ["glossarydocument", "powerpivotdata", "tags"]

    private func isRemoved(_ relationship: OPCRelationship, from source: String) throws -> Bool {
        if relationship.isExternal { return options.removesExternalLinks }
        let kind = relationship.type.split(separator: "/").last.map { $0.lowercased() } ?? ""
        if options.removesMetadata {
            if Self.metadataTypes.contains(kind) { return true }
            if format != .presentation && Self.regeneratedMetadataTypes.contains(kind) { return true }
        }
        if options.removesComments && Self.annotationTypes.contains(kind) { return true }
        if options.removesSpeakerNotes && kind == "notesslide" { return true }
        if stripsHidden && Self.hiddenTypes.contains(kind) { return true }
        guard options.removesExternalLinks else { return false }
        if Self.linkTypes.contains(kind) || DocumentSanitizer.isUnresolvableInternalTarget(relationship.target) { return true }
        guard kind == "customxml", let part = OPCPackage.resolveInternalTarget(of: relationship, relativeTo: source) else { return false }
        // Power Query keeps its external queries in a custom XML part.
        return try package.xmlPart(part, limits: limits)?.root.localName == "DataMashup"
    }

    private mutating func removeRelationships(alsoRemoving hiddenTabIDs: [String: Set<String>]) throws {
        for (source, relationships) in package.relationshipsByPart {
            let normalized = OPCPackage.normalizePartPath(source)
            var removed = hiddenTabIDs[normalized.lowercased()] ?? []
            for relationship in relationships where try isRemoved(relationship, from: normalized) {
                removed.insert(relationship.id)
                let kind = relationship.type.lowercased()
                let isLink = relationship.isExternal || Self.linkTypes.contains { kind.hasSuffix("/" + $0) }
                if isLink { report.removedExternalLinks += 1 }
                if kind.hasSuffix("/printersettings") { partsWithPrinters.insert(normalized.lowercased()) }
            }
            guard !removed.isEmpty else { continue }
            package.relationshipsByPart[source] = relationships.filter { !removed.contains($0.id) }
            modified = true
            if options.removesComments, normalized.lowercased().hasPrefix("/ppt/slides/"),
               var slide = try package.xmlPart(normalized, limits: limits), ModernComments.removeLink(from: &slide.root) {
                try package.setXMLPart(normalized, contentType: nil, document: slide)
            }
        }
        // Parts that no relationship reaches can still be found by name.
        guard options.removesExternalLinks else { return }
        for path in package.partPaths {
            let lower = path.lowercased()
            if lower.hasPrefix("/xl/externallinks/") || lower == "/xl/connections.xml" || lower.hasPrefix("/xl/querytables/") {
                package.removePart(path)
                modified = true
            }
        }
    }

    // MARK: Markup

    private mutating func scrubMarkup(in paths: [String]) throws {
        let workbookPath = format == .spreadsheet ? try package.mainPartPath().lowercased() : nil
        // Revision numbers of Word can be in any part.
        let needsEveryPart = options.removesExternalLinks || options.removesImageMetadata || stripsHidden
            || options.removesMetadata && format == .word
        var usedStrings = Set<Int>()
        var sheetNames: Set<String>?
        var drawings = [String: SheetRedactions]()
        if let workbookPath, stripsHidden {
            let sheets = try package.requiredSanitizerXMLPart(workbookPath, limits: limits).root.firstChild(localName: "sheets")
            let tabs = sheets?.children(localName: "sheet") ?? []
            sheetNames = Set(tabs.compactMap { $0.attribute(localName: "name")?.lowercased() })
            for tab in tabs {
                guard let name = tab[attribute: "name"], let removed = redactions.sheets[name.lowercased()],
                      let id = tab.attribute(localName: "id"),
                      let link = package.relationships(for: workbookPath).first(where: { $0.id == id }),
                      let source = OPCPackage.resolveInternalTarget(of: link, relativeTo: workbookPath) else { continue }
                for rel in package.relationships(for: source) where rel.type.hasSuffix("/drawing") {
                    if let path = OPCPackage.resolveInternalTarget(of: rel, relativeTo: source) { drawings[path.lowercased()] = removed }
                }
            }
        }
        let customXML = package.customXMLParts()
        var otherParts = partsWithPrinters
        if let workbookPath { otherParts.insert(workbookPath) }
        for path in paths where needsEveryPart || otherParts.contains(path.lowercased()) {
            // Custom XML is the user's own data, not Office markup: it must parse, but its element names mean nothing here.
            guard var document = try package.sanitizerXMLPart(path, limits: limits),
                  !customXML.contains(path.lowercased()) else { continue }
            if options.removesImageMetadata, document.root.localName == "svg" {
                let original = document.root
                try MediaMetadataScrubber.svg(&document.root, limits: limits, removeLinks: options.removesExternalLinks)
                let bytes = try package.partData(path, limits: limits)
                if document.root != original || bytes?.range(of: Data("<!--".utf8)) != nil {
                    report.removedImageMetadata += 1
                }
                if options.removesExternalLinks { SanitizerSVG.scrub(&document.root, cleanImages: true) }
                let clean = try XMLWriter.serialize(document)
                if clean != bytes {
                    package.setBinaryPart(path, data: clean)
                    modified = true
                }
                continue
            }
            let removed = stripsHidden
                ? try package.stripHiddenDrawings(in: &document.root, path: path, limits: limits, removed: drawings[path.lowercased()]) : 0
            report.removedHiddenShapes += removed
            let source = package.relationships(for: path).lazy.compactMap {
                OPCPackage.resolveInternalTarget(of: $0, relativeTo: path)?.lowercased()
            }.first { embeddedRedactions[$0] != nil }
            var markup = SanitizerMarkup(
                options: options,
                relationshipIDs: Set(package.relationships(for: path).map(\.id)),
                sheetNames: sheetNames,
                redactions: source.flatMap { embeddedRedactions[$0] } ?? redactions
            )
            markup.scrub(&document.root)
            report.scrubbedDerivedCaches += markup.scrubbedDerivedCaches
            usedStrings.formUnion(markup.usedSharedStrings)
            report.removedExternalLinks += markup.removedLinks
            report.removedHiddenItems += markup.removedHiddenItems
            guard markup.changed || removed > 0 else { continue }
            try package.setXMLPart(path, contentType: nil, document: document)
            modified = true
        }
        if let workbookPath, stripsHidden {
            try blankUnusedSharedStrings(keeping: usedStrings, workbookPath: workbookPath)
        }
    }

    /// A removed cell leaves its text in the shared string table. Blanking keeps the other indices valid.
    private mutating func blankUnusedSharedStrings(keeping used: Set<Int>, workbookPath: String) throws {
        guard let relationship = package.relationships(for: workbookPath).first(where: { $0.type.hasSuffix("/sharedStrings") }),
              let path = OPCPackage.resolveInternalTarget(of: relationship, relativeTo: workbookPath),
              var document = try package.xmlPart(path, limits: limits) else { return }
        var index = 0
        var changed = false
        for position in document.root.children.indices {
            guard case .element(let item) = document.root.children[position],
                  item.localName == "si" || item.localName == "sstItem" else { continue }
            if !used.contains(index), !item.textContent.isEmpty {
                let prefix = item.prefix.map { $0 + ":" } ?? ""
                document.root.children[position] = .element(CoreXMLElement(item.name, elements: [CoreXMLElement(prefix + "t")]))
                changed = true
            }
            index += 1
        }
        guard changed else { return }
        try package.setXMLPart(path, contentType: nil, document: document)
        modified = true
    }

    // MARK: Hidden workbook tabs

    /// The workbook model drops hidden worksheets; chart, dialog and macro sheets are only known to the package.
    private mutating func removeHiddenTabs() throws -> [String: Set<String>] {
        let path = try package.mainPartPath()
        var document = try package.requiredSanitizerXMLPart(path, limits: limits)
        guard let position = document.root.children.firstIndex(where: {
            if case .element(let element) = $0 { return element.localName == "sheets" }
            return false
        }), case .element(var sheets) = document.root.children[position] else { return [:] }

        var ids = Set<String>()
        var kept: [CoreXMLElement] = []
        var newIndex: [Int: Int] = [:]
        for (index, sheet) in sheets.children(localName: "sheet").enumerated() {
            if (sheet[attribute: "state"] ?? "visible") == "visible" {
                newIndex[index] = kept.count
                kept.append(sheet)
            } else {
                sheet.attribute(localName: "id").map { _ = ids.insert($0) }
                report.removedHiddenItems += 1
            }
        }
        guard kept.count < sheets.children(localName: "sheet").count, !kept.isEmpty else { return [:] }
        sheets.children = kept.map { .element($0) }
        document.root.children[position] = .element(sheets)
        document.root = Self.renumberingTabs(in: document.root, newIndex)
        try package.setXMLPart(path, contentType: nil, document: document)
        modified = true
        return [path.lowercased(): ids]
    }

    private static func renumberingTabs(in root: CoreXMLElement, _ newIndex: [Int: Int]) -> CoreXMLElement {
        var root = root
        root.children = root.children.map { child in
            guard case .element(var element) = child else { return child }
            if element.localName == "definedNames" {
                element.children = element.children.compactMap { child in
                    guard case .element(var name) = child, let raw = name[attribute: "localSheetId"] else { return child }
                    guard let new = Int(raw).flatMap({ newIndex[$0] }) else { return nil }
                    name[attribute: "localSheetId"] = String(new)
                    return .element(name)
                }
            } else if element.localName == "bookViews" {
                element.children = element.children.map { child in
                    guard case .element(var view) = child else { return child }
                    view.attributes.removeAll { $0.name == "activeTab" || $0.name == "firstSheet" }
                    return .element(view)
                }
            }
            return .element(element)
        }
        return root
    }

    // MARK: Embedded documents

    private mutating func sanitizeEmbeddedDocuments(in paths: [String]) throws {
        for path in paths {
            guard let data = try package.partData(path, limits: limits) else { continue }
            if options.removesImageMetadata, let clean = try MediaMetadataScrubber.raster(data, limits: limits), clean != data {
                package.setBinaryPart(path, data: clean)
                report.removedImageMetadata += 1
                modified = true
                continue
            }
            guard data.starts(with: [0x50, 0x4B, 0x03, 0x04]),
                  let inner = try Self.embeddedOfficePackage(data, limits: limits) else { continue }
            guard depth < Self.maxEmbeddingDepth else {
                throw OfficeError.limitExceeded("Embedded documents are nested deeper than \(Self.maxEmbeddingDepth) levels")
            }
            var document = inner
            let innerReport: SanitizeReport
            if stripsHidden, case .spreadsheet(var book) = document {
                var removed = WorkbookRedactions(book)
                innerReport = try DocumentSanitizer.sanitizeWorkbook(
                    &book, options: options, limits: limits, depth: depth + 1, redactions: &removed
                )
                embeddedRedactions[path.lowercased()] = removed
                document = .spreadsheet(book)
            } else {
                innerReport = try document.sanitize(options: options, limits: limits, depth: depth + 1)
            }
            let clean = try document.data()
            guard clean != data else { continue }
            package.setBinaryPart(path, data: clean)
            report.add(innerReport)
            modified = true
        }
    }

    /// `nil` for ZIP files that are not a Word, Excel or PowerPoint OOXML document.
    private static func embeddedOfficePackage(_ data: Data, limits: SecurityLimits) throws -> OfficeDocument? {
        let package: OPCPackage
        do {
            package = try OPCPackage(data: data, limits: limits)
        } catch {
            // A pattern in the `catch` itself crashes Swift compilers that are built with assertions, as on Windows.
            // Any ZIP file can be embedded. One with content types is a document, and keeping it unchecked is not safe.
            if error == .missingPart("[Content_Types].xml") { return nil }
            throw error
        }
        guard package.relationships(for: "/").contains(where: { $0.type.hasSuffix("/officeDocument") }) else { return nil }
        do {
            _ = try package.officeVariant()
        } catch {
            // Such as `.xlsb` or a drawing of Visio.
            if case .wrongFileType = error { return nil }
            throw error
        }
        return try OfficeDocument(data: data, limits: limits, allowMacros: true)
    }
}

// MARK: - Package Queries

extension OPCPackage {
    mutating func stripHiddenDrawings(
        in root: inout CoreXMLElement, path: String, limits: SecurityLimits, removed: SheetRedactions? = nil
    ) throws -> Int {
        let original = root
        let count = SanitizerMarkup.stripHiddenDrawings(in: &root, removed: removed)
        guard count > 0 else { return 0 }
        var retained = Self.relationshipIDs(in: root)
        var dropped = Self.relationshipIDs(in: original).subtracting(retained)
        let links = relationships(for: path)
        let drawings = links.filter { $0.type.hasSuffix("/diagramDrawing") }
        let drawingIDs = Set(drawings.map(\.id))
        var paired = [String: String]()
        for drawing in drawings {
            if let target = Self.resolveInternalTarget(of: drawing, relativeTo: path) {
                paired[target.lowercased()] = drawing.id
            }
        }
        // A model's dataModelExt can name a drawing relationship on the frame owner, not on the model.
        for link in links where !drawings.isEmpty && link.type.hasSuffix("/diagramData") {
            guard let model = Self.resolveInternalTarget(of: link, relativeTo: path),
                  let data = try xmlPart(model, limits: limits) else { continue }
            var ids = Self.relationshipIDs(in: data.root, modelOnly: true).intersection(drawingIDs)
            if ids.isEmpty, let slash = model.lastIndex(of: "/") {
                let name = model[model.index(after: slash)...].lowercased()
                let sibling = model[...slash].lowercased() + "drawing" + name.dropFirst(4)
                if name.hasPrefix("data"), let id = paired[sibling] { ids.insert(id) }
            }
            if dropped.contains(link.id) { dropped.formUnion(ids) } else { retained.formUnion(ids) }
        }
        relationshipsByPart[path]?.removeAll { dropped.contains($0.id) && !retained.contains($0.id) }
        return count
    }

    private static func relationshipIDs(in root: CoreXMLElement, modelOnly: Bool = false) -> Set<String> {
        var ids = Set<String>()
        func collect(_ element: CoreXMLElement, outer: [String: String]) {
            let scope = SanitizerNamespace.scope(of: element, in: outer)
            if element.localName == "dataModelExt", let id = element[attribute: "relId"] { ids.insert(id) }
            for attr in element.attributes where !modelOnly && SanitizerMarkup.isRelationshipReference(attr, scope: scope) {
                ids.insert(attr.value)
            }
            for child in element.elementChildren { collect(child, outer: scope) }
        }
        collect(root, outer: ["r": OPCNamespaces.relationships, "o": SanitizerNamespace.vmlOffice])
        return ids
    }

    func mainPartPath() throws(OfficeError) -> String {
        guard let main = relationships(for: "/").first(where: { !$0.isExternal && $0.type.hasSuffix("/officeDocument") }),
              let path = Self.resolveInternalTarget(of: main, relativeTo: "/") else {
            throw .missingPart("officeDocument")
        }
        return path
    }

    /// Paths of the parts that internal relationships reach from the package root.
    func reachableParts() -> Set<String> {
        var canonical: [String: String] = [:]
        for path in partPaths { canonical[path.lowercased()] = path }
        var found = Set<String>()
        var pending = ["/"]
        while let source = pending.popLast() {
            for relationship in relationships(for: source) {
                guard let target = Self.resolveInternalTarget(of: relationship, relativeTo: source),
                      let path = canonical[target.lowercased()], found.insert(path).inserted else { continue }
                pending.append(path)
            }
        }
        return found
    }

    /// Lowercased paths of the parts that are only used as custom XML. Any part can lie in the `customXml` folder.
    func customXMLParts() -> Set<String> {
        var markup = Set<String>()
        for (source, relationships) in relationshipsByPart {
            for relationship in relationships {
                let kind = relationship.type.split(separator: "/").last?.lowercased() ?? ""
                guard kind != "customxml", kind != "customxmlprops",
                      let target = Self.resolveInternalTarget(of: relationship, relativeTo: source) else { continue }
                markup.insert(target.lowercased())
            }
        }
        return Set(partPaths.map { $0.lowercased() }.filter { $0.hasPrefix("/customxml/") && !markup.contains($0) })
    }

    /// Whether the part's name or content type says it is XML, in which case it must parse.
    func isSanitizerXMLPart(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        if ext == "xml" { return true }
        guard let type = contentType(forPart: path) else { return false }
        let mime = type.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces).lowercased()
        return mime == "application/xml" || mime == "text/xml" || mime.hasSuffix("+xml")
    }

    /// Reads a part as XML. A part that only looks like XML but declares another type may turn out not to be XML.
    func sanitizerXMLPart(_ path: String, limits: SecurityLimits) throws(OfficeError) -> SwiftOfficeCore.XMLDocument? {
        if isSanitizerXMLPart(path) { return try requiredSanitizerXMLPart(path, limits: limits) }
        guard let data = try partData(path, limits: limits) else { return nil }
        let isVML = path.lowercased().hasSuffix(".vml") || contentType(forPart: path)?.lowercased().hasSuffix("vmldrawing") == true
        let skipped: Set<UInt8> = [0xEF, 0xBB, 0xBF, 0xFE, 0xFF, 0x00, 0x20, 0x09, 0x0A, 0x0D]
        let head = data.drop { skipped.contains($0) }.prefix(4_096)
        guard isVML || head.first == 0x3C else { return nil }
        // Office refuses a DTD in its own markup, so this is an HTML page; an SVG image must still be checked.
        let start = String(decoding: head.filter { $0 != 0 }, as: UTF8.self).lowercased()
        if !isVML, start.contains("<!doctype html") { return nil }
        do {
            return try xmlPart(path, limits: limits)
        } catch .damaged(let reason, let part) {
            guard isVML else { return nil }
            // Office writes `<![if gte mso 9]>` and unclosed `<br>` into VML and reads them back leniently.
            let text = String(decoding: data, as: UTF8.self)
                .replacingOccurrences(of: "<!\\[(if [^\\]>]*|endif)\\]>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "<br>", with: "<br/>")
            guard let document = try? XMLTreeParser.parse(Data(text.utf8), partName: path, limits: limits) else {
                throw .damaged(reason, part: part)
            }
            return document
        } catch {
            throw error
        }
    }

    func requiredSanitizerXMLPart(_ path: String, limits: SecurityLimits) throws(OfficeError) -> SwiftOfficeCore.XMLDocument {
        guard let part = try xmlPart(path, limits: limits) else { throw .missingPart(path) }
        return part
    }
}

extension SanitizeReport {
    mutating func add(_ other: SanitizeReport) {
        clearedMetadataFields += other.clearedMetadataFields
        removedComments += other.removedComments
        removedSpeakerNotes += other.removedSpeakerNotes
        removedExternalLinks += other.removedExternalLinks
        removedHiddenItems += other.removedHiddenItems
        removedUnsupportedItems += other.removedUnsupportedItems
        removedRevisions += other.removedRevisions
        removedImageMetadata += other.removedImageMetadata
        removedHiddenShapes += other.removedHiddenShapes
        removedMaskedCells += other.removedMaskedCells
        scrubbedDerivedCaches += other.scrubbedDerivedCaches
    }
}
