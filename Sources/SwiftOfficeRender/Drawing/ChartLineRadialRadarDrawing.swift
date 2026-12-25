import SwiftOfficeCore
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

// MARK: - Line and Area Charts

extension VisualElements {
    static func expandLineOrAreaChart(
        chart rawChart: OfficeChart,
        isArea: Bool,
        isStacked: Bool,
        isPercent: Bool,
        categoryCount: Int,
        in bounds: OfficeFrame,
        axisFontSize: Double,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> [PageElement] {
        let chart = isPercent ? normalizedPercentChart(rawChart) : rawChart
        let pre = computeLineOrAreaPlottedData(chart: chart, isStacked: isStacked, categoryCount: categoryCount)
        let scale = pre.primaryScale
        let secScale = pre.secondaryScale
        let categories = CategoryAxis(chart, count: categoryCount)

        let (plotRect, axisElements) = layoutVerticalAxes(
            chart: chart, scale: scale, secondaryScale: secScale, categories: categories,
            midCategoryAlignment: isArea, in: bounds, axisFontSize: axisFontSize,
            reserveTopForLabels: chart.showsDataLabels && scale.max > 0,
            reserveBottomForLabels: chart.showsDataLabels && scale.min < 0,
            theme: theme
        )
        var elements = axisElements
        guard plotRect.width > .pt(2), plotRect.height > .pt(2),
              categoryCount > 0, !chart.series.isEmpty else {
            return elements
        }

        let primBaseVal = resolveAxisBaseline(
            scale: scale, crosses: chart.primaryAxisCrosses, crossesAt: chart.primaryAxisCrossesAt
        )
        let primBaseY = mapPlotValue(primBaseVal, scale: scale, plotRect: plotRect, isHorizontal: false)

        var (areaElements, lineElements) = ([PageElement](), [PageElement]())
        var (markerElements, labelElements) = ([PageElement](), [PageElement]())

        for (sIdx, series) in chart.series.enumerated() {
            let useSec = !isStacked && series.usesSecondaryAxis && secScale != nil
            let activeScale = (useSec ? secScale : nil) ?? scale
            let activeBaseVal = useSec
                ? resolveAxisBaseline(scale: activeScale, crosses: chart.secondaryAxisCrosses, crossesAt: chart.secondaryAxisCrossesAt)
                : primBaseVal
            let activeBaseY = mapPlotValue(activeBaseVal, scale: activeScale, plotRect: plotRect, isHorizontal: false)

            renderSingleLineOrAreaSeries(
                series: series, seriesIndex: sIdx, chart: chart, rawChart: rawChart, categories: categories,
                plotted: pre.plottedValues[sIdx], bases: pre.baselineValues[sIdx],
                activeScale: activeScale, activeBaseVal: activeBaseVal, activeBaseY: activeBaseY,
                plotRect: plotRect,
                isArea: isArea, isStacked: isStacked, dataLabelFontSize: dataLabelFontSize, theme: theme,
                areaOut: &areaElements, lineOut: &lineElements, markerOut: &markerElements, labelOut: &labelElements
            )
        }

        elements.append(contentsOf: areaElements)
        if (scale.min < 0 && scale.max > 0) || chart.primaryAxisCrosses != .autoZero || chart.primaryAxisCrossesAt != nil {
            elements.append(.connector(Connector(
                from: OfficePoint(x: plotRect.x, y: primBaseY), to: OfficePoint(x: plotRect.maxX, y: primBaseY),
                geometry: "line", stroke: axisLineStroke(theme: theme), name: "ZeroAxisOverlay"
            )))
        }
        elements.append(contentsOf: lineElements)
        elements.append(contentsOf: markerElements)
        elements.append(contentsOf: labelElements)
        return elements
    }

    private struct LineAreaPrecomputation {
        let plottedValues: [[Double]]
        let baselineValues: [[Double]]
        let primaryScale: AxisScale
        let secondaryScale: AxisScale?
    }

    private static func computeLineOrAreaPlottedData(
        chart: OfficeChart,
        isStacked: Bool,
        categoryCount: Int
    ) -> LineAreaPrecomputation {
        var plottedValues: [[Double]] = []
        var baselineValues: [[Double]] = []
        var (minVal, maxVal) = (0.0, 0.0)

        if isStacked {
            var running = [Double](repeating: 0.0, count: max(1, categoryCount))
            for ser in chart.series {
                var (serPlotted, serBase) = ([Double](), [Double]())
                for cIdx in 0..<min(categoryCount, ser.values.count) {
                    let base = running[cIdx]
                    let next = base + sanitizeValue(ser.values[cIdx])
                    running[cIdx] = next
                    serBase.append(base); serPlotted.append(next)
                    minVal = min(minVal, base, next); maxVal = max(maxVal, base, next)
                }
                baselineValues.append(serBase); plottedValues.append(serPlotted)
            }
            return LineAreaPrecomputation(
                plottedValues: plottedValues, baselineValues: baselineValues,
                primaryScale: valueScale(of: chart, from: minVal, to: maxVal, isSecondary: false), secondaryScale: nil
            )
        }

        let hasPrimary = chart.series.contains { !$0.usesSecondaryAxis }
        var (secMin, secMax, hasSec) = (0.0, 0.0, false)
        for ser in chart.series {
            let clean = Array(ser.values.prefix(categoryCount).map(sanitizeValue))
            plottedValues.append(clean)
            baselineValues.append(Array(repeating: 0.0, count: clean.count))
            if ser.usesSecondaryAxis && hasPrimary {
                hasSec = true
                for v in clean { secMin = min(secMin, v); secMax = max(secMax, v) }
            } else {
                for v in clean { minVal = min(minVal, v); maxVal = max(maxVal, v) }
            }
        }
        return LineAreaPrecomputation(
            plottedValues: plottedValues, baselineValues: baselineValues,
            primaryScale: valueScale(of: chart, from: minVal, to: maxVal, isSecondary: false),
            secondaryScale: hasSec ? valueScale(of: chart, from: secMin, to: secMax, isSecondary: true) : nil
        )
    }

    private static func renderSingleLineOrAreaSeries(
        series: ChartSeries,
        seriesIndex sIdx: Int,
        chart: OfficeChart,
        rawChart: OfficeChart,
        categories: CategoryAxis,
        plotted serPlotted: [Double],
        bases serBase: [Double],
        activeScale: AxisScale,
        activeBaseVal: Double,
        activeBaseY: Length,
        plotRect: OfficeFrame,
        isArea: Bool,
        isStacked: Bool,
        dataLabelFontSize: Double,
        theme: Theme,
        areaOut: inout [PageElement],
        lineOut: inout [PageElement],
        markerOut: inout [PageElement],
        labelOut: inout [PageElement]
    ) {
        guard !serPlotted.isEmpty else { return }
        let color = seriesColor(index: sIdx, explicit: series.color)

        func mapX(_ place: Int) -> Length {
            if isArea {
                if categories.places <= 1 { return plotRect.midX }
                return plotRect.x + Length.pt(Double(place) / Double(categories.places - 1) * plotRect.width.points)
            }
            return plotRect.x + Length.pt(plotRect.width.points / Double(categories.places) * (Double(place) + 0.5))
        }
        let points: [Int: (pt: OfficePoint, base: OfficePoint)] = Dictionary(uniqueKeysWithValues: serPlotted.indices.compactMap { index in
            categories.slot(of: index, isHorizontal: false).map { place in
                let x = mapX(place)
                func y(_ value: Double) -> Length { openPlotValue(value, scale: activeScale, plotRect: plotRect, isHorizontal: false) }
                let base = y(isStacked ? serBase[index] : activeBaseVal)
                return (index, (OfficePoint(x: x, y: y(serPlotted[index])), OfficePoint(x: x, y: base)))
            }
        })
        let lines = lines(
            through: categories.order.filter { points[$0] != nil }, of: series, in: chart, kind: series.seriesKind ?? chart.kind
        )
        let lineStroke = OfficeStrokeStyle(width: .pt(isArea ? 2.0 : 2.25), color: color)
        for line in lines {
            let upper = line.compactMap { points[$0]?.pt }, lower = line.compactMap { points[$0]?.base }
            if isArea {
                areaOut += areaShapes(
                    upper: upper, lower: lower, isStacked: isStacked, baseY: activeBaseY, plotRect: plotRect,
                    fill: .solid(color.withOpacity(isStacked ? 76.0 : 38.0)), name: { "\($0)_\(sIdx)\($1.map { "_\(line[$0])" } ?? "")" }
                )
            }
            for (index, (start, end)) in zip(upper, upper.dropFirst()).enumerated() {
                guard let part = clipped(from: start, to: end, in: plotRect) else { continue }
                lineOut.append(.connector(Connector(
                    from: part.0, to: part.1, geometry: "line", stroke: lineStroke, name: "LineSeg_\(sIdx)_\(line[index])"
                )))
            }
        }

        let r = Length.pt(min(3.4, max(2.0, min(plotRect.width.points, plotRect.height.points) * 0.018)))
        for index in lines.joined() where activeScale.shows(serPlotted[index]) {
            guard let (pt, base) = points[index] else { continue }
            if !isArea || lines.count == 1 && lines[0].count == 1 {
                markerOut.append(.shape(AutoShape(
                    .ellipse, frame: OfficeFrame(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2), fill: .solid(color),
                    stroke: OfficeStrokeStyle(width: .pt(0.9), color: .scheme(.background1)), name: "Marker_\(sIdx)_\(index)"
                )))
            }
            guard let look = rawChart.labelLook(of: series, at: index) else { continue }
            // The label of an area stands in the middle of it.
            let isRoomy = isArea && abs((pt.y - base.y).points) >= dataLabelFontSize * 1.6
            let label = pointLabel(
                look, of: LabelledPoint(index: index, value: rawChart.series[sIdx].values[index]),
                at: isArea ? OfficePoint(x: pt.x, y: (pt.y + base.y) / 2) : pt, gap: r.points + 1, usual: isArea ? "ctr" : "r",
                in: series, chart: rawChart, fontSize: dataLabelFontSize,
                color: isStacked && isRoomy ? contrastingTextColor(on: color, theme: theme) : .scheme(.text1),
                name: "DataLabel_\(sIdx)_\(index)"
            )
            if let label { labelOut.append(label) }
        }
    }

    /// The area between a line and the one below it, cut off at the edges of the plot.
    private static func areaShapes(
        upper: [OfficePoint], lower: [OfficePoint], isStacked: Bool, baseY: Length, plotRect: OfficeFrame, fill: OfficeFillStyle,
        name: (String, Int?) -> String
    ) -> [PageElement] {
        if upper.count == 1 {
            let (pt, base) = (upper[0], lower[0])
            let sliverW = Length.pt(min(14.0, plotRect.width.points * 0.12)), topY = max(plotRect.y, min(pt.y, base.y))
            return [.shape(AutoShape(
                .rectangle, frame: OfficeFrame(
                    x: pt.x - sliverW / 2, y: topY, width: sliverW, height: max(.pt(1), min(plotRect.maxY, max(pt.y, base.y)) - topY)
                ), fill: fill, stroke: nil, name: name("AreaSingle", nil)
            ))]
        }
        if isStacked {
            let outline = clamped(upper, to: plotRect) + clamped(lower, to: plotRect).reversed()
            return makePolygonShape(points: outline, fill: fill, stroke: nil, name: name("AreaStackBand", nil)).map { [$0] } ?? []
        }
        return zip(upper, upper.dropFirst()).enumerated().flatMap { index, ends -> [PageElement] in
            let part = clamped([ends.0, ends.1], to: plotRect)
            return zip(part, part.dropFirst()).flatMap { start, end -> [PageElement] in
                let (left, right) = start.x <= end.x ? (start, end) : (end, start)
                return buildAreaSegment(
                    p0: left, v0: (baseY - left.y).points, p1: right, v1: (baseY - right.y).points, zeroY: baseY, fill: fill,
                    namePrefix: name("Area", index)
                )
            }
        }
    }

    static func makePolygonShape(
        points: [OfficePoint],
        fill: OfficeFillStyle,
        stroke: OfficeStrokeStyle?,
        name: String
    ) -> PageElement? {
        guard points.count >= 3 else { return nil }
        var (minX, minY, maxX, maxY) = (Int64.max, Int64.max, Int64.min, Int64.min)
        for pt in points {
            minX = min(minX, pt.x.emu); minY = min(minY, pt.y.emu)
            maxX = max(maxX, pt.x.emu); maxY = max(maxY, pt.y.emu)
        }
        let (w, h) = (max(12_700, maxX - minX), max(12_700, maxY - minY))
        var cmds: [PathCommand] = []
        cmds.reserveCapacity(points.count + 1)
        for (idx, pt) in points.enumerated() {
            let (lx, ly) = (GeometryCoordinate.constant(pt.x.emu - minX), GeometryCoordinate.constant(pt.y.emu - minY))
            cmds.append(idx == 0 ? .moveTo(x: lx, y: ly) : .lineTo(x: lx, y: ly))
        }
        cmds.append(.close)
        let custom = CustomGeometry(paths: [
            CustomPath(width: w, height: h, fillMode: .norm, isStroked: stroke != nil, commands: cmds)
        ])
        return .shape(AutoShape(
            customGeometry: custom,
            frame: OfficeFrame(x: .emu(minX), y: .emu(minY), width: .emu(w), height: .emu(h)),
            fill: fill, stroke: stroke, name: name
        ))
    }

    static func buildAreaSegment(
        p0: OfficePoint,
        v0: Double,
        p1: OfficePoint,
        v1: Double,
        zeroY: Length,
        fill: OfficeFillStyle,
        namePrefix: String
    ) -> [PageElement] {
        let segW = p1.x - p0.x
        guard segW > .zero else { return [] }
        if v0 >= 0 && v1 >= 0 {
            return buildOneSidedAreaShapes(p0: p0, p1: p1, segW: segW, zeroY: zeroY, isAbove: true, fill: fill, namePrefix: namePrefix)
        }
        if v0 <= 0 && v1 <= 0 {
            return buildOneSidedAreaShapes(p0: p0, p1: p1, segW: segW, zeroY: zeroY, isAbove: false, fill: fill, namePrefix: namePrefix)
        }
        let denom = abs(v0) + abs(v1)
        let leftW = Length.pt(segW.points * (denom > 1e-12 ? (abs(v0) / denom) : 0.5))
        let rightW = segW - leftW
        var shapes: [PageElement] = []
        let leftTop = min(p0.y, zeroY)
        let leftH = max(p0.y, zeroY) - leftTop
        if leftW > .zero && leftH > .zero {
            shapes.append(.shape(AutoShape(
                .rightTriangle, frame: OfficeFrame(x: p0.x, y: leftTop, width: leftW, height: leftH),
                fill: fill, stroke: nil, isFlippedHorizontally: false, isFlippedVertically: v0 < 0, name: "\(namePrefix)_crossL"
            )))
        }
        let rightTop = min(p1.y, zeroY)
        let rightH = max(p1.y, zeroY) - rightTop
        if rightW > .zero && rightH > .zero {
            shapes.append(.shape(AutoShape(
                .rightTriangle, frame: OfficeFrame(x: p0.x + leftW, y: rightTop, width: rightW, height: rightH),
                fill: fill, stroke: nil, isFlippedHorizontally: true, isFlippedVertically: v1 < 0, name: "\(namePrefix)_crossR"
            )))
        }
        return shapes
    }

    private static func buildOneSidedAreaShapes(
        p0: OfficePoint,
        p1: OfficePoint,
        segW: Length,
        zeroY: Length,
        isAbove: Bool,
        fill: OfficeFillStyle,
        namePrefix: String
    ) -> [PageElement] {
        var shapes: [PageElement] = []
        if isAbove {
            let (lowerTop, higherTop) = (max(p0.y, p1.y), min(p0.y, p1.y))
            if zeroY - lowerTop > .zero {
                shapes.append(.shape(AutoShape(
                    .rectangle, frame: OfficeFrame(x: p0.x, y: lowerTop, width: segW, height: zeroY - lowerTop),
                    fill: fill, stroke: nil, name: "\(namePrefix)_rect"
                )))
            }
            if lowerTop - higherTop > .zero {
                shapes.append(.shape(AutoShape(
                    .rightTriangle, frame: OfficeFrame(x: p0.x, y: higherTop, width: segW, height: lowerTop - higherTop),
                    fill: fill, stroke: nil, isFlippedHorizontally: p1.y < p0.y, isFlippedVertically: false, name: "\(namePrefix)_tri"
                )))
            }
        } else {
            let (shallowerBot, deeperBot) = (min(p0.y, p1.y), max(p0.y, p1.y))
            if shallowerBot - zeroY > .zero {
                shapes.append(.shape(AutoShape(
                    .rectangle, frame: OfficeFrame(x: p0.x, y: zeroY, width: segW, height: shallowerBot - zeroY),
                    fill: fill, stroke: nil, name: "\(namePrefix)_rect"
                )))
            }
            if deeperBot - shallowerBot > .zero {
                shapes.append(.shape(AutoShape(
                    .rightTriangle, frame: OfficeFrame(x: p0.x, y: shallowerBot, width: segW, height: deeperBot - shallowerBot),
                    fill: fill, stroke: nil, isFlippedHorizontally: p1.y > p0.y, isFlippedVertically: true, name: "\(namePrefix)_tri"
                )))
            }
        }
        return shapes
    }
}

// MARK: - Pie, Doughnut and Radar Charts

extension VisualElements {
    private struct RadialSliceLabelSpec {
        let value: Double
        let fraction: Double
        let midDeg: Double
        let sweepDeg: Double
        let color: OfficeColor
        let shift: OfficePoint
        let idx: Int
    }

    static func expandRadialChart(
        chart: OfficeChart,
        isDoughnut: Bool,
        in bounds: OfficeFrame,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> [PageElement] {
        guard let firstSeries = chart.series.first else { return [] }
        let rawValues = firstSeries.values.map(sanitizeValue)
        let rawMagnitudes = rawValues.map(abs)
        let maxMag = rawMagnitudes.max() ?? 0.0
        let magnitudes = maxMag > 0 ? rawMagnitudes.map { $0 / maxMag } : rawMagnitudes
        let total = magnitudes.reduce(0.0, +)
        let separator = magnitudes.filter { $0 > 0 }.count > 1 ? OfficeStrokeStyle(width: .pt(1.25), color: .scheme(.background1)) : nil

        let (cx, cy) = (bounds.midX, bounds.midY)
        let hasDataLabels = magnitudes.indices.contains { chart.labelLook(of: firstSeries, at: $0) != nil }
        let paints = magnitudes.indices.map { paint(at: $0, of: firstSeries, automatic: $0, line: separator) }
        // The slices that move out stay in the same square.
        let radius = min(bounds.width, bounds.height) * (hasDataLabels ? 0.78 : 0.88) / 2 / (1 + (paints.map(\.explosion).max() ?? 0))
        guard radius > .pt(2) else { return [] }

        if total <= 1e-12 || rawValues.isEmpty {
            var placeholder: [PageElement] = [.shape(AutoShape(
                .ellipse, frame: OfficeFrame(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2),
                fill: .none, stroke: OfficeStrokeStyle(width: .pt(1.2), color: subtleGridColor(theme: theme)), name: "EmptyPieRing"
            ))]
            if isDoughnut {
                let holeR = radius * 0.55
                placeholder.append(.shape(AutoShape(
                    .ellipse, frame: OfficeFrame(x: cx - holeR, y: cy - holeR, width: holeR * 2, height: holeR * 2),
                    fill: .solid(.scheme(.background1)), stroke: OfficeStrokeStyle(width: .pt(1.0), color: subtleGridColor(theme: theme)),
                    name: "EmptyDoughnutHole"
                )))
            }
            return placeholder
        }

        var elements: [PageElement] = []
        var labelSpecs: [RadialSliceLabelSpec] = []
        let frame = OfficeFrame(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2)
        var angle = 0.0
        for (index, magnitude) in magnitudes.enumerated() where magnitude > 0 {
            let frac = magnitude / total
            let sweep = frac * 360
            let end = angle + sweep
            let paint = paints[index]
            let (middle, moved) = ((angle + end) / 2, radius * paint.explosion)
            let shift = OfficePoint(x: moved * sin(middle * .pi / 180), y: moved * -cos(middle * .pi / 180))
            let (startUnit, endUnit) = (Int(((angle - 90) * 60_000).rounded()), Int(((end - 90) * 60_000).rounded()))
            defer { angle = end }
            guard endUnit > startUnit else { continue }
            elements.append(.shape(AutoShape(
                isDoughnut ? "blockArc" : "pie",
                frame: OfficeFrame(x: frame.x + shift.x, y: frame.y + shift.y, width: frame.width, height: frame.height),
                fill: paint.fill, stroke: paint.line,
                adjustments: ["adj1": startUnit, "adj2": endUnit, "adj3": 22_500]
            )))
            labelSpecs.append(RadialSliceLabelSpec(
                value: rawValues[index],
                fraction: frac,
                midDeg: middle,
                sweepDeg: sweep,
                color: paint.color,
                shift: shift,
                idx: index
            ))
        }

        for spec in labelSpecs {
            guard let look = chart.labelLook(of: firstSeries, at: spec.idx) else { continue }
            let own = labelText(
                look, of: LabelledPoint(index: spec.idx, value: spec.value, share: spec.fraction), in: firstSeries, chart: chart
            )
            guard !own.isEmpty else { continue }
            let text = wrapped(own, to: max(50, bounds.width.points * 0.22), fontSize: dataLabelFontSize)
            let (lblW, lblH) = labelSize(text, fontSize: dataLabelFontSize)
            let rad = spec.midDeg * .pi / 180.0
            let isWide = isDoughnut
                ? (spec.sweepDeg >= 20.0 && radius.points >= 42.0)
                : (spec.sweepDeg >= 24.0 && radius.points >= 34.0)
            // Where a label stands in a slice, that is about as wide as this.
            let width = radius.points * (spec.sweepDeg >= 120 ? 1 : 1.24 * sin(spec.sweepDeg / 2 * .pi / 180))
            let hasRoom = isWide && (lblW < 40 || (lblW - 8 <= width && lblH <= radius.points * 0.7))
            let placeInside = switch look.position {
            case "ctr", "inEnd": true
            case "outEnd": false
            default: hasRoom
            }
            let inner = isDoughnut ? 0.775 : look.position == "ctr" ? 0.5 : look.position == "inEnd" ? 0.8 : 0.62
            let distPt = radius.points * (placeInside ? inner : 1.13)
            let (lx, ly) = ((cx + spec.shift.x).points + distPt * sin(rad), (cy + spec.shift.y).points - distPt * cos(rad))
            // Outside, long texts start beside the slice, and those of several lines above or below it.
            let along = placeInside ? 0 : max(0, lblW - 30) / 2 * sin(rad)
            let up = placeInside ? 0 : (lblH - dataLabelFontSize * 1.6) / 2 * cos(rad)
            let left = clampDouble(lx + along - lblW / 2, min: bounds.x.points, max: max(bounds.x.points, bounds.maxX.points - lblW))
            let labelColor: OfficeColor = placeInside ? contrastingTextColor(on: spec.color, theme: theme) : .scheme(.text1)
            elements.append(makeLabel(
                text, frame: OfficeFrame.pt(x: left, y: ly - up - lblH / 2.0, width: lblW, height: lblH),
                fontSize: dataLabelFontSize, bold: placeInside, color: labelColor,
                alignment: .center, wraps: false, name: "PieLabel_\(spec.idx)"
            ))
        }
        return elements
    }

    static func expandRadarChart(
        chart: OfficeChart,
        isFilled: Bool,
        categoryCount: Int,
        in bounds: OfficeFrame,
        axisFontSize: Double,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> [PageElement] {
        let spokes = max(3, categoryCount)
        let (_, maxVal) = computeVerticalExtents(series: chart.series, categoryCount: spokes, isStacked: false)
        let scale = computeAxisScale(minData: 0, maxData: max(maxVal, 1e-6), options: chart.valueAxisScale, targetTicks: 4)
        let (cx, cy) = (bounds.midX.points, bounds.midY.points)
        let radius = max(8.0, min(bounds.width.points, bounds.height.points) * 0.36)

        func spokePoint(index: Int, fraction: Double) -> OfficePoint {
            let angle = -Double.pi / 2.0 + (2.0 * Double.pi * Double(index) / Double(spokes))
            return OfficePoint(x: .pt(cx + cos(angle) * radius * fraction), y: .pt(cy + sin(angle) * radius * fraction))
        }

        var elements: [PageElement] = []
        let gridStroke = gridLineStroke(theme: theme)
        for (rIdx, tick) in scale.ticks.dropFirst().enumerated() {
            let f = clampDouble(scale.fraction(tick), min: 0, max: 1)
            for idx in 0..<spokes {
                elements.append(.connector(Connector(
                    from: spokePoint(index: idx, fraction: f), to: spokePoint(index: (idx + 1) % spokes, fraction: f),
                    geometry: "line", stroke: gridStroke, name: "RadarRing_\(rIdx)_\(idx)"
                )))
            }
        }

        let lblH = axisFontSize * 1.6
        for idx in 0..<spokes {
            elements.append(.connector(Connector(
                from: OfficePoint(x: .pt(cx), y: .pt(cy)), to: spokePoint(index: idx, fraction: 1.0),
                geometry: "line", stroke: gridStroke, name: "RadarSpoke_\(idx)"
            )))
            let label = categoryName(at: idx, in: chart)
            let lblPos = spokePoint(index: idx, fraction: 1.18)
            let lblW = max(24.0, estimateTextWidth(label, fontSize: axisFontSize) + 8.0)
            elements.append(makeLabel(
                label, frame: .pt(x: lblPos.x.points - lblW / 2, y: lblPos.y.points - lblH / 2, width: lblW, height: lblH),
                fontSize: axisFontSize, bold: false, color: .scheme(.text1), alignment: .center, wraps: false, name: "RadarCat_\(idx)"
            ))
        }

        for (sIdx, ser) in chart.series.enumerated() {
            let color = seriesColor(index: sIdx, explicit: ser.color)
            let stroke = OfficeStrokeStyle(width: .pt(isFilled ? 1.8 : 2.2), color: color)
            let pts: [OfficePoint] = (0..<spokes).map { idx in
                let raw = idx < ser.values.count ? max(0, sanitizeValue(ser.values[idx])) : 0
                return spokePoint(index: idx, fraction: clampDouble(scale.fraction(raw), min: 0, max: 1))
            }
            if isFilled, let poly = makePolygonShape(
                points: pts, fill: .solid(color.withOpacity(35)), stroke: nil, name: "RadarFill_\(sIdx)"
            ) {
                elements.append(poly)
            }
            let blanks = chart.axes.blanks == .zero ? [] : ser.blankPoints
            let shown = (0..<spokes).filter { !blanks.contains($0) }
            for (place, idx) in shown.enumerated() {
                let next = shown[(place + 1) % shown.count]
                if chart.axes.blanks == .span || next == (idx + 1) % spokes {
                    elements.append(.connector(Connector(
                        from: pts[idx], to: pts[next], geometry: "line", stroke: stroke, name: "RadarEdge_\(sIdx)_\(idx)"
                    )))
                }
                let r = Length.pt(2.8)
                elements.append(.shape(AutoShape(
                    .ellipse, frame: OfficeFrame(x: pts[idx].x - r, y: pts[idx].y - r, width: r * 2, height: r * 2),
                    fill: .solid(color), stroke: OfficeStrokeStyle(width: .pt(0.8), color: .scheme(.background1)),
                    name: "RadarPt_\(sIdx)_\(idx)"
                )))
            }
            for idx in shown where idx < ser.values.count {
                guard let look = chart.labelLook(of: ser, at: idx), let label = pointLabel(
                    look, of: LabelledPoint(index: idx, value: ser.values[idx]), at: pts[idx], gap: 3, usual: "t", in: ser, chart: chart,
                    fontSize: dataLabelFontSize, name: "RadarLbl_\(sIdx)_\(idx)"
                ) else { continue }
                elements.append(label)
            }
        }
        return elements
    }
}
