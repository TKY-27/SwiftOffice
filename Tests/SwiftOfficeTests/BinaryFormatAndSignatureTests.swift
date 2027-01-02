import Foundation
import Testing
@testable import SwiftDOCX
@testable import SwiftOffice
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX
@testable import SwiftXLSX

// MARK: - [MS-XLSB] relationship resolution

enum XLSBFixture {
    static let worksheetRel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet"
    static let hyperlinkRel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink"

    static func record(_ id: Int, _ payload: [UInt8]) -> [UInt8] {
        var out: [UInt8] = id < 0x80 ? [UInt8(id)] : [UInt8(id & 0x7F) | 0x80, UInt8(id >> 7)]
        var len = payload.count
        repeat {
            var byte = UInt8(len & 0x7F)
            len >>= 7
            if len > 0 { byte |= 0x80 }
            out.append(byte)
        } while len > 0
        return out + payload
    }

    static func wide(_ text: String) -> [UInt8] {
        let units = Array(text.utf16)
        return Bytes.u32(UInt32(units.count)) + units.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
    }

    static func bundleSheet(name: String, relID: String, hiddenState: UInt32) -> [UInt8] {
        record(0x9C, Bytes.u32(hiddenState) + Bytes.u32(0) + wide(relID) + wide(name))
    }

    /// A1 holds `text`; optional BrtHLink records on A1 (relationship ID, location).
    static func sheet(text: String, links: [(relID: String, location: String)] = []) -> [UInt8] {
        var out = record(0x0000, Bytes.u32(0) + Bytes.u32(0) + [0, 0, 0, 0])
        out += record(0x0006, Bytes.u32(0) + Bytes.u32(0) + wide(text))
        for link in links {
            out += record(0x01EE, Bytes.u32(0) + Bytes.u32(0) + Bytes.u32(0) + Bytes.u32(0) + wide(link.relID) + wide(link.location))
        }
        return out
    }

    /// Tab 1 "Summary" (hidden) -> sheet3.bin, tab 2 "Detail" -> sheet1.bin; sheet2.bin does not exist.
    static func reorderedPackage() throws -> OPCPackage {
        var pkg = OPCPackage()
        pkg.parts = [
            "/xl/workbook.bin": Data(
                bundleSheet(name: "Summary", relID: "rId1", hiddenState: 1)
                    + bundleSheet(name: "Detail", relID: "rId2", hiddenState: 0)
            ),
            "/xl/worksheets/sheet1.bin": Data(sheet(text: "detail-cells")),
            "/xl/worksheets/sheet3.bin": Data(sheet(
                text: "summary-cells",
                links: [("rId5", ""), ("", "Detail!A1")]
            ))
        ]
        pkg.addRelationship(from: "/xl/workbook.bin", type: worksheetRel, target: "worksheets/sheet3.bin", preferredId: "rId1")
        pkg.addRelationship(from: "/xl/workbook.bin", type: worksheetRel, target: "worksheets/sheet1.bin", preferredId: "rId2")
        pkg.addRelationship(
            from: "/xl/worksheets/sheet3.bin",
            type: hyperlinkRel,
            target: "https://example.com/report",
            isExternal: true,
            preferredId: "rId5"
        )
        // Round-trip through bytes: the real loader moves `.rels` parts out of `partData`.
        return try OPCPackage(data: try pkg.serialize())
    }
}

@Suite("XLSB relationships and ODS repeat fidelity")
struct XLSBAndODSTests {
    @Test("XLSB tabs resolve through workbook relationships for reordered, non-contiguous sheets")
    func xlsbReorderedSheetsUseRelationships() throws {
        let pkg = try XLSBFixture.reorderedPackage()
        #expect(pkg.partData("/xl/_rels/workbook.bin.rels") == nil, "fixture must exercise the stripped-rels path")
        let book = try LegacyBinaryImporter.importXLSB(from: pkg)

        #expect(book.sheets.map(\.name) == ["Summary", "Detail"])
        #expect(book.sheets[0][1, 1]?.value == .text("summary-cells"))
        #expect(book.sheets[0].visibility == .hidden)
        #expect(book.sheets[1][1, 1]?.value == .text("detail-cells"))
        #expect(book.sheets[1].visibility == .visible)
    }

    @Test("XLSB hyperlinks resolve external relationship targets and keep in-workbook locations")
    func xlsbHyperlinksResolveRelationships() throws {
        let book = try LegacyBinaryImporter.importXLSB(from: try XLSBFixture.reorderedPackage())
        // The second BrtHLink (location only) is applied last over the same cell.
        #expect(book.sheets[0][1, 1]?.hyperlink == "#Detail!A1")

        var single = try XLSBFixture.reorderedPackage()
        single.parts["/xl/worksheets/sheet3.bin"] = Data(XLSBFixture.sheet(text: "x", links: [("rId5", "")]))
        let linked = try LegacyBinaryImporter.importXLSB(from: single)
        #expect(linked.sheets[0][1, 1]?.hyperlink == "https://example.com/report")
    }

    @Test("XLSB entry whose r:id is missing from existing relationships is skipped, never guessed")
    func xlsbUnresolvedRelationshipIsNotGuessed() throws {
        var pkg = OPCPackage()
        pkg.parts = [
            "/xl/workbook.bin": Data(
                XLSBFixture.bundleSheet(name: "Ghost", relID: "rId9", hiddenState: 0)
                    + XLSBFixture.bundleSheet(name: "Real", relID: "rId1", hiddenState: 0)
            ),
            "/xl/worksheets/sheet1.bin": Data(XLSBFixture.sheet(text: "real"))
        ]
        pkg.addRelationship(from: "/xl/workbook.bin", type: XLSBFixture.worksheetRel, target: "worksheets/sheet1.bin")
        let book = try LegacyBinaryImporter.importXLSB(from: try OPCPackage(data: try pkg.serialize()))
        #expect(book.sheets.map(\.name) == ["Real"])
        #expect(book.sheets[0][1, 1]?.value == .text("real"))
    }

    @Test("XLSB without any workbook relationships still falls back to positional sheetN.bin")
    func xlsbPositionalFallbackWithoutRelationships() throws {
        var pkg = OPCPackage()
        pkg.parts = [
            "/xl/workbook.bin": Data(XLSBFixture.bundleSheet(name: "Only", relID: "", hiddenState: 0)),
            "/xl/worksheets/sheet1.bin": Data(XLSBFixture.sheet(text: "positional"))
        ]
        let book = try LegacyBinaryImporter.importXLSB(from: pkg)
        #expect(book.sheets.first?[1, 1]?.value == .text("positional"))
    }

    // MARK: ODS

    @Test func coveredCellsRetainValuesAndFormulas() throws {
        let data = try Self.odsReplacingTable(rowsXML: """
        <table:table-row>
          <table:table-cell table:number-columns-spanned="4" office:value-type="string"><text:p>Title</text:p></table:table-cell>
          <table:covered-table-cell office:value-type="float" office:value="-2"/>
          <table:covered-table-cell office:value-type="string"><text:p>Hidden</text:p></table:covered-table-cell>
          <table:covered-table-cell table:formula="of:=[.B1]*2" office:value-type="float" office:value="-4"/>
        </table:table-row>
        """)
        let doc = try OfficeDocument(data: data)
        let zip = try ZIPArchive(data: doc.data())
        let xml = String(decoding: try #require(zip["xl/worksheets/sheet1.xml"]), as: UTF8.self)
        #expect(xml.contains("<v>-2</v>"))
        #expect(xml.contains("<f>B1*2</f>"))
        let sheet = try Self.readSheet(doc.convertData(to: .ods))
        #expect(sheet["C1"]?.value == .text("Hidden"))
        #expect(sheet["D1"]?.formula == "B1*2")
        let mergedRange = try CellRange("A1:D1")
        #expect(sheet.mergedRanges == [mergedRange])
    }

    @Test func odsInlineArraysAndLabelReferences() throws {
        let rows = """
        <table:table-row>
          <table:table-cell/>
          <table:table-cell office:value-type="string"><text:p>Unit price</text:p></table:table-cell>
          <table:table-cell office:value-type="string"><text:p>Qty</text:p></table:table-cell>
        </table:table-row>
        <table:table-row>
          <table:table-cell office:value-type="string"><text:p>Day 1</text:p></table:table-cell>
          <table:table-cell office:value-type="float" office:value="6"/>
          <table:table-cell office:value-type="float" office:value="2"/>
          <table:table-cell office:value-type="float" office:value="12" table:formula="of:='Unit price'*'Qty'"/>
          <table:table-cell office:value-type="float" office:value="2" table:formula="of:='Qty'!!'Day 1'"/>
          <table:table-cell office:value-type="float" office:value="4" table:formula="of:='Missing'+1"/>
          <table:table-cell office:value-type="float" office:value="6" table:formula="of:=PRODUCT({1|2|3})"/>
        </table:table-row>
        """
        let sheet = try Self.readSheet(try Self.odsReplacingTable(rowsXML: rows))
        #expect(OpenFormulaConverter.toExcelFormula("of:=AREAS(([.A1:.B3]~[.F2]~[.G1]))") == "AREAS((A1:B3,F2,G1))")
        #expect(sheet["D2"]?.formula == "B2*C2")
        #expect(sheet["E2"]?.formula == "C2")
        #expect(sheet["F2"]?.value == .number(4))
        #expect(sheet["F2"]?.formula == nil)
        #expect(sheet["G2"]?.formula == "PRODUCT({1;2;3})")
        let book = Workbook(sheets: [sheet])
        #expect(book.validate().issues.contains { $0.code == "XLSX_LEGACY_FORMULA_LOST" })
        #expect(try Workbook(data: book.data()).validate().errors.isEmpty)
        #expect(OpenFormulaConverter.toExcelFormula(#"of:=SUM({1;2|3;4};"a|b")"#) == #"SUM({1,2;3,4},"a|b")"#)
    }

    @Test("Text that looks like an error stays text, and errors stay errors, in and out of OpenDocument")
    func odsErrorsAndTheirNames() throws {
        let rows = """
        <table:table-row>
          <table:table-cell office:value-type="string"><text:p>#N/A</text:p></table:table-cell>
          <table:table-cell office:value-type="string" table:formula="of:=NA()"><text:p>#N/A</text:p></table:table-cell>
          <table:table-cell office:value-type="string" \
        xmlns:calcext="urn:org:documentfoundation:names:experimental:calc:xmlns:calcext:1.0" \
        calcext:value-type="string" table:formula="of:=T(&quot;#N/A&quot;)"><text:p>#N/A</text:p></table:table-cell>
        </table:table-row>
        """
        let read = try Self.readSheet(Self.odsReplacingTable(rowsXML: rows))
        #expect(["A1", "B1", "C1"].map { read[$0]?.value } == [.text("#N/A"), .error(.na), .text("#N/A")])

        var sheet = Worksheet(name: "S", rows: [["#DIV/0!", Cell(.error(.na)), Cell(.error(.div0), formula: "1/0")]])
        sheet["D1"] = Cell(.boolean(true), formula: "ISTEXT(A1)")
        var book = Workbook(sheets: [try Self.readSheet(OpenDocumentCodec.writeWorkbook(Workbook(sheets: [sheet])))])
        book.recalculate()
        let back = book.sheets[0]
        #expect(["A1", "B1", "C1", "D1"].map { back[$0]?.value } == [.text("#DIV/0!"), .error(.na), .error(.div0), .boolean(true)])
        #expect(back["B1"]?.formula == nil && back["C1"]?.formula == "1/0")
    }

    @Test func odsRoundingMode() throws {
        let rows = """
        <table:table-row>
          <table:table-cell table:formula="of:=FLOOR(-11;-2;0)"/>
          <table:table-cell table:formula="of:=CEILING(-11;-2)"/>
          <table:table-cell table:formula="of:=CEILING(-11;-2;1)"/>
        </table:table-row>
        """
        var book = Workbook(sheets: [try Self.readSheet(try Self.odsReplacingTable(rowsXML: rows))])
        book.recalculate()
        #expect(book.sheets[0]["A1"]?.value == .number(-12))
        #expect(book.sheets[0]["B1"]?.value == .number(-10))
        #expect(book.sheets[0]["C1"]?.value == .number(-12))
    }

    @Test func odsGroupedRowsAndDefaults() throws {
        let rows = """
        <table:table-row-group><table:table-row-group>
          <table:table-row table:visibility="filter">
            <table:table-cell office:value-type="float" office:value="6"/>
          </table:table-row>
          <table:table-row>
            <table:table-cell table:formula="of:=ROUND(2.6)"/>
            <table:table-cell table:formula="of:=IF(ROUNDUP(0.2)=1)"/>
            <table:table-cell table:formula="of:=IF(TRUE();ROUNDDOWN(4.9);0)"/>
          </table:table-row>
        </table:table-row-group></table:table-row-group>
        <table:table-row>
          <table:table-cell table:formula="of:=SUBTOTAL(9;[.A1:.A2])"/>
          <table:table-cell table:formula="of:=SUM([.A1:.A2])"/>
        </table:table-row>
        """
        var book = Workbook(sheets: [try Self.readSheet(try Self.odsReplacingTable(rowsXML: rows))])
        book.recalculate()
        #expect(book.sheets[0]["A3"]?.value == .number(3))
        #expect(book.sheets[0]["B3"]?.value == .number(9))
        #expect(book.sheets[0]["B2"]?.value == .boolean(true))
        #expect(book.sheets[0]["C2"]?.value == .number(4))
    }

    @Test func odsDatesAndDurationsKeepTime() throws {
        let rows = """
        <table:table-row>
          <table:table-cell office:value-type="date" office:date-value="1970-01-01T10:02:03.125+09:00"/>
          <table:table-cell office:value-type="time" office:time-value="PT12H"/>
          <table:table-cell office:value-type="time" office:time-value="-P1DT6H"/>
        </table:table-row>
        """
        let sheet = try Self.readSheet(Self.odsReplacingTable(rowsXML: rows))
        let instant = Date(timeIntervalSince1970: 3723.125)
        #expect(sheet["A1"]?.value == .date(instant))
        #expect(sheet["B1"]?.value == .number(0.5))
        #expect(sheet["C1"]?.value == .number(-1.25))
        let book = Workbook(sheets: [sheet], uses1904DateSystem: true)
        #expect(try sheet.csv().contains("1970-01-01T01:02:03.125Z"))
        #expect(try book.html().contains("01:02:03.125"))
        #expect(book.plainText().contains("01:02:03.125"))
        let data = try OfficeDocument(book).convertData(to: "ods")
        let entry = try #require(ZIPArchive(data: data).entries.first { $0.path == "content.xml" })
        let xml = String(decoding: try entry.decodedData(), as: UTF8.self)
        #expect(xml.contains(#"office:date-value="1970-01-01T01:02:03.125Z""#))
        guard case .spreadsheet(let saved) = try OfficeDocument(data: data) else {
            Issue.record("Expected a workbook")
            return
        }
        #expect(saved.uses1904DateSystem)
        #expect(saved.sheets[0]["A1"]?.value == .date(instant))
        #expect(saved.sheets[0]["C1"]?.value == .number(-1.25))
    }

    @Test func odsDatabaseAndTimeArithmetic() throws {
        let rows = """
        <table:table-row>
          <table:table-cell office:value-type="string"><text:p>Score</text:p></table:table-cell>
          <table:table-cell office:value-type="string"><text:p>Score</text:p></table:table-cell>
          <table:table-cell table:formula="of:=DCOUNT(scores;0;[.B1:.B2])"/>
        </table:table-row>
        <table:table-row>
          <table:table-cell office:value-type="float" office:value="5"/>
          <table:table-cell office:value-type="string"><text:p>&gt;3</text:p></table:table-cell>
          <table:table-cell office:value-type="time" office:time-value="PT30H00M00S"/>
          <table:table-cell table:formula="of:=[.C2]*24"/>
        </table:table-row>
        """
        let database = """
        <table:database-ranges>
          <table:database-range table:name="scores" table:target-range-address="S.A1:S.A2"/>
        </table:database-ranges>
        """
        let data = try Self.odsReplacingTable(rowsXML: rows, afterTable: database)
        guard case .spreadsheet(var book) = try OpenDocumentCodec.read(data: data) else {
            Issue.record("Expected a workbook")
            return
        }
        book.recalculate()
        #expect(book.sheets[0]["C1"]?.value == .number(1))
        #expect(book.sheets[0]["D2"]?.value == .number(30))
    }

    static func odsReplacingTable(rowsXML: String, afterTable: String = "") throws -> Data {
        let base = try OpenDocumentCodec.writeWorkbook(Workbook(sheets: [Worksheet(name: "S", rows: [["seed"]])]))
        var zip = try ZIPArchive(data: base)
        let idx = try #require(zip.entries.firstIndex { $0.path == "content.xml" })
        let xml = String(decoding: try zip.entries[idx].decodedData(), as: UTF8.self)
        let start = try #require(xml.range(of: "<table:table "))
        let end = try #require(xml.range(of: "</table:table>"))
        let table = "<table:table table:name=\"S\">\(rowsXML)</table:table>"
        let patched = xml.replacingCharacters(in: start.lowerBound ..< end.upperBound, with: table + afterTable)
        zip.entries[idx] = ZIPEntry(path: "content.xml", data: Data(patched.utf8))
        return try zip.serialize()
    }

    private static func readSheet(_ data: Data) throws -> Worksheet {
        guard case .spreadsheet(let book) = try OpenDocumentCodec.read(data: data) else {
            throw OfficeError.damaged("expected spreadsheet")
        }
        return try #require(book.sheets.first)
    }

    private static let cellX = "<table:table-cell office:value-type=\"string\"><text:p>x</text:p></table:table-cell>"

    @Test("ODS non-empty row repeats beyond 4,096 are fully materialized")
    func odsRowRepeatBeyondOldCap() throws {
        let rows = "<table:table-row table:number-rows-repeated=\"5000\">\(Self.cellX)</table:table-row>"
            + "<table:table-row><table:table-cell office:value-type=\"float\" office:value=\"9\"><text:p>9</text:p>"
            + "</table:table-cell></table:table-row>"
        let sheet = try Self.readSheet(try Self.odsReplacingTable(rowsXML: rows))
        #expect(sheet[4096, 1]?.value == .text("x"))
        #expect(sheet[4097, 1]?.value == .text("x"))
        #expect(sheet[5000, 1]?.value == .text("x"))
        #expect(sheet[5001, 1]?.value == .number(9))
        #expect(sheet.cells.count == 5001)
    }

    @Test("ODS trailing non-empty cell repeats beyond 256 columns are fully materialized")
    func odsTrailingCellRepeatBeyondOldCap() throws {
        let rows = "<table:table-row><table:table-cell table:number-columns-repeated=\"300\" office:value-type=\"float\""
            + " office:value=\"7\"><text:p>7</text:p></table:table-cell></table:table-row>"
        let sheet = try Self.readSheet(try Self.odsReplacingTable(rowsXML: rows))
        #expect(sheet[1, 257]?.value == .number(7))
        #expect(sheet[1, 300]?.value == .number(7))
        #expect(sheet[1, 301] == nil)
        #expect(sheet.cells.count == 300)
    }

    @Test("ODS data repeats past the grid or the cell budget throw instead of truncating")
    func odsDataRepeatsBeyondLimitsThrow() throws {
        let pastRows = "<table:table-row table:number-rows-repeated=\"1048577\">\(Self.cellX)</table:table-row>"
        #expect(throws: OfficeError.self) { _ = try Self.readSheet(try Self.odsReplacingTable(rowsXML: pastRows)) }

        let pastCols = "<table:table-row><table:table-cell table:number-columns-repeated=\"16385\""
            + " office:value-type=\"string\"><text:p>x</text:p></table:table-cell></table:table-row>"
        #expect(throws: OfficeError.self) { _ = try Self.readSheet(try Self.odsReplacingTable(rowsXML: pastCols)) }

        // The default budget is 500,000 copies (maxXMLNodeCount / 4).
        let overBudget = "<table:table-row table:number-rows-repeated=\"600000\">\(Self.cellX)</table:table-row>"
        #expect(throws: OfficeError.self) { _ = try Self.readSheet(try Self.odsReplacingTable(rowsXML: overBudget)) }

        // Sheets share the budget, so splitting the repeats over several sheets does not avoid it.
        let half = "<table:table-row table:number-rows-repeated=\"300000\">\(Self.cellX)</table:table-row>"
        let split = half + "</table:table><table:table table:name=\"Second\">" + half
        #expect(throws: OfficeError.self) { _ = try Self.readSheet(try Self.odsReplacingTable(rowsXML: split)) }
    }

    @Test("Styled blanks beyond the copy budget are skipped, data beyond it is refused")
    func odsStyledBlanksBeyondTheBudgetAreSkipped() throws {
        var styled = Worksheet(name: "S")
        styled["A1"] = Cell(.number(1), style: CellStyle(numberFormat: "0.00"))
        var zip = try ZIPArchive(data: OpenDocumentCodec.writeWorkbook(Workbook(sheets: [styled])))
        let index = try #require(zip.entries.firstIndex { $0.path == "content.xml" })
        let xml = String(decoding: try zip.entries[index].decodedData(), as: UTF8.self)
        let cell = try #require(xml.range(of: "<table:table-cell[^>]*table:style-name=\"[^\"]+\"", options: .regularExpression))
        let name = try #require(xml[cell].components(separatedBy: "table:style-name=\"").last?.dropLast())
        let start = try #require(xml.range(of: "<table:table "))
        let end = try #require(xml.range(of: "</table:table>"))
        func read(_ lastRow: String) throws -> Worksheet {
            // 100,000 is the smallest copy budget; the first row uses all of it.
            let rows = "<table:table-row table:number-rows-repeated=\"100001\">\(Self.cellX)</table:table-row>\(lastRow)"
            let table = "<table:table table:name=\"S\">\(rows)</table:table>"
            let content = xml.replacingCharacters(in: start.lowerBound ..< end.upperBound, with: table)
            zip.entries[index] = ZIPEntry(path: "content.xml", data: Data(content.utf8))
            let limits = SecurityLimits(maxXMLNodeCount: 1_000)
            guard case .spreadsheet(let book) = try OpenDocumentCodec.read(data: zip.serialize(), limits: limits) else {
                throw OfficeError.damaged("expected spreadsheet")
            }
            return try #require(book.sheets.first)
        }
        let blanks = "<table:table-cell table:style-name=\"\(name)\" table:number-columns-repeated=\"5\"/>"
        let sheet = try read("<table:table-row>\(blanks)\(Self.cellX)</table:table-row>")
        #expect(sheet[100_002, 1]?.style.numberFormat == "0.00")
        #expect(sheet[100_002, 2] == nil)
        #expect(sheet[100_002, 6]?.value == .text("x"))
        let twoColumns = "<table:table-cell table:number-columns-repeated=\"2\" "
        let copies = Self.cellX.replacingOccurrences(of: "<table:table-cell ", with: twoColumns)
        #expect(throws: OfficeError.self) { try read("<table:table-row>\(copies)</table:table-row>") }
    }

    @Test("ODS blank and styled-blank repeats to the sheet edge stay sparse")
    func odsBlankRepeatsStaySparse() throws {
        let rows = "<table:table-row>\(Self.cellX)<table:table-cell table:number-columns-repeated=\"16383\"/></table:table-row>"
            + "<table:table-row table:number-rows-repeated=\"1048575\"><table:table-cell table:number-columns-repeated=\"16384\"/>"
            + "</table:table-row>"
        let sheet = try Self.readSheet(try Self.odsReplacingTable(rowsXML: rows))
        #expect(sheet.cells.count == 1)
    }

    @Test("ODS writes worksheet comments as office:annotation and reads them back")
    func odsCommentsRoundTrip() throws {
        var sheet = Worksheet(name: "Notes", rows: [["a", "b"], ["c", "d"]])
        sheet.comments[try CellAddress(row: 2, column: 2)] = CellComment(author: "Reviewer", text: "line one\nline two")
        sheet.comments[try CellAddress(row: 4, column: 3)] = CellComment(text: "on an empty cell")
        let data = try OpenDocumentCodec.writeWorkbook(Workbook(sheets: [sheet]))

        let zip = try ZIPArchive(data: data)
        let content = String(decoding: try #require(zip.entries.first { $0.path == "content.xml" }).decodedData(), as: UTF8.self)
        #expect(content.contains("<office:annotation>") && content.contains("<dc:creator>Reviewer</dc:creator>"))

        let reread = try Self.readSheet(data)
        #expect(reread.comments[try CellAddress(row: 2, column: 2)] == CellComment(author: "Reviewer", text: "line one\nline two"))
        #expect(reread.comments[try CellAddress(row: 4, column: 3)] == CellComment(text: "on an empty cell"))
        #expect(reread[2, 2]?.value == .text("d"))
        #expect(reread.comments.count == 2)
    }
}

// MARK: - [MS-PPT] persist directory

enum PPTFixture {
    static func rec(_ verInst: UInt16, _ type: UInt16, _ body: [UInt8]) -> [UInt8] {
        Bytes.u16(verInst) + Bytes.u16(type) + Bytes.u32(UInt32(body.count)) + body
    }

    static func text(type: UInt32, _ value: String) -> [UInt8] {
        rec(0, 0x0F9F, Bytes.u32(type)) + rec(0, 0x0FA8, Array(value.utf8))
    }

    static func slide(notesID: UInt32, body: String) -> [UInt8] {
        let slideAtom = rec(2, 0x03EF, [UInt8](repeating: 0, count: 16) + Bytes.u32(notesID) + [0, 0, 0, 0])
        return rec(0x000F, 0x03EE, slideAtom + rec(0x000F, 0x040C, text(type: 1, body)))
    }

    static func notes(slideID: UInt32, _ value: String) -> [UInt8] {
        rec(0x000F, 0x03F0, rec(1, 0x03F1, Bytes.u32(slideID) + [0, 0, 0, 0]) + rec(0x000F, 0x040C, text(type: 2, value)))
    }

    static func persistAtom(_ persistID: UInt32, id: UInt32) -> [UInt8] {
        rec(0, 0x03F3, [persistID, 0, 0, id, 0].flatMap(Bytes.u32))
    }

    static func directory(startID: UInt32, offsets: [UInt32]) -> [UInt8] {
        rec(0, 0x1772, Bytes.u32(startID | (UInt32(offsets.count) << 20)) + offsets.flatMap(Bytes.u32))
    }

    static func userEdit(lastEdit: UInt32, directory: UInt32, documentRef: UInt32) -> [UInt8] {
        // minorVersion 0 and majorVersion 3 follow the 16-bit version field.
        rec(0, 0x0FF5, [256, 0x0300_0000, lastEdit, directory, documentRef, 6, 1].flatMap(Bytes.u32))
    }

    static func currentUser(editOffset: UInt32) -> Data {
        // lenUserName 0, docFileVersion 0x03F4, then majorVersion 3, minorVersion 0 and two unused bytes.
        Data(rec(0, 0x0FF6, [0x14, 0xE391_C05F, editOffset, 0x03F4_0000, 0x0000_0003].flatMap(Bytes.u32)))
    }

    /// Stream order: old X, Y, notes X, notes Y, document, edit 1, new X, edit 2.
    /// Presentation order (SlideListWithText): Y then X; edit 2 rewrites slide X (persist ID 2).
    static func incrementallySavedDeck(includeCurrentUser: Bool = true, corruptCurrentEdit: Bool = false) throws -> Data {
        var stream: [UInt8] = []
        func append(_ bytes: [UInt8]) -> UInt32 {
            defer { stream += bytes }
            return UInt32(stream.count)
        }
        let oldX = append(slide(notesID: 0, body: "Body X superseded"))
        let slideY = append(slide(notesID: 0x102, body: "Body Y"))
        let notesX = append(notes(slideID: 256, "Notes X"))
        let notesY = append(notes(slideID: 257, "Notes Y"))
        let masterList = rec(0x000F, 0x0FF0, persistAtom(3, id: 257) + text(type: 0, "Title Y")
            + persistAtom(2, id: 256) + text(type: 0, "Title X"))
        let notesList = rec(0x002F, 0x0FF0, persistAtom(4, id: 0x101) + persistAtom(5, id: 0x102))
        let document = append(rec(0x000F, 0x03E8, masterList + notesList))
        let dir1 = append(directory(startID: 1, offsets: [document, oldX, slideY, notesX, notesY]))
        let edit1 = append(userEdit(lastEdit: 0, directory: dir1, documentRef: 1))
        let newX = append(slide(notesID: 0x101, body: "Body X current"))
        let dir2 = append(directory(startID: 2, offsets: [newX]))
        let edit2 = append(userEdit(lastEdit: edit1, directory: dir2, documentRef: 1))

        var cfb = CFBContainer()
        cfb.setStream(Data(stream), atPath: "PowerPoint Document")
        if includeCurrentUser {
            cfb.setStream(currentUser(editOffset: corruptCurrentEdit ? 3 : edit2), atPath: "Current User")
        }
        return try cfb.serialize()
    }

    static func presentation(_ data: Data) throws -> Presentation {
        guard case .presentation(let deck) = try OfficeDocument(data: data) else {
            throw OfficeError.damaged("expected presentation")
        }
        return deck
    }

    static func bodyText(_ slide: Slide) -> String {
        slide.elements.compactMap { element -> String? in
            if case .textBox(let box) = element { return box.text.plainText }
            return nil
        }.joined(separator: "|")
    }
}

@Suite("PPT persist directory resolution")
struct PPTPersistDirectoryTests {
    @Test("Reordered, incrementally saved PPT pairs titles, bodies and notes by persist ID")
    func reorderedIncrementalDeck() throws {
        let deck = try PPTFixture.presentation(try PPTFixture.incrementallySavedDeck())
        #expect(deck.slides.count == 2, "superseded slide revision must not become an extra slide")
        #expect(deck.slides.map(\.title) == ["Title Y", "Title X"])
        #expect(PPTFixture.bodyText(deck.slides[0]) == "Body Y")
        #expect(PPTFixture.bodyText(deck.slides[1]) == "Body X current")
        #expect(deck.slides[0].notes?.plainText == "Notes Y")
        #expect(deck.slides[1].notes?.plainText == "Notes X")
    }

    @Test("Without CurrentUser, or with a broken edit chain, the full-stream scan fallback still parses")
    func fallbackWhenChainUnavailable() throws {
        for data in [
            try PPTFixture.incrementallySavedDeck(includeCurrentUser: false),
            try PPTFixture.incrementallySavedDeck(corruptCurrentEdit: true)
        ] {
            let deck = try PPTFixture.presentation(data)
            // Physical-order pairing: three containers, list titles on the first two.
            #expect(deck.slides.count == 3)
            #expect(deck.slides.first?.title == "Title Y")
        }
    }

    @Test("Persist directory parser applies newer edits first and rejects cyclic edit chains")
    func persistDirectoryChainSemantics() throws {
        var stream: [UInt8] = PPTFixture.directory(startID: 7, offsets: [111])
        let edit1Offset = UInt32(stream.count)
        stream += PPTFixture.userEdit(lastEdit: 0, directory: 0, documentRef: 7)
        let dir2Offset = UInt32(stream.count)
        stream += PPTFixture.directory(startID: 7, offsets: [222])
        let edit2Offset = UInt32(stream.count)
        stream += PPTFixture.userEdit(lastEdit: edit1Offset, directory: dir2Offset, documentRef: 7)

        let directory = try #require(try PPTPersistDirectory(
            stream: Data(stream),
            currentUser: PPTFixture.currentUser(editOffset: edit2Offset)
        ))
        #expect(directory.offsets[7] == 222)
        #expect(directory.documentPersistID == 7)

        var cyclic = stream
        cyclic += PPTFixture.userEdit(lastEdit: UInt32(stream.count), directory: dir2Offset, documentRef: 7)
        #expect(try PPTPersistDirectory(
            stream: Data(cyclic),
            currentUser: PPTFixture.currentUser(editOffset: UInt32(stream.count))
        ) == nil)
    }
}

// MARK: - Sanitizer precision

@Suite("sanitizer precision")
struct SanitizerPrecisionTests {
    private static let relNS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    private static func drawingXML(declaringR: Bool) -> SwiftOfficeCore.XMLElement {
        let blip = SwiftOfficeCore.XMLElement("a:blip", attributes: [XMLAttribute("r:embed", "rId7")], children: [])
        let link = SwiftOfficeCore.XMLElement("a:hlinkClick", attributes: [XMLAttribute("r:id", "rId8")], children: [])
        let docPr = SwiftOfficeCore.XMLElement(
            "wp:docPr",
            attributes: [XMLAttribute("id", "1"), XMLAttribute("name", "rId8"), XMLAttribute("descr", "rId8")],
            children: []
        )
        let attrs = declaringR ? [XMLAttribute("xmlns:r", relNS)] : []
        return SwiftOfficeCore.XMLElement("w:drawing", attributes: attrs, children: [.element(docPr), .element(blip), .element(link)])
    }

    private static func attributes(named name: String, in element: SwiftOfficeCore.XMLElement) -> [XMLAttribute] {
        element.attributes.filter { $0.name == name } + element.elementChildren.flatMap { attributes(named: name, in: $0) }
    }

    private static let relationships = [
        PreservedRelationship(oldId: "rId7", type: OPCRelationshipTypes.image, target: "/word/media/image1.png"),
        PreservedRelationship(oldId: "rId8", type: OPCRelationshipTypes.hyperlink, target: "https://evil.example/x", isExternal: true)
    ]

    @Test("strict keeps internal Word media and only strips relationship-reference attributes")
    func strictWordPreservedInternalMedia() throws {
        // The media part must exist in the source package, as it does for a preserved element read from a file.
        var zip = try ZIPArchive(data: try WordDocument(blocks: [.paragraph("seed")]).data())
        zip.entries.append(ZIPEntry(path: "word/media/image1.png", data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])))
        var word = try WordDocument(data: try zip.serialize())
        let preserved = WordPreservedElement(xml: Self.drawingXML(declaringR: true), relationships: Self.relationships)
        word.sections[0].blocks = [.paragraph(WordParagraph(content: [.preserved(preserved)]))]
        var doc = OfficeDocument.word(word)
        let report = try doc.sanitize(options: .strict)

        guard case .word(let word) = doc, case .paragraph(let para) = word.blocks.first,
              case .preserved(let kept) = para.content.first else {
            Issue.record("preserved drawing was dropped")
            return
        }
        // strict re-reads the scrubbed package, so the surviving image relationship may be renumbered.
        let image = try #require(kept.relationships.first)
        #expect(kept.relationships.count == 1)
        #expect(!image.isExternal && image.type == OPCRelationshipTypes.image)
        #expect(image.target.hasSuffix("/word/media/image1.png"))
        #expect(Self.attributes(named: "r:embed", in: kept.xml).map(\.value) == [image.oldId])
        #expect(Self.attributes(named: "r:id", in: kept.xml).isEmpty)
        #expect(Self.attributes(named: "name", in: kept.xml).map(\.value) == ["rId8"])
        #expect(Self.attributes(named: "descr", in: kept.xml).map(\.value) == ["rId8"])
        #expect(report.removedExternalLinks >= 1)
    }

    @Test("strict keeps relative internal PowerPoint media when the fragment inherits xmlns:r")
    func strictSlidePreservedInternalMedia() throws {
        let rels = [
            PreservedRelationship(oldId: "rId7", type: OPCRelationshipTypes.image, target: "../media/image1.png"),
            Self.relationships[1]
        ]
        let element = PageElement.preserved(PreservedElement(xml: Self.drawingXML(declaringR: false), relationships: rels))
        var doc = OfficeDocument.presentation(Presentation(slides: [Slide(elements: [element])]))
        _ = try doc.sanitize(options: .strict)

        guard case .presentation(let deck) = doc, case .preserved(let kept) = deck.slides.first?.elements.first else {
            Issue.record("preserved slide element was dropped")
            return
        }
        #expect(kept.relationships.map(\.oldId) == ["rId7"])
        #expect(Self.attributes(named: "r:embed", in: kept.xml).map(\.value) == ["rId7"])
        #expect(Self.attributes(named: "r:id", in: kept.xml).isEmpty)
        #expect(Self.attributes(named: "name", in: kept.xml).map(\.value) == ["rId8"])
    }

    @Test("Relationship externality follows TargetMode and unresolvable internal targets")
    func relationshipExternality() {
        func rel(_ target: String, external: Bool = false) -> PreservedRelationship {
            PreservedRelationship(oldId: "r", type: OPCRelationshipTypes.image, target: target, isExternal: external)
        }
        #expect(!DocumentSanitizer.isExternalRelationship(rel("/word/media/image1.png")))
        #expect(!DocumentSanitizer.isExternalRelationship(rel("../media/image1.png")))
        #expect(!DocumentSanitizer.isExternalRelationship(rel("media/image%201.png")))
        #expect(DocumentSanitizer.isExternalRelationship(rel("media/image1.png", external: true)))
        #expect(DocumentSanitizer.isExternalRelationship(rel("https://evil.example/a.png")))
        #expect(DocumentSanitizer.isExternalRelationship(rel("//evil.example/share/a.png")))
        #expect(DocumentSanitizer.isExternalRelationship(rel("\\\\evil\\share\\a.png")))
    }

    @Test("Attributes in another namespace bound to prefix r are not relationship references")
    func reboundPrefixIsNotScrubbed() {
        var element = SwiftOfficeCore.XMLElement(
            "x:item",
            attributes: [XMLAttribute("xmlns:r", "urn:not-relationships"), XMLAttribute("r:id", "rId8")],
            children: [.element(SwiftOfficeCore.XMLElement("v:imagedata", attributes: [XMLAttribute("o:relid", "rId8")], children: []))]
        )
        let removed = DocumentSanitizer.stripXMLRelationshipAttributes(in: &element, matching: ["rId8"])
        #expect(removed == 1)
        #expect(element.attribute(localName: "id") == "rId8")
        #expect(element.elementChildren.first?.attributes.isEmpty == true)
    }

    @Test("maximum clean-room rebuild keeps the OMML tree but drops preserved math XML")
    func maximumMathKeepsStructure() throws {
        let nodes: [OMMLNode] = [
            .fraction(numerator: [.run("a")], denominator: [.radical(degree: nil, radicand: [.run("b")])], type: .bar),
            .matrix(rows: [[[.run("1")], [.run("0")]], [[.run("0")], [.run("1")]]])
        ]
        let raw = WordPreservedElement(xml: SwiftOfficeCore.XMLElement("m:oMath", attributes: [], children: []))
        let math = WordMath("a/√b", isDisplay: true, nodes: nodes, preservedElement: raw)
        var doc = OfficeDocument.word(WordDocument(blocks: [.paragraph(WordParagraph(content: [.math(math)]))]))
        _ = try doc.sanitize(options: .maximum)

        guard case .word(let word) = doc, case .paragraph(let para) = word.blocks.first,
              case .math(let cleaned) = para.content.first else {
            Issue.record("math inline was dropped")
            return
        }
        #expect(cleaned.nodes == nodes)
        #expect(cleaned.isDisplay)
        #expect(cleaned.preservedElement == nil)
    }

    @Test("strict keeps a local structured-reference formula and removes an external workbook formula")
    func strictWorkbookFormulas() throws {
        var sheet = Worksheet(name: "S")
        sheet[1, 1] = Cell(.number(3), formula: "SUM(Sales[[#Data],[Budget.xlsx]])")
        sheet[2, 1] = Cell(.number(4), formula: "[Budget.xlsx]Sheet1!A1")
        var doc = OfficeDocument.spreadsheet(Workbook(sheets: [sheet]))
        _ = try doc.sanitize(options: .strict)
        guard case .spreadsheet(let book) = doc else { return }
        #expect(book.sheets[0][1, 1]?.formula == "SUM(Sales[[#Data],[Budget.xlsx]])")
        #expect(book.sheets[0][2, 1]?.formula == nil)
    }
}

// MARK: - W3C C14N fidelity and signature provenance

enum SignatureFixture {
    static let dsigNS = "http://www.w3.org/2000/09/xmldsig#"
    static let mdssiNS = "http://schemas.openxmlformats.org/package/2006/digital-signature"
    static let sha256 = "http://www.w3.org/2001/04/xmlenc#sha256"

    struct Built {
        var archive: Data
        var signatureFile: String
        var canonicalSignedInfo: String
    }

    /// Pretty-printed signature with CRLF line ends, PIs inside `SignedInfo`/`Object`, and a `&#xD;`
    /// attribute. Every element is written with an explicit end tag and attributes in canonical order,
    /// so the expected canonical form is the source text plus the inherited `xmlns` on the apex element.
    static func prettyPrintedSignedDocx(signingTime: String?) throws -> Built {
        var archive = try ZIPArchive(data: onlyMainPart(of: WordDocument(blocks: [.paragraph("Pretty-printed signature")])))
        let relsRaw = try #require(archive.entries.first { $0.path == "_rels/.rels" }).decodedData()
        let docRaw = try #require(archive.entries.first { $0.path == "word/document.xml" }).decodedData()
        let relAlg = XMLCanonicalizer.relationshipTransformURI
        let c14n = XMLCanonicalizer.c14n10URI
        let transform = try XMLTreeParser.parse(
            "<Transform xmlns=\"\(dsigNS)\" Algorithm=\"\(relAlg)\">"
                + "<mdssi:RelationshipReference xmlns:mdssi=\"\(mdssiNS)\" SourceId=\"rId1\"/></Transform>"
        ).root
        let relsDigest = digest(try XMLCanonicalizer.applyRelationshipTransform(relsData: relsRaw, transformElement: transform))
        let relsCT = "application/vnd.openxmlformats-package.relationships+xml"
        let docCT = OfficePackageVariant.docx.mainContentType

        var objectInner = """

          <Manifest>
            <Reference URI="/_rels/.rels?ContentType=\(relsCT)">
              <Transforms>
                <Transform Algorithm="\(relAlg)">
                  <mdssi:RelationshipReference xmlns:mdssi="\(mdssiNS)" SourceId="rId1"></mdssi:RelationshipReference>
                </Transform>
                <Transform Algorithm="\(c14n)"></Transform>
              </Transforms>
              <DigestMethod Algorithm="\(sha256)"></DigestMethod>
              <DigestValue>\(relsDigest)</DigestValue>
            </Reference>
            <Reference URI="/word/document.xml?ContentType=\(docCT)">
              <DigestMethod Algorithm="\(sha256)"></DigestMethod>
              <DigestValue>\(digest(docRaw))</DigestValue>
            </Reference>
          </Manifest>
          <?swiftoffice-marker object  data ?>
        """
        if let signingTime {
            objectInner += """

              <SignatureProperties>
                <SignatureProperty Id="idSignatureTime" Target="#idPackageSignature">
                  <mdssi:SignatureTime xmlns:mdssi="\(mdssiNS)">
                    <mdssi:Format>YYYY-MM-DDThh:mm:ssTZD</mdssi:Format>
                    <mdssi:Value>\(signingTime)</mdssi:Value>
                  </mdssi:SignatureTime>
                </SignatureProperty>
              </SignatureProperties>
            """
        }
        objectInner += "\n  "
        let canonicalObject = "<Object xmlns=\"\(dsigNS)\" Id=\"idPackageObject\">\(objectInner)</Object>"

        let signedInfoInner = """

            <CanonicalizationMethod Algorithm="\(c14n)"></CanonicalizationMethod>
            <SignatureMethod Algorithm="http://www.w3.org/2001/04/xmldsig-more#rsa-sha256"></SignatureMethod>
            <?swiftoffice-marker signed-info?>
            <Reference Id="ref&#xD;1" URI="#idPackageObject">
              <DigestMethod Algorithm="\(sha256)"></DigestMethod>
              <DigestValue>\(digest(Data(canonicalObject.utf8)))</DigestValue>
            </Reference>
        """ + "\n  "
        let canonicalSignedInfo = "<SignedInfo xmlns=\"\(dsigNS)\">\(signedInfoInner)</SignedInfo>"
        let signatureValue = Data(try RSAFixture.sign(Data(canonicalSignedInfo.utf8))).base64EncodedString()
        let file = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Signature xmlns="\(dsigNS)" Id="idPackageSignature">
          <SignedInfo>\(signedInfoInner)</SignedInfo>
          <SignatureValue>\(signatureValue)</SignatureValue>
          <KeyInfo>
            <X509Data>
              <X509Certificate>\(RSAFixture.certBase64)</X509Certificate>
            </X509Data>
          </KeyInfo>
          <Object Id="idPackageObject">\(objectInner)</Object>
        </Signature>
        """.replacingOccurrences(of: "\n", with: "\r\n")
        archive.entries.append(ZIPEntry(path: "_xmlsignatures/sig1.xml", data: Data(file.utf8)))
        return Built(archive: try archive.serialize(), signatureFile: file, canonicalSignedInfo: canonicalSignedInfo)
    }

    /// These fixtures sign `document.xml` and its root relationship, so the package must hold nothing else.
    static func onlyMainPart(of document: WordDocument) throws -> Data {
        var archive = try ZIPArchive(data: document.data())
        archive.entries.removeAll { $0.path.hasPrefix("word/") && $0.path != "word/document.xml" }
        return try archive.serialize()
    }

    static func digest(_ data: Data) -> String {
        Data(OfficeCryptoPrimitives.hash(.sha256, data)).base64EncodedString()
    }
}

/// Self-signed RSA-2048 test signer (CN "SwiftOffice Gov RSA Signer", valid 2026-01-01 .. 2035-12-30).
enum RSAFixture {
    static func sign(_ message: Data) throws -> [UInt8] {
        let digest = OfficeCryptoPrimitives.hash(.sha256, message)
        let prefix: [UInt8] = [
            0x30, 0x31, 0x30, 0x0D, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01,
            0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20
        ]
        var encoded: [UInt8] = [0x00, 0x01]
        encoded.append(contentsOf: repeatElement(0xFF, count: 256 - 3 - prefix.count - digest.count))
        encoded.append(0x00)
        encoded.append(contentsOf: prefix + digest)
        let modulus = try #require(BigUInt(hex: modulusHex))
        let privateExponent = try #require(BigUInt(hex: privateExponentHex))
        let mont = try #require(MontgomeryContext(modulus: modulus))
        return mont.powMod(base: BigUInt(bigEndianBytes: encoded), exponent: privateExponent).toBigEndianBytes(paddedTo: 256)
    }

    /// Another exponent for the same key: `e + (e·d - 1)` with `e == 65537`.
    static func wideEquivalentExponent() throws -> [UInt8] {
        let exponent = try #require(BigUInt(hex: privateExponentHex))
        var product = exponent
        for _ in 0 ..< 16 { product = BigUInt.add(product, product) }
        product = BigUInt.add(product, exponent)
        return BigUInt.add(product, BigUInt(word: 65_536)).toBigEndianBytes(paddedTo: 0)
    }

    static let certBase64 =
        "MIICxDCCAaygAwIBAgICA+kwDQYJKoZIhvcNAQELBQAwJTEjMCEGA1UEAwwaU3dpZnRPZmZpY2UgR292IFJTQSBTaWduZXIwHhcNMjYwMTAxMDAw"
        + "MDAwWhcNMzUxMjMwMDAwMDAwWjAlMSMwIQYDVQQDDBpTd2lmdE9mZmljZSBHb3YgUlNBIFNpZ25lcjCCASIwDQYJKoZIhvcNAQEBBQADggEPADCC"
        + "AQoCggEBAMQTf8CeqWXqJ4QHQqQfcs/LbzjjBJV3UfEA3DTF4DYo/V2nyip6cehzMt3qEjmrxhQm+G/CQ0SUHPOuvlbdNlnpPKGj0wl5UKr/z+BB"
        + "s4lyaqPQhlNtBD19h0MR09Ba4BIRSJxEe8w7W6ZgR5UuAtheC36tNx/29/Ix/4QTd2LyEpczstRqalqX7h6jru3y96GrUE3RlkW26tzu8UAiNbBb"
        + "cZdzTEdfj6R3VupeCYf+PKDQxGzLyWRi0mXBhCKE/wBrGoj7nE3C01hmyKpmR++hL/1tB034kNSSTKbjAupEU72cnk5FwFcwsO4gNGNKGipiZsVc"
        + "6OyFEr0o4tRIJIcCAwEAATANBgkqhkiG9w0BAQsFAAOCAQEAg3UcfAgVa8VHMltI/611vxP/MZraii8b4jd5kIxFC0kPX/FrG567hsYtF42/M0wB"
        + "xKbk7A/z1RHCO4+c49X51rVootEU8yZCTcegKJCXTiuJFIvkso369RnMrU0BLXCmxJ2Y8SZPxsemGQpp5x8E2AfEAiaKrsdE4o3dyDWnf7CXVUSI"
        + "yHPB/HN9A8Q7Iw02px3AiqLUcjw/LvAiOeW495xteP12r6XuZ9XyZx4UgQhsF8oDMmaiStIThEnjp85J175dTGwStrDppwmSXHdfIyYUTp487TLZ"
        + "WeN8IPTpGWyUFovxBNz6UOunr1MBomfJMk2drcaUl3150pETs4f5jg=="

    private static let modulusHex =
        "c4137fc09ea965ea27840742a41f72cfcb6f38e304957751f100dc34c5e03628fd5da7ca2a7a71e87332ddea1239abc61426f86fc2434494"
        + "1cf3aebe56dd3659e93ca1a3d3097950aaffcfe041b389726aa3d086536d043d7d874311d3d05ae01211489c447bcc3b5ba66047952e02d8"
        + "5e0b7ead371ff6f7f231ff84137762f2129733b2d46a6a5a97ee1ea3aeedf2f7a1ab504dd19645b6eadceef1402235b05b7197734c475f8f"
        + "a47756ea5e0987fe3ca0d0c46ccbc96462d265c1842284ff006b1a88fb9c4dc2d35866c8aa6647efa12ffd6d074df890d4924ca6e302ea44"
        + "53bd9c9e4e45c05730b0ee2034634a1a2a6266c55ce8ec8512bd28e2d4482487"

    private static let privateExponentHex =
        "22104725f60a74dfa88cc9dc1c7a302e8467a6a8dddf7f92b73d5084448a2eae9151c7781a481a68e93681920c2783bd8e3bb4f66977d93e"
        + "a806f7a92e9b10b9af08ef05f080595897d4884f2beade6a87b73cdf513803c0110242372326b3daf0989b1636d9910210ea87187884bd4e"
        + "cc8bcfae9500931dc13049752f1293182f88e8061963b808b186cb491a42c6bafe3a263550039f59567178d74b759236c2445fa4e622606b"
        + "ae08cea3f0e8853487b764b5e442e934450baac8e925d19ff52e80a57d8b836eae92fed2be42ad21cb3b55224ae96555114f8c37c36bb502"
        + "878494cf1fb959f979502040c12fef6b7e1feebf73f7334b97b9ac42bfb54acd"
}

@Suite("C14N fidelity and signature provenance")
struct SignatureCanonicalizationTests {
    private static func c14n(_ xml: String, exclusive: Bool = false, prefixes: Set<String> = []) throws -> String {
        let canonical = try XMLCanonicalizer.canonicalizeDocument(Data(xml.utf8), exclusive: exclusive, inclusivePrefixes: prefixes)
        return String(decoding: canonical, as: UTF8.self)
    }

    @Test("W3C C14N §3.1: document PIs keep #xA placement, comments and the XML declaration drop")
    func processingInstructionsAndComments() throws {
        let input = "<?xml version=\"1.0\"?>\n\n<?xml-stylesheet   href=\"doc.xsl\"\n   type=\"text/xsl\"   ?>\n\n"
            + "<doc>Hello, world!<!-- Comment 1 --></doc>\n\n<?pi-without-data     ?>\n\n<!-- Comment 2 -->\n\n<!-- Comment 3 -->"
        let expected = "<?xml-stylesheet href=\"doc.xsl\"\n   type=\"text/xsl\"   ?>\n<doc>Hello, world!</doc>\n<?pi-without-data?>"
        #expect(try Self.c14n(input) == expected)
    }

    @Test("W3C C14N §3.2: whitespace in document content is preserved verbatim")
    func whitespaceInContent() throws {
        let input = "<doc>\n   <clean>   </clean>\n   <dirty>   A   B   </dirty>\n   <mixed>\n      A\n"
            + "      <clean>   </clean>\n      B\n      <dirty>   A   B   </dirty>\n      C\n   </mixed>\n</doc>"
        #expect(try Self.c14n(input) == input)
    }

    @Test("Raw CR/CRLF normalize to LF while &#xD; survives in text and attributes; CDATA and attribute whitespace")
    func lineEndingsAndCharacterReferences() throws {
        let input = "<doc a=\"x&#xD;&#xA;&#x9;y\tz\r\nw\">l1\r\nl2\rl3&#xD;l4&#13;<![CDATA[<&>]]><e/></doc>"
        let expected = "<doc a=\"x&#xD;&#xA;&#x9;y z w\">l1\nl2\nl3&#xD;l4&#xD;&lt;&amp;&gt;<e></e></doc>"
        #expect(try Self.c14n(input) == expected)
    }

    @Test("Exclusive C14N renders only visibly used namespaces plus the InclusiveNamespaces PrefixList")
    func exclusiveAndInclusiveNamespaces() throws {
        let input = "<root xmlns=\"urn:d\" xmlns:a=\"urn:a\" xmlns:b=\"urn:b\" xmlns:c=\"urn:c\">"
            + "<a:child b:attr=\"1\"><x></x></a:child></root>"
        let root = try XMLCanonicalizer.parseForCanonicalization(Data(input.utf8))
        let child = try #require(root.elementChildren.first)
        let scope = ["": "urn:d", "a": "urn:a", "b": "urn:b", "c": "urn:c"]
        func render(exclusive: Bool, prefixes: Set<String> = []) -> String {
            String(decoding: XMLCanonicalizer.canonicalize(
                child,
                inheritedNamespaces: scope,
                exclusive: exclusive,
                inclusivePrefixes: prefixes
            ), as: UTF8.self)
        }
        #expect(render(exclusive: false)
            == "<a:child xmlns=\"urn:d\" xmlns:a=\"urn:a\" xmlns:b=\"urn:b\" xmlns:c=\"urn:c\" b:attr=\"1\"><x></x></a:child>")
        #expect(render(exclusive: true)
            == "<a:child xmlns:a=\"urn:a\" xmlns:b=\"urn:b\" b:attr=\"1\"><x xmlns=\"urn:d\"></x></a:child>")
        #expect(render(exclusive: true, prefixes: ["c"])
            == "<a:child xmlns:a=\"urn:a\" xmlns:b=\"urn:b\" xmlns:c=\"urn:c\" b:attr=\"1\"><x xmlns=\"urn:d\"></x></a:child>")
    }

    @Test("C14N parser rejects DTDs, undeclared entities and excessive nesting")
    func parserSecurityLimits() {
        #expect(throws: OfficeError.self) { _ = try Self.c14n("<!DOCTYPE d [<!ENTITY x \"y\">]><d>&x;</d>") }
        #expect(throws: OfficeError.self) { _ = try Self.c14n("<d>&x;</d>") }
        #expect(throws: OfficeError.self) { _ = try Self.c14n("<d>&#0;</d>") }
        let deep = String(repeating: "<a>", count: 200) + String(repeating: "</a>", count: 200)
        #expect(throws: OfficeError.self) { _ = try Self.c14n(deep) }
    }

    @Test("Pretty-printed CRLF signature with PIs and &#xD; verifies and reports package-only trust")
    func prettyPrintedSignatureVerifies() throws {
        let built = try SignatureFixture.prettyPrintedSignedDocx(signingTime: nil)
        let sigRoot = try XMLCanonicalizer.parseForCanonicalization(Data(built.signatureFile.utf8))
        let signedInfo = try #require(sigRoot.firstChild(localName: "SignedInfo"))
        let canonical = XMLCanonicalizer.canonicalize(signedInfo, inheritedNamespaces: ["": SignatureFixture.dsigNS])
        #expect(String(decoding: canonical, as: UTF8.self) == built.canonicalSignedInfo)

        // The display tree drops indentation, so the fixture really exercises the H5 path.
        let displayInfo = try #require(try XMLTreeParser.parse(built.signatureFile).root.firstChild(localName: "SignedInfo"))
        let displayCanonical = XMLCanonicalizer.canonicalize(displayInfo, inheritedNamespaces: ["": SignatureFixture.dsigNS])
        #expect(String(decoding: displayCanonical, as: UTF8.self) != built.canonicalSignedInfo)

        let report = try OfficeDocument.inspect(data: built.archive)
        #expect(report.verifiedSignatures == 1)
        #expect(report.failedSignatures == 0)
        #expect(report.failedSignatureDigests == 0)
        #expect(report.signerSubjects == ["SwiftOffice Gov RSA Signer"])
        let detail = try #require(report.signatureDetails.first)
        #expect(report.signatureDetails.count == 1)
        #expect(detail.partPath == report.digitalSignatureParts.first)
        #expect(detail.signerSubject == "SwiftOffice Gov RSA Signer")
        #expect(detail.issuerSubject == "SwiftOffice Gov RSA Signer")
        #expect(detail.isSelfSigned)
        #expect(detail.isDigestVerified && detail.isSignatureVerified && detail.isChainVerifiedWithinPackage)
        #expect(detail.timeSource == .currentClock)
        #expect(detail.signingTime == nil)
    }

    @Test("Authenticated SignatureTime becomes the reported validity reference")
    func signingTimeProvenance() throws {
        let built = try SignatureFixture.prettyPrintedSignedDocx(signingTime: "2026-06-01T00:00:00Z")
        let report = try OfficeDocument.inspect(data: built.archive)
        #expect(report.verifiedSignatures == 1)
        let detail = try #require(report.signatureDetails.first)
        #expect(detail.timeSource == .signatureProperty)
        #expect(detail.signingTime == Date(timeIntervalSince1970: 1_780_272_000))
    }

    @Test("Tampered SignatureValue fails while digests and chain still verify")
    func tamperedSignatureDetail() throws {
        let built = try SignatureFixture.prettyPrintedSignedDocx(signingTime: nil)
        var archive = try ZIPArchive(data: built.archive)
        let idx = try #require(archive.entries.firstIndex { $0.path == "_xmlsignatures/sig1.xml" })
        let tampered = built.signatureFile.replacingOccurrences(of: "<SignatureValue>", with: "<SignatureValue>AAAA")
        archive.entries[idx] = ZIPEntry(path: "_xmlsignatures/sig1.xml", data: Data(tampered.utf8))
        let report = try OfficeDocument.inspect(data: try archive.serialize())
        #expect(report.verifiedSignatures == 0 && report.failedSignatures == 1)
        let detail = try #require(report.signatureDetails.first)
        #expect(detail.isDigestVerified && !detail.isSignatureVerified && detail.isChainVerifiedWithinPackage)

        // Tampered SignatureValue with a claimed SignatureTime must report `unverifiedSignatureProperty` and nil ISO time.
        let timedBuilt = try SignatureFixture.prettyPrintedSignedDocx(signingTime: "2026-06-01T00:00:00Z")
        var timedArchive = try ZIPArchive(data: timedBuilt.archive)
        let timedIdx = try #require(timedArchive.entries.firstIndex { $0.path == "_xmlsignatures/sig1.xml" })
        let timedTampered = timedBuilt.signatureFile.replacingOccurrences(of: "<SignatureValue>", with: "<SignatureValue>AAAA")
        timedArchive.entries[timedIdx] = ZIPEntry(path: "_xmlsignatures/sig1.xml", data: Data(timedTampered.utf8))
        let timedReport = try OfficeDocument.inspect(data: try timedArchive.serialize())
        let timedDetail = try #require(timedReport.signatureDetails.first)
        #expect(!timedDetail.isSignatureVerified)
        #expect(timedDetail.signingTime == nil)
        #expect(timedDetail.timeSource == .unverifiedSignatureProperty)
    }

    @Test("ODS covered-cell annotations, repeated horizontal merges, and Word/Excel external hyperlink unwrapping")
    func odsCoveredAnnotationsAndSanitizerHyperlinkUnwrapping() throws {
        var sheet = Worksheet(name: "Merged")
        sheet["A1"] = Cell(.text("Header"))
        sheet.mergedRanges = [try CellRange("A1:B1")]
        sheet.comments[try CellAddress("B1")] = CellComment(author: "Reviewer", text: "Covered note")
        let odsBytes = try OfficeDocument.spreadsheet(Workbook(sheets: [sheet])).convertData(to: "ods")
        guard case .spreadsheet(let roundTripped) = try OfficeDocument(data: odsBytes) else {
            Issue.record("expected spreadsheet from ODS")
            return
        }
        #expect(roundTripped.sheets[0].comments[try CellAddress("B1")]?.text == "Covered note")

        // Repeated row with single-row horizontal merge (`number-columns-spanned="2"`) creates a merge per row.
        var odsZip = try ZIPArchive(data: odsBytes)
        let contentIdx = try #require(odsZip.entries.firstIndex { $0.path == "content.xml" })
        let repeatedContent = String(decoding: odsZip.entries[contentIdx].data, as: UTF8.self)
            .replacingOccurrences(of: "<table:table-row", with: "<table:table-row table:number-rows-repeated=\"3\"")
        odsZip.entries[contentIdx] = ZIPEntry(path: "content.xml", data: Data(repeatedContent.utf8))
        guard case .spreadsheet(let repBook) = try OfficeDocument(data: try odsZip.serialize()) else {
            Issue.record("expected spreadsheet from repeated-row ODS")
            return
        }
        #expect(repBook.sheets[0].mergedRanges.count == 3)

        // Strict sanitizer unwraps external <w:hyperlink r:id="..."> into plain runs instead of leaving invalid empty <w:hyperlink>.
        let doc = WordDocument(blocks: [
            .paragraph(WordParagraph(content: [.text(WordRun("Click", hyperlink: "https://example.com/ext"))]))
        ])
        var wrapped = OfficeDocument.word(doc)
        _ = try wrapped.sanitize(options: .strict)
        let cleanZip = try ZIPArchive(data: try wrapped.data())
        let docXML = String(decoding: try #require(cleanZip["word/document.xml"]), as: UTF8.self)
        #expect(!docXML.contains("hyperlink"))
        #expect(docXML.contains("Click"))
    }

    @Test("PackageInspectionReport JSON keeps old keys and decodes reports without signatureDetails")
    func reportJSONBackwardCompatibility() throws {
        let report = try OfficeDocument.inspect(data: try SignatureFixture.prettyPrintedSignedDocx(signingTime: nil).archive)
        let encoded = try JSONEncoder().encode(report)
        var object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        for key in ["verifiedSignatures", "failedSignatures", "signerSubjects", "digitalSignatureParts", "signatureDetails"] {
            #expect(object[key] != nil, "\(key)")
        }
        #expect(try JSONDecoder().decode(PackageInspectionReport.self, from: encoded) == report)

        let added = ["coversAllContentParts", "uncoveredParts", "usesWeakAlgorithms"]
        let details = try #require(object["signatureDetails"] as? [[String: Any]])
        object["signatureDetails"] = details.map { detail in detail.filter { name, _ in !added.contains(name) } }
        let older = try JSONDecoder().decode(PackageInspectionReport.self, from: try JSONSerialization.data(withJSONObject: object))
        #expect(older.signatureDetails.map(\.partPath) == report.signatureDetails.map(\.partPath))
        #expect(older.signatureDetails.allSatisfy { !$0.coversAllContentParts && $0.uncoveredParts.isEmpty })

        object.removeValue(forKey: "signatureDetails")
        let legacy = try JSONDecoder().decode(PackageInspectionReport.self, from: try JSONSerialization.data(withJSONObject: object))
        #expect(legacy.signatureDetails.isEmpty)
        #expect(legacy.verifiedSignatures == report.verifiedSignatures)
        #expect(legacy.signerSubjects == report.signerSubjects)
    }
}

// MARK: - In-place payload mutation

@Suite("OfficeDocument in-place mutation")
struct OfficeDocumentMutationTests {
    @Test("Mutating entry points write the mutated payload back for every document kind")
    func mutationsPersistForEveryKind() throws {
        var docs: [OfficeDocument] = [
            .word(WordDocument(blocks: [.paragraph("Hello {{name}}")])),
            .spreadsheet(Workbook(sheets: [Worksheet(name: "S", rows: [["Hello {{name}}"]])])),
            .presentation(Presentation(slides: [Slide(title: "Hello {{name}}")]))
        ]
        for idx in docs.indices {
            #expect(docs[idx].replaceText("{{name}}", with: "Ada") == 1)
            #expect(docs[idx].replaceText(["Ada": "Grace"]) == 1)
            var props = docs[idx].properties
            props.title = "Changed title"
            docs[idx].properties = props
            #expect(docs[idx].properties.title == "Changed title")
        }
        guard case .spreadsheet(let book) = docs[1], case .presentation(let deck) = docs[2] else {
            Issue.record("document kind changed during mutation")
            return
        }
        #expect(book.sheets[0][1, 1]?.value == .text("Hello Grace"))
        #expect(deck.slides[0].title == "Hello Grace")
        guard case .word = docs[0] else {
            Issue.record("word payload replaced by placeholder")
            return
        }
    }

    @Test("Recalculate updates formulas in place and is a no-op for other kinds")
    func recalculateInPlace() throws {
        var sheet = Worksheet(name: "S", rows: [[1, 2]])
        sheet[1, 3] = Cell(.blank, formula: "A1+B1")
        var doc = OfficeDocument.spreadsheet(Workbook(sheets: [sheet]))
        doc.recalculate()
        guard case .spreadsheet(let book) = doc else {
            Issue.record("spreadsheet payload lost")
            return
        }
        #expect(book.sheets[0][1, 3]?.value == .number(3))

        let original = OfficeDocument.word(WordDocument(blocks: [.paragraph("unchanged")]))
        var word = original
        word.recalculate()
        #expect(word == original)
    }
}

extension PPTPersistDirectoryTests {
    @Test func groupedTableAndNotesHeaders() throws {
        func cell(_ x: UInt32, _ value: String) -> [UInt8] {
            let anchor = PPTFixture.rec(0, 0xF00F, [x, 0, x + 100, 100].flatMap(Bytes.u32))
            let text = value.isEmpty ? [] : PPTFixture.text(type: 4, value)
            return PPTFixture.rec(15, 0xF004, anchor + PPTFixture.rec(15, 0xF00D, text))
        }
        let props = PPTFixture.rec(0x13, 0xF122, Bytes.u16(0x039F) + Bytes.u32(1))
        let group = PPTFixture.rec(15, 0xF004, props) + cell(0, "") + cell(100, "Value")
        let drawing = PPTFixture.rec(15, 0x040C, PPTFixture.rec(15, 0xF003, group))
        let footer = PPTFixture.rec(0x20, 0x0FBA, "Footer".utf16.flatMap(Bytes.u16))
        let hf = PPTFixture.rec(0x3F, 0x0FD9, PPTFixture.rec(0, 0x0FDA, [0, 0, 32, 0]) + footer)
        let noteText = PPTFixture.text(type: 2, "Note") + PPTFixture.text(type: 4, "Side note")
        let notes = PPTFixture.rec(15, 0x03F0, PPTFixture.rec(15, 0x040C, noteText))
        var cfb = CFBContainer()
        let stream = PPTFixture.rec(15, 0x03E8, hf) + PPTFixture.rec(15, 0x03EE, drawing) + notes
        cfb.setStream(Data(stream), atPath: "PowerPoint Document")
        let deck = try PPTFixture.presentation(cfb.serialize())
        let slide = try #require(deck.slides.first)
        #expect(slide.notes?.plainText == "Note\nSide note")
        #expect(slide.plainText().contains("Footer"))
        guard case .table(let element) = slide.elements.first else { Issue.record("Missing table"); return }
        #expect(element.table.rows.first?.cells.map { $0.text.plainText } == ["", "Value"])
    }
}

extension PPTPersistDirectoryTests {
    @Test func dualStorageUsesMatchingPowerPoint97Streams() throws {
        let current = try CFBContainer(data: PPTFixture.incrementallySavedDeck())
        var dual = CFBContainer()
        dual.setStream(Data(repeating: 0, count: 16), atPath: "PowerPoint Document")
        for path in ["PowerPoint Document", "Current User"] {
            dual.setStream(try #require(current.streamData(atPath: path)), atPath: "PP97_DUALSTORAGE/" + path)
        }
        let deck = try PPTFixture.presentation(dual.serialize())
        #expect(deck.slides.map(\.title) == ["Title Y", "Title X"])
    }
}
