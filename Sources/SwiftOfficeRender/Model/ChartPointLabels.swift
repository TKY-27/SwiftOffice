import SwiftOfficeCore

/// The labels that a file gives a series and its single points (`c:dLbls`).
///
/// The model only knows whether a chart has labels. Saving keeps the rest in the chart part, so it takes no part in
/// comparisons and is not in JSON; it only makes pages look like the file.
struct ChartPointLabels: Sendable, Hashable {
    enum Part: Sendable {
        case text(String)
        /// A field such as `VALUE`, with the text that the file has for it.
        case field(String, shown: String)
    }

    struct Look: Sendable {
        var showsValue = false
        var showsPercent = false
        var showsCategory = false
        var showsSeries = false
        var showsSize = false
        /// `nil` puts a comma between the parts, and in a pie each part on a line of its own.
        var separator: String?
        /// Points.
        var fontSize: Double?
        var isBold = false
        var color: OfficeColor?
        /// `c:dLblPos`, or `nil` for the usual place in this kind of chart.
        var position: String?
        var format: String?
        /// Text of its own, in place of everything else.
        var text: [Part]?

        var isEmpty: Bool { text == nil && ![showsValue, showsPercent, showsCategory, showsSeries, showsSize].contains(true) }
    }

    private(set) var series = Look()
    private var points: [Int: Look] = [:]
    /// Texts of cells for the field `CELLRANGE`.
    private var cells: [String] = []
    /// The number format of the data.
    var sourceFormat: String?

    static func == (lhs: Self, rhs: Self) -> Bool { true }
    func hash(into hasher: inout Hasher) {}

    init() {}

    /// Labels of a series go before those of its part of the plot, and labels of a point before both.
    init(series node: XMLElement, plot: XMLElement, sourceFormat: String?) {
        self.sourceFormat = sourceFormat
        let group = Look(plot.firstChild(localName: "dLbls"), over: Look())
        let own = node.firstChild(localName: "dLbls")
        series = Look(own, over: group)
        for label in own?.children(localName: "dLbl") ?? [] {
            guard let index = label.firstChild(localName: "idx")?.attribute(localName: "val").flatMap(Int.init) else { continue }
            points[index] = Look(label, over: series)
        }
        cells = node.firstChild(localName: "extLst")?.elementChildren.lazy.compactMap { $0.firstChild(localName: "datalabelsRange") }
            .first?.firstChild(localName: "dlblRangeCache").map(DrawingMLChartReader.cachedPoints) ?? []
    }

    func look(at index: Int) -> Look { points[index] ?? series }

    func cell(at index: Int) -> String? { cells.indices.contains(index) ? cells[index] : nil }
}

private extension ChartPointLabels.Look {
    init(_ node: XMLElement?, over base: Self) {
        self = base
        guard let node else { return }
        text = nil
        func flag(_ name: String) -> Bool? {
            node.firstChild(localName: name).map { DrawingMLChartReader.parseOptionalBool($0.attribute(localName: "val")) ?? true }
        }
        guard flag("delete") != true else {
            self = Self()
            return
        }
        showsValue = flag("showVal") ?? showsValue
        showsPercent = flag("showPercent") ?? showsPercent
        showsCategory = flag("showCatName") ?? showsCategory
        showsSeries = flag("showSerName") ?? showsSeries
        showsSize = flag("showBubbleSize") ?? showsSize
        separator = node.firstChild(localName: "separator")?.textContent ?? separator
        position = node.firstChild(localName: "dLblPos")?.attribute(localName: "val") ?? position
        if let own = ChartLook.textProperties(node) {
            fontSize = ChartLook.textSize(node) ?? fontSize
            isBold = DrawingMLChartReader.parseOptionalBool(own.attribute(localName: "b")) ?? isBold
            color = own.firstChild(localName: "solidFill").flatMap(DrawingMLColorReader.read) ?? color
        }
        if let own = node.firstChild(localName: "numFmt") {
            let isLinked = DrawingMLChartReader.parseOptionalBool(own.attribute(localName: "sourceLinked")) == true
            format = isLinked ? nil : own.attribute(localName: "formatCode")
        }
        guard let words = node.firstChild(localName: "tx") else { return }
        guard let rich = words.firstChild(localName: "rich") else {
            text = [.text(words.points.joined(separator: " "))]
            return
        }
        for (index, paragraph) in rich.children(localName: "p").enumerated() {
            if index > 0 { text?.append(.text("\n")) }
            for run in paragraph.elementChildren {
                let shown = run.firstChild(localName: "t")?.textContent ?? ""
                switch run.localName {
                case "r": text = (text ?? []) + [.text(shown)]
                case "br": text = (text ?? []) + [.text("\n")]
                case "fld": text = (text ?? []) + [.field(run.attribute(localName: "type") ?? "", shown: shown)]
                default: break
                }
            }
        }
    }
}
