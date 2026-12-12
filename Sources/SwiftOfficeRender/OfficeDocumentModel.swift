#if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
import CoreGraphics
#endif

import Foundation

/// Common interface for strongly typed document models. Use pages() once and
/// retain the result while navigating a document with flow-based layout.
public protocol OfficeDocumentModel: Sendable {
    func pages() throws -> OfficePages
    func export(_ format: OfficeExportFormat) throws -> Data
}

extension OfficeDocumentModel {
    public func page(at index: Int) throws -> OfficePage {
        try pages().page(at: index)
    }

    /// Export one visual file per page. Semantic formats apply to the whole model.
    @discardableResult
    public func exportPages(_ format: OfficeExportFormat, to directory: URL) throws -> [URL] {
        try pages().exportPages(format, to: directory)
    }

    #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
    public func renderPage(at index: Int, scale: Double = 2) throws -> CGImage {
        try page(at: index).render(scale: scale)
    }

    public func thumbnail(at index: Int, maxPixelSize: Int = 320) throws -> CGImage {
        try page(at: index).thumbnail(maxPixelSize: maxPixelSize)
    }
    #endif
}

/// Documents whose logical content can flow onto more than one page.
public protocol PaginatedDocument: OfficeDocumentModel, Encodable {
    func renderedPages() throws -> [OfficePage]
    func extractPlainText() throws -> String
    func extractMarkdown() throws -> String
    func html() throws -> String
}

extension PaginatedDocument {
    public func pages() throws -> OfficePages {
        try OfficePages(renderedPages())
    }

    /// HTML, Markdown, text and JSON use the document model directly, without pagination.
    public func export(_ format: OfficeExportFormat) throws -> Data {
        switch format {
        case .plainText: return Data(try extractPlainText().utf8)
        case .markdown: return Data(try extractMarkdown().utf8)
        case .html: return Data(try html().utf8)
        case .json:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return try encoder.encode(self)
        default: return try pages().export(format)
        }
    }
}
