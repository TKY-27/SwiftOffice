import Foundation
import SwiftOfficeCore

/// What the cells of a reference in a chart hold now.
package struct ChartCells {
    package var values: [String]
    /// The number format of the first cell with a value.
    package var format: String?
    /// The same as numbers, if all of them are, for an axis that shows them in a format of its own.
    package var numbers: [String]?

    package init(values: [String] = [], format: String? = nil, numbers: [String]? = nil) {
        self.values = values
        self.format = format
        self.numbers = numbers
    }
}

package enum DrawingMLChartReader {
    static let ignoredPlotChildren: Set<String> = [
        "layout", "catAx", "valAx", "dateAx", "serAx", "spPr", "dTable", "extLst"
    ]

    package static func read(
        _ chartSpaceRoot: SwiftOfficeCore.XMLElement,
        values: ((String) -> [String])? = nil,
        preferReferencedValues: Bool = true,
        markGaps: Bool = false,
        worksheetValues: ((String, String) -> ChartCells?)? = nil
    ) -> OfficeChart? {
        guard let chartEl = chartSpaceRoot.firstChild(localName: "chart"),
              let plotArea = chartEl.firstChild(localName: "plotArea") else {
            return nil
        }

        let plotCharts = plotArea.elementChildren.filter { !ignoredPlotChildren.contains($0.localName) }
        guard let firstPlotEl = plotCharts.first,
              let primaryKind = parseChartKind(firstPlotEl) else {
            return nil
        }

        // PowerPoint takes `zero` without the element too, as without its attribute (ECMA-376-1 §21.2.2.42).
        let blanks = chartEl.firstChild(localName: "dispBlanksAs")?[attribute: "val"].flatMap(ChartBlanks.init) ?? .zero
        let resolver = ValueResolver(values: values, preferReferenced: preferReferencedValues,
                                     worksheetValues: worksheetValues, markGaps: markGaps && blanks != .zero)
        let titleNode = chartEl.firstChild(localName: "title")
        let inlineTitle = parseChartTitle(titleNode)
        let title: String? = preferReferencedValues
            ? (resolver.firstReferenced(titleNode?.firstChild(localName: "tx")) ?? inlineTitle)
            : (inlineTitle ?? resolver.firstReferenced(titleNode?.firstChild(localName: "tx")))

        var axisMeta = parseAxisMetadata(plotArea: plotArea, primaryKind: primaryKind)
        axisMeta.layout.blanks = blanks
        axisMeta.layout.uses1904DateSystem = chartSpaceRoot.uses1904DateSystem
        let legendPosition = parseLegendPosition(chartEl.firstChild(localName: "legend"))
        let parsedSeries = parseAllPlotSeries(
            plotCharts: plotCharts,
            primaryKind: primaryKind,
            secondaryAxisIDs: axisMeta.secondaryAxisIDs,
            resolver: resolver
        )

        applySourceFormats(parsedSeries, to: &axisMeta.layout)
        var categories = parsedSeries.categories.values
        if let axis = firstCategoryAxis(in: plotArea, kind: primaryKind) {
            categories = applyNumbers(of: parsedSeries.categories, on: axis, to: &axisMeta.layout) ?? categories
        }
        if categories.isEmpty, !primaryKind.isXY,
           let maxLen = parsedSeries.series.map({ $0.values.count }).max(), maxLen > 0 {
            categories = (1...maxLen).map { "\($0)" }
        }

        var chart = OfficeChart(
            primaryKind,
            title: title,
            categories: categories,
            series: parsedSeries.series,
            legendPosition: legendPosition,
            showsDataLabels: parsedSeries.series.contains { !$0.labels.series.isEmpty },
            numberFormat: ownNumberFormat(of: plotArea, kind: primaryKind) ?? parsedSeries.numberFormat,
            categoryAxisTitle: axisMeta.catAxisTitle,
            valueAxisTitle: axisMeta.valAxisTitle,
            secondaryValueAxisTitle: axisMeta.secondaryValAxisTitle,
            showsPercentDataLabels: parsedSeries.series.contains { $0.labels.series.showsPercent },
            primaryAxisCrosses: axisMeta.primaryCrosses,
            primaryAxisCrossesAt: axisMeta.primaryCrossesAt,
            secondaryAxisCrosses: axisMeta.secondaryCrosses,
            secondaryAxisCrossesAt: axisMeta.secondaryCrossesAt,
            reversesCategories: axisMeta.reversesCategories,
            valueAxisScale: axisMeta.valueScale,
            secondaryValueAxisScale: axisMeta.secondaryValueScale,
            xAxisScale: axisMeta.xScale
        )
        chart.axes = axisMeta.layout
        let valueAxes = valueAxisIndices(in: plotArea, isXY: primaryKind.isXY).compactMap { index in
            if case .element(let axis) = plotArea.children[index] { axis } else { nil }
        }
        chart.look = ChartLook(
            of: chartSpaceRoot, plotArea: plotArea,
            category: primaryKind.isXY ? valueAxes.first : plotArea.elementChildren.first { ["catAx", "dateAx"].contains($0.localName) },
            value: primaryKind.isXY ? valueAxes.dropFirst().first : valueAxes.first
        )
        chart.keepLabelsOfFile()
        return chart
    }

    /// The number format that the value axis has instead of that of its data.
    private static func ownNumberFormat(of plotArea: SwiftOfficeCore.XMLElement, kind: ChartKind) -> String? {
        let percent: Set<ChartKind> = [.columnPercentStacked, .barPercentStacked, .linePercentStacked, .areaPercentStacked]
        guard !percent.contains(kind) else { return nil }
        let axes = valueAxisIndices(in: plotArea, isXY: kind.isXY)
        guard let index = kind.isXY ? axes.dropFirst().first : axes.first,
              case .element(let axis) = plotArea.children[index] else { return nil }
        return ownNumberFormat(of: axis)
    }

    /// The number format of an axis, unless it takes that of its data.
    static func ownNumberFormat(of axis: SwiftOfficeCore.XMLElement?) -> String? {
        guard let format = axis?.firstChild(localName: "numFmt"),
              parseOptionalBool(format[attribute: "sourceLinked"]) != true else { return nil }
        return nonEmpty(format[attribute: "formatCode"])
    }

    struct ValueResolver {
        let values: ((String) -> [String])?
        let preferReferenced: Bool
        let worksheetValues: ((String, String) -> ChartCells?)?
        let markGaps: Bool

        private func referenced(_ container: SwiftOfficeCore.XMLElement) -> ChartCells? {
            guard let formula = (container.firstChild(localName: "strRef") ?? container.firstChild(localName: "numRef"))?
                .firstChild(localName: "f")?.textContent else { return nil }
            if let worksheetValues { return worksheetValues(formula, container.localName) }
            let entries = values?(formula) ?? []
            return entries.isEmpty ? nil : ChartCells(values: entries)
        }

        func firstReferenced(_ container: SwiftOfficeCore.XMLElement?) -> String? { container.flatMap(referenced)?.values.first }

        /// Names, categories or values: those of the cells, or the copy that the chart has of them.
        func points(_ container: SwiftOfficeCore.XMLElement?) -> ChartCells {
            guard let container else { return ChartCells() }
            let cache = container.firstChild(localName: "numRef")?.firstChild(localName: "numCache")
                ?? container.firstChild(localName: "numLit")
            let cached = ChartCells(values: container.points)
            var result = preferReferenced || cached.values.isEmpty ? referenced(container) ?? cached : cached
            result.format = result.format ?? nonEmptyElementText(cache?.firstChild(localName: "formatCode"))
            if worksheetValues == nil, cache != nil, result.values.allSatisfy({ $0.isEmpty || number($0) != nil }) {
                result.numbers = result.values
            }
            return result
        }
    }

    static func number(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isFinite ? $0 : nil }
    }

    struct ParsedSeries {
        var categories = ChartCells()
        var series: [ChartSeries] = []
        var numberFormat = "General"
        /// The number format of X values.
        var xFormat: String?
    }

    private struct AxisMetadata {
        var catAxisTitle: String?
        var valAxisTitle: String?
        var secondaryValAxisTitle: String?
        var secondaryAxisIDs: Set<String> = []
        var primaryCrosses: ChartAxisCrosses = .autoZero
        var primaryCrossesAt: Double?
        var secondaryCrosses: ChartAxisCrosses = .autoZero
        var secondaryCrossesAt: Double?
        var reversesCategories = false
        var layout = ChartAxisLayout()
        var valueScale = ChartAxisScale()
        var secondaryValueScale = ChartAxisScale()
        var xScale = ChartAxisScale()
    }

    private struct ParsedCrossing {
        var crosses: ChartAxisCrosses
        var hasExplicitCrosses: Bool
        var crossesAt: Double?
    }

    private static func parseAxisCrossing(
        from axEl: SwiftOfficeCore.XMLElement?
    ) -> ParsedCrossing {
        guard let axEl else {
            return ParsedCrossing(crosses: .autoZero, hasExplicitCrosses: false, crossesAt: nil)
        }
        var crosses: ChartAxisCrosses = .autoZero
        var hasExplicit = false
        if let raw = axEl.firstChild(localName: "crosses")?.attribute(localName: "val"),
           let parsed = ChartAxisCrosses(rawValue: raw) {
            crosses = parsed
            hasExplicit = true
        }
        var crossesAt: Double?
        if let atStr = axEl.firstChild(localName: "crossesAt")?.attribute(localName: "val"),
           let atVal = Double(atStr.trimmingCharacters(in: .whitespacesAndNewlines)),
           atVal.isFinite {
            crossesAt = atVal
        }
        return ParsedCrossing(crosses: crosses, hasExplicitCrosses: hasExplicit, crossesAt: crossesAt)
    }

    private static func isReversed(_ axis: SwiftOfficeCore.XMLElement?) -> Bool {
        axis?.firstChild(localName: "scaling")?.firstChild(localName: "orientation")?.attribute(localName: "val") == "maxMin"
    }

    static func labels(of axis: SwiftOfficeCore.XMLElement?) -> ChartAxisLayout.Labels {
        let delete = axis?.firstChild(localName: "delete")
        if let delete, parseOptionalBool(delete.attribute(localName: "val")) ?? true { return .deleted }
        return axis?.firstChild(localName: "tickLblPos")?.attribute(localName: "val").flatMap(ChartAxisLayout.Labels.init) ?? .nextTo
    }

    private static func applyLayout(
        category: SwiftOfficeCore.XMLElement?, value: SwiftOfficeCore.XMLElement?, into meta: inout AxisMetadata
    ) {
        meta.reversesCategories = isReversed(category)
        meta.layout.reversesValues = isReversed(value)
        meta.layout.categoryLabels = labels(of: category)
        meta.layout.valueLabels = labels(of: value)
        let crossing = parseAxisCrossing(from: value)
        meta.layout.valueAxisCrosses = crossing.crosses
        meta.layout.valueAxisCrossesAt = crossing.crossesAt
        meta.valueScale = scale(of: value)
        meta.layout.minorGrid = ChartAxisLayout.MinorGrid(value)
    }

    private static func parseAxisMetadata(
        plotArea: SwiftOfficeCore.XMLElement,
        primaryKind: ChartKind
    ) -> AxisMetadata {
        let valAxes = plotArea.children(localName: "valAx")
        if primaryKind.isXY {
            return parseXYAxisMetadata(valAxes: valueAxisIndices(in: plotArea, isXY: true).compactMap { index in
                if case .element(let axis) = plotArea.children[index] { axis } else { nil }
            })
        }

        var meta = AxisMetadata()
        let catAxes = plotArea.elementChildren.filter { ["catAx", "dateAx"].contains($0.localName) }
        meta.catAxisTitle = catAxes.first.flatMap { parseChartTitle($0.firstChild(localName: "title")) }
        meta.valAxisTitle = valAxes.first.flatMap { parseChartTitle($0.firstChild(localName: "title")) }
        for secAx in valAxes.dropFirst() {
            if let axID = nonEmpty(secAx.firstChild(localName: "axId")?.attribute(localName: "val")) {
                meta.secondaryAxisIDs.insert(axID)
            }
            if meta.secondaryValAxisTitle == nil {
                meta.secondaryValAxisTitle = parseChartTitle(secAx.firstChild(localName: "title"))
            }
        }
        applyCartesianAxisCrossings(catAxes: catAxes, valAxes: valAxes, into: &meta)
        applyLayout(category: catAxes.first, value: valAxes.first, into: &meta)
        applySecondary(value: valAxes.dropFirst().first, into: &meta)
        return meta
    }

    private static func applySecondary(value axis: SwiftOfficeCore.XMLElement?, into meta: inout AxisMetadata) {
        meta.layout.reversesSecondaryValues = isReversed(axis)
        meta.layout.secondaryValueLabels = labels(of: axis)
        meta.layout.secondaryFormat = ownNumberFormat(of: axis)
        meta.layout.secondaryMinorGrid = ChartAxisLayout.MinorGrid(axis)
        meta.secondaryValueScale = scale(of: axis)
    }

    private static func parseXYAxisMetadata(valAxes: [SwiftOfficeCore.XMLElement]) -> AxisMetadata {
        var meta = AxisMetadata()
        meta.catAxisTitle = valAxes.first.flatMap { parseChartTitle($0.firstChild(localName: "title")) }
        meta.valAxisTitle = valAxes.dropFirst().first.flatMap { parseChartTitle($0.firstChild(localName: "title")) }
        let xCross = parseAxisCrossing(from: valAxes.first)
        meta.primaryCrosses = xCross.crosses
        meta.primaryCrossesAt = xCross.crossesAt
        applyLayout(category: valAxes.first, value: valAxes.dropFirst().first, into: &meta)
        meta.xScale = scale(of: valAxes.first)
        meta.layout.xMinorGrid = ChartAxisLayout.MinorGrid(valAxes.first)
        meta.layout.categoryFormat = ownNumberFormat(of: valAxes.first)
        if valAxes.count > 3 {
            meta.secondaryAxisIDs = Set(valAxes.dropFirst(2).compactMap(\.axisID))
            meta.secondaryValAxisTitle = parseChartTitle(valAxes[3].firstChild(localName: "title"))
            applySecondary(value: valAxes[3], into: &meta)
            // Without a second X axis to be seen, all series share the first one.
            if labels(of: valAxes[2]) != .deleted {
                meta.layout.secondaryX = ChartAxisLayout.SecondaryX(
                    scale: scale(of: valAxes[2]), isReversed: isReversed(valAxes[2]), labels: labels(of: valAxes[2]),
                    format: ownNumberFormat(of: valAxes[2])
                )
            }
        }
        return meta
    }

    private static func applyCartesianAxisCrossings(
        catAxes: [SwiftOfficeCore.XMLElement],
        valAxes: [SwiftOfficeCore.XMLElement],
        into meta: inout AxisMetadata
    ) {
        let primaryValID = valAxes.first.flatMap { nonEmpty($0.firstChild(localName: "axId")?.attribute(localName: "val")) }

        for catAx in catAxes {
            let crossAxID = nonEmpty(catAx.firstChild(localName: "crossAx")?.attribute(localName: "val"))
            let parsed = parseAxisCrossing(from: catAx)
            if let crossAxID, meta.secondaryAxisIDs.contains(crossAxID) {
                meta.secondaryCrosses = parsed.crosses
                if let at = parsed.crossesAt {
                    meta.secondaryCrossesAt = at
                    // The writer keeps the property that `crossesAt` overrides at the other axis.
                    if !parsed.hasExplicitCrosses { meta.secondaryCrosses = parseAxisCrossing(from: valAxes.dropFirst().first).crosses }
                }
            } else if crossAxID == nil || crossAxID == primaryValID || catAx == catAxes.first {
                meta.primaryCrosses = parsed.crosses
                if let at = parsed.crossesAt { meta.primaryCrossesAt = at }
            }
        }
    }

    private static func parseLegendPosition(_ legendEl: SwiftOfficeCore.XMLElement?) -> ChartLegendPosition {
        guard let legendEl else { return .none }
        let rawPos = legendEl.firstChild(localName: "legendPos")?.attribute(localName: "val") ?? "b"
        if rawPos == "tr" { return .right }
        return ChartLegendPosition(rawValue: rawPos) ?? .bottom
    }

}

// MARK: - Limits, Units and Formats of Axes

extension DrawingMLChartReader {
    /// The value axes in the order of the model: the main one and the second one, or X and Y of both pairs.
    static func valueAxisIndices(in plotArea: SwiftOfficeCore.XMLElement, isXY: Bool) -> [Int] {
        let indices = plotArea.children.indices.filter { index in
            if case .element(let node) = plotArea.children[index] { node.localName == "valAx" } else { false }
        }
        guard isXY else { return indices }
        func axis(_ index: Int) -> SwiftOfficeCore.XMLElement? {
            if case .element(let node) = plotArea.children[index] { node } else { nil }
        }
        func stands(_ index: Int, at sides: String) -> Bool {
            sides.contains(axis(index)?.firstChild(localName: "axPos")?.attribute(localName: "val") ?? "-")
        }
        var result: [Int] = []
        for ids in plotArea.elementChildren.filter({ !ignoredPlotChildren.contains($0.localName) }).map(\.axisIDs) {
            let pair = indices.filter { axis($0)?.axisID.map(ids.contains) == true && !result.contains($0) }
            guard pair.count == 2 else { continue }
            result += stands(pair[0], at: "lr") && stands(pair[1], at: "tb") ? pair.reversed() : pair
        }
        return result + indices.filter { !result.contains($0) }
    }

    private static func number(_ name: String, of node: SwiftOfficeCore.XMLElement?) -> Double? {
        node?.firstChild(localName: name)?.attribute(localName: "val").flatMap(number)
    }

    static func scale(of axis: SwiftOfficeCore.XMLElement?) -> ChartAxisScale {
        let scaling = axis?.firstChild(localName: "scaling")
        return ChartAxisScale(
            minimum: number("min", of: scaling), maximum: number("max", of: scaling), majorUnit: number("majorUnit", of: axis),
            logarithmBase: number("logBase", of: scaling)
        )
    }

    /// Second axes and those of X values show the format of their data, unless they have their own.
    private static func applySourceFormats(_ parsed: ParsedSeries, to layout: inout ChartAxisLayout) {
        func special(_ format: String?) -> String? { format == "General" ? nil : format }
        let second = parsed.series.first(where: \.usesSecondaryAxis)?.labels.sourceFormat, x = special(parsed.xFormat)
        layout.secondaryFormat = layout.secondaryFormat ?? special(second)
        layout.categoryFormat = layout.categoryFormat ?? x
        if layout.secondaryX?.format == nil { layout.secondaryX?.format = x }
    }

    /// The axis of the categories, if it can have dates.
    private static func firstCategoryAxis(in plotArea: SwiftOfficeCore.XMLElement, kind: ChartKind) -> SwiftOfficeCore.XMLElement? {
        guard !kind.isXY else { return nil }
        return plotArea.elementChildren.first { ["catAx", "dateAx"].contains($0.localName) }
    }

    /// Sets the format of categories that are numbers, and makes their axis a date axis if they are dates. Gives the
    /// categories as numbers where the axis needs them.
    private static func applyNumbers(
        of cells: ChartCells, on axis: SwiftOfficeCore.XMLElement, to layout: inout ChartAxisLayout
    ) -> [String]? {
        // On a date axis this is a day, not the number of a category.
        let crossing = layout.valueAxisCrossesAt
        if axis.localName == "dateAx" { layout.valueAxisCrossesAt = nil }
        guard let numbers = cells.numbers, numbers.contains(where: { !$0.isEmpty }) else { return nil }
        let own = ownNumberFormat(of: axis)
        layout.categoryFormat = own ?? cells.format
        // Office looks at the data unless the file says which of the two axes it is.
        let isAutomatic = axis.firstChild(localName: "auto").map { parseOptionalBool($0.attribute(localName: "val")) ?? true } ?? true
        let isDateAxis = axis.localName == "dateAx"
        let hasDates = isAutomatic ? SpreadsheetFormat.isDate(cells.format) || isDateAxis && SpreadsheetFormat.isDate(own) : isDateAxis
        guard hasDates, numbers.allSatisfy({ $0.isEmpty || (0..<2_958_466).contains(Double($0) ?? -1) }) else {
            return own == nil ? nil : numbers
        }
        func unit(_ name: String) -> ChartDateAxis.Unit? {
            axis.firstChild(localName: name).map { ChartDateAxis.Unit(rawValue: $0.attribute(localName: "val") ?? "days") ?? .days }
        }
        let scaling = scale(of: axis)
        layout.dates = ChartDateAxis(
            base: unit("baseTimeUnit"),
            major: scaling.majorUnit.map {
                ChartDateAxis.Step(count: clampedInt($0, min: 1, max: 1_000_000), unit: unit("majorTimeUnit") ?? .days)
            },
            minimum: scaling.minimum, maximum: scaling.maximum
        )
        layout.valueAxisCrossesAt = crossing
        return numbers
    }
}

// MARK: - Series and XML Cache Helpers

extension DrawingMLChartReader {
    static func parseAllPlotSeries(
        plotCharts: [SwiftOfficeCore.XMLElement],
        primaryKind: ChartKind,
        secondaryAxisIDs: Set<String>,
        resolver: ValueResolver
    ) -> ParsedSeries {
        var result = ParsedSeries()
        for (pIdx, chartNode) in plotCharts.enumerated() {
            let nodeKind = parseChartKind(chartNode) ?? primaryKind
            let seriesKindOverride: ChartKind? = (pIdx > 0 && nodeKind != primaryKind) ? nodeKind : nil
            let usesSecondary = !secondaryAxisIDs.isDisjoint(with: chartNode.axisIDs)
            let isVaried = parseOptionalBool(chartNode.firstChild(localName: "varyColors")?.attribute(localName: "val")) == true
            let isXY = chartNode.localName == "scatterChart" || chartNode.localName == "bubbleChart"

            for serEl in chartNode.children(localName: "ser") {
                let nameNode = serEl.firstChild(localName: "tx")
                let inlineName = parseChartSeriesName(nameNode)
                let serName = (resolver.preferReferenced
                    ? (resolver.firstReferenced(nameNode) ?? inlineName)
                    : (inlineName ?? resolver.firstReferenced(nameNode))) ?? ""
                let spPr = serEl.firstChild(localName: "spPr")
                let serColor = spPr?.firstChild(localName: "solidFill").flatMap(DrawingMLColorReader.read)
                    ?? spPr?.firstChild(localName: "ln")?.firstChild(localName: "solidFill").flatMap(DrawingMLColorReader.read)

                if !isXY, result.categories.values.isEmpty { result.categories = resolver.points(serEl.firstChild(localName: "cat")) }
                let points = resolver.points(serEl.firstChild(localName: isXY ? "yVal" : "val"))
                if let format = points.format, !usesSecondary, result.numberFormat == "General" { result.numberFormat = format }
                // Also a value such as `#N/A` is none.
                let numbers = points.values.map(number)
                var item = ChartSeries(
                    name: serName, values: numbers.map { $0 ?? 0 }, color: serColor, seriesKind: seriesKindOverride,
                    usesSecondaryAxis: usesSecondary, blankPoints: Set(numbers.indices.filter { numbers[$0] == nil })
                )
                if isXY { readXValuesAndSizes(of: serEl, resolver: resolver, into: &item, result: &result) }
                item.looks = ChartPointLooks(series: serEl, color: serColor, isVaried: isVaried && !isXY, kind: nodeKind)
                item.labels = ChartPointLabels(series: serEl, plot: chartNode, sourceFormat: points.format)
                result.series.append(item)
            }
        }
        return result
    }

    private static func readXValuesAndSizes(
        of serEl: SwiftOfficeCore.XMLElement, resolver: ValueResolver, into item: inout ChartSeries, result: inout ParsedSeries
    ) {
        let xPoints = resolver.points(serEl.firstChild(localName: "xVal"))
        let sizes = resolver.points(serEl.firstChild(localName: "bubbleSize")).values
        result.xFormat = result.xFormat ?? xPoints.format
        // A missing X value does not matter where there is no Y value either.
        let numericX = xPoints.values.indices.compactMap { index in
            xPoints.values[index].isEmpty && (resolver.markGaps || item.blankPoints.contains(index)) ? 0 : number(xPoints.values[index])
        }
        if !xPoints.values.isEmpty, numericX.count == xPoints.values.count {
            item.xValues = numericX
        } else if result.categories.values.isEmpty {
            result.categories.values = xPoints.values
        }
        if !sizes.isEmpty { item.bubbleSizes = sizes.map { max(0, number($0) ?? 0) } }
        guard resolver.markGaps else { return }
        for values in [xPoints.values, sizes] {
            item.blankPoints.formUnion(values.indices.filter { values[$0].isEmpty && item.values.indices.contains($0) })
        }
    }

    static func parseChartKind(_ plotEl: SwiftOfficeCore.XMLElement) -> ChartKind? {
        switch plotEl.localName {
        case "barChart", "bar3DChart":
            return parseBarChartKind(plotEl)
        case "lineChart", "line3DChart":
            return parseGroupedKind(plotEl, standard: .line, stacked: .lineStacked, percent: .linePercentStacked)
        case "areaChart", "area3DChart":
            return parseGroupedKind(plotEl, standard: .area, stacked: .areaStacked, percent: .areaPercentStacked)
        case "pieChart", "pie3DChart", "ofPieChart":
            return .pie
        case "doughnutChart":
            return .doughnut
        case "scatterChart":
            let style = plotEl.firstChild(localName: "scatterStyle")?.attribute(localName: "val") ?? "lineMarker"
            return ["line", "lineMarker", "smooth", "smoothMarker"].contains(style) ? .scatterLines : .scatter
        case "bubbleChart":
            return .bubble
        case "radarChart":
            return (plotEl.firstChild(localName: "radarStyle")?.attribute(localName: "val") == "filled")
                ? .radarFilled : .radar
        default:
            return nil
        }
    }

    private static func parseBarChartKind(_ plotEl: SwiftOfficeCore.XMLElement) -> ChartKind {
        let isBar = (plotEl.firstChild(localName: "barDir")?.attribute(localName: "val") == "bar")
        if isBar {
            return parseGroupedKind(plotEl, standard: .barClustered, stacked: .barStacked, percent: .barPercentStacked)
        }
        return parseGroupedKind(plotEl, standard: .columnClustered, stacked: .columnStacked, percent: .columnPercentStacked)
    }

    private static func parseGroupedKind(
        _ plotEl: SwiftOfficeCore.XMLElement,
        standard: ChartKind,
        stacked: ChartKind,
        percent: ChartKind
    ) -> ChartKind {
        switch plotEl.firstChild(localName: "grouping")?.attribute(localName: "val") ?? "" {
        case "percentStacked": return percent
        case "stacked": return stacked
        default: return standard
        }
    }

    static func parseChartTitle(_ titleEl: SwiftOfficeCore.XMLElement?) -> String? {
        guard let titleEl, let txEl = titleEl.firstChild(localName: "tx") else { return nil }
        if let rich = txEl.firstChild(localName: "rich") {
            let paras = rich.children(localName: "p").map { p in
                p.elementChildren.compactMap { child -> String? in
                    if child.localName == "r" || child.localName == "fld" {
                        return child.firstChild(localName: "t")?.textContent
                    }
                    return child.localName == "br" ? "\n" : nil
                }.joined()
            }
            return nonEmpty(paras.joined(separator: "\n"))
        }
        if let strRef = txEl.firstChild(localName: "strRef") {
            let pts = cachedPoints(strRef.firstChild(localName: "strCache"))
            return nonEmpty(pts.joined(separator: " "))
        }
        return nonEmptyElementText(txEl.firstChild(localName: "v"))
    }

    private static func parseChartSeriesName(_ txEl: SwiftOfficeCore.XMLElement?) -> String? {
        guard let txEl else { return nil }
        if let v = nonEmptyElementText(txEl.firstChild(localName: "v")) { return v }
        if let strRef = txEl.firstChild(localName: "strRef") {
            return cachedPoints(strRef.firstChild(localName: "strCache")).first
        }
        return nil
    }

    static func parseChartStringPoints(_ catEl: SwiftOfficeCore.XMLElement?) -> [String] {
        guard let catEl else { return [] }
        if let strCache = catEl.firstChild(localName: "strRef")?.firstChild(localName: "strCache")
            ?? catEl.firstChild(localName: "strLit") {
            return cachedPoints(strCache)
        }
        if let numCache = catEl.firstChild(localName: "numRef")?.firstChild(localName: "numCache")
            ?? catEl.firstChild(localName: "numLit") {
            return cachedPoints(numCache)
        }
        // Categories in several levels. The first level is the one next to the axis.
        if let cache = catEl.firstChild(localName: "multiLvlStrRef")?.firstChild(localName: "multiLvlStrCache"),
           var level = cache.firstChild(localName: "lvl") {
            if let count = cache.firstChild(localName: "ptCount") { level.append(count) }
            return cachedPoints(level)
        }
        return []
    }

    static func cachedPoints(_ cacheEl: SwiftOfficeCore.XMLElement?) -> [String] {
        guard let cacheEl else { return [] }
        let ptEls = cacheEl.children(localName: "pt")
        guard !ptEls.isEmpty else { return [] }
        let maxAllowedPoints = min(max(ptEls.count, 1) * 16, 100_000)
        let rawDeclaredCount = cacheEl.firstChild(localName: "ptCount")?
            .attribute(localName: "val")
            .flatMap(Int.init) ?? 0
        let declaredCount = min(max(rawDeclaredCount, 0), maxAllowedPoints)

        var indexed: [(Int, String)] = []
        var maxIdx = -1
        for (fallbackIdx, pt) in ptEls.enumerated() {
            let idx = pt.attribute(localName: "idx").flatMap(Int64.init).map(Int.init(clamping:)) ?? fallbackIdx
            if idx < 0 || idx >= maxAllowedPoints { continue }
            let val = pt.firstChild(localName: "v")?.textContent ?? ""
            indexed.append((idx, val))
            if idx > maxIdx { maxIdx = idx }
        }
        let count = min(max(declaredCount, maxIdx + 1), maxAllowedPoints)
        guard count > 0 else { return [] }
        var result = Array(repeating: "", count: count)
        for (idx, val) in indexed where idx >= 0 && idx < count {
            result[idx] = val
        }
        return result
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func nonEmptyElementText(_ el: SwiftOfficeCore.XMLElement?) -> String? {
        guard let el, !el.children.isEmpty else { return nil }
        return nonEmpty(el.textContent)
    }

    static func parseOptionalBool(_ raw: String?) -> Bool? {
        guard let raw else { return nil }
        switch raw.lowercased() {
        case "1", "true", "on", "t": return true
        case "0", "false", "off", "f": return false
        default: return nil
        }
    }
}
