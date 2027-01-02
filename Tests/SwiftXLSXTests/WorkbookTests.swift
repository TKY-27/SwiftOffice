import Foundation
import SwiftXLSX
import Testing

@Suite("SpreadsheetML workbooks")
struct WorkbookTests {
    @Test func addressesAndSparseSheets() throws {
        let end = try CellAddress("$xfd$1048576")
        #expect(end.row == 1_048_576 && end.column == 16_384)
        #expect(end.description == "XFD1048576")
        for reference in ["A0", "A01", "XFE1", "1A", "A1048577", "A1:A2", ""] {
            #expect(throws: OfficeError.self) { try CellAddress(reference) }
        }
        #expect(throws: OfficeError.self) { try CellRange("C5:A1") }
        var sheet = Worksheet(name: "遠隔")
        sheet[end] = "far"
        let book = Workbook(sheets: [sheet])
        let saved = try book.data()
        let xml = try #require(try OPCPackage(data: saved).xmlPart("/xl/worksheets/sheet1.xml"))
        #expect(xml.root.firstChild(localName: "sheetData")?.children(localName: "row").count == 1)
        #expect(try Workbook(data: saved).sheets[0][end]?.value == .text("far"))
        // Only populated cells and separators are written, so the far corner of the grid exports.
        #expect(try sheet.csv().hasSuffix(",far"))
        #expect(book.plainText().contains("XFD1048576\tfar"))
    }

    @Test func literalsStylesFormulasAndMerges() throws {
        let header = CellStyle(fontName: "Helvetica", fontSize: 13, fontColor: "FFFFFF",
                               backgroundColor: "#114477", isBold: true, alignment: .center)
        var sheet = Worksheet(name: "販売", rows: [
            [Cell(.text("東京"), style: header), "売上", "確定"],
            [" A&B ", 42, true],
            ["_x0041_\r\n\u{0001}", Cell(.number(84), formula: "=B2*2"), Cell(.error(.na))]
        ])
        sheet.columnWidths[2] = 16.25
        sheet.rowHeights[1] = 28
        sheet.hiddenColumns.insert(3)
        sheet.hiddenRows.insert(3)
        sheet.mergedRanges = [try CellRange("A5:C5")]
        var second = Worksheet(name: "Notes", rows: [["=B2*2"]])
        second.isHidden = true
        let book = Workbook(sheets: [sheet, second])
        let data = try book.data()
        #expect(try OfficeFormat.detect(in: data) == .spreadsheet)
        let package = try OPCPackage(data: data)
        let root = try #require(try package.xmlPart("/xl/worksheets/sheet1.xml")?.root)
        let sheetData = try #require(root.firstChild(localName: "sheetData"))
        let row = try #require(sheetData.children(localName: "row").last)
        let formula = try #require(row.children(localName: "c").first { $0[attribute: "r"] == "B3" })
        #expect(formula.firstChild(localName: "f")?.textContent == "B2*2")
        #expect(formula.firstChild(localName: "v")?.textContent == "84")
        let loaded = try Workbook(data: data)
        #expect(loaded.sheets.map(\.name) == ["販売", "Notes"])
        let first = loaded.sheets[0]
        #expect(first[1, 1]?.style.backgroundColor == "114477")
        #expect(first[1, 1]?.style.isBold == true)
        #expect(first[1, 1]?.style.alignment == .center)
        #expect(first[2, 1]?.value == .text(" A&B "))
        #expect(first[2, 3]?.value == .boolean(true))
        #expect(first[3, 1]?.value == .text("_x0041_\r\n\u{0001}"))
        #expect(first[3, 3]?.value == .error(.na))
        #expect(first.columnWidths[2] == 16.25 && first.rowHeights[1] == 28)
        #expect(first.hiddenColumns == [3] && first.hiddenRows == [3])
        #expect(first.mergedRanges.first?.description == "A5:C5")
        #expect(loaded.sheets[1].isHidden)
        #expect(loaded.sheets[1][1, 1]?.formula == nil)
        let decoded = try JSONDecoder().decode(Workbook.self, from: JSONEncoder().encode(loaded))
        #expect(decoded.sheets[0][3, 2]?.formula == "B2*2")
    }

    @Test func dateSystemsAndLeapYearDiscontinuity() throws {
        for (use1904, expected) in [(false, "25569.5"), (true, "24107.5")] {
            let date = Date(timeIntervalSince1970: 43_200)
            let sheet = Worksheet(name: "Date", rows: [[Cell(.date(date))]])
            let data = try Workbook(sheets: [sheet], uses1904DateSystem: use1904).data()
            let package = try OPCPackage(data: data)
            let xml = try #require(try package.xmlPart("/xl/worksheets/sheet1.xml"))
            #expect(xml.root.firstChild(localName: "sheetData")?.textContent == expected)
            #expect(try Workbook(data: data).sheets[0][1, 1]?.value == .date(date))
        }
        let dates = [59, 60, 61].map { Cell(.number(Double($0)), style: CellStyle(numberFormat: "yyyy-mm-dd")) }
        let sheet = Worksheet(name: "Dates", rows: [dates])
        let result = try Workbook(data: Workbook(sheets: [sheet]).data()).sheets[0]
        #expect(result[1, 1]?.displayText(uses1904DateSystem: false) == "1900-02-28")
        #expect(result[1, 2]?.value == .number(60))
        #expect(result[1, 3]?.displayText(uses1904DateSystem: false) == "1900-03-01")
    }

    @Test func isoDatesWithoutTimezoneKeepTheClock() throws {
        var package = try OPCPackage(data: Workbook().data())
        package.setBinaryPart("/xl/worksheets/sheet1.xml", data: Data("""
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <sheetData><row r="1">
          <c r="A1" t="d"><v>1970-01-01T12:30:15.250</v></c>
          <c r="B1" t="d"><v>1970-01-01T14:30:15+02:00</v></c>
        </row></sheetData></worksheet>
        """.utf8))
        let book = try Workbook(data: package.serialize())
        #expect(book.sheets[0][1, 1]?.value == .date(Date(timeIntervalSince1970: 45_015.25)))
        #expect(book.sheets[0][1, 2]?.value == .date(Date(timeIntervalSince1970: 45_015)))
    }

    @Test func nonstandardPartsSharedStringsAndEditing() throws {
        var package = OPCPackage()
        let rel = OPCNamespaces.relationships
        package.addRelationship(from: "/", type: OPCRelationshipTypes.officeDocument, target: "office/book.xml")
        package.addRelationship(from: "/office/book.xml", type: rel + "/worksheet", target: "../data/tab.xml", preferredId: "foo")
        package.addRelationship(from: "/office/book.xml", type: rel + "/sharedStrings", target: "strings.xml")
        let ns = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        package.setBinaryPart("/office/book.xml", contentType: OPCContentTypes.xlsx + ".main+xml", data: Data("""
        <workbook xmlns="\(ns)" xmlns:r="\(rel)">
          <sheets><sheet name="Input" sheetId="7" r:id="foo"/></sheets>
          <definedNames><definedName name="Tax">Input!$B$1</definedName></definedNames>
        </workbook>
        """.utf8))
        package.setBinaryPart("/office/strings.xml", data: Data("""
        <sst xmlns="\(ns)"><si><r><t>会</t></r><r><t>計</t></r><rPh><t>ignored</t></rPh></si></sst>
        """.utf8))
        package.setBinaryPart("/data/tab.xml", data: Data("""
        <worksheet xmlns="\(ns)"><sheetData><row r="1">
          <c r="A1" t="s"><v>0</v></c><c r="B1"><v>20</v></c>
        </row></sheetData><autoFilter ref="A1:B1"/></worksheet>
        """.utf8))
        package.setBinaryPart("/customXml/item.xml", data: Data("<original/>".utf8))
        var book = try Workbook(data: package.serialize())
        #expect(try book.sheets[0].cell(at: "A1")?.value == .text("会計"))
        try book.sheets[0].set(24, at: "B1")
        let saved = try OPCPackage(data: book.data())
        #expect(saved.partData("/customXml/item.xml") == Data("<original/>".utf8))
        let tab = try #require(try saved.xmlPart("/data/tab.xml")?.root)
        #expect(tab.firstChild(localName: "autoFilter")?[attribute: "ref"] == "A1:B1")
        #expect(tab.firstChild(localName: "sheetData")?.firstChild(localName: "row")?.firstChild(localName: "c")?[attribute: "t"] == "s")
        #expect(try saved.xmlPart("/office/book.xml")?.root.firstChild(localName: "definedNames")?.textContent == "Input!$B$1")
        #expect(try Workbook(data: saved.serialize()).sheets[0][1, 2]?.value == .number(24))
        package.relationshipsByPart["/office/book.xml"]?[0].isExternal = true
        let invalid = try package.serialize()
        #expect(throws: OfficeError.self) { try Workbook(data: invalid) }
    }

    @Test func csvAndEscapedExports() throws {
        let input = "\u{FEFF}\"A,B\",\"x\"\"y\",007,\r\n\"line\r\nbreak\",=1+2,  @cmd,<script>"
        let sheet = try Worksheet(csv: input, options: .init(infersTypes: false))
        #expect(sheet[1, 1]?.value == .text("A,B"))
        #expect(sheet[1, 2]?.value == .text("x\"y"))
        #expect(sheet[1, 3]?.value == .text("007"))
        #expect(sheet[1, 4]?.value == .text(""))
        #expect(sheet[2, 1]?.value == .text("line\r\nbreak"))
        #expect(sheet[2, 2]?.formula == nil)
        #expect(try sheet.csv().contains("'=1+2,'  @cmd"))
        let raw = try sheet.csv(options: .init(formulaEscaping: .none))
        #expect(try Worksheet(csv: raw, options: .init(infersTypes: false)).cells == sheet.cells)
        #expect(throws: OfficeError.invalidCSV) { try Worksheet(csv: "\"bad") }
        #expect(throws: OfficeError.invalidCSV) { try Worksheet(csv: "\"bad\"tail") }
        let book = Workbook(sheets: [sheet])
        #expect(try book.html().contains("&lt;script&gt;"))
        #expect(try !book.html().contains("<script>"))
        #expect(book.markdown().contains("line<br>break"))
    }

    @Test func validation() throws {
        #expect(throws: OfficeError.self) { try Workbook(sheets: []).data() }
        let names = ["Sheet", "sheet"].map { Worksheet(name: $0) }
        #expect(throws: OfficeError.invalidSheetName("sheet")) { try Workbook(sheets: names).data() }
        let sheet = Worksheet(name: "Values", rows: [[Cell(.number(.infinity))]])
        #expect(throws: OfficeError.self) { try Workbook(sheets: [sheet]).data() }
        let remote = try #require(URL(string: "https://example.invalid/book.xlsx"))
        #expect(throws: OfficeError.self) { try Workbook(contentsOf: remote) }
    }
}
