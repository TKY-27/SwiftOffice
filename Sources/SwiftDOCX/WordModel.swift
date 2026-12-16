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
    var canSurgicallyPatchSource = true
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
                    if seen.insert(img.asset).inserted { assets.append(img.asset) }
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

    public mutating func acceptAllRevisions() {
        applyRevisionResolution(accept: true)
    }

    public func acceptingAllRevisions() -> WordDocument {
        var copy = self
        copy.acceptAllRevisions()
        return copy
    }

    public mutating func rejectAllRevisions() {
        applyRevisionResolution(accept: false)
    }

    public func rejectingAllRevisions() -> WordDocument {
        var copy = self
        copy.rejectAllRevisions()
        return copy
    }

    private mutating func applyRevisionResolution(accept: Bool) {
        var updated = sections
        for idx in updated.indices {
            updated[idx].acceptRevisions(accept: accept)
        }
        sections = updated
        for idx in footnotes.indices {
            footnotes[idx].blocks = footnotes[idx].blocks.map { $0.resolvingRevisions(accept: accept) }
        }
        for idx in endnotes.indices {
            endnotes[idx].blocks = endnotes[idx].blocks.map { $0.resolvingRevisions(accept: accept) }
        }
        for idx in comments.indices {
            comments[idx].blocks = comments[idx].blocks.map { $0.resolvingRevisions(accept: accept) }
        }
        substitutions.removeAll()
        expectedPostSubstitutionSnapshot = nil
        canSurgicallyPatchSource = false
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

    /// Schema-valid `wml.xsd` `ST_TextDirection` value (`lrBt` is normalized to `btLr`).
    public var ooxmlValue: String {
        switch self {
        case .leftToRightBottomToTop:
            return "btLr"
        default:
            return rawValue
        }
    }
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

    public init(id: Int, text: String) {
        self.init(id: id, blocks: [.paragraph(text)])
    }

    public var plainText: String {
        WordPlainText.blocks(blocks)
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

    public init(id: Int, author: String, initials: String? = nil, date: String? = nil, text: String) {
        self.init(id: id, author: author, initials: initials, date: date, blocks: [.paragraph(text)])
    }

    public var plainText: String {
        WordPlainText.blocks(blocks)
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
    public var nodes: [OMMLNode]
    var preservedElement: WordPreservedElement?

    private enum CodingKeys: String, CodingKey {
        case text
        case isDisplay
        case nodes
    }

    public init(_ text: String, isDisplay: Bool = false) {
        self.text = text
        self.isDisplay = isDisplay
        self.nodes = text.isEmpty ? [] : [.run(text)]
        self.preservedElement = nil
    }

    /// Parses a LaTeX math expression into a structured 19-construct OMML tree.
    public init(latex: String, isDisplay: Bool = false) {
        let parsed = OMMLLaTeXParser.parse(latex)
        self.nodes = parsed
        self.text = parsed.isEmpty ? latex : OMMLSerializer.plainText(parsed)
        self.isDisplay = isDisplay
        self.preservedElement = nil
    }

    /// Creates a math expression directly from an `OMMLNode` tree.
    public init(nodes: [OMMLNode], isDisplay: Bool = false) {
        self.nodes = nodes
        self.text = OMMLSerializer.plainText(nodes)
        self.isDisplay = isDisplay
        self.preservedElement = nil
    }

    init(_ text: String, isDisplay: Bool, nodes: [OMMLNode], preservedElement: WordPreservedElement?) {
        self.text = text
        self.isDisplay = isDisplay
        self.nodes = nodes
        self.preservedElement = preservedElement
    }

    public init(stringLiteral value: String) {
        self.init(value)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedText = try container.decode(String.self, forKey: .text)
        self.text = decodedText
        self.isDisplay = try container.decodeIfPresent(Bool.self, forKey: .isDisplay) ?? false
        if let decodedNodes = try container.decodeIfPresent([OMMLNode].self, forKey: .nodes) {
            self.nodes = decodedNodes
        } else {
            self.nodes = decodedText.isEmpty ? [] : [.run(decodedText)]
        }
        self.preservedElement = nil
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
        lhs.text == rhs.text && lhs.isDisplay == rhs.isDisplay && lhs.nodes == rhs.nodes
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(text)
        hasher.combine(isDisplay)
        hasher.combine(nodes)
    }
}
