import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

public struct SpeakerNotes: Sendable, Hashable, Codable, ExpressibleByStringLiteral {
    public var body: TextBody

    public init(_ body: TextBody) {
        self.body = body
    }

    public init(_ plainText: String) {
        self.body = TextBody(plainText)
    }

    public init(stringLiteral value: String) {
        self.init(value)
    }

    public var plainText: String {
        body.plainText
    }
}

public struct Slide: Sendable, Hashable, Codable {
    public enum Background: Sendable, Hashable, Codable {
        case solid(SlideColor)
        case linearGradient(stops: [GradientStop], angleDegrees: Double = 90)
        case radialGradient(stops: [GradientStop], centerX: Double = 0.5, centerY: Double = 0.5)
        case picture(ImageAsset)
    }

    public struct Transition: Sendable, Hashable, Codable {
        public enum Effect: String, Sendable, Hashable, Codable, CaseIterable {
            case none
            case fade
            case cut
            case push
            case wipe
            case split
            case dissolve
            case morph
        }

        public var effect: Effect
        public var durationMilliseconds: Int
        public var advanceOnClick: Bool
        public var advanceAfterMilliseconds: Int?

        public init(
            _ effect: Effect,
            durationMilliseconds: Int = 500,
            advanceOnClick: Bool = true,
            advanceAfterMilliseconds: Int? = nil
        ) {
            self.effect = effect
            self.durationMilliseconds = max(0, durationMilliseconds)
            self.advanceOnClick = advanceOnClick
            self.advanceAfterMilliseconds = advanceAfterMilliseconds
        }
    }

    public var id: SlideID
    public var layout: SlideLayoutKind {
        didSet { deferredLayout = nil }
    }
    /// Preserved layout part path when round-tripping a deck that uses non-standard custom layouts.
    var customLayoutPartPath: String?
    public var title: String?
    public var subtitle: String?
    public var elements: [SlideElement] {
        didSet { deferredLayout = nil }
    }
    public var background: Background?
    public var transition: Transition?
    public var notes: SpeakerNotes?
    public var isHidden: Bool
    public var showsMasterShapes: Bool
    /// Unmodeled slide-level child elements (e.g. `<p:timing>`, `<p:extLst>`) preserved on round-trip.
    var preservedSlideNodes: [SwiftOfficeCore.XMLElement] = []
    /// Original slide part path when loaded from an existing archive, used to preserve custom comments/relationships.
    var sourcePartPath: String?
    /// Deferred layout closure used when a declarative slide without an explicit `slideSize` is placed into a non-16:9 or custom-themed `Presentation`.
    var deferredLayout: (@Sendable (SlideSize, Theme) -> [SlideElement])?

    private enum CodingKeys: String, CodingKey {
        case id
        case layout
        case title
        case subtitle
        case elements
        case background
        case transition
        case notes
        case isHidden
        case showsMasterShapes
    }

    public init(
        id: SlideID = SlideID(),
        layout: SlideLayoutKind = .blank,
        title: String? = nil,
        subtitle: String? = nil,
        elements: [SlideElement] = [],
        background: Background? = nil,
        transition: Transition? = nil,
        notes: SpeakerNotes? = nil,
        isHidden: Bool = false,
        showsMasterShapes: Bool = true
    ) {
        self.id = id
        self.layout = layout
        self.customLayoutPartPath = nil
        self.title = title
        self.subtitle = subtitle
        self.elements = elements
        self.background = background
        self.transition = transition
        self.notes = notes
        self.isHidden = isHidden
        self.showsMasterShapes = showsMasterShapes
        self.preservedSlideNodes = []
        self.sourcePartPath = nil
        self.deferredLayout = nil
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(SlideID.self, forKey: .id)
        self.layout = try container.decode(SlideLayoutKind.self, forKey: .layout)
        self.customLayoutPartPath = nil
        self.title = try container.decodeIfPresent(String.self, forKey: .title)
        self.subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        self.elements = try container.decode([SlideElement].self, forKey: .elements)
        self.background = try container.decodeIfPresent(Background.self, forKey: .background)
        self.transition = try container.decodeIfPresent(Transition.self, forKey: .transition)
        self.notes = try container.decodeIfPresent(SpeakerNotes.self, forKey: .notes)
        self.isHidden = try container.decode(Bool.self, forKey: .isHidden)
        self.showsMasterShapes = try container.decode(Bool.self, forKey: .showsMasterShapes)
        self.preservedSlideNodes = []
        self.sourcePartPath = nil
        self.deferredLayout = nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(layout, forKey: .layout)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encodeIfPresent(subtitle, forKey: .subtitle)
        try container.encode(elements, forKey: .elements)
        try container.encodeIfPresent(background, forKey: .background)
        try container.encodeIfPresent(transition, forKey: .transition)
        try container.encodeIfPresent(notes, forKey: .notes)
        try container.encode(isHidden, forKey: .isHidden)
        try container.encode(showsMasterShapes, forKey: .showsMasterShapes)
    }

    public static func == (lhs: Slide, rhs: Slide) -> Bool {
        lhs.id == rhs.id
            && lhs.layout == rhs.layout
            && lhs.customLayoutPartPath == rhs.customLayoutPartPath
            && lhs.title == rhs.title
            && lhs.subtitle == rhs.subtitle
            && lhs.elements == rhs.elements
            && lhs.background == rhs.background
            && lhs.transition == rhs.transition
            && lhs.notes == rhs.notes
            && lhs.isHidden == rhs.isHidden
            && lhs.showsMasterShapes == rhs.showsMasterShapes
            && lhs.preservedSlideNodes == rhs.preservedSlideNodes
            && lhs.sourcePartPath == rhs.sourcePartPath
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(layout)
        hasher.combine(customLayoutPartPath)
        hasher.combine(title)
        hasher.combine(subtitle)
        hasher.combine(elements)
        hasher.combine(background)
        hasher.combine(transition)
        hasher.combine(notes)
        hasher.combine(isHidden)
        hasher.combine(showsMasterShapes)
        hasher.combine(preservedSlideNodes)
        hasher.combine(sourcePartPath)
    }
}
