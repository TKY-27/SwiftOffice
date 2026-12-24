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

    /// Older readers see #VALUE!. Excel follows the value metadata to the actual error.
    @Test func richErrorsKeepTheirFallbackAndIndices() throws {
        var sheet = Worksheet(name: "S", rows: [[1], [2]])
        sheet["C1"] = Cell(formula: "A1:A2")
        sheet["C2"] = "in the way"
        sheet["D1"] = Cell(formula: "FILTER(A1:A2,A1:A2>5)")
        sheet["E1"] = Cell(.error(.field))
        sheet["F1"] = Cell(formula: "1/0")
        var book = Workbook(sheets: [sheet])
        book.recalculate()
        #expect(book.sheets[0]["C1"]?.value == .error(.spill) && book.sheets[0]["D1"]?.value == .error(.calc))
        let bytes = try book.data()
        let package = try OPCPackage(data: bytes)
        let xml = String(decoding: try #require(package.partData("/xl/worksheets/sheet1.xml")), as: UTF8.self)
        #expect(xml.components(separatedBy: "<v>#VALUE!</v>").count == 4)
        #expect(!xml.contains("#SPILL!") && !xml.contains("#CALC!") && !xml.contains("#FIELD!"))
        let records = try #require(package.xmlPart("/xl/richData/rdrichvalue.xml")?.root.children(localName: "rv"))
        #expect(records.map { $0.children(localName: "v").map(\.textContent) } == [["0", "8", "1", "1"], ["13"], ["12"]])
        var edited = try Workbook(data: bytes)
        edited.sheets[0]["G1"] = Cell(.error(.blocked))
        let saved = try Workbook(data: edited.data()).sheets[0]
        let errors = (3...7).map { saved[1, $0]?.value.errorValue }
        #expect(errors == [.spill, .calc, .field, .div0, .blocked])
        let reader = try StreamingXLSXReader(data: bytes)
        try reader.forEachRow(ofSheetAt: 0) { row in
            #expect(row.value(atColumn: 3) == .error(.spill))
            #expect(row.value(atColumn: 4) == .error(.calc))
            return false
        }
    }

    @Test func richErrorsFollowIndirectReferencesAndKeepOtherTypes() throws {
        var sheet = Worksheet(name: "S")
        sheet["A1"] = Cell(.error(.calc))
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let structures = "/xl/richData/rdrichvaluestructure.xml"
        let values = "/xl/richData/rdrichvalue.xml"
        let ns = "http://schemas.microsoft.com/office/spreadsheetml/2017/richdata"
        let schema = """
        <r:rvStructures xmlns:r="\(ns)" count="2">
          <r:s t="_entity"><r:k n="Label" t="s"/></r:s>
          <r:s t="_error"><r:k n="subType" t="i"/><r:k n="errorType" t="i"/></r:s>
        </r:rvStructures>
        """
        let records = """
        <rvData xmlns="\(ns)" count="2">
          <rv s="1"><fb t="e">#VALUE!</fb><v>3</v><v>13</v></rv>
          <rv s="0"><v>Keep me</v></rv>
        </rvData>
        """
        package.setBinaryPart(structures, data: Data(schema.utf8))
        package.setBinaryPart(values, data: Data(records.utf8))
        var book = try Workbook(data: package.serialize())
        #expect(book.sheets[0]["A1"]?.value == .error(.calc))
        book.sheets[0]["B1"] = Cell(.error(.connect))
        book.sheets[0]["C1"] = book.sheets[0]["A1"]
        let saved = try book.data()
        let merged = try OPCPackage(data: saved)
        let all = try #require(merged.xmlPart(values)?.root.children(localName: "rv"))
        #expect(all.count == 4)
        #expect(all[1].textContent == "Keep me")
        #expect(all[3].children(localName: "v").map(\.textContent) == ["13", "3"])
        let reopened = try Workbook(data: saved)
        #expect(reopened.sheets[0]["A1"]?.value == .error(.calc))
        #expect(reopened.sheets[0]["B1"]?.value == .error(.connect))
    }

    @Test func optionalLambdaAndShortFunctions() throws {
        let formula = "LAMBDA(a,[b],IF(ISOMITTED(b),0,b))(1)"
        let saved = "_xlfn.LAMBDA(_xlpm.a,_xlop.b,IF(_xlfn.ISOMITTED(_xlpm.b),0,_xlpm.b))(1)"
        #expect(ExcelNameNormalizer.qualifyFormulaForXML(formula) == saved)
        #expect(ExcelNameNormalizer.stripXMLQualification(saved) == formula)
        #expect(ExcelNameNormalizer.stripXMLQualification("_xlfn.BYROW(A1:B3,_xlfn._xleta.SUM)") == "BYROW(A1:B3,SUM)")
        #expect(ExcelNameNormalizer.qualifyFormulaForXML("GROUPBY(A1:A3,B1:B3,SUM)") == "_xlfn.GROUPBY(A1:A3,B1:B3,_xleta.SUM)")
        let book = Workbook(sheets: [Worksheet(name: "S")])
        #expect(book.evaluate(formula) == .number(0))
        #expect(book.evaluate("LAMBDA(a,[b],IF(ISOMITTED(b),0,b))(1,2)") == .number(2))
        var bytes = Data()
        let writer = StreamingXLSXWriter(sheetName: "S") { bytes.append($0) }
        try writer.writeRow([StreamingCell(column: 1, value: .number(0), formula: formula),
                             StreamingCell(column: 2, value: .error(.python))])
        try writer.finish()
        let sheet = try Workbook(data: bytes).sheets[0]
        #expect(sheet["A1"]?.formula == formula)
        #expect(sheet["B1"]?.value == .error(.python))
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
