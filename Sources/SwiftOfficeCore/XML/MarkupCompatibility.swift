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
        "p": OPCNamespaces.presentationML,
        "a": OPCNamespaces.drawingML,
        "c": OPCNamespaces.chartML,
        "r": OPCNamespaces.relationships,
        "p14": OPCNamespaces.p14,
        "p15": OPCNamespaces.p15,
        "a14": OPCNamespaces.a14,
        "a16": OPCNamespaces.a16,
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
        return map
    }

    /// Unwrap an `<mc:AlternateContent>` element to the children of the first matching `<mc:Choice>`,
    /// or `<mc:Fallback>` if no choice's `Requires` prefixes are all supported.
    /// Non-`AlternateContent` elements are returned as a single-element array.
    public static func unwrap(
        _ element: XMLElement,
        inScopeNamespaces: [String: String] = [:],
        supportedNamespaces: Set<String> = defaultSupportedNamespaces
    ) -> [XMLElement] {
        guard element.localName == "AlternateContent" else { return [element] }
        let localScope = collectNamespaces(on: element, inheriting: inScopeNamespaces)

        for child in element.elementChildren where child.localName == "Choice" {
            let choiceScope = collectNamespaces(on: child, inheriting: localScope)
            guard let requires = child.attribute(localName: "Requires") else { continue }
            let prefixes = requires.split(whereSeparator: \.isWhitespace).map(String.init)
            guard !prefixes.isEmpty else { continue }
            let allSupported = prefixes.allSatisfy { prefix in
                if let uri = choiceScope[prefix] ?? fallbackPrefixNamespaces[prefix] {
                    return supportedNamespaces.contains(uri)
                }
                return false
            }
            if allSupported {
                return child.elementChildren.flatMap {
                    unwrap($0, inScopeNamespaces: choiceScope, supportedNamespaces: supportedNamespaces)
                }
            }
        }

        if let fallback = element.firstChild(localName: "Fallback") {
            let fbScope = collectNamespaces(on: fallback, inheriting: localScope)
            return fallback.elementChildren.flatMap {
                unwrap($0, inScopeNamespaces: fbScope, supportedNamespaces: supportedNamespaces)
            }
        }
        return []
    }
}
