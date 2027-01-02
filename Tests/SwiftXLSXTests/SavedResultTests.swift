import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftXLSX

/// The application that saved a file can calculate more than this engine. Its results are data that must not be lost.
@Suite("Saved results of formulas that cannot be calculated")
struct SavedResultTests {
    private static func recalculated(_ formula: String, saved: CellValue) -> CellValue? {
        var sheet = Worksheet(name: "Formula")
        sheet["A1"] = Cell(saved, formula: formula)
        var months = ["Jan", "Feb", "Mar"].map { Worksheet(name: $0, rows: [["abc", 1], ["b", 2]]) }
        for address in ["E1", "E5"] { months[0][address] = Cell(.error(.div0)) }
        for address in ["E4", "E6"] { months[0][address] = 42 }
        var book = Workbook(sheets: months + [sheet])
        book.recalculate()
        return book.sheets[3]["A1"]?.value
    }

    @Test("A result stays when the formula needs something that is missing here", arguments: [
        // Regular expressions of PCRE2
        "XLOOKUP(\"a.c\",Jan!A1:A2,Jan!B1:B2,0,3)", "XMATCH(\"^b$\",Jan!A1:A2,3)", "IFERROR(XMATCH(\"^b$\",Jan!A1:A2,3),0)",
        "REGEXTEST(\"abc\",\"(?|a|b)(*ACCEPT)\")", "REGEXREPLACE(\"abc\",\"a(*SKIP)\",\"\")", "REGEXEXTRACT(\"abc\",\"a(*SKIP)\")",
        "REGEXEXTRACT(\"abc\",\"a(*SKIP)\",1)",
        // References to several sheets
        "SUMIF(Jan:Mar!B1:B2,1)", "COUNTIF(Jan:Mar!B1:B2,1)", "AVERAGEIFS(Jan:Mar!B1:B2,Jan:Mar!B1:B2,1)", "COUNTBLANK(Jan:Mar!B1:B2)",
        "VLOOKUP(\"b\",Jan:Mar!A1:B2,2,FALSE)", "XLOOKUP(\"b\",Jan:Mar!A1:A2,Jan:Mar!B1:B2)", "MATCH(1,Jan:Mar!B1:B2,0)",
        "INDEX(Jan:Mar!B1:B2,2)", "SUM(OFFSET(Jan:Mar!B1,1,0))", "SUMPRODUCT(Jan:Mar!B1:B2)", "Jan:Mar!B1+1", "ABS(Jan:Mar!B1)",
        "SUMIF(Jan!A1:A2,\"b\",Jan:Mar!B1:B2)", "LOOKUP(1,Jan!B1:B2,Jan:Mar!B1:B2)", "CHOOSECOLS(Jan:Mar!A1:B2,1)",
        "TRIMRANGE(Jan:Mar!A1:B9)", "SUM(Jan:Mar!B1:B2 Jan!B1)",
        // The place of the file, the look of the cell and the computer
        "CELL(\"filename\",Jan!A1)", "MID(CELL(\"filename\"),FIND(\"]\",CELL(\"filename\"))+1,31)", "CELL(\"format\",Jan!B1)",
        "CELL(\"protect\",Jan!B1)", "INFO(\"directory\")", "INFO(\"osversion\")", "INFO(\"memused\")",
        // Functions, by name as well, and syntax
        "NEWFUNCTION(1)", "BYROW(Jan!B1:B2,GEOMEAN)", "GROUPBY(Jan!A1:A2,Jan!B1:B2,GEOMEAN)",
        // Limits of this engine
        "MDETERM(MUNIT(501))", "SUM(MINVERSE(MUNIT(501)))",
        "CUMIPMT(0.1,1E9,1000,1,1E9,0)", "DB(1,0,1E8,1)", "HYPGEOM.DIST(1E8,1E9,1E9,2E9,TRUE)", "BESSELJ(1,100001)",
        "LET(f,LAMBDA(g,n,IF(n=0,0,1+g(g,n-1))),f(f,1000))"
    ])
    func missing(formula: String) {
        #expect(Self.recalculated(formula, saved: .text("from Excel")) == .text("from Excel"))
        // Without a result, the cell shows that there is none or the best value that is known.
        #expect(Self.recalculated(formula, saved: .blank) != .blank)
    }

    @Test("A wrong formula gets its error even if it had a result", arguments: [
        ("XLOOKUP(\"x\",Jan!A1:A2,Jan!B1:B2)", ExcelError.na), ("XLOOKUP(\"b\",Jan!A1:A2,Jan!B1:B2,0,4)", .value),
        ("SUMIF(Gone!A1:A2,1)", .ref), ("CELL(\"row\",5)", .value), ("unknown_name+1", .name), ("LOG(-1)", .num),
        ("INDIRECT(\"no such place\")", .ref), ("MMULT(Jan!B1:B2,Jan!B1:B2)", .value),
        // An error on the left is the result, whatever Excel knows about the right side.
        ("1/0+INFO(\"system\")", .div0), ("Gone!B1+INFO(\"system\")", .ref), ("unknown_name+INFO(\"system\")", .name),
        ("1/0+1+NEWFUNCTION(1)", .div0), ("1/0&CELL(\"filename\",Jan!A1)", .div0), ("1/0=Jan:Mar!B1", .div0),
        ("ROUND(1/0,NEWFUNCTION(1))", .div0), ("XLOOKUP(1/0,Jan!B1:B2,NEWFUNCTION(1))", .div0),
        ("MATCH(1/0,Jan:Mar!B1:B2,0)", .div0), ("VLOOKUP(1/0,Jan:Mar!A1:B2,2)", .div0), ("SUM(1/0,NEWFUNCTION(1))", .div0),
        // Misspelled arguments and patterns are wrong in Excel as well.
        ("CELL(\"typo\",Jan!B1)", .value), ("INFO(\"typo\")", .value), ("REGEXTEST(\"x\",\"[\")", .value),
        ("REGEXREPLACE(\"x\",\"(\",\"\")", .value), ("REGEXEXTRACT(\"x\",\"a{2,1}\")", .value), ("REGEXTEST(\"x\",\"\\(*[\")", .value)
    ] as [(String, ExcelError)])
    func ordinaryErrors(formula: String, error: ExcelError) {
        #expect(Self.recalculated(formula, saved: 5) == .error(error))
    }

    @Test("An argument that is not used cannot be missing", arguments: [
        ("XLOOKUP(1,Jan!B1:B2,Jan!B1:B2,INFO(\"directory\"))", 1), ("SUM(XLOOKUP({1,2},Jan!B1:B2,Jan!B1:B2,NEWFUNCTION(1)))", 3),
        ("IFERROR(1,INFO(\"directory\"))", 1), ("IF(TRUE,1,NEWFUNCTION(1))", 1), ("LET(x,INFO(\"system\"),1)", 1),
        ("LAMBDA(a,b,a)(1,INFO(\"system\"))", 1), ("LET(f,LAMBDA(a,b,a),f(1,NEWFUNCTION(1)))", 1),
        ("LET(x,NEWFUNCTION(1),f,LAMBDA(a,a),f(1))", 1), ("LEN(TEXTBEFORE(\"a-b\",\"-\",,,,INFO(\"system\")))", 1),
        ("SUM(EXPAND({1,2},1,2,INFO(\"system\")))", 3), ("SUM(WRAPROWS({1,2},2,INFO(\"system\")))", 3),
        ("COLUMNS(TEXTSPLIT(\"a,b\",\",\",,,,INFO(\"system\")))", 2), ("IFERROR(1/0+INFO(\"system\"),5)", 5)
    ] as [(String, Double)])
    func unusedArguments(formula: String, expected: Double) {
        #expect(Self.recalculated(formula, saved: 42) == .number(expected))
    }

    /// LEN gives 3 in Excel, which the engine does not know.
    @Test("An error in a cell that may not be read decides nothing", arguments: [
        "OFFSET(Jan!E1,LEN(INFO(\"system\")),0)", "XLOOKUP(LEN(INFO(\"system\")),Jan!B1,Jan!E1,42)",
        "XLOOKUP(LEN(INFO(\"system\")),Jan!E1,Jan!B1,42)", "INDEX(Jan!E1:E4,LEN(INFO(\"system\"))+1)",
        "INDEX(Jan!E1,LEN(INFO(\"system\")))", "VLOOKUP(LEN(INFO(\"system\")),Jan!E1,1)", "HLOOKUP(LEN(INFO(\"system\")),Jan!E1,1)",
        "LOOKUP(LEN(INFO(\"system\")),Jan!B1,Jan!E1)", "LOOKUP(LEN(INFO(\"system\")),Jan!E1,Jan!B1)",
        "MATCH(LEN(INFO(\"system\")),Jan!E1,0)", "XMATCH(LEN(INFO(\"system\")),Jan!E1)", "LET(r,Jan!E1,OFFSET(r,LEN(INFO(\"system\")),0))",
        "CHOOSE(LEN(INFO(\"system\")),1,Jan!E1,42)", "SWITCH(LEN(INFO(\"system\")),3,42,Jan!E1)", "IF(LEN(INFO(\"system\"))=3,42,Jan!E1)",
        "NPV(Jan!E4:E6,LEN(INFO(\"system\")))", "CONCATENATE(Jan!E4:E6,LEN(INFO(\"system\")))"
    ])
    func unreadErrors(formula: String) {
        #expect(Self.recalculated(formula, saved: 42) == .number(42))
        #expect(Self.recalculated("IFERROR(\(formula),5)", saved: 42) == .number(42))
    }

    /// Excel gives the error for each of these, whatever the argument is that the engine does not know.
    @Test("An error instead of a reference, or in a cell that is read, decides the result", arguments: [
        "OFFSET(1/0,LEN(INFO(\"system\")),0)", "OFFSET(Jan!E4,LEN(INFO(\"system\")),Jan!E1)",
        "XLOOKUP(LEN(INFO(\"system\")),Jan!B1,1/0,42)",
        "XLOOKUP(LEN(INFO(\"system\")),1/0,Jan!B1,42)", "INDEX(1/0,LEN(INFO(\"system\")))", "MATCH(LEN(INFO(\"system\")),1/0,0)",
        "LOOKUP(LEN(INFO(\"system\")),Jan!B1,1/0)", "VLOOKUP(LEN(INFO(\"system\")),1/0,1)",
        "VLOOKUP(LEN(INFO(\"system\")),Jan!B1:B2,Jan!E1)",
        "INDIRECT(Jan!E1,LEN(INFO(\"system\"))=3)", "ROUND(LEN(INFO(\"system\")),Jan!E1)", "SUM(LEN(INFO(\"system\")),Jan!E1:E4)",
        "TEXTJOIN(\",\",LEN(INFO(\"system\"))=3,Jan!E1:E4)", "LEN(INFO(\"system\"))+Jan!E1"
    ])
    func readErrors(formula: String) {
        #expect(Self.recalculated(formula, saved: 42) == .error(.div0))
        #expect(Self.recalculated("IFERROR(\(formula),5)", saved: 42) == .number(5))
    }

    @Test("An error that is certain decides the result, wherever it stands", arguments: [
        "INFO(\"system\")+1/0", "INFO(\"system\")&1/0", "INFO(\"system\")=1/0", "LEN(INFO(\"system\"))*0+42/Jan!D9",
        "NEWFUNCTION(1)-1/0", "NEWFUNCTION(1)^(1/0)", "1+NEWFUNCTION(1)/(1/0)", "-(NEWFUNCTION(1)<1/0)", "Jan:Mar!B1+1/0",
        "XLOOKUP(1,1/0,NEWFUNCTION(1))", "XLOOKUP(1,NEWFUNCTION(1),1/0)", "XLOOKUP(NEWFUNCTION(1),1/0,Jan!B1:B2)",
        "VLOOKUP(NEWFUNCTION(1),Jan!A1:B2,1/0)", "INDEX(Jan!B1:B2,NEWFUNCTION(1),1/0)", "ROUND(NEWFUNCTION(1),1/0)",
        "ROUND(LEN(INFO(\"system\")),1/0)", "SUM(NEWFUNCTION(1),1/0)", "SUM(LEN(INFO(\"system\")),42/Jan!D9:D10)",
        "AND(NEWFUNCTION(1),1/0)", "MID(INFO(\"system\"),1/0,1)", "PMT(NEWFUNCTION(1),12,1/0)", "TEXTJOIN(\",\",TRUE,NEWFUNCTION(1),1/0)",
        "ROUND(NEWFUNCTION(1),SUM(INFO(\"system\"),1/0))", "LET(x,NEWFUNCTION(1),y,1/0,x+y)", "LAMBDA(a,b,ROUND(a,b))(NEWFUNCTION(1),1/0)",
        "TEXTBEFORE(INFO(\"system\"),\"-\",1/0)", "INDEX(INFO(\"system\")+1/{1,0},1,2)+INDEX({1,0}/0,1)"
    ])
    func certainErrors(formula: String) {
        if !formula.hasPrefix("INDEX(INFO") { #expect(Self.recalculated(formula, saved: 42) == .error(.div0)) }
        #expect(Self.recalculated("IFERROR(\(formula),5)", saved: 42) == .number(5))
        #expect(Self.recalculated("ISERROR(\(formula))", saved: 42) == .boolean(true))
    }

    @Test("A result follows its cells once an error is certain") func changedCell() throws {
        var sheet = Worksheet(name: "Data")
        sheet["A1"] = Cell(42, formula: "IFERROR(LEN(INFO(\"system\"))*0+42/B1,5)")
        sheet["B1"] = 1
        var book = try Workbook(data: Workbook(sheets: [sheet]).data())
        book.recalculate()
        #expect(book.sheets[0]["A1"]?.value == .number(42))
        book.sheets[0]["B1"] = 0
        book.recalculate()
        #expect(book.sheets[0]["A1"]?.value == .number(5))
    }

    @Test("Looking for certain errors stays fast in deep formulas") func deepFormulas() {
        let depth = 60
        let nested = String(repeating: "ROUND(LEN(INFO(\"system\")),", count: depth) + "1" + String(repeating: ")", count: depth)
        #expect(Self.recalculated(nested, saved: 42) == .number(42))
        let recursion = "LET(f,LAMBDA(g,n,IF(n=0,1,ROUND(LEN(INFO(\"system\")),g(g,n-1)))),f(f,60))"
        #expect(Self.recalculated(recursion, saved: 42) == .number(42))
        let endless = "LET(f,LAMBDA(g,n,ROUND(g(g,n+1),LEN(INFO(\"system\")))),f(f,0))"
        #expect(Self.recalculated(endless, saved: 42) == .number(42))
    }

    @Test("The same arguments count where they are used", arguments: [
        "XLOOKUP(9,Jan!B1:B2,Jan!B1:B2,INFO(\"directory\"))", "SUM(XLOOKUP({1,9},Jan!B1:B2,Jan!B1:B2,NEWFUNCTION(1)))",
        "LET(x,INFO(\"system\"),x)", "LAMBDA(a,b,b)(1,INFO(\"system\"))", "LET(x,NEWFUNCTION(1),f,LAMBDA(a,a+x),f(1))",
        "LET(f,LAMBDA(a,LET(b,a,b)),f(NEWFUNCTION(1)))", "TEXTBEFORE(\"a-b\",\"+\",,,,INFO(\"system\"))",
        "EXPAND({1,2},2,2,INFO(\"system\"))", "ROUND(NEWFUNCTION(1),1)",
        // Here an error does not decide the result, or only that of one cell.
        "IF(NEWFUNCTION(1),1/0,1)", "COUNT(NEWFUNCTION(1),1/0)", "IFERROR(NEWFUNCTION(1),1/0)", "IFERROR(INFO(\"system\"),5)",
        "XLOOKUP(NEWFUNCTION(1),Jan!B1:B2,Jan!B1:B2,1/0)", "INDEX(IFERROR(INFO(\"system\")+1/{1,0},5),1,1)", "INFO(\"system\")&1",
        "SUM(IFERROR(LEN(INFO(\"system\"))/{1,0},5))", "SUM(Jan:Mar!B1+1)", "AGGREGATE(9,6,LEN(INFO(\"system\")),1/0)"
    ])
    func usedArguments(formula: String) {
        #expect(Self.recalculated(formula, saved: 42) == .number(42))
    }

    // MARK: - Formulas that cannot be read

    /// A file in which both formulas have syntax that the parser does not know, and the result 42.
    private static func fileWithUnknownSyntax() throws -> Workbook {
        var sheet = Worksheet(name: "Data", rows: [[1, 2]])
        sheet["D1"] = Cell(42, formula: "A1+B1")
        sheet["E1"] = Cell(42, formula: "SUM(A1:.B1)")
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let path = "/xl/worksheets/sheet1.xml"
        let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
            .replacingOccurrences(of: "A1+B1", with: "A1:::B1")
            .replacingOccurrences(of: "SUM(_xlfn._TRO_TRAILING(A1:B1))", with: "SUM(A1:::B1)")
        #expect(xml.components(separatedBy: "A1:::B1").count == 3)
        package.setBinaryPart(path, data: Data(xml.utf8))
        return try Workbook(data: package.serialize())
    }

    @Test("Syntax of a newer Excel keeps the result of the file") func unknownSyntaxInFile() throws {
        var book = try Self.fileWithUnknownSyntax()
        // A copy, a rename and JSON do not make it a formula of the caller.
        book.sheets[0]["F1"] = book.sheets[0]["E1"]
        book = try JSONDecoder().decode(Workbook.self, from: JSONEncoder().encode(book))
        book.recalculate()
        #expect(["D1", "E1", "F1"].map { book.sheets[0][$0]?.value } == [42, 42, 42].map(CellValue.number))
    }

    @Test("A wrong formula that was typed gets an error", arguments: ["1+", "SUM(1", "A1::::B1"])
    func typedFormula(formula: String) throws {
        var book = try Self.fileWithUnknownSyntax()
        for address in ["A1", "D1", "E1"] { book.sheets[0][address]?.formula = formula }
        book.sheets[0]["F1"] = Cell(42, formula: formula)
        book = try JSONDecoder().decode(Workbook.self, from: JSONEncoder().encode(book))
        book.recalculate()
        for address in ["A1", "D1", "E1", "F1"] { #expect(book.sheets[0][address]?.value == .error(.value), "\(address)") }
    }

    @Test("A wrong name that was typed gives an error as well") func typedName() throws {
        var book = try Self.fileWithUnknownSyntax()
        book.definedNames["Rate"] = "1+"
        book.sheets[0]["D1"]?.formula = "Rate*2"
        book.recalculate()
        #expect(book.sheets[0]["D1"]?.value == .error(.value))
    }

    @Test("The old value is not the result of a new formula that cannot be calculated") func newFormula() {
        var sheet = Worksheet(name: "Data", rows: [[42, 42]])
        sheet["A1"]?.formula = "NEWFUNCTION(1)"
        sheet["B1"]?.formula = "NEWFUNCTION(1)"
        // This says that it is.
        sheet["B1"]?.value = 42
        var book = Workbook(sheets: [sheet])
        book.recalculate()
        #expect(book.sheets[0]["A1"]?.value == .error(.name) && book.sheets[0]["B1"]?.value == .number(42))
    }

    @Test("Renaming a sheet changes the formula and keeps its result") func renamedSheet() {
        var sheet = Worksheet(name: "Data")
        sheet["A1"] = Cell(42, formula: "NEWFUNCTION(Old!A1)")
        var book = Workbook(sheets: [sheet, Worksheet(name: "Old")])
        book.sheets[1].name = "New"
        book.recalculate()
        #expect(book.sheets[0]["A1"]?.formula == "NEWFUNCTION(New!A1)" && book.sheets[0]["A1"]?.value == .number(42))
    }

    @Test("Formulas that read a kept result see it") func dependents() {
        var sheet = Worksheet(name: "Data", rows: [["abc", 4]])
        sheet["C1"] = Cell(4, formula: "XLOOKUP(\"a.c\",A1:A1,B1:B1,0,3)")
        sheet["D1"] = Cell(0, formula: "C1*10")
        var book = Workbook(sheets: [sheet])
        book.recalculate()
        #expect(book.sheets[0]["D1"]?.value == .number(40))
    }
}
