import Foundation
import SwiftOfficeCore

// MARK: - Who May Keep the Identity of Imported XML

/// Where an imported value comes from. Values are plain structs, so callers copy, move and delete them freely;
/// the origin tells a copy or an equal twin from the original.
struct WordOrigin: Sendable {
    let token: WordImportToken
    /// Position in reading order; what an element holds comes before the element.
    let ordinal: Int
    /// Another value has the better claim to the source XML. A copy may reuse that XML, but identifiers, tracked
    /// formatting and comments belong to one place only.
    var isCopy = false

    static func areSame(_ lhs: WordOrigin?, _ rhs: WordOrigin?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        return lhs.token === rhs.token && lhs.ordinal == rhs.ordinal && lhs.isCopy == rhs.isCopy
    }
}

/// Hands out origins during one import.
final class WordOriginCounter {
    let token: WordImportToken
    private var last = 0

    init(token: WordImportToken) {
        self.token = token
    }

    func next() -> WordOrigin {
        last += 1
        return WordOrigin(token: token, ordinal: last)
    }
}

/// A model value with source XML. `==` ignores where a value comes from; `isAsRead` does not.
protocol WordSourced: Equatable {
    func hasSameSources(as other: Self) -> Bool
}

extension WordSourced {
    func isAsRead(_ read: Self) -> Bool { self == read && hasSameSources(as: read) }
}

extension WordParagraph: WordSourced {
    func hasSameSources(as other: WordParagraph) -> Bool {
        readComments.value?.token === other.readComments.value?.token
            && content.count == other.content.count && zip(content, other.content).allSatisfy { $0.isSameKind(as: $1) }
    }
}

extension WordTable: WordSourced {
    func hasSameSources(as other: WordTable) -> Bool {
        rows.count == other.rows.count && zip(rows, other.rows).allSatisfy {
            WordOrigin.areSame($0.source.value?.origin, $1.source.value?.origin) && $0.hasSameSources(as: $1)
        }
    }
}

extension WordTableRow: WordSourced {
    func hasSameSources(as other: WordTableRow) -> Bool {
        cells.count == other.cells.count && zip(cells, other.cells).allSatisfy {
            WordOrigin.areSame($0.source.value?.origin, $1.source.value?.origin) && $0.hasSameSources(as: $1)
        }
    }
}

extension WordTableCell: WordSourced {
    func hasSameSources(as other: WordTableCell) -> Bool { blocks.hasSameSources(as: other.blocks) }
}

extension WordImage: WordSourced {
    func hasSameSources(as other: WordImage) -> Bool { true }
}

extension WordChart: WordSourced {
    func hasSameSources(as other: WordChart) -> Bool { true }
}

extension WordShape: WordSourced {
    func hasSameSources(as other: WordShape) -> Bool { textBlocks.hasSameSources(as: other.textBlocks) }
}

extension [WordBlock] {
    func hasSameSources(as other: [WordBlock]) -> Bool {
        count == other.count && zip(self, other).allSatisfy { lhs, rhs in
            switch (lhs, rhs) {
            case (.paragraph(let lhs), .paragraph(let rhs)):
                WordOrigin.areSame(lhs.source.value?.origin, rhs.source.value?.origin) && lhs.hasSameSources(as: rhs)
            case (.table(let lhs), .table(let rhs)):
                WordOrigin.areSame(lhs.source.value?.origin, rhs.source.value?.origin) && lhs.hasSameSources(as: rhs)
            case (.preserved(let lhs), .preserved(let rhs)): WordOrigin.areSame(lhs.origin.value, rhs.origin.value)
            default: true
            }
        }
    }

    func isAsRead(_ read: [WordBlock]) -> Bool { self == read && hasSameSources(as: read) }
}

extension WordContentSnapshot {
    /// Whether nothing was edited, not even one value replaced by an equal one.
    func isAsRead(_ read: WordContentSnapshot) -> Bool {
        self == read && zip(stories, read.stories).allSatisfy { $0.hasSameSources(as: $1) }
    }

    private var stories: [[WordBlock]] {
        sections.flatMap(\.stories) + (footnotes + endnotes).map(\.blocks) + comments.map(\.blocks)
    }
}

// MARK: - Copies

extension WordSource {
    /// This source for a value that is not the original. `stripped` applies to `original` what the copy lost.
    fileprivate func asCopy(_ stripped: (Model) -> Model) -> WordSource {
        func copy(_ element: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement? {
            WordRangeMarkup.withoutComments(nil, in: WordRevisionMarkup.withoutTrackedProperties(element))
        }
        let copied = core.compactMap(copy)
        var origin = origin
        origin.isCopy = true
        // Markers between blocks stay with the original.
        return WordSource(
            copied, original: stripped(original), partPath: partPath, origin: origin, isVerbatim: isVerbatim,
            segments: copied.first?.elementChildren.count == core.first?.elementChildren.count ? segments : nil, control: control,
            run: run.flatMap(copy)
        )
    }
}

extension WordOpaque {
    /// Marks the source as a copy's without changing it, for comparing.
    fileprivate mutating func markAsCopy<Model>() where Value == WordSource<Model> {
        guard let source = value else { return }
        var origin = source.origin
        origin.isCopy = true
        value = WordSource(source.core, original: source.original, partPath: source.partPath, origin: origin, run: source.run)
    }
}

extension WordInline {
    /// The inline as it reads in the original of a copy; `nil` for a comment reference.
    fileprivate func strippedForCopy() -> WordInline? {
        switch self {
        case .commentReference: return nil
        case .text(var run):
            run.commentIDs = []
            run.format.resolveTrackedChange(accept: true)
            if run.contentControl?.source.value != nil { run.contentControl?.id = 0 }
            return .text(run)
        case .field(var field):
            field.format.resolveTrackedChange(accept: true)
            return .field(field)
        case .revision(var revision):
            revision.id = 0
            revision.content = revision.content.compactMap { $0.strippedForCopy() }
            return .revision(revision)
        case .image(var image):
            image.source.markAsCopy()
            return .image(image)
        case .chart(var chart):
            chart.source.markAsCopy()
            return .chart(chart)
        case .shape(var shape):
            shape.source.markAsCopy()
            shape.textBlocks = shape.textBlocks.map { $0.strippedForCopy() }
            return .shape(shape)
        case .preserved(var node):
            node.origin.value?.isCopy = true
            return .preserved(node)
        default: return self
        }
    }
}

extension WordParagraph {
    fileprivate func strippedForCopy() -> WordParagraph {
        var paragraph = self
        paragraph.commentIDs = []
        paragraph.content = content.compactMap { $0.strippedForCopy() }
        return paragraph
    }
}

extension WordTableRow {
    fileprivate func strippedForCopy() -> WordTableRow {
        var row = self
        for index in row.cells.indices {
            row.cells[index].source.markAsCopy()
            row.cells[index].blocks = cells[index].blocks.map { $0.strippedForCopy() }
        }
        return row
    }
}

extension WordTable {
    fileprivate func strippedForCopy() -> WordTable {
        var table = self
        table.rows = rows.map { row in
            var row = row.strippedForCopy()
            row.source.markAsCopy()
            return row
        }
        return table
    }
}

extension WordBlock {
    /// The block as it reads in the original of a copy, with everything in it marked as copied.
    fileprivate func strippedForCopy() -> WordBlock {
        switch self {
        case .paragraph(let paragraph):
            var copy = paragraph.strippedForCopy()
            copy.source.markAsCopy()
            return .paragraph(copy)
        case .table(let table):
            var copy = table.strippedForCopy()
            copy.source.markAsCopy()
            return .table(copy)
        case .preserved(var node):
            node.origin.value?.isCopy = true
            return .preserved(node)
        case .pageBreak: return self
        }
    }
}

// MARK: - Claims

/// Visits everything with an origin, always in the same order: first to see who claims what, then to turn the
/// losing claims into copies.
private struct WordClaimWalk {
    let token: WordImportToken
    var ordinals: [Int64] = []
    /// Whether the claim at the same position in `ordinals` is made inside the element that held the source.
    private var isInContainer: [Bool] = []
    /// Positions in `ordinals` that lose; `nil` during the first walk.
    var losers: Set<Int>?
    /// Ordinals with several claims, during the walk that finds out which of them still read as the source.
    private var contested: Set<Int64> = []
    private(set) var holdsForeignContent = false
    private var tokens: [WordImportToken]
    private var unedited: Set<Int> = []

    init(token: WordImportToken, losers: Set<Int>? = nil) {
        self.token = token
        tokens = [token]
        self.losers = losers
    }

    /// `contained` holds what the element around the value held when it was read.
    private mutating func loses(_ origin: WordOrigin?, contained: Set<Int> = []) -> Bool {
        // What became a copy earlier, when changes were resolved, has given up its claim.
        guard let origin, !origin.isCopy else { return false }
        if origin.token !== token { holdsForeignContent = true }
        defer {
            ordinals.append(position(origin))
            isInContainer.append(contained.contains(origin.ordinal))
        }
        return losers?.contains(ordinals.count) ?? false
    }

    /// The ordinal, unique also with content of other documents around.
    private mutating func position(_ origin: WordOrigin) -> Int64 {
        if origin.token === token { return Int64(origin.ordinal) }
        let index = tokens.firstIndex { $0 === origin.token } ?? tokens.count
        if index == tokens.count { tokens.append(origin.token) }
        return Int64(index) << 40 + Int64(origin.ordinal)
    }

    private mutating func loses<Model: WordSourced>(
        _ source: WordSource<Model>?,
        of value: Model,
        contained: Set<Int>
    ) -> Bool {
        if let source, contested.contains(position(source.origin)), value.isAsRead(source.original) { unedited.insert(ordinals.count) }
        return loses(source?.origin, contained: contained)
    }

    /// A walk that also tells which claims on the contested ordinals are unedited.
    func judging() -> WordClaimWalk? {
        let contested = Dictionary(grouping: ordinals, by: { $0 }).filter { $0.value.count > 1 }
        guard !contested.isEmpty else { return nil }
        var walk = WordClaimWalk(token: token)
        walk.contested = Set(contested.keys)
        return walk
    }

    private static func ordinals(_ blocks: [WordBlock]?) -> Set<Int> {
        Set((blocks ?? []).compactMap { block in
            switch block {
            case .paragraph(let paragraph): paragraph.source.value?.origin.ordinal
            case .table(let table): table.source.value?.origin.ordinal
            case .preserved(let node): node.origin.value?.ordinal
            case .pageBreak: nil
            }
        })
    }

    private static func ordinals(_ content: [WordInline]?) -> Set<Int> {
        Set((content ?? []).flatMap { inline -> [Int] in
            switch inline {
            case .image(let image): [image.source.value?.origin.ordinal].compactMap { $0 }
            case .chart(let chart): [chart.source.value?.origin.ordinal].compactMap { $0 }
            case .shape(let shape): [shape.source.value?.origin.ordinal].compactMap { $0 }
            case .preserved(let node): [node.origin.value?.ordinal].compactMap { $0 }
            case .revision(let revision): Array(ordinals(revision.content))
            default: []
            }
        })
    }

    mutating func visit(_ blocks: inout [WordBlock], contained: Set<Int> = []) {
        for index in blocks.indices {
            switch blocks[index] {
            case .paragraph(var paragraph):
                visit(&paragraph.content, contained: Self.ordinals(paragraph.source.value?.original.content))
                // `WordInlineClaims` decides about its comments and tracked changes: some may have moved here.
                if loses(paragraph.source.value, of: paragraph, contained: contained) {
                    paragraph.source.value = paragraph.source.value?.asCopy { $0.strippedForCopy() }
                }
                if losers != nil { blocks[index] = .paragraph(paragraph) }
            case .table(var table):
                let rowOrdinals = Set((table.source.value?.original.rows ?? []).compactMap { $0.source.value?.origin.ordinal })
                for row in table.rows.indices {
                    let original = table.rows[row].source.value?.original.cells ?? []
                    let cellOrdinals = Set(original.compactMap { $0.source.value?.origin.ordinal })
                    for cell in table.rows[row].cells.indices {
                        let held = Self.ordinals(table.rows[row].cells[cell].source.value?.original.blocks)
                        visit(&table.rows[row].cells[cell].blocks, contained: held)
                        if loses(table.rows[row].cells[cell].source.value?.origin, contained: cellOrdinals) {
                            let source = table.rows[row].cells[cell].source.value
                            table.rows[row].cells[cell].source.value = source?.asCopy { cell in
                                var copy = cell
                                copy.blocks = cell.blocks.map { $0.strippedForCopy() }
                                return copy
                            }
                        }
                    }
                    if loses(table.rows[row].source.value?.origin, contained: rowOrdinals) {
                        table.rows[row].source.value = table.rows[row].source.value?.asCopy { $0.strippedForCopy() }
                    }
                }
                if loses(table.source.value, of: table, contained: contained) {
                    table.source.value = table.source.value?.asCopy { $0.strippedForCopy() }
                }
                if losers != nil { blocks[index] = .table(table) }
            case .preserved(var node):
                if loses(node.origin.value, contained: contained) {
                    node.origin.value?.isCopy = true
                    blocks[index] = .preserved(node)
                }
            case .pageBreak: break
            }
        }
    }

    private mutating func visit(_ content: inout [WordInline], contained: Set<Int>) {
        for index in content.indices {
            switch content[index] {
            case .image(var image):
                guard loses(image.source.value?.origin, contained: contained) else { continue }
                image.source.value = image.source.value?.asCopy { $0 }
                content[index] = .image(image)
            case .chart(var chart):
                guard loses(chart.source.value?.origin, contained: contained) else { continue }
                chart.source.value = chart.source.value?.asCopy { $0 }
                content[index] = .chart(chart)
            case .shape(var shape):
                visit(&shape.textBlocks, contained: Self.ordinals(shape.source.value?.original.textBlocks))
                if loses(shape.source.value?.origin, contained: contained) {
                    shape.source.value = shape.source.value?.asCopy { shape in
                        var copy = shape
                        copy.textBlocks = shape.textBlocks.map { $0.strippedForCopy() }
                        return copy
                    }
                }
                if losers != nil { content[index] = .shape(shape) }
            case .preserved(var node):
                guard loses(node.origin.value, contained: contained) else { continue }
                node.origin.value?.isCopy = true
                content[index] = .preserved(node)
            case .revision(var revision):
                visit(&revision.content, contained: contained)
                if losers != nil { content[index] = .revision(revision) }
            default: continue
            }
        }
    }

    /// The claims that lose against another one on the same origin. The winner is the claim in the original place:
    /// inside the element that held it, then in the reading order that most claims share, then next to an original
    /// neighbour, then the one that still reads as the source, then the first.
    func losingClaims() -> Set<Int> {
        let claims = Dictionary(grouping: ordinals.indices, by: { ordinals[$0] }).values.filter { $0.count > 1 }
        guard !claims.isEmpty else { return [] }
        let before = Self.increasingRunLengths(ordinals)
        let after = Self.increasingRunLengths(ordinals.reversed().map { -$0 })
        let longest = before.max() ?? 0
        // Copies next to each other share their neighbours.
        let previous = Self.neighbours(ordinals)
        let next = Self.neighbours(ordinals.reversed())
        func rank(_ index: Int) -> Int {
            let isInPlace = before[index] + after[ordinals.count - 1 - index] - 1 == longest
            let hasPredecessor = previous[index] == ordinals[index] - 1
            let hasSuccessor = next[ordinals.count - 1 - index] == ordinals[index] + 1
            let place = (isInContainer[index] ? 8 : 0) + (isInPlace ? 4 : 0) + (hasPredecessor ? 1 : 0) + (hasSuccessor ? 1 : 0)
            return 2 * place + (unedited.contains(index) ? 1 : 0)
        }
        return Set(claims.flatMap { claimants -> [Int] in
            let ranks = claimants.map(rank)
            let winner = ranks.firstIndex(of: ranks.max() ?? 0)
            return claimants.enumerated().filter { $0.offset != winner }.map(\.element)
        })
    }

    /// For each value, the closest different one before it.
    private static func neighbours(_ values: [Int64]) -> [Int64?] {
        var result = [Int64?](repeating: nil, count: values.count)
        for index in values.indices.dropFirst() {
            result[index] = values[index - 1] == values[index] ? result[index - 1] : values[index - 1]
        }
        return result
    }

    /// For each value, the length of the longest increasing subsequence that ends with it.
    private static func increasingRunLengths(_ values: [Int64]) -> [Int] {
        var tails: [Int64] = []
        return values.map { value in
            var (low, high) = (0, tails.count)
            while low < high {
                let middle = (low + high) / 2
                if tails[middle] < value { low = middle + 1 } else { high = middle }
            }
            if low == tails.count { tails.append(value) } else { tails[low] = value }
            return low + 1
        }
    }
}

extension WordDocument {
    /// The document in which every imported identity has exactly one holder.
    func claimingEachSourceOnce() -> WordDocument {
        var result = resolvingReferences().document
        for index in result.sections.indices { result.sections[index].dropForeignParts(token: importToken) }
        guard let importToken else { return result }
        var walk = WordClaimWalk(token: importToken)
        result.forEachStory { blocks, _ in walk.visit(&blocks) }
        if walk.holdsForeignContent { result.forEachStory { blocks, _ in blocks.dropForeignTableChanges(token: importToken) } }
        if var judge = walk.judging() {
            result.forEachStory { blocks, _ in judge.visit(&blocks) }
            walk = WordClaimWalk(token: importToken, losers: judge.losingClaims())
            result.forEachStory { blocks, _ in walk.visit(&blocks) }
        }
        var inlines = WordInlineClaims(token: importToken, comments: result.comments, imported: importedCommentIDs)
        result.forEachStory { blocks, isBody in blocks.forEachParagraph { inlines.register($0, isInBody: isBody && !$1) } }
        guard inlines.decide() else { return result }
        result.forEachStory { blocks, _ in blocks.updateEachParagraph { inlines.settle(&$0) } }
        return result
    }

    /// Every story that a save writes from the model, in reading order, and whether it is the body.
    mutating func forEachStory(_ body: (_ blocks: inout [WordBlock], _ isBody: Bool) -> Void) {
        var updated = sections
        let slots: [(String, WritableKeyPath<WordSection, [WordBlock]?>)] = [
            ("header:default", \.header), ("header:first", \.firstPageHeader), ("header:even", \.evenPageHeader),
            ("footer:default", \.footer), ("footer:first", \.firstPageFooter), ("footer:even", \.evenPageFooter)
        ]
        for index in updated.indices {
            body(&updated[index].blocks, true)
            for (slot, path) in slots {
                // Sections share the part of an unedited header.
                guard var blocks = updated[index][keyPath: path],
                      updated[index].preservedHeaderFooters[slot].map({ blocks.isAsRead($0.blocks) }) != true else { continue }
                body(&blocks, false)
                updated[index][keyPath: path] = blocks
            }
        }
        sections = updated
        for index in footnotes.indices { body(&footnotes[index].blocks, false) }
        for index in endnotes.indices { body(&endnotes[index].blocks, false) }
        for index in comments.indices { body(&comments[index].blocks, false) }
    }
}

extension [WordBlock] {
    func forEachParagraph(isInShape: Bool = false, _ body: (_ paragraph: WordParagraph, _ isInShape: Bool) -> Void) {
        for block in self {
            switch block {
            case .paragraph(let paragraph):
                body(paragraph, isInShape)
                paragraph.content.forEachShape { $0.textBlocks.forEachParagraph(isInShape: true, body) }
            case .table(let table):
                for row in table.rows { for cell in row.cells { cell.blocks.forEachParagraph(isInShape: isInShape, body) } }
            case .pageBreak, .preserved: break
            }
        }
    }

    mutating func updateEachParagraph(_ body: (inout WordParagraph) throws -> Void) rethrows {
        for index in indices {
            switch self[index] {
            case .paragraph(var paragraph):
                try body(&paragraph)
                try paragraph.content.updateEachShape { try $0.textBlocks.updateEachParagraph(body) }
                self[index] = .paragraph(paragraph)
            case .table(var table):
                for row in table.rows.indices {
                    for cell in table.rows[row].cells.indices { try table.rows[row].cells[cell].blocks.updateEachParagraph(body) }
                }
                self[index] = .table(table)
            case .pageBreak, .preserved: break
            }
        }
    }
}

extension WordSection {
    /// A section of another file is written without what refers to the parts of that file: its headers, which the
    /// model has as well, the paragraph that ended it and printer settings.
    fileprivate mutating func dropForeignParts(token: WordImportToken?) {
        guard let source = source.value, source.token !== token else { return }
        preservedHeaderFooters = [:]
        preservedSectPr?.children.removeAll { if case .element(let child) = $0 { child.localName == "printerSettings" } else { false } }
        self.source.value = WordSectionSource(
            original: source.original, breakParagraph: nil, previous: source.previous, token: source.token
        )
    }
}

extension [WordBlock] {
    /// Tables from another document are written without what the source records of tracked changes to them.
    fileprivate mutating func dropForeignTableChanges(token: WordImportToken) {
        for index in indices {
            guard case .table(var table) = self[index] else { continue }
            table.source.dropChanges(unless: token)
            for row in table.rows.indices {
                table.rows[row].source.dropChanges(unless: token)
                for cell in table.rows[row].cells.indices {
                    table.rows[row].cells[cell].source.dropChanges(unless: token)
                    table.rows[row].cells[cell].blocks.dropForeignTableChanges(token: token)
                }
            }
            self[index] = .table(table)
        }
    }
}

extension WordOpaque {
    fileprivate mutating func dropChanges<Model>(unless token: WordImportToken) where Value == WordSource<Model> {
        guard let source = value, source.token !== token else { return }
        value = WordSource(
            source.core.map(WordRevisionMarkup.withoutTrackedProperties), original: source.original, partPath: source.partPath,
            origin: source.origin, isVerbatim: false, control: source.control
        )
    }
}

extension [WordInline] {
    fileprivate func forEachShape(_ body: (WordShape) -> Void) {
        for inline in self {
            if case .shape(let shape) = inline { body(shape) }
            if case .revision(let revision) = inline { revision.content.forEachShape(body) }
        }
    }

    fileprivate mutating func updateEachShape(_ body: (inout WordShape) throws -> Void) rethrows {
        for index in indices {
            if case .shape(var shape) = self[index] {
                try body(&shape)
                self[index] = .shape(shape)
            } else if case .revision(var revision) = self[index] {
                try revision.content.updateEachShape(body)
                self[index] = .revision(revision)
            }
        }
    }
}

/// Claims on what belongs to parts of a paragraph: comments and their references, tracked changes, tracked formatting
/// and content controls. Callers move these between paragraphs, so each finds its holder on its own. The paragraph
/// it was read in comes first, as long as it is no copy and still has it.
private struct WordInlineClaims {
    private enum Key: Hashable {
        case format(ObjectIdentifier)
        case control(ObjectIdentifier)
        case revision(Int)
        case reference(Int)
        case comment(Int)
    }

    /// A paragraph that comments cover.
    private struct Coverage {
        let paragraph: Int
        let isHome: Bool
        let isCopy: Bool
    }

    private let token: WordImportToken
    private let removedComments: Set<Int>
    private var homes: [Key: Int] = [:]
    /// Units of text the original had. Splitting a run leaves every piece its claim; copying one exceeds this.
    private var available: [Key: Int] = [:]
    private var taken: [Key: Int] = [:]
    private var coverage: [Int: [Coverage]] = [:]
    /// For each comment, the paragraphs that keep it.
    private var keepers: [Int: Set<Int>] = [:]
    /// Number of paragraphs of the body with text up to each paragraph, without copies and new ones.
    private var ownText: [Int] = []
    private var settledCount = 0
    private var hasClaims = false

    init(token: WordImportToken, comments: [WordComment], imported: Set<Int>) {
        self.token = token
        removedComments = imported.subtracting(comments.map(\.id))
    }

    private static func claims(_ inline: WordInline) -> [(key: Key, units: Int)] {
        switch inline {
        case .text(let run):
            let control = run.contentControl?.source.value.map { (Key.control(ObjectIdentifier($0)), 0) }
            return [tracked(run.format, units: inline.unitCount), control].compactMap { $0 } + run.commentIDs.map { (.comment($0), 0) }
        case .field(let field): return [tracked(field.format, units: 1)].compactMap { $0 }
        case .revision(let revision): return revision.id > 0 ? [(.revision(revision.id), 1)] : []
        case .commentReference(let reference): return [(.reference(reference.id), 1)]
        default: return []
        }
    }

    private static func tracked(_ format: WordRunFormat, units: Int) -> (Key, Int)? {
        guard let source = format.source.value, source.previous != nil else { return nil }
        return (.format(ObjectIdentifier(source)), units)
    }

    private static func allClaims(_ paragraph: WordParagraph) -> [(key: Key, units: Int)] {
        func inlines(_ content: [WordInline]) -> [(key: Key, units: Int)] {
            content.flatMap { inline -> [(key: Key, units: Int)] in
                guard case .revision(let revision) = inline else { return claims(inline) }
                return claims(inline) + inlines(revision.content)
            }
        }
        return inlines(paragraph.content) + paragraph.commentIDs.map { (.comment($0), 0) }
    }

    mutating func register(_ paragraph: WordParagraph, isInBody: Bool) {
        let index = ownText.count
        let source = paragraph.source.value
        let isOwn = source.map { $0.token === token && !$0.origin.isCopy } ?? false
        ownText.append((ownText.last ?? 0) + (isOwn && isInBody && !paragraph.plainText.isEmpty ? 1 : 0))
        let current = Self.allClaims(paragraph)
        guard !current.isEmpty else { return }
        hasClaims = true
        let present = Set(current.map(\.key))
        var original: Set<Key> = []
        if isOwn, let source {
            for (key, units) in Self.allClaims(source.original) where present.contains(key) {
                original.insert(key)
                homes[key] = homes[key] ?? index
                available[key, default: 0] += units
            }
        }
        guard isInBody else { return }
        for case .comment(let id) in present {
            coverage[id, default: []].append(Coverage(
                paragraph: index, isHome: original.contains(.comment(id)), isCopy: source?.origin.isCopy ?? false
            ))
        }
    }

    /// Chooses the paragraphs that keep each comment. A saved comment covers everything from its first to its last
    /// text, so paragraphs of the original that it does not cover must not come in between.
    mutating func decide() -> Bool {
        for (id, all) in coverage {
            let hasHome = all.contains(where: \.isHome)
            var groups: [[Coverage]] = []
            for item in all where !hasHome || !item.isCopy {
                if let last = groups.last?.last, ownText[item.paragraph - 1] == ownText[last.paragraph] {
                    groups[groups.count - 1].append(item)
                } else {
                    groups.append([item])
                }
            }
            let homes = groups.map { $0.filter(\.isHome).count }
            let best = homes.firstIndex(of: homes.max() ?? 0) ?? 0
            keepers[id] = Set(groups[best].map(\.paragraph))
        }
        return hasClaims
    }

    mutating func settle(_ paragraph: inout WordParagraph) {
        defer { settledCount += 1 }
        paragraph.commentIDs = paragraph.commentIDs.filter(keepsComment)
        paragraph.content = settled(paragraph.content)
    }

    private func keepsComment(_ id: Int) -> Bool {
        !removedComments.contains(id) && keepers[id]?.contains(settledCount) ?? true
    }

    private mutating func settled(_ content: [WordInline]) -> [WordInline] {
        content.compactMap { inline in
            var result = inline
            if case .revision(var revision) = inline {
                revision.content = settled(revision.content)
                result = .revision(revision)
            }
            for (key, units) in Self.claims(inline) {
                let isKept = switch key {
                case .comment(let id): keepsComment(id)
                case .reference(let id): !removedComments.contains(id) && take(key, units: units)
                default: take(key, units: units)
                }
                guard !isKept else { continue }
                switch (key, result) {
                case (.reference, _): return nil
                case (.comment(let id), .text(var run)):
                    run.commentIDs.removeAll { $0 == id }
                    result = .text(run)
                case (.format, .text(var run)):
                    run.format.resolveTrackedChange(accept: true)
                    result = .text(run)
                case (.format, .field(var field)):
                    field.format.resolveTrackedChange(accept: true)
                    result = .field(field)
                case (.control, .text(var run)):
                    run.contentControl?.id = 0
                    result = .text(run)
                case (.revision, .revision(var revision)):
                    revision.id = 0
                    result = .revision(revision)
                default: break
                }
            }
            return result
        }
    }

    private mutating func take(_ key: Key, units: Int) -> Bool {
        if let home = homes[key], home != settledCount { return false }
        switch key {
        case .control: return true
        // Nothing refers to the ID of a tracked change, so one that moved can have a new one.
        case .revision where homes[key] == nil: return false
        default: break
        }
        let before = taken[key, default: 0]
        guard before == 0 || before < available[key, default: 0] else { return false }
        taken[key, default: 0] += max(units, 1)
        return true
    }
}

// MARK: - New Identifiers

extension WordWriter {
    /// Source XML for a copy: the same content under identifiers of its own.
    mutating func withNewIdentifiers(_ element: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement {
        var shapeNames: [String: String] = [:]
        return renumbered(element, shapeNames: &shapeNames)
    }

    private mutating func renumbered(
        _ element: SwiftOfficeCore.XMLElement,
        shapeNames: inout [String: String]
    ) -> SwiftOfficeCore.XMLElement {
        var copy = element
        copy.attributes.removeAll { ["paraId", "textId", "anchorId", "editId"].contains($0.localName) }
        func setID(_ value: String) {
            for index in copy.attributes.indices where copy.attributes[index].localName == "id" {
                copy.attributes[index].value = value
            }
        }
        let oldID = element.attribute(localName: "id") ?? ""
        switch element.localName {
        case "docPr", "cNvPr":
            setID(String(drawingID))
            drawingID += 1
        case "bookmarkStart":
            let id = String(bookmarkID)
            bookmarkID += 1
            copiedBookmarks[oldID] = id
            setID(id)
        case "bookmarkEnd":
            // Without a start in the copy, `repairPairs` finds no partner for the new ID and drops the end.
            let id = copiedBookmarks.removeValue(forKey: oldID) ?? String(bookmarkID)
            bookmarkID += 1
            setID(id)
        case "ins", "del", "moveFrom", "moveTo", "rPrChange", "pPrChange":
            setID(String(revisionID))
            revisionID += 1
        case "fldChar":
            WordFieldMarkup.renumber(&copy, using: &copiedFields)
        case "sdtPr":
            copy.children.removeAll { if case .element(let child) = $0 { child.localName == "id" } else { false } }
        case "shapetype": break
        case "OLEObject":
            for index in copy.attributes.indices where copy.attributes[index].name == "ShapeID" {
                copy.attributes[index].value = shapeNames[copy.attributes[index].value] ?? copy.attributes[index].value
            }
        default:
            guard element.prefix == "v", !oldID.isEmpty else { break }
            let name = "\(oldID)_\(drawingID)"
            drawingID += 1
            shapeNames[oldID] = name
            for index in copy.attributes.indices where ["id", "o:spid"].contains(copy.attributes[index].name) {
                copy.attributes[index].value = name
            }
        }
        for index in copy.children.indices {
            if case .element(let child) = copy.children[index] {
                copy.children[index] = .element(renumbered(child, shapeNames: &shapeNames))
            }
        }
        return copy
    }
}
