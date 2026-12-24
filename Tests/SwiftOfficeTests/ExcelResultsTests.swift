import Foundation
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

        func matches(_ actual: CellValue) -> Bool {
            if case .number(let a) = actual, case .number(let b) = cell {
                return abs(a - b) <= max(1e-12, max(abs(a), abs(b)) * 1e-9)
            }
            return cell == actual || (cell == .text("") && actual == .blank)
        }
    }

    @Test(arguments: [("ExcelResults", 1_670), ("ExcelBoundaries", 346), ("ExcelIntervals", 398), ("ExcelCommon", 400),
                      ("ExcelGroups", 358), ("ExcelMath", 428)])
    func recordedExcelResults(_ fixture: String, count: Int) throws {
        let url = try #require(Bundle.module.url(forResource: fixture, withExtension: "json", subdirectory: "Fixtures"))
        let recording = try JSONDecoder().decode(Recording.self, from: Data(contentsOf: url))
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
            if fixture == "ExcelGroups" || fixture == "ExcelMath" {
                let spill = sheet[sample.row, 2]?.spillTargetRange
                #expect((spill?.rowCount ?? 1) == sample.excel.count && (spill?.columnCount ?? 1) == sample.excel.first?.count,
                        "\(sample.formula)")
            }
            for (r, row) in sample.excel.enumerated() {
                for (c, result) in row.enumerated() {
                    let actual = sheet[sample.row + r, 2 + c]?.value ?? .blank
                    if !result.matches(actual) { agrees = false }
                    let expected = sample.expected?[r][c] ?? result
                    if !expected.matches(actual) {
                        Issue.record("\(sample.formula) [\(r),\(c)] got \(actual), expected \(expected.cell)")
                    }
                }
            }
            if agrees != (sample.reason == nil) { Issue.record("Unexpected agreement status for \(sample.formula)") }
        }
    }
}
