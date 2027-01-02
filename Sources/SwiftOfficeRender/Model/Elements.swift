import SwiftOfficeCore
import Foundation

/// A built-in shape of Office, by its name in the file format, such as `roundRect`.
///
/// Every name of the format can be used, also as a string literal. Names are not checked.
public struct PresetGeometry: Sendable, Hashable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    public var ooxmlName: String

    public init(_ ooxmlName: String) {
        self.ooxmlName = ooxmlName
    }

    public init(stringLiteral value: String) {
        self.ooxmlName = value
    }

    public var description: String { ooxmlName }

    public static let rectangle = PresetGeometry("rect")
    public static let roundedRectangle = PresetGeometry("roundRect")
    public static let snip1Rectangle = PresetGeometry("snip1Rect")
    public static let ellipse = PresetGeometry("ellipse")
    public static let triangle = PresetGeometry("triangle")
    public static let rightTriangle = PresetGeometry("rtTriangle")
    public static let diamond = PresetGeometry("diamond")
    public static let parallelogram = PresetGeometry("parallelogram")
    public static let trapezoid = PresetGeometry("trapezoid")
    public static let pentagon = PresetGeometry("pentagon")
    public static let hexagon = PresetGeometry("hexagon")
    public static let octagon = PresetGeometry("octagon")
    public static let star5 = PresetGeometry("star5")
    public static let rightArrow = PresetGeometry("rightArrow")
    public static let leftArrow = PresetGeometry("leftArrow")
    public static let upArrow = PresetGeometry("upArrow")
    public static let downArrow = PresetGeometry("downArrow")
    public static let chevron = PresetGeometry("chevron")
    /// An arrow-like pentagon with a flat left side.
    public static let homePlate = PresetGeometry("homePlate")
    /// A speech bubble with round corners.
    public static let callout = PresetGeometry("wedgeRoundRectCallout")
    public static let cloud = PresetGeometry("cloud")
    public static let heart = PresetGeometry("heart")
    public static let lightningBolt = PresetGeometry("lightningBolt")
    public static let donut = PresetGeometry("donut")
    /// A plus sign, the same as `mathPlus`.
    public static let plus = PresetGeometry("mathPlus")
    public static let line = PresetGeometry("line")
    public static let snip2SameRectangle = PresetGeometry("snip2SameRect")
    public static let snip2DiagRectangle = PresetGeometry("snip2DiagRect")
    public static let snipRoundRectangle = PresetGeometry("snipRoundRect")
    public static let round1Rectangle = PresetGeometry("round1Rect")
    public static let round2SameRectangle = PresetGeometry("round2SameRect")
    public static let round2DiagRectangle = PresetGeometry("round2DiagRect")
    public static let heptagon = PresetGeometry("heptagon")
    public static let decagon = PresetGeometry("decagon")
    public static let dodecagon = PresetGeometry("dodecagon")
    public static let star4 = PresetGeometry("star4")
    public static let star6 = PresetGeometry("star6")
    public static let star7 = PresetGeometry("star7")
    public static let star8 = PresetGeometry("star8")
    public static let star10 = PresetGeometry("star10")
    public static let star12 = PresetGeometry("star12")
    public static let star16 = PresetGeometry("star16")
    public static let star24 = PresetGeometry("star24")
    public static let star32 = PresetGeometry("star32")
    public static let leftRightArrow = PresetGeometry("leftRightArrow")
    public static let upDownArrow = PresetGeometry("upDownArrow")
    public static let quadArrow = PresetGeometry("quadArrow")
    public static let bentArrow = PresetGeometry("bentArrow")
    public static let uturnArrow = PresetGeometry("uturnArrow")
    public static let notchedRightArrow = PresetGeometry("notchedRightArrow")
    public static let stripedRightArrow = PresetGeometry("stripedRightArrow")
    public static let curvedRightArrow = PresetGeometry("curvedRightArrow")
    public static let curvedLeftArrow = PresetGeometry("curvedLeftArrow")
    public static let curvedUpArrow = PresetGeometry("curvedUpArrow")
    public static let curvedDownArrow = PresetGeometry("curvedDownArrow")
    public static let pie = PresetGeometry("pie")
    public static let chord = PresetGeometry("chord")
    public static let arc = PresetGeometry("arc")
    public static let blockArc = PresetGeometry("blockArc")
    public static let frame = PresetGeometry("frame")
    public static let halfFrame = PresetGeometry("halfFrame")
    /// An L shape.
    public static let corner = PresetGeometry("corner")
    /// The same as `corner`.
    public static let lShape = PresetGeometry("corner")
    public static let diagStripe = PresetGeometry("diagStripe")
    /// A sheet of paper with a folded corner.
    public static let foldedCorner = PresetGeometry("foldedCorner")
    public static let bevel = PresetGeometry("bevel")
    public static let cube = PresetGeometry("cube")
    /// A cylinder.
    public static let can = PresetGeometry("can")
    public static let moon = PresetGeometry("moon")
    public static let sun = PresetGeometry("sun")
    public static let teardrop = PresetGeometry("teardrop")
    /// A rectangle with corners that curve inwards.
    public static let plaque = PresetGeometry("plaque")
    public static let funnel = PresetGeometry("funnel")
    public static let gear6 = PresetGeometry("gear6")
    public static let gear9 = PresetGeometry("gear9")
    public static let leftBracket = PresetGeometry("leftBracket")
    public static let rightBracket = PresetGeometry("rightBracket")
    public static let leftBrace = PresetGeometry("leftBrace")
    public static let rightBrace = PresetGeometry("rightBrace")
    public static let bracketPair = PresetGeometry("bracketPair")
    public static let bracePair = PresetGeometry("bracePair")
    public static let mathPlus = PresetGeometry("mathPlus")
    public static let mathMinus = PresetGeometry("mathMinus")
    public static let mathMultiply = PresetGeometry("mathMultiply")
    public static let mathDivide = PresetGeometry("mathDivide")
    public static let mathEqual = PresetGeometry("mathEqual")
    public static let mathNotEqual = PresetGeometry("mathNotEqual")
    public static let flowChartProcess = PresetGeometry("flowChartProcess")
    public static let flowChartDecision = PresetGeometry("flowChartDecision")
    public static let flowChartInputOutput = PresetGeometry("flowChartInputOutput")
    public static let flowChartPredefinedProcess = PresetGeometry("flowChartPredefinedProcess")
    public static let flowChartDocument = PresetGeometry("flowChartDocument")
    public static let flowChartTerminator = PresetGeometry("flowChartTerminator")
    public static let flowChartPreparation = PresetGeometry("flowChartPreparation")
    public static let flowChartManualInput = PresetGeometry("flowChartManualInput")
    public static let flowChartConnector = PresetGeometry("flowChartConnector")
    public static let flowChartMagneticDisk = PresetGeometry("flowChartMagneticDisk")
    public static let actionButtonBlank = PresetGeometry("actionButtonBlank")
    public static let actionButtonHome = PresetGeometry("actionButtonHome")
    public static let actionButtonHelp = PresetGeometry("actionButtonHelp")
    public static let actionButtonInformation = PresetGeometry("actionButtonInformation")
    public static let actionButtonForwardNext = PresetGeometry("actionButtonForwardNext")
    public static let actionButtonBackPrevious = PresetGeometry("actionButtonBackPrevious")
    public static let actionButtonEnd = PresetGeometry("actionButtonEnd")
    public static let actionButtonBeginning = PresetGeometry("actionButtonBeginning")
    public static let actionButtonReturn = PresetGeometry("actionButtonReturn")
    public static let actionButtonDocument = PresetGeometry("actionButtonDocument")
    public static let actionButtonSound = PresetGeometry("actionButtonSound")
    public static let actionButtonMovie = PresetGeometry("actionButtonMovie")
}

/// Connects a shape to a placeholder of the slide layout, from which it takes position and style.
public struct PlaceholderDescriptor: Sendable, Hashable, Codable {
    /// What a placeholder is for. The raw value is the name in the file format. `validate()` reports others than these.
    public struct Kind: RawRepresentable, Sendable, Hashable, Codable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let title = Kind(rawValue: "title")
        /// The title of a title slide.
        public static let centeredTitle = Kind(rawValue: "ctrTitle")
        public static let subtitle = Kind(rawValue: "subTitle")
        public static let body = Kind(rawValue: "body")
        public static let date = Kind(rawValue: "dt")
        public static let slideNumber = Kind(rawValue: "sldNum")
        public static let footer = Kind(rawValue: "ftr")
        public static let header = Kind(rawValue: "hdr")
        /// Any content. The same as no kind.
        public static let content = Kind(rawValue: "obj")
        public static let chart = Kind(rawValue: "chart")
        public static let table = Kind(rawValue: "tbl")
        public static let clipArt = Kind(rawValue: "clipArt")
        public static let smartArt = Kind(rawValue: "dgm")
        public static let media = Kind(rawValue: "media")
        /// The picture of the slide on a page of notes.
        public static let slideImage = Kind(rawValue: "sldImg")
        public static let picture = Kind(rawValue: "pic")

        package static let known: Set<Kind> = [
            .title, .centeredTitle, .subtitle, .body, .date, .slideNumber, .footer, .header, .content, .chart, .table, .clipArt,
            .smartArt, .media, .slideImage, .picture
        ]
    }

    /// How much of the slide a placeholder takes.
    public enum Size: String, Sendable, Hashable, Codable, CaseIterable {
        case full, half, quarter
    }

    /// The direction of the text in a placeholder.
    public enum Orientation: String, Sendable, Hashable, Codable, CaseIterable {
        case horizontal = "horz"
        case vertical = "vert"
    }

    /// `nil` means content.
    public var kind: Kind?
    /// Number that tells placeholders of the same kind apart. It must match the layout.
    public var index: Int?
    public var size: Size?
    public var orientation: Orientation?

    public init(kind: Kind? = nil, index: Int? = nil, size: Size? = nil, orientation: Orientation? = nil) {
        self.kind = kind
        self.index = index
        self.size = size
        self.orientation = orientation
    }

    package var isTitle: Bool { kind == .title || kind == .centeredTitle }
}

package struct PreservedRelationship: Sendable, Hashable, Codable {
    package var oldId: String
    package var type: String
    package var target: String
    package var fragment: String?
    package var isExternal: Bool

    package init(oldId: String, type: String, target: String, fragment: String? = nil, isExternal: Bool = false) {
        self.oldId = oldId
        self.type = type
        self.target = target
        self.fragment = fragment
        self.isExternal = isExternal
    }
}

/// What the file says about a shape and no property shows.
struct ShapeFileMark: Sendable {
    /// Switched off in the selection pane.
    var isHidden = false
    var sourceSlide: UUID?
}

/// An object that SwiftOffice keeps but cannot edit, such as SmartArt. It is saved as it was read.
public struct PreservedElement: Sendable, Hashable, Codable {
    package var shapeID: UInt32?
    var fileMark = FromFile(value: ShapeFileMark())
    /// What the object belongs to in the structure of the document; see `PageElement.semantics`.
    var semantics = FromFile<[SemanticNode]>(value: [])
    public var name: String?
    /// Position on the slide, or `nil` when the file does not give one. Setting it moves the object.
    public var frame: OfficeFrame? {
        didSet { if let oldValue, let frame, oldValue != frame { moveFallback(from: oldValue, to: frame) } }
    }
    package var xml: SwiftOfficeCore.XMLElement
    package var relationships: [PreservedRelationship]
    /// Shapes that stand for the object when a page is drawn. They are not saved.
    public var fallbackElements: [PageElement]
    /// Paragraphs of a SmartArt object without a drawing. PowerPoint lays them out when it opens the file.
    package var undrawnText: [String] = []
    /// The entries of a SmartArt object, or `nil` for other objects. Saving keeps the object as it was read.
    public var smartArt: SmartArtDiagram? { diagram.value }
    package var diagram = FromFile<SmartArtDiagram?>(value: nil)

    enum CodingKeys: String, CodingKey {
        case shapeID, name, frame, xml, relationships, fallbackElements
    }

    package init(
        name: String? = nil,
        frame: OfficeFrame? = nil,
        xml: SwiftOfficeCore.XMLElement,
        relationships: [PreservedRelationship] = [],
        fallbackElements: [PageElement] = [],
        shapeID: UInt32? = nil
    ) {
        self.shapeID = shapeID
        self.name = name
        self.frame = frame
        self.xml = xml
        self.relationships = relationships
        self.fallbackElements = fallbackElements
    }

    /// The shapes that are drawn go with the object.
    private mutating func moveFallback(from old: OfficeFrame, to new: OfficeFrame) {
        let scaleX = old.width > .zero ? new.width.points / old.width.points : 1
        let scaleY = old.height > .zero ? new.height.points / old.height.points : 1
        for index in fallbackElements.indices {
            guard let frame = fallbackElements[index].frame, frame != .zero else { continue }
            fallbackElements[index].frame = frame == old ? new : OfficeFrame(
                x: new.x + (frame.x - old.x) * scaleX, y: new.y + (frame.y - old.y) * scaleY,
                width: frame.width * scaleX, height: frame.height * scaleY
            )
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.shapeID = try container.decodeIfPresent(UInt32.self, forKey: .shapeID)
        self.name = try container.decodeIfPresent(String.self, forKey: .name)
        self.frame = try container.decodeIfPresent(OfficeFrame.self, forKey: .frame)
        self.xml = try container.decode(SwiftOfficeCore.XMLElement.self, forKey: .xml)
        self.relationships = try container.decodeIfPresent([PreservedRelationship].self, forKey: .relationships) ?? []
        self.fallbackElements = try container.decodeIfPresent([PageElement].self, forKey: .fallbackElements) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(shapeID, forKey: .shapeID)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(frame, forKey: .frame)
        try container.encode(xml, forKey: .xml)
        try container.encode(relationships, forKey: .relationships)
        if !fallbackElements.isEmpty {
            try container.encode(fallbackElements, forKey: .fallbackElements)
        }
    }
}

/// A frame with text.
public struct TextBox: Sendable, Hashable, Codable {
    /// Transient layout information, independent of the user-visible shape name.
    enum ChartLabelRole: Sendable { case axis, data }
    var chartLabelRole = FromFile<ChartLabelRole?>(value: nil)

    /// Number of the shape on its slide, which animations refer to. `nil` gets one when the file is saved, and
    /// duplicates are renumbered.
    package var shapeID: UInt32?
    var fileMark = FromFile(value: ShapeFileMark())
    /// What the object belongs to in the structure of the document; see `PageElement.semantics`.
    var semantics = FromFile<[SemanticNode]>(value: [])
    /// Shown in the Selection Pane of Office. `nil` gets a name such as `TextBox 3`.
    public var name: String?
    /// `.zero` in a placeholder means the position of the layout.
    public var frame: OfficeFrame
    public var text: TextBody
    public var fill: OfficeFillStyle
    public var stroke: OfficeStrokeStyle?
    /// In degrees, clockwise.
    public var rotation: Double
    /// Description for people who cannot see the object.
    public var altText: String?
    public var hyperlink: OfficeHyperlink?
    public var placeholder: PlaceholderDescriptor?

    private enum CodingKeys: String, CodingKey {
        case shapeID, name, frame, text, fill, stroke, rotation, altText, hyperlink, placeholder
    }

    public init(
        _ text: TextBody,
        frame: OfficeFrame = .zero,
        fill: OfficeFillStyle = .none,
        stroke: OfficeStrokeStyle? = nil,
        rotation: Double = 0,
        name: String? = nil,
        altText: String? = nil,
        hyperlink: OfficeHyperlink? = nil,
        placeholder: PlaceholderDescriptor? = nil,
        shapeID: UInt32? = nil
    ) {
        self.shapeID = shapeID
        self.name = name
        self.frame = frame
        self.text = text
        self.fill = fill
        self.stroke = stroke
        self.rotation = rotation
        self.altText = altText
        self.hyperlink = hyperlink
        self.placeholder = placeholder
    }

    public init(
        _ plainText: String,
        style: TextStyle = .body,
        alignment: OfficeTextAlignment? = nil,
        frame: OfficeFrame = .zero,
        fill: OfficeFillStyle = .none,
        stroke: OfficeStrokeStyle? = nil,
        autofit: TextAutofit = .none,
        name: String? = nil,
        altText: String? = nil,
        shapeID: UInt32? = nil
    ) {
        let body = TextBody(plainText, style: style, alignment: alignment, autofit: autofit)
        self.init(body, frame: frame, fill: fill, stroke: stroke, name: name, altText: altText, shapeID: shapeID)
    }

    /// Also false for text that only differs in how its characters are encoded.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.shapeID == rhs.shapeID, lhs.name.isExactly(rhs.name), lhs.frame == rhs.frame else { return false }
        guard lhs.text == rhs.text, lhs.fill == rhs.fill, lhs.stroke == rhs.stroke, lhs.rotation == rhs.rotation else { return false }
        guard lhs.altText.isExactly(rhs.altText), lhs.hyperlink == rhs.hyperlink else { return false }
        return lhs.placeholder == rhs.placeholder
    }
}

/// A shape with an outline, a fill and optional text.
public struct AutoShape: Sendable, Hashable, Codable {
    package var shapeID: UInt32?
    var fileMark = FromFile(value: ShapeFileMark())
    /// What the object belongs to in the structure of the document; see `PageElement.semantics`.
    var semantics = FromFile<[SemanticNode]>(value: [])
    public var name: String?
    public var frame: OfficeFrame
    /// Ignored when `customGeometry` is set.
    public var geometry: PresetGeometry
    public var customGeometry: CustomGeometry?
    /// Positions of the yellow handles of a shape, by name. The unit depends on the shape, mostly 1/100,000 of the
    /// shorter side: `["adj": 50_000]` gives a rounded rectangle half circles as ends.
    public var adjustments: [String: Int]
    public var fill: OfficeFillStyle
    public var stroke: OfficeStrokeStyle?
    public var shadow: OfficeShadowStyle?
    public var text: TextBody?
    /// In degrees, clockwise.
    public var rotation: Double
    public var isFlippedHorizontally: Bool
    public var isFlippedVertically: Bool
    public var altText: String?
    /// Marks an object that carries no information. Screen readers skip it, and it needs no `altText`.
    public var isDecorative: Bool
    public var hyperlink: OfficeHyperlink?
    public var placeholder: PlaceholderDescriptor?

    private enum CodingKeys: String, CodingKey {
        case shapeID, name, frame, geometry, customGeometry, adjustments, fill, stroke, shadow, text, rotation
        case isFlippedHorizontally, isFlippedVertically, altText, isDecorative, hyperlink, placeholder
    }

    public init(
        _ geometry: PresetGeometry = .rectangle,
        customGeometry: CustomGeometry? = nil,
        frame: OfficeFrame = .zero,
        fill: OfficeFillStyle = .scheme(.accent1),
        stroke: OfficeStrokeStyle? = nil,
        shadow: OfficeShadowStyle? = nil,
        text: TextBody? = nil,
        adjustments: [String: Int] = [:],
        rotation: Double = 0,
        isFlippedHorizontally: Bool = false,
        isFlippedVertically: Bool = false,
        name: String? = nil,
        altText: String? = nil,
        isDecorative: Bool = false,
        hyperlink: OfficeHyperlink? = nil,
        placeholder: PlaceholderDescriptor? = nil,
        shapeID: UInt32? = nil
    ) {
        self.shapeID = shapeID
        self.name = name
        self.frame = frame
        self.geometry = geometry
        self.customGeometry = customGeometry
        self.adjustments = adjustments
        self.fill = fill
        self.stroke = stroke
        self.shadow = shadow
        self.text = text
        self.rotation = rotation
        self.isFlippedHorizontally = isFlippedHorizontally
        self.isFlippedVertically = isFlippedVertically
        self.altText = altText
        self.isDecorative = isDecorative
        self.hyperlink = hyperlink
        self.placeholder = placeholder
    }

    /// A shape with your own outline.
    public init(
        customGeometry: CustomGeometry,
        frame: OfficeFrame = .zero,
        fill: OfficeFillStyle = .scheme(.accent1),
        stroke: OfficeStrokeStyle? = nil,
        shadow: OfficeShadowStyle? = nil,
        text: TextBody? = nil,
        adjustments: [String: Int] = [:],
        rotation: Double = 0,
        isFlippedHorizontally: Bool = false,
        isFlippedVertically: Bool = false,
        name: String? = nil,
        altText: String? = nil,
        isDecorative: Bool = false,
        hyperlink: OfficeHyperlink? = nil,
        placeholder: PlaceholderDescriptor? = nil,
        shapeID: UInt32? = nil
    ) {
        self.init(
            .rectangle,
            customGeometry: customGeometry,
            frame: frame,
            fill: fill,
            stroke: stroke,
            shadow: shadow,
            text: text,
            adjustments: adjustments,
            rotation: rotation,
            isFlippedHorizontally: isFlippedHorizontally,
            isFlippedVertically: isFlippedVertically,
            name: name,
            altText: altText,
            isDecorative: isDecorative,
            hyperlink: hyperlink,
            placeholder: placeholder,
            shapeID: shapeID
        )
    }

    /// Also false for text that only differs in how its characters are encoded.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.shapeID == rhs.shapeID, lhs.name.isExactly(rhs.name), lhs.frame == rhs.frame else { return false }
        guard lhs.geometry == rhs.geometry, lhs.customGeometry == rhs.customGeometry else { return false }
        guard lhs.adjustments == rhs.adjustments, lhs.fill == rhs.fill, lhs.stroke == rhs.stroke else { return false }
        guard lhs.shadow == rhs.shadow, lhs.text == rhs.text, lhs.rotation == rhs.rotation else { return false }
        guard lhs.isFlippedHorizontally == rhs.isFlippedHorizontally else { return false }
        guard lhs.isFlippedVertically == rhs.isFlippedVertically, lhs.altText.isExactly(rhs.altText) else { return false }
        guard lhs.isDecorative == rhs.isDecorative, lhs.hyperlink == rhs.hyperlink else { return false }
        return lhs.placeholder == rhs.placeholder
    }
}

/// Whether a `PictureMedia` is a video or a sound.
public enum MediaKind: String, Sendable, Hashable, Codable {
    case video
    case audio
}

/// A video or sound that belongs to a picture. The picture is what the slide shows before it plays.
public struct PictureMedia: Sendable, Hashable, Codable {
    public var kind: MediaKind
    /// The media file. When it is `nil` or empty, `externalTarget` is used.
    public var data: Data?
    /// Address or path of a media file outside the presentation.
    public var externalTarget: String?
    /// Its extension, such as `mp4`, decides the type when `contentType` is `nil`.
    public var suggestedFileName: String?
    /// MIME type, such as `video/mp4`.
    public var contentType: String?
    /// Writes the reference that all versions of PowerPoint read. Keep it `true`.
    public var hasStandardMediaTag: Bool
    /// Writes the reference that PowerPoint 2010 and later use for embedded media. Keep it `true`.
    public var hasP14MediaExtension: Bool
    /// Plays the media with a click on the picture.
    public var hasMediaClickAction: Bool

    public init(
        kind: MediaKind,
        data: Data? = nil,
        externalTarget: String? = nil,
        suggestedFileName: String? = nil,
        contentType: String? = nil,
        hasStandardMediaTag: Bool = true,
        hasP14MediaExtension: Bool = true,
        hasMediaClickAction: Bool = true
    ) {
        self.kind = kind
        self.data = data
        self.externalTarget = externalTarget
        self.suggestedFileName = suggestedFileName
        self.contentType = contentType
        self.hasStandardMediaTag = hasStandardMediaTag
        self.hasP14MediaExtension = hasP14MediaExtension
        self.hasMediaClickAction = hasMediaClickAction
    }
}

/// A picture on a slide or page.
public struct Picture: Sendable, Hashable, Codable {
    package var shapeID: UInt32?
    var fileMark = FromFile(value: ShapeFileMark())
    /// What the object belongs to in the structure of the document; see `PageElement.semantics`.
    var semantics = FromFile<[SemanticNode]>(value: [])
    public var name: String?
    public var frame: OfficeFrame
    public var image: ImageAsset
    public var placement: ImagePlacement
    public var crop: ImageCrop
    /// Shape to which the picture is cut, such as `.ellipse`.
    public var maskGeometry: PresetGeometry
    public var stroke: OfficeStrokeStyle?
    public var shadow: OfficeShadowStyle?
    /// From 0 (invisible) to 100. The initializer limits it to this range.
    public var opacityPercent: Double
    /// In degrees, clockwise.
    public var rotation: Double
    public var altText: String?
    public var isDecorative: Bool
    public var hyperlink: OfficeHyperlink?
    public var placeholder: PlaceholderDescriptor?
    public var media: PictureMedia?
    /// Drawn without its colors, as the file says.
    package var isGrayscale: Bool {
        get { fileGrayscale.value }
        set { fileGrayscale.value = newValue }
    }
    private var fileGrayscale = FromFile(value: false)

    private enum CodingKeys: String, CodingKey {
        case shapeID, name, frame, image, placement, crop, maskGeometry, stroke, shadow, opacityPercent, rotation, altText
        case isDecorative, hyperlink, placeholder, media
    }

    public init(
        _ image: ImageAsset,
        frame: OfficeFrame = .zero,
        placement: ImagePlacement = .fit,
        crop: ImageCrop = .none,
        maskGeometry: PresetGeometry = .rectangle,
        stroke: OfficeStrokeStyle? = nil,
        shadow: OfficeShadowStyle? = nil,
        opacityPercent: Double = 100,
        rotation: Double = 0,
        name: String? = nil,
        altText: String? = nil,
        isDecorative: Bool = false,
        hyperlink: OfficeHyperlink? = nil,
        placeholder: PlaceholderDescriptor? = nil,
        media: PictureMedia? = nil,
        shapeID: UInt32? = nil
    ) {
        self.shapeID = shapeID
        self.name = name
        self.frame = frame
        self.image = image
        self.placement = placement
        self.crop = crop
        self.maskGeometry = maskGeometry
        self.stroke = stroke
        self.shadow = shadow
        self.opacityPercent = min(max(opacityPercent.isFinite ? opacityPercent : 100, 0), 100)
        self.rotation = rotation
        self.altText = altText
        self.isDecorative = isDecorative
        self.hyperlink = hyperlink
        self.placeholder = placeholder
        self.media = media
    }

    /// Also false for text that only differs in how its characters are encoded.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.shapeID == rhs.shapeID, lhs.name.isExactly(rhs.name), lhs.frame == rhs.frame else { return false }
        guard lhs.image == rhs.image, lhs.placement == rhs.placement, lhs.crop == rhs.crop else { return false }
        guard lhs.maskGeometry == rhs.maskGeometry, lhs.stroke == rhs.stroke, lhs.shadow == rhs.shadow else { return false }
        guard lhs.opacityPercent == rhs.opacityPercent, lhs.rotation == rhs.rotation else { return false }
        guard lhs.altText.isExactly(rhs.altText), lhs.isDecorative == rhs.isDecorative else { return false }
        return lhs.hyperlink == rhs.hyperlink && lhs.placeholder == rhs.placeholder && lhs.media == rhs.media
    }
}

/// A line between two points. It does not stick to shapes when they move.
public struct Connector: Sendable, Hashable, Codable {
    package var shapeID: UInt32?
    var fileMark = FromFile(value: ShapeFileMark())
    /// What the object belongs to in the structure of the document; see `PageElement.semantics`.
    var semantics = FromFile<[SemanticNode]>(value: [])
    public var name: String?
    /// Rectangle around the line. The line runs from the top-left to the bottom-right corner unless it is flipped.
    public var frame: OfficeFrame
    /// Name in the file format, such as `line`, `straightConnector1` or `bentConnector3`.
    public var geometry: PresetGeometry
    public var stroke: OfficeStrokeStyle
    /// In degrees, clockwise.
    public var rotation: Double
    public var adjustments: [String: Int]
    public var isFlippedHorizontally: Bool
    public var isFlippedVertically: Bool

    private enum CodingKeys: String, CodingKey {
        case shapeID, name, frame, geometry, stroke, rotation, adjustments
        case isFlippedHorizontally, isFlippedVertically
    }

    /// A line with an arrow at `end`, unless `stroke` says otherwise.
    public init(
        from start: OfficePoint,
        to end: OfficePoint,
        geometry: PresetGeometry = "line",
        stroke: OfficeStrokeStyle = OfficeStrokeStyle(width: .pt(1.5), color: .scheme(.accent1), tailArrow: .triangle),
        name: String? = nil,
        shapeID: UInt32? = nil
    ) {
        let minX = min(start.x, end.x)
        let minY = min(start.y, end.y)
        let width = max(.zero, max(start.x, end.x) - minX)
        let height = max(.zero, max(start.y, end.y) - minY)
        self.shapeID = shapeID
        self.name = name
        self.frame = OfficeFrame(x: minX, y: minY, width: width, height: height)
        self.geometry = geometry
        self.stroke = stroke
        self.rotation = .zero
        self.adjustments = [:]
        self.isFlippedHorizontally = end.x < start.x
        self.isFlippedVertically = end.y < start.y
    }

    public init(
        frame: OfficeFrame,
        geometry: PresetGeometry = "line",
        stroke: OfficeStrokeStyle = OfficeStrokeStyle(),
        rotation: Double = 0,
        adjustments: [String: Int] = [:],
        isFlippedHorizontally: Bool = false,
        isFlippedVertically: Bool = false,
        name: String? = nil,
        shapeID: UInt32? = nil
    ) {
        self.shapeID = shapeID
        self.name = name
        self.frame = frame
        self.geometry = geometry
        self.stroke = stroke
        self.rotation = rotation
        self.adjustments = adjustments
        self.isFlippedHorizontally = isFlippedHorizontally
        self.isFlippedVertically = isFlippedVertically
        self.name = name
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.shapeID = try container.decodeIfPresent(UInt32.self, forKey: .shapeID)
        self.name = try container.decodeIfPresent(String.self, forKey: .name)
        self.frame = try container.decode(OfficeFrame.self, forKey: .frame)
        self.geometry = try container.decode(PresetGeometry.self, forKey: .geometry)
        self.stroke = try container.decode(OfficeStrokeStyle.self, forKey: .stroke)
        self.rotation = try container.decodeIfPresent(Double.self, forKey: .rotation) ?? 0
        self.adjustments = try container.decodeIfPresent([String: Int].self, forKey: .adjustments) ?? [:]
        self.isFlippedHorizontally = try container.decode(Bool.self, forKey: .isFlippedHorizontally)
        self.isFlippedVertically = try container.decode(Bool.self, forKey: .isFlippedVertically)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(shapeID, forKey: .shapeID)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encode(frame, forKey: .frame)
        try container.encode(geometry, forKey: .geometry)
        try container.encode(stroke, forKey: .stroke)
        if rotation != 0 {
            try container.encode(rotation, forKey: .rotation)
        }
        if !adjustments.isEmpty {
            try container.encode(adjustments, forKey: .adjustments)
        }
        try container.encode(isFlippedHorizontally, forKey: .isFlippedHorizontally)
        try container.encode(isFlippedVertically, forKey: .isFlippedVertically)
    }

    /// Also false for text that only differs in how its characters are encoded.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.shapeID == rhs.shapeID, lhs.name.isExactly(rhs.name), lhs.frame == rhs.frame else { return false }
        guard lhs.geometry == rhs.geometry, lhs.stroke == rhs.stroke, lhs.rotation == rhs.rotation else { return false }
        guard lhs.adjustments == rhs.adjustments, lhs.isFlippedHorizontally == rhs.isFlippedHorizontally else { return false }
        return lhs.isFlippedVertically == rhs.isFlippedVertically
    }
}

/// Shapes that move and scale together.
public struct ShapeGroup: Sendable, Hashable, Codable {
    package var shapeID: UInt32?
    var fileMark = FromFile(value: ShapeFileMark())
    /// What the object belongs to in the structure of the document; see `PageElement.semantics`.
    var semantics = FromFile<[SemanticNode]>(value: [])
    public var name: String?
    public var frame: OfficeFrame
    /// The area, in the coordinates of `elements`, that is scaled into `frame`. `nil` means that the elements use the
    /// same coordinates as the group itself.
    public var childCoordinateFrame: OfficeFrame?
    public var elements: [PageElement]
    /// In degrees, clockwise.
    public var rotation: Double
    public var isFlippedHorizontally: Bool
    public var isFlippedVertically: Bool
    public var altText: String?
    /// Cuts off what lies outside the frame. Only pages of sheets use it, for what goes on on the next page.
    package var clipsToFrame = false

    private enum CodingKeys: String, CodingKey {
        case shapeID, name, frame, childCoordinateFrame, elements, rotation
        case isFlippedHorizontally, isFlippedVertically, altText, clipsToFrame
    }

    public init(
        frame: OfficeFrame,
        childCoordinateFrame: OfficeFrame? = nil,
        elements: [PageElement],
        rotation: Double = 0,
        isFlippedHorizontally: Bool = false,
        isFlippedVertically: Bool = false,
        name: String? = nil,
        altText: String? = nil,
        shapeID: UInt32? = nil
    ) {
        self.shapeID = shapeID
        self.name = name
        self.frame = frame
        self.childCoordinateFrame = childCoordinateFrame
        self.elements = elements
        self.rotation = rotation
        self.isFlippedHorizontally = isFlippedHorizontally
        self.isFlippedVertically = isFlippedVertically
        self.altText = altText
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.shapeID = try container.decodeIfPresent(UInt32.self, forKey: .shapeID)
        self.name = try container.decodeIfPresent(String.self, forKey: .name)
        self.frame = try container.decode(OfficeFrame.self, forKey: .frame)
        self.childCoordinateFrame = try container.decodeIfPresent(OfficeFrame.self, forKey: .childCoordinateFrame)
        self.elements = try container.decode([PageElement].self, forKey: .elements)
        self.rotation = try container.decode(Double.self, forKey: .rotation)
        self.isFlippedHorizontally = try container.decodeIfPresent(Bool.self, forKey: .isFlippedHorizontally) ?? false
        self.isFlippedVertically = try container.decodeIfPresent(Bool.self, forKey: .isFlippedVertically) ?? false
        self.altText = try container.decodeIfPresent(String.self, forKey: .altText)
        self.clipsToFrame = try container.decodeIfPresent(Bool.self, forKey: .clipsToFrame) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(shapeID, forKey: .shapeID)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encode(frame, forKey: .frame)
        try container.encodeIfPresent(childCoordinateFrame, forKey: .childCoordinateFrame)
        try container.encode(elements, forKey: .elements)
        try container.encode(rotation, forKey: .rotation)
        if isFlippedHorizontally {
            try container.encode(true, forKey: .isFlippedHorizontally)
        }
        if isFlippedVertically {
            try container.encode(true, forKey: .isFlippedVertically)
        }
        try container.encodeIfPresent(altText, forKey: .altText)
        if clipsToFrame { try container.encode(true, forKey: .clipsToFrame) }
    }

    /// Also false for text that only differs in how its characters are encoded.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.shapeID == rhs.shapeID, lhs.name.isExactly(rhs.name), lhs.frame == rhs.frame else { return false }
        guard lhs.childCoordinateFrame == rhs.childCoordinateFrame, lhs.elements == rhs.elements else { return false }
        guard lhs.rotation == rhs.rotation, lhs.isFlippedHorizontally == rhs.isFlippedHorizontally else { return false }
        guard lhs.isFlippedVertically == rhs.isFlippedVertically, lhs.altText.isExactly(rhs.altText) else { return false }
        return lhs.clipsToFrame == rhs.clipsToFrame
    }
}

/// A table with its place on the slide.
public struct SlideTableElement: Sendable, Hashable, Codable {
    package var shapeID: UInt32?
    var fileMark = FromFile(value: ShapeFileMark())
    /// What the object belongs to in the structure of the document; see `PageElement.semantics`.
    var semantics = FromFile<[SemanticNode]>(value: [])
    public var name: String?
    public var frame: OfficeFrame
    public var table: SlideTable
    public var altText: String?

    private enum CodingKeys: String, CodingKey {
        case shapeID, name, frame, table, altText
    }

    /// Rows and columns are scaled to a `frame` with a size. Rows still grow with their text.
    public init(
        _ table: SlideTable,
        frame: OfficeFrame = .zero,
        name: String? = nil,
        altText: String? = nil,
        shapeID: UInt32? = nil
    ) {
        self.shapeID = shapeID
        self.name = name
        self.frame = frame
        self.table = table.fitted(to: frame.size)
        self.altText = altText
    }

    /// Also false for text that only differs in how its characters are encoded.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.shapeID == rhs.shapeID, lhs.name.isExactly(rhs.name), lhs.frame == rhs.frame else { return false }
        return lhs.table == rhs.table && lhs.altText.isExactly(rhs.altText)
    }
}

/// A chart with its place on the slide. Without a size it is saved as 6 × 4 inches.
///
/// A chart in an opened file has its data in a workbook as well. Saving changes only the cells of changed values, names
/// and categories there, and new ones go next to them. A cell is only overwritten if it holds what the chart showed, and
/// new values need empty cells. Otherwise the workbook stays as it is and `validate()` reports
/// `PPTX_CHART_WORKBOOK_NOT_UPDATED`: the slide shows your change, and "Edit Data" the data from before.
public struct ChartElement: Sendable, Hashable, Codable {
    package var shapeID: UInt32?
    var fileMark = FromFile(value: ShapeFileMark())
    /// What the object belongs to in the structure of the document; see `PageElement.semantics`.
    var semantics = FromFile<[SemanticNode]>(value: [])
    public var name: String?
    public var frame: OfficeFrame
    public var chart: OfficeChart
    public var altText: String?
    /// What the chart was read from. Not compared, and not in JSON.
    package var source: ChartSource?

    private enum CodingKeys: String, CodingKey {
        case shapeID, name, frame, chart, altText
    }

    public init(
        _ chart: OfficeChart,
        frame: OfficeFrame = .zero,
        name: String? = nil,
        altText: String? = nil,
        shapeID: UInt32? = nil
    ) {
        self.shapeID = shapeID
        self.name = name
        self.frame = frame
        self.chart = chart
        self.altText = altText
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.shapeID = try container.decodeIfPresent(UInt32.self, forKey: .shapeID)
        self.name = try container.decodeIfPresent(String.self, forKey: .name)
        self.frame = try container.decode(OfficeFrame.self, forKey: .frame)
        self.chart = try container.decode(OfficeChart.self, forKey: .chart)
        self.altText = try container.decodeIfPresent(String.self, forKey: .altText)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(shapeID, forKey: .shapeID)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encode(frame, forKey: .frame)
        try container.encode(chart, forKey: .chart)
        try container.encodeIfPresent(altText, forKey: .altText)
    }

    public static func == (lhs: ChartElement, rhs: ChartElement) -> Bool {
        lhs.shapeID == rhs.shapeID
            && lhs.name.isExactly(rhs.name)
            && lhs.frame == rhs.frame
            && lhs.chart == rhs.chart
            && lhs.altText.isExactly(rhs.altText)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(shapeID)
        hasher.combine(name)
        hasher.combine(frame)
        hasher.combine(chart)
        hasher.combine(altText)
    }
}

/// One object on a slide or page. Later elements cover earlier ones.
///
/// New cases can appear in minor versions, so write a `default` branch.
public indirect enum PageElement: Sendable, Hashable, Codable {
    case textBox(TextBox)
    case shape(AutoShape)
    case picture(Picture)
    case table(SlideTableElement)
    case chart(ChartElement)
    case connector(Connector)
    case group(ShapeGroup)
    /// Kept as it was read, because SwiftOffice has no model for it.
    case preserved(PreservedElement)

    /// `nil` only for preserved objects without a position. Setting `nil` does nothing.
    public var frame: OfficeFrame? {
        get {
            switch self {
            case .textBox(let v): return v.frame
            case .shape(let v): return v.frame
            case .picture(let v): return v.frame
            case .table(let v): return v.frame
            case .chart(let v): return v.frame
            case .connector(let v): return v.frame
            case .group(let v): return v.frame
            case .preserved(let v): return v.frame
            }
        }
        set {
            guard let newValue else { return }
            switch self {
            case .textBox(var v): v.frame = newValue; self = .textBox(v)
            case .shape(var v): v.frame = newValue; self = .shape(v)
            case .picture(var v): v.frame = newValue; self = .picture(v)
            case .table(var v): v.frame = newValue; self = .table(v)
            case .chart(var v): v.frame = newValue; self = .chart(v)
            case .connector(var v): v.frame = newValue; self = .connector(v)
            case .group(var v): v.frame = newValue; self = .group(v)
            case .preserved(var v): v.frame = newValue; self = .preserved(v)
            }
        }
    }

    public var name: String? {
        switch self {
        case .textBox(let v): return v.name
        case .shape(let v): return v.name
        case .picture(let v): return v.name
        case .table(let v): return v.name
        case .chart(let v): return v.name
        case .connector(let v): return v.name
        case .group(let v): return v.name
        case .preserved(let v): return v.name
        }
    }

    /// Hidden elements stay in the file and are not drawn.
    package var isHidden: Bool {
        get { fileMark.isHidden }
        set { fileMark.isHidden = newValue }
    }

    /// The slide that the shape was read from. Copies of the shape keep it, also on other slides.
    package var sourceSlide: UUID? {
        get { fileMark.sourceSlide }
        set { fileMark.sourceSlide = newValue }
    }

    private var fileMark: ShapeFileMark {
        get {
            switch self {
            case .textBox(let v): return v.fileMark.value
            case .shape(let v): return v.fileMark.value
            case .picture(let v): return v.fileMark.value
            case .table(let v): return v.fileMark.value
            case .chart(let v): return v.fileMark.value
            case .connector(let v): return v.fileMark.value
            case .group(let v): return v.fileMark.value
            case .preserved(let v): return v.fileMark.value
            }
        }
        set {
            switch self {
            case .textBox(var v): v.fileMark.value = newValue; self = .textBox(v)
            case .shape(var v): v.fileMark.value = newValue; self = .shape(v)
            case .picture(var v): v.fileMark.value = newValue; self = .picture(v)
            case .table(var v): v.fileMark.value = newValue; self = .table(v)
            case .chart(var v): v.fileMark.value = newValue; self = .chart(v)
            case .connector(var v): v.fileMark.value = newValue; self = .connector(v)
            case .group(var v): v.fileMark.value = newValue; self = .group(v)
            case .preserved(var v): v.fileMark.value = newValue; self = .preserved(v)
            }
        }
    }

    package var shapeID: UInt32? {
        get {
            switch self {
            case .textBox(let v): return v.shapeID
            case .shape(let v): return v.shapeID
            case .picture(let v): return v.shapeID
            case .table(let v): return v.shapeID
            case .chart(let v): return v.shapeID
            case .connector(let v): return v.shapeID
            case .group(let v): return v.shapeID
            case .preserved(let v): return v.shapeID
            }
        }
        set {
            switch self {
            case .textBox(var v): v.shapeID = newValue; self = .textBox(v)
            case .shape(var v): v.shapeID = newValue; self = .shape(v)
            case .picture(var v): v.shapeID = newValue; self = .picture(v)
            case .table(var v): v.shapeID = newValue; self = .table(v)
            case .chart(var v): v.shapeID = newValue; self = .chart(v)
            case .connector(var v): v.shapeID = newValue; self = .connector(v)
            case .group(var v): v.shapeID = newValue; self = .group(v)
            case .preserved(var v): v.shapeID = newValue; self = .preserved(v)
            }
        }
    }
}
