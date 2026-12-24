import Foundation
import SwiftOfficeCore

package enum DrawingMLChartReader {
    static let ignoredPlotChildren: Set<String> = [
        "layout", "catAx", "valAx", "dateAx", "serAx", "spPr", "dTable", "extLst"
    ]

    package static func read(
        _ chartSpaceRoot: SwiftOfficeCore.XMLElement,
        values: ((String) -> [String])? = nil,
        preferReferencedValues: Bool = true,
        markGaps: Bool = false,
        worksheetValues: ((String, String) -> [String]?)? = nil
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

        let blanks = chartEl.firstChild(localName: "dispBlanksAs")?[attribute: "val"] ?? "gap"
        let resolver = ValueResolver(values: values, preferReferenced: preferReferencedValues,
                                     worksheetValues: worksheetValues, markGaps: markGaps && blanks == "gap")
        let titleNode = chartEl.firstChild(localName: "title")
        let inlineTitle = parseChartTitle(titleNode)
        let title: String? = preferReferencedValues
            ? (resolver.referenced(titleNode?.firstChild(localName: "tx"))?.first ?? inlineTitle)
            : (inlineTitle ?? resolver.referenced(titleNode?.firstChild(localName: "tx"))?.first)

        let axisMeta = parseAxisMetadata(plotArea: plotArea, primaryKind: primaryKind)
        let legendPosition = parseLegendPosition(chartEl.firstChild(localName: "legend"))
        let (showsDataLabels, showsPercentLabels) = parseDataLabelFlags(plotCharts: plotCharts)
        let parsedSeries = parseAllPlotSeries(
            plotCharts: plotCharts,
            primaryKind: primaryKind,
            secondaryAxisIDs: axisMeta.secondaryAxisIDs,
            resolver: resolver
        )

        var categories = parsedSeries.categories
        let isXYPrimary = primaryKind == .scatter || primaryKind == .scatterLines || primaryKind == .bubble
        if categories.isEmpty, !isXYPrimary,
           let maxLen = parsedSeries.series.map({ $0.values.count }).max(), maxLen > 0 {
            categories = (1...maxLen).map { "\($0)" }
        }

        var chart = OfficeChart(
            primaryKind,
            title: title,
            categories: categories,
            series: parsedSeries.series,
            legendPosition: legendPosition,
            showsDataLabels: showsDataLabels,
            numberFormat: ownNumberFormat(of: plotArea, kind: primaryKind) ?? parsedSeries.numberFormat,
            categoryAxisTitle: axisMeta.catAxisTitle,
            valueAxisTitle: axisMeta.valAxisTitle,
            secondaryValueAxisTitle: axisMeta.secondaryValAxisTitle,
            showsPercentDataLabels: showsPercentLabels,
            primaryAxisCrosses: axisMeta.primaryCrosses,
            primaryAxisCrossesAt: axisMeta.primaryCrossesAt,
            secondaryAxisCrosses: axisMeta.secondaryCrosses,
            secondaryAxisCrossesAt: axisMeta.secondaryCrossesAt,
            reversesCategories: axisMeta.reversesCategories
        )
        chart.axes = axisMeta.layout
        return chart
    }

    /// The number format that the value axis has instead of that of its data.
    private static func ownNumberFormat(of plotArea: SwiftOfficeCore.XMLElement, kind: ChartKind) -> String? {
        let percent: Set<ChartKind> = [.columnPercentStacked, .barPercentStacked, .linePercentStacked, .areaPercentStacked]
        guard !percent.contains(kind) else { return nil }
        let axes = plotArea.children(localName: "valAx")
        let isXY = kind == .scatter || kind == .scatterLines || kind == .bubble
        let format = (isXY ? axes.dropFirst().first : axes.first)?.firstChild(localName: "numFmt")
        guard let format, parseOptionalBool(format[attribute: "sourceLinked"]) != true,
              let code = nonEmpty(format[attribute: "formatCode"]), code != "General" else { return nil }
        return code
    }

    struct ValueResolver {
        let values: ((String) -> [String])?
        let preferReferenced: Bool
        let worksheetValues: ((String, String) -> [String]?)?
        let markGaps: Bool

        func referenced(_ container: SwiftOfficeCore.XMLElement?) -> [String]? {
            guard let container, let reference = container.firstChild(localName: "strRef")
                    ?? container.firstChild(localName: "numRef"),
                  let formula = reference.firstChild(localName: "f")?.textContent else { return nil }
            if let worksheetValues { return worksheetValues(formula, container.localName) }
            guard let values else { return nil }
            let entries = values(formula)
            return entries.isEmpty ? nil : entries
        }

        func resolvePoints(_ container: SwiftOfficeCore.XMLElement?, cached: [String]) -> [String] {
            if preferReferenced {
                return referenced(container) ?? cached
            }
            return cached.isEmpty ? (referenced(container) ?? []) : cached
        }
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

    private static func labels(of axis: SwiftOfficeCore.XMLElement?) -> ChartAxisLayout.Labels {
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
        // On a date axis this is a day, not the number of a category.
        if category?.localName != "dateAx" { meta.layout.valueAxisCrossesAt = crossing.crossesAt }
    }

    private static func parseAxisMetadata(
        plotArea: SwiftOfficeCore.XMLElement,
        primaryKind: ChartKind
    ) -> AxisMetadata {
        let valAxes = plotArea.children(localName: "valAx")
        let isXYPrimary = primaryKind == .scatter || primaryKind == .scatterLines || primaryKind == .bubble
        if isXYPrimary {
            return parseXYAxisMetadata(valAxes: valAxes)
        }

        var meta = AxisMetadata()
        let catAxes = plotArea.children(localName: "catAx") + plotArea.children(localName: "dateAx")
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
        meta.layout.reversesSecondaryValues = isReversed(valAxes.dropFirst().first)
        meta.layout.secondaryValueLabels = labels(of: valAxes.dropFirst().first)
        return meta
    }

    private static func parseXYAxisMetadata(valAxes: [SwiftOfficeCore.XMLElement]) -> AxisMetadata {
        var meta = AxisMetadata()
        meta.catAxisTitle = valAxes.first.flatMap { parseChartTitle($0.firstChild(localName: "title")) }
        meta.valAxisTitle = valAxes.dropFirst().first.flatMap { parseChartTitle($0.firstChild(localName: "title")) }
        let xCross = parseAxisCrossing(from: valAxes.first)
        meta.primaryCrosses = xCross.crosses
        meta.primaryCrossesAt = xCross.crossesAt
        applyLayout(category: valAxes.first, value: valAxes.dropFirst().first, into: &meta)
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

    private static func parseDataLabelFlags(
        plotCharts: [SwiftOfficeCore.XMLElement]
    ) -> (showsValues: Bool, showsPercent: Bool) {
        var (showsDataLabels, showsPercentLabels) = (false, false)
        for chartNode in plotCharts {
            guard let dLbls = chartNode.firstChild(localName: "dLbls") else { continue }
            let showVal = parseOptionalBool(dLbls.firstChild(localName: "showVal")?.attribute(localName: "val")) == true
            let showPct = parseOptionalBool(dLbls.firstChild(localName: "showPercent")?.attribute(localName: "val")) == true
            let showOther = ["showCatName", "showSerName", "showBubbleSize"].contains {
                parseOptionalBool(dLbls.firstChild(localName: $0)?.attribute(localName: "val")) == true
            }
            if showVal || showPct || showOther { showsDataLabels = true }
            if showPct { showsPercentLabels = true }
        }
        return (showsDataLabels, showsPercentLabels)
    }

}

// MARK: - Series and XML Cache Helpers

extension DrawingMLChartReader {
    static func parseAllPlotSeries(
        plotCharts: [SwiftOfficeCore.XMLElement],
        primaryKind: ChartKind,
        secondaryAxisIDs: Set<String>,
        resolver: ValueResolver
    ) -> (categories: [String], series: [ChartSeries], numberFormat: String) {
        var categories: [String] = []
        var series: [ChartSeries] = []
        var numberFormat = "General"

        for (pIdx, chartNode) in plotCharts.enumerated() {
            let nodeKind = parseChartKind(chartNode) ?? primaryKind
            let seriesKindOverride: ChartKind? = (pIdx > 0 && nodeKind != primaryKind) ? nodeKind : nil
            let nodeAxIDs = Set(chartNode.children(localName: "axId").compactMap { nonEmpty($0.attribute(localName: "val")) })
            let usesSecondary = !secondaryAxisIDs.isDisjoint(with: nodeAxIDs)
            let isVaried = parseOptionalBool(chartNode.firstChild(localName: "varyColors")?.attribute(localName: "val")) == true
            let isXY = chartNode.localName == "scatterChart" || chartNode.localName == "bubbleChart"

            for serEl in chartNode.children(localName: "ser") {
                let nameNode = serEl.firstChild(localName: "tx")
                let inlineName = parseChartSeriesName(nameNode)
                let serName = (resolver.preferReferenced
                    ? (resolver.referenced(nameNode)?.first ?? inlineName)
                    : (inlineName ?? resolver.referenced(nameNode)?.first)) ?? ""
                let spPr = serEl.firstChild(localName: "spPr")
                let serColor = spPr?.firstChild(localName: "solidFill").flatMap(DrawingMLColorReader.read)
                    ?? spPr?.firstChild(localName: "ln")?.firstChild(localName: "solidFill").flatMap(DrawingMLColorReader.read)

                if isXY {
                    let xy = parseXYSeries(
                        serEl: serEl, serName: serName, serColor: serColor,
                        seriesKindOverride: seriesKindOverride, usesSecondary: usesSecondary,
                        resolver: resolver, categories: &categories, numberFormat: &numberFormat
                    )
                    series.append(xy)
                } else {
                    if categories.isEmpty, let catEl = serEl.firstChild(localName: "cat") {
                        categories = resolver.resolvePoints(catEl, cached: parseChartStringPoints(catEl))
                    }
                    let valueNode = serEl.firstChild(localName: "val")
                    let cache = valueNode?.firstChild(localName: "numRef")?.firstChild(localName: "numCache")
                        ?? valueNode?.firstChild(localName: "numLit")
                    if let fmt = nonEmptyElementText(cache?.firstChild(localName: "formatCode")),
                       !usesSecondary, numberFormat == "General" {
                        numberFormat = fmt
                    }
                    let points = resolver.resolvePoints(valueNode, cached: extractCachedStringPoints(from: cache))
                    var item = ChartSeries(
                        name: serName,
                        values: points.map { Double($0) ?? 0 },
                        color: serColor,
                        seriesKind: seriesKindOverride,
                        usesSecondaryAxis: usesSecondary
                    )
                    item.looks = ChartPointLooks(series: serEl, color: serColor, isVaried: isVaried)
                    if resolver.markGaps { item.gaps = Set(points.indices.filter { points[$0].isEmpty }) }
                    series.append(item)
                }
            }
        }
        return (categories, series, numberFormat)
    }

    private static func parseXYSeries(
        serEl: SwiftOfficeCore.XMLElement,
        serName: String,
        serColor: OfficeColor?,
        seriesKindOverride: ChartKind?,
        usesSecondary: Bool,
        resolver: ValueResolver,
        categories: inout [String],
        numberFormat: inout String
    ) -> ChartSeries {
        let xNode = serEl.firstChild(localName: "xVal")
        let yNode = serEl.firstChild(localName: "yVal")
        let bNode = serEl.firstChild(localName: "bubbleSize")

        let xPts = resolver.resolvePoints(xNode, cached: parseChartStringPoints(xNode))
        let yCache = yNode?.firstChild(localName: "numRef")?.firstChild(localName: "numCache")
            ?? yNode?.firstChild(localName: "numLit")
        let yPts = resolver.resolvePoints(yNode, cached: extractCachedStringPoints(from: yCache))
        let bPts = resolver.resolvePoints(bNode, cached: parseChartStringPoints(bNode))

        if let fmt = nonEmptyElementText(yCache?.firstChild(localName: "formatCode")), numberFormat == "General" {
            numberFormat = fmt
        }
        let numericX = xPts.compactMap { value in
            resolver.markGaps && value.isEmpty ? 0 : Double(value.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let xVals: [Double]?
        if !xPts.isEmpty && numericX.count == xPts.count {
            xVals = numericX
        } else {
            if categories.isEmpty && !xPts.isEmpty { categories = xPts }
            xVals = nil
        }
        var item = ChartSeries(
            name: serName,
            values: yPts.map { Double($0) ?? 0 },
            xValues: xVals,
            bubbleSizes: bPts.isEmpty ? nil : bPts.map { Double($0) ?? 0 },
            color: serColor,
            seriesKind: seriesKindOverride,
            usesSecondaryAxis: usesSecondary
        )
        if resolver.markGaps {
            for values in [xPts, yPts, bPts] {
                item.gaps.formUnion(values.indices.filter { values[$0].isEmpty })
            }
        }
        return item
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
            let pts = extractCachedStringPoints(from: strRef.firstChild(localName: "strCache"))
            return nonEmpty(pts.joined(separator: " "))
        }
        return nonEmptyElementText(txEl.firstChild(localName: "v"))
    }

    private static func parseChartSeriesName(_ txEl: SwiftOfficeCore.XMLElement?) -> String? {
        guard let txEl else { return nil }
        if let v = nonEmptyElementText(txEl.firstChild(localName: "v")) { return v }
        if let strRef = txEl.firstChild(localName: "strRef") {
            return extractCachedStringPoints(from: strRef.firstChild(localName: "strCache")).first
        }
        return nil
    }

    static func parseChartStringPoints(_ catEl: SwiftOfficeCore.XMLElement?) -> [String] {
        guard let catEl else { return [] }
        if let strCache = catEl.firstChild(localName: "strRef")?.firstChild(localName: "strCache")
            ?? catEl.firstChild(localName: "strLit") {
            return extractCachedStringPoints(from: strCache)
        }
        if let numCache = catEl.firstChild(localName: "numRef")?.firstChild(localName: "numCache")
            ?? catEl.firstChild(localName: "numLit") {
            return extractCachedStringPoints(from: numCache)
        }
        // Categories in several levels. The first level is the one next to the axis.
        if let cache = catEl.firstChild(localName: "multiLvlStrRef")?.firstChild(localName: "multiLvlStrCache"),
           var level = cache.firstChild(localName: "lvl") {
            if let count = cache.firstChild(localName: "ptCount") { level.append(count) }
            return extractCachedStringPoints(from: level)
        }
        return []
    }

    private static func extractCachedStringPoints(from cacheEl: SwiftOfficeCore.XMLElement?) -> [String] {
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
