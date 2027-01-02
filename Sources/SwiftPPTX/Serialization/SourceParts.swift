import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension PackageSerializer {
    mutating func writePresentation(
        slideMasterRelIds: [String], notesMasterRelId: String?, handoutMasterRelId: String?, slideRelIds: [String]
    ) throws(OfficeError) {
        let path = "/ppt/presentation.xml"
        let type = Self.mainPresentationContentType(for: presentation.variant)
        let store = presentation.preservedStore
        let source = store?.originalPresentation
        var root: SwiftOfficeCore.XMLElement?
        if let source {
            root = try XMLTreeParser.parse(source.bytes, partName: source.path, limits: options.limits).root
            root?.bindRelationshipPrefixes()
        }
        let oldSlides = root?.firstChild(localName: "sldIdLst")?.children(localName: "sldId") ?? []
        let sameSize = PackageReader.parseSlideSize(root?.firstChild(localName: "sldSz")) == presentation.slideSize
        let sameSections = store?.originalSections == presentation.sections
        let sameSlides = keepSourceOrder && oldSlides.compactMap { PackageReader.relIdAttribute(on: $0) } == slideRelIds
            && oldSlides.compactMap { $0[attribute: "id"].flatMap(UInt32.init) } == resolvedNumericSlideIDs
        let sameLanguage = store?.importedDefaultLanguage == presentation.defaultLanguage
        let sameMasters = store?.mergeGeneration == 0 && matchesMasterLists(
            root, source: source, slideIDs: slideMasterRelIds, notesID: notesMasterRelId, handoutID: handoutMasterRelId
        )
        // Newly registered layouts still need numeric IDs from masterEntries.
        if let source, sameSize, sameSections, sameSlides, sameMasters, sameLanguage, generatedLayouts.isEmpty,
           presRelRemap.allSatisfy({ $0.key == $0.value }) {
            package.setBinaryPart(path, contentType: type, data: source.bytes)
            return
        }
        let masters = sameMasters ? root?.firstChild(localName: "sldMasterIdLst")?.children(localName: "sldMasterId") : nil
        var document = try buildPresentationDocument(
            slideMasterRelIds: slideMasterRelIds, masterIDs: masters?.compactMap { $0[attribute: "id"] } ?? [],
            notesMasterRelId: notesMasterRelId,
            handoutMasterRelId: handoutMasterRelId, slideRelIds: slideRelIds
        )
        if var root {
            let oldIDs = Set(source?.relationships.filter { $0.type.hasSuffix("/slide") }.map(\.id) ?? [])
            root = Self.remapPresentationReferences(root, oldIDs: oldIDs, map: presRelRemap)
            var changed = Set<String>()
            if !sameSlides { changed.insert("sldIdLst") }
            if !sameSize { changed.insert("sldSz") }
            if !sameLanguage { changed.insert("defaultTextStyle") }
            if !sameSections || !sameSlides { changed.formUnion(["extLst", "sectionLst"]) }
            if !sameMasters {
                changed.formUnion(["sldMasterIdLst", "notesMasterIdLst", "handoutMasterIdLst", "embeddedFontLst"])
            }
            root.preserveRootAttributes(document.root.attributes.filter(\.isNamespaceDeclaration))
            root.replaceChildren(from: document.root, names: changed)
            document.root = root
        }
        try package.setXMLPart(path, contentType: type, document: document)
    }

    private func matchesMasterLists(
        _ root: SwiftOfficeCore.XMLElement?, source: PreservedPackageStore.OriginalPart?,
        slideIDs: [String], notesID: String?, handoutID: String?
    ) -> Bool {
        guard let root, let source else { return false }
        let destination = "/ppt/presentation.xml"
        let old = Dictionary(source.relationships.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let new = Dictionary(package.relationships(for: destination).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func matches(_ name: String, type: String, ids: [String]) -> Bool {
            let lists = root.children(localName: name + "IdLst")
            guard lists.count == (ids.isEmpty ? 0 : 1) else { return false }
            let nodes = lists.first?.children(localName: name + "Id") ?? []
            guard nodes.count == ids.count else { return false }
            for (node, id) in zip(nodes, ids) {
                guard PackageReader.relIdAttribute(on: node) == id, let before = old[id], let after = new[id],
                      !before.isExternal, !after.isExternal, Self.relationshipKind(before.type) == type,
                      Self.relationshipKind(after.type) == type else { return false }
                let oldPath = OPCPackage.resolveTarget(before.target, relativeTo: source.path)
                let newPath = OPCPackage.resolveTarget(after.target, relativeTo: destination)
                guard OPCPackage.canonicalKey(oldPath) == OPCPackage.canonicalKey(newPath) else { return false }
            }
            return true
        }
        return matches("sldMaster", type: "slideMaster", ids: slideIDs)
            && matches("notesMaster", type: "notesMaster", ids: [notesID].compactMap { $0 })
            && matches("handoutMaster", type: "handoutMaster", ids: [handoutID].compactMap { $0 })
    }

    private static func remapPresentationReferences(
        _ node: SwiftOfficeCore.XMLElement, oldIDs: Set<String>, map: [String: String]
    ) -> SwiftOfficeCore.XMLElement {
        var result = node
        result.children = node.children.compactMap { child in
            guard case .element(let element) = child else { return child }
            if element.localName == "sld", let id = PackageReader.relIdAttribute(on: element),
               oldIDs.contains(id), map[id] == nil { return nil }
            return .element(remapPresentationReferences(element, oldIDs: oldIDs, map: map))
        }
        for index in result.attributes.indices {
            let attr = result.attributes[index]
            if result.isRelationshipAttribute(attr), let target = map[attr.value] {
                result.attributes[index].value = target
            }
        }
        return result
    }

    /// The last part of a relationship type, which is the same in Transitional and Strict files.
    static func relationshipKind(_ type: String) -> String {
        type == ModernComments.relationshipType ? ModernComments.relationshipKind : String(type.split(separator: "/").last ?? "")
    }

    // Relationship IDs are local to a part. Install the original IDs before allocating any new ones.
    mutating func restoreRelationships(
        from source: PreservedPackageStore.OriginalPart, to path: String, overrides: [String: String],
        sanitize: Set<String> = [], omitting obsolete: Set<String> = []
    ) throws(OfficeError) -> Bool {
        var dropped = false
        var rels: [OPCRelationship] = []
        for var rel in source.relationships {
            let kind = Self.relationshipKind(rel.type)
            if obsolete.contains(kind) { continue }
            if kind == "theme" {
                guard !rel.isExternal else { dropped = true; continue }
                let target = try checkedThemePath(OPCPackage.resolveTarget(rel.target, relativeTo: source.path))
                rel.target = OPCPackage.relativeTarget(to: target, from: path)
            } else if rel.isExternal {
                if sanitize.contains(rel.id) {
                    guard let safe = LinkSafety.exportAddress(rel.target) else {
                        dropped = true
                        continue
                    }
                    rel.target = safe
                }
            } else {
                let old = OPCPackage.resolveTarget(rel.target, relativeTo: source.path)
                let replacement = overrides[kind == "slide" ? old : kind]
                let target = replacement ?? resolveOutputPartPath(old)
                guard let target, replacement != nil || plannedSlidePaths.contains(target) || package.hasPart(target) else {
                    dropped = true
                    continue
                }
                if target != old || OPCPackage.resolveTarget(rel.target, relativeTo: path) != target {
                    rel.target = OPCPackage.relativeTarget(to: target, from: path)
                }
            }
            rels.append(rel)
        }
        package.relationshipsByPart[OPCPackage.normalizePartPath(path)] = rels
        return dropped
    }

    func cleanedSource(
        _ part: PreservedPackageStore.OriginalPart, path: String, sanitize: Bool
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        var root = try XMLTreeParser.parse(part.bytes, partName: part.path, limits: options.limits).root
        root.bindRelationshipPrefixes()
        if sanitize {
            let ids = Set(package.relationships(for: path).map(\.id))
            root = Self.remapAndSanitizePreservedXML(in: root, using: [:], activeRelIDs: ids)
        }
        if !package.relationships(for: path).contains(where: ModernComments.isThread) { ModernComments.removeLink(from: &root) }
        return root
    }
}

extension SwiftOfficeCore.XMLElement {
    mutating func replaceChildren(from generated: Self, names: Set<String>) {
        let order = generated.elementChildren.map(\.localName)
        var seen = Set<String>()
        children.removeAll { child in
            guard case .element(let node) = child, names.contains(node.localName) else { return false }
            return !order.contains(node.localName) || !seen.insert(node.localName).inserted
        }
        for (offset, child) in generated.elementChildren.enumerated() where names.contains(child.localName) {
            if let index = childIndex(child.localName) {
                children[index] = .element(child)
            } else {
                let following = order.dropFirst(offset + 1)
                let index = children.firstIndex {
                    guard case .element(let node) = $0 else { return false }
                    return following.contains(node.localName) || node.localName == "extLst"
                }
                children.insert(.element(child), at: index ?? children.endIndex)
            }
        }
    }
}
