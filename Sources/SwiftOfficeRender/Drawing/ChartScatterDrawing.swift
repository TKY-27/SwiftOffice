import Foundation
import SwiftOfficeCore

// MARK: - Scatter and Bubble Charts

extension VisualElements {
    private struct ScatterPoint {
        let index: Int
        let x: Double
        let y: Double
        /// `nil` without sizes. All bubbles are then the same.
        let size: Double?
    }

    /// The points of a series in the order in which a line goes through them, in pieces where it has a gap.
    private static func scatterPoints(of series: ChartSeries, in chart: OfficeChart, isBubble: Bool) -> [[ScatterPoint]] {
        func size(_ index: Int) -> Double? {
            guard isBubble, let sizes = series.bubbleSizes, sizes.indices.contains(index) else { return nil }
            return max(0, sanitizeValue(sizes[index]))
        }
        return lines(through: Array(series.values.indices), of: series, in: chart, kind: chart.kind).map { line in
            line.map { index in
                let x = scatterX(of: series, at: index, categories: chart.categories)
                return ScatterPoint(index: index, x: x, y: sanitizeValue(series.values[index]), size: size(index))
            }
        }
    }

    private static func scatterX(of series: ChartSeries, at index: Int, categories: [String]) -> Double {
        if let values = series.xValues, index < values.count { return sanitizeValue(values[index]) }
        return (index < categories.count ? DrawingMLChartReader.number(categories[index]) : nil) ?? Double(index + 1)
    }

    /// The axes that a part of the series shares.
    private struct ScatterAxes {
        let x: AxisScale
        let y: AxisScale
    }

    static func expandScatterOrBubbleChart(
        chart: OfficeChart,
        connectLines: Bool,
        isBubble: Bool,
        in bounds: OfficeFrame,
        axisFontSize: Double,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> [PageElement] {
        let points = chart.series.map { scatterPoints(of: $0, in: chart, isBubble: isBubble) }
        let (main, second) = scatterAxes(of: points, in: chart)
        let yFormatted = main.y.ticks.map { formatNumber($0, format: chart.numberFormat, in: chart) }
        func labelWidth(_ texts: [String]) -> Double {
            let width = texts.map { estimateTextWidth($0, fontSize: axisFontSize) }.max() ?? 24.0
            return clampDouble(width + 10.0, min: 28.0, max: bounds.width.points * 0.24)
        }
        let secondLabels = second.map { axes in
            [.none, .deleted].contains(chart.axes.secondaryValueLabels)
                ? [] : axes.y.ticks.map { formatNumber($0, format: chart.axes.secondaryFormat ?? "General", in: chart) }
        } ?? []
        let leftMarginPt = labelWidth(yFormatted), rightMarginPt = labelWidth(secondLabels)
        let bottomMarginPt = min(bounds.height.points * 0.26, axisFontSize * 2.1)
        let yAxisX = resolveAxisBaseline(scale: main.x, crosses: chart.axes.valueAxisCrosses, crossesAt: chart.axes.valueAxisCrossesAt)
        let places = axisPlaces(of: chart, scale: main.y, valueAxis: clampDouble(main.x.fraction(yAxisX), min: 0, max: 1))
        func room(_ place: AxisLabelPlace, _ labels: Double, else empty: Double, isReversed: Bool) -> (start: Double, end: Double) {
            let (low, high) = (place == .low ? labels : empty, place == .high ? labels : empty)
            return isReversed ? (high, low) : (low, high)
        }
        var (left, right) = room(places.valueLabels, leftMarginPt, else: 12, isReversed: main.x.isReversed)
        let (bottom, highest) = room(places.categoryLabels, bottomMarginPt, else: 8, isReversed: main.y.isReversed)
        // The labels of the second axes stand opposite those of the first.
        let isSecondRight = (places.valueLabels != .high) != main.x.isReversed
        if !secondLabels.isEmpty { if isSecondRight { right = rightMarginPt } else { left = rightMarginPt } }
        let secondX = second == nil ? nil : chart.axes.secondaryX.flatMap { [.none, .deleted].contains($0.labels) ? nil : $0 }
        let top = secondX == nil ? highest : max(highest, bottomMarginPt)
        let plotRect = OfficeFrame.pt(
            x: bounds.x.points + left, y: bounds.y.points + top,
            width: max(0.0, bounds.width.points - left - right),
            height: max(0.0, bounds.height.points - top - bottom)
        )
        guard plotRect.width > .pt(4), plotRect.height > .pt(4) else { return [] }

        var elements = renderScatterAxes(
            chart: chart, xScale: main.x, yScale: main.y, yFormatted: yFormatted,
            plotRect: plotRect, places: places, labelWidth: max(8, leftMarginPt - 5),
            axisFontSize: axisFontSize, theme: theme
        )
        if let second {
            elements += secondScatterLabels(
                secondLabels, axes: second, showsX: secondX != nil, chart: chart, plotRect: plotRect, isRight: isSecondRight,
                width: max(8, rightMarginPt - 5), axisFontSize: axisFontSize
            )
        }
        let maxBubble = points.lazy.joined().joined().map { $0.size ?? 1 }.max() ?? 0
        let maxRadiusPt = min(plotRect.width.points, plotRect.height.points) * 0.11
        for (sIdx, ser) in chart.series.enumerated() {
            renderScatterSeriesPoints(
                points[sIdx], of: ser, seriesIndex: sIdx, chart: chart, axes: ser.usesSecondaryAxis ? second ?? main : main,
                plotRect: plotRect, connectLines: connectLines,
                radius: { isBubble ? max(3.5, maxRadiusPt * (maxBubble > 1e-12 ? (($0.size ?? 1) / maxBubble).squareRoot() : 0.5)) : 3.5 },
                isBubble: isBubble, dataLabelFontSize: dataLabelFontSize, into: &elements
            )
        }
        return elements
    }

    /// The scales of the first axes, and of the second ones if some of the series use them.
    private static func scatterAxes(of points: [[[ScatterPoint]]], in chart: OfficeChart) -> (main: ScatterAxes, second: ScatterAxes?) {
        let hasSecond = chart.series.contains(where: \.usesSecondaryAxis) && !chart.series.allSatisfy(\.usesSecondaryAxis)
        // `nil` stands for all series.
        func extent(isSecondary: Bool?, _ value: (ScatterPoint) -> Double) -> (min: Double, max: Double) {
            let values = zip(chart.series, points).filter { !hasSecond || isSecondary == nil || $0.0.usesSecondaryAxis == isSecondary }
                .flatMap { $0.1.joined().map(value) }
            return (values.min() ?? 0, values.max() ?? 1)
        }
        func xScale(isSecondary: Bool?, _ options: ChartAxisScale, isReversed: Bool) -> AxisScale {
            let (low, high) = extent(isSecondary: isSecondary, \.x)
            var scale = computeAxisScale(
                minData: low, maxData: high, positive: points.lazy.joined().joined().map(\.x).filter { $0 > 0 }.min(), options: options,
                minorGrid: isSecondary == true ? nil : chart.axes.xMinorGrid
            )
            scale.isReversed = isReversed
            return scale
        }
        func axes(isSecondary: Bool, x: AxisScale) -> ScatterAxes {
            let (low, high) = extent(isSecondary: isSecondary, \.y)
            return ScatterAxes(x: x, y: valueScale(of: chart, from: low, to: high, isSecondary: isSecondary))
        }
        let own = hasSecond ? chart.axes.secondaryX : nil
        let x = xScale(isSecondary: own == nil ? nil : false, chart.xAxisScale, isReversed: chart.reversesCategories)
        guard hasSecond else { return (axes(isSecondary: false, x: x), nil) }
        let secondX = own.map { xScale(isSecondary: true, $0.scale, isReversed: $0.isReversed) } ?? x
        return (axes(isSecondary: false, x: x), axes(isSecondary: true, x: secondX))
    }

    private static func secondScatterLabels(
        _ labels: [String], axes: ScatterAxes, showsX: Bool, chart: OfficeChart, plotRect: OfficeFrame, isRight: Bool, width: Double,
        axisFontSize: Double
    ) -> [PageElement] {
        let height = axisFontSize * 1.65
        var elements = labels.enumerated().map { index, text -> PageElement in
            let (frame, alignment) = columnLabelFrame(
                y: mapPlotValue(axes.y.ticks[index], scale: axes.y, plotRect: plotRect, isHorizontal: false).points,
                width: width, height: height, gap: 5, place: .low, axisAt: 0, isLowLeft: !isRight, plotRect: plotRect
            )
            return makeLabel(
                text, frame: frame, fontSize: axisFontSize, bold: false, color: .scheme(.text1), alignment: alignment, wraps: false,
                name: "ScatterSecYTick_\(index)"
            )
        }
        for (index, tick) in (showsX ? axes.x.ticks : []).enumerated() {
            let text = formatNumber(tick, format: chart.axes.secondaryX?.format ?? "General", in: chart)
            let frame = rowLabelFrame(
                x: mapPlotValue(tick, scale: axes.x, plotRect: plotRect, isHorizontal: true).points,
                width: max(24.0, estimateTextWidth(text, fontSize: axisFontSize) + 8.0), height: height, place: .high, axisAt: 0,
                isLowBelow: true, plotRect: plotRect
            )
            elements.append(makeLabel(
                text, frame: frame, fontSize: axisFontSize, bold: false, color: .scheme(.text1), alignment: .center, wraps: false,
                name: "ScatterSecXTick_\(index)"
            ))
        }
        return elements
    }

    private static func renderScatterAxes(
        chart: OfficeChart,
        xScale: AxisScale,
        yScale: AxisScale,
        yFormatted: [String],
        plotRect: OfficeFrame,
        places: AxisPlaces,
        labelWidth: Double,
        axisFontSize: Double,
        theme: Theme
    ) -> [PageElement] {
        var elements = minorGrid(of: yScale, plotRect: plotRect, isHorizontal: false, theme: theme)
            + minorGrid(of: xScale, plotRect: plotRect, isHorizontal: true, theme: theme)
        let tickH = axisFontSize * 1.65
        let yCrossVal = resolveAxisBaseline(
            scale: yScale, crosses: chart.primaryAxisCrosses, crossesAt: chart.primaryAxisCrossesAt
        )

        for (tIdx, tick) in yScale.ticks.enumerated() {
            let ty = mapPlotValue(tick, scale: yScale, plotRect: plotRect, isHorizontal: false)
            elements.append(.connector(Connector(
                from: OfficePoint(x: plotRect.x, y: ty), to: OfficePoint(x: plotRect.maxX, y: ty),
                geometry: "line",
                stroke: yScale.isSame(tick, yCrossVal) ? axisLineStroke(theme: theme) : gridLineStroke(theme: theme),
                name: "ScatterHGrid_\(tIdx)"
            )))
            guard places.valueLabels != .hidden else { continue }
            let (frame, alignment) = columnLabelFrame(
                y: ty.points, width: labelWidth, height: tickH, gap: 5, place: places.valueLabels,
                axisAt: valueAxisX(places, plotRect: plotRect, chart: chart), isLowLeft: !xScale.isReversed, plotRect: plotRect
            )
            elements.append(makeLabel(
                yFormatted[tIdx], frame: frame, fontSize: axisFontSize, bold: false, color: .scheme(.text1),
                alignment: alignment, wraps: false, name: "ScatterYTick_\(tIdx)"
            ))
        }
        let yCross = mapPlotValue(yCrossVal, scale: yScale, plotRect: plotRect, isHorizontal: false).points

        for (tIdx, tick) in xScale.ticks.enumerated() {
            let tx = mapPlotValue(tick, scale: xScale, plotRect: plotRect, isHorizontal: true)
            let isAxis = abs(xScale.fraction(tick) - places.valueAxis) < 1e-6
            elements.append(.connector(Connector(
                from: OfficePoint(x: tx, y: plotRect.y), to: OfficePoint(x: tx, y: plotRect.maxY),
                geometry: "line",
                stroke: isAxis ? axisLineStroke(theme: theme) : gridLineStroke(theme: theme),
                name: "ScatterVGrid_\(tIdx)"
            )))
            guard places.categoryLabels != .hidden else { continue }
            let lbl = formatNumber(tick, format: chart.axes.categoryFormat ?? "General", in: chart)
            let lblW = max(24.0, estimateTextWidth(lbl, fontSize: axisFontSize) + 8.0)
            elements.append(makeLabel(
                lbl,
                frame: rowLabelFrame(
                    x: tx.points, width: lblW, height: tickH, place: places.categoryLabels, axisAt: yCross,
                    isLowBelow: !yScale.isReversed, plotRect: plotRect
                ),
                fontSize: axisFontSize, bold: false, color: .scheme(.text1),
                alignment: .center, wraps: false, name: "ScatterXTick_\(tIdx)"
            ))
        }
        return elements
    }

    private static func renderScatterSeriesPoints(
        _ lines: [[ScatterPoint]],
        of ser: ChartSeries,
        seriesIndex sIdx: Int,
        chart: OfficeChart,
        axes: ScatterAxes,
        plotRect: OfficeFrame,
        connectLines: Bool,
        radius: (ScatterPoint) -> Double,
        isBubble: Bool,
        dataLabelFontSize: Double,
        into elements: inout [PageElement]
    ) {
        let color = seriesColor(index: sIdx, explicit: ser.color)
        func place(_ point: ScatterPoint) -> OfficePoint {
            OfficePoint(
                x: openPlotValue(point.x, scale: axes.x, plotRect: plotRect, isHorizontal: true),
                y: openPlotValue(point.y, scale: axes.y, plotRect: plotRect, isHorizontal: false)
            )
        }
        if connectLines {
            let stroke = OfficeStrokeStyle(width: .pt(2.0), color: color)
            for line in lines {
                for (start, end) in zip(line, line.dropFirst()) {
                    guard let part = clipped(from: place(start), to: place(end), in: plotRect) else { continue }
                    elements.append(.connector(Connector(
                        from: part.0, to: part.1, geometry: "line", stroke: stroke, name: "ScatterLine_\(sIdx)_\(start.index)"
                    )))
                }
            }
        }
        for point in lines.joined() where axes.x.shows(point.x) && axes.y.shows(point.y) {
            let pt = place(point), r = Length.pt(radius(point))
            let fill: OfficeFillStyle = isBubble ? .solid(color.withOpacity(62)) : .solid(color)
            let stroke = OfficeStrokeStyle(width: .pt(isBubble ? 1.2 : 0.9), color: isBubble ? color : .scheme(.background1))
            elements.append(.shape(AutoShape(
                .ellipse, frame: OfficeFrame(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2),
                fill: fill, stroke: stroke,
                name: isBubble ? "Bubble_\(sIdx)_\(point.index)" : "ScatterPt_\(sIdx)_\(point.index)"
            )))
            guard let look = chart.labelLook(of: ser, at: point.index), let label = pointLabel(
                look, of: LabelledPoint(index: point.index, value: point.y, x: point.x, size: isBubble ? point.size ?? 1 : nil), at: pt,
                gap: r.points + 1, usual: "r", in: ser, chart: chart, fontSize: dataLabelFontSize, name: "ScatterLbl_\(sIdx)_\(point.index)"
            ) else { continue }
            elements.append(label)
        }
    }
}
