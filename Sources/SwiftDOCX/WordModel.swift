import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// Measurements in this model are typographic points (1/72 inch). Colors are 6-digit RGB hex
// strings without "#" (for example "1F4E79").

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
    let evenAndOddHeaders: Bool
    let footnotes: [WordNote]
    let endnotes: [WordNote]
    let comments: [WordComment]
    let properties: DocumentProperties

    init(from document: WordDocument) {
        self.variant = document.variant
        self.sections = document.sections
        self.evenAndOddHeaders = document.evenAndOddHeaders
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

struct WordPreservedChartSnapshot: Sendable, Hashable {
    var chartPath: String
    var chart: SlideChart
}

/// A Word (.docx, .dotx, .docm, .dotm) document supporting multi-section page setups,
/// headers/footers, notes, comments, tracked revisions, fields, Ruby annotations,
/// Office Math, DrawingML shapes/charts, preserved OOXML subtrees, and properties.
public struct WordDocument: Sendable, Hashable, Codable, CustomStringConvertible {
    public var variant: OfficePackageVariant
    public var blocks: [WordBlock]
    public var pageSetup: WordPageSetup
    public var header: [WordBlock]?
    public var footer: [WordBlock]?
    public var firstPageHeader: [WordBlock]?
    public var firstPageFooter: [WordBlock]?
    public var evenPageHeader: [WordBlock]?
    public var evenPageFooter: [WordBlock]?
    public var differentFirstPage: Bool
    public var evenAndOddHeaders: Bool
    public var columnCount: Int
    public var columnSpacing: Double
    public var pageNumberStart: Int?
    public var pageBorders: WordBorders?
    public var textDirection: WordTextDirection?
    public var isRightToLeft: Bool
    public var additionalSections: [WordSection]
    public var footnotes: [WordNote]
    public var endnotes: [WordNote]
    public var comments: [WordComment]
    public var properties: DocumentProperties

    /// Original package bytes when the document was imported. Export reuses its unrelated parts
    /// (styles, theme, settings, custom XML, VBA, ...) and returns it untouched when unedited.
    var sourcePackage: Data?
    var section0PreservedSectPr: SwiftOfficeCore.XMLElement?
    var section0PreservedHeaderFooters: [String: WordPreservedPartSnapshot] = [:]
    var importedSnapshot: WordSnapshotBox?
    var expectedPostSubstitutionSnapshot: WordSnapshotBox?
    var substitutions: [WordSubstitution] = []
    var resolvedStyles = WordResolvedStyleSheet()
    var numberingMap = WordNumberingMap()

    private enum CodingKeys: String, CodingKey {
        case variant
        case blocks
        case pageSetup
        case header
        case footer
        case firstPageHeader
        case firstPageFooter
        case evenPageHeader
        case evenPageFooter
        case differentFirstPage
        case evenAndOddHeaders
        case columnCount
        case columnSpacing
        case pageNumberStart
        case pageBorders
        case textDirection
        case isRightToLeft
        case additionalSections
        case footnotes
        case endnotes
        case comments
        case properties
    }

    public init(
        blocks: [WordBlock] = [],
        pageSetup: WordPageSetup = .letter,
        header: [WordBlock]? = nil,
        footer: [WordBlock]? = nil,
        firstPageHeader: [WordBlock]? = nil,
        firstPageFooter: [WordBlock]? = nil,
        evenPageHeader: [WordBlock]? = nil,
        evenPageFooter: [WordBlock]? = nil,
        differentFirstPage: Bool = false,
        evenAndOddHeaders: Bool = false,
        columnCount: Int = 1,
        columnSpacing: Double = 36,
        pageNumberStart: Int? = nil,
        additionalSections: [WordSection] = [],
        footnotes: [WordNote] = [],
        endnotes: [WordNote] = [],
        comments: [WordComment] = [],
        properties: DocumentProperties = DocumentProperties(),
        variant: OfficePackageVariant = .docx,
        pageBorders: WordBorders? = nil,
        textDirection: WordTextDirection? = nil,
        isRightToLeft: Bool = false
    ) {
        self.variant = variant.baseFormat == .docx ? variant : .docx
        self.blocks = blocks
        self.pageSetup = pageSetup
        self.header = header
        self.footer = footer
        self.firstPageHeader = firstPageHeader
        self.firstPageFooter = firstPageFooter
        self.evenPageHeader = evenPageHeader
        self.evenPageFooter = evenPageFooter
        self.differentFirstPage = differentFirstPage
        self.evenAndOddHeaders = evenAndOddHeaders
        self.columnCount = max(1, columnCount)
        self.columnSpacing = max(0, columnSpacing)
        self.pageNumberStart = pageNumberStart
        self.pageBorders = pageBorders
        self.textDirection = textDirection
        self.isRightToLeft = isRightToLeft
        self.additionalSections = additionalSections
        self.footnotes = footnotes
        self.endnotes = endnotes
        self.comments = comments
        self.properties = properties
    }

    public init(
        sections: [WordSection],
        evenAndOddHeaders: Bool = false,
        footnotes: [WordNote] = [],
        endnotes: [WordNote] = [],
        comments: [WordComment] = [],
        properties: DocumentProperties = DocumentProperties(),
        variant: OfficePackageVariant = .docx
    ) {
        let first = sections.first ?? WordSection()
        self.init(
            blocks: first.blocks,
            pageSetup: first.pageSetup,
            header: first.header,
            footer: first.footer,
            firstPageHeader: first.firstPageHeader,
            firstPageFooter: first.firstPageFooter,
            evenPageHeader: first.evenPageHeader,
            evenPageFooter: first.evenPageFooter,
            differentFirstPage: first.differentFirstPage,
            evenAndOddHeaders: evenAndOddHeaders,
            columnCount: first.columnCount,
            columnSpacing: first.columnSpacing,
            pageNumberStart: first.pageNumberStart,
            additionalSections: Array(sections.dropFirst()),
            footnotes: footnotes,
            endnotes: endnotes,
            comments: comments,
            properties: properties,
            variant: variant,
            pageBorders: first.pageBorders,
            textDirection: first.textDirection,
            isRightToLeft: first.isRightToLeft
        )
        self.section0PreservedSectPr = first.preservedSectPr
        self.section0PreservedHeaderFooters = first.preservedHeaderFooters
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawVariant = try container.decodeIfPresent(OfficePackageVariant.self, forKey: .variant) ?? .docx
        self.variant = rawVariant.baseFormat == .docx ? rawVariant : .docx
        self.blocks = try container.decode([WordBlock].self, forKey: .blocks)
        self.pageSetup = try container.decode(WordPageSetup.self, forKey: .pageSetup)
        self.header = try container.decodeIfPresent([WordBlock].self, forKey: .header)
        self.footer = try container.decodeIfPresent([WordBlock].self, forKey: .footer)
        self.firstPageHeader = try container.decodeIfPresent([WordBlock].self, forKey: .firstPageHeader)
        self.firstPageFooter = try container.decodeIfPresent([WordBlock].self, forKey: .firstPageFooter)
        self.evenPageHeader = try container.decodeIfPresent([WordBlock].self, forKey: .evenPageHeader)
        self.evenPageFooter = try container.decodeIfPresent([WordBlock].self, forKey: .evenPageFooter)
        self.differentFirstPage = try container.decodeIfPresent(Bool.self, forKey: .differentFirstPage) ?? false
        self.evenAndOddHeaders = try container.decodeIfPresent(Bool.self, forKey: .evenAndOddHeaders) ?? false
        self.columnCount = max(1, try container.decodeIfPresent(Int.self, forKey: .columnCount) ?? 1)
        self.columnSpacing = max(0, try container.decodeIfPresent(Double.self, forKey: .columnSpacing) ?? 36)
        self.pageNumberStart = try container.decodeIfPresent(Int.self, forKey: .pageNumberStart)
        self.pageBorders = try container.decodeIfPresent(WordBorders.self, forKey: .pageBorders)
        self.textDirection = try container.decodeIfPresent(WordTextDirection.self, forKey: .textDirection)
        self.isRightToLeft = try container.decodeIfPresent(Bool.self, forKey: .isRightToLeft) ?? false
        self.additionalSections = try container.decodeIfPresent([WordSection].self, forKey: .additionalSections) ?? []
        self.footnotes = try container.decodeIfPresent([WordNote].self, forKey: .footnotes) ?? []
        self.endnotes = try container.decodeIfPresent([WordNote].self, forKey: .endnotes) ?? []
        self.comments = try container.decodeIfPresent([WordComment].self, forKey: .comments) ?? []
        self.properties = try container.decodeIfPresent(DocumentProperties.self, forKey: .properties) ?? DocumentProperties()
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if variant != .docx { try container.encode(variant, forKey: .variant) }
        try container.encode(blocks, forKey: .blocks)
        try container.encode(pageSetup, forKey: .pageSetup)
        try container.encodeIfPresent(header, forKey: .header)
        try container.encodeIfPresent(footer, forKey: .footer)
        try container.encodeIfPresent(firstPageHeader, forKey: .firstPageHeader)
        try container.encodeIfPresent(firstPageFooter, forKey: .firstPageFooter)
        try container.encodeIfPresent(evenPageHeader, forKey: .evenPageHeader)
        try container.encodeIfPresent(evenPageFooter, forKey: .evenPageFooter)
        if differentFirstPage { try container.encode(true, forKey: .differentFirstPage) }
        if evenAndOddHeaders { try container.encode(true, forKey: .evenAndOddHeaders) }
        if columnCount != 1 { try container.encode(columnCount, forKey: .columnCount) }
        if columnSpacing != 36 { try container.encode(columnSpacing, forKey: .columnSpacing) }
        try container.encodeIfPresent(pageNumberStart, forKey: .pageNumberStart)
        try container.encodeIfPresent(pageBorders, forKey: .pageBorders)
        try container.encodeIfPresent(textDirection, forKey: .textDirection)
        if isRightToLeft { try container.encode(true, forKey: .isRightToLeft) }
        if !additionalSections.isEmpty { try container.encode(additionalSections, forKey: .additionalSections) }
        if !footnotes.isEmpty { try container.encode(footnotes, forKey: .footnotes) }
        if !endnotes.isEmpty { try container.encode(endnotes, forKey: .endnotes) }
        if !comments.isEmpty { try container.encode(comments, forKey: .comments) }
        if !properties.isEmpty { try container.encode(properties, forKey: .properties) }
    }

    /// Semantic value equality comparing modeled content and metadata while ignoring package caches.
    public static func == (lhs: WordDocument, rhs: WordDocument) -> Bool {
        lhs.variant == rhs.variant
            && lhs.sections == rhs.sections
            && lhs.evenAndOddHeaders == rhs.evenAndOddHeaders
            && lhs.footnotes == rhs.footnotes
            && lhs.endnotes == rhs.endnotes
            && lhs.comments == rhs.comments
            && lhs.properties == rhs.properties
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(variant)
        hasher.combine(sections)
        hasher.combine(evenAndOddHeaders)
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
        parts.append("sections: \(1 + additionalSections.count)")
        parts.append("paragraphs: \(paragraphs.count)")
        parts.append("tables: \(tables.count)")
        return "WordDocument(\(parts.joined(separator: ", ")))"
    }

    /// Unified multi-section view of the document. Section 0 mirrors top-level properties.
    public var sections: [WordSection] {
        get {
            var primary = WordSection(
                blocks: blocks,
                pageSetup: pageSetup,
                header: header,
                footer: footer,
                firstPageHeader: firstPageHeader,
                firstPageFooter: firstPageFooter,
                evenPageHeader: evenPageHeader,
                evenPageFooter: evenPageFooter,
                breakType: .nextPage,
                differentFirstPage: differentFirstPage,
                columnCount: columnCount,
                columnSpacing: columnSpacing,
                pageNumberStart: pageNumberStart,
                pageBorders: pageBorders,
                textDirection: textDirection,
                isRightToLeft: isRightToLeft
            )
            primary.preservedSectPr = section0PreservedSectPr
            primary.preservedHeaderFooters = section0PreservedHeaderFooters
            return [primary] + additionalSections
        }
        set {
            let first = newValue.first ?? WordSection()
            blocks = first.blocks
            pageSetup = first.pageSetup
            header = first.header
            footer = first.footer
            firstPageHeader = first.firstPageHeader
            firstPageFooter = first.firstPageFooter
            evenPageHeader = first.evenPageHeader
            evenPageFooter = first.evenPageFooter
            differentFirstPage = first.differentFirstPage
            columnCount = max(1, first.columnCount)
            columnSpacing = max(0, first.columnSpacing)
            pageNumberStart = first.pageNumberStart
            pageBorders = first.pageBorders
            textDirection = first.textDirection
            isRightToLeft = first.isRightToLeft
            section0PreservedSectPr = first.preservedSectPr
            section0PreservedHeaderFooters = first.preservedHeaderFooters
            additionalSections = Array(newValue.dropFirst())
        }
    }

    /// All body blocks across every section in reading order.
    public var allBlocks: [WordBlock] {
        if additionalSections.isEmpty { return blocks }
        return blocks + additionalSections.flatMap(\.blocks)
    }

    /// All top-level body paragraphs across every section in reading order.
    public var paragraphs: [WordParagraph] {
        allBlocks.compactMap { block in
            if case .paragraph(let para) = block { return para }
            return nil
        }
    }

    /// All top-level body tables across every section in reading order.
    public var tables: [WordTable] {
        allBlocks.compactMap { block in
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
                    if seen.insert(img.asset).inserted {
                        assets.append(img.asset)
                    }
                case .revision(let rev):
                    collectInlines(rev.content)
                case .shape(let shape):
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

    /// Summary of all tracked revisions present in the document sections.
    public var revisions: [WordRevisionSummary] {
        var list: [WordRevisionSummary] = []
        for (secIdx, section) in sections.enumerated() {
            WordRevisionCollector.collect(in: section.blocks, sectionIndex: secIdx, into: &list)
        }
        return list
    }

    /// Summary of all structured document tags (content controls) in the document.
    public var contentControls: [WordContentControlSummary] {
        var list: [WordContentControlSummary] = []
        for section in sections {
            WordContentControlCollector.collect(in: section.blocks, into: &list)
        }
        return list
    }

    public mutating func acceptAllRevisions() {
        var updated = sections
        for idx in updated.indices {
            updated[idx].acceptRevisions(accept: true)
        }
        sections = updated
        for idx in footnotes.indices {
            footnotes[idx].blocks = footnotes[idx].blocks.map { $0.resolvingRevisions(accept: true) }
        }
        for idx in endnotes.indices {
            endnotes[idx].blocks = endnotes[idx].blocks.map { $0.resolvingRevisions(accept: true) }
        }
        for idx in comments.indices {
            comments[idx].blocks = comments[idx].blocks.map { $0.resolvingRevisions(accept: true) }
        }
        substitutions.removeAll()
        expectedPostSubstitutionSnapshot = nil
    }

    public func acceptingAllRevisions() -> WordDocument {
        var copy = self
        copy.acceptAllRevisions()
        return copy
    }

    public mutating func rejectAllRevisions() {
        var updated = sections
        for idx in updated.indices {
            updated[idx].acceptRevisions(accept: false)
        }
        sections = updated
        for idx in footnotes.indices {
            footnotes[idx].blocks = footnotes[idx].blocks.map { $0.resolvingRevisions(accept: false) }
        }
        for idx in endnotes.indices {
            endnotes[idx].blocks = endnotes[idx].blocks.map { $0.resolvingRevisions(accept: false) }
        }
        for idx in comments.indices {
            comments[idx].blocks = comments[idx].blocks.map { $0.resolvingRevisions(accept: false) }
        }
        substitutions.removeAll()
        expectedPostSubstitutionSnapshot = nil
    }

    public func rejectingAllRevisions() -> WordDocument {
        var copy = self
        copy.rejectAllRevisions()
        return copy
    }
}

// MARK: - Sections & Notes

public enum WordSectionBreakType: String, Sendable, Hashable, Codable, CaseIterable {
    case nextPage
    case continuous
    case evenPage
    case oddPage
    case nextColumn
}

public enum WordTextDirection: String, Sendable, Hashable, Codable, CaseIterable {
    case leftToRightTopToBottom = "lrTb"
    case topToBottomRightToLeft = "tbRl"
    case bottomToTopLeftToRight = "btLr"
    case leftToRightBottomToTop = "lrBt"
    case leftToRightTopToBottomRotated = "lrTbV"
    case topToBottomRightToLeftRotated = "tbRlV"
    case topToBottomLeftToRightRotated = "tbLrV"
}

public struct WordSection: Sendable, Hashable, Codable {
    public var blocks: [WordBlock]
    public var pageSetup: WordPageSetup
    public var header: [WordBlock]?
    public var footer: [WordBlock]?
    public var firstPageHeader: [WordBlock]?
    public var firstPageFooter: [WordBlock]?
    public var evenPageHeader: [WordBlock]?
    public var evenPageFooter: [WordBlock]?
    public var breakType: WordSectionBreakType
    public var differentFirstPage: Bool
    public var columnCount: Int
    public var columnSpacing: Double
    public var pageNumberStart: Int?
    public var pageBorders: WordBorders?
    public var textDirection: WordTextDirection?
    public var isRightToLeft: Bool

    var preservedSectPr: SwiftOfficeCore.XMLElement?
    var preservedHeaderFooters: [String: WordPreservedPartSnapshot] = [:]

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
        case differentFirstPage
        case columnCount
        case columnSpacing
        case pageNumberStart
        case pageBorders
        case textDirection
        case isRightToLeft
    }

    public init(
        blocks: [WordBlock] = [],
        pageSetup: WordPageSetup = .letter,
        header: [WordBlock]? = nil,
        footer: [WordBlock]? = nil,
        firstPageHeader: [WordBlock]? = nil,
        firstPageFooter: [WordBlock]? = nil,
        evenPageHeader: [WordBlock]? = nil,
        evenPageFooter: [WordBlock]? = nil,
        breakType: WordSectionBreakType = .nextPage,
        differentFirstPage: Bool = false,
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
        self.differentFirstPage = differentFirstPage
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
        self.differentFirstPage = try container.decodeIfPresent(Bool.self, forKey: .differentFirstPage) ?? false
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
        if differentFirstPage { try container.encode(true, forKey: .differentFirstPage) }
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
            && lhs.differentFirstPage == rhs.differentFirstPage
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
        hasher.combine(differentFirstPage)
        hasher.combine(columnCount)
        hasher.combine(columnSpacing)
        hasher.combine(pageNumberStart)
        hasher.combine(pageBorders)
        hasher.combine(textDirection)
        hasher.combine(isRightToLeft)
    }

    public var paragraphs: [WordParagraph] {
        blocks.compactMap { block in
            if case .paragraph(let para) = block { return para }
            return nil
        }
    }

    public var tables: [WordTable] {
        blocks.compactMap { block in
            if case .table(let tbl) = block { return tbl }
            return nil
        }
    }

    mutating func acceptRevisions(accept: Bool) {
        blocks = blocks.map { $0.resolvingRevisions(accept: accept) }
        header = header?.map { $0.resolvingRevisions(accept: accept) }
        footer = footer?.map { $0.resolvingRevisions(accept: accept) }
        firstPageHeader = firstPageHeader?.map { $0.resolvingRevisions(accept: accept) }
        firstPageFooter = firstPageFooter?.map { $0.resolvingRevisions(accept: accept) }
        evenPageHeader = evenPageHeader?.map { $0.resolvingRevisions(accept: accept) }
        evenPageFooter = evenPageFooter?.map { $0.resolvingRevisions(accept: accept) }
    }
}

public struct WordNote: Sendable, Hashable, Codable, Identifiable {
    public var id: Int
    public var blocks: [WordBlock]

    public init(id: Int, blocks: [WordBlock]) {
        self.id = id
        self.blocks = blocks
    }
}

public struct WordComment: Sendable, Hashable, Codable, Identifiable {
    public var id: Int
    public var author: String
    public var initials: String?
    public var date: String?
    public var blocks: [WordBlock]

    public init(id: Int, author: String, initials: String? = nil, date: String? = nil, blocks: [WordBlock]) {
        self.id = id
        self.author = author
        self.initials = initials
        self.date = date
        self.blocks = blocks
    }
}

// MARK: - Preserved OOXML Subtrees & Math

/// Unmodeled WordprocessingML / DrawingML / VML / SmartArt XML subtree preserved across structural edits.
public struct WordPreservedElement: Sendable, Hashable, Codable {
    public var elementName: String
    public var plainText: String
    package var xml: SwiftOfficeCore.XMLElement
    package var relationships: [PreservedRelationship]

    public init(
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
}

/// An Office Math (`m:oMath` / `m:oMathPara`) mathematical expression.
public struct WordMath: Sendable, Hashable, Codable, ExpressibleByStringLiteral {
    public var text: String
    public var isDisplay: Bool
    var preservedElement: WordPreservedElement?

    private enum CodingKeys: String, CodingKey {
        case text
        case isDisplay
    }

    public init(_ text: String, isDisplay: Bool = false) {
        self.text = text
        self.isDisplay = isDisplay
        self.preservedElement = nil
    }

    init(_ text: String, isDisplay: Bool, preservedElement: WordPreservedElement?) {
        self.text = text
        self.isDisplay = isDisplay
        self.preservedElement = preservedElement
    }

    public init(stringLiteral value: String) {
        self.init(value)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.text = try container.decode(String.self, forKey: .text)
        self.isDisplay = try container.decodeIfPresent(Bool.self, forKey: .isDisplay) ?? false
        self.preservedElement = nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(text, forKey: .text)
        if isDisplay { try container.encode(true, forKey: .isDisplay) }
    }

    public static func == (lhs: WordMath, rhs: WordMath) -> Bool {
        lhs.text == rhs.text && lhs.isDisplay == rhs.isDisplay
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(text)
        hasher.combine(isDisplay)
    }
}

// MARK: - Revisions & Content Controls

public enum WordRevisionType: String, Sendable, Hashable, Codable {
    case insertion
    case deletion
}

public struct WordInlineRevision: Sendable, Hashable, Codable {
    public var id: Int
    public var type: WordRevisionType
    public var author: String
    public var date: String?
    public var content: [WordInline]

    public init(id: Int = 0, type: WordRevisionType, author: String = "", date: String? = nil, content: [WordInline]) {
        self.id = id
        self.type = type
        self.author = author
        self.date = date
        self.content = content
    }
}

public struct WordRevisionSummary: Sendable, Hashable, Codable, Identifiable {
    public var id: Int
    public var type: WordRevisionType
    public var author: String
    public var date: String?
    public var text: String
    public var sectionIndex: Int
    public var paragraphIndex: Int

    public init(
        id: Int,
        type: WordRevisionType,
        author: String,
        date: String? = nil,
        text: String,
        sectionIndex: Int = 0,
        paragraphIndex: Int = 0
    ) {
        self.id = id
        self.type = type
        self.author = author
        self.date = date
        self.text = text
        self.sectionIndex = sectionIndex
        self.paragraphIndex = paragraphIndex
    }
}

public enum WordSDTKind: Sendable, Hashable, Codable {
    case plainText
    case richText
    case checkbox(isChecked: Bool)
    case dropDownList(options: [String])
    case date(format: String?)
}

public struct WordContentControlInfo: Sendable, Hashable, Codable {
    public var id: Int
    public var alias: String?
    public var tag: String?
    public var kind: WordSDTKind

    public init(id: Int = 0, alias: String? = nil, tag: String? = nil, kind: WordSDTKind = .richText) {
        self.id = id
        self.alias = alias
        self.tag = tag
        self.kind = kind
    }
}

public struct WordContentControlSummary: Sendable, Hashable, Codable, Identifiable {
    public var id: Int
    public var alias: String?
    public var tag: String?
    public var kind: WordSDTKind
    public var textValue: String

    public init(id: Int, alias: String? = nil, tag: String? = nil, kind: WordSDTKind, textValue: String) {
        self.id = id
        self.alias = alias
        self.tag = tag
        self.kind = kind
        self.textValue = textValue
    }
}

// MARK: - Borders, Tab Stops, Padding & Formatting Enums

public enum WordBorderStyle: String, Sendable, Hashable, Codable, CaseIterable {
    case none
    case single
    case double
    case dotted
    case dashed
    case thick
    case triple
    case wave
}

public struct WordBorder: Sendable, Hashable, Codable {
    public var style: WordBorderStyle
    public var widthPt: Double
    public var colorHex: String?
    public var spacePt: Double

    public init(style: WordBorderStyle = .single, widthPt: Double = 0.5, colorHex: String? = nil, spacePt: Double = 0) {
        self.style = style
        self.widthPt = widthPt
        self.colorHex = colorHex
        self.spacePt = spacePt
    }
}

public struct WordBorders: Sendable, Hashable, Codable {
    public var top: WordBorder?
    public var bottom: WordBorder?
    public var left: WordBorder?
    public var right: WordBorder?
    public var insideHorizontal: WordBorder?
    public var insideVertical: WordBorder?

    public init(
        top: WordBorder? = nil,
        bottom: WordBorder? = nil,
        left: WordBorder? = nil,
        right: WordBorder? = nil,
        insideHorizontal: WordBorder? = nil,
        insideVertical: WordBorder? = nil
    ) {
        self.top = top
        self.bottom = bottom
        self.left = left
        self.right = right
        self.insideHorizontal = insideHorizontal
        self.insideVertical = insideVertical
    }

    public static func all(_ border: WordBorder) -> WordBorders {
        WordBorders(
            top: border, bottom: border, left: border, right: border,
            insideHorizontal: border, insideVertical: border
        )
    }

    public static func box(_ border: WordBorder) -> WordBorders {
        WordBorders(top: border, bottom: border, left: border, right: border)
    }
}

public enum WordTabStopAlignment: String, Sendable, Hashable, Codable, CaseIterable {
    case left
    case center
    case right
    case decimal
}

public enum WordTabLeader: String, Sendable, Hashable, Codable, CaseIterable {
    case none
    case dot
    case hyphen
    case underscore
}

public struct WordTabStop: Sendable, Hashable, Codable {
    public var positionPt: Double
    public var alignment: WordTabStopAlignment
    public var leader: WordTabLeader

    public init(positionPt: Double, alignment: WordTabStopAlignment = .left, leader: WordTabLeader = .none) {
        self.positionPt = positionPt
        self.alignment = alignment
        self.leader = leader
    }
}

public enum WordLineSpacingRule: String, Sendable, Hashable, Codable, CaseIterable {
    case multiple
    case exact
    case atLeast
}

public enum WordVerticalAlignment: String, Sendable, Hashable, Codable, CaseIterable {
    case top
    case center
    case bottom
}

public struct WordCellPadding: Sendable, Hashable, Codable {
    public var top: Double
    public var bottom: Double
    public var left: Double
    public var right: Double

    public init(top: Double = 3, bottom: Double = 3, left: Double = 5.4, right: Double = 5.4) {
        self.top = top
        self.bottom = bottom
        self.left = left
        self.right = right
    }
}

public enum WordUnderlineStyle: String, Sendable, Hashable, Codable, CaseIterable {
    case none
    case single
    case words
    case double
    case thick
    case dotted
    case dashed
    case dotDash
    case dotDotDash
    case wave
}

// MARK: - Blocks & Paragraphs

/// A body-level block.
public indirect enum WordBlock: Sendable, Hashable, Codable {
    case paragraph(WordParagraph)
    case table(WordTable)
    /// A paragraph that contains only a page break.
    case pageBreak
    /// An unmodeled OOXML body element preserved across structural edits.
    case preserved(WordPreservedElement)

    public static func paragraph(_ text: String, style: WordParagraphStyle = .normal) -> WordBlock {
        .paragraph(WordParagraph(text, style: style))
    }

    public static func heading(_ text: String, level: Int = 1) -> WordBlock {
        .paragraph(WordParagraph(text, style: .heading(level)))
    }

    public static func listItem(_ text: String, kind: WordListKind = .bullet, level: Int = 0) -> WordBlock {
        .paragraph(WordParagraph(text, list: WordListItem(kind: kind, level: level)))
    }

    func resolvingRevisions(accept: Bool) -> WordBlock {
        switch self {
        case .pageBreak, .preserved:
            return self
        case .paragraph(var paragraph):
            paragraph.content = WordInline.resolvingRevisions(in: paragraph.content, accept: accept)
            return .paragraph(paragraph)
        case .table(var table):
            for rIdx in table.rows.indices {
                for cIdx in table.rows[rIdx].cells.indices {
                    table.rows[rIdx].cells[cIdx].blocks = table.rows[rIdx].cells[cIdx].blocks.map {
                        $0.resolvingRevisions(accept: accept)
                    }
                }
            }
            return .table(table)
        }
    }
}

public enum WordParagraphStyle: Sendable, Hashable, Codable {
    case normal
    case title
    /// Heading level 1...9.
    case heading(Int)
    /// Any other paragraph style, by style ID. Exported as-is; must exist in the source styles part.
    case custom(String)
}

public enum WordAlignment: String, Sendable, Hashable, Codable, CaseIterable {
    case left, center, right, justify
}

public enum WordListKind: String, Sendable, Hashable, Codable, CaseIterable {
    case bullet, numbered
}

public struct WordListItem: Sendable, Hashable, Codable {
    public var kind: WordListKind
    /// Nesting level 0...8.
    public var level: Int
    /// Numbering instance (`w:numId`) from an imported document. Reused on export when it still
    /// exists in the source numbering part so custom bullets and numbering survive round-trips.
    public var numberingID: Int?

    public init(kind: WordListKind = .bullet, level: Int = 0, numberingID: Int? = nil) {
        self.kind = kind
        self.level = level
        self.numberingID = numberingID
    }
}

public struct WordParagraph: Sendable, Hashable, Codable {
    public var content: [WordInline]
    public var style: WordParagraphStyle
    public var alignment: WordAlignment?
    public var list: WordListItem?
    public var spacingBefore: Double?
    public var spacingAfter: Double?
    /// Line spacing: multiple of single spacing when `lineSpacingRule` is `nil`/`.multiple`, or points when `.exact`/`.atLeast`.
    public var lineSpacing: Double?
    public var lineSpacingRule: WordLineSpacingRule?
    public var indentLeft: Double?
    public var indentRight: Double?
    /// Positive values indent the first line; negative values create a hanging indent.
    public var firstLineIndent: Double?
    public var keepNext: Bool
    public var keepLines: Bool
    public var pageBreakBefore: Bool
    public var shadingColor: String?
    public var borders: WordBorders?
    public var tabStops: [WordTabStop]
    public var bookmarks: [String]
    public var contentControl: WordContentControlInfo?
    public var isRightToLeft: Bool

    public var bookmarkName: String? {
        get { bookmarks.first }
        set {
            if let value = newValue, !value.isEmpty {
                if bookmarks.isEmpty {
                    bookmarks = [value]
                } else {
                    bookmarks[0] = value
                }
            } else {
                bookmarks.removeAll()
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case content
        case style
        case alignment
        case list
        case spacingBefore
        case spacingAfter
        case lineSpacing
        case lineSpacingRule
        case indentLeft
        case indentRight
        case firstLineIndent
        case keepNext
        case keepLines
        case pageBreakBefore
        case shadingColor
        case borders
        case tabStops
        case bookmarkName
        case bookmarks
        case contentControl
        case isRightToLeft
    }

    public init(
        content: [WordInline] = [],
        style: WordParagraphStyle = .normal,
        alignment: WordAlignment? = nil,
        list: WordListItem? = nil,
        spacingBefore: Double? = nil,
        spacingAfter: Double? = nil,
        lineSpacing: Double? = nil,
        lineSpacingRule: WordLineSpacingRule? = nil,
        indentLeft: Double? = nil,
        indentRight: Double? = nil,
        firstLineIndent: Double? = nil,
        keepNext: Bool = false,
        keepLines: Bool = false,
        pageBreakBefore: Bool = false,
        shadingColor: String? = nil,
        borders: WordBorders? = nil,
        tabStops: [WordTabStop] = [],
        bookmarkName: String? = nil,
        contentControl: WordContentControlInfo? = nil,
        bookmarks: [String] = [],
        isRightToLeft: Bool = false
    ) {
        self.content = content
        self.style = style
        self.alignment = alignment
        self.list = list
        self.spacingBefore = spacingBefore
        self.spacingAfter = spacingAfter
        self.lineSpacing = lineSpacing
        self.lineSpacingRule = lineSpacingRule
        self.indentLeft = indentLeft
        self.indentRight = indentRight
        self.firstLineIndent = firstLineIndent
        self.keepNext = keepNext
        self.keepLines = keepLines
        self.pageBreakBefore = pageBreakBefore
        self.shadingColor = shadingColor
        self.borders = borders
        self.tabStops = tabStops
        var mergedBookmarks: [String] = []
        if let bookmarkName, !bookmarkName.isEmpty {
            mergedBookmarks.append(bookmarkName)
        }
        for bm in bookmarks where !bm.isEmpty && !mergedBookmarks.contains(bm) {
            mergedBookmarks.append(bm)
        }
        self.bookmarks = mergedBookmarks
        self.contentControl = contentControl
        self.isRightToLeft = isRightToLeft
    }

    public init(_ text: String, style: WordParagraphStyle = .normal, list: WordListItem? = nil) {
        self.init(content: text.isEmpty ? [] : [.text(WordRun(text))], style: style, list: list)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.content = try container.decodeIfPresent([WordInline].self, forKey: .content) ?? []
        self.style = try container.decodeIfPresent(WordParagraphStyle.self, forKey: .style) ?? .normal
        self.alignment = try container.decodeIfPresent(WordAlignment.self, forKey: .alignment)
        self.list = try container.decodeIfPresent(WordListItem.self, forKey: .list)
        self.spacingBefore = try container.decodeIfPresent(Double.self, forKey: .spacingBefore)
        self.spacingAfter = try container.decodeIfPresent(Double.self, forKey: .spacingAfter)
        self.lineSpacing = try container.decodeIfPresent(Double.self, forKey: .lineSpacing)
        self.lineSpacingRule = try container.decodeIfPresent(WordLineSpacingRule.self, forKey: .lineSpacingRule)
        self.indentLeft = try container.decodeIfPresent(Double.self, forKey: .indentLeft)
        self.indentRight = try container.decodeIfPresent(Double.self, forKey: .indentRight)
        self.firstLineIndent = try container.decodeIfPresent(Double.self, forKey: .firstLineIndent)
        self.keepNext = try container.decodeIfPresent(Bool.self, forKey: .keepNext) ?? false
        self.keepLines = try container.decodeIfPresent(Bool.self, forKey: .keepLines) ?? false
        self.pageBreakBefore = try container.decodeIfPresent(Bool.self, forKey: .pageBreakBefore) ?? false
        self.shadingColor = try container.decodeIfPresent(String.self, forKey: .shadingColor)
        self.borders = try container.decodeIfPresent(WordBorders.self, forKey: .borders)
        self.tabStops = try container.decodeIfPresent([WordTabStop].self, forKey: .tabStops) ?? []
        var decodedBookmarks = try container.decodeIfPresent([String].self, forKey: .bookmarks) ?? []
        if let single = try container.decodeIfPresent(String.self, forKey: .bookmarkName),
           !single.isEmpty, !decodedBookmarks.contains(single) {
            decodedBookmarks.insert(single, at: 0)
        }
        self.bookmarks = decodedBookmarks
        self.contentControl = try container.decodeIfPresent(WordContentControlInfo.self, forKey: .contentControl)
        self.isRightToLeft = try container.decodeIfPresent(Bool.self, forKey: .isRightToLeft) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(content, forKey: .content)
        try container.encode(style, forKey: .style)
        try container.encodeIfPresent(alignment, forKey: .alignment)
        try container.encodeIfPresent(list, forKey: .list)
        try container.encodeIfPresent(spacingBefore, forKey: .spacingBefore)
        try container.encodeIfPresent(spacingAfter, forKey: .spacingAfter)
        try container.encodeIfPresent(lineSpacing, forKey: .lineSpacing)
        try container.encodeIfPresent(lineSpacingRule, forKey: .lineSpacingRule)
        try container.encodeIfPresent(indentLeft, forKey: .indentLeft)
        try container.encodeIfPresent(indentRight, forKey: .indentRight)
        try container.encodeIfPresent(firstLineIndent, forKey: .firstLineIndent)
        if keepNext { try container.encode(true, forKey: .keepNext) }
        if keepLines { try container.encode(true, forKey: .keepLines) }
        if pageBreakBefore { try container.encode(true, forKey: .pageBreakBefore) }
        try container.encodeIfPresent(shadingColor, forKey: .shadingColor)
        try container.encodeIfPresent(borders, forKey: .borders)
        if !tabStops.isEmpty { try container.encode(tabStops, forKey: .tabStops) }
        if bookmarks.count == 1 {
            try container.encode(bookmarks[0], forKey: .bookmarkName)
        } else if bookmarks.count > 1 {
            try container.encode(bookmarks, forKey: .bookmarks)
        }
        try container.encodeIfPresent(contentControl, forKey: .contentControl)
        if isRightToLeft { try container.encode(true, forKey: .isRightToLeft) }
    }

    /// Accepted plain text of the paragraph with tabs as "\t" and line breaks as "\n"; images and deletions are omitted.
    public var plainText: String {
        WordInline.plainText(of: content)
    }
}

// MARK: - Inlines, Runs, Fields, Ruby, Drawings & Charts

public struct WordField: Sendable, Hashable, Codable {
    public enum Kind: Sendable, Hashable, Codable {
        case page
        case numPages
        case date(format: String?)
        case toc(maxLevel: Int)
        case custom(String)
    }

    public var kind: Kind
    public var cachedResult: String?
    public var format: WordRunFormat

    public init(kind: Kind, cachedResult: String? = nil, format: WordRunFormat = WordRunFormat()) {
        self.kind = kind
        self.cachedResult = cachedResult
        self.format = format
    }

    public static func page(cachedResult: String? = nil, format: WordRunFormat = WordRunFormat()) -> WordField {
        WordField(kind: .page, cachedResult: cachedResult, format: format)
    }

    public static func numPages(cachedResult: String? = nil, format: WordRunFormat = WordRunFormat()) -> WordField {
        WordField(kind: .numPages, cachedResult: cachedResult, format: format)
    }

    public static func date(
        format dateFormat: String? = "yyyy-MM-dd",
        cachedResult: String? = nil,
        runFormat: WordRunFormat = WordRunFormat()
    ) -> WordField {
        WordField(kind: .date(format: dateFormat), cachedResult: cachedResult, format: runFormat)
    }

    public static func toc(maxLevel: Int = 3, cachedResult: String? = nil) -> WordField {
        WordField(kind: .toc(maxLevel: min(max(maxLevel, 1), 9)), cachedResult: cachedResult)
    }

    public static func custom(
        _ instruction: String,
        cachedResult: String? = nil,
        format: WordRunFormat = WordRunFormat()
    ) -> WordField {
        WordField(kind: .custom(instruction), cachedResult: cachedResult, format: format)
    }

    public var instructionText: String {
        switch kind {
        case .page:
            return "PAGE"
        case .numPages:
            return "NUMPAGES"
        case .date(let dateFormat):
            if let dateFormat, !dateFormat.isEmpty {
                return "DATE \\@ \"\(dateFormat)\""
            }
            return "DATE"
        case .toc(let maxLevel):
            return "TOC \\o \"1-\(min(max(maxLevel, 1), 9))\" \\h \\z \\u"
        case .custom(let raw):
            return raw
        }
    }

    private static func formatISODateUTC(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        if let utc = TimeZone(secondsFromGMT: 0) {
            calendar.timeZone = utc
        }
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }

    public func evaluatedText(pageNumber: Int? = nil, totalPages: Int? = nil, evaluationDate: Date = Date()) -> String {
        switch kind {
        case .page:
            if let pageNumber { return String(pageNumber) }
            return cachedResult ?? "1"
        case .numPages:
            if let totalPages { return String(totalPages) }
            return cachedResult ?? "1"
        case .date(let fmt):
            if let cachedResult, !cachedResult.isEmpty, pageNumber == nil { return cachedResult }
            if fmt == nil || fmt?.isEmpty == true || fmt == "yyyy-MM-dd" {
                return Self.formatISODateUTC(evaluationDate)
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = fmt
            return formatter.string(from: evaluationDate)
        case .toc, .custom:
            return cachedResult ?? ""
        }
    }
}

public struct WordRuby: Sendable, Hashable, Codable {
    public var base: String
    public var phonetic: String
    public var format: WordRunFormat
    public var phoneticFontSize: Double?

    public init(
        base: String,
        phonetic: String,
        format: WordRunFormat = WordRunFormat(),
        phoneticFontSize: Double? = nil
    ) {
        self.base = base
        self.phonetic = phonetic
        self.format = format
        self.phoneticFontSize = phoneticFontSize
    }
}

public enum WordWrapMode: String, Sendable, Hashable, Codable, CaseIterable {
    case inline
    case square
    case tight
    case through
    case topAndBottom
    case behindText
    case inFrontOfText
}

public enum WordHorizontalAnchor: String, Sendable, Hashable, Codable, CaseIterable {
    case margin
    case page
    case column
    case character
    case leftMargin
    case rightMargin
    case insideMargin
    case outsideMargin
}

public enum WordVerticalAnchor: String, Sendable, Hashable, Codable, CaseIterable {
    case margin
    case page
    case paragraph
    case line
    case topMargin
    case bottomMargin
    case insideMargin
    case outsideMargin
}

public enum WordImagePlacement: Sendable, Hashable, Codable {
    case inline
    case floating(horizontalOffset: Double, verticalOffset: Double, wrap: WordWrapMode)
}

public struct WordShape: Sendable, Hashable, Codable {
    public var geometry: PresetGeometry
    public var customGeometry: CustomGeometry?
    public var width: Double
    public var height: Double
    public var fillColor: String?
    public var strokeColor: String?
    public var strokeWidth: Double
    public var isDashed: Bool
    public var rotationDegrees: Double
    public var verticalAlignment: WordVerticalAlignment
    public var padding: WordCellPadding
    public var textBlocks: [WordBlock]
    public var altText: String?

    public init(
        geometry: PresetGeometry = .rectangle,
        customGeometry: CustomGeometry? = nil,
        width: Double,
        height: Double,
        fillColor: String? = "4472C4",
        strokeColor: String? = "2F528F",
        strokeWidth: Double = 1,
        isDashed: Bool = false,
        rotationDegrees: Double = 0,
        verticalAlignment: WordVerticalAlignment = .center,
        padding: WordCellPadding = WordCellPadding(top: 3.6, bottom: 3.6, left: 7.2, right: 7.2),
        textBlocks: [WordBlock] = [],
        altText: String? = nil
    ) {
        self.geometry = geometry
        self.customGeometry = customGeometry
        self.width = width
        self.height = height
        self.fillColor = fillColor
        self.strokeColor = strokeColor
        self.strokeWidth = strokeWidth
        self.isDashed = isDashed
        self.rotationDegrees = rotationDegrees
        self.verticalAlignment = verticalAlignment
        self.padding = padding
        self.textBlocks = textBlocks
        self.altText = altText
    }
}

public struct WordChart: Sendable, Hashable, Codable {
    public var chart: SlideChart
    public var width: Double
    public var height: Double
    public var altText: String?
    var preservedChartPart: WordPreservedChartSnapshot?

    private enum CodingKeys: String, CodingKey {
        case chart
        case width
        case height
        case altText
    }

    public init(_ chart: SlideChart, width: Double = 432, height: Double = 252, altText: String? = nil) {
        self.chart = chart
        self.width = width
        self.height = height
        self.altText = altText
        self.preservedChartPart = nil
    }

    public static func == (lhs: WordChart, rhs: WordChart) -> Bool {
        lhs.chart == rhs.chart && lhs.width == rhs.width && lhs.height == rhs.height && lhs.altText == rhs.altText
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(chart)
        hasher.combine(width)
        hasher.combine(height)
        hasher.combine(altText)
    }
}

/// Inline paragraph content.
public indirect enum WordInline: Sendable, Hashable, Codable {
    case text(WordRun)
    case image(WordImage)
    case tab
    case lineBreak
    case pageBreak
    case columnBreak
    case field(WordField)
    case ruby(WordRuby)
    case footnoteReference(Int)
    case endnoteReference(Int)
    case commentReference(Int)
    case revision(WordInlineRevision)
    case shape(WordShape)
    case chart(WordChart)
    case math(WordMath)
    case preserved(WordPreservedElement)

    static func plainText(of content: [WordInline]) -> String {
        content.reduce(into: "") { result, inline in
            switch inline {
            case .text(let run):
                result += run.text
            case .tab:
                result += "\t"
            case .lineBreak, .pageBreak, .columnBreak:
                result += "\n"
            case .field(let field):
                result += field.cachedResult ?? field.evaluatedText()
            case .ruby(let ruby):
                result += ruby.base
            case .revision(let rev):
                if rev.type == .insertion {
                    result += plainText(of: rev.content)
                }
            case .shape(let shape):
                let shapeText = shape.textBlocks.compactMap { block -> String? in
                    if case .paragraph(let para) = block { return para.plainText }
                    return nil
                }.joined(separator: " ")
                if !shapeText.isEmpty { result += shapeText }
            case .math(let math):
                result += math.text
            case .preserved(let node):
                if !node.plainText.isEmpty { result += node.plainText }
            case .image, .footnoteReference, .endnoteReference, .commentReference, .chart:
                break
            }
        }
    }

    static func resolvingRevisions(in content: [WordInline], accept: Bool) -> [WordInline] {
        var resolved: [WordInline] = []
        for item in content {
            switch item {
            case .revision(let rev):
                let keep = (accept && rev.type == .insertion) || (!accept && rev.type == .deletion)
                if keep {
                    resolved += resolvingRevisions(in: rev.content, accept: accept)
                }
            default:
                resolved.append(item)
            }
        }
        return coalescedTextRuns(resolved)
    }

    static func coalescedTextRuns(_ content: [WordInline]) -> [WordInline] {
        var result: [WordInline] = []
        for inline in content {
            if case .text(let next) = inline,
               case .text(var previous)? = result.last,
               previous.format == next.format,
               previous.link == next.link,
               previous.contentControl == next.contentControl {
                previous.text += next.text
                result[result.count - 1] = .text(previous)
            } else if case .text(let run) = inline, run.text.isEmpty {
                continue
            } else {
                result.append(inline)
            }
        }
        return result
    }
}

public struct WordRun: Sendable, Hashable, Codable {
    public var text: String
    public var format: WordRunFormat
    /// Hyperlink target: an absolute URL, or "#bookmark" for an internal anchor.
    public var link: String?
    public var contentControl: WordContentControlInfo?

    public init(
        _ text: String,
        format: WordRunFormat = WordRunFormat(),
        link: String? = nil,
        contentControl: WordContentControlInfo? = nil
    ) {
        self.text = text
        self.format = format
        self.link = link
        self.contentControl = contentControl
    }
}

public enum WordVerticalPosition: String, Sendable, Hashable, Codable, CaseIterable {
    case baseline, superscript, `subscript`
}

/// Direct run formatting. `nil` means "inherited from the character or paragraph style".
public struct WordRunFormat: Sendable, Hashable, Codable {
    public var styleID: String?
    public var bold: Bool
    public var italic: Bool
    public var underline: Bool
    public var strikethrough: Bool
    public var fontName: String?
    public var eastAsianFontName: String?
    public var fontSize: Double?
    public var color: String?
    public var highlightColor: String?
    public var verticalPosition: WordVerticalPosition
    public var underlineStyle: WordUnderlineStyle?
    public var underlineColor: String?
    public var doubleStrikethrough: Bool
    public var smallCaps: Bool
    public var allCaps: Bool
    public var characterSpacing: Double?
    public var isRightToLeft: Bool

    private enum CodingKeys: String, CodingKey {
        case styleID
        case bold
        case italic
        case underline
        case strikethrough
        case fontName
        case eastAsianFontName
        case fontSize
        case color
        case highlightColor
        case verticalPosition
        case underlineStyle
        case underlineColor
        case doubleStrikethrough
        case smallCaps
        case allCaps
        case characterSpacing
        case isRightToLeft
    }

    public init(
        bold: Bool = false,
        italic: Bool = false,
        underline: Bool = false,
        strikethrough: Bool = false,
        fontName: String? = nil,
        eastAsianFontName: String? = nil,
        fontSize: Double? = nil,
        color: String? = nil,
        highlightColor: String? = nil,
        verticalPosition: WordVerticalPosition = .baseline,
        underlineStyle: WordUnderlineStyle? = nil,
        underlineColor: String? = nil,
        doubleStrikethrough: Bool = false,
        smallCaps: Bool = false,
        allCaps: Bool = false,
        characterSpacing: Double? = nil,
        styleID: String? = nil,
        isRightToLeft: Bool = false
    ) {
        self.styleID = (styleID?.isEmpty == false) ? styleID : nil
        self.bold = bold
        self.italic = italic
        self.underline = underline || (underlineStyle != nil && underlineStyle != WordUnderlineStyle.none)
        self.strikethrough = strikethrough || doubleStrikethrough
        self.fontName = fontName
        self.eastAsianFontName = eastAsianFontName
        self.fontSize = fontSize
        self.color = color
        self.highlightColor = highlightColor
        self.verticalPosition = verticalPosition
        self.underlineStyle = (underlineStyle == .single || underlineStyle == WordUnderlineStyle.none) ? nil : underlineStyle
        self.underlineColor = underlineColor
        self.doubleStrikethrough = doubleStrikethrough
        self.smallCaps = smallCaps
        self.allCaps = allCaps
        self.characterSpacing = characterSpacing
        self.isRightToLeft = isRightToLeft
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.styleID = try container.decodeIfPresent(String.self, forKey: .styleID)
        self.bold = try container.decodeIfPresent(Bool.self, forKey: .bold) ?? false
        self.italic = try container.decodeIfPresent(Bool.self, forKey: .italic) ?? false
        self.underline = try container.decodeIfPresent(Bool.self, forKey: .underline) ?? false
        self.strikethrough = try container.decodeIfPresent(Bool.self, forKey: .strikethrough) ?? false
        self.fontName = try container.decodeIfPresent(String.self, forKey: .fontName)
        self.eastAsianFontName = try container.decodeIfPresent(String.self, forKey: .eastAsianFontName)
        self.fontSize = try container.decodeIfPresent(Double.self, forKey: .fontSize)
        self.color = try container.decodeIfPresent(String.self, forKey: .color)
        self.highlightColor = try container.decodeIfPresent(String.self, forKey: .highlightColor)
        self.verticalPosition = try container.decodeIfPresent(WordVerticalPosition.self, forKey: .verticalPosition) ?? .baseline
        self.underlineStyle = try container.decodeIfPresent(WordUnderlineStyle.self, forKey: .underlineStyle)
        self.underlineColor = try container.decodeIfPresent(String.self, forKey: .underlineColor)
        self.doubleStrikethrough = try container.decodeIfPresent(Bool.self, forKey: .doubleStrikethrough) ?? false
        self.smallCaps = try container.decodeIfPresent(Bool.self, forKey: .smallCaps) ?? false
        self.allCaps = try container.decodeIfPresent(Bool.self, forKey: .allCaps) ?? false
        self.characterSpacing = try container.decodeIfPresent(Double.self, forKey: .characterSpacing)
        self.isRightToLeft = try container.decodeIfPresent(Bool.self, forKey: .isRightToLeft) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(styleID, forKey: .styleID)
        if bold { try container.encode(true, forKey: .bold) }
        if italic { try container.encode(true, forKey: .italic) }
        if underline { try container.encode(true, forKey: .underline) }
        if strikethrough { try container.encode(true, forKey: .strikethrough) }
        try container.encodeIfPresent(fontName, forKey: .fontName)
        try container.encodeIfPresent(eastAsianFontName, forKey: .eastAsianFontName)
        try container.encodeIfPresent(fontSize, forKey: .fontSize)
        try container.encodeIfPresent(color, forKey: .color)
        try container.encodeIfPresent(highlightColor, forKey: .highlightColor)
        if verticalPosition != .baseline { try container.encode(verticalPosition, forKey: .verticalPosition) }
        try container.encodeIfPresent(underlineStyle, forKey: .underlineStyle)
        try container.encodeIfPresent(underlineColor, forKey: .underlineColor)
        if doubleStrikethrough { try container.encode(true, forKey: .doubleStrikethrough) }
        if smallCaps { try container.encode(true, forKey: .smallCaps) }
        if allCaps { try container.encode(true, forKey: .allCaps) }
        try container.encodeIfPresent(characterSpacing, forKey: .characterSpacing)
        if isRightToLeft { try container.encode(true, forKey: .isRightToLeft) }
    }
}

/// An inline or floating picture. `width`/`height` are the displayed size in points.
public struct WordImage: Sendable, Hashable, Codable {
    public var asset: ImageAsset
    public var width: Double
    public var height: Double
    public var altText: String?
    public var placement: WordImagePlacement
    public var horizontalAnchor: WordHorizontalAnchor
    public var verticalAnchor: WordVerticalAnchor
    var preservedWrapPolygon: SwiftOfficeCore.XMLElement?

    private enum CodingKeys: String, CodingKey {
        case asset
        case width
        case height
        case altText
        case placement
        case horizontalAnchor
        case verticalAnchor
    }

    public init(
        asset: ImageAsset,
        width: Double,
        height: Double,
        altText: String? = nil,
        placement: WordImagePlacement = .inline,
        horizontalAnchor: WordHorizontalAnchor = .column,
        verticalAnchor: WordVerticalAnchor = .paragraph
    ) {
        self.asset = asset
        self.width = width
        self.height = height
        self.altText = altText
        self.placement = placement
        self.horizontalAnchor = horizontalAnchor
        self.verticalAnchor = verticalAnchor
        self.preservedWrapPolygon = nil
    }

    /// Sizes the image from its pixel dimensions at 96 DPI, scaled down to `maxWidth` points.
    public init(
        asset: ImageAsset,
        maxWidth: Double = 468,
        altText: String? = nil,
        placement: WordImagePlacement = .inline,
        horizontalAnchor: WordHorizontalAnchor = .column,
        verticalAnchor: WordVerticalAnchor = .paragraph,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) {
        let metadata = try asset.inspectMetadata(limits: limits)
        var width = Double(metadata.pixelWidth) * 0.75
        var height = Double(metadata.pixelHeight) * 0.75
        if width > maxWidth, width > 0 {
            height *= maxWidth / width
            width = maxWidth
        }
        self.init(
            asset: asset,
            width: width,
            height: height,
            altText: altText,
            placement: placement,
            horizontalAnchor: horizontalAnchor,
            verticalAnchor: verticalAnchor
        )
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.asset = try container.decode(ImageAsset.self, forKey: .asset)
        self.width = try container.decode(Double.self, forKey: .width)
        self.height = try container.decode(Double.self, forKey: .height)
        self.altText = try container.decodeIfPresent(String.self, forKey: .altText)
        self.placement = try container.decode(WordImagePlacement.self, forKey: .placement)
        self.horizontalAnchor = try container.decodeIfPresent(WordHorizontalAnchor.self, forKey: .horizontalAnchor) ?? .column
        self.verticalAnchor = try container.decodeIfPresent(WordVerticalAnchor.self, forKey: .verticalAnchor) ?? .paragraph
        self.preservedWrapPolygon = nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(asset, forKey: .asset)
        try container.encode(width, forKey: .width)
        try container.encode(height, forKey: .height)
        try container.encodeIfPresent(altText, forKey: .altText)
        try container.encode(placement, forKey: .placement)
        if horizontalAnchor != .column { try container.encode(horizontalAnchor, forKey: .horizontalAnchor) }
        if verticalAnchor != .paragraph { try container.encode(verticalAnchor, forKey: .verticalAnchor) }
    }

    public static func == (lhs: WordImage, rhs: WordImage) -> Bool {
        lhs.asset == rhs.asset
            && lhs.width == rhs.width
            && lhs.height == rhs.height
            && lhs.altText == rhs.altText
            && lhs.placement == rhs.placement
            && lhs.horizontalAnchor == rhs.horizontalAnchor
            && lhs.verticalAnchor == rhs.verticalAnchor
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(asset)
        hasher.combine(width)
        hasher.combine(height)
        hasher.combine(altText)
        hasher.combine(placement)
        hasher.combine(horizontalAnchor)
        hasher.combine(verticalAnchor)
    }
}

// MARK: - Tables

public struct WordTable: Sendable, Hashable, Codable {
    public var rows: [WordTableRow]
    /// Grid column widths in points; empty means "split the text width evenly".
    public var columnWidths: [Double]
    public var hasBorders: Bool
    public var borders: WordBorders?
    public var cellPadding: WordCellPadding?
    public var alignment: WordAlignment?
    public var styleID: String?
    public var contentControl: WordContentControlInfo?
    public var isRightToLeft: Bool

    private enum CodingKeys: String, CodingKey {
        case rows
        case columnWidths
        case hasBorders
        case borders
        case cellPadding
        case alignment
        case styleID
        case contentControl
        case isRightToLeft
    }

    public init(
        rows: [WordTableRow] = [],
        columnWidths: [Double] = [],
        hasBorders: Bool = true,
        borders: WordBorders? = nil,
        cellPadding: WordCellPadding? = nil,
        alignment: WordAlignment? = nil,
        styleID: String? = nil,
        contentControl: WordContentControlInfo? = nil,
        isRightToLeft: Bool = false
    ) {
        self.rows = rows
        self.columnWidths = columnWidths
        self.hasBorders = hasBorders
        self.borders = borders
        self.cellPadding = cellPadding
        self.alignment = alignment
        self.styleID = styleID
        self.contentControl = contentControl
        self.isRightToLeft = isRightToLeft
    }

    /// Builds a plain-text table; the first row becomes a repeating header row when `header` is true.
    public init(_ cells: [[String]], header: Bool = true) {
        self.init(rows: cells.enumerated().map { index, row in
            WordTableRow(cells: row.map { WordTableCell($0) }, isHeader: header && index == 0)
        })
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.rows = try container.decodeIfPresent([WordTableRow].self, forKey: .rows) ?? []
        self.columnWidths = try container.decodeIfPresent([Double].self, forKey: .columnWidths) ?? []
        self.hasBorders = try container.decodeIfPresent(Bool.self, forKey: .hasBorders) ?? true
        self.borders = try container.decodeIfPresent(WordBorders.self, forKey: .borders)
        self.cellPadding = try container.decodeIfPresent(WordCellPadding.self, forKey: .cellPadding)
        self.alignment = try container.decodeIfPresent(WordAlignment.self, forKey: .alignment)
        self.styleID = try container.decodeIfPresent(String.self, forKey: .styleID)
        self.contentControl = try container.decodeIfPresent(WordContentControlInfo.self, forKey: .contentControl)
        self.isRightToLeft = try container.decodeIfPresent(Bool.self, forKey: .isRightToLeft) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(rows, forKey: .rows)
        if !columnWidths.isEmpty { try container.encode(columnWidths, forKey: .columnWidths) }
        try container.encode(hasBorders, forKey: .hasBorders)
        try container.encodeIfPresent(borders, forKey: .borders)
        try container.encodeIfPresent(cellPadding, forKey: .cellPadding)
        try container.encodeIfPresent(alignment, forKey: .alignment)
        try container.encodeIfPresent(styleID, forKey: .styleID)
        try container.encodeIfPresent(contentControl, forKey: .contentControl)
        if isRightToLeft { try container.encode(true, forKey: .isRightToLeft) }
    }

    public var columnCount: Int {
        rows.map { $0.cells.reduce(0) { $0 + max(1, $1.columnSpan) } }.max() ?? 0
    }
}

public struct WordTableRow: Sendable, Hashable, Codable {
    public var cells: [WordTableCell]
    /// Header rows repeat at the top of each page.
    public var isHeader: Bool
    public var height: Double?
    public var isExactHeight: Bool
    public var cantSplit: Bool

    public init(
        cells: [WordTableCell] = [],
        isHeader: Bool = false,
        height: Double? = nil,
        isExactHeight: Bool = false,
        cantSplit: Bool = false
    ) {
        self.cells = cells
        self.isHeader = isHeader
        self.height = height
        self.isExactHeight = isExactHeight
        self.cantSplit = cantSplit
    }
}

public enum WordVerticalMerge: String, Sendable, Hashable, Codable {
    /// First cell of a vertically merged range.
    case restart
    /// Covered by the `restart` cell above; its content should not be rendered.
    case `continue`
}

public struct WordTableCell: Sendable, Hashable, Codable {
    public var blocks: [WordBlock]
    public var columnSpan: Int
    public var verticalMerge: WordVerticalMerge?
    public var backgroundColor: String?
    public var borders: WordBorders?
    public var padding: WordCellPadding?
    public var verticalAlignment: WordVerticalAlignment?
    public var textDirection: WordTextDirection?

    private enum CodingKeys: String, CodingKey {
        case blocks
        case columnSpan
        case verticalMerge
        case backgroundColor
        case borders
        case padding
        case verticalAlignment
        case textDirection
    }

    public init(
        blocks: [WordBlock] = [],
        columnSpan: Int = 1,
        verticalMerge: WordVerticalMerge? = nil,
        backgroundColor: String? = nil,
        borders: WordBorders? = nil,
        padding: WordCellPadding? = nil,
        verticalAlignment: WordVerticalAlignment? = nil,
        textDirection: WordTextDirection? = nil
    ) {
        self.blocks = blocks
        self.columnSpan = columnSpan
        self.verticalMerge = verticalMerge
        self.backgroundColor = backgroundColor
        self.borders = borders
        self.padding = padding
        self.verticalAlignment = verticalAlignment
        self.textDirection = textDirection
    }

    public init(_ text: String) {
        self.init(blocks: [.paragraph(text)])
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.blocks = try container.decodeIfPresent([WordBlock].self, forKey: .blocks) ?? []
        self.columnSpan = max(1, try container.decodeIfPresent(Int.self, forKey: .columnSpan) ?? 1)
        self.verticalMerge = try container.decodeIfPresent(WordVerticalMerge.self, forKey: .verticalMerge)
        self.backgroundColor = try container.decodeIfPresent(String.self, forKey: .backgroundColor)
        self.borders = try container.decodeIfPresent(WordBorders.self, forKey: .borders)
        self.padding = try container.decodeIfPresent(WordCellPadding.self, forKey: .padding)
        self.verticalAlignment = try container.decodeIfPresent(WordVerticalAlignment.self, forKey: .verticalAlignment)
        self.textDirection = try container.decodeIfPresent(WordTextDirection.self, forKey: .textDirection)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(blocks, forKey: .blocks)
        if columnSpan != 1 { try container.encode(columnSpan, forKey: .columnSpan) }
        try container.encodeIfPresent(verticalMerge, forKey: .verticalMerge)
        try container.encodeIfPresent(backgroundColor, forKey: .backgroundColor)
        try container.encodeIfPresent(borders, forKey: .borders)
        try container.encodeIfPresent(padding, forKey: .padding)
        try container.encodeIfPresent(verticalAlignment, forKey: .verticalAlignment)
        try container.encodeIfPresent(textDirection, forKey: .textDirection)
    }

    public var paragraphs: [WordParagraph] {
        blocks.compactMap { block in
            if case .paragraph(let para) = block { return para }
            return nil
        }
    }

    public var tables: [WordTable] {
        blocks.compactMap { block in
            if case .table(let tbl) = block { return tbl }
            return nil
        }
    }
}

// MARK: - Page Geometry

public struct WordMargins: Sendable, Hashable, Codable {
    public var top: Double
    public var left: Double
    public var bottom: Double
    public var right: Double
    /// Distance from the page top to the header.
    public var header: Double
    /// Distance from the page bottom to the footer.
    public var footer: Double
    /// Binding gutter margin in points.
    public var gutter: Double

    private enum CodingKeys: String, CodingKey {
        case top, left, bottom, right, header, footer, gutter
    }

    public init(
        top: Double = 72, left: Double = 72, bottom: Double = 72, right: Double = 72,
        header: Double = 36, footer: Double = 36, gutter: Double = 0
    ) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
        self.header = header
        self.footer = footer
        self.gutter = gutter
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.top = try container.decode(Double.self, forKey: .top)
        self.left = try container.decode(Double.self, forKey: .left)
        self.bottom = try container.decode(Double.self, forKey: .bottom)
        self.right = try container.decode(Double.self, forKey: .right)
        self.header = try container.decode(Double.self, forKey: .header)
        self.footer = try container.decode(Double.self, forKey: .footer)
        self.gutter = try container.decodeIfPresent(Double.self, forKey: .gutter) ?? 0
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(top, forKey: .top)
        try container.encode(left, forKey: .left)
        try container.encode(bottom, forKey: .bottom)
        try container.encode(right, forKey: .right)
        try container.encode(header, forKey: .header)
        try container.encode(footer, forKey: .footer)
        if gutter != 0 { try container.encode(gutter, forKey: .gutter) }
    }
}

public struct WordPageSetup: Sendable, Hashable, Codable {
    public var width: Double
    public var height: Double
    public var margins: WordMargins

    public init(width: Double, height: Double, margins: WordMargins = WordMargins()) {
        self.width = width
        self.height = height
        self.margins = margins
    }

    public static let letter = WordPageSetup(width: 612, height: 792)
    public static let letterLandscape = WordPageSetup(width: 792, height: 612)
    public static let a4 = WordPageSetup(width: 595.3, height: 841.9)
    public static let a4Landscape = WordPageSetup(width: 841.9, height: 595.3)

    public var isLandscape: Bool { width > height }
    /// Width available to body text.
    public var textWidth: Double { max(0, width - margins.left - margins.right - margins.gutter) }
}

// MARK: - Resolved Style Sheet & Collector Helpers

struct WordResolvedStyle: Sendable, Hashable {
    var styleID: String
    var styleType: String = "paragraph"
    var name: String?
    var basedOn: String?
    var outlineLevel: Int?
    var fontName: String?
    var eastAsianFontName: String?
    var fontSize: Double?
    var bold: Bool?
    var italic: Bool?
    var underline: Bool?
    var underlineStyle: WordUnderlineStyle?
    var underlineColor: String?
    var strikethrough: Bool?
    var doubleStrikethrough: Bool?
    var smallCaps: Bool?
    var allCaps: Bool?
    var color: String?
    var highlightColor: String?
    var characterSpacing: Double?
    var verticalPosition: WordVerticalPosition?
    var isRightToLeft: Bool?
    var alignment: WordAlignment?
    var spacingBefore: Double?
    var spacingAfter: Double?
    var lineSpacing: Double?
    var lineSpacingRule: WordLineSpacingRule?
    var indentLeft: Double?
    var indentRight: Double?
    var firstLineIndent: Double?
    var keepNext: Bool?
    var keepLines: Bool?
    var pageBreakBefore: Bool?
    var shadingColor: String?
    var borders: WordBorders?
}

struct WordResolvedStyleSheet: Sendable, Hashable {
    var defaultFontName: String?
    var defaultEastAsianFontName: String?
    var defaultFontSize: Double?
    var defaultSpacingAfter: Double?
    var defaultLineSpacing: Double?
    var defaultLineSpacingRule: WordLineSpacingRule?
    var stylesByID: [String: WordResolvedStyle] = [:]

    func inheritedStyle(for paragraphStyle: WordParagraphStyle) -> WordResolvedStyle? {
        switch paragraphStyle {
        case .normal:
            return stylesByID["Normal"]
                ?? stylesByID.values.first { $0.styleType == "paragraph" && $0.name?.lowercased() == "normal" }
        case .title:
            return stylesByID["Title"]
                ?? stylesByID.values.first { $0.styleType == "paragraph" && $0.name?.lowercased() == "title" }
        case .heading(let lvl):
            return stylesByID["Heading\(lvl)"]
                ?? stylesByID.values.first { $0.styleType == "paragraph" && $0.name?.lowercased() == "heading \(lvl)" }
        case .custom(let id):
            return stylesByID[id]
        }
    }

    func styleChain(startingAt styleID: String?) -> [WordResolvedStyle] {
        guard let start = styleID else { return [] }
        var chain: [WordResolvedStyle] = []
        var visited: Set<String> = []
        var cursor: String? = start
        while let id = cursor, visited.insert(id).inserted, let def = stylesByID[id] {
            chain.append(def)
            cursor = def.basedOn
        }
        return chain.reversed()
    }
}

enum WordRevisionCollector {
    static func collect(in blocks: [WordBlock], sectionIndex: Int, into list: inout [WordRevisionSummary]) {
        for (pIdx, block) in blocks.enumerated() {
            switch block {
            case .pageBreak, .preserved:
                break
            case .paragraph(let para):
                collectInlines(para.content, sectionIndex: sectionIndex, paragraphIndex: pIdx, into: &list)
            case .table(let tbl):
                for row in tbl.rows {
                    for cell in row.cells {
                        collect(in: cell.blocks, sectionIndex: sectionIndex, into: &list)
                    }
                }
            }
        }
    }

    private static func collectInlines(
        _ inlines: [WordInline],
        sectionIndex: Int,
        paragraphIndex: Int,
        into list: inout [WordRevisionSummary]
    ) {
        for item in inlines {
            if case .revision(let rev) = item {
                let text = WordInline.plainText(of: rev.content)
                list.append(WordRevisionSummary(
                    id: rev.id,
                    type: rev.type,
                    author: rev.author,
                    date: rev.date,
                    text: text,
                    sectionIndex: sectionIndex,
                    paragraphIndex: paragraphIndex
                ))
                collectInlines(rev.content, sectionIndex: sectionIndex, paragraphIndex: paragraphIndex, into: &list)
            }
        }
    }
}

enum WordContentControlCollector {
    static func collect(in blocks: [WordBlock], into list: inout [WordContentControlSummary]) {
        for block in blocks {
            switch block {
            case .pageBreak, .preserved:
                break
            case .paragraph(let para):
                if let info = para.contentControl {
                    list.append(WordContentControlSummary(
                        id: info.id, alias: info.alias, tag: info.tag, kind: info.kind, textValue: para.plainText
                    ))
                }
                var idx = 0
                while idx < para.content.count {
                    if case .text(let run) = para.content[idx], let info = run.contentControl {
                        var combined = run.text
                        var next = idx + 1
                        while next < para.content.count,
                              case .text(let nextRun) = para.content[next],
                              nextRun.contentControl == info {
                            combined += nextRun.text
                            next += 1
                        }
                        list.append(WordContentControlSummary(
                            id: info.id, alias: info.alias, tag: info.tag, kind: info.kind, textValue: combined
                        ))
                        idx = next
                    } else {
                        idx += 1
                    }
                }
            case .table(let tbl):
                if let info = tbl.contentControl {
                    let text = tbl.rows.flatMap(\.cells).flatMap(\.blocks).compactMap { blk -> String? in
                        if case .paragraph(let p) = blk { return p.plainText }
                        return nil
                    }.joined(separator: " ")
                    list.append(WordContentControlSummary(
                        id: info.id, alias: info.alias, tag: info.tag, kind: info.kind, textValue: text
                    ))
                }
                for row in tbl.rows {
                    for cell in row.cells {
                        collect(in: cell.blocks, into: &list)
                    }
                }
            }
        }
    }
}
