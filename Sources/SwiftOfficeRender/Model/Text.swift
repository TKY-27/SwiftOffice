import SwiftOfficeCore
import Foundation

public enum TextAlignment: String, Sendable, Hashable, Codable, CaseIterable {
    case leading = "l"
    case center = "ctr"
    case trailing = "r"
    case justified = "just"
    case distributed = "dist"
}

public enum VerticalTextAnchor: String, Sendable, Hashable, Codable, CaseIterable {
    case top = "t"
    case middle = "ctr"
    case bottom = "b"
}

public enum TextDirection: String, Sendable, Hashable, Codable, CaseIterable {
    case horizontal = "horz"
    case rotate90 = "vert"
    case rotate270 = "vert270"
    case eastAsianVertical = "eaVert"
    case stacked = "wordArtVert"
}

public enum TextAutofit: Sendable, Hashable, Codable {
    case none
    /// Normal autofit (`a:normAutofit`); scale and reduction in whole percentages (e.g. 100 and 0).
    case shrinkText(fontScalePercent: Int = 100, lineSpaceReductionPercent: Int = 0)
    /// Shape autofit (`a:spAutoFit`).
    case resizeShapeToFitText
}

public enum BulletStyle: Sendable, Hashable, Codable {
    case inherited
    case none
    case character(String, font: String? = nil)
    case numbered(scheme: String = "arabicPeriod", startAt: Int = 1)

    public static let disc = BulletStyle.character("•", font: "Arial")
    public static let dash = BulletStyle.character("–")
}

public struct SlideID: Sendable, Hashable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    public var rawValue: String

    public init(_ rawValue: String = UUID().uuidString.lowercased()) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        self.rawValue = trimmed.isEmpty ? UUID().uuidString.lowercased() : trimmed
    }

    public init(stringLiteral value: String) {
        self.init(value)
    }

    public var description: String { rawValue }
}

public enum SlideHyperlink: Sendable, Hashable, Codable {
    case url(String, tooltip: String? = nil)
    case slide(SlideID, tooltip: String? = nil)
    case nextSlide(tooltip: String? = nil)
    case previousSlide(tooltip: String? = nil)
    case firstSlide(tooltip: String? = nil)
    case lastSlide(tooltip: String? = nil)
}

public enum TextFieldKind: Sendable, Hashable, Codable {
    case slideNumber
    case date(format: String = "datetimeFigureOut")
    case footer
    case header

    public var ooxmlType: String {
        switch self {
        case .slideNumber: return "slidenum"
        case .date(let fmt): return fmt
        case .footer: return "ftr"
        case .header: return "hdr"
        }
    }
}

public struct TextStyle: Sendable, Hashable, Codable {
    public var fontSize: Double?
    public var isBold: Bool?
    public var isItalic: Bool?
    public var isUnderlined: Bool?
    public var isStrikethrough: Bool?
    public var color: SlideColor?
    public var highlight: SlideColor?
    public var fonts: FontSet
    public var language: String?
    public var characterSpacingPoints: Double?
    public var baselineOffsetPercent: Double?
    public var isKumimoji: Bool

    public init(
        fontSize: Double? = nil,
        isBold: Bool? = nil,
        isItalic: Bool? = nil,
        isUnderlined: Bool? = nil,
        isStrikethrough: Bool? = nil,
        color: SlideColor? = nil,
        highlight: SlideColor? = nil,
        fonts: FontSet = FontSet(),
        language: String? = nil,
        characterSpacingPoints: Double? = nil,
        baselineOffsetPercent: Double? = nil,
        isKumimoji: Bool = false
    ) {
        self.fontSize = fontSize
        self.isBold = isBold
        self.isItalic = isItalic
        self.isUnderlined = isUnderlined
        self.isStrikethrough = isStrikethrough
        self.color = color
        self.highlight = highlight
        self.fonts = fonts
        self.language = language
        self.characterSpacingPoints = characterSpacingPoints
        self.baselineOffsetPercent = baselineOffsetPercent
        self.isKumimoji = isKumimoji
    }

    public static func system(
        size: Double,
        bold: Bool = false,
        italic: Bool = false,
        color: SlideColor? = nil,
        font: String? = nil
    ) -> TextStyle {
        TextStyle(
            fontSize: size,
            isBold: bold ? true : nil,
            isItalic: italic ? true : nil,
            color: color,
            fonts: font.map { FontSet(latin: $0, eastAsian: $0) } ?? FontSet()
        )
    }

    public static let title = TextStyle(fontSize: 36, isBold: true, color: .scheme(.tx1))
    public static let subtitle = TextStyle(fontSize: 20, color: .scheme(.tx2))
    public static let heading = TextStyle(fontSize: 24, isBold: true, color: .scheme(.tx1))
    public static let body = TextStyle(fontSize: 18, color: .scheme(.tx1))
    public static let caption = TextStyle(fontSize: 13, color: .scheme(.tx2))
    public static let code = TextStyle(fontSize: 14, fonts: FontSet(latin: "Menlo"))
}

public struct ParagraphStyle: Sendable, Hashable, Codable {
    public var alignment: TextAlignment?
    public var indentLevel: Int
    public var bullet: BulletStyle
    public var lineSpacingMultiple: Double?
    public var spaceBeforePoints: Double?
    public var spaceAfterPoints: Double?
    public var isRightToLeft: Bool

    public init(
        alignment: TextAlignment? = nil,
        indentLevel: Int = 0,
        bullet: BulletStyle = .inherited,
        lineSpacingMultiple: Double? = nil,
        spaceBeforePoints: Double? = nil,
        spaceAfterPoints: Double? = nil,
        isRightToLeft: Bool = false
    ) {
        self.alignment = alignment
        self.indentLevel = min(max(indentLevel, 0), 8)
        self.bullet = bullet
        self.lineSpacingMultiple = lineSpacingMultiple
        self.spaceBeforePoints = spaceBeforePoints
        self.spaceAfterPoints = spaceAfterPoints
        self.isRightToLeft = isRightToLeft
    }
}

public struct TextRun: Sendable, Hashable, Codable {
    public enum Content: Sendable, Hashable, Codable {
        case text(String)
        case lineBreak
        case field(TextFieldKind, id: String, displayText: String)
    }

    public var content: Content
    public var style: TextStyle
    public var hyperlink: SlideHyperlink?

    public init(content: Content, style: TextStyle = TextStyle(), hyperlink: SlideHyperlink? = nil) {
        self.content = content
        self.style = style
        self.hyperlink = hyperlink
    }

    public init(_ text: String, style: TextStyle = TextStyle(), hyperlink: SlideHyperlink? = nil) {
        self.content = .text(text)
        self.style = style
        self.hyperlink = hyperlink
    }

    public static let lineBreak = TextRun(content: .lineBreak)

    public static func field(
        _ kind: TextFieldKind,
        id: String = "{CF27C6D7-9666-7C43-ADF2-B63D97DB3ABE}",
        displayText: String = "‹#›",
        style: TextStyle = TextStyle()
    ) -> TextRun {
        TextRun(content: .field(kind, id: id, displayText: displayText), style: style)
    }

    public var plainText: String {
        switch content {
        case .text(let s): return s
        case .lineBreak: return "\n"
        case .field(_, _, let display): return display
        }
    }
}

public struct TextParagraph: Sendable, Hashable, Codable, ExpressibleByStringLiteral {
    public var runs: [TextRun]
    public var style: ParagraphStyle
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

    public init(
        _ text: String,
        style: TextStyle = TextStyle(),
        alignment: TextAlignment? = nil,
        bullet: BulletStyle = .inherited,
        indentLevel: Int = 0,
        hyperlink: SlideHyperlink? = nil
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
        runs.map(\.plainText).joined()
    }
}

public struct TextBody: Sendable, Hashable, Codable, ExpressibleByStringLiteral {
    public var paragraphs: [TextParagraph]
    public var insets: SlideInsets
    public var verticalAnchor: VerticalTextAnchor
    public var wrapsText: Bool
    public var autofit: TextAutofit
    public var direction: TextDirection
    public var columnCount: Int
    public var columnSpacing: Length

    public init(
        paragraphs: [TextParagraph],
        insets: SlideInsets = .defaultText,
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

    public init(
        _ text: String,
        style: TextStyle = TextStyle(),
        alignment: TextAlignment? = nil,
        verticalAnchor: VerticalTextAnchor = .top,
        insets: SlideInsets = .defaultText,
        autofit: TextAutofit = .none,
        direction: TextDirection = .horizontal
    ) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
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

    public var plainText: String {
        paragraphs.map(\.plainText).joined(separator: "\n")
    }
}
