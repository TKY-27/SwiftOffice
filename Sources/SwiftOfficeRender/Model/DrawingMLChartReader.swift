import Foundation
import SwiftOfficeCore

package enum DrawingMLChartReader {
    package static func read(
        _ chartSpaceRoot: SwiftOfficeCore.XMLElement,
        values: ((String) -> [String])? = nil
    ) -> SlideChart? {
        guard let chartEl = chartSpaceRoot.firstChild(localName: "chart"),
              let plotArea = chartEl.firstChild(localName: "plotArea") else {
            return nil
        }

        let ignoredPlotChildren: Set<String> = [
            "layout", "catAx", "valAx", "dateAx", "serAx", "spPr", "dTable", "extLst"
        ]
        let plotCharts = plotArea.elementChildren.filter { !ignoredPlotChildren.contains($0.localName) }
        guard let plotEl = plotCharts.first else {
            return nil
        }

        let kind: ChartKind
        switch plotEl.localName {
        case "barChart", "bar3DChart":
            let dir = plotEl.firstChild(localName: "barDir")?.attribute(localName: "val") ?? "col"
            let grouping = plotEl.firstChild(localName: "grouping")?.attribute(localName: "val") ?? "clustered"
            if dir == "bar" {
                switch grouping {
                case "percentStacked": kind = .barPercentStacked
                case "stacked": kind = .barStacked
                default: kind = .barClustered
                }
            } else {
                switch grouping {
                case "percentStacked": kind = .columnPercentStacked
                case "stacked": kind = .columnStacked
                default: kind = .columnClustered
                }
            }
        case "lineChart", "line3DChart":
            let grouping = plotEl.firstChild(localName: "grouping")?.attribute(localName: "val") ?? "standard"
            switch grouping {
            case "percentStacked": kind = .linePercentStacked
            case "stacked": kind = .lineStacked
            default: kind = .line
            }
        case "areaChart", "area3DChart":
            let grouping = plotEl.firstChild(localName: "grouping")?.attribute(localName: "val") ?? "standard"
            switch grouping {
            case "percentStacked": kind = .areaPercentStacked
            case "stacked": kind = .areaStacked
            default: kind = .area
            }
        case "pieChart", "pie3DChart", "ofPieChart":
            kind = .pie
        case "doughnutChart":
            kind = .doughnut
        case "scatterChart":
            let style = plotEl.firstChild(localName: "scatterStyle")?.attribute(localName: "val") ?? "lineMarker"
            let hasLine = ["line", "lineMarker", "smooth", "smoothMarker"].contains(style)
            kind = hasLine ? .scatterLines : .scatter
        case "bubbleChart":
            kind = .bubble
        case "radarChart":
            let radarStyle = plotEl.firstChild(localName: "radarStyle")?.attribute(localName: "val") ?? "standard"
            kind = radarStyle == "filled" ? .radarFilled : .radar
        default:
            return nil
        }

        func referenced(_ container: SwiftOfficeCore.XMLElement?) -> [String]? {
            guard let values, let reference = container?.firstChild(localName: "strRef")
                ?? container?.firstChild(localName: "numRef"),
                let formula = reference.firstChild(localName: "f")?.textContent else { return nil }
            let entries = values(formula)
            return entries.isEmpty ? nil : entries
        }

        let titleNode = chartEl.firstChild(localName: "title")
        let title = referenced(titleNode?.firstChild(localName: "tx"))?.first ?? parseChartTitle(titleNode)

        let catAxisTitle = (plotArea.firstChild(localName: "catAx") ?? plotArea.firstChild(localName: "dateAx"))
            .flatMap { parseChartTitle($0.firstChild(localName: "title")) }
        let valAxisTitle = plotArea.children(localName: "valAx").last
            .flatMap { parseChartTitle($0.firstChild(localName: "title")) }

        let legendPosition: ChartLegendPosition
        if let legendEl = chartEl.firstChild(localName: "legend") {
            let rawPos = legendEl.firstChild(localName: "legendPos")?.attribute(localName: "val") ?? "b"
            if rawPos == "tr" {
                legendPosition = .right
            } else {
                legendPosition = ChartLegendPosition(rawValue: rawPos) ?? .bottom
            }
        } else {
            legendPosition = .none
        }

        var showsDataLabels = false
        if let dLbls = plotEl.firstChild(localName: "dLbls") {
            let flags = ["showVal", "showPercent", "showCatName", "showSerName", "showBubbleSize"]
            for flag in flags where parseOptionalBool(dLbls.firstChild(localName: flag)?.attribute(localName: "val")) == true {
                showsDataLabels = true
                break
            }
        }

        var categories: [String] = []
        var series: [ChartSeries] = []
        var numberFormat = "General"

        // Support combo charts (e.g. barChart + lineChart) by reading additional plot charts' series too
        for (pIdx, chartNode) in plotCharts.enumerated() {
            let isXY = chartNode.localName == "scatterChart" || chartNode.localName == "bubbleChart"
            for serEl in chartNode.children(localName: "ser") {
                let nameNode = serEl.firstChild(localName: "tx")
                let serName = referenced(nameNode)?.first ?? parseChartSeriesName(nameNode) ?? ""
                let spPr = serEl.firstChild(localName: "spPr")
                let serColor = spPr?.firstChild(localName: "solidFill").flatMap(DrawingMLColorReader.read)
                    ?? spPr?.firstChild(localName: "ln")?.firstChild(localName: "solidFill").flatMap(DrawingMLColorReader.read)

                if isXY {
                    let xNode = serEl.firstChild(localName: "xVal")
                    let yNode = serEl.firstChild(localName: "yVal")
                    let bNode = serEl.firstChild(localName: "bubbleSize")

                    let xPts = referenced(xNode) ?? parseChartStringPoints(xNode)
                    let yCache = yNode?.firstChild(localName: "numRef")?.firstChild(localName: "numCache")
                        ?? yNode?.firstChild(localName: "numLit")
                    let yPts = referenced(yNode) ?? extractCachedStringPoints(from: yCache)
                    let bPts = referenced(bNode) ?? parseChartStringPoints(bNode)

                    if let fmt = nonEmptyElementText(yCache?.firstChild(localName: "formatCode")), numberFormat == "General" {
                        numberFormat = fmt
                    }
                    let numericX = xPts.compactMap(Double.init)
                    let xVals: [Double]?
                    if !xPts.isEmpty && numericX.count == xPts.count {
                        xVals = numericX
                    } else {
                        if categories.isEmpty && !xPts.isEmpty {
                            categories = xPts
                        }
                        xVals = nil
                    }
                    let yVals = yPts.map { Double($0) ?? 0 }
                    let bVals = bPts.isEmpty ? nil : bPts.map { Double($0) ?? 0 }
                    series.append(ChartSeries(
                        name: serName,
                        values: yVals,
                        xValues: xVals,
                        bubbleSizes: bVals,
                        color: serColor
                    ))
                } else {
                    if pIdx == 0, categories.isEmpty, let catEl = serEl.firstChild(localName: "cat") {
                        categories = referenced(catEl) ?? parseChartStringPoints(catEl)
                    }
                    let valueNode = serEl.firstChild(localName: "val")
                    let cache = valueNode?.firstChild(localName: "numRef")?.firstChild(localName: "numCache")
                        ?? valueNode?.firstChild(localName: "numLit")
                    let fmt = nonEmptyElementText(cache?.firstChild(localName: "formatCode"))
                    let points = referenced(valueNode) ?? extractCachedStringPoints(from: cache)
                    let vals = points.map { Double($0) ?? 0 }
                    if let fmt, numberFormat == "General" {
                        numberFormat = fmt
                    }
                    series.append(ChartSeries(name: serName, values: vals, color: serColor))
                }
            }
        }

        if categories.isEmpty, kind != .scatter, kind != .scatterLines, kind != .bubble,
           let maxLen = series.map({ $0.values.count }).max(), maxLen > 0 {
            categories = (1...maxLen).map { "\($0)" }
        }

        return SlideChart(
            kind,
            title: title,
            categories: categories,
            series: series,
            legendPosition: legendPosition,
            showsDataLabels: showsDataLabels,
            numberFormat: numberFormat,
            categoryAxisTitle: catAxisTitle,
            valueAxisTitle: valAxisTitle
        )
    }

    private static func parseChartTitle(_ titleEl: SwiftOfficeCore.XMLElement?) -> String? {
        guard let titleEl, let txEl = titleEl.firstChild(localName: "tx") else { return nil }
        if let rich = txEl.firstChild(localName: "rich") {
            let paras = rich.children(localName: "p").map { p in
                p.elementChildren.compactMap { child -> String? in
                    if child.localName == "r" || child.localName == "fld" {
                        return child.firstChild(localName: "t")?.textContent
                    }
                    if child.localName == "br" {
                        return "\n"
                    }
                    return nil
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
        if let v = nonEmptyElementText(txEl.firstChild(localName: "v")) {
            return v
        }
        if let strRef = txEl.firstChild(localName: "strRef") {
            return extractCachedStringPoints(from: strRef.firstChild(localName: "strCache")).first
        }
        return nil
    }

    private static func parseChartStringPoints(_ catEl: SwiftOfficeCore.XMLElement?) -> [String] {
        guard let catEl else { return [] }
        if let strCache = catEl.firstChild(localName: "strRef")?.firstChild(localName: "strCache")
            ?? catEl.firstChild(localName: "strLit") {
            return extractCachedStringPoints(from: strCache)
        }
        if let numCache = catEl.firstChild(localName: "numRef")?.firstChild(localName: "numCache")
            ?? catEl.firstChild(localName: "numLit") {
            return extractCachedStringPoints(from: numCache)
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
            let idx = pt.attribute(localName: "idx").flatMap(Int.init) ?? fallbackIdx
            if idx < 0 || idx >= maxAllowedPoints {
                continue
            }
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

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func nonEmptyElementText(_ el: SwiftOfficeCore.XMLElement?) -> String? {
        guard let el, !el.children.isEmpty else { return nil }
        return nonEmpty(el.textContent)
    }

    private static func parseOptionalBool(_ raw: String?) -> Bool? {
        guard let raw else { return nil }
        switch raw.lowercased() {
        case "1", "true", "on", "t": return true
        case "0", "false", "off", "f": return false
        default: return nil
        }
    }
}
