import Foundation
@testable import SwiftOffice
import Testing

/// openpyxl and other libraries write formulas without results. Only an application that calculates can show them.
@Suite("Formulas without a saved result")
struct MissingResultTests {
    private var document: OfficeDocument {
        var sheet = Worksheet(name: "S", rows: [["Item", 2, 10.5], ["Lamp", 3, 4]])
        sheet["D1"] = Cell(formula: "B1*C1")
        sheet["D2"] = Cell(formula: "SUM(D1,Other!A1)")
        // The application that saved this value knew the function.
        sheet["E1"] = Cell(.text("kept"), formula: "VENDOR(1)")
        // Saved results are not replaced, even when they are out of date.
        sheet["E2"] = Cell(.number(777), formula: "1+1")
        sheet["F1"] = Cell(formula: "SEQUENCE(2)+500")
        return .spreadsheet(Workbook(sheets: [sheet, Worksheet(name: "Other", rows: [[100]])]))
    }

    private func checked(_ text: String) {
        for value in ["21", "121", "kept", "777", "501", "502"] { #expect(text.contains(value), "\(value) missing in \(text)") }
        for formula in ["B1*C1", "SUM(", "VENDOR", "SEQUENCE"] { #expect(!text.contains(formula), "\(formula) in \(text)") }
    }

    @Test func everyOutputShowsResults() throws {
        checked(document.plainText())
        checked(document.markdown())
        checked(try document.html())
        checked(String(decoding: try document.convertData(to: "csv"), as: UTF8.self))
        checked(String(decoding: try document.convertData(to: "tsv"), as: UTF8.self))
        guard case .spreadsheet(let book) = document else { return }
        checked(try book.csv())
        checked(String(decoding: try book.pages(ofSheetAt: 0).page(at: 0).export(.svg), as: UTF8.self))
        #expect(try book.pageCount() == book.pages().count)
        #expect(document.search("121").map(\.place) == ["S!D2"])
    }

    @Test func showingResultsDoesNotChangeTheWorkbook() throws {
        guard case .spreadsheet(let book) = document else { return }
        _ = book.plainText()
        #expect(book.sheets[0]["D1"]?.value == .blank)
        let reopened = try Workbook(data: book.data())
        #expect(reopened.sheets[0]["D1"]?.value == .blank && reopened.sheets[0]["F2"] == nil)
    }
}
