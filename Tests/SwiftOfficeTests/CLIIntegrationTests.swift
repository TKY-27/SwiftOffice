import Foundation
import Testing
@testable import SwiftOffice
@testable import SwiftOfficeCLI

@Suite("swiftoffice CLI Parser & Subcommand Integration")
struct CLIIntegrationTests {
    @Test func cliParserShortClusterLongEqualsPassthroughAndErrors() throws {
        let specs = [
            OptionSpec("json", short: "j"),
            OptionSpec("strict", short: "s"),
            OptionSpec("output", short: "o", arity: .single),
            OptionSpec("set", arity: .repeating)
        ]
        let args: ArraySlice<String> = ["-js", "-o", "out.docx", "--set=A=1", "--set", "B=2", "--", "-literal.docx"][...]
        let parsed = try CLIParser.parse(args, specs: specs)
        #expect(parsed.has("json"))
        #expect(parsed.has("strict"))
        #expect(parsed.value("output") == "out.docx")
        #expect(parsed.allValues("set") == ["A=1", "B=2"])
        #expect(parsed.positionals == ["-literal.docx"])

        #expect(throws: CLIUsageError.self) {
            try CLIParser.parse(["--unknown"][...], specs: specs)
        }
        #expect(throws: CLIUsageError.self) {
            try CLIParser.parse(["-o", "a", "-o", "b"][...], specs: specs)
        }
    }

    @Test func cliEndToEndInfoValidateReplaceRecalcTextExportAndBench() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("swiftoffice-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let xlsxIn = dir.appendingPathComponent("model.xlsx")
        let xlsxReplaced = dir.appendingPathComponent("replaced.xlsx")
        let pdfOut = dir.appendingPathComponent("out.pdf")
        let svgOut = dir.appendingPathComponent("out.svg")
        let csvOut = dir.appendingPathComponent("out.csv")

        var sheet = Worksheet(name: "Revenue", rows: [
            ["Region", "Q1", "Q2"],
            ["{{REGION}}", 150, 250]
        ])
        try sheet.set(Cell(.blank, formula: "SUM(B2:C2)"), at: "D2")
        try Workbook(sheets: [sheet]).write(to: xlsxIn)

        #expect(try SwiftOfficeCLI.run(["--version"]) == 0)
        #expect(try SwiftOfficeCLI.run(["--help"]) == 0)
        #expect(try SwiftOfficeCLI.run(["info", "--json", xlsxIn.path]) == 0)
        #expect(try SwiftOfficeCLI.run(["validate", "--strict", "--json", xlsxIn.path]) == 0)
        #expect(try SwiftOfficeCLI.run([
            "replace", xlsxIn.path, "-o", xlsxReplaced.path, "--set", "{{REGION}}=APAC"
        ]) == 0)
        #expect(try SwiftOfficeCLI.run(["recalc", xlsxReplaced.path]) == 0)
        #expect(try SwiftOfficeCLI.run(["text", "--markdown", xlsxReplaced.path]) == 0)
        #expect(try SwiftOfficeCLI.run(["export", xlsxReplaced.path, "--format", "pdf", "-o", pdfOut.path]) == 0)
        #expect(try SwiftOfficeCLI.run(["export", xlsxReplaced.path, "--format", "svg", "-o", svgOut.path]) == 0)
        #expect(try SwiftOfficeCLI.run(["export", xlsxReplaced.path, "--format", "csv", "-o", csvOut.path]) == 0)
        #expect(try SwiftOfficeCLI.run(["bench", "--iterations", "1", "--json"]) == 0)

        let reopened = try Workbook(contentsOf: xlsxReplaced)
        #expect(try reopened.sheets[0].cell(at: "A2")?.value == .text("APAC"))
        #expect(try reopened.sheets[0].cell(at: "D2")?.value == .number(400))
        #expect(try Data(contentsOf: pdfOut).starts(with: Data("%PDF-".utf8)))
        #expect(try String(decoding: Data(contentsOf: svgOut), as: UTF8.self).contains("<svg"))
        #expect(try String(decoding: Data(contentsOf: csvOut), as: UTF8.self).contains("APAC,150,250,400"))
    }

    @Test func cliRejectsInvalidOptionsAndSubcommandsWithUsageErrors() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("swiftoffice-cli-err-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let docxPath = dir.appendingPathComponent("doc.docx")
        try WordDocument(blocks: [.paragraph("Hello")]).write(to: docxPath)

        #expect(throws: CLIUsageError.self) {
            try SwiftOfficeCLI.run(["unknown-cmd"])
        }
        #expect(throws: CLIUsageError.self) {
            try SwiftOfficeCLI.run(["export", docxPath.path, "--format", "pdf", "--scale", "0"])
        }
        #expect(throws: CLIUsageError.self) {
            try SwiftOfficeCLI.run(["export", docxPath.path, "--format", "jpeg", "--quality", "1.5"])
        }
        #expect(throws: CLIUsageError.self) {
            try SwiftOfficeCLI.run(["bench", "--iterations", "0"])
        }
        #expect(throws: CLIUsageError.self) {
            try SwiftOfficeCLI.run(["recalc", docxPath.path])
        }
    }
}
