import Foundation
import Testing
@testable import SwiftOffice
@testable import SwiftOfficeCLI

@Suite("swiftoffice CLI Parser & Subcommand Integration", .serialized)
struct CLIIntegrationTests {
    private static func captureCLI(
        _ args: [String],
        stdin: Data? = nil
    ) throws -> (code: Int32, stdout: Data) {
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

    @Test func cliParserShortClusterLongEqualsPassthroughAndErrors() throws {
        let specs = [
            OptionSpec("json", short: "j"),
            OptionSpec("strict", short: "s"),
            OptionSpec("output", short: "o", arity: .single),
            OptionSpec("set", arity: .repeating)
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
        let helpRun = try Self.captureCLI(["--help"])
        #expect(helpRun.code == 0)
        #expect(String(decoding: helpRun.stdout, as: UTF8.self).contains("--output-password-stdin"))
        #expect(try Self.captureCLI(["info", "--json", xlsxIn.path]).code == 0)
        #expect(try Self.captureCLI(["validate", "--strict", "--json", xlsxIn.path]).code == 0)
        #expect(try Self.captureCLI([
            "replace", xlsxIn.path, "-o", xlsxReplaced.path, "--set", "{{REGION}}=APAC"
        ]).code == 0)
        #expect(try Self.captureCLI(["recalc", xlsxReplaced.path]).code == 0)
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
        #expect(innerReport.detectedFormat == OfficeFormat.xlsx.rawValue)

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

        // `sanitize --profile government` opens and disarms .xlsm macros without requiring `--allow-macros`
        let cdrRes = try Self.captureCLI([
            "sanitize", "--profile", "government", "--json", xlsmURL.path, "-o", cleanURL.path
        ])
        #expect(cdrRes.code == 0)
        let cdrReport = try JSONDecoder().decode(SanitizeReport.self, from: cdrRes.stdout)
        #expect(cdrReport.performedCleanRoomRebuild == true)
        #expect(cdrReport.removedUnmodeledItems >= 1)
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
            _ = try Self.captureCLI(["recalc", docxPath.path])
        }
    }

    @Test func cliReplaceMapJSONEqualsKeysEmptyMapAndShellCompletions() throws {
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
            "--replacements-json", #"{"A=B":"X=Y"}"#,
            "{{TOKEN}}=DONE"
        ])
        #expect(eqRun.code == 0)
        let reopened = try OfficeDocument(contentsOf: eqOutURL)
        #expect(reopened.plainText().contains("Formula X=Y and DONE."))

        let zshComp = try Self.captureCLI(["completions", "zsh"])
        #expect(zshComp.code == 0)
        let zshText = String(decoding: zshComp.stdout, as: UTF8.self)
        #expect(zshText.contains("#compdef swiftoffice"))
        #expect(zshText.contains("--map-json"))
        #expect(zshText.contains("_files"))

        let bashComp = try Self.captureCLI(["completions", "bash"])
        #expect(bashComp.code == 0)
        #expect(String(decoding: bashComp.stdout, as: UTF8.self).contains("complete -o default -F _swiftoffice"))

        let fishComp = try Self.captureCLI(["completions", "fish"])
        #expect(fishComp.code == 0)
        #expect(String(decoding: fishComp.stdout, as: UTF8.self).contains("complete -c swiftoffice"))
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

    private static func makeEncryptedBIFF8FixtureData() throws -> Data {
        var stream = Data()
        // BOF (0x0809), length 16, version 0x0600, type 0x0005 (Workbook globals)
        stream.append(contentsOf: [0x09, 0x08, 0x10, 0x00, 0x00, 0x06, 0x05, 0x00])
        stream.append(contentsOf: [UInt8](repeating: 0, count: 12))
        // FILEPASS (0x002F), length 28: wEncryptionType = 0x0001 (RC4), subType = 0x0002 (CryptoAPI), keyBits = 128
        var payload = [UInt8](repeating: 0, count: 28)
        payload[0] = 0x01; payload[1] = 0x00
        payload[2] = 0x02; payload[3] = 0x00
        payload[24] = 128; payload[25] = 0; payload[26] = 0; payload[27] = 0
        stream.append(contentsOf: [0x2F, 0x00, 0x1C, 0x00])
        stream.append(contentsOf: payload)
        // EOF (0x000A), length 0
        stream.append(contentsOf: [0x0A, 0x00, 0x00, 0x00])
        var cfb = CFBContainer()
        cfb.setStream(stream, atPath: "Workbook")
        return try cfb.serialize()
    }
}
