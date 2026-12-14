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

public struct CanvasRGBA: Sendable, Equatable, Hashable {
    public var r: UInt8
    public var g: UInt8
    public var b: UInt8
    public var a: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    package init(_ rgb: RGBColor, opacity: Double = 1.0) {
        self.r = UInt8((min(1.0, max(0.0, rgb.r)) * 255.0).rounded())
        self.g = UInt8((min(1.0, max(0.0, rgb.g)) * 255.0).rounded())
        self.b = UInt8((min(1.0, max(0.0, rgb.b)) * 255.0).rounded())
        let effOpacity = (opacity.isFinite ? min(1.0, max(0.0, opacity)) : 1.0) * min(1.0, max(0.0, rgb.alpha))
        self.a = UInt8((effOpacity * 255.0).rounded())
    }

    public static let clear = CanvasRGBA(r: 0, g: 0, b: 0, a: 0)
    public static let black = CanvasRGBA(r: 0, g: 0, b: 0, a: 255)
    public static let white = CanvasRGBA(r: 255, g: 255, b: 255, a: 255)

    public func withMultipliedOpacity(_ factor: Double) -> CanvasRGBA {
        guard factor.isFinite else { return self }
        let clamped = min(1.0, max(0.0, factor))
        return CanvasRGBA(r: r, g: g, b: b, a: UInt8(min(255.0, max(0.0, (Double(a) * clamped).rounded()))))
    }
}

public struct CanvasPoint: Sendable, Equatable, Hashable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = CanvasPoint(x: 0, y: 0)
}

public struct CanvasRect: Sendable, Equatable, Hashable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { min(x, x + width) }
    public var minY: Double { min(y, y + height) }
    public var maxX: Double { max(x, x + width) }
    public var maxY: Double { max(y, y + height) }
    public var midX: Double { x + width * 0.5 }
    public var midY: Double { y + height * 0.5 }
}

public struct CanvasAffineTransform: Sendable, Equatable {
    public var a: Double
    public var b: Double
    public var c: Double
    public var d: Double
    public var tx: Double
    public var ty: Double

    public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.tx = tx
        self.ty = ty
    }

    public static let identity = CanvasAffineTransform(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)

    public static func translation(x: Double, y: Double) -> CanvasAffineTransform {
        CanvasAffineTransform(a: 1, b: 0, c: 0, d: 1, tx: x, ty: y)
    }

    public static func scaling(x: Double, y: Double) -> CanvasAffineTransform {
        CanvasAffineTransform(a: x, b: 0, c: 0, d: y, tx: 0, ty: 0)
    }

    public static func rotation(radians: Double) -> CanvasAffineTransform {
        let (cs, sn) = (cos(radians), sin(radians))
        return CanvasAffineTransform(a: cs, b: sn, c: -sn, d: cs, tx: 0, ty: 0)
    }

    public static func rotation(degrees: Double) -> CanvasAffineTransform {
        rotation(radians: degrees * .pi / 180.0)
    }

    @inline(__always)
    public func applying(to point: CanvasPoint) -> CanvasPoint {
        CanvasPoint(x: a * point.x + c * point.y + tx, y: b * point.x + d * point.y + ty)
    }

    public func concatenating(_ local: CanvasAffineTransform) -> CanvasAffineTransform {
        CanvasAffineTransform(
            a: a * local.a + c * local.b, b: b * local.a + d * local.b,
            c: a * local.c + c * local.d, d: b * local.c + d * local.d,
            tx: a * local.tx + c * local.ty + tx, ty: b * local.tx + d * local.ty + ty
        )
    }

    public func inverted() -> CanvasAffineTransform? {
        let det = a * d - b * c
        guard det.isFinite, abs(det) > 1e-12 else { return nil }
        let invDet = 1.0 / det
        let (ia, ib, ic, id) = (d * invDet, -b * invDet, -c * invDet, a * invDet)
        return CanvasAffineTransform(a: ia, b: ib, c: ic, d: id, tx: -(ia * tx + ic * ty), ty: -(ib * tx + id * ty))
    }

    public var averageScale: Double { (hypot(a, b) + hypot(c, d)) * 0.5 }
}

public enum CanvasFillRule: Sendable, Equatable {
    case nonZero, evenOdd
}

public enum CanvasLineCap: Sendable, Equatable {
    case butt, round, square
}

public enum CanvasLineJoin: Sendable, Equatable {
    case miter(limit: Double), round, bevel
}

public struct CanvasStrokeStyle: Sendable, Equatable {
    public var width: Double
    public var cap: CanvasLineCap
    public var join: CanvasLineJoin
    public var dash: [Double]
    public var dashPhase: Double

    public init(
        width: Double = 1.0,
        cap: CanvasLineCap = .butt,
        join: CanvasLineJoin = .miter(limit: 4.0),
        dash: [Double] = [],
        dashPhase: Double = 0.0
    ) {
        self.width = width
        self.cap = cap
        self.join = join
        self.dash = dash
        self.dashPhase = dashPhase
    }
}

public struct CanvasGradientStop: Sendable, Equatable {
    public var position: Double
    public var color: CanvasRGBA

    public init(position: Double, color: CanvasRGBA) {
        self.position = position.isFinite ? min(1.0, max(0.0, position)) : 0.0
        self.color = color
    }
}

public enum CanvasPathSegment: Sendable, Equatable {
    case moveTo(x: Double, y: Double)
    case lineTo(x: Double, y: Double)
    case quadTo(cx: Double, cy: Double, x: Double, y: Double)
    case cubicTo(c1x: Double, c1y: Double, c2x: Double, c2y: Double, x: Double, y: Double)
    case close
}

public struct CanvasPath: Sendable, Equatable {
    public var segments: [CanvasPathSegment]

    public init(segments: [CanvasPathSegment] = []) { self.segments = segments }

    public var isEmpty: Bool { segments.isEmpty }

    public mutating func move(to point: CanvasPoint) { segments.append(.moveTo(x: point.x, y: point.y)) }
    public mutating func addLine(to point: CanvasPoint) { segments.append(.lineTo(x: point.x, y: point.y)) }

    public mutating func addQuadCurve(to end: CanvasPoint, control: CanvasPoint) {
        segments.append(.quadTo(cx: control.x, cy: control.y, x: end.x, y: end.y))
    }

    public mutating func addCubicCurve(to end: CanvasPoint, control1: CanvasPoint, control2: CanvasPoint) {
        segments.append(.cubicTo(c1x: control1.x, c1y: control1.y, c2x: control2.x, c2y: control2.y, x: end.x, y: end.y))
    }

    public mutating func closeSubpath() { segments.append(.close) }

    public mutating func addRect(_ rect: CanvasRect) {
        let (x0, y0, x1, y1) = (rect.minX, rect.minY, rect.maxX, rect.maxY)
        move(to: CanvasPoint(x: x0, y: y0))
        addLine(to: CanvasPoint(x: x1, y: y0))
        addLine(to: CanvasPoint(x: x1, y: y1))
        addLine(to: CanvasPoint(x: x0, y: y1))
        closeSubpath()
    }

    public mutating func addRoundedRect(_ rect: CanvasRect, radiusX: Double, radiusY: Double) {
        let (x0, y0, x1, y1) = (rect.minX, rect.minY, rect.maxX, rect.maxY)
        let rx = min((x1 - x0) * 0.5, max(0.0, radiusX))
        let ry = min((y1 - y0) * 0.5, max(0.0, radiusY))
        if rx <= 1e-6 || ry <= 1e-6 {
            addRect(rect)
            return
        }
        let (kx, ky) = (rx * 0.5522847498307936, ry * 0.5522847498307936)
        move(to: CanvasPoint(x: x0 + rx, y: y0))
        addLine(to: CanvasPoint(x: x1 - rx, y: y0))
        addCubicCurve(
            to: CanvasPoint(x: x1, y: y0 + ry),
            control1: CanvasPoint(x: x1 - rx + kx, y: y0),
            control2: CanvasPoint(x: x1, y: y0 + ry - ky)
        )
        addLine(to: CanvasPoint(x: x1, y: y1 - ry))
        addCubicCurve(
            to: CanvasPoint(x: x1 - rx, y: y1),
            control1: CanvasPoint(x: x1, y: y1 - ry + ky),
            control2: CanvasPoint(x: x1 - rx + kx, y: y1)
        )
        addLine(to: CanvasPoint(x: x0 + rx, y: y1))
        addCubicCurve(
            to: CanvasPoint(x: x0, y: y1 - ry),
            control1: CanvasPoint(x: x0 + rx - kx, y: y1),
            control2: CanvasPoint(x: x0, y: y1 - ry + ky)
        )
        addLine(to: CanvasPoint(x: x0, y: y0 + ry))
        addCubicCurve(
            to: CanvasPoint(x: x0 + rx, y: y0),
            control1: CanvasPoint(x: x0, y: y0 + ry - ky),
            control2: CanvasPoint(x: x0 + rx - kx, y: y0)
        )
        closeSubpath()
    }

    public mutating func addEllipse(in rect: CanvasRect) {
        let (cx, cy) = (rect.midX, rect.midY)
        let (rx, ry) = (abs(rect.width) * 0.5, abs(rect.height) * 0.5)
        guard rx > 1e-6, ry > 1e-6 else { return }
        let (kx, ky) = (rx * 0.5522847498307936, ry * 0.5522847498307936)
        move(to: CanvasPoint(x: cx, y: cy - ry))
        addCubicCurve(
            to: CanvasPoint(x: cx + rx, y: cy),
            control1: CanvasPoint(x: cx + kx, y: cy - ry),
            control2: CanvasPoint(x: cx + rx, y: cy - ky)
        )
        addCubicCurve(
            to: CanvasPoint(x: cx, y: cy + ry),
            control1: CanvasPoint(x: cx + rx, y: cy + ky),
            control2: CanvasPoint(x: cx + kx, y: cy + ry)
        )
        addCubicCurve(
            to: CanvasPoint(x: cx - rx, y: cy),
            control1: CanvasPoint(x: cx - kx, y: cy + ry),
            control2: CanvasPoint(x: cx - rx, y: cy + ky)
        )
        addCubicCurve(
            to: CanvasPoint(x: cx, y: cy - ry),
            control1: CanvasPoint(x: cx - rx, y: cy - ky),
            control2: CanvasPoint(x: cx - kx, y: cy - ry)
        )
        closeSubpath()
    }
}

struct PixelScissor: Sendable {
    var minX: Int
    var minY: Int
    var maxX: Int
    var maxY: Int

    var isEmpty: Bool { minX >= maxX || minY >= maxY }

    func intersected(with other: PixelScissor) -> PixelScissor {
        PixelScissor(
            minX: max(minX, other.minX),
            minY: max(minY, other.minY),
            maxX: min(maxX, other.maxX),
            maxY: min(maxY, other.maxY)
        )
    }
}
