import SwiftOfficeCore

/// Series and their data.
extension ChartPatch {
    typealias Value = ChartWorkbookEditor.Value

    /// One `barChart`, `lineChart` and so on, with the series that it will hold.
    private struct Plot {
        var node: XMLElement
        var kind: ChartKind
        var isSecondary: Bool
        var series: [XMLElement] = []
    }

    private struct Look: Hashable {
        let kind: ChartKind
        let isSecondary: Bool

        init(_ series: ChartSeries, in chart: OfficeChart) {
            kind = chart.effectiveKind(of: series)
            isSecondary = ChartPatch.axisFamily(chart.kind) != .none && series.usesSecondaryAxis
        }
    }

    mutating func updatePlotArea(_ plotArea: inout XMLElement, made: XMLElement) throws(ChartWorkbookProblem) {
        var plots: [Plot] = []
        var sources: [(plot: Int, node: XMLElement)] = []
        for node in plotArea.elementChildren where !DrawingMLChartReader.ignoredPlotChildren.contains(node.localName) {
            let series = node.children(localName: "ser")
            let isSecondary = old.series.indices.contains(sources.count) && !series.isEmpty
                && Look(old.series[sources.count], in: old).isSecondary
            sources += series.map { (plots.count, $0) }
            plots.append(Plot(node: node, kind: DrawingMLChartReader.parseChartKind(node) ?? old.kind, isSecondary: isSecondary))
        }
        guard sources.count == old.series.count, !plots.isEmpty else { return }
        workbook?.runsDown = Self.direction(of: sources.map(\.node))
        try updateCategories(of: &sources, made: made)

        let matches = Self.matches(from: old.series, to: new.series)
        let originals = plots.map(\.node.localName)
        let flatAxes = plotArea.elementChildren.filter { Self.axes.contains($0.localName) && $0.localName != "serAx" }.compactMap(\.axisID)
        convert(&plots, sources: sources, matches: matches, made: made, flatAxes: flatAxes)
        let madeSeries = Dictionary(
            made.elementChildren.flatMap { $0.children(localName: "ser") }.compactMap { node in
                node.firstChild(localName: "idx")?.attribute(localName: "val").flatMap(Int.init).map { index in
                    (index, new.series[index].color == nil ? Self.unpainted(node) : node)
                }
            }, uniquingKeysWith: { first, _ in first }
        )
        var neighbors = sources.map(\.node)
        var written: [(plot: Int, node: XMLElement)] = []
        // Changed series first: a new one goes behind them, also in the workbook.
        for index in new.series.indices {
            guard let match = matches[index], let fresh = madeSeries[index] else {
                written.append((0, XMLElement("c:ser")))
                continue
            }
            let look = Look(new.series[index], in: new)
            let plot = Self.plot(for: look, preferring: sources[match].plot, in: &plots, made: made, flatAxes: flatAxes)
            var node = sources[match].node
            let before = Look(old.series[match], in: old).kind
            if plots[plot].node.localName != originals[sources[match].plot] {
                node = Self.moved(node, into: fresh, from: before, to: look.kind)
            }
            if before != look.kind {
                Self.checkLabelPositions(in: &node, for: look.kind, isSolid: plots[plot].node.localName.contains("3D"))
            }
            try updateSeries(&node, from: old.series[match], to: new.series[index], made: fresh, kind: look.kind)
            neighbors[match] = node
            written.append((plot, node))
        }
        for index in new.series.indices where matches[index] == nil {
            guard let fresh = madeSeries[index] else { continue }
            let plot = Self.plot(for: Look(new.series[index], in: new), preferring: nil, in: &plots, made: made, flatAxes: flatAxes)
            let node = try newSeries(new.series[index], made: fresh, neighbors: neighbors)
            neighbors.append(node)
            written[index] = (plot, node)
        }
        for index in written.indices where plots[written[index].plot].kind == .surface { written[index].node.keepSurfaceParts() }
        if matches != new.series.indices.map(Optional.some) || matches.count != old.series.count {
            Self.renumber(&written, matches: matches)
        }
        for (plot, node) in written { plots[plot].series.append(node) }
        // A chart keeps one place for series, even without any.
        var kept = plots.filter { !$0.series.isEmpty }
        if kept.isEmpty { kept = [plots[0]] }
        Self.rebuild(&plotArea, plots: kept, hasNewPlots: kept.count != originals.count)
        try updateAxisSet(in: &plotArea, plots: kept, made: made)
        try updateAxes(in: &plotArea, made: made)
    }

    /// For each new series the old one that it continues: the same, else one of the same name, else one with the same
    /// data, else the one in its place, if there are not fewer than before.
    ///
    /// With fewer series, data comes before names: a removed series and one that got its name look the same as a removed
    /// series and one that got its data, and a name is less to overwrite.
    static func matches(from old: [ChartSeries], to new: [ChartSeries]) -> [Int?] {
        var result = [Int?](repeating: nil, count: new.count)
        var free = Set(old.indices)
        for index in new.indices where old.indices.contains(index) && old[index] == new[index] {
            result[index] = index
            free.remove(index)
        }
        func pair(_ isMatch: (Int, Int) -> Bool) {
            for index in new.indices where result[index] == nil {
                guard let match = free.sorted().first(where: { isMatch($0, index) }) else { continue }
                result[index] = match
                free.remove(match)
            }
        }
        func pairByName() {
            pair { $0 == $1 && old[$0].name == new[$1].name }
            pair { !new[$1].name.isEmpty && old[$0].name == new[$1].name }
        }
        func pairByData() {
            func hasSameData(_ a: ChartSeries, _ b: ChartSeries) -> Bool {
                !a.values.isEmpty && a.points == b.points && a.xValues == b.xValues && a.bubbleSizes == b.bubbleSizes
            }
            pair { $0 == $1 && hasSameData(old[$0], new[$1]) }
            pair { hasSameData(old[$0], new[$1]) }
        }
        pair { old[$0] == new[$1] }
        if new.count < old.count { pairByData() }
        pairByName()
        pairByData()
        if old.count <= new.count { pair { $0 == $1 } }
        return result
    }

    /// Whether the points of the series are below each other. One point alone is judged by what stands beside it.
    private static func direction(of series: [XMLElement]) -> Bool? {
        func range(_ node: XMLElement?) -> ChartRange? { node?.reference.flatMap { try? ChartRange($0) } }
        for node in series {
            guard let values = node.valueReference.flatMap({ try? ChartRange($0) }) else { continue }
            if values.rows.count != values.columns.count { return values.rows.count > values.columns.count }
            if let title = range(node.firstChild(localName: "tx")) {
                if title.columns == values.columns { return true }
                if title.rows == values.rows { return false }
            }
            if let categories = range(node.firstChild(localName: "cat") ?? node.firstChild(localName: "xVal")) {
                if categories.rows == values.rows { return true }
                if categories.columns == values.columns { return false }
            }
        }
        return nil
    }

    // MARK: Plots

    /// Gives a plot another kind when all of its series change to it.
    private func convert(
        _ plots: inout [Plot], sources: [(plot: Int, node: XMLElement)], matches: [Int?], made: XMLElement,
        flatAxes: [String]
    ) {
        for index in plots.indices {
            let pairs = new.series.indices.compactMap { position in
                matches[position].flatMap { sources[$0].plot == index ? (old: $0, new: position) : nil }
            }
            let looks = Set(pairs.map { Look(new.series[$0.new], in: new) })
            guard let look = looks.first, looks.count == 1, look.isSecondary == plots[index].isSecondary,
                  pairs.allSatisfy({ Look(old.series[$0.old], in: old) != look }),
                  !plots.contains(where: { $0.kind == look.kind && $0.isSecondary == look.isSecondary }),
                  let fresh = Self.madePlot(look, in: made) else { continue }
            var node = fresh
            // A 3-D chart stays one if its kind has a 3-D form too.
            let isSolid = plots[index].node.localName == fresh.localName.replacing("Chart", with: "3DChart")
            if isSolid || fresh.localName == plots[index].node.localName {
                node = plots[index].node
                for name in ["barDir", "grouping", "scatterStyle", "radarStyle"] {
                    guard let value = fresh.firstChild(localName: name)?.attribute(localName: "val") else { continue }
                    node.setValue(value, of: name, after: name == "grouping" ? ["barDir"] : [])
                }
                node.removeChildren("overlap")
                // Only series that stand behind each other have an axis into the depth.
                if isSolid, fresh.localName == "barChart" { Self.setAxisIDs(node.axisIDs.filter(flatAxes.contains), of: &node) }
                if !isSolid, let overlap = fresh.firstChild(localName: "overlap") {
                    node.insert(overlap, after: Self.beforeSeries.union(["ser", "dLbls", "gapWidth"]))
                }
            } else {
                Self.setAxisIDs(plots[index].node.axisIDs.filter(flatAxes.contains), of: &node)
            }
            Self.checkLabelPositions(in: &node, for: look.kind, isSolid: isSolid)
            plots[index].node = node
            plots[index].kind = look.kind
        }
    }

    private static func madePlot(_ look: Look, in made: XMLElement) -> XMLElement? {
        let ids = look.isSecondary ? DrawingMLChartWriter.secondaryValueAxisID : DrawingMLChartWriter.valueAxisID
        var node = made.elementChildren.first { node in
            DrawingMLChartReader.parseChartKind(node) == look.kind && (node.axisIDs.isEmpty || node.axisIDs.contains(ids))
        }
        node?.removeChildren("ser")
        return node
    }

    private static func plot(for look: Look, preferring source: Int?, in plots: inout [Plot], made: XMLElement, flatAxes: [String]) -> Int {
        func fits(_ plot: Plot) -> Bool { plot.kind == look.kind && plot.isSecondary == look.isSecondary }
        if let source, fits(plots[source]) { return source }
        if let index = plots.firstIndex(where: fits) { return index }
        // Kinds that a file mixes in a way the model cannot say stay where they are.
        guard var node = madePlot(look, in: made) else { return source ?? 0 }
        if let sibling = plots.first(where: { $0.isSecondary == look.isSecondary && !$0.node.axisIDs.isEmpty }) {
            setAxisIDs(sibling.node.axisIDs.filter(flatAxes.contains), of: &node)
        }
        plots.append(Plot(node: node, kind: look.kind, isSecondary: look.isSecondary))
        return plots.count - 1
    }

    private static func setAxisIDs(_ ids: [String], of plot: inout XMLElement) {
        guard !ids.isEmpty, !plot.axisIDs.isEmpty else { return }
        // A surface also has an axis for its series.
        let ids = ids + plot.axisIDs.filter { $0 == DrawingMLChartWriter.seriesAxisID && !ids.contains($0) }
        plot.removeChildren("axId")
        let index = plot.childIndex("extLst") ?? plot.children.endIndex
        plot.children.insert(contentsOf: ids.map { .element(XMLElement("c:axId", [("val", $0)])) }, at: index)
    }

    /// Office repairs a file in which labels have a place that the kind of chart does not offer.
    private static func checkLabelPositions(in node: inout XMLElement, for kind: ChartKind, isSolid: Bool) {
        let allowed: Set<String> = switch kind {
        case _ where isSolid && kind != .pie: []
        case .columnClustered, .barClustered: ["ctr", "inBase", "inEnd", "outEnd"]
        case .columnStacked, .columnPercentStacked, .barStacked, .barPercentStacked: ["ctr", "inBase", "inEnd"]
        case .line, .lineStacked, .linePercentStacked, .scatter, .scatterLines, .bubble, .stock: ["b", "ctr", "l", "r", "t"]
        case .pie: ["bestFit", "ctr", "inEnd", "outEnd"]
        default: []
        }
        if let position = node.firstChild(localName: "dLblPos"), !allowed.contains(position.attribute(localName: "val") ?? "") {
            node.removeChildren("dLblPos")
        }
        node.mapElements {
            if ["dLbls", "dLbl", "ser"].contains($0.localName) { checkLabelPositions(in: &$0, for: kind, isSolid: isSolid) }
        }
    }

    private static func rebuild(_ plotArea: inout XMLElement, plots: [Plot], hasNewPlots: Bool) {
        var nodes = plots.map { plot -> XMLElement in
            var node = plot.node
            let index = node.childIndex("ser")
            node.removeChildren("ser")
            let place = index ?? node.children.lastIndex {
                if case .element(let child) = $0 { beforeSeries.contains(child.localName) } else { false }
            }.map { $0 + 1 } ?? 0
            node.children.insert(contentsOf: plot.series.map { .element($0) }, at: place)
            return node
        }[...]
        var children: [XMLChild] = []
        for child in plotArea.children {
            guard case .element(let node) = child, !DrawingMLChartReader.ignoredPlotChildren.contains(node.localName) else {
                if case .element(let node) = child, node.localName != "layout", !hasNewPlots || axes.contains(node.localName) {
                    children += nodes.map { .element($0) }
                    nodes = []
                }
                children.append(child)
                continue
            }
            if let next = nodes.popFirst() { children.append(.element(next)) }
        }
        plotArea.children = children + nodes.map { .element($0) }
    }

    /// Adds axes that the plots need, and removes those that none uses any more.
    private func updateAxisSet(in plotArea: inout XMLElement, plots: [Plot], made: XMLElement) throws(ChartWorkbookProblem) {
        let isOtherFamily = Self.axisFamily(old.kind) != Self.axisFamily(new.kind)
        if isOtherFamily {
            plotArea.removeChildren(Array(Self.axes))
            let madeIDs = Dictionary(
                made.elementChildren.map { (DrawingMLChartReader.parseChartKind($0), $0.axisIDs) }, uniquingKeysWith: { first, _ in first }
            )
            plotArea.mapElements { plot in
                guard let kind = DrawingMLChartReader.parseChartKind(plot), let ids = madeIDs[kind] else { return }
                plot.removeChildren("axId")
                let index = plot.childIndex("extLst") ?? plot.children.endIndex
                plot.children.insert(contentsOf: ids.map { .element(XMLElement("c:axId", [("val", $0)])) }, at: index)
            }
        }
        let used = Set(plotArea.elementChildren.filter { !Self.axes.contains($0.localName) }.flatMap(\.axisIDs))
        plotArea.children.removeAll { child in
            guard case .element(let node) = child, node.localName == "serAx", let id = node.axisID else { return false }
            return !used.contains(id)
        }
        // A date axis has no place for a text.
        let isText = { (chart: OfficeChart) in chart.categories.contains { Double($0) == nil } }
        if isText(new), !isText(old) { plotArea.mapElements { $0.becomeCategoryAxis() } }
        if Set(plots.map(\.isSecondary)) != Set(old.series.map { Look($0, in: old).isSecondary }) {
            plotArea.children.removeAll { child in
                guard case .element(let node) = child, Self.axes.contains(node.localName), let id = node.axisID else { return false }
                return !used.contains(id)
            }
        }
        let present = Set(plotArea.elementChildren.filter { Self.axes.contains($0.localName) }.compactMap(\.axisID))
        let missing = made.elementChildren.filter { node in
            Self.axes.contains(node.localName) && node.axisID.map { used.contains($0) && !present.contains($0) } == true
        }
        let before = Self.axes.union(plotArea.elementChildren.map(\.localName).filter {
            !DrawingMLChartReader.ignoredPlotChildren.contains($0)
        })
        let category = plotArea.elementChildren.first { $0.localName == "catAx" || $0.localName == "dateAx" }?.axisID
        for var axis in missing.reversed() {
            if axis.localName == "serAx", let category { axis.setValue(category, of: "crossAx", after: []) }
            plotArea.insert(axis, after: before)
        }
    }

    /// Order follows the model. `idx`, which gives a series its colour, stays, and a new series gets a free one.
    private static func renumber(_ series: inout [(plot: Int, node: XMLElement)], matches: [Int?]) {
        var used = Set(series.indices.compactMap { index in
            matches[index] == nil ? nil : series[index].node.firstChild(localName: "idx")?.attribute(localName: "val").flatMap(Int.init)
        })
        for index in series.indices {
            if matches[index] == nil {
                // The number must fit into 32 bits. Then a gap has to do.
                let last = used.max() ?? -1
                let free = last < Int(Int32.max) ? last + 1 : (0...used.count).first { !used.contains($0) } ?? 0
                used.insert(free)
                series[index].node.setValue(String(free), of: "idx", after: [])
            }
            series[index].node.setValue(String(index), of: "order", after: ["idx"])
        }
    }

    // MARK: Series

    /// The order of the children of a series, for all kinds of chart.
    private static let seriesOrder = [
        "idx", "order", "tx", "spPr", "invertIfNegative", "pictureOptions", "marker", "explosion", "dPt", "dLbls", "trendline",
        "errBars", "cat", "xVal", "val", "yVal", "shape", "smooth", "bubbleSize", "bubble3D", "extLst"
    ]

    /// The series in the shape of another kind of chart, with everything that this kind allows too.
    private static func moved(_ source: XMLElement, into made: XMLElement, from old: ChartKind, to new: ChartKind) -> XMLElement {
        var node = made
        let isXY = axisFamily(new) == .values
        let (x, y) = isXY ? ("xVal", "yVal") : ("cat", "val")
        let names = ["cat": x, "xVal": x, "val": y, "yVal": y]
        var kept: Set<String> = ["idx", "order", "tx", "cat", "xVal", "val", "yVal", "bubbleSize", "dPt", "dLbls", "extLst"]
        if new != .bubble { kept.remove("bubbleSize") }
        // Only these can have a trend or error bars.
        if ![.pie, .doughnut, .radar, .radarFilled, .surface].contains(new) { kept.formUnion(["trendline", "errBars"]) }
        // The series of a stock chart have no lines of their own.
        if isLine(old) == isLine(new), (old == .stock) == (new == .stock) { kept.formUnion(isLine(new) ? ["spPr", "marker"] : ["spPr"]) }
        var children = source.elementChildren.filter { kept.contains($0.localName) }.map { child -> XMLElement in
            var child = child
            if let name = names[child.localName] { child.name = (child.prefix.map { $0 + ":" } ?? "") + name }
            if child.localName == "extLst" {
                child.children.removeAll {
                    if case .element(let node) = $0 { node.firstChild(localName: "invertSolidFillFmt") != nil } else { false }
                }
            }
            return child
        }
        checkErrorBars(in: &children, for: new)
        let present = Set(children.map(\.localName))
        children += node.elementChildren.filter { !present.contains($0.localName) }
            .map { dataNames.contains($0.localName) ? literal($0) : $0 }
        let rank = Dictionary(uniqueKeysWithValues: seriesOrder.enumerated().map { ($1, $0) })
        node.children = children.enumerated().sorted {
            (rank[$0.element.localName] ?? 0, $0.offset) < (rank[$1.element.localName] ?? 0, $1.offset)
        }.map { .element($0.element) }
        return node
    }

    /// Scatter charts have error bars in two directions, which they have to name. Others have them along their values only.
    private static func checkErrorBars(in children: inout [XMLElement], for new: ChartKind) {
        func isAlongX(_ bars: XMLElement) -> Bool { bars.firstChild(localName: "errDir")?.attribute(localName: "val") == "x" }
        if axisFamily(new) == .values {
            for index in children.indices where children[index].localName == "errBars" && children[index].childIndex("errDir") == nil {
                children[index].insert(XMLElement("c:errDir", [("val", "y")]), after: [])
            }
            return
        }
        guard let kept = children.firstIndex(where: { $0.localName == "errBars" && !isAlongX($0) }) else {
            children.removeAll { $0.localName == "errBars" }
            return
        }
        children = children.enumerated().filter { $0.element.localName != "errBars" || $0.offset == kept }.map(\.element)
    }

    private static func isLine(_ kind: ChartKind) -> Bool {
        [.line, .lineStacked, .linePercentStacked, .radar, .scatter, .scatterLines, .stock].contains(kind)
    }

    private static let dataNames: Set<String> = ["tx", "cat", "val", "xVal", "yVal", "bubbleSize"]

    /// A generated chart part without references.
    static func literals(in root: XMLElement) -> XMLElement {
        var copy = root
        if copy.localName == "ser" {
            copy.mapElements { if dataNames.contains($0.localName) { $0 = literal($0) } }
        } else {
            copy.mapElements { $0 = literals(in: $0) }
        }
        return copy
    }

    static func literal(_ node: XMLElement) -> XMLElement {
        var copy = node
        if node.localName == "tx" {
            copy.children = [.element(XMLElement("c:v", text: node.points.first ?? ""))]
            return copy
        }
        copy.mapElements { reference in
            guard reference.localName.hasSuffix("Ref"),
                  var cache = reference.elementChildren.first(where: { $0.localName.hasSuffix("Cache") }) else { return }
            cache.name = cache.name.replacing("Cache", with: "Lit")
            reference = cache
        }
        return copy
    }

    private mutating func updateSeries(
        _ node: inout XMLElement, from old: ChartSeries, to new: ChartSeries, made: XMLElement, kind: ChartKind
    ) throws(ChartWorkbookProblem) {
        guard old != new else { return }
        if !old.name.isExactly(new.name) {
            if let index = node.childIndex("tx"), case .element(var text) = node.children[index] {
                try update(&text, from: [.text(old.name)], to: [.text(new.name)])
                node.children[index] = .element(text)
            } else if let text = made.firstChild(localName: "tx") {
                node.insert(Self.literal(text), after: ["idx", "order"])
            }
        }
        let isXY = Self.axisFamily(kind) == .values
        let data: [(String, [Value]?, [Value]?)] = [
            (isXY ? "yVal" : "val", old.points, new.points), ("xVal", old.xValues?.map(Value.number), new.xValues?.map(Value.number)),
            ("bubbleSize", old.bubbleSizes?.map(Value.number), new.bubbleSizes?.map(Value.number))
        ]
        for (name, before, after) in data where before != after {
            guard let after else {
                node.removeChildren(name)
                continue
            }
            if let before, let index = node.childIndex(name), case .element(var values) = node.children[index] {
                try update(&values, from: before, to: after)
                node.children[index] = .element(values)
            } else if var values = made.firstChild(localName: name) {
                values = Self.literal(values)
                if name == "xVal" { node.removeChildren(name) }
                let before = ["idx", "order", "tx", "spPr", "marker", "dPt", "dLbls", "trendline", "errBars", "invertIfNegative", "cat"]
                node.insert(values, after: Set(before + (name == "xVal" ? [] : ["xVal"]) + (name == "bubbleSize" ? ["yVal"] : [])))
            }
        }
        if old.color != new.color { Self.setColor(new.color, in: &node, made: made, kind: kind) }
    }

    private static func setColor(_ color: OfficeColor?, in series: inout XMLElement, made: XMLElement, kind: ChartKind) {
        let isLine = isLine(kind)
        let fills = ["noFill", "solidFill", "gradFill", "blipFill", "pattFill", "grpFill"]
        let fill = color.map { XMLElement("a:solidFill", elements: [DrawingMLChartWriter.colorElement($0)]) }
        func paint(_ node: inout XMLElement, after names: Set<String>) {
            guard fill != nil || node.firstChild(localName: "solidFill") != nil else { return }
            node.removeChildren(fills)
            if let fill { node.insert(fill, after: names) }
        }
        guard let index = series.childIndex("spPr"), case .element(var look) = series.children[index] else {
            if color != nil, let look = made.firstChild(localName: "spPr") { series.insert(look, after: ["idx", "order", "tx"]) }
            return
        }
        let before = look.firstChild(localName: "solidFill") ?? look.firstChild(localName: "ln")?.firstChild(localName: "solidFill")
        if !isLine || look.firstChild(localName: "solidFill") != nil { paint(&look, after: ["xfrm", "custGeom", "prstGeom"]) }
        if isLine {
            if look.childIndex("ln") == nil, fill != nil {
                look.insert(XMLElement("a:ln"), after: Set(["xfrm", "custGeom", "prstGeom"] + fills))
            }
            look.mapElements { if $0.localName == "ln" { paint(&$0, after: []) } }
        }
        series.children[index] = .element(look)
        // Markers in the colour of the series go with it.
        series.mapElements { marker in
            guard marker.localName == "marker" else { return }
            marker.mapElements { if $0.localName == "spPr", $0.firstChild(localName: "solidFill") == before { paint(&$0, after: []) } }
        }
    }

    /// A series without a colour, which Office paints in the next one of the theme.
    private static func unpainted(_ series: XMLElement) -> XMLElement {
        var copy = series
        copy.removeChildren("dPt")
        copy.mapElements { part in
            guard part.localName == "spPr" || part.localName == "marker" else { return }
            part = part.localName == "marker" ? unpainted(part) : part
            part.removeChildren("solidFill")
            part.mapElements { if $0.localName == "ln" { $0.removeChildren("solidFill") } }
        }
        return copy
    }

    private mutating func newSeries(
        _ series: ChartSeries, made: XMLElement, neighbors: [XMLElement]
    ) throws(ChartWorkbookProblem) -> XMLElement {
        var node = made
        node.mapElements { if Self.dataNames.contains($0.localName) { $0 = Self.literal($0) } }
        let spans = neighbors.compactMap(\.valueReference)
        guard !spans.isEmpty else {
            if old.series.isEmpty, workbook != nil { throw ChartWorkbookProblem("the chart had no series.") }
            return node
        }
        changesData = true
        guard workbook != nil else { return node }
        guard let neighbor = neighbors.last(where: { $0.valueReference != nil }), let span = neighbor.valueReference,
              let header = neighbor.firstChild(localName: "tx")?.reference else {
            throw ChartWorkbookProblem("the names of the series are not in cells.")
        }
        guard series.bubbleSizes == nil else { throw ChartWorkbookProblem("a new series of bubbles needs several columns.") }
        if let values = series.xValues {
            let axis = neighbor.firstChild(localName: "xVal")
            guard let axis, axis.points.map({ Double($0) ?? 0 }) == values else {
                throw ChartWorkbookProblem("the new series has X values of its own.")
            }
            node.mapElements { if $0.localName == "xVal" { $0 = axis } }
        } else if let categories = neighbor.firstChild(localName: "cat") {
            node.mapElements { if $0.localName == "cat" { $0 = categories } }
        }
        let place = try workbook?.append(
            name: series.name, values: series.points, behind: span, header: header,
            others: spans + neighbors.compactMap { $0.firstChild(localName: "bubbleSize")?.reference }
        )
        guard let place else { return node }
        for (name, formula) in [("tx", place.name), ("val", place.values), ("yVal", place.values)] {
            guard var data = made.firstChild(localName: name), let index = node.childIndex(name) else { continue }
            data.mapElements { $0.setFormula(formula) }
            // An empty series has no cells that a cache could stand for.
            if data.reference != nil { node.children[index] = .element(data) }
        }
        return node
    }

    // MARK: Categories

    /// The model has one list, which files repeat in every series.
    private mutating func updateCategories(
        of sources: inout [(plot: Int, node: XMLElement)], made: XMLElement
    ) throws(ChartWorkbookProblem) {
        guard !old.categories.isExactly(new.categories) else { return }
        let name = Self.axisFamily(old.kind) == .values ? "xVal" : "cat"
        let first = sources.lazy.compactMap { $0.node.firstChild(localName: name) }.first { !$0.points.isEmpty || $0.reference != nil }
        let before = first == nil ? [] : old.categories
        for index in sources.indices {
            guard let place = sources[index].node.childIndex(name), case .element(var node) = sources[index].node.children[place] else {
                guard name == "cat", !new.categories.isEmpty else { continue }
                let node = XMLElement("c:cat", elements: [XMLElement("c:strLit")])
                sources[index].node.insert(node, after: [
                    "idx", "order", "tx", "spPr", "invertIfNegative", "pictureOptions", "marker", "explosion", "dPt", "dLbls",
                    "trendline", "errBars"
                ])
                if let place = sources[index].node.childIndex(name), case .element(var node) = sources[index].node.children[place] {
                    try update(&node, from: [], to: new.categories.map(Value.text))
                    sources[index].node.children[place] = .element(node)
                }
                continue
            }
            guard node.reference == first?.reference else { continue }
            if new.categories.isEmpty {
                sources[index].node.children.remove(at: place)
            } else {
                try update(&node, from: before.map(Value.text), to: new.categories.map(Value.text))
                sources[index].node.children[place] = .element(node)
            }
        }
    }

    // MARK: Data

    /// Changes the points that differ, in the cells and in the copy that the chart part has of them.
    mutating func update(_ node: inout XMLElement, from old: [Value], to new: [Value]) throws(ChartWorkbookProblem) {
        guard old != new else { return }
        let isText = new.contains { if case .text(let text) = $0 { Double(text) == nil } else { false } }
        let index = node.children.firstIndex {
            if case .element(let child) = $0 { child.localName.hasSuffix("Ref") || child.localName.hasSuffix("Lit") } else { false }
        }
        guard let index, case .element(var data) = node.children[index] else {
            if node.localName == "tx", case .text(let text)? = new.first {
                node.children = [.element(XMLElement("c:v", text: text))]
            }
            return
        }
        guard data.localName.hasSuffix("Ref") else {
            data.setPoints(from: old, to: new, isText: isText)
            node.children[index] = .element(data)
            return
        }
        if writesLiterals {
            if node.localName == "tx", case .text(let text)? = new.first {
                node.children = [.element(XMLElement("c:v", text: text))]
                return
            }
            // The copy can be older than the cells that the model was read from, so every point is written.
            let format = data.firstChild(localName: "numCache")?.firstChild(localName: "formatCode")
            var list = XMLElement(isText ? "c:strLit" : "c:numLit", elements: isText ? [] : [format].compactMap { $0 })
            let shown = isText ? data.shownPoints(uses1904DateSystem: uses1904DateSystem) : [:]
            // Numbers that stay look as before.
            list.setPoints(from: [], to: new.enumerated().map { index, value in
                old.indices.contains(index) && old[index] == value ? shown[index].map(Value.text) ?? value : value
            }, isText: isText)
            node.children[index] = .element(list)
            return
        }
        let shown = isText ? data.shownPoints(uses1904DateSystem: uses1904DateSystem) : [:]
        changesData = true
        if let formula = data.firstChild(localName: "f")?.textContent, !formula.isEmpty, workbook != nil {
            if let written = try workbook?.write(new, over: old, at: formula, sourceCount: old.count) { data.setFormula(written) }
        }
        let prefix = data.prefix.map { $0 + ":" } ?? ""
        if data.localName == "numRef", isText { data.name = prefix + "strRef" }
        if !data.elementChildren.contains(where: { $0.localName.hasSuffix("Cache") }) {
            data.insert(XMLElement(prefix + (data.localName == "numRef" ? "numCache" : "strCache")), after: ["f"])
        }
        data.mapElements { if $0.localName.hasSuffix("Cache") { $0.setPoints(from: old, to: new, isText: isText, shown: shown) } }
        node.children[index] = .element(data)
    }
}

private extension ChartSeries {
    var points: [ChartWorkbookEditor.Value] { values.enumerated().map { blankPoints.contains($0.offset) ? .blank : .number($0.element) } }
}

extension XMLElement {
    /// Without the parts that a series of a surface cannot have.
    fileprivate mutating func keepSurfaceParts() {
        let allowed = ["idx", "order", "tx", "spPr", "cat", "val", "extLst"]
        children.removeAll { if case .element(let child) = $0 { !allowed.contains(child.localName) } else { false } }
    }

    var axisIDs: [String] { children(localName: "axId").compactMap { $0.attribute(localName: "val") } }

    /// The cells that a name, categories or values come from.
    var reference: String? {
        elementChildren.first { $0.localName.hasSuffix("Ref") }?.firstChild(localName: "f").map(\.textContent)
    }

    /// The cells of the values of a series.
    var valueReference: String? { (firstChild(localName: "val") ?? firstChild(localName: "yVal"))?.reference }

    fileprivate mutating func setFormula(_ formula: String) {
        guard localName.hasSuffix("Ref") else { return }
        mapElements { if $0.localName == "f" { $0.children = [.text(formula)] } }
    }

    /// The points of a numeric cache as the axis shows them, for a cache that becomes text.
    fileprivate func shownPoints(uses1904DateSystem: Bool) -> [Int: String] {
        guard let cache = firstChild(localName: "numCache") else { return [:] }
        let format = cache.firstChild(localName: "formatCode")?.textContent ?? "General"
        var result: [Int: String] = [:]
        for (position, point) in cache.children(localName: "pt").enumerated() {
            guard let number = point.firstChild(localName: "v").flatMap({ Double($0.textContent) }) else { continue }
            result[point.attribute(localName: "idx").flatMap(Int.init) ?? position] = ChartLabel.text(
                number, format: point.attribute(localName: "formatCode") ?? format, uses1904DateSystem: uses1904DateSystem
            )
        }
        return result
    }

    /// The same axis for texts. Without its own places and units it is a date axis.
    fileprivate mutating func becomeCategoryAxis() {
        guard localName == "dateAx" else { return }
        name = (prefix.map { $0 + ":" } ?? "") + "catAx"
        removeChildren("baseTimeUnit", "majorUnit", "majorTimeUnit", "minorUnit", "minorTimeUnit")
        insert(XMLElement("c:noMultiLvlLbl", [("val", "0")]), after: ["auto", "lblOffset", "crossAx", "crosses", "crossesAt"])
    }

    /// Changes the points of a cache or a list that differ. `shown` holds texts for the others.
    fileprivate mutating func setPoints(
        from old: [ChartPatch.Value], to new: [ChartPatch.Value], isText: Bool, shown: [Int: String] = [:]
    ) {
        let prefix = prefix.map { $0 + ":" } ?? ""
        if localName == "multiLvlStrCache" {
            // The first level is the one at the axis.
            if let index = childIndex("lvl"), case .element(var level) = children[index] {
                level.setPoints(from: old, to: new, isText: true)
                level.removeChildren("ptCount")
                children[index] = .element(level)
            }
            setValue(String(new.count), of: "ptCount", after: [])
            return
        }
        if isText, localName.hasPrefix("num") {
            name = prefix + localName.replacing("num", with: "str")
            removeChildren("formatCode")
        }
        var points: [Int: XMLElement] = [:]
        for (position, point) in children(localName: "pt").enumerated() {
            points[point.attribute(localName: "idx").flatMap(Int.init) ?? position] = point
        }
        let isEmpty = points.isEmpty
        for (index, text) in shown {
            points[index]?.removeChildren("v")
            points[index]?.insert(XMLElement(prefix + "v", text: text), after: [])
        }
        for index in new.indices where isEmpty || index >= old.count || old[index] != new[index] {
            let text = switch new[index] {
            case .number(let value): DrawingMLChartWriter.formatNumericValue(value)
            case .text(let text): text
            case .blank: ""
            }
            guard new[index] != .blank else {
                points[index] = nil
                continue
            }
            var point = points[index] ?? XMLElement(prefix + "pt", [("idx", String(index))])
            point.removeChildren("v")
            point.insert(XMLElement(prefix + "v", text: text), after: [])
            points[index] = point
        }
        if localName.hasPrefix("str") { points = points.mapValues { var point = $0; point[attribute: "formatCode"] = nil; return point } }
        let rest = elementChildren.filter { !["pt", "ptCount", "formatCode"].contains($0.localName) }.map(XMLChild.element)
        let format = firstChild(localName: "formatCode").map { [XMLChild.element($0)] } ?? []
        let count = XMLElement(prefix + "ptCount", [("val", String(new.count))])
        children = format + [.element(count)]
            + points.keys.filter { $0 < new.count }.sorted().compactMap { points[$0].map { .element($0) } } + rest
    }
}
