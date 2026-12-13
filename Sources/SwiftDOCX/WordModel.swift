import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// Measurements in this model are typographic points (1/72 inch). Colors are 6-digit RGB hex
// strings without "#" (for example "1F4E79").

/// A Word (.docx) document supporting multi-section page setups, headers/footers, notes,
/// comments, tracked revisions, fields, Ruby annotations, DrawingML shapes/charts, and properties.
public struct WordDocument: Sendable, Hashable, Codable {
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
    public var additionalSections: [WordSection]
    public var footnotes: [WordNote]
    public var endnotes: [WordNote]
    public var comments: [WordComment]
    public var properties: DocumentProperties

    /// Original package bytes when the document was imported. Export reuses its unrelated parts
    /// (styles, theme, settings, custom XML, ...) and returns it untouched when unedited.
    var sourcePackage: Data?
    var substitutions: [WordSubstitution] = []
    var resolvedStyles = WordResolvedStyleSheet()

    private enum CodingKeys: String, CodingKey {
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
        properties: DocumentProperties = DocumentProperties()
    ) {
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
        properties: DocumentProperties = DocumentProperties()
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
            properties: properties
        )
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
        self.differentFirstPage = try container.decodeIfPresent(Bool.self, forKey: .differentFirstPage) ?? false
        self.evenAndOddHeaders = try container.decodeIfPresent(Bool.self, forKey: .evenAndOddHeaders) ?? false
        self.columnCount = max(1, try container.decodeIfPresent(Int.self, forKey: .columnCount) ?? 1)
        self.columnSpacing = max(0, try container.decodeIfPresent(Double.self, forKey: .columnSpacing) ?? 36)
        self.pageNumberStart = try container.decodeIfPresent(Int.self, forKey: .pageNumberStart)
        self.additionalSections = try container.decodeIfPresent([WordSection].self, forKey: .additionalSections) ?? []
        self.footnotes = try container.decodeIfPresent([WordNote].self, forKey: .footnotes) ?? []
        self.endnotes = try container.decodeIfPresent([WordNote].self, forKey: .endnotes) ?? []
        self.comments = try container.decodeIfPresent([WordComment].self, forKey: .comments) ?? []
        self.properties = try container.decodeIfPresent(DocumentProperties.self, forKey: .properties) ?? DocumentProperties()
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
        if differentFirstPage { try container.encode(true, forKey: .differentFirstPage) }
        if evenAndOddHeaders { try container.encode(true, forKey: .evenAndOddHeaders) }
        if columnCount != 1 { try container.encode(columnCount, forKey: .columnCount) }
        if columnSpacing != 36 { try container.encode(columnSpacing, forKey: .columnSpacing) }
        try container.encodeIfPresent(pageNumberStart, forKey: .pageNumberStart)
        if !additionalSections.isEmpty { try container.encode(additionalSections, forKey: .additionalSections) }
        if !footnotes.isEmpty { try container.encode(footnotes, forKey: .footnotes) }
        if !endnotes.isEmpty { try container.encode(endnotes, forKey: .endnotes) }
        if !comments.isEmpty { try container.encode(comments, forKey: .comments) }
        if !properties.isEmpty { try container.encode(properties, forKey: .properties) }
    }

    /// Unified multi-section view of the document. Section 0 mirrors top-level `blocks`/`pageSetup`/`header`/`footer`.
    public var sections: [WordSection] {
        get {
            let primary = WordSection(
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
                pageNumberStart: pageNumberStart
            )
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
            additionalSections = Array(newValue.dropFirst())
        }
    }

    /// All body blocks across every section in reading order.
    public var allBlocks: [WordBlock] {
        if additionalSections.isEmpty { return blocks }
        return blocks + additionalSections.flatMap(\.blocks)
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
        pageNumberStart: Int? = nil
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
        case .pageBreak:
            return .pageBreak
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
    public var bookmarkName: String?
    public var contentControl: WordContentControlInfo?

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
        contentControl: WordContentControlInfo? = nil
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
        self.bookmarkName = bookmarkName
        self.contentControl = contentControl
    }

    public init(_ text: String, style: WordParagraphStyle = .normal, list: WordListItem? = nil) {
        self.init(content: text.isEmpty ? [] : [.text(WordRun(text))], style: style, list: list)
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
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = (fmt?.isEmpty == false) ? fmt : "yyyy-MM-dd"
            return formatter.string(from: evaluationDate)
        case .toc:
            return cachedResult ?? ""
        case .custom:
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

    public init(_ chart: SlideChart, width: Double = 432, height: Double = 252, altText: String? = nil) {
        self.chart = chart
        self.width = width
        self.height = height
        self.altText = altText
    }
}

/// Inline paragraph content.
public indirect enum WordInline: Sendable, Hashable, Codable {
    case text(WordRun)
    case image(WordImage)
    case tab
    case lineBreak
    case pageBreak
    case field(WordField)
    case ruby(WordRuby)
    case footnoteReference(Int)
    case endnoteReference(Int)
    case commentReference(Int)
    case revision(WordInlineRevision)
    case shape(WordShape)
    case chart(WordChart)

    static func plainText(of content: [WordInline]) -> String {
        content.reduce(into: "") { result, inline in
            switch inline {
            case .text(let run):
                result += run.text
            case .tab:
                result += "\t"
            case .lineBreak, .pageBreak:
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

/// Direct run formatting. `nil` means "inherited from the paragraph style".
public struct WordRunFormat: Sendable, Hashable, Codable {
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
        characterSpacing: Double? = nil
    ) {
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
    }
}

/// An inline or floating picture. `width`/`height` are the displayed size in points.
public struct WordImage: Sendable, Hashable, Codable {
    public var asset: ImageAsset
    public var width: Double
    public var height: Double
    public var altText: String?
    public var placement: WordImagePlacement

    public init(
        asset: ImageAsset,
        width: Double,
        height: Double,
        altText: String? = nil,
        placement: WordImagePlacement = .inline
    ) {
        self.asset = asset
        self.width = width
        self.height = height
        self.altText = altText
        self.placement = placement
    }

    /// Sizes the image from its pixel dimensions at 96 DPI, scaled down to `maxWidth` points.
    public init(
        asset: ImageAsset,
        maxWidth: Double = 468,
        altText: String? = nil,
        placement: WordImagePlacement = .inline,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) {
        let metadata = try asset.inspectMetadata(limits: limits)
        var width = Double(metadata.pixelWidth) * 0.75
        var height = Double(metadata.pixelHeight) * 0.75
        if width > maxWidth, width > 0 {
            height *= maxWidth / width
            width = maxWidth
        }
        self.init(asset: asset, width: width, height: height, altText: altText, placement: placement)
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

    public init(
        rows: [WordTableRow] = [],
        columnWidths: [Double] = [],
        hasBorders: Bool = true,
        borders: WordBorders? = nil,
        cellPadding: WordCellPadding? = nil,
        alignment: WordAlignment? = nil,
        styleID: String? = nil,
        contentControl: WordContentControlInfo? = nil
    ) {
        self.rows = rows
        self.columnWidths = columnWidths
        self.hasBorders = hasBorders
        self.borders = borders
        self.cellPadding = cellPadding
        self.alignment = alignment
        self.styleID = styleID
        self.contentControl = contentControl
    }

    /// Builds a plain-text table; the first row becomes a repeating header row when `header` is true.
    public init(_ cells: [[String]], header: Bool = true) {
        self.init(rows: cells.enumerated().map { index, row in
            WordTableRow(cells: row.map { WordTableCell($0) }, isHeader: header && index == 0)
        })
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

    public init(
        blocks: [WordBlock] = [],
        columnSpan: Int = 1,
        verticalMerge: WordVerticalMerge? = nil,
        backgroundColor: String? = nil,
        borders: WordBorders? = nil,
        padding: WordCellPadding? = nil,
        verticalAlignment: WordVerticalAlignment? = nil
    ) {
        self.blocks = blocks
        self.columnSpan = columnSpan
        self.verticalMerge = verticalMerge
        self.backgroundColor = backgroundColor
        self.borders = borders
        self.padding = padding
        self.verticalAlignment = verticalAlignment
    }

    public init(_ text: String) {
        self.init(blocks: [.paragraph(text)])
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

    public init(
        top: Double = 72, left: Double = 72, bottom: Double = 72, right: Double = 72,
        header: Double = 36, footer: Double = 36
    ) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
        self.header = header
        self.footer = footer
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
    public var textWidth: Double { max(0, width - margins.left - margins.right) }
}

// MARK: - Resolved Style Sheet & Collector Helpers

struct WordResolvedStyle: Sendable, Hashable {
    var styleID: String
    var name: String?
    var basedOn: String?
    var fontName: String?
    var eastAsianFontName: String?
    var fontSize: Double?
    var bold: Bool?
    var italic: Bool?
    var underline: Bool?
    var strikethrough: Bool?
    var color: String?
    var alignment: WordAlignment?
    var spacingBefore: Double?
    var spacingAfter: Double?
    var lineSpacing: Double?
    var indentLeft: Double?
    var firstLineIndent: Double?
}

struct WordResolvedStyleSheet: Sendable, Hashable {
    var defaultFontName: String?
    var defaultEastAsianFontName: String?
    var defaultFontSize: Double?
    var defaultSpacingAfter: Double?
    var defaultLineSpacing: Double?
    var stylesByID: [String: WordResolvedStyle] = [:]

    func inheritedStyle(for paragraphStyle: WordParagraphStyle) -> WordResolvedStyle? {
        switch paragraphStyle {
        case .normal:
            return stylesByID["Normal"] ?? stylesByID.values.first { $0.name?.lowercased() == "normal" }
        case .title:
            return stylesByID["Title"] ?? stylesByID.values.first { $0.name?.lowercased() == "title" }
        case .heading(let lvl):
            return stylesByID["Heading\(lvl)"]
                ?? stylesByID.values.first { $0.name?.lowercased() == "heading \(lvl)" }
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
            case .pageBreak:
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
                let text = rev.content.reduce(into: "") { acc, child in
                    if case .text(let r) = child { acc += r.text }
                }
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
            case .pageBreak:
                break
            case .paragraph(let para):
                if let info = para.contentControl {
                    list.append(WordContentControlSummary(
                        id: info.id, alias: info.alias, tag: info.tag, kind: info.kind, textValue: para.plainText
                    ))
                }
                for inline in para.content {
                    if case .text(let run) = inline, let info = run.contentControl {
                        list.append(WordContentControlSummary(
                            id: info.id, alias: info.alias, tag: info.tag, kind: info.kind, textValue: run.text
                        ))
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
