import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension WordDocument {
    /// Serializes the document as an OOXML WordprocessingML package. An imported, unedited document
    /// is returned byte-for-byte; text-only edits patch `<w:t>` nodes in place and repair
    /// producer schema violations (see `WordConformance`); structural edits preserve unrelated
    /// parts, untouched headers/footers/charts, and preserved XML subtrees.
    /// A password encrypts the file; an empty one throws.
    public func data(password: String? = nil, limits: SecurityLimits = .standard) throws -> Data {
        try OOXMLCrypto.protect(plainData(limits: limits), password: password, limits: limits)
    }

    public func data(
        password: String? = nil, limits: SecurityLimits = .standard, conformance: OOXMLConformance
    ) throws -> Data {
        try OOXMLCrypto.protect(plainData(limits: limits, conformance: conformance), password: password, limits: limits)
    }

    private func plainData(limits: SecurityLimits, conformance: OOXMLConformance? = nil) throws(OfficeError) -> Data {
        if let sourcePackage, isUnmodifiedSinceImport() {
            guard let conformance, conformance != .preserve else { return sourcePackage }
            var package = try OPCPackage(data: sourcePackage, limits: limits)
            try package.translateStrictAddresses(limits: limits, toStrict: conformance == .strict)
            return try package.serialize(limits: limits)
        }
        let issues = colorIssues() + nestedTextBoxIssues()
        guard issues.isEmpty else { throw .invalidContent(ValidationReport(issues: issues)) }
        let document = withResolvedColors()
        if sourcePackage != nil, var patched = try document.patchedSource(limits: limits) {
            if let conformance {
                var strict = conformance == .strict
                if conformance == .preserve { strict = try patched.isStrict(limits: limits) }
                try patched.translateStrictAddresses(limits: limits, toStrict: strict)
            }
            return try patched.serialize(limits: limits)
        }
        var writer = try WordWriter(document: document, limits: limits)
        return try writer.serialize(conformance: conformance)
    }

    /// Saves the document, see `data(password:limits:)`. Replaces the file in one step.
    ///
    /// The extension of `url` decides the type: a template opened from `.dotx` becomes a
    /// document in a `.docx` file, and types without macros leave them out. An extension that is unknown or missing keeps
    /// `variant`, and one of another format throws `OfficeError.unsupportedConversion`.
    public func write(to url: URL, password: String? = nil, limits: SecurityLimits = .standard) throws {
        guard url.isFileURL else { throw OfficeError.invalidArgument("A local file URL is required") }
        var document = self
        document.variant = try variant.named(by: url)
        let bytes = try document.data(password: password, limits: limits)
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
    /// Comments whose range markers are written already.
    var started: Set<Int> = []
    var ended: Set<Int> = []
    /// Comments whose text is written but whose end marker the source keeps in a later block.
    var awaitingEnd: Set<Int> = []

    mutating func nextPosition() -> Int {
        defer { cursor += 1 }
        return cursor
    }

    mutating func startsAt(_ position: Int, candidateIDs: [Int]) -> [Int] {
        candidateIDs.filter { firstPositionByID[$0] == position && started.insert($0).inserted }
    }

    mutating func endsAt(_ position: Int, candidateIDs: [Int]) -> [Int] {
        candidateIDs.reversed().filter { lastPositionByID[$0] == position && ended.insert($0).inserted }
    }

    /// End markers for the comments in `awaitingEnd`, which nothing behind here is going to end.
    mutating func takeAwaitedEnds() -> [SwiftOfficeCore.XMLElement] {
        defer { awaitingEnd.removeAll() }
        ended.formUnion(awaitingEnd)
        return Self.markers("End", awaitingEnd)
    }

    static func markers(_ edge: String, _ ids: Set<Int>) -> [SwiftOfficeCore.XMLElement] {
        ids.sorted().map { SwiftOfficeCore.XMLElement("w:commentRange\(edge)", [("w:id", String($0))]) }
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
    /// The package as imported; `package` is edited in place. Strict files have Transitional addresses in both.
    let sourcePackage: OPCPackage?
    private let isStrict: Bool

    var story: WordStorySource?
    /// New IDs of bookmarks and fields that began in a copy and have not ended yet.
    var copiedBookmarks: [String: String] = [:]
    var copiedFields: [String: String] = [:]
    /// Header and footer parts whose XML went into a new part. Sections share them until one is edited.
    var writtenHeaderFooters: Set<String> = []
    /// Comments of the imported document that the caller removed.
    var removedComments: Set<Int> = []
    var preservedRelationshipIDs: [WordRelationshipKey: String] = [:]
    var copiedPartPaths: [ObjectIdentifier: [String: String]] = [:]
    var nextCopiedPart = 1
    var styles: WordStyleIDs
    var numbering: WordNumberingBuilder
    var mediaPathByDigest: [MediaKey: String] = [:]
    var drawingID = 1
    var bookmarkID = 1
    var revisionID = 1
    var usedRevisionIDs: Set<Int> = []
    var chartIndex = 1
    var hasNewChart = false
    var headerIndex = 1
    var footerIndex = 1
    var mediaIndex = 1
    var usedSDTIDs: Set<Int> = []
    /// IDs of content controls in the source, which may still be written.
    var reservedSDTIDs: Set<Int> = []
    var nextSDTID = 1_000_001
    var claimedPreservedParts: Set<String> = []
    var preservedPartRelationshipIDs: [String: String] = [:]
    var bookmarkNames = WordBookmarkNames()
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

        /// Without `bytes`: a document can show the same large picture thousands of times.
        func hash(into hasher: inout Hasher) {
            hasher.combine(count)
            hasher.combine(head)
            hasher.combine(tail)
        }
    }

    init(document: WordDocument, limits: SecurityLimits) throws(OfficeError) {
        self.document = document.claimingEachSourceOnce()
        self.limits = limits
        let effectiveVariant = document.variant.baseFormat == .word ? document.variant : .docx
        self.mainContentType = effectiveVariant.mainContentType

        if let source = document.sourcePackage {
            package = try OPCPackage(data: source, limits: limits)
            mainPath = try WordReader.mainDocumentPath(in: package, allowMacros: true)
            isStrict = try package.usesStrictAddresses(in: mainPath, limits: limits)
            if isStrict { try package.translateStrictAddresses(limits: limits) }
            try WordPartRole.separate(in: &package, mainPath: mainPath, limits: limits)
            sourcePackage = package
        } else {
            isStrict = false
            package = OPCPackage()
            mainPath = "/word/document.xml"
            package.addRelationship(from: "/", type: OPCRelationshipTypes.officeDocument, target: "word/document.xml")
            sourcePackage = nil
        }
        package.overrideContentTypes[mainPath] = mainContentType

        var regenerated = ["/image", "/hyperlink", "/header", "/footer", "/chart"]
        // `document` is the caller's here; the claims above turn an unedited part into itself, or add copies of notes and comments.
        let imported = document.importedSnapshot?.snapshot
        func isAsRead(_ stories: [[WordBlock]], _ read: [[WordBlock]]?) -> Bool {
            read.map { zip(stories, $0).allSatisfy { $0.hasSameSources(as: $1) } } ?? false
        }
        if imported?.comments != document.comments || self.document.comments.count != document.comments.count
            || !isAsRead(document.comments.map(\.blocks), imported?.comments.map(\.blocks)) {
            regenerated.append("/comments")
            if document.comments.isEmpty { regenerated += WordCommentThreads.relationshipSuffixes }
        }
        if imported?.footnotes != document.footnotes || self.document.footnotes.count != document.footnotes.count
            || !isAsRead(document.footnotes.map(\.blocks), imported?.footnotes.map(\.blocks)) { regenerated.append("/footnotes") }
        if imported?.endnotes != document.endnotes || self.document.endnotes.count != document.endnotes.count
            || !isAsRead(document.endnotes.map(\.blocks), imported?.endnotes.map(\.blocks)) { regenerated.append("/endnotes") }
        var kept: [OPCRelationship] = []
        for rel in package.relationships(for: mainPath) {
            if regenerated.contains(where: rel.type.hasSuffix) {
                if !rel.isExternal {
                    orphanCandidates.insert(OPCPackage.canonicalKey(OPCPackage.resolveTarget(rel.target, relativeTo: mainPath)))
                }
            } else {
                kept.append(rel)
            }
        }
        package.relationshipsByPart[OPCPackage.normalizePartPath(mainPath)] = kept

        styles = try WordStyleIDs(package: &package, mainPath: mainPath, limits: limits)
        numbering = try WordNumberingBuilder(package: package, mainPath: mainPath, limits: limits, map: document.numberingMap)

        try beginStory(readFrom: sourcePackage == nil ? nil : mainPath)
        let used = try Self.scanPreservedIDs(
            in: document, mainRoot: story?.root, package: sourcePackage ?? package, mainPath: mainPath, limits: limits
        )
        self.drawingID = used.drawing
        self.bookmarkID = used.bookmark
        self.revisionID = used.revision
        self.reservedSDTIDs = used.controls
        if sourcePackage == nil, let defaults = document.resolvedStyles.defaults {
            installParagraphStyles(defaults: defaults, definitions: document.resolvedStyles.stylesByID)
        }
        try findRemovedComments()
    }

    mutating func serialize(conformance: OOXMLConformance?) throws(OfficeError) -> Data {
        var allSections = document.sections
        protectUntouchedPreservedHeaderFooterParts(in: allSections)
        prepareTOCBookmarksIfNeeded(in: &allSections)
        try shortenBookmarkNames(in: allSections)
        var bodyComments = Self.buildCommentTracker(for: allSections.flatMap(\.blocks))

        var body: [SwiftOfficeCore.XMLElement] = []
        var pieces: [ControlledElements] = []
        for (secIdx, section) in allSections.enumerated() {
            let isLastSection = secIdx == allSections.count - 1
            var sectionPieces = try serializePieces(
                section.blocks,
                part: mainPath,
                pageTextWidth: section.pageSetup.textWidth,
                comments: &bodyComments
            )
            let sectPr = try sectionProperties(for: section, explicitBreakType: section.breakType)
            guard !isLastSection else {
                // What a content control holds can belong to several sections.
                body = wrapInContentControls(pieces + sectionPieces)
                Self.append(bodyComments.takeAwaitedEnds(), to: &body)
                if body.isEmpty { body.append(SwiftOfficeCore.XMLElement("w:p")) }
                body.append(sectPr)
                break
            }

            let source = section.source.value
            let isInSameControl = sectionPieces.last.map {
                $0.controls.isEmpty == (source?.breakControl == nil)
                    && $0.controls.last?.source.value === source?.breakControl?.source.value
            }
            if let carrier = source?.breakParagraph, story?.allowsVerbatim == true {
                var paragraph = carrier
                Self.attachSectPr(sectPr, toParagraph: &paragraph)
                sectionPieces.append(ControlledElements([paragraph], in: source?.breakControl))
            } else if isInSameControl == true, let piece = sectionPieces.indices.last,
                      let last = sectionPieces[piece].elements.indices.last,
                      sectionPieces[piece].elements[last].localName == "p",
                      sectionPieces[piece].elements[last].firstChild(localName: "pPr")?.firstChild(localName: "sectPr") == nil {
                Self.attachSectPr(sectPr, toParagraph: &sectionPieces[piece].elements[last])
            } else {
                sectionPieces.append(ControlledElements([SwiftOfficeCore.XMLElement("w:p", elements: [
                    SwiftOfficeCore.XMLElement("w:pPr", elements: [sectPr])
                ])]))
            }
            pieces += sectionPieces
        }

        finishStory(&body)
        let background = (story?.root.children(localName: "background") ?? []).map { emitSource($0, part: mainPath) }
        var root = SwiftOfficeCore.XMLElement(
            "w:document", elements: background + [SwiftOfficeCore.XMLElement("w:body", elements: body)]
        )
        WordSchema.finalizeRootNamespaces(on: &root, preserving: story?.root)
        try package.setXMLPart(mainPath, contentType: mainContentType, document: SwiftOfficeCore.XMLDocument(root: root))

        let sourceRoot = story?.root
        let fnSepIDs = try writeNotesPart(kind: "footnote", notes: document.footnotes)
        let enSepIDs = try writeNotesPart(kind: "endnote", notes: document.endnotes)
        try dropUnreferencedNotes(body: root, source: sourceRoot)
        try writeCommentsPart(document.comments)
        try writeSettingsPartIfNeeded(footnoteSeparatorIDs: fnSepIDs, endnoteSeparatorIDs: enSepIDs)
        if !document.properties.isEmpty || document.sourcePackage != nil {
            try package.writeDocumentProperties(document.properties)
        }

        try writeThemeIfNeeded()
        try styles.write(into: &package)
        try numbering.write(into: &package, mainPath: mainPath)
        try dropPeopleNobodyMentions()
        package.removeUnusedParts(orphanCandidates)
        try WordConformance.repair(&package, mainPath: mainPath, limits: limits)
        try package.repairChartReferences(keepsFileLinks: true, limits: limits)
        package.removeMacros(savingAs: document.variant)
        // Drawings name their content by an address, also in XML that comes from the source.
        if isStrict || conformance != nil {
            let strict = conformance == .strict || (conformance == .preserve && isStrict)
            try package.translateStrictAddresses(limits: limits, toStrict: strict)
        }
        return try package.serialize(limits: limits)
    }

    /// Charts name the colours of the theme. Without this part LibreOffice draws them black.
    private mutating func writeThemeIfNeeded() throws(OfficeError) {
        guard sourcePackage == nil || hasNewChart,
              !package.relationships(for: mainPath).contains(where: { WordPartRole($0) == .theme }) else { return }
        let path = WordPartRole.theme.unusedPath(in: package)
        package.addRelationship(
            from: mainPath, type: WordRelationshipTypes.base + "theme", target: OPCPackage.relativeTarget(to: path, from: mainPath)
        )
        try package.setXMLPart(path, contentType: ThemePart.contentType, document: ThemePart.document(document.resolvedStyles.theme))
    }

    /// Notes without a reference go, as in Word. Text that had none in the file already stays.
    private mutating func dropUnreferencedNotes(
        body: SwiftOfficeCore.XMLElement, source: SwiftOfficeCore.XMLElement?
    ) throws(OfficeError) {
        let referenced = WordUnreferencedNotes.references(in: body)
        let notes = document.footnotes.map { ("footnote \($0.id)", $0) } + document.endnotes.map { ("endnote \($0.id)", $0) }
        let unreferenced = notes.filter { !referenced.contains($0.0) }
        guard !unreferenced.isEmpty else { return }
        let before = source.map(WordUnreferencedNotes.references) ?? []
        let old = Set(unreferenced.filter { name, note in
            note.origin.value.map { $0.token === document.home && $0.id == note.id } == true && !before.contains(name)
        }.map(\.0))
        orphanCandidates.formUnion(try WordUnreferencedNotes.drop(
            from: &package, mainPath: mainPath, referenced: referenced, limits: limits,
            keeping: { old.contains($0) && !WordUnreferencedNotes.holdsDrawing($1) }
        ).targets.map(OPCPackage.canonicalKey))
    }

    private func storyPaths(in package: OPCPackage) -> [String] {
        let stories = package.relationships(for: mainPath).filter { relationship in
            WordPartRole(relationship)?.isStory == true
        }
        return [mainPath] + stories.map { OPCPackage.resolveTarget($0.target, relativeTo: mainPath) }
    }

    private func bookmarks(in sections: [WordSection]) -> Set<String> {
        var issues: [ValidationIssue] = []
        return WordDocument.collectAllBookmarks(
            sections: sections, footnotes: document.footnotes, endnotes: document.endnotes, comments: document.comments, into: &issues
        )
    }

    private mutating func shortenBookmarkNames(in sections: [WordSection]) throws(OfficeError) {
        let names = bookmarks(in: sections)
        guard names.contains(where: WordBookmarkNames.isLong) else { return }
        // Parts that are kept as they are may refer to the names that the file had already.
        var kept: Set<String> = []
        func collect(_ element: SwiftOfficeCore.XMLElement) {
            if element.localName == "bookmarkStart", let name = element.attribute(localName: "name") { kept.insert(name) }
            for case .element(let child) in element.children { collect(child) }
        }
        if let sourcePackage {
            for path in storyPaths(in: sourcePackage) {
                if let root = try sourcePackage.xmlPart(path, limits: limits)?.root { collect(root) }
            }
        }
        bookmarkNames = WordBookmarkNames(names, keeping: kept)
    }

    /// Keeps the entries of people that a comment or tracked change in the parts just written names.
    private mutating func dropPeopleNobodyMentions() throws(OfficeError) {
        let people = package.relationships(for: mainPath).filter { !$0.isExternal && $0.type.hasSuffix("/people") }
        guard !people.isEmpty else { return }
        var authors: Set<String> = []
        func collect(_ element: SwiftOfficeCore.XMLElement) {
            if let author = element.attribute(localName: "author") { authors.insert(author) }
            for case .element(let child) in element.children { collect(child) }
        }
        for path in storyPaths(in: package) {
            if let root = try package.xmlPart(path, limits: limits)?.root { collect(root) }
        }
        for relationship in people {
            let path = OPCPackage.resolveTarget(relationship.target, relativeTo: mainPath)
            guard var part = try package.xmlPart(path, limits: limits) else { continue }
            let entries = part.root.elementChildren
            let kept = entries.filter { $0.attribute(localName: "author").map(authors.contains) ?? true }
            if kept.isEmpty {
                package.relationshipsByPart[OPCPackage.normalizePartPath(mainPath)]?.removeAll { $0.id == relationship.id }
                orphanCandidates.insert(OPCPackage.canonicalKey(path))
            } else if kept.count < entries.count {
                part.root.children = kept.map { .element($0) }
                try package.setXMLPart(path, contentType: nil, document: part)
            }
        }
    }

    /// Finds the comments the caller removed and clears their marks from parts that are otherwise kept as they are.
    private mutating func findRemovedComments() throws(OfficeError) {
        removedComments = document.importedCommentIDs.subtracting(document.comments.map(\.id))
        guard !removedComments.isEmpty, let sourcePackage else { return }
        for relationship in sourcePackage.relationships(for: mainPath) {
            guard let role = WordPartRole(relationship), role.isStory, role != .comments else { continue }
            let path = OPCPackage.resolveTarget(relationship.target, relativeTo: mainPath)
            guard var part = try package.xmlPart(path, limits: limits),
                  let cleared = WordRangeMarkup.withoutComments(removedComments, in: part.root), cleared != part.root else { continue }
            part.root = cleared
            try package.setXMLPart(path, contentType: nil, document: part)
        }
    }

    /// Repairs what edits left of a story's markers.
    private func finishStory(_ elements: inout [SwiftOfficeCore.XMLElement]) {
        if !removedComments.isEmpty {
            elements = elements.compactMap { WordRangeMarkup.withoutComments(removedComments, in: $0) }
        }
        WordRangeMarkup.repairPairs(in: &elements)
        bookmarkNames.replace(in: &elements)
        WordControlRepair.repair(in: &elements)
    }

    private static func attachSectPr(
        _ sectPr: SwiftOfficeCore.XMLElement,
        toParagraph paragraph: inout SwiftOfficeCore.XMLElement
    ) {
        if let pPrIdx = paragraph.children.firstIndex(where: {
            if case .element(let el) = $0 { return el.localName == "pPr" }
            return false
        }), case .element(var pPr) = paragraph.children[pPrIdx] {
            WordPropertyPreservation.insertSectionProperties(sectPr, into: &pPr)
            paragraph.children[pPrIdx] = .element(pPr)
        } else {
            let pPr = SwiftOfficeCore.XMLElement("w:pPr", elements: [sectPr])
            paragraph.children.insert(.element(pPr), at: 0)
        }
    }

    private mutating func prepareTOCBookmarksIfNeeded(in allSections: inout [WordSection]) {
        let hasTOC = allSections.contains { sec in
            sec.blocks.contains { block in
                // An unedited one is written back as read, so it needs no new bookmarks.
                guard case .paragraph(let para) = block, para.source.value?.original != para else { return false }
                return para.content.contains { inline in
                    if case .field(let f) = inline, case .toc = f.kind { return f.cachedResult == nil }
                    return false
                }
            }
        }
        guard hasTOC else { return }

        let usedBookmarks = Set(bookmarks(in: allSections).map { $0.lowercased() })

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
                    while usedBookmarks.contains("_toc\(tocSeq)") { tocSeq += 1 }
                    anchor = "_Toc\(tocSeq)"
                    tocSeq += 1
                    para.bookmarks.append(anchor)
                    allSections[sIdx].blocks[bIdx] = .paragraph(para)
                }
                collected.append((min(max(rawLvl, 1), 9), title, anchor))
            }
        }
        tocEntries = collected
    }
}

// MARK: - Section Properties, Headers, Footers, Notes, Comments and Orphan Cleanup

extension WordWriter {
    mutating func protectUntouchedPreservedHeaderFooterParts(in sections: [WordSection]) {
        for section in sections {
            for (slotKey, key) in WordSection.headerFooterSlots {
                if let blocks = section[keyPath: key],
                   let preserved = section.preservedHeaderFooters[slotKey],
                   blocks.isAsRead(preserved.blocks),
                   package.hasPart(preserved.partPath) {
                    protectPartAndDependencies(preserved.partPath)
                }
            }
        }
    }

    static func scanPreservedIDs(
        in document: WordDocument,
        mainRoot: SwiftOfficeCore.XMLElement?,
        package: OPCPackage,
        mainPath: String,
        limits: SecurityLimits
    ) throws(OfficeError) -> (drawing: Int, bookmark: Int, revision: Int, controls: Set<Int>) {
        var used = (drawing: 1, bookmark: 1, revision: 1, controls: Set<Int>())
        // The numbers are the next free ones.
        func highest(_ next: Int, _ element: SwiftOfficeCore.XMLElement) -> Int {
            element.attribute(localName: "id").flatMap(Int.init).map { nextNumber(after: [next - 1, $0]) } ?? next
        }
        func walkXML(_ el: SwiftOfficeCore.XMLElement) {
            switch el.localName {
            case "docPr", "cNvPr": used.drawing = highest(used.drawing, el)
            case "bookmarkStart", "bookmarkEnd": used.bookmark = highest(used.bookmark, el)
            case "ins", "del", "moveFrom", "moveTo": used.revision = highest(used.revision, el)
            case "sdtPr": if let id = el.firstChild(localName: "id")?.intValue { used.controls.insert(id) }
            default: if el.localName.hasSuffix("Change") { used.revision = highest(used.revision, el) }
            }
            for case .element(let child) in el.children { walkXML(child) }
        }

        func walkInlines(_ inlines: [WordInline]) {
            for inline in inlines {
                switch inline {
                case .preserved(let node):
                    walkXML(node.xml)
                case .math(let math):
                    if let p = math.preservedElement { walkXML(p.xml) }
                case .revision(let rev):
                    used.revision = nextNumber(after: [used.revision - 1, rev.id])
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

        if let mainRoot { walkXML(mainRoot) }
        var scannedPartPaths = Set<String>()
        for relationship in package.relationships(for: mainPath) where WordPartRole(relationship)?.isStory == true {
            let path = OPCPackage.resolveTarget(relationship.target, relativeTo: mainPath)
            guard scannedPartPaths.insert(OPCPackage.canonicalKey(path)).inserted else { continue }
            if let root = try package.xmlPart(path, limits: limits)?.root { walkXML(root) }
        }
        for sec in document.sections {
            walkBlocks(sec.blocks)
            walkBlocks(sec.header)
            walkBlocks(sec.footer)
            walkBlocks(sec.firstPageHeader)
            walkBlocks(sec.firstPageFooter)
            walkBlocks(sec.evenPageHeader)
            walkBlocks(sec.evenPageFooter)
        }
        for note in document.footnotes { walkBlocks(note.blocks) }
        for note in document.endnotes { walkBlocks(note.blocks) }
        for comment in document.comments { walkBlocks(comment.blocks) }
        return used
    }

    mutating func sectionProperties(
        for section: WordSection,
        explicitBreakType: WordSectionBreakType?
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        var children = modeledSectionProperties(for: section, explicitBreakType: explicitBreakType)
        if let sourceSectPr = section.preservedSectPr {
            let original = sourceSectPr.elementChildren.filter {
                $0.localName != "headerReference" && $0.localName != "footerReference"
            }
            let baseline = section.source.value.map {
                modeledSectionProperties(for: $0.original, explicitBreakType: $0.original.breakType)
            } ?? original
            children = WordPropertyPreservation.mergedSectionProperties(original: original, current: children, baseline: baseline)
        }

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
        var element = SwiftOfficeCore.XMLElement("w:sectPr", elements: WordSchema.sortSectPrChildren(children))
        element.attributes = section.preservedSectPr?.attributes ?? []
        return element
    }

    /// Everything in `w:sectPr` the model represents, apart from header and footer references.
    private func modeledSectionProperties(
        for section: WordSection,
        explicitBreakType: WordSectionBreakType?
    ) -> [SwiftOfficeCore.XMLElement] {
        let sourceSectPr = section.preservedSectPr
        var children: [SwiftOfficeCore.XMLElement] = []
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

        var columns = [("w:space", WordXML.twips(section.columnSpacing))]
        if section.columnCount > 1 { columns.insert(("w:num", String(section.columnCount)), at: 0) }
        children.append(SwiftOfficeCore.XMLElement("w:cols", columns))

        if section.hasDifferentFirstPage {
            children.append(SwiftOfficeCore.XMLElement("w:titlePg"))
        }

        if let textDir = section.textDirection {
            children.append(SwiftOfficeCore.XMLElement("w:textDirection", [("w:val", textDir.ooxmlValue)]))
        }
        if section.isRightToLeft {
            children.append(SwiftOfficeCore.XMLElement("w:bidi"))
        }
        return children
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
        }

        // The number format and chapter settings are not modeled and stay without a start, too.
        var numbering = sourceSectPr?.firstChild(localName: "pgNumType") ?? SwiftOfficeCore.XMLElement("w:pgNumType")
        numbering.attributes.removeAll { $0.localName == "start" }
        if let start = section.pageNumberStart {
            numbering.attributes.insert(SwiftOfficeCore.XMLAttribute("w:start", String(WordXML.integer(Double(start)))), at: 0)
        }
        if !numbering.attributes.isEmpty { children.append(numbering) }
    }

    private func canReuse(_ path: String, for kind: String) -> Bool {
        guard orphanCandidates.contains(path), let role = WordPartRole(rawValue: kind) else { return false }
        return package.contentType(forPart: path) == role.contentType
    }

    private mutating func headerFooterPart(
        kind: String,
        slotKey: String,
        section: WordSection,
        blocks: [WordBlock],
        pageTextWidth: Double
    ) throws(OfficeError) -> String {
        let preserved = section.preservedHeaderFooters[slotKey]
        if let preserved,
           blocks.isAsRead(preserved.blocks),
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
        while package.hasPart("/word/\(kind)\(index).xml") && !canReuse("/word/\(kind)\(index).xml", for: kind) {
            index += 1
        }
        let path = "/word/\(kind)\(index).xml"
        if kind == "header" { headerIndex = index + 1 } else { footerIndex = index + 1 }

        orphanCandidates.remove(OPCPackage.canonicalKey(path))
        package.relationshipsByPart[path] = nil
        let bodyStory = story
        try beginStory(readFrom: preserved?.partPath)
        if let source = story?.partPath { story?.isRepeated = !writtenHeaderFooters.insert(source).inserted }
        defer { story = bodyStory }
        var children = try self.blocks(blocks, part: path, pageTextWidth: pageTextWidth)
        if children.last?.localName != "p" { children.append(SwiftOfficeCore.XMLElement("w:p")) }
        finishStory(&children)
        var root = SwiftOfficeCore.XMLElement(
            kind == "header" ? "w:hdr" : "w:ftr",
            children: children.map { .element($0) }
        )
        WordSchema.finalizeRootNamespaces(on: &root, preserving: story?.root)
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

    /// The part of the imported package that the main document relates to by `type`.
    private func importedPart(_ type: String) -> String? {
        sourcePackage?.relationships(for: mainPath).first { WordPartRole($0)?.rawValue == type }
            .map { OPCPackage.resolveTarget($0.target, relativeTo: mainPath) }
    }

    /// Returns the IDs of the separators written, or `nil` when the imported part stays as it is.
    private mutating func writeNotesPart(kind: String, notes: [WordNote]) throws(OfficeError) -> [Int]? {
        let plural = kind + "s"
        let imported = importedPart(plural)
        // An unedited part stays, even one that only holds separators: the settings refer to those.
        if imported != nil, package.relationships(for: mainPath).contains(where: { WordPartRole($0)?.rawValue == plural }) {
            return nil
        }
        guard !notes.isEmpty else { return [] }
        let path = imported ?? (kind == "footnote" ? WordPartRole.footnotes : .endnotes).unusedPath(in: package)
        try beginStory(readFrom: imported)
        let existingRoot = story?.root

        let preservedSeparators = (existingRoot?.children(localName: kind) ?? []).filter { el in
            guard let t = el.attribute(localName: "type") else { return false }
            return t == "separator" || t == "continuationSeparator" || t == "continuationNotice"
        }
        orphanCandidates.remove(OPCPackage.canonicalKey(path))
        package.relationshipsByPart[path] = nil

        var children: [SwiftOfficeCore.XMLElement] = preservedSeparators.map { emitSource($0, part: path) }
        if children.isEmpty {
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
        let separatorIDs = Self.assignNonCollidingSeparatorIDs(on: &children, userNoteIDs: Set(notes.map(\.id)))

        let refStyleID = styles.noteReferenceID(kind: kind)
        let refMarkerTag = "w:\(kind)Ref"
        let refMarkerLocal = "\(kind)Ref"

        for note in notes {
            var noteBlocks = try blocks(note.blocks, part: path, pageTextWidth: document.sections[0].pageSetup.textWidth)
            if !Self.endsWithParagraph(noteBlocks) { noteBlocks.append(SwiftOfficeCore.XMLElement("w:p")) }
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

        finishStory(&children)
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
        let imported = importedPart("comments")
        let isUnedited = package.relationships(for: mainPath).contains { WordPartRole($0) == .comments }
        guard !comments.isEmpty, !isUnedited else { return }
        let path = imported ?? WordPartRole.comments.unusedPath(in: package)
        try beginStory(readFrom: imported)
        let existingRoot = story?.root
        orphanCandidates.remove(OPCPackage.canonicalKey(path))
        package.relationshipsByPart[path] = nil

        var threads = WordCommentThreads(source: existingRoot, comments: comments, token: document.importToken)
        var children: [SwiftOfficeCore.XMLElement] = []
        for comment in comments {
            var attrs = [("w:id", String(comment.id)), ("w:author", comment.author)]
            if let initials = comment.initials { attrs.append(("w:initials", initials)) }
            if let timestamp = comment.timestamp { attrs.append(("w:date", timestamp.text)) }
            var cmBlocks = try blocks(comment.blocks, part: path, pageTextWidth: document.sections[0].pageSetup.textWidth)
            if !Self.endsWithParagraph(cmBlocks) { cmBlocks.append(SwiftOfficeCore.XMLElement("w:p")) }
            threads.identify(&cmBlocks, as: comment)
            children.append(SwiftOfficeCore.XMLElement("w:comment", attrs, elements: cmBlocks))
        }
        finishStory(&children)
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
        try threads.prune(&package, mainPath: mainPath, limits: limits)
    }

    private mutating func writeSettingsPartIfNeeded(
        footnoteSeparatorIDs: [Int]?,
        endnoteSeparatorIDs: [Int]?
    ) throws(OfficeError) {
        let rel = package.relationships(for: mainPath).first { WordPartRole($0) == .settings }
        let layout = document.resolvedStyles.layout
        let writesLayout = sourcePackage == nil && (layout.addsParagraphSpacing || layout.defaultTabStop != 36)
        let needsSettings = writesLayout || rel != nil || document.hasDifferentEvenPages
            || !document.footnotes.isEmpty || !document.endnotes.isEmpty
        guard needsSettings else { return }

        let path = rel.map { OPCPackage.resolveTarget($0.target, relativeTo: mainPath) } ?? WordPartRole.settings.unusedPath(in: package)
        var root = try WordSchema.editableRoot(of: path, in: package, limits: limits)
            ?? SwiftOfficeCore.XMLElement("w:settings", [("xmlns:w", WordNamespaces.w)])

        if document.hasDifferentEvenPages {
            WordSchema.insertSettingElement(SwiftOfficeCore.XMLElement("w:evenAndOddHeaders"), into: &root)
        } else {
            let scope = MarkupCompatibility.collectNamespaces(on: root)
            root.children.removeAll {
                guard case .element(let el) = $0 else { return false }
                return WordSchema.isWordElement(el, named: "evenAndOddHeaders", in: scope)
            }
        }

        if let footnoteSeparatorIDs {
            Self.syncNotePropertiesInSettings(into: &root, separatorIDs: footnoteSeparatorIDs, kind: "footnote")
        }
        if let endnoteSeparatorIDs {
            Self.syncNotePropertiesInSettings(into: &root, separatorIDs: endnoteSeparatorIDs, kind: "endnote")
        }

        if writesLayout {
            root.append(SwiftOfficeCore.XMLElement("w:defaultTabStop", [("w:val", WordXML.twips(layout.defaultTabStop))]))
            if layout.addsParagraphSpacing {
                let setting = SwiftOfficeCore.XMLElement("w:doNotUseHTMLParagraphAutoSpacing")
                root.append(SwiftOfficeCore.XMLElement("w:compat", elements: [setting]))
            }
        }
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
        separatorIDs: [Int],
        kind itemLocalName: String
    ) {
        let (prLocalName, itemTag) = (itemLocalName + "Pr", "w:" + itemLocalName)
        let scope = MarkupCompatibility.collectNamespaces(on: root)
        var properties = WordSchema.wordChild(prLocalName, of: root) ?? SwiftOfficeCore.XMLElement("w:" + prLocalName)
        let nested = MarkupCompatibility.collectNamespaces(on: properties, inheriting: scope)
        properties.children.removeAll {
            guard case .element(let sub) = $0 else { return false }
            return WordSchema.isWordElement(sub, named: itemLocalName, in: nested)
        }
        for id in separatorIDs {
            var ref = SwiftOfficeCore.XMLElement(itemTag, [("w:id", String(id))])
            if nested["w"] != WordNamespaces.w { ref[attribute: "xmlns:w"] = WordNamespaces.w }
            properties.append(ref)
        }
        if properties.elementChildren.isEmpty {
            root.children.removeAll {
                guard case .element(let el) = $0 else { return false }
                return WordSchema.isWordElement(el, named: prLocalName, in: scope)
            }
        } else {
            WordSchema.insertSettingElement(properties, into: &root)
        }
    }

    mutating func protectPartAndDependencies(_ rootPartPath: String) {
        var queue = [OPCPackage.normalizePartPath(rootPartPath)]
        var visited = Set<String>()
        while let current = queue.popLast() {
            guard visited.insert(current).inserted else { continue }
            orphanCandidates.remove(OPCPackage.canonicalKey(current))
            for rel in package.relationships(for: current) where !rel.isExternal {
                queue.append(OPCPackage.resolveTarget(rel.target, relativeTo: current))
            }
        }
    }
}

extension WordXML {
    static func twips(_ points: Double) -> String {
        String(integer(points * 20))
    }

    /// `value` rounded into the 32-bit range of OOXML measurements; files and callers may hold any `Double`.
    static func integer(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        return Int(min(max(value.rounded(), Double(Int32.min)), Double(Int32.max)))
    }
}
