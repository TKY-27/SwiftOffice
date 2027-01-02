import Foundation
import SwiftOfficeCore

// MARK: - XML Behind Imported Model Values

/// Identity of one import. XML read during it refers to that package's relationships, styles and
/// numbering, so it is only written back into the same package.
final class WordImportToken: Sendable {
    /// `w:styles`, for content that is copied into another document.
    let styles: SwiftOfficeCore.XMLElement?
    let sheet: WordResolvedStyleSheet?

    /// Shared archive backing for preserved objects copied out of this import.
    let package: OPCPackage?

    let storyPaths: Set<String>

    init(
        styles: SwiftOfficeCore.XMLElement? = nil, sheet: WordResolvedStyleSheet? = nil,
        package: OPCPackage? = nil, mainPath: String? = nil
    ) {
        var stories = Set<String>()
        if let package, let mainPath {
            stories.insert(OPCPackage.canonicalPartKey(mainPath))
            for link in package.relationships(for: mainPath) where WordPartRole(link)?.isStory == true {
                stories.insert(OPCPackage.canonicalPartKey(OPCPackage.resolveTarget(link.target, relativeTo: mainPath)))
            }
        }
        self.storyPaths = stories
        self.package = package
        (self.styles, self.sheet) = (styles, sheet)
    }
}

/// Carry-over that never takes part in model equality or `Codable`, so a JSON round trip (which
/// drops it) still compares equal to the imported model.
struct WordOpaque<Value: Sendable>: Sendable, Hashable {
    var value: Value?

    static func == (lhs: Self, rhs: Self) -> Bool { true }
    func hash(into hasher: inout Hasher) {}
}

/// A value on the heap, for structures that the layout keeps on the stack.
final class WordBoxed<Value: Sendable>: Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// How far the content of a `w:p` reaches after its first `childEnd` children. Counted in units: one per
/// Unicode scalar of run text, one per other inline.
struct WordParagraphSegment: Sendable {
    /// Children of a complex field share a segment, because the model holds them as one value.
    let childEnd: Int
    let unitEnd: Int
}

/// Ties the end of a table of contents to the text that follows it in the same `w:p`, which the model holds
/// as a paragraph of its own.
final class WordSplitParagraph: Sendable {}

/// The XML a paragraph, table, row, cell or drawing was read from, together with the value as read.
/// While the value still equals `original`, a structural save writes the XML back untouched;
/// afterwards `original` tells which properties the caller changed.
final class WordSource<Model: Sendable>: Sendable {
    /// The element itself; several paragraphs for a table of contents modeled as one block.
    let core: [SwiftOfficeCore.XMLElement]
    /// Range markers (`w:bookmarkStart`, `w:permEnd`, ...) that sit between blocks.
    let leading: [SwiftOfficeCore.XMLElement]
    let trailing: [SwiftOfficeCore.XMLElement]
    let original: Model
    let partPath: String
    let origin: WordOrigin
    var token: WordImportToken { origin.token }
    /// `false` when `core` only supplies properties, because resolving revisions changed the content.
    let isVerbatim: Bool
    /// Maps the children of a paragraph to its content; `nil` when an edit has to regenerate all of it.
    let segments: [WordParagraphSegment]?
    let split: WordSplitParagraph?
    /// The content control around a table row or cell.
    let control: WordContentControlInfo?
    /// A value with the properties that a tracked formatting change replaced.
    let previous: Model?
    /// The run around a drawing: its formatting, and what applications without support for shapes show instead.
    let run: SwiftOfficeCore.XMLElement?

    init(
        _ core: [SwiftOfficeCore.XMLElement],
        original: Model,
        partPath: String,
        origin: WordOrigin,
        isVerbatim: Bool = true,
        leading: [SwiftOfficeCore.XMLElement] = [],
        trailing: [SwiftOfficeCore.XMLElement] = [],
        segments: [WordParagraphSegment]? = nil,
        split: WordSplitParagraph? = nil,
        control: WordContentControlInfo? = nil,
        previous: Model? = nil,
        run: SwiftOfficeCore.XMLElement? = nil
    ) {
        self.core = core
        self.original = original
        self.partPath = partPath
        self.origin = origin
        self.isVerbatim = isVerbatim
        self.leading = leading
        self.trailing = trailing
        self.segments = segments
        self.split = split
        self.control = control
        self.previous = previous
        self.run = run
    }

    func adding(
        leading newLeading: [SwiftOfficeCore.XMLElement] = [],
        trailing newTrailing: [SwiftOfficeCore.XMLElement] = []
    ) -> WordSource {
        WordSource(
            core, original: original, partPath: partPath, origin: origin, isVerbatim: isVerbatim,
            leading: newLeading + leading, trailing: trailing + newTrailing,
            segments: segments, split: split, control: control, previous: previous
        )
    }

    func firstChild(_ localName: String) -> SwiftOfficeCore.XMLElement? {
        core.first?.firstChild(localName: localName)
    }

    /// Children of the element's property container (`w:pPr`, `w:tblPr`, ...).
    func properties(_ container: String) -> [SwiftOfficeCore.XMLElement] {
        firstChild(container)?.elementChildren ?? []
    }
}

/// `w:rPr` as read, for runs, fields and ruby.
final class WordRunFormatSource: Sendable {
    let properties: [SwiftOfficeCore.XMLElement]
    let original: WordRunFormat
    let isHyperlink: Bool
    let token: WordImportToken
    /// The format that a tracked formatting change replaced.
    let previous: WordRunFormat?

    init(
        properties: [SwiftOfficeCore.XMLElement],
        original: WordRunFormat,
        isHyperlink: Bool,
        token: WordImportToken,
        previous: WordRunFormat? = nil
    ) {
        self.properties = properties
        self.original = original
        self.isHyperlink = isHyperlink
        self.token = token
        self.previous = previous
    }
}

/// `w:sdtPr` as read. Identity tells which blocks shared one content control, `parent` how controls nest.
final class WordContentControlSource: Sendable {
    let properties: [SwiftOfficeCore.XMLElement]
    let endProperties: SwiftOfficeCore.XMLElement?
    let original: WordContentControlInfo
    let parent: WordContentControlInfo?
    let token: WordImportToken

    init(
        properties: [SwiftOfficeCore.XMLElement],
        endProperties: SwiftOfficeCore.XMLElement?,
        original: WordContentControlInfo,
        parent: WordContentControlInfo?,
        token: WordImportToken
    ) {
        self.properties = properties
        self.endProperties = endProperties
        self.original = original
        self.parent = parent
        self.token = token
    }
}

/// A section's page settings as read, without its blocks.
final class WordSectionSource: Sendable {
    let original: WordSection
    /// The empty paragraph that ended the section, when `w:sectPr` had one to itself.
    let breakParagraph: SwiftOfficeCore.XMLElement?
    /// The content control around the paragraph that ends the section.
    let breakControl: WordContentControlInfo?
    /// `original` with the settings that a tracked change replaced.
    let previous: WordSection?
    let token: WordImportToken

    init(
        original: WordSection, breakParagraph: SwiftOfficeCore.XMLElement?, breakControl: WordContentControlInfo? = nil,
        previous: WordSection? = nil, token: WordImportToken
    ) {
        self.token = token
        self.original = original
        self.breakParagraph = breakParagraph
        self.breakControl = breakControl
        self.previous = previous
    }
}

// MARK: - Range Markup

/// Start/end marker pairs such as `w:bookmarkStart`/`w:bookmarkEnd`, matched by `w:id`.
enum WordRangeMarkup {
    enum Edge { case start, end }

    /// The pair's kind (`bookmark`, `commentRange`, `moveFromRange`, ...) and which end this is.
    static func classify(_ element: SwiftOfficeCore.XMLElement) -> (kind: Substring, edge: Edge)? {
        let name = element.localName
        let edge: Edge
        let kind: Substring
        if name.hasSuffix("Start") {
            (kind, edge) = (name.dropLast(5), .start)
        } else if name.hasSuffix("End") {
            (kind, edge) = (name.dropLast(3), .end)
        } else {
            return nil
        }
        guard kind == "bookmark" || kind == "perm" || kind.hasSuffix("Range") else { return nil }
        return (kind, edge)
    }

    static func holdsComments(_ element: SwiftOfficeCore.XMLElement) -> Bool {
        element.localName.hasPrefix("commentRange") || element.children.contains {
            if case .element(let child) = $0 { holdsComments(child) } else { false }
        }
    }

    /// Adds the comments that begin in `element` to `open` and takes out those that end in it.
    static func followComments(in element: SwiftOfficeCore.XMLElement, open: inout Set<Int>) {
        if element.localName.hasPrefix("commentRange"), let id = element.attribute(localName: "id").flatMap(Int.init) {
            if element.localName.hasSuffix("Start") { open.insert(id) } else { open.remove(id) }
        }
        for case .element(let child) in element.children { followComments(in: child, open: &open) }
    }

    /// `element` without the marks of the comments `ids`, or of all comments; `nil` when it was one, or a run with nothing else in it.
    static func withoutComments(_ ids: Set<Int>?, in element: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement? {
        if ["commentRangeStart", "commentRangeEnd", "commentReference"].contains(element.localName) {
            guard let ids else { return nil }
            return element.attribute(localName: "id").flatMap(Int.init).map(ids.contains) == true ? nil : element
        }
        var copy = element
        copy.children = element.children.compactMap { child in
            if case .element(let inner) = child { withoutComments(ids, in: inner).map { .element($0) } } else { child }
        }
        let isEmptied = element.localName == "r" && copy.children.count < element.children.count
            && copy.elementChildren.allSatisfy { $0.localName == "rPr" }
        return isEmptied ? nil : copy
    }

    /// Markers inside replaced content: starts go in front of the new content, ends behind it.
    static func collectOutliving(
        in element: SwiftOfficeCore.XMLElement,
        before: inout [SwiftOfficeCore.XMLElement],
        after: inout [SwiftOfficeCore.XMLElement]
    ) {
        if let (_, edge) = classify(element) {
            if edge == .start { before.append(element) } else { after.append(element) }
            return
        }
        // The markers of a text box stay in it.
        guard element.localName != "txbxContent" else { return }
        for case .element(let child) in element.children { collectOutliving(in: child, before: &before, after: &after) }
    }

    /// Removes markers whose other end was rewritten away or moved to the wrong side, and closes bookmarks left
    /// open at the end of their paragraph so references to them keep resolving.
    static func repairPairs(in blocks: inout [SwiftOfficeCore.XMLElement]) {
        WordFieldMarkup.repair(in: &blocks)
        var starts: Set<String> = []
        var ends: Set<String> = []
        var reversed: Set<String> = []
        func collect(_ element: SwiftOfficeCore.XMLElement) {
            if let (kind, edge) = classify(element) {
                let key = "\(kind)#\(element.attribute(localName: "id") ?? "")"
                if edge == .start {
                    starts.insert(key)
                    if ends.contains(key) { reversed.insert(key) }
                } else {
                    ends.insert(key)
                }
            }
            for case .element(let child) in element.children { collect(child) }
        }
        blocks.forEach(collect)
        let unmatched = starts.symmetricDifference(ends).union(reversed)
        guard !unmatched.isEmpty else { return }

        func rebuild(_ children: [SwiftOfficeCore.XMLChild]) -> [SwiftOfficeCore.XMLChild] {
            var kept: [SwiftOfficeCore.XMLChild] = []
            var closing: [SwiftOfficeCore.XMLChild] = []
            for child in children {
                guard case .element(var element) = child else {
                    kept.append(child)
                    continue
                }
                guard let (kind, edge) = classify(element) else {
                    element.children = rebuild(element.children)
                    kept.append(.element(element))
                    continue
                }
                let id = element.attribute(localName: "id") ?? ""
                if unmatched.contains("\(kind)#\(id)") {
                    guard kind == "bookmark", edge == .start else { continue }
                    closing.append(.element(SwiftOfficeCore.XMLElement("w:bookmarkEnd", [("w:id", id)])))
                }
                kept.append(child)
            }
            return kept + closing
        }
        blocks = SwiftOfficeCore.XMLElement("w:body", children: rebuild(blocks.map { .element($0) })).elementChildren
    }
}

/// `w:fldChar` markers. A field may span paragraphs, so an edit can remove just one of its ends. Reading a story
/// gives the markers of each field a common number, which stays on the source XML until the story is written.
enum WordFieldMarkup {
    private static let pairAttribute = "field-pair"
    /// Elements whose text is a story of its own; no field reaches out of one.
    private static let stories: Set<String> = ["txbxContent", "footnote", "endnote", "comment"]

    /// Takes the number away from a marker that is written again as part of a new, complete field.
    static func removeNumber(from marker: inout SwiftOfficeCore.XMLElement) {
        marker.attributes.removeAll { $0.name == pairAttribute }
    }

    static func run(_ marker: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement("w:r", elements: [marker])
    }

    /// `elements`, a whole story, with numbered fields. Markers of a field that is not complete get no number.
    static func numberingPairs(in elements: [SwiftOfficeCore.XMLElement]) -> [SwiftOfficeCore.XMLElement] {
        var count = 0
        var open: [[Int]] = []
        var pairs: [Int: Int] = [:]
        func scan(_ element: SwiftOfficeCore.XMLElement) {
            if stories.contains(element.localName) { return }
            for case .element(let child) in element.children { scan(child) }
            guard element.localName == "fldChar" else { return }
            defer { count += 1 }
            let type = element.attribute(localName: "fldCharType")
            if type == "begin" { open.append([]) }
            guard let top = open.indices.last else { return }
            open[top].append(count)
            if type == "end" {
                for marker in open.removeLast() { pairs[marker] = count }
            }
        }
        elements.forEach(scan)
        guard !pairs.isEmpty else { return elements }

        count = 0
        func number(_ element: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement {
            if stories.contains(element.localName) { return element }
            var copy = element
            copy.children = element.children.map { child in
                if case .element(let inner) = child { .element(number(inner)) } else { child }
            }
            if element.localName == "fldChar" {
                if let pair = pairs[count] { copy.attributes.append(SwiftOfficeCore.XMLAttribute(pairAttribute, String(pair))) }
                count += 1
            }
            return copy
        }
        return elements.map(number)
    }

    /// Gives the marker of a copied field the number of the copy, which `numbers` holds from its beginning to its end.
    static func renumber(_ marker: inout SwiftOfficeCore.XMLElement, using numbers: inout [String: String]) {
        guard let index = marker.attributes.firstIndex(where: { $0.name == pairAttribute }) else { return }
        let pair = marker.attributes[index].value
        let type = marker.attribute(localName: "fldCharType")
        if type == "begin" {
            numbers[""] = String((numbers[""].flatMap(Int.init) ?? 0) + 1)
            numbers[pair] = "copy" + (numbers[""] ?? "")
        }
        // A marker whose field begins outside the copy belongs to no field and gets dropped.
        marker.attributes[index].value = numbers[pair] ?? "copy"
        if type == "end" { numbers[pair] = nil }
    }

    /// End markers for the fields that `elements` open and do not close, innermost first.
    static func missingEnds(in elements: [SwiftOfficeCore.XMLElement]) -> [SwiftOfficeCore.XMLElement] {
        var open: [SwiftOfficeCore.XMLElement] = []
        func scan(_ element: SwiftOfficeCore.XMLElement) {
            if stories.contains(element.localName) { return }
            for case .element(let child) in element.children { scan(child) }
            guard element.localName == "fldChar" else { return }
            switch element.attribute(localName: "fldCharType") {
            case "begin": open.append(element)
            case "end": _ = open.popLast()
            default: break
            }
        }
        elements.forEach(scan)
        return open.reversed().map { begin in
            let pair = begin[attribute: pairAttribute].map { [(pairAttribute, $0)] } ?? []
            return SwiftOfficeCore.XMLElement("w:fldChar", [("w:fldCharType", "end")] + pair)
        }
    }

    /// Markers of fields that began before `elements`.
    static func withoutBeginning(in elements: [SwiftOfficeCore.XMLElement]) -> [SwiftOfficeCore.XMLElement] {
        var depth = 0
        var found: [SwiftOfficeCore.XMLElement] = []
        func scan(_ element: SwiftOfficeCore.XMLElement) {
            if stories.contains(element.localName) { return }
            for case .element(let child) in element.children { scan(child) }
            guard element.localName == "fldChar" else { return }
            let type = element.attribute(localName: "fldCharType")
            if type == "begin" {
                depth += 1
            } else if depth == 0 {
                found.append(element)
            } else if type == "end" {
                depth -= 1
            }
        }
        elements.forEach(scan)
        return found
    }

    private struct Marker {
        let index: Int
        let type: String?
        let paragraph: Int
    }

    /// Repairs the numbered fields that an edit broke, and takes the numbers away. A field that lost its end, or
    /// whose parts are out of order, ends in the paragraph it begins in; what is left of it elsewhere goes.
    /// Fields without a number are either new and complete, or were incomplete in the source.
    static func repair(in blocks: inout [SwiftOfficeCore.XMLElement]) {
        var count = 0
        var paragraphs = 0
        var isNumbered = false
        var dropped: Set<Int> = []
        var unclosed: Set<Int> = []

        func resolve(_ markers: [(pair: String, marker: Marker)]) {
            var fields = Dictionary(grouping: markers, by: \.pair).mapValues { $0.map(\.marker) }
            /// Reduces a field to its first paragraph, or to nothing without a beginning.
            func cut(_ pair: String) {
                let field = fields.removeValue(forKey: pair) ?? []
                let begin = field.first { $0.type == "begin" }
                if let begin { unclosed.insert(begin.index) }
                dropped.formUnion(field.filter { marker in
                    guard let begin, marker.index != begin.index else { return begin == nil }
                    return marker.type == "end" || marker.paragraph != begin.paragraph || marker.index < begin.index
                }.map(\.index))
            }
            for (pair, field) in fields {
                let begin = field.first { $0.type == "begin" }
                let end = begin.flatMap { begin in field.first { $0.type == "end" && $0.index > begin.index } }
                guard let begin, let end else {
                    cut(pair)
                    continue
                }
                let extra = field.filter { $0.index < begin.index || $0.index > end.index }
                dropped.formUnion(extra.map(\.index))
                fields[pair] = field.filter { !dropped.contains($0.index) }
            }
            // Fields nest. Moving paragraphs can make two of them overlap, and readers would mix up their ends.
            var open: [String] = []
            for (pair, marker) in markers where fields[pair] != nil && !dropped.contains(marker.index) {
                if marker.type == "begin" { open.append(pair) }
                guard marker.type == "end" else { continue }
                if open.last != pair { cut(pair) }
                while let last = open.last, last == pair || fields[last] == nil { open.removeLast() }
            }
        }
        func scan(_ element: SwiftOfficeCore.XMLElement, into markers: inout [(pair: String, marker: Marker)]) {
            if element.localName == "p" { paragraphs += 1 }
            if stories.contains(element.localName) {
                var inner: [(pair: String, marker: Marker)] = []
                for case .element(let child) in element.children { scan(child, into: &inner) }
                resolve(inner)
                return
            }
            if element.localName == "fldChar" {
                if let pair = element[attribute: pairAttribute] {
                    let type = element.attribute(localName: "fldCharType")
                    markers.append((pair, Marker(index: count, type: type, paragraph: paragraphs)))
                    isNumbered = true
                }
                count += 1
            }
            for case .element(let child) in element.children { scan(child, into: &markers) }
        }
        var markers: [(pair: String, marker: Marker)] = []
        for block in blocks { scan(block, into: &markers) }
        guard isNumbered else { return }
        resolve(markers)

        count = 0
        /// Returns `nil` for a marker, or a run holding nothing else, that has to go.
        func rebuild(_ element: SwiftOfficeCore.XMLElement, pending: inout Int) -> SwiftOfficeCore.XMLElement? {
            var copy = element
            if element.localName == "fldChar" {
                defer { count += 1 }
                if unclosed.contains(count) { pending += 1 }
                copy.attributes.removeAll { $0.name == pairAttribute }
                return dropped.contains(count) ? nil : copy
            }
            var own = 0
            let isParagraph = element.localName == "p"
            copy.children = element.children.compactMap { child in
                guard case .element(let inner) = child else { return child }
                let kept = isParagraph ? rebuild(inner, pending: &own) : rebuild(inner, pending: &pending)
                return kept.map { .element($0) }
            }
            if element.localName == "r", copy.children.count < element.children.count,
               copy.elementChildren.allSatisfy({ $0.localName == "rPr" }) { return nil }
            for _ in 0..<own {
                copy.append(run(SwiftOfficeCore.XMLElement("w:fldChar", [("w:fldCharType", "end")])))
            }
            return copy
        }
        var ignored = 0
        blocks = blocks.compactMap { rebuild($0, pending: &ignored) }
    }
}
