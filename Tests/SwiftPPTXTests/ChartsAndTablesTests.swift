import Foundation
import Testing
@testable import SwiftPPTX

@Suite("Charts, Embedded Workbooks, and Tables")
struct ChartsAndTablesTests {

    @Test("All 8 chart kinds emit inline caches AND valid embedded SpreadsheetML .xlsx workbooks")
    func allChartKindsAndEmbeddedWorkbooks() throws {
        let categories = ["Q1", "Q2", "Q3", "Q4"]
        let series = [
            ChartSeries(name: "ARR", values: [12.5, 14.2, 16.8, 19.4], color: .hex("2563EB")),
            ChartSeries(name: "Target", values: [12.0, 14.0, 16.0, 18.0], color: .hex("94A3B8"))
        ]

        let slides = ChartKind.allCases.map { kind in
            Slide(layout: .titleOnly, title: "Chart: \(kind.rawValue)") {
                OfficeChart(
                    kind,
                    title: "\(kind.rawValue) Performance",
                    categories: categories,
                    series: kind == .pie || kind == .doughnut ? [series[0]] : series,
                    legendPosition: .bottom,
                    showsDataLabels: true
                )
            }
        }

        let deck = Presentation(slides: slides)
        let data = try deck.data()
        let pkg = try OPCPackage(data: data)

        for idx in 1...ChartKind.allCases.count {
            let chartPath = "/ppt/charts/chart\(idx).xml"
            let chartDoc = try #require(try pkg.xmlPart(chartPath))
            let chartXML = try XMLWriter.serializeToString(chartDoc)
            #expect(chartXML.contains("c:strCache"))
            #expect(chartXML.contains("c:numCache"))
            #expect(chartXML.contains("Q4"))
            #expect(chartXML.contains("19.4"))

            let chartRels = pkg.relationships(for: chartPath)
            let wbRel = try #require(chartRels.first { $0.type == OPCRelationshipTypes.package })
            let wbPath = OPCPackage.resolveTarget(wbRel.target, relativeTo: chartPath)
            let wbBytes = try #require(pkg.partData(wbPath))

            let wbArchive = try ZIPArchive(data: wbBytes)
            #expect(wbArchive["[Content_Types].xml"] != nil)
            #expect(wbArchive["xl/workbook.xml"] != nil)
            let sheetBytes = try #require(wbArchive["xl/worksheets/sheet1.xml"])
            let sheetDoc = try XMLTreeParser.parse(sheetBytes)
            let sheetText = try XMLWriter.serializeToString(sheetDoc)
            #expect(sheetText.contains("Q1"))
            #expect(sheetText.contains("19.4"))
        }

        let reopened = try Presentation(data: data)
        #expect(reopened.slides.count == ChartKind.allCases.count)
        if case .chart(let firstChart) = reopened.slides[0].elements.first {
            #expect(firstChart.chart.categories == categories)
            #expect(firstChart.chart.series.count == 2)
            #expect(firstChart.chart.series[0].values == [12.5, 14.2, 16.8, 19.4])
        } else {
            Issue.record("Expected first element on slide 1 to round-trip as .chart")
        }
    }

    @Test("Tables distribute EMU widths exactly and emit ECMA-376 continuation cells for row/column merges")
    func tableWidthDistributionAndMerges() throws {
        let total = Length.inches(10)
        let cols = SlideTable.distributeWidth(total, across: 3)
        #expect(cols.reduce(.zero, +) == total)

        let rows = [
            SlideTableRow(cells: [
                SlideTableCell("Merged Header", style: TextStyle(fontSize: 14, isBold: true), columnSpan: 2),
                SlideTableCell("Notes", style: TextStyle(fontSize: 14, isBold: true))
            ]),
            SlideTableRow(cells: [
                SlideTableCell("Span Down", rowSpan: 2),
                SlideTableCell("R1C2"),
                SlideTableCell("R1C3")
            ]),
            SlideTableRow(cells: [
                SlideTableCell("R2C2"),
                SlideTableCell("R2C3")
            ])
        ]
        let table = SlideTable(columnWidths: cols, rows: rows)
        let deck = Presentation {
            Slide(layout: .titleOnly, title: "Merged Table") {
                SlideTableElement(table, frame: .inches(x: 1, y: 1.8, width: 10, height: 3), altText: "Summary matrix")
            }
        }

        let validation = deck.validate()
        #expect(!validation.hasErrors)

        let bytes = try deck.data()
        let pkg = try OPCPackage(data: bytes)
        let slideDoc = try #require(try pkg.xmlPart("/ppt/slides/slide1.xml"))
        let slideXML = try XMLWriter.serializeToString(slideDoc)
        #expect(slideXML.contains("gridSpan=\"2\""))
        #expect(slideXML.contains("hMerge=\"1\""))
        #expect(slideXML.contains("rowSpan=\"2\""))
        #expect(slideXML.contains("vMerge=\"1\""))

        let reopen = try Presentation(data: bytes)
        #expect(reopen.slides.count == 1)
    }
}
