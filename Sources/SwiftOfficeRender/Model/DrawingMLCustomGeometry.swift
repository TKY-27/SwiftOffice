import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(CRT)
import CRT
#elseif canImport(ucrt)
import ucrt
#elseif canImport(WASILibc)
import WASILibc
#endif
import SwiftOfficeCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// MARK: - Custom Geometry Data Model (`a:custGeom` — ECMA-376 Part 1 §20.1.9.15)

/// One step in drawing the outline of a custom shape.
public enum PathCommand: Sendable, Hashable, Codable {
    case moveTo(GeometryPoint)
    case lineTo(GeometryPoint)
    /// Part of an ellipse from the current point: horizontal and vertical radius, start angle and swept angle. Angles
    /// are in 1/60,000 of a degree, clockwise from the right.
    case arcTo(
        wR: GeometryCoordinate,
        hR: GeometryCoordinate,
        stAng: GeometryCoordinate,
        swAng: GeometryCoordinate
    )
    case quadBezTo(control: GeometryPoint, end: GeometryPoint)
    case cubicBezTo(control1: GeometryPoint, control2: GeometryPoint, end: GeometryPoint)
    /// Draws a line back to the start of the outline.
    case close

    public static func moveTo(x: GeometryCoordinate, y: GeometryCoordinate) -> PathCommand {
        .moveTo(GeometryPoint(x: x, y: y))
    }

    public static func lineTo(x: GeometryCoordinate, y: GeometryCoordinate) -> PathCommand {
        .lineTo(GeometryPoint(x: x, y: y))
    }
}

/// One outline of a custom shape. The commands are drawn in a space of `width` × `height`, which is scaled to the
/// shape.
public struct CustomPath: Sendable, Hashable, Codable {
    /// Width of the drawing space. `nil` or 0 means the width of the shape in EMU.
    public var width: Int64?
    /// Height of the drawing space. `nil` or 0 means the height of the shape in EMU.
    public var height: Int64?
    public var fillMode: PathFillMode
    /// Whether Office may give the outline a depth in 3-D effects.
    public var allowsExtrusion: Bool
    /// Whether the outline is drawn with the line of the shape.
    public var isStroked: Bool
    public var commands: [PathCommand]

    public init(
        width: Int64? = nil,
        height: Int64? = nil,
        fillMode: PathFillMode = .norm,
        allowsExtrusion: Bool = true,
        isStroked: Bool = true,
        commands: [PathCommand] = []
    ) {
        self.width = width.map { max(0, $0) }
        self.height = height.map { max(0, $0) }
        self.fillMode = fillMode
        self.allowsExtrusion = allowsExtrusion
        self.isStroked = isStroked
        self.commands = commands
    }
}

/// The area for text inside a custom shape, in EMU from its top-left corner.
public struct CustomTextRect: Sendable, Hashable, Codable {
    public var left: GeometryCoordinate
    public var top: GeometryCoordinate
    public var right: GeometryCoordinate
    public var bottom: GeometryCoordinate

    public init(
        left: GeometryCoordinate,
        top: GeometryCoordinate,
        right: GeometryCoordinate,
        bottom: GeometryCoordinate
    ) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }
}

/// What is wrong with the drawing commands of a shape in a file. Opening a file does not throw it.
package enum CustomGeometryXMLParseError: Error, LocalizedError, Sendable, Equatable {
    /// The element is not a custom shape.
    case invalidRootElement(String)
    /// A command lacks one of its values.
    case missingRequiredAttribute(element: String, attribute: String)
    /// A command has too few or too many points.
    case invalidPointCount(command: String, expected: Int, actual: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidRootElement(let el): return "Invalid custom geometry root element: \(el)"
        case let .missingRequiredAttribute(el, attr): return "Missing required attribute \(attr) on <\(el)>"
        case let .invalidPointCount(cmd, exp, act): return "<\(cmd)> expected \(exp) point(s), got \(act)"
        }
    }
}

/// A shape with an outline of your own. Set it as `AutoShape.customGeometry`.
public struct CustomGeometry: Sendable, Hashable, Codable {
    /// Values that a user can change with the yellow handles. `AutoShape.adjustments` overrides them by name.
    public var adjustValues: [GeometryGuide]
    /// Calculated values, in order: a guide can use those before it.
    public var guides: [GeometryGuide]
    public var paths: [CustomPath]
    /// `nil` uses the whole shape.
    public var textRect: CustomTextRect?
    package var adjustHandlesXML: SwiftOfficeCore.XMLElement?
    package var connectionSitesXML: SwiftOfficeCore.XMLElement?

    private enum CodingKeys: String, CodingKey {
        case adjustValues, guides, paths, textRect, adjustHandlesXML, connectionSitesXML
    }

    public init(
        adjustValues: [GeometryGuide] = [],
        guides: [GeometryGuide] = [],
        paths: [CustomPath] = [],
        textRect: CustomTextRect? = nil
    ) {
        self.adjustValues = adjustValues
        self.guides = guides
        self.paths = paths
        self.textRect = textRect
        self.adjustHandlesXML = nil
        self.connectionSitesXML = nil
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.adjustValues = try container.decodeIfPresent([GeometryGuide].self, forKey: .adjustValues) ?? []
        self.guides = try container.decodeIfPresent([GeometryGuide].self, forKey: .guides) ?? []
        self.paths = try container.decodeIfPresent([CustomPath].self, forKey: .paths) ?? []
        self.textRect = try container.decodeIfPresent(CustomTextRect.self, forKey: .textRect)
        self.adjustHandlesXML = try container.decodeIfPresent(SwiftOfficeCore.XMLElement.self, forKey: .adjustHandlesXML)
        self.connectionSitesXML = try container.decodeIfPresent(SwiftOfficeCore.XMLElement.self, forKey: .connectionSitesXML)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(adjustValues, forKey: .adjustValues)
        try container.encode(guides, forKey: .guides)
        try container.encode(paths, forKey: .paths)
        try container.encodeIfPresent(textRect, forKey: .textRect)
        try container.encodeIfPresent(adjustHandlesXML, forKey: .adjustHandlesXML)
        try container.encodeIfPresent(connectionSitesXML, forKey: .connectionSitesXML)
    }

    /// Resolves all paths in `CustomGeometry` into `(width, height)` target point coordinates.
    ///
    /// Per ECMA-376 §20.1.9.15:
    /// - `<a:avLst>` and `<a:gdLst>` guides are evaluated in shape EMU space (`w = width * 12700`, `h = height * 12700`).
    /// - `<a:path w="..." h="...">` defines the local path coordinate system; when `w` or `h` is omitted or `<= 0`,
    ///   path coordinates are in shape EMU (`pathW = shapeWidthEMU`, `pathH = shapeHeightEMU`).
    /// - When a path specifies explicit `w` or `h` while a point or guide references built-in shape-EMU spatial
    ///   variables (`w`, `h`, `r`, `b`, `hc`, `vc`, `l`, `t`, `wd*`, `hd*`, `ss`, `ls`, `ssd*`), shape-EMU values
    ///   are normalized into path-local coordinates before target scaling.
    package func resolve(
        width: Double,
        height: Double,
        adjustOverrides: [String: Double] = [:]
    ) -> [ResolvedSubpath] {
        let targetW = max(0.0, DrawingMLUnits.sanitize(width))
        let targetH = max(0.0, DrawingMLUnits.sanitize(height))
        let shapeWidthEMU = targetW * DrawingMLUnits.emuPerPoint
        let shapeHeightEMU = targetH * DrawingMLUnits.emuPerPoint

        let shapeContext = DrawingMLGeometryEngine.evaluate(
            width: shapeWidthEMU,
            height: shapeHeightEMU,
            adjustValues: adjustValues,
            guides: guides,
            adjustOverrides: adjustOverrides
        )
        let emuVariables = Self.computeShapeEMUSpatialVariables(
            adjustValues: adjustValues,
            guides: guides,
            adjustOverrides: adjustOverrides
        )

        return paths.map { path in
            let hasExplicitW = (path.width ?? 0) > 0
            let hasExplicitH = (path.height ?? 0) > 0
            let pathW = hasExplicitW ? Double(path.width ?? 0) : shapeWidthEMU
            let pathH = hasExplicitH ? Double(path.height ?? 0) : shapeHeightEMU
            let scaleX = pathW > 0.0 ? (targetW / pathW) : 0.0
            let scaleY = pathH > 0.0 ? (targetH / pathH) : 0.0
            let emuToPathX = (hasExplicitW && shapeWidthEMU > 0.0) ? (pathW / shapeWidthEMU) : 1.0
            let emuToPathY = (hasExplicitH && shapeHeightEMU > 0.0) ? (pathH / shapeHeightEMU) : 1.0
            let resolver = PathCoordinateResolver(
                context: shapeContext,
                emuVariables: emuVariables,
                emuToPathX: emuToPathX,
                emuToPathY: emuToPathY
            )
            return Self.resolveSinglePath(path, resolver: resolver, scaleX: scaleX, scaleY: scaleY)
        }
    }

    private struct PathCoordinateResolver {
        let context: GeometryEvaluationContext
        let emuVariables: Set<String>
        let emuToPathX: Double
        let emuToPathY: Double

        func resolveX(_ coord: GeometryCoordinate) -> Double {
            let raw = context.resolve(coord)
            if case .guide(let name) = coord, emuVariables.contains(name) {
                return raw * emuToPathX
            }
            return raw
        }

        func resolveY(_ coord: GeometryCoordinate) -> Double {
            let raw = context.resolve(coord)
            if case .guide(let name) = coord, emuVariables.contains(name) {
                return raw * emuToPathY
            }
            return raw
        }

        func resolvePoint(_ point: GeometryPoint) -> ResolvedPoint {
            ResolvedPoint(x: resolveX(point.x), y: resolveY(point.y))
        }
    }

    private static let builtInAngleVariables: Set<String> = [
        "cd1", "cd2", "cd4", "cd8", "3cd4", "3cd8", "5cd8", "7cd8"
    ]

    private static func computeShapeEMUSpatialVariables(
        adjustValues: [GeometryGuide],
        guides: [GeometryGuide],
        adjustOverrides: [String: Double]
    ) -> Set<String> {
        var dims: [String: Int] = [:]
        for key in DrawingMLGeometryEngine.builtInVariables(width: 100, height: 100).keys
        where !builtInAngleVariables.contains(key) {
            dims[key] = 1
        }
        for adj in adjustValues where !adj.name.isEmpty {
            dims[adj.name] = inferFormulaEMUDimension(adj.formula, dims: dims)
        }
        for name in adjustOverrides.keys where !name.isEmpty {
            dims[name] = 0
        }
        for guide in guides where !guide.name.isEmpty {
            dims[guide.name] = inferFormulaEMUDimension(guide.formula, dims: dims)
        }
        return Set(dims.compactMap { $0.value == 1 ? $0.key : nil })
    }

    private static func inferFormulaEMUDimension(_ formula: String, dims: [String: Int]) -> Int {
        let tokens = formula.split(whereSeparator: \.isWhitespace)
        guard let op = tokens.first.map(String.init) else { return 0 }
        func tokDim(_ idx: Int) -> Int {
            guard idx < tokens.count else { return 0 }
            let s = String(tokens[idx])
            if Double(s) != nil { return 0 }
            return dims[s] ?? 0
        }
        let (d1, d2, d3) = (tokDim(1), tokDim(2), tokDim(3))
        switch op {
        case "val", "abs": return d1
        case "+-", "+/": return d1 != 0 ? d1 : (d2 != 0 ? d2 : d3)
        case "*/": return d1 + d2 - d3
        case "sqrt": return d1 / 2
        case "mod", "pin": return max(d1, max(d2, d3))
        case "max", "min": return max(d1, d2)
        case "?:": return max(d2, d3)
        case "at2": return 0
        case "cos", "sin", "tan", "cat2", "sat2": return d1
        default: return dims[op] ?? 0
        }
    }

    private static func resolveSinglePath(
        _ path: CustomPath,
        resolver: PathCoordinateResolver,
        scaleX: Double,
        scaleY: Double
    ) -> ResolvedSubpath {
        var ops: [ResolvedPathOp] = []
        ops.reserveCapacity(path.commands.count * 2)
        var (localCurrent, subpathStart, hasCurrent) = (ResolvedPoint.zero, ResolvedPoint.zero, false)

        for command in path.commands {
            switch command {
            case .moveTo(let pt):
                let p = resolver.resolvePoint(pt)
                (localCurrent, subpathStart, hasCurrent) = (p, p, true)
                ops.append(.moveTo(p.scaled(x: scaleX, y: scaleY)))
            case .lineTo(let pt):
                ensureMoved(ops: &ops, current: &localCurrent, start: &subpathStart, hasCurrent: &hasCurrent)
                let p = resolver.resolvePoint(pt)
                localCurrent = p
                ops.append(.lineTo(p.scaled(x: scaleX, y: scaleY)))
            case .arcTo(let wR, let hR, let stAng, let swAng):
                DrawingMLArcBuilder.appendDrawingMLArcTo(
                    to: &ops,
                    localCurrentPoint: &localCurrent,
                    hasCurrentPoint: &hasCurrent,
                    subpathStartPoint: &subpathStart,
                    wR: resolver.resolveX(wR),
                    hR: resolver.resolveY(hR),
                    stAngUnits: resolver.context.resolve(stAng),
                    swAngUnits: resolver.context.resolve(swAng),
                    scaleX: scaleX,
                    scaleY: scaleY
                )
            case .quadBezTo(let control, let end):
                ensureMoved(ops: &ops, current: &localCurrent, start: &subpathStart, hasCurrent: &hasCurrent)
                let (c, e) = (resolver.resolvePoint(control), resolver.resolvePoint(end))
                localCurrent = e
                ops.append(.quadTo(control: c.scaled(x: scaleX, y: scaleY), end: e.scaled(x: scaleX, y: scaleY)))
            case .cubicBezTo(let control1, let control2, let end):
                ensureMoved(ops: &ops, current: &localCurrent, start: &subpathStart, hasCurrent: &hasCurrent)
                let (c1, c2, e) = (
                    resolver.resolvePoint(control1),
                    resolver.resolvePoint(control2),
                    resolver.resolvePoint(end)
                )
                localCurrent = e
                ops.append(.cubicTo(
                    control1: c1.scaled(x: scaleX, y: scaleY),
                    control2: c2.scaled(x: scaleX, y: scaleY),
                    end: e.scaled(x: scaleX, y: scaleY)
                ))
            case .close:
                if hasCurrent {
                    ops.append(.close)
                    localCurrent = subpathStart
                }
            }
        }
        return ResolvedSubpath(
            operations: ops,
            fillMode: path.fillMode,
            stroke: path.isStroked,
            allowsExtrusion: path.allowsExtrusion
        )
    }

    private static func ensureMoved(
        ops: inout [ResolvedPathOp],
        current: inout ResolvedPoint,
        start: inout ResolvedPoint,
        hasCurrent: inout Bool
    ) {
        guard !hasCurrent else { return }
        (current, start, hasCurrent) = (.zero, .zero, true)
        ops.append(.moveTo(.zero))
    }

    /// Resolves `textRect` (`a:rect`) from shape EMU space into `(width, height)` target point coordinates.
    package func resolveTextRect(
        width: Double,
        height: Double,
        adjustOverrides: [String: Double] = [:]
    ) -> ResolvedRect {
        let targetW = max(0.0, DrawingMLUnits.sanitize(width))
        let targetH = max(0.0, DrawingMLUnits.sanitize(height))
        guard let rect = textRect else {
            return ResolvedRect(x: 0.0, y: 0.0, width: targetW, height: targetH)
        }
        let shapeWidthEMU = targetW * DrawingMLUnits.emuPerPoint
        let shapeHeightEMU = targetH * DrawingMLUnits.emuPerPoint
        let context = DrawingMLGeometryEngine.evaluate(
            width: shapeWidthEMU,
            height: shapeHeightEMU,
            adjustValues: adjustValues,
            guides: guides,
            adjustOverrides: adjustOverrides
        )
        let invEMU = 1.0 / DrawingMLUnits.emuPerPoint
        return ResolvedRect(
            left: context.resolve(rect.left) * invEMU,
            top: context.resolve(rect.top) * invEMU,
            right: context.resolve(rect.right) * invEMU,
            bottom: context.resolve(rect.bottom) * invEMU
        )
    }

    package func svgPathData(
        width: Double,
        height: Double,
        adjustOverrides: [String: Double] = [:],
        precision: Int = 3
    ) -> String {
        resolve(width: width, height: height, adjustOverrides: adjustOverrides)
            .svgPathData(precision: precision)
    }

    #if canImport(CoreGraphics)
    package func cgPath(
        width: Double,
        height: Double,
        adjustOverrides: [String: Double] = [:],
        transform: CGAffineTransform? = nil
    ) -> CGPath {
        resolve(width: width, height: height, adjustOverrides: adjustOverrides)
            .cgPath(transform: transform)
    }
    #endif
}

// MARK: - XML Parser and Serializer (`a:custGeom` <-> `CustomGeometry`)

extension CustomGeometry {
    package init(xmlElement: SwiftOfficeCore.XMLElement) throws {
        guard xmlElement.localName == "custGeom" else {
            throw CustomGeometryXMLParseError.invalidRootElement(xmlElement.name)
        }

        var parsedAdjusts: [GeometryGuide] = []
        var parsedGuides: [GeometryGuide] = []
        var parsedPaths: [CustomPath] = []
        var parsedTextRect: CustomTextRect?
        var parsedAhLst: SwiftOfficeCore.XMLElement?
        var parsedCxnLst: SwiftOfficeCore.XMLElement?

        for child in xmlElement.elementChildren {
            switch child.localName {
            case "avLst": parsedAdjusts = try Self.parseGuideList(child)
            case "gdLst": parsedGuides = try Self.parseGuideList(child)
            case "ahLst": parsedAhLst = child
            case "cxnLst": parsedCxnLst = child
            case "rect": parsedTextRect = try Self.parseTextRect(child)
            case "pathLst": parsedPaths = try Self.parsePathList(child)
            default: break
            }
        }

        self.init(adjustValues: parsedAdjusts, guides: parsedGuides, paths: parsedPaths, textRect: parsedTextRect)
        self.adjustHandlesXML = parsedAhLst
        self.connectionSitesXML = parsedCxnLst
    }

    package func toXMLElement(namespacePrefix: String = "a") -> SwiftOfficeCore.XMLElement {
        func qName(_ local: String) -> String {
            namespacePrefix.isEmpty ? local : "\(namespacePrefix):\(local)"
        }

        let avChildren = adjustValues.map {
            SwiftOfficeCore.XMLElement(qName("gd"), [("name", $0.name), ("fmla", $0.formula)])
        }
        let gdChildren = guides.map {
            SwiftOfficeCore.XMLElement(qName("gd"), [("name", $0.name), ("fmla", $0.formula)])
        }
        var rootChildren: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement(qName("avLst"), elements: avChildren),
            SwiftOfficeCore.XMLElement(qName("gdLst"), elements: gdChildren),
            Self.rewrittenPrefix(adjustHandlesXML, defaultLocal: "ahLst", qName: qName),
            Self.rewrittenPrefix(connectionSitesXML, defaultLocal: "cxnLst", qName: qName)
        ]

        if let rect = textRect {
            rootChildren.append(SwiftOfficeCore.XMLElement(
                qName("rect"),
                [
                    ("l", rect.left.xmlAttributeValue),
                    ("t", rect.top.xmlAttributeValue),
                    ("r", rect.right.xmlAttributeValue),
                    ("b", rect.bottom.xmlAttributeValue)
                ]
            ))
        }

        let pathElements = paths.map { Self.serializeCustomPath($0, qName: qName) }
        rootChildren.append(SwiftOfficeCore.XMLElement(qName("pathLst"), elements: pathElements))
        return SwiftOfficeCore.XMLElement(qName("custGeom"), elements: rootChildren)
    }

    private static func serializeCustomPath(
        _ path: CustomPath,
        qName: (String) -> String
    ) -> SwiftOfficeCore.XMLElement {
        var attrs: [(String, String)] = []
        if let w = path.width { attrs.append(("w", String(max(0, w)))) }
        if let h = path.height { attrs.append(("h", String(max(0, h)))) }
        if path.fillMode != .norm { attrs.append(("fill", path.fillMode.rawValue)) }
        if !path.isStroked { attrs.append(("stroke", "0")) }
        if !path.allowsExtrusion { attrs.append(("extrusionOk", "0")) }
        let cmdElements = path.commands.map { serializeCommand($0, qName: qName) }
        return SwiftOfficeCore.XMLElement(qName("path"), attrs, elements: cmdElements)
    }

    private static func serializeCommand(
        _ cmd: PathCommand,
        qName: (String) -> String
    ) -> SwiftOfficeCore.XMLElement {
        switch cmd {
        case .moveTo(let pt):
            return SwiftOfficeCore.XMLElement(qName("moveTo"), elements: [makePointElement(pt, qName: qName)])
        case .lineTo(let pt):
            return SwiftOfficeCore.XMLElement(qName("lnTo"), elements: [makePointElement(pt, qName: qName)])
        case let .arcTo(wR, hR, stAng, swAng):
            return SwiftOfficeCore.XMLElement(
                qName("arcTo"),
                [
                    ("wR", wR.xmlAttributeValue),
                    ("hR", hR.xmlAttributeValue),
                    ("stAng", stAng.xmlAttributeValue),
                    ("swAng", swAng.xmlAttributeValue)
                ]
            )
        case let .quadBezTo(c1, end):
            return SwiftOfficeCore.XMLElement(
                qName("quadBezTo"),
                elements: [makePointElement(c1, qName: qName), makePointElement(end, qName: qName)]
            )
        case let .cubicBezTo(c1, c2, end):
            return SwiftOfficeCore.XMLElement(
                qName("cubicBezTo"),
                elements: [
                    makePointElement(c1, qName: qName),
                    makePointElement(c2, qName: qName),
                    makePointElement(end, qName: qName)
                ]
            )
        case .close:
            return SwiftOfficeCore.XMLElement(qName("close"))
        }
    }

    private static func parseGuideList(_ element: SwiftOfficeCore.XMLElement) throws -> [GeometryGuide] {
        try element.elementChildren.filter { $0.localName == "gd" }.map { child in
            let name = try requiredAttribute("name", on: child, elementName: "gd")
            let fmla = try requiredAttribute("fmla", on: child, elementName: "gd")
            return GeometryGuide(name: name, formula: fmla)
        }
    }

    private static func parseTextRect(_ element: SwiftOfficeCore.XMLElement) throws -> CustomTextRect {
        CustomTextRect(
            left: .parse(try requiredAttribute("l", on: element, elementName: "rect")),
            top: .parse(try requiredAttribute("t", on: element, elementName: "rect")),
            right: .parse(try requiredAttribute("r", on: element, elementName: "rect")),
            bottom: .parse(try requiredAttribute("b", on: element, elementName: "rect"))
        )
    }

    private static func parsePathList(_ element: SwiftOfficeCore.XMLElement) throws -> [CustomPath] {
        try element.elementChildren.filter { $0.localName == "path" }.map { pathEl in
            let width = attribute("w", on: pathEl).flatMap { Int64($0.trimmingCharacters(in: .whitespaces)) }
            let height = attribute("h", on: pathEl).flatMap { Int64($0.trimmingCharacters(in: .whitespaces)) }
            let fillMode = attribute("fill", on: pathEl).flatMap { PathFillMode(rawValue: $0) } ?? .norm
            let stroke = parseXMLBool(attribute("stroke", on: pathEl), defaultValue: true)
            let allowsExtrusion = parseXMLBool(attribute("extrusionOk", on: pathEl), defaultValue: true)
            let commands = try pathEl.elementChildren.compactMap { try parsePathCommand($0) }
            return CustomPath(
                width: width, height: height, fillMode: fillMode,
                allowsExtrusion: allowsExtrusion, isStroked: stroke, commands: commands
            )
        }
    }

    private static func parsePathCommand(_ cmdEl: SwiftOfficeCore.XMLElement) throws -> PathCommand? {
        switch cmdEl.localName {
        case "moveTo":
            let pts = try parsePoints(in: cmdEl)
            guard pts.count == 1 else {
                throw CustomGeometryXMLParseError.invalidPointCount(command: "moveTo", expected: 1, actual: pts.count)
            }
            return .moveTo(pts[0])
        case "lnTo":
            let pts = try parsePoints(in: cmdEl)
            guard pts.count == 1 else {
                throw CustomGeometryXMLParseError.invalidPointCount(command: "lnTo", expected: 1, actual: pts.count)
            }
            return .lineTo(pts[0])
        case "arcTo":
            let wR = try requiredAttribute("wR", on: cmdEl, elementName: "arcTo")
            let hR = try requiredAttribute("hR", on: cmdEl, elementName: "arcTo")
            let stAng = try requiredAttribute("stAng", on: cmdEl, elementName: "arcTo")
            let swAng = try requiredAttribute("swAng", on: cmdEl, elementName: "arcTo")
            return .arcTo(wR: .parse(wR), hR: .parse(hR), stAng: .parse(stAng), swAng: .parse(swAng))
        case "quadBezTo":
            let pts = try parsePoints(in: cmdEl)
            guard pts.count == 2 else {
                throw CustomGeometryXMLParseError.invalidPointCount(command: "quadBezTo", expected: 2, actual: pts.count)
            }
            return .quadBezTo(control: pts[0], end: pts[1])
        case "cubicBezTo":
            let pts = try parsePoints(in: cmdEl)
            guard pts.count == 3 else {
                throw CustomGeometryXMLParseError.invalidPointCount(command: "cubicBezTo", expected: 3, actual: pts.count)
            }
            return .cubicBezTo(control1: pts[0], control2: pts[1], end: pts[2])
        case "close":
            return .close
        default:
            return nil
        }
    }

    private static func parsePoints(in commandElement: SwiftOfficeCore.XMLElement) throws -> [GeometryPoint] {
        try commandElement.elementChildren.filter { $0.localName == "pt" }.map { child in
            let x = try requiredAttribute("x", on: child, elementName: "pt")
            let y = try requiredAttribute("y", on: child, elementName: "pt")
            return GeometryPoint(x: .parse(x), y: .parse(y))
        }
    }

    private static func makePointElement(_ point: GeometryPoint, qName: (String) -> String) -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement(
            qName("pt"),
            [("x", point.x.xmlAttributeValue), ("y", point.y.xmlAttributeValue)]
        )
    }

    private static func rewrittenPrefix(
        _ element: SwiftOfficeCore.XMLElement?,
        defaultLocal: String,
        qName: (String) -> String
    ) -> SwiftOfficeCore.XMLElement {
        guard let element else { return SwiftOfficeCore.XMLElement(qName(defaultLocal)) }
        let children: [SwiftOfficeCore.XMLChild] = element.children.map { child in
            switch child {
            case .text(let s): return .text(s)
            case .element(let el): return .element(rewrittenPrefix(el, defaultLocal: el.localName, qName: qName))
            }
        }
        return SwiftOfficeCore.XMLElement(qName(element.localName), attributes: element.attributes, children: children)
    }

    private static func attribute(_ name: String, on element: SwiftOfficeCore.XMLElement) -> String? {
        element[attribute: name] ?? element.attribute(localName: name)
    }

    private static func requiredAttribute(
        _ name: String,
        on element: SwiftOfficeCore.XMLElement,
        elementName: String
    ) throws -> String {
        guard let value = attribute(name, on: element) else {
            throw CustomGeometryXMLParseError.missingRequiredAttribute(element: elementName, attribute: name)
        }
        return value
    }

    private static func parseXMLBool(_ raw: String?, defaultValue: Bool) -> Bool {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return defaultValue
        }
        switch trimmed {
        case "1", "true", "t", "on": return true
        case "0", "false", "f", "off": return false
        default: return defaultValue
        }
    }
}

// MARK: - Shared Connector and Arrowhead Geometry (`a:cxnSp` / `line`)

package struct ResolvedArrowHead: Sendable {
    package var operations: [ResolvedPathOp]
    package var isFilled: Bool
}

package struct ResolvedConnectorPath: Sendable {
    package var lineOperations: [ResolvedPathOp]
    package var headArrow: ResolvedArrowHead?
    package var tailArrow: ResolvedArrowHead?
}

package enum DrawingMLConnectorGeometry {
    package static func resolve(
        preset: String,
        width rawW: Double,
        height rawH: Double,
        flipH: Bool,
        flipV: Bool,
        adjustments: [String: Int] = [:],
        strokeWidth rawStrokeWidth: Double,
        headArrow: ArrowHead = .none,
        tailArrow: ArrowHead = .none
    ) -> ResolvedConnectorPath {
        let w = max(0.0, DrawingMLUnits.sanitize(rawW))
        let h = max(0.0, DrawingMLUnits.sanitize(rawH))
        let strokeWidth = max(DrawingMLUnits.sanitize(rawStrokeWidth), 0.25)

        var waypoints = computeWaypoints(
            preset: preset, width: w, height: h, flipH: flipH, flipV: flipV, adjustments: adjustments
        )
        let headTip = waypoints[0]
        let tailTip = waypoints[waypoints.count - 1]
        let headDir = firstDirection(in: waypoints, fromHead: true)
        let tailDir = firstDirection(in: waypoints, fromHead: false)

        if let headDir {
            waypoints[0] = offset(headTip, along: headDir, by: -arrowInset(headArrow, lineWidth: strokeWidth))
        }
        if let tailDir {
            let inset = -arrowInset(tailArrow, lineWidth: strokeWidth)
            waypoints[waypoints.count - 1] = offset(tailTip, along: tailDir, by: inset)
        }

        let lineOps = buildConnectorLineOps(waypoints: waypoints, isCurved: preset.hasPrefix("curvedConnector"))
        let resolvedHead = headDir.flatMap { buildArrowHead(headArrow, tip: headTip, dir: $0, lineWidth: strokeWidth) }
        let resolvedTail = tailDir.flatMap { buildArrowHead(tailArrow, tip: tailTip, dir: $0, lineWidth: strokeWidth) }
        return ResolvedConnectorPath(lineOperations: lineOps, headArrow: resolvedHead, tailArrow: resolvedTail)
    }

    private static func computeWaypoints(
        preset: String,
        width w: Double,
        height h: Double,
        flipH: Bool,
        flipV: Bool,
        adjustments: [String: Int]
    ) -> [ResolvedPoint] {
        func adj(_ key: String, default fallback: Int = 50_000) -> Double {
            Double(adjustments[key] ?? fallback) / 100_000.0
        }
        func pt(_ fx: Double, _ fy: Double) -> ResolvedPoint {
            ResolvedPoint(x: (flipH ? (1.0 - fx) : fx) * w, y: (flipV ? (1.0 - fy) : fy) * h)
        }
        switch preset {
        case "bentConnector2", "curvedConnector2":
            return [pt(0, 0), pt(1, 0), pt(1, 1)]
        case "bentConnector4", "curvedConnector4":
            let (x1, y2) = (adj("adj1"), adj("adj2"))
            return [pt(0, 0), pt(x1, 0), pt(x1, y2), pt(1, y2), pt(1, 1)]
        case "bentConnector5", "curvedConnector5":
            let (x1, y2, x3) = (adj("adj1"), adj("adj2"), adj("adj3"))
            return [pt(0, 0), pt(x1, 0), pt(x1, y2), pt(x3, y2), pt(x3, 1), pt(1, 1)]
        default:
            if preset.hasPrefix("bentConnector") || preset.hasPrefix("curvedConnector") {
                let x1 = adj("adj1")
                return [pt(0, 0), pt(x1, 0), pt(x1, 1), pt(1, 1)]
            }
            return [pt(0, 0), pt(1, 1)]
        }
    }

    private static func buildConnectorLineOps(waypoints: [ResolvedPoint], isCurved: Bool) -> [ResolvedPathOp] {
        var lineOps: [ResolvedPathOp] = [.moveTo(waypoints[0])]
        if isCurved && waypoints.count >= 3 {
            if waypoints.count == 3 {
                lineOps.append(.quadTo(control: waypoints[1], end: waypoints[2]))
            } else {
                for idx in 1..<(waypoints.count - 2) {
                    let (ctrl, next) = (waypoints[idx], waypoints[idx + 1])
                    let mid = ResolvedPoint(x: (ctrl.x + next.x) * 0.5, y: (ctrl.y + next.y) * 0.5)
                    lineOps.append(.quadTo(control: ctrl, end: mid))
                }
                let penultimate = waypoints[waypoints.count - 2]
                let final = waypoints[waypoints.count - 1]
                lineOps.append(.quadTo(control: penultimate, end: final))
            }
        } else {
            for p in waypoints.dropFirst() { lineOps.append(.lineTo(p)) }
        }
        return lineOps
    }

    private static func firstDirection(in points: [ResolvedPoint], fromHead: Bool) -> ResolvedPoint? {
        guard points.count >= 2 else { return nil }
        if fromHead {
            for idx in 1..<points.count {
                if let d = unitVector(from: points[idx], to: points[0]) { return d }
            }
        } else {
            let last = points[points.count - 1]
            for idx in stride(from: points.count - 2, through: 0, by: -1) {
                if let d = unitVector(from: points[idx], to: last) { return d }
            }
        }
        return nil
    }

    private static func unitVector(from a: ResolvedPoint, to b: ResolvedPoint) -> ResolvedPoint? {
        let len = hypot(b.x - a.x, b.y - a.y)
        guard len > 1e-6 else { return nil }
        return ResolvedPoint(x: (b.x - a.x) / len, y: (b.y - a.y) / len)
    }

    private static func offset(_ p: ResolvedPoint, along d: ResolvedPoint, by amount: Double) -> ResolvedPoint {
        ResolvedPoint(x: p.x + d.x * amount, y: p.y + d.y * amount)
    }

    private static func arrowSize(_ lineWidth: Double) -> Double {
        max(lineWidth * 3.0, 7.0)
    }

    private static func arrowInset(_ head: ArrowHead, lineWidth: Double) -> Double {
        switch head {
        case .triangle: return arrowSize(lineWidth) * 0.9
        case .stealth: return arrowSize(lineWidth) * 0.55
        case .none, .diamond, .oval, .arrow: return 0.0
        }
    }

    private static func buildArrowHead(
        _ head: ArrowHead,
        tip: ResolvedPoint,
        dir d: ResolvedPoint,
        lineWidth: Double
    ) -> ResolvedArrowHead? {
        guard head != .none else { return nil }
        let size = arrowSize(lineWidth)
        let perp = ResolvedPoint(x: -d.y, y: d.x)
        func at(_ along: Double, _ across: Double) -> ResolvedPoint {
            ResolvedPoint(x: tip.x + d.x * along + perp.x * across, y: tip.y + d.y * along + perp.y * across)
        }

        switch head {
        case .none:
            return nil
        case .triangle:
            return ResolvedArrowHead(
                operations: [.moveTo(tip), .lineTo(at(-size, size * 0.5)), .lineTo(at(-size, -size * 0.5)), .close],
                isFilled: true
            )
        case .stealth:
            return ResolvedArrowHead(
                operations: [
                    .moveTo(tip), .lineTo(at(-size, size * 0.5)),
                    .lineTo(at(-size * 0.6, 0.0)), .lineTo(at(-size, -size * 0.5)), .close
                ],
                isFilled: true
            )
        case .diamond:
            return ResolvedArrowHead(
                operations: [
                    .moveTo(at(size * 0.5, 0.0)), .lineTo(at(0.0, size * 0.5)),
                    .lineTo(at(-size * 0.5, 0.0)), .lineTo(at(0.0, -size * 0.5)), .close
                ],
                isFilled: true
            )
        case .oval:
            var ops: [ResolvedPathOp] = []
            let r = size * 0.5
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: tip.x, cy: tip.y, rx: r, ry: r,
                startPsi: 0.0, deltaPsi: 2.0 * .pi, startAction: .moveTo
            )
            ops.append(.close)
            return ResolvedArrowHead(operations: ops, isFilled: true)
        case .arrow:
            return ResolvedArrowHead(
                operations: [.moveTo(at(-size, size * 0.5)), .lineTo(tip), .lineTo(at(-size, -size * 0.5))],
                isFilled: false
            )
        }
    }
}
