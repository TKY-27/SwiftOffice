import struct SwiftOfficeCore.XMLElement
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
    public var name: String?
    public var frame: SlideFrame?
    public var xml: XMLElement
    public var relationships: [PreservedRelationship]

    public init(
        name: String? = nil,
        frame: SlideFrame? = nil,
        xml: XMLElement,
        relationships: [PreservedRelationship] = []
    ) {
        self.name = name
        self.frame = frame
        self.xml = xml
        self.relationships = relationships
    }
}

public struct TextBox: Sendable, Hashable, Codable {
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
        placeholder: PlaceholderDescriptor? = nil
    ) {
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
        altText: String? = nil
    ) {
        let body = TextBody(plainText, style: style, alignment: alignment, autofit: autofit)
        self.init(body, frame: frame, fill: fill, stroke: stroke, name: name, altText: altText)
    }
}

public struct AutoShape: Sendable, Hashable, Codable {
    public var name: String?
    public var frame: SlideFrame
    public var geometry: PresetGeometry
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
        _ geometry: PresetGeometry,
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
        placeholder: PlaceholderDescriptor? = nil
    ) {
        self.name = name
        self.frame = frame
        self.geometry = geometry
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
}

public struct Picture: Sendable, Hashable, Codable {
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
        placeholder: PlaceholderDescriptor? = nil
    ) {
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
    }
}

public struct Connector: Sendable, Hashable, Codable {
    public var name: String?
    public var frame: SlideFrame
    public var presetGeometry: String
    public var stroke: StrokeStyle
    public var isFlippedHorizontally: Bool
    public var isFlippedVertically: Bool

    public init(
        from start: SlidePoint,
        to end: SlidePoint,
        presetGeometry: String = "line",
        stroke: StrokeStyle = StrokeStyle(width: .pt(1.5), color: .scheme(.accent1), tailArrow: .triangle),
        name: String? = nil
    ) {
        let minX = min(start.x, end.x)
        let minY = min(start.y, end.y)
        let width = max(.zero, max(start.x, end.x) - minX)
        let height = max(.zero, max(start.y, end.y) - minY)
        self.name = name
        self.frame = SlideFrame(x: minX, y: minY, width: width, height: height)
        self.presetGeometry = presetGeometry
        self.stroke = stroke
        self.isFlippedHorizontally = end.x < start.x
        self.isFlippedVertically = end.y < start.y
    }

    public init(
        frame: SlideFrame,
        presetGeometry: String = "line",
        stroke: StrokeStyle = StrokeStyle(),
        isFlippedHorizontally: Bool = false,
        isFlippedVertically: Bool = false,
        name: String? = nil
    ) {
        self.name = name
        self.frame = frame
        self.presetGeometry = presetGeometry
        self.stroke = stroke
        self.isFlippedHorizontally = isFlippedHorizontally
        self.isFlippedVertically = isFlippedVertically
    }
}

public struct ShapeGroup: Sendable, Hashable, Codable {
    public var name: String?
    public var frame: SlideFrame
    public var childCoordinateFrame: SlideFrame?
    public var elements: [SlideElement]
    public var rotation: RotationAngle
    public var altText: String?

    public init(
        frame: SlideFrame,
        childCoordinateFrame: SlideFrame? = nil,
        elements: [SlideElement],
        rotation: RotationAngle = .zero,
        name: String? = nil,
        altText: String? = nil
    ) {
        self.name = name
        self.frame = frame
        self.childCoordinateFrame = childCoordinateFrame
        self.elements = elements
        self.rotation = rotation
        self.altText = altText
    }
}

public struct TableElement: Sendable, Hashable, Codable {
    public var name: String?
    public var frame: SlideFrame
    public var table: SlideTable
    public var altText: String?

    public init(
        _ table: SlideTable,
        frame: SlideFrame = .zero,
        name: String? = nil,
        altText: String? = nil
    ) {
        self.name = name
        self.frame = frame
        self.table = table
        self.altText = altText
    }
}

public struct ChartElement: Sendable, Hashable, Codable {
    public var name: String?
    public var frame: SlideFrame
    public var chart: SlideChart
    public var altText: String?

    public init(
        _ chart: SlideChart,
        frame: SlideFrame = .zero,
        name: String? = nil,
        altText: String? = nil
    ) {
        self.name = name
        self.frame = frame
        self.chart = chart
        self.altText = altText
    }
}

public enum SlideElement: Sendable, Hashable, Codable {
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
}
