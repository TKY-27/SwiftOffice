import Foundation
import SwiftOfficeCore
import SwiftXLSX
import Testing

struct WorksheetInvariantTests {
    private let path = "/xl/worksheets/sheet1.xml"

    private func styledFile(_ format: String, rowStyle: String = "1") throws -> Data {
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "Data")]).data())
        let namespace = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let styles = """
        <styleSheet xmlns="\(namespace)">
          <numFmts count="1"><numFmt numFmtId="164" formatCode="\(format)"/></numFmts>
          <fonts count="1"><font/></fonts><fills count="1"><fill><patternFill patternType="none"/></fill></fills>
          <borders count="1"><border/></borders><cellXfs count="2">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
            <xf numFmtId="164" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
          </cellXfs>
        </styleSheet>
        """
        let xml = """
        <worksheet xmlns="\(namespace)"><sheetData><row r="1" customFormat="1" s="\(rowStyle)">
        <c r="A1"><v>42</v></c><c r="B1" s="0"><v>42</v></c></row></sheetData></worksheet>
        """
        package.setBinaryPart("/xl/styles.xml", data: Data(styles.utf8))
        package.setBinaryPart(path, data: Data(xml.utf8))
        return try package.serialize()
    }

    @Test(arguments: ["-1", "2", "none"])
    func invalidRowStyle(index: String) throws {
        let bytes = try styledFile("0.000", rowStyle: index)
        do {
            _ = try Workbook(data: bytes)
            Issue.record("Expected the invalid row style to be rejected")
        } catch OfficeError.invalidContent(let report) {
            #expect(report.errors.contains { $0.code == "XLSX_INVALID_CELL" })
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        let rows = try StreamingXLSXReader(data: bytes).rows()
        #expect(throws: OfficeError.self) { try rows.nextRow() }
    }

    @Test func explicitDefaultOverridesRowStyle() throws {
        let input = try styledFile("yyyy-mm-dd")
        var book = try Workbook(data: input)
        #expect(book.sheets[0]["A1"]?.displayText(uses1904DateSystem: false) == "1900-02-11")
        #expect(book.sheets[0]["B1"]?.value == .number(42))
        book.sheets[0]["B1"] = 43
        let output = try book.data()
        let root = try #require(try OPCPackage(data: output).xmlPart(path)?.root)
        let row = try #require(root.firstChild(localName: "sheetData")?.firstChild(localName: "row"))
        #expect(row[attribute: "s"] == "1")
        #expect(row.children(localName: "c").first { $0[attribute: "r"] == "B1" }?[attribute: "s"] == "0")
        #expect(try Workbook(data: output).sheets[0]["B1"]?.value == .number(43))
        let first = try #require(try StreamingXLSXReader(data: output).rows().nextRow())
        guard case .date = first.value(atColumn: 1) else {
            Issue.record("Missing inherited date format")
            return
        }
        #expect(first.value(atColumn: 2) == .number(43))
    }

    @Test func copiedCellUsesItsOwnNumberFormat() throws {
        let source = try Workbook(data: styledFile("0.000"))
        var target = try Workbook(data: styledFile("0.0"))
        target.sheets[0]["C2"] = source.sheets[0]["A1"]
        let saved = try #require(try Workbook(data: target.data()).sheets.first)
        #expect(saved["A1"]?.displayText(uses1904DateSystem: false) == "42.0")
        #expect(saved["C2"]?.displayText(uses1904DateSystem: false) == "42.000")
    }

    @Test func newSheetDoesNotReuseDeletedPartOrRelationships() throws {
        let original = Workbook(sheets: [Worksheet(name: "Keep"), Worksheet(name: "Deleted", rows: [["Old"]])])
        var package = try OPCPackage(data: original.data())
        let removed = "/xl/worksheets/sheet2.xml"
        package.addRelationship(from: removed, type: "urn:fixture", target: "../private.xml")
        package.setBinaryPart("/xl/private.xml", data: Data("<old/>".utf8))
        var book = try Workbook(data: package.serialize())
        book.sheets.removeLast()
        book.sheets.append(Worksheet(name: "New", rows: [["Fresh"]]))
        let bytes = try book.data()
        let saved = try OPCPackage(data: bytes)
        let main = "/xl/workbook.xml"
        let paths = saved.relationships(for: main).filter { $0.type.hasSuffix("/worksheet") }.map {
            OPCPackage.resolveTarget($0.target, relativeTo: main)
        }
        #expect(paths.count == 2)
        #expect(!paths.contains(removed))
        for path in paths { #expect(!saved.relationships(for: path).contains { $0.type == "urn:fixture" }) }
        let reopened = try Workbook(data: bytes)
        #expect(reopened.sheets.map(\.name) == ["Keep", "New"])
        #expect(reopened.sheets.last?["A1"]?.value == .text("Fresh"))
    }

    @Test(arguments: ["=A1", "=A1+0"])
    func circularReference(formula: String) {
        var sheet = Worksheet(name: "References")
        sheet["A1"] = Cell(.number(9), formula: formula)
        var book = Workbook(sheets: [sheet])
        book.recalculate()
        #expect(book.sheets[0]["A1"]?.value == .error(.calc))
    }

    @Test func formulaValuesAndBroadcastLimits() {
        var sheet = Worksheet(name: "Values")
        var cell = Cell(.blank)
        cell.formula = "=1+2"
        sheet["B1"] = cell
        let book = Workbook(sheets: [sheet])
        #expect(book.evaluate("FORMULATEXT(B1)") == .text("=1+2"))
        #expect(book.evaluate(#""1.2,3"+0"#) == .error(.value))
        #expect(book.evaluate(#""1,234.5"+0"#) == .number(1234.5))
        #expect(book.evaluate("MAP(SEQUENCE(2049),SEQUENCE(1,2048),LAMBDA(a,b,a+b))") == .error(.num))
        #expect(book.evaluate("IF(SEQUENCE(2049),SEQUENCE(1,2048),0)") == .error(.num))
    }

    @Test(arguments: ["", "</sheetData>", #"<row r="2"><c r="A2"><v>4"#])
    func streamRejectsIncompleteXMLAfterValidRows(tail: String) throws {
        var package = try OPCPackage(data: styledFile("0.00"))
        let source = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        let end = try #require(source.range(of: "</sheetData>"))
        let xml = String(source[..<end.lowerBound]) + tail
        package.setBinaryPart(path, data: Data(xml.utf8))
        let rows = try StreamingXLSXReader(data: package.serialize()).rows()
        #expect(try rows.nextRow()?.value(atColumn: 1) == .number(42))
        #expect(throws: OfficeError.self) { try rows.nextRow() }
    }

    @Test func csvColumnNamedPKIsNotAZipSignature() throws {
        let sheet = try Worksheet(csv: Data("PK,Name\r\n1,Ana\r\n".utf8))
        #expect(sheet["A1"]?.value == .text("PK"))
        #expect(sheet["B1"]?.value == .text("Name"))
        #expect(sheet["B2"]?.value == .text("Ana"))
    }

    private struct Record: Codable, Equatable {
        var id: Int
        var label: String?
        var enabled: Bool
        enum CodingKeys: String, CodingKey { case id = "ID", label, enabled }
    }

    @Test func typedRowsRespectOffsetsHeadersAndMissingFields() throws {
        var sheet = Worksheet(name: "Records")
        try sheet.setCell(.text("Unrelated"), at: "A1")
        try sheet.setCell(.text("Stale"), at: "C4")
        let records = [Record(id: 7, label: "Alpha", enabled: false), Record(id: 8, label: nil, enabled: true)]
        try sheet.insertRows(records, startingAt: "B2")
        #expect(sheet["A1"]?.value == .text("Unrelated"))
        #expect(sheet["B2"]?.value == .text("ID"))
        #expect(sheet["C4"] == nil)
        #expect(sheet["D4"]?.value == .boolean(true))
        try sheet.appendRowSafely([.blank, .number(9), .text("Omega"), .boolean(false)])
        #expect(try sheet.decodeRows(Record.self, headerRow: 2) == records + [Record(id: 9, label: "Omega", enabled: false)])
        try sheet.setCell(.text("ID"), at: "C2")
        #expect(throws: OfficeError.self) { try sheet.decodeRows(Record.self, headerRow: 2) }
    }

    @Test func badValuesAndOutOfBoundsWritesLeaveSheetIntact() throws {
        var sheet = Worksheet(name: "Records", rows: [["Keep"]])
        let original = sheet
        #expect(throws: OfficeError.self) { try sheet.setCell(.number(.infinity), at: "A1") }
        #expect(throws: OfficeError.self) { try sheet.setCell(.number(1), at: "XFE1") }
        #expect(throws: OfficeError.self) { try sheet.appendRowSafely([.number(2), .number(.nan)]) }
        let record = Record(id: 3, label: "Overflow", enabled: true)
        #expect(throws: OfficeError.self) { try sheet.insertRows([record], startingAt: "XFD1") }
        #expect(sheet == original)
        try sheet.setCell(.number(1), at: "A1048576")
        #expect(throws: OfficeError.self) { try sheet.appendRowSafely([.text("Overflow")]) }
        #expect(sheet["A1048576"]?.value == .number(1))
    }

    @Test func dateFormattedNumberBeyondExcelRangeStaysNumeric() throws {
        let namespace = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let styles = """
        <styleSheet xmlns="\(namespace)">
          <numFmts count="1"><numFmt numFmtId="164" formatCode="yyyy-mm-dd"/></numFmts>
          <fonts count="1"><font/></fonts><fills count="1"><fill><patternFill patternType="none"/></fill></fills>
          <borders count="1"><border/></borders><cellXfs count="2">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
            <xf numFmtId="164" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
          </cellXfs>
        </styleSheet>
        """
        let xml = """
        <worksheet xmlns="\(namespace)"><sheetData><row r="1"><c r="A1" s="1"><v>3000000</v></c></row></sheetData></worksheet>
        """
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "Data")]).data())
        package.setBinaryPart("/xl/styles.xml", data: Data(styles.utf8))
        package.setBinaryPart(path, data: Data(xml.utf8))
        let book = try Workbook(data: package.serialize())
        let cell = try #require(book.sheets[0]["A1"])
        #expect(cell.value == .number(3_000_000))
        #expect(cell.style.numberFormat == "yyyy-mm-dd")
        #expect(!book.validate().issues.contains { $0.code == "XLSX_INVALID_NUMBER" })
        let saved = try book.data()
        let reloaded = try #require(try Workbook(data: saved).sheets[0]["A1"])
        #expect(reloaded.value == .number(3_000_000))
        #expect(reloaded.style.numberFormat == "yyyy-mm-dd")
    }

    @Test func rebuiltWorkbookKeepsInheritedParentAlignment() throws {
        let namespace = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let styles = """
        <styleSheet xmlns="\(namespace)">
          <fonts count="1"><font/></fonts><fills count="1"><fill><patternFill patternType="none"/></fill></fills>
          <borders count="1"><border/></borders>
          <cellStyleXfs count="2">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0" applyAlignment="1">
              <alignment horizontal="center" vertical="center"/>
            </xf>
          </cellStyleXfs>
          <cellXfs count="2">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="1"/>
          </cellXfs>
        </styleSheet>
        """
        let xml = """
        <worksheet xmlns="\(namespace)"><sheetData><row r="1"><c r="A1" s="1"><v>1</v></c></row></sheetData></worksheet>
        """
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "Data")]).data())
        package.setBinaryPart("/xl/styles.xml", data: Data(styles.utf8))
        package.setBinaryPart(path, data: Data(xml.utf8))
        let imported = try Workbook(data: package.serialize())
        let importedCell = try #require(imported.sheets[0]["A1"])
        #expect(importedCell.style.alignment == .center)
        #expect(importedCell.style.verticalAlignment == .center)

        let rebuilt = try Workbook(data: Workbook(sheets: imported.sheets).data())
        let rebuiltCell = try #require(rebuilt.sheets[0]["A1"])
        #expect(rebuiltCell.style.alignment == .center)
        #expect(rebuiltCell.style.verticalAlignment == .center)

        let saved = try Workbook(sheets: imported.sheets).data()
        let savedPackage = try OPCPackage(data: saved)
        let sheetRoot = try #require(try savedPackage.xmlPart(path)?.root)
        let savedCell = try #require(
            sheetRoot.firstChild(localName: "sheetData")?
                .children(localName: "row").flatMap { $0.children(localName: "c") }
                .first { $0[attribute: "r"] == "A1" }
        )
        let styleIndex = try #require(savedCell[attribute: "s"].flatMap(Int.init))
        let stylesRoot = try #require(try savedPackage.xmlPart("/xl/styles.xml")?.root)
        let xfs = try #require(stylesRoot.firstChild(localName: "cellXfs")).children(localName: "xf")
        let xf = try #require(xfs.indices.contains(styleIndex) ? xfs[styleIndex] : nil)
        #expect(xf[attribute: "xfId"] == "0")
        #expect(xf[attribute: "applyAlignment"] == "1")
        let alignment = try #require(xf.firstChild(localName: "alignment"))
        #expect(alignment[attribute: "horizontal"] == "center")
        #expect(alignment[attribute: "vertical"] == "center")
    }

    @Test func childXFOmittedApplyFlagsPreserveExplicitFormattingAndRespectParentFlags() throws {
        let namespace = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let styles = """
        <styleSheet xmlns="\(namespace)">
          <fonts count="1"><font/></fonts><fills count="1"><fill><patternFill patternType="none"/></fill></fills>
          <borders count="1"><border/></borders>
          <cellStyleXfs count="3">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0" applyAlignment="1">
              <alignment horizontal="center"/>
            </xf>
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0" applyAlignment="0">
              <alignment horizontal="right"/>
            </xf>
          </cellStyleXfs>
          <cellXfs count="3">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
            <xf numFmtId="14" fontId="0" fillId="0" borderId="0" xfId="1">
              <alignment horizontal="left"/>
            </xf>
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="2"/>
          </cellXfs>
        </styleSheet>
        """
        let xml = """
        <worksheet xmlns="\(namespace)"><sheetData><row r="1">\
        <c r="A1" s="1"><v>45000</v></c><c r="B1" s="2"><v>2</v></c>\
        </row></sheetData></worksheet>
        """
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "Data")]).data())
        package.setBinaryPart("/xl/styles.xml", data: Data(styles.utf8))
        package.setBinaryPart(path, data: Data(xml.utf8))
        let imported = try Workbook(data: package.serialize())
        let first = try #require(imported.sheets[0]["A1"])
        #expect(first.style.numberFormat == "m/d/yy")
        #expect(first.style.alignment == .left)
        let second = try #require(imported.sheets[0]["B1"])
        #expect(second.style.alignment == nil)
        let roundTripped = try Workbook(data: imported.data())
        let reloadedFirst = try #require(roundTripped.sheets[0]["A1"])
        #expect(reloadedFirst.style.numberFormat == "m/d/yy")
        #expect(reloadedFirst.style.alignment == .left)
        #expect(roundTripped.sheets[0]["B1"]?.style.alignment == nil)
    }
}
