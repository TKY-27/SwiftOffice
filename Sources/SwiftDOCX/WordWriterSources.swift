import Foundation
import SwiftOfficeCore

// MARK: - Writing Unedited Content Back As Read

/// The source part behind the story (body, header, notes, ...) being written.
struct WordStorySource {
    let partPath: String
    let root: SwiftOfficeCore.XMLElement
    let relationships: [String: OPCRelationship]
    let namespaces: [String: String]
    /// Whether the part's namespace prefixes mean what this writer's own markup assumes.
    let allowsVerbatim: Bool
    /// Whether the XML of this part has gone into another part already, which then has its identifiers.
    var isRepeated = false
}

struct WordRelationshipKey: Hashable {
    let part: String
    let sourceID: String
    let type: String
    let target: String
}

extension WordWriter {
    /// Selects the source part whose XML may be reused in the story written next.
    mutating func beginStory(readFrom partPath: String?) throws(OfficeError) {
        story = nil
        guard let partPath, let sourcePackage,
              let root = try WordSchema.root(of: partPath, in: sourcePackage, limits: limits) else { return }
        let container = root.firstChild(localName: "body") ?? root
        let prefixes = MarkupCompatibility.collectNamespaces(on: root)
        let conflicts = WordSchema.writtenPrefixURIs.contains { prefix, uri in
            prefixes[prefix].map { $0 != uri } ?? false
        }
        let declaresOnBody = container != root && !MarkupCompatibility.collectNamespaces(on: container).isEmpty
        story = WordStorySource(
            partPath: partPath,
            root: root,
            relationships: Dictionary(
                sourcePackage.relationships(for: partPath).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
            ),
            namespaces: prefixes,
            allowsVerbatim: !conflicts && !declaresOnBody
        )
    }

    /// The source XML of `value` when it is unedited and still at home in this package; `nil` when it
    /// has to be regenerated. `blocks` is the content whose comment ranges the tracker accounts for.
    mutating func verbatim<Model: WordSourced>(
        _ source: WordSource<Model>?,
        of value: Model,
        blocks: [WordBlock],
        part: String,
        comments: inout WordCommentSpanTracker
    ) -> [SwiftOfficeCore.XMLElement]? {
        guard let source, source.isVerbatim, isReusable(source), value.isAsRead(source.original) else { return nil }
        let elements = source.leading + source.core + source.trailing
        guard let fit = WordCommentFit(elements, blocks: blocks, comments: comments) else { return nil }

        comments = fit.comments
        return fit.apply(to: elements.map { emitSource($0, of: source, part: part) })
    }

    /// Attributes of the source element for its regenerated form: revision IDs, and paragraph IDs that other
    /// parts refer to.
    mutating func sourceAttributes<Model>(_ source: WordSource<Model>?) -> [SwiftOfficeCore.XMLAttribute] {
        guard let source, isReusable(source), let element = source.core.first else { return [] }
        return isCopied(source) ? withNewIdentifiers(element).attributes : element.attributes
    }

    /// The source of an edited paragraph with only the children replaced whose content changed. `nil` when the
    /// whole paragraph has to be regenerated.
    mutating func patched(
        _ paragraph: WordParagraph,
        part: String,
        comments: inout WordCommentSpanTracker
    ) throws(OfficeError) -> [SwiftOfficeCore.XMLElement]? {
        guard let source = paragraph.source.value, source.isVerbatim, isReusable(source),
              let segments = source.segments, let element = source.core.first,
              let change = WordParagraphChange(from: source.original.content, to: paragraph.content, segments: segments),
              let fit = WordCommentFit(
                source.leading + source.core + source.trailing, blocks: [.paragraph(paragraph)], comments: comments
              ) else { return nil }
        let children = element.elementChildren
        var replaced = Array(children[change.children])
        // A comment that lost its reference, but had no text whose IDs would show it, leaves markers behind.
        let references = { (content: [WordInline]) in content.filter { if case .commentReference = $0 { true } else { false } } }
        guard !replaced.contains(where: WordRangeMarkup.holdsComments),
              references(source.original.content) == references(paragraph.content) else { return nil }
        // Text behind a field that ends in a later paragraph goes behind that end.
        let missingEnds = change.isAppended ? WordFieldMarkup.missingEnds(in: children) : []
        let followsField = !missingEnds.isEmpty
        guard let place = change.place(
            in: followsField ? source.core : children, isFixed: followsField,
            openComments: fit.openComments(behind: source.leading)
        ) else { return nil }
        let properties = paragraphProperties(paragraph)
        // What stays comes first, in order: new content controls must not take the IDs of these.
        let split = followsField ? children.count : place
        let head = children[..<split].filter { $0.localName != "pPr" }.map { emitSource($0, of: source, part: part) }
        if isCopied(source) { replaced = replaced.map { withNewIdentifiers($0) } }
        let tail = children[(split + replaced.count)...].map { emitSource($0, of: source, part: part) }
        var inserted: [SwiftOfficeCore.XMLElement]
        if change.staysInLink, replaced.count == 1, let link = replaced.first, link.localName == "hyperlink" {
            inserted = [emitSource(link, part: part)]
            inserted[0].children = change.content.flatMap { inline -> [SwiftOfficeCore.XMLElement] in
                if case .text(let run) = inline { textRuns(run, hyperlink: true, inDeletion: false) } else { [] }
            }.map { .element($0) }
        } else {
            inserted = try serializeInlines(change.content, part: part, inDeletion: false, comments: &comments)
            // The model knows a tracked move only as an insertion or deletion.
            if replaced.count == 1, let move = replaced.first, move.localName.hasPrefix("move"), inserted.count == 1,
               inserted[0].localName == (move.localName == "moveTo" ? "ins" : "del"),
               inserted[0].attribute(localName: "id") == move.attribute(localName: "id") {
                (inserted[0].name, inserted[0].attributes) = (move.name, move.attributes)
            }
        }
        comments = fit.comments

        var before: [SwiftOfficeCore.XMLElement] = []
        var after: [SwiftOfficeCore.XMLElement] = []
        for child in replaced { WordRangeMarkup.collectOutliving(in: child, before: &before, after: &after) }
        let farMarkers = WordFieldMarkup.withoutBeginning(in: replaced)
        before += farMarkers.filter { $0.attribute(localName: "fldCharType") != "end" }.map(WordFieldMarkup.run)
        after += farMarkers.filter { $0.attribute(localName: "fldCharType") == "end" }.map(WordFieldMarkup.run)
        var body = head + (followsField ? [] : before + inserted + after) + tail
        renameBookmarks(in: &body, from: source.original.bookmarks, to: paragraph.bookmarks)

        var result = element
        result.attributes = sourceAttributes(source)
        let container = properties.isEmpty ? [] : [SwiftOfficeCore.XMLElement("w:pPr", elements: properties)]
        result.children = (container + body).map { .element($0) }
        // Replacing the field that opened a table of contents replaces the paragraphs it spans, too.
        let keepsRest = change.children.isEmpty || change.children.upperBound < children.count
        var core = [result] + (keepsRest ? source.core.dropFirst().map { emitSource($0, of: source, part: part) } : [])
        if followsField, let last = core.lastIndex(where: { $0.localName == "p" }) {
            let ends = WordFieldMarkup.missingEnds(in: core).map(WordFieldMarkup.run)
            (ends + inserted).forEach { core[last].append($0) }
        }
        let leading = source.leading.map { emitSource($0, of: source, part: part) }
        return fit.apply(to: leading + core + source.trailing.map { emitSource($0, of: source, part: part) })
    }

    /// Applies changes of `WordParagraph.bookmarks` to the markers in `children`: new names on old ranges, no
    /// ranges for removed names, and ranges around the whole paragraph for added ones.
    mutating func renameBookmarks(
        in children: inout [SwiftOfficeCore.XMLElement],
        from old: [String],
        to new: [String]
    ) {
        guard old != new else { return }
        let (oldNames, newNames) = (Set(old), Set(new))
        let removed = old.filter { !newNames.contains($0) }
        let removedNames = Set(removed)
        let added = new.filter { !$0.isEmpty && !oldNames.contains($0) }
        let renamed = Dictionary(zip(removed, added), uniquingKeysWith: { first, _ in first })
        func update(_ element: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement? {
            var copy = element
            if element.localName == "bookmarkStart", let name = element.attribute(localName: "name"),
               removedNames.contains(name) {
                guard let replacement = renamed[name] else { return nil } // `repairPairs` drops the end.
                copy.attributes = element.attributes.map {
                    $0.localName == "name" ? SwiftOfficeCore.XMLAttribute($0.name, replacement) : $0
                }
            } else {
                copy.children = element.children.compactMap { child in
                    if case .element(let inner) = child { update(inner).map { .element($0) } } else { child }
                }
            }
            return copy
        }
        var starts: [SwiftOfficeCore.XMLElement] = []
        var ends: [SwiftOfficeCore.XMLElement] = []
        for name in added.dropFirst(renamed.count) {
            let id = String(bookmarkID)
            bookmarkID += 1
            starts.append(SwiftOfficeCore.XMLElement("w:bookmarkStart", [("w:id", id), ("w:name", name)]))
            ends.append(SwiftOfficeCore.XMLElement("w:bookmarkEnd", [("w:id", id)]))
        }
        children = starts + children.compactMap(update) + ends.reversed()
    }

    /// Whether the XML of `source` belongs to the story being written.
    func isReusable<Model>(_ source: WordSource<Model>) -> Bool {
        guard let story, story.allowsVerbatim, source.token === document.importToken, source.partPath == story.partPath else {
            return false
        }
        // Two drawings must not show one chart part, so a copied chart is built anew.
        return !source.origin.isCopy || !source.core.contains { $0.firstDescendant(localName: "chart") != nil }
    }

    /// Whether another place holds the identifiers in the XML of `source`.
    func isCopied<Model>(_ source: WordSource<Model>) -> Bool {
        source.origin.isCopy || story?.isRepeated == true
    }

    mutating func emitSource<Model>(
        _ element: SwiftOfficeCore.XMLElement,
        of source: WordSource<Model>,
        part: String
    ) -> SwiftOfficeCore.XMLElement {
        emitSource(isCopied(source) ? withNewIdentifiers(element) : element, part: part)
    }

    mutating func emitSource(
        _ element: SwiftOfficeCore.XMLElement,
        part: String
    ) -> SwiftOfficeCore.XMLElement {
        guard let story else { return element }
        var identifiers = WordVerbatimIdentifiers()
        identifiers.collect(element)
        usedSDTIDs.formUnion(identifiers.contentControls)
        let relationships = WordPartReader.captureRelationships(
            in: element, partPath: story.partPath, relationships: story.relationships,
            inScopeNamespaces: story.namespaces
        )
        for relationship in relationships where relationship.type.hasSuffix("/chart") {
            claimedPreservedParts.insert(relationship.target)
        }
        return emitPreservedElement(
            WordPreservedElement(xml: WordPropertyPreservation.inSchemaOrder(element), relationships: relationships),
            intoPart: part
        )
    }

    /// Range markers next to an edited block outlive the edit; comment ranges are tracked separately.
    mutating func markers<Model>(
        around element: SwiftOfficeCore.XMLElement,
        source: WordSource<Model>?
    ) -> [SwiftOfficeCore.XMLElement] {
        guard let source, source.token === document.importToken, source.partPath == story?.partPath else { return [element] }
        func kept(_ list: [SwiftOfficeCore.XMLElement]) -> [SwiftOfficeCore.XMLElement] {
            list.filter { !$0.localName.hasPrefix("comment") }
        }
        return kept(source.leading) + [element] + kept(source.trailing)
    }

    // MARK: Content Controls

    struct ControlledElements {
        var elements: [SwiftOfficeCore.XMLElement]
        /// Content controls around the elements, outermost first.
        var controls: [WordContentControlInfo]
        let isCopy: Bool

        init(_ elements: [SwiftOfficeCore.XMLElement], in control: WordContentControlInfo? = nil, isCopy: Bool = false) {
            self.elements = elements
            self.isCopy = isCopy
            controls = []
            var next = control
            while let info = next {
                controls.insert(info, at: 0)
                next = info.source.value?.parent
            }
        }
    }

    /// Blocks read from one content control go back into one; controls set by the caller stay per block.
    mutating func wrapInContentControls(
        _ pieces: [ControlledElements],
        depth: Int = 0
    ) -> [SwiftOfficeCore.XMLElement] {
        var output: [SwiftOfficeCore.XMLElement] = []
        var index = 0
        while index < pieces.count {
            guard pieces[index].controls.count > depth else {
                output += pieces[index].elements
                index += 1
                continue
            }
            var info = pieces[index].controls[depth]
            var end = index + 1
            if let source = info.source.value {
                while end < pieces.count, pieces[end].controls.count > depth,
                      pieces[end].controls[depth].source.value === source,
                      pieces[end].controls[depth] == info {
                    end += 1
                }
            }
            // The ID of an imported control stays with the original content.
            if info.source.value != nil, pieces[index..<end].allSatisfy(\.isCopy) { info.id = 0 }
            let inner = wrapInContentControls(Array(pieces[index..<end]), depth: depth + 1)
            output.append(wrapSDTElements(inner, info: info))
            index = end
        }
        return output
    }
}

/// Identifiers inside XML about to be written verbatim.
private struct WordVerbatimIdentifiers {
    var commentStarts: Set<Int> = []
    var commentEnds: Set<Int> = []
    var contentControls: Set<Int> = []

    mutating func collect(_ element: SwiftOfficeCore.XMLElement) {
        switch element.localName {
        case "commentRangeStart":
            if let id = element.attribute(localName: "id").flatMap(Int.init) { commentStarts.insert(id) }
        case "commentRangeEnd":
            if let id = element.attribute(localName: "id").flatMap(Int.init) { commentEnds.insert(id) }
        case "sdtPr":
            if let id = element.firstChild(localName: "id")?.intValue { contentControls.insert(id) }
        default:
            for case .element(let child) in element.children { collect(child) }
        }
    }
}

/// Whether the comment markers in the source of some blocks still say what the document says.
///
/// A marker may sit in the block next to the text it belongs to: Word ends a comment on a whole paragraph at the
/// start of the following one. Such a marker counts as right, and the block it is missing from is completed only
/// when the other block turns out not to have it.
private struct WordCommentFit {
    /// The tracker as it has to be once the blocks are written.
    private(set) var comments: WordCommentSpanTracker
    private var missing: [SwiftOfficeCore.XMLElement] = []
    private let openBefore: Set<Int>
    private var surplusStarts: Set<Int> = []
    private var surplusEnds: Set<Int> = []

    init?(_ elements: [SwiftOfficeCore.XMLElement], blocks: [WordBlock], comments: WordCommentSpanTracker) {
        self.comments = comments
        openBefore = comments.started.subtracting(comments.ended)
        var identifiers = WordVerbatimIdentifiers()
        elements.forEach { identifiers.collect($0) }
        let starts = identifiers.commentStarts.filter { comments.hasSpan(for: $0) }
        let ends = identifiers.commentEnds.filter { comments.hasSpan(for: $0) }
        var span = WordCommentSpanTracker()
        WordWriter.scanBlocksForComments(blocks, tracker: &span)
        let (first, next) = (comments.cursor, comments.cursor + span.cursor)
        guard starts.allSatisfy({ (first...next).contains(comments.firstPositionByID[$0] ?? -1) }),
              ends.allSatisfy({ (first - 1..<next).contains(comments.lastPositionByID[$0] ?? -2) }) else { return nil }

        func begunHere(_ table: [Int: Int]) -> Set<Int> {
            Set(span.firstPositionByID.keys.filter { id in table[id].map { (first..<next).contains($0) } ?? false })
        }
        surplusStarts = starts.intersection(comments.started)
        surplusEnds = ends.intersection(comments.ended)
        let missingStarts = begunHere(comments.firstPositionByID).subtracting(starts).subtracting(comments.started)
        let missingEnds = begunHere(comments.lastPositionByID).subtracting(ends).subtracting(comments.ended)
        // Missing markers go to the edges of the blocks, which is right while the comment reaches that far.
        guard missingStarts.allSatisfy({ comments.firstPositionByID[$0] == first }),
              missingEnds.allSatisfy({ comments.lastPositionByID[$0] == next - 1 }) else { return nil }
        if !blocks.isEmpty {
            self.comments.awaitingEnd.subtract(ends)
            missing = self.comments.takeAwaitedEnds()
        }
        missing += WordCommentSpanTracker.markers("Start", missingStarts)
        self.comments.started.formUnion(starts.union(missingStarts))
        self.comments.ended.formUnion(ends)
        self.comments.awaitingEnd.formUnion(missingEnds)
        self.comments.cursor = next
    }

    /// Comments that are open where the paragraph starts, in what is written so far.
    func openComments(behind leading: [SwiftOfficeCore.XMLElement]) -> Set<Int> {
        var open = openBefore
        for element in missing + leading { WordRangeMarkup.followComments(in: element, open: &open) }
        return open
    }

    func apply(to elements: [SwiftOfficeCore.XMLElement]) -> [SwiftOfficeCore.XMLElement] {
        guard !surplusStarts.isEmpty || !surplusEnds.isEmpty else { return missing + elements }
        func strip(_ element: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement? {
            let id = element.attribute(localName: "id").flatMap(Int.init) ?? -1
            if element.localName == "commentRangeStart", surplusStarts.contains(id) { return nil }
            if element.localName == "commentRangeEnd", surplusEnds.contains(id) { return nil }
            var copy = element
            copy.children = element.children.compactMap { child in
                if case .element(let inner) = child { strip(inner).map { .element($0) } } else { child }
            }
            return copy
        }
        return missing + elements.compactMap(strip)
    }
}

/// Where an edited paragraph differs from the one that was read.
private struct WordParagraphChange {
    /// Children of the source element to replace. Without any, the content goes in front of `children.lowerBound`
    /// or of one of the children down to `earliest`, which hold no text.
    let children: Range<Int>
    private let earliest: Int
    /// What to replace them with; without comments, which `comments` holds.
    let content: [WordInline]
    /// The comments that every new run has; `nil` without runs.
    private let comments: Set<Int>?
    /// Whether the content is new and goes behind everything the paragraph held.
    let isAppended: Bool
    /// Whether old and new content are text with one link.
    let staysInLink: Bool

    /// A Unicode scalar of a text run, or a whole inline.
    private struct Unit {
        let inline: Int
        let scalar: Unicode.Scalar?
    }

    private static func units(_ content: [WordInline]) -> [Unit] {
        content.enumerated().flatMap { index, inline -> [Unit] in
            guard case .text(let run) = inline else { return [Unit(inline: index, scalar: nil)] }
            return run.text.unicodeScalars.map { Unit(inline: index, scalar: $0) }
        }
    }

    init?(from old: [WordInline], to new: [WordInline], segments: [WordParagraphSegment]) {
        let (oldUnits, newUnits) = (Self.units(old), Self.units(new))
        guard oldUnits.count == segments.last?.unitEnd ?? 0 else { return nil }

        // Neighbouring units mostly come from the same two inlines, so one comparison is remembered.
        var known: (old: Int, new: Int, matches: Bool)?
        func sameKind(_ lhs: Unit, _ rhs: Unit) -> Bool {
            if let known, known.old == lhs.inline, known.new == rhs.inline { return known.matches }
            let matches = old[lhs.inline].isSameKind(as: new[rhs.inline])
            known = (lhs.inline, rhs.inline, matches)
            return matches
        }
        func same(_ lhs: Unit, _ rhs: Unit) -> Bool { lhs.scalar == rhs.scalar && sameKind(lhs, rhs) }

        let limit = min(oldUnits.count, newUnits.count)
        var prefix = 0
        while prefix < limit, same(oldUnits[prefix], newUnits[prefix]) { prefix += 1 }
        var suffix = 0
        while suffix < limit - prefix, same(oldUnits[oldUnits.count - suffix - 1], newUnits[newUnits.count - suffix - 1]) {
            suffix += 1
        }
        // Text typed next to a run of its own kind belongs into that run, and into the ranges around it.
        if prefix + suffix == oldUnits.count, newUnits.count > oldUnits.count {
            let (first, last) = (newUnits[prefix], newUnits[newUnits.count - suffix - 1])
            if prefix > 0, first.scalar != nil, oldUnits[prefix - 1].scalar != nil, sameKind(oldUnits[prefix - 1], first) {
                prefix -= 1
            } else if suffix > 0, last.scalar != nil, oldUnits[prefix].scalar != nil, sameKind(oldUnits[prefix], last) {
                suffix -= 1
            }
        }

        let changeEnd = oldUnits.count - suffix
        var kept = 0
        while kept < segments.count, segments[kept].unitEnd <= prefix { kept += 1 }
        var end = segments.count
        while end > kept, (end > 1 ? segments[end - 2].unitEnd : 0) >= changeEnd { end -= 1 }
        let start = kept > 0 ? segments[kept - 1].unitEnd : 0
        let oldEnd = end > kept ? segments[end - 1].unitEnd : start
        children = (kept > 0 ? segments[kept - 1].childEnd : 0)..<(end > 0 ? segments[end - 1].childEnd : 0)
        earliest = start > 0 ? segments.first { $0.unitEnd == start }?.childEnd ?? 0 : 0

        var content: [WordInline] = []
        let added = newUnits[start..<(newUnits.count - (oldUnits.count - oldEnd))]
        var position = added.startIndex
        while position < added.endIndex {
            let index = added[position].inline
            var text = String.UnicodeScalarView()
            while position < added.endIndex, added[position].inline == index {
                if let scalar = added[position].scalar { text.append(scalar) }
                position += 1
            }
            if case .text(var run) = new[index] {
                run.text = String(text)
                content.append(.text(run))
            } else {
                content.append(new[index])
            }
        }

        func link(_ inline: WordInline) -> String? {
            if case .text(let run) = inline, run.contentControl == nil { run.hyperlink } else { nil }
        }
        let links = Set(oldUnits[start..<oldEnd].map { link(old[$0.inline]) } + content.map(link))
        staysInLink = links.count == 1 && links != [nil] && !content.isEmpty

        let commentSets = Self.commentSets(content)
        guard commentSets.count <= 1 else { return nil }
        comments = commentSets.first
        isAppended = children.isEmpty && children.lowerBound == segments.last?.childEnd && !content.isEmpty
        self.content = Self.withoutComments(content)
    }

    /// The comments of every run, also in tracked changes.
    private static func commentSets(_ content: [WordInline]) -> Set<Set<Int>> {
        content.reduce(into: []) { sets, inline in
            if case .text(let run) = inline { sets.insert(Set(run.commentIDs)) }
            if case .revision(let revision) = inline { sets.formUnion(commentSets(revision.content)) }
        }
    }

    private static func withoutComments(_ content: [WordInline]) -> [WordInline] {
        content.map { inline in
            switch inline {
            case .text(var run):
                run.commentIDs = []
                return .text(run)
            case .revision(var revision):
                revision.content = withoutComments(revision.content)
                return .revision(revision)
            default: return inline
            }
        }
    }

    /// Where among `elements` the new content has the comments it should have; `nil` when no place will do.
    func place(in elements: [SwiftOfficeCore.XMLElement], isFixed: Bool, openComments: Set<Int>) -> Int? {
        let last = isFixed ? elements.count : children.lowerBound
        guard let comments else { return last }
        var open = openComments
        var place: Int?
        for index in 0..<last {
            if index >= earliest, !isFixed, children.isEmpty, open == comments { place = index }
            WordRangeMarkup.followComments(in: elements[index], open: &open)
        }
        if open == comments { place = last }
        return place
    }
}
