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
    }

    /// Drops the entries of comments that are gone; a reply to one becomes a comment of its own.
    func prune(_ package: inout OPCPackage, mainPath: String, limits: SecurityLimits) throws(OfficeError) {
        var removedDurableIDs: Set<String> = []
        for suffix in Self.relationshipSuffixes {
            let relationship = package.relationships(for: mainPath).first { !$0.isExternal && $0.type.hasSuffix(suffix) }
            guard let relationship else { continue }
            let path = OPCPackage.resolveTarget(relationship.target, relativeTo: mainPath)
            guard var document = try package.xmlPart(path, limits: limits) else { continue }
            let entries = document.root.elementChildren
            let kept = entries.compactMap { entry -> SwiftOfficeCore.XMLElement? in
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
            guard kept != entries else { continue }
            document.root.children = kept.map { .element($0) }
            try package.setXMLPart(path, contentType: nil, document: document)
        }
    }

    private static func paragraphID(_ element: SwiftOfficeCore.XMLElement) -> String? {
        element.localName == "p" ? element.attribute(localName: "paraId") : nil
    }
}
