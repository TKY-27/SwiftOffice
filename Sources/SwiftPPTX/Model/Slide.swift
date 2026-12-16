import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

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

public struct SlideComment: Sendable, Hashable, Codable, CustomStringConvertible {
    public var authorName: String
    public var authorInitials: String
    public var text: String
    public var position: SlidePoint
    public var createdAt: String?

    public init(
        authorName: String,
        authorInitials: String = "",
        text: String,
        position: SlidePoint = .zero,
        createdAt: String? = nil
    ) {
        self.authorName = authorName
        self.authorInitials = authorInitials
        self.text = text
        self.position = position
        self.createdAt = createdAt
    }

    public var description: String {
        "SlideComment(\(authorName): \(text))"
    }
}

public struct Slide: Sendable, Hashable, Codable, CustomStringConvertible {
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

        public enum Direction: String, Sendable, Hashable, Codable, CaseIterable {
            case left = "l"
            case right = "r"
            case up = "u"
            case down = "d"
            case leftUp = "lu"
            case rightUp = "ru"
            case leftDown = "ld"
            case rightDown = "rd"
        }

        public enum Orientation: String, Sendable, Hashable, Codable, CaseIterable {
            case horizontal = "horz"
            case vertical = "vert"
        }

        public enum SplitDirection: String, Sendable, Hashable, Codable, CaseIterable {
            case inward = "in"
            case outward = "out"
        }

        public enum MorphOption: String, Sendable, Hashable, Codable, CaseIterable {
            case byObject
            case byWord
            case byChar
        }

        public var effect: Effect
        public var durationMilliseconds: Int
        public var advanceOnClick: Bool
        public var advanceAfterMilliseconds: Int?
        public var direction: Direction?
        public var orientation: Orientation?
        public var splitDirection: SplitDirection?
        public var throughBlack: Bool
        public var morphOption: MorphOption?

        private enum CodingKeys: String, CodingKey {
            case effect
            case durationMilliseconds
            case advanceOnClick
            case advanceAfterMilliseconds
            case direction
            case orientation
            case splitDirection
            case throughBlack
            case morphOption
        }

        public init(
            _ effect: Effect,
            durationMilliseconds: Int = 500,
            advanceOnClick: Bool = true,
            advanceAfterMilliseconds: Int? = nil,
            direction: Direction? = nil,
            orientation: Orientation? = nil,
            splitDirection: SplitDirection? = nil,
            throughBlack: Bool = false,
            morphOption: MorphOption? = nil
        ) {
            self.effect = effect
            self.durationMilliseconds = max(0, durationMilliseconds)
            self.advanceOnClick = advanceOnClick
            self.advanceAfterMilliseconds = advanceAfterMilliseconds
            self.direction = direction
            self.orientation = orientation
            self.splitDirection = splitDirection
            self.throughBlack = throughBlack
            self.morphOption = morphOption
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.effect = try container.decode(Effect.self, forKey: .effect)
            self.durationMilliseconds = max(0, try container.decode(Int.self, forKey: .durationMilliseconds))
            self.advanceOnClick = try container.decode(Bool.self, forKey: .advanceOnClick)
            self.advanceAfterMilliseconds = try container.decodeIfPresent(Int.self, forKey: .advanceAfterMilliseconds)
            self.direction = try container.decodeIfPresent(Direction.self, forKey: .direction)
            self.orientation = try container.decodeIfPresent(Orientation.self, forKey: .orientation)
            self.splitDirection = try container.decodeIfPresent(SplitDirection.self, forKey: .splitDirection)
            self.throughBlack = try container.decodeIfPresent(Bool.self, forKey: .throughBlack) ?? false
            self.morphOption = try container.decodeIfPresent(MorphOption.self, forKey: .morphOption)
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(effect, forKey: .effect)
            try container.encode(durationMilliseconds, forKey: .durationMilliseconds)
            try container.encode(advanceOnClick, forKey: .advanceOnClick)
            try container.encodeIfPresent(advanceAfterMilliseconds, forKey: .advanceAfterMilliseconds)
            try container.encodeIfPresent(direction, forKey: .direction)
            try container.encodeIfPresent(orientation, forKey: .orientation)
            try container.encodeIfPresent(splitDirection, forKey: .splitDirection)
            if throughBlack {
                try container.encode(true, forKey: .throughBlack)
            }
            try container.encodeIfPresent(morphOption, forKey: .morphOption)
        }
    }

    public var id: SlideID
    public var layout: SlideLayoutKind {
        didSet { deferredLayout = nil }
    }
    var customLayoutPartPath: String?
    public var title: String?
    public var subtitle: String?
    public var elements: [SlideElement] {
        didSet { deferredLayout = nil }
    }
    public var background: Background?
    public var transition: Transition?
    public var notes: SpeakerNotes?
    public var comments: [SlideComment]
    public var isHidden: Bool
    public var showsMasterShapes: Bool
    var preservedSlideNodes: [SwiftOfficeCore.XMLElement] = []
    var sourcePartPath: String?
    var preservedNumericSlideID: UInt32?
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
        case comments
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
        comments: [SlideComment] = [],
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
        self.comments = comments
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
        self.comments = try container.decodeIfPresent([SlideComment].self, forKey: .comments) ?? []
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
        if !comments.isEmpty {
            try container.encode(comments, forKey: .comments)
        }
        try container.encode(isHidden, forKey: .isHidden)
        try container.encode(showsMasterShapes, forKey: .showsMasterShapes)
    }

    public var description: String {
        let label = title.map { "\"\($0)\"" } ?? String(describing: layout)
        return "Slide(id: \(id.rawValue), title: \(label), elements: \(elements.count))"
    }

    public static func == (lhs: Slide, rhs: Slide) -> Bool {
        lhs.id == rhs.id
            && lhs.layout == rhs.layout
            && lhs.title == rhs.title
            && lhs.subtitle == rhs.subtitle
            && lhs.elements == rhs.elements
            && lhs.background == rhs.background
            && lhs.transition == rhs.transition
            && lhs.notes == rhs.notes
            && lhs.comments == rhs.comments
            && lhs.isHidden == rhs.isHidden
            && lhs.showsMasterShapes == rhs.showsMasterShapes
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(layout)
        hasher.combine(title)
        hasher.combine(subtitle)
        hasher.combine(elements)
        hasher.combine(background)
        hasher.combine(transition)
        hasher.combine(notes)
        hasher.combine(comments)
        hasher.combine(isHidden)
        hasher.combine(showsMasterShapes)
    }
}
