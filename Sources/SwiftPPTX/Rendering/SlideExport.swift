#if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
import CoreGraphics
#endif
import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

extension Presentation: OfficeDocumentModel {
    /// Writes all slides, also hidden ones, in another format.
    ///
    /// SVG, PNG and JPEG throw `OfficeError.invalidArgument` when there are several slides; use
    /// `exportPages(_:to:)` or `page(at:)`. A presentation without slides throws `.unsupportedConversion`.
    public func export(_ format: OfficeExportFormat) throws -> Data {
        try pages().export(format)
    }

    /// A web page with a drawing of each slide. Throws `OfficeError.unsupportedConversion` without slides.
    public func html() throws -> String {
        String(decoding: try export(.html), as: UTF8.self)
    }

    /// One page for each slide, also for hidden ones. Pages are drawn when you ask for them.
    public func pages() throws -> OfficePages {
        let context = renderingContext
        return OfficePages(count: slides.count) { try page(at: $0, using: context) }.describing(properties, language: defaultLanguage)
    }

    /// Writes one file for each slide, named `slide-0001.png` and so on, and gives their URLs.
    ///
    /// Creates the folder when it is missing. Never replaces a file: when one of the names exists, the call throws
    /// `OfficeError.fileAccess`. The files appear when all slides are complete.
    @discardableResult
    public func exportPages(_ format: OfficeExportFormat, to directory: URL) throws -> [URL] {
        let pages = try pages()
        return try OfficeExportFormat.writePages(count: slides.count, format: format, directory: directory, prefix: "slide") {
            try pages.page(at: $0).export(format)
        }
    }

    /// The slide at a zero-based index with its background. Throws `OfficeError.invalidArgument` for others.
    public func page(at index: Int) throws -> OfficePage {
        try page(at: index, using: renderingContext)
    }

    private func page(at index: Int, using context: RenderingContext) throws -> OfficePage {
        guard slides.indices.contains(index) else { throw OfficeError.pageOutOfRange(index) }
        guard slideSize.width > .zero, slideSize.height > .zero else { throw OfficeError.invalidPageSize }
        let rawSlide = slides[index]
        let (slide, slideTheme) = renderingContent(for: rawSlide, slideIndex: index, using: context)
        let frame = OfficeFrame(origin: .zero, size: slideSize)
        func background(_ fill: OfficeFillStyle) -> PageElement {
            .shape(AutoShape(.rectangle, frame: frame, fill: fill))
        }
        var result: [PageElement] = []
        switch slide.background {
        case .solid(let color): result.append(background(.solid(color)))
        case .linearGradient(let stops, let angle):
            result.append(background(.linearGradient(stops: stops, angleDegrees: angle)))
        case .radialGradient(let stops, let cx, let cy):
            result.append(background(.radialGradient(stops: stops, centerX: cx, centerY: cy)))
        case .rectangularGradient(let stops, let cx, let cy):
            result.append(background(.pathGradient(stops: stops, centerX: cx, centerY: cy)))
        case .picture(let image, let opacity):
            result.append(.picture(Picture(image, frame: frame, placement: .stretch, opacityPercent: opacity)).asArtifact())
        case nil: break
        }
        let path = semanticPath(ofSlideAt: index)
        let content = slide.elements.map { $0.enclosed(in: path) }
        var page = OfficePage(size: slideSize, elements: result + content, theme: slideTheme)
        page.pageID = slide.id
        return page
    }

    /// The part of the document that a slide is: below its section, if the presentation has some.
    private func semanticPath(ofSlideAt index: Int) -> [SemanticNode] {
        let slide = SemanticNode(.section, id: index)
        guard let section = sections.first(where: { $0.slideIDs.contains(slides[index].id) }),
              let first = slides.firstIndex(where: { section.slideIDs.contains($0.id) }) else { return [slide] }
        return [SemanticNode(.section, id: first, title: section.name), slide]
    }
}

extension Presentation {
    /// The number of slides, including hidden ones.
    public func pageCount() throws -> Int { slides.count }

    #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
    /// Draws the slide at a zero-based index. `scale` is in pixels for each point: a widescreen slide at 2 is 1920 ×
    /// 1080.
    public func renderPage(at index: Int, scale: Double = 2) throws -> CGImage {
        try page(at: index).render(scale: scale)
    }

    #endif
}
