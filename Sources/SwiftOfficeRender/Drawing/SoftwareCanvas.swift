import Foundation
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
        return CanvasRGBA(r: r, g: g, b: b, a: UInt8(min(255.0, max(0.0, (Double(a) * min(1.0, max(0.0, factor))).rounded()))))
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

    public static func rotation(degrees: Double) -> CanvasAffineTransform { rotation(radians: degrees * .pi / 180.0) }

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
        width: Double = 1.0, cap: CanvasLineCap = .butt,
        join: CanvasLineJoin = .miter(limit: 4.0), dash: [Double] = [], dashPhase: Double = 0.0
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
        addCubicCurve(to: CanvasPoint(x: cx + rx, y: cy), control1: CanvasPoint(x: cx + kx, y: cy - ry), control2: CanvasPoint(x: cx + rx, y: cy - ky))
        addCubicCurve(to: CanvasPoint(x: cx, y: cy + ry), control1: CanvasPoint(x: cx + rx, y: cy + ky), control2: CanvasPoint(x: cx + kx, y: cy + ry))
        addCubicCurve(to: CanvasPoint(x: cx - rx, y: cy), control1: CanvasPoint(x: cx - kx, y: cy + ry), control2: CanvasPoint(x: cx - rx, y: cy + ky))
        addCubicCurve(to: CanvasPoint(x: cx, y: cy - ry), control1: CanvasPoint(x: cx - rx, y: cy - ky), control2: CanvasPoint(x: cx - kx, y: cy - ry))
        closeSubpath()
    }
}

private struct PixelScissor: Sendable {
    var minX: Int
    var minY: Int
    var maxX: Int
    var maxY: Int

    var isEmpty: Bool { minX >= maxX || minY >= maxY }

    func intersected(with other: PixelScissor) -> PixelScissor {
        PixelScissor(minX: max(minX, other.minX), minY: max(minY, other.minY), maxX: min(maxX, other.maxX), maxY: min(maxY, other.maxY))
    }
}

public struct SoftwareCanvas: Sendable {
    public static let maxDimension = 16_384
    public static let maxPixelCount = 32_000_000

    public let width: Int
    public let height: Int

    private var buffer: [UInt8]
    private var state: RenderState
    private var stateStack: [RenderState] = []

    private struct RenderState: Sendable {
        var transform: CanvasAffineTransform
        var globalOpacity: Double
        var scissor: PixelScissor
        var clipMask: [UInt8]?
    }

    public init(width: Int, height: Int, background: CanvasRGBA = .clear) throws(OfficeExportError) {
        guard width >= 1, height >= 1, width <= Self.maxDimension, height <= Self.maxDimension else {
            throw .invalidImageSize
        }
        let (pixelCount, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, pixelCount <= Self.maxPixelCount else { throw .invalidImageSize }
        self.width = width
        self.height = height
        self.state = RenderState(
            transform: .identity, globalOpacity: 1.0,
            scissor: PixelScissor(minX: 0, minY: 0, maxX: width, maxY: height), clipMask: nil
        )
        if background.a == 0 {
            self.buffer = [UInt8](repeating: 0, count: pixelCount * 4)
        } else {
            let pr = Self.mul255(background.r, background.a)
            let pg = Self.mul255(background.g, background.a)
            let pb = Self.mul255(background.b, background.a)
            var bytes = [UInt8](repeating: 0, count: pixelCount * 4)
            for idx in 0..<pixelCount {
                let off = idx * 4
                (bytes[off], bytes[off + 1], bytes[off + 2], bytes[off + 3]) = (pr, pg, pb, background.a)
            }
            self.buffer = bytes
        }
    }

    public var transform: CanvasAffineTransform {
        get { state.transform }
        set { state.transform = newValue }
    }

    public var globalOpacity: Double {
        get { state.globalOpacity }
        set { state.globalOpacity = newValue.isFinite ? min(1.0, max(0.0, newValue)) : 1.0 }
    }

    @discardableResult
    public static func registerFontData(_ data: Data, familyAlias: String? = nil) -> Bool {
        SFNTFontRegistry.shared.registerFontData(data, familyAlias: familyAlias)
    }

    public mutating func saveState() {
        if stateStack.count < 128 { stateStack.append(state) }
    }

    public mutating func restoreState() {
        if let prev = stateStack.popLast() { state = prev }
    }

    public mutating func concat(_ local: CanvasAffineTransform) { state.transform = state.transform.concatenating(local) }
    public mutating func translateBy(x: Double, y: Double) { concat(.translation(x: x, y: y)) }
    public mutating func scaleBy(x: Double, y: Double) { concat(.scaling(x: x, y: y)) }
    public mutating func rotate(byRadians radians: Double) { concat(.rotation(radians: radians)) }
    public mutating func rotate(byDegrees degrees: Double) { concat(.rotation(degrees: degrees)) }

    public mutating func clear(_ color: CanvasRGBA = .clear) {
        let count = width * height
        let (pr, pg, pb) = (Self.mul255(color.r, color.a), Self.mul255(color.g, color.a), Self.mul255(color.b, color.a))
        for idx in 0..<count {
            let off = idx * 4
            (buffer[off], buffer[off + 1], buffer[off + 2], buffer[off + 3]) = (pr, pg, pb, color.a)
        }
    }

    public mutating func clip(to rect: CanvasRect) {
        if abs(state.transform.b) <= 1e-9 && abs(state.transform.c) <= 1e-9 {
            let p0 = state.transform.applying(to: CanvasPoint(x: rect.minX, y: rect.minY))
            let p1 = state.transform.applying(to: CanvasPoint(x: rect.maxX, y: rect.maxY))
            let (x0, y0, x1, y1) = (min(p0.x, p1.x), min(p0.y, p1.y), max(p0.x, p1.x), max(p0.y, p1.y))
            if abs(x0 - x0.rounded()) < 1e-6 && abs(y0 - y0.rounded()) < 1e-6
                && abs(x1 - x1.rounded()) < 1e-6 && abs(y1 - y1.rounded()) < 1e-6 {
                let box = PixelScissor(
                    minX: max(0, min(width, Int(x0.rounded()))), minY: max(0, min(height, Int(y0.rounded()))),
                    maxX: max(0, min(width, Int(x1.rounded()))), maxY: max(0, min(height, Int(y1.rounded())))
                )
                state.scissor = state.scissor.intersected(with: box)
                return
            }
        }
        var path = CanvasPath()
        path.addRect(rect)
        clip(to: path, rule: .nonZero)
    }

    public mutating func clip(to path: CanvasPath, rule: CanvasFillRule = .nonZero) {
        guard !state.scissor.isEmpty else { return }
        let contours = PathFlattener.flatten(path: path, transform: state.transform, forceClose: true)
        var newMask = [UInt8](repeating: 0, count: width * height)
        var (minHitX, minHitY, maxHitX, maxHitY) = (width, height, 0, 0)
        let existing = state.clipMask

        AETRasterizer.rasterize(contours: contours, rule: rule, scissor: state.scissor) { py, spanMinX, coverages in
            let rowBase = py * width
            var rowTouched = false
            for idx in 0..<coverages.count where coverages[idx] > 0 {
                let px = spanMinX + idx
                let combined: UInt8
                if let prev = existing {
                    let prevVal = prev[rowBase + px]
                    guard prevVal > 0 else { continue }
                    combined = Self.mul255(prevVal, coverages[idx])
                } else {
                    combined = coverages[idx]
                }
                if combined > 0 {
                    newMask[rowBase + px] = combined
                    minHitX = min(minHitX, px)
                    maxHitX = max(maxHitX, px + 1)
                    rowTouched = true
                }
            }
            if rowTouched {
                minHitY = min(minHitY, py)
                maxHitY = max(maxHitY, py + 1)
            }
        }
        if minHitX >= maxHitX || minHitY >= maxHitY {
            state.scissor = PixelScissor(minX: 0, minY: 0, maxX: 0, maxY: 0)
            state.clipMask = nil
        } else {
            state.scissor = state.scissor.intersected(with: PixelScissor(minX: minHitX, minY: minHitY, maxX: maxHitX, maxY: maxHitY))
            state.clipMask = newMask
        }
    }

    public mutating func fillRect(_ rect: CanvasRect, color: CanvasRGBA) {
        var path = CanvasPath()
        path.addRect(rect)
        fillPath(path, color: color, rule: .nonZero)
    }

    public mutating func strokeRect(_ rect: CanvasRect, color: CanvasRGBA, style: CanvasStrokeStyle = CanvasStrokeStyle()) {
        var path = CanvasPath()
        path.addRect(rect)
        strokePath(path, color: color, style: style)
    }

    public mutating func fillPolygon(_ points: [CanvasPoint], color: CanvasRGBA, rule: CanvasFillRule = .nonZero) {
        guard points.count >= 3 else { return }
        var path = CanvasPath()
        path.move(to: points[0])
        for pt in points.dropFirst() { path.addLine(to: pt) }
        path.closeSubpath()
        fillPath(path, color: color, rule: rule)
    }

    public mutating func fillPath(_ path: CanvasPath, color: CanvasRGBA, rule: CanvasFillRule = .nonZero) {
        let effColor = color.withMultipliedOpacity(state.globalOpacity)
        guard effColor.a > 0, !state.scissor.isEmpty, !path.isEmpty else { return }
        fillDeviceContours(PathFlattener.flatten(path: path, transform: state.transform, forceClose: true), color: effColor, rule: rule)
    }

    public mutating func strokePolyline(
        _ points: [CanvasPoint], closed: Bool = false, color: CanvasRGBA, style: CanvasStrokeStyle = CanvasStrokeStyle()
    ) {
        guard points.count >= 2 else { return }
        var path = CanvasPath()
        path.move(to: points[0])
        for pt in points.dropFirst() { path.addLine(to: pt) }
        if closed { path.closeSubpath() }
        strokePath(path, color: color, style: style)
    }

    public mutating func strokePath(_ path: CanvasPath, color: CanvasRGBA, style: CanvasStrokeStyle = CanvasStrokeStyle()) {
        let effColor = color.withMultipliedOpacity(state.globalOpacity)
        guard effColor.a > 0, style.width > 1e-6, !state.scissor.isEmpty, !path.isEmpty else { return }
        let tolUser = 0.15 / max(0.25, state.transform.averageScale)
        let polylines = PathFlattener.flattenPolylines(path: path, tolerance: tolUser)
        let dashed = DashWalker.apply(polylines: polylines, dash: style.dash, phase: style.dashPhase)
        let outlineUser = StrokeExpander.expand(polylines: dashed, style: style)
        guard !outlineUser.isEmpty else { return }
        let deviceContours = outlineUser.map { ring in ring.map { state.transform.applying(to: $0) } }
        fillDeviceContours(deviceContours, color: effColor, rule: .nonZero)
    }

    public mutating func fillLinearGradient(rect: CanvasRect, stops: [CanvasGradientStop], angleDegrees: Double) {
        let rad = angleDegrees * .pi / 180.0
        let (dx, dy) = (cos(rad), sin(rad))
        let halfDiag = 0.5 * (abs(rect.width * dx) + abs(rect.height * dy))
        let start = CanvasPoint(x: rect.midX - dx * halfDiag, y: rect.midY - dy * halfDiag)
        let end = CanvasPoint(x: rect.midX + dx * halfDiag, y: rect.midY + dy * halfDiag)
        var path = CanvasPath()
        path.addRect(rect)
        fillLinearGradient(path: path, stops: stops, start: start, end: end, rule: .nonZero)
    }

    public mutating func fillLinearGradient(
        path: CanvasPath, stops: [CanvasGradientStop], start: CanvasPoint, end: CanvasPoint, rule: CanvasFillRule = .nonZero
    ) {
        guard !stops.isEmpty, !state.scissor.isEmpty, !path.isEmpty, state.globalOpacity > 0 else { return }
        let lut = buildGradientLUT(stops: stops, globalOpacity: state.globalOpacity)
        let (dx, dy) = (end.x - start.x, end.y - start.y)
        let lenSq = dx * dx + dy * dy
        if lenSq <= 1e-12 {
            fillPath(path, color: lut[255], rule: rule)
            return
        }
        let invLenSq = 1.0 / lenSq
        fillShadedPath(path: path, rule: rule) { ux, uy in
            let tVal = ((ux - start.x) * dx + (uy - start.y) * dy) * invLenSq
            return lut[tVal <= 0.0 ? 0 : (tVal >= 1.0 ? 255 : Int(tVal * 255.0 + 0.5))]
        }
    }

    public mutating func fillRadialGradient(
        rect: CanvasRect, stops: [CanvasGradientStop], centerX: Double = 0.5, centerY: Double = 0.5
    ) {
        let (cx, cy) = (rect.x + rect.width * centerX, rect.y + rect.height * centerY)
        let r0 = max(hypot(cx - rect.minX, cy - rect.minY), hypot(cx - rect.maxX, cy - rect.minY))
        let r1 = max(hypot(cx - rect.minX, cy - rect.maxY), hypot(cx - rect.maxX, cy - rect.maxY))
        var path = CanvasPath()
        path.addRect(rect)
        fillRadialGradient(path: path, stops: stops, center: CanvasPoint(x: cx, y: cy), radius: max(1e-3, max(r0, r1)), rule: .nonZero)
    }

    public mutating func fillRadialGradient(
        path: CanvasPath, stops: [CanvasGradientStop], center: CanvasPoint, radius: Double, rule: CanvasFillRule = .nonZero
    ) {
        guard !stops.isEmpty, !state.scissor.isEmpty, !path.isEmpty, state.globalOpacity > 0 else { return }
        let lut = buildGradientLUT(stops: stops, globalOpacity: state.globalOpacity)
        if radius <= 1e-9 {
            fillPath(path, color: lut[255], rule: rule)
            return
        }
        let invRadius = 1.0 / radius
        fillShadedPath(path: path, rule: rule) { ux, uy in
            let tVal = hypot(ux - center.x, uy - center.y) * invRadius
            return lut[tVal <= 0.0 ? 0 : (tVal >= 1.0 ? 255 : Int(tVal * 255.0 + 0.5))]
        }
    }

    public mutating func drawRGBAImage(
        _ image: JPEGCodec.DecodedRGBAImage, in destRect: CanvasRect,
        cropTop: Double = 0, cropLeft: Double = 0, cropBottom: Double = 0, cropRight: Double = 0, opacity: Double = 1.0
    ) {
        let opacityByte = UInt8((min(1.0, max(0.0, opacity * state.globalOpacity)) * 255.0).rounded())
        guard opacityByte > 0, !state.scissor.isEmpty,
              image.width > 0, image.height > 0, image.rgba.count >= image.width * image.height * 4,
              abs(destRect.width) > 1e-6, abs(destRect.height) > 1e-6 else { return }

        let cL = min(0.999, max(0.0, cropLeft))
        let cR = min(0.999 - cL, max(0.0, cropRight))
        let cT = min(0.999, max(0.0, cropTop))
        let cB = min(0.999 - cT, max(0.0, cropBottom))
        let (srcX0, srcY0) = (cL * Double(image.width), cT * Double(image.height))
        let (srcW, srcH) = (max(1e-3, (1.0 - cL - cR) * Double(image.width)), max(1e-3, (1.0 - cT - cB) * Double(image.height)))

        var rectPath = CanvasPath()
        rectPath.addRect(destRect)
        let (imgW, imgH, srcBytes) = (image.width, image.height, image.rgba)
        fillShadedPath(path: rectPath, rule: .nonZero, extraAlpha: opacityByte) { ux, uy in
            let uVal = min(1.0, max(0.0, (ux - destRect.x) / destRect.width))
            let vVal = min(1.0, max(0.0, (uy - destRect.y) / destRect.height))
            return Self.sampleBilinear(srcBytes, width: imgW, height: imgH, sx: srcX0 + uVal * srcW - 0.5, sy: srcY0 + vVal * srcH - 0.5)
        }
    }

    public mutating func drawText(
        _ text: String, at origin: CanvasPoint, fontSize: Double, fontFamily: String? = nil,
        color: CanvasRGBA = .black, bold: Bool = false, italic: Bool = false, isBaselineOrigin: Bool = false
    ) {
        let effColor = color.withMultipliedOpacity(state.globalOpacity)
        guard !text.isEmpty, fontSize > 0.25, effColor.a > 0, !state.scissor.isEmpty else { return }

        let primaryFont = SFNTFontRegistry.shared.resolveFont(family: fontFamily, bold: bold, italic: italic)
        var currentBaselineY = isBaselineOrigin
            ? origin.y
            : (origin.y + (primaryFont?.ascentPoints(forSize: fontSize) ?? (fontSize * 0.80)))
        var cursorX = origin.x
        let lineHeight = fontSize * 1.2
        var combinedPath = CanvasPath()

        for scalar in text.unicodeScalars {
            let val = scalar.value
            if val == 0x0A {
                cursorX = origin.x
                currentBaselineY += lineHeight
                continue
            }
            if val == 0x0D { continue }
            if val == 0x09 {
                cursorX += fontSize * 2.0
                continue
            }
            if let resolved = SFNTFontRegistry.shared.resolveGlyph(primary: primaryFont, scalar: val, bold: bold, italic: italic) {
                let (font, gid) = (resolved.font, resolved.glyphID)
                let scale = fontSize / Double(font.unitsPerEm)
                let synBold = bold && !font.isBoldFace
                let skewX = (italic && !font.isItalicFace) ? 0.21 : 0.0
                if let segs = font.outlineSegments(for: gid) {
                    Self.appendGlyphSegments(segs, originX: cursorX, baselineY: currentBaselineY, scale: scale, skewX: skewX, into: &combinedPath)
                    if synBold {
                        Self.appendGlyphSegments(
                            segs, originX: cursorX + fontSize * 0.035, baselineY: currentBaselineY,
                            scale: scale, skewX: skewX, into: &combinedPath
                        )
                    }
                }
                cursorX += Double(font.advanceWidth(for: gid)) * scale + (synBold ? fontSize * 0.035 : 0.0)
            } else {
                cursorX += MicroBitmapFont.appendGlyph(
                    scalar: val, originX: cursorX, baselineY: currentBaselineY,
                    fontSize: fontSize, bold: bold, skewX: italic ? 0.20 : 0.0, into: &combinedPath
                )
            }
        }
        if !combinedPath.isEmpty { fillPath(combinedPath, color: effColor, rule: .nonZero) }
    }

    public func measureTextWidth(_ text: String, fontSize: Double, fontFamily: String? = nil, bold: Bool = false) -> Double {
        guard !text.isEmpty, fontSize > 0 else { return 0 }
        let primary = SFNTFontRegistry.shared.resolveFont(family: fontFamily, bold: bold, italic: false)
        var (maxLine, cur) = (0.0, 0.0)
        for scalar in text.unicodeScalars {
            let val = scalar.value
            if val == 0x0A {
                maxLine = max(maxLine, cur)
                cur = 0
                continue
            }
            if val == 0x0D { continue }
            if val == 0x09 {
                cur += fontSize * 2.0
                continue
            }
            if let resolved = SFNTFontRegistry.shared.resolveGlyph(primary: primary, scalar: val, bold: bold, italic: false) {
                let scale = fontSize / Double(resolved.font.unitsPerEm)
                let synBold = bold && !resolved.font.isBoldFace
                cur += Double(resolved.font.advanceWidth(for: resolved.glyphID)) * scale + (synBold ? fontSize * 0.035 : 0.0)
            } else {
                cur += MicroBitmapFont.advanceWidth(for: val, fontSize: fontSize, bold: bold)
            }
        }
        return max(maxLine, cur)
    }

    public mutating func drawMetafile(_ commands: [MetafileCommand], opacity: Double = 1.0) {
        saveState()
        globalOpacity *= opacity
        for cmd in commands {
            switch cmd {
            case let .path(subpaths, evenOdd, fill, stroke, strokeWidth, dash):
                var cPath = CanvasPath()
                for sub in subpaths {
                    for seg in sub {
                        switch seg {
                        case let .moveTo(px, py): cPath.move(to: CanvasPoint(x: px, y: py))
                        case let .lineTo(px, py): cPath.addLine(to: CanvasPoint(x: px, y: py))
                        case let .cubicTo(c1x, c1y, c2x, c2y, px, py):
                            cPath.addCubicCurve(
                                to: CanvasPoint(x: px, y: py),
                                control1: CanvasPoint(x: c1x, y: c1y), control2: CanvasPoint(x: c2x, y: c2y)
                            )
                        case .close: cPath.closeSubpath()
                        }
                    }
                }
                if let fl = fill {
                    fillPath(cPath, color: CanvasRGBA(r: fl.0, g: fl.1, b: fl.2, a: fl.3), rule: evenOdd ? .evenOdd : .nonZero)
                }
                if let st = stroke, strokeWidth > 0 {
                    strokePath(
                        cPath, color: CanvasRGBA(r: st.0, g: st.1, b: st.2, a: st.3),
                        style: CanvasStrokeStyle(width: strokeWidth, cap: .round, join: .round, dash: dash)
                    )
                }
            case let .text(str, xPt, yPt, fsPt, family, clr, bold, italic, rotDeg):
                saveState()
                translateBy(x: xPt, y: yPt)
                if abs(rotDeg) > 1e-4 { rotate(byDegrees: rotDeg) }
                drawText(
                    str, at: .zero, fontSize: fsPt, fontFamily: family,
                    color: CanvasRGBA(r: clr.0, g: clr.1, b: clr.2, a: clr.3), bold: bold, italic: italic
                )
                restoreState()
            case let .bitmap(rgba, pw, ph, xPt, yPt, wPt, hPt):
                drawRGBAImage(
                    JPEGCodec.DecodedRGBAImage(width: pw, height: ph, rgba: rgba),
                    in: CanvasRect(x: xPt, y: yPt, width: wPt, height: hPt)
                )
            }
        }
        restoreState()
    }

    public func toRGBABytes() -> [UInt8] {
        let pixelCount = width * height
        var straight = [UInt8](repeating: 0, count: pixelCount * 4)
        for idx in 0..<pixelCount {
            let off = idx * 4
            let pa = buffer[off + 3]
            if pa == 0 {
                continue
            } else if pa == 255 {
                (straight[off], straight[off + 1], straight[off + 2], straight[off + 3]) = (buffer[off], buffer[off + 1], buffer[off + 2], 255)
            } else {
                let (aInt, half) = (Int(pa), Int(pa) / 2)
                straight[off] = UInt8(min(255, (Int(buffer[off]) * 255 + half) / aInt))
                straight[off + 1] = UInt8(min(255, (Int(buffer[off + 1]) * 255 + half) / aInt))
                straight[off + 2] = UInt8(min(255, (Int(buffer[off + 2]) * 255 + half) / aInt))
                straight[off + 3] = pa
            }
        }
        return straight
    }

    public func exportPNG(dpiX: Double = 72, dpiY: Double = 72) throws(OfficeError) -> Data {
        try PNGCodec.encodeRGBA(width: width, height: height, rgba: toRGBABytes(), dpiX: dpiX, dpiY: dpiY)
    }

    public func exportJPEG(quality: Double = 0.9, dpiX: Int = 72, dpiY: Int = 72) throws(OfficeError) -> Data {
        try JPEGCodec.encodeRGBA(width: width, height: height, rgba: toRGBABytes(), quality: quality, dpiX: dpiX, dpiY: dpiY)
    }

    private mutating func fillDeviceContours(_ contours: [[CanvasPoint]], color: CanvasRGBA, rule: CanvasFillRule) {
        guard !contours.isEmpty else { return }
        let (mask, canvasW) = (state.clipMask, width)
        AETRasterizer.rasterize(contours: contours, rule: rule, scissor: state.scissor) { py, spanMinX, coverages in
            let rowBase = py * canvasW
            for idx in 0..<coverages.count where coverages[idx] > 0 {
                var cov = coverages[idx]
                let px = spanMinX + idx
                if let msk = mask {
                    cov = Self.mul255(cov, msk[rowBase + px])
                    guard cov > 0 else { continue }
                }
                Self.blendPixel(&buffer, offset: (rowBase + px) * 4, color: color, coverage: cov)
            }
        }
    }

    private mutating func fillShadedPath(
        path: CanvasPath, rule: CanvasFillRule, extraAlpha: UInt8 = 255, sampleAt: (_ ux: Double, _ uy: Double) -> CanvasRGBA
    ) {
        guard let inv = state.transform.inverted() else { return }
        let contours = PathFlattener.flatten(path: path, transform: state.transform, forceClose: true)
        guard !contours.isEmpty else { return }
        let (mask, canvasW) = (state.clipMask, width)

        AETRasterizer.rasterize(contours: contours, rule: rule, scissor: state.scissor) { py, spanMinX, coverages in
            let (devY, startDevX) = (Double(py) + 0.5, Double(spanMinX) + 0.5)
            var ux = inv.a * startDevX + inv.c * devY + inv.tx
            var uy = inv.b * startDevX + inv.d * devY + inv.ty
            let maskRow = py * canvasW
            for idx in 0..<coverages.count {
                var cov = coverages[idx]
                let px = spanMinX + idx
                if cov > 0 {
                    if extraAlpha < 255 { cov = Self.mul255(cov, extraAlpha) }
                    if let msk = mask { cov = Self.mul255(cov, msk[maskRow + px]) }
                }
                if cov > 0 { Self.blendPixel(&buffer, offset: (maskRow + px) * 4, color: sampleAt(ux, uy), coverage: cov) }
                ux += inv.a
                uy += inv.b
            }
        }
    }

    @inline(__always)
    fileprivate static func mul255(_ lhs: UInt8, _ rhs: UInt8) -> UInt8 {
        let prod = Int(lhs) * Int(rhs) + 128
        return UInt8((prod + (prod >> 8)) >> 8)
    }

    @inline(__always)
    private static func blendPixel(_ buf: inout [UInt8], offset: Int, color: CanvasRGBA, coverage: UInt8) {
        let effA = mul255(color.a, coverage)
        guard effA > 0 else { return }
        if effA == 255 {
            (buf[offset], buf[offset + 1], buf[offset + 2], buf[offset + 3]) = (color.r, color.g, color.b, 255)
            return
        }
        let invA = 255 - Int(effA)
        buf[offset] = UInt8(min(255, Int(mul255(color.r, effA)) + (Int(buf[offset]) * invA + 127) / 255))
        buf[offset + 1] = UInt8(min(255, Int(mul255(color.g, effA)) + (Int(buf[offset + 1]) * invA + 127) / 255))
        buf[offset + 2] = UInt8(min(255, Int(mul255(color.b, effA)) + (Int(buf[offset + 2]) * invA + 127) / 255))
        buf[offset + 3] = UInt8(min(255, Int(effA) + (Int(buf[offset + 3]) * invA + 127) / 255))
    }

    private func buildGradientLUT(stops: [CanvasGradientStop], globalOpacity: Double) -> [CanvasRGBA] {
        let sorted = stops.sorted { $0.position < $1.position }
        var lut = [CanvasRGBA](repeating: .clear, count: 256)
        guard let first = sorted.first, let last = sorted.last else { return lut }

        for idx in 0..<256 {
            let tVal = Double(idx) / 255.0
            if tVal <= first.position || sorted.count == 1 {
                lut[idx] = first.color.withMultipliedOpacity(globalOpacity)
            } else if tVal >= last.position {
                lut[idx] = last.color.withMultipliedOpacity(globalOpacity)
            } else {
                var segIdx = 0
                while segIdx + 1 < sorted.count && sorted[segIdx + 1].position < tVal { segIdx += 1 }
                let (s0, s1) = (sorted[segIdx], sorted[min(sorted.count - 1, segIdx + 1)])
                let span = s1.position - s0.position
                let frac = span > 1e-9 ? ((tVal - s0.position) / span) : 0.0
                let rr = UInt8((Double(s0.color.r) + (Double(s1.color.r) - Double(s0.color.r)) * frac).rounded())
                let gg = UInt8((Double(s0.color.g) + (Double(s1.color.g) - Double(s0.color.g)) * frac).rounded())
                let bb = UInt8((Double(s0.color.b) + (Double(s1.color.b) - Double(s0.color.b)) * frac).rounded())
                let aRaw = (Double(s0.color.a) + (Double(s1.color.a) - Double(s0.color.a)) * frac) * globalOpacity
                lut[idx] = CanvasRGBA(r: rr, g: gg, b: bb, a: UInt8(min(255.0, max(0.0, aRaw.rounded()))))
            }
        }
        return lut
    }

    @inline(__always)
    private static func sampleBilinear(_ rgba: [UInt8], width: Int, height: Int, sx: Double, sy: Double) -> CanvasRGBA {
        let (fx, fy) = (floor(sx), floor(sy))
        let (x0, y0) = (max(0, min(width - 1, Int(fx))), max(0, min(height - 1, Int(fy))))
        let (x1, y1) = (max(0, min(width - 1, Int(fx) + 1)), max(0, min(height - 1, Int(fy) + 1)))
        let (tx, ty) = (max(0.0, min(1.0, sx - fx)), max(0.0, min(1.0, sy - fy)))
        let (w00, w10, w01, w11) = ((1.0 - tx) * (1.0 - ty), tx * (1.0 - ty), (1.0 - tx) * ty, tx * ty)
        let (o00, o10, o01, o11) = ((y0 * width + x0) * 4, (y0 * width + x1) * 4, (y1 * width + x0) * 4, (y1 * width + x1) * 4)
        let (a00, a10, a01, a11) = (Double(rgba[o00 + 3]), Double(rgba[o10 + 3]), Double(rgba[o01 + 3]), Double(rgba[o11 + 3]))
        let aMix = w00 * a00 + w10 * a10 + w01 * a01 + w11 * a11
        guard aMix > 0.5 else { return .clear }

        let pr = w00 * Double(rgba[o00]) * a00 + w10 * Double(rgba[o10]) * a10 + w01 * Double(rgba[o01]) * a01 + w11 * Double(rgba[o11]) * a11
        let pg = w00 * Double(rgba[o00 + 1]) * a00 + w10 * Double(rgba[o10 + 1]) * a10
            + w01 * Double(rgba[o01 + 1]) * a01 + w11 * Double(rgba[o11 + 1]) * a11
        let pb = w00 * Double(rgba[o00 + 2]) * a00 + w10 * Double(rgba[o10 + 2]) * a10
            + w01 * Double(rgba[o01 + 2]) * a01 + w11 * Double(rgba[o11 + 2]) * a11
        let invA = 1.0 / aMix
        return CanvasRGBA(
            r: UInt8(min(255.0, max(0.0, (pr * invA).rounded()))),
            g: UInt8(min(255.0, max(0.0, (pg * invA).rounded()))),
            b: UInt8(min(255.0, max(0.0, (pb * invA).rounded()))),
            a: UInt8(min(255.0, max(0.0, aMix.rounded())))
        )
    }

    private static func appendGlyphSegments(
        _ segs: [CanvasPathSegment], originX: Double, baselineY: Double, scale: Double, skewX: Double, into path: inout CanvasPath
    ) {
        @inline(__always)
        func mapPt(_ fx: Double, _ fy: Double) -> CanvasPoint {
            CanvasPoint(x: originX + (fx + fy * skewX) * scale, y: baselineY - fy * scale)
        }
        for seg in segs {
            switch seg {
            case let .moveTo(px, py): path.move(to: mapPt(px, py))
            case let .lineTo(px, py): path.addLine(to: mapPt(px, py))
            case let .quadTo(cx, cy, px, py): path.addQuadCurve(to: mapPt(px, py), control: mapPt(cx, cy))
            case let .cubicTo(c1x, c1y, c2x, c2y, px, py):
                path.addCubicCurve(to: mapPt(px, py), control1: mapPt(c1x, c1y), control2: mapPt(c2x, c2y))
            case .close: path.closeSubpath()
            }
        }
    }
}

private struct FlattenedPolyline {
    var points: [CanvasPoint]
    var isClosed: Bool
}

private enum PathFlattener {
    static func flatten(path: CanvasPath, transform: CanvasAffineTransform, forceClose: Bool) -> [[CanvasPoint]] {
        let polys = flattenInternal(path: path, transform: transform, tolSq: 0.0225)
        var contours = [[CanvasPoint]]()
        contours.reserveCapacity(polys.count)
        for poly in polys {
            var ring = poly.points
            let shouldClose = forceClose || poly.isClosed
            if shouldClose, let first = ring.first, ring.last != first { ring.append(first) }
            if ring.count >= 3 { contours.append(ring) }
        }
        return contours
    }

    static func flattenPolylines(path: CanvasPath, tolerance: Double) -> [FlattenedPolyline] {
        flattenInternal(path: path, transform: .identity, tolSq: max(1e-6, tolerance * tolerance))
    }

    private static func flattenInternal(path: CanvasPath, transform: CanvasAffineTransform, tolSq: Double) -> [FlattenedPolyline] {
        var result = [FlattenedPolyline]()
        var current = [CanvasPoint]()
        var subStart = CanvasPoint.zero

        for seg in path.segments {
            switch seg {
            case let .moveTo(px, py):
                if current.count >= 2 { result.append(FlattenedPolyline(points: current, isClosed: false)) }
                current.removeAll(keepingCapacity: true)
                let pt = transform.applying(to: CanvasPoint(x: px, y: py))
                if pt.x.isFinite && pt.y.isFinite {
                    subStart = pt
                    current.append(pt)
                }
            case let .lineTo(px, py):
                let pt = transform.applying(to: CanvasPoint(x: px, y: py))
                guard pt.x.isFinite, pt.y.isFinite else { continue }
                if current.isEmpty { subStart = pt }
                current.append(pt)
            case let .quadTo(cx, cy, px, py):
                let ctrl = transform.applying(to: CanvasPoint(x: cx, y: cy))
                let p1 = transform.applying(to: CanvasPoint(x: px, y: py))
                guard ctrl.x.isFinite, ctrl.y.isFinite, p1.x.isFinite, p1.y.isFinite else { continue }
                let p0 = current.last ?? p1
                if current.isEmpty {
                    subStart = p0
                    current.append(p0)
                }
                subdivideQuad(p0: p0, ctrl: ctrl, p1: p1, tolSq: tolSq, depth: 0, into: &current)
            case let .cubicTo(c1x, c1y, c2x, c2y, px, py):
                let c1 = transform.applying(to: CanvasPoint(x: c1x, y: c1y))
                let c2 = transform.applying(to: CanvasPoint(x: c2x, y: c2y))
                let p1 = transform.applying(to: CanvasPoint(x: px, y: py))
                guard c1.x.isFinite, c1.y.isFinite, c2.x.isFinite, c2.y.isFinite, p1.x.isFinite, p1.y.isFinite else { continue }
                let p0 = current.last ?? p1
                if current.isEmpty {
                    subStart = p0
                    current.append(p0)
                }
                subdivideCubic(p0: p0, c1: c1, c2: c2, p1: p1, tolSq: tolSq, depth: 0, into: &current)
            case .close:
                if current.count >= 2 { result.append(FlattenedPolyline(points: current, isClosed: true)) }
                current.removeAll(keepingCapacity: true)
                current.append(subStart)
            }
        }
        if current.count >= 2 { result.append(FlattenedPolyline(points: current, isClosed: false)) }
        return result
    }

    private static func subdivideQuad(
        p0: CanvasPoint, ctrl: CanvasPoint, p1: CanvasPoint, tolSq: Double, depth: Int, into out: inout [CanvasPoint]
    ) {
        let (dx, dy) = (ctrl.x - (p0.x + p1.x) * 0.5, ctrl.y - (p0.y + p1.y) * 0.5)
        if depth >= 10 || (dx * dx + dy * dy) * 0.25 <= tolSq {
            out.append(p1)
            return
        }
        let q0 = CanvasPoint(x: (p0.x + ctrl.x) * 0.5, y: (p0.y + ctrl.y) * 0.5)
        let q1 = CanvasPoint(x: (ctrl.x + p1.x) * 0.5, y: (ctrl.y + p1.y) * 0.5)
        let mid = CanvasPoint(x: (q0.x + q1.x) * 0.5, y: (q0.y + q1.y) * 0.5)
        subdivideQuad(p0: p0, ctrl: q0, p1: mid, tolSq: tolSq, depth: depth + 1, into: &out)
        subdivideQuad(p0: mid, ctrl: q1, p1: p1, tolSq: tolSq, depth: depth + 1, into: &out)
    }

    private static func subdivideCubic(
        p0: CanvasPoint, c1: CanvasPoint, c2: CanvasPoint, p1: CanvasPoint, tolSq: Double, depth: Int, into out: inout [CanvasPoint]
    ) {
        let (ux, uy) = (3.0 * c1.x - 2.0 * p0.x - p1.x, 3.0 * c1.y - 2.0 * p0.y - p1.y)
        let (vx, vy) = (3.0 * c2.x - p0.x - 2.0 * p1.x, 3.0 * c2.y - p0.y - 2.0 * p1.y)
        if depth >= 10 || max(ux * ux, vx * vx) + max(uy * uy, vy * vy) <= 16.0 * tolSq {
            out.append(p1)
            return
        }
        let m01 = CanvasPoint(x: (p0.x + c1.x) * 0.5, y: (p0.y + c1.y) * 0.5)
        let m12 = CanvasPoint(x: (c1.x + c2.x) * 0.5, y: (c1.y + c2.y) * 0.5)
        let m23 = CanvasPoint(x: (c2.x + p1.x) * 0.5, y: (c2.y + p1.y) * 0.5)
        let left2 = CanvasPoint(x: (m01.x + m12.x) * 0.5, y: (m01.y + m12.y) * 0.5)
        let right1 = CanvasPoint(x: (m12.x + m23.x) * 0.5, y: (m12.y + m23.y) * 0.5)
        let mid = CanvasPoint(x: (left2.x + right1.x) * 0.5, y: (left2.y + right1.y) * 0.5)
        subdivideCubic(p0: p0, c1: m01, c2: left2, p1: mid, tolSq: tolSq, depth: depth + 1, into: &out)
        subdivideCubic(p0: mid, c1: right1, c2: m23, p1: p1, tolSq: tolSq, depth: depth + 1, into: &out)
    }
}

private enum DashWalker {
    static func apply(polylines: [FlattenedPolyline], dash: [Double], phase: Double) -> [FlattenedPolyline] {
        var pattern = dash.filter { $0.isFinite && $0 > 0.0 }
        guard !pattern.isEmpty else { return polylines }
        if (pattern.count & 1) == 1 { pattern.append(contentsOf: pattern) }
        let cycle = pattern.reduce(0.0, +)
        guard cycle > 1e-6 else { return polylines }

        var startOff = phase.isFinite ? phase.truncatingRemainder(dividingBy: cycle) : 0.0
        if startOff < 0 { startOff += cycle }
        var (initIdx, initRem, seek) = (0, pattern[0], startOff)
        while seek > initRem && seek > 1e-9 {
            seek -= initRem
            initIdx = (initIdx + 1) % pattern.count
            initRem = pattern[initIdx]
        }
        initRem -= seek

        var output = [FlattenedPolyline]()
        for poly in polylines {
            var pts = poly.points
            if poly.isClosed, let first = pts.first, pts.last != first { pts.append(first) }
            guard pts.count >= 2 else { continue }
            var (pIdx, rem, isOn) = (initIdx, initRem, (initIdx & 1) == 0)
            var active = [CanvasPoint]()
            if isOn { active.append(pts[0]) }

            for seg in 0..<(pts.count - 1) {
                var cur = pts[seg]
                let dst = pts[seg + 1]
                var segLen = hypot(dst.x - cur.x, dst.y - cur.y)
                guard segLen > 1e-9 else { continue }
                let (ux, uy) = ((dst.x - cur.x) / segLen, (dst.y - cur.y) / segLen)

                while segLen > 1e-9 {
                    if rem <= 1e-9 {
                        pIdx = (pIdx + 1) % pattern.count
                        rem = pattern[pIdx]
                        let nextOn = (pIdx & 1) == 0
                        if isOn && !nextOn {
                            if active.count >= 2 { output.append(FlattenedPolyline(points: active, isClosed: false)) }
                            active.removeAll(keepingCapacity: true)
                        } else if !isOn && nextOn {
                            active.append(cur)
                        }
                        isOn = nextOn
                    }
                    let step = min(segLen, rem)
                    cur = CanvasPoint(x: cur.x + ux * step, y: cur.y + uy * step)
                    segLen -= step
                    rem -= step
                    if isOn { active.append(cur) }
                }
            }
            if active.count >= 2 { output.append(FlattenedPolyline(points: active, isClosed: false)) }
        }
        return output
    }
}

private enum StrokeExpander {
    static func expand(polylines: [FlattenedPolyline], style: CanvasStrokeStyle) -> [[CanvasPoint]] {
        let hw = style.width * 0.5
        guard hw > 1e-7 else { return [] }
        var contours = [[CanvasPoint]]()

        for poly in polylines {
            let clean = deduplicatePoints(poly.points, isClosed: poly.isClosed)
            if clean.isEmpty { continue }
            if clean.count == 1 {
                appendDegenerateDot(at: clean[0], hw: hw, cap: style.cap, into: &contours)
                continue
            }
            let segCount = poly.isClosed ? clean.count : (clean.count - 1)
            var (normals, tangents) = ([CanvasPoint](), [CanvasPoint]())
            normals.reserveCapacity(segCount)
            tangents.reserveCapacity(segCount)

            for idx in 0..<segCount {
                let (p0, p1) = (clean[idx], clean[(idx + 1) % clean.count])
                let (dx, dy) = (p1.x - p0.x, p1.y - p0.y)
                let len = max(1e-9, hypot(dx, dy))
                let (tx, ty) = (dx / len, dy / len)
                tangents.append(CanvasPoint(x: tx, y: ty))
                normals.append(CanvasPoint(x: -ty, y: tx))
                let (nx, ny) = (-ty * hw, tx * hw)
                let q0 = CanvasPoint(x: p0.x + nx, y: p0.y + ny)
                contours.append([
                    q0, CanvasPoint(x: p1.x + nx, y: p1.y + ny),
                    CanvasPoint(x: p1.x - nx, y: p1.y - ny), CanvasPoint(x: p0.x - nx, y: p0.y - ny), q0
                ])
            }
            if poly.isClosed {
                for idx in 0..<segCount {
                    let prev = (idx + segCount - 1) % segCount
                    appendJoin(
                        vertex: clean[idx], t0: tangents[prev], n0: normals[prev],
                        t1: tangents[idx], n1: normals[idx], hw: hw, join: style.join, into: &contours
                    )
                }
            } else {
                for idx in 1..<(clean.count - 1) {
                    appendJoin(
                        vertex: clean[idx], t0: tangents[idx - 1], n0: normals[idx - 1],
                        t1: tangents[idx], n1: normals[idx], hw: hw, join: style.join, into: &contours
                    )
                }
                appendCap(endpoint: clean[0], outward: CanvasPoint(x: -tangents[0].x, y: -tangents[0].y), hw: hw, cap: style.cap, into: &contours)
                appendCap(endpoint: clean[clean.count - 1], outward: tangents[segCount - 1], hw: hw, cap: style.cap, into: &contours)
            }
        }
        return contours
    }

    private static func deduplicatePoints(_ pts: [CanvasPoint], isClosed: Bool) -> [CanvasPoint] {
        var clean = [CanvasPoint]()
        clean.reserveCapacity(pts.count)
        for pt in pts {
            if let last = clean.last, hypot(pt.x - last.x, pt.y - last.y) <= 1e-7 { continue }
            clean.append(pt)
        }
        if isClosed, clean.count >= 2, let first = clean.first, let last = clean.last,
           hypot(first.x - last.x, first.y - last.y) <= 1e-7 {
            clean.removeLast()
        }
        return clean
    }

    private static func appendDegenerateDot(at ctr: CanvasPoint, hw: Double, cap: CanvasLineCap, into contours: inout [[CanvasPoint]]) {
        if cap == .round {
            appendCircleFan(center: ctr, radius: hw, into: &contours)
        } else if cap == .square {
            let p0 = CanvasPoint(x: ctr.x - hw, y: ctr.y - hw)
            contours.append([
                p0, CanvasPoint(x: ctr.x + hw, y: ctr.y - hw),
                CanvasPoint(x: ctr.x + hw, y: ctr.y + hw), CanvasPoint(x: ctr.x - hw, y: ctr.y + hw), p0
            ])
        }
    }

    private static func appendCap(
        endpoint: CanvasPoint, outward: CanvasPoint, hw: Double, cap: CanvasLineCap, into contours: inout [[CanvasPoint]]
    ) {
        switch cap {
        case .butt: break
        case .square:
            let (nx, ny, tx, ty) = (-outward.y * hw, outward.x * hw, outward.x * hw, outward.y * hw)
            let p0 = CanvasPoint(x: endpoint.x - nx, y: endpoint.y - ny)
            contours.append([
                p0, CanvasPoint(x: endpoint.x + nx, y: endpoint.y + ny),
                CanvasPoint(x: endpoint.x + nx + tx, y: endpoint.y + ny + ty),
                CanvasPoint(x: endpoint.x - nx + tx, y: endpoint.y - ny + ty), p0
            ])
        case .round:
            appendCircleFan(center: endpoint, radius: hw, into: &contours)
        }
    }

    private static func appendJoin(
        vertex: CanvasPoint, t0: CanvasPoint, n0: CanvasPoint, t1: CanvasPoint, n1: CanvasPoint,
        hw: Double, join: CanvasLineJoin, into contours: inout [[CanvasPoint]]
    ) {
        let cross = t0.x * t1.y - t0.y * t1.x
        if abs(cross) <= 1e-6 && (t0.x * t1.x + t0.y * t1.y) > 0 { return }
        if case .round = join {
            appendCircleFan(center: vertex, radius: hw, into: &contours)
            return
        }
        let sign = cross < 0 ? 1.0 : -1.0
        let out0 = CanvasPoint(x: vertex.x + n0.x * hw * sign, y: vertex.y + n0.y * hw * sign)
        let out1 = CanvasPoint(x: vertex.x + n1.x * hw * sign, y: vertex.y + n1.y * hw * sign)
        let (firstPt, secondPt) = cross < 0 ? (out0, out1) : (out1, out0)

        if case .miter(let limit) = join, limit >= 1.0 {
            let (bx, by) = ((n0.x + n1.x) * sign, (n0.y + n1.y) * sign)
            let bLen = hypot(bx, by)
            if bLen > 1e-6 {
                let (ux, uy) = (bx / bLen, by / bLen)
                let cosHalf = ux * n0.x * sign + uy * n0.y * sign
                if cosHalf > 1e-6 && (1.0 / cosHalf) <= limit {
                    let miterLen = hw / cosHalf
                    let tip = CanvasPoint(x: vertex.x + ux * miterLen, y: vertex.y + uy * miterLen)
                    contours.append([vertex, secondPt, tip, firstPt, vertex])
                    return
                }
            }
        }
        contours.append([vertex, secondPt, firstPt, vertex])
    }

    private static func appendCircleFan(center: CanvasPoint, radius: Double, into contours: inout [[CanvasPoint]]) {
        let steps = max(12, min(48, Int((radius * 3.0).rounded())))
        var ring = [CanvasPoint]()
        ring.reserveCapacity(steps + 1)
        for idx in 0..<steps {
            let theta = -2.0 * .pi * Double(idx) / Double(steps)
            ring.append(CanvasPoint(x: center.x + radius * cos(theta), y: center.y + radius * sin(theta)))
        }
        ring.append(ring[0])
        contours.append(ring)
    }
}

private enum AETRasterizer {
    private static let subSamples = 16
    private static let subScale = 16.0

    private struct Edge {
        var subEnd: Int
        var xPos: Double
        var dxPerSub: Double
        var dir: Int
    }

    static func rasterize(
        contours: [[CanvasPoint]], rule: CanvasFillRule, scissor: PixelScissor,
        emitRow: (_ py: Int, _ spanMinX: Int, _ coverages: [UInt8]) -> Void
    ) {
        guard !scissor.isEmpty, let bounds = clippedBounds(contours: contours, scissor: scissor) else { return }
        let (subMinY, subMaxY) = (bounds.rowMinY * subSamples, bounds.rowMaxY * subSamples)
        guard let buckets = buildEdgeBuckets(contours: contours, subMinY: subMinY, subMaxY: subMaxY) else { return }

        let spanWidth = bounds.spanMaxX - bounds.spanMinX
        var accum = [UInt16](repeating: 0, count: spanWidth)
        var rowOut = [UInt8](repeating: 0, count: spanWidth)
        var active = [Edge]()

        for py in bounds.rowMinY..<bounds.rowMaxY {
            for idx in 0..<spanWidth { accum[idx] = 0 }
            var rowHasCoverage = false

            for sub in 0..<subSamples {
                let subY = py * subSamples + sub
                let bIdx = subY - subMinY
                if !buckets[bIdx].isEmpty { active.append(contentsOf: buckets[bIdx]) }
                pruneAndSortEdges(&active, subY: subY)
                if active.count >= 2 && accumulateSubRow(
                    active: active, rule: rule, spanMinX: bounds.spanMinX, spanMaxX: bounds.spanMaxX, accum: &accum
                ) { rowHasCoverage = true }
                for idx in 0..<active.count { active[idx].xPos += active[idx].dxPerSub }
            }
            if rowHasCoverage {
                for idx in 0..<spanWidth {
                    let raw = min(256, Int(accum[idx]))
                    rowOut[idx] = raw == 0 ? 0 : UInt8((raw * 255 + 128) >> 8)
                }
                emitRow(py, bounds.spanMinX, rowOut)
            }
        }
    }

    private static func clippedBounds(
        contours: [[CanvasPoint]], scissor: PixelScissor
    ) -> (spanMinX: Int, spanMaxX: Int, rowMinY: Int, rowMaxY: Int)? {
        var (minX, maxX) = (Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude)
        var (minY, maxY) = (Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude)
        for ring in contours {
            for pt in ring {
                minX = min(minX, pt.x)
                maxX = max(maxX, pt.x)
                minY = min(minY, pt.y)
                maxY = max(maxY, pt.y)
            }
        }
        guard minX < maxX, minY < maxY else { return nil }
        let (sMinX, sMaxX) = (max(scissor.minX, Int(floor(minX))), min(scissor.maxX, Int(ceil(maxX))))
        let (rMinY, rMaxY) = (max(scissor.minY, Int(floor(minY))), min(scissor.maxY, Int(ceil(maxY))))
        guard sMinX < sMaxX, rMinY < rMaxY else { return nil }
        return (sMinX, sMaxX, rMinY, rMaxY)
    }

    private static func buildEdgeBuckets(contours: [[CanvasPoint]], subMinY: Int, subMaxY: Int) -> [[Edge]]? {
        var buckets = [[Edge]](repeating: [], count: subMaxY - subMinY)
        var hasAny = false
        for ring in contours where ring.count >= 2 {
            for idx in 0..<(ring.count - 1) {
                let (p0, p1) = (ring[idx], ring[idx + 1])
                if abs(p1.y - p0.y) <= 1e-9 { continue }
                let (dir, top, bot) = p0.y < p1.y ? (1, p0, p1) : (-1, p1, p0)
                let sStart = max(subMinY, Int(ceil(top.y * subScale - 0.5)))
                let sEnd = min(subMaxY, Int(ceil(bot.y * subScale - 0.5)))
                guard sStart < sEnd else { continue }
                let slope = (bot.x - top.x) / (bot.y - top.y)
                let xStart = top.x + (((Double(sStart) + 0.5) / subScale) - top.y) * slope
                buckets[sStart - subMinY].append(Edge(subEnd: sEnd, xPos: xStart, dxPerSub: slope / subScale, dir: dir))
                hasAny = true
            }
        }
        return hasAny ? buckets : nil
    }

    private static func pruneAndSortEdges(_ active: inout [Edge], subY: Int) {
        var writeIdx = 0
        for readIdx in 0..<active.count where active[readIdx].subEnd > subY {
            active[writeIdx] = active[readIdx]
            writeIdx += 1
        }
        if writeIdx < active.count { active.removeSubrange(writeIdx..<active.count) }
        guard active.count >= 2 else { return }
        for iIdx in 1..<active.count {
            let key = active[iIdx]
            var jIdx = iIdx - 1
            while jIdx >= 0 && active[jIdx].xPos > key.xPos {
                active[jIdx + 1] = active[jIdx]
                jIdx -= 1
            }
            active[jIdx + 1] = key
        }
    }

    private static func accumulateSubRow(
        active: [Edge], rule: CanvasFillRule, spanMinX: Int, spanMaxX: Int, accum: inout [UInt16]
    ) -> Bool {
        let (minXD, maxXD) = (Double(spanMinX), Double(spanMaxX))
        var (winding, spanStart, inside, hit) = (0, 0.0, false, false)

        for edge in active {
            let prevInside = inside
            winding += edge.dir
            inside = (rule == .nonZero) ? (winding != 0) : ((winding & 1) != 0)
            if !prevInside && inside {
                spanStart = edge.xPos
            } else if prevInside && !inside {
                let (xL, xR) = (max(minXD, spanStart), min(maxXD, edge.xPos))
                guard xR > xL else { continue }
                hit = true
                let (i0, i1) = (Int(floor(xL)), Int(floor(xR)))
                if i0 == i1 {
                    if i0 < spanMaxX { accum[i0 - spanMinX] &+= UInt16((xR - xL) * 16.0 + 0.5) }
                } else {
                    accum[i0 - spanMinX] &+= UInt16((Double(i0 + 1) - xL) * 16.0 + 0.5)
                    let fullEnd = min(spanMaxX, i1)
                    if i0 + 1 < fullEnd {
                        for fIdx in (i0 + 1)..<fullEnd { accum[fIdx - spanMinX] &+= 16 }
                    }
                    if i1 < spanMaxX && (xR - Double(i1)) > 1e-6 {
                        accum[i1 - spanMinX] &+= UInt16((xR - Double(i1)) * 16.0 + 0.5)
                    }
                }
            }
        }
        return hit
    }
}

private struct SFNTFont: Sendable {
    let bytes: [UInt8]
    let familyName: String
    let isBoldFace: Bool
    let isItalicFace: Bool
    let unitsPerEm: Int
    let ascent: Int
    let descent: Int
    let numGlyphs: Int
    let numHMetrics: Int
    let indexToLocFormat: Int

    private let hmtxOffset: Int
    private let hmtxLength: Int
    private let locaOffset: Int
    private let locaLength: Int
    private let glyfOffset: Int
    private let glyfLength: Int
    private let cmapFormat12Offset: Int?
    private let cmapFormat4Offset: Int?

    static func parseAllFaces(from data: Data, aliasOverride: String? = nil) -> [SFNTFont] {
        guard data.count >= 12 else { return [] }
        let raw = [UInt8](data)
        if u32BE(raw, 0) == 0x7474_6366 {
            let count = Int(u32BE(raw, 8))
            guard count > 0, count <= 64, 12 + count * 4 <= raw.count else { return [] }
            return (0..<count).compactMap { idx in
                parseSingleFace(bytes: raw, faceOffset: Int(u32BE(raw, 12 + idx * 4)), aliasOverride: aliasOverride)
            }
        }
        return parseSingleFace(bytes: raw, faceOffset: 0, aliasOverride: aliasOverride).map { [$0] } ?? []
    }

    private static func parseSingleFace(bytes: [UInt8], faceOffset: Int, aliasOverride: String?) -> SFNTFont? {
        guard faceOffset >= 0, faceOffset + 12 <= bytes.count else { return nil }
        let ver = u32BE(bytes, faceOffset)
        guard ver == 0x0001_0000 || ver == 0x7472_7565 else { return nil }
        let numTables = Int(u16BE(bytes, faceOffset + 4))
        guard numTables > 0, numTables <= 128, faceOffset + 12 + numTables * 16 <= bytes.count else { return nil }

        var dir = [UInt32: (off: Int, len: Int)]()
        for idx in 0..<numTables {
            let rec = faceOffset + 12 + idx * 16
            let (tTag, tOff, tLen) = (u32BE(bytes, rec), Int(u32BE(bytes, rec + 8)), Int(u32BE(bytes, rec + 12)))
            let (end, ov) = tOff.addingReportingOverflow(tLen)
            if !ov && tOff >= 0 && end <= bytes.count { dir[tTag] = (tOff, tLen) }
        }

        guard let head = dir[0x6865_6164], head.len >= 54,
              let hhea = dir[0x6868_6561], hhea.len >= 36,
              let maxp = dir[0x6D61_7870], maxp.len >= 6,
              let hmtx = dir[0x686D_7478], hmtx.len >= 4,
              let loca = dir[0x6C6F_6361], let glyf = dir[0x676C_7966],
              let cmap = dir[0x636D_6170], cmap.len >= 4 else { return nil }

        let (upem, macStyle, locFmt) = (Int(u16BE(bytes, head.off + 18)), u16BE(bytes, head.off + 44), Int(i16BE(bytes, head.off + 50)))
        let (asc, desc, nHMetrics) = (Int(i16BE(bytes, hhea.off + 4)), Int(i16BE(bytes, hhea.off + 6)), Int(u16BE(bytes, hhea.off + 34)))
        let nGlyphs = Int(u16BE(bytes, maxp.off + 4))
        guard upem >= 16, locFmt == 0 || locFmt == 1, nHMetrics >= 1, nGlyphs >= 1,
              loca.len >= (nGlyphs + 1) * (locFmt == 0 ? 2 : 4) else { return nil }

        let (fmt12, fmt4) = findCmapSubtables(bytes: bytes, cmapOff: cmap.off, cmapLen: cmap.len)
        guard fmt12 != nil || fmt4 != nil else { return nil }

        var (parsedFamily, subfamily) = (aliasOverride ?? "", "")
        if let nameTbl = dir[0x6E61_6D65] {
            let (fam, sub) = extractNames(bytes: bytes, off: nameTbl.off, len: nameTbl.len)
            if parsedFamily.isEmpty { parsedFamily = fam }
            subfamily = sub.lowercased()
        }
        if parsedFamily.isEmpty { parsedFamily = "Sans" }

        return SFNTFont(
            bytes: bytes, familyName: parsedFamily,
            isBoldFace: (macStyle & 0x01) != 0 || subfamily.contains("bold"),
            isItalicFace: (macStyle & 0x02) != 0 || subfamily.contains("italic") || subfamily.contains("oblique"),
            unitsPerEm: upem, ascent: asc > 0 ? asc : Int(Double(upem) * 0.8), descent: desc,
            numGlyphs: nGlyphs, numHMetrics: nHMetrics, indexToLocFormat: locFmt,
            hmtxOffset: hmtx.off, hmtxLength: hmtx.len, locaOffset: loca.off, locaLength: loca.len,
            glyfOffset: glyf.off, glyfLength: glyf.len, cmapFormat12Offset: fmt12, cmapFormat4Offset: fmt4
        )
    }

    func ascentPoints(forSize fontSize: Double) -> Double { Double(ascent) * fontSize / Double(unitsPerEm) }

    func advanceWidth(for glyphID: Int) -> Int {
        let pos = hmtxOffset + min(max(0, glyphID), numHMetrics - 1) * 4
        guard pos + 2 <= hmtxOffset + hmtxLength else { return unitsPerEm / 2 }
        return Int(Self.u16BE(bytes, pos))
    }

    func glyphID(for scalar: UInt32) -> Int? {
        if let off12 = cmapFormat12Offset, let gid = lookupFormat12(scalar: scalar, subOff: off12), gid < numGlyphs { return gid }
        if scalar <= 0xFFFF, let off4 = cmapFormat4Offset,
           let gid = lookupFormat4(code: Int(scalar), subOff: off4), gid < numGlyphs { return gid }
        return nil
    }

    func outlineSegments(for glyphID: Int) -> [CanvasPathSegment]? {
        var segs = [CanvasPathSegment]()
        extractGlyph(glyphID: glyphID, transform: .identity, depth: 0, into: &segs)
        return segs.isEmpty ? nil : segs
    }

    private static func findCmapSubtables(bytes: [UInt8], cmapOff: Int, cmapLen: Int) -> (Int?, Int?) {
        let count = Int(u16BE(bytes, cmapOff + 2))
        guard count > 0, count <= 64, 4 + count * 8 <= cmapLen else { return (nil, nil) }
        var (best12, best4): (Int?, Int?) = (nil, nil)
        let cmapEnd = cmapOff + cmapLen
        for idx in 0..<count {
            let rec = cmapOff + 4 + idx * 8
            let (plat, enc, rel) = (u16BE(bytes, rec), u16BE(bytes, rec + 2), Int(u32BE(bytes, rec + 4)))
            let sub = cmapOff + rel
            guard plat == 0 || plat == 3, rel >= 0, sub + 16 <= cmapEnd else { continue }
            let fmt = u16BE(bytes, sub)
            if fmt == 12 && (best12 == nil || (plat == 3 && enc == 10)) { best12 = sub }
            if fmt == 4 && (best4 == nil || (plat == 3 && enc == 1)) { best4 = sub }
        }
        return (best12, best4)
    }

    private func lookupFormat12(scalar: UInt32, subOff: Int) -> Int? {
        let nGroups = Int(Self.u32BE(bytes, subOff + 12))
        guard nGroups > 0, subOff + 16 + nGroups * 12 <= bytes.count else { return nil }
        var (lo, hi) = (0, nGroups - 1)
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let gOff = subOff + 16 + mid * 12
            let (startC, endC) = (Self.u32BE(bytes, gOff), Self.u32BE(bytes, gOff + 4))
            if scalar < startC {
                hi = mid - 1
            } else if scalar > endC {
                lo = mid + 1
            } else {
                return Int(Self.u32BE(bytes, gOff + 8) &+ (scalar - startC))
            }
        }
        return nil
    }

    private func lookupFormat4(code: Int, subOff: Int) -> Int? {
        let segCountX2 = Int(Self.u16BE(bytes, subOff + 6))
        let segCount = segCountX2 / 2
        let endBase = subOff + 14
        let startBase = endBase + segCountX2 + 2
        let deltaBase = startBase + segCountX2
        let rangeBase = deltaBase + segCountX2
        guard segCount > 0, rangeBase + segCountX2 <= bytes.count else { return nil }

        var (lo, hi) = (0, segCount - 1)
        while lo <= hi {
            let mid = (lo + hi) >> 1
            if code > Int(Self.u16BE(bytes, endBase + mid * 2)) {
                lo = mid + 1
            } else {
                let startC = Int(Self.u16BE(bytes, startBase + mid * 2))
                if code < startC {
                    if mid == 0 { return nil }
                    hi = mid - 1
                } else {
                    let delta = Int(Self.i16BE(bytes, deltaBase + mid * 2))
                    let rLoc = rangeBase + mid * 2
                    let rOff = Int(Self.u16BE(bytes, rLoc))
                    if rOff == 0 { return (code + delta) & 0xFFFF }
                    let gOff = rLoc + rOff + (code - startC) * 2
                    guard gOff >= 0, gOff + 2 <= bytes.count else { return nil }
                    let raw = Int(Self.u16BE(bytes, gOff))
                    return raw == 0 ? 0 : ((raw + delta) & 0xFFFF)
                }
            }
        }
        return nil
    }

    private func glyphSliceRange(for glyphID: Int) -> (start: Int, end: Int)? {
        guard glyphID >= 0, glyphID < numGlyphs else { return nil }
        let (off0, off1): (Int, Int)
        if indexToLocFormat == 0 {
            let pos = locaOffset + glyphID * 2
            guard pos + 4 <= locaOffset + locaLength else { return nil }
            (off0, off1) = (Int(Self.u16BE(bytes, pos)) * 2, Int(Self.u16BE(bytes, pos + 2)) * 2)
        } else {
            let pos = locaOffset + glyphID * 4
            guard pos + 8 <= locaOffset + locaLength else { return nil }
            (off0, off1) = (Int(Self.u32BE(bytes, pos)), Int(Self.u32BE(bytes, pos + 4)))
        }
        guard off0 <= off1, off1 <= glyfLength else { return nil }
        return (glyfOffset + off0, glyfOffset + off1)
    }

    private func extractGlyph(glyphID: Int, transform: CanvasAffineTransform, depth: Int, into out: inout [CanvasPathSegment]) {
        guard depth <= 16, let slice = glyphSliceRange(for: glyphID), slice.end - slice.start >= 10 else { return }
        let nContours = Int(Self.i16BE(bytes, slice.start))
        if nContours > 0 {
            extractSimpleGlyph(start: slice.start, end: slice.end, contourCount: nContours, transform: transform, into: &out)
        } else if nContours < 0 {
            extractCompoundGlyph(start: slice.start, end: slice.end, transform: transform, depth: depth, into: &out)
        }
    }

    private func extractSimpleGlyph(
        start: Int, end: Int, contourCount: Int, transform: CanvasAffineTransform, into out: inout [CanvasPathSegment]
    ) {
        let endPtsBase = start + 10
        guard endPtsBase + contourCount * 2 + 2 <= end else { return }
        let endPts = (0..<contourCount).map { Int(Self.u16BE(bytes, endPtsBase + $0 * 2)) }
        guard let lastPt = endPts.last, lastPt >= 0, lastPt < 16_384 else { return }
        let totalPts = lastPt + 1
        let insnLenOff = endPtsBase + contourCount * 2
        var cursor = insnLenOff + 2 + Int(Self.u16BE(bytes, insnLenOff))
        guard cursor <= end else { return }

        var flags = [UInt8]()
        flags.reserveCapacity(totalPts)
        while flags.count < totalPts && cursor < end {
            let flg = bytes[cursor]
            cursor += 1
            flags.append(flg)
            if (flg & 0x08) != 0 {
                guard cursor < end else { return }
                let rep = Int(bytes[cursor])
                cursor += 1
                for _ in 0..<min(rep, totalPts - flags.count) { flags.append(flg) }
            }
        }
        guard flags.count == totalPts,
              let xs = decodeCoords(totalPts: totalPts, flags: flags, shortBit: 0x02, sameBit: 0x10, cursor: &cursor, end: end),
              let ys = decodeCoords(totalPts: totalPts, flags: flags, shortBit: 0x04, sameBit: 0x20, cursor: &cursor, end: end) else {
            return
        }
        var cStart = 0
        for cEnd in endPts {
            guard cEnd >= cStart, cEnd < totalPts else { break }
            if cEnd - cStart + 1 >= 2 {
                emitQuadraticContour(startIdx: cStart, count: cEnd - cStart + 1, xs: xs, ys: ys, flags: flags, transform: transform, into: &out)
            }
            cStart = cEnd + 1
        }
    }

    private func decodeCoords(
        totalPts: Int, flags: [UInt8], shortBit: UInt8, sameBit: UInt8, cursor: inout Int, end: Int
    ) -> [Int]? {
        var coords = [Int](repeating: 0, count: totalPts)
        var cur = 0
        for idx in 0..<totalPts {
            let flg = flags[idx]
            if (flg & shortBit) != 0 {
                guard cursor < end else { return nil }
                let delta = Int(bytes[cursor])
                cursor += 1
                cur += (flg & sameBit) != 0 ? delta : -delta
            } else if (flg & sameBit) == 0 {
                guard cursor + 2 <= end else { return nil }
                cur += Int(Self.i16BE(bytes, cursor))
                cursor += 2
            }
            coords[idx] = cur
        }
        return coords
    }

    private func emitQuadraticContour(
        startIdx: Int, count: Int, xs: [Int], ys: [Int], flags: [UInt8],
        transform: CanvasAffineTransform, into out: inout [CanvasPathSegment]
    ) {
        @inline(__always)
        func ptAt(_ localIdx: Int) -> (pt: CanvasPoint, onCurve: Bool) {
            let gIdx = startIdx + localIdx
            return (transform.applying(to: CanvasPoint(x: Double(xs[gIdx]), y: Double(ys[gIdx]))), (flags[gIdx] & 0x01) != 0)
        }
        let (first, last) = (ptAt(0), ptAt(count - 1))
        let (startPt, loopStart, loopEnd): (CanvasPoint, Int, Int)
        if first.onCurve {
            (startPt, loopStart, loopEnd) = (first.pt, 1, count)
        } else if last.onCurve {
            (startPt, loopStart, loopEnd) = (last.pt, 0, count - 1)
        } else {
            (startPt, loopStart, loopEnd) = (
                CanvasPoint(x: (last.pt.x + first.pt.x) * 0.5, y: (last.pt.y + first.pt.y) * 0.5), 0, count
            )
        }

        out.append(.moveTo(x: startPt.x, y: startPt.y))
        var pendingCtrl: CanvasPoint?
        for idx in loopStart..<loopEnd {
            let item = ptAt(idx)
            if item.onCurve {
                if let ctrl = pendingCtrl {
                    out.append(.quadTo(cx: ctrl.x, cy: ctrl.y, x: item.pt.x, y: item.pt.y))
                    pendingCtrl = nil
                } else {
                    out.append(.lineTo(x: item.pt.x, y: item.pt.y))
                }
            } else if let ctrl = pendingCtrl {
                out.append(.quadTo(cx: ctrl.x, cy: ctrl.y, x: (ctrl.x + item.pt.x) * 0.5, y: (ctrl.y + item.pt.y) * 0.5))
                pendingCtrl = item.pt
            } else {
                pendingCtrl = item.pt
            }
        }
        if let ctrl = pendingCtrl { out.append(.quadTo(cx: ctrl.x, cy: ctrl.y, x: startPt.x, y: startPt.y)) }
        out.append(.close)
    }

    private func extractCompoundGlyph(
        start: Int, end: Int, transform: CanvasAffineTransform, depth: Int, into out: inout [CanvasPathSegment]
    ) {
        var cursor = start + 10
        var more = true
        while more && cursor + 4 <= end {
            let (flags, compGid) = (Self.u16BE(bytes, cursor), Int(Self.u16BE(bytes, cursor + 2)))
            cursor += 4
            var (dx, dy) = (0.0, 0.0)
            if (flags & 0x0001) != 0 {
                guard cursor + 4 <= end else { return }
                if (flags & 0x0002) != 0 { (dx, dy) = (Double(Self.i16BE(bytes, cursor)), Double(Self.i16BE(bytes, cursor + 2))) }
                cursor += 4
            } else {
                guard cursor + 2 <= end else { return }
                if (flags & 0x0002) != 0 {
                    (dx, dy) = (Double(Int8(bitPattern: bytes[cursor])), Double(Int8(bitPattern: bytes[cursor + 1])))
                }
                cursor += 2
            }

            var (mA, mB, mC, mD) = (1.0, 0.0, 0.0, 1.0)
            if (flags & 0x0008) != 0 {
                guard cursor + 2 <= end else { return }
                let scl = Double(Self.i16BE(bytes, cursor)) / 16_384.0
                (mA, mD) = (scl, scl)
                cursor += 2
            } else if (flags & 0x0040) != 0 {
                guard cursor + 4 <= end else { return }
                (mA, mD) = (Double(Self.i16BE(bytes, cursor)) / 16_384.0, Double(Self.i16BE(bytes, cursor + 2)) / 16_384.0)
                cursor += 4
            } else if (flags & 0x0080) != 0 {
                guard cursor + 8 <= end else { return }
                mA = Double(Self.i16BE(bytes, cursor)) / 16_384.0
                mB = Double(Self.i16BE(bytes, cursor + 2)) / 16_384.0
                mC = Double(Self.i16BE(bytes, cursor + 4)) / 16_384.0
                mD = Double(Self.i16BE(bytes, cursor + 6)) / 16_384.0
                cursor += 8
            }
            let compXf = transform.concatenating(CanvasAffineTransform(a: mA, b: mB, c: mC, d: mD, tx: dx, ty: dy))
            extractGlyph(glyphID: compGid, transform: compXf, depth: depth + 1, into: &out)
            more = (flags & 0x0020) != 0
        }
    }

    private static func extractNames(bytes: [UInt8], off: Int, len: Int) -> (String, String) {
        guard len >= 6 else { return ("", "") }
        let (count, strBase, tableEnd) = (Int(u16BE(bytes, off + 2)), off + Int(u16BE(bytes, off + 4)), off + len)
        guard count > 0, count <= 256, off + 6 + count * 12 <= tableEnd, strBase <= tableEnd else { return ("", "") }
        var (family, subfamily) = ("", "")
        for idx in 0..<count {
            let rec = off + 6 + idx * 12
            let (plat, nameId) = (u16BE(bytes, rec), u16BE(bytes, rec + 6))
            let (sLen, sStart) = (Int(u16BE(bytes, rec + 8)), strBase + Int(u16BE(bytes, rec + 10)))
            let wantedName = nameId == 1 || nameId == 2 || nameId == 16
            guard sLen > 0, sStart >= off, sStart + sLen <= tableEnd, wantedName else { continue }
            let decoded: String
            if plat == 0 || plat == 3 {
                decoded = String(decoding: (0..<(sLen / 2)).map { u16BE(bytes, sStart + $0 * 2) }, as: UTF16.self)
            } else if plat == 1 {
                decoded = String(decoding: bytes[sStart..<(sStart + sLen)], as: UTF8.self)
            } else {
                continue
            }
            if (nameId == 16 || (nameId == 1 && family.isEmpty)) && !decoded.isEmpty {
                family = decoded
            } else if nameId == 2 && subfamily.isEmpty && !decoded.isEmpty {
                subfamily = decoded
            }
        }
        return (family, subfamily)
    }

    @inline(__always)
    private static func u16BE(_ buf: [UInt8], _ off: Int) -> UInt16 { (UInt16(buf[off]) << 8) | UInt16(buf[off + 1]) }

    @inline(__always)
    private static func i16BE(_ buf: [UInt8], _ off: Int) -> Int16 { Int16(bitPattern: u16BE(buf, off)) }

    @inline(__always)
    private static func u32BE(_ buf: [UInt8], _ off: Int) -> UInt32 {
        (UInt32(buf[off]) << 24) | (UInt32(buf[off + 1]) << 16) | (UInt32(buf[off + 2]) << 8) | UInt32(buf[off + 3])
    }
}

private final class SFNTFontRegistry: @unchecked Sendable {
    static let shared = SFNTFontRegistry()

    private let lock = NSLock()
    private var didScanSystem = false
    private var registeredFonts: [SFNTFont] = []
    private var systemFontPaths: [(key: String, path: String)] = []
    private var loadedSystemCache: [String: [SFNTFont]] = [:]

    private init() {}

    func registerFontData(_ data: Data, familyAlias: String?) -> Bool {
        let faces = SFNTFont.parseAllFaces(from: data, aliasOverride: familyAlias)
        guard !faces.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        registeredFonts.insert(contentsOf: faces, at: 0)
        return true
    }

    func resolveFont(family: String?, bold: Bool, italic: Bool) -> SFNTFont? {
        lock.lock()
        defer { lock.unlock() }
        ensureScannedLocked()

        let target = normalizeKey(family ?? "sans")
        if let regMatch = pickBestFace(in: registeredFonts, targetKey: target, bold: bold, italic: italic, strict: true) {
            return regMatch
        }
        for key in candidateSearchKeys(for: target) {
            var pool = [SFNTFont]()
            for entry in systemFontPaths where entry.key.contains(key) {
                pool.append(contentsOf: loadFacesLocked(at: entry.path))
                if pool.count >= 16 { break }
            }
            if let best = pickBestFace(in: pool, targetKey: key, bold: bold, italic: italic, strict: false) { return best }
        }
        if let regAny = pickBestFace(in: registeredFonts, targetKey: "", bold: bold, italic: italic, strict: false) { return regAny }
        for entry in systemFontPaths.prefix(12) {
            if let best = pickBestFace(in: loadFacesLocked(at: entry.path), targetKey: "", bold: bold, italic: italic, strict: false) {
                return best
            }
        }
        return nil
    }

    func resolveGlyph(primary: SFNTFont?, scalar: UInt32, bold: Bool, italic: Bool) -> (font: SFNTFont, glyphID: Int)? {
        if let font = primary, let gid = font.glyphID(for: scalar), gid != 0 { return (font, gid) }
        lock.lock()
        defer { lock.unlock() }
        ensureScannedLocked()

        for font in registeredFonts {
            if let gid = font.glyphID(for: scalar), gid != 0 { return (font, gid) }
        }
        let fallbackKeys = scalar >= 0x2E80
            ? ["notosanscjk", "hiraginosans", "droidsansfallback", "yugothic", "msgothic", "meiryo", "arialunicode"]
            : ["liberationsans", "dejavusans", "arial", "helvetica", "notosans", "droidsansfallback"]
        for key in fallbackKeys {
            for entry in systemFontPaths where entry.key.contains(key) {
                if let match = pickGlyphFace(in: loadFacesLocked(at: entry.path), scalar: scalar, bold: bold, italic: italic) {
                    return match
                }
            }
        }
        return nil
    }

    private func pickGlyphFace(in faces: [SFNTFont], scalar: UInt32, bold: Bool, italic: Bool) -> (SFNTFont, Int)? {
        var best: (SFNTFont, Int)?
        var bestScore = -1
        for face in faces {
            guard let gid = face.glyphID(for: scalar), gid != 0 else { continue }
            let score = (face.isBoldFace == bold ? 2 : 0) + (face.isItalicFace == italic ? 1 : 0)
            if score > bestScore {
                bestScore = score
                best = (face, gid)
            }
        }
        return best
    }

    private func ensureScannedLocked() {
        guard !didScanSystem else { return }
        didScanSystem = true
        let roots = [
            "/System/Library/Fonts", "/System/Library/Fonts/Supplemental", "/Library/Fonts",
            "/usr/share/fonts", "/usr/local/share/fonts", "C:\\Windows\\Fonts"
        ]
        let fm = FileManager.default
        for root in roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue,
                  let enumerator = fm.enumerator(atPath: root) else { continue }
            var scanned = 0
            while let rel = enumerator.nextObject() as? String {
                scanned += 1
                if scanned > 2_000 { break }
                let lower = rel.lowercased()
                guard lower.hasSuffix(".ttf") || lower.hasSuffix(".ttc") else { continue }
                let full = (root as NSString).appendingPathComponent(rel)
                let baseName = ((rel as NSString).lastPathComponent as NSString).deletingPathExtension
                systemFontPaths.append((normalizeKey(baseName), full))
            }
        }
    }

    private func loadFacesLocked(at path: String) -> [SFNTFont] {
        if let cached = loadedSystemCache[path] { return cached }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            loadedSystemCache[path] = []
            return []
        }
        let faces = SFNTFont.parseAllFaces(from: data)
        if loadedSystemCache.count < 48 { loadedSystemCache[path] = faces }
        return faces
    }

    private func pickBestFace(
        in pool: [SFNTFont], targetKey: String, bold: Bool, italic: Bool, strict: Bool
    ) -> SFNTFont? {
        var best: SFNTFont?
        var bestScore = -1_000
        for face in pool {
            let fKey = normalizeKey(face.familyName)
            let matches = !targetKey.isEmpty && (fKey == targetKey || fKey.contains(targetKey) || targetKey.contains(fKey))
            if strict && !matches { continue }
            let score = (matches ? 50 : 0) + (face.isBoldFace == bold ? 20 : 0) + (face.isItalicFace == italic ? 15 : 0)
            if score > bestScore {
                bestScore = score
                best = face
            }
        }
        return best
    }

    private func normalizeKey(_ name: String) -> String {
        var out = ""
        for ch in name.lowercased() where ch.isLetter || ch.isNumber { out.append(ch) }
        return out
    }

    private func candidateSearchKeys(for key: String) -> [String] {
        var keys = [String]()
        if !key.isEmpty { keys.append(key) }
        if key.contains("mono") || key.contains("courier") || key.contains("consolas") || key.contains("menlo") {
            keys.append(contentsOf: ["liberationmono", "dejavusansmono", "couriern", "courier", "menlo"])
        } else if key.contains("serif") || key.contains("times") || key.contains("georgia") || key.contains("mincho") {
            keys.append(contentsOf: ["liberationserif", "dejavuserif", "times", "georgia"])
        } else if key.contains("gothic") || key.contains("hiragino") || key.contains("meiryo")
            || key.contains("yu") || key.contains("cjk") || key.contains("noto") {
            keys.append(contentsOf: ["notosanscjk", "hiraginosans", "droidsansfallback", "meiryo", "arialunicode"])
        }
        keys.append(contentsOf: [
            "calibri", "aptos", "arial", "helvetica", "segoeui", "liberationsans", "dejavusans", "notosans", "droidsans"
        ])
        return keys
    }
}

private enum MicroBitmapFont {
    private static let ascii8x16: [(UInt64, UInt64)] = unpackGlyphHex([
        "000000000000000000000000000000000000001818181818181800180000000000002C242424000000000000000000000000001224FF2424FE48484800000000",
        "0000183C7E58783C1E1ADA7C18000000000000E2B6B4E81816296946000000000000003C24243872D6CCCC7F0000000000001818181800000000000000000000",
        "00000C18103030303030303010180C000000301818080C0C0C0C0C08181830000000183C38182C000000000000000000000000001818187E1818180000000000",
        "0000000000000000000030302020000000000000000000003C0000000000000000000000000000000000181800000000000006040C0818103020604000000000",
        "0000003C6646425A4246663C0000000000000018780808080808087E000000000000003C6606060C1830607E000000000000003C6606061C0602663C00000000",
        "0000000C1C14246444FE0404000000000000007E60607C660202663C000000000000003C66607C664262663C000000000000007E06040C081810103000000000",
        "0000003C6646663C6642663C000000000000003C664646663E06643C000000000000000000181800000018180000000000000000001818000000181030200000",
        "00000000021C7040701C0200000000000000000000007E00007E0000000000000000000040700E060E704000000000000000003C6646060C1810001000000000",
        "00003C6242DFA5A5EFEEFE40663C000000000018182C24647E42C2C3000000000000007C4646467C4642467C000000000000003C664240404042661C00000000",
        "0000007C4E46424242464E7C000000000000007E4040407E4040407E000000000000007E6060607E60606060000000000000003C6640404E4262663C00000000",
        "000000464646467E46464646000000000000007E181818181818187E000000000000001C0404040404646C3800000000000000464C4878786844464300000000",
        "00000060606060606060607E0000000000000066666E7A5A5A42424200000000000000666676565E4E4E4E46000000000000003C664642C24246663C00000000",
        "0000007C4642467C40404040000000000000003C664642C24246663C080E00000000007C4642467C4C4C4642000000000000003C6640703C0602467C00000000",
        "000000FF18181818181818180000000000000046464646464646663C00000000000000C3C2466664243C18180000000000000083C3DBDADA7A6E666600000000",
        "00000042663C18183C2466C200000000000000C246642C3818181818000000000000007E060C0818306040FF0000000000003C30303030303030303030303C00",
        "0000406020301018080C0406000000000000380808080808080808080808380000000018382C2466420000000000000000000000000000000000000000FF0000",
        "0000100800000000000000000000000000000000003C64067E664E7F0000000000006060607C66666266667C0000000000000000003C66404040663C00000000",
        "00000606063E66464646663E0000000000000000003C66467E40663C0000000000001E10307E3030303030300000000000000000003E66464646663E06663C00",
        "00006060607C6666666666660000000000001800007818181818187E0000000000000C00007C0C0C0C0C0C0C081878000000606060666C787868646600000000",
        "00007818181818181818187E000000000000000000FEDADADADADADA0000000000000000007C6666666666660000000000000000003C66464246663C00000000",
        "00000000007C66666266667C6060600000000000003E66464646663E0606060000000000006E3020202020200000000000000000003C66603C06663C00000000",
        "00000030307C30303030301E0000000000000000006666666666663E000000000000000000C24666242C3818000000000000000000C3C3DA5A7E666600000000",
        "0000000000662438183C2446000000000000000000C24666242C18181830600000000000007E04081830607E0000000000000E18101010307030101010180E00",
        "0000181818181818181818181818180000007018181818080E08181818187000000000000000721E0000000000000000"
    ])

    private static let symbol8x16: [UInt32: (UInt64, UInt64)] = [
        0x00A1: (0x0000_0000_0018_0018, 0x1818_1818_1818_0000), 0x00A2: (0x0000_0018_3C7E_5858, 0x587E_3C18_0000_0000),
        0x00A3: (0x0000_003C_2660_60FC, 0x6060_42FE_0000_0000), 0x00A5: (0x0000_00C2_662C_387E, 0x187E_1818_0000_0000),
        0x00A7: (0x0000_3C66_603C_6662, 0x3C1C_0666_3C00_0000), 0x00A9: (0x0000_3C66_FAA5_A1A1, 0xA5FA_663C_0000_0000),
        0x00AB: (0x0000_0000_0000_366C, 0x486C_3600_0000_0000), 0x00AE: (0x0000_3C66_FEA5_A5BD, 0xA9E6_663C_0000_0000),
        0x00B0: (0x0000_0018_2424_1800, 0x0000_0000_0000_0000), 0x00B1: (0x0000_0000_1818_187E, 0x1818_187E_0000_0000),
        0x00B6: (0x0000_007E_7474_7474, 0x1414_1414_1414_0000), 0x00B7: (0x0000_0000_0000_0018, 0x1800_0000_0000_0000),
        0x00BB: (0x0000_0000_0000_4C24, 0x3624_4C00_0000_0000), 0x00BF: (0x0000_0000_0008_0018, 0x1830_6042_663C_0000),
        0x00D7: (0x0000_0000_0066_3C18, 0x3C66_0000_0000_0000), 0x00DF: (0x0000_0038_6C6C_6878, 0x6C6C_6860_6000_0000),
        0x00F7: (0x0000_0000_1800_007E, 0x0000_1800_0000_0000), 0x2013: (0x0000_0000_0000_0000, 0x7E00_0000_0000_0000),
        0x2014: (0x0000_0000_0000_0000, 0xFF00_0000_0000_0000), 0x2018: (0x0000_0818_1800_0000, 0x0000_0000_0000_0000),
        0x2019: (0x0000_1818_1020_0000, 0x0000_0000_0000_0000), 0x201C: (0x0000_246C_6C00_0000, 0x0000_0000_0000_0000),
        0x201D: (0x0000_6C6C_2448_0000, 0x0000_0000_0000_0000), 0x2022: (0x0000_0000_0000_183C, 0x3C18_0000_0000_0000),
        0x2026: (0x0000_0000_0000_0000, 0x0000_00DB_DB00_0000), 0x20AC: (0x0000_001E_3260_FC60, 0xFC60_321E_0000_0000),
        0x2190: (0x0000_0000_1020_40FF, 0x4020_1000_0000_0000), 0x2191: (0x0000_0018_3C5A_1818, 0x1818_1818_0000_0000),
        0x2192: (0x0000_0000_0804_02FF, 0x0204_0800_0000_0000), 0x2193: (0x0000_0018_1818_1818, 0x185A_3C18_0000_0000)
    ]

    private static let latin1Base: [UInt8] = [
        0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x43, 0x45, 0x45, 0x45, 0x45, 0x49, 0x49, 0x49, 0x49,
        0x44, 0x4E, 0x4F, 0x4F, 0x4F, 0x4F, 0x4F, 0x00, 0x4F, 0x55, 0x55, 0x55, 0x55, 0x59, 0x50, 0x00,
        0x61, 0x61, 0x61, 0x61, 0x61, 0x61, 0x61, 0x63, 0x65, 0x65, 0x65, 0x65, 0x69, 0x69, 0x69, 0x69,
        0x64, 0x6E, 0x6F, 0x6F, 0x6F, 0x6F, 0x6F, 0x00, 0x6F, 0x75, 0x75, 0x75, 0x75, 0x79, 0x70, 0x79
    ]

    private static let latin1Accent: [UInt8] = [
        1, 2, 3, 4, 5, 6, 0, 7, 1, 2, 3, 5, 1, 2, 3, 5, 0, 4, 1, 2, 3, 4, 5, 0, 5, 1, 2, 3, 5, 2, 0, 0,
        1, 2, 3, 4, 5, 6, 0, 7, 1, 2, 3, 5, 1, 2, 3, 5, 0, 4, 1, 2, 3, 4, 5, 0, 5, 1, 2, 3, 5, 2, 0, 5
    ]

    private static let topAccents: [UInt64] = [
        0, 0x3018_0000_0000_0000, 0x1830_0000_0000_0000, 0x1824_0000_0000_0000,
        0x324C_0000_0000_0000, 0x2400_0000_0000_0000, 0x1818_0000_0000_0000, 0
    ]

    private static let miniHex3x5: [UInt16] = [
        0x7B6F, 0x2492, 0x73E7, 0x73CF, 0x5BC9, 0x79CF, 0x79EF, 0x7249,
        0x7BEF, 0x7BCF, 0x7BED, 0x6BEB, 0x7927, 0x6B6B, 0x79E7, 0x79E4
    ]

    private static func unpackGlyphHex(_ lines: [String]) -> [(UInt64, UInt64)] {
        var bytes = [UInt8]()
        for line in lines {
            let utf8 = Array(line.utf8)
            var idx = 0
            while idx + 1 < utf8.count {
                let hi = utf8[idx] >= 65 ? (utf8[idx] - 55) : (utf8[idx] - 48)
                let lo = utf8[idx + 1] >= 65 ? (utf8[idx + 1] - 55) : (utf8[idx + 1] - 48)
                bytes.append((hi << 4) | lo)
                idx += 2
            }
        }
        var out = [(UInt64, UInt64)]()
        out.reserveCapacity(bytes.count / 16)
        var off = 0
        while off + 16 <= bytes.count {
            var (hi64, lo64) = (UInt64(0), UInt64(0))
            for kIdx in 0..<8 {
                hi64 = (hi64 << 8) | UInt64(bytes[off + kIdx])
                lo64 = (lo64 << 8) | UInt64(bytes[off + 8 + kIdx])
            }
            out.append((hi64, lo64))
            off += 16
        }
        return out
    }

    static func advanceWidth(for scalar: UInt32, fontSize: Double, bold: Bool) -> Double {
        let isWide = scalar >= 0x1100 && symbol8x16[scalar] == nil
        return (isWide ? (fontSize * 0.95) : (fontSize * 0.60)) + (bold ? fontSize * 0.04 : 0.0)
    }

    static func appendGlyph(
        scalar: UInt32, originX: Double, baselineY: Double,
        fontSize: Double, bold: Bool, skewX: Double, into path: inout CanvasPath
    ) -> Double {
        if scalar == 0x20 || scalar == 0xA0 { return advanceWidth(for: 0x20, fontSize: fontSize, bold: bold) }
        if let mask = lookupMask(for: scalar) {
            let (cellW, cellH) = ((fontSize * 0.60) / 8.0, fontSize / 14.0)
            let topY = baselineY - 12.0 * cellH
            let extraW = bold ? cellW * 0.45 : 0.0

            for row in 0..<16 {
                let rowByte = row < 8
                    ? UInt8((mask.0 >> UInt64((7 - row) * 8)) & 0xFF)
                    : UInt8((mask.1 >> UInt64((15 - row) * 8)) & 0xFF)
                guard rowByte != 0 else { continue }
                var col = 0
                while col < 8 {
                    if (rowByte & (1 << UInt8(7 - col))) != 0 {
                        let startCol = col
                        while col < 8 && (rowByte & (1 << UInt8(7 - col))) != 0 { col += 1 }
                        let (y0, y1) = (topY + Double(row) * cellH, topY + Double(row) * cellH + cellH * 1.02)
                        let (h0, h1) = (baselineY - y0, baselineY - y1)
                        let (x0, x1) = (originX + Double(startCol) * cellW, originX + Double(col) * cellW + extraW)
                        path.move(to: CanvasPoint(x: x0 + h0 * skewX, y: y0))
                        path.addLine(to: CanvasPoint(x: x1 + h0 * skewX, y: y0))
                        path.addLine(to: CanvasPoint(x: x1 + h1 * skewX, y: y1))
                        path.addLine(to: CanvasPoint(x: x0 + h1 * skewX, y: y1))
                        path.closeSubpath()
                    } else {
                        col += 1
                    }
                }
            }
            return advanceWidth(for: scalar, fontSize: fontSize, bold: bold)
        }
        appendHexTofuBox(scalar: scalar, originX: originX, baselineY: baselineY, fontSize: fontSize, into: &path)
        return advanceWidth(for: scalar, fontSize: fontSize, bold: bold)
    }

    private static func lookupMask(for scalar: UInt32) -> (UInt64, UInt64)? {
        if scalar >= 0x20 && scalar <= 0x7E { return ascii8x16[Int(scalar - 0x20)] }
        if let sym = symbol8x16[scalar] { return sym }
        if scalar >= 0xC0 && scalar <= 0xFF {
            let idx = Int(scalar - 0xC0)
            let baseChar = latin1Base[idx]
            guard baseChar >= 0x20 else { return nil }
            let base = ascii8x16[Int(baseChar - 0x20)]
            let accIdx = Int(latin1Accent[idx])
            if accIdx == 7 { return (base.0, base.1 | 0x0000_0000_0018_1030) }
            let shift: UInt64 = baseChar >= 0x61 ? (baseChar == 0x69 ? 8 : 16) : 0
            return (base.0 | (topAccents[accIdx] >> shift), base.1)
        }
        return nil
    }

    private static func appendHexTofuBox(
        scalar: UInt32, originX: Double, baselineY: Double, fontSize: Double, into path: inout CanvasPath
    ) {
        let box = fontSize * 0.86
        let (x0, y0) = (originX + fontSize * 0.04, baselineY - box)
        let border = max(0.6, fontSize * 0.055)
        path.addRect(CanvasRect(x: x0, y: y0, width: box, height: box))

        let (ix0, iy0, ix1, iy1) = (x0 + border, y0 + border, x0 + box - border, y0 + box - border)
        if ix1 > ix0 && iy1 > iy0 {
            path.move(to: CanvasPoint(x: ix0, y: iy0))
            path.addLine(to: CanvasPoint(x: ix0, y: iy1))
            path.addLine(to: CanvasPoint(x: ix1, y: iy1))
            path.addLine(to: CanvasPoint(x: ix1, y: iy0))
            path.closeSubpath()
        }
        guard fontSize >= 8.0 else { return }
        let low16 = Int(scalar & 0xFFFF)
        let nibbles = [(low16 >> 12) & 0x0F, (low16 >> 8) & 0x0F, (low16 >> 4) & 0x0F, low16 & 0x0F]
        let (dotW, dotH) = ((box - border * 4.0) / 8.0, (box - border * 4.0) / 11.0)
        guard dotW > 0.25, dotH > 0.25 else { return }

        for idx in 0..<4 {
            let gx = x0 + border * 2.0 + Double((idx & 1) * 4) * dotW
            let gy = y0 + border * 2.0 + Double((idx >> 1) * 6) * dotH
            let bits = miniHex3x5[nibbles[idx]]
            for row in 0..<5 {
                for col in 0..<3 where (bits & (1 << UInt16(14 - (row * 3 + col)))) != 0 {
                    path.addRect(CanvasRect(
                        x: gx + Double(col) * dotW, y: gy + Double(row) * dotH, width: dotW * 0.95, height: dotH * 0.95
                    ))
                }
            }
        }
    }
}
