import SwiftOfficeCore

extension SwiftOfficeCore.XMLElement {
    private static let mainNamespaces: Set<String> = [
        SpreadsheetXML.namespace, "http://purl.oclc.org/ooxml/spreadsheetml/main"
    ]

    /// The namespaces in effect inside this element.
    func scope(in outer: [String: String]) -> [String: String] {
        guard attributes.contains(where: \.isNamespaceDeclaration) else { return outer }
        var scope = outer
        for attribute in attributes where attribute.isNamespaceDeclaration {
            scope[attribute.prefix == nil ? "" : attribute.localName] = attribute.value
        }
        return scope
    }

    /// `false` when every name below resolves through the root's default namespace.
    var mixesNamespaces: Bool {
        prefix != nil || attributes.contains { $0.isNamespaceDeclaration || $0.prefix.map { $0 != "xml" } ?? false }
            || elementChildren.contains(where: \.mixesNamespaces)
    }

    /// The root with SpreadsheetML elements in the default namespace, so elements the writer adds match the others.
    /// The Open XML SDK writes `<x:styleSheet xmlns:x="...">`.
    func withDefaultNamespace() -> Self {
        let scope = scope(in: [:])
        guard let main = scope[prefix ?? ""], Self.mainNamespaces.contains(main) else { return self }
        var used: [String: String] = [:]
        return unprefixed(main: main, scope: [:], output: "", root: [:], used: &used)
    }

    /// This child of a part's root, ready for a new root that only declares SpreadsheetML as the default namespace.
    func detached(from root: @autoclosure () throws -> Self?) rethrows -> Self {
        guard mixesNamespaces else { return self }
        return try detached(from: root()?.scope(in: [:]) ?? [:])
    }

    func detached(from inherited: [String: String]) -> Self {
        var used: [String: String] = [:]
        var item = unprefixed(
            main: SpreadsheetXML.namespace, scope: inherited, output: SpreadsheetXML.namespace, root: inherited, used: &used
        )
        for name in used.keys.sorted() where item[attribute: "xmlns:\(name)"] == nil {
            item[attribute: "xmlns:\(name)"] = used[name]
        }
        return item
    }

    /// `output` is the default namespace at this place in the result. `used` collects other prefixes that only `root` declares.
    private func unprefixed(
        main: String, scope outer: [String: String], output: String, root: [String: String], used: inout [String: String]
    ) -> Self {
        let scope = scope(in: outer)
        var copy = self
        let own = self[attribute: "xmlns"]
        let namespace = scope[prefix ?? ""]
        let needed: String
        if let namespace, Self.mainNamespaces.contains(namespace) {
            copy.name = localName
            needed = main
        } else {
            needed = prefix == nil ? namespace ?? output : own ?? output
        }
        if needed != output || own != nil && own != needed {
            copy[attribute: "xmlns"] = needed == output ? nil : needed
        }

        let prefixes = [copy.prefix] + attributes.filter { !$0.isNamespaceDeclaration }.map(\.prefix)
        for case let name? in prefixes {
            if let uri = scope[name], root[name] == uri { used[name] = uri }
        }
        copy.children = copy.children.map { child in
            guard case .element(let inner) = child else { return child }
            return .element(inner.unprefixed(main: main, scope: scope, output: needed, root: root, used: &used))
        }
        return copy
    }
}
