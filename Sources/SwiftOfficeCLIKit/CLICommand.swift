import Foundation
import SwiftOffice

/// One subcommand. The parser, the help texts and the shell completions all read this description.
struct CLICommand: Sendable {
    enum Inputs: Sendable {
        case none
        case one
        case two
        case oneOrMore
    }

    let name: String
    let summary: String
    /// The arguments as the help shows them.
    let arguments: String
    let inputs: Inputs
    let options: [OptionSpec]
    /// Longer notes for `swiftoffice <command> --help`.
    var details: String = ""
    let run: @Sendable (ParsedArgs) throws -> Int32

    func checkInputs(_ count: Int) throws {
        let fits = switch inputs {
        case .none: count == 0
        case .one: count == 1
        case .two: count == 2
        case .oneOrMore: count >= 1
        }
        guard fits else { throw CLIUsageError(message: "\(name) expects \(arguments.isEmpty ? "no arguments" : arguments)") }
    }

    var help: String {
        var lines = [summary, "", "Usage: swiftoffice \(name)" + (options.isEmpty ? "" : " [options]")
            + (arguments.isEmpty ? "" : " \(arguments)")]
        if !details.isEmpty { lines += ["", details] }
        lines += ["", "Options:"] + Self.table((options + [Self.helpOption]).map { ($0.synopsis, $0.help) })
        return lines.joined(separator: "\n")
    }

    static let helpOption = OptionSpec("help", short: "h", help: "Show this help")

    static func table(_ rows: [(String, String)]) -> [String] {
        let width = (rows.map(\.0.count).max() ?? 0) + 2
        return rows.map { "  " + $0.0.padding(toLength: width, withPad: " ", startingAt: 0) + $0.1 }
    }
}

// MARK: - Options that Several Commands Share

extension OptionSpec {
    static let json = OptionSpec("json", short: "j", help: "Write the result as JSON")
    static let output = OptionSpec("output", short: "o", value: "file", help: "Where to write the result, or - for standard output")

    static let delimitedText: [OptionSpec] = [
        OptionSpec("sheet", value: "name or number", help: "Write this worksheet to CSV or TSV. Numbers count from 1"),
        OptionSpec("separator", value: "character", help: "Separator of the CSV or TSV result, or else of the input. \\t is a tab"),
        OptionSpec("delimiter", value: "character", help: "The same as --separator"),
        OptionSpec("input-separator", value: "character", help: "Separator of CSV or TSV input, when the result is CSV or TSV too"),
        OptionSpec("no-infer-types", help: "Keep the fields of CSV and TSV input as text, such as numbers and dates"),
        OptionSpec("formula-escaping", value: "mode", choices: ["all", "formulasOnly", "none"],
                   help: "Which text that looks like a formula gets an apostrophe in CSV and TSV. Default: all")
    ]

    static let opening: [OptionSpec] = [
        OptionSpec("password", value: "text", help: "Password of the file. Other users can see it; prefer the next two"),
        OptionSpec("password-stdin", help: "Read the first line of standard input (max \(SwiftOfficeCLI.maxPasswordBytes) bytes)"),
        OptionSpec("password-env", value: "variable", help: "Read the password from this variable instead of SWIFTOFFICE_PASSWORD"),
        OptionSpec("input-format", value: "format", choices: SwiftOfficeCLI.delimitedFormats,
                   help: "What standard input holds, if it is CSV or TSV"),
        OptionSpec("allow-macros", help: "Open files with macros. Macros never run"),
        OptionSpec("limit", value: "name=number", repeats: true, help: "Change a safety limit, for example maxXMLNodeCount=5000000")
    ]
}

// MARK: - The Commands

extension SwiftOfficeCLI {
    static let pictureFormats = ["svg", "png", "jpeg"]
    static let delimitedFormats = ["csv", "tsv"]
    static let exportFormats = FormatName.pdfKinds.map(\.key) + pictureFormats + ["html", "md", "txt", "json"] + delimitedFormats
    static let documentFormats = ["docx", "xlsx", "pptx", "odt", "ods", "odp"]
    static let convertFormats = documentFormats + exportFormats.filter { $0 != "json" }

    static let commands: [CLICommand] = readingCommands + writingCommands + [
        CLICommand(
            name: "completions", summary: "Write completions for your shell", arguments: "<zsh|bash|fish>",
            inputs: .one, options: [], run: runCompletions
        ),
        CLICommand(
            name: "bench", summary: "Time three fixed tasks on this computer", arguments: "", inputs: .none,
            options: [OptionSpec("iterations", short: "n", value: "number", help: "Runs of each task. Default: 3"), .json],
            run: runBench
        )
    ]

    private static let readingCommands = [
        CLICommand(
            name: "info", summary: "Show format, size, pages, title and author", arguments: "<file>",
            inputs: .one, options: [.json] + OptionSpec.opening, run: runInfo
        ),
        CLICommand(
            name: "text", summary: "Write the text of a document", arguments: "<file>", inputs: .one,
            options: [
                OptionSpec("markdown", short: "m", help: "Keep headings, lists and tables as Markdown"),
                OptionSpec("notes", short: "n", help: "Include speaker notes")
            ] + OptionSpec.opening,
            run: runText
        ),
        CLICommand(
            name: "search", summary: "List the places that contain a text", arguments: "<file> <text>", inputs: .two,
            options: [OptionSpec("case-sensitive", help: "Tell upper and lower case apart"), .json] + OptionSpec.opening,
            details: "Exit code 1 means that nothing was found.", run: runSearch
        ),
        CLICommand(
            name: "placeholders", summary: "List the {{NAMES}} that a template asks for", arguments: "<file>",
            inputs: .one, options: [.json] + OptionSpec.opening, run: runPlaceholders
        ),
        CLICommand(
            name: "validate", summary: "Look for errors that keep Office from opening a file", arguments: "<file>...",
            inputs: .oneOrMore,
            options: [OptionSpec("strict", short: "s", help: "Fail on warnings too"), .json] + OptionSpec.opening,
            details: "Exit code 1 means that a file did not pass.", run: runValidate
        ),
        CLICommand(
            name: "inspect", summary: "Show parts, signatures, encryption, macros and links as JSON", arguments: "<file>",
            inputs: .one, options: [.json] + OptionSpec.opening, run: runInspect
        ),
        CLICommand(
            name: "diff", summary: "Compare two documents", arguments: "<old> <new>", inputs: .two,
            options: [.json, OptionSpec("exit-code", help: "End with exit code 1 when the documents differ")] + OptionSpec.opening,
            run: runDiff
        )
    ]

    private static let writingCommands = [
        CLICommand(
            name: "export", summary: "Render pages or write the content in another form", arguments: "<file>", inputs: .one,
            options: [
                OptionSpec("format", short: "f", value: "format", choices: exportFormats,
                           help: "The format. Default: the extension of -o. The JSON of a document can change in minor versions"),
                .output,
                OptionSpec("page", short: "p", value: "number", help: "Only this page or sheet, counted from 1"),
                OptionSpec("scale", value: "number", help: "Size of PNG and JPEG pictures. Default: 2"),
                OptionSpec("quality", value: "number", help: "Quality of JPEG pictures from 0 to 1. Default: 0.9"),
                OptionSpec("notes", help: "Include speaker notes in Markdown and plain text"),
                OptionSpec("conformance", value: "level", choices: PDFConformance.allCases.map(\.rawValue),
                           help: "Kind of PDF. The PDF/A levels are for archives and contain all fonts. Default: standard"),
                OptionSpec("tagged", help: "Tag a PDF for screen readers. Always on with pdfa-2a"),
                OptionSpec("language", value: "tag", help: "Language of a PDF, such as en-US. Default: that of the document"),
                OptionSpec("title", value: "text", help: "Title of a PDF. Default: that of the document")
            ] + OptionSpec.delimitedText + OptionSpec.opening,
            details: """
            SVG, PNG and JPEG hold one page. For more pages, name the first file or a folder: -o deck.png writes
            deck-0001.png, deck-0002.png and so on, and -o deck writes deck/page-0001.png.
            """,
            run: runExport
        ),
        CLICommand(
            name: "convert", summary: "Convert between Word, Excel, PowerPoint, OpenDocument, CSV and PDF",
            arguments: "<file>", inputs: .one,
            options: [
                .output,
                OptionSpec(
                    "to", short: "t", value: "format", choices: convertFormats,
                    help: "The format. Default: the extension of -o"
                ),
                OptionSpec("output-password", value: "text", help: "Protect the result with this password"),
                OptionSpec("output-password-stdin", help: "Read the first line of standard input (max \(maxPasswordBytes) bytes)"),
                OptionSpec("output-password-env", value: "variable", help: "Read it from this variable, not SWIFTOFFICE_OUTPUT_PASSWORD")
            ] + OptionSpec.delimitedText + OptionSpec.opening,
            run: runConvert
        ),
        CLICommand(
            name: "replace", summary: "Fill in a template or replace text, keeping the formatting",
            arguments: "<file> [KEY=VALUE...]", inputs: .oneOrMore,
            options: [
                .output,
                OptionSpec("set", short: "s", value: "KEY=VALUE", repeats: true, help: "Replace KEY with VALUE"),
                OptionSpec("map-json", value: "json", help: "Several replacements as a JSON object"),
                OptionSpec("no-recalc", help: "Do not calculate formulas. They keep their old results until Excel opens the file")
            ] + OptionSpec.opening,
            details: keepsPassword, run: runReplace
        ),
        CLICommand(
            name: "recalc", summary: "Calculate all formulas of a workbook", arguments: "<file>", inputs: .one,
            options: [.output] + OptionSpec.opening, details: keepsPassword, run: runRecalc
        ),
        CLICommand(
            name: "sanitize", summary: "Remove metadata, comments, links, hidden content and macros", arguments: "<file>",
            inputs: .one,
            options: [
                .output,
                OptionSpec(
                    "profile", value: "profile", choices: ["standard", "strict", "maximum"],
                    help: "standard: metadata, comments and notes. strict: also links, hidden content and picture metadata. "
                        + "maximum: also macros and everything SwiftOffice cannot check. Default: standard"
                ),
                .json
            ] + OptionSpec.opening,
            details: keepsPassword + "\nWith -o - the file goes to standard output and the JSON report to standard error.", run: runSanitize
        ),
        CLICommand(
            name: "encrypt", summary: "Protect a file with a password", arguments: "<file>", inputs: .one,
            options: [.output] + OptionSpec.opening,
            details: """
            The new password comes from --password-stdin, --password-env, --password or the variable SWIFTOFFICE_PASSWORD.
            """,
            run: runEncrypt
        ),
        CLICommand(
            name: "decrypt", summary: "Remove the password of a file", arguments: "<file>", inputs: .one,
            options: [.output] + OptionSpec.opening, run: runDecrypt
        )
    ]

    private static let keepsPassword = "A file that needed a password gets the same password again. Use decrypt to remove it."

    static var globalHelp: String {
        let rows = CLICommand.table(commands.map { ($0.name, $0.summary) })
        return """
        swiftoffice \(SwiftOfficeVersion.current): read, convert, calculate and render Office files

        Usage: swiftoffice <command> [options] <file>

        Commands:
        \(rows.joined(separator: "\n"))

        Options of most commands:
        \(CLICommand.table(OptionSpec.opening.map { ($0.synopsis, $0.help) }).joined(separator: "\n"))

        Use - as a file name to read from standard input or write to standard output.
        Exit codes: 0 success, 1 failure or a negative result, 2 wrong usage.
        Run swiftoffice <command> --help for the options of a command.
        """
    }
}
