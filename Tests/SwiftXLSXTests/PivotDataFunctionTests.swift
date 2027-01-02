import Foundation
import SwiftOfficeCore
import Testing
@testable import SwiftXLSX

/// The workbook was saved, opened and calculated in Excel 16.112.1. All expected values are from there.
@Suite("GETPIVOTDATA as in Excel")
struct PivotDataFunctionTests {
    private static func book() throws -> Workbook {
        var sheet = Worksheet(name: "Data")
        let rows: [[CellValue]] = [
            ["Region", "Product", "Year", "Sales", "Units", "Color"].map(CellValue.text),
            [.text("East"), .text("Pen"), .number(2_020), .number(10), .number(1), .text("Red")],
            [.text("East"), .text("Pen"), .number(2_021), .number(20), .number(2), .text("Red")],
            [.text("East"), .text("Cup"), .number(2_020), .number(40), .number(3), .text("Blue")],
            [.text("West"), .text("Pen"), .number(2_020), .number(80), .number(4), .text("Blue")],
            [.text("West"), .text("Cup"), .number(2_021), .number(160), .number(5), .text("Red")]
        ]
        for (row, values) in rows.enumerated() {
            for (column, value) in values.enumerated() { sheet[row + 1, column + 1] = Cell(value) }
        }
        sheet["H1"] = Cell(.text("Sales"))
        var book = Workbook(sheets: [sheet])
        let source = try CellRange("A1:F6")
        book.pivotTables = [
            PivotTable(
                name: "P1", sourceSheetName: "Data", sourceRange: source, targetSheetName: "Data", targetOrigin: try CellAddress("A20"),
                rowFields: ["Region", "Product"], columnFields: ["Year"], valueFields: [.init(sourceColumn: "Sales")]
            ),
            PivotTable(
                name: "P2", sourceSheetName: "Data", sourceRange: source, targetSheetName: "Data", targetOrigin: try CellAddress("A40"),
                rowFields: ["Region"], valueFields: [.init(sourceColumn: "Sales"), .init(sourceColumn: "Units", aggregation: .average)],
                showsColumnGrandTotals: false
            )
        ]
        try book.refreshPivotTables()
        return book
    }

    @Test(arguments: [
        ("\"Sales\",$A$20", 310.0), ("\"Sum of Sales\",$A$20", 310), ("\"sum of sales\",$B$22", 310), ("\"Sales\",A20:B22", 310),
        ("\"Sales\",$A$20,\"Year\",2021", 180), ("\"Sales\",$A$20,\"region\",\"EAST\",\"Product\",\"Pen\"", 30),
        ("\"Sales\",$A$20,\"Region\",\"East\",\"Product\",\"Pen\",\"Year\",2020", 10),
        ("\"Sales\",$A$20,\"Year\",\"2020\",\"Product\",\"Pen\",\"Region\",\"East\"", 10),
        ("\"Sales\",$A$20,\"Region\",\"West\",\"Product\",\"Cup\",\"Year\",2020", 0),
        ("\"Sales\",$A$40,\"Region\",\"East\"", 70), ("\"Units\",$A$40,\"Region\",\"East\"", 2),
        ("\"Average of Units\",$A$40,\"Region\",\"West\"", 4.5), ("\"Sales\",$A$40,\"Region\",\"East\",\"Region\",\"East\"", 70),
        ("$H$1&\"\",$A$20", 310)
    ])
    func values(arguments: String, expected: Double) throws {
        let value = try Self.book().evaluate("GETPIVOTDATA(\(arguments))", onSheetAt: 0)
        // Excel gives 0 for a cell that the pivot table leaves empty.
        #expect(value == .number(expected) || expected == 0 && value == .blank)
    }

    @Test(arguments: [
        "\"Sales\",$A$20,\"Region\",\"East\"", "\"Sales\",$A$20,\"Region\",\"East\",\"Year\",2020", "\"Sales\",$A$20,\"Product\",\"Pen\"",
        "\"Sales\",$A$20,\"Region\",\"Nowhere\"", "\"Sales\",$A$20,\"Color\",\"Red\"", "\"Amount\",$A$20", "\"Sales\",$Z$1", "\"Sales\",5",
        "\"\",$A$20", "\"Sales\",$A$20,\"Region\"", "\"Sales\",$A$40", "\"Sales\",$A$20,\"Year\",DATE(2020,1,1)", "$H$1,$A$20",
        "\"Sales\",$A$40,\"Region\",\"East\",\"Region\",\"West\""
    ])
    func whatTheTableDoesNotShowIsAReferenceError(arguments: String) throws {
        #expect(try Self.book().evaluate("GETPIVOTDATA(\(arguments))", onSheetAt: 0) == .error(.ref))
    }

    /// The table has East with Pen and West with Cup, but not East with Cup.
    @Test func onlyRowsAndColumnsThatAreShownHaveValues() throws {
        var book = try Self.book()
        book.sheets[0]["B4"] = Cell(.text("Pen"))
        book.sheets[0]["B5"] = Cell(.text("Cup"))
        func value(_ region: String, _ product: String, _ year: String = "") -> CellValue {
            let items = "\"Region\",\"\(region)\",\"Product\",\"\(product)\"\(year)"
            return book.evaluate("GETPIVOTDATA(\"Sales\",$A$20,\(items))", onSheetAt: 0)
        }
        #expect(value("East", "Cup") == .error(.ref) && value("East", "Cup", ",\"Year\",2020") == .error(.ref))
        #expect(value("East", "Pen") == .number(70) && value("West", "Cup") == .number(240))

        // The same fields along the top of a table without rows.
        book.pivotTables[0].columnFields = book.pivotTables[0].rowFields
        book.pivotTables[0].rowFields = []
        #expect(value("East", "Cup") == .error(.ref) && value("West", "Cup") == .number(240))

        // Where a row and a column meet, a cell can be empty.
        book.pivotTables[0].rowFields = ["Region"]
        book.pivotTables[0].columnFields = ["Product"]
        #expect([.blank, .number(0)].contains(value("East", "Cup")) && value("West", "Cup") == .number(240))
    }

    /// Subtotals count only where the file has them.
    @Test func subtotalsOfAFileHaveValues() throws {
        var book = try Self.book()
        book.pivotTables[0].subtotalFields = ["Region"]
        #expect(book.evaluate("GETPIVOTDATA(\"Sales\",$A$20,\"Region\",\"East\")", onSheetAt: 0) == .number(70))
        #expect(book.evaluate("GETPIVOTDATA(\"Sales\",$A$20,\"Region\",\"East\",\"Year\",2020)", onSheetAt: 0) == .number(50))
        let saved = try Workbook(data: Self.book().data())
        #expect(saved.pivotTables.allSatisfy { $0.subtotalFields.isEmpty }, "new tables are saved without them")
    }

    @Test func aFilterHidesTheOthers() throws {
        var book = try Self.book()
        book.pivotTables[1].filterFields = [.init(sourceColumn: "Color", selectedValues: ["Red"])]
        func value(_ arguments: String) -> CellValue { book.evaluate("GETPIVOTDATA(\"Sales\",$A$40,\(arguments))", onSheetAt: 0) }
        #expect(value("\"Region\",\"East\"") == .number(30) && value("\"Region\",\"East\",\"Color\",\"Red\"") == .number(30))
        #expect(value("\"Region\",\"East\",\"Color\",\"Blue\"") == .error(.ref))
    }

    /// The source can be formulas, which have to be calculated first.
    @Test func theSourceIsCalculatedFirst() throws {
        var book = try Self.book()
        book.sheets[0]["D2"] = Cell(formula: "5*100")
        book.sheets[0]["A10"] = Cell(formula: "GETPIVOTDATA(\"Sales\",$A$20,\"Region\",\"East\",\"Product\",\"Pen\")+1")
        book.recalculate()
        #expect(book.sheets[0]["A10"]?.value == .number(521))
        #expect(try Workbook(data: book.data()).sheets[0]["A10"]?.formula?.hasPrefix("GETPIVOTDATA(") == true)
    }
}
