import SwiftOfficeCore

/// Changes a chart part where two models differ. Everything else in the part stays, such as styles, axis settings and
/// labels of single points.
struct ChartPatch {
    private(set) var root: XMLElement
    /// `nil` changes only the copy of the data in the chart part.
    var workbook: ChartWorkbookEditor?
    /// Whether changed data loses its reference and becomes part of the chart, because its cells keep their values.
    var writesLiterals = false
    /// Whether data changed that also stands in cells.
    var changesData = false
    let old: OfficeChart
    let new: OfficeChart
    /// The chart part for `new` as it would be written without a source.
    let made: XMLElement

    init(_ root: XMLElement, from old: OfficeChart, to new: OfficeChart, language: String) {
        self.root = root
        self.old = old
        self.new = new
        made = DrawingMLChartWriter.buildChartDocument(for: new, workbookRelId: nil, defaultLanguage: language).root
    }

    mutating func apply() throws(ChartWorkbookProblem) {
        guard old != new, let index = root.childIndex("chart"), case .element(var chart) = root.children[index],
              let plotIndex = chart.childIndex("plotArea"), case .element(var plotArea) = chart.children[plotIndex],
              let madeChart = made.firstChild(localName: "chart") else { return }
        let wasSolid = plotArea.elementChildren.contains { $0.localName.hasSuffix("3DChart") }
        try updatePlotArea(&plotArea, made: madeChart.firstChild(localName: "plotArea") ?? XMLElement("c:plotArea"))
        updateLabels(in: &plotArea)
        updateNumberFormat(in: &plotArea)
        chart.children[plotIndex] = .element(plotArea)
        if wasSolid, !plotArea.elementChildren.contains(where: { $0.localName.hasSuffix("3DChart") }) {
            chart.removeChildren("view3D", "floor", "sideWall", "backWall")
        }
        if !old.title.isExactly(new.title) {
            try updateTitle(in: &chart, to: new.title, made: madeChart.firstChild(localName: "title"), after: [])
            chart.setValue(new.title?.isEmpty ?? true ? "1" : "0", of: "autoTitleDeleted", after: ["title"])
        }
        updateLegend(in: &chart, made: madeChart.firstChild(localName: "legend"))
        root.children[index] = .element(chart)
        try checkReferences(in: chart)
        // New nodes use c: and a:, also when the source names the namespaces in another way. Strict files have their own.
        let strict = "http://purl.oclc.org/ooxml/drawingml/"
        let isStrict = root[attribute: root.prefix.map { "xmlns:" + $0 } ?? "xmlns"] == strict + "chart"
        for (name, uri) in [
            ("xmlns:c", isStrict ? strict + "chart" : OPCNamespaces.chartML),
            ("xmlns:a", isStrict ? strict + "main" : OPCNamespaces.drawingML)
        ] where root[attribute: name] == nil {
            root[attribute: name] = uri
        }
    }

    /// Cells can stand for several parts of a chart, which then all have to show the new value.
    private func checkReferences(in node: XMLElement) throws(ChartWorkbookProblem) {
        guard let workbook else { return }
        if let reference = node.reference { try workbook.checkAgrees(reference, with: node.points) }
        for child in node.elementChildren { try checkReferences(in: child) }
    }

    /// Whether the numbers of the chart are days since 1904.
    var uses1904DateSystem: Bool { root.uses1904DateSystem }

    // MARK: Titles and legend

    private mutating func updateTitle(
        in parent: inout XMLElement, to text: String?, made: XMLElement?, after names: Set<String>
    ) throws(ChartWorkbookProblem) {
        guard let text, !text.isEmpty else {
            parent.removeChildren("title")
            return
        }
        guard let index = parent.childIndex("title"), case .element(var title) = parent.children[index] else {
            if let made { parent.insert(made, after: names) }
            return
        }
        if let place = title.childIndex("tx"), case .element(var words) = title.children[place] {
            if let place = words.childIndex("rich"), case .element(var rich) = words.children[place] {
                rich.replaceParagraphs(with: text)
                words.children[place] = .element(rich)
            } else if !writesLiterals, words.points.count == 1 {
                try update(&words, from: words.points.map { .text($0) }, to: [.text(text)])
            } else {
                words = made?.firstChild(localName: "tx") ?? words
            }
            title.children[place] = .element(words)
        } else if let words = made?.firstChild(localName: "tx") {
            title.insert(words, after: [])
        }
        parent.children[index] = .element(title)
    }

    private func updateLegend(in chart: inout XMLElement, made: XMLElement?) {
        guard old.legendPosition != new.legendPosition else { return }
        guard let made else {
            chart.removeChildren("legend")
            return
        }
        guard let index = chart.childIndex("legend"), case .element(var legend) = chart.children[index] else {
            chart.insert(made, after: ["title", "autoTitleDeleted", "pivotFmts", "view3D", "floor", "sideWall", "backWall", "plotArea"])
            return
        }
        legend.setValue(new.legendPosition.rawValue, of: "legendPos", after: [])
        // A place set by hand would keep the legend where it was.
        legend.removeChildren("layout")
        chart.children[index] = .element(legend)
    }

    // MARK: Axes

    enum AxisFamily { case none, values, categories }

    static func axisFamily(_ kind: ChartKind) -> AxisFamily {
        switch kind {
        case .pie, .doughnut: .none
        case .scatter, .scatterLines, .bubble: .values
        default: .categories
        }
    }

    mutating func updateAxes(in plotArea: inout XMLElement, made: XMLElement) throws(ChartWorkbookProblem) {
        let family = Self.axisFamily(new.kind)
        guard family != .none, family == Self.axisFamily(old.kind) else { return }
        let bars: Set<ChartKind> = [.barClustered, .barStacked, .barPercentStacked]
        if bars.contains(old.kind) != bars.contains(new.kind) {
            let turned = ["b": "l", "l": "b", "t": "r", "r": "t"]
            plotArea.mapElements { axis in
                guard Self.axes.contains(axis.localName),
                      let side = axis.firstChild(localName: "axPos")?.attribute(localName: "val").flatMap({ turned[$0] }) else { return }
                axis.setValue(side, of: "axPos", after: ["axId", "scaling", "delete"])
            }
        }
        func indices(_ names: Set<String>) -> [Int] {
            plotArea.children.indices.filter { index in
                if case .element(let node) = plotArea.children[index] { names.contains(node.localName) } else { false }
            }
        }
        // For X and Y values, these are X, Y, and then the second pair.
        let valueAxes = DrawingMLChartReader.valueAxisIndices(in: plotArea, isXY: family == .values)
        let categoryAxes = family == .values ? valueAxes : indices(["catAx", "dateAx"])
        let values = family == .values ? Array(valueAxes.dropFirst()) : valueAxes
        let secondary = values.dropFirst(family == .values ? 2 : 1).first
        for (index, before, after) in [
            (values.first, old.valueAxisScale, new.valueAxisScale), (secondary, old.secondaryValueAxisScale, new.secondaryValueAxisScale),
            (family == .values ? valueAxes.first : nil, old.xAxisScale, new.xAxisScale)
        ] where before != after {
            guard let index, case .element(var axis) = plotArea.children[index] else { continue }
            Self.setScale(after, of: &axis)
            plotArea.children[index] = .element(axis)
        }
        let madeValues = made.children(localName: "valAx"), madeCategory = family == .values
            ? madeValues.first : made.firstChild(localName: "catAx")
        let madeMain = family == .values ? madeValues.dropFirst().first : madeValues.first
        for (index, before, after, source) in [
            (categoryAxes.first, old.categoryAxisTitle, new.categoryAxisTitle, madeCategory),
            (values.first, old.valueAxisTitle, new.valueAxisTitle, madeMain),
            (secondary, old.secondaryValueAxisTitle, new.secondaryValueAxisTitle, madeValues.last)
        ] where before != after {
            guard let index, case .element(var axis) = plotArea.children[index] else { continue }
            try updateTitle(
                in: &axis, to: after, made: source?.firstChild(localName: "title"),
                after: ["axId", "scaling", "delete", "axPos", "majorGridlines", "minorGridlines"]
            )
            plotArea.children[index] = .element(axis)
        }
        if old.reversesCategories != new.reversesCategories {
            let scaling = XMLElement("c:orientation", [("val", new.reversesCategories ? "maxMin" : "minMax")])
            for index in family == .values ? Array(categoryAxes.prefix(1)) : categoryAxes {
                guard case .element(var axis) = plotArea.children[index] else { continue }
                if axis.childIndex("scaling") == nil { axis.insert(XMLElement("c:scaling"), after: ["axId"]) }
                axis.mapElements { node in
                    guard node.localName == "scaling" else { return }
                    node.removeChildren("orientation")
                    node.insert(scaling, after: ["logBase"])
                }
                plotArea.children[index] = .element(axis)
            }
        }
        if old.primaryAxisCrosses != new.primaryAxisCrosses || old.primaryAxisCrossesAt != new.primaryAxisCrossesAt {
            Self.setCrossing(new.primaryAxisCrosses, new.primaryAxisCrossesAt, of: categoryAxes.first, in: &plotArea)
        }
        if family == .categories,
           old.secondaryAxisCrosses != new.secondaryAxisCrosses || old.secondaryAxisCrossesAt != new.secondaryAxisCrossesAt {
            Self.setCrossing(
                new.secondaryAxisCrosses, new.secondaryAxisCrossesAt, of: categoryAxes.dropFirst().first, in: &plotArea
            )
        }
    }

    private static func setScale(_ scale: ChartAxisScale, of axis: inout XMLElement) {
        let made = DrawingMLChartWriter.buildScaling(scale, isReversed: false)
        if axis.childIndex("scaling") == nil { axis.insert(XMLElement("c:scaling"), after: ["axId"]) }
        axis.mapElements { node in
            guard node.localName == "scaling" else { return }
            node.removeChildren("logBase", "min", "max")
            for (name, places) in [("max", ["orientation"]), ("min", ["orientation", "max"]), ("logBase", [])] as [(String, Set<String>)] {
                if let element = made.firstChild(localName: name) { node.insert(element, after: places) }
            }
        }
        axis.removeChildren("majorUnit")
        guard let unit = scale.checked.majorUnit else { return }
        axis.insert(
            XMLElement("c:majorUnit", [("val", DrawingMLChartWriter.formatNumericValue(unit))]),
            after: ["crossAx", "crosses", "crossesAt", "crossBetween"]
        )
    }

    static let axes: Set<String> = ["catAx", "valAx", "dateAx", "serAx"]

    private static func setCrossing(
        _ crosses: ChartAxisCrosses, _ value: Double?, of category: Int?, in plotArea: inout XMLElement
    ) {
        guard let category, case .element(var axis) = plotArea.children[category] else { return }
        let (name, text) = value.map { ("c:crossesAt", DrawingMLChartWriter.formatNumericValue($0)) } ?? ("c:crosses", crosses.rawValue)
        axis.removeChildren("crosses", "crossesAt")
        axis.insert(XMLElement(name, [("val", text)]), after: ["crossAx"])
        plotArea.children[category] = .element(axis)
    }

    // MARK: Labels and number format

    private static let labelFlags = ["showLegendKey", "showVal", "showCatName", "showSerName", "showPercent", "showBubbleSize"]

    private func updateLabels(in plotArea: inout XMLElement) {
        guard old.showsDataLabels != new.showsDataLabels || old.showsPercentDataLabels != new.showsPercentDataLabels else { return }
        plotArea.mapElements { plot in
            guard let kind = DrawingMLChartReader.parseChartKind(plot) else { return }
            let made = DrawingMLChartWriter.buildDataLabels(
                showsValues: new.showsDataLabels, showsPercent: new.showsPercentDataLabels, kind: kind
            )
            let hidesAll = !made.elementChildren.contains { $0.attribute(localName: "val") == "1" }
            func update(_ labels: inout XMLElement) {
                if labels.firstChild(localName: "delete") != nil {
                    labels = made
                    return
                }
                let flags = made.elementChildren.map { flag -> XMLElement in
                    let before = labels.firstChild(localName: flag.localName)?.attribute(localName: "val")
                    // Labels can also name the series or the category, which the model does not know.
                    let isKnown = ["showVal", "showPercent", "showBubbleSize"].contains(flag.localName)
                    return hidesAll || isKnown ? flag : XMLElement(flag.name, [("val", before ?? "0")])
                }
                labels.removeChildren(Self.labelFlags)
                let first: Set<String> = ["dLbl", "numFmt", "spPr", "txPr", "dLblPos", "idx", "layout", "tx"]
                for flag in flags.reversed() { labels.insert(flag, after: first) }
                if hidesAll { labels.mapElements { if $0.localName == "dLbl" { update(&$0) } } }
            }
            var found = false
            plot.mapElements { node in
                if node.localName == "dLbls" {
                    update(&node)
                    found = true
                } else if node.localName == "ser" {
                    node.mapElements { if $0.localName == "dLbls" { update(&$0) } }
                }
            }
            if !found, !hidesAll { plot.insert(made, after: Self.beforeSeries.union(["ser"])) }
        }
    }

    static let beforeSeries: Set<String> = [
        "barDir", "grouping", "varyColors", "scatterStyle", "radarStyle", "ofPieType", "wireframe"
    ]

    private func updateNumberFormat(in plotArea: inout XMLElement) {
        guard old.numberFormat != new.numberFormat else { return }
        let format = new.numberFormat.isEmpty ? "General" : new.numberFormat
        let isXY = Self.axisFamily(new.kind) == .values
        let axes = DrawingMLChartReader.valueAxisIndices(in: plotArea, isXY: isXY).compactMap { index -> String? in
            if case .element(let axis) = plotArea.children[index] { axis.axisID } else { nil }
        }
        let main = isXY ? axes.dropFirst().first : axes.first, secondary = Set(axes.dropFirst(isXY ? 2 : 1))
        let percent: Set<ChartKind> = [.columnPercentStacked, .barPercentStacked, .linePercentStacked, .areaPercentStacked]
        plotArea.mapElements { node in
            if node.localName == "valAx" {
                guard node.axisID == main, !percent.contains(new.kind) else { return }
                node.removeChildren("numFmt")
                node.insert(
                    XMLElement("c:numFmt", [("formatCode", format), ("sourceLinked", format == "General" ? "1" : "0")]),
                    after: ["axId", "scaling", "delete", "axPos", "majorGridlines", "minorGridlines", "title"]
                )
                return
            }
            guard secondary.isDisjoint(with: node.axisIDs) else { return }
            node.mapElements { child in
                if child.localName == "dLbls", child.firstChild(localName: "numFmt") != nil {
                    child.mapElements { if $0.localName == "numFmt" { $0[attribute: "formatCode"] = format } }
                }
                guard child.localName == "ser" else { return }
                child.mapElements { values in
                    guard values.localName == "val" || values.localName == "yVal" else { return }
                    values.mapElements { Self.setFormat(format, in: &$0) }
                }
            }
        }
    }

    private static func setFormat(_ format: String, in node: inout XMLElement) {
        if node.localName == "numRef" { node.mapElements { setFormat(format, in: &$0) } }
        guard node.localName == "numCache" || node.localName == "numLit" else { return }
        node.removeChildren("formatCode")
        node.insert(XMLElement("c:formatCode", text: format), after: [])
    }
}

// MARK: - XML helpers

extension XMLElement {
    /// Whether the numbers of a chart part are days since 1904.
    var uses1904DateSystem: Bool {
        guard let node = firstChild(localName: "date1904") else { return false }
        return DrawingMLChartReader.parseOptionalBool(node.attribute(localName: "val")) ?? true
    }

    var axisID: String? { firstChild(localName: "axId")?.attribute(localName: "val") }

    /// The texts in a name, categories or values, as the reader gives them.
    var points: [String] { DrawingMLChartReader.parseChartStringPoints(self) }

    /// Inserts a child behind the last one with one of these names, or as the first.
    mutating func insert(_ node: XMLElement, after names: Set<String>) {
        let index = children.lastIndex { if case .element(let child) = $0 { names.contains(child.localName) } else { false } }
        children.insert(.element(node), at: index.map { $0 + 1 } ?? 0)
    }

    mutating func removeChildren(_ names: String...) { removeChildren(names) }

    mutating func removeChildren(_ names: [String]) {
        children.removeAll { if case .element(let child) = $0 { names.contains(child.localName) } else { false } }
    }

    mutating func setValue(_ value: String, of name: String, after names: Set<String>) {
        if let index = childIndex(name), case .element(var node) = children[index] {
            node[attribute: "val"] = value
            children[index] = .element(node)
        } else {
            insert(XMLElement("c:" + name, [("val", value)]), after: names)
        }
    }
}
