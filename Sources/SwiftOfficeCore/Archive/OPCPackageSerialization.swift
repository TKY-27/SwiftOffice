import Foundation

// MARK: - Package Parsing, Serialization and URI Encoding Helpers

extension OPCPackage {
    package func serialize(
        isReproducible: Bool = true,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Data {
        try withASCIIPartNames().serializeParts(isReproducible: isReproducible, limits: limits)
    }

    private func serializeParts(isReproducible: Bool, limits: SecurityLimits) throws(OfficeError) -> Data {
        var entries: [ZIPEntry] = []

        // 1. [Content_Types].xml first
        let contentTypesData = try Self.serializeContentTypes(
            defaults: defaultContentTypes,
            overrides: overrideContentTypes,
            partRecords: partRecords
        )
        entries.append(ZIPEntry(path: "[Content_Types].xml", data: contentTypesData, compress: true))

        // 2. _rels/.rels second
        let rootRels = relationships(for: "/")
        let rootRelsData = try Self.serializeRelationships(rootRels, partName: "_rels/.rels")
        entries.append(ZIPEntry(path: "_rels/.rels", data: rootRelsData, compress: true))

        // 3. Remaining parts (raw passthrough when unmodified!) and non-empty .rels sorted by path
        var bodyEntries: [ZIPEntry] = []
        bodyEntries.reserveCapacity(partRecords.count + relationshipsByPart.count)

        for record in partRecords.values {
            let norm = Self.normalizePartPath(record.originalPath)
            guard norm != "/" else { continue }
            if let source = Self.sourcePartForRelsEntryPath(norm) {
                // Raw relationship parts are parsed on open, including those with no source part.
                guard source != "/", Self.sourcePartForRelsEntryPath(source) == nil,
                      ZIPArchive.asciiEqualsIgnoreCase(norm, "/" + Self.relsZipEntryPath(forSourcePart: source)),
                      relationshipsByPart[source] == nil, overrideContentTypes[norm] == OPCContentTypes.relationships else {
                    throw .damaged("A package part cannot occupy the relationships path '\(norm)'")
                }
            }
            let zipPath = ZIPArchive.stripLeadingSlashes(Self.percentEncodePartURI(norm))
            let compress: Bool
            switch record.payload {
            case .compressed(let slice):
                compress = slice.method == ZIPArchive.methodDeflate
            case .uncompressed:
                compress = Self.shouldCompress(path: zipPath)
            }
            bodyEntries.append(ZIPEntry(path: zipPath, payload: record.payload, compress: compress))
        }

        for (source, relationships) in relationshipsByPart where !relationships.isEmpty {
            let norm = Self.normalizePartPath(source)
            guard norm != "/" else { continue }
            let displayPath = partRecords[Self.canonicalKey(norm)]?.originalPath ?? norm
            let relsZipPath = Self.relsZipEntryPath(forSourcePart: Self.percentEncodePartURI(displayPath))
            let relsData = try Self.serializeRelationships(relationships, partName: relsZipPath)
            bodyEntries.append(ZIPEntry(path: relsZipPath, data: relsData, compress: true))
        }

        bodyEntries.sort { $0.path < $1.path }
        entries.append(contentsOf: bodyEntries)

        let archive = ZIPArchive(entries: entries)
        return try archive.serialize(isReproducible: isReproducible, limits: limits)
    }

    static func parseContentTypesEntry(
        entry: ZIPEntry,
        limits: SecurityLimits,
        defaults: inout [String: String],
        overrides: inout PartDictionary<String>
    ) throws(OfficeError) {
        let ctBytes = try entry.decodedData(limits: limits)
        let doc = try XMLTreeParser.parse(ctBytes, partName: "[Content_Types].xml", limits: limits)
        guard doc.root.localName == "Types" else {
            throw .damaged("Expected root '<Types>' element", part: "[Content_Types].xml")
        }
        for child in doc.root.elementChildren {
            switch child.localName {
            case "Default":
                guard let rawExt = child.attribute(localName: "Extension"),
                      let mime = child.attribute(localName: "ContentType"), !mime.isEmpty else {
                    throw .damaged("Malformed '<Default>' element", part: "[Content_Types].xml")
                }
                let cleanExt = stripLeadingDots(rawExt).lowercased()
                guard !cleanExt.isEmpty else {
                    throw .damaged("Malformed '<Default>' element", part: "[Content_Types].xml")
                }
                defaults[cleanExt] = mime

            case "Override":
                guard let partName = child.attribute(localName: "PartName"), !partName.isEmpty,
                      let mime = child.attribute(localName: "ContentType"), !mime.isEmpty else {
                    throw .damaged("Malformed '<Override>' element", part: "[Content_Types].xml")
                }
                overrides[normalizePartPath(percentDecodePath(partName))] = mime

            default:
                break
            }
        }
    }

    static func parseRelationshipsEntry(
        entry: ZIPEntry,
        partName: String,
        limits: SecurityLimits
    ) throws(OfficeError) -> [OPCRelationship] {
        let relBytes = try entry.decodedData(limits: limits)
        let doc = try XMLTreeParser.parse(relBytes, partName: partName, limits: limits)
        guard doc.root.localName == "Relationships" else {
            throw .damaged("Expected root '<Relationships>' element", part: partName)
        }
        var rels: [OPCRelationship] = []
        for child in doc.root.elementChildren where child.localName == "Relationship" {
            guard let id = child[attribute: "Id"], let type = child[attribute: "Type"],
                  let target = child[attribute: "Target"] else {
                throw .damaged("Malformed '<Relationship>' element", part: partName)
            }
            let mode = child[attribute: "TargetMode"] ?? ""
            var rel = OPCRelationship(id: id, type: type, target: target, isExternal: ZIPArchive.asciiEqualsIgnoreCase(mode, "External"))
            var extras = child.attributes.filter { !["Id", "Type", "Target", "TargetMode", "xmlns"].contains($0.name) }
            if !extras.isEmpty {
                // A prefixed extension attribute can inherit its namespace from the original root.
                let prefixes = Set(extras.compactMap(\.prefix))
                for decl in doc.root.attributes where decl.prefix == "xmlns" && prefixes.contains(decl.localName)
                    && child[attribute: decl.name] == nil {
                    extras.append(decl)
                }
                rel.extraAttributes = extras
            }
            rels.append(rel)
        }
        return try uniqueRelationships(rels, partName: partName)
    }

    private static func uniqueRelationships(
        _ relationships: [OPCRelationship], partName: String
    ) throws(OfficeError) -> [OPCRelationship] {
        var seen = [String: Int](minimumCapacity: relationships.count)
        var result: [OPCRelationship] = []
        result.reserveCapacity(relationships.count)
        for rel in relationships {
            guard !rel.id.isEmpty, !rel.type.isEmpty else {
                throw .damaged("Missing relationship ID or type", part: partName)
            }
            if let previous = seen[rel.id] {
                guard result[previous] == rel else {
                    throw .damaged("Conflicting relationships with ID '\(rel.id)'", part: partName)
                }
                continue
            }
            seen[rel.id] = result.count
            result.append(rel)
        }
        return result
    }

    static func alignToPartCasing<Value>(_ values: PartDictionary<Value>, records: [String: PartRecord]) -> PartDictionary<Value> {
        var aligned: PartDictionary<Value> = [:]
        for (path, value) in values { aligned[records[canonicalKey(path)]?.originalPath ?? path] = value }
        return aligned
    }

    package static func canonicalKey(_ normalizedPath: String) -> String {
        ZIPArchive.asciiLowercased(normalizedPath)
    }

    package static func stripLeadingDots(_ ext: String) -> String {
        var idx = ext.startIndex
        while idx < ext.endIndex && ext[idx] == "." {
            idx = ext.index(after: idx)
        }
        return idx == ext.startIndex ? ext : String(ext[idx...])
    }

    static func canonicalizedExtensions(_ types: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (ending, mime) in types { out[stripLeadingDots(ending).lowercased()] = mime }
        return out
    }

    private static func serializeContentTypes(
        defaults: [String: String],
        overrides: PartDictionary<String>,
        partRecords: [String: PartRecord]
    ) throws(OfficeError) -> Data {
        var mergedDefaults: [String: String] = [:]
        for (rawExt, mime) in defaults {
            let clean = stripLeadingDots(rawExt).lowercased()
            if !clean.isEmpty {
                mergedDefaults[clean] = mime
            }
        }
        if mergedDefaults["rels"] == nil {
            mergedDefaults["rels"] = OPCContentTypes.relationships
        }
        if mergedDefaults["xml"] == nil {
            mergedDefaults["xml"] = "application/xml"
        }

        var mergedOverrides: [String: (partName: String, mime: String)] = [:]
        for (rawPath, mime) in overrides {
            let norm = normalizePartPath(rawPath)
            let canon = canonicalKey(norm)
            // These parts are written anew, or not at all, and the default above names their type.
            if sourcePartForRelsEntryPath(norm) != nil { continue }
            let displayPath = partRecords[canon]?.originalPath ?? norm
            mergedOverrides[canon] = (displayPath, mime)
        }

        var children: [XMLElement] = []
        children.reserveCapacity(mergedDefaults.count + mergedOverrides.count)

        for ext in mergedDefaults.keys.sorted() {
            guard let mime = mergedDefaults[ext] else { continue }
            children.append(XMLElement("Default", [("Extension", ext), ("ContentType", mime)]))
        }
        for item in mergedOverrides.values.sorted(by: { $0.partName < $1.partName }) {
            let encodedPartName = percentEncodePartURI(item.partName)
            children.append(XMLElement("Override", [("PartName", encodedPartName), ("ContentType", item.mime)]))
        }

        let root = XMLElement(
            "Types",
            [("xmlns", OPCNamespaces.contentTypes)],
            elements: children
        )
        return try XMLWriter.serialize(XMLDocument(root: root, standalone: true))
    }

    private static func serializeRelationships(_ rels: [OPCRelationship], partName: String) throws(OfficeError) -> Data {
        let elements = try uniqueRelationships(rels, partName: partName).map { rel in
            var attrs: [(String, String)] = [
                ("Id", rel.id),
                ("Type", rel.type),
                ("Target", rel.target)
            ]
            if rel.isExternal {
                attrs.append(("TargetMode", "External"))
            }
            var element = XMLElement("Relationship", attrs)
            if let extra = rel.extraAttributes { element.attributes += extra }
            return element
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

    /// A decoded, normalized .rels path outside a relationship directory names an ordinary part.
    package static func sourcePartForRelsEntryPath(_ path: String) -> String? {
        guard ZIPArchive.asciiContainsLower(path, needle: ".rels", atEnd: true) else { return nil }
        let segments = path.split(separator: "/")
        guard segments.count >= 2, let name = segments.last,
              ZIPArchive.asciiEqualsIgnoreCase(String(segments[segments.count - 2]), "_rels") else { return nil }
        if name.count == 5 { return segments.count == 2 ? "/" : nil }
        let directory = segments.dropLast(2).joined(separator: "/")
        return normalizePartPath("/" + directory + "/" + String(name.dropLast(5)))
    }

    static func percentEncodePartURI(_ normalizedPartPath: String) -> String {
        if normalizedPartPath == "/" || normalizedPartPath.isEmpty {
            return "/"
        }
        let encodedSegments = normalizedPartPath.split(separator: "/").map { percentEncodeTargetSegment($0) }
        return "/" + encodedSegments.joined(separator: "/")
    }

    package static func percentDecodePath(_ raw: String) -> String {
        guard raw.utf8.contains(0x25) else { return raw }
        let bytes = Array(raw.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var idx = 0
        while idx < bytes.count {
            if bytes[idx] == 0x25, idx + 2 < bytes.count,
               let hi = hexVal(bytes[idx + 1]),
               let lo = hexVal(bytes[idx + 2]) {
                out.append((hi << 4) | lo)
                idx += 3
            } else {
                out.append(bytes[idx])
                idx += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func percentEncodeTargetSegment(_ segment: Substring) -> String {
        // Part names are ASCII URIs.
        let isPlain = { (byte: UInt8) in byte > 0x20 && byte < 0x7F && byte != 0x25 && byte != 0x23 && byte != 0x3F }
        guard !segment.utf8.allSatisfy(isPlain) else { return String(segment) }
        let digits = Array("0123456789ABCDEF".utf8)
        var out: [UInt8] = []
        for byte in segment.utf8 {
            out += isPlain(byte) ? [byte] : [0x25, digits[Int(byte >> 4)], digits[Int(byte & 15)]]
        }
        return String(decoding: out, as: UTF8.self)
    }

    @inline(__always)
    private static func hexVal(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }
}
