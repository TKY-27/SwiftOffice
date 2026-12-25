import Foundation
import Testing
@testable import SwiftOffice

// MARK: - Little-endian byte helpers shared by binary fixtures

enum Bytes {
    static func u16(_ value: UInt16) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8)] }
    static func u32(_ value: UInt32) -> [UInt8] { (0 ..< 4).map { UInt8((value >> (8 * $0)) & 0xFF) } }
}

@Suite("Legacy workbook formulas")
struct LegacyFormulaTests {
    /// Calc keeps a formula that it cannot read and shows an error.
    @Test func odsFormulaThatNobodyCanRead() throws {
        let rows = """
        <table:table-row>
          <table:table-cell table:formula="of:=1 &amp; #rif!24)" office:value-type="string" office:string-value="Err:508">\
        <text:p>Err:508</text:p></table:table-cell>
          <table:table-cell table:formula="of:=1+1" office:value-type="float" office:value="2"><text:p>2</text:p></table:table-cell>
        </table:table-row>
        """
        let document = try OfficeDocument(data: XLSBAndODSTests.odsReplacingTable(rowsXML: rows))
        #expect(document.validate().issues.map(\.code) == ["XLSX_LEGACY_FORMULA_LOST"])
        let saved = try Workbook(data: document.convertData(to: .xlsx)).sheets[0]
        #expect(saved["A1"]?.value == .text("Err:508") && saved["A1"]?.formula == nil && saved["B1"]?.formula == "1+1")
    }

    @Test func dropsOnlyTheInvalidNameWhenImportingODS() throws {
        let rows = """
        <table:named-expressions>
          <table:named-expression table:name="BadName" table:expression="of:=ABS(1;2)"/>
          <table:named-expression table:name="GoodName" table:expression="of:=ABS(2)"/>
        </table:named-expressions>
        <table:table-row><table:table-cell office:value-type="float" office:value="2"/></table:table-row>
        """
        let document = try OfficeDocument(data: XLSBAndODSTests.odsReplacingTable(rowsXML: rows))
        #expect(document.conversionIssues(to: .xlsx).contains { $0.code == "XLSX_LEGACY_FORMULA_LOST" })
        let saved = try Workbook(data: document.convertData(to: .xlsx)).sheets[0]
        #expect(saved.definedNames == ["GoodName": "ABS(2)"])
        #expect(saved["A1"]?.value == .number(2))
    }

    @Test func binaryCellNotesFollowObjectIDsAndRelationships() throws {
        let address = try CellAddress("B3")
        let expected = CellComment(author: "Pat", text: "A猫")
        var pkg = try XLSBFixture.reorderedPackage()
        let ref = [0, 2, 2, 1, 1].flatMap(Bytes.u32) + [UInt8](repeating: 0, count: 16)
        var comments = XLSBFixture.record(632, XLSBFixture.wide("Pat"))
        comments += XLSBFixture.record(635, ref)
        comments += XLSBFixture.record(637, [0] + XLSBFixture.wide("A猫"))
        comments += XLSBFixture.record(636, [])
        pkg.parts["/xl/comments7.bin"] = Data(comments)
        pkg.addRelationship(from: "/xl/worksheets/sheet3.bin",
                            type: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/comments",
                            target: "../comments7.bin", preferredId: "rId7")
        let book = try LegacyBinaryImporter.importXLSB(from: pkg)
        #expect(book.sheets[0].comments[address] == expected)
        #expect(book.sheets[1].comments.isEmpty)
        #expect(book.importIssues.isEmpty)

        func record(_ id: UInt16, _ bytes: [UInt8]) -> [UInt8] {
            Bytes.u16(id) + Bytes.u16(UInt16(bytes.count)) + bytes
        }
        var bytes = record(0x809, [0, 6, 16, 0])
        bytes += record(0x5D, [21, 18, 25, 7].flatMap(Bytes.u16) + [UInt8](repeating: 0, count: 14))
        bytes += record(0x1B6, [0, 0, 0, 0, 0, 2, 0, 0, 0].flatMap(Bytes.u16))
        bytes += record(0x3C, [0, 65]) + record(0x3C, [1, 0x2B, 0x73])
        bytes += record(0x1C, [2, 1, 0, 7, 3].flatMap(Bytes.u16) + [0, 80, 97, 116, 0])
        bytes += record(10, [])
        let parser = BIFF8WorksheetParser(stream: Data(bytes), globals: BIFFGlobalsState(), limits: .standard)
        let sheet = try parser.parse(bound: BIFFBoundSheet(streamOffset: 0, hiddenState: 0, sheetType: 0, name: "Notes"))
        #expect(sheet.comments[address] == expected)
    }

    @Test("BIFF8 retains xlwt formula tokens, cached STRING results and quoted cross-sheet references")
    func biff8() throws {
        func record(_ id: UInt16, _ payload: [UInt8]) -> [UInt8] {
            Bytes.u16(id) + Bytes.u16(UInt16(payload.count)) + payload
        }
        func formula(_ row: UInt8, _ tokens: [UInt8], string: Bool = false) -> [UInt8] {
            let cached: [UInt8] = string ? [0, 0, 0, 0, 0, 0, 255, 255] : [0, 0, 0, 0, 0, 0, 32, 64]
            let header = [row, 0, 1, 0, 0, 0] + cached + [0, 0, 0, 0, 0, 0]
            return record(6, header + Bytes.u16(UInt16(tokens.count)) + tokens)
        }
        let bof = record(0x809, [0, 6, 5, 0]), eof = record(10, [])
        let links = record(0x1AE, [2, 0, 1, 4]) + record(0x17, [2, 0, 0, 0, 254, 255, 254, 255, 0, 0, 1, 0, 1, 0])
        let worksheet = record(0x809, [0, 6, 16, 0])
        // rgce from xlwt 1.3.0. Its empty caches are replaced by the results for A1=8 and Bob's!A1=4.
        var first = worksheet + record(0x27E, [0, 0, 0, 0, 0, 0, 34, 0, 0, 0])
        first += formula(0, [37, 0, 0, 1, 0, 0, 192, 0, 192, 25, 16, 0, 0])
        first += formula(1, [
            68, 0, 0, 0, 192, 30, 2, 0, 13, 25, 2, 9, 0, 23, 2, 0, 111, 107,
            25, 8, 12, 0, 23, 2, 0, 110, 111, 25, 8, 3, 0, 34, 3, 1, 0
        ], string: true)
        first += record(0x207, [2, 0, 0, 111, 107])
        first += formula(2, [90, 1, 0, 0, 0, 0, 0, 30, 2, 0, 5]) + eof
        let second = worksheet + record(0x27E, [0, 0, 0, 0, 0, 0, 18, 0, 0, 0]) + eof
        let offset = UInt32(bof.count + links.count + 32 + eof.count)
        var globals = bof + links + record(0x85, Bytes.u32(offset) + [0, 0, 3, 0] + Array("One".utf8))
        globals += record(0x85, Bytes.u32(offset + UInt32(first.count)) + [0, 0, 5, 0] + Array("Bob's".utf8)) + eof
        var cfb = CFBContainer()
        cfb.setStream(Data(globals + first + second), atPath: "Workbook")
        var workbook = try LegacyBinaryImporter.importXLS(from: cfb)
        #expect(workbook.sheets[0]["B1"]?.formula == "SUM(A1:A2)")
        #expect(workbook.sheets[0]["B2"]?.formula == #"IF(A1>2,"ok","no")"#)
        #expect(workbook.sheets[0]["B3"]?.formula == "'Bob''s'!$A$1*2")
        let cache = ["B1", "B2", "B3"].map { workbook.sheets[0][$0]?.value }
        #expect(cache == [.number(8), .text("ok"), .number(8)])
        workbook.recalculate()
        #expect(["B1", "B2", "B3"].map { workbook.sheets[0][$0]?.value } == cache)
        workbook.sheets[0]["A1"] = 1
        workbook.recalculate()
        #expect(workbook.sheets[0]["B2"]?.value == .text("no"))
    }

    @Test("A name that became a cell gets another name than the ones that the file has")
    func renamedNames() throws {
        func parsed(_ tokens: [UInt8]) -> [UInt8] { Bytes.u32(UInt32(tokens.count)) + tokens + Bytes.u32(0) }
        var globals = XLSBFixture.bundleSheet(name: "Data", relID: "", hiddenState: 0)
        for (number, name) in ["TAX2024", "_tax2024", "tax2024"].enumerated() {
            let scope = number == 2 ? Bytes.u32(0) : Bytes.u32(.max)
            var record: [UInt8] = Bytes.u32(0) + [0]
            record += scope
            record += XLSBFixture.wide(name)
            record += parsed([30, UInt8(number), 0])
            record += Bytes.u32(.max)
            globals += XLSBFixture.record(39, record)
        }
        var sheet = XLSBFixture.record(0, Array(repeating: 0, count: 12))
        for number in 0..<2 {
            let tokens: [UInt8] = [0x23] + Bytes.u32(UInt32(number + 1))
            var record: [UInt8] = Bytes.u32(UInt32(number)) + Bytes.u32(0)
            record += [0, 0, 0, 0, 0, 0, 8, 64, 0, 0]
            record += parsed(tokens)
            sheet += XLSBFixture.record(9, record)
        }
        var package = OPCPackage()
        package.parts = ["/xl/workbook.bin": Data(globals), "/xl/worksheets/sheet1.bin": Data(sheet)]
        let book = try LegacyBinaryImporter.importXLSB(from: package)
        #expect(book.definedNames == ["__TAX2024": "0", "_tax2024": "1"] && book.sheets[0].definedNames == ["__TAX2024": "2"])
        #expect(["A1", "B1"].map { book.sheets[0][$0]?.formula } == ["__TAX2024", "_tax2024"])
    }

    @Test("XLSB expands shared relative references, imports arrays and names, and isolates malformed cells")
    func xlsb() throws {
        func parsed(_ tokens: [UInt8], _ extra: [UInt8] = []) -> [UInt8] {
            Bytes.u32(UInt32(tokens.count)) + tokens + Bytes.u32(UInt32(extra.count)) + extra
        }
        func cell(_ col: UInt32, _ tokens: [UInt8], _ extra: [UInt8] = []) -> [UInt8] {
            let header = Bytes.u32(col) + Bytes.u32(0) + [0, 0, 0, 0, 0, 0, 8, 64, 0, 0]
            return XLSBFixture.record(9, header + parsed(tokens, extra))
        }
        var globals = XLSBFixture.bundleSheet(name: "Data", relID: "", hiddenState: 0)
        let nameHeader = Bytes.u32(0) + [0] + Bytes.u32(.max)
        globals += XLSBFixture.record(39, nameHeader + XLSBFixture.wide("Three") + parsed([30, 3, 0]) + Bytes.u32(.max))
        let future = Bytes.u32(1 << 17) + [0] + Bytes.u32(.max) + XLSBFixture.wide("_xlfn.IFERROR")
        globals += XLSBFixture.record(39, future + parsed([28, 29]) + Bytes.u32(.max))
        var sheet = XLSBFixture.record(0, Array(repeating: 0, count: 12))
        sheet += cell(0, [67, 1, 0, 0, 0])
        let exp: [UInt8] = [1, 0, 0, 0, 0]
        sheet += cell(1, exp, Bytes.u32(1))
        let range = Bytes.u32(0) + Bytes.u32(1) + Bytes.u32(1) + Bytes.u32(1)
        sheet += XLSBFixture.record(427, range + parsed([0x4C, 0, 0, 0, 0, 255, 255]))
        let array = [UInt8(96)] + Array(repeating: UInt8(0), count: 14) + [25, 16, 0, 0]
        let values: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 240, 63, 0, 0, 0, 0, 0, 0, 0, 0, 64]
        sheet += cell(2, array, Bytes.u32(1) + Bytes.u32(2) + values)
        sheet += cell(3, [30, 1])
        sheet += cell(4, [3])
        sheet += cell(5, array, Bytes.u32(.max) + Bytes.u32(.max))
        sheet += cell(6, [30, 3, 0] + Array(repeating: 21, count: 600))
        sheet += cell(7, [0x23, 2, 0, 0, 0, 28, 7, 30, 3, 0, 0x42, 3, 255, 0])
        let arrayRange = Bytes.u32(0) + Bytes.u32(0) + Bytes.u32(8) + Bytes.u32(9)
        let threes: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 8, 64]
        sheet += cell(8, exp, Bytes.u32(8))
        let literal = parsed(Array(array.prefix(15)), Bytes.u32(1) + Bytes.u32(2) + threes + threes)
        sheet += XLSBFixture.record(426, arrayRange + [0] + literal)
        sheet += cell(9, exp, Bytes.u32(8))
        sheet += XLSBFixture.record(0, Bytes.u32(1) + Bytes.u32(0) + Bytes.u32(0))
        sheet += cell(0, [30, 3, 0]) + cell(1, exp, Bytes.u32(1))
        var pkg = OPCPackage()
        pkg.parts = ["/xl/workbook.bin": Data(globals), "/xl/worksheets/sheet1.bin": Data(sheet)]
        var workbook = try LegacyBinaryImporter.importXLSB(from: pkg)
        let imported = workbook.sheets[0]
        #expect(imported["A1"]?.formula == "Three")
        #expect(imported["B1"]?.formula == "A1")
        #expect(imported["B2"]?.formula == "A2")
        #expect(imported["C1"]?.formula == "SUM({1,2})")
        #expect(imported["H1"]?.formula == "_xlfn.IFERROR(#DIV/0!,3)")
        #expect(imported["I1"]?.formula == "{3,3}")
        #expect(imported["D1"]?.formula == nil)
        #expect(imported["D1"]?.value == .number(3))
        #expect(workbook.validate().issues.filter { $0.code == "XLSX_LEGACY_FORMULA_LOST" }.count == 4)
        workbook.recalculate()
        for address in ["A1", "B1", "B2", "C1", "H1", "I1", "J1"] {
            #expect(workbook.sheets[0][address]?.value == imported[address]?.value)
        }
        workbook.sheets[0]["A2"] = 9
        workbook.recalculate()
        #expect(workbook.sheets[0]["B2"]?.value == .number(9))
    }
}

extension LegacyFormulaTests {
    @Test("Early XLSB workbook records include a reserved word before the sheet ID")
    func legacyBundle() throws {
        // Apache POI Simple.xlsb, BrtFileVersion and BrtBundleSh.
        var pkg = OPCPackage()
        let version = XLSBFixture.record(0x80, [4, 4, 177, 15] + Array(repeating: 0, count: 16))
        let header = Bytes.u32(0) + Bytes.u32(0) + Bytes.u32(1)
        let bundle = XLSBFixture.record(0x9C, header + XLSBFixture.wide("rId1") + XLSBFixture.wide("Sheet1"))
        pkg.parts = [
            "/xl/workbook.bin": Data(version + bundle),
            "/xl/worksheets/sheet1.bin": Data(XLSBFixture.sheet(text: "original"))
        ]
        let workbook = try LegacyBinaryImporter.importXLSB(from: pkg)
        #expect(workbook.sheets.first?.name == "Sheet1")
        #expect(workbook.sheets.first?["A1"]?.value == .text("original"))
    }
}

extension LegacyFormulaTests {
    /// Numbers with the bits where they begin.
    private func packed(_ fields: [(value: UInt32, shift: UInt32)]) -> [UInt8] {
        Bytes.u32(fields.reduce(0) { $0 | $1.value << $1.shift })
    }

    private func words(_ values: [UInt16]) -> [UInt8] { values.flatMap(Bytes.u16) }

    private func record(_ id: UInt16, _ payload: [UInt8]) -> [UInt8] {
        Bytes.u16(id) + Bytes.u16(UInt16(payload.count)) + payload
    }

    private func workbook(version: UInt16, format: [UInt8], styles: [UInt8] = [], rows: [UInt8] = []) throws -> Workbook {
        let bof = record(0x809, Bytes.u16(version) + [5, 0]), eof = record(10, [])
        let globals = bof + record(0x42, Bytes.u16(1252)) + record(0x41E, format) + styles
        let name: [UInt8] = version == 0x500 ? [1, 83] : [1, 0, 83]
        let offset = Bytes.u32(UInt32(globals.count + 10 + name.count + eof.count))
        let tabs = record(0x85, offset + [0, 0] + name)
        let label = record(0x204, [0, 0, 0, 0, 0, 0, 3, 0, 79, 75, 33])
        var cfb = CFBContainer()
        cfb.setStream(Data(globals + tabs + eof + bof + rows + label + eof), atPath: "Workbook")
        return try LegacyBinaryImporter.importXLS(from: cfb)
    }

    @Test("BIFF5 byte-counted FORMAT records do not consume following cell data")
    func biff5Format() throws {
        let book = try workbook(version: 0x500, format: [164, 0, 7] + Array("GENERAL".utf8))
        #expect(book.sheets.first?["A1"]?.value == .text("OK!"))
    }

    @Test("An unreadable optional BIFF8 custom format leaves cell data intact")
    func badCustomFormat() throws {
        let book = try workbook(version: 0x600, format: [42, 0, 51, 0, 0, 95])
        #expect(book.sheets.first?["A1"]?.value == .text("OK!"))
    }

    @Test("Cell formats keep lines, places and fonts", arguments: [UInt16(0x500), 0x600])
    func cellFormats(version: UInt16) throws {
        let isBIFF8 = version == 0x600
        // Italic and struck through at 11 points, underlined.
        let name: [UInt8] = isBIFF8 ? [1, 0, 65] : [1, 65]
        let font: [UInt8] = words([220, 0x0A, 0x7FFF, 400, 0]) + [1, 0, 0, 0] + name
        // Unlocked, centered both ways, wrapped.
        var format: [UInt8] = words([0, 164, 0]) + [0x1A]
        // Colors: 10 is red, 12 blue, 13 yellow and 64 the automatic one.
        if isBIFF8 {
            format += [135, 0x13, 0]
            format += packed([(1, 0), (2, 4), (3, 8), (6, 12), (10, 16), (64, 23), (1, 30)])
            format += packed([(12, 0), (64, 7), (10, 14), (1, 21), (1, 26)]) + Bytes.u16(13)
        } else {
            format += [3] + packed([(13, 0), (1, 16), (6, 22), (64, 25)])
            format += packed([(3, 0), (1, 3), (2, 6), (12, 9), (10, 16), (64, 23)])
        }
        let start: [UInt8] = isBIFF8 ? [164, 0, 3, 0, 0] : [164, 0, 3]
        let number: [UInt8] = start + Array("0.0".utf8)
        let book = try workbook(version: version, format: number, styles: record(0x31, font) + record(0xE0, format))
        let expected = CellStyle(
            fontName: "A", fontSize: 11, backgroundColor: .hex("FFFF00"), isItalic: true, isUnderlined: true, isStrikethrough: true,
            wrapsText: true, shrinksToFit: isBIFF8, alignment: .center, verticalAlignment: .center, indent: isBIFF8 ? 3 : nil,
            textRotation: isBIFF8 ? -45 : -90,
            borders: CellBorders(
                top: CellBorderEdge(style: .dashed, color: .hex("0000FF")), bottom: CellBorderEdge(style: .double),
                left: CellBorderEdge(style: .thin, color: .hex("FF0000")), right: CellBorderEdge(style: .medium),
                diagonal: isBIFF8 ? CellBorderEdge(style: .thin, color: .hex("FF0000")) : nil, hasDiagonalDown: isBIFF8
            ),
            protection: CellProtection(isLocked: false), numberFormat: "0.0"
        )
        #expect(book.sheets[0]["A1"]?.style == expected)
        let saved = try Workbook(data: book.data())
        #expect(saved.sheets[0]["A1"]?.style.borders == expected.borders)
    }

    @Test("XLSB cell formats keep lines, places and the colors of the theme")
    func binaryCellFormats() throws {
        func color(_ kind: UInt8, _ index: UInt8, _ rgb: [UInt8]? = nil) -> [UInt8] {
            let hasColor: UInt8 = rgb == nil ? 0 : 1
            let start: [UInt8] = [kind * 2 + hasColor, index, 0, 0]
            return start + (rgb ?? [0, 0, 0]) + [255]
        }
        var font: [UInt8] = words([220, 0x0A, 400, 0]) + [1, 0, 0, 0]
        font += color(3, 4, [0x11, 0x22, 0x33]) + [0] + XLSBFixture.wide("A")
        let none = [UInt8](repeating: 0, count: 10)
        // Rising diagonal; top, bottom, left, right and diagonal line.
        let lines: [[UInt8]] = [[2], [3, 0], color(1, 12), none, [1, 0], color(1, 64), none, [7, 0], color(2, 0, [1, 2, 3])]
        // To the right, at the top, wrapped, shrunk, not locked, hidden formula.
        let format: [UInt8] = words([0xFFFF, 0, 0, 0, 0]) + [135, 2] + words([0x2143, 0])
        let records: [(id: Int, bytes: [UInt8])] = [
            (0x2B, font), (0x2D, Bytes.u32(1) + color(1, 13) + color(0, 0)), (0x2E, Array(lines.joined())),
            (0x269, []), (0x2F, format), (0x26A, [])
        ]
        var pkg = OPCPackage()
        pkg.parts = [
            "/xl/workbook.bin": Data(XLSBFixture.bundleSheet(name: "Data", relID: "", hiddenState: 0)),
            "/xl/worksheets/sheet1.bin": Data(XLSBFixture.sheet(text: "x")),
            "/xl/styles.bin": Data(records.flatMap { XLSBFixture.record($0.id, $0.bytes) })
        ]
        let style = try LegacyBinaryImporter.importXLSB(from: pkg).sheets[0]["A1"]?.style
        #expect(style == CellStyle(
            fontName: "A", fontSize: 11, fontColor: .hex("112233"), backgroundColor: .hex("FFFF00"), isItalic: true, isUnderlined: true,
            isStrikethrough: true, wrapsText: true, shrinksToFit: true, alignment: .right, verticalAlignment: .top, indent: 2,
            textRotation: -45,
            borders: CellBorders(
                top: CellBorderEdge(style: .dashed, color: .hex("0000FF")), left: CellBorderEdge(style: .thin),
                diagonal: CellBorderEdge(style: .hair, color: .hex("010203")), hasDiagonalUp: true
            ),
            protection: CellProtection(isLocked: false, isHidden: true)
        ))
    }

    @Test("BIFF dimensions exceeding SpreadsheetML limits are capped on import")
    func legacyDimensions() throws {
        let row: [UInt8] = [8, 2, 16, 0, 16, 0, 0, 0, 0, 0, 9, 51, 0, 0, 0, 0, 192, 1, 15, 0]
        let col: [UInt8] = [125, 0, 12, 0, 0, 0, 0, 0, 182, 255, 0, 0, 0, 0, 0, 0]
        let book = try workbook(version: 0x600, format: [164, 0, 1, 0, 0, 48], rows: row + col)
        let saved = try Workbook(data: book.data())
        #expect(saved.sheets[0].rowHeights[17] == 409.5)
        #expect(saved.sheets[0].columnWidths[1] == 255)
    }
}

extension LegacyFormulaTests {
    @Test("Shared formulas accept large negative row offsets but stop expanding at the sheet byte limit")
    func sharedBoundaries() throws {
        var pkg = OPCPackage()
        let globals = XLSBFixture.bundleSheet(name: "Data", relID: "", hiddenState: 0)
        let header = Array(repeating: UInt8(0), count: 18)
        let row: UInt32 = 800_000
        let group = Bytes.u32(row) + Bytes.u32(row + 9) + Bytes.u32(0) + Bytes.u32(0)
        let ref = [UInt8(0x4C)] + Bytes.u32(0 &- row) + [1, 128]
        let literal: [UInt8] = [23, 200, 0] + Array(repeating: [UInt8(65), UInt8(0)], count: 200).flatMap { $0 }
        let tokens = ref + literal + [8]
        let parsed = Bytes.u32(UInt32(tokens.count)) + tokens + Bytes.u32(0)
        let exp = Bytes.u32(5) + [1] + Bytes.u32(row) + Bytes.u32(4) + Bytes.u32(0)
        var sheet: [UInt8] = []
        for index in row...(row + 9) {
            sheet += XLSBFixture.record(0, Bytes.u32(index) + Bytes.u32(0) + Bytes.u32(0))
            sheet += XLSBFixture.record(9, header + exp)
            if index == row { sheet += XLSBFixture.record(427, group + parsed) }
        }
        pkg.parts = ["/xl/workbook.bin": Data(globals), "/xl/worksheets/sheet1.bin": Data(sheet)]
        let limits = SecurityLimits(maxEntryUncompressedSize: sheet.count)
        let book = try LegacyBinaryImporter.importXLSB(from: pkg, limits: limits)
        #expect(book.sheets[0]["A800001"]?.formula?.hasPrefix("$B1&") == true)
        #expect(book.sheets[0]["A800002"]?.formula?.hasPrefix("$B2&") == true)
        #expect(book.sheets[0]["A800010"]?.formula == nil)
        #expect(book.sheets[0]["A800010"]?.value == .number(0))
        #expect(book.validate().issues.contains { $0.code == "XLSX_LEGACY_FORMULA_LOST" })
    }
}

extension LegacyFormulaTests {
    @Test func brokenCellNotesDoNotDiscardFollowingNotes() throws {
        let address = try CellAddress("B3")
        let expected = CellComment(author: "Pat", text: "OK")
        var pkg = try XLSBFixture.reorderedPackage()
        let rec = XLSBFixture.record
        let wide = XLSBFixture.wide
        let good = [1, 2, 2, 1, 1].flatMap(Bytes.u32) + [UInt8](repeating: 0, count: 16)
        let invalid = [1, 2, 2, 16_384, 16_384].flatMap(Bytes.u32)
        var bin = rec(632, Bytes.u32(8)) + rec(632, wide("Pat"))
        bin += rec(635, invalid) + rec(637, [0] + wide("Wrong")) + rec(636, [])
        bin += rec(635, [1, 0, 0, 0, 0].flatMap(Bytes.u32)) + rec(637, [0] + Bytes.u32(9)) + rec(636, [])
        bin += rec(635, good) + rec(637, [0] + wide("OK")) + rec(636, [])
        pkg.parts["/xl/comments7.bin"] = Data(bin)
        pkg.addRelationship(from: "/xl/worksheets/sheet3.bin",
                            type: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/comments",
                            target: "../comments7.bin", preferredId: "rId7")
        let book = try LegacyBinaryImporter.importXLSB(from: pkg)
        #expect(book.sheets[0].comments == [address: expected])
        #expect(book.importIssues.count == 2)

        func record(_ id: UInt16, _ bytes: [UInt8]) -> [UInt8] {
            Bytes.u16(id) + Bytes.u16(UInt16(bytes.count)) + bytes
        }
        var bytes = record(0x809, [0, 6, 16, 0])
        for id: UInt16 in [6, 7] {
            bytes += record(0x5D, [21, 18, 25, id].flatMap(Bytes.u16) + [UInt8](repeating: 0, count: 14))
            bytes += record(0x1B6, [0, 0, 0, 0, 0, 2, 0, 0, 0].flatMap(Bytes.u16))
            bytes += record(0x3C, id == 6 ? [0, 65] : [0, 79, 75])
        }
        bytes += record(0x1C, [0, 0, 0, 6, 0].flatMap(Bytes.u16) + [0])
        bytes += record(0x1C, [0, 16_384, 0, 7, 0].flatMap(Bytes.u16) + [0])
        bytes += record(0x1C, [2, 1, 0, 7, 3].flatMap(Bytes.u16) + [0, 80, 97, 116, 0])
        bytes += record(10, [])
        let parser = BIFF8WorksheetParser(stream: Data(bytes), globals: BIFFGlobalsState(), limits: .standard)
        let report = ConversionIssues()
        let bound = BIFFBoundSheet(streamOffset: 0, hiddenState: 0, sheetType: 0, name: "Notes")
        let sheet = try parser.parse(bound: bound, report: report)
        #expect(sheet.comments == [address: expected])
        #expect(report.issues.count == 1)
        let limited = BIFF8WorksheetParser(stream: Data(bytes), globals: BIFFGlobalsState(), limits: SecurityLimits(maxXMLNodeCount: 0))
        do {
            _ = try limited.parse(bound: bound)
            Issue.record("The note limit was ignored")
        } catch {
            guard case .limitExceeded = error else { throw error }
        }
    }
}
