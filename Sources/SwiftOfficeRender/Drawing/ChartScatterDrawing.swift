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
    private static func scatterPoints(of series: ChartSeries, in chart: OfficeChart) -> [[ScatterPoint]] {
        let kind = chart.effectiveKind(of: series)
        func size(_ index: Int) -> Double? {
            guard kind == .bubble, let sizes = series.bubbleSizes, sizes.indices.contains(index) else { return nil }
            return max(0, sanitizeValue(sizes[index]))
        }
        return lines(through: Array(series.values.indices), of: series, in: chart, kind: kind).map { line in
            line.map { index in
                let x = series.xValue(at: index, categories: chart.categories)
                return ScatterPoint(index: index, x: x, y: sanitizeValue(series.values[index]), size: size(index))
            }
        }
    }

    /// The axes that a part of the series shares.
    private struct ScatterAxes {
        let x: AxisScale
        let y: AxisScale
        var horizontal = false
    }

    static func expandScatterOrBubbleChart(
        chart: OfficeChart,
        in bounds: OfficeFrame,
        axisFontSize: Double,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> [PageElement] {
        let points = chart.series.map { scatterPoints(of: $0, in: chart) }
        let (main, second) = scatterAxes(of: points, in: chart, plot: bounds)
        let yFormatted = main.y.ticks.map { formatNumber($0, format: chart.numberFormat, in: chart) }
        func labelWidth(_ texts: [String]) -> Double {
            let width = texts.map { estimateTextWidth($0, fontSize: axisFontSize) }.max() ?? 24.0
            return min(width + 10.0, bounds.width.points * 0.24)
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
        renderScatterData(
            points, chart: chart, plot: plotRect, dataLabelFontSize: dataLabelFontSize, main: main, second: second, into: &elements
        )
        return elements
    }

    static func renderScatterOverlay(
        chart: OfficeChart, scale: AxisScale, secondary: AxisScale?, plot: OfficeFrame, horizontal: Bool,
        dataLabelFontSize: Double, into layers: inout ChartLayers
    ) {
        // Keep the original series indices and determine the shared X axes across all XY kinds.
        let points = chart.series.map { chart.effectiveKind(of: $0).isXY ? scatterPoints(of: $0, in: chart) : [] }
        let (main, second) = scatterAxes(
            of: points, in: chart, plot: plot, overlay: (scale, secondary), horizontal: horizontal
        )
        renderScatterData(
            points, chart: chart, plot: plot, dataLabelFontSize: dataLabelFontSize, main: main, second: second, into: &layers.markers
        )
    }

    private static func renderScatterData(
        _ points: [[[ScatterPoint]]], chart: OfficeChart, plot: OfficeFrame, dataLabelFontSize: Double,
        main: ScatterAxes, second: ScatterAxes?, into elements: inout [PageElement]
    ) {
        let maxBubble = points.lazy.joined().joined().map { $0.size ?? 1 }.max() ?? 0
        let maxRadius = min(plot.width.points, plot.height.points) * 0.11
        for (index, lines) in points.enumerated() where !lines.isEmpty {
            let axes = chart.series[index].usesSecondaryAxis ? second ?? main : main
            renderScatterSeriesPoints(
                lines, of: chart.series[index], seriesIndex: index, chart: chart, axes: axes, plotRect: plot,
                radius: { max(3.5, maxRadius * (maxBubble > 1e-12 ? (($0.size ?? 1) / maxBubble).squareRoot() : 0.5)) },
                dataLabelFontSize: dataLabelFontSize, into: &elements
            )
        }
    }

    /// The scales of the first axes, and of the second ones if some of the series use them.
    private static func scatterAxes(
        of points: [[[ScatterPoint]]], in chart: OfficeChart, plot: OfficeFrame,
        overlay: (main: AxisScale, second: AxisScale?)? = nil, horizontal: Bool = false
    ) -> (main: ScatterAxes, second: ScatterAxes?) {
        // What the labels leave in the height, and about that in the width.
        let (width, height) = (plot.width * 0.9, plot.height - .pt(chart.look.points(chart.look.valueSize) * 2.1 + 8))
        let hasSecond = chart.series.contains(where: \.usesSecondaryAxis)
        // `nil` stands for all series.
        func values(isSecondary: Bool?, _ value: (ScatterPoint) -> Double, _ reach: (ChartSeries) -> [Double]) -> [Double] {
            zip(chart.series, points).filter { !hasSecond || isSecondary == nil || $0.0.usesSecondaryAxis == isSecondary }
                .flatMap { $0.1.joined().map(value) + ($0.1.isEmpty ? [] : reach($0.0)) }
        }
        func xScale(isSecondary: Bool?, _ options: ChartAxisScale, isReversed: Bool) -> AxisScale {
            let xs = values(isSecondary: isSecondary, \.x) { xReach(of: $0, in: chart) }
            let length = overlay == nil ? width : (horizontal ? plot.height : plot.width)
            var scale = computeAxisScale(
                minData: xs.min() ?? 0, maxData: xs.max() ?? 1, positive: xs.lazy.filter { $0 > 0 }.min(), options: options,
                minorGrid: isSecondary == true ? nil : chart.axes.xMinorGrid,
                room: chart.look.steps(along: length, in: plot.width, isHorizontal: !horizontal)
            )
            scale.isReversed = isReversed
            return scale
        }
        func axes(isSecondary: Bool, x: AxisScale) -> ScatterAxes {
            if let overlay {
                let y = isSecondary ? overlay.second ?? overlay.main : overlay.main
                return ScatterAxes(x: x, y: y, horizontal: horizontal)
            }
            let ys = values(isSecondary: isSecondary, \.y) { series in
                let curves = trendCurves(of: series, xs: xValues(of: series, in: chart))
                return statisticsReach(of: series, tops: series.values, curves: curves).map { [$0.low, $0.high] } ?? []
            }
            let y = valueScale(of: chart, from: ys.min() ?? 0, to: ys.max() ?? 1, isSecondary: isSecondary, length: height)
            return ScatterAxes(x: x, y: y)
        }
        let own = hasSecond ? chart.axes.secondaryX : nil
        let x = xScale(isSecondary: own == nil ? nil : false, chart.xAxisScale, isReversed: chart.reversesCategories)
        guard hasSecond else { return (axes(isSecondary: false, x: x), nil) }
        let secondX = own.map { xScale(isSecondary: true, $0.scale, isReversed: $0.isReversed) } ?? x
        return (axes(isSecondary: false, x: x), axes(isSecondary: true, x: secondX))
    }

    private static func xValues(of series: ChartSeries, in chart: OfficeChart) -> [Double] {
        series.values.indices.map { series.xValue(at: $0, categories: chart.categories) }
    }

    /// The X values that forecasts and error bars reach.
    private static func xReach(of series: ChartSeries, in chart: OfficeChart) -> [Double] {
        let bars = series.statistics.errorBars.filter(\.isAlongX), lines = series.statistics.trendlines
        guard !bars.isEmpty || !lines.isEmpty else { return [] }
        let xs = xValues(of: series, in: chart)
        let curves = trendCurves(of: series, xs: xs).flatMap { [$0.points.first?.x, $0.points.last?.x].compactMap { $0 } }
        return curves + bars.flatMap { $0.spans(of: xs, blanks: series.blankPoints).flatMap { $0?.ends ?? [] } }
    }

    private static func secondScatterLabels(
        _ labels: [String], axes: ScatterAxes, showsX: Bool, chart: OfficeChart, plotRect: OfficeFrame, isRight: Bool, width: Double,
        axisFontSize: Double
    ) -> [PageElement] {
        let height = axisFontSize * 1.65
        var elements = chart.look.secondaryValueLine.map { stroke -> [PageElement] in
            guard chart.axes.secondaryValueLabels != .deleted else { return [] }
            return secondValueAxis(chart: chart, scale: axes.y, stroke: stroke, isLevel: false, isLast: isRight, in: plotRect)
        } ?? []
        elements += labels.enumerated().map { index, text -> PageElement in
            let (frame, alignment) = columnLabelFrame(
                y: mapPlotValue(axes.y.ticks[index], scale: axes.y, plotRect: plotRect, isHorizontal: false).points,
                width: width, height: height, gap: 5, place: .low, axisAt: 0, isLowLeft: !isRight, plotRect: plotRect
            )
            return makeLabel(
                text, frame: frame, fontSize: axisFontSize, bold: false, color: .scheme(.text1), alignment: alignment, wraps: false,
                role: .axis, name: "ScatterSecYTick_\(index)"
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
                role: .axis, name: "ScatterSecXTick_\(index)"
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
            elements += line(
                from: OfficePoint(x: plotRect.x, y: ty), to: OfficePoint(x: plotRect.maxX, y: ty),
                stroke: yScale.isSame(tick, yCrossVal) ? chart.look.categoryLine ?? chart.look.valueGrid : chart.look.valueGrid,
                name: "ScatterHGrid_\(tIdx)"
            )
            guard places.valueLabels != .hidden else { continue }
            let (frame, alignment) = columnLabelFrame(
                y: ty.points, width: labelWidth, height: tickH, gap: 5, place: places.valueLabels,
                axisAt: valueAxisX(places, plotRect: plotRect, chart: chart), isLowLeft: !xScale.isReversed, plotRect: plotRect
            )
            elements.append(makeLabel(
                yFormatted[tIdx], frame: frame, fontSize: axisFontSize, bold: false, color: .scheme(.text1),
                alignment: alignment, wraps: false, role: .axis, name: "ScatterYTick_\(tIdx)"
            ))
        }
        let yCross = mapPlotValue(yCrossVal, scale: yScale, plotRect: plotRect, isHorizontal: false).points

        for (tIdx, tick) in xScale.ticks.enumerated() {
            let tx = mapPlotValue(tick, scale: xScale, plotRect: plotRect, isHorizontal: true)
            let isAxis = abs(xScale.fraction(tick) - places.valueAxis) < 1e-6
            elements += line(
                from: OfficePoint(x: tx, y: plotRect.y), to: OfficePoint(x: tx, y: plotRect.maxY),
                stroke: isAxis ? chart.look.valueLine ?? chart.look.categoryGrid : chart.look.categoryGrid,
                name: "ScatterVGrid_\(tIdx)"
            )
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
                alignment: .center, wraps: false, role: .axis, name: "ScatterXTick_\(tIdx)"
            ))
        }
        // Marks stand on the outer side, which changes with the direction of the other axis.
        let yAxis = AxisLine(
            place: valueAxisX(places, plotRect: plotRect, chart: chart), isLevel: false,
            isOutwardAfter: (places.valueAxis < 1) == xScale.isReversed, stroke: chart.look.valueLine, zoom: chart.look.zoom
        )
        let xAxis = AxisLine(
            place: yCross, isLevel: true, isOutwardAfter: (yScale.fraction(yCrossVal) < 1) != yScale.isReversed,
            stroke: chart.look.categoryLine, zoom: chart.look.zoom
        )
        elements += valueTickMarks(chart.axes.valueTicks, on: yAxis, scale: yScale, plotRect: plotRect, name: "ValTickMark")
        elements += valueTickMarks(chart.axes.categoryTicks, on: xAxis, scale: xScale, plotRect: plotRect, name: "XTickMark")
        return elements
    }

    private static func renderScatterStatistics(
        of series: ChartSeries, at index: Int, chart: OfficeChart, plotRect: OfficeFrame, fontSize: Double,
        into elements: inout [PageElement], place: (Double, Double) -> OfficePoint
    ) {
        guard !series.statistics.errorBars.isEmpty || !series.statistics.trendlines.isEmpty else { return }
        let xs = xValues(of: series, in: chart), ys = series.values
        for isAlongX in [true, false] {
            let values = isAlongX ? xs : ys
            elements += errorBarElements(
                of: series, at: index, isAlongX: isAlongX, values: values, tops: values, in: plotRect, zoom: chart.look.zoom,
                place: { isAlongX ? place($1, ys[$0]) : place(xs[$0], $1) }
            )
        }
        let (lines, labels) = trendElements(
            trendCurves(of: series, xs: xs), of: series, at: index, chart: chart, in: plotRect, fontSize: fontSize, place: place
        )
        elements += lines + labels
    }

    private static func renderScatterSeriesPoints(
        _ lines: [[ScatterPoint]],
        of ser: ChartSeries,
        seriesIndex sIdx: Int,
        chart: OfficeChart,
        axes: ScatterAxes,
        plotRect: OfficeFrame,
        radius: (ScatterPoint) -> Double,
        dataLabelFontSize: Double,
        into elements: inout [PageElement]
    ) {
        let color = ser.color ?? automaticColor(of: ser, at: sIdx)
        func place(_ point: ScatterPoint) -> OfficePoint {
            let x = openPlotValue(point.x, scale: axes.x, plotRect: plotRect, isHorizontal: !axes.horizontal)
            let y = openPlotValue(point.y, scale: axes.y, plotRect: plotRect, isHorizontal: axes.horizontal)
            return axes.horizontal ? OfficePoint(x: y, y: x) : OfficePoint(x: x, y: y)
        }
        let kind = chart.effectiveKind(of: ser), isBubble = kind == .bubble
        for line in isBubble ? [] : lines {
            elements += lineElements(
                through: line.map(place), of: ser, at: sIdx, kind: kind, in: plotRect, name: { "ScatterLine_\(sIdx)_\(line[$0].index)" }
            )
        }
        renderScatterStatistics(
            of: ser, at: sIdx, chart: chart, plotRect: plotRect, fontSize: dataLabelFontSize, into: &elements,
            place: { place(ScatterPoint(index: 0, x: $0, y: $1, size: nil)) }
        )
        for point in lines.joined() where axes.x.shows(point.x) && axes.y.shows(point.y) {
            let pt = place(point), r = Length.pt(isBubble ? radius(point) : marker(of: ser, at: sIdx, kind: kind).size / 2)
            if isBubble {
                elements.append(.shape(AutoShape(
                    .ellipse, frame: OfficeFrame(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2),
                    fill: .solid(color), stroke: nil, name: "Bubble_\(sIdx)_\(point.index)"
                )))
            } else {
                elements += markers(of: ser, at: sIdx, kind: kind, on: pt, name: "ScatterPt_\(sIdx)_\(point.index)")
            }
            guard let look = chart.labelLook(of: ser, at: point.index), let label = pointLabel(
                look, of: LabelledPoint(index: point.index, value: point.y, x: point.x, size: isBubble ? point.size ?? 1 : nil), at: pt,
                gap: r.points + 1, usual: "r", in: ser, chart: chart, fontSize: dataLabelFontSize, name: "ScatterLbl_\(sIdx)_\(point.index)"
            ) else { continue }
            elements.append(label)
        }
    }
}
