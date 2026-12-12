import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

public struct DocumentProperties: Sendable, Hashable, Codable {
    public var title: String?
    public var subject: String?
    public var author: String?
    public var lastModifiedBy: String?
    public var keywords: [String]
    public var description: String?
    public var category: String?
    public var company: String?
    public var created: Date?
    public var modified: Date?

    public init(
        title: String? = nil,
        subject: String? = nil,
        author: String? = nil,
        lastModifiedBy: String? = nil,
        keywords: [String] = [],
        description: String? = nil,
        category: String? = nil,
        company: String? = nil,
        created: Date? = nil,
        modified: Date? = nil
    ) {
        self.title = title
        self.subject = subject
        self.author = author
        self.lastModifiedBy = lastModifiedBy
        self.keywords = keywords
        self.description = description
        self.category = category
        self.company = company
        self.created = created
        self.modified = modified
    }
}

/// Internal backing bag storing raw parts, content types, and presentation-level relationships
/// from an opened `.pptx` archive so round-trip saves preserve custom masters, layouts, SmartArt, and media.
struct PreservedPackageStore: Sendable, Hashable, Codable {
    var rawParts: [String: Data]
    var contentTypesByPart: [String: String]
    var defaultExtensions: [String: String]
    var preservedRelationshipsByPart: [String: [OPCRelationship]]
    var presentationRelationships: [PreservedRelationship]
    var rootRelationships: [PreservedRelationship]
    var slideExtraRelationships: [String: [PreservedRelationship]]

    init(
        rawParts: [String: Data] = [:],
        contentTypesByPart: [String: String] = [:],
        defaultExtensions: [String: String] = [:],
        preservedRelationshipsByPart: [String: [OPCRelationship]] = [:],
        presentationRelationships: [PreservedRelationship] = [],
        rootRelationships: [PreservedRelationship] = [],
        slideExtraRelationships: [String: [PreservedRelationship]] = [:]
    ) {
        self.rawParts = rawParts
        self.contentTypesByPart = contentTypesByPart
        self.defaultExtensions = defaultExtensions
        self.preservedRelationshipsByPart = preservedRelationshipsByPart
        self.presentationRelationships = presentationRelationships
        self.rootRelationships = rootRelationships
        self.slideExtraRelationships = slideExtraRelationships
    }
}

public struct Presentation: Sendable, Hashable, Codable {
    public struct Section: Sendable, Hashable, Codable {
        public var name: String
        public var slideIDs: [SlideID]

        public init(name: String, slideIDs: [SlideID]) {
            self.name = name
            self.slideIDs = slideIDs
        }
    }

    public var slideSize: SlideSize
    public var theme: Theme
    public var slides: [Slide]
    public var sections: [Section]
    public var properties: DocumentProperties
    public var defaultLanguage: String
    /// Internal backing archive state when opened from an existing `.pptx` template.
    var preservedStore: PreservedPackageStore?

    private enum CodingKeys: String, CodingKey {
        case slideSize
        case theme
        case slides
        case sections
        case properties
        case defaultLanguage
    }

    public init(
        slideSize: SlideSize = .widescreen16x9,
        theme: Theme = .office,
        defaultLanguage: String = "en-US",
        properties: DocumentProperties = DocumentProperties(),
        sections: [Section] = [],
        slides: [Slide] = []
    ) {
        self.slideSize = slideSize
        self.theme = theme
        self.slides = slides
        self.sections = sections
        self.properties = properties
        self.defaultLanguage = defaultLanguage
        self.preservedStore = nil
        if usesCustomLayout {
            self.slides = slides.map(resolvedSlide)
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.slideSize = try container.decode(SlideSize.self, forKey: .slideSize)
        self.theme = try container.decode(Theme.self, forKey: .theme)
        self.slides = try container.decode([Slide].self, forKey: .slides)
        self.sections = try container.decode([Section].self, forKey: .sections)
        self.properties = try container.decode(DocumentProperties.self, forKey: .properties)
        self.defaultLanguage = try container.decode(String.self, forKey: .defaultLanguage)
        self.preservedStore = nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(slideSize, forKey: .slideSize)
        try container.encode(theme, forKey: .theme)
        try container.encode(slides, forKey: .slides)
        try container.encode(sections, forKey: .sections)
        try container.encode(properties, forKey: .properties)
        try container.encode(defaultLanguage, forKey: .defaultLanguage)
    }

    private var usesCustomLayout: Bool {
        slideSize != .widescreen16x9 || theme != .office
    }

    private func resolvedSlide(_ slide: Slide) -> Slide {
        guard usesCustomLayout, let resolve = slide.deferredLayout else { return slide }
        var result = slide
        result.elements = resolve(slideSize, theme)
        return result
    }

    public mutating func addSlide(_ slide: Slide) {
        slides.append(resolvedSlide(slide))
    }

    public mutating func insertSlide(_ slide: Slide, at index: Int) {
        slides.insert(resolvedSlide(slide), at: min(max(index, 0), slides.count))
    }

    @discardableResult
    public mutating func removeSlide(withID id: SlideID) -> Slide? {
        guard let idx = slides.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = slides.remove(at: idx)
        for sIdx in sections.indices {
            sections[sIdx].slideIDs.removeAll { $0 == id }
        }
        return removed
    }
}
