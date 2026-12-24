import Foundation
import SwiftOfficeCore

// MARK: - OMML XML Parser, Serializer and Plain-Text Formatter

package enum OMMLSerializer {
    static let ignoredProperties: Set<String> = [
        "oMathParaPr", "rPr", "ctrlPr", "argPr", "fPr", "sSupPr", "sSubPr",
        "sSubSupPr", "sPrePr", "radPr", "naryPr", "dPr", "mPr", "eqArrPr",
        "funcPr", "accPr", "barPr", "boxPr", "borderBoxPr", "limLowPr",
        "limUppPr", "groupChrPr", "phantPr"
    ]

    // MARK: - XML -> [OMMLNode]

    package static func parse(_ element: SwiftOfficeCore.XMLElement) -> [OMMLNode] {
        if element.localName == "oMathPara" {
            let children = element.children(localName: "oMath")
            if children.count <= 1 {
                return children.first.map(parse) ?? parseChildren(element)
            }
            return [.equationArray(equations: children.map(parse))]
        }
        return parseNode(element)
    }

    private static func parseNode(_ element: SwiftOfficeCore.XMLElement) -> [OMMLNode] {
        switch element.localName {
        case "oMath", "e", "num", "den", "fName", "deg", "sub", "sup", "lim":
            return parseChildren(element)
        case "r":
            return [parseRun(element)]
        case "t":
            return [.run(element.textContent)]
        case "f", "sSup", "sSub", "sSubSup", "sPre", "rad":
            return [parseScriptOrFraction(element)]
        case "nary", "d", "m", "eqArr", "func", "limLow", "limUpp":
            return [parseStructureNode(element)]
        case "acc", "bar", "box", "borderBox", "groupChr", "phant":
            return [parseDecoratorNode(element)]
        default:
            if ignoredProperties.contains(element.localName) { return [] }
            return parseChildren(element)
        }
    }

    private static func parseChildren(_ element: SwiftOfficeCore.XMLElement) -> [OMMLNode] {
        element.elementChildren
            .filter { !ignoredProperties.contains($0.localName) }
            .flatMap(parseNode)
    }

    private static func childArg(_ parent: SwiftOfficeCore.XMLElement, _ name: String) -> [OMMLNode] {
        parent.firstChild(localName: name).map(parseChildren) ?? []
    }

    private static func isMathFlagOn(_ parent: SwiftOfficeCore.XMLElement?, _ childName: String) -> Bool {
        guard let el = parent?.firstChild(localName: childName) else { return false }
        guard let raw = el.attribute(localName: "val")?.lowercased() else { return true }
        return !["0", "false", "off"].contains(raw)
    }

    private static func parseRun(_ element: SwiftOfficeCore.XMLElement) -> OMMLNode {
        let texts = element.children(localName: "t").map(\.textContent)
        let text = texts.isEmpty
            ? element.elementChildren.filter { !ignoredProperties.contains($0.localName) }
                .map(\.textContent).joined()
            : texts.joined()
        let mRPr = element.elementChildren.first { $0.localName == "rPr" && $0.prefix == "m" }
            ?? element.firstChild(localName: "rPr")
        let wRPr = element.elementChildren.first { $0.localName == "rPr" && $0.prefix == "w" }
        let isNor = isMathFlagOn(mRPr, "nor")
        let sty = mRPr?.firstChild(localName: "sty")?.attribute(localName: "val")
        let scr = mRPr?.firstChild(localName: "scr")?.attribute(localName: "val")
        let isBold = sty == "b" || sty == "bi" || isMathFlagOn(wRPr, "b")
        let isItalic: Bool? = if sty == "p" || sty == "b" {
            false
        } else if sty == "i" || sty == "bi" {
            true
        } else if wRPr?.firstChild(localName: "i") != nil {
            isMathFlagOn(wRPr, "i")
        } else {
            nil
        }
        let style = OMMLRunStyle(
            isNormalText: isNor,
            isBold: isBold,
            isItalic: isItalic,
            script: scr,
            styleCode: sty
        )
        return .run(text: text, style: style)
    }

    private static func parseScriptOrFraction(_ element: SwiftOfficeCore.XMLElement) -> OMMLNode {
        switch element.localName {
        case "f":
            let rawType = element.firstChild(localName: "fPr")?
                .firstChild(localName: "type")?.attribute(localName: "val") ?? "bar"
            let fType = OMMLFractionType(rawValue: rawType) ?? .bar
            return .fraction(
                numerator: childArg(element, "num"),
                denominator: childArg(element, "den"),
                type: fType
            )
        case "sSup":
            return .superscript(base: childArg(element, "e"), sup: childArg(element, "sup"))
        case "sSub":
            return .subscriptNode(base: childArg(element, "e"), sub: childArg(element, "sub"))
        case "sSubSup":
            return .subSuperscript(
                base: childArg(element, "e"),
                sub: childArg(element, "sub"),
                sup: childArg(element, "sup")
            )
        case "sPre":
            return .preSubSuperscript(
                sub: childArg(element, "sub"),
                sup: childArg(element, "sup"),
                base: childArg(element, "e")
            )
        default:
            let radPr = element.firstChild(localName: "radPr")
            let hideDeg = isMathFlagOn(radPr, "degHide")
            let degNodes = childArg(element, "deg")
            return .radical(
                degree: (hideDeg || degNodes.isEmpty) ? nil : degNodes,
                radicand: childArg(element, "e")
            )
        }
    }

    private static func parseStructureNode(_ element: SwiftOfficeCore.XMLElement) -> OMMLNode {
        switch element.localName {
        case "nary":
            let pr = element.firstChild(localName: "naryPr")
            let sym = pr?.firstChild(localName: "chr")?.attribute(localName: "val") ?? "∫"
            let rawLoc = pr?.firstChild(localName: "limLoc")?.attribute(localName: "val") ?? "undOvr"
            let limLoc = OMMLLimitLocation(rawValue: rawLoc) ?? .underOver
            let subNodes = isMathFlagOn(pr, "subHide") ? [] : childArg(element, "sub")
            let supNodes = isMathFlagOn(pr, "supHide") ? [] : childArg(element, "sup")
            return .nary(
                symbol: sym,
                sub: subNodes.isEmpty ? nil : subNodes,
                sup: supNodes.isEmpty ? nil : supNodes,
                body: childArg(element, "e"),
                limitLocation: limLoc
            )
        case "d":
            let dPr = element.firstChild(localName: "dPr")
            let beg = dPr?.firstChild(localName: "begChr")?.attribute(localName: "val") ?? "("
            let end = dPr?.firstChild(localName: "endChr")?.attribute(localName: "val") ?? ")"
            let sep = dPr?.firstChild(localName: "sepChr")?.attribute(localName: "val") ?? "|"
            let elems = element.children(localName: "e").map(parseChildren)
            return .delimiter(open: beg, close: end, separator: sep, elements: elems)
        case "m":
            let rows = element.children(localName: "mr").map { row in
                row.children(localName: "e").map(parseChildren)
            }
            return .matrix(rows: rows)
        case "eqArr":
            return .equationArray(equations: element.children(localName: "e").map(parseChildren))
        case "func":
            return .functionApply(name: childArg(element, "fName"), argument: childArg(element, "e"))
        case "limLow":
            return .limitLower(base: childArg(element, "e"), limit: childArg(element, "lim"))
        default:
            return .limitUpper(base: childArg(element, "e"), limit: childArg(element, "lim"))
        }
    }

    private static func parseDecoratorNode(_ element: SwiftOfficeCore.XMLElement) -> OMMLNode {
        switch element.localName {
        case "acc":
            let chr = element.firstChild(localName: "accPr")?
                .firstChild(localName: "chr")?.attribute(localName: "val") ?? "\u{0302}"
            return .accent(character: chr, base: childArg(element, "e"))
        case "bar":
            let rawPos = element.firstChild(localName: "barPr")?
                .firstChild(localName: "pos")?.attribute(localName: "val") ?? "top"
            return .bar(position: OMMLBarPosition(rawValue: rawPos) ?? .top, base: childArg(element, "e"))
        case "box":
            return .box(options: OMMLBoxOptions(isBordered: false), base: childArg(element, "e"))
        case "borderBox":
            let pr = element.firstChild(localName: "borderBoxPr")
            let opts = OMMLBoxOptions(
                isBordered: true,
                hidesTop: isMathFlagOn(pr, "hideTop"),
                hidesBottom: isMathFlagOn(pr, "hideBot"),
                hidesLeft: isMathFlagOn(pr, "hideLeft"),
                hidesRight: isMathFlagOn(pr, "hideRight"),
                hasHorizontalStrike: isMathFlagOn(pr, "strikeH"),
                hasVerticalStrike: isMathFlagOn(pr, "strikeV"),
                hasStrikeBottomLeftToTopRight: isMathFlagOn(pr, "strikeBLTR"),
                hasStrikeTopLeftToBottomRight: isMathFlagOn(pr, "strikeTLBR")
            )
            return .box(options: opts, base: childArg(element, "e"))
        case "groupChr":
            let pr = element.firstChild(localName: "groupChrPr")
            let chr = pr?.firstChild(localName: "chr")?.attribute(localName: "val") ?? "\u{23DF}"
            let rawPos = pr?.firstChild(localName: "pos")?.attribute(localName: "val") ?? "bot"
            let rawVert = pr?.firstChild(localName: "vertJc")?.attribute(localName: "val")
            return .groupChar(
                character: chr,
                position: OMMLGroupCharPosition(rawValue: rawPos) ?? .bottom,
                verticalJustification: rawVert.flatMap(OMMLGroupCharPosition.init(rawValue:)),
                base: childArg(element, "e")
            )
        default:
            let pr = element.firstChild(localName: "phantPr")
            let show = pr?.firstChild(localName: "show") != nil ? isMathFlagOn(pr, "show") : true
            let opts = OMMLPhantomOptions(isVisible: show,
                hasZeroWidth: isMathFlagOn(pr, "zeroWid"),
                hasZeroAscent: isMathFlagOn(pr, "zeroAsc"),
                hasZeroDescent: isMathFlagOn(pr, "zeroDesc")
            )
            return .phantom(options: opts, base: childArg(element, "e"))
        }
    }

    // MARK: - [OMMLNode] -> XML

    package static func serialize(_ nodes: [OMMLNode], isDisplay: Bool) -> SwiftOfficeCore.XMLElement {
        let oMath = SwiftOfficeCore.XMLElement("m:oMath", elements: nodes.map(serializeNode))
        if isDisplay {
            return SwiftOfficeCore.XMLElement("m:oMathPara", elements: [oMath])
        }
        return oMath
    }

    package static func serializeNode(_ node: OMMLNode) -> SwiftOfficeCore.XMLElement {
        switch node {
        case .run(let text, let style):
            return serializeRun(text: text, style: style)
        case .fraction, .superscript, .subscriptNode, .subSuperscript, .preSubSuperscript, .radical:
            return serializeScriptOrFraction(node)
        case .nary, .delimiter, .matrix, .equationArray, .functionApply, .limitLower, .limitUpper:
            return serializeStructureNode(node)
        case .accent, .bar, .box, .groupChar, .phantom:
            return serializeDecoratorNode(node)
        }
    }

    private static func wrap(_ tag: String, _ nodes: [OMMLNode]) -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement(tag, elements: nodes.map(serializeNode))
    }

    private static func valEl(_ tag: String, _ value: String) -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement(tag, [("m:val", value)])
    }

    private static func serializeRun(text: String, style: OMMLRunStyle) -> SwiftOfficeCore.XMLElement {
        var children: [SwiftOfficeCore.XMLElement] = []
        if style.isNormalText {
            // `m:nor` excludes `m:scr` and `m:sty`. Normal text is bold or italic as in any other run.
            children.append(SwiftOfficeCore.XMLElement("m:rPr", elements: [SwiftOfficeCore.XMLElement("m:nor")]))
            let isBold = style.isBold || style.styleCode == "b" || style.styleCode == "bi"
            let isItalic = style.isItalic == true || style.styleCode == "i" || style.styleCode == "bi"
            if isBold || isItalic {
                let marks = (isBold ? ["w:b"] : []) + (isItalic ? ["w:i"] : [])
                children.append(SwiftOfficeCore.XMLElement("w:rPr", elements: marks.map { SwiftOfficeCore.XMLElement($0) }))
            }
        } else {
            var rPrChildren: [SwiftOfficeCore.XMLElement] = []
            if let scr = style.script, !scr.isEmpty {
                rPrChildren.append(valEl("m:scr", scr))
            }
            if let sty = style.styleCode, !sty.isEmpty {
                rPrChildren.append(valEl("m:sty", sty))
            } else if style.isBold {
                rPrChildren.append(valEl("m:sty", style.isItalic == true ? "bi" : "b"))
            } else if style.isItalic == false {
                rPrChildren.append(valEl("m:sty", "p"))
            }
            if !rPrChildren.isEmpty {
                children.append(SwiftOfficeCore.XMLElement("m:rPr", elements: rPrChildren))
            }
        }
        children.append(SwiftOfficeCore.XMLElement("m:t", [("xml:space", "preserve")], text: text))
        return SwiftOfficeCore.XMLElement("m:r", elements: children)
    }

    private static func serializeScriptOrFraction(_ node: OMMLNode) -> SwiftOfficeCore.XMLElement {
        switch node {
        case .fraction(let num, let den, let type):
            var children: [SwiftOfficeCore.XMLElement] = []
            if type != .bar {
                children.append(SwiftOfficeCore.XMLElement("m:fPr", elements: [valEl("m:type", type.rawValue)]))
            }
            children.append(wrap("m:num", num))
            children.append(wrap("m:den", den))
            return SwiftOfficeCore.XMLElement("m:f", elements: children)
        case .superscript(let base, let sup):
            return SwiftOfficeCore.XMLElement("m:sSup", elements: [wrap("m:e", base), wrap("m:sup", sup)])
        case .subscriptNode(let base, let sub):
            return SwiftOfficeCore.XMLElement("m:sSub", elements: [wrap("m:e", base), wrap("m:sub", sub)])
        case .subSuperscript(let base, let sub, let sup):
            return SwiftOfficeCore.XMLElement("m:sSubSup", elements: [
                wrap("m:e", base), wrap("m:sub", sub), wrap("m:sup", sup)
            ])
        case .preSubSuperscript(let sub, let sup, let base):
            return SwiftOfficeCore.XMLElement("m:sPre", elements: [
                wrap("m:sub", sub), wrap("m:sup", sup), wrap("m:e", base)
            ])
        case .radical(let deg, let rad):
            if let deg, !deg.isEmpty {
                return SwiftOfficeCore.XMLElement("m:rad", elements: [wrap("m:deg", deg), wrap("m:e", rad)])
            }
            return SwiftOfficeCore.XMLElement("m:rad", elements: [
                SwiftOfficeCore.XMLElement("m:radPr", elements: [valEl("m:degHide", "1")]),
                SwiftOfficeCore.XMLElement("m:deg"),
                wrap("m:e", rad)
            ])
        default:
            return SwiftOfficeCore.XMLElement("m:r")
        }
    }

    static func normalizeSTChar(_ raw: String) -> String {
        if raw.unicodeScalars.count <= 1 { return raw }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.unicodeScalars.count <= 1 { return trimmed }
        if trimmed == "||" { return "\u{2016}" }
        let key = trimmed.hasPrefix("\\") ? String(trimmed.dropFirst()) : trimmed
        if key.unicodeScalars.count == 1 {
            return key == "|" ? "\u{2016}" : key
        }
        if let acc = OMMLLaTeXParser.accentChars[key], acc.unicodeScalars.count == 1 {
            return acc
        }
        let multiMap: [String: String] = [
            "Vert": "\u{2016}", "vert": "|",
            "lbrace": "{", "rbrace": "}",
            "lbrack": "[", "rbrack": "]",
            "langle": "⟨", "rangle": "⟩",
            "lfloor": "⌊", "rfloor": "⌋",
            "lceil": "⌈", "rceil": "⌉",
            "Uparrow": "⇑", "Downarrow": "⇓",
            "updownarrow": "↕", "Updownarrow": "⇕",
            "backslash": "\\", "slash": "/",
            "overbrace": "\u{23DE}", "underbrace": "\u{23DF}"
        ]
        if let mapped = multiMap[key] { return mapped }
        if let sym = OMMLLaTeXParser.symbolCommands[key], sym.unicodeScalars.count == 1 {
            return sym
        }
        return key.unicodeScalars.first.map(String.init) ?? ""
    }

    private static func charValEl(_ tag: String, _ value: String) -> SwiftOfficeCore.XMLElement {
        valEl(tag, normalizeSTChar(value))
    }

    private static func serializeStructureNode(_ node: OMMLNode) -> SwiftOfficeCore.XMLElement {
        switch node {
        case .nary(let sym, let sub, let sup, let body, let loc):
            let chr = normalizeSTChar(sym)
            var pr: [SwiftOfficeCore.XMLElement] = [
                valEl("m:chr", chr.isEmpty ? "∫" : chr),
                valEl("m:limLoc", loc.rawValue)
            ]
            if sub == nil || sub?.isEmpty == true { pr.append(valEl("m:subHide", "1")) }
            if sup == nil || sup?.isEmpty == true { pr.append(valEl("m:supHide", "1")) }
            return SwiftOfficeCore.XMLElement("m:nary", elements: [
                SwiftOfficeCore.XMLElement("m:naryPr", elements: pr),
                wrap("m:sub", sub ?? []),
                wrap("m:sup", sup ?? []),
                wrap("m:e", body)
            ])
        case .delimiter(let open, let close, let sep, let elems):
            let safeElems = elems.isEmpty ? [[]] : elems
            var dPr: [SwiftOfficeCore.XMLElement] = [charValEl("m:begChr", open)]
            if safeElems.count > 1 || sep != "|" {
                dPr.append(charValEl("m:sepChr", sep))
            }
            dPr.append(charValEl("m:endChr", close))
            return SwiftOfficeCore.XMLElement(
                "m:d",
                elements: [SwiftOfficeCore.XMLElement("m:dPr", elements: dPr)] + safeElems.map { wrap("m:e", $0) }
            )
        case .matrix(let rows):
            let safeRows = rows.isEmpty ? [[[]]] : rows.map { $0.isEmpty ? [[]] : $0 }
            let mrs = safeRows.map { row in
                SwiftOfficeCore.XMLElement("m:mr", elements: row.map { wrap("m:e", $0) })
            }
            return SwiftOfficeCore.XMLElement("m:m", elements: mrs)
        case .equationArray(let eqs):
            let safeEqs = eqs.isEmpty ? [[]] : eqs
            return SwiftOfficeCore.XMLElement("m:eqArr", elements: safeEqs.map { wrap("m:e", $0) })
        case .functionApply(let name, let arg):
            return SwiftOfficeCore.XMLElement("m:func", elements: [wrap("m:fName", name), wrap("m:e", arg)])
        case .limitLower(let base, let lim):
            return SwiftOfficeCore.XMLElement("m:limLow", elements: [wrap("m:e", base), wrap("m:lim", lim)])
        case .limitUpper(let base, let lim):
            return SwiftOfficeCore.XMLElement("m:limUpp", elements: [wrap("m:e", base), wrap("m:lim", lim)])
        default:
            return SwiftOfficeCore.XMLElement("m:r")
        }
    }

    private static func serializeDecoratorNode(_ node: OMMLNode) -> SwiftOfficeCore.XMLElement {
        switch node {
        case .accent(let chr, let base):
            let normChr = normalizeSTChar(chr)
            return SwiftOfficeCore.XMLElement("m:acc", elements: [
                SwiftOfficeCore.XMLElement("m:accPr", elements: [valEl("m:chr", normChr.isEmpty ? "\u{0302}" : normChr)]),
                wrap("m:e", base)
            ])
        case .bar(let pos, let base):
            return SwiftOfficeCore.XMLElement("m:bar", elements: [
                SwiftOfficeCore.XMLElement("m:barPr", elements: [valEl("m:pos", pos.rawValue)]),
                wrap("m:e", base)
            ])
        case .box(let opts, let base):
            guard opts.usesBorderBoxElement else {
                return SwiftOfficeCore.XMLElement("m:box", elements: [wrap("m:e", base)])
            }
            var pr: [SwiftOfficeCore.XMLElement] = []
            if opts.hidesTop { pr.append(valEl("m:hideTop", "1")) }
            if opts.hidesBottom { pr.append(valEl("m:hideBot", "1")) }
            if opts.hidesLeft { pr.append(valEl("m:hideLeft", "1")) }
            if opts.hidesRight { pr.append(valEl("m:hideRight", "1")) }
            if opts.hasHorizontalStrike { pr.append(valEl("m:strikeH", "1")) }
            if opts.hasVerticalStrike { pr.append(valEl("m:strikeV", "1")) }
            if opts.hasStrikeBottomLeftToTopRight { pr.append(valEl("m:strikeBLTR", "1")) }
            if opts.hasStrikeTopLeftToBottomRight { pr.append(valEl("m:strikeTLBR", "1")) }
            let head = pr.isEmpty ? [] : [SwiftOfficeCore.XMLElement("m:borderBoxPr", elements: pr)]
            return SwiftOfficeCore.XMLElement("m:borderBox", elements: head + [wrap("m:e", base)])
        case .groupChar(let chr, let pos, let vert, let base):
            let normChr = normalizeSTChar(chr)
            var pr: [SwiftOfficeCore.XMLElement] = [
                valEl("m:chr", normChr.isEmpty ? "\u{23DF}" : normChr),
                valEl("m:pos", pos.rawValue)
            ]
            if let vert { pr.append(valEl("m:vertJc", vert.rawValue)) }
            return SwiftOfficeCore.XMLElement("m:groupChr", elements: [
                SwiftOfficeCore.XMLElement("m:groupChrPr", elements: pr),
                wrap("m:e", base)
            ])
        case .phantom(let opts, let base):
            var pr: [SwiftOfficeCore.XMLElement] = [valEl("m:show", opts.isVisible ? "1" : "0")]
            if opts.hasZeroWidth { pr.append(valEl("m:zeroWid", "1")) }
            if opts.hasZeroAscent { pr.append(valEl("m:zeroAsc", "1")) }
            if opts.hasZeroDescent { pr.append(valEl("m:zeroDesc", "1")) }
            return SwiftOfficeCore.XMLElement("m:phant", elements: [
                SwiftOfficeCore.XMLElement("m:phantPr", elements: pr),
                wrap("m:e", base)
            ])
        default:
            return SwiftOfficeCore.XMLElement("m:r")
        }
    }

    // MARK: - Plain Text Linearization

    package static func plainText(_ nodes: [OMMLNode]) -> String {
        nodes.map(nodePlainText).joined()
    }

    private static func nodePlainText(_ node: OMMLNode) -> String {
        switch node {
        case .run(let text, _):
            return text
        case .fraction(let num, let den, let type):
            let lhs = plainText(num)
            let rhs = plainText(den)
            if type == .noBar { return "(\(lhs) ; \(rhs))" }
            let lWrap = lhs.count > 1 && lhs.contains(where: { "+- */=".contains($0) }) ? "(\(lhs))" : lhs
            let rWrap = rhs.count > 1 && rhs.contains(where: { "+- */=".contains($0) }) ? "(\(rhs))" : rhs
            return "\(lWrap)/\(rWrap)"
        case .superscript(let base, let sup):
            let s = plainText(sup)
            return "\(plainText(base))^\(s.count > 1 ? "(\(s))" : s)"
        case .subscriptNode(let base, let sub):
            let s = plainText(sub)
            return "\(plainText(base))_\(s.count > 1 ? "(\(s))" : s)"
        case .subSuperscript(let base, let sub, let sup):
            let sb = plainText(sub)
            let sp = plainText(sup)
            return "\(plainText(base))_\(sb.count > 1 ? "(\(sb))" : sb)^\(sp.count > 1 ? "(\(sp))" : sp)"
        case .preSubSuperscript(let sub, let sup, let base):
            return "_\(plainText(sub))^\(plainText(sup))\(plainText(base))"
        case .radical(let deg, let rad):
            let r = plainText(rad)
            if let deg, !deg.isEmpty { return "√[\(plainText(deg))](\(r))" }
            return "√(\(r))"
        default:
            return structureOrDecoratorPlainText(node)
        }
    }

    private static func structureOrDecoratorPlainText(_ node: OMMLNode) -> String {
        switch node {
        case .nary(let sym, let sub, let sup, let body, _):
            var prefix = sym
            if let sub, !sub.isEmpty { prefix += "_(\(plainText(sub)))" }
            if let sup, !sup.isEmpty { prefix += "^(\(plainText(sup)))" }
            let b = plainText(body)
            return b.isEmpty ? prefix : "\(prefix) \(b)"
        case .delimiter(let open, let close, let sep, let elems):
            let joiner = sep == "|" ? ", " : sep
            return "\(open)\(elems.map(plainText).joined(separator: joiner))\(close)"
        case .matrix(let rows):
            let rStr = rows.map { $0.map(plainText).joined(separator: ", ") }.joined(separator: "; ")
            return "[\(rStr)]"
        case .equationArray(let eqs):
            return eqs.map(plainText).joined(separator: "\n")
        case .functionApply(let fn, let arg):
            let fnText = plainText(fn)
            let argText = plainText(arg)
            if argText.isEmpty { return fnText }
            if arg.count == 1, case .delimiter(let o, let c, _, _) = arg[0], o == "(", c == ")" {
                return "\(fnText)\(argText)"
            }
            return "\(fnText)(\(argText))"
        case .limitLower(let base, let lim):
            let l = plainText(lim)
            return l.isEmpty ? plainText(base) : "\(plainText(base))_(\(l))"
        case .limitUpper(let base, let lim):
            let l = plainText(lim)
            return l.isEmpty ? plainText(base) : "\(plainText(base))^(\(l))"
        default:
            return decoratorPlainText(node)
        }
    }

    private static func decoratorPlainText(_ node: OMMLNode) -> String {
        switch node {
        case .accent(let chr, let base):
            return "\(plainText(base))\(chr)"
        case .bar(let pos, let base):
            return pos == .top ? "‾(\(plainText(base)))" : "_(\(plainText(base)))"
        case .box(_, let base), .phantom(_, let base):
            return plainText(base)
        case .groupChar(let chr, _, _, let base):
            return "\(plainText(base))\(chr)"
        default:
            return ""
        }
    }
}
