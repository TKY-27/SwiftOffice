import Foundation
import SwiftOfficeCore

private typealias XMLElement = SwiftOfficeCore.XMLElement

// MARK: - W3C XML 1.0 and ECMA-376 §13.2.4.24 RelationshipTransform

package enum XMLCanonicalizer {
    private static let xmlNS = "http://www.w3.org/XML/1998/namespace"
    package static let c14n10URI = "http://www.w3.org/TR/2001/REC-xml-c14n-20010315"
    package static let c14n10WithCommentsURI = "http://www.w3.org/TR/2001/REC-xml-c14n-20010315#WithComments"
    package static let excC14NURI = "http://www.w3.org/2001/10/xml-exc-c14n#"
    package static let excC14NWithCommentsURI = "http://www.w3.org/2001/10/xml-exc-c14n#WithComments"
    package static let relationshipTransformURI = "http://schemas.openxmlformats.org/package/2006/RelationshipTransform"

    /// Returns `true` for Exclusive C14N 1.0 (without comments), `false` for Inclusive C14N 1.0 (without comments),
    /// and `nil` for unsupported/comment-preserving transforms.
    package static func supportedExclusiveFlag(for algorithmURI: String) -> Bool? {
        switch algorithmURI.trimmingCharacters(in: .whitespacesAndNewlines) {
        case c14n10URI: return false
        case excC14NURI: return true
        default: return nil
        }
    }

    package static func canonicalize(
        _ element: SwiftOfficeCore.XMLElement,
        inheritedNamespaces: [String: String] = [:],
        exclusive: Bool = false,
        inclusivePrefixes: Set<String> = []
    ) -> Data {
        var out = ""
        var inScope: [String: String] = ["": "", "xml": xmlNS]
        for (prefix, uri) in inheritedNamespaces where prefix != "xml" {
            inScope[prefix] = uri
        }
        let renderedAtStart: [String: String] = ["": "", "xml": xmlNS]
        renderElement(
            element,
            inScope: inScope,
            rendered: renderedAtStart,
            exclusive: exclusive,
            inclusivePrefixes: inclusivePrefixes,
            into: &out
        )
        return Data(out.utf8)
    }

    package static func canonicalizeDocument(
        _ data: Data,
        exclusive: Bool = false,
        inclusivePrefixes: Set<String> = [],
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Data {
        let doc = try C14NXMLParser.parse(data, limits: limits)
        // C14N 1.0 §2.3: a #xA follows each PI before the document element and precedes each PI after it.
        var out = ""
        for instruction in doc.prolog {
            appendProcessingInstruction(instruction, into: &out)
            out.append("\n")
        }
        out.append(String(decoding: canonicalize(doc.root, exclusive: exclusive, inclusivePrefixes: inclusivePrefixes), as: UTF8.self))
        for instruction in doc.epilog {
            out.append("\n")
            appendProcessingInstruction(instruction, into: &out)
        }
        return Data(out.utf8)
    }

    /// Parses XML for canonicalization, keeping whitespace, PIs and character-referenced CRs.
    package static func parseForCanonicalization(
        _ data: Data,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        try C14NXMLParser.parse(data, limits: limits).root
    }

    package static func collectNamespaceBindings(
        on element: SwiftOfficeCore.XMLElement,
        into map: inout [String: String]
    ) {
        for attr in element.attributes where attr.isNamespaceDeclaration {
            if attr.name == "xmlns" {
                map[""] = attr.value
            } else if attr.name.hasPrefix("xmlns:") {
                let prefix = String(attr.name.dropFirst(6))
                if prefix != "xml" { map[prefix] = attr.value }
            }
        }
    }

    package static func applyRelationshipTransform(
        relsData: Data,
        transformElement: SwiftOfficeCore.XMLElement,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Data {
        let doc = try C14NXMLParser.parse(relsData, limits: limits)
        var allowedIDs = Set<String>()
        var allowedTypes = Set<String>()
        collectTransformCriteria(from: transformElement, ids: &allowedIDs, types: &allowedTypes)

        var matched: [(id: String, element: XMLElement)] = []
        for child in doc.root.elementChildren where child.localName == "Relationship" {
            // A namespaced twin such as `x:Target` could show one target here and another one to Office.
            let known: Set<String> = ["Id", "Type", "Target", "TargetMode"]
            guard child.attributes.allSatisfy({ $0.isNamespaceDeclaration || known.contains($0.name) }) else {
                throw .damaged("Relationship has an attribute that the relationship transform does not define")
            }
            guard let id = child[attribute: "Id"],
                  let relType = child[attribute: "Type"],
                  let target = child[attribute: "Target"],
                  allowedIDs.contains(id) || allowedTypes.contains(relType) else {
                continue
            }
            let targetMode = child[attribute: "TargetMode"] ?? "Internal"
            let normalized = XMLElement(
                "Relationship",
                attributes: [
                    XMLAttribute("Id", id),
                    XMLAttribute("Target", target),
                    XMLAttribute("TargetMode", targetMode),
                    XMLAttribute("Type", relType)
                ],
                children: []
            )
            matched.append((id, normalized))
        }
        matched.sort { $0.id < $1.id }
        let root = XMLElement(
            "Relationships",
            attributes: [XMLAttribute("xmlns", OPCNamespaces.packageRelationships)],
            children: matched.map { .element($0.element) }
        )
        return canonicalize(root)
    }

    static func collectTransformCriteria(
        from element: SwiftOfficeCore.XMLElement,
        ids: inout Set<String>,
        types: inout Set<String>
    ) {
        for child in element.elementChildren {
            switch child.localName {
            case "RelationshipReference":
                if let srcID = child.attribute(localName: "SourceId"), !srcID.isEmpty {
                    ids.insert(srcID)
                }
            case "RelationshipsGroupReference":
                if let srcType = child.attribute(localName: "SourceType")
                    ?? child.attribute(localName: "RelationshipType"),
                   !srcType.isEmpty {
                    types.insert(srcType)
                }
            default:
                collectTransformCriteria(from: child, ids: &ids, types: &types)
            }
        }
    }

    private static func renderElement(
        _ element: XMLElement,
        inScope parentScope: [String: String],
        rendered parentRendered: [String: String],
        exclusive: Bool,
        inclusivePrefixes: Set<String>,
        into out: inout String
    ) {
        var currentScope = parentScope
        collectNamespaceBindings(on: element, into: &currentScope)

        var visiblyUsed = Set<String>()
        if exclusive {
            visiblyUsed.insert(element.prefix ?? "")
            for attr in element.attributes where !attr.isNamespaceDeclaration {
                if let pfx = attr.prefix { visiblyUsed.insert(pfx) }
            }
            visiblyUsed.formUnion(inclusivePrefixes)
        }

        var nextRendered = parentRendered
        var nsDecls: [(prefix: String, uri: String)] = []
        for (prefix, uri) in currentScope where prefix != "xml" {
            if exclusive && !visiblyUsed.contains(prefix) { continue }
            let prevURI = parentRendered[prefix] ?? ""
            if uri != prevURI && !(prefix.isEmpty && uri.isEmpty && prevURI.isEmpty) {
                nsDecls.append((prefix, uri))
                nextRendered[prefix] = uri
            }
        }
        nsDecls.sort { lhs, rhs in
            lhs.prefix.isEmpty != rhs.prefix.isEmpty ? lhs.prefix.isEmpty : lhs.prefix < rhs.prefix
        }

        var regularAttrs: [(nsURI: String, local: String, qname: String, value: String)] = []
        for attr in element.attributes where !attr.isNamespaceDeclaration {
            let nsURI = attr.prefix.map { $0 == "xml" ? xmlNS : (currentScope[$0] ?? "") } ?? ""
            regularAttrs.append((nsURI, attr.localName, attr.name, attr.value))
        }
        regularAttrs.sort { lhs, rhs in
            lhs.nsURI != rhs.nsURI ? lhs.nsURI < rhs.nsURI : lhs.local < rhs.local
        }

        out.append("<")
        out.append(element.name)
        for decl in nsDecls {
            out.append(decl.prefix.isEmpty ? " xmlns=\"" : " xmlns:\(decl.prefix)=\"")
            appendEscapedAttribute(decl.uri, into: &out)
            out.append("\"")
        }
        for attr in regularAttrs {
            out.append(" \(attr.qname)=\"")
            appendEscapedAttribute(attr.value, into: &out)
            out.append("\"")
        }
        out.append(">")

        for child in element.children {
            switch child {
            case .text(let str):
                // Raw line ends were normalized by the parser; any CR left came from `&#xD;` and stays.
                appendEscapedText(str, into: &out)
            case .element(let childEl) where childEl.name == C14NProcessingInstruction.sentinelName:
                appendProcessingInstruction(childEl, into: &out)
            case .element(let childEl):
                renderElement(
                    childEl,
                    inScope: currentScope,
                    rendered: nextRendered,
                    exclusive: exclusive,
                    inclusivePrefixes: inclusivePrefixes,
                    into: &out
                )
            }
        }
        out.append("</\(element.name)>")
    }

    /// C14N 1.0 §2.3: `<?target?>`, or `<?target data?>` when the PI has a string value; data is not escaped.
    private static func appendProcessingInstruction(_ sentinel: XMLElement, into out: inout String) {
        guard let instruction = C14NProcessingInstruction.decode(sentinel) else { return }
        out.append("<?")
        out.append(instruction.target)
        if !instruction.data.isEmpty {
            out.append(" ")
            out.append(instruction.data)
        }
        out.append("?>")
    }

    private static func appendEscapedAttribute(_ str: String, into out: inout String) {
        for scalar in str.unicodeScalars {
            switch scalar.value {
            case 0x26: out.append("&amp;")
            case 0x3C: out.append("&lt;")
            case 0x22: out.append("&quot;")
            case 0x09: out.append("&#x9;")
            case 0x0A: out.append("&#xA;")
            case 0x0D: out.append("&#xD;")
            default: out.unicodeScalars.append(scalar)
            }
        }
    }

    private static func appendEscapedText(_ str: String, into out: inout String) {
        for scalar in str.unicodeScalars {
            switch scalar.value {
            case 0x26: out.append("&amp;")
            case 0x3C: out.append("&lt;")
            case 0x3E: out.append("&gt;")
            case 0x0D: out.append("&#xD;")
            default: out.unicodeScalars.append(scalar)
            }
        }
    }
}
