import Foundation
import SwiftOfficeCore

/// Preserves Word-only markup when all changes are plain text substitutions.
/// Simultaneous single-pass matching via `TemplateReplacementPlan` prevents cascading replacements,
/// descending into `<w:txbxContent>` inside `<w:drawing>` (`<mc:Choice>`) and `<w:pict>` (`<mc:Fallback>`),
/// skipping field instructions (`<w:instrText>`) and deleted text (`<w:delText>`), deduplicating shared
/// header/footer parts, and expanding `\n` and `\t` into `<w:br/>` and `<w:tab/>` while preserving `<w:rPr>`.
struct WordSubstitution: Sendable {
    let plan: TemplateReplacementPlan
    /// Expected counts by story role, or by canonical path for headers and footers.
    var matches: [String: Int] = [:]
    private let sortedUTF8Entries: [(key: [UInt8], value: [UInt8])]

    static let skippedContainerNames: Set<String> = [
        "pPr", "rPr", "tblPr", "trPr", "tcPr", "sdtPr", "sectPr",
        "del", "moveFrom", "instrText", "delInstrText", "delText",
        "oMathParaPr", "ctrlPr", "argPr", "fPr", "sSupPr", "sSubPr",
        "sSubSupPr", "sPrePr", "radPr", "naryPr", "dPr", "mPr",
        "eqArrPr", "funcPr", "accPr", "barPr", "boxPr", "borderBoxPr",
        "limLowPr", "limUppPr", "groupChrPr", "phantPr"
    ]

    static let stretchBreakNames: Set<String> = [
        "tab", "ptab", "cr", "br", "fldChar",
        "footnoteReference", "endnoteReference", "commentReference"
    ]

    static let subScopeNames: Set<String> = [
        "ins", "fldSimple", "ruby", "rt", "rubyBase", "oMath", "oMathPara"
    ]

    init(replacements: [String: String]) {
        let filtered = replacements.filter { !$0.key.isEmpty }
        self.plan = TemplateReplacementPlan(filtered)
        self.sortedUTF8Entries = filtered
            .sorted { lhs, rhs in
                if lhs.key.utf8.count != rhs.key.utf8.count {
                    return lhs.key.utf8.count > rhs.key.utf8.count
                }
                return lhs.key < rhs.key
            }
            .map { (Array($0.key.utf8), Array($0.value.utf8)) }
    }

    static func text(of element: SwiftOfficeCore.XMLElement) -> String? {
        switch element.localName {
        case "t" where element.prefix != "a": element.textContent
        case "noBreakHyphen": "\u{2011}"
        case "softHyphen": "\u{00AD}"
        default: nil
        }
    }

    func apply(to root: inout SwiftOfficeCore.XMLElement) -> Int {
        guard !plan.isEmpty else { return 0 }
        return patchTree(&root)
    }

    // MARK: - Recursive DOM and Textbox Traversal

    private func patchTree(_ element: inout SwiftOfficeCore.XMLElement) -> Int {
        let local = element.localName
        if Self.skippedContainerNames.contains(local) {
            return 0
        }
        if local == "p" || local == "oMath" || local == "oMathPara" {
            return patchParagraphOrMath(&element)
        }
        if local == "drawing" || local == "pict" || local == "object" {
            return patchDrawingTextboxes(&element)
        }
        var total = 0
        for idx in element.children.indices {
            if case .element(var child) = element.children[idx] {
                total += patchTree(&child)
                element.children[idx] = .element(child)
            }
        }
        return total
    }

    private func patchDrawingTextboxes(_ element: inout SwiftOfficeCore.XMLElement) -> Int {
        if element.localName == "txbxContent" {
            var total = 0
            for idx in element.children.indices {
                if case .element(var child) = element.children[idx] {
                    total += patchTree(&child)
                    element.children[idx] = .element(child)
                }
            }
            return total
        }
        var total = 0
        for idx in element.children.indices {
            if case .element(var child) = element.children[idx] {
                total += patchDrawingTextboxes(&child)
                element.children[idx] = .element(child)
            }
        }
        return total
    }

    // MARK: - Paragraph / Math Span Patching

    private func patchParagraphOrMath(_ container: inout SwiftOfficeCore.XMLElement) -> Int {
        var totalMatches = 0
        var hasNestedDrawing = false
        var spanMatches = 0
        var text: [String] = []
        var result: [String] = []
        /// The instructions of the fields around the place, and which of them have begun their result.
        var fields: [(instruction: String, inResult: Bool)] = []

        func flush() {
            guard !text.isEmpty else { return }
            result += replace(text, count: &spanMatches)
            text.removeAll(keepingCapacity: true)
        }

        /// The model holds the result of a link as text like the text around it, so a match can reach into it.
        func passFieldCharacter(_ el: SwiftOfficeCore.XMLElement) {
            var isLink = false
            switch el.attribute(localName: "fldCharType") {
            case "begin":
                fields.append(("", false))
                return
            case "separate":
                if let field = fields.last { isLink = WordPartReader.parseHyperlinkFieldTarget(field.instruction) != nil }
                if !fields.isEmpty { fields[fields.count - 1].inResult = true }
            default:
                if let field = fields.popLast() { isLink = WordPartReader.parseHyperlinkFieldTarget(field.instruction) != nil }
            }
            if !isLink { flush() }
        }

        func collect(_ el: SwiftOfficeCore.XMLElement) {
            let local = el.localName
            if let value = Self.text(of: el) {
                let isInstruction = fields.last?.inResult == false
                if isInstruction { flush() }
                text.append(value)
                if isInstruction { flush() }
            } else if local == "drawing" || local == "pict" || local == "object" {
                hasNestedDrawing = true
                flush()
            } else if local == "fldChar" {
                passFieldCharacter(el)
            } else if local == "instrText", let field = fields.last, !field.inResult {
                fields[fields.count - 1].instruction += el.textContent
            } else if Self.skippedContainerNames.contains(local) {
                return
            } else if Self.stretchBreakNames.contains(local) {
                flush()
            } else if local == "fldSimple", WordPartReader.parseHyperlinkFieldTarget(el.attribute(localName: "instr") ?? "") != nil {
                for case .element(let child) in el.children { collect(child) }
            } else if local == "AlternateContent" || local == "Choice" || local == "Fallback"
                        || Self.subScopeNames.contains(local) {
                flush()
                for case .element(let child) in el.children { collect(child) }
                flush()
            } else {
                for case .element(let child) in el.children { collect(child) }
            }
        }

        for case .element(let child) in container.children { collect(child) }
        flush()

        // Patch any `<w:txbxContent>` inside drawings/VML shapes only when present in this paragraph.
        if hasNestedDrawing {
            totalMatches += patchNestedDrawings(in: &container)
        }
        guard spanMatches > 0 else { return totalMatches }

        var cursor = 0
        updateParagraphNodes(in: &container, results: result, cursor: &cursor)
        return totalMatches + spanMatches
    }

    private func patchNestedDrawings(in element: inout SwiftOfficeCore.XMLElement) -> Int {
        let local = element.localName
        if Self.skippedContainerNames.contains(local) {
            return 0
        }
        if local == "drawing" || local == "pict" || local == "object" {
            return patchDrawingTextboxes(&element)
        }
        var total = 0
        for idx in element.children.indices {
            if case .element(var child) = element.children[idx] {
                total += patchNestedDrawings(in: &child)
                element.children[idx] = .element(child)
            }
        }
        return total
    }

    private func updateParagraphNodes(
        in element: inout SwiftOfficeCore.XMLElement,
        results: [String],
        cursor: inout Int
    ) {
        let local = element.localName
        if Self.skippedContainerNames.contains(local)
            || Self.stretchBreakNames.contains(local)
            || local == "drawing" || local == "pict" || local == "object" {
            return
        }

        if local == "r" && element.prefix != "m" {
            updateWordRun(&element, results: results, cursor: &cursor)
            return
        }

        if let original = Self.text(of: element) {
            let value = results[cursor]
            cursor += 1
            if !value.isExactly(original) {
                element.name = (element.prefix.map { $0 + ":" } ?? "") + "t"
                element.children = value.isEmpty ? [] : [.text(value)]
                element[attribute: "xml:space"] = "preserve"
            }
            return
        }

        for idx in element.children.indices {
            if case .element(var child) = element.children[idx] {
                updateParagraphNodes(in: &child, results: results, cursor: &cursor)
                element.children[idx] = .element(child)
            }
        }
    }

    private func updateWordRun(
        _ runElement: inout SwiftOfficeCore.XMLElement,
        results: [String],
        cursor: inout Int
    ) {
        let tagPrefix = runElement.prefix.map { "\($0):" } ?? ""
        var updatedChildren: [SwiftOfficeCore.XMLChild] = []
        updatedChildren.reserveCapacity(runElement.children.count)

        for node in runElement.children {
            guard case .element(var child) = node else {
                updatedChildren.append(node)
                continue
            }
            if let original = Self.text(of: child) {
                let value = results[cursor]
                cursor += 1
                if value.isExactly(original) {
                    updatedChildren.append(.element(child))
                } else if !Self.containsControlBreak(value) {
                    child.name = (child.prefix.map { $0 + ":" } ?? "") + "t"
                    child.children = value.isEmpty ? [] : [.text(value)]
                    child[attribute: "xml:space"] = "preserve"
                    updatedChildren.append(.element(child))
                } else {
                    updatedChildren += Self.expandControlBreaks(value, prefix: tagPrefix)
                }
            } else {
                updateParagraphNodes(in: &child, results: results, cursor: &cursor)
                updatedChildren.append(.element(child))
            }
        }
        runElement.children = updatedChildren
    }

    private static func containsControlBreak(_ value: String) -> Bool {
        var copy = value
        return copy.withUTF8 { buf in
            for b in buf {
                // Tab, line feed, vertical tab, form feed and carriage return.
                if (0x09...0x0D).contains(b) { return true }
                if b >= 0xC2 {
                    return value.contains(where: { $0.isNewline || $0 == "\t" })
                }
            }
            return false
        }
    }

    private static func expandControlBreaks(
        _ value: String,
        prefix: String
    ) -> [SwiftOfficeCore.XMLChild] {
        var nodes: [SwiftOfficeCore.XMLChild] = []
        var segment = ""
        func flushSegment() {
            guard !segment.isEmpty else { return }
            nodes.append(.element(SwiftOfficeCore.XMLElement(
                "\(prefix)t",
                [("xml:space", "preserve")],
                text: segment
            )))
            segment.removeAll(keepingCapacity: true)
        }

        for ch in value {
            switch ch {
            case "\t":
                flushSegment()
                nodes.append(.element(SwiftOfficeCore.XMLElement("\(prefix)tab")))
            case _ where ch.isNewline:
                flushSegment()
                nodes.append(.element(SwiftOfficeCore.XMLElement("\(prefix)br")))
            default:
                segment.append(ch)
            }
        }
        flushSegment()
        return nodes
    }

    // MARK: - Longest-Match Span Replacer

    func replace(_ strings: [String], count: inout Int) -> [String] {
        guard !strings.isEmpty, !plan.isEmpty else { return strings }
        if strings.count == 1 {
            let (updated, c) = plan.apply(to: strings[0])
            count += c
            return [updated]
        }

        let combined = strings.joined()
        guard !combined.isEmpty else { return strings }
        let (_, probeCount) = plan.apply(to: combined)
        guard probeCount > 0 else { return strings }

        var combinedBytes: [UInt8] = []
        var owner: [Int] = []
        combinedBytes.reserveCapacity(combined.utf8.count)
        owner.reserveCapacity(combined.utf8.count)

        for (runIndex, runText) in strings.enumerated() {
            let utf8Count = runText.utf8.count
            combinedBytes.append(contentsOf: runText.utf8)
            owner.append(contentsOf: repeatElement(runIndex, count: utf8Count))
        }

        var output = Array(repeating: [UInt8](), count: strings.count)
        var cursor = 0
        let total = combinedBytes.count

        while cursor < total {
            var matchedEntry: (key: [UInt8], value: [UInt8])?
            for entry in sortedUTF8Entries {
                let keyLen = entry.key.count
                if cursor + keyLen <= total,
                   combinedBytes[cursor..<(cursor + keyLen)].elementsEqual(entry.key) {
                    matchedEntry = entry
                    break
                }
            }
            if let matchedEntry {
                output[owner[cursor]].append(contentsOf: matchedEntry.value)
                cursor += matchedEntry.key.count
                count += 1
            } else {
                output[owner[cursor]].append(combinedBytes[cursor])
                cursor += 1
            }
        }

        return output.map { String(decoding: $0, as: UTF8.self) }
    }
}

extension WordDocument {
    func isUnmodifiedSinceImport() -> Bool {
        guard let imported = importedSnapshot?.snapshot else { return false }
        return WordContentSnapshot(from: self).isAsRead(imported)
    }

    func patchedSource(limits: SecurityLimits) throws(OfficeError) -> OPCPackage? {
        guard let sourcePackage,
              canSurgicallyPatchSource,
              !substitutions.isEmpty,
              let expected = expectedPostSubstitutionSnapshot?.snapshot,
              WordContentSnapshot(from: self).isAsRead(expected) else {
            return nil
        }

        var package = try OPCPackage(data: sourcePackage, limits: limits)
        let mainPath = try WordReader.mainDocumentPath(
            in: package,
            allowMacros: true
        )
        try WordPartRole.separate(in: &package, mainPath: mainPath, limits: limits)
        var stories = [(mainPath, "document", "document")]
        var seen = Set<String>()
        for rel in package.relationships(for: mainPath) {
            guard let role = WordPartRole(rel), role.isStory else { continue }
            let path = OPCPackage.resolveTarget(rel.target, relativeTo: mainPath)
            let key = role == .header || role == .footer ? OPCPackage.canonicalKey(path) : role.rawValue
            if seen.insert(key).inserted { stories.append((path, key, role.rootName)) }
        }

        var repairedCanons: Set<String> = []
        var remaining = substitutions.map(\.matches)
        for (partPath, key, name) in stories {
            guard var xml = try package.xmlPart(partPath, limits: limits),
                  xml.root.localName == name, WordSchema.isWordRoot(xml.root) else { return nil }
            // Patch every alternative, but compare the model with the branch the reader selects.
            var visible = MarkupCompatibility.unwrap(xml.root).first
            if visible == xml.root { visible = nil }
            var partModified = false
            for index in substitutions.indices {
                let matches = substitutions[index].apply(to: &xml.root)
                let expectedMatches = remaining[index].removeValue(forKey: key) ?? 0
                if var selected = visible {
                    guard substitutions[index].apply(to: &selected) == expectedMatches else { return nil }
                    visible = selected
                } else if matches != expectedMatches {
                    return nil
                }
                if matches > 0 { partModified = true }
            }
            if let visible, visible != MarkupCompatibility.unwrap(xml.root).first { return nil }
            let repaired = WordConformance.repairRoot(&xml.root, isSettings: false)
            repairedCanons.insert(OPCPackage.canonicalKey(OPCPackage.normalizePartPath(partPath)))
            if partModified || repaired {
                try package.setXMLPart(partPath, contentType: nil, document: xml)
            }
        }
        guard remaining.allSatisfy(\.isEmpty) else { return nil }
        try WordConformance.repair(&package, mainPath: mainPath, limits: limits, skipping: repairedCanons)
        try package.repairChartReferences(keepsFileLinks: true, limits: limits)
        return package
    }
}

// MARK: - Placeholders

extension WordDocument {
    /// The distinct `{{name}}` tokens in reading order, as they are written.
    package func placeholders() -> [String] {
        var scopes: [String] = []
        for sec in sections {
            for hdr in [sec.firstPageHeader, sec.header, sec.evenPageHeader].compactMap({ $0 }) {
                WordPlaceholders.collectScopes(in: hdr, into: &scopes)
            }
        }
        for sec in sections {
            WordPlaceholders.collectScopes(in: sec.blocks, into: &scopes)
        }
        for sec in sections {
            for ftr in [sec.firstPageFooter, sec.footer, sec.evenPageFooter].compactMap({ $0 }) {
                WordPlaceholders.collectScopes(in: ftr, into: &scopes)
            }
        }
        for note in footnotes { WordPlaceholders.collectScopes(in: note.blocks, into: &scopes) }
        for note in endnotes { WordPlaceholders.collectScopes(in: note.blocks, into: &scopes) }
        for comment in comments { WordPlaceholders.collectScopes(in: comment.blocks, into: &scopes) }

        var seen = Set<String>()
        return scopes.flatMap(WordPlaceholders.tokens).filter { seen.insert($0).inserted }
    }
}

package enum WordPlaceholders {
    /// The tokens in a text. Braces that never close hide none of those after them.
    package static func tokens(in text: String) -> [String] {
        var tokens: [String] = []
        var rest = text[...]
        while let end = rest.range(of: "}}") {
            let before = rest[..<end.lowerBound]
            rest = rest[end.upperBound...]
            guard let start = before.range(of: "{{", options: .backwards) else { continue }
            let name = before[start.upperBound...]
            if !name.contains(where: \.isNewline), !name.allSatisfy(\.isWhitespace) { tokens.append("{{" + name + "}}") }
        }
        return tokens
    }

    /// The texts of `blocks` that placeholders and `replaceText(_:)` see, each without a break.
    static func scopes(in blocks: [WordBlock]) -> [String] {
        var scopes: [String] = []
        collectScopes(in: blocks, into: &scopes)
        return scopes
    }

    fileprivate static func collectScopes(in blocks: [WordBlock], into scopes: inout [String]) {
        for block in blocks {
            switch block {
            case .pageBreak:
                break
            case .preserved(let node):
                collectXMLScopes(in: node.xml, into: &scopes)
            case .paragraph(let para):
                collectInlineScopes(in: para.content, into: &scopes)
            case .table(let tbl):
                for row in tbl.rows {
                    for cell in row.cells { collectScopes(in: cell.blocks, into: &scopes) }
                }
            }
        }
    }

    private static func collectInlineScopes(in content: [WordInline], into scopes: inout [String]) {
        var stretch = ""
        func flush() {
            if !stretch.isEmpty {
                scopes.append(stretch)
                stretch.removeAll(keepingCapacity: true)
            }
        }
        for inline in content {
            switch inline {
            case .text(let run):
                stretch += run.text
            case .field(let field):
                flush()
                if let cached = field.cachedResult, !cached.isEmpty { scopes.append(cached) }
            case .ruby(let ruby):
                flush()
                if !ruby.phonetic.isEmpty { scopes.append(ruby.phonetic) }
                if !ruby.base.isEmpty { scopes.append(ruby.base) }
            case .revision(let rev) where rev.type == .insertion:
                flush()
                collectInlineScopes(in: rev.content, into: &scopes)
            case .shape(let shape):
                flush()
                collectScopes(in: shape.textBlocks, into: &scopes)
            case .math(let math):
                flush()
                if let preserved = math.preservedElement {
                    collectXMLScopes(in: preserved.xml, into: &scopes)
                } else if !math.nodes.isEmpty {
                    collectMathScopes(in: math.nodes, into: &scopes)
                } else if !math.text.isEmpty {
                    scopes.append(math.text)
                }
            case .preserved(let node):
                flush()
                collectXMLScopes(in: node.xml, into: &scopes)
            default:
                flush()
            }
        }
        flush()
    }

    private static func collectMathScopes(in nodes: [OMMLNode], into scopes: inout [String]) {
        for node in nodes {
            switch node {
            case .run(let txt, _):
                if !txt.isEmpty { scopes.append(txt) }
            case .fraction(let n, let d, _):
                collectMathScopes(in: n, into: &scopes); collectMathScopes(in: d, into: &scopes)
            case .superscript(let b, let p), .subscriptNode(let b, let p),
                 .limitLower(let b, let p), .limitUpper(let b, let p), .functionApply(let b, let p):
                collectMathScopes(in: b, into: &scopes); collectMathScopes(in: p, into: &scopes)
            case .subSuperscript(let b, let s, let p), .preSubSuperscript(let s, let p, let b):
                collectMathScopes(in: b, into: &scopes)
                collectMathScopes(in: s, into: &scopes)
                collectMathScopes(in: p, into: &scopes)
            case .radical(let deg, let rad):
                if let deg { collectMathScopes(in: deg, into: &scopes) }
                collectMathScopes(in: rad, into: &scopes)
            case .nary(_, let sub, let sup, let body, _):
                if let sub { collectMathScopes(in: sub, into: &scopes) }
                if let sup { collectMathScopes(in: sup, into: &scopes) }
                collectMathScopes(in: body, into: &scopes)
            case .delimiter(_, _, _, let elems), .equationArray(let elems):
                for el in elems { collectMathScopes(in: el, into: &scopes) }
            case .matrix(let rows):
                for row in rows { for cell in row { collectMathScopes(in: cell, into: &scopes) } }
            case .accent(_, let b), .bar(_, let b), .box(_, let b), .groupChar(_, _, _, let b), .phantom(_, let b):
                collectMathScopes(in: b, into: &scopes)
            }
        }
    }

    private static func collectXMLScopes(in element: SwiftOfficeCore.XMLElement, into scopes: inout [String]) {
        var current = ""
        func flush() {
            if !current.isEmpty {
                scopes.append(current)
                current.removeAll(keepingCapacity: true)
            }
        }
        func walk(_ el: SwiftOfficeCore.XMLElement) {
            let local = el.localName
            if WordSubstitution.skippedContainerNames.contains(local) { return }
            if let text = WordSubstitution.text(of: el) {
                current += text
            } else if WordSubstitution.stretchBreakNames.contains(local) {
                flush()
            } else if local == "p" || local == "tc" || local == "tr" || local == "txbxContent"
                        || local == "AlternateContent" || local == "Choice" || local == "Fallback"
                        || local == "drawing" || local == "pict" || local == "object"
                        || WordSubstitution.subScopeNames.contains(local) {
                flush()
                el.elementChildren.forEach(walk)
                flush()
            } else {
                el.elementChildren.forEach(walk)
            }
        }
        walk(element)
        flush()
    }
}
