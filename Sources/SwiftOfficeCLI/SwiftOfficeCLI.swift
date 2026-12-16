import Foundation
import SwiftOffice
import SwiftOfficeCore

enum SwiftOfficeVersion {
    static let current = "1.0.0"
}

@main
enum SwiftOfficeCLI {
    package nonisolated(unsafe) static var stdinProvider: (() -> Data)?
    package nonisolated(unsafe) static var stdoutSink: ((Data) -> Void)?

    static func main() {
        let rawArgs = Array(CommandLine.arguments.dropFirst())
        do {
            let code = try run(rawArgs)
            if code != 0 { Foundation.exit(code) }
        } catch let usage as CLIUsageError {
            writeStderr("error: \(usage.message)\nRun 'swiftoffice --help' for usage.\n")
            Foundation.exit(2)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            writeStderr("error: \(message)\n")
            Foundation.exit(1)
        }
    }

    static func readAllStandardInput() -> Data {
        if let provider = stdinProvider {
            return provider()
        }
        return FileHandle.standardInput.readDataToEndOfFile()
    }

    static func writeStdoutData(_ data: Data) {
        if let sink = stdoutSink {
            sink(data)
        } else {
            FileHandle.standardOutput.write(data)
        }
    }

    static func writeStdoutLine(_ text: String) {
        writeStdoutData(Data((text + "\n").utf8))
    }

    static func writeStderr(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }

    static func run(_ args: [String]) throws -> Int32 {
        guard let first = args.first else {
            writeStdoutLine(globalHelp)
            return 0
        }
        let rest = args.dropFirst()
        switch first {
        case "-h", "--help", "help":
            writeStdoutLine(globalHelp)
            return 0
        case "-V", "--version", "version":
            writeStdoutLine("swiftoffice \(SwiftOfficeVersion.current)")
            return 0
        case "info":
            return try runInfo(rest)
        case "validate":
            return try runValidate(rest)
        case "export":
            return try runExport(rest)
        case "recalc":
            return try runRecalc(rest)
        case "replace":
            return try runReplace(rest)
        case "text":
            return try runText(rest)
        case "convert":
            return try runConvert(rest)
        case "encrypt":
            return try runEncrypt(rest)
        case "decrypt":
            return try runDecrypt(rest)
        case "diff":
            return try runDiff(rest)
        case "sanitize":
            return try runSanitize(rest)
        case "inspect":
            return try runInspect(rest)
        case "completions":
            return try runCompletions(rest)
        case "bench":
            return try runBench(rest)
        default:
            throw CLIUsageError(message: "Unknown subcommand '\(first)'")
        }
    }

    static let globalHelp = """
    swiftoffice \(SwiftOfficeVersion.current) — Zero-dependency Swift 6 Office document CLI

    USAGE:
      swiftoffice <subcommand> [options] [arguments]

    COMMON SECURITY & STREAMING OPTIONS:
      --password <pw>           Password for encrypted input/output documents
      --password-stdin          Read password from standard input (single line)
      --password-env <VAR>      Read password from named environment variable
      SWIFTOFFICE_PASSWORD      Default password environment variable when no flag is given
      --allow-macros            Permit macro-enabled and template OOXML/XLSB variants
      -                         Read document bytes from stdin or write output bytes to stdout (-o -)

    SUBCOMMANDS:
      info [--json] [--password <pw>] [--password-stdin] [--allow-macros] <file|->
          Inspect format, variant, metadata, structure, and page count.
      validate [--strict] [--json] [--password <pw>] [--password-stdin] [--allow-macros] <file|->...
          Run structural, security, formula, and accessibility checks.
      export <file|-> --format <pdf|svg|png|jpeg|html|md|txt|json|csv|tsv> [-o <path|->] [--page <n>] [--password-stdin]
          Render or export a document to vector, raster, or structured output.
      convert <input|-> -o <output|-> [--to <fmt>] [--password-stdin] [--output-password <pw>] [--output-password-stdin]
          Convert between OOXML, legacy binary (.doc/.xls/.ppt/.xlsb), OpenDocument (.odt/.ods/.odp), and CSV/TSV.
      encrypt <input|-> -o <output|-> (--password <pw> | --password-stdin | --password-env <VAR>)
          Encrypt an Office document with [MS-OFFCRYPTO] Agile AES-256-CBC/SHA-512.
      decrypt <input|-> -o <output|-> (--password <pw> | --password-stdin | --password-env <VAR>)
          Decrypt an [MS-OFFCRYPTO] Agile or Standard password-protected Office document.
      diff [--json] [--exit-code] [--password <pw>] [--password-stdin] [--allow-macros] <left|-> <right|->
          Compute a Myers LCS structural diff between two Office documents.
      sanitize [--profile <standard|strict|government>] [--json] [--password <pw>] [--password-stdin] <input|-> -o <output|->
          Perform Content Disarm & Reconstruction (CDR) across Word, Excel, and PowerPoint.
      inspect [--json] [--password <pw>] [--password-stdin] <input|->
          Forensic package & cryptographic XML-DSig signature inspection.
      recalc [--allow-macros] [--password <pw>] [--password-stdin] <input.xlsx|-> [-o <output.xlsx|->]
          Evaluate all formulas and dynamic arrays in a workbook.
      replace [--allow-macros] [--password <pw>] [--password-stdin] <input|-> -o <output|-> (--map-json <json> | --set KEY=VALUE ...)
          Simultaneously substitute placeholder tokens while preserving document formatting.
      text [--markdown] [--notes] [--password <pw>] [--password-stdin] [--allow-macros] <file|->
          Extract UTF-8 plain text or GitHub-flavored Markdown to stdout.
      completions <zsh|bash|fish>
          Generate shell completion scripts.
      bench [--iterations <n>] [--json]
          Run built-in reproducible throughput benchmarks.
    """

    // MARK: - Shared CLI Option Specs, Password Resolution & Stream I/O

    static let commonSecuritySpecs: [OptionSpec] = [
        OptionSpec("password", arity: .single),
        OptionSpec("password-env", arity: .single),
        OptionSpec("password-stdin"),
        OptionSpec("allow-macros")
    ]

    static func printJSON<T: Encodable>(_ value: T, toStderr: Bool = false) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)
        let text = String(decoding: data, as: UTF8.self)
        if toStderr {
            writeStderr(text + "\n")
        } else {
            writeStdoutLine(text)
        }
    }

    private static func readSingleLineSecretFromStdin(flagName: String) throws -> String {
        let stdinBytes = readAllStandardInput()
        let rawText = String(decoding: stdinBytes, as: UTF8.self)
        let firstLine = rawText.split(whereSeparator: \.isNewline).first.map(String.init)
            ?? rawText.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
        guard !firstLine.isEmpty else {
            throw CLIUsageError(message: "\(flagName) received an empty password on standard input")
        }
        return firstLine
    }

    static func resolvePassword(_ parsed: ParsedArgs, inputPaths: [String] = []) throws -> String? {
        if let direct = parsed.value("password") {
            return direct
        }
        if parsed.has("password-stdin") {
            if inputPaths.contains("-") {
                let stdinErr = "--password-stdin cannot be combined with '-' stdin document input;"
                    + " use SWIFTOFFICE_PASSWORD or --password-env"
                throw CLIUsageError(message: stdinErr)
            }
            if parsed.has("output-password-stdin") {
                throw CLIUsageError(message: "--password-stdin and --output-password-stdin cannot both read stdin")
            }
            return try readSingleLineSecretFromStdin(flagName: "--password-stdin")
        }
        if let envVar = parsed.value("password-env") {
            guard let secret = ProcessInfo.processInfo.environment[envVar], !secret.isEmpty else {
                throw CLIUsageError(message: "Environment variable '\(envVar)' is not set or empty")
            }
            return secret
        }
        if let defaultEnv = ProcessInfo.processInfo.environment["SWIFTOFFICE_PASSWORD"], !defaultEnv.isEmpty {
            return defaultEnv
        }
        return nil
    }

    static func resolveOutputPassword(_ parsed: ParsedArgs, inputPaths: [String] = []) throws -> String? {
        if let direct = parsed.value("output-password") {
            return direct
        }
        if parsed.has("output-password-stdin") {
            if inputPaths.contains("-") {
                let stdinErr = "--output-password-stdin cannot be combined with '-' stdin document input;"
                    + " use SWIFTOFFICE_OUTPUT_PASSWORD or --output-password-env"
                throw CLIUsageError(message: stdinErr)
            }
            return try readSingleLineSecretFromStdin(flagName: "--output-password-stdin")
        }
        if let envVar = parsed.value("output-password-env") {
            guard let secret = ProcessInfo.processInfo.environment[envVar], !secret.isEmpty else {
                throw CLIUsageError(message: "Environment variable '\(envVar)' is not set or empty")
            }
            return secret
        }
        if let defaultEnv = ProcessInfo.processInfo.environment["SWIFTOFFICE_OUTPUT_PASSWORD"], !defaultEnv.isEmpty {
            return defaultEnv
        }
        return nil
    }

    static func readInputBytes(_ path: String) throws -> Data {
        if path == "-" {
            let stdinData = readAllStandardInput()
            guard stdinData.count <= SecurityLimits.standard.maxArchiveSize else {
                throw OfficeError.securityLimitExceeded("Standard input exceeds maximum archive size")
            }
            return stdinData
        }
        return try SecurityLimits.standard.readLocalFile(URL(fileURLWithPath: path))
    }

    static func openInputDocument(
        _ path: String,
        password: String?,
        allowMacros: Bool
    ) throws -> (document: OfficeDocument, byteCount: Int) {
        if path == "-" {
            let raw = try readInputBytes("-")
            let doc = try OfficeDocument(
                data: raw,
                password: password,
                allowMacroAndTemplateVariants: allowMacros
            )
            return (doc, raw.count)
        }
        let url = URL(fileURLWithPath: path)
        let raw = try SecurityLimits.standard.readLocalFile(url)
        let doc = try OfficeDocument(
            data: raw,
            sourceURL: url,
            password: password,
            allowMacroAndTemplateVariants: allowMacros
        )
        return (doc, raw.count)
    }

    static func writeOutput(_ data: Data, to outputPath: String?, binary: Bool) throws {
        if let path = outputPath, path != "-" {
            try SharedAtomicFileWriter.write(data, to: URL(fileURLWithPath: path))
        } else {
            writeStdoutData(data)
            if !binary && data.last != 0x0A {
                writeStdoutData(Data([0x0A]))
            }
        }
    }
}

// MARK: - Core Subcommands (info, validate, export, recalc, replace, text)

extension SwiftOfficeCLI {
    struct InfoPayload: Codable {
        var path: String
        var byteSize: Int
        var summary: DocumentSummary
        var pageCount: Int
        var properties: DocumentProperties
    }

    static func runInfo(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("json", short: "j")
        ] + commonSecuritySpecs)
        if parsed.has("help") {
            writeStdoutLine(
                "Usage: swiftoffice info [--json] [--password <pw>] [--password-stdin] [--allow-macros] <file|->"
            )
            return 0
        }
        guard parsed.positionals.count == 1 else {
            throw CLIUsageError(message: "info expects exactly 1 input file (or '-')")
        }
        let inputPath = parsed.positionals[0]
        let pwd = try resolvePassword(parsed, inputPaths: [inputPath])
        let opened = try openInputDocument(inputPath, password: pwd, allowMacros: parsed.has("allow-macros"))
        let doc = opened.document
        let sum = doc.summary()
        let pageCount = (try? doc.pages().count) ?? 0

        if parsed.has("json") {
            let displayPath = inputPath == "-" ? "<stdin>" : URL(fileURLWithPath: inputPath).path
            try printJSON(InfoPayload(
                path: displayPath,
                byteSize: opened.byteCount,
                summary: sum,
                pageCount: pageCount,
                properties: doc.properties
            ))
        } else {
            let unitLabel: String = switch sum.format {
            case .docx: "sections"
            case .xlsx: "sheets"
            case .pptx: "slides"
            }
            writeStdoutLine("Format:   \(sum.format.rawValue) (\(sum.variant.rawValue))")
            writeStdoutLine("Size:     \(opened.byteCount) bytes")
            writeStdoutLine(
                "Structure: \(sum.unitCount) \(unitLabel), \(pageCount) pages, "
                    + "\(sum.tableCount) tables, \(sum.formulaCount) formulas"
            )
            if let title = sum.title, !title.isEmpty { writeStdoutLine("Title:    \(title)") }
            if let author = sum.author, !author.isEmpty { writeStdoutLine("Author:   \(author)") }
        }
        return 0
    }

    struct FileValidationPayload: Codable {
        var path: String
        var valid: Bool
        var errorCount: Int
        var warningCount: Int
        var issues: [ValidationIssue]
    }

    static func runValidate(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("strict", short: "s"),
            OptionSpec("json", short: "j")
        ] + commonSecuritySpecs)
        if parsed.has("help") {
            writeStdoutLine(
                "Usage: swiftoffice validate [--strict] [--json] [--password <pw>]"
                    + " [--password-stdin] [--allow-macros] <file|->..."
            )
            return 0
        }
        guard !parsed.positionals.isEmpty else {
            throw CLIUsageError(message: "validate requires at least 1 file (or '-')")
        }
        let pwd = try resolvePassword(parsed, inputPaths: parsed.positionals)
        let strict = parsed.has("strict")
        let allowMacros = parsed.has("allow-macros")
        var payloads: [FileValidationPayload] = []
        var anyFailed = false

        for file in parsed.positionals {
            let doc = try openInputDocument(file, password: pwd, allowMacros: allowMacros).document
            let report = doc.validate()
            let warnings = report.issues.filter { $0.severity == .warning }.count
            let errors = report.issues.filter { $0.severity == .error }.count
            let passed = errors == 0 && (!strict || warnings == 0)
            if !passed { anyFailed = true }
            payloads.append(FileValidationPayload(
                path: file,
                valid: passed,
                errorCount: errors,
                warningCount: warnings,
                issues: report.issues
            ))
        }

        if parsed.has("json") {
            try printJSON(payloads)
        } else {
            for item in payloads {
                let badge = item.valid ? "PASS" : "FAIL"
                writeStdoutLine("[\(badge)] \(item.path) (\(item.errorCount) errors, \(item.warningCount) warnings)")
                for issue in item.issues {
                    writeStdoutLine("  \(issue.description)")
                }
            }
        }
        return anyFailed ? 1 : 0
    }

    static func runExport(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("format", short: "f", arity: .single),
            OptionSpec("output", short: "o", arity: .single),
            OptionSpec("page", short: "p", arity: .single),
            OptionSpec("scale", arity: .single),
            OptionSpec("quality", arity: .single),
            OptionSpec("notes")
        ] + commonSecuritySpecs)
        if parsed.has("help") {
            writeStdoutLine(
                "Usage: swiftoffice export <file|-> --format <pdf|svg|png|jpeg|html|md|txt|json|csv|tsv>"
                    + " [-o <path|->] [--page <1-based>] [--scale <n>] [--password <pw>] [--password-stdin]"
            )
            return 0
        }
        guard parsed.positionals.count == 1 else {
            throw CLIUsageError(message: "export expects 1 input file (or '-')")
        }
        guard let fmtRaw = parsed.value("format")?.lowercased() else {
            throw CLIUsageError(message: "export requires --format <pdf|svg|png|jpeg|html|md|txt|json|csv|tsv>")
        }
        let scale = try parsed.double("scale") ?? 2.0
        guard scale > 0 else { throw CLIUsageError(message: "--scale must be greater than 0") }
        let quality = try parsed.double("quality") ?? 0.9
        guard (0.0 ... 1.0).contains(quality) else {
            throw CLIUsageError(message: "--quality must be between 0.0 and 1.0")
        }

        let inputPath = parsed.positionals[0]
        let pwd = try resolvePassword(parsed, inputPaths: [inputPath])
        let doc = try openInputDocument(inputPath, password: pwd, allowMacros: parsed.has("allow-macros")).document
        let pageOneBased = try parsed.int("page")

        if fmtRaw == "csv" || fmtRaw == "tsv" {
            guard case .spreadsheet(let book) = doc else {
                throw CLIUsageError(message: "\(fmtRaw.uppercased()) export is only supported for spreadsheets")
            }
            let sheetIdx = (pageOneBased ?? 1) - 1
            guard book.sheets.indices.contains(sheetIdx) else {
                throw CLIUsageError(message: "Sheet index \(sheetIdx + 1) is out of range (1...\(book.sheets.count))")
            }
            let tableText = fmtRaw == "tsv"
                ? try book.sheets[sheetIdx].tsv(epoch1904: book.uses1904DateSystem)
                : try book.sheets[sheetIdx].csv(epoch1904: book.uses1904DateSystem)
            try writeOutput(Data(tableText.utf8), to: parsed.value("output"), binary: false)
            return 0
        }

        return try performRenderedExport(
            doc: doc,
            fmtRaw: fmtRaw,
            scale: scale,
            quality: quality,
            includeNotes: parsed.has("notes"),
            pageOneBased: pageOneBased,
            outputPath: parsed.value("output")
        )
    }

    private static func performRenderedExport(
        doc: OfficeDocument,
        fmtRaw: String,
        scale: Double,
        quality: Double,
        includeNotes: Bool,
        pageOneBased: Int?,
        outputPath: String?
    ) throws -> Int32 {
        let format: OfficeExportFormat
        let isSinglePageFormat: Bool
        let isBinary: Bool
        switch fmtRaw {
        case "pdf": format = .pdf; isSinglePageFormat = false; isBinary = true
        case "svg": format = .svg; isSinglePageFormat = true; isBinary = false
        case "png": format = .png(scale: scale); isSinglePageFormat = true; isBinary = true
        case "jpg", "jpeg": format = .jpeg(scale: scale, quality: quality); isSinglePageFormat = true; isBinary = true
        case "html": format = .html; isSinglePageFormat = false; isBinary = false
        case "md", "markdown": format = .markdown(includeNotes: includeNotes); isSinglePageFormat = false; isBinary = false
        case "txt", "text": format = .plainText(includeNotes: includeNotes); isSinglePageFormat = false; isBinary = false
        case "json": format = .json; isSinglePageFormat = false; isBinary = false
        default: throw CLIUsageError(message: "Unsupported export format '\(fmtRaw)'")
        }

        if let p = pageOneBased {
            let pages = try doc.pages()
            guard p >= 1 && p <= pages.count else {
                throw CLIUsageError(message: "Page \(p) is out of range (1...\(pages.count))")
            }
            try writeOutput(try pages.page(at: p - 1).export(format), to: outputPath, binary: isBinary)
        } else if isSinglePageFormat {
            let pages = try doc.pages()
            if pages.count == 1 || outputPath == nil || outputPath == "-" {
                try writeOutput(try pages.page(at: 0).export(format), to: outputPath, binary: isBinary)
            } else if let outPath = outputPath {
                let outURL = URL(fileURLWithPath: outPath)
                if outURL.pathExtension.isEmpty {
                    try pages.exportPages(format, to: outURL)
                } else {
                    try SharedAtomicFileWriter.write(try pages.page(at: 0).export(format), to: outURL)
                }
            }
        } else {
            try writeOutput(try doc.export(format), to: outputPath, binary: isBinary)
        }
        return 0
    }

    static func runRecalc(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("output", short: "o", arity: .single)
        ] + commonSecuritySpecs)
        if parsed.has("help") {
            writeStdoutLine(
                "Usage: swiftoffice recalc [--allow-macros] [--password <pw>]"
                    + " [--password-stdin] <input.xlsx|-> [-o <output.xlsx|->]"
            )
            return 0
        }
        guard parsed.positionals.count == 1 else {
            throw CLIUsageError(message: "recalc expects 1 input workbook (or '-')")
        }
        let inputPath = parsed.positionals[0]
        let outPath = parsed.value("output") ?? (inputPath == "-" ? "-" : inputPath)
        let pwd = try resolvePassword(parsed, inputPaths: [inputPath])
        var doc = try openInputDocument(inputPath, password: pwd, allowMacros: parsed.has("allow-macros")).document
        guard doc.format == .xlsx else {
            throw CLIUsageError(message: "recalc requires a spreadsheet workbook")
        }
        doc.recalculate()
        if outPath == "-" {
            try writeOutput(try doc.data(), to: "-", binary: true)
        } else {
            try doc.write(to: URL(fileURLWithPath: outPath))
        }
        return 0
    }

    static func runReplace(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("output", short: "o", arity: .single),
            OptionSpec("set", short: "s", arity: .repeating),
            OptionSpec("map-json", arity: .single),
            OptionSpec("replacements-json", arity: .single)
        ] + commonSecuritySpecs)
        if parsed.has("help") {
            writeStdoutLine(
                "Usage: swiftoffice replace [--allow-macros] [--password <pw>]"
                    + " [--password-stdin] <input|-> -o <output|-> (--map-json <json> | --set KEY=VALUE ...)"
            )
            return 0
        }
        guard let inputPath = parsed.positionals.first else {
            throw CLIUsageError(message: "replace expects 1 input file (or '-')")
        }
        guard let outPath = parsed.value("output") else {
            throw CLIUsageError(message: "replace requires -o / --output <path|->")
        }
        if parsed.has("map-json") && parsed.has("replacements-json") {
            throw CLIUsageError(message: "Specify either --map-json or --replacements-json, not both")
        }
        var map: [String: String] = [:]
        var hasReplacementSource = false
        if let rawJSON = parsed.value("map-json") ?? parsed.value("replacements-json") {
            guard let jsonData = rawJSON.data(using: .utf8) else {
                throw CLIUsageError(message: "Invalid UTF-8 in --map-json")
            }
            do {
                map = try JSONDecoder().decode([String: String].self, from: jsonData)
            } catch {
                throw CLIUsageError(message: "Invalid JSON replacement object: \(error.localizedDescription)")
            }
            hasReplacementSource = true
        }
        let pairs = parsed.allValues("set") + Array(parsed.positionals.dropFirst())
        for item in pairs {
            let split = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard split.count == 2, !split[0].isEmpty else {
                throw CLIUsageError(message: "Invalid replacement pair '\(item)' (expected KEY=VALUE)")
            }
            map[String(split[0])] = String(split[1])
            hasReplacementSource = true
        }
        guard hasReplacementSource else {
            throw CLIUsageError(message: "replace requires --map-json <json> or at least one --set KEY=VALUE")
        }
        let pwd = try resolvePassword(parsed, inputPaths: [inputPath])
        var doc = try openInputDocument(inputPath, password: pwd, allowMacros: parsed.has("allow-macros")).document
        let count = map.isEmpty ? 0 : doc.replaceText(map)
        doc.recalculate()
        if outPath == "-" {
            try writeOutput(try doc.data(), to: "-", binary: true)
            writeStderr("Replaced \(count) occurrence\(count == 1 ? "" : "s")\n")
        } else {
            try doc.write(to: URL(fileURLWithPath: outPath))
            writeStdoutLine("Replaced \(count) occurrence\(count == 1 ? "" : "s")")
        }
        return 0
    }

    static func runText(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("markdown", short: "m"),
            OptionSpec("notes", short: "n")
        ] + commonSecuritySpecs)
        if parsed.has("help") {
            writeStdoutLine(
                "Usage: swiftoffice text [--markdown] [--notes] [--password <pw>]"
                    + " [--password-stdin] [--allow-macros] <file|->"
            )
            return 0
        }
        guard parsed.positionals.count == 1 else {
            throw CLIUsageError(message: "text expects 1 input file (or '-')")
        }
        let inputPath = parsed.positionals[0]
        let pwd = try resolvePassword(parsed, inputPaths: [inputPath])
        let doc = try openInputDocument(inputPath, password: pwd, allowMacros: parsed.has("allow-macros")).document
        let text = parsed.has("markdown")
            ? doc.markdown(includeNotes: parsed.has("notes"))
            : doc.plainText(includeNotes: parsed.has("notes"))
        writeStdoutLine(text)
        return 0
    }
}
