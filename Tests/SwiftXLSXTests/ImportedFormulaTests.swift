import Foundation
import SwiftOfficeCore
import SwiftXLSX
import Testing

@Suite("Imported worksheet formulas")
struct ImportedFormulaTests {
    private func workbook(_ rows: String, properties: String = "") throws -> Workbook {
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "Data")]).data())
        let xml = """
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <sheetData>\(rows)</sheetData>\(properties)</worksheet>
        """
        package.setBinaryPart(
            "/xl/worksheets/sheet1.xml",
            contentType: "application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml",
            data: Data(xml.utf8)
        )
        return try Workbook(data: package.serialize())
    }

    @Test("A scalar operand uses its row, while a reference or an array argument keeps the full range")
    func intersection() throws {
        var book = try workbook("""
        <row r="1"><c r="A1"><v>10</v></c></row>
        <row r="2"><c r="A2"><v>30</v></c>
        <c r="B2"><f>A:A*2+3-1</f></c><c r="C2"><f>SUM(A1:A2)</f></c>
        <c r="D2"><f>SUM(A1:A2*2)</f></c><c r="E2"><f>SUMPRODUCT(A1:A2*2)</f></c>
        <c r="F2"><f>ABS(-A1:A2)</f></c><c r="G2"><f>IF(A1:A2=30,1,0)</f></c>
        <c r="H2"><f>prices</f></c><c r="I2"><f>doubled</f></c></row>
        <row r="3"><c r="B3"><f>A1:A2</f></c><c r="C3"><f>A2:D2</f></c></row>
        """)
        book.definedNames = ["prices": "Data!$A$1:$A$2", "doubled": "prices*2"]
        book.recalculate()
        let sheet = book.sheets[0]
        #expect(sheet["B2"]?.value == .number(62))
        #expect(sheet["C2"]?.value == .number(40))
        #expect(sheet["D2"]?.value == .number(60))
        #expect(sheet["E2"]?.value == .number(80))
        #expect(sheet["F2"]?.value == .number(30))
        #expect(sheet["G2"]?.value == .number(1))
        #expect(sheet["H2"]?.value == .number(30))
        #expect(sheet["I2"]?.value == .number(20))
        #expect(sheet["B3"]?.value == .error(.value))
        #expect(sheet["C3"]?.value == .number(40))
        #expect(sheet["D3"] == nil)
    }

    /// The formulas stand in row 3, next to 10, 20, 30, 40 and 50 in A1:A5.
    @Test("Well-known formulas that need no array entry give the values of Excel", arguments: [
        ("LOOKUP(2,1/(A1:A5<30),A1:A5)", 20), ("INDEX(A1:A5,MATCH(1,INDEX((A1:A5=40)*(A1:A5>10),0,1),0))", 40),
        ("AGGREGATE(14,6,A1:A5/(A1:A5<50),1)", 40), ("AGGREGATE(15,6,A1:A5/(A1:A5>10),1)", 20),
        ("SUMPRODUCT((A1:A5>10)*(A1:A5<50))", 3), ("SUMPRODUCT(1/COUNTIF(A1:A5,A1:A5))", 5),
        ("SUM(COUNTIF(A1:A5,{10,20,99}))", 2), ("SUM(LARGE(A1:A5,{1,2}))", 90), ("SUM(IF(A1:A5>10,A1:A5,0))", 150),
        ("MIN(ABS(A1:A5-22))", 8), ("CORREL(A1:A5*2,A1:A5)", 1), ("VLOOKUP(A:A,A1:A5,1,FALSE)", 30), ("SUM({1,2,3}*A3)", 180)
    ] as [(String, Double)])
    func wellKnownFormulas(formula: String, expected: Double) throws {
        let escaped = formula.replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        var book = try workbook((1...5).map { row in
            let cell = row == 3 ? "<c r=\"C3\"><f>\(escaped)</f></c>" : ""
            return "<row r=\"\(row)\"><c r=\"A\(row)\"><v>\(row * 10)</v></c>\(cell)</row>"
        }.joined())
        book.recalculate()
        #expect(book.sheets[0]["C3"]?.value == .number(expected))
    }

    @Test("A relative reference in a name is measured from the cell that uses it")
    func relativeName() throws {
        var book = try workbook("""
        <row r="1"><c r="A1"><v>10</v></c></row>
        <row r="2"><c r="A2"><v>30</v></c><c r="B2"><f>previous</f></c></row>
        <row r="3"><c r="B3"><f>previous</f></c></row>
        """)
        book.definedNames["previous"] = "Data!XFD1048576"
        book.recalculate()
        #expect(book.sheets[0]["B2"]?.value == .number(10))
        #expect(book.sheets[0]["B3"]?.value == .number(30))
    }

    @Test("Copying, encoding and saving retain intersection until the formula is assigned")
    func persistence() throws {
        var book = try workbook("""
        <row r="1"><c r="A1"><v>10</v></c><c r="B1"><f>A1:A2*2</f></c></row>
        <row r="2"><c r="A2"><v>30</v></c></row>
        """)
        let encoded = try JSONEncoder().encode(book.sheets[0]["B1"])
        book.sheets[0]["C2"] = try JSONDecoder().decode(Cell.self, from: encoded)
        book.recalculate()
        #expect(book.sheets[0]["C2"]?.value == .number(60))
        book = try Workbook(data: book.data())
        book.sheets[0]["A2"] = 42
        book.sheets[0]["B1"]?.formula = "A1:A2*2"
        book.recalculate()
        #expect(book.sheets[0]["C2"]?.value == .number(84))
        #expect(book.sheets[0]["B2"]?.value == .number(84))
        #expect(book.sheets[0]["C3"] == nil)
    }

    @Test("A fixed array truncates or pads its result and replaces previously calculated cells")
    func fixedArrays() throws {
        var book = try workbook("""
        <row r="1"><c r="A1"><v>2</v></c><c r="B1"><f t="array" ref="B1">MMULT(A1:A2,{3})</f></c>
        <c r="C1"><f t="array" ref="C1:C3">A1:A2*3</f></c></row>
        <row r="2"><c r="A2"><v>5</v></c><c r="B2"><v>99</v></c><c r="C2"><v>0</v></c></row>
        """)
        book.recalculate()
        #expect(book.sheets[0]["B1"]?.value == .number(6))
        #expect(book.sheets[0]["B2"]?.value == .number(99))
        #expect(book.sheets[0]["C2"]?.value == .number(15))
        #expect(book.sheets[0]["C3"]?.value == .error(.na))
        book = try Workbook(data: book.data())
        book.sheets[0]["A2"] = 7
        book.recalculate()
        #expect(book.sheets[0]["C2"]?.value == .number(21))
        #expect(book.sheets[0]["C3"]?.value == .error(.na))
    }

    @Test("SUBTOTAL excludes filtered rows and can additionally exclude manually hidden rows")
    func subtotal() throws {
        var book = try workbook("""
        <row r="1"><c r="A1" t="str"><v>Score</v></c></row>
        <row r="2"><c r="A2"><v>10</v></c></row>
        <row r="3" hidden="1"><c r="A3"><v>20</v></c></row>
        <row r="4" hidden="1"><c r="A4"><v>30</v></c></row>
        <row r="5"><c r="A5"><f>SUBTOTAL(9,A2:A4)</f></c><c r="B5"><f>SUBTOTAL(109,A2:A4)</f></c>
        <c r="C5"><f>SUBTOTAL(2,A2:A4)</f></c><c r="D5"><f>SUM(A2:A4)</f></c></row>
        """, properties: """
        <autoFilter ref="A1:A4">
          <filterColumn colId="0"><filters><filter val="10"/><filter val="30"/></filters></filterColumn>
        </autoFilter>
        """)
        book.recalculate()
        #expect(book.sheets[0]["A5"]?.value == .number(40))
        #expect(book.sheets[0]["B5"]?.value == .number(10))
        #expect(book.sheets[0]["C5"]?.value == .number(2))
        #expect(book.sheets[0]["D5"]?.value == .number(60))
    }

    @Test("Newlines in a table column name survive the XML attribute round trip")
    func columnName() throws {
        var sheet = Worksheet(name: "Data", rows: [["Unit\nprice"], [10], [20]])
        sheet.tables = [SpreadsheetTable(name: "Items", sheetName: "Data", range: try CellRange("A1:A3"), columnNames: ["Unit\nprice"])]
        sheet["B1"] = Cell(formula: "SUM(Items[Unit\nprice])")
        var book = try Workbook(data: Workbook(sheets: [sheet]).data())
        book.recalculate()
        #expect(book.sheets[0]["B1"]?.value == .number(30))
    }

    @Test("AGGREGATE mode counts distinct floating point results and resolves a tie by first occurrence")
    func aggregateMode() {
        var sheet = Worksheet(name: "Data", rows: [[77], [28], [Cell(formula: "2.8/0.1")], [28], [77]])
        sheet["B1"] = Cell(formula: "AGGREGATE(13,0,A1:A5)")
        var book = Workbook(sheets: [sheet])
        book.recalculate()
        #expect(book.sheets[0]["B1"]?.value == .number(77))
    }

    @Test("LOOKUP reads only the matching result, even if the vector contains the formula")
    func lookup() throws {
        var book = try workbook("""
        <row r="1"><c r="A1"><v>1</v></c><c r="B1"><v>8</v></c></row>
        <row r="2"><c r="B2"><f>LOOKUP(A2,A:A,B:B)</f></c></row>
        """)
        book.recalculate()
        #expect(book.sheets[0]["B2"]?.value == .error(.na))
        book.sheets[0]["A1"] = 0
        book.recalculate()
        #expect(book.sheets[0]["B2"]?.value == .number(8))
    }

    @Test("FORMULATEXT displays a spill reference using the Excel operator")
    func formulaText() throws {
        var book = try workbook("""
        <row r="1"><c r="A1"><v>5</v></c><c r="B1"><f>SUM(_xlfn.ANCHORARRAY(A1))</f></c>
        <c r="C1"><f>_xlfn.FORMULATEXT(B1)</f></c></row>
        """)
        book.recalculate()
        #expect(book.sheets[0]["C1"]?.value == .text("=SUM(A1#)"))
        #expect(book.sheets[0]["B1"]?.value == .number(5))
    }

    @Test("Workbook iteration uses the previous result and the saved iteration count")
    func iteration() throws {
        var sheet = Worksheet(name: "Data")
        sheet["A1"] = Cell(.number(16), formula: "A1+1")
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let path = "/xl/workbook.xml"
        let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        let updated = xml.replacingOccurrences(of: "<calcPr ", with: "<calcPr iterate=\"1\" iterateCount=\"1\" ")
        package.setBinaryPart(path, contentType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml",
                              data: Data(updated.utf8))
        var book = try Workbook(data: package.serialize())
        book.recalculate()
        #expect(book.sheets[0]["A1"]?.value == .number(17))
    }

    @Test("Precision as displayed rounds before dependents read a cell")
    func precision() throws {
        var sheet = Worksheet(name: "Data")
        sheet["A1"] = Cell(.blank, style: CellStyle(numberFormat: "0.00"), formula: "1/3")
        sheet["B1"] = Cell(formula: "A1*3")
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let path = "/xl/workbook.xml"
        let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        let updated = xml.replacingOccurrences(of: "<calcPr ", with: "<calcPr fullPrecision=\"0\" ")
        package.setBinaryPart(path, contentType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml",
                              data: Data(updated.utf8))
        var book = try Workbook(data: package.serialize())
        book.recalculate()
        #expect(book.sheets[0]["B1"]?.value == .number(0.99))
    }

    @Test("Array constants feed all criteria, while unary plus preserves intersected text")
    func criteria() throws {
        var book = try workbook("""
        <row r="1"><c r="A1" t="str"><v>bar</v></c><c r="B1" t="str"><v>baz</v></c>
        <c r="C1" t="e"><v>#DIV/0!</v></c></row>
        <row r="2"><c r="A2"><f>SUM(COUNTIFS(A1:C1,{"bar","baz"}))</f></c>
        <c r="B2"><f>+A1:C1</f></c><c r="C2"><f>COUNTIF(A1:C1,1/0)</f></c></row>
        """)
        book.recalculate()
        #expect(book.sheets[0]["A2"]?.value == .number(2))
        #expect(book.sheets[0]["B2"]?.value == .text("baz"))
        #expect(book.sheets[0]["C2"]?.value == .number(1))
    }

    @Test("Excel scalar and paired-array results")
    func excelValues() {
        let book = Workbook()
        #expect(book.evaluate("SUMX2PY2({1,2},{3;4})") == .number(30))
        #expect(book.evaluate("SUMXMY2(A1:A2,B1:B2)") == .error(.div0))
        #expect(book.evaluate("DEVSQ(A1:A2)") == .error(.num))
        #expect(book.evaluate("1.11111111111111=1.1111111111111") == .boolean(false))
        #expect(book.evaluate(#"ADDRESS(2,3,3,TRUE,"[Book1]Sheet1")"#) == .text("[Book1]Sheet1!$C2"))
    }

    @Test("Two-dimensional references intersect on both axes, and INDEX consumes the full calculated matrix")
    func matrixOperands() throws {
        var book = try workbook("""
        <row r="1"><c r="A1"><f>Source!A1:B2*2</f></c><c r="B1"><f>Source!A1:B2*2</f></c></row>
        <row r="2"><c r="B2"><f>Source!A1:B2*2</f></c>
        <c r="C2"><f>INDEX(Source!A1:B2+1,2,1)</f></c>
        <c r="D2"><f>MAX(INDEX(Source!A1:A2*2,0))</f></c>
        <c r="E2"><f>INDEX(Source!A1:B2+1,1)</f></c>
        <c r="F2"><f>SUM(doubled+1)</f></c></row>
        """)
        book.sheets.append(Worksheet(name: "Source", rows: [[4, 5], [3, 7]]))
        book.definedNames["doubled"] = "Source!$A$1:$A$2*2"
        book.recalculate()
        let sheet = book.sheets[0]
        #expect(sheet["A1"]?.value == .number(8))
        #expect(sheet["B1"]?.value == .number(10))
        #expect(sheet["B2"]?.value == .number(14))
        #expect(sheet["C2"]?.value == .number(4))
        #expect(sheet["D2"]?.value == .number(8))
        #expect(sheet["E2"]?.value == .number(5))
        #expect(sheet["F2"]?.value == .number(9))
    }

    @Test("FREQUENCY accepts ranges and intersects scalar expressions outside an array formula")
    func frequency() throws {
        var book = try workbook("""
        <row r="1"><c r="A1"><v>1</v></c><c r="B1"><f>SUM(FREQUENCY(A1:A2,{1,2}))</f></c>
        <c r="C1"><f>SUM(FREQUENCY(IF(A1:A2=1,1),{1,2}))</f></c>
        <c r="D1"><f>SUM(FREQUENCY(A1:A2*2,{1,2}))</f></c></row>
        <row r="2"><c r="A2"><v>2</v></c><c r="C2"><f>SUM(FREQUENCY(IF(A1:A2=1,1),{1,2}))</f></c>
        <c r="D2"><f>SUM(IF(FREQUENCY(A1:A2,{1,2})&gt;0,1,0))</f></c></row>
        """)
        book.recalculate()
        #expect(book.sheets[0]["B1"]?.value == .number(2))
        #expect(book.sheets[0]["C1"]?.value == .number(1))
        #expect(book.sheets[0]["D1"]?.value == .number(1))
        #expect(book.sheets[0]["C2"]?.value == .error(.value))
        #expect(book.sheets[0]["D2"]?.value == .number(2))
    }

    @Test("A user-defined function with the name of a built-in keeps the saved result")
    func customFunction() throws {
        var book = try workbook(#"<row r="1"><c r="A1"><f>_xludf.Sum(1,2)</f><v>7</v></c></row>"#)
        book.recalculate()
        #expect(book.sheets[0]["A1"]?.value == .number(7))
    }

    @Test("Single-cell arguments and scalar coercion")
    func scalarArguments() {
        var sheet = Worksheet(name: "Data")
        sheet["A1"] = "4"
        sheet["B1"] = 2
        sheet["A2"] = Cell(.error(.value))
        let book = Workbook(sheets: [sheet])
        #expect(book.evaluate("SUMPRODUCT(A1:A1,B1:B1)") == .error(.value))
        #expect(book.evaluate("MODE(2,2,A3)") == .error(.value))
        #expect(book.evaluate(#"MODE(1,"1",3)"#) == .error(.value))
        #expect(book.evaluate("SEARCH(1,0.00001)") == .number(7))
        #expect(book.evaluate("AND(,TRUE)") == .boolean(false))
        #expect(book.evaluate("SUMIF(A2:A2,#VALUE!,B1)") == .number(2))
        #expect(book.evaluate("WORKDAY.INTL(41709,24,13,{41714,41733,41718,41640})") == .number(41740))
    }

    @Test("A custom filter and manual hiding can affect different rows within the same filter range")
    func customFilter() throws {
        var book = try workbook("""
        <row r="1"><c r="A1" t="str"><v>Score</v></c></row>
        <row r="2" hidden="1"><c r="A2"><v>10</v></c></row>
        <row r="3" hidden="1"><c r="A3"><v>20</v></c></row>
        <row r="4"><c r="B4"><f>SUBTOTAL(9,A2:A3)</f></c><c r="C4"><f>SUBTOTAL(109,A2:A3)</f></c></row>
        """, properties: """
        <autoFilter ref="A1:A3"><filterColumn colId="0">
          <customFilters><customFilter operator="greaterThan" val="15"/></customFilters>
        </filterColumn></autoFilter>
        """)
        book.recalculate()
        #expect(book.sheets[0]["B4"]?.value == .number(20))
        #expect(book.sheets[0]["C4"]?.value == .number(0))
    }

    @Test("Fixed arrays repeat a single axis and pad beyond the other axis")
    func arrayShapes() throws {
        var book = try workbook("""
        <row r="1"><c r="A1"><f t="array" ref="A1:C2">{2,4}</f></c>
        <c r="D1"><f t="array" ref="D1:F1">sparse</f></c><c r="G1"><f t="array" ref="G1:G2">1/0</f></c></row>
        """)
        book.definedNames["sparse"] = "{1,,3}"
        book.recalculate()
        let sheet = book.sheets[0]
        #expect(sheet["A2"]?.value == .number(2))
        #expect(sheet["B2"]?.value == .number(4))
        #expect(sheet["C2"]?.value == .error(.na))
        #expect(sheet["D1"]?.value == .number(1))
        #expect(sheet["E1"]?.value == .number(0))
        #expect(sheet["F1"]?.value == .number(3))
        #expect(sheet["G2"]?.value == .error(.div0))
    }

    @Test("A circular reference without iteration retains its previous result, or zero on first calculation")
    func circular() throws {
        var book = try workbook("""
        <row r="1"><c r="A1"><f>A1+1</f><v>7</v></c><c r="B1"><f>B1+1</f></c>
        <c r="C1"><f>A1+B1</f></c></row>
        """)
        book.recalculate()
        #expect(book.sheets[0]["A1"]?.value == .number(7))
        #expect(book.sheets[0]["B1"]?.value == .number(0))
        #expect(book.sheets[0]["C1"]?.value == .number(7))
    }

    @Test("Lookup argument precedence and escaped wildcards")
    func lookupErrors() {
        let book = Workbook(sheets: [Worksheet(name: "Data", rows: [["a*b", 3], ["a*b", 5]])])
        #expect(book.evaluate(#"VLOOKUP("a~*b",A1:B2,2,)"#) == .number(3))
        #expect(book.evaluate(#"VLOOKUP("a*b",A1:B2,"abc")"#) == .error(.ref))
        #expect(book.evaluate("VLOOKUP(#N/A,A1:B2,1/0)") == .error(.na))
        #expect(book.evaluate("INDEX(A1:B2,-1)") == .error(.value))
    }

    @Test("Database text prefixes and empty result fields")
    func database() {
        var sheet = Worksheet(name: "Data", rows: [["Name", "Score"], ["Anna", 10], ["Anne"]])
        sheet["D1"] = "Name"
        sheet["D2"] = "An"
        var book = Workbook(sheets: [sheet])
        #expect(book.evaluate("DCOUNT(missingTable,2,D1:D2)") == .error(.name))
        #expect(book.evaluate(#"DGET(A1:B3,"Score",D1:D2)"#) == .number(10))
        book.sheets[0]["D2"] = "Anne"
        #expect(book.evaluate(#"DGET(A1:B3,"Score",D1:D2)"#) == .error(.value))
    }

    @Test("TREND preserves the new coordinates' shape and the chi-square quantile rounds at twelve places")
    func regression() {
        let book = Workbook()
        let values = book.evaluateArray("ROUND(TREND({2;4;6},{1;2;3},{4,5}),8)")
        #expect(values == [[.number(8), .number(10)]])
        #expect(book.evaluate("ROUND(CHISQ.INV.RT(2/15,5),12)") == .number(8.445480112857))
    }

    @Test("A missing year uses the calculation date and a missing minute means zero")
    func dateTokens() {
        let options = FormulaEvaluationOptions(nowProvider: { Date(timeIntervalSince1970: 1_590_000_000) })
        let book = Workbook()
        for date in ["FEB-01", "2/1", "2020-Feb-01", "1 Feb 2020"] {
            #expect(book.evaluate("DATEVALUE(\"\(date)\")", options: options) == .number(43862))
        }
        #expect(book.evaluate(#"HOUR(TIMEVALUE("4PM"))"#) == .number(16))
    }

    @Test("Power-of-ten denominators and shortened Roman notation")
    func fractionsAndRoman() {
        let book = Workbook()
        #expect(book.evaluate("DOLLARDE(8.25,1)") == .number(8.25))
        #expect(book.evaluate("DOLLARFR(8.25,10)") == .number(8.25))
        #expect(book.evaluate("ROMAN(49,2)") == .text("IL"))
        #expect(book.evaluate("ROMAN(49,3)") == .text("IL"))
    }

    @Test("ROW and COLUMN iterate over the fixed formula range, which is not a dynamic spill")
    func fixedArrayCoordinates() throws {
        var book = try workbook("""
        <row r="2"><c r="B2"><f t="array" ref="B2:C4">ROW()*10+COLUMN()</f></c></row>
        <row r="3"><c r="D3"><f>SUM(_xlfn.ANCHORARRAY(B2))</f></c></row>
        """)
        book.recalculate()
        let sheet = book.sheets[0]
        #expect(sheet["B2"]?.value == .number(22))
        #expect(sheet["C4"]?.value == .number(43))
        #expect(sheet["D3"]?.value == .number(22))
    }

    @Test("Array arguments keep computed ranges while scalar arguments intersect")
    func mixedArguments() throws {
        var book = try workbook("""
        <row r="1"><c r="A1"><v>1</v></c></row>
        <row r="2"><c r="A2"><v>2</v></c><c r="B2"><f>ROUND(PEARSON(A1:A2*2,A1:A2),8)</f></c>
        <c r="C2"><f>PROB(A1:A2*2,{0.25;0.75},A1:A2*2)</f></c>
        <c r="D2"><f>SUM(doubled+1+1)</f></c></row>
        """)
        book.definedNames["doubled"] = "Data!$A$1:$A$2*2"
        book.recalculate()
        #expect(book.sheets[0]["B2"]?.value == .number(1))
        #expect(book.sheets[0]["C2"]?.value == .number(0.75))
        #expect(book.sheets[0]["D2"]?.value == .number(4))
    }

    @Test("TREND drops redundant predictors with one observation")
    func singleObservation() {
        let book = Workbook()
        #expect(book.evaluate("TREND(12,{2;6})") == .number(12))
        #expect(book.evaluate("TREND(12,{2;6},{1;3},FALSE)") == .number(6))
        #expect(book.evaluate("TREND(57,4,2)") == .number(57))
    }

    @Test("Database and COUNTIF criteria distinguish empty text from a blank cell")
    func emptyTextCriteria() {
        var sheet = Worksheet(name: "Data", rows: [["Key", "Value"], ["b"], ["h", "abc"]])
        sheet["D1"] = "Value"
        sheet["D2"] = Cell(formula: #""""#)
        var book = Workbook(sheets: [sheet])
        book.recalculate()
        #expect(book.evaluate("DGET(A1:B3,1,D1:D2)") == .text("h"))
        #expect(book.evaluate(#"COUNTIF(D2,"<=")"#) == .number(0))
        #expect(book.evaluate(#"COUNTIF(D2,">=")"#) == .number(0))
    }
}
