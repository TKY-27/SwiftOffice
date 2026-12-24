import Foundation
import SwiftOfficeCore
import Testing
@testable import SwiftXLSX

/// Every case here was opened in or typed into Excel 16.112.
@Suite("Formulas that Excel refuses")
struct ExcelFormulaLimitsTests {
    private static let refused = [
        "ABS(1,2)", "PI(1)", "SUM()", "VLOOKUP(1,A2:B3)", "IF(1,2,3,4)", "XLOOKUP(1)", "SWITCH(1,2)", "IFS(1,2,3)", "COUNTIFS(A1,1,A2)",
        "LET(x,1)",
        "ROW(1)", "ROW(\"A1\")", "ROW(SUM(A1))", "ROW(IFERROR(A1,A2))", "COUNTIF({1,2},1)", "COUNTIF(A1:A2*1,1)", "COUNTIF(+A1,1)",
        "COUNTIF(FILTER(A1:A2,A1:A2),1)", "COUNTIF(,1)", "SUMIF(A1:A2,1,)", "SUMIFS(A1,1,1)", "OFFSET(1,1,1)", "SUBTOTAL(9,1)",
        "RANK(1,{1,2})",
        "ISFORMULA(1)", "1E+308", "1E-310", "{1,1E+308}", "1+#SPILL!", "#CALC!", "IF(1,ABS(1,2))", "SHEETS(A1 |)"
    ]
    private static let accepted = [
        "SUM(1,)", "SWITCH(1,2,3)", "LET(x,1,x)", "LET(x,1,y,2,x+y)", "LAMBDA(x,x)(1)", "ROW(IF(1,A1))", "ROW((A1,A2))",
        "ROW(A1:INDEX(A1:A3,2))",
        "ROW(A1 A1:A2)", "ROW(OFFSET(OFFSET(A1,1,1),1,1))", "COUNTIF(A1#,1)", "COUNTIF(@A1:A2,1)", "COUNTIF(#REF!,1)",
        "COUNTIF(anyname,1)",
        "COUNTIF(LET(x,A1,x),1)", "COUNTIF((A1:A2,B1),1)", "AGGREGATE(14,4,{1,2},1)", "SHEET(1)", "9.99999999999999E+307",
        "1E-309", "{#CALC!}",
        "#GETTING_DATA", "NOSUCHFUNCTION(1,2,3)", "ROW(NOSUCHFUNCTION(1))", "SUMIFS(A1:A2,A1:A2,1,B1:B2,2)", "server|topic!item",
        "cmd|' /C calc'!A0", "[1]!Sales[Net]"
    ]

    @Test(arguments: refused)
    func isNotSaved(formula: String) throws {
        var sheet = Worksheet(name: "S")
        sheet["C3"] = Cell(formula: formula)
        let book = Workbook(sheets: [sheet])
        #expect(book.validate().issues.contains { $0.code == "XLSX_INVALID_FORMULA" && $0.severity == .error })
        #expect(throws: OfficeError.self) { try book.data() }
    }

    @Test(arguments: accepted)
    func isSaved(formula: String) throws {
        #expect(Cell.formulaProblem(formula) == nil)
    }

    @Test func nestingAndArgumentCount() {
        func nested(_ count: Int) -> String { String(repeating: "IF(1,", count: count) + "1" + String(repeating: ")", count: count) }
        #expect(Cell.formulaProblem(nested(65)) == nil && Cell.formulaProblem(nested(66)) != nil)
        func sum(_ count: Int) -> String { "SUM(" + Array(repeating: "1", count: count).joined(separator: ",") + ")" }
        #expect(Cell.formulaProblem(sum(255)) == nil && Cell.formulaProblem(sum(256)) != nil)
    }

    @Test func aFormulaFromAFileIsKept() throws {
        var sheet = Worksheet(name: "S", rows: [[1]])
        sheet["B1"] = Cell(formula: "ABS(1)")
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let path = "/xl/worksheets/sheet1.xml"
        let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        package.setBinaryPart(path, data: Data(xml.replacingOccurrences(of: "ABS(1)", with: "ABS(1,2)").utf8))
        var book = try Workbook(data: package.serialize())
        book.sheets[0]["A1"] = 2
        #expect(try Workbook(data: book.data()).sheets[0]["B1"]?.formula == "ABS(1,2)")
    }

    /// Excel stores errors that came after 2007 as #VALUE!, and refuses a file with the new name.
    @Test func newErrorsAreSavedAsValueErrors() async throws {
        var sheet = Worksheet(name: "S", rows: [[1], [2]])
        sheet["C1"] = Cell(formula: "A1:A2")
        sheet["C2"] = "in the way"
        sheet["D1"] = Cell(formula: "FILTER(A1:A2,A1:A2>5)")
        sheet["E1"] = Cell(.error(.field))
        sheet["F1"] = Cell(formula: "1/0")
        var book = Workbook(sheets: [sheet])
        book.recalculate()
        #expect(book.sheets[0]["C1"]?.value == .error(.spill) && book.sheets[0]["D1"]?.value == .error(.calc))
        let saved = try Workbook(data: book.data()).sheets[0]
        for address in ["C1", "D1", "E1"] { #expect(saved[address]?.value == .error(.value)) }
        #expect(saved["F1"]?.value == .error(.div0))
    }

    /// The table repeats the label of its totals row.
    @Test func theLabelOfTotalsFollowsTheCell() throws {
        var sheet = Worksheet(name: "S", rows: [["Item", "Price"], ["Desk", 5], ["Total", 5]])
        var table = SpreadsheetTable(name: "Sales", sheetName: "S", range: try CellRange("A1:B3"), columnNames: ["Item", "Price"])
        table.hasTotalsRow = true
        sheet.tables = [table]
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let path = "/xl/tables/table1.xml"
        let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        let labelled = xml.replacingOccurrences(of: "name=\"Item\"", with: "name=\"Item\" totalsRowLabel=\"Total\"")
        package.setBinaryPart(path, data: Data(labelled.utf8))
        func label(_ book: Workbook) throws -> String? {
            let table = try #require(try OPCPackage(data: book.data()).xmlPart(path)).root
            return table.firstChild(localName: "tableColumns")?.firstChild(localName: "tableColumn")?[attribute: "totalsRowLabel"]
        }
        var book = try Workbook(data: package.serialize())
        #expect(try label(book) == "Total")
        book.sheets[0]["A3"] = "Sum & more"
        #expect(try label(book) == "Sum & more")
        book.sheets[0]["A3"] = 7
        #expect(try label(book) == nil)
    }

    /// Numbers next to dates are not declared as numbers.
    @Test func aPivotSourceWithNumbersAndDates() throws {
        var source = Worksheet(name: "Data", rows: [["Region", "Amount"], ["North", 1.5], ["South", 3]])
        source["B3"] = Cell(.date(Date(timeIntervalSince1970: 1_700_000_000)))
        var book = Workbook(sheets: [source])
        book.pivotTables = [PivotTable(
            name: "P", sourceSheetName: "Data", sourceRange: try CellRange("A1:B3"), targetSheetName: "Pivot",
            targetOrigin: try CellAddress("A3"), rowFields: ["Region"], valueFields: [.init(sourceColumn: "Amount")]
        )]
        try book.refreshPivotTables()
        let cache = try #require(try OPCPackage(data: book.data()).xmlPart("/xl/pivotCache/pivotCacheDefinition1.xml")).root
        let amount = try #require(cache.firstChild(localName: "cacheFields")?.elementChildren.last?.firstChild(localName: "sharedItems"))
        #expect(amount[attribute: "containsDate"] == "1" && amount[attribute: "containsMixedTypes"] == "1")
        #expect(amount[attribute: "containsNumber"] == nil && amount[attribute: "containsSemiMixedTypes"] == "0")
        #expect(amount[attribute: "minDate"] == amount[attribute: "maxDate"] && amount[attribute: "minDate"] != nil)
    }
}
