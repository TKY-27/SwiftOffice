import SwiftOfficeCore
import Foundation

extension VisualElements {
    private static let accentCycle: [SchemeColor] = [
        .accent1, .accent2, .accent3, .accent4, .accent5, .accent6
    ]

    // MARK: - Chart Lowering

    private struct AxisScale {
        let min: Double
        let max: Double
        let step: Double
        let ticks: [Double]

        var span: Double {
            let d = max - min
            return (d.isFinite && d > 1e-12) ? d : 1.0
        }
    }

    private struct LegendEntry {
        let label: String
        let color: SlideColor
        let isLine: Bool
    }

    static func expandChart(_ chartElement: ChartElement, theme: Theme, remaining budget: inout Int) throws -> [SlideElement] {
        let frame = chartElement.frame
        let chart = chartElement.chart
        guard frame.width > .zero, frame.height > .zero else { return [] }

        let minDimPt = min(frame.width.points, frame.height.points)
        guard minDimPt >= 4.0 else { return [] }

        let padPt = min(8.0, minDimPt * 0.04)
        var remaining = frame.inset(by: .all(.pt(padPt)))
        guard remaining.width > .zero, remaining.height > .zero else { return [] }

        var elements: [SlideElement] = []

        let titleFontSize = clampDouble(frame.height.points * 0.055, min: 9.0, max: 16.0)
        let axisFontSize = clampDouble(minDimPt * 0.036, min: 7.5, max: 11.0)
        let legendFontSize = clampDouble(minDimPt * 0.034, min: 7.5, max: 10.5)
        let dataLabelFontSize = clampDouble(minDimPt * 0.033, min: 7.5, max: 10.5)

        // 1. Chart Title
        if let title = chart.title, !title.isEmpty {
            let titleH = min(remaining.height * 0.25, Length.pt(titleFontSize * 1.7))
            let titleFrame = SlideFrame(x: remaining.x, y: remaining.y, width: remaining.width, height: titleH)
            elements.append(makeLabel(
                title, frame: titleFrame, fontSize: titleFontSize, bold: true,
                color: .scheme(.tx1), alignment: .center, wraps: false, name: "ChartTitle"
            ))
            let gap = min(Length.pt(4), max(.zero, remaining.height - titleH))
            remaining = SlideFrame(
                x: remaining.x,
                y: remaining.y + titleH + gap,
                width: remaining.width,
                height: max(.zero, remaining.height - titleH - gap)
            )
        }

        let maxSeriesLen = chart.series.map(\.values.count).max() ?? 0
        let categoryCount = max(chart.categories.count, maxSeriesLen)
        let seriesCount = max(1, chart.series.count)
        guard max(1, categoryCount) <= budget / seriesCount else { throw OfficeExportError.sceneTooComplex }
        budget -= max(1, categoryCount) * seriesCount
        guard remaining.width > .pt(6), remaining.height > .pt(6) else { return elements }

        // 2. Legend
        let legendEntries = buildLegendEntries(for: chart)
        if chart.legendPosition != .none, !legendEntries.isEmpty {
            let (legendElements, updatedRemaining) = layoutLegend(
                entries: legendEntries,
                position: chart.legendPosition,
                in: remaining,
                fontSize: legendFontSize
            )
            elements.append(contentsOf: legendElements)
            remaining = updatedRemaining
        }

        guard remaining.width > .pt(8), remaining.height > .pt(8) else { return elements }

        // 3. Axis Titles Reservation (for Cartesian plots)
        let isCartesian = chart.kind != .pie && chart.kind != .doughnut && chart.kind != .radar && chart.kind != .radarFilled
        if isCartesian {
            let isHorizBar = chart.kind == .barClustered || chart.kind == .barStacked || chart.kind == .barPercentStacked
            let leftTitle = isHorizBar ? chart.categoryAxisTitle : chart.valueAxisTitle
            let bottomTitle = isHorizBar ? chart.valueAxisTitle : chart.categoryAxisTitle
            let rightTitle = isHorizBar ? nil : chart.secondaryValueAxisTitle
            let titleBandPt = axisFontSize * 1.6

            if let lTitle = leftTitle, !lTitle.isEmpty, remaining.width > .pt(titleBandPt * 3) {
                let f = SlideFrame.pt(x: remaining.x.points, y: remaining.y.points, width: titleBandPt, height: remaining.height.points)
                elements.append(makeRotatedAxisTitle(lTitle, frame: f, fontSize: axisFontSize, direction: .rotate270, name: "YAxisTitle"))
                remaining = SlideFrame(
                    x: remaining.x + .pt(titleBandPt + 2),
                    y: remaining.y,
                    width: max(.zero, remaining.width - .pt(titleBandPt + 2)),
                    height: remaining.height
                )
            }
            if let rTitle = rightTitle, !rTitle.isEmpty, remaining.width > .pt(titleBandPt * 3) {
                let f = SlideFrame.pt(
                    x: remaining.maxX.points - titleBandPt, y: remaining.y.points,
                    width: titleBandPt, height: remaining.height.points
                )
                elements.append(makeRotatedAxisTitle(rTitle, frame: f, fontSize: axisFontSize, direction: .rotate90, name: "SecYAxisTitle"))
                remaining = SlideFrame(
                    x: remaining.x,
                    y: remaining.y,
                    width: max(.zero, remaining.width - .pt(titleBandPt + 2)),
                    height: remaining.height
                )
            }
            if let bTitle = bottomTitle, !bTitle.isEmpty, remaining.height > .pt(titleBandPt * 3) {
                let f = SlideFrame.pt(
                    x: remaining.x.points, y: remaining.maxY.points - titleBandPt,
                    width: remaining.width.points, height: titleBandPt
                )
                elements.append(makeLabel(
                    bTitle, frame: f, fontSize: axisFontSize, bold: true,
                    color: .scheme(.tx2), alignment: .center, wraps: false, name: "XAxisTitle"
                ))
                remaining = SlideFrame(
                    x: remaining.x,
                    y: remaining.y,
                    width: remaining.width,
                    height: max(.zero, remaining.height - .pt(titleBandPt + 2))
                )
            }
        }

        guard remaining.width > .pt(8), remaining.height > .pt(8) else { return elements }

        // 4. Plot Area by ChartKind
        switch chart.kind {
        case .pie, .doughnut:
            elements.append(contentsOf: expandRadialChart(
                chart: chart,
                isDoughnut: chart.kind == .doughnut,
                in: remaining,
                dataLabelFontSize: dataLabelFontSize,
                theme: theme
            ))
        case .columnClustered, .columnStacked, .columnPercentStacked:
            elements.append(contentsOf: expandBarOrColumnChart(
                chart: chart,
                isHorizontal: false,
                isStacked: chart.kind != .columnClustered,
                isPercent: chart.kind == .columnPercentStacked,
                categoryCount: categoryCount,
                in: remaining,
                axisFontSize: axisFontSize,
                dataLabelFontSize: dataLabelFontSize,
                theme: theme
            ))
        case .barClustered, .barStacked, .barPercentStacked:
            elements.append(contentsOf: expandBarOrColumnChart(
                chart: chart,
                isHorizontal: true,
                isStacked: chart.kind != .barClustered,
                isPercent: chart.kind == .barPercentStacked,
                categoryCount: categoryCount,
                in: remaining,
                axisFontSize: axisFontSize,
                dataLabelFontSize: dataLabelFontSize,
                theme: theme
            ))
        case .line, .lineStacked, .linePercentStacked:
            elements.append(contentsOf: expandLineOrAreaChart(
                chart: chart,
                isArea: false,
                isStacked: chart.kind != .line,
                isPercent: chart.kind == .linePercentStacked,
                categoryCount: categoryCount,
                in: remaining,
                axisFontSize: axisFontSize,
                dataLabelFontSize: dataLabelFontSize,
                theme: theme
            ))
        case .area, .areaStacked, .areaPercentStacked:
            elements.append(contentsOf: expandLineOrAreaChart(
                chart: chart,
                isArea: true,
                isStacked: chart.kind != .area,
                isPercent: chart.kind == .areaPercentStacked,
                categoryCount: categoryCount,
                in: remaining,
                axisFontSize: axisFontSize,
                dataLabelFontSize: dataLabelFontSize,
                theme: theme
            ))
        case .scatter, .scatterLines, .bubble:
            elements.append(contentsOf: expandScatterOrBubbleChart(
                chart: chart,
                connectLines: chart.kind == .scatterLines,
                isBubble: chart.kind == .bubble,
                in: remaining,
                axisFontSize: axisFontSize,
                dataLabelFontSize: dataLabelFontSize,
                theme: theme
            ))
        case .radar, .radarFilled:
            elements.append(contentsOf: expandRadarChart(
                chart: chart,
                isFilled: chart.kind == .radarFilled,
                categoryCount: categoryCount,
                in: remaining,
                axisFontSize: axisFontSize,
                dataLabelFontSize: dataLabelFontSize,
                theme: theme
            ))
        }

        return elements
    }

    // MARK: - Legend Layout

    private static func buildLegendEntries(for chart: SlideChart) -> [LegendEntry] {
        switch chart.kind {
        case .pie, .doughnut:
            guard let firstSeries = chart.series.first else { return [] }
            let sliceCount = max(chart.categories.count, firstSeries.values.count)
            return (0..<sliceCount).map { idx in
                let label = categoryName(at: idx, in: chart)
                let color = pieSliceColor(index: idx, series: firstSeries, totalSlices: sliceCount)
                return LegendEntry(label: label, color: color, isLine: false)
            }
        default:
            return chart.series.enumerated().map { idx, ser in
                let label = ser.name.isEmpty ? "Series \(idx + 1)" : ser.name
                let color = seriesColor(index: idx, explicit: ser.color)
                let effKind = ser.seriesKind ?? chart.kind
                let isLineKind = effKind == .line || effKind == .lineStacked || effKind == .linePercentStacked || effKind == .scatterLines
                return LegendEntry(label: label, color: color, isLine: isLineKind)
            }
        }
    }

    private static func layoutLegend(
        entries: [LegendEntry],
        position: ChartLegendPosition,
        in bounds: SlideFrame,
        fontSize: Double
    ) -> ([SlideElement], SlideFrame) {
        let swatchPt = fontSize * 0.85
        let swatchGapPt = 4.0
        let itemGapPt = 12.0
        let rowHeightPt = fontSize * 1.75
        let marginPt = 6.0

        switch position {
        case .none:
            return ([], bounds)

        case .bottom, .top:
            let itemWidths = entries.map { swatchPt + swatchGapPt + estimateTextWidth($0.label, fontSize: fontSize) + 4.0 }
            let maxRowWidth = max(40.0, bounds.width.points)

            var rows: [[Int]] = []
            var currentRow: [Int] = []
            var currentRowWidth = 0.0
            for (idx, w) in itemWidths.enumerated() {
                let addition = currentRow.isEmpty ? w : (itemGapPt + w)
                if !currentRow.isEmpty && (currentRowWidth + addition > maxRowWidth) {
                    rows.append(currentRow)
                    currentRow = [idx]
                    currentRowWidth = w
                } else {
                    currentRow.append(idx)
                    currentRowWidth += addition
                }
            }
            if !currentRow.isEmpty { rows.append(currentRow) }

            let maxAllowedH = bounds.height.points * 0.28
            let visibleRowCount = clampedInt(floor(max(rowHeightPt, maxAllowedH) / rowHeightPt), min: 1, max: max(1, rows.count))
            let totalLegendH = Length.pt(Double(visibleRowCount) * rowHeightPt)
            let gap = Length.pt(marginPt)

            let legendOriginY: Length
            let remaining: SlideFrame
            if position == .bottom {
                legendOriginY = bounds.maxY - totalLegendH
                remaining = SlideFrame(x: bounds.x, y: bounds.y, width: bounds.width, height: max(.zero, bounds.height - totalLegendH - gap))
            } else {
                legendOriginY = bounds.y
                let remH = max(.zero, bounds.height - totalLegendH - gap)
                remaining = SlideFrame(x: bounds.x, y: bounds.y + totalLegendH + gap, width: bounds.width, height: remH)
            }

            var out: [SlideElement] = []
            for rowIdx in 0..<visibleRowCount {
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

        case .left, .right:
            let maxLabelW = entries.map { estimateTextWidth($0.label, fontSize: fontSize) }.max() ?? 40.0
            let desiredW = swatchPt + swatchGapPt + maxLabelW + 10.0
            let legendW = Length.pt(min(bounds.width.points * 0.30, max(44.0, desiredW)))
            let gap = Length.pt(marginPt)

            let legendOriginX: Length
            let remaining: SlideFrame
            if position == .right {
                legendOriginX = bounds.maxX - legendW
                remaining = SlideFrame(x: bounds.x, y: bounds.y, width: max(.zero, bounds.width - legendW - gap), height: bounds.height)
            } else {
                legendOriginX = bounds.x
                remaining = SlideFrame(x: bounds.x + legendW + gap, y: bounds.y, width: max(.zero, bounds.width - legendW - gap), height: bounds.height)
            }

            let maxItems = clampedInt(floor(max(rowHeightPt, bounds.height.points) / rowHeightPt), min: 1, max: max(1, entries.count))
            let visibleCount = min(entries.count, maxItems)
            let stackH = Double(visibleCount) * rowHeightPt
            let startY = bounds.y.points + max(0.0, (bounds.height.points - stackH) / 2.0)
            let labelW = max(12.0, legendW.points - swatchPt - swatchGapPt)

            var out: [SlideElement] = []
            for idx in 0..<visibleCount {
                let rowY = startY + Double(idx) * rowHeightPt
                out.append(contentsOf: makeLegendItem(
                    entry: entries[idx], xPt: legendOriginX.points, rowYPt: rowY, rowHeightPt: rowHeightPt,
                    swatchPt: swatchPt, swatchGapPt: swatchGapPt, labelWidthPt: labelW,
                    fontSize: fontSize, index: idx
                ))
            }
            return (out, remaining)
        }
    }

    private static func makeLegendItem(
        entry: LegendEntry, xPt: Double, rowYPt: Double, rowHeightPt: Double,
        swatchPt: Double, swatchGapPt: Double, labelWidthPt: Double, fontSize: Double, index: Int
    ) -> [SlideElement] {
        let centerY = rowYPt + rowHeightPt / 2.0
        let swatchFrame: SlideFrame
        if entry.isLine {
            let lineH = max(2.0, swatchPt * 0.28)
            swatchFrame = SlideFrame.pt(x: xPt, y: centerY - lineH / 2.0, width: swatchPt * 1.15, height: lineH)
        } else {
            swatchFrame = SlideFrame.pt(x: xPt, y: centerY - swatchPt / 2.0, width: swatchPt, height: swatchPt)
        }
        let labelFrame = SlideFrame.pt(x: xPt + swatchPt + swatchGapPt, y: rowYPt, width: labelWidthPt, height: rowHeightPt)
        return [
            .shape(AutoShape(.rectangle, frame: swatchFrame, fill: .solid(entry.color), stroke: nil, name: "LegendSwatch_\(index)")),
            makeLabel(
                entry.label, frame: labelFrame, fontSize: fontSize, bold: false,
                color: .scheme(.tx2), alignment: .leading, wraps: false, name: "LegendLabel_\(index)"
            )
        ]
    }

    // MARK: - Unified Bar / Column Engine (+ Combo Line & Secondary Axis Support)

    private static func expandBarOrColumnChart(
        chart rawChart: SlideChart,
        isHorizontal: Bool,
        isStacked: Bool,
        isPercent: Bool,
        categoryCount: Int,
        in bounds: SlideFrame,
        axisFontSize: Double,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> [SlideElement] {
        let chart = isPercent ? normalizedPercentChart(rawChart) : rawChart
        let indexedSeries = Array(chart.series.enumerated())

        let barSeries = indexedSeries.filter { pair in
            let k = pair.element.seriesKind ?? chart.kind
            let isLineOverlay = (k == .line || k == .lineStacked || k == .linePercentStacked)
            return !isLineOverlay && !pair.element.usesSecondaryAxis
        }
        let overlaySeries = indexedSeries.filter { pair in
            let k = pair.element.seriesKind ?? chart.kind
            let isLineOverlay = (k == .line || k == .lineStacked || k == .linePercentStacked)
            return isLineOverlay || pair.element.usesSecondaryAxis
        }
        let secSeries = indexedSeries.filter(\.element.usesSecondaryAxis)

        let primaryForExtents = barSeries.isEmpty ? indexedSeries.filter { !$0.element.usesSecondaryAxis } : barSeries
        let (minVal, maxVal) = computeVerticalExtents(
            series: primaryForExtents.map(\.element),
            categoryCount: categoryCount,
            isStacked: isStacked
        )
        let scale = computeAxisScale(minData: minVal, maxData: maxVal)

        let secScale: AxisScale?
        if !secSeries.isEmpty && !isHorizontal {
            let (sMin, sMax) = computeVerticalExtents(series: secSeries.map(\.element), categoryCount: categoryCount, isStacked: false)
            secScale = computeAxisScale(minData: sMin, maxData: sMax)
        } else {
            secScale = nil
        }

        let plotRect: SlideFrame
        var elements: [SlideElement]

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

        func mapValue(_ value: Double, using axScale: AxisScale) -> Length {
            let norm = clampDouble((value - axScale.min) / axScale.span, min: 0.0, max: 1.0)
            if isHorizontal {
                return plotRect.x + Length.pt(norm * plotRect.width.points)
            } else {
                return plotRect.maxY - Length.pt(norm * plotRect.height.points)
            }
        }

        let zeroCoord = mapValue(0.0, using: scale)
        let slotSpan = (isHorizontal ? plotRect.height.points : plotRect.width.points) / Double(categoryCount)
        let slotOrigin = isHorizontal ? plotRect.y.points : plotRect.x.points

        var barElements: [SlideElement] = []
        var labelElements: [SlideElement] = []

        let activeBars = barSeries.isEmpty && overlaySeries.isEmpty ? indexedSeries : barSeries

        if !activeBars.isEmpty {
            if isStacked {
                let barBreadth = max(1.5, slotSpan * 0.58)
                for cIdx in 0..<categoryCount {
                    let barPos = slotOrigin + slotSpan * (Double(cIdx) + 0.5) - barBreadth / 2.0
                    var posBase = 0.0
                    var negBase = 0.0

                    for (sIdx, series) in activeBars where cIdx < series.values.count {
                        let v = sanitizeValue(series.values[cIdx])
                        guard abs(v) > 1e-12 else { continue }
                        let color = seriesColor(index: sIdx, explicit: series.color)

                        let c0: Length
                        let c1: Length
                        if v >= 0 {
                            c0 = mapValue(posBase, using: scale)
                            c1 = mapValue(posBase + v, using: scale)
                            posBase += v
                        } else {
                            c0 = mapValue(negBase, using: scale)
                            c1 = mapValue(negBase + v, using: scale)
                            negBase += v
                        }
                        let minC = min(c0, c1)
                        let extentC = max(Length.pt(0.75), max(c0, c1) - minC)
                        let barFrame = isHorizontal
                            ? SlideFrame(x: minC, y: .pt(barPos), width: extentC, height: .pt(barBreadth))
                            : SlideFrame(x: .pt(barPos), y: minC, width: .pt(barBreadth), height: extentC)

                        barElements.append(.shape(AutoShape(
                            .rectangle, frame: barFrame, fill: .solid(color), stroke: nil,
                            name: "\(isHorizontal ? "BarStack" : "ColStack")_\(sIdx)_\(cIdx)"
                        )))

                        if chart.showsDataLabels {
                            let text = formatNumber(v, format: chart.numberFormat)
                            let estW = estimateTextWidth(text, fontSize: dataLabelFontSize) + 4.0
                            let lblH = dataLabelFontSize * 1.6
                            if isHorizontal {
                                if barFrame.width.points >= estW && barBreadth >= dataLabelFontSize * 1.1 {
                                    let lf = SlideFrame.pt(
                                        x: barFrame.x.points,
                                        y: barFrame.midY.points - lblH / 2.0,
                                        width: barFrame.width.points,
                                        height: lblH
                                    )
                                    labelElements.append(makeLabel(
                                        text, frame: lf, fontSize: dataLabelFontSize, bold: false,
                                        color: contrastingTextColor(on: color, theme: theme), alignment: .center, wraps: false,
                                        name: "DataLabel_\(sIdx)_\(cIdx)"
                                    ))
                                }
                            } else if barFrame.height.points >= dataLabelFontSize * 1.2 {
                                let lblW = max(barBreadth, estW + 2.0)
                                let lf = SlideFrame.pt(x: barPos + (barBreadth - lblW) / 2.0, y: barFrame.midY.points - lblH / 2.0, width: lblW, height: lblH)
                                labelElements.append(makeLabel(
                                    text, frame: lf, fontSize: dataLabelFontSize, bold: false,
                                    color: contrastingTextColor(on: color, theme: theme), alignment: .center, wraps: false,
                                    name: "DataLabel_\(sIdx)_\(cIdx)"
                                ))
                            }
                        }
                    }
                }
            } else {
                let barGroupCount = max(1, activeBars.count)
                let groupSpan = slotSpan * 0.72
                let gapRatio = barGroupCount > 1 ? 0.12 : 0.0
                let barSlotSpan = groupSpan / Double(barGroupCount)
                let barBreadth = max(1.0, barSlotSpan * (1.0 - gapRatio))

                for cIdx in 0..<categoryCount {
                    let groupStart = slotOrigin + slotSpan * (Double(cIdx) + 0.5) - groupSpan / 2.0
                    for (localIdx, pair) in activeBars.enumerated() where cIdx < pair.element.values.count {
                        let sIdx = pair.offset
                        let series = pair.element
                        let v = sanitizeValue(series.values[cIdx])
                        let color = seriesColor(index: sIdx, explicit: series.color)
                        let valC = mapValue(v, using: scale)
                        let minC = min(valC, zeroCoord)
                        let maxC = max(valC, zeroCoord)
                        let barPos = groupStart + Double(localIdx) * barSlotSpan + (barSlotSpan - barBreadth) / 2.0

                        if abs(v) > 1e-12 {
                            let extentC = max(Length.pt(0.75), maxC - minC)
                            let barFrame = isHorizontal
                                ? SlideFrame(x: minC, y: .pt(barPos), width: extentC, height: .pt(barBreadth))
                                : SlideFrame(x: .pt(barPos), y: minC, width: .pt(barBreadth), height: extentC)
                            barElements.append(.shape(AutoShape(
                                .rectangle, frame: barFrame, fill: .solid(color), stroke: nil,
                                name: "\(isHorizontal ? "Bar" : "Col")_\(sIdx)_\(cIdx)"
                            )))
                        }

                        if chart.showsDataLabels {
                            let text = formatNumber(v, format: chart.numberFormat)
                            let lblH = dataLabelFontSize * 1.6
                            let lblW = max(isHorizontal ? 0 : barBreadth, estimateTextWidth(text, fontSize: dataLabelFontSize) + 8.0)
                            let lf: SlideFrame
                            let align: TextAlignment
                            if isHorizontal {
                                align = v >= 0 ? .leading : .trailing
                                let lx = v >= 0 ? (maxC.points + 3.0) : (minC.points - lblW - 3.0)
                                lf = SlideFrame.pt(x: lx, y: barPos + (barBreadth - lblH) / 2.0, width: lblW, height: lblH)
                            } else {
                                align = .center
                                let ly = v >= 0 ? (minC.points - lblH - 1.0) : (maxC.points + 1.0)
                                lf = SlideFrame.pt(x: barPos + (barBreadth - lblW) / 2.0, y: ly, width: lblW, height: lblH)
                            }
                            labelElements.append(makeLabel(
                                text, frame: lf, fontSize: dataLabelFontSize, bold: false,
                                color: .scheme(.tx1), alignment: align, wraps: false,
                                name: "DataLabel_\(sIdx)_\(cIdx)"
                            ))
                        }
                    }
                }
            }
        }

        elements.append(contentsOf: barElements)
        if scale.min < 0 && scale.max > 0 {
            let p0 = isHorizontal ? SlidePoint(x: zeroCoord, y: plotRect.y) : SlidePoint(x: plotRect.x, y: zeroCoord)
            let p1 = isHorizontal ? SlidePoint(x: zeroCoord, y: plotRect.maxY) : SlidePoint(x: plotRect.maxX, y: zeroCoord)
            elements.append(.connector(Connector(
                from: p0, to: p1, presetGeometry: "line",
                stroke: axisLineStroke(theme: theme), name: "ZeroAxisOverlay"
            )))
        }

        // Combo overlay series (lines or secondary-axis series)
        if !overlaySeries.isEmpty && !isHorizontal {
            for (sIdx, series) in overlaySeries {
                let activeScale = (series.usesSecondaryAxis ? secScale : nil) ?? scale
                let color = seriesColor(index: sIdx, explicit: series.color)
                let count = min(categoryCount, series.values.count)
                guard count > 0 else { continue }
                let pts: [(v: Double, pt: SlidePoint)] = (0..<count).map { cIdx in
                    let v = sanitizeValue(series.values[cIdx])
                    let cx = plotRect.x + Length.pt(slotSpan * (Double(cIdx) + 0.5))
                    return (v, SlidePoint(x: cx, y: mapValue(v, using: activeScale)))
                }
                let stroke = StrokeStyle(width: .pt(2.25), color: color)
                if pts.count >= 2 {
                    for i in 0..<(pts.count - 1) {
                        elements.append(.connector(Connector(
                            from: pts[i].pt, to: pts[i + 1].pt, presetGeometry: "line",
                            stroke: stroke, name: "ComboLine_\(sIdx)_\(i)"
                        )))
                    }
                }
                let r = Length.pt(min(3.2, max(2.0, min(plotRect.width.points, plotRect.height.points) * 0.018)))
                for (i, p) in pts.enumerated() {
                    elements.append(.shape(AutoShape(
                        .ellipse, frame: SlideFrame(x: p.pt.x - r, y: p.pt.y - r, width: r * 2, height: r * 2),
                        fill: .solid(color), stroke: StrokeStyle(width: .pt(0.9), color: .scheme(.bg1)),
                        name: "ComboMarker_\(sIdx)_\(i)"
                    )))
                    if chart.showsDataLabels {
                        let fmt = series.usesSecondaryAxis ? "General" : chart.numberFormat
                        let text = formatNumber(p.v, format: fmt)
                        let lw = estimateTextWidth(text, fontSize: dataLabelFontSize) + 8.0
                        let lh = dataLabelFontSize * 1.6
                        elements.append(makeLabel(
                            text, frame: .pt(x: p.pt.x.points - lw / 2, y: p.pt.y.points - lh - 3, width: lw, height: lh),
                            fontSize: dataLabelFontSize, bold: false, color: .scheme(.tx1), alignment: .center, wraps: false,
                            name: "ComboLabel_\(sIdx)_\(i)"
                        ))
                    }
                }
            }
        }

        elements.append(contentsOf: labelElements)
        return elements
    }

    // MARK: - Line & Area Charts (Standard, Algebraic Stacked & Percent Stacked)

    private static func expandLineOrAreaChart(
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

        // Precompute plotted Y values AND per-series lower baseline values while keeping raw individual values for labels!
        var plottedValues: [[Double]] = []
        var baselineValues: [[Double]] = []
        var minVal = 0.0
        var maxVal = 0.0

        if isStacked {
            var running = [Double](repeating: 0.0, count: max(1, categoryCount))
            for ser in chart.series {
                var serPlotted: [Double] = []
                var serBase: [Double] = []
                for cIdx in 0..<min(categoryCount, ser.values.count) {
                    let base = running[cIdx]
                    let next = base + sanitizeValue(ser.values[cIdx])
                    running[cIdx] = next
                    serBase.append(base)
                    serPlotted.append(next)
                    minVal = min(minVal, base, next)
                    maxVal = max(maxVal, base, next)
                }
                baselineValues.append(serBase)
                plottedValues.append(serPlotted)
            }
        } else {
            for ser in chart.series {
                let clean = ser.values.prefix(categoryCount).map(sanitizeValue)
                for v in clean {
                    minVal = min(minVal, v)
                    maxVal = max(maxVal, v)
                }
                plottedValues.append(Array(clean))
                baselineValues.append(Array(repeating: 0.0, count: clean.count))
            }
        }

        let scale = computeAxisScale(minData: minVal, maxData: maxVal)
        let (plotRect, axisElements) = layoutVerticalAxes(
            chart: chart, scale: scale, secondaryScale: nil, categoryCount: categoryCount,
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

        func mapX(_ cIdx: Int) -> Length {
            if isArea {
                if categoryCount <= 1 { return plotRect.midX }
                let t = Double(cIdx) / Double(categoryCount - 1)
                return plotRect.x + Length.pt(t * plotRect.width.points)
            } else {
                let slotW = plotRect.width.points / Double(categoryCount)
                return plotRect.x + Length.pt(slotW * (Double(cIdx) + 0.5))
            }
        }

        func mapY(_ value: Double) -> Length {
            let normalized = clampDouble((value - scale.min) / scale.span, min: 0.0, max: 1.0)
            return plotRect.maxY - Length.pt(normalized * plotRect.height.points)
        }

        let zeroY = mapY(0.0)
        var areaElements: [SlideElement] = []
        var lineElements: [SlideElement] = []
        var markerElements: [SlideElement] = []
        var labelElements: [SlideElement] = []

        for (sIdx, series) in chart.series.enumerated() {
            let color = seriesColor(index: sIdx, explicit: series.color)
            let serPlotted = plottedValues[sIdx]
            let serBase = baselineValues[sIdx]
            let count = serPlotted.count
            guard count > 0 else { continue }

            let points: [(raw: Double, plotted: Double, base: Double, pt: SlidePoint, basePt: SlidePoint)] = (0..<count).map { cIdx in
                let rawV = sanitizeValue(series.values[cIdx])
                let plotV = serPlotted[cIdx]
                let baseV = serBase[cIdx]
                let x = mapX(cIdx)
                return (rawV, plotV, baseV, SlidePoint(x: x, y: mapY(plotV)), SlidePoint(x: x, y: mapY(baseV)))
            }

            if isArea {
                let areaOpacity = isStacked ? 76.0 : 38.0
                let areaFill = FillStyle.solid(color.withOpacity(areaOpacity))
                if points.count == 1 {
                    let pt = points[0].pt
                    let bPt = points[0].basePt
                    let sliverW = Length.pt(min(14.0, plotRect.width.points * 0.12))
                    let topY = min(pt.y, bPt.y)
                    let bottomY = max(pt.y, bPt.y)
                    let h = max(.pt(1), bottomY - topY)
                    areaElements.append(.shape(AutoShape(
                        .rectangle,
                        frame: SlideFrame(x: pt.x - sliverW / 2, y: topY, width: sliverW, height: h),
                        fill: areaFill, stroke: nil, name: "AreaSingle_\(sIdx)"
                    )))
                } else if isStacked {
                    if let bandShape = makePolygonBandShape(
                        upper: points.map(\.pt),
                        lower: points.map(\.basePt),
                        fill: areaFill,
                        stroke: nil,
                        name: "AreaStackBand_\(sIdx)"
                    ) {
                        areaElements.append(bandShape)
                    }
                } else {
                    for i in 0..<(points.count - 1) {
                        areaElements.append(contentsOf: buildAreaSegment(
                            p0: points[i].pt, v0: points[i].plotted,
                            p1: points[i + 1].pt, v1: points[i + 1].plotted,
                            zeroY: zeroY, fill: areaFill, namePrefix: "Area_\(sIdx)_\(i)"
                        ))
                    }
                }
            }

            let lineStroke = StrokeStyle(width: .pt(isArea ? 2.0 : 2.25), color: color)
            if points.count >= 2 {
                for i in 0..<(points.count - 1) {
                    lineElements.append(.connector(Connector(
                        from: points[i].pt, to: points[i + 1].pt, presetGeometry: "line",
                        stroke: lineStroke, name: "LineSeg_\(sIdx)_\(i)"
                    )))
                }
            }

            if !isArea || points.count == 1 {
                let radius = Length.pt(min(3.4, max(2.0, min(plotRect.width.points, plotRect.height.points) * 0.018)))
                let markerStroke = StrokeStyle(width: .pt(0.9), color: .scheme(.bg1))
                for (i, entry) in points.enumerated() {
                    markerElements.append(.shape(AutoShape(
                        .ellipse,
                        frame: SlideFrame(x: entry.pt.x - radius, y: entry.pt.y - radius, width: radius * 2, height: radius * 2),
                        fill: .solid(color), stroke: markerStroke, name: "Marker_\(sIdx)_\(i)"
                    )))
                }
            }

            if chart.showsDataLabels {
                let lblH = dataLabelFontSize * 1.6
                for (i, entry) in points.enumerated() {
                    // Display individual series value (matching PowerPoint/Excel), NOT cumulative sum!
                    let text = formatNumber(entry.raw, format: chart.numberFormat)
                    let lblW = estimateTextWidth(text, fontSize: dataLabelFontSize) + 8.0
                    let lblY: Double
                    if isStacked && isArea {
                        lblY = (entry.pt.y.points + entry.basePt.y.points) * 0.5 - lblH / 2.0
                    } else {
                        lblY = entry.raw < 0 ? (entry.pt.y.points + 4.0) : (entry.pt.y.points - lblH - 3.0)
                    }
                    let labelColor: SlideColor = (isStacked && isArea && abs(entry.pt.y.points - entry.basePt.y.points) >= lblH)
                        ? contrastingTextColor(on: color, theme: theme)
                        : .scheme(.tx1)
                    labelElements.append(makeLabel(
                        text,
                        frame: SlideFrame.pt(x: entry.pt.x.points - lblW / 2.0, y: lblY, width: lblW, height: lblH),
                        fontSize: dataLabelFontSize, bold: false, color: labelColor,
                        alignment: .center, wraps: false, name: "DataLabel_\(sIdx)_\(i)"
                    ))
                }
            }
        }

        elements.append(contentsOf: areaElements)
        if scale.min < 0 && scale.max > 0 {
            elements.append(.connector(Connector(
                from: SlidePoint(x: plotRect.x, y: zeroY), to: SlidePoint(x: plotRect.maxX, y: zeroY),
                presetGeometry: "line", stroke: axisLineStroke(theme: theme), name: "ZeroAxisOverlay"
            )))
        }
        elements.append(contentsOf: lineElements)
        elements.append(contentsOf: markerElements)
        elements.append(contentsOf: labelElements)
        return elements
    }

    /// Builds a `CustomGeometry` polygon shape from a closed ring of `SlidePoint`s.
    private static func makePolygonShape(
        points: [SlidePoint],
        fill: FillStyle,
        stroke: StrokeStyle?,
        name: String
    ) -> SlideElement? {
        guard points.count >= 3 else { return nil }
        var minX = Int64.max, minY = Int64.max, maxX = Int64.min, maxY = Int64.min
        for pt in points {
            minX = min(minX, pt.x.emu)
            minY = min(minY, pt.y.emu)
            maxX = max(maxX, pt.x.emu)
            maxY = max(maxY, pt.y.emu)
        }
        let w = max(12_700, maxX - minX)
        let h = max(12_700, maxY - minY)
        var cmds: [PathCommand] = []
        cmds.reserveCapacity(points.count + 1)
        for (idx, pt) in points.enumerated() {
            let lx = GeometryCoordinate.constant(pt.x.emu - minX)
            let ly = GeometryCoordinate.constant(pt.y.emu - minY)
            if idx == 0 {
                cmds.append(.moveTo(x: lx, y: ly))
            } else {
                cmds.append(.lineTo(x: lx, y: ly))
            }
        }
        cmds.append(.close)
        let custom = CustomGeometry(paths: [
            CustomPath(width: w, height: h, fillMode: .norm, stroke: stroke != nil, commands: cmds)
        ])
        return .shape(AutoShape(
            customGeometry: custom,
            frame: SlideFrame(x: .emu(minX), y: .emu(minY), width: .emu(w), height: .emu(h)),
            fill: fill,
            stroke: stroke,
            name: name
        ))
    }

    private static func makePolygonBandShape(
        upper: [SlidePoint],
        lower: [SlidePoint],
        fill: FillStyle,
        stroke: StrokeStyle?,
        name: String
    ) -> SlideElement? {
        guard upper.count >= 2, upper.count == lower.count else { return nil }
        let ring = upper + lower.reversed()
        return makePolygonShape(points: ring, fill: fill, stroke: stroke, name: name)
    }

    private static func buildAreaSegment(
        p0: SlidePoint, v0: Double,
        p1: SlidePoint, v1: Double,
        zeroY: Length, fill: FillStyle, namePrefix: String
    ) -> [SlideElement] {
        let segW = p1.x - p0.x
        guard segW > .zero else { return [] }
        var shapes: [SlideElement] = []

        if v0 >= 0 && v1 >= 0 {
            let lowerTop = max(p0.y, p1.y)
            let higherTop = min(p0.y, p1.y)
            let rectH = zeroY - lowerTop
            if rectH > .zero {
                shapes.append(.shape(AutoShape(
                    .rectangle, frame: SlideFrame(x: p0.x, y: lowerTop, width: segW, height: rectH),
                    fill: fill, stroke: nil, name: "\(namePrefix)_rect"
                )))
            }
            let triH = lowerTop - higherTop
            if triH > .zero {
                shapes.append(.shape(AutoShape(
                    .rightTriangle, frame: SlideFrame(x: p0.x, y: higherTop, width: segW, height: triH),
                    fill: fill, stroke: nil, isFlippedHorizontally: p1.y < p0.y, isFlippedVertically: false,
                    name: "\(namePrefix)_tri"
                )))
            }
        } else if v0 <= 0 && v1 <= 0 {
            let shallowerBottom = min(p0.y, p1.y)
            let deeperBottom = max(p0.y, p1.y)
            let rectH = shallowerBottom - zeroY
            if rectH > .zero {
                shapes.append(.shape(AutoShape(
                    .rectangle, frame: SlideFrame(x: p0.x, y: zeroY, width: segW, height: rectH),
                    fill: fill, stroke: nil, name: "\(namePrefix)_rect"
                )))
            }
            let triH = deeperBottom - shallowerBottom
            if triH > .zero {
                shapes.append(.shape(AutoShape(
                    .rightTriangle, frame: SlideFrame(x: p0.x, y: shallowerBottom, width: segW, height: triH),
                    fill: fill, stroke: nil, isFlippedHorizontally: p1.y > p0.y, isFlippedVertically: true,
                    name: "\(namePrefix)_tri"
                )))
            }
        } else {
            let denom = abs(v0) + abs(v1)
            let t = denom > 1e-12 ? (abs(v0) / denom) : 0.5
            let leftW = Length.pt(segW.points * t)
            let rightW = segW - leftW
            let crossX = p0.x + leftW

            if leftW > .zero {
                let leftTop = min(p0.y, zeroY)
                let leftH = max(p0.y, zeroY) - leftTop
                if leftH > .zero {
                    shapes.append(.shape(AutoShape(
                        .rightTriangle, frame: SlideFrame(x: p0.x, y: leftTop, width: leftW, height: leftH),
                        fill: fill, stroke: nil, isFlippedHorizontally: false, isFlippedVertically: v0 < 0,
                        name: "\(namePrefix)_crossL"
                    )))
                }
            }
            if rightW > .zero {
                let rightTop = min(p1.y, zeroY)
                let rightH = max(p1.y, zeroY) - rightTop
                if rightH > .zero {
                    shapes.append(.shape(AutoShape(
                        .rightTriangle, frame: SlideFrame(x: crossX, y: rightTop, width: rightW, height: rightH),
                        fill: fill, stroke: nil, isFlippedHorizontally: true, isFlippedVertically: v1 < 0,
                        name: "\(namePrefix)_crossR"
                    )))
                }
            }
        }

        return shapes
    }

    // MARK: - Pie & Doughnut Charts

    private static func expandRadialChart(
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

        let cx = bounds.midX
        let cy = bounds.midY
        let diameterFactor = chart.showsDataLabels ? 0.78 : 0.88
        let diameter = min(bounds.width, bounds.height) * diameterFactor
        let radius = diameter / 2
        guard radius > .pt(2) else { return [] }

        if total <= 1e-12 || rawValues.isEmpty {
            var placeholder: [SlideElement] = [
                .shape(AutoShape(
                    .ellipse,
                    frame: SlideFrame(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2),
                    fill: .none, stroke: StrokeStyle(width: .pt(1.2), color: subtleGridColor(theme: theme)),
                    name: "EmptyPieRing"
                ))
            ]
            if isDoughnut {
                let holeR = radius * 0.55
                placeholder.append(.shape(AutoShape(
                    .ellipse,
                    frame: SlideFrame(x: cx - holeR, y: cy - holeR, width: holeR * 2, height: holeR * 2),
                    fill: .solid(.scheme(.bg1)),
                    stroke: StrokeStyle(width: .pt(1.0), color: subtleGridColor(theme: theme)),
                    name: "EmptyDoughnutHole"
                )))
            }
            return placeholder
        }

        var elements: [SlideElement] = []
        var labelSpecs: [(value: Double, fraction: Double, midDeg: Double, sweepDeg: Double, color: SlideColor, idx: Int)] = []
        let frame = SlideFrame(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2)
        let separator = magnitudes.filter { $0 > 0 }.count > 1
            ? StrokeStyle(width: .pt(1.25), color: .scheme(.bg1)) : nil
        var angle = 0.0
        for (index, magnitude) in magnitudes.enumerated() where magnitude > 0 {
            let frac = magnitude / total
            let sweep = frac * 360
            let end = angle + sweep
            let color = pieSliceColor(index: index, series: firstSeries, totalSlices: sliceCount)
            let startUnit = Int(((angle - 90) * 60_000).rounded())
            let endUnit = Int(((end - 90) * 60_000).rounded())
            defer { angle = end }
            guard endUnit > startUnit else { continue }
            elements.append(.shape(AutoShape(
                isDoughnut ? "blockArc" : "pie", frame: frame, fill: .solid(color), stroke: separator,
                adjustments: ["adj1": startUnit, "adj2": endUnit, "adj3": 22_500]
            )))
            labelSpecs.append((rawValues[index], frac, (angle + end) / 2, sweep, color, index))
        }

        if chart.showsDataLabels {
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
                let distFactor = placeInside ? (isDoughnut ? 0.775 : 0.62) : 1.13
                let distPt = radius.points * distFactor

                let lx = cx.points + distPt * sin(rad)
                let ly = cy.points - distPt * cos(rad)
                let labelColor: SlideColor = placeInside
                    ? contrastingTextColor(on: spec.color, theme: theme)
                    : .scheme(.tx1)

                elements.append(makeLabel(
                    text,
                    frame: SlideFrame.pt(x: lx - lblW / 2.0, y: ly - lblH / 2.0, width: lblW, height: lblH),
                    fontSize: dataLabelFontSize, bold: placeInside, color: labelColor,
                    alignment: .center, wraps: false, name: "PieLabel_\(spec.idx)"
                ))
            }
        }

        return elements
    }

    // MARK: - Axes Layout Helpers

    private static func layoutHorizontalBarAxes(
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
        let topMarginPt = 6.0
        let rightMarginPt = (chart.showsDataLabels && !isStacked && scale.max > 0)
            ? min(bounds.width.points * 0.16, dataLabelFontSize * 3.6) : 10.0

        let plotRect = SlideFrame.pt(
            x: bounds.x.points + leftMarginPt,
            y: bounds.y.points + topMarginPt,
            width: max(0.0, bounds.width.points - leftMarginPt - rightMarginPt),
            height: max(0.0, bounds.height.points - topMarginPt - bottomMarginPt)
        )
        guard plotRect.width > .pt(2), plotRect.height > .pt(2) else { return (plotRect, []) }

        var elements: [SlideElement] = []
        let tickLblH = axisFontSize * 1.65

        for (tIdx, tick) in scale.ticks.enumerated() {
            let norm = clampDouble((tick - scale.min) / scale.span, min: 0.0, max: 1.0)
            let tx = plotRect.x + Length.pt(norm * plotRect.width.points)
            let isZero = abs(tick) < scale.step * 1e-6
            elements.append(.connector(Connector(
                from: SlidePoint(x: tx, y: plotRect.y), to: SlidePoint(x: tx, y: plotRect.maxY),
                presetGeometry: "line",
                stroke: isZero ? axisLineStroke(theme: theme) : gridLineStroke(theme: theme),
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
            let catLabelStride = clampedInt(ceil((axisFontSize * 1.35) / max(1.0, slotH)), min: 1, max: max(1, categoryCount))
            for cIdx in 0..<categoryCount where cIdx % catLabelStride == 0 {
                let cy = plotRect.y.points + slotH * (Double(cIdx) + 0.5)
                let lblH = max(axisFontSize * 1.65, min(slotH, axisFontSize * 1.9))
                elements.append(makeLabel(
                    categoryName(at: cIdx, in: chart),
                    frame: SlideFrame.pt(x: bounds.x.points, y: cy - lblH / 2.0, width: max(8.0, baseLeftMarginPt - 6.0), height: lblH),
                    fontSize: axisFontSize, bold: false, color: .scheme(.tx2),
                    alignment: .trailing, wraps: false, name: "CatLabel_\(cIdx)"
                ))
            }
        }
        return (plotRect, elements)
    }

    private static func layoutVerticalAxes(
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
        let rightMarginPt: Double
        if let secondaryScale, !secondaryScale.ticks.isEmpty {
            let maxSecW = secFormatted.map { estimateTextWidth($0, fontSize: axisFontSize) }.max() ?? 24.0
            rightMarginPt = clampDouble(maxSecW + 10.0, min: 28.0, max: bounds.width.points * 0.22)
        } else {
            rightMarginPt = midCategoryAlignment ? 12.0 : 8.0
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

        for (tIdx, tick) in scale.ticks.enumerated() {
            let normalized = clampDouble((tick - scale.min) / scale.span, min: 0.0, max: 1.0)
            let ty = plotRect.maxY - Length.pt(normalized * plotRect.height.points)
            let isZero = abs(tick) < scale.step * 1e-6

            elements.append(.connector(Connector(
                from: SlidePoint(x: plotRect.x, y: ty), to: SlidePoint(x: plotRect.maxX, y: ty),
                presetGeometry: "line",
                stroke: isZero ? axisLineStroke(theme: theme) : gridLineStroke(theme: theme),
                name: "HGrid_\(tIdx)"
            )))
            elements.append(makeLabel(
                formattedTicks[tIdx],
                frame: SlideFrame.pt(x: bounds.x.points, y: ty.points - tickLblH / 2.0, width: max(8.0, leftMarginPt - 5.0), height: tickLblH),
                fontSize: axisFontSize, bold: false, color: .scheme(.tx2),
                alignment: .trailing, wraps: false, name: "YTick_\(tIdx)"
            ))
        }

        if let secondaryScale {
            for (tIdx, tick) in secondaryScale.ticks.enumerated() {
                let normalized = clampDouble((tick - secondaryScale.min) / secondaryScale.span, min: 0.0, max: 1.0)
                let ty = plotRect.maxY - Length.pt(normalized * plotRect.height.points)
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

        if categoryCount > 0 {
            let slotW = midCategoryAlignment
                ? (categoryCount > 1 ? plotRect.width.points / Double(categoryCount - 1) : plotRect.width.points)
                : (plotRect.width.points / Double(categoryCount))
            let avgCatW = (0..<categoryCount).reduce(0.0) { acc, idx in
                acc + estimateTextWidth(categoryName(at: idx, in: chart), fontSize: axisFontSize)
            } / Double(categoryCount)
            let catStride = clampedInt(ceil((avgCatW + 6.0) / max(1.0, slotW)), min: 1, max: max(1, categoryCount))

            for cIdx in 0..<categoryCount where cIdx % catStride == 0 {
                let cxPt: Double
                if midCategoryAlignment {
                    cxPt = categoryCount <= 1
                        ? plotRect.midX.points
                        : plotRect.x.points + plotRect.width.points * (Double(cIdx) / Double(categoryCount - 1))
                } else {
                    cxPt = plotRect.x.points + slotW * (Double(cIdx) + 0.5)
                }

                let text = categoryName(at: cIdx, in: chart)
                let lblW = max(slotW * Double(catStride) * 0.95, estimateTextWidth(text, fontSize: axisFontSize) + 8.0)
                elements.append(makeLabel(
                    text,
                    frame: SlideFrame.pt(x: cxPt - lblW / 2.0, y: plotRect.maxY.points + negLabelPadPt + 2.0, width: lblW, height: tickLblH),
                    fontSize: axisFontSize, bold: false, color: .scheme(.tx2),
                    alignment: .center, wraps: false, name: "CatLabel_\(cIdx)"
                ))
            }
        }

        return (plotRect, elements)
    }

    // MARK: - Scatter/Bubble & Radar Charts

    private static func expandScatterOrBubbleChart(
        chart: SlideChart,
        connectLines: Bool,
        isBubble: Bool,
        in bounds: SlideFrame,
        axisFontSize: Double,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> [SlideElement] {
        var xMin = Double.greatestFiniteMagnitude
        var xMax = -Double.greatestFiniteMagnitude
        var yMin = Double.greatestFiniteMagnitude
        var yMax = -Double.greatestFiniteMagnitude
        var maxBubble = 0.0

        for ser in chart.series {
            for (idx, rawY) in ser.values.enumerated() {
                let y = sanitizeValue(rawY)
                let x: Double
                if let xv = ser.xValues, idx < xv.count {
                    x = sanitizeValue(xv[idx])
                } else {
                    x = Double(idx + 1)
                }
                xMin = min(xMin, x)
                xMax = max(xMax, x)
                yMin = min(yMin, y)
                yMax = max(yMax, y)
                if isBubble {
                    let b: Double
                    if let bs = ser.bubbleSizes, idx < bs.count {
                        b = max(0, sanitizeValue(bs[idx]))
                    } else {
                        b = 1.0
                    }
                    maxBubble = max(maxBubble, b)
                }
            }
        }
        if !xMin.isFinite || xMin > xMax { xMin = 0; xMax = 1 }
        if !yMin.isFinite || yMin > yMax { yMin = 0; yMax = 1 }

        let xScale = computeAxisScale(minData: xMin, maxData: xMax)
        let yScale = computeAxisScale(minData: yMin, maxData: yMax)

        let yFormatted = yScale.ticks.map { formatNumber($0, format: chart.numberFormat) }
        let maxTickW = yFormatted.map { estimateTextWidth($0, fontSize: axisFontSize) }.max() ?? 24.0
        let leftMarginPt = clampDouble(maxTickW + 10.0, min: 28.0, max: bounds.width.points * 0.24)
        let bottomMarginPt = min(bounds.height.points * 0.26, axisFontSize * 2.1)
        let topMarginPt = 8.0
        let rightMarginPt = 12.0

        let plotRect = SlideFrame.pt(
            x: bounds.x.points + leftMarginPt,
            y: bounds.y.points + topMarginPt,
            width: max(0.0, bounds.width.points - leftMarginPt - rightMarginPt),
            height: max(0.0, bounds.height.points - topMarginPt - bottomMarginPt)
        )
        guard plotRect.width > .pt(4), plotRect.height > .pt(4) else { return [] }

        func mapX(_ v: Double) -> Length {
            plotRect.x + .pt(clampDouble((v - xScale.min) / xScale.span, min: 0, max: 1) * plotRect.width.points)
        }
        func mapY(_ v: Double) -> Length {
            plotRect.maxY - .pt(clampDouble((v - yScale.min) / yScale.span, min: 0, max: 1) * plotRect.height.points)
        }

        var elements: [SlideElement] = []
        let tickH = axisFontSize * 1.65

        for (tIdx, tick) in yScale.ticks.enumerated() {
            let ty = mapY(tick)
            let isZero = abs(tick) < yScale.step * 1e-6
            elements.append(.connector(Connector(
                from: SlidePoint(x: plotRect.x, y: ty), to: SlidePoint(x: plotRect.maxX, y: ty),
                presetGeometry: "line",
                stroke: isZero ? axisLineStroke(theme: theme) : gridLineStroke(theme: theme),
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
            let tx = mapX(tick)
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

        let maxRadiusPt = min(plotRect.width.points, plotRect.height.points) * 0.11
        for (sIdx, ser) in chart.series.enumerated() {
            let color = seriesColor(index: sIdx, explicit: ser.color)
            let pts: [(x: Double, y: Double, b: Double, pt: SlidePoint)] = ser.values.enumerated().map { idx, rawY in
                let y = sanitizeValue(rawY)
                let x = (ser.xValues != nil && idx < ser.xValues!.count) ? sanitizeValue(ser.xValues![idx]) : Double(idx + 1)
                let b = (ser.bubbleSizes != nil && idx < ser.bubbleSizes!.count) ? max(0, sanitizeValue(ser.bubbleSizes![idx])) : 1.0
                return (x, y, b, SlidePoint(x: mapX(x), y: mapY(y)))
            }
            if connectLines, pts.count >= 2 {
                let stroke = StrokeStyle(width: .pt(2.0), color: color)
                for i in 0..<(pts.count - 1) {
                    elements.append(.connector(Connector(
                        from: pts[i].pt, to: pts[i + 1].pt, presetGeometry: "line", stroke: stroke,
                        name: "ScatterLine_\(sIdx)_\(i)"
                    )))
                }
            }
            for (pIdx, p) in pts.enumerated() {
                let rPt: Double
                if isBubble {
                    let ratio = maxBubble > 1e-12 ? sqrt(p.b / maxBubble) : 0.5
                    rPt = max(3.5, maxRadiusPt * ratio)
                } else {
                    rPt = 3.5
                }
                let r = Length.pt(rPt)
                let fill: FillStyle = isBubble ? .solid(color.withOpacity(62)) : .solid(color)
                let stroke = StrokeStyle(width: .pt(isBubble ? 1.2 : 0.9), color: isBubble ? color : .scheme(.bg1))
                elements.append(.shape(AutoShape(
                    .ellipse,
                    frame: SlideFrame(x: p.pt.x - r, y: p.pt.y - r, width: r * 2, height: r * 2),
                    fill: fill, stroke: stroke,
                    name: isBubble ? "Bubble_\(sIdx)_\(pIdx)" : "ScatterPt_\(sIdx)_\(pIdx)"
                )))
                if chart.showsDataLabels {
                    let text = formatNumber(isBubble ? p.b : p.y, format: chart.numberFormat)
                    let lblW = estimateTextWidth(text, fontSize: dataLabelFontSize) + 8
                    let lblH = dataLabelFontSize * 1.5
                    elements.append(makeLabel(
                        text,
                        frame: .pt(x: p.pt.x.points - lblW / 2, y: p.pt.y.points - rPt - lblH - 1, width: lblW, height: lblH),
                        fontSize: dataLabelFontSize, bold: false, color: .scheme(.tx1),
                        alignment: .center, wraps: false, name: "ScatterLbl_\(sIdx)_\(pIdx)"
                    ))
                }
            }
        }
        return elements
    }

    private static func expandRadarChart(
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

        let cx = bounds.midX.points
        let cy = bounds.midY.points
        let radius = max(8.0, min(bounds.width.points, bounds.height.points) * 0.36)

        func spokePoint(index: Int, fraction: Double) -> SlidePoint {
            let angle = -Double.pi / 2.0 + (2.0 * Double.pi * Double(index) / Double(spokes))
            return SlidePoint(
                x: .pt(cx + cos(angle) * radius * fraction),
                y: .pt(cy + sin(angle) * radius * fraction)
            )
        }

        var elements: [SlideElement] = []
        let gridStroke = gridLineStroke(theme: theme)

        for (rIdx, tick) in scale.ticks.dropFirst().enumerated() {
            let f = clampDouble((tick - scale.min) / scale.span, min: 0, max: 1)
            for i in 0..<spokes {
                elements.append(.connector(Connector(
                    from: spokePoint(index: i, fraction: f),
                    to: spokePoint(index: (i + 1) % spokes, fraction: f),
                    presetGeometry: "line", stroke: gridStroke, name: "RadarRing_\(rIdx)_\(i)"
                )))
            }
        }

        let lblH = axisFontSize * 1.6
        for i in 0..<spokes {
            let outer = spokePoint(index: i, fraction: 1.0)
            elements.append(.connector(Connector(
                from: SlidePoint(x: .pt(cx), y: .pt(cy)), to: outer,
                presetGeometry: "line", stroke: gridStroke, name: "RadarSpoke_\(i)"
            )))
            let label = categoryName(at: i, in: chart)
            let lblPos = spokePoint(index: i, fraction: 1.18)
            let lblW = max(24.0, estimateTextWidth(label, fontSize: axisFontSize) + 8.0)
            elements.append(makeLabel(
                label,
                frame: .pt(x: lblPos.x.points - lblW / 2, y: lblPos.y.points - lblH / 2, width: lblW, height: lblH),
                fontSize: axisFontSize, bold: false, color: .scheme(.tx2),
                alignment: .center, wraps: false, name: "RadarCat_\(i)"
            ))
        }

        for (sIdx, ser) in chart.series.enumerated() {
            let color = seriesColor(index: sIdx, explicit: ser.color)
            let stroke = StrokeStyle(width: .pt(isFilled ? 1.8 : 2.2), color: color)
            let pts: [SlidePoint] = (0..<spokes).map { i in
                let raw = i < ser.values.count ? max(0, sanitizeValue(ser.values[i])) : 0
                let f = clampDouble((raw - scale.min) / scale.span, min: 0, max: 1)
                return spokePoint(index: i, fraction: f)
            }
            if isFilled,
               let poly = makePolygonShape(
                   points: pts,
                   fill: .solid(color.withOpacity(35)),
                   stroke: nil,
                   name: "RadarFill_\(sIdx)"
               ) {
                elements.append(poly)
            }
            for i in 0..<spokes {
                elements.append(.connector(Connector(
                    from: pts[i], to: pts[(i + 1) % spokes],
                    presetGeometry: "line", stroke: stroke, name: "RadarEdge_\(sIdx)_\(i)"
                )))
                let r = Length.pt(2.8)
                elements.append(.shape(AutoShape(
                    .ellipse,
                    frame: SlideFrame(x: pts[i].x - r, y: pts[i].y - r, width: r * 2, height: r * 2),
                    fill: .solid(color),
                    stroke: StrokeStyle(width: .pt(0.8), color: .scheme(.bg1)),
                    name: "RadarPt_\(sIdx)_\(i)"
                )))
            }
            if chart.showsDataLabels {
                let dLblH = dataLabelFontSize * 1.5
                for i in 0..<min(spokes, ser.values.count) {
                    let text = formatNumber(ser.values[i], format: chart.numberFormat)
                    let dLblW = estimateTextWidth(text, fontSize: dataLabelFontSize) + 6.0
                    elements.append(makeLabel(
                        text,
                        frame: .pt(x: pts[i].x.points - dLblW / 2, y: pts[i].y.points - dLblH - 3, width: dLblW, height: dLblH),
                        fontSize: dataLabelFontSize, bold: false, color: .scheme(.tx1),
                        alignment: .center, wraps: false, name: "RadarLbl_\(sIdx)_\(i)"
                    ))
                }
            }
        }
        return elements
    }

    // MARK: - Scale, Pure-Swift Number Formatting & Color Utilities

    private static func computeVerticalExtents(
        series: [ChartSeries],
        categoryCount: Int,
        isStacked: Bool
    ) -> (minVal: Double, maxVal: Double) {
        var minVal = 0.0
        var maxVal = 0.0

        if isStacked {
            for cIdx in 0..<categoryCount {
                var posSum = 0.0
                var negSum = 0.0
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

    private static func computeAxisScale(minData: Double, maxData: Double, targetTicks: Int = 5) -> AxisScale {
        var lo = minData.isFinite ? min(0.0, minData) : 0.0
        var hi = maxData.isFinite ? max(0.0, maxData) : 0.0
        if abs(hi - lo) < 1e-12 {
            lo = 0.0
            hi = 1.0
        }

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
        let rawCount = ((niceMax - niceMin) / step).rounded()
        let count = clampedInt(rawCount, min: 1, max: 12)

        var ticks: [Double] = []
        ticks.reserveCapacity(count + 1)
        for i in 0...count {
            let val = niceMin + Double(i) * step
            let clean = abs(val) < step * 1e-9 ? 0.0 : val
            ticks.append(clean)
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

    private static func formatNumber(_ raw: Double, format: String) -> String {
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
        var prefix = ""
        for ch in primarySection where currencySymbols.contains(ch) {
            prefix = String(ch)
            break
        }

        let usesGrouping = primarySection.contains(",")
        let decimalPlaces: Int
        if let dotIdx = primarySection.firstIndex(of: ".") {
            let afterDot = primarySection[primarySection.index(after: dotIdx)...]
            decimalPlaces = min(afterDot.prefix(while: { $0 == "0" || $0 == "#" }).count, 8)
        } else {
            decimalPlaces = 0
        }

        let sign = scaled < -1e-12 ? "-" : ""
        let core = formatDecimalPureSwift(
            abs(scaled),
            minFractionDigits: decimalPlaces,
            maxFractionDigits: decimalPlaces,
            grouping: usesGrouping
        )
        let suffix = isPercent ? "%" : ""
        return "\(sign)\(prefix)\(core)\(suffix)"
    }

    private static func formatGeneralNumber(_ value: Double) -> String {
        let clean = abs(value) < 1e-12 ? 0.0 : value
        if clean == clean.rounded(.towardZero), abs(clean) < 1e15 {
            return String(Int64(clean))
        }
        let sign = clean < 0 ? "-" : ""
        let absVal = abs(clean)
        let maxFrac = absVal >= 100 ? 1 : 2
        let core = formatDecimalPureSwift(absVal, minFractionDigits: 0, maxFractionDigits: maxFrac, grouping: false)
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
        let intPart = totalScaled / scaleUInt
        let fracPart = totalScaled % scaleUInt

        var intString = String(intPart)
        if grouping && intString.count > 3 {
            let chars = Array(intString)
            var grouped = ""
            grouped.reserveCapacity(chars.count + chars.count / 3)
            for (idx, ch) in chars.enumerated() {
                if idx > 0 && (chars.count - idx) % 3 == 0 {
                    grouped.append(",")
                }
                grouped.append(ch)
            }
            intString = grouped
        }

        guard maxFractionDigits > 0 else { return intString }

        var fracChars = Array(String(fracPart))
        if fracChars.count < maxFractionDigits {
            fracChars = Array(repeating: Character("0"), count: maxFractionDigits - fracChars.count) + fracChars
        }
        while fracChars.count > minFractionDigits && fracChars.last == "0" {
            fracChars.removeLast()
        }
        if fracChars.isEmpty {
            return intString
        }
        return "\(intString).\(String(fracChars))"
    }

    private static func normalizedPercentChart(_ chart: SlideChart) -> SlideChart {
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
        if copy.numberFormat == "General" {
            copy.numberFormat = "0%"
        }
        return copy
    }

    private static func seriesColor(index: Int, explicit: SlideColor?) -> SlideColor {
        if let explicit { return explicit }
        let base = SlideColor.scheme(accentCycle[index % accentCycle.count])
        let cycle = index / accentCycle.count
        switch cycle {
        case 0: return base
        case 1: return base.shaded(75)
        default: return base.tinted(65)
        }
    }

    private static func pieSliceColor(index: Int, series: ChartSeries, totalSlices: Int) -> SlideColor {
        if let explicit = series.color {
            if totalSlices <= 1 || index == 0 {
                return explicit
            }
            switch index % 5 {
            case 1: return explicit.tinted(70)
            case 2: return explicit.shaded(78)
            case 3: return explicit.tinted(45)
            case 4: return explicit.shaded(58)
            default: return explicit.tinted(85)
            }
        }
        return seriesColor(index: index, explicit: nil)
    }

    private static func gridLineStroke(theme: Theme) -> StrokeStyle {
        StrokeStyle(width: .pt(0.6), color: subtleGridColor(theme: theme))
    }

    private static func axisLineStroke(theme: Theme) -> StrokeStyle {
        StrokeStyle(width: .pt(1.0), color: .scheme(.tx1).withOpacity(40))
    }

    private static func categoryName(at index: Int, in chart: SlideChart) -> String {
        if index < chart.categories.count, !chart.categories[index].isEmpty {
            return chart.categories[index]
        }
        return "\(index + 1)"
    }

    private static func makeLabel(
        _ text: String, frame: SlideFrame, fontSize: Double, bold: Bool,
        color: SlideColor, alignment: TextAlignment, wraps: Bool, name: String
    ) -> SlideElement {
        let style = TextStyle(fontSize: fontSize, isBold: bold ? true : nil, color: color)
        let paragraph = TextParagraph(text, style: style, alignment: alignment, bullet: .none)
        let body = TextBody(paragraphs: [paragraph], insets: .zero, verticalAnchor: .middle, wrapsText: wraps)
        return .textBox(TextBox(body, frame: frame, fill: .none, stroke: nil, name: name))
    }

    private static func makeRotatedAxisTitle(
        _ text: String, frame: SlideFrame, fontSize: Double, direction: TextDirection, name: String
    ) -> SlideElement {
        let style = TextStyle(fontSize: fontSize, isBold: true, color: .scheme(.tx2))
        let paragraph = TextParagraph(text, style: style, alignment: .center, bullet: .none)
        let body = TextBody(
            paragraphs: [paragraph], insets: .zero, verticalAnchor: .middle,
            wrapsText: false, direction: direction
        )
        return .textBox(TextBox(body, frame: frame, fill: .none, stroke: nil, name: name))
    }

    private static func estimateTextWidth(_ text: String, fontSize: Double) -> Double {
        text.reduce(0.0) { $0 + HeuristicTextMeasurer.characterWidthFactor($1) } * fontSize
    }

    @inline(__always)
    private static func sanitizeValue(_ value: Double) -> Double {
        value.isFinite ? value : 0.0
    }

    @inline(__always)
    private static func clampDouble(_ value: Double, min lower: Double, max upper: Double) -> Double {
        guard value.isFinite else { return lower }
        if lower > upper { return lower }
        return Swift.min(Swift.max(value, lower), upper)
    }
}
