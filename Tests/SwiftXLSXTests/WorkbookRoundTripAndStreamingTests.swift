import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftXLSX

@Suite("Workbook round trips, styles, pivots, streaming and delimited text")
struct WorkbookRoundTripAndStreamingTests {
    @Test func conditionalFormattingSelectionStrValueSharedFormulasAndLegacyCSEArrays() throws {
        var base = Workbook(sheets: [Worksheet(name: "S1")])
        base.sheets[0]["C2"] = Cell(.text(" padded "), formula: "IF(1,\" padded \",\"\")")
        base.sheets[0].freezePane = WorksheetFreezePane(frozenRows: 1, frozenColumns: 2)
        base.sheets[0].conditionalFormats = [
            ConditionalFormatRule(ranges: [try CellRange("A1:A5")], type: .blanks, priority: 1),
            ConditionalFormatRule(ranges: [try CellRange("A1:A5")], type: .notBlanks, priority: 2),
            ConditionalFormatRule(ranges: [try CellRange("B1:B5")], type: .aboveAverage, priority: 3, isBottom: true)
        ]
        var pkg = try OPCPackage(data: base.data())
        let wsXML1 = String(decoding: try #require(pkg.partData("/xl/worksheets/sheet1.xml")), as: UTF8.self)
        #expect(!wsXML1.contains("<v xml:space=\"preserve\">"))
        #expect(wsXML1.contains("type=\"containsBlanks\""))
        #expect(wsXML1.contains("LEN(TRIM(A1))=0"))
        #expect(wsXML1.contains("type=\"notContainsBlanks\""))
        #expect(wsXML1.contains("aboveAverage=\"0\""))
        #expect(!wsXML1.contains("bottom=\"1\""))

        // Inject topLeftCell, multi-selection, out-of-order shared formulas, and legacy CSE t="array"
        pkg.setBinaryPart(
            "/xl/worksheets/sheet1.xml",
            contentType: "application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml",
            data: Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
              <sheetViews>
                <sheetView workbookViewId="0" topLeftCell="A5">
                  <pane xSplit="2" ySplit="1" topLeftCell="C2" activePane="bottomRight" state="frozen"/>
                  <selection pane="topRight" activeCell="C1" sqref="C1"/>
                  <selection pane="bottomRight" activeCell="C2" sqref="C2"/>
                </sheetView>
              </sheetViews>
              <sheetData>
                <row r="2">
                  <c r="A2"><v>5</v></c>
                  <c r="B2"><f t="shared" si="0"/><v>10</v></c>
                  <c r="D2"><f t="array" ref="D2">SUM(A2:A3*2)</f><v>26</v></c>
                </row>
                <row r="3">
                  <c r="A3"><v>8</v></c>
                  <c r="B3"><f t="shared" ref="B2:B3" si="0">A3*2</f><v>16</v></c>
                  <c r="E3"><f t="array" ref="E3:E4">A2:A3*3</f><v>15</v></c>
                </row>
                <row r="4"><c r="E4"><v>24</v></c></row>
              </sheetData>
              <conditionalFormatting sqref="A2:A3">
                <cfRule type="aboveAverage" priority="1" aboveAverage="0"/>
                <cfRule type="containsBlanks" priority="2"><formula>LEN(TRIM(A2))=0</formula></cfRule>
              </conditionalFormatting>
            </worksheet>
            """.utf8)
        )
        let rawBytes = try pkg.serialize()

        // Verify out-of-order shared formula in BOTH Workbook and StreamingXLSXReader
        var wb = try Workbook(data: rawBytes)
        #expect(wb.sheets[0]["B2"]?.formula == "A2*2")
        #expect(wb.sheets[0]["B3"]?.formula == "A3*2")
        #expect(wb.sheets[0]["E4"]?.isSpilledValue == false)
        #expect(wb.sheets[0].conditionalFormats[0].isBottom == true)
        #expect(wb.sheets[0].conditionalFormats[1].type == .blanks)

        let sr = try StreamingXLSXReader(data: rawBytes)
        var sRows: [StreamingRow] = []
        try sr.forEachRow(ofSheetAt: 0) { sRows.append($0); return true }
        #expect(sRows[0].formula(atColumn: 2) == "A2*2")
        #expect(sRows[1].formula(atColumn: 2) == "A3*2")

        // Edit legacy CSE cached values and freezePane; ensure no XLDAPR metadata/cm injected & stale selections stripped
        wb.sheets[0]["D2"]?.value = .number(26.5)
        wb.sheets[0]["E3"]?.value = .number(15.5)
        wb.sheets[0].freezePane = WorksheetFreezePane(frozenRows: 1, frozenColumns: 0)
        let cseBytes = try wb.data()
        try Self.dumpXSD(base.data(), name: "cf_blanks_above_avg.xlsx")
        try Self.dumpXSD(cseBytes, name: "cse_and_selection.xlsx")
        let outPkg = try OPCPackage(data: cseBytes)
        #expect(!outPkg.hasPart("/xl/metadata.xml"))
        let wsOut = String(decoding: try #require(outPkg.partData("/xl/worksheets/sheet1.xml")), as: UTF8.self)
        #expect(wsOut.contains("topLeftCell=\"A5\""))
        #expect(!wsOut.contains("pane=\"bottomRight\""))
        #expect(!wsOut.contains("pane=\"topRight\""))
        #expect(wsOut.contains("<f t=\"array\" ref=\"D2\">SUM(A2:A3*2)</f>"))
        #expect(wsOut.contains("<f t=\"array\" ref=\"E3:E4\">A2:A3*3</f>"))
        #expect(!wsOut.contains("cm=\"1\""))
    }

    @Test func stylesProvenanceDiagonalBordersProtectionDefinedNameAttrsAndRichTextReplace() throws {
        #expect(CellBorderLineStyle.allCases.count == 14)
        let diagBorders = SwiftXLSX.CellBorders(
            top: CellBorderEdge(style: .dashDot, color: "112233"),
            diagonal: CellBorderEdge(style: .mediumDashed, color: "445566"),
            hasDiagonalUp: true,
            hasDiagonalDown: true
        )
        let typedBorders: SwiftXLSX.CellBorders = diagBorders
        #expect(!typedBorders.isEmpty)

        let pkg = try Self.makeStyledFixturePackage()
        var wb = try Workbook(data: pkg.serialize())
        #expect(wb.sheets[0]["C1"]?.style.borders?.left?.style == .slantDashDot)
        #expect(wb.sheets[0]["C1"]?.style.borders?.diagonal?.style == .dashDotDot)
        #expect(wb.sheets[0]["C1"]?.style.borders?.hasDiagonalUp == true)
        #expect(wb.sheets[0]["C1"]?.style.protection == CellProtection(isLocked: false, isHidden: true))

        wb.sheets[0]["A1"]?.style.isBold = true
        wb.sheets[0]["E1"] = Cell(.text("CopiedGrad"), style: wb.sheets[0]["B1"]!.style)
        wb.sheets[0]["F1"] = Cell(.text("CopiedDiag"), style: wb.sheets[0]["C1"]!.style)
        wb.definedNames["Added"] = "42"
        #expect(wb.replaceText("{{USER}}", with: "Akira") == 1)

        let savedBytes = try wb.data()
        try Self.dumpXSD(savedBytes, name: "styled_and_richtext.xlsx")
        let savedPkg = try OPCPackage(data: savedBytes)
        let stylesOut = String(decoding: try #require(savedPkg.partData("/xl/styles.xml")), as: UTF8.self)
        #expect(stylesOut.contains("gradientFill"))
        #expect(stylesOut.contains("charset val=\"128\""))
        #expect(stylesOut.contains("vertAlign val=\"superscript\""))
        #expect(stylesOut.contains("theme=\"4\""))
        let wsOut = String(decoding: try #require(savedPkg.partData("/xl/worksheets/sheet1.xml")), as: UTF8.self)
        #expect(wsOut.contains("<c r=\"E1\" s=\"2\""))
        #expect(wsOut.contains("<c r=\"F1\" s=\"3\""))
        let wbOut = String(decoding: try #require(savedPkg.partData("/xl/workbook.xml")), as: UTF8.self)
        #expect(wbOut.contains("comment=\"Annual rate\""))
        let sstOut = String(decoding: try #require(savedPkg.partData("/xl/sharedStrings.xml")), as: UTF8.self)
        #expect(sstOut.contains("<b/><color rgb=\"FFFF0000\"/></rPr><t>Hello Akira</t>"))
        #expect(sstOut.contains("<i/></rPr><t>!</t>"))
    }

    @Test func tableBackedPivotVMLFormButtonDrawingShapesTableStyleAndMediaGC() throws {
        let png = try #require(Data(
            base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        ))
        let pkg = try Self.makeExtrasFixturePackage(png: png)
        var wb = try Workbook(data: pkg.serialize())
        #expect(wb.sheets[0].drawings.count == 1)
        #expect(wb.pivotTables.count == 1)
        #expect(wb.pivotTables[0].valueFields[0].numberFormat == "#,##0.00")

        try wb.refreshPivotTables()
        #expect(wb.sheets[0]["F2"]?.value == .number(50))
        #expect(wb.sheets[0]["F2"]?.style.numberFormat == "#,##0.00")

        wb.sheets[0].comments[try CellAddress("B1")] = CellComment(author: "B", text: "NewNote")
        wb.sheets[0].drawings.removeAll()
        wb.sheets[0].addPicture(
            ImageAsset(data: png, formatHint: .png),
            at: try CellAddress("G1"),
            size: OfficeSize(width: .pt(40), height: .pt(40))
        )
        wb.sheets[0].tables[0].name = "DeptTblRenamed"

        let extrasBytes = try wb.data()
        try Self.dumpXSD(extrasBytes, name: "pivot_vml_drawing_table.xlsx")
        let outPkg = try OPCPackage(data: extrasBytes)
        // Old image1.png was unreferenced after removing original picture, so media GC purged it
        #expect(!outPkg.hasPart("/xl/media/image1.png"))
        #expect(outPkg.partPaths.contains { $0.hasPrefix("/xl/media/image") })

        let vmlPath = try #require(outPkg.partPaths.first { $0.hasSuffix(".vml") })
        let vmlOut = String(decoding: try #require(outPkg.partData(vmlPath)), as: UTF8.self)
        #expect(vmlOut.contains("ObjectType=\"Button\""))
        #expect(vmlOut.contains("ObjectType=\"Note\""))

        let drwPath = try #require(outPkg.partPaths.first { $0.hasPrefix("/xl/drawings/drawing") && $0.hasSuffix(".xml") })
        let drwOut = String(decoding: try #require(outPkg.partData(drwPath)), as: UTF8.self)
        #expect(drwOut.contains("CalloutBox"))

        let tblPath = try #require(outPkg.partPaths.first { $0.hasPrefix("/xl/tables/table") })
        let tblOut = String(decoding: try #require(outPkg.partData(tblPath)), as: UTF8.self)
        #expect(tblOut.contains("TableStyleDark9"))
        #expect(tblOut.contains("totalsRowFunction=\"sum\""))

        let ptOut = String(decoding: try #require(outPkg.partData("/xl/pivotTables/pivotTable1.xml")), as: UTF8.self)
        #expect(ptOut.contains("firstHeaderRow=\"0\" firstDataRow=\"1\""))
        #expect(ptOut.contains("numFmtId=\"4\""))
    }

    @Test func importedSheetNamesCountExcelEscapesAsOneUTF16Unit() throws {
        let name = String(repeating: "a", count: 30) + "_x000a_"
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "Original")]).data())
        let path = "/xl/workbook.xml"
        let original = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        let escaped = original.replacingOccurrences(of: "Original", with: name)
        package.setBinaryPart(path, contentType: nil, data: Data(escaped.utf8))
        var book = try Workbook(data: package.serialize())
        #expect(book.validate().errors.isEmpty)
        let saved = try OPCPackage(data: book.data())
        #expect(String(decoding: try #require(saved.partData(path)), as: UTF8.self).contains(name))
        book.sheets[0].name = "a" + name
        #expect(book.validate().errors.contains { $0.code == "XLSX_SHEET_NAME_TOO_LONG" })
        #expect(throws: OfficeError.self) { try book.data() }
    }

    @Test func workbookValidatorSheetNamesOverlappingTablesAndCrossSheetBounds() throws {
        var s1 = Worksheet(name: "Line1\nLine2")
        s1["A1"] = Cell(.number(25))
        s1.tables = [
            SpreadsheetTable(name: "T1", sheetName: "Line1\nLine2", range: try CellRange("A1:B3"), columnNames: ["A", "B"]),
            SpreadsheetTable(name: "T2", sheetName: "Line1\nLine2", range: try CellRange("B2:C4"), columnNames: ["B", "C"])
        ]
        s1.dataValidations = [
            DataValidation(
                ranges: [try CellRange("A1:A1")],
                type: .whole,
                operator: .lessThanOrEqual,
                formula1: "MaxAllowed"
            )
        ]
        var s2 = Worksheet(name: "History")
        s2["B2"] = Cell(.number(10))
        let wb = Workbook(sheets: [s1, s2], definedNames: ["MaxAllowed": "History!$B$2"])
        let codes = Set(wb.validate().issues.map(\.code))
        #expect(codes.contains("XLSX_INVALID_SHEET_NAME"))
        #expect(codes.contains("XLSX_OVERLAPPING_TABLES"))
        #expect(wb.validate().issues.contains { $0.code == "XLSX_DATA_VALIDATION_VIOLATION" && $0.severity == .warning })
    }

    @Test func streamingValidationCR64KBSurrogateAndDelimitedTextBOMCombiningInjection() throws {
        func requireSendable<T: Sendable>(_: T.Type) {}
        requireSendable(StreamingXLSXWriter.self)
        requireSendable(StreamingRowStream.self)

        #expect(throws: OfficeError.self) {
            let w = StreamingXLSXWriter(sheetName: "History") { _ in }
            try w.finish()
        }
        var chunks: [Data] = []
        let writer = StreamingXLSXWriter(sheetName: "Valid") { chunks.append($0) }
        #expect(throws: OfficeError.self) {
            try writer.writeRow([StreamingCell(column: 20_000, value: .number(1), formula: nil)])
        }
        #expect(throws: OfficeError.self) {
            try writer.writeRow([StreamingCell(column: 2, value: .number(1)), StreamingCell(column: 1, value: .number(2))])
        }
        try writer.writeRow([StreamingCell(column: 1, value: .text("A\rB\nC_x0041_"), formula: nil)], rowIndex: 2)
        #expect(throws: OfficeError.self) {
            try writer.writeRow([StreamingCell(column: 1, value: .number(9), formula: nil)], rowIndex: 1)
        }
        try writer.finish()

        let streamed = chunks.reduce(into: Data()) { $0.append($1) }
        try Self.dumpXSD(streamed, name: "streamed.xlsx")
        let sr = try StreamingXLSXReader(data: streamed)
        var outText = ""
        try sr.forEachRow(ofSheetAt: 0) { outText = $0.value(atColumn: 1).stringValue ?? ""; return true }
        #expect(outText == "A\rB\nC_x0041_")

        // 64KB chunk boundary straddle across surrogate pair _xD83D__xDE00_, raw CRLF -> LF, and uppercase _X000A_
        let straddleZip = try Self.make64KBStraddleArchive()
        let straddleReader = try StreamingXLSXReader(data: straddleZip)
        let straddleWB = try Workbook(data: straddleZip)
        var streamedRow: StreamingRow?
        try straddleReader.forEachRow(ofSheetAt: 0) { streamedRow = $0; return true }
        let row = try #require(streamedRow)
        let srText = try #require(row.value(atColumn: 1).stringValue)
        let wbCell = try #require(straddleWB.sheets[0]["A1"])
        let wbText = try #require(wbCell.value.stringValue)
        #expect(srText == wbText)
        #expect(srText.hasSuffix("😀\r\n_X000A_END"))

        // DelimitedTextCodec: String BOM, combining mark after ',' and '"', and formula injection vs signed numbers
        let bomSheet = try Worksheet(csv: "\u{FEFF}\"Alice, Jr.\",100\r\nBob,-123.45")
        #expect(bomSheet["A1"]?.value == .text("Alice, Jr."))
        #expect(bomSheet["B1"]?.value == .number(100))

        let combSheet = try Worksheet(csv: "a,\u{0301}b\r\n\"\u{0301}x,y\",z")
        #expect(combSheet["A1"]?.value == .text("a"))
        #expect(combSheet["B1"]?.value == .text("\u{0301}b"))
        #expect(combSheet["A2"]?.value == .text("\u{0301}x,y"))
        #expect(combSheet["B2"]?.value == .text("z"))

        var inj = try Worksheet(csv: "Item,Amount\r\nRefund,-123.45\r\nPad, -42.5\r\nGain,+45.6", options: .init(infersTypes: false))
        inj["C1"] = Cell(.text(" =CMD()"))
        inj["C2"] = Cell(.text("\n=CMD()"))
        inj["C3"] = Cell(.text("＝SUM(A1:A5)"))
        let exported = try inj.csv(options: .init(formulaEscaping: .formulasOnly))
        #expect(exported.contains("Refund,-123.45"))
        #expect(exported.contains("Pad, -42.5"))
        #expect(exported.contains("Gain,+45.6"))
        #expect(exported.contains("' =CMD()"))
        #expect(exported.contains("\"'\n=CMD()\""))
        #expect(exported.contains("'＝SUM(A1:A5)"))
    }
}

private extension WorkbookRoundTripAndStreamingTests {
    static func dumpXSD(_ data: Data, name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["SWIFTOFFICE_XSD_DUMP_DIR"], !dir.isEmpty else {
            return
        }
        let dirURL = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        try data.write(to: dirURL.appendingPathComponent(name))
    }

    static func make64KBStraddleArchive() throws -> Data {
        var sst = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<sst xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
        var siCount = 0
        let padItem = "<si><t>" + String(repeating: "P", count: 90) + "</t></si>"
        while sst.utf8.count + 140 < 65_520 {
            sst += padItem
            siCount += 1
        }
        let gap = 65_536 - sst.utf8.count - "<si><t>".utf8.count
        let prefix = String(repeating: "X", count: max(0, gap - 5))
        sst += "<si><t>" + prefix + "_xd83d__xDE00__x000d_\r\n_X000A_END</t></si></sst>"
        let targetIdx = siCount

        let ws = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>"
            + "<row r=\"1\"><c r=\"A1\" t=\"s\"><v>\(targetIdx)</v></c></row></sheetData></worksheet>"
        var pkg = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "S")]).data())
        pkg.setBinaryPart(
            "/xl/sharedStrings.xml",
            contentType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml",
            data: Data(sst.utf8)
        )
        _ = pkg.addRelationship(
            from: "/xl/workbook.xml",
            type: OPCNamespaces.relationships + "/sharedStrings",
            target: "sharedStrings.xml"
        )
        pkg.setBinaryPart(
            "/xl/worksheets/sheet1.xml",
            contentType: "application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml",
            data: Data(ws.utf8)
        )
        return try pkg.serialize()
    }

    static func makeStyledFixturePackage() throws -> OPCPackage {
        var pkg = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "Styled")]).data())
        let relNS = OPCNamespaces.relationships
        let smlType = "application/vnd.openxmlformats-officedocument.spreadsheetml."
        pkg.setBinaryPart("/xl/styles.xml", contentType: smlType + "styles+xml", data: Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <fonts count="2">
            <font><sz val="11"/><name val="Calibri"/></font>
            <font>
              <sz val="12"/><color theme="4" tint="0.39997558519241921"/>
              <name val="Yu Gothic"/><family val="2"/><charset val="128"/><vertAlign val="superscript"/>
            </font>
          </fonts>
          <fills count="4">
            <fill><patternFill patternType="none"/></fill>
            <fill><patternFill patternType="gray125"/></fill>
            <fill>
              <gradientFill degree="90">
                <stop position="0"><color rgb="FFFF0000"/></stop>
                <stop position="1"><color rgb="FF0000FF"/></stop>
              </gradientFill>
            </fill>
            <fill><patternFill patternType="lightGray"><fgColor rgb="FF112233"/></patternFill></fill>
          </fills>
          <borders count="2">
            <border><left/><right/><top/><bottom/><diagonal/></border>
            <border diagonalUp="1">
              <left style="slantDashDot"><color rgb="FF00AA00"/></left>
              <right/><top/><bottom/>
              <diagonal style="dashDotDot"><color rgb="FFAA00AA"/></diagonal>
            </border>
          </borders>
          <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
          <cellXfs count="4">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
            <xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/>
            <xf numFmtId="0" fontId="0" fillId="2" borderId="0" xfId="0" applyFill="1"/>
            <xf numFmtId="0" fontId="0" fillId="3" borderId="1" xfId="0"
                applyFill="1" applyBorder="1" applyProtection="1">
              <protection locked="0" hidden="1"/>
            </xf>
          </cellXfs>
        </styleSheet>
        """.utf8))
        pkg.setBinaryPart("/xl/sharedStrings.xml", contentType: smlType + "sharedStrings+xml", data: Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="1" uniqueCount="1">
          <si>
            <r><rPr><b/><color rgb="FFFF0000"/></rPr><t>Hello {{USER}}</t></r>
            <r><rPr><i/></rPr><t>!</t></r>
          </si>
        </sst>
        """.utf8))
        _ = pkg.addRelationship(from: "/xl/workbook.xml", type: relNS + "/sharedStrings", target: "sharedStrings.xml")
        let sRid = pkg.relationships(for: "/xl/workbook.xml").first { $0.type.hasSuffix("/worksheet") }!.id
        pkg.setBinaryPart("/xl/workbook.xml", contentType: smlType + "sheet.main+xml", data: Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="\(relNS)">
          <sheets><sheet name="Styled" sheetId="1" r:id="\(sRid)"/></sheets>
          <definedNames>
            <definedName name="Rate" comment="Annual rate" help="HelpText">0.05</definedName>
          </definedNames>
        </workbook>
        """.utf8))
        pkg.setBinaryPart("/xl/worksheets/sheet1.xml", contentType: smlType + "worksheet+xml", data: Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1">
              <c r="A1" s="1"><v>1</v></c>
              <c r="B1" s="2"><v>2</v></c>
              <c r="C1" s="3"><v>3</v></c>
              <c r="D1" t="s"><v>0</v></c>
            </row>
          </sheetData>
        </worksheet>
        """.utf8))
        return pkg
    }

    static func makeExtrasFixturePackage(png: Data) throws -> OPCPackage {
        let base = Workbook(sheets: [Worksheet(name: "Data", rows: [["Dept", "Amt"], ["Eng", 50], ["Ops", 30]])])
        var pkg = try OPCPackage(data: base.data())
        let relNS = OPCNamespaces.relationships
        let smlType = "application/vnd.openxmlformats-officedocument.spreadsheetml."
        pkg.setBinaryPart("/xl/tables/table1.xml", contentType: smlType + "table+xml", data: Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <table xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
               id="1" name="DeptTbl" displayName="DeptTbl" ref="A1:B4" headerRowCount="1" totalsRowCount="1">
          <autoFilter ref="A1:B3"/>
          <tableColumns count="2">
            <tableColumn id="1" name="Dept" totalsRowLabel="Total"/>
            <tableColumn id="2" name="Amt" totalsRowFunction="sum"/>
          </tableColumns>
          <tableStyleInfo name="TableStyleDark9" showFirstColumn="1" showLastColumn="0"
                          showRowStripes="1" showColumnStripes="1"/>
        </table>
        """.utf8))
        _ = pkg.addRelationship(
            from: "/xl/worksheets/sheet1.xml", type: relNS + "/table",
            target: "../tables/table1.xml", preferredId: "rIdT1"
        )
        pkg.setBinaryPart("/xl/media/image1.png", contentType: "image/png", data: png)
        _ = pkg.addRelationship(
            from: "/xl/drawings/drawing1.xml", type: relNS + "/image",
            target: "../media/image1.png", preferredId: "rIdImg1"
        )
        pkg.setBinaryPart(
            "/xl/drawings/drawing1.xml",
            contentType: "application/vnd.openxmlformats-officedocument.drawing+xml",
            data: Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <xdr:wsDr xmlns:xdr="http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing"
                      xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="\(relNS)">
              <xdr:absoluteAnchor>
                <xdr:pos x="100000" y="100000"/><xdr:ext cx="500000" cy="500000"/>
                <xdr:pic>
                  <xdr:nvPicPr><xdr:cNvPr id="2" name="AbsPic"/><xdr:cNvPicPr/></xdr:nvPicPr>
                  <xdr:blipFill><a:blip r:embed="rIdImg1"/><a:stretch><a:fillRect/></a:stretch></xdr:blipFill>
                  <xdr:spPr><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></xdr:spPr>
                </xdr:pic>
                <xdr:clientData/>
              </xdr:absoluteAnchor>
              <xdr:twoCellAnchor>
                <xdr:from><xdr:col>3</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>1</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from>
                <xdr:to><xdr:col>5</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>4</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:to>
                <xdr:sp>
                  <xdr:nvSpPr><xdr:cNvPr id="3" name="CalloutBox"/><xdr:cNvSpPr/></xdr:nvSpPr>
                  <xdr:spPr><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></xdr:spPr>
                </xdr:sp>
                <xdr:clientData/>
              </xdr:twoCellAnchor>
            </xdr:wsDr>
            """.utf8)
        )
        _ = pkg.addRelationship(
            from: "/xl/worksheets/sheet1.xml", type: relNS + "/drawing",
            target: "../drawings/drawing1.xml", preferredId: "rIdDrw1"
        )
        try attachCommentsVMLAndPivot(into: &pkg, relNS: relNS)
        return pkg
    }

    static func attachCommentsVMLAndPivot(into pkg: inout OPCPackage, relNS: String) throws {
        pkg.setBinaryPart(
            "/xl/comments1.xml",
            contentType: "application/vnd.openxmlformats-officedocument.spreadsheetml.comments+xml",
            data: Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <comments xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
              <authors><author>A</author></authors>
              <commentList><comment ref="A1" authorId="0"><text><t>OrigNote</t></text></comment></commentList>
            </comments>
            """.utf8)
        )
        pkg.setBinaryPart(
            "/xl/drawings/vmlDrawing1.vml",
            defaultExtensionType: ("vml", "application/vnd.openxmlformats-officedocument.vmlDrawing"),
            data: Data("""
            <xml xmlns:v="urn:schemas-microsoft-com:vml" xmlns:o="urn:schemas-microsoft-com:office:office"
                 xmlns:x="urn:schemas-microsoft-com:office:excel">
              <v:shape id="_x0000_s1025" type="#_x0000_t201">
                <x:ClientData ObjectType="Button"><x:Anchor>2, 0, 1, 0, 4, 0, 2, 0</x:Anchor></x:ClientData>
              </v:shape>
              <v:shape id="_x0000_s1026" type="#_x0000_t202">
                <x:ClientData ObjectType="Note"><x:Row>0</x:Row><x:Column>0</x:Column></x:ClientData>
              </v:shape>
            </xml>
            """.utf8)
        )
        _ = pkg.addRelationship(from: "/xl/worksheets/sheet1.xml", type: relNS + "/comments", target: "../comments1.xml")
        _ = pkg.addRelationship(
            from: "/xl/worksheets/sheet1.xml", type: relNS + "/vmlDrawing",
            target: "../drawings/vmlDrawing1.vml", preferredId: "rIdV1"
        )
        attachPivotAndSheetXML(into: &pkg, relNS: relNS)
    }

    static func attachPivotAndSheetXML(into pkg: inout OPCPackage, relNS: String) {
        let smlType = "application/vnd.openxmlformats-officedocument.spreadsheetml."
        pkg.setBinaryPart("/xl/pivotCache/pivotCacheDefinition1.xml", contentType: smlType + "pivotCacheDefinition+xml", data: Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <pivotCacheDefinition xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
                              refreshedVersion="6" createdVersion="6" recordCount="2">
          <cacheSource type="worksheet"><worksheetSource name="DeptTbl"/></cacheSource>
          <cacheFields count="2">
            <cacheField name="Dept" numFmtId="0">
              <sharedItems count="2"><s v="Eng"/><s v="Ops"/></sharedItems>
            </cacheField>
            <cacheField name="Amt" numFmtId="0">
              <sharedItems containsString="0" containsNumber="1" count="2"><n v="30"/><n v="50"/></sharedItems>
            </cacheField>
          </cacheFields>
        </pivotCacheDefinition>
        """.utf8))
        pkg.setBinaryPart("/xl/pivotTables/pivotTable1.xml", contentType: smlType + "pivotTable+xml", data: Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <pivotTableDefinition xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" name="TblBackedPivot" cacheId="1">
          <location ref="E1:F3" firstHeaderRow="0" firstDataRow="1" firstDataCol="1"/>
          <pivotFields count="2">
            <pivotField axis="axisRow" showAll="0"><items count="2"><item x="0"/><item x="1"/></items></pivotField>
            <pivotField dataField="1" showAll="0"/>
          </pivotFields>
          <rowFields count="1"><field x="0"/></rowFields>
          <rowItems count="2"><i><x v="0"/></i><i><x v="1"/></i></rowItems>
          <colItems count="1"><i/></colItems>
          <dataFields count="1"><dataField name="Sum of Amt" fld="1" subtotal="sum" numFmtId="4"/></dataFields>
        </pivotTableDefinition>
        """.utf8))
        _ = pkg.addRelationship(
            from: "/xl/workbook.xml", type: relNS + "/pivotCacheDefinition",
            target: "pivotCache/pivotCacheDefinition1.xml", preferredId: "rIdPC1"
        )
        _ = pkg.addRelationship(
            from: "/xl/pivotTables/pivotTable1.xml", type: relNS + "/pivotCacheDefinition",
            target: "../pivotCache/pivotCacheDefinition1.xml", preferredId: "rId1"
        )
        _ = pkg.addRelationship(
            from: "/xl/worksheets/sheet1.xml", type: relNS + "/pivotTable",
            target: "../pivotTables/pivotTable1.xml"
        )
        let sRid = pkg.relationships(for: "/xl/workbook.xml").first { $0.type.hasSuffix("/worksheet") }!.id
        pkg.setBinaryPart(
            "/xl/workbook.xml",
            contentType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml",
            data: Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="\(relNS)">
              <sheets><sheet name="Data" sheetId="1" r:id="\(sRid)"/></sheets>
              <pivotCaches><pivotCache cacheId="1" r:id="rIdPC1"/></pivotCaches>
            </workbook>
            """.utf8)
        )
        pkg.setBinaryPart(
            "/xl/worksheets/sheet1.xml",
            contentType: "application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml",
            data: Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="\(relNS)">
              <sheetData>
                <row r="1"><c r="A1" t="inlineStr"><is><t>Dept</t></is></c><c r="B1" t="inlineStr"><is><t>Amt</t></is></c></row>
                <row r="2"><c r="A2" t="inlineStr"><is><t>Eng</t></is></c><c r="B2"><v>50</v></c></row>
                <row r="3"><c r="A3" t="inlineStr"><is><t>Ops</t></is></c><c r="B3"><v>30</v></c></row>
                <row r="4"><c r="A4" t="inlineStr"><is><t>Total</t></is></c><c r="B4"><v>80</v></c></row>
              </sheetData>
              <drawing r:id="rIdDrw1"/>
              <legacyDrawing r:id="rIdV1"/>
              <tableParts count="1"><tablePart r:id="rIdT1"/></tableParts>
            </worksheet>
            """.utf8)
        )
    }

    @Test("1-row header-only A1:B1 PivotTable builds, refreshes, and round-trips without ClosedRange trap")
    func singleRowHeaderOnlyPivotTableBuildRefreshAndRoundTrip() throws {
        let sheet = Worksheet(name: "HeadersOnly", rows: [["Region", "Revenue"]])
        let pivot = PivotTable(
            name: "EmptyPivot",
            sourceSheetName: "HeadersOnly",
            sourceRange: try CellRange("A1:B1"),
            targetSheetName: "HeadersOnly",
            targetOrigin: try CellAddress("D1"),
            rowFields: ["Region"],
            valueFields: [.init(sourceColumn: "Revenue", aggregation: .sum)],
            showsColumnGrandTotals: false
        )
        var workbook = Workbook(sheets: [sheet], pivotTables: [pivot])
        try PivotTableEngine.refresh(pivot, in: &workbook)

        let bytes = try workbook.data()
        let reopened = try Workbook(data: bytes)
        #expect(reopened.pivotTables.count == 1)
        #expect(reopened.pivotTables[0].name == "EmptyPivot")
        #expect(reopened.pivotTables[0].sourceRange == pivot.sourceRange)
        #expect(reopened.pivotTables[0].rowFields == ["Region"])
        #expect(reopened.pivotTables[0].valueFields.map(\.sourceColumn) == ["Revenue"])
    }
}

extension WorkbookRoundTripAndStreamingTests {
    @Test("Opaque module tabs with empty relationship IDs keep their place and visibility")
    func moduleTabs() throws {
        let path = "/xl/workbook.xml"
        var pkg = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "Data")]).data())
        let xml = String(decoding: try #require(pkg.partData(path)), as: UTF8.self)
        let module = #"<sheet name="Module1" sheetId="9" state="veryHidden" r:id=""/><sheet name="Module2" sheetId="10" r:id=""/>"#
        pkg.parts[path] = Data(xml.replacingOccurrences(of: "</sheets>", with: module + "</sheets>").utf8)
        var wb = try Workbook(data: pkg.serialize())
        #expect(wb.sheets.map(\.name) == ["Data"])
        wb.sheets[0]["B1"] = 8
        let output = try OPCPackage(data: wb.data())
        #expect(String(decoding: try #require(output.partData(path)), as: UTF8.self).contains(module))
        pkg.parts[path] = Data(xml.replacingOccurrences(of: "</sheets>", with: module.replacingOccurrences(
            of: "r:id=\"\"", with: "r:id=\"missing\""
        ) + "</sheets>").utf8)
        #expect(throws: OfficeError.self) { _ = try Workbook(data: pkg.serialize()) }
    }

    @Test("Unrelated edits leave calculated pivot fields and caches byte-identical")
    func groupedPivot() throws {
        let source = Worksheet(name: "Data", rows: [["Group", "Sales"], ["North", 20]])
        let pivot = PivotTable(
            name: "SalesPivot", sourceSheetName: "Data", sourceRange: try CellRange("A1:B2"),
            targetSheetName: "Summary", targetOrigin: try CellAddress("A1"), rowFields: ["Group"],
            valueFields: [.init(sourceColumn: "Sales", aggregation: .sum)]
        )
        let base = Workbook(sheets: [source, Worksheet(name: "Summary")], pivotTables: [pivot])
        var pkg = try OPCPackage(data: base.data())
        let path = "/xl/pivotCache/pivotCacheDefinition1.xml"
        let cache = String(decoding: try #require(pkg.partData(path)), as: UTF8.self)
        let modified = cache.replacingOccurrences(of: "name=\"Group\"", with: "name=\"Group2\" formula=\"1+1\"")
        #expect(modified != cache)
        pkg.parts[path] = Data(modified.utf8)
        var wb = try Workbook(data: pkg.serialize())
        #expect(wb.pivotTables.first?.rowFields == ["Group2"])
        wb.sheets[1]["J1"] = "unrelated edit"
        let output = try OPCPackage(data: wb.data())
        #expect(output.partData(path) == Data(modified.utf8))
        let table = "/xl/pivotTables/pivotTable1.xml"
        #expect(output.partData(table) == pkg.partData(table))
    }
}

extension WorkbookRoundTripAndStreamingTests {
    @Test("Shared-string blanks and padded numeric fields remain distinct from text")
    func paddedValues() throws {
        let book = Workbook(sheets: [Worksheet(name: "Data", rows: [["item"]])])
        var package = try OPCPackage(data: book.data())
        let path = "/xl/worksheets/sheet1.xml"
        let row = #"<row r="1"><c r="A1" t="s"><v>0 </v></c><c r="B1" t="s"/><c r="C1" t="s"><v/></c>"#
            + #"<c r="D1"><v> 0.03</v></c><c r="E1" t="str"><v> text </v></c></row>"#
        let xml = #"<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>"#
        package.parts[path] = Data((xml + row + "</sheetData></worksheet>").utf8)
        let output = try Workbook(data: Workbook(data: package.serialize()).data())
        let sheet = output.sheets[0]
        #expect(sheet["A1"]?.value == .text("item"))
        #expect(sheet["B1"]?.value == .blank)
        #expect(sheet["C1"]?.value == .blank)
        #expect(sheet["D1"]?.value == .number(0.03))
        #expect(sheet["E1"]?.value == .text(" text "))
    }

    @Test("Preserve a tall source row without relaxing new row height checks")
    func tallRow() throws {
        var sheet = Worksheet(name: "Data", rows: [[1]])
        sheet.rowHeights[1] = 50
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let path = "/xl/worksheets/sheet1.xml"
        let original = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        package.parts[path] = Data(original.replacingOccurrences(of: "ht=\"50.0\"", with: "ht=\"627\"").utf8)
        var imported = try Workbook(data: package.serialize())
        imported.sheets[0]["A1"] = 2
        #expect(try Workbook(data: imported.data()).sheets.first?.rowHeights[1] == 627)
        imported.sheets[0].rowHeights[1] = 700
        #expect(throws: OfficeError.self) { _ = try imported.data() }
    }

    @Test("An imported pivot backed by an unavailable source preserves its cache")
    func missingPivotSource() throws {
        let source = Worksheet(name: "Data", rows: [["Name", "Amount"], ["A", 1]])
        let pivot = PivotTable(
            name: "Totals", sourceSheetName: "Data", sourceRange: try CellRange("A1:B2"),
            targetSheetName: "Summary", targetOrigin: try CellAddress("A1"), rowFields: ["Name"],
            valueFields: [.init(sourceColumn: "Amount", aggregation: .sum)]
        )
        var pkg = try OPCPackage(data: Workbook(sheets: [source, Worksheet(name: "Summary")], pivotTables: [pivot]).data())
        let path = "/xl/pivotCache/pivotCacheDefinition1.xml"
        let text = String(decoding: try #require(pkg.partData(path)), as: UTF8.self)
        pkg.parts[path] = Data(text.replacingOccurrences(of: "sheet=\"Data\"", with: "sheet=\"Missing\"").utf8)
        let wb = try Workbook(data: pkg.serialize())
        #expect(wb.pivotTables.first?.sourceSheetName == "Missing")
        let output = try OPCPackage(data: wb.data())
        #expect(output.partData(path) == pkg.partData(path))
    }
}

extension WorkbookRoundTripAndStreamingTests {
    @Test("A fallback style occupies its own index and preserves the vendor's alternate choice")
    func alternateStyle() throws {
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "Data", rows: [[1]])]).data())
        let styles = "/xl/styles.xml", sheet = "/xl/worksheets/sheet1.xml"
        let original = String(decoding: try #require(package.partData(styles)), as: UTF8.self)
        let choice = #"<mc:AlternateContent xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006">"#
            + #"<mc:Choice xmlns:v="urn:vendor" Requires="v"><xf numFmtId="2"/></mc:Choice>"#
            + #"<mc:Fallback><xf numFmtId="9"/></mc:Fallback></mc:AlternateContent>"#
        let xf = original.replacingOccurrences(of: "</cellXfs>", with: choice + "</cellXfs>")
            .replacingOccurrences(of: #"<cellXfs count="1""#, with: #"<cellXfs count="2""#)
        package.parts[styles] = Data(xf.utf8)
        let xml = String(decoding: try #require(package.partData(sheet)), as: UTF8.self)
        package.parts[sheet] = Data(xml.replacingOccurrences(of: #"<c r="A1""#, with: #"<c r="A1" s="1""#).utf8)
        let bytes = try package.serialize()
        let stream = try StreamingXLSXReader(data: bytes).rows()
        #expect(try stream.nextRow()?.value(atColumn: 1) == .number(1))
        var imported = try Workbook(data: bytes)
        #expect(imported.sheets[0]["A1"]?.style.numberFormat == "0%")
        imported.sheets[0]["B2"] = Cell(.number(2), style: CellStyle(numberFormat: "0.0000"))
        let saved = try OPCPackage(data: imported.data())
        #expect(String(decoding: try #require(saved.partData(styles)), as: UTF8.self).contains("urn:vendor"))
        #expect(try Workbook(data: saved.serialize()).sheets[0]["B2"]?.style.numberFormat == "0.0000")
    }

    @Test("Early SpreadsheetML shared strings use sstItem instead of si")
    func betaStrings() throws {
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "Data", rows: [["text"]])]).data())
        let xml = #"<sst xmlns="http://schemas.microsoft.com/office/excel/2006/2"><sstItem><t>beta</t></sstItem></sst>"#
        package.parts["/xl/sharedStrings.xml"] = Data(xml.utf8)
        let output = try Workbook(data: Workbook(data: package.serialize()).data())
        #expect(output.sheets.first?["A1"]?.value == .text("beta"))
    }
}

extension WorkbookRoundTripAndStreamingTests {
    @Test("One edited pivot leaves sibling cache IDs, raw XML and relationships intact")
    func pivotSiblings() throws {
        let source = Worksheet(name: "Data", rows: [["Name", "Amount"], ["A", 1]])
        let first = PivotTable(
            name: "Totals", sourceSheetName: "Data", sourceRange: try CellRange("A1:B2"),
            targetSheetName: "Summary", targetOrigin: try CellAddress("A1"), rowFields: ["Name"],
            valueFields: [.init(sourceColumn: "Amount", aggregation: .sum)]
        )
        var second = first
        second.targetOrigin = try CellAddress("D1")
        second.name = "Other"
        let book = Workbook(sheets: [source, Worksheet(name: "Summary")], pivotTables: [first, second])
        var pkg = try OPCPackage(data: book.data())
        let wb = "/xl/workbook.xml"
        let raw = String(decoding: try #require(pkg.partData(wb)), as: UTF8.self)
        pkg.parts[wb] = Data(raw.replacingOccurrences(of: "/></pivotCaches>", with: " /></pivotCaches>").utf8)
        let path = "/xl/pivotTables/pivotTable1.xml"
        let def = "/xl/pivotCache/pivotCacheDefinition1.xml"
        let records = "/xl/pivotCache/pivotCacheRecords1.xml"
        for part in [path, def, records] {
            pkg.parts[part] = try #require(pkg.partData(part)) + Data("<!--vendor-->".utf8)
        }
        var imported = try Workbook(data: pkg.serialize())
        let unmodified = try OPCPackage(data: imported.data())
        #expect(unmodified.partData(wb) == pkg.partData(wb))
        imported.pivotTables[1].showsRowGrandTotals.toggle()
        let edited = try OPCPackage(data: imported.data())
        for part in [path, def, records] {
            #expect(edited.partData(part) == pkg.partData(part))
            #expect(edited.relationships(for: part) == pkg.relationships(for: part))
        }
        let reopened = try Workbook(data: edited.serialize())
        #expect(reopened.pivotTables == imported.pivotTables)
    }

    @Test("A full-column hyperlink survives editing another link without materializing a million cells")
    func wideHyperlink() throws {
        var data = Worksheet(name: "Data")
        data["A1"] = Cell(.text("first"), hyperlink: "https://example.org")
        var pkg = try OPCPackage(data: Workbook(sheets: [data]).data())
        let path = "/xl/worksheets/sheet1.xml"
        let original = String(decoding: try #require(pkg.partData(path)), as: UTF8.self)
        let xml = original.replacingOccurrences(of: #"<hyperlink ref="A1""#, with: #"<hyperlink ref="A1:A1048576""#)
        pkg.parts[path] = Data(xml.utf8)
        var workbook = try Workbook(data: pkg.serialize())
        #expect(workbook.sheets[0]["A500000"]?.hyperlink == "https://example.org")
        #expect(workbook.sheets[0].cells.count == 1)
        workbook.sheets[0]["B2"] = Cell(.text("new"), hyperlink: "https://example.net")
        let output = try OPCPackage(data: workbook.data())
        #expect(String(decoding: try #require(output.partData(path)), as: UTF8.self).contains("A1:A1048576"))
        let reopened = try Workbook(data: output.serialize())
        #expect(reopened.sheets[0]["A1048576"]?.hyperlink == "https://example.org")
    }
}

extension WorkbookRoundTripAndStreamingTests {
    @Test("Sparse CSV retains the last grid coordinate and ordinary rectangular padding")
    func sparseCSV() throws {
        var sheet = Worksheet(name: "Data")
        sheet["XFD1048576"] = 42
        let csv = try sheet.csv()
        #expect(csv.utf8.count == 1_048_575 * 2 + 16_383 + 2)
        #expect(csv.hasSuffix(",42"))
        sheet["XFD1048576"] = nil
        sheet["B1"] = "left"
        sheet["C3"] = "right"
        #expect(try sheet.csv() == ",left,\r\n,,\r\n,,right")
    }
}
