import Foundation

/// ECMA-376 Part 3 Markup Compatibility and Extensibility (`mc:AlternateContent`) utilities.
public enum MarkupCompatibility {
    /// Standard OOXML namespaces that SwiftOffice natively understands when choosing `<mc:Choice>`.
    public static let defaultSupportedNamespaces: Set<String> = [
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
        "dsp": "http://schemas.microsoft.com/office/drawing/2008/diagram",
        "asvg": "http://schemas.microsoft.com/office/drawing/2016/SVG/main"
    ]

    /// Collect `xmlns:<prefix>` declarations from an element.
    public static func collectNamespaces(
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

    /// Iteratively unwraps an `<mc:AlternateContent>` element to the children of the first matching
    /// `<mc:Choice>`, or `<mc:Fallback>` if no choice's `Requires` prefixes are all supported.
    /// Non-`AlternateContent` elements are returned as a single-element array.
    public static func unwrap(
        _ element: XMLElement,
        inScopeNamespaces: [String: String] = [:],
        supportedNamespaces: Set<String> = defaultSupportedNamespaces
    ) -> [XMLElement] {
        guard element.hasLocalName("AlternateContent") else { return [element] }

        var output: [XMLElement] = []
        // Process queue iteratively in document order using a reversed work stack
        var stack: [(el: XMLElement, scope: [String: String])] = [(element, inScopeNamespaces)]

        while let (current, parentScope) = stack.popLast() {
            let localScope = collectNamespaces(on: current, inheriting: parentScope)
            guard isMarkupCompatibilityElement(current, in: localScope, expectedLocalName: "AlternateContent") else {
                output.append(current)
                continue
            }

            var matchedChildren: [(XMLElement, [String: String])]?
            for child in current.children {
                guard case .element(let choice) = child,
                      isMarkupCompatibilityElement(choice, in: localScope, expectedLocalName: "Choice") else {
                    continue
                }
                let choiceScope = collectNamespaces(on: choice, inheriting: localScope)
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
                    matchedChildren = choice.elementChildren.map { ($0, choiceScope) }
                    break
                }
            }

            if matchedChildren == nil {
                for case .element(let fallback) in current.children
                where isMarkupCompatibilityElement(fallback, in: localScope, expectedLocalName: "Fallback") {
                    let fbScope = collectNamespaces(on: fallback, inheriting: localScope)
                    matchedChildren = fallback.elementChildren.map { ($0, fbScope) }
                    break
                }
            }

            if let selected = matchedChildren, !selected.isEmpty {
                for idx in stride(from: selected.count - 1, through: 0, by: -1) {
                    stack.append((selected[idx].0, selected[idx].1))
                }
            }
        }

        return output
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
        return true
    }
}
