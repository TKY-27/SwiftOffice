import Foundation
import SwiftOfficeCore

/// One page with everything on it at a fixed position. Word pages, worksheet pages and slides all become this type.
///
/// `==` compares all public properties.
public struct OfficePage: Sendable, Hashable, Codable {
    public var size: OfficeSize
    public var elements: [PageElement]
    public var theme: Theme
    /// Color of the paper. `nil` stands for the background of the theme.
    public var paperColor: OfficeColor?
    package var pageID: SlideID?
    /// What a PDF with only this page tells about the document that it comes from.
    fileprivate var document: PageDocument?

    private enum CodingKeys: String, CodingKey {
        case size, elements, theme, paperColor
    }

    public init(size: OfficeSize, elements: [PageElement], theme: Theme = .office) {
        self.size = size
        self.elements = elements
        self.theme = theme
        self.pageID = nil
    }

    package init(size: OfficeSize, elements: [PageElement], theme: Theme = .office, pageID: SlideID?) {
        self.size = size
        self.elements = elements
        self.theme = theme
        self.pageID = pageID
    }

    public static func == (lhs: OfficePage, rhs: OfficePage) -> Bool {
        lhs.size == rhs.size && lhs.elements == rhs.elements && lhs.theme == rhs.theme && lhs.paperColor == rhs.paperColor
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(size)
        hasher.combine(elements)
        hasher.combine(theme)
        hasher.combine(paperColor)
    }

    func drawingElements() throws -> [PageElement] {
        guard size.width > .zero, size.height > .zero else { throw OfficeError.invalidPageSize }
        let frame = OfficeFrame(origin: .zero, size: size)
        let background = AutoShape(.rectangle, frame: frame, fill: .solid(paperColor ?? .scheme(.background1)))
        return [.shape(background)] + (try VisualElements.expand(elements, theme: theme))
    }

    func svg(idPrefix: String, pageLinks: SVGPageLinks? = nil) throws -> String {
        try SVGDrawing(theme: theme, pageLinks: pageLinks).render(drawingElements(), size: size, idPrefix: idPrefix)
    }

    /// Writes this page only.
    public func export(_ format: OfficeExportFormat) throws -> Data {
        try OfficePages([self]).export(format)
    }

    /// Pure-Swift anti-aliased RGBA software rasterizer for Linux, Windows, WASI, and headless tests.
    package func softwareRasterize(scale: Double = 2.0) throws -> SoftwareCanvas {
        guard scale.isFinite, scale > 0 else { throw OfficeError.invalidImageSize }
        let elementsToDraw = try drawingElements()
        // The canvas refuses a size beyond its limit.
        let pixelWidth = clampedInt(size.width.points * scale, min: 1, max: Int(Int32.max))
        let pixelHeight = clampedInt(size.height.points * scale, min: 1, max: Int(Int32.max))
        var canvas = try SoftwareCanvas(width: pixelWidth, height: pixelHeight, background: .white)
        canvas.scaleBy(x: scale, y: scale)
        SoftwarePagePainter(theme: theme).paint(elementsToDraw, into: &canvas)
        return canvas
    }

    /// Encodes this page to PNG using the pure-Swift `SoftwareCanvas` rasterizer.
    package func softwarePNGData(scale: Double = 2.0) throws -> Data {
        let canvas = try softwareRasterize(scale: scale)
        let dpi = 72.0 * scale
        return try canvas.exportPNG(dpiX: dpi, dpiY: dpi)
    }

    /// Encodes this page to baseline JPEG using the pure-Swift `SoftwareCanvas` rasterizer.
    package func softwareJPEGData(scale: Double = 2.0, quality: Double = 0.9) throws -> Data {
        guard (0...1).contains(quality) else { throw OfficeError.invalidQuality }
        let canvas = try softwareRasterize(scale: scale)
        let dpi = max(1, Int((72.0 * scale).rounded()))
        return try canvas.exportJPEG(quality: quality, dpiX: dpi, dpiY: dpi)
    }
}

private struct PageDocument: Equatable {
    let properties: DocumentProperties
    let language: String?
}

/// The pages of a document. The indices count from 0.
public struct OfficePages: Sendable {
    public let count: Int
    private let provider: @Sendable (Int) throws -> OfficePage
    /// The one with these pages.
    private var document: PageDocument?

    public init(_ pages: [OfficePage]) {
        count = pages.count
        provider = { pages[$0] }
        document = pages.first?.document
        if !pages.allSatisfy({ $0.document == document }) { document = nil }
    }

    package init(count: Int, provider: @escaping @Sendable (Int) throws -> OfficePage) {
        self.count = count
        self.provider = provider
    }

    /// The pages with what a PDF tells about the document.
    package func describing(_ properties: DocumentProperties, language: String?) -> OfficePages {
        var result = self
        result.document = PageDocument(properties: properties, language: language)
        return result
    }

    /// The page at a zero-based index. Throws `OfficeError.invalidArgument` for others.
    public func page(at index: Int) throws -> OfficePage {
        guard (0..<count).contains(index) else { throw OfficeError.pageOutOfRange(index) }
        var page = try provider(index)
        page.document = document ?? page.document
        return page
    }

    /// Writes all pages into one PDF or HTML file.
    ///
    /// SVG, PNG and JPEG hold one page: with more, the call throws `OfficeError.invalidArgument`. Use
    /// `exportPages(_:to:)` or `page(at:)` for those.
    public func export(_ format: OfficeExportFormat) throws -> Data {
        guard count > 0 else { throw OfficeError.emptyDocument }
        switch format.kind {
        case .html:
            return try exportHTML()
        case .svg:
            guard count == 1 else { throw OfficeError.singlePageRequired }
            return Data(try page(at: 0).svg(idPrefix: "page1").utf8)
        case .pdf(let options):
            return try pdfData(options)
        case .png(let scale):
            return try exportPNG(scale: scale)
        case .jpeg(let scale, let quality):
            return try exportJPEG(scale: scale, quality: quality)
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
        let pages = try (0..<count).map(page)
        let slides = Dictionary(pages.enumerated().compactMap { index, page in page.pageID.map { ($0, index) } }) { $1 }
        for (idx, page) in pages.enumerated() {
            html += "<section id=\"page\(idx + 1)\" aria-label=\"Page \(idx + 1)\">"
            html += try page.svg(idPrefix: "page\(idx + 1)", pageLinks: SVGPageLinks(page: idx, count: count, slides: slides))
            html += "</section>"
        }
        return Data((html + "</body></html>").utf8)
    }

    /// `check` sees each page before anything is drawn.
    package func pdfData(_ options: PDFExportOptions = PDFExportOptions(), check: (OfficePage) throws -> Void = { _ in }) throws -> Data {
        let resolvedPages = try (0..<count).map { index in
            let page = try page(at: index)
            try check(page)
            return page
        }
        guard !options.isPlain else { return try PDFDrawing.render(resolvedPages) }
        let completed = try options.completed(with: document?.properties, language: document?.language)
        return try PDFDrawing.render(resolvedPages, options: completed)
    }

    private func exportPNG(scale: Double) throws -> Data {
        guard count == 1 else { throw OfficeError.singlePageRequired }
        #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
        return try page(at: 0).imageData(format: .png(scale: scale))
        #else
        return try page(at: 0).softwarePNGData(scale: scale)
        #endif
    }

    private func exportJPEG(scale: Double, quality: Double) throws -> Data {
        guard count == 1 else { throw OfficeError.singlePageRequired }
        guard (0...1).contains(quality) else { throw OfficeError.invalidQuality }
        #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
        return try page(at: 0).imageData(format: .jpeg(scale: scale, quality: quality))
        #else
        return try page(at: 0).softwareJPEGData(scale: scale, quality: quality)
        #endif
    }

    /// Writes one file for each page, named `page-0001.png` and so on, and gives their URLs.
    ///
    /// Creates the folder when it is missing. Never replaces a file: when one of the names exists, the call throws
    /// `OfficeError.fileAccess`. The files appear when all pages are complete.
    @discardableResult
    public func exportPages(_ format: OfficeExportFormat, to directory: URL) throws -> [URL] {
        try OfficeExportFormat.writePages(count: count, format: format, directory: directory, prefix: "page") {
            try page(at: $0).export(format)
        }
    }
}

extension OfficeExportFormat {
    package static func writePages(
        count: Int, format: Self, directory: URL, prefix: String, replacing: Bool = false, data: (Int) throws -> Data
    ) throws -> [URL] {
        guard directory.isFileURL else { throw OfficeError.localDirectoryRequired }
        guard count > 0 else { throw OfficeError.emptyDocument }
        try OfficeError.accessingFile("Cannot create the folder '\(directory.path)'") {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let files = (1...count).map { number in
            directory.appendingPathComponent(prefix + String(format: "-%04d", number) + "." + format.fileExtension)
        }
        #if os(WASI)
        for (index, file) in files.enumerated() {
            let content = try data(index)
            try OfficeError.accessingFile("Cannot write '\(file.path)'") {
                try content.write(to: file, options: replacing ? [] : .withoutOverwriting) // There are no atomic writes.
            }
        }
        #else
        // No file appears or changes before all pages are complete.
        let manager = FileManager.default
        for file in files {
            var isFolder: ObjCBool = false
            guard !manager.fileExists(atPath: file.path, isDirectory: &isFolder) || replacing && !isFolder.boolValue else {
                let other = isFolder.boolValue ? "folder" : "file"
                throw OfficeError.fileAccess("Cannot write '\(file.path)', because a \(other) has this name")
            }
        }
        let drafts = directory.appendingPathComponent(".\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try OfficeError.accessingFile("Cannot write to '\(directory.path)'") {
            try manager.createDirectory(at: drafts, withIntermediateDirectories: false)
        }
        defer { try? manager.removeItem(at: drafts) }
        for (index, file) in files.enumerated() {
            let content = try data(index)
            try OfficeError.accessingFile("Cannot write '\(file.path)'") {
                try content.write(to: drafts.appendingPathComponent(file.lastPathComponent))
            }
        }
        for file in files {
            let draft = drafts.appendingPathComponent(file.lastPathComponent)
            if replacing {
                try SharedAtomicFileWriter.move(draft, to: file)
            } else {
                try OfficeError.accessingFile("Cannot write '\(file.path)'") { try manager.moveItem(at: draft, to: file) }
            }
        }
        #endif
        return files
    }
}
