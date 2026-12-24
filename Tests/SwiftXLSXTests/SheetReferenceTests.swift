import Foundation
import SwiftOfficeCore
import SwiftXLSX
import Testing

@Suite struct SheetReferenceTests {
    @Test func renameUpdatesReferencesBeforeCalculation() throws {
        var book = Workbook(sheets: [
            Worksheet(name: "SUM", rows: [[4]]),
            Worksheet(name: "Report", rows: [[Cell(formula: "SUM( SUM!A1 , 3 )")]],
                      definedNames: ["Here": "SUM!$A$1"])
        ], definedNames: ["SUM": "SUM!A1"])
        book.sheets[1]["B1"] = Cell(formula: #"INDIRECT("SUM!A1")&"x""SUM!A1"&[1]SUM!A1&SUM"#)
        book.sheets[1]["C1"] = Cell("Jump", hyperlink: "#SUM!A1")
        book.sheets[0].name = "New O'Brien"
        #expect(book.sheets[1]["A1"]?.formula == "SUM( 'New O''Brien'!A1 , 3 )")
        #expect(book.sheets[1]["B1"]?.formula == #"INDIRECT("SUM!A1")&"x""SUM!A1"&[1]SUM!A1&SUM"#)
        #expect(book.sheets[1]["C1"]?.hyperlink == "#'New O''Brien'!A1")
        #expect(book.definedNames["SUM"] == "'New O''Brien'!A1")
        #expect(book.sheets[1].definedNames["Here"] == "'New O''Brien'!$A$1")
        book.recalculate()
        #expect(book.sheets[1]["A1"]?.value == .number(7))
        book.sheets[0].name = "sum"
        book.sheets[0].name = "SUM"
        #expect(book.sheets[1]["A1"]?.formula == "SUM( SUM!A1 , 3 )")
    }

    @Test func simultaneousSheetRenamesAndCopies() throws {
        var book = Workbook(sheets: [
            Worksheet(name: "First", rows: [[1]]), Worksheet(name: "Last", rows: [[2]]),
            Worksheet(name: "Report", rows: [[Cell(formula: "First!A1+SUM(First:Last!A1)")]])
        ])
        var copy = book.sheets[0]
        copy.name = "Another"
        book.sheets.append(copy)
        #expect(book.sheets[2]["A1"]?.formula == "First!A1+SUM(First:Last!A1)")
        var tabs = book.sheets
        tabs[0].name = "Last"
        tabs[1].name = "First"
        book.sheets = tabs
        #expect(book.sheets[2]["A1"]?.formula == "Last!A1+SUM(Last:First!A1)")
        book.sheets[0].name = "A B"
        #expect(book.sheets[2]["A1"]?.formula == "'A B'!A1+SUM('A B:First'!A1)")
        let saved = try Workbook(data: book.data())
        #expect(saved.sheets[2]["A1"]?.formula == book.sheets[2]["A1"]?.formula)
    }

    @Test("What a sheet says about itself goes along with a copy", arguments: [false, true])
    func copiedSheetRefersToItself(intoNewWorkbook: Bool) throws {
        func data(_ value: Double) throws -> Worksheet {
            var sheet = Worksheet(name: "Data", rows: [["n", "v"], ["a", Cell(.number(value))]], definedNames: ["Here": "Data!$B$2"])
            sheet["D2"] = Cell(formula: "Data!B2*3+Other!A1")
            try sheet.addChart(.columnClustered, from: "A1:B2", at: "F1")
            return sheet
        }
        var copy = try data(246)
        copy.name = "Second"
        let other = Worksheet(name: "Other", rows: [[1]])
        var book = Workbook(sheets: intoNewWorkbook ? [try data(123), other, copy] : [try data(123), other])
        if !intoNewWorkbook { book.sheets.append(copy) }
        book.recalculate()
        #expect(book.sheets[2]["D2"]?.formula == "Second!B2*3+Other!A1")
        #expect(book.sheets[2]["D2"]?.value == .number(739))
        #expect(book.sheets[0]["D2"]?.value == .number(370))
        #expect(book.sheets[2].definedNames["Here"] == "Second!$B$2")
        let package = try OPCPackage(data: book.data())
        let charts = ["1", "2"].map { String(decoding: package.partData("/xl/charts/chart\($0).xml") ?? Data(), as: UTF8.self) }
        #expect(charts.contains { $0.contains("Second!$B$2") && !$0.contains("Data!") })
    }

    @Test func renamedReferencesInRulesAndDeletedSheets() throws {
        var sheet = Worksheet(name: "Report", rows: [[Cell(formula: "Data!A1"), Cell(formula: #""Data!A1""#)]])
        let range = try CellRange("C1:C5")
        sheet.dataValidations = [.init(ranges: [range], formula1: "Data!A1:A2")]
        sheet.conditionalFormats = [.init(ranges: [range], type: .expression, formulas: ["Data!A1>1"])]
        sheet.sparklineGroups = [.init(items: [.init(location: try CellAddress("B2"), formula: "Data!A1:A2")])]
        var book = Workbook(sheets: [sheet, Worksheet(name: "Data", rows: [[1], [2]])], definedNames: ["Sales": "Data!A1"])
        book.sheets[1].name = "data"
        #expect(book.sheets[0].dataValidations[0].formula1 == "data!A1:A2")
        #expect(book.sheets[0].conditionalFormats[0].formulas == ["data!A1>1"])
        #expect(book.sheets[0].sparklineGroups[0].items[0].formula == "data!A1:A2")
        book.sheets.removeLast()
        let warnings = book.validate().issues.filter { $0.code == "XLSX_MISSING_SHEET_REFERENCE" }
        #expect(warnings.allSatisfy { $0.severity == .warning })
        #expect(warnings.count == 5)
        #expect(warnings.contains { $0.location == .sheet(0, name: "Report", cell: "A1") })
        #expect(warnings.contains { $0.elementName == "Sales" })
        book.sheets.append(Worksheet(name: "DATA", rows: [[5]]))
        #expect(!book.validate().issues.contains { $0.code == "XLSX_MISSING_SHEET_REFERENCE" })
        book.recalculate()
        #expect(book.sheets[0]["A1"]?.value == .number(5))
    }

    @Test func importedNamesAndSharedFormulasSurviveAnAdditionalEdit() throws {
        let source = Worksheet(name: "Data", rows: [[1], [2]], definedNames: ["Local": "Data!A1"])
        var package = try OPCPackage(data: Workbook(sheets: [source, Worksheet(name: "Report")]).data())
        let path = "/xl/workbook.xml"
        let report = "/xl/worksheets/sheet2.xml"
        let names = """
        <definedName name="_xlnm.Print_Area" localSheetId="0">Data!$A$1:$A$2</definedName>
        <definedName name="_xlnm.Print_Titles" localSheetId="0">Data!$1:$1</definedName>
        <definedName name="_xlnm._FilterDatabase" localSheetId="0" hidden="1">Data!$A$1:$A$2</definedName>
        """
        let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        package.setBinaryPart(path, data: Data(xml.replacingOccurrences(of: "</definedNames>", with: names + "</definedNames>").utf8))
        package.setBinaryPart(report, data: Data("""
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <sheetData><row r="1"><c r="A1"><f t="shared" ref="A1:A2" si="0">Data!A1</f><v>1</v></c>
        <c r="B1"><f t="array" ref="B1:B2">Data!A1:A2</f><v>1</v></c></row>
        <row r="2"><c r="A2"><f t="shared" si="0"/><v>2</v></c><c r="B2"><v>2</v></c></row></sheetData>
        <extLst><ext uri="test"><xm:f xmlns:xm="http://schemas.microsoft.com/office/excel/2006/main">Data!A1</xm:f></ext></extLst>
        </worksheet>
        """.utf8))
        var book = try Workbook(data: package.serialize())
        book.sheets[0].name = "Middle"
        book.sheets[0].name = "Final"
        for edit in [false, true] {
            if edit { book.sheets[1]["C3"] = 3 }
            let saved = try OPCPackage(data: book.data())
            let scoped = try #require(saved.xmlPart(path)?.root.firstChild(localName: "definedNames"))
            #expect(scoped.elementChildren.count == 4)
            #expect(scoped.elementChildren.allSatisfy { $0[attribute: "localSheetId"] == "0" && $0.textContent.hasPrefix("Final!") })
            let sheet = String(decoding: try #require(saved.partData(report)), as: UTF8.self)
            #expect(!sheet.contains("Data!"))
            #expect(sheet.contains("Final!A1</xm:f>"))
            #expect(sheet.contains("t=\"shared\""))
            #expect(sheet.contains("t=\"array\""))
        }
        book.sheets.removeFirst()
        #expect(book.validate().issues.contains { $0.code == "XLSX_MISSING_SHEET_REFERENCE" && $0.elementName == "extLst" })
        let deleted = try OPCPackage(data: book.data())
        #expect(try deleted.xmlPart(path)?.root.firstChild(localName: "definedNames") == nil)
        book.sheets.append(Worksheet(name: "Final"))
        let restored = try OPCPackage(data: book.data())
        #expect(try restored.xmlPart(path)?.root.firstChild(localName: "definedNames") == nil)
    }

    @Test func pivotSourceFollowsRenameWithoutRebuildingCache() throws {
        let data = Worksheet(name: "Data", rows: [["Region", "Sales"], ["North", 10]])
        var source = Workbook(sheets: [data])
        source.pivotTables = [PivotTable(name: "Summary", sourceSheetName: "Data", sourceRange: try CellRange("A1:B2"),
                                         targetSheetName: "Pivot", targetOrigin: try CellAddress("A1"), rowFields: ["Region"],
                                         valueFields: [.init(sourceColumn: "Sales")])]
        try source.refreshPivotTables()
        let bytes = try source.data()
        let before = try OPCPackage(data: bytes)
        var book = try Workbook(data: bytes)
        book.sheets[0].name = "Data Set"
        #expect(book.pivotTables.first?.sourceSheetName == "Data Set")
        let after = try OPCPackage(data: book.data())
        let cache = try #require(before.partPaths.first { $0.contains("pivotCacheDefinition") && $0.hasSuffix(".xml") })
        let xml = String(decoding: try #require(after.partData(cache)), as: UTF8.self)
        #expect(xml.contains("sheet=\"Data Set\""))
        for part in before.partPaths where part != cache && part.contains("pivot") {
            #expect(before.partData(part) == after.partData(part))
        }
    }

    @Test func preservedChartAndObjectFormulas() throws {
        let original = Workbook(sheets: [Worksheet(name: "Data"), Worksheet(name: "Dashboard")])
        var package = try OPCPackage(data: original.data())
        let parts = [
            "/xl/charts/chartEx1.xml": "<cx:chartSpace xmlns:cx=\"http://schemas.microsoft.com/office/drawing/2014/chartex\">"
                + "<cx:f>Data!A1</cx:f></cx:chartSpace>",
            "/xl/drawings/drawing1.xml": "<wsDr><sp textlink=\"Data!A1\"/></wsDr>",
            "/xl/tables/table1.xml": "<table><calculatedColumnFormula>Data!A1</calculatedColumnFormula></table>",
            "/xl/queryTables/queryTable1.xml": "<queryTable><parameter formula=\"Data!A1\"/></queryTable>",
            "/docProps/app.xml": "<Properties><TitlesOfParts><vector><lpstr>Data</lpstr><lpstr>Data!Print_Area</lpstr>"
                + "</vector></TitlesOfParts></Properties>"
        ]
        for (path, xml) in parts { package.setBinaryPart(path, contentType: "application/xml", data: Data(xml.utf8)) }
        var book = try Workbook(data: package.serialize())
        book.sheets[0].name = "Data 2"
        let saved = try OPCPackage(data: book.data())
        for path in parts.keys {
            let xml = String(decoding: try #require(saved.partData(path)), as: UTF8.self)
            #expect(xml.contains("Data 2") && !xml.contains("Data!"))
        }
        book.sheets.removeFirst()
        #expect(book.validate().issues.contains {
            $0.code == "XLSX_MISSING_SHEET_REFERENCE" && $0.location == .part("/xl/charts/chartEx1.xml")
        })
    }
}
