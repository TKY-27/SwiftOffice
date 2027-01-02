import SwiftOfficeCore
import SwiftOfficeRender

/// The main document owns these parts. Multiple sections may share one header or footer.
enum WordPartRole: String {
    case styles, numbering, settings, footnotes, endnotes, comments, header, footer, theme

    init?(_ relationship: OPCRelationship) {
        guard !relationship.isExternal else { return nil }
        let type = OPCPackage.transitionalAddress(relationship.type)
        guard type.hasPrefix(WordRelationshipTypes.base) else { return nil }
        self.init(rawValue: String(type.dropFirst(WordRelationshipTypes.base.count)))
    }

    var isStory: Bool {
        switch self {
        case .header, .footer, .footnotes, .endnotes, .comments: true
        default: false
        }
    }

    var rootName: String {
        switch self {
        case .header: "hdr"
        case .footer: "ftr"
        default: rawValue
        }
    }

    var contentType: String {
        switch self {
        case .styles: WordContentTypes.styles
        case .numbering: WordContentTypes.numbering
        case .settings: WordContentTypes.settings
        case .footnotes: WordContentTypes.footnotes
        case .endnotes: WordContentTypes.endnotes
        case .comments: WordContentTypes.comments
        case .header: WordContentTypes.header
        case .footer: WordContentTypes.footer
        case .theme: ThemePart.contentType
        }
    }

    func unusedPath(in package: OPCPackage) -> String {
        let stem = self == .theme ? "/word/theme/theme" : "/word/" + rawValue
        if self != .theme && self != .header && self != .footer && !package.hasPart(stem + ".xml") {
            return stem + ".xml"
        }
        var index = self == .theme || self == .header || self == .footer ? 1 : 2
        while package.hasPart("\(stem)\(index).xml") { index += 1 }
        return "\(stem)\(index).xml"
    }

    private func accepts(_ path: String, in package: OPCPackage, limits: SecurityLimits) throws(OfficeError) -> Bool {
        guard package.hasPart(path) else { return false }
        let type = package.contentType(forPart: path)?.lowercased()
        if type == contentType { return true }
        guard type == nil || type == "application/xml" || type == "text/xml" || type == "application/\(rawValue)+xml",
              let root = try package.xmlPart(path, limits: limits)?.root, root.localName == rootName else { return false }
        if self != .theme { return WordSchema.isWordRoot(root) }
        let uri = MarkupCompatibility.collectNamespaces(on: root)[root.prefix ?? ""]
        return uri.map(OPCPackage.transitionalAddress) == OPCNamespaces.drawingML
    }

    static func reservedPaths(in package: OPCPackage, mainPath: String) -> Set<String> {
        var reserved: Set<String> = [OPCPackage.canonicalKey(OPCPackage.normalizePartPath(mainPath))]
        for link in package.relationships(for: mainPath) where !link.isExternal && link.type.hasSuffix("/customXml") {
            reserved.insert(OPCPackage.canonicalKey(OPCPackage.resolveTarget(link.target, relativeTo: mainPath)))
        }
        return reserved
    }

    /// Resolve targets before any reader follows them or the writer removes relationships for regeneration.
    /// Keep the relationship ID, since section references in the main part use it.
    static func separate(in package: inout OPCPackage, mainPath: String, limits: SecurityLimits) throws(OfficeError) {
        var links = package.relationships(for: mainPath)
        let main = OPCPackage.canonicalKey(OPCPackage.normalizePartPath(mainPath))
        var owners: [String: Self] = [:]
        let reserved = reservedPaths(in: package, mainPath: mainPath)
        // References without usable content can share the empty part of their own role.
        var replacements: [Self: String] = [:]
        for index in links.indices {
            guard let role = Self(links[index]) else { continue }
            let path = OPCPackage.resolveTarget(links[index].target, relativeTo: mainPath)
            let key = OPCPackage.canonicalKey(path)
            if owners[key] == role { continue }
            if !reserved.contains(key), !key.hasPrefix("/customxml/"), owners[key] == nil,
               try role.accepts(path, in: package, limits: limits) {
                owners[key] = role
                continue
            }
            if let known = replacements[role] {
                links[index].target = known
                continue
            }
            let fresh = role.unusedPath(in: package)
            let children = role == .header || role == .footer ? [SwiftOfficeCore.XMLElement("w:p")] : []
            let root = SwiftOfficeCore.XMLElement("w:" + role.rootName, [("xmlns:w", WordNamespaces.w)], elements: children)
            let part = role == .theme ? ThemePart.document(WordThemeMap().drawingTheme) : SwiftOfficeCore.XMLDocument(root: root)
            try package.setXMLPart(fresh, contentType: role.contentType, document: part)
            links[index].target = OPCPackage.relativeTarget(to: fresh, from: mainPath)
            replacements[role] = links[index].target
            owners[OPCPackage.canonicalKey(fresh)] = role
        }
        assert(links.allSatisfy { link in
            guard let role = Self(link) else { return true }
            let key = OPCPackage.canonicalKey(OPCPackage.resolveTarget(link.target, relativeTo: mainPath))
            return key != main && owners[key] == role
        })
        if !replacements.isEmpty { package.relationshipsByPart[mainPath] = links }
    }
}
