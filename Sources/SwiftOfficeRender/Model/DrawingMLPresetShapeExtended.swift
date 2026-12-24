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

// MARK: - Arrows, Decorative, Math, Callouts and Action Button Resolvers

extension DrawingMLPresetShape {
    func resolveArrowPreset(
        w: Double,
        h: Double,
        adjustValues: [String: Double]
    ) -> [ResolvedSubpath]? {
        let (ss, hc, vc) = (min(w, h), w * 0.5, h * 0.5)
        func adj(_ key: String = "adj", default def: Double, min lo: Double, max hi: Double) -> Double {
            Self.clampedAdj(adjustValues, key: key, default: def, min: lo, max: hi)
        }

        switch self {
        case .rightArrow, .leftArrow, .upArrow, .downArrow:
            let vertical = self == .upArrow || self == .downArrow
            let reversed = self == .leftArrow || self == .upArrow
            return [Self.straightArrowSubpath(
                alongLen: vertical ? h : w, acrossLen: vertical ? w : h, ss: ss,
                vertical: vertical, reversed: reversed, adjustValues: adjustValues
            )]
        case .leftRightArrow, .upDownArrow:
            let vertical = self == .upDownArrow
            return [Self.doubleArrowSubpath(
                alongLen: vertical ? h : w, acrossLen: vertical ? w : h, ss: ss,
                vertical: vertical, adjustValues: adjustValues
            )]
        case .quadArrow:
            return [Self.quadArrowSubpath(w: w, h: h, ss: ss, hc: hc, vc: vc, adjustValues: adjustValues)]
        case .bentArrow:
            return [Self.bentArrowSubpath(w: w, h: h, ss: ss, vc: vc, adjustValues: adjustValues)]
        case .uturnArrow:
            return [Self.uturnArrowSubpath(w: w, h: h, ss: ss, adjustValues: adjustValues)]
        case .curvedRightArrow:
            return Self.curvedRightArrowSubpaths(w: w, h: h, ss: ss, adjustValues: adjustValues)
        case .curvedLeftArrow:
            return Self.curvedRightArrowSubpaths(w: w, h: h, ss: ss, adjustValues: adjustValues)
                .map { Self.mapSubpath($0) { ResolvedPoint(x: w - $0.x, y: $0.y) } }
        case .curvedDownArrow:
            return Self.curvedRightArrowSubpaths(w: h, h: w, ss: ss, adjustValues: adjustValues)
                .map { Self.mapSubpath($0) { ResolvedPoint(x: $0.y, y: $0.x) } }
        case .curvedUpArrow:
            return Self.curvedRightArrowSubpaths(w: h, h: w, ss: ss, adjustValues: adjustValues)
                .map { Self.mapSubpath($0) { ResolvedPoint(x: $0.y, y: h - $0.x) } }
        case .notchedRightArrow:
            let maxA2 = (ss > 0.0) ? (100_000.0 * w / ss) : 100_000.0
            let a1 = adj("adj1", default: 50_000, min: 0, max: 100_000)
            let dy = h * a1 / 200_000.0
            let dx = min(w, ss * adj("adj2", default: 50_000, min: 0, max: maxA2) / 100_000.0)
            let x2 = w - dx
            let x1 = min(x2, dx * a1 / 100_000.0)
            return [Self.polygonSubpath([
                ResolvedPoint(x: 0, y: vc - dy), ResolvedPoint(x: x2, y: vc - dy),
                ResolvedPoint(x: x2, y: 0), ResolvedPoint(x: w, y: vc),
                ResolvedPoint(x: x2, y: h), ResolvedPoint(x: x2, y: vc + dy),
                ResolvedPoint(x: 0, y: vc + dy), ResolvedPoint(x: x1, y: vc)
            ])]
        case .stripedRightArrow:
            return [Self.stripedRightArrowSubpath(w: w, h: h, ss: ss, vc: vc, adjustValues: adjustValues)]
        default:
            return nil
        }
    }

    func resolveDecorativeMathOrAction(
        w: Double,
        h: Double,
        adjustValues: [String: Double]
    ) -> [ResolvedSubpath] {
        if let rectVar = resolveSnipRoundOrFramePreset(w: w, h: h, adjustValues: adjustValues) {
            return rectVar
        }
        if let deco = resolveDecorativeOrWavePreset(w: w, h: h, adjustValues: adjustValues) {
            return deco
        }
        if let math = resolveMathPreset(w: w, h: h, adjustValues: adjustValues) {
            return math
        }
        if let sectorOrCallout = resolveSectorOrCalloutPreset(w: w, h: h, adjustValues: adjustValues) {
            return sectorOrCallout
        }
        return resolveActionButtonPreset(w: w, h: h)
    }

    private func resolveSnipRoundOrFramePreset(
        w: Double,
        h: Double,
        adjustValues: [String: Double]
    ) -> [ResolvedSubpath]? {
        let ss = min(w, h)
        func adj(_ key: String = "adj", default def: Double, min lo: Double, max hi: Double) -> Double {
            Self.clampedAdj(adjustValues, key: key, default: def, min: lo, max: hi)
        }

        switch self {
        case .snip2SameRect:
            let d1 = ss * adj("adj1", default: 16_667, min: 0, max: 50_000) / 100_000.0
            let d2 = ss * adj("adj2", default: 0, min: 0, max: 50_000) / 100_000.0
            return [Self.polygonSubpath([
                ResolvedPoint(x: d1, y: 0), ResolvedPoint(x: w - d1, y: 0), ResolvedPoint(x: w, y: d1),
                ResolvedPoint(x: w, y: h - d2), ResolvedPoint(x: w - d2, y: h), ResolvedPoint(x: d2, y: h),
                ResolvedPoint(x: 0, y: h - d2), ResolvedPoint(x: 0, y: d1)
            ])]
        case .snip2DiagRect:
            let d1 = ss * adj("adj1", default: 0, min: 0, max: 50_000) / 100_000.0
            let d2 = ss * adj("adj2", default: 16_667, min: 0, max: 50_000) / 100_000.0
            return [Self.polygonSubpath([
                ResolvedPoint(x: d1, y: 0), ResolvedPoint(x: w - d2, y: 0), ResolvedPoint(x: w, y: d2),
                ResolvedPoint(x: w, y: h - d1), ResolvedPoint(x: w - d1, y: h), ResolvedPoint(x: d2, y: h),
                ResolvedPoint(x: 0, y: h - d2), ResolvedPoint(x: 0, y: d1)
            ])]
        case .snipRoundRect:
            let r1 = ss * adj("adj1", default: 16_667, min: 0, max: 50_000) / 100_000.0
            let d2 = ss * adj("adj2", default: 16_667, min: 0, max: 50_000) / 100_000.0
            var ops: [ResolvedPathOp] = [
                .moveTo(ResolvedPoint(x: r1, y: 0)), .lineTo(ResolvedPoint(x: w - d2, y: 0)),
                .lineTo(ResolvedPoint(x: w, y: d2)), .lineTo(ResolvedPoint(x: w, y: h)),
                .lineTo(ResolvedPoint(x: 0, y: h)), .lineTo(ResolvedPoint(x: 0, y: r1))
            ]
            if r1 > 0.0 {
                DrawingMLArcBuilder.appendCenteredParametricArc(
                    to: &ops, cx: r1, cy: r1, rx: r1, ry: r1, startPsi: .pi, deltaPsi: .pi * 0.5, startAction: .continueFromCurrent
                )
            }
            ops.append(.close)
            return [ResolvedSubpath(operations: ops)]
        case .round1Rect:
            let r = ss * adj(default: 16_667, min: 0, max: 50_000) / 100_000.0
            return [Self.roundedCornersRectSubpath(w: w, h: h, rTL: 0, rTR: r, rBR: 0, rBL: 0)]
        case .round2SameRect:
            let r1 = ss * adj("adj1", default: 16_667, min: 0, max: 50_000) / 100_000.0
            let r2 = ss * adj("adj2", default: 0, min: 0, max: 50_000) / 100_000.0
            return [Self.roundedCornersRectSubpath(w: w, h: h, rTL: r1, rTR: r1, rBR: r2, rBL: r2)]
        case .round2DiagRect:
            let r1 = ss * adj("adj1", default: 16_667, min: 0, max: 50_000) / 100_000.0
            let r2 = ss * adj("adj2", default: 0, min: 0, max: 50_000) / 100_000.0
            return [Self.roundedCornersRectSubpath(w: w, h: h, rTL: r1, rTR: r2, rBR: r1, rBL: r2)]
        case .foldedCorner:
            return Self.foldedCornerSubpaths(w: w, h: h, dy: ss * adj(default: 16_667, min: 0, max: 50_000) / 100_000.0)
        case .frame:
            return [Self.frameSubpath(w: w, h: h, t: ss * adj("adj1", default: 12_500, min: 0, max: 50_000) / 100_000.0)]
        case .halfFrame:
            return [Self.halfFrameSubpath(w: w, h: h, ss: ss, adjustValues: adjustValues)]
        case .plaque:
            return [Self.plaqueSubpath(w: w, h: h, r: ss * adj(default: 16_667, min: 0, max: 50_000) / 100_000.0)]
        default:
            return nil
        }
    }

    private func resolveDecorativeOrWavePreset(
        w: Double,
        h: Double,
        adjustValues: [String: Double]
    ) -> [ResolvedSubpath]? {
        let (hc, vc) = (w * 0.5, h * 0.5)
        switch self {
        case .teardrop:
            let a = Self.clampedAdj(adjustValues, default: 100_000, min: 0, max: 200_000)
            return [Self.teardropSubpath(w: w, h: h, hc: hc, vc: vc, adj: a)]
        case .moon:
            let a = Self.clampedAdj(adjustValues, default: 50_000, min: 0, max: 87_500)
            return [Self.moonSubpath(w: w, h: h, vc: vc, adj: a)]
        case .sun:
            let a = Self.clampedAdj(adjustValues, default: 25_000, min: 12_500, max: 43_750)
            return [Self.sunSubpath(hc: hc, vc: vc, adj: a)]
        case .noSmoking:
            let a = Self.clampedAdj(adjustValues, default: 18_750, min: 0, max: 33_333)
            return [Self.noSmokingSubpath(hc: hc, vc: vc, adj: a)]
        case .ribbon2:
            return Self.ribbon2Subpaths(w: w, h: h, adjustValues: adjustValues)
        case .wave:
            return [Self.waveSubpath(w: w, h: h, isDouble: false, adjustValues: adjustValues)]
        case .doubleWave:
            return [Self.waveSubpath(w: w, h: h, isDouble: true, adjustValues: adjustValues)]
        default:
            return nil
        }
    }

    private func resolveMathPreset(
        w: Double,
        h: Double,
        adjustValues: [String: Double]
    ) -> [ResolvedSubpath]? {
        let (hc, vc) = (w * 0.5, h * 0.5)
        switch self {
        case .mathPlus:
            let a = Self.clampedAdj(adjustValues, key: "adj1", default: 23_520, min: 2_000, max: 60_000)
            let (armW, armH, mx, my) = (w * a / 200_000.0, h * a / 200_000.0, w * 0.147, h * 0.147)
            return [Self.polygonSubpath([
                ResolvedPoint(x: hc - armW, y: my), ResolvedPoint(x: hc + armW, y: my),
                ResolvedPoint(x: hc + armW, y: vc - armH), ResolvedPoint(x: w - mx, y: vc - armH),
                ResolvedPoint(x: w - mx, y: vc + armH), ResolvedPoint(x: hc + armW, y: vc + armH),
                ResolvedPoint(x: hc + armW, y: h - my), ResolvedPoint(x: hc - armW, y: h - my),
                ResolvedPoint(x: hc - armW, y: vc + armH), ResolvedPoint(x: mx, y: vc + armH),
                ResolvedPoint(x: mx, y: vc - armH), ResolvedPoint(x: hc - armW, y: vc - armH)
            ])]
        case .mathMinus:
            let dy = h * Self.clampedAdj(adjustValues, key: "adj1", default: 23_520, min: 0, max: 100_000) / 200_000.0
            let (x1, x2) = (w * 0.147, w * 0.853)
            return [Self.polygonSubpath([
                ResolvedPoint(x: x1, y: vc - dy), ResolvedPoint(x: x2, y: vc - dy),
                ResolvedPoint(x: x2, y: vc + dy), ResolvedPoint(x: x1, y: vc + dy)
            ])]
        case .mathMultiply:
            let r = Self.clampedAdj(adjustValues, key: "adj1", default: 23_520, min: 2_000, max: 50_000) / 100_000.0
            let arm = max(r + 0.05, 0.97)
            let s = 1.0 / 2.0.squareRoot()
            let cross: [(Double, Double)] = [
                (r, -arm), (r, -r), (arm, -r), (arm, r), (r, r), (r, arm),
                (-r, arm), (-r, r), (-arm, r), (-arm, -r), (-r, -r), (-r, -arm)
            ]
            return [Self.polygonSubpath(cross.map { ux, uy in
                ResolvedPoint(x: hc + hc * (ux - uy) * s, y: vc + vc * (ux + uy) * s)
            })]
        case .mathDivide:
            return [Self.mathDivideSubpath(w: w, h: h, hc: hc, vc: vc, adjustValues: adjustValues)]
        case .mathEqual:
            let bh = h * Self.clampedAdj(adjustValues, key: "adj1", default: 23_520, min: 2_000, max: 35_000) / 100_000.0
            let hg = h * Self.clampedAdj(adjustValues, key: "adj2", default: 11_760, min: 0, max: 30_000) / 200_000.0
            let (x1, x2) = (w * 0.147, w * 0.853)
            var ops: [ResolvedPathOp] = []
            Self.appendClosedPolygon(to: &ops, points: [
                ResolvedPoint(x: x1, y: vc - hg - bh), ResolvedPoint(x: x2, y: vc - hg - bh),
                ResolvedPoint(x: x2, y: vc - hg), ResolvedPoint(x: x1, y: vc - hg)
            ])
            Self.appendClosedPolygon(to: &ops, points: [
                ResolvedPoint(x: x1, y: vc + hg), ResolvedPoint(x: x2, y: vc + hg),
                ResolvedPoint(x: x2, y: vc + hg + bh), ResolvedPoint(x: x1, y: vc + hg + bh)
            ])
            return [ResolvedSubpath(operations: ops)]
        case .mathNotEqual:
            return [Self.mathNotEqualSubpath(w: w, h: h, hc: hc, vc: vc, adjustValues: adjustValues)]
        default:
            return nil
        }
    }

    private func resolveSectorOrCalloutPreset(
        w: Double,
        h: Double,
        adjustValues: [String: Double]
    ) -> [ResolvedSubpath]? {
        let (ss, hc, vc) = (min(w, h), w * 0.5, h * 0.5)
        switch self {
        case .pie, .blockArc, .chord, .arc:
            return Self.circularSectorSubpaths(kind: self, w: w, h: h, adjustValues: adjustValues)
        case .wedgeRectCallout, .wedgeRoundRectCallout:
            let a1 = DrawingMLUnits.sanitize(adjustValues["adj1"] ?? -20_833.0)
            let a2 = DrawingMLUnits.sanitize(adjustValues["adj2"] ?? 62_500.0)
            let radius = (self == .wedgeRoundRectCallout)
                ? (ss * Self.clampedAdj(adjustValues, key: "adj3", default: 16_667, min: 0, max: 50_000) / 100_000.0)
                : 0.0
            let tip = ResolvedPoint(x: hc + w * a1 / 100_000.0, y: vc + h * a2 / 100_000.0)
            return [Self.wedgeCalloutSubpath(w: w, h: h, radius: radius, tip: tip)]
        case .cloud:
            return [Self.cloudSubpath(w: w, h: h)]
        default:
            return nil
        }
    }

    private func resolveActionButtonPreset(w: Double, h: Double) -> [ResolvedSubpath] {
        let base = Self.polygonSubpath([
            ResolvedPoint(x: 0, y: 0), ResolvedPoint(x: w, y: 0),
            ResolvedPoint(x: w, y: h), ResolvedPoint(x: 0, y: h)
        ])
        let s = min(w, h)
        guard s > 1e-4 else { return [base] }
        let (cx, cy) = (w * 0.5, h * 0.5)
        func pt(_ nx: Double, _ ny: Double) -> ResolvedPoint {
            ResolvedPoint(x: cx + nx * s, y: cy + ny * s)
        }

        switch self {
        case .actionButtonBackPrevious:
            return [base, Self.polygonSubpath([pt(-0.30, 0), pt(0.24, -0.30), pt(0.24, 0.30)], fillMode: .darken)]
        case .actionButtonForwardNext:
            return [base, Self.polygonSubpath([pt(0.30, 0), pt(-0.24, -0.30), pt(-0.24, 0.30)], fillMode: .darken)]
        case .actionButtonBeginning:
            var ops: [ResolvedPathOp] = []
            Self.appendClosedPolygon(to: &ops, points: [pt(-0.30, -0.30), pt(-0.18, -0.30), pt(-0.18, 0.30), pt(-0.30, 0.30)])
            Self.appendClosedPolygon(to: &ops, points: [pt(-0.12, 0), pt(0.30, -0.30), pt(0.30, 0.30)])
            return [base, ResolvedSubpath(operations: ops, fillMode: .darken, stroke: true)]
        case .actionButtonEnd:
            var ops: [ResolvedPathOp] = []
            Self.appendClosedPolygon(to: &ops, points: [pt(0.12, 0), pt(-0.30, -0.30), pt(-0.30, 0.30)])
            Self.appendClosedPolygon(to: &ops, points: [pt(0.18, -0.30), pt(0.30, -0.30), pt(0.30, 0.30), pt(0.18, 0.30)])
            return [base, ResolvedSubpath(operations: ops, fillMode: .darken, stroke: true)]
        case .actionButtonHome:
            let roof = Self.polygonSubpath([pt(0, -0.32), pt(0.34, 0.02), pt(-0.34, 0.02)], fillMode: .darken)
            let house = Self.polygonSubpath([
                pt(-0.22, 0.02), pt(0.22, 0.02), pt(0.22, 0.32), pt(0.06, 0.32),
                pt(0.06, 0.12), pt(-0.06, 0.12), pt(-0.06, 0.32), pt(-0.22, 0.32)
            ], fillMode: .darkenLess)
            return [base, house, roof]
        case .actionButtonInformation:
            return [base] + Self.actionButtonInfoIcons(cx: cx, cy: cy, s: s)
        case .actionButtonHelp:
            return [base] + Self.actionButtonHelpIcons(cx: cx, cy: cy, s: s)
        case .actionButtonReturn:
            return [base, Self.actionButtonReturnIcon(pt: pt)]
        case .actionButtonDocument:
            let page = Self.polygonSubpath([
                pt(-0.22, -0.30), pt(0.08, -0.30), pt(0.22, -0.16), pt(0.22, 0.30), pt(-0.22, 0.30)
            ], fillMode: .darken)
            let fold = Self.polygonSubpath([pt(0.08, -0.30), pt(0.08, -0.16), pt(0.22, -0.16)], fillMode: .darkenLess)
            return [base, page, fold]
        case .actionButtonSound:
            let cone = Self.polygonSubpath([
                pt(-0.28, -0.10), pt(-0.12, -0.10), pt(0.08, -0.28),
                pt(0.08, 0.28), pt(-0.12, 0.10), pt(-0.28, 0.10)
            ], fillMode: .darken)
            let waves = ResolvedSubpath(operations: [
                .moveTo(pt(0.16, -0.14)), .lineTo(pt(0.28, -0.22)),
                .moveTo(pt(0.16, 0.0)), .lineTo(pt(0.30, 0.0)),
                .moveTo(pt(0.16, 0.14)), .lineTo(pt(0.28, 0.22))
            ], fillMode: .none, stroke: true)
            return [base, cone, waves]
        case .actionButtonMovie:
            return [base, Self.polygonSubpath([
                pt(-0.30, -0.18), pt(0.10, -0.18), pt(0.10, -0.06), pt(0.28, -0.18),
                pt(0.28, 0.18), pt(0.10, 0.06), pt(0.10, 0.18), pt(-0.30, 0.18)
            ], fillMode: .darken)]
        default:
            return [base]
        }
    }
}
