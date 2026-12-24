import Foundation

extension OPCPackage {
    private static let strictAddress = "http://purl.oclc.org/ooxml/"

    package func usesStrictAddresses(in path: String, limits: SecurityLimits) throws(OfficeError) -> Bool {
        try partData(path, limits: limits)?.range(of: Data(Self.strictAddress.utf8)) != nil
    }

    /// Gives namespaces and relationship types of ISO/IEC 29500 Strict their Transitional addresses, which the writers
    /// use. The names of elements and attributes are the same in both.
    package mutating func translateStrictAddresses(limits: SecurityLimits) throws(OfficeError) {
        for path in partPaths {
            let lower = path.lowercased()
            guard lower.hasSuffix(".xml") || lower.hasSuffix(".vml"), try usesStrictAddresses(in: path, limits: limits),
                  var document = try xmlPart(path, limits: limits) else { continue }
            // Custom XML is the user's own data, except its properties and the list of cited sources.
            if lower.hasPrefix("/customxml/"), !["datastoreItem", "Sources"].contains(document.root.localName) { continue }
            document.root.attributes.removeAll { $0.localName == "conformance" && $0.value == "strict" }
            Self.translateStrictAddresses(in: &document.root)
            try setXMLPart(path, contentType: nil, document: document)
        }
        for (part, relationships) in relationshipsByPart {
            relationshipsByPart[part] = relationships.map { relationship in
                var copy = relationship
                copy.type = Self.transitionalAddress(copy.type)
                return copy
            }
        }
    }

    /// The regions of a table in the order of the digits of `w:val`, which Strict files leave out.
    private static let tableRegions = [
        "firstRow", "lastRow", "firstColumn", "lastColumn", "oddVBand", "evenVBand", "oddHBand", "evenHBand",
        "firstRowFirstColumn", "firstRowLastColumn", "lastRowFirstColumn", "lastRowLastColumn"
    ]

    private static func translateStrictAddresses(in element: inout XMLElement) {
        if element.localName == "cnfStyle", element.attribute(localName: "val") == nil {
            let digits = tableRegions.map { ["1", "true", "on"].contains(element.attribute(localName: $0) ?? "0") ? "1" : "0" }
            element.attributes.append(XMLAttribute((element.prefix.map { $0 + ":" } ?? "") + "val", digits.joined()))
        }
        for index in element.attributes.indices {
            element.attributes[index].value = transitionalAddress(element.attributes[index].value)
        }
        for index in element.children.indices {
            guard case .element(var child) = element.children[index] else { continue }
            translateStrictAddresses(in: &child)
            element.children[index] = .element(child)
        }
    }

    /// `…/ooxml/drawingml/main` is `…/drawingml/2006/main` in Transitional files.
    package static func transitionalAddress(_ address: String) -> String {
        guard address.hasPrefix(strictAddress) else { return address }
        var parts = address.dropFirst(strictAddress.count).split(separator: "/").map(String.init)
        guard let last = parts.last, parts.count > 1 else { return address }
        let renamed = ["extendedProperties": "extended-properties", "customProperties": "custom-properties"]
        parts[parts.count - 1] = renamed[last] ?? last
        parts.insert("2006", at: 1)
        return "http://schemas.openxmlformats.org/" + parts.joined(separator: "/")
    }
}
