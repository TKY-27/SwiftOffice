import SwiftOfficeCore

extension OPCPackage {
    /// Makes what the charts name agree with their relationships, as the last step of a save. Office repairs a file in
    /// which a chart names a relationship that is gone.
    ///
    /// Without `keepsFileLinks`, the links of a chart to local files and network shares go too, except the one to its workbook.
    package mutating func repairChartReferences(keepsFileLinks: Bool, limits: SecurityLimits) throws(OfficeError) {
        for path in partPaths {
            guard let type = contentType(forPart: path)?.lowercased() else { continue }
            let isChart = type.contains("drawingml.chart+xml") || type.contains("ms-office.chartex+xml")
            // Nobody can open a part that is not XML, and it stays as it is.
            guard isChart || type.contains("drawingml.chartshapes+xml"),
                  var document = try? xmlPart(path, limits: limits) else { continue }
            let dropsFileLinks = isChart && !keepsFileLinks
            let workbooks = dropsFileLinks ? document.root.workbookReferences : []
            let relationships = relationships(for: path)
            let kept = relationships.filter { link in
                guard link.isExternal else { return hasPart(Self.resolveTarget(link.target, relativeTo: path)) }
                return !dropsFileLinks || workbooks.contains(link.id) || LinkSafety.exportAddress(link.target) != nil
            }
            if kept.count < relationships.count { relationshipsByPart[path] = kept }
            guard document.root.removeReferences(exceptTo: Set(kept.map(\.id))) else { continue }
            try setXMLPart(path, contentType: nil, document: document)
        }
    }

    /// Removes from a part what names a relationship that it does not have.
    package mutating func removeLostReferences(from path: String, limits: SecurityLimits) throws(OfficeError) {
        guard var document = try xmlPart(path, limits: limits),
              document.root.removeReferences(exceptTo: Set(relationships(for: path).map(\.id))) else { return }
        try setXMLPart(path, contentType: nil, document: document)
    }
}

private extension XMLElement {
    /// The relationships that `externalData` names. It stands at the end of a chart, or deeper in the charts of Office 2016.
    var workbookReferences: Set<String> {
        var found: Set<String> = []
        func visit(_ node: XMLElement) {
            if node.localName == "externalData", let id = node.attribute(localName: "id") { found.insert(id) }
            node.elementChildren.forEach(visit)
        }
        visit(self)
        return found
    }

    /// Removes the elements that name a relationship other than `ids`. A picture only loses the reference, because a
    /// fill needs its `blip`. Returns whether there were any.
    mutating func removeReferences(exceptTo ids: Set<String>, scope outer: [String: String] = [:]) -> Bool {
        let scope = MarkupCompatibility.collectNamespaces(on: self, inheriting: outer)
        func isLost(_ attribute: XMLAttribute, in scope: [String: String]) -> Bool {
            guard let prefix = attribute.prefix, let address = scope[prefix], !attribute.value.isEmpty else { return false }
            return OPCPackage.transitionalAddress(address) == OPCNamespaces.relationships && !ids.contains(attribute.value)
        }
        var changed = false
        children = children.compactMap { child in
            guard case .element(var node) = child else { return child }
            let inner = MarkupCompatibility.collectNamespaces(on: node, inheriting: scope)
            if node.attributes.contains(where: { isLost($0, in: inner) }) {
                changed = true
                guard node.localName == "blip" else { return nil }
                node.attributes.removeAll { isLost($0, in: inner) }
            }
            if node.removeReferences(exceptTo: ids, scope: scope) { changed = true }
            return .element(node)
        }
        return changed
    }
}
