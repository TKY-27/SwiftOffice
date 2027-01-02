import Foundation
import SwiftOffice

/// Creates a Word report and a workbook, and a picture of the first page of each. Usage: Gallery output-directory
@main
struct Gallery {
    static func main() throws {
        let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "gallery", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, document) in [("report", OfficeDocument(report())), ("budget", OfficeDocument(try budget()))] {
            let file = output.appendingPathComponent(name)
            try document.write(to: file.appendingPathExtension(document.format.rawValue))
            try document.pages().page(at: 0).export(.png(scale: 2)).write(to: file.appendingPathExtension("png"))
        }
    }

    /// Text that flows around a chart, and a table.
    static func report() -> WordDocument {
        let chart = OfficeChart(
            .columnClustered, title: "Visits per month", categories: ["Feb", "Mar", "Apr", "May"],
            series: [ChartSeries(name: "Visits", values: [4_105, 4_720, 4_390, 5_025], color: "#156082")]
        )
        let besideText = WordChart(
            chart, width: 250, height: 170, altText: "Visits rose from 4,105 in February to 5,025 in May",
            placement: .floating(horizontalOffset: 218, verticalOffset: 4, wrap: .square), horizontalAnchor: .margin
        )
        return WordDocument(title: "Library visits", footer: [.paragraph("Library report, spring term")]) {
            WordBlock.heading("Library visits, spring term")
            WordParagraph(content: [
                .chart(besideText),
                .text(WordRun("The library counted 18,240 visits from February to May, 12 percent more than last spring. ")),
                .text(WordRun("May was the busiest month", format: WordRunFormat(isBold: true))),
                .text(WordRun(", because the reading room stayed open until midnight before the exams. Loans grew more slowly than visits. "
                    + "Many visitors come to study, and most course books are now available online."))
            ])
            WordParagraph("The study pods were fully booked on every weekday. We propose to add twelve seats on the second floor, where "
                + "the old card catalogue takes up space that nobody uses. The media lab has room for more groups in the morning.")
            WordBlock.heading("Rooms", level: 2)
            WordTable([
                ["Room", "Seats", "Peak use"], ["Reading room", "120", "91%"], ["Study pods", "24", "100%"], ["Media lab", "18", "67%"]
            ])
        }
    }

    /// Formulas, number formats, a color scale and a chart that follows its cells.
    static func budget() throws -> Workbook {
        let head = CellStyle(fontColor: "#FFFFFF", backgroundColor: "#156082", isBold: true)
        let money = CellStyle(numberFormat: "#,##0")
        var sheet = Worksheet(name: "Budget", rows: [
            ["Item", "Planned", "Spent", "Used"].map { Cell(.text($0), style: head) },
            ["Books", Cell(24_000, style: money), Cell(21_350, style: money)],
            ["Journals", Cell(18_500, style: money), Cell(18_120, style: money)],
            ["Furniture", Cell(9_000, style: money), Cell(4_280, style: money)],
            ["Software", Cell(6_400, style: money), Cell(6_900, style: money)]
        ])
        for row in 2...6 {
            sheet["D\(row)"] = Cell(style: CellStyle(numberFormat: "0%"), formula: "C\(row)/B\(row)")
        }
        let total = CellStyle(isBold: true, numberFormat: "#,##0")
        sheet["A6"] = Cell("Total", style: total)
        sheet["B6"] = Cell(style: total, formula: "SUM(B2:B5)")
        sheet["C6"] = Cell(style: total, formula: "SUM(C2:C5)")
        sheet.conditionalFormats = [ConditionalFormatRule(
            ranges: [try CellRange("D2:D5")], type: .colorScale, colorScaleColors: ["#63BE7B", "#FFEB84", "#F8696B"]
        )]
        sheet.autoFitColumns()
        try sheet.addChart(.barClustered, from: "A1:C5", title: "Planned and spent", at: "A8")
        var workbook = Workbook(sheets: [sheet])
        workbook.recalculate()
        return workbook
    }
}
