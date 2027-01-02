import Foundation
import Testing
@testable import SwiftOffice
@testable import SwiftOfficeCLIKit

@Suite("CSV options and format names")
struct TextFileOptionsTests {
    /// The tests of the C, Python and Node.js libraries use the same text and expect the same results.
    private static let text = Data("code;note;amount\n007;'=1+1;-5\n".utf8)

    private static func cli(_ args: [String], stdin: Data = text) throws -> String {
        String(decoding: try CLIIntegrationTests.captureCLI(args, stdin: stdin).stdout, as: UTF8.self)
    }

    private static func twoSheets() throws -> OfficeDocument {
        var totals = Worksheet(name: "Totals", rows: [["sum"]])
        totals["A2"] = Cell(.number(3), formula: "1+2")
        return OfficeDocument(Workbook(sheets: [Worksheet(name: "Data", rows: [[1]]), totals]))
    }

    @Test func formatNamesHaveOneSpelling() throws {
        for name in FormatName.all { #expect(try FormatName.canonical(".\(name.uppercased())") == name) }
        for (name, format) in ["jpg": "jpeg", "htm": "html", "Markdown": "md", "text": "txt"] {
            #expect(try FormatName.canonical(name) == format)
        }
        for name in ["", "nope", "json"] {
            #expect(throws: OfficeError.invalidArgument("Unknown format '\(name)'.")) { try FormatName.canonical(name) }
        }
        let csv = ["-", "--input-format", "csv"]
        #expect(throws: CLIUsageError.self) { try Self.cli(["convert"] + csv + ["-t", "nope"]) }
        #expect(throws: CLIUsageError.self) { try Self.cli(["export"] + csv + ["-f", "docx"]) }
        let markdown = try Self.cli(["export"] + csv + ["-f", "Markdown"])
        #expect(try markdown.contains("code") && markdown == Self.cli(["export"] + csv + ["-f", "md"]))
    }

    @Test(arguments: [
        #"{"seperator":";"}"#, #"{"separator":";;"}"#, #"{"separator":"\n"}"#, #"{"separator":""}"#, #"{"infersTypes":1}"#,
        #"{"formulaEscaping":"some"}"#, #"{"sheetIndex":0,"sheetName":"Data"}"#, #"{"sheetIndex":2}"#, #"{"sheetName":"x"}"#,
        #"{"separator":null}"#, #"{"sheetIndex":null}"#, #"{"formulaEscaping":null,"separator":";"}"#, "[]", "null", ""
    ])
    func wrongOptionsAreRefused(_ json: String) throws {
        let document = try Self.twoSheets()
        do {
            _ = try document.convertData(to: "csv", options: TextFileOptions(json: json))
            Issue.record("Expected an error")
        } catch OfficeError.invalidArgument {}
    }

    @Test func issuesBelongToTheChosenWorksheet() throws {
        let document = try Self.twoSheets()
        #expect(try document.conversion(to: "csv", password: nil).issues.map(\.code) == ["CSV_FIRST_SHEET_ONLY"])
        for json in [#"{"sheetIndex":1}"#, #"{"sheetName":"TOTALS"}"#] {
            let result = try document.conversion(to: "csv", password: nil, options: TextFileOptions(json: json))
            #expect(String(decoding: result.data, as: UTF8.self) == "sum\r\n3")
            #expect(result.issues.map(\.code) == ["CSV_FORMULAS_AS_VALUES"])
            #expect(result.issues.first?.location == .sheet(1, name: "Totals"))
        }
        let second = try TextFileOptions(json: #"{"sheetIndex":1}"#)
        #expect(throws: OfficeError.self) { try document.convertData(to: "ods", options: second) }
    }

    @Test func onlyTextIsReadWithCSVOptions() throws {
        let workbook = try Self.twoSheets().convertData(to: "xlsx")
        #expect(throws: OfficeError.self) { try OfficeDocument(data: workbook, sourceURL: nil, csv: TextFileOptions()) }
        let options = try TextFileOptions(json: #"{"readsSeparatorLine":true}"#)
        let document = try OfficeDocument(data: Data("sep=;\na;b".utf8), sourceURL: nil, csv: options)
        #expect(try document.convertData(to: "tsv") == Data("a\tb".utf8))
    }

    @Test func commandLineSeparatorsTypesAndEscaping() throws {
        let read = ["convert", "-", "--input-format", "csv"], semicolon = ["-t", "csv", "--input-separator", ";"]
        func run(_ args: [String]) throws -> String { try Self.cli(read + args) }
        #expect(try run(semicolon) == "code,note,amount\r\n007,''=1+1,-5")
        #expect(try run(semicolon + ["--delimiter=|", "--formula-escaping", "none"]) == "code|note|amount\r\n007|'=1+1|-5")
        #expect(try run(semicolon + ["--no-infer-types"]) == "code,note,amount\r\n007,''=1+1,'-5")
        #expect(try run(semicolon + ["--no-infer-types", "--formula-escaping=formulasOnly"])
            == "code,note,amount\r\n007,''=1+1,-5")
        #expect(try run(semicolon + ["--separator=\\t"]) == "code\tnote\tamount\r\n007\t''=1+1\t-5")
        // Without CSV as the result, the separator can only be the one of the input.
        #expect(try run(["-t", "txt", "--separator", ";"]).contains("007\t"))
        for args in [
            ["-t", "txt", "--sheet", "1"], ["-t", "ods", "--formula-escaping", "all"],
            ["-t", "csv", "--separator=;", "--delimiter=;"], ["-t", "csv", "--separator=;;"],
            ["-t", "txt", "--input-separator=;", "--separator=BAD"], ["-t", "txt", "--input-separator=;", "--delimiter=;"],
            ["-t", "txt", "--separator=BAD"], ["-t", "csv", "--input-separator="], ["-t", "csv", "--formula-escaping=some"]
        ] {
            #expect(throws: CLIUsageError.self) { try run(args) }
        }
        let workbook = try Self.twoSheets().convertData(to: "xlsx")
        for args in [["-t", "ods", "--separator=;"], ["-t", "csv", "--input-separator=;"]] {
            #expect(throws: CLIUsageError.self) { try Self.cli(["convert", "-"] + args, stdin: workbook) }
        }
    }

    @Test func commandLineWorksheets() throws {
        let workbook = try Self.twoSheets().convertData(to: "xlsx")
        for command in [["convert", "-", "-t", "csv"], ["export", "-", "-f", "csv"]] {
            func sheet(_ args: [String]) throws -> String {
                try Self.cli(command + args, stdin: workbook).trimmingCharacters(in: .newlines)
            }
            #expect(try sheet([]) == "1")
            #expect(try sheet(["--sheet", "1"]) == "1")
            #expect(try sheet(["--sheet", "totals"]) == "sum\r\n3")
            #expect(try sheet(["--sheet", "2"]) == "sum\r\n3")
            for wrong in ["0", "3", "-1", "None"] {
                #expect(throws: CLIUsageError.self) { try sheet(["--sheet", wrong]) }
            }
        }
        #expect(throws: CLIUsageError.self) {
            try Self.cli(["export", "-", "-f", "csv", "--page=1", "--sheet=1"], stdin: workbook)
        }
    }

    @Test func replaceCanLeaveResultsAlone() throws {
        var sheet = Worksheet(name: "S", rows: [["{{NAME}}"]])
        sheet["B1"] = Cell(.number(7), formula: "1+1")
        let data = try Workbook(sheets: [sheet]).data()
        let cases: [(options: [String], expected: CellValue)] = [([], .number(2)), (["--no-recalc"], .number(7))]
        for (options, expected) in cases {
            let args = ["replace", "-", "-o", "-", "--set", "{{NAME}}=Ada"] + options
            let result = try Workbook(data: CLIIntegrationTests.captureCLI(args, stdin: data).stdout)
            #expect(result.sheets[0]["A1"]?.value == .text("Ada"))
            #expect(result.sheets[0]["B1"]?.value == expected)
        }
    }
}
