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
        var renderer = Renderer(exclusive: exclusive, inclusivePrefixes: inclusivePrefixes)
        renderer.inScope.merge(inheritedNamespaces.filter { $0.key != "xml" }) { $1 }
        renderer.render(element, isApex: true)
        return Data(renderer.out.utf8)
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

    static let dsig = "http://www.w3.org/2000/09/xmldsig#"
    static let opc = "http://schemas.openxmlformats.org/package/2006/digital-signature"
    private static let signatureNames: Set<String> = [
        "Signature", "SignedInfo", "SignatureMethod", "CanonicalizationMethod", "Reference", "Transforms", "Transform",
        "DigestMethod", "DigestValue", "SignatureValue", "KeyInfo", "KeyValue", "RSAKeyValue", "Modulus", "Exponent",
        "X509Data", "X509Certificate", "Object", "Manifest", "SignatureProperties", "SignatureProperty"
    ]

    static func validSignatureNamespaces(_ root: SwiftOfficeCore.XMLElement) -> Bool {
        var bindings = [String: String]()
        func visit(_ element: XMLElement, parent: String) -> Bool {
            var previous = [String: String?]()
            for attribute in element.attributes where attribute.isNamespaceDeclaration {
                let prefix = attribute.name == "xmlns" ? "" : attribute.localName
                previous[prefix] = .some(bindings[prefix])
                bindings[prefix] = attribute.value
            }
            let name = element.localName
            let namespace = bindings[element.prefix ?? ""]
            if signatureNames.contains(name), namespace != dsig { return false }
            if ["SignatureTime", "RelationshipReference", "RelationshipsGroupReference"].contains(name)
                || parent == "SignatureTime" && ["Value", "Format"].contains(name) {
                if namespace != opc { return false }
            }
            if name == "InclusiveNamespaces", namespace != excC14NURI { return false }
            if ["SigningCertificate", "SigningCertificateV2", "SigningTime", "CertDigest"].contains(name),
               namespace != "http://uri.etsi.org/01903/v1.3.2#", namespace != "http://uri.etsi.org/01903/v1.4.1#" { return false }
            for attribute in element.attributes where !attribute.isNamespaceDeclaration && attribute.prefix != nil {
                if ["Algorithm", "SourceId", "SourceType", "URI", "Id", "PrefixList"].contains(attribute.localName) { return false }
            }
            for child in element.elementChildren where !visit(child, parent: name) { return false }
            for (prefix, value) in previous { bindings[prefix] = value }
            return true
        }
        return visit(root, parent: "")
    }

    package static func applyRelationshipTransform(
        relsData: Data,
        transformElement: SwiftOfficeCore.XMLElement,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Data {
        let doc = try C14NXMLParser.parse(relsData, limits: limits)
        var scope = [String: String]()
        collectNamespaceBindings(on: doc.root, into: &scope)
        guard doc.root.localName == "Relationships", scope[doc.root.prefix ?? ""] == OPCNamespaces.packageRelationships else {
            throw .damaged("Invalid OPC relationships namespace")
        }
        var allowedIDs = Set<String>()
        var allowedTypes = Set<String>()
        collectTransformCriteria(from: transformElement, ids: &allowedIDs, types: &allowedTypes)

        var matched: [(id: String, element: XMLElement)] = []
        for child in doc.root.elementChildren where child.localName == "Relationship" {
            var childScope = scope
            collectNamespaceBindings(on: child, into: &childScope)
            guard childScope[child.prefix ?? ""] == OPCNamespaces.packageRelationships else {
                throw .damaged("Invalid OPC relationship namespace")
            }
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
            default: continue
            }
        }
    }

    /// Keeps one table of namespaces and undoes the changes of each element, because hostile XML can declare hundreds of
    /// them around millions of elements.
    private struct Renderer {
        let exclusive: Bool
        let inclusivePrefixes: Set<String>
        var inScope: [String: String] = ["": "", "xml": xmlNS]
        var rendered: [String: String] = ["": "", "xml": xmlNS]
        var out = ""

        mutating func render(_ element: XMLElement, isApex: Bool) {
            var declared: [String: String] = [:]
            collectNamespaceBindings(on: element, into: &declared)
            let outerScope = declared.map { ($0.key, inScope[$0.key]) }
            for (prefix, uri) in declared { inScope[prefix] = uri }

            // Below the apex, only a declaration can make a prefix differ from what was written.
            var candidates = isApex ? Set(inScope.keys) : Set(declared.keys)
            if exclusive {
                candidates.formIntersection(inclusivePrefixes)
                candidates.insert(element.prefix ?? "")
                for attr in element.attributes where !attr.isNamespaceDeclaration {
                    if let prefix = attr.prefix { candidates.insert(prefix) }
                }
            }
            candidates.remove("xml")
            var outerRendered: [(String, String?)] = []
            out.append("<")
            out.append(element.name)
            for prefix in candidates.sorted() {
                guard let uri = inScope[prefix], uri != rendered[prefix] ?? "" else { continue }
                outerRendered.append((prefix, rendered[prefix]))
                rendered[prefix] = uri
                out.append(prefix.isEmpty ? " xmlns=\"" : " xmlns:\(prefix)=\"")
                appendEscapedAttribute(uri, into: &out)
                out.append("\"")
            }
            renderAttributes(of: element)
            out.append(">")
            for child in element.children { renderChild(child) }
            out.append("</\(element.name)>")

            for (prefix, uri) in outerScope { inScope[prefix] = uri }
            for (prefix, uri) in outerRendered { rendered[prefix] = uri }
        }

        private mutating func renderAttributes(of element: XMLElement) {
            var attributes: [(nsURI: String, local: String, attribute: XMLAttribute)] = []
            for attr in element.attributes where !attr.isNamespaceDeclaration {
                attributes.append((attr.prefix.map { inScope[$0] ?? "" } ?? "", attr.localName, attr))
            }
            attributes.sort { lhs, rhs in
                lhs.nsURI != rhs.nsURI ? lhs.nsURI < rhs.nsURI : lhs.local < rhs.local
            }
            for item in attributes {
                out.append(" \(item.attribute.name)=\"")
                appendEscapedAttribute(item.attribute.value, into: &out)
                out.append("\"")
            }
        }

        private mutating func renderChild(_ child: SwiftOfficeCore.XMLChild) {
            switch child {
            case .text(let text):
                // Raw line ends were normalized by the parser; any CR left came from `&#xD;` and stays.
                appendEscapedText(text, into: &out)
            case .element(let element) where element.name == C14NProcessingInstruction.sentinelName:
                appendProcessingInstruction(element, into: &out)
            case .element(let element):
                render(element, isApex: false)
            }
        }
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
