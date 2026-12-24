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

// MARK: - Fundamental Constants and Angle Conversion

package enum DrawingMLUnits {
    package static let anglePerDegree: Double = 60_000.0
    package static let fullCircle: Double = 21_600_000.0
    package static let halfCircle: Double = 10_800_000.0
    package static let quarterCircle: Double = 5_400_000.0
    package static let eighthCircle: Double = 2_700_000.0
    /// 1 typographical point = 12,700 DrawingML EMUs.
    package static let emuPerPoint: Double = 12_700.0

    @inlinable
    package static func unitsToRadians(_ units: Double) -> Double {
        (units / halfCircle) * .pi
    }

    @inlinable
    package static func radiansToUnits(_ radians: Double) -> Double {
        (radians / .pi) * halfCircle
    }

    @inlinable
    package static func sanitize(_ value: Double) -> Double {
        value.isFinite ? value : 0.0
    }
}

// MARK: - Resolved Vector Path Types

package struct ResolvedPoint: Sendable, Hashable, Codable {
    package var x: Double
    package var y: Double

    package static let zero = ResolvedPoint(x: 0.0, y: 0.0)

    @inlinable
    package init(x: Double, y: Double) {
        self.x = DrawingMLUnits.sanitize(x)
        self.y = DrawingMLUnits.sanitize(y)
    }

    @inlinable
    package func scaled(x scaleX: Double, y scaleY: Double) -> ResolvedPoint {
        ResolvedPoint(x: x * scaleX, y: y * scaleY)
    }
}

package struct ResolvedRect: Sendable, Hashable, Codable {
    package var x: Double
    package var y: Double
    package var width: Double
    package var height: Double

    @inlinable
    package init(x: Double, y: Double, width: Double, height: Double) {
        self.x = DrawingMLUnits.sanitize(x)
        self.y = DrawingMLUnits.sanitize(y)
        self.width = max(0.0, DrawingMLUnits.sanitize(width))
        self.height = max(0.0, DrawingMLUnits.sanitize(height))
    }

    @inlinable
    package init(left: Double, top: Double, right: Double, bottom: Double) {
        let l = DrawingMLUnits.sanitize(left)
        let t = DrawingMLUnits.sanitize(top)
        let r = DrawingMLUnits.sanitize(right)
        let b = DrawingMLUnits.sanitize(bottom)
        self.init(x: min(l, r), y: min(t, b), width: abs(r - l), height: abs(b - t))
    }
}

/// How a path uses the fill of its shape.
public enum PathFillMode: String, Sendable, Hashable, Codable, CaseIterable {
    /// The fill as it is.
    case norm
    case none
    case lighten
    case lightenLess
    case darken
    case darkenLess
}

package enum ResolvedPathOp: Sendable, Hashable, Codable {
    case moveTo(ResolvedPoint)
    case lineTo(ResolvedPoint)
    case quadTo(control: ResolvedPoint, end: ResolvedPoint)
    case cubicTo(control1: ResolvedPoint, control2: ResolvedPoint, end: ResolvedPoint)
    case close
}

package struct ResolvedSubpath: Sendable, Hashable, Codable {
    package var operations: [ResolvedPathOp]
    package var fillMode: PathFillMode
    package var stroke: Bool
    package var allowsExtrusion: Bool

    package init(
        operations: [ResolvedPathOp],
        fillMode: PathFillMode = .norm,
        stroke: Bool = true,
        allowsExtrusion: Bool = true
    ) {
        self.operations = operations
        self.fillMode = fillMode
        self.stroke = stroke
        self.allowsExtrusion = allowsExtrusion
    }

    package func svgPathData(precision: Int = 3) -> String {
        operations.svgPathData(precision: precision)
    }

    #if canImport(CoreGraphics)
    package func cgPath(transform: CGAffineTransform? = nil) -> CGPath {
        operations.cgPath(transform: transform)
    }
    #endif
}

extension Array where Element == ResolvedPathOp {
    package func svgPathData(precision: Int = 3) -> String {
        guard !isEmpty else { return "" }
        func fmt(_ v: Double) -> String {
            SVGNumberFormatter.format(v, precision: precision)
        }
        var segments: [String] = []
        segments.reserveCapacity(count)

        for op in self {
            switch op {
            case .moveTo(let p):
                segments.append("M \(fmt(p.x)) \(fmt(p.y))")
            case .lineTo(let p):
                segments.append("L \(fmt(p.x)) \(fmt(p.y))")
            case .quadTo(let c, let p):
                segments.append("Q \(fmt(c.x)) \(fmt(c.y)) \(fmt(p.x)) \(fmt(p.y))")
            case .cubicTo(let c1, let c2, let p):
                segments.append(
                    "C \(fmt(c1.x)) \(fmt(c1.y)) \(fmt(c2.x)) \(fmt(c2.y)) \(fmt(p.x)) \(fmt(p.y))"
                )
            case .close:
                segments.append("Z")
            }
        }
        return segments.joined(separator: " ")
    }

    #if canImport(CoreGraphics)
    package func cgPath(transform: CGAffineTransform? = nil) -> CGPath {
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
                if hasCurrent { path.closeSubpath() }
            }
        }
        return path
    }
    #endif
}

extension Array where Element == ResolvedSubpath {
    package func flattenedOperations(includeStrokeOnly: Bool = true, includeFillOnly: Bool = true) -> [ResolvedPathOp] {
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

    package func svgPathData(precision: Int = 3, includeStrokeOnly: Bool = true, includeFillOnly: Bool = true) -> String {
        flattenedOperations(includeStrokeOnly: includeStrokeOnly, includeFillOnly: includeFillOnly)
            .svgPathData(precision: precision)
    }

    #if canImport(CoreGraphics)
    package func cgPath(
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
        for _ in 0..<clampedPrecision { scale *= 10.0 }
        let scaled = (value * scale).rounded()
        if scaled == 0.0 { return "0" }
        if abs(scaled) >= 1e18 { return String(value) }

        let isNegative = scaled < 0.0
        let absScaled = UInt64(abs(scaled))
        let scaleUInt = UInt64(scale)
        let intPart = absScaled / scaleUInt
        let fracPart = absScaled % scaleUInt
        let sign = isNegative ? "-" : ""
        if fracPart == 0 { return "\(sign)\(intPart)" }

        var fracString = String(fracPart)
        if fracString.count < clampedPrecision {
            fracString = String(repeating: "0", count: clampedPrecision - fracString.count) + fracString
        }
        while fracString.last == "0" { fracString.removeLast() }
        return "\(sign)\(intPart).\(fracString)"
    }
}

// MARK: - DrawingML Geometry Guide Evaluator (ECMA-376 Part 1 §20.1.9.11)

/// A named value for a custom shape, calculated from its size.
public struct GeometryGuide: Sendable, Hashable, Codable {
    public var name: String
    /// An operator and up to three arguments, separated by spaces, as in ECMA-376: `val 50000`, or `*/ w 1 2` for half
    /// the width. Arguments are numbers, guides defined before, or names such as `w` (width), `h` (height), `r`, `b`,
    /// `hc` and `vc`.
    public var formula: String

    public init(name: String, formula: String) {
        self.name = name
        self.formula = formula
    }
}

/// A number, or the name of a `GeometryGuide`. Can be written as an integer or string literal.
public enum GeometryCoordinate: Sendable, Hashable, Codable, ExpressibleByIntegerLiteral, ExpressibleByStringLiteral {
    case constant(Int64)
    case guide(String)

    public init(integerLiteral value: Int64) {
        self = .constant(value)
    }

    public init(stringLiteral value: String) {
        self = Self.parse(value)
    }

    /// A number becomes `constant`, rounded to an integer. Everything else becomes the name of a guide.
    public static func parse(_ raw: String) -> GeometryCoordinate {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let intValue = Int64(trimmed) { return .constant(intValue) }
        if let doubleValue = Double(trimmed), doubleValue.isFinite {
            // `Double(Int64.max)` is already one too large for an Int64.
            return .constant(Int64(max(-9e18, min(9e18, doubleValue.rounded()))))
        }
        return .guide(trimmed)
    }

    public var xmlAttributeValue: String {
        switch self {
        case .constant(let value): return String(value)
        case .guide(let name): return name
        }
    }
}

/// A point of a custom shape, in the units of its path.
public struct GeometryPoint: Sendable, Hashable, Codable {
    public var x: GeometryCoordinate
    public var y: GeometryCoordinate

    public init(x: GeometryCoordinate, y: GeometryCoordinate) {
        self.x = x
        self.y = y
    }
}

package struct GeometryEvaluationContext: Sendable, Hashable {
    package let width: Double
    package let height: Double
    package let variables: [String: Double]

    package init(width: Double, height: Double, variables: [String: Double]) {
        self.width = width
        self.height = height
        self.variables = variables
    }

    package func value(for name: String) -> Double {
        if let resolved = variables[name] { return DrawingMLUnits.sanitize(resolved) }
        if let numeric = Double(name), numeric.isFinite { return numeric }
        return 0.0
    }

    package func resolve(_ coordinate: GeometryCoordinate) -> Double {
        switch coordinate {
        case .constant(let literal): return Double(literal)
        case .guide(let name): return value(for: name)
        }
    }

    package func resolvePoint(_ point: GeometryPoint) -> ResolvedPoint {
        ResolvedPoint(x: resolve(point.x), y: resolve(point.y))
    }
}

package struct DrawingMLGeometryEngine: Sendable {
    package init() {}

    package static func builtInVariables(width rawWidth: Double, height rawHeight: Double) -> [String: Double] {
        let w = max(0.0, DrawingMLUnits.sanitize(rawWidth))
        let h = max(0.0, DrawingMLUnits.sanitize(rawHeight))
        let (ss, ls) = (min(w, h), max(w, h))
        let cd2 = DrawingMLUnits.halfCircle
        let cd4 = DrawingMLUnits.quarterCircle
        let cd8 = DrawingMLUnits.eighthCircle

        var env: [String: Double] = [:]
        env.reserveCapacity(48)
        env["w"] = w; env["h"] = h
        env["l"] = 0.0; env["t"] = 0.0; env["r"] = w; env["b"] = h
        env["hc"] = w / 2.0; env["vc"] = h / 2.0
        env["ss"] = ss; env["ls"] = ls
        for div in [2, 4, 6, 8, 16, 32] { env["ssd\(div)"] = ss / Double(div) }
        for div in [2, 3, 4, 5, 6, 8, 10, 12, 16, 32] {
            env["wd\(div)"] = w / Double(div)
            env["hd\(div)"] = h / Double(div)
        }
        env["cd1"] = DrawingMLUnits.fullCircle
        env["cd2"] = cd2; env["cd4"] = cd4; env["cd8"] = cd8
        env["3cd4"] = 3.0 * cd4
        env["3cd8"] = 3.0 * cd8; env["5cd8"] = 5.0 * cd8; env["7cd8"] = 7.0 * cd8
        return env
    }

    package static func evaluate(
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

    package static func evaluateFormula(_ formula: String, environment: [String: Double]) -> Double {
        let tokens = formula.split(whereSeparator: \.isWhitespace)
        guard let opToken = tokens.first else { return 0.0 }
        let args = (1...3).map { idx in
            idx < tokens.count ? resolveToken(tokens[idx], environment: environment) : 0.0
        }
        let res = evaluateOperator(String(opToken), x: args[0], y: args[1], z: args[2], rawToken: opToken, env: environment)
        return DrawingMLUnits.sanitize(res)
    }

    private static func evaluateOperator(
        _ op: String,
        x: Double,
        y: Double,
        z: Double,
        rawToken: Substring,
        env: [String: Double]
    ) -> Double {
        switch op {
        case "*/": return (z == 0.0) ? 0.0 : (x * y) / z
        case "+-": return (x + y) - z
        case "+/": return (z == 0.0) ? 0.0 : (x + y) / z
        case "?:": return (x > 0.0) ? y : z
        case "abs": return abs(x)
        case "max": return max(x, y)
        case "min": return min(x, y)
        case "mod": return hypot(hypot(x, y), z)
        case "pin": return min(max(y, x), z)
        case "sqrt": return (x > 0.0) ? x.squareRoot() : 0.0
        case "val": return x
        default: return evaluateTrigOperator(op, x: x, y: y, z: z, rawToken: rawToken, env: env)
        }
    }

    private static func evaluateTrigOperator(
        _ op: String,
        x: Double,
        y: Double,
        z: Double,
        rawToken: Substring,
        env: [String: Double]
    ) -> Double {
        switch op {
        case "at2":
            return (x == 0.0 && y == 0.0) ? 0.0 : DrawingMLUnits.radiansToUnits(atan2(y, x))
        case "cat2":
            return (y == 0.0 && z == 0.0) ? 0.0 : x * cos(atan2(z, y))
        case "sat2":
            return (y == 0.0 && z == 0.0) ? 0.0 : x * sin(atan2(z, y))
        case "cos":
            return x * cos(DrawingMLUnits.unitsToRadians(y))
        case "sin":
            return x * sin(DrawingMLUnits.unitsToRadians(y))
        case "tan":
            let rad = DrawingMLUnits.unitsToRadians(y)
            let c = cos(rad)
            return (abs(c) < 1e-15) ? 0.0 : (x * (sin(rad) / c))
        default:
            return resolveToken(rawToken, environment: env)
        }
    }

    @inline(__always)
    private static func resolveToken(_ token: Substring, environment: [String: Double]) -> Double {
        if let first = token.utf8.first,
           (first >= 0x30 && first <= 0x39) || first == 0x2D || first == 0x2B || first == 0x2E,
           let literal = Double(token), literal.isFinite {
            return literal
        }
        if let value = environment[String(token)] {
            return DrawingMLUnits.sanitize(value)
        }
        return 0.0
    }
}

// MARK: - Elliptical Arc Builder (ECMA-376 §20.1.9.3 `arcTo` and Centered Ellipses)

enum DrawingMLArcBuilder {
    enum ArcStartAction {
        case moveTo
        case lineTo
        case continueFromCurrent
    }

    static func continuousParametricAngle(geometricRadians theta: Double, rx: Double, ry: Double) -> Double {
        guard rx > 0.0, ry > 0.0 else { return theta }
        let (s, c) = (sin(theta), cos(theta))
        let diff = atan2(rx * s, ry * c) - atan2(s, c)
        return theta + atan2(sin(diff), cos(diff))
    }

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
        guard rx > 0.0 || ry > 0.0, abs(sweepUnits) > 0.0 else { return }

        let theta1 = DrawingMLUnits.unitsToRadians(DrawingMLUnits.sanitize(stAngUnits))
        let theta2 = theta1 + DrawingMLUnits.unitsToRadians(sweepUnits)
        let psi1 = continuousParametricAngle(geometricRadians: theta1, rx: rx, ry: ry)
        let psi2 = continuousParametricAngle(geometricRadians: theta2, rx: rx, ry: ry)
        guard abs(psi2 - psi1) > 1e-12 else { return }

        let cx = localCurrentPoint.x - rx * cos(psi1)
        let cy = localCurrentPoint.y - ry * sin(psi1)
        appendParametricCubicSegments(
            to: &operations, cx: cx, cy: cy, rx: rx, ry: ry,
            startPsi: psi1, endPsi: psi2, scaleX: scaleX, scaleY: scaleY
        )
        localCurrentPoint = ResolvedPoint(x: cx + rx * cos(psi2), y: cy + ry * sin(psi2))
    }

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
        let startPoint = ResolvedPoint(x: cx + safeRx * cos(startPsi), y: cy + safeRy * sin(startPsi))

        switch startAction {
        case .moveTo: operations.append(.moveTo(startPoint))
        case .lineTo: operations.append(.lineTo(startPoint))
        case .continueFromCurrent: break
        }
        guard safeRx > 0.0 || safeRy > 0.0, abs(deltaPsi) > 1e-12 else { return }
        appendParametricCubicSegments(
            to: &operations, cx: cx, cy: cy, rx: safeRx, ry: safeRy,
            startPsi: startPsi, endPsi: startPsi + deltaPsi, scaleX: 1.0, scaleY: 1.0
        )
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

        for idx in 0..<segmentCount {
            let a0 = startPsi + Double(idx) * step
            let a1 = (idx == segmentCount - 1) ? endPsi : (startPsi + Double(idx + 1) * step)
            let (cos0, sin0, cos1, sin1) = (cos(a0), sin(a0), cos(a1), sin(a1))
            let (p0x, p0y) = (cx + rx * cos0, cy + ry * sin0)
            let (p1x, p1y) = (cx + rx * cos1, cy + ry * sin1)
            let c1 = ResolvedPoint(x: (p0x - k * rx * sin0) * scaleX, y: (p0y + k * ry * cos0) * scaleY)
            let c2 = ResolvedPoint(x: (p1x + k * rx * sin1) * scaleX, y: (p1y - k * ry * cos1) * scaleY)
            operations.append(.cubicTo(control1: c1, control2: c2, end: ResolvedPoint(x: p1x * scaleX, y: p1y * scaleY)))
        }
    }
}
