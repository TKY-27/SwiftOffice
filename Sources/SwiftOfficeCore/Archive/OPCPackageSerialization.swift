import Foundation

// MARK: - Package Parsing, Serialization & URI Encoding Helpers

extension OPCPackage {
    public func serialize(
        deterministicTimestamps: Bool = true,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Data {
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
        let rootRelsData = try Self.serializeRelationships(rootRels)
        entries.append(ZIPEntry(path: "_rels/.rels", data: rootRelsData, compress: true))

        // 3. Remaining parts (raw passthrough when unmodified!) and non-empty .rels sorted by path
        var bodyEntries: [ZIPEntry] = []
        bodyEntries.reserveCapacity(partRecords.count + relationshipsByPart.count)

        for record in partRecords.values {
            let norm = Self.normalizePartPath(record.originalPath)
            guard norm != "/" else { continue }
            let zipPath = Self.encodePercentEscapesForZIP(ZIPArchive.stripLeadingSlashes(norm))
            let compress: Bool
            switch record.payload {
            case .compressed(let slice):
                compress = slice.method == ZIPArchive.methodDeflate
            case .uncompressed:
                compress = Self.shouldCompress(path: zipPath)
            }
            bodyEntries.append(ZIPEntry(path: zipPath, payload: record.payload, compress: compress))
        }

        // Deduplicate relationshipsByPart case-insensitively, aligning to actual part display paths
        var mergedRelsByCanon: [String: (sourcePath: String, rels: [OPCRelationship])] = [:]
        for (rawSource, rels) in relationshipsByPart {
            let normSource = Self.normalizePartPath(rawSource)
            guard normSource != "/", !rels.isEmpty else { continue }
            let canon = Self.canonicalKey(normSource)
            let displaySource = partRecords[canon]?.originalPath ?? normSource
            mergedRelsByCanon[canon] = (displaySource, rels)
        }

        for item in mergedRelsByCanon.values {
            let relsZipPath = Self.encodePercentEscapesForZIP(
                Self.relsZipEntryPath(forSourcePart: item.sourcePath)
            )
            let relsData = try Self.serializeRelationships(item.rels)
            bodyEntries.append(ZIPEntry(path: relsZipPath, data: relsData, compress: true))
        }

        bodyEntries.sort { $0.path < $1.path }
        entries.append(contentsOf: bodyEntries)

        let archive = ZIPArchive(entries: entries)
        return try archive.serialize(deterministicTimestamps: deterministicTimestamps, limits: limits)
    }

    static func parseContentTypesEntry(
        entry: ZIPEntry,
        limits: SecurityLimits,
        defaults: inout [String: String],
        overrides: inout [String: String]
    ) throws(OfficeError) {
        let ctBytes = try entry.decodedData(limits: limits)
        let doc = try XMLTreeParser.parse(ctBytes, partName: "[Content_Types].xml", limits: limits)
        guard doc.root.localName == "Types" else {
            throw .malformedXML(part: "[Content_Types].xml", reason: "Expected root '<Types>' element")
        }
        for child in doc.root.elementChildren {
            switch child.localName {
            case "Default":
                guard let rawExt = child.attribute(localName: "Extension"),
                      let mime = child.attribute(localName: "ContentType"), !mime.isEmpty else {
                    throw .malformedXML(part: "[Content_Types].xml", reason: "Malformed '<Default>' element")
                }
                let cleanExt = stripLeadingDots(rawExt).lowercased()
                guard !cleanExt.isEmpty else {
                    throw .malformedXML(part: "[Content_Types].xml", reason: "Malformed '<Default>' element")
                }
                defaults[cleanExt] = mime

            case "Override":
                guard let partName = child.attribute(localName: "PartName"), !partName.isEmpty,
                      let mime = child.attribute(localName: "ContentType"), !mime.isEmpty else {
                    throw .malformedXML(part: "[Content_Types].xml", reason: "Malformed '<Override>' element")
                }
                let normPart = normalizePartPath(percentDecodePath(partName))
                if let existingKey = existingCaseInsensitiveKey(for: normPart, in: overrides),
                   existingKey != normPart {
                    overrides.removeValue(forKey: existingKey)
                }
                overrides[normPart] = mime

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
            throw .malformedXML(part: partName, reason: "Expected root '<Relationships>' element")
        }
        var rels: [OPCRelationship] = []
        for child in doc.root.elementChildren where child.localName == "Relationship" {
            guard let id = child.attribute(localName: "Id"), !id.isEmpty,
                  let type = child.attribute(localName: "Type"), !type.isEmpty,
                  let target = child.attribute(localName: "Target") else {
                throw .malformedXML(part: partName, reason: "Malformed '<Relationship>' element")
            }
            let targetMode = child.attribute(localName: "TargetMode")
            let isExternal = targetMode.map { ZIPArchive.asciiEqualsIgnoreCase($0, "External") } ?? false
            rels.append(OPCRelationship(id: id, type: type, target: target, isExternal: isExternal))
        }
        return rels
    }

    static func alignOverridesToPartCasing(
        _ overrides: [String: String],
        records: [String: PartRecord]
    ) -> [String: String] {
        var aligned: [String: String] = [:]
        aligned.reserveCapacity(overrides.count)
        for (partPath, mime) in overrides {
            let displayPath = records[canonicalKey(partPath)]?.originalPath ?? partPath
            aligned[displayPath] = mime
        }
        return aligned
    }

    static func alignRelationshipsToPartCasing(
        _ relationships: [String: [OPCRelationship]],
        records: [String: PartRecord]
    ) -> [String: [OPCRelationship]] {
        var aligned: [String: [OPCRelationship]] = [:]
        aligned.reserveCapacity(relationships.count)
        for (sourcePath, rels) in relationships {
            let displayPath = sourcePath == "/"
                ? "/"
                : (records[canonicalKey(sourcePath)]?.originalPath ?? sourcePath)
            aligned[displayPath] = rels
        }
        return aligned
    }

    package static func canonicalKey(_ normalizedPath: String) -> String {
        ZIPArchive.asciiLowercased(normalizedPath)
    }

    package static func existingCaseInsensitiveKey<V>(for norm: String, in dict: [String: V]) -> String? {
        if dict[norm] != nil {
            return norm
        }
        for key in dict.keys where ZIPArchive.asciiEqualsIgnoreCase(key, norm) {
            return key
        }
        return nil
    }

    mutating func setOverrideContentType(_ mime: String, for normPath: String) {
        if let existingKey = Self.existingCaseInsensitiveKey(for: normPath, in: overrideContentTypes),
           existingKey != normPath {
            overrideContentTypes.removeValue(forKey: existingKey)
        }
        overrideContentTypes[normPath] = mime
    }

    package static func stripLeadingDots(_ ext: String) -> String {
        var idx = ext.startIndex
        while idx < ext.endIndex && ext[idx] == "." {
            idx = ext.index(after: idx)
        }
        return idx == ext.startIndex ? ext : String(ext[idx...])
    }

    static func canonicalizedDict(_ dict: [String: String], stripDots: Bool) -> [String: String] {
        var out: [String: String] = [:]
        out.reserveCapacity(dict.count)
        for (rawKey, val) in dict {
            let key = stripDots
                ? stripLeadingDots(rawKey).lowercased()
                : canonicalKey(normalizePartPath(rawKey))
            out[key] = val
        }
        return out
    }

    static func canonicalizedRels(_ dict: [String: [OPCRelationship]]) -> [String: [OPCRelationship]] {
        var out: [String: [OPCRelationship]] = [:]
        out.reserveCapacity(dict.count)
        for (rawKey, val) in dict where !val.isEmpty {
            let key = canonicalKey(normalizePartPath(rawKey))
            out[key] = val
        }
        return out
    }

    private static func serializeContentTypes(
        defaults: [String: String],
        overrides: [String: String],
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

    static func sourcePartForRelsEntryPath(_ zipPath: String) -> String? {
        let segments = zipPath.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }
        if segments.count == 2
            && ZIPArchive.asciiEqualsIgnoreCase(String(segments[0]), "_rels")
            && ZIPArchive.asciiEqualsIgnoreCase(String(segments[1]), ".rels") {
            return "/"
        }
        guard segments.count >= 2 else { return nil }
        let parentDir = String(segments[segments.count - 2])
        let fileName = String(segments[segments.count - 1])
        guard ZIPArchive.asciiEqualsIgnoreCase(parentDir, "_rels"),
              fileName.count > 5,
              ZIPArchive.asciiEqualsIgnoreCase(String(fileName.suffix(5)), ".rels") else {
            return nil
        }
        let baseFile = percentDecodePath(String(fileName.dropLast(5)))
        if segments.count == 2 {
            return normalizePartPath("/" + baseFile)
        }
        let dirPrefix = percentDecodePath(segments.dropLast(2).joined(separator: "/"))
        return normalizePartPath("/" + dirPrefix + "/" + baseFile)
    }

    static func percentEncodePartURI(_ normalizedPartPath: String) -> String {
        if normalizedPartPath == "/" || normalizedPartPath.isEmpty {
            return "/"
        }
        let encodedSegments = normalizedPartPath.split(separator: "/").map { percentEncodeTargetSegment($0) }
        return "/" + encodedSegments.joined(separator: "/")
    }

    static func encodePercentEscapesForZIP(_ rawZipPath: String) -> String {
        guard rawZipPath.utf8.contains(0x25) else { return rawZipPath }
        let bytes = Array(rawZipPath.utf8)
        var needsEscape = false
        var idx = 0
        while idx < bytes.count {
            if bytes[idx] == 0x25, idx + 2 < bytes.count,
               hexVal(bytes[idx + 1]) != nil,
               hexVal(bytes[idx + 2]) != nil {
                needsEscape = true
                break
            }
            idx += 1
        }
        guard needsEscape else { return rawZipPath }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count + 4)
        idx = 0
        while idx < bytes.count {
            if bytes[idx] == 0x25, idx + 2 < bytes.count,
               hexVal(bytes[idx + 1]) != nil,
               hexVal(bytes[idx + 2]) != nil {
                out.append(contentsOf: [0x25, 0x32, 0x35])
            } else {
                out.append(bytes[idx])
            }
            idx += 1
        }
        return String(decoding: out, as: UTF8.self)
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
        var needsEncoding = false
        for byte in segment.utf8 where byte == 0x20 || byte == 0x25 || byte == 0x23 || byte == 0x3F {
            needsEncoding = true
            break
        }
        if !needsEncoding {
            return String(segment)
        }
        var out: [UInt8] = []
        out.reserveCapacity(segment.utf8.count + 6)
        for byte in segment.utf8 {
            switch byte {
            case 0x20: out.append(contentsOf: [0x25, 0x32, 0x30]) // %20
            case 0x25: out.append(contentsOf: [0x25, 0x32, 0x35]) // %25
            case 0x23: out.append(contentsOf: [0x25, 0x32, 0x33]) // %23
            case 0x3F: out.append(contentsOf: [0x25, 0x33, 0x46]) // %3F
            default:
                out.append(byte)
            }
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
