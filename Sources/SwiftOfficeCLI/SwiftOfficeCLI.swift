import Foundation
import SwiftOffice

enum SwiftOfficeVersion {
    static let current = "1.0.0"
}

@main
enum SwiftOfficeCLI {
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

    static func writeStderr(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }

    static func run(_ args: [String]) throws -> Int32 {
        guard let first = args.first else {
            print(globalHelp)
            return 0
        }
        let rest = args.dropFirst()
        switch first {
        case "-h", "--help", "help":
            print(globalHelp)
            return 0
        case "-V", "--version", "version":
            print("swiftoffice \(SwiftOfficeVersion.current)")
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

    SUBCOMMANDS:
      info [--json] [--password <pw>] [--allow-macros] <file|->
          Inspect format, variant, metadata, structure, and page count.
      validate [--strict] [--json] [--password <pw>] [--allow-macros] <file...>
          Run structural, security, formula, and accessibility checks.
      export <file|-> --format <pdf|svg|png|jpeg|html|md|txt|json|csv> [-o <path|->] [--page <n>] [--scale <n>]
          Render or convert a document to vector, raster, or structured output.
      convert <input|-> -o <output|-> [--to <docx|xlsx|pptx|odt|ods|odp|csv|tsv|pdf|html|md|txt>]
          Convert between OOXML, legacy binary (.doc/.xls/.ppt/.xlsb), OpenDocument (.odt/.ods/.odp), and CSV/TSV.
      encrypt <input|-> -o <output|-> (--password <pw> | --password-env <VAR>)
          Encrypt an Office document with [MS-OFFCRYPTO] Agile AES-256-CBC/SHA-512.
      decrypt <input|-> -o <output|-> (--password <pw> | --password-env <VAR>)
          Decrypt an [MS-OFFCRYPTO] Agile or Standard password-protected Office document.
      diff [--json] [--exit-code] [--password <pw>] <left> <right>
          Compute a semantic structural diff between two Office documents.
      sanitize [--profile <standard|strict|government>] [--json] <input|-> -o <output|->
          Perform Content Disarm & Reconstruction (strip metadata, comments, notes, external links, hidden items).
      inspect [--json] <input|->
          Forensic package inspection (encryption scheme, macros, external targets, XML-DSig signatures).
      recalc [--allow-macros] <input.xlsx> [-o <output.xlsx>]
          Evaluate all formulas and dynamic arrays in a workbook.
      replace [--allow-macros] <input> -o <output> --set KEY=VALUE [--set KEY2=VALUE2 ...]
          Simultaneously substitute placeholder tokens while preserving document formatting.
      text [--markdown] [--notes] [--password <pw>] [--allow-macros] <file|->
          Extract UTF-8 plain text or GitHub-flavored Markdown to stdout.
      completions <zsh|bash|fish>
          Generate shell completion scripts.
      bench [--iterations <n>] [--json]
          Run built-in reproducible throughput benchmarks.
    """

    private static func printJSON<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)
        print(String(decoding: data, as: UTF8.self))
    }

    // MARK: - info

    private struct InfoPayload: Codable {
        var path: String
        var byteSize: Int
        var summary: DocumentSummary
        var pageCount: Int
        var properties: DocumentProperties
    }

    private static func runInfo(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("json", short: "j"),
            OptionSpec("allow-macros")
        ])
        if parsed.has("help") {
            print("Usage: swiftoffice info [--json] [--allow-macros] <file>")
            return 0
        }
        guard parsed.positionals.count == 1 else {
            throw CLIUsageError(message: "info expects exactly 1 input file")
        }
        let url = URL(fileURLWithPath: parsed.positionals[0])
        let raw = try SecurityLimits.standard.readLocalFile(url)
        let doc = try OfficeDocument(data: raw, allowMacroAndTemplateVariants: parsed.has("allow-macros"))
        let sum = doc.summary()
        let pageCount = (try? doc.pages().count) ?? 0

        if parsed.has("json") {
            try printJSON(InfoPayload(
                path: url.path,
                byteSize: raw.count,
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
            print("Format:   \(sum.format.rawValue) (\(sum.variant.rawValue))")
            print("Size:     \(raw.count) bytes")
            print("Structure: \(sum.unitCount) \(unitLabel), \(pageCount) pages, \(sum.tableCount) tables, \(sum.formulaCount) formulas")
            if let title = sum.title, !title.isEmpty { print("Title:    \(title)") }
            if let author = sum.author, !author.isEmpty { print("Author:   \(author)") }
        }
        return 0
    }

    // MARK: - validate

    private struct FileValidationPayload: Codable {
        var path: String
        var valid: Bool
        var errorCount: Int
        var warningCount: Int
        var issues: [ValidationIssue]
    }

    private static func runValidate(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("strict", short: "s"),
            OptionSpec("json", short: "j"),
            OptionSpec("allow-macros")
        ])
        if parsed.has("help") {
            print("Usage: swiftoffice validate [--strict] [--json] [--allow-macros] <file...>")
            return 0
        }
        guard !parsed.positionals.isEmpty else {
            throw CLIUsageError(message: "validate requires at least 1 file")
        }
        let strict = parsed.has("strict")
        var payloads: [FileValidationPayload] = []
        var anyFailed = false

        for file in parsed.positionals {
            let url = URL(fileURLWithPath: file)
            let doc = try OfficeDocument(
                contentsOf: url,
                allowMacroAndTemplateVariants: parsed.has("allow-macros")
            )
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
                print("[\(badge)] \(item.path) (\(item.errorCount) errors, \(item.warningCount) warnings)")
                for issue in item.issues {
                    print("  \(issue.description)")
                }
            }
        }
        return anyFailed ? 1 : 0
    }

    // MARK: - export

    private static func runExport(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("format", short: "f", arity: .single),
            OptionSpec("output", short: "o", arity: .single),
            OptionSpec("page", short: "p", arity: .single),
            OptionSpec("scale", arity: .single),
            OptionSpec("quality", arity: .single),
            OptionSpec("notes"),
            OptionSpec("allow-macros")
        ])
        if parsed.has("help") {
            print("Usage: swiftoffice export <file> --format <pdf|svg|png|jpeg|html|md|txt|json|csv> [-o <path>] [--page <1-based>] [--scale <n>]")
            return 0
        }
        guard parsed.positionals.count == 1 else {
            throw CLIUsageError(message: "export expects 1 input file")
        }
        guard let fmtRaw = parsed.value("format")?.lowercased() else {
            throw CLIUsageError(message: "export requires --format <pdf|svg|png|jpeg|html|md|txt|json|csv>")
        }
        let scale = try parsed.double("scale") ?? 2.0
        guard scale > 0 else {
            throw CLIUsageError(message: "--scale must be greater than 0")
        }
        let quality = try parsed.double("quality") ?? 0.9
        guard (0.0...1.0).contains(quality) else {
            throw CLIUsageError(message: "--quality must be between 0.0 and 1.0")
        }
        let includeNotes = parsed.has("notes")
        let pageOneBased = try parsed.int("page")

        let inputURL = URL(fileURLWithPath: parsed.positionals[0])
        let doc = try OfficeDocument(
            contentsOf: inputURL,
            allowMacroAndTemplateVariants: parsed.has("allow-macros")
        )

        if fmtRaw == "csv" {
            guard case .spreadsheet(let book) = doc else {
                throw CLIUsageError(message: "CSV export is only supported for spreadsheet (.xlsx) files")
            }
            let sheetIdx = (pageOneBased ?? 1) - 1
            guard book.sheets.indices.contains(sheetIdx) else {
                throw CLIUsageError(message: "Sheet index \(sheetIdx + 1) is out of range (1...\(book.sheets.count))")
            }
            let csvText = try book.sheets[sheetIdx].csv(epoch1904: book.uses1904DateSystem)
            let csvBytes = Data(csvText.utf8)
            try writeOutput(csvBytes, to: parsed.value("output"), binary: false)
            return 0
        }

        let format: OfficeExportFormat
        let isSinglePageFormat: Bool
        let isBinary: Bool
        switch fmtRaw {
        case "pdf":
            format = .pdf; isSinglePageFormat = false; isBinary = true
        case "svg":
            format = .svg; isSinglePageFormat = true; isBinary = false
        case "png":
            format = .png(scale: scale); isSinglePageFormat = true; isBinary = true
        case "jpg", "jpeg":
            format = .jpeg(scale: scale, quality: quality); isSinglePageFormat = true; isBinary = true
        case "html":
            format = .html; isSinglePageFormat = false; isBinary = false
        case "md", "markdown":
            format = .markdown(includeNotes: includeNotes); isSinglePageFormat = false; isBinary = false
        case "txt", "text":
            format = .plainText(includeNotes: includeNotes); isSinglePageFormat = false; isBinary = false
        case "json":
            format = .json; isSinglePageFormat = false; isBinary = false
        default:
            throw CLIUsageError(message: "Unsupported export format '\(fmtRaw)'")
        }

        if let p = pageOneBased {
            let pages = try doc.pages()
            guard p >= 1 && p <= pages.count else {
                throw CLIUsageError(message: "Page \(p) is out of range (1...\(pages.count))")
            }
            let data = try pages.page(at: p - 1).export(format)
            try writeOutput(data, to: parsed.value("output"), binary: isBinary)
        } else if isSinglePageFormat {
            let pages = try doc.pages()
            if pages.count == 1 || parsed.value("output") == nil {
                let data = try pages.page(at: 0).export(format)
                try writeOutput(data, to: parsed.value("output"), binary: isBinary)
            } else if let outPath = parsed.value("output") {
                let outURL = URL(fileURLWithPath: outPath)
                if outURL.pathExtension.isEmpty {
                    try pages.exportPages(format, to: outURL)
                } else {
                    let data = try pages.page(at: 0).export(format)
                    try data.write(to: outURL, options: .atomic)
                }
            }
        } else {
            let data = try doc.export(format)
            try writeOutput(data, to: parsed.value("output"), binary: isBinary)
        }
        return 0
    }

    private static func writeOutput(_ data: Data, to outputPath: String?, binary: Bool) throws {
        if let path = outputPath, path != "-" {
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        } else {
            FileHandle.standardOutput.write(data)
            if !binary && data.last != 0x0A {
                FileHandle.standardOutput.write(Data([0x0A]))
            }
        }
    }

    // MARK: - recalc

    private static func runRecalc(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("output", short: "o", arity: .single),
            OptionSpec("allow-macros")
        ])
        if parsed.has("help") {
            print("Usage: swiftoffice recalc [--allow-macros] <input.xlsx> [-o <output.xlsx>]")
            return 0
        }
        guard parsed.positionals.count == 1 else {
            throw CLIUsageError(message: "recalc expects 1 input workbook")
        }
        let inURL = URL(fileURLWithPath: parsed.positionals[0])
        var doc = try OfficeDocument(
            contentsOf: inURL,
            allowMacroAndTemplateVariants: parsed.has("allow-macros")
        )
        guard doc.format == .xlsx else {
            throw CLIUsageError(message: "recalc requires an Excel (.xlsx) workbook")
        }
        doc.recalculate()
        let outURL = parsed.value("output").map { URL(fileURLWithPath: $0) } ?? inURL
        try doc.write(to: outURL)
        return 0
    }

    // MARK: - replace

    private static func runReplace(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("output", short: "o", arity: .single),
            OptionSpec("set", short: "s", arity: .repeating),
            OptionSpec("allow-macros")
        ])
        if parsed.has("help") {
            print("Usage: swiftoffice replace [--allow-macros] <input> -o <output> --set KEY=VALUE ...")
            return 0
        }
        guard parsed.positionals.count == 1 else {
            throw CLIUsageError(message: "replace expects 1 input file")
        }
        guard let outPath = parsed.value("output") else {
            throw CLIUsageError(message: "replace requires -o / --output <path>")
        }
        let pairs = parsed.allValues("set")
        guard !pairs.isEmpty else {
            throw CLIUsageError(message: "replace requires at least one --set KEY=VALUE")
        }
        var map: [String: String] = [:]
        for item in pairs {
            let split = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard split.count == 2, !split[0].isEmpty else {
                throw CLIUsageError(message: "Invalid --set pair '\(item)' (expected KEY=VALUE)")
            }
            map[String(split[0])] = String(split[1])
        }
        var doc = try OfficeDocument(
            contentsOf: URL(fileURLWithPath: parsed.positionals[0]),
            allowMacroAndTemplateVariants: parsed.has("allow-macros")
        )
        let count = doc.replaceText(map)
        doc.recalculate()
        try doc.write(to: URL(fileURLWithPath: outPath))
        print("Replaced \(count) occurrence\(count == 1 ? "" : "s")")
        return 0
    }

    // MARK: - text

    private static func runText(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("markdown", short: "m"),
            OptionSpec("notes", short: "n"),
            OptionSpec("allow-macros")
        ])
        if parsed.has("help") {
            print("Usage: swiftoffice text [--markdown] [--notes] [--allow-macros] <file>")
            return 0
        }
        guard parsed.positionals.count == 1 else {
            throw CLIUsageError(message: "text expects 1 input file")
        }
        let doc = try OfficeDocument(
            contentsOf: URL(fileURLWithPath: parsed.positionals[0]),
            allowMacroAndTemplateVariants: parsed.has("allow-macros")
        )
        let text = parsed.has("markdown")
            ? doc.markdown(includeNotes: parsed.has("notes"))
            : doc.plainText(includeNotes: parsed.has("notes"))
        print(text)
        return 0
    }

    // MARK: - bench

    private struct BenchMetric: Codable {
        var name: String
        var medianMilliseconds: Double
    }

    private static func runBench(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("iterations", short: "n", arity: .single),
            OptionSpec("json", short: "j")
        ])
        if parsed.has("help") {
            print("Usage: swiftoffice bench [--iterations <n>] [--json]")
            return 0
        }
        let iterations = try parsed.int("iterations") ?? 3
        guard iterations >= 1 else {
            throw CLIUsageError(message: "--iterations must be at least 1")
        }
        var metrics: [BenchMetric] = []

        func record(_ name: String, _ work: () throws -> Int) throws {
            var samples: [Double] = []
            var sink = 0
            for _ in 0..<iterations {
                let start = ContinuousClock.now
                sink &+= try work()
                let elapsed = start.duration(to: ContinuousClock.now)
                let ms = Double(elapsed.components.seconds) * 1000.0
                    + Double(elapsed.components.attoseconds) / 1e15
                samples.append(ms)
            }
            samples.sort()
            if sink == Int.min { writeStderr("") }
            metrics.append(BenchMetric(name: name, medianMilliseconds: samples[samples.count / 2]))
        }

        // 1. XLSX 10,000-cell formula DAG + VLOOKUP + SUM
        var sheet = Worksheet(name: "Data")
        for r in 1...2_500 {
            sheet.cells[try CellAddress(row: r, column: 1)] = Cell(.text("K-\(r)"))
            sheet.cells[try CellAddress(row: r, column: 2)] = Cell(.number(Double(r) * 1.5))
            sheet.cells[try CellAddress(row: r, column: 3)] = Cell(.blank, formula: "B\(r)*1.1")
        }
        sheet.cells[try CellAddress(row: 1, column: 5)] = Cell(.blank, formula: "SUM(C1:Z20000)")
        for q in 1...250 {
            let k = (q * 9) % 2_500 + 1
            sheet.cells[try CellAddress(row: q, column: 6)] = Cell(
                .blank,
                formula: "VLOOKUP(\"K-\(k)\", A1:C2500, 3, FALSE)"
            )
        }
        let wb = Workbook(sheets: [sheet])
        try record("xlsx_recalc_10k_dag") {
            var copy = wb
            copy.recalculate()
            return copy.sheets[0].cells.count
        }

        // 2. DOCX multi-key template patching + save
        var blocks: [WordBlock] = []
        for i in 1...60 {
            blocks.append(.heading("Heading \(i) {{KEY_\(i % 10)}}", level: 1))
            blocks.append(.paragraph("Quarter summary for {{KEY_\(i % 10)}} with target {{VAL_\(i % 10)}}."))
        }
        let docxBytes = try WordDocument(blocks: blocks).data()
        var map: [String: String] = [:]
        for k in 0..<10 {
            map["{{KEY_\(k)}}"] = "Unit-\(k)"
            map["{{VAL_\(k)}}"] = "\(k * 100)"
        }
        try record("docx_template_replace_20keys") {
            var d = try WordDocument(data: docxBytes)
            let c = d.replaceText(map)
            return c + (try d.data().count)
        }

        // 3. PPTX 10-slide build + cross-platform vector PDF & SVG export
        let deck = Presentation {
            for i in 1...10 {
                Slide(title: "Slide \(i)", subtitle: "Vector benchmark \(i)")
            }
        }
        try record("pptx_10slides_svg_and_pdf") {
            let pages = deck.pages()
            let svg = try pages.page(at: 0).export(.svg)
            let pdf = try pages.export(.pdf)
            return svg.count + pdf.count
        }

        if parsed.has("json") {
            try printJSON(metrics)
        } else {
            for m in metrics {
                print("\(m.name): \(String(format: "%.2f", m.medianMilliseconds)) ms")
            }
        }
        return 0
    }

    // MARK: - Enterprise Operations, Crypto, Conversion & Completions

    private static func readInputBytes(_ path: String) throws -> Data {
        if path == "-" {
            return FileHandle.standardInput.readDataToEndOfFile()
        }
        return try SecurityLimits.standard.readLocalFile(URL(fileURLWithPath: path))
    }

    private static func openInputDocument(
        _ path: String,
        password: String?,
        allowMacros: Bool = true
    ) throws -> OfficeDocument {
        if path == "-" {
            let raw = FileHandle.standardInput.readDataToEndOfFile()
            return try OfficeDocument(data: raw, password: password, allowMacroAndTemplateVariants: allowMacros)
        }
        return try OfficeDocument(
            contentsOf: URL(fileURLWithPath: path),
            password: password,
            allowMacroAndTemplateVariants: allowMacros
        )
    }

    private static func resolvePassword(_ parsed: ParsedArgs) throws -> String? {
        if let direct = parsed.value("password") { return direct }
        if let envVar = parsed.value("password-env") {
            guard let secret = ProcessInfo.processInfo.environment[envVar], !secret.isEmpty else {
                throw CLIUsageError(message: "Environment variable '\(envVar)' is not set or empty")
            }
            return secret
        }
        return nil
    }

    private static func runConvert(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("output", short: "o", arity: .single),
            OptionSpec("to", short: "t", arity: .single),
            OptionSpec("password", arity: .single),
            OptionSpec("password-env", arity: .single),
            OptionSpec("allow-macros")
        ])
        if parsed.has("help") {
            print("Usage: swiftoffice convert <input|-> -o <output|-> [--to <format>] [--password <pw>]")
            return 0
        }
        guard parsed.positionals.count == 1 else {
            throw CLIUsageError(message: "convert expects 1 input path (or '-')")
        }
        let outPath = parsed.value("output")
        let targetExt = parsed.value("to") ?? outPath.map { URL(fileURLWithPath: $0).pathExtension } ?? ""
        guard !targetExt.isEmpty else {
            throw CLIUsageError(message: "convert requires -o <file.ext> or --to <format>")
        }
        let doc = try openInputDocument(parsed.positionals[0], password: try resolvePassword(parsed))
        let converted = try doc.convertData(to: targetExt)
        try writeOutput(converted, to: outPath, binary: true)
        return 0
    }

    private static func runEncrypt(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("output", short: "o", arity: .single),
            OptionSpec("password", arity: .single),
            OptionSpec("password-env", arity: .single)
        ])
        if parsed.has("help") {
            print("Usage: swiftoffice encrypt <input|-> -o <output|-> (--password <pw> | --password-env <VAR>)")
            return 0
        }
        guard parsed.positionals.count == 1, let outPath = parsed.value("output") else {
            throw CLIUsageError(message: "encrypt requires <input> and -o <output>")
        }
        guard let pwd = try resolvePassword(parsed), !pwd.isEmpty else {
            throw CLIUsageError(message: "encrypt requires --password or --password-env")
        }
        let doc = try openInputDocument(parsed.positionals[0], password: nil)
        let encrypted = try doc.data(password: pwd)
        try writeOutput(encrypted, to: outPath, binary: true)
        return 0
    }

    private static func runDecrypt(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("output", short: "o", arity: .single),
            OptionSpec("password", arity: .single),
            OptionSpec("password-env", arity: .single)
        ])
        if parsed.has("help") {
            print("Usage: swiftoffice decrypt <input|-> -o <output|-> (--password <pw> | --password-env <VAR>)")
            return 0
        }
        guard parsed.positionals.count == 1, let outPath = parsed.value("output") else {
            throw CLIUsageError(message: "decrypt requires <input> and -o <output>")
        }
        guard let pwd = try resolvePassword(parsed) else {
            throw CLIUsageError(message: "decrypt requires --password or --password-env")
        }
        let raw = try readInputBytes(parsed.positionals[0])
        let decrypted = try OOXMLCrypto.decrypt(raw, password: pwd)
        try writeOutput(decrypted, to: outPath, binary: true)
        return 0
    }

    private static func runDiff(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("json", short: "j"),
            OptionSpec("exit-code"),
            OptionSpec("password", arity: .single),
            OptionSpec("password-env", arity: .single)
        ])
        if parsed.has("help") {
            print("Usage: swiftoffice diff [--json] [--exit-code] [--password <pw>] <left> <right>")
            return 0
        }
        guard parsed.positionals.count == 2 else {
            throw CLIUsageError(message: "diff requires <left> and <right> files")
        }
        let pwd = try resolvePassword(parsed)
        let lhs = try openInputDocument(parsed.positionals[0], password: pwd)
        let rhs = try openInputDocument(parsed.positionals[1], password: pwd)
        let diff = lhs.diff(against: rhs)
        if parsed.has("json") {
            try printJSON(diff)
        } else if diff.isIdentical {
            print("Identical")
        } else {
            for entry in diff.entries {
                print("[\(entry.kind.rawValue.uppercased())] \(entry.location): "
                    + "\(entry.before ?? "<none>") -> \(entry.after ?? "<none>")")
            }
        }
        return (parsed.has("exit-code") && !diff.isIdentical) ? 1 : 0
    }

    private static func runSanitize(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("output", short: "o", arity: .single),
            OptionSpec("profile", arity: .single),
            OptionSpec("json", short: "j"),
            OptionSpec("password", arity: .single),
            OptionSpec("password-env", arity: .single)
        ])
        if parsed.has("help") {
            print("Usage: swiftoffice sanitize [--profile <standard|strict|government>] [--json] <input|-> -o <output>")
            return 0
        }
        guard parsed.positionals.count == 1, let outPath = parsed.value("output") else {
            throw CLIUsageError(message: "sanitize requires <input> and -o <output>")
        }
        let options: SanitizeOptions = switch (parsed.value("profile") ?? "government").lowercased() {
        case "standard": .standard
        case "strict": .strict
        case "government": .government
        default: throw CLIUsageError(message: "Unknown --profile (expected standard, strict, or government)")
        }
        var doc = try openInputDocument(parsed.positionals[0], password: try resolvePassword(parsed))
        let report = doc.sanitize(options: options)
        try writeOutput(try doc.data(), to: outPath, binary: true)
        if parsed.has("json") {
            try printJSON(report)
        } else if outPath != "-" {
            print("Sanitized: \(report.clearedMetadataFields) metadata, \(report.removedComments) comments, "
                + "\(report.removedSpeakerNotes) notes, \(report.removedExternalLinks) links, "
                + "\(report.removedHiddenItems) hidden items")
        }
        return 0
    }

    private static func runInspect(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [OptionSpec("json", short: "j")])
        if parsed.has("help") {
            print("Usage: swiftoffice inspect [--json] <input|->")
            return 0
        }
        guard parsed.positionals.count == 1 else {
            throw CLIUsageError(message: "inspect expects 1 input file (or '-')")
        }
        let raw = try readInputBytes(parsed.positionals[0])
        let report = try OfficeDocument.inspect(data: raw)
        try printJSON(report)
        return 0
    }

    private static func runCompletions(_ args: ArraySlice<String>) throws -> Int32 {
        guard args.count == 1, let shell = args.first?.lowercased() else {
            throw CLIUsageError(message: "Usage: swiftoffice completions <zsh|bash|fish>")
        }
        let cmds = "info validate export convert encrypt decrypt diff sanitize inspect recalc replace text completions bench"
        switch shell {
        case "zsh":
            let quoted = cmds.replacingOccurrences(of: " ", with: "' '")
            print("#compdef swiftoffice\n_swiftoffice() {\n  local -a subcmds=('\(quoted)')\n"
                + "  _arguments '1:subcommand:compadd -a subcmds' '*:file:_files'\n}\n_swiftoffice \"$@\"")
        case "bash":
            print("_swiftoffice() {\n  COMPREPLY=( $(compgen -W \"\(cmds)\" -- \"${COMP_WORDS[COMP_CWORD]}\") )\n}\ncomplete -F _swiftoffice swiftoffice")
        case "fish":
            for cmd in cmds.split(separator: " ") {
                print("complete -c swiftoffice -n '__fish_use_subcommand' -a '\(cmd)'")
            }
        default:
            throw CLIUsageError(message: "Unsupported shell '\(shell)' (expected zsh, bash, or fish)")
        }
        return 0
    }
}
