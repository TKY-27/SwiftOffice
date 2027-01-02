import Foundation
import SwiftOfficeCore
@testable import SwiftOfficeRender
import Testing

/// Trendlines, error bars, marks on axes, and stock and surface charts.
@Suite("What files add to the series and axes of charts")
struct ChartStatisticsTests {
    private static let ys = [2.1, 3.9, 3.2, 6.4, 8.3, 7.9, 12.5, 16.1]
    private static let points = ys.enumerated().map { (x: Double($0 + 1), y: $1) }

    private static func near(_ value: Double?, _ expected: Double, _ tolerance: Double = 1e-7) -> Bool {
        value.map { abs($0 - expected) <= tolerance * max(1, abs(expected)) } ?? false
    }

    private static func fit(_ kind: ChartTrendline.Kind, _ change: (inout ChartTrendline) -> Void = { _ in }) -> ChartFit? {
        var line = ChartTrendline()
        line.kind = kind
        change(&line)
        return line.fit(points)
    }

    // MARK: Functions

    /// The numbers are those of `LINEST` in Excel 16.112, over `x^{1,2}`, `LN(x)` and `LN(y)` where needed.
    @Test func trendlinesAgreeWithLINEST() throws {
        let linear = try #require(Self.fit(.linear))
        #expect(Self.near(linear.factors[1], 1.86904762) && Self.near(linear.factors[0], -0.8607143))
        #expect(Self.near(linear.rSquared, 0.90814705))
        let square = try #require(Self.fit(.polynomial))
        #expect(zip(square.factors, [2.44285714, -0.1130952, 0.2202381]).allSatisfy { Self.near($0, $1) })
        #expect(Self.near(square.rSquared, 0.95858534))
        let fourth = try #require(Self.fit(.polynomial) { $0.order = 4 })
        #expect(Self.near(fourth.factors[4], 0.0125) && Self.near(fourth.factors[0], 2.51428571) && Self.near(fourth.rSquared, 0.96664207))
        let logarithmic = try #require(Self.fit(.logarithmic))
        #expect(Self.near(logarithmic.factors[1], 5.87364498) && Self.near(logarithmic.factors[0], -0.2359591))
        #expect(Self.near(logarithmic.rSquared, 0.73956758))
        let exponential = try #require(Self.fit(.exponential))
        #expect(Self.near(exponential.factors[1], 0.2744408) && Self.near(exp(exponential.factors[0]), 1.80628094))
        #expect(Self.near(exponential.rSquared, 0.93826812) && Self.near(exponential.value(at: 0), 1.80628094))
        let power = try #require(Self.fit(.power))
        #expect(Self.near(power.factors[1], 0.93274615)
            && Self.near(power.value(at: 1), 1.80367868) && Self.near(power.rSquared, 0.8937243))
        let fixed = try #require(Self.fit(.linear) { $0.intercept = 1 })
        #expect(Self.near(fixed.factors[1], 1.54068627) && fixed.value(at: 0) == 1)
    }

    /// Dates are numbers around 45000, whose sixth powers have 28 digits.
    @Test func aCurveOverDatesStaysExact() throws {
        var line = ChartTrendline()
        (line.kind, line.order) = (.polynomial, 6)
        let points = (0..<12).map { (x: 45_000 + Double($0), y: sin(Double($0))) }
        let far = try #require(line.fit(points)), near = try #require(line.fit(points.map { ($0.x - 45_000, $0.y) }))
        #expect(points.allSatisfy { abs((far.value(at: $0.x) ?? .nan) - (near.value(at: $0.x - 45_000) ?? 0)) < 1e-9 })
    }

    @Test func functionsWithoutAnAnswerAreNotDrawn() {
        var line = ChartTrendline()
        #expect(line.fit([(1, 1)]) == nil && line.fit([(2, 1), (2, 5)]) == nil)
        line.kind = .exponential
        #expect(line.fit([(1, 1), (2, 0)]) == nil, "no logarithm")
        line.kind = .power
        #expect(line.fit([(0, 1), (2, 3)]) == nil)
        line.kind = .polynomial
        line.order = 6
        #expect(line.fit([(1, 1), (2, 4), (3, 9)])?.factors.count == 3, "three points give a square at most")
        line.kind = .movingAverage
        line.period = 3
        #expect(line.averages([(1, 3), (2, 6), (3, 9), (4, 0)]).map(\.y) == [6, 5])
        line.period = 9
        #expect(line.averages([(1, 3), (2, 6)]).isEmpty)
    }

    @Test func equationsLookAsInExcel() throws {
        func text(_ fit: ChartFit?) -> String { fit?.equation(number: ChartFit.short).map(\.text).joined() ?? "" }
        #expect(text(Self.fit(.linear)) == "y = 1.869x - 0.8607")
        #expect(text(Self.fit(.polynomial)) == "y = 0.2202x2 - 0.1131x + 2.4429")
        #expect(text(Self.fit(.exponential)) == "y = 1.8063e0.2744x")
        #expect(text(Self.fit(.logarithmic)) == "y = 5.8736ln(x) - 0.236")
        #expect(text(Self.fit(.power)) == "y = 1.8037x0.9327")
        #expect([12.3456, 1_234.5, 0.00001234, 0, 22.786].map(ChartFit.short) == ["12.346", "1234.5", "1E-05", "0", "22.786"])
    }

    /// Over dates of today, the factor in front can be larger or smaller than any number.
    @Test(arguments: [ChartTrendline.Kind.exponential, .power], [1.0, -1])
    func equationsWithoutAFactorAreLeftOut(kind: ChartTrendline.Kind, direction: Double) throws {
        let isPower = kind == .power
        let xs = isPower ? [1e10, 1.001e10, 1.002e10] : [45_000, 45_001, 45_002], rate = direction * (isPower ? 100 : 0.1)
        let ys = xs.map { isPower ? pow($0 / 1e10, rate) : exp(rate * ($0 - 45_000)) }
        func label(_ shows: String) throws -> String? {
            func list(_ name: String, _ values: [Double]) -> String {
                let points = values.enumerated().map { "<c:pt idx=\"\($0)\"><c:v>\($1)</c:v></c:pt>" }.joined()
                return "<c:\(name)><c:numLit><c:ptCount val=\"3\"/>\(points)</c:numLit></c:\(name)>"
            }
            let type = isPower ? "power" : "exp"
            let trend = "<c:trendline><c:trendlineType val=\"\(type)\"/>\(shows)<c:dispEq val=\"1\"/></c:trendline>"
            let plot = "<c:scatterChart><c:ser><c:idx val=\"0\"/>\(trend)\(list("xVal", xs))\(list("yVal", ys))</c:ser>"
                + "\(Self.axisIDs)</c:scatterChart>"
            let drawn = try Self.draw(Self.space(plot, axes: ["valAx", "valAx"]))
            #expect(drawn.shapes["Trendline"] != nil, "the line itself is there")
            return drawn.texts["TrendLabel_0_0"]
        }
        #expect(try label("") == nil && label("<c:dispRSqr val=\"1\"/>") == "R² = 1")
    }

    /// Deviation and mean as `STDEV.S` and `AVERAGE` in Excel give them.
    @Test func errorBarsHaveTheirAmounts() throws {
        func spans(_ amount: ChartErrorBars.Amount, _ change: (inout ChartErrorBars) -> Void = { _ in }) -> [ChartErrorBars.Span?] {
            var bars = ChartErrorBars()
            bars.amount = amount
            change(&bars)
            return bars.spans(of: Self.ys, blanks: [1])
        }
        #expect(spans(.fixed(0.5))[0] == .init(middle: 2.1, ends: [2.6, 1.6]) && spans(.fixed(0.5))[1] == nil)
        #expect(spans(.percentage(10)) { $0.showsMinus = false }[3].map { $0.ends.count == 1 && Self.near($0.ends[0], 7.04) } == true)
        let known = Self.ys.enumerated().filter { $0.offset != 1 }.map(\.element), mean = known.reduce(0, +) / 7
        let deviation = (known.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / 6).squareRoot()
        let around = try #require(spans(.standardDeviation(2))[0])
        #expect(Self.near(around.middle, mean) && Self.near(around.ends[0], mean + 2 * deviation), "around the mean, not the point")
        let error = try #require(spans(.standardError)[0])
        #expect(Self.near(error.ends[0], 2.1 + deviation / 7.0.squareRoot()))
        let custom = spans(.custom(plus: [1], minus: [0.5, 9, 0]))
        #expect(custom[0]?.ends == [3.1, 1.6] && custom[2]?.ends == [4.2] && custom[7]?.ends == [17.1], "one amount is for all points")
        var bars = ChartErrorBars()
        bars.amount = .standardDeviation(1)
        let all = try #require(bars.spans(of: Self.ys)[0])
        #expect(Self.near(all.middle, 7.55) && Self.near(all.ends[0], 7.55 + 4.80416486))
    }

    // MARK: Pages

    private static let line = "<c:spPr><a:ln w=\"9525\"><a:solidFill><a:srgbClr val=\"FF0000\"/></a:solidFill></a:ln></c:spPr>"

    private static func series(_ index: Int, _ values: [Double], extra: String = "", isXY: Bool = false) -> String {
        func list(_ name: String, _ values: [Double]) -> String {
            let points = values.enumerated().map { "<c:pt idx=\"\($0)\"><c:v>\($1)</c:v></c:pt>" }.joined()
            return "<c:\(name)><c:numLit><c:ptCount val=\"\(values.count)\"/>\(points)</c:numLit></c:\(name)>"
        }
        let x = isXY ? list("xVal", values.indices.map { Double($0 + 1) }) : ""
        return "<c:ser><c:idx val=\"\(index)\"/><c:order val=\"\(index)\"/>\(extra)\(x)\(list(isXY ? "yVal" : "val", values))</c:ser>"
    }

    private static func space(_ plot: String, axes: [String] = ["catAx", "valAx"], marks: String = "")
        throws -> SwiftOfficeCore.XMLElement {
        let all = axes.enumerated().map { index, name in
            """
            <c:\(name)><c:axId val="\(index + 1)"/><c:delete val="0"/><c:axPos val="\(index == 0 ? "b" : "l")"/>\(marks)\(line)\
            <c:crossAx val="\(2 - index)"/></c:\(name)>
            """
        }.joined()
        return try XMLTreeParser.parse(Data("""
        <c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart" \
        xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><c:chart><c:plotArea>\(plot)\(all)</c:plotArea>\
        <c:legend><c:legendPos val="b"/></c:legend></c:chart></c:chartSpace>
        """.utf8), partName: "chart1.xml", limits: .standard).root
    }

    private static let axisIDs = "<c:axId val=\"1\"/><c:axId val=\"2\"/>"

    /// A level or upright line.
    private struct Line {
        let from: OfficePoint
        let to: OfficePoint

        init(_ line: Connector) {
            (from, to) = (OfficePoint(x: line.frame.x, y: line.frame.y), OfficePoint(x: line.frame.maxX, y: line.frame.maxY))
        }
    }

    private struct Drawn {
        var lines: [String: [Line]] = [:]
        var shapes: [String: [AutoShape]] = [:]
        var texts: [String: String] = [:]

        init(_ chart: OfficeChart) throws {
            var budget = 10_000
            let element = ChartElement(chart, frame: .pt(x: 0, y: 0, width: 400, height: 300))
            for element in try VisualElements.expandChart(element, theme: .office, remaining: &budget) {
                switch element {
                case .connector(let line): lines[Self.kind(line.name), default: []].append(Line(line))
                case .shape(let shape): shapes[Self.kind(shape.name), default: []].append(shape)
                case .textBox(let box): texts[box.name ?? ""] = box.text.paragraphs.map(\.plainText).joined(separator: "\n")
                default: break
                }
            }
        }

        private static func kind(_ name: String?) -> String { String((name ?? "").prefix { $0 != "_" }) }
    }

    private static func draw(_ root: SwiftOfficeCore.XMLElement) throws -> Drawn {
        try Drawn(#require(DrawingMLChartReader.read(root)))
    }

    private static func marks(_ major: String, _ minor: String) -> String {
        "<c:majorTickMark val=\"\(major)\"/><c:minorTickMark val=\"\(minor)\"/>"
    }

    @Test func marksStandOnTheirSideOfTheAxis() throws {
        let plot = "<c:lineChart><c:grouping val=\"standard\"/>\(Self.series(0, [1, 2, 3]))\(Self.axisIDs)</c:lineChart>"
        let out = try Self.draw(Self.space(plot, marks: Self.marks("out", "none")))
        let axis = try #require(out.lines["ValueAxis"]?.first), values = try #require(out.lines["ValTickMark"])
        #expect(values.count == out.texts.keys.count { $0.hasPrefix("YTick") } && out.lines["ValTickMarkMinor"] == nil)
        #expect(values.allSatisfy { max($0.from.x, $0.to.x) == axis.from.x && min($0.from.x, $0.to.x) < axis.from.x }, "to the left")
        let categories = try #require(out.lines["CatTickMark"])
        #expect(categories.count == 4, "between the three categories and at both ends")
        #expect(categories.allSatisfy { max($0.from.y, $0.to.y) > axis.to.y && min($0.from.y, $0.to.y) == axis.to.y }, "below")

        let cross = try Self.draw(Self.space(plot, marks: Self.marks("cross", "in")))
        #expect(cross.lines["ValTickMark"]?.allSatisfy {
            min($0.from.x, $0.to.x) < axis.from.x && max($0.from.x, $0.to.x) > axis.from.x
        } == true)
        #expect(cross.lines["ValTickMarkMinor"]?.allSatisfy { min($0.from.x, $0.to.x) == axis.from.x } == true)
        #expect(cross.lines["MinorGrid"] == nil, "marks are not lines through the plot")
        #expect(try Self.draw(Self.space(plot, marks: Self.marks("none", "none"))).lines["ValTickMark"] == nil)
        let silent = try Self.draw(Self.space(plot))
        #expect(silent.lines["ValTickMark"]?.allSatisfy { max($0.from.x, $0.to.x) == axis.from.x } == true, "outside, as in Excel")
        #expect(silent.lines["ValTickMark"]?.count == values.count && silent.lines["ValTickMarkMinor"] == nil)
    }

    @Test func barsHaveTheirMarksOnTheOtherAxes() throws {
        let plot = """
        <c:barChart><c:barDir val="bar"/><c:grouping val="clustered"/>\(Self.series(0, [1, 2, 3]))\(Self.axisIDs)</c:barChart>
        """
        let drawn = try Self.draw(Self.space(plot, marks: Self.marks("out", "none")))
        #expect(drawn.lines["ValTickMark"]?.allSatisfy { $0.from.x == $0.to.x } == true)
        #expect(drawn.lines["CatTickMark"]?.count == 4 && drawn.lines["CatTickMark"]?.allSatisfy { $0.from.y == $0.to.y } == true)
    }

    @Test(arguments: ["lineChart", "barChart", "areaChart", "scatterChart"])
    func trendlinesAndErrorBarsAreDrawn(type: String) throws {
        let isXY = type == "scatterChart"
        let extra = """
        <c:trendline>\(Self.line)<c:trendlineType val="linear"/><c:forward val="1"/><c:dispRSqr val="1"/><c:dispEq val="1"/></c:trendline>\
        <c:errBars><c:errDir val="y"/><c:errBarType val="both"/><c:errValType val="fixedVal"/><c:noEndCap val="0"/><c:val val="1"/>\
        </c:errBars>
        """ + (isXY ? "<c:errBars><c:errDir val=\"x\"/><c:errBarType val=\"plus\"/><c:errValType val=\"fixedVal\"/>"
            + "<c:noEndCap val=\"1\"/><c:val val=\"0.5\"/></c:errBars>" : "")
        let plot = "<c:\(type)>\(Self.series(0, [2, 4, 6], extra: extra, isXY: isXY))\(Self.axisIDs)</c:\(type)>"
        let drawn = try Self.draw(Self.space(plot, axes: [isXY ? "valAx" : "catAx", "valAx"]))
        let trend = try #require(drawn.shapes["Trendline"]?.first)
        #expect(drawn.shapes["Trendline"]?.count == 1 && trend.stroke?.color == .hex("FF0000"), "one line, so that dashes go on")
        #expect(drawn.texts["TrendLabel_0_0"] == "y = 2x\nR² = 1")
        #expect(drawn.texts.values.contains("Linear (Series 1)"), "the legend names it")
        let bars = try #require(drawn.lines["ErrorBar"])
        #expect(bars.filter { $0.from.x == $0.to.x }.count == 3 && bars.filter { $0.from.y == $0.to.y }.count == (isXY ? 3 : 0))
        #expect(drawn.lines["ErrorCap"]?.count == 6, "two for each upright bar, none for the level ones")
        #expect(Set(bars.filter { $0.from.x == $0.to.x }.map { ($0.from.y - $0.to.y).emu.magnitude / 1_000 }).count == 1, "all as long")
    }

    /// Someone deleted the trendline of the first series from the legend, and the second series.
    @Test func theLegendLeavesOutDeletedEntries() throws {
        let trend = "<c:trendline><c:name>Trend</c:name><c:trendlineType val=\"linear\"/></c:trendline>"
        let plot = "<c:lineChart>\(Self.series(0, [2, 4, 6], extra: trend))\(Self.series(1, [1, 2, 3]))\(Self.axisIDs)</c:lineChart>"
        func labels(_ deleted: [Int]) throws -> [String] {
            var root = try Self.space(plot)
            let entries = deleted.map { index in
                SwiftOfficeCore.XMLElement("c:legendEntry", elements: [
                    SwiftOfficeCore.XMLElement("c:idx", [("val", String(index))]), SwiftOfficeCore.XMLElement("c:delete", [("val", "1")])
                ])
            }
            root.mapElements { $0.mapElements { if $0.localName == "legend" { for entry in entries { $0.append(entry) } } } }
            return VisualElements.buildLegendEntries(for: try #require(DrawingMLChartReader.read(root))).map(\.label)
        }
        #expect(try labels([]) == ["Series 1", "Series 2", "Trend"])
        #expect(try labels([2]) == ["Series 1", "Series 2"] && labels([1, 2]) == ["Series 1"])
    }

    @Test func aForecastMakesRoomOnTheCategoryAxis() throws {
        func chart(_ forward: Double) throws -> Drawn {
            let trend = "<c:trendline><c:trendlineType val=\"linear\"/><c:forward val=\"\(forward)\"/></c:trendline>"
            let plot = "<c:barChart>\(Self.series(0, [2, 4, 6], extra: trend))\(Self.axisIDs)</c:barChart>"
            return try Self.draw(Self.space(plot, marks: Self.marks("out", "none")))
        }
        #expect(try chart(0.5).lines["CatTickMark"]?.count == 4 && chart(2).lines["CatTickMark"]?.count == 6)
        #expect(try chart(1e30).lines.isEmpty == false, "a damaged number")
    }

    // MARK: Stock and surface charts

    private static let days = ["Mon", "Tue", "Wed"]

    private static func stock(_ count: Int, kind: ChartKind? = nil, isSecondary: Bool = false) -> [ChartSeries] {
        let all = [("Open", [5.0, 7, 4]), ("High", [9, 8, 7]), ("Low", [3, 4, 2]), ("Close", [7, 5, 4])]
        return all.suffix(count).map { ChartSeries(name: $0, values: $1, seriesKind: kind, usesSecondaryAxis: isSecondary) }
    }

    @Test func stockChartsHaveLinesAndBars() throws {
        let simple = try Drawn(OfficeChart(.stock, categories: Self.days, series: Self.stock(3)))
        #expect(simple.lines["StockHighLow"]?.count == 3 && simple.shapes["StockUpBar"] == nil && simple.shapes["Marker"]?.count == 3)
        let full = OfficeChart(.stock, categories: Self.days, series: Self.stock(4))
        let drawn = try Drawn(full)
        #expect(drawn.shapes["StockUpBar"]?.map(\.name) == ["StockUpBar_0", "StockUpBar_2"] && drawn.shapes["StockDownBar"]?.count == 1)
        #expect(drawn.shapes["StockUpBar"]?.first?.fill == .scheme(.background1) && drawn.lines["LineSeg"] == nil)
        // A saved file gives the same pages.
        let saved = DrawingMLChartWriter.buildChartDocument(for: full, workbookRelId: nil).root
        let reread = try #require(DrawingMLChartReader.read(saved)), again = try Drawn(reread)
        #expect(reread.kind == .stock && reread.series == full.series)
        #expect(again.lines["StockHighLow"]?.count == 3
            && again.shapes["StockDownBar"]?.first?.frame == drawn.shapes["StockDownBar"]?.first?.frame)
    }

    @Test func aStockChartWithVolumesHasColumnsToo() throws {
        let volume = ChartSeries(name: "Volume", values: [100, 300, 200])
        let chart = OfficeChart(.columnClustered, categories: Self.days, series: [volume] + Self.stock(4, kind: .stock, isSecondary: true))
        let root = DrawingMLChartWriter.buildChartDocument(for: chart, workbookRelId: nil).root
        let reread = try #require(DrawingMLChartReader.read(root))
        #expect(reread.series.map(\.seriesKind) == [nil, .stock, .stock, .stock, .stock])
        let drawn = try Drawn(reread)
        #expect(drawn.shapes["Col"]?.count == 3 && drawn.lines["StockHighLow"]?.count == 3 && drawn.shapes["StockUpBar"]?.count == 2)
    }

    /// Excel opens a stock chart only with three or four series on an axis. Others need lines that can be seen.
    @Test(arguments: [1, 2, 5])
    func otherNumbersOfStockSeriesAreLines(count: Int) throws {
        let series = (0..<count).map { ChartSeries(name: "S\($0)", values: [1, 2, 3].map { $0 + Double(count) }) }
        let chart = OfficeChart(.stock, categories: Self.days, series: series)
        let root = DrawingMLChartWriter.buildChartDocument(for: chart, workbookRelId: nil).root
        #expect(root.descendant("stockChart") == nil)
        for drawn in [try Drawn(chart), try Self.draw(root)] { #expect(drawn.lines["LineSeg"]?.count == 2 * count) }
    }

    @Test func eachStockChartHasItsOwnClose() throws {
        let chart = OfficeChart(.stock, categories: Self.days, series: Self.stock(3) + Self.stock(3, isSecondary: true))
        let root = DrawingMLChartWriter.buildChartDocument(for: chart, workbookRelId: nil).root
        let saved = try #require(DrawingMLChartReader.read(root))
        #expect(saved.series.map(\.looks.marker?.symbol) == ["none", "none", "dash", "none", "none", "dash"])
        #expect(try Drawn(chart).shapes["Marker"]?.count == 6 && Drawn(saved).shapes["Marker"]?.count == 6)

        // One that has too few series on its axis becomes lines, the other one stays.
        let mixed = OfficeChart(.stock, categories: Self.days, series: Self.stock(3) + Self.stock(1, isSecondary: true))
        let reread = try #require(DrawingMLChartReader.read(DrawingMLChartWriter.buildChartDocument(for: mixed, workbookRelId: nil).root))
        #expect(reread.series.map(\.seriesKind) == [nil, nil, nil, .line] && reread.kind == .stock)
        #expect(try Drawn(reread).lines["LineSeg"]?.count == 2)
    }

    /// Every axis that a chart names must be there. Excel opens all of these files.
    @Test func surfacesHaveTheirAxes() throws {
        func chart(_ kind: ChartKind, _ series: [(kind: ChartKind?, isSecondary: Bool)]) -> OfficeChart {
            OfficeChart(kind, categories: Self.days, series: series.map {
                ChartSeries(name: "S", values: [1, 2, 3], seriesKind: $0.kind, usesSecondaryAxis: $0.isSecondary)
            })
        }
        let mixed = [
            chart(.columnClustered, [(nil, false), (.surface, false), (.surface, false)]), chart(.surface, [(nil, false), (.area, false)]),
            chart(.line, [(nil, false), (.surface, true)]), chart(.surface, [(nil, false), (.line, true)])
        ]
        let alone = [chart(.surface, [(nil, false), (nil, true)]), chart(.line, [(.surface, true), (.surface, true)])]
        for (index, chart) in (mixed + alone).enumerated() {
            let root = DrawingMLChartWriter.buildChartDocument(for: chart, workbookRelId: nil).root
            var columns = chart
            for place in columns.series.indices { columns.series[place].seriesKind = .columnClustered }
            var patch = ChartPatch(
                DrawingMLChartWriter.buildChartDocument(for: columns, workbookRelId: nil).root, from: columns, to: chart, language: "en-US"
            )
            try patch.apply()
            for root in [root, patch.root] {
                let plots = try #require(root.descendant("plotArea")).elementChildren
                let axes = plots.filter { $0.localName.hasSuffix("Ax") }.compactMap(\.axisID)
                #expect(Set(plots.filter { $0.localName.hasSuffix("Chart") }.flatMap(\.axisIDs)) == Set(axes), "chart \(index)")
                #expect(plots.filter { $0.localName == "surfaceChart" }.count == 1, "chart \(index)")
            }
            for drawn in [try Drawn(chart), try Self.draw(root)] {
                #expect(((drawn.lines["LineSeg"] ?? drawn.lines["ComboLine"]) != nil) == (index < mixed.count), "chart \(index)")
                #expect((drawn.shapes["SurfaceBand"] != nil) == (index >= mixed.count), "chart \(index)")
            }
        }
    }

    /// The bars of a line chart use the same elements.
    @Test func linesCanHaveHighLowLinesAndBars() throws {
        let plot = """
        <c:lineChart>\(Self.series(0, [1, 5]))\(Self.series(1, [4, 2]))<c:hiLowLines/><c:upDownBars><c:gapWidth val="0"/>\
        <c:upBars><c:spPr><a:solidFill><a:srgbClr val="00FF00"/></a:solidFill></c:spPr></c:upBars><c:downBars/></c:upDownBars>\
        \(Self.axisIDs)</c:lineChart>
        """
        let drawn = try Self.draw(Self.space(plot))
        #expect(drawn.lines["LineHighLow"]?.count == 2 && drawn.shapes["LineUpBar"]?.first?.fill == .hex("00FF00"))
        #expect(drawn.shapes["LineDownBar"]?.first?.fill == .scheme(.text1), "black where the file has no color")
    }

    @Test(arguments: ["surfaceChart", "surface3DChart"])
    func surfacesAreBandsFromAbove(type: String) throws {
        let chart = OfficeChart(.surface, categories: Self.days, series: [
            ChartSeries(name: "Front", values: [0, 2, 0]), ChartSeries(name: "Back", values: [2, 4, 2])
        ])
        var root = DrawingMLChartWriter.buildChartDocument(for: chart, workbookRelId: nil).root
        let ids = root.descendant("surfaceChart")?.axisIDs ?? []
        #expect(ids.count == 3 && root.descendant("serAx")?.axisID == ids.last, "Excel needs the third axis")
        func rename(_ node: inout SwiftOfficeCore.XMLElement) {
            if node.localName == "surfaceChart" { node.name = "c:" + type }
            node.mapElements { rename(&$0) }
        }
        rename(&root)
        let reread = try #require(DrawingMLChartReader.read(root)), drawn = try Drawn(reread)
        #expect(reread.kind == .surface && reread.series == chart.series)
        let bands = try #require(drawn.shapes["SurfaceBand"])
        #expect(bands.count == drawn.shapes["LegendSwatch"]?.count && Set(bands.map(\.fill)).count == bands.count)
        #expect(drawn.texts["SeriesLabel_0"] == "Front" && drawn.texts["SeriesLabel_1"] == "Back" && drawn.texts["CatLabel_2"] == "Wed")
        // Each band covers less than the one below it.
        let sizes = bands.map { $0.customGeometry?.paths.first?.commands.count ?? 0 }
        #expect(sizes.first == 2 * 4 * 4, "two cells of four triangles of three corners and an end")
        #expect(drawn.texts.values.contains("3.5-4") || drawn.texts.values.contains("3-4"), "the highest band ends at the highest value")
    }

    @Test func aSurfaceCanBeOnlyLines() throws {
        let series = Self.series(0, [0, 2]) + Self.series(1, [2, 4])
        let bands = "<c:bandFmts><c:bandFmt><c:idx val=\"1\"/>"
            + "<c:spPr><a:solidFill><a:srgbClr val=\"123456\"/></a:solidFill></c:spPr></c:bandFmt></c:bandFmts>"
        let plot = "<c:surfaceChart><c:wireframe val=\"1\"/>\(series)\(bands)\(Self.axisIDs)<c:axId val=\"3\"/></c:surfaceChart>"
        let drawn = try Self.draw(Self.space(plot)), lines = try #require(drawn.shapes["SurfaceBand"])
        #expect(!lines.isEmpty && lines.allSatisfy { $0.fill == .none && $0.stroke != nil })
        #expect(lines.first { $0.name == "SurfaceBand_1" }?.stroke?.color == .hex("123456"), "the file gives this band a color")
    }

    /// Excel repairs a file in which the chart itself has this element. Its series may have it.
    @Test func bubbleChartsOpenInExcel() {
        let chart = OfficeChart(.bubble, series: [ChartSeries(name: "A", values: [1, 2], xValues: [1, 2], bubbleSizes: [1, 2])])
        let node = DrawingMLChartWriter.buildChartDocument(for: chart, workbookRelId: nil).root.descendant("bubbleChart")
        #expect(node?.firstChild(localName: "bubble3D") == nil
            && node?.firstChild(localName: "ser")?.firstChild(localName: "bubble3D") != nil)
    }

    // MARK: Changes

    private static func edited(_ plot: String, axes: [String] = ["catAx", "valAx"], _ change: (inout OfficeChart) -> Void) throws
        -> SwiftOfficeCore.XMLElement {
        let root = try space(plot, axes: axes), old = try #require(DrawingMLChartReader.read(root, preferReferencedValues: false))
        var new = old
        change(&new)
        var patch = ChartPatch(root, from: old, to: new, language: "en-US")
        try patch.apply()
        return patch.root
    }

    private static func bars(_ direction: String?, _ value: Int) -> String {
        "<c:errBars>" + (direction.map { "<c:errDir val=\"\($0)\"/>" } ?? "")
            + "<c:errBarType val=\"both\"/><c:errValType val=\"fixedVal\"/><c:val val=\"\(value)\"/></c:errBars>"
    }

    private static let trend = "<c:trendline><c:trendlineType val=\"log\"/></c:trendline>"

    @Test func otherKindsKeepTrendlinesAndErrorBars() throws {
        let scatter = "<c:scatterChart><c:scatterStyle val=\"lineMarker\"/>"
            + Self.series(0, [1, 2, 3], extra: Self.trend + Self.bars("x", 1) + Self.bars("y", 2), isXY: true)
                + "\(Self.axisIDs)</c:scatterChart>"
        func found(_ root: SwiftOfficeCore.XMLElement) -> [String] {
            (root.descendant("ser")?.children(localName: "errBars") ?? []).map {
                ($0.firstChild(localName: "errDir")?[attribute: "val"] ?? "-") + ($0.firstChild(localName: "val")?[attribute: "val"] ?? "")
            }
        }
        for (kind, expected) in [(ChartKind.line, ["y2"]), (.columnClustered, ["y2"]), (.area, ["y2"]), (.bubble, ["x1", "y2"])] {
            let root = try Self.edited(scatter, axes: ["valAx", "valAx"]) { $0.kind = kind }
            #expect(found(root) == expected, "\(kind)")
            #expect(root.descendant("trendlineType")?[attribute: "val"] == "log", "\(kind)")
        }
        // An area has none along its categories, neither now nor after it was saved.
        let isArea = scatter.replacing("scatterChart", with: "areaChart").replacing("xVal", with: "cat").replacing("yVal", with: "val")
        for plot in [scatter, isArea] {
            let area = try Self.edited(plot, axes: ["valAx", "valAx"]) { ($0.kind, $0.title) = (.area, "New") }
            let bars = try #require(try Self.draw(area).lines["ErrorBar"])
            #expect(bars.count == 3 && bars.allSatisfy { $0.from.x == $0.to.x })
        }
        // Columns do not name the direction, which a scatter chart needs.
        let column = "<c:barChart><c:barDir val=\"col\"/>"
            + "\(Self.series(0, [1, 2, 3], extra: Self.trend + Self.bars(nil, 4)))\(Self.axisIDs)</c:barChart>"
        #expect(try found(Self.edited(column) { $0.kind = .scatter }) == ["y4"])
        #expect(try found(Self.edited(column) { $0.series[0].values[1] = 7 }) == ["-4"], "a new value leaves them as they are")
    }

    @Test func stockAndSurfaceChartsCanChange() throws {
        let series = (0..<4).map { Self.series($0, [5, 6, 7].map { $0 + Double($0) }, extra: Self.line) }.joined()
        let stock = "<c:stockChart>\(series)<c:hiLowLines/>\(Self.axisIDs)</c:stockChart>"
        let kept = try Self.edited(stock) { $0.series[1].values[0] = 9 }
        #expect(kept.descendant("stockChart")?.children(localName: "ser").count == 4)
        // Excel refuses a stock chart with two series.
        let less = try Self.edited(stock) { $0.series.removeLast(2) }, line = try #require(less.descendant("lineChart"))
        #expect(less.descendant("stockChart") == nil && line.children(localName: "ser").count == 2)
        #expect(try Self.draw(less).lines["LineSeg"]?.count == 4)
        let surface = try Self.edited(stock) { $0.kind = .surface }
        let node = try #require(surface.descendant("surfaceChart")), axis = surface.descendant("serAx")
        #expect(node.axisIDs == ["1", "2", DrawingMLChartWriter.seriesAxisID] && axis?.axisID == DrawingMLChartWriter.seriesAxisID)
        #expect(axis?.firstChild(localName: "crossAx")?[attribute: "val"] == "1")
        let allowed: Set<String> = ["idx", "order", "tx", "spPr", "cat", "val"]
        #expect(node.children(localName: "ser").allSatisfy { Set($0.elementChildren.map(\.localName)).isSubset(of: allowed) })
    }
}

private extension SwiftOfficeCore.XMLElement {
    func descendant(_ name: String) -> Self? {
        if localName == name { return self }
        return elementChildren.lazy.compactMap { $0.descendant(name) }.first
    }
}
