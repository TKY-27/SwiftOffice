import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
@testable import SwiftXLSX
import Testing

@Suite("Fitting columns to their text")
struct AutoFitColumnsTests {
    private static let money = CellStyle(numberFormat: "#,##0.00 \"EUR\"")

    private static func sheet() -> Worksheet {
        var sheet = Worksheet(name: "Sales", rows: [
            ["Region", "Date", "Revenue", "No"],
            ["North", Cell(.date(Date(timeIntervalSince1970: 1_780_000_000))), Cell(.number(1_234_567.5), style: money), 1],
            ["South", Cell(.date(Date(timeIntervalSince1970: 1_781_000_000))), Cell(style: money, formula: "C2*100"), 2]
        ])
        sheet["A5"] = Cell("A title that is merged over all columns of the table")
        let title = (start: CellAddress(uncheckedRow: 5, column: 1), end: CellAddress(uncheckedRow: 5, column: 4))
        sheet.mergedRanges = [CellRange(uncheckedStart: title.start, end: title.end)]
        sheet["A6"] = Cell("A sentence that wraps does not make its column wider", style: CellStyle(wrapsText: true))
        return sheet
    }

    private static func texts(_ workbook: Workbook) throws -> [String] {
        let pages = try workbook.pages()
        return try (0..<pages.count).flatMap { try pages.page(at: $0).elements }.compactMap { element in
            if case .textBox(let box) = element { box.text.plainText } else { nil }
        }
    }

    @Test func everythingIsShown() throws {
        var sheet = Self.sheet()
        #expect(try Self.texts(Workbook(sheets: [sheet])).contains { $0.contains("#") }, "too narrow by default")
        sheet.autoFitColumns()
        let texts = try Self.texts(Workbook(sheets: [sheet]))
        #expect(!texts.contains { $0.contains("#") })
        #expect(texts.contains("123,456,750.00 EUR"), "a formula without a saved result counts with its result")
        let widths = sheet.columnWidths
        #expect(widths[1].map { (6...10).contains($0) } == true, "neither the merged nor the wrapped cell counts")
        #expect((widths[3] ?? 0) > 18 && (widths[4] ?? 9) < 4)
        #expect(sheet["C3"]?.value == .blank, "cells stay as they are")
    }

    /// Accounting formats have the currency at the left edge of the cell. `*` repeats what comes behind it, as in Excel.
    @Test func formatsFillTheCell() throws {
        let formats = ["_($* #,##0.00_)", "0*-", "@*."]
        var sheet = Worksheet(name: "S", rows: formats.enumerated().map { index, format in
            [Cell(index < 2 ? 12 : "ab", style: CellStyle(numberFormat: format))]
        })
        sheet.columnWidths[1] = 30
        let wide = try Self.texts(Workbook(sheets: [sheet]))
        #expect(wide[0].hasPrefix(" $     ") && wide[0].hasSuffix("     12.00"))
        #expect(wide[1].hasPrefix("12-----") && wide[1].allSatisfy { "12-".contains($0) })
        #expect(wide[2].hasPrefix("ab.....") && wide[2].allSatisfy { "ab.".contains($0) })
        sheet.columnWidths[1] = 60
        #expect(try zip(Self.texts(Workbook(sheets: [sheet])), wide).allSatisfy { $0.count > $1.count + 20 })
        sheet.columnWidths[1] = 2
        #expect(try Self.texts(Workbook(sheets: [sheet]))[0].allSatisfy { $0 == "#" })
    }

    /// `_)` leaves room for the parenthesis that negative numbers end with.
    @Test func numbersStandBelowEachOther() throws {
        let style = CellStyle(numberFormat: "0_);(0)")
        let sheet = Worksheet(name: "S", rows: [[Cell(5, style: style)], [Cell(-5, style: style)]])
        let boxes = try Workbook(sheets: [sheet]).pages().page(at: 0).elements.compactMap { element in
            if case .textBox(let box) = element { box.text } else { nil }
        }
        #expect(boxes.map(\.plainText) == ["5", "(5)"])
        #expect(boxes[0].insets.trailing.points > boxes[1].insets.trailing.points + 2)
    }

    @Test func onlyTheColumnsAskedFor() {
        var sheet = Self.sheet()
        sheet.columnWidths = [1: 30]
        sheet.autoFitColumns(2...2)
        #expect(sheet.columnWidths.keys.sorted() == [1, 2] && sheet.columnWidths[1] == 30)
    }

    @Test func longTextHasALimit() {
        var sheet = Worksheet(name: "S", rows: [[Cell(.text(String(repeating: "long ", count: 100)))]])
        sheet["C1"] = Cell(.blank)
        sheet.autoFitColumns()
        #expect(sheet.columnWidths == [1: 60], "and empty columns keep their width")
    }

    @Test func fontsAndTheUnitOfTheWorkbookCount() throws {
        func width(_ style: CellStyle) -> Double {
            var sheet = Worksheet(name: "S", rows: [[Cell("Some words", style: style)]])
            sheet.autoFitColumns()
            return sheet.columnWidths[1] ?? 0
        }
        #expect(width(CellStyle(fontSize: 22)) > width(CellStyle()) * 1.7)
        #expect(width(CellStyle(isBold: true)) > width(CellStyle()))

        // Widths of a workbook set in a larger font count larger digits.
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "S", rows: [["Some words"]])]).data())
        let styles = String(decoding: try #require(package.partData("/xl/styles.xml")), as: UTF8.self)
        let larger = styles.replacingOccurrences(of: "<sz val=\"11\"/>", with: "<sz val=\"22\"/>")
        try #require(larger != styles)
        package.setBinaryPart("/xl/styles.xml", data: Data(larger.utf8))
        var opened = try Workbook(data: package.serialize())
        opened.sheets[0].autoFitColumns()
        let units = try #require(opened.sheets[0].columnWidths[1])
        #expect(abs(units - width(CellStyle())) < 1.5, "twice the text in twice the unit")
        #expect(!(try Self.texts(opened)).isEmpty)
    }
}
