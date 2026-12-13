import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import SwiftOfficeCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// MARK: - Fundamental Constants & Angle Conversion

public enum DrawingMLUnits {
    /// 1 degree = 60,000 DrawingML angle units.
    public static let anglePerDegree: Double = 60_000.0
    /// Full circle (360 degrees) = 21,600,000 units.
    public static let fullCircle: Double = 21_600_000.0
    /// Half circle (180 degrees) = 10,800,000 units (`cd2`).
    public static let halfCircle: Double = 10_800_000.0
    /// Quarter circle (90 degrees) = 5,400,000 units (`cd4`).
    public static let quarterCircle: Double = 5_400_000.0
    /// Eighth circle (45 degrees) = 2,700,000 units (`cd8`).
    public static let eighthCircle: Double = 2_700_000.0

    @inlinable
    public static func unitsToRadians(_ units: Double) -> Double {
        (units / halfCircle) * .pi
    }

    @inlinable
    public static func radiansToUnits(_ radians: Double) -> Double {
        (radians / .pi) * halfCircle
    }

    @inlinable
    public static func sanitize(_ value: Double) -> Double {
        value.isFinite ? value : 0.0
    }
}

// MARK: - Platform-Neutral Resolved Vector Path Types

public struct ResolvedPoint: Sendable, Hashable, Codable {
    public var x: Double
    public var y: Double

    public static let zero = ResolvedPoint(x: 0.0, y: 0.0)

    @inlinable
    public init(x: Double, y: Double) {
        self.x = DrawingMLUnits.sanitize(x)
        self.y = DrawingMLUnits.sanitize(y)
    }

    @inlinable
    public func scaled(x scaleX: Double, y scaleY: Double) -> ResolvedPoint {
        ResolvedPoint(x: x * scaleX, y: y * scaleY)
    }
}

public struct ResolvedRect: Sendable, Hashable, Codable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    @inlinable
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = DrawingMLUnits.sanitize(x)
        self.y = DrawingMLUnits.sanitize(y)
        self.width = max(0.0, DrawingMLUnits.sanitize(width))
        self.height = max(0.0, DrawingMLUnits.sanitize(height))
    }

    @inlinable
    public init(left: Double, top: Double, right: Double, bottom: Double) {
        let l = DrawingMLUnits.sanitize(left)
        let t = DrawingMLUnits.sanitize(top)
        let r = DrawingMLUnits.sanitize(right)
        let b = DrawingMLUnits.sanitize(bottom)
        self.init(x: min(l, r), y: min(t, b), width: abs(r - l), height: abs(b - t))
    }
}

public enum PathFillMode: String, Sendable, Hashable, Codable, CaseIterable {
    case norm
    case none
    case lighten
    case lightenLess
    case darken
    case darkenLess
}

public enum ResolvedPathOp: Sendable, Hashable, Codable {
    case moveTo(ResolvedPoint)
    case lineTo(ResolvedPoint)
    case quadTo(control: ResolvedPoint, end: ResolvedPoint)
    case cubicTo(control1: ResolvedPoint, control2: ResolvedPoint, end: ResolvedPoint)
    case close
}

public struct ResolvedSubpath: Sendable, Hashable, Codable {
    public var operations: [ResolvedPathOp]
    public var fillMode: PathFillMode
    public var stroke: Bool
    public var extrusionOk: Bool

    public init(
        operations: [ResolvedPathOp],
        fillMode: PathFillMode = .norm,
        stroke: Bool = true,
        extrusionOk: Bool = true
    ) {
        self.operations = operations
        self.fillMode = fillMode
        self.stroke = stroke
        self.extrusionOk = extrusionOk
    }

    public func svgPathData(precision: Int = 3) -> String {
        operations.svgPathData(precision: precision)
    }

    #if canImport(CoreGraphics)
    public func cgPath(transform: CGAffineTransform? = nil) -> CGPath {
        operations.cgPath(transform: transform)
    }
    #endif
}

extension Array where Element == ResolvedPathOp {
    /// Generates a locale-independent SVG `d` attribute string.
    public func svgPathData(precision: Int = 3) -> String {
        guard !isEmpty else { return "" }
        var segments: [String] = []
        segments.reserveCapacity(count)

        for op in self {
            switch op {
            case .moveTo(let p):
                segments.append("M \(SVGNumberFormatter.format(p.x, precision: precision)) \(SVGNumberFormatter.format(p.y, precision: precision))")
            case .lineTo(let p):
                segments.append("L \(SVGNumberFormatter.format(p.x, precision: precision)) \(SVGNumberFormatter.format(p.y, precision: precision))")
            case .quadTo(let c, let p):
                segments.append(
                    "Q \(SVGNumberFormatter.format(c.x, precision: precision)) \(SVGNumberFormatter.format(c.y, precision: precision)) " +
                    "\(SVGNumberFormatter.format(p.x, precision: precision)) \(SVGNumberFormatter.format(p.y, precision: precision))"
                )
            case .cubicTo(let c1, let c2, let p):
                segments.append(
                    "C \(SVGNumberFormatter.format(c1.x, precision: precision)) \(SVGNumberFormatter.format(c1.y, precision: precision)) " +
                    "\(SVGNumberFormatter.format(c2.x, precision: precision)) \(SVGNumberFormatter.format(c2.y, precision: precision)) " +
                    "\(SVGNumberFormatter.format(p.x, precision: precision)) \(SVGNumberFormatter.format(p.y, precision: precision))"
                )
            case .close:
                segments.append("Z")
            }
        }
        return segments.joined(separator: " ")
    }

    #if canImport(CoreGraphics)
    public func cgPath(transform: CGAffineTransform? = nil) -> CGPath {
        let path = CGMutablePath()
        let m = transform ?? .identity
        var hasCurrent = false

        for op in self {
            switch op {
            case .moveTo(let p):
                path.move(to: CGPoint(x: p.x, y: p.y), transform: m)
                hasCurrent = true
            case .lineTo(let p):
                if !hasCurrent {
                    path.move(to: .zero, transform: m)
                    hasCurrent = true
                }
                path.addLine(to: CGPoint(x: p.x, y: p.y), transform: m)
            case .quadTo(let c, let p):
                if !hasCurrent {
                    path.move(to: .zero, transform: m)
                    hasCurrent = true
                }
                path.addQuadCurve(
                    to: CGPoint(x: p.x, y: p.y),
                    control: CGPoint(x: c.x, y: c.y),
                    transform: m
                )
            case .cubicTo(let c1, let c2, let p):
                if !hasCurrent {
                    path.move(to: .zero, transform: m)
                    hasCurrent = true
                }
                path.addCurve(
                    to: CGPoint(x: p.x, y: p.y),
                    control1: CGPoint(x: c1.x, y: c1.y),
                    control2: CGPoint(x: c2.x, y: c2.y),
                    transform: m
                )
            case .close:
                if hasCurrent {
                    path.closeSubpath()
                }
            }
        }
        return path
    }
    #endif
}

extension Array where Element == ResolvedSubpath {
    /// Flattens subpaths into a single `[ResolvedPathOp]` list.
    /// By default includes all subpaths that contribute to either fill or stroke.
    public func flattenedOperations(includeStrokeOnly: Bool = true, includeFillOnly: Bool = true) -> [ResolvedPathOp] {
        var result: [ResolvedPathOp] = []
        for subpath in self {
            let hasFill = subpath.fillMode != .none
            let hasStroke = subpath.stroke
            if (hasFill && hasStroke) || (hasFill && includeFillOnly) || (hasStroke && includeStrokeOnly) {
                result.append(contentsOf: subpath.operations)
            }
        }
        return result
    }

    public func svgPathData(precision: Int = 3, includeStrokeOnly: Bool = true, includeFillOnly: Bool = true) -> String {
        flattenedOperations(includeStrokeOnly: includeStrokeOnly, includeFillOnly: includeFillOnly)
            .svgPathData(precision: precision)
    }

    #if canImport(CoreGraphics)
    public func cgPath(
        transform: CGAffineTransform? = nil,
        includeStrokeOnly: Bool = true,
        includeFillOnly: Bool = true
    ) -> CGPath {
        flattenedOperations(includeStrokeOnly: includeStrokeOnly, includeFillOnly: includeFillOnly)
            .cgPath(transform: transform)
    }
    #endif
}

private enum SVGNumberFormatter {
    static func format(_ value: Double, precision: Int) -> String {
        guard value.isFinite else { return "0" }
        let clampedPrecision = max(0, min(precision, 8))
        if clampedPrecision == 0 {
            let rounded = value.rounded()
            if abs(rounded) >= 1e18 { return String(rounded) }
            let intVal = Int64(rounded)
            return intVal == 0 ? "0" : String(intVal)
        }

        var scale = 1.0
        for _ in 0..<clampedPrecision {
            scale *= 10.0
        }
        let scaled = (value * scale).rounded()
        if scaled == 0.0 { return "0" }
        if abs(scaled) >= 1e18 { return String(value) }

        let isNegative = scaled < 0.0
        let absScaled = UInt64(abs(scaled))
        let scaleUInt = UInt64(scale)
        let intPart = absScaled / scaleUInt
        let fracPart = absScaled % scaleUInt
        let sign = isNegative ? "-" : ""

        if fracPart == 0 {
            return "\(sign)\(intPart)"
        }

        var fracString = String(fracPart)
        if fracString.count < clampedPrecision {
            fracString = String(repeating: "0", count: clampedPrecision - fracString.count) + fracString
        }
        while fracString.last == "0" {
            fracString.removeLast()
        }
        return "\(sign)\(intPart).\(fracString)"
    }
}

// MARK: - 1. DrawingML Geometry Guide Evaluator (ECMA-376 Part 1 §20.1.9.11)

public struct GeometryGuide: Sendable, Hashable, Codable {
    public var name: String
    public var formula: String

    public init(name: String, formula: String) {
        self.name = name
        self.formula = formula
    }
}

public enum GeometryCoordinate: Sendable, Hashable, Codable, ExpressibleByIntegerLiteral, ExpressibleByStringLiteral {
    case constant(Int64)
    case guide(String)

    public init(integerLiteral value: Int64) {
        self = .constant(value)
    }

    public init(stringLiteral value: String) {
        self = Self.parse(value)
    }

    public static func parse(_ raw: String) -> GeometryCoordinate {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let intValue = Int64(trimmed) {
            return .constant(intValue)
        }
        if let doubleValue = Double(trimmed), doubleValue.isFinite {
            let clamped = max(Double(Int64.min) + 1.0, min(Double(Int64.max) - 1.0, doubleValue.rounded()))
            return .constant(Int64(clamped))
        }
        return .guide(trimmed)
    }

    public var xmlAttributeValue: String {
        switch self {
        case .constant(let value):
            return String(value)
        case .guide(let name):
            return name
        }
    }
}

public struct GeometryPoint: Sendable, Hashable, Codable {
    public var x: GeometryCoordinate
    public var y: GeometryCoordinate

    public init(x: GeometryCoordinate, y: GeometryCoordinate) {
        self.x = x
        self.y = y
    }
}

public struct GeometryEvaluationContext: Sendable, Hashable {
    public let width: Double
    public let height: Double
    public let variables: [String: Double]

    public init(width: Double, height: Double, variables: [String: Double]) {
        self.width = width
        self.height = height
        self.variables = variables
    }

    public func value(for name: String) -> Double {
        if let resolved = variables[name] {
            return DrawingMLUnits.sanitize(resolved)
        }
        if let numeric = Double(name), numeric.isFinite {
            return numeric
        }
        return 0.0
    }

    public func resolve(_ coordinate: GeometryCoordinate) -> Double {
        switch coordinate {
        case .constant(let literal):
            return Double(literal)
        case .guide(let name):
            return value(for: name)
        }
    }

    public func resolvePoint(_ point: GeometryPoint) -> ResolvedPoint {
        ResolvedPoint(x: resolve(point.x), y: resolve(point.y))
    }
}

public struct DrawingMLGeometryEngine: Sendable {
    public init() {}

    /// Builds the full ECMA-376 §20.1.9 built-in guide variable table for `(width, height)`.
    public static func builtInVariables(width rawWidth: Double, height rawHeight: Double) -> [String: Double] {
        let w = max(0.0, DrawingMLUnits.sanitize(rawWidth))
        let h = max(0.0, DrawingMLUnits.sanitize(rawHeight))
        let ss = min(w, h)
        let ls = max(w, h)

        let cd2 = DrawingMLUnits.halfCircle      // 10,800,000 (180 deg)
        let cd4 = DrawingMLUnits.quarterCircle   //  5,400,000 ( 90 deg)
        let cd8 = DrawingMLUnits.eighthCircle    //  2,700,000 ( 45 deg)

        var env: [String: Double] = [:]
        env.reserveCapacity(48)

        // Box bounds & centers
        env["w"] = w
        env["h"] = h
        env["l"] = 0.0
        env["t"] = 0.0
        env["r"] = w
        env["b"] = h
        env["hc"] = w / 2.0
        env["vc"] = h / 2.0

        // Short / long side & subdivisions
        env["ss"] = ss
        env["ls"] = ls
        env["ssd2"] = ss / 2.0
        env["ssd4"] = ss / 4.0
        env["ssd6"] = ss / 6.0
        env["ssd8"] = ss / 8.0
        env["ssd16"] = ss / 16.0
        env["ssd32"] = ss / 32.0

        // Width subdivisions
        env["wd2"] = w / 2.0
        env["wd3"] = w / 3.0
        env["wd4"] = w / 4.0
        env["wd5"] = w / 5.0
        env["wd6"] = w / 6.0
        env["wd8"] = w / 8.0
        env["wd10"] = w / 10.0
        env["wd12"] = w / 12.0
        env["wd16"] = w / 16.0
        env["wd32"] = w / 32.0

        // Height subdivisions
        env["hd2"] = h / 2.0
        env["hd3"] = h / 3.0
        env["hd4"] = h / 4.0
        env["hd5"] = h / 5.0
        env["hd6"] = h / 6.0
        env["hd8"] = h / 8.0
        env["hd10"] = h / 10.0
        env["hd12"] = h / 12.0
        env["hd16"] = h / 16.0
        env["hd32"] = h / 32.0

        // Angular constants (1 deg = 60,000)
        env["cd1"] = DrawingMLUnits.fullCircle   // 21,600,000 (360 deg)
        env["cd2"] = cd2                         // 10,800,000 (180 deg)
        env["cd4"] = cd4                         //  5,400,000 ( 90 deg)
        env["cd8"] = cd8                         //  2,700,000 ( 45 deg)
        env["3cd4"] = 3.0 * cd4                  // 16,200,000 (270 deg)
        env["3cd8"] = 3.0 * cd8                  //  8,100,000 (135 deg)
        env["5cd8"] = 5.0 * cd8                  // 13,500,000 (225 deg)
        env["7cd8"] = 7.0 * cd8                  // 18,900,000 (315 deg)

        return env
    }

    /// Evaluates `adjustValues`, `adjustOverrides`, and `guides` sequentially in `(width, height)` space.
    public static func evaluate(
        width: Double,
        height: Double,
        adjustValues: [GeometryGuide] = [],
        guides: [GeometryGuide] = [],
        adjustOverrides: [String: Double] = [:]
    ) -> GeometryEvaluationContext {
        var env = builtInVariables(width: width, height: height)

        for adj in adjustValues where !adj.name.isEmpty {
            env[adj.name] = evaluateFormula(adj.formula, environment: env)
        }
        for (name, overrideValue) in adjustOverrides where !name.isEmpty {
            env[name] = DrawingMLUnits.sanitize(overrideValue)
        }
        for guide in guides where !guide.name.isEmpty {
            env[guide.name] = evaluateFormula(guide.formula, environment: env)
        }

        return GeometryEvaluationContext(
            width: max(0.0, DrawingMLUnits.sanitize(width)),
            height: max(0.0, DrawingMLUnits.sanitize(height)),
            variables: env
        )
    }

    /// Evaluates a single ECMA-376 §20.1.9.11 `fmla` expression supporting all 17 operators.
    public static func evaluateFormula(_ formula: String, environment: [String: Double]) -> Double {
        let tokens = formula.split(whereSeparator: \.isWhitespace)
        guard let opToken = tokens.first else { return 0.0 }

        @inline(__always)
        func arg(_ index: Int) -> Double {
            guard index < tokens.count else { return 0.0 }
            return resolveToken(tokens[index], environment: environment)
        }

        let result: Double
        switch opToken {
        case "*/":
            // Multiply Divide: (x * y) / z
            let x = arg(1)
            let y = arg(2)
            let z = arg(3)
            result = (z == 0.0) ? 0.0 : (x * y) / z

        case "+-":
            // Add Subtract: (x + y) - z
            result = (arg(1) + arg(2)) - arg(3)

        case "+/":
            // Add Divide: (x + y) / z
            let x = arg(1)
            let y = arg(2)
            let z = arg(3)
            result = (z == 0.0) ? 0.0 : (x + y) / z

        case "?:":
            // If Else: x > 0 ? y : z
            result = (arg(1) > 0.0) ? arg(2) : arg(3)

        case "abs":
            // Absolute Value: |x|
            result = abs(arg(1))

        case "at2":
            // ArcTan2: arctan(y / x) in 60,000ths of a degree
            let x = arg(1)
            let y = arg(2)
            result = (x == 0.0 && y == 0.0) ? 0.0 : DrawingMLUnits.radiansToUnits(atan2(y, x))

        case "cat2":
            // Cosine ArcTan2: x * cos(arctan(z / y))
            let x = arg(1)
            let y = arg(2)
            let z = arg(3)
            let angle = (y == 0.0 && z == 0.0) ? 0.0 : atan2(z, y)
            result = x * cos(angle)

        case "cos":
            // Cosine: x * cos(y)
            let x = arg(1)
            let rad = DrawingMLUnits.unitsToRadians(arg(2))
            result = x * cos(rad)

        case "max":
            // Maximum: max(x, y)
            result = max(arg(1), arg(2))

        case "min":
            // Minimum: min(x, y)
            result = min(arg(1), arg(2))

        case "mod":
            // Vector Magnitude: sqrt(x^2 + y^2 + z^2)
            result = hypot(hypot(arg(1), arg(2)), arg(3))

        case "pin":
            // Pin To (Clamp): if (y < x) x else if (y > z) z else y
            let low = arg(1)
            let val = arg(2)
            let high = arg(3)
            if val < low {
                result = low
            } else if val > high {
                result = high
            } else {
                result = val
            }

        case "sat2":
            // Sine ArcTan2: x * sin(arctan(z / y))
            let x = arg(1)
            let y = arg(2)
            let z = arg(3)
            let angle = (y == 0.0 && z == 0.0) ? 0.0 : atan2(z, y)
            result = x * sin(angle)

        case "sin":
            // Sine: x * sin(y)
            let x = arg(1)
            let rad = DrawingMLUnits.unitsToRadians(arg(2))
            result = x * sin(rad)

        case "sqrt":
            // Square Root: sqrt(x) (safe on negative input)
            let x = arg(1)
            result = (x > 0.0) ? x.squareRoot() : 0.0

        case "tan":
            // Tangent: x * tan(y) (safe near odd multiples of 90 deg)
            let x = arg(1)
            let rad = DrawingMLUnits.unitsToRadians(arg(2))
            let cosVal = cos(rad)
            result = (abs(cosVal) < 1e-15) ? 0.0 : (x * (sin(rad) / cosVal))

        case "val":
            // Literal / Variable Value: x
            result = arg(1)

        default:
            // Graceful fallback when a single bare variable/number appears without `val`
            result = resolveToken(opToken, environment: environment)
        }

        return DrawingMLUnits.sanitize(result)
    }

    @inline(__always)
    private static func resolveToken(_ token: Substring, environment: [String: Double]) -> Double {
        if let first = token.utf8.first,
           (first >= 0x30 && first <= 0x39) || first == 0x2D || first == 0x2B || first == 0x2E {
            if let literal = Double(token), literal.isFinite {
                return literal
            }
        }
        if let value = environment[String(token)] {
            return DrawingMLUnits.sanitize(value)
        }
        return 0.0
    }
}

// MARK: - Elliptical Arc Builder (ECMA-376 §20.1.9.3 `arcTo` & Centered Ellipses)

enum DrawingMLArcBuilder {
    /// Converts a DrawingML geometric angle (in radians) on an ellipse of semi-axes `(rx, ry)`
    /// into a continuous parametric angle `psi` such that `(rx * cos(psi), ry * sin(psi))` lies on the ray at `theta`,
    /// preserving exact multi-turn winding without branch-cut discontinuities.
    static func continuousParametricAngle(geometricRadians theta: Double, rx: Double, ry: Double) -> Double {
        guard rx > 0.0, ry > 0.0 else { return theta }
        let s = sin(theta)
        let c = cos(theta)
        let thetaWrapped = atan2(s, c)
        let psiWrapped = atan2(rx * s, ry * c)
        let diff = psiWrapped - thetaWrapped
        let normalizedDiff = atan2(sin(diff), cos(diff))
        return theta + normalizedDiff
    }

    /// Appends a DrawingML `a:arcTo(wR, hR, stAng, swAng)` operation strictly per ECMA-376 §20.1.9.3:
    /// Infers the ellipse center `(cx, cy)` by assuming `localCurrentPoint` lies at geometric angle `stAng`,
    /// then sweeps by `swAng` using cubic Bézier segments scaled by `(scaleX, scaleY)`.
    static func appendDrawingMLArcTo(
        to operations: inout [ResolvedPathOp],
        localCurrentPoint: inout ResolvedPoint,
        hasCurrentPoint: inout Bool,
        subpathStartPoint: inout ResolvedPoint,
        wR: Double,
        hR: Double,
        stAngUnits: Double,
        swAngUnits: Double,
        scaleX: Double = 1.0,
        scaleY: Double = 1.0
    ) {
        if !hasCurrentPoint {
            localCurrentPoint = .zero
            subpathStartPoint = .zero
            operations.append(.moveTo(.zero))
            hasCurrentPoint = true
        }

        let rx = abs(DrawingMLUnits.sanitize(wR))
        let ry = abs(DrawingMLUnits.sanitize(hR))
        let sweepUnits = DrawingMLUnits.sanitize(swAngUnits)
        guard rx > 0.0 || ry > 0.0, abs(sweepUnits) > 0.0 else {
            return
        }

        let theta1 = DrawingMLUnits.unitsToRadians(DrawingMLUnits.sanitize(stAngUnits))
        let theta2 = theta1 + DrawingMLUnits.unitsToRadians(sweepUnits)

        let psi1 = continuousParametricAngle(geometricRadians: theta1, rx: rx, ry: ry)
        let psi2 = continuousParametricAngle(geometricRadians: theta2, rx: rx, ry: ry)
        let deltaPsi = psi2 - psi1
        guard abs(deltaPsi) > 1e-12 else { return }

        // Reverse-calculate center (cx, cy) in local path coordinate space from current point P0
        let cx = localCurrentPoint.x - rx * cos(psi1)
        let cy = localCurrentPoint.y - ry * sin(psi1)

        appendParametricCubicSegments(
            to: &operations,
            cx: cx,
            cy: cy,
            rx: rx,
            ry: ry,
            startPsi: psi1,
            endPsi: psi2,
            scaleX: scaleX,
            scaleY: scaleY
        )

        localCurrentPoint = ResolvedPoint(
            x: cx + rx * cos(psi2),
            y: cy + ry * sin(psi2)
        )
    }

    /// Appends an elliptical arc with a known center `(cx, cy)` and semi-axes `(rx, ry)`
    /// over parametric angles `[startPsi, startPsi + deltaPsi]`.
    static func appendCenteredParametricArc(
        to operations: inout [ResolvedPathOp],
        cx: Double,
        cy: Double,
        rx: Double,
        ry: Double,
        startPsi: Double,
        deltaPsi: Double,
        startAction: ArcStartAction
    ) {
        let safeRx = max(0.0, DrawingMLUnits.sanitize(rx))
        let safeRy = max(0.0, DrawingMLUnits.sanitize(ry))
        let startPoint = ResolvedPoint(
            x: cx + safeRx * cos(startPsi),
            y: cy + safeRy * sin(startPsi)
        )

        switch startAction {
        case .moveTo:
            operations.append(.moveTo(startPoint))
        case .lineTo:
            operations.append(.lineTo(startPoint))
        case .continueFromCurrent:
            break
        }

        guard safeRx > 0.0 || safeRy > 0.0, abs(deltaPsi) > 1e-12 else {
            return
        }

        appendParametricCubicSegments(
            to: &operations,
            cx: cx,
            cy: cy,
            rx: safeRx,
            ry: safeRy,
            startPsi: startPsi,
            endPsi: startPsi + deltaPsi,
            scaleX: 1.0,
            scaleY: 1.0
        )
    }

    enum ArcStartAction {
        case moveTo
        case lineTo
        case continueFromCurrent
    }

    private static func appendParametricCubicSegments(
        to operations: inout [ResolvedPathOp],
        cx: Double,
        cy: Double,
        rx: Double,
        ry: Double,
        startPsi: Double,
        endPsi: Double,
        scaleX: Double,
        scaleY: Double
    ) {
        let deltaPsi = endPsi - startPsi
        let segmentCount = max(1, Int((abs(deltaPsi) / (.pi / 2.0)).rounded(.up)))
        let step = deltaPsi / Double(segmentCount)
        let k = (4.0 / 3.0) * tan(step / 4.0)

        for i in 0..<segmentCount {
            let a0 = startPsi + Double(i) * step
            let a1 = (i == segmentCount - 1) ? endPsi : (startPsi + Double(i + 1) * step)

            let cos0 = cos(a0)
            let sin0 = sin(a0)
            let cos1 = cos(a1)
            let sin1 = sin(a1)

            let p0x = cx + rx * cos0
            let p0y = cy + ry * sin0
            let p1x = cx + rx * cos1
            let p1y = cy + ry * sin1

            let c1 = ResolvedPoint(
                x: (p0x - k * rx * sin0) * scaleX,
                y: (p0y + k * ry * cos0) * scaleY
            )
            let c2 = ResolvedPoint(
                x: (p1x + k * rx * sin1) * scaleX,
                y: (p1y - k * ry * cos1) * scaleY
            )
            let end = ResolvedPoint(
                x: p1x * scaleX,
                y: p1y * scaleY
            )
            operations.append(.cubicTo(control1: c1, control2: c2, end: end))
        }
    }
}

// MARK: - 2. Custom Geometry Data Model (`a:custGeom`)

public enum PathCommand: Sendable, Hashable, Codable {
    case moveTo(GeometryPoint)
    case lineTo(GeometryPoint)
    case arcTo(
        wR: GeometryCoordinate,
        hR: GeometryCoordinate,
        stAng: GeometryCoordinate,
        swAng: GeometryCoordinate
    )
    case quadBezTo(control: GeometryPoint, end: GeometryPoint)
    case cubicBezTo(control1: GeometryPoint, control2: GeometryPoint, end: GeometryPoint)
    case close

    public static func moveTo(x: GeometryCoordinate, y: GeometryCoordinate) -> PathCommand {
        .moveTo(GeometryPoint(x: x, y: y))
    }

    public static func lineTo(x: GeometryCoordinate, y: GeometryCoordinate) -> PathCommand {
        .lineTo(GeometryPoint(x: x, y: y))
    }
}

public struct CustomPath: Sendable, Hashable, Codable {
    public var width: Int64?
    public var height: Int64?
    public var fillMode: PathFillMode
    public var extrusionOk: Bool
    public var stroke: Bool
    public var commands: [PathCommand]

    public init(
        width: Int64? = nil,
        height: Int64? = nil,
        fillMode: PathFillMode = .norm,
        extrusionOk: Bool = true,
        stroke: Bool = true,
        commands: [PathCommand] = []
    ) {
        self.width = width
        self.height = height
        self.fillMode = fillMode
        self.extrusionOk = extrusionOk
        self.stroke = stroke
        self.commands = commands
    }
}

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

public enum CustomGeometryXMLParseError: Error, Sendable, Equatable {
    case invalidRootElement(String)
    case missingRequiredAttribute(element: String, attribute: String)
    case invalidPointCount(command: String, expected: Int, actual: Int)
}

public struct CustomGeometry: Sendable, Hashable, Codable {
    public var adjustValues: [GeometryGuide]
    public var guides: [GeometryGuide]
    public var paths: [CustomPath]
    public var textRect: CustomTextRect?
    package var adjustHandlesXML: SwiftOfficeCore.XMLElement?
    package var connectionSitesXML: SwiftOfficeCore.XMLElement?

    private enum CodingKeys: String, CodingKey {
        case adjustValues
        case guides
        case paths
        case textRect
        case adjustHandlesXML
        case connectionSitesXML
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
        self.connectionSitesXML = try container.decodeIfPresent(
            SwiftOfficeCore.XMLElement.self,
            forKey: .connectionSitesXML
        )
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

    // MARK: Geometry Resolution

    /// Resolves all paths in `CustomGeometry` into `(width, height)` target coordinates.
    public func resolve(
        width: Double,
        height: Double,
        adjustOverrides: [String: Double] = [:]
    ) -> [ResolvedSubpath] {
        let targetW = max(0.0, DrawingMLUnits.sanitize(width))
        let targetH = max(0.0, DrawingMLUnits.sanitize(height))

        let shapeContext = DrawingMLGeometryEngine.evaluate(
            width: targetW,
            height: targetH,
            adjustValues: adjustValues,
            guides: guides,
            adjustOverrides: adjustOverrides
        )

        var resolvedSubpaths: [ResolvedSubpath] = []
        resolvedSubpaths.reserveCapacity(paths.count)

        for path in paths {
            let localW: Double
            let scaleX: Double
            if let pw = path.width {
                localW = Double(max(0, pw))
                scaleX = (pw > 0) ? (targetW / Double(pw)) : 0.0
            } else {
                localW = targetW
                scaleX = 1.0
            }

            let localH: Double
            let scaleY: Double
            if let ph = path.height {
                localH = Double(max(0, ph))
                scaleY = (ph > 0) ? (targetH / Double(ph)) : 0.0
            } else {
                localH = targetH
                scaleY = 1.0
            }

            let context: GeometryEvaluationContext
            if path.width != nil || path.height != nil {
                context = DrawingMLGeometryEngine.evaluate(
                    width: localW,
                    height: localH,
                    adjustValues: adjustValues,
                    guides: guides,
                    adjustOverrides: adjustOverrides
                )
            } else {
                context = shapeContext
            }

            var ops: [ResolvedPathOp] = []
            ops.reserveCapacity(path.commands.count * 2)

            var localCurrent = ResolvedPoint.zero
            var subpathStart = ResolvedPoint.zero
            var hasCurrent = false

            for command in path.commands {
                switch command {
                case .moveTo(let pt):
                    let p = context.resolvePoint(pt)
                    localCurrent = p
                    subpathStart = p
                    hasCurrent = true
                    ops.append(.moveTo(p.scaled(x: scaleX, y: scaleY)))

                case .lineTo(let pt):
                    if !hasCurrent {
                        localCurrent = .zero
                        subpathStart = .zero
                        hasCurrent = true
                        ops.append(.moveTo(.zero))
                    }
                    let p = context.resolvePoint(pt)
                    localCurrent = p
                    ops.append(.lineTo(p.scaled(x: scaleX, y: scaleY)))

                case .arcTo(let wR, let hR, let stAng, let swAng):
                    DrawingMLArcBuilder.appendDrawingMLArcTo(
                        to: &ops,
                        localCurrentPoint: &localCurrent,
                        hasCurrentPoint: &hasCurrent,
                        subpathStartPoint: &subpathStart,
                        wR: context.resolve(wR),
                        hR: context.resolve(hR),
                        stAngUnits: context.resolve(stAng),
                        swAngUnits: context.resolve(swAng),
                        scaleX: scaleX,
                        scaleY: scaleY
                    )

                case .quadBezTo(let control, let end):
                    if !hasCurrent {
                        localCurrent = .zero
                        subpathStart = .zero
                        hasCurrent = true
                        ops.append(.moveTo(.zero))
                    }
                    let c = context.resolvePoint(control)
                    let e = context.resolvePoint(end)
                    localCurrent = e
                    ops.append(.quadTo(
                        control: c.scaled(x: scaleX, y: scaleY),
                        end: e.scaled(x: scaleX, y: scaleY)
                    ))

                case .cubicBezTo(let control1, let control2, let end):
                    if !hasCurrent {
                        localCurrent = .zero
                        subpathStart = .zero
                        hasCurrent = true
                        ops.append(.moveTo(.zero))
                    }
                    let c1 = context.resolvePoint(control1)
                    let c2 = context.resolvePoint(control2)
                    let e = context.resolvePoint(end)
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

            resolvedSubpaths.append(ResolvedSubpath(
                operations: ops,
                fillMode: path.fillMode,
                stroke: path.stroke,
                extrusionOk: path.extrusionOk
            ))
        }

        return resolvedSubpaths
    }

    /// Resolves `textRect` (`a:rect`) into `(width, height)` target coordinates, defaulting to the full bounding box.
    public func resolveTextRect(
        width: Double,
        height: Double,
        adjustOverrides: [String: Double] = [:]
    ) -> ResolvedRect {
        let targetW = max(0.0, DrawingMLUnits.sanitize(width))
        let targetH = max(0.0, DrawingMLUnits.sanitize(height))
        guard let rect = textRect else {
            return ResolvedRect(x: 0.0, y: 0.0, width: targetW, height: targetH)
        }
        let context = DrawingMLGeometryEngine.evaluate(
            width: targetW,
            height: targetH,
            adjustValues: adjustValues,
            guides: guides,
            adjustOverrides: adjustOverrides
        )
        return ResolvedRect(
            left: context.resolve(rect.left),
            top: context.resolve(rect.top),
            right: context.resolve(rect.right),
            bottom: context.resolve(rect.bottom)
        )
    }

    public func svgPathData(
        width: Double,
        height: Double,
        adjustOverrides: [String: Double] = [:],
        precision: Int = 3
    ) -> String {
        resolve(width: width, height: height, adjustOverrides: adjustOverrides)
            .svgPathData(precision: precision)
    }

    #if canImport(CoreGraphics)
    public func cgPath(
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

// MARK: - XML Parser & Serializer (`a:custGeom` <-> `CustomGeometry`)

extension CustomGeometry {
    /// Parses a `<a:custGeom>` `SwiftOfficeCore.XMLElement` into `CustomGeometry`.
    public init(xmlElement: SwiftOfficeCore.XMLElement) throws {
        let rootName = xmlElement.localName
        guard rootName == "custGeom" else {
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
            case "avLst":
                parsedAdjusts = try Self.parseGuideList(child)
            case "gdLst":
                parsedGuides = try Self.parseGuideList(child)
            case "ahLst":
                parsedAhLst = child
            case "cxnLst":
                parsedCxnLst = child
            case "rect":
                parsedTextRect = try Self.parseTextRect(child)
            case "pathLst":
                parsedPaths = try Self.parsePathList(child)
            default:
                break
            }
        }

        self.init(
            adjustValues: parsedAdjusts,
            guides: parsedGuides,
            paths: parsedPaths,
            textRect: parsedTextRect
        )
        self.adjustHandlesXML = parsedAhLst
        self.connectionSitesXML = parsedCxnLst
    }

    /// Serializes `CustomGeometry` into an OOXML `<a:custGeom>` `SwiftOfficeCore.XMLElement`
    /// conforming to ECMA-376 `CT_CustomGeometry2D` child sequence (`avLst`, `gdLst`, `ahLst`, `cxnLst`, `rect`, `pathLst`).
    public func toXMLElement(namespacePrefix: String = "a") -> SwiftOfficeCore.XMLElement {
        func qName(_ local: String) -> String {
            namespacePrefix.isEmpty ? local : "\(namespacePrefix):\(local)"
        }

        let avChildren = adjustValues.map { adj in
            SwiftOfficeCore.XMLElement(qName("gd"), [("name", adj.name), ("fmla", adj.formula)])
        }
        let gdChildren = guides.map { guide in
            SwiftOfficeCore.XMLElement(qName("gd"), [("name", guide.name), ("fmla", guide.formula)])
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

        var pathElements: [SwiftOfficeCore.XMLElement] = []
        for path in paths {
            var attrs: [(String, String)] = []
            if let w = path.width { attrs.append(("w", String(w))) }
            if let h = path.height { attrs.append(("h", String(h))) }
            if path.fillMode != .norm { attrs.append(("fill", path.fillMode.rawValue)) }
            if !path.stroke { attrs.append(("stroke", "0")) }
            if !path.extrusionOk { attrs.append(("extrusionOk", "0")) }

            var cmdElements: [SwiftOfficeCore.XMLElement] = []
            for cmd in path.commands {
                switch cmd {
                case .moveTo(let pt):
                    cmdElements.append(SwiftOfficeCore.XMLElement(qName("moveTo"), elements: [Self.makePointElement(pt, qName: qName)]))
                case .lineTo(let pt):
                    cmdElements.append(SwiftOfficeCore.XMLElement(qName("lnTo"), elements: [Self.makePointElement(pt, qName: qName)]))
                case .arcTo(let wR, let hR, let stAng, let swAng):
                    cmdElements.append(SwiftOfficeCore.XMLElement(
                        qName("arcTo"),
                        [
                            ("wR", wR.xmlAttributeValue),
                            ("hR", hR.xmlAttributeValue),
                            ("stAng", stAng.xmlAttributeValue),
                            ("swAng", swAng.xmlAttributeValue)
                        ]
                    ))
                case .quadBezTo(let c1, let end):
                    cmdElements.append(SwiftOfficeCore.XMLElement(
                        qName("quadBezTo"),
                        elements: [Self.makePointElement(c1, qName: qName), Self.makePointElement(end, qName: qName)]
                    ))
                case .cubicBezTo(let c1, let c2, let end):
                    cmdElements.append(SwiftOfficeCore.XMLElement(
                        qName("cubicBezTo"),
                        elements: [
                            Self.makePointElement(c1, qName: qName),
                            Self.makePointElement(c2, qName: qName),
                            Self.makePointElement(end, qName: qName)
                        ]
                    ))
                case .close:
                    cmdElements.append(SwiftOfficeCore.XMLElement(qName("close")))
                }
            }
            pathElements.append(SwiftOfficeCore.XMLElement(qName("path"), attrs, elements: cmdElements))
        }

        rootChildren.append(SwiftOfficeCore.XMLElement(qName("pathLst"), elements: pathElements))
        return SwiftOfficeCore.XMLElement(qName("custGeom"), elements: rootChildren)
    }

    private static func parseGuideList(_ element: SwiftOfficeCore.XMLElement) throws -> [GeometryGuide] {
        var guides: [GeometryGuide] = []
        for child in element.elementChildren where child.localName == "gd" {
            let name = try requiredAttribute("name", on: child, elementName: "gd")
            let fmla = try requiredAttribute("fmla", on: child, elementName: "gd")
            guides.append(GeometryGuide(name: name, formula: fmla))
        }
        return guides
    }

    private static func parseTextRect(_ element: SwiftOfficeCore.XMLElement) throws -> CustomTextRect {
        let l = try requiredAttribute("l", on: element, elementName: "rect")
        let t = try requiredAttribute("t", on: element, elementName: "rect")
        let r = try requiredAttribute("r", on: element, elementName: "rect")
        let b = try requiredAttribute("b", on: element, elementName: "rect")
        return CustomTextRect(left: .parse(l), top: .parse(t), right: .parse(r), bottom: .parse(b))
    }

    private static func parsePathList(_ element: SwiftOfficeCore.XMLElement) throws -> [CustomPath] {
        var paths: [CustomPath] = []
        for pathEl in element.elementChildren where pathEl.localName == "path" {
            let width = attribute("w", on: pathEl).flatMap { Int64($0.trimmingCharacters(in: .whitespaces)) }
            let height = attribute("h", on: pathEl).flatMap { Int64($0.trimmingCharacters(in: .whitespaces)) }
            let fillMode = attribute("fill", on: pathEl).flatMap { PathFillMode(rawValue: $0) } ?? .norm
            let stroke = parseXMLBool(attribute("stroke", on: pathEl), defaultValue: true)
            let extrusionOk = parseXMLBool(attribute("extrusionOk", on: pathEl), defaultValue: true)

            var commands: [PathCommand] = []
            for cmdEl in pathEl.elementChildren {
                switch cmdEl.localName {
                case "moveTo":
                    let pts = try parsePoints(in: cmdEl)
                    guard pts.count == 1 else {
                        throw CustomGeometryXMLParseError.invalidPointCount(command: "moveTo", expected: 1, actual: pts.count)
                    }
                    commands.append(.moveTo(pts[0]))
                case "lnTo":
                    let pts = try parsePoints(in: cmdEl)
                    guard pts.count == 1 else {
                        throw CustomGeometryXMLParseError.invalidPointCount(command: "lnTo", expected: 1, actual: pts.count)
                    }
                    commands.append(.lineTo(pts[0]))
                case "arcTo":
                    let wR = try requiredAttribute("wR", on: cmdEl, elementName: "arcTo")
                    let hR = try requiredAttribute("hR", on: cmdEl, elementName: "arcTo")
                    let stAng = try requiredAttribute("stAng", on: cmdEl, elementName: "arcTo")
                    let swAng = try requiredAttribute("swAng", on: cmdEl, elementName: "arcTo")
                    commands.append(.arcTo(wR: .parse(wR), hR: .parse(hR), stAng: .parse(stAng), swAng: .parse(swAng)))
                case "quadBezTo":
                    let pts = try parsePoints(in: cmdEl)
                    guard pts.count == 2 else {
                        throw CustomGeometryXMLParseError.invalidPointCount(command: "quadBezTo", expected: 2, actual: pts.count)
                    }
                    commands.append(.quadBezTo(control: pts[0], end: pts[1]))
                case "cubicBezTo":
                    let pts = try parsePoints(in: cmdEl)
                    guard pts.count == 3 else {
                        throw CustomGeometryXMLParseError.invalidPointCount(command: "cubicBezTo", expected: 3, actual: pts.count)
                    }
                    commands.append(.cubicBezTo(control1: pts[0], control2: pts[1], end: pts[2]))
                case "close":
                    commands.append(.close)
                default:
                    break
                }
            }

            paths.append(CustomPath(
                width: width,
                height: height,
                fillMode: fillMode,
                extrusionOk: extrusionOk,
                stroke: stroke,
                commands: commands
            ))
        }
        return paths
    }

    private static func parsePoints(in commandElement: SwiftOfficeCore.XMLElement) throws -> [GeometryPoint] {
        var pts: [GeometryPoint] = []
        for child in commandElement.elementChildren where child.localName == "pt" {
            let x = try requiredAttribute("x", on: child, elementName: "pt")
            let y = try requiredAttribute("y", on: child, elementName: "pt")
            pts.append(GeometryPoint(x: .parse(x), y: .parse(y)))
        }
        return pts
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
        guard let element else {
            return SwiftOfficeCore.XMLElement(qName(defaultLocal))
        }
        let children: [SwiftOfficeCore.XMLChild] = element.children.map { child in
            switch child {
            case .text(let s):
                return .text(s)
            case .element(let el):
                return .element(rewrittenPrefix(el, defaultLocal: el.localName, qName: qName))
            }
        }
        return SwiftOfficeCore.XMLElement(
            qName(element.localName),
            attributes: element.attributes,
            children: children
        )
    }

    private static func attribute(_ name: String, on element: SwiftOfficeCore.XMLElement) -> String? {
        element[attribute: name] ?? element.attribute(localName: name)
    }

    private static func requiredAttribute(_ name: String, on element: SwiftOfficeCore.XMLElement, elementName: String) throws -> String {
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
        case "1", "true", "t", "on":
            return true
        case "0", "false", "f", "off":
            return false
        default:
            return defaultValue
        }
    }
}

// MARK: - 3. Preset Geometries (`a:prstGeom` Engine & Rich Preset Catalog)

public enum DrawingMLPresetShape: String, Sendable, Hashable, Codable, CaseIterable {
    // Foundational Shapes
    case line
    case rect
    case roundRect
    case snip1Rect
    case ellipse
    case triangle
    case rtTriangle
    case parallelogram
    case trapezoid
    case diamond
    case pentagon
    case hexagon
    case heptagon
    case octagon
    case decagon
    case dodecagon
    case plus
    case donut
    case chevron
    case homePlate
    case rightArrow
    case leftArrow
    case upArrow
    case downArrow
    case heart
    case lightningBolt

    // Flowchart Shapes
    case flowChartProcess
    case flowChartDecision
    case flowChartTerminator
    case flowChartData
    case flowChartInputOutput
    case flowChartDocument
    case flowChartPredefinedProcess
    case flowChartManualInput
    case flowChartPreparation
    case flowChartConnector
    case flowChartMagneticDisk
    case can

    // Stars
    case star4
    case star5
    case star6
    case star7
    case star8
    case star10
    case star12
    case star16
    case star24
    case star32

    // Brackets & Braces
    case leftBracket
    case rightBracket
    case leftBrace
    case rightBrace
    case bracketPair
    case bracePair

    // Extended Arrows
    case leftRightArrow
    case upDownArrow
    case quadArrow
    case bentArrow
    case uturnArrow
    case curvedRightArrow
    case notchedRightArrow
    case stripedRightArrow

    // Snip / Round Rectangles, Decorative & Math Shapes
    case snip2SameRect
    case snip2DiagRect
    case snipRoundRect
    case round1Rect
    case round2SameRect
    case round2DiagRect
    case foldedCorner
    case frame
    case halfFrame
    case plaque
    case teardrop
    case moon
    case sun
    case noSmoking
    case ribbon2
    case wave
    case doubleWave
    case mathPlus
    case mathMinus
    case mathMultiply
    case mathDivide
    case mathEqual
    case mathNotEqual

    // Circular Sectors & Callouts
    case pie
    case blockArc
    case chord
    case arc
    case wedgeRoundRectCallout
    case wedgeRectCallout
    case cloud
}

extension DrawingMLPresetShape {
    /// Resolves the preset geometry into platform-neutral `[ResolvedSubpath]` preserving per-subpath fill/shading & stroke flags.
    public func resolveSubpaths(
        width rawWidth: Double,
        height rawHeight: Double,
        adjustValues: [String: Double] = [:]
    ) -> [ResolvedSubpath] {
        let w = max(0.0, DrawingMLUnits.sanitize(rawWidth))
        let h = max(0.0, DrawingMLUnits.sanitize(rawHeight))
        let ss = min(w, h)
        let hc = w * 0.5
        let vc = h * 0.5

        @inline(__always)
        func adj(_ key: String = "adj", default defaultValue: Double, min minVal: Double, max maxVal: Double) -> Double {
            let v = adjustValues[key] ?? defaultValue
            return Swift.min(Swift.max(DrawingMLUnits.sanitize(v), minVal), maxVal)
        }

        switch self {
        // MARK: Foundational Shapes

        case .line:
            let ops: [ResolvedPathOp] = [
                .moveTo(ResolvedPoint(x: 0, y: 0)),
                .lineTo(ResolvedPoint(x: w, y: h))
            ]
            return [ResolvedSubpath(operations: ops, fillMode: .none, stroke: true)]

        case .rect, .flowChartProcess:
            return [Self.polygonSubpath([
                ResolvedPoint(x: 0, y: 0),
                ResolvedPoint(x: w, y: 0),
                ResolvedPoint(x: w, y: h),
                ResolvedPoint(x: 0, y: h)
            ])]

        case .roundRect:
            let a = adj(default: 16_667, min: 0, max: 50_000)
            let r = ss * a / 100_000.0
            return [Self.roundedCornersRectSubpath(w: w, h: h, rTL: r, rTR: r, rBR: r, rBL: r)]

        case .snip1Rect:
            let a = adj(default: 16_667, min: 0, max: 50_000)
            let d = ss * a / 100_000.0
            return [Self.polygonSubpath([
                ResolvedPoint(x: 0, y: 0),
                ResolvedPoint(x: w - d, y: 0),
                ResolvedPoint(x: w, y: d),
                ResolvedPoint(x: w, y: h),
                ResolvedPoint(x: 0, y: h)
            ])]

        case .ellipse, .flowChartConnector:
            var ops: [ResolvedPathOp] = []
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops,
                cx: hc,
                cy: vc,
                rx: hc,
                ry: vc,
                startPsi: 0.0,
                deltaPsi: 2.0 * .pi,
                startAction: .moveTo
            )
            ops.append(.close)
            return [ResolvedSubpath(operations: ops)]

        case .triangle:
            let a = adj(default: 50_000, min: 0, max: 100_000)
            let xTop = w * a / 100_000.0
            return [Self.polygonSubpath([
                ResolvedPoint(x: xTop, y: 0),
                ResolvedPoint(x: w, y: h),
                ResolvedPoint(x: 0, y: h)
            ])]

        case .rtTriangle:
            return [Self.polygonSubpath([
                ResolvedPoint(x: 0, y: 0),
                ResolvedPoint(x: w, y: h),
                ResolvedPoint(x: 0, y: h)
            ])]

        case .parallelogram:
            let maxAdj = (ss > 0) ? (100_000.0 * w / ss) : 100_000.0
            let a = adj(default: 25_000, min: 0, max: maxAdj)
            let dx = ss * a / 100_000.0
            return [Self.polygonSubpath([
                ResolvedPoint(x: dx, y: 0),
                ResolvedPoint(x: w, y: 0),
                ResolvedPoint(x: w - dx, y: h),
                ResolvedPoint(x: 0, y: h)
            ])]

        case .trapezoid:
            let maxAdj = (ss > 0) ? (50_000.0 * w / ss) : 50_000.0
            let a = adj(default: 25_000, min: 0, max: maxAdj)
            let dx = ss * a / 100_000.0
            return [Self.polygonSubpath([
                ResolvedPoint(x: dx, y: 0),
                ResolvedPoint(x: w - dx, y: 0),
                ResolvedPoint(x: w, y: h),
                ResolvedPoint(x: 0, y: h)
            ])]

        case .diamond, .flowChartDecision:
            return [Self.polygonSubpath([
                ResolvedPoint(x: hc, y: 0),
                ResolvedPoint(x: w, y: vc),
                ResolvedPoint(x: hc, y: h),
                ResolvedPoint(x: 0, y: vc)
            ])]

        case .pentagon:
            return [Self.regularPolygonSubpath(sides: 5, w: w, h: h)]

        case .hexagon:
            let maxAdj = (ss > 0) ? (50_000.0 * w / ss) : 50_000.0
            let a = adj(default: 25_000, min: 0, max: maxAdj)
            let dx = ss * a / 100_000.0
            return [Self.polygonSubpath([
                ResolvedPoint(x: dx, y: 0),
                ResolvedPoint(x: w - dx, y: 0),
                ResolvedPoint(x: w, y: vc),
                ResolvedPoint(x: w - dx, y: h),
                ResolvedPoint(x: dx, y: h),
                ResolvedPoint(x: 0, y: vc)
            ])]

        case .heptagon:
            return [Self.regularPolygonSubpath(sides: 7, w: w, h: h)]

        case .octagon:
            let a = adj(default: 29_289, min: 0, max: 50_000)
            let d = ss * a / 100_000.0
            return [Self.polygonSubpath([
                ResolvedPoint(x: d, y: 0),
                ResolvedPoint(x: w - d, y: 0),
                ResolvedPoint(x: w, y: d),
                ResolvedPoint(x: w, y: h - d),
                ResolvedPoint(x: w - d, y: h),
                ResolvedPoint(x: d, y: h),
                ResolvedPoint(x: 0, y: h - d),
                ResolvedPoint(x: 0, y: d)
            ])]

        case .decagon:
            return [Self.regularPolygonSubpath(sides: 10, w: w, h: h)]

        case .dodecagon:
            return [Self.regularPolygonSubpath(sides: 12, w: w, h: h)]

        case .plus:
            let a = adj(default: 25_000, min: 0, max: 50_000)
            let d = ss * a / 100_000.0
            let x1 = d
            let x2 = w - d
            let y1 = d
            let y2 = h - d
            return [Self.polygonSubpath([
                ResolvedPoint(x: x1, y: 0),
                ResolvedPoint(x: x2, y: 0),
                ResolvedPoint(x: x2, y: y1),
                ResolvedPoint(x: w, y: y1),
                ResolvedPoint(x: w, y: y2),
                ResolvedPoint(x: x2, y: y2),
                ResolvedPoint(x: x2, y: h),
                ResolvedPoint(x: x1, y: h),
                ResolvedPoint(x: x1, y: y2),
                ResolvedPoint(x: 0, y: y2),
                ResolvedPoint(x: 0, y: y1),
                ResolvedPoint(x: x1, y: y1)
            ])]

        case .donut:
            let a = adj(default: 25_000, min: 0, max: 50_000)
            let dr = ss * a / 100_000.0
            let irx = max(0.0, hc - dr)
            let iry = max(0.0, vc - dr)
            var ops: [ResolvedPathOp] = []
            // Outer clockwise
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: hc, cy: vc, rx: hc, ry: vc, startPsi: 0.0, deltaPsi: 2.0 * .pi, startAction: .moveTo
            )
            ops.append(.close)
            if irx > 0.0 && iry > 0.0 {
                // Inner hole counter-clockwise
                DrawingMLArcBuilder.appendCenteredParametricArc(
                    to: &ops, cx: hc, cy: vc, rx: irx, ry: iry, startPsi: 0.0, deltaPsi: -2.0 * .pi, startAction: .moveTo
                )
                ops.append(.close)
            }
            return [ResolvedSubpath(operations: ops)]

        case .chevron:
            let maxAdj = (ss > 0) ? (100_000.0 * w / ss) : 100_000.0
            let a = adj(default: 50_000, min: 0, max: maxAdj)
            let dx = min(w, ss * a / 100_000.0)
            return [Self.polygonSubpath([
                ResolvedPoint(x: 0, y: 0),
                ResolvedPoint(x: w - dx, y: 0),
                ResolvedPoint(x: w, y: vc),
                ResolvedPoint(x: w - dx, y: h),
                ResolvedPoint(x: 0, y: h),
                ResolvedPoint(x: dx, y: vc)
            ])]

        case .homePlate:
            let maxAdj = (ss > 0) ? (100_000.0 * w / ss) : 100_000.0
            let a = adj(default: 50_000, min: 0, max: maxAdj)
            let dx = min(w, ss * a / 100_000.0)
            return [Self.polygonSubpath([
                ResolvedPoint(x: 0, y: 0),
                ResolvedPoint(x: w - dx, y: 0),
                ResolvedPoint(x: w, y: vc),
                ResolvedPoint(x: w - dx, y: h),
                ResolvedPoint(x: 0, y: h)
            ])]

        case .rightArrow, .leftArrow, .upArrow, .downArrow:
            let vertical = self == .upArrow || self == .downArrow
            let reversed = self == .leftArrow || self == .upArrow
            let alongLen = vertical ? h : w
            let acrossLen = vertical ? w : h
            let maxAdj2 = (ss > 0) ? (100_000.0 * alongLen / ss) : 100_000.0
            let a1 = adj("adj1", default: 50_000, min: 0, max: 100_000)
            let a2 = adj("adj2", default: 50_000, min: 0, max: maxAdj2)
            let halfShaft = acrossLen * a1 / 200_000.0
            let headLen = min(alongLen, ss * a2 / 100_000.0)
            let mid = acrossLen * 0.5
            let base = alongLen - headLen
            let local: [(Double, Double)] = [
                (0, mid - halfShaft),
                (base, mid - halfShaft),
                (base, 0),
                (alongLen, mid),
                (base, acrossLen),
                (base, mid + halfShaft),
                (0, mid + halfShaft)
            ]
            return [Self.polygonSubpath(local.map { along, side in
                let a = reversed ? (alongLen - along) : along
                return vertical ? ResolvedPoint(x: side, y: a) : ResolvedPoint(x: a, y: side)
            })]

        case .heart:
            let ops: [ResolvedPathOp] = [
                .moveTo(ResolvedPoint(x: hc, y: h * 0.25)),
                .cubicTo(
                    control1: ResolvedPoint(x: hc, y: 0.0),
                    control2: ResolvedPoint(x: w, y: 0.0),
                    end: ResolvedPoint(x: w, y: h * 0.30)
                ),
                .cubicTo(
                    control1: ResolvedPoint(x: w, y: h * 0.58),
                    control2: ResolvedPoint(x: hc, y: h * 0.78),
                    end: ResolvedPoint(x: hc, y: h)
                ),
                .cubicTo(
                    control1: ResolvedPoint(x: hc, y: h * 0.78),
                    control2: ResolvedPoint(x: 0.0, y: h * 0.58),
                    end: ResolvedPoint(x: 0.0, y: h * 0.30)
                ),
                .cubicTo(
                    control1: ResolvedPoint(x: 0.0, y: 0.0),
                    control2: ResolvedPoint(x: hc, y: 0.0),
                    end: ResolvedPoint(x: hc, y: h * 0.25)
                ),
                .close
            ]
            return [ResolvedSubpath(operations: ops)]

        case .lightningBolt:
            return [Self.polygonSubpath([
                ResolvedPoint(x: w * 0.386, y: 0.0),
                ResolvedPoint(x: 0.0, y: h * 0.183),
                ResolvedPoint(x: w * 0.346, y: h * 0.395),
                ResolvedPoint(x: w * 0.228, y: h * 0.456),
                ResolvedPoint(x: w * 0.556, y: h * 0.654),
                ResolvedPoint(x: w * 0.455, y: h * 0.703),
                ResolvedPoint(x: w, y: h),
                ResolvedPoint(x: w * 0.678, y: h * 0.613),
                ResolvedPoint(x: w * 0.763, y: h * 0.569),
                ResolvedPoint(x: w * 0.502, y: h * 0.336),
                ResolvedPoint(x: w * 0.587, y: h * 0.299)
            ])]

        // MARK: Flowchart Shapes

        case .flowChartTerminator:
            // ECMA-376 `flowChartTerminator`: wR = w/6, hR = h/2
            let rx = w / 6.0
            let ry = vc
            var ops: [ResolvedPathOp] = [
                .moveTo(ResolvedPoint(x: rx, y: 0.0)),
                .lineTo(ResolvedPoint(x: w - rx, y: 0.0))
            ]
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops,
                cx: w - rx,
                cy: vc,
                rx: rx,
                ry: ry,
                startPsi: -.pi * 0.5,
                deltaPsi: .pi,
                startAction: .continueFromCurrent
            )
            ops.append(.lineTo(ResolvedPoint(x: rx, y: h)))
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops,
                cx: rx,
                cy: vc,
                rx: rx,
                ry: ry,
                startPsi: .pi * 0.5,
                deltaPsi: .pi,
                startAction: .continueFromCurrent
            )
            ops.append(.close)
            return [ResolvedSubpath(operations: ops)]

        case .flowChartData, .flowChartInputOutput:
            let dx = w / 5.0
            return [Self.polygonSubpath([
                ResolvedPoint(x: dx, y: 0.0),
                ResolvedPoint(x: w, y: 0.0),
                ResolvedPoint(x: w - dx, y: h),
                ResolvedPoint(x: 0.0, y: h)
            ])]

        case .flowChartDocument:
            // Wavy document bottom tangent to y = h
            let sX = w / 21_600.0
            let sY = h / 21_600.0
            let ops: [ResolvedPathOp] = [
                .moveTo(ResolvedPoint(x: 0.0, y: 0.0)),
                .lineTo(ResolvedPoint(x: w, y: 0.0)),
                .lineTo(ResolvedPoint(x: w, y: 17_380.0 * sY)),
                .cubicTo(
                    control1: ResolvedPoint(x: 10_800.0 * sX, y: 17_250.0 * sY),
                    control2: ResolvedPoint(x: 11_042.0 * sX, y: 24_250.0 * sY),
                    end: ResolvedPoint(x: 0.0, y: 20_450.0 * sY)
                ),
                .close
            ]
            return [ResolvedSubpath(operations: ops)]

        case .flowChartPredefinedProcess:
            let barX = w / 8.0
            let body = Self.polygonSubpath([
                ResolvedPoint(x: 0.0, y: 0.0),
                ResolvedPoint(x: w, y: 0.0),
                ResolvedPoint(x: w, y: h),
                ResolvedPoint(x: 0.0, y: h)
            ], fillMode: .norm, stroke: true)
            let innerLines = ResolvedSubpath(
                operations: [
                    .moveTo(ResolvedPoint(x: barX, y: 0.0)),
                    .lineTo(ResolvedPoint(x: barX, y: h)),
                    .moveTo(ResolvedPoint(x: w - barX, y: 0.0)),
                    .lineTo(ResolvedPoint(x: w - barX, y: h))
                ],
                fillMode: .none,
                stroke: true
            )
            return [body, innerLines]

        case .flowChartManualInput:
            return [Self.polygonSubpath([
                ResolvedPoint(x: 0.0, y: h / 5.0),
                ResolvedPoint(x: w, y: 0.0),
                ResolvedPoint(x: w, y: h),
                ResolvedPoint(x: 0.0, y: h)
            ])]

        case .flowChartPreparation:
            let dx = w / 5.0
            return [Self.polygonSubpath([
                ResolvedPoint(x: dx, y: 0.0),
                ResolvedPoint(x: w - dx, y: 0.0),
                ResolvedPoint(x: w, y: vc),
                ResolvedPoint(x: w - dx, y: h),
                ResolvedPoint(x: dx, y: h),
                ResolvedPoint(x: 0.0, y: vc)
            ])]

        case .flowChartMagneticDisk:
            return Self.cylinderSubpaths(w: w, h: h, capRy: h / 6.0)

        case .can:
            let maxAdj = (ss > 0.0) ? (100_000.0 * h / ss) : 100_000.0
            let a = adj(default: 25_000, min: 0, max: maxAdj)
            let capRy = min(vc, ss * a / 200_000.0)
            return Self.cylinderSubpaths(w: w, h: h, capRy: capRy)

        // MARK: Stars

        case .star4:
            return [Self.starSubpath(points: 4, w: w, h: h, adj: adj(default: 12_500, min: 0, max: 50_000))]
        case .star5:
            return [Self.starSubpath(points: 5, w: w, h: h, adj: adj(default: 19_098, min: 0, max: 50_000))]
        case .star6:
            return [Self.starSubpath(points: 6, w: w, h: h, adj: adj(default: 28_868, min: 0, max: 50_000))]
        case .star7:
            return [Self.starSubpath(points: 7, w: w, h: h, adj: adj(default: 34_601, min: 0, max: 50_000))]
        case .star8:
            return [Self.starSubpath(points: 8, w: w, h: h, adj: adj(default: 37_500, min: 0, max: 50_000))]
        case .star10:
            return [Self.starSubpath(points: 10, w: w, h: h, adj: adj(default: 42_533, min: 0, max: 50_000))]
        case .star12:
            return [Self.starSubpath(points: 12, w: w, h: h, adj: adj(default: 37_500, min: 0, max: 50_000))]
        case .star16:
            return [Self.starSubpath(points: 16, w: w, h: h, adj: adj(default: 37_500, min: 0, max: 50_000))]
        case .star24:
            return [Self.starSubpath(points: 24, w: w, h: h, adj: adj(default: 37_500, min: 0, max: 50_000))]
        case .star32:
            return [Self.starSubpath(points: 32, w: w, h: h, adj: adj(default: 37_500, min: 0, max: 50_000))]

        // MARK: Brackets & Braces

        case .leftBracket:
            let maxAdj = (ss > 0.0) ? (50_000.0 * h / ss) : 50_000.0
            let a = adj(default: 8_333, min: 0, max: maxAdj)
            let ry = min(vc, ss * a / 100_000.0)
            let curve = Self.singleBracketCurve(w: w, h: h, ry: ry, isLeft: true)
            var fillOps = curve
            fillOps.append(.close)
            return [
                ResolvedSubpath(operations: fillOps, fillMode: .norm, stroke: false),
                ResolvedSubpath(operations: curve, fillMode: .none, stroke: true)
            ]

        case .rightBracket:
            let maxAdj = (ss > 0.0) ? (50_000.0 * h / ss) : 50_000.0
            let a = adj(default: 8_333, min: 0, max: maxAdj)
            let ry = min(vc, ss * a / 100_000.0)
            let curve = Self.singleBracketCurve(w: w, h: h, ry: ry, isLeft: false)
            var fillOps = curve
            fillOps.append(.close)
            return [
                ResolvedSubpath(operations: fillOps, fillMode: .norm, stroke: false),
                ResolvedSubpath(operations: curve, fillMode: .none, stroke: true)
            ]

        case .bracketPair:
            let a = adj(default: 16_667, min: 0, max: 50_000)
            let r = ss * a / 100_000.0
            let fillSubpath = Self.roundedCornersRectSubpath(
                w: w, h: h, rTL: r, rTR: r, rBR: r, rBL: r, fillMode: .norm, stroke: false
            )
            var strokeOps: [ResolvedPathOp] = []
            // Left open bracket
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &strokeOps, cx: r, cy: r, rx: r, ry: r, startPsi: -.pi * 0.5, deltaPsi: -.pi * 0.5, startAction: .moveTo
            )
            strokeOps.append(.lineTo(ResolvedPoint(x: 0.0, y: h - r)))
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &strokeOps, cx: r, cy: h - r, rx: r, ry: r, startPsi: .pi, deltaPsi: -.pi * 0.5, startAction: .continueFromCurrent
            )
            // Right open bracket
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &strokeOps, cx: w - r, cy: r, rx: r, ry: r, startPsi: -.pi * 0.5, deltaPsi: .pi * 0.5, startAction: .moveTo
            )
            strokeOps.append(.lineTo(ResolvedPoint(x: w, y: h - r)))
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &strokeOps, cx: w - r, cy: h - r, rx: r, ry: r, startPsi: 0.0, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
            )
            return [
                fillSubpath,
                ResolvedSubpath(operations: strokeOps, fillMode: .none, stroke: true)
            ]

        case .leftBrace:
            let maxAdj1 = (ss > 0.0) ? (25_000.0 * h / ss) : 25_000.0
            let a1 = adj("adj1", default: 8_333, min: 0, max: maxAdj1)
            let qy = min(h * 0.25, ss * a1 / 100_000.0)
            let minA2 = (h > 0.0) ? (100_000.0 * (2.0 * qy) / h) : 50_000.0
            let maxA2 = 100_000.0 - minA2
            let a2 = adj("adj2", default: 50_000, min: min(minA2, maxA2), max: max(minA2, maxA2))
            let yTip = h * a2 / 100_000.0
            let curve = Self.singleBraceCurve(xOuter: w, xSpine: hc, xTip: 0.0, h: h, qy: qy, yTip: yTip, isLeft: true)
            var fillOps = curve
            fillOps.append(.close)
            return [
                ResolvedSubpath(operations: fillOps, fillMode: .norm, stroke: false),
                ResolvedSubpath(operations: curve, fillMode: .none, stroke: true)
            ]

        case .rightBrace:
            let maxAdj1 = (ss > 0.0) ? (25_000.0 * h / ss) : 25_000.0
            let a1 = adj("adj1", default: 8_333, min: 0, max: maxAdj1)
            let qy = min(h * 0.25, ss * a1 / 100_000.0)
            let minA2 = (h > 0.0) ? (100_000.0 * (2.0 * qy) / h) : 50_000.0
            let maxA2 = 100_000.0 - minA2
            let a2 = adj("adj2", default: 50_000, min: min(minA2, maxA2), max: max(minA2, maxA2))
            let yTip = h * a2 / 100_000.0
            let curve = Self.singleBraceCurve(xOuter: 0.0, xSpine: hc, xTip: w, h: h, qy: qy, yTip: yTip, isLeft: false)
            var fillOps = curve
            fillOps.append(.close)
            return [
                ResolvedSubpath(operations: fillOps, fillMode: .norm, stroke: false),
                ResolvedSubpath(operations: curve, fillMode: .none, stroke: true)
            ]

        case .bracePair:
            let a = adj(default: 8_333, min: 0, max: 25_000)
            let q = ss * a / 100_000.0
            let leftCurve = Self.singleBraceCurve(xOuter: 2.0 * q, xSpine: q, xTip: 0.0, h: h, qy: q, yTip: vc, isLeft: true)
            let rightCurve = Self.singleBraceCurve(xOuter: w - 2.0 * q, xSpine: w - q, xTip: w, h: h, qy: q, yTip: vc, isLeft: false)

            // Continuous filled interior connecting left brace to reversed/bottom-to-top right brace
            var fillOps = leftCurve
            fillOps.append(.lineTo(ResolvedPoint(x: w - 2.0 * q, y: h)))
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &fillOps, cx: w - 2.0 * q, cy: h - q, rx: q, ry: q, startPsi: .pi * 0.5, deltaPsi: -.pi * 0.5, startAction: .continueFromCurrent
            )
            fillOps.append(.lineTo(ResolvedPoint(x: w - q, y: vc + q)))
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &fillOps, cx: w, cy: vc + q, rx: q, ry: q, startPsi: .pi, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
            )
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &fillOps, cx: w, cy: vc - q, rx: q, ry: q, startPsi: .pi * 0.5, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
            )
            fillOps.append(.lineTo(ResolvedPoint(x: w - q, y: q)))
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &fillOps, cx: w - 2.0 * q, cy: q, rx: q, ry: q, startPsi: 0.0, deltaPsi: -.pi * 0.5, startAction: .continueFromCurrent
            )
            fillOps.append(.close)

            var strokeOps = leftCurve
            strokeOps.append(contentsOf: rightCurve)
            return [
                ResolvedSubpath(operations: fillOps, fillMode: .norm, stroke: false),
                ResolvedSubpath(operations: strokeOps, fillMode: .none, stroke: true)
            ]

        // MARK: Extended Arrows

        case .leftRightArrow, .upDownArrow:
            let vertical = self == .upDownArrow
            let alongLen = vertical ? h : w
            let acrossLen = vertical ? w : h
            let maxAdj2 = (ss > 0.0) ? (50_000.0 * alongLen / ss) : 50_000.0
            let a1 = adj("adj1", default: 50_000, min: 0, max: 100_000)
            let a2 = adj("adj2", default: 50_000, min: 0, max: maxAdj2)
            let halfShaft = acrossLen * a1 / 200_000.0
            let headLen = min(alongLen * 0.5, ss * a2 / 100_000.0)
            let mid = acrossLen * 0.5
            let local: [(Double, Double)] = [
                (0.0, mid),
                (headLen, 0.0),
                (headLen, mid - halfShaft),
                (alongLen - headLen, mid - halfShaft),
                (alongLen - headLen, 0.0),
                (alongLen, mid),
                (alongLen - headLen, acrossLen),
                (alongLen - headLen, mid + halfShaft),
                (headLen, mid + halfShaft),
                (headLen, acrossLen)
            ]
            return [Self.polygonSubpath(local.map { along, side in
                vertical ? ResolvedPoint(x: side, y: along) : ResolvedPoint(x: along, y: side)
            })]

        case .quadArrow:
            let a2 = adj("adj2", default: 22_500, min: 0, max: 50_000)
            let a1 = adj("adj1", default: 22_500, min: 0, max: a2 * 2.0)
            let hw = min(ss * 0.5, ss * a2 / 100_000.0)
            let sh = min(hw, ss * a1 / 200_000.0)
            let maxHead = max(0.0, min(hc - sh, vc - sh))
            let a3 = adj("adj3", default: 22_500, min: 0, max: 50_000)
            let hl = min(maxHead, ss * a3 / 100_000.0)

            // 28-vertex symmetric 4-way arrow
            return [Self.polygonSubpath([
                // Left arm
                ResolvedPoint(x: 0.0, y: vc),
                ResolvedPoint(x: hl, y: vc - hw),
                ResolvedPoint(x: hl, y: vc - sh),
                ResolvedPoint(x: hc - sh, y: vc - sh),
                // Top arm
                ResolvedPoint(x: hc - sh, y: hl),
                ResolvedPoint(x: hc - hw, y: hl),
                ResolvedPoint(x: hc, y: 0.0),
                ResolvedPoint(x: hc + hw, y: hl),
                ResolvedPoint(x: hc + sh, y: hl),
                ResolvedPoint(x: hc + sh, y: vc - sh),
                // Right arm
                ResolvedPoint(x: w - hl, y: vc - sh),
                ResolvedPoint(x: w - hl, y: vc - hw),
                ResolvedPoint(x: w, y: vc),
                ResolvedPoint(x: w - hl, y: vc + hw),
                ResolvedPoint(x: w - hl, y: vc + sh),
                ResolvedPoint(x: hc + sh, y: vc + sh),
                // Bottom arm
                ResolvedPoint(x: hc + sh, y: h - hl),
                ResolvedPoint(x: hc + hw, y: h - hl),
                ResolvedPoint(x: hc, y: h),
                ResolvedPoint(x: hc - hw, y: h - hl),
                ResolvedPoint(x: hc - sh, y: h - hl),
                ResolvedPoint(x: hc - sh, y: vc + sh),
                // Left arm bottom return
                ResolvedPoint(x: hl, y: vc + sh),
                ResolvedPoint(x: hl, y: vc + hw)
            ])]

        case .bentArrow:
            let a2 = adj("adj2", default: 25_000, min: 0, max: 50_000)
            let a1 = adj("adj1", default: 25_000, min: 0, max: a2 * 2.0)
            let a3 = adj("adj3", default: 25_000, min: 0, max: 50_000)
            let a4 = adj("adj4", default: 43_750, min: 0, max: 100_000)

            let yTip = min(vc, ss * a2 / 100_000.0)
            let th = min(2.0 * yTip, min(w * 0.5, ss * a1 / 100_000.0))
            let y1 = yTip - th * 0.5
            let y3 = yTip + th * 0.5
            let hl = min(w - th, ss * a3 / 100_000.0)
            let xBase = w - hl

            let maxRIn = max(0.0, min(xBase - th, h - y3))
            let rIn = min(maxRIn, ss * a4 / 100_000.0)
            let rOut = th + rIn

            var ops: [ResolvedPathOp] = [
                .moveTo(ResolvedPoint(x: 0.0, y: h)),
                .lineTo(ResolvedPoint(x: 0.0, y: y1 + rOut))
            ]
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops,
                cx: rOut,
                cy: y1 + rOut,
                rx: rOut,
                ry: rOut,
                startPsi: .pi,
                deltaPsi: .pi * 0.5,
                startAction: .continueFromCurrent
            )
            ops.append(.lineTo(ResolvedPoint(x: xBase, y: y1)))
            ops.append(.lineTo(ResolvedPoint(x: xBase, y: 0.0)))
            ops.append(.lineTo(ResolvedPoint(x: w, y: yTip)))
            ops.append(.lineTo(ResolvedPoint(x: xBase, y: 2.0 * yTip)))
            ops.append(.lineTo(ResolvedPoint(x: xBase, y: y3)))
            ops.append(.lineTo(ResolvedPoint(x: rOut, y: y3)))
            if rIn > 0.0 {
                DrawingMLArcBuilder.appendCenteredParametricArc(
                    to: &ops,
                    cx: rOut,
                    cy: y3 + rIn,
                    rx: rIn,
                    ry: rIn,
                    startPsi: -.pi * 0.5,
                    deltaPsi: -.pi * 0.5,
                    startAction: .continueFromCurrent
                )
            }
            ops.append(.lineTo(ResolvedPoint(x: th, y: h)))
            ops.append(.close)
            return [ResolvedSubpath(operations: ops)]

        case .uturnArrow:
            let a1 = adj("adj1", default: 25_000, min: 0, max: 50_000)
            let a2 = adj("adj2", default: 25_000, min: 0, max: 50_000)
            let a3 = adj("adj3", default: 25_000, min: 0, max: 50_000)
            let a5 = adj("adj5", default: 75_000, min: 25_000, max: 100_000)

            let hw = min(w * 0.4, ss * a2 / 100_000.0)
            let th = min(2.0 * hw, min(w * 0.35, ss * a1 / 100_000.0))
            let xTip = w - hw
            let xRightOuter = xTip + th * 0.5
            let xRightInner = max(th, xTip - th * 0.5)
            let rOutX = xRightOuter * 0.5
            let rInX = max(0.0, (xRightInner - th) * 0.5)

            let yTip = min(h, max(th * 1.5, h * a5 / 100_000.0))
            let hl = min(yTip * 0.6, ss * a3 / 100_000.0)
            let rOutY = min(rOutX, max(th, yTip - hl))
            let rInY = max(0.0, rOutY - th)
            let yBase = max(rOutY, yTip - hl)

            var ops: [ResolvedPathOp] = [
                .moveTo(ResolvedPoint(x: 0.0, y: h)),
                .lineTo(ResolvedPoint(x: 0.0, y: rOutY))
            ]
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops,
                cx: rOutX,
                cy: rOutY,
                rx: rOutX,
                ry: rOutY,
                startPsi: .pi,
                deltaPsi: .pi,
                startAction: .continueFromCurrent
            )
            ops.append(.lineTo(ResolvedPoint(x: xRightOuter, y: yBase)))
            ops.append(.lineTo(ResolvedPoint(x: w, y: yBase)))
            ops.append(.lineTo(ResolvedPoint(x: xTip, y: yTip)))
            ops.append(.lineTo(ResolvedPoint(x: xTip - hw, y: yBase)))
            ops.append(.lineTo(ResolvedPoint(x: xRightInner, y: yBase)))
            ops.append(.lineTo(ResolvedPoint(x: xRightInner, y: rOutY)))
            if rInX > 0.0 && rInY > 0.0 {
                DrawingMLArcBuilder.appendCenteredParametricArc(
                    to: &ops,
                    cx: th + rInX,
                    cy: rOutY,
                    rx: rInX,
                    ry: rInY,
                    startPsi: 0.0,
                    deltaPsi: -.pi,
                    startAction: .continueFromCurrent
                )
            } else {
                ops.append(.lineTo(ResolvedPoint(x: th, y: rOutY)))
            }
            ops.append(.lineTo(ResolvedPoint(x: th, y: h)))
            ops.append(.close)
            return [ResolvedSubpath(operations: ops)]

        case .curvedRightArrow:
            let a1 = adj("adj1", default: 25_000, min: 5_000, max: 50_000)
            let a2 = adj("adj2", default: 50_000, min: a1, max: 75_000)
            let a3 = adj("adj3", default: 25_000, min: 0, max: 60_000)

            let th = min(h * 0.35, ss * a1 / 100_000.0)
            let hh = max(th, min(h * 0.65, ss * a2 / 100_000.0))
            let hl = min(w * 0.55, ss * a3 / 100_000.0)
            let rx = max(1e-6, w - hl)
            let ry = max(th * 0.52, (h - 0.5 * (th + hh)) * 0.5)

            // Exact intersection angle between upper back-ribbon bottom and lower front-ribbon top
            let sinPhi = min(1.0, max(0.0, th / (2.0 * ry)))
            let phi = asin(sinPhi)

            let yShaftTop = 2.0 * ry
            let yShaftBot = yShaftTop + th
            let yTip = yShaftTop + th * 0.5
            let yWingTop = yTip - hh * 0.5
            let yWingBot = min(h, yTip + hh * 0.5)

            // 1. Back ribbon fold (`darken`)
            var backOps: [ResolvedPathOp] = []
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &backOps,
                cx: rx,
                cy: ry,
                rx: rx,
                ry: ry,
                startPsi: -.pi * 0.5,
                deltaPsi: -(.pi * 0.5 - phi),
                startAction: .moveTo
            )
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &backOps,
                cx: rx,
                cy: ry + th,
                rx: rx,
                ry: ry,
                startPsi: .pi + phi,
                deltaPsi: .pi * 0.5 - phi,
                startAction: .continueFromCurrent
            )
            backOps.append(.close)

            // 2. Front ribbon + arrowhead (`norm`)
            var frontOps: [ResolvedPathOp] = []
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &frontOps,
                cx: rx,
                cy: ry,
                rx: rx,
                ry: ry,
                startPsi: .pi,
                deltaPsi: -.pi * 0.5,
                startAction: .moveTo
            )
            frontOps.append(.lineTo(ResolvedPoint(x: rx, y: yWingTop)))
            frontOps.append(.lineTo(ResolvedPoint(x: w, y: yTip)))
            frontOps.append(.lineTo(ResolvedPoint(x: rx, y: yWingBot)))
            frontOps.append(.lineTo(ResolvedPoint(x: rx, y: yShaftBot)))
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &frontOps,
                cx: rx,
                cy: ry + th,
                rx: rx,
                ry: ry,
                startPsi: .pi * 0.5,
                deltaPsi: .pi * 0.5,
                startAction: .continueFromCurrent
            )
            frontOps.append(.lineTo(ResolvedPoint(x: 0.0, y: ry)))
            frontOps.append(.close)

            // 3. Visible outline stroke (`none`)
            var strokeOps: [ResolvedPathOp] = []
            strokeOps.append(contentsOf: backOps)
            strokeOps.append(contentsOf: frontOps)

            return [
                ResolvedSubpath(operations: backOps, fillMode: .darken, stroke: false),
                ResolvedSubpath(operations: frontOps, fillMode: .norm, stroke: false),
                ResolvedSubpath(operations: strokeOps, fillMode: .none, stroke: true)
            ]

        case .notchedRightArrow:
            let maxAdj2 = (ss > 0.0) ? (100_000.0 * w / ss) : 100_000.0
            let a1 = adj("adj1", default: 50_000, min: 0, max: 100_000)
            let a2 = adj("adj2", default: 50_000, min: 0, max: maxAdj2)
            let dy = h * a1 / 200_000.0
            let dx = min(w, ss * a2 / 100_000.0)
            let x2 = w - dx
            let x1 = min(x2, dx * a1 / 100_000.0)
            let y1 = vc - dy
            let y2 = vc + dy
            return [Self.polygonSubpath([
                ResolvedPoint(x: 0.0, y: y1),
                ResolvedPoint(x: x2, y: y1),
                ResolvedPoint(x: x2, y: 0.0),
                ResolvedPoint(x: w, y: vc),
                ResolvedPoint(x: x2, y: h),
                ResolvedPoint(x: x2, y: y2),
                ResolvedPoint(x: 0.0, y: y2),
                ResolvedPoint(x: x1, y: vc)
            ])]

        case .stripedRightArrow:
            let s3 = w * 5.0 / 32.0
            let maxHead = max(0.0, w - s3)
            let a1 = adj("adj1", default: 50_000, min: 0, max: 100_000)
            let a2 = adj("adj2", default: 50_000, min: 0, max: 100_000)
            let dy = h * a1 / 200_000.0
            let y1 = vc - dy
            let y2 = vc + dy
            let xHead = w - min(maxHead, ss * a2 / 100_000.0)

            let s1End = w / 32.0
            let s2Start = w * 2.0 / 32.0
            let s2End = w * 4.0 / 32.0

            var ops: [ResolvedPathOp] = []
            // Stripe 1
            Self.appendClosedPolygon(to: &ops, points: [
                ResolvedPoint(x: 0.0, y: y1),
                ResolvedPoint(x: s1End, y: y1),
                ResolvedPoint(x: s1End, y: y2),
                ResolvedPoint(x: 0.0, y: y2)
            ])
            // Stripe 2
            Self.appendClosedPolygon(to: &ops, points: [
                ResolvedPoint(x: s2Start, y: y1),
                ResolvedPoint(x: s2End, y: y1),
                ResolvedPoint(x: s2End, y: y2),
                ResolvedPoint(x: s2Start, y: y2)
            ])
            // Main arrow body
            Self.appendClosedPolygon(to: &ops, points: [
                ResolvedPoint(x: s3, y: y1),
                ResolvedPoint(x: xHead, y: y1),
                ResolvedPoint(x: xHead, y: 0.0),
                ResolvedPoint(x: w, y: vc),
                ResolvedPoint(x: xHead, y: h),
                ResolvedPoint(x: xHead, y: y2),
                ResolvedPoint(x: s3, y: y2)
            ])
            return [ResolvedSubpath(operations: ops)]

        // MARK: Snip / Round Rectangles, Decorative & Math Shapes

        case .snip2SameRect:
            let a1 = adj("adj1", default: 16_667, min: 0, max: 50_000)
            let a2 = adj("adj2", default: 0, min: 0, max: 50_000)
            let d1 = ss * a1 / 100_000.0
            let d2 = ss * a2 / 100_000.0
            return [Self.polygonSubpath([
                ResolvedPoint(x: d1, y: 0.0),
                ResolvedPoint(x: w - d1, y: 0.0),
                ResolvedPoint(x: w, y: d1),
                ResolvedPoint(x: w, y: h - d2),
                ResolvedPoint(x: w - d2, y: h),
                ResolvedPoint(x: d2, y: h),
                ResolvedPoint(x: 0.0, y: h - d2),
                ResolvedPoint(x: 0.0, y: d1)
            ])]

        case .snip2DiagRect:
            let a1 = adj("adj1", default: 0, min: 0, max: 50_000)
            let a2 = adj("adj2", default: 16_667, min: 0, max: 50_000)
            let d1 = ss * a1 / 100_000.0
            let d2 = ss * a2 / 100_000.0
            return [Self.polygonSubpath([
                ResolvedPoint(x: d1, y: 0.0),
                ResolvedPoint(x: w - d2, y: 0.0),
                ResolvedPoint(x: w, y: d2),
                ResolvedPoint(x: w, y: h - d1),
                ResolvedPoint(x: w - d1, y: h),
                ResolvedPoint(x: d2, y: h),
                ResolvedPoint(x: 0.0, y: h - d2),
                ResolvedPoint(x: 0.0, y: d1)
            ])]

        case .snipRoundRect:
            let a1 = adj("adj1", default: 16_667, min: 0, max: 50_000)
            let a2 = adj("adj2", default: 16_667, min: 0, max: 50_000)
            let r1 = ss * a1 / 100_000.0
            let d2 = ss * a2 / 100_000.0
            var ops: [ResolvedPathOp] = [
                .moveTo(ResolvedPoint(x: r1, y: 0.0)),
                .lineTo(ResolvedPoint(x: w - d2, y: 0.0)),
                .lineTo(ResolvedPoint(x: w, y: d2)),
                .lineTo(ResolvedPoint(x: w, y: h)),
                .lineTo(ResolvedPoint(x: 0.0, y: h)),
                .lineTo(ResolvedPoint(x: 0.0, y: r1))
            ]
            if r1 > 0.0 {
                DrawingMLArcBuilder.appendCenteredParametricArc(
                    to: &ops, cx: r1, cy: r1, rx: r1, ry: r1, startPsi: .pi, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
                )
            }
            ops.append(.close)
            return [ResolvedSubpath(operations: ops)]

        case .round1Rect:
            let a = adj(default: 16_667, min: 0, max: 50_000)
            let r = ss * a / 100_000.0
            return [Self.roundedCornersRectSubpath(w: w, h: h, rTL: 0, rTR: r, rBR: 0, rBL: 0)]

        case .round2SameRect:
            let a1 = adj("adj1", default: 16_667, min: 0, max: 50_000)
            let a2 = adj("adj2", default: 0, min: 0, max: 50_000)
            let r1 = ss * a1 / 100_000.0
            let r2 = ss * a2 / 100_000.0
            return [Self.roundedCornersRectSubpath(w: w, h: h, rTL: r1, rTR: r1, rBR: r2, rBL: r2)]

        case .round2DiagRect:
            let a1 = adj("adj1", default: 16_667, min: 0, max: 50_000)
            let a2 = adj("adj2", default: 0, min: 0, max: 50_000)
            let r1 = ss * a1 / 100_000.0
            let r2 = ss * a2 / 100_000.0
            return [Self.roundedCornersRectSubpath(w: w, h: h, rTL: r1, rTR: r2, rBR: r1, rBL: r2)]

        case .foldedCorner:
            let a = adj(default: 16_667, min: 0, max: 50_000)
            let dy = ss * a / 100_000.0
            let x2 = w - dy
            let y2 = h - dy
            let x1 = x2 + dy / 5.0

            let body = Self.polygonSubpath([
                ResolvedPoint(x: 0.0, y: 0.0),
                ResolvedPoint(x: w, y: 0.0),
                ResolvedPoint(x: w, y: y2),
                ResolvedPoint(x: x2, y: h),
                ResolvedPoint(x: 0.0, y: h)
            ], fillMode: .norm, stroke: false)

            let flap = Self.polygonSubpath([
                ResolvedPoint(x: x2, y: h),
                ResolvedPoint(x: x1, y: y2),
                ResolvedPoint(x: w, y: y2)
            ], fillMode: .darkenLess, stroke: false)

            let outline = ResolvedSubpath(
                operations: [
                    .moveTo(ResolvedPoint(x: x2, y: h)),
                    .lineTo(ResolvedPoint(x: x1, y: y2)),
                    .lineTo(ResolvedPoint(x: w, y: y2)),
                    .lineTo(ResolvedPoint(x: x2, y: h)),
                    .lineTo(ResolvedPoint(x: 0.0, y: h)),
                    .lineTo(ResolvedPoint(x: 0.0, y: 0.0)),
                    .lineTo(ResolvedPoint(x: w, y: 0.0)),
                    .lineTo(ResolvedPoint(x: w, y: y2))
                ],
                fillMode: .none,
                stroke: true
            )
            return [body, flap, outline]

        case .frame:
            let a = adj("adj1", default: 12_500, min: 0, max: 50_000)
            let t = ss * a / 100_000.0
            var ops: [ResolvedPathOp] = []
            // Outer clockwise
            Self.appendClosedPolygon(to: &ops, points: [
                ResolvedPoint(x: 0.0, y: 0.0),
                ResolvedPoint(x: w, y: 0.0),
                ResolvedPoint(x: w, y: h),
                ResolvedPoint(x: 0.0, y: h)
            ])
            // Inner hole counter-clockwise
            if w - 2.0 * t > 0.0 && h - 2.0 * t > 0.0 {
                Self.appendClosedPolygon(to: &ops, points: [
                    ResolvedPoint(x: t, y: t),
                    ResolvedPoint(x: t, y: h - t),
                    ResolvedPoint(x: w - t, y: h - t),
                    ResolvedPoint(x: w - t, y: t)
                ])
            }
            return [ResolvedSubpath(operations: ops)]

        case .halfFrame:
            let maxA2 = (ss > 0.0) ? (100_000.0 * w / ss) : 100_000.0
            let a2 = adj("adj2", default: 33_333, min: 0, max: maxA2)
            let x1 = min(w, ss * a2 / 100_000.0)
            let maxY1 = (w > 0.0) ? (h * (1.0 - x1 / w)) : 0.0
            let maxA1 = (ss > 0.0) ? (100_000.0 * maxY1 / ss) : 0.0
            let a1 = adj("adj1", default: 33_333, min: 0, max: max(0.0, maxA1))
            let y1 = min(maxY1, ss * a1 / 100_000.0)

            let x2 = (h > 0.0) ? (w - (y1 * w / h)) : w
            let y2 = (w > 0.0) ? (h - (x1 * h / w)) : h

            return [Self.polygonSubpath([
                ResolvedPoint(x: 0.0, y: 0.0),
                ResolvedPoint(x: w, y: 0.0),
                ResolvedPoint(x: x2, y: y1),
                ResolvedPoint(x: x1, y: y1),
                ResolvedPoint(x: x1, y: y2),
                ResolvedPoint(x: 0.0, y: h)
            ])]

        case .plaque:
            let a = adj(default: 16_667, min: 0, max: 50_000)
            let r = ss * a / 100_000.0
            var ops: [ResolvedPathOp] = [
                .moveTo(ResolvedPoint(x: 0.0, y: r))
            ]
            if r > 0.0 {
                DrawingMLArcBuilder.appendCenteredParametricArc(
                    to: &ops, cx: 0.0, cy: 0.0, rx: r, ry: r, startPsi: .pi * 0.5, deltaPsi: -.pi * 0.5, startAction: .continueFromCurrent
                )
            }
            ops.append(.lineTo(ResolvedPoint(x: w - r, y: 0.0)))
            if r > 0.0 {
                DrawingMLArcBuilder.appendCenteredParametricArc(
                    to: &ops, cx: w, cy: 0.0, rx: r, ry: r, startPsi: .pi, deltaPsi: -.pi * 0.5, startAction: .continueFromCurrent
                )
            }
            ops.append(.lineTo(ResolvedPoint(x: w, y: h - r)))
            if r > 0.0 {
                DrawingMLArcBuilder.appendCenteredParametricArc(
                    to: &ops, cx: w, cy: h, rx: r, ry: r, startPsi: -.pi * 0.5, deltaPsi: -.pi * 0.5, startAction: .continueFromCurrent
                )
            }
            ops.append(.lineTo(ResolvedPoint(x: r, y: h)))
            if r > 0.0 {
                DrawingMLArcBuilder.appendCenteredParametricArc(
                    to: &ops, cx: 0.0, cy: h, rx: r, ry: r, startPsi: 0.0, deltaPsi: -.pi * 0.5, startAction: .continueFromCurrent
                )
            }
            ops.append(.close)
            return [ResolvedSubpath(operations: ops)]

        case .teardrop:
            let a = adj(default: 100_000, min: 0, max: 200_000)
            let invSqrt2 = 1.0 / 2.0.squareRoot()
            let factor = invSqrt2 + (1.0 - invSqrt2) * (a / 100_000.0)
            let tx = hc + hc * factor
            let ty = vc - vc * factor

            var ops: [ResolvedPathOp] = [
                .moveTo(ResolvedPoint(x: hc, y: 0.0)),
                .quadTo(
                    control: ResolvedPoint(x: (hc + tx) * 0.5, y: 0.0),
                    end: ResolvedPoint(x: tx, y: ty)
                ),
                .quadTo(
                    control: ResolvedPoint(x: w, y: (ty + vc) * 0.5),
                    end: ResolvedPoint(x: w, y: vc)
                )
            ]
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops,
                cx: hc,
                cy: vc,
                rx: hc,
                ry: vc,
                startPsi: 0.0,
                deltaPsi: 1.5 * .pi,
                startAction: .continueFromCurrent
            )
            ops.append(.close)
            return [ResolvedSubpath(operations: ops)]

        case .moon:
            // Intersecting-chord crescent moon in (2w, h) normalized space
            let a = adj(default: 50_000, min: 0, max: 87_500)
            var ops: [ResolvedPathOp] = []
            // Outer curve: (w, 0) -> (0, vc) -> (w, h)
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops,
                cx: w,
                cy: vc,
                rx: w,
                ry: vc,
                startPsi: -.pi * 0.5,
                deltaPsi: -.pi,
                startAction: .moveTo
            )
            if a <= 1e-6 {
                // Full half-disk when inner indent is zero
                DrawingMLArcBuilder.appendCenteredParametricArc(
                    to: &ops,
                    cx: w,
                    cy: vc,
                    rx: w,
                    ry: vc,
                    startPsi: .pi * 0.5,
                    deltaPsi: .pi,
                    startAction: .continueFromCurrent
                )
            } else {
                let sNorm = 0.5 * (1.0 - a / 100_000.0)
                let rNorm = (sNorm * sNorm + 0.25) / (2.0 * sNorm)
                let innerRx = 2.0 * w * rNorm
                let innerRy = h * rNorm
                let xInner = w * (a / 100_000.0)
                let innerCx = xInner + innerRx

                let cosAlpha = (w - innerCx) / max(1e-9, innerRx)
                let sinAlpha = vc / max(1e-9, innerRy)
                let psiBottom = atan2(sinAlpha, cosAlpha)
                let deltaPsi = (2.0 * .pi - psiBottom) - psiBottom

                DrawingMLArcBuilder.appendCenteredParametricArc(
                    to: &ops,
                    cx: innerCx,
                    cy: vc,
                    rx: innerRx,
                    ry: innerRy,
                    startPsi: psiBottom,
                    deltaPsi: deltaPsi,
                    startAction: .continueFromCurrent
                )
            }
            ops.append(.close)
            return [ResolvedSubpath(operations: ops)]

        case .sun:
            let a = adj(default: 25_000, min: 12_500, max: 43_750)
            let diskRatio = max(0.05, 1.0 - 2.0 * (a / 100_000.0))
            let rayBaseRatio = min(0.95, diskRatio + 0.4 * (a / 100_000.0))
            let rayHalfWidth = 0.34 * (1.0 - rayBaseRatio)

            var ops: [ResolvedPathOp] = []
            // Center sun disk
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops,
                cx: hc,
                cy: vc,
                rx: hc * diskRatio,
                ry: vc * diskRatio,
                startPsi: 0.0,
                deltaPsi: 2.0 * .pi,
                startAction: .moveTo
            )
            ops.append(.close)

            // 8 surrounding triangular rays
            for k in 0..<8 {
                let angle = Double(k) * (.pi * 0.25)
                let dirX = cos(angle)
                let dirY = sin(angle)
                let perpX = -dirY
                let perpY = dirX

                let tip = ResolvedPoint(x: hc + hc * dirX, y: vc + vc * dirY)
                let b1 = ResolvedPoint(
                    x: hc + hc * (rayBaseRatio * dirX + rayHalfWidth * perpX),
                    y: vc + vc * (rayBaseRatio * dirY + rayHalfWidth * perpY)
                )
                let b2 = ResolvedPoint(
                    x: hc + hc * (rayBaseRatio * dirX - rayHalfWidth * perpX),
                    y: vc + vc * (rayBaseRatio * dirY - rayHalfWidth * perpY)
                )
                Self.appendClosedPolygon(to: &ops, points: [tip, b1, b2])
            }
            return [ResolvedSubpath(operations: ops)]

        case .noSmoking:
            let a = adj(default: 18_750, min: 0, max: 33_333)
            let ringNorm = 2.0 * (a / 100_000.0)
            let rIn = max(0.0, 1.0 - ringNorm)
            let halfBar = ringNorm * 0.5

            var ops: [ResolvedPathOp] = []
            // Outer boundary clockwise
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops,
                cx: hc,
                cy: vc,
                rx: hc,
                ry: vc,
                startPsi: 0.0,
                deltaPsi: 2.0 * .pi,
                startAction: .moveTo
            )
            ops.append(.close)

            if rIn > 1e-6 && halfBar < rIn {
                let alpha = asin(halfBar / rIn)
                let sweep = -(.pi - 2.0 * alpha)

                // Upper-right D-hole (counter-clockwise)
                let startUR = .pi * 0.25 - alpha
                DrawingMLArcBuilder.appendCenteredParametricArc(
                    to: &ops,
                    cx: hc,
                    cy: vc,
                    rx: hc * rIn,
                    ry: vc * rIn,
                    startPsi: startUR,
                    deltaPsi: sweep,
                    startAction: .moveTo
                )
                ops.append(.close)

                // Lower-left D-hole (counter-clockwise)
                let startLL = 1.25 * .pi - alpha
                DrawingMLArcBuilder.appendCenteredParametricArc(
                    to: &ops,
                    cx: hc,
                    cy: vc,
                    rx: hc * rIn,
                    ry: vc * rIn,
                    startPsi: startLL,
                    deltaPsi: sweep,
                    startAction: .moveTo
                )
                ops.append(.close)
            }
            return [ResolvedSubpath(operations: ops)]

        case .ribbon2:
            // Upward ribbon: raised center banner [xL, xR] x [0, h - drop], dropped tails [drop, h]
            let a1 = adj("adj1", default: 16_667, min: 0, max: 45_000)
            let a2 = adj("adj2", default: 50_000, min: 25_000, max: 75_000)
            let drop = h * a1 / 100_000.0
            let bannerW = w * a2 / 100_000.0
            let xL = (w - bannerW) * 0.5
            let xR = w - xL
            let yBannerBot = h - drop
            let foldW = min(drop, bannerW * 0.2)
            let notch = min(xL * 0.55, (h - drop) * 0.45)
            let yTailMid = (drop + h) * 0.5

            var mainOps: [ResolvedPathOp] = []
            // Center banner
            Self.appendClosedPolygon(to: &mainOps, points: [
                ResolvedPoint(x: xL, y: 0.0),
                ResolvedPoint(x: xR, y: 0.0),
                ResolvedPoint(x: xR, y: yBannerBot),
                ResolvedPoint(x: xL, y: yBannerBot)
            ])
            // Left tail
            Self.appendClosedPolygon(to: &mainOps, points: [
                ResolvedPoint(x: 0.0, y: drop),
                ResolvedPoint(x: xL, y: drop),
                ResolvedPoint(x: xL, y: yBannerBot),
                ResolvedPoint(x: xL + foldW, y: h),
                ResolvedPoint(x: 0.0, y: h),
                ResolvedPoint(x: notch, y: yTailMid)
            ])
            // Right tail
            Self.appendClosedPolygon(to: &mainOps, points: [
                ResolvedPoint(x: w, y: drop),
                ResolvedPoint(x: w - notch, y: yTailMid),
                ResolvedPoint(x: w, y: h),
                ResolvedPoint(x: xR - foldW, y: h),
                ResolvedPoint(x: xR, y: yBannerBot),
                ResolvedPoint(x: xR, y: drop)
            ])

            var foldOps: [ResolvedPathOp] = []
            if foldW > 0.0 && drop > 0.0 {
                Self.appendClosedPolygon(to: &foldOps, points: [
                    ResolvedPoint(x: xL, y: yBannerBot),
                    ResolvedPoint(x: xL + foldW, y: yBannerBot),
                    ResolvedPoint(x: xL + foldW, y: h)
                ])
                Self.appendClosedPolygon(to: &foldOps, points: [
                    ResolvedPoint(x: xR, y: yBannerBot),
                    ResolvedPoint(x: xR - foldW, y: h),
                    ResolvedPoint(x: xR - foldW, y: yBannerBot)
                ])
            }

            var strokeOps = mainOps
            strokeOps.append(contentsOf: foldOps)
            return [
                ResolvedSubpath(operations: mainOps, fillMode: .norm, stroke: false),
                ResolvedSubpath(operations: foldOps, fillMode: .darken, stroke: false),
                ResolvedSubpath(operations: strokeOps, fillMode: .none, stroke: true)
            ]

        case .wave:
            let a1 = adj("adj1", default: 12_500, min: 0, max: 20_000)
            let a2 = adj("adj2", default: 0, min: -20_000, max: 20_000)
            let amp = h * a1 / 100_000.0
            let skew = w * a2 / 100_000.0
            let k = 2.0 * 3.0.squareRoot() * amp // Exact cubic wave crest factor

            let leftShiftTop = max(0.0, skew)
            let leftShiftBot = max(0.0, -skew)
            let rightEndTop = w - max(0.0, -skew)
            let rightEndBot = w - max(0.0, skew)
            let spanTop = rightEndTop - leftShiftTop
            let spanBot = rightEndBot - leftShiftBot

            let yTop = amp
            let yBot = h - amp

            let ops: [ResolvedPathOp] = [
                .moveTo(ResolvedPoint(x: leftShiftTop, y: yTop)),
                .cubicTo(
                    control1: ResolvedPoint(x: leftShiftTop + spanTop / 3.0, y: yTop - k),
                    control2: ResolvedPoint(x: leftShiftTop + 2.0 * spanTop / 3.0, y: yTop + k),
                    end: ResolvedPoint(x: rightEndTop, y: yTop)
                ),
                .lineTo(ResolvedPoint(x: rightEndBot, y: yBot)),
                .cubicTo(
                    control1: ResolvedPoint(x: leftShiftBot + 2.0 * spanBot / 3.0, y: yBot + k),
                    control2: ResolvedPoint(x: leftShiftBot + spanBot / 3.0, y: yBot - k),
                    end: ResolvedPoint(x: leftShiftBot, y: yBot)
                ),
                .close
            ]
            return [ResolvedSubpath(operations: ops)]

        case .doubleWave:
            let a1 = adj("adj1", default: 6_250, min: 0, max: 10_000)
            let a2 = adj("adj2", default: 0, min: -20_000, max: 20_000)
            let amp = h * a1 / 100_000.0
            let skew = w * a2 / 100_000.0
            let k = 2.0 * 3.0.squareRoot() * amp

            let leftTop = max(0.0, skew)
            let leftBot = max(0.0, -skew)
            let rightTop = w - max(0.0, -skew)
            let rightBot = w - max(0.0, skew)
            let halfTop = (rightTop - leftTop) * 0.5
            let halfBot = (rightBot - leftBot) * 0.5
            let midTop = leftTop + halfTop
            let midBot = leftBot + halfBot

            let yTop = amp
            let yBot = h - amp

            let ops: [ResolvedPathOp] = [
                .moveTo(ResolvedPoint(x: leftTop, y: yTop)),
                .cubicTo(
                    control1: ResolvedPoint(x: leftTop + halfTop / 3.0, y: yTop - k),
                    control2: ResolvedPoint(x: leftTop + 2.0 * halfTop / 3.0, y: yTop + k),
                    end: ResolvedPoint(x: midTop, y: yTop)
                ),
                .cubicTo(
                    control1: ResolvedPoint(x: midTop + halfTop / 3.0, y: yTop - k),
                    control2: ResolvedPoint(x: midTop + 2.0 * halfTop / 3.0, y: yTop + k),
                    end: ResolvedPoint(x: rightTop, y: yTop)
                ),
                .lineTo(ResolvedPoint(x: rightBot, y: yBot)),
                .cubicTo(
                    control1: ResolvedPoint(x: midBot + 2.0 * halfBot / 3.0, y: yBot + k),
                    control2: ResolvedPoint(x: midBot + halfBot / 3.0, y: yBot - k),
                    end: ResolvedPoint(x: midBot, y: yBot)
                ),
                .cubicTo(
                    control1: ResolvedPoint(x: leftBot + 2.0 * halfBot / 3.0, y: yBot + k),
                    control2: ResolvedPoint(x: leftBot + halfBot / 3.0, y: yBot - k),
                    end: ResolvedPoint(x: leftBot, y: yBot)
                ),
                .close
            ]
            return [ResolvedSubpath(operations: ops)]

        case .mathPlus:
            let a = adj("adj1", default: 23_520, min: 2_000, max: 60_000)
            let armHalfW = w * a / 200_000.0
            let armHalfH = h * a / 200_000.0
            let mx = w * 0.147
            let my = h * 0.147
            return [Self.polygonSubpath([
                ResolvedPoint(x: hc - armHalfW, y: my),
                ResolvedPoint(x: hc + armHalfW, y: my),
                ResolvedPoint(x: hc + armHalfW, y: vc - armHalfH),
                ResolvedPoint(x: w - mx, y: vc - armHalfH),
                ResolvedPoint(x: w - mx, y: vc + armHalfH),
                ResolvedPoint(x: hc + armHalfW, y: vc + armHalfH),
                ResolvedPoint(x: hc + armHalfW, y: h - my),
                ResolvedPoint(x: hc - armHalfW, y: h - my),
                ResolvedPoint(x: hc - armHalfW, y: vc + armHalfH),
                ResolvedPoint(x: mx, y: vc + armHalfH),
                ResolvedPoint(x: mx, y: vc - armHalfH),
                ResolvedPoint(x: hc - armHalfW, y: vc - armHalfH)
            ])]

        case .mathMinus:
            let a = adj("adj1", default: 23_520, min: 0, max: 100_000)
            let dy = h * a / 200_000.0
            let x1 = w * 0.147
            let x2 = w - x1
            return [Self.polygonSubpath([
                ResolvedPoint(x: x1, y: vc - dy),
                ResolvedPoint(x: x2, y: vc - dy),
                ResolvedPoint(x: x2, y: vc + dy),
                ResolvedPoint(x: x1, y: vc + dy)
            ])]

        case .mathMultiply:
            // 12-vertex rotated orthogonal cross in normalized [-1, 1]^2 space
            let a = adj("adj1", default: 23_520, min: 2_000, max: 50_000)
            let r = a / 100_000.0
            let armLen = max(r + 0.05, 0.97)
            let invSqrt2 = 1.0 / 2.0.squareRoot()

            let rawCross: [(Double, Double)] = [
                (r, -armLen),
                (r, -r),
                (armLen, -r),
                (armLen, r),
                (r, r),
                (r, armLen),
                (-r, armLen),
                (-r, r),
                (-armLen, r),
                (-armLen, -r),
                (-r, -r),
                (-r, -armLen)
            ]

            let pts = rawCross.map { (ux, uy) -> ResolvedPoint in
                let rx = (ux - uy) * invSqrt2
                let ry = (ux + uy) * invSqrt2
                return ResolvedPoint(x: hc + hc * rx, y: vc + vc * ry)
            }
            return [Self.polygonSubpath(pts)]

        case .mathDivide:
            let a1 = adj("adj1", default: 23_520, min: 2_000, max: 45_000)
            let a2 = adj("adj2", default: 5_880, min: 0, max: 20_000)
            let a3 = adj("adj3", default: 11_760, min: 1_000, max: 20_000)

            let barHalfH = h * a1 / 200_000.0
            let gap = h * a2 / 100_000.0
            let dotRx = w * a3 / 100_000.0
            let dotRy = h * a3 / 100_000.0
            let x1 = w * 0.147
            let x2 = w - x1

            var ops: [ResolvedPathOp] = []
            // Center bar
            Self.appendClosedPolygon(to: &ops, points: [
                ResolvedPoint(x: x1, y: vc - barHalfH),
                ResolvedPoint(x: x2, y: vc - barHalfH),
                ResolvedPoint(x: x2, y: vc + barHalfH),
                ResolvedPoint(x: x1, y: vc + barHalfH)
            ])
            // Upper dot
            let topCy = max(dotRy, vc - barHalfH - gap - dotRy)
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: hc, cy: topCy, rx: dotRx, ry: dotRy, startPsi: 0.0, deltaPsi: 2.0 * .pi, startAction: .moveTo
            )
            ops.append(.close)
            // Lower dot
            let botCy = min(h - dotRy, vc + barHalfH + gap + dotRy)
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: hc, cy: botCy, rx: dotRx, ry: dotRy, startPsi: 0.0, deltaPsi: 2.0 * .pi, startAction: .moveTo
            )
            ops.append(.close)
            return [ResolvedSubpath(operations: ops)]

        case .mathEqual:
            let a1 = adj("adj1", default: 23_520, min: 2_000, max: 35_000)
            let a2 = adj("adj2", default: 11_760, min: 0, max: 30_000)
            let bh = h * a1 / 100_000.0
            let halfGap = h * a2 / 200_000.0
            let x1 = w * 0.147
            let x2 = w - x1

            var ops: [ResolvedPathOp] = []
            Self.appendClosedPolygon(to: &ops, points: [
                ResolvedPoint(x: x1, y: vc - halfGap - bh),
                ResolvedPoint(x: x2, y: vc - halfGap - bh),
                ResolvedPoint(x: x2, y: vc - halfGap),
                ResolvedPoint(x: x1, y: vc - halfGap)
            ])
            Self.appendClosedPolygon(to: &ops, points: [
                ResolvedPoint(x: x1, y: vc + halfGap),
                ResolvedPoint(x: x2, y: vc + halfGap),
                ResolvedPoint(x: x2, y: vc + halfGap + bh),
                ResolvedPoint(x: x1, y: vc + halfGap + bh)
            ])
            return [ResolvedSubpath(operations: ops)]

        case .mathNotEqual:
            // Single 20-vertex unioned non-self-intersecting polygon (`=` unioned with angled slash)
            let a1 = adj("adj1", default: 23_520, min: 4_000, max: 32_000)
            let angleUnits = adj("adj2", default: 6_600_000, min: 3_600_000, max: 7_800_000)
            let a3 = adj("adj3", default: 11_760, min: 2_000, max: 25_000)

            let bh = h * a1 / 100_000.0
            let halfGap = h * a3 / 200_000.0
            let x1 = w * 0.147
            let x2 = w - x1

            let y1t = vc - halfGap - bh
            let y1b = vc - halfGap
            let y2t = vc + halfGap
            let y2b = vc + halfGap + bh

            // Tilt angle measured from vertical (+ right at top, - right at top)
            let alpha = DrawingMLUnits.unitsToRadians(angleUnits - DrawingMLUnits.quarterCircle)
            let cosA = max(0.35, cos(alpha))
            let sinA = sin(alpha)
            let tanA = sinA / cosA

            let rSlash = min(bh * 0.5, (x2 - x1) * 0.22)
            let ux = sinA
            let uy = -cosA
            let vx = cosA
            let vy = sinA

            let neededL = ((vc - y1t) + rSlash * abs(vy) + h * 0.04) / cosA
            let maxL = max(neededL, (h * 0.44 - rSlash * abs(vy)) / cosA)
            let slashL = min((vc - rSlash * abs(vy)) / cosA, maxL)

            let clX = hc - rSlash * vx
            let clY = vc - rSlash * vy
            let crX = hc + rSlash * vx
            let crY = vc + rSlash * vy

            @inline(__always)
            func xLeft(at y: Double) -> Double {
                min(x2, max(x1, clX + tanA * (clY - y)))
            }

            @inline(__always)
            func xRight(at y: Double) -> Double {
                min(x2, max(x1, crX + tanA * (crY - y)))
            }

            let tL = ResolvedPoint(x: hc + slashL * ux - rSlash * vx, y: vc + slashL * uy - rSlash * vy)
            let tR = ResolvedPoint(x: hc + slashL * ux + rSlash * vx, y: vc + slashL * uy + rSlash * vy)
            let bR = ResolvedPoint(x: hc - slashL * ux + rSlash * vx, y: vc - slashL * uy + rSlash * vy)
            let bL = ResolvedPoint(x: hc - slashL * ux - rSlash * vx, y: vc - slashL * uy - rSlash * vy)

            return [Self.polygonSubpath([
                ResolvedPoint(x: x1, y: y1t),
                ResolvedPoint(x: xLeft(at: y1t), y: y1t),
                tL,
                tR,
                ResolvedPoint(x: xRight(at: y1t), y: y1t),
                ResolvedPoint(x: x2, y: y1t),
                ResolvedPoint(x: x2, y: y1b),
                ResolvedPoint(x: xRight(at: y1b), y: y1b),
                ResolvedPoint(x: xRight(at: y2t), y: y2t),
                ResolvedPoint(x: x2, y: y2t),
                ResolvedPoint(x: x2, y: y2b),
                ResolvedPoint(x: xRight(at: y2b), y: y2b),
                bR,
                bL,
                ResolvedPoint(x: xLeft(at: y2b), y: y2b),
                ResolvedPoint(x: x1, y: y2b),
                ResolvedPoint(x: x1, y: y2t),
                ResolvedPoint(x: xLeft(at: y2t), y: y2t),
                ResolvedPoint(x: xLeft(at: y1b), y: y1b),
                ResolvedPoint(x: x1, y: y1b)
            ])]

        // MARK: Circular Sectors & Callouts

        case .pie, .blockArc, .chord, .arc:
            return Self.circularSectorSubpaths(
                kind: self,
                w: w,
                h: h,
                adjustValues: adjustValues
            )

        case .wedgeRectCallout, .wedgeRoundRectCallout:
            let a1 = DrawingMLUnits.sanitize(adjustValues["adj1"] ?? -20_833.0)
            let a2 = DrawingMLUnits.sanitize(adjustValues["adj2"] ?? 62_500.0)
            let cornerRadius: Double
            if self == .wedgeRoundRectCallout {
                let a3 = adj("adj3", default: 16_667, min: 0, max: 50_000)
                cornerRadius = ss * a3 / 100_000.0
            } else {
                cornerRadius = 0.0
            }
            let tip = ResolvedPoint(
                x: hc + w * a1 / 100_000.0,
                y: vc + h * a2 / 100_000.0
            )
            return [Self.wedgeCalloutSubpath(w: w, h: h, radius: cornerRadius, tip: tip)]

        case .cloud:
            return [Self.cloudSubpath(w: w, h: h)]
        }
    }

    /// Resolves the preset geometry directly into a unified platform-neutral `[ResolvedPathOp]` list.
    public func resolvePathOps(
        width: Double,
        height: Double,
        adjustValues: [String: Double] = [:]
    ) -> [ResolvedPathOp] {
        resolveSubpaths(width: width, height: height, adjustValues: adjustValues)
            .flattenedOperations()
    }

    /// Resolves the inscribed text bounding box (`a:rect`) for the preset shape.
    public func resolveTextRect(
        width rawWidth: Double,
        height rawHeight: Double,
        adjustValues: [String: Double] = [:]
    ) -> ResolvedRect {
        let w = max(0.0, DrawingMLUnits.sanitize(rawWidth))
        let h = max(0.0, DrawingMLUnits.sanitize(rawHeight))
        let ss = min(w, h)

        switch self {
        case .diamond, .flowChartDecision:
            return ResolvedRect(x: w * 0.25, y: h * 0.25, width: w * 0.5, height: h * 0.5)
        case .ellipse, .flowChartConnector, .donut, .noSmoking, .pie, .chord:
            let insetX = w * (1.0 - 1.0 / 2.0.squareRoot()) * 0.5
            let insetY = h * (1.0 - 1.0 / 2.0.squareRoot()) * 0.5
            return ResolvedRect(x: insetX, y: insetY, width: w - 2.0 * insetX, height: h - 2.0 * insetY)
        case .cloud:
            return ResolvedRect(x: w * 0.14, y: h * 0.18, width: w * 0.72, height: h * 0.64)
        case .wedgeRoundRectCallout:
            let inset = ss * 0.06
            return ResolvedRect(x: inset, y: inset, width: max(0.0, w - 2.0 * inset), height: max(0.0, h - 2.0 * inset))
        case .flowChartPredefinedProcess:
            return ResolvedRect(x: w / 8.0, y: 0.0, width: w * 0.75, height: h)
        case .flowChartTerminator:
            let dx = w / 6.0 * (1.0 - 1.0 / 2.0.squareRoot())
            return ResolvedRect(x: dx, y: 0.0, width: w - 2.0 * dx, height: h)
        case .flowChartData, .flowChartInputOutput, .flowChartPreparation:
            return ResolvedRect(x: w / 5.0, y: 0.0, width: w * 0.6, height: h)
        case .flowChartManualInput:
            return ResolvedRect(x: 0.0, y: h / 5.0, width: w, height: h * 0.8)
        case .flowChartDocument:
            return ResolvedRect(x: 0.0, y: 0.0, width: w, height: h * 0.8)
        case .flowChartMagneticDisk:
            return ResolvedRect(x: 0.0, y: h / 3.0, width: w, height: h * 0.5)
        case .can:
            let a = min(max(adjustValues["adj"] ?? 25_000.0, 0.0), 100_000.0)
            let capH = min(h * 0.5, ss * a / 100_000.0)
            return ResolvedRect(x: 0.0, y: capH, width: w, height: max(0.0, h - 1.5 * capH))
        case .frame:
            let a = min(max(adjustValues["adj1"] ?? 12_500.0, 0.0), 50_000.0)
            let t = ss * a / 100_000.0
            return ResolvedRect(x: t, y: t, width: max(0.0, w - 2.0 * t), height: max(0.0, h - 2.0 * t))
        default:
            return ResolvedRect(x: 0.0, y: 0.0, width: w, height: h)
        }
    }

    public func svgPathData(
        width: Double,
        height: Double,
        adjustValues: [String: Double] = [:],
        precision: Int = 3
    ) -> String {
        resolvePathOps(width: width, height: height, adjustValues: adjustValues)
            .svgPathData(precision: precision)
    }

    #if canImport(CoreGraphics)
    public func cgPath(
        width: Double,
        height: Double,
        adjustValues: [String: Double] = [:],
        transform: CGAffineTransform? = nil
    ) -> CGPath {
        resolvePathOps(width: width, height: height, adjustValues: adjustValues)
            .cgPath(transform: transform)
    }
    #endif

    // MARK: - Internal Geometry Builders

    private static func appendClosedPolygon(to ops: inout [ResolvedPathOp], points: [ResolvedPoint]) {
        guard let first = points.first else { return }
        ops.append(.moveTo(first))
        for p in points.dropFirst() {
            ops.append(.lineTo(p))
        }
        ops.append(.close)
    }

    private static func polygonSubpath(
        _ points: [ResolvedPoint],
        fillMode: PathFillMode = .norm,
        stroke: Bool = true
    ) -> ResolvedSubpath {
        var ops: [ResolvedPathOp] = []
        ops.reserveCapacity(points.count + 1)
        appendClosedPolygon(to: &ops, points: points)
        return ResolvedSubpath(operations: ops, fillMode: fillMode, stroke: stroke)
    }

    private static func roundedCornersRectSubpath(
        w: Double,
        h: Double,
        rTL: Double,
        rTR: Double,
        rBR: Double,
        rBL: Double,
        fillMode: PathFillMode = .norm,
        stroke: Bool = true
    ) -> ResolvedSubpath {
        var ops: [ResolvedPathOp] = [
            .moveTo(ResolvedPoint(x: rTL, y: 0.0)),
            .lineTo(ResolvedPoint(x: w - rTR, y: 0.0))
        ]
        if rTR > 0.0 {
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: w - rTR, cy: rTR, rx: rTR, ry: rTR, startPsi: -.pi * 0.5, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
            )
        }
        ops.append(.lineTo(ResolvedPoint(x: w, y: h - rBR)))
        if rBR > 0.0 {
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: w - rBR, cy: h - rBR, rx: rBR, ry: rBR, startPsi: 0.0, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
            )
        }
        ops.append(.lineTo(ResolvedPoint(x: rBL, y: h)))
        if rBL > 0.0 {
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: rBL, cy: h - rBL, rx: rBL, ry: rBL, startPsi: .pi * 0.5, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
            )
        }
        ops.append(.lineTo(ResolvedPoint(x: 0.0, y: rTL)))
        if rTL > 0.0 {
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: rTL, cy: rTL, rx: rTL, ry: rTL, startPsi: .pi, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
            )
        }
        ops.append(.close)
        return ResolvedSubpath(operations: ops, fillMode: fillMode, stroke: stroke)
    }

    /// Generates an exact ECMA-376 regular polygon fitted to `[0, w] x [0, h]`.
    private static func regularPolygonSubpath(sides n: Int, w: Double, h: Double) -> ResolvedSubpath {
        guard n >= 3 else { return polygonSubpath([]) }
        var unitVertices: [(Double, Double)] = []
        unitVertices.reserveCapacity(n)

        var minX = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude

        let startAngle = (n % 2 == 1) ? (-.pi * 0.5) : (-.pi * 0.5 + .pi / Double(n))
        for k in 0..<n {
            let theta = startAngle + (2.0 * .pi * Double(k)) / Double(n)
            let ux = cos(theta)
            let uy = sin(theta)
            unitVertices.append((ux, uy))
            minX = min(minX, ux)
            maxX = max(maxX, ux)
            minY = min(minY, uy)
            maxY = max(maxY, uy)
        }

        let spanX = max(1e-9, maxX - minX)
        let spanY = max(1e-9, maxY - minY)
        let points = unitVertices.map { (ux, uy) in
            ResolvedPoint(
                x: ((ux - minX) / spanX) * w,
                y: ((uy - minY) / spanY) * h
            )
        }
        return polygonSubpath(points)
    }

    /// Generates an exact ECMA-376 `starN` polygon where `adj` is in `[0, 50_000]`
    /// (fraction of full `ss`, so `adj / 50_000` is the inner-to-outer radius ratio),
    /// with outer tips normalized to touch `[0, w] x [0, h]` (`hf` / `vf` aspect normalization).
    private static func starSubpath(points n: Int, w: Double, h: Double, adj: Double) -> ResolvedSubpath {
        guard n >= 3 else { return polygonSubpath([]) }
        let innerRatio = min(max(adj / 50_000.0, 0.0), 1.0)

        var outerMinX = Double.greatestFiniteMagnitude
        var outerMaxX = -Double.greatestFiniteMagnitude
        var outerMinY = Double.greatestFiniteMagnitude
        var outerMaxY = -Double.greatestFiniteMagnitude

        for k in 0..<n {
            let theta = -.pi * 0.5 + (2.0 * .pi * Double(k)) / Double(n)
            let ux = cos(theta)
            let uy = sin(theta)
            outerMinX = min(outerMinX, ux)
            outerMaxX = max(outerMaxX, ux)
            outerMinY = min(outerMinY, uy)
            outerMaxY = max(outerMaxY, uy)
        }

        let spanX = max(1e-9, outerMaxX - outerMinX)
        let spanY = max(1e-9, outerMaxY - outerMinY)

        var vertices: [ResolvedPoint] = []
        vertices.reserveCapacity(n * 2)

        for i in 0..<(n * 2) {
            let theta = -.pi * 0.5 + (.pi * Double(i)) / Double(n)
            let radius = (i % 2 == 0) ? 1.0 : innerRatio
            let ux = radius * cos(theta)
            let uy = radius * sin(theta)
            vertices.append(ResolvedPoint(
                x: ((ux - outerMinX) / spanX) * w,
                y: ((uy - outerMinY) / spanY) * h
            ))
        }
        return polygonSubpath(vertices)
    }

    /// Builds the 3-subpath ECMA-376 cylinder (`can` and `flowChartMagneticDisk`):
    /// 1) lower body (`norm`), 2) top cap (`lighten`), 3) outer silhouette + front rim stroke (`none`).
    private static func cylinderSubpaths(w: Double, h: Double, capRy: Double) -> [ResolvedSubpath] {
        let rx = w * 0.5
        let ry = max(0.0, min(h * 0.5, capRy))
        let yTop = ry
        let yBot = h - ry

        // 1. Cylinder body (`norm`, no stroke)
        var bodyOps: [ResolvedPathOp] = []
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &bodyOps, cx: rx, cy: yTop, rx: rx, ry: ry, startPsi: .pi, deltaPsi: -.pi, startAction: .moveTo
        )
        bodyOps.append(.lineTo(ResolvedPoint(x: w, y: yBot)))
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &bodyOps, cx: rx, cy: yBot, rx: rx, ry: ry, startPsi: 0.0, deltaPsi: .pi, startAction: .continueFromCurrent
        )
        bodyOps.append(.close)

        // 2. Top elliptical cap (`lighten`, no stroke)
        var capOps: [ResolvedPathOp] = []
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &capOps, cx: rx, cy: yTop, rx: rx, ry: ry, startPsi: 0.0, deltaPsi: 2.0 * .pi, startAction: .moveTo
        )
        capOps.append(.close)

        // 3. Outline stroke (`none`, stroked)
        var strokeOps: [ResolvedPathOp] = []
        // Front inner rim of top cap
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &strokeOps, cx: rx, cy: yTop, rx: rx, ry: ry, startPsi: 0.0, deltaPsi: .pi, startAction: .moveTo
        )
        // Full outer silhouette
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &strokeOps, cx: rx, cy: yTop, rx: rx, ry: ry, startPsi: .pi, deltaPsi: .pi, startAction: .moveTo
        )
        strokeOps.append(.lineTo(ResolvedPoint(x: w, y: yBot)))
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &strokeOps, cx: rx, cy: yBot, rx: rx, ry: ry, startPsi: 0.0, deltaPsi: .pi, startAction: .continueFromCurrent
        )
        strokeOps.append(.close)

        return [
            ResolvedSubpath(operations: bodyOps, fillMode: .norm, stroke: false),
            ResolvedSubpath(operations: capOps, fillMode: .lighten, stroke: false),
            ResolvedSubpath(operations: strokeOps, fillMode: .none, stroke: true)
        ]
    }

    private static func singleBracketCurve(w: Double, h: Double, ry: Double, isLeft: Bool) -> [ResolvedPathOp] {
        let cx = isLeft ? w : 0.0
        let sign = isLeft ? -1.0 : 1.0
        let edgeX = isLeft ? 0.0 : w
        let bottomStart = isLeft ? Double.pi : 0.0
        var ops: [ResolvedPathOp] = []
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: cx, cy: ry, rx: w, ry: ry,
            startPsi: -.pi * 0.5, deltaPsi: sign * .pi * 0.5, startAction: .moveTo
        )
        ops.append(.lineTo(ResolvedPoint(x: edgeX, y: h - ry)))
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: cx, cy: h - ry, rx: w, ry: ry,
            startPsi: bottomStart, deltaPsi: sign * .pi * 0.5, startAction: .continueFromCurrent
        )
        return ops
    }

    private static func singleBraceCurve(
        xOuter: Double,
        xSpine: Double,
        xTip: Double,
        h: Double,
        qy: Double,
        yTip: Double,
        isLeft: Bool
    ) -> [ResolvedPathOp] {
        let rxOuter = abs(xOuter - xSpine)
        let rxTip = abs(xSpine - xTip)
        let outerSign = isLeft ? -1.0 : 1.0
        let tipSign = isLeft ? 1.0 : -1.0
        let upperTipStart = isLeft ? 0.0 : Double.pi
        let bottomStart = isLeft ? Double.pi : 0.0
        var ops: [ResolvedPathOp] = []

        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: xOuter, cy: qy, rx: rxOuter, ry: qy,
            startPsi: -.pi * 0.5, deltaPsi: outerSign * .pi * 0.5, startAction: .moveTo
        )
        ops.append(.lineTo(ResolvedPoint(x: xSpine, y: yTip - qy)))
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: xTip, cy: yTip - qy, rx: rxTip, ry: qy,
            startPsi: upperTipStart, deltaPsi: tipSign * .pi * 0.5, startAction: .continueFromCurrent
        )
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: xTip, cy: yTip + qy, rx: rxTip, ry: qy,
            startPsi: -.pi * 0.5, deltaPsi: tipSign * .pi * 0.5, startAction: .continueFromCurrent
        )
        ops.append(.lineTo(ResolvedPoint(x: xSpine, y: h - qy)))
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: xOuter, cy: h - qy, rx: rxOuter, ry: qy,
            startPsi: bottomStart, deltaPsi: outerSign * .pi * 0.5, startAction: .continueFromCurrent
        )
        return ops
    }

    private static func circularSectorSubpaths(
        kind: DrawingMLPresetShape,
        w: Double,
        h: Double,
        adjustValues: [String: Double]
    ) -> [ResolvedSubpath] {
        let hc = w * 0.5
        let vc = h * 0.5
        let ss = min(w, h)
        let defaultStart: Double
        let defaultEnd: Double
        switch kind {
        case .pie:
            defaultStart = 0.0
            defaultEnd = 16_200_000.0
        case .blockArc:
            defaultStart = 10_800_000.0
            defaultEnd = 0.0
        case .chord:
            defaultStart = 2_700_000.0
            defaultEnd = 16_200_000.0
        default: // .arc
            defaultStart = 16_200_000.0
            defaultEnd = 0.0
        }

        let startUnits = DrawingMLUnits.sanitize(adjustValues["adj1"] ?? defaultStart)
        let endUnits = DrawingMLUnits.sanitize(adjustValues["adj2"] ?? defaultEnd)
        let startRad = DrawingMLUnits.unitsToRadians(startUnits)
        let endRad = DrawingMLUnits.unitsToRadians(endUnits)
        let rawSweep = (endRad - startRad).truncatingRemainder(dividingBy: 2.0 * .pi)
        let sweep = rawSweep > 0.0 ? rawSweep : (rawSweep + 2.0 * .pi)

        let psi1 = DrawingMLArcBuilder.continuousParametricAngle(geometricRadians: startRad, rx: hc, ry: vc)
        let isFullTurn = sweep >= (2.0 * .pi - 1e-7)
        let deltaPsi: Double
        if isFullTurn {
            deltaPsi = 2.0 * .pi
        } else {
            let psi2 = DrawingMLArcBuilder.continuousParametricAngle(
                geometricRadians: startRad + sweep,
                rx: hc,
                ry: vc
            )
            var d = psi2 - psi1
            while d <= 0.0 { d += 2.0 * .pi }
            deltaPsi = min(d, 2.0 * .pi)
        }

        switch kind {
        case .pie:
            var ops: [ResolvedPathOp] = []
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: hc, cy: vc, rx: hc, ry: vc,
                startPsi: psi1, deltaPsi: deltaPsi, startAction: .moveTo
            )
            if !isFullTurn {
                ops.append(.lineTo(ResolvedPoint(x: hc, y: vc)))
            }
            ops.append(.close)
            return [ResolvedSubpath(operations: ops)]

        case .blockArc:
            let a3 = min(max(DrawingMLUnits.sanitize(adjustValues["adj3"] ?? 25_000.0), 0.0), 50_000.0)
            let dr = ss * a3 / 100_000.0
            let irx = max(0.0, hc - dr)
            let iry = max(0.0, vc - dr)
            var ops: [ResolvedPathOp] = []
            if isFullTurn {
                DrawingMLArcBuilder.appendCenteredParametricArc(
                    to: &ops, cx: hc, cy: vc, rx: hc, ry: vc,
                    startPsi: 0.0, deltaPsi: 2.0 * .pi, startAction: .moveTo
                )
                ops.append(.close)
                if irx > 0.0 && iry > 0.0 {
                    DrawingMLArcBuilder.appendCenteredParametricArc(
                        to: &ops, cx: hc, cy: vc, rx: irx, ry: iry,
                        startPsi: 0.0, deltaPsi: -2.0 * .pi, startAction: .moveTo
                    )
                    ops.append(.close)
                }
            } else {
                DrawingMLArcBuilder.appendCenteredParametricArc(
                    to: &ops, cx: hc, cy: vc, rx: hc, ry: vc,
                    startPsi: psi1, deltaPsi: deltaPsi, startAction: .moveTo
                )
                if irx > 0.0 && iry > 0.0 {
                    DrawingMLArcBuilder.appendCenteredParametricArc(
                        to: &ops, cx: hc, cy: vc, rx: irx, ry: iry,
                        startPsi: psi1 + deltaPsi, deltaPsi: -deltaPsi, startAction: .lineTo
                    )
                } else {
                    ops.append(.lineTo(ResolvedPoint(x: hc, y: vc)))
                }
                ops.append(.close)
            }
            return [ResolvedSubpath(operations: ops)]

        case .chord:
            var ops: [ResolvedPathOp] = []
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: hc, cy: vc, rx: hc, ry: vc,
                startPsi: psi1, deltaPsi: deltaPsi, startAction: .moveTo
            )
            ops.append(.close)
            return [ResolvedSubpath(operations: ops)]

        default: // .arc
            var strokeOps: [ResolvedPathOp] = []
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &strokeOps, cx: hc, cy: vc, rx: hc, ry: vc,
                startPsi: psi1, deltaPsi: deltaPsi, startAction: .moveTo
            )
            var fillOps = strokeOps
            if !isFullTurn {
                fillOps.append(.lineTo(ResolvedPoint(x: hc, y: vc)))
            }
            fillOps.append(.close)
            return [
                ResolvedSubpath(operations: fillOps, fillMode: .norm, stroke: false),
                ResolvedSubpath(operations: strokeOps, fillMode: .none, stroke: true)
            ]
        }
    }

    private static func wedgeCalloutSubpath(
        w: Double,
        h: Double,
        radius: Double,
        tip: ResolvedPoint
    ) -> ResolvedSubpath {
        let rr = min(max(0.0, radius), min(w, h) * 0.5)
        let inside = tip.x >= 0.0 && tip.x <= w && tip.y >= 0.0 && tip.y <= h
        let dx = (tip.x - w * 0.5) / max(w, 1.0)
        let dy = (tip.y - h * 0.5) / max(h, 1.0)
        enum Edge { case top, right, bottom, left }
        let edge: Edge = abs(dy) >= abs(dx) ? (dy > 0.0 ? .bottom : .top) : (dx > 0.0 ? .right : .left)

        func baseSpan(_ length: Double, nearStart: Bool) -> (Double, Double) {
            let lo = max(rr, nearStart ? (length * 2.0 / 12.0) : (length * 7.0 / 12.0))
            let hi = min(length - rr, nearStart ? (length * 5.0 / 12.0) : (length * 10.0 / 12.0))
            return lo <= hi ? (lo, hi) : (length * 0.5, length * 0.5)
        }

        var ops: [ResolvedPathOp] = [.moveTo(ResolvedPoint(x: rr, y: 0.0))]
        if !inside && edge == .top {
            let (a, b) = baseSpan(w, nearStart: tip.x < w * 0.5)
            ops.append(.lineTo(ResolvedPoint(x: a, y: 0.0)))
            ops.append(.lineTo(tip))
            ops.append(.lineTo(ResolvedPoint(x: b, y: 0.0)))
        }
        ops.append(.lineTo(ResolvedPoint(x: w - rr, y: 0.0)))
        if rr > 0.0 {
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: w - rr, cy: rr, rx: rr, ry: rr,
                startPsi: -.pi * 0.5, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
            )
        }
        if !inside && edge == .right {
            let (a, b) = baseSpan(h, nearStart: tip.y < h * 0.5)
            ops.append(.lineTo(ResolvedPoint(x: w, y: a)))
            ops.append(.lineTo(tip))
            ops.append(.lineTo(ResolvedPoint(x: w, y: b)))
        }
        ops.append(.lineTo(ResolvedPoint(x: w, y: h - rr)))
        if rr > 0.0 {
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: w - rr, cy: h - rr, rx: rr, ry: rr,
                startPsi: 0.0, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
            )
        }
        if !inside && edge == .bottom {
            let (a, b) = baseSpan(w, nearStart: tip.x < w * 0.5)
            ops.append(.lineTo(ResolvedPoint(x: b, y: h)))
            ops.append(.lineTo(tip))
            ops.append(.lineTo(ResolvedPoint(x: a, y: h)))
        }
        ops.append(.lineTo(ResolvedPoint(x: rr, y: h)))
        if rr > 0.0 {
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: rr, cy: h - rr, rx: rr, ry: rr,
                startPsi: .pi * 0.5, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
            )
        }
        if !inside && edge == .left {
            let (a, b) = baseSpan(h, nearStart: tip.y < h * 0.5)
            ops.append(.lineTo(ResolvedPoint(x: 0.0, y: b)))
            ops.append(.lineTo(tip))
            ops.append(.lineTo(ResolvedPoint(x: 0.0, y: a)))
        }
        ops.append(.lineTo(ResolvedPoint(x: 0.0, y: rr)))
        if rr > 0.0 {
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: rr, cy: rr, rx: rr, ry: rr,
                startPsi: .pi, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
            )
        }
        ops.append(.close)
        return ResolvedSubpath(operations: ops)
    }

    private static func cloudSubpath(w: Double, h: Double) -> ResolvedSubpath {
        let bumps = 10
        let cx = w * 0.5
        let cy = h * 0.5
        let rx = w * 0.40
        let ry = h * 0.38
        var points: [ResolvedPoint] = []
        points.reserveCapacity(bumps)
        for i in 0..<bumps {
            let angle = (Double(i) / Double(bumps)) * 2.0 * .pi
            points.append(ResolvedPoint(x: cx + cos(angle) * rx, y: cy + sin(angle) * ry))
        }
        var ops: [ResolvedPathOp] = [.moveTo(points[0])]
        for i in 0..<bumps {
            let a = points[i]
            let b = points[(i + 1) % bumps]
            let mid = ((Double(i) + 0.5) / Double(bumps)) * 2.0 * .pi
            let peakX = cx + cos(mid) * (w * 0.5)
            let peakY = cy + sin(mid) * (h * 0.5)
            let ctrl = ResolvedPoint(
                x: 2.0 * peakX - (a.x + b.x) * 0.5,
                y: 2.0 * peakY - (a.y + b.y) * 0.5
            )
            ops.append(.quadTo(control: ctrl, end: b))
        }
        ops.append(.close)
        return ResolvedSubpath(operations: ops)
    }
}

// MARK: - 4. Shared Connector & Arrowhead Geometry (`a:cxnSp` / `line`)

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

        func adj(_ key: String, default fallback: Int = 50_000) -> Double {
            Double(adjustments[key] ?? fallback) / 100_000.0
        }

        func pt(_ fx: Double, _ fy: Double) -> ResolvedPoint {
            ResolvedPoint(
                x: (flipH ? (1.0 - fx) : fx) * w,
                y: (flipV ? (1.0 - fy) : fy) * h
            )
        }

        let isCurved = preset.hasPrefix("curvedConnector")
        var waypoints: [ResolvedPoint]
        switch preset {
        case "bentConnector2", "curvedConnector2":
            waypoints = [pt(0, 0), pt(1, 0), pt(1, 1)]
        case "bentConnector4", "curvedConnector4":
            let x1 = adj("adj1")
            let y2 = adj("adj2")
            waypoints = [pt(0, 0), pt(x1, 0), pt(x1, y2), pt(1, y2), pt(1, 1)]
        case "bentConnector5", "curvedConnector5":
            let x1 = adj("adj1")
            let y2 = adj("adj2")
            let x3 = adj("adj3")
            waypoints = [pt(0, 0), pt(x1, 0), pt(x1, y2), pt(x3, y2), pt(x3, 1), pt(1, 1)]
        default:
            if preset.hasPrefix("bentConnector") || isCurved {
                let x1 = adj("adj1")
                waypoints = [pt(0, 0), pt(x1, 0), pt(x1, 1), pt(1, 1)]
            } else {
                waypoints = [pt(0, 0), pt(1, 1)]
            }
        }

        let headTip = waypoints[0]
        let tailTip = waypoints[waypoints.count - 1]
        let headDir = firstDirection(in: waypoints, fromHead: true)
        let tailDir = firstDirection(in: waypoints, fromHead: false)

        if let headDir {
            waypoints[0] = offset(headTip, along: headDir, by: -arrowInset(headArrow, lineWidth: strokeWidth))
        }
        if let tailDir {
            waypoints[waypoints.count - 1] = offset(
                tailTip,
                along: tailDir,
                by: -arrowInset(tailArrow, lineWidth: strokeWidth)
            )
        }

        var lineOps: [ResolvedPathOp] = [.moveTo(waypoints[0])]
        if isCurved && waypoints.count >= 3 {
            if waypoints.count == 3 {
                lineOps.append(.quadTo(control: waypoints[1], end: waypoints[2]))
            } else {
                for idx in 1..<(waypoints.count - 2) {
                    let ctrl = waypoints[idx]
                    let next = waypoints[idx + 1]
                    let mid = ResolvedPoint(x: (ctrl.x + next.x) * 0.5, y: (ctrl.y + next.y) * 0.5)
                    lineOps.append(.quadTo(control: ctrl, end: mid))
                }
                lineOps.append(.quadTo(
                    control: waypoints[waypoints.count - 2],
                    end: waypoints[waypoints.count - 1]
                ))
            }
        } else {
            for p in waypoints.dropFirst() {
                lineOps.append(.lineTo(p))
            }
        }

        let resolvedHead = headDir.flatMap { buildArrowHead(headArrow, tip: headTip, dir: $0, lineWidth: strokeWidth) }
        let resolvedTail = tailDir.flatMap { buildArrowHead(tailArrow, tip: tailTip, dir: $0, lineWidth: strokeWidth) }
        return ResolvedConnectorPath(
            lineOperations: lineOps,
            headArrow: resolvedHead,
            tailArrow: resolvedTail
        )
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
        case .triangle:
            return arrowSize(lineWidth) * 0.9
        case .stealth:
            return arrowSize(lineWidth) * 0.55
        case .none, .diamond, .oval, .arrow:
            return 0.0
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
            ResolvedPoint(
                x: tip.x + d.x * along + perp.x * across,
                y: tip.y + d.y * along + perp.y * across
            )
        }

        switch head {
        case .none:
            return nil
        case .triangle:
            return ResolvedArrowHead(
                operations: [
                    .moveTo(tip),
                    .lineTo(at(-size, size * 0.5)),
                    .lineTo(at(-size, -size * 0.5)),
                    .close
                ],
                isFilled: true
            )
        case .stealth:
            return ResolvedArrowHead(
                operations: [
                    .moveTo(tip),
                    .lineTo(at(-size, size * 0.5)),
                    .lineTo(at(-size * 0.6, 0.0)),
                    .lineTo(at(-size, -size * 0.5)),
                    .close
                ],
                isFilled: true
            )
        case .diamond:
            return ResolvedArrowHead(
                operations: [
                    .moveTo(at(size * 0.5, 0.0)),
                    .lineTo(at(0.0, size * 0.5)),
                    .lineTo(at(-size * 0.5, 0.0)),
                    .lineTo(at(0.0, -size * 0.5)),
                    .close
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
                operations: [
                    .moveTo(at(-size, size * 0.5)),
                    .lineTo(tip),
                    .lineTo(at(-size, -size * 0.5))
                ],
                isFilled: false
            )
        }
    }
}
