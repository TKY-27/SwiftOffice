import Foundation
import Testing
@testable import SwiftOffice
@testable import SwiftOfficeCLIKit

@Suite("Command line", .serialized)
struct CLIIntegrationTests {
    // The CLI's input and output hooks are shared across test suites.
    private static let ioLock = NSLock()

    static func captureCLI(
        _ args: [String],
        stdin: Data? = nil
    ) throws -> (code: Int32, stdout: Data) {
        ioLock.lock()
        defer { ioLock.unlock() }
        var captured = Data()
        SwiftOfficeCLI.stdinProvider = stdin.map { payload in { payload } }
        SwiftOfficeCLI.stdoutSink = { chunk in captured.append(chunk) }
        defer {
            SwiftOfficeCLI.stdinProvider = nil
            SwiftOfficeCLI.stdoutSink = nil
        }
        let code = try SwiftOfficeCLI.run(args)
        return (code, captured)
    }

    @Test func cliRejectsDisguisedNonOfficeInput() throws {
        for input in ["<html>Report</html>", "not an archive", "%PDF-1.7"] {
            do {
                _ = try Self.captureCLI(["text", "-"], stdin: Data(input.utf8))
                Issue.record("Expected an input error")
            } catch {
                #expect(String(describing: error).contains("not an Office document"))
            }
        }
    }

    @Test func delimitedTextFromStandardInput() throws {
        let result = try Self.captureCLI(["convert", "-", "--input-format", "tsv", "--to", "csv"], stdin: Data("tea\t3\n".utf8))
        #expect(result.code == 0 && String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .newlines) == "tea,3")
        let info = try Self.captureCLI(["info", "-", "--input-format", "csv"], stdin: Data("tea,3\n".utf8))
        let text = String(decoding: info.stdout, as: UTF8.self)
        #expect(text.contains("Format:   xlsx\n") && text.contains("1 sheet, 1 page, 0 tables, 0 formulas"))
        #expect(try Self.captureCLI([]).code == 2)
    }

    @Test func delimitedExportChecksSheetNumberBeforeSubtractingOne() throws {
        let input = Data("tea,3\n".utf8)
        for format in ["csv", "tsv"] {
            let args = ["export", "-", "--input-format", "csv", "--format", format]
            for page in [Int.min, 0, 2] {
                #expect(throws: CLIUsageError.self) {
                    try Self.captureCLI(args + ["--page=\(page)"], stdin: input)
                }
            }
            #expect(try Self.captureCLI(args + ["--page=1"], stdin: input).code == 0)
        }
    }

    @Test func pictureWarningsMatchSinglePageConversion() throws {
        var sheet = Worksheet(name: "Data", rows: [[42]])
        sheet.cells[try CellAddress("A1")]?.lostLegacyFormula = true
        var book = Workbook(sheets: [sheet], variant: .xlsm)
        book.importIssues = [ValidationIssue(severity: .warning, code: "IMPORT_CONTENT_DROPPED", message: "Missing chart")]
        let document = OfficeDocument.spreadsheet(book)
        let issues = SwiftOfficeCLI.pictureConversionIssues(document)
        #expect(issues.map(\.code) == ["IMPORT_CONTENT_DROPPED", "XLSX_LEGACY_FORMULA_LOST", "MACROS_DROPPED"])
        #expect(try issues == document.conversion(to: "svg", password: nil).issues)
    }

    #if !os(WASI) // The library opens and saves no files there.
    @Test func validateReportsEveryFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = ["good.docx", "bad.docx", "also-good.docx"].map { folder.appendingPathComponent($0) }
        let data = try WordDocument(blocks: [.paragraph("text")]).data()
        for path in paths { try (path.lastPathComponent == "bad.docx" ? data.prefix(200) : data).write(to: path) }
        let result = try Self.captureCLI(["validate"] + paths.map(\.path))
        let lines = String(decoding: result.stdout, as: UTF8.self).split(separator: "\n")
        #expect(result.code == 1 && lines.filter { $0.hasPrefix("[PASS]") }.count == 2)
        #expect(lines.contains { $0.hasPrefix("[FAIL]") && $0.contains("bad.docx") })
        #expect(lines.contains { $0.contains("UNREADABLE_FILE") && $0.contains("may be incomplete") })
        #expect(throws: OfficeError.self) { try Self.captureCLI(["validate", paths[1].path]) }
    }
    #endif

    @Test func aFailedConversionSaysWhy() throws {
        var sheet = Worksheet(name: "S")
        sheet["A1"] = Cell(formula: "1+")
        let issues = OfficeDocument(Workbook(sheets: [sheet])).conversionIssues(to: .xlsx)
        let issue = try #require(issues.last)
        #expect(issue.code == "CONVERSION_FAILED" && issue.severity == .error && issue.message.contains("A1"))
    }

    @Test func helpAsksForConsentOnlyForMacros() throws {
        let help = String(decoding: try Self.captureCLI(["--help"]).stdout, as: UTF8.self)
        let line = try #require(help.split(separator: "\n").first { $0.contains("--allow-macros") })
        #expect(line.contains("files with macros"))
        let template = WordDocument(blocks: [.paragraph("plain template")], variant: .dotx)
        #expect(try Self.captureCLI(["text", "-"], stdin: template.data()).code == 0)
    }

    @Test func cliParserShortClusterLongEqualsPassthroughAndErrors() throws {
        let specs = [
            OptionSpec("json", short: "j"),
            OptionSpec("strict", short: "s"),
            OptionSpec("output", short: "o", value: "file"),
            OptionSpec("set", value: "KEY=VALUE", repeats: true)
        ]
        let raw: [String] = ["-js", "-o", "out.docx", "--set=A=1", "--set", "B=2", "--", "-literal.docx"]
        let parsed = try CLIParser.parse(raw[...], specs: specs)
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

    #if !os(WASI) // The library opens and saves no files there.
    @Test func cliEndToEndInfoValidateReplaceRecalcTextExportAndBench() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swiftoffice-cli-\(UUID().uuidString)")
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

        #expect(try Self.captureCLI(["--version"]).code == 0)
        #expect(try Self.captureCLI(["info", "--json", xlsxIn.path]).code == 0)
        #expect(try Self.captureCLI(["validate", "--strict", "--json", xlsxIn.path]).code == 0)
        #expect(try Self.captureCLI([
            "replace", xlsxIn.path, "-o", xlsxReplaced.path, "--set", "{{REGION}}=APAC"
        ]).code == 0)
        #expect(try Self.captureCLI(["recalc", xlsxReplaced.path, "-o", xlsxReplaced.path]).code == 0)
        #expect(try Self.captureCLI(["text", "--markdown", xlsxReplaced.path]).code == 0)
        #expect(try Self.captureCLI(["export", xlsxReplaced.path, "--format", "pdf", "-o", pdfOut.path]).code == 0)
        #expect(try Self.captureCLI(["export", xlsxReplaced.path, "--format", "svg", "-o", svgOut.path]).code == 0)
        #expect(try Self.captureCLI(["export", xlsxReplaced.path, "--format", "csv", "-o", csvOut.path]).code == 0)
        #expect(try Self.captureCLI(["bench", "--iterations", "1", "--json"]).code == 0)

        let reopened = try Workbook(contentsOf: xlsxReplaced)
        #expect(try reopened.sheets[0].cell(at: "A2")?.value == .text("APAC"))
        #expect(try reopened.sheets[0].cell(at: "D2")?.value == .number(400))
        #expect(try Data(contentsOf: pdfOut).starts(with: Data("%PDF-".utf8)))
        #expect(try String(decoding: Data(contentsOf: svgOut), as: UTF8.self).contains("<svg"))
        #expect(try String(decoding: Data(contentsOf: csvOut), as: UTF8.self).contains("APAC,150,250,400"))
    }

    @Test func cliEncryptDecryptConvertInspectWithPasswordStdinAndBinaryPipeIO() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swiftoffice-cli-crypto-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let plainURL = dir.appendingPathComponent("source.xlsx")
        let encURL = dir.appendingPathComponent("encrypted.xlsx")
        let convEncURL = dir.appendingPathComponent("converted-enc.xlsx")

        let wb = Workbook(sheets: [Worksheet(name: "Vault", rows: [["Key", "Secret"], ["Alpha", 777]])])
        let plainBytes = try wb.data()
        try plainBytes.write(to: plainURL)

        // 1. Encrypt with --password-stdin
        let encRes = try Self.captureCLI(
            ["encrypt", plainURL.path, "-o", encURL.path, "--password-stdin"],
            stdin: Data("VaultPass#2026\n".utf8)
        )
        #expect(encRes.code == 0)

        // 2. Inspect encrypted package without password -> surfaces Agile EncryptionMetadata
        let rawInspect = try Self.captureCLI(["inspect", "--json", encURL.path])
        #expect(rawInspect.code == 0)
        let outerReport = try JSONDecoder().decode(PackageInspectionReport.self, from: rawInspect.stdout)
        #expect(outerReport.isEncryptedOOXML == true)
        #expect(outerReport.encryptionMetadata?.scheme == .agile)
        #expect(outerReport.encryptionMetadata?.keyBits == 256)

        // 3. Inspect encrypted package with --password-stdin -> decrypts and inspects inner OPC package
        let authInspect = try Self.captureCLI(
            ["inspect", "--json", "--password-stdin", encURL.path],
            stdin: Data("VaultPass#2026\r\n".utf8)
        )
        #expect(authInspect.code == 0)
        let innerReport = try JSONDecoder().decode(PackageInspectionReport.self, from: authInspect.stdout)
        #expect(innerReport.isEncryptedOOXML == false)
        #expect(innerReport.detectedFormat == .xlsx)

        // 4. Decrypt with --password-stdin directly to `-o -` binary stdout
        let decRes = try Self.captureCLI(
            ["decrypt", encURL.path, "-o", "-", "--password-stdin"],
            stdin: Data("VaultPass#2026\n".utf8)
        )
        #expect(decRes.code == 0)
        let pipedWB = try Workbook(data: decRes.stdout)
        #expect(try pipedWB.sheets[0].cell(at: "B2")?.value == .number(777))

        // 5. Convert with --output-password-stdin
        let convRes = try Self.captureCLI(
            ["convert", plainURL.path, "-o", convEncURL.path, "--output-password-stdin"],
            stdin: Data("OutLock!99\n".utf8)
        )
        #expect(convRes.code == 0)
        let convBytes = try Data(contentsOf: convEncURL)
        #expect(OOXMLCrypto.isEncryptedOOXML(convBytes))
        let reopenedConv = try OfficeDocument(contentsOf: convEncURL, password: "OutLock!99")
        #expect(reopenedConv.plainText().contains("Alpha"))

        // 6. Pipe raw document bytes on `-` stdin into `info --json -` and `text -`
        let stdinInfo = try Self.captureCLI(["info", "--json", "-"], stdin: plainBytes)
        #expect(stdinInfo.code == 0)
        #expect(String(decoding: stdinInfo.stdout, as: UTF8.self).contains("\"<stdin>\""))

        let stdinText = try Self.captureCLI(["text", "-"], stdin: plainBytes)
        #expect(stdinText.code == 0)
        #expect(String(decoding: stdinText.stdout, as: UTF8.self).contains("Alpha"))

        // 7. Reject combining `--password-stdin` or `--output-password-stdin` with `-` document stdin
        #expect(throws: CLIUsageError.self) {
            _ = try Self.captureCLI(["info", "--password-stdin", "-"], stdin: plainBytes)
        }
        #expect(throws: CLIUsageError.self) {
            _ = try Self.captureCLI(
                ["convert", "-", "-o", convEncURL.path, "--output-password-stdin"],
                stdin: plainBytes
            )
        }
    }

    @Test func cliSanitizeFailurePreservesExistingOutput() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("swiftoffice-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let output = dir.appendingPathComponent("existing.docx")
        let original = try WordDocument(blocks: [.paragraph("Original")]).data()
        try original.write(to: output)

        var input = try OPCPackage(data: original)
        let path = "/customXml/item1.xml"
        input.setBinaryPart(path, contentType: "application/xml", data: Data("<item>".utf8))
        input.addRelationship(from: "/word/document.xml", type: OPCNamespaces.relationships + "/customXml", target: path)
        let bytes = try input.serialize()
        do {
            _ = try Self.captureCLI(["sanitize", "--profile", "strict", "--json", "-", "-o", output.path], stdin: bytes)
            Issue.record("CLI reported success despite malformed XML")
        } catch OfficeError.damaged(_, let part) {
            #expect(part == path)
        }
        #expect(try Data(contentsOf: output) == original)
    }

    @Test func cliSanitizeGovernmentMacroDisarmDiffExitCodeAndBIFF8Inspect() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swiftoffice-cli-cdr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let xlsmURL = dir.appendingPathComponent("macro_book.xlsm")
        let cleanURL = dir.appendingPathComponent("sanitized.xlsx")
        let leftURL = dir.appendingPathComponent("left.docx")
        let rightURL = dir.appendingPathComponent("right.docx")
        let biffURL = dir.appendingPathComponent("encrypted_legacy.xls")

        try Self.makeMacroEnabledWorkbookData().write(to: xlsmURL)

        // Macro-enabled .xlsm blocked by default on `info`, permitted with `--allow-macros`
        #expect(throws: OfficeError.self) {
            _ = try Self.captureCLI(["info", xlsmURL.path])
        }
        #expect(try Self.captureCLI(["info", "--allow-macros", xlsmURL.path]).code == 0)

        // `sanitize --profile maximum` opens and disarms .xlsm macros without requiring `--allow-macros`
        let cdrRes = try Self.captureCLI([
            "sanitize", "--profile", "maximum", "--json", xlsmURL.path, "-o", cleanURL.path
        ])
        #expect(cdrRes.code == 0)
        let cdrReport = try JSONDecoder().decode(SanitizeReport.self, from: cdrRes.stdout)
        #expect(cdrReport.rebuiltFile == true)
        #expect(cdrReport.removedUnsupportedItems >= 1)
        let cleanInspect = try OfficeDocument.inspect(data: Data(contentsOf: cleanURL))
        #expect(cleanInspect.hasVBAMacros == false)

        // `diff --exit-code` returns 0 when identical and 1 when modified
        try WordDocument(blocks: [.paragraph("Clause 1")]).write(to: leftURL)
        try WordDocument(blocks: [.paragraph("Clause 2")]).write(to: rightURL)
        #expect(try Self.captureCLI(["diff", "--exit-code", leftURL.path, leftURL.path]).code == 0)
        let diffRun = try Self.captureCLI(["diff", "--json", "--exit-code", leftURL.path, rightURL.path])
        #expect(diffRun.code == 1)
        let decodedDiff = try JSONDecoder().decode(DocumentDiff.self, from: diffRun.stdout)
        #expect(decodedDiff.isIdentical == false)

        // BIFF8 `FILEPASS` (0x002F) inspection surfaces RC4-CryptoAPI EncryptionMetadata
        try Self.makeEncryptedBIFF8FixtureData().write(to: biffURL)
        let biffInspect = try Self.captureCLI(["inspect", "--json", biffURL.path])
        #expect(biffInspect.code == 0)
        let biffReport = try JSONDecoder().decode(PackageInspectionReport.self, from: biffInspect.stdout)
        #expect(biffReport.isCFBContainer == true)
        #expect(biffReport.encryptionMetadata?.cipherAlgorithm == "RC4-CryptoAPI")
        #expect(biffReport.encryptionMetadata?.keyBits == 128)
        for (stated, used) in [(0, 40), (56, 56)] as [(UInt8, Int)] {
            let report = try OfficeDocument.inspect(data: Self.makeEncryptedBIFF8FixtureData(keyBits: stated))
            #expect(report.encryptionMetadata?.keyBits == used)
        }
    }

    @Test func cliRejectsInvalidOptionsAndSubcommandsWithUsageErrors() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swiftoffice-cli-err-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let docxPath = dir.appendingPathComponent("doc.docx")
        try WordDocument(blocks: [.paragraph("Hello")]).write(to: docxPath)

        #expect(throws: CLIUsageError.self) {
            _ = try Self.captureCLI(["unknown-cmd"])
        }
        #expect(throws: CLIUsageError.self) {
            _ = try Self.captureCLI(["export", docxPath.path, "--format", "pdf", "--scale", "0"])
        }
        #expect(throws: CLIUsageError.self) {
            _ = try Self.captureCLI(["export", docxPath.path, "--format", "jpeg", "--quality", "1.5"])
        }
        #expect(throws: CLIUsageError.self) {
            _ = try Self.captureCLI(["bench", "--iterations", "0"])
        }
        #expect(throws: CLIUsageError.self) {
            _ = try Self.captureCLI(["recalc", docxPath.path, "-o", docxPath.path])
        }
    }

    @Test func cliReplaceAcceptsJSONEmptyMapAndPairs() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swiftoffice-cli-w6a-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let inURL = dir.appendingPathComponent("eq.docx")
        let emptyOutURL = dir.appendingPathComponent("empty.docx")
        let eqOutURL = dir.appendingPathComponent("eq-out.docx")
        try WordDocument(blocks: [.paragraph("Formula A=B and {{TOKEN}}.")]).write(to: inURL)

        let emptyRun = try Self.captureCLI([
            "replace", inURL.path, "-o", emptyOutURL.path, "--map-json", "{}"
        ])
        #expect(emptyRun.code == 0)
        #expect(String(decoding: emptyRun.stdout, as: UTF8.self).contains("Replaced 0 occurrences"))

        let eqRun = try Self.captureCLI([
            "replace", inURL.path, "-o", eqOutURL.path,
            "--map-json", #"{"A=B":"X=Y"}"#,
            "{{TOKEN}}=DONE"
        ])
        #expect(eqRun.code == 0)
        let reopened = try OfficeDocument(contentsOf: eqOutURL)
        #expect(reopened.plainText().contains("Formula X=Y and DONE."))
    }
    #endif

    @Test func validationUsesTheRequestedImageLimits() throws {
        let bytes = try PNGCodec.encodeRGBA(width: 2, height: 2, rgba: Array(repeating: 255, count: 16))
        let image = WordImage(image: ImageAsset(data: bytes, formatHint: .png), width: 10, height: 10, altText: "White")
        let document = try WordDocument(blocks: [.paragraph(WordParagraph(content: [.image(image)]))]).data()
        #expect(try Self.captureCLI(["validate", "-"], stdin: document).code == 0)
        let result = try Self.captureCLI(["validate", "--json", "--limit", "maxImagePixels=3", "-"], stdin: document)
        #expect(result.code == 1)
        let reports = try JSONDecoder().decode([SwiftOfficeCLI.FileValidationPayload].self, from: result.stdout)
        #expect(reports.first?.issues.map(\.code).contains("DOCX_INVALID_IMAGE") == true)
    }

    @Test func unknownPageCountIsExplicitlyNull() throws {
        var sheet = Worksheet(name: "Data", rows: [["Visible"]])
        sheet.definedNames["_xlnm.Print_Area"] = "Data!#REF!"
        let bytes = try Workbook(sheets: [sheet]).data()
        let result = try Self.captureCLI(["info", "--json", "-"], stdin: bytes)
        #expect(result.code == 0)
        let json = try #require(try JSONSerialization.jsonObject(with: result.stdout) as? [String: Any])
        #expect(json["pageCount"] is NSNull)
    }

    @Test func csvHeaderBeginningWithPKIsReadAsText() throws {
        let bytes = Data("PK,Name\r\n1,Ana\r\n".utf8)
        let text = try Self.text(["text", "--input-format", "csv", "-"], stdin: bytes)
        #expect(text.contains("PK\tName\n1\tAna"))
    }

    @Test("Help and completions name every command and option")
    func helpAndCompletionsAreComplete() throws {
        let help = try Self.text(["--help"])
        let scripts = try ["zsh", "bash", "fish"].map { shell in
            let result = try Self.captureCLI(["completions", shell])
            #expect(result.code == 0)
            return String(decoding: result.stdout, as: UTF8.self)
        }
        for command in SwiftOfficeCLI.commands {
            #expect(help.contains("  \(command.name) "))
            let commandHelp = try Self.text([command.name, "--help"])
            #expect(try Self.text(["help", command.name]) == commandHelp)
            for option in command.options {
                #expect(commandHelp.contains("--\(option.long)"))
                #expect(!option.help.isEmpty)
                #expect(scripts[0].contains("--\(option.long)") && scripts[1].contains("--\(option.long)"))
                #expect(scripts[2].contains("-l \(option.long)"))
            }
        }
        #expect(scripts[0].hasPrefix("#compdef swiftoffice"))
        // -n takes a value for bench, but is a flag for text. The same applies to -s for replace and validate.
        let bash = scripts[1]
        #expect(bash.contains("bench:-n|bench:--iterations)"))
        #expect(bash.contains("replace:-s|replace:--set)"))
        #expect(!bash.contains("text:-n") && !bash.contains("validate:-s"))
        #expect(!bash.contains("\n    -n|") && !bash.contains("\n    -s|"))
        #expect(throws: CLIUsageError.self) { try Self.captureCLI(["completions", "tcsh"]) }
    }

    #if !os(WASI) // The library opens and saves no files there.
    @Test("Pictures of a document with several pages become numbered files")
    func everyPageIsExported() throws {
        try Self.withFolder { folder in
            let deck = folder.appendingPathComponent("deck.pptx")
            try Presentation(slides: (1 ... 10).map { Slide(title: "Page \($0)") }).write(to: deck)
            let printed = try Self.text(["export", deck.path, "-o", folder.appendingPathComponent("out.svg").path])
            #expect(printed.split(separator: "\n").count == 10)
            let second = try String(contentsOf: folder.appendingPathComponent("out-0002.svg"), encoding: .utf8)
            #expect(second.contains("Page 2"))
            #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("out-0010.svg").path))

            _ = try Self.captureCLI(["convert", deck.path, "--to", "svg", "-o", folder.appendingPathComponent("all").path])
            #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("all/page-0001.svg").path))
            let dotted = folder.appendingPathComponent("out.d", isDirectory: true)
            try FileManager.default.createDirectory(at: dotted, withIntermediateDirectories: true)
            _ = try Self.captureCLI(["export", deck.path, "-f", "svg", "-o", dotted.path])
            #expect(FileManager.default.fileExists(atPath: dotted.appendingPathComponent("page-0010.svg").path))
            #expect(throws: CLIUsageError.self) { try Self.captureCLI(["export", deck.path, "-f", "svg", "-o", "-"]) }
            #expect(try Self.text(["export", deck.path, "-f", "svg", "--page", "3"]).contains("Page 3"))
        }
    }

    @Test("Pages replace older files only when every page can be written")
    func pagesAreReplacedTogether() throws {
        try Self.withFolder { folder in
            let deck = folder.appendingPathComponent("deck.pptx"), first = folder.appendingPathComponent("out-0001.svg")
            try Presentation(slides: [Slide(title: "One"), Slide(title: "Two")]).write(to: deck)
            try Data("old".utf8).write(to: first)
            let blocked = folder.appendingPathComponent("out-0002.svg")
            try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
            let command = ["export", deck.path, "-o", folder.appendingPathComponent("out.svg").path]
            #expect(throws: OfficeError.self) { try Self.captureCLI(command) }
            #expect(try Data(contentsOf: first) == Data("old".utf8))
            try FileManager.default.removeItem(at: blocked)
            #expect(try Self.captureCLI(command).code == 0)
            #expect(try String(contentsOf: first, encoding: .utf8).contains("One"))
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
            #expect(names == ["deck.pptx", "out-0001.svg", "out-0002.svg"])
        }
    }

    @Test("Unknown formats are wrong usage, and a file without a password is not called damaged")
    func messagesForFormatsAndPasswords() throws {
        try Self.withFolder { folder in
            let file = folder.appendingPathComponent("in.docx"), output = folder.appendingPathComponent("out.docx").path
            try WordDocument(blocks: [.paragraph("Text")]).write(to: file)
            #expect(throws: CLIUsageError.self) { try Self.captureCLI(["convert", file.path, "--to", "bogus", "-o", output]) }
            #expect(throws: CLIUsageError.self) { try Self.captureCLI(["convert", file.path, "-o", output + ".bogus"]) }
            #expect(throws: CLIUsageError.self) { try Self.captureCLI(["info", "--input-format", "xml", "-"], stdin: Data("a,b".utf8)) }
            #expect(try Self.captureCLI(["convert", file.path, "--to", "dotx", "-o", output + ".dotx"]).code == 0)
            #expect(throws: OfficeError.invalidArgument("The file has no password")) {
                try Self.captureCLI(["decrypt", file.path, "--password", "x", "-o", output])
            }
            var old = CFBContainer()
            old.setStream(Data(count: 512), atPath: "WordDocument")
            let legacy = folder.appendingPathComponent("old.doc")
            try old.serialize().write(to: legacy)
            #expect {
                try Self.captureCLI(["decrypt", legacy.path, "--password", "x", "-o", output])
            } throws: { "\($0)".contains("convert") }
            // File systems allow names of 255 bytes.
            let long = folder.appendingPathComponent(String(repeating: "n", count: 240) + ".txt")
            #expect(try Self.captureCLI(["export", file.path, "-f", "txt", "-o", long.path]).code == 0)
            // On Windows, Foundation of Swift 6.0 cannot open a path of this length itself.
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains(long.lastPathComponent))
        }
    }

    @Test("Changing a protected file keeps its password")
    func passwordSurvivesChanges() throws {
        try Self.withFolder { folder in
            let input = folder.appendingPathComponent("in.xlsx")
            let output = folder.appendingPathComponent("out.xlsx")
            try Workbook(sheets: [Worksheet(name: "S", rows: [["{{A}}"]])]).write(to: input, password: "secret")
            for command in [["replace", "--set", "{{A}}=B"], ["recalc"], ["sanitize"]] {
                #expect(try Self.captureCLI(command + [input.path, "--password", "secret", "-o", output.path]).code == 0)
                #expect(throws: OfficeError.self) { try OfficeDocument(contentsOf: output) }
                #expect(throws: Never.self) { try OfficeDocument(contentsOf: output, password: "secret") }
            }
        }
    }

    @Test("Commands that change a file never put an Office file under the name of another format", arguments: [
        ["replace", "--set", "Total=Sum"], ["recalc"], ["sanitize"], ["encrypt", "--password", "secret"]
    ])
    func otherFormatsStayAsTheyAre(command: [String]) throws {
        try Self.withFolder { folder in
            let book = Workbook(sheets: [Worksheet(name: "S", rows: [["Total", 1]])])
            for ending in ["ods", "csv"] {
                let file = folder.appendingPathComponent("report.\(ending)")
                try OfficeDocument.spreadsheet(book).convert(to: file)
                let before = try Data(contentsOf: file)
                #expect(throws: CLIUsageError.self) { try Self.captureCLI(command + [file.path, "-o", file.path]) }
                #expect(try Data(contentsOf: file) == before)
                let office = folder.appendingPathComponent("report.xlsx")
                #expect(try Self.captureCLI(command + [file.path, "-o", office.path]).code == 0)
            }
        }
    }
    #endif

    @Test("Search, placeholders and limits")
    func searchPlaceholdersAndLimits() throws {
        let document = try WordDocument(blocks: [.paragraph("Dear {{NAME}},"), .paragraph("welcome to {{CITY}}.")]).data()
        #expect(try Self.text(["placeholders", "-"], stdin: document) == "{{NAME}}\n{{CITY}}\n")
        #expect(try Self.text(["search", "-", "WELCOME"], stdin: document) == "paragraph 2: welcome to {{CITY}}.\n")
        #expect(try Self.captureCLI(["search", "-", "WELCOME", "--case-sensitive"], stdin: document).code == 1)
        #expect(throws: OfficeError.self) { try Self.captureCLI(["text", "-", "--limit", "maxEntryCount=2"], stdin: document) }
        #expect(throws: CLIUsageError.self) { try Self.captureCLI(["text", "-", "--limit", "entries=2"], stdin: document) }
    }

    private static func text(_ args: [String], stdin: Data? = nil) throws -> String {
        String(decoding: try captureCLI(args, stdin: stdin).stdout, as: UTF8.self)
    }

    #if !os(WASI) // The library opens and saves no files there.
    private static func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("swiftoffice-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }
    #endif

    @Test func encryptedODFEditKeepsPasswordAndConvertWarns() throws {
        let secret = "odf-cli-pass"
        let doc = OfficeDocument(WordDocument(blocks: [.paragraph("Draft {{NAME}}")]))
        let encryptedODT = try doc.convertData(to: .odt, password: secret)

        let sanitized = try Self.captureCLI(
            ["sanitize", "-", "-o", "-", "--password", secret],
            stdin: encryptedODT
        )
        #expect(sanitized.code == 0)
        // Must remain password-protected!
        #expect(throws: OfficeError.self) { _ = try OfficeDocument(data: sanitized.stdout) }
        let reopened = try OfficeDocument(data: sanitized.stdout, password: secret)
        #expect(reopened.plainText().contains("Draft {{NAME}}"))

        // decrypt must report unsupportedEncryption (not "has no password").
        do {
            _ = try Self.captureCLI(["decrypt", "-", "-o", "-", "--password", secret], stdin: encryptedODT)
            Issue.record("Expected decrypt on encrypted ODF to throw unsupportedEncryption")
        } catch let error as OfficeError {
            if case .unsupportedEncryption(let message) = error {
                #expect(message.contains("OpenDocument"))
            } else {
                Issue.record("Expected unsupportedEncryption, got \(error)")
            }
        }
    }

    private static func makeMacroEnabledWorkbookData() throws -> Data {
        let base = try Workbook(sheets: [Worksheet(name: "MacroSheet", rows: [["Total", 42]])]).data()
        var pkg = try OPCPackage(data: base)
        pkg.setBinaryPart(
            "/xl/vbaProject.bin",
            contentType: "application/vnd.ms-office.vbaProject",
            data: Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
        )
        if let wbDoc = try pkg.xmlPart("/xl/workbook.xml", limits: .standard) {
            try pkg.setXMLPart(
                "/xl/workbook.xml",
                contentType: "application/vnd.ms-excel.sheet.macroEnabled.main+xml",
                document: wbDoc
            )
        }
        _ = pkg.addRelationship(
            from: "/xl/workbook.xml",
            type: "http://schemas.microsoft.com/office/2006/relationships/vbaProject",
            target: "vbaProject.bin"
        )
        return try pkg.serialize()
    }

    private static func makeEncryptedBIFF8FixtureData(keyBits: UInt8 = 128) throws -> Data {
        var stream = Data()
        // BOF (0x0809), length 16, version 0x0600, type 0x0005 (Workbook globals)
        stream.append(contentsOf: [0x09, 0x08, 0x10, 0x00, 0x00, 0x06, 0x05, 0x00])
        stream.append(contentsOf: [UInt8](repeating: 0, count: 12))
        // FILEPASS (0x002F), length 46: wEncryptionType = 0x0001 (RC4), version 2.2 (CryptoAPI), then an EncryptionHeader
        // with AlgID, AlgIDHash and KeySize ([MS-OFFCRYPTO] 2.3.2)
        var payload = [UInt8](repeating: 0, count: 46)
        payload[0] = 0x01; payload[1] = 0x00
        payload[2] = 0x02; payload[4] = 0x02; payload[10] = 32
        payload[22] = 0x01; payload[23] = 0x68; payload[26] = 0x04; payload[27] = 0x80
        payload[30] = keyBits
        stream.append(contentsOf: [0x2F, 0x00, 0x2E, 0x00])
        stream.append(contentsOf: payload)
        // EOF (0x000A), length 0
        stream.append(contentsOf: [0x0A, 0x00, 0x00, 0x00])
        var cfb = CFBContainer()
        cfb.setStream(stream, atPath: "Workbook")
        return try cfb.serialize()
    }
}
