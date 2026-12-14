import Foundation
import SwiftOfficeCore

/// A fixed-layout page in points, shared by word processing, spreadsheets and presentations.
public struct OfficePage: Sendable, Hashable, Codable {
    public var size: SlideSize
    public var elements: [SlideElement]
    public var theme: Theme
    package var pageID: SlideID?

    private enum CodingKeys: String, CodingKey {
        case size, elements, theme
    }

    public init(size: SlideSize, elements: [SlideElement], theme: Theme = .office) {
        self.size = size
        self.elements = elements
        self.theme = theme
        self.pageID = nil
    }

    package init(size: SlideSize, elements: [SlideElement], theme: Theme = .office, pageID: SlideID?) {
        self.size = size
        self.elements = elements
        self.theme = theme
        self.pageID = pageID
    }

    public static func == (lhs: OfficePage, rhs: OfficePage) -> Bool {
        lhs.size == rhs.size && lhs.elements == rhs.elements && lhs.theme == rhs.theme
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(size)
        hasher.combine(elements)
        hasher.combine(theme)
    }

    func drawingElements() throws -> [SlideElement] {
        guard size.width > .zero, size.height > .zero else { throw OfficeExportError.invalidPageSize }
        let frame = SlideFrame(origin: .zero, size: size)
        let background = AutoShape(.rectangle, frame: frame, fill: .scheme(.bg1))
        return [.shape(background)] + (try VisualElements.expand(elements, theme: theme))
    }

    func svg(idPrefix: String) throws -> String {
        try SVGDrawing(theme: theme).render(drawingElements(), size: size, idPrefix: idPrefix)
    }

    public func export(_ format: OfficeExportFormat) throws -> Data {
        try OfficePages([self]).export(format)
    }

    /// Pure-Swift anti-aliased RGBA software rasterizer for Linux, Windows, WASI, and headless tests.
    public func softwareRasterize(scale: Double = 2.0) throws -> SoftwareCanvas {
        guard scale.isFinite, scale > 0 else { throw OfficeExportError.invalidImageSize }
        let elementsToDraw = try drawingElements()
        let pixelWidth = max(1, Int((size.width.points * scale).rounded()))
        let pixelHeight = max(1, Int((size.height.points * scale).rounded()))
        var canvas = try SoftwareCanvas(width: pixelWidth, height: pixelHeight, background: .white)
        canvas.scaleBy(x: scale, y: scale)
        SoftwarePagePainter(theme: theme).paint(elementsToDraw, into: &canvas)
        return canvas
    }

    /// Encodes this page to PNG using the pure-Swift `SoftwareCanvas` rasterizer.
    public func softwarePNGData(scale: Double = 2.0) throws -> Data {
        let canvas = try softwareRasterize(scale: scale)
        let dpi = 72.0 * scale
        return try canvas.exportPNG(dpiX: dpi, dpiY: dpi)
    }

    /// Encodes this page to baseline JPEG using the pure-Swift `SoftwareCanvas` rasterizer.
    public func softwareJPEGData(scale: Double = 2.0, quality: Double = 0.9) throws -> Data {
        guard (0...1).contains(quality) else { throw OfficeExportError.invalidQuality }
        let canvas = try softwareRasterize(scale: scale)
        let dpi = max(1, Int((72.0 * scale).rounded()))
        return try canvas.exportJPEG(quality: quality, dpiX: dpi, dpiY: dpi)
    }
}

/// An ordered, reusable page layout. Generate page images on demand.
public struct OfficePages: Sendable {
    public let count: Int
    private let provider: @Sendable (Int) throws -> OfficePage

    public init(_ pages: [OfficePage]) {
        count = pages.count
        provider = { pages[$0] }
    }

    package init(count: Int, provider: @escaping @Sendable (Int) throws -> OfficePage) {
        self.count = count
        self.provider = provider
    }

    public func page(at index: Int) throws -> OfficePage {
        guard (0..<count).contains(index) else { throw OfficeExportError.pageOutOfRange(index) }
        return try provider(index)
    }

    /// Export the visual layout. Use the original model for semantic text or JSON.
    public func export(_ format: OfficeExportFormat) throws -> Data {
        guard count > 0 else { throw OfficeExportError.emptyDocument }
        switch format {
        case .html:
            return try exportHTML()
        case .svg:
            guard count == 1 else { throw OfficeExportError.singlePageRequired }
            return Data(try page(at: 0).svg(idPrefix: "page1").utf8)
        case .pdf:
            return try exportPDF()
        case .png(let scale):
            return try exportPNG(scale: scale)
        case .jpeg(let scale, let quality):
            return try exportJPEG(scale: scale, quality: quality)
        case .markdown, .plainText, .json:
            throw OfficeExportError.unsupportedFormat
        }
    }

    private func exportHTML() throws -> Data {
        var html = """
        <!doctype html>
        <html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
        <title>Pages</title>
        <style>body{margin:0}svg{width:100%;height:auto;display:block}section{break-inside:avoid}section+section{break-before:page}</style>
        </head><body>
        """
        for idx in 0..<count {
            html += "<section aria-label=\"Page \(idx + 1)\">"
            html += try page(at: idx).svg(idPrefix: "page\(idx + 1)")
            html += "</section>"
        }
        return Data((html + "</body></html>").utf8)
    }

    private func exportPDF() throws -> Data {
        #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
        return try pdfData()
        #else
        let resolvedPages = try (0..<count).map { try page(at: $0) }
        return try PDFDrawing.render(resolvedPages)
        #endif
    }

    private func exportPNG(scale: Double) throws -> Data {
        guard count == 1 else { throw OfficeExportError.singlePageRequired }
        #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
        return try page(at: 0).imageData(format: .png(scale: scale))
        #else
        return try page(at: 0).softwarePNGData(scale: scale)
        #endif
    }

    private func exportJPEG(scale: Double, quality: Double) throws -> Data {
        guard count == 1 else { throw OfficeExportError.singlePageRequired }
        guard (0...1).contains(quality) else { throw OfficeExportError.invalidQuality }
        #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
        return try page(at: 0).imageData(format: .jpeg(scale: scale, quality: quality))
        #else
        return try page(at: 0).softwareJPEGData(scale: scale, quality: quality)
        #endif
    }

    /// Save one file per page. Never replace an existing file.
    @discardableResult
    public func exportPages(_ format: OfficeExportFormat, to directory: URL) throws -> [URL] {
        try OfficeExportFormat.writePages(count: count, format: format, directory: directory, prefix: "page") {
            try page(at: $0).export(format)
        }
    }
}

extension OfficeExportFormat {
    package static func writePages(
        count: Int, format: Self, directory: URL, prefix: String, data: (Int) throws -> Data
    ) throws -> [URL] {
        guard directory.isFileURL else { throw OfficeExportError.localDirectoryRequired }
        guard count > 0 else { throw OfficeExportError.emptyDocument }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try (0..<count).map { index in
            let name = prefix + String(format: "-%04d", index + 1) + "." + format.fileExtension
            let url = directory.appendingPathComponent(name)
            try data(index).write(to: url, options: .withoutOverwriting)
            return url
        }
    }
}
