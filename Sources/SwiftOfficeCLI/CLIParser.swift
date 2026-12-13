import Foundation

struct CLIUsageError: Error, Sendable, CustomStringConvertible, LocalizedError {
    let message: String
    var description: String { message }
    var errorDescription: String? { message }
}

struct OptionSpec: Sendable {
    enum Arity: Sendable {
        case flag
        case single
        case repeating
    }

    let long: String
    let short: Character?
    let arity: Arity

    init(_ long: String, short: Character? = nil, arity: Arity = .flag) {
        self.long = long
        self.short = short
        self.arity = arity
    }
}

struct ParsedArgs: Sendable {
    let flags: Set<String>
    let values: [String: [String]]
    let positionals: [String]

    func has(_ long: String) -> Bool { flags.contains(long) }
    func value(_ long: String) -> String? { values[long]?.last }
    func allValues(_ long: String) -> [String] { values[long] ?? [] }

    func double(_ long: String) throws -> Double? {
        guard let raw = value(long) else { return nil }
        guard let parsed = Double(raw), parsed.isFinite else {
            throw CLIUsageError(message: "Invalid numeric value '\(raw)' for --\(long)")
        }
        return parsed
    }

    func int(_ long: String) throws -> Int? {
        guard let raw = value(long) else { return nil }
        guard let parsed = Int(raw) else {
            throw CLIUsageError(message: "Invalid integer value '\(raw)' for --\(long)")
        }
        return parsed
    }
}

enum CLIParser {
    static func parse(_ args: ArraySlice<String>, specs: [OptionSpec]) throws -> ParsedArgs {
        let byLong = Dictionary(uniqueKeysWithValues: specs.map { ($0.long, $0) })
        let byShort = Dictionary(uniqueKeysWithValues: specs.compactMap { s in s.short.map { ($0, s) } })

        var flags: Set<String> = []
        var values: [String: [String]] = [:]
        var positionals: [String] = []
        var index = args.startIndex
        var passthrough = false

        func record(_ spec: OptionSpec, value: String) throws {
            if spec.arity == .single, values[spec.long] != nil {
                throw CLIUsageError(message: "Option --\(spec.long) cannot be specified more than once")
            }
            values[spec.long, default: []].append(value)
        }

        while index < args.endIndex {
            let token = args[index]
            index = args.index(after: index)

            if passthrough {
                positionals.append(token)
                continue
            }
            if token == "--" {
                passthrough = true
                continue
            }
            if token == "-h" || token == "--help" {
                flags.insert("help")
                continue
            }
            if token.hasPrefix("--") {
                let body = token.dropFirst(2)
                let parts = body.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let name = String(parts[0])
                guard let spec = byLong[name] else {
                    throw CLIUsageError(message: "Unknown option '--\(name)'")
                }
                if spec.arity == .flag {
                    if parts.count > 1 {
                        throw CLIUsageError(message: "Option '--\(name)' does not take a value")
                    }
                    flags.insert(spec.long)
                } else if parts.count > 1 {
                    try record(spec, value: String(parts[1]))
                } else {
                    guard index < args.endIndex else {
                        throw CLIUsageError(message: "Missing value for '--\(name)'")
                    }
                    try record(spec, value: args[index])
                    index = args.index(after: index)
                }
                continue
            }
            if token.hasPrefix("-") && token.count > 1 {
                let chars = Array(token.dropFirst())
                var cIdx = 0
                while cIdx < chars.count {
                    let ch = chars[cIdx]
                    guard let spec = byShort[ch] else {
                        throw CLIUsageError(message: "Unknown short option '-\(ch)'")
                    }
                    if spec.arity == .flag {
                        flags.insert(spec.long)
                        cIdx += 1
                    } else {
                        let rest = String(chars[(cIdx + 1)...])
                        if !rest.isEmpty {
                            try record(spec, value: rest)
                        } else {
                            guard index < args.endIndex else {
                                throw CLIUsageError(message: "Missing value for '-\(ch)'")
                            }
                            try record(spec, value: args[index])
                            index = args.index(after: index)
                        }
                        break
                    }
                }
                continue
            }
            positionals.append(token)
        }

        return ParsedArgs(flags: flags, values: values, positionals: positionals)
    }
}
