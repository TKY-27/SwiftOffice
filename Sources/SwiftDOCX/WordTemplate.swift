import Foundation
import SwiftOfficeCore

/// Preserves Word-only markup when all changes are plain text substitutions.
/// Simultaneous single-pass matching via `TemplateReplacementPlan` prevents cascading replacements,
/// descending into `<w:txbxContent>` inside `<w:drawing>` (`<mc:Choice>`) and `<w:pict>` (`<mc:Fallback>`),
/// skipping field instructions (`<w:instrText>`) and deleted text (`<w:delText>`), deduplicating shared
/// header/footer parts, and expanding `\n` and `\t` into `<w:br/>` and `<w:tab/>` while preserving `<w:rPr>`.
struct WordSubstitution: Sendable {
    let replacements: [String: String]
    let plan: TemplateReplacementPlan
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
        "tab", "ptab", "cr", "br", "noBreakHyphen", "fldChar",
        "footnoteReference", "endnoteReference", "commentReference"
    ]

    static let subScopeNames: Set<String> = [
        "ins", "fldSimple", "ruby", "rt", "rubyBase", "oMath", "oMathPara"
    ]

    init(replacements: [String: String]) {
        let filtered = replacements.filter { !$0.key.isEmpty }
        self.replacements = filtered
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

    init(target: String, replacement: String) {
        self.init(replacements: [target: replacement])
    }

    func apply(to root: inout SwiftOfficeCore.XMLElement) -> Int {
        guard !plan.isEmpty else { return 0 }
        return patchTree(&root)
    }

    // MARK: - Recursive DOM & Textbox Traversal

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

        // First recursively patch any `<w:txbxContent>` inside drawings/VML shapes within this paragraph
        totalMatches += patchNestedDrawings(in: &container)

        var spanMatches = 0
        var text: [String] = []
        var result: [String] = []

        func flush() {
            guard !text.isEmpty else { return }
            result += replace(text, count: &spanMatches)
            text.removeAll(keepingCapacity: true)
        }

        func collect(_ el: SwiftOfficeCore.XMLElement) {
            let local = el.localName
            if local == "t" && el.prefix != "a" {
                text.append(el.textContent)
            } else if Self.skippedContainerNames.contains(local)
                        || local == "drawing" || local == "pict" || local == "object" {
                if local == "drawing" || local == "pict" || local == "object" {
                    flush()
                }
            } else if Self.stretchBreakNames.contains(local) {
                flush()
            } else if local == "AlternateContent" || local == "Choice" || local == "Fallback"
                        || Self.subScopeNames.contains(local) {
                flush()
                el.elementChildren.forEach(collect)
                flush()
            } else {
                el.elementChildren.forEach(collect)
            }
        }

        container.elementChildren.forEach(collect)
        flush()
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

        if local == "t" && element.prefix != "a" {
            let value = results[cursor]
            cursor += 1
            if value != element.textContent {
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
        let tagPrefix = runElement.prefix.map { "\($0):" } ?? "w:"
        var updatedChildren: [SwiftOfficeCore.XMLChild] = []
        updatedChildren.reserveCapacity(runElement.children.count)

        for node in runElement.children {
            guard case .element(var child) = node else {
                updatedChildren.append(node)
                continue
            }
            if child.localName == "t" && child.prefix != "a" {
                let value = results[cursor]
                cursor += 1
                if value == child.textContent {
                    updatedChildren.append(.element(child))
                } else if !value.contains(where: { $0.isNewline || $0 == "\t" }) {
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
            case "\n", "\r\n", "\r":
                flushSegment()
                nodes.append(.element(SwiftOfficeCore.XMLElement("\(prefix)br")))
            default:
                segment.append(ch)
            }
        }
        flushSegment()
        return nodes
    }

    // MARK: - Simultaneous Longest-Match Span Replacer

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
        return WordContentSnapshot(from: self) == imported
    }

    func patchedSource(limits: SecurityLimits) throws(OfficeError) -> Data? {
        guard let sourcePackage,
              canSurgicallyPatchSource,
              !substitutions.isEmpty,
              let expected = expectedPostSubstitutionSnapshot?.snapshot,
              WordContentSnapshot(from: self) == expected else {
            return nil
        }

        var package = try OPCPackage(data: sourcePackage, limits: limits)
        let mainPath = try WordReader.mainDocumentPath(
            in: package,
            allowMacroAndTemplateVariants: true
        )
        var xmlPaths = [mainPath]
        var xmlPathSet: Set<String> = [mainPath]
        for rel in package.relationships(for: mainPath)
        where !rel.isExternal && Self.isPatchableMainDocumentRelType(rel.type) {
            let target = OPCPackage.resolveTarget(rel.target, relativeTo: mainPath)
            if xmlPathSet.insert(target).inserted {
                xmlPaths.append(target)
            }
        }

        for partPath in xmlPaths {
            guard var xml = try package.xmlPart(partPath, limits: limits) else { continue }
            var partModified = false
            for edit in substitutions where edit.apply(to: &xml.root) > 0 {
                partModified = true
            }
            if partModified {
                try package.setXMLPart(partPath, contentType: nil, document: xml)
            }
        }
        return try package.serialize(limits: limits)
    }

    private static func isPatchableMainDocumentRelType(_ type: String) -> Bool {
        type.hasSuffix("/header") || type.hasSuffix("/footer")
            || type.hasSuffix("/footnotes") || type.hasSuffix("/endnotes")
            || type.hasSuffix("/comments")
    }
}

// MARK: - Public WordTemplate Engine

/// High-fidelity WordprocessingML template engine backed by single-pass surgical XML patching.
public struct WordTemplate: Sendable {
    public struct Placeholder: Sendable, Hashable {
        public let name: String
        public let token: String

        public init(name: String, token: String) {
            self.name = name
            self.token = token
        }
    }

    public var document: WordDocument

    public init(document: WordDocument) {
        self.document = document
    }

    public init(
        data: Data,
        limits: SecurityLimits = .standard,
        allowMacroAndTemplateVariants: Bool = true
    ) throws(OfficeError) {
        self.document = try WordDocument(
            data: data,
            limits: limits,
            allowMacroAndTemplateVariants: allowMacroAndTemplateVariants
        )
    }

    public init(
        contentsOf url: URL,
        limits: SecurityLimits = .standard,
        allowMacroAndTemplateVariants: Bool = true
    ) throws(OfficeError) {
        self.document = try WordDocument(
            contentsOf: url,
            limits: limits,
            allowMacroAndTemplateVariants: allowMacroAndTemplateVariants
        )
    }

    /// Discovers all delimited placeholders (default `{{NAME}}`) across body, tables, shapes,
    /// headers, footers, footnotes, endnotes, and comments in reading order, preserving the
    /// exact matched token string (including interior whitespace such as `"{{ NAME }}"`).
    public func placeholders(prefix: String = "{{", suffix: String = "}}") -> [Placeholder] {
        let allMatches = scanAllPlaceholderMatches(prefix: prefix, suffix: suffix)
        var found: [Placeholder] = []
        var seen = Set<String>()
        for match in allMatches where seen.insert(match.name).inserted {
            found.append(Placeholder(name: match.name, token: match.token))
        }
        return found
    }

    /// Renders a new `WordDocument` by substituting placeholders simultaneously without cascading.
    /// Values may contain raw placeholder keys (`"NAME"`) or delimited tokens (`"{{NAME}}"` / `"{{ NAME }}"`).
    public func render(
        _ values: [String: String],
        prefix: String = "{{",
        suffix: String = "}}"
    ) -> WordDocument {
        guard !prefix.isEmpty, !suffix.isEmpty else { return document }
        let allMatches = scanAllPlaceholderMatches(prefix: prefix, suffix: suffix)
        var tokensByName: [String: [String]] = [:]
        for match in allMatches {
            tokensByName[match.name, default: []].append(match.token)
        }

        var mapping: [String: String] = [:]
        var fallbackByName: [String: String] = [:]
        for (key, value) in values where !key.isEmpty {
            if key.hasPrefix(prefix) && key.hasSuffix(suffix) && key.count > prefix.count + suffix.count {
                mapping[key] = value
                let inner = String(key.dropFirst(prefix.count).dropLast(suffix.count))
                    .trimmingCharacters(in: .whitespaces)
                if !inner.isEmpty, fallbackByName[inner] == nil {
                    fallbackByName[inner] = value
                }
            } else {
                let trimmed = key.trimmingCharacters(in: .whitespaces)
                mapping["\(prefix)\(key)\(suffix)"] = value
                if !trimmed.isEmpty {
                    mapping["\(prefix)\(trimmed)\(suffix)"] = value
                    fallbackByName[trimmed] = value
                }
            }
        }
        for (name, val) in fallbackByName {
            for tok in tokensByName[name] ?? [] where mapping[tok] == nil {
                mapping[tok] = val
            }
            let padded = "\(prefix) \(name) \(suffix)"
            if mapping[padded] == nil {
                mapping[padded] = val
            }
        }

        var copy = document
        _ = copy.replaceText(mapping)
        return copy
    }

    private func scanAllPlaceholderMatches(prefix: String, suffix: String) -> [Placeholder] {
        guard !prefix.isEmpty, !suffix.isEmpty else { return [] }
        var scopes: [String] = []
        for sec in document.sections {
            for hdr in [sec.firstPageHeader, sec.header, sec.evenPageHeader].compactMap({ $0 }) {
                Self.collectScopes(in: hdr, into: &scopes)
            }
        }
        for sec in document.sections {
            Self.collectScopes(in: sec.blocks, into: &scopes)
        }
        for sec in document.sections {
            for ftr in [sec.firstPageFooter, sec.footer, sec.evenPageFooter].compactMap({ $0 }) {
                Self.collectScopes(in: ftr, into: &scopes)
            }
        }
        for note in document.footnotes { Self.collectScopes(in: note.blocks, into: &scopes) }
        for note in document.endnotes { Self.collectScopes(in: note.blocks, into: &scopes) }
        for comment in document.comments { Self.collectScopes(in: comment.blocks, into: &scopes) }

        var matches: [Placeholder] = []
        for scope in scopes where !scope.isEmpty {
            Self.scanMatches(in: scope, prefix: prefix, suffix: suffix, into: &matches)
        }
        return matches
    }

    private static func scanMatches(
        in text: String,
        prefix: String,
        suffix: String,
        into matches: inout [Placeholder]
    ) {
        var searchStart = text.startIndex
        while let openRange = text.range(of: prefix, range: searchStart..<text.endIndex) {
            let afterOpen = openRange.upperBound
            guard let closeRange = text.range(of: suffix, range: afterOpen..<text.endIndex) else {
                break
            }
            let nextPossibleOpen = text.index(after: openRange.lowerBound)
            if nextPossibleOpen < closeRange.lowerBound,
               let nestedOpen = text.range(of: prefix, range: nextPossibleOpen..<closeRange.lowerBound) {
                searchStart = nestedOpen.lowerBound
                continue
            }
            let innerSlice = text[afterOpen..<closeRange.lowerBound]
            if innerSlice.contains(where: \.isNewline) {
                searchStart = afterOpen
                continue
            }
            let rawName = innerSlice.trimmingCharacters(in: .whitespaces)
            if rawName.isEmpty {
                searchStart = closeRange.upperBound
                continue
            }
            let exactToken = String(text[openRange.lowerBound..<closeRange.upperBound])
            matches.append(Placeholder(name: rawName, token: exactToken))
            searchStart = closeRange.upperBound
        }
    }

    private static func collectScopes(in blocks: [WordBlock], into scopes: inout [String]) {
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
            if local == "t" && el.prefix != "a" {
                current += el.textContent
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
