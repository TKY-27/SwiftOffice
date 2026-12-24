import Foundation

// MARK: - Shell Completions

/// The scripts are written from `SwiftOfficeCLI.commands`, so a new command or option needs no change here.
extension SwiftOfficeCLI {
    private static let shells = ["zsh", "bash", "fish"]

    static func runCompletions(_ parsed: ParsedArgs) throws -> Int32 {
        switch parsed.positionals[0].lowercased() {
        case "zsh": writeStdoutLine(zshCompletions)
        case "bash": writeStdoutLine(bashCompletions)
        case "fish": writeStdoutLine(fishCompletions)
        default: throw CLIUsageError(message: "Unsupported shell. Use one of: \(shells.joined(separator: ", "))")
        }
        return 0
    }

    private static func options(of command: CLICommand) -> [OptionSpec] { command.options + [CLICommand.helpOption] }

    /// Text inside a single-quoted zsh or fish string.
    private static func quoted(_ text: String, escaping special: String) -> String {
        text.reduce(into: "") { result, character in
            if character == "'", !special.contains("'") { return result.append("'\\''") }
            if special.contains(character) { result.append("\\") }
            result.append(character)
        }
    }

    // MARK: Zsh

    private static var zshCompletions: String {
        let names = commands.map { "    '\($0.name):\(quoted($0.summary, escaping: ":"))'" }
        let cases = commands.map { command in
            let lines = options(of: command).map { "        \(zshSpec($0))" } + ["        '*:argument:\(zshArguments(of: command))'"]
            return "      \(command.name))\n        _arguments -s \\\n" + lines.joined(separator: " \\\n") + "\n        ;;"
        }
        return """
        #compdef swiftoffice

        _swiftoffice() {
          local -a commands=(
        \(names.joined(separator: "\n"))
          )
          _arguments -C '(-h --help)'{-h,--help}'[Show help]' '(-V --version)'{-V,--version}'[Show the version]' \\
            '1:command:->command' '*::argument:->argument'
          case "$state" in
            command) _describe -t commands 'swiftoffice command' commands ;;
            argument)
              case "$words[1]" in
        \(cases.joined(separator: "\n"))
              esac
              ;;
          esac
        }

        _swiftoffice "$@"
        """
    }

    private static func zshArguments(of command: CLICommand) -> String {
        command.name == "completions" ? "(\(shells.joined(separator: " ")))" : "_files"
    }

    private static func zshSpec(_ option: OptionSpec) -> String {
        var tail = "[" + quoted(option.help, escaping: "[]:") + "]"
        if let value = option.value {
            tail += ":\(value):" + (value == "file" ? "_files" : option.choices.isEmpty ? "" : "(\(option.choices.joined(separator: " ")))")
        }
        guard let short = option.short else {
            return "'\(option.repeats ? "*" : "")--\(option.long)\(tail)'"
        }
        let exclusion = option.repeats ? "'*'" : "'(-\(short) --\(option.long))'"
        return "\(exclusion){-\(short),--\(option.long)}'\(tail)'"
    }

    // MARK: Bash

    private static var bashCompletions: String {
        let valued = commands.flatMap(\.options).filter { $0.value != nil && $0.value != "file" }
        var seen = Set<String>()
        let choices = valued.filter { !$0.choices.isEmpty && seen.insert($0.long).inserted }.map {
            "    \(bashNames($0, "|"))) COMPREPLY=( $(compgen -W \"\($0.choices.joined(separator: " "))\" -- \"$cur\") ); return ;;"
        }
        var free = Set<String>()
        let names = valued.filter { $0.choices.isEmpty && free.insert($0.long).inserted }.map { bashNames($0, "|") }
        let flags = commands.map { command in
            "      \(command.name)) flags=\"\(options(of: command).map { bashNames($0, " ") }.joined(separator: " "))\" ;;"
        }
        return """
        _swiftoffice() {
          local cur="${COMP_WORDS[COMP_CWORD]}" prev="${COMP_WORDS[COMP_CWORD-1]}" command="" flags="" i
          COMPREPLY=()
          for (( i=1; i < COMP_CWORD; i++ )); do
            case "${COMP_WORDS[i]}" in
              -*) ;;
              *) command="${COMP_WORDS[i]}"; break ;;
            esac
          done
          if [[ -z "$command" ]]; then
            COMPREPLY=( $(compgen -W "\(commands.map(\.name).joined(separator: " ")) --help --version" -- "$cur") )
            return
          fi
          case "$prev" in
        \(choices.joined(separator: "\n"))
            \(names.joined(separator: "|"))) return ;;
          esac
          if [[ "$command" == completions && "$cur" != -* ]]; then
            COMPREPLY=( $(compgen -W "\(shells.joined(separator: " "))" -- "$cur") )
          elif [[ "$cur" == -* ]]; then
            case "$command" in
        \(flags.joined(separator: "\n"))
            esac
            COMPREPLY=( $(compgen -W "$flags" -- "$cur") )
          fi
        }
        complete -o default -F _swiftoffice swiftoffice
        """
    }

    private static func bashNames(_ option: OptionSpec, _ separator: String) -> String {
        (option.short.map { "-\($0)\(separator)" } ?? "") + "--\(option.long)"
    }

    // MARK: Fish

    private static var fishCompletions: String {
        var lines = ["complete -c swiftoffice -n __fish_use_subcommand -s V -l version -d 'Show the version'"]
        lines += commands.map {
            "complete -c swiftoffice -n __fish_use_subcommand -f -a \($0.name) -d '\(quoted($0.summary, escaping: "'\\"))'"
        }
        for command in commands {
            let condition = "complete -c swiftoffice -n '__fish_seen_subcommand_from \(command.name)'"
            if command.name == "completions" { lines.append("\(condition) -f -a '\(shells.joined(separator: " "))'") }
            lines += options(of: command).map { option in
                let short = option.short.map { " -s \($0)" } ?? ""
                let value = option.value == nil ? "" : option.choices.isEmpty ? " -r" : " -x -a '\(option.choices.joined(separator: " "))'"
                return "\(condition)\(short) -l \(option.long)\(value) -d '\(quoted(option.help, escaping: "'\\"))'"
            }
        }
        return lines.joined(separator: "\n")
    }
}
