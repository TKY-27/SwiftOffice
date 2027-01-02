import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension PackageSerializer {
    mutating func reserveSlideRelationships(_ slide: Slide, original: PreservedPackageStore.OriginalSlide?) {
        func collect(_ elements: [PageElement], into ids: inout Set<String>) {
            for element in elements {
                switch element {
                case .preserved(let preserved): ids.formUnion(preserved.xml.relationshipIDs)
                case .group(let group): collect(group.elements, into: &ids)
                default: break
                }
            }
        }
        var ids = original?.relationshipIDs ?? []
        if let original { ids.formUnion(original.part.relationships.map(\.id)) }
        let root = SwiftOfficeCore.XMLElement("p:sld", attributes: slide.preservedRootAttributes)
        ids.formUnion(root.relationshipIDs)
        for node in slide.preservedSlideNodes { ids.formUnion(node.relationshipIDs) }
        collect(slide.elements, into: &ids)
        reservedSlideIDs = ids
        nextSlideRelationship = 1
    }

    // OPCPackage only knows the IDs that have a corresponding relationship, not dangling references in preserved XML.
    @discardableResult
    mutating func addContentRelationship(from path: String, type: String, target: String, isExternal: Bool = false) -> String {
        var preferred: String?
        if !reservedSlideIDs.isEmpty, plannedSlidePaths.contains(path) {
            while reservedSlideIDs.contains("rId\(nextSlideRelationship)") { nextSlideRelationship += 1 }
            preferred = "rId\(nextSlideRelationship)"
            nextSlideRelationship += 1
        }
        return package.addRelationship(from: path, type: type, target: target, isExternal: isExternal, preferredId: preferred)
    }

    static func preservedExternalIDs(in elements: [PageElement]) -> Set<String> {
        var result: Set<String> = []
        for element in elements {
            switch element {
            case .preserved(let value):
                for rel in value.relationships where rel.isExternal { result.insert(rel.oldId) }
            case .group(let group):
                result.formUnion(preservedExternalIDs(in: group.elements))
            default: break
            }
        }
        return result
    }

    mutating func writeImportedSlide(
        _ slide: Slide, original: PreservedPackageStore.OriginalSlide, path: String, sanitize: Bool
    ) throws(OfficeError) {
        var old = original.model
        // Notes and comments have their own parts and can change independently.
        old.notes = slide.notes
        old.comments = slide.comments
        if !sanitize, old == slide, slide.elements.isAsRead(old.elements) {
            package.setBinaryPart(path, contentType: OPCContentTypes.slide, data: original.part.bytes)
            return
        }
        var root = try cleanedSource(original.part, path: path, sanitize: sanitize)
        let previousIDs = root.relationshipIDs
        let implicit = Set(package.relationships(for: path).map(\.id)).subtracting(previousIDs)
        if old.isHidden != slide.isHidden { root[attribute: "show"] = slide.isHidden ? "0" : nil }
        if old.showsMasterShapes != slide.showsMasterShapes { root[attribute: "showMasterSp"] = slide.showsMasterShapes ? nil : "0" }
        if old.transition != slide.transition {
            let source = root.elementChildren.first(where: Self.isTransitionPreservedNode)
            root.children.removeAll {
                if case .element(let node) = $0 { return Self.isTransitionPreservedNode(node) }
                return false
            }
            var usesDuration = false
            if let xml = transitionXML(for: slide, source: source, usesP14Dur: &usesDuration) {
                if usesDuration {
                    root.preserveRootAttributes([
                        .init("xmlns:mc", OPCNamespaces.markupCompatibility), .init("xmlns:p14", OPCNamespaces.p14),
                        .init("mc:Ignorable", "p14")
                    ])
                }
                let index = root.childIndex("timing") ?? root.childIndex("extLst") ?? root.children.endIndex
                root.children.insert(.element(xml), at: index)
            }
        }
        if let index = root.childIndex("cSld"), case .element(var common) = root.children[index] {
            if old.id != slide.id {
                let id = slide.id.rawValue
                common[attribute: "name"] = id.hasPrefix("slide-") || UUID(uuidString: id) != nil ? nil : id
            }
            if old.background != slide.background {
                if let index = common.childIndex("bg") { common.children.remove(at: index) }
                if let bg = slide.background {
                    let xml = try serializeSlideBackground(bg, slidePartPath: path)
                    common.children.insert(.element(xml), at: 0)
                }
            }
            if let treeIndex = common.childIndex("spTree"), case .element(var tree) = common.children[treeIndex],
               !slide.elements.isAsRead(old.elements) || !old.storedTitle.isExactly(slide.storedTitle)
                   || !old.storedSubtitle.isExactly(slide.storedSubtitle) {
                try updateShapes(in: &tree, slide: slide, original: original, path: path)
                common.children[treeIndex] = .element(tree)
            }
            root.children[index] = .element(common)
        }
        root.preserveRootAttributes([
            .init("xmlns:p", OPCNamespaces.presentationML), .init("xmlns:a", OPCNamespaces.drawingML),
            .init("xmlns:r", OPCNamespaces.relationships)
        ])
        let used = root.relationshipIDs.union(implicit)
        package.relationshipsByPart[path]?.removeAll { !used.contains($0.id) }
        try package.setXMLPart(path, contentType: OPCContentTypes.slide, document: .init(root: root))
    }

    private mutating func updateShapes(
        in tree: inout SwiftOfficeCore.XMLElement, slide: Slide, original: PreservedPackageStore.OriginalSlide, path: String
    ) throws(OfficeError) {
        let old = original.model
        let nodes = tree.elementChildren
        let headers = ["nvGrpSpPr", "grpSpPr"]
        let shapes = nodes.enumerated().compactMap { index, node in
            headers.contains(node.localName) || original.foldedShapes[index] != nil ? nil : node
        }
        var byID: [UInt32: Int] = [:]
        for (index, element) in old.elements.enumerated() {
            if let id = element.shapeID { byID[id] = index }
        }
        var allocator = SlideShapeIDAllocator(for: slide)
        var output = nodes.filter { headers.contains($0.localName) }
        var folded: [(Int, SwiftOfficeCore.XMLElement)] = []
        for (index, body) in original.foldedShapes.sorted(by: { $0.key < $1.key }) where nodes.indices.contains(index) {
            let node = nodes[index]
            let nv = node.firstChild(localName: "nvSpPr")
            let type = nv?.firstChild(localName: "nvPr")?.firstChild(localName: "ph")?[attribute: "type"]
            let title = type == "title" || type == "ctrTitle"
            guard slide.elementIndex(of: title ? .title : .subtitle) == nil,
                  let text = title ? slide.storedTitle : slide.storedSubtitle else { continue }
            let id = allocator.allocate(preferred: PackageReader.parseShapeID(nv?.firstChild(localName: "cNvPr")))
            var updated = node
            if !(title ? old.storedTitle : old.storedSubtitle).isExactly(text) {
                if let pos = updated.childIndex("txBody"), case .element(var xml) = updated.children[pos] {
                    let before = serializeTextBody(body, tagName: "p:txBody", partPath: path)
                    let after = serializeTextBody(body.replacingText(with: text), tagName: "p:txBody", partPath: path)
                    xml.applyChanges(from: before, to: after)
                    updated.children[pos] = .element(xml)
                } else {
                    let after = placeholder(title, text: text, slide: slide, id: id, path: path)
                    updated.replaceChildren(from: after, names: ["txBody"])
                }
            }
            folded.append((index, updated))
        }
        if let title = slide.storedTitle, old.storedTitle == nil, slide.elementIndex(of: .title) == nil {
            output.append(placeholder(true, text: title, slide: slide, id: allocator.allocate(), path: path))
        }
        if let subtitle = slide.storedSubtitle, old.storedSubtitle == nil, slide.elementIndex(of: .subtitle) == nil {
            output.append(placeholder(false, text: subtitle, slide: slide, id: allocator.allocate(), path: path))
        }
        var claimed: Set<Int> = []
        for (position, element) in slide.elements.enumerated() {
            let index = element.shapeID.flatMap { byID[$0] } ?? position
            if shapes.indices.contains(index), old.elements.indices.contains(index),
               old.elements[index].shapeID == element.shapeID, claimed.insert(index).inserted {
                let prior = old.elements[index]
                if element.isAsRead(prior) {
                    _ = allocator.allocate(preferred: element.shapeID)
                    output.append(shapes[index])
                } else {
                    output.append(try editedShape(
                        element, prior: prior, source: shapes[index], allocator: &allocator, path: path, slide: slide
                    ))
                }
            } else {
                output.append(try serializeElement(
                    element, idAllocator: &allocator, slidePartPath: path, sourceSlidePartPath: slide.sourcePartPath
                ))
            }
        }
        for (index, node) in folded { output.insert(node, at: min(index, output.count)) }
        tree.children = output.map(XMLChild.element)
    }

    mutating func placeholder(
        _ title: Bool, text: String, slide: Slide, id: Int, path: String
    ) -> SwiftOfficeCore.XMLElement {
        let isTitleSlide = slide.layout == .titleSlide
        let kind: PlaceholderDescriptor.Kind = title ? (isTitleSlide ? .centeredTitle : .title) : (isTitleSlide ? .subtitle : .body)
        return serializePlaceholderConvenienceShape(
            id: id, name: title ? "Title 1" : (isTitleSlide ? "Subtitle 2" : "Content Placeholder 2"),
            placeholder: PlaceholderDescriptor(kind: kind, index: title ? nil : 1),
            frame: slide.explicitPlaceholderFrame(for: title ? .title : .subtitle, size: presentation.slideSize),
            plainText: text,
            suppressBullets: kind == .body, slidePartPath: path
        )
    }

    private mutating func editedShape(
        _ element: PageElement, prior: PageElement, source: SwiftOfficeCore.XMLElement,
        allocator: inout SlideShapeIDAllocator, path: String, slide: Slide
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        var baseline = self
        baseline.isBaseline = true
        var oldAllocator = allocator
        let before = try baseline.serializeElement(
            prior, idAllocator: &oldAllocator, slidePartPath: path, sourceSlidePartPath: slide.sourcePartPath
        )
        let after = try serializeElement(
            element, idAllocator: &allocator, slidePartPath: path, sourceSlidePartPath: slide.sourcePartPath
        )
        let old = comparisonXML(before, baseline: baseline, path: path)
        var result = source
        result.applyChanges(from: old, to: after)
        return result
    }

    // Old and new projections may allocate the same local ID for different targets.
    private func comparisonXML(
        _ node: SwiftOfficeCore.XMLElement, baseline: Self, path: String
    ) -> SwiftOfficeCore.XMLElement {
        let active = Set(package.relationships(for: path))
        var changed = [String: String]()
        for rel in baseline.package.relationships(for: path) where !active.contains(rel) { changed[rel.id] = "" }
        return Self.remapRelationshipAttributes(in: node, using: changed)
    }
}

extension PackageSerializer {
    mutating func writeImportedNotes(
        _ notes: SpeakerNotes?, original: SpeakerNotes?, source: PreservedPackageStore.OriginalPart,
        bodyIndex: Int?, sourceSlide: String, path: String, slidePath: String, masterPath: String
    ) throws(OfficeError) {
        // A notes part can also have slide relationships for hyperlinks to other slides.
        let dropped = try restoreRelationships(
            from: source, to: path, overrides: [sourceSlide: slidePath, "notesMaster": masterPath]
        )
        if !dropped, notes == original {
            package.setBinaryPart(path, contentType: OPCContentTypes.notesSlide, data: source.bytes)
            return
        }
        var root = try cleanedSource(source, path: path, sanitize: dropped)
        if let notes, notes != original {
            let implicit = Set(package.relationships(for: path).map(\.id)).subtracting(root.relationshipIDs)
            var baseline = self
            let old = baseline.serializeTextBody(original?.body ?? TextBody(""), tagName: "p:txBody", partPath: path)
            let new = serializeTextBody(notes.body, tagName: "p:txBody", partPath: path)
            let before = comparisonXML(old, baseline: baseline, path: path)
            if !Self.patchNotesBody(in: &root, index: bodyIndex, from: before, to: new) {
                package.relationshipsByPart[path] = []
                try serializeNotesSlide(
                    notes, slideNumber: (slidePaths.firstIndex(of: slidePath) ?? 0) + 1,
                    slidePartPath: slidePath, notesPartPath: path, notesMasterPartPath: masterPath
                )
                return
            }
            let used = root.relationshipIDs.union(implicit)
            package.relationshipsByPart[path]?.removeAll { !used.contains($0.id) }
        }
        try package.setXMLPart(path, contentType: OPCContentTypes.notesSlide, document: .init(root: root))
    }

    private static func patchNotesBody(
        in root: inout SwiftOfficeCore.XMLElement, index: Int?, from old: SwiftOfficeCore.XMLElement, to new: SwiftOfficeCore.XMLElement
    ) -> Bool {
        guard let index, let commonIndex = root.childIndex("cSld"), case .element(var common) = root.children[commonIndex],
              let treeIndex = common.childIndex("spTree"), case .element(var tree) = common.children[treeIndex] else { return false }
        var position = 0
        for i in tree.children.indices {
            guard case .element(var shape) = tree.children[i], shape.localName == "sp" else { continue }
            guard position == index else { position += 1; continue }
            if let bodyIndex = shape.childIndex("txBody"), case .element(var body) = shape.children[bodyIndex] {
                body.applyChanges(from: old, to: new)
                shape.children[bodyIndex] = .element(body)
            } else {
                shape.append(new)
            }
            tree.children[i] = .element(shape)
            common.children[treeIndex] = .element(tree)
            root.children[commonIndex] = .element(common)
            return true
        }
        return false
    }
}
