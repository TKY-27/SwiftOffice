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

struct CanvasFlattenedPolyline {
    var points: [CanvasPoint]
    var isClosed: Bool
    var dashPhase: Double = 0.0
}

// MARK: - Liang-Barsky Clipping

enum CanvasGuardBandClipper {
    struct Box {
        let minX: Double
        let minY: Double
        let maxX: Double
        let maxY: Double
    }

    static func computeUserGuardBox(
        scissor: PixelScissor,
        inverseTransform inv: CanvasAffineTransform,
        strokeWidth: Double,
        dash: [Double]
    ) -> Box {
        let corners = [
            inv.applying(to: CanvasPoint(x: Double(scissor.minX), y: Double(scissor.minY))),
            inv.applying(to: CanvasPoint(x: Double(scissor.maxX), y: Double(scissor.minY))),
            inv.applying(to: CanvasPoint(x: Double(scissor.maxX), y: Double(scissor.maxY))),
            inv.applying(to: CanvasPoint(x: Double(scissor.minX), y: Double(scissor.maxY)))
        ]
        var (x0, x1) = (corners[0].x, corners[0].x)
        var (y0, y1) = (corners[0].y, corners[0].y)
        for pt in corners.dropFirst() {
            x0 = min(x0, pt.x); x1 = max(x1, pt.x)
            y0 = min(y0, pt.y); y1 = max(y1, pt.y)
        }
        let dashSum = dash.filter { $0.isFinite && $0 > 0 }.reduce(0.0, +)
        let pad = max(128.0, strokeWidth * 6.0 + min(2_048.0, dashSum * 2.0))
        let cap = 1.0e7
        return Box(
            minX: max(-cap, x0 - pad),
            minY: max(-cap, y0 - pad),
            maxX: min(cap, x1 + pad),
            maxY: min(cap, y1 + pad)
        )
    }

    static func clip(
        polylines: [CanvasFlattenedPolyline],
        box: Box,
        dash: [Double],
        initialPhase: Double
    ) -> [CanvasFlattenedPolyline] {
        guard box.minX < box.maxX, box.minY < box.maxY else { return [] }
        var pattern = dash.filter { $0.isFinite && $0 > 0 }
        if (pattern.count & 1) == 1 { pattern.append(contentsOf: pattern) }
        let cycle = pattern.reduce(0.0, +)
        let basePhase = initialPhase.isFinite ? initialPhase : 0.0

        var out = [CanvasFlattenedPolyline]()
        for poly in polylines {
            if isEntirelyInside(poly.points, box: box) {
                var copy = poly
                copy.dashPhase = basePhase
                out.append(copy)
            } else {
                clipSinglePolyline(poly, box: box, cycle: cycle, initialPhase: basePhase, into: &out)
            }
        }
        return out
    }

    private static func isEntirelyInside(_ points: [CanvasPoint], box: Box) -> Bool {
        for pt in points {
            if !pt.x.isFinite || !pt.y.isFinite
                || pt.x < box.minX || pt.x > box.maxX
                || pt.y < box.minY || pt.y > box.maxY {
                return false
            }
        }
        return true
    }

    private static func clipSinglePolyline(
        _ poly: CanvasFlattenedPolyline,
        box: Box,
        cycle: Double,
        initialPhase: Double,
        into out: inout [CanvasFlattenedPolyline]
    ) {
        var pts = poly.points
        if poly.isClosed, let first = pts.first, pts.last != first { pts.append(first) }
        guard pts.count >= 2 else { return }

        @inline(__always)
        func advancePhase(_ phase: Double, by dist: Double) -> Double {
            guard cycle > 1e-6 else { return 0 }
            var rem = (phase + dist).truncatingRemainder(dividingBy: cycle)
            if rem < 0 { rem += cycle }
            return rem
        }

        var phase = advancePhase(initialPhase, by: 0)
        var current = [CanvasPoint]()
        var currentStartPhase = phase

        func flushCurrent() {
            if current.count >= 2 {
                out.append(CanvasFlattenedPolyline(points: current, isClosed: false, dashPhase: currentStartPhase))
            }
            current.removeAll(keepingCapacity: true)
        }

        for idx in 0..<(pts.count - 1) {
            let (p0, p1) = (pts[idx], pts[idx + 1])
            guard p0.x.isFinite, p0.y.isFinite, p1.x.isFinite, p1.y.isFinite else {
                flushCurrent()
                continue
            }
            let (dx, dy) = (p1.x - p0.x, p1.y - p0.y)
            let segLen = hypot(dx, dy)
            guard segLen.isFinite, segLen > 1e-9 else { continue }

            guard let (t0, t1) = liangBarsky(p0: p0, dx: dx, dy: dy, box: box) else {
                flushCurrent()
                phase = advancePhase(phase, by: segLen)
                continue
            }

            if t0 > 0 {
                flushCurrent()
                phase = advancePhase(phase, by: t0 * segLen)
            }
            let q0 = CanvasPoint(x: p0.x + t0 * dx, y: p0.y + t0 * dy)
            let q1 = CanvasPoint(x: p0.x + t1 * dx, y: p0.y + t1 * dy)
            if current.isEmpty {
                currentStartPhase = phase
                current.append(q0)
            }
            current.append(q1)
            phase = advancePhase(phase, by: (t1 - t0) * segLen)

            if t1 < 1.0 {
                flushCurrent()
                phase = advancePhase(phase, by: (1.0 - t1) * segLen)
            }
        }
        flushCurrent()
    }

    private static func liangBarsky(
        p0: CanvasPoint,
        dx: Double,
        dy: Double,
        box: Box
    ) -> (Double, Double)? {
        var (t0, t1) = (0.0, 1.0)
        let checks: [(p: Double, q: Double)] = [
            (-dx, p0.x - box.minX),
            (dx, box.maxX - p0.x),
            (-dy, p0.y - box.minY),
            (dy, box.maxY - p0.y)
        ]
        for item in checks {
            if abs(item.p) <= 1e-15 {
                if item.q < 0 { return nil }
            } else {
                let r = item.q / item.p
                if item.p < 0 {
                    if r > t1 { return nil }
                    if r > t0 { t0 = r }
                } else {
                    if r < t0 { return nil }
                    if r < t1 { t1 = r }
                }
            }
        }
        return t0 <= t1 ? (t0, t1) : nil
    }
}

// MARK: - Curves, Dashes, Strokes and Rasterizer

enum CanvasPathFlattener {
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

    static func flattenPolylines(path: CanvasPath, tolerance: Double) -> [CanvasFlattenedPolyline] {
        flattenInternal(path: path, transform: .identity, tolSq: max(1e-6, tolerance * tolerance))
    }

    private static func flattenInternal(
        path: CanvasPath,
        transform: CanvasAffineTransform,
        tolSq: Double
    ) -> [CanvasFlattenedPolyline] {
        var result = [CanvasFlattenedPolyline]()
        var current = [CanvasPoint]()
        var subStart = CanvasPoint.zero

        for seg in path.segments {
            appendFlattenedSegment(
                seg, transform: transform, tolSq: tolSq,
                subStart: &subStart, current: &current, result: &result
            )
        }
        if current.count >= 2 { result.append(CanvasFlattenedPolyline(points: current, isClosed: false)) }
        return result
    }

    private static func appendFlattenedSegment(
        _ seg: CanvasPathSegment,
        transform: CanvasAffineTransform,
        tolSq: Double,
        subStart: inout CanvasPoint,
        current: inout [CanvasPoint],
        result: inout [CanvasFlattenedPolyline]
    ) {
        switch seg {
        case let .moveTo(px, py):
            if current.count >= 2 { result.append(CanvasFlattenedPolyline(points: current, isClosed: false)) }
            current.removeAll(keepingCapacity: true)
            let pt = transform.applying(to: CanvasPoint(x: px, y: py))
            if pt.x.isFinite && pt.y.isFinite {
                subStart = pt
                current.append(pt)
            }
        case let .lineTo(px, py):
            let pt = transform.applying(to: CanvasPoint(x: px, y: py))
            guard pt.x.isFinite, pt.y.isFinite else { return }
            if current.isEmpty { subStart = pt }
            current.append(pt)
        case let .quadTo(cx, cy, px, py):
            let ctrl = transform.applying(to: CanvasPoint(x: cx, y: cy))
            let p1 = transform.applying(to: CanvasPoint(x: px, y: py))
            guard ctrl.x.isFinite, ctrl.y.isFinite, p1.x.isFinite, p1.y.isFinite else { return }
            let p0 = current.last ?? p1
            if current.isEmpty { subStart = p0; current.append(p0) }
            subdivideQuad(p0: p0, ctrl: ctrl, p1: p1, tolSq: tolSq, depth: 0, into: &current)
        case let .cubicTo(c1x, c1y, c2x, c2y, px, py):
            let c1 = transform.applying(to: CanvasPoint(x: c1x, y: c1y))
            let c2 = transform.applying(to: CanvasPoint(x: c2x, y: c2y))
            let p1 = transform.applying(to: CanvasPoint(x: px, y: py))
            guard c1.x.isFinite, c1.y.isFinite, c2.x.isFinite, c2.y.isFinite, p1.x.isFinite, p1.y.isFinite else { return }
            let p0 = current.last ?? p1
            if current.isEmpty { subStart = p0; current.append(p0) }
            subdivideCubic(p0: p0, c1: c1, c2: c2, p1: p1, tolSq: tolSq, depth: 0, into: &current)
        case .close:
            if current.count >= 2 { result.append(CanvasFlattenedPolyline(points: current, isClosed: true)) }
            current.removeAll(keepingCapacity: true)
            current.append(subStart)
        }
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

enum CanvasDashWalker {
    private static let maxDashPieces = 65_536

    static func apply(polylines: [CanvasFlattenedPolyline], dash: [Double]) -> [CanvasFlattenedPolyline] {
        var pattern = dash.filter { $0.isFinite && $0 >= 0.05 }
        guard !pattern.isEmpty else { return polylines }
        if (pattern.count & 1) == 1 { pattern.append(contentsOf: pattern) }
        let cycle = pattern.reduce(0.0, +)
        guard cycle > 1e-3 else { return polylines }

        var output = [CanvasFlattenedPolyline]()
        for poly in polylines {
            if output.count >= maxDashPieces { break }
            walkSinglePolyline(poly, pattern: pattern, cycle: cycle, into: &output)
        }
        return output
    }

    private static func walkSinglePolyline(
        _ poly: CanvasFlattenedPolyline,
        pattern: [Double],
        cycle: Double,
        into output: inout [CanvasFlattenedPolyline]
    ) {
        var startOff = poly.dashPhase.isFinite ? poly.dashPhase.truncatingRemainder(dividingBy: cycle) : 0.0
        if startOff < 0 { startOff += cycle }
        var (pIdx, rem, seek) = (0, pattern[0], startOff)
        while seek > rem && seek > 1e-9 {
            seek -= rem
            pIdx = (pIdx + 1) % pattern.count
            rem = pattern[pIdx]
        }
        rem -= seek

        var pts = poly.points
        if poly.isClosed, let first = pts.first, pts.last != first { pts.append(first) }
        guard pts.count >= 2 else { return }

        var isOn = (pIdx & 1) == 0
        var active = [CanvasPoint]()
        if isOn { active.append(pts[0]) }

        for seg in 0..<(pts.count - 1) {
            if output.count >= maxDashPieces { break }
            var cur = pts[seg]
            let dst = pts[seg + 1]
            var segLen = hypot(dst.x - cur.x, dst.y - cur.y)
            guard segLen > 1e-9 else { continue }
            let (ux, uy) = ((dst.x - cur.x) / segLen, (dst.y - cur.y) / segLen)

            while segLen > 1e-9 && output.count < maxDashPieces {
                if rem <= 1e-9 {
                    pIdx = (pIdx + 1) % pattern.count
                    rem = pattern[pIdx]
                    let nextOn = (pIdx & 1) == 0
                    if isOn && !nextOn {
                        if active.count >= 2 { output.append(CanvasFlattenedPolyline(points: active, isClosed: false)) }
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
        if active.count >= 2 && output.count < maxDashPieces {
            output.append(CanvasFlattenedPolyline(points: active, isClosed: false))
        }
    }
}

enum CanvasStrokeExpander {
    static func expand(polylines: [CanvasFlattenedPolyline], style: CanvasStrokeStyle) -> [[CanvasPoint]] {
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
            expandCleanPolyline(clean, isClosed: poly.isClosed, hw: hw, style: style, into: &contours)
        }
        return contours
    }

    private static func expandCleanPolyline(
        _ clean: [CanvasPoint],
        isClosed: Bool,
        hw: Double,
        style: CanvasStrokeStyle,
        into contours: inout [[CanvasPoint]]
    ) {
        let segCount = isClosed ? clean.count : (clean.count - 1)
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
                q0,
                CanvasPoint(x: p1.x + nx, y: p1.y + ny),
                CanvasPoint(x: p1.x - nx, y: p1.y - ny),
                CanvasPoint(x: p0.x - nx, y: p0.y - ny),
                q0
            ])
        }
        if isClosed {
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
            let outStart = CanvasPoint(x: -tangents[0].x, y: -tangents[0].y)
            appendCap(endpoint: clean[0], outward: outStart, hw: hw, cap: style.cap, into: &contours)
            appendCap(endpoint: clean[clean.count - 1], outward: tangents[segCount - 1], hw: hw, cap: style.cap, into: &contours)
        }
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

    private static func appendDegenerateDot(
        at ctr: CanvasPoint, hw: Double, cap: CanvasLineCap, into contours: inout [[CanvasPoint]]
    ) {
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
        let steps = clampedInt(radius * 3.0, min: 12, max: 48, fallback: 12)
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

enum CanvasAETRasterizer {
    private static let subSamples = 16
    private static let subScale = 16.0

    private struct Edge {
        var subEnd: Int
        var xPos: Double
        var dxPerSub: Double
        var dir: Int
    }

    static func rasterize(
        contours: [[CanvasPoint]],
        rule: CanvasFillRule,
        scissor: PixelScissor,
        emitRow: (_ py: Int, _ spanMinX: Int, _ coverages: [UInt8]) -> Void
    ) {
        guard !scissor.isEmpty, let bounds = clippedBounds(contours: contours, scissor: scissor) else { return }
        let (subMinY, subMaxY) = (bounds.rowMinY * subSamples, bounds.rowMaxY * subSamples)
        guard let buckets = buildEdgeBuckets(contours: contours, subMinY: subMinY, subMaxY: subMaxY) else { return }

        let spanWidth = bounds.spanMaxX - bounds.spanMinX
        // Per row: `coverage` holds direct partial-pixel area; `delta` holds signed full-pixel run
        // starts/ends that one prefix sum turns into coverage, so a span costs O(1) instead of O(width).
        var coverage = CoverageRow(width: spanWidth)
        var rowOut = [UInt8](repeating: 0, count: spanWidth)
        var active = [Edge]()

        for py in bounds.rowMinY..<bounds.rowMaxY {
            var rowHasCoverage = false

            for sub in 0..<subSamples {
                let subY = py * subSamples + sub
                let bIdx = subY - subMinY
                if !buckets[bIdx].isEmpty { active.append(contentsOf: buckets[bIdx]) }
                pruneAndSortEdges(&active, subY: subY)
                if active.count >= 2 && accumulateSubRow(
                    active: active, rule: rule, spanMinX: bounds.spanMinX, spanMaxX: bounds.spanMaxX, coverage: &coverage
                ) { rowHasCoverage = true }
                for idx in 0..<active.count { active[idx].xPos += active[idx].dxPerSub }
            }
            if rowHasCoverage {
                coverage.resolve(into: &rowOut)
                emitRow(py, bounds.spanMinX, rowOut)
            }
        }
    }

    /// One pixel row of 16x16 sub-sample coverage (0...256 per pixel).
    struct CoverageRow {
        private var partial: [Int32]
        private var delta: [Int32]

        init(width: Int) {
            partial = [Int32](repeating: 0, count: width)
            delta = [Int32](repeating: 0, count: width + 1)
        }

        @inline(__always)
        mutating func addPartial(at index: Int, area: Double) {
            partial[index] &+= Int32(area + 0.5)
        }

        /// Full 16-sample coverage for pixels `start..<end` of the current sub-row.
        @inline(__always)
        mutating func addFullRun(from start: Int, to end: Int) {
            delta[start] &+= 16
            delta[end] &-= 16
        }

        /// Writes 0...255 coverage for the row and resets the accumulators for the next one.
        mutating func resolve(into out: inout [UInt8]) {
            partial.withUnsafeMutableBufferPointer { (partialBuf: inout UnsafeMutableBufferPointer<Int32>) in
                delta.withUnsafeMutableBufferPointer { (deltaBuf: inout UnsafeMutableBufferPointer<Int32>) in
                    out.withUnsafeMutableBufferPointer { (outBuf: inout UnsafeMutableBufferPointer<UInt8>) in
                        var run: Int32 = 0
                        for idx in 0..<outBuf.count {
                            run &+= deltaBuf[idx]
                            let raw = Int(min(256, max(0, partialBuf[idx] &+ run)))
                            outBuf[idx] = raw == 0 ? 0 : UInt8((raw * 255 + 128) >> 8)
                            partialBuf[idx] = 0
                            deltaBuf[idx] = 0
                        }
                        deltaBuf[outBuf.count] = 0
                    }
                }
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
                minX = min(minX, pt.x); maxX = max(maxX, pt.x)
                minY = min(minY, pt.y); maxY = max(maxY, pt.y)
            }
        }
        guard minX < maxX, minY < maxY else { return nil }
        // A shape can reach far beyond what an Int holds.
        let sMinX = clampedInt(minX.rounded(.down), min: scissor.minX, max: scissor.maxX)
        let sMaxX = clampedInt(maxX.rounded(.up), min: scissor.minX, max: scissor.maxX)
        let rMinY = clampedInt(minY.rounded(.down), min: scissor.minY, max: scissor.maxY)
        let rMaxY = clampedInt(maxY.rounded(.up), min: scissor.minY, max: scissor.maxY)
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
                let sStart = clampedInt((top.y * subScale - 0.5).rounded(.up), min: subMinY, max: subMaxY)
                let sEnd = clampedInt((bot.y * subScale - 0.5).rounded(.up), min: subMinY, max: subMaxY)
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
        active: [Edge], rule: CanvasFillRule, spanMinX: Int, spanMaxX: Int, coverage: inout CoverageRow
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
                let (i0, i1) = (Int(xL.rounded(.down)), Int(xR.rounded(.down)))
                if i0 == i1 {
                    if i0 < spanMaxX { coverage.addPartial(at: i0 - spanMinX, area: (xR - xL) * 16.0) }
                } else {
                    coverage.addPartial(at: i0 - spanMinX, area: (Double(i0 + 1) - xL) * 16.0)
                    let fullEnd = min(spanMaxX, i1)
                    if i0 + 1 < fullEnd { coverage.addFullRun(from: i0 + 1 - spanMinX, to: fullEnd - spanMinX) }
                    if i1 < spanMaxX && (xR - Double(i1)) > 1e-6 {
                        coverage.addPartial(at: i1 - spanMinX, area: (xR - Double(i1)) * 16.0)
                    }
                }
            }
        }
        return hit
    }
}

// MARK: - Built-In 8x16 Font

enum CanvasMicroBitmapFont {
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
        scalar: UInt32,
        originX: Double,
        baselineY: Double,
        fontSize: Double,
        widthScale: Double,
        bold: Bool,
        skewX: Double,
        into path: inout CanvasPath
    ) {
        if scalar == 0x20 || scalar == 0xA0 { return }
        if let mask = lookupMask(for: scalar) {
            appendBitmapMask(
                mask, originX: originX, baselineY: baselineY,
                fontSize: fontSize, widthScale: widthScale, bold: bold, skewX: skewX, into: &path
            )
            return
        }
        appendHexTofuBox(scalar: scalar, originX: originX, baselineY: baselineY, fontSize: fontSize, into: &path)
    }

    private static func appendBitmapMask(
        _ mask: (UInt64, UInt64),
        originX: Double,
        baselineY: Double,
        fontSize: Double,
        widthScale: Double,
        bold: Bool,
        skewX: Double,
        into path: inout CanvasPath
    ) {
        let (cellW, cellH) = ((fontSize * 0.60 * widthScale) / 8.0, fontSize / 14.0)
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
        scalar: UInt32,
        originX: Double,
        baselineY: Double,
        fontSize: Double,
        into path: inout CanvasPath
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
                        x: gx + Double(col) * dotW,
                        y: gy + Double(row) * dotH,
                        width: dotW * 0.95,
                        height: dotH * 0.95
                    ))
                }
            }
        }
    }
}
