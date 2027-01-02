import Foundation
import SwiftOffice

// MARK: - Commands that Only Read

extension SwiftOfficeCLI {
    struct InfoPayload: Encodable {
        var path: String
        var byteSize: Int
        var summary: DocumentSummary
        /// `nil` when the pages could not be laid out.
        var pageCount: Int?
        var properties: DocumentProperties

        private enum CodingKeys: CodingKey { case path, byteSize, summary, pageCount, properties }

        func encode(to encoder: Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(path, forKey: .path)
            try fields.encode(byteSize, forKey: .byteSize)
            try fields.encode(summary, forKey: .summary)
            try fields.encode(pageCount, forKey: .pageCount)
            try fields.encode(properties, forKey: .properties)
        }
    }

    static func runInfo(_ parsed: ParsedArgs) throws -> Int32 {
        let path = parsed.positionals[0]
        let opened = try open(parsed)
        let summary = opened.document.summary()
        var pageCount: Int?
        do {
            pageCount = try opened.document.pageCount()
        } catch {
            writeStderr("warning: The pages could not be counted: \(message(for: error))\n")
        }

        if parsed.has("json") {
            try printJSON(InfoPayload(
                path: path == "-" ? "<stdin>" : URL(fileURLWithPath: path).path, byteSize: opened.byteCount,
                summary: summary, pageCount: pageCount, properties: opened.document.properties
            ))
            return 0
        }
        let unit = switch summary.format {
        case .word: "section"
        case .spreadsheet: "sheet"
        case .presentation: "slide"
        }
        func counted(_ count: Int, _ noun: String) -> String { "\(count) \(noun)\(count == 1 ? "" : "s")" }
        let contents = [
            counted(summary.unitCount, unit), pageCount.map { counted($0, "page") } ?? "unknown number of pages",
            counted(summary.tableCount, "table"), counted(summary.formulaCount, "formula")
        ]
        writeStdoutLine("Format:   \(summary.variant.rawValue)")
        writeStdoutLine("Size:     \(counted(opened.byteCount, "byte"))")
        writeStdoutLine("Contents: \(contents.joined(separator: ", "))")
        if let title = summary.title, !title.isEmpty { writeStdoutLine("Title:    \(title)") }
        if let author = summary.author, !author.isEmpty { writeStdoutLine("Author:   \(author)") }
        return 0
    }

    static func runText(_ parsed: ParsedArgs) throws -> Int32 {
        let document = try open(parsed).document
        let includeNotes = parsed.has("notes")
        writeStdoutLine(
            parsed.has("markdown")
                ? document.markdown(includesSpeakerNotes: includeNotes)
                : document.plainText(options: includeNotes ? .everything : PlainTextOptions())
        )
        return 0
    }

    static func runSearch(_ parsed: ParsedArgs) throws -> Int32 {
        let query = parsed.positionals[1]
        guard !query.isEmpty else { throw CLIUsageError(message: "The text to search for is empty") }
        let document = try open(parsed).document
        let matches = document.search(query, caseSensitive: parsed.has("case-sensitive"))
        if parsed.has("json") {
            try printJSON(matches)
        } else {
            var last = ""
            for line in matches.map({ "\($0.place): \($0.text)" }) where line != last {
                writeStdoutLine(line)
                last = line
            }
        }
        return matches.isEmpty ? 1 : 0
    }

    static func runPlaceholders(_ parsed: ParsedArgs) throws -> Int32 {
        let names = try open(parsed).document.placeholders()
        if parsed.has("json") {
            try printJSON(names)
        } else {
            for name in names { writeStdoutLine(name) }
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

    static func runValidate(_ parsed: ParsedArgs) throws -> Int32 {
        let strict = parsed.has("strict")
        let input = try Input(parsed)
        let payloads = try parsed.positionals.map { file in
            var issues: [ValidationIssue]
            do {
                issues = try input.open(file).document.validate(limits: input.limits).issues
            } catch where parsed.positionals.count > 1 {
                issues = [ValidationIssue(severity: .error, code: "UNREADABLE_FILE", location: nil, message: message(for: error))]
            }
            let warnings = issues.filter { $0.severity == .warning }.count
            let errors = issues.filter { $0.severity == .error }.count
            return FileValidationPayload(
                path: file, valid: errors == 0 && (!strict || warnings == 0), errorCount: errors, warningCount: warnings,
                issues: issues
            )
        }
        if parsed.has("json") {
            try printJSON(payloads)
        } else {
            for item in payloads {
                let badge = item.valid ? "PASS" : "FAIL"
                writeStdoutLine("[\(badge)] \(item.path) (\(item.errorCount) errors, \(item.warningCount) warnings)")
                for issue in item.issues { writeStdoutLine("  \(issue.description)") }
            }
        }
        return payloads.allSatisfy(\.valid) ? 0 : 1
    }

    static func runInspect(_ parsed: ParsedArgs) throws -> Int32 {
        let input = try Input(parsed)
        let bytes = try readInputBytes(parsed.positionals[0], limits: input.limits)
        try printJSON(try OfficeDocument.inspect(data: bytes, password: input.password, limits: input.limits))
        return 0
    }

    static func runDiff(_ parsed: ParsedArgs) throws -> Int32 {
        guard parsed.positionals != ["-", "-"] else {
            throw CLIUsageError(message: "Only one of the two documents can come from standard input")
        }
        let input = try Input(parsed)
        let old = try input.open(parsed.positionals[0]).document
        let new = try input.open(parsed.positionals[1]).document
        let diff = old.diff(against: new)
        if parsed.has("json") {
            try printJSON(diff)
        } else if diff.isIdentical {
            writeStdoutLine("Identical")
        } else {
            for entry in diff.entries {
                writeStdoutLine("[\(entry.kind.rawValue.uppercased())] \(entry.path): "
                    + "\(entry.before ?? "<none>") -> \(entry.after ?? "<none>")")
            }
        }
        return (parsed.has("exit-code") && !diff.isIdentical) ? 1 : 0
    }
}
