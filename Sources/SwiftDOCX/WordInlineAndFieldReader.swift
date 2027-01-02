import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - WordPartReader Inlines, Runs, Fields, Fonts and Scoped Relationships

extension WordPartReader {
    struct ActiveComplexField {
        var instruction = ""
        var inResult = false
        var isLocked = false
        var cachedText = ""
        var resultInlines: [WordInline] = []
        var firstFormat: WordRunFormat?
        let beginFormat: WordRunFormat
        /// The runs before the result.
        var code: [SwiftOfficeCore.XMLElement] = []
    }

    struct InlineCollectorState {
        var output: [WordInline] = []
        var fieldStack: [ActiveComplexField] = []
        var activeComments: [Int]
        /// Word nests two, a deletion in an insertion. Each level takes several kilobytes of stack.
        static let maxRevisionDepth = 16
        var revisionDepth = 0

        let token: WordImportToken

        init(activeComments: [Int] = [], token: WordImportToken) {
            self.activeComments = activeComments
            self.token = token
        }

        /// Keeps `child` for the fields whose instruction it belongs to.
        mutating func recordCode(_ child: SwiftOfficeCore.XMLElement, properties: SwiftOfficeCore.XMLElement?, from level: Int = 0) {
            // The end belongs to the fields around the one that it ends. The writer adds the end of that one.
            let isEnd = child.localName == "fldChar" && child.attribute(localName: "fldCharType") == "end"
            let fields = level..<max(level, fieldStack.count - (isEnd ? 1 : 0))
            guard !fields.isEmpty else { return }
            var child = child
            if child.localName == "delInstrText" { child.name = "w:instrText" }
            WordFieldMarkup.removeNumber(from: &child)
            let run = SwiftOfficeCore.XMLElement("w:r", elements: (properties.map { [$0] } ?? []) + [child])
            for index in fields where !fieldStack[index].inResult { fieldStack[index].code.append(run) }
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
                        if r.format.isHidden != true {
                            if fieldStack[idx].firstFormat == nil || fieldStack[idx].firstFormat?.isHidden == true {
                                fieldStack[idx].firstFormat = r.format
                            }
                            fieldStack[idx].cachedText += r.text
                        } else if fieldStack[idx].firstFormat == nil {
                            fieldStack[idx].firstFormat = r.format
                        }
                    case .tab:
                        fieldStack[idx].cachedText += "\t"
                    case .lineBreak, .columnBreak, .pageBreak:
                        fieldStack[idx].cachedText += "\n"
                    case .field(let field):
                        fieldStack[idx].cachedText += field.cachedResult ?? ""
                    case .math, .ruby, .shape, .preserved, .revision:
                        fieldStack[idx].cachedText += WordInline.plainText(of: [inline])
                    case .image, .commentReference, .footnoteReference, .endnoteReference, .chart:
                        break
                    }
                }
            } else {
                output.append(inline)
            }
        }

        mutating func finalizeField(_ finished: ActiveComplexField) {
            if let hlinkTarget = WordPartReader.parseHyperlinkFieldTarget(finished.instruction) {
                for item in finished.resultInlines {
                    if case .text(var run) = item {
                        if run.hyperlink == nil { run.hyperlink = hlinkTarget }
                        emit(.text(run))
                    } else {
                        emit(item)
                    }
                }
                return
            }
            if var built = WordPartReader.makeField(
                instruction: finished.instruction,
                cached: finished.cachedText,
                format: finished.firstFormat ?? finished.beginFormat
            ) {
                built.sourceField.value = WordFieldSource(
                    built, instruction: finished.instruction, isLocked: finished.isLocked, code: finished.code, token: token
                )
                emit(.field(built))
            } else {
                for item in finished.resultInlines {
                    emit(item)
                }
            }
        }

        mutating func finalizeUnclosedFields() {
            while let field = fieldStack.popLast() {
                finalizeField(field)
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
        // Runs resolve what they hold themselves, and drawings remember what was around them.
        for element in elements.flatMap({ Self.unwrappedShallowly($0, inScopeNamespaces: inScopeNamespaces) }) {
            switch element.localName {
            case "r":
                try run(element, link: link, activeSDT: activeSDT, inDeletion: inDeletion, state: &state)
            case "commentRangeStart":
                if let id = element.attribute(localName: "id").flatMap(Int.init) {
                    try package.meter?.countCommentLinks(state.activeComments.count)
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
            case "ins", "del", "moveTo", "moveFrom":
                try collectRevision(
                    element,
                    isDeletion: element.localName == "del" || element.localName == "moveFrom",
                    link: link,
                    activeSDT: activeSDT,
                    state: &state
                )
            case "ruby":
                if let ruby = parseRuby(element) { state.emit(.ruby(ruby)) }
            case "oMathPara", "oMath":
                state.emit(.math(makeMath(from: element)))
            case "sdt":
                let info = parseSDTInfo(element, parent: activeSDT)
                let children = element.firstChild(localName: "sdtContent")?.elementChildren ?? []
                // Nothing in the model could carry a control without content, such as one bound to an empty title.
                let isFilled = children.contains { child in
                    child.localName != "r" || child.elementChildren.contains { $0.localName != "rPr" }
                }
                guard isFilled else {
                    state.emit(.preserved(makePreservedElement(from: element)))
                    continue
                }
                try collectInlines(children, link: link, activeSDT: info, inDeletion: inDeletion, state: &state)
            case "pict", "object":
                state.emit(.preserved(makePreservedElement(from: element, isDrawing: true)))
            case "smartTag", "customXml", "dir", "bdo":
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
        var subState = InlineCollectorState(activeComments: state.activeComments, token: token)
        subState.revisionDepth = state.revisionDepth
        try collectInlines(
            element.elementChildren, link: link, activeSDT: activeSDT, inDeletion: inDeletion, state: &subState
        )
        subState.finalizeUnclosedFields()
        state.activeComments = subState.activeComments
        if let hlinkTarget = Self.parseHyperlinkFieldTarget(instr) {
            for item in subState.output {
                if case .text(var r) = item {
                    if r.hyperlink == nil { r.hyperlink = hlinkTarget }
                    state.emit(.text(r))
                } else {
                    state.emit(item)
                }
            }
        } else {
            let cached = WordInline.plainText(of: subState.output)
            let firstFmt: WordRunFormat = {
                var fallbackHidden: WordRunFormat?
                for item in subState.output {
                    if case .text(let r) = item {
                        if r.format.isHidden != true { return r.format }
                        if fallbackHidden == nil { fallbackHidden = r.format }
                    }
                }
                return fallbackHidden ?? WordRunFormat()
            }()
            if var field = Self.makeField(instruction: instr, cached: cached, format: firstFmt) {
                var code = element
                code.children = element.children(localName: "fldData").map { .element($0) }
                field.sourceField.value = WordFieldSource(
                    field, instruction: instr, isLocked: Self.isLocked(element), code: [code], token: token
                )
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
        var subState = InlineCollectorState(activeComments: state.activeComments, token: token)
        subState.revisionDepth = state.revisionDepth + 1
        guard subState.revisionDepth <= InlineCollectorState.maxRevisionDepth else {
            throw .limitExceeded("Tracked changes are nested more than \(InlineCollectorState.maxRevisionDepth) levels deep")
        }
        try collectInlines(
            element.elementChildren, link: link, activeSDT: activeSDT, inDeletion: isDeletion, state: &subState
        )
        subState.finalizeUnclosedFields()
        state.activeComments = subState.activeComments
        let content = WordInline.coalescedTextRuns(subState.output)
        if !content.isEmpty {
            var revision = WordInlineRevision(
                id: revID, type: isDeletion ? .deletion : .insertion, author: author, content: content
            )
            revision.timestamp = WordTimestamp(element.attribute(localName: "date"))
            state.emit(.revision(revision))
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
        let properties = element.firstChild(localName: "rPr")
        let scope = MarkupCompatibility.collectNamespaces(on: element, inheriting: inScopeNamespaces)
        let children = element.elementChildren.flatMap { child in
            MarkupCompatibility.unwrap(child, inScopeNamespaces: scope).map { (content: $0, source: child) }
        }
        for (child, wrapped) in children {
            let level = state.fieldStack.count
            state.recordCode(child, properties: properties)
            defer { if state.fieldStack.count > level { state.recordCode(child, properties: properties, from: level) } }
            if child.localName == "drawing" {
                var run = element
                run.children = ((properties.map { [$0] } ?? []) + [wrapped]).map { .element($0) }
                if let drawing = try parseDrawing(child, in: run) { state.emit(drawing) }
                continue
            }
            if Self.opaqueRunContent.contains(child.localName) {
                state.emit(opaqueRun(child, properties: properties))
                continue
            }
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

    /// Run content without a model of its own, kept as a run with its formatting.
    private static let opaqueRunContent: Set<String> = [
        "sym", "pgNum", "dayShort", "monthShort", "yearShort", "dayLong", "monthLong", "yearLong", "contentPart"
    ]

    private func opaqueRun(_ child: SwiftOfficeCore.XMLElement, properties: SwiftOfficeCore.XMLElement?) -> WordInline {
        let symbol = child.attribute(localName: "char").flatMap { UInt32($0, radix: 16) }.flatMap(UnicodeScalar.init)
        let letter = symbol.flatMap { SymbolFont.unicode($0, font: child.attribute(localName: "font")) }
        let run = SwiftOfficeCore.XMLElement("w:r", elements: (properties.map { [$0] } ?? []) + [child])
        var node = WordPreservedElement(
            plainText: letter.map(String.init) ?? "",
            xml: run, relationships: captureRelationships(in: run)
        )
        node.origin.value = origins.next()
        node.namespaces.value = inScopeNamespaces
        return .preserved(node)
    }

    private func appendRunChild(
        _ child: SwiftOfficeCore.XMLElement,
        format: WordRunFormat,
        link: String?,
        activeSDT: WordContentControlInfo?,
        inDeletion: Bool,
        state: inout InlineCollectorState
    ) throws(OfficeError) {
        try package.meter?.countCommentLinks(state.activeComments.count)
        if Self.handleComplexFieldRunChild(child, fallbackFormat: format, state: &state) {
            return
        }

        func emitText(_ text: String) {
            var run = WordRun(
                text,
                format: format,
                hyperlink: link,
                contentControl: activeSDT,
                commentIDs: state.activeComments
            )
            run.readComments = WordReadComments.origin(of: run.commentIDs, readBy: token)
            state.emit(.text(run))
        }

        switch child.localName {
        case "t":
            emitText(child.textContent) // `w:moveFrom` keeps its text in `w:t`, unlike `w:del`.
        case "delText":
            if inDeletion { emitText(child.textContent) }
        case "tab", "ptab":
            // `.tab` has no formatting; keep the run when the tab draws a line, as in fill-in forms.
            if format.isUnderlined == true { emitText("\t") } else { state.emit(.tab) }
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

    private static func isLocked(_ field: SwiftOfficeCore.XMLElement) -> Bool {
        ["1", "true", "on"].contains(field.attribute(localName: "fldLock") ?? "")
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
                state.fieldStack.append(ActiveComplexField(isLocked: isLocked(child), beginFormat: fallbackFormat))
            case "separate":
                if !state.fieldStack.isEmpty {
                    state.fieldStack[state.fieldStack.count - 1].inResult = true
                }
            case "end":
                if let finished = state.fieldStack.popLast() {
                    state.finalizeField(finished)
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
        case "ruby":
            if let ruby = parseRuby(child) { state.emit(.ruby(ruby)) }
        case "pict", "object":
            state.emit(.preserved(makePreservedElement(from: child, isDrawing: true)))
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
        var reference = WordReference(id, readBy: token)
        if ["1", "true", "on"].contains(child.attribute(localName: "customMarkFollows")) { reference.hasOwnMark.value = true }
        switch child.localName {
        case "footnoteReference":
            if id >= 0 { state.emit(.footnoteReference(reference)) }
        case "endnoteReference":
            if id >= 0 { state.emit(.endnoteReference(reference)) }
        case "commentReference":
            state.emit(.commentReference(reference))
        case "commentRangeStart":
            state.openComment(id)
        case "commentRangeEnd":
            state.closeComment(id)
        default:
            break
        }
    }

    // MARK: - Preserved Subtrees and Math Builders

    func makeMath(from element: SwiftOfficeCore.XMLElement) -> WordMath {
        let nodes = OMMLSerializer.parse(element)
        let text = OMMLSerializer.plainText(nodes)
        var preserved = WordPreservedElement(plainText: text, xml: element, relationships: captureRelationships(in: element))
        preserved.origin.value = origins.next()
        preserved.namespaces.value = inScopeNamespaces
        return WordMath(text, isDisplay: element.localName == "oMathPara", nodes: nodes, preservedElement: preserved)
    }

    func makePreservedElement(from element: SwiftOfficeCore.XMLElement, isDrawing: Bool = false) -> WordPreservedElement {
        let text = WordPlainText.extractXMLText(element)
        var node = WordPreservedElement(
            elementName: element.localName,
            plainText: text,
            xml: element,
            relationships: captureRelationships(in: element)
        )
        node.origin.value = origins.next()
        node.namespaces.value = inScopeNamespaces
        if isDrawing { node.drawing.value = WordKeptDrawing(self) }
        return node
    }

    func captureRelationships(in element: SwiftOfficeCore.XMLElement) -> [PreservedRelationship] {
        Self.captureRelationships(
            in: element, partPath: partPath, relationships: relationships, inScopeNamespaces: inScopeNamespaces
        )
    }

    static func captureRelationships(
        in element: SwiftOfficeCore.XMLElement,
        partPath: String,
        relationships: [String: OPCRelationship],
        inScopeNamespaces: [String: String]
    ) -> [PreservedRelationship] {
        var captured: [PreservedRelationship] = []
        var seen = Set<String>()

        func walk(_ el: SwiftOfficeCore.XMLElement, parentScope: [String: String]) {
            let localScope = MarkupCompatibility.collectNamespaces(on: el, inheriting: parentScope)
            for attr in el.attributes {
                guard WordXML.isRelationshipAttribute(attr, inScopeNamespaces: localScope),
                      let rel = relationships[attr.value],
                      seen.insert(rel.id).inserted else { continue }
                var normalizedTarget = rel.target
                var fragment: String?
                if !rel.isExternal {
                    let path = OPCPackage.resolveTarget(rel.target, relativeTo: partPath)
                    normalizedTarget = path
                    if let hash = rel.target.firstIndex(of: "#") {
                        let suffix = String(rel.target[hash...])
                        if OPCPackage.canonicalPartKey(path) == OPCPackage.canonicalPartKey(partPath) {
                            normalizedTarget = suffix
                        } else {
                            fragment = suffix
                        }
                    }
                }
                captured.append(PreservedRelationship(
                    oldId: rel.id,
                    type: rel.type,
                    target: normalizedTarget,
                    fragment: fragment,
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

// MARK: - Field Parsing and Formatting Helpers

extension WordField {
    package static func parseHyperlinkFieldTarget(_ instruction: String) -> String? {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let tokens = tokenizeFieldInstruction(trimmed)
        guard tokens.first?.text.uppercased() == "HYPERLINK" else { return nil }

        var url: String?
        var anchor: String?
        var idx = 1
        while idx < tokens.count {
            let token = tokens[idx]
            idx += 1
            guard token.isSwitch else {
                if url == nil { url = token.text }
                continue
            }
            let flag = token.text.lowercased()
            if flag == "\\n" || flag == "\\m" || flag == "\\h" { continue }
            if idx < tokens.count, !tokens[idx].isSwitch {
                if flag == "\\l" { anchor = tokens[idx].text }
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

    private static func tokenizeFieldInstruction(_ raw: String) -> [(text: String, isSwitch: Bool)] {
        var tokens: [(text: String, isSwitch: Bool)] = []
        var current = ""
        var inQuotes = false
        func finishToken() {
            if !current.isEmpty || inQuotes {
                tokens.append((current, !inQuotes && current.hasPrefix("\\")))
                current = ""
            }
        }
        for ch in raw {
            if ch == "\"" {
                finishToken()
                inQuotes.toggle()
            } else if ch.isWhitespace && !inQuotes {
                finishToken()
            } else {
                current.append(ch)
            }
        }
        finishToken()
        return tokens
    }
}

extension WordPartReader {
    static func parseHyperlinkFieldTarget(_ instruction: String) -> String? {
        WordField.parseHyperlinkFieldTarget(instruction)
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
        case "NUMPAGES":
            return WordField(kind: .numPages, cachedResult: cachedOpt, format: format)
        case "DATE", "TIME":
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
        case "both", "distribute", "lowKashida", "mediumKashida", "highKashida", "thaiDistribute": .justified
        default: nil
        }
    }

    static func parseTextDirection(_ raw: String) -> WordTextDirection? {
        switch OPCPackage.transitionalTextDirection(raw) {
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
            complexScript: fonts.attribute(localName: "cs"),
            asciiTheme: fonts.attribute(localName: "asciiTheme"),
            hAnsiTheme: fonts.attribute(localName: "hAnsiTheme"),
            eastAsiaTheme: fonts.attribute(localName: "eastAsiaTheme"),
            complexScriptTheme: fonts.attribute(localName: "cstheme")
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
        let cs = slots.complexScript
            ?? theme.resolveThemeFont(slots.complexScriptTheme)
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
        var format = WordRunFormat()
        guard let rPr else {
            if isHyperlink {
                format.source.value = WordRunFormatSource(
                    properties: [], original: format, isHyperlink: true, token: origins.token
                )
            }
            return format
        }
        if let rStyle = rPr.firstChild(localName: "rStyle")?.attribute(localName: "val"), !rStyle.isEmpty {
            let isDefaultHlink = isHyperlink && (rStyle == "Hyperlink" || rStyle == styles.idByName["hyperlink"])
            if !isDefaultHlink {
                format.styleID = rStyle
            }
        }
        func toggle(_ name: String) -> Bool? { rPr.firstChild(localName: name).map { WordXML.isOn($0) } }
        format.isBold = toggle("b")
        format.isItalic = toggle("i")
        format.isDoubleStrikethrough = toggle("dstrike")
        format.isStrikethrough = format.isDoubleStrikethrough == true ? true : toggle("strike")
        format.isSmallCaps = toggle("smallCaps")
        format.isAllCaps = toggle("caps")
        format.isRightToLeft = toggle("rtl")
        format.isHidden = toggle("vanish")

        if let underline = rPr.firstChild(localName: "u") {
            let rawVal = underline.attribute(localName: "val") ?? "single"
            format.isUnderlined = rawVal != "none"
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
        if let highlightColor = rPr.firstChild(localName: "highlight")?.attribute(localName: "val") {
            format.highlightColor = WordXML.highlightHex[highlightColor].map(OfficeColor.hex)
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
        format.source.value = WordRunFormatSource(
            properties: rPr.elementChildren, original: format, isHyperlink: isHyperlink, token: origins.token,
            previous: rPr.firstChild(localName: "rPrChange").map {
                runFormat($0.firstChild(localName: "rPr"), isHyperlink: isHyperlink)
            }
        )
        return format
    }
}
