import Foundation

public struct OPCRelationship: Sendable, Hashable, Codable {
    public var id: String
    public var type: String
    public var target: String
    public var isExternal: Bool

    public init(id: String, type: String, target: String, isExternal: Bool = false) {
        self.id = id
        self.type = type
        self.target = target
        self.isExternal = isExternal
    }
}

public enum OPCNamespaces {
    public static let presentationML = "http://schemas.openxmlformats.org/presentationml/2006/main"
    public static let drawingML = "http://schemas.openxmlformats.org/drawingml/2006/main"
    public static let chartML = "http://schemas.openxmlformats.org/drawingml/2006/chart"
    public static let relationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    public static let packageRelationships = "http://schemas.openxmlformats.org/package/2006/relationships"
    public static let contentTypes = "http://schemas.openxmlformats.org/package/2006/content-types"
    public static let markupCompatibility = "http://schemas.openxmlformats.org/markup-compatibility/2006"
    public static let p14 = "http://schemas.microsoft.com/office/powerpoint/2010/main"
    public static let p15 = "http://schemas.microsoft.com/office/powerpoint/2012/main"
    public static let p159 = "http://schemas.microsoft.com/office/powerpoint/2015/09/main"
    public static let a14 = "http://schemas.microsoft.com/office/drawing/2010/main"
    public static let a16 = "http://schemas.microsoft.com/office/drawing/2014/main"
    public static let adec = "http://schemas.microsoft.com/office/drawing/2017/decorative"
    public static let coreProperties = "http://schemas.openxmlformats.org/package/2006/metadata/core-properties"
    public static let extendedProperties = "http://schemas.openxmlformats.org/officeDocument/2006/extended-properties"
    public static let dc = "http://purl.org/dc/elements/1.1/"
    public static let dcterms = "http://purl.org/dc/terms/"
    public static let xsi = "http://www.w3.org/2001/XMLSchema-instance"
}

public enum OPCRelationshipTypes {
    public static let officeDocument = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument"
    public static let coreProperties = "http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties"
    public static let extendedProperties = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties"
    public static let thumbnail = "http://schemas.openxmlformats.org/package/2006/relationships/metadata/thumbnail"
    public static let slideMaster = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster"
    public static let slideLayout = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout"
    public static let slide = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide"
    public static let notesMaster = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesMaster"
    public static let notesSlide = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesSlide"
    public static let theme = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme"
    public static let presProps = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/presProps"
    public static let viewProps = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/viewProps"
    public static let tableStyles = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/tableStyles"
    public static let image = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/image"
    public static let chart = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/chart"
    public static let package = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/package"
    public static let hyperlink = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink"
}

public enum OPCContentTypes {
    public static let presentation = "application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"
    public static let slideMaster = "application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"
    public static let slideLayout = "application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"
    public static let slide = "application/vnd.openxmlformats-officedocument.presentationml.slide+xml"
    public static let notesMaster = "application/vnd.openxmlformats-officedocument.presentationml.notesMaster+xml"
    public static let notesSlide = "application/vnd.openxmlformats-officedocument.presentationml.notesSlide+xml"
    public static let presProps = "application/vnd.openxmlformats-officedocument.presentationml.presProps+xml"
    public static let viewProps = "application/vnd.openxmlformats-officedocument.presentationml.viewProps+xml"
    public static let tableStyles = "application/vnd.openxmlformats-officedocument.presentationml.tableStyles+xml"
    public static let theme = "application/vnd.openxmlformats-officedocument.theme+xml"
    public static let chart = "application/vnd.openxmlformats-officedocument.drawingml.chart+xml"
    public static let coreProperties = "application/vnd.openxmlformats-package.core-properties+xml"
    public static let extendedProperties = "application/vnd.openxmlformats-officedocument.extended-properties+xml"
    public static let relationships = "application/vnd.openxmlformats-package.relationships+xml"
    public static let xlsx = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
}

public struct OPCPackage: Sendable, Equatable {
    private static let storedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "xlsx", "mp4", "m4a"
    ]

    public var parts: [String: Data]
    public var defaultContentTypes: [String: String]
    public var overrideContentTypes: [String: String]
    public var relationshipsByPart: [String: [OPCRelationship]]

    public init() {
        self.parts = [:]
        self.defaultContentTypes = [
            "rels": OPCContentTypes.relationships,
            "xml": "application/xml"
        ]
        self.overrideContentTypes = [:]
        self.relationshipsByPart = [:]
    }

    public init(data: Data, limits: SecurityLimits = .standard) throws(OfficeError) {
        let archive = try ZIPArchive(data: data, limits: limits)

        var parsedParts: [String: Data] = [:]
        var parsedDefaults: [String: String] = [:]
        var parsedOverrides: [String: String] = [:]
        var parsedRelationships: [String: [OPCRelationship]] = [:]
        var foundContentTypes = false

        for entry in archive.entries {
            let trimmedPath = ZIPArchive.stripLeadingSlashes(entry.path)
            if trimmedPath.hasSuffix("/") && entry.data.isEmpty {
                continue
            }

            if ZIPArchive.asciiEqualsIgnoreCase(trimmedPath, "[Content_Types].xml") {
                foundContentTypes = true
                let doc = try XMLTreeParser.parse(entry.data, partName: "[Content_Types].xml", limits: limits)
                guard doc.root.localName == "Types" else {
                    throw .malformedXML(part: "[Content_Types].xml", reason: "Expected root '<Types>' element")
                }
                for child in doc.root.elementChildren {
                    switch child.localName {
                    case "Default":
                        guard let ext = child.attribute(localName: "Extension"), !ext.isEmpty,
                              let mime = child.attribute(localName: "ContentType"), !mime.isEmpty else {
                            throw .malformedXML(part: "[Content_Types].xml", reason: "Malformed '<Default>' element")
                        }
                        parsedDefaults[ext.lowercased()] = mime

                    case "Override":
                        guard let partName = child.attribute(localName: "PartName"), !partName.isEmpty,
                              let mime = child.attribute(localName: "ContentType"), !mime.isEmpty else {
                            throw .malformedXML(part: "[Content_Types].xml", reason: "Malformed '<Override>' element")
                        }
                        parsedOverrides[Self.normalizePartPath(partName)] = mime

                    default:
                        break
                    }
                }
            } else if let sourcePart = Self.sourcePartForRelsEntryPath(trimmedPath) {
                let doc = try XMLTreeParser.parse(entry.data, partName: trimmedPath, limits: limits)
                guard doc.root.localName == "Relationships" else {
                    throw .malformedXML(part: trimmedPath, reason: "Expected root '<Relationships>' element")
                }
                var rels: [OPCRelationship] = []
                for child in doc.root.elementChildren where child.localName == "Relationship" {
                    guard let id = child.attribute(localName: "Id"), !id.isEmpty,
                          let type = child.attribute(localName: "Type"), !type.isEmpty,
                          let target = child.attribute(localName: "Target") else {
                        throw .malformedXML(part: trimmedPath, reason: "Malformed '<Relationship>' element")
                    }
                    let targetMode = child.attribute(localName: "TargetMode")
                    let isExternal = targetMode.map { ZIPArchive.asciiEqualsIgnoreCase($0, "External") } ?? false
                    rels.append(OPCRelationship(id: id, type: type, target: target, isExternal: isExternal))
                }
                parsedRelationships[sourcePart] = rels
            } else {
                parsedParts[Self.normalizePartPath(trimmedPath)] = entry.data
            }
        }

        guard foundContentTypes else {
            throw .missingRequiredPart("[Content_Types].xml")
        }

        self.parts = parsedParts
        self.defaultContentTypes = parsedDefaults
        self.overrideContentTypes = parsedOverrides
        self.relationshipsByPart = parsedRelationships
    }

    public static func normalizePartPath(_ path: String) -> String {
        if path.isEmpty || path == "/" {
            return "/"
        }
        let rawSegments = path.split { $0 == "/" || $0 == "\\" }
        var resolved: [Substring] = []
        resolved.reserveCapacity(rawSegments.count)

        for seg in rawSegments {
            if seg == "." || seg.isEmpty {
                continue
            } else if seg == ".." {
                if !resolved.isEmpty {
                    resolved.removeLast()
                }
            } else {
                resolved.append(seg)
            }
        }

        if resolved.isEmpty {
            return "/"
        }
        return "/" + resolved.joined(separator: "/")
    }

    public static func resolveTarget(_ target: String, relativeTo sourcePart: String) -> String {
        if target.hasPrefix("/") {
            return normalizePartPath(target)
        }
        let normSource = normalizePartPath(sourcePart)
        if normSource == "/" {
            return normalizePartPath("/" + target)
        }
        let sourceDir: String
        if let slash = normSource.lastIndex(of: "/"), slash != normSource.startIndex {
            sourceDir = String(normSource[..<slash])
        } else {
            sourceDir = ""
        }
        return normalizePartPath(sourceDir + "/" + target)
    }

    public static func relativeTarget(to destinationPart: String, from sourcePart: String) -> String {
        let normDest = normalizePartPath(destinationPart)
        if normDest == "/" {
            return "/"
        }
        let destSegments = normDest.split(separator: "/")
        let normSource = normalizePartPath(sourcePart)
        let sourceSegments: [Substring]
        if normSource == "/" {
            sourceSegments = []
        } else {
            let allSource = normSource.split(separator: "/")
            sourceSegments = allSource.count > 1 ? Array(allSource.dropLast()) : []
        }

        let maxCommon = min(sourceSegments.count, max(0, destSegments.count - 1))
        var common = 0
        while common < maxCommon && sourceSegments[common] == destSegments[common] {
            common += 1
        }

        var relative: [String] = []
        let upCount = sourceSegments.count - common
        if upCount > 0 {
            relative.append(contentsOf: repeatElement("..", count: upCount))
        }
        for i in common..<destSegments.count {
            relative.append(String(destSegments[i]))
        }
        return relative.joined(separator: "/")
    }

    public mutating func setXMLPart(
        _ path: String,
        contentType: String?,
        document: XMLDocument
    ) throws(OfficeError) {
        let norm = Self.normalizePartPath(path)
        parts[norm] = try XMLWriter.serialize(document)
        if let contentType {
            overrideContentTypes[norm] = contentType
        }
    }

    public mutating func setBinaryPart(
        _ path: String,
        contentType: String? = nil,
        defaultExtensionType: (ext: String, mime: String)? = nil,
        data: Data
    ) {
        let norm = Self.normalizePartPath(path)
        parts[norm] = data
        if let contentType {
            overrideContentTypes[norm] = contentType
        }
        if let defaultExtensionType {
            defaultContentTypes[defaultExtensionType.ext.lowercased()] = defaultExtensionType.mime
        }
    }

    public func xmlPart(
        _ path: String,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> XMLDocument? {
        guard let data = partData(path) else {
            return nil
        }
        let norm = Self.normalizePartPath(path)
        return try XMLTreeParser.parse(data, partName: norm, limits: limits)
    }

    public func partData(_ path: String) -> Data? {
        let norm = Self.normalizePartPath(path)
        if let exact = parts[norm] {
            return exact
        }
        for (key, value) in parts where ZIPArchive.asciiEqualsIgnoreCase(key, norm) {
            return value
        }
        return nil
    }

    @discardableResult
    public mutating func addRelationship(
        from sourcePart: String,
        type: String,
        target: String,
        isExternal: Bool = false,
        preferredId: String? = nil
    ) -> String {
        let normSource = Self.normalizePartPath(sourcePart)
        var list = relationshipsByPart[normSource] ?? []
        let usedIds = Set(list.map(\.id))

        let chosenId: String
        if let preferredId, !preferredId.isEmpty, !usedIds.contains(preferredId) {
            chosenId = preferredId
        } else {
            var n = 1
            while usedIds.contains("rId\(n)") {
                n += 1
            }
            chosenId = "rId\(n)"
        }

        list.append(OPCRelationship(id: chosenId, type: type, target: target, isExternal: isExternal))
        relationshipsByPart[normSource] = list
        return chosenId
    }

    public func relationships(for sourcePart: String) -> [OPCRelationship] {
        let normSource = Self.normalizePartPath(sourcePart)
        if let exact = relationshipsByPart[normSource] {
            return exact
        }
        for (key, value) in relationshipsByPart where ZIPArchive.asciiEqualsIgnoreCase(key, normSource) {
            return value
        }
        return []
    }

    public func serialize(
        deterministicTimestamps: Bool = true,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Data {
        var entries: [ZIPEntry] = []

        // 1. [Content_Types].xml first
        let contentTypesData = try Self.serializeContentTypes(
            defaults: defaultContentTypes,
            overrides: overrideContentTypes
        )
        entries.append(ZIPEntry(path: "[Content_Types].xml", data: contentTypesData, compress: true))

        // 2. _rels/.rels second
        let rootRels = relationshipsByPart["/"] ?? []
        let rootRelsData = try Self.serializeRelationships(rootRels)
        entries.append(ZIPEntry(path: "_rels/.rels", data: rootRelsData, compress: true))

        // 3. Remaining parts and non-empty .rels sorted deterministically by path
        var bodyEntries: [ZIPEntry] = []
        bodyEntries.reserveCapacity(parts.count + relationshipsByPart.count)

        for (rawPartPath, partData) in parts {
            let norm = Self.normalizePartPath(rawPartPath)
            guard norm != "/" else { continue }
            let zipPath = ZIPArchive.stripLeadingSlashes(norm)
            let compress = Self.shouldCompress(path: zipPath)
            bodyEntries.append(ZIPEntry(path: zipPath, data: partData, compress: compress))
        }

        for (rawSource, rels) in relationshipsByPart {
            let normSource = Self.normalizePartPath(rawSource)
            guard normSource != "/", !rels.isEmpty else { continue }
            let relsZipPath = Self.relsZipEntryPath(forSourcePart: normSource)
            let relsData = try Self.serializeRelationships(rels)
            bodyEntries.append(ZIPEntry(path: relsZipPath, data: relsData, compress: true))
        }

        bodyEntries.sort { $0.path < $1.path }
        entries.append(contentsOf: bodyEntries)

        let archive = ZIPArchive(entries: entries)
        return try archive.serialize(deterministicTimestamps: deterministicTimestamps, limits: limits)
    }

    private static func serializeContentTypes(
        defaults: [String: String],
        overrides: [String: String]
    ) throws(OfficeError) -> Data {
        var mergedDefaults = defaults
        if mergedDefaults["rels"] == nil {
            mergedDefaults["rels"] = OPCContentTypes.relationships
        }
        if mergedDefaults["xml"] == nil {
            mergedDefaults["xml"] = "application/xml"
        }

        var children: [XMLElement] = []
        children.reserveCapacity(mergedDefaults.count + overrides.count)

        for ext in mergedDefaults.keys.sorted() {
            if let mime = mergedDefaults[ext] {
                children.append(XMLElement("Default", [("Extension", ext), ("ContentType", mime)]))
            }
        }
        for partPath in overrides.keys.sorted() {
            if let mime = overrides[partPath] {
                let norm = normalizePartPath(partPath)
                children.append(XMLElement("Override", [("PartName", norm), ("ContentType", mime)]))
            }
        }

        let root = XMLElement(
            "Types",
            [("xmlns", OPCNamespaces.contentTypes)],
            elements: children
        )
        return try XMLWriter.serialize(XMLDocument(root: root, standalone: true))
    }

    private static func serializeRelationships(_ rels: [OPCRelationship]) throws(OfficeError) -> Data {
        let elements: [XMLElement] = rels.map { rel in
            var attrs: [(String, String)] = [
                ("Id", rel.id),
                ("Type", rel.type),
                ("Target", rel.target)
            ]
            if rel.isExternal {
                attrs.append(("TargetMode", "External"))
            }
            return XMLElement("Relationship", attrs)
        }

        let root = XMLElement(
            "Relationships",
            [("xmlns", OPCNamespaces.packageRelationships)],
            elements: elements
        )
        return try XMLWriter.serialize(XMLDocument(root: root, standalone: true))
    }

    private static func shouldCompress(path: String) -> Bool {
        guard let dot = path.lastIndex(of: ".") else {
            return true
        }
        let ext = path[path.index(after: dot)...].lowercased()
        return !storedExtensions.contains(ext)
    }

    private static func relsZipEntryPath(forSourcePart normSource: String) -> String {
        if normSource == "/" {
            return "_rels/.rels"
        }
        let trimmed = ZIPArchive.stripLeadingSlashes(normSource)
        if let slash = trimmed.lastIndex(of: "/") {
            let dir = trimmed[..<slash]
            let file = trimmed[trimmed.index(after: slash)...]
            return "\(dir)/_rels/\(file).rels"
        }
        return "_rels/\(trimmed).rels"
    }

    private static func sourcePartForRelsEntryPath(_ zipPath: String) -> String? {
        if ZIPArchive.asciiEqualsIgnoreCase(zipPath, "_rels/.rels") {
            return "/"
        }
        let segments = zipPath.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count >= 2 else { return nil }
        let parentDir = String(segments[segments.count - 2])
        let fileName = String(segments[segments.count - 1])
        guard ZIPArchive.asciiEqualsIgnoreCase(parentDir, "_rels"),
              fileName.count > 5,
              ZIPArchive.asciiEqualsIgnoreCase(String(fileName.suffix(5)), ".rels") else {
            return nil
        }
        let baseFile = String(fileName.dropLast(5))
        if segments.count == 2 {
            return normalizePartPath("/" + baseFile)
        }
        let dirPrefix = segments.dropLast(2).joined(separator: "/")
        return normalizePartPath("/" + dirPrefix + "/" + baseFile)
    }
}
