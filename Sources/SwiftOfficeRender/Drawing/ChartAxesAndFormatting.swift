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

// MARK: - Chart Axes Layout, Scale Math, Formatting & Color Utilities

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
        chart: SlideChart,
        scale: AxisScale,
        categoryCount: Int,
        in bounds: SlideFrame,
        axisFontSize: Double,
        dataLabelFontSize: Double,
        isStacked: Bool,
        theme: Theme
    ) -> (SlideFrame, [SlideElement]) {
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

        let plotRect = SlideFrame.pt(
            x: bounds.x.points + leftMarginPt,
            y: bounds.y.points + 6.0,
            width: max(0.0, bounds.width.points - leftMarginPt - rightMarginPt),
            height: max(0.0, bounds.height.points - 6.0 - bottomMarginPt)
        )
        guard plotRect.width > .pt(2), plotRect.height > .pt(2) else { return (plotRect, []) }

        var elements: [SlideElement] = []
        let tickLblH = axisFontSize * 1.65
        let baseVal = resolveAxisBaseline(
            scale: scale, crosses: chart.primaryAxisCrosses, crossesAt: chart.primaryAxisCrossesAt
        )

        for (tIdx, tick) in scale.ticks.enumerated() {
            let tx = mapPlotValue(tick, scale: scale, plotRect: plotRect, isHorizontal: true)
            let isBase = abs(tick - baseVal) < scale.step * 1e-6
            elements.append(.connector(Connector(
                from: SlidePoint(x: tx, y: plotRect.y), to: SlidePoint(x: tx, y: plotRect.maxY),
                presetGeometry: "line",
                stroke: isBase ? axisLineStroke(theme: theme) : gridLineStroke(theme: theme),
                name: "ValGrid_\(tIdx)"
            )))
            let text = formatNumber(tick, format: chart.numberFormat)
            let lblW = max(24.0, estimateTextWidth(text, fontSize: axisFontSize) + 8.0)
            elements.append(makeLabel(
                text,
                frame: SlideFrame.pt(x: tx.points - lblW / 2.0, y: plotRect.maxY.points + 2.0, width: lblW, height: tickLblH),
                fontSize: axisFontSize, bold: false, color: .scheme(.tx2),
                alignment: .center, wraps: false, name: "ValTick_\(tIdx)"
            ))
        }

        if categoryCount > 0 {
            let slotH = plotRect.height.points / Double(categoryCount)
            let strideCount = clampedInt(ceil((axisFontSize * 1.35) / max(1.0, slotH)), min: 1, max: max(1, categoryCount))
            for cIdx in 0..<categoryCount where cIdx % strideCount == 0 {
                let cy = plotRect.y.points + slotH * (Double(cIdx) + 0.5)
                let lblH = max(axisFontSize * 1.65, min(slotH, axisFontSize * 1.9))
                elements.append(makeLabel(
                    categoryName(at: cIdx, in: chart),
                    frame: SlideFrame.pt(
                        x: bounds.x.points, y: cy - lblH / 2.0,
                        width: max(8.0, baseLeftMarginPt - 6.0), height: lblH
                    ),
                    fontSize: axisFontSize, bold: false, color: .scheme(.tx2),
                    alignment: .trailing, wraps: false, name: "CatLabel_\(cIdx)"
                ))
            }
        }
        return (plotRect, elements)
    }

    static func layoutVerticalAxes(
        chart: SlideChart,
        scale: AxisScale,
        secondaryScale: AxisScale?,
        categoryCount: Int,
        midCategoryAlignment: Bool,
        in bounds: SlideFrame,
        axisFontSize: Double,
        reserveTopForLabels: Bool,
        reserveBottomForLabels: Bool,
        theme: Theme
    ) -> (SlideFrame, [SlideElement]) {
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

        let negLabelPadPt = reserveBottomForLabels ? max(10.0, axisFontSize * 1.6) : 0.0
        let bottomMarginPt = min(bounds.height.points * 0.30, axisFontSize * 2.1 + negLabelPadPt)
        let topMarginPt = reserveTopForLabels ? max(10.0, axisFontSize * 1.7) : 6.0

        let plotRect = SlideFrame.pt(
            x: bounds.x.points + leftMarginPt,
            y: bounds.y.points + topMarginPt,
            width: max(0.0, bounds.width.points - leftMarginPt - rightMarginPt),
            height: max(0.0, bounds.height.points - topMarginPt - bottomMarginPt)
        )
        guard plotRect.width > .pt(2), plotRect.height > .pt(2) else { return (plotRect, []) }

        var elements: [SlideElement] = []
        let tickLblH = axisFontSize * 1.65
        let baseVal = resolveAxisBaseline(
            scale: scale, crosses: chart.primaryAxisCrosses, crossesAt: chart.primaryAxisCrossesAt
        )

        for (tIdx, tick) in scale.ticks.enumerated() {
            let ty = mapPlotValue(tick, scale: scale, plotRect: plotRect, isHorizontal: false)
            let isBase = abs(tick - baseVal) < scale.step * 1e-6
            elements.append(.connector(Connector(
                from: SlidePoint(x: plotRect.x, y: ty), to: SlidePoint(x: plotRect.maxX, y: ty),
                presetGeometry: "line",
                stroke: isBase ? axisLineStroke(theme: theme) : gridLineStroke(theme: theme),
                name: "HGrid_\(tIdx)"
            )))
            elements.append(makeLabel(
                formattedTicks[tIdx],
                frame: SlideFrame.pt(
                    x: bounds.x.points, y: ty.points - tickLblH / 2.0,
                    width: max(8.0, leftMarginPt - 5.0), height: tickLblH
                ),
                fontSize: axisFontSize, bold: false, color: .scheme(.tx2),
                alignment: .trailing, wraps: false, name: "YTick_\(tIdx)"
            ))
        }

        if let secondaryScale {
            for (tIdx, tick) in secondaryScale.ticks.enumerated() {
                let ty = mapPlotValue(tick, scale: secondaryScale, plotRect: plotRect, isHorizontal: false)
                elements.append(makeLabel(
                    secFormatted[tIdx],
                    frame: SlideFrame.pt(
                        x: plotRect.maxX.points + 5.0, y: ty.points - tickLblH / 2.0,
                        width: max(8.0, rightMarginPt - 5.0), height: tickLblH
                    ),
                    fontSize: axisFontSize, bold: false, color: .scheme(.tx2),
                    alignment: .leading, wraps: false, name: "SecYTick_\(tIdx)"
                ))
            }
        }

        appendBottomCategoryLabels(
            chart: chart, categoryCount: categoryCount, midCategoryAlignment: midCategoryAlignment,
            plotRect: plotRect, negLabelPadPt: negLabelPadPt, axisFontSize: axisFontSize, tickLblH: tickLblH, into: &elements
        )
        return (plotRect, elements)
    }

    private static func appendBottomCategoryLabels(
        chart: SlideChart,
        categoryCount: Int,
        midCategoryAlignment: Bool,
        plotRect: SlideFrame,
        negLabelPadPt: Double,
        axisFontSize: Double,
        tickLblH: Double,
        into elements: inout [SlideElement]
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
            let cxPt = if midCategoryAlignment {
                categoryCount <= 1
                    ? plotRect.midX.points
                    : plotRect.x.points + plotRect.width.points * (Double(cIdx) / Double(categoryCount - 1))
            } else {
                plotRect.x.points + slotW * (Double(cIdx) + 0.5)
            }
            let text = categoryName(at: cIdx, in: chart)
            let lblW = max(slotW * Double(catStride) * 0.95, estimateTextWidth(text, fontSize: axisFontSize) + 8.0)
            elements.append(makeLabel(
                text,
                frame: SlideFrame.pt(
                    x: cxPt - lblW / 2.0, y: plotRect.maxY.points + negLabelPadPt + 2.0,
                    width: lblW, height: tickLblH
                ),
                fontSize: axisFontSize, bold: false, color: .scheme(.tx2),
                alignment: .center, wraps: false, name: "CatLabel_\(cIdx)"
            ))
        }
    }
}

// MARK: - Scale Math, Number Formatting & Color Helpers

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

    static func normalizedPercentChart(_ chart: SlideChart) -> SlideChart {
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

    static func seriesColor(index: Int, explicit: SlideColor?) -> SlideColor {
        if let explicit { return explicit }
        let base = SlideColor.scheme(chartAccentCycle[index % chartAccentCycle.count])
        switch index / chartAccentCycle.count {
        case 0: return base
        case 1: return base.shaded(75)
        default: return base.tinted(65)
        }
    }

    static func pieSliceColor(index: Int, series: ChartSeries, totalSlices: Int) -> SlideColor {
        if let explicit = series.color {
            if totalSlices <= 1 || index == 0 { return explicit }
            return switch index % 5 {
            case 1: explicit.tinted(70)
            case 2: explicit.shaded(78)
            case 3: explicit.tinted(45)
            case 4: explicit.shaded(58)
            default: explicit.tinted(85)
            }
        }
        return seriesColor(index: index, explicit: nil)
    }

    static func gridLineStroke(theme: Theme) -> StrokeStyle {
        StrokeStyle(width: .pt(0.6), color: subtleGridColor(theme: theme))
    }

    static func axisLineStroke(theme: Theme) -> StrokeStyle {
        StrokeStyle(width: .pt(1.0), color: .scheme(.tx1).withOpacity(40))
    }

    static func categoryName(at index: Int, in chart: SlideChart) -> String {
        if index < chart.categories.count, !chart.categories[index].isEmpty {
            return chart.categories[index]
        }
        return "\(index + 1)"
    }

    static func makeLabel(
        _ text: String,
        frame: SlideFrame,
        fontSize: Double,
        bold: Bool,
        color: SlideColor,
        alignment: TextAlignment,
        wraps: Bool,
        name: String
    ) -> SlideElement {
        let style = TextStyle(fontSize: fontSize, isBold: bold ? true : nil, color: color)
        let paragraph = TextParagraph(text, style: style, alignment: alignment, bullet: .none)
        let body = TextBody(paragraphs: [paragraph], insets: .zero, verticalAnchor: .middle, wrapsText: wraps)
        return .textBox(TextBox(body, frame: frame, fill: .none, stroke: nil, name: name))
    }

    static func makeRotatedAxisTitle(
        _ text: String,
        frame: SlideFrame,
        fontSize: Double,
        direction: TextDirection,
        name: String
    ) -> SlideElement {
        let style = TextStyle(fontSize: fontSize, isBold: true, color: .scheme(.tx2))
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
