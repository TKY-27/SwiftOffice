import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftXLSX

/// Cells that an array formula or a data table fills, and what an edit of them does.
@Suite("Results of array formulas and data tables")
struct ArrayResultTests {
    private static let path = "/xl/worksheets/sheet1.xml"

    private static func workbook(rows: String) throws -> Data {
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "S")]).data())
        let xml = "<worksheet xmlns=\"\(SpreadsheetXML.namespace)\"><sheetData>\(rows)</sheetData></worksheet>"
        package.setBinaryPart(path, contentType: SpreadsheetXML.content + "worksheet+xml", data: Data(xml.utf8))
        return try package.serialize()
    }

    private static func sheet(_ data: Data) throws -> SwiftOfficeCore.XMLElement {
        try #require(try OPCPackage(data: data).xmlPart(path, limits: .standard)).root
    }

    private static func cell(_ address: String, in data: Data) throws -> SwiftOfficeCore.XMLElement? {
        try sheet(data).firstChild(localName: "sheetData")?.children(localName: "row").flatMap { $0.children(localName: "c") }
            .first { $0[attribute: "r"] == address }
    }

    private static let array = """
    <row r="1"><c r="A1"><v>1</v></c><c r="B1"><f t="array" ref="B1:B2">A1:A2*2</f><v>2</v></c></row>
    <row r="2"><c r="A2"><v>5</v></c><c r="B2"><v>10</v></c></row>
    """

    private static let table = """
    <row r="1"><c r="A1"><v>3</v></c><c r="B1"><f>A1*2</f><v>6</v></c></row>
    <row r="2"><c r="A2"><v>4</v></c><c r="B2" vm="1"><f t="dataTable" ref="B2:B3" dt2D="0" dtr="0" r1="A1" ca="1"/><v>8</v></c></row>
    <row r="3"><c r="A3"><v>5</v></c><c r="B3"><v>10</v></c></row>
    """

    @Test("An edit inside an array formula survives calculation, is reported, and cannot be saved", arguments: [false, true])
    func editedPart(replacesCell: Bool) throws {
        var book = try Workbook(data: Self.workbook(rows: Self.array))
        if replacesCell {
            try book.sheets[0].set(7, at: "B2")
        } else {
            book.sheets[0]["B2"]?.value = 7
        }
        book.recalculate()
        #expect(book.sheets[0]["B2"]?.value == .number(7))
        let issue = try #require(book.validate().issues.first { $0.code == "XLSX_ARRAY_PART_CHANGED" })
        #expect(issue.severity == .error && issue.message.contains("B2") && issue.message.contains("B1"))
        #expect(throws: OfficeError.self) { try book.data() }

        // Without the formula, both cells are ordinary ones.
        book.sheets[0]["B1"] = 6
        let saved = try Workbook(data: book.data())
        #expect(saved.sheets[0]["B1"]?.value == .number(6) && saved.sheets[0]["B2"]?.value == .number(7))
    }

    @Test("Results of an untouched array formula still follow their input")
    func untouchedArray() throws {
        var book = try Workbook(data: Self.workbook(rows: Self.array))
        book.sheets[0]["A2"] = 6
        book.sheets[0]["B2"]?.style.isBold = true
        book.recalculate()
        #expect(book.sheets[0]["B2"]?.value == .number(12))
        let data = try book.data()
        #expect(try Self.cell("B1", in: data)?.firstChild(localName: "f")?[attribute: "ref"] == "B1:B2")
        #expect(try Self.cell("B2", in: data)?.firstChild(localName: "v")?.textContent == "12")
        let decoded = try JSONDecoder().decode(Workbook.self, from: JSONEncoder().encode(book))
        #expect(throws: Never.self) { try decoded.data() }
    }

    @Test("A value typed over a result of a dynamic array blocks it, as in Excel")
    func blockedSpill() throws {
        var sheet = Worksheet(name: "S")
        sheet["A1"] = Cell(formula: "SEQUENCE(3)")
        var book = Workbook(sheets: [sheet])
        book.recalculate()
        #expect(book.sheets[0]["A3"]?.isSpilledValue == true)
        book.sheets[0]["A3"]?.value = "mine"
        book.recalculate()
        #expect(book.sheets[0]["A3"]?.value == .text("mine"))
        #expect(book.sheets[0]["A1"]?.value == .error(.spill))
    }

    @Test("The look of a data table can change without touching its definition")
    func styledDataTable() throws {
        var book = try Workbook(data: Self.workbook(rows: Self.table))
        for address in ["B2", "B3"] { book.sheets[0][address]?.style.isBold = true }
        book.sheets[0]["A1"] = 9
        book.recalculate()
        let data = try book.data()
        let cell = try #require(try Self.cell("B2", in: data))
        #expect(cell[attribute: "vm"] == "1" && cell[attribute: "s"] != nil)
        let formula = try #require(cell.firstChild(localName: "f"))
        for (name, value) in [("t", "dataTable"), ("ref", "B2:B3"), ("dt2D", "0"), ("dtr", "0"), ("r1", "A1"), ("ca", "1")] {
            #expect(formula[attribute: name] == value, "\(name)")
        }
        #expect(cell.firstChild(localName: "v")?.textContent == "8")

        // A sheet in another workbook is written from scratch.
        let copy = try Workbook(sheets: [try Workbook(data: Self.workbook(rows: Self.table)).sheets[0]]).data()
        #expect(try Self.cell("B2", in: copy)?.firstChild(localName: "f")?[attribute: "t"] == "dataTable")
    }

    @Test func copiedDataTableNeedsNoNamespaceFromTheOriginalSheet() throws {
        let rows = Self.table.replacingOccurrences(of: "<row r=\"2\"", with: "<row xmlns:x=\"\(SpreadsheetXML.namespace)\" r=\"2\"")
            .replacingOccurrences(of: "<f t=", with: "<x:f t=")
        let source = try Workbook(data: Self.workbook(rows: rows))
        let copy = try Workbook(sheets: source.sheets).data()
        let formula = try #require(try Self.cell("B2", in: copy)?.firstChild(localName: "f"))
        #expect(formula.name == "f" && formula[attribute: "r1"] == "A1")
    }

    @Test("Cells with a shared formula keep it, and their link to a rich value, when their look changes")
    func styledSharedFormula() throws {
        let rows = """
        <row r="1"><c r="A1"><v>3</v></c><c r="B1" vm="1"><f t="shared" ref="B1:B2" si="0">A1*2</f><v>6</v></c></row>
        <row r="2"><c r="A2"><v>4</v></c><c r="B2" vm="2"><f t="shared" si="0"/><v>8</v></c></row>
        """
        var book = try Workbook(data: Self.workbook(rows: rows))
        book.sheets[0]["B1"]?.style.isBold = true
        let styled = try book.data()
        #expect(try Self.cell("B1", in: styled)?.firstChild(localName: "f")?[attribute: "ref"] == "B1:B2")
        #expect(try ["B1", "B2"].map { try Self.cell($0, in: styled)?[attribute: "vm"] } == ["1", "2"])
        // The second cell gets a formula of its own when the first one changes, but its value is the same.
        book.sheets[0]["B1"] = 1
        let edited = try book.data()
        #expect(try Self.cell("B2", in: edited)?.firstChild(localName: "f")?.textContent == "A2*2")
        #expect(try ["B1", "B2"].map { try Self.cell($0, in: edited)?[attribute: "vm"] } == [nil, "2"])
    }

    @Test("A result of a data table cannot be replaced alone, but the whole table can", arguments: ["B2", "B3"])
    func editedDataTable(address: String) throws {
        var book = try Workbook(data: Self.workbook(rows: Self.table))
        book.sheets[0][address] = 1
        #expect(throws: OfficeError.self) { try book.data() }
        for other in ["B2", "B3"] { book.sheets[0][other] = 1 }
        let data = try book.data()
        #expect(try Self.cell("B2", in: data)?.firstChild(localName: "f") == nil)
    }

    @Test("A calculated value that is pasted is a value like any other", arguments: ["B2", "D9"])
    func pastedResult(target: String) throws {
        var other = try Workbook(data: Self.workbook(rows: Self.table))
        other.recalculate()
        var book = try Workbook(data: Self.workbook(rows: Self.array))
        book.sheets[0][target] = other.sheets[0]["B3"]
        book.sheets[0]["B1"]?.style.isBold = true
        book.recalculate()
        #expect(book.sheets[0][target]?.value == .number(10))
        if target == "B2" {
            // The same number as before is no edit.
            #expect(throws: Never.self) { try book.data() }
            book.sheets[0][target] = other.sheets[0]["B2"]
            book.recalculate()
            #expect(book.sheets[0][target]?.value == .number(8))
            #expect(throws: OfficeError.self) { try book.data() }
        } else {
            #expect(try Self.cell(target, in: book.data())?.firstChild(localName: "v")?.textContent == "10")
        }
    }

    @Test("Clearing a part of an array formula is an edit as well")
    func clearedPart() throws {
        var book = try Workbook(data: Self.workbook(rows: Self.array))
        book.sheets[0]["B2"] = nil
        book.recalculate()
        #expect(book.sheets[0]["B2"] == nil)
        #expect(throws: OfficeError.self) { try book.data() }
    }

    @Test("A copy of a cell with an array formula fills only itself, and a pasted result of a spill stays")
    func pastedFormulas() throws {
        var book = try Workbook(data: Self.workbook(rows: Self.array))
        book.sheets[0]["D5"] = book.sheets[0]["B1"]
        #expect(try Self.cell("D5", in: book.data())?.firstChild(localName: "f")?[attribute: "ref"] == "D5")

        var spill = Workbook(sheets: [Worksheet(name: "S", rows: [[Cell(formula: "SEQUENCE(3)")]])])
        spill.recalculate()
        spill.sheets[0]["C1"] = spill.sheets[0]["A3"]
        spill.sheets[0]["E1"] = spill.sheets[0]["A1"]
        #expect(try Self.cell("E1", in: spill.data())?.firstChild(localName: "f")?[attribute: "ref"] != "A1:A3")
        spill.recalculate()
        #expect(spill.sheets[0]["C1"]?.value == .number(3))
        #expect(spill.sheets[0]["E3"]?.value == .number(3))
    }

    @Test("JSON keeps data tables, and what was edited in them")
    func arraysInJSON() throws {
        func copy(_ book: Workbook) throws -> Workbook {
            try JSONDecoder().decode(Workbook.self, from: JSONEncoder().encode(book))
        }
        var book = try copy(Workbook(data: Self.workbook(rows: Self.table)))
        #expect(try Self.cell("B2", in: book.data())?.firstChild(localName: "f")?[attribute: "t"] == "dataTable")
        book.sheets[0]["B3"] = 9_123
        #expect(throws: OfficeError.self) { try copy(book).data() }
    }

    @Test("Rows that are read and written one by one keep array formulas and data tables")
    func streamedArrays() throws {
        func streamed(_ rows: String, moved: Int = 0) throws -> Data {
            let reader = try StreamingXLSXReader(data: Self.workbook(rows: rows))
            var result = Data()
            let writer = StreamingXLSXWriter { result.append($0) }
            try reader.forEachRow { row in
                try writer.writeRow(row.cells, rowIndex: row.rowIndex + moved)
                return true
            }
            try writer.finish()
            return result
        }
        let array = try streamed(Self.array)
        #expect(try Self.cell("B1", in: array)?.firstChild(localName: "f")?[attribute: "ref"] == "B1:B2")
        var book = try Workbook(data: array)
        book.sheets[0]["A2"] = 100
        book.recalculate()
        #expect(book.sheets[0]["B2"]?.value == .number(200))
        #expect(try Self.cell("B4", in: streamed(Self.array, moved: 3))?.firstChild(localName: "f")?[attribute: "ref"] == "B4:B5")

        let table = try #require(try Self.cell("B2", in: streamed(Self.table))?.firstChild(localName: "f"))
        #expect(["t", "ref", "r1"].map { table[attribute: $0] } == ["dataTable", "B2:B3", "A1"])
        #expect(try Self.cell("B3", in: streamed(Self.table, moved: 1))?.firstChild(localName: "f") == nil)
    }

    @Test("The open sheet stays the open one when sheets move, and is one that exists when it is deleted")
    func activeSheet() throws {
        var package = try OPCPackage(data: Workbook(sheets: ["A", "B", "C"].map { Worksheet(name: $0) }).data())
        let path = "/xl/workbook.xml"
        let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        let views = "<bookViews><workbookView firstSheet=\"1\" activeTab=\"2\"/></bookViews><sheets>"
        package.setBinaryPart(path, data: Data(xml.replacingOccurrences(of: "<sheets>", with: views).utf8))
        let source = try Workbook(data: package.serialize())

        func tabs(_ edit: (inout Workbook) -> Void) throws -> [String?] {
            var book = source
            edit(&book)
            let root = try #require(try OPCPackage(data: book.data()).xmlPart(path, limits: .standard)).root
            let view = root.firstChild(localName: "bookViews")?.firstChild(localName: "workbookView")
            return [view?[attribute: "firstSheet"], view?[attribute: "activeTab"]]
        }
        #expect(try tabs { $0.sheets[0]["A1"] = 1 } == ["1", "2"])
        #expect(try tabs { $0.sheets.removeFirst() } == ["0", "1"])
        #expect(try tabs { $0.sheets.reverse() } == ["1", "0"])
        #expect(try tabs { $0.sheets.removeLast(2) } == ["0", "0"])
        #expect(try tabs { $0.sheets.removeLast(); $0.sheets[1].isHidden = true } == ["1", "0"])
    }
}
