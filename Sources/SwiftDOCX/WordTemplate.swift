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

    private static let skippedContainerNames: Set<String> = [
        "pPr", "rPr", "tblPr", "trPr", "tcPr", "sdtPr", "sectPr",
        "del", "moveFrom", "instrText", "delInstrText", "delText",
        "oMathParaPr", "ctrlPr", "argPr", "fPr", "sSupPr", "sSubPr",
        "sSubSupPr", "sPrePr", "radPr", "naryPr", "dPr", "mPr",
        "eqArrPr", "funcPr", "accPr", "barPr", "boxPr", "borderBoxPr",
        "limLowPr", "limUppPr", "groupChrPr", "phantPr"
    ]

    private static let stretchBreakNames: Set<String> = [
        "tab", "ptab", "cr", "br", "noBreakHyphen", "fldChar",
        "footnoteReference", "endnoteReference", "commentReference"
    ]

    private static let subScopeNames: Set<String> = [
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
        let fullText = document.extractPlainText(options: WordTextOptions(
            includeHeadersAndFooters: true,
            includeFootnotesAndEndnotes: true,
            includeComments: true
        ))
        var matches: [Placeholder] = []
        var searchStart = fullText.startIndex

        while let openRange = fullText.range(of: prefix, range: searchStart..<fullText.endIndex) {
            let afterOpen = openRange.upperBound
            guard let closeRange = fullText.range(of: suffix, range: afterOpen..<fullText.endIndex) else {
                break
            }
            let nextPossibleOpen = fullText.index(after: openRange.lowerBound)
            if nextPossibleOpen < closeRange.lowerBound,
               let nestedOpen = fullText.range(of: prefix, range: nextPossibleOpen..<closeRange.lowerBound) {
                searchStart = nestedOpen.lowerBound
                continue
            }
            let innerSlice = fullText[afterOpen..<closeRange.lowerBound]
            if innerSlice.contains(where: \.isNewline) {
                searchStart = afterOpen
                continue
            }
            let rawName = innerSlice.trimmingCharacters(in: .whitespaces)
            if rawName.isEmpty {
                searchStart = closeRange.upperBound
                continue
            }
            let exactToken = String(fullText[openRange.lowerBound..<closeRange.upperBound])
            matches.append(Placeholder(name: rawName, token: exactToken))
            searchStart = closeRange.upperBound
        }
        return matches
    }
}
