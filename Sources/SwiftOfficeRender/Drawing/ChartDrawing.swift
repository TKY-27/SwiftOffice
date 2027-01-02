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
        var chart = chartElement.chart.drawable()
        guard frame.width > .zero, frame.height > .zero else { return [] }

        let minDimPt = min(frame.width.points, frame.height.points)
        guard minDimPt >= 4.0 else { return [] }

        let padPt = min(8.0, minDimPt * 0.04)
        var remaining = frame.inset(by: .all(.pt(padPt)))
        guard remaining.width > .zero, remaining.height > .zero else { return [] }

        var elements: [PageElement] = []
        chart.shadeByStyle()
        chart.markNewStock()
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

        let bands = chart.kind == .surface ? surfaceBands(of: chart, height: frame.height * 0.7) : []
        let legendEntries = chart.kind == .surface ? surfaceLegend(bands, position: chart.legendPosition) : buildLegendEntries(for: chart)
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

        let plot = chart.kind == .surface
            ? expandSurfaceChart(chart: chart, bands: bands, categoryCount: categoryCount, in: remaining, axisFontSize: axisFontSize)
            : dispatchChartPlot(
                chart: chart, categoryCount: categoryCount, in: remaining,
                axisFontSize: axisFontSize, dataLabelFontSize: dataLabelFontSize, theme: theme
            )
        // The labels of an axis within the plot stand on top of the data.
        elements += plot.filter { !isAxisLabel($0) } + plot.filter(isAxisLabel)
        separateDataLabels(in: &elements)
        return elements
    }

    private static func isAxisLabel(_ element: PageElement) -> Bool {
        guard case .textBox(let box) = element else { return false }
        return box.chartLabelRole.value == .axis
    }

    /// Makes data labels smaller where they cover each other, down to 70 percent. Of those that still do, the first stays.
    private static func separateDataLabels(in elements: inout [PageElement]) {
        let labels = elements.indices.filter { index in
            guard case .textBox(let box) = elements[index] else { return false }
            return box.chartLabelRole.value == .data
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
        if !hidden.isEmpty { elements = elements.indices.compactMap { hidden.contains($0) ? nil : elements[$0] } }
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

        let isHorizBar = chart.usesHorizontalBars
        // The values of a surface have no axis on the page.
        let leftTitle = isHorizBar ? chart.categoryAxisTitle : chart.kind == .surface ? nil : chart.valueAxisTitle
        let bottomTitle = isHorizBar ? chart.valueAxisTitle : chart.categoryAxisTitle
        let rightTitle = isHorizBar ? nil : chart.secondaryValueAxisTitle
        let titleBandPt = axisFontSize * 1.6

        if isHorizBar, let title = chart.secondaryValueAxisTitle, !title.isEmpty, remaining.height > .pt(titleBandPt * 3) {
            let frame = OfficeFrame(x: remaining.x, y: remaining.y, width: remaining.width, height: .pt(titleBandPt))
            elements.append(makeLabel(
                title, frame: frame, fontSize: axisFontSize, bold: true,
                color: .scheme(.text1), alignment: .center, wraps: false, name: "SecXAxisTitle"
            ))
            remaining = OfficeFrame(
                x: remaining.x, y: remaining.y + .pt(titleBandPt + 2),
                width: remaining.width, height: remaining.height - .pt(titleBandPt + 2)
            )
        }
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
        case .scatter, .scatterLines, .bubble:
            if chart.series.allSatisfy({ chart.effectiveKind(of: $0).isXY }) {
                return expandScatterOrBubbleChart(
                    chart: chart, in: remaining, axisFontSize: axisFontSize, dataLabelFontSize: dataLabelFontSize, theme: theme
                )
            }
            fallthrough
        case .columnClustered, .columnStacked, .columnPercentStacked, .barClustered, .barStacked, .barPercentStacked,
             .line, .lineStacked, .linePercentStacked, .area, .areaStacked, .areaPercentStacked, .stock, .surface:
            return expandCategoryChart(
                chart: chart, categoryCount: categoryCount, in: remaining,
                axisFontSize: axisFontSize, dataLabelFontSize: dataLabelFontSize, theme: theme
            )
        case .radar, .radarFilled:
            return expandRadarChart(
                chart: chart, categoryCount: categoryCount,
                in: remaining, axisFontSize: axisFontSize, dataLabelFontSize: dataLabelFontSize, theme: theme
            )
        }
    }
}

// MARK: - Legend and Bar/Column (+ Combo and Secondary Axis) Layout

extension VisualElements {
    static func buildLegendEntries(for chart: OfficeChart) -> [LegendEntry] {
        let hidden = chart.look.hiddenLegendEntries
        let namesPoints = chart.kind == .pie || chart.kind == .doughnut || variesBars(of: chart)
        if namesPoints {
            guard let firstSeries = chart.series.first else { return [] }
            let sliceCount = max(chart.categories.count, firstSeries.values.count)
            return (0..<sliceCount).filter { !hidden.contains($0) }.map { idx in
                let paint = paint(at: idx, of: firstSeries, automatic: idx)
                return LegendEntry(label: categoryName(at: idx, in: chart), fill: paint.fill, line: paint.line, isLine: false)
            }
        }
        let entries = chart.series.enumerated().map { idx, ser in
            let label = ser.name.isEmpty ? "Series \(idx + 1)" : ser.name
            let effKind = ser.seriesKind ?? chart.kind
            let isLineKind = effKind == .line || effKind == .lineStacked
                || effKind == .linePercentStacked || effKind == .scatterLines || effKind == .stock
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
        let all = (entries + trendEntries(of: chart)).enumerated().map { hidden.contains($0) ? nil : $1 }
        guard isReversed, chart.legendPosition == .left || chart.legendPosition == .right else {
            return all.compactMap { $0 }
        }
        // Lines above columns stay behind them.
        let main = chart.series.indices.filter { (chart.series[$0].seriesKind ?? chart.kind) == chart.kind }
        var result = all
        for (place, index) in zip(main, main.reversed()) { result[place] = all[index] }
        return result.compactMap { $0 }
    }

    /// Trendlines follow the series in the legend, in the same order.
    private static func trendEntries(of chart: OfficeChart) -> [LegendEntry] {
        chart.series.enumerated().flatMap { index, series -> [LegendEntry] in
            let name = series.name.isEmpty ? "Series \(index + 1)" : series.name
            return series.statistics.trendlines.filter { _ in !chart.effectiveKind(of: series).isStacked }.map {
                LegendEntry(label: $0.title(of: name), fill: .none, line: $0.stroke, isLine: true)
            }
        }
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
}

// MARK: - Shared category axes and stacks

extension VisualElements {
    struct PlottedSeries {
        let index: Int
        var values: [Double]
        var bases: [Double] = []
        var curves: [TrendCurve] = []
    }

    private struct CategoryGroup {
        let kind: ChartKind
        let secondary: Bool
        var series: [PlottedSeries] = []
        var low = Double.infinity
        var high = -Double.infinity

        init(_ group: OfficeChart.PlotGroup, chart: OfficeChart, count: Int, categories: CategoryAxis) {
            kind = group.kind
            secondary = group.usesSecondaryAxis
            if kind.isArea || kind.isStacked { (low, high) = (0, 0) }
            var running = [Double](repeating: 0, count: kind.isStacked ? count : 0)
            var negatives = running
            for index in group.indices {
                var item = PlottedSeries(index: index, values: chart.series[index].values.map(VisualElements.sanitizeValue))
                for point in item.values.indices {
                    if kind.isStacked {
                        let value = item.values[point]
                        // Columns stack away from zero on each side. Lines and areas have one running total.
                        let negative = kind.isBarOrColumn && value < 0
                        let base = negative ? negatives[point] : running[point]
                        let next = (base + value).isFinite ? base + value : base
                        item.bases.append(base)
                        item.values[point] = next
                        if negative { negatives[point] = next } else { running[point] = next }
                    }
                    low = min(low, item.values[point])
                    high = max(high, item.values[point])
                }
                let source = chart.series[index]
                if !kind.isStacked, !kind.isXY, !source.statistics.trendlines.isEmpty {
                    let xs = VisualElements.categoryValues(of: chart, count: item.values.count)
                    item.curves = VisualElements.trendCurves(of: source, xs: xs, unit: categories.daysPerPlace)
                }
                if !kind.isPercent, !kind.isXY,
                   let reach = VisualElements.statisticsReach(of: source, tops: item.values, curves: item.curves) {
                    (low, high) = (min(low, reach.low), max(high, reach.high))
                }
                series.append(item)
            }
        }
    }

    struct ChartLayers {
        var areas: [PageElement] = []
        var bars: [PageElement] = []
        var lines: [PageElement] = []
        /// Trendlines and error bars.
        var statistics: [PageElement] = []
        var markers: [PageElement] = []
        var labels: [PageElement] = []
    }

    private static func expandCategoryChart(
        chart rawChart: OfficeChart, categoryCount: Int, in bounds: OfficeFrame, axisFontSize: Double,
        dataLabelFontSize: Double, theme: Theme
    ) -> [PageElement] {
        let groups = rawChart.plotGroups()
        let chart = normalizedPercentChart(rawChart, groups: groups)
        let categories = CategoryAxis(chart, count: categoryCount, extra: forecastPlaces(of: chart))
        var primary: [CategoryGroup] = [], secondary: [CategoryGroup] = []
        for group in groups {
            let plot = CategoryGroup(group, chart: chart, count: categoryCount, categories: categories)
            if plot.secondary { secondary.append(plot) } else { primary.append(plot) }
        }
        let isHorizontal = chart.usesHorizontalBars
        let hasBars = groups.contains { $0.kind.isBarOrColumn }
        let midCategory = chart.kind.isArea && !hasBars
        func scales(_ plot: OfficeFrame) -> (AxisScale, AxisScale?) {
            let length = isHorizontal ? plot.width : plot.height
            func scale(_ groups: [CategoryGroup], secondary: Bool) -> AxisScale {
                let low = groups.map(\.low).min() ?? 0, high = groups.map(\.high).max() ?? 0
                return valueScale(
                    of: chart, from: low.isFinite ? low : 0, to: high.isFinite ? high : 0, isSecondary: secondary,
                    length: length, in: bounds.width, isHorizontal: isHorizontal
                )
            }
            return (scale(primary, secondary: false), secondary.isEmpty ? nil : scale(secondary, secondary: true))
        }

        // Tick spacing changes the plot size. Even if it oscillates, use the last scale actually laid out.
        var (scale, secScale) = scales(bounds), plotRect = bounds, elements: [PageElement] = []
        for pass in 0..<4 {
            if isHorizontal {
                (plotRect, elements) = layoutHorizontalBarAxes(
                    chart: chart, scale: scale, secondaryScale: secScale, categories: categories,
                    in: bounds, axisFontSize: axisFontSize, theme: theme
                )
            } else {
                (plotRect, elements) = layoutVerticalAxes(
                    chart: chart, scale: scale, secondaryScale: secScale, categories: categories,
                    midCategoryAlignment: midCategory, in: bounds, axisFontSize: axisFontSize, theme: theme
                )
            }
            guard pass < 3 else { break }
            let next = scales(plotRect)
            if next == (scale, secScale) { break }
            (scale, secScale) = next
        }
        guard plotRect.width > .pt(2), plotRect.height > .pt(2), categoryCount > 0 else { return elements }

        var layers = ChartLayers()
        for group in primary + secondary where !group.kind.isXY {
            let active = group.secondary ? secScale ?? scale : scale
            let crosses = group.secondary ? chart.secondaryAxisCrosses : chart.primaryAxisCrosses
            let at = group.secondary ? chart.secondaryAxisCrossesAt : chart.primaryAxisCrossesAt
            let base = resolveAxisBaseline(scale: active, crosses: crosses, crossesAt: at)
            renderRangesAndTrends(
                group, chart: rawChart, categories: categories, count: categoryCount, scale: active, plot: plotRect,
                midCategory: midCategory, isHorizontal: isHorizontal, fontSize: dataLabelFontSize, into: &layers
            )
            if group.kind.isBarOrColumn {
                renderBars(
                    group, chart: rawChart, normalized: chart, scale: active, baseline: base, plot: plotRect, categories: categories,
                    dataLabelFontSize: dataLabelFontSize, into: &layers
                )
            } else {
                for item in group.series {
                    renderSingleLineOrAreaSeries(
                        item, chart: rawChart, categories: categories, activeScale: active, activeBaseVal: base, plotRect: plotRect,
                        midCategory: midCategory, hasBars: hasBars, horizontal: isHorizontal,
                        dataLabelFontSize: dataLabelFontSize, into: &layers
                    )
                }
            }
        }
        if groups.contains(where: { $0.kind.isXY }) {
            renderScatterOverlay(
                chart: rawChart, scale: scale, secondary: secScale, plot: plotRect, horizontal: isHorizontal,
                dataLabelFontSize: dataLabelFontSize, into: &layers
            )
        }
        elements += layers.areas
        elements += layers.bars
        if (scale.min < 0 && scale.max > 0) || chart.primaryAxisCrosses != .autoZero || chart.primaryAxisCrossesAt != nil {
            let value = resolveAxisBaseline(scale: scale, crosses: chart.primaryAxisCrosses, crossesAt: chart.primaryAxisCrossesAt)
            let base = mapPlotValue(value, scale: scale, plotRect: plotRect, isHorizontal: isHorizontal)
            let p0 = isHorizontal ? OfficePoint(x: base, y: plotRect.y) : OfficePoint(x: plotRect.x, y: base)
            let p1 = isHorizontal ? OfficePoint(x: base, y: plotRect.maxY) : OfficePoint(x: plotRect.maxX, y: base)
            elements += line(from: p0, to: p1, stroke: chart.look.categoryLine, name: "ZeroAxisOverlay")
        }
        elements += layers.lines
        elements += layers.statistics
        elements += layers.markers
        elements += layers.labels
        return elements
    }

    private static func renderBars(
        _ group: CategoryGroup, chart: OfficeChart, normalized: OfficeChart, scale: AxisScale, baseline: Double,
        plot: OfficeFrame, categories: CategoryAxis, dataLabelFontSize: Double, into layers: inout ChartLayers
    ) {
        let horizontal = group.kind.isHorizontalBar, stacked = group.kind.isStacked
        let slotSpan = (horizontal ? plot.height.points : plot.width.points) / Double(categories.places)
        let slotOrigin = horizontal ? plot.y.points : plot.x.points
        let bars = BarPlaces(
            group.secondary ? chart.look.secondaryBars : chart.look.bars,
            count: group.series.count, slot: slotSpan, usualOverlap: stacked ? 1 : 0
        )
        let varies = variesBars(of: chart)
        let prefix = (horizontal ? "Bar" : "Col") + (stacked ? "Stack" : "")
        for (local, item) in group.series.enumerated() {
            let index = item.index, series = chart.series[index]
            let position = slot(of: local, count: group.series.count, in: chart, isHorizontal: horizontal)
            if !group.kind.isPercent {
                layers.statistics += errorBarElements(
                    of: series, at: index, values: series.values, tops: item.values, in: plot, zoom: chart.look.zoom
                ) { point, value in
                    guard let place = categories.slot(of: point, isHorizontal: horizontal) else { return nil }
                    let middle = slotOrigin + slotSpan * (Double(place) + 0.5) + bars.start(of: position) + bars.breadth / 2
                    let along = openPlotValue(value, scale: scale, plotRect: plot, isHorizontal: horizontal)
                    return horizontal ? OfficePoint(x: along, y: .pt(middle)) : OfficePoint(x: .pt(middle), y: along)
                }
            }
            for point in item.values.indices {
                guard let place = categories.slot(of: point, isHorizontal: horizontal) else { continue }
                if chart.axes.blanks != .zero, series.blankPoints.contains(point) { continue }
                let value = sanitizeValue(normalized.series[index].values[point])
                let start = stacked ? item.bases[point] : baseline
                let end = stacked ? item.values[point] : value
                let zero = abs(end - start) <= 1e-12
                guard zero ? !stacked : isInPlot(from: start, to: end, scale: scale) else { continue }
                let c0 = mapPlotValue(start, scale: scale, plotRect: plot, isHorizontal: horizontal)
                let c1 = mapPlotValue(end, scale: scale, plotRect: plot, isHorizontal: horizontal)
                let lower = min(c0, c1), extent = zero ? Length.zero : max(.pt(0.75), max(c0, c1) - lower)
                let bar = Length.pt(slotOrigin + slotSpan * (Double(place) + 0.5) + bars.start(of: position))
                let frame = horizontal
                    ? OfficeFrame(x: lower, y: bar, width: extent, height: .pt(bars.breadth))
                    : OfficeFrame(x: bar, y: lower, width: .pt(bars.breadth), height: extent)
                if !zero {
                    let paint = paint(at: point, of: series, automatic: varies ? point : index, isNegative: value < 0)
                    layers.bars.append(.shape(AutoShape(
                        .rectangle, frame: frame, fill: paint.fill, stroke: paint.line, name: "\(prefix)_\(index)_\(point)"
                    )))
                }
                if let look = chart.labelLook(of: series, at: point), let label = barLabel(
                    look, of: LabelledPoint(index: point, value: series.values[point]), bar: frame, slot: slotSpan,
                    isUp: (end >= start) != scale.isReversed, isHorizontal: horizontal, usual: stacked ? "ctr" : "outEnd",
                    in: series, chart: chart, fontSize: dataLabelFontSize, name: "DataLabel_\(index)_\(point)"
                ) {
                    layers.labels.append(label)
                }
            }
        }
    }

    /// What a file adds to the series of one plot: lines and bars between them, trendlines, and error bars. Those of columns stand
    /// on the columns, so `renderBars` draws them.
    private static func renderRangesAndTrends(
        _ group: CategoryGroup, chart: OfficeChart, categories: CategoryAxis, count: Int, scale: AxisScale, plot: OfficeFrame,
        midCategory: Bool, isHorizontal: Bool, fontSize: Double, into layers: inout ChartLayers
    ) {
        func at(_ place: Double, _ value: Double) -> OfficePoint {
            let share = midCategory && categories.places > 1
                ? place / Double(categories.places - 1) : (place + 0.5) / Double(categories.places)
            let coordinate = openPlotValue(value, scale: scale, plotRect: plot, isHorizontal: isHorizontal)
            return isHorizontal
                ? OfficePoint(x: coordinate, y: plot.y + plot.height * share) : OfficePoint(x: plot.x + plot.width * share, y: coordinate)
        }
        func atPoint(_ index: Int, _ value: Double) -> OfficePoint? {
            categories.slot(of: index, isHorizontal: isHorizontal).map { at(Double($0), value) }
        }
        let key = ChartLook.PlotKey(kind: group.kind, isSecondary: group.secondary)
        if !group.kind.isBarOrColumn, !group.kind.isArea,
           let marks = chart.look.rangeMarks(of: key, seriesCount: group.series.count) {
            let slot = (isHorizontal ? plot.height : plot.width).points / Double(categories.places)
            layers.bars += rangeElements(
                marks, of: group.series, chart: chart, count: count, slot: slot, in: plot, name: group.kind == .stock ? "Stock" : "Line",
                place: atPoint
            )
        }
        for item in group.series {
            let series = chart.series[item.index]
            if !group.kind.isBarOrColumn, !group.kind.isPercent {
                layers.statistics += errorBarElements(
                    of: series, at: item.index, values: series.values, tops: item.values, in: plot, zoom: chart.look.zoom, place: atPoint
                )
            }
            let (lines, labels) = trendElements(
                item.curves, of: series, at: item.index, chart: chart, in: plot, fontSize: fontSize,
                place: { at(categories.turned(categories.place(of: $0), isHorizontal: isHorizontal), $1) }
            )
            layers.statistics += lines
            layers.labels += labels
        }
    }

    private static func isInPlot(from start: Double, to end: Double, scale: AxisScale) -> Bool {
        let (first, last) = (scale.fraction(start), scale.fraction(end))
        return max(first, last) > 1e-12 && min(first, last) < 1 - 1e-12
    }

    /// The points that a line joins, in pieces where it has a gap.
    static func lines(through order: [Int], of series: ChartSeries, in chart: OfficeChart, kind: ChartKind) -> [[Int]] {
        let blanks = chart.axes.blanks.supported(by: kind)
        guard blanks != .zero, !series.blankPoints.isEmpty else { return [order] }
        if blanks == .span { return [order.filter { !series.blankPoints.contains($0) }] }
        return order.split { series.blankPoints.contains($0) }.map(Array.init)
    }
}
