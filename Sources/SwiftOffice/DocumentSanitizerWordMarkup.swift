import Foundation
import SwiftDOCX
import SwiftOfficeCore

// MARK: - Complex Fields

/// Finds complex fields in document order. A field may be split over runs, paragraphs and any inline container,
/// so its tokens are numbered in one walk and removed in a second walk that numbers them the same way.
enum SanitizerFields {
    /// Removes the instructions of unsafe fields, keeps their results, and counts such fields.
    static func removeUnsafeFields(in root: inout CoreXMLElement) -> (removed: Int, changed: Bool) {
        var scanner = Scanner()
        var stack: [OpenField] = []
        scanner.scan(root, stack: &stack, floor: 0)
        scanner.closeStory(&stack)
        guard !scanner.doomed.isEmpty else { return (0, false) }
        var next = 0
        remove(scanner.doomed, from: &root, next: &next)
        return (scanner.unsafeCount, true)
    }

    private struct OpenField {
        var start: Int
        var separator: Int?
        var code = ""
        /// Tokens of this field itself, without nested fields.
        var tokens: [Int]
        var isTampered = false

        /// Verbs that a nested field may follow without a space.
        private static let openVerbs: Set<String> = ["IF", "SET", "REF", "QUOTE", "COMPARE", "ASK", "FILLIN", "SEQ"]

        /// `true` while a nested field could still supply the field's verb.
        var verbIsOpen: Bool {
            let trimmed = code.drop(while: \.isWhitespace)
            if trimmed.hasPrefix("=") || trimmed.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "\\" }) { return false }
            return !Self.openVerbs.contains(trimmed.uppercased())
        }

        var isUnsafe: Bool { isTampered || UnsafeLinkDetector.wordFieldIsUnsafe(code) }
    }

    /// Elements whose content is laid out on its own; a field cannot cross them.
    private static let stories: Set<String> = ["txbxContent", "footnote", "endnote", "comment", "docPartBody"]

    private struct Scanner {
        var next = 0
        var doomed = Set<Int>()
        var unsafeCount = 0

        /// `floor` is the number of fields that were open when the current mc:AlternateContent branch began.
        mutating func scan(_ element: CoreXMLElement, stack: inout [OpenField], floor: Int) {
            let isRun = element.localName == "r"
            for child in element.elementChildren {
                if isRun {
                    let token = next
                    next += 1
                    read(child, token: token, stack: &stack, floor: floor)
                }
                if SanitizerFields.stories.contains(child.localName) {
                    var story: [OpenField] = []
                    scan(child, stack: &story, floor: 0)
                    closeStory(&story)
                } else if child.localName == "AlternateContent" {
                    for branch in child.elementChildren {
                        let depth = stack.count
                        scan(branch, stack: &stack, floor: depth)
                        for index in stack.indices.dropFirst(depth) { stack[index].isTampered = true }
                    }
                } else {
                    scan(child, stack: &stack, floor: floor)
                }
            }
        }

        private mutating func read(_ child: CoreXMLElement, token: Int, stack: inout [OpenField], floor: Int) {
            let kind = child.localName == "fldChar" ? child.attribute(localName: "fldCharType")?.lowercased() : nil
            if kind == "begin" {
                if let outer = stack.indices.last, stack[outer].separator == nil, stack[outer].verbIsOpen {
                    stack[outer].isTampered = true
                }
                stack.append(OpenField(start: token, tokens: [token]))
                return
            }
            // Everything before the separator is code, also ordinary text.
            let isText = child.localName == "t" || child.localName == "delText" || child.localName == "tab"
            let isCode = child.localName == "instrText" || child.localName == "delInstrText"
                || isText && stack.last.map { $0.separator == nil } == true
            guard kind != nil || isCode else { return }
            guard let top = stack.indices.last else {
                // Outside a field an instruction is neither shown nor run.
                doomed.insert(token)
                return
            }
            stack[top].tokens.append(token)
            // Readers pick one branch; a field that changes inside a branch has two meanings.
            if stack.count <= floor { stack[top].isTampered = true }
            if isCode {
                if stack[top].separator == nil { stack[top].code += child.localName == "tab" ? " " : child.textContent }
            } else if kind == "separate" {
                stack[top].separator = stack[top].separator ?? token
            } else if kind == "end", stack.count > floor {
                close(stack.removeLast(), end: token)
            }
        }

        private mutating func close(_ field: OpenField, end: Int?) {
            guard field.isUnsafe else { return }
            unsafeCount += 1
            doomed.formUnion(field.tokens)
            // Everything up to the separator is instruction, including nested fields; only the result is shown.
            if let last = field.separator ?? end { doomed.formUnion(field.start ... last) }
        }

        mutating func closeStory(_ stack: inout [OpenField]) {
            while let field = stack.popLast() { close(field, end: nil) }
        }
    }

    private static func remove(_ doomed: Set<Int>, from element: inout CoreXMLElement, next: inout Int) {
        let isRun = element.localName == "r"
        var kept: [SwiftOfficeCore.XMLChild] = []
        kept.reserveCapacity(element.children.count)
        for node in element.children {
            guard case .element(var child) = node else {
                kept.append(node)
                continue
            }
            let token = next
            if isRun { next += 1 }
            let hadContent = child.elementChildren.contains { $0.localName != "rPr" }
            remove(doomed, from: &child, next: &next)
            if isRun && doomed.contains(token) { continue }
            let isEmptiedRun = child.localName == "r" && hadContent && !child.elementChildren.contains { $0.localName != "rPr" }
            if !isEmptiedRun { kept.append(.element(child)) }
        }
        element.children = kept
    }
}

// MARK: - Tracked Revisions and Comment Marks

/// Accepts every tracked revision, the way "Accept All Changes" does, and drops comment marks.
struct SanitizerRevisions {
    let stripsComments: Bool
    private(set) var acceptedCount = 0
    private(set) var changed = false

    init(stripsComments: Bool) {
        self.stripsComments = stripsComments
    }

    private static let removedContent: Set<String> = ["del", "moveFrom", "conflictDel", "delText", "delInstrText"]
    private static let insertedContent: Set<String> = ["ins", "moveTo", "conflictIns"]
    private static let records: Set<String> = [
        "rPrChange", "pPrChange", "sectPrChange", "tblPrChange", "tblPrExChange", "trPrChange", "tcPrChange", "tblGridChange",
        "numberingChange", "cellIns", "cellDel", "cellMerge"
    ]
    private static let rangeMarks: Set<String> = Set(
        ["moveFrom", "moveTo", "customXmlIns", "customXmlDel", "customXmlMoveFrom", "customXmlMoveTo"]
            .flatMap { ["\($0)RangeStart", "\($0)RangeEnd"] }
    )
    /// Elements without text that can stand between two paragraphs.
    private static let inlineMarks: Set<String> = [
        "bookmarkStart", "bookmarkEnd", "commentRangeStart", "commentRangeEnd", "permStart", "permEnd", "proofErr"
    ]
    private static let commentMarks: Set<String> = ["commentRangeStart", "commentRangeEnd", "commentReference"]
    /// Inside these, a revision element marks the property owner instead of wrapping content.
    private static let propertyElements: Set<String> = ["rPr", "trPr", "ctrlPr"]
    private static let blockContainers: Set<String> = ["tc", "txbxContent", "hdr", "ftr", "footnote", "endnote", "comment", "body"]

    mutating func accept(in element: inout CoreXMLElement, scope outer: [String: String] = [:]) {
        let scope = SanitizerNamespace.scope(of: element, in: outer)
        var kept: [SwiftOfficeCore.XMLChild] = []
        kept.reserveCapacity(element.children.count)
        let lastParagraph = element.children.lastIndex {
            if case .element(let child) = $0 { return child.localName == "p" }
            return false
        }
        var removed = false
        /// A paragraph whose mark was deleted, so the next paragraph continues it.
        var open: OpenParagraph?
        for (index, node) in element.children.enumerated() {
            guard case .element(var child) = node else {
                kept.append(node)
                continue
            }
            let namespace = SanitizerNamespace.name(of: child, in: SanitizerNamespace.scope(of: child, in: scope))
            guard SanitizerNamespace.word.contains(namespace) || namespace == Self.conflictNamespace else {
                accept(in: &child, scope: scope)
                OpenParagraph.close(&open, in: &kept)
                kept.append(.element(child))
                continue
            }
            let name = child.localName
            if stripsComments && Self.commentMarks.contains(name) || Self.rangeMarks.contains(name) {
                removed = true
                continue
            }
            let isMark = Self.propertyElements.contains(element.localName)
            if Self.removedContent.contains(name) || Self.records.contains(name) || isMark && Self.insertedContent.contains(name) {
                acceptedCount += 1
                removed = true
                continue
            }
            if Self.isDeleted(child) {
                acceptedCount += 1
                removed = true
                continue
            }
            let losesMark = name == "p" && Self.hasDeletedMark(child) && index != lastParagraph
            accept(in: &child, scope: scope)
            if Self.insertedContent.contains(name) {
                acceptedCount += 1
                removed = true
                OpenParagraph.close(&open, in: &kept)
                kept.append(contentsOf: SanitizerNamespace.unwrappedChildren(of: child))
            } else if name == "tbl" && !Self.holds("tr", in: child) || name == "tr" && !Self.holds("tc", in: child) {
                removed = true
            } else if losesMark {
                removed = true
                if open == nil { open = OpenParagraph(child) } else { open?.advance(to: child) }
            } else if open != nil, name == "p" {
                open?.advance(to: child)
                OpenParagraph.close(&open, in: &kept, keepsEmpty: true)
            } else if open != nil, Self.inlineMarks.contains(name) {
                open?.append(child)
            } else {
                OpenParagraph.close(&open, in: &kept)
                kept.append(.element(child))
            }
        }
        OpenParagraph.close(&open, in: &kept)
        guard removed else {
            element.children = kept
            return
        }
        changed = true
        element.children = kept
        Self.restoreParagraph(in: &element)
    }

    private static let conflictNamespace = "http://schemas.microsoft.com/office/word/2010/wordml"

    /// Whether a table has a row, or a row a cell. Content controls and custom XML may wrap them.
    static func holds(_ name: String, in element: CoreXMLElement) -> Bool {
        element.elementChildren.contains { child in
            child.localName == name || ["sdt", "sdtContent", "customXml"].contains(child.localName) && holds(name, in: child)
        }
    }

    private struct OpenParagraph {
        private var paragraph: CoreXMLElement
        /// Content of the paragraphs before it that also lost their marks.
        private var earlier: [SwiftOfficeCore.XMLChild] = []
        /// Marks after the paragraph, such as the end of a bookmark. They move inside only if a paragraph follows.
        private var marks: [SwiftOfficeCore.XMLChild] = []

        init(_ paragraph: CoreXMLElement) {
            self.paragraph = paragraph
        }

        private static func isProperties(_ node: SwiftOfficeCore.XMLChild) -> Bool {
            if case .element(let child) = node { return child.localName == "pPr" }
            return false
        }

        mutating func advance(to next: CoreXMLElement) {
            earlier += SanitizerNamespace.unwrappedChildren(of: paragraph).filter { !Self.isProperties($0) }
            earlier += marks
            marks = []
            paragraph = next
        }

        mutating func append(_ mark: CoreXMLElement) {
            marks.append(.element(mark))
        }

        /// The last paragraph with the text of all of them. Its properties apply, because its mark is the one that counts.
        private var joined: CoreXMLElement {
            guard !earlier.isEmpty else { return paragraph }
            var joined = paragraph
            joined.children.insert(contentsOf: earlier, at: joined.children.firstIndex(where: Self.isProperties).map { $0 + 1 } ?? 0)
            return joined
        }

        /// Ends the joining. A paragraph with nothing left in it goes, unless its own mark was kept.
        static func close(_ open: inout OpenParagraph?, in kept: inout [SwiftOfficeCore.XMLChild], keepsEmpty: Bool = false) {
            guard let last = open else { return }
            open = nil
            let paragraph = last.joined
            if keepsEmpty || paragraph.elementChildren.contains(where: { $0.localName != "pPr" }) { kept.append(.element(paragraph)) }
            kept += last.marks
        }
    }

    private static func isDeleted(_ element: CoreXMLElement) -> Bool {
        switch element.localName {
        case "tr": element.firstChild(localName: "trPr")?.firstChild(localName: "del") != nil
        case "tc": element.firstChild(localName: "tcPr")?.firstChild(localName: "cellDel") != nil
        default: false
        }
    }

    private static func hasDeletedMark(_ paragraph: CoreXMLElement) -> Bool {
        let properties = paragraph.firstChild(localName: "pPr")
        // A section break is stored in the mark. Joining the paragraphs would lose it.
        guard properties?.firstChild(localName: "sectPr") == nil else { return false }
        let mark = properties?.firstChild(localName: "rPr")
        return mark?.firstChild(localName: "del") != nil || mark?.firstChild(localName: "moveFrom") != nil
    }

    /// These containers must hold at least one paragraph.
    static func restoreParagraph(in element: inout CoreXMLElement) {
        let blocks: Set<String> = ["p", "tbl", "sdt", "customXml", "altChunk"]
        guard blockContainers.contains(element.localName),
              !element.elementChildren.contains(where: { blocks.contains($0.localName) }) else { return }
        let paragraph = CoreXMLElement((element.prefix.map { $0 + ":" } ?? "") + "p")
        let position = element.children.firstIndex {
            if case .element(let child) = $0 { return child.localName == "sectPr" }
            return false
        }
        element.children.insert(.element(paragraph), at: position ?? element.children.count)
    }
}

// MARK: - Hidden Text

/// Removes text that `vanish` or `webHidden` hides, and hidden table rows.
enum WordXMLVanishStripper {
    /// Effective `vanish` state of each style (ECMA-376 Part 1, 17.7.3).
    struct ResolvedVanishStyles {
        var documentDefault = false
        var defaultParagraphStyle = false
        var styleStates: [String: Bool] = [:]
        var stylesModified = false
    }

    private struct RawStyleRecord {
        var basedOn: String?
        var explicitVanish: Bool?
    }

    /// Accepts revisions and removes hidden text and unsafe fields in the package, before the model loses what marks them.
    /// Returns `false` when nothing had to change.
    static func normalize(
        _ doc: inout WordDocument, options: SanitizeOptions, stripsHidden: Bool, stripsRevisions: Bool,
        depth: Int, report: inout SanitizeReport, limits: SecurityLimits
    ) throws -> Bool {
        var package = try OPCPackage(data: doc.data(limits: limits), limits: limits)
        var preparation = DocumentSanitizerPackageScrubber(options: options, limits: limits, depth: depth)
        let changedCharts = try preparation.prepareCharts(in: &package)
        report.scrubbedDerivedCaches += preparation.report.scrubbedDerivedCaches
        report.removedHiddenItems += preparation.report.scrubbedDerivedCaches
        let stylesPath = try stylesPartPath(in: package)
        let styles = stripsHidden ? try resolveAndScrubStyles(at: stylesPath, in: &package, limits: limits) : ResolvedVanishStyles()
        var modified = styles.stylesModified || changedCharts
        let customXML = package.customXMLParts()
        for path in package.partPaths where !customXML.contains(path.lowercased()) {
            guard var document = try package.sanitizerXMLPart(path, limits: limits) else { continue }
            var changed = SanitizerDecoys.remove(from: &document.root)
            // Before revisions: a deleted paragraph mark moves text into a paragraph whose style may show or hide it.
            if stripsHidden, path.lowercased() != stylesPath.lowercased() {
                let drawings = try package.stripHiddenDrawings(in: &document.root, path: path, limits: limits)
                report.removedHiddenShapes += drawings
                changed = changed || drawings > 0
                let removed = stripVanishedNodes(in: &document.root, styles: styles)
                report.removedHiddenItems += removed
                changed = changed || removed > 0
            }
            if stripsRevisions {
                var revisions = SanitizerRevisions(stripsComments: options.removesComments)
                revisions.accept(in: &document.root)
                report.removedRevisions += revisions.acceptedCount
                changed = changed || revisions.changed
            }
            if options.removesExternalLinks {
                let fields = SanitizerFields.removeUnsafeFields(in: &document.root)
                report.removedExternalLinks += fields.removed
                changed = changed || fields.changed
            }
            guard changed else { continue }
            try package.setXMLPart(path, contentType: nil, document: document)
            modified = true
        }
        guard modified else { return false }
        doc = try WordDocument(data: package.serialize(limits: limits), limits: limits, allowMacros: true)
        return true
    }

    private static func stylesPartPath(in package: OPCPackage) throws -> String {
        let main = try package.mainPartPath()
        let relationship = package.relationships(for: main).first { $0.type.hasSuffix("/styles") }
        return relationship.flatMap { OPCPackage.resolveInternalTarget(of: $0, relativeTo: main) } ?? "/word/styles.xml"
    }

    private static func resolveAndScrubStyles(
        at path: String, in package: inout OPCPackage, limits: SecurityLimits
    ) throws -> ResolvedVanishStyles {
        guard var stylesDoc = try package.xmlPart(path, limits: limits) else { return ResolvedVanishStyles() }
        _ = SanitizerDecoys.remove(from: &stylesDoc.root)
        var resolved = ResolvedVanishStyles()
        resolved.stylesModified = scrubDocDefaults(in: &stylesDoc.root, docDefaultHidden: &resolved.documentDefault)
        var rawStyles: [String: RawStyleRecord] = [:]
        var defaultParaID: String?

        for idx in stylesDoc.root.children.indices {
            guard case .element(var styleEl) = stylesDoc.root.children[idx],
                  styleEl.localName == "style",
                  let styleID = styleEl.attribute(localName: "styleId") else { continue }
            if styleEl.attribute(localName: "type")?.lowercased() == "paragraph",
               let isDefault = styleEl.attribute(localName: "default")?.lowercased(), ["1", "true", "on"].contains(isDefault) {
                defaultParaID = styleID
            }
            var explicit: Bool?
            if var rPr = styleEl.firstChild(localName: "rPr") {
                explicit = explicitVanishState(rPr)
                if explicit != nil {
                    removeVanishTags(from: &rPr)
                    replaceFirstChild(in: &styleEl, localName: "rPr", with: rPr)
                    stylesDoc.root.children[idx] = .element(styleEl)
                    resolved.stylesModified = true
                }
            }
            rawStyles[styleID] = RawStyleRecord(
                basedOn: styleEl.firstChild(localName: "basedOn")?.attribute(localName: "val"), explicitVanish: explicit
            )
        }
        resolved.styleStates = resolvedStates(of: rawStyles)
        resolved.defaultParagraphStyle = defaultParaID.flatMap { resolved.styleStates[$0] } ?? false
        if resolved.stylesModified { try package.setXMLPart(path, contentType: nil, document: stylesDoc) }
        return resolved
    }

    private static func scrubDocDefaults(
        in stylesRoot: inout CoreXMLElement,
        docDefaultHidden: inout Bool
    ) -> Bool {
        guard var docDefs = stylesRoot.firstChild(localName: "docDefaults"),
              var rPrDef = docDefs.firstChild(localName: "rPrDefault"),
              var rPr = rPrDef.firstChild(localName: "rPr"),
              let explicit = explicitVanishState(rPr) else {
            return false
        }
        docDefaultHidden = explicit
        removeVanishTags(from: &rPr)
        replaceFirstChild(in: &rPrDef, localName: "rPr", with: rPr)
        replaceFirstChild(in: &docDefs, localName: "rPrDefault", with: rPrDef)
        replaceFirstChild(in: &stylesRoot, localName: "docDefaults", with: docDefs)
        return true
    }

    /// Each style has its own state or that of the nearest style it is based on.
    private static func resolvedStates(of styles: [String: RawStyleRecord]) -> [String: Bool] {
        var states: [String: Bool?] = [:]
        for start in styles.keys {
            var path: [String] = []
            var onPath = Set<String>()
            var current: String? = start
            var state: Bool?
            while let id = current, onPath.insert(id).inserted, let style = styles[id] {
                if let known = states[id] ?? style.explicitVanish.map(Optional.some) {
                    state = known
                    break
                }
                path.append(id)
                current = style.basedOn
            }
            states[start] = .some(state)
            for id in path { states[id] = .some(state) }
        }
        return states.compactMapValues { $0 }
    }

    static func stripVanishedNodes(in element: inout CoreXMLElement, styles: ResolvedVanishStyles) -> Int {
        strip(in: &element, styles: styles, tableHidden: false, paragraphHidden: styles.defaultParagraphStyle)
    }

    private static func strip(
        in element: inout CoreXMLElement, styles: ResolvedVanishStyles, tableHidden: Bool, paragraphHidden: Bool
    ) -> Int {
        var tableHidden = tableHidden
        var paragraphHidden = paragraphHidden
        switch element.localName {
        case "txbxContent":
            tableHidden = false
            paragraphHidden = styles.defaultParagraphStyle
        case "tbl":
            let style = element.firstChild(localName: "tblPr")?.firstChild(localName: "tblStyle")?.attribute(localName: "val")
            tableHidden = style.flatMap { styles.styleStates[$0] } ?? false
        case "p":
            // The properties of a paragraph mark say nothing about the text.
            let style = element.firstChild(localName: "pPr")?.firstChild(localName: "pStyle")?.attribute(localName: "val")
            paragraphHidden = style.flatMap { styles.styleStates[$0] } ?? styles.defaultParagraphStyle
        default:
            break
        }

        var removed = 0
        var keptChildren: [SwiftOfficeCore.XMLChild] = []
        keptChildren.reserveCapacity(element.children.count)
        for node in element.children {
            guard case .element(var child) = node else {
                keptChildren.append(node)
                continue
            }
            let isHiddenRun = child.localName == "r"
                && isRunHidden(&child, styles: styles, tableHidden: tableHidden, paragraphHidden: paragraphHidden)
            if isHiddenRun || isHiddenRow(child) {
                removed += 1
                // A field can begin in visible text and end in hidden text. Word cannot open one without its end.
                let marks = isHiddenRun ? child.children(localName: "fldChar") : []
                let bareMarks = marks.map { CoreXMLElement($0.name, attributes: $0.attributes) }
                if !marks.isEmpty { keptChildren.append(.element(CoreXMLElement(child.name, elements: bareMarks))) }
                continue
            }
            // A visible run can hold a text box with hidden runs of its own.
            let removedInside = strip(in: &child, styles: styles, tableHidden: tableHidden, paragraphHidden: paragraphHidden)
            removed += removedInside
            if removedInside > 0, child.localName == "tbl", !SanitizerRevisions.holds("tr", in: child) { continue }
            keptChildren.append(.element(child))
        }
        element.children = keptChildren
        if removed > 0 { SanitizerRevisions.restoreParagraph(in: &element) }
        return removed
    }

    private static func isHiddenRow(_ element: CoreXMLElement) -> Bool {
        guard element.localName == "tr" else { return false }
        return element.firstChild(localName: "trPr")?.firstChild(localName: "hidden").map(isOn) ?? false
    }

    private static func isRunHidden(
        _ run: inout CoreXMLElement, styles: ResolvedVanishStyles, tableHidden: Bool, paragraphHidden: Bool
    ) -> Bool {
        var runStyle: Bool?
        // A math run has two property elements; the second one holds the text formatting.
        for index in run.children.indices {
            guard case .element(var rPr) = run.children[index], rPr.localName == "rPr" else { continue }
            if let explicit = explicitVanishState(rPr) {
                removeVanishTags(from: &rPr)
                run.children[index] = .element(rPr)
                return explicit
            }
            runStyle = runStyle ?? rPr.firstChild(localName: "rStyle")?.attribute(localName: "val").flatMap { styles.styleStates[$0] }
        }
        // 17.7.3: `vanish` is a toggle property, so styles at different levels cancel each other out.
        return styles.documentDefault || (tableHidden != paragraphHidden) != (runStyle ?? false)
    }

    private static func isOn(_ mark: CoreXMLElement) -> Bool {
        guard let value = mark.attribute(localName: "val")?.lowercased() else { return true }
        return !["0", "false", "off"].contains(value)
    }

    private static func explicitVanishState(_ rPr: CoreXMLElement) -> Bool? {
        let marks = ["vanish", "webHidden"].compactMap { rPr.firstChild(localName: $0) }
        return marks.isEmpty ? nil : marks.contains(where: isOn)
    }

    private static func removeVanishTags(from rPr: inout CoreXMLElement) {
        rPr.children.removeAll { node in
            guard case .element(let el) = node else { return false }
            return el.localName == "vanish" || el.localName == "webHidden"
        }
    }

    private static func replaceFirstChild(
        in parent: inout CoreXMLElement,
        localName: String,
        with replacement: CoreXMLElement
    ) {
        for idx in parent.children.indices {
            if case .element(let child) = parent.children[idx], child.localName == localName {
                parent.children[idx] = .element(replacement)
                return
            }
        }
    }
}
