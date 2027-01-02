import SwiftOfficeCore
import Foundation

/// Horizontal alignment. Leading is left and trailing is right, also in right-to-left paragraphs.
public enum OfficeTextAlignment: String, Sendable, Hashable, Codable, CaseIterable {
    case leading = "l"
    case center = "ctr"
    case trailing = "r"
    case justified = "just"
    /// Like `justified`, but also stretches the last line and spaces out the characters.
    case distributed = "dist"
}

/// Where text stands in a shape that is higher than the text.
public enum VerticalTextAnchor: String, Sendable, Hashable, Codable, CaseIterable {
    case top = "t"
    case middle = "ctr"
    case bottom = "b"
}

/// Direction of the text in a shape.
public enum TextDirection: String, Sendable, Hashable, Codable, CaseIterable {
    case horizontal = "horz"
    /// The whole text is turned 90 degrees clockwise.
    case rotate90 = "vert"
    /// The whole text is turned 90 degrees counterclockwise.
    case rotate270 = "vert270"
    /// Lines run from top to bottom and follow from right to left. East Asian characters stay upright.
    case eastAsianVertical = "eaVert"
    /// Upright letters below each other.
    case stacked = "wordArtVert"
}

/// What happens when text does not fit its shape.
public enum TextAutofit: Sendable, Hashable, Codable {
    /// The text runs over the edge.
    case none
    /// The text gets smaller. The percentages are those that the application last calculated: 100 and 0 mean full size,
    /// and Office recalculates them when the text is edited.
    case shrinkText(fontScalePercent: Int = 100, lineSpaceReductionPercent: Int = 0)
    /// Office makes the shape higher when the text is edited. Saving does not change the frame.
    case resizeShapeToFitText
}

/// Bullet or number in front of a paragraph.
public enum BulletStyle: Sendable, Hashable, Codable {
    /// As the slide layout says.
    case inherited
    case none
    /// The first character of the text is the bullet.
    case character(String, font: String? = nil)
    /// `scheme` is a name of the file format, such as `arabicPeriod` (1.), `alphaLcParenR` (a)) or `romanUcPeriod`
    /// (I.).
    case numbered(scheme: String = "arabicPeriod", startAt: Int = 1)

    public static let disc = BulletStyle.character("•", font: "Arial")
    public static let dash = BulletStyle.character("–")
}

/// Identifies a slide inside a presentation, for links and sections.
///
/// A generated ID is only valid in memory: after saving and opening, the slide has an ID such as `slide-256`.
public struct SlideID: Sendable, Hashable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    public var rawValue: String

    /// Spaces at the ends are removed. An empty text gives a new random ID.
    public init(_ rawValue: String = UUID().uuidString.lowercased()) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        self.rawValue = trimmed.isEmpty ? UUID().uuidString.lowercased() : trimmed
    }

    public init(stringLiteral value: String) {
        self.init(value)
    }

    public var description: String { rawValue }
}

/// Where a click leads during a slide show.
public enum OfficeHyperlink: Sendable, Hashable, Codable {
    /// An `http`, `https` or `mailto` address. `validate()` warns about others.
    case url(String, tooltip: String? = nil)
    /// A slide of the same presentation. The link is not saved when no slide has this ID.
    case slide(SlideID, tooltip: String? = nil)
    case nextSlide(tooltip: String? = nil)
    case previousSlide(tooltip: String? = nil)
    case firstSlide(tooltip: String? = nil)
    case lastSlide(tooltip: String? = nil)

    /// Also false for text that only differs in how its characters are encoded.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.url(let first, let tip), .url(let second, let otherTip)): first.isExactly(second) && tip.isExactly(otherTip)
        case (.slide(let first, let tip), .slide(let second, let otherTip)): first == second && tip.isExactly(otherTip)
        case (.nextSlide(let tip), .nextSlide(let otherTip)), (.previousSlide(let tip), .previousSlide(let otherTip)),
             (.firstSlide(let tip), .firstSlide(let otherTip)), (.lastSlide(let tip), .lastSlide(let otherTip)):
            tip.isExactly(otherTip)
        default: false
        }
    }
}

/// Text that PowerPoint keeps up to date.
public enum TextFieldKind: Sendable, Hashable, Codable {
    case slideNumber
    /// `format` is a name of the file format: `datetime1` to `datetime13`, or `datetimeFigureOut` for the usual date
    /// format.
    case date(format: String = "datetimeFigureOut")
    case footer
    case header

    package var ooxmlType: String {
        switch self {
        case .slideNumber: return "slidenum"
        case .date(let fmt): return fmt
        case .footer: return "ftr"
        case .header: return "hdr"
        }
    }
}

/// Character formatting for slide text. `nil` properties inherit from the placeholder, layout, and theme.
public struct TextStyle: Sendable, Hashable, Codable {
    /// In points. Written as 1 to 4,000.
    public var fontSize: Double?
    public var isBold: Bool?
    public var isItalic: Bool?
    public var isUnderlined: Bool?
    public var isStrikethrough: Bool?
    public var color: OfficeColor?
    /// Background color of the characters.
    public var highlightColor: OfficeColor?
    public var fonts: FontSet
    /// Language tag for spelling and fonts, such as `ja-JP`. `nil` takes `Presentation.defaultLanguage`.
    public var language: String?
    /// Extra space between characters in points. Negative values move them closer.
    public var characterSpacing: Double?
    /// Raises (above 0) or lowers (below 0) the text, in percent of the font size. Office uses 30 for superscript and
    /// -25 for subscript.
    public var baselineOffsetPercent: Double?
    /// Sets numbers upright in vertical East Asian text.
    public var isKumimoji: Bool
    /// `w:rtl`: the run goes from right to left with its spaces and signs.
    package var isRightToLeft: Bool?
    /// Embedding level (UAX #9) that the text has in its paragraph; lines cut out of the paragraph keep it.
    package var bidiLevel: UInt8?
    /// `w:w`: how wide characters are drawn, relative to their font.
    package var characterScale: Double?

    public init(
        fontSize: Double? = nil,
        isBold: Bool? = nil,
        isItalic: Bool? = nil,
        isUnderlined: Bool? = nil,
        isStrikethrough: Bool? = nil,
        color: OfficeColor? = nil,
        highlightColor: OfficeColor? = nil,
        fonts: FontSet = FontSet(),
        language: String? = nil,
        characterSpacing: Double? = nil,
        baselineOffsetPercent: Double? = nil,
        isKumimoji: Bool = false
    ) {
        self.fontSize = fontSize
        self.isBold = isBold
        self.isItalic = isItalic
        self.isUnderlined = isUnderlined
        self.isStrikethrough = isStrikethrough
        self.color = color
        self.highlightColor = highlightColor
        self.fonts = fonts
        self.language = language
        self.characterSpacing = characterSpacing
        self.baselineOffsetPercent = baselineOffsetPercent
        self.isKumimoji = isKumimoji
    }

    /// `size` is in points. `font` applies to Latin and East Asian text.
    public static func system(
        size: Double,
        isBold: Bool = false,
        isItalic: Bool = false,
        color: OfficeColor? = nil,
        font: String? = nil
    ) -> TextStyle {
        TextStyle(
            fontSize: size,
            isBold: isBold ? true : nil,
            isItalic: isItalic ? true : nil,
            color: color,
            fonts: font.map { FontSet(latin: $0, eastAsian: $0) } ?? FontSet()
        )
    }

    public static let title = TextStyle(fontSize: 36, isBold: true, color: .scheme(.text1))
    public static let subtitle = TextStyle(fontSize: 20, color: .scheme(.text2))
    public static let heading = TextStyle(fontSize: 24, isBold: true, color: .scheme(.text1))
    public static let body = TextStyle(fontSize: 18, color: .scheme(.text1))
    public static let caption = TextStyle(fontSize: 13, color: .scheme(.text2))
    public static let code = TextStyle(fontSize: 14, fonts: FontSet(latin: "Menlo"))
}

/// Alignment, bullets and spacing of a paragraph.
public struct ParagraphStyle: Sendable, Hashable, Codable {
    public var alignment: OfficeTextAlignment?
    /// From 0 to 8, where 0 is the outermost level.
    public var indentLevel: Int
    public var bullet: BulletStyle {
        didSet {
            guard bullet != oldValue, var changed = look else { return }
            // Saving gives a new bullet its usual place and look.
            switch bullet {
            case .character, .numbered: (changed.margin, changed.indent) = (Double(indentLevel) * 27 + 18, -18)
            case .none, .inherited: (changed.margin, changed.indent) = (nil, nil)
            }
            (changed.bulletColor, changed.bulletSize, changed.bulletFont) = (nil, nil, nil)
            look = changed
        }
    }
    /// 1 is single and 1.5 is one and a half line spacing. `nil` is inherited.
    public var lineSpacingMultiple: Double?
    public var spacingBefore: Double?
    public var spacingAfter: Double?
    public var isRightToLeft: Bool {
        get { statedDirection ?? false }
        set { statedDirection = newValue }
    }
    /// `nil` where a file leaves the direction to the styles around the paragraph.
    package var statedDirection: Bool?
    /// `nil` for a paragraph that does not come from a file.
    package var look: ParagraphLook? {
        get { fileLook.value }
        set { fileLook.value = newValue }
    }
    private var fileLook = FromFile<ParagraphLook?>(value: nil)

    private enum CodingKeys: String, CodingKey {
        case alignment, indentLevel, bullet, lineSpacingMultiple, spacingBefore, spacingAfter
        case statedDirection = "isRightToLeft"
    }

    public init(
        alignment: OfficeTextAlignment? = nil,
        indentLevel: Int = 0,
        bullet: BulletStyle = .inherited,
        lineSpacingMultiple: Double? = nil,
        spacingBefore: Double? = nil,
        spacingAfter: Double? = nil,
        isRightToLeft: Bool = false
    ) {
        self.alignment = alignment
        self.indentLevel = min(max(indentLevel, 0), 8)
        self.bullet = bullet
        self.lineSpacingMultiple = lineSpacingMultiple
        self.spacingBefore = spacingBefore
        self.spacingAfter = spacingAfter
        statedDirection = isRightToLeft ? true : nil
    }
}

/// A piece of text with one style.
public struct TextRun: Sendable, Hashable, Codable {
    /// Text, a line break inside the paragraph, or a field.
    public enum Content: Sendable, Hashable, Codable {
        case text(String)
        case lineBreak
        /// `displayText` is shown until the application updates it. `id` is a GUID in braces.
        case field(TextFieldKind, id: String, displayText: String)

        /// Also false for text that only differs in how its characters are encoded.
        public static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.text(let first), .text(let second)): first.isExactly(second)
            case (.lineBreak, .lineBreak): true
            case (.field(let kind, let id, let text), .field(let otherKind, let otherID, let otherText)):
                kind == otherKind && id == otherID && text.isExactly(otherText)
            default: false
            }
        }
    }

    public var content: Content
    public var style: TextStyle
    public var hyperlink: OfficeHyperlink?

    public init(content: Content, style: TextStyle = TextStyle(), hyperlink: OfficeHyperlink? = nil) {
        self.content = content
        self.style = style
        self.hyperlink = hyperlink
    }

    public init(_ text: String, style: TextStyle = TextStyle(), hyperlink: OfficeHyperlink? = nil) {
        self.content = .text(text)
        self.style = style
        self.hyperlink = hyperlink
    }

    public static let lineBreak = TextRun(content: .lineBreak)

    /// A field such as the slide number. `displayText` is what applications show that do not update it.
    public static func field(
        _ kind: TextFieldKind,
        id: String = "{CF27C6D7-9666-7C43-ADF2-B63D97DB3ABE}",
        displayText: String = "‹#›",
        style: TextStyle = TextStyle()
    ) -> TextRun {
        TextRun(content: .field(kind, id: id, displayText: displayText), style: style)
    }

    /// The text, `"\n"` for a line break, or the display text of a field.
    public var plainText: String {
        switch content {
        case .text(let s): return s
        case .lineBreak: return "\n"
        case .field(_, _, let display): return display
        }
    }

    /// `plainText` with the signs that a font such as Wingdings shows instead of its letters.
    package var shownText: String { SymbolFont.text(plainText, font: style.fonts.latin, symbols: style.fonts.symbol) }
}

/// A paragraph made of runs.
public struct TextParagraph: Sendable, Hashable, Codable, ExpressibleByStringLiteral {
    public var runs: [TextRun]
    public var style: ParagraphStyle
    /// Style for text that someone adds at the end. It also sets the height of an empty paragraph.
    public var endParagraphStyle: TextStyle?

    public init(
        runs: [TextRun],
        style: ParagraphStyle = ParagraphStyle(),
        endParagraphStyle: TextStyle? = nil
    ) {
        self.runs = runs
        self.style = style
        self.endParagraphStyle = endParagraphStyle
    }

    /// A paragraph in one style. Line breaks in `text` stay inside the paragraph.
    public init(
        _ text: String,
        style: TextStyle = TextStyle(),
        alignment: OfficeTextAlignment? = nil,
        bullet: BulletStyle = .inherited,
        indentLevel: Int = 0,
        hyperlink: OfficeHyperlink? = nil
    ) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var built: [TextRun] = []
        for (idx, line) in lines.enumerated() {
            if idx > 0 {
                built.append(.lineBreak)
            }
            if !line.isEmpty {
                built.append(TextRun(line, style: style, hyperlink: hyperlink))
            }
        }
        self.runs = built
        self.style = ParagraphStyle(alignment: alignment, indentLevel: indentLevel, bullet: bullet)
        self.endParagraphStyle = style
    }

    public init(stringLiteral value: String) {
        self.init(value)
    }

    public var plainText: String {
        runs.map(\.shownText).joined()
    }
}

/// The text of a shape, text box or table cell. It always has at least one paragraph.
public struct TextBody: Sendable, Hashable, Codable, ExpressibleByStringLiteral {
    public var paragraphs: [TextParagraph]
    /// Space between the edge of the shape and the text.
    public var insets: OfficeInsets
    public var verticalAnchor: VerticalTextAnchor
    /// If `false`, lines end only at paragraph ends and line breaks.
    public var wrapsText: Bool
    public var autofit: TextAutofit
    public var direction: TextDirection
    /// From 1 to 16.
    public var columnCount: Int
    public var columnSpacing: Length
    /// `a:lstStyle`: formats of the paragraph levels in this text only. They are not part of exported JSON.
    package var listStyle: SwiftOfficeCore.XMLElement?
    /// `a:fontRef`: what the style of the shape says about text that nothing else formats.
    package var shapeStyle: TextStyle?
    /// The text says nothing about `autofit`, so a placeholder takes it from its layout.
    package var inheritsAutofit = false
    /// `spcFirstLastPara`: whether the space above the first and below the last paragraph counts too.
    package var spacesEnds: Bool?

    private enum CodingKeys: String, CodingKey {
        case paragraphs, insets, verticalAnchor, wrapsText, autofit, direction, columnCount, columnSpacing
    }

    public init(
        paragraphs: [TextParagraph],
        insets: OfficeInsets = .defaultText,
        verticalAnchor: VerticalTextAnchor = .top,
        wrapsText: Bool = true,
        autofit: TextAutofit = .none,
        direction: TextDirection = .horizontal,
        columnCount: Int = 1,
        columnSpacing: Length = .zero
    ) {
        self.paragraphs = paragraphs.isEmpty ? [TextParagraph(runs: [])] : paragraphs
        self.insets = insets
        self.verticalAnchor = verticalAnchor
        self.wrapsText = wrapsText
        self.autofit = autofit
        self.direction = direction
        self.columnCount = min(max(columnCount, 1), 16)
        self.columnSpacing = max(.zero, columnSpacing)
    }

    /// One paragraph for each line of `text`, all in one style and without bullets.
    public init(
        _ text: String,
        style: TextStyle = TextStyle(),
        alignment: OfficeTextAlignment? = nil,
        verticalAnchor: VerticalTextAnchor = .top,
        insets: OfficeInsets = .defaultText,
        autofit: TextAutofit = .none,
        direction: TextDirection = .horizontal
    ) {
        // "\r\n" is a single character. Most bodies are one line, which needs no scan by characters.
        let lines = text.utf8.contains { $0 == 0x0A || $0 == 0x0D }
            ? text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }.map(String.init)
            : [text]
        let paragraphs = lines.map { line in
            TextParagraph(line, style: style, alignment: alignment, bullet: .none)
        }
        self.init(
            paragraphs: paragraphs,
            insets: insets,
            verticalAnchor: verticalAnchor,
            autofit: autofit,
            direction: direction
        )
    }

    public init(stringLiteral value: String) {
        self.init(value)
    }

    /// One paragraph with a bullet for each item.
    public static func bullets(
        _ items: [String],
        style: TextStyle = .body,
        bullet: BulletStyle = .disc
    ) -> TextBody {
        let paragraphs = items.map { item in
            TextParagraph(item, style: style, bullet: bullet)
        }
        return TextBody(paragraphs: paragraphs)
    }

    /// The paragraphs, joined by line breaks.
    public var plainText: String {
        paragraphs.map(\.plainText).joined(separator: "\n")
    }
}
