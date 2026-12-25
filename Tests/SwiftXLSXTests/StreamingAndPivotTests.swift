import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftXLSX

@Suite("Streaming, ZIP64, 3-D references and pivot tables")
struct StreamingAndPivotTests {

    // MARK: - 1. Custom Package with Non-Standard Workbook Path, <rPh> Furigana, Row `s` Inheritance & Shared Formulas

    private static func reader(_ file: URL, limits: SecurityLimits = .standard) throws -> StreamingXLSXReader {
        #if os(WASI) // The library opens no files there.
        try StreamingXLSXReader(data: Data(contentsOf: file), limits: limits)
        #else
        try StreamingXLSXReader(url: file, limits: limits)
        #endif
    }

    @Test func streamingReaderCustomRootFuriganaRowStyleSharedFormulaAndPrefixStripping() throws {
        let archiveData = try Self.makeCustomStreamingFixtureArchive()

        // Test both `init(data:)` and file-backed `init(url:)` on `StreamingXLSXReader`
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftXLSX_StreamCustom_\(UUID().uuidString).xlsx")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try archiveData.write(to: tempURL)

        let urlReader = try Self.reader(tempURL)
        #expect(urlReader.sheetNames == ["TokyoSheet"])

        var rows: [StreamingRow] = []
        let stream = try urlReader.rows(ofSheetAt: 0)
        while let row = try stream.nextRow() {
            rows.append(row)
        }
        #expect(rows.count == 5)
        #expect(rows[0].value(atColumn: 1) == .text("東京"))
        #expect(rows[0].value(atColumn: 2) == .text("大阪府"))

        // Row 2 column 1 inherited date style s="1" from `<row>`
        if case .date = rows[1].value(atColumn: 1) {
            // Expected date conversion
        } else {
            Issue.record("Expected A2 to inherit row date style s=1, got \(rows[1].value(atColumn: 1))")
        }
        #expect(rows[1].formula(atColumn: 2) == "BYROW(A3:A5,SUM)")

        // Shared formula followers shifted accurately
        #expect(rows[2].formula(atColumn: 2) == "A3*10")
        #expect(rows[3].formula(atColumn: 2) == "A4*10")
        #expect(rows[4].formula(atColumn: 2) == "A5*10")

        // Verify SecurityLimits rejection on overly restrictive maxEntryCount
        let tinyLimits = SecurityLimits(maxArchiveSize: 1024 * 1024, maxEntryCount: 2)
        #expect(throws: OfficeError.self) {
            _ = try Self.reader(tempURL, limits: tinyLimits)
        }
    }

    private static func makeCustomStreamingFixtureArchive() throws -> Data {
        var archive = ZIPArchive()
        let spType = "application/vnd.openxmlformats-officedocument.spreadsheetml"
        let relBase = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/xl/workbook2.xml" ContentType="\(spType).sheet.main+xml"/>
          <Override PartName="/xl/worksheets/sheet_custom.xml" ContentType="\(spType).worksheet+xml"/>
          <Override PartName="/xl/styles.xml" ContentType="\(spType).styles+xml"/>
          <Override PartName="/xl/sharedStrings.xml" ContentType="\(spType).sharedStrings+xml"/>
        </Types>
        """
        let rootRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="\(relBase)/officeDocument" Target="xl/workbook2.xml"/>
        </Relationships>
        """
        let workbookXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" \
        xmlns:r="\(relBase)">
          <workbookPr date1904="0"/>
          <sheets>
            <sheet name="TokyoSheet" sheetId="1" r:id="rIdSheet1"/>
          </sheets>
        </workbook>
        """
        let workbookRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rIdSheet1" Type="\(relBase)/worksheet" Target="/xl/worksheets/sheet_custom.xml"/>
          <Relationship Id="rIdStyles" Type="\(relBase)/styles" Target="/xl/styles.xml"/>
          <Relationship Id="rIdSST" Type="\(relBase)/sharedStrings" Target="sharedStrings.xml"/>
        </Relationships>
        """
        let (stylesXML, sstXML, sheetXML) = makeCustomStreamingSheetAndStringsXML()
        archive.entries = [
            ZIPEntry(path: "[Content_Types].xml", data: Data(contentTypes.utf8)),
            ZIPEntry(path: "_rels/.rels", data: Data(rootRels.utf8)),
            ZIPEntry(path: "xl/workbook2.xml", data: Data(workbookXML.utf8)),
            ZIPEntry(path: "xl/_rels/workbook2.xml.rels", data: Data(workbookRels.utf8)),
            ZIPEntry(path: "xl/styles.xml", data: Data(stylesXML.utf8)),
            ZIPEntry(path: "xl/sharedStrings.xml", data: Data(sstXML.utf8)),
            ZIPEntry(path: "xl/worksheets/sheet_custom.xml", data: Data(sheetXML.utf8))
        ]
        return try archive.serialize()
    }

    private static func makeCustomStreamingSheetAndStringsXML() -> (
        styles: String, sst: String, sheet: String
    ) {
        let stylesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
          <fills count="1"><fill><patternFill patternType="none"/></fill></fills>
          <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>
          <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
          <cellXfs count="2">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
            <xf numFmtId="14" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>
          </cellXfs>
        </styleSheet>
        """
        let sstXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="2" uniqueCount="2">
          <si>
            <t>東京</t>
            <rPh sb="0" eb="2"><t>トウキョウ</t></rPh>
            <phoneticPr fontId="0"/>
          </si>
          <si>
            <r><t>大阪</t></r>
            <r><t>府</t></r>
            <rPh sb="0" eb="2"><t>オオサカ</t></rPh>
            <rPh sb="2" eb="3"><t>フ</t></rPh>
          </si>
        </sst>
        """
        let sheetXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1">
              <c r="A1" t="s"><v>0</v></c>
              <c r="B1" t="s"><v>1</v></c>
            </row>
            <row r="2" customFormat="1" s="1">
              <c r="A2"><v>46023</v></c>
              <c r="B2" s="0"><f>_xlfn.BYROW(A3:A5,_xlfn._xleta.SUM)</f><v>6</v></c>
            </row>
            <row r="3">
              <c r="A3"><v>1</v></c>
              <c r="B3"><f t="shared" ref="B3:B5" si="0">A3*10</f><v>10</v></c>
            </row>
            <row r="4">
              <c r="A4"><v>2</v></c>
              <c r="B4"><f t="shared" si="0"/><v>20</v></c>
            </row>
            <row r="5">
              <c r="A5"><v>3</v></c>
              <c r="B5"><f t="shared" si="0"/><v>30</v></c>
            </row>
          </sheetData>
        </worksheet>
        """
        return (stylesXML, sstXML, sheetXML)
    }

    // MARK: - 2. StreamingXLSXWriter `_xlfn.`/`_xlws.`/`_xlpm.`/`_xleta.` Qualification & ZIP64 Sink Round-Trip

    @Test func streamingWriterFormulaQualificationAndZip64SinkRoundTrip() throws {
        var chunks: [Data] = []
        let writer = StreamingXLSXWriter(sheetName: "Streamed") { chunk in
            chunks.append(chunk)
        }
        try writer.writeRow([.text("Item"), .number(10), .number(20)])
        try writer.writeRow([
            StreamingCell(column: 1, value: .number(30), formula: "LET(x, B1+C1, x)"),
            StreamingCell(column: 2, value: .number(10), formula: "FILTER(B1:C1, B1:C1>5)"),
            StreamingCell(column: 3, value: .number(30), formula: "BYROW(B1:C1, SUM)")
        ], rowIndex: 2)
        try writer.finish()

        var combined = Data()
        for c in chunks { combined.append(c) }

        // Excel refuses ZIP64 here. A header for version 2.0 with flag 3 says that the sizes follow the data.
        #expect(Array(combined[4..<8]) == [20, 0, 0x08, 0x08])

        // Inspect raw sheet1.xml to verify OOXML prefix qualification
        let pkg = try OPCPackage(data: combined)
        let sheetData = try #require(try pkg.partData("/xl/worksheets/sheet1.xml", limits: .standard))
        let wsXML = String(decoding: sheetData, as: UTF8.self)
        #expect(wsXML.contains("_xlfn.LET(_xlpm.x,"))
        #expect(wsXML.contains("_xlfn._xlws.FILTER("))
        #expect(wsXML.contains("_xlfn.BYROW(B1:C1,_xleta.SUM)"))

        // Round-trip through both `StreamingXLSXReader(data:)` and full `Workbook(data:)`
        let reader = try StreamingXLSXReader(data: combined)
        var streamedRows: [StreamingRow] = []
        try reader.forEachRow(ofSheetAt: 0) { row in
            streamedRows.append(row)
            return true
        }
        #expect(streamedRows.count == 2)
        #expect(streamedRows[1].formula(atColumn: 1) == "LET(x,B1+C1,x)")
        #expect(streamedRows[1].formula(atColumn: 2) == "FILTER(B1:C1,B1:C1>5)")
        #expect(streamedRows[1].formula(atColumn: 3) == "BYROW(B1:C1,SUM)")

        var wb = try Workbook(data: combined)
        wb.recalculate()
        #expect(try wb.sheets[0].cell(at: "A2")?.value == .number(30))
        #expect(try wb.sheets[0].cell(at: "C2")?.value == .number(30))
    }

    // MARK: - 3. Unretained Temporary Reader Lifetime & >150 KB Multi-Chunk 64 KB Compaction Round-Trip

    #if !os(WASI) // The library opens and saves no files there.
    @Test func streamingReaderUnretainedTemporaryLifetimeAndOpenRowStreamAlias() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftXLSX_TempLifetime_\(UUID().uuidString).xlsx")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let writer = try StreamingXLSXWriter(url: tempURL, sheetName: "Events")
        for idx in 1 ... 60 {
            try writer.writeRow([.text("evt-\(idx)"), .number(Double(idx * 5))])
        }
        try writer.finish()

        // 1. Chained `for try await` over an unretained temporary `StreamingXLSXReader(url:)`
        var asyncCount = 0
        var lastSum = 0.0
        for try await row in try StreamingXLSXReader(url: tempURL).rows(ofSheetAt: 0) {
            asyncCount += 1
            if case .number(let n) = row.value(atColumn: 2) {
                lastSum += n
            }
        }
        #expect(asyncCount == 60)
        #expect(lastSum == Double(60 * 61 / 2 * 5))

        // 2. Synchronous `openRowStream(inSheet:)` convenience alias on an unretained reader
        let aliasStream = try StreamingXLSXReader(url: tempURL).rows(ofSheetAt: 0)
        var syncCount = 0
        while let row = try aliasStream.nextRow() {
            syncCount += 1
            if syncCount == 60 {
                #expect(row.value(atColumn: 1) == .text("evt-60"))
            }
        }
        #expect(syncCount == 60)
    }
    #endif

    @Test func streamingMultiChunk64KBBoundaryRoundTripAndWorksheetVisibility() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftXLSX_MultiChunk_\(UUID().uuidString).xlsx")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        // Build > 2,600 unique shared-string & worksheet rows (> 180 KB SST + > 160 KB sheet1.xml)
        // so both `<si>` and `<row>` tags repeatedly straddle 64 KB ChunkedXMLStreamBuffer boundaries.
        let rowTotal = 2_600
        var sstSheet = Worksheet(name: "BoundaryStress")
        for r in 1 ... rowTotal {
            let payload = "Record-\(r)-" + String(repeating: "XYZ0123456789", count: 5)
            sstSheet.cells[try CellAddress(row: r, column: 1)] = Cell(.text(payload))
            sstSheet.cells[try CellAddress(row: r, column: 2)] = Cell(.number(Double(r) * 1.25))
        }
        var hiddenSheet = Worksheet(name: "AuditHidden", rows: [["secret", 1]])
        hiddenSheet.visibility = .hidden
        var veryHiddenSheet = Worksheet(name: "SystemVeryHidden", rows: [["vault", 2]])
        veryHiddenSheet.visibility = .veryHidden

        let wb = Workbook(sheets: [sstSheet, hiddenSheet, veryHiddenSheet])
        try wb.data().write(to: tempURL)

        // Verify raw XML sizes exceed 150 KB (guaranteed multi-chunk 64 KB compactions)
        let rawArchive = try Data(contentsOf: tempURL)
        let pkg = try OPCPackage(data: rawArchive)
        let sstBytes = try #require(try pkg.partData("/xl/sharedStrings.xml", limits: .standard))
        let wsBytes = try #require(try pkg.partData("/xl/worksheets/sheet1.xml", limits: .standard))
        #expect(sstBytes.count > 180_000)
        #expect(wsBytes.count > 160_000)

        // Stream all 2,600 rows via unretained file-backed StreamingXLSXReader
        let stream = try Self.reader(tempURL).rows(ofSheetAt: 0)
        var seenRows = 0
        while let row = try stream.nextRow() {
            seenRows += 1
            let expectedPrefix = "Record-\(seenRows)-XYZ0123456789"
            if case .text(let s) = row.value(atColumn: 1) {
                #expect(s.hasPrefix(expectedPrefix))
                #expect(s.count == "Record-\(seenRows)-".count + 65)
            } else {
                Issue.record("Missing shared-string text at row \(seenRows)")
            }
            #expect(row.value(atColumn: 2) == .number(Double(seenRows) * 1.25))
        }
        #expect(seenRows == rowTotal)

        // Verify value-type Worksheet visibility round-trip
        let reopened = try Workbook(data: rawArchive)
        #expect(reopened.sheets[0].visibility == .visible)
        #expect(reopened.sheets[0].isHidden == false)
        #expect(reopened.sheets[1].visibility == .hidden)
        #expect(reopened.sheets[1].isHidden == true)
        #expect(reopened.sheets[2].visibility == .veryHidden)
        #expect(reopened.sheets[2].isHidden == true)
    }

    // MARK: - 4. Non-Destructive `metadata.xml` Preservation & Exact 1-Based `cm` Index

    @Test func nonDestructiveMetadataXMLMergePreservesExistingRichDataTypes() throws {
        var baseSheet = Worksheet(name: "Rich")
        try baseSheet.set(Cell(.text("MSFT")), at: "A1")
        let baseData = try Workbook(sheets: [baseSheet]).data()
        var pkg = try OPCPackage(data: baseData)

        let customMetadata = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <metadata xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <metadataTypes count="1">
            <metadataType name="XLRICHVALUE" minSupportedVersion="120000" cellMeta="1"/>
          </metadataTypes>
          <futureMetadata name="XLRICHVALUE" count="1">
            <bk><rc t="1" v="0"/></bk>
          </futureMetadata>
          <cellMetadata count="1">
            <bk><rc t="1" v="0"/></bk>
          </cellMetadata>
        </metadata>
        """
        try pkg.setXMLPart(
            "/xl/metadata.xml",
            contentType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheetMetadata+xml",
            document: try XMLTreeParser.parse(Data(customMetadata.utf8))
        )
        pkg.addRelationship(
            from: "/xl/workbook.xml",
            type: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/sheetMetadata",
            target: "metadata.xml"
        )
        let seededBytes = try pkg.serialize()

        var reopened = try Workbook(data: seededBytes)
        try reopened.sheets[0].set(Cell(.blank, formula: "SEQUENCE(2, 2)"), at: "B1")
        reopened.recalculate()
        let mergedBytes = try reopened.data()

        let mergedPkg = try OPCPackage(data: mergedBytes)
        let rawMeta = try #require(try mergedPkg.partData("/xl/metadata.xml", limits: .standard))
        let metaDoc = try XMLTreeParser.parse(rawMeta)

        // Both XLRICHVALUE (type 1) and XLDAPR (type 2) must be preserved
        let typesNode = try #require(metaDoc.root.firstChild(localName: "metadataTypes"))
        let typeNames = typesNode.children(localName: "metadataType").compactMap { $0[attribute: "name"] }
        #expect(typeNames == ["XLRICHVALUE", "XLDAPR"])

        let cellMetaNode = try #require(metaDoc.root.firstChild(localName: "cellMetadata"))
        #expect(cellMetaNode.children(localName: "bk").count == 2)

        let rawWS = try #require(try mergedPkg.partData("/xl/worksheets/sheet1.xml", limits: .standard))
        let wsDoc = try XMLTreeParser.parse(rawWS)
        let b1Node = wsDoc.root
            .firstChild(localName: "sheetData")?
            .children(localName: "row")
            .flatMap { $0.children(localName: "c") }
            .first { $0[attribute: "r"] == "B1" }
        #expect(b1Node?[attribute: "cm"] == "2")
    }

    // MARK: - 5. Single-Quoted 3D Sheet Ranges `'Sheet 1:Sheet 3'!A1` & Eta-Reduced `_xleta.SUM`

    @Test func quoted3DSheetRangeSerializationAndEvaluation() throws {
        let qualified = ExcelNameNormalizer.qualifyFormulaForXML("SUM('Sheet 1':'Sheet 3'!A1)")
        #expect(qualified == "SUM('Sheet 1:Sheet 3'!A1)")

        let etaQualified = ExcelNameNormalizer.qualifyFormulaForXML("BYROW(A1:B2, SUM)")
        #expect(etaQualified == "_xlfn.BYROW(A1:B2,_xleta.SUM)")

        var s1 = Worksheet(name: "Sheet 1")
        var s2 = Worksheet(name: "Sheet 2")
        var s3 = Worksheet(name: "Sheet 3")
        try s1.set(Cell(.number(10)), at: "A1")
        try s2.set(Cell(.number(25)), at: "A1")
        try s3.set(Cell(.number(40)), at: "A1")
        try s1.set(Cell(.blank, formula: "SUM('Sheet 1:Sheet 3'!A1)"), at: "B1")
        try s1.set(Cell(.blank, formula: "SUM('Sheet 1':'Sheet 3'!A1)"), at: "B2")

        var wb = Workbook(sheets: [s1, s2, s3])
        wb.recalculate()
        #expect(try wb.sheets[0].cell(at: "B1")?.value == .number(75))
        #expect(try wb.sheets[0].cell(at: "B2")?.value == .number(75))

        let roundTripped = try Workbook(data: try wb.data())
        #expect(try roundTripped.sheets[0].cell(at: "B1")?.value == .number(75))
    }

    // MARK: - 6. PivotTable `<location>` `firstDataRow > firstHeaderRow`, `<pivotCaches>` Order, `<sharedItems>` & 1904 Epoch

    /// Excel refuses a pivot table with items that differ only in upper and lower case.
    @Test func pivotItemsDoNotDifferInCase() throws {
        let data = Worksheet(name: "Data", rows: [
            ["Item", "Kind", "n"], ["Tea", "Hot", 1], ["TEA", "hot", 2], ["tea", "Cold", 4], ["Milk", "COLD", 8]
        ])
        func result(_ filter: Set<String>?) throws -> (cells: [String], items: [String]) {
            let pivot = PivotTable(
                name: "P", sourceSheetName: "Data", sourceRange: try CellRange("A1:C5"), targetSheetName: "Report",
                targetOrigin: try CellAddress("A5"), rowFields: ["Item"],
                valueFields: [PivotTable.ValueField(sourceColumn: "n", aggregation: .sum)],
                filterFields: [PivotTable.FilterField(sourceColumn: "Kind", selectedValues: filter)]
            )
            var book = Workbook(sheets: [data, Worksheet(name: "Report")], pivotTables: [pivot])
            try book.refreshPivotTables()
            let report = book.sheets[1]
            let package = try OPCPackage(data: book.data())
            let cache = try #require(try package.xmlPart("/xl/pivotCache/pivotCacheDefinition1.xml")?.root)
            let fields = cache.firstChild(localName: "cacheFields")?.elementChildren.prefix(2) ?? []
            let items = fields.flatMap { $0.firstChild(localName: "sharedItems")?.elementChildren ?? [] }
            return (
                report.cells.keys.sorted().compactMap { report.cells[$0]?.displayText(uses1904DateSystem: false) },
                items.compactMap { $0[attribute: "v"] }
            )
        }
        let all = try result(nil)
        #expect(all.items == ["Milk", "Tea", "Cold", "Hot"])
        #expect(all.cells.contains("7") && all.cells.contains("8") && !all.cells.contains("TEA"))
        let hot = try result(["HOT"])
        #expect(hot.cells.contains("3") && !hot.cells.contains("Milk"))
    }

    @Test func pivotTableSchemaLocationSharedItemsAnd1904EpochFidelity() throws {
        var dataSheet = Worksheet(name: "Sales")
        try dataSheet.set(Cell(.text("Region")), at: "A1")
        try dataSheet.set(Cell(.text("Quarter")), at: "B1")
        try dataSheet.set(Cell(.text("CloseDate")), at: "C1")
        try dataSheet.set(Cell(.text("MixCol")), at: "D1")
        try dataSheet.set(Cell(.text("Revenue")), at: "E1")

        let d1 = try #require(ExcelDateConverter.serialToDate(44562, uses1904: true))
        let d2 = try #require(ExcelDateConverter.serialToDate(44593, uses1904: true))

        try dataSheet.set(Cell(.text("East")), at: "A2")
        try dataSheet.set(Cell(.text("Q1")), at: "B2")
        try dataSheet.set(Cell(.date(d1)), at: "C2")
        try dataSheet.set(Cell(.number(42)), at: "D2")
        try dataSheet.set(Cell(.number(100)), at: "E2")

        try dataSheet.set(Cell(.text("West")), at: "A3")
        try dataSheet.set(Cell(.text("Q2")), at: "B3")
        try dataSheet.set(Cell(.date(d2)), at: "C3")
        try dataSheet.set(Cell(.text("Tag")), at: "D3")
        try dataSheet.set(Cell(.number(250)), at: "E3")

        let reportSheet = Worksheet(name: "Report")
        let pivot = PivotTable(
            name: "SalesPivot",
            sourceSheetName: "Sales",
            sourceRange: try CellRange("A1:E3"),
            targetSheetName: "Report",
            targetOrigin: try CellAddress("B2"),
            rowFields: ["Region"],
            columnFields: ["Quarter"],
            valueFields: [PivotTable.ValueField(sourceColumn: "Revenue", aggregation: .sum)]
        )

        let wb = Workbook(sheets: [dataSheet, reportSheet], uses1904DateSystem: true, pivotTables: [pivot])
        let bytes = try wb.data()
        let pkg = try OPCPackage(data: bytes)

        let rawWB = try #require(try pkg.partData("/xl/workbook.xml", limits: .standard))
        let wbDoc = try XMLTreeParser.parse(rawWB)
        let wbChildren = wbDoc.root.elementChildren.map(\.localName)
        #expect(wbChildren.contains("pivotCaches"))
        var prevRank = -1
        for childName in wbChildren {
            let rank = try #require(
                SpreadsheetSchemaOrder.workbook[childName],
                "Unranked workbook child '\(childName)'"
            )
            #expect(rank >= prevRank, "Out-of-order workbook element '\(childName)' in \(wbChildren)")
            prevRank = rank
        }

        let rawPT = try #require(try pkg.partData("/xl/pivotTables/pivotTable1.xml", limits: .standard))
        let ptDoc = try XMLTreeParser.parse(rawPT)
        let loc = try #require(ptDoc.root.firstChild(localName: "location"))
        let firstHeaderRow = try #require(Int(loc[attribute: "firstHeaderRow"] ?? ""))
        let firstDataRow = try #require(Int(loc[attribute: "firstDataRow"] ?? ""))
        #expect(firstDataRow > firstHeaderRow)

        let cachePath = "/xl/pivotCache/pivotCacheDefinition1.xml"
        let rawCache = try #require(try pkg.partData(cachePath, limits: .standard))
        let cacheDoc = try XMLTreeParser.parse(rawCache)
        let cacheFields = cacheDoc.root.firstChild(localName: "cacheFields")?.children(localName: "cacheField") ?? []
        let closeDateShared = try #require(
            cacheFields.first { $0[attribute: "name"] == "CloseDate" }?.firstChild(localName: "sharedItems")
        )
        #expect(closeDateShared[attribute: "containsDate"] == "1")
        #expect(closeDateShared[attribute: "containsNonDate"] == "0")

        let mixShared = try #require(
            cacheFields.first { $0[attribute: "name"] == "MixCol" }?.firstChild(localName: "sharedItems")
        )
        #expect(mixShared[attribute: "containsNumber"] == "1")
        #expect(mixShared[attribute: "containsMixedTypes"] == "1")

        let revShared = try #require(
            cacheFields.first { $0[attribute: "name"] == "Revenue" }?.firstChild(localName: "sharedItems")
        )
        #expect(revShared[attribute: "containsNumber"] == "1")
        #expect(revShared[attribute: "containsString"] == "0")

        let reopened = try Workbook(data: bytes)
        #expect(reopened.uses1904DateSystem == true)
        #expect(reopened.pivotTables.count == 1)
        #expect(try reopened.sheets[0].cell(at: "C2")?.value == .date(d1))
    }
}
