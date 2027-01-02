import Foundation
import SwiftOffice
import SwiftOfficeCore

/// CLI implementation, kept in a library so the test target can link it: SwiftPM 6.0 cannot rename an
/// executable's `main` on Windows, so linking `@main` code into a test bundle there fails with duplicate `main`.
package enum SwiftOfficeCLI {
    package nonisolated(unsafe) static var stdinProvider: (() -> Data)?
    package nonisolated(unsafe) static var stdoutSink: ((Data) -> Void)?

    package static func main() {
        let rawArgs = Array(CommandLine.arguments.dropFirst())
        do {
            let code = try run(rawArgs)
            if code != 0 { Foundation.exit(code) }
        } catch let usage as CLIUsageError {
            writeStderr("error: \(usage.message)\nRun 'swiftoffice --help' for usage.\n")
            Foundation.exit(2)
        } catch {
            writeStderr("error: \(message(for: error))\n")
            Foundation.exit(1)
        }
    }

    static func message(for error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }

    static let maxPasswordBytes = 4_096

    private static func readStandardInput(maxBytes: Int, passwordFlag: String? = nil) throws -> Data {
        let provider = stdinProvider
        var data = Data()
        while true {
            let remaining = maxBytes - data.count
            // Linux FileHandle can wait for the full count even after a password newline.
            let count = passwordFlag == nil ? min(remaining, 65_535) + 1 : 1
            let chunk = try provider?() ?? FileHandle.standardInput.read(upToCount: count) ?? Data()
            if chunk.isEmpty { break }
            let end = passwordFlag == nil ? nil : chunk.firstIndex { $0 == 10 || $0 == 13 }
            let bytes = chunk[..<(end ?? chunk.endIndex)]
            guard bytes.count <= remaining else {
                if let passwordFlag {
                    throw CLIUsageError(message: "\(passwordFlag) password exceeds \(maxBytes) bytes")
                }
                throw OfficeError.limitExceeded("Standard input exceeds maximum archive size")
            }
            data.append(bytes)
            if end != nil || provider != nil { break }
        }
        return data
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
        guard let name = args.first else {
            writeStderr(globalHelp + "\n")
            return 2
        }
        switch name {
        case "-h", "--help", "help":
            guard args.count > 1, let command = commands.first(where: { $0.name == args[1] }) else {
                writeStdoutLine(globalHelp)
                return 0
            }
            writeStdoutLine(command.help)
            return 0
        case "-V", "--version", "version":
            writeStdoutLine("swiftoffice \(SwiftOfficeVersion.current)")
            return 0
        default:
            guard let command = commands.first(where: { $0.name == name }) else {
                throw CLIUsageError(message: "Unknown command '\(name)'")
            }
            let parsed = try CLIParser.parse(args.dropFirst(), specs: command.options)
            if parsed.has("help") {
                writeStdoutLine(command.help)
                return 0
            }
            try command.checkInputs(parsed.positionals.count)
            return try command.run(parsed)
        }
    }

    // MARK: - Passwords, Limits, Input and Output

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
        let stdinBytes = try readStandardInput(maxBytes: maxPasswordBytes, passwordFlag: flagName)
        guard let firstLine = String(data: stdinBytes, encoding: .utf8) else {
            throw CLIUsageError(message: "\(flagName) requires a valid UTF-8 password on standard input")
        }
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

    /// The safety limits with every `--limit name=number` applied.
    static func resolveLimits(_ parsed: ParsedArgs) throws -> SecurityLimits {
        let requested = parsed.allValues("limit")
        guard !requested.isEmpty else { return .standard }
        var values = try JSONDecoder().decode([String: Int].self, from: JSONEncoder().encode(SecurityLimits.standard))
        for item in requested {
            let parts = item.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, let number = Int(parts[1]), number >= 0, values[parts[0]] != nil else {
                let names = values.keys.sorted().joined(separator: ", ")
                throw CLIUsageError(message: "Invalid limit '\(item)'. Write name=number with one of these names: \(names)")
            }
            values[parts[0]] = number
        }
        return try JSONDecoder().decode(SecurityLimits.self, from: JSONEncoder().encode(values))
    }

    static func readInputBytes(_ path: String, limits: SecurityLimits) throws -> Data {
        guard path == "-" else { return try limits.readLocalFile(URL(fileURLWithPath: path)) }
        return try readStandardInput(maxBytes: limits.maxArchiveSize)
    }

    struct OpenedDocument {
        var document: OfficeDocument
        var byteCount: Int
        /// The password that the file needed. Commands that change a file protect the result with it again.
        var password: String?
    }

    /// How to open the files of a command. Standard input can hold the password only once, so it is read only here.
    struct Input {
        let password: String?
        let limits: SecurityLimits
        let allowMacros: Bool
        /// Stands for standard input, because the content of CSV does not tell its format.
        let standardInput: URL?

        init(_ parsed: ParsedArgs, files: [String]? = nil) throws {
            password = try resolvePassword(parsed, inputPaths: files ?? parsed.positionals)
            limits = try resolveLimits(parsed)
            allowMacros = parsed.has("allow-macros")
            standardInput = try parsed.value("input-format").map { format in
                guard delimitedFormats.contains(format.lowercased()) else {
                    throw CLIUsageError(message: "Unknown format '\(format)' for --input-format. Use csv or tsv")
                }
                return URL(fileURLWithPath: "input.\(format)")
            }
        }

        func open(_ path: String, allowMacros override: Bool = false, csv: TextFileOptions? = nil) throws -> OpenedDocument {
            let bytes = try readInputBytes(path, limits: limits)
            let document = try OfficeDocument(
                data: bytes, sourceURL: path == "-" ? standardInput : URL(fileURLWithPath: path), password: password, limits: limits,
                allowMacros: allowMacros || override, csv: csv
            )
            // Office files use compound files for encryption; OpenDocument packages are ZIP archives.
            var isProtected = false
            if password != nil, CFBContainer.hasCFBSignature(bytes) || bytes.starts(with: [0x50, 0x4B, 0x03, 0x04]) {
                let report = try OfficeDocument.inspect(data: bytes, password: nil, limits: limits)
                isProtected = report.isEncryptedOOXML || report.encryptionMetadata != nil
            }
            return OpenedDocument(document: document, byteCount: bytes.count, password: isProtected ? password : nil)
        }

        func requiredPassword() throws -> String {
            guard let password, !password.isEmpty else {
                throw CLIUsageError(message: "Give the password with --password-stdin, --password-env or the variable SWIFTOFFICE_PASSWORD")
            }
            return password
        }
    }

    /// Opens the first file of a command.
    static func open(_ parsed: ParsedArgs, csv: TextFileOptions? = nil) throws -> OpenedDocument {
        try Input(parsed, files: [parsed.positionals[0]]).open(parsed.positionals[0], csv: csv)
    }

    static func requiredOutput(_ parsed: ParsedArgs) throws -> String {
        guard let path = parsed.value("output") else {
            throw CLIUsageError(message: "Name the result with -o <file>, or -o - for standard output")
        }
        return path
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
