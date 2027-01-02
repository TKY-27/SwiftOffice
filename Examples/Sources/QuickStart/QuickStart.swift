import Foundation
import SwiftOffice

/// The code shown in the README. Usage: QuickStart output-directory
@main
struct QuickStart {
    static func main() async throws {
        let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "quickstart", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let workbook = try budget()
        try workbook.data().write(to: output.appendingPathComponent("budget.xlsx"))
        try await printRows(of: output.appendingPathComponent("budget.xlsx"))

        let deck = report()
        try deck.data().write(to: output.appendingPathComponent("report.pptx"))
        try fillTemplate(at: output.appendingPathComponent("report.pptx"), into: output)
    }

    static func budget() throws -> Workbook {
        var sheet = Worksheet(name: "Budget", rows: [
            [Cell("Item", style: CellStyle(isBold: true)), "Quantity", "Price", "Total"],
            ["Desks", 12, 340.0],
            ["Chairs", 24, 95.5],
            ["Lamps", 12, 28.0]
        ])
        for row in 2...4 {
            sheet["D\(row)"] = Cell(formula: "B\(row)*C\(row)")
        }
        sheet["D5"] = Cell(formula: "SUM(D2:D4)")
        sheet.autoFitColumns()

        var workbook = Workbook(sheets: [sheet])
        workbook.recalculate()
        print("Total:", workbook.sheets[0]["D5"]?.displayText(uses1904DateSystem: workbook.uses1904DateSystem) ?? "")
        return workbook
    }

    static func printRows(of url: URL) async throws {
        let reader = try StreamingXLSXReader(url: url)
        for try await row in try reader.rows(ofSheetAt: 0) {
            print(row.rowIndex, row.value(atColumn: 1))
        }
    }

    static func report() -> Presentation {
        Presentation {
            Slide(layout: .titleOnly, title: "Library visits, spring term") {
                Column(spacing: .pt(16)) {
                    Row(height: .inches(1.3), spacing: .pt(16)) {
                        Card(title: "Visits", value: "18,240", detail: "+12% on last spring", accent: .hex("156082"))
                        Card(title: "Loans", value: "6,915", detail: "+4%", accent: .hex("196B24"))
                        Card(title: "New members", value: "1,102", detail: "{{CAMPUS}} campus", accent: .hex("E97132"))
                    }
                    Row(spacing: .pt(18)) {
                        ChartElement(
                            OfficeChart(
                                .columnClustered,
                                title: "Visits per month",
                                categories: ["Feb", "Mar", "Apr", "May"],
                                series: [
                                    ChartSeries(name: "Last year", values: [3_620, 4_110, 3_980, 4_575], color: .hex("94A3B8")),
                                    ChartSeries(name: "This year", values: [4_105, 4_720, 4_390, 5_025], color: .hex("156082"))
                                ]
                            ),
                            altText: "Monthly visits, this year and last year"
                        )
                        SlideTableElement(
                            SlideTable(
                                headers: ["Room", "Seats", "Peak use"],
                                rows: [["Reading room", "120", "91%"], ["Study pods", "24", "100%"], ["Media lab", "18", "67%"]]
                            ),
                            altText: "Seats and peak use by room"
                        )
                    }
                }
            }
        }
    }

    static func fillTemplate(at template: URL, into output: URL) throws {
        var document = try OfficeDocument(contentsOf: template)
        print(document.placeholders())
        document.replaceText(["{{CAMPUS}}": "North"])
        try document.write(to: output.appendingPathComponent("report-north.pptx"))
        try document.export(.pdf).write(to: output.appendingPathComponent("report-north.pdf"))
        try document.pages().page(at: 0).export(.png()).write(to: output.appendingPathComponent("report-north.png"))
    }
}
