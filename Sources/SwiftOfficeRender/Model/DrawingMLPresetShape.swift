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

// MARK: - Preset Geometries (`a:prstGeom` Engine & Complete ECMA-376 Catalog)

public enum DrawingMLPresetShape: String, Sendable, Hashable, Codable, CaseIterable {
    // Foundational Shapes
    case line, rect, roundRect, snip1Rect, ellipse, triangle, rtTriangle
    case parallelogram, trapezoid, diamond, pentagon, hexagon, heptagon
    case octagon, decagon, dodecagon, plus, donut, chevron, homePlate
    case rightArrow, leftArrow, upArrow, downArrow, heart, lightningBolt
    case corner, lShape, L, diagStripe, bevel, cube, funnel, gear6, gear9

    // Flowchart Shapes
    case flowChartProcess, flowChartDecision, flowChartTerminator
    case flowChartData, flowChartInputOutput, flowChartDocument
    case flowChartPredefinedProcess, flowChartManualInput
    case flowChartPreparation, flowChartConnector, flowChartMagneticDisk, can

    // Stars
    case star4, star5, star6, star7, star8, star10, star12, star16, star24, star32

    // Brackets & Braces
    case leftBracket, rightBracket, leftBrace, rightBrace, bracketPair, bracePair

    // Extended Arrows
    case leftRightArrow, upDownArrow, quadArrow, bentArrow, uturnArrow
    case curvedRightArrow, curvedLeftArrow, curvedUpArrow, curvedDownArrow
    case notchedRightArrow, stripedRightArrow

    // Snip / Round Rectangles, Decorative & Math Shapes
    case snip2SameRect, snip2DiagRect, snipRoundRect
    case round1Rect, round2SameRect, round2DiagRect
    case foldedCorner, frame, halfFrame, plaque
    case teardrop, moon, sun, noSmoking, ribbon2, wave, doubleWave
    case mathPlus, mathMinus, mathMultiply, mathDivide, mathEqual, mathNotEqual

    // Circular Sectors & Callouts
    case pie, blockArc, chord, arc, wedgeRoundRectCallout, wedgeRectCallout, cloud

    // Action Buttons
    case actionButtonBlank, actionButtonHome, actionButtonHelp, actionButtonInformation
    case actionButtonForwardNext, actionButtonBackPrevious, actionButtonEnd, actionButtonBeginning
    case actionButtonReturn, actionButtonDocument, actionButtonSound, actionButtonMovie
}

extension DrawingMLPresetShape {
    /// Resolves the preset geometry into platform-neutral `[ResolvedSubpath]`.
    public func resolveSubpaths(
        width rawWidth: Double,
        height rawHeight: Double,
        adjustValues: [String: Double] = [:]
    ) -> [ResolvedSubpath] {
        let w = max(0.0, DrawingMLUnits.sanitize(rawWidth))
        let h = max(0.0, DrawingMLUnits.sanitize(rawHeight))
        if let basic = resolveFoundationalOrPolygon(w: w, h: h, adjustValues: adjustValues) {
            return basic
        }
        if let flowOrStar = resolveFlowchartStarOrBracket(w: w, h: h, adjustValues: adjustValues) {
            return flowOrStar
        }
        if let arrow = resolveArrowPreset(w: w, h: h, adjustValues: adjustValues) {
            return arrow
        }
        return resolveDecorativeMathOrAction(w: w, h: h, adjustValues: adjustValues)
    }

    public func resolvePathOps(
        width: Double,
        height: Double,
        adjustValues: [String: Double] = [:]
    ) -> [ResolvedPathOp] {
        resolveSubpaths(width: width, height: height, adjustValues: adjustValues)
            .flattenedOperations()
    }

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
        default:
            return resolveExtendedTextRect(w: w, h: h, ss: ss, adjustValues: adjustValues)
        }
    }

    private func resolveExtendedTextRect(
        w: Double,
        h: Double,
        ss: Double,
        adjustValues: [String: Double]
    ) -> ResolvedRect {
        switch self {
        case .can:
            let a = min(max(adjustValues["adj"] ?? 25_000.0, 0.0), 100_000.0)
            let capH = min(h * 0.5, ss * a / 100_000.0)
            return ResolvedRect(x: 0.0, y: capH, width: w, height: max(0.0, h - 1.5 * capH))
        case .frame:
            let a = min(max(adjustValues["adj1"] ?? 12_500.0, 0.0), 50_000.0)
            let t = ss * a / 100_000.0
            return ResolvedRect(x: t, y: t, width: max(0.0, w - 2.0 * t), height: max(0.0, h - 2.0 * t))
        case .bevel:
            let a = min(max(adjustValues["adj"] ?? 12_500.0, 0.0), 50_000.0)
            let t = ss * a / 100_000.0
            return ResolvedRect(x: t, y: t, width: max(0.0, w - 2.0 * t), height: max(0.0, h - 2.0 * t))
        case .cube:
            let a = min(max(adjustValues["adj"] ?? 25_000.0, 0.0), 100_000.0)
            let d = min(ss, ss * a / 100_000.0)
            return ResolvedRect(x: 0.0, y: d, width: max(0.0, w - d), height: max(0.0, h - d))
        case .corner, .lShape, .L:
            let a1 = min(max(adjustValues["adj1"] ?? 50_000.0, 0.0), 100_000.0)
            let dy = min(h, ss * a1 / 100_000.0)
            return ResolvedRect(x: 0.0, y: h - dy, width: w, height: dy)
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

    @inline(__always)
    static func clampedAdj(
        _ adjustValues: [String: Double],
        key: String = "adj",
        default defaultValue: Double,
        min minVal: Double,
        max maxVal: Double
    ) -> Double {
        let v = adjustValues[key] ?? defaultValue
        return Swift.min(Swift.max(DrawingMLUnits.sanitize(v), minVal), maxVal)
    }
}

// MARK: - Foundational, Polygon, Flowchart, Star & Bracket Resolvers

extension DrawingMLPresetShape {
    fileprivate func resolveFoundationalOrPolygon(
        w: Double,
        h: Double,
        adjustValues: [String: Double]
    ) -> [ResolvedSubpath]? {
        let (ss, hc, vc) = (min(w, h), w * 0.5, h * 0.5)
        func adj(_ key: String = "adj", default def: Double, min lo: Double, max hi: Double) -> Double {
            Self.clampedAdj(adjustValues, key: key, default: def, min: lo, max: hi)
        }

        switch self {
        case .line:
            let ops: [ResolvedPathOp] = [.moveTo(ResolvedPoint(x: 0, y: 0)), .lineTo(ResolvedPoint(x: w, y: h))]
            return [ResolvedSubpath(operations: ops, fillMode: .none, stroke: true)]
        case .rect, .flowChartProcess, .actionButtonBlank:
            return [Self.polygonSubpath([
                ResolvedPoint(x: 0, y: 0), ResolvedPoint(x: w, y: 0),
                ResolvedPoint(x: w, y: h), ResolvedPoint(x: 0, y: h)
            ])]
        case .roundRect:
            let r = ss * adj(default: 16_667, min: 0, max: 50_000) / 100_000.0
            return [Self.roundedCornersRectSubpath(w: w, h: h, rTL: r, rTR: r, rBR: r, rBL: r)]
        case .snip1Rect:
            let d = ss * adj(default: 16_667, min: 0, max: 50_000) / 100_000.0
            return [Self.polygonSubpath([
                ResolvedPoint(x: 0, y: 0), ResolvedPoint(x: w - d, y: 0),
                ResolvedPoint(x: w, y: d), ResolvedPoint(x: w, y: h), ResolvedPoint(x: 0, y: h)
            ])]
        case .ellipse, .flowChartConnector:
            var ops: [ResolvedPathOp] = []
            DrawingMLArcBuilder.appendCenteredParametricArc(
                to: &ops, cx: hc, cy: vc, rx: hc, ry: vc, startPsi: 0.0, deltaPsi: 2.0 * .pi, startAction: .moveTo
            )
            ops.append(.close)
            return [ResolvedSubpath(operations: ops)]
        case .triangle:
            let xTop = w * adj(default: 50_000, min: 0, max: 100_000) / 100_000.0
            return [Self.polygonSubpath([ResolvedPoint(x: xTop, y: 0), ResolvedPoint(x: w, y: h), ResolvedPoint(x: 0, y: h)])]
        case .rtTriangle:
            return [Self.polygonSubpath([ResolvedPoint(x: 0, y: 0), ResolvedPoint(x: w, y: h), ResolvedPoint(x: 0, y: h)])]
        case .parallelogram:
            let maxAdj = (ss > 0) ? (100_000.0 * w / ss) : 100_000.0
            let dx = ss * adj(default: 25_000, min: 0, max: maxAdj) / 100_000.0
            return [Self.polygonSubpath([
                ResolvedPoint(x: dx, y: 0), ResolvedPoint(x: w, y: 0),
                ResolvedPoint(x: w - dx, y: h), ResolvedPoint(x: 0, y: h)
            ])]
        case .trapezoid:
            let maxAdj = (ss > 0) ? (50_000.0 * w / ss) : 50_000.0
            let dx = ss * adj(default: 25_000, min: 0, max: maxAdj) / 100_000.0
            return [Self.polygonSubpath([
                ResolvedPoint(x: dx, y: 0), ResolvedPoint(x: w - dx, y: 0),
                ResolvedPoint(x: w, y: h), ResolvedPoint(x: 0, y: h)
            ])]
        case .diamond, .flowChartDecision:
            return [Self.polygonSubpath([
                ResolvedPoint(x: hc, y: 0), ResolvedPoint(x: w, y: vc),
                ResolvedPoint(x: hc, y: h), ResolvedPoint(x: 0, y: vc)
            ])]
        default:
            return resolvePolygonOrBadge(w: w, h: h, adjustValues: adjustValues)
        }
    }

    private func resolvePolygonOrBadge(
        w: Double,
        h: Double,
        adjustValues: [String: Double]
    ) -> [ResolvedSubpath]? {
        let (ss, hc, vc) = (min(w, h), w * 0.5, h * 0.5)
        func adj(_ key: String = "adj", default def: Double, min lo: Double, max hi: Double) -> Double {
            Self.clampedAdj(adjustValues, key: key, default: def, min: lo, max: hi)
        }

        switch self {
        case .pentagon: return [Self.regularPolygonSubpath(sides: 5, w: w, h: h)]
        case .heptagon: return [Self.regularPolygonSubpath(sides: 7, w: w, h: h)]
        case .decagon: return [Self.regularPolygonSubpath(sides: 10, w: w, h: h)]
        case .dodecagon: return [Self.regularPolygonSubpath(sides: 12, w: w, h: h)]
        case .hexagon:
            let maxAdj = (ss > 0) ? (50_000.0 * w / ss) : 50_000.0
            let dx = ss * adj(default: 25_000, min: 0, max: maxAdj) / 100_000.0
            return [Self.polygonSubpath([
                ResolvedPoint(x: dx, y: 0), ResolvedPoint(x: w - dx, y: 0), ResolvedPoint(x: w, y: vc),
                ResolvedPoint(x: w - dx, y: h), ResolvedPoint(x: dx, y: h), ResolvedPoint(x: 0, y: vc)
            ])]
        case .octagon:
            let d = ss * adj(default: 29_289, min: 0, max: 50_000) / 100_000.0
            return [Self.polygonSubpath([
                ResolvedPoint(x: d, y: 0), ResolvedPoint(x: w - d, y: 0), ResolvedPoint(x: w, y: d),
                ResolvedPoint(x: w, y: h - d), ResolvedPoint(x: w - d, y: h), ResolvedPoint(x: d, y: h),
                ResolvedPoint(x: 0, y: h - d), ResolvedPoint(x: 0, y: d)
            ])]
        case .plus:
            let d = ss * adj(default: 25_000, min: 0, max: 50_000) / 100_000.0
            let (x1, x2, y1, y2) = (d, w - d, d, h - d)
            return [Self.polygonSubpath([
                ResolvedPoint(x: x1, y: 0), ResolvedPoint(x: x2, y: 0), ResolvedPoint(x: x2, y: y1),
                ResolvedPoint(x: w, y: y1), ResolvedPoint(x: w, y: y2), ResolvedPoint(x: x2, y: y2),
                ResolvedPoint(x: x2, y: h), ResolvedPoint(x: x1, y: h), ResolvedPoint(x: x1, y: y2),
                ResolvedPoint(x: 0, y: y2), ResolvedPoint(x: 0, y: y1), ResolvedPoint(x: x1, y: y1)
            ])]
        case .donut:
            return [Self.donutSubpath(w: w, h: h, dr: ss * adj(default: 25_000, min: 0, max: 50_000) / 100_000.0)]
        case .chevron:
            let maxAdj = (ss > 0) ? (100_000.0 * w / ss) : 100_000.0
            let dx = min(w, ss * adj(default: 50_000, min: 0, max: maxAdj) / 100_000.0)
            return [Self.polygonSubpath([
                ResolvedPoint(x: 0, y: 0), ResolvedPoint(x: w - dx, y: 0), ResolvedPoint(x: w, y: vc),
                ResolvedPoint(x: w - dx, y: h), ResolvedPoint(x: 0, y: h), ResolvedPoint(x: dx, y: vc)
            ])]
        case .homePlate:
            let maxAdj = (ss > 0) ? (100_000.0 * w / ss) : 100_000.0
            let dx = min(w, ss * adj(default: 50_000, min: 0, max: maxAdj) / 100_000.0)
            return [Self.polygonSubpath([
                ResolvedPoint(x: 0, y: 0), ResolvedPoint(x: w - dx, y: 0), ResolvedPoint(x: w, y: vc),
                ResolvedPoint(x: w - dx, y: h), ResolvedPoint(x: 0, y: h)
            ])]
        case .heart:
            return [Self.heartSubpath(w: w, h: h, hc: hc)]
        case .lightningBolt:
            return [Self.lightningBoltSubpath(w: w, h: h)]
        default:
            return resolveStructuralPreset(w: w, h: h, adjustValues: adjustValues)
        }
    }

    private func resolveStructuralPreset(
        w: Double,
        h: Double,
        adjustValues: [String: Double]
    ) -> [ResolvedSubpath]? {
        let ss = min(w, h)
        func adj(_ key: String = "adj", default def: Double, min lo: Double, max hi: Double) -> Double {
            Self.clampedAdj(adjustValues, key: key, default: def, min: lo, max: hi)
        }

        switch self {
        case .corner, .lShape, .L:
            let maxA1 = (ss > 0) ? (100_000.0 * h / ss) : 100_000.0
            let maxA2 = (ss > 0) ? (100_000.0 * w / ss) : 100_000.0
            let dy = min(h, ss * adj("adj1", default: 50_000, min: 0, max: maxA1) / 100_000.0)
            let x1 = min(w, ss * adj("adj2", default: 50_000, min: 0, max: maxA2) / 100_000.0)
            let y1 = h - dy
            return [Self.polygonSubpath([
                ResolvedPoint(x: 0, y: 0), ResolvedPoint(x: x1, y: 0),
                ResolvedPoint(x: x1, y: y1), ResolvedPoint(x: w, y: y1),
                ResolvedPoint(x: w, y: h), ResolvedPoint(x: 0, y: h)
            ])]
        case .diagStripe:
            let a = adj(default: 50_000, min: 0, max: 100_000)
            let (x1, y1) = (w * a / 100_000.0, h * a / 100_000.0)
            return [Self.polygonSubpath([
                ResolvedPoint(x: 0, y: y1), ResolvedPoint(x: x1, y: 0),
                ResolvedPoint(x: w, y: 0), ResolvedPoint(x: 0, y: h)
            ])]
        case .bevel:
            let t = ss * adj(default: 12_500, min: 0, max: 50_000) / 100_000.0
            return Self.bevelSubpaths(w: w, h: h, thickness: t)
        case .cube:
            let maxA = (ss > 0) ? (100_000.0 * ss / ss) : 100_000.0
            let d = min(ss, ss * adj(default: 25_000, min: 0, max: maxA) / 100_000.0)
            return Self.cubeSubpaths(w: w, h: h, depth: d)
        case .funnel:
            return [Self.funnelSubpath(w: w, h: h)]
        case .gear6:
            return [Self.gearSubpath(teeth: 6, w: w, h: h, adjustValues: adjustValues)]
        case .gear9:
            return [Self.gearSubpath(teeth: 9, w: w, h: h, adjustValues: adjustValues)]
        default:
            return nil
        }
    }

    fileprivate func resolveFlowchartStarOrBracket(
        w: Double,
        h: Double,
        adjustValues: [String: Double]
    ) -> [ResolvedSubpath]? {
        if let flow = resolveFlowchartPreset(w: w, h: h, adjustValues: adjustValues) {
            return flow
        }
        if let star = resolveStarPreset(w: w, h: h, adjustValues: adjustValues) {
            return star
        }
        return resolveBracketOrBracePreset(w: w, h: h, adjustValues: adjustValues)
    }

    private func resolveFlowchartPreset(
        w: Double,
        h: Double,
        adjustValues: [String: Double]
    ) -> [ResolvedSubpath]? {
        let (ss, vc) = (min(w, h), h * 0.5)
        switch self {
        case .flowChartTerminator:
            return [Self.terminatorSubpath(w: w, h: h)]
        case .flowChartData, .flowChartInputOutput:
            let dx = w / 5.0
            return [Self.polygonSubpath([
                ResolvedPoint(x: dx, y: 0), ResolvedPoint(x: w, y: 0),
                ResolvedPoint(x: w - dx, y: h), ResolvedPoint(x: 0, y: h)
            ])]
        case .flowChartDocument:
            let (sX, sY) = (w / 21_600.0, h / 21_600.0)
            return [ResolvedSubpath(operations: [
                .moveTo(ResolvedPoint(x: 0, y: 0)),
                .lineTo(ResolvedPoint(x: w, y: 0)),
                .lineTo(ResolvedPoint(x: w, y: 17_380.0 * sY)),
                .cubicTo(
                    control1: ResolvedPoint(x: 10_800.0 * sX, y: 17_250.0 * sY),
                    control2: ResolvedPoint(x: 11_042.0 * sX, y: 24_250.0 * sY),
                    end: ResolvedPoint(x: 0, y: 20_450.0 * sY)
                ),
                .close
            ])]
        case .flowChartPredefinedProcess:
            let barX = w / 8.0
            let body = Self.polygonSubpath([
                ResolvedPoint(x: 0, y: 0), ResolvedPoint(x: w, y: 0),
                ResolvedPoint(x: w, y: h), ResolvedPoint(x: 0, y: h)
            ])
            let inner = ResolvedSubpath(operations: [
                .moveTo(ResolvedPoint(x: barX, y: 0)), .lineTo(ResolvedPoint(x: barX, y: h)),
                .moveTo(ResolvedPoint(x: w - barX, y: 0)), .lineTo(ResolvedPoint(x: w - barX, y: h))
            ], fillMode: .none, stroke: true)
            return [body, inner]
        case .flowChartManualInput:
            return [Self.polygonSubpath([
                ResolvedPoint(x: 0, y: h / 5.0), ResolvedPoint(x: w, y: 0),
                ResolvedPoint(x: w, y: h), ResolvedPoint(x: 0, y: h)
            ])]
        case .flowChartPreparation:
            let dx = w / 5.0
            return [Self.polygonSubpath([
                ResolvedPoint(x: dx, y: 0), ResolvedPoint(x: w - dx, y: 0), ResolvedPoint(x: w, y: vc),
                ResolvedPoint(x: w - dx, y: h), ResolvedPoint(x: dx, y: h), ResolvedPoint(x: 0, y: vc)
            ])]
        case .flowChartMagneticDisk:
            return Self.cylinderSubpaths(w: w, h: h, capRy: h / 6.0)
        case .can:
            let maxAdj = (ss > 0.0) ? (100_000.0 * h / ss) : 100_000.0
            let a = Self.clampedAdj(adjustValues, default: 25_000, min: 0, max: maxAdj)
            return Self.cylinderSubpaths(w: w, h: h, capRy: min(vc, ss * a / 200_000.0))
        default:
            return nil
        }
    }

    private func resolveStarPreset(
        w: Double,
        h: Double,
        adjustValues: [String: Double]
    ) -> [ResolvedSubpath]? {
        let spec: (Int, Double)? = switch self {
        case .star4: (4, 12_500)
        case .star5: (5, 19_098)
        case .star6: (6, 28_868)
        case .star7: (7, 34_601)
        case .star8: (8, 37_500)
        case .star10: (10, 42_533)
        case .star12: (12, 37_500)
        case .star16: (16, 37_500)
        case .star24: (24, 37_500)
        case .star32: (32, 37_500)
        default: nil
        }
        guard let (pts, defAdj) = spec else { return nil }
        let a = Self.clampedAdj(adjustValues, default: defAdj, min: 0, max: 50_000)
        return [Self.starSubpath(points: pts, w: w, h: h, adj: a)]
    }

    private func resolveBracketOrBracePreset(
        w: Double,
        h: Double,
        adjustValues: [String: Double]
    ) -> [ResolvedSubpath]? {
        let (ss, hc, vc) = (min(w, h), w * 0.5, h * 0.5)
        switch self {
        case .leftBracket, .rightBracket:
            let maxAdj = (ss > 0.0) ? (50_000.0 * h / ss) : 50_000.0
            let ry = min(vc, ss * Self.clampedAdj(adjustValues, default: 8_333, min: 0, max: maxAdj) / 100_000.0)
            let curve = Self.singleBracketCurve(w: w, h: h, ry: ry, isLeft: self == .leftBracket)
            return [
                ResolvedSubpath(operations: curve + [.close], fillMode: .norm, stroke: false),
                ResolvedSubpath(operations: curve, fillMode: .none, stroke: true)
            ]
        case .bracketPair:
            let r = ss * Self.clampedAdj(adjustValues, default: 16_667, min: 0, max: 50_000) / 100_000.0
            return Self.bracketPairSubpaths(w: w, h: h, r: r)
        case .leftBrace, .rightBrace:
            let maxA1 = (ss > 0.0) ? (25_000.0 * h / ss) : 25_000.0
            let qy = min(h * 0.25, ss * Self.clampedAdj(adjustValues, key: "adj1", default: 8_333, min: 0, max: maxA1) / 100_000.0)
            let minA2 = (h > 0.0) ? (100_000.0 * (2.0 * qy) / h) : 50_000.0
            let maxA2 = 100_000.0 - minA2
            let a2 = Self.clampedAdj(adjustValues, key: "adj2", default: 50_000, min: min(minA2, maxA2), max: max(minA2, maxA2))
            let isLeft = self == .leftBrace
            let curve = Self.singleBraceCurve(
                xOuter: isLeft ? w : 0.0, xSpine: hc, xTip: isLeft ? 0.0 : w,
                h: h, qy: qy, yTip: h * a2 / 100_000.0, isLeft: isLeft
            )
            return [
                ResolvedSubpath(operations: curve + [.close], fillMode: .norm, stroke: false),
                ResolvedSubpath(operations: curve, fillMode: .none, stroke: true)
            ]
        case .bracePair:
            let q = ss * Self.clampedAdj(adjustValues, default: 8_333, min: 0, max: 25_000) / 100_000.0
            return Self.bracePairSubpaths(w: w, h: h, q: q)
        default:
            return nil
        }
    }
}
