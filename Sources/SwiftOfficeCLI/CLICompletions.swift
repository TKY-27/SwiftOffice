import Foundation

// MARK: - Shell Completion Scripts (zsh, bash, fish)

extension SwiftOfficeCLI {
    static func runCompletions(_ args: ArraySlice<String>) throws -> Int32 {
        let parsed = try CLIParser.parse(args, specs: [])
        if parsed.has("help") {
            writeStdoutLine("Usage: swiftoffice completions <zsh|bash|fish>")
            return 0
        }
        guard parsed.positionals.count == 1, let shell = parsed.positionals.first?.lowercased() else {
            throw CLIUsageError(message: "Usage: swiftoffice completions <zsh|bash|fish>")
        }
        switch shell {
        case "zsh":
            writeStdoutLine(zshCompletionScript)
        case "bash":
            writeStdoutLine(bashCompletionScript)
        case "fish":
            writeStdoutLine(fishCompletionScript)
        default:
            throw CLIUsageError(message: "Unsupported shell '\(shell)' (expected zsh, bash, or fish)")
        }
        return 0
    }

    private static let zshCompletionScript = #"""
    #compdef swiftoffice

    _swiftoffice() {
      local -a subcmds=(
        'info:Inspect format, metadata, structure, and page count'
        'validate:Run structural, security, formula, and accessibility checks'
        'export:Render or export to PDF, SVG, PNG, JPEG, HTML, Markdown, JSON, CSV, or TSV'
        'convert:Convert between OOXML, legacy binary, OpenDocument, PDF, and delimited formats'
        'encrypt:Encrypt an Office document with MS-OFFCRYPTO Agile AES-256-CBC/SHA-512'
        'decrypt:Decrypt a password-protected Office document'
        'diff:Compute a Myers LCS structural diff between two documents'
        'sanitize:Perform Content Disarm & Reconstruction (CDR)'
        'inspect:Forensic package and XML-DSig signature inspection'
        'recalc:Evaluate all formulas and dynamic arrays in a workbook'
        'replace:Substitute placeholder tokens while preserving document formatting'
        'text:Extract UTF-8 plain text or GitHub-flavored Markdown'
        'completions:Generate shell completion scripts'
        'bench:Run reproducible throughput benchmarks'
      )

      local -a common_sec=(
        '--password[Password for encrypted document]:password:'
        '--password-stdin[Read password from standard input]'
        '--password-env[Read password from environment variable]:var:'
        '--allow-macros[Permit macro-enabled and template variants]'
        '(-h --help)'{-h,--help}'[Show help]'
      )

      _arguments -C \
        '(-h --help)'{-h,--help}'[Show global help]' \
        '(-V --version)'{-V,--version}'[Show version]' \
        '1:subcommand:->subcmd' \
        '*::arg:->args'

      case "$state" in
        subcmd)
          _describe -t commands 'swiftoffice subcommand' subcmds
          ;;
        args)
          case "$words[1]" in
            info)
              _arguments "${common_sec[@]}" '(-j --json)'{-j,--json}'[Output JSON]' '1:file:_files'
              ;;
            validate)
              _arguments "${common_sec[@]}" '(-s --strict)'{-s,--strict}'[Fail on warnings]' \
                '(-j --json)'{-j,--json}'[Output JSON]' '*:file:_files'
              ;;
            export)
              _arguments "${common_sec[@]}" \
                '(-f --format)'{-f,--format}'[Target format]:format:(pdf svg png jpeg html md txt json csv tsv)' \
                '(-o --output)'{-o,--output}'[Output file]:file:_files' \
                '(-p --page)'{-p,--page}'[1-based page or sheet index]:page:' \
                '--scale[Raster scale factor]:scale:' \
                '--quality[JPEG quality 0.0..1.0]:quality:' \
                '--notes[Include speaker notes]' \
                '1:file:_files'
              ;;
            convert)
              _arguments "${common_sec[@]}" \
                '(-o --output)'{-o,--output}'[Output file]:file:_files' \
                '(-t --to)'{-t,--to}'[Target format]:format:(docx xlsx pptx odt ods odp pdf svg png jpeg html md txt csv tsv)' \
                '--output-password[Encrypt output]:password:' \
                '--output-password-stdin[Read output password from stdin]' \
                '--output-password-env[Read output password from env var]:var:' \
                '1:file:_files'
              ;;
            encrypt|decrypt)
              _arguments "${common_sec[@]}" '(-o --output)'{-o,--output}'[Output file]:file:_files' '1:file:_files'
              ;;
            diff)
              _arguments "${common_sec[@]}" '(-j --json)'{-j,--json}'[Output JSON]' \
                '--exit-code[Exit 1 when documents differ]' '1:left:_files' '2:right:_files'
              ;;
            sanitize)
              _arguments "${common_sec[@]}" \
                '--profile[CDR profile]:profile:(standard strict government)' \
                '(-j --json)'{-j,--json}'[Output JSON report]' \
                '(-o --output)'{-o,--output}'[Output file]:file:_files' \
                '1:file:_files'
              ;;
            inspect)
              _arguments "${common_sec[@]}" '(-j --json)'{-j,--json}'[Output JSON]' '1:file:_files'
              ;;
            recalc)
              _arguments "${common_sec[@]}" '(-o --output)'{-o,--output}'[Output workbook]:file:_files' '1:file:_files'
              ;;
            replace)
              _arguments "${common_sec[@]}" \
                '(-o --output)'{-o,--output}'[Output file]:file:_files' \
                '*'{-s,--set}'[Key=Value pair]:pair:' \
                '--map-json[JSON object mapping keys to values]:json:' \
                '--replacements-json[JSON object mapping keys to values]:json:' \
                '1:file:_files'
              ;;
            text)
              _arguments "${common_sec[@]}" '(-m --markdown)'{-m,--markdown}'[Emit Markdown]' \
                '(-n --notes)'{-n,--notes}'[Include speaker notes]' '1:file:_files'
              ;;
            completions)
              _arguments '(-h --help)'{-h,--help}'[Show help]' '1:shell:(zsh bash fish)'
              ;;
            bench)
              _arguments '(-h --help)'{-h,--help}'[Show help]' \
                '(-n --iterations)'{-n,--iterations}'[Iterations per benchmark]:count:' \
                '(-j --json)'{-j,--json}'[Output JSON]'
              ;;
          esac
          ;;
      esac
    }

    _swiftoffice "$@"
    """#

    private static let bashCompletionScript = #"""
    _swiftoffice() {
      local cur prev subcmd i
      COMPREPLY=()
      cur="${COMP_WORDS[COMP_CWORD]}"
      prev="${COMP_WORDS[COMP_CWORD-1]}"
      subcmd=""

      for (( i=1; i < COMP_CWORD; i++ )); do
        case "${COMP_WORDS[i]}" in
          -*) ;;
          *) subcmd="${COMP_WORDS[i]}"; break ;;
        esac
      done

      local subcmds="info validate export convert encrypt decrypt diff sanitize inspect recalc replace text completions bench"
      local common_sec="--password --password-stdin --password-env --allow-macros -h --help"

      if [[ -z "$subcmd" ]]; then
        if [[ "$cur" == -* ]]; then
          COMPREPLY=( $(compgen -W "-h --help -V --version" -- "$cur") )
        else
          COMPREPLY=( $(compgen -W "$subcmds" -- "$cur") )
        fi
        return 0
      fi

      case "$prev" in
        -f|--format)
          COMPREPLY=( $(compgen -W "pdf svg png jpeg html md txt json csv tsv" -- "$cur") )
          return 0
          ;;
        -t|--to)
          COMPREPLY=( $(compgen -W "docx xlsx pptx odt ods odp pdf svg png jpeg html md txt csv tsv" -- "$cur") )
          return 0
          ;;
        --profile)
          COMPREPLY=( $(compgen -W "standard strict government" -- "$cur") )
          return 0
          ;;
        -o|--output)
          COMPREPLY=( $(compgen -f -- "$cur") )
          return 0
          ;;
        --password|--password-env|--output-password|--output-password-env)
          return 0
          ;;
        -p|--page|--scale|--quality|-s|--set|--map-json|--replacements-json|-n|--iterations)
          return 0
          ;;
      esac

      if [[ "$subcmd" == "completions" ]]; then
        COMPREPLY=( $(compgen -W "zsh bash fish -h --help" -- "$cur") )
        return 0
      fi

      if [[ "$cur" == -* ]]; then
        local flags="$common_sec"
        case "$subcmd" in
          info) flags="$common_sec -j --json" ;;
          validate) flags="$common_sec -s --strict -j --json" ;;
          export) flags="$common_sec -f --format -o --output -p --page --scale --quality --notes" ;;
          convert) flags="$common_sec -o --output -t --to --output-password --output-password-stdin --output-password-env" ;;
          encrypt|decrypt|recalc) flags="$common_sec -o --output" ;;
          diff) flags="$common_sec -j --json --exit-code" ;;
          sanitize) flags="$common_sec --profile -j --json -o --output" ;;
          inspect) flags="$common_sec -j --json" ;;
          replace) flags="$common_sec -o --output -s --set --map-json --replacements-json" ;;
          text) flags="$common_sec -m --markdown -n --notes" ;;
          bench) flags="-h --help -n --iterations -j --json" ;;
        esac
        COMPREPLY=( $(compgen -W "$flags" -- "$cur") )
        return 0
      fi

      COMPREPLY=( $(compgen -f -- "$cur") )
      return 0
    }
    complete -o default -F _swiftoffice swiftoffice
    """#

    private static let fishCompletionScript = #"""
    complete -c swiftoffice -s h -l help -d 'Show help'
    complete -c swiftoffice -n '__fish_use_subcommand' -s V -l version -d 'Show version'

    complete -c swiftoffice -n '__fish_use_subcommand' -f -a info -d 'Inspect format, metadata, structure, and page count'
    complete -c swiftoffice -n '__fish_use_subcommand' -f -a validate -d 'Run structural, security, formula, and accessibility checks'
    complete -c swiftoffice -n '__fish_use_subcommand' -f -a export -d 'Render or export document'
    complete -c swiftoffice -n '__fish_use_subcommand' -f -a convert -d 'Convert between Office and interchange formats'
    complete -c swiftoffice -n '__fish_use_subcommand' -f -a encrypt -d 'Encrypt an Office document'
    complete -c swiftoffice -n '__fish_use_subcommand' -f -a decrypt -d 'Decrypt an Office document'
    complete -c swiftoffice -n '__fish_use_subcommand' -f -a diff -d 'Compute a Myers LCS structural diff'
    complete -c swiftoffice -n '__fish_use_subcommand' -f -a sanitize -d 'Perform Content Disarm & Reconstruction (CDR)'
    complete -c swiftoffice -n '__fish_use_subcommand' -f -a inspect -d 'Forensic package and XML-DSig inspection'
    complete -c swiftoffice -n '__fish_use_subcommand' -f -a recalc -d 'Evaluate workbook formulas and dynamic arrays'
    complete -c swiftoffice -n '__fish_use_subcommand' -f -a replace -d 'Substitute placeholder tokens'
    complete -c swiftoffice -n '__fish_use_subcommand' -f -a text -d 'Extract UTF-8 plain text or Markdown'
    complete -c swiftoffice -n '__fish_use_subcommand' -f -a completions -d 'Generate shell completion scripts'
    complete -c swiftoffice -n '__fish_use_subcommand' -f -a bench -d 'Run throughput benchmarks'

    set -l __so_sec_cmds info validate export convert encrypt decrypt diff sanitize inspect recalc replace text
    complete -c swiftoffice -n "__fish_seen_subcommand_from $__so_sec_cmds" -l password -r -d 'Password for encrypted document'
    complete -c swiftoffice -n "__fish_seen_subcommand_from $__so_sec_cmds" -l password-stdin -d 'Read password from stdin'
    complete -c swiftoffice -n "__fish_seen_subcommand_from $__so_sec_cmds" -l password-env -r -d 'Password env var name'
    complete -c swiftoffice -n "__fish_seen_subcommand_from $__so_sec_cmds" -l allow-macros -d 'Permit macro and template variants'

    set -l __so_out_cmds export convert encrypt decrypt sanitize recalc replace
    set -l __so_exp_fmts 'pdf svg png jpeg html md txt json csv tsv'
    set -l __so_conv_fmts 'docx xlsx pptx odt ods odp pdf svg png jpeg html md txt csv tsv'
    complete -c swiftoffice -n '__fish_seen_subcommand_from info validate diff sanitize inspect bench' -s j -l json -d 'Output JSON'
    complete -c swiftoffice -n '__fish_seen_subcommand_from validate' -s s -l strict -d 'Fail on warnings'
    complete -c swiftoffice -n "__fish_seen_subcommand_from $__so_out_cmds" -s o -l output -r -F -d 'Output file'
    complete -c swiftoffice -n '__fish_seen_subcommand_from export' -s f -l format -x -a "$__so_exp_fmts" -d 'Export format'
    complete -c swiftoffice -n '__fish_seen_subcommand_from export' -s p -l page -r -d '1-based page or sheet index'
    complete -c swiftoffice -n '__fish_seen_subcommand_from export' -l scale -r -d 'Raster scale factor'
    complete -c swiftoffice -n '__fish_seen_subcommand_from export' -l quality -r -d 'JPEG quality (0.0..1.0)'
    complete -c swiftoffice -n '__fish_seen_subcommand_from export' -l notes -d 'Include speaker notes'
    complete -c swiftoffice -n '__fish_seen_subcommand_from convert' -s t -l to -x -a "$__so_conv_fmts" -d 'Target format'
    complete -c swiftoffice -n '__fish_seen_subcommand_from convert' -l output-password -r -d 'Encrypt output document'
    complete -c swiftoffice -n '__fish_seen_subcommand_from convert' -l output-password-stdin -d 'Read output password from stdin'
    complete -c swiftoffice -n '__fish_seen_subcommand_from convert' -l output-password-env -r -d 'Output password env var'
    complete -c swiftoffice -n '__fish_seen_subcommand_from diff' -l exit-code -d 'Exit 1 when documents differ'
    complete -c swiftoffice -n '__fish_seen_subcommand_from sanitize' -l profile -x -a 'standard strict government' -d 'CDR profile'
    complete -c swiftoffice -n '__fish_seen_subcommand_from replace' -s s -l set -r -d 'KEY=VALUE replacement'
    complete -c swiftoffice -n '__fish_seen_subcommand_from replace' -l map-json -r -d 'JSON object of replacements'
    complete -c swiftoffice -n '__fish_seen_subcommand_from replace' -l replacements-json -r -d 'JSON object of replacements'
    complete -c swiftoffice -n '__fish_seen_subcommand_from text' -s m -l markdown -d 'Emit Markdown'
    complete -c swiftoffice -n '__fish_seen_subcommand_from text' -s n -l notes -d 'Include speaker notes'
    complete -c swiftoffice -n '__fish_seen_subcommand_from completions' -f -a 'zsh bash fish' -d 'Target shell'
    complete -c swiftoffice -n '__fish_seen_subcommand_from bench' -s n -l iterations -r -d 'Iterations per benchmark'
    """#
}
