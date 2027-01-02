import Foundation
import SwiftOfficeCore

/// The threaded comments of PowerPoint 2021 and later. They are not modeled. Their parts are kept as they are, and a
/// slide refers to its thread by a relationship and by an extension in its XML.
package enum ModernComments {
    static let relationshipType = "http://schemas.microsoft.com/office/2018/10/relationships/comments"
    static let authorsRelationshipType = "http://schemas.microsoft.com/office/2018/10/relationships/authors"
    static let contentType = "application/vnd.ms-powerpoint.comments+xml"
    /// Tells these relationships from those of classic comments, whose type has the same last part.
    static let relationshipKind = "modernComments"

    static func isThread(_ relationship: OPCRelationship) -> Bool {
        !relationship.isExternal && relationship.type == relationshipType
    }

    /// Removes the extension of a slide that names its thread. Returns whether there was one.
    @discardableResult
    package static func removeLink(from slide: inout SwiftOfficeCore.XMLElement) -> Bool {
        guard let index = slide.childIndex("extLst"), case .element(var list) = slide.children[index] else { return false }
        let count = list.children.count
        list.children.removeAll { child in
            guard case .element(let node) = child else { return false }
            return node.firstChild(localName: "commentRel") != nil
        }
        guard list.children.count != count else { return false }
        if list.elementChildren.isEmpty { slide.children.remove(at: index) } else { slide.children[index] = .element(list) }
        return true
    }

    /// Only one slide can own a thread part. Copies get their own parts.
    static func copies(in slides: [Slide], store: PreservedPackageStore?) -> Set<Int> {
        var owners: [String: (index: Int, isOriginal: Bool)] = [:]
        var threaded: [Int] = []
        for (index, slide) in slides.enumerated() {
            guard let original = store?.original(for: slide),
                  let link = original.part.relationships.first(where: isThread) else { continue }
            let path = OPCPackage.canonicalKey(OPCPackage.resolveTarget(link.target, relativeTo: original.part.path))
            threaded.append(index)
            let isOriginal = original.model.id == slide.id
            if slide.isSourceCopy { continue }
            if let owner = owners[path], owner.isOriginal || !isOriginal { continue }
            owners[path] = (index, isOriginal)
        }
        return Set(threaded).subtracting(owners.values.map(\.index))
    }

    /// Adds the authors of `other` after its parts were copied to `base` at the paths in `partRemap`.
    static func mergeAuthors(
        from other: PreservedPackageStore, into base: inout PreservedPackageStore, partRemap: PartDictionary<String>, generation: Int
    ) throws(OfficeError) {
        let presentation = "/ppt/presentation.xml"
        func authors(_ store: PreservedPackageStore) -> (relationship: PreservedRelationship, path: String)? {
            store.presentationRelationships.first { !$0.isExternal && $0.type == authorsRelationshipType }
                .map { ($0, OPCPackage.resolveTarget($0.target, relativeTo: presentation)) }
        }
        guard let incoming = authors(other) else { return }
        guard let current = authors(base) else {
            base.presentationRelationships.append(PreservedRelationship(
                oldId: "rId_m\(generation)_\(incoming.relationship.oldId)", type: authorsRelationshipType,
                target: OPCPackage.relativeTarget(to: partRemap[incoming.path] ?? incoming.path, from: presentation), isExternal: false
            ))
            return
        }
        guard let source = other.partData(incoming.path).flatMap({ try? XMLTreeParser.parse($0, partName: incoming.path) }),
              var destination = base.partData(current.path).flatMap({ try? XMLTreeParser.parse($0, partName: current.path) })
        else { return }

        var known: [String: [String?]] = [:]
        func identity(_ author: SwiftOfficeCore.XMLElement) -> [String?] {
            ["name", "initials", "userId", "providerId"].map { author[attribute: $0] }
        }
        for author in destination.root.children(localName: "author") {
            if let id = author[attribute: "id"] { known[id] = identity(author) }
        }
        var renamed: [String: String] = [:]
        for var author in source.root.children(localName: "author") {
            guard let id = author[attribute: "id"], known[id] != identity(author) else { continue }
            if known[id] != nil {
                let fresh = "{\(UUID().uuidString)}"
                author[attribute: "id"] = fresh
                renamed[id] = fresh
            }
            for attribute in source.root.attributes where attribute.isNamespaceDeclaration
                && destination.root[attribute: attribute.name] != attribute.value && author[attribute: attribute.name] == nil {
                author.attributes.append(attribute)
            }
            destination.root.append(author)
        }
        base.rawParts[current.path] = try XMLWriter.serialize(destination)
        guard !renamed.isEmpty else { return }
        for path in partRemap.values where base.contentTypesByPart[path] == contentType {
            guard var part = base.partData(path).flatMap({ try? XMLTreeParser.parse($0, partName: path) }) else { continue }
            replaceIDs(in: &part.root, with: renamed)
            base.rawParts[path] = try XMLWriter.serialize(part)
        }
    }

    private static func replaceIDs(in element: inout SwiftOfficeCore.XMLElement, with renamed: [String: String]) {
        for index in element.attributes.indices {
            if let id = renamed[element.attributes[index].value] { element.attributes[index].value = id }
        }
        for index in element.children.indices {
            guard case .element(var child) = element.children[index] else { continue }
            replaceIDs(in: &child, with: renamed)
            element.children[index] = .element(child)
        }
    }
}

extension Presentation {
    package func hasModernComments(on slide: Slide) -> Bool { threadPath(of: slide) != nil }

    private func threadPath(of slide: Slide) -> String? {
        guard let part = preservedStore?.original(for: slide)?.part,
              let link = part.relationships.first(where: ModernComments.isThread) else { return nil }
        return OPCPackage.resolveTarget(link.target, relativeTo: part.path)
    }

    /// The text of each modern comment and of each answer to it.
    package func modernComments(on slide: Slide) -> [String] {
        guard let path = threadPath(of: slide), let data = preservedStore?.partData(path),
              let root = try? XMLTreeParser.parse(data, partName: path).root else { return [] }
        return root.children(localName: "cm").flatMap { comment in
            [comment] + (comment.firstChild(localName: "replyLst")?.children(localName: "reply") ?? [])
        }.map { comment in
            comment.firstChild(localName: "txBody").map(TemplateExtractor.extractPreservedXMLText) ?? ""
        }
    }

    /// Copies of a slide share the part until the presentation is saved. It is changed once and counts for each of them.
    mutating func replaceModernComments(_ engine: CrossRunReplacementEngine) -> Int {
        var counts: [String: Int] = [:]
        var total = 0
        for path in slides.compactMap({ threadPath(of: $0) }) {
            if counts[path] == nil, let data = preservedStore?.partData(path),
               var document = try? XMLTreeParser.parse(data, partName: path) {
                let count = engine.replaceInPreservedXML(&document.root, countMatches: true)
                if count > 0, let changed = try? XMLWriter.serialize(document) {
                    preservedStore?.rawParts[path] = changed
                    counts[path] = count
                }
            }
            total += counts[path, default: 0]
        }
        return total
    }
}

extension Slide {
    package var hasAnimationTiming: Bool { preservedSlideNodes.contains { $0.localName == "timing" } }
}

extension PackageSerializer {
    /// Originals claim their IDs first, even if a copy precedes its source in slide order.
    mutating func writeModernComments() throws(OfficeError) -> [Int: String] {
        guard let store = presentation.preservedStore else { return [:] }
        let slides = presentation.slides
        let copies = ModernComments.copies(in: slides, store: store)
        let needsUniqueIDs = !copies.isEmpty || store.mergeGeneration > 0
        var ids = ModernThreadIDs()
        var targets: [Int: String] = [:]
        var nextPart = 1
        for incoming in [false, true] {
            for (index, slide) in slides.enumerated() {
                guard let original = store.original(for: slide),
                      (original.isMerged || copies.contains(index)) == incoming,
                      let link = original.part.relationships.first(where: ModernComments.isThread) else { continue }
                let moved = original.model.preservedNumericSlideID != resolvedNumericSlideIDs[index]
                guard needsUniqueIDs || moved else { continue }
                let source = OPCPackage.resolveTarget(link.target, relativeTo: original.part.path)
                guard var xml = try package.xmlPart(source, limits: options.limits) else { continue }
                ids.update(&xml.root, slideID: incoming || moved ? resolvedNumericSlideIDs[index] : nil)
                guard incoming || moved else { continue }
                var path = source
                if copies.contains(index) {
                    repeat {
                        path = "/ppt/comments/modernComment_copy_\(nextPart).xml"
                        nextPart += 1
                    } while package.hasPart(path)
                    package.relationshipsByPart[path] = package.relationships(for: source)
                    targets[index] = path
                }
                try package.setXMLPart(path, contentType: ModernComments.contentType, document: xml)
            }
        }
        return targets
    }
}

private struct ModernThreadIDs {
    var seen = Set<String>()
    var nextID = 1

    mutating func update(_ root: inout SwiftOfficeCore.XMLElement, slideID: UInt32?) {
        root.mapElements { comment in
            guard comment.localName == "cm" else { return }
            assign(&comment, replacingDuplicates: slideID != nil)
            comment.mapElements { list in
                if list.localName == "replyLst" {
                    list.mapElements { reply in
                        if reply.localName == "reply" { assign(&reply, replacingDuplicates: slideID != nil) }
                    }
                } else if list.localName == "deMkLst", let slideID {
                    list.mapElements { marker in
                        if marker.localName == "sldMk" { marker[attribute: "sldId"] = String(slideID) }
                    }
                }
            }
        }
    }

    private mutating func assign(_ node: inout SwiftOfficeCore.XMLElement, replacingDuplicates: Bool) {
        guard let id = node[attribute: "id"], !seen.insert(id.uppercased()).inserted, replacingDuplicates else { return }
        var fresh: String
        repeat {
            fresh = String(format: "{20000000-0000-4000-8000-%012X}", nextID)
            nextID += 1
        } while !seen.insert(fresh).inserted
        node[attribute: "id"] = fresh
    }
}
