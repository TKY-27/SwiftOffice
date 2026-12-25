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

// MARK: - Chart Axes Layout, Scale Math, Formatting and Color Utilities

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
        categoryCount: Int,
        in bounds: OfficeFrame,
        axisFontSize: Double,
        dataLabelFontSize: Double,
        isStacked: Bool,
        theme: Theme
    ) -> (OfficeFrame, [PageElement]) {
        let maxCatWidthPt = (0..<categoryCount).map {
            estimateTextWidth(categoryName(at: $0, in: chart), fontSize: axisFontSize)
        }.max() ?? 30.0
        let baseLeftMarginPt = clampDouble(maxCatWidthPt + 12.0, min: 32.0, max: bounds.width.points * 0.28)
        let negLabelSpacePt = (chart.showsDataLabels && !isStacked && scale.min < 0)
            ? min(bounds.width.points * 0.14, dataLabelFontSize * 3.2) : 0.0
        let leftMarginPt = min(bounds.width.points * 0.42, baseLeftMarginPt + negLabelSpacePt)
        let bottomMarginPt = min(bounds.height.points * 0.24, axisFontSize * 2.1)
        let rightMarginPt = (chart.showsDataLabels && !isStacked && scale.max > 0)
            ? min(bounds.width.points * 0.16, dataLabelFontSize * 3.6) : 10.0
        let places = axisPlaces(of: chart, scale: scale, categoryCount: categoryCount, midCategoryAlignment: false)
        // Room for the labels of the categories on their side, and for those of the bars where bars end.
        let noLabelsPt = 10.0 + negLabelSpacePt
        let sides = switch places.categoryLabels {
        case .low: (low: leftMarginPt, high: rightMarginPt)
        case .high: (low: noLabelsPt, high: baseLeftMarginPt + rightMarginPt - 10)
        case .inside, .hidden: (low: noLabelsPt, high: rightMarginPt)
        }
        let isValueLow = places.valueLabels == .low, isValueHigh = places.valueLabels == .high
        let ends = (low: isValueLow ? bottomMarginPt : 6.0, high: isValueHigh ? bottomMarginPt : 6.0)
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

        for (tIdx, tick) in scale.ticks.enumerated() {
            let tx = mapPlotValue(tick, scale: scale, plotRect: plotRect, isHorizontal: true)
            let isBase = abs(tick - baseVal) < scale.step * 1e-6
            elements.append(.connector(Connector(
                from: OfficePoint(x: tx, y: plotRect.y), to: OfficePoint(x: tx, y: plotRect.maxY),
                geometry: "line",
                stroke: isBase ? axisLineStroke(theme: theme) : gridLineStroke(theme: theme),
                name: "ValGrid_\(tIdx)"
            )))
            guard places.valueLabels != .hidden else { continue }
            let text = formatNumber(tick, format: chart.numberFormat)
            let lblW = max(24.0, estimateTextWidth(text, fontSize: axisFontSize) + 8.0)
            elements.append(makeLabel(
                text,
                frame: rowLabelFrame(
                    x: tx.points, width: lblW, height: tickLblH, place: places.valueLabels,
                    axisAt: valueAxisY(places, plotRect: plotRect, chart: chart),
                    isLowBelow: !chart.reversesCategories, plotRect: plotRect
                ),
                fontSize: axisFontSize, bold: false, color: .scheme(.text1),
                alignment: .center, wraps: false, name: "ValTick_\(tIdx)"
            ))
        }

        if places.innerValueAxis != nil {
            let y = Length.pt(valueAxisY(places, plotRect: plotRect, chart: chart))
            elements.append(axisLine(from: OfficePoint(x: plotRect.x, y: y), to: OfficePoint(x: plotRect.maxX, y: y), theme: theme))
        }

        if categoryCount > 0, places.categoryLabels != .hidden {
            let baseX = mapPlotValue(baseVal, scale: scale, plotRect: plotRect, isHorizontal: true).points
            let slotH = plotRect.height.points / Double(categoryCount)
            let strideCount = clampedInt(ceil((axisFontSize * 1.35) / max(1.0, slotH)), min: 1, max: max(1, categoryCount))
            for cIdx in 0..<categoryCount where cIdx % strideCount == 0 {
                let cy = plotRect.y.points + slotH * (Double(slot(of: cIdx, count: categoryCount, in: chart, isHorizontal: true)) + 0.5)
                let lblH = max(axisFontSize * 1.65, min(slotH, axisFontSize * 1.9))
                // Labels of negative bars stand between the plot and the categories.
                let gap = places.categoryLabels == .low ? negLabelSpacePt : places.categoryLabels == .high ? rightMarginPt - 10 : 0
                let (frame, alignment) = columnLabelFrame(
                    y: cy, width: max(8.0, baseLeftMarginPt - 6.0), height: lblH, gap: gap + 6, place: places.categoryLabels, axisAt: baseX,
                    isLowLeft: !scale.isReversed, plotRect: plotRect
                )
                elements.append(makeLabel(
                    categoryName(at: cIdx, in: chart), frame: frame,
                    fontSize: axisFontSize, bold: false, color: .scheme(.text1),
                    alignment: alignment, wraps: false, name: "CatLabel_\(cIdx)"
                ))
            }
        }
        return (plotRect, elements)
    }

    static func layoutVerticalAxes(
        chart: OfficeChart,
        scale: AxisScale,
        secondaryScale: AxisScale?,
        categoryCount: Int,
        midCategoryAlignment: Bool,
        in bounds: OfficeFrame,
        axisFontSize: Double,
        reserveTopForLabels: Bool,
        reserveBottomForLabels: Bool,
        theme: Theme
    ) -> (OfficeFrame, [PageElement]) {
        let formattedTicks = scale.ticks.map { formatNumber($0, format: chart.numberFormat) }
        let maxTickW = formattedTicks.map { estimateTextWidth($0, fontSize: axisFontSize) }.max() ?? 24.0
        let leftMarginPt = clampDouble(maxTickW + 10.0, min: 28.0, max: bounds.width.points * 0.24)

        let secFormatted = secondaryScale?.ticks.map { formatGeneralNumber($0) } ?? []
        let rightMarginPt: Double = if let secondaryScale, !secondaryScale.ticks.isEmpty {
            clampDouble(
                (secFormatted.map { estimateTextWidth($0, fontSize: axisFontSize) }.max() ?? 24.0) + 10.0,
                min: 28.0, max: bounds.width.points * 0.22
            )
        } else {
            midCategoryAlignment ? 12.0 : 8.0
        }

        let places = axisPlaces(of: chart, scale: scale, categoryCount: categoryCount, midCategoryAlignment: midCategoryAlignment)
        // The labels of the second axis stand opposite those of the first.
        let isValueLeft = (places.valueLabels == .high) == chart.reversesCategories
        let showsValues = places.valueLabels == .low || places.valueLabels == .high
        let valueSidePt = showsValues ? leftMarginPt : 8.0
        let (left, right) = isValueLeft ? (valueSidePt, rightMarginPt) : (rightMarginPt, valueSidePt)

        // Labels of the data at the low and the high end, and those of the categories beyond them.
        let categoryPt = axisFontSize * 2.1
        let lowPadPt = reserveBottomForLabels ? max(10.0, axisFontSize * 1.6) : 0.0
        let highPadPt = reserveTopForLabels ? max(10.0, axisFontSize * 1.7) : 0.0
        let lowPt = places.categoryLabels == .low ? min(bounds.height.points * 0.30, categoryPt + lowPadPt) : max(6.0, lowPadPt)
        let highPt = places.categoryLabels == .high ? min(bounds.height.points * 0.30, categoryPt + highPadPt) : max(6.0, highPadPt)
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

        for (tIdx, tick) in scale.ticks.enumerated() {
            let ty = mapPlotValue(tick, scale: scale, plotRect: plotRect, isHorizontal: false)
            let isBase = abs(tick - baseVal) < scale.step * 1e-6
            elements.append(.connector(Connector(
                from: OfficePoint(x: plotRect.x, y: ty), to: OfficePoint(x: plotRect.maxX, y: ty),
                geometry: "line",
                stroke: isBase ? axisLineStroke(theme: theme) : gridLineStroke(theme: theme),
                name: "HGrid_\(tIdx)"
            )))
            guard places.valueLabels != .hidden else { continue }
            let (frame, alignment) = columnLabelFrame(
                y: ty.points, width: max(8.0, leftMarginPt - 5.0), height: tickLblH, gap: 5, place: places.valueLabels,
                axisAt: valueAxisX(places, plotRect: plotRect, chart: chart), isLowLeft: !chart.reversesCategories, plotRect: plotRect
            )
            elements.append(makeLabel(
                formattedTicks[tIdx], frame: frame, fontSize: axisFontSize, bold: false, color: .scheme(.text1),
                alignment: alignment, wraps: false, name: "YTick_\(tIdx)"
            ))
        }
        if places.innerValueAxis != nil {
            let x = Length.pt(valueAxisX(places, plotRect: plotRect, chart: chart))
            elements.append(axisLine(from: OfficePoint(x: x, y: plotRect.y), to: OfficePoint(x: x, y: plotRect.maxY), theme: theme))
        }

        if let secondaryScale, ![.none, .deleted].contains(chart.axes.secondaryValueLabels) {
            for (tIdx, tick) in secondaryScale.ticks.enumerated() {
                let ty = mapPlotValue(tick, scale: secondaryScale, plotRect: plotRect, isHorizontal: false)
                let (frame, alignment) = columnLabelFrame(
                    y: ty.points, width: max(8.0, rightMarginPt - 5.0), height: tickLblH, gap: 5, place: .low, axisAt: 0,
                    isLowLeft: !isValueLeft, plotRect: plotRect
                )
                elements.append(makeLabel(
                    secFormatted[tIdx], frame: frame, fontSize: axisFontSize, bold: false, color: .scheme(.text1),
                    alignment: alignment, wraps: false, name: "SecYTick_\(tIdx)"
                ))
            }
        }

        if places.categoryLabels != .hidden {
            let baseY = mapPlotValue(baseVal, scale: scale, plotRect: plotRect, isHorizontal: false).points
            let frame = rowLabelFrame(
                x: 0, width: 0, height: tickLblH, gap: places.categoryLabels == .low ? lowPadPt : highPadPt, place: places.categoryLabels,
                axisAt: baseY, isLowBelow: !scale.isReversed, plotRect: plotRect
            )
            appendCategoryLabels(
                chart: chart, categoryCount: categoryCount, midCategoryAlignment: midCategoryAlignment,
                plotRect: plotRect, top: frame.y.points, axisFontSize: axisFontSize, tickLblH: tickLblH, into: &elements
            )
        }
        return (plotRect, elements)
    }

    private static func appendCategoryLabels(
        chart: OfficeChart,
        categoryCount: Int,
        midCategoryAlignment: Bool,
        plotRect: OfficeFrame,
        top: Double,
        axisFontSize: Double,
        tickLblH: Double,
        into elements: inout [PageElement]
    ) {
        guard categoryCount > 0 else { return }
        let slotW = midCategoryAlignment
            ? (categoryCount > 1 ? plotRect.width.points / Double(categoryCount - 1) : plotRect.width.points)
            : (plotRect.width.points / Double(categoryCount))
        let avgCatW = (0..<categoryCount).reduce(0.0) { acc, idx in
            acc + estimateTextWidth(categoryName(at: idx, in: chart), fontSize: axisFontSize)
        } / Double(categoryCount)
        let catStride = clampedInt(ceil((avgCatW + 6.0) / max(1.0, slotW)), min: 1, max: max(1, categoryCount))

        for cIdx in 0..<categoryCount where cIdx % catStride == 0 {
            let place = Double(slot(of: cIdx, count: categoryCount, in: chart, isHorizontal: false))
            let cxPt = if midCategoryAlignment {
                categoryCount <= 1
                    ? plotRect.midX.points
                    : plotRect.x.points + plotRect.width.points * (place / Double(categoryCount - 1))
            } else {
                plotRect.x.points + slotW * (place + 0.5)
            }
            let text = categoryName(at: cIdx, in: chart)
            let lblW = max(slotW * Double(catStride) * 0.95, estimateTextWidth(text, fontSize: axisFontSize) + 8.0)
            elements.append(makeLabel(
                text,
                frame: OfficeFrame.pt(
                    x: cxPt - lblW / 2.0, y: top, width: lblW, height: tickLblH
                ),
                fontSize: axisFontSize, bold: false, color: .scheme(.text1),
                alignment: .center, wraps: false, name: "CatLabel_\(cIdx)"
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

    static func axisPlaces(of chart: OfficeChart, scale: AxisScale, categoryCount: Int, midCategoryAlignment: Bool) -> AxisPlaces {
        let valueAxis: Double = if let category = chart.axes.valueAxisCrossesAt {
            clampDouble((category - 1) / Double(max(1, midCategoryAlignment ? categoryCount - 1 : categoryCount)), min: 0, max: 1)
        } else {
            chart.axes.valueAxisCrosses == .max ? 1 : 0
        }
        return axisPlaces(of: chart, scale: scale, valueAxis: valueAxis)
    }

    static func axisPlaces(of chart: OfficeChart, scale: AxisScale, valueAxis: Double) -> AxisPlaces {
        let base = resolveAxisBaseline(scale: scale, crosses: chart.primaryAxisCrosses, crossesAt: chart.primaryAxisCrossesAt)
        return AxisPlaces(
            categoryLabels: AxisLabelPlace(chart.axes.categoryLabels, axisAt: (base - scale.min) / scale.span),
            valueLabels: AxisLabelPlace(chart.axes.valueLabels, axisAt: valueAxis), valueAxis: valueAxis
        )
    }

    /// The place of a category from the left, or from the top of a bar chart, which starts at the bottom.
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

    static func axisLine(from start: OfficePoint, to end: OfficePoint, theme: Theme) -> PageElement {
        .connector(Connector(from: start, to: end, geometry: "line", stroke: axisLineStroke(theme: theme), name: "ValueAxis"))
    }
}

// MARK: - Scale Math, Number Formatting and Color Helpers

extension VisualElements {
    static func computeVerticalExtents(
        series: [ChartSeries],
        categoryCount: Int,
        isStacked: Bool
    ) -> (minVal: Double, maxVal: Double) {
        var (minVal, maxVal) = (0.0, 0.0)
        if isStacked {
            for cIdx in 0..<categoryCount {
                var (posSum, negSum) = (0.0, 0.0)
                for ser in series where cIdx < ser.values.count {
                    let v = sanitizeValue(ser.values[cIdx])
                    if v >= 0 {
                        let next = posSum + v
                        if next.isFinite { posSum = next }
                    } else {
                        let next = negSum + v
                        if next.isFinite { negSum = next }
                    }
                }
                maxVal = max(maxVal, posSum)
                minVal = min(minVal, negSum)
            }
        } else {
            for ser in series {
                for raw in ser.values {
                    let v = sanitizeValue(raw)
                    minVal = min(minVal, v)
                    maxVal = max(maxVal, v)
                }
            }
        }
        return (minVal, maxVal)
    }

    static func computeAxisScale(minData: Double, maxData: Double, targetTicks: Int = 5) -> AxisScale {
        var lo = minData.isFinite ? min(0.0, minData) : 0.0
        var hi = maxData.isFinite ? max(0.0, maxData) : 0.0
        if abs(hi - lo) < 1e-12 { lo = 0.0; hi = 1.0 }

        let rawRange = hi - lo
        guard rawRange.isFinite, rawRange > 0 else {
            return AxisScale(min: 0, max: 1, step: 0.25, ticks: [0, 0.25, 0.5, 0.75, 1.0])
        }
        let step = niceStep(rawRange / Double(max(2, targetTicks)))
        guard step.isFinite, step > 0 else {
            return AxisScale(min: 0, max: 1, step: 0.25, ticks: [0, 0.25, 0.5, 0.75, 1.0])
        }

        let niceMin = floor(lo / step) * step
        let niceMax = ceil(hi / step) * step
        guard niceMin.isFinite, niceMax.isFinite, (niceMax - niceMin).isFinite else {
            return AxisScale(min: 0, max: 1, step: 0.25, ticks: [0, 0.25, 0.5, 0.75, 1.0])
        }
        let count = clampedInt(((niceMax - niceMin) / step).rounded(), min: 1, max: 12)

        var ticks: [Double] = []
        ticks.reserveCapacity(count + 1)
        for idx in 0...count {
            let val = niceMin + Double(idx) * step
            ticks.append(abs(val) < step * 1e-9 ? 0.0 : val)
        }
        let finalMin = ticks.first ?? niceMin
        let finalMax = ticks.last ?? niceMax
        return AxisScale(
            min: finalMin,
            max: finalMax > finalMin ? finalMax : finalMin + 1.0,
            step: step,
            ticks: ticks
        )
    }

    private static func niceStep(_ raw: Double) -> Double {
        guard raw.isFinite, raw > 0 else { return 1.0 }
        let exp = floor(log10(raw))
        let pow10 = pow(10.0, exp)
        guard pow10.isFinite, pow10 > 0 else { return 1.0 }
        let frac = raw / pow10
        let niceFrac: Double
        if frac <= 1.0 {
            niceFrac = 1.0
        } else if frac <= 2.0 {
            niceFrac = 2.0
        } else if frac <= 2.5 {
            niceFrac = 2.5
        } else if frac <= 5.0 {
            niceFrac = 5.0
        } else {
            niceFrac = 10.0
        }
        return niceFrac * pow10
    }

    static func formatNumber(_ raw: Double, format: String) -> String {
        let value = sanitizeValue(raw)
        let normalized = abs(value) < 1e-12 ? 0.0 : value
        let trimmed = format.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.caseInsensitiveCompare("General") == .orderedSame {
            return formatGeneralNumber(normalized)
        }

        let primarySection = trimmed.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? trimmed
        let isPercent = primarySection.contains("%")
        let scaled = isPercent ? (normalized * 100.0) : normalized
        guard scaled.isFinite else { return "0" }

        let currencySymbols: [Character] = ["$", "¥", "€", "£", "₩"]
        let prefix = primarySection.first(where: { currencySymbols.contains($0) }).map(String.init) ?? ""
        let usesGrouping = primarySection.contains(",")
        let decimalPlaces: Int = if let dotIdx = primarySection.firstIndex(of: ".") {
            min(primarySection[primarySection.index(after: dotIdx)...].prefix(while: { $0 == "0" || $0 == "#" }).count, 8)
        } else {
            0
        }

        let sign = scaled < -1e-12 ? "-" : ""
        let core = formatDecimalPureSwift(
            abs(scaled), minFractionDigits: decimalPlaces, maxFractionDigits: decimalPlaces, grouping: usesGrouping
        )
        return "\(sign)\(prefix)\(core)\(isPercent ? "%" : "")"
    }

    static func formatGeneralNumber(_ value: Double) -> String {
        let clean = abs(value) < 1e-12 ? 0.0 : value
        if clean == clean.rounded(.towardZero), abs(clean) < 1e15 {
            return String(Int64(clean))
        }
        let sign = clean < 0 ? "-" : ""
        let absVal = abs(clean)
        let core = formatDecimalPureSwift(absVal, minFractionDigits: 0, maxFractionDigits: absVal >= 100 ? 1 : 2, grouping: false)
        return core == "0" ? "0" : "\(sign)\(core)"
    }

    private static func formatDecimalPureSwift(
        _ absValue: Double,
        minFractionDigits: Int,
        maxFractionDigits: Int,
        grouping: Bool
    ) -> String {
        guard absValue.isFinite else { return "0" }
        var factor = 1.0
        for _ in 0..<maxFractionDigits { factor *= 10.0 }
        let scaled = (absValue * factor).rounded()
        guard scaled < 1e18 else { return String(absValue) }

        let scaleUInt = UInt64(factor)
        let totalScaled = UInt64(max(0, scaled))
        var intString = String(totalScaled / scaleUInt)
        if grouping && intString.count > 3 {
            let chars = Array(intString)
            var grouped = ""
            grouped.reserveCapacity(chars.count + chars.count / 3)
            for (idx, ch) in chars.enumerated() {
                if idx > 0 && (chars.count - idx) % 3 == 0 { grouped.append(",") }
                grouped.append(ch)
            }
            intString = grouped
        }
        guard maxFractionDigits > 0 else { return intString }

        var fracChars = Array(String(totalScaled % scaleUInt))
        if fracChars.count < maxFractionDigits {
            fracChars = Array(repeating: Character("0"), count: maxFractionDigits - fracChars.count) + fracChars
        }
        while fracChars.count > minFractionDigits && fracChars.last == "0" { fracChars.removeLast() }
        return fracChars.isEmpty ? intString : "\(intString).\(String(fracChars))"
    }

    static func normalizedPercentChart(_ chart: OfficeChart) -> OfficeChart {
        let maxLen = chart.series.map(\.values.count).max() ?? 0
        guard maxLen > 0 else { return chart }
        var normalizedSeries = chart.series
        for cIdx in 0..<maxLen {
            let sum = chart.series.reduce(0.0) { acc, ser in
                acc + (cIdx < ser.values.count ? abs(sanitizeValue(ser.values[cIdx])) : 0.0)
            }
            for sIdx in normalizedSeries.indices where cIdx < normalizedSeries[sIdx].values.count {
                let raw = sanitizeValue(normalizedSeries[sIdx].values[cIdx])
                normalizedSeries[sIdx].values[cIdx] = sum > 1e-12 ? (raw / sum) : 0.0
            }
        }
        var copy = chart
        copy.series = normalizedSeries
        if copy.numberFormat == "General" { copy.numberFormat = "0%" }
        return copy
    }

    static func seriesColor(index: Int, explicit: OfficeColor?) -> OfficeColor {
        if let explicit { return explicit }
        let base = OfficeColor.scheme(chartAccentCycle[index % chartAccentCycle.count])
        switch index / chartAccentCycle.count {
        case 0: return base
        case 1: return base.shaded(75)
        default: return base.tinted(65)
        }
    }

    /// How a bar or slice is painted. `color` is the one that text on it has to stand out from.
    struct PointPaint {
        let fill: OfficeFillStyle
        let line: OfficeStrokeStyle?
        let color: OfficeColor
        let explosion: Double
    }

    /// `automatic` is the place in the row of accent colours, for points without a colour of their own.
    static func paint(
        at index: Int, of series: ChartSeries, automatic: Int, line: OfficeStrokeStyle? = nil
    ) -> PointPaint {
        let look = series.looks.look(at: index, color: series.color)
        let color = series.looks.fillColor(series.color)
            ?? series.looks.styleColor.map { $0.styleShade(automatic, of: series.values.count) }
            ?? seriesColor(index: automatic, explicit: nil)
        let fill = look.fill ?? .solid(color)
        let ground: OfficeColor = switch fill {
        case .solid(let own): own
        case .none: .scheme(.background1)
        case .linearGradient(let stops, _), .radialGradient(let stops, _, _): stops.first?.color ?? color
        case .pattern(_, let front, _): front
        case .picture: color
        }
        return PointPaint(fill: fill, line: look.line ?? line, color: ground, explosion: look.explosion ?? 0)
    }

    /// Whether the bars of an only series differ in colour, so that the legend names them instead of the series.
    static func variesBars(of chart: OfficeChart) -> Bool {
        guard chart.series.count == 1, let series = chart.series.first, series.looks.isVaried else { return false }
        switch series.seriesKind ?? chart.kind {
        case .columnClustered, .columnStacked, .columnPercentStacked, .barClustered, .barStacked, .barPercentStacked: return true
        default: return false
        }
    }

    static func gridLineStroke(theme: Theme) -> OfficeStrokeStyle {
        OfficeStrokeStyle(width: .pt(0.6), color: subtleGridColor(theme: theme))
    }

    static func axisLineStroke(theme: Theme) -> OfficeStrokeStyle {
        OfficeStrokeStyle(width: .pt(1.0), color: .scheme(.text1).withOpacity(40))
    }

    static func categoryName(at index: Int, in chart: OfficeChart) -> String {
        if index < chart.categories.count, !chart.categories[index].isEmpty {
            return chart.categories[index]
        }
        return "\(index + 1)"
    }

    static func makeLabel(
        _ text: String,
        frame: OfficeFrame,
        fontSize: Double,
        bold: Bool,
        color: OfficeColor,
        alignment: OfficeTextAlignment,
        wraps: Bool,
        name: String
    ) -> PageElement {
        let style = TextStyle(fontSize: fontSize, isBold: bold ? true : nil, color: color)
        let paragraph = TextParagraph(text, style: style, alignment: alignment, bullet: .none)
        let body = TextBody(paragraphs: [paragraph], insets: .zero, verticalAnchor: .middle, wrapsText: wraps)
        return .textBox(TextBox(body, frame: frame, fill: .none, stroke: nil, name: name))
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
