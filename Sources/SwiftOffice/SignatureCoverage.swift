import Foundation
import SwiftOfficeCore

/// Parts and relationships that verified references protect.
struct SignatureCoverage {
    private enum Relationships {
        case all
        case selected(ids: Set<String>, types: Set<String>)
    }

    var usesWeakDigest = false
    private var parts = Set<String>()
    private var relationshipParts: [String: [Relationships]] = [:]

    /// `path` was hashed with `transforms`. Without a content type in its URI a part could be reinterpreted.
    mutating func add(_ path: String, transforms: SwiftOfficeCore.XMLElement?, namesContentType: Bool) {
        let key = path.lowercased()
        guard key.hasSuffix(".rels") else {
            if namesContentType { parts.insert(key) }
            return
        }
        let selection = transforms?.children(localName: "Transform").first {
            $0.attribute(localName: "Algorithm") == XMLCanonicalizer.relationshipTransformURI
        }
        guard let selection else {
            relationshipParts[key, default: []].append(.all)
            return
        }
        var ids = Set<String>()
        var types = Set<String>()
        XMLCanonicalizer.collectTransformCriteria(from: selection, ids: &ids, types: &types)
        relationshipParts[key, default: []].append(.selected(ids: ids, types: types))
    }

    private func protects(_ relationship: OPCRelationship, in key: String) -> Bool {
        (relationshipParts[key] ?? []).contains { covered in
            switch covered {
            case .all: true
            case .selected(let ids, let types): ids.contains(relationship.id) || types.contains(relationship.type)
            }
        }
    }

    private static let unsignedRootTypes: Set<String> = [
        "core-properties", "coreProperties", "extended-properties", "extendedProperties", "custom-properties", "customProperties",
        "thumbnail"
    ]

    /// Everything a reader would use that no verified reference protects.
    func uncoveredContent(in package: OPCPackage) -> [String] {
        var uncovered: [String] = []
        var propertyParts = Set<String>()
        var contentTargets = Set<String>()
        for (source, relationships) in package.relationshipsByPart {
            let normalized = OPCPackage.normalizePartPath(source)
            guard !Self.isSignaturePart(normalized) else { continue }
            let relationshipsPath = Self.relationshipsPath(of: normalized)
            for relationship in relationships {
                let kind = relationship.type.split(separator: "/").last.map(String.init) ?? ""
                let target = OPCPackage.resolveInternalTarget(of: relationship, relativeTo: normalized)?.lowercased()
                if normalized == "/", relationship.type.hasSuffix("/digital-signature/origin") { continue }
                if normalized == "/", !relationship.isExternal, Self.unsignedRootTypes.contains(kind) {
                    if let target { propertyParts.insert(target) }
                    continue
                }
                if let target { contentTargets.insert(target) }
                if !protects(relationship, in: relationshipsPath.lowercased()) {
                    uncovered.append("\(relationshipsPath)#\(relationship.id)")
                }
            }
        }
        for path in package.partPaths {
            let key = path.lowercased()
            // The content could use a part that only lies in the folder of the signatures.
            if Self.isSignaturePart(path) && !contentTargets.contains(key) { continue }
            // A part that the content also uses is content, even when it claims to be document properties.
            if propertyParts.contains(key) && !contentTargets.contains(key) { continue }
            if !parts.contains(key) { uncovered.append(path) }
        }
        return uncovered.sorted()
    }

    private static func isSignaturePart(_ path: String) -> Bool {
        path.lowercased().hasPrefix("/_xmlsignatures/")
    }

    private static func relationshipsPath(of source: String) -> String {
        guard let slash = source.lastIndex(of: "/") else { return source }
        return "\(source[...slash])_rels/\(source[source.index(after: slash)...]).rels"
    }
}
