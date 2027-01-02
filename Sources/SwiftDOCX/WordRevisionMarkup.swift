import Foundation
import SwiftOfficeCore

// MARK: - Resolving Tracked Changes in Source XML

/// Applies accept/reject to the XML behind the model, so resolved content keeps its source formatting
/// and no tracked change survives in it.
enum WordRevisionMarkup {
    private static let insertions: Set<String> = ["ins", "moveTo"]
    private static let deletions: Set<String> = ["del", "moveFrom"]
    private static let cellMarks: Set<String> = ["cellIns", "cellDel", "cellMerge"]
    /// The outline of a freeform shape has a `moveTo` of its own and never holds tracked changes.
    private static let shapePaths = "pathLst"

    static func isPresent(in elements: [SwiftOfficeCore.XMLElement]) -> Bool {
        elements.contains { element in
            let name = element.localName
            guard name != shapePaths else { return false }
            return insertions.contains(name) || deletions.contains(name) || cellMarks.contains(name)
                || name.hasSuffix("Change") || isMoveRange(name)
                || element.children.contains {
                    if case .element(let child) = $0 { isPresent(in: [child]) } else { false }
                }
        }
    }

    /// Resolves `value` and the source behind it. A source that `value` no longer matched stays a record of
    /// what was read, resolved as well, so the caller's edits still show against it.
    static func resolve<Model: WordSourced>(
        _ value: Model,
        source: WordSource<Model>?,
        accept: Bool,
        isVerbatim: Bool = true,
        using resolved: (Model) -> Model
    ) -> (value: Model, source: WordSource<Model>?) {
        let result = resolved(value)
        guard let source, isPresent(in: source.leading + source.core + source.trailing + [source.run].compactMap { $0 }) else {
            return (result, source)
        }
        func outsideMoves(_ markers: [SwiftOfficeCore.XMLElement]) -> [SwiftOfficeCore.XMLElement] {
            markers.filter { !isMoveRange($0.localName) }
        }
        return (result, WordSource(
            resolve(source.core, accept: accept),
            original: value.isAsRead(source.original) ? result : resolved(source.original),
            partPath: source.partPath, origin: source.origin, isVerbatim: isVerbatim && source.isVerbatim,
            leading: outsideMoves(source.leading), trailing: outsideMoves(source.trailing),
            split: source.split, control: source.control,
            run: source.run.flatMap { resolve([$0], accept: accept).first }
        ))
    }

    /// `value` with the properties a rejected formatting change replaced, except those the caller has changed since.
    static func restoringProperties<Model>(
        of value: Model,
        source: WordSource<Model>?,
        accept: Bool,
        _ restore: (inout WordPropertyRestorer<Model>) -> Void
    ) -> Model {
        guard !accept, let source, let previous = source.previous else { return value }
        var restorer = WordPropertyRestorer(value: value, read: source.original, previous: previous)
        restore(&restorer)
        return restorer.value
    }

    /// Whether resolving removes the mark that ends this paragraph, which joins it to the next one.
    static func losesParagraphMark(_ paragraph: SwiftOfficeCore.XMLElement, accept: Bool) -> Bool {
        let mark = paragraph.firstChild(localName: "pPr")?.firstChild(localName: "rPr")
        return mark?.elementChildren.contains { (accept ? deletions : insertions).contains($0.localName) } ?? false
    }

    /// `next` with the content of `first` in front; the surviving mark, and so the formatting, is that of `next`.
    static func join(
        _ first: SwiftOfficeCore.XMLElement,
        to next: SwiftOfficeCore.XMLElement
    ) -> SwiftOfficeCore.XMLElement {
        var joined = next
        joined.children = (next.elementChildren.filter { $0.localName == "pPr" }
            + (first.elementChildren + next.elementChildren).filter { $0.localName != "pPr" }).map { .element($0) }
        return joined
    }

    static func resolve(_ elements: [SwiftOfficeCore.XMLElement], accept: Bool) -> [SwiftOfficeCore.XMLElement] {
        var result: [SwiftOfficeCore.XMLElement] = []
        var unfinished: SwiftOfficeCore.XMLElement?
        for element in elements {
            var resolved = resolve(element, accept: accept)
            if element.localName == "p", var paragraph = resolved.first {
                if let first = unfinished { paragraph = join(first, to: paragraph) }
                unfinished = losesParagraphMark(element, accept: accept) ? paragraph : nil
                resolved = unfinished == nil ? [paragraph] : []
            } else if let first = unfinished, WordRangeMarkup.classify(element) == nil {
                if first.elementChildren.contains(where: { $0.localName != "pPr" }) { result.append(first) }
                unfinished = nil
            }
            result += resolved
        }
        return result + (unfinished.map { [$0] } ?? [])
    }

    static func mergeState(_ raw: String?) -> WordVerticalMerge? {
        switch raw {
        case "rest", "restart": .restart
        case "cont", "continue": .continue
        default: nil
        }
    }

    private static func resolve(_ element: SwiftOfficeCore.XMLElement, accept: Bool) -> [SwiftOfficeCore.XMLElement] {
        let name = element.localName
        guard name != shapePaths else { return [element] }
        if isMoveRange(name) || name.hasSuffix("Change") || cellMarks.contains(name) { return [] }
        let isInsertion = insertions.contains(name)
        if isInsertion || deletions.contains(name) {
            guard isInsertion == accept else { return [] }
            let content = accept ? element : restoringDeletedText(element)
            return resolve(content.elementChildren, accept: accept)
        }
        var copy = element
        if !accept, let change = element.firstChild(localName: name + "Change") {
            let kept: Set<String> = switch name {
            case "pPr": ["rPr", "sectPr"]
            case "sectPr": ["headerReference", "footerReference"]
            default: []
            }
            let previous = change.elementChildren.first?.elementChildren ?? []
            copy.children = (previous + element.elementChildren.filter { kept.contains($0.localName) }).map { .element($0) }
        }
        if name == "tcPr", let revision = element.firstChild(localName: "cellMerge"),
           !accept || element.firstChild(localName: "vMerge") == nil {
            let state = mergeState(revision.attribute(localName: accept ? "vMerge" : "vMergeOrig"))
            var properties = copy.elementChildren.filter { $0.localName != "vMerge" }
            if let state {
                properties.append(SwiftOfficeCore.XMLElement("w:vMerge", [("w:val", state.rawValue)]))
            }
            copy.children = WordPropertyPreservation.sorted(properties, order: WordPropertyPreservation.cellOrder).map { .element($0) }
        }
        guard copy.children.contains(where: { if case .element = $0 { true } else { false } }) else { return [copy] }
        copy.children = resolve(copy.elementChildren, accept: accept).map { .element($0) }
        return [copy]
    }

    /// `element` for a copy: tracked insertions and deletions of its text stay, as they show in the model. Records of
    /// tracked formatting, marks on paragraphs, rows and cells, and the link between the two ends of a move go.
    static func withoutTrackedProperties(_ element: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement {
        guard element.localName != shapePaths else { return element }
        var copy = element
        let holdsMarks = ["rPr", "trPr", "numPr"].contains(element.localName)
        copy.children = element.children.compactMap { child in
            guard case .element(let inner) = child else { return child }
            let name = inner.localName
            if name.hasSuffix("Change") || cellMarks.contains(name) || isMoveRange(name) { return nil }
            if holdsMarks, insertions.contains(name) || deletions.contains(name) { return nil }
            var kept = withoutTrackedProperties(inner)
            if name == "moveTo" { kept.name = "w:ins" }
            if name == "moveFrom" { kept = markingTextDeleted(kept, name: "w:del") }
            return .element(kept)
        }
        return copy
    }

    private static func markingTextDeleted(
        _ element: SwiftOfficeCore.XMLElement,
        name: String? = nil
    ) -> SwiftOfficeCore.XMLElement {
        var copy = element
        if let name { copy.name = name }
        if element.localName == "t" { copy.name = "w:delText" }
        if element.localName == "instrText" { copy.name = "w:delInstrText" }
        copy.children = element.children.map { child in
            if case .element(let inner) = child { .element(markingTextDeleted(inner)) } else { child }
        }
        return copy
    }

    private static func isMoveRange(_ name: String) -> Bool {
        name.hasPrefix("moveFromRange") || name.hasPrefix("moveToRange")
    }

    private static func restoringDeletedText(_ element: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement {
        var copy = element
        switch element.localName {
        case "delText": copy.name = element.name.replacingOccurrences(of: "delText", with: "t")
        case "delInstrText": copy.name = element.name.replacingOccurrences(of: "delInstrText", with: "instrText")
        default:
            copy.children = element.children.map { child in
                if case .element(let inner) = child { .element(restoringDeletedText(inner)) } else { child }
            }
        }
        return copy
    }
}

// MARK: - Resolving Tracked Changes in the Model

/// Puts back what a rejected formatting change replaced, property by property.
struct WordPropertyRestorer<Model> {
    private(set) var value: Model
    let read: Model
    let previous: Model

    init(value: Model, read: Model, previous: Model) {
        (self.value, self.read, self.previous) = (value, read, previous)
    }

    /// Restores the properties at `path` unless one of them was edited. Properties that only make sense together,
    /// such as a line spacing and its rule, are passed together.
    mutating func restore<each Value: Equatable>(_ path: repeat WritableKeyPath<Model, each Value>) {
        var isEdited = false
        repeat isEdited = isEdited || value[keyPath: each path] != read[keyPath: each path]
        guard !isEdited else { return }
        repeat value[keyPath: each path] = previous[keyPath: each path]
    }
}

extension WordTableRow {
    /// `nil` when resolving removes the row, or every cell in it.
    fileprivate func resolvingRevisions(accept: Bool) -> WordTableRow? {
        let marks = source.value?.firstChild("trPr")
        guard marks?.firstChild(localName: accept ? "del" : "ins") == nil else { return nil }
        let (row, source) = WordRevisionMarkup.resolve(self, source: source.value, accept: accept, isVerbatim: false) { value in
            var row = WordRevisionMarkup.restoringProperties(of: value, source: self.source.value, accept: accept) {
                $0.restore(\.isHeader)
                $0.restore(\.keepsTogether)
                $0.restore(\.height, \.isExactHeight)
            }
            row.source.value = nil
            row.cells = value.cells.compactMap { $0.resolvingRevisions(accept: accept) }
            return row
        }
        guard cells.isEmpty || !row.cells.isEmpty else { return nil }
        var result = row
        result.source.value = source
        return result
    }
}

extension WordTableCell {
    /// `nil` when resolving removes the cell.
    fileprivate func resolvingRevisions(accept: Bool) -> WordTableCell? {
        let marks = source.value?.firstChild("tcPr")
        guard marks?.firstChild(localName: accept ? "cellDel" : "cellIns") == nil else { return nil }
        var (cell, source) = WordRevisionMarkup.resolve(self, source: source.value, accept: accept, isVerbatim: false) { value in
            var cell = WordRevisionMarkup.restoringProperties(of: value, source: self.source.value, accept: accept) {
                $0.restore(\.columnSpan)
                $0.restore(\.verticalMerge)
                $0.restore(\.backgroundColor)
                $0.restore(\.borders)
                $0.restore(\.padding)
                $0.restore(\.verticalAlignment)
                $0.restore(\.textDirection)
            }
            cell.source.value = nil
            cell.blocks = WordBlock.resolvingRevisions(in: value.blocks, accept: accept)
            return cell
        }
        cell.source.value = source
        return cell
    }
}

extension WordTable {
    fileprivate func resolvingRevisions(accept: Bool) -> WordTable {
        var (table, source) = WordRevisionMarkup.resolve(self, source: source.value, accept: accept, isVerbatim: false) { value in
            var table = WordRevisionMarkup.restoringProperties(of: value, source: self.source.value, accept: accept) {
                $0.restore(\.columnWidths)
                $0.restore(\.hasBorders, \.borders)
                $0.restore(\.cellPadding)
                $0.restore(\.alignment)
                $0.restore(\.styleID)
                $0.restore(\.isRightToLeft)
                $0.restore(\.tableLook)
            }
            table.source.value = nil
            table.rows = value.rows.compactMap { $0.resolvingRevisions(accept: accept) }
            return table
        }
        table.source.value = source
        return table
    }
}

extension WordParagraph {
    fileprivate func resolvingRevisions(accept: Bool) -> WordParagraph {
        var (paragraph, source) = WordRevisionMarkup.resolve(self, source: source.value, accept: accept) { value in
            var paragraph = WordRevisionMarkup.restoringProperties(of: value, source: self.source.value, accept: accept) {
                $0.restore(\.style)
                $0.restore(\.alignment)
                $0.restore(\.list)
                $0.restore(\.spacingBefore)
                $0.restore(\.spacingAfter)
                $0.restore(\.lineSpacing, \.lineSpacingRule)
                $0.restore(\.indentLeft)
                $0.restore(\.indentRight)
                $0.restore(\.firstLineIndent)
                $0.restore(\.shadingColor)
                $0.restore(\.borders)
                $0.restore(\.tabStops)
                $0.restore(\.keepsWithNext)
                $0.restore(\.keepsLinesTogether)
                $0.restore(\.hasWidowControl)
                $0.restore(\.hasContextualSpacing)
                $0.restore(\.clearedTabStops)
                $0.restore(\.clearsShading)
                $0.restore(\.startsNewPage)
                $0.restore(\.isRightToLeft)
            }
            paragraph.source.value = nil
            paragraph.content = WordInline.resolvingRevisions(in: value.content, accept: accept)
            return paragraph
        }
        paragraph.source.value = source
        return paragraph
    }

    /// This paragraph and `next` as one, after the mark between them went away.
    fileprivate func joined(to next: WordParagraph) -> WordParagraph {
        var result = next
        result.content = WordInline.coalescedTextRuns(content + next.content)
        result.bookmarks = bookmarks + next.bookmarks.filter { !bookmarks.contains($0) }
        result.commentIDs = commentIDs + next.commentIDs.filter { !commentIDs.contains($0) }
        guard let first = source.value, let second = next.source.value, first.core.count == 1, let core = second.core.first,
              isAsRead(first.original), next.isAsRead(second.original),
              first.token === second.token, first.partPath == second.partPath else { return result }
        result.source.value = nil
        result.source.value = WordSource(
            [WordRevisionMarkup.join(first.core[0], to: core)] + second.core.dropFirst(),
            original: result, partPath: second.partPath, origin: second.origin,
            leading: first.leading + second.leading, trailing: first.trailing + second.trailing, split: second.split
        )
        return result
    }
}

extension WordSection {
    var hasRevisionMarkup: Bool { preservedSectPr.map { WordRevisionMarkup.isPresent(in: [$0]) } ?? false }

    mutating func resolveRevisions(accept: Bool) {
        if hasRevisionMarkup, let read = source.value {
            preservedSectPr = preservedSectPr.flatMap { WordRevisionMarkup.resolve([$0], accept: accept).first }
            let previous = accept ? nil : read.previous
            if let previous {
                var restorer = WordPropertyRestorer(value: self, read: read.original, previous: previous)
                restorer.restore(\.pageSetup.width, \.pageSetup.height)
                restorer.restore(\.pageSetup.margins.top)
                restorer.restore(\.pageSetup.margins.left)
                restorer.restore(\.pageSetup.margins.bottom)
                restorer.restore(\.pageSetup.margins.right)
                restorer.restore(\.pageSetup.margins.header)
                restorer.restore(\.pageSetup.margins.footer)
                restorer.restore(\.pageSetup.margins.gutter)
                restorer.restore(\.breakType)
                restorer.restore(\.hasDifferentFirstPage)
                restorer.restore(\.columnCount)
                restorer.restore(\.columnSpacing)
                restorer.restore(\.pageNumberStart)
                restorer.restore(\.pageBorders)
                restorer.restore(\.textDirection)
                restorer.restore(\.isRightToLeft)
                self = restorer.value
            }
            source.value = WordSectionSource(
                original: previous ?? read.original, breakParagraph: read.breakParagraph, breakControl: read.breakControl, token: read.token
            )
        }
        // An unmodeled change leaves the blocks equal to the snapshot, which would keep the part as it is.
        for (slot, snapshot) in preservedHeaderFooters where snapshot.blocks.contains(where: \.hasRevisionMarkup) {
            preservedHeaderFooters[slot]?.blocks = []
        }
        blocks = WordBlock.resolvingRevisions(in: blocks, accept: accept)
        header = header.map { WordBlock.resolvingRevisions(in: $0, accept: accept) }
        footer = footer.map { WordBlock.resolvingRevisions(in: $0, accept: accept) }
        firstPageHeader = firstPageHeader.map { WordBlock.resolvingRevisions(in: $0, accept: accept) }
        firstPageFooter = firstPageFooter.map { WordBlock.resolvingRevisions(in: $0, accept: accept) }
        evenPageHeader = evenPageHeader.map { WordBlock.resolvingRevisions(in: $0, accept: accept) }
        evenPageFooter = evenPageFooter.map { WordBlock.resolvingRevisions(in: $0, accept: accept) }
    }
}

extension WordBlock {
    /// Whether a tracked change shows in the XML behind this block, modeled or not.
    var hasRevisionMarkup: Bool {
        switch self {
        case .paragraph(let paragraph): paragraph.source.value.map { WordRevisionMarkup.isPresent(in: $0.core) } ?? false
        case .table(let table): table.source.value.map { WordRevisionMarkup.isPresent(in: $0.core) } ?? false
        case .pageBreak, .preserved: false
        }
    }

    /// Resolves every tracked change in a run of sibling blocks. A paragraph whose mark goes away continues in
    /// the next one; without a paragraph to continue in it stays, unless nothing is left of it.
    static func resolvingRevisions(in blocks: [WordBlock], accept: Bool) -> [WordBlock] {
        var result: [WordBlock] = []
        var unfinished: WordParagraph?
        for block in blocks {
            var next: WordParagraph?
            var losesMark = false
            switch block {
            case .paragraph(let paragraph):
                next = paragraph.resolvingRevisions(accept: accept)
                if let core = paragraph.source.value?.core, core.count == 1 {
                    losesMark = WordRevisionMarkup.losesParagraphMark(core[0], accept: accept)
                }
            case .pageBreak where unfinished != nil:
                next = WordParagraph(content: [.pageBreak])
            default:
                break
            }
            if let paragraph = next {
                let joined = unfinished?.joined(to: paragraph) ?? paragraph
                unfinished = losesMark ? joined : nil
                if !losesMark { result.append(.paragraph(joined)) }
                continue
            }
            var other = block
            if case .table(let table) = block {
                let resolved = table.resolvingRevisions(accept: accept)
                if resolved.rows.isEmpty, !table.rows.isEmpty { continue }
                other = .table(resolved)
            }
            if let paragraph = unfinished, !paragraph.content.isEmpty || !paragraph.bookmarks.isEmpty {
                result.append(.paragraph(paragraph))
            }
            unfinished = nil
            result.append(other)
        }
        return result + (unfinished.map { [.paragraph($0)] } ?? [])
    }
}
