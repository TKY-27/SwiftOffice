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

// MARK: - Internal Preset Geometry Subpath Builders

extension DrawingMLPresetShape {
    static func appendClosedPolygon(to ops: inout [ResolvedPathOp], points: [ResolvedPoint]) {
        guard let first = points.first else { return }
        ops.append(.moveTo(first))
        for p in points.dropFirst() { ops.append(.lineTo(p)) }
        ops.append(.close)
    }

    static func polygonSubpath(
        _ points: [ResolvedPoint],
        fillMode: PathFillMode = .norm,
        stroke: Bool = true
    ) -> ResolvedSubpath {
        var ops: [ResolvedPathOp] = []
        ops.reserveCapacity(points.count + 1)
        appendClosedPolygon(to: &ops, points: points)
        return ResolvedSubpath(operations: ops, fillMode: fillMode, stroke: stroke)
    }

    static func mapSubpath(_ subpath: ResolvedSubpath, _ transform: (ResolvedPoint) -> ResolvedPoint) -> ResolvedSubpath {
        let mapped = subpath.operations.map { op -> ResolvedPathOp in
            switch op {
            case .moveTo(let p): return .moveTo(transform(p))
            case .lineTo(let p): return .lineTo(transform(p))
            case .quadTo(let c, let e): return .quadTo(control: transform(c), end: transform(e))
            case .cubicTo(let c1, let c2, let e):
                return .cubicTo(control1: transform(c1), control2: transform(c2), end: transform(e))
            case .close: return .close
            }
        }
        return ResolvedSubpath(
            operations: mapped, fillMode: subpath.fillMode, stroke: subpath.stroke, extrusionOk: subpath.extrusionOk
        )
    }

    static func roundedCornersRectSubpath(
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
                to: &ops, cx: w - rTR, cy: rTR, rx: rTR, ry: rTR,
                startPsi: -.pi * 0.5, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
            )
        }
        ops.append(.lineTo(ResolvedPoint(x: w, y: h - rBR)))
        if rBR > 0.0 {
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: w - rBR, cy: h - rBR, rx: rBR, ry: rBR,
                startPsi: 0.0, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
            )
        }
        ops.append(.lineTo(ResolvedPoint(x: rBL, y: h)))
        if rBL > 0.0 {
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: rBL, cy: h - rBL, rx: rBL, ry: rBL,
                startPsi: .pi * 0.5, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
            )
        }
        ops.append(.lineTo(ResolvedPoint(x: 0.0, y: rTL)))
        if rTL > 0.0 {
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: rTL, cy: rTL, rx: rTL, ry: rTL,
                startPsi: .pi, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
            )
        }
        ops.append(.close)
        return ResolvedSubpath(operations: ops, fillMode: fillMode, stroke: stroke)
    }

    static func regularPolygonSubpath(sides n: Int, w: Double, h: Double) -> ResolvedSubpath {
        guard n >= 3 else { return polygonSubpath([]) }
        var unitVertices: [(Double, Double)] = []
        unitVertices.reserveCapacity(n)
        var (minX, maxX) = (Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude)
        var (minY, maxY) = (Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude)
        let startAngle = (n % 2 == 1) ? (-.pi * 0.5) : (-.pi * 0.5 + .pi / Double(n))
        for k in 0..<n {
            let theta = startAngle + (2.0 * .pi * Double(k)) / Double(n)
            let (ux, uy) = (cos(theta), sin(theta))
            unitVertices.append((ux, uy))
            minX = min(minX, ux); maxX = max(maxX, ux)
            minY = min(minY, uy); maxY = max(maxY, uy)
        }
        let (spanX, spanY) = (max(1e-9, maxX - minX), max(1e-9, maxY - minY))
        return polygonSubpath(unitVertices.map { ux, uy in
            ResolvedPoint(x: ((ux - minX) / spanX) * w, y: ((uy - minY) / spanY) * h)
        })
    }

    static func starSubpath(points n: Int, w: Double, h: Double, adj: Double) -> ResolvedSubpath {
        guard n >= 3 else { return polygonSubpath([]) }
        let innerRatio = min(max(adj / 50_000.0, 0.0), 1.0)
        var (outerMinX, outerMaxX) = (Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude)
        var (outerMinY, outerMaxY) = (Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude)
        for k in 0..<n {
            let theta = -.pi * 0.5 + (2.0 * .pi * Double(k)) / Double(n)
            let (ux, uy) = (cos(theta), sin(theta))
            outerMinX = min(outerMinX, ux); outerMaxX = max(outerMaxX, ux)
            outerMinY = min(outerMinY, uy); outerMaxY = max(outerMaxY, uy)
        }
        let (spanX, spanY) = (max(1e-9, outerMaxX - outerMinX), max(1e-9, outerMaxY - outerMinY))
        let vertices = (0..<(n * 2)).map { idx -> ResolvedPoint in
            let theta = -.pi * 0.5 + (.pi * Double(idx)) / Double(n)
            let r = (idx % 2 == 0) ? 1.0 : innerRatio
            return ResolvedPoint(
                x: ((r * cos(theta) - outerMinX) / spanX) * w,
                y: ((r * sin(theta) - outerMinY) / spanY) * h
            )
        }
        return polygonSubpath(vertices)
    }

    static func donutSubpath(w: Double, h: Double, dr: Double) -> ResolvedSubpath {
        let (hc, vc) = (w * 0.5, h * 0.5)
        let (irx, iry) = (max(0.0, hc - dr), max(0.0, vc - dr))
        var ops: [ResolvedPathOp] = []
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: hc, cy: vc, rx: hc, ry: vc, startPsi: 0.0, deltaPsi: 2.0 * .pi, startAction: .moveTo
        )
        ops.append(.close)
        if irx > 0.0 && iry > 0.0 {
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: hc, cy: vc, rx: irx, ry: iry, startPsi: 0.0, deltaPsi: -2.0 * .pi, startAction: .moveTo
            )
            ops.append(.close)
        }
        return ResolvedSubpath(operations: ops)
    }

    static func heartSubpath(w: Double, h: Double, hc: Double) -> ResolvedSubpath {
        ResolvedSubpath(operations: [
            .moveTo(ResolvedPoint(x: hc, y: h * 0.25)),
            .cubicTo(
                control1: ResolvedPoint(x: hc, y: 0),
                control2: ResolvedPoint(x: w, y: 0),
                end: ResolvedPoint(x: w, y: h * 0.30)
            ),
            .cubicTo(
                control1: ResolvedPoint(x: w, y: h * 0.58),
                control2: ResolvedPoint(x: hc, y: h * 0.78),
                end: ResolvedPoint(x: hc, y: h)
            ),
            .cubicTo(
                control1: ResolvedPoint(x: hc, y: h * 0.78),
                control2: ResolvedPoint(x: 0, y: h * 0.58),
                end: ResolvedPoint(x: 0, y: h * 0.30)
            ),
            .cubicTo(
                control1: ResolvedPoint(x: 0, y: 0),
                control2: ResolvedPoint(x: hc, y: 0),
                end: ResolvedPoint(x: hc, y: h * 0.25)
            ),
            .close
        ])
    }

    static func lightningBoltSubpath(w: Double, h: Double) -> ResolvedSubpath {
        polygonSubpath([
            ResolvedPoint(x: w * 0.386, y: 0), ResolvedPoint(x: 0, y: h * 0.183),
            ResolvedPoint(x: w * 0.346, y: h * 0.395), ResolvedPoint(x: w * 0.228, y: h * 0.456),
            ResolvedPoint(x: w * 0.556, y: h * 0.654), ResolvedPoint(x: w * 0.455, y: h * 0.703),
            ResolvedPoint(x: w, y: h), ResolvedPoint(x: w * 0.678, y: h * 0.613),
            ResolvedPoint(x: w * 0.763, y: h * 0.569), ResolvedPoint(x: w * 0.502, y: h * 0.336),
            ResolvedPoint(x: w * 0.587, y: h * 0.299)
        ])
    }

    static func bevelSubpaths(w: Double, h: Double, thickness t: Double) -> [ResolvedSubpath] {
        let (x1, x2, y1, y2) = (t, w - t, t, h - t)
        let center = polygonSubpath([
            ResolvedPoint(x: x1, y: y1), ResolvedPoint(x: x2, y: y1),
            ResolvedPoint(x: x2, y: y2), ResolvedPoint(x: x1, y: y2)
        ], fillMode: .norm, stroke: false)
        let top = polygonSubpath([
            ResolvedPoint(x: 0, y: 0), ResolvedPoint(x: w, y: 0),
            ResolvedPoint(x: x2, y: y1), ResolvedPoint(x: x1, y: y1)
        ], fillMode: .lighten, stroke: false)
        let bot = polygonSubpath([
            ResolvedPoint(x: x1, y: y2), ResolvedPoint(x: x2, y: y2),
            ResolvedPoint(x: w, y: h), ResolvedPoint(x: 0, y: h)
        ], fillMode: .darken, stroke: false)
        let left = polygonSubpath([
            ResolvedPoint(x: 0, y: 0), ResolvedPoint(x: x1, y: y1),
            ResolvedPoint(x: x1, y: y2), ResolvedPoint(x: 0, y: h)
        ], fillMode: .lightenLess, stroke: false)
        let right = polygonSubpath([
            ResolvedPoint(x: w, y: 0), ResolvedPoint(x: w, y: h),
            ResolvedPoint(x: x2, y: y2), ResolvedPoint(x: x2, y: y1)
        ], fillMode: .darkenLess, stroke: false)
        var strokeOps: [ResolvedPathOp] = []
        appendClosedPolygon(to: &strokeOps, points: [
            ResolvedPoint(x: 0, y: 0), ResolvedPoint(x: w, y: 0),
            ResolvedPoint(x: w, y: h), ResolvedPoint(x: 0, y: h)
        ])
        appendClosedPolygon(to: &strokeOps, points: [
            ResolvedPoint(x: x1, y: y1), ResolvedPoint(x: x2, y: y1),
            ResolvedPoint(x: x2, y: y2), ResolvedPoint(x: x1, y: y2)
        ])
        strokeOps.append(contentsOf: [
            .moveTo(ResolvedPoint(x: 0, y: 0)), .lineTo(ResolvedPoint(x: x1, y: y1)),
            .moveTo(ResolvedPoint(x: w, y: 0)), .lineTo(ResolvedPoint(x: x2, y: y1)),
            .moveTo(ResolvedPoint(x: w, y: h)), .lineTo(ResolvedPoint(x: x2, y: y2)),
            .moveTo(ResolvedPoint(x: 0, y: h)), .lineTo(ResolvedPoint(x: x1, y: y2))
        ])
        return [center, top, bot, left, right, ResolvedSubpath(operations: strokeOps, fillMode: .none, stroke: true)]
    }

    static func cubeSubpaths(w: Double, h: Double, depth d: Double) -> [ResolvedSubpath] {
        let front = polygonSubpath([
            ResolvedPoint(x: 0, y: d), ResolvedPoint(x: w - d, y: d),
            ResolvedPoint(x: w - d, y: h), ResolvedPoint(x: 0, y: h)
        ], fillMode: .norm, stroke: false)
        let top = polygonSubpath([
            ResolvedPoint(x: 0, y: d), ResolvedPoint(x: d, y: 0),
            ResolvedPoint(x: w, y: 0), ResolvedPoint(x: w - d, y: d)
        ], fillMode: .lightenLess, stroke: false)
        let right = polygonSubpath([
            ResolvedPoint(x: w - d, y: d), ResolvedPoint(x: w, y: 0),
            ResolvedPoint(x: w, y: h - d), ResolvedPoint(x: w - d, y: h)
        ], fillMode: .darkenLess, stroke: false)
        var strokeOps: [ResolvedPathOp] = []
        appendClosedPolygon(to: &strokeOps, points: [
            ResolvedPoint(x: 0, y: d), ResolvedPoint(x: d, y: 0), ResolvedPoint(x: w, y: 0),
            ResolvedPoint(x: w, y: h - d), ResolvedPoint(x: w - d, y: h), ResolvedPoint(x: 0, y: h)
        ])
        strokeOps.append(contentsOf: [
            .moveTo(ResolvedPoint(x: 0, y: d)), .lineTo(ResolvedPoint(x: w - d, y: d)),
            .lineTo(ResolvedPoint(x: w, y: 0)),
            .moveTo(ResolvedPoint(x: w - d, y: d)), .lineTo(ResolvedPoint(x: w - d, y: h))
        ])
        return [front, top, right, ResolvedSubpath(operations: strokeOps, fillMode: .none, stroke: true)]
    }

    static func funnelSubpath(w: Double, h: Double) -> ResolvedSubpath {
        let hc = w * 0.5
        let ry = min(h * 0.14, w * 0.25)
        let spoutHalf = w * 0.11
        let yNeck = h * 0.62
        var ops: [ResolvedPathOp] = []
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: hc, cy: ry, rx: hc, ry: ry, startPsi: .pi, deltaPsi: 2.0 * .pi, startAction: .moveTo
        )
        ops.append(.close)
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: hc, cy: ry, rx: hc, ry: ry, startPsi: 0.0, deltaPsi: .pi, startAction: .moveTo
        )
        ops.append(contentsOf: [
            .lineTo(ResolvedPoint(x: hc - spoutHalf, y: yNeck)),
            .lineTo(ResolvedPoint(x: hc - spoutHalf, y: h)),
            .lineTo(ResolvedPoint(x: hc + spoutHalf, y: h)),
            .lineTo(ResolvedPoint(x: hc + spoutHalf, y: yNeck)),
            .lineTo(ResolvedPoint(x: w, y: ry)),
            .close
        ])
        return ResolvedSubpath(operations: ops)
    }

    static func gearSubpath(
        teeth n: Int,
        w: Double,
        h: Double,
        adjustValues: [String: Double]
    ) -> ResolvedSubpath {
        let (hc, vc) = (w * 0.5, h * 0.5)
        let a1 = clampedAdj(adjustValues, key: "adj1", default: 15_000, min: 2_000, max: 35_000)
        let a2 = clampedAdj(adjustValues, key: "adj2", default: 3_526, min: 500, max: 20_000)
        let rInner = max(0.35, 1.0 - 2.0 * (a1 / 100_000.0))
        let pitch = 2.0 * .pi / Double(n)
        let tipHalf = min(pitch * 0.22, max(pitch * 0.08, (a2 / 100_000.0) * .pi))
        let baseHalf = min(pitch * 0.34, tipHalf * 1.45)

        var ring: [ResolvedPoint] = []
        ring.reserveCapacity(n * 4)
        for idx in 0..<n {
            let center = -.pi * 0.5 + Double(idx) * pitch
            for (ang, r) in [
                (center - baseHalf, rInner), (center - tipHalf, 1.0),
                (center + tipHalf, 1.0), (center + baseHalf, rInner)
            ] {
                ring.append(ResolvedPoint(x: hc + hc * r * cos(ang), y: vc + vc * r * sin(ang)))
            }
        }
        var ops: [ResolvedPathOp] = []
        appendClosedPolygon(to: &ops, points: ring)
        let rHole = min(rInner * 0.45, 0.24)
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: hc, cy: vc, rx: hc * rHole, ry: vc * rHole,
            startPsi: 0.0, deltaPsi: -2.0 * .pi, startAction: .moveTo
        )
        ops.append(.close)
        return ResolvedSubpath(operations: ops)
    }

    static func terminatorSubpath(w: Double, h: Double) -> ResolvedSubpath {
        let (rx, ry) = (w / 6.0, h * 0.5)
        var ops: [ResolvedPathOp] = [
            .moveTo(ResolvedPoint(x: rx, y: 0.0)),
            .lineTo(ResolvedPoint(x: w - rx, y: 0.0))
        ]
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: w - rx, cy: ry, rx: rx, ry: ry, startPsi: -.pi * 0.5, deltaPsi: .pi, startAction: .continueFromCurrent
        )
        ops.append(.lineTo(ResolvedPoint(x: rx, y: h)))
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: rx, cy: ry, rx: rx, ry: ry, startPsi: .pi * 0.5, deltaPsi: .pi, startAction: .continueFromCurrent
        )
        ops.append(.close)
        return ResolvedSubpath(operations: ops)
    }

    static func cylinderSubpaths(w: Double, h: Double, capRy: Double) -> [ResolvedSubpath] {
        let rx = w * 0.5
        let ry = max(0.0, min(h * 0.5, capRy))
        let (yTop, yBot) = (ry, h - ry)

        var bodyOps: [ResolvedPathOp] = []
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &bodyOps, cx: rx, cy: yTop, rx: rx, ry: ry, startPsi: .pi, deltaPsi: -.pi, startAction: .moveTo
        )
        bodyOps.append(.lineTo(ResolvedPoint(x: w, y: yBot)))
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &bodyOps, cx: rx, cy: yBot, rx: rx, ry: ry, startPsi: 0.0, deltaPsi: .pi, startAction: .continueFromCurrent
        )
        bodyOps.append(.close)

        var capOps: [ResolvedPathOp] = []
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &capOps, cx: rx, cy: yTop, rx: rx, ry: ry, startPsi: 0.0, deltaPsi: 2.0 * .pi, startAction: .moveTo
        )
        capOps.append(.close)

        var strokeOps: [ResolvedPathOp] = []
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &strokeOps, cx: rx, cy: yTop, rx: rx, ry: ry, startPsi: 0.0, deltaPsi: .pi, startAction: .moveTo
        )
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

    static func singleBracketCurve(w: Double, h: Double, ry: Double, isLeft: Bool) -> [ResolvedPathOp] {
        let (cx, sign, edgeX, botStart) = (
            isLeft ? w : 0.0, isLeft ? -1.0 : 1.0, isLeft ? 0.0 : w, isLeft ? Double.pi : 0.0
        )
        var ops: [ResolvedPathOp] = []
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: cx, cy: ry, rx: w, ry: ry,
            startPsi: -.pi * 0.5, deltaPsi: sign * .pi * 0.5, startAction: .moveTo
        )
        ops.append(.lineTo(ResolvedPoint(x: edgeX, y: h - ry)))
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: cx, cy: h - ry, rx: w, ry: ry,
            startPsi: botStart, deltaPsi: sign * .pi * 0.5, startAction: .continueFromCurrent
        )
        return ops
    }

    static func bracketPairSubpaths(w: Double, h: Double, r: Double) -> [ResolvedSubpath] {
        let fillSub = roundedCornersRectSubpath(
            w: w, h: h, rTL: r, rTR: r, rBR: r, rBL: r, fillMode: .norm, stroke: false
        )
        var strokeOps: [ResolvedPathOp] = []
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &strokeOps, cx: r, cy: r, rx: r, ry: r,
            startPsi: -.pi * 0.5, deltaPsi: -.pi * 0.5, startAction: .moveTo
        )
        strokeOps.append(.lineTo(ResolvedPoint(x: 0.0, y: h - r)))
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &strokeOps, cx: r, cy: h - r, rx: r, ry: r,
            startPsi: .pi, deltaPsi: -.pi * 0.5, startAction: .continueFromCurrent
        )
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &strokeOps, cx: w - r, cy: r, rx: r, ry: r,
            startPsi: -.pi * 0.5, deltaPsi: .pi * 0.5, startAction: .moveTo
        )
        strokeOps.append(.lineTo(ResolvedPoint(x: w, y: h - r)))
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &strokeOps, cx: w - r, cy: h - r, rx: r, ry: r,
            startPsi: 0.0, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
        )
        return [fillSub, ResolvedSubpath(operations: strokeOps, fillMode: .none, stroke: true)]
    }

    static func singleBraceCurve(
        xOuter: Double,
        xSpine: Double,
        xTip: Double,
        h: Double,
        qy: Double,
        yTip: Double,
        isLeft: Bool
    ) -> [ResolvedPathOp] {
        let (rxOuter, rxTip) = (abs(xOuter - xSpine), abs(xSpine - xTip))
        let (outerSign, tipSign) = (isLeft ? -1.0 : 1.0, isLeft ? 1.0 : -1.0)
        var ops: [ResolvedPathOp] = []
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: xOuter, cy: qy, rx: rxOuter, ry: qy,
            startPsi: -.pi * 0.5, deltaPsi: outerSign * .pi * 0.5, startAction: .moveTo
        )
        ops.append(.lineTo(ResolvedPoint(x: xSpine, y: yTip - qy)))
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: xTip, cy: yTip - qy, rx: rxTip, ry: qy,
            startPsi: isLeft ? 0.0 : .pi, deltaPsi: tipSign * .pi * 0.5, startAction: .continueFromCurrent
        )
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: xTip, cy: yTip + qy, rx: rxTip, ry: qy,
            startPsi: -.pi * 0.5, deltaPsi: tipSign * .pi * 0.5, startAction: .continueFromCurrent
        )
        ops.append(.lineTo(ResolvedPoint(x: xSpine, y: h - qy)))
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: xOuter, cy: h - qy, rx: rxOuter, ry: qy,
            startPsi: isLeft ? .pi : 0.0, deltaPsi: outerSign * .pi * 0.5, startAction: .continueFromCurrent
        )
        return ops
    }

    static func bracePairSubpaths(w: Double, h: Double, q: Double) -> [ResolvedSubpath] {
        let vc = h * 0.5
        let leftCurve = singleBraceCurve(
            xOuter: 2.0 * q, xSpine: q, xTip: 0.0, h: h, qy: q, yTip: vc, isLeft: true
        )
        let rightCurve = singleBraceCurve(
            xOuter: w - 2.0 * q, xSpine: w - q, xTip: w, h: h, qy: q, yTip: vc, isLeft: false
        )
        var fillOps = leftCurve
        fillOps.append(.lineTo(ResolvedPoint(x: w - 2.0 * q, y: h)))
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &fillOps, cx: w - 2.0 * q, cy: h - q, rx: q, ry: q,
            startPsi: .pi * 0.5, deltaPsi: -.pi * 0.5, startAction: .continueFromCurrent
        )
        fillOps.append(.lineTo(ResolvedPoint(x: w - q, y: vc + q)))
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &fillOps, cx: w, cy: vc + q, rx: q, ry: q,
            startPsi: .pi, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
        )
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &fillOps, cx: w, cy: vc - q, rx: q, ry: q,
            startPsi: .pi * 0.5, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
        )
        fillOps.append(.lineTo(ResolvedPoint(x: w - q, y: q)))
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &fillOps, cx: w - 2.0 * q, cy: q, rx: q, ry: q,
            startPsi: 0.0, deltaPsi: -.pi * 0.5, startAction: .continueFromCurrent
        )
        fillOps.append(.close)
        return [
            ResolvedSubpath(operations: fillOps, fillMode: .norm, stroke: false),
            ResolvedSubpath(operations: leftCurve + rightCurve, fillMode: .none, stroke: true)
        ]
    }
}
