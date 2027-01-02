import Foundation

/// ECMA-376 Part 3 Markup Compatibility and Extensibility (`mc:AlternateContent`) utilities.
package enum MarkupCompatibility {
    /// Standard OOXML namespaces that SwiftOffice natively understands when choosing `<mc:Choice>`.
    package static let defaultSupportedNamespaces: Set<String> = [
        OPCNamespaces.presentationML,
        OPCNamespaces.drawingML,
        OPCNamespaces.chartML,
        OPCNamespaces.relationships,
        OPCNamespaces.p14,
        OPCNamespaces.p15,
        OPCNamespaces.p159,
        OPCNamespaces.a14,
        OPCNamespaces.a16,
        OPCNamespaces.adec,
        "http://schemas.openxmlformats.org/wordprocessingml/2006/main",
        "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing",
        "http://schemas.openxmlformats.org/drawingml/2006/picture",
        "http://schemas.microsoft.com/office/word/2010/wordml",
        "http://schemas.microsoft.com/office/word/2010/wordprocessingShape",
        "http://schemas.microsoft.com/office/word/2010/wordprocessingGroup",
        "http://schemas.microsoft.com/office/word/2010/wordprocessingCanvas",
        "http://schemas.openxmlformats.org/spreadsheetml/2006/main",
        "http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing",
        "http://schemas.microsoft.com/office/drawing/2008/diagram",
        "http://schemas.microsoft.com/office/drawing/2016/SVG/main"
    ]

    /// Known standard prefixes often declared at document root in Office documents.
    private static let fallbackPrefixNamespaces: [String: String] = [
        "mc": OPCNamespaces.markupCompatibility,
        "p": OPCNamespaces.presentationML,
        "a": OPCNamespaces.drawingML,
        "c": OPCNamespaces.chartML,
        "r": OPCNamespaces.relationships,
        "p14": OPCNamespaces.p14,
        "p15": OPCNamespaces.p15,
        "p159": OPCNamespaces.p159,
        "a14": OPCNamespaces.a14,
        "a16": OPCNamespaces.a16,
        "adec": OPCNamespaces.adec,
        "w": "http://schemas.openxmlformats.org/wordprocessingml/2006/main",
        "wp": "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing",
        "pic": "http://schemas.openxmlformats.org/drawingml/2006/picture",
        "w14": "http://schemas.microsoft.com/office/word/2010/wordml",
        "wps": "http://schemas.microsoft.com/office/word/2010/wordprocessingShape",
        "wpg": "http://schemas.microsoft.com/office/word/2010/wordprocessingGroup",
        "wpc": "http://schemas.microsoft.com/office/word/2010/wordprocessingCanvas",
        "x": "http://schemas.openxmlformats.org/spreadsheetml/2006/main",
        "xdr": "http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing",
        "dsp": "http://schemas.microsoft.com/office/drawing/2008/diagram",
        "asvg": "http://schemas.microsoft.com/office/drawing/2016/SVG/main"
    ]

    /// Collect `xmlns:<prefix>` declarations from an element.
    package static func collectNamespaces(
        on element: XMLElement,
        inheriting parent: [String: String] = [:]
    ) -> [String: String] {
        var map = parent
        for attr in element.attributes where attr.prefix == "xmlns" {
            map[attr.localName] = attr.value
        }
        if let defaultNS = element[attribute: "xmlns"] {
            map[""] = defaultNS
        }
        return map
    }

    /// Iteratively unwraps `<mc:AlternateContent>` elements (including nested descendants) to the children
    /// of the first matching `<mc:Choice>`, or `<mc:Fallback>` if no choice's `Requires` prefixes are all supported.
    /// Non-`AlternateContent` elements are returned as a single-element array with any descendant
    /// `<mc:AlternateContent>` blocks recursively unwrapped.
    package static func unwrap(
        _ element: XMLElement,
        inScopeNamespaces: [String: String] = [:],
        supportedNamespaces: Set<String> = defaultSupportedNamespaces
    ) -> [XMLElement] {
        guard containsAlternateContent(element) else { return [element] }

        var output: [XMLElement] = []
        var stack: [(el: XMLElement, scope: [String: String])] = [(element, inScopeNamespaces)]

        while let (current, parentScope) = stack.popLast() {
            let localScope = collectNamespaces(on: current, inheriting: parentScope)
            guard isMarkupCompatibilityElement(current, in: localScope, expectedLocalName: "AlternateContent") else {
                output.append(
                    unwrapDescendants(
                        of: current,
                        inScopeNamespaces: localScope,
                        supportedNamespaces: supportedNamespaces
                    )
                )
                continue
            }

            guard let (branch, branchScope) = selectAlternateBranch(
                of: current,
                localScope: localScope,
                supportedNamespaces: supportedNamespaces
            ) else { continue }
            // Both removed wrappers can introduce or shadow bindings, including the default namespace.
            let promoted = branchScope.keys.filter { branchScope[$0] != parentScope[$0] }.sorted()
            for var child in branch.elementChildren.reversed() {
                for prefix in promoted {
                    let name = prefix.isEmpty ? "xmlns" : "xmlns:\(prefix)"
                    if child[attribute: name] == nil { child[attribute: name] = branchScope[prefix] }
                }
                stack.append((child, parentScope))
            }
        }

        return output
    }

    private static func containsAlternateContent(_ element: XMLElement) -> Bool {
        var stack: [XMLElement] = [element]
        while let current = stack.popLast() {
            if current.hasLocalName("AlternateContent") {
                return true
            }
            for case .element(let child) in current.children {
                stack.append(child)
            }
        }
        return false
    }

    private static func unwrapDescendants(
        of element: XMLElement,
        inScopeNamespaces: [String: String],
        supportedNamespaces: Set<String>
    ) -> XMLElement {
        guard containsAlternateContent(element) else { return element }
        var rewrittenChildren: [XMLChild] = []
        rewrittenChildren.reserveCapacity(element.children.count)
        for child in element.children {
            switch child {
            case .text:
                rewrittenChildren.append(child)
            case .element(let childEl):
                let unwrapped = unwrap(
                    childEl,
                    inScopeNamespaces: inScopeNamespaces,
                    supportedNamespaces: supportedNamespaces
                )
                for item in unwrapped {
                    rewrittenChildren.append(.element(item))
                }
            }
        }
        return XMLElement(element.name, attributes: element.attributes, children: rewrittenChildren)
    }

    private static func selectAlternateBranch(
        of current: XMLElement,
        localScope: [String: String],
        supportedNamespaces: Set<String>
    ) -> (XMLElement, [String: String])? {
        // ECMA-376 Part 3: a branch's own xmlns declarations are in scope for its name and `Requires`.
        for case .element(let choice) in current.children {
            let choiceScope = collectNamespaces(on: choice, inheriting: localScope)
            guard isMarkupCompatibilityElement(choice, in: choiceScope, expectedLocalName: "Choice") else {
                continue
            }
            guard let requires = choice.attribute(localName: "Requires") else { continue }
            let prefixes = requires.split(whereSeparator: \.isWhitespace)
            guard !prefixes.isEmpty else { continue }
            let allSupported = prefixes.allSatisfy { prefixSub in
                let prefix = String(prefixSub)
                if let uri = choiceScope[prefix] ?? fallbackPrefixNamespaces[prefix] {
                    return supportedNamespaces.contains(uri)
                }
                return false
            }
            if allSupported {
                return (choice, choiceScope)
            }
        }

        for case .element(let fallback) in current.children {
            let fbScope = collectNamespaces(on: fallback, inheriting: localScope)
            if isMarkupCompatibilityElement(fallback, in: fbScope, expectedLocalName: "Fallback") {
                return (fallback, fbScope)
            }
        }
        return nil
    }

    private static func isMarkupCompatibilityElement(
        _ element: XMLElement,
        in scope: [String: String],
        expectedLocalName: StaticString
    ) -> Bool {
        guard element.hasLocalName(expectedLocalName) else { return false }
        if let prefix = element.prefix {
            if let boundURI = scope[prefix] ?? fallbackPrefixNamespaces[prefix] {
                return boundURI == OPCNamespaces.markupCompatibility
            }
            return false
        }
        if let defaultURI = scope[""], !defaultURI.isEmpty {
            return defaultURI == OPCNamespaces.markupCompatibility
        }
        return false
    }
}
