import Foundation
import SwiftOfficeCore

/// The parts that hold the text of a SmartArt object: its data, and a drawing of it that PowerPoint keeps beside it.
struct SmartArtParts {
    let data: String
    private let relationships: [OPCRelationship]
    private let owner: String

    init?(in xml: SwiftOfficeCore.XMLElement, of slidePath: String, _ relationships: [OPCRelationship]) {
        guard let ids = xml.descendant("relIds"), let id = PackageReader.relIdAttribute("dm", on: ids),
              let target = relationships.first(where: { $0.id == id && !$0.isExternal })?.target else { return nil }
        data = OPCPackage.resolveTarget(target, relativeTo: slidePath)
        self.relationships = relationships
        owner = slidePath
    }

    /// The drawing that the data names.
    func drawing(for data: SwiftOfficeCore.XMLElement) -> String? {
        guard let id = data.descendant("dataModelExt")?.attribute(localName: "relId") else { return nil }
        return relationships.first { $0.id == id && !$0.isExternal }.map { OPCPackage.resolveTarget($0.target, relativeTo: owner) }
    }

    /// All drawings of the slide. Some files have a second one for each object, in the format of a preview version.
    static func drawings(of path: String, _ relationships: [OPCRelationship]) -> [String] {
        relationships.filter { !$0.isExternal && PackageSerializer.relationshipKind($0.type) == "diagramDrawing" }
            .map { OPCPackage.resolveTarget($0.target, relativeTo: path) }
    }

    static func text(_ root: SwiftOfficeCore.XMLElement) -> [String] {
        let text = TemplateExtractor.extractPreservedXMLText(root)
        return text.isEmpty ? [] : text.components(separatedBy: "\n")
    }
}

extension Presentation {
    /// Replaces text in the data of SmartArt objects and in their drawings, and gives the number of matches that can be
    /// seen: in the drawing, or in the data if PowerPoint has to draw the object.
    mutating func replaceSmartArtText(_ engine: CrossRunReplacementEngine) -> Int {
        guard var store = preservedStore else { return 0 }
        var counts: [String: Int] = [:]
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
        func update(_ preserved: inout PreservedElement, path: String, relationships: [OPCRelationship]) -> Int {
            guard let parts = SmartArtParts(in: preserved.xml, of: path, relationships), let data = root(parts.data) else { return 0 }
            let drawing = parts.drawing(for: data), drawn = drawing.flatMap(root)
            let inData = replace(in: parts.data), inDrawing = drawing.map(replace) ?? 0
            guard inData + inDrawing > 0 else { return 0 }
            for index in preserved.fallbackElements.indices { _ = engine.replace(in: &preserved.fallbackElements[index]) }
            for index in preserved.undrawnText.indices { _ = engine.replace(in: &preserved.undrawnText[index]) }
            guard let drawing, let drawn, !SmartArtParts.text(drawn).isEmpty else { return inData }
            guard inDrawing == 0, let current = root(parts.data), Self.isOutdated(drawn, from: data, to: current) else {
                return inDrawing
            }
            // The drawing splits the text in another way. Without shapes, PowerPoint draws the object anew.
            var empty = drawn
            empty.mapElements { tree in
                tree.children.removeAll {
                    if case .element(let node) = $0 { !["nvGrpSpPr", "grpSpPr"].contains(node.localName) } else { false }
                }
            }
            write(empty, to: drawing)
            preserved.fallbackElements = []
            preserved.undrawnText = SmartArtParts.text(current)
            return inData
        }
        func visit(_ elements: inout [PageElement], path: String, relationships: [OPCRelationship]) -> Int {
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
            let count = visit(&elements, path: part.path, relationships: part.relationships)
            guard count > 0 else { continue }
            slides[index].elements = elements
            total += count
            for path in SmartArtParts.drawings(of: part.path, part.relationships) { _ = replace(in: path) }
        }
        preservedStore = store
        return total
    }

    /// Whether the drawing still shows a paragraph of the data that has changed.
    private static func isOutdated(
        _ drawing: SwiftOfficeCore.XMLElement, from old: SwiftOfficeCore.XMLElement, to new: SwiftOfficeCore.XMLElement
    ) -> Bool {
        func squeezed(_ text: String) -> String { String(text.filter { !$0.isWhitespace }) }
        let shown = squeezed(SmartArtParts.text(drawing).joined())
        return zip(SmartArtParts.text(old), SmartArtParts.text(new)).contains { before, after in
            before != after && shown.contains(squeezed(before))
        }
    }
}

private extension SwiftOfficeCore.XMLElement {
    func descendant(_ name: String) -> Self? {
        for child in elementChildren {
            if child.localName == name { return child }
            if let found = child.descendant(name) { return found }
        }
        return nil
    }
}
