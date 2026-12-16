import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - WordPartReader Inlines, Runs, Fields, Fonts & Scoped Relationships

extension WordPartReader {
    struct ActiveComplexField {
        var instruction = ""
        var inResult = false
        var cachedText = ""
        var resultInlines: [WordInline] = []
        var firstFormat: WordRunFormat?
    }

    struct InlineCollectorState {
        var output: [WordInline] = []
        var fieldStack: [ActiveComplexField] = []
        var activeComments: [Int]

        init(activeComments: [Int] = []) {
            self.activeComments = activeComments
        }

        mutating func openComment(_ id: Int) {
            if !activeComments.contains(id) {
                activeComments.append(id)
            }
        }

        mutating func closeComment(_ id: Int) {
            activeComments.removeAll { $0 == id }
        }

        mutating func emit(_ inline: WordInline) {
            if !fieldStack.isEmpty {
                let idx = fieldStack.count - 1
                if fieldStack[idx].inResult {
                    fieldStack[idx].resultInlines.append(inline)
                    switch inline {
                    case .text(let r):
                        if fieldStack[idx].firstFormat == nil { fieldStack[idx].firstFormat = r.format }
                        fieldStack[idx].cachedText += r.text
                    case .tab:
                        fieldStack[idx].cachedText += "\t"
                    case .lineBreak, .columnBreak:
                        fieldStack[idx].cachedText += "\n"
                    default:
                        break
                    }
                }
            } else {
                output.append(inline)
            }
        }

        mutating func finalizeField(_ finished: ActiveComplexField, fallbackFormat: WordRunFormat) {
            if let hlinkTarget = WordPartReader.parseHyperlinkFieldTarget(finished.instruction) {
                for item in finished.resultInlines {
                    if case .text(var run) = item {
                        if run.link == nil { run.link = hlinkTarget }
                        emit(.text(run))
                    } else {
                        emit(item)
                    }
                }
                return
            }
            if let built = WordPartReader.makeField(
                instruction: finished.instruction,
                cached: finished.cachedText,
                format: finished.firstFormat ?? fallbackFormat
            ) {
                emit(.field(built))
            } else {
                for item in finished.resultInlines {
                    emit(item)
                }
            }
        }

        mutating func finalizeUnclosedFields() {
            while let field = fieldStack.popLast() {
                finalizeField(field, fallbackFormat: field.firstFormat ?? WordRunFormat())
            }
        }
    }

    func collectInlines(
        _ elements: [SwiftOfficeCore.XMLElement],
        link: String?,
        activeSDT: WordContentControlInfo?,
        inDeletion: Bool,
        state: inout InlineCollectorState
    ) throws(OfficeError) {
        let unwrapped = elements.flatMap {
            MarkupCompatibility.unwrap($0, inScopeNamespaces: inScopeNamespaces)
        }
        for element in unwrapped {
            switch element.localName {
            case "r":
                try run(element, link: link, activeSDT: activeSDT, inDeletion: inDeletion, state: &state)
            case "commentRangeStart":
                if let id = element.attribute(localName: "id").flatMap(Int.init) {
                    state.openComment(id)
                }
            case "commentRangeEnd":
                if let id = element.attribute(localName: "id").flatMap(Int.init) {
                    state.closeComment(id)
                }
            case "hyperlink":
                let target = resolveHyperlinkTarget(element, fallback: link)
                try collectInlines(
                    element.elementChildren, link: target, activeSDT: activeSDT, inDeletion: inDeletion, state: &state
                )
            case "fldSimple":
                try collectSimpleField(
                    element, link: link, activeSDT: activeSDT, inDeletion: inDeletion, state: &state
                )
            case "ins", "del":
                try collectRevision(
                    element,
                    isDeletion: element.localName == "del",
                    link: link,
                    activeSDT: activeSDT,
                    state: &state
                )
            case "ruby":
                if let ruby = parseRuby(element) { state.emit(.ruby(ruby)) }
            case "oMathPara", "oMath":
                state.emit(.math(makeMath(from: element)))
            case "sdt":
                let info = Self.parseSDTInfo(element.firstChild(localName: "sdtPr")) ?? activeSDT
                let children = element.firstChild(localName: "sdtContent")?.elementChildren ?? []
                try collectInlines(children, link: link, activeSDT: info, inDeletion: inDeletion, state: &state)
            case "pict", "object":
                state.emit(.preserved(makePreservedElement(from: element)))
            case "smartTag", "customXml", "moveTo", "dir", "bdo":
                try collectInlines(
                    element.elementChildren, link: link, activeSDT: activeSDT, inDeletion: inDeletion, state: &state
                )
            default:
                continue
            }
        }
    }

    private func resolveHyperlinkTarget(_ element: SwiftOfficeCore.XMLElement, fallback: String?) -> String? {
        let relID = element.attributes.first { attr in
            WordXML.isRelationshipAttribute(attr, inScopeNamespaces: inScopeNamespaces) && attr.localName == "id"
        }?.value ?? element[attribute: "r:id"]
        let extTarget = relID.flatMap { relationships[$0]?.target }
        let anchor = element.attribute(localName: "anchor")

        if let extTarget, !extTarget.isEmpty {
            if let anchor, !anchor.isEmpty, !extTarget.contains("#") {
                return "\(extTarget)#\(anchor)"
            }
            return extTarget
        }
        if let anchor, !anchor.isEmpty {
            return "#" + anchor
        }
        return fallback
    }

    private func collectSimpleField(
        _ element: SwiftOfficeCore.XMLElement,
        link: String?,
        activeSDT: WordContentControlInfo?,
        inDeletion: Bool,
        state: inout InlineCollectorState
    ) throws(OfficeError) {
        let instr = element.attribute(localName: "instr") ?? ""
        var subState = InlineCollectorState(activeComments: state.activeComments)
        try collectInlines(
            element.elementChildren, link: link, activeSDT: activeSDT, inDeletion: inDeletion, state: &subState
        )
        subState.finalizeUnclosedFields()
        state.activeComments = subState.activeComments
        if let hlinkTarget = Self.parseHyperlinkFieldTarget(instr) {
            for item in subState.output {
                if case .text(var r) = item {
                    if r.link == nil { r.link = hlinkTarget }
                    state.emit(.text(r))
                } else {
                    state.emit(item)
                }
            }
        } else {
            let cached = WordInline.plainText(of: subState.output)
            let firstFmt: WordRunFormat = {
                for item in subState.output {
                    if case .text(let r) = item { return r.format }
                }
                return WordRunFormat()
            }()
            if let field = Self.makeField(instruction: instr, cached: cached, format: firstFmt) {
                state.emit(.field(field))
            } else {
                for item in subState.output { state.emit(item) }
            }
        }
    }

    private func collectRevision(
        _ element: SwiftOfficeCore.XMLElement,
        isDeletion: Bool,
        link: String?,
        activeSDT: WordContentControlInfo?,
        state: inout InlineCollectorState
    ) throws(OfficeError) {
        let revID = element.attribute(localName: "id").flatMap(Int.init) ?? 0
        let author = element.attribute(localName: "author") ?? ""
        let date = WordXML.normalizedXSDateTime(element.attribute(localName: "date"))
        var subState = InlineCollectorState(activeComments: state.activeComments)
        try collectInlines(
            element.elementChildren, link: link, activeSDT: activeSDT, inDeletion: isDeletion, state: &subState
        )
        subState.finalizeUnclosedFields()
        state.activeComments = subState.activeComments
        let content = WordInline.coalescedTextRuns(subState.output)
        if !content.isEmpty {
            state.emit(.revision(WordInlineRevision(
                id: revID,
                type: isDeletion ? .deletion : .insertion,
                author: author,
                date: date,
                content: content
            )))
        }
    }

    private func run(
        _ element: SwiftOfficeCore.XMLElement,
        link: String?,
        activeSDT: WordContentControlInfo?,
        inDeletion: Bool,
        state: inout InlineCollectorState
    ) throws(OfficeError) {
        let format = runFormat(element.firstChild(localName: "rPr"), isHyperlink: link != nil)
        let children = element.elementChildren.flatMap {
            MarkupCompatibility.unwrap($0, inScopeNamespaces: inScopeNamespaces)
        }
        for child in children {
            try appendRunChild(
                child,
                format: format,
                link: link,
                activeSDT: activeSDT,
                inDeletion: inDeletion,
                state: &state
            )
        }
    }

    private func appendRunChild(
        _ child: SwiftOfficeCore.XMLElement,
        format: WordRunFormat,
        link: String?,
        activeSDT: WordContentControlInfo?,
        inDeletion: Bool,
        state: inout InlineCollectorState
    ) throws(OfficeError) {
        if Self.handleComplexFieldRunChild(child, fallbackFormat: format, state: &state) {
            return
        }

        func emitText(_ text: String) {
            state.emit(.text(WordRun(
                text,
                format: format,
                link: link,
                contentControl: activeSDT,
                commentIDs: state.activeComments
            )))
        }

        switch child.localName {
        case "t":
            if !inDeletion { emitText(child.textContent) }
        case "delText":
            if inDeletion { emitText(child.textContent) }
        case "tab", "ptab":
            state.emit(.tab)
        case "br":
            switch child.attribute(localName: "type") {
            case "page": state.emit(.pageBreak)
            case "column": state.emit(.columnBreak)
            default: state.emit(.lineBreak)
            }
        case "cr":
            state.emit(.lineBreak)
        case "noBreakHyphen":
            emitText("\u{2011}")
        case "softHyphen":
            emitText("\u{00AD}")
        case "footnoteReference", "endnoteReference", "commentReference",
             "commentRangeStart", "commentRangeEnd":
            appendReferenceOrCommentMarker(child, state: &state)
        default:
            try appendEmbeddedRunChild(child, state: &state)
        }
    }

    private static func handleComplexFieldRunChild(
        _ child: SwiftOfficeCore.XMLElement,
        fallbackFormat: WordRunFormat,
        state: inout InlineCollectorState
    ) -> Bool {
        switch child.localName {
        case "fldChar":
            switch child.attribute(localName: "fldCharType") {
            case "begin":
                state.fieldStack.append(ActiveComplexField(firstFormat: fallbackFormat))
            case "separate":
                if !state.fieldStack.isEmpty {
                    state.fieldStack[state.fieldStack.count - 1].inResult = true
                }
            case "end":
                if let finished = state.fieldStack.popLast() {
                    state.finalizeField(finished, fallbackFormat: fallbackFormat)
                }
            default:
                break
            }
            return true
        case "instrText", "delInstrText":
            if !state.fieldStack.isEmpty && !state.fieldStack[state.fieldStack.count - 1].inResult {
                state.fieldStack[state.fieldStack.count - 1].instruction += child.textContent
            }
            return true
        default:
            return false
        }
    }

    private func appendEmbeddedRunChild(
        _ child: SwiftOfficeCore.XMLElement,
        state: inout InlineCollectorState
    ) throws(OfficeError) {
        switch child.localName {
        case "drawing":
            if let drawingInline = try parseDrawing(child) { state.emit(drawingInline) }
        case "ruby":
            if let ruby = parseRuby(child) { state.emit(.ruby(ruby)) }
        case "pict", "object":
            state.emit(.preserved(makePreservedElement(from: child)))
        case "oMathPara", "oMath":
            state.emit(.math(makeMath(from: child)))
        default:
            break
        }
    }

    private func appendReferenceOrCommentMarker(
        _ child: SwiftOfficeCore.XMLElement,
        state: inout InlineCollectorState
    ) {
        guard let id = child.attribute(localName: "id").flatMap(Int.init) else { return }
        switch child.localName {
        case "footnoteReference":
            if id >= 0 { state.emit(.footnoteReference(id)) }
        case "endnoteReference":
            if id >= 0 { state.emit(.endnoteReference(id)) }
        case "commentReference":
            state.emit(.commentReference(id))
        case "commentRangeStart":
            state.openComment(id)
        case "commentRangeEnd":
            state.closeComment(id)
        default:
            break
        }
    }

    // MARK: - Preserved Subtrees & Math Builders

    func makeMath(from element: SwiftOfficeCore.XMLElement) -> WordMath {
        let nodes = OMMLSerializer.parse(element)
        let text = OMMLSerializer.plainText(nodes)
        let preserved = WordPreservedElement(
            elementName: element.localName,
            plainText: text,
            xml: element,
            relationships: captureRelationships(in: element)
        )
        return WordMath(
            text,
            isDisplay: element.localName == "oMathPara",
            nodes: nodes,
            preservedElement: preserved
        )
    }

    func makePreservedElement(from element: SwiftOfficeCore.XMLElement) -> WordPreservedElement {
        let text = WordPlainText.extractXMLText(element)
        return WordPreservedElement(
            elementName: element.localName,
            plainText: text,
            xml: element,
            relationships: captureRelationships(in: element)
        )
    }

    func captureRelationships(in element: SwiftOfficeCore.XMLElement) -> [PreservedRelationship] {
        var captured: [PreservedRelationship] = []
        var seen = Set<String>()

        func walk(_ el: SwiftOfficeCore.XMLElement, parentScope: [String: String]) {
            let localScope = MarkupCompatibility.collectNamespaces(on: el, inheriting: parentScope)
            for attr in el.attributes {
                guard WordXML.isRelationshipAttribute(attr, inScopeNamespaces: localScope),
                      let rel = relationships[attr.value],
                      seen.insert(rel.id).inserted else { continue }
                let normalizedTarget = rel.isExternal
                    ? rel.target
                    : OPCPackage.resolveTarget(rel.target, relativeTo: partPath)
                captured.append(PreservedRelationship(
                    oldId: rel.id,
                    type: rel.type,
                    target: normalizedTarget,
                    isExternal: rel.isExternal
                ))
            }
            for child in el.elementChildren {
                walk(child, parentScope: localScope)
            }
        }
        walk(element, parentScope: inScopeNamespaces)
        return captured
    }
}

// MARK: - Field Parsing & Formatting Helpers

extension WordPartReader {
    static func parseHyperlinkFieldTarget(_ instruction: String) -> String? {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let tokens = tokenizeFieldInstruction(trimmed)
        guard let first = tokens.first, first.uppercased() == "HYPERLINK" else { return nil }

        var url: String?
        var anchor: String?
        var idx = 1
        while idx < tokens.count {
            let tok = tokens[idx]
            if tok.lowercased() == "\\l", idx + 1 < tokens.count {
                anchor = tokens[idx + 1]
                idx += 2
            } else if tok.hasPrefix("\\") {
                idx += (idx + 1 < tokens.count && !tokens[idx + 1].hasPrefix("\\")) ? 2 : 1
            } else if url == nil {
                url = tok
                idx += 1
            } else {
                idx += 1
            }
        }

        if let url, !url.isEmpty, let anchor, !anchor.isEmpty {
            return "\(url)#\(anchor)"
        }
        if let url, !url.isEmpty { return url }
        if let anchor, !anchor.isEmpty { return "#\(anchor)" }
        return nil
    }

    private static func tokenizeFieldInstruction(_ raw: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        for ch in raw {
            if ch == "\"" {
                inQuotes.toggle()
                if !inQuotes && !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else if ch.isWhitespace && !inQuotes {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    static func makeField(instruction: String, cached: String, format: WordRunFormat) -> WordField? {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let upper = trimmed.uppercased()
        let firstToken = upper.split(whereSeparator: { $0.isWhitespace || $0 == "\\" }).first.map(String.init) ?? ""
        let cachedOpt = cached.isEmpty ? nil : cached

        switch firstToken {
        case "PAGE":
            return WordField(kind: .page, cachedResult: cachedOpt, format: format)
        case "NUMPAGES", "SECTIONPAGES":
            return WordField(kind: .numPages, cachedResult: cachedOpt, format: format)
        case "DATE", "TIME", "CREATEDATE", "SAVEDATE", "PRINTDATE":
            var dateFmt: String?
            if let atRange = trimmed.range(of: "\\@") {
                let after = trimmed[atRange.upperBound...].trimmingCharacters(in: .whitespaces)
                if after.first == "\"", let closeIdx = after.dropFirst().firstIndex(of: "\"") {
                    dateFmt = String(after[after.index(after: after.startIndex)..<closeIdx])
                } else {
                    dateFmt = after.split(whereSeparator: \.isWhitespace).first.map(String.init)
                }
            }
            return WordField(kind: .date(format: dateFmt), cachedResult: cachedOpt, format: format)
        case "TOC":
            var maxLevel = 3
            if let oRange = trimmed.range(of: "\\o") {
                let after = trimmed[oRange.upperBound...].trimmingCharacters(in: .whitespaces)
                let cleaned = after.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                let parts = cleaned.split(whereSeparator: { $0 == "-" || $0.isWhitespace || $0 == "\"" })
                if parts.count >= 2, let parsed = Int(parts[1]), (1...9).contains(parsed) {
                    maxLevel = parsed
                }
            }
            return WordField(kind: .toc(maxLevel: maxLevel), cachedResult: cachedOpt, format: format)
        case "HYPERLINK":
            return nil
        default:
            return WordField(kind: .custom(trimmed), cachedResult: cachedOpt, format: format)
        }
    }

    private func parseRuby(_ rubyElement: SwiftOfficeCore.XMLElement) -> WordRuby? {
        let rtEl = rubyElement.firstChild(localName: "rt")
        let baseEl = rubyElement.firstChild(localName: "rubyBase")
        let phonetic = (rtEl?.children(localName: "r") ?? []).flatMap { $0.children(localName: "t") }
            .map(\.textContent).joined()
        let baseRuns = baseEl?.children(localName: "r") ?? []
        let base = baseRuns.flatMap { $0.children(localName: "t") }.map(\.textContent).joined()
        guard !base.isEmpty else { return nil }
        let baseFmt = runFormat(baseRuns.first?.firstChild(localName: "rPr"))
        var rtFontSize: Double?
        if let hps = rubyElement.firstChild(localName: "rubyPr")?
            .firstChild(localName: "hps")?.attribute(localName: "val").flatMap(Double.init), hps > 0 {
            rtFontSize = hps / 2
        } else if let rtSz = rtEl?.children(localName: "r").first?.firstChild(localName: "rPr")?
            .firstChild(localName: "sz")?.attribute(localName: "val").flatMap(Double.init), rtSz > 0 {
            rtFontSize = rtSz / 2
        }
        return WordRuby(base: base, phonetic: phonetic, format: baseFmt, phoneticFontSize: rtFontSize)
    }

    // MARK: - Formatting Helpers

    static func alignment(_ value: String) -> WordAlignment? {
        switch value {
        case "left", "start": .left
        case "center": .center
        case "right", "end": .right
        case "both", "distribute", "lowKashida", "mediumKashida", "highKashida", "thaiDistribute": .justify
        default: nil
        }
    }

    static func parseTextDirection(_ raw: String) -> WordTextDirection? {
        switch raw {
        case "bt-lr", "btLr", "lr-bt", "lrBt":
            return .bottomToTopLeftToRight
        case "tb-rl", "tbRl":
            return .topToBottomRightToLeft
        case "lr-tb", "lrTb":
            return .leftToRightTopToBottom
        case "lr-tb-v", "lrTbV":
            return .leftToRightTopToBottomRotated
        case "tb-rl-v", "tbRlV":
            return .topToBottomRightToLeftRotated
        case "tb-lr-v", "tbLrV":
            return .topToBottomLeftToRightRotated
        default:
            return nil
        }
    }

    static func parseFontSlots(_ fonts: SwiftOfficeCore.XMLElement) -> WordFontSlots {
        WordFontSlots(
            ascii: fonts.attribute(localName: "ascii"),
            hAnsi: fonts.attribute(localName: "hAnsi"),
            eastAsia: fonts.attribute(localName: "eastAsia"),
            cs: fonts.attribute(localName: "cs"),
            asciiTheme: fonts.attribute(localName: "asciiTheme"),
            hAnsiTheme: fonts.attribute(localName: "hAnsiTheme"),
            eastAsiaTheme: fonts.attribute(localName: "eastAsiaTheme"),
            cstheme: fonts.attribute(localName: "cstheme")
        )
    }

    static func parseFonts(
        _ fonts: SwiftOfficeCore.XMLElement,
        theme: WordThemeMap
    ) -> WordParsedFontInfo {
        let slots = parseFontSlots(fonts)
        let latin = slots.ascii
            ?? slots.hAnsi
            ?? theme.resolveThemeFont(slots.asciiTheme ?? slots.hAnsiTheme)
        let ea = slots.eastAsia
            ?? theme.resolveThemeFont(slots.eastAsiaTheme)
        let cs = slots.cs
            ?? theme.resolveThemeFont(slots.cstheme)
        return WordParsedFontInfo(latin: latin, eastAsian: ea, complexScript: cs, slots: slots)
    }

    static func parseLineSpacing(
        _ spacing: SwiftOfficeCore.XMLElement
    ) -> (spacing: Double?, rule: WordLineSpacingRule?) {
        let rule = spacing.attribute(localName: "lineRule") ?? "auto"
        guard let line = spacing.attribute(localName: "line").flatMap(Double.init), line > 0 else {
            return (nil, nil)
        }
        switch rule {
        case "exact":
            return (line / 20, .exact)
        case "atLeast":
            return (line / 20, .atLeast)
        default:
            return (line / 240, nil)
        }
    }

    func runFormat(_ rPr: SwiftOfficeCore.XMLElement?, isHyperlink: Bool = false) -> WordRunFormat {
        guard let rPr else { return WordRunFormat() }
        var format = WordRunFormat()
        if let rStyle = rPr.firstChild(localName: "rStyle")?.attribute(localName: "val"), !rStyle.isEmpty {
            let isDefaultHlink = isHyperlink && (rStyle == "Hyperlink" || rStyle == styles.idByName["hyperlink"])
            if !isDefaultHlink {
                format.styleID = rStyle
            }
        }
        func on(_ name: String) -> Bool { rPr.firstChild(localName: name).map { WordXML.isOn($0) } ?? false }
        format.bold = on("b")
        format.italic = on("i")
        let singleStrike = on("strike")
        let doubleStrike = on("dstrike")
        format.strikethrough = singleStrike || doubleStrike
        format.doubleStrikethrough = doubleStrike
        format.smallCaps = on("smallCaps")
        format.allCaps = on("caps")
        format.isRightToLeft = on("rtl")

        if let underline = rPr.firstChild(localName: "u") {
            let rawVal = underline.attribute(localName: "val") ?? "single"
            format.underline = rawVal != "none"
            if let mapped = WordUnderlineStyle(rawValue: rawVal), mapped != .single, mapped != .none {
                format.underlineStyle = mapped
            }
            format.underlineColor = theme.resolveColor(underline, valAttribute: "color")
        }
        if let fonts = rPr.firstChild(localName: "rFonts") {
            let parsed = Self.parseFonts(fonts, theme: theme)
            format.fontName = parsed.latin
            if let ea = parsed.eastAsian, ea != parsed.latin {
                format.eastAsianFontName = ea
            }
            if let cs = parsed.complexScript, cs != parsed.latin {
                format.complexScriptFontName = cs
            }
            format.rawFontSlots = parsed.slots.isEmpty ? nil : parsed.slots
        }
        if let size = rPr.firstChild(localName: "sz")?.attribute(localName: "val").flatMap(Double.init), size > 0 {
            format.fontSize = size / 2
        }
        if let colorEl = rPr.firstChild(localName: "color") {
            format.color = theme.resolveColor(colorEl)
        }
        if let highlight = rPr.firstChild(localName: "highlight")?.attribute(localName: "val") {
            format.highlightColor = WordXML.highlightHex[highlight]
        } else if let shd = rPr.firstChild(localName: "shd") {
            format.highlightColor = theme.resolveColor(shd, valAttribute: "fill", prefix: "fill")
        }
        if let spacingTwips = rPr.firstChild(localName: "spacing")?.points("val"), spacingTwips != 0 {
            format.characterSpacing = spacingTwips
        }
        switch rPr.firstChild(localName: "vertAlign")?.attribute(localName: "val") {
        case "superscript": format.verticalPosition = .superscript
        case "subscript": format.verticalPosition = .subscript
        default: break
        }
        return format
    }
}
