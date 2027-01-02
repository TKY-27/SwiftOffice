import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftXLSX

@Suite("CSV and TSV that come back as they were")
struct DelimitedTextRoundTripTests {
    /// Gives the same numbers in every run, so that a failure can be repeated.
    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state ^= state >> 12
            state ^= state << 25
            state ^= state >> 27
            return state &* 0x2545_F491_4F6C_DD1D
        }
    }

    private static let options = [",", ";", "\t", "、"].map {
        DelimitedTextOptions(separator: Character($0), unescapesProtectedFormulas: true)
    }

    private static func column(_ values: [CellValue]) -> Worksheet { Worksheet(name: "Sheet1", rows: values.map { [Cell($0)] }) }

    // MARK: - Text

    @Test("Removing the apostrophe gives every text back exactly",
          arguments: options, [DelimitedTextOptions.FormulaEscaping.all, .formulasOnly])
    func escapingIsReversible(options: DelimitedTextOptions, escaping: DelimitedTextOptions.FormulaEscaping) throws {
        var options = options
        options.formulaEscaping = escaping
        // Types would be detected otherwise: the text 12 is a number without quotes that CSV could tell apart.
        options.infersTypes = false
        let pieces = ["'", "'", "''", "=", "+", "-", "@", "|", "\t", "\r", "\n", "\r\n", " ", "\u{FEFF}", "\u{3000}", "＝", "＠", "\u{301}",
                      ",", ";", "\"", "1", "a", "A1", "é", "日本", "👩‍👩‍👧", "#N/A", "TRUE", "0"]
        var generator = Generator(state: 0x5EED)
        var texts = ["'", "''", "'=", "''=1", "'''", "''''@x", "'\t", "'\u{301}=", "= ", "'-5", "-5", "' =1", "' a", "'a",
                     "x;=cmd|' /C calc'!A0"]
        for _ in 0..<4_000 {
            texts.append((0..<Int.random(in: 1...6, using: &generator)).map { _ in pieces.randomElement(using: &generator) ?? "" }.joined())
        }
        let text = try Self.column(texts.map(CellValue.text)).csv(options: options)
        let restored = try Worksheet(csv: text, options: options)
        for (row, original) in texts.enumerated() {
            guard case .text(let result)? = restored[row + 1, 1]?.value, result.isExactly(original) else {
                Issue.record("\(original.debugDescription) came back as \(String(describing: restored[row + 1, 1]?.value))")
                continue
            }
        }
    }

    @Test("Text that would run as a formula always starts with an apostrophe") func noTextRuns() throws {
        for text in ["=1", "+1", "-1", "@A", "\t=1", "\r=1", " =1", "'=1", "''=1"] {
            let field = try Self.column([.text(text)]).csv(options: .init(infersTypes: false))
            #expect(field.hasPrefix("'") || field.hasPrefix("\"'"), "\(text.debugDescription)")
        }
    }

    @Test("Separators of other regions are quoted", arguments: [
        ("x;=cmd", "\"x;=cmd\""), ("a,b", "\"a,b\""), ("a\tb", "\"a\tb\""), ("a b", "a b")
    ])
    func separators(text: String, field: String) throws {
        let sheet = Self.column([.text(text)])
        #expect(try sheet.csv() == field)
        #expect(try sheet.csv(options: .init(separator: ";")) == field)
        #expect(try sheet.csv(options: .tsv) == (text.contains("\t") ? field : text))
    }

    // MARK: - Numbers

    @Test("Every number comes back with all its bits", arguments: options) func numbers(options: DelimitedTextOptions) throws {
        var values: [Double] = [0, 1e15, 1e16, 1e20, 999_999_999_999_999, 1_234_567_890_123_456, 0x1p53, 0x1p53 - 1, 0x1p62, 0x1p63, 0x1p64,
                                0.1 + 0.2, 1e-300, 1e300, .greatestFiniteMagnitude, .leastNormalMagnitude, .leastNonzeroMagnitude, .pi]
        for exponent in -300...300 {
            values.append(try #require(Double("1e\(exponent)")))
            values.append(try #require(Double("1.2345678901234567e\(exponent)")))
        }
        var generator = Generator(state: 42)
        for _ in 0..<5_000 {
            let bits = Double(bitPattern: generator.next())
            if bits.isFinite { values.append(bits) }
            values.append(Double.random(in: 1e15...1e20, using: &generator).rounded())
            values.append(Double.random(in: 1e14...1e16, using: &generator))
        }
        values += values.map { -$0 }
        let text = try Self.column(values.map(CellValue.number)).csv(options: options)
        let restored = try Worksheet(csv: text, options: options)
        for (row, value) in values.enumerated() {
            let result = restored[row + 1, 1]?.value.doubleValue
            #expect(result?.bitPattern == value.bitPattern, "\(value) came back as \(String(describing: restored[row + 1, 1]?.value))")
        }
    }

    @Test("Integers with 16 digits and more are written with an exponent", arguments: [
        (999_999_999_999_999, "999999999999999"), (1e15, "1e+15"), (-1e15, "-1e+15"), (1_234_567_890_123_456, "1.234567890123456e+15"),
        (0x1p53, "9.007199254740992e+15"), (1.5e18, "1.5e+18"), (-0.0, "-0")
    ] as [(Double, String)])
    func longIntegers(value: Double, text: String) throws {
        #expect(try Self.column([.number(value)]).csv() == text)
    }

    // MARK: - Separator line

    @Test("A first line with the separator is read on request", arguments: [
        "sep=;\r\na;1,5", "SEP=;\na;1,5", "\u{FEFF}sep=;\ra;1,5"
    ])
    func separatorLine(text: String) throws {
        let sheet = try Worksheet(csv: text, options: .init(readsSeparatorLine: true))
        #expect(sheet["A1"]?.value == .text("a") && sheet["B1"]?.value == .text("1,5") && sheet.cells.count == 2)
        #expect(try Worksheet(csv: text, options: .init(separator: ";"))["A1"]?.value.textOrNil?.lowercased() == "sep=")
    }

    @Test("Other first lines are data", arguments: ["sep=\na,b", "sep=ab\na,b", "a,b", "sep", "sep=\"\na,b"])
    func noSeparatorLine(text: String) throws {
        #expect(DelimitedTextCodec.readSeparatorLine(text) == nil)
    }

    @Test func separatorLineAlone() throws {
        #expect(try Worksheet(csv: "sep=|", options: .init(readsSeparatorLine: true)).cells.isEmpty)
    }

    // MARK: - Losses

    @Test("Dates from a file do not count as changed by their last bits") func inexactDates() throws {
        let dates = (0..<500).map { Cell(.date(Date(timeIntervalSince1970: 1.78e9 + Double($0) * 1234.56789 + 1e-7))) }
        #expect(try Worksheet(name: "S", rows: [dates]).csvWithLosses(options: .csv).losses.changedType.count == 0)
    }

    @Test("The cells that change are counted") func losses() throws {
        let sheet = Worksheet(name: "S", rows: [
            ["12", "007", "", "x"], ["true", "2024-01-01", "#N/A", "1,5"], ["=1", "'=1", "'a", Cell(.error(.na))], [1e15, 0.1, true, "-5"]
        ])
        let (text, losses) = try sheet.csvWithLosses(options: .csv)
        #expect(try text == sheet.csv())
        #expect(losses.changedType.count == 4 && losses.changedType.first?.description == "A1")
        #expect(losses.protectedText.count == 3 && losses.protectedText.first?.description == "A3")
        // These options give the protected text back, but still change the types of other text.
        let reversible = try sheet.csvWithLosses(options: .init(infersTypes: false)).losses
        #expect(reversible.changedType.count == 4, "Numbers, flags and errors become text")
    }

    // MARK: - Sidecar

    private static func richSheet() throws -> Worksheet {
        let date = Date(timeIntervalSince1970: 1_780_272_000.125)
        var sheet = Worksheet(name: "Sales", rows: [
            ["Item", "Amount", "Code"], ["12", Cell(1.5, style: CellStyle(numberFormat: "#,##0.00")), "=1+1"],
            ["", Cell(.date(date), style: CellStyle(numberFormat: "d mmm")), "'=x"], [Cell(.error(.na)), true, 1e-300]
        ])
        sheet["D2"] = Cell(3, style: CellStyle(isBold: true), formula: "B2*2")
        sheet["F9"] = Cell(.blank, style: CellStyle(backgroundColor: "FFFF00"))
        sheet["A6"] = Cell("link", hyperlink: "https://example.com", phoneticText: "リンク")
        sheet.columnWidths = [2: 20]
        sheet.rowHeights = [1: 30]
        sheet.hiddenRows = [4]
        sheet.mergedRanges = [try CellRange("A8:B8")]
        sheet.freezePane = WorksheetFreezePane(frozenRows: 1)
        sheet.comments = [try CellAddress("B2"): CellComment(text: "Checked")]
        sheet.definedNames = ["Rate": "Sales!$B$2"]
        return sheet
    }

    @Test("Text and sidecar together lose nothing", arguments: [
        DelimitedTextOptions.csv, .tsv, .init(formulaEscaping: .none), .init(writesUTF8BOM: true)
    ])
    func sidecar(options: DelimitedTextOptions) throws {
        let sheet = try Self.richSheet()
        let (text, sidecar) = try sheet.csvWithSidecar(options: options)
        #expect(try text == sheet.csv(options: options))
        let json = try JSONEncoder().encode(sidecar)
        let restored = try Worksheet(csv: text, sidecar: JSONDecoder().decode(DelimitedTextSidecar.self, from: json))
        #expect(restored == sheet)
        for (address, cell) in sheet.cells { #expect(restored.cells[address] == cell, "\(address)") }
    }

    @Test("Changes of the text win over the sidecar") func editedText() throws {
        let (text, sidecar) = try Self.richSheet().csvWithSidecar()
        let edited = text.replacingOccurrences(of: "1.5,'=1+1,3", with: "2.5,,4") + "new,7"
        let sheet = try Worksheet(csv: edited, sidecar: sidecar)
        #expect(sheet["B2"] == Cell(2.5, style: CellStyle(numberFormat: "#,##0.00")))
        #expect(sheet["C2"] == nil, "The text was emptied")
        #expect(sheet["D2"] == Cell(4, style: CellStyle(isBold: true)), "The formula does not give 4")
        #expect(sheet["A2"]?.value == .text("12") && sheet["C3"]?.value == .text("'=x"), "These are unchanged")
    }

    @Test("An apostrophe that somebody adds is a change", arguments: [
        (DelimitedTextOptions.csv, CellValue.text("'12")), (.init(formulaEscaping: .formulasOnly), .text("'12")),
        (.init(formulaEscaping: .none), .text("'12"))
    ])
    func addedApostrophe(options: DelimitedTextOptions, expected: CellValue) throws {
        let sheet = Worksheet(name: "S", rows: [["12", "x", 12, "=1"]])
        let (text, sidecar) = try sheet.csvWithSidecar(options: options)
        #expect(text == (options.formulaEscaping == .none ? "12,x,12,=1" : "12,x,12,'=1"))
        let edited = try Worksheet(csv: "'12,',13,'=2", sidecar: sidecar)
        #expect(edited["A1"]?.value == expected && edited["B1"]?.value == .text("'") && edited["C1"]?.value == .number(13))
        #expect(edited["D1"]?.value == .text(options.formulaEscaping == .none ? "'=2" : "=2"))
        // Without escaping, an apostrophe in front of a formula is one that was not there.
        let prefixed = try Worksheet(csv: "12,x,12,'=1", sidecar: sidecar)
        #expect(prefixed["D1"]?.value == .text(options.formulaEscaping == .none ? "'=1" : "=1"))
        let blank = try Worksheet(name: "S", rows: [[1, Cell(), 2]]).csvWithSidecar(options: options).sidecar
        #expect(try Worksheet(csv: "1,',2", sidecar: blank)["B1"]?.value == .text("'"))
    }

    @Test("A sparse sheet stays sparse with its sidecar", arguments: [DelimitedTextOptions.csv, .init(formulaEscaping: .none)])
    func sparseSidecar(options: DelimitedTextOptions) throws {
        var sheet = Worksheet(name: "S", rows: [["a,b"]])
        sheet["XFD40"] = 1
        let (text, sidecar) = try sheet.csvWithSidecar(options: options)
        let fields = try Worksheet(csv: text, options: .init(infersTypes: false), keepsEmptyFields: false)
        #expect(fields.cells.count == 2, "No cells for empty fields, also in between")
        #expect(try Worksheet(csv: text, sidecar: sidecar) == sheet)
        // The same without quotes, which another reader handles.
        #expect(try Worksheet(csv: ",,1\n,,", options: .init(infersTypes: false), keepsEmptyFields: false).cells.count == 1)
        #expect(try Worksheet(csv: ",,1", options: .init(infersTypes: false)).cells.count == 3)
    }

    @Test("U+FEFF and empty text at the edges of a file", arguments: [
        DelimitedTextOptions(infersTypes: false), .init(infersTypes: false, writesUTF8BOM: true), .init(separator: "\t", infersTypes: false)
    ])
    func edges(options: DelimitedTextOptions) throws {
        let sheets: [[[Cell]]] = [
            [["\u{FEFF}"]], [["\u{FEFF}a", "\u{FEFF}b"], ["\u{FEFF}"]], [[""]], [["a"], [""]], [[""], [""]], [["a", ""]]
        ]
        for rows in sheets {
            let sheet = Worksheet(name: "Sheet1", rows: rows)
            let text = try sheet.csv(options: options)
            for restored in [try Worksheet(csv: text, options: options), try Worksheet(csv: Data(text.utf8), options: options)] {
                let expected = sheet.cells.mapValues(\.value)
                let values = restored.cells.mapValues(\.value).filter { $0.value != .text("") || expected[$0.key] != nil }
                #expect(values == expected, "\(rows)")
            }
            let (written, sidecar) = try sheet.csvWithSidecar(options: options)
            #expect(try Worksheet(csv: written, sidecar: sidecar) == sheet)
        }
        #expect(try Worksheet(name: "S", rows: [[""]]).csv() == "\"\"" && Worksheet(name: "S", rows: [["a", ""]]).csv() == "a,")
    }

    @Test("A sidecar of a later version is refused") func laterVersion() throws {
        let json = try String(decoding: JSONEncoder().encode(Self.richSheet().csvWithSidecar().sidecar), as: UTF8.self)
        #expect(json.contains("\"version\":1"))
        let later = json.replacingOccurrences(of: "\"version\":1", with: "\"version\":2")
        #expect(throws: OfficeError.self) { try JSONDecoder().decode(DelimitedTextSidecar.self, from: Data(later.utf8)) }
    }
}

private extension CellValue {
    var textOrNil: String? { if case .text(let text) = self { text } else { nil } }
}
