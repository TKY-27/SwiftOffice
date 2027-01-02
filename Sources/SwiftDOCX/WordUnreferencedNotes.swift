import Foundation
import SwiftOfficeCore

/// Word 16.112 refuses a document with a footnote or endnote that nothing refers to if it holds a drawing. Word itself
/// deletes a note with its reference. The references are counted in the XML, because fields and other markup hold some
/// that the model does not show.
enum WordUnreferencedNotes {
    /// The notes that `root` refers to, such as `footnote 3`.
    static func references(in root: SwiftOfficeCore.XMLElement) -> Set<String> {
        var found: Set<String> = []
        func visit(_ element: SwiftOfficeCore.XMLElement) {
            if ["footnoteReference", "endnoteReference"].contains(element.localName), let id = element.attribute(localName: "id") {
                found.insert("\(element.localName.dropLast(9)) \(id)")
            }
            for case .element(let child) in element.children { visit(child) }
        }
        visit(root)
        return found
    }

    static func holdsDrawing(_ note: SwiftOfficeCore.XMLElement) -> Bool {
        ["drawing", "pict", "object"].contains { note.firstDescendant(localName: $0) != nil }
    }

    /// Removes notes that are not in `referenced`, and the relationships that only they used. Returns how many there
    /// were, and the parts that may be unused now.
    static func drop(
        from package: inout OPCPackage, mainPath: String, referenced: Set<String>, limits: SecurityLimits,
        keeping keeps: (_ name: String, _ note: SwiftOfficeCore.XMLElement) -> Bool = { _, _ in false }
    ) throws(OfficeError) -> (count: Int, targets: Set<String>) {
        var (count, targets): (Int, Set<String>) = (0, [])
        for kind in ["footnote", "endnote"] {
            let relationship = package.relationships(for: mainPath).first { WordPartRole($0)?.rawValue == kind + "s" }
            guard let path = relationship.map({ OPCPackage.resolveTarget($0.target, relativeTo: mainPath) }),
                  var part = try package.xmlPart(path, limits: limits) else { continue }
            var dropped: [SwiftOfficeCore.XMLElement] = []
            part.root.children.removeAll { child in
                // Separators have a type.
                guard case .element(let note) = child, note.localName == kind,
                      ["normal", nil].contains(note.attribute(localName: "type")) else { return false }
                let name = "\(kind) \(note.attribute(localName: "id") ?? "")"
                guard !referenced.contains(name), !keeps(name, note) else { return false }
                dropped.append(note)
                return true
            }
            guard !dropped.isEmpty else { continue }
            count += dropped.count
            var (gone, used): (Set<String>, Set<String>) = ([], [])
            dropped.forEach { collectValues(of: $0, into: &gone) }
            collectValues(of: part.root, into: &used)
            let relationships = package.relationships(for: path)
            let unused = relationships.filter { gone.contains($0.id) && !used.contains($0.id) }
            for relationship in unused where !relationship.isExternal {
                targets.insert(OPCPackage.resolveTarget(relationship.target, relativeTo: path))
            }
            package.relationshipsByPart[path] = relationships.filter { !unused.contains($0) }
            try package.setXMLPart(path, contentType: nil, document: part)
        }
        return (count, targets)
    }

    private static func collectValues(of element: SwiftOfficeCore.XMLElement, into values: inout Set<String>) {
        for attribute in element.attributes { values.insert(attribute.value) }
        for case .element(let child) in element.children { collectValues(of: child, into: &values) }
    }
}

extension WordDocument {
    /// The file without its unreferenced notes and how many there were; `nil` if there are none.
    package static func withoutUnreferencedNotes(_ data: Data, limits: SecurityLimits) throws(OfficeError) -> (data: Data, count: Int)? {
        var package = try OPCPackage(data: data, limits: limits)
        let mainPath = try WordReader.mainDocumentPath(in: package, allowMacros: true)
        try WordPartRole.separate(in: &package, mainPath: mainPath, limits: limits)
        guard let root = try package.xmlPart(mainPath, limits: limits)?.root else { return nil }
        let (count, targets) = try WordUnreferencedNotes.drop(
            from: &package, mainPath: mainPath, referenced: WordUnreferencedNotes.references(in: root), limits: limits
        )
        guard count > 0 else { return nil }
        package.removeUnusedParts(targets)
        return (try package.serialize(limits: limits), count)
    }
}

extension OPCPackage {
    /// Removes those of `candidates` that no relationship leads to, and what only they used.
    mutating func removeUnusedParts(_ candidates: Set<String>) {
        guard !candidates.isEmpty else { return }
        var refCounts: [String: Int] = [:]
        for (source, rels) in relationshipsByPart {
            for rel in rels where !rel.isExternal {
                let target = OPCPackage.resolveTarget(rel.target, relativeTo: source)
                refCounts[Self.canonicalKey(target), default: 0] += 1
            }
        }

        var queue = Set(candidates.map(Self.canonicalKey)).filter { refCounts[$0, default: 0] == 0 }
        var processed = Set<String>()
        while let candidate = queue.popFirst() {
            guard processed.insert(candidate).inserted,
                  refCounts[candidate, default: 0] == 0,
                  hasPart(candidate) else {
                continue
            }
            for rel in relationships(for: candidate) where !rel.isExternal {
                let subTarget = Self.canonicalKey(OPCPackage.resolveTarget(rel.target, relativeTo: candidate))
                let updated = max(0, refCounts[subTarget, default: 0] - 1)
                refCounts[subTarget] = updated
                if updated == 0 {
                    queue.insert(subTarget)
                }
            }
            removePart(candidate)
            overrideContentTypes[candidate] = nil
            relationshipsByPart[candidate] = nil
        }
    }
}
