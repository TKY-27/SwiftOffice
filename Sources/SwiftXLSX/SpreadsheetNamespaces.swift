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

    /// `false` if an element without a prefix declares that it belongs elsewhere.
    var isMain: Bool { self[attribute: "xmlns"].map(Self.mainNamespaces.contains) ?? true }

    static let extensionNamespaces = ["x14": SparklineXMLCodec.x14Namespace, "xm": SparklineXMLCodec.xmNamespace]

    /// What the writer declares around conditional formats: SpreadsheetML without a prefix, and in the extension `x14` and `xm`.
    static func writerNamespaces(isExtended: Bool) -> [String: String] {
        var result = isExtended ? extensionNamespaces : [:]
        result[""] = SpreadsheetXML.namespace
        return result
    }

    /// This element with the prefixes that the writer uses. It declares all but `writerNamespaces` where it needs them, so that
    /// it means the same everywhere.
    func selfContained(in outer: [String: String], isExtended: Bool) -> Self {
        selfContained(in: outer, shown: Self.writerNamespaces(isExtended: isExtended))
    }

    /// `shown` has the namespaces around the result.
    private func selfContained(in outer: [String: String], shown around: [String: String]) -> Self {
        let scope = scope(in: outer)
        var shown = self.scope(in: around)
        var copy = self
        let namespace = scope[prefix ?? ""]
        let usual = Self.extensionNamespaces.first { $0.value == namespace }?.0
        if Self.mainNamespaces.isSuperset(of: [shown[""] ?? "", namespace ?? ""]) {
            copy.name = localName
        } else if let usual, shown[usual] == namespace || shown[usual] == nil && [nil, namespace].contains(scope[usual]) {
            copy.name = usual + ":" + localName
            copy.declare(usual, as: namespace, in: &shown)
        } else {
            copy.declare(prefix, as: namespace, in: &shown)
        }
        for attribute in attributes where !attribute.isNamespaceDeclaration {
            if let prefix = attribute.prefix, prefix != "xml" { copy.declare(prefix, as: scope[prefix], in: &shown) }
        }
        // The content of a branch is taken out of it when the branch is chosen.
        let inside = ["AlternateContent", "Choice", "Fallback"].contains(localName) ? around : shown
        copy.children = children.map { child in
            guard case .element(let inner) = child else { return child }
            return .element(inner.selfContained(in: scope, shown: inside))
        }
        return copy
    }

    /// With all these namespaces, also those that only the value of an attribute names, like `Requires`.
    func declaring(_ namespaces: [String: String]) -> Self {
        var copy = self
        for (prefix, namespace) in namespaces.sorted(by: { $0.0 < $1.0 }) {
            copy[attribute: prefix.isEmpty ? "xmlns" : "xmlns:" + prefix] = namespace
        }
        return copy
    }

    private mutating func declare(_ prefix: String?, as namespace: String?, in shown: inout [String: String]) {
        guard let namespace, shown[prefix ?? ""] != namespace else { return }
        self[attribute: prefix.map { "xmlns:" + $0 } ?? "xmlns"] = namespace
        shown[prefix ?? ""] = namespace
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
