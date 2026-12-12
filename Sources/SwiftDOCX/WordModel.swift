import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// Measurements in this model are typographic points (1/72 inch). Colors are 6-digit RGB hex
// strings without "#" (for example "1F4E79").

/// A Word (.docx) document: body blocks, one page setup, and an optional default header and footer.
public struct WordDocument: Sendable, Hashable, Codable {
    public var blocks: [WordBlock]
    public var pageSetup: WordPageSetup
    public var header: [WordBlock]?
    public var footer: [WordBlock]?

    /// Original package bytes when the document was imported. Export reuses its unrelated parts
    /// (styles, theme, settings, comments, custom XML, ...) and returns it untouched when the
    /// model has not been edited.
    var sourcePackage: Data?
    var substitutions: [WordSubstitution] = []

    // The original ZIP can contain deleted text, comments and unrelated attachments.
    private enum CodingKeys: CodingKey {
        case blocks, pageSetup, header, footer
    }

    public init(
        blocks: [WordBlock] = [],
        pageSetup: WordPageSetup = .letter,
        header: [WordBlock]? = nil,
        footer: [WordBlock]? = nil
    ) {
        self.blocks = blocks
        self.pageSetup = pageSetup
        self.header = header
        self.footer = footer
    }
}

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
    /// Line spacing as a multiple of single spacing (1.0, 1.15, 2.0, ...).
    public var lineSpacing: Double?
    public var indentLeft: Double?
    /// Positive values indent the first line; negative values create a hanging indent.
    public var firstLineIndent: Double?

    public init(
        content: [WordInline] = [],
        style: WordParagraphStyle = .normal,
        alignment: WordAlignment? = nil,
        list: WordListItem? = nil,
        spacingBefore: Double? = nil,
        spacingAfter: Double? = nil,
        lineSpacing: Double? = nil,
        indentLeft: Double? = nil,
        firstLineIndent: Double? = nil
    ) {
        self.content = content
        self.style = style
        self.alignment = alignment
        self.list = list
        self.spacingBefore = spacingBefore
        self.spacingAfter = spacingAfter
        self.lineSpacing = lineSpacing
        self.indentLeft = indentLeft
        self.firstLineIndent = firstLineIndent
    }

    public init(_ text: String, style: WordParagraphStyle = .normal, list: WordListItem? = nil) {
        self.init(content: text.isEmpty ? [] : [.text(WordRun(text))], style: style, list: list)
    }

    /// Text of the paragraph with tabs as "\t" and line breaks as "\n"; images are omitted.
    public var plainText: String {
        content.reduce(into: "") { result, inline in
            switch inline {
            case .text(let run): result += run.text
            case .tab: result += "\t"
            case .lineBreak, .pageBreak: result += "\n"
            case .image: break
            }
        }
    }
}

/// Inline paragraph content.
public enum WordInline: Sendable, Hashable, Codable {
    case text(WordRun)
    case image(WordImage)
    case tab
    case lineBreak
    case pageBreak
}

public struct WordRun: Sendable, Hashable, Codable {
    public var text: String
    public var format: WordRunFormat
    /// Hyperlink target: an absolute URL, or "#bookmark" for an internal anchor.
    public var link: String?

    public init(_ text: String, format: WordRunFormat = WordRunFormat(), link: String? = nil) {
        self.text = text
        self.format = format
        self.link = link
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
    public var fontSize: Double?
    public var color: String?
    public var highlightColor: String?
    public var verticalPosition: WordVerticalPosition

    public init(
        bold: Bool = false,
        italic: Bool = false,
        underline: Bool = false,
        strikethrough: Bool = false,
        fontName: String? = nil,
        fontSize: Double? = nil,
        color: String? = nil,
        highlightColor: String? = nil,
        verticalPosition: WordVerticalPosition = .baseline
    ) {
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.strikethrough = strikethrough
        self.fontName = fontName
        self.fontSize = fontSize
        self.color = color
        self.highlightColor = highlightColor
        self.verticalPosition = verticalPosition
    }
}

/// An inline picture. `width`/`height` are the displayed size in points.
public struct WordImage: Sendable, Hashable, Codable {
    public var asset: ImageAsset
    public var width: Double
    public var height: Double
    public var altText: String?

    public init(asset: ImageAsset, width: Double, height: Double, altText: String? = nil) {
        self.asset = asset
        self.width = width
        self.height = height
        self.altText = altText
    }

    /// Sizes the image from its pixel dimensions at 96 DPI, scaled down to `maxWidth` points.
    public init(
        asset: ImageAsset,
        maxWidth: Double = 468,
        altText: String? = nil,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) {
        let metadata = try asset.inspectMetadata(limits: limits)
        var width = Double(metadata.pixelWidth) * 0.75
        var height = Double(metadata.pixelHeight) * 0.75
        if width > maxWidth, width > 0 {
            height *= maxWidth / width
            width = maxWidth
        }
        self.init(asset: asset, width: width, height: height, altText: altText)
    }
}

public struct WordTable: Sendable, Hashable, Codable {
    public var rows: [WordTableRow]
    /// Grid column widths in points; empty means "split the text width evenly".
    public var columnWidths: [Double]
    public var hasBorders: Bool

    public init(rows: [WordTableRow] = [], columnWidths: [Double] = [], hasBorders: Bool = true) {
        self.rows = rows
        self.columnWidths = columnWidths
        self.hasBorders = hasBorders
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

    public init(cells: [WordTableCell] = [], isHeader: Bool = false) {
        self.cells = cells
        self.isHeader = isHeader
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

    public init(
        blocks: [WordBlock] = [],
        columnSpan: Int = 1,
        verticalMerge: WordVerticalMerge? = nil,
        backgroundColor: String? = nil
    ) {
        self.blocks = blocks
        self.columnSpan = columnSpan
        self.verticalMerge = verticalMerge
        self.backgroundColor = backgroundColor
    }

    public init(_ text: String) {
        self.init(blocks: [.paragraph(text)])
    }
}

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
    public static let a4 = WordPageSetup(width: 595.3, height: 841.9)

    public var isLandscape: Bool { width > height }
    /// Width available to body text.
    public var textWidth: Double { max(0, width - margins.left - margins.right) }
}
