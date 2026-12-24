import SwiftOfficeCore

extension SwiftOfficeCore.XMLElement {
    private static let relationshipURIs: Set<String> = [
        OPCNamespaces.relationships, "http://purl.oclc.org/ooxml/officeDocument/relationships"
    ]

    func isRelationshipAttribute(_ attribute: SwiftOfficeCore.XMLAttribute) -> Bool {
        guard let prefix = attribute.prefix, prefix != "xmlns" else { return false }
        if let uri = self[attribute: "xmlns:\(prefix)"] { return Self.relationshipURIs.contains(uri) }
        return prefix == "r"
    }

    // Shape readers detach descendants from their ancestors. Keep nonstandard bindings at the point of use.
    @discardableResult
    mutating func bindRelationshipPrefixes(inheriting parent: [String: String] = [:]) -> Bool {
        var changed = false
        let scope = MarkupCompatibility.collectNamespaces(on: self, inheriting: parent)
        for attr in attributes {
            guard let prefix = attr.prefix, prefix != "xmlns", let uri = scope[prefix],
                  (prefix == "r") != Self.relationshipURIs.contains(uri) else { continue }
            self[attribute: "xmlns:\(prefix)"] = uri
            changed = true
        }
        for index in children.indices {
            guard case .element(var child) = children[index] else { continue }
            if child.bindRelationshipPrefixes(inheriting: scope) {
                children[index] = .element(child)
                changed = true
            }
        }
        return changed
    }

    mutating func preserveRootAttributes(_ source: [SwiftOfficeCore.XMLAttribute]) {
        // Office 2007 writes `ve:Ignorable`, which is the same attribute.
        let own = attributes.first { $0.hasLocalName("Ignorable") }
        for attr in source where self[attribute: attr.name] == nil && !(own != nil && attr.hasLocalName("Ignorable")) {
            attributes.append(attr)
        }
        if let own, let other = source.first(where: { $0.hasLocalName("Ignorable") })?.value, other != own.value {
            var prefixes = other.split(whereSeparator: \.isWhitespace)
            for token in own.value.split(whereSeparator: \.isWhitespace) where !prefixes.contains(token) {
                prefixes.append(token)
            }
            self[attribute: own.name] = prefixes.joined(separator: " ")
        }
    }

    func unboundPrefix(inheriting parent: [String: String] = [:]) -> String? {
        let scope = MarkupCompatibility.collectNamespaces(on: self, inheriting: parent)
        func unbound(_ prefix: String) -> Bool { prefix != "xml" && (scope[prefix] ?? "").isEmpty }
        if let prefix, unbound(prefix) { return prefix }
        for attr in attributes where !attr.isNamespaceDeclaration {
            if let prefix = attr.prefix, unbound(prefix) { return prefix }
            if attr.hasLocalName("Ignorable") || (localName == "Choice" && attr.name == "Requires") {
                for token in attr.value.split(whereSeparator: \.isWhitespace) where unbound(String(token)) {
                    return String(token)
                }
            }
        }
        for case .element(let child) in children {
            if let missing = child.unboundPrefix(inheriting: scope) { return missing }
        }
        return nil
    }
}
