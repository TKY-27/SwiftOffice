import SwiftOfficeCore
import SwiftOfficeRender

extension WordWriter {
    /// XML copied from another document names parts in that document, even if the same names exist here.
    mutating func writePreserved(
        _ node: WordPreservedElement, intoPart part: String
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        guard let token = node.origin.value?.token, token !== document.importToken || sourcePackage == nil,
              let source = token.package else {
            return emitPreservedElement(node, intoPart: part)
        }
        var copy = node
        var prefixes = Set<String>()
        WordSchema.collectUsedPrefixes(in: copy.xml, into: &prefixes)
        for prefix in prefixes.sorted() {
            let name = "xmlns:" + prefix
            let known = WordSchema.knownPrefixURIs[prefix]
            // Carry aliases and rebindings of known namespaces. Leave private extensions to the destination's prefix filter.
            guard let uri = node.namespaces.value?[prefix], known != uri, copy.xml[attribute: name] == nil,
                  known != nil || WordSchema.knownPrefixURIs.values.contains(OPCPackage.transitionalAddress(uri)) else { continue }
            copy.xml[attribute: name] = uri
        }

        // Reserve each destination before following edges, so shared parts and cycles are copied only once.
        let key = ObjectIdentifier(token)
        var pending: [(String, String)] = []
        func destination(_ path: String) throws(OfficeError) -> String {
            let canon = OPCPackage.canonicalPartKey(path)
            guard !token.storyPaths.contains(canon) else {
                throw .damaged("A copied object refers back to a source document story", part: path)
            }
            if let known = copiedPartPaths[key]?[canon] { return known }
            guard let payload = source.entryPayload(for: path), let slash = path.lastIndex(of: "/") else {
                throw .missingPart(path)
            }
            let directory = path[...slash]
            let file = path[path.index(after: slash)...]
            var target: String
            repeat {
                target = "\(directory)copy\(nextCopiedPart)-\(file)"
                nextCopiedPart += 1
            } while package.hasPart(target)
            package.setEntryPayload(payload, for: target, contentType: source.contentType(forPart: path))
            copiedPartPaths[key, default: [:]][canon] = target
            pending.append((path, target))
            return target
        }

        for index in copy.relationships.indices where !copy.relationships[index].isExternal
            && !copy.relationships[index].target.hasPrefix("#") {
            copy.relationships[index].target = try destination(node.relationships[index].target)
        }
        while let (path, target) = pending.popLast() {
            var links = source.relationships(for: path)
            for index in links.indices where !links[index].isExternal && !links[index].target.hasPrefix("#") {
                let old = links[index].target
                let child = try destination(OPCPackage.resolveTarget(old, relativeTo: path))
                let fragment = old.firstIndex(of: "#").map { String(old[$0...]) } ?? ""
                links[index].target = OPCPackage.relativeTarget(to: child, from: target) + fragment
            }
            // IDs are local to each new part, so its XML and binary payloads stay byte-for-byte intact.
            if !links.isEmpty { package.relationshipsByPart[target] = links }
        }
        return emitPreservedElement(copy, intoPart: part)
    }
}
