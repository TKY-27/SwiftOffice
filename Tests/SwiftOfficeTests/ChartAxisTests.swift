import Foundation
import SwiftOfficeCore
@testable import SwiftOfficeRender
import SwiftPPTX
import Testing

@Suite("Direction and place of chart axes")
struct ChartAxisTests {
    /// Places in a chart of 300 by 200 points, by the names of its elements.
    private struct Places {
        var frames: [String: OfficeFrame] = [:]
        var order: [String] = []

        init(_ chart: OfficeChart) throws {
            var budget = 10_000
            let element = ChartElement(chart, frame: .pt(x: 0, y: 0, width: 300, height: 200))
            for element in try VisualElements.expandChart(element, theme: .office, remaining: &budget) {
                guard let frame = element.frame else { continue }
                let name: String? = switch element {
                case .shape(let shape): shape.name
                case .textBox(let box): box.name
                case .connector(let line): line.name
                default: nil
                }
                guard let name else { continue }
                frames[name] = frame
                order.append(name)
            }
        }

        subscript(_ name: String) -> (x: Double, y: Double) {
            get throws {
                let frame = try #require(frames[name], "\(name) is not there")
                return (frame.midX.points, frame.midY.points)
            }
        }
    }

    private static let chart = OfficeChart(
        .barClustered, categories: ["A", "B", "C"],
        series: [ChartSeries(name: "One", values: [10, 20, 30]), ChartSeries(name: "Two", values: [15, 5, 25])]
    )

    private static func chart(_ kind: ChartKind, _ change: (inout OfficeChart) -> Void = { _ in }) -> OfficeChart {
        var chart = chart
        chart.kind = kind
        if [.scatter, .scatterLines, .bubble].contains(kind) { for index in 0..<2 { chart.series[index].xValues = [1, 4, 9] } }
        change(&chart)
        return chart
    }

    @Test func barsStartAtTheBottomUnlessReversed() throws {
        for (isReversed, sign) in [(false, -1.0), (true, 1)] {
            let places = try Places(Self.chart(.barClustered) { $0.reversesCategories = isReversed })
            #expect(try (places["CatLabel_1"].y - places["CatLabel_0"].y) * sign > 10)
            #expect(try (places["Bar_0_2"].y - places["Bar_0_1"].y) * sign > 10)
            #expect(try (places["Bar_1_0"].y - places["Bar_0_0"].y) * sign > 1, "series follow each other the same way")
            #expect(try abs(places["Bar_0_0"].y + places["Bar_1_0"].y - 2 * places["CatLabel_0"].y) < 0.1)
            #expect(try (places["ValTick_0"].y - places["CatLabel_1"].y) * sign < 0, "values stand where categories start")
        }
        let stacked = try Places(Self.chart(.barStacked))
        #expect(try stacked["BarStack_0_0"].y > stacked["BarStack_0_2"].y && stacked["BarStack_0_0"].x < stacked["BarStack_1_0"].x)
    }

    @Test("Everything but bars starts at the left", arguments: [
        (ChartKind.columnClustered, "Col_0_"), (.columnStacked, "ColStack_0_"), (.line, "DataLabel_0_"),
        (.area, "DataLabel_0_"), (.scatter, "ScatterPt_0_")
    ])
    func otherCharts(kind: ChartKind, name: String) throws {
        for (isReversed, sign) in [(false, 1.0), (true, -1)] {
            let places = try Places(Self.chart(kind) { ($0.reversesCategories, $0.showsDataLabels) = (isReversed, true) })
            let isXY = kind == .scatter
            #expect(try (places["\(name)1"].x - places["\(name)0"].x) * sign > 10)
            let (labels, values) = isXY ? ("ScatterXTick_", "ScatterYTick_0") : ("CatLabel_", "YTick_0")
            #expect(try (places["\(labels)1"].x - places["\(labels)0"].x) * sign > 10)
            #expect(try (places["\(labels)1"].x - places[values].x) * sign > 0, "values stand where categories start")
        }
    }

    @Test func reversedValuesHangFromTheTop() throws {
        for kind in [ChartKind.columnClustered, .columnStacked, .line, .area, .areaStacked, .scatterLines] {
            let isXY = kind == .scatterLines
            let (values, labels) = isXY ? ("ScatterYTick_", "ScatterXTick_1") : ("YTick_", "CatLabel_1")
            let usual = try Places(Self.chart(kind)), turned = try Places(Self.chart(kind) { $0.axes.reversesValues = true })
            #expect(try usual[values + "0"].y > usual[values + "1"].y && usual[labels].y > usual[values + "0"].y)
            #expect(try turned[values + "0"].y < turned[values + "1"].y && turned[labels].y < turned[values + "0"].y, "\(kind)")
        }
        let bars = try Places(Self.chart(.barClustered) { $0.axes.reversesValues = true })
        #expect(try bars["ValTick_0"].x > bars["ValTick_1"].x && bars["CatLabel_0"].x > bars["Bar_0_2"].x)
        #expect(try #require(bars.frames["Bar_0_0"]).maxX == #require(bars.frames["Bar_0_2"]).maxX, "bars start at the right")
        let labelled = try Places(Self.chart(.columnClustered) { ($0.axes.reversesValues, $0.showsDataLabels) = (true, true) })
        #expect(try labelled["DataLabel_0_0"].y > labelled["Col_0_0"].y)
    }

    @Test func axesStandWhereTheyCross() throws {
        func places(_ kind: ChartKind = .columnClustered, _ change: (inout OfficeChart) -> Void) throws -> Places {
            try Places(Self.chart(kind, change))
        }
        #expect(try places { $0.axes.valueAxisCrosses = .max }["YTick_0"].x > 250)
        #expect(try places { ($0.axes.valueAxisCrosses, $0.reversesCategories) = (.max, true) }["YTick_0"].x < 50)
        #expect(try places(.barClustered) { $0.axes.valueAxisCrosses = .max }["ValTick_0"].y < 20)
        #expect(try places { $0.primaryAxisCrosses = .max }["CatLabel_0"].y < 20)
        let inner = try places { ($0.axes.valueAxisCrossesAt, $0.look.valueLine) = (2, ChartLook.thinLine) }
        #expect(try inner["ValueAxis"].x > inner["Col_1_0"].x && inner["ValueAxis"].x < inner["Col_0_1"].x, "before the second category")
        #expect(try places { $0.primaryAxisCrossesAt = 20 }["CatLabel_0"].y < 120, "labels stand below the axis within the plot")
        // Labels at the axis are on top of the bars, those at an end are out of their way.
        let below = Self.chart(.columnClustered) { $0.series[0].values[1] = -20 }
        let atAxis = try Places(below)
        #expect(try #require(atAxis.order.firstIndex(of: "CatLabel_1")) > #require(atAxis.order.firstIndex(of: "Col_0_1")))
        #expect(try atAxis["CatLabel_1"].y < atAxis["YTick_0"].y - 10)
        for (labels, isBelow) in [(ChartAxisLayout.Labels.low, true), (.high, false)] {
            var chart = below
            chart.axes.categoryLabels = labels
            let places = try Places(chart)
            #expect(try (places["CatLabel_1"].y > places["YTick_0"].y) == isBelow)
        }
        for hidden in [ChartAxisLayout.Labels.none, .deleted] {
            for kind in [ChartKind.columnClustered, .barClustered, .scatter] {
                let bare = try places(kind) { ($0.axes.categoryLabels, $0.axes.valueLabels) = (hidden, hidden) }
                #expect(!bare.frames.keys.contains { $0.contains("Tick_") || $0.hasPrefix("CatLabel") })
            }
        }
    }

    @Test func theSecondAxisStandsOpposite() throws {
        for isReversed in [false, true] {
            let places = try Places(Self.chart(.columnClustered) {
                ($0.series[1].usesSecondaryAxis, $0.reversesCategories, $0.axes.reversesSecondaryValues) = (true, isReversed, true)
            })
            #expect(try (places["SecYTick_0"].x > places["YTick_0"].x) != isReversed)
            #expect(try places["SecYTick_0"].y < places["SecYTick_1"].y && places["YTick_0"].y > places["YTick_1"].y)
        }
    }

    @Test func legendsAtTheSideFollowTheChart() throws {
        func labels(_ kind: ChartKind, _ position: ChartLegendPosition, isReversed: Bool = false) -> [String] {
            VisualElements.buildLegendEntries(for: Self.chart(kind) { ($0.legendPosition, $0.reversesCategories) = (position, isReversed) })
                .map(\.label)
        }
        #expect(labels(.barClustered, .right) == ["Two", "One"] && labels(.barClustered, .left, isReversed: true) == ["One", "Two"])
        #expect(labels(.columnStacked, .right) == ["Two", "One"] && labels(.areaStacked, .left) == ["Two", "One"])
        #expect(labels(.columnClustered, .right) == ["One", "Two"] && labels(.barStacked, .right) == ["One", "Two"])
        for kind in [ChartKind.barClustered, .columnStacked] { #expect(labels(kind, .bottom) == ["One", "Two"]) }
        let mixed = Self.chart(.columnStacked) {
            $0.legendPosition = .right
            $0.series.append(ChartSeries(name: "Line", values: [1, 2, 3], seriesKind: .line))
        }
        #expect(VisualElements.buildLegendEntries(for: mixed).map(\.label) == ["Two", "One", "Line"])
    }

    // MARK: - Files

    private static func axes(category: String = "", value: String = "", crosses: String = "<c:crosses val=\"autoZero\"/>") -> String {
        """
        <c:catAx><c:axId val="1"/>\(category)<c:crossAx val="2"/>\(crosses)</c:catAx><c:valAx><c:axId val="2"/>\(value)</c:valAx>
        """
    }

    private static func root(_ axes: String, type: String = "<c:barDir val=\"bar\"/>") throws -> SwiftOfficeCore.XMLElement {
        try XMLTreeParser.parse(Data("""
        <c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart"><c:chart><c:plotArea><c:barChart>\(type)<c:ser>\
        <c:idx val="0"/><c:order val="0"/><c:val><c:numLit><c:pt idx="0"><c:v>4</c:v></c:pt><c:pt idx="1"><c:v>8</c:v></c:pt></c:numLit>\
        </c:val></c:ser><c:axId val="1"/><c:axId val="2"/></c:barChart>\(axes)</c:plotArea></c:chart></c:chartSpace>
        """.utf8), partName: "chart1.xml", limits: .standard).root
    }

    private static let reversed = "<c:scaling><c:orientation val=\"maxMin\"/></c:scaling>"

    @Test func filesSayHowAxesRun() throws {
        let plain = try #require(DrawingMLChartReader.read(Self.root(Self.axes())))
        var usual = ChartAxisLayout()
        usual.blanks = .zero
        (usual.categoryTicks.major, usual.valueTicks.major) = (.outside, .outside)
        #expect(!plain.reversesCategories && plain.axes == usual)
        let chart = try #require(DrawingMLChartReader.read(Self.root(Self.axes(
            category: Self.reversed + "<c:delete/>",
            value: Self.reversed + "<c:tickLblPos val=\"high\"/><c:crossAx val=\"1\"/><c:crossesAt val=\"2\"/>"
        ))))
        #expect(chart.reversesCategories && chart.axes.reversesValues && chart.axes.valueLabels == .high)
        #expect(chart.axes.categoryLabels == .deleted && chart.axes.valueAxisCrossesAt == 2)
        #expect(chart.primaryAxisCrossesAt == nil, "the second category is no height for the bars to start at")
        let made = DrawingMLChartWriter.buildChartDocument(for: chart, workbookRelId: nil).root
        let again = try #require(DrawingMLChartReader.read(made))
        #expect(again.axes == chart.axes && again.reversesCategories)
        #expect(try JSONDecoder().decode(OfficeChart.self, from: JSONEncoder().encode(chart)) == chart)
        for kind in [ChartKind.scatter, .columnClustered] {
            var other = Self.chart(kind) { $0.series[1].usesSecondaryAxis = kind != .scatter }
            other.axes = ChartAxisLayout(reversesValues: true, valueAxisCrosses: .max, categoryLabels: .low, valueLabels: .none)
            if kind != .scatter { (other.axes.reversesSecondaryValues, other.axes.secondaryValueLabels) = (true, .deleted) }
            let read = try #require(DrawingMLChartReader.read(DrawingMLChartWriter.buildChartDocument(for: other, workbookRelId: nil).root))
            #expect(read.axes == other.axes, "\(kind)")
        }
    }

    @Test func editsKeepAndChangeTheDirection() throws {
        let value = Self.reversed + "<c:crosses val=\"max\"/>"
        let full = "<c:scaling><c:logBase val=\"2\"/><c:orientation val=\"minMax\"/><c:max val=\"9\"/></c:scaling>"
        for category in ["", "<c:scaling/>", Self.reversed, full] {
            let root = try Self.root(Self.axes(category: category, value: value))
            let old = try #require(DrawingMLChartReader.read(root))
            let changes: [(Bool, String?)] = [
                (old.reversesCategories, "New"), (!old.reversesCategories, nil), (!old.reversesCategories, "New")
            ]
            for (isReversed, title) in changes {
                var new = old
                (new.title, new.reversesCategories) = (title, isReversed)
                let saved = new.literalEdit(of: root, from: old)
                let read = try #require(DrawingMLChartReader.read(saved))
                #expect(read.reversesCategories == isReversed && read.title == title && read.axes == old.axes)
                let scaling = saved.firstChild(localName: "chart")?.firstChild(localName: "plotArea")?
                    .firstChild(localName: "catAx")?.firstChild(localName: "scaling")
                let names = scaling?.elementChildren.map { $0.localName } ?? []
                #expect(names.contains("max") == category.contains("c:max"))
                #expect(names == ["logBase", "orientation", "max"].filter(names.contains), "in the order of the schema")
            }
        }
    }

    @Test func charactersOfJSONStayTheSameByDefault() throws {
        let encoder = JSONEncoder()
        let plain = String(decoding: try encoder.encode(Self.chart), as: UTF8.self)
        #expect(!plain.contains("reversesCategories"))
        let reversed = Self.chart(.barClustered) { $0.reversesCategories = true }
        #expect(try JSONDecoder().decode(OfficeChart.self, from: encoder.encode(reversed)) == reversed)
        #expect(OfficeChart(.barClustered, series: [], reversesCategories: true).reversesCategories)
    }

    @Test("Places no axis can have", arguments: ["1e308", "-1e308", "nan", "inf", "-7", "0", "99999999999999999999", "x"])
    func hostilePlaces(value: String) throws {
        let crossing = "<c:crossesAt val=\"\(value)\"/>"
        for type in ["bar", "col"] {
            let root = try Self.root(Self.axes(value: crossing, crosses: crossing), type: "<c:barDir val=\"\(type)\"/>")
            let chart = try #require(DrawingMLChartReader.read(root))
            for kind in ChartKind.allCases {
                for count in 0...2 {
                    var chart = chart
                    (chart.kind, chart.reversesCategories, chart.axes.reversesValues) = (kind, true, true)
                    chart.categories = Array(chart.categories.prefix(count))
                    chart.series[0].values = Array(chart.series[0].values.prefix(count))
                    for frame in try Places(chart).frames.values {
                        #expect(abs(frame.x.points) < 10_000 && abs(frame.maxX.points) < 10_000 && abs(frame.maxY.points) < 10_000)
                    }
                }
            }
        }
    }
}
