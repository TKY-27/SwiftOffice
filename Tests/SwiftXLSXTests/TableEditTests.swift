import Foundation
import SwiftOfficeCore
import SwiftXLSX
import Testing

@Suite struct TableEditTests {
    private func data() throws -> Worksheet {
        let range = try CellRange("A1:B3")
        let table = SpreadsheetTable(name: "Tax", sheetName: "Data", range: range, columnNames: ["Qty", "Price"])
        var sheet = Worksheet(name: "Data", rows: [["Qty", "Price"], [2, 3], [4, 5]], tables: [table])
        sheet["H1"] = Cell(formula: "SUM(Tax[Qty])")
        sheet["H2"] = Cell(formula: "Tax[@Qty]*Tax[@Price]")
        sheet.definedNames = ["LocalTotal": "SUM(Tax[Qty])"]
        sheet.dataValidations = [.init(ranges: [range], formula1: "Tax[Qty]")]
        sheet.conditionalFormats = [.init(ranges: [range], type: .expression, formulas: ["Tax[@Qty]>1"])]
        return sheet
    }

    @Test func copyBindsOnlyItsOwnReferences() throws {
        var book = try Workbook(data: Workbook(sheets: [data()], definedNames: ["Original": "SUM(Tax[Qty])"]).data())
        var copy = book.sheets[0]
        copy.name = "Copy"
        copy["A2"] = 20
        book.sheets.insert(copy, at: 0)
        book.recalculate()
        for result in [book, try Workbook(data: book.data())] {
            let sheet = result.sheets[0]
            #expect(sheet.tables[0].name == "Tax_2")
            #expect(sheet["H1"]?.formula == "SUM(Tax_2[Qty])")
            #expect(sheet["H1"]?.value == .number(24))
            #expect(sheet["H2"]?.formula == "Tax_2[[#This Row],[Qty]]*Tax_2[[#This Row],[Price]]")
            #expect(sheet.definedNames["LocalTotal"] == "SUM(Tax_2[Qty])")
            #expect(sheet.dataValidations.first?.formula1 == "Tax_2[Qty]")
            #expect(sheet.conditionalFormats.first?.formulas == ["Tax_2[[#This Row],[Qty]]>1"])
            #expect(result.definedNames["Original"] == "SUM(Tax[Qty])")
            #expect(result.sheets[1]["H1"]?.value == .number(6))
            #expect(result.sheets[1].tables[0].name == "Tax")
        }
    }

    @Test func chartFormulaBelongsToTheCopy() throws {
        var sheet = try data()
        try sheet.addChart(.columnClustered, from: "A2:A3", at: "C5")
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let path = "/xl/charts/chart1.xml"
        let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        let structured = xml.replacingOccurrences(of: "Data!$A$2:$A$3", with: "Tax[Qty]")
        try #require(structured != xml)
        package.setBinaryPart(path, data: Data(structured.utf8))
        var book = try Workbook(data: package.serialize())
        var copy = book.sheets[0]
        copy.name = "Copy"
        book.sheets.append(copy)
        let result = try OPCPackage(data: book.data())
        let chart = try #require(result.partData("/xl/charts/chart2.xml"))
        #expect(String(decoding: chart, as: UTF8.self).contains("Tax_2[Qty]"))
        #expect(result.partData(path) == package.partData(path))
    }

    @Test func foreignSheetUsesDestinationTabsAndAvoidsReservedNames() throws {
        var source = try data()
        source["J1"] = Cell(formula: "Other!A1+1")
        let foreign = try Workbook(data: Workbook(sheets: [source, Worksheet(name: "Other")]).data()).sheets[0]
        var target = try data()
        target.name = "Here"
        var book = Workbook(sheets: [target], definedNames: ["Tax_2": "1"])
        book.sheets.insert(foreign, at: 0)
        #expect(book.sheets[0].tables[0].name == "Tax_3")
        #expect(book.sheets[1].tables[0].name == "Tax")
        #expect(book.validate().issues.contains {
            $0.code == "XLSX_MISSING_SHEET_REFERENCE" && $0.location == .sheet(0, name: "Data", cell: "J1")
        })
        book.sheets.append(Worksheet(name: "Other", rows: [[41]]))
        book.recalculate()
        #expect(book.sheets[0]["J1"]?.value == .number(42))
        #expect(!book.validate().issues.contains { $0.code == "XLSX_MISSING_SHEET_REFERENCE" })
    }

    @Test func wideningMatchesOnlyUnambiguousColumns() throws {
        var book = try Workbook(sheets: [data()])
        var table = book.sheets[0].tables[0]
        table.range = try CellRange("A1:C3")
        table.columnNames = ["Amount", "Price", "Total"]
        book.sheets[0].tables[0] = table
        #expect(book.sheets[0]["H2"]?.formula == "Tax[@Amount]*Tax[@Price]")
        table.range = try CellRange("A1:D3")
        table.columnNames.insert("Discount", at: 1)
        book.sheets[0].tables[0] = table
        #expect(book.sheets[0]["H2"]?.formula == "Tax[@Amount]*Tax[@Price]")
        table.range = try CellRange("A1:C3")
        table.columnNames.remove(at: 2)
        book.sheets[0].tables[0] = table
        #expect(book.sheets[0]["H2"]?.formula == "Tax[@Amount]*Tax[@Price]")
        #expect(book.validate().issues.contains { $0.code == "XLSX_MISSING_TABLE_COLUMN" })
    }

    @Test func columnEditAndCopyInOneAssignmentHaveDifferentScopes() throws {
        var book = try Workbook(sheets: [data()], definedNames: ["Total": "SUM(Tax[Qty])"])
        var original = book.sheets[0], copy = original
        copy.name = "Copy"
        original.tables[0].columnNames[0] = "Amount"
        book.sheets = [copy, original]
        #expect(book.definedNames["Total"] == "SUM(Tax[Amount])")
        #expect(book.sheets[0]["H1"]?.formula == "SUM(Tax_2[Qty])")
        #expect(book.sheets[1]["H1"]?.formula == "SUM(Tax[Amount])")
    }

    @Test func sourcePartWinsWhenNamesExchange() throws {
        var sheet = try data()
        sheet.tables.append(SpreadsheetTable(name: "VAT", sheetName: "Data", range: try CellRange("D1:E3"),
                                             columnNames: ["Qty", "Price"]))
        var book = try Workbook(data: Workbook(sheets: [sheet]).data())
        var tables = book.sheets[0].tables
        tables[0].name = "VAT"
        tables[1].name = "Tax"
        tables.reverse()
        book.sheets[0].tables = tables
        let saved = try Workbook(data: book.data())
        #expect(saved.sheets[0]["H1"]?.formula == "SUM(VAT[Qty])")
    }

    @Test(arguments: [false, true])
    func tableIdentityAcrossEdits(imported: Bool) throws {
        var sheet = try data()
        sheet.tables.append(SpreadsheetTable(name: "VAT", sheetName: "Data", range: try CellRange("D1:E3"),
                                             columnNames: ["Qty", "Price"]))
        let other = Worksheet(name: "Report", rows: [[Cell(formula: "SUM(Tax[Qty])"), Cell(formula: "SUM(VAT[Qty])")]])
        var book = Workbook(sheets: [sheet, other])
        if imported { book = try Workbook(data: book.data()) }
        // The two report cells follow fixed identities, regardless of order, position or spelling.
        var names = ["Tax", "VAT"], order = [0, 1]
        var seed: UInt64 = 0x6C8E9CF5
        for step in 0..<48 {
            seed = seed &* 6364136223846793005 &+ 1
            let index = Int(seed >> 63)
            var tables = book.sheets[0].tables
            switch (seed >> 32) % 4 {
            case 0:
                tables.swapAt(0, 1)
                order.swapAt(0, 1)
            case 1:
                let original = tables[0].range
                tables[0].range = tables[1].range
                tables[1].range = original
            case 2:
                names[order[index]] = "Rate_\(step)"
                tables[index].name = names[order[index]]
                tables[index].range = try CellRange("A\(step * 4 + 5):B\(step * 4 + 7)")
            default:
                tables[index].range = try CellRange("D\(step * 4 + 5):E\(step * 4 + 7)")
            }
            book.sheets[0].tables = tables
            if imported && step.isMultiple(of: 8) { book = try Workbook(data: book.data()) }
            #expect(book.sheets[1]["A1"]?.formula == "SUM(\(names[0])[Qty])")
            #expect(book.sheets[1]["B1"]?.formula == "SUM(\(names[1])[Qty])")
        }
    }
}
