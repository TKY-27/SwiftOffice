import Foundation
import SwiftOfficeCore
import SwiftXLSX
import Testing

@Suite struct TableReferenceTests {
    @Test func escapedColumnNamesAreNotRowSpecifiers() throws {
        let ref = "Sales[['#Headers]:[A'['#']'''@]]"
        let parsed = try FormulaParser().parse(ref)
        #expect(parsed == .structuredReference(.init(tableName: "Sales", startColumn: "#Headers", endColumn: "A[#]'@")))
        let xml = ExcelNameNormalizer.qualifyFormulaForXML("UNIQUE(" + ref + ")")
        #expect(xml == "_xlfn.UNIQUE(" + ref + ")")
    }

    /// Excel shows `#REF!` or refuses the file if it holds the short form.
    @Test(arguments: [
        ("Sales[@Net]*2", "Sales[[#This Row],[Net]]*2"),
        ("[@Net]*2", "[[#This Row],[Net]]*2"),
        ("SUM(Sales[@[Net sales]])", "SUM(Sales[[#This Row],[Net sales]])"),
        ("SUM(Sales[@[Net]:[Gross]])", "SUM(Sales[[#This Row],[Net]:[Gross]])"),
        ("COLUMNS(Sales[@])", "COLUMNS(Sales[#This Row])"),
        ("SUM(Sales[@['@ home]])", "SUM(Sales[[#This Row],['@ home]])"),
        ("SUM( Sales['@Net] )&\"[@Net]\"", "SUM( Sales['@Net] )&\"[@Net]\"")
    ])
    func rowReferencesAreSavedInTheirLongForm(shown: String, saved: String) throws {
        #expect(ExcelNameNormalizer.qualifyFormulaForXML(shown) == saved)
        #expect(ExcelNameNormalizer.qualifyFormulaForXML(saved) == saved)
        #expect(try FormulaParser().parse(shown) == FormulaParser().parse(saved))
    }

    @Test func aReferenceToTheRowIsNotAnArrayFormula() throws {
        var book = try sample()
        book.recalculate()
        let sheet = try #require(try OPCPackage(data: book.data()).partData("/xl/worksheets/sheet1.xml"))
        let xml = String(decoding: sheet, as: UTF8.self)
        #expect(xml.contains("<c r=\"B2\"><f>[[#This Row],[Net]]*2</f><v>6</v></c>"))
        #expect(xml.contains("<formula>[[#This Row],[Net]]&gt;1</formula>"))
    }

    private func sample() throws -> Workbook {
        let range = try CellRange("A1:B2")
        let table = SpreadsheetTable(name: "Sales", sheetName: "Data", range: range, columnNames: ["Net", "Gross"])
        var sheet = Worksheet(name: "Data", rows: [["Net", "Gross"], [3, Cell(formula: "[@Net]*2")]], tables: [table])
        sheet["D1"] = Cell(formula: "SUM(Sales[Net])")
        sheet.dataValidations = [.init(ranges: [range], formula1: "Sales[Net]")]
        sheet.conditionalFormats = [.init(ranges: [range], type: .expression, formulas: ["[@Net]>1"])]
        return Workbook(sheets: [sheet], definedNames: ["Span": "Sales[[#Headers],[Net]:[Gross]]"])
    }

    @Test func headerAndModelRenamePropagateThroughRepeatedSaves() throws {
        var package = try OPCPackage(data: sample().data())
        for number in 1...2 {
            let link = #"<externalLink xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"/>"#
            package.setBinaryPart("/xl/externalLinks/externalLink\(number).xml", data: Data(link.utf8))
            package.addRelationship(
                from: "/xl/workbook.xml", type: OPCNamespaces.relationships + "/externalLink",
                target: "externalLinks/externalLink\(number).xml"
            )
        }
        var book = try Workbook(data: package.serialize())
        // Text and tables of other workbooks are not the table of this one.
        let literal = #""Sales[Net]"&[1]Data!Sales[Net]&'[2]Data'!Sales[Net]"#
        book.sheets[0]["D2"] = Cell(formula: literal)
        book.sheets[0]["A1"] = "Net sales"
        #expect(book.sheets[0].tables[0].columnNames == ["Net sales", "Gross"])
        #expect(book.sheets[0]["B2"]?.formula == "[[#This Row],[Net sales]]*2")
        book.sheets[0].tables[0].name = "Revenue"
        book.sheets[0].tables[0].columnNames[1] = "Total"
        #expect(book.replaceText("Net sales", with: "Earnings") == 1)
        book.sheets[0].name = "Results"
        book.sheets[0].tables[0].name = "Figures"
        book.sheets[0].cells[try CellAddress("A1")] = "Final"
        for result in [book, try Workbook(data: book.data())] {
            let sheet = result.sheets[0]
            #expect(sheet["B1"]?.value == .text("Total"))
            #expect(sheet["B2"]?.formula == "[[#This Row],[Final]]*2")
            #expect(sheet["D1"]?.formula == "SUM(Figures[Final])")
            #expect(sheet["D2"]?.formula == literal)
            #expect(sheet.tables[0].columnNames == ["Final", "Total"])
            #expect(sheet.dataValidations.first?.formula1 == "Figures[Final]")
            #expect(sheet.conditionalFormats.first?.formulas == ["[[#This Row],[Final]]>1"])
            #expect(result.definedNames["Span"] == "Figures[[#Headers],[Final]:[Total]]")
            #expect(!result.validate().issues.contains { $0.code.contains("MISSING_TABLE") })
        }
        book.recalculate()
        #expect(book.sheets[0]["D1"]?.value == .number(3))
        #expect(book.sheets[0]["B2"]?.value == .number(6))
    }

    @Test func editingAStandaloneSheetAndSanitizingTheTableName() throws {
        var sheet = try sample().sheets[0]
        sheet["A1"] = "Cost"
        var book = Workbook(sheets: [sheet])
        book.sheets[0].tables[0].name = "New Sales"
        #expect(book.sheets[0]["D1"]?.formula == "SUM(New_Sales[Cost])")
        #expect(book.validate().issues.contains { $0.code == "XLSX_TABLE_NAME_SANITIZED" })
        let saved = try Workbook(data: book.data())
        #expect(saved.sheets[0].tables[0].name == "New_Sales")
        #expect(saved.sheets[0]["D1"]?.formula == "SUM(New_Sales[Cost])")
    }

    @Test func headerTypesEscapingAndUniqueness() throws {
        var book = try sample()
        book.sheets[0]["A1"] = "gross"
        #expect(book.sheets[0].tables[0].columnNames == ["gross2", "Gross"])
        book.sheets[0]["B1"] = nil
        #expect(book.sheets[0]["B1"]?.value == .text("Column2"))
        book.sheets[0]["A1"] = 42
        #expect(book.sheets[0]["A1"]?.value == .text("42"))
        book.sheets[0]["B1"] = Cell(.date(Date(timeIntervalSince1970: 0)))
        #expect(book.sheets[0]["B1"]?.value == .text("1970-01-01 00:00:00"))
        book.sheets[0]["A1"] = "A[#]'@"
        #expect(book.sheets[0]["D1"]?.formula == "SUM(Sales[A'['#']'''@])")
        book = try Workbook(data: book.data())
        book.sheets[0]["A1"] = "Line\nbreak"
        let saved = try book.data()
        let part = try #require(OPCPackage(data: saved).partData("/xl/tables/table1.xml"))
        #expect(String(decoding: part, as: UTF8.self).contains("Line_x000a_break"))
        let read = try Workbook(data: saved)
        #expect(read.sheets[0]["D1"]?.formula == "SUM(Sales[Line\nbreak])")
        #expect(read.sheets[0]["A1"]?.value == .text("Line\nbreak"))
        #expect(read.sheets[0].tables[0].columnNames.first == "Line\nbreak")
    }

    @Test func headerlessTableKeepsItsFirstRowAndLocalScope() throws {
        var book = try sample()
        let other = SpreadsheetTable(name: "Other", sheetName: "Data", range: try CellRange("A4:B5"),
                                     columnNames: ["Net", "Gross"], hasHeaderRow: false)
        book.sheets[0].tables.append(other)
        book.sheets[0]["A4"] = 99
        book.sheets[0]["B4"] = Cell(formula: "[@Net]+Sales[Net]")
        book.sheets[0]["A1"] = "Delta"
        book.sheets[0].tables[1].columnNames[0] = "Cost"
        let read = try Workbook(data: book.data())
        #expect(read.sheets[0]["A4"]?.value == .number(99))
        #expect(read.sheets[0]["B4"]?.formula == "[[#This Row],[Cost]]+Sales[Delta]")
        #expect(read.sheets[0]["B2"]?.formula == "[[#This Row],[Delta]]*2")
    }

    @Test func shrinkingTableReportsMissingColumnsWithoutRetargeting() throws {
        var book = try sample()
        book.sheets[0]["D3"] = Cell(formula: "SUM(Sales[Gross])")
        book.sheets[0].tables[0].range = try CellRange("A1:A2")
        let issues = book.validate().issues.filter { $0.code == "XLSX_MISSING_TABLE_COLUMN" }
        #expect(issues.count == 2)
        #expect(issues.allSatisfy { $0.severity == .warning && $0.message.contains("Gross") })
        #expect(issues.contains { $0.location == .sheet(0, name: "Data", cell: "D3") })
        #expect(book.sheets[0]["D3"]?.formula == "SUM(Sales[Gross])")
        #expect(book.validate().issues.contains { $0.code == "XLSX_AMBIGUOUS_TABLE_REFERENCE" })
    }

    @Test func simultaneousSheetAndColumnEditKeepsPivotFields() throws {
        let range = try CellRange("A1:B2")
        let table = SpreadsheetTable(name: "Sales", sheetName: "Data", range: range, columnNames: ["Region", "Amount"])
        let sheet = Worksheet(name: "Data", rows: [["Region", "Amount"], ["East", 5]], tables: [table])
        let pivot = PivotTable(name: "Summary", sourceSheetName: "Data", sourceRange: range,
                               targetSheetName: "Pivot", targetOrigin: try CellAddress("A1"), rowFields: ["Region"],
                               valueFields: [.init(sourceColumn: "Amount")])
        var source = Workbook(sheets: [sheet], pivotTables: [pivot])
        try source.refreshPivotTables()
        var book = try Workbook(data: source.data())
        var edited = book.sheets[0]
        edited.name = "Results"
        edited["B1"] = "Revenue"
        book.sheets[0] = edited
        for result in [book, try Workbook(data: book.data())] {
            #expect(result.pivotTables.first?.sourceSheetName == "Results")
            #expect(result.pivotTables.first?.valueFields.first?.sourceColumn == "Revenue")
        }
        try book.refreshPivotTables()
    }

    /// Two sheets that add up the table `Sales` of the first one.
    private func salesReport() throws -> Workbook {
        let table = SpreadsheetTable(name: "Sales", sheetName: "Data", range: try CellRange("A1:A2"), columnNames: ["Amount"])
        var data = Worksheet(name: "Data", rows: [["Amount"], [10]], tables: [table])
        data["C1"] = Cell(formula: "SUM(Sales[Amount])")
        var report = Worksheet(name: "Report")
        report["A1"] = Cell(formula: "SUM(Sales[Amount])")
        return Workbook(sheets: [data, report], definedNames: ["Total": "SUM(Sales[Amount])"])
    }

    @Test func aRenamedTableOfACopiedSheetLeavesOtherSheetsAlone() throws {
        for base in [try salesReport(), try Workbook(data: salesReport().data())] {
            var book = base
            var copy = book.sheets[0]
            copy.name = "Extra"
            copy.tables[0].name = "ExtraSales"
            copy["A2"] = 100
            book.sheets.append(copy)
            book.recalculate()
            #expect(book.sheets[0]["C1"]?.value == .number(10))
            #expect(book.sheets[1]["A1"]?.value == .number(10))
            #expect(book.sheets[2]["C1"]?.value == .number(100))
            #expect(book.sheets[2]["C1"]?.formula == "SUM(ExtraSales[Amount])")
            #expect(book.definedNames["Total"] == "SUM(Sales[Amount])")
            let opened = try Workbook(data: book.data())
            #expect(opened.sheets.map { $0.tables.map(\.name) } == [["Sales"], [], ["ExtraSales"]])
            #expect(opened.sheets[1]["A1"]?.formula == "SUM(Sales[Amount])")

            let combined = Workbook(sheets: [base.sheets[0], base.sheets[1], copy])
            #expect(combined.sheets[1]["A1"]?.formula == "SUM(Sales[Amount])")
            #expect(combined.sheets[2]["C1"]?.formula == "SUM(ExtraSales[Amount])")

            book.sheets[0].tables[0].name = "Revenue"
            #expect(book.sheets[1]["A1"]?.formula == "SUM(Revenue[Amount])")
            #expect(book.sheets[2]["C1"]?.formula == "SUM(ExtraSales[Amount])")
            #expect(book.definedNames["Total"] == "SUM(Revenue[Amount])")
        }
    }

    @Test func theOriginalKeepsItsTableNameBehindACopy() throws {
        var book = try Workbook(data: salesReport().data())
        var copy = book.sheets[0]
        copy.name = "Extra"
        copy.tables[0].name = "ExtraSales"
        book.sheets.insert(copy, at: 0)
        var opened = try Workbook(data: book.data())
        #expect(opened.sheets.map(\.name) == ["Extra", "Data", "Report"])
        #expect(opened.sheets.map { $0.tables.map(\.name) } == [["ExtraSales"], ["Sales"], []])
        opened.recalculate()
        #expect(opened.sheets[2]["A1"]?.value == .number(10))
        #expect(opened.sheets[1]["C1"]?.value == .number(10))
        #expect(opened.formulaErrors().isEmpty)
    }

    @Test("A pivot table can take its data from a name", arguments: ["Data!$A$1:$B$3", "=Source", "OFFSET(Data!$A$1,0,0,3,2)"])
    func namedPivotSource(formula: String) throws {
        let data = Worksheet(name: "Data", rows: [["Region", "Amount"], ["East", 1], ["West", 4]])
        let pivot = PivotTable(name: "Summary", sourceSheetName: "Data", sourceRange: try CellRange("A1:B3"),
                               targetSheetName: "Pivot", targetOrigin: try CellAddress("A1"), rowFields: ["Region"],
                               valueFields: [.init(sourceColumn: "Amount")])
        var source = Workbook(sheets: [data], definedNames: ["Sales": formula, "Source": "Data!$A$1:$B$3"], pivotTables: [pivot])
        try source.refreshPivotTables()
        var package = try OPCPackage(data: source.data())
        let path = "/xl/pivotCache/pivotCacheDefinition1.xml"
        let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        let named = xml.replacingOccurrences(of: "ref=\"A1:B3\" sheet=\"Data\"", with: "name=\"Sales\"")
        #expect(named != xml)
        package.setBinaryPart(path, data: Data(named.utf8))

        var book = try Workbook(data: package.serialize())
        let isKnown = !formula.contains("OFFSET")
        #expect(book.pivotTables.count == (isKnown ? 1 : 0))
        #expect(book.validate().issues.contains { $0.code == "XLSX_PIVOT_SOURCE_UNKNOWN" } == !isKnown)
        guard isKnown else { return }
        book.sheets[0]["B2"] = 30
        try book.refreshPivotTables()
        #expect(book.sheets[1]["B4"]?.value == .number(34))
        let saved = try OPCPackage(data: book.data())
        let cache = try #require(saved.partPaths.first { $0.contains("pivotCacheDefinition") && $0.hasSuffix(".xml") })
        let written = String(decoding: try #require(saved.partData(cache)), as: UTF8.self)
        #expect(written.contains("<worksheetSource name=\"Sales\"/>") && written.contains("v=\"30\""))
        #expect(try Workbook(data: book.data()).pivotTables == book.pivotTables)
    }

    /// A workbook as Excel writes it, with a pivot table that takes its data from `source`.
    private func workbook(source: String, sheets: [Worksheet], names: [String: String] = [:]) throws -> Workbook {
        let pivot = PivotTable(name: "Summary", sourceSheetName: "Data", sourceRange: try CellRange("A1:B3"),
                               targetSheetName: "Pivot", targetOrigin: try CellAddress("A1"), rowFields: ["Region"],
                               valueFields: [.init(sourceColumn: "Amount")])
        var book = Workbook(sheets: sheets, definedNames: names, pivotTables: [pivot])
        try book.refreshPivotTables()
        var package = try OPCPackage(data: book.data())
        let path = "/xl/pivotCache/pivotCacheDefinition1.xml"
        let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        package.setBinaryPart(path, data: Data(xml.replacingOccurrences(of: "ref=\"A1:B3\" sheet=\"Data\"", with: source).utf8))
        return try Workbook(data: package.serialize())
    }

    private func pivotSource(_ book: Workbook) throws -> String {
        let package = try OPCPackage(data: book.data())
        let path = try #require(package.partPaths.first { $0.contains("pivotCacheDefinition") && $0.hasSuffix(".xml") })
        let source = try package.xmlPart(path)?.root.firstChild(localName: "cacheSource")?.firstChild(localName: "worksheetSource")
        return try #require(source).attributes.map { $0.name + "=" + $0.value }.sorted().joined(separator: " ")
    }

    @Test("A refresh follows the source of a pivot table", arguments: ["workbook", "sheet", "alias", "table"])
    func pivotSourceThatGrows(kind: String) throws {
        var data = Worksheet(name: "Data", rows: [["Region", "Amount"], ["East", 1], ["West", 4], ["Later", 60]])
        var names: [String: String] = [:]
        switch kind {
        case "sheet": data.definedNames["Sales"] = "Data!$A$1:$B$3"
        case "alias": names = ["Sales": "Rows", "Rows": "Data!$A$1:$B$3"]
        case "table":
            data.tables = [
                SpreadsheetTable(name: "Sales", sheetName: "Data", range: try CellRange("A1:B3"), columnNames: ["Region", "Amount"])
            ]
        default: names["Sales"] = "Data!$A$1:$B$3"
        }
        let source = kind == "sheet" ? "name=\"Sales\" sheet=\"Data\"" : "name=\"Sales\""
        var book = try workbook(source: source, sheets: [data], names: names)
        #expect(book.sheets[1]["B4"]?.value == .number(5))
        switch kind {
        case "sheet": book.sheets[0].definedNames["Sales"] = "Data!$A$1:$B$4"
        case "alias": book.definedNames["Rows"] = "Data!$A$1:$B$4"
        case "table": book.sheets[0].tables[0].range = try CellRange("A1:B4")
        default: book.definedNames["Sales"] = "Data!$A$1:$B$4"
        }
        try book.refreshPivotTables()
        #expect(book.sheets[1]["B5"]?.value == .number(65))
        #expect(try pivotSource(book) == source.replacingOccurrences(of: "\"", with: ""))
        var opened = try Workbook(data: book.data())
        #expect(opened.pivotTables == book.pivotTables)
        try opened.refreshPivotTables()
        #expect(opened.sheets[1]["B5"]?.value == .number(65))
    }

    @Test("Saving between two refreshes keeps the name of the source", arguments: [false, true])
    func savedBetweenRefreshes(json: Bool) throws {
        let rows: [[Cell]] = [["Region", "Amount"], ["East", 1], ["West", 4]]
        var book = try workbook(source: "name=\"Sales\"", sheets: [Worksheet(name: "Data", rows: rows)], names: ["Sales": "Data!$A$1:$B$3"])
        book.sheets[0]["B2"] = 30
        try book.refreshPivotTables()
        book.sheets[0]["A4"] = "Later"
        book.sheets[0]["B4"] = 60
        book.definedNames["Sales"] = "Data!$A$1:$B$4"
        if json { book = try JSONDecoder().decode(Workbook.self, from: JSONEncoder().encode(book)) }
        #expect(try pivotSource(book) == "name=Sales")
        var opened = try Workbook(data: book.data())
        try opened.refreshPivotTables()
        #expect(opened.sheets[1]["B5"]?.value == .number(94))
    }

    @Test func aPivotSourceThatIsGoneIsReported() throws {
        let data = Worksheet(name: "Data", rows: [["Region", "Amount"], ["East", 1], ["West", 4]])
        var book = try workbook(source: "name=\"Sales\"", sheets: [data], names: ["Sales": "Data!$A$1:$B$3"])
        #expect(!book.validate().issues.contains { $0.code == "XLSX_PIVOT_SOURCE_UNKNOWN" })
        book.definedNames["Sales"] = nil
        #expect(book.validate().issues.contains { $0.code == "XLSX_PIVOT_SOURCE_UNKNOWN" })
        #expect(throws: OfficeError.self) { try book.refreshPivotTables() }
        #expect(try Workbook(data: book.data()).sheets.count == 2)
        // A range that the program sets stands on its own.
        book.pivotTables[0].sourceRange = try CellRange("A1:B2")
        try book.refreshPivotTables()
        #expect(book.sheets[1]["B3"]?.value == .number(1))
        #expect(try pivotSource(book) == "ref=A1:B2 sheet=Data")
    }

    @Test func aRenameAfterARefreshKeepsTheNewPivotData() throws {
        let range = try CellRange("A1:B3")
        let data = Worksheet(name: "Data", rows: [["Region", "Amount"], ["East", 1], ["West", 4]])
        let pivot = PivotTable(name: "Summary", sourceSheetName: "Data", sourceRange: range,
                               targetSheetName: "Pivot", targetOrigin: try CellAddress("A1"), rowFields: ["Region"],
                               valueFields: [.init(sourceColumn: "Amount")])
        var source = Workbook(sheets: [data, Worksheet(name: "Notes")], pivotTables: [pivot])
        try source.refreshPivotTables()
        for renamed in ["Pivot", "Data", "Notes"] {
            var book = try Workbook(data: source.data())
            book.sheets[0]["B2"] = 30
            try book.refreshPivotTables()
            let index = try #require(book.sheets.firstIndex { $0.name == renamed })
            book.sheets[index].name = "Other"
            let saved = try OPCPackage(data: book.data())
            let records = saved.partPaths.filter { $0.contains("pivotCacheDefinition") && $0.hasSuffix(".xml") }
            #expect(records.count == 1)
            let path = try #require(records.first)
            let xml = String(decoding: try #require(saved.partData(path)), as: UTF8.self)
            #expect(xml.contains("v=\"30\"") && !xml.contains("v=\"1\""), "\(renamed)")
        }
    }

    @Test func aRefreshReplacesTheSavedPivotDataOnlyWhenItChanged() throws {
        let range = try CellRange("A1:B4")
        let data = Worksheet(name: "Data", rows: [["Region", "Amount"], ["East", 1], ["West", 4], ["West", 5]])
        let pivot = PivotTable(name: "Summary", sourceSheetName: "Data", sourceRange: range,
                               targetSheetName: "Pivot", targetOrigin: try CellAddress("A1"), rowFields: ["Region"],
                               valueFields: [.init(sourceColumn: "Amount")])
        var source = Workbook(sheets: [data], pivotTables: [pivot])
        try source.refreshPivotTables()
        var package = try OPCPackage(data: source.data())
        let definition = "/xl/pivotTables/pivotTable1.xml"
        var document = try #require(try package.xmlPart(definition))
        document.root[attribute: "rowHeaderCaption"] = "Area"
        try package.setXMLPart(definition, contentType: nil, document: document)

        var book = try Workbook(data: package.serialize())
        try book.refreshPivotTables()
        let same = try OPCPackage(data: book.data())
        #expect(try same.xmlPart(definition)?.root[attribute: "rowHeaderCaption"] == "Area")

        // The total stays the same, but the records behind it do not.
        book.sheets[0]["B3"] = 5
        book.sheets[0]["B4"] = 4
        book.sheets[0]["A3"] = "North"
        try book.refreshPivotTables()
        let saved = try OPCPackage(data: book.data())
        let definitions = saved.partPaths.filter { $0.hasPrefix("/xl/pivotTables/") && $0.hasSuffix(".xml") }
        #expect(definitions.count == 1)
        let definitionPath = try #require(definitions.first)
        let root = try #require(try saved.xmlPart(definitionPath)?.root)
        #expect(root.firstChild(localName: "location")?[attribute: "ref"] == "A1:B5")
        let caches = saved.partPaths.filter { $0.contains("pivotCacheDefinition") && $0.hasSuffix(".xml") }
        #expect(caches.count == 1)
        let cachePath = try #require(caches.first)
        let fields = try #require(try saved.xmlPart(cachePath)?.root.firstChild(localName: "cacheFields"))
        let regions = fields.elementChildren.first?.firstChild(localName: "sharedItems")?.elementChildren.compactMap { $0[attribute: "v"] }
        #expect(Set(regions ?? []) == ["East", "North", "West"])
        #expect(try Workbook(data: book.data()).pivotTables == book.pivotTables)
    }

    @Test func renamesKeepQueryLinksAndRewritePreservedFormulas() throws {
        var package = try OPCPackage(data: sample().data())
        let path = "/xl/tables/table1.xml"
        let query = "/xl/queryTables/queryTable1.xml"
        let chart = "/xl/charts/chart1.xml"
        let cache = "/xl/pivotCache/pivotCacheDefinition1.xml"
        var table = try #require(try package.xmlPart(path))
        var columns = try #require(table.root.firstChild(localName: "tableColumns"))
        var column = columns.elementChildren[1]
        column[attribute: "id"] = "17"
        column[attribute: "queryTableFieldId"] = "5"
        column.children = [.element(SwiftOfficeCore.XMLElement("calculatedColumnFormula", children: [.text("[@Net]*2")]))]
        columns.children[1] = .element(column)
        let pos = try #require(table.root.children.firstIndex {
            if case .element(let e) = $0 { e.localName == "tableColumns" } else { false }
        })
        table.root.children[pos] = .element(columns)
        try package.setXMLPart(path, contentType: nil, document: table)
        let parts = [
            query: "<queryTable><queryTableField id=\"5\" name=\"Source\" tableColumnId=\"17\"/></queryTable>",
            chart: "<chartSpace><f>Sales[Net]</f></chartSpace>",
            cache: "<pivotCacheDefinition><cacheSource><worksheetSource name=\"Sales\"/></cacheSource>"
                + "<cacheFields><cacheField name=\"Net\"/></cacheFields></pivotCacheDefinition>"
        ]
        for (name, xml) in parts { package.setBinaryPart(name, contentType: "application/xml", data: Data(xml.utf8)) }
        package.addRelationship(from: path, type: OPCNamespaces.relationships + "/queryTable", target: "../queryTables/queryTable1.xml")
        var book = try Workbook(data: package.serialize())
        var sheet = book.sheets[0]
        sheet.name = "Numbers"
        sheet["A1"] = "Count"
        sheet.tables[0].name = "Figures"
        book.sheets[0] = sheet
        let saved = try OPCPackage(data: book.data())
        #expect(saved.relationships(for: path) == package.relationships(for: path))
        #expect(saved.partData(query) == package.partData(query))
        let output = try #require(saved.xmlPart(path)?.root.firstChild(localName: "tableColumns")?.elementChildren.last)
        #expect(output[attribute: "id"] == "17")
        #expect(output[attribute: "queryTableFieldId"] == "5")
        #expect(output.firstChild(localName: "calculatedColumnFormula")?.textContent == "[@Count]*2")
        #expect(try saved.xmlPart(chart)?.root.firstChild(localName: "f")?.textContent == "Figures[Count]")
        let pivot = try #require(saved.xmlPart(cache)?.root)
        #expect(pivot.firstChild(localName: "cacheSource")?.firstChild(localName: "worksheetSource")?[attribute: "name"] == "Figures")
        #expect(pivot.firstChild(localName: "cacheFields")?.firstChild(localName: "cacheField")?[attribute: "name"] == "Count")
        book.sheets[0].tables[0].range = try CellRange("A1:B3")
        let expanded = try OPCPackage(data: book.data())
        #expect(expanded.relationships(for: path) == package.relationships(for: path))
        let retained = try #require(expanded.xmlPart(path)?.root.firstChild(localName: "tableColumns")?.elementChildren.last)
        #expect(retained[attribute: "id"] == "17")
        #expect(retained.firstChild(localName: "calculatedColumnFormula")?.textContent == "[@Count]*2")
        book.sheets[0].tables[0].columnNames.removeFirst()
        #expect(book.validate().issues.contains { $0.code == "XLSX_MISSING_TABLE_COLUMN" && $0.location == .part(chart) })
    }
}
