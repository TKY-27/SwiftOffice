import Foundation

/// Output for one page or a whole document.
public enum OfficeExportFormat: Sendable, Equatable {
    case svg
    case html
    case markdown(includeNotes: Bool = false)
    case plainText(includeNotes: Bool = false)
    case json
    #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
    case pdf
    /// Pixels per point. A widescreen slide at scale 2 is 1920 × 1080.
    case png(scale: Double = 2)
    case jpeg(scale: Double = 2, quality: Double = 0.9)
    #endif

    public var fileExtension: String {
        switch self {
        case .svg: "svg"
        case .html: "html"
        case .markdown: "md"
        case .plainText: "txt"
        case .json: "json"
        #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
        case .pdf: "pdf"
        case .png: "png"
        case .jpeg: "jpg"
        #endif
        }
    }
}

public enum OfficeExportError: Error, Equatable, Sendable {
    case pageOutOfRange(Int)
    case emptyDocument
    case singlePageRequired
    case invalidPageSize
    case invalidImageSize
    case invalidQuality
    case sceneTooComplex
    case unsupportedFormat
    case encodingFailed
    case localDirectoryRequired
}
