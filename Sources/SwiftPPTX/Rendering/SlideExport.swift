import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

extension Presentation: OfficeDocumentModel {
    public func export(_ format: OfficeExportFormat) throws -> Data {
        try export(format, slideAt: nil)
    }

    /// Export all slides, including hidden slides, or one zero-based slide.
    /// Use exportSlides(_:to:) for multiple PNG, JPEG or SVG files.
    public func export(_ format: OfficeExportFormat, slideAt index: Int?) throws -> Data {
        let indices: Range<Int>
        if let index {
            guard slides.indices.contains(index) else { throw OfficeExportError.pageOutOfRange(index) }
            indices = index..<(index + 1)
        } else {
            guard !slides.isEmpty else { throw OfficeExportError.emptyDocument }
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
        default:
            return try OfficePages(count: indices.count) {
                try page(at: indices.lowerBound + $0)
            }.export(format)
        }
    }

    public func pages() -> OfficePages {
        OfficePages(count: slides.count) { try page(at: $0) }
    }

    /// Create one file per slide. Existing files are never overwritten.
    @discardableResult
    public func exportSlides(_ format: OfficeExportFormat, to directory: URL) throws -> [URL] {
        try OfficeExportFormat.writePages(count: slides.count, format: format, directory: directory, prefix: "slide") {
            try export(format, slideAt: $0)
        }
    }

    public func page(at index: Int) throws -> OfficePage {
        guard slides.indices.contains(index) else { throw OfficeExportError.pageOutOfRange(index) }
        guard slideSize.width > .zero, slideSize.height > .zero else { throw OfficeExportError.invalidPageSize }
        let rawSlide = slides[index]
        let slideTheme = effectiveTheme(for: rawSlide)
        let slide = resolvedSlideForRendering(rawSlide, slideIndex: index, effectiveTheme: slideTheme)
        let frame = SlideFrame(origin: .zero, size: slideSize)
        func background(_ fill: FillStyle) -> SlideElement {
            .shape(AutoShape(.rectangle, frame: frame, fill: fill))
        }
        var result: [SlideElement] = []
        switch slide.background {
        case .solid(let color): result.append(background(.solid(color)))
        case .linearGradient(let stops, let angle):
            result.append(background(.linearGradient(stops: stops, angleDegrees: angle)))
        case .radialGradient(let stops, let cx, let cy):
            result.append(background(.radialGradient(stops: stops, centerX: cx, centerY: cy)))
        case .picture(let image): result.append(.picture(Picture(image, frame: frame, placement: .stretch)))
        case nil: break
        }
        var page = OfficePage(size: slideSize, elements: result + slide.elements, theme: slideTheme)
        page.pageID = slide.id
        return page
    }
}
