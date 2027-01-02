import Foundation
import SwiftOfficeCore
import SwiftXLSX
@testable import SwiftOfficeRender
import Testing

/// Steps, sizes and shapes of charts as PowerPoint for Mac 16 draws them. The numbers were read from its pictures.
@Suite("Look of charts")
struct ChartLookTests {
    private typealias Drawn = ChartScaleTests.Drawn

    private static func read(_ chart: OfficeChart, _ changes: [(String, String)] = []) throws -> OfficeChart {
        try #require(DrawingMLChartReader.read(ChartScaleTests.part(chart, changes)))
    }

    private static func line(_ values: [Double], _ kind: ChartKind = .line) -> OfficeChart {
        OfficeChart(kind, categories: values.indices.map { "C\($0)" }, series: [ChartSeries(name: "S", values: values)])
    }

    struct Axis: CustomStringConvertible, CustomTestArgumentEncodable {
        let data: (Double, Double)
        var length = 200.0
        var font = 10.0
        var isHorizontal = false
        var limits = ChartAxisScale()
        /// First value, last value and step.
        let expected: (Double, Double, Double)

        var description: String {
            let dir = isHorizontal ? " horizontal" : ""
            let bounds = [limits.minimum.map { "min \($0)" }, limits.maximum.map { "max \($0)" }]
                .compactMap { $0 }.joined(separator: ", ")
            let suffix = bounds.isEmpty ? "" : " (\(bounds))"
            return "\(data) on \(length) pt\(dir) with \(font) pt\(suffix)"
        }

        func encodeTestArgument(to encoder: some Encoder) throws {
            var container = encoder.singleValueContainer()
            let extra = [limits.majorUnit.map { "unit \($0)" }, limits.logarithmBase.map { "log \($0)" }]
                .compactMap { $0 }.joined(separator: ", ")
            try container.encode("\(description) [\(extra)] -> \(expected)")
        }
    }

    @Test(arguments: [
        // The height of the plot decides between steps of 5, 2 and 1.
        Axis(data: (3, 8), length: 50, expected: (0, 10, 5)), Axis(data: (3, 8), length: 60, expected: (0, 10, 2)),
        Axis(data: (3, 8), length: 100, expected: (0, 10, 2)), Axis(data: (3, 8), length: 110, expected: (0, 9, 1)),
        Axis(data: (3, 8), length: 400, expected: (0, 9, 1)), Axis(data: (20, 37), length: 60, expected: (0, 40, 10)),
        Axis(data: (20, 37), length: 100, expected: (0, 40, 5)),
        // At least 5 % stay free, and there are at most ten steps.
        Axis(data: (4.75, 9.5), expected: (0, 10, 1)), Axis(data: (4.8, 9.6), expected: (0, 12, 2)),
        Axis(data: (11.5, 23), expected: (0, 25, 5)), Axis(data: (47.5, 95), expected: (0, 100, 10)),
        Axis(data: (48, 96), expected: (0, 120, 20)), Axis(data: (617, 1_234), expected: (0, 1_400, 200)),
        Axis(data: (0.85, 1.7), expected: (0, 1.8, 0.2)), Axis(data: (5, 5), expected: (0, 6, 1)),
        Axis(data: (0, 0), expected: (0, 1, 0.1)),
        // Larger letters need more room.
        Axis(data: (3, 8), length: 80, font: 8, expected: (0, 9, 1)), Axis(data: (3, 8), length: 80, font: 12, expected: (0, 10, 2)),
        Axis(data: (3, 8), length: 80, font: 14, expected: (0, 10, 5)), Axis(data: (3, 8), length: 160, font: 14, expected: (0, 9, 1)),
        Axis(data: (3, 8), length: 200, font: 18, expected: (0, 10, 2)), Axis(data: (3, 8), length: 240, font: 18, expected: (0, 9, 1)),
        // Data in the upper sixth does not start at 0.
        Axis(data: (85, 97), expected: (78, 98, 2)), Axis(data: (83, 100), expected: (0, 120, 20)),
        Axis(data: (84, 100), expected: (75, 105, 5)), Axis(data: (95, 100), expected: (92, 101, 1)),
        Axis(data: (1_000, 1_010), expected: (994, 1_012, 2)),
        Axis(data: (-20, 70), expected: (-30, 80, 10)), Axis(data: (-8, -3), expected: (-9, 0, 1)),
        Axis(data: (-97, -85), expected: (-98, -78, 2)), Axis(data: (-5, 95), expected: (-20, 100, 20)),
        // Steps count from a limit of the file.
        Axis(data: (80, 150), limits: .init(minimum: 50, maximum: 200), expected: (50, 200, 20)),
        Axis(data: (80, 150), length: 100, limits: .init(minimum: -5, maximum: 40), expected: (-5, 40, 10)),
        Axis(data: (80, 150), limits: .init(minimum: -5, maximum: 40), expected: (-5, 40, 5)),
        Axis(data: (80, 150), limits: .init(minimum: 50), expected: (50, 170, 20)),
        Axis(data: (80, 150), length: 100, limits: .init(maximum: 200), expected: (0, 200, 50)),
        // Numbers beside each other need more room than numbers above each other.
        Axis(data: (3, 8), length: 60, isHorizontal: true, expected: (0, 10, 10)),
        Axis(data: (3, 8), length: 200, isHorizontal: true, expected: (0, 10, 5)),
        Axis(data: (20_000, 80_000), length: 320, isHorizontal: true, expected: (0, 100_000, 20_000)),
        Axis(data: (3, 8), length: 400, isHorizontal: true, expected: (0, 9, 1))
    ])
    func axesHaveTheStepsOfPowerPoint(axis: Axis) {
        var look = ChartLook(new: .line)
        // The measured charts say how large their plot is.
        (look.valueSize, look.hasPlotLayout) = (axis.font, true)
        let scale = VisualElements.computeAxisScale(
            minData: axis.data.0, maxData: axis.data.1, options: axis.limits,
            room: look.steps(along: .pt(axis.length), isHorizontal: axis.isHorizontal)
        )
        let found = [scale.min, scale.max, scale.step], expected = [axis.expected.0, axis.expected.1, axis.expected.2]
        #expect(zip(found, expected).allSatisfy { abs($0 - $1) < 1e-6 }, "\(found)")
    }

    /// New charts are saved with the look that their pages have.
    @Test(arguments: ChartKind.allCases)
    func newChartsLookLikeTheirFile(kind: ChartKind) throws {
        var chart = Self.line([3, 8, -2], kind)
        chart.title = "T"
        if kind == .stock { chart.series += [ChartSeries(name: "Low", values: [1, 2, -4]), ChartSeries(name: "Close", values: [2, 2, -3])] }
        let read = try Self.read(chart)
        var look = chart.look, saved = read.look
        // The file has a number where a new chart has the usual one.
        switch kind {
        case .columnStacked, .columnPercentStacked, .barStacked, .barPercentStacked: #expect(saved.bars.overlap == 1)
        case .columnClustered, .barClustered: #expect(saved.bars.overlap == 0)
        default: break
        }
        (look.bars.overlap, look.secondaryBars.overlap, saved.bars.overlap, saved.secondaryBars.overlap) = (nil, nil, nil, nil)
        if [.pie, .doughnut].contains(kind) {
            (look.valueGrid, look.categoryLine, saved.valueGrid, saved.categoryLine) = (nil, nil, nil, nil)
        }
        #expect(saved.rangeMarks.count == (kind == .stock ? 1 : 0))
        saved.rangeMarks = [:]
        #expect(look == saved)
        let (before, after) = (try Drawn(chart), try Drawn(read))
        #expect(before.frames == after.frames)
    }

    @Test func explicitMissingSheetDoesNotUseFirstSheet() throws {
        let book = Workbook(sheets: [Worksheet(name: "First", rows: [[42], [17]])])
        let lookup = try #require(DrawingMLChartWorkbookCodec.makeLookup(workbookData: book.data()))
        #expect(lookup("$A$1:$A$2") == ["42", "17"])
        #expect(lookup("'First'!$A$1") == ["42"])
        #expect(lookup("'Missing'!$A$1").isEmpty)
        #expect(lookup("First!$A$1,Missing!$A$2").isEmpty)
    }

    @Test func linearScRGBIsConvertedToSRGB() throws {
        let xml = #"<fill><scrgbClr r="50000" g="50%" b="100000"/></fill>"#
        let root = try XMLTreeParser.parse(Data(xml.utf8)).root
        #expect(DrawingMLColorReader.read(root) == .rgb(188, 188, 255))
    }

    private func draw(_ chart: OfficeChart) throws -> [PageElement] {
        var budget = 1_000
        let element = ChartElement(chart, frame: .pt(x: 0, y: 0, width: 300, height: 200))
        return try VisualElements.expandChart(element, theme: .office, remaining: &budget)
    }

    @Test func combinationChartDrawsBothColumnsAndALine() throws {
        let series = [
            ChartSeries(name: "Line", values: [2, 4, 1], seriesKind: .line),
            ChartSeries(name: "Columns", values: [1, 2, 3], seriesKind: .columnClustered)
        ]
        let chart = OfficeChart(.line, categories: ["A", "B", "C"], series: series, legendPosition: .none)
        for version in [chart, try Self.read(chart)] {
            let elements = try draw(version)
            let bars = elements.compactMap { element -> OfficeFrame? in
                guard case .shape(let shape) = element, shape.geometry == .rectangle else { return nil }
                return shape.frame
            }.sorted { $0.x < $1.x }
            try #require(bars.count == 3)
            #expect(bars[0].height < bars[1].height && bars[1].height < bars[2].height)
            let segments = elements.compactMap { element -> OfficeFrame? in
                guard case .connector(let line) = element, line.frame.height > .zero, line.frame.width > .zero else { return nil }
                return line.frame
            }
            let first = try #require(segments.first)
            let last = try #require(segments.last)
            #expect(abs(first.x.points - bars[0].midX.points) < 0.1)
            #expect(abs(last.maxX.points - bars[2].midX.points) < 0.1)
        }
    }

    @Test func doughnutRendersConcentricRingsWithIndependentSlices() throws {
        let series = [ChartSeries(name: "Inner", values: [1, 1]), ChartSeries(name: "Outer", values: [1, 3])]
        let chart = OfficeChart(.doughnut, categories: ["A", "B"], series: series, legendPosition: .none)
        for version in [chart, try Self.read(chart)] {
            let arcs = try draw(version).compactMap { element -> AutoShape? in
                guard case .shape(let shape) = element, shape.geometry == "blockArc" else { return nil }
                return shape
            }
            let rings = Dictionary(grouping: arcs, by: \.frame.width).sorted { $0.key < $1.key }
            try #require(rings.count == 2)
            #expect(Set(arcs.map { $0.frame.midX }).count == 1)
            #expect(Set(arcs.map { $0.frame.midY }).count == 1)
            for (ring, expected) in zip(rings, [[180, 180], [90, 270]]) {
                let sweeps = try ring.value.map { arc in
                    let start = try #require(arc.adjustments["adj1"])
                    let end = try #require(arc.adjustments["adj2"])
                    return (end - start) / 60_000
                }
                #expect(sweeps.sorted() == expected)
            }
        }
    }

    /// In a chart of 230 by 170 points without a layout, PowerPoint takes steps of 20 and not of 10 for data up to 80.
    @Test func stepsAreFewerWithoutALayout() throws {
        var budget = 1_000
        let series = ChartSeries(name: "S", values: [30, 80])
        let chart = OfficeChart(.columnClustered, title: "T", categories: ["A", "B"], series: [series], legendPosition: .none)
        let element = ChartElement(chart, frame: .pt(x: 0, y: 0, width: 230, height: 170))
        let ticks = try VisualElements.expandChart(element, theme: .office, remaining: &budget).compactMap { element -> String? in
            if case .textBox(let box) = element, box.name?.hasPrefix("YTick_") == true { box.text.plainText } else { nil }
        }
        #expect(ticks == ["0", "20", "40", "60", "80", "100"])
    }

    @Test func barsHaveTheirBreadth() throws {
        var chart = OfficeChart(.columnClustered, categories: ["A", "B"], series: [
            ChartSeries(name: "S", values: [3, 8]), ChartSeries(name: "T", values: [5, 6])
        ])
        func bars(_ changes: [(String, String)]) throws -> (first: OfficeFrame, second: OfficeFrame, slot: Double) {
            let frames = try Drawn(Self.read(chart, changes)).frames
            let (first, second, next) = (try #require(frames["Col_0_0"]), try #require(frames["Col_1_0"]), try #require(frames["Col_0_1"]))
            return (first, second, (next.x - first.x).points)
        }
        let gap = "<c:gapWidth val=\"150\"/>"
        let usual = try bars([(gap, "")])
        #expect(abs(usual.first.width.points * 3.5 - usual.slot) < 0.01 && abs((usual.first.maxX - usual.second.x).points) < 0.01)
        let wide = try bars([(gap, "<c:gapWidth val=\"0\"/><c:overlap val=\"50\"/>")])
        #expect(abs(wide.first.width.points * 1.5 - wide.slot) < 0.01)
        #expect(abs((wide.second.x - wide.first.x).points - wide.first.width.points / 2) < 0.01)
        // Without an overlap in the file, the parts of a stack stand beside each other.
        chart.kind = .columnStacked
        let apart = try Drawn(Self.read(chart, [("<c:overlap val=\"100\"/>", "")])).frames
        #expect(try #require(apart["ColStack_0_0"]).maxX.points - #require(apart["ColStack_1_0"]).x.points < 0.01)
        let above = try Drawn(chart).frames
        #expect(above["ColStack_0_0"]?.x == above["ColStack_1_0"]?.x)
    }

    @Test func markersFollowTheSeries() throws {
        let chart = Self.line([3, 8, 5]), none = "<c:marker><c:symbol val=\"none\"/></c:marker>"
        #expect(try Drawn(chart).count("Marker_") == 0)
        // Whether the plot has markers does not matter.
        for plot in ["<c:marker val=\"1\"/>", "<c:marker val=\"0\"/>", ""] {
            #expect(try Drawn(Self.read(chart, [(none, ""), ("<c:marker val=\"1\"/>", plot)])).count("Marker_") == 3)
        }
        let large = "<c:marker><c:symbol val=\"square\"/><c:size val=\"12\"/></c:marker>"
        let frame = try Drawn(Self.read(chart, [(none, large)])).frames["Marker_0_1"]
        #expect(frame?.width == .pt(12) && frame?.height == .pt(12))
        let legend = try Drawn(Self.read(chart, [(none, large)]))
        #expect(legend.count("LegendMarker_") == 1 && legend.count("LegendSwatch_") == 1)
    }

    @Test func linesAreSmoothUnlessTheFileSaysNo() throws {
        let chart = Self.line([3, 8, 5])
        func points(_ changes: [(String, String)]) throws -> [OfficePoint] {
            let elements = try draw(Self.read(chart, changes))
            var result: [OfficePoint] = []
            for case .connector(let line) in elements where line.frame.width > .zero && line.frame.height > .zero {
                let frame = line.frame
                let start = OfficePoint(x: frame.x, y: line.isFlippedVertically ? frame.maxY : frame.y)
                if result.isEmpty { result.append(start) }
                #expect(result.last == start)
                result.append(OfficePoint(x: frame.maxX, y: line.isFlippedVertically ? frame.y : frame.maxY))
            }
            return result
        }

        let straight = try points([])
        try #require(straight.count == 3)
        let curve = try points([("<c:smooth val=\"0\"/>", "")])
        #expect(curve.first == straight.first && curve.last == straight.last)
        #expect(curve.contains(straight[1]))
        for (a, b) in zip(straight, straight.dropFirst()) {
            let slope = (b.y - a.y).points / (b.x - a.x).points
            #expect(curve.contains { point in
                point.x > a.x && point.x < b.x && abs((point.y - a.y).points - slope * (point.x - a.x).points) > 0.1
            })
        }
    }

    @Test(arguments: ["nan", "inf", "-1e308", "1e308", ""])
    func strangeNumbersDoNotStopAChart(number: String) throws {
        let size = "<c:txPr><a:p><a:pPr><a:defRPr sz=\"\(number)\"/></a:pPr></a:p></c:txPr>"
        for kind in [ChartKind.columnClustered, .columnStacked, .line, .scatter] {
            var changes = [("</c:legend>", "</c:legend>\(size)"), ("w=\"9525\"", "w=\"\(number)\"")]
            switch kind {
            case .line: changes += [("w=\"28575\"", "w=\"\(number)\""), ("<c:symbol val=\"none\"/>", "<c:size val=\"\(number)\"/>")]
            case .scatter: changes.append(("<c:size val=\"6\"/>", "<c:size val=\"\(number)\"/>"))
            default: changes.append(("<c:gapWidth val=\"150\"/>", "<c:gapWidth val=\"\(number)\"/><c:overlap val=\"\(number)\"/>"))
            }
            let chart = try Self.read(Self.line([3, 8, -5], kind), changes)
            let page = OfficePage(size: OfficeSize(width: .pt(300), height: .pt(200)), elements: [
                .chart(ChartElement(chart, frame: .pt(x: 0, y: 0, width: 300, height: 200)))
            ])
            for format in [OfficeExportFormat.pdf, .svg, .png(scale: 0.5)] { #expect(try !page.export(format).isEmpty) }
            #expect(try !page.softwarePNGData(scale: 0.5).isEmpty)
        }
    }

    @Test func labelsHaveTheirColorAndLines() throws {
        var chart = OfficeChart(.pie, categories: ["South", "North"], series: [ChartSeries(name: "S", values: [30, 70])])
        chart.showsPercentDataLabels = true
        let names = ("<c:showCatName val=\"0\"/>", "<c:showCatName val=\"1\"/>")
        #expect(try Drawn(Self.read(chart, [names])).labels("PieLabel_") == ["South\n30%", "North\n70%"])
        var budget = 1_000
        let elements = try VisualElements.expandChart(
            ChartElement(chart, frame: .pt(x: 0, y: 0, width: 300, height: 200)), theme: .office, remaining: &budget
        )
        for case .textBox(let box) in elements where box.name?.hasPrefix("PieLabel_") == true {
            #expect(box.text.paragraphs[0].runs[0].style.color == .scheme(.text1) && box.text.paragraphs[0].runs[0].style.isBold == nil)
        }
        for case .shape(let shape) in elements where shape.geometry == "pie" { #expect(shape.stroke == nil) }
    }

    /// Twelve months on slots of 40, 16 and 11 points, and four names that fit in several lines.
    @Test func categoryLabelsTurn() {
        let months = [
            "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"
        ]
        func labels(_ names: [String], slot: Double) -> (angle: Double, count: Int, lines: Int) {
            let chart = OfficeChart(.columnClustered, categories: names, series: [ChartSeries(name: "S", values: names.map { _ in 1 })])
            let axis = VisualElements.CategoryAxis(chart, count: names.count)
            let result = VisualElements.categoryLabels(axis, slot: slot, fontSize: 10, room: 50)
            return (result.angle, result.labels.count, result.labels.map { $0.text.split(separator: "\n").count }.max() ?? 0)
        }
        #expect(labels(months, slot: 40) == (45, 12, 1) && labels(months, slot: 16.2) == (90, 12, 1))
        #expect(labels(months, slot: 11.2) == (45, 6, 1) && labels(months, slot: 7) == (90, 6, 1))
        #expect(labels(["Northern region", "Southern coast area", "East", "Western islands and coast"], slot: 48) == (0, 4, 3))
        #expect(labels(["A", "B"], slot: 48) == (0, 2, 1))
    }
}
