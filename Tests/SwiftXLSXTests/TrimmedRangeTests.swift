import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftXLSX

/// The results are those of Excel 16.112 for Mac, unless noted.
@Suite("Trimmed ranges, stacked sheets and nested arrays")
struct TrimmedRangeTests {
    /// M1:R7 has content from N2 to P5, where P5 is an empty text. T1 and T3 have numbers. Nothing is in W1:X7.
    private static let book: Workbook = {
        var data = Worksheet(name: "Data")
        for (address, cell) in [("N2", "x"), ("O3", 5), ("P5", ""), ("T1", 3), ("T3", 4)] as [(String, Cell)] { data[address] = cell }
        for (address, cell) in [("K1", 1), ("K2", 2), ("L2", "t")] as [(String, Cell)] { data[address] = cell }
        return Workbook(sheets: [Worksheet(name: "First"), data, Worksheet(name: "Last", rows: [["z"]])])
    }()

    private static func value(_ formula: String) -> CellValue { book.evaluate(formula, onSheetAt: 0, at: try? CellAddress("A9")) }

    @Test("TRIMRANGE and the trim operators", arguments: [
        ("ROWS(Data!M1:.R7)&\"x\"&COLUMNS(Data!M1:.R7)", "5x4"), ("ROWS(Data!M1.:R7)&\"x\"&COLUMNS(Data!M1.:R7)", "6x5"),
        ("ROWS(Data!M1.:.R7)&\"x\"&COLUMNS(Data!M1.:.R7)", "4x3"), ("ROW(Data!M1.:.R7)&\"/\"&COLUMN(Data!M1.:.R7)", "2/14"),
        ("ROWS(TRIMRANGE(Data!M1:R7))&\"x\"&COLUMNS(TRIMRANGE(Data!M1:R7))", "4x3"),
        ("ROWS(TRIMRANGE(Data!M1:R7,1,2))&\"x\"&COLUMNS(TRIMRANGE(Data!M1:R7,1,2))", "6x4"),
        ("ROWS(TRIMRANGE(Data!M1:R7,0,0))&\"x\"&COLUMNS(TRIMRANGE(Data!M1:R7,0,0))", "7x6"),
        ("ISREF(TRIMRANGE(Data!M1:R7))&ISREF(Data!M1:.R7)", "TRUETRUE"),
        ("ROWS(Data!T:.T)&ROWS(Data!T.:.T)&ROWS(Data!T1:.T9)", "333"), ("COLUMNS(Data!3:.3)&\"\"", "20"),
        ("SUM(Data!T1:.T9)&SUM(Data!$T$1:.$T$9)&SUM(Data!$T:.$T)", "777"), ("ROWS(Data!T1:.T9)+1&\"\"", "4"),
        ("ROWS(TRIMRANGE({1,2;3,4}))&\"\"", "2"), ("TRIMRANGE(5)&\"\"", "5"), ("SUM(INDIRECT(\"Data!T1:.T9\"))&\"\"", "7")
    ] as [(String, String)])
    func trims(formula: String, excel: String) {
        #expect(Self.value(formula) == .text(excel))
    }

    @Test("Errors of TRIMRANGE", arguments: [
        ("TRIMRANGE(Data!M1:R7,4)", ExcelError.value), ("TRIMRANGE(Data!M1:R7,-1)", .value), ("TRIMRANGE(Data!W1:X7)", .ref),
        ("Data!W1:.X7", .ref), ("SUM(Data!W1:.X7)", .ref), ("TRIMRANGE(Data!W1:X7,0)", .ref), ("TRIMRANGE(Data!W1)", .ref),
        ("TRIMRANGE(First:Data!K1:L2)", .value)
    ] as [(String, ExcelError)])
    func errors(formula: String, excel: ExcelError) {
        #expect(Self.value(formula) == .error(excel))
    }

    @Test("What Excel refuses is not a formula", arguments: ["A1:.INDEX(B:B,9)", "A1:.", ":.A9", "name:.A9"])
    func refused(formula: String) {
        #expect(throws: (any Error).self) { try FormulaParser().parse(formula) }
    }

    @Test("Files have functions instead of the operators", arguments: [
        ("SUM(A1:.A9)", "SUM(_xlfn._TRO_TRAILING(A1:A9))"), ("A1.:$B$9", "_xlfn._TRO_LEADING(A1:$B$9)"),
        ("Data!A:.B", "_xlfn._TRO_TRAILING(Data!A:B)"), ("'My Data'!1.:.3", "_xlfn._TRO_ALL('My Data'!1:3)"),
        ("TRIMRANGE(A1:A9,2)", "_xlfn.TRIMRANGE(A1:A9,2)"), ("COUNTA($A:.$A)-1", "COUNTA(_xlfn._TRO_TRAILING($A:$A))-1")
    ] as [(String, String)])
    func files(formula: String, stored: String) throws {
        #expect(ExcelNameNormalizer.qualifyFormulaForXML(formula) == stored)
        #expect(ExcelNameNormalizer.stripXMLQualification(stored) == formula)
        #expect(ExcelFormulaLimits.problem(in: try FormulaParser().parse(formula)) == nil)
    }

    @Test("A trimmed range survives saving, renaming its sheet and calculation") func persistence() throws {
        var book = Self.book
        book.sheets[0]["A1"] = Cell(formula: "SUM(Data!T1:.T9)")
        book.sheets[0]["A2"] = Cell(formula: "ROWS(TRIMRANGE(Data!T:T))")
        book.sheets[0]["C1"] = Cell(formula: "Data!T1:.T9")
        book.sheets[1].name = "New data"
        book.recalculate()
        book = try Workbook(data: book.data())
        #expect(book.sheets[0]["A1"]?.formula == "SUM('New data'!T1:.T9)" && book.sheets[0]["A1"]?.value == .number(7))
        book.sheets[1]["T5"] = 10
        book.recalculate()
        #expect(["A1", "A2", "C1", "C3", "C5"].map { book.sheets[0][$0]?.value } == [17, 5, 3, 4, 10].map(CellValue.number))
        #expect(book.validate().issues.isEmpty)
    }

    @Test("Shared formulas move trimmed references", arguments: [
        ("SUM(A1:.A9)", "SUM(B3:.B11)"), ("A1.:$A9", "B3.:$A11"), ("SUM(A:.A)+COUNT(1.:.$3)", "SUM(B:.B)+COUNT(3.:.$3)")
    ])
    func sharedFormulas(formula: String, moved: String) throws {
        #expect(SpreadsheetXML.shiftSharedFormula(formula, from: try CellAddress("C1"), to: try CellAddress("D3")) == moved)
    }

    // MARK: - Several sheets

    @Test("VSTACK and HSTACK take the same cells of several sheets", arguments: [
        ("TEXTJOIN(\",\",FALSE,VSTACK(First:Data!K1:L2))", "0,0,0,0,1,0,2,t"),
        ("TEXTJOIN(\",\",FALSE,HSTACK(First:Data!K1:L2))", "0,0,1,0,0,0,2,t"),
        ("TEXTJOIN(\",\",FALSE,VSTACK(Data:First!K1:L2))", "0,0,0,0,1,0,2,t"), ("ROWS(VSTACK(First:Data!K1:L2,1))&\"\"", "5"),
        ("ROWS(HSTACK(First:Last!K1:L2))&\"x\"&COLUMNS(HSTACK(First:Last!K1:L2))", "2x6"), ("SUM(VSTACK(First:Last!K:K))&\"\"", "3")
    ] as [(String, String)])
    func stackedSheets(formula: String, expected: String) {
        // Excel joins nothing for an empty cell. This engine has a 0 there, as a cell shows it.
        #expect(Self.value(formula) == .text(expected))
    }

    @Test("A whole column is equally long on every sheet", arguments: [
        ("SUM(HSTACK(Jan:Mar!A:A))", 15.0), ("SUM(HSTACK(Jan!A:A,Feb!A:A))", 9), ("SUM(VSTACK(Jan:Mar!1:1))", 110),
        ("SUM(VSTACK(Jan!1:1,Mar!1:1))", 104), ("ROWS(HSTACK(Jan:Mar!A:A))", 5), ("COLUMNS(VSTACK(Jan:Mar!1:1))", 3),
        ("SUM(HSTACK(Mar!A:A,{1;2;3;4;5;6;7}))", 34)
    ])
    func wholeColumns(formula: String, expected: Double) {
        let book = Workbook(sheets: [
            Worksheet(name: "Jan", rows: [[1], [2]]), Worksheet(name: "Feb", rows: [[6]]),
            Worksheet(name: "Mar", rows: [[3, 50, 50], [], [], [], [3]])
        ])
        #expect(book.evaluate(formula) == .number(expected))
    }

    @Test("Stacks that are too large are refused before their cells are copied", arguments: [
        "ROWS(VSTACK('S1:S9'!A1:A1048576))", "COLUMNS(HSTACK('S1:S9'!A1:A1048576))", "ROWS(VSTACK('S1:S9'!A1:XFD1048576))",
        "ROWS(VSTACK('S1'!A1:A1048576,'S2'!A1:A1048576,'S3'!A1:A1048576,'S4'!A1:A1048576,'S5'!A1:A1048576))",
        "ROWS(VSTACK(SEQUENCE(1048576,2),SEQUENCE(1048576,2),SEQUENCE(1048576)))"
    ])
    func largeStacks(formula: String) {
        var sheets = (1...9).map { Worksheet(name: "S\($0)", rows: [[1]]) }
        #expect(Workbook(sheets: sheets).evaluate(formula) == .error(.num))
        sheets.append(Worksheet(name: "Report", rows: [[Cell(42, formula: formula)]]))
        var book = Workbook(sheets: sheets)
        book.recalculate()
        #expect(book.sheets[9]["A1"]?.value == .number(42), "Excel may have room for it")
    }

    // MARK: - Arrays inside of arrays

    @Test("One array as an element makes the whole result an error", arguments: [
        "MAP({1,2},LAMBDA(x,SEQUENCE(2)))", "INDEX(MAP({1,2},LAMBDA(x,IF(x=1,x,SEQUENCE(2)))),1,1)", "MAP({1,2},LAMBDA(x,Data!K1:K2))",
        "SCAN(0,{1,2},LAMBDA(a,x,SEQUENCE(2)))", "INDEX(SCAN(0,{1,2},LAMBDA(a,x,IF(x=1,SEQUENCE(2),7))),1,2)",
        "MAKEARRAY(2,2,LAMBDA(r,c,SEQUENCE(2)))", "INDEX(BYROW({1;2},LAMBDA(r,IF(SUM(r)=1,1,SEQUENCE(2)))),1)",
        "INDEX(BYCOL({1,2},LAMBDA(r,IF(SUM(r)=1,1,SEQUENCE(2)))),1)"
    ])
    func nestedArrays(formula: String) {
        #expect(Self.value(formula) == .error(.calc))
    }

    @Test("Single cells and arrays of one value are no nested arrays", arguments: [
        ("SUM(MAP({1,2},LAMBDA(x,Data!K1)))", 2), ("SUM(MAP({1,2},LAMBDA(x,{5})))", 10), ("SUM(SCAN(0,{1,2,3},LAMBDA(a,x,a+x)))", 10),
        ("SUM(SCAN(,{1,2,3},LAMBDA(a,x,a+x)))", 10), ("INDEX(MAP({1;2},LAMBDA(r,IF(r=1,1,LAMBDA(z,z)))),1)", 1),
        ("SUM(REDUCE(0,{1,2},LAMBDA(a,x,SEQUENCE(2))))", 3), ("SUM(MAKEARRAY(2,3,LAMBDA(r,c,r*c)))", 18)
    ] as [(String, Double)])
    func singleValues(formula: String, excel: Double) {
        #expect(Self.value(formula) == .number(excel))
    }

    #if os(WASI)
    // WASI has no threads for onLargeStack and runs within a 1 MB stack limit.
    @Test("Functions can call themselves recursively within the WASI stack", arguments: [10, 20])
    func recursion(depth: Int) {
        #expect(Self.value("LET(f,LAMBDA(g,n,IF(n=0,0,1+g(g,n-1))),f(f,\(depth)))") == .number(Double(depth)))
    }
    #else
    @Test("Functions can call themselves 255 times", arguments: [47, 100, 254])
    func recursion(depth: Int) {
        #expect(Self.value("LET(f,LAMBDA(g,n,IF(n=0,0,1+g(g,n-1))),f(f,\(depth)))") == .number(Double(depth)))
    }
    #endif

    @Test("Endless recursion ends") func endlessRecursion() {
        #expect(Self.value("LET(f,LAMBDA(g,n,1+g(g,n+1)),f(f,0))") == .error(.num))
    }
}
