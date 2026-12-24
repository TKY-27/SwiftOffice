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

extension VisualElements {
    static let chartAccentCycle: [SchemeColor] = [
        .accent1, .accent2, .accent3, .accent4, .accent5, .accent6
    ]

    struct AxisScale {
        let min: Double
        let max: Double
        let step: Double
        let ticks: [Double]
        /// Whether values run from top to bottom, or from right to left.
        var isReversed = false

        var span: Double {
            let d = max - min
            return (d.isFinite && d > 1e-12) ? d : 1.0
        }
    }

    struct LegendEntry {
        let label: String
        let fill: OfficeFillStyle
        var line: OfficeStrokeStyle?
        let isLine: Bool
    }

    static func expandChart(
        _ chartElement: ChartElement,
        theme: Theme,
        remaining budget: inout Int
    ) throws -> [PageElement] {
        let frame = chartElement.frame
        let chart = chartElement.chart
        guard frame.width > .zero, frame.height > .zero else { return [] }

        let minDimPt = min(frame.width.points, frame.height.points)
        guard minDimPt >= 4.0 else { return [] }

        let padPt = min(8.0, minDimPt * 0.04)
        var remaining = frame.inset(by: .all(.pt(padPt)))
        guard remaining.width > .zero, remaining.height > .zero else { return [] }

        var elements: [PageElement] = []
        let titleFontSize = clampDouble(frame.height.points * 0.055, min: 9.0, max: 16.0)
        let axisFontSize = clampDouble(minDimPt * 0.036, min: 7.5, max: 11.0)
        let legendFontSize = clampDouble(minDimPt * 0.034, min: 7.5, max: 10.5)
        let dataLabelFontSize = clampDouble(minDimPt * 0.033, min: 7.5, max: 10.5)

        if let title = chart.title, !title.isEmpty {
            let titleH = min(remaining.height * 0.25, Length.pt(titleFontSize * 1.7))
            let titleFrame = OfficeFrame(x: remaining.x, y: remaining.y, width: remaining.width, height: titleH)
            elements.append(makeLabel(
                title, frame: titleFrame, fontSize: titleFontSize, bold: true,
                color: .scheme(.text1), alignment: .center, wraps: false, name: "ChartTitle"
            ))
            let gap = min(Length.pt(4), max(.zero, remaining.height - titleH))
            remaining = OfficeFrame(
                x: remaining.x, y: remaining.y + titleH + gap,
                width: remaining.width, height: max(.zero, remaining.height - titleH - gap)
            )
        }

        let maxSeriesLen = chart.series.map(\.values.count).max() ?? 0
        let categoryCount = max(chart.categories.count, maxSeriesLen)
        let seriesCount = max(1, chart.series.count)
        guard max(1, categoryCount) <= budget / seriesCount else { throw OfficeError.sceneTooComplex }
        budget -= max(1, categoryCount) * seriesCount
        guard remaining.width > .pt(6), remaining.height > .pt(6) else { return elements }

        let legendEntries = buildLegendEntries(for: chart)
        if chart.legendPosition != .none, !legendEntries.isEmpty {
            let (legendElements, updatedRemaining) = layoutLegend(
                entries: legendEntries, position: chart.legendPosition,
                in: remaining, fontSize: legendFontSize
            )
            elements.append(contentsOf: legendElements)
            remaining = updatedRemaining
        }
        guard remaining.width > .pt(8), remaining.height > .pt(8) else { return elements }

        reserveCartesianAxisTitles(chart: chart, axisFontSize: axisFontSize, remaining: &remaining, into: &elements)
        guard remaining.width > .pt(8), remaining.height > .pt(8) else { return elements }

        let plot = dispatchChartPlot(
            chart: chart, categoryCount: categoryCount, in: remaining,
            axisFontSize: axisFontSize, dataLabelFontSize: dataLabelFontSize, theme: theme
        )
        // The labels of an axis within the plot stand on top of the data.
        elements += plot.filter { !isAxisLabel($0) } + plot.filter(isAxisLabel)
        if chart.showsDataLabels { separateDataLabels(in: &elements) }
        return elements
    }

    private static func isAxisLabel(_ element: PageElement) -> Bool {
        guard case .textBox(let box) = element, let name = box.name else { return false }
        return name.contains("Tick_") || name.hasPrefix("CatLabel_")
    }

    /// Makes data labels smaller where they cover each other, down to 70 percent. Of those that still do, the first stays.
    private static func separateDataLabels(in elements: inout [PageElement]) {
        let labels = elements.indices.filter { index in
            if case .textBox(let box) = elements[index] { box.name?.hasPrefix("DataLabel") == true } else { false }
        }
        func covered(at scale: Double) -> Set<Int> {
            var hidden: Set<Int> = []
            // Labels by the lines of text they touch, so that charts with thousands of them stay fast.
            var placed: [Int: [(left: Double, right: Double, top: Double, bottom: Double)]] = [:]
            for index in labels {
                guard case .textBox(let box) = elements[index], let run = box.text.paragraphs.first?.runs.first else { continue }
                let size = (run.style.fontSize ?? 10) * scale
                let (width, height) = (estimateTextWidth(run.plainText, fontSize: size), size * 0.9)
                let (x, y) = (box.frame.midX.points, box.frame.midY.points)
                let area = (left: x - width / 2, right: x + width / 2, top: y - height / 2, bottom: y + height / 2)
                let first = clampedInt((area.top / 12).rounded(.down), min: -100_000, max: 100_000)
                let rows = first...max(first, clampedInt((area.bottom / 12).rounded(.down), min: -100_000, max: 100_000))
                let isCovered = rows.contains { row in
                    placed[row]?.contains {
                        $0.left < area.right && area.left < $0.right && $0.top < area.bottom && area.top < $0.bottom
                    } == true
                }
                if isCovered { hidden.insert(index); continue }
                for row in rows { placed[row, default: []].append(area) }
            }
            return hidden
        }
        guard !covered(at: 1).isEmpty else { return }
        var (scale, hidden) = (0.85, covered(at: 0.85))
        if !hidden.isEmpty { (scale, hidden) = (0.7, covered(at: 0.7)) }
        for index in labels {
            guard case .textBox(var box) = elements[index] else { continue }
            for run in box.text.paragraphs[0].runs.indices {
                box.text.paragraphs[0].runs[run].style.fontSize = (box.text.paragraphs[0].runs[run].style.fontSize ?? 10) * scale
            }
            elements[index] = .textBox(box)
        }
        for index in hidden.sorted(by: >) { elements.remove(at: index) }
    }

    private static func reserveCartesianAxisTitles(
        chart: OfficeChart,
        axisFontSize: Double,
        remaining: inout OfficeFrame,
        into elements: inout [PageElement]
    ) {
        let isCartesian = chart.kind != .pie && chart.kind != .doughnut
            && chart.kind != .radar && chart.kind != .radarFilled
        guard isCartesian else { return }

        let isHorizBar = chart.kind == .barClustered || chart.kind == .barStacked || chart.kind == .barPercentStacked
        let leftTitle = isHorizBar ? chart.categoryAxisTitle : chart.valueAxisTitle
        let bottomTitle = isHorizBar ? chart.valueAxisTitle : chart.categoryAxisTitle
        let rightTitle = isHorizBar ? nil : chart.secondaryValueAxisTitle
        let titleBandPt = axisFontSize * 1.6

        if let lTitle = leftTitle, !lTitle.isEmpty, remaining.width > .pt(titleBandPt * 3) {
            let f = OfficeFrame.pt(x: remaining.x.points, y: remaining.y.points, width: titleBandPt, height: remaining.height.points)
            elements.append(makeRotatedAxisTitle(lTitle, frame: f, fontSize: axisFontSize, direction: .rotate270, name: "YAxisTitle"))
            remaining = OfficeFrame(
                x: remaining.x + .pt(titleBandPt + 2), y: remaining.y,
                width: max(.zero, remaining.width - .pt(titleBandPt + 2)), height: remaining.height
            )
        }
        if let rTitle = rightTitle, !rTitle.isEmpty, remaining.width > .pt(titleBandPt * 3) {
            let f = OfficeFrame.pt(
                x: remaining.maxX.points - titleBandPt, y: remaining.y.points,
                width: titleBandPt, height: remaining.height.points
            )
            elements.append(makeRotatedAxisTitle(rTitle, frame: f, fontSize: axisFontSize, direction: .rotate90, name: "SecYAxisTitle"))
            remaining = OfficeFrame(
                x: remaining.x, y: remaining.y,
                width: max(.zero, remaining.width - .pt(titleBandPt + 2)), height: remaining.height
            )
        }
        if let bTitle = bottomTitle, !bTitle.isEmpty, remaining.height > .pt(titleBandPt * 3) {
            let f = OfficeFrame.pt(
                x: remaining.x.points, y: remaining.maxY.points - titleBandPt,
                width: remaining.width.points, height: titleBandPt
            )
            elements.append(makeLabel(
                bTitle, frame: f, fontSize: axisFontSize, bold: true,
                color: .scheme(.text1), alignment: .center, wraps: false, name: "XAxisTitle"
            ))
            remaining = OfficeFrame(
                x: remaining.x, y: remaining.y,
                width: remaining.width, height: max(.zero, remaining.height - .pt(titleBandPt + 2))
            )
        }
    }

    private static func dispatchChartPlot(
        chart: OfficeChart,
        categoryCount: Int,
        in remaining: OfficeFrame,
        axisFontSize: Double,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> [PageElement] {
        switch chart.kind {
        case .pie, .doughnut:
            return expandRadialChart(
                chart: chart, isDoughnut: chart.kind == .doughnut,
                in: remaining, dataLabelFontSize: dataLabelFontSize, theme: theme
            )
        case .columnClustered, .columnStacked, .columnPercentStacked:
            return expandBarOrColumnChart(
                chart: chart, isHorizontal: false, isStacked: chart.kind != .columnClustered,
                isPercent: chart.kind == .columnPercentStacked, categoryCount: categoryCount,
                in: remaining, axisFontSize: axisFontSize, dataLabelFontSize: dataLabelFontSize, theme: theme
            )
        case .barClustered, .barStacked, .barPercentStacked:
            return expandBarOrColumnChart(
                chart: chart, isHorizontal: true, isStacked: chart.kind != .barClustered,
                isPercent: chart.kind == .barPercentStacked, categoryCount: categoryCount,
                in: remaining, axisFontSize: axisFontSize, dataLabelFontSize: dataLabelFontSize, theme: theme
            )
        case .line, .lineStacked, .linePercentStacked:
            return expandLineOrAreaChart(
                chart: chart, isArea: false, isStacked: chart.kind != .line,
                isPercent: chart.kind == .linePercentStacked, categoryCount: categoryCount,
                in: remaining, axisFontSize: axisFontSize, dataLabelFontSize: dataLabelFontSize, theme: theme
            )
        case .area, .areaStacked, .areaPercentStacked:
            return expandLineOrAreaChart(
                chart: chart, isArea: true, isStacked: chart.kind != .area,
                isPercent: chart.kind == .areaPercentStacked, categoryCount: categoryCount,
                in: remaining, axisFontSize: axisFontSize, dataLabelFontSize: dataLabelFontSize, theme: theme
            )
        case .scatter, .scatterLines, .bubble:
            return expandScatterOrBubbleChart(
                chart: chart, connectLines: chart.kind == .scatterLines, isBubble: chart.kind == .bubble,
                in: remaining, axisFontSize: axisFontSize, dataLabelFontSize: dataLabelFontSize, theme: theme
            )
        case .radar, .radarFilled:
            return expandRadarChart(
                chart: chart, isFilled: chart.kind == .radarFilled, categoryCount: categoryCount,
                in: remaining, axisFontSize: axisFontSize, dataLabelFontSize: dataLabelFontSize, theme: theme
            )
        }
    }
}

// MARK: - Legend and Bar/Column (+ Combo and Secondary Axis) Layout

extension VisualElements {
    static func buildLegendEntries(for chart: OfficeChart) -> [LegendEntry] {
        let namesPoints = chart.kind == .pie || chart.kind == .doughnut || variesBars(of: chart)
        if namesPoints {
            guard let firstSeries = chart.series.first else { return [] }
            let sliceCount = max(chart.categories.count, firstSeries.values.count)
            return (0..<sliceCount).map { idx in
                let paint = paint(at: idx, of: firstSeries, automatic: idx)
                return LegendEntry(label: categoryName(at: idx, in: chart), fill: paint.fill, line: paint.line, isLine: false)
            }
        }
        let entries = chart.series.enumerated().map { idx, ser in
            let label = ser.name.isEmpty ? "Series \(idx + 1)" : ser.name
            let effKind = ser.seriesKind ?? chart.kind
            let isLineKind = effKind == .line || effKind == .lineStacked
                || effKind == .linePercentStacked || effKind == .scatterLines
            // No point has the index -1, so this is the look of the series itself.
            let look = isLineKind ? nil : ser.looks.look(at: -1, color: ser.color)
            let color = seriesColor(index: idx, explicit: isLineKind ? ser.color : ser.looks.fillColor(ser.color))
            return LegendEntry(label: label, fill: look?.fill ?? .solid(color), line: look?.line ?? nil, isLine: isLineKind)
        }
        // A legend at the side lists bars and stacks from top to bottom, as they stand in the chart.
        let isReversed = switch chart.kind {
        case .barClustered: !chart.reversesCategories
        case .columnStacked, .columnPercentStacked, .lineStacked, .linePercentStacked, .areaStacked, .areaPercentStacked: true
        default: false
        }
        guard isReversed, chart.legendPosition == .left || chart.legendPosition == .right else { return entries }
        // Lines above columns stay behind them.
        let main = chart.series.indices.filter { (chart.series[$0].seriesKind ?? chart.kind) == chart.kind }
        var result = entries
        for (place, index) in zip(main, main.reversed()) { result[place] = entries[index] }
        return result
    }

    static func layoutLegend(
        entries: [LegendEntry],
        position: ChartLegendPosition,
        in bounds: OfficeFrame,
        fontSize: Double
    ) -> ([PageElement], OfficeFrame) {
        switch position {
        case .none:
            return ([], bounds)
        case .bottom, .top:
            return layoutHorizontalLegend(entries: entries, isBottom: position == .bottom, in: bounds, fontSize: fontSize)
        case .left, .right:
            return layoutVerticalLegend(entries: entries, isRight: position == .right, in: bounds, fontSize: fontSize)
        }
    }

    private static func layoutHorizontalLegend(
        entries: [LegendEntry],
        isBottom: Bool,
        in bounds: OfficeFrame,
        fontSize: Double
    ) -> ([PageElement], OfficeFrame) {
        let (swatchPt, swatchGapPt, itemGapPt, rowHeightPt, marginPt) = (fontSize * 0.85, 4.0, 12.0, fontSize * 1.75, 6.0)
        let itemWidths = entries.map { swatchPt + swatchGapPt + estimateTextWidth($0.label, fontSize: fontSize) + 4.0 }
        let maxRowWidth = max(40.0, bounds.width.points)

        var rows: [[Int]] = []
        var (currentRow, currentRowWidth) = ([Int](), 0.0)
        for (idx, w) in itemWidths.enumerated() {
            let addition = currentRow.isEmpty ? w : (itemGapPt + w)
            if !currentRow.isEmpty && (currentRowWidth + addition > maxRowWidth) {
                rows.append(currentRow)
                currentRow = [idx]; currentRowWidth = w
            } else {
                currentRow.append(idx); currentRowWidth += addition
            }
        }
        if !currentRow.isEmpty { rows.append(currentRow) }

        let maxAllowedH = bounds.height.points * 0.28
        let visibleRows = clampedInt(floor(max(rowHeightPt, maxAllowedH) / rowHeightPt), min: 1, max: max(1, rows.count))
        let totalH = Length.pt(Double(visibleRows) * rowHeightPt)
        let gap = Length.pt(marginPt)

        let legendOriginY = isBottom ? (bounds.maxY - totalH) : bounds.y
        let remY = isBottom ? bounds.y : (bounds.y + totalH + gap)
        let remaining = OfficeFrame(
            x: bounds.x, y: remY, width: bounds.width,
            height: max(.zero, bounds.height - totalH - gap)
        )

        var out: [PageElement] = []
        for rowIdx in 0..<visibleRows {
            let indices = rows[rowIdx]
            let rowTotalW = indices.enumerated().reduce(0.0) { acc, pair in
                acc + itemWidths[pair.element] + (pair.offset > 0 ? itemGapPt : 0.0)
            }
            var cursorX = bounds.x.points + max(0.0, (bounds.width.points - rowTotalW) / 2.0)
            let rowY = legendOriginY.points + Double(rowIdx) * rowHeightPt
            for entryIdx in indices {
                let entry = entries[entryIdx]
                let textW = max(10.0, estimateTextWidth(entry.label, fontSize: fontSize) + 8.0)
                out.append(contentsOf: makeLegendItem(
                    entry: entry, xPt: cursorX, rowYPt: rowY, rowHeightPt: rowHeightPt,
                    swatchPt: swatchPt, swatchGapPt: swatchGapPt, labelWidthPt: textW,
                    fontSize: fontSize, index: entryIdx
                ))
                cursorX += itemWidths[entryIdx] + itemGapPt
            }
        }
        return (out, remaining)
    }

    private static func layoutVerticalLegend(
        entries: [LegendEntry],
        isRight: Bool,
        in bounds: OfficeFrame,
        fontSize: Double
    ) -> ([PageElement], OfficeFrame) {
        let (swatchPt, swatchGapPt, rowHeightPt, marginPt) = (fontSize * 0.85, 4.0, fontSize * 1.75, 6.0)
        let maxLabelW = entries.map { estimateTextWidth($0.label, fontSize: fontSize) }.max() ?? 40.0
        let legendW = Length.pt(min(bounds.width.points * 0.30, max(44.0, swatchPt + swatchGapPt + maxLabelW + 10.0)))
        let gap = Length.pt(marginPt)

        let legendOriginX = isRight ? (bounds.maxX - legendW) : bounds.x
        let remX = isRight ? bounds.x : (bounds.x + legendW + gap)
        let remaining = OfficeFrame(
            x: remX, y: bounds.y,
            width: max(.zero, bounds.width - legendW - gap), height: bounds.height
        )

        let maxItems = clampedInt(floor(max(rowHeightPt, bounds.height.points) / rowHeightPt), min: 1, max: max(1, entries.count))
        let visibleCount = min(entries.count, maxItems)
        let startY = bounds.y.points + max(0.0, (bounds.height.points - Double(visibleCount) * rowHeightPt) / 2.0)
        let labelW = max(12.0, legendW.points - swatchPt - swatchGapPt)

        var out: [PageElement] = []
        for idx in 0..<visibleCount {
            out.append(contentsOf: makeLegendItem(
                entry: entries[idx], xPt: legendOriginX.points, rowYPt: startY + Double(idx) * rowHeightPt,
                rowHeightPt: rowHeightPt, swatchPt: swatchPt, swatchGapPt: swatchGapPt,
                labelWidthPt: labelW, fontSize: fontSize, index: idx
            ))
        }
        return (out, remaining)
    }

    private static func makeLegendItem(
        entry: LegendEntry,
        xPt: Double,
        rowYPt: Double,
        rowHeightPt: Double,
        swatchPt: Double,
        swatchGapPt: Double,
        labelWidthPt: Double,
        fontSize: Double,
        index: Int
    ) -> [PageElement] {
        let centerY = rowYPt + rowHeightPt / 2.0
        let swatchFrame: OfficeFrame = if entry.isLine {
            OfficeFrame.pt(x: xPt, y: centerY - max(2.0, swatchPt * 0.28) / 2.0, width: swatchPt * 1.15, height: max(2.0, swatchPt * 0.28))
        } else {
            OfficeFrame.pt(x: xPt, y: centerY - swatchPt / 2.0, width: swatchPt, height: swatchPt)
        }
        var line = entry.line
        // The lines of slices are too thick for the small square.
        if let width = line?.width { line?.width = min(width, .pt(swatchPt / 10)) }
        let labelFrame = OfficeFrame.pt(x: xPt + swatchPt + swatchGapPt, y: rowYPt, width: labelWidthPt, height: rowHeightPt)
        return [
            .shape(AutoShape(.rectangle, frame: swatchFrame, fill: entry.fill, stroke: line, name: "LegendSwatch_\(index)")),
            makeLabel(
                entry.label, frame: labelFrame, fontSize: fontSize, bold: false,
                color: .scheme(.text1), alignment: .leading, wraps: false, name: "LegendLabel_\(index)"
            )
        ]
    }

    static func expandBarOrColumnChart(
        chart rawChart: OfficeChart,
        isHorizontal: Bool,
        isStacked: Bool,
        isPercent: Bool,
        categoryCount: Int,
        in bounds: OfficeFrame,
        axisFontSize: Double,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> [PageElement] {
        let chart = isPercent ? normalizedPercentChart(rawChart) : rawChart
        let indexedSeries = Array(chart.series.enumerated())

        let barSeries = indexedSeries.filter { pair in
            let k = pair.element.seriesKind ?? chart.kind
            return !(k == .line || k == .lineStacked || k == .linePercentStacked)
        }
        let overlaySeries = indexedSeries.filter { pair in
            let k = pair.element.seriesKind ?? chart.kind
            return k == .line || k == .lineStacked || k == .linePercentStacked
        }
        let secSeries = indexedSeries.filter(\.element.usesSecondaryAxis)
        let primarySeries = indexedSeries.filter { !$0.element.usesSecondaryAxis }
        let primaryForExtents = primarySeries.isEmpty ? indexedSeries : primarySeries

        var (minVal, maxVal) = computeVerticalExtents(
            series: primaryForExtents.map(\.element), categoryCount: categoryCount, isStacked: isStacked
        )
        if let at = chart.primaryAxisCrossesAt, at.isFinite {
            minVal = min(minVal, at); maxVal = max(maxVal, at)
        }
        var scale = computeAxisScale(minData: minVal, maxData: maxVal)
        scale.isReversed = chart.axes.reversesValues

        var secScale: AxisScale?
        if !secSeries.isEmpty && !isStacked {
            var (sMin, sMax) = computeVerticalExtents(
                series: secSeries.map(\.element), categoryCount: categoryCount, isStacked: false
            )
            if let at = chart.secondaryAxisCrossesAt, at.isFinite {
                sMin = min(sMin, at); sMax = max(sMax, at)
            }
            secScale = computeAxisScale(minData: sMin, maxData: sMax)
            secScale?.isReversed = chart.axes.reversesSecondaryValues
        }

        let plotRect: OfficeFrame
        var elements: [PageElement]
        if isHorizontal {
            (plotRect, elements) = layoutHorizontalBarAxes(
                chart: chart, scale: scale, categoryCount: categoryCount, in: bounds,
                axisFontSize: axisFontSize, dataLabelFontSize: dataLabelFontSize,
                isStacked: isStacked, theme: theme
            )
        } else {
            (plotRect, elements) = layoutVerticalAxes(
                chart: chart, scale: scale, secondaryScale: secScale, categoryCount: categoryCount,
                midCategoryAlignment: false, in: bounds, axisFontSize: axisFontSize,
                reserveTopForLabels: chart.showsDataLabels && !isStacked && scale.max > 0,
                reserveBottomForLabels: chart.showsDataLabels && !isStacked && scale.min < 0,
                theme: theme
            )
        }

        guard plotRect.width > .pt(2), plotRect.height > .pt(2),
              categoryCount > 0, !chart.series.isEmpty else {
            return elements
        }

        let activeBars = barSeries.isEmpty && overlaySeries.isEmpty ? indexedSeries : barSeries
        var (barElements, labelElements) = renderBarShapes(
            chart: chart, activeBars: activeBars, scale: scale, secScale: secScale,
            plotRect: plotRect, categoryCount: categoryCount,
            isHorizontal: isHorizontal, isStacked: isStacked,
            dataLabelFontSize: dataLabelFontSize, theme: theme
        )
        elements.append(contentsOf: barElements)

        let primBaseVal = resolveAxisBaseline(
            scale: scale, crosses: chart.primaryAxisCrosses, crossesAt: chart.primaryAxisCrossesAt
        )
        let primBaseCoord = mapPlotValue(primBaseVal, scale: scale, plotRect: plotRect, isHorizontal: isHorizontal)
        if (scale.min < 0 && scale.max > 0) || chart.primaryAxisCrosses != .autoZero || chart.primaryAxisCrossesAt != nil {
            let p0 = isHorizontal ? OfficePoint(x: primBaseCoord, y: plotRect.y) : OfficePoint(x: plotRect.x, y: primBaseCoord)
            let p1 = isHorizontal ? OfficePoint(x: primBaseCoord, y: plotRect.maxY) : OfficePoint(x: plotRect.maxX, y: primBaseCoord)
            elements.append(.connector(Connector(
                from: p0, to: p1, geometry: "line",
                stroke: axisLineStroke(theme: theme), name: "ZeroAxisOverlay"
            )))
        }

        if !overlaySeries.isEmpty && !isHorizontal {
            renderComboOverlayLines(
                chart: chart, overlaySeries: overlaySeries, scale: scale, secScale: secScale,
                plotRect: plotRect, categoryCount: categoryCount,
                dataLabelFontSize: dataLabelFontSize, into: &elements, labels: &labelElements
            )
        }
        elements.append(contentsOf: labelElements)
        return elements
    }
}

// MARK: - Bar / Column and Combo Line Element Builders

extension VisualElements {
    static func mapPlotValue(
        _ value: Double,
        scale: AxisScale,
        plotRect: OfficeFrame,
        isHorizontal: Bool
    ) -> Length {
        let fraction = clampDouble((value - scale.min) / scale.span, min: 0.0, max: 1.0)
        let norm = scale.isReversed ? 1 - fraction : fraction
        if isHorizontal {
            return plotRect.x + Length.pt(norm * plotRect.width.points)
        }
        return plotRect.maxY - Length.pt(norm * plotRect.height.points)
    }

    private static func renderBarShapes(
        chart: OfficeChart,
        activeBars: [(offset: Int, element: ChartSeries)],
        scale: AxisScale,
        secScale: AxisScale?,
        plotRect: OfficeFrame,
        categoryCount: Int,
        isHorizontal: Bool,
        isStacked: Bool,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> ([PageElement], [PageElement]) {
        guard !activeBars.isEmpty else { return ([], []) }
        let slotSpan = (isHorizontal ? plotRect.height.points : plotRect.width.points) / Double(categoryCount)
        let slotOrigin = isHorizontal ? plotRect.y.points : plotRect.x.points

        if isStacked {
            return renderStackedBars(
                chart: chart, activeBars: activeBars, scale: scale, plotRect: plotRect,
                categoryCount: categoryCount, slotSpan: slotSpan, slotOrigin: slotOrigin,
                isHorizontal: isHorizontal, dataLabelFontSize: dataLabelFontSize, theme: theme
            )
        }
        return renderClusteredBars(
            chart: chart, activeBars: activeBars, scale: scale, secScale: secScale,
            plotRect: plotRect, categoryCount: categoryCount, slotSpan: slotSpan, slotOrigin: slotOrigin,
            isHorizontal: isHorizontal, dataLabelFontSize: dataLabelFontSize, theme: theme
        )
    }

    private static func renderStackedBars(
        chart: OfficeChart,
        activeBars: [(offset: Int, element: ChartSeries)],
        scale: AxisScale,
        plotRect: OfficeFrame,
        categoryCount: Int,
        slotSpan: Double,
        slotOrigin: Double,
        isHorizontal: Bool,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> ([PageElement], [PageElement]) {
        var (barElements, labelElements) = ([PageElement](), [PageElement]())
        let barBreadth = max(1.5, slotSpan * 0.58)
        let variesBars = variesBars(of: chart)
        let baseAnchor = resolveAxisBaseline(
            scale: scale, crosses: chart.primaryAxisCrosses, crossesAt: chart.primaryAxisCrossesAt
        )

        for cIdx in 0..<categoryCount {
            let place = slot(of: cIdx, count: categoryCount, in: chart, isHorizontal: isHorizontal)
            let barPos = slotOrigin + slotSpan * (Double(place) + 0.5) - barBreadth / 2.0
            var (posBase, negBase) = (baseAnchor, baseAnchor)

            for (sIdx, series) in activeBars where cIdx < series.values.count {
                let v = sanitizeValue(series.values[cIdx])
                guard abs(v) > 1e-12 else { continue }
                let paint = paint(at: cIdx, of: series, automatic: variesBars ? cIdx : sIdx)
                let (c0, c1): (Length, Length)
                if v >= 0 {
                    c0 = mapPlotValue(posBase, scale: scale, plotRect: plotRect, isHorizontal: isHorizontal)
                    c1 = mapPlotValue(posBase + v, scale: scale, plotRect: plotRect, isHorizontal: isHorizontal)
                    posBase += v
                } else {
                    c0 = mapPlotValue(negBase, scale: scale, plotRect: plotRect, isHorizontal: isHorizontal)
                    c1 = mapPlotValue(negBase + v, scale: scale, plotRect: plotRect, isHorizontal: isHorizontal)
                    negBase += v
                }
                let minC = min(c0, c1)
                let extentC = max(Length.pt(0.75), max(c0, c1) - minC)
                let barFrame = isHorizontal
                    ? OfficeFrame(x: minC, y: .pt(barPos), width: extentC, height: .pt(barBreadth))
                    : OfficeFrame(x: .pt(barPos), y: minC, width: .pt(barBreadth), height: extentC)

                barElements.append(.shape(AutoShape(
                    .rectangle, frame: barFrame, fill: paint.fill, stroke: paint.line,
                    name: "\(isHorizontal ? "BarStack" : "ColStack")_\(sIdx)_\(cIdx)"
                )))
                if chart.showsDataLabels {
                    appendStackedBarLabel(
                        value: v, format: chart.numberFormat, barFrame: barFrame,
                        barPos: barPos, barBreadth: barBreadth, isHorizontal: isHorizontal,
                        fontSize: dataLabelFontSize, barColor: paint.color, theme: theme,
                        name: "DataLabel_\(sIdx)_\(cIdx)", into: &labelElements
                    )
                }
            }
        }
        return (barElements, labelElements)
    }

    private static func appendStackedBarLabel(
        value: Double,
        format: String,
        barFrame: OfficeFrame,
        barPos: Double,
        barBreadth: Double,
        isHorizontal: Bool,
        fontSize: Double,
        barColor: OfficeColor,
        theme: Theme,
        name: String,
        into labelElements: inout [PageElement]
    ) {
        let text = formatNumber(value, format: format)
        let estW = estimateTextWidth(text, fontSize: fontSize) + 4.0
        let lblH = fontSize * 1.6
        if isHorizontal {
            guard barFrame.width.points >= estW && barBreadth >= fontSize * 1.1 else { return }
            let lf = OfficeFrame.pt(
                x: barFrame.x.points, y: barFrame.midY.points - lblH / 2.0,
                width: barFrame.width.points, height: lblH
            )
            labelElements.append(makeLabel(
                text, frame: lf, fontSize: fontSize, bold: false,
                color: contrastingTextColor(on: barColor, theme: theme), alignment: .center, wraps: false, name: name
            ))
        } else if barFrame.height.points >= fontSize * 1.2 {
            let lblW = max(barBreadth, estW + 2.0)
            let lf = OfficeFrame.pt(
                x: barPos + (barBreadth - lblW) / 2.0, y: barFrame.midY.points - lblH / 2.0,
                width: lblW, height: lblH
            )
            labelElements.append(makeLabel(
                text, frame: lf, fontSize: fontSize, bold: false,
                color: contrastingTextColor(on: barColor, theme: theme), alignment: .center, wraps: false, name: name
            ))
        }
    }

    private static func renderClusteredBars(
        chart: OfficeChart,
        activeBars: [(offset: Int, element: ChartSeries)],
        scale: AxisScale,
        secScale: AxisScale?,
        plotRect: OfficeFrame,
        categoryCount: Int,
        slotSpan: Double,
        slotOrigin: Double,
        isHorizontal: Bool,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> ([PageElement], [PageElement]) {
        var (barElements, labelElements) = ([PageElement](), [PageElement]())
        let barGroupCount = max(1, activeBars.count)
        let groupSpan = slotSpan * 0.72
        let gapRatio = barGroupCount > 1 ? 0.12 : 0.0
        let barSlotSpan = groupSpan / Double(barGroupCount)
        let barBreadth = max(1.0, barSlotSpan * (1.0 - gapRatio))
        let variesBars = variesBars(of: chart)

        for cIdx in 0..<categoryCount {
            let place = slot(of: cIdx, count: categoryCount, in: chart, isHorizontal: isHorizontal)
            let groupStart = slotOrigin + slotSpan * (Double(place) + 0.5) - groupSpan / 2.0
            for (localIdx, pair) in activeBars.enumerated() where cIdx < pair.element.values.count {
                let (sIdx, series) = (pair.offset, pair.element)
                if series.gaps.contains(cIdx) { continue }
                let v = sanitizeValue(series.values[cIdx])
                let paint = paint(at: cIdx, of: series, automatic: variesBars ? cIdx : sIdx)
                let activeScale = (series.usesSecondaryAxis ? secScale : nil) ?? scale
                let baseVal = resolveAxisBaseline(
                    scale: activeScale,
                    crosses: series.usesSecondaryAxis ? chart.secondaryAxisCrosses : chart.primaryAxisCrosses,
                    crossesAt: series.usesSecondaryAxis ? chart.secondaryAxisCrossesAt : chart.primaryAxisCrossesAt
                )
                let baseCoord = mapPlotValue(baseVal, scale: activeScale, plotRect: plotRect, isHorizontal: isHorizontal)
                let valC = mapPlotValue(v, scale: activeScale, plotRect: plotRect, isHorizontal: isHorizontal)
                let (minC, maxC) = (min(valC, baseCoord), max(valC, baseCoord))
                let localPlace = slot(of: localIdx, count: barGroupCount, in: chart, isHorizontal: isHorizontal)
                let barPos = groupStart + Double(localPlace) * barSlotSpan + (barSlotSpan - barBreadth) / 2.0

                if abs(v - baseVal) > 1e-12 {
                    let extentC = max(Length.pt(0.75), maxC - minC)
                    let barFrame = isHorizontal
                        ? OfficeFrame(x: minC, y: .pt(barPos), width: extentC, height: .pt(barBreadth))
                        : OfficeFrame(x: .pt(barPos), y: minC, width: .pt(barBreadth), height: extentC)
                    barElements.append(.shape(AutoShape(
                        .rectangle, frame: barFrame, fill: paint.fill, stroke: paint.line,
                        name: "\(isHorizontal ? "Bar" : "Col")_\(sIdx)_\(cIdx)"
                    )))
                }

                if chart.showsDataLabels {
                    let fmt = series.usesSecondaryAxis ? "General" : chart.numberFormat
                    let text = formatNumber(v, format: fmt)
                    let lblH = dataLabelFontSize * 1.6
                    let lblW = max(isHorizontal ? 0 : barBreadth, estimateTextWidth(text, fontSize: dataLabelFontSize) + 8.0)
                    let above = (v >= baseVal) != activeScale.isReversed
                    let lf: OfficeFrame = if isHorizontal {
                        OfficeFrame.pt(
                            x: above ? (maxC.points + 3.0) : (minC.points - lblW - 3.0),
                            y: barPos + (barBreadth - lblH) / 2.0, width: lblW, height: lblH
                        )
                    } else {
                        OfficeFrame.pt(
                            x: barPos + (barBreadth - lblW) / 2.0,
                            y: above ? (minC.points - lblH - 1.0) : (maxC.points + 1.0),
                            width: lblW, height: lblH
                        )
                    }
                    labelElements.append(makeLabel(
                        text, frame: lf, fontSize: dataLabelFontSize, bold: false,
                        color: .scheme(.text1), alignment: isHorizontal ? (above ? .leading : .trailing) : .center,
                        wraps: false, name: "DataLabel_\(sIdx)_\(cIdx)"
                    ))
                }
            }
        }
        return (barElements, labelElements)
    }

    private static func renderComboOverlayLines(
        chart: OfficeChart,
        overlaySeries: [(offset: Int, element: ChartSeries)],
        scale: AxisScale,
        secScale: AxisScale?,
        plotRect: OfficeFrame,
        categoryCount: Int,
        dataLabelFontSize: Double,
        into elements: inout [PageElement],
        labels: inout [PageElement]
    ) {
        let slotSpan = plotRect.width.points / Double(categoryCount)
        for (sIdx, series) in overlaySeries {
            let activeScale = (series.usesSecondaryAxis ? secScale : nil) ?? scale
            let color = seriesColor(index: sIdx, explicit: series.color)
            let count = min(categoryCount, series.values.count)
            guard count > 0 else { continue }
            let pts: [(v: Double, pt: OfficePoint)] = (0..<count).map { cIdx in
                let v = sanitizeValue(series.values[cIdx])
                let place = slot(of: cIdx, count: categoryCount, in: chart, isHorizontal: false)
                let cx = plotRect.x + Length.pt(slotSpan * (Double(place) + 0.5))
                return (v, OfficePoint(x: cx, y: mapPlotValue(v, scale: activeScale, plotRect: plotRect, isHorizontal: false)))
            }
            let stroke = OfficeStrokeStyle(width: .pt(2.25), color: color)
            if pts.count >= 2 {
                for idx in 0..<(pts.count - 1) {
                    elements.append(.connector(Connector(
                        from: pts[idx].pt, to: pts[idx + 1].pt, geometry: "line",
                        stroke: stroke, name: "ComboLine_\(sIdx)_\(idx)"
                    )))
                }
            }
            let r = Length.pt(min(3.2, max(2.0, min(plotRect.width.points, plotRect.height.points) * 0.018)))
            for (idx, p) in pts.enumerated() {
                elements.append(.shape(AutoShape(
                    .ellipse, frame: OfficeFrame(x: p.pt.x - r, y: p.pt.y - r, width: r * 2, height: r * 2),
                    fill: .solid(color), stroke: OfficeStrokeStyle(width: .pt(0.9), color: .scheme(.background1)),
                    name: "ComboMarker_\(sIdx)_\(idx)"
                )))
                if chart.showsDataLabels {
                    let fmt = series.usesSecondaryAxis ? "General" : chart.numberFormat
                    let text = formatNumber(p.v, format: fmt)
                    let lw = estimateTextWidth(text, fontSize: dataLabelFontSize) + 8.0
                    let lh = dataLabelFontSize * 1.6
                    labels.append(makeLabel(
                        text, frame: .pt(x: p.pt.x.points - lw / 2, y: p.pt.y.points - lh - 3, width: lw, height: lh),
                        fontSize: dataLabelFontSize, bold: false, color: .scheme(.text1), alignment: .center, wraps: false,
                        name: "ComboLabel_\(sIdx)_\(idx)"
                    ))
                }
            }
        }
    }
}
