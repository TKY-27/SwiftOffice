import Foundation
import SwiftOffice

// MARK: - Enterprise Operations, Conversion, Cryptography, CDR, Inspection & Benchmarks

extension SwiftOfficeCLI {
    static func runConvert(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("output", short: "o", arity: .single),
            OptionSpec("to", short: "t", arity: .single),
            OptionSpec("output-password", arity: .single),
            OptionSpec("output-password-env", arity: .single),
            OptionSpec("output-password-stdin")
        ] + commonSecuritySpecs)
        if parsed.has("help") {
            writeStdoutLine(
                "Usage: swiftoffice convert <input|-> -o <output|-> [--to <format>]"
                    + " [--password <pw>] [--password-stdin] [--output-password <pw>]"
                    + " [--output-password-stdin] [--allow-macros]"
            )
            return 0
        }
        guard parsed.positionals.count == 1 else {
            throw CLIUsageError(message: "convert expects 1 input path (or '-')")
        }
        let inputPath = parsed.positionals[0]
        let outPath = parsed.value("output")
        let inferredExt = (outPath != nil && outPath != "-")
            ? URL(fileURLWithPath: outPath!).pathExtension
            : ""
        let targetExt = parsed.value("to") ?? inferredExt
        guard !targetExt.isEmpty else {
            throw CLIUsageError(message: "convert requires -o <file.ext> or --to <format>")
        }
        let inPwd = try resolvePassword(parsed, inputPaths: [inputPath])
        let outPwd = try resolveOutputPassword(parsed, inputPaths: [inputPath])
        let doc = try openInputDocument(inputPath, password: inPwd, allowMacros: parsed.has("allow-macros")).document
        let converted = try doc.convertData(to: targetExt, password: outPwd)
        try writeOutput(converted, to: outPath, binary: true)
        return 0
    }

    static func runEncrypt(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("output", short: "o", arity: .single)
        ] + commonSecuritySpecs)
        if parsed.has("help") {
            writeStdoutLine(
                "Usage: swiftoffice encrypt <input|-> -o <output|->"
                    + " (--password <pw> | --password-stdin | --password-env <VAR>) [--allow-macros]"
            )
            return 0
        }
        guard parsed.positionals.count == 1, let outPath = parsed.value("output") else {
            throw CLIUsageError(message: "encrypt requires <input|-> and -o <output|->")
        }
        let inputPath = parsed.positionals[0]
        guard let pwd = try resolvePassword(parsed, inputPaths: [inputPath]), !pwd.isEmpty else {
            throw CLIUsageError(
                message: "encrypt requires --password, --password-stdin, --password-env, or SWIFTOFFICE_PASSWORD"
            )
        }
        let doc = try openInputDocument(inputPath, password: nil, allowMacros: parsed.has("allow-macros")).document
        let encrypted = try doc.data(password: pwd)
        try writeOutput(encrypted, to: outPath, binary: true)
        return 0
    }

    static func runDecrypt(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("output", short: "o", arity: .single)
        ] + commonSecuritySpecs)
        if parsed.has("help") {
            writeStdoutLine(
                "Usage: swiftoffice decrypt <input|-> -o <output|->"
                    + " (--password <pw> | --password-stdin | --password-env <VAR>) [--allow-macros]"
            )
            return 0
        }
        guard parsed.positionals.count == 1, let outPath = parsed.value("output") else {
            throw CLIUsageError(message: "decrypt requires <input|-> and -o <output|->")
        }
        let inputPath = parsed.positionals[0]
        guard let pwd = try resolvePassword(parsed, inputPaths: [inputPath]) else {
            throw CLIUsageError(
                message: "decrypt requires --password, --password-stdin, --password-env, or SWIFTOFFICE_PASSWORD"
            )
        }
        let raw = try readInputBytes(inputPath)
        let decrypted = try OOXMLCrypto.decrypt(raw, password: pwd)
        _ = try OfficeDocument(data: decrypted, allowMacroAndTemplateVariants: parsed.has("allow-macros"))
        try writeOutput(decrypted, to: outPath, binary: true)
        return 0
    }

    static func runDiff(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("json", short: "j"),
            OptionSpec("exit-code")
        ] + commonSecuritySpecs)
        if parsed.has("help") {
            writeStdoutLine(
                "Usage: swiftoffice diff [--json] [--exit-code] [--password <pw>]"
                    + " [--password-stdin] [--allow-macros] <left|-> <right|->"
            )
            return 0
        }
        guard parsed.positionals.count == 2 else {
            throw CLIUsageError(message: "diff requires <left> and <right> files")
        }
        if parsed.positionals[0] == "-" && parsed.positionals[1] == "-" {
            throw CLIUsageError(message: "diff cannot read both <left> and <right> from '-' stdin")
        }
        let pwd = try resolvePassword(parsed, inputPaths: parsed.positionals)
        let allowMacros = parsed.has("allow-macros")
        let lhs = try openInputDocument(parsed.positionals[0], password: pwd, allowMacros: allowMacros).document
        let rhs = try openInputDocument(parsed.positionals[1], password: pwd, allowMacros: allowMacros).document
        let diff = lhs.diff(against: rhs)
        if parsed.has("json") {
            try printJSON(diff)
        } else if diff.isIdentical {
            writeStdoutLine("Identical")
        } else {
            for entry in diff.entries {
                writeStdoutLine("[\(entry.kind.rawValue.uppercased())] \(entry.location): "
                    + "\(entry.before ?? "<none>") -> \(entry.after ?? "<none>")")
            }
        }
        return (parsed.has("exit-code") && !diff.isIdentical) ? 1 : 0
    }

    static func runSanitize(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("output", short: "o", arity: .single),
            OptionSpec("profile", arity: .single),
            OptionSpec("json", short: "j")
        ] + commonSecuritySpecs)
        if parsed.has("help") {
            writeStdoutLine(
                "Usage: swiftoffice sanitize [--profile <standard|strict|government>]"
                    + " [--json] [--password <pw>] [--password-stdin] [--allow-macros] <input|-> -o <output|->"
            )
            return 0
        }
        guard parsed.positionals.count == 1, let outPath = parsed.value("output") else {
            throw CLIUsageError(message: "sanitize requires <input|-> and -o <output|->")
        }
        let options: SanitizeOptions = switch (parsed.value("profile") ?? "government").lowercased() {
        case "standard": .standard
        case "strict": .strict
        case "government": .government
        default: throw CLIUsageError(message: "Unknown --profile (expected standard, strict, or government)")
        }
        let inputPath = parsed.positionals[0]
        let pwd = try resolvePassword(parsed, inputPaths: [inputPath])
        let allowMacros = parsed.has("allow-macros") || options.cleanRoomRebuild
        var doc = try openInputDocument(inputPath, password: pwd, allowMacros: allowMacros).document
        let report = doc.sanitize(options: options)
        try writeOutput(try doc.data(), to: outPath, binary: true)
        if parsed.has("json") {
            try printJSON(report, toStderr: outPath == "-")
        } else if outPath != "-" {
            writeStdoutLine("Sanitized: \(report.clearedMetadataFields) metadata, \(report.removedComments) comments, "
                + "\(report.removedSpeakerNotes) notes, \(report.removedExternalLinks) links, "
                + "\(report.removedHiddenItems) hidden items")
        }
        return 0
    }

    static func runInspect(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("json", short: "j")
        ] + commonSecuritySpecs)
        if parsed.has("help") {
            writeStdoutLine(
                "Usage: swiftoffice inspect [--json] [--password <pw>] [--password-stdin] <input|->"
            )
            return 0
        }
        guard parsed.positionals.count == 1 else {
            throw CLIUsageError(message: "inspect expects 1 input file (or '-')")
        }
        let inputPath = parsed.positionals[0]
        let pwd = try resolvePassword(parsed, inputPaths: [inputPath])
        let raw = try readInputBytes(inputPath)
        let report = try OfficeDocument.inspect(data: raw, password: pwd)
        try printJSON(report)
        return 0
    }

    // MARK: - bench

    struct BenchMetric: Codable {
        var name: String
        var medianMilliseconds: Double
    }

    static func runBench(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [
            OptionSpec("iterations", short: "n", arity: .single),
            OptionSpec("json", short: "j")
        ])
        if parsed.has("help") {
            writeStdoutLine("Usage: swiftoffice bench [--iterations <n>] [--json]")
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
            for _ in 0 ..< iterations {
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

        try appendXLSXBench(record: record)
        try appendDOCXAndPPTXBench(record: record)

        if parsed.has("json") {
            try printJSON(metrics)
        } else {
            for m in metrics {
                writeStdoutLine("\(m.name): \(String(format: "%.2f", m.medianMilliseconds)) ms")
            }
        }
        return 0
    }

    private static func appendXLSXBench(
        record: (String, () throws -> Int) throws -> Void
    ) throws {
        var sheet = Worksheet(name: "Data")
        for r in 1 ... 2_500 {
            sheet.cells[try CellAddress(row: r, column: 1)] = Cell(.text("K-\(r)"))
            sheet.cells[try CellAddress(row: r, column: 2)] = Cell(.number(Double(r) * 1.5))
            sheet.cells[try CellAddress(row: r, column: 3)] = Cell(.blank, formula: "B\(r)*1.1")
        }
        sheet.cells[try CellAddress(row: 1, column: 5)] = Cell(.blank, formula: "SUM(C1:Z20000)")
        for q in 1 ... 250 {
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
    }

    private static func appendDOCXAndPPTXBench(
        record: (String, () throws -> Int) throws -> Void
    ) throws {
        var blocks: [WordBlock] = []
        for i in 1 ... 60 {
            blocks.append(.heading("Heading \(i) {{KEY_\(i % 10)}}", level: 1))
            blocks.append(.paragraph("Quarter summary for {{KEY_\(i % 10)}} with target {{VAL_\(i % 10)}}."))
        }
        let docxBytes = try WordDocument(blocks: blocks).data()
        var map: [String: String] = [:]
        for k in 0 ..< 10 {
            map["{{KEY_\(k)}}"] = "Unit-\(k)"
            map["{{VAL_\(k)}}"] = "\(k * 100)"
        }
        try record("docx_template_replace_20keys") {
            var d = try WordDocument(data: docxBytes)
            let c = d.replaceText(map)
            return c + (try d.data().count)
        }

        let deck = Presentation {
            for i in 1 ... 10 {
                Slide(title: "Slide \(i)", subtitle: "Vector benchmark \(i)")
            }
        }
        try record("pptx_10slides_svg_and_pdf") {
            let pages = deck.pages()
            let svg = try pages.page(at: 0).export(.svg)
            let pdf = try pages.export(.pdf)
            return svg.count + pdf.count
        }
    }
}
