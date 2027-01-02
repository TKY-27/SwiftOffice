import Foundation
@testable import SwiftDOCX
import SwiftOfficeCore
@testable import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX
import Testing

/// A document built in code has the same pages as the file it is saved to.
@Suite("Pages before and after saving")
struct SavedLookTests {
    /// What a page draws, one line per property, without names and numbers of objects.
    private static func description(_ page: OfficePage) throws -> [String] {
        var lines: [String] = []
        func add(_ value: Any, path: String) {
            if let color = value as? OfficeColor {
                lines.append("\(path): \(String(describing: page.theme.resolveColor(color)))")
                return
            }
            if let image = value as? ImageAsset {
                lines.append("\(path): picture of \(image.data.count) bytes, \(image.data.hashValue)")
                return
            }
            if var picture = value as? Picture, picture.placement != .stretch, let info = try? picture.image.inspectMetadata() {
                // Saving turns the way to fit a picture into a frame and a crop.
                (picture.frame, picture.crop) = ImageAsset.computePlacement(
                    imageSize: (info.pixelWidth, info.pixelHeight), dpi: (info.dpiX, info.dpiY),
                    targetFrame: picture.frame, placement: picture.placement, manualCrop: picture.crop
                )
                picture.placement = .stretch
                return add(picture, path: path)
            }
            if var style = value as? ParagraphStyle, style.look?.isPlain == true {
                // A paragraph of a file that says nothing looks like one made in code.
                style.look = nil
                return add(style, path: path)
            }
            let mirror = Mirror(reflecting: value)
            if value is Length || mirror.children.isEmpty {
                lines.append("\(path): \(value)")
                return
            }
            for (index, child) in mirror.children.enumerated() {
                let label = child.label ?? String(index)
                if ["shapeID", "sourceSlide", "name", "altText", "id", "endParagraphStyle"].contains(label) { continue }
                add(child.value, path: "\(path).\(label)")
            }
        }
        add(page.size, path: "size")
        add(try page.drawingElements(), path: "elements")
        return lines
    }

    private static func expectSamePages(_ built: OfficePages, _ saved: OfficePages) throws {
        #expect(built.count == saved.count)
        for index in 0..<min(built.count, saved.count) {
            let (before, after) = (try description(built.page(at: index)), try description(saved.page(at: index)))
            let differences = zip(before, after).filter { $0 != $1 }
            #expect(before.count == after.count, "page \(index + 1)")
            for (old, new) in differences.prefix(12) { Issue.record("page \(index + 1)\n  built \(old)\n  saved \(new)") }
        }
    }

    private static func picture() throws -> ImageAsset {
        let page = OfficePage(size: OfficeSize(width: .pt(60), height: .pt(40)), elements: [
            .shape(AutoShape(.rectangle, frame: .pt(x: 0, y: 0, width: 30, height: 40), fill: .solid(.hex("C00000")), stroke: nil))
        ])
        return try ImageAsset(data: page.export(.png(scale: 1)))
    }

    private static let chart = OfficeChart(
        .columnClustered, title: "Sales", categories: ["North", "South"],
        series: [ChartSeries(name: "2025", values: [3, 5]), ChartSeries(name: "2026", values: [4, 6])]
    )

    @Test func wordDocument() throws {
        let image = try Self.picture()
        var plainTable = WordTable([["Without", "borders"], ["one", "two"]])
        plainTable.hasBorders = false
        var justified = WordParagraph("Justified text " + String(repeating: "with some words ", count: 12))
        justified.alignment = .justified
        var document = WordDocument(title: "Report", author: "Author", pageSetup: .a4) {
            WordParagraph("Quarterly report", style: .title)
            WordBlock.heading("Summary")
            WordParagraph(String(repeating: "This paragraph wraps over several lines. ", count: 6))
            for level in 2...9 { WordBlock.heading("Heading \(level)", level: level) }
            WordBlock.listItem("First bullet")
            WordBlock.listItem("Nested bullet", level: 1)
            WordBlock.listItem("Step one", kind: .numbered)
            WordBlock.listItem("Step two", kind: .numbered)
            WordBlock.listItem("Deeper", kind: .numbered, level: 1)
            WordParagraph("Between the lists")
            WordBlock.listItem("Step one again", kind: .numbered)
            WordBlock.table(WordTable([["Region", "Q3"], ["North", "1,200"]]))
            WordParagraph("Between the tables")
            WordBlock.table(plainTable)
            WordParagraph(content: [
                .text(WordRun("A ")), .text(WordRun("link", hyperlink: "https://example.com")),
                .text(WordRun(", H")), .text(WordRun("2", format: WordRunFormat(verticalPosition: .subscript))),
                .text(WordRun("O, 日本語, العربية, ")),
                .text(WordRun("bold", format: WordRunFormat(isBold: true, color: "C00000"))),
                .text(WordRun(" and ")), .text(WordRun("big 日本 عربي", format: WordRunFormat(fontName: "Arial", fontSize: 18)))
            ])
            WordParagraph(content: [.image(WordImage(image: image, width: 90, height: 60))])
            WordParagraph(content: [.chart(WordChart(Self.chart, width: 300, height: 180))])
            WordParagraph(content: [.shape(WordShape(width: 120, height: 40, textBlocks: [WordBlock.paragraph("In a shape")]))])
            justified
        }
        var footer = WordParagraph(content: [
            .text(WordRun("Page ")), .field(.page()), .text(WordRun(" of ")), .field(.numPages())
        ])
        footer.alignment = .center
        document.sections[0].header = [WordBlock.paragraph("Internal")]
        document.sections[0].footer = [WordBlock.paragraph(footer)]
        try Self.expectSamePages(document.pages(), WordDocument(data: document.data()).pages())
    }

    @Test func workbook() throws {
        let money = CellStyle(numberFormat: "#,##0.00 \"EUR\"")
        let header = CellStyle(fontColor: "FFFFFF", backgroundColor: "156082", isBold: true)
        var sheet = Worksheet(name: "Sales", rows: [
            [Cell("Region", style: header), Cell("Date", style: header), Cell("Revenue", style: header)],
            ["North", Cell(.date(Date(timeIntervalSince1970: 1_780_000_000))), Cell(.number(1_234.5), style: money)],
            ["South", Cell(.date(Date(timeIntervalSince1970: 1_781_000_000))), Cell(.number(-2), style: money)],
            [Cell("Wrapped text in a narrow cell", style: CellStyle(wrapsText: true)), 1, 2.5],
            [Cell(.boolean(true)), Cell("centred", style: CellStyle(alignment: .center)), "A long text that runs over empty cells"]
        ])
        sheet.columnWidths = [1: 14, 2: 12, 3: 16]
        sheet.rowHeights = [4: 45]
        sheet.mergedRanges = [try CellRange("A7:C7")]
        sheet["A7"] = Cell("Merged", style: CellStyle(
            fontName: "Arial", fontSize: 16, alignment: .center,
            borders: CellBorders(top: CellBorderEdge(style: .double), bottom: CellBorderEdge(style: .thin, color: "C00000"))
        ))
        sheet.conditionalFormats = [ConditionalFormatRule(
            ranges: [try CellRange("C2:C3")], type: .colorScale, colorScaleColors: ["F8696B", "63BE7B"]
        )]
        sheet.tables = [SpreadsheetTable(
            name: "Table1", sheetName: "Sales", range: try CellRange("E1:F3"), columnNames: ["One", "Two"]
        )]
        for (reference, value) in [("E1", "One"), ("F1", "Two"), ("E2", "a"), ("F2", "b"), ("E3", "c"), ("F3", "d")] {
            sheet[reference] = Cell(.text(value))
        }
        sheet.pageSetup = WorksheetPageSetup(orientation: .landscape, paperSize: 9)
        let size = OfficeSize(width: .pt(240), height: .pt(140))
        sheet.addChart(Self.chart, at: try CellAddress("A9"), size: size)
        sheet.addPicture(try Self.picture(), at: try CellAddress("E9"), size: OfficeSize(width: .pt(60), height: .pt(40)))
        let workbook = Workbook(sheets: [sheet, Worksheet(name: "Plain", rows: [["a", 1], ["b", 2]])])
        try Self.expectSamePages(workbook.pages(), Workbook(data: workbook.data()).pages())
    }

    @Test func presentation() throws {
        let image = try Self.picture()
        var slides = SlideLayoutKind.allCases.map { layout in
            Slide(layout: layout, title: "Title of \(layout)", subtitle: "First line\nSecond line")
        }
        slides.append(Slide(title: "Title", subtitle: "Subtitle"))
        slides.append(Slide(title: "Content") {
            Row {
                TextBox("Some text in a box", frame: .zero)
                ChartElement(Self.chart, altText: "Chart")
            }
        })
        slides.append(Slide(title: "Objects", elements: [
            .shape(AutoShape(.roundedRectangle, frame: .pt(x: 60, y: 150, width: 200, height: 80), text: TextBody("Shape"))),
            .picture(Picture(image, frame: .pt(x: 300, y: 150, width: 90, height: 90))),
            .connector(Connector(from: .pt(x: 60, y: 300), to: .pt(x: 300, y: 340))),
            .table(SlideTableElement(SlideTable(
                columnWidths: [.pt(150), .pt(150)], rows: [SlideTableRow(cells: ["A", "B"]), SlideTableRow(cells: ["1", "2"])]
            ), frame: .pt(x: 400, y: 300, width: 300, height: 80)))
        ]))
        let presentation = Presentation(slides: slides)
        try Self.expectSamePages(presentation.pages(), Presentation(data: presentation.data()).pages())
    }
}
