import Foundation
import SwiftDOCX
import SwiftOfficeCore
@testable import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX
import Testing

/// What a chart part says about its axes, labels and blank points, and where that ends up in a chart of 300 by 200 points.
@Suite("Scales, dates, labels and blanks of charts")
struct ChartScaleTests {
    struct Drawn {
        var texts: [(name: String, text: String, frame: OfficeFrame)] = []
        var frames: [String: OfficeFrame] = [:]

        init(_ chart: OfficeChart) throws {
            var budget = 100_000
            for element in try VisualElements.expandChart(
                ChartElement(chart, frame: .pt(x: 0, y: 0, width: 300, height: 200)), theme: .office, remaining: &budget
            ) {
                switch element {
                case .shape(let shape): frames[shape.name ?? ""] = shape.frame
                case .connector(let line): frames[line.name ?? ""] = element.frame
                case .textBox(let box):
                    texts.append((box.name ?? "", box.text.plainText, box.frame))
                    frames[box.name ?? ""] = box.frame
                default: break
                }
            }
        }

        func labels(_ prefix: String) -> [String] { texts.filter { $0.name.hasPrefix(prefix) }.map(\.text) }
        func count(_ prefix: String) -> Int { frames.keys.count { $0.hasPrefix(prefix) } }
        func x(_ name: String) throws -> Double { try #require(frames[name], "\(name)").midX.points }
        func y(_ name: String) throws -> Double { try #require(frames[name], "\(name)").midY.points }
    }

    /// The part that the package writes for a chart, with other text in some places.
    static func part(_ chart: OfficeChart, _ changes: [(String, String)] = []) throws -> SwiftOfficeCore.XMLElement {
        var text = try XMLWriter.serializeToString(DrawingMLChartWriter.buildChartDocument(for: chart, workbookRelId: nil))
        for (old, new) in changes {
            try #require(text.contains(old), "\(old)")
            text = text.replacingOccurrences(of: old, with: new)
        }
        return try XMLTreeParser.parse(Data(text.utf8), partName: "chart1.xml", limits: .standard).root
    }

    static func read(_ chart: OfficeChart, _ changes: [(String, String)] = []) throws -> OfficeChart {
        withPoints(try #require(DrawingMLChartReader.read(part(chart, changes))))
    }

    /// New lines have no markers. These tests look for the points.
    private static func withPoints(_ chart: OfficeChart) -> OfficeChart {
        var chart = chart
        for index in chart.series.indices where !chart.kind.isXY { chart.series[index].looks.marker = ChartMarker(symbol: "circle") }
        return chart
    }

    static func line(_ values: [Double], _ kind: ChartKind = .line, blanks: Set<Int> = []) -> OfficeChart {
        let series = ChartSeries(name: "S", values: values, blankPoints: blanks)
        return withPoints(OfficeChart(kind, categories: values.indices.map { "C\($0)" }, series: [series]))
    }

    // MARK: Limits

    @Test func axesHaveTheLimitsAndStepsOfTheFile() throws {
        for kind in [ChartKind.line, .columnClustered, .barClustered, .area, .columnStacked] {
            var chart = Self.line([-20, 45, 130], kind)
            chart.valueAxisScale = ChartAxisScale(minimum: -50, maximum: 100, majorUnit: 50)
            let read = try Self.read(chart)
            #expect(read.valueAxisScale == chart.valueAxisScale)
            #expect(try Drawn(read).labels(kind == .barClustered ? "ValTick_" : "YTick_") == ["-50", "0", "50", "100"], "\(kind)")
        }
        var cities = OfficeChart(.scatter, series: [ChartSeries(name: "S", values: [31, -23], xValues: [121, -46])])
        cities.xAxisScale = ChartAxisScale(minimum: -180, maximum: 180, majorUnit: 60)
        cities.valueAxisScale = ChartAxisScale(minimum: -90, maximum: 90, majorUnit: 30)
        let drawn = try Drawn(Self.read(cities))
        #expect(drawn.labels("ScatterXTick_") == ["-180", "-120", "-60", "0", "60", "120", "180"])
        #expect(drawn.labels("ScatterYTick_") == ["-90", "-60", "-30", "0", "30", "60", "90"])
    }

    @Test func aFixedStartCarriesTheSteps() throws {
        var chart = Self.line([-30, 2])
        chart.valueAxisScale.minimum = -35
        #expect(try Drawn(chart).labels("YTick_") == ["-35", "-30", "-25", "-20", "-15", "-10", "-5", "0", "5"])
        chart.valueAxisScale = ChartAxisScale(maximum: 40, majorUnit: 1e-12)
        #expect(try Drawn(chart).labels("YTick_").count < 20, "a tiny unit does not make endless lines")
        for scale in [ChartAxisScale(minimum: 5, maximum: 5), ChartAxisScale(minimum: .nan, majorUnit: -1)] {
            chart.valueAxisScale = scale
            #expect(try Drawn(chart).labels("YTick_") == Drawn(Self.line([-30, 2])).labels("YTick_"))
            #expect(try Self.read(chart).valueAxisScale == ChartAxisScale())
        }
    }

    @Test func dataBeyondTheLimitsIsCutOff() throws {
        var chart = Self.line([0, 200, 50])
        chart.valueAxisScale.maximum = 100
        let line = try Drawn(chart), top = try #require(line.frames["HGrid_0"]).y, plotTop = try line.y("LineSeg_0_0")
        #expect(line.frames["Marker_0_1"] == nil && line.frames["Marker_0_2"] != nil)
        // The first piece ends half way to the second category, where it meets the edge.
        let first = try #require(line.frames["LineSeg_0_0"]), step = try line.x("CatLabel_1") - line.x("CatLabel_0")
        #expect(abs(first.width.points - step / 2) < 0.1 && plotTop < top.points)
        chart.kind = .columnClustered
        let bars = try Drawn(chart)
        #expect(try #require(bars.frames["Col_0_1"]).height.points <= 2 * #require(bars.frames["Col_0_2"]).height.points + 0.1)
        chart.valueAxisScale = ChartAxisScale(minimum: 100, maximum: 300)
        #expect(try Drawn(chart).count("Col_0_") == 1)
        chart.kind = .columnStacked
        #expect(try Drawn(chart).count("ColStack_0_") == 1, "a stack starts at 0 and not where the axis starts")
        chart.kind = .area
        let area = try Drawn(chart), highest = try #require(area.frames["HGrid_\(area.count("HGrid_") - 1)"])
        for (name, frame) in area.frames where name.hasPrefix("Area_") { #expect(frame.y.points >= highest.y.points - 0.1, "\(name)") }
    }

    @Test func logarithmicAxesHaveEqualRoomForEachPower() throws {
        let series = ChartSeries(name: "S", values: [1, 2, 3], xValues: [10_000, 1_000_000, 10_000_000])
        var chart = OfficeChart(.scatterLines, series: [series])
        chart.xAxisScale = ChartAxisScale(minimum: 10_000, logarithmBase: 10)
        let drawn = try Drawn(Self.read(chart))
        #expect(drawn.labels("ScatterXTick_") == ["10000", "100000", "1000000", "10000000"])
        #expect(try abs(drawn.x("ScatterPt_0_1") - drawn.x("ScatterXTick_2")) < 0.1)
        #expect(try abs(drawn.x("ScatterXTick_1") * 2 - drawn.x("ScatterXTick_0") - drawn.x("ScatterXTick_2")) < 0.1)
        var values = Self.line([0.05, 0, 700])
        values.valueAxisScale.logarithmBase = 10
        let columns = try Drawn(Self.read(values))
        #expect(columns.labels("YTick_") == ["0.01", "0.1", "1", "10", "100", "1000"])
        #expect(try abs(columns.y("Marker_0_1") - columns.y("YTick_0")) < 0.1, "0 has no place on such an axis")
    }

    @Test func secondAxesHaveTheirOwn() throws {
        for kind in [ChartKind.columnClustered, .scatter] {
            var chart = OfficeChart(kind, categories: kind == .scatter ? [] : ["A", "B"], series: [
                ChartSeries(name: "One", values: [1, 2], xValues: kind == .scatter ? [1, 2] : nil),
                ChartSeries(name: "Two", values: [300, 900], xValues: kind == .scatter ? [1, 2] : nil, usesSecondaryAxis: true)
            ])
            chart.valueAxisScale.maximum = 4
            chart.secondaryValueAxisScale = ChartAxisScale(minimum: 0, maximum: 1_000, majorUnit: 500)
            let read = try Self.read(chart), drawn = try Drawn(read)
            #expect(read.series.map(\.usesSecondaryAxis) == [false, true] && read.secondaryValueAxisScale == chart.secondaryValueAxisScale)
            #expect(drawn.labels(kind == .scatter ? "ScatterSecYTick_" : "SecYTick_") == ["0", "500", "1000"])
            #expect(drawn.labels(kind == .scatter ? "ScatterYTick_" : "YTick_").last == "4")
        }
    }

    @Test func thinLinesStandBetweenTheLabels() throws {
        let grid = ("<c:majorGridlines>", "<c:minorGridlines/><c:majorGridlines>")
        var chart = Self.line([0, 10])
        chart.valueAxisScale = ChartAxisScale(minimum: 0, maximum: 10, majorUnit: 5)
        #expect(try Drawn(Self.read(chart)).count("MinorGrid_") == 0)
        #expect(try Drawn(Self.read(chart, [grid])).count("MinorGrid_") == 8)
        let unit = ("<c:majorUnit val=\"5\"/>", "<c:majorUnit val=\"5\"/><c:minorUnit val=\"2.5\"/>")
        #expect(try Drawn(Self.read(chart, [grid, unit])).count("MinorGrid_") == 2)
    }

    // MARK: Dates

    private static let days = ["44197", "44198", "44211"]

    /// A line over days, whose axis is as the package writes it (`auto`), or as Office does for dates.
    private static func dated(
        _ days: [String] = days, format: String = "d\\-mmm", axis: String? = nil, kind: ChartKind = .line
    ) throws -> OfficeChart {
        let chart = OfficeChart(kind, categories: days, series: [ChartSeries(name: "S", values: days.indices.map { Double($0 + 1) })])
        var text = try XMLWriter.serializeToString(DrawingMLChartWriter.buildChartDocument(for: chart, workbookRelId: nil))
        let start = try #require(text.range(of: "<c:cat>")), end = try #require(text.range(of: "</c:cat>"))
        let cache = text[start.upperBound..<end.lowerBound].replacingOccurrences(of: "strRef", with: "numRef")
            .replacingOccurrences(of: "<c:strCache>", with: "<c:numCache><c:formatCode>\(format)</c:formatCode>")
            .replacingOccurrences(of: "strCache", with: "numCache")
        text.replaceSubrange(start.upperBound..<end.lowerBound, with: cache)
        if let axis {
            text = text.replacingOccurrences(of: "c:catAx>", with: "c:dateAx>").replacingOccurrences(of: "<c:auto val=\"1\"/>", with: axis)
        }
        let root = try XMLTreeParser.parse(Data(text.utf8), partName: "c.xml", limits: .standard).root
        return withPoints(try #require(DrawingMLChartReader.read(root)))
    }

    @Test func pointsStandAtTheirDates() throws {
        for axis in [nil, "<c:auto val=\"1\"/>", "<c:auto val=\"0\"/><c:baseTimeUnit val=\"days\"/>"] {
            for (kind, name) in [(ChartKind.line, "Marker_0_"), (.columnClustered, "Col_0_")] {
                let drawn = try Drawn(Self.dated(axis: axis, kind: kind))
                let gaps = try (drawn.x(name + "1") - drawn.x(name + "0"), drawn.x(name + "2") - drawn.x(name + "1"))
                #expect(abs(gaps.1 / gaps.0 - 13) < 0.1)
                #expect(drawn.labels("CatLabel_").first == "1-Jan" && drawn.labels("CatLabel_").allSatisfy { $0.hasSuffix("-Jan") })
            }
        }
        // Numbers that are no dates stand one beside the other.
        let plain = try Drawn(Self.dated(format: "0.0"))
        #expect(plain.labels("CatLabel_") == Self.days.map { $0 + ".0" })
        #expect(try abs(plain.x("Marker_0_1") * 2 - plain.x("Marker_0_0") - plain.x("Marker_0_2")) < 0.1)
        // The same days, counted from 1904.
        var other = try Self.dated(Self.days.map { String((Int($0) ?? 0) - 1_462) })
        other.axes.uses1904DateSystem = true
        #expect(try Drawn(other).labels("CatLabel_") == Drawn(Self.dated()).labels("CatLabel_"))
    }

    @Test func linesFollowTheDatesInOrder() throws {
        let drawn = try Drawn(Self.dated(["44211", "44197", "44198"]))
        #expect(drawn.frames.keys.filter { $0.hasPrefix("LineSeg_") }.sorted() == ["LineSeg_0_1", "LineSeg_0_2"])
        #expect(try drawn.x("Marker_0_0") > drawn.x("Marker_0_2") && drawn.x("Marker_0_2") > drawn.x("Marker_0_1"))
    }

    @Test func unitsAndLimitsOfDatesAreThoseOfTheFile() throws {
        let months = ["44197", "44228", "44256", "44562"]
        func labels(_ axis: String) throws -> [String] { try Drawn(Self.dated(months, format: "mmm yy", axis: axis)).labels("CatLabel_") }
        let unit = "<c:auto val=\"1\"/><c:baseTimeUnit val=\"months\"/><c:majorUnit val=\"6\"/><c:majorTimeUnit val=\"months\"/>"
        #expect(try labels(unit) == ["Jan 21", "Jul 21", "Jan 22"])
        #expect(try labels("<c:auto val=\"1\"/><c:majorUnit val=\"1\"/><c:majorTimeUnit val=\"years\"/>") == ["Jan 21", "Jan 22"])
        // Months are all the same length on an axis of months.
        let drawn = try Drawn(Self.dated(months, axis: "<c:auto val=\"1\"/>"))
        #expect(try abs(drawn.x("Marker_0_1") * 2 - drawn.x("Marker_0_0") - drawn.x("Marker_0_2")) < 0.1)
        var limited = try Self.dated()
        limited.axes.dates?.maximum = 44_200
        let cut = try Drawn(limited)
        #expect(cut.frames["Marker_0_2"] == nil && cut.frames["Marker_0_1"] != nil)
    }

    // MARK: Numbers

    @Test(arguments: [
        ("#,##0.00;(#,##0.00)", -1_234.5, "(1,234.50)"), ("0.00E+00", 1_234.5, "1.23E+03"), ("# ?/?", 0.5, "1/2"),
        ("0.0%", 0.125, "12.5%"), ("[>=1000]0.0,\"k\";0", 1_500, "1.5k"), ("\"$\"#,##0", 2_500, "$2,500")
    ])
    func labelsHaveTheNumberFormatsOfCells(format: String, value: Double, text: String) throws {
        var chart = Self.line([value])
        (chart.numberFormat, chart.showsDataLabels) = (format, true)
        #expect(try Drawn(chart).labels("DataLabel_").map { $0.trimmingCharacters(in: .whitespaces) } == [text])
    }

    // MARK: Labels

    /// Labels between the name and the data of the first series.
    private static func labelled(
        _ kind: ChartKind, _ labels: String, _ change: (inout OfficeChart) -> Void = { _ in }
    ) throws -> OfficeChart {
        var chart = OfficeChart(kind, categories: ["North", "South"], series: [ChartSeries(name: "Sales", values: [30, 10])])
        change(&chart)
        return try read(chart, [("<c:cat>", "<c:dLbls>\(labels)</c:dLbls><c:cat>")])
    }

    private static func flags(_ names: String...) -> String {
        ["showLegendKey", "showVal", "showCatName", "showSerName", "showPercent", "showBubbleSize"].map {
            "<c:\($0) val=\"\(names.contains($0) ? 1 : 0)\"/>"
        }.joined()
    }

    @Test func labelsShowWhatTheirSeriesAsksFor() throws {
        func texts(_ labels: String, of kind: ChartKind = .columnClustered) throws -> [String] {
            try Drawn(Self.labelled(kind, labels)).labels(kind == .pie ? "PieLabel_" : "DataLabel_")
        }
        #expect(try texts("<c:showVal val=\"1\"/>") == ["30", "10"])
        #expect(try texts(Self.flags("showSerName", "showCatName", "showVal") + "<c:separator> | </c:separator>")
            == ["Sales | North | 30", "Sales | South | 10"])
        #expect(try texts(Self.flags("showCatName", "showPercent") + "<c:separator>\n</c:separator>", of: .pie)
            == ["North\n75%", "South\n25%"])
        #expect(try texts("<c:numFmt formatCode=\"0.0\" sourceLinked=\"0\"/>" + Self.flags("showVal")) == ["30.0", "10.0"])
        let own = "<c:dLbl><c:idx val=\"0\"/><c:tx><c:rich><a:p><a:r><a:t>Best: </a:t></a:r><a:fld type=\"VALUE\"><a:t>[VALUE]</a:t>"
            + "</a:fld></a:p></c:rich></c:tx><c:showVal val=\"1\"/></c:dLbl>"
        #expect(try texts(own + Self.flags("showVal")) == ["Best: 30", "10"])
        #expect(try texts("<c:dLbl><c:idx val=\"1\"/><c:delete val=\"1\"/></c:dLbl>" + Self.flags("showVal")) == ["30"])
        #expect(try texts("<c:delete val=\"1\"/>").isEmpty)
        #expect(try Self.labelled(.columnClustered, Self.flags("showVal")).showsDataLabels)
        #expect(try Self.labelled(.pie, Self.flags("showPercent")).showsPercentDataLabels)
        // Labels of a series go before those of its part of the plot, and changes of the model before both.
        var hidden = try Self.labelled(.columnClustered, Self.flags()) { $0.showsDataLabels = true }
        #expect(try !hidden.showsDataLabels && Drawn(hidden).labels("DataLabel_").isEmpty)
        hidden.showsDataLabels = true
        #expect(try Drawn(hidden).labels("DataLabel_") == ["30", "10"])
    }

    @Test func labelsStandWhereTheFileSays() throws {
        func place(_ kind: ChartKind, _ position: String?, _ name: String) throws -> (label: OfficeFrame, mark: OfficeFrame) {
            let drawn = try Drawn(Self.labelled(kind, (position.map { "<c:dLblPos val=\"\($0)\"/>" } ?? "") + Self.flags("showVal")))
            return try (#require(drawn.frames["DataLabel_0_0"]), #require(drawn.frames[name]))
        }
        let columns = try ["outEnd", "inEnd", "ctr", "inBase"].map { try place(.columnClustered, $0, "Col_0_0") }
        #expect(zip(columns, columns.dropFirst()).allSatisfy { $0.label.midY < $1.label.midY })
        #expect(columns[0].label.maxY <= columns[0].mark.y && columns[1].label.y >= columns[1].mark.y)
        for position in [nil, "r"] {
            let line = try place(.line, position, "Marker_0_0")
            #expect(line.label.x >= line.mark.midX && abs((line.label.midY - line.mark.midY).points) < 0.1)
        }
        let above = try place(.line, "t", "Marker_0_0"), below = try place(.line, "b", "Marker_0_0")
        #expect(above.label.maxY <= above.mark.y && below.label.y >= below.mark.maxY)
    }

    // MARK: Blanks

    @Test func blankPointsAreShownAsTheFileSays() throws {
        let chart = Self.line([1, 2, 0, 3, 4], blanks: [2]), element = "<c:dispBlanksAs val=\"gap\"/>"
        func drawn(_ blanks: String?, _ kind: ChartKind = .line) throws -> Drawn {
            var copy = chart
            copy.kind = kind
            let read = try Self.read(copy, blanks.map { [(element, $0)] } ?? [])
            #expect(read.series[0].blankPoints == [2] && read.series[0].values == [1, 2, 0, 3, 4])
            return try Drawn(read)
        }
        #expect(try drawn(nil).count("LineSeg_") == 2 && drawn(nil).count("Marker_") == 4)
        // PowerPoint draws zero without the element and without its attribute.
        for blanks in ["", "<c:dispBlanksAs/>", "<c:dispBlanksAs val=\"zero\"/>"] {
            #expect(try drawn(blanks).count("LineSeg_") == 4 && drawn(blanks).count("Marker_") == 5)
        }
        let span = try drawn("<c:dispBlanksAs val=\"span\"/>")
        #expect(span.count("LineSeg_") == 3 && span.frames["LineSeg_0_1"] != nil && span.frames["Marker_0_2"] == nil)
        // Stacks have no gaps ([MS-OI29500] 2.1.1452).
        #expect(try drawn("<c:dispBlanksAs val=\"span\"/>", .lineStacked).count("LineSeg_") == 4)
        #expect(try drawn("<c:dispBlanksAs val=\"span\"/>", .columnClustered).count("Col_") == 4)
    }

    @Test func aValueEndsABlankPoint() throws {
        var series = ChartSeries(name: "S", values: [1, .nan, 0], blankPoints: [0, 1, 9])
        #expect(series.blankPoints == [1], "only places that exist and have no number")
        series.values[1] = 5
        #expect(series.blankPoints.isEmpty && series.values == [1, 5, 0])
        let blank = ChartSeries(name: "S", values: [1, 0], blankPoints: [1])
        #expect(try JSONDecoder().decode(ChartSeries.self, from: JSONEncoder().encode(blank)) == blank)
        #expect(blank != ChartSeries(name: "S", values: [1, 0]))
    }

    @Test func categoriesWithoutANameHaveNoLabel() throws {
        var chart = Self.line([1, 2, 3])
        chart.categories = ["A", "", "C"]
        #expect(try Drawn(chart).labels("CatLabel_") == ["A", "C"])
        chart.categories = []
        #expect(try Drawn(chart).labels("CatLabel_") == ["1", "2", "3"])
    }

    // MARK: Saving

    private static var saved: OfficeChart {
        var chart = line([1, 0, 30], .columnClustered, blanks: [1])
        chart.series[0].color = .hex("336699")
        chart.valueAxisScale = ChartAxisScale(minimum: 1, maximum: 100, majorUnit: 10, logarithmBase: 10)
        return chart
    }

    private static func deck(_ chart: OfficeChart) -> Presentation {
        Presentation(slides: [Slide(elements: [.chart(ChartElement(chart, frame: .pt(x: 10, y: 10, width: 300, height: 200)))])])
    }

    private static func chart(in deck: Presentation) throws -> OfficeChart {
        guard case .chart(let element) = try #require(deck.slides.first?.elements.first) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return element.chart
    }

    @Test func limitsAndBlanksAreSavedInAllFormats() throws {
        let chart = Self.saved
        let deck = try Presentation(data: Self.deck(chart).data())
        #expect(try Self.chart(in: deck) == chart)

        let word = try WordDocument(data: WordDocument(blocks: [.paragraph(WordParagraph(content: [.chart(WordChart(chart))]))]).data())
        guard case .paragraph(let paragraph) = word.blocks[0], case .chart(let found) = paragraph.content[0] else {
            Issue.record("No chart")
            return
        }
        #expect(found.chart == chart)

        var sheet = Worksheet(name: "S")
        try sheet.addChart(chart, at: "B2")
        guard case .chart(let read) = try Workbook(data: Workbook(sheets: [sheet]).data()).sheets[0].drawings[0].content else {
            Issue.record("No chart")
            return
        }
        #expect(read == chart)
        #expect(try JSONDecoder().decode(OfficeChart.self, from: JSONEncoder().encode(chart)) == chart)
    }

    /// PowerPoint shows the cells once someone edits the data. A 0 there would bring back what the chart does not have.
    @Test func theWorkbookOfAChartHasNoCellForABlankPoint() throws {
        func cells(_ deck: Presentation) throws -> String {
            let package = try OPCPackage(data: deck.data())
            let path = try #require(package.partPaths.first { $0.hasSuffix(".xlsx") })
            let book = try OPCPackage(data: #require(package.partData(path)))
            return String(decoding: try #require(book.partData("/xl/worksheets/sheet1.xml")), as: UTF8.self)
        }
        var deck = try Presentation(data: Self.deck(Self.saved).data())
        #expect(try !cells(deck).contains("r=\"B3\"") && cells(deck).contains("r=\"B4\""))
        // A new value gets its cell, and a removed one loses it.
        guard case .chart(var element) = deck.slides[0].elements[0] else { return }
        element.chart.series[0].values[1] = 7
        element.chart.series[0].values[2] = 0
        element.chart.series[0].blankPoints = [2]
        element.chart.valueAxisScale = ChartAxisScale(maximum: 50)
        deck.slides[0].elements[0] = .chart(element)
        #expect(!deck.validate().issues.contains { $0.code == "PPTX_CHART_WORKBOOK_NOT_UPDATED" })
        #expect(try cells(deck).contains("<c r=\"B3\"><v>7</v>") && !cells(deck).contains("<v>30</v>"))
        let read = try Self.chart(in: Presentation(data: deck.data()))
        #expect(read == element.chart)
    }

    /// Limits change in the part that is there, and the elements keep the order that the schema asks for.
    @Test func newLimitsKeepTheRestOfAnAxis() throws {
        let root = try Self.part(Self.saved, [("<c:majorUnit val=\"10\"/>", "<c:majorUnit val=\"10\"/><c:minorUnit val=\"2\"/>")])
        let old = try #require(DrawingMLChartReader.read(root))
        var new = old
        new.valueAxisScale = ChartAxisScale(minimum: 0, maximum: 8, majorUnit: 4)
        func axis(_ chart: OfficeChart) throws -> SwiftOfficeCore.XMLElement {
            let area = chart.literalEdit(of: root, from: old).firstChild(localName: "chart")?.firstChild(localName: "plotArea")
            return try #require(area?.firstChild(localName: "valAx"))
        }
        let limited = try axis(new)
        let scaling = try #require(limited.firstChild(localName: "scaling"))
        #expect(scaling.elementChildren.map(\.localName) == ["orientation", "max", "min"])
        #expect(limited.elementChildren.suffix(3).map(\.localName) == ["crossBetween", "majorUnit", "minorUnit"])
        new.valueAxisScale = ChartAxisScale(logarithmBase: 2)
        let edited = try axis(new)
        #expect(edited.firstChild(localName: "scaling")?.elementChildren.map(\.localName) == ["logBase", "orientation"])
        #expect(edited.firstChild(localName: "majorUnit") == nil && edited.firstChild(localName: "minorUnit") != nil)
    }
}
