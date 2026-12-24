import Foundation

// MARK: - Recursive-Descent LaTeX -> OMML Parser

package enum OMMLLaTeXParser {
    static let maxRecursionDepth = 128

    static let symbolCommands: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ",
        "epsilon": "ϵ", "varepsilon": "ε", "zeta": "ζ", "eta": "η",
        "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ",
        "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ",
        "pi": "π", "varpi": "ϖ", "rho": "ρ", "varrho": "ϱ",
        "sigma": "σ", "varsigma": "ς", "tau": "τ", "upsilon": "υ",
        "phi": "ϕ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ",
        "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ",
        "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "pm": "±", "mp": "∓", "times": "×", "div": "÷", "cdot": "·",
        "ast": "∗", "star": "⋆", "circ": "∘", "bullet": "•",
        "oplus": "⊕", "ominus": "⊖", "otimes": "⊗", "odot": "⊙",
        "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥",
        "neq": "≠", "ne": "≠", "approx": "≈", "equiv": "≡",
        "sim": "∼", "simeq": "≃", "cong": "≅", "propto": "∝",
        "ll": "≪", "gg": "≫", "infty": "∞", "partial": "∂", "nabla": "∇",
        "forall": "∀", "exists": "∃", "nexists": "∄", "emptyset": "∅", "varnothing": "∅",
        "in": "∈", "notin": "∉", "ni": "∋",
        "subset": "⊂", "subseteq": "⊆", "supset": "⊃", "supseteq": "⊇",
        "cup": "∪", "cap": "∩", "setminus": "∖",
        "to": "→", "rightarrow": "→", "gets": "←", "leftarrow": "←",
        "Rightarrow": "⇒", "implies": "⇒", "Leftarrow": "⇐",
        "leftrightarrow": "↔", "Leftrightarrow": "⇔", "iff": "⇔",
        "mapsto": "↦", "uparrow": "↑", "downarrow": "↓",
        "ldots": "…", "dots": "…", "cdots": "⋯", "vdots": "⋮", "ddots": "⋱",
        "quad": "  ", "qquad": "    ", ",": " ", ";": " ", ":": " ", "!": "",
        "aleph": "ℵ", "hbar": "ℏ", "ell": "ℓ", "Re": "ℜ", "Im": "ℑ",
        "angle": "∠", "perp": "⊥", "parallel": "∥", "mid": "|", "surd": "√"
    ]

    static let narySymbols: [String: (symbol: String, loc: OMMLLimitLocation)] = [
        "sum": ("∑", .underOver),
        "prod": ("∏", .underOver),
        "coprod": ("∐", .underOver),
        "bigcup": ("⋃", .underOver),
        "bigcap": ("⋂", .underOver),
        "bigoplus": ("⨁", .underOver),
        "bigotimes": ("⨂", .underOver),
        "int": ("∫", .subSup),
        "iint": ("∬", .subSup),
        "iiint": ("∭", .subSup),
        "oint": ("∮", .subSup)
    ]

    static let accentChars: [String: String] = [
        "hat": "\u{0302}", "widehat": "\u{0302}",
        "tilde": "\u{0303}", "widetilde": "\u{0303}",
        "vec": "\u{20D7}", "overrightarrow": "\u{20D7}",
        "dot": "\u{0307}", "ddot": "\u{0308}",
        "bar": "\u{0304}", "check": "\u{030C}",
        "breve": "\u{0306}", "acute": "\u{0301}", "grave": "\u{0300}"
    ]

    package static func parse(_ latex: String) -> [OMMLNode] {
        let stripped = stripOuterMathDelimiters(latex)
        guard !stripped.isEmpty else { return [] }
        var state = OMMLLaTeXParserState(stripped)
        return coalesceRuns(state.parseExpression(depth: 0, stopTokens: []))
    }

    private static func stripOuterMathDelimiters(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("$$") && trimmed.hasSuffix("$$") && trimmed.count >= 4 {
            return String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if trimmed.hasPrefix("$") && trimmed.hasSuffix("$") && trimmed.count >= 2 {
            return String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if (trimmed.hasPrefix("\\[") && trimmed.hasSuffix("\\]"))
            || (trimmed.hasPrefix("\\(") && trimmed.hasSuffix("\\)")) {
            return String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    static func coalesceRuns(_ nodes: [OMMLNode]) -> [OMMLNode] {
        var result: [OMMLNode] = []
        for node in nodes {
            if case .run(let nextText, let nextStyle) = node,
               case .run(var prevText, let prevStyle)? = result.last,
               prevStyle == nextStyle {
                prevText += nextText
                result[result.count - 1] = .run(text: prevText, style: prevStyle)
            } else if case .run(let txt, _) = node, txt.isEmpty {
                continue
            } else {
                result.append(node)
            }
        }
        return result
    }
}

// MARK: - Lexer and Recursive-Descent State

private struct OMMLLaTeXParserState {
    let chars: [Character]
    var cursor = 0

    init(_ source: String) {
        self.chars = Array(source)
    }

    var isAtEnd: Bool { cursor >= chars.count }

    mutating func skipWhitespace() {
        while cursor < chars.count && chars[cursor].isWhitespace {
            cursor += 1
        }
    }

    func peek() -> Character? {
        cursor < chars.count ? chars[cursor] : nil
    }

    mutating func readCommandName() -> String {
        guard cursor < chars.count, chars[cursor] == "\\" else { return "" }
        cursor += 1
        guard cursor < chars.count else { return "" }
        if !chars[cursor].isLetter {
            let single = String(chars[cursor])
            cursor += 1
            return single
        }
        let start = cursor
        while cursor < chars.count && chars[cursor].isLetter {
            cursor += 1
        }
        return String(chars[start..<cursor])
    }

    mutating func isStopCommand(stopTokens: Set<String>) -> Bool {
        guard peek() == "\\" else { return false }
        let saved = cursor
        let cmd = readCommandName()
        cursor = saved
        return cmd == "right" || cmd == "end" || cmd == "middle" || stopTokens.contains(cmd)
    }

    private func isEmptyScriptBase(_ nodes: [OMMLNode]) -> Bool {
        nodes.isEmpty || (nodes.count == 1 && nodes[0] == .run(""))
    }

    mutating func parseExpression(depth: Int, stopTokens: Set<String>) -> [OMMLNode] {
        guard depth < OMMLLaTeXParser.maxRecursionDepth else { return [] }
        var output: [OMMLNode] = []

        while !isAtEnd {
            skipWhitespace()
            guard let ch = peek() else { break }
            if ch == "}" && stopTokens.contains("}") { break }
            if ch == "&" && stopTokens.contains("&") { break }
            if isStopCommand(stopTokens: stopTokens) { break }

            let loopStart = cursor
            if let item = parseTerm(depth: depth + 1, stopTokens: stopTokens) {
                output.append(resolvePreScriptsIfFollowedByBase(item, depth: depth + 1, stopTokens: stopTokens))
            } else if cursor == loopStart, !isAtEnd, let stray = peek() {
                if (stray == "}" && stopTokens.contains("}")) || (stray == "&" && stopTokens.contains("&")) {
                    break
                }
                cursor += 1
                output.append(.run(String(stray)))
            }
            if cursor == loopStart {
                cursor += 1
            }
        }
        return OMMLLaTeXParser.coalesceRuns(output)
    }

    private mutating func resolvePreScriptsIfFollowedByBase(
        _ item: OMMLNode,
        depth: Int,
        stopTokens: Set<String>
    ) -> OMMLNode {
        let extracted: (sub: [OMMLNode], sup: [OMMLNode])? = switch item {
        case .subSuperscript(let base, let sub, let sup) where isEmptyScriptBase(base):
            (sub, sup)
        case .subscriptNode(let base, let sub) where isEmptyScriptBase(base):
            (sub, [])
        case .superscript(let base, let sup) where isEmptyScriptBase(base):
            ([], sup)
        default:
            nil
        }
        guard let scripts = extracted else { return item }

        skipWhitespace()
        guard let nextCh = peek(),
              nextCh != "}",
              nextCh != "&",
              nextCh != "_",
              nextCh != "^",
              !isStopCommand(stopTokens: stopTokens),
              let target = parseTerm(depth: depth + 1, stopTokens: stopTokens) else {
            return item
        }
        return .preSubSuperscript(sub: scripts.sub, sup: scripts.sup, base: [target])
    }

    mutating func parseTerm(depth: Int, stopTokens: Set<String>) -> OMMLNode? {
        guard depth < OMMLLaTeXParser.maxRecursionDepth else { return nil }
        skipWhitespace()
        if let ch = peek(), ch == "_" || ch == "^" {
            return attachPostfixes(to: .run(""), depth: depth + 1, stopTokens: stopTokens)
        }
        guard let atom = parseAtom(depth: depth + 1, stopTokens: stopTokens) else { return nil }
        return attachPostfixes(to: atom, depth: depth + 1, stopTokens: stopTokens)
    }

    mutating func parsePostfixScripts(depth: Int) -> (sub: [OMMLNode]?, sup: [OMMLNode]?) {
        guard depth < OMMLLaTeXParser.maxRecursionDepth else { return (nil, nil) }
        var sub: [OMMLNode]?
        var sup: [OMMLNode]?
        while !isAtEnd {
            skipWhitespace()
            guard let ch = peek(), ch == "_" || ch == "^" else { break }
            cursor += 1
            let arg = parseRequiredArg(depth: depth + 1)
            if ch == "_" {
                sub = arg
            } else {
                sup = arg
            }
        }
        return (sub, sup)
    }

    static func wrapWithScripts(
        base: [OMMLNode],
        sub: [OMMLNode]?,
        sup: [OMMLNode]?,
        asLimits: Bool = false
    ) -> [OMMLNode] {
        if asLimits {
            switch (sub, sup) {
            case (nil, nil): return base
            case (let s?, nil): return [.limitLower(base: base, limit: s)]
            case (nil, let p?): return [.limitUpper(base: base, limit: p)]
            case (let s?, let p?): return [.limitUpper(base: [.limitLower(base: base, limit: s)], limit: p)]
            }
        }
        switch (sub, sup) {
        case (nil, nil): return base
        case (let s?, nil): return [.subscriptNode(base: base, sub: s)]
        case (nil, let p?): return [.superscript(base: base, sup: p)]
        case (let s?, let p?): return [.subSuperscript(base: base, sub: s, sup: p)]
        }
    }

    mutating func attachPostfixes(
        to atom: OMMLNode,
        depth: Int,
        stopTokens: Set<String>
    ) -> OMMLNode {
        let (sub, sup) = parsePostfixScripts(depth: depth)

        if case .nary(let sym, let oldSub, let oldSup, let oldBody, let loc) = atom {
            let effSub = sub ?? oldSub
            let effSup = sup ?? oldSup
            let body = oldBody.isEmpty ? parseNaryBody(depth: depth + 1, stopTokens: stopTokens) : oldBody
            return .nary(symbol: sym, sub: effSub, sup: effSup, body: body, limitLocation: loc)
        }

        if case .run(let txt, let st) = atom,
           OMMLFormatter.limitFunctions.contains(txt),
           st.isItalic == false {
            if let sub, sup == nil {
                return .limitLower(base: [atom], limit: sub)
            }
            if let sub, let sup {
                return .superscript(base: [.limitLower(base: [atom], limit: sub)], sup: sup)
            }
        }

        if case .groupChar(_, let pos, _, _) = atom {
            if pos == .top, let sup { return .limitUpper(base: [atom], limit: sup) }
            if pos == .bottom, let sub { return .limitLower(base: [atom], limit: sub) }
        }

        return Self.wrapWithScripts(base: [atom], sub: sub, sup: sup)[0]
    }

    mutating func parseNaryBody(depth: Int, stopTokens: Set<String>) -> [OMMLNode] {
        guard depth < OMMLLaTeXParser.maxRecursionDepth else { return [] }
        var body: [OMMLNode] = []
        var parenDepth = 0
        var bracketDepth = 0

        while !isAtEnd {
            skipWhitespace()
            guard let ch = peek() else { break }
            if ch == "}" || ch == "&" { break }
            if parenDepth == 0 && bracketDepth == 0,
               "+-=)],;".contains(ch) {
                break
            }
            if ch == "\\" {
                let saved = cursor
                let cmd = readCommandName()
                cursor = saved
                if cmd == "right" || cmd == "end" || cmd == "middle"
                    || cmd == "\\" || stopTokens.contains(cmd) {
                    break
                }
            }
            if ch == "(" {
                parenDepth += 1
            } else if ch == ")" && parenDepth > 0 {
                parenDepth -= 1
            } else if ch == "[" {
                bracketDepth += 1
            } else if ch == "]" && bracketDepth > 0 {
                bracketDepth -= 1
            }
            let before = cursor
            guard let term = parseTerm(depth: depth + 1, stopTokens: stopTokens),
                  cursor > before else { break }
            body.append(term)
        }
        return OMMLLaTeXParser.coalesceRuns(body)
    }

    mutating func skipAtDepthLimit() {
        skipWhitespace()
        guard let ch = peek() else { return }
        if ch == "{" {
            _ = parseBraceText()
        } else if ch == "\\" {
            _ = readCommandName()
            if peek() == "{" { _ = parseBraceText() }
        } else if ch != "}" && ch != "&" {
            cursor += 1
        }
    }

    mutating func parseRequiredArg(depth: Int) -> [OMMLNode] {
        skipWhitespace()
        guard depth < OMMLLaTeXParser.maxRecursionDepth else {
            skipAtDepthLimit()
            return []
        }
        guard let ch = peek() else { return [] }
        if ch == "{" {
            cursor += 1
            let inner = parseExpression(depth: depth + 1, stopTokens: ["}"])
            if peek() == "}" { cursor += 1 }
            return inner
        }
        if let single = parseAtom(depth: depth + 1, stopTokens: []) {
            return [single]
        }
        return []
    }

    mutating func parseOptionalBracketArg(depth: Int) -> [OMMLNode]? {
        skipWhitespace()
        guard peek() == "[" else { return nil }
        guard depth < OMMLLaTeXParser.maxRecursionDepth else {
            cursor += 1
            var bracketDepth = 1
            while cursor < chars.count && bracketDepth > 0 {
                let ch = chars[cursor]
                cursor += 1
                if ch == "[" { bracketDepth += 1 } else if ch == "]" { bracketDepth -= 1 }
            }
            return []
        }
        cursor += 1
        var out: [OMMLNode] = []
        while !isAtEnd {
            if peek() == "]" {
                cursor += 1
                break
            }
            let before = cursor
            if let term = parseTerm(depth: depth + 1, stopTokens: []), cursor > before {
                out.append(term)
            } else if !isAtEnd {
                let raw = String(chars[cursor])
                cursor += 1
                out.append(.run(raw))
            }
        }
        return OMMLLaTeXParser.coalesceRuns(out)
    }

    mutating func parseBraceText() -> String {
        skipWhitespace()
        guard peek() == "{" else { return "" }
        cursor += 1
        var depth = 1
        var out = ""
        while cursor < chars.count && depth > 0 {
            let ch = chars[cursor]
            cursor += 1
            if ch == "{" {
                depth += 1
                out.append(ch)
            } else if ch == "}" {
                depth -= 1
                if depth > 0 { out.append(ch) }
            } else {
                out.append(ch)
            }
        }
        return out
    }

    mutating func parseAtom(depth: Int, stopTokens: Set<String>) -> OMMLNode? {
        skipWhitespace()
        guard depth < OMMLLaTeXParser.maxRecursionDepth else {
            skipAtDepthLimit()
            return nil
        }
        guard let ch = peek() else { return nil }
        switch ch {
        case "{":
            cursor += 1
            let group = parseExpression(depth: depth + 1, stopTokens: ["}"])
            if peek() == "}" { cursor += 1 }
            if group.isEmpty { return .run("") }
            return group.count == 1 ? group[0] : .box(isBordered: false, base: group)
        case "\\":
            return parseCommand(depth: depth + 1, stopTokens: stopTokens)
        case "^", "_", "}", "&":
            return nil
        default:
            cursor += 1
            return .run(String(ch))
        }
    }
}

// MARK: - Commands, Delimiters and Environments

extension OMMLLaTeXParserState {
    mutating func parseCommand(depth: Int, stopTokens: Set<String>) -> OMMLNode? {
        let cmd = readCommandName()
        guard !cmd.isEmpty else { return nil }

        if cmd == "{" || cmd == "}" || cmd == "%" || cmd == "$" || cmd == "#" || cmd == "&" || cmd == "_" {
            return .run(cmd)
        }
        if cmd == "\\" {
            return .run("\n")
        }
        if let sym = OMMLLaTeXParser.symbolCommands[cmd] {
            return .run(sym)
        }
        if let nary = OMMLLaTeXParser.narySymbols[cmd] {
            return .nary(symbol: nary.symbol, sub: nil, sup: nil, body: [], limitLocation: nary.loc)
        }
        if OMMLFormatter.limitFunctions.contains(cmd) {
            return .run(text: cmd, style: OMMLRunStyle(isItalic: false))
        }
        if OMMLFormatter.standardFunctions.contains(cmd) {
            let fnNode = OMMLNode.run(text: cmd, style: OMMLRunStyle(isItalic: false))
            return parseNamedFunction(
                nameNodes: [fnNode],
                asLimits: false,
                preserveFunctionNodeWhenBare: false,
                depth: depth + 1,
                stopTokens: stopTokens
            )
        }
        return parseStructuralCommand(cmd, depth: depth, stopTokens: stopTokens)
    }

    mutating func parseNamedFunction(
        nameNodes: [OMMLNode],
        asLimits: Bool,
        preserveFunctionNodeWhenBare: Bool,
        depth: Int,
        stopTokens: Set<String>
    ) -> OMMLNode {
        let (sub, sup) = parsePostfixScripts(depth: depth + 1)
        let decorated = Self.wrapWithScripts(base: nameNodes, sub: sub, sup: sup, asLimits: asLimits)
        let arg = parseFunctionArgument(depth: depth + 1, stopTokens: stopTokens)
        if arg.isEmpty && !preserveFunctionNodeWhenBare {
            if decorated.isEmpty { return .run("") }
            return decorated.count == 1 ? decorated[0] : .box(isBordered: false, base: decorated)
        }
        return .functionApply(name: decorated, argument: arg)
    }

    mutating func parseFunctionArgument(depth: Int, stopTokens: Set<String>) -> [OMMLNode] {
        guard depth < OMMLLaTeXParser.maxRecursionDepth else { return [] }
        skipWhitespace()
        guard let next = peek() else { return [] }
        if "}&)],;=+-".contains(next) || isStopCommand(stopTokens: stopTokens) {
            return []
        }
        if next == "(" {
            return [parseParenthesizedArg(depth: depth + 1, stopTokens: stopTokens)]
        }
        if next == "\\" {
            let saved = cursor
            let nextCmd = readCommandName()
            cursor = saved
            if nextCmd == "left", let delim = parseTerm(depth: depth + 1, stopTokens: stopTokens) {
                return [delim]
            }
        }
        guard let nextTerm = parseTerm(depth: depth + 1, stopTokens: stopTokens) else {
            return []
        }
        if peek() == "(" {
            let callParens = parseParenthesizedArg(depth: depth + 1, stopTokens: stopTokens)
            return [nextTerm, callParens]
        }
        return [nextTerm]
    }

    private mutating func parseParenthesizedArg(depth: Int, stopTokens: Set<String>) -> OMMLNode {
        cursor += 1
        var inner: [OMMLNode] = []
        while !isAtEnd && peek() != ")" {
            let before = cursor
            if let term = parseTerm(depth: depth + 1, stopTokens: stopTokens), cursor > before {
                inner.append(term)
            } else if !isAtEnd && peek() != ")" {
                let ch = chars[cursor]
                cursor += 1
                inner.append(.run(String(ch)))
            }
        }
        if peek() == ")" { cursor += 1 }
        return .delimiter(open: "(", close: ")", separator: "|", elements: [OMMLLaTeXParser.coalesceRuns(inner)])
    }

    mutating func parseStructuralCommand(
        _ cmd: String,
        depth: Int,
        stopTokens: Set<String>
    ) -> OMMLNode? {
        switch cmd {
        case "frac", "dfrac", "tfrac", "cfrac":
            let num = parseRequiredArg(depth: depth + 1)
            let den = parseRequiredArg(depth: depth + 1)
            return .fraction(numerator: num, denominator: den, type: .bar)
        case "binom", "dbinom", "tbinom":
            let n = parseRequiredArg(depth: depth + 1)
            let k = parseRequiredArg(depth: depth + 1)
            return .delimiter(
                open: "(",
                close: ")",
                separator: "|",
                elements: [[.fraction(numerator: n, denominator: k, type: .noBar)]]
            )
        case "genfrac":
            _ = parseBraceText()
            _ = parseBraceText()
            let thickness = parseBraceText()
            _ = parseBraceText()
            let num = parseRequiredArg(depth: depth + 1)
            let den = parseRequiredArg(depth: depth + 1)
            let fType: OMMLFractionType = (thickness == "0pt" || thickness == "0") ? .noBar : .bar
            return .fraction(numerator: num, denominator: den, type: fType)
        case "sqrt":
            let deg = parseOptionalBracketArg(depth: depth + 1)
            let rad = parseRequiredArg(depth: depth + 1)
            return .radical(degree: deg, radicand: rad)
        case "left":
            return parseLeftRightDelimiter(depth: depth + 1)
        case "begin":
            let env = parseBraceText()
            return parseEnvironment(env, depth: depth + 1)
        case "operatorname":
            skipWhitespace()
            let isStarred = peek() == "*"
            if isStarred { cursor += 1 }
            let nameNodes = Self.applyRunStyle(
                OMMLRunStyle(isItalic: false),
                to: parseRequiredArg(depth: depth + 1)
            )
            return parseNamedFunction(
                nameNodes: nameNodes,
                asLimits: isStarred,
                preserveFunctionNodeWhenBare: true,
                depth: depth + 1,
                stopTokens: stopTokens
            )
        default:
            return parseDecoratorOrFontCommand(cmd, depth: depth)
        }
    }

    mutating func parseDecoratorOrFontCommand(_ cmd: String, depth: Int) -> OMMLNode? {
        if let accChr = OMMLLaTeXParser.accentChars[cmd] {
            return .accent(character: accChr, base: parseRequiredArg(depth: depth + 1))
        }
        switch cmd {
        case "overline":
            return .bar(position: .top, base: parseRequiredArg(depth: depth + 1))
        case "underline":
            return .bar(position: .bottom, base: parseRequiredArg(depth: depth + 1))
        case "overbrace":
            return .groupChar(character: "\u{23DE}", position: .top, base: parseRequiredArg(depth: depth + 1))
        case "underbrace":
            return .groupChar(character: "\u{23DF}", position: .bottom, base: parseRequiredArg(depth: depth + 1))
        case "boxed":
            return .box(isBordered: true, base: parseRequiredArg(depth: depth + 1))
        case "cancel", "bcancel", "xcancel":
            return parseCancelBoxCommand(cmd, depth: depth)
        case "phantom":
            return .phantom(options: .fullPhantom, base: parseRequiredArg(depth: depth + 1))
        case "hphantom":
            return .phantom(options: .horizontalPhantom, base: parseRequiredArg(depth: depth + 1))
        case "vphantom":
            return .phantom(options: .verticalPhantom, base: parseRequiredArg(depth: depth + 1))
        case "smash":
            return .phantom(options: .smash, base: parseRequiredArg(depth: depth + 1))
        case "underset":
            let lim = parseRequiredArg(depth: depth + 1)
            let base = parseRequiredArg(depth: depth + 1)
            return .limitLower(base: base, limit: lim)
        case "overset":
            let lim = parseRequiredArg(depth: depth + 1)
            let base = parseRequiredArg(depth: depth + 1)
            return .limitUpper(base: base, limit: lim)
        case "sideset":
            return parseSidesetCommand(depth: depth)
        default:
            return parseFontStyleCommand(cmd, depth: depth)
        }
    }

    private mutating func parseCancelBoxCommand(_ cmd: String, depth: Int) -> OMMLNode {
        let opts = OMMLBoxOptions(
            isBordered: true,
            hidesTop: true,
            hidesBottom: true,
            hidesLeft: true,
            hidesRight: true,
            hasStrikeBottomLeftToTopRight: cmd == "cancel" || cmd == "xcancel",
            hasStrikeTopLeftToBottomRight: cmd == "bcancel" || cmd == "xcancel"
        )
        return .box(options: opts, base: parseRequiredArg(depth: depth + 1))
    }

    mutating func parseSidesetCommand(depth: Int) -> OMMLNode {
        let preSpec = parseRequiredArg(depth: depth + 1)
        _ = parseRequiredArg(depth: depth + 1)
        let target = parseRequiredArg(depth: depth + 1)
        var preSub: [OMMLNode] = []
        var preSup: [OMMLNode] = []
        for item in preSpec {
            if case .subSuperscript(_, let s, let p) = item {
                preSub = s
                preSup = p
            } else if case .subscriptNode(_, let s) = item {
                preSub = s
            } else if case .superscript(_, let p) = item {
                preSup = p
            } else if case .preSubSuperscript(let s, let p, _) = item {
                preSub = s
                preSup = p
            }
        }
        return .preSubSuperscript(sub: preSub, sup: preSup, base: target)
    }

    mutating func parseFontStyleCommand(_ cmd: String, depth: Int) -> OMMLNode {
        switch cmd {
        case "text", "textrm", "mtext":
            skipWhitespace()
            if peek() == "{" {
                return .normalText(parseBraceText())
            }
            return wrapStyledNodes(OMMLRunStyle(isNormalText: true), depth: depth)
        case "mathrm":
            return wrapStyledNodes(OMMLRunStyle(isItalic: false), depth: depth)
        case "mathit":
            return wrapStyledNodes(OMMLRunStyle(isItalic: true), depth: depth)
        case "mathbf", "bm", "boldsymbol":
            return wrapStyledNodes(OMMLRunStyle(isBold: true), depth: depth)
        case "mathbb":
            return wrapStyledNodes(OMMLRunStyle(script: "double-struck"), depth: depth)
        case "mathcal":
            return wrapStyledNodes(OMMLRunStyle(script: "script"), depth: depth)
        case "mathfrak":
            return wrapStyledNodes(OMMLRunStyle(script: "fraktur"), depth: depth)
        case "mathsf":
            return wrapStyledNodes(OMMLRunStyle(script: "sans-serif"), depth: depth)
        case "mathtt":
            return wrapStyledNodes(OMMLRunStyle(script: "monospace"), depth: depth)
        default:
            return .run(cmd)
        }
    }

    private mutating func wrapStyledNodes(_ style: OMMLRunStyle, depth: Int) -> OMMLNode {
        let styled = OMMLLaTeXParser.coalesceRuns(
            Self.applyRunStyle(style, to: parseRequiredArg(depth: depth + 1))
        )
        if styled.isEmpty { return .run(text: "", style: style) }
        return styled.count == 1 ? styled[0] : .box(isBordered: false, base: styled)
    }

    static func applyRunStyle(_ override: OMMLRunStyle, to nodes: [OMMLNode]) -> [OMMLNode] {
        nodes.map { applyRunStyleToNode(override, to: $0) }
    }

    private static func applyRunStyleToNode(_ override: OMMLRunStyle, to node: OMMLNode) -> OMMLNode {
        switch node {
        case .run(let text, let existing):
            let merged = OMMLRunStyle(
                isNormalText: existing.isNormalText || override.isNormalText,
                isBold: existing.isBold || override.isBold,
                isItalic: override.isItalic ?? existing.isItalic,
                script: override.script ?? existing.script,
                styleCode: override.styleCode ?? existing.styleCode
            )
            return .run(text: text, style: merged)
        case .fraction(let num, let den, let type):
            return .fraction(
                numerator: applyRunStyle(override, to: num),
                denominator: applyRunStyle(override, to: den),
                type: type
            )
        case .superscript(let base, let sup):
            return .superscript(base: applyRunStyle(override, to: base), sup: applyRunStyle(override, to: sup))
        case .subscriptNode(let base, let sub):
            return .subscriptNode(base: applyRunStyle(override, to: base), sub: applyRunStyle(override, to: sub))
        case .subSuperscript(let base, let sub, let sup):
            return .subSuperscript(
                base: applyRunStyle(override, to: base),
                sub: applyRunStyle(override, to: sub),
                sup: applyRunStyle(override, to: sup)
            )
        case .preSubSuperscript(let sub, let sup, let base):
            return .preSubSuperscript(
                sub: applyRunStyle(override, to: sub),
                sup: applyRunStyle(override, to: sup),
                base: applyRunStyle(override, to: base)
            )
        case .radical(let deg, let rad):
            return .radical(degree: deg.map { applyRunStyle(override, to: $0) }, radicand: applyRunStyle(override, to: rad))
        case .box(let opts, let base):
            return .box(options: opts, base: applyRunStyle(override, to: base))
        case .accent(let chr, let base):
            return .accent(character: chr, base: applyRunStyle(override, to: base))
        case .bar(let pos, let base):
            return .bar(position: pos, base: applyRunStyle(override, to: base))
        default:
            return node
        }
    }

    mutating func readDelimiterToken() -> String {
        skipWhitespace()
        guard let ch = peek() else { return "" }
        if ch == "." {
            cursor += 1
            return ""
        }
        if ch == "\\" {
            let cmd = readCommandName()
            switch cmd {
            case "{", "lbrace": return "{"
            case "}", "rbrace": return "}"
            case "[", "lbrack": return "["
            case "]", "rbrack": return "]"
            case "|", "Vert": return "‖"
            case "vert": return "|"
            case "langle": return "⟨"
            case "rangle": return "⟩"
            case "lfloor": return "⌊"
            case "rfloor": return "⌋"
            case "lceil": return "⌈"
            case "rceil": return "⌉"
            case "uparrow": return "↑"
            case "downarrow": return "↓"
            case "updownarrow": return "↕"
            case "Uparrow": return "⇑"
            case "Downarrow": return "⇓"
            case "Updownarrow": return "⇕"
            case "backslash": return "\\"
            case "slash": return "/"
            default:
                if let sym = OMMLLaTeXParser.symbolCommands[cmd], sym.unicodeScalars.count == 1 {
                    return sym
                }
                return cmd.unicodeScalars.first.map(String.init) ?? ""
            }
        }
        cursor += 1
        return String(ch)
    }

    mutating func parseLeftRightDelimiter(depth: Int) -> OMMLNode {
        guard depth < OMMLLaTeXParser.maxRecursionDepth else { return .run("") }
        let openTok = readDelimiterToken()
        var segments: [[OMMLNode]] = []
        var separator = "|"

        while !isAtEnd {
            let part = parseExpression(depth: depth + 1, stopTokens: ["}"])
            segments.append(part)
            skipWhitespace()
            guard peek() == "\\" else { break }
            let saved = cursor
            let cmd = readCommandName()
            if cmd == "middle" {
                separator = readDelimiterToken()
            } else if cmd == "right" {
                let closeTok = readDelimiterToken()
                return .delimiter(open: openTok, close: closeTok, separator: separator, elements: segments)
            } else {
                cursor = saved
                break
            }
        }
        return .delimiter(open: openTok, close: "", separator: separator, elements: segments)
    }

    mutating func parseEnvironment(_ env: String, depth: Int) -> OMMLNode {
        if env == "array" { _ = parseBraceText() }
        guard depth < OMMLLaTeXParser.maxRecursionDepth else { return .run("") }
        var rows: [[[OMMLNode]]] = []
        var currentRow: [[OMMLNode]] = []

        while !isAtEnd {
            let cell = parseExpression(depth: depth + 1, stopTokens: ["\\", "&", "}"])
            currentRow.append(cell)
            skipWhitespace()
            guard let ch = peek() else { break }
            if ch == "&" {
                cursor += 1
                continue
            }
            if ch == "\\" {
                let saved = cursor
                let cmd = readCommandName()
                if cmd == "\\" {
                    _ = parseOptionalBracketArg(depth: depth + 1)
                    rows.append(currentRow)
                    currentRow = []
                    continue
                } else if cmd == "end" {
                    _ = parseBraceText()
                    break
                } else {
                    cursor = saved
                    break
                }
            }
            break
        }
        if !currentRow.isEmpty && !(currentRow.count == 1 && currentRow[0].isEmpty && !rows.isEmpty) {
            rows.append(currentRow)
        }

        switch env {
        case "aligned", "align", "align*", "gathered", "gather":
            return .equationArray(equations: rows.map(Self.joinAlignedEquationRow))
        case "pmatrix":
            return .delimiter(open: "(", close: ")", separator: "|", elements: [[.matrix(rows: rows)]])
        case "bmatrix":
            return .delimiter(open: "[", close: "]", separator: "|", elements: [[.matrix(rows: rows)]])
        case "Bmatrix":
            return .delimiter(open: "{", close: "}", separator: "|", elements: [[.matrix(rows: rows)]])
        case "vmatrix":
            return .delimiter(open: "|", close: "|", separator: "|", elements: [[.matrix(rows: rows)]])
        case "Vmatrix":
            return .delimiter(open: "‖", close: "‖", separator: "|", elements: [[.matrix(rows: rows)]])
        case "cases":
            return .delimiter(open: "{", close: "", separator: "|", elements: [[.matrix(rows: rows)]])
        default:
            return .matrix(rows: rows)
        }
    }

    private static func joinAlignedEquationRow(_ row: [[OMMLNode]]) -> [OMMLNode] {
        var joined: [OMMLNode] = []
        for (idx, cell) in row.enumerated() {
            if idx > 0 && !cell.isEmpty && !joined.isEmpty {
                let startsWithRel: Bool
                if case .run(let firstTxt, _) = cell[0], let firstCh = firstTxt.first {
                    startsWithRel = "=<>≤≥≠≈≡∼∝+-±∓→←⇒⇐↔⇔∈⊂⊆".contains(firstCh)
                } else {
                    startsWithRel = false
                }
                let spacer = (idx % 2 == 1 && startsWithRel) ? "" : "  "
                if !spacer.isEmpty {
                    joined.append(.run(spacer))
                }
            }
            joined.append(contentsOf: cell)
        }
        return OMMLLaTeXParser.coalesceRuns(joined)
    }
}
