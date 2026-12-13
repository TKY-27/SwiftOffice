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
        do {
            try bytes.write(to: url, options: .atomic)
        } catch {
            throw .ioError("Failed to write \(url.path): \(error.localizedDescription)")
        }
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

struct WordWriter {
    private let document: WordDocument
    private let limits: SecurityLimits
    private var package: OPCPackage
    private let mainPath: String
    private let mainContentType: String
    private let sourceDocumentRoot: SwiftOfficeCore.XMLElement?

    private var styles: WordStyleIDs
    private var numbering: WordNumberingBuilder
    private var mediaPathByDigest: [MediaKey: String] = [:]
    private var drawingID = 1
    private var bookmarkID = 1
    private var revisionID = 1
    private var chartIndex = 1
    private var headerIndex = 1
    private var footerIndex = 1
    private var mediaIndex = 1
    private var usedSDTIDs: Set<Int> = []
    private var nextSDTID = 1_000_001
    private var claimedPreservedParts: Set<String> = []
    private var tocEntries: [(level: Int, title: String, anchor: String)] = []
    /// Parts whose relationships were dropped; removed at the end if nothing else references them.
    private var orphanCandidates: Set<String> = []

    private struct MediaKey: Hashable {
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

        let regenerated = ["/image", "/hyperlink", "/header", "/footer", "/chart", "/footnotes", "/endnotes", "/comments"]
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

        styles = try WordStyleIDs(package: &package, mainPath: mainPath, limits: limits)
        numbering = try WordNumberingBuilder(package: package, mainPath: mainPath, limits: limits)
    }

    mutating func serialize() throws(OfficeError) -> Data {
        var allSections = document.sections
        prepareTOCBookmarksIfNeeded(in: &allSections)

        var body: [SwiftOfficeCore.XMLElement] = []
        for (secIdx, section) in allSections.enumerated() {
            let isLastSection = secIdx == allSections.count - 1
            let secElements = try blocks(section.blocks, part: mainPath, pageTextWidth: section.pageSetup.textWidth)
            body += secElements
            let sectionBreak: WordSectionBreakType? = secIdx > 0 ? section.breakType : nil
            let sectPr = try sectionProperties(for: section, explicitBreakType: sectionBreak)

            if isLastSection {
                if body.last?.localName != "p" {
                    body.append(SwiftOfficeCore.XMLElement("w:p"))
                }
                body.append(sectPr)
            } else {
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

        try writeNotesPart(kind: "footnote", notes: document.footnotes)
        try writeNotesPart(kind: "endnote", notes: document.endnotes)
        try writeCommentsPart(document.comments)
        try writeSettingsPartIfNeeded()
        if !document.properties.isEmpty || document.sourcePackage != nil {
            try package.writeDocumentProperties(document.properties)
        }

        try styles.write(into: &package)
        try numbering.write(into: &package, mainPath: mainPath)
        removeOrphans()
        return try package.serialize(limits: limits)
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

    // MARK: - Section, Header, Footer, Notes & Comments

    private mutating func sectionProperties(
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

        if section.differentFirstPage || section.firstPageHeader != nil || section.firstPageFooter != nil {
            children.append(SwiftOfficeCore.XMLElement("w:titlePg"))
        }

        if let textDir = section.textDirection {
            children.append(SwiftOfficeCore.XMLElement("w:textDirection", [("w:val", textDir.rawValue)]))
        }
        if section.isRightToLeft {
            children.append(SwiftOfficeCore.XMLElement("w:bidi"))
        }

        return SwiftOfficeCore.XMLElement("w:sectPr", elements: WordSchema.sortSectPrChildren(children))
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
           package.hasPart(preserved.partPath),
           !claimedPreservedParts.contains(preserved.partPath) {
            claimedPreservedParts.insert(preserved.partPath)
            protectPartAndDependencies(preserved.partPath)
            return package.addRelationship(
                from: mainPath,
                type: kind == "header" ? WordRelationshipTypes.header : WordRelationshipTypes.footer,
                target: OPCPackage.relativeTarget(to: preserved.partPath, from: mainPath)
            )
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

    private mutating func writeNotesPart(kind: String, notes: [WordNote]) throws(OfficeError) {
        guard !notes.isEmpty else { return }
        let plural = kind + "s"
        let path = "/word/\(plural).xml"
        let existingRoot = try? package.xmlPart(path, limits: limits)?.root
        orphanCandidates.remove(path)
        package.relationshipsByPart[path] = nil

        let preservedSeparators = (existingRoot?.children(localName: kind) ?? []).filter { el in
            guard let t = el.attribute(localName: "type") else { return false }
            return t == "separator" || t == "continuationSeparator" || t == "continuationNotice"
        }

        var children: [SwiftOfficeCore.XMLElement]
        if !preservedSeparators.isEmpty {
            children = preservedSeparators
        } else {
            children = [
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
        }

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
            if let date = comment.date { attrs.append(("w:date", date)) }
            var cmBlocks = try blocks(comment.blocks, part: path, pageTextWidth: document.pageSetup.textWidth)
            if cmBlocks.isEmpty { cmBlocks = [SwiftOfficeCore.XMLElement("w:p")] }
            children.append(SwiftOfficeCore.XMLElement("w:comment", attrs, elements: cmBlocks))
        }
        var root = SwiftOfficeCore.XMLElement(
            "w:comments",
            children: children.map { .element($0) }
        )
        WordSchema.finalizeRootNamespaces(on: &root, preserving: existingRoot)
        try package.setXMLPart(path, contentType: WordContentTypes.comments, document: SwiftOfficeCore.XMLDocument(root: root))
        _ = package.addRelationship(
            from: mainPath,
            type: WordRelationshipTypes.comments,
            target: OPCPackage.relativeTarget(to: path, from: mainPath)
        )
    }

    private mutating func writeSettingsPartIfNeeded() throws(OfficeError) {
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
        if !document.footnotes.isEmpty, root.firstChild(localName: "footnotePr") == nil {
            let fnPr = SwiftOfficeCore.XMLElement("w:footnotePr", elements: [
                SwiftOfficeCore.XMLElement("w:footnote", [("w:id", "-1")]),
                SwiftOfficeCore.XMLElement("w:footnote", [("w:id", "0")])
            ])
            WordSchema.insertSettingElement(fnPr, into: &root)
        }
        if !document.endnotes.isEmpty, root.firstChild(localName: "endnotePr") == nil {
            let enPr = SwiftOfficeCore.XMLElement("w:endnotePr", elements: [
                SwiftOfficeCore.XMLElement("w:endnote", [("w:id", "-1")]),
                SwiftOfficeCore.XMLElement("w:endnote", [("w:id", "0")])
            ])
            WordSchema.insertSettingElement(enPr, into: &root)
        }

        try package.setXMLPart(path, contentType: WordContentTypes.settings, document: SwiftOfficeCore.XMLDocument(root: root))
        if rel == nil {
            _ = package.addRelationship(
                from: mainPath,
                type: WordRelationshipTypes.settings,
                target: OPCPackage.relativeTarget(to: path, from: mainPath)
            )
        }
    }

    // MARK: - Blocks & Paragraphs

    private mutating func blocks(
        _ blocks: [WordBlock],
        part: String,
        pageTextWidth: Double
    ) throws(OfficeError) -> [SwiftOfficeCore.XMLElement] {
        var elements: [SwiftOfficeCore.XMLElement] = []
        numbering.beginSequence()
        for block in blocks {
            switch block {
            case .paragraph(let paragraph):
                let pEl = try self.paragraph(paragraph, part: part)
                elements.append(wrapSDTIfNeeded(pEl, info: paragraph.contentControl))
            case .table(let table):
                numbering.beginSequence()
                let tEl = try self.table(table, part: part, pageTextWidth: pageTextWidth)
                elements.append(wrapSDTIfNeeded(tEl, info: table.contentControl))
            case .pageBreak:
                numbering.beginSequence()
                elements.append(SwiftOfficeCore.XMLElement("w:p", elements: [
                    SwiftOfficeCore.XMLElement("w:r", elements: [SwiftOfficeCore.XMLElement("w:br", [("w:type", "page")])])
                ]))
            case .preserved(let node):
                elements.append(emitPreservedElement(node, intoPart: part))
            }
        }
        return elements
    }

    private mutating func allocateSDTID(_ preferred: Int) -> Int {
        if preferred != 0 && usedSDTIDs.insert(preferred).inserted {
            return preferred
        }
        while !usedSDTIDs.insert(nextSDTID).inserted {
            nextSDTID += 1
        }
        let allocated = nextSDTID
        nextSDTID += 1
        return allocated
    }

    private mutating func wrapSDTIfNeeded(
        _ element: SwiftOfficeCore.XMLElement,
        info: WordContentControlInfo?
    ) -> SwiftOfficeCore.XMLElement {
        guard let info else { return element }
        return wrapSDTElements([element], info: info)
    }

    private mutating func wrapSDTElements(
        _ elements: [SwiftOfficeCore.XMLElement],
        info: WordContentControlInfo
    ) -> SwiftOfficeCore.XMLElement {
        let uniqueID = allocateSDTID(info.id)
        var prChildren: [SwiftOfficeCore.XMLElement] = []
        if let alias = info.alias, !alias.isEmpty {
            prChildren.append(SwiftOfficeCore.XMLElement("w:alias", [("w:val", alias)]))
        }
        if let tag = info.tag, !tag.isEmpty {
            prChildren.append(SwiftOfficeCore.XMLElement("w:tag", [("w:val", tag)]))
        }
        prChildren.append(SwiftOfficeCore.XMLElement("w:id", [("w:val", String(uniqueID))]))

        switch info.kind {
        case .plainText:
            prChildren.append(SwiftOfficeCore.XMLElement("w:text"))
        case .richText:
            break
        case .checkbox(let isChecked):
            prChildren.append(SwiftOfficeCore.XMLElement("w14:checkbox", elements: [
                SwiftOfficeCore.XMLElement("w14:checked", [("w14:val", isChecked ? "1" : "0")]),
                SwiftOfficeCore.XMLElement("w14:checkedState", [("w14:val", "2612"), ("w14:font", "MS Gothic")]),
                SwiftOfficeCore.XMLElement("w14:uncheckedState", [("w14:val", "2610"), ("w14:font", "MS Gothic")])
            ]))
        case .dropDownList(let options):
            prChildren.append(SwiftOfficeCore.XMLElement("w:dropDownList", elements: options.map {
                SwiftOfficeCore.XMLElement("w:listItem", [("w:displayText", $0), ("w:value", $0)])
            }))
        case .date(let fmt):
            let dateChildren = fmt.map { [SwiftOfficeCore.XMLElement("w:dateFormat", [("w:val", $0)])] } ?? []
            prChildren.append(SwiftOfficeCore.XMLElement("w:date", elements: dateChildren))
        }
        return SwiftOfficeCore.XMLElement("w:sdt", elements: [
            SwiftOfficeCore.XMLElement("w:sdtPr", elements: prChildren),
            SwiftOfficeCore.XMLElement("w:sdtContent", elements: elements)
        ])
    }

    private mutating func paragraph(_ paragraph: WordParagraph, part: String) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        var properties: [SwiftOfficeCore.XMLElement] = []
        if let styleID = styles.id(for: paragraph.style) {
            properties.append(SwiftOfficeCore.XMLElement("w:pStyle", [("w:val", styleID)]))
        }
        if paragraph.keepNext { properties.append(SwiftOfficeCore.XMLElement("w:keepNext")) }
        if paragraph.keepLines { properties.append(SwiftOfficeCore.XMLElement("w:keepLines")) }
        if paragraph.pageBreakBefore { properties.append(SwiftOfficeCore.XMLElement("w:pageBreakBefore")) }

        if let list = paragraph.list {
            let level = min(max(list.level, 0), 8)
            let numID = numbering.numID(for: list)
            properties.append(SwiftOfficeCore.XMLElement("w:numPr", elements: [
                SwiftOfficeCore.XMLElement("w:ilvl", [("w:val", String(level))]),
                SwiftOfficeCore.XMLElement("w:numId", [("w:val", String(numID))])
            ]))
        } else {
            numbering.beginSequence()
        }

        if let borders = paragraph.borders,
           let bdrEl = serializeBorders(name: "w:pBdr", borders: borders, includeInside: false) {
            properties.append(bdrEl)
        }
        if let shd = paragraph.shadingColor.flatMap(WordXML.hexColor) {
            properties.append(SwiftOfficeCore.XMLElement("w:shd", [("w:val", "clear"), ("w:color", "auto"), ("w:fill", shd)]))
        }
        if !paragraph.tabStops.isEmpty {
            let tabs = paragraph.tabStops.map { stop -> SwiftOfficeCore.XMLElement in
                let align = switch stop.alignment {
                case .left: "left"
                case .center: "center"
                case .right: "right"
                case .decimal: "decimal"
                }
                var attrs = [("w:val", align), ("w:pos", WordXML.twips(stop.positionPt))]
                if stop.leader != .none {
                    attrs.append(("w:leader", stop.leader.rawValue))
                }
                return SwiftOfficeCore.XMLElement("w:tab", attrs)
            }
            properties.append(SwiftOfficeCore.XMLElement("w:tabs", elements: tabs))
        }
        if paragraph.isRightToLeft {
            properties.append(SwiftOfficeCore.XMLElement("w:bidi"))
        }

        var spacing: [(String, String)] = []
        if let before = paragraph.spacingBefore { spacing.append(("w:before", WordXML.twips(before))) }
        if let after = paragraph.spacingAfter { spacing.append(("w:after", WordXML.twips(after))) }
        if let line = paragraph.lineSpacing, line > 0 {
            switch paragraph.lineSpacingRule ?? .multiple {
            case .multiple:
                spacing += [("w:line", String(Int((line * 240).rounded()))), ("w:lineRule", "auto")]
            case .exact:
                spacing += [("w:line", WordXML.twips(line)), ("w:lineRule", "exact")]
            case .atLeast:
                spacing += [("w:line", WordXML.twips(line)), ("w:lineRule", "atLeast")]
            }
        }
        if !spacing.isEmpty { properties.append(SwiftOfficeCore.XMLElement("w:spacing", spacing)) }

        var indent: [(String, String)] = []
        if let left = paragraph.indentLeft { indent.append(("w:left", WordXML.twips(left))) }
        if let right = paragraph.indentRight { indent.append(("w:right", WordXML.twips(right))) }
        if let first = paragraph.firstLineIndent {
            indent.append(first < 0 ? ("w:hanging", WordXML.twips(-first)) : ("w:firstLine", WordXML.twips(first)))
        }
        if !indent.isEmpty { properties.append(SwiftOfficeCore.XMLElement("w:ind", indent)) }

        if let alignment = paragraph.alignment {
            let value = switch alignment {
            case .left: "left"
            case .center: "center"
            case .right: "right"
            case .justify: "both"
            }
            properties.append(SwiftOfficeCore.XMLElement("w:jc", [("w:val", value)]))
        }

        if paragraph.content.count == 1,
           case .math(let singleMath) = paragraph.content[0],
           singleMath.isDisplay,
           properties.isEmpty,
           paragraph.bookmarks.isEmpty {
            return emitMathElement(singleMath, intoPart: part, forceDisplay: true)
        }

        var children: [SwiftOfficeCore.XMLElement] = properties.isEmpty
            ? []
            : [SwiftOfficeCore.XMLElement("w:pPr", elements: properties)]

        var activeBookmarkIDs: [String] = []
        for bm in paragraph.bookmarks where !bm.isEmpty {
            let idStr = String(bookmarkID)
            bookmarkID += 1
            activeBookmarkIDs.append(idStr)
            children.append(SwiftOfficeCore.XMLElement("w:bookmarkStart", [("w:id", idStr), ("w:name", bm)]))
        }

        children += try serializeInlines(paragraph.content, part: part, inDeletion: false)

        for idStr in activeBookmarkIDs.reversed() {
            children.append(SwiftOfficeCore.XMLElement("w:bookmarkEnd", [("w:id", idStr)]))
        }
        return SwiftOfficeCore.XMLElement("w:p", elements: children)
    }

    private mutating func serializeInlines(
        _ content: [WordInline],
        part: String,
        inDeletion: Bool
    ) throws(OfficeError) -> [SwiftOfficeCore.XMLElement] {
        var children: [SwiftOfficeCore.XMLElement] = []
        var index = content.startIndex
        while index < content.endIndex {
            if case .text(let run) = content[index], let link = run.link {
                var runs: [SwiftOfficeCore.XMLElement] = []
                while index < content.endIndex, case .text(let linked) = content[index], linked.link == link {
                    runs += textRuns(linked, hyperlink: true, inDeletion: inDeletion)
                    index += 1
                }
                children.append(hyperlink(link, runs: runs, part: part))
                continue
            }
            if case .text(let run) = content[index], run.link == nil, let sdt = run.contentControl {
                var sdtRuns: [SwiftOfficeCore.XMLElement] = []
                while index < content.endIndex,
                      case .text(let grouped) = content[index],
                      grouped.link == nil,
                      grouped.contentControl == sdt {
                    sdtRuns += textRuns(grouped, hyperlink: false, inDeletion: inDeletion)
                    index += 1
                }
                if !sdtRuns.isEmpty {
                    children.append(wrapSDTElements(sdtRuns, info: sdt))
                }
                continue
            }

            switch content[index] {
            case .text(let run):
                children += textRuns(run, hyperlink: false, inDeletion: inDeletion)
            case .tab:
                children.append(SwiftOfficeCore.XMLElement("w:r", elements: [SwiftOfficeCore.XMLElement("w:tab")]))
            case .lineBreak:
                children.append(SwiftOfficeCore.XMLElement("w:r", elements: [SwiftOfficeCore.XMLElement("w:br")]))
            case .pageBreak:
                children.append(SwiftOfficeCore.XMLElement("w:r", elements: [
                    SwiftOfficeCore.XMLElement("w:br", [("w:type", "page")])
                ]))
            case .columnBreak:
                children.append(SwiftOfficeCore.XMLElement("w:r", elements: [
                    SwiftOfficeCore.XMLElement("w:br", [("w:type", "column")])
                ]))
            case .image(let image):
                children.append(SwiftOfficeCore.XMLElement("w:r", elements: [try drawing(image, part: part)]))
            case .field(let field):
                children += fieldRuns(field)
            case .ruby(let ruby):
                children.append(rubyElement(ruby))
            case .footnoteReference(let id):
                let refStyle = styles.noteReferenceID(kind: "footnote")
                children.append(SwiftOfficeCore.XMLElement("w:r", elements: [
                    SwiftOfficeCore.XMLElement("w:rPr", elements: [
                        SwiftOfficeCore.XMLElement("w:rStyle", [("w:val", refStyle)])
                    ]),
                    SwiftOfficeCore.XMLElement("w:footnoteReference", [("w:id", String(id))])
                ]))
            case .endnoteReference(let id):
                let refStyle = styles.noteReferenceID(kind: "endnote")
                children.append(SwiftOfficeCore.XMLElement("w:r", elements: [
                    SwiftOfficeCore.XMLElement("w:rPr", elements: [
                        SwiftOfficeCore.XMLElement("w:rStyle", [("w:val", refStyle)])
                    ]),
                    SwiftOfficeCore.XMLElement("w:endnoteReference", [("w:id", String(id))])
                ]))
            case .commentReference(let id):
                let idStr = String(id)
                children.append(SwiftOfficeCore.XMLElement("w:commentRangeStart", [("w:id", idStr)]))
                children.append(SwiftOfficeCore.XMLElement("w:commentRangeEnd", [("w:id", idStr)]))
                children.append(SwiftOfficeCore.XMLElement("w:r", elements: [
                    SwiftOfficeCore.XMLElement("w:commentReference", [("w:id", idStr)])
                ]))
            case .revision(let rev):
                let idVal = rev.id > 0 ? rev.id : { defer { revisionID += 1 }; return revisionID }()
                var attrs = [("w:id", String(idVal)), ("w:author", rev.author.isEmpty ? "Author" : rev.author)]
                if let date = rev.date { attrs.append(("w:date", date)) }
                let tag = rev.type == .insertion ? "w:ins" : "w:del"
                let inner = try serializeInlines(rev.content, part: part, inDeletion: rev.type == .deletion)
                children.append(SwiftOfficeCore.XMLElement(tag, attrs, elements: inner))
            case .shape(let shape):
                children.append(SwiftOfficeCore.XMLElement("w:r", elements: [try shapeDrawing(shape, part: part)]))
            case .chart(let chart):
                children.append(SwiftOfficeCore.XMLElement("w:r", elements: [try chartDrawing(chart, part: part)]))
            case .math(let math):
                children.append(emitMathElement(math, intoPart: part, forceDisplay: false))
            case .preserved(let node):
                let remapped = emitPreservedElement(node, intoPart: part)
                if ["drawing", "pict", "object", "sym"].contains(remapped.localName) {
                    children.append(SwiftOfficeCore.XMLElement("w:r", elements: [remapped]))
                } else {
                    children.append(remapped)
                }
            }
            index += 1
        }
        return children
    }

    private mutating func emitMathElement(
        _ math: WordMath,
        intoPart part: String,
        forceDisplay: Bool
    ) -> SwiftOfficeCore.XMLElement {
        if let preserved = math.preservedElement,
           WordMathCodec.extractText(from: preserved.xml) == math.text {
            return emitPreservedElement(preserved, intoPart: part)
        }
        var adjusted = math
        if forceDisplay { adjusted.isDisplay = true }
        return WordMathCodec.buildOMMLElement(for: adjusted)
    }

    private mutating func emitPreservedElement(
        _ node: WordPreservedElement,
        intoPart part: String
    ) -> SwiftOfficeCore.XMLElement {
        guard !node.relationships.isEmpty else { return node.xml }
        var idMap: [String: String] = [:]
        for rel in node.relationships {
            if rel.isExternal {
                let newID = package.addRelationship(from: part, type: rel.type, target: rel.target, isExternal: true)
                idMap[rel.oldId] = newID
            } else {
                protectPartAndDependencies(rel.target)
                let relTarget = OPCPackage.relativeTarget(to: rel.target, from: part)
                let newID = package.addRelationship(from: part, type: rel.type, target: relTarget, isExternal: false)
                idMap[rel.oldId] = newID
            }
        }
        return Self.remapRelationshipAttributes(in: node.xml, using: idMap)
    }

    private static func remapRelationshipAttributes(
        in element: SwiftOfficeCore.XMLElement,
        using idMap: [String: String]
    ) -> SwiftOfficeCore.XMLElement {
        var copy = element
        for idx in copy.attributes.indices {
            if let mapped = idMap[copy.attributes[idx].value] {
                copy.attributes[idx].value = mapped
            }
        }
        for idx in copy.children.indices {
            if case .element(let child) = copy.children[idx] {
                copy.children[idx] = .element(remapRelationshipAttributes(in: child, using: idMap))
            }
        }
        return copy
    }

    private mutating func protectPartAndDependencies(_ rootPartPath: String) {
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

    private mutating func fieldRuns(_ field: WordField) -> [SwiftOfficeCore.XMLElement] {
        let rPr = runProperties(field.format, hyperlink: false)
        let rPrList = rPr.map { [$0] } ?? []
        var elements: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("w:r", elements: rPrList + [
                SwiftOfficeCore.XMLElement("w:fldChar", [("w:fldCharType", "begin")])
            ]),
            SwiftOfficeCore.XMLElement("w:r", elements: rPrList + [
                SwiftOfficeCore.XMLElement("w:instrText", [("xml:space", "preserve")], text: " \(field.instructionText) ")
            ]),
            SwiftOfficeCore.XMLElement("w:r", elements: rPrList + [
                SwiftOfficeCore.XMLElement("w:fldChar", [("w:fldCharType", "separate")])
            ])
        ]

        if case .toc(let maxLvl) = field.kind, field.cachedResult == nil, !tocEntries.isEmpty {
            let matching = tocEntries.filter { $0.level <= maxLvl }
            let hlinkRPr = runProperties(field.format, hyperlink: true).map { [$0] } ?? []
            for (idx, item) in matching.enumerated() {
                if idx > 0 {
                    elements.append(SwiftOfficeCore.XMLElement("w:r", elements: [SwiftOfficeCore.XMLElement("w:br")]))
                }
                let linkRun = SwiftOfficeCore.XMLElement("w:r", elements: hlinkRPr + [
                    SwiftOfficeCore.XMLElement("w:t", [("xml:space", "preserve")], text: item.title)
                ])
                elements.append(SwiftOfficeCore.XMLElement(
                    "w:hyperlink",
                    [("w:anchor", item.anchor), ("w:history", "1")],
                    elements: [linkRun]
                ))
            }
        } else {
            let cached = field.cachedResult ?? field.evaluatedText()
            if !cached.isEmpty {
                elements.append(SwiftOfficeCore.XMLElement("w:r", elements: rPrList + [
                    SwiftOfficeCore.XMLElement("w:t", [("xml:space", "preserve")], text: cached)
                ]))
            }
        }

        elements.append(SwiftOfficeCore.XMLElement("w:r", elements: rPrList + [
            SwiftOfficeCore.XMLElement("w:fldChar", [("w:fldCharType", "end")])
        ]))
        return elements
    }

    private mutating func rubyElement(_ ruby: WordRuby) -> SwiftOfficeCore.XMLElement {
        let baseSize = ruby.format.fontSize ?? 11
        let rtSize = ruby.phoneticFontSize ?? max(5, (baseSize * 0.5).rounded())
        var rtFmt = ruby.format
        rtFmt.fontSize = rtSize
        let baseRPr = runProperties(ruby.format, hyperlink: false).map { [$0] } ?? []
        let rtRPr = runProperties(rtFmt, hyperlink: false).map { [$0] } ?? []
        let rubyNode = SwiftOfficeCore.XMLElement("w:ruby", elements: [
            SwiftOfficeCore.XMLElement("w:rubyPr", elements: [
                SwiftOfficeCore.XMLElement("w:rubyAlign", [("w:val", "center")]),
                SwiftOfficeCore.XMLElement("w:hps", [("w:val", String(Int((rtSize * 2).rounded())))]),
                SwiftOfficeCore.XMLElement("w:hpsRaise", [("w:val", String(Int((baseSize * 2).rounded())))]),
                SwiftOfficeCore.XMLElement("w:hpsBaseText", [("w:val", String(Int((baseSize * 2).rounded())))]),
                SwiftOfficeCore.XMLElement("w:lid", [("w:val", "ja-JP")])
            ]),
            SwiftOfficeCore.XMLElement("w:rt", elements: [
                SwiftOfficeCore.XMLElement("w:r", elements: rtRPr + [
                    SwiftOfficeCore.XMLElement("w:t", [("xml:space", "preserve")], text: ruby.phonetic)
                ])
            ]),
            SwiftOfficeCore.XMLElement("w:rubyBase", elements: [
                SwiftOfficeCore.XMLElement("w:r", elements: baseRPr + [
                    SwiftOfficeCore.XMLElement("w:t", [("xml:space", "preserve")], text: ruby.base)
                ])
            ])
        ])
        return SwiftOfficeCore.XMLElement("w:r", elements: [rubyNode])
    }

    private mutating func hyperlink(
        _ link: String,
        runs: [SwiftOfficeCore.XMLElement],
        part: String
    ) -> SwiftOfficeCore.XMLElement {
        if link.hasPrefix("#") {
            return SwiftOfficeCore.XMLElement(
                "w:hyperlink",
                [("w:anchor", String(link.dropFirst())), ("w:history", "1")],
                elements: runs
            )
        }
        let id = package.addRelationship(from: part, type: OPCRelationshipTypes.hyperlink, target: link, isExternal: true)
        return SwiftOfficeCore.XMLElement("w:hyperlink", [("r:id", id), ("w:history", "1")], elements: runs)
    }

    /// One w:r per text segment; "\t" and "\n" in run text become w:tab and w:br.
    private mutating func textRuns(_ run: WordRun, hyperlink: Bool, inDeletion: Bool) -> [SwiftOfficeCore.XMLElement] {
        let properties = runProperties(run.format, hyperlink: hyperlink)
        let textTag = inDeletion ? "w:delText" : "w:t"
        var content: [SwiftOfficeCore.XMLElement] = []
        var segment = ""
        func flush() {
            guard !segment.isEmpty else { return }
            content.append(SwiftOfficeCore.XMLElement(textTag, [("xml:space", "preserve")], text: segment))
            segment = ""
        }
        for character in run.text {
            switch character {
            case "\t": flush(); content.append(SwiftOfficeCore.XMLElement("w:tab"))
            case "\n", "\r\n", "\r": flush(); content.append(SwiftOfficeCore.XMLElement("w:br"))
            default: segment.append(character)
            }
        }
        flush()
        guard !content.isEmpty else { return [] }
        return [SwiftOfficeCore.XMLElement("w:r", elements: (properties.map { [$0] } ?? []) + content)]
    }

    private mutating func runProperties(_ format: WordRunFormat, hyperlink: Bool) -> SwiftOfficeCore.XMLElement? {
        var properties: [SwiftOfficeCore.XMLElement] = []
        if let customRStyle = format.styleID, !customRStyle.isEmpty {
            properties.append(SwiftOfficeCore.XMLElement("w:rStyle", [("w:val", customRStyle)]))
        } else if hyperlink {
            properties.append(SwiftOfficeCore.XMLElement("w:rStyle", [("w:val", styles.hyperlinkID())]))
        }
        if format.fontName != nil || format.eastAsianFontName != nil {
            let latin = format.fontName ?? format.eastAsianFontName ?? "Calibri"
            let ea = format.eastAsianFontName ?? latin
            properties.append(SwiftOfficeCore.XMLElement("w:rFonts", [
                ("w:ascii", latin), ("w:hAnsi", latin), ("w:eastAsia", ea), ("w:cs", latin)
            ]))
        }
        if format.bold {
            properties.append(SwiftOfficeCore.XMLElement("w:b"))
            properties.append(SwiftOfficeCore.XMLElement("w:bCs"))
        }
        if format.italic {
            properties.append(SwiftOfficeCore.XMLElement("w:i"))
            properties.append(SwiftOfficeCore.XMLElement("w:iCs"))
        }
        if format.allCaps { properties.append(SwiftOfficeCore.XMLElement("w:caps")) }
        if format.smallCaps { properties.append(SwiftOfficeCore.XMLElement("w:smallCaps")) }
        if format.doubleStrikethrough {
            properties.append(SwiftOfficeCore.XMLElement("w:dstrike"))
        } else if format.strikethrough {
            properties.append(SwiftOfficeCore.XMLElement("w:strike"))
        }
        if let color = format.color.flatMap(WordXML.hexColor) {
            properties.append(SwiftOfficeCore.XMLElement("w:color", [("w:val", color)]))
        }
        if let charSpacing = format.characterSpacing, charSpacing != 0 {
            properties.append(SwiftOfficeCore.XMLElement("w:spacing", [("w:val", WordXML.twips(charSpacing))]))
        }
        if let size = format.fontSize, size > 0 {
            let halfPoints = String(Int((size * 2).rounded()))
            properties += [
                SwiftOfficeCore.XMLElement("w:sz", [("w:val", halfPoints)]),
                SwiftOfficeCore.XMLElement("w:szCs", [("w:val", halfPoints)])
            ]
        }
        let highlight = format.highlightColor.flatMap(WordXML.hexColor)
        let namedHighlight = highlight.flatMap { hex in WordXML.highlightHex.first { $0.value == hex }?.key }
        if let namedHighlight {
            properties.append(SwiftOfficeCore.XMLElement("w:highlight", [("w:val", namedHighlight)]))
        }
        if format.underline || format.underlineStyle != nil {
            let uVal = format.underlineStyle?.rawValue ?? "single"
            var uAttrs = [("w:val", uVal)]
            if let uCol = format.underlineColor.flatMap(WordXML.hexColor) {
                uAttrs.append(("w:color", uCol))
            }
            properties.append(SwiftOfficeCore.XMLElement("w:u", uAttrs))
        }
        if let highlight, namedHighlight == nil {
            properties.append(SwiftOfficeCore.XMLElement("w:shd", [("w:val", "clear"), ("w:color", "auto"), ("w:fill", highlight)]))
        }
        if format.verticalPosition != .baseline {
            properties.append(SwiftOfficeCore.XMLElement("w:vertAlign", [("w:val", format.verticalPosition.rawValue)]))
        }
        if format.isRightToLeft {
            properties.append(SwiftOfficeCore.XMLElement("w:rtl"))
        }
        return properties.isEmpty ? nil : SwiftOfficeCore.XMLElement("w:rPr", elements: properties)
    }

    // MARK: - Drawings (Images, Shapes, Charts)

    private static func rectangularWrapPolygon() -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement("wp:wrapPolygon", [("edited", "0")], elements: [
            SwiftOfficeCore.XMLElement("wp:start", [("x", "0"), ("y", "0")]),
            SwiftOfficeCore.XMLElement("wp:lineTo", [("x", "0"), ("y", "21600")]),
            SwiftOfficeCore.XMLElement("wp:lineTo", [("x", "21600"), ("y", "21600")]),
            SwiftOfficeCore.XMLElement("wp:lineTo", [("x", "21600"), ("y", "0")]),
            SwiftOfficeCore.XMLElement("wp:lineTo", [("x", "0"), ("y", "0")])
        ])
    }

    private mutating func drawing(_ image: WordImage, part: String) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let mediaPath = try mediaPart(for: image.asset)
        let relID = package.addRelationship(
            from: part,
            type: OPCRelationshipTypes.image,
            target: OPCPackage.relativeTarget(to: mediaPath, from: part)
        )
        let id = String(drawingID)
        drawingID += 1
        let cx = String(Int((max(image.width, 0) * WordXML.emuPerPoint).rounded()))
        let cy = String(Int((max(image.height, 0) * WordXML.emuPerPoint).rounded()))
        let name = "Picture \(id)"
        let picture = SwiftOfficeCore.XMLElement("pic:pic", elements: [
            SwiftOfficeCore.XMLElement("pic:nvPicPr", elements: [
                SwiftOfficeCore.XMLElement("pic:cNvPr", [("id", id), ("name", name)]),
                SwiftOfficeCore.XMLElement("pic:cNvPicPr")
            ]),
            SwiftOfficeCore.XMLElement("pic:blipFill", elements: [
                SwiftOfficeCore.XMLElement("a:blip", [("r:embed", relID)]),
                SwiftOfficeCore.XMLElement("a:stretch", elements: [SwiftOfficeCore.XMLElement("a:fillRect")])
            ]),
            SwiftOfficeCore.XMLElement("pic:spPr", elements: [
                SwiftOfficeCore.XMLElement("a:xfrm", elements: [
                    SwiftOfficeCore.XMLElement("a:off", [("x", "0"), ("y", "0")]),
                    SwiftOfficeCore.XMLElement("a:ext", [("cx", cx), ("cy", cy)])
                ]),
                SwiftOfficeCore.XMLElement("a:prstGeom", [("prst", "rect")], elements: [SwiftOfficeCore.XMLElement("a:avLst")])
            ])
        ])
        let graphic = SwiftOfficeCore.XMLElement("a:graphic", elements: [
            SwiftOfficeCore.XMLElement("a:graphicData", [("uri", WordNamespaces.pic)], elements: [picture])
        ])
        let docPr = SwiftOfficeCore.XMLElement(
            "wp:docPr",
            [("id", id), ("name", name)] + (image.altText.map { [("descr", $0)] } ?? [])
        )
        let frameLocks = SwiftOfficeCore.XMLElement("wp:cNvGraphicFramePr", elements: [
            SwiftOfficeCore.XMLElement("a:graphicFrameLocks", [("noChangeAspect", "1")])
        ])

        switch image.placement {
        case .inline:
            return SwiftOfficeCore.XMLElement("w:drawing", elements: [
                SwiftOfficeCore.XMLElement("wp:inline", [("distT", "0"), ("distB", "0"), ("distL", "0"), ("distR", "0")], elements: [
                    SwiftOfficeCore.XMLElement("wp:extent", [("cx", cx), ("cy", cy)]),
                    docPr,
                    frameLocks,
                    graphic
                ])
            ])
        case .floating(let hOffset, let vOffset, let wrap):
            let posX = String(Int((hOffset * WordXML.emuPerPoint).rounded()))
            let posY = String(Int((vOffset * WordXML.emuPerPoint).rounded()))
            let behindDoc = wrap == .behindText ? "1" : "0"
            let poly = image.preservedWrapPolygon ?? Self.rectangularWrapPolygon()
            let wrapEl: SwiftOfficeCore.XMLElement = switch wrap {
            case .square, .inline:
                SwiftOfficeCore.XMLElement("wp:wrapSquare", [("wrapText", "bothSides")])
            case .tight:
                SwiftOfficeCore.XMLElement("wp:wrapTight", [("wrapText", "bothSides")], elements: [poly])
            case .through:
                SwiftOfficeCore.XMLElement("wp:wrapThrough", [("wrapText", "bothSides")], elements: [poly])
            case .topAndBottom:
                SwiftOfficeCore.XMLElement("wp:wrapTopAndBottom")
            case .behindText, .inFrontOfText:
                SwiftOfficeCore.XMLElement("wp:wrapNone")
            }
            return SwiftOfficeCore.XMLElement("w:drawing", elements: [
                SwiftOfficeCore.XMLElement("wp:anchor", [
                    ("distT", "0"), ("distB", "0"), ("distL", "114300"), ("distR", "114300"),
                    ("simplePos", "0"), ("relativeHeight", "251658240"), ("behindDoc", behindDoc),
                    ("locked", "0"), ("layoutInCell", "1"), ("allowOverlap", "1")
                ], elements: [
                    SwiftOfficeCore.XMLElement("wp:simplePos", [("x", "0"), ("y", "0")]),
                    SwiftOfficeCore.XMLElement("wp:positionH", [("relativeFrom", image.horizontalAnchor.rawValue)], elements: [
                        SwiftOfficeCore.XMLElement("wp:posOffset", text: posX)
                    ]),
                    SwiftOfficeCore.XMLElement("wp:positionV", [("relativeFrom", image.verticalAnchor.rawValue)], elements: [
                        SwiftOfficeCore.XMLElement("wp:posOffset", text: posY)
                    ]),
                    SwiftOfficeCore.XMLElement("wp:extent", [("cx", cx), ("cy", cy)]),
                    SwiftOfficeCore.XMLElement("wp:effectExtent", [("l", "0"), ("t", "0"), ("r", "0"), ("b", "0")]),
                    wrapEl,
                    docPr,
                    frameLocks,
                    graphic
                ])
            ])
        }
    }

    private mutating func shapeDrawing(_ shape: WordShape, part: String) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let id = String(drawingID)
        drawingID += 1
        let cx = String(Int((max(shape.width, 1) * WordXML.emuPerPoint).rounded()))
        let cy = String(Int((max(shape.height, 1) * WordXML.emuPerPoint).rounded()))
        let name = "Shape \(id)"

        var xfrmAttrs: [(String, String)] = []
        if shape.rotationDegrees != 0 {
            xfrmAttrs.append(("rot", String(Int((shape.rotationDegrees * 60_000).rounded()))))
        }
        let geomEl: SwiftOfficeCore.XMLElement
        if let custom = shape.customGeometry {
            geomEl = custom.toXMLElement(namespacePrefix: "a")
        } else {
            geomEl = SwiftOfficeCore.XMLElement(
                "a:prstGeom",
                [("prst", shape.geometry.ooxmlName)],
                elements: [SwiftOfficeCore.XMLElement("a:avLst")]
            )
        }

        var spPrChildren: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("a:xfrm", xfrmAttrs, elements: [
                SwiftOfficeCore.XMLElement("a:off", [("x", "0"), ("y", "0")]),
                SwiftOfficeCore.XMLElement("a:ext", [("cx", cx), ("cy", cy)])
            ]),
            geomEl
        ]
        if let fill = shape.fillColor.flatMap(WordXML.hexColor) {
            spPrChildren.append(SwiftOfficeCore.XMLElement("a:solidFill", elements: [
                SwiftOfficeCore.XMLElement("a:srgbClr", [("val", fill)])
            ]))
        } else {
            spPrChildren.append(SwiftOfficeCore.XMLElement("a:noFill"))
        }

        if let stroke = shape.strokeColor.flatMap(WordXML.hexColor), shape.strokeWidth > 0 {
            var lnChildren: [SwiftOfficeCore.XMLElement] = [
                SwiftOfficeCore.XMLElement("a:solidFill", elements: [
                    SwiftOfficeCore.XMLElement("a:srgbClr", [("val", stroke)])
                ])
            ]
            if shape.isDashed {
                lnChildren.append(SwiftOfficeCore.XMLElement("a:prstDash", [("val", "dash")]))
            }
            let wEmu = String(Int((shape.strokeWidth * WordXML.emuPerPoint).rounded()))
            spPrChildren.append(SwiftOfficeCore.XMLElement("a:ln", [("w", wEmu)], elements: lnChildren))
        } else {
            spPrChildren.append(SwiftOfficeCore.XMLElement("a:ln", elements: [SwiftOfficeCore.XMLElement("a:noFill")]))
        }

        let isConnector = shape.geometry == .line
            || shape.geometry.ooxmlName.lowercased().contains("connector")
        var wspChildren: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement(isConnector ? "wps:cNvCnPr" : "wps:cNvSpPr"),
            SwiftOfficeCore.XMLElement("wps:spPr", elements: spPrChildren)
        ]
        if !shape.textBlocks.isEmpty {
            var txbxBlocks = try blocks(shape.textBlocks, part: part, pageTextWidth: max(18, shape.width - 14))
            if txbxBlocks.last?.localName != "p" { txbxBlocks.append(SwiftOfficeCore.XMLElement("w:p")) }
            wspChildren.append(SwiftOfficeCore.XMLElement("wps:txbx", elements: [
                SwiftOfficeCore.XMLElement("w:txbxContent", elements: txbxBlocks)
            ]))
        }
        let anchorVal = switch shape.verticalAlignment {
        case .top: "t"
        case .center: "ctr"
        case .bottom: "b"
        }
        wspChildren.append(SwiftOfficeCore.XMLElement("wps:bodyPr", [
            ("rot", "0"),
            ("vert", "horz"),
            ("wrap", "square"),
            ("lIns", String(Int((shape.padding.left * WordXML.emuPerPoint).rounded()))),
            ("tIns", String(Int((shape.padding.top * WordXML.emuPerPoint).rounded()))),
            ("rIns", String(Int((shape.padding.right * WordXML.emuPerPoint).rounded()))),
            ("bIns", String(Int((shape.padding.bottom * WordXML.emuPerPoint).rounded()))),
            ("anchor", anchorVal),
            ("anchorCtr", "0")
        ], elements: [SwiftOfficeCore.XMLElement("a:noAutofit")]))

        let wsp = SwiftOfficeCore.XMLElement("wps:wsp", elements: wspChildren)
        return SwiftOfficeCore.XMLElement("w:drawing", elements: [
            SwiftOfficeCore.XMLElement("wp:inline", [("distT", "0"), ("distB", "0"), ("distL", "0"), ("distR", "0")], elements: [
                SwiftOfficeCore.XMLElement("wp:extent", [("cx", cx), ("cy", cy)]),
                SwiftOfficeCore.XMLElement(
                    "wp:docPr",
                    [("id", id), ("name", name)] + (shape.altText.map { [("descr", $0)] } ?? [])
                ),
                SwiftOfficeCore.XMLElement("wp:cNvGraphicFramePr"),
                SwiftOfficeCore.XMLElement("a:graphic", elements: [
                    SwiftOfficeCore.XMLElement("a:graphicData", [("uri", WordNamespaces.wps)], elements: [wsp])
                ])
            ])
        ])
    }

    private mutating func chartDrawing(_ wordChart: WordChart, part: String) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let chartPath: String
        if let preserved = wordChart.preservedChartPart,
           preserved.chart == wordChart.chart,
           package.hasPart(preserved.chartPath),
           !claimedPreservedParts.contains(preserved.chartPath) {
            claimedPreservedParts.insert(preserved.chartPath)
            protectPartAndDependencies(preserved.chartPath)
            chartPath = preserved.chartPath
        } else {
            while package.hasPart("/word/charts/chart\(chartIndex).xml")
                && !orphanCandidates.contains("/word/charts/chart\(chartIndex).xml") {
                chartIndex += 1
            }
            let idx = chartIndex
            chartIndex += 1
            let newChartPath = "/word/charts/chart\(idx).xml"
            let wbPath = "/word/embeddings/Microsoft_Excel_Worksheet\(idx).xlsx"
            orphanCandidates.remove(newChartPath)
            orphanCandidates.remove(wbPath)
            package.relationshipsByPart[newChartPath] = nil

            let wbData = try DrawingMLChartWorkbookCodec.buildWorkbookData(
                for: wordChart.chart,
                deterministicTimestamps: true,
                limits: limits
            )
            package.setBinaryPart(wbPath, contentType: WordContentTypes.workbook, data: wbData)
            package.defaultContentTypes["xlsx"] = WordContentTypes.workbook

            let wbRelID = package.addRelationship(
                from: newChartPath,
                type: WordRelationshipTypes.package,
                target: OPCPackage.relativeTarget(to: wbPath, from: newChartPath)
            )
            let chartDoc = DrawingMLChartWriter.buildChartDocument(for: wordChart.chart, workbookRelId: wbRelID)
            try package.setXMLPart(newChartPath, contentType: WordContentTypes.chart, document: chartDoc)
            chartPath = newChartPath
        }

        let chartRelID = package.addRelationship(
            from: part,
            type: WordRelationshipTypes.chart,
            target: OPCPackage.relativeTarget(to: chartPath, from: part)
        )

        let id = String(drawingID)
        drawingID += 1
        let cx = String(Int((max(wordChart.width, 1) * WordXML.emuPerPoint).rounded()))
        let cy = String(Int((max(wordChart.height, 1) * WordXML.emuPerPoint).rounded()))
        let name = "Chart \(id)"

        return SwiftOfficeCore.XMLElement("w:drawing", elements: [
            SwiftOfficeCore.XMLElement("wp:inline", [("distT", "0"), ("distB", "0"), ("distL", "0"), ("distR", "0")], elements: [
                SwiftOfficeCore.XMLElement("wp:extent", [("cx", cx), ("cy", cy)]),
                SwiftOfficeCore.XMLElement(
                    "wp:docPr",
                    [("id", id), ("name", name)] + (wordChart.altText.map { [("descr", $0)] } ?? [])
                ),
                SwiftOfficeCore.XMLElement("wp:cNvGraphicFramePr"),
                SwiftOfficeCore.XMLElement("a:graphic", elements: [
                    SwiftOfficeCore.XMLElement("a:graphicData", [("uri", WordNamespaces.c)], elements: [
                        SwiftOfficeCore.XMLElement("c:chart", [("r:id", chartRelID)])
                    ])
                ])
            ])
        ])
    }

    private mutating func mediaPart(for asset: ImageAsset) throws(OfficeError) -> String {
        let key = MediaKey(asset.data)
        if let existing = mediaPathByDigest[key] { return existing }
        var embedded = asset
        var metadata = try asset.inspectMetadata(limits: limits)
        if !metadata.format.isNativelyEmbeddable {
            (embedded, metadata) = try asset.normalizedForEmbedding(limits: limits)
        }
        let ext = metadata.format.fileExtension
        while package.hasPart("/word/media/image\(mediaIndex).\(ext)")
            && !orphanCandidates.contains("/word/media/image\(mediaIndex).\(ext)") {
            mediaIndex += 1
        }
        let path = "/word/media/image\(mediaIndex).\(ext)"
        mediaIndex += 1
        orphanCandidates.remove(path)
        package.setBinaryPart(path, defaultExtensionType: (ext, metadata.format.mimeType), data: embedded.data)
        mediaPathByDigest[key] = path
        return path
    }

    // MARK: - Borders & Tables

    private func serializeBorder(name: String, border: WordBorder) -> SwiftOfficeCore.XMLElement {
        if border.style == .none || border.widthPt <= 0 {
            return SwiftOfficeCore.XMLElement(name, [("w:val", "none")])
        }
        let sz = String(max(2, min(96, Int((border.widthPt * 8).rounded()))))
        let color = border.colorHex.flatMap(WordXML.hexColor) ?? "auto"
        let space = String(max(0, Int(border.spacePt.rounded())))
        return SwiftOfficeCore.XMLElement(name, [
            ("w:val", border.style.rawValue),
            ("w:sz", sz),
            ("w:space", space),
            ("w:color", color)
        ])
    }

    private func serializeBorders(name: String, borders: WordBorders, includeInside: Bool) -> SwiftOfficeCore.XMLElement? {
        var edges: [SwiftOfficeCore.XMLElement] = []
        if let top = borders.top { edges.append(serializeBorder(name: "w:top", border: top)) }
        if let left = borders.left { edges.append(serializeBorder(name: "w:left", border: left)) }
        if let bottom = borders.bottom { edges.append(serializeBorder(name: "w:bottom", border: bottom)) }
        if let right = borders.right { edges.append(serializeBorder(name: "w:right", border: right)) }
        if includeInside {
            if let insideH = borders.insideHorizontal { edges.append(serializeBorder(name: "w:insideH", border: insideH)) }
            if let insideV = borders.insideVertical { edges.append(serializeBorder(name: "w:insideV", border: insideV)) }
        }
        return edges.isEmpty ? nil : SwiftOfficeCore.XMLElement(name, elements: edges)
    }

    private func serializeCellPadding(name: String, padding: WordCellPadding) -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement(name, elements: [
            SwiftOfficeCore.XMLElement("w:top", [("w:w", WordXML.twips(padding.top)), ("w:type", "dxa")]),
            SwiftOfficeCore.XMLElement("w:left", [("w:w", WordXML.twips(padding.left)), ("w:type", "dxa")]),
            SwiftOfficeCore.XMLElement("w:bottom", [("w:w", WordXML.twips(padding.bottom)), ("w:type", "dxa")]),
            SwiftOfficeCore.XMLElement("w:right", [("w:w", WordXML.twips(padding.right)), ("w:type", "dxa")])
        ])
    }

    private mutating func table(_ table: WordTable, part: String, pageTextWidth: Double) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let columns = max(table.columnCount, table.columnWidths.count, 1)
        var widths = table.columnWidths.map { max($0, 0) }
        if widths.count < columns {
            let used = widths.reduce(0, +)
            let remainingCols = Double(columns - widths.count)
            let fill = max(pageTextWidth - used, 36 * remainingCols) / remainingCols
            widths += Array(repeating: fill, count: columns - widths.count)
        }
        let totalTwips = widths.reduce(0) { $0 + max(0, Int(($1 * 20).rounded())) }

        var tableProperties: [SwiftOfficeCore.XMLElement] = []
        if let styleID = table.styleID, !styleID.isEmpty {
            tableProperties.append(SwiftOfficeCore.XMLElement("w:tblStyle", [("w:val", styleID)]))
        }
        if table.isRightToLeft {
            tableProperties.append(SwiftOfficeCore.XMLElement("w:bidiVisual"))
        }
        if totalTwips > 0 {
            tableProperties.append(SwiftOfficeCore.XMLElement("w:tblW", [("w:w", String(totalTwips)), ("w:type", "dxa")]))
        } else {
            tableProperties.append(SwiftOfficeCore.XMLElement("w:tblW", [("w:w", "0"), ("w:type", "auto")]))
        }
        if let align = table.alignment {
            let jcVal = switch align {
            case .left, .justify: "left"
            case .center: "center"
            case .right: "right"
            }
            tableProperties.append(SwiftOfficeCore.XMLElement("w:jc", [("w:val", jcVal)]))
        }
        if let customBorders = table.borders,
           let bdrEl = serializeBorders(name: "w:tblBorders", borders: customBorders, includeInside: true) {
            tableProperties.append(bdrEl)
        } else if table.hasBorders {
            let edges = ["top", "left", "bottom", "right", "insideH", "insideV"].map {
                SwiftOfficeCore.XMLElement("w:\($0)", [("w:val", "single"), ("w:sz", "4"), ("w:space", "0"), ("w:color", "auto")])
            }
            tableProperties.append(SwiftOfficeCore.XMLElement("w:tblBorders", elements: edges))
        }
        tableProperties.append(SwiftOfficeCore.XMLElement("w:tblLayout", [("w:type", "fixed")]))
        if let pad = table.cellPadding {
            tableProperties.append(serializeCellPadding(name: "w:tblCellMar", padding: pad))
        }
        tableProperties.append(SwiftOfficeCore.XMLElement("w:tblLook", [
            ("w:val", "04A0"), ("w:firstRow", "1"), ("w:lastRow", "0"),
            ("w:firstColumn", "1"), ("w:lastColumn", "0"), ("w:noHBand", "0"), ("w:noVBand", "1")
        ]))

        var children = [
            SwiftOfficeCore.XMLElement("w:tblPr", elements: tableProperties),
            SwiftOfficeCore.XMLElement("w:tblGrid", elements: widths.map {
                SwiftOfficeCore.XMLElement("w:gridCol", [("w:w", WordXML.twips($0))])
            })
        ]
        for row in table.rows {
            var trPrChildren: [SwiftOfficeCore.XMLElement] = []
            if row.isHeader { trPrChildren.append(SwiftOfficeCore.XMLElement("w:tblHeader")) }
            if row.cantSplit { trPrChildren.append(SwiftOfficeCore.XMLElement("w:cantSplit")) }
            if let height = row.height, height > 0 {
                trPrChildren.append(SwiftOfficeCore.XMLElement("w:trHeight", [
                    ("w:val", WordXML.twips(height)),
                    ("w:hRule", row.isExactHeight ? "exact" : "atLeast")
                ]))
            }
            var rowChildren: [SwiftOfficeCore.XMLElement] = trPrChildren.isEmpty
                ? []
                : [SwiftOfficeCore.XMLElement("w:trPr", elements: trPrChildren)]
            var column = 0
            for cell in row.cells.isEmpty ? [WordTableCell()] : row.cells {
                let span = max(1, cell.columnSpan)
                let width = widths[min(column, widths.count - 1)..<min(column + span, widths.count)].reduce(0, +)
                column += span
                var cellProperties = [SwiftOfficeCore.XMLElement("w:tcW", [("w:w", WordXML.twips(width)), ("w:type", "dxa")])]
                if span > 1 { cellProperties.append(SwiftOfficeCore.XMLElement("w:gridSpan", [("w:val", String(span))])) }
                if let merge = cell.verticalMerge {
                    cellProperties.append(SwiftOfficeCore.XMLElement("w:vMerge", merge == .restart ? [("w:val", "restart")] : []))
                }
                if let cellBorders = cell.borders,
                   let bdrEl = serializeBorders(name: "w:tcBorders", borders: cellBorders, includeInside: false) {
                    cellProperties.append(bdrEl)
                }
                if let fill = cell.backgroundColor.flatMap(WordXML.hexColor) {
                    cellProperties.append(SwiftOfficeCore.XMLElement("w:shd", [("w:val", "clear"), ("w:color", "auto"), ("w:fill", fill)]))
                }
                if let pad = cell.padding {
                    cellProperties.append(serializeCellPadding(name: "w:tcMar", padding: pad))
                }
                if let textDir = cell.textDirection {
                    cellProperties.append(SwiftOfficeCore.XMLElement("w:textDirection", [("w:val", textDir.rawValue)]))
                }
                if let vAlign = cell.verticalAlignment {
                    cellProperties.append(SwiftOfficeCore.XMLElement("w:vAlign", [("w:val", vAlign.rawValue)]))
                }
                var content = try blocks(cell.blocks, part: part, pageTextWidth: max(18, width - 10.8))
                if content.last?.localName != "p" { content.append(SwiftOfficeCore.XMLElement("w:p")) }
                rowChildren.append(SwiftOfficeCore.XMLElement(
                    "w:tc",
                    elements: [SwiftOfficeCore.XMLElement("w:tcPr", elements: cellProperties)] + content
                ))
            }
            children.append(SwiftOfficeCore.XMLElement("w:tr", elements: rowChildren))
        }
        return SwiftOfficeCore.XMLElement("w:tbl", elements: children)
    }

    // MARK: - Linear-Time Reference-Counted Orphan Cleanup

    private mutating func removeOrphans() {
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

// MARK: - Styles

struct WordStyleIDs {
    private var root: SwiftOfficeCore.XMLElement
    private var sheet: WordStyleSheet
    private var path: String
    private var changed: Bool

    init(package: inout OPCPackage, mainPath: String, limits: SecurityLimits) throws(OfficeError) {
        if let rel = package.relationships(for: mainPath).first(where: { !$0.isExternal && $0.type.hasSuffix("/styles") }) {
            path = OPCPackage.resolveTarget(rel.target, relativeTo: mainPath)
            if let existing = try package.xmlPart(path, limits: limits)?.root {
                root = existing
                changed = false
            } else {
                root = Self.baseStyles
                changed = true
            }
        } else {
            path = "/word/styles.xml"
            root = Self.baseStyles
            changed = true
            _ = package.addRelationship(
                from: mainPath,
                type: WordRelationshipTypes.styles,
                target: OPCPackage.relativeTarget(to: path, from: mainPath)
            )
        }
        sheet = WordStyleSheet(root)
    }

    mutating func id(for style: WordParagraphStyle) -> String? {
        switch style {
        case .normal:
            return nil
        case .custom(let id):
            return id
        case .title:
            return ensure(name: "Title", preferredID: "Title", size: 56, spacingAfterTwips: 80, outline: nil)
        case .heading(let rawLevel):
            let level = min(max(rawLevel, 1), 9)
            let sizes = [32, 26, 24, 22, 22, 22, 22, 22, 22]
            return ensure(
                name: "heading \(level)",
                preferredID: "Heading\(level)",
                size: sizes[level - 1],
                spacingAfterTwips: 0,
                outline: level - 1
            )
        }
    }

    mutating func hyperlinkID() -> String {
        if let id = sheet.idByName["hyperlink"] { return id }
        let id = uniqueID("Hyperlink")
        root.append(SwiftOfficeCore.XMLElement("w:style", [("w:type", "character"), ("w:styleId", id)], elements: [
            SwiftOfficeCore.XMLElement("w:name", [("w:val", "Hyperlink")]),
            SwiftOfficeCore.XMLElement("w:uiPriority", [("w:val", "99")]),
            SwiftOfficeCore.XMLElement("w:unhideWhenUsed"),
            SwiftOfficeCore.XMLElement("w:rPr", elements: [
                SwiftOfficeCore.XMLElement("w:color", [("w:val", "0563C1")]),
                SwiftOfficeCore.XMLElement("w:u", [("w:val", "single")])
            ])
        ]))
        register(id: id, name: "Hyperlink")
        return id
    }

    mutating func noteReferenceID(kind: String) -> String {
        let styleName = "\(kind) reference"
        let preferred = kind == "footnote" ? "FootnoteReference" : "EndnoteReference"
        if let id = sheet.idByName[styleName] { return id }
        if sheet.allIDs.contains(preferred) { return preferred }
        let id = uniqueID(preferred)
        root.append(SwiftOfficeCore.XMLElement("w:style", [("w:type", "character"), ("w:styleId", id)], elements: [
            SwiftOfficeCore.XMLElement("w:name", [("w:val", styleName)]),
            SwiftOfficeCore.XMLElement("w:uiPriority", [("w:val", "99")]),
            SwiftOfficeCore.XMLElement("w:semiHidden"),
            SwiftOfficeCore.XMLElement("w:unhideWhenUsed"),
            SwiftOfficeCore.XMLElement("w:rPr", elements: [
                SwiftOfficeCore.XMLElement("w:vertAlign", [("w:val", "superscript")])
            ])
        ]))
        register(id: id, name: styleName)
        return id
    }

    func write(into package: inout OPCPackage) throws(OfficeError) {
        guard changed else { return }
        try package.setXMLPart(path, contentType: WordContentTypes.styles, document: SwiftOfficeCore.XMLDocument(root: root))
    }

    private mutating func ensure(
        name: String,
        preferredID: String,
        size: Int,
        spacingAfterTwips: Int,
        outline: Int?
    ) -> String {
        if let id = sheet.idByName[name.lowercased()] { return id }
        let id = uniqueID(preferredID)
        var paragraphProperties = [
            SwiftOfficeCore.XMLElement("w:keepNext"),
            SwiftOfficeCore.XMLElement("w:keepLines"),
            SwiftOfficeCore.XMLElement("w:spacing", [("w:before", outline == nil ? "0" : "240"), ("w:after", String(spacingAfterTwips))])
        ]
        if let outline { paragraphProperties.append(SwiftOfficeCore.XMLElement("w:outlineLvl", [("w:val", String(outline))])) }
        let normalID = sheet.defaultParagraphStyleID
        root.append(SwiftOfficeCore.XMLElement("w:style", [("w:type", "paragraph"), ("w:styleId", id)], elements:
            [SwiftOfficeCore.XMLElement("w:name", [("w:val", name)])]
            + (normalID.map { [
                SwiftOfficeCore.XMLElement("w:basedOn", [("w:val", $0)]),
                SwiftOfficeCore.XMLElement("w:next", [("w:val", $0)])
            ] } ?? [])
            + [
                SwiftOfficeCore.XMLElement("w:uiPriority", [("w:val", outline == nil ? "10" : "9")]),
                SwiftOfficeCore.XMLElement("w:qFormat"),
                SwiftOfficeCore.XMLElement("w:pPr", elements: paragraphProperties),
                SwiftOfficeCore.XMLElement("w:rPr", elements: [
                    SwiftOfficeCore.XMLElement("w:b"),
                    SwiftOfficeCore.XMLElement("w:bCs"),
                    SwiftOfficeCore.XMLElement("w:sz", [("w:val", String(size))]),
                    SwiftOfficeCore.XMLElement("w:szCs", [("w:val", String(size))])
                ])
            ]))
        register(id: id, name: name)
        return id
    }

    private func uniqueID(_ preferred: String) -> String {
        var id = preferred
        var suffix = 2
        while sheet.allIDs.contains(id) { id = preferred + String(suffix); suffix += 1 }
        return id
    }

    private mutating func register(id: String, name: String) {
        sheet.allIDs.insert(id)
        sheet.idByName[name.lowercased()] = id
        changed = true
    }

    private static let baseStyles: SwiftOfficeCore.XMLElement = {
        let font = [("w:ascii", "Calibri"), ("w:hAnsi", "Calibri"), ("w:eastAsia", "Calibri"), ("w:cs", "Calibri")]
        return SwiftOfficeCore.XMLElement("w:styles", [("xmlns:w", WordNamespaces.w)], elements: [
            SwiftOfficeCore.XMLElement("w:docDefaults", elements: [
                SwiftOfficeCore.XMLElement("w:rPrDefault", elements: [SwiftOfficeCore.XMLElement("w:rPr", elements: [
                    SwiftOfficeCore.XMLElement("w:rFonts", font),
                    SwiftOfficeCore.XMLElement("w:sz", [("w:val", "22")]),
                    SwiftOfficeCore.XMLElement("w:szCs", [("w:val", "22")]),
                    SwiftOfficeCore.XMLElement("w:lang", [("w:val", "en-US")])
                ])]),
                SwiftOfficeCore.XMLElement("w:pPrDefault", elements: [SwiftOfficeCore.XMLElement("w:pPr", elements: [
                    SwiftOfficeCore.XMLElement("w:spacing", [("w:after", "160"), ("w:line", "259"), ("w:lineRule", "auto")])
                ])])
            ]),
            SwiftOfficeCore.XMLElement("w:style", [("w:type", "paragraph"), ("w:default", "1"), ("w:styleId", "Normal")], elements: [
                SwiftOfficeCore.XMLElement("w:name", [("w:val", "Normal")]), SwiftOfficeCore.XMLElement("w:qFormat")
            ]),
            SwiftOfficeCore.XMLElement("w:style", [("w:type", "character"), ("w:default", "1"), ("w:styleId", "DefaultParagraphFont")], elements: [
                SwiftOfficeCore.XMLElement("w:name", [("w:val", "Default Paragraph Font")]),
                SwiftOfficeCore.XMLElement("w:uiPriority", [("w:val", "1")]),
                SwiftOfficeCore.XMLElement("w:semiHidden"),
                SwiftOfficeCore.XMLElement("w:unhideWhenUsed")
            ]),
            SwiftOfficeCore.XMLElement("w:style", [("w:type", "table"), ("w:default", "1"), ("w:styleId", "TableNormal")], elements: [
                SwiftOfficeCore.XMLElement("w:name", [("w:val", "Normal Table")]),
                SwiftOfficeCore.XMLElement("w:uiPriority", [("w:val", "99")]),
                SwiftOfficeCore.XMLElement("w:semiHidden"),
                SwiftOfficeCore.XMLElement("w:unhideWhenUsed"),
                SwiftOfficeCore.XMLElement("w:tblPr", elements: [
                    SwiftOfficeCore.XMLElement("w:tblInd", [("w:w", "0"), ("w:type", "dxa")]),
                    SwiftOfficeCore.XMLElement("w:tblCellMar", elements: [
                        SwiftOfficeCore.XMLElement("w:top", [("w:w", "0"), ("w:type", "dxa")]),
                        SwiftOfficeCore.XMLElement("w:left", [("w:w", "108"), ("w:type", "dxa")]),
                        SwiftOfficeCore.XMLElement("w:bottom", [("w:w", "0"), ("w:type", "dxa")]),
                        SwiftOfficeCore.XMLElement("w:right", [("w:w", "108"), ("w:type", "dxa")])
                    ])
                ])
            ])
        ])
    }()
}

// MARK: - Numbering

struct WordNumberingBuilder {
    private var root: SwiftOfficeCore.XMLElement?
    private var path: String?
    private var existingNumIDs: Set<Int> = []
    private var nextAbstractID = 0
    private var nextNumID = 1
    private var abstractIDs: [WordListKind: Int] = [:]
    private var bulletNumID: Int?
    private var sequenceNumID: Int?
    private var added: [SwiftOfficeCore.XMLElement] = []
    private var addedAbstracts: [SwiftOfficeCore.XMLElement] = []

    init(package: OPCPackage, mainPath: String, limits: SecurityLimits) throws(OfficeError) {
        guard let rel = package.relationships(for: mainPath).first(where: { !$0.isExternal && $0.type.hasSuffix("/numbering") }) else {
            return
        }
        let partPath = OPCPackage.resolveTarget(rel.target, relativeTo: mainPath)
        guard let existing = try package.xmlPart(partPath, limits: limits)?.root else { return }
        root = existing
        path = partPath
        existingNumIDs = Set(existing.children(localName: "num").compactMap { $0.attribute(localName: "numId").flatMap(Int.init) })
        let absIDs = existing.children(localName: "abstractNum").compactMap { $0.attribute(localName: "abstractNumId").flatMap(Int.init) }
        nextAbstractID = (absIDs.max() ?? -1) + 1
        nextNumID = (existingNumIDs.max() ?? 0) + 1
    }

    mutating func beginSequence() { sequenceNumID = nil }

    mutating func numID(for item: WordListItem) -> Int {
        if let id = item.numberingID, existingNumIDs.contains(id) { return id }
        switch item.kind {
        case .bullet:
            if let bulletNumID { return bulletNumID }
            let id = addNum(kind: .bullet, restart: false)
            bulletNumID = id
            return id
        case .numbered:
            if let sequenceNumID { return sequenceNumID }
            let id = addNum(kind: .numbered, restart: true)
            sequenceNumID = id
            return id
        }
    }

    private mutating func addNum(kind: WordListKind, restart: Bool) -> Int {
        let abstractID = abstractIDs[kind] ?? {
            let id = nextAbstractID
            nextAbstractID += 1
            addedAbstracts.append(Self.abstractNum(id: id, kind: kind))
            return id
        }()
        abstractIDs[kind] = abstractID
        let id = nextNumID
        nextNumID += 1
        var num = SwiftOfficeCore.XMLElement("w:num", [("w:numId", String(id))], elements: [
            SwiftOfficeCore.XMLElement("w:abstractNumId", [("w:val", String(abstractID))])
        ])
        if restart {
            num.append(SwiftOfficeCore.XMLElement("w:lvlOverride", [("w:ilvl", "0")], elements: [
                SwiftOfficeCore.XMLElement("w:startOverride", [("w:val", "1")])
            ]))
        }
        added.append(num)
        return id
    }

    func write(into package: inout OPCPackage, mainPath: String) throws(OfficeError) {
        guard !added.isEmpty else { return }
        var numbering = root ?? SwiftOfficeCore.XMLElement("w:numbering", [("xmlns:w", WordNamespaces.w)])
        WordSchema.insertNumberingElements(abstractNums: addedAbstracts, nums: added, into: &numbering)
        let partPath = path ?? "/word/numbering.xml"
        if path == nil {
            _ = package.addRelationship(
                from: mainPath,
                type: WordRelationshipTypes.numbering,
                target: OPCPackage.relativeTarget(to: partPath, from: mainPath)
            )
        }
        try package.setXMLPart(partPath, contentType: WordContentTypes.numbering, document: SwiftOfficeCore.XMLDocument(root: numbering))
    }

    private static func abstractNum(id: Int, kind: WordListKind) -> SwiftOfficeCore.XMLElement {
        let bullets = ["\u{2022}", "o", "\u{25AA}"]
        let formats = ["decimal", "lowerLetter", "lowerRoman"]
        let levels = (0..<9).map { level in
            let isBullet = kind == .bullet
            var elements: [SwiftOfficeCore.XMLElement] = [
                SwiftOfficeCore.XMLElement("w:start", [("w:val", "1")]),
                SwiftOfficeCore.XMLElement("w:numFmt", [("w:val", isBullet ? "bullet" : formats[level % 3])]),
                SwiftOfficeCore.XMLElement("w:lvlText", [("w:val", isBullet ? bullets[level % 3] : "%\(level + 1).")]),
                SwiftOfficeCore.XMLElement("w:lvlJc", [("w:val", "left")]),
                SwiftOfficeCore.XMLElement("w:pPr", elements: [
                    SwiftOfficeCore.XMLElement("w:ind", [("w:left", String(720 * (level + 1))), ("w:hanging", "360")])
                ])
            ]
            if isBullet && level % 3 == 1 {
                elements.append(SwiftOfficeCore.XMLElement("w:rPr", elements: [
                    SwiftOfficeCore.XMLElement("w:rFonts", [("w:ascii", "Courier New"), ("w:hAnsi", "Courier New")])
                ]))
            }
            return SwiftOfficeCore.XMLElement("w:lvl", [("w:ilvl", String(level))], elements: elements)
        }
        return SwiftOfficeCore.XMLElement(
            "w:abstractNum",
            [("w:abstractNumId", String(id))],
            elements: [SwiftOfficeCore.XMLElement("w:multiLevelType", [("w:val", "hybridMultilevel")])] + levels
        )
    }
}
