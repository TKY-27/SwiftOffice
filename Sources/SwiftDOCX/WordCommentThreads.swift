import Foundation
import SwiftOfficeCore

// MARK: - Comment Replies, Resolved State and Durable IDs

/// Keeps the parts that extend `comments.xml` in step with it. They refer to a comment by the `w14:paraId` of
/// its last paragraph, and `commentsExtensible` by the durable ID that `commentsIds` gives that paragraph.
struct WordCommentThreads {
    static let relationshipSuffixes = ["/commentsExtended", "/commentsIds", "/commentsExtensible"]

    /// Source comments by ID.
    private let sourceComments: [Int: SwiftOfficeCore.XMLElement]
    /// The source comment a paragraph ID belongs to, also when that comment is gone. No other one may take it.
    private var owners: [String: Int] = [:]
    /// The source comment that each comment written still is. A copy starts a thread of its own.
    private var sourceIDs: [Int: Int] = [:]
    /// Paragraph IDs of the comments written.
    private var identifiers: Set<String> = []
    /// Copies that further references needed: which source comment each repeats, and the paragraph ID it got.
    private var copies: [(source: Int, round: Int, sourceParagraph: String, paragraph: String)] = []
    private var lastIdentifier = 0x5A00_0000

    init(source: SwiftOfficeCore.XMLElement?, comments: [WordComment], token: WordImportToken?) {
        sourceComments = Dictionary(
            (source?.children(localName: "comment") ?? []).compactMap { element in
                element.attribute(localName: "id").flatMap(Int.init).map { ($0, element) }
            },
            uniquingKeysWith: { first, _ in first }
        )
        // The one that kept its number comes first.
        for isNumberKept in [true, false] {
            for comment in comments {
                guard let origin = comment.origin.value, origin.token === token, (origin.id == comment.id) == isNumberKept,
                      !sourceIDs.values.contains(origin.id) else { continue }
                sourceIDs[comment.id] = origin.id
            }
        }
        // Comments that went through JSON do not know where they come from.
        for comment in comments where comment.origin.value == nil && !sourceIDs.values.contains(comment.id) {
            guard let element = sourceComments[comment.id], element.attribute(localName: "author") == comment.author,
                  WordTimestamp(element.attribute(localName: "date")) == comment.timestamp else { continue }
            sourceIDs[comment.id] = comment.id
        }
        for (comment, element) in sourceComments {
            for id in element.elementChildren.compactMap(Self.paragraphID) { owners[id] = comment }
        }
    }

    /// Gives the last paragraph of `comment` the ID it had in the source, in case an edit replaced it, and takes
    /// away IDs that belong to another comment.
    mutating func identify(_ blocks: inout [SwiftOfficeCore.XMLElement], as comment: WordComment) {
        let last = blocks.lastIndex { $0.localName == "p" }
        let sourceID = sourceIDs[comment.id]
        let ownID = sourceID.flatMap { sourceComments[$0] }?.children(localName: "p").last.flatMap(Self.paragraphID)
        for index in blocks.indices {
            guard let id = Self.paragraphID(blocks[index]) else { continue }
            let isForeign = owners[id].map { $0 != sourceID } ?? false
            let isMisplaced = ownID != nil && (index == last) != (id == ownID)
            if isForeign || isMisplaced || !identifiers.insert(id).inserted {
                blocks[index].attributes.removeAll { $0.localName == "paraId" }
            }
        }
        if let last, let ownID, identifiers.insert(ownID).inserted {
            blocks[last].attributes.append(SwiftOfficeCore.XMLAttribute("w14:paraId", ownID))
        }
        guard let last, let copied = comment.copied.value, let source = sourceIDs[copied.id],
              let sourceParagraph = sourceComments[source]?.children(localName: "p").last.flatMap(Self.paragraphID) else { return }
        var id = ""
        repeat {
            lastIdentifier += 1
            id = Self.identifier(lastIdentifier)
        } while owners[id] != nil || !identifiers.insert(id).inserted
        copies.append((source, copied.round, sourceParagraph, id))
        blocks[last].attributes.removeAll { $0.localName == "paraId" }
        blocks[last].attributes.append(SwiftOfficeCore.XMLAttribute("w14:paraId", id))
    }

    /// Paragraph IDs and durable IDs are eight hexadecimal digits below 80000000.
    private static func identifier(_ number: Int) -> String { String(number, radix: 16, uppercase: true) }

    /// The entries that the copies of a comment need, like those of the comment. A reply that was copied with the
    /// comment it answers answers the copy.
    private func copiedEntries(
        _ entries: [SwiftOfficeCore.XMLElement], durable: inout [(old: String, new: String)]
    ) -> [SwiftOfficeCore.XMLElement] {
        let byParagraph = Dictionary(
            entries.compactMap { entry in entry.attribute(localName: "paraId").map { ($0, entry) } },
            uniquingKeysWith: { first, _ in first }
        )
        guard !byParagraph.isEmpty else {
            let byDurable = Dictionary(
                entries.compactMap { entry in entry.attribute(localName: "durableId").map { ($0, entry) } },
                uniquingKeysWith: { first, _ in first }
            )
            return durable.compactMap { ids in byDurable[ids.old].map { Self.setting(["durableId": ids.new], on: $0) } }
        }
        var taken = Set(entries.compactMap { $0.attribute(localName: "durableId")?.uppercased() })
        var last = 0x5A00_0000
        let paragraphs = Dictionary(
            copies.map { ([$0.source, $0.round], $0.paragraph) }, uniquingKeysWith: { first, _ in first }
        )
        return copies.compactMap { copy in
            guard let entry = byParagraph[copy.sourceParagraph] else { return nil }
            var values: [String: String?] = ["paraId": copy.paragraph]
            if let parent = entry.attribute(localName: "paraIdParent") {
                values["paraIdParent"] = .some(owners[parent].flatMap { paragraphs[[$0, copy.round]] })
            }
            if let old = entry.attribute(localName: "durableId") {
                var new = ""
                repeat {
                    last += 1
                    new = Self.identifier(last)
                } while !taken.insert(new).inserted
                durable.append((old, new))
                values["durableId"] = new
            }
            return Self.setting(values, on: entry)
        }
    }

    /// `element` with these attributes changed, or taken away when the new value is `nil`.
    private static func setting(_ values: [String: String?], on element: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement {
        var copy = element
        copy.attributes = element.attributes.compactMap { attribute in
            guard let value = values[attribute.localName] else { return attribute }
            return value.map { SwiftOfficeCore.XMLAttribute(attribute.name, $0) }
        }
        return copy
    }

    /// Drops the entries of comments that are gone, and adds those of copies; a reply to a comment that is gone becomes one of its own.
    func prune(_ package: inout OPCPackage, mainPath: String, limits: SecurityLimits) throws(OfficeError) {
        var removedDurableIDs: Set<String> = []
        var durable: [(old: String, new: String)] = []
        for suffix in Self.relationshipSuffixes {
            let relationship = package.relationships(for: mainPath).first { !$0.isExternal && $0.type.hasSuffix(suffix) }
            guard let relationship else { continue }
            let path = OPCPackage.resolveTarget(relationship.target, relativeTo: mainPath)
            guard var document = try package.xmlPart(path, limits: limits) else { continue }
            let entries = document.root.elementChildren
            var kept = entries.compactMap { entry -> SwiftOfficeCore.XMLElement? in
                let durableID = entry.attribute(localName: "durableId")
                if let id = entry.attribute(localName: "paraId") {
                    if !identifiers.contains(id) {
                        if let durableID { removedDurableIDs.insert(durableID) }
                        return nil
                    }
                } else if let durableID, removedDurableIDs.contains(durableID) {
                    return nil
                }
                var copy = entry
                copy.attributes.removeAll { $0.localName == "paraIdParent" && !identifiers.contains($0.value) }
                return copy
            }
            kept += copiedEntries(entries, durable: &durable)
            guard kept != entries else { continue }
            document.root.children = kept.map { .element($0) }
            try package.setXMLPart(path, contentType: nil, document: document)
        }
    }

    private static func paragraphID(_ element: SwiftOfficeCore.XMLElement) -> String? {
        element.localName == "p" ? element.attribute(localName: "paraId") : nil
    }
}
