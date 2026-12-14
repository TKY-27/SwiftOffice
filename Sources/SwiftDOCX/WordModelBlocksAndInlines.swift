import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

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

    public static func listItem(
        _ text: String,
        kind: WordListKind = .bullet,
        level: Int = 0,
        restart: Bool = false
    ) -> WordBlock {
        .paragraph(WordParagraph(text, list: WordListItem(kind: kind, level: level, restart: restart)))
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
    /// When `true`, emits `<w:lvlOverride><w:startOverride>` to restart numbering at `startAt` (default `1`).
    public var restart: Bool
    /// Custom starting number when `restart == true`.
    public var startAt: Int?

    private enum CodingKeys: String, CodingKey {
        case kind, level, numberingID, restart, startAt
    }

    public init(
        kind: WordListKind = .bullet,
        level: Int = 0,
        numberingID: Int? = nil,
        restart: Bool = false,
        startAt: Int? = nil
    ) {
        self.kind = kind
        self.level = level
        self.numberingID = numberingID
        self.restart = restart
        self.startAt = startAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = try container.decode(WordListKind.self, forKey: .kind)
        self.level = try container.decodeIfPresent(Int.self, forKey: .level) ?? 0
        self.numberingID = try container.decodeIfPresent(Int.self, forKey: .numberingID)
        self.restart = try container.decodeIfPresent(Bool.self, forKey: .restart) ?? false
        self.startAt = try container.decodeIfPresent(Int.self, forKey: .startAt)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(level, forKey: .level)
        try container.encodeIfPresent(numberingID, forKey: .numberingID)
        if restart { try container.encode(true, forKey: .restart) }
        try container.encodeIfPresent(startAt, forKey: .startAt)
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
    /// Comment IDs active across this paragraph even when the paragraph has no text runs.
    public var commentIDs: [Int]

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
        case commentIDs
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
        isRightToLeft: Bool = false,
        commentIDs: [Int] = []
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
        self.commentIDs = commentIDs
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
        self.commentIDs = try container.decodeIfPresent([Int].self, forKey: .commentIDs) ?? []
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
        if !commentIDs.isEmpty { try container.encode(commentIDs, forKey: .commentIDs) }
    }

    /// Accepted plain text of the paragraph with tabs as "\t" and line breaks as "\n"; images and deletions are omitted.
    public var plainText: String {
        WordInline.plainText(of: content)
    }
}
