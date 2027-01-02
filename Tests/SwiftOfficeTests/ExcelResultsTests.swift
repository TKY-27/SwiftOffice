import Foundation
import SwiftOffice
import SwiftXLSX
import Testing

// Excel 16.112 for Mac, Japanese region. Each result includes the entire recorded spill rectangle.
struct ExcelResultsTests {
    private struct Recording: Decodable {
        let data: [String: Value]
        let cases: [Sample]
    }

    private struct Sample: Decodable {
        let sheet: Int
        let row: Int
        let formula: String
        let excel: [[Value]]
        let reason: String?
        let expected: [[Value]]?
    }

    private struct Value: Decodable {
        let cell: CellValue

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let number = try? value.decode(Double.self) {
                cell = .number(number)
            } else if let flag = try? value.decode(Bool.self) {
                cell = .boolean(flag)
            } else {
                let text = try value.decode(String.self)
                cell = ExcelError(rawValue: text).map(CellValue.error) ?? .text(text)
            }
        }

        func matches(_ actual: CellValue, rounding: Double = 0) -> Bool {
            if case .number(let a) = actual, case .number(let b) = cell {
                return abs(a - b) <= max(rounding, max(abs(a), abs(b)) * 1e-9)
            }
            return cell == actual || (cell == .text("") && actual == .blank)
        }
    }

    /// Excel lost digits of these, which the exact results show: `ASINH(x)` is `x - x^3/6`, for example.
    private static let exactResults: [String: Double] = [
        "ASINH(1E-10)": 1e-10, "FISHER(1E-10)": 1e-10, "FISHERINV(1E-10)": 1e-10, "GAUSS(1E-10)": 3.989422804014327e-11,
        "BESSELK(20,3)": 7.148966692015483e-10
    ]
    /// A matrix times its inverse. Excel has 0 where rounding leaves this much, next to ones.
    private static let roundingErrors: [String: Double] = [
        "MMULT({1E-15,2E-15;3E-15,4E-15},MINVERSE({1E-15,2E-15;3E-15,4E-15}))": 1e-15
    ]

    @Test(arguments: [("ExcelResults", 1_670), ("ExcelBoundaries", 346), ("ExcelIntervals", 398), ("ExcelCommon", 400),
                      ("ExcelGroups", 358), ("ExcelMath", 428)])
    func recordedExcelResults(_ fixture: String, count: Int) throws {
        let recording = try JSONDecoder().decode(Recording.self, from: fixtureData("\(fixture).json"))
        let table = SpreadsheetTable(name: "Sales", sheetName: "Data", range: try CellRange("G1:J7"),
                                     columnNames: ["Name", "Age", "City", "Pay"])
        var data = Worksheet(name: "Data", tables: [table])
        for (address, value) in recording.data { data[address] = Cell(value.cell) }
        data["C1"]?.phoneticText = "アップル"
        data["X1"] = Cell(formula: "SUM(A1:A3)*2")
        data["X2"] = Cell(formula: "SEQUENCE(1,2)")
        var sheets = [data, Worksheet(name: "Values"), Worksheet(name: "Arrays")]
        for sample in recording.cases {
            sheets[sample.sheet][sample.row, 2] = Cell(formula: sample.formula)
        }
        var book = Workbook(sheets: sheets, definedNames: ["Rate": "0.25"])
        book.recalculate(options: .init(nowProvider: { Date(timeIntervalSince1970: 1_780_272_000) }))
        #expect(recording.cases.count == count)
        for sample in recording.cases {
            var agrees = true
            let sheet = book.sheets[sample.sheet]
            if let exact = Self.exactResults[sample.formula] {
                let value = try #require(sheet[sample.row, 2]?.value.doubleValue)
                #expect(abs(value - exact) <= 1e-14 * exact, "\(sample.formula) gave \(value)")
                continue
            }
            let rounding = Self.roundingErrors[sample.formula] ?? 0
            if fixture == "ExcelGroups" || fixture == "ExcelMath" {
                let spill = sheet[sample.row, 2]?.spillTargetRange
                #expect((spill?.rowCount ?? 1) == sample.excel.count && (spill?.columnCount ?? 1) == sample.excel.first?.count,
                        "\(sample.formula)")
            }
            for (r, row) in sample.excel.enumerated() {
                for (c, result) in row.enumerated() {
                    let actual = sheet[sample.row + r, 2 + c]?.value ?? .blank
                    if !result.matches(actual, rounding: rounding) { agrees = false }
                    let expected = sample.expected?[r][c] ?? result
                    if !expected.matches(actual, rounding: rounding) {
                        Issue.record("\(sample.formula) [\(r),\(c)] got \(actual), expected \(expected.cell)")
                    }
                }
            }
            if agrees != (sample.reason == nil) { Issue.record("Unexpected agreement status for \(sample.formula)") }
        }
    }
}

@Suite("Workbooks in conversions and commands")
struct SpreadsheetConversionTests {
    private func issues(_ sheet: Worksheet, to format: OfficeSaveFormat = .csv) -> [ConversionIssue] {
        OfficeDocument.spreadsheet(Workbook(sheets: [sheet])).conversionIssues(to: format)
    }

    @Test("A plain workbook that was saved and opened loses nothing in CSV", arguments: [OfficeSaveFormat.csv, .tsv])
    func plainWorkbook(format: OfficeSaveFormat) throws {
        let date = Date(timeIntervalSince1970: 1_780_272_000)
        let sheet = Worksheet(name: "Data", rows: [["Name", 1.5, true], ["007", Cell(.date(date)), Cell(.error(.na))]])
        #expect(issues(sheet, to: format).isEmpty)
        for container in [OfficeSaveFormat.xlsx, .ods] {
            let saved = try OfficeDocument.spreadsheet(Workbook(sheets: [sheet])).conversion(to: container).data
            #expect(try OfficeDocument(data: saved).conversionIssues(to: format).isEmpty, "\(container)")
        }
    }

    @Test("Formatting is still reported after opening a file", arguments: [
        CellStyle(isBold: true), CellStyle(backgroundColor: "FFFF00"), CellStyle(numberFormat: "0.00"), CellStyle(alignment: .center)
    ])
    func formatting(style: CellStyle) throws {
        let sheet = Worksheet(name: "Data", rows: [["a", Cell(1, style: style)]])
        let reopened = try OfficeDocument(data: OfficeDocument.spreadsheet(Workbook(sheets: [sheet])).data())
        #expect(reopened.conversionIssues(to: .csv).map(\.code) == ["CSV_CONTENT_DROPPED"])
    }

    @Test("The initializer of the CSV options is still the one with six arguments") func optionsInitializer() {
        typealias Options = DelimitedTextOptions
        typealias Make = (Character, Bool, Bool, Options.FormulaEscaping, Bool, Options.LineEnding) -> Options
        // The plain name must not be ambiguous. This only has to compile.
        let plain = DelimitedTextOptions.init
        let typed: Make = DelimitedTextOptions.init
        let labeled = DelimitedTextOptions.init(separator:infersTypes:unescapesProtectedFormulas:formulaEscaping:writesUTF8BOM:lineEnding:)
        let expected = DelimitedTextOptions(separator: ";", infersTypes: false, lineEnding: .lf)
        #expect([plain, typed, labeled].allSatisfy { $0(";", false, false, .all, false, .lf) == expected })
        #expect(!expected.readsSeparatorLine && DelimitedTextOptions(readsSeparatorLine: true).readsSeparatorLine)
        #expect(DelimitedTextOptions() == .csv)
    }

    @Test("CSV names the cells that do not come back as they were") func lossyCells() throws {
        var sheet = Worksheet(name: "Data", rows: [["plain", "x"], [3, "12"], ["TRUE", "=1+1"], ["'=x", "1e5"]])
        sheet["C9"] = Cell(formula: "1+1")
        let issues = issues(sheet)
        #expect(issues.map(\.code) == ["CSV_FORMULAS_AS_VALUES", "CSV_TYPE_CHANGED", "CSV_TEXT_ESCAPED"])
        #expect(issues[1].location == .sheet(0, name: "Data", cell: "B2") && issues[1].message.hasPrefix("3 cells, first B2"))
        #expect(issues[2].location == .sheet(0, name: "Data", cell: "B3") && issues[2].message.hasPrefix("2 cells, first B3"))
        #expect(issues.allSatisfy { $0.severity == .warning })
    }

    @Test("Replacing text keeps results that only Excel can calculate") func replaceKeepsSavedResults() throws {
        var sheet = Worksheet(name: "Data", rows: [["{{who}}", 1], ["abc", 2]])
        sheet["D1"] = Cell(42, formula: "XLOOKUP(\"^a.c$\",A1:A2,B1:B2,0,3)")
        sheet["D2"] = Cell("/reports/[a.xlsx]Data", formula: "CELL(\"filename\",A1)")
        sheet["D3"] = Cell(7, formula: "CUBEVALUE(\"Sales\",\"[Total]\")")
        sheet["D4"] = Cell(0, formula: "B1+B2")
        let input = try OfficeDocument.spreadsheet(Workbook(sheets: [sheet])).data()
        let result = try CLIIntegrationTests.captureCLI(["replace", "-", "--set", "{{who}}=Ann", "-o", "-"], stdin: input)
        #expect(result.code == 0)
        let saved = try Workbook(data: result.stdout).sheets[0]
        #expect(saved["A1"]?.value == .text("Ann"))
        #expect(["D1", "D2", "D3", "D4"].map { saved[$0]?.value } == [.number(42), .text("/reports/[a.xlsx]Data"), .number(7), .number(3)])
    }
}
