import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftXLSX

/// Formulas that fill as many cells as they have results, after saving, streaming and typing over them.
@Suite("Dynamic formulas in files")
struct DynamicFormulaTests {
    private static func reread(_ book: Workbook) throws -> Workbook { try Workbook(data: book.data()) }

    private static func numbers(_ book: Workbook, _ addresses: [String]) -> [Double?] {
        addresses.map { address in
            if case .number(let value) = book.sheets[0][address]?.value { value } else { nil }
        }
    }

    @Test("Only formulas that can give several values get the mark of a dynamic array", arguments: [
        ("A1:A3*2", true), ("IF(C1=2,A1:A2*2,0)", true), ("SUM(A1:A3*2)", true), ("ABS(A1:A3)", true), ("A1:A3", true),
        ("SUM(IF(A1:A3>1,1,0))", true), ("INDEX(A1:C3,0,2)", true), ("ROW(A1:A3)", true),
        ("INDEX(A1:C3,D7,2)", true), ("INDEX(A1:C3,ROW()-1,1)", true), ("OFFSET(A1,0,0,3)", true), ("Several*2", true),
        ("Sheet1!A:A", true), ("{1,2}", true), ("LEN(A1:A3)", true), ("SUMIF(A1:A3,B1:B2,C1:C3)", true), ("-A1:A3", true),
        ("A1*2", false), ("SUM(A1:A3)", false), ("SUM(A:A,B1)", false), ("VLOOKUP(A1,B:C,2,FALSE)", false), ("One*2", false),
        ("INDEX(A1:A9,MATCH(B1,C1:C9,0))", false), ("INDEX(A1:C9,MATCH(1,A:A,0)+1,2)", false), ("SUM(INDEX(A1:C9,B1,0))", false),
        ("SUMIFS(C:C,A:A,A2,B:B,\"x\")", false), ("SUMPRODUCT(A1:A3*B1:B3)", false),
        ("IF(A1>1,SUM(B1:B2),COUNT(C:C))", false), ("SUM(IF(A1>1,B1:B3,C1:C3))", false), ("SUM(OFFSET(A1,0,0,3))", false),
        ("ROWS(A1:A3)", false), ("A1:A1", false), ("SUM(Several)", false), ("COUNTIFS(A:A,\">1\",B:B,C1)", false), ("ROW()", false),
        ("\"A1:A3\"", false), ("TEXTJOIN(\", \",TRUE,A1:A3)", false), ("AGGREGATE(9,5,A1:A3)", false)
    ])
    func needsMark(formula: String, isDynamic: Bool) {
        let book = Workbook(definedNames: ["Several": "Data!$A$1:$A$3", "One": "Data!$A$1"])
        let formulas = DynamicFormulas(book: book, sheet: "Sheet1")
        #expect(formulas.contains(formula) == isDynamic)
    }

    @Test("Names of other sheets and whole tables give several values as well", arguments: [
        ("SUM(Data!Amounts*2)", 14.0, true), ("SUM(Sales*2)", 14, true), ("SUM(Sales[Amount]*2)", 14, true),
        ("SUM(Data!Twice)", 14, false), ("SUM(Data!Amounts)", 7, false), ("SUM(Sales)", 7, false)
    ])
    func namesOfOtherSheets(formula: String, expected: Double, isDynamic: Bool) throws {
        var data = Worksheet(name: "Data", rows: [["Amount"], [2], [5]])
        data.definedNames = ["Amounts": "Data!$A$2:$A$3", "Twice": "Amounts*2"]
        data.tables = [SpreadsheetTable(name: "Sales", sheetName: "Data", range: try CellRange("A1:A3"), columnNames: ["Amount"])]
        var report = Worksheet(name: "Report")
        report["C2"] = Cell(formula: formula)
        var book = Workbook(sheets: [report, data])
        #expect(DynamicFormulas(book: book, sheet: "Report").contains(formula) == isDynamic)
        for _ in 0..<2 {
            book.recalculate()
            #expect(Self.numbers(book, ["C2"]) == [expected])
            book = try Self.reread(book)
        }
    }

    @Test("A formula with one value now can have several after opening the file again", arguments: [false, true])
    func laterSpill(calculatesFirst: Bool) throws {
        var sheet = Worksheet(name: "Data", rows: [[2, Cell(formula: "IF(C1=2,A1:A2*2,0)"), 1], [5]])
        sheet["E1"] = Cell(formula: "SUM(A1:A2)")
        var book = Workbook(sheets: [sheet])
        if calculatesFirst { book.recalculate() }
        let xml = String(decoding: try #require(try OPCPackage(data: book.data()).partData("/xl/worksheets/sheet1.xml")), as: UTF8.self)
        #expect(xml.contains("<f>SUM(A1:A2)</f>"))
        book = try Self.reread(book)
        book.sheets[0]["C1"] = 2
        book.recalculate()
        #expect(Self.numbers(book, ["B1", "B2", "E1"]) == [4, 10, 7])
    }

    @Test("What is typed over a result is still there after opening the file again") func typedOverResult() throws {
        var book = Workbook(sheets: [Worksheet(name: "Data", rows: [[Cell(formula: "SEQUENCE(3)")]])])
        book.recalculate()
        book.sheets[0]["A2"] = 95
        for var saved in [try Self.reread(book), try Self.reread(Self.reread(book))] {
            #expect(Self.numbers(saved, ["A2", "A3"]) == [95, nil])
            saved.recalculate()
            #expect(Self.numbers(saved, ["A2", "A3"]) == [95, nil])
            saved.sheets[0]["A2"] = nil
            saved.recalculate()
            #expect(Self.numbers(saved, ["A1", "A2", "A3"]) == [1, 2, 3])
        }
        // An emptied result does not stand in the way.
        book.sheets[0]["A2"] = nil
        book = try Self.reread(book)
        book.recalculate()
        #expect(Self.numbers(book, ["A1", "A2", "A3"]) == [1, 2, 3])
    }

    #if !os(WASI) // The library opens and saves no files there.
    private static func streamed(_ book: Workbook) throws -> Workbook {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (source, target) = (folder.appendingPathComponent("a.xlsx"), folder.appendingPathComponent("b.xlsx"))
        try book.write(to: source)
        let writer = try StreamingXLSXWriter(url: target, sheetName: "Data")
        try StreamingXLSXReader(url: source).forEachRow { row in
            try writer.writeRow(row)
            return true
        }
        // A formula of the caller, and one that the reader has not seen.
        try writer.writeRow([StreamingCell(column: 7, value: .blank, formula: "A1:A2*10")], rowIndex: 20)
        try writer.finish()
        return try Workbook(contentsOf: target)
    }

    @Test("Rows that are read and written one by one keep dynamic formulas dynamic, and others not") func streaming() throws {
        var sheet = Worksheet(name: "Data", rows: [[Cell(formula: "SEQUENCE(B1)"), 2, Cell(formula: "SUM(A1:A10)")]])
        sheet["E1"] = Cell(formula: "A1:A2*2")
        sheet["E1"]?.usesImplicitIntersection = true
        var book = Workbook(sheets: [sheet])
        book.recalculate()
        book = try Self.streamed(book)
        book.sheets[0]["B1"] = 4
        book.recalculate()
        #expect(Self.numbers(book, ["A1", "A2", "A3", "A4", "C1"]) == [1, 2, 3, 4, 10])
        #expect(Self.numbers(book, ["E1", "E2", "G20", "G21"]) == [2, nil, 10, 20])
        #expect(book.validate().issues.isEmpty)
    }
    #endif

    /// A workbook with these names besides the public ones, as Excel writes them.
    private static func withNames(_ names: String, sheets: [Worksheet]) throws -> Workbook {
        var package = try OPCPackage(data: Workbook(sheets: sheets).data())
        let path = "/xl/workbook.xml"
        let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        let edited = xml.replacingOccurrences(of: "</sheets>", with: "</sheets><definedNames>\(names)</definedNames>")
        package.setBinaryPart(path, data: Data(edited.utf8))
        return try Workbook(data: package.serialize())
    }

    private static let names = """
    <definedName name="_xlnm.Print_Area" localSheetId="0">Data!$A$1:$A$2</definedName>\
    <definedName name="Rate" localSheetId="0" hidden="1">Data!$A$1</definedName>\
    <definedName name="Rate">100</definedName><definedName name="Factor" hidden="1">3</definedName>
    """

    @Test("Hidden names count in calculations, also after JSON") func hiddenNames() throws {
        let formula = Cell(formula: "Rate*Factor")
        let sheets = [Worksheet(name: "Data", rows: [[10, formula]]), Worksheet(name: "Other", rows: [[formula]])]
        let book = try Self.withNames(Self.names, sheets: sheets)
        #expect(book.definedNames == ["Rate": "100"] && book.sheets[0].definedNames.isEmpty)
        for var copy in [book, try JSONDecoder().decode(Workbook.self, from: JSONEncoder().encode(book))] {
            copy.recalculate()
            #expect(copy.sheets[0]["B1"]?.value == .number(30) && copy.sheets[1]["A1"]?.value == .number(300))
            #expect(!copy.validate().hasErrors)
        }
    }

    @Test("A copy of a sheet has its print area and hidden names, about itself") func copiedNames() throws {
        var book = try Self.withNames(Self.names, sheets: [Worksheet(name: "Data", rows: [[10, Cell(formula: "Rate*2")], [1], [2]])])
        var copy = book.sheets[0]
        copy.name = "Second"
        copy["A1"] = 7
        book.sheets.append(copy)
        book = try Self.reread(book)
        book.recalculate()
        #expect(book.sheets.map { $0["B1"]?.value } == [.number(20), .number(14)])
        let expected = ["Data!$A$1:$A$2", "Data!$A$1", "Second!$A$1:$A$2", "Second!$A$1"]
        #expect(book.sheets.flatMap(\.keptNames).map(\.textContent) == expected)
        #expect(try book.pages(ofSheetAt: 1).count == 1)

        book.sheets.remove(at: 0)
        let workbook = try #require(try OPCPackage(data: book.data()).xmlPart("/xl/workbook.xml")?.root)
        let names = try #require(workbook.firstChild(localName: "definedNames")).elementChildren
        let local = names.filter { $0[attribute: "localSheetId"] == "0" }.map(\.textContent)
        #expect(names.count == 4 && local == ["Second!$A$1:$A$2", "Second!$A$1"])
    }

    @Test("The chart of a copied sheet follows the copy, and the original stays") func copiedChart() throws {
        var sheet = Worksheet(name: "Data", rows: [[10], [20]])
        try sheet.addChart(.columnClustered, from: "A1:A2", at: "C1")
        for isCopyFirst in [false, true] {
            var book = try Self.reread(Workbook(sheets: [sheet]))
            var copy = book.sheets[0]
            copy.name = "Second"
            copy["A1"] = 91
            book.sheets.insert(copy, at: isCopyFirst ? 0 : 1)
            let saved = try Self.reread(book)
            for sheet in saved.sheets {
                guard case .chart(let chart) = try #require(sheet.drawings.first).content else { continue }
                let xml = try XMLWriter.serializeElement(#require(sheet.drawings[0].chartXML))
                #expect(chart.series.map(\.values) == [sheet.name == "Data" ? [10, 20] : [91, 20]])
                #expect(xml.contains("\(sheet.name)!$A$1:$A$2"))
            }
            #expect(Set(saved.sheets.flatMap(\.drawings).map(\.chartPath)).count == 2)
        }
    }

    @Test("JSON keeps what a sheet has yet to tell its workbook, and edits where an array had no results") func pendingChanges() throws {
        func copied(_ sheet: Worksheet) throws -> Worksheet { try JSONDecoder().decode(Worksheet.self, from: JSONEncoder().encode(sheet)) }
        var sheet = Worksheet(name: "Data", rows: [[4, Cell(formula: "Data!A1*2")]])
        var book = Workbook(sheets: [sheet])
        sheet.name = "Second"
        sheet["A1"] = 11
        book.sheets.append(try copied(sheet))
        book.recalculate()
        #expect(book.sheets.map { $0["B1"]?.value } == [.number(8), .number(22)])

        var array = Worksheet(name: "S", rows: [[2, Cell(formula: "A1:A2*2")], [5]])
        array["B1"]?.legacyArrayRange = try CellRange("B1:B2")
        array.recordArrayResults()
        array["B2"] = 90
        #expect(try Workbook(sheets: [copied(array)]).validate().issues.map(\.code) == ["XLSX_ARRAY_PART_CHANGED"])
    }

    /// Rows are sorted by a column. Taking its number for that of a row ended the process.
    @Test("SORT accepts the numbers of the columns or rows that it sorts by", arguments: [
        ("SORT({5,1,9;4,3,2},3)", "4,3,2;5,1,9"), ("SORT({5,1,9;4,3,2},2,-1)", "4,3,2;5,1,9"), ("SORT({2;3;1},1)", "1;2;3"),
        ("SORT({5,1,9;4,3,2},2,1,TRUE)", "9,1,5;2,3,4"), ("SORT({2;3;1},2)", nil), ("SORT({5,1,9;4,3,2},3,1,TRUE)", nil),
        ("SORT({5,1,9;4,3,2},4)", nil), ("SORT({1,2,3},0)", nil)
    ])
    func sortIndex(formula: String, expected: String?) {
        let text = "TEXTJOIN(\";\",TRUE,BYROW(\(formula),LAMBDA(r,TEXTJOIN(\",\",TRUE,r))))"
        #expect(Workbook(sheets: [Worksheet(name: "S")]).evaluate(text) == expected.map { .text($0) } ?? .error(.value))
    }
}
