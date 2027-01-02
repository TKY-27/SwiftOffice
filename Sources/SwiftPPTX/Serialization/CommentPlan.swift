import SwiftOfficeCore
import SwiftOfficeRender

/// Decides, before anything is written, where the comments of each slide go and which numbers they get.
///
/// A comment part is written back as read when its comments did not change, because unmodeled content, such as the
/// thread of a reply, survives only there. Parts that are generated must not reuse the name, author or number of
/// anything that is kept.
struct CommentPlan {
    typealias OriginalPart = PreservedPackageStore.OriginalPart

    enum Target {
        case source(OriginalPart)
        case generated(path: String, numbers: [SlideComment.Source])

        var path: String {
            switch self {
            case .source(let part): part.path
            case .generated(let path, _): path
            }
        }
    }

    enum AuthorsPart {
        case original(OriginalPart)
        case updated(path: String, document: SwiftOfficeCore.XMLDocument)

        var path: String {
            switch self {
            case .original(let part): part.path
            case .updated(let path, _): path
            }
        }
    }

    /// By slide index.
    let targets: [Target?]
    let authors: AuthorsPart?

    init(presentation: Presentation, limits: SecurityLimits) throws(OfficeError) {
        let store = presentation.preservedStore
        let slides = presentation.slides
        let kept = Self.keptParts(slides, store: store)
        let paths = Self.newPaths(slides, kept: kept, store: presentation.preservedStore)

        var numbering = CommentNumbering()
        if let part = store?.originalCommentAuthors {
            numbering = CommentNumbering(
                part: part, root: try XMLTreeParser.parse(part.bytes, partName: part.path, limits: limits).root
            )
        }
        for index in kept.keys {
            for comment in slides[index].comments { numbering.reserve(comment) }
        }
        // Comments that were read keep their numbers. New ones must not take a number that a later slide still uses.
        let changed = paths.keys.sorted()
        let known = changed.map { index in slides[index].comments.map { numbering.sourceNumber(of: $0) } }

        var targets = [Target?](repeating: nil, count: slides.count)
        for (index, part) in kept { targets[index] = .source(part) }
        for (index, sourceNumbers) in zip(changed, known) {
            guard let path = paths[index] else { continue }
            var numbers: [SlideComment.Source] = []
            for (comment, number) in zip(slides[index].comments, sourceNumbers) {
                numbers.append(number ?? numbering.newNumber(for: comment))
            }
            targets[index] = .generated(path: path, numbers: numbers)
        }
        self.targets = targets
        let sourceCount = store?.originalSlides.values.filter { $0.comments != nil }.count ?? 0
        authors = numbering.authorsPart(isUnchanged: paths.isEmpty && kept.count == sourceCount)
    }

    /// Reply links use the same author/index pairs as the comments they refer to.
    static func renumber(
        _ part: OriginalPart, comments: [SlideComment], numbers: [SlideComment.Source], limits: SecurityLimits
    ) throws(OfficeError) -> SwiftOfficeCore.XMLDocument {
        var document = try XMLTreeParser.parse(part.bytes, partName: part.path, limits: limits)
        var replacements: [SlideComment.Source: SlideComment.Source] = [:]
        for (comment, number) in zip(comments, numbers) {
            if let source = comment.source { replacements[source] = number }
        }
        func update(_ node: inout SwiftOfficeCore.XMLElement) {
            guard let author = node[attribute: "authorId"].flatMap(UInt32.init),
                  let index = node[attribute: "idx"].flatMap(UInt32.init),
                  let number = replacements[SlideComment.Source(authorID: author, index: index)] else { return }
            node[attribute: "authorId"] = String(number.authorID)
            node[attribute: "idx"] = String(number.index)
        }
        document.root.mapElements { comment in
            guard comment.localName == "cm" else { return }
            update(&comment)
            comment.mapElements { list in
                guard list.localName == "extLst" else { return }
                list.mapElements { ext in
                    ext.mapElements { info in
                        guard info.localName == "threadingInfo" else { return }
                        info.mapElements { parent in
                            if parent.localName == "parentCm" { update(&parent) }
                        }
                    }
                }
            }
        }
        return document
    }

    /// The comment part of each slide whose comments did not change.
    private static func keptParts(_ slides: [Slide], store: PreservedPackageStore?) -> [Int: OriginalPart] {
        var owners: [String: (index: Int, part: OriginalPart, isOriginal: Bool)] = [:]
        for (index, slide) in slides.enumerated() where !slide.isSourceCopy {
            guard let original = store?.original(for: slide), !original.isMerged, let part = original.comments,
                  original.model.comments == slide.comments,
                  original.model.comments.map(\.source) == slide.comments.map(\.source) else { continue }
            // Of several slides copied by value, the one with the original ID keeps the part.
            let isOriginal = original.model.id == slide.id
            let key = OPCPackage.canonicalKey(part.path)
            if let owner = owners[key], owner.isOriginal || !isOriginal { continue }
            owners[key] = (index, part, isOriginal)
        }
        return Dictionary(uniqueKeysWithValues: owners.values.map { ($0.index, $0.part) })
    }

    private static func newPaths(
        _ slides: [Slide], kept: [Int: OriginalPart], store: PreservedPackageStore?
    ) -> [Int: String] {
        let changed = slides.indices.filter { kept[$0] == nil && !slides[$0].comments.isEmpty }
        guard !changed.isEmpty else { return [:] }
        var taken = Set((store?.allPreservedPartPaths ?? []).map(OPCPackage.canonicalKey))
        for part in (store?.originalSlides.values.compactMap(\.comments) ?? []) + [store?.originalCommentAuthors].compactMap({ $0 }) {
            taken.insert(OPCPackage.canonicalKey(part.path))
        }
        var number = 1
        var paths: [Int: String] = [:]
        for index in changed {
            while taken.contains(OPCPackage.canonicalKey("/ppt/comments/comment\(number).xml")) { number += 1 }
            paths[index] = "/ppt/comments/comment\(number).xml"
            number += 1
        }
        return paths
    }
}

/// Assigns author IDs and comment numbers that no kept comment uses.
private struct CommentNumbering {
    private struct AuthorKey: Hashable {
        let name: ExactText
        let initials: ExactText

        init(name: String?, initials: String?) {
            self.name = ExactText(name ?? "")
            self.initials = ExactText(initials ?? "")
        }

        init(_ comment: SlideComment) {
            self.init(name: comment.author, initials: comment.initials)
        }
    }

    private var part: PreservedPackageStore.OriginalPart?
    private var root: SwiftOfficeCore.XMLElement?
    private var sourceAuthors: [UInt32: AuthorKey] = [:]
    private var sourceIDs: [AuthorKey: [UInt32]] = [:]
    private var idByKey: [AuthorKey: UInt32] = [:]
    private var knownIDs = Set<UInt32>()
    private var usedIDs = Set<UInt32>()
    private var usedIndices: [UInt32: Set<UInt32>] = [:]
    private var nextIndex: [UInt32: UInt32] = [:]
    private var nextID: UInt32 = 0
    private var newAuthors: [(id: UInt32, key: AuthorKey)] = []

    init() {}

    init(part: PreservedPackageStore.OriginalPart, root: SwiftOfficeCore.XMLElement) {
        self.part = part
        self.root = root
        for node in root.children(localName: "cmAuthor") {
            guard let id = node[attribute: "id"].flatMap(UInt32.init), sourceAuthors[id] == nil else { continue }
            let key = AuthorKey(name: node[attribute: "name"], initials: node[attribute: "initials"])
            sourceAuthors[id] = key
            sourceIDs[key, default: []].append(id)
            nextIndex[id] = (node[attribute: "lastIdx"].flatMap(UInt32.init) ?? 0) &+ 1
            knownIDs.insert(id)
        }
        if let largest = knownIDs.max() { nextID = largest &+ 1 }
    }

    /// The comment stays in a part that is written back.
    mutating func reserve(_ comment: SlideComment) {
        guard let number = comment.source else { return }
        knownIDs.insert(number.authorID)
        usedIDs.insert(number.authorID)
        usedIndices[number.authorID, default: []].insert(number.index)
    }

    /// The number that the comment had in the source, unless its author changed or another comment has it.
    mutating func sourceNumber(of comment: SlideComment) -> SlideComment.Source? {
        guard let number = comment.source, sourceAuthors[number.authorID] == AuthorKey(comment),
              usedIndices[number.authorID, default: []].insert(number.index).inserted else { return nil }
        usedIDs.insert(number.authorID)
        return number
    }

    mutating func newNumber(for comment: SlideComment) -> SlideComment.Source {
        let key = AuthorKey(comment)
        let id: UInt32
        if let number = comment.source, sourceAuthors[number.authorID] == key {
            id = number.authorID
        } else if let known = idByKey[key] ?? sourceIDs[key]?.first(where: usedIDs.contains) {
            // Not the ID of a person whose comments are all gone, even if the name is the same.
            id = known
        } else {
            while !knownIDs.insert(nextID).inserted { nextID &+= 1 }
            id = nextID
            idByKey[key] = id
            newAuthors.append((id, key))
        }
        usedIDs.insert(id)
        var index = nextIndex[id] ?? 1
        // Numbers start at 1. After the largest one, continue with those that are free.
        while index == 0 || !usedIndices[id, default: []].insert(index).inserted { index &+= 1 }
        nextIndex[id] = index &+ 1
        return SlideComment.Source(authorID: id, index: index)
    }

    /// Authors without comments go once a comment was added, changed or removed.
    func authorsPart(isUnchanged: Bool) -> CommentPlan.AuthorsPart? {
        if isUnchanged { return part.map { .original($0) } }
        guard !usedIDs.isEmpty else { return nil }
        var root = root ?? SwiftOfficeCore.XMLElement("p:cmAuthorLst", [
            ("xmlns:a", OPCNamespaces.drawingML), ("xmlns:r", OPCNamespaces.relationships), ("xmlns:p", OPCNamespaces.presentationML)
        ])
        root.children = root.children.compactMap { child in
            guard case .element(var node) = child, node.localName == "cmAuthor" else { return child }
            guard let id = node[attribute: "id"].flatMap(UInt32.init), usedIDs.contains(id) else { return nil }
            node[attribute: "lastIdx"] = lastIndex(of: id, atLeast: node[attribute: "lastIdx"].flatMap(UInt32.init) ?? 1)
            return .element(node)
        }
        let prefix = root.prefix.map { $0 + ":" } ?? ""
        // A kept comment can name an author that the source does not declare.
        let undeclared = usedIDs.subtracting(sourceAuthors.keys).subtracting(newAuthors.map(\.id)).sorted()
        for (id, key) in undeclared.map({ ($0, AuthorKey(name: nil, initials: nil)) }) + newAuthors {
            root.children.append(.element(SwiftOfficeCore.XMLElement(prefix + "cmAuthor", [
                ("id", String(id)), ("name", key.name.text), ("initials", key.initials.text),
                ("lastIdx", lastIndex(of: id, atLeast: 1)), ("clrIdx", String(id))
            ])))
        }
        return .updated(path: part?.path ?? "/ppt/commentAuthors.xml", document: SwiftOfficeCore.XMLDocument(root: root))
    }

    private func lastIndex(of id: UInt32, atLeast minimum: UInt32) -> String {
        String(max(minimum, usedIndices[id]?.max() ?? 0))
    }
}
