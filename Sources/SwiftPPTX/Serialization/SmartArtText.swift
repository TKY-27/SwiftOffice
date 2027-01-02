import Foundation
import SwiftOfficeCore

/// The parts that hold the text of a SmartArt object: its data, and a drawing of it that PowerPoint keeps beside it.
struct SmartArtParts {
    static let drawingType = "http://schemas.microsoft.com/office/2007/relationships/diagramDrawing"
    let data: String
    let model: SwiftOfficeCore.XMLElement
    let drawing: String?
    let drawn: SwiftOfficeCore.XMLElement?
    let drawingReferences: [String]
    struct Recovery: Hashable {
        let modelPart: String
        let relID: String
        let drawingPath: String
    }
    let recovery: Recovery?

    static func frames(in xml: SwiftOfficeCore.XMLElement) -> [SwiftOfficeCore.XMLElement] {
        if xml.localName == "graphicFrame" { return [xml] }
        guard xml.localName == "AlternateContent" else { return [] }
        return xml.children(localName: "Choice").flatMap { $0.children(localName: "graphicFrame") }
    }

    static func dataID(in frame: SwiftOfficeCore.XMLElement) -> String? {
        guard let ids = frame.firstChild(localName: "graphic")?.firstChild(localName: "graphicData")?
            .firstChild(localName: "relIds") else { return nil }
        return PackageReader.relIdAttribute("dm", on: ids)
    }

    init?(
        in xml: SwiftOfficeCore.XMLElement, of slidePath: String, _ relationships: [String: OPCRelationship],
        root: (String) -> SwiftOfficeCore.XMLElement?
    ) {
        guard let id = Self.dataID(in: xml),
              let rel = relationships[id], !rel.isExternal,
              OPCPackage.transitionalAddress(rel.type) == OPCNamespaces.relationships + "/diagramData" else { return nil }
        let path = OPCPackage.resolveTarget(rel.target, relativeTo: slidePath)
        guard let model = root(path), model.localName == "dataModel" else { return nil }
        data = path
        self.model = model

        let named = [xml, model].compactMap { $0.descendant("dataModelExt")?.attribute(localName: "relId") }
        drawingReferences = named
        let explicit = named.compactMap { relationships[$0] }
        for link in explicit where Self.isDrawing(link) {
            let target = OPCPackage.resolveTarget(link.target, relativeTo: slidePath)
            guard let document = root(target), Self.isDrawingRoot(document) else { continue }
            drawing = target
            drawn = document
            recovery = nil
            return
        }

        // Some producers omit the drawing relationship but keep the dataN.xml / drawingN.xml pair.
        if !explicit.contains(where: Self.isDrawing), let target = SmartArtDiagram.pairedDrawing(for: path) {
            let key = OPCPackage.canonicalKey(target)
            let links = relationships.values.filter {
                OPCPackage.canonicalKey(OPCPackage.resolveTarget($0.target, relativeTo: slidePath)) == key
            }
            if links.isEmpty || links.contains(where: Self.isDrawing),
               let document = root(target), Self.isDrawingRoot(document) {
                drawing = target
                drawn = document
                recovery = Recovery(modelPart: path, relID: named.first ?? "", drawingPath: target)
                return
            }
        }
        drawing = nil
        drawn = nil
        recovery = nil
    }

    static func isDrawing(_ relationship: OPCRelationship) -> Bool {
        !relationship.isExternal && (relationship.type == drawingType
            || OPCPackage.transitionalAddress(relationship.type) == OPCNamespaces.relationships + "/diagramDrawing")
    }

    static func isDrawingRoot(_ root: SwiftOfficeCore.XMLElement) -> Bool {
        root.localName == "drawing" && root.firstChild(localName: "spTree") != nil
    }

    static func logicalText(_ paragraphs: [String], fallback elements: [PageElement]) -> [String] {
        guard !paragraphs.isEmpty, !elements.isEmpty else { return paragraphs }
        var blocks: [String] = []
        for element in elements { TemplateExtractor.appendPlainText(from: element, into: &blocks) }
        return blocks.joined(separator: "\n").isExactly(paragraphs.joined(separator: "\n")) ? [] : paragraphs
    }

    static func text(_ root: SwiftOfficeCore.XMLElement) -> [String] {
        let text = TemplateExtractor.extractPreservedXMLText(root)
        return text.isEmpty ? [] : text.components(separatedBy: "\n")
    }
}

/// A model's drawing ID belongs to the slide, so a repair on one slide must not change another slide's model.
struct SmartArtRecovery {
    var package: OPCPackage
    private lazy var sharedModels: Set<String> = {
        var seen = Set<String>(), shared = Set<String>()
        for (source, links) in package.relationshipsByPart {
            for link in links where !link.isExternal && link.type.hasSuffix("/diagramData") {
                let key = OPCPackage.canonicalKey(OPCPackage.resolveTarget(link.target, relativeTo: source))
                if !seen.insert(key).inserted { shared.insert(key) }
            }
        }
        return shared
    }()

    init(package: OPCPackage) { self.package = package }

    mutating func restore(
        _ context: PackageReader.SlideReadContext, references: Set<String>, root: inout SwiftOfficeCore.XMLElement,
        slide: inout Slide, part: inout PreservedPackageStore.OriginalPart
    ) throws(OfficeError) {
        let path = part.path
        var links = part.relationships
        var reserved = references.union(context.relsById.keys)
        var next = 1
        var drawingIDs: PartDictionary<String> = [:]
        var modelIDs: [String: [String]] = [:]
        for link in links where !link.isExternal {
            let target = OPCPackage.resolveTarget(link.target, relativeTo: path)
            if SmartArtParts.isDrawing(link) { drawingIDs[target] = link.id }
            if link.type.hasSuffix("/diagramData") { modelIDs[OPCPackage.canonicalKey(target), default: []].append(link.id) }
        }
        var changes: [String: (from: String, to: String)] = [:]
        var targets: [String: String] = [:]
        for link in context.recoveredDrawings.sorted(by: { ($0.modelPart, $0.relID) < ($1.modelPart, $1.relID) }) {
            var id = drawingIDs[link.drawingPath] ?? link.relID
            if drawingIDs[link.drawingPath] == nil {
                if id.isEmpty || reserved.contains(id) {
                    while reserved.contains("rId\(next)") || context.diagramIDs.contains("rId\(next)") { next += 1 }
                    id = "rId\(next)"
                }
                reserved.insert(id)
                drawingIDs[link.drawingPath] = id
                links.append(.init(
                    id: id, type: SmartArtParts.drawingType, target: OPCPackage.relativeTarget(to: link.drawingPath, from: path)
                ))
            }
            guard !link.relID.isEmpty, link.relID != id else { continue }
            let model = link.modelPart
            let ids = modelIDs[OPCPackage.canonicalKey(model)] ?? []
            for dm in ids { changes[dm] = (link.relID, id) }
            guard var document = try context.package.xmlPart(model, limits: context.limits),
                  document.root.replaceDrawingID(link.relID, with: id) else { continue }
            var destination = model
            if sharedModels.contains(OPCPackage.canonicalKey(model)) {
                var index = 1
                let stem = (model as NSString).deletingPathExtension
                repeat {
                    destination = "\(stem)_recovered\(index).xml"
                    index += 1
                } while package.hasPart(destination)
                package.relationshipsByPart[destination] = context.package.relationships(for: model)
                for dm in ids { targets[dm] = OPCPackage.relativeTarget(to: destination, from: path) }
            }
            try package.setXMLPart(destination, contentType: context.package.contentType(forPart: model), document: document)
        }
        if !changes.isEmpty {
            for index in links.indices {
                if let target = targets[links[index].id] { links[index].target = target }
            }
            func patch(_ xml: inout SwiftOfficeCore.XMLElement) -> Bool {
                if xml.localName == "graphicFrame", let dm = SmartArtParts.dataID(in: xml), let change = changes[dm] {
                    return xml.replaceDrawingID(change.from, with: change.to)
                }
                var changed = false
                xml.mapElements { if patch(&$0) { changed = true } }
                return changed
            }
            func update(_ elements: inout [PageElement]) {
                for index in elements.indices {
                    switch elements[index] {
                    case .preserved(var element):
                        _ = patch(&element.xml)
                        for i in element.relationships.indices {
                            if let target = targets[element.relationships[i].oldId] { element.relationships[i].target = target }
                        }
                        elements[index] = .preserved(element)
                    case .group(var group):
                        update(&group.elements)
                        elements[index] = .group(group)
                    default: break
                    }
                }
            }
            update(&slide.elements)
            if patch(&root) {
                part = .init(path, bytes: try XMLWriter.serialize(.init(root: root)), package: context.package)
            }
        }
        part.relationships = links
    }
}

extension Presentation {
    /// Replaces text in the data of SmartArt objects and in their drawings, and gives the number of matches that can be
    /// seen: in the drawing, or in the data if PowerPoint has to draw the object.
    mutating func replaceSmartArtText(_ engine: CrossRunReplacementEngine) -> Int {
        guard var store = preservedStore else { return 0 }
        var counts: PartDictionary<Int> = [:]
        /// Drawings that were emptied. Copies of a slide share them.
        var emptied: PartDictionary<Bool> = [:]
        func root(_ path: String) -> SwiftOfficeCore.XMLElement? {
            store.partData(path).flatMap { try? XMLTreeParser.parse($0, partName: path).root }
        }
        func write(_ root: SwiftOfficeCore.XMLElement, to path: String) {
            if let data = try? XMLWriter.serialize(.init(root: root)) { store.rawParts[path] = data }
        }
        /// A part can belong to several slides but is changed once.
        func replace(in path: String) -> Int {
            if let known = counts[path] { return known }
            guard var root = root(path) else { return 0 }
            let count = engine.replaceInPreservedXML(&root, countMatches: true)
            if count > 0 { write(root, to: path) }
            counts[path] = count
            return count
        }
        func update(_ preserved: inout PreservedElement, path: String, relationships: [String: OPCRelationship]) -> Int {
            let diagrams = SmartArtParts.frames(in: preserved.xml).compactMap {
                SmartArtParts(in: $0, of: path, relationships, root: root)
            }
            var (total, isRedrawn) = (0, false)
            for parts in diagrams {
                let inData = replace(in: parts.data), inDrawing = parts.drawing.map(replace) ?? 0
                guard inData + inDrawing > 0 else { continue }
                total += inData > 0 ? inData : inDrawing
                guard let drawing = parts.drawing, let drawn = parts.drawn else { continue }
                if emptied[drawing] == true { isRedrawn = true; continue }
                guard let model = root(parts.data), let current = root(drawing),
                      Self.isOutdated(current, was: drawn, from: parts.model, to: model) else { continue }
                // The drawing splits some of the text in another way. Without shapes, PowerPoint draws the object anew.
                var empty = drawn
                empty.mapElements { tree in
                    tree.children.removeAll {
                        if case .element(let node) = $0 { !["nvGrpSpPr", "grpSpPr"].contains(node.localName) } else { false }
                    }
                }
                write(empty, to: drawing)
                (emptied[drawing], isRedrawn) = (true, true)
            }
            guard total > 0 else { return 0 }
            if isRedrawn {
                // Until PowerPoint has drawn the object, pages show its texts.
                let models = diagrams.compactMap { root($0.data) }
                preserved.fallbackElements = preserved.frame.flatMap { frame in
                    models.lazy.compactMap { SmartArtDiagram($0)?.outline(in: frame) }.first
                        ?? SmartArtDiagram.outline(models.flatMap(SmartArtParts.text).map { ($0, 0) }, in: frame)
                }.map { [$0] } ?? []
            } else {
                for index in preserved.fallbackElements.indices { _ = engine.replace(in: &preserved.fallbackElements[index]) }
            }
            if preserved.xml.localName == "AlternateContent" {
                preserved.xml.mapElements { branch in
                    if branch.localName == "Fallback" { _ = engine.replaceInPreservedXML(&branch, countMatches: false) }
                }
            }
            let paragraphs = diagrams.compactMap { root($0.data) }.flatMap(SmartArtParts.text)
            preserved.undrawnText = SmartArtParts.logicalText(paragraphs, fallback: preserved.fallbackElements)
            preserved.diagram.value = diagrams.lazy.compactMap { root($0.data) }.compactMap(SmartArtDiagram.init).first
            return total
        }
        func visit(_ elements: inout [PageElement], path: String, relationships: [String: OPCRelationship]) -> Int {
            var total = 0
            for index in elements.indices {
                switch elements[index] {
                case .preserved(var preserved):
                    let count = update(&preserved, path: path, relationships: relationships)
                    if count > 0 { elements[index] = .preserved(preserved) }
                    total += count
                case .group(var group):
                    let count = visit(&group.elements, path: path, relationships: relationships)
                    if count > 0 { elements[index] = .group(group) }
                    total += count
                default: break
                }
            }
            return total
        }
        var total = 0
        for index in slides.indices {
            guard let part = store.original(for: slides[index])?.part else { continue }
            var elements = slides[index].elements
            let links = Dictionary(part.relationships.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let count = visit(&elements, path: part.path, relationships: links)
            guard count > 0 else { continue }
            slides[index].elements = elements
            total += count
            for link in part.relationships where SmartArtParts.isDrawing(link) {
                let path = OPCPackage.resolveTarget(link.target, relativeTo: part.path)
                if let drawing = root(path), SmartArtParts.isDrawingRoot(drawing) { _ = replace(in: path) }
            }
        }
        preservedStore = store
        return total
    }

    /// Whether a paragraph of the data has changed and the drawing, which showed `old`, does not show all of that.
    private static func isOutdated(
        _ drawing: SwiftOfficeCore.XMLElement, was oldDrawing: SwiftOfficeCore.XMLElement,
        from old: SwiftOfficeCore.XMLElement, to new: SwiftOfficeCore.XMLElement
    ) -> Bool {
        func squeezed(_ text: String) -> String { String(text.filter { !$0.isWhitespace }) }
        func all(_ root: SwiftOfficeCore.XMLElement) -> String { squeezed(SmartArtParts.text(root).joined()) }
        func count(_ text: String, in whole: String) -> Int { text.isEmpty ? 0 : whole.components(separatedBy: text).count - 1 }
        let (shown, wasShown, data, wasData) = (all(drawing), all(oldDrawing), all(new), all(old))
        return zip(SmartArtParts.text(old), SmartArtParts.text(new)).contains { before, after in
            let (before, after) = (squeezed(before), squeezed(after))
            guard before != after, count(before, in: wasShown) > 0 else { return false }
            // A drawing may repeat a text, but not more often than it did.
            let isLeft = count(before, in: shown) - count(before, in: data) > count(before, in: wasShown) - count(before, in: wasData)
            return isLeft || !(after.isEmpty || shown.contains(after))
        }
    }
}

private extension SwiftOfficeCore.XMLElement {
    mutating func replaceDrawingID(_ old: String, with id: String) -> Bool {
        if localName == "dataModelExt", let index = attributes.firstIndex(where: { $0.localName == "relId" && $0.value == old }) {
            attributes[index].value = id
            return true
        }
        var changed = false
        mapElements { if $0.replaceDrawingID(old, with: id) { changed = true } }
        return changed
    }

    func descendant(_ name: String) -> Self? {
        for child in elementChildren {
            if child.localName == name { return child }
            if let found = child.descendant(name) { return found }
        }
        return nil
    }
}
