import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftXLSX

/// `maxXMLNodeCount` bounds memory, so it must not cap the number of rows or shared strings.
@Suite("Workbooks larger than the XML node limit")
struct LargeWorkbookTests {
    private static let limits = SecurityLimits(maxXMLNodeCount: 400)
    private static let rowCount = 500

    private static func workbookData() throws -> Data {
        var sheet = Worksheet(name: "Data")
        for row in 1...rowCount {
            sheet[CellAddress(uncheckedRow: row, column: 1)] = Cell(.number(Double(row)))
            sheet[CellAddress(uncheckedRow: row, column: 2)] = Cell(.text("Item \(row)"))
        }
        return try Workbook(sheets: [sheet]).data()
    }

    @Test func openEditSaveAndReopenKeepEveryRow() throws {
        var book = try Workbook(data: Self.workbookData(), limits: Self.limits)
        #expect(book.sheets[0].cells.count == Self.rowCount * 2)
        book.sheets[0]["A1"] = Cell(.number(-1))

        let reopened = try Workbook(data: book.data(), limits: Self.limits).sheets[0]
        #expect(reopened["A1"]?.value == .number(-1))
        #expect(reopened["A500"]?.value == .number(500))
        #expect(reopened["B500"]?.value == .text("Item 500"))
        #expect(reopened.cells.count == Self.rowCount * 2)
    }

    @Test func streamingReaderReturnsEveryRow() throws {
        let reader = try StreamingXLSXReader(data: Self.workbookData(), limits: Self.limits)
        var count = 0
        try reader.forEachRow(ofSheetAt: 0) { _ in
            count += 1
            return true
        }
        #expect(count == Self.rowCount)
    }

    /// A row of `cells` numeric cells has `1 + 2 * cells` elements.
    @Test(arguments: [(199, true), (200, false)])
    func streamingReaderAppliesTheLimitToEachRow(cells: Int, accepted: Bool) throws {
        var sheet = Worksheet(name: "Wide")
        for row in 1...2 {
            for column in 1...cells { sheet[CellAddress(uncheckedRow: row, column: column)] = Cell(.number(1)) }
        }
        let reader = try StreamingXLSXReader(data: Workbook(sheets: [sheet]).data(), limits: Self.limits)
        let stream = try reader.rows(ofSheetAt: 0)
        if accepted {
            #expect(try stream.nextRow()?.rowIndex == 1)
            #expect(try stream.nextRow()?.rowIndex == 2)
        } else {
            #expect(throws: OfficeError.self) { try stream.nextRow() }
        }
    }

    @Test func oneOversizedRowIsStillRejected() throws {
        var sheet = Worksheet(name: "Wide")
        for column in 1...400 { sheet[CellAddress(uncheckedRow: 1, column: column)] = Cell(.number(1)) }
        let data = try Workbook(sheets: [sheet]).data()
        #expect(throws: OfficeError.self) { try Workbook(data: data, limits: Self.limits) }
    }

    @Test(arguments: [true, false])
    func expandedSharedFormulasCountTowardTheMemoryBudget(masterFirst: Bool) throws {
        let long = String(repeating: "+B1", count: 100)
        let master = "<c r=\"A1\"><f t=\"shared\" si=\"0\" ref=\"A1:A50\">B1\(long)</f><v>0</v></c>"
        var rows = (2...50).map { "<row r=\"\($0)\"><c r=\"A\($0)\"><f t=\"shared\" si=\"0\"/><v>0</v></c></row>" }
        rows.insert("<row r=\"1\">\(master)</row>", at: masterFirst ? 0 : rows.count)
        let data = try Self.package("<sheetData>\(rows.joined())</sheetData>")
        #expect(try Workbook(data: data).sheets[0]["A50"]?.formula?.hasPrefix("B50+B50") == true)
        #expect(throws: OfficeError.limitExceeded("Workbook contents exceed the memory budget")) {
            try Workbook(data: data, limits: SecurityLimits(maxTotalUncompressedSize: 20_000))
        }
    }

    @Test func leadingEqualsSignIsRemovedFromEverySharedFormulaMember() throws {
        let rows = "<row r=\"3\"><c r=\"A3\"><f t=\"shared\" si=\"0\"/></c></row>"
            + "<row r=\"1\"><c r=\"A1\"><f t=\"shared\" si=\"0\" ref=\"A1:A3\">=B1+1</f></c></row>"
            + "<row><c><f t=\"shared\" si=\"0\"/></c></row>"
        let sheet = try Self.readBook("<sheetData>\(rows)</sheetData>").sheets[0]
        #expect(["A1", "A2", "A3"].map { sheet[$0]?.formula } == ["B1+1", "B2+1", "B3+1"])
    }

    @Test func manyTinyCellsStayWithinTheMemoryBudget() throws {
        let data = try Self.workbookData()
        let tight = SecurityLimits(maxTotalUncompressedSize: 150_000)
        #expect(throws: OfficeError.limitExceeded("Workbook contents exceed the memory budget")) {
            try Workbook(data: data, limits: tight)
        }
    }

    @Test func onlyTheFirstSheetDataIsRead() throws {
        let filled = "<sheetData><row r=\"1\"><c r=\"A1\"><v>1</v></c></row></sheetData>"
        #expect(try Self.readBook("<sheetData/>" + filled).sheets[0].cells.isEmpty)
        #expect(try Self.readBook(filled + filled).sheets[0]["A1"]?.value == .number(1))
    }

    @Test func automaticRowHeightStaysAutomaticAfterAnEdit() throws {
        let rows = "<row r=\"1\" ht=\"30\"><c r=\"A1\"><v>1</v></c></row><row r=\"2\" ht=\"40\" customHeight=\"1\"/>"
        var book = try Self.readBook("<sheetData>\(rows)</sheetData>")
        book.sheets[0]["B1"] = Cell(.number(2))
        book.sheets[0].rowHeights[3] = 50
        let package = try OPCPackage(data: book.data())
        let xml = String(decoding: try #require(package.partData("/xl/worksheets/sheet1.xml")), as: UTF8.self)
        #expect(xml.contains("<row r=\"1\" ht=\"30\">"))
        #expect(xml.contains("<row r=\"2\" ht=\"40\" customHeight=\"1\"/>"))
        #expect(xml.contains("<row r=\"3\" ht=\"50.0\" customHeight=\"1\"/>"))
    }

    private static func readBook(_ sheetXML: String) throws -> Workbook {
        try Workbook(data: package(sheetXML))
    }

    private static func package(_ sheetXML: String) throws -> Data {
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "S")]).data())
        let xml = "<worksheet xmlns=\"\(SpreadsheetXML.namespace)\">\(sheetXML)</worksheet>"
        package.setBinaryPart(
            "/xl/worksheets/sheet1.xml", contentType: SpreadsheetXML.content + "worksheet+xml", data: Data(xml.utf8)
        )
        return try package.serialize()
    }

    @Test func bytesAfterTheArchiveAreIgnored() throws {
        let data = try Self.workbookData() + Data("\n".utf8)
        #expect(try Workbook(data: data).sheets[0].cells.count == Self.rowCount * 2)
        #expect(try StreamingXLSXReader(data: data).sheetNames == ["Data"])

        // Beyond the range that can hold an end record, both readers refuse.
        let padded = try Self.workbookData() + Data(count: 70_000)
        #expect(throws: OfficeError.self) { try Workbook(data: padded) }
        #expect(throws: OfficeError.self) { try StreamingXLSXReader(data: padded) }
    }
}

extension LargeWorkbookTests {
    @Test(arguments: [true, false])
    func spillMembershipIsIndependentOfXMLOrder(reversed: Bool) throws {
        var original = Worksheet(name: "Data")
        original["A1"] = Cell(.number(1), formula: "SEQUENCE(2,2)")
        var pkg = try OPCPackage(data: Workbook(sheets: [original]).data())
        let first = #"<row r="1"><c r="A1" cm="1"><f t="array" ref="A1:B2">SEQUENCE(2,2)</f><v>1</v></c><c r="B1"><v>2</v></c></row>"#
        let second = #"<row r="2"><c r="A2"><v>3</v></c><c r="B2"><v>4</v></c><c r="C2"><v>5</v></c></row>"#
        let rows = (reversed ? second + first : first + second) + #"<row r="3"><c r="A3"><v>6</v></c></row>"#
        let xml = "<worksheet xmlns=\"\(SpreadsheetXML.namespace)\"><sheetData>\(rows)</sheetData></worksheet>"
        pkg.setBinaryPart("/xl/worksheets/sheet1.xml", contentType: nil, data: Data(xml.utf8))
        let book = try Workbook(data: pkg.serialize())
        for address in ["B1", "A2", "B2"] { #expect(book.sheets[0][address]?.isSpilledValue == true) }
        for address in ["A1", "C2", "A3"] { #expect(book.sheets[0][address]?.isSpilledValue == false) }
    }

    @Test(arguments: [true, false])
    func rowMergePreservesStyleOnlyRowsAndForwardSharedMasters(reversed: Bool) throws {
        let member = #"<row r="2"><c r="A2"><f t="shared" si="7"/><v>2</v></c><extLst/></row>"#
        let styled = #"<row r="3" s="0" customFormat="1"/>"#
        let master = #"<row r="4"><c r="A4"><f t="shared" ref="A2:A4" si="7">B4</f><v>4</v></c></row>"#
        let deleted = #"<row r="5"><c r="A5"><v>5</v></c></row>"#
        let rows = (reversed ? master + styled + member : member + styled + master) + deleted
        let before = #"<sheetPr><extLst><ext uri="test"><sheetData/></ext></extLst></sheetPr>"#
        var book = try Self.readBook(before + "<sheetData>\(rows)</sheetData>")
        book.sheets[0]["A1"] = 1
        book.sheets[0]["A5"] = nil
        book.sheets[0].hiddenRows.insert(6)
        let output = try OPCPackage(data: book.data())
        let xml = String(decoding: try #require(output.partData("/xl/worksheets/sheet1.xml")), as: UTF8.self)
        let prefix = #"<sheetData><row r="1"><c r="A1"><v>1</v></c></row>"#
        #expect(xml.contains(prefix + member + styled + master + #"<row r="6" hidden="1"/></sheetData>"#))
        #expect(xml.contains(before))
        book.sheets[0]["A4"] = 99
        let changed = try OPCPackage(data: book.data())
        let updated = String(decoding: try #require(changed.partData("/xl/worksheets/sheet1.xml")), as: UTF8.self)
        #expect(!updated.contains("t=\"shared\""))
        #expect(updated.contains("<f>B2</f>"))
    }

    @Test func duplicateImplicitAndOrderedRowsHaveIdenticalSaves() throws {
        let first = #"<row r="1"><c r="A1"><v>1</v></c></row>"#
        let second = #"<row r="2" outlineLevel="1"><c r="A2"><v>2</v><extLst/></c><extLst/></row>"#
        let implicit = #"<row><c><v>3</v></c></row>"#
        let duplicate = #"<row r="2"/>"#
        var ordered = try Self.readBook("<sheetData>\(first + second + implicit)</sheetData>")
        var fallback = try Self.readBook("<sheetData>\(duplicate + first + second + implicit)</sheetData>")
        // An untouched workbook is saved as read, so edit an unrelated cell to reach the row writer.
        ordered.sheets[0]["A9"] = 9
        fallback.sheets[0]["A9"] = 9
        let bytes = try ordered.data()
        #expect(try fallback.data() == bytes)
        #expect(try ordered.data() == bytes)
        #expect(try Workbook(data: bytes).data() == bytes)
        let package = try OPCPackage(data: bytes)
        let xml = String(decoding: try #require(package.partData("/xl/worksheets/sheet1.xml")), as: UTF8.self)
        #expect(xml.contains(second))
        #expect(xml.contains(#"<row r="3"><c r="A3"><v>3</v></c></row>"#))
    }

    @Test func lastDuplicateRowCanDisplaceASharedFormulaMaster() throws {
        let master = #"<row r="1"><c r="A1"><f t="shared" ref="A1:A2" si="1">B1</f></c></row>"#
        let member = #"<row r="2"><c r="A2"><f t="shared" si="1"/></c></row>"#
        let duplicate = #"<row r="1" s="0"/>"#
        var book = try Self.readBook("<sheetData>\(master + member + duplicate)</sheetData>")
        book.sheets[0]["A9"] = 9
        let package = try OPCPackage(data: book.data())
        let xml = String(decoding: try #require(package.partData("/xl/worksheets/sheet1.xml")), as: UTF8.self)
        #expect(!xml.contains("t=\"shared\""))
        #expect(try Workbook(data: book.data()).sheets[0]["A2"]?.formula == "B2")
    }

    @Test func deletedSharedStringsAreRemovedAndRemainingCellsResolve() throws {
        let original = Worksheet(name: "S", rows: [["delete-me", "kept"], ["also-kept", "kept"]])
        var book = try Workbook(data: Workbook(sheets: [original]).data())
        book.sheets[0]["A1"] = nil
        book.sheets[0]["A3"] = "new"
        let bytes = try book.data()
        let package = try OPCPackage(data: bytes)
        let strings = String(decoding: try #require(package.partData("/xl/sharedStrings.xml")), as: UTF8.self)
        #expect(!strings.contains("delete-me"))
        let sheet = try Workbook(data: bytes).sheets[0]
        #expect(sheet["B1"]?.value == .text("kept"))
        #expect(sheet["A2"]?.value == .text("also-kept"))
        #expect(sheet["B2"]?.value == .text("kept"))
        #expect(sheet["A3"]?.value == .text("new"))
    }
}
