import SwiftOfficeCore
import Foundation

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
    public static let arrowRight = PresetGeometry("rightArrow")
    public static let arrowLeft = PresetGeometry("leftArrow")
    public static let arrowUp = PresetGeometry("upArrow")
    public static let arrowDown = PresetGeometry("downArrow")
    public static let chevron = PresetGeometry("chevron")
    public static let homePlate = PresetGeometry("homePlate")
    public static let callout = PresetGeometry("wedgeRoundRectCallout")
    public static let cloud = PresetGeometry("cloud")
    public static let heart = PresetGeometry("heart")
    public static let lightningBolt = PresetGeometry("lightningBolt")
    public static let donut = PresetGeometry("donut")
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
    public static let corner = PresetGeometry("corner")
    public static let lShape = PresetGeometry("corner")
    public static let diagStripe = PresetGeometry("diagStripe")
    public static let foldedCorner = PresetGeometry("foldedCorner")
    public static let bevel = PresetGeometry("bevel")
    public static let cube = PresetGeometry("cube")
    public static let can = PresetGeometry("can")
    public static let moon = PresetGeometry("moon")
    public static let sun = PresetGeometry("sun")
    public static let teardrop = PresetGeometry("teardrop")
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

public struct PlaceholderDescriptor: Sendable, Hashable, Codable {
    public var type: String?
    public var index: Int?
    public var size: String?
    public var orientation: String?

    public init(
        type: String? = nil,
        index: Int? = nil,
        size: String? = nil,
        orientation: String? = nil
    ) {
        self.type = type
        self.index = index
        self.size = size
        self.orientation = orientation
    }
}

public struct PreservedRelationship: Sendable, Hashable, Codable {
    public var oldId: String
    public var type: String
    public var target: String
    public var isExternal: Bool

    public init(oldId: String, type: String, target: String, isExternal: Bool = false) {
        self.oldId = oldId
        self.type = type
        self.target = target
        self.isExternal = isExternal
    }
}

public struct PreservedElement: Sendable, Hashable, Codable {
    public var shapeID: UInt32?
    public var name: String?
    public var frame: SlideFrame?
    public var xml: SwiftOfficeCore.XMLElement
    public var relationships: [PreservedRelationship]
    public var fallbackElements: [SlideElement]

    enum CodingKeys: String, CodingKey {
        case shapeID, name, frame, xml, relationships, fallbackElements
    }

    public init(
        name: String? = nil,
        frame: SlideFrame? = nil,
        xml: SwiftOfficeCore.XMLElement,
        relationships: [PreservedRelationship] = [],
        fallbackElements: [SlideElement] = [],
        shapeID: UInt32? = nil
    ) {
        self.shapeID = shapeID
        self.name = name
        self.frame = frame
        self.xml = xml
        self.relationships = relationships
        self.fallbackElements = fallbackElements
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.shapeID = try container.decodeIfPresent(UInt32.self, forKey: .shapeID)
        self.name = try container.decodeIfPresent(String.self, forKey: .name)
        self.frame = try container.decodeIfPresent(SlideFrame.self, forKey: .frame)
        self.xml = try container.decode(SwiftOfficeCore.XMLElement.self, forKey: .xml)
        self.relationships = try container.decodeIfPresent([PreservedRelationship].self, forKey: .relationships) ?? []
        self.fallbackElements = try container.decodeIfPresent([SlideElement].self, forKey: .fallbackElements) ?? []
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

public struct TextBox: Sendable, Hashable, Codable {
    public var shapeID: UInt32?
    public var name: String?
    public var frame: SlideFrame
    public var text: TextBody
    public var fill: FillStyle
    public var stroke: StrokeStyle?
    public var rotation: RotationAngle
    public var altText: String?
    public var hyperlink: SlideHyperlink?
    public var placeholder: PlaceholderDescriptor?

    public init(
        _ text: TextBody,
        frame: SlideFrame = .zero,
        fill: FillStyle = .none,
        stroke: StrokeStyle? = nil,
        rotation: RotationAngle = .zero,
        name: String? = nil,
        altText: String? = nil,
        hyperlink: SlideHyperlink? = nil,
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
        alignment: TextAlignment? = nil,
        frame: SlideFrame = .zero,
        fill: FillStyle = .none,
        stroke: StrokeStyle? = nil,
        autofit: TextAutofit = .none,
        name: String? = nil,
        altText: String? = nil,
        shapeID: UInt32? = nil
    ) {
        let body = TextBody(plainText, style: style, alignment: alignment, autofit: autofit)
        self.init(body, frame: frame, fill: fill, stroke: stroke, name: name, altText: altText, shapeID: shapeID)
    }
}

public struct AutoShape: Sendable, Hashable, Codable {
    public var shapeID: UInt32?
    public var name: String?
    public var frame: SlideFrame
    public var geometry: PresetGeometry
    public var customGeometry: CustomGeometry?
    public var adjustments: [String: Int]
    public var fill: FillStyle
    public var stroke: StrokeStyle?
    public var shadow: ShadowStyle?
    public var text: TextBody?
    public var rotation: RotationAngle
    public var isFlippedHorizontally: Bool
    public var isFlippedVertically: Bool
    public var altText: String?
    public var isDecorative: Bool
    public var hyperlink: SlideHyperlink?
    public var placeholder: PlaceholderDescriptor?

    public init(
        _ geometry: PresetGeometry = .rectangle,
        customGeometry: CustomGeometry? = nil,
        frame: SlideFrame = .zero,
        fill: FillStyle = .scheme(.accent1),
        stroke: StrokeStyle? = nil,
        shadow: ShadowStyle? = nil,
        text: TextBody? = nil,
        adjustments: [String: Int] = [:],
        rotation: RotationAngle = .zero,
        isFlippedHorizontally: Bool = false,
        isFlippedVertically: Bool = false,
        name: String? = nil,
        altText: String? = nil,
        isDecorative: Bool = false,
        hyperlink: SlideHyperlink? = nil,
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

    public init(
        customGeometry: CustomGeometry,
        frame: SlideFrame = .zero,
        fill: FillStyle = .scheme(.accent1),
        stroke: StrokeStyle? = nil,
        shadow: ShadowStyle? = nil,
        text: TextBody? = nil,
        adjustments: [String: Int] = [:],
        rotation: RotationAngle = .zero,
        isFlippedHorizontally: Bool = false,
        isFlippedVertically: Bool = false,
        name: String? = nil,
        altText: String? = nil,
        isDecorative: Bool = false,
        hyperlink: SlideHyperlink? = nil,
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
}

public enum MediaKind: String, Sendable, Hashable, Codable {
    case video
    case audio
}

public struct PictureMedia: Sendable, Hashable, Codable {
    public var kind: MediaKind
    public var data: Data?
    public var externalTarget: String?
    public var suggestedFileName: String?
    public var contentType: String?
    public var hasStandardMediaTag: Bool
    public var hasP14MediaExtension: Bool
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

public struct Picture: Sendable, Hashable, Codable {
    public var shapeID: UInt32?
    public var name: String?
    public var frame: SlideFrame
    public var image: ImageAsset
    public var placement: ImagePlacement
    public var crop: ImageCrop
    public var maskGeometry: PresetGeometry
    public var stroke: StrokeStyle?
    public var shadow: ShadowStyle?
    public var opacityPercent: Double
    public var rotation: RotationAngle
    public var altText: String?
    public var isDecorative: Bool
    public var hyperlink: SlideHyperlink?
    public var placeholder: PlaceholderDescriptor?
    public var media: PictureMedia?

    public init(
        _ image: ImageAsset,
        frame: SlideFrame = .zero,
        placement: ImagePlacement = .fit,
        crop: ImageCrop = .none,
        maskGeometry: PresetGeometry = .rectangle,
        stroke: StrokeStyle? = nil,
        shadow: ShadowStyle? = nil,
        opacityPercent: Double = 100,
        rotation: RotationAngle = .zero,
        name: String? = nil,
        altText: String? = nil,
        isDecorative: Bool = false,
        hyperlink: SlideHyperlink? = nil,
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
}

public struct Connector: Sendable, Hashable, Codable {
    public var shapeID: UInt32?
    public var name: String?
    public var frame: SlideFrame
    public var presetGeometry: String
    public var stroke: StrokeStyle
    public var rotation: RotationAngle
    public var adjustments: [String: Int]
    public var isFlippedHorizontally: Bool
    public var isFlippedVertically: Bool

    private enum CodingKeys: String, CodingKey {
        case shapeID, name, frame, presetGeometry, stroke, rotation, adjustments
        case isFlippedHorizontally, isFlippedVertically
    }

    public init(
        from start: SlidePoint,
        to end: SlidePoint,
        presetGeometry: String = "line",
        stroke: StrokeStyle = StrokeStyle(width: .pt(1.5), color: .scheme(.accent1), tailArrow: .triangle),
        name: String? = nil,
        shapeID: UInt32? = nil
    ) {
        let minX = min(start.x, end.x)
        let minY = min(start.y, end.y)
        let width = max(.zero, max(start.x, end.x) - minX)
        let height = max(.zero, max(start.y, end.y) - minY)
        self.shapeID = shapeID
        self.name = name
        self.frame = SlideFrame(x: minX, y: minY, width: width, height: height)
        self.presetGeometry = presetGeometry
        self.stroke = stroke
        self.rotation = .zero
        self.adjustments = [:]
        self.isFlippedHorizontally = end.x < start.x
        self.isFlippedVertically = end.y < start.y
    }

    public init(
        frame: SlideFrame,
        presetGeometry: String = "line",
        stroke: StrokeStyle = StrokeStyle(),
        rotation: RotationAngle = .zero,
        adjustments: [String: Int] = [:],
        isFlippedHorizontally: Bool = false,
        isFlippedVertically: Bool = false,
        name: String? = nil,
        shapeID: UInt32? = nil
    ) {
        self.shapeID = shapeID
        self.name = name
        self.frame = frame
        self.presetGeometry = presetGeometry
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
        self.frame = try container.decode(SlideFrame.self, forKey: .frame)
        self.presetGeometry = try container.decode(String.self, forKey: .presetGeometry)
        self.stroke = try container.decode(StrokeStyle.self, forKey: .stroke)
        self.rotation = try container.decodeIfPresent(RotationAngle.self, forKey: .rotation) ?? .zero
        self.adjustments = try container.decodeIfPresent([String: Int].self, forKey: .adjustments) ?? [:]
        self.isFlippedHorizontally = try container.decode(Bool.self, forKey: .isFlippedHorizontally)
        self.isFlippedVertically = try container.decode(Bool.self, forKey: .isFlippedVertically)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(shapeID, forKey: .shapeID)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encode(frame, forKey: .frame)
        try container.encode(presetGeometry, forKey: .presetGeometry)
        try container.encode(stroke, forKey: .stroke)
        if rotation != .zero {
            try container.encode(rotation, forKey: .rotation)
        }
        if !adjustments.isEmpty {
            try container.encode(adjustments, forKey: .adjustments)
        }
        try container.encode(isFlippedHorizontally, forKey: .isFlippedHorizontally)
        try container.encode(isFlippedVertically, forKey: .isFlippedVertically)
    }
}

public struct ShapeGroup: Sendable, Hashable, Codable {
    public var shapeID: UInt32?
    public var name: String?
    public var frame: SlideFrame
    public var childCoordinateFrame: SlideFrame?
    public var elements: [SlideElement]
    public var rotation: RotationAngle
    public var isFlippedHorizontally: Bool
    public var isFlippedVertically: Bool
    public var altText: String?

    private enum CodingKeys: String, CodingKey {
        case shapeID, name, frame, childCoordinateFrame, elements, rotation
        case isFlippedHorizontally, isFlippedVertically, altText
    }

    public init(
        frame: SlideFrame,
        childCoordinateFrame: SlideFrame? = nil,
        elements: [SlideElement],
        rotation: RotationAngle = .zero,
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
        self.frame = try container.decode(SlideFrame.self, forKey: .frame)
        self.childCoordinateFrame = try container.decodeIfPresent(SlideFrame.self, forKey: .childCoordinateFrame)
        self.elements = try container.decode([SlideElement].self, forKey: .elements)
        self.rotation = try container.decode(RotationAngle.self, forKey: .rotation)
        self.isFlippedHorizontally = try container.decodeIfPresent(Bool.self, forKey: .isFlippedHorizontally) ?? false
        self.isFlippedVertically = try container.decodeIfPresent(Bool.self, forKey: .isFlippedVertically) ?? false
        self.altText = try container.decodeIfPresent(String.self, forKey: .altText)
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
    }
}

public struct TableElement: Sendable, Hashable, Codable {
    public var shapeID: UInt32?
    public var name: String?
    public var frame: SlideFrame
    public var table: SlideTable
    public var altText: String?

    public init(
        _ table: SlideTable,
        frame: SlideFrame = .zero,
        name: String? = nil,
        altText: String? = nil,
        shapeID: UInt32? = nil
    ) {
        self.shapeID = shapeID
        self.name = name
        self.frame = frame
        self.table = table
        self.altText = altText
    }
}

public struct ChartElement: Sendable, Hashable, Codable {
    public var shapeID: UInt32?
    public var name: String?
    public var frame: SlideFrame
    public var chart: SlideChart
    public var altText: String?
    package var preservedChartRelationships: [PreservedRelationship]

    private enum CodingKeys: String, CodingKey {
        case shapeID, name, frame, chart, altText
    }

    public init(
        _ chart: SlideChart,
        frame: SlideFrame = .zero,
        name: String? = nil,
        altText: String? = nil,
        shapeID: UInt32? = nil
    ) {
        self.shapeID = shapeID
        self.name = name
        self.frame = frame
        self.chart = chart
        self.altText = altText
        self.preservedChartRelationships = []
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.shapeID = try container.decodeIfPresent(UInt32.self, forKey: .shapeID)
        self.name = try container.decodeIfPresent(String.self, forKey: .name)
        self.frame = try container.decode(SlideFrame.self, forKey: .frame)
        self.chart = try container.decode(SlideChart.self, forKey: .chart)
        self.altText = try container.decodeIfPresent(String.self, forKey: .altText)
        self.preservedChartRelationships = []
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
            && lhs.name == rhs.name
            && lhs.frame == rhs.frame
            && lhs.chart == rhs.chart
            && lhs.altText == rhs.altText
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(shapeID)
        hasher.combine(name)
        hasher.combine(frame)
        hasher.combine(chart)
        hasher.combine(altText)
    }
}

public indirect enum SlideElement: Sendable, Hashable, Codable {
    case textBox(TextBox)
    case shape(AutoShape)
    case picture(Picture)
    case table(TableElement)
    case chart(ChartElement)
    case connector(Connector)
    case group(ShapeGroup)
    case preserved(PreservedElement)

    public var frame: SlideFrame? {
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

    public var shapeID: UInt32? {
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
