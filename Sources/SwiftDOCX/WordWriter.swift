import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension WordDocument {
    /// Serializes the document as an OOXML WordprocessingML package. An imported, unedited document
    /// is returned byte-for-byte; text-only edits patch `<w:t>` nodes in place; structural edits
    /// preserve unrelated parts, untouched headers/footers/charts, and preserved XML subtrees.
    public func data(limits: SecurityLimits = .standard) throws(OfficeError) -> Data {
        if let sourcePackage {
            if isUnmodifiedSinceImport() { return sourcePackage }
            if let patched = try patchedSource(limits: limits) { return patched }
        }
        var writer = try WordWriter(document: self, limits: limits)
        return try writer.serialize()
    }

    public func write(to url: URL, limits: SecurityLimits = .standard) throws(OfficeError) {
        guard url.isFileURL else { throw .ioError("A local file URL is required") }
        let bytes = try data(limits: limits)
        try SharedAtomicFileWriter.write(bytes, to: url)
    }
}

enum WordContentTypes {
    static let document = "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"
    static let styles = "application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"
    static let numbering = "application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"
    static let header = "application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml"
    static let footer = "application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"
    static let footnotes = "application/vnd.openxmlformats-officedocument.wordprocessingml.footnotes+xml"
    static let endnotes = "application/vnd.openxmlformats-officedocument.wordprocessingml.endnotes+xml"
    static let comments = "application/vnd.openxmlformats-officedocument.wordprocessingml.comments+xml"
    static let settings = "application/vnd.openxmlformats-officedocument.wordprocessingml.settings+xml"
    static let chart = "application/vnd.openxmlformats-officedocument.drawingml.chart+xml"
    static let workbook = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
}

enum WordRelationshipTypes {
    static let base = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
    static let styles = base + "styles"
    static let numbering = base + "numbering"
    static let header = base + "header"
    static let footer = base + "footer"
    static let footnotes = base + "footnotes"
    static let endnotes = base + "endnotes"
    static let comments = base + "comments"
    static let settings = base + "settings"
    static let chart = base + "chart"
    static let package = base + "package"
}

enum WordNamespaces {
    static let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    static let wp = "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
    static let pic = "http://schemas.openxmlformats.org/drawingml/2006/picture"
    static let c = "http://schemas.openxmlformats.org/drawingml/2006/chart"
    static let wps = "http://schemas.microsoft.com/office/word/2010/wordprocessingShape"
    static let w14 = "http://schemas.microsoft.com/office/word/2010/wordml"
    static let declarations: [(String, String)] = [
        ("xmlns:w", w),
        ("xmlns:r", OPCNamespaces.relationships),
        ("xmlns:wp", wp),
        ("xmlns:a", OPCNamespaces.drawingML),
        ("xmlns:pic", pic),
        ("xmlns:c", c),
        ("xmlns:wps", wps),
        ("xmlns:w14", w14)
    ]
}

struct WordCommentSpanTracker {
    var firstPositionByID: [Int: Int] = [:]
    var lastPositionByID: [Int: Int] = [:]
    var cursor = 0

    mutating func nextPosition() -> Int {
        defer { cursor += 1 }
        return cursor
    }

    func startsAt(_ position: Int, candidateIDs: [Int]) -> [Int] {
        var out: [Int] = []
        for cid in candidateIDs where firstPositionByID[cid] == position && !out.contains(cid) {
            out.append(cid)
        }
        return out
    }

    func endsAt(_ position: Int, candidateIDs: [Int]) -> [Int] {
        var out: [Int] = []
        for cid in candidateIDs.reversed() where lastPositionByID[cid] == position && !out.contains(cid) {
            out.append(cid)
        }
        return out
    }

    func hasSpan(for commentID: Int) -> Bool {
        firstPositionByID[commentID] != nil
    }
}

struct WordWriter {
    let document: WordDocument
    let limits: SecurityLimits
    var package: OPCPackage
    let mainPath: String
    let mainContentType: String
    let sourceDocumentRoot: SwiftOfficeCore.XMLElement?

    var styles: WordStyleIDs
    var numbering: WordNumberingBuilder
    var mediaPathByDigest: [MediaKey: String] = [:]
    var drawingID = 1
    var bookmarkID = 1
    var revisionID = 1
    var chartIndex = 1
    var headerIndex = 1
    var footerIndex = 1
    var mediaIndex = 1
    var usedSDTIDs: Set<Int> = []
    var nextSDTID = 1_000_001
    var claimedPreservedParts: Set<String> = []
    var preservedPartRelationshipIDs: [String: String] = [:]
    var tocEntries: [(level: Int, title: String, anchor: String)] = []
    /// Parts whose relationships were dropped; removed at the end if nothing else references them.
    var orphanCandidates: Set<String> = []

    struct MediaKey: Hashable {
        let count: Int
        let head: UInt64
        let tail: UInt64
        let bytes: Data

        init(_ data: Data) {
            self.count = data.count
            var h: UInt64 = 0
            for b in data.prefix(8) { h = (h << 8) | UInt64(b) }
            var t: UInt64 = 0
            for b in data.suffix(8) { t = (t << 8) | UInt64(b) }
            self.head = h
            self.tail = t
            self.bytes = data
        }
    }

    init(document: WordDocument, limits: SecurityLimits) throws(OfficeError) {
        self.document = document
        self.limits = limits
        let effectiveVariant = document.variant.baseFormat == .docx ? document.variant : .docx
        self.mainContentType = effectiveVariant.mainContentType

        if let source = document.sourcePackage {
            package = try OPCPackage(data: source, limits: limits)
            mainPath = try WordReader.mainDocumentPath(in: package, allowMacroAndTemplateVariants: true)
            sourceDocumentRoot = try package.xmlPart(mainPath, limits: limits)?.root
        } else {
            package = OPCPackage()
            mainPath = "/word/document.xml"
            package.addRelationship(from: "/", type: OPCRelationshipTypes.officeDocument, target: "word/document.xml")
            sourceDocumentRoot = nil
        }
        package.overrideContentTypes[mainPath] = mainContentType

        var regenerated = [
            "/image", "/hyperlink", "/header", "/footer", "/chart",
            "/footnotes", "/endnotes", "/comments",
            "/commentsExtended", "/commentsIds", "/commentsExtensible"
        ]
        if document.comments.isEmpty {
            regenerated.append("/people")
        }
        var kept: [OPCRelationship] = []
        for rel in package.relationships(for: mainPath) {
            if regenerated.contains(where: rel.type.hasSuffix) {
                if !rel.isExternal {
                    orphanCandidates.insert(OPCPackage.resolveTarget(rel.target, relativeTo: mainPath))
                }
            } else {
                kept.append(rel)
            }
        }
        package.relationshipsByPart[OPCPackage.normalizePartPath(mainPath)] = kept
        for extPart in ["/word/commentsExtended.xml", "/word/commentsIds.xml", "/word/commentsExtensible.xml"]
        where package.hasPart(extPart) {
            orphanCandidates.insert(extPart)
        }
        if document.comments.isEmpty, package.hasPart("/word/people.xml") {
            orphanCandidates.insert("/word/people.xml")
        }

        styles = try WordStyleIDs(package: &package, mainPath: mainPath, limits: limits)
        numbering = try WordNumberingBuilder(package: package, mainPath: mainPath, limits: limits)

        var (maxDrawingID, maxBookmarkID) = (0, 0)
        Self.scanPreservedIDs(
            in: document, package: package, limits: limits,
            maxDrawing: &maxDrawingID, maxBookmark: &maxBookmarkID
        )
        self.drawingID = maxDrawingID + 1
        self.bookmarkID = maxBookmarkID + 1
    }

    mutating func serialize() throws(OfficeError) -> Data {
        var allSections = document.sections
        protectUntouchedPreservedHeaderFooterParts(in: allSections)
        prepareTOCBookmarksIfNeeded(in: &allSections)
        var bodyComments = Self.buildCommentTracker(for: allSections.flatMap(\.blocks))

        var body: [SwiftOfficeCore.XMLElement] = []
        for (secIdx, section) in allSections.enumerated() {
            let isLastSection = secIdx == allSections.count - 1
            var secElements = try serializeBlocks(
                section.blocks,
                part: mainPath,
                pageTextWidth: section.pageSetup.textWidth,
                comments: &bodyComments
            )
            let sectionBreak: WordSectionBreakType? = secIdx > 0 ? section.breakType : nil
            let sectPr = try sectionProperties(for: section, explicitBreakType: sectionBreak)

            if isLastSection {
                body += secElements
                if body.isEmpty {
                    body.append(SwiftOfficeCore.XMLElement("w:p"))
                }
                body.append(sectPr)
            } else if let lastIdx = secElements.indices.last,
                      secElements[lastIdx].localName == "p",
                      secElements[lastIdx].firstChild(localName: "pPr")?.firstChild(localName: "sectPr") == nil {
                Self.attachSectPr(sectPr, toParagraph: &secElements[lastIdx])
                body += secElements
            } else {
                body += secElements
                body.append(SwiftOfficeCore.XMLElement("w:p", elements: [
                    SwiftOfficeCore.XMLElement("w:pPr", elements: [sectPr])
                ]))
            }
        }

        var root = SwiftOfficeCore.XMLElement(
            "w:document",
            children: [.element(SwiftOfficeCore.XMLElement("w:body", elements: body))]
        )
        WordSchema.finalizeRootNamespaces(on: &root, preserving: sourceDocumentRoot)
        try package.setXMLPart(mainPath, contentType: mainContentType, document: SwiftOfficeCore.XMLDocument(root: root))

        let fnSepIDs = try writeNotesPart(kind: "footnote", notes: document.footnotes)
        let enSepIDs = try writeNotesPart(kind: "endnote", notes: document.endnotes)
        try writeCommentsPart(document.comments)
        try writeSettingsPartIfNeeded(footnoteSeparatorIDs: fnSepIDs, endnoteSeparatorIDs: enSepIDs)
        if !document.properties.isEmpty || document.sourcePackage != nil {
            try package.writeDocumentProperties(document.properties)
        }

        try styles.write(into: &package)
        try numbering.write(into: &package, mainPath: mainPath)
        removeOrphans()
        return try package.serialize(limits: limits)
    }

    private static func attachSectPr(
        _ sectPr: SwiftOfficeCore.XMLElement,
        toParagraph paragraph: inout SwiftOfficeCore.XMLElement
    ) {
        if let pPrIdx = paragraph.children.firstIndex(where: {
            if case .element(let el) = $0 { return el.localName == "pPr" }
            return false
        }), case .element(var pPr) = paragraph.children[pPrIdx] {
            pPr.append(sectPr)
            paragraph.children[pPrIdx] = .element(pPr)
        } else {
            let pPr = SwiftOfficeCore.XMLElement("w:pPr", elements: [sectPr])
            paragraph.children.insert(.element(pPr), at: 0)
        }
    }

    private mutating func prepareTOCBookmarksIfNeeded(in allSections: inout [WordSection]) {
        let hasTOC = allSections.contains { sec in
            sec.blocks.contains { block in
                guard case .paragraph(let para) = block else { return false }
                return para.content.contains { inline in
                    if case .field(let f) = inline, case .toc = f.kind { return true }
                    return false
                }
            }
        }
        guard hasTOC else { return }

        var usedBookmarks = Set<String>()
        for sec in allSections {
            for blk in sec.blocks {
                if case .paragraph(let p) = blk {
                    for bm in p.bookmarks { usedBookmarks.insert(bm) }
                }
            }
        }

        var tocSeq = 1
        var collected: [(level: Int, title: String, anchor: String)] = []
        for sIdx in allSections.indices {
            for bIdx in allSections[sIdx].blocks.indices {
                guard case .paragraph(var para) = allSections[sIdx].blocks[bIdx],
                      case .heading(let rawLvl) = para.style else { continue }
                let title = para.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { continue }
                let anchor: String
                if let existing = para.bookmarks.first {
                    anchor = existing
                } else {
                    while usedBookmarks.contains("_Toc\(tocSeq)") { tocSeq += 1 }
                    anchor = "_Toc\(tocSeq)"
                    tocSeq += 1
                    usedBookmarks.insert(anchor)
                    para.bookmarks.append(anchor)
                    allSections[sIdx].blocks[bIdx] = .paragraph(para)
                }
                collected.append((min(max(rawLvl, 1), 9), title, anchor))
            }
        }
        tocEntries = collected
    }
}

// MARK: - Section Properties, Headers, Footers, Notes, Comments & Orphan Cleanup

extension WordWriter {
    mutating func protectUntouchedPreservedHeaderFooterParts(in sections: [WordSection]) {
        for section in sections {
            let slots: [(String, [WordBlock]?)] = [
                ("header:default", section.header),
                ("header:first", section.firstPageHeader),
                ("header:even", section.evenPageHeader),
                ("footer:default", section.footer),
                ("footer:first", section.firstPageFooter),
                ("footer:even", section.evenPageFooter)
            ]
            for (slotKey, blocks) in slots {
                if let blocks,
                   let preserved = section.preservedHeaderFooters[slotKey],
                   preserved.blocks == blocks,
                   package.hasPart(preserved.partPath) {
                    protectPartAndDependencies(preserved.partPath)
                }
            }
        }
    }

    static func scanPreservedIDs(
        in document: WordDocument,
        package: OPCPackage,
        limits: SecurityLimits,
        maxDrawing: inout Int,
        maxBookmark: inout Int
    ) {
        func walkXML(_ el: SwiftOfficeCore.XMLElement) {
            let local = el.localName
            let isDrawingNode = local == "docPr" || local == "cNvPr"
            let isBookmarkNode = local == "bookmarkStart" || local == "bookmarkEnd"
            if isDrawingNode,
               let idStr = el.attribute(localName: "id"),
               let idVal = Int(idStr), idVal > maxDrawing {
                maxDrawing = idVal
            } else if isBookmarkNode,
                      let idStr = el.attribute(localName: "id"),
                      let idVal = Int(idStr), idVal > maxBookmark {
                maxBookmark = idVal
            }
            for child in el.elementChildren { walkXML(child) }
        }

        func walkInlines(_ inlines: [WordInline]) {
            for inline in inlines {
                switch inline {
                case .preserved(let node):
                    walkXML(node.xml)
                case .math(let math):
                    if let p = math.preservedElement { walkXML(p.xml) }
                case .revision(let rev):
                    walkInlines(rev.content)
                case .shape(let shape):
                    walkBlocks(shape.textBlocks)
                default:
                    break
                }
            }
        }

        func walkBlocks(_ list: [WordBlock]?) {
            guard let list else { return }
            for block in list {
                switch block {
                case .preserved(let node):
                    walkXML(node.xml)
                case .paragraph(let para):
                    walkInlines(para.content)
                case .table(let tbl):
                    for row in tbl.rows {
                        for cell in row.cells { walkBlocks(cell.blocks) }
                    }
                case .pageBreak:
                    break
                }
            }
        }

        var scannedPartPaths = Set<String>()
        for sec in document.sections {
            walkBlocks(sec.blocks)
            walkBlocks(sec.header)
            walkBlocks(sec.footer)
            walkBlocks(sec.firstPageHeader)
            walkBlocks(sec.firstPageFooter)
            walkBlocks(sec.evenPageHeader)
            walkBlocks(sec.evenPageFooter)
            for (_, snap) in sec.preservedHeaderFooters
            where package.hasPart(snap.partPath) && scannedPartPaths.insert(snap.partPath).inserted {
                if let root = try? package.xmlPart(snap.partPath, limits: limits)?.root {
                    walkXML(root)
                }
            }
        }
        for note in document.footnotes { walkBlocks(note.blocks) }
        for note in document.endnotes { walkBlocks(note.blocks) }
        for comment in document.comments { walkBlocks(comment.blocks) }
    }

    mutating func sectionProperties(
        for section: WordSection,
        explicitBreakType: WordSectionBreakType?
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let replaced: Set<String> = [
            "headerReference", "footerReference", "pgSz", "pgMar", "pgBorders",
            "titlePg", "cols", "type", "pgNumType", "textDirection", "bidi"
        ]
        let sourceSectPr = section.preservedSectPr
        let preserved = (sourceSectPr?.elementChildren ?? []).filter { !replaced.contains($0.localName) }
        let sourceCols = sourceSectPr?.firstChild(localName: "cols")

        var children: [SwiftOfficeCore.XMLElement] = preserved

        let headerTriples: [(String, String, [WordBlock]?)] = [
            ("header", "default", section.header),
            ("header", "first", section.firstPageHeader),
            ("header", "even", section.evenPageHeader),
            ("footer", "default", section.footer),
            ("footer", "first", section.firstPageFooter),
            ("footer", "even", section.evenPageFooter)
        ]
        for (kind, refType, partBlocks) in headerTriples {
            guard let partBlocks else { continue }
            let slotKey = "\(kind):\(refType)"
            let id = try headerFooterPart(
                kind: kind,
                slotKey: slotKey,
                section: section,
                blocks: partBlocks,
                pageTextWidth: section.pageSetup.textWidth
            )
            children.append(SwiftOfficeCore.XMLElement("w:\(kind)Reference", [("w:type", refType), ("r:id", id)]))
        }

        if let explicitBreakType, explicitBreakType != .nextPage {
            children.append(SwiftOfficeCore.XMLElement("w:type", [("w:val", explicitBreakType.rawValue)]))
        }

        let page = section.pageSetup
        let margins = page.margins
        var pgSzAttrs = [("w:w", WordXML.twips(page.width)), ("w:h", WordXML.twips(page.height))]
        if page.isLandscape { pgSzAttrs.append(("w:orient", "landscape")) }
        if let code = sourceSectPr?.firstChild(localName: "pgSz")?.attribute(localName: "w:code")
            ?? sourceSectPr?.firstChild(localName: "pgSz")?.attribute(localName: "code") {
            pgSzAttrs.append(("w:code", code))
        }
        children.append(SwiftOfficeCore.XMLElement("w:pgSz", pgSzAttrs))

        children.append(SwiftOfficeCore.XMLElement("w:pgMar", [
            ("w:top", WordXML.twips(margins.top)),
            ("w:right", WordXML.twips(margins.right)),
            ("w:bottom", WordXML.twips(margins.bottom)),
            ("w:left", WordXML.twips(margins.left)),
            ("w:header", WordXML.twips(margins.header)),
            ("w:footer", WordXML.twips(margins.footer)),
            ("w:gutter", WordXML.twips(margins.gutter))
        ]))

        appendPageBordersAndNumbering(for: section, sourceSectPr: sourceSectPr, into: &children)

        if section.columnCount > 1 {
            children.append(SwiftOfficeCore.XMLElement("w:cols", [
                ("w:num", String(section.columnCount)),
                ("w:space", WordXML.twips(section.columnSpacing))
            ]))
        } else if let sourceCols, abs(section.columnSpacing - (sourceCols.points("space") ?? 36)) < 0.05 {
            children.append(sourceCols)
        } else {
            children.append(SwiftOfficeCore.XMLElement("w:cols", [("w:space", WordXML.twips(section.columnSpacing))]))
        }

        if section.differentFirstPage {
            children.append(SwiftOfficeCore.XMLElement("w:titlePg"))
        }

        if let textDir = section.textDirection {
            children.append(SwiftOfficeCore.XMLElement("w:textDirection", [("w:val", textDir.ooxmlValue)]))
        }
        if section.isRightToLeft {
            children.append(SwiftOfficeCore.XMLElement("w:bidi"))
        }

        return SwiftOfficeCore.XMLElement("w:sectPr", elements: WordSchema.sortSectPrChildren(children))
    }

    private func appendPageBordersAndNumbering(
        for section: WordSection,
        sourceSectPr: SwiftOfficeCore.XMLElement?,
        into children: inout [SwiftOfficeCore.XMLElement]
    ) {
        if let pageBorders = section.pageBorders,
           var bdrEl = serializeBorders(name: "w:pgBorders", borders: pageBorders, includeInside: false) {
            let srcPgBdr = sourceSectPr?.firstChild(localName: "pgBorders")
            let offsetFrom = srcPgBdr?.attribute(localName: "offsetFrom") ?? "page"
            var bdrAttrs = [("w:offsetFrom", offsetFrom)]
            if let zOrder = srcPgBdr?.attribute(localName: "zOrder") {
                bdrAttrs.append(("w:zOrder", zOrder))
            }
            if let display = srcPgBdr?.attribute(localName: "display") {
                bdrAttrs.append(("w:display", display))
            }
            bdrEl.attributes = bdrAttrs.map { SwiftOfficeCore.XMLAttribute($0.0, $0.1) }
            children.append(bdrEl)
        } else if let srcPgBdr = sourceSectPr?.firstChild(localName: "pgBorders") {
            children.append(srcPgBdr)
        }

        if let start = section.pageNumberStart {
            var pgNumAttrs = [("w:start", String(start))]
            if let fmt = sourceSectPr?.firstChild(localName: "pgNumType")?.attribute(localName: "fmt") {
                pgNumAttrs.append(("w:fmt", fmt))
            }
            children.append(SwiftOfficeCore.XMLElement("w:pgNumType", pgNumAttrs))
        } else if let srcPgNum = sourceSectPr?.firstChild(localName: "pgNumType") {
            children.append(srcPgNum)
        }
    }

    private mutating func headerFooterPart(
        kind: String,
        slotKey: String,
        section: WordSection,
        blocks: [WordBlock],
        pageTextWidth: Double
    ) throws(OfficeError) -> String {
        if let preserved = section.preservedHeaderFooters[slotKey],
           preserved.blocks == blocks,
           package.hasPart(preserved.partPath) {
            if let existingRelID = preservedPartRelationshipIDs[preserved.partPath] {
                return existingRelID
            }
            protectPartAndDependencies(preserved.partPath)
            let relID = package.addRelationship(
                from: mainPath,
                type: kind == "header" ? WordRelationshipTypes.header : WordRelationshipTypes.footer,
                target: OPCPackage.relativeTarget(to: preserved.partPath, from: mainPath)
            )
            preservedPartRelationshipIDs[preserved.partPath] = relID
            return relID
        }

        var index = kind == "header" ? headerIndex : footerIndex
        while package.hasPart("/word/\(kind)\(index).xml") && !orphanCandidates.contains("/word/\(kind)\(index).xml") {
            index += 1
        }
        let path = "/word/\(kind)\(index).xml"
        if kind == "header" { headerIndex = index + 1 } else { footerIndex = index + 1 }

        orphanCandidates.remove(path)
        package.relationshipsByPart[path] = nil
        var children = try self.blocks(blocks, part: path, pageTextWidth: pageTextWidth)
        if children.last?.localName != "p" { children.append(SwiftOfficeCore.XMLElement("w:p")) }
        var root = SwiftOfficeCore.XMLElement(
            kind == "header" ? "w:hdr" : "w:ftr",
            children: children.map { .element($0) }
        )
        WordSchema.finalizeRootNamespaces(on: &root)
        try package.setXMLPart(
            path,
            contentType: kind == "header" ? WordContentTypes.header : WordContentTypes.footer,
            document: SwiftOfficeCore.XMLDocument(root: root)
        )
        return package.addRelationship(
            from: mainPath,
            type: kind == "header" ? WordRelationshipTypes.header : WordRelationshipTypes.footer,
            target: OPCPackage.relativeTarget(to: path, from: mainPath)
        )
    }

    private mutating func writeNotesPart(kind: String, notes: [WordNote]) throws(OfficeError) -> [Int] {
        guard !notes.isEmpty else { return [] }
        let plural = kind + "s"
        let path = "/word/\(plural).xml"
        let existingRoot = try? package.xmlPart(path, limits: limits)?.root
        orphanCandidates.remove(path)
        package.relationshipsByPart[path] = nil

        let preservedSeparators = (existingRoot?.children(localName: kind) ?? []).filter { el in
            guard let t = el.attribute(localName: "type") else { return false }
            return t == "separator" || t == "continuationSeparator" || t == "continuationNotice"
        }

        var children: [SwiftOfficeCore.XMLElement] = !preservedSeparators.isEmpty ? preservedSeparators : [
            SwiftOfficeCore.XMLElement("w:\(kind)", [("w:type", "separator"), ("w:id", "-1")], elements: [
                SwiftOfficeCore.XMLElement("w:p", elements: [
                    SwiftOfficeCore.XMLElement("w:r", elements: [SwiftOfficeCore.XMLElement("w:separator")])
                ])
            ]),
            SwiftOfficeCore.XMLElement("w:\(kind)", [("w:type", "continuationSeparator"), ("w:id", "0")], elements: [
                SwiftOfficeCore.XMLElement("w:p", elements: [
                    SwiftOfficeCore.XMLElement("w:r", elements: [SwiftOfficeCore.XMLElement("w:continuationSeparator")])
                ])
            ])
        ]
        let separatorIDs = Self.assignNonCollidingSeparatorIDs(on: &children, userNoteIDs: Set(notes.map(\.id)))

        let refStyleID = styles.noteReferenceID(kind: kind)
        let refMarkerTag = "w:\(kind)Ref"
        let refMarkerLocal = "\(kind)Ref"

        for note in notes {
            var noteBlocks = try blocks(note.blocks, part: path, pageTextWidth: document.pageSetup.textWidth)
            if noteBlocks.isEmpty { noteBlocks = [SwiftOfficeCore.XMLElement("w:p")] }
            if let firstPIdx = noteBlocks.firstIndex(where: { $0.localName == "p" }) {
                var firstP = noteBlocks[firstPIdx]
                if firstP.firstDescendant(localName: refMarkerLocal) == nil {
                    let markerRun = SwiftOfficeCore.XMLElement("w:r", elements: [
                        SwiftOfficeCore.XMLElement("w:rPr", elements: [
                            SwiftOfficeCore.XMLElement("w:rStyle", [("w:val", refStyleID)])
                        ]),
                        SwiftOfficeCore.XMLElement(refMarkerTag)
                    ])
                    let insertPos = (firstP.firstChild(localName: "pPr") != nil) ? 1 : 0
                    firstP.children.insert(.element(markerRun), at: min(insertPos, firstP.children.count))
                    noteBlocks[firstPIdx] = firstP
                }
            }
            children.append(SwiftOfficeCore.XMLElement("w:\(kind)", [("w:id", String(note.id))], elements: noteBlocks))
        }

        var root = SwiftOfficeCore.XMLElement(
            "w:\(plural)",
            children: children.map { .element($0) }
        )
        WordSchema.finalizeRootNamespaces(on: &root, preserving: existingRoot)
        try package.setXMLPart(
            path,
            contentType: kind == "footnote" ? WordContentTypes.footnotes : WordContentTypes.endnotes,
            document: SwiftOfficeCore.XMLDocument(root: root)
        )
        _ = package.addRelationship(
            from: mainPath,
            type: kind == "footnote" ? WordRelationshipTypes.footnotes : WordRelationshipTypes.endnotes,
            target: OPCPackage.relativeTarget(to: path, from: mainPath)
        )
        return separatorIDs
    }

    private static func assignNonCollidingSeparatorIDs(
        on separators: inout [SwiftOfficeCore.XMLElement],
        userNoteIDs: Set<Int>
    ) -> [Int] {
        var used = userNoteIDs
        var nextNeg = -1
        var result: [Int] = []
        for idx in separators.indices {
            let current = separators[idx].attribute(localName: "id").flatMap(Int.init)
            let chosen: Int
            if let current, !used.contains(current) {
                chosen = current
            } else {
                while used.contains(nextNeg) { nextNeg -= 1 }
                chosen = nextNeg
                nextNeg -= 1
                separators[idx].attributes.removeAll { $0.localName == "id" }
                separators[idx].attributes.append(SwiftOfficeCore.XMLAttribute("w:id", String(chosen)))
            }
            used.insert(chosen)
            result.append(chosen)
        }
        return result
    }

    private mutating func writeCommentsPart(_ comments: [WordComment]) throws(OfficeError) {
        guard !comments.isEmpty else { return }
        let path = "/word/comments.xml"
        let existingRoot = try? package.xmlPart(path, limits: limits)?.root
        orphanCandidates.remove(path)
        package.relationshipsByPart[path] = nil

        var children: [SwiftOfficeCore.XMLElement] = []
        for comment in comments {
            var attrs = [("w:id", String(comment.id)), ("w:author", comment.author)]
            if let initials = comment.initials { attrs.append(("w:initials", initials)) }
            if let date = WordXML.normalizedXSDateTime(comment.date) { attrs.append(("w:date", date)) }
            var cmBlocks = try blocks(comment.blocks, part: path, pageTextWidth: document.pageSetup.textWidth)
            if cmBlocks.isEmpty { cmBlocks = [SwiftOfficeCore.XMLElement("w:p")] }
            children.append(SwiftOfficeCore.XMLElement("w:comment", attrs, elements: cmBlocks))
        }
        var root = SwiftOfficeCore.XMLElement(
            "w:comments",
            children: children.map { .element($0) }
        )
        WordSchema.finalizeRootNamespaces(on: &root, preserving: existingRoot)
        try package.setXMLPart(
            path,
            contentType: WordContentTypes.comments,
            document: SwiftOfficeCore.XMLDocument(root: root)
        )
        _ = package.addRelationship(
            from: mainPath,
            type: WordRelationshipTypes.comments,
            target: OPCPackage.relativeTarget(to: path, from: mainPath)
        )
    }

    private mutating func writeSettingsPartIfNeeded(
        footnoteSeparatorIDs: [Int],
        endnoteSeparatorIDs: [Int]
    ) throws(OfficeError) {
        let rel = package.relationships(for: mainPath).first { !$0.isExternal && $0.type.hasSuffix("/settings") }
        let needsSettings = rel != nil || document.evenAndOddHeaders
            || !document.footnotes.isEmpty || !document.endnotes.isEmpty
        guard needsSettings else { return }

        let path = rel.map { OPCPackage.resolveTarget($0.target, relativeTo: mainPath) } ?? "/word/settings.xml"
        var root = (try package.xmlPart(path, limits: limits)?.root)
            ?? SwiftOfficeCore.XMLElement("w:settings", [("xmlns:w", WordNamespaces.w)])

        root.children.removeAll {
            if case .element(let el) = $0 { return el.localName == "evenAndOddHeaders" }
            return false
        }
        if document.evenAndOddHeaders {
            WordSchema.insertSettingElement(SwiftOfficeCore.XMLElement("w:evenAndOddHeaders"), into: &root)
        }

        Self.syncNotePropertiesInSettings(
            into: &root,
            hasNotes: !document.footnotes.isEmpty,
            separatorIDs: footnoteSeparatorIDs,
            prLocalName: "footnotePr",
            prTag: "w:footnotePr",
            itemLocalName: "footnote",
            itemTag: "w:footnote"
        )
        Self.syncNotePropertiesInSettings(
            into: &root,
            hasNotes: !document.endnotes.isEmpty,
            separatorIDs: endnoteSeparatorIDs,
            prLocalName: "endnotePr",
            prTag: "w:endnotePr",
            itemLocalName: "endnote",
            itemTag: "w:endnote"
        )

        WordSchema.normalizeSettingsRoot(&root)

        try package.setXMLPart(
            path,
            contentType: WordContentTypes.settings,
            document: SwiftOfficeCore.XMLDocument(root: root)
        )
        if rel == nil {
            _ = package.addRelationship(
                from: mainPath,
                type: WordRelationshipTypes.settings,
                target: OPCPackage.relativeTarget(to: path, from: mainPath)
            )
        }
    }

    private static func syncNotePropertiesInSettings(
        into root: inout SwiftOfficeCore.XMLElement,
        hasNotes: Bool,
        separatorIDs: [Int],
        prLocalName: String,
        prTag: String,
        itemLocalName: String,
        itemTag: String
    ) {
        if hasNotes {
            let refs = (separatorIDs.isEmpty ? [-1, 0] : separatorIDs).map {
                SwiftOfficeCore.XMLElement(itemTag, [("w:id", String($0))])
            }
            if var existing = root.firstChild(localName: prLocalName) {
                existing.children.removeAll {
                    if case .element(let sub) = $0 { return sub.localName == itemLocalName }
                    return false
                }
                for ref in refs { existing.append(ref) }
                WordSchema.insertSettingElement(existing, into: &root)
            } else {
                WordSchema.insertSettingElement(SwiftOfficeCore.XMLElement(prTag, elements: refs), into: &root)
            }
        } else {
            root.children = root.children.compactMap { child in
                guard case .element(var el) = child, el.localName == prLocalName else {
                    return child
                }
                el.children.removeAll {
                    if case .element(let sub) = $0 { return sub.localName == itemLocalName }
                    return false
                }
                return el.elementChildren.isEmpty ? nil : .element(el)
            }
        }
    }

    mutating func protectPartAndDependencies(_ rootPartPath: String) {
        var queue = [OPCPackage.normalizePartPath(rootPartPath)]
        var visited = Set<String>()
        while let current = queue.popLast() {
            guard visited.insert(current).inserted else { continue }
            orphanCandidates.remove(current)
            for rel in package.relationships(for: current) where !rel.isExternal {
                queue.append(OPCPackage.resolveTarget(rel.target, relativeTo: current))
            }
        }
    }

    mutating func removeOrphans() {
        guard !orphanCandidates.isEmpty else { return }
        var refCounts: [String: Int] = [:]
        for (source, rels) in package.relationshipsByPart {
            for rel in rels where !rel.isExternal {
                let target = OPCPackage.resolveTarget(rel.target, relativeTo: source)
                refCounts[target, default: 0] += 1
            }
        }

        var queue = orphanCandidates.filter { refCounts[$0, default: 0] == 0 }
        var processed = Set<String>()
        while let candidate = queue.popFirst() {
            guard processed.insert(candidate).inserted,
                  refCounts[candidate, default: 0] == 0,
                  package.hasPart(candidate) else {
                continue
            }
            for rel in package.relationships(for: candidate) where !rel.isExternal {
                let subTarget = OPCPackage.resolveTarget(rel.target, relativeTo: candidate)
                let updated = max(0, refCounts[subTarget, default: 0] - 1)
                refCounts[subTarget] = updated
                if updated == 0 {
                    queue.insert(subTarget)
                }
            }
            package.removePart(candidate)
            package.overrideContentTypes[candidate] = nil
            package.relationshipsByPart[candidate] = nil
        }
    }
}

extension WordXML {
    static func twips(_ points: Double) -> String {
        guard points.isFinite else { return "0" }
        return String(Int((points * 20).rounded()))
    }
}
