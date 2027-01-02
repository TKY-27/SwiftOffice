import Foundation
import SwiftOffice
import SwiftOfficeCore

// MARK: - Commands that Write a File

extension SwiftOfficeCLI {
    static func runExport(_ parsed: ParsedArgs) throws -> Int32 {
        let format = try targetFormat(parsed, option: "format", known: exportFormats)
        let pdfOptions = try pdfOptions(parsed, format: format)
        let text = try DelimitedChoices(parsed, format: format)
        let opened = try open(parsed, csv: text.input)
        warnAboutLostPassword(opened, format: format)
        if delimitedFormats.contains(format) {
            let data = try convert(opened.document, to: format, password: nil, text.output, parsed)
            try writeOutput(data, to: parsed.value("output"), binary: false)
            return 0
        }
        return try export(opened.document, format: format, pdfOptions, parsed)
    }

    /// What the options say about a PDF. Every other format refuses them, before anything is read.
    private static func pdfOptions(_ parsed: ParsedArgs, format: String) throws -> PDFExportOptions {
        var options = FormatName.pdfOptions(format)
        let given = ["conformance", "language", "title"].filter { parsed.value($0) != nil } + (parsed.has("tagged") ? ["tagged"] : [])
        if options == nil, let first = given.first { throw CLIUsageError(message: "--\(first) is for PDF only") }
        if let level = parsed.value("conformance") {
            guard let conformance = PDFConformance(rawValue: level.lowercased()) else {
                let known = PDFConformance.allCases.map(\.rawValue).joined(separator: ", ")
                throw CLIUsageError(message: "Unknown conformance '\(level)'. Use one of: \(known)")
            }
            guard format == "pdf" else { throw CLIUsageError(message: "--conformance and the format \(format) both choose a kind of PDF") }
            options?.conformance = conformance
        }
        if parsed.has("tagged") { options?.isTagged = true }
        options?.language = parsed.value("language")
        options?.title = parsed.value("title")
        return options ?? PDFExportOptions()
    }

    static func runConvert(_ parsed: ParsedArgs) throws -> Int32 {
        let format = try targetFormat(parsed, option: "to", known: convertFormats)
        let text = try DelimitedChoices(parsed, format: format)
        let outputPassword = try resolveOutputPassword(parsed, inputPaths: parsed.positionals)
        let opened = try open(parsed, csv: text.input)
        if outputPassword == nil { warnAboutLostPassword(opened, format: format) }
        if pictureFormats.contains(format), outputPassword == nil {
            return try export(opened.document, format: format, PDFExportOptions(), parsed)
        }
        let data = try convert(opened.document, to: format, password: outputPassword, text.output, parsed)
        try writeOutput(data, to: parsed.value("output"), binary: true)
        return 0
    }

    private static func convert(
        _ document: OfficeDocument, to format: String, password: String?, _ options: TextFileOptions, _ parsed: ParsedArgs
    ) throws -> Data {
        var options = options
        if delimitedFormats.contains(format) { options.sheetIndex = try chosenSheet(of: document, parsed) }
        let result = try document.conversion(to: format, password: password, options: options)
        reportConversionIssues(result.issues)
        return result.data
    }

    /// The options of `OptionSpec.delimitedText`, for the side that they belong to.
    private struct DelimitedChoices {
        /// `nil` opens the input in the usual way.
        var input: TextFileOptions?
        var output = TextFileOptions()

        init(_ parsed: ParsedArgs, format: String) throws {
            let path = parsed.positionals[0]
            let source = path == "-" ? parsed.value("input-format") ?? "" : URL(fileURLWithPath: path).pathExtension
            let reads = delimitedFormats.contains(source.lowercased()), writes = delimitedFormats.contains(format)
            func separator(_ names: String...) throws -> String? {
                let values = names.flatMap(parsed.allValues)
                guard values.count <= 1 else { throw CLIUsageError(message: "Give --separator or --delimiter, not both") }
                return values.first == "\\t" ? "\t" : values.first
            }
            let common = try separator("separator", "delimiter"), ofInput = try separator("input-separator")
            let infersTypes = parsed.has("no-infer-types") ? false : nil
            if common != nil, ofInput != nil, !writes {
                throw CLIUsageError(message: "Give one separator. Both are for the input, because the result is not CSV or TSV")
            }
            if ofInput != nil, !reads { throw CLIUsageError(message: "--input-separator needs CSV or TSV input") }
            for option in ["sheet", "formula-escaping"] where parsed.value(option) != nil && !writes {
                throw CLIUsageError(message: "--\(option) needs CSV or TSV as the result")
            }
            guard reads || writes || common == nil && infersTypes == nil else {
                throw CLIUsageError(message: "--separator and --no-infer-types need CSV or TSV as the input or the result")
            }
            if writes {
                output.separator = common
                output.infersTypes = infersTypes
                output.formulaEscaping = parsed.value("formula-escaping")
            }
            var reading = TextFileOptions()
            reading.separator = ofInput ?? (writes ? nil : common)
            reading.infersTypes = infersTypes
            do {
                for options in [output, reading] { _ = try options.delimitedText(for: format) }
            } catch {
                throw CLIUsageError(message: message(for: error))
            }
            if reads, reading != TextFileOptions() { input = reading }
        }
    }

    private static func chosenSheet(of document: OfficeDocument, _ parsed: ParsedArgs) throws -> Int? {
        let page = try parsed.int("page"), name = parsed.value("sheet")
        // For other documents, the conversion says what is wrong.
        guard page != nil || name != nil, case .spreadsheet(let book) = document else { return nil }
        guard page == nil || name == nil else { throw CLIUsageError(message: "Give --page or --sheet, not both") }
        if let name, let index = book.sheets.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return index
        }
        guard let number = page ?? name.flatMap({ Int($0) }), number >= 1, number <= book.sheets.count else {
            let choice = name ?? page.map(String.init) ?? ""
            throw CLIUsageError(message: "There is no sheet '\(choice)'. The workbook has \(book.sheets.count), counted from 1")
        }
        return number - 1
    }

    private static func reportConversionIssues(_ issues: [ConversionIssue]) {
        var seen = Set<ConversionIssue>()
        for issue in issues where seen.insert(issue).inserted {
            let place = issue.location.map { " (\($0))" } ?? ""
            writeStderr("warning: \(issue.code)\(place): \(issue.message)\n")
        }
    }

    // The CLI renders selected or numbered pages itself. Calling conversion(to:) would render page one twice.
    static func pictureConversionIssues(_ document: OfficeDocument) -> [ConversionIssue] {
        var issues = document.importIssues
        if case .spreadsheet(let book) = document {
            for (index, sheet) in book.sheets.enumerated()
                where sheet.cells.values.contains(where: { $0.lostLegacyFormula && $0.formula == nil }) {
                issues.append(ConversionIssue(
                    severity: .warning, code: "XLSX_LEGACY_FORMULA_LOST", location: .sheet(index, name: sheet.name),
                    message: "Some formulas could not be translated. Only their cached results were imported."
                ))
            }
        }
        if document.variant.isMacroEnabled {
            issues.append(ConversionIssue(
                severity: .warning, code: "MACROS_DROPPED",
                message: "The target format cannot keep macros from the macro-enabled source."
            ))
        }
        if case .spreadsheet(let book) = document { issues += book.incompleteFormatIssues() }
        return issues
    }

    private static func warnAboutLostPassword(_ opened: OpenedDocument, format: String) {
        guard opened.password != nil else { return }
        let hint = ["docx", "xlsx", "pptx"].contains(format) ? " convert --output-password-env protects it." : ""
        writeStderr("warning: The original needs a password, the result does not.\(hint)\n")
    }

    /// The named format, or else the extension of the result, in one spelling.
    private static func targetFormat(_ parsed: ParsedArgs, option: String, known: [String]) throws -> String {
        let output = parsed.value("output") ?? "-"
        let named = parsed.value(option) ?? (output == "-" ? "" : URL(fileURLWithPath: output).pathExtension)
        guard !named.isEmpty else {
            throw CLIUsageError(message: "Name the format with --\(option) <format> or by the extension of -o <file>")
        }
        // Only the command line writes the document itself as JSON.
        if named.lowercased() == "json", known.contains("json") { return "json" }
        guard let format = try? FormatName.canonical(named) else {
            throw CLIUsageError(message: "Unknown format '\(named)'. Use one of: \(known.joined(separator: ", "))")
        }
        return format
    }

    private static func export(
        _ document: OfficeDocument, format name: String, _ pdfOptions: PDFExportOptions, _ parsed: ParsedArgs
    ) throws -> Int32 {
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
        case _ where FormatName.pdfOptions(name) != nil: format = .pdf(pdfOptions)
        case "svg": format = .svg
        case "png": format = .png(scale: scale)
        case "jpeg": format = .jpeg(scale: scale, quality: quality)
        case "html": format = .html
        case "md", "txt", "json": return try exportText(document, name, parsed)
        default:
            let formats = exportFormats.joined(separator: ", ")
            throw CLIUsageError(message: "export cannot write '\(name)'. Use convert, or one of: \(formats)")
        }

        let isBinary = ["pdf", "png", "jpg"].contains(format.fileExtension)
        guard page != nil || pictureFormats.contains(name) else {
            try writeOutput(try document.export(format), to: output, binary: isBinary)
            return 0
        }
        if pictureFormats.contains(name) { reportConversionIssues(pictureConversionIssues(document)) }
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
        if !parsed.has("no-recalc") { opened.document.recalculate() }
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
        let decryptMessage = "Only .docx, .xlsx, .pptx and their variants can be decrypted. "
            + "Use 'convert' with the password for older or OpenDocument formats"
        if !CFBContainer.hasCFBSignature(bytes) {
            if bytes.starts(with: [0x50, 0x4B, 0x03, 0x04]),
               let report = try? OfficeDocument.inspect(data: bytes, password: nil, limits: input.limits),
               report.encryptionMetadata != nil {
                throw OfficeError.unsupportedEncryption(decryptMessage)
            }
            throw OfficeError.invalidArgument("The file has no password")
        }
        guard OOXMLCrypto.isEncryptedOOXML(bytes, limits: input.limits) else {
            throw OfficeError.unsupportedEncryption(decryptMessage)
        }
        let decrypted = try OOXMLCrypto.decrypt(bytes, password: password, limits: input.limits)
        _ = try OfficeDocument(data: decrypted, limits: input.limits, allowMacros: input.allowMacros)
        try writeOutput(decrypted, to: output, binary: true)
        return 0
    }
}
