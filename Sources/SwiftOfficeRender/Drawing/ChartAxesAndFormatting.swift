import Foundation
import SwiftOfficeCore

// MARK: - Chart Axes Layout and Color Utilities

extension VisualElements {
    static func resolveAxisBaseline(
        scale: AxisScale,
        crosses: ChartAxisCrosses,
        crossesAt: Double?
    ) -> Double {
        if let at = crossesAt, at.isFinite {
            return clampDouble(at, min: scale.min, max: scale.max)
        }
        switch crosses {
        case .min: return scale.min
        case .max: return scale.max
        case .autoZero: return clampDouble(0.0, min: scale.min, max: scale.max)
        }
    }

    static func layoutHorizontalBarAxes(
        chart: OfficeChart,
        scale: AxisScale,
        secondaryScale: AxisScale?,
        categories: CategoryAxis,
        in bounds: OfficeFrame,
        axisFontSize: Double,
        theme: Theme
    ) -> (OfficeFrame, [PageElement]) {
        let categoryFont = chart.look.points(chart.look.categorySize)
        let maxCatWidthPt = categories.samples.map { estimateTextWidth($0, fontSize: categoryFont) }.max() ?? 30.0
        let leftMarginPt = min(maxCatWidthPt + 12.0, bounds.width.points * 0.35)
        let bottomMarginPt = min(bounds.height.points * 0.24, axisFontSize * 2.1)
        // Half of the last number stands beyond the plot.
        let lastTick = scale.ticks.last.map { formatNumber($0, format: chart.numberFormat, in: chart) } ?? ""
        let rightMarginPt = min(bounds.width.points * 0.16, max(10, estimateTextWidth(lastTick, fontSize: axisFontSize) / 2 + 2))
        let places = axisPlaces(of: chart, scale: scale, categories: categories, midCategoryAlignment: false)
        let sides = switch places.categoryLabels {
        case .low: (low: leftMarginPt, high: rightMarginPt)
        case .high: (low: rightMarginPt, high: leftMarginPt)
        case .inside, .hidden: (low: rightMarginPt, high: rightMarginPt)
        }
        let isValueLow = places.valueLabels == .low, isValueHigh = places.valueLabels == .high
        let showsSecond = secondaryScale != nil && ![.none, .deleted].contains(chart.axes.secondaryValueLabels)
        let ends = (
            low: isValueLow || (showsSecond && isValueHigh) ? bottomMarginPt : 6.0,
            high: isValueHigh || (showsSecond && !isValueHigh) ? bottomMarginPt : 6.0
        )
        let (left, right) = scale.isReversed ? (sides.high, sides.low) : (sides.low, sides.high)
        let (top, bottom) = chart.reversesCategories ? (ends.low, ends.high) : (ends.high, ends.low)

        let plotRect = OfficeFrame.pt(
            x: bounds.x.points + left,
            y: bounds.y.points + top,
            width: max(0.0, bounds.width.points - left - right),
            height: max(0.0, bounds.height.points - top - bottom)
        )
        guard plotRect.width > .pt(2), plotRect.height > .pt(2) else { return (plotRect, []) }

        var elements: [PageElement] = []
        let tickLblH = axisFontSize * 1.65
        let baseVal = resolveAxisBaseline(
            scale: scale, crosses: chart.primaryAxisCrosses, crossesAt: chart.primaryAxisCrossesAt
        )

        for grid in [scale, secondaryScale].compactMap({ $0 }) {
            elements += minorGrid(of: grid, plotRect: plotRect, isHorizontal: true, theme: theme)
        }
        for (tIdx, tick) in scale.ticks.enumerated() {
            let tx = mapPlotValue(tick, scale: scale, plotRect: plotRect, isHorizontal: true)
            elements += line(
                from: OfficePoint(x: tx, y: plotRect.y), to: OfficePoint(x: tx, y: plotRect.maxY),
                stroke: scale.isSame(tick, baseVal) ? chart.look.categoryLine ?? chart.look.valueGrid : chart.look.valueGrid,
                name: "ValGrid_\(tIdx)"
            )
            guard places.valueLabels != .hidden else { continue }
            let text = formatNumber(tick, format: chart.numberFormat, in: chart)
            let lblW = max(24.0, estimateTextWidth(text, fontSize: axisFontSize) + 8.0)
            elements.append(makeLabel(
                text,
                frame: rowLabelFrame(
                    x: tx.points, width: lblW, height: tickLblH, place: places.valueLabels,
                    axisAt: valueAxisY(places, plotRect: plotRect, chart: chart),
                    isLowBelow: !chart.reversesCategories, plotRect: plotRect
                ),
                fontSize: axisFontSize, bold: false, color: .scheme(.text1),
                alignment: .center, wraps: false, role: .axis, name: "ValTick_\(tIdx)"
            ))
        }

        if let secondaryScale, showsSecond {
            elements += horizontalSecondaryLabels(
                chart: chart, scale: secondaryScale, plot: plotRect, fontSize: axisFontSize, below: isValueHigh != chart.reversesCategories
            )
        }
        let axisY = Length.pt(valueAxisY(places, plotRect: plotRect, chart: chart))
        elements += line(
            from: OfficePoint(x: plotRect.x, y: axisY), to: OfficePoint(x: plotRect.maxX, y: axisY), stroke: chart.look.valueLine,
            name: "ValueAxis"
        )
        elements += axisMarks(
            chart: chart, scale: scale, second: secondaryScale, categories: categories, places: places, isHorizontal: true,
            fitting: plotRect.height.points / (categoryFont * 1.2), plotRect: plotRect
        )

        if categories.places > 0, places.categoryLabels != .hidden {
            let baseX = mapPlotValue(baseVal, scale: scale, plotRect: plotRect, isHorizontal: true).points
            let slotH = plotRect.height.points / Double(categories.places)
            for label in categories.labels(fitting: plotRect.height.points / (categoryFont * 1.2), isHorizontal: true) {
                let cy = plotRect.y.points + slotH * (Double(label.slot) + 0.5), width = max(8.0, leftMarginPt - 6.0)
                let text = wrapped(label.text, to: width, fontSize: categoryFont)
                let (frame, alignment) = columnLabelFrame(
                    y: cy, width: width, height: labelSize(text, fontSize: categoryFont).height, gap: 6, place: places.categoryLabels,
                    axisAt: baseX, isLowLeft: !scale.isReversed, plotRect: plotRect
                )
                elements.append(makeLabel(
                    text, frame: frame,
                    fontSize: categoryFont, bold: false, color: .scheme(.text1),
                    alignment: alignment, wraps: false, role: .axis, name: "CatLabel_\(label.index)"
                ))
            }
        }
        return (plotRect, elements)
    }

    private static func horizontalSecondaryLabels(
        chart: OfficeChart, scale: AxisScale, plot: OfficeFrame, fontSize: Double, below: Bool
    ) -> [PageElement] {
        scale.ticks.enumerated().map { index, tick in
            let text = formatNumber(tick, format: chart.axes.secondaryFormat ?? "General", in: chart)
            let frame = rowLabelFrame(
                x: mapPlotValue(tick, scale: scale, plotRect: plot, isHorizontal: true).points,
                width: max(24, estimateTextWidth(text, fontSize: fontSize) + 8), height: fontSize * 1.65,
                place: .low, axisAt: 0, isLowBelow: below, plotRect: plot
            )
            return makeLabel(
                text, frame: frame, fontSize: fontSize, bold: false, color: .scheme(.text1),
                alignment: .center, wraps: false, role: .axis, name: "SecValTick_\(index)"
            )
        }
    }

    static func layoutVerticalAxes(
        chart: OfficeChart,
        scale: AxisScale,
        secondaryScale: AxisScale?,
        categories: CategoryAxis,
        midCategoryAlignment: Bool,
        in bounds: OfficeFrame,
        axisFontSize: Double,
        theme: Theme
    ) -> (OfficeFrame, [PageElement]) {
        let formattedTicks = scale.ticks.map { formatNumber($0, format: chart.numberFormat, in: chart) }
        let maxTickW = formattedTicks.map { estimateTextWidth($0, fontSize: axisFontSize) }.max() ?? 24.0
        let leftMarginPt = min(maxTickW + 10.0, bounds.width.points * 0.24)

        let secFormatted = secondaryScale?.ticks.map { formatNumber($0, format: chart.axes.secondaryFormat ?? "General", in: chart) } ?? []
        let rightMarginPt: Double = if let secondaryScale, !secondaryScale.ticks.isEmpty {
            min((secFormatted.map { estimateTextWidth($0, fontSize: axisFontSize) }.max() ?? 24.0) + 10.0, bounds.width.points * 0.22)
        } else {
            midCategoryAlignment ? 12.0 : 8.0
        }

        let places = axisPlaces(of: chart, scale: scale, categories: categories, midCategoryAlignment: midCategoryAlignment)
        // The labels of the second axis stand opposite those of the first.
        let isValueLeft = (places.valueLabels == .high) == chart.reversesCategories
        let showsValues = places.valueLabels == .low || places.valueLabels == .high
        let valueSidePt = showsValues ? leftMarginPt : 8.0
        let (left, right) = isValueLeft ? (valueSidePt, rightMarginPt) : (rightMarginPt, valueSidePt)

        let width = max(0, bounds.width.points - left - right), spaces = midCategoryAlignment ? categories.places - 1 : categories.places
        let names = categoryLabels(
            categories, slot: width / Double(max(1, spaces)), fontSize: chart.look.points(chart.look.categorySize),
            room: bounds.height.points * 0.35
        )
        // Half of the number at an end of the axis stands beyond it.
        let lowPt = places.categoryLabels == .low ? names.height + 6 : axisFontSize * 0.6
        let highPt = places.categoryLabels == .high ? names.height + 6 : axisFontSize * 0.6
        let (top, bottom) = scale.isReversed ? (lowPt, highPt) : (highPt, lowPt)

        let plotRect = OfficeFrame.pt(
            x: bounds.x.points + left,
            y: bounds.y.points + top,
            width: max(0.0, bounds.width.points - left - right),
            height: max(0.0, bounds.height.points - top - bottom)
        )
        guard plotRect.width > .pt(2), plotRect.height > .pt(2) else { return (plotRect, []) }

        var elements: [PageElement] = []
        let tickLblH = axisFontSize * 1.65
        let baseVal = resolveAxisBaseline(
            scale: scale, crosses: chart.primaryAxisCrosses, crossesAt: chart.primaryAxisCrossesAt
        )

        for grid in [scale, secondaryScale].compactMap({ $0 }) {
            elements += minorGrid(of: grid, plotRect: plotRect, isHorizontal: false, theme: theme)
        }
        for (tIdx, tick) in scale.ticks.enumerated() {
            let ty = mapPlotValue(tick, scale: scale, plotRect: plotRect, isHorizontal: false)
            elements += line(
                from: OfficePoint(x: plotRect.x, y: ty), to: OfficePoint(x: plotRect.maxX, y: ty),
                stroke: scale.isSame(tick, baseVal) ? chart.look.categoryLine ?? chart.look.valueGrid : chart.look.valueGrid,
                name: "HGrid_\(tIdx)"
            )
            guard places.valueLabels != .hidden else { continue }
            let (frame, alignment) = columnLabelFrame(
                y: ty.points, width: max(8.0, leftMarginPt - 5.0), height: tickLblH, gap: 5, place: places.valueLabels,
                axisAt: valueAxisX(places, plotRect: plotRect, chart: chart), isLowLeft: !chart.reversesCategories, plotRect: plotRect
            )
            elements.append(makeLabel(
                formattedTicks[tIdx], frame: frame, fontSize: axisFontSize, bold: false, color: .scheme(.text1),
                alignment: alignment, wraps: false, role: .axis, name: "YTick_\(tIdx)"
            ))
        }
        let axisX = Length.pt(valueAxisX(places, plotRect: plotRect, chart: chart))
        elements += line(
            from: OfficePoint(x: axisX, y: plotRect.y), to: OfficePoint(x: axisX, y: plotRect.maxY), stroke: chart.look.valueLine,
            name: "ValueAxis"
        )
        elements += axisMarks(
            chart: chart, scale: scale, second: secondaryScale, categories: categories, places: places, isHorizontal: false,
            fitting: names.fitting, isAtCategories: midCategoryAlignment, plotRect: plotRect
        )

        if let secondaryScale, ![.none, .deleted].contains(chart.axes.secondaryValueLabels) {
            for (tIdx, tick) in secondaryScale.ticks.enumerated() {
                let ty = mapPlotValue(tick, scale: secondaryScale, plotRect: plotRect, isHorizontal: false)
                let (frame, alignment) = columnLabelFrame(
                    y: ty.points, width: max(8.0, rightMarginPt - 5.0), height: tickLblH, gap: 5, place: .low, axisAt: 0,
                    isLowLeft: !isValueLeft, plotRect: plotRect
                )
                elements.append(makeLabel(
                    secFormatted[tIdx], frame: frame, fontSize: axisFontSize, bold: false, color: .scheme(.text1),
                    alignment: alignment, wraps: false, role: .axis, name: "SecYTick_\(tIdx)"
                ))
            }
        }

        if places.categoryLabels != .hidden {
            let baseY = mapPlotValue(baseVal, scale: scale, plotRect: plotRect, isHorizontal: false).points
            let frame = rowLabelFrame(
                x: 0, width: 0, height: names.height, gap: 2, place: places.categoryLabels,
                axisAt: baseY, isLowBelow: !scale.isReversed, plotRect: plotRect
            )
            let slot = plotRect.width.points / Double(max(1, spaces)), start = midCategoryAlignment ? 0 : 0.5
            elements += names.elements(
                in: frame, isBelow: frame.y.points >= baseY || frame.y >= plotRect.maxY,
                place: { plotRect.x.points + slot * (Double($0) + start) }
            )
        }
        return (plotRect, elements)
    }

    /// The line of the second value axis and the marks on all axes of a chart with categories.
    private static func axisMarks(
        chart: OfficeChart, scale: AxisScale, second: AxisScale?, categories: CategoryAxis, places: AxisPlaces, isHorizontal: Bool,
        fitting: Double, isAtCategories: Bool = false, plotRect: OfficeFrame
    ) -> [PageElement] {
        let valuePlace = isHorizontal
            ? valueAxisY(places, plotRect: plotRect, chart: chart) : valueAxisX(places, plotRect: plotRect, chart: chart)
        // The low end of the categories is on the left, but at the bottom beside bars.
        let isLowFirst = chart.reversesCategories == isHorizontal, isValueFirst = (places.valueAxis < 1) == isLowFirst
        let valueAxis = AxisLine(
            place: valuePlace, isLevel: isHorizontal, isOutwardAfter: !isValueFirst, stroke: chart.look.valueLine, zoom: chart.look.zoom
        )
        var elements = valueTickMarks(chart.axes.valueTicks, on: valueAxis, scale: scale, plotRect: plotRect, name: "ValTickMark")

        let base = resolveAxisBaseline(scale: scale, crosses: chart.primaryAxisCrosses, crossesAt: chart.primaryAxisCrossesAt)
        let categoryAxis = AxisLine(
            place: mapPlotValue(base, scale: scale, plotRect: plotRect, isHorizontal: isHorizontal).points, isLevel: !isHorizontal,
            // Values rise to the right and upwards, so the low end of a level axis comes first and that of an upright one last.
            isOutwardAfter: (scale.fraction(base) < 1) == (isHorizontal == scale.isReversed), stroke: chart.look.categoryLine,
            zoom: chart.look.zoom
        )
        elements += categoryTickMarks(
            of: chart, on: categoryAxis, categories: categories, fitting: fitting, isAtCategories: isAtCategories, plotRect: plotRect
        )
        guard let second, let stroke = chart.look.secondaryValueLine, chart.axes.secondaryValueLabels != .deleted else { return elements }
        return elements + secondValueAxis(
            chart: chart, scale: second, stroke: stroke, isLevel: isHorizontal, isLast: isValueFirst, in: plotRect
        )
    }

    /// The line and the marks of the second value axis, which stands opposite the first one.
    static func secondValueAxis(
        chart: OfficeChart, scale: AxisScale, stroke: OfficeStrokeStyle, isLevel: Bool, isLast: Bool, in plotRect: OfficeFrame
    ) -> [PageElement] {
        let place = isLevel ? (isLast ? plotRect.maxY : plotRect.y) : (isLast ? plotRect.maxX : plotRect.x)
        let start = isLevel ? OfficePoint(x: plotRect.x, y: place) : OfficePoint(x: place, y: plotRect.y)
        let end = isLevel ? OfficePoint(x: plotRect.maxX, y: place) : OfficePoint(x: place, y: plotRect.maxY)
        let axis = AxisLine(place: place.points, isLevel: isLevel, isOutwardAfter: isLast, stroke: stroke, zoom: chart.look.zoom)
        return line(from: start, to: end, stroke: stroke, name: "SecondaryValueAxis")
            + valueTickMarks(chart.axes.secondaryValueTicks, on: axis, scale: scale, plotRect: plotRect, name: "SecValTickMark")
    }

    static func minorGrid(of scale: AxisScale, plotRect: OfficeFrame, isHorizontal: Bool, theme: Theme) -> [PageElement] {
        guard scale.hasMinorGrid else { return [] }
        let stroke = OfficeStrokeStyle(width: .pt(0.3), color: subtleGridColor(theme: theme))
        return scale.minorTicks.enumerated().map { index, value in
            let at = mapPlotValue(value, scale: scale, plotRect: plotRect, isHorizontal: isHorizontal)
            return .connector(Connector(
                from: isHorizontal ? OfficePoint(x: at, y: plotRect.y) : OfficePoint(x: plotRect.x, y: at),
                to: isHorizontal ? OfficePoint(x: at, y: plotRect.maxY) : OfficePoint(x: plotRect.maxX, y: at),
                geometry: "line", stroke: stroke, name: "MinorGrid_\(index)"
            ))
        }
    }
}

// MARK: - Where Axes and Their Labels Stand

extension VisualElements {
    /// The end of the other axis that labels stand at. `low` is where its first category or lowest value is.
    enum AxisLabelPlace {
        case low, high
        /// Beside an axis within the plot.
        case inside
        case hidden

        init(_ labels: ChartAxisLayout.Labels, axisAt fraction: Double) {
            self = switch labels {
            case .none, .deleted: .hidden
            case .low: .low
            case .high: .high
            case .nextTo: fraction <= 0 ? .low : fraction >= 1 ? .high : .inside
            }
        }
    }

    struct AxisPlaces {
        let categoryLabels: AxisLabelPlace
        let valueLabels: AxisLabelPlace
        /// How far the value axis stands from the low end of the categories, from 0 to 1.
        let valueAxis: Double

        /// `nil` if the value axis is at an edge of the plot.
        var innerValueAxis: Double? { valueAxis > 0 && valueAxis < 1 ? valueAxis : nil }
    }

    static func axisPlaces(of chart: OfficeChart, scale: AxisScale, categories: CategoryAxis, midCategoryAlignment: Bool) -> AxisPlaces {
        let valueAxis: Double = if let category = chart.axes.valueAxisCrossesAt {
            clampDouble(
                categories.edge(at: category) / Double(max(1, midCategoryAlignment ? categories.places - 1 : categories.places)),
                min: 0, max: 1
            )
        } else {
            chart.axes.valueAxisCrosses == .max ? 1 : 0
        }
        return axisPlaces(of: chart, scale: scale, valueAxis: valueAxis)
    }

    static func axisPlaces(of chart: OfficeChart, scale: AxisScale, valueAxis: Double) -> AxisPlaces {
        let base = resolveAxisBaseline(scale: scale, crosses: chart.primaryAxisCrosses, crossesAt: chart.primaryAxisCrossesAt)
        return AxisPlaces(
            categoryLabels: AxisLabelPlace(chart.axes.categoryLabels, axisAt: scale.fraction(base)),
            valueLabels: AxisLabelPlace(chart.axes.valueLabels, axisAt: valueAxis), valueAxis: valueAxis
        )
    }

    /// The place of a bar among those of its category, from the left or from the top.
    static func slot(of index: Int, count: Int, in chart: OfficeChart, isHorizontal: Bool) -> Int {
        chart.reversesCategories == isHorizontal ? index : count - 1 - index
    }

    static func valueAxisX(_ places: AxisPlaces, plotRect: OfficeFrame, chart: OfficeChart) -> Double {
        plotRect.x.points + plotRect.width.points * (chart.reversesCategories ? 1 - places.valueAxis : places.valueAxis)
    }

    /// The value axis of a bar chart, whose first category is at the bottom.
    static func valueAxisY(_ places: AxisPlaces, plotRect: OfficeFrame, chart: OfficeChart) -> Double {
        plotRect.y.points + plotRect.height.points * (chart.reversesCategories ? places.valueAxis : 1 - places.valueAxis)
    }

    /// A label left or right of the plot or of an axis in it, centered at `y`.
    static func columnLabelFrame(
        y: Double, width: Double, height: Double, gap: Double, place: AxisLabelPlace, axisAt axis: Double, isLowLeft: Bool,
        plotRect: OfficeFrame
    ) -> (OfficeFrame, OfficeTextAlignment) {
        let isLeft = (place == .high) != isLowLeft
        let edge = place == .inside ? axis : isLeft ? plotRect.x.points : plotRect.maxX.points
        return (
            .pt(x: isLeft ? edge - gap - width : edge + gap, y: y - height / 2, width: width, height: height), isLeft ? .trailing : .leading
        )
    }

    /// A label above or below the plot or an axis in it, centered at `x`.
    static func rowLabelFrame(
        x: Double, width: Double, height: Double, gap: Double = 0, place: AxisLabelPlace, axisAt axis: Double, isLowBelow: Bool,
        plotRect: OfficeFrame
    ) -> OfficeFrame {
        let isBelow = (place == .high) != isLowBelow
        let edge = place == .inside ? axis : isBelow ? plotRect.maxY.points + gap : plotRect.y.points - gap
        return .pt(x: x - width / 2, y: isBelow ? edge + 2 : edge - 2 - height, width: width, height: height)
    }

    static func line(from start: OfficePoint, to end: OfficePoint, stroke: OfficeStrokeStyle?, name: String) -> [PageElement] {
        stroke.map { [.connector(Connector(from: start, to: end, geometry: "line", stroke: $0, name: name))] } ?? []
    }
}

// MARK: - Extents and Color Helpers

extension VisualElements {
    static func normalizedPercentChart(_ chart: OfficeChart, groups: [OfficeChart.PlotGroup]) -> OfficeChart {
        var copy = chart
        for group in groups where group.kind.isPercent {
            let count = group.indices.map { chart.series[$0].values.count }.max() ?? 0
            // Sum relative magnitudes so even several values near Double.greatestFiniteMagnitude fit.
            var scales = [Double](repeating: 0, count: count)
            for index in group.indices {
                for (point, value) in chart.series[index].values.enumerated() {
                    scales[point] = max(scales[point], abs(sanitizeValue(value)))
                }
            }
            var totals = [Double](repeating: 0, count: count)
            for index in group.indices {
                for (point, value) in chart.series[index].values.enumerated() where scales[point] > 0 {
                    totals[point] += abs(sanitizeValue(value)) / scales[point]
                }
            }
            for index in group.indices { copy.series[index].normalizePercent(by: totals, scales: scales) }
            if group.usesSecondaryAxis {
                if (copy.axes.secondaryFormat ?? "General") == "General" { copy.axes.secondaryFormat = "0%" }
            } else if copy.numberFormat == "General" {
                copy.numberFormat = "0%"
            }
        }
        return copy
    }

    static func automaticColor(of series: ChartSeries, at index: Int) -> OfficeColor {
        if let shade = series.looks.automaticColor { return shade }
        let base = OfficeColor.scheme(chartAccentCycle[index % chartAccentCycle.count])
        switch index / chartAccentCycle.count {
        case 0: return base
        case 1: return base.shaded(75)
        default: return base.tinted(65)
        }
    }

    /// How a bar or slice is painted.
    struct PointPaint {
        let fill: OfficeFillStyle
        let line: OfficeStrokeStyle?
        let explosion: Double
    }

    /// `automatic` is the place in the row of accent colours, for points without a colour of their own.
    static func paint(
        at index: Int, of series: ChartSeries, automatic: Int, line: OfficeStrokeStyle? = nil, isNegative: Bool = false
    ) -> PointPaint {
        if isNegative, series.looks.invertsNegatives {
            return PointPaint(
                fill: .solid(.scheme(.background1)), line: OfficeStrokeStyle(width: .pt(0.75), color: .scheme(.text1)), explosion: 0
            )
        }
        let look = series.looks.look(at: index, color: series.color)
        let color = series.looks.fillColor(series.color)
            ?? series.looks.styleColor.map { $0.styleShade(automatic, of: series.values.count) }
            ?? automaticColor(of: series, at: automatic)
        let fill = look.fill ?? .solid(color)
        return PointPaint(fill: fill, line: look.line ?? line, explosion: look.explosion ?? 0)
    }

    /// Whether the bars of an only series differ in colour, so that the legend names them instead of the series.
    static func variesBars(of chart: OfficeChart) -> Bool {
        guard chart.series.count == 1, let series = chart.series.first, series.looks.isVaried else { return false }
        switch series.seriesKind ?? chart.kind {
        case .columnClustered, .columnStacked, .columnPercentStacked, .barClustered, .barStacked, .barPercentStacked: return true
        default: return false
        }
    }

    static func categoryName(at index: Int, in chart: OfficeChart) -> String {
        // Office numbers the points only where a chart has no categories ([MS-OI29500] 2.1.1443).
        if chart.categories.isEmpty { return "\(index + 1)" }
        guard index < chart.categories.count else { return "" }
        let name = chart.categories[index]
        guard !chart.kind.isXY, let format = chart.axes.categoryFormat, let number = DrawingMLChartReader.number(name) else { return name }
        return formatNumber(number, format: format, in: chart)
    }

    static func makeLabel(
        _ text: String,
        frame: OfficeFrame,
        fontSize: Double,
        bold: Bool,
        color: OfficeColor,
        alignment: OfficeTextAlignment,
        wraps: Bool,
        rotation: Double = 0,
        role: TextBox.ChartLabelRole? = nil,
        name: String
    ) -> PageElement {
        let style = TextStyle(fontSize: fontSize, isBold: bold ? true : nil, color: color)
        let paragraphs = text.split(separator: "\n", omittingEmptySubsequences: false).map {
            TextParagraph(String($0), style: style, alignment: alignment, bullet: .none)
        }
        let body = TextBody(paragraphs: paragraphs, insets: .zero, verticalAnchor: .middle, wrapsText: wraps)
        var box = TextBox(body, frame: frame, fill: .none, stroke: nil, rotation: rotation, name: name)
        box.chartLabelRole.value = role
        return .textBox(box)
    }

    static func makeRotatedAxisTitle(
        _ text: String,
        frame: OfficeFrame,
        fontSize: Double,
        direction: TextDirection,
        name: String
    ) -> PageElement {
        let style = TextStyle(fontSize: fontSize, isBold: true, color: .scheme(.text1))
        let paragraph = TextParagraph(text, style: style, alignment: .center, bullet: .none)
        let body = TextBody(
            paragraphs: [paragraph], insets: .zero, verticalAnchor: .middle,
            wrapsText: false, direction: direction
        )
        return .textBox(TextBox(body, frame: frame, fill: .none, stroke: nil, name: name))
    }

    static func estimateTextWidth(_ text: String, fontSize: Double) -> Double {
        text.reduce(0.0) { $0 + HeuristicTextMeasurer.characterWidthFactor($1) } * fontSize
    }

    @inline(__always)
    static func sanitizeValue(_ value: Double) -> Double {
        value.isFinite ? value : 0.0
    }

    @inline(__always)
    static func clampDouble(_ value: Double, min lower: Double, max upper: Double) -> Double {
        guard value.isFinite else { return lower }
        if lower > upper { return lower }
        return Swift.min(Swift.max(value, lower), upper)
    }
}
