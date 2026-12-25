import Foundation
import SwiftOfficeCore

extension VisualElements {
    static let chartAccentCycle: [SchemeColor] = [
        .accent1, .accent2, .accent3, .accent4, .accent5, .accent6
    ]

    struct LegendEntry {
        let label: String
        let fill: OfficeFillStyle
        var line: OfficeStrokeStyle?
        let isLine: Bool
        var marker: (symbol: String, size: Double, color: OfficeColor)?
    }

    static func expandChart(
        _ chartElement: ChartElement,
        theme: Theme,
        remaining budget: inout Int
    ) throws -> [PageElement] {
        let frame = chartElement.frame
        var chart = chartElement.chart
        guard frame.width > .zero, frame.height > .zero else { return [] }

        let minDimPt = min(frame.width.points, frame.height.points)
        guard minDimPt >= 4.0 else { return [] }

        let padPt = min(8.0, minDimPt * 0.04)
        var remaining = frame.inset(by: .all(.pt(padPt)))
        guard remaining.width > .zero, remaining.height > .zero else { return [] }

        var elements: [PageElement] = []
        chart.shadeByStyle()
        // Office keeps its sizes in a chart that is too small for them, and shows next to nothing. Here they shrink.
        chart.look.zoom = min(chart.look.zoom, minDimPt * 0.12 / chart.look.fontSize)
        let titleFontSize = chart.look.points(chart.look.titleSize), axisFontSize = chart.look.points(chart.look.valueSize)
        let legendFontSize = chart.look.points(chart.look.legendSize), dataLabelFontSize = chart.look.points()

        if let title = chart.title, !title.isEmpty {
            let titleH = min(remaining.height * 0.25, Length.pt(titleFontSize * 1.7))
            let titleFrame = OfficeFrame(x: remaining.x, y: remaining.y, width: remaining.width, height: titleH)
            elements.append(makeLabel(
                title, frame: titleFrame, fontSize: titleFontSize, bold: chart.look.isTitleBold,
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
        separateDataLabels(in: &elements)
        return elements
    }

    private static func isAxisLabel(_ element: PageElement) -> Bool {
        guard case .textBox(let box) = element, let name = box.name else { return false }
        return name.contains("Tick_") || name.hasPrefix("CatLabel_")
    }

    /// Makes data labels smaller where they cover each other, down to 70 percent. Of those that still do, the first stays.
    private static func separateDataLabels(in elements: inout [PageElement]) {
        let labels = elements.indices.filter { index in
            guard case .textBox(let box) = elements[index], let name = box.name else { return false }
            return name.hasPrefix("DataLabel") || name.hasPrefix("PieLabel")
        }
        func covered(at scale: Double) -> Set<Int> {
            var hidden: Set<Int> = []
            // Labels by the lines of text they touch, so that charts with thousands of them stay fast.
            var placed: [Int: [(left: Double, right: Double, top: Double, bottom: Double)]] = [:]
            for index in labels {
                guard case .textBox(let box) = elements[index], let run = box.text.paragraphs.first?.runs.first else { continue }
                let size = (run.style.fontSize ?? 10) * scale, lines = box.text.paragraphs
                let width = lines.map { estimateTextWidth($0.plainText, fontSize: size) }.max() ?? 0
                let height = size * (Double(lines.count) * 1.6 - 0.7)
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
            for line in box.text.paragraphs.indices {
                for run in box.text.paragraphs[line].runs.indices {
                    box.text.paragraphs[line].runs[run].style.fontSize = (box.text.paragraphs[line].runs[run].style.fontSize ?? 10) * scale
                }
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
            let color = (isLineKind ? ser.color : ser.looks.fillColor(ser.color)) ?? automaticColor(of: ser, at: idx)
            guard isLineKind || effKind == .scatter || effKind == .radar else {
                return LegendEntry(label: label, fill: look?.fill ?? .solid(color), line: look?.line ?? nil, isLine: false)
            }
            let marker = marker(of: ser, at: idx, kind: effKind)
            return LegendEntry(
                label: label, fill: .none, line: lineStroke(of: ser, at: idx, kind: effKind), isLine: true,
                marker: (marker.symbol(forSeries: idx), marker.size, marker.color ?? color)
            )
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
        let itemWidths = entries.map {
            swatchPt * ($0.isLine ? 2.2 : 1) + swatchGapPt + estimateTextWidth($0.label, fontSize: fontSize) + 4.0
        }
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
        let widest = entries.contains(where: \.isLine) ? swatchPt * 2.2 : swatchPt
        let legendW = Length.pt(min(bounds.width.points * 0.35, widest + swatchGapPt + maxLabelW + 4))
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
        let labelW = max(12.0, legendW.points - widest - swatchGapPt)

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
        let centerY = rowYPt + rowHeightPt / 2.0, width = swatchPt * (entry.isLine ? 2.2 : 1)
        var line = entry.line
        var elements: [PageElement] = []
        if entry.isLine {
            let ends = [xPt, xPt + width].map { OfficePoint(x: .pt($0), y: .pt(centerY)) }
            elements += self.line(from: ends[0], to: ends[1], stroke: line, name: "LegendSwatch_\(index)")
            if let marker = entry.marker {
                elements += markerElements(
                    marker.symbol, size: min(marker.size, rowHeightPt), color: marker.color,
                    at: OfficePoint(x: .pt(xPt + width / 2), y: .pt(centerY)), name: "LegendMarker_\(index)"
                )
            }
        } else {
            // The lines of slices are too thick for the small square.
            if let width = line?.width { line?.width = min(width, .pt(swatchPt / 10)) }
            let frame = OfficeFrame.pt(x: xPt, y: centerY - swatchPt / 2.0, width: swatchPt, height: swatchPt)
            elements.append(.shape(AutoShape(.rectangle, frame: frame, fill: entry.fill, stroke: line, name: "LegendSwatch_\(index)")))
        }
        elements.append(makeLabel(
            entry.label, frame: .pt(x: xPt + width + swatchGapPt, y: rowYPt, width: labelWidthPt, height: rowHeightPt),
            fontSize: fontSize, bold: false, color: .scheme(.text1), alignment: .leading, wraps: false, name: "LegendLabel_\(index)"
        ))
        return elements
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

        let (minVal, maxVal) = computeVerticalExtents(
            series: primaryForExtents.map(\.element), categoryCount: categoryCount, isStacked: isStacked
        )
        let categories = CategoryAxis(chart, count: categoryCount)
        let secondary = secSeries.isEmpty || isStacked ? nil : computeVerticalExtents(
            series: secSeries.map(\.element), categoryCount: categoryCount, isStacked: false
        )
        func scales(_ plot: OfficeFrame) -> (AxisScale, AxisScale?) {
            let length = isHorizontal ? plot.width : plot.height
            func scale(_ low: Double, _ high: Double, isSecondary: Bool) -> AxisScale {
                valueScale(
                    of: chart, from: low, to: high, isSecondary: isSecondary, length: length, in: bounds.width, isHorizontal: isHorizontal
                )
            }
            return (scale(minVal, maxVal, isSecondary: false), secondary.map { scale($0.minVal, $0.maxVal, isSecondary: true) })
        }

        // The steps depend on the size of the plot, which depends on the numbers beside it.
        var (scale, secScale) = scales(bounds), plotRect = bounds, elements: [PageElement] = []
        for _ in 0..<2 {
            if isHorizontal {
                (plotRect, elements) = layoutHorizontalBarAxes(
                    chart: chart, scale: scale, categories: categories, in: bounds, axisFontSize: axisFontSize, theme: theme
                )
            } else {
                (plotRect, elements) = layoutVerticalAxes(
                    chart: chart, scale: scale, secondaryScale: secScale, categories: categories,
                    midCategoryAlignment: false, in: bounds, axisFontSize: axisFontSize, theme: theme
                )
            }
            let next = scales(plotRect)
            if next.0.ticks == scale.ticks, next.1?.ticks == secScale?.ticks { break }
            (scale, secScale) = next
        }

        guard plotRect.width > .pt(2), plotRect.height > .pt(2),
              categoryCount > 0, !chart.series.isEmpty else {
            return elements
        }

        let activeBars = barSeries.isEmpty && overlaySeries.isEmpty ? indexedSeries : barSeries
        var (barElements, labelElements) = renderBarShapes(
            chart: chart, rawChart: rawChart, activeBars: activeBars, scale: scale, secScale: secScale,
            plotRect: plotRect, categories: categories, categoryCount: categoryCount,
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
            elements += line(from: p0, to: p1, stroke: chart.look.categoryLine, name: "ZeroAxisOverlay")
        }

        if !overlaySeries.isEmpty && !isHorizontal {
            renderComboOverlayLines(
                chart: chart, overlaySeries: overlaySeries, scale: scale, secScale: secScale,
                plotRect: plotRect, categories: categories, categoryCount: categoryCount,
                dataLabelFontSize: dataLabelFontSize, into: &elements, labels: &labelElements
            )
        }
        elements.append(contentsOf: labelElements)
        return elements
    }
}

// MARK: - Bar / Column and Combo Line Element Builders

extension VisualElements {
    private static func renderBarShapes(
        chart: OfficeChart,
        rawChart: OfficeChart,
        activeBars: [(offset: Int, element: ChartSeries)],
        scale: AxisScale,
        secScale: AxisScale?,
        plotRect: OfficeFrame,
        categories: CategoryAxis,
        categoryCount: Int,
        isHorizontal: Bool,
        isStacked: Bool,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> ([PageElement], [PageElement]) {
        guard !activeBars.isEmpty else { return ([], []) }
        let slotSpan = (isHorizontal ? plotRect.height.points : plotRect.width.points) / Double(categories.places)
        let slotOrigin = isHorizontal ? plotRect.y.points : plotRect.x.points

        if isStacked {
            return renderStackedBars(
                chart: chart, rawChart: rawChart, activeBars: activeBars, scale: scale, plotRect: plotRect,
                categories: categories, categoryCount: categoryCount, slotSpan: slotSpan, slotOrigin: slotOrigin,
                isHorizontal: isHorizontal, dataLabelFontSize: dataLabelFontSize, theme: theme
            )
        }
        return renderClusteredBars(
            chart: chart, activeBars: activeBars, scale: scale, secScale: secScale,
            plotRect: plotRect, categories: categories, categoryCount: categoryCount, slotSpan: slotSpan, slotOrigin: slotOrigin,
            isHorizontal: isHorizontal, dataLabelFontSize: dataLabelFontSize, theme: theme
        )
    }

    private static func renderStackedBars(
        chart: OfficeChart,
        rawChart: OfficeChart,
        activeBars: [(offset: Int, element: ChartSeries)],
        scale: AxisScale,
        plotRect: OfficeFrame,
        categories: CategoryAxis,
        categoryCount: Int,
        slotSpan: Double,
        slotOrigin: Double,
        isHorizontal: Bool,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> ([PageElement], [PageElement]) {
        var (barElements, labelElements) = ([PageElement](), [PageElement]())
        let bars = BarPlaces(chart.look.bars, count: activeBars.count, slot: slotSpan, usualOverlap: 1)
        let variesBars = variesBars(of: chart)
        // A stack starts at 0, also when the axis starts above it.
        let baseAnchor = chart.primaryAxisCrosses == .autoZero && chart.primaryAxisCrossesAt == nil ? 0 : resolveAxisBaseline(
            scale: scale, crosses: chart.primaryAxisCrosses, crossesAt: chart.primaryAxisCrossesAt
        )

        for cIdx in 0..<categoryCount {
            guard let place = categories.slot(of: cIdx, isHorizontal: isHorizontal) else { continue }
            var (posBase, negBase) = (baseAnchor, baseAnchor)

            for (localIdx, pair) in activeBars.enumerated() where cIdx < pair.element.values.count {
                let (sIdx, series) = (pair.offset, pair.element)
                let localPlace = slot(of: localIdx, count: activeBars.count, in: chart, isHorizontal: isHorizontal)
                let barPos = slotOrigin + slotSpan * (Double(place) + 0.5) + bars.start(of: localPlace), barBreadth = bars.breadth
                let v = sanitizeValue(series.values[cIdx])
                guard abs(v) > 1e-12 else { continue }
                let paint = paint(at: cIdx, of: series, automatic: variesBars ? cIdx : sIdx, isNegative: v < 0)
                let start = v >= 0 ? posBase : negBase
                if v >= 0 { posBase += v } else { negBase += v }
                guard isInPlot(from: start, to: start + v, scale: scale) else { continue }
                let c0 = mapPlotValue(start, scale: scale, plotRect: plotRect, isHorizontal: isHorizontal)
                let c1 = mapPlotValue(start + v, scale: scale, plotRect: plotRect, isHorizontal: isHorizontal)
                let minC = min(c0, c1)
                let extentC = max(Length.pt(0.75), max(c0, c1) - minC)
                let barFrame = isHorizontal
                    ? OfficeFrame(x: minC, y: .pt(barPos), width: extentC, height: .pt(barBreadth))
                    : OfficeFrame(x: .pt(barPos), y: minC, width: .pt(barBreadth), height: extentC)

                barElements.append(.shape(AutoShape(
                    .rectangle, frame: barFrame, fill: paint.fill, stroke: paint.line,
                    name: "\(isHorizontal ? "BarStack" : "ColStack")_\(sIdx)_\(cIdx)"
                )))
                // In a percent chart, bars are shares and labels still values.
                if let look = rawChart.labelLook(of: series, at: cIdx), let label = barLabel(
                    look, of: LabelledPoint(index: cIdx, value: rawChart.series[sIdx].values[cIdx]), bar: barFrame, slot: slotSpan,
                    isUp: (v >= 0) != scale.isReversed, isHorizontal: isHorizontal, usual: "ctr", in: series, chart: rawChart,
                    fontSize: dataLabelFontSize,
                    name: "DataLabel_\(sIdx)_\(cIdx)"
                ) {
                    labelElements.append(label)
                }
            }
        }
        return (barElements, labelElements)
    }

    /// Whether a bar has a part within the limits of its axis.
    private static func isInPlot(from start: Double, to end: Double, scale: AxisScale) -> Bool {
        let (first, last) = (scale.fraction(start), scale.fraction(end))
        return max(first, last) > 1e-12 && min(first, last) < 1 - 1e-12
    }

    private static func renderClusteredBars(
        chart: OfficeChart,
        activeBars: [(offset: Int, element: ChartSeries)],
        scale: AxisScale,
        secScale: AxisScale?,
        plotRect: OfficeFrame,
        categories: CategoryAxis,
        categoryCount: Int,
        slotSpan: Double,
        slotOrigin: Double,
        isHorizontal: Bool,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> ([PageElement], [PageElement]) {
        var (barElements, labelElements) = ([PageElement](), [PageElement]())
        // The bars of the second axis have places of their own and stand in front of the others.
        let onSecond = secScale == nil ? [] : activeBars.filter(\.element.usesSecondaryAxis)
        let groups = [(chart.look.bars, activeBars.filter { bar in !onSecond.contains { $0.offset == bar.offset } })]
            + (onSecond.isEmpty ? [] : [(chart.look.secondaryBars, onSecond)])
        let variesBars = variesBars(of: chart)

        for (look, group) in groups {
            let bars = BarPlaces(look, count: group.count, slot: slotSpan, usualOverlap: 0)
            for cIdx in 0..<categoryCount { for (localIdx, pair) in group.enumerated() where cIdx < pair.element.values.count {
                guard let place = categories.slot(of: cIdx, isHorizontal: isHorizontal) else { continue }
                let (sIdx, series) = (pair.offset, pair.element)
                if chart.axes.blanks != .zero, series.blankPoints.contains(cIdx) { continue }
                let v = sanitizeValue(series.values[cIdx])
                let paint = paint(at: cIdx, of: series, automatic: variesBars ? cIdx : sIdx, isNegative: v < 0)
                let activeScale = (series.usesSecondaryAxis ? secScale : nil) ?? scale
                let baseVal = resolveAxisBaseline(
                    scale: activeScale,
                    crosses: series.usesSecondaryAxis ? chart.secondaryAxisCrosses : chart.primaryAxisCrosses,
                    crossesAt: series.usesSecondaryAxis ? chart.secondaryAxisCrossesAt : chart.primaryAxisCrossesAt
                )
                let baseCoord = mapPlotValue(baseVal, scale: activeScale, plotRect: plotRect, isHorizontal: isHorizontal)
                let valC = mapPlotValue(v, scale: activeScale, plotRect: plotRect, isHorizontal: isHorizontal)
                let (minC, maxC) = (min(valC, baseCoord), max(valC, baseCoord))
                let localPlace = slot(of: localIdx, count: group.count, in: chart, isHorizontal: isHorizontal)
                let barPos = slotOrigin + slotSpan * (Double(place) + 0.5) + bars.start(of: localPlace), barBreadth = bars.breadth

                let isZero = abs(v - baseVal) <= 1e-12
                guard isZero || isInPlot(from: baseVal, to: v, scale: activeScale) else { continue }
                let extentC = isZero ? .zero : max(Length.pt(0.75), maxC - minC)
                let barFrame = isHorizontal
                    ? OfficeFrame(x: minC, y: .pt(barPos), width: extentC, height: .pt(barBreadth))
                    : OfficeFrame(x: .pt(barPos), y: minC, width: .pt(barBreadth), height: extentC)
                if !isZero {
                    barElements.append(.shape(AutoShape(
                        .rectangle, frame: barFrame, fill: paint.fill, stroke: paint.line,
                        name: "\(isHorizontal ? "Bar" : "Col")_\(sIdx)_\(cIdx)"
                    )))
                }
                if let look = chart.labelLook(of: series, at: cIdx), let label = barLabel(
                    look, of: LabelledPoint(index: cIdx, value: v), bar: barFrame, slot: slotSpan,
                    isUp: (v >= baseVal) != activeScale.isReversed,
                    isHorizontal: isHorizontal, usual: "outEnd", in: series, chart: chart, fontSize: dataLabelFontSize,
                    name: "DataLabel_\(sIdx)_\(cIdx)"
                ) {
                    labelElements.append(label)
                }
            } }
        }
        return (barElements, labelElements)
    }

    private static func renderComboOverlayLines(
        chart: OfficeChart,
        overlaySeries: [(offset: Int, element: ChartSeries)],
        scale: AxisScale,
        secScale: AxisScale?,
        plotRect: OfficeFrame,
        categories: CategoryAxis,
        categoryCount: Int,
        dataLabelFontSize: Double,
        into elements: inout [PageElement],
        labels: inout [PageElement]
    ) {
        let slotSpan = plotRect.width.points / Double(categories.places)
        for (sIdx, series) in overlaySeries {
            let activeScale = (series.usesSecondaryAxis ? secScale : nil) ?? scale
            let kind = series.seriesKind ?? chart.kind
            let count = min(categoryCount, series.values.count)
            let points: [Int: OfficePoint] = Dictionary(uniqueKeysWithValues: (0..<count).compactMap { cIdx in
                categories.slot(of: cIdx, isHorizontal: false).map { place in
                    let y = openPlotValue(sanitizeValue(series.values[cIdx]), scale: activeScale, plotRect: plotRect, isHorizontal: false)
                    return (cIdx, OfficePoint(x: plotRect.x + Length.pt(slotSpan * (Double(place) + 0.5)), y: y))
                }
            })
            let lines = lines(through: categories.order.filter { points[$0] != nil }, of: series, in: chart, kind: kind)
            for line in lines {
                elements += lineElements(
                    through: line.compactMap { points[$0] }, of: series, at: sIdx, kind: kind, in: plotRect,
                    name: { "ComboLine_\(sIdx)_\(line[$0])" }
                )
            }
            for idx in lines.joined() {
                guard let point = points[idx] else { continue }
                if activeScale.shows(series.values[idx]) {
                    elements += markers(of: series, at: sIdx, kind: kind, on: point, name: "ComboMarker_\(sIdx)_\(idx)")
                }
                if let look = chart.labelLook(of: series, at: idx), let label = pointLabel(
                    look, of: LabelledPoint(index: idx, value: series.values[idx]), at: held(point, in: plotRect), gap: 3, usual: "r",
                    in: series, chart: chart,
                    fontSize: dataLabelFontSize, name: "ComboLabel_\(sIdx)_\(idx)"
                ) {
                    labels.append(label)
                }
            }
        }
    }

    /// The points that a line joins, in pieces where it has a gap.
    static func lines(through order: [Int], of series: ChartSeries, in chart: OfficeChart, kind: ChartKind) -> [[Int]] {
        let blanks = chart.axes.blanks.supported(by: kind)
        guard blanks != .zero, !series.blankPoints.isEmpty else { return [order] }
        if blanks == .span { return [order.filter { !series.blankPoints.contains($0) }] }
        return order.split { series.blankPoints.contains($0) }.map(Array.init)
    }
}
