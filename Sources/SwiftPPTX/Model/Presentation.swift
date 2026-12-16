import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

/// Internal backing bag storing lazy OPC archive payloads, content types, custom table styles,
/// and presentation-level relationships from an opened `.pptx` archive so round-trip saves
/// preserve custom masters, layouts, SmartArt, handout masters, and media without eager recompression.
struct PreservedPackageStore: Sendable, Equatable {
    var sourcePackage: OPCPackage?
    var rawParts: [String: Data]
    var contentTypesByPart: [String: String]
    var defaultExtensions: [String: String]
    var preservedRelationshipsByPart: [String: [OPCRelationship]]
    var presentationRelationships: [PreservedRelationship]
    var rootRelationships: [PreservedRelationship]
    var slideExtraRelationships: [String: [PreservedRelationship]]
    var preservedNotesMasterIdLst: SwiftOfficeCore.XMLElement?
    var preservedHandoutMasterIdLst: SwiftOfficeCore.XMLElement?
    var preservedPresentationNodes: [SwiftOfficeCore.XMLElement]
    var customTableStyles: [String: ResolvedTableStylePalette]
    var importedTheme: Theme?
    var importedDefaultLanguage: String?
    var mergeGeneration: Int

    init(
        sourcePackage: OPCPackage? = nil,
        rawParts: [String: Data] = [:],
        contentTypesByPart: [String: String] = [:],
        defaultExtensions: [String: String] = [:],
        preservedRelationshipsByPart: [String: [OPCRelationship]] = [:],
        presentationRelationships: [PreservedRelationship] = [],
        rootRelationships: [PreservedRelationship] = [],
        slideExtraRelationships: [String: [PreservedRelationship]] = [:],
        preservedNotesMasterIdLst: SwiftOfficeCore.XMLElement? = nil,
        preservedHandoutMasterIdLst: SwiftOfficeCore.XMLElement? = nil,
        preservedPresentationNodes: [SwiftOfficeCore.XMLElement] = [],
        customTableStyles: [String: ResolvedTableStylePalette] = [:],
        importedTheme: Theme? = nil,
        importedDefaultLanguage: String? = nil,
        mergeGeneration: Int = 0
    ) {
        self.sourcePackage = sourcePackage
        self.rawParts = rawParts
        self.contentTypesByPart = contentTypesByPart
        self.defaultExtensions = defaultExtensions
        self.preservedRelationshipsByPart = preservedRelationshipsByPart
        self.presentationRelationships = presentationRelationships
        self.rootRelationships = rootRelationships
        self.slideExtraRelationships = slideExtraRelationships
        self.preservedNotesMasterIdLst = preservedNotesMasterIdLst
        self.preservedHandoutMasterIdLst = preservedHandoutMasterIdLst
        self.preservedPresentationNodes = preservedPresentationNodes
        self.customTableStyles = customTableStyles
        self.importedTheme = importedTheme
        self.importedDefaultLanguage = importedDefaultLanguage
        self.mergeGeneration = mergeGeneration
    }

    var allPreservedPartPaths: [String] {
        var set = Set(rawParts.keys)
        if let pkg = sourcePackage {
            for p in pkg.partPaths {
                set.insert(p)
            }
        }
        return Array(set)
    }

    func hasPart(_ path: String) -> Bool {
        let norm = OPCPackage.normalizePartPath(path)
        if rawParts[norm] != nil { return true }
        return sourcePackage?.hasPart(norm) ?? false
    }

    func partData(_ path: String, limits: SecurityLimits = .standard) -> Data? {
        let norm = OPCPackage.normalizePartPath(path)
        if let explicit = rawParts[norm] { return explicit }
        return try? sourcePackage?.partData(norm, limits: limits)
    }

    func entryPayload(for path: String) -> ZIPEntryPayload? {
        let norm = OPCPackage.normalizePartPath(path)
        if let explicit = rawParts[norm] {
            return .uncompressed(explicit)
        }
        return sourcePackage?.entryPayload(for: norm)
    }

    mutating func removePart(_ path: String) {
        let norm = OPCPackage.normalizePartPath(path)
        rawParts.removeValue(forKey: norm)
        sourcePackage?.removePart(norm)
        contentTypesByPart.removeValue(forKey: norm)
        preservedRelationshipsByPart.removeValue(forKey: norm)
    }
}

public struct Presentation: Sendable, Hashable, Codable, CustomStringConvertible {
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
    public var variant: OfficePackageVariant
    var preservedStore: PreservedPackageStore?

    private enum CodingKeys: String, CodingKey {
        case slideSize
        case theme
        case slides
        case sections
        case properties
        case defaultLanguage
        case variant
    }

    public init(
        slideSize: SlideSize = .widescreen16x9,
        theme: Theme = .office,
        defaultLanguage: String = "en-US",
        properties: DocumentProperties = DocumentProperties(),
        sections: [Section] = [],
        slides: [Slide] = [],
        variant: OfficePackageVariant = .pptx
    ) {
        self.slideSize = slideSize
        self.theme = theme
        self.slides = slides
        self.sections = sections
        self.properties = properties
        self.defaultLanguage = defaultLanguage
        self.variant = variant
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
        self.variant = try container.decodeIfPresent(OfficePackageVariant.self, forKey: .variant) ?? .pptx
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
        if variant != .pptx {
            try container.encode(variant, forKey: .variant)
        }
    }

    public var description: String {
        let titlePart = properties.title.map { "\"\($0)\", " } ?? ""
        return "Presentation(\(titlePart)slides: \(slides.count), variant: \(variant.rawValue))"
    }

    public static func == (lhs: Presentation, rhs: Presentation) -> Bool {
        lhs.slideSize == rhs.slideSize
            && lhs.theme == rhs.theme
            && lhs.slides == rhs.slides
            && lhs.sections == rhs.sections
            && lhs.properties == rhs.properties
            && lhs.defaultLanguage == rhs.defaultLanguage
            && lhs.variant == rhs.variant
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(slideSize)
        hasher.combine(theme)
        hasher.combine(slides)
        hasher.combine(sections)
        hasher.combine(properties)
        hasher.combine(defaultLanguage)
        hasher.combine(variant)
    }

    var usesCustomLayout: Bool {
        slideSize != .widescreen16x9 || theme != .office
    }

    func resolvedSlide(_ slide: Slide) -> Slide {
        guard usesCustomLayout, let resolve = slide.deferredLayout else { return slide }
        var result = slide
        result.elements = resolve(slideSize, theme)
        return result
    }

    private func deduplicatedSlide(_ slide: Slide) -> Slide {
        var result = resolvedSlide(slide)
        let used = Set(slides.map(\.id))
        guard used.contains(result.id) else { return result }
        var nextNum = max(256 + slides.count, PreservedPackageMerger.maxNumericSlideSuffix(in: slides) + 1)
        while used.contains(SlideID("slide-\(nextNum)")) {
            nextNum += 1
        }
        result.id = SlideID("slide-\(nextNum)")
        result.preservedNumericSlideID = nil
        return result
    }

    static func explicitNumericSlideID(_ id: SlideID) -> UInt32? {
        let raw = id.rawValue
        let digits: Substring
        if raw.hasPrefix("slide-") {
            digits = raw.dropFirst(6)
        } else {
            digits = raw[...]
        }
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber),
              let val = UInt32(digits), val >= 256, val < 2_147_483_648 else {
            return nil
        }
        return val
    }

    static func preferredNumericSlideID(for slide: Slide) -> UInt32? {
        if let explicit = explicitNumericSlideID(slide.id) {
            return explicit
        }
        if let preserved = slide.preservedNumericSlideID,
           preserved >= 256, preserved < 2_147_483_648 {
            return preserved
        }
        return nil
    }

    static func resolveNumericSlideIDs(for slides: [Slide]) -> [UInt32] {
        guard !slides.isEmpty else { return [] }
        var claimed = Set<UInt32>()
        var assigned = [UInt32?](repeating: nil, count: slides.count)
        var maxClaimed: UInt32 = 255

        for (idx, slide) in slides.enumerated() {
            if let num = preferredNumericSlideID(for: slide), !claimed.contains(num) {
                assigned[idx] = num
                claimed.insert(num)
                if num > maxClaimed { maxClaimed = num }
            }
        }

        var nextCandidate: UInt32 = max(256, maxClaimed + 1)
        return assigned.map { existing in
            if let existing { return existing }
            while claimed.contains(nextCandidate) && nextCandidate < 2_147_483_647 {
                nextCandidate += 1
            }
            let chosen = nextCandidate
            claimed.insert(chosen)
            if nextCandidate < 2_147_483_647 { nextCandidate += 1 }
            return chosen
        }
    }

    public mutating func addSlide(_ slide: Slide) {
        let resolved = deduplicatedSlide(slide)
        slides.append(resolved)
        if !sections.isEmpty && !sections.contains(where: { $0.slideIDs.contains(resolved.id) }) {
            sections[sections.count - 1].slideIDs.append(resolved.id)
        }
    }

    public mutating func insertSlide(_ slide: Slide, at index: Int) {
        let clamped = min(max(index, 0), slides.count)
        let resolved = deduplicatedSlide(slide)
        let prevID = clamped > 0 ? slides[clamped - 1].id : nil
        slides.insert(resolved, at: clamped)

        guard !sections.isEmpty,
              !sections.contains(where: { $0.slideIDs.contains(resolved.id) })
        else {
            return
        }
        if let prevID,
           let sIdx = sections.firstIndex(where: { $0.slideIDs.contains(prevID) }),
           let pos = sections[sIdx].slideIDs.firstIndex(of: prevID) {
            sections[sIdx].slideIDs.insert(resolved.id, at: pos + 1)
        } else {
            sections[0].slideIDs.insert(resolved.id, at: 0)
        }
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

    /// Replaces every occurrence of `target` with `replacement` across document properties,
    /// slide titles, text boxes, shapes, tables, charts, preserved XML shapes, notes, and comments.
    @discardableResult
    public mutating func replaceText(_ target: String, with replacement: String) -> Int {
        guard !target.isEmpty else { return 0 }
        return replaceText([target: replacement])
    }

    /// Appends all slides from `other`, preserving custom slide layouts, masters, media, and extra
    /// relationships while deduplicating colliding `SlideID`s and remapping internal slide hyperlinks.
    public mutating func append(contentsOf other: Presentation) {
        PreservedPackageMerger.append(other, into: &self)
    }
}
