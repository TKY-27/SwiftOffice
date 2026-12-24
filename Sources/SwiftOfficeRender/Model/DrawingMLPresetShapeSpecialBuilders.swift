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

// MARK: - Arrow, Decorative, Math, Sector, Callout and Action Button Builders

extension DrawingMLPresetShape {
    static func straightArrowSubpath(
        alongLen: Double,
        acrossLen: Double,
        ss: Double,
        vertical: Bool,
        reversed: Bool,
        adjustValues: [String: Double]
    ) -> ResolvedSubpath {
        let maxAdj2 = (ss > 0) ? (100_000.0 * alongLen / ss) : 100_000.0
        let a1 = clampedAdj(adjustValues, key: "adj1", default: 50_000, min: 0, max: 100_000)
        let a2 = clampedAdj(adjustValues, key: "adj2", default: 50_000, min: 0, max: maxAdj2)
        let halfShaft = acrossLen * a1 / 200_000.0
        let headLen = min(alongLen, ss * a2 / 100_000.0)
        let (mid, base) = (acrossLen * 0.5, alongLen - headLen)
        let local: [(Double, Double)] = [
            (0, mid - halfShaft), (base, mid - halfShaft), (base, 0),
            (alongLen, mid), (base, acrossLen), (base, mid + halfShaft), (0, mid + halfShaft)
        ]
        return polygonSubpath(local.map { along, side in
            let a = reversed ? (alongLen - along) : along
            return vertical ? ResolvedPoint(x: side, y: a) : ResolvedPoint(x: a, y: side)
        })
    }

    static func doubleArrowSubpath(
        alongLen: Double,
        acrossLen: Double,
        ss: Double,
        vertical: Bool,
        adjustValues: [String: Double]
    ) -> ResolvedSubpath {
        let maxAdj2 = (ss > 0.0) ? (50_000.0 * alongLen / ss) : 50_000.0
        let a1 = clampedAdj(adjustValues, key: "adj1", default: 50_000, min: 0, max: 100_000)
        let a2 = clampedAdj(adjustValues, key: "adj2", default: 50_000, min: 0, max: maxAdj2)
        let halfShaft = acrossLen * a1 / 200_000.0
        let headLen = min(alongLen * 0.5, ss * a2 / 100_000.0)
        let mid = acrossLen * 0.5
        let local: [(Double, Double)] = [
            (0.0, mid), (headLen, 0.0), (headLen, mid - halfShaft),
            (alongLen - headLen, mid - halfShaft), (alongLen - headLen, 0.0),
            (alongLen, mid), (alongLen - headLen, acrossLen),
            (alongLen - headLen, mid + halfShaft), (headLen, mid + halfShaft), (headLen, acrossLen)
        ]
        return polygonSubpath(local.map { along, side in
            vertical ? ResolvedPoint(x: side, y: along) : ResolvedPoint(x: along, y: side)
        })
    }

    static func quadArrowSubpath(
        w: Double,
        h: Double,
        ss: Double,
        hc: Double,
        vc: Double,
        adjustValues: [String: Double]
    ) -> ResolvedSubpath {
        let a2 = clampedAdj(adjustValues, key: "adj2", default: 22_500, min: 0, max: 50_000)
        let a1 = clampedAdj(adjustValues, key: "adj1", default: 22_500, min: 0, max: a2 * 2.0)
        let hw = min(ss * 0.5, ss * a2 / 100_000.0)
        let sh = min(hw, ss * a1 / 200_000.0)
        let maxHead = max(0.0, min(hc - sh, vc - sh))
        let hl = min(maxHead, ss * clampedAdj(adjustValues, key: "adj3", default: 22_500, min: 0, max: 50_000) / 100_000.0)
        return polygonSubpath([
            ResolvedPoint(x: 0, y: vc), ResolvedPoint(x: hl, y: vc - hw),
            ResolvedPoint(x: hl, y: vc - sh), ResolvedPoint(x: hc - sh, y: vc - sh),
            ResolvedPoint(x: hc - sh, y: hl), ResolvedPoint(x: hc - hw, y: hl),
            ResolvedPoint(x: hc, y: 0), ResolvedPoint(x: hc + hw, y: hl),
            ResolvedPoint(x: hc + sh, y: hl), ResolvedPoint(x: hc + sh, y: vc - sh),
            ResolvedPoint(x: w - hl, y: vc - sh), ResolvedPoint(x: w - hl, y: vc - hw),
            ResolvedPoint(x: w, y: vc), ResolvedPoint(x: w - hl, y: vc + hw),
            ResolvedPoint(x: w - hl, y: vc + sh), ResolvedPoint(x: hc + sh, y: vc + sh),
            ResolvedPoint(x: hc + sh, y: h - hl), ResolvedPoint(x: hc + hw, y: h - hl),
            ResolvedPoint(x: hc, y: h), ResolvedPoint(x: hc - hw, y: h - hl),
            ResolvedPoint(x: hc - sh, y: h - hl), ResolvedPoint(x: hc - sh, y: vc + sh),
            ResolvedPoint(x: hl, y: vc + sh), ResolvedPoint(x: hl, y: vc + hw)
        ])
    }

    static func bentArrowSubpath(
        w: Double,
        h: Double,
        ss: Double,
        vc: Double,
        adjustValues: [String: Double]
    ) -> ResolvedSubpath {
        let a2 = clampedAdj(adjustValues, key: "adj2", default: 25_000, min: 0, max: 50_000)
        let a1 = clampedAdj(adjustValues, key: "adj1", default: 25_000, min: 0, max: a2 * 2.0)
        let a3 = clampedAdj(adjustValues, key: "adj3", default: 25_000, min: 0, max: 50_000)
        let a4 = clampedAdj(adjustValues, key: "adj4", default: 43_750, min: 0, max: 100_000)
        let yTip = min(vc, ss * a2 / 100_000.0)
        let th = min(2.0 * yTip, min(w * 0.5, ss * a1 / 100_000.0))
        let (y1, y3) = (yTip - th * 0.5, yTip + th * 0.5)
        let xBase = w - min(w - th, ss * a3 / 100_000.0)
        let rIn = min(max(0.0, min(xBase - th, h - y3)), ss * a4 / 100_000.0)
        let rOut = th + rIn

        var ops: [ResolvedPathOp] = [
            .moveTo(ResolvedPoint(x: 0, y: h)), .lineTo(ResolvedPoint(x: 0, y: y1 + rOut))
        ]
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: rOut, cy: y1 + rOut, rx: rOut, ry: rOut,
            startPsi: .pi, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
        )
        ops.append(contentsOf: [
            .lineTo(ResolvedPoint(x: xBase, y: y1)), .lineTo(ResolvedPoint(x: xBase, y: 0)),
            .lineTo(ResolvedPoint(x: w, y: yTip)), .lineTo(ResolvedPoint(x: xBase, y: 2.0 * yTip)),
            .lineTo(ResolvedPoint(x: xBase, y: y3)), .lineTo(ResolvedPoint(x: rOut, y: y3))
        ])
        if rIn > 0.0 {
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: rOut, cy: y3 + rIn, rx: rIn, ry: rIn,
                startPsi: -.pi * 0.5, deltaPsi: -.pi * 0.5, startAction: .continueFromCurrent
            )
        }
        ops.append(.lineTo(ResolvedPoint(x: th, y: h)))
        ops.append(.close)
        return ResolvedSubpath(operations: ops)
    }

    static func uturnArrowSubpath(
        w: Double,
        h: Double,
        ss: Double,
        adjustValues: [String: Double]
    ) -> ResolvedSubpath {
        let a1 = clampedAdj(adjustValues, key: "adj1", default: 25_000, min: 0, max: 50_000)
        let a2 = clampedAdj(adjustValues, key: "adj2", default: 25_000, min: 0, max: 50_000)
        let a3 = clampedAdj(adjustValues, key: "adj3", default: 25_000, min: 0, max: 50_000)
        let a5 = clampedAdj(adjustValues, key: "adj5", default: 75_000, min: 25_000, max: 100_000)
        let hw = min(w * 0.4, ss * a2 / 100_000.0)
        let th = min(2.0 * hw, min(w * 0.35, ss * a1 / 100_000.0))
        let xTip = w - hw
        let (xRightOuter, xRightInner) = (xTip + th * 0.5, max(th, xTip - th * 0.5))
        let (rOutX, rInX) = (xRightOuter * 0.5, max(0.0, (xRightInner - th) * 0.5))
        let yTip = min(h, max(th * 1.5, h * a5 / 100_000.0))
        let hl = min(yTip * 0.6, ss * a3 / 100_000.0)
        let rOutY = min(rOutX, max(th, yTip - hl))
        let (rInY, yBase) = (max(0.0, rOutY - th), max(rOutY, yTip - hl))

        var ops: [ResolvedPathOp] = [
            .moveTo(ResolvedPoint(x: 0, y: h)), .lineTo(ResolvedPoint(x: 0, y: rOutY))
        ]
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: rOutX, cy: rOutY, rx: rOutX, ry: rOutY,
            startPsi: .pi, deltaPsi: .pi, startAction: .continueFromCurrent
        )
        ops.append(contentsOf: [
            .lineTo(ResolvedPoint(x: xRightOuter, y: yBase)), .lineTo(ResolvedPoint(x: w, y: yBase)),
            .lineTo(ResolvedPoint(x: xTip, y: yTip)), .lineTo(ResolvedPoint(x: xTip - hw, y: yBase)),
            .lineTo(ResolvedPoint(x: xRightInner, y: yBase)), .lineTo(ResolvedPoint(x: xRightInner, y: rOutY))
        ])
        if rInX > 0.0 && rInY > 0.0 {
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: th + rInX, cy: rOutY, rx: rInX, ry: rInY,
                startPsi: 0.0, deltaPsi: -.pi, startAction: .continueFromCurrent
            )
        } else {
            ops.append(.lineTo(ResolvedPoint(x: th, y: rOutY)))
        }
        ops.append(.lineTo(ResolvedPoint(x: th, y: h)))
        ops.append(.close)
        return ResolvedSubpath(operations: ops)
    }

    static func curvedRightArrowSubpaths(
        w: Double,
        h: Double,
        ss: Double,
        adjustValues: [String: Double]
    ) -> [ResolvedSubpath] {
        let a1 = clampedAdj(adjustValues, key: "adj1", default: 25_000, min: 5_000, max: 50_000)
        let a2 = clampedAdj(adjustValues, key: "adj2", default: 50_000, min: a1, max: 75_000)
        let a3 = clampedAdj(adjustValues, key: "adj3", default: 25_000, min: 0, max: 60_000)
        let th = min(h * 0.35, ss * a1 / 100_000.0)
        let hh = max(th, min(h * 0.65, ss * a2 / 100_000.0))
        let rx = max(1e-6, w - min(w * 0.55, ss * a3 / 100_000.0))
        let ry = max(th * 0.52, (h - 0.5 * (th + hh)) * 0.5)
        let phi = asin(min(1.0, max(0.0, th / (2.0 * ry))))
        let yShaftTop = 2.0 * ry
        let (yShaftBot, yTip) = (yShaftTop + th, yShaftTop + th * 0.5)
        let (yWingTop, yWingBot) = (yTip - hh * 0.5, min(h, yTip + hh * 0.5))

        var backOps: [ResolvedPathOp] = []
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &backOps, cx: rx, cy: ry, rx: rx, ry: ry,
            startPsi: -.pi * 0.5, deltaPsi: -(.pi * 0.5 - phi), startAction: .moveTo
        )
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &backOps, cx: rx, cy: ry + th, rx: rx, ry: ry,
            startPsi: .pi + phi, deltaPsi: .pi * 0.5 - phi, startAction: .continueFromCurrent
        )
        backOps.append(.close)

        var frontOps: [ResolvedPathOp] = []
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &frontOps, cx: rx, cy: ry, rx: rx, ry: ry,
            startPsi: .pi, deltaPsi: -.pi * 0.5, startAction: .moveTo
        )
        frontOps.append(contentsOf: [
            .lineTo(ResolvedPoint(x: rx, y: yWingTop)), .lineTo(ResolvedPoint(x: w, y: yTip)),
            .lineTo(ResolvedPoint(x: rx, y: yWingBot)), .lineTo(ResolvedPoint(x: rx, y: yShaftBot))
        ])
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &frontOps, cx: rx, cy: ry + th, rx: rx, ry: ry,
            startPsi: .pi * 0.5, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
        )
        frontOps.append(.lineTo(ResolvedPoint(x: 0, y: ry)))
        frontOps.append(.close)

        return [
            ResolvedSubpath(operations: backOps, fillMode: .darken, stroke: false),
            ResolvedSubpath(operations: frontOps, fillMode: .norm, stroke: false),
            ResolvedSubpath(operations: backOps + frontOps, fillMode: .none, stroke: true)
        ]
    }

    static func stripedRightArrowSubpath(
        w: Double,
        h: Double,
        ss: Double,
        vc: Double,
        adjustValues: [String: Double]
    ) -> ResolvedSubpath {
        let s3 = w * 5.0 / 32.0
        let dy = h * clampedAdj(adjustValues, key: "adj1", default: 50_000, min: 0, max: 100_000) / 200_000.0
        let (y1, y2) = (vc - dy, vc + dy)
        let a2 = clampedAdj(adjustValues, key: "adj2", default: 50_000, min: 0, max: 100_000)
        let xHead = w - min(max(0.0, w - s3), ss * a2 / 100_000.0)
        var ops: [ResolvedPathOp] = []
        appendClosedPolygon(to: &ops, points: [
            ResolvedPoint(x: 0, y: y1), ResolvedPoint(x: w / 32.0, y: y1),
            ResolvedPoint(x: w / 32.0, y: y2), ResolvedPoint(x: 0, y: y2)
        ])
        appendClosedPolygon(to: &ops, points: [
            ResolvedPoint(x: w * 2.0 / 32.0, y: y1), ResolvedPoint(x: w * 4.0 / 32.0, y: y1),
            ResolvedPoint(x: w * 4.0 / 32.0, y: y2), ResolvedPoint(x: w * 2.0 / 32.0, y: y2)
        ])
        appendClosedPolygon(to: &ops, points: [
            ResolvedPoint(x: s3, y: y1), ResolvedPoint(x: xHead, y: y1), ResolvedPoint(x: xHead, y: 0),
            ResolvedPoint(x: w, y: vc), ResolvedPoint(x: xHead, y: h), ResolvedPoint(x: xHead, y: y2), ResolvedPoint(x: s3, y: y2)
        ])
        return ResolvedSubpath(operations: ops)
    }

    static func foldedCornerSubpaths(w: Double, h: Double, dy: Double) -> [ResolvedSubpath] {
        let (x2, y2) = (w - dy, h - dy)
        let x1 = x2 + dy / 5.0
        let body = polygonSubpath([
            ResolvedPoint(x: 0, y: 0), ResolvedPoint(x: w, y: 0),
            ResolvedPoint(x: w, y: y2), ResolvedPoint(x: x2, y: h), ResolvedPoint(x: 0, y: h)
        ], fillMode: .norm, stroke: false)
        let flap = polygonSubpath([
            ResolvedPoint(x: x2, y: h), ResolvedPoint(x: x1, y: y2), ResolvedPoint(x: w, y: y2)
        ], fillMode: .darkenLess, stroke: false)
        let outline = ResolvedSubpath(operations: [
            .moveTo(ResolvedPoint(x: x2, y: h)), .lineTo(ResolvedPoint(x: x1, y: y2)),
            .lineTo(ResolvedPoint(x: w, y: y2)), .lineTo(ResolvedPoint(x: x2, y: h)),
            .lineTo(ResolvedPoint(x: 0, y: h)), .lineTo(ResolvedPoint(x: 0, y: 0)),
            .lineTo(ResolvedPoint(x: w, y: 0)), .lineTo(ResolvedPoint(x: w, y: y2))
        ], fillMode: .none, stroke: true)
        return [body, flap, outline]
    }

    static func frameSubpath(w: Double, h: Double, t: Double) -> ResolvedSubpath {
        var ops: [ResolvedPathOp] = []
        appendClosedPolygon(to: &ops, points: [
            ResolvedPoint(x: 0, y: 0), ResolvedPoint(x: w, y: 0),
            ResolvedPoint(x: w, y: h), ResolvedPoint(x: 0, y: h)
        ])
        if w - 2.0 * t > 0.0 && h - 2.0 * t > 0.0 {
            appendClosedPolygon(to: &ops, points: [
                ResolvedPoint(x: t, y: t), ResolvedPoint(x: t, y: h - t),
                ResolvedPoint(x: w - t, y: h - t), ResolvedPoint(x: w - t, y: t)
            ])
        }
        return ResolvedSubpath(operations: ops)
    }

    static func halfFrameSubpath(
        w: Double,
        h: Double,
        ss: Double,
        adjustValues: [String: Double]
    ) -> ResolvedSubpath {
        let maxA2 = (ss > 0.0) ? (100_000.0 * w / ss) : 100_000.0
        let x1 = min(w, ss * clampedAdj(adjustValues, key: "adj2", default: 33_333, min: 0, max: maxA2) / 100_000.0)
        let maxY1 = (w > 0.0) ? (h * (1.0 - x1 / w)) : 0.0
        let maxA1 = (ss > 0.0) ? (100_000.0 * maxY1 / ss) : 0.0
        let y1 = min(maxY1, ss * clampedAdj(adjustValues, key: "adj1", default: 33_333, min: 0, max: max(0.0, maxA1)) / 100_000.0)
        let x2 = (h > 0.0) ? (w - (y1 * w / h)) : w
        let y2 = (w > 0.0) ? (h - (x1 * h / w)) : h
        return polygonSubpath([
            ResolvedPoint(x: 0, y: 0), ResolvedPoint(x: w, y: 0), ResolvedPoint(x: x2, y: y1),
            ResolvedPoint(x: x1, y: y1), ResolvedPoint(x: x1, y: y2), ResolvedPoint(x: 0, y: h)
        ])
    }

    static func plaqueSubpath(w: Double, h: Double, r: Double) -> ResolvedSubpath {
        var ops: [ResolvedPathOp] = [.moveTo(ResolvedPoint(x: 0, y: r))]
        let corners: [(Double, Double, Double, ResolvedPoint)] = [
            (0, 0, .pi * 0.5, ResolvedPoint(x: w - r, y: 0)),
            (w, 0, .pi, ResolvedPoint(x: w, y: h - r)),
            (w, h, -.pi * 0.5, ResolvedPoint(x: r, y: h)),
            (0, h, 0.0, ResolvedPoint(x: 0, y: r))
        ]
        for (idx, corner) in corners.enumerated() {
            if r > 0.0 {
                DrawingMLArcBuilder.appendCenteredParametricArc(
                    to: &ops, cx: corner.0, cy: corner.1, rx: r, ry: r,
                    startPsi: corner.2, deltaPsi: -.pi * 0.5, startAction: .continueFromCurrent
                )
            }
            if idx < 3 { ops.append(.lineTo(corner.3)) }
        }
        ops.append(.close)
        return ResolvedSubpath(operations: ops)
    }

    static func teardropSubpath(w: Double, h: Double, hc: Double, vc: Double, adj: Double) -> ResolvedSubpath {
        let inv = 1.0 / 2.0.squareRoot()
        let f = inv + (1.0 - inv) * (adj / 100_000.0)
        let (tx, ty) = (hc + hc * f, vc - vc * f)
        var ops: [ResolvedPathOp] = [
            .moveTo(ResolvedPoint(x: hc, y: 0)),
            .quadTo(control: ResolvedPoint(x: (hc + tx) * 0.5, y: 0), end: ResolvedPoint(x: tx, y: ty)),
            .quadTo(control: ResolvedPoint(x: w, y: (ty + vc) * 0.5), end: ResolvedPoint(x: w, y: vc))
        ]
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: hc, cy: vc, rx: hc, ry: vc, startPsi: 0.0, deltaPsi: 1.5 * .pi, startAction: .continueFromCurrent
        )
        ops.append(.close)
        return ResolvedSubpath(operations: ops)
    }

    static func moonSubpath(w: Double, h: Double, vc: Double, adj: Double) -> ResolvedSubpath {
        var ops: [ResolvedPathOp] = []
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: w, cy: vc, rx: w, ry: vc, startPsi: -.pi * 0.5, deltaPsi: -.pi, startAction: .moveTo
        )
        if adj <= 1e-6 {
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: w, cy: vc, rx: w, ry: vc, startPsi: .pi * 0.5, deltaPsi: .pi, startAction: .continueFromCurrent
            )
        } else {
            let sNorm = 0.5 * (1.0 - adj / 100_000.0)
            let rNorm = (sNorm * sNorm + 0.25) / (2.0 * sNorm)
            let (innerRx, innerRy) = (2.0 * w * rNorm, h * rNorm)
            let innerCx = w * (adj / 100_000.0) + innerRx
            let psiBot = atan2(vc / max(1e-9, innerRy), (w - innerCx) / max(1e-9, innerRx))
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: innerCx, cy: vc, rx: innerRx, ry: innerRy,
                startPsi: psiBot, deltaPsi: 2.0 * (.pi - psiBot), startAction: .continueFromCurrent
            )
        }
        ops.append(.close)
        return ResolvedSubpath(operations: ops)
    }

    static func sunSubpath(hc: Double, vc: Double, adj: Double) -> ResolvedSubpath {
        let diskRatio = max(0.05, 1.0 - 2.0 * (adj / 100_000.0))
        let baseRatio = min(0.95, diskRatio + 0.4 * (adj / 100_000.0))
        let halfW = 0.34 * (1.0 - baseRatio)
        var ops: [ResolvedPathOp] = []
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: hc, cy: vc, rx: hc * diskRatio, ry: vc * diskRatio,
            startPsi: 0.0, deltaPsi: 2.0 * .pi, startAction: .moveTo
        )
        ops.append(.close)
        for k in 0..<8 {
            let ang = Double(k) * (.pi * 0.25)
            let (dx, dy) = (cos(ang), sin(ang))
            let (px, py) = (-dy, dx)
            appendClosedPolygon(to: &ops, points: [
                ResolvedPoint(x: hc + hc * dx, y: vc + vc * dy),
                ResolvedPoint(x: hc + hc * (baseRatio * dx + halfW * px), y: vc + vc * (baseRatio * dy + halfW * py)),
                ResolvedPoint(x: hc + hc * (baseRatio * dx - halfW * px), y: vc + vc * (baseRatio * dy - halfW * py))
            ])
        }
        return ResolvedSubpath(operations: ops)
    }

    static func noSmokingSubpath(hc: Double, vc: Double, adj: Double) -> ResolvedSubpath {
        let ringNorm = 2.0 * (adj / 100_000.0)
        let rIn = max(0.0, 1.0 - ringNorm)
        let halfBar = ringNorm * 0.5
        var ops: [ResolvedPathOp] = []
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: hc, cy: vc, rx: hc, ry: vc, startPsi: 0.0, deltaPsi: 2.0 * .pi, startAction: .moveTo
        )
        ops.append(.close)
        if rIn > 1e-6 && halfBar < rIn {
            let alpha = asin(halfBar / rIn)
            let sweep = -(.pi - 2.0 * alpha)
            for start in [.pi * 0.25 - alpha, 1.25 * .pi - alpha] {
                DrawingMLArcBuilder.appendCenteredParametricArc(
                    to: &ops, cx: hc, cy: vc, rx: hc * rIn, ry: vc * rIn,
                    startPsi: start, deltaPsi: sweep, startAction: .moveTo
                )
                ops.append(.close)
            }
        }
        return ResolvedSubpath(operations: ops)
    }

    static func ribbon2Subpaths(w: Double, h: Double, adjustValues: [String: Double]) -> [ResolvedSubpath] {
        let drop = h * clampedAdj(adjustValues, key: "adj1", default: 16_667, min: 0, max: 45_000) / 100_000.0
        let bannerW = w * clampedAdj(adjustValues, key: "adj2", default: 50_000, min: 25_000, max: 75_000) / 100_000.0
        let xL = (w - bannerW) * 0.5
        let (xR, yBot) = (w - xL, h - drop)
        let foldW = min(drop, bannerW * 0.2)
        let (notch, yMid) = (min(xL * 0.55, (h - drop) * 0.45), (drop + h) * 0.5)

        var mainOps: [ResolvedPathOp] = []
        appendClosedPolygon(to: &mainOps, points: [
            ResolvedPoint(x: xL, y: 0), ResolvedPoint(x: xR, y: 0),
            ResolvedPoint(x: xR, y: yBot), ResolvedPoint(x: xL, y: yBot)
        ])
        appendClosedPolygon(to: &mainOps, points: [
            ResolvedPoint(x: 0, y: drop), ResolvedPoint(x: xL, y: drop), ResolvedPoint(x: xL, y: yBot),
            ResolvedPoint(x: xL + foldW, y: h), ResolvedPoint(x: 0, y: h), ResolvedPoint(x: notch, y: yMid)
        ])
        appendClosedPolygon(to: &mainOps, points: [
            ResolvedPoint(x: w, y: drop), ResolvedPoint(x: w - notch, y: yMid), ResolvedPoint(x: w, y: h),
            ResolvedPoint(x: xR - foldW, y: h), ResolvedPoint(x: xR, y: yBot), ResolvedPoint(x: xR, y: drop)
        ])

        var foldOps: [ResolvedPathOp] = []
        if foldW > 0.0 && drop > 0.0 {
            appendClosedPolygon(to: &foldOps, points: [
                ResolvedPoint(x: xL, y: yBot), ResolvedPoint(x: xL + foldW, y: yBot), ResolvedPoint(x: xL + foldW, y: h)
            ])
            appendClosedPolygon(to: &foldOps, points: [
                ResolvedPoint(x: xR, y: yBot), ResolvedPoint(x: xR - foldW, y: h), ResolvedPoint(x: xR - foldW, y: yBot)
            ])
        }
        return [
            ResolvedSubpath(operations: mainOps, fillMode: .norm, stroke: false),
            ResolvedSubpath(operations: foldOps, fillMode: .darken, stroke: false),
            ResolvedSubpath(operations: mainOps + foldOps, fillMode: .none, stroke: true)
        ]
    }

    static func waveSubpath(
        w: Double,
        h: Double,
        isDouble: Bool,
        adjustValues: [String: Double]
    ) -> ResolvedSubpath {
        let a1 = isDouble
            ? clampedAdj(adjustValues, key: "adj1", default: 6_250, min: 0, max: 10_000)
            : clampedAdj(adjustValues, key: "adj1", default: 12_500, min: 0, max: 20_000)
        let skew = w * clampedAdj(adjustValues, key: "adj2", default: 0, min: -20_000, max: 20_000) / 100_000.0
        let amp = h * a1 / 100_000.0
        let k = 2.0 * 3.0.squareRoot() * amp
        let (lTop, lBot) = (max(0.0, skew), max(0.0, -skew))
        let (rTop, rBot) = (w - max(0.0, -skew), w - max(0.0, skew))
        let (yTop, yBot) = (amp, h - amp)

        if !isDouble {
            let (sTop, sBot) = (rTop - lTop, rBot - lBot)
            return ResolvedSubpath(operations: [
                .moveTo(ResolvedPoint(x: lTop, y: yTop)),
                .cubicTo(
                    control1: ResolvedPoint(x: lTop + sTop / 3.0, y: yTop - k),
                    control2: ResolvedPoint(x: lTop + 2.0 * sTop / 3.0, y: yTop + k),
                    end: ResolvedPoint(x: rTop, y: yTop)
                ),
                .lineTo(ResolvedPoint(x: rBot, y: yBot)),
                .cubicTo(
                    control1: ResolvedPoint(x: lBot + 2.0 * sBot / 3.0, y: yBot + k),
                    control2: ResolvedPoint(x: lBot + sBot / 3.0, y: yBot - k),
                    end: ResolvedPoint(x: lBot, y: yBot)
                ),
                .close
            ])
        }

        let (hTop, hBot) = ((rTop - lTop) * 0.5, (rBot - lBot) * 0.5)
        let (mTop, mBot) = (lTop + hTop, lBot + hBot)
        return ResolvedSubpath(operations: [
            .moveTo(ResolvedPoint(x: lTop, y: yTop)),
            .cubicTo(
                control1: ResolvedPoint(x: lTop + hTop / 3.0, y: yTop - k),
                control2: ResolvedPoint(x: lTop + 2.0 * hTop / 3.0, y: yTop + k),
                end: ResolvedPoint(x: mTop, y: yTop)
            ),
            .cubicTo(
                control1: ResolvedPoint(x: mTop + hTop / 3.0, y: yTop - k),
                control2: ResolvedPoint(x: mTop + 2.0 * hTop / 3.0, y: yTop + k),
                end: ResolvedPoint(x: rTop, y: yTop)
            ),
            .lineTo(ResolvedPoint(x: rBot, y: yBot)),
            .cubicTo(
                control1: ResolvedPoint(x: mBot + 2.0 * hBot / 3.0, y: yBot + k),
                control2: ResolvedPoint(x: mBot + hBot / 3.0, y: yBot - k),
                end: ResolvedPoint(x: mBot, y: yBot)
            ),
            .cubicTo(
                control1: ResolvedPoint(x: lBot + 2.0 * hBot / 3.0, y: yBot + k),
                control2: ResolvedPoint(x: lBot + hBot / 3.0, y: yBot - k),
                end: ResolvedPoint(x: lBot, y: yBot)
            ),
            .close
        ])
    }

    static func mathDivideSubpath(
        w: Double,
        h: Double,
        hc: Double,
        vc: Double,
        adjustValues: [String: Double]
    ) -> ResolvedSubpath {
        let barH = h * clampedAdj(adjustValues, key: "adj1", default: 23_520, min: 2_000, max: 45_000) / 200_000.0
        let gap = h * clampedAdj(adjustValues, key: "adj2", default: 5_880, min: 0, max: 20_000) / 100_000.0
        let a3 = clampedAdj(adjustValues, key: "adj3", default: 11_760, min: 1_000, max: 20_000)
        let (dotRx, dotRy) = (w * a3 / 100_000.0, h * a3 / 100_000.0)
        let (x1, x2) = (w * 0.147, w * 0.853)
        var ops: [ResolvedPathOp] = []
        appendClosedPolygon(to: &ops, points: [
            ResolvedPoint(x: x1, y: vc - barH), ResolvedPoint(x: x2, y: vc - barH),
            ResolvedPoint(x: x2, y: vc + barH), ResolvedPoint(x: x1, y: vc + barH)
        ])
        for cy in [max(dotRy, vc - barH - gap - dotRy), min(h - dotRy, vc + barH + gap + dotRy)] {
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: hc, cy: cy, rx: dotRx, ry: dotRy, startPsi: 0.0, deltaPsi: 2.0 * .pi, startAction: .moveTo
            )
            ops.append(.close)
        }
        return ResolvedSubpath(operations: ops)
    }

    static func mathNotEqualSubpath(
        w: Double,
        h: Double,
        hc: Double,
        vc: Double,
        adjustValues: [String: Double]
    ) -> ResolvedSubpath {
        let bh = h * clampedAdj(adjustValues, key: "adj1", default: 23_520, min: 4_000, max: 32_000) / 100_000.0
        let angU = clampedAdj(adjustValues, key: "adj2", default: 6_600_000, min: 3_600_000, max: 7_800_000)
        let hg = h * clampedAdj(adjustValues, key: "adj3", default: 11_760, min: 2_000, max: 25_000) / 200_000.0
        let (x1, x2) = (w * 0.147, w * 0.853)
        let (y1t, y1b, y2t, y2b) = (vc - hg - bh, vc - hg, vc + hg, vc + hg + bh)

        let alpha = DrawingMLUnits.unitsToRadians(angU - DrawingMLUnits.quarterCircle)
        let cosA = max(0.35, cos(alpha))
        let sinA = sin(alpha)
        let tanA = sinA / cosA
        let rSlash = min(bh * 0.5, (x2 - x1) * 0.22)
        let (ux, uy, vx, vy) = (sinA, -cosA, cosA, sinA)
        let neededL = ((vc - y1t) + rSlash * abs(vy) + h * 0.04) / cosA
        let slashL = min((vc - rSlash * abs(vy)) / cosA, max(neededL, (h * 0.44 - rSlash * abs(vy)) / cosA))
        let (clX, clY, crX, crY) = (hc - rSlash * vx, vc - rSlash * vy, hc + rSlash * vx, vc + rSlash * vy)

        func xL(_ y: Double) -> Double { min(x2, max(x1, clX + tanA * (clY - y))) }
        func xR(_ y: Double) -> Double { min(x2, max(x1, crX + tanA * (crY - y))) }

        return polygonSubpath([
            ResolvedPoint(x: x1, y: y1t), ResolvedPoint(x: xL(y1t), y: y1t),
            ResolvedPoint(x: hc + slashL * ux - rSlash * vx, y: vc + slashL * uy - rSlash * vy),
            ResolvedPoint(x: hc + slashL * ux + rSlash * vx, y: vc + slashL * uy + rSlash * vy),
            ResolvedPoint(x: xR(y1t), y: y1t), ResolvedPoint(x: x2, y: y1t),
            ResolvedPoint(x: x2, y: y1b), ResolvedPoint(x: xR(y1b), y: y1b),
            ResolvedPoint(x: xR(y2t), y: y2t), ResolvedPoint(x: x2, y: y2t),
            ResolvedPoint(x: x2, y: y2b), ResolvedPoint(x: xR(y2b), y: y2b),
            ResolvedPoint(x: hc - slashL * ux + rSlash * vx, y: vc - slashL * uy + rSlash * vy),
            ResolvedPoint(x: hc - slashL * ux - rSlash * vx, y: vc - slashL * uy - rSlash * vy),
            ResolvedPoint(x: xL(y2b), y: y2b), ResolvedPoint(x: x1, y: y2b),
            ResolvedPoint(x: x1, y: y2t), ResolvedPoint(x: xL(y2t), y: y2t),
            ResolvedPoint(x: xL(y1b), y: y1b), ResolvedPoint(x: x1, y: y1b)
        ])
    }

    static func circularSectorSubpaths(
        kind: DrawingMLPresetShape,
        w: Double,
        h: Double,
        adjustValues: [String: Double]
    ) -> [ResolvedSubpath] {
        let (hc, vc, ss) = (w * 0.5, h * 0.5, min(w, h))
        let (defStart, defEnd): (Double, Double) = switch kind {
        case .pie: (0.0, 16_200_000.0)
        case .blockArc: (10_800_000.0, 0.0)
        case .chord: (2_700_000.0, 16_200_000.0)
        default: (16_200_000.0, 0.0)
        }
        let startRad = DrawingMLUnits.unitsToRadians(DrawingMLUnits.sanitize(adjustValues["adj1"] ?? defStart))
        let endRad = DrawingMLUnits.unitsToRadians(DrawingMLUnits.sanitize(adjustValues["adj2"] ?? defEnd))
        let rawSweep = (endRad - startRad).truncatingRemainder(dividingBy: 2.0 * .pi)
        let sweep = rawSweep > 0.0 ? rawSweep : (rawSweep + 2.0 * .pi)
        let psi1 = DrawingMLArcBuilder.continuousParametricAngle(geometricRadians: startRad, rx: hc, ry: vc)
        let isFullTurn = sweep >= (2.0 * .pi - 1e-7)
        let deltaPsi: Double
        if isFullTurn {
            deltaPsi = 2.0 * .pi
        } else {
            var d = DrawingMLArcBuilder.continuousParametricAngle(geometricRadians: startRad + sweep, rx: hc, ry: vc) - psi1
            while d <= 0.0 { d += 2.0 * .pi }
            deltaPsi = min(d, 2.0 * .pi)
        }

        switch kind {
        case .pie:
            var ops: [ResolvedPathOp] = []
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: hc, cy: vc, rx: hc, ry: vc, startPsi: psi1, deltaPsi: deltaPsi, startAction: .moveTo
            )
            if !isFullTurn { ops.append(.lineTo(ResolvedPoint(x: hc, y: vc))) }
            ops.append(.close)
            return [ResolvedSubpath(operations: ops)]
        case .blockArc:
            let dr = ss * clampedAdj(adjustValues, key: "adj3", default: 25_000, min: 0, max: 50_000) / 100_000.0
            return [blockArcSubpath(hc: hc, vc: vc, dr: dr, psi1: psi1, deltaPsi: deltaPsi, isFullTurn: isFullTurn)]
        case .chord:
            var ops: [ResolvedPathOp] = []
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: hc, cy: vc, rx: hc, ry: vc, startPsi: psi1, deltaPsi: deltaPsi, startAction: .moveTo
            )
            ops.append(.close)
            return [ResolvedSubpath(operations: ops)]
        default:
            var strokeOps: [ResolvedPathOp] = []
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &strokeOps, cx: hc, cy: vc, rx: hc, ry: vc, startPsi: psi1, deltaPsi: deltaPsi, startAction: .moveTo
            )
            var fillOps = strokeOps
            if !isFullTurn { fillOps.append(.lineTo(ResolvedPoint(x: hc, y: vc))) }
            fillOps.append(.close)
            return [
                ResolvedSubpath(operations: fillOps, fillMode: .norm, stroke: false),
                ResolvedSubpath(operations: strokeOps, fillMode: .none, stroke: true)
            ]
        }
    }

    private static func blockArcSubpath(
        hc: Double,
        vc: Double,
        dr: Double,
        psi1: Double,
        deltaPsi: Double,
        isFullTurn: Bool
    ) -> ResolvedSubpath {
        let (irx, iry) = (max(0.0, hc - dr), max(0.0, vc - dr))
        var ops: [ResolvedPathOp] = []
        if isFullTurn {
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
        } else {
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: hc, cy: vc, rx: hc, ry: vc, startPsi: psi1, deltaPsi: deltaPsi, startAction: .moveTo
            )
            if irx > 0.0 && iry > 0.0 {
                DrawingMLArcBuilder.appendCenteredParametricArc(
                    to: &ops, cx: hc, cy: vc, rx: irx, ry: iry, startPsi: psi1 + deltaPsi, deltaPsi: -deltaPsi, startAction: .lineTo
                )
            } else {
                ops.append(.lineTo(ResolvedPoint(x: hc, y: vc)))
            }
            ops.append(.close)
        }
        return ResolvedSubpath(operations: ops)
    }

    static func wedgeCalloutSubpath(w: Double, h: Double, radius: Double, tip: ResolvedPoint) -> ResolvedSubpath {
        let rr = min(max(0.0, radius), min(w, h) * 0.5)
        let inside = tip.x >= 0.0 && tip.x <= w && tip.y >= 0.0 && tip.y <= h
        let (dx, dy) = ((tip.x - w * 0.5) / max(w, 1.0), (tip.y - h * 0.5) / max(h, 1.0))
        let activeEdge = inside ? -1 : (abs(dy) >= abs(dx) ? (dy > 0.0 ? 2 : 0) : (dx > 0.0 ? 1 : 3))

        var ops: [ResolvedPathOp] = [.moveTo(ResolvedPoint(x: rr, y: 0.0))]
        appendWedgeEdge(edge: 0, active: activeEdge, w: w, h: h, rr: rr, tip: tip, to: &ops)
        appendWedgeEdge(edge: 1, active: activeEdge, w: w, h: h, rr: rr, tip: tip, to: &ops)
        appendWedgeEdge(edge: 2, active: activeEdge, w: w, h: h, rr: rr, tip: tip, to: &ops)
        appendWedgeEdge(edge: 3, active: activeEdge, w: w, h: h, rr: rr, tip: tip, to: &ops)
        ops.append(.close)
        return ResolvedSubpath(operations: ops)
    }

    private static func appendWedgeEdge(
        edge: Int,
        active: Int,
        w: Double,
        h: Double,
        rr: Double,
        tip: ResolvedPoint,
        to ops: inout [ResolvedPathOp]
    ) {
        let length = (edge % 2 == 0) ? w : h
        let coord = (edge % 2 == 0) ? tip.x : tip.y
        if edge == active {
            let near = coord < length * 0.5
            let lo = max(rr, near ? (length * 2.0 / 12.0) : (length * 7.0 / 12.0))
            let hi = min(length - rr, near ? (length * 5.0 / 12.0) : (length * 10.0 / 12.0))
            let (a, b) = lo <= hi ? (lo, hi) : (length * 0.5, length * 0.5)
            let pts: [ResolvedPoint] = switch edge {
            case 0: [ResolvedPoint(x: a, y: 0), tip, ResolvedPoint(x: b, y: 0)]
            case 1: [ResolvedPoint(x: w, y: a), tip, ResolvedPoint(x: w, y: b)]
            case 2: [ResolvedPoint(x: b, y: h), tip, ResolvedPoint(x: a, y: h)]
            default: [ResolvedPoint(x: 0, y: b), tip, ResolvedPoint(x: 0, y: a)]
            }
            ops.append(contentsOf: pts.map(ResolvedPathOp.lineTo))
        }
        let (endPt, cx, cy, startPsi): (ResolvedPoint, Double, Double, Double) = switch edge {
        case 0: (ResolvedPoint(x: w - rr, y: 0), w - rr, rr, -.pi * 0.5)
        case 1: (ResolvedPoint(x: w, y: h - rr), w - rr, h - rr, 0.0)
        case 2: (ResolvedPoint(x: rr, y: h), rr, h - rr, .pi * 0.5)
        default: (ResolvedPoint(x: 0, y: rr), rr, rr, .pi)
        }
        ops.append(.lineTo(endPt))
        if rr > 0 {
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: cx, cy: cy, rx: rr, ry: rr, startPsi: startPsi, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
            )
        }
    }

    static func cloudSubpath(w: Double, h: Double) -> ResolvedSubpath {
        let bumps = 10
        let (cx, cy, rx, ry) = (w * 0.5, h * 0.5, w * 0.40, h * 0.38)
        let points = (0..<bumps).map { idx -> ResolvedPoint in
            let angle = (Double(idx) / Double(bumps)) * 2.0 * .pi
            return ResolvedPoint(x: cx + cos(angle) * rx, y: cy + sin(angle) * ry)
        }
        var ops: [ResolvedPathOp] = [.moveTo(points[0])]
        for idx in 0..<bumps {
            let (a, b) = (points[idx], points[(idx + 1) % bumps])
            let mid = ((Double(idx) + 0.5) / Double(bumps)) * 2.0 * .pi
            let (peakX, peakY) = (cx + cos(mid) * (w * 0.5), cy + sin(mid) * (h * 0.5))
            ops.append(.quadTo(
                control: ResolvedPoint(x: 2.0 * peakX - (a.x + b.x) * 0.5, y: 2.0 * peakY - (a.y + b.y) * 0.5),
                end: b
            ))
        }
        ops.append(.close)
        return ResolvedSubpath(operations: ops)
    }

    static func actionButtonInfoIcons(cx: Double, cy: Double, s: Double) -> [ResolvedSubpath] {
        var badge: [ResolvedPathOp] = []
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &badge, cx: cx, cy: cy, rx: s * 0.34, ry: s * 0.34, startPsi: 0.0, deltaPsi: 2.0 * .pi, startAction: .moveTo
        )
        badge.append(.close)

        var glyph: [ResolvedPathOp] = []
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &glyph,
            cx: cx, cy: cy - s * 0.17, rx: s * 0.05, ry: s * 0.05,
            startPsi: 0.0, deltaPsi: 2.0 * .pi, startAction: .moveTo
        )
        glyph.append(.close)
        appendClosedPolygon(to: &glyph, points: [
            ResolvedPoint(x: cx - s * 0.05, y: cy - s * 0.06),
            ResolvedPoint(x: cx + s * 0.05, y: cy - s * 0.06),
            ResolvedPoint(x: cx + s * 0.05, y: cy + s * 0.22),
            ResolvedPoint(x: cx - s * 0.05, y: cy + s * 0.22)
        ])
        return [
            ResolvedSubpath(operations: badge, fillMode: .darken, stroke: true),
            ResolvedSubpath(operations: glyph, fillMode: .lighten, stroke: false)
        ]
    }

    static func actionButtonHelpIcons(cx: Double, cy: Double, s: Double) -> [ResolvedSubpath] {
        func pt(_ nx: Double, _ ny: Double) -> ResolvedPoint { ResolvedPoint(x: cx + nx * s, y: cy + ny * s) }
        var ops: [ResolvedPathOp] = []
        appendClosedPolygon(to: &ops, points: [
            pt(-0.18, -0.14), pt(-0.18, -0.24), pt(-0.08, -0.32), pt(0.10, -0.32),
            pt(0.20, -0.22), pt(0.20, -0.10), pt(0.06, 0.02), pt(0.06, 0.12),
            pt(-0.06, 0.12), pt(-0.06, -0.02), pt(0.08, -0.12), pt(0.08, -0.20),
            pt(-0.06, -0.20), pt(-0.06, -0.14)
        ])
        DrawingMLArcBuilder.appendCenteredParametricArc(
            to: &ops, cx: cx, cy: cy + s * 0.25, rx: s * 0.06, ry: s * 0.06,
            startPsi: 0.0, deltaPsi: 2.0 * .pi, startAction: .moveTo
        )
        ops.append(.close)
        return [ResolvedSubpath(operations: ops, fillMode: .darken, stroke: true)]
    }

    static func actionButtonReturnIcon(pt: (Double, Double) -> ResolvedPoint) -> ResolvedSubpath {
        polygonSubpath([
            pt(-0.28, -0.22), pt(-0.16, -0.22), pt(-0.16, 0.12), pt(0.10, 0.12),
            pt(0.10, -0.04), pt(0.0, -0.04), pt(0.16, -0.24), pt(0.32, -0.04),
            pt(0.22, -0.04), pt(0.22, 0.24), pt(-0.28, 0.24)
        ], fillMode: .darken)
    }
}
