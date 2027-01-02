import Foundation
import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftXLSX
import Testing

@Suite("Looks of single chart points")
struct ChartPointTests {
    private static let red = "<a:solidFill><a:srgbClr val=\"FF0000\"/></a:solidFill>"
    private static let blue = "<a:solidFill><a:srgbClr val=\"0000FF\"/></a:solidFill>"

    /// A chart of one series with the values 1, 1 and 2.
    private static func root(
        _ type: String, series: String = "", points: String = "", varies: Bool = true, rest: String = "", count: Int = 1
    ) throws -> SwiftOfficeCore.XMLElement {
        let data = (0..<count).map { index in
            """
            <c:ser><c:idx val="\(index)"/><c:order val="\(index)"/>\(series.isEmpty ? "" : "<c:spPr>\(series)</c:spPr>")\(points)\
            <c:cat><c:strLit><c:pt idx="0"><c:v>A</c:v></c:pt><c:pt idx="1"><c:v>B</c:v></c:pt><c:pt idx="2"><c:v>C</c:v></c:pt></c:strLit>\
            </c:cat><c:val><c:numLit><c:pt idx="0"><c:v>1</c:v></c:pt><c:pt idx="1"><c:v>1</c:v></c:pt><c:pt idx="2"><c:v>2</c:v></c:pt>\
            </c:numLit></c:val></c:ser>
            """
        }.joined()
        return try XMLTreeParser.parse(Data("""
        <c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart" \
        xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">\(rest)<c:chart><c:plotArea>\
        <c:\(type)><c:varyColors val="\(varies ? 1 : 0)"/>\(data)</c:\(type)></c:plotArea>\
        <c:legend><c:legendPos val="b"/></c:legend></c:chart></c:chartSpace>
        """.utf8), partName: "chart1.xml", limits: .standard).root
    }

    private static func point(_ index: Int, _ properties: String, explosion: Int? = nil) -> String {
        "<c:dPt><c:idx val=\"\(index)\"/>" + (explosion.map { "<c:explosion val=\"\($0)\"/>" } ?? "")
            + "<c:spPr>\(properties)</c:spPr></c:dPt>"
    }

    private static func chart(_ root: SwiftOfficeCore.XMLElement) throws -> OfficeChart { try #require(DrawingMLChartReader.read(root)) }

    /// The slices or bars, and the squares of the legend, in order.
    private static func shapes(_ chart: OfficeChart) throws -> (points: [AutoShape], legend: [AutoShape]) {
        var budget = 10_000
        let element = ChartElement(chart, frame: .pt(x: 0, y: 0, width: 300, height: 200))
        let shapes = try VisualElements.expandChart(element, theme: .office, remaining: &budget).compactMap { element in
            if case .shape(let shape) = element { shape } else { nil }
        }
        let isLegend = { (shape: AutoShape) in shape.name?.hasPrefix("LegendSwatch") == true }
        return (
            shapes.filter { !isLegend($0) && ($0.name?.contains("_") ?? ["pie", "blockArc"].contains($0.geometry.ooxmlName)) },
            shapes.filter(isLegend)
        )
    }

    @Test("Points and the legend have their own colours", arguments: ["pieChart", "doughnutChart", "barChart"])
    func ownColours(type: String) throws {
        let line = "<a:ln w=\"25400\">\(Self.red)</a:ln>"
        let points = Self.point(1, "<a:noFill/>" + line) + Self.point(2, Self.blue + "<a:ln><a:noFill/></a:ln>")
        let (shapes, legend) = try Self.shapes(Self.chart(Self.root(type, series: Self.red, points: points)))
        try #require(shapes.count == 3 && legend.count == 3)
        #expect(shapes.map(\.fill) == [.hex("FF0000"), .none, .hex("0000FF")])
        #expect(legend.map(\.fill) == shapes.map(\.fill))
        #expect(shapes[1].stroke == OfficeStrokeStyle(width: .pt(2), color: .hex("FF0000")) && shapes[2].stroke == nil)
        #expect((legend[1].stroke?.width ?? .pt(9)) <= .pt(1), "the square is still visible")
    }

    @Test func pointsWithoutAColourTakeTheAccents() throws {
        let accents: [OfficeFillStyle] = [.scheme(.accent1), .scheme(.accent2), .scheme(.accent3)]
        #expect(try Self.shapes(Self.chart(Self.root("pieChart"))).points.map(\.fill) == accents)
        #expect(try Self.shapes(Self.chart(Self.root("barChart"))).points.map(\.fill) == accents, "an only series whose points vary")
        let uniform = try Self.shapes(Self.chart(Self.root("barChart", varies: false)))
        #expect(uniform.points.map(\.fill) == [.scheme(.accent1), .scheme(.accent1), .scheme(.accent1)] && uniform.legend.count == 1)
        let two = try Self.shapes(Self.chart(Self.root("barChart", count: 2)))
        #expect(Set(two.points.map(\.fill)).count == 2 && two.legend.count == 2, "points only vary in an only series")
        let outlined = try Self.shapes(Self.chart(Self.root("pieChart", series: "<a:ln>\(Self.red)</a:ln>")))
        #expect(outlined.points.map(\.fill) == accents && outlined.points[0].stroke?.color == .hex("FF0000"))
    }

    @Test func slicesMoveOut() throws {
        let whole = try Self.shapes(Self.chart(Self.root("pieChart"))).points
        let moved = try Self.shapes(Self.chart(Self.root("pieChart", points: Self.point(2, "", explosion: 50)))).points
        #expect(abs(moved[0].frame.width.points * 1.5 - whole[0].frame.width.points) < 0.01, "it stays in the same square")
        // The third slice fills the left half.
        let radius = moved[0].frame.width.points / 2
        #expect(abs(moved[0].frame.x.points - moved[2].frame.x.points - radius / 2) < 0.01)
        #expect(abs(moved[0].frame.y.points - moved[2].frame.y.points) < 0.01)
    }

    @Test func aNewColourWinsOverTheSeriesButNotOverItsPoints() throws {
        var chart = try Self.chart(Self.root("barChart", series: Self.red, points: Self.point(1, Self.blue), varies: false))
        chart.series[0].color = .hex("00FF00")
        #expect(try Self.shapes(chart).points.map(\.fill) == [.hex("00FF00"), .hex("0000FF"), .hex("00FF00")], "as in the saved file")
    }

    @Test func theStyleOfAChartShadesItsSlices() throws {
        let fills = try Self.shapes(Self.chart(Self.root("pieChart", rest: "<c:style val=\"3\"/>"))).points.map(\.fill)
        #expect(Set(fills).count == 3 && fills[1] == .scheme(.accent1))
    }

    @Test(arguments: [
        "<c:style val=\"12\"/>",
        """
        <mc:AlternateContent xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"><mc:Choice Requires="c14">\
        <c14:style xmlns:c14="http://schemas.microsoft.com/office/drawing/2007/8/2/chart" val="112"/></mc:Choice>\
        <mc:Fallback><c:style val="12"/></mc:Fallback></mc:AlternateContent>
        """
    ])
    func theStyleOfAChartShadesItsSeries(style: String) throws {
        let chart = try Self.chart(Self.root("barChart", varies: false, rest: style, count: 3))
        let fills = try Self.shapes(chart).points.map(\.fill)
        #expect(Set(fills).count == 3 && fills.contains(.scheme(.accent2)))
        #expect(chart.series.allSatisfy { $0.color == nil }, "the public value stays as in the file")
    }

    @Test func theFirstStyleGivesGreys() throws {
        let fills = try Self.shapes(Self.chart(Self.root("pieChart", rest: "<c:style val=\"1\"/>"))).points.map(\.fill)
        #expect(fills == [88.5, 55, 78].map { .solid(OfficeColor.scheme(.text1).tinted($0)) })
    }

    @Test func theStyleOfAChartKeepsTheFillOfASeries() throws {
        let gradient = """
        <a:gradFill><a:gsLst><a:gs pos="0"><a:srgbClr val="FF0000"/></a:gs><a:gs pos="100000"><a:srgbClr val="0000FF"/></a:gs>\
        </a:gsLst><a:lin ang="0"/></a:gradFill>
        """
        func fills(_ style: String) throws -> [OfficeFillStyle?] {
            try Self.shapes(Self.chart(Self.root("barChart", series: gradient, varies: false, rest: style))).points.map(\.fill)
        }
        #expect(try fills("<c:style val=\"12\"/>") == fills(""))
    }
}
