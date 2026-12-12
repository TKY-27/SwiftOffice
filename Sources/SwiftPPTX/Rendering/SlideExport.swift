import Foundation

/// Output for a single slide or a complete presentation.
public enum SlideExportFormat: Sendable, Equatable {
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

public enum SlideExportError: Error, Equatable, Sendable {
    case slideOutOfRange(Int)
    case emptyPresentation
    case singleSlideRequired
    case invalidSlideSize
    case invalidImageSize
    case invalidQuality
    case sceneTooComplex
    case encodingFailed
    case localDirectoryRequired
}

extension Presentation {
    /// Export all slides, including hidden slides, or one zero-based slide.
    /// Use exportSlides(_:to:) for multiple PNG, JPEG or SVG files.
    public func export(_ format: SlideExportFormat, slideAt index: Int? = nil) throws -> Data {
        let indices: Range<Int>
        if let index {
            guard slides.indices.contains(index) else { throw SlideExportError.slideOutOfRange(index) }
            indices = index..<(index + 1)
        } else {
            guard !slides.isEmpty else { throw SlideExportError.emptyPresentation }
            indices = slides.indices
        }

        switch format {
        case .markdown(let notes):
            return Data((index.map { slides[$0].extractMarkdown(includeNotes: notes) }
                ?? extractMarkdown(includeNotes: notes)).utf8)
        case .plainText(let notes):
            return Data((index.map { slides[$0].extractPlainText(includeNotes: notes) }
                ?? extractPlainText(includeNotes: notes)).utf8)
        case .json:
            var deck = self
            if let index {
                let slide = slides[index]
                deck.slides = [slide]
                deck.sections = sections.filter { $0.slideIDs.contains(slide.id) }
                    .map { Section(name: $0.name, slideIDs: [slide.id]) }
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return try encoder.encode(deck)
        case .html:
            var html = """
            <!doctype html>
            <html><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width,initial-scale=1">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
            <title>Slides</title>
            <style>body{margin:0}svg{width:100%;height:auto;display:block}section{break-inside:avoid}section+section{break-before:page}</style>
            </head><body>
            """
            for i in indices {
                html += "<section aria-label=\"Slide \(i + 1)\">"
                html += try svg(at: i)
                html += "</section>"
            }
            return Data((html + "</body></html>").utf8)
        case .svg:
            guard indices.count == 1 else { throw SlideExportError.singleSlideRequired }
            return Data(try svg(at: indices.lowerBound).utf8)
        #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
        case .pdf:
            return try pdfData(indices)
        case .png, .jpeg:
            guard indices.count == 1 else { throw SlideExportError.singleSlideRequired }
            return try imageData(at: indices.lowerBound, format: format)
        #endif
        }
    }

    /// Create one file per slide in a local directory. Existing files are never overwritten.
    /// If a later slide fails, earlier files are retained.
    @discardableResult
    public func exportSlides(_ format: SlideExportFormat, to directory: URL) throws -> [URL] {
        guard directory.isFileURL else { throw SlideExportError.localDirectoryRequired }
        guard !slides.isEmpty else { throw SlideExportError.emptyPresentation }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try slides.indices.map { index in
            let name = String(format: "slide-%04d", index + 1) + "." + format.fileExtension
            let url = directory.appendingPathComponent(name)
            try export(format, slideAt: index).write(to: url, options: .withoutOverwriting)
            return url
        }
    }

    private func svg(at index: Int) throws -> String {
        let elements = try drawingElements(at: index)
        return try SVGDrawing(theme: theme).render(elements, size: slideSize, idPrefix: "slide\(index + 1)")
    }

    func drawingElements(at index: Int) throws -> [SlideElement] {
        guard slides.indices.contains(index) else { throw SlideExportError.slideOutOfRange(index) }
        guard slideSize.width > .zero, slideSize.height > .zero else { throw SlideExportError.invalidSlideSize }
        let slide = resolvedSlideForRendering(slides[index])
        let frame = SlideFrame(origin: .zero, size: slideSize)
        func background(_ fill: FillStyle) -> SlideElement {
            .shape(AutoShape(.rectangle, frame: frame, fill: fill))
        }
        var result = [background(.scheme(.bg1))]
        switch slide.background {
        case .solid(let color): result.append(background(.solid(color)))
        case .linearGradient(let stops, let angle):
            result.append(background(.linearGradient(stops: stops, angleDegrees: angle)))
        case .picture(let image): result.append(.picture(Picture(image, frame: frame, placement: .stretch)))
        case nil: break
        }
        result += try VisualElements.expand(slide.elements, theme: theme)
        return result
    }
}
