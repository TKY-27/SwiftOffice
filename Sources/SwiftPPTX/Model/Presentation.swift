import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

/// Internal backing bag storing lazy OPC archive payloads, content types, custom table styles,
/// and presentation-level relationships from an opened `.pptx` archive so round-trip saves
/// preserve custom masters, layouts, SmartArt, handout masters, and media without eager recompression.
struct PreservedPackageStore: Sendable, Equatable {
    struct OriginalPart: Sendable, Equatable {
        var path: String
        let bytes: Data
        var relationships: [OPCRelationship]

        init(_ path: String, bytes: Data, package: OPCPackage) {
            self.path = path
            self.bytes = bytes
            self.relationships = package.relationships(for: path)
        }
    }

    struct OriginalSlide: Sendable, Equatable {
        var model: Slide
        var part: OriginalPart
        var notes: OriginalPart?
        let comments: OriginalPart?
        let foldedShapes: [Int: TextBody]
        let relationshipIDs: Set<String>
        let notesBodyIndex: Int?
        var isMerged = false
    }

    /// `docProps/core.xml` and its neighbours as read.
    struct PropertyPart: Sendable, Equatable {
        let id: String
        let type: String
        let path: String
        let contentType: String?
        let bytes: Data
        var isExtended: Bool { OPCPackage.transitionalAddress(type).hasSuffix("/extended-properties") }
    }

    func original(for slide: Slide) -> OriginalSlide? {
        guard let path = slide.sourcePartPath, let original = originalSlides[path],
              slide.sourceIdentity == original.model.sourceIdentity else { return nil }
        return original
    }

    var originalPresentation: OriginalPart?
    var originalCommentAuthors: OriginalPart?
    var originalSections: [Presentation.Section] = []
    var originalSlidePaths: [String] = []
    var originalSlideSize: OfficeSize?
    var propertyParts: [PropertyPart] = []
    /// The parts of charts from files of Office 2007, as keys. They leave out what these files take for granted.
    var office2007Charts: Set<String> = []

    var originalSlides: [String: OriginalSlide] = [:]
    /// The whole file as it was read, for `validate()`.
    var importedPackage: OPCPackage?
    /// Without its slides and relationships, which stand on their own here.
    var sourcePackage: OPCPackage?
    var rawParts: PartDictionary<Data>
    var contentTypesByPart: PartDictionary<String>
    var defaultExtensions: [String: String]
    var preservedRelationshipsByPart: PartDictionary<[OPCRelationship]>
    var presentationRelationships: [PreservedRelationship]
    var rootRelationships: [PreservedRelationship]
    var preservedNotesMasterIdLst: SwiftOfficeCore.XMLElement?
    var preservedHandoutMasterIdLst: SwiftOfficeCore.XMLElement?
    var presentationRootAttributes: [SwiftOfficeCore.XMLAttribute] = []
    var preservedPresentationNodes: [SwiftOfficeCore.XMLElement]
    var customTableStyles: [String: ResolvedTableStylePalette]
    var importedTheme: Theme?
    var importedDefaultLanguage: String?
    var mergeGeneration: Int

    init(
        sourcePackage: OPCPackage? = nil,
        rawParts: PartDictionary<Data> = [:],
        contentTypesByPart: PartDictionary<String> = [:],
        defaultExtensions: [String: String] = [:],
        preservedRelationshipsByPart: PartDictionary<[OPCRelationship]> = [:],
        presentationRelationships: [PreservedRelationship] = [],
        rootRelationships: [PreservedRelationship] = [],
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

    func relationships(for path: String) -> [OPCRelationship] {
        preservedRelationshipsByPart[OPCPackage.normalizePartPath(path)] ?? sourcePackage?.relationships(for: path) ?? []
    }

    /// The type that the part has now, by its name or by its extension.
    func contentType(for path: String) -> String? {
        contentTypesByPart[OPCPackage.normalizePartPath(path)]
            ?? path.split(separator: ".").last.flatMap { defaultExtensions[$0.lowercased()] } ?? sourcePackage?.contentType(forPart: path)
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

/// A PowerPoint presentation.
///
/// Saving an opened file keeps the content that this type has no property for, such as slide masters, SmartArt,
/// animations and macros. JSON holds only the public properties, and `==` compares only those.
///
/// A new presentation is not equal to itself after saving and opening, because its slides then have other IDs.
public struct Presentation: Sendable, Hashable, Codable, CustomStringConvertible {
    /// A named group of slides, as shown in the slide sorter of PowerPoint.
    public struct Section: Sendable, Hashable, Codable {
        public var name: String
        /// In slide order. IDs without a slide are dropped when saving.
        public var slideIDs: [SlideID]

        public init(name: String, slideIDs: [SlideID]) {
            self.name = name
            self.slideIDs = slideIDs
        }

        /// Also false for text that only differs in how its characters are encoded.
        public static func == (lhs: Self, rhs: Self) -> Bool { lhs.name.isExactly(rhs.name) && lhs.slideIDs == rhs.slideIDs }
    }

    /// Same size for all slides. PowerPoint accepts 1 to 56 inches for each side, and `validate()` reports others.
    public var slideSize: OfficeSize
    public var theme: Theme
    public var slides: [Slide]
    /// Empty when the presentation has no sections.
    public var sections: [Section]
    public var properties: DocumentProperties
    /// Language tag for text without a language of its own, such as `en-US` or `ja-JP`.
    public var defaultLanguage: String
    /// The file type that is written.
    public var variant: OfficePackageVariant
    package var importIssues: [ValidationIssue] = []
    var preservedStore: PreservedPackageStore?
    /// The public append operation is nonthrowing. Surface any failure before a partial deck can be saved.
    var mergeError: OfficeError?

    private enum CodingKeys: String, CodingKey {
        case slideSize
        case theme
        case slides
        case sections
        case properties
        case defaultLanguage
        case variant
    }

    /// A new presentation. With another size or theme than the default, slides that were made with a layout closure are
    /// laid out again to fit.
    public init(
        slideSize: OfficeSize = .widescreen16x9,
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
        self.variant = variant.baseFormat == .presentation ? variant : .pptx
        self.preservedStore = nil
        if usesCustomLayout {
            self.slides = slides.map(resolvedSlide)
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.slideSize = try container.decode(OfficeSize.self, forKey: .slideSize)
        self.theme = try container.decode(Theme.self, forKey: .theme)
        self.slides = try container.decode([Slide].self, forKey: .slides)
        self.sections = try container.decode([Section].self, forKey: .sections)
        self.properties = try container.decode(DocumentProperties.self, forKey: .properties)
        self.defaultLanguage = try container.decode(String.self, forKey: .defaultLanguage)
        let variant = try container.decodeIfPresent(OfficePackageVariant.self, forKey: .variant) ?? .pptx
        self.variant = variant.baseFormat == .presentation ? variant : .pptx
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
        result.isSourceCopy = true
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

        var candidate = maxClaimed
        return assigned.map { existing in
            if let existing { return existing }
            repeat {
                candidate = candidate == 2_147_483_647 ? 256 : candidate + 1
            } while !claimed.insert(candidate).inserted
            return candidate
        }
    }

    /// Adds a slide at the end, and to the last section if there are any.
    ///
    /// Unlike `slides.append(_:)`, this gives the slide a new ID when its ID is taken, and lays out a slide that was
    /// made with a closure for the size and theme of this presentation.
    public mutating func append(_ slide: Slide) {
        let resolved = deduplicatedSlide(slide)
        slides.append(resolved)
        if !sections.isEmpty && !sections.contains(where: { $0.slideIDs.contains(resolved.id) }) {
            sections[sections.count - 1].slideIDs.append(resolved.id)
        }
    }

    /// Inserts a slide at a zero-based position. A position outside the presentation means the start or the end.
    /// Otherwise like `append(_:)`, but the slide joins the section of the slide before it.
    public mutating func insert(_ slide: Slide, at index: Int) {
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

    /// Removes a slide, also from its section, and gives it back. `nil` when no slide has this ID.
    ///
    /// Links to it stay in the presentation, where `validate()` names them. A saved file has no place for them to lead
    /// to, so saving leaves them out.
    @discardableResult
    public mutating func removeSlide(withID id: SlideID) -> Slide? {
        guard let idx = slides.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = slides.remove(at: idx)
        for sIdx in sections.indices {
            sections[sIdx].slideIDs.removeAll { $0 == id }
        }
        return removed
    }

    /// Replaces text in slides, notes, comments, charts, SmartArt, and the title and subject of the presentation. Gives
    /// the number of matches that can be seen.
    ///
    /// A match can run across differently styled text, but not across paragraphs, line breaks or fields.
    @discardableResult
    public mutating func replaceText(_ target: String, with replacement: String) -> Int {
        guard !target.isEmpty else { return 0 }
        return replaceText([target: replacement])
    }

    /// Adds all slides of another presentation with their layouts and media. A slide whose ID is taken gets a new one,
    /// and links between the added slides follow.
    ///
    /// Slides of another size are scaled to fit, with the copies of their layouts and masters. Text keeps its size.
    ///
    /// Sections come along behind the existing ones. If only the added slides have sections, the others go into a
    /// "Default Section", as in PowerPoint. If only this presentation has sections, the slides go into the last one.
    ///
    /// What belongs to the other presentation as a whole stays out, such as its properties and custom XML. What a slide,
    /// layout or master refers to comes along.
    ///
    /// If an XML part cannot be written, the slides stay unchanged and saving the presentation throws that error.
    public mutating func appendSlides(of other: Presentation) {
        var merged = self
        do {
            try PreservedPackageMerger.append(other, into: &merged)
            self = merged
        } catch {
            mergeError = error
        }
    }
}
