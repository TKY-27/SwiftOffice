import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftXLSX

private typealias Element = SwiftOfficeCore.XMLElement

enum ODFChartCodec {
    private static let kinds: [String: [ChartKind]] = [
        "bar": [.columnClustered, .columnStacked, .columnPercentStacked, .barClustered, .barStacked, .barPercentStacked],
        "line": [.line, .lineStacked, .linePercentStacked],
        "area": [.area, .areaStacked, .areaPercentStacked],
        "circle": [.pie], "ring": [.doughnut], "radar": [.radar], "filled-radar": [.radarFilled],
        "scatter": [.scatter, .scatterLines]
    ]
    private static let legends: [ChartLegendPosition: String] = [.top: "top", .bottom: "bottom", .left: "start", .right: "end"]

    static func chartClass(_ kind: ChartKind) -> String? {
        kinds.first { $0.value.contains(kind) }.map { "chart:" + $0.key }
    }

    private static func style(_ name: String, _ props: [String: String], color: String? = nil) -> Element {
        var nodes = [Element(odfName: "style:chart-properties", props)]
        if let color {
            nodes.append(Element(odfName: "style:graphic-properties", [
                "draw:fill": "solid", "draw:fill-color": color, "svg:stroke-color": color
            ]))
        }
        return Element(odfName: "style:style", ["style:name": name, "style:family": "chart"], elements: nodes)
    }

    private static func title(_ text: String?) -> [Element] {
        guard let text else { return [] }
        return [Element(odfName: "chart:title", [:], elements: [.odfText("text:p", [:], text)])]
    }

    private static func address(_ column: Int, count: Int) -> String {
        let letter = CellAddress.columnName(for: column)
        return "local-table.$\(letter)$2:.$\(letter)$\(max(2, count + 1))"
    }

    private static func crossing(_ mode: ChartAxisCrosses, _ value: Double?) -> String? {
        if let value, value.isFinite { return String(value) }
        return mode == .min ? "start" : mode == .max ? "end" : nil
    }

    static func document(_ chart: OfficeChart, kind: String, width: Double, height: Double,
                         theme: Theme, report: ConversionIssues?) -> SwiftOfficeCore.XMLDocument {
        var properties = ["chart:series-source": "columns"]
        if [.barClustered, .barStacked, .barPercentStacked].contains(chart.kind) { properties["chart:vertical"] = "true" }
        if chart.kind.rawValue.hasSuffix("Stacked") { properties["chart:stacked"] = "true" }
        if chart.kind.rawValue.hasSuffix("PercentStacked") { properties["chart:percentage"] = "true" }
        if kind == "chart:scatter" { properties["chart:lines"] = String(chart.kind == .scatterLines) }
        var styles = [style("plot", properties)]
        var numberStyle: String?
        if chart.numberFormat != "General" {
            if let formats = ODFNumberFormats.dataStyles(for: chart.numberFormat, name: "values") {
                numberStyle = "values"
                styles += formats
            } else { report?.formatting("Custom chart number formats") }
        }
        var children = title(chart.title)
        if let position = legends[chart.legendPosition] {
            children.append(Element(odfName: "chart:legend", ["chart:legend-position": position]))
        }
        var plot: [Element] = []
        func axis(_ name: String, _ dimension: String, _ text: String?, _ scale: ChartAxisScale) {
            var props = ["chart:display-label": "true"]
            for (key, number) in [("minimum", scale.minimum), ("maximum", scale.maximum), ("interval-major", scale.majorUnit)] {
                if let number, number.isFinite { props["chart:" + key] = String(number) }
            }
            if let base = scale.logarithmBase {
                props["chart:logarithmic"] = "true"
                if base != 10 { report?.formatting("Logarithm bases other than ten") }
            }
            if name == "primary-x" { props["chart:axis-position"] = crossing(chart.primaryAxisCrosses, chart.primaryAxisCrossesAt) }
            if name == "secondary-x" { props["chart:axis-position"] = crossing(chart.secondaryAxisCrosses, chart.secondaryAxisCrossesAt) }
            var items = title(text)
            if name == "primary-x" {
                if chart.reversesCategories { props["chart:reverse-direction"] = "true" }
                if !chart.categories.isEmpty {
                    items.append(Element(odfName: "chart:categories", [
                        "table:cell-range-address": address(1, count: chart.categories.count)
                    ]))
                }
            }
            let grid = dimension == "x" ? chart.look.categoryGrid : chart.look.valueGrid
            if name.hasPrefix("primary"), let grid, chart.kind != .pie, chart.kind != .doughnut {
                let id = name + "-grid"
                let stroke = ["draw:stroke": "solid", "svg:stroke-width": ODFXML.formatPoints(grid.width.points),
                              "svg:stroke-color": theme.resolveColor(grid.color)?.hexDescription ?? "#000000"]
                if grid.dash != .solid { report?.formatting("Dashed chart gridlines") }
                styles.append(Element(odfName: "style:style", ["style:name": id, "style:family": "chart"],
                                      elements: [Element(odfName: "style:graphic-properties", stroke)]))
                items.append(Element(odfName: "chart:grid", ["chart:class": "major", "chart:style-name": id]))
            }
            var axisStyle = style(name, props)
            if dimension == "y" { axisStyle[attribute: "style:data-style-name"] = numberStyle }
            styles.append(axisStyle)
            plot.append(Element(odfName: "chart:axis", [
                "chart:dimension": dimension, "chart:name": name, "chart:style-name": name
            ], elements: items))
        }
        axis("primary-x", "x", chart.categoryAxisTitle, chart.xAxisScale)
        axis("primary-y", "y", chart.valueAxisTitle, chart.valueAxisScale)
        if chart.series.contains(where: \.usesSecondaryAxis) {
            if chart.secondaryAxisCrosses != .autoZero || chart.secondaryAxisCrossesAt != nil {
                axis("secondary-x", "x", nil, chart.xAxisScale)
            }
            axis("secondary-y", "y", chart.secondaryValueAxisTitle, chart.secondaryValueAxisScale)
        }
        let data = seriesTable(chart, kind: kind, theme: theme, numberStyle: numberStyle, styles: &styles, plot: &plot)
        children.append(Element(odfName: "chart:plot-area", ["chart:style-name": "plot"], elements: plot))
        children.append(data)
        let attrs = ["chart:class": kind, "svg:width": ODFXML.formatPoints(width), "svg:height": ODFXML.formatPoints(height),
                     "xlink:href": ".", "xlink:type": "simple"]
        let object = Element(odfName: "chart:chart", attrs, elements: children)
        var namespaces = ODFNamespaces.contentRootAttributes()
        namespaces["xmlns:chart"] = "urn:oasis:names:tc:opendocument:xmlns:chart:1.0"
        return SwiftOfficeCore.XMLDocument(root: Element(odfName: "office:document-content", namespaces, elements: [
            Element(odfName: "office:automatic-styles", [:], elements: styles),
            Element(odfName: "office:body", [:], elements: [Element(odfName: "office:chart", [:], elements: [object])])
        ]))
    }

    private static func seriesTable(_ chart: OfficeChart, kind: String, theme: Theme, numberStyle: String?,
                                    styles: inout [Element], plot: inout [Element]) -> Element {
        var colors: Set<String> = []
        var columns: [[Element]] = [[stringCell("")] + chart.categories.map(stringCell)]
        for (index, series) in chart.series.enumerated() {
            let name = "series\(index)"
            let label = chart.showsDataLabels ? (chart.showsPercentDataLabels ? "value-and-percentage" : "value") : "percentage"
            var props = chart.showsDataLabels || chart.showsPercentDataLabels ? ["chart:data-label-number": label] : [:]
            if let variant = series.seriesKind, variant != chart.kind {
                props["chart:stacked"] = String(variant.rawValue.hasSuffix("Stacked"))
                props["chart:percentage"] = String(variant.rawValue.hasSuffix("PercentStacked"))
            }
            var seriesStyle = style(name, props, color: series.color.flatMap { theme.resolveColor($0)?.hexDescription })
            seriesStyle[attribute: "style:data-style-name"] = numberStyle
            styles.append(seriesStyle)
            var domains: [Element] = []
            if let x = series.xValues, !x.isEmpty {
                columns.append([stringCell("X")] + x.map(numberCell))
                domains.append(Element(odfName: "chart:domain", ["table:cell-range-address": address(columns.count, count: x.count)]))
            }
            let values = series.values.enumerated().map { index, value in
                series.blankPoints.contains(index) ? Element(odfName: "table:table-cell", [:]) : numberCell(value)
            }
            columns.append([stringCell(series.name)] + values)
            var attrs = [
                "chart:style-name": name, "chart:class": series.seriesKind.flatMap(chartClass) ?? kind,
                "chart:attached-axis": series.usesSecondaryAxis ? "secondary-y" : "primary-y",
                "chart:label-cell-address": "local-table.$\(CellAddress.columnName(for: columns.count))$1"
            ]
            if !values.isEmpty { attrs["chart:values-cell-range-address"] = address(columns.count, count: values.count) }
            if kind == "chart:circle" || kind == "chart:ring" {
                for point in series.values.indices {
                    guard let color = theme.resolveColor(series.sliceColor(at: point))?.hexDescription else { continue }
                    let key = "point" + color.dropFirst()
                    if colors.insert(key).inserted { styles.append(style(key, [:], color: color)) }
                    domains.append(Element(odfName: "chart:data-point", ["chart:style-name": key]))
                }
            }
            plot.append(Element(odfName: "chart:series", attrs, elements: domains))
        }
        return table(columns)
    }

    private static func numberCell(_ value: Double) -> Element {
        Element(odfName: "table:table-cell", ["office:value-type": "float", "office:value": String(value)])
    }

    private static func stringCell(_ text: String) -> Element {
        Element(odfName: "table:table-cell", ["office:value-type": "string"], elements: [.odfText("text:p", [:], text)])
    }

    private static func table(_ columns: [[Element]]) -> Element {
        let empty = Element(odfName: "table:table-cell", [:])
        func row(_ index: Int) -> Element {
            Element(odfName: "table:table-row", [:], elements: columns.map { $0.indices.contains(index) ? $0[index] : empty })
        }
        let rows = (1..<max(2, columns.map(\.count).max() ?? 1)).map(row)
        return Element(odfName: "table:table", ["table:name": "local-table"], elements: [
            Element(odfName: "table:table-header-columns", [:], elements: [Element(odfName: "table:table-column", [:])]),
            Element(odfName: "table:table-columns", [:], elements: [
                Element(odfName: "table:table-column", ["table:number-columns-repeated": String(max(1, columns.count - 1))])
            ]),
            Element(odfName: "table:table-header-rows", [:], elements: [row(0)]),
            Element(odfName: "table:table-rows", [:], elements: rows)
        ])
    }
}

extension ODFXML {
    static func range(_ raw: String) -> (sheet: String, range: CellRange)? {
        let dot = OpenFormulaConverter.findUnquotedDot(in: raw)
        var name = dot.map { String(raw[..<$0]) } ?? ""
        if name.hasPrefix("$") { name.removeFirst() }
        let cells = dot.map { String(raw[raw.index(after: $0)...]) } ?? raw
        let parts = cells.split(separator: ":", maxSplits: 1)
        guard let first = parts.first, let start = try? CellAddress(String(first)) else { return nil }
        var end = start
        if parts.count == 2 {
            guard let tail = parts[1].split(separator: ".").last, let last = try? CellAddress(String(tail)) else { return nil }
            end = last
        }
        return (OpenFormulaConverter.unquoteSheetToken(name), CellRange(uncheckedStart: start, end: end))
    }
}

extension ODFChartCodec {
    private static func dataTable(_ node: Element, limits: SecurityLimits, budget: inout Int) throws(OfficeError) -> Worksheet? {
        guard let table = node.firstChild(localName: "table") else { return nil }
        try ODFRepeats.check(table, expandTables: true, limits: limits)
        let reader = ODSContentReader(limits: limits, catalog: ODFStyleCatalog())
        return try reader.parseSheet(table, index: 1, remainingCopies: &budget, report: ConversionIssues())
    }

    private static func kind(_ item: Element, node: Element, plot: Element, prop: (Element, String) -> String?) -> ChartKind? {
        guard let key = item.attribute(localName: "class"), let options = kinds[ODFXML.localName(of: key)] else { return nil }
        if options.count == 1 { return options[0] }
        func enabled(_ property: String) -> Bool {
            if let value = prop(item, property) { return value == "true" }
            return key == node.attribute(localName: "class") && prop(plot, property) == "true"
        }
        if options.count == 2 { return options[enabled("lines") ? 1 : 0] }
        let base = options.count == 6 && enabled("vertical") ? 3 : 0
        return options[base + (enabled("percentage") ? 2 : enabled("stacked") ? 1 : 0)]
    }

    private static func grid(_ axis: Element, style: (Element) -> Element?) -> OfficeStrokeStyle? {
        guard let grid = axis.elementChildren.first(where: {
            $0.localName == "grid" && $0.attribute(localName: "class") != "minor"
        }) else { return nil }
        let graphic = style(grid)?.firstChild(localName: "graphic-properties")
        guard graphic?.attribute(localName: "stroke") != "none" else { return nil }
        let hex = ODFXML.normalizeHexColor(graphic?.attribute(localName: "stroke-color")) ?? "000000"
        return OfficeStrokeStyle(width: .pt(max(0, min(1_000, graphic?.length("stroke-width") ?? 0.75))), color: .hex(hex))
    }

    private static func pointColors(_ series: Element, style: (Element) -> Element?, into data: inout ChartSeries) {
        var index = 0
        for point in series.elementChildren where point.localName == "data-point" {
            guard index < data.values.count else { break }
            let count = ODFRepeats.count(point, "chart:repeated", local: "repeated", max: data.values.count - index)
            let graphic = style(point)?.firstChild(localName: "graphic-properties")
            if let hex = ODFXML.normalizeHexColor(graphic?.attribute(localName: "fill-color")) {
                for offset in index..<(index + count) { data[pointColor: offset] = .hex(hex) }
            }
            index += count
        }
    }

    static func read(_ root: SwiftOfficeCore.XMLElement, sheets: [Worksheet], limits: SecurityLimits,
                     budget: inout Int) throws(OfficeError) -> OfficeChart? {
        guard let node = root.firstChild(localName: "body")?.firstChild(localName: "chart")?.firstChild(localName: "chart"),
              let plot = node.firstChild(localName: "plot-area") else { return nil }
        var styles: [String: Element] = [:]
        for item in root.firstChild(localName: "automatic-styles")?.elementChildren ?? [] {
            if let name = item.attribute(localName: "name") { styles[name] = item }
        }
        func styleNode(_ item: Element) -> Element? { item.attribute(localName: "style-name").flatMap { styles[$0] } }
        func prop(_ item: Element, _ key: String) -> String? {
            styleNode(item)?.firstChild(localName: "chart-properties")?.attribute(localName: key) ?? item.attribute(localName: key)
        }
        guard let main = kind(node, node: node, plot: plot, prop: prop) else { return nil }
        let local = try dataTable(node, limits: limits, budget: &budget)
        func cells(_ address: String?) throws(OfficeError) -> [Cell?] {
            guard let address, let (name, range) = ODFXML.range(address),
                  let sheet = local?.name == name ? local : sheets.first(where: { $0.name == name }) ?? local else { return [] }
            guard range.cellCount <= Int64(budget) else { throw .limitExceeded("OpenDocument chart data") }
            budget -= Int(range.cellCount)
            var result: [Cell?] = []
            for row in range.start.row...range.end.row {
                for column in range.start.column...range.end.column { result.append(sheet[row, column]) }
            }
            return result
        }
        let legend = node.firstChild(localName: "legend")?.attribute(localName: "legend-position")
        let position = legends.first { $0.value == legend }?.key ?? .none
        var chart = OfficeChart(main, title: node.firstChild(localName: "title")?.textContent, series: [], legendPosition: position)
        var catalog = ODFStyleCatalog()
        catalog.absorb(documentRoot: root)
        var secondary: String?
        var seenY = false
        for axis in plot.elementChildren where axis.localName == "axis" {
            func number(_ key: String) -> Double? { prop(axis, key).flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } }
            let scale = ChartAxisScale(minimum: number("minimum"), maximum: number("maximum"), majorUnit: number("interval-major"),
                                       logarithmBase: prop(axis, "logarithmic") == "true" ? 10 : nil)
            let text = axis.firstChild(localName: "title")?.textContent
            if axis.attribute(localName: "dimension") == "x" {
                let position = prop(axis, "axis-position")
                let mode: ChartAxisCrosses = position == "start" ? .min : position == "end" ? .max : .autoZero
                if axis.attribute(localName: "name") == "secondary-x" {
                    chart.secondaryAxisCrosses = mode
                    chart.secondaryAxisCrossesAt = number("axis-position")
                    continue
                }
                chart.look.categoryGrid = grid(axis, style: styleNode)
                chart.primaryAxisCrosses = mode
                chart.primaryAxisCrossesAt = number("axis-position")
                chart.xAxisScale = scale
                chart.categoryAxisTitle = text
                chart.reversesCategories = prop(axis, "reverse-direction") == "true"
                let address = axis.firstChild(localName: "categories")?.attribute(localName: "cell-range-address")
                chart.categories = try cells(address).map { $0?.displayText(uses1904DateSystem: false) ?? "" }
            } else if !seenY {
                if let key = styleNode(axis)?.attribute(localName: "data-style-name"), let format = catalog.dataFormats[key] {
                    chart.numberFormat = format
                }
                chart.look.valueGrid = grid(axis, style: styleNode)
                chart.valueAxisScale = scale
                chart.valueAxisTitle = text
                seenY = true
            } else {
                secondary = axis.attribute(localName: "name")
                chart.secondaryValueAxisScale = scale
                chart.secondaryValueAxisTitle = text
            }
        }
        for series in plot.elementChildren where series.localName == "series" {
            let values = try cells(series.attribute(localName: "values-cell-range-address")).map { $0?.value.doubleValue }
            let labelsRange = try cells(series.attribute(localName: "label-cell-address"))
            let label = labelsRange.first.flatMap { $0 }?.displayText(uses1904DateSystem: false)
            let graphic = styleNode(series)?.firstChild(localName: "graphic-properties")
            let paint = graphic?.attribute(localName: "fill-color") ?? graphic?.attribute(localName: "stroke-color")
            let color = ODFXML.normalizeHexColor(paint)
            let subkind = kind(series, node: node, plot: plot, prop: prop)
            let domain = series.firstChild(localName: "domain")?.attribute(localName: "cell-range-address")
            let x = try cells(domain).map { $0?.value.doubleValue ?? 0 }
            if let key = styleNode(series)?.attribute(localName: "data-style-name"), let format = catalog.dataFormats[key] {
                chart.numberFormat = format
            }
            let labels = prop(series, "data-label-number") ?? prop(plot, "data-label-number") ?? ""
            chart.showsDataLabels = chart.showsDataLabels || labels.contains("value")
            chart.showsPercentDataLabels = chart.showsPercentDataLabels || labels.contains("percentage")
            var data = ChartSeries(
                name: label ?? "", values: values.map { $0 ?? 0 }, xValues: x.isEmpty ? nil : x,
                color: color.map(OfficeColor.hex), seriesKind: subkind == main ? nil : subkind,
                usesSecondaryAxis: secondary != nil && series.attribute(localName: "attached-axis") == secondary,
                blankPoints: Set(values.indices.filter { values[$0] == nil })
            )
            pointColors(series, style: styleNode, into: &data)
            chart.series.append(data)
        }
        return chart
    }
}
