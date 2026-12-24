import SwiftOfficeCore

// MARK: - References to Notes and Comments

/// The number by which text refers to a footnote, an endnote or a comment.
///
/// `WordInline.footnoteReference(1)` creates one, which means the note with that number in the document around it. A
/// reference that was read from a file remembers which file, so that text copied into another document never refers to
/// a note or comment there that only has the same number.
///
/// JSON is plain data: a decoded reference means the note with its number in the document around it, like one that
/// you create. The same goes for text copied between two documents that were both built in code.
public struct WordReference: Sendable, Hashable, Codable, ExpressibleByIntegerLiteral {
    /// The `id` of the note or comment. A number that you set means a note or comment of the document around it.
    public var id: Int {
        didSet { token.value = nil }
    }
    var token = WordOpaque<WordImportToken>()
    /// `w:customMarkFollows`: the text behind the reference is its mark. It has no number and is not counted.
    var hasOwnMark = WordOpaque<Bool>()

    /// A reference to the note or comment that has this number in the document around it.
    public init(_ id: Int) { self.id = id }

    public init(integerLiteral value: Int) { self.init(value) }

    init(_ id: Int, readBy token: WordImportToken) {
        self.id = id
        self.token.value = token
    }

    /// The same mark for another note.
    func renumbered(_ id: Int) -> WordReference {
        var copy = self
        copy.id = id
        return copy
    }

    public init(from decoder: any Decoder) throws {
        self.init(try decoder.singleValueContainer().decode(Int.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(id)
    }
}

extension WordInline {
    public static func footnoteReference(_ id: Int) -> WordInline { .footnoteReference(WordReference(id)) }
    public static func endnoteReference(_ id: Int) -> WordInline { .endnoteReference(WordReference(id)) }
    public static func commentReference(_ id: Int) -> WordInline { .commentReference(WordReference(id)) }
}

/// The file and the number that a note or comment was read under. It stays the same one, whatever the caller changes.
struct WordNumberedOrigin: Sendable {
    let token: WordImportToken
    let id: Int
}

/// The comment that a copy repeats. Comments that were copied together, such as replies, have the same `round`.
struct WordCopiedComment: Sendable {
    let id: Int
    let round: Int
}

/// The numbers in `commentIDs` that came from a file, which the caller may have added to since.
final class WordReadComments: Sendable {
    let token: WordImportToken
    let ids: [Int]

    init(_ ids: [Int], readBy token: WordImportToken) {
        (self.ids, self.token) = (ids, token)
    }

    static func origin(of ids: [Int], readBy token: WordImportToken) -> WordOpaque<WordReadComments> {
        WordOpaque(value: ids.isEmpty ? nil : WordReadComments(ids, readBy: token))
    }
}

/// Finds out what the references of a document mean, going through its text in reading order.
private struct WordReferenceResolver {
    enum Kind { case footnote, endnote, comment }

    private struct Holder {
        let origin: WordNumberedOrigin?
        /// The number in the saved document.
        let number: Int
        let isForeign: Bool
    }

    private struct Key: Hashable {
        let kind: Kind
        let id: Int
        let token: ObjectIdentifier?
    }

    private let home: WordImportToken?
    private let importedComments: Set<Int>
    private let keepsOrphans: Bool
    /// Numbers in the text. A new number must not give a reference without a note a meaning.
    private let mentioned: () -> Set<Int>
    /// Notes and comments by the number that they have here.
    private var holders: [Kind: [Int: [Holder]]] = [:]
    /// How many references with the same number and origin came before.
    private var seen: [Key: Int] = [:]
    /// Numbers of notes that were copied, until a reference to them is found.
    private var unreached: [Kind: Set<Int>] = [:]
    /// Numbers of notes and comments that have their reference.
    private var referenced: [Kind: Set<Int>] = [:]
    /// How many references to a comment the text has. Marks behind one of them belong to the next, if there is one.
    private var totals: [Key: Int] = [:]
    /// Numbers of copies of a comment whose marks came before the reference.
    private var planned: [Key: [Int: Int]] = [:]
    /// Further notes and comments: the number of the one that each repeats, and its own.
    private(set) var copies: [Kind: [(of: Int, number: Int)]] = [:]
    private var used: [Kind: Set<Int>] = [:]
    private var sizes: [Kind: [Int: Int]] = [:]
    /// How much text copies of notes may add. A file could refer to one long note thousands of times.
    private var budget = 10_000_000
    private(set) var isChanged = false
    /// Whether text refers to a note that did not come along.
    private(set) var hasStray = false
    /// Whether a copied note or comment, or a note that the caller made, has no reference.
    var hasUnreached: Bool {
        func isAlone(_ note: WordNote, _ kind: Kind) -> Bool {
            note.origin.value == nil && referenced[kind]?.contains(note.id) != true
        }
        return unreached.values.contains { !$0.isEmpty } || footnotes.contains { isAlone($0, .footnote) }
            || endnotes.contains { isAlone($0, .endnote) }
    }
    private(set) var footnotes: [WordNote] = []
    private(set) var endnotes: [WordNote] = []
    private(set) var comments: [WordComment] = []

    init(_ document: WordDocument, keepsOrphans: Bool) {
        home = document.home
        importedComments = document.importedCommentIDs
        self.keepsOrphans = keepsOrphans
        mentioned = { document.mentionedNumbers }
        footnotes = numbered(document.footnotes, kind: .footnote, origin: \.origin.value, id: \.id)
        endnotes = numbered(document.endnotes, kind: .endnote, origin: \.origin.value, id: \.id)
        // Marks of removed comments may still be in the source, so their numbers stay unused.
        comments = numbered(document.comments, kind: .comment, origin: \.origin.value, id: \.id, reserved: document.importedCommentIDs)
        guard !comments.isEmpty else { return }
        document.forEachInline { inline in
            guard case .commentReference(let reference) = inline else { return }
            totals[Key(kind: .comment, id: reference.id, token: reference.token.value.map(ObjectIdentifier.init)), default: 0] += 1
        }
    }

    /// Notes from other files, and further copies of a note, get a new number if theirs is taken. So does every note
    /// with a number that a file cannot hold.
    private mutating func numbered<Item>(
        _ source: [Item],
        kind: Kind,
        origin: KeyPath<Item, WordNumberedOrigin?>,
        id: WritableKeyPath<Item, Int>,
        reserved: Set<Int> = []
    ) -> [Item] {
        var items = source
        var taken = reserved
        var read: Set<Key> = []
        // Notes of this document choose first.
        let isForeign = items.map { item in
            item[keyPath: origin].map { $0.token !== home && $0.id == item[keyPath: id] } ?? false
        }
        var needsNumber = isForeign
        for foreign in [false, true] {
            for index in items.indices where isForeign[index] == foreign {
                let number = items[index][keyPath: id]
                let origin = items[index][keyPath: origin].flatMap { $0.id == number ? $0 : nil }
                let isCopy = origin.map { !read.insert(Key(kind: kind, id: number, token: ObjectIdentifier($0.token))).inserted } ?? false
                let isValid = (0...Int(Int32.max)).contains(number) || (origin != nil && !foreign)
                let isFree = taken.insert(number).inserted || !foreign
                needsNumber[index] = isCopy || !isValid || !isFree
            }
        }
        if needsNumber.contains(true) { taken.formUnion(mentioned()) }
        var next = WordXML.nextNumber(after: taken)
        for index in items.indices {
            let old = items[index][keyPath: id]
            if needsNumber[index] {
                while !taken.insert(next).inserted { next += 1 }
                items[index][keyPath: id] = next
                isChanged = true
            }
            let number = items[index][keyPath: id]
            if needsNumber[index] || isForeign[index] { unreached[kind, default: []].insert(number) }
            holders[kind, default: [:]][old, default: []].append(
                Holder(origin: items[index][keyPath: origin], number: number, isForeign: isForeign[index])
            )
        }
        return items
    }

    /// The number of the note that a reference means; `nil` if it goes, because there is none. The n-th copy of a
    /// reference means the n-th copy of its note, or the last one if there are fewer. Marks of a comment around text
    /// come before its reference and belong to it.
    private mutating func number(_ kind: Kind, _ id: Int, readBy token: WordImportToken?, isReference: Bool = true) -> Int? {
        let all = holders[kind]?[id] ?? []
        var own: [Holder]
        if let token {
            own = all.filter { $0.origin.map { $0.token === token && $0.id == id } ?? false }
            if own.isEmpty, token === home { own = all.filter { $0.origin.map { _ in false } ?? true } }
        } else {
            own = all.filter { !$0.isForeign }
            if own.isEmpty { own = all }
        }
        guard !own.isEmpty else {
            if token != nil, token !== home || !all.isEmpty {
                (hasStray, isChanged) = (true, true)
                return nil
            }
            // The note was deleted, or never there. Files often have marks of comments that they lack, but Word 16.112
            // refuses a reference to one.
            if keepsOrphans || (!isReference && token != nil && !importedComments.contains(id)) { return id }
            isChanged = true
            return nil
        }
        let key = Key(kind: kind, id: id, token: token.map(ObjectIdentifier.init))
        let before = seen[key, default: 0]
        var number = own[min(before, own.count - 1)].number
        if kind == .comment, before >= own.count, isReference || before < totals[key] ?? 0 {
            if let known = planned[key]?[before] ?? copy(kind, number) {
                planned[key, default: [:]][before] = known
                number = known
            }
        }
        if isReference {
            seen[key] = before + 1
            unreached[kind]?.remove(number)
            if !referenced[kind, default: []].insert(number).inserted, let copy = copy(kind, number) {
                referenced[kind, default: []].insert(copy)
                number = copy
            }
        }
        if number != id { isChanged = true }
        return number
    }

    /// Word 16.112 refuses a document in which two references mean one note or comment, and makes a copy when text is
    /// copied.
    private mutating func copy(_ kind: Kind, _ number: Int) -> Int? {
        if sizes[kind]?[number] == nil {
            var size = 0
            let blocks = switch kind {
            case .footnote: footnotes.first { $0.id == number }?.blocks
            case .endnote: endnotes.first { $0.id == number }?.blocks
            case .comment: comments.first { $0.id == number }?.blocks
            }
            blocks?.forEachParagraph { paragraph, _ in
                size += 100 + paragraph.content.count + paragraph.plainText.utf8.count
            }
            sizes[kind, default: [:]][number] = size
        }
        budget -= sizes[kind]?[number] ?? 0
        guard budget >= 0 else { return nil }
        if used[kind] == nil {
            used[kind] = mentioned().union(importedComments).union((footnotes + endnotes).map(\.id)).union(comments.map(\.id))
        }
        let last = copies[kind]?.last?.number
        var next = last.map { $0 + 1 } ?? WordXML.nextNumber(after: used[kind] ?? [])
        while used[kind]?.insert(next).inserted == false { next += 1 }
        copies[kind, default: []].append((of: number, number: next))
        return next
    }

    /// `items` with the copies that references need. Their text has no bookmarks and comments: each may stand once.
    func adding<Item>(
        _ kind: Kind, to items: [Item], id: WritableKeyPath<Item, Int>, blocks: WritableKeyPath<Item, [WordBlock]>,
        finish: (_ copy: inout Item, _ original: Item, _ round: Int) -> Void
    ) -> [Item] {
        guard let copies = copies[kind] else { return items }
        let known = Dictionary(items.map { ($0[keyPath: id], $0) }, uniquingKeysWith: { first, _ in first })
        var rounds: [Int: Int] = [:]
        return items + copies.compactMap { entry in
            guard let original = known[entry.of] else { return nil }
            var copy = original
            copy[keyPath: id] = entry.number
            copy[keyPath: blocks].updateEachParagraph { paragraph in
                paragraph.bookmarks = []
                paragraph.commentIDs = []
                paragraph.content = Self.withoutComments(paragraph.content)
            }
            rounds[entry.of, default: 0] += 1
            finish(&copy, original, rounds[entry.of] ?? 1)
            return copy
        }
    }

    private static func withoutComments(_ content: [WordInline]) -> [WordInline] {
        content.compactMap { inline in
            switch inline {
            case .commentReference: return nil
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

    private mutating func resolved(_ ids: [Int], _ read: WordReadComments?) -> [Int] {
        ids.compactMap { id in
            let token = read.flatMap { $0.ids.contains(id) ? $0.token : nil }
            return number(.comment, id, readBy: token, isReference: false)
        }
    }

    /// Goes on to `paragraph`, without the text boxes in it.
    mutating func resolve(_ paragraph: inout WordParagraph) {
        if !paragraph.commentIDs.isEmpty {
            paragraph.commentIDs = resolved(paragraph.commentIDs, paragraph.readComments.value)
        }
        guard paragraph.content.contains(where: \.mayRefer) else { return }
        paragraph.content = resolved(paragraph.content)
    }

    private mutating func resolved(_ content: [WordInline]) -> [WordInline] {
        content.compactMap { inline in
            switch inline {
            case .footnoteReference(let reference):
                let number = number(.footnote, reference.id, readBy: reference.token.value)
                return number == reference.id ? inline : number.map { .footnoteReference(reference.renumbered($0)) }
            case .endnoteReference(let reference):
                let number = number(.endnote, reference.id, readBy: reference.token.value)
                return number == reference.id ? inline : number.map { .endnoteReference(reference.renumbered($0)) }
            case .commentReference(let reference):
                let number = number(.comment, reference.id, readBy: reference.token.value)
                return number == reference.id ? inline : number.map(WordInline.commentReference)
            case .text(var run) where !run.commentIDs.isEmpty:
                run.commentIDs = resolved(run.commentIDs, run.readComments.value)
                return .text(run)
            case .revision(var revision):
                revision.content = resolved(revision.content)
                return .revision(revision)
            default: return inline
            }
        }
    }
}

extension WordInline {
    fileprivate var mayRefer: Bool {
        switch self {
        case .footnoteReference, .endnoteReference, .commentReference, .revision: true
        case .text(let run): !run.commentIDs.isEmpty
        default: false
        }
    }
}

extension WordDocument {
    fileprivate var mentionedNumbers: Set<Int> {
        var numbers: Set<Int> = []
        forEachInline(paragraph: { numbers.formUnion($0.commentIDs) }, { inline in
            switch inline {
            case .footnoteReference(let reference), .endnoteReference(let reference), .commentReference(let reference):
                numbers.insert(reference.id)
            case .text(let run): numbers.formUnion(run.commentIDs)
            default: break
            }
        })
        return numbers
    }

    /// Visits all text, also that of tracked changes and unedited headers.
    fileprivate func forEachInline(paragraph visit: (WordParagraph) -> Void = { _ in }, _ body: (WordInline) -> Void) {
        func add(_ content: [WordInline]) {
            for inline in content {
                if case .revision(let revision) = inline { add(revision.content) } else { body(inline) }
            }
        }
        for blocks in sections.flatMap(\.stories) + (footnotes + endnotes).map(\.blocks) + comments.map(\.blocks) {
            blocks.forEachParagraph { paragraph, _ in
                visit(paragraph)
                add(paragraph.content)
            }
        }
    }

    /// The document as it is saved and shown: every reference means its own note or comment. Notes from other files
    /// that share a number with one here get another, and references without a note are gone, unless `keepsOrphans`
    /// leaves those whose note was deleted for `validate()`.
    package func resolvingReferences(keepsOrphans: Bool = false) -> (document: WordDocument, hasStray: Bool, hasUnreached: Bool) {
        var resolver = WordReferenceResolver(self, keepsOrphans: keepsOrphans)
        var result = self
        result.forEachStory { blocks, _ in
            // Most text refers to nothing and stays untouched.
            var needsUpdate = false
            blocks.forEachParagraph { paragraph, _ in
                needsUpdate = needsUpdate || !paragraph.commentIDs.isEmpty || paragraph.content.contains(where: \.mayRefer)
            }
            if needsUpdate { blocks.updateEachParagraph { resolver.resolve(&$0) } }
        }
        let (hasStray, hasUnreached) = (resolver.hasStray, resolver.hasUnreached)
        guard resolver.isChanged else { return (self, hasStray, hasUnreached) }
        // Notes may refer to comments, so their text was resolved above.
        for index in result.footnotes.indices { result.footnotes[index].id = resolver.footnotes[index].id }
        for index in result.endnotes.indices { result.endnotes[index].id = resolver.endnotes[index].id }
        for index in result.comments.indices { result.comments[index].id = resolver.comments[index].id }
        for (kind, notes) in [(WordReferenceResolver.Kind.footnote, \WordDocument.footnotes), (.endnote, \.endnotes)] {
            result[keyPath: notes] = resolver.adding(kind, to: result[keyPath: notes], id: \.id, blocks: \.blocks) { copy, _, _ in
                copy.origin.value = nil
            }
        }
        result.comments = resolver.adding(.comment, to: result.comments, id: \.id, blocks: \.blocks) { copy, original, round in
            copy.origin.value = nil
            copy.copied.value = WordCopiedComment(id: original.id, round: round)
        }
        return (result, hasStray, hasUnreached)
    }

    /// Makes all references mean the notes and comments that are there now, for a document that was just read.
    package mutating func adoptReferences() {
        let token = WordImportToken()
        home = token
        for index in footnotes.indices { footnotes[index].origin.value = WordNumberedOrigin(token: token, id: footnotes[index].id) }
        for index in endnotes.indices { endnotes[index].origin.value = WordNumberedOrigin(token: token, id: endnotes[index].id) }
        for index in comments.indices { comments[index].origin.value = WordNumberedOrigin(token: token, id: comments[index].id) }
        func adopted(_ content: [WordInline]) -> [WordInline] {
            content.map { inline in
                switch inline {
                case .footnoteReference(let reference): return .footnoteReference(WordReference(reference.id, readBy: token))
                case .endnoteReference(let reference): return .endnoteReference(WordReference(reference.id, readBy: token))
                case .commentReference(let reference): return .commentReference(WordReference(reference.id, readBy: token))
                case .text(var run) where !run.commentIDs.isEmpty:
                    run.readComments = WordReadComments.origin(of: run.commentIDs, readBy: token)
                    return .text(run)
                case .revision(var revision):
                    revision.content = adopted(revision.content)
                    return .revision(revision)
                default: return inline
                }
            }
        }
        forEachStory { blocks, _ in
            blocks.updateEachParagraph { paragraph in
                paragraph.readComments = WordReadComments.origin(of: paragraph.commentIDs, readBy: token)
                paragraph.content = adopted(paragraph.content)
            }
        }
    }
}
