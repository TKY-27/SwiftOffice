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

// MARK: - Line, Area, Pie/Doughnut, Scatter/Bubble & Radar Chart Lowering

extension VisualElements {
    static func expandLineOrAreaChart(
        chart rawChart: SlideChart,
        isArea: Bool,
        isStacked: Bool,
        isPercent: Bool,
        categoryCount: Int,
        in bounds: SlideFrame,
        axisFontSize: Double,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> [SlideElement] {
        let chart = isPercent ? normalizedPercentChart(rawChart) : rawChart
        let pre = computeLineOrAreaPlottedData(chart: chart, isStacked: isStacked, categoryCount: categoryCount)
        let scale = pre.primaryScale
        let secScale = pre.secondaryScale

        let (plotRect, axisElements) = layoutVerticalAxes(
            chart: chart, scale: scale, secondaryScale: secScale, categoryCount: categoryCount,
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

        var (areaElements, lineElements) = ([SlideElement](), [SlideElement]())
        var (markerElements, labelElements) = ([SlideElement](), [SlideElement]())

        for (sIdx, series) in chart.series.enumerated() {
            let useSec = !isStacked && series.usesSecondaryAxis && secScale != nil
            let activeScale = (useSec ? secScale : nil) ?? scale
            let activeBaseVal = useSec
                ? resolveAxisBaseline(scale: activeScale, crosses: chart.secondaryAxisCrosses, crossesAt: chart.secondaryAxisCrossesAt)
                : primBaseVal
            let activeBaseY = mapPlotValue(activeBaseVal, scale: activeScale, plotRect: plotRect, isHorizontal: false)

            renderSingleLineOrAreaSeries(
                series: series, seriesIndex: sIdx, chart: chart,
                plotted: pre.plottedValues[sIdx], bases: pre.baselineValues[sIdx],
                activeScale: activeScale, activeBaseVal: activeBaseVal, activeBaseY: activeBaseY,
                plotRect: plotRect, categoryCount: categoryCount,
                isArea: isArea, isStacked: isStacked, dataLabelFontSize: dataLabelFontSize, theme: theme,
                areaOut: &areaElements, lineOut: &lineElements, markerOut: &markerElements, labelOut: &labelElements
            )
        }

        elements.append(contentsOf: areaElements)
        if (scale.min < 0 && scale.max > 0) || chart.primaryAxisCrosses != .autoZero || chart.primaryAxisCrossesAt != nil {
            elements.append(.connector(Connector(
                from: SlidePoint(x: plotRect.x, y: primBaseY), to: SlidePoint(x: plotRect.maxX, y: primBaseY),
                presetGeometry: "line", stroke: axisLineStroke(theme: theme), name: "ZeroAxisOverlay"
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
        chart: SlideChart,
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
            if let at = chart.primaryAxisCrossesAt, at.isFinite {
                minVal = min(minVal, at); maxVal = max(maxVal, at)
            }
            return LineAreaPrecomputation(
                plottedValues: plottedValues, baselineValues: baselineValues,
                primaryScale: computeAxisScale(minData: minVal, maxData: maxVal), secondaryScale: nil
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
        if let at = chart.primaryAxisCrossesAt, at.isFinite {
            minVal = min(minVal, at); maxVal = max(maxVal, at)
        }
        let secScale: AxisScale?
        if hasSec {
            if let at = chart.secondaryAxisCrossesAt, at.isFinite {
                secMin = min(secMin, at); secMax = max(secMax, at)
            }
            secScale = computeAxisScale(minData: secMin, maxData: secMax)
        } else {
            secScale = nil
        }
        return LineAreaPrecomputation(
            plottedValues: plottedValues, baselineValues: baselineValues,
            primaryScale: computeAxisScale(minData: minVal, maxData: maxVal), secondaryScale: secScale
        )
    }

    private static func renderSingleLineOrAreaSeries(
        series: ChartSeries,
        seriesIndex sIdx: Int,
        chart: SlideChart,
        plotted serPlotted: [Double],
        bases serBase: [Double],
        activeScale: AxisScale,
        activeBaseVal: Double,
        activeBaseY: Length,
        plotRect: SlideFrame,
        categoryCount: Int,
        isArea: Bool,
        isStacked: Bool,
        dataLabelFontSize: Double,
        theme: Theme,
        areaOut: inout [SlideElement],
        lineOut: inout [SlideElement],
        markerOut: inout [SlideElement],
        labelOut: inout [SlideElement]
    ) {
        let count = serPlotted.count
        guard count > 0 else { return }
        let color = seriesColor(index: sIdx, explicit: series.color)

        func mapX(_ cIdx: Int) -> Length {
            if isArea {
                if categoryCount <= 1 { return plotRect.midX }
                return plotRect.x + Length.pt((Double(cIdx) / Double(categoryCount - 1)) * plotRect.width.points)
            }
            let slotW = plotRect.width.points / Double(categoryCount)
            return plotRect.x + Length.pt(slotW * (Double(cIdx) + 0.5))
        }

        let points: [(raw: Double, plotted: Double, pt: SlidePoint, basePt: SlidePoint)] = (0..<count).map { cIdx in
            let rawV = sanitizeValue(series.values[cIdx])
            let plotV = serPlotted[cIdx]
            let baseV = isStacked ? serBase[cIdx] : activeBaseVal
            let x = mapX(cIdx)
            let y = mapPlotValue(plotV, scale: activeScale, plotRect: plotRect, isHorizontal: false)
            let by = mapPlotValue(baseV, scale: activeScale, plotRect: plotRect, isHorizontal: false)
            return (rawV, plotV, SlidePoint(x: x, y: y), SlidePoint(x: x, y: by))
        }

        if isArea {
            let areaFill = FillStyle.solid(color.withOpacity(isStacked ? 76.0 : 38.0))
            if points.count == 1 {
                let (pt, bPt) = (points[0].pt, points[0].basePt)
                let sliverW = Length.pt(min(14.0, plotRect.width.points * 0.12))
                let topY = min(pt.y, bPt.y)
                let sliverFrame = SlideFrame(
                    x: pt.x - sliverW / 2, y: topY,
                    width: sliverW, height: max(.pt(1), max(pt.y, bPt.y) - topY)
                )
                areaOut.append(.shape(AutoShape(
                    .rectangle, frame: sliverFrame,
                    fill: areaFill, stroke: nil, name: "AreaSingle_\(sIdx)"
                )))
            } else if isStacked {
                if let band = makePolygonBandShape(
                    upper: points.map(\.pt), lower: points.map(\.basePt),
                    fill: areaFill, stroke: nil, name: "AreaStackBand_\(sIdx)"
                ) {
                    areaOut.append(band)
                }
            } else {
                for idx in 0..<(points.count - 1) {
                    areaOut.append(contentsOf: buildAreaSegment(
                        p0: points[idx].pt, v0: points[idx].plotted - activeBaseVal,
                        p1: points[idx + 1].pt, v1: points[idx + 1].plotted - activeBaseVal,
                        zeroY: activeBaseY, fill: areaFill, namePrefix: "Area_\(sIdx)_\(idx)"
                    ))
                }
            }
        }

        let lineStroke = StrokeStyle(width: .pt(isArea ? 2.0 : 2.25), color: color)
        if points.count >= 2 {
            for idx in 0..<(points.count - 1) {
                lineOut.append(.connector(Connector(
                    from: points[idx].pt, to: points[idx + 1].pt, presetGeometry: "line",
                    stroke: lineStroke, name: "LineSeg_\(sIdx)_\(idx)"
                )))
            }
        }

        if !isArea || points.count == 1 {
            let r = Length.pt(min(3.4, max(2.0, min(plotRect.width.points, plotRect.height.points) * 0.018)))
            let mStroke = StrokeStyle(width: .pt(0.9), color: .scheme(.bg1))
            for (idx, entry) in points.enumerated() {
                markerOut.append(.shape(AutoShape(
                    .ellipse, frame: SlideFrame(x: entry.pt.x - r, y: entry.pt.y - r, width: r * 2, height: r * 2),
                    fill: .solid(color), stroke: mStroke, name: "Marker_\(sIdx)_\(idx)"
                )))
            }
        }

        if chart.showsDataLabels {
            let lblH = dataLabelFontSize * 1.6
            let fmt = (!isStacked && series.usesSecondaryAxis) ? "General" : chart.numberFormat
            for (idx, entry) in points.enumerated() {
                let text = formatNumber(entry.raw, format: fmt)
                let lblW = estimateTextWidth(text, fontSize: dataLabelFontSize) + 8.0
                let lblY = (isStacked && isArea)
                    ? ((entry.pt.y.points + entry.basePt.y.points) * 0.5 - lblH / 2.0)
                    : (entry.raw < activeBaseVal ? (entry.pt.y.points + 4.0) : (entry.pt.y.points - lblH - 3.0))
                let lblColor: SlideColor = (isStacked && isArea && abs(entry.pt.y.points - entry.basePt.y.points) >= lblH)
                    ? contrastingTextColor(on: color, theme: theme) : .scheme(.tx1)
                labelOut.append(makeLabel(
                    text, frame: SlideFrame.pt(x: entry.pt.x.points - lblW / 2.0, y: lblY, width: lblW, height: lblH),
                    fontSize: dataLabelFontSize, bold: false, color: lblColor,
                    alignment: .center, wraps: false, name: "DataLabel_\(sIdx)_\(idx)"
                ))
            }
        }
    }

    static func makePolygonShape(
        points: [SlidePoint],
        fill: FillStyle,
        stroke: StrokeStyle?,
        name: String
    ) -> SlideElement? {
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
            CustomPath(width: w, height: h, fillMode: .norm, stroke: stroke != nil, commands: cmds)
        ])
        return .shape(AutoShape(
            customGeometry: custom,
            frame: SlideFrame(x: .emu(minX), y: .emu(minY), width: .emu(w), height: .emu(h)),
            fill: fill, stroke: stroke, name: name
        ))
    }

    static func makePolygonBandShape(
        upper: [SlidePoint],
        lower: [SlidePoint],
        fill: FillStyle,
        stroke: StrokeStyle?,
        name: String
    ) -> SlideElement? {
        guard upper.count >= 2, upper.count == lower.count else { return nil }
        return makePolygonShape(points: upper + lower.reversed(), fill: fill, stroke: stroke, name: name)
    }

    static func buildAreaSegment(
        p0: SlidePoint,
        v0: Double,
        p1: SlidePoint,
        v1: Double,
        zeroY: Length,
        fill: FillStyle,
        namePrefix: String
    ) -> [SlideElement] {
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
        var shapes: [SlideElement] = []
        let leftTop = min(p0.y, zeroY)
        let leftH = max(p0.y, zeroY) - leftTop
        if leftW > .zero && leftH > .zero {
            shapes.append(.shape(AutoShape(
                .rightTriangle, frame: SlideFrame(x: p0.x, y: leftTop, width: leftW, height: leftH),
                fill: fill, stroke: nil, isFlippedHorizontally: false, isFlippedVertically: v0 < 0, name: "\(namePrefix)_crossL"
            )))
        }
        let rightTop = min(p1.y, zeroY)
        let rightH = max(p1.y, zeroY) - rightTop
        if rightW > .zero && rightH > .zero {
            shapes.append(.shape(AutoShape(
                .rightTriangle, frame: SlideFrame(x: p0.x + leftW, y: rightTop, width: rightW, height: rightH),
                fill: fill, stroke: nil, isFlippedHorizontally: true, isFlippedVertically: v1 < 0, name: "\(namePrefix)_crossR"
            )))
        }
        return shapes
    }

    private static func buildOneSidedAreaShapes(
        p0: SlidePoint,
        p1: SlidePoint,
        segW: Length,
        zeroY: Length,
        isAbove: Bool,
        fill: FillStyle,
        namePrefix: String
    ) -> [SlideElement] {
        var shapes: [SlideElement] = []
        if isAbove {
            let (lowerTop, higherTop) = (max(p0.y, p1.y), min(p0.y, p1.y))
            if zeroY - lowerTop > .zero {
                shapes.append(.shape(AutoShape(
                    .rectangle, frame: SlideFrame(x: p0.x, y: lowerTop, width: segW, height: zeroY - lowerTop),
                    fill: fill, stroke: nil, name: "\(namePrefix)_rect"
                )))
            }
            if lowerTop - higherTop > .zero {
                shapes.append(.shape(AutoShape(
                    .rightTriangle, frame: SlideFrame(x: p0.x, y: higherTop, width: segW, height: lowerTop - higherTop),
                    fill: fill, stroke: nil, isFlippedHorizontally: p1.y < p0.y, isFlippedVertically: false, name: "\(namePrefix)_tri"
                )))
            }
        } else {
            let (shallowerBot, deeperBot) = (min(p0.y, p1.y), max(p0.y, p1.y))
            if shallowerBot - zeroY > .zero {
                shapes.append(.shape(AutoShape(
                    .rectangle, frame: SlideFrame(x: p0.x, y: zeroY, width: segW, height: shallowerBot - zeroY),
                    fill: fill, stroke: nil, name: "\(namePrefix)_rect"
                )))
            }
            if deeperBot - shallowerBot > .zero {
                shapes.append(.shape(AutoShape(
                    .rightTriangle, frame: SlideFrame(x: p0.x, y: shallowerBot, width: segW, height: deeperBot - shallowerBot),
                    fill: fill, stroke: nil, isFlippedHorizontally: p1.y > p0.y, isFlippedVertically: true, name: "\(namePrefix)_tri"
                )))
            }
        }
        return shapes
    }
}

// MARK: - Pie/Doughnut, Scatter/Bubble & Radar Lowering

extension VisualElements {
    private struct RadialSliceLabelSpec {
        let value: Double
        let fraction: Double
        let midDeg: Double
        let sweepDeg: Double
        let color: SlideColor
        let idx: Int
    }

    static func expandRadialChart(
        chart: SlideChart,
        isDoughnut: Bool,
        in bounds: SlideFrame,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> [SlideElement] {
        guard let firstSeries = chart.series.first else { return [] }
        let rawValues = firstSeries.values.map(sanitizeValue)
        let rawMagnitudes = rawValues.map(abs)
        let maxMag = rawMagnitudes.max() ?? 0.0
        let magnitudes = maxMag > 0 ? rawMagnitudes.map { $0 / maxMag } : rawMagnitudes
        let total = magnitudes.reduce(0.0, +)
        let sliceCount = max(chart.categories.count, rawValues.count)

        let (cx, cy) = (bounds.midX, bounds.midY)
        let hasDataLabels = chart.showsDataLabels || chart.showsPercentDataLabels
        let radius = min(bounds.width, bounds.height) * (hasDataLabels ? 0.78 : 0.88) / 2
        guard radius > .pt(2) else { return [] }

        if total <= 1e-12 || rawValues.isEmpty {
            var placeholder: [SlideElement] = [.shape(AutoShape(
                .ellipse, frame: SlideFrame(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2),
                fill: .none, stroke: StrokeStyle(width: .pt(1.2), color: subtleGridColor(theme: theme)), name: "EmptyPieRing"
            ))]
            if isDoughnut {
                let holeR = radius * 0.55
                placeholder.append(.shape(AutoShape(
                    .ellipse, frame: SlideFrame(x: cx - holeR, y: cy - holeR, width: holeR * 2, height: holeR * 2),
                    fill: .solid(.scheme(.bg1)), stroke: StrokeStyle(width: .pt(1.0), color: subtleGridColor(theme: theme)),
                    name: "EmptyDoughnutHole"
                )))
            }
            return placeholder
        }

        var elements: [SlideElement] = []
        var labelSpecs: [RadialSliceLabelSpec] = []
        let frame = SlideFrame(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2)
        let separator = magnitudes.filter { $0 > 0 }.count > 1 ? StrokeStyle(width: .pt(1.25), color: .scheme(.bg1)) : nil
        var angle = 0.0
        for (index, magnitude) in magnitudes.enumerated() where magnitude > 0 {
            let frac = magnitude / total
            let sweep = frac * 360
            let end = angle + sweep
            let color = pieSliceColor(index: index, series: firstSeries, totalSlices: sliceCount)
            let (startUnit, endUnit) = (Int(((angle - 90) * 60_000).rounded()), Int(((end - 90) * 60_000).rounded()))
            defer { angle = end }
            guard endUnit > startUnit else { continue }
            elements.append(.shape(AutoShape(
                isDoughnut ? "blockArc" : "pie", frame: frame, fill: .solid(color), stroke: separator,
                adjustments: ["adj1": startUnit, "adj2": endUnit, "adj3": 22_500]
            )))
            labelSpecs.append(RadialSliceLabelSpec(
                value: rawValues[index],
                fraction: frac,
                midDeg: (angle + end) / 2,
                sweepDeg: sweep,
                color: color,
                idx: index
            ))
        }

        if hasDataLabels {
            let lblH = dataLabelFontSize * 1.65
            for spec in labelSpecs {
                let text = chart.showsPercentDataLabels
                    ? formatNumber(spec.fraction, format: "0%")
                    : formatNumber(spec.value, format: chart.numberFormat)
                let lblW = estimateTextWidth(text, fontSize: dataLabelFontSize) + 8.0
                let rad = spec.midDeg * .pi / 180.0
                let placeInside = isDoughnut
                    ? (spec.sweepDeg >= 20.0 && radius.points >= 42.0)
                    : (spec.sweepDeg >= 24.0 && radius.points >= 34.0)
                let distPt = radius.points * (placeInside ? (isDoughnut ? 0.775 : 0.62) : 1.13)
                let (lx, ly) = (cx.points + distPt * sin(rad), cy.points - distPt * cos(rad))
                let labelColor: SlideColor = placeInside ? contrastingTextColor(on: spec.color, theme: theme) : .scheme(.tx1)
                elements.append(makeLabel(
                    text, frame: SlideFrame.pt(x: lx - lblW / 2.0, y: ly - lblH / 2.0, width: lblW, height: lblH),
                    fontSize: dataLabelFontSize, bold: placeInside, color: labelColor,
                    alignment: .center, wraps: false, name: "PieLabel_\(spec.idx)"
                ))
            }
        }
        return elements
    }

    private static func resolveScatterX(
        series: ChartSeries,
        pointIndex idx: Int,
        categories: [String]
    ) -> Double {
        if let xv = series.xValues, idx < xv.count {
            return sanitizeValue(xv[idx])
        }
        if idx < categories.count,
           let parsed = Double(categories[idx].trimmingCharacters(in: .whitespacesAndNewlines)),
           parsed.isFinite {
            return parsed
        }
        return Double(idx + 1)
    }

    static func expandScatterOrBubbleChart(
        chart: SlideChart,
        connectLines: Bool,
        isBubble: Bool,
        in bounds: SlideFrame,
        axisFontSize: Double,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> [SlideElement] {
        var (xMin, xMax) = (Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude)
        var (yMin, yMax) = (Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude)
        var maxBubble = 0.0

        for ser in chart.series {
            for (idx, rawY) in ser.values.enumerated() {
                let y = sanitizeValue(rawY)
                let x = resolveScatterX(series: ser, pointIndex: idx, categories: chart.categories)
                xMin = min(xMin, x); xMax = max(xMax, x)
                yMin = min(yMin, y); yMax = max(yMax, y)
                if isBubble {
                    let b = (ser.bubbleSizes != nil && idx < ser.bubbleSizes!.count)
                        ? max(0, sanitizeValue(ser.bubbleSizes![idx])) : 1.0
                    maxBubble = max(maxBubble, b)
                }
            }
        }
        if !xMin.isFinite || xMin > xMax { xMin = 0; xMax = 1 }
        if !yMin.isFinite || yMin > yMax { yMin = 0; yMax = 1 }
        if let at = chart.primaryAxisCrossesAt, at.isFinite {
            yMin = min(yMin, at); yMax = max(yMax, at)
        }

        let xScale = computeAxisScale(minData: xMin, maxData: xMax)
        let yScale = computeAxisScale(minData: yMin, maxData: yMax)
        let yFormatted = yScale.ticks.map { formatNumber($0, format: chart.numberFormat) }
        let maxTickW = yFormatted.map { estimateTextWidth($0, fontSize: axisFontSize) }.max() ?? 24.0
        let leftMarginPt = clampDouble(maxTickW + 10.0, min: 28.0, max: bounds.width.points * 0.24)
        let bottomMarginPt = min(bounds.height.points * 0.26, axisFontSize * 2.1)
        let plotRect = SlideFrame.pt(
            x: bounds.x.points + leftMarginPt, y: bounds.y.points + 8.0,
            width: max(0.0, bounds.width.points - leftMarginPt - 12.0),
            height: max(0.0, bounds.height.points - 8.0 - bottomMarginPt)
        )
        guard plotRect.width > .pt(4), plotRect.height > .pt(4) else { return [] }

        var elements = renderScatterAxes(
            chart: chart, xScale: xScale, yScale: yScale, yFormatted: yFormatted,
            plotRect: plotRect, bounds: bounds, leftMarginPt: leftMarginPt,
            axisFontSize: axisFontSize, theme: theme
        )

        let maxRadiusPt = min(plotRect.width.points, plotRect.height.points) * 0.11
        for (sIdx, ser) in chart.series.enumerated() {
            renderScatterSeriesPoints(
                series: ser, seriesIndex: sIdx, chart: chart,
                xScale: xScale, yScale: yScale, plotRect: plotRect,
                connectLines: connectLines, isBubble: isBubble,
                maxBubble: maxBubble, maxRadiusPt: maxRadiusPt,
                dataLabelFontSize: dataLabelFontSize, into: &elements
            )
        }
        return elements
    }

    private static func renderScatterAxes(
        chart: SlideChart,
        xScale: AxisScale,
        yScale: AxisScale,
        yFormatted: [String],
        plotRect: SlideFrame,
        bounds: SlideFrame,
        leftMarginPt: Double,
        axisFontSize: Double,
        theme: Theme
    ) -> [SlideElement] {
        var elements: [SlideElement] = []
        let tickH = axisFontSize * 1.65
        let yCrossVal = resolveAxisBaseline(
            scale: yScale, crosses: chart.primaryAxisCrosses, crossesAt: chart.primaryAxisCrossesAt
        )

        for (tIdx, tick) in yScale.ticks.enumerated() {
            let ty = mapPlotValue(tick, scale: yScale, plotRect: plotRect, isHorizontal: false)
            let isBase = abs(tick - yCrossVal) < yScale.step * 1e-6
            elements.append(.connector(Connector(
                from: SlidePoint(x: plotRect.x, y: ty), to: SlidePoint(x: plotRect.maxX, y: ty),
                presetGeometry: "line",
                stroke: isBase ? axisLineStroke(theme: theme) : gridLineStroke(theme: theme),
                name: "ScatterHGrid_\(tIdx)"
            )))
            elements.append(makeLabel(
                yFormatted[tIdx],
                frame: .pt(x: bounds.x.points, y: ty.points - tickH / 2, width: max(8, leftMarginPt - 5), height: tickH),
                fontSize: axisFontSize, bold: false, color: .scheme(.tx2),
                alignment: .trailing, wraps: false, name: "ScatterYTick_\(tIdx)"
            ))
        }

        for (tIdx, tick) in xScale.ticks.enumerated() {
            let tx = mapPlotValue(tick, scale: xScale, plotRect: plotRect, isHorizontal: true)
            let isZero = abs(tick) < xScale.step * 1e-6
            elements.append(.connector(Connector(
                from: SlidePoint(x: tx, y: plotRect.y), to: SlidePoint(x: tx, y: plotRect.maxY),
                presetGeometry: "line",
                stroke: isZero ? axisLineStroke(theme: theme) : gridLineStroke(theme: theme),
                name: "ScatterVGrid_\(tIdx)"
            )))
            let lbl = formatGeneralNumber(tick)
            let lblW = max(24.0, estimateTextWidth(lbl, fontSize: axisFontSize) + 8.0)
            elements.append(makeLabel(
                lbl,
                frame: .pt(x: tx.points - lblW / 2, y: plotRect.maxY.points + 2, width: lblW, height: tickH),
                fontSize: axisFontSize, bold: false, color: .scheme(.tx2),
                alignment: .center, wraps: false, name: "ScatterXTick_\(tIdx)"
            ))
        }
        return elements
    }

    private static func renderScatterSeriesPoints(
        series ser: ChartSeries,
        seriesIndex sIdx: Int,
        chart: SlideChart,
        xScale: AxisScale,
        yScale: AxisScale,
        plotRect: SlideFrame,
        connectLines: Bool,
        isBubble: Bool,
        maxBubble: Double,
        maxRadiusPt: Double,
        dataLabelFontSize: Double,
        into elements: inout [SlideElement]
    ) {
        let color = seriesColor(index: sIdx, explicit: ser.color)
        let pts: [(x: Double, y: Double, b: Double, pt: SlidePoint)] = ser.values.enumerated().map { idx, rawY in
            let y = sanitizeValue(rawY)
            let x = resolveScatterX(series: ser, pointIndex: idx, categories: chart.categories)
            let b = (ser.bubbleSizes != nil && idx < ser.bubbleSizes!.count)
                ? max(0, sanitizeValue(ser.bubbleSizes![idx])) : 1.0
            let px = mapPlotValue(x, scale: xScale, plotRect: plotRect, isHorizontal: true)
            let py = mapPlotValue(y, scale: yScale, plotRect: plotRect, isHorizontal: false)
            return (x, y, b, SlidePoint(x: px, y: py))
        }
        if connectLines, pts.count >= 2 {
            let stroke = StrokeStyle(width: .pt(2.0), color: color)
            for idx in 0..<(pts.count - 1) {
                elements.append(.connector(Connector(
                    from: pts[idx].pt, to: pts[idx + 1].pt, presetGeometry: "line", stroke: stroke,
                    name: "ScatterLine_\(sIdx)_\(idx)"
                )))
            }
        }
        for (pIdx, p) in pts.enumerated() {
            let rPt = isBubble
                ? max(3.5, maxRadiusPt * (maxBubble > 1e-12 ? sqrt(p.b / maxBubble) : 0.5))
                : 3.5
            let r = Length.pt(rPt)
            let fill: FillStyle = isBubble ? .solid(color.withOpacity(62)) : .solid(color)
            let stroke = StrokeStyle(width: .pt(isBubble ? 1.2 : 0.9), color: isBubble ? color : .scheme(.bg1))
            elements.append(.shape(AutoShape(
                .ellipse, frame: SlideFrame(x: p.pt.x - r, y: p.pt.y - r, width: r * 2, height: r * 2),
                fill: fill, stroke: stroke,
                name: isBubble ? "Bubble_\(sIdx)_\(pIdx)" : "ScatterPt_\(sIdx)_\(pIdx)"
            )))
            if chart.showsDataLabels {
                let text = formatNumber(isBubble ? p.b : p.y, format: chart.numberFormat)
                let lblW = estimateTextWidth(text, fontSize: dataLabelFontSize) + 8
                let lblH = dataLabelFontSize * 1.5
                elements.append(makeLabel(
                    text, frame: .pt(x: p.pt.x.points - lblW / 2, y: p.pt.y.points - rPt - lblH - 1, width: lblW, height: lblH),
                    fontSize: dataLabelFontSize, bold: false, color: .scheme(.tx1),
                    alignment: .center, wraps: false, name: "ScatterLbl_\(sIdx)_\(pIdx)"
                ))
            }
        }
    }

    static func expandRadarChart(
        chart: SlideChart,
        isFilled: Bool,
        categoryCount: Int,
        in bounds: SlideFrame,
        axisFontSize: Double,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> [SlideElement] {
        let spokes = max(3, categoryCount)
        let (_, maxVal) = computeVerticalExtents(series: chart.series, categoryCount: spokes, isStacked: false)
        let scale = computeAxisScale(minData: 0, maxData: max(maxVal, 1e-6), targetTicks: 4)
        let (cx, cy) = (bounds.midX.points, bounds.midY.points)
        let radius = max(8.0, min(bounds.width.points, bounds.height.points) * 0.36)

        func spokePoint(index: Int, fraction: Double) -> SlidePoint {
            let angle = -Double.pi / 2.0 + (2.0 * Double.pi * Double(index) / Double(spokes))
            return SlidePoint(x: .pt(cx + cos(angle) * radius * fraction), y: .pt(cy + sin(angle) * radius * fraction))
        }

        var elements: [SlideElement] = []
        let gridStroke = gridLineStroke(theme: theme)
        for (rIdx, tick) in scale.ticks.dropFirst().enumerated() {
            let f = clampDouble((tick - scale.min) / scale.span, min: 0, max: 1)
            for idx in 0..<spokes {
                elements.append(.connector(Connector(
                    from: spokePoint(index: idx, fraction: f), to: spokePoint(index: (idx + 1) % spokes, fraction: f),
                    presetGeometry: "line", stroke: gridStroke, name: "RadarRing_\(rIdx)_\(idx)"
                )))
            }
        }

        let lblH = axisFontSize * 1.6
        for idx in 0..<spokes {
            elements.append(.connector(Connector(
                from: SlidePoint(x: .pt(cx), y: .pt(cy)), to: spokePoint(index: idx, fraction: 1.0),
                presetGeometry: "line", stroke: gridStroke, name: "RadarSpoke_\(idx)"
            )))
            let label = categoryName(at: idx, in: chart)
            let lblPos = spokePoint(index: idx, fraction: 1.18)
            let lblW = max(24.0, estimateTextWidth(label, fontSize: axisFontSize) + 8.0)
            elements.append(makeLabel(
                label, frame: .pt(x: lblPos.x.points - lblW / 2, y: lblPos.y.points - lblH / 2, width: lblW, height: lblH),
                fontSize: axisFontSize, bold: false, color: .scheme(.tx2), alignment: .center, wraps: false, name: "RadarCat_\(idx)"
            ))
        }

        for (sIdx, ser) in chart.series.enumerated() {
            let color = seriesColor(index: sIdx, explicit: ser.color)
            let stroke = StrokeStyle(width: .pt(isFilled ? 1.8 : 2.2), color: color)
            let pts: [SlidePoint] = (0..<spokes).map { idx in
                let raw = idx < ser.values.count ? max(0, sanitizeValue(ser.values[idx])) : 0
                return spokePoint(index: idx, fraction: clampDouble((raw - scale.min) / scale.span, min: 0, max: 1))
            }
            if isFilled, let poly = makePolygonShape(
                points: pts, fill: .solid(color.withOpacity(35)), stroke: nil, name: "RadarFill_\(sIdx)"
            ) {
                elements.append(poly)
            }
            for idx in 0..<spokes {
                elements.append(.connector(Connector(
                    from: pts[idx], to: pts[(idx + 1) % spokes],
                    presetGeometry: "line", stroke: stroke, name: "RadarEdge_\(sIdx)_\(idx)"
                )))
                let r = Length.pt(2.8)
                elements.append(.shape(AutoShape(
                    .ellipse, frame: SlideFrame(x: pts[idx].x - r, y: pts[idx].y - r, width: r * 2, height: r * 2),
                    fill: .solid(color), stroke: StrokeStyle(width: .pt(0.8), color: .scheme(.bg1)), name: "RadarPt_\(sIdx)_\(idx)"
                )))
            }
            if chart.showsDataLabels {
                let dLblH = dataLabelFontSize * 1.5
                for idx in 0..<min(spokes, ser.values.count) {
                    let text = formatNumber(ser.values[idx], format: chart.numberFormat)
                    let dLblW = estimateTextWidth(text, fontSize: dataLabelFontSize) + 6.0
                    let dLblFrame = SlideFrame.pt(
                        x: pts[idx].x.points - dLblW / 2,
                        y: pts[idx].y.points - dLblH - 3,
                        width: dLblW, height: dLblH
                    )
                    elements.append(makeLabel(
                        text, frame: dLblFrame,
                        fontSize: dataLabelFontSize, bold: false, color: .scheme(.tx1),
                        alignment: .center, wraps: false, name: "RadarLbl_\(sIdx)_\(idx)"
                    ))
                }
            }
        }
        return elements
    }
}
