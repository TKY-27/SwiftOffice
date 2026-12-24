import Foundation
import SwiftOffice
import SwiftOfficeCore

// MARK: - Commands that Write a File

extension SwiftOfficeCLI {
    static func runExport(_ parsed: ParsedArgs) throws -> Int32 {
        let format = try targetFormat(parsed, option: "format")
        let opened = try open(parsed)
        warnAboutLostPassword(opened, format: format)
        return try export(opened.document, format: format, parsed)
    }

    static func runConvert(_ parsed: ParsedArgs) throws -> Int32 {
        let format = try targetFormat(parsed, option: "to")
        let known = documentFormats + exportFormats.filter { $0 != "json" }
        guard known.contains(format) || OfficePackageVariant(rawValue: format) != nil else {
            throw CLIUsageError(message: "Unknown format '\(format)'. Use one of: \(known.joined(separator: ", "))")
        }
        let outputPassword = try resolveOutputPassword(parsed, inputPaths: parsed.positionals)
        let opened = try open(parsed)
        if pictureFormats.contains(format), case .spreadsheet(let workbook) = opened.document,
           workbook.sheets.contains(where: { $0.cells.values.contains(where: { $0.lostLegacyFormula && $0.formula == nil }) }) {
            writeStderr("warning: XLSX_LEGACY_FORMULA_LOST: Some formulas could not be translated. Only cached results were imported.\n")
        }
        if outputPassword == nil { warnAboutLostPassword(opened, format: format) }
        if pictureFormats.contains(format), outputPassword == nil {
            for issue in opened.document.importIssues { writeStderr("warning: \(issue)\n") }
            return try export(opened.document, format: format, parsed)
        }
        let result = try opened.document.conversion(to: format, password: outputPassword)
        for issue in result.issues {
            let place = issue.location.map { " (\($0))" } ?? ""
            writeStderr("warning: \(issue.code)\(place): \(issue.message)\n")
        }
        try writeOutput(result.data, to: parsed.value("output"), binary: true)
        return 0
    }

    private static func warnAboutLostPassword(_ opened: OpenedDocument, format: String) {
        guard opened.password != nil else { return }
        let hint = ["docx", "xlsx", "pptx"].contains(format) ? " convert --output-password-env protects it." : ""
        writeStderr("warning: The original needs a password, the result does not.\(hint)\n")
    }

    /// The named format, or else the extension of the result, in one spelling.
    private static func targetFormat(_ parsed: ParsedArgs, option: String) throws -> String {
        let output = parsed.value("output") ?? "-"
        let named = parsed.value(option) ?? (output == "-" ? "" : URL(fileURLWithPath: output).pathExtension)
        guard !named.isEmpty else {
            throw CLIUsageError(message: "Name the format with --\(option) <format> or by the extension of -o <file>")
        }
        return switch named.lowercased() {
        case "jpg": "jpeg"
        case "markdown": "md"
        case "text": "txt"
        case "htm": "html"
        default: named.lowercased()
        }
    }

    private static func export(_ document: OfficeDocument, format name: String, _ parsed: ParsedArgs) throws -> Int32 {
        let scale = try parsed.double("scale") ?? 2.0
        guard scale > 0 else { throw CLIUsageError(message: "--scale must be greater than 0") }
        let quality = try parsed.double("quality") ?? 0.9
        guard (0.0 ... 1.0).contains(quality) else {
            throw CLIUsageError(message: "--quality must be between 0.0 and 1.0")
        }
        let output = parsed.value("output")
        let page = try parsed.int("page")
        let format: OfficeExportFormat
        switch name {
        case "csv", "tsv": return try exportSheet(document, isTSV: name == "tsv", number: page, to: output)
        case "pdf": format = .pdf
        case "svg": format = .svg
        case "png": format = .png(scale: scale)
        case "jpeg": format = .jpeg(scale: scale, quality: quality)
        case "html": format = .html
        case "md", "txt", "json": return try exportText(document, name, parsed)
        default: throw CLIUsageError(message: "Unknown format '\(name)'. Use one of: \(exportFormats.joined(separator: ", "))")
        }

        let isBinary = ["pdf", "png", "jpeg"].contains(name)
        guard page != nil || pictureFormats.contains(name) else {
            try writeOutput(try document.export(format), to: output, binary: isBinary)
            return 0
        }
        let pages = try document.pages()
        if let page {
            guard page >= 1, page <= pages.count else {
                throw CLIUsageError(message: "Page \(page) is out of range (1...\(pages.count))")
            }
            try writeOutput(try pages.page(at: page - 1).export(format), to: output, binary: isBinary)
        } else {
            try exportEveryPage(pages, format, to: output, isBinary: isBinary)
        }
        return 0
    }

    private static func exportText(_ document: OfficeDocument, _ format: String, _ parsed: ParsedArgs) throws -> Int32 {
        guard parsed.value("page") == nil else { throw CLIUsageError(message: "--page has no meaning for \(format)") }
        let withNotes = parsed.has("notes")
        let data = switch format {
        case "md": Data(document.markdown(includesSpeakerNotes: withNotes).utf8)
        case "txt": Data(document.plainText(options: withNotes ? .everything : PlainTextOptions()).utf8)
        default: try document.jsonData()
        }
        try writeOutput(data, to: parsed.value("output"), binary: false)
        return 0
    }

    private static func exportSheet(_ document: OfficeDocument, isTSV: Bool, number: Int?, to output: String?) throws -> Int32 {
        guard case .spreadsheet(let workbook) = document else {
            throw CLIUsageError(message: "Only workbooks can be exported to CSV and TSV")
        }
        let index = (number ?? 1) - 1
        guard workbook.sheets.indices.contains(index) else {
            throw CLIUsageError(message: "Sheet \(index + 1) is out of range (1...\(workbook.sheets.count))")
        }
        if number == nil, workbook.sheets.count > 1 {
            writeStderr("warning: Only the first of \(workbook.sheets.count) sheets was written. Use --page to choose another.\n")
        }
        let text = try workbook.withMissingResults().sheets[index].csv(options: isTSV ? .tsv : .csv)
        try writeOutput(Data(text.utf8), to: output, binary: false)
        return 0
    }

    /// A picture holds one page, so more pages become numbered files.
    private static func exportEveryPage(
        _ pages: OfficePages, _ format: OfficeExportFormat, to output: String?, isBinary: Bool
    ) throws {
        let isFolder = output.map { $0 != "-" && namesFolder($0) } ?? false
        if pages.count == 1, !isFolder {
            return try writeOutput(try pages.page(at: 0).export(format), to: output, binary: isBinary)
        }
        guard let output, output != "-" else {
            throw CLIUsageError(
                message: "The document has \(pages.count) pages. Choose one with --page, or name files with -o <file or folder>"
            )
        }
        let target = URL(fileURLWithPath: output)
        let files = try OfficeExportFormat.writePages(
            count: pages.count, format: format, directory: isFolder ? target : target.deletingLastPathComponent(),
            prefix: isFolder ? "page" : target.deletingPathExtension().lastPathComponent, replacing: true
        ) { try pages.page(at: $0).export(format) }
        for file in files { writeStdoutLine(file.relativePath) }
    }

    /// `out`, `out.d/` and every folder that exists.
    private static func namesFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        return path.hasSuffix("/") || (exists ? isDirectory.boolValue : URL(fileURLWithPath: path).pathExtension.isEmpty)
    }

    /// Commands that change a document write Office files only. A name such as `report.ods` would hide that the file is
    /// one of Excel now, without what the import left out.
    private static func writeEdited(
        _ opened: OpenedDocument, _ parsed: ParsedArgs, password: String?, to output: String
    ) throws {
        let document = opened.document, input = parsed.positionals[0]
        guard output != "-" else {
            if input != "-", (try? document.variant.named(by: URL(fileURLWithPath: input))) == nil {
                writeStderr("warning: The result has the format \(document.variant.rawValue), other than '\(input)'\n")
            }
            return try writeOutput(try document.data(password: password), to: output, binary: true)
        }
        let target = URL(fileURLWithPath: output)
        guard (try? document.variant.named(by: target)) != nil else {
            let name = target.deletingPathExtension().lastPathComponent + "." + document.format.rawValue
            throw CLIUsageError(
                message: "This command writes Office files, and '\(target.lastPathComponent)' names another format. "
                    + "Name the result \(name), and use convert if you need the other format"
            )
        }
        try document.write(to: target, password: password)
    }

    static func runReplace(_ parsed: ParsedArgs) throws -> Int32 {
        let output = try requiredOutput(parsed)
        let pairs = parsed.allValues("set") + parsed.positionals.dropFirst()
        guard parsed.value("map-json") != nil || !pairs.isEmpty else {
            throw CLIUsageError(message: "Name at least one replacement: --set KEY=VALUE or --map-json <json>")
        }
        var replacements: [String: String] = [:]
        if let json = parsed.value("map-json") {
            do {
                replacements = try JSONDecoder().decode([String: String].self, from: Data(json.utf8))
            } catch {
                throw CLIUsageError(message: "--map-json must be a JSON object with text values: \(error.localizedDescription)")
            }
        }
        for item in pairs {
            let split = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard split.count == 2, !split[0].isEmpty else {
                throw CLIUsageError(message: "Invalid replacement '\(item)'. Write KEY=VALUE")
            }
            replacements[String(split[0])] = String(split[1])
        }
        var opened = try open(parsed)
        for key in replacements.keys.sorted() where opened.document.search(key, caseSensitive: true).isEmpty {
            writeStderr("warning: '\(key)' does not occur in the document\n")
        }
        let count = replacements.isEmpty ? 0 : opened.document.replaceText(replacements)
        opened.document.recalculate()
        try writeEdited(opened, parsed, password: opened.password, to: output)
        let result = "Replaced \(count) occurrence\(count == 1 ? "" : "s")"
        if output == "-" { writeStderr(result + "\n") } else { writeStdoutLine(result) }
        return 0
    }

    static func runRecalc(_ parsed: ParsedArgs) throws -> Int32 {
        let output = try requiredOutput(parsed)
        var opened = try open(parsed)
        guard opened.document.format == .spreadsheet else { throw CLIUsageError(message: "recalc needs a workbook") }
        opened.document.recalculate()
        if case .spreadsheet(let workbook) = opened.document { reportFormulaErrors(of: workbook) }
        try writeEdited(opened, parsed, password: opened.password, to: output)
        return 0
    }

    private static func reportFormulaErrors(of workbook: Workbook) {
        let problems = workbook.formulaErrors()
        guard !problems.isEmpty else { return }
        writeStderr("\(problems.count) formula\(problems.count == 1 ? " has" : "s have") an error as the result:\n")
        for problem in problems.prefix(20) {
            let functions = problem.unknownFunctions.isEmpty ? "" : ", unknown: " + problem.unknownFunctions.joined(separator: ", ")
            writeStderr("  \(problem.location): \(problem.error.rawValue)\(functions)\n")
        }
        if problems.count > 20 { writeStderr("  and \(problems.count - 20) more\n") }
    }

    static func runSanitize(_ parsed: ParsedArgs) throws -> Int32 {
        let output = try requiredOutput(parsed)
        let options: SanitizeOptions = switch (parsed.value("profile") ?? "standard").lowercased() {
        case "standard": .standard
        case "strict": .strict
        case "maximum": .maximum
        default: throw CLIUsageError(message: "Unknown profile. Use standard, strict or maximum")
        }
        let input = try Input(parsed)
        // The rebuild leaves the macros out, so opening such a file needs no consent.
        var opened = try input.open(parsed.positionals[0], allowMacros: options.rebuildsFile)
        let report = try opened.document.sanitize(options: options, limits: input.limits)
        try writeEdited(opened, parsed, password: opened.password, to: output)
        if parsed.has("json") {
            try printJSON(report, toStderr: output == "-")
        } else if output != "-" {
            writeStdoutLine("Removed \(report.clearedMetadataFields) metadata fields, \(report.removedComments) comments, "
                + "\(report.removedSpeakerNotes) notes, \(report.removedExternalLinks) links, "
                + "\(report.removedHiddenItems) hidden items")
        }
        return 0
    }

    static func runEncrypt(_ parsed: ParsedArgs) throws -> Int32 {
        let output = try requiredOutput(parsed)
        let input = try Input(parsed)
        let password = try input.requiredPassword()
        let opened = try input.open(parsed.positionals[0])
        guard opened.password == nil else { throw CLIUsageError(message: "The file already has this password") }
        try writeEdited(opened, parsed, password: password, to: output)
        return 0
    }

    static func runDecrypt(_ parsed: ParsedArgs) throws -> Int32 {
        let output = try requiredOutput(parsed)
        let input = try Input(parsed)
        let password = try input.requiredPassword()
        let bytes = try readInputBytes(parsed.positionals[0], limits: input.limits)
        // Encrypted files of every generation are compound files.
        guard CFBContainer.hasCFBSignature(bytes) else { throw OfficeError.invalidArgument("The file has no password") }
        guard OOXMLCrypto.isEncryptedOOXML(bytes, limits: input.limits) else {
            throw OfficeError.unsupportedEncryption(
                "Only .docx, .xlsx, .pptx and their variants can be decrypted. Use 'convert' with the password for older formats"
            )
        }
        let decrypted = try OOXMLCrypto.decrypt(bytes, password: password, limits: input.limits)
        _ = try OfficeDocument(data: decrypted, limits: input.limits, allowMacros: input.allowMacros)
        try writeOutput(decrypted, to: output, binary: true)
        return 0
    }
}
