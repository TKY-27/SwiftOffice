import Foundation
import SwiftOffice
import Testing

@Suite("Opening and converting CSV files")
struct DelimitedTextFileTests {
    private func open(_ data: Data, as name: String = "data.csv") throws -> Worksheet {
        #if os(WASI) // The library opens no files there.
        return try Worksheet(csv: data, options: name.hasSuffix("tsv") ? .tsv : .csv)
        #else
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        guard case .spreadsheet(let book) = try OfficeDocument(contentsOf: url) else {
            throw OfficeError.damaged("expected a spreadsheet")
        }
        return book.sheets[0]
        #endif
    }

    @Test func rejectsDataOutsideGrid() throws {
        let last = String(repeating: ",", count: 16_383) + "kept"
        #expect(try open(Data(last.utf8))["XFD1"]?.value == .text("kept"))
        #expect(throws: OfficeError.invalidAddress("row 1, column 16385")) {
            try open(Data((last + ",LOST").utf8))
        }
        #expect(throws: OfficeError.invalidAddress("row 1048577, column 1")) {
            try open(Data((String(repeating: "\n", count: 1_048_576) + "LOST").utf8))
        }
    }

    @Test func rejectsMalformedQuotes() throws {
        for text in ["a,\"b\nc,d", "a,\"b\"tail"] {
            #expect(throws: OfficeError.invalidCSV) { try open(Data(text.utf8)) }
        }
        #expect(try open(Data("5\" pipe,3".utf8))["A1"]?.value == .text("5\" pipe"))
        let tsv = try open(Data("a\t\"b\nc\t\"\"d\"\"\"".utf8), as: "data.tsv")
        #expect(tsv["B1"]?.value == .text("b\nc\t\"d\""))
    }

    @Test func escapesScalarsBeforeCombiningMarks() throws {
        let sheet = Worksheet(name: "S", rows: [["foo,\u{301}bar", "foo\"\u{301}bar"]])
        let expected = "\"foo,\u{301}bar\",\"foo\"\"\u{301}bar\""
        #expect(try sheet.csv(options: .init(formulaEscaping: .none)) == expected)
        #expect(try sheet.csv() == expected)
    }

    @Test func preservesPrecisionDuringInferenceAndExport() throws {
        let fields = ["1234567890123456789.0", "0.1234567890123456789", "1234567890123456789e-3", "1e-400", "-1e-400"]
        let numbers = ["0.001230000000000000", "0e-400", "0.1234567890123456", "1234567890123456e-3"]
        let sheet = try open(Data((fields + numbers).joined(separator: ",").utf8))
        for (index, field) in fields.enumerated() {
            #expect(sheet[1, index + 1]?.value == .text(field))
        }
        #expect(sheet["F1"]?.value == .number(0.00123))
        #expect(sheet["G1"]?.value == .number(0))
        #expect(sheet["H1"]?.value == .number(0.1234567890123456))
        #expect(sheet["I1"]?.value == .number(1234567890123.456))
    }

    @Test func preservesFractionalSeconds() throws {
        let text = "2024-05-03T13:45:29.125Z,1969-12-31T00:00:00.001Z,2024-05-03T00:00:00.123456Z"
        let sheet = try open(Data(text.utf8))
        guard case .date = sheet["A1"]?.value else { Issue.record("Expected a date"); return }
        #expect(try sheet.csv() == text)
        #expect(try sheet.csv(options: .init(formulaEscaping: .none)) == text)
    }

    @Test func numbersCanBeCalculatedAndIdentifiersStayText() throws {
        var sheet = try open(Data("id,price\n007,1.5\n1234567890123456789,2.5\n".utf8))
        sheet["B4"] = Cell(formula: "SUM(B2:B3)")
        var book = Workbook(sheets: [sheet])
        book.recalculate()
        #expect(book.sheets[0]["B4"]?.value == .number(4))
        #expect(book.sheets[0]["A2"]?.value == .text("007"))
        #expect(book.sheets[0]["A3"]?.value == .text("1234567890123456789"))
    }

    @Test func formulaLikeTextIsNotEvaluated() throws {
        let sheet = try open(Data("=1+1,@SUM(A1)\n".utf8))
        #expect(sheet["A1"]?.value == .text("=1+1"))
        #expect(sheet["A1"]?.formula == nil)
    }

    @Test(arguments: [
        ([0x8E, 0x81, 0x96, 0xBC, 0x2C, 0x33], "\u{6C0F}\u{540D}"), // Shift_JIS
        ([0x82, 0xA0, 0x2C, 0x33], "\u{3042}"), // Shift_JIS
        ([0x49, 0x74, 0x92, 0x73, 0x2C, 0x33], "It\u{2019}s"), // Windows-1252
        ([0x4D, 0x6F, 0x6E, 0x74, 0x72, 0xE9, 0x61, 0x6C, 0x2C, 0x33], "Montr\u{E9}al"), // Windows-1252
        ([0xFF, 0xFE, 0x42, 0x30, 0x2C, 0x00, 0x33, 0x00], "\u{3042}") // UTF-16
    ] as [([UInt8], String)])
    func unmarkedEncodingsAreRecognized(bytes: [UInt8], first: String) throws {
        let sheet = try open(Data(bytes))
        #expect(sheet["A1"]?.value == .text(first))
        #expect(sheet["B1"]?.value == .number(3))
    }

    @Test(arguments: [
        ([0x8E, 0x52, 0x93, 0x63, 0x91, 0xBE, 0x98, 0x59], "山田太郎"),
        ([0x8E, 0x52, 0x93, 0x63], "山田"),
        ([0x8E, 0x52, 0x96, 0x7B], "山本"),
        ([0x93, 0x63, 0x92, 0x86], "田中"),
        ([0x91, 0xE5, 0x8D, 0xE3], "大阪"),
        ([0x93, 0xFA, 0x95, 0x74], "日付"),
        ([0x8F, 0xA4, 0x95, 0x69], "商品"),
        ([0x83, 0x4A, 0x83, 0x69], "カナ"),
        ([0xC3, 0xBD, 0xC4], "ﾃｽﾄ"),
        ([0xBA, 0xB0, 0xCB, 0xB0], "ｺｰﾋｰ"),
        ([0xB1, 0xB2], "ｱｲ"),
        ([0xB6, 0xDE, 0xBD], "ｶﾞｽ"),
        ([0x63, 0x61, 0x66, 0xE9], "café"),
        ([0x4D, 0xFC, 0x6C, 0x6C, 0x65, 0x72], "Müller"),
        ([0xC5, 0x6E, 0x67, 0x73, 0x74, 0x72, 0xF6, 0x6D], "Ångström"),
        ([0x93, 0x54, 0x6F, 0x74, 0x61, 0x6C, 0x94], "“Total”"),
        ([0x6C, 0x92, 0xE9, 0x63, 0x6F, 0x6C, 0x65], "l’école"),
        ([0x44, 0x92, 0xC1, 0x76, 0x69, 0x6C, 0x61], "D’Ávila"),
        ([0x4F, 0x92, 0x43, 0x6F, 0x6E, 0x6E, 0x6F, 0x72], "O’Connor"),
        ([0x80, 0x31, 0x32, 0x2E, 0x35, 0x30], "€12.50"),
        ([0xC9, 0x6D, 0x69, 0x6C, 0x65], "Émile"),
        ([0x52, 0xE9, 0x73, 0x75, 0x6D, 0xE9], "Résumé"),
        ([0x46, 0x72, 0x61, 0x6E, 0xE7, 0x6F, 0x69, 0x73], "François"),
        ([0x53, 0x74, 0x72, 0x61, 0xDF, 0x65], "Straße"),
        ([0x53, 0xE3, 0x6F, 0x20, 0x50, 0x61, 0x75, 0x6C, 0x6F], "São Paulo"),
        ([0x53, 0x65, 0xF1, 0x6F, 0x72], "Señor"),
        ([0x5A, 0xFC, 0x72, 0x69, 0x63, 0x68], "Zürich"),
        ([0x43, 0x72, 0xE8, 0x6D, 0x65, 0x20, 0x62, 0x72, 0xFB, 0x6C, 0xE9, 0x65], "Crème brûlée"),
        ([0x44, 0xFC, 0x73, 0x73, 0x65, 0x6C, 0x64, 0x6F, 0x72, 0x66], "Düsseldorf"),
        ([0xD6, 0x73, 0x74, 0x65, 0x72, 0x72, 0x65, 0x69, 0x63, 0x68], "Österreich"),
        ([0x4E, 0x69, 0xF1, 0x6F], "Niño"),
        ([0x6E, 0x61, 0xEF, 0x76, 0x65], "naïve"),
        ([0x44, 0x76, 0x6F, 0x72, 0xE1, 0x6B], "Dvorák"),
        ([0x42, 0x65, 0x79, 0x6F, 0x6E, 0x63, 0xE9], "Beyoncé"),
        ([0xC0, 0x20, 0x50, 0x61, 0x72, 0x69, 0x73], "À Paris"),
        ([0x64, 0xE9, 0x6A, 0xE0, 0x20, 0x76, 0x75], "déjà vu"),
        ([0xA5, 0x31, 0x30, 0x30], "¥100"),
        ([0xA3, 0x35, 0x30], "£50"),
        ([0x35, 0x30, 0x25, 0x20, 0x96, 0x20, 0x6E, 0x65, 0x74], "50% – net"),
        ([0x93, 0x63, 0x61, 0x66, 0xE9, 0x94], "“café”"),
        ([0x41, 0xC7, 0xC3, 0x4F], "AÇÃO"),
        ([0x49, 0x4E, 0x46, 0x4F, 0x52, 0x4D, 0x41, 0xC7, 0xD5, 0x45, 0x53], "INFORMAÇÕES"),
        ([0x44, 0xC9, 0xC7, 0x55], "DÉÇU"),
        ([0x93, 0x57, 0x61, 0x69, 0x74, 0x85, 0x94], "“Wait…”"),
        ([0x4E, 0x6F, 0x2E, 0x20, 0xBA, 0xB0, 0xCB, 0xB0], "No. ｺｰﾋｰ")
    ] as [([UInt8], String)])
    func shortLegacyFields(bytes: [UInt8], expected: String) throws {
        let sheet = try open(Data(bytes + [0x2C, 0x33]))
        #expect(sheet["A1"]?.value == .text(expected))
        #expect(sheet["B1"]?.value == .number(3))
    }

    #if !os(WASI) // The library opens no files there, so nothing has a name.
    @Test func fileNamesThatAreNotSheetNamesStillSave() throws {
        let sheet = try open(Data("1".utf8), as: "report [final].csv")
        #expect(sheet.name == "report _final_")
        _ = try Workbook(sheets: [sheet]).data()
    }
    #endif

    @Test func lineBreaksInsideCellsAreQuoted() throws {
        let sheet = Worksheet(name: "S", rows: [["a\r\nb", "c"]])
        #expect(try sheet.csv(options: .init(formulaEscaping: .none)) == "\"a\r\nb\",c")
        #expect(try sheet.csv() == "\"a\r\nb\",c")
    }

    @Test func sheetsAboveOneMillionCellsExport() throws {
        var sheet = Worksheet(name: "Big")
        sheet[200_000, 10] = Cell(.number(7))
        let text = try sheet.csv()
        #expect(text.hasSuffix(",7"))
        #expect(text.split(separator: "\r\n", omittingEmptySubsequences: false).count == 200_000)
    }
}
