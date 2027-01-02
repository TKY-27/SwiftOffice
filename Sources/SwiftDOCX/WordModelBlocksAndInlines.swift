import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Revisions and Content Controls

/// Operation recorded by a Word tracked change.
public enum WordRevisionType: String, Sendable, Hashable, Codable {
    case insertion
    case deletion
}

/// Tracked text: inserted text is part of the document, deleted text is not.
public struct WordInlineRevision: Sendable, Hashable, Codable {
    /// 0 lets a save choose a number. So does a number that is taken.
    public var id: Int
    public var type: WordRevisionType
    public var author: String
    /// `nil` if there is none, or one that cannot be read; setting `nil` removes both.
    public var date: Date? {
        get { timestamp?.date }
        set { if newValue == nil || newValue != date { timestamp = newValue.map(WordTimestamp.init) } }
    }
    public var content: [WordInline]
    var timestamp: WordTimestamp?

    private enum CodingKeys: String, CodingKey {
        case id, type, author, content
        case timestamp = "date"
    }

    public init(id: Int = 0, type: WordRevisionType, author: String = "", date: Date? = nil, content: [WordInline]) {
        self.id = id
        self.type = type
        self.author = author
        self.timestamp = date.map(WordTimestamp.init)
        self.content = content
    }

    public init(from decoder: any Decoder) throws {
        try decoder.checkNesting()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(Int.self, forKey: .id)
        self.type = try container.decode(WordRevisionType.self, forKey: .type)
        self.author = try container.decode(String.self, forKey: .author)
        self.content = try container.decode([WordInline].self, forKey: .content)
        self.timestamp = try container.decodeIfPresent(WordTimestamp.self, forKey: .timestamp)
    }

    /// Also false for text that only differs in how its characters are encoded.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.id == rhs.id, lhs.type == rhs.type, lhs.author.isExactly(rhs.author), lhs.content == rhs.content else { return false }
        return lhs.timestamp == rhs.timestamp
    }
}

extension Decoder {
    /// Tables, shapes and tracked changes can contain themselves. Decoding them takes about 1.6 KB of stack for each level
    /// of the path, and a background thread has 512 KB. A save refuses documents that are nested about as deep.
    func checkNesting() throws {
        guard codingPath.count <= 200 else {
            throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "The document is nested too deeply"))
        }
    }
}

/// A tracked change found by `WordDocument.revisions`. Indices start at 0.
public struct WordRevisionSummary: Sendable, Hashable, Codable, Identifiable {
    public let id: Int
    public let type: WordRevisionType
    public let author: String
    public var date: Date? { timestamp?.date }
    public let text: String
    public let sectionIndex: Int
    public let paragraphIndex: Int
    let timestamp: WordTimestamp?

    private enum CodingKeys: String, CodingKey {
        case id, type, author, text, sectionIndex, paragraphIndex
        case timestamp = "date"
    }
}

public enum WordContentControlKind: Sendable, Hashable, Codable {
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
    public var kind: WordContentControlKind
    var source = WordOpaque<WordContentControlSource>()

    private enum CodingKeys: String, CodingKey {
        case id, alias, tag, kind
    }

    public init(id: Int = 0, alias: String? = nil, tag: String? = nil, kind: WordContentControlKind = .richText) {
        self.id = id
        self.alias = alias
        self.tag = tag
        self.kind = kind
    }

    /// Also false for text that only differs in how its characters are encoded.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.id == rhs.id, lhs.alias.isExactly(rhs.alias), lhs.tag.isExactly(rhs.tag), lhs.kind == rhs.kind else { return false }
        return lhs.source == rhs.source
    }
}

/// A content control found by `WordDocument.contentControls`.
public struct WordContentControlSummary: Sendable, Hashable, Codable, Identifiable {
    public let id: Int
    public let alias: String?
    public let tag: String?
    public let kind: WordContentControlKind
    public let textValue: String
}

// MARK: - Borders, Tab Stops, Padding and Formatting Enums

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

/// One line of a border. Lengths are points.
public struct WordBorder: Sendable, Hashable, Codable {
    public var style: WordBorderStyle
    public var width: Double
    /// `nil` is black on white.
    public var color: OfficeColor?
    /// Distance from the text.
    public var space: Double

    public init(style: WordBorderStyle = .single, width: Double = 0.5, color: OfficeColor? = nil, space: Double = 0) {
        self.style = style
        self.width = width
        self.color = color
        self.space = space
    }
}

/// The lines around a paragraph, page, table or cell. `nil` leaves a line to the style.
public struct WordBorders: Sendable, Hashable, Codable {
    public var top: WordBorder?
    public var bottom: WordBorder?
    public var left: WordBorder?
    public var right: WordBorder?
    /// Between the rows of a table.
    public var insideHorizontal: WordBorder?
    /// Between the columns of a table.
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

    /// The same line everywhere, also inside a table.
    public static func all(_ border: WordBorder) -> WordBorders {
        WordBorders(
            top: border, bottom: border, left: border, right: border,
            insideHorizontal: border, insideVertical: border
        )
    }

    /// The same line on the four sides.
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

/// A tab stop. Its position counts in points from the left margin.
public struct WordTabStop: Sendable, Hashable, Codable {
    public var position: Double
    public var alignment: WordTabStopAlignment
    public var leader: WordTabLeader

    public init(position: Double, alignment: WordTabStopAlignment = .left, leader: WordTabLeader = .none) {
        self.position = position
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

    /// Word's cell margins where neither the table nor its style sets any (`w:tblCellMar`).
    static let wordDefault = WordCellPadding(top: 0, bottom: 0, left: 5.4, right: 5.4)
}

public enum WordUnderlineStyle: String, Sendable, Hashable, Codable, CaseIterable {
    case none
    case single
    case words
    case double
    case thick
    case dotted
    case dashed = "dash"
    case dotDash
    case dotDotDash
    case wave
}

// MARK: - Blocks and Paragraphs

/// A body-level block.
///
/// New cases can appear in minor versions, so write a `default` branch.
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
        restartsNumbering: Bool = false
    ) -> WordBlock {
        .paragraph(WordParagraph(text, list: WordListItem(kind: kind, level: level, restartsNumbering: restartsNumbering)))
    }

    /// Keeps range markers found next to this block in the source; page breaks and opaque blocks drop them.
    mutating func attachSourceMarkers(
        leading: [SwiftOfficeCore.XMLElement] = [],
        trailing: [SwiftOfficeCore.XMLElement] = []
    ) {
        switch self {
        case .paragraph(var paragraph):
            paragraph.source.value = paragraph.source.value?.adding(leading: leading, trailing: trailing)
            self = .paragraph(paragraph)
        case .table(var table):
            table.source.value = table.source.value?.adding(leading: leading, trailing: trailing)
            self = .table(table)
        case .pageBreak, .preserved:
            break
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
    case left, center, right
    case justified = "justify"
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
    public var restartsNumbering: Bool
    /// Custom starting number when `restartsNumbering == true`.
    public var startAt: Int?

    private enum CodingKeys: String, CodingKey {
        case kind, level, numberingID, restartsNumbering, startAt
    }

    public init(
        kind: WordListKind = .bullet,
        level: Int = 0,
        numberingID: Int? = nil,
        restartsNumbering: Bool = false,
        startAt: Int? = nil
    ) {
        self.kind = kind
        self.level = level
        self.numberingID = numberingID
        self.restartsNumbering = restartsNumbering
        self.startAt = startAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = try container.decode(WordListKind.self, forKey: .kind)
        self.level = try container.decodeIfPresent(Int.self, forKey: .level) ?? 0
        self.numberingID = try container.decodeIfPresent(Int.self, forKey: .numberingID)
        self.restartsNumbering = try container.decodeIfPresent(Bool.self, forKey: .restartsNumbering) ?? false
        self.startAt = try container.decodeIfPresent(Int.self, forKey: .startAt)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(level, forKey: .level)
        try container.encodeIfPresent(numberingID, forKey: .numberingID)
        if restartsNumbering { try container.encode(true, forKey: .restartsNumbering) }
        try container.encodeIfPresent(startAt, forKey: .startAt)
    }
}

/// A paragraph. A property that is `nil` comes from the paragraph style. For a switch such as `keepsWithNext`, `false`
/// turns off what the style turns on.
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
    public var shadingColor: OfficeColor?
    public var borders: WordBorders?
    public var tabStops: [WordTabStop]
    /// Names of the bookmarks on this paragraph. Word allows 40 characters, so saving shortens longer names, also in links to them.
    public var bookmarks: [String]
    public var contentControl: WordContentControlInfo?
    /// Comment IDs active across this paragraph even when the paragraph has no text runs.
    public var commentIDs: [Int]
    var readComments = WordOpaque<WordReadComments>()
    public var keepsWithNext: Bool?
    public var keepsLinesTogether: Bool?
    /// Avoid a single line of this paragraph at either end of a page.
    public var hasWidowControl: Bool?
    /// Suppress spacing on this side of a gap between paragraphs of the same style.
    public var hasContextualSpacing: Bool?
    package var clearedTabStops: [Double] = []
    package var clearsShading = false
    public var startsNewPage: Bool?
    public var isRightToLeft: Bool?
    /// The imported `w:p`, written back while the paragraph is unedited.
    var source = WordOpaque<WordSource<WordParagraph>>()
    /// What the layout made this paragraph from. Small, because what nests on the stack has many copies of paragraphs.
    enum LayoutOrigin {
        case tableOfContents
        case endnote(Int32)
    }

    var layoutOrigin = WordOpaque<LayoutOrigin>()
    var isTOCEntry: Bool { if case .tableOfContents = layoutOrigin.value { true } else { false } }
    /// How the imported file formats the mark at the end, which gives an empty paragraph its height.
    var mark = WordOpaque<WordBoxed<WordRunFormat>>()

    /// The imported `w:pPr` children, including those the model does not represent.
    package var preservedParagraphProperties: [SwiftOfficeCore.XMLElement] {
        source.value?.properties("pPr") ?? []
    }

    /// `w:pStyle` as imported, while `style` still says what it was read as.
    var sourceStyleID: String? {
        guard let source = source.value, source.original.style == style else { return nil }
        return source.firstChild("pPr")?.firstChild(localName: "pStyle")?.attribute(localName: "val")
    }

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
        case keepsWithNext
        case keepsLinesTogether
        case hasWidowControl, hasContextualSpacing, clearedTabStops, clearsShading
        case startsNewPage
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
        keepsWithNext: Bool? = nil,
        keepsLinesTogether: Bool? = nil,
        hasWidowControl: Bool? = nil,
        hasContextualSpacing: Bool? = nil,
        startsNewPage: Bool? = nil,
        shadingColor: OfficeColor? = nil,
        borders: WordBorders? = nil,
        tabStops: [WordTabStop] = [],
        bookmarkName: String? = nil,
        contentControl: WordContentControlInfo? = nil,
        bookmarks: [String] = [],
        isRightToLeft: Bool? = nil,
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
        self.keepsWithNext = keepsWithNext
        self.keepsLinesTogether = keepsLinesTogether
        self.hasWidowControl = hasWidowControl
        self.hasContextualSpacing = hasContextualSpacing
        self.startsNewPage = startsNewPage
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
        self.keepsWithNext = try container.decodeIfPresent(Bool.self, forKey: .keepsWithNext)
        self.keepsLinesTogether = try container.decodeIfPresent(Bool.self, forKey: .keepsLinesTogether)
        hasWidowControl = try container.decodeIfPresent(Bool.self, forKey: .hasWidowControl)
        hasContextualSpacing = try container.decodeIfPresent(Bool.self, forKey: .hasContextualSpacing)
        clearedTabStops = try container.decodeIfPresent([Double].self, forKey: .clearedTabStops) ?? []
        clearsShading = try container.decodeIfPresent(Bool.self, forKey: .clearsShading) ?? false
        self.startsNewPage = try container.decodeIfPresent(Bool.self, forKey: .startsNewPage)
        self.shadingColor = try container.decodeIfPresent(OfficeColor.self, forKey: .shadingColor)
        self.borders = try container.decodeIfPresent(WordBorders.self, forKey: .borders)
        self.tabStops = try container.decodeIfPresent([WordTabStop].self, forKey: .tabStops) ?? []
        var decodedBookmarks = try container.decodeIfPresent([String].self, forKey: .bookmarks) ?? []
        if let single = try container.decodeIfPresent(String.self, forKey: .bookmarkName),
           !single.isEmpty, !decodedBookmarks.contains(single) {
            decodedBookmarks.insert(single, at: 0)
        }
        self.bookmarks = decodedBookmarks
        self.contentControl = try container.decodeIfPresent(WordContentControlInfo.self, forKey: .contentControl)
        self.isRightToLeft = try container.decodeIfPresent(Bool.self, forKey: .isRightToLeft)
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
        try container.encodeIfPresent(keepsWithNext, forKey: .keepsWithNext)
        try container.encodeIfPresent(keepsLinesTogether, forKey: .keepsLinesTogether)
        try container.encodeIfPresent(hasWidowControl, forKey: .hasWidowControl)
        try container.encodeIfPresent(hasContextualSpacing, forKey: .hasContextualSpacing)
        if !clearedTabStops.isEmpty { try container.encode(clearedTabStops, forKey: .clearedTabStops) }
        if clearsShading { try container.encode(true, forKey: .clearsShading) }
        try container.encodeIfPresent(startsNewPage, forKey: .startsNewPage)
        try container.encodeIfPresent(shadingColor, forKey: .shadingColor)
        try container.encodeIfPresent(borders, forKey: .borders)
        if !tabStops.isEmpty { try container.encode(tabStops, forKey: .tabStops) }
        if bookmarks.count == 1 {
            try container.encode(bookmarks[0], forKey: .bookmarkName)
        } else if bookmarks.count > 1 {
            try container.encode(bookmarks, forKey: .bookmarks)
        }
        try container.encodeIfPresent(contentControl, forKey: .contentControl)
        try container.encodeIfPresent(isRightToLeft, forKey: .isRightToLeft)
        if !commentIDs.isEmpty { try container.encode(commentIDs, forKey: .commentIDs) }
    }

    /// Accepted plain text of the paragraph with tabs as "\t" and line breaks as "\n"; images and deletions are omitted.
    public var plainText: String {
        WordInline.plainText(of: content)
    }
}
