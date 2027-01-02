import Foundation

/// File format for the export of a page or a whole document.
///
/// Text has functions of its own: `plainText(options:)` and `markdown()`. For JSON, pass a document to `JSONEncoder`.
public struct OfficeExportFormat: Sendable, Hashable {
    package enum Kind: Sendable, Hashable {
        case svg, html
        case pdf(PDFExportOptions)
        case png(scale: Double)
        case jpeg(scale: Double, quality: Double)
    }

    package let kind: Kind

    /// One page as vector graphics.
    public static let svg = Self(kind: .svg)
    /// A web page. Workbooks become tables, Word documents text, and presentations drawings.
    public static let html = Self(kind: .html)
    /// All pages with searchable text.
    public static let pdf = Self.pdf(PDFExportOptions())
    /// One page as a picture with 144 dpi.
    public static let png = Self.png()
    /// One page as a picture with 144 dpi and the quality 0.9.
    public static let jpeg = Self.jpeg()

    /// All pages as PDF/A, with tags for screen readers, or with a title and author of your choice.
    public static func pdf(_ options: PDFExportOptions) -> Self { Self(kind: .pdf(options)) }

    /// One page as a picture. `scale` is in pixels for each point: 1 gives 72 dpi, 2 gives 144 dpi. A widescreen slide
    /// at scale 2 is 1920 × 1080.
    public static func png(scale: Double = 2) -> Self { Self(kind: .png(scale: scale)) }

    /// One page as a picture. `scale` works as in `png(scale:)`, and `quality` is from 0 to 1.
    public static func jpeg(scale: Double = 2, quality: Double = 0.9) -> Self {
        Self(kind: .jpeg(scale: scale, quality: quality))
    }

    public var fileExtension: String {
        switch kind {
        case .svg: "svg"
        case .html: "html"
        case .pdf: "pdf"
        case .png: "png"
        case .jpeg: "jpg"
        }
    }
}

/// Additional document sections included by `plainText(options:)`. None are included by default; sections unsupported
/// by a format are ignored.
public struct PlainTextOptions: Sendable, Hashable {
    /// Notes of a presentation.
    public var includesSpeakerNotes: Bool
    /// Comments of a Word document, or notes of cells.
    public var includesComments: Bool
    /// Of a Word document, like everything below.
    public var includesHeadersAndFooters: Bool
    public var includesFootnotesAndEndnotes: Bool
    /// Text that tracked changes delete.
    public var includesDeletedText: Bool
    /// Bullets and numbers of lists.
    public var includesListMarkers: Bool
    /// Writes ruby text behind its base, as in 漢字(かんじ).
    public var showsRubyInParentheses: Bool
    /// Used by date fields without a saved result.
    public var evaluationDate: Date

    public init(
        includesSpeakerNotes: Bool = false,
        includesHeadersAndFooters: Bool = false,
        includesFootnotesAndEndnotes: Bool = false,
        includesComments: Bool = false,
        includesDeletedText: Bool = false,
        includesListMarkers: Bool = false,
        showsRubyInParentheses: Bool = false,
        evaluationDate: Date = Date()
    ) {
        self.includesSpeakerNotes = includesSpeakerNotes
        self.includesHeadersAndFooters = includesHeadersAndFooters
        self.includesFootnotesAndEndnotes = includesFootnotesAndEndnotes
        self.includesComments = includesComments
        self.includesDeletedText = includesDeletedText
        self.includesListMarkers = includesListMarkers
        self.showsRubyInParentheses = showsRubyInParentheses
        self.evaluationDate = evaluationDate
    }

    /// Everything that a reader can find in the document: speaker notes, headers, footers, footnotes, endnotes and comments.
    public static var everything: Self {
        Self(
            includesSpeakerNotes: true, includesHeadersAndFooters: true, includesFootnotesAndEndnotes: true, includesComments: true
        )
    }
}

extension OfficeHyperlink {
    var tooltip: String? {
        switch self {
        case .url(_, let tooltip), .slide(_, let tooltip), .nextSlide(let tooltip), .previousSlide(let tooltip),
             .firstSlide(let tooltip), .lastSlide(let tooltip): tooltip.flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    /// The page that a link leads to; `nil` for addresses and where the file has no such page.
    func target(from page: Int, of count: Int, slides: [SlideID: Int]) -> Int? {
        let target: Int? = switch self {
        case .url: nil
        case .slide(let id, _): slides[id]
        case .nextSlide: page + 1
        case .previousSlide: page - 1
        case .firstSlide: 0
        case .lastSlide: count - 1
        }
        return target.flatMap { (0..<count).contains($0) ? $0 : nil }
    }
}

/// The pages that an HTML file has around a drawing. Each stands in an element with the ID `page` and its number.
struct SVGPageLinks {
    let page: Int
    let count: Int
    let slides: [SlideID: Int]
}
