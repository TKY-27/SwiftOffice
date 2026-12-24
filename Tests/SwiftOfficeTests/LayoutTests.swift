import Foundation
import SwiftOffice
import Testing

@Suite("Paginated Office documents")
struct LayoutTests {
    private func boxes(_ page: OfficePage) -> [TextBox] {
        page.elements.compactMap {
            if case .textBox(let box) = $0 { return box }
            return nil
        }
    }

    @Test func wordBreaksHeadersAndFooters() throws {
        let document = WordDocument(
            blocks: [
                .paragraph("A"), .pageBreak,
                .paragraph(WordParagraph(content: [.text(WordRun("B")), .pageBreak, .text(WordRun("C"))]))
            ],
            pageSetup: .letter, header: [.paragraph("Header")], footer: [.paragraph("Footer")]
        )
        let pages = try document.allPages()
        #expect(pages.count == 3)
        for (page, label) in zip(pages, ["A", "B", "C"]) {
            #expect(page.size == .pt(width: 612, height: 792))
            let text = boxes(page)
            #expect(text.map(\.text.plainText) == ["Header", label, "Footer"])
            #expect(text.first?.frame.y == .pt(36))
            #expect(text.last?.frame.maxY == .pt(748), "the 8 points below the paragraph belong to the footer")
            #expect(text.first(where: { $0.text.plainText == label })?.frame.origin == .pt(x: 72, y: 72))
        }
    }

    @Test func longRichParagraphRemainsReadableAcrossPages() throws {
        let first = String(repeating: "朝の散歩 👩🏻‍💻 ", count: 50)
        let second = String(repeating: "Line 2. ", count: 50)
        let paragraph = WordParagraph(content: [
            .text(WordRun(first, format: WordRunFormat(isBold: true))),
            .text(WordRun(second, format: WordRunFormat(isItalic: true)))
        ])
        let setup = WordPageSetup(width: 300, height: 245)
        let pages = try WordDocument(blocks: [.paragraph(paragraph)], pageSetup: setup).allPages()
        #expect(pages.count > 1)
        let text = pages.flatMap(boxes)
        // Of the last line on a page, only what the line spacing adds may stand in the margin.
        #expect(text.allSatisfy { $0.frame.y >= .pt(72) && $0.frame.maxY <= .pt(176) })
        let runs = text.flatMap { $0.text.paragraphs.flatMap(\.runs) }
        #expect(runs.filter { $0.style.isBold == true }.map(\.plainText).joined() == first)
        #expect(runs.filter { $0.style.isItalic == true }.map(\.plainText).joined() == second)
    }

    @Test func wordTablePageBreaksRepeatHeadingWithoutLosingRows() throws {
        let values = (1...30).map { "Item-\($0)" }
        let table = WordTable([["Name"]] + values.map { [$0] })
        let setup = WordPageSetup(width: 400, height: 300)
        let pages = try WordDocument(blocks: [.table(table)], pageSetup: setup).allPages()
        #expect(pages.count > 1)
        let rows = pages.map { boxes($0).map(\.text.plainText) }
        #expect(rows.allSatisfy { $0.first == "Name" && $0.count > 1 })
        #expect(rows.flatMap { $0.dropFirst() } == values)
    }

    @Test func wordMergedTableAndInlinePicture() throws {
        let table = WordTable(rows: [
            WordTableRow(cells: [WordTableCell(blocks: [.paragraph("Region")], verticalMerge: .restart,
                                              backgroundColor: "FFCC00"), WordTableCell("North")]),
            WordTableRow(cells: [WordTableCell(blocks: [.paragraph("covered")], verticalMerge: .continue), WordTableCell("South")])
        ], columnWidths: [100, 120])
        let image = WordImage(image: ImageAsset(data: Data()), width: 32, height: 32, altText: "logo")
        let line = WordParagraph(content: [.text(WordRun("Before")), .image(image), .text(WordRun("After"))])
        let document = WordDocument(blocks: [.table(table), .paragraph(line)])
        let page = try #require(try document.allPages().first)
        let text = boxes(page)
        #expect(text.map(\.text.plainText) == ["Region", "North", "South", "Before", "After"])
        let cells = page.elements.compactMap { element -> AutoShape? in
            if case .shape(let shape) = element { return shape }
            return nil
        }
        #expect(cells.count == 3)
        let region = try #require(cells.first { $0.fill == .solid(.rgb(255, 204, 0)) })
        #expect(region.frame.maxY == cells.last?.frame.maxY)
        let picture = try #require(page.elements.first { if case .picture = $0 { true } else { false } }?.frame)
        #expect(picture.size == .pt(width: 32, height: 32))
        #expect(text.first { $0.text.plainText == "Before" }?.frame.maxX == picture.x)
        #expect(text.last?.frame.x == picture.maxX)
    }

    @Test func spreadsheetDimensionsMergeAndHiddenValues() throws {
        let formatted = Cell(.number(0.75), style: CellStyle(
            fontColor: "112233", backgroundColor: "FFFF00", isBold: true, numberFormat: "0%"
        ), formula: "3/4")
        var sheet = Worksheet(name: "Sales", rows: [["Title", "covered"], [formatted, "X"], ["sensitive"]])
        sheet[2, 3] = "hidden"
        sheet.columnWidths = [1: 13, 2: 13]
        sheet.rowHeights = [2: 32]
        sheet.hiddenRows = [3]
        sheet.hiddenColumns = [3]
        sheet.mergedRanges = [try CellRange("A1:B1")]
        var ignored = Worksheet(name: "Do not print", rows: [["secret"]])
        ignored.isHidden = true
        let layout = try Workbook(sheets: [ignored, sheet]).pages()
        let pages = try (0..<layout.count).map { try layout.page(at: $0) }
        #expect(pages.count == 1)
        let visible = boxes(try #require(pages.first))
        #expect(visible.map(\.text.plainText) == ["Title", "75%", "X"])
        let title = try #require(visible.first { $0.name == "A1" })
        let number = try #require(visible.first { $0.name == "A2" })
        #expect(title.frame.width == .pt(136.5))
        #expect(number.frame.size == .pt(width: 68.25, height: 32))
        #expect(number.fill == .solid(.rgb(255, 255, 0)))
        #expect(number.text.paragraphs.first?.style.alignment == .trailing)
        #expect(number.text.paragraphs.first?.runs.first?.style.color == .rgb(17, 34, 51))
    }

    @Test func explicitSheetSelectionUsesWorkbookIndices() throws {
        var hidden = Worksheet(name: "Hidden", rows: [["draft"]])
        hidden.isHidden = true
        let book = Workbook(sheets: [hidden, Worksheet(name: "Visible", rows: [["final"]])])
        let selected = try book.pages(ofSheetAt: 0)
        #expect(selected.count == 1)
        #expect(try boxes(selected.page(at: 0)).map(\.text.plainText) == ["draft"])
        #expect(try boxes(book.pages(ofSheetAt: 1).page(at: 0)).map(\.text.plainText) == ["final"])
        for index in [-1, 2] {
            #expect(throws: OfficeError.sheetOutOfRange(index)) { try book.pages(ofSheetAt: index) }
        }
    }

    @Test func sparseWorksheetSkipsBlankTilesAndRetainsPageOrder() throws {
        var sheet = Worksheet(name: "Map")
        try sheet.set("top", at: "A1")
        try sheet.set("right", at: "XFD1")
        try sheet.set("bottom", at: "XFD1048576")
        let layout = try Workbook(sheets: [sheet, Worksheet(name: "Empty")]).pages()
        let pages = try (0..<layout.count).map { try layout.page(at: $0) }
        #expect(pages.map { boxes($0).map(\.text.plainText) } == [
            ["top"], ["right"], ["bottom"]
        ])
        for page in pages {
            #expect(boxes(page).allSatisfy {
                $0.frame.maxX <= page.size.width && $0.frame.maxY <= page.size.height
            })
        }
    }
}

extension WordDocument {
    /// The laid-out pages, for tests that look at more than one.
    func allPages() throws -> [OfficePage] {
        let pages = try pages()
        return try (0..<pages.count).map { try pages.page(at: $0) }
    }
}
