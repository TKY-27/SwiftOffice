import Foundation
import SwiftOfficeCore

// MARK: - OMML -> LaTeX & W3C Presentation MathML (All 19 Constructs)

public enum OMMLFormatter {
    static let standardFunctions: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc",
        "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh",
        "log", "ln", "exp", "det", "dim", "ker", "gcd", "deg",
        "hom", "arg", "Pr"
    ]

    static let limitFunctions: Set<String> = [
        "lim", "limsup", "liminf", "max", "min", "sup", "inf"
    ]

    static let unicodeToLaTeXMap: [Character: String] = [
        "α": "\\alpha", "β": "\\beta", "γ": "\\gamma", "δ": "\\delta",
        "ε": "\\varepsilon", "ϵ": "\\epsilon", "ζ": "\\zeta", "η": "\\eta",
        "θ": "\\theta", "ϑ": "\\vartheta", "ι": "\\iota", "κ": "\\kappa",
        "λ": "\\lambda", "μ": "\\mu", "ν": "\\nu", "ξ": "\\xi",
        "π": "\\pi", "ρ": "\\rho", "ϱ": "\\varrho", "σ": "\\sigma",
        "τ": "\\tau", "υ": "\\upsilon", "φ": "\\varphi", "ϕ": "\\phi",
        "χ": "\\chi", "ψ": "\\psi", "ω": "\\omega",
        "Γ": "\\Gamma", "Δ": "\\Delta", "Θ": "\\Theta", "Λ": "\\Lambda",
        "Ξ": "\\Xi", "Π": "\\Pi", "Σ": "\\Sigma", "Υ": "\\Upsilon",
        "Φ": "\\Phi", "Ψ": "\\Psi", "Ω": "\\Omega",
        "±": "\\pm", "∓": "\\mp", "×": "\\times", "÷": "\\div",
        "·": "\\cdot", "≤": "\\leq", "≥": "\\geq", "≠": "\\neq",
        "≈": "\\approx", "≡": "\\equiv", "∼": "\\sim", "≃": "\\simeq",
        "∝": "\\propto", "∞": "\\infty", "∂": "\\partial", "∇": "\\nabla",
        "∀": "\\forall", "∃": "\\exists", "∈": "\\in", "∉": "\\notin",
        "⊂": "\\subset", "⊆": "\\subseteq", "⊃": "\\supset", "⊇": "\\supseteq",
        "∪": "\\cup", "∩": "\\cap", "→": "\\to", "←": "\\leftarrow",
        "⇒": "\\Rightarrow", "⇐": "\\Leftarrow", "↔": "\\leftrightarrow",
        "⇔": "\\Leftrightarrow", "↦": "\\mapsto", "…": "\\ldots",
        "⋯": "\\cdots", "⋮": "\\vdots", "⋱": "\\ddots", "√": "\\surd"
    ]

    private static let naryCommandMap: [String: String] = [
        "∑": "\\sum", "∏": "\\prod", "∐": "\\coprod",
        "∫": "\\int", "∬": "\\iint", "∭": "\\iiint", "∮": "\\oint",
        "⋃": "\\bigcup", "⋂": "\\bigcap", "⨁": "\\bigoplus", "⨂": "\\bigotimes"
    ]

    private static let accentCommandMap: [String: String] = [
        "\u{0302}": "\\hat", "^": "\\hat", "ˆ": "\\hat",
        "\u{0303}": "\\tilde", "~": "\\tilde", "˜": "\\tilde",
        "\u{20D7}": "\\vec", "→": "\\vec",
        "\u{0307}": "\\dot", "˙": "\\dot",
        "\u{0308}": "\\ddot", "¨": "\\ddot",
        "\u{0304}": "\\bar", "¯": "\\bar",
        "\u{030C}": "\\check", "\u{0306}": "\\breve",
        "\u{0301}": "\\acute", "\u{0300}": "\\grave"
    ]

    // MARK: - LaTeX Export

    public static func toLaTeX(_ nodes: [OMMLNode]) -> String {
        nodes.map(nodeToLaTeX).joined()
    }

    private static func nodeToLaTeX(_ node: OMMLNode) -> String {
        switch node {
        case .run(let text, let style):
            return formatRunLaTeX(text: text, style: style)
        case .fraction, .superscript, .subscriptNode, .subSuperscript, .preSubSuperscript, .radical:
            return scriptOrFractionLaTeX(node)
        case .nary, .delimiter, .matrix, .equationArray, .functionApply, .limitLower, .limitUpper:
            return structureLaTeX(node)
        case .accent, .bar, .box, .groupChar, .phantom:
            return decoratorLaTeX(node)
        }
    }

    private static func formatRunLaTeX(text: String, style: OMMLRunStyle) -> String {
        guard !text.isEmpty else { return "" }
        if style.isNormalText && style.script == nil && !style.isBold {
            return "\\text{\(escapeLaTeXText(text))}"
        }
        var out = ""
        let chars = Array(text)
        for (idx, ch) in chars.enumerated() {
            if let mapped = unicodeToLaTeXMap[ch] {
                out += mapped
                if idx + 1 < chars.count, chars[idx + 1].isLetter {
                    out += " "
                }
            } else if "{}#$%&_".contains(ch) {
                out += "\\\(ch)"
            } else {
                out.append(ch)
            }
        }
        switch style.script {
        case "double-struck": out = "\\mathbb{\(out)}"
        case "script": out = "\\mathcal{\(out)}"
        case "fraktur": out = "\\mathfrak{\(out)}"
        case "sans-serif": out = "\\mathsf{\(out)}"
        case "monospace": out = "\\mathtt{\(out)}"
        default: break
        }
        if style.isBold {
            return style.isItalic == true ? "\\boldsymbol{\(out)}" : "\\mathbf{\(out)}"
        }
        if style.isNormalText {
            return "\\text{\(escapeLaTeXText(text))}"
        }
        if style.isItalic == false && style.script == nil {
            if standardFunctions.contains(text) || limitFunctions.contains(text) {
                return "\\\(text)"
            }
            return "\\mathrm{\(out)}"
        }
        return out
    }

    private static func escapeLaTeXText(_ raw: String) -> String {
        var out = ""
        for ch in raw {
            if "\\{}#$%&_^~".contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }

    private static func scriptOrFractionLaTeX(_ node: OMMLNode) -> String {
        switch node {
        case .fraction(let num, let den, let type):
            let n = toLaTeX(num)
            let d = toLaTeX(den)
            switch type {
            case .bar: return "\\frac{\(n)}{\(d)}"
            case .linear, .skewed: return "{\(n)}/{\(d)}"
            case .noBar: return "\\genfrac{}{}{0pt}{}{\(n)}{\(d)}"
            }
        case .superscript(let base, let sup):
            return "{\(toLaTeX(base))}^{\(toLaTeX(sup))}"
        case .subscriptNode(let base, let sub):
            return "{\(toLaTeX(base))}_{\(toLaTeX(sub))}"
        case .subSuperscript(let base, let sub, let sup):
            return "{\(toLaTeX(base))}_{\(toLaTeX(sub))}^{\(toLaTeX(sup))}"
        case .preSubSuperscript(let sub, let sup, let base):
            return "{}_{\(toLaTeX(sub))}^{\(toLaTeX(sup))}{\(toLaTeX(base))}"
        case .radical(let deg, let rad):
            let r = toLaTeX(rad)
            if let deg, !deg.isEmpty {
                return "\\sqrt[\(toLaTeX(deg))]{\(r)}"
            }
            return "\\sqrt{\(r)}"
        default:
            return ""
        }
    }

    private static func structureLaTeX(_ node: OMMLNode) -> String {
        switch node {
        case .nary(let sym, let sub, let sup, let body, _):
            let cmd = naryCommandMap[sym] ?? "\\int"
            var out = cmd
            if let sub, !sub.isEmpty { out += "_{\(toLaTeX(sub))}" }
            if let sup, !sup.isEmpty { out += "^{\(toLaTeX(sup))}" }
            let b = toLaTeX(body)
            return b.isEmpty ? out : "\(out) \(b)"
        case .delimiter(let open, let close, let sep, let elems):
            if open == "(", close == ")", elems.count == 1, elems[0].count == 1,
               case .fraction(let num, let den, .noBar) = elems[0][0] {
                return "\\binom{\(toLaTeX(num))}{\(toLaTeX(den))}"
            }
            let lTok = escapeDelimiterLaTeX(open)
            let rTok = escapeDelimiterLaTeX(close)
            let joiner: String
            if elems.count <= 1 {
                joiner = ""
            } else if sep == "," {
                joiner = ", "
            } else {
                joiner = " \\middle\(escapeDelimiterLaTeX(sep)) "
            }
            return "\\left\(lTok)\(elems.map(toLaTeX).joined(separator: joiner))\\right\(rTok)"
        case .matrix(let rows):
            let body = rows.map { row in
                row.map(toLaTeX).joined(separator: " & ")
            }.joined(separator: " \\\\ ")
            return "\\begin{matrix} \(body) \\end{matrix}"
        case .equationArray(let eqs):
            return "\\begin{aligned} \(eqs.map(toLaTeX).joined(separator: " \\\\ ")) \\end{aligned}"
        case .functionApply(let fn, let arg):
            return formatFunctionApplyLaTeX(fn: fn, arg: arg)
        case .limitLower(let base, let lim):
            let rawBase = OMMLSerializer.plainText(base).trimmingCharacters(in: .whitespaces)
            if limitFunctions.contains(rawBase) {
                return "\\\(rawBase)_{\(toLaTeX(lim))}"
            }
            if base.count == 1, case .groupChar(let chr, .bottom, _, let inner) = base[0],
               chr == "\u{23DF}" || chr == "⏟" {
                return "\\underbrace{\(toLaTeX(inner))}_{\(toLaTeX(lim))}"
            }
            return "\\underset{\(toLaTeX(lim))}{\(toLaTeX(base))}"
        case .limitUpper(let base, let lim):
            if base.count == 1, case .groupChar(let chr, .top, _, let inner) = base[0],
               chr == "\u{23DE}" || chr == "⏞" {
                return "\\overbrace{\(toLaTeX(inner))}^{\(toLaTeX(lim))}"
            }
            return "\\overset{\(toLaTeX(lim))}{\(toLaTeX(base))}"
        default:
            return ""
        }
    }

    private static func formatFunctionApplyLaTeX(fn: [OMMLNode], arg: [OMMLNode]) -> String {
        var baseNodes = fn
        var subNodes: [OMMLNode]?
        var supNodes: [OMMLNode]?
        var isStarred = false
        if fn.count == 1 {
            switch fn[0] {
            case .subscriptNode(let b, let s):
                baseNodes = b; subNodes = s
            case .superscript(let b, let p):
                baseNodes = b; supNodes = p
            case .subSuperscript(let b, let s, let p):
                baseNodes = b; subNodes = s; supNodes = p
            case .limitLower(let b, let l):
                baseNodes = b; subNodes = l; isStarred = true
            case .limitUpper(let b, let l):
                if b.count == 1, case .limitLower(let innerB, let innerS) = b[0] {
                    baseNodes = innerB; subNodes = innerS; supNodes = l; isStarred = true
                } else {
                    baseNodes = b; supNodes = l; isStarred = true
                }
            default:
                break
            }
        }
        let rawBase = OMMLSerializer.plainText(baseNodes).trimmingCharacters(in: .whitespaces)
        let scripts = (subNodes.map { "_{\(toLaTeX($0))}" } ?? "")
            + (supNodes.map { "^{\(toLaTeX($0))}" } ?? "")
        let a = toLaTeX(arg)
        if standardFunctions.contains(rawBase) || limitFunctions.contains(rawBase) {
            let head = "\\\(rawBase)\(scripts)"
            if a.isEmpty { return head }
            if a.hasPrefix("\\left") { return "\(head)\(a)" }
            return "\(head){\(a)}"
        }
        let star = isStarred ? "*" : ""
        let head = "\\operatorname\(star){\(escapeLaTeXText(rawBase))}\(scripts)"
        if a.isEmpty { return head }
        if a.hasPrefix("\\left") || a.hasPrefix("(") || a.hasPrefix("[") {
            return "\(head)\(a)"
        }
        return "\(head) \(a)"
    }

    private static func escapeDelimiterLaTeX(_ raw: String) -> String {
        switch raw {
        case "": return "."
        case "{": return "\\{"
        case "}": return "\\}"
        case "‖", "||": return "\\|"
        case "⟨": return "\\langle "
        case "⟩": return "\\rangle "
        case "⌊": return "\\lfloor "
        case "⌋": return "\\rfloor "
        case "⌈": return "\\lceil "
        case "⌉": return "\\rceil "
        case "↑": return "\\uparrow "
        case "↓": return "\\downarrow "
        case "↕": return "\\updownarrow "
        case "⇑": return "\\Uparrow "
        case "⇓": return "\\Downarrow "
        case "⇕": return "\\Updownarrow "
        case "\\": return "\\backslash "
        default: return raw
        }
    }

    private static func decoratorLaTeX(_ node: OMMLNode) -> String {
        switch node {
        case .accent(let chr, let base):
            let cmd = accentCommandMap[chr] ?? "\\hat"
            return "\(cmd){\(toLaTeX(base))}"
        case .bar(let pos, let base):
            let cmd = pos == .top ? "\\overline" : "\\underline"
            return "\(cmd){\(toLaTeX(base))}"
        case .box(let opts, let base):
            let inner = toLaTeX(base)
            let allBordersHidden = opts.hideTop && opts.hideBottom && opts.hideLeft && opts.hideRight
            let hasVisibleBorder = opts.isBordered && !allBordersHidden
            if !hasVisibleBorder {
                if opts.strikeBottomLeftToTopRight && opts.strikeTopLeftToBottomRight {
                    return "\\xcancel{\(inner)}"
                }
                if opts.strikeBottomLeftToTopRight { return "\\cancel{\(inner)}" }
                if opts.strikeTopLeftToBottomRight { return "\\bcancel{\(inner)}" }
                if opts.strikeHorizontal || opts.strikeVertical { return "\\cancel{\(inner)}" }
                return "{\(inner)}"
            }
            return "\\boxed{\(inner)}"
        case .groupChar(_, let pos, _, let base):
            let cmd = pos == .top ? "\\overbrace" : "\\underbrace"
            return "\(cmd){\(toLaTeX(base))}"
        case .phantom(let opts, let base):
            let inner = toLaTeX(base)
            if opts.show && opts.zeroAscent && opts.zeroDescent { return "\\smash{\(inner)}" }
            if !opts.show && opts.zeroAscent && opts.zeroDescent && !opts.zeroWidth { return "\\hphantom{\(inner)}" }
            if !opts.show && opts.zeroWidth && !opts.zeroAscent && !opts.zeroDescent { return "\\vphantom{\(inner)}" }
            return "\\phantom{\(inner)}"
        default:
            return ""
        }
    }

    // MARK: - W3C Presentation MathML Export

    public static func toMathML(_ nodes: [OMMLNode], display: Bool) -> String {
        let mode = display ? "block" : "inline"
        let items = nodes.flatMap(nodeToMathMLItems)
        let body: String
        if items.isEmpty {
            body = "<mrow/>"
        } else if items.count == 1 {
            body = items[0]
        } else {
            body = "<mrow>\(items.joined())</mrow>"
        }
        return "<math xmlns=\"http://www.w3.org/1998/Math/MathML\" display=\"\(mode)\">\(body)</math>"
    }

    private static func mrow(_ nodes: [OMMLNode]) -> String {
        let items = nodes.flatMap(nodeToMathMLItems)
        if items.isEmpty { return "<mrow/>" }
        if items.count == 1 { return items[0] }
        return "<mrow>\(items.joined())</mrow>"
    }

    private static func escXML(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        for ch in raw {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.append(ch)
            }
        }
        return out
    }

    private static func nodeToMathMLItems(_ node: OMMLNode) -> [String] {
        switch node {
        case .run(let text, let style):
            return runMathMLItems(text: text, style: style)
        case .fraction, .superscript, .subscriptNode, .subSuperscript, .preSubSuperscript, .radical:
            return [scriptOrFractionMathML(node)]
        case .nary, .delimiter, .matrix, .equationArray, .functionApply, .limitLower, .limitUpper:
            return [structureMathML(node)]
        case .accent, .bar, .box, .groupChar, .phantom:
            return [decoratorMathML(node)]
        }
    }

    private static let mathMLOperatorChars: Set<Character> = Set(
        "+-*/=<>±∓×÷·∗⋆∘•⊕⊖⊗⊙≤≥≠≈≡∼≃≅∝≪≫∀∃∄∈∉∋⊂⊆⊃⊇∪∩∖→←⇒⇐↔⇔↦↑↓↕⇑⇓⇕∠⊥∥|‖()[]{},;:!%&$"
    )

    private static func runMathMLItems(text: String, style: OMMLRunStyle) -> [String] {
        if style.isNormalText { return ["<mtext>\(escXML(text))</mtext>"] }
        if text.isEmpty { return [] }
        if text.allSatisfy(\.isWhitespace) { return ["<mtext>\(escXML(text))</mtext>"] }

        let chars = Array(text)
        var items: [String] = []
        var idx = 0
        while idx < chars.count {
            let ch = chars[idx]
            if ch.isWhitespace {
                idx += 1
                continue
            }
            if ch.isNumber {
                var num = String(ch)
                idx += 1
                while idx < chars.count && (chars[idx].isNumber
                    || (chars[idx] == "." && idx + 1 < chars.count && chars[idx + 1].isNumber)) {
                    num.append(chars[idx])
                    idx += 1
                }
                items.append(formatNumberMathML(num, style: style))
            } else if mathMLOperatorChars.contains(ch) {
                items.append("<mo>\(escXML(String(ch)))</mo>")
                idx += 1
            } else {
                var ident = String(ch)
                idx += 1
                while idx < chars.count && !chars[idx].isWhitespace
                    && !chars[idx].isNumber && !mathMLOperatorChars.contains(chars[idx]) {
                    ident.append(chars[idx])
                    idx += 1
                }
                items.append(formatIdentifierMathML(ident, style: style))
            }
        }
        return items
    }

    private static func formatNumberMathML(_ raw: String, style: OMMLRunStyle) -> String {
        let escaped = escXML(raw)
        if style.isBold {
            return "<mn mathvariant=\"bold\">\(escaped)</mn>"
        }
        return "<mn>\(escaped)</mn>"
    }

    private static func formatIdentifierMathML(_ raw: String, style: OMMLRunStyle) -> String {
        let escaped = escXML(raw)
        switch style.script {
        case "double-struck":
            return "<mi mathvariant=\"double-struck\">\(escaped)</mi>"
        case "script":
            return "<mi mathvariant=\"script\">\(escaped)</mi>"
        case "fraktur":
            return "<mi mathvariant=\"fraktur\">\(escaped)</mi>"
        case "sans-serif":
            return "<mi mathvariant=\"sans-serif\">\(escaped)</mi>"
        case "monospace":
            return "<mi mathvariant=\"monospace\">\(escaped)</mi>"
        default:
            break
        }
        if style.isBold {
            return "<mi mathvariant=\"bold\">\(escaped)</mi>"
        }
        if style.isItalic == false {
            return "<mi mathvariant=\"normal\">\(escaped)</mi>"
        }
        return "<mi>\(escaped)</mi>"
    }

    private static func scriptOrFractionMathML(_ node: OMMLNode) -> String {
        switch node {
        case .fraction(let num, let den, let type):
            switch type {
            case .bar: return "<mfrac>\(mrow(num))\(mrow(den))</mfrac>"
            case .noBar: return "<mfrac linethickness=\"0\">\(mrow(num))\(mrow(den))</mfrac>"
            case .linear, .skewed: return "<mfrac bevelled=\"true\">\(mrow(num))\(mrow(den))</mfrac>"
            }
        case .superscript(let base, let sup):
            return "<msup>\(mrow(base))\(mrow(sup))</msup>"
        case .subscriptNode(let base, let sub):
            return "<msub>\(mrow(base))\(mrow(sub))</msub>"
        case .subSuperscript(let base, let sub, let sup):
            return "<msubsup>\(mrow(base))\(mrow(sub))\(mrow(sup))</msubsup>"
        case .preSubSuperscript(let sub, let sup, let base):
            return "<mmultiscripts>\(mrow(base))<mprescripts/>\(mrow(sub))\(mrow(sup))</mmultiscripts>"
        case .radical(let deg, let rad):
            if let deg, !deg.isEmpty {
                return "<mroot>\(mrow(rad))\(mrow(deg))</mroot>"
            }
            return "<msqrt>\(mrow(rad))</msqrt>"
        default:
            return "<mrow/>"
        }
    }

    private static func structureMathML(_ node: OMMLNode) -> String {
        switch node {
        case .nary(let sym, let sub, let sup, let body, let loc):
            let op = "<mo>\(escXML(sym))</mo>"
            let head: String
            switch (loc, sub != nil, sup != nil) {
            case (.underOver, true, true): head = "<munderover>\(op)\(mrow(sub ?? []))\(mrow(sup ?? []))</munderover>"
            case (.underOver, true, false): head = "<munder>\(op)\(mrow(sub ?? []))</munder>"
            case (.underOver, false, true): head = "<mover>\(op)\(mrow(sup ?? []))</mover>"
            case (.subSup, true, true): head = "<msubsup>\(op)\(mrow(sub ?? []))\(mrow(sup ?? []))</msubsup>"
            case (.subSup, true, false): head = "<msub>\(op)\(mrow(sub ?? []))</msub>"
            case (.subSup, false, true): head = "<msup>\(op)\(mrow(sup ?? []))</msup>"
            default: head = op
            }
            return body.isEmpty ? head : "<mrow>\(head)\(mrow(body))</mrow>"
        case .delimiter(let open, let close, let sep, let elems):
            var parts: [String] = []
            if !open.isEmpty { parts.append("<mo stretchy=\"true\">\(escXML(open))</mo>") }
            for (idx, item) in elems.enumerated() {
                if idx > 0 && !sep.isEmpty { parts.append("<mo>\(escXML(sep))</mo>") }
                parts.append(mrow(item))
            }
            if !close.isEmpty { parts.append("<mo stretchy=\"true\">\(escXML(close))</mo>") }
            return "<mrow>\(parts.joined())</mrow>"
        case .matrix(let rows):
            let trs = rows.map { row in
                "<mtr>\(row.map { "<mtd>\(mrow($0))</mtd>" }.joined())</mtr>"
            }.joined()
            return "<mtable>\(trs)</mtable>"
        case .equationArray(let eqs):
            let trs = eqs.map { "<mtr><mtd>\(mrow($0))</mtd></mtr>" }.joined()
            return "<mtable columnalign=\"left\">\(trs)</mtable>"
        case .functionApply(let fn, let arg):
            if arg.isEmpty { return mrow(fn) }
            return "<mrow>\(mrow(fn))<mo>&#x2061;</mo>\(mrow(arg))</mrow>"
        case .limitLower(let base, let lim):
            return "<munder>\(mrow(base))\(mrow(lim))</munder>"
        case .limitUpper(let base, let lim):
            return "<mover>\(mrow(base))\(mrow(lim))</mover>"
        default:
            return "<mrow/>"
        }
    }

    private static func decoratorMathML(_ node: OMMLNode) -> String {
        switch node {
        case .accent(let chr, let base):
            return "<mover accent=\"true\">\(mrow(base))<mo>\(escXML(chr))</mo></mover>"
        case .bar(let pos, let base):
            if pos == .top {
                return "<mover>\(mrow(base))<mo stretchy=\"true\">&#x00AF;</mo></mover>"
            }
            return "<munder>\(mrow(base))<mo stretchy=\"true\">&#x0332;</mo></munder>"
        case .box(let opts, let base):
            guard opts.usesBorderBoxElement else { return mrow(base) }
            var notations: [String] = []
            if !opts.hideTop { notations.append("top") }
            if !opts.hideBottom { notations.append("bottom") }
            if !opts.hideLeft { notations.append("left") }
            if !opts.hideRight { notations.append("right") }
            if notations.count == 4 { notations = ["box"] }
            if opts.strikeHorizontal { notations.append("horizontalstrike") }
            if opts.strikeVertical { notations.append("verticalstrike") }
            if opts.strikeBottomLeftToTopRight { notations.append("updiagonalstrike") }
            if opts.strikeTopLeftToBottomRight { notations.append("downdiagonalstrike") }
            let attr = notations.isEmpty ? "box" : notations.joined(separator: " ")
            return "<menclose notation=\"\(attr)\">\(mrow(base))</menclose>"
        case .groupChar(let chr, let pos, _, let base):
            if pos == .top {
                return "<mover>\(mrow(base))<mo stretchy=\"true\">\(escXML(chr))</mo></mover>"
            }
            return "<munder>\(mrow(base))<mo stretchy=\"true\">\(escXML(chr))</mo></munder>"
        case .phantom(let opts, let base):
            if !opts.show && !opts.zeroWidth && !opts.zeroAscent && !opts.zeroDescent {
                return "<mphantom>\(mrow(base))</mphantom>"
            }
            var attrs: [String] = []
            if opts.zeroWidth { attrs.append("width=\"0em\"") }
            if opts.zeroAscent { attrs.append("height=\"0em\"") }
            if opts.zeroDescent { attrs.append("depth=\"0em\"") }
            let inner = opts.show ? mrow(base) : "<mphantom>\(mrow(base))</mphantom>"
            if attrs.isEmpty { return inner }
            return "<mpadded \(attrs.joined(separator: " "))>\(inner)</mpadded>"
        default:
            return "<mrow/>"
        }
    }
}

extension OMMLNode {
    public func toLaTeX() -> String {
        OMMLFormatter.toLaTeX([self])
    }

    public func toMathML(display: Bool = false) -> String {
        OMMLFormatter.toMathML([self], display: display)
    }
}
