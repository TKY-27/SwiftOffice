import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// Measurements in this model are typographic points (1/72 inch). Colors are strings of six hexadecimal RGB digits,
// with or without "#" ("1F4E79"). Other strings are an error in `validate()`, and saving throws.

/// Immutable reference wrapper for zero-allocation Copy-on-Write dirty tracking on imported packages.
final class WordSnapshotBox: Sendable {
    let snapshot: WordContentSnapshot

    init(_ snapshot: WordContentSnapshot) {
        self.snapshot = snapshot
    }
}

struct WordContentSnapshot: Sendable, Equatable {
    let variant: OfficePackageVariant
    let sections: [WordSection]
    let hasDifferentEvenPages: Bool
    let footnotes: [WordNote]
    let endnotes: [WordNote]
    let comments: [WordComment]
    let properties: DocumentProperties

    init(from document: WordDocument) {
        self.variant = document.variant
        self.sections = document.sections
        self.hasDifferentEvenPages = document.hasDifferentEvenPages
        self.footnotes = document.footnotes
        self.endnotes = document.endnotes
        self.comments = document.comments
        self.properties = document.properties
    }
}

struct WordPreservedPartSnapshot: Sendable, Hashable {
    var partPath: String
    var blocks: [WordBlock]
}

/// A Word document (.docx, .dotx, .docm, .dotm). Text, page setup, headers and footers live in `sections`;
/// notes, comments and document properties belong to the document.
public struct WordDocument: Sendable, Hashable, Codable, CustomStringConvertible {
    /// Output package variant written on save: document or template, with or without macros.
    public var variant: OfficePackageVariant
    package var importIssues: [ValidationIssue] = []
    /// Never empty: a document without text has one empty section.
    public var sections: [WordSection] {
        didSet { if sections.isEmpty { sections = [WordSection()] } }
    }
    /// Whether the even-page headers and footers of the sections are used.
    public var hasDifferentEvenPages: Bool
    /// Text refers to a note by its `id`, with `WordInline.footnoteReference(_:)`.
    public var footnotes: [WordNote]
    /// Text refers to a note by its `id`, with `WordInline.endnoteReference(_:)`.
    public var endnotes: [WordNote]
    /// Runs name the comments on them in `WordRun.commentIDs`.
    public var comments: [WordComment]
    public var properties: DocumentProperties

    /// Original package bytes when the document was imported. Export reuses its unrelated parts
    /// (styles, theme, settings, custom XML, VBA, ...) and returns it untouched when unedited.
    var sourcePackage: Data?
    /// Matches the token on XML carried by blocks that were read from `sourcePackage`.
    var importToken: WordImportToken?
    /// The import or decoding whose references may also mean notes and comments that the caller made since.
    var home: WordImportToken?
    /// Comments that the document has had; those that are gone from `comments` lose their marks in the text.
    var importedCommentIDs: Set<Int> = []
    var importedSnapshot: WordSnapshotBox?
    var expectedPostSubstitutionSnapshot: WordSnapshotBox?
    var substitutions: [WordSubstitution] = []
    var canSurgicallyPatchSource = true
    var resolvedStyles = WordResolvedStyleSheet()
    var numberingMap = WordNumberingMap()

    private enum CodingKeys: String, CodingKey {
        case variant
        case sections
        case hasDifferentEvenPages
        case footnotes
        case endnotes
        case comments
        case properties
    }

    /// A document with one section. Change its layout later through `sections[0]`.
    public init(
        blocks: [WordBlock] = [],
        pageSetup: WordPageSetup = .a4,
        header: [WordBlock]? = nil,
        footer: [WordBlock]? = nil,
        firstPageHeader: [WordBlock]? = nil,
        firstPageFooter: [WordBlock]? = nil,
        evenPageHeader: [WordBlock]? = nil,
        evenPageFooter: [WordBlock]? = nil,
        hasDifferentFirstPage: Bool = false,
        hasDifferentEvenPages: Bool = false,
        columnCount: Int = 1,
        columnSpacing: Double = 36,
        pageNumberStart: Int? = nil,
        footnotes: [WordNote] = [],
        endnotes: [WordNote] = [],
        comments: [WordComment] = [],
        properties: DocumentProperties = DocumentProperties(),
        variant: OfficePackageVariant = .docx,
        pageBorders: WordBorders? = nil,
        textDirection: WordTextDirection? = nil,
        isRightToLeft: Bool = false
    ) {
        let section = WordSection(
            blocks: blocks,
            pageSetup: pageSetup,
            header: header,
            footer: footer,
            firstPageHeader: firstPageHeader,
            firstPageFooter: firstPageFooter,
            evenPageHeader: evenPageHeader,
            evenPageFooter: evenPageFooter,
            hasDifferentFirstPage: hasDifferentFirstPage,
            columnCount: columnCount,
            columnSpacing: columnSpacing,
            pageNumberStart: pageNumberStart,
            pageBorders: pageBorders,
            textDirection: textDirection,
            isRightToLeft: isRightToLeft
        )
        self.init(
            sections: [section],
            hasDifferentEvenPages: hasDifferentEvenPages,
            footnotes: footnotes,
            endnotes: endnotes,
            comments: comments,
            properties: properties,
            variant: variant
        )
    }

    /// A document with several sections. Without any, it gets an empty one.
    public init(
        sections: [WordSection],
        hasDifferentEvenPages: Bool = false,
        footnotes: [WordNote] = [],
        endnotes: [WordNote] = [],
        comments: [WordComment] = [],
        properties: DocumentProperties = DocumentProperties(),
        variant: OfficePackageVariant = .docx
    ) {
        self.variant = variant.baseFormat == .word ? variant : .docx
        self.sections = sections.isEmpty ? [WordSection()] : sections
        self.hasDifferentEvenPages = hasDifferentEvenPages
        self.footnotes = footnotes
        self.endnotes = endnotes
        self.comments = comments
        self.properties = properties
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            sections: try container.decode([WordSection].self, forKey: .sections),
            hasDifferentEvenPages: try container.decodeIfPresent(Bool.self, forKey: .hasDifferentEvenPages) ?? false,
            footnotes: try container.decodeIfPresent([WordNote].self, forKey: .footnotes) ?? [],
            endnotes: try container.decodeIfPresent([WordNote].self, forKey: .endnotes) ?? [],
            comments: try container.decodeIfPresent([WordComment].self, forKey: .comments) ?? [],
            properties: try container.decodeIfPresent(DocumentProperties.self, forKey: .properties) ?? DocumentProperties(),
            variant: try container.decodeIfPresent(OfficePackageVariant.self, forKey: .variant) ?? .docx
        )
        adoptReferences()
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // JSON has no place for where a reference comes from.
        let document = resolvingReferences().document
        if variant != .docx { try container.encode(variant, forKey: .variant) }
        try container.encode(document.sections, forKey: .sections)
        if hasDifferentEvenPages { try container.encode(true, forKey: .hasDifferentEvenPages) }
        if !document.footnotes.isEmpty { try container.encode(document.footnotes, forKey: .footnotes) }
        if !document.endnotes.isEmpty { try container.encode(document.endnotes, forKey: .endnotes) }
        if !document.comments.isEmpty { try container.encode(document.comments, forKey: .comments) }
        if !properties.isEmpty { try container.encode(properties, forKey: .properties) }
    }

    /// Semantic value equality comparing modeled content and metadata while ignoring package caches.
    public static func == (lhs: WordDocument, rhs: WordDocument) -> Bool {
        lhs.variant == rhs.variant
            && lhs.sections == rhs.sections
            && lhs.hasDifferentEvenPages == rhs.hasDifferentEvenPages
            && lhs.footnotes == rhs.footnotes
            && lhs.endnotes == rhs.endnotes
            && lhs.comments == rhs.comments
            && lhs.properties == rhs.properties
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(variant)
        hasher.combine(sections)
        hasher.combine(hasDifferentEvenPages)
        hasher.combine(footnotes)
        hasher.combine(endnotes)
        hasher.combine(comments)
        hasher.combine(properties)
    }

    public var description: String {
        var parts = ["\(variant.rawValue)"]
        if let title = properties.title, !title.isEmpty {
            parts.append("title: \"\(title)\"")
        }
        parts.append("sections: \(sections.count)")
        parts.append("paragraphs: \(paragraphs.count)")
        parts.append("tables: \(tables.count)")
        return "WordDocument(\(parts.joined(separator: ", ")))"
    }

    /// The body of all sections in reading order. Edit it with `append(_:)`, `updateParagraphs(_:)` or `sections`.
    public var blocks: [WordBlock] {
        sections.count == 1 ? sections[0].blocks : sections.flatMap(\.blocks)
    }

    /// Adds `block` to the end of the last section.
    public mutating func append(_ block: WordBlock) {
        sections[sections.count - 1].blocks.append(block)
    }

    /// Adds `blocks` to the end of the last section.
    public mutating func append(contentsOf blocks: some Sequence<WordBlock>) {
        sections[sections.count - 1].blocks.append(contentsOf: blocks)
    }

    /// Calls `body` for every paragraph of the sections, including those in tables, text boxes and tracked changes.
    /// A paragraph comes before the ones in its text boxes. Notes and comments are not part of the sections.
    public mutating func updateParagraphs(
        includesHeadersAndFooters: Bool = false,
        _ body: (inout WordParagraph) throws -> Void
    ) rethrows {
        for index in sections.indices {
            try sections[index].blocks.updateEachParagraph(body)
            guard includesHeadersAndFooters else { continue }
            for path in WordSection.headersAndFooters { try sections[index][keyPath: path]?.updateEachParagraph(body) }
        }
    }

    /// All top-level body paragraphs across every section in reading order.
    public var paragraphs: [WordParagraph] {
        blocks.compactMap { block in
            if case .paragraph(let para) = block { return para }
            return nil
        }
    }

    /// All top-level body tables across every section in reading order.
    public var tables: [WordTable] {
        blocks.compactMap { block in
            if case .table(let tbl) = block { return tbl }
            return nil
        }
    }

    /// All unique embedded image assets across body sections, tables, shapes, headers, footers, notes, and comments.
    public var mediaAssets: [ImageAsset] {
        var assets: [ImageAsset] = []
        var seen = Set<ImageAsset>()
        func collect(from blocks: [WordBlock]?) {
            guard let blocks else { return }
            for block in blocks {
                switch block {
                case .pageBreak, .preserved:
                    break
                case .paragraph(let para):
                    collectInlines(para.content)
                case .table(let tbl):
                    for row in tbl.rows {
                        for cell in row.cells { collect(from: cell.blocks) }
                    }
                }
            }
        }
        func collectInlines(_ inlines: [WordInline]) {
            for inline in inlines {
                switch inline {
                case .image(let img):
                    if seen.insert(img.image).inserted { assets.append(img.image) }
                case .revision(let rev):
                    collectInlines(rev.content)
                case .shape(let shape):
                    if let fill = shape.fillImage, seen.insert(fill).inserted { assets.append(fill) }
                    collect(from: shape.textBlocks)
                default:
                    break
                }
            }
        }
        for sec in sections {
            collect(from: sec.blocks)
            collect(from: sec.header)
            collect(from: sec.footer)
            collect(from: sec.firstPageHeader)
            collect(from: sec.firstPageFooter)
            collect(from: sec.evenPageHeader)
            collect(from: sec.evenPageFooter)
        }
        for note in footnotes { collect(from: note.blocks) }
        for note in endnotes { collect(from: note.blocks) }
        for comment in comments { collect(from: comment.blocks) }
        return assets
    }

    /// Summary of all tracked revisions present in the document sections, headers, footers, notes, and comments.
    public var revisions: [WordRevisionSummary] {
        var list: [WordRevisionSummary] = []
        for (secIdx, section) in sections.enumerated() {
            WordRevisionCollector.collect(in: section.blocks, sectionIndex: secIdx, into: &list)
            for hf in [section.header, section.footer, section.firstPageHeader,
                       section.firstPageFooter, section.evenPageHeader, section.evenPageFooter].compactMap({ $0 }) {
                WordRevisionCollector.collect(in: hf, sectionIndex: secIdx, into: &list)
            }
        }
        for note in footnotes { WordRevisionCollector.collect(in: note.blocks, sectionIndex: 0, into: &list) }
        for note in endnotes { WordRevisionCollector.collect(in: note.blocks, sectionIndex: 0, into: &list) }
        for comment in comments { WordRevisionCollector.collect(in: comment.blocks, sectionIndex: 0, into: &list) }
        return list
    }

    /// Summary of all structured document tags (content controls) in the document.
    public var contentControls: [WordContentControlSummary] {
        var list: [WordContentControlSummary] = []
        for section in sections {
            WordContentControlCollector.collect(in: section.blocks, into: &list)
            for hf in [section.header, section.footer, section.firstPageHeader,
                       section.firstPageFooter, section.evenPageHeader, section.evenPageFooter].compactMap({ $0 }) {
                WordContentControlCollector.collect(in: hf, into: &list)
            }
        }
        for note in footnotes { WordContentControlCollector.collect(in: note.blocks, into: &list) }
        for note in endnotes { WordContentControlCollector.collect(in: note.blocks, into: &list) }
        for comment in comments { WordContentControlCollector.collect(in: comment.blocks, into: &list) }
        return list
    }

    /// Makes all tracked changes final, those of formatting, table rows and cells included.
    public mutating func acceptAllRevisions() {
        applyRevisionResolution(accept: true)
    }

    /// A copy after `acceptAllRevisions()`.
    public func acceptingAllRevisions() -> WordDocument {
        var copy = self
        copy.acceptAllRevisions()
        return copy
    }

    /// Undoes all tracked changes, those of formatting, table rows and cells included.
    public mutating func rejectAllRevisions() {
        applyRevisionResolution(accept: false)
    }

    /// A copy after `rejectAllRevisions()`.
    public func rejectingAllRevisions() -> WordDocument {
        var copy = self
        copy.rejectAllRevisions()
        return copy
    }

    private mutating func applyRevisionResolution(accept: Bool) {
        // A copy shows the tracked changes of its original, but a saved file has them once.
        self = claimingEachSourceOnce()
        importedCommentIDs.formUnion(comments.map(\.id))
        var updated = sections
        // Tracked formatting is not modeled, so only the XML shows that resolving it changed anything.
        let stories = updated.flatMap(\.stories) + (footnotes + endnotes).map(\.blocks) + comments.map(\.blocks)
        if updated.contains(where: \.hasRevisionMarkup)
            || stories.contains(where: { $0.contains(where: \.hasRevisionMarkup) }) { importedSnapshot = nil }
        for idx in updated.indices {
            updated[idx].resolveRevisions(accept: accept)
        }
        sections = updated
        for idx in footnotes.indices {
            footnotes[idx].blocks = WordBlock.resolvingRevisions(in: footnotes[idx].blocks, accept: accept)
        }
        for idx in endnotes.indices {
            endnotes[idx].blocks = WordBlock.resolvingRevisions(in: endnotes[idx].blocks, accept: accept)
        }
        for idx in comments.indices {
            comments[idx].blocks = WordBlock.resolvingRevisions(in: comments[idx].blocks, accept: accept)
        }
        substitutions.removeAll()
        expectedPostSubstitutionSnapshot = nil
        canSurgicallyPatchSource = false
    }
}

// MARK: - Sections and Notes

/// Where a section begins. `evenPage` and `oddPage` leave a page empty if they have to.
public enum WordSectionBreakType: String, Sendable, Hashable, Codable, CaseIterable {
    case nextPage
    case continuous
    case evenPage
    case oddPage
    case nextColumn
}

/// The direction of lines and pages. `topToBottomRightToLeft` is vertical Japanese text.
public enum WordTextDirection: String, Sendable, Hashable, Codable, CaseIterable {
    case leftToRightTopToBottom = "lrTb"
    case topToBottomRightToLeft = "tbRl"
    case bottomToTopLeftToRight = "btLr"
    case leftToRightBottomToTop = "lrBt"
    case leftToRightTopToBottomRotated = "lrTbV"
    case topToBottomRightToLeftRotated = "tbRlV"
    case topToBottomLeftToRightRotated = "tbLrV"

    /// Schema-valid `wml.xsd` `ST_TextDirection` value (`lrBt` is normalized to `btLr`).
    package var ooxmlValue: String {
        switch self {
        case .leftToRightBottomToTop:
            return "btLr"
        default:
            return rawValue
        }
    }
}

/// A part of a document with its own page layout, headers and footers. Lengths are points, 72 to an inch.
public struct WordSection: Sendable, Hashable, Codable {
    public var blocks: [WordBlock]
    public var pageSetup: WordPageSetup
    /// On all pages without a header of their own. `nil` shows the header of the section before; an empty array shows none.
    public var header: [WordBlock]?
    /// On all pages without a footer of their own. `nil` shows the footer of the section before; an empty array shows none.
    public var footer: [WordBlock]?
    /// Used if `hasDifferentFirstPage` is set.
    public var firstPageHeader: [WordBlock]?
    /// Used if `hasDifferentFirstPage` is set.
    public var firstPageFooter: [WordBlock]?
    /// Used if `WordDocument.hasDifferentEvenPages` is set.
    public var evenPageHeader: [WordBlock]?
    /// Used if `WordDocument.hasDifferentEvenPages` is set.
    public var evenPageFooter: [WordBlock]?
    public var breakType: WordSectionBreakType
    public var hasDifferentFirstPage: Bool
    /// At least 1. The initializer raises smaller values.
    public var columnCount: Int
    /// Space between columns.
    public var columnSpacing: Double
    /// The number of the first page. `nil` continues from the section before.
    public var pageNumberStart: Int?
    public var pageBorders: WordBorders?
    public var textDirection: WordTextDirection?
    /// Whether columns run from right to left.
    public var isRightToLeft: Bool

    var preservedSectPr: SwiftOfficeCore.XMLElement?
    var preservedHeaderFooters: [String: WordPreservedPartSnapshot] = [:]
    var source = WordOpaque<WordSectionSource>()

    private enum CodingKeys: String, CodingKey {
        case blocks
        case pageSetup
        case header
        case footer
        case firstPageHeader
        case firstPageFooter
        case evenPageHeader
        case evenPageFooter
        case breakType
        case hasDifferentFirstPage
        case columnCount
        case columnSpacing
        case pageNumberStart
        case pageBorders
        case textDirection
        case isRightToLeft
    }

    public init(
        blocks: [WordBlock] = [],
        pageSetup: WordPageSetup = .a4,
        header: [WordBlock]? = nil,
        footer: [WordBlock]? = nil,
        firstPageHeader: [WordBlock]? = nil,
        firstPageFooter: [WordBlock]? = nil,
        evenPageHeader: [WordBlock]? = nil,
        evenPageFooter: [WordBlock]? = nil,
        breakType: WordSectionBreakType = .nextPage,
        hasDifferentFirstPage: Bool = false,
        columnCount: Int = 1,
        columnSpacing: Double = 36,
        pageNumberStart: Int? = nil,
        pageBorders: WordBorders? = nil,
        textDirection: WordTextDirection? = nil,
        isRightToLeft: Bool = false
    ) {
        self.blocks = blocks
        self.pageSetup = pageSetup
        self.header = header
        self.footer = footer
        self.firstPageHeader = firstPageHeader
        self.firstPageFooter = firstPageFooter
        self.evenPageHeader = evenPageHeader
        self.evenPageFooter = evenPageFooter
        self.breakType = breakType
        self.hasDifferentFirstPage = hasDifferentFirstPage
        self.columnCount = max(1, columnCount)
        self.columnSpacing = max(0, columnSpacing)
        self.pageNumberStart = pageNumberStart
        self.pageBorders = pageBorders
        self.textDirection = textDirection
        self.isRightToLeft = isRightToLeft
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.blocks = try container.decode([WordBlock].self, forKey: .blocks)
        self.pageSetup = try container.decode(WordPageSetup.self, forKey: .pageSetup)
        self.header = try container.decodeIfPresent([WordBlock].self, forKey: .header)
        self.footer = try container.decodeIfPresent([WordBlock].self, forKey: .footer)
        self.firstPageHeader = try container.decodeIfPresent([WordBlock].self, forKey: .firstPageHeader)
        self.firstPageFooter = try container.decodeIfPresent([WordBlock].self, forKey: .firstPageFooter)
        self.evenPageHeader = try container.decodeIfPresent([WordBlock].self, forKey: .evenPageHeader)
        self.evenPageFooter = try container.decodeIfPresent([WordBlock].self, forKey: .evenPageFooter)
        self.breakType = try container.decodeIfPresent(WordSectionBreakType.self, forKey: .breakType) ?? .nextPage
        self.hasDifferentFirstPage = try container.decodeIfPresent(Bool.self, forKey: .hasDifferentFirstPage) ?? false
        self.columnCount = max(1, try container.decodeIfPresent(Int.self, forKey: .columnCount) ?? 1)
        self.columnSpacing = max(0, try container.decodeIfPresent(Double.self, forKey: .columnSpacing) ?? 36)
        self.pageNumberStart = try container.decodeIfPresent(Int.self, forKey: .pageNumberStart)
        self.pageBorders = try container.decodeIfPresent(WordBorders.self, forKey: .pageBorders)
        self.textDirection = try container.decodeIfPresent(WordTextDirection.self, forKey: .textDirection)
        self.isRightToLeft = try container.decodeIfPresent(Bool.self, forKey: .isRightToLeft) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(blocks, forKey: .blocks)
        try container.encode(pageSetup, forKey: .pageSetup)
        try container.encodeIfPresent(header, forKey: .header)
        try container.encodeIfPresent(footer, forKey: .footer)
        try container.encodeIfPresent(firstPageHeader, forKey: .firstPageHeader)
        try container.encodeIfPresent(firstPageFooter, forKey: .firstPageFooter)
        try container.encodeIfPresent(evenPageHeader, forKey: .evenPageHeader)
        try container.encodeIfPresent(evenPageFooter, forKey: .evenPageFooter)
        if breakType != .nextPage { try container.encode(breakType, forKey: .breakType) }
        if hasDifferentFirstPage { try container.encode(true, forKey: .hasDifferentFirstPage) }
        if columnCount != 1 { try container.encode(columnCount, forKey: .columnCount) }
        if columnSpacing != 36 { try container.encode(columnSpacing, forKey: .columnSpacing) }
        try container.encodeIfPresent(pageNumberStart, forKey: .pageNumberStart)
        try container.encodeIfPresent(pageBorders, forKey: .pageBorders)
        try container.encodeIfPresent(textDirection, forKey: .textDirection)
        if isRightToLeft { try container.encode(true, forKey: .isRightToLeft) }
    }

    public static func == (lhs: WordSection, rhs: WordSection) -> Bool {
        lhs.blocks == rhs.blocks
            && lhs.pageSetup == rhs.pageSetup
            && lhs.header == rhs.header
            && lhs.footer == rhs.footer
            && lhs.firstPageHeader == rhs.firstPageHeader
            && lhs.firstPageFooter == rhs.firstPageFooter
            && lhs.evenPageHeader == rhs.evenPageHeader
            && lhs.evenPageFooter == rhs.evenPageFooter
            && lhs.breakType == rhs.breakType
            && lhs.hasDifferentFirstPage == rhs.hasDifferentFirstPage
            && lhs.columnCount == rhs.columnCount
            && lhs.columnSpacing == rhs.columnSpacing
            && lhs.pageNumberStart == rhs.pageNumberStart
            && lhs.pageBorders == rhs.pageBorders
            && lhs.textDirection == rhs.textDirection
            && lhs.isRightToLeft == rhs.isRightToLeft
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(blocks)
        hasher.combine(pageSetup)
        hasher.combine(header)
        hasher.combine(footer)
        hasher.combine(firstPageHeader)
        hasher.combine(firstPageFooter)
        hasher.combine(evenPageHeader)
        hasher.combine(evenPageFooter)
        hasher.combine(breakType)
        hasher.combine(hasDifferentFirstPage)
        hasher.combine(columnCount)
        hasher.combine(columnSpacing)
        hasher.combine(pageNumberStart)
        hasher.combine(pageBorders)
        hasher.combine(textDirection)
        hasher.combine(isRightToLeft)
    }

    /// The paragraphs of the body, without those in tables and text boxes.
    public var paragraphs: [WordParagraph] {
        blocks.compactMap { block in
            if case .paragraph(let para) = block { return para }
            return nil
        }
    }

    /// The tables of the body, without those in other tables and text boxes.
    public var tables: [WordTable] {
        blocks.compactMap { block in
            if case .table(let tbl) = block { return tbl }
            return nil
        }
    }

    static var headerFooterSlots: [(String, WritableKeyPath<WordSection, [WordBlock]?>)] {
        [
            ("header:default", \.header), ("footer:default", \.footer),
            ("header:first", \.firstPageHeader), ("footer:first", \.firstPageFooter),
            ("header:even", \.evenPageHeader), ("footer:even", \.evenPageFooter)
        ]
    }

    static var headersAndFooters: [WritableKeyPath<WordSection, [WordBlock]?>] {
        headerFooterSlots.map { $0.1 }
    }

    /// Body, headers and footers.
    var stories: [[WordBlock]] {
        [blocks] + Self.headersAndFooters.compactMap { self[keyPath: $0] }
    }
}

/// A footnote or an endnote.
public struct WordNote: Sendable, Hashable, Codable, Identifiable {
    /// Unique among the footnotes or the endnotes of a document. Readers number notes by their order in the text.
    public var id: Int
    public var blocks: [WordBlock]
    var origin = WordOpaque<WordNumberedOrigin>()

    private enum CodingKeys: String, CodingKey {
        case id, blocks
    }

    public init(id: Int, blocks: [WordBlock]) {
        self.id = id
        self.blocks = blocks
    }

    public init(id: Int, text: String) {
        self.init(id: id, blocks: [.paragraph(text)])
    }

    public var plainText: String {
        WordPlainText.blocks(blocks)
    }
}

/// A comment in the margin.
public struct WordComment: Sendable, Hashable, Codable, Identifiable {
    /// Unique among the comments of a document.
    public var id: Int
    public var author: String
    public var initials: String?
    /// Saved in UTC, with milliseconds. A date that was read keeps its time zone until you change it. `nil` if there is
    /// none, or one that cannot be read; setting `nil` removes both.
    public var date: Date? {
        get { timestamp?.date }
        set { if newValue == nil || newValue != date { timestamp = newValue.map(WordTimestamp.init) } }
    }
    public var blocks: [WordBlock]
    var timestamp: WordTimestamp?
    /// The comment of the imported file that this one still is, whatever the caller changed since.
    var origin = WordOpaque<WordNumberedOrigin>()
    /// Set while saving, on a copy that a further reference needs.
    var copied = WordOpaque<WordCopiedComment>()

    private enum CodingKeys: String, CodingKey {
        case id, author, initials, blocks
        case timestamp = "date"
    }

    public init(id: Int, author: String, initials: String? = nil, date: Date? = nil, blocks: [WordBlock]) {
        self.id = id
        self.author = author
        self.initials = initials
        self.timestamp = date.map(WordTimestamp.init)
        self.blocks = blocks
    }

    public init(id: Int, author: String, initials: String? = nil, date: Date? = nil, text: String) {
        self.init(id: id, author: author, initials: initials, date: date, blocks: [.paragraph(text)])
    }

    public var plainText: String {
        WordPlainText.blocks(blocks)
    }

    /// Also false for text that only differs in how its characters are encoded.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.id == rhs.id, lhs.author.isExactly(rhs.author), lhs.initials.isExactly(rhs.initials) else { return false }
        return lhs.blocks == rhs.blocks && lhs.timestamp == rhs.timestamp && lhs.origin == rhs.origin
    }
}

/// The date of a comment or tracked change. Files and JSON hold it as text, which stays as it was read, so that its
/// time zone and digits survive.
struct WordTimestamp: Sendable, Hashable, Codable {
    let text: String
    /// `nil` for a date that a file may hold but `Date` does not reach here, such as one in the year 12000.
    let date: Date?

    /// `nil` unless `text` is a date that a file may hold.
    init?(_ text: String?) {
        guard let text = WordXML.normalizedXSDateTime(text) else { return nil }
        self.text = text
        date = OPCPackage.parseW3CDTF(text)
    }

    /// Saved with milliseconds if there are any.
    init(_ date: Date) {
        let interval = date.timeIntervalSince1970
        let milliseconds = interval.isFinite ? (interval * 1_000).rounded() : 0
        let seconds = (milliseconds / 1_000).rounded(.down)
        let rest = String(Int(milliseconds - seconds * 1_000))
        let text = OPCPackage.formatW3CDTF(Date(timeIntervalSince1970: seconds))
        self.text = rest == "0" ? text : "\(text.dropLast()).\(String(repeating: "0", count: 3 - rest.count))\(rest)Z"
        self.date = date
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let date = Self(try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected an ISO 8601 date and time")
        }
        self = date
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }

    /// What a save tells apart.
    private var milliseconds: Double? { date.map { ($0.timeIntervalSince1970 * 1_000).rounded() } }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.milliseconds == rhs.milliseconds && (lhs.date != nil || lhs.text.isExactly(rhs.text))
    }

    func hash(into hasher: inout Hasher) { hasher.combine(milliseconds) }
}

// MARK: - Preserved OOXML Subtrees and Math

/// Unmodeled WordprocessingML / DrawingML / VML / SmartArt XML subtree preserved across structural edits.
public struct WordPreservedElement: Sendable, Hashable, Codable {
    public var elementName: String
    public var plainText: String
    package var xml: SwiftOfficeCore.XMLElement
    package var relationships: [PreservedRelationship]
    var origin = WordOpaque<WordOrigin>()
    var drawing = WordOpaque<WordKeptDrawing>()
    var namespaces = WordOpaque<[String: String]>()

    private enum CodingKeys: String, CodingKey {
        case elementName, plainText, xml, relationships
    }

    package init(
        elementName: String? = nil,
        plainText: String = "",
        xml: SwiftOfficeCore.XMLElement,
        relationships: [PreservedRelationship] = []
    ) {
        self.elementName = elementName ?? xml.localName
        self.plainText = plainText
        self.xml = xml
        self.relationships = relationships
    }

    /// The picture font of a `w:sym`, such as Wingdings.
    var pictureFont: String? {
        xml.firstDescendant(localName: "sym")?.attribute(localName: "font").flatMap { SymbolFont.isPictureFont($0) ? $0 : nil }
    }
}

/// An Office Math (`m:oMath` / `m:oMathPara`) mathematical expression.
public struct WordMath: Sendable, Hashable, Codable, ExpressibleByStringLiteral {
    public var text: String {
        get { OMMLSerializer.plainText(nodes) }
        set {
            guard !newValue.isExactly(text) else { return }
            nodes = newValue.isEmpty ? [] : [.run(newValue)]
        }
    }
    public var isDisplay: Bool {
        didSet { if isDisplay != oldValue { preservedElement = nil } }
    }
    public var nodes: [OMMLNode] {
        didSet { if nodes != oldValue { preservedElement = nil } }
    }
    var preservedElement: WordPreservedElement?

    var reusableElement: WordPreservedElement? {
        guard let preservedElement, isDisplay == (preservedElement.xml.localName == "oMathPara"),
              OMMLSerializer.parse(preservedElement.xml) == nodes, preservedElement.plainText.isExactly(text) else { return nil }
        return preservedElement
    }

    private enum CodingKeys: String, CodingKey {
        case text
        case isDisplay
        case nodes
    }

    public init(_ text: String, isDisplay: Bool = false) {
        self.init(nodes: text.isEmpty ? [] : [.run(text)], isDisplay: isDisplay)
    }

    /// Parses a LaTeX math expression into a structured 19-construct OMML tree.
    public init(latex: String, isDisplay: Bool = false) {
        let parsed = OMMLLaTeXParser.parse(latex)
        self.init(nodes: parsed.isEmpty && !latex.isEmpty ? [.run(latex)] : parsed, isDisplay: isDisplay)
    }

    /// Creates a math expression directly from an OMML node tree.
    public init(nodes: [OMMLNode], isDisplay: Bool = false) {
        self.nodes = nodes
        self.isDisplay = isDisplay
    }

    init(_ text: String, isDisplay: Bool, nodes: [OMMLNode], preservedElement: WordPreservedElement?) {
        self.init(nodes: nodes.isEmpty && !text.isEmpty ? [.run(text)] : nodes, isDisplay: isDisplay)
        self.preservedElement = preservedElement
    }

    public init(stringLiteral value: String) {
        self.init(value)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedText = try container.decode(String.self, forKey: .text)
        let display = try container.decodeIfPresent(Bool.self, forKey: .isDisplay) ?? false
        let nodes = try container.decodeIfPresent([OMMLNode].self, forKey: .nodes) ?? []
        self.init(decodedText, isDisplay: display, nodes: nodes, preservedElement: nil)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(text, forKey: .text)
        if isDisplay { try container.encode(true, forKey: .isDisplay) }
        let defaultNodes: [OMMLNode] = text.isEmpty ? [] : [.run(text)]
        if nodes != defaultNodes {
            try container.encode(nodes, forKey: .nodes)
        }
    }

    public static func == (lhs: WordMath, rhs: WordMath) -> Bool {
        lhs.text.isExactly(rhs.text) && lhs.isDisplay == rhs.isDisplay && lhs.nodes == rhs.nodes
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(text)
        hasher.combine(isDisplay)
        hasher.combine(nodes)
    }
}
