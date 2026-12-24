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
        "GETPIVOTDATA(A1,A2,A3,A4,A5)", "SORTBY(A1:A3,B1:B3,1,C1:C3)", "LET(A1,1,A1)", "LAMBDA(A1,1)", "LET(rate,RATE(1),rate)",
        "LET(rate,LAMBDA(x,x+1),ABS(rate,2))",
        "ISREF(c)", "ISREF(rc)", "ISREF(r1c1)", "[1]Sheet!A1", "'[1]My sheet'!A1", "SUM([2]!Sales)", "[Book1.xlsx]Sheet1!A1",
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
        "cmd|' /C calc'!A0", "[1]!Sales[Net]", "[0]!Name",
        "LET(c,1,c)",
        "ISREF(cc)", "ISREF(r2)", "ISREF(g100000000)", "LET(rate,LAMBDA(x,x+1),rate(2))", "LAMBDA(rate,rate(2))(LAMBDA(x,x+1))",
        "SORTBY(A1:A3,B1:B3,1,C1:C3,1)", "GETPIVOTDATA(A1,A2,A3)", "LAMBDA(a,[b],a)(1)"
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

    /// Files number the other workbooks that they have links to.
    @Test func onlyWorkbooksWithALinkCanBeNamed() {
        for formula in ["[1]Data!A1", "'[1]My ''own'' data'!A1", "SUM([1]Data:Last!A1,Table1[1])", "[1]!Total",
            "\"[7]S!A1\"&Sales[[#All],[7]]"] {
            #expect(Cell.formulaProblem(formula, externalLinks: 1) == nil, "\(formula)")
        }
        #expect(Cell.formulaProblem("[2]Data!A1", externalLinks: 1) != nil && Cell.formulaProblem("[1]Data!A1", externalLinks: 0) != nil)
        #expect(Cell.formulaProblem("'A\"'!A1+[1]S!B2+'B\"'!A1", externalLinks: 0) != nil)
        #expect(Cell.externalWorkbooks(in: "T[a'[b]+'C:\\[My book.xls]S''s'!A1+[2]A:B!C3+[@x]") == ["My book.xls", "2"])
        #expect(Cell.formulaProblem("Table1[1]+Sales[[#All],[7]]", externalLinks: 0) == nil)
    }

    /// A name of `LET` hides the function, in the file as well.
    @Test func aNameThatIsAlsoAFunction() throws {
        var sheet = Worksheet(name: "S")
        sheet["A1"] = Cell(formula: "LET(sort,LAMBDA(x,x+1),sort(2))")
        var book = try Workbook(data: Workbook(sheets: [sheet]).data())
        #expect(book.sheets[0]["A1"]?.formula?.uppercased() == "LET(SORT,LAMBDA(X,X+1),SORT(2))")
        book.recalculate()
        #expect(book.sheets[0]["A1"]?.value == 3)
        let xml = try #require(try OPCPackage(data: Workbook(sheets: [sheet]).data()).partData("/xl/worksheets/sheet1.xml"))
        #expect(String(decoding: xml, as: UTF8.self).contains("_xlpm.SORT(2)"))
    }

    @Test func aFormulaIsNotTooLong() throws {
        let long = Array(repeating: "UNICHAR(65)", count: 920).joined(separator: "&")
        let writer = StreamingXLSXWriter { _ in }
        #expect(throws: OfficeError.self) { try writer.writeRow([StreamingCell(column: 1, value: 1, formula: long)]) }
    }

    /// Bytes that are lost once make the file useless, even if the destination takes the later ones.
    @Test func aWorkbookWithAGapCannotBeFinished() throws {
        for failing in 1...12 {
            var calls = 0, output = Data()
            let writer = StreamingXLSXWriter { data in
                calls += 1
                if calls == failing { throw CocoaError(.fileWriteOutOfSpace) }
                output.append(data)
            }
            func write() throws {
                try writer.writeRow([1, "text"])
                try writer.startSheet(named: "Second")
                try writer.writeRow([2])
                try writer.finish()
            }
            #expect(throws: CocoaError.self) { try write() }
            #expect(throws: OfficeError.self) { try writer.finish() }
        }
        let writer = StreamingXLSXWriter { _ in }
        #expect(throws: OfficeError.self) { try writer.writeRow([StreamingCell(column: 1, value: 1, formula: "ABS(1,2)")]) }
        try writer.writeRow([1])
        try writer.finish()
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

    @Test func stackedAggregationNamesAreQualifiedOnlyInFunctionSlots() {
        let formula = "GROUPBY(A1:A3,B1:B3,HSTACK(SUM,AVERAGE))"
        let saved = "_xlfn.GROUPBY(A1:A3,B1:B3,_xlfn.HSTACK(_xleta.SUM,_xleta.AVERAGE))"
        #expect(ExcelNameNormalizer.qualifyFormulaForXML(formula) == saved)
        #expect(ExcelNameNormalizer.stripXMLQualification(saved) == formula)
        #expect(ExcelNameNormalizer.qualifyFormulaForXML("HSTACK(SUM,AVERAGE)") == "_xlfn.HSTACK(SUM,AVERAGE)")
        let bound = "LET(SUM,LAMBDA(x,MAX(x)),PIVOTBY(A1:A3,B1:B3,C1:C3,VSTACK(SUM,MIN)))"
        #expect(ExcelNameNormalizer.qualifyFormulaForXML(bound).contains("_xlfn.VSTACK(_xlpm.SUM,_xleta.MIN)"))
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

    /// The table repeats what its totals row has.
    @Test func theTableFollowsItsTotals() throws {
        var sheet = Worksheet(name: "S", rows: [["Item", "Price"], ["Desk", 5], ["Total", Cell(5, formula: "SUBTOTAL(109,Sales[Price])")]])
        sheet.tables = [SpreadsheetTable(
            name: "Sales", sheetName: "S", range: try CellRange("A1:B3"), columnNames: ["Item", "Price"], hasTotalsRow: true
        )]
        func totals(_ book: Workbook) throws -> [String?] {
            let table = try #require(try OPCPackage(data: book.data()).xmlPart("/xl/tables/table1.xml")).root
            #expect(table[attribute: "name"] == "Sales" && table[attribute: "displayName"] == "Sales")
            return table.firstChild(localName: "tableColumns")?.elementChildren.map { column in
                let formula = column.firstChild(localName: "totalsRowFormula")?.textContent ?? ""
                return column[attribute: "totalsRowLabel"] ?? column[attribute: "totalsRowFunction"].map { $0 + " " + formula }
            } ?? []
        }
        var book = Workbook(sheets: [sheet])
        #expect(try totals(book) == ["Total", "sum "])
        book = try Workbook(data: book.data())
        #expect(try totals(book) == ["Total", "sum "])
        for (cell, expected) in [
            (Cell("Sum & more"), "Sum & more"), (Cell(7), nil), (Cell("ABC", formula: "\"ABC\""), "custom \"ABC\""),
            (Cell(1, formula: "SUBTOTAL(103,[Item])"), "count "),
            (Cell(1, formula: "SUBTOTAL(103,[Price])"), "custom SUBTOTAL(103,[Price])"),
            (Cell(1, formula: "SUBTOTAL(1E300,[Item])"), "custom SUBTOTAL(1E300,[Item])"),
            (Cell(1, formula: "CONCAT(Sales[Item])"), "custom _xlfn.CONCAT(Sales[Item])")
        ] as [(Cell, String?)] {
            book.sheets[0]["A3"] = cell
            #expect(try totals(book) == [expected, "sum "])
        }
    }

    /// Excel refuses a file in which the box of a note reaches beyond the last row.
    @Test func boxesOfNotesStayOnTheSheet() throws {
        var sheet = Worksheet(name: "S")
        for address in ["A1", "XFD1048576", "XFC5"] { sheet.comments[try CellAddress(address)] = CellComment(author: "a", text: "b") }
        let package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let path = try #require(package.partPaths.first { $0.hasSuffix(".vml") })
        let boxes = String(decoding: try #require(package.partData(path)), as: UTF8.self).components(separatedBy: "<x:Anchor>").dropFirst()
        #expect(boxes.count == 3)
        for box in boxes {
            let numbers = box.prefix { $0 != "<" }.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            #expect(numbers[0] < numbers[4] && numbers[4] < CellAddress.maxColumn)
            #expect(numbers[2] < numbers[6] && numbers[6] < CellAddress.maxRow)
        }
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

    /// Excel has no dates before 1900 and shows their number.
    @Test(arguments: [false, true])
    func aPivotSourceWithDatesBeforeTheFirst(uses1904: Bool) throws {
        var source = Worksheet(name: "Data", rows: [["Region", "Day", "Empty"], ["North", 1], ["South", 3]])
        source["B2"] = Cell(.date(Date(timeIntervalSince1970: -3_000_000_000)))
        source["B3"] = Cell(.date(Date(timeIntervalSince1970: -3_000_086_400)))
        var book = Workbook(sheets: [source], uses1904DateSystem: uses1904)
        book.pivotTables = [PivotTable(
            name: "P", sourceSheetName: "Data", sourceRange: try CellRange("A1:C3"), targetSheetName: "Pivot",
            targetOrigin: try CellAddress("A3"), rowFields: ["Day"], valueFields: [.init(sourceColumn: "Region", aggregation: .count)]
        )]
        try book.refreshPivotTables()
        let cache = try #require(try OPCPackage(data: book.data()).xmlPart("/xl/pivotCache/pivotCacheDefinition1.xml")).root
        let fields = try #require(cache.firstChild(localName: "cacheFields")).elementChildren
            .compactMap { $0.firstChild(localName: "sharedItems") }
        #expect(Set(fields[1].elementChildren.compactMap { $0[attribute: "v"].flatMap(Double.init) }).count == 2)
        #expect(fields[1][attribute: "containsDate"] == nil)
        #expect(fields[2][attribute: "containsNonDate"] == "0" && fields[2][attribute: "containsBlank"] == "1")
    }
}

extension ExcelFormulaLimitsTests {
    private func bookWithRules(_ expression: String) throws -> Workbook {
        let ranges = [try CellRange("A1:A3")]
        var sheet = Worksheet(name: "S", definedNames: ["LocalName": expression])
        sheet.dataValidations = [DataValidation(ranges: ranges, type: .whole, formula1: expression, formula2: expression)]
        sheet.conditionalFormats = [ConditionalFormatRule(ranges: ranges, type: .expression, formulas: [expression])]
        sheet.sparklineGroups = [SparklineGroup(items: [.init(location: try CellAddress("B1"), formula: expression)])]
        return Workbook(sheets: [sheet], definedNames: ["GlobalName": expression])
    }

    @Test(arguments: ["=ABS(1,2)", "[1]Data!A1", String(repeating: "A", count: 8_193)])
    func refusesInvalidFormulasOutsideCells(_ expression: String) throws {
        let book = try bookWithRules(expression)
        #expect(book.validate().issues.filter { $0.code == "XLSX_INVALID_FORMULA" }.count == 6)
        #expect(throws: OfficeError.self) { try book.data() }
    }

    @Test func importedRuleFormulasSurviveUnrelatedEdits() throws {
        var package = try OPCPackage(data: bookWithRules("=S!A1:A3").data())
        for path in ["/xl/workbook.xml", "/xl/worksheets/sheet1.xml"] {
            let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
            package.setBinaryPart(path, data: Data(xml.replacingOccurrences(of: "S!A1:A3", with: "ABS(1,2)").utf8))
        }
        var book = try Workbook(data: package.serialize())
        book.sheets[0].dataValidations[0].formula2 = "10"
        book.sheets[0].conditionalFormats[0].priority = 2
        book.sheets[0].sparklineGroups[0].showsMarkers = true
        book.sheets[0]["C1"] = 3
        #expect(!book.validate().issues.contains { $0.code == "XLSX_INVALID_FORMULA" })
        let saved = try Workbook(data: book.data())
        #expect(saved.definedNames["GlobalName"] == "ABS(1,2)")
        #expect(saved.sheets[0].definedNames["LocalName"] == "ABS(1,2)")
        #expect(saved.sheets[0].dataValidations.first?.formula1 == "ABS(1,2)")
        #expect(saved.sheets[0].conditionalFormats.first?.formulas == ["ABS(1,2)"])
        #expect(saved.sheets[0].sparklineGroups.first?.items.first?.formula == "ABS(1,2)")
        book.sheets[0].dataValidations.append(book.sheets[0].dataValidations[0])
        book.sheets[0].conditionalFormats[0].formulas = ["ABS(1,3)"]
        book.definedNames["GlobalName"] = "PI(1)"
        #expect(book.validate().issues.filter { $0.code == "XLSX_INVALID_FORMULA" }.count == 3)
        #expect(throws: OfficeError.self) { try book.data() }
    }
}
