import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

/// Text for the speaker below a slide. Can be written as a string literal.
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

/// A comment on a slide.
///
/// `==` compares author, initials, text, position and date.
public struct SlideComment: Sendable, Hashable, Codable, CustomStringConvertible {
    public var author: String
    public var initials: String
    public var text: String
    /// Where the marker stands, measured from the top-left corner of the slide.
    public var position: OfficePoint
    /// In UTC and whole seconds.
    public var date: Date? {
        get { timestamp.flatMap(OPCPackage.parseW3CDTF) }
        set { timestamp = newValue.map(OPCPackage.formatW3CDTF) }
    }
    var timestamp: String?
    /// Author and number in the file it was read from. Two people can have the same name.
    var source: Source?

    struct Source: Sendable, Hashable {
        let authorID: UInt32
        let index: UInt32
    }

    private enum CodingKeys: String, CodingKey {
        case author, initials, text, position
        case timestamp = "date"
    }

    public init(
        author: String,
        initials: String = "",
        text: String,
        position: OfficePoint = .zero,
        date: Date? = nil
    ) {
        self.author = author
        self.initials = initials
        self.text = text
        self.position = position
        self.timestamp = date.map(OPCPackage.formatW3CDTF)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.author.isExactly(rhs.author) && lhs.initials.isExactly(rhs.initials) && lhs.text.isExactly(rhs.text)
            && lhs.position == rhs.position && lhs.date == rhs.date
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(author)
        hasher.combine(initials)
        hasher.combine(text)
        hasher.combine(position)
        hasher.combine(date)
    }

    public var description: String {
        "SlideComment(\(author): \(text))"
    }
}

/// One slide: title, content, background, notes and comments.
///
/// `==` compares the public properties, including `id`. Animations and other content that is only kept for saving do
/// not count.
public struct Slide: Sendable, Hashable, Codable, CustomStringConvertible {
    /// What fills the slide behind its elements.
    public enum Background: Sendable, Hashable, Codable {
        case solid(OfficeColor)
        /// The angle is in degrees, clockwise: 0 runs from left to right, 90 from top to bottom.
        case linearGradient(stops: [GradientStop], angleDegrees: Double = 90)
        /// Starts at the center, which is given as a fraction of the slide: 0 is the left or top edge, 1 the right or
        /// bottom.
        case radialGradient(stops: [GradientStop], centerX: Double = 0.5, centerY: Double = 0.5)
        /// Like `radialGradient`, with rectangles in place of circles.
        case rectangularGradient(stops: [GradientStop], centerX: Double = 0.5, centerY: Double = 0.5)
        /// Stretched to the size of the slide. The opacity goes from 0 (invisible) to 100.
        case picture(ImageAsset, opacityPercent: Double = 100)
    }

    /// How a slide appears during a slide show, and when the next one follows.
    public struct Transition: Sendable, Hashable, Codable {
        /// Kind of transition.
        public enum Effect: String, Sendable, Hashable, Codable, CaseIterable {
            case none
            case fade
            /// The slide appears at once.
            case cut
            case push
            case wipe
            case split
            case dissolve
            /// Moves objects from their old to their new place. Older versions of PowerPoint show a fade instead.
            case morph
        }

        /// Direction of `push` and `wipe`.
        public enum Direction: String, Sendable, Hashable, Codable, CaseIterable {
            case left = "l"
            case right = "r"
            case up = "u"
            case down = "d"
        }

        /// Direction of the line at which `split` divides the slide.
        public enum Orientation: String, Sendable, Hashable, Codable, CaseIterable {
            case horizontal = "horz"
            case vertical = "vert"
        }

        /// Whether `split` starts at the edges or in the middle.
        public enum SplitDirection: String, Sendable, Hashable, Codable, CaseIterable {
            case inward = "in"
            case outward = "out"
        }

        /// What `morph` moves: whole objects, words or characters.
        public enum MorphOption: String, Sendable, Hashable, Codable, CaseIterable {
            case byObject
            case byWord
            case byChar
        }

        public var effect: Effect
        public var durationMilliseconds: Int
        /// Whether a click leads to the next slide.
        public var advancesOnClick: Bool
        /// Time after which the next slide follows on its own. `nil` waits for a click.
        public var advanceAfterMilliseconds: Int?
        /// For `push` and `wipe`. `nil` takes the default of PowerPoint.
        public var direction: Direction?
        /// For `split`.
        public var orientation: Orientation?
        /// For `split`.
        public var splitDirection: SplitDirection?
        /// For `fade` and `cut`: shows black between the slides.
        public var goesThroughBlack: Bool
        /// For `morph`. `nil` moves whole objects.
        public var morphOption: MorphOption?

        private enum CodingKeys: String, CodingKey {
            case effect
            case durationMilliseconds
            case advancesOnClick
            case advanceAfterMilliseconds
            case direction
            case orientation
            case splitDirection
            case goesThroughBlack
            case morphOption
        }

        public init(
            _ effect: Effect,
            durationMilliseconds: Int = 500,
            advancesOnClick: Bool = true,
            advanceAfterMilliseconds: Int? = nil,
            direction: Direction? = nil,
            orientation: Orientation? = nil,
            splitDirection: SplitDirection? = nil,
            goesThroughBlack: Bool = false,
            morphOption: MorphOption? = nil
        ) {
            self.effect = effect
            self.durationMilliseconds = max(0, durationMilliseconds)
            self.advancesOnClick = advancesOnClick
            self.advanceAfterMilliseconds = advanceAfterMilliseconds
            self.direction = direction
            self.orientation = orientation
            self.splitDirection = splitDirection
            self.goesThroughBlack = goesThroughBlack
            self.morphOption = morphOption
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.effect = try container.decode(Effect.self, forKey: .effect)
            self.durationMilliseconds = max(0, try container.decode(Int.self, forKey: .durationMilliseconds))
            self.advancesOnClick = try container.decode(Bool.self, forKey: .advancesOnClick)
            self.advanceAfterMilliseconds = try container.decodeIfPresent(Int.self, forKey: .advanceAfterMilliseconds)
            self.direction = try container.decodeIfPresent(Direction.self, forKey: .direction)
            self.orientation = try container.decodeIfPresent(Orientation.self, forKey: .orientation)
            self.splitDirection = try container.decodeIfPresent(SplitDirection.self, forKey: .splitDirection)
            self.goesThroughBlack = try container.decodeIfPresent(Bool.self, forKey: .goesThroughBlack) ?? false
            self.morphOption = try container.decodeIfPresent(MorphOption.self, forKey: .morphOption)
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(effect, forKey: .effect)
            try container.encode(durationMilliseconds, forKey: .durationMilliseconds)
            try container.encode(advancesOnClick, forKey: .advancesOnClick)
            try container.encodeIfPresent(advanceAfterMilliseconds, forKey: .advanceAfterMilliseconds)
            try container.encodeIfPresent(direction, forKey: .direction)
            try container.encodeIfPresent(orientation, forKey: .orientation)
            try container.encodeIfPresent(splitDirection, forKey: .splitDirection)
            if goesThroughBlack {
                try container.encode(true, forKey: .goesThroughBlack)
            }
            try container.encodeIfPresent(morphOption, forKey: .morphOption)
        }
    }

    /// Unique in the presentation. Links and sections refer to it. See `SlideID`.
    public var id: SlideID
    public var layout: SlideLayoutKind {
        didSet {
            deferredLayout = nil
            if layout != oldValue { customLayoutPartPath = nil }
        }
    }
    var customLayoutPartPath: String?
    var placeholderSources: [PlaceholderKey: PlaceholderSource] = [:]
    /// Text of the title placeholder. A slide without one gets it when you set a title.
    ///
    /// A title with its own look or position is also in `elements`. Setting this property then replaces the text there
    /// and keeps the look, and `nil` leaves the placeholder empty.
    public var title: String? {
        get { text(of: .title, stored: storedTitle) }
        set { setText(newValue, of: .title, stored: \.storedTitle) }
    }
    /// Text of the second placeholder of the layout, such as the subtitle of a title slide. Works like `title`.
    public var subtitle: String? {
        get { text(of: .subtitle, stored: storedSubtitle) }
        set { setText(newValue, of: .subtitle, stored: \.storedSubtitle) }
    }
    /// The title, if `elements` has no placeholder for it.
    var storedTitle: String?
    var storedSubtitle: String?
    /// Everything except title and subtitle, from back to front. A title or subtitle with its own look or position is
    /// listed here as well.
    public var elements: [PageElement] {
        didSet { deferredLayout = nil }
    }
    /// `nil` takes the background of the slide master.
    public var background: Background?
    public var transition: Transition?
    public var notes: SpeakerNotes?
    public var comments: [SlideComment]
    /// Skipped in a slide show. `pages()` and exports still include it.
    public var isHidden: Bool
    /// Whether shapes of the slide master, such as a logo, are visible.
    public var showsMasterShapes: Bool
    var preservedRootAttributes: [SwiftOfficeCore.XMLAttribute] = []
    var preservedSlideNodes: [SwiftOfficeCore.XMLElement] = []
    var sourcePartPath: String?
    var sourceIdentity: UUID?
    var isSourceCopy = false
    var preservedNumericSlideID: UInt32?
    var deferredLayout: (@Sendable (OfficeSize, Theme) -> [PageElement])?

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

    /// Without a `layout`, a slide that has nothing but a title and a subtitle is a title slide. Other slides with a
    /// title get the layout for a title only, and slides without one are blank.
    public init(
        id: SlideID = SlideID(),
        layout: SlideLayoutKind? = nil,
        title: String? = nil,
        subtitle: String? = nil,
        elements: [PageElement] = [],
        background: Background? = nil,
        transition: Transition? = nil,
        notes: SpeakerNotes? = nil,
        comments: [SlideComment] = [],
        isHidden: Bool = false,
        showsMasterShapes: Bool = true
    ) {
        self.id = id
        self.layout = layout ?? Self.layout(title: title, subtitle: subtitle, hasContent: !elements.isEmpty)
        self.customLayoutPartPath = nil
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
        if let title { self.title = title }
        if let subtitle { self.subtitle = subtitle }
    }

    private static func layout(title: String?, subtitle: String?, hasContent: Bool) -> SlideLayoutKind {
        guard title != nil else { return .blank }
        return subtitle != nil && !hasContent ? .titleSlide : .titleOnly
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(SlideID.self, forKey: .id)
        self.layout = try container.decode(SlideLayoutKind.self, forKey: .layout)
        self.customLayoutPartPath = nil
        self.elements = try container.decode([PageElement].self, forKey: .elements)
        self.background = try container.decodeIfPresent(Background.self, forKey: .background)
        self.transition = try container.decodeIfPresent(Transition.self, forKey: .transition)
        self.notes = try container.decodeIfPresent(SpeakerNotes.self, forKey: .notes)
        self.comments = try container.decodeIfPresent([SlideComment].self, forKey: .comments) ?? []
        self.isHidden = try container.decode(Bool.self, forKey: .isHidden)
        self.showsMasterShapes = try container.decode(Bool.self, forKey: .showsMasterShapes)
        self.preservedSlideNodes = []
        self.sourcePartPath = nil
        self.deferredLayout = nil
        if let title = try container.decodeIfPresent(String.self, forKey: .title) { self.title = title }
        if let subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle) { self.subtitle = subtitle }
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
            && lhs.title.isExactly(rhs.title)
            && lhs.subtitle.isExactly(rhs.subtitle)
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
