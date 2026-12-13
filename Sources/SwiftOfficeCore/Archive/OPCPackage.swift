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

private final class DecodedSliceCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cached: Data?

    func get() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    func set(_ data: Data) {
        lock.lock()
        cached = data
        lock.unlock()
    }
}

public struct OPCPackage: Sendable, Equatable {
    private static let storedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp",
        "xlsx", "docx", "pptx", "zip",
        "mp4", "m4a", "mov", "avi", "wmv", "mp3", "wav",
        "woff", "woff2"
    ]

    private struct PartRecord: Sendable, Equatable {
        var originalPath: String
        var payload: ZIPEntryPayload
        var cache: DecodedSliceCache?

        init(originalPath: String, payload: ZIPEntryPayload) {
            self.originalPath = originalPath
            self.payload = payload
            switch payload {
            case .uncompressed:
                self.cache = nil
            case .compressed:
                self.cache = DecodedSliceCache()
            }
        }

        func decodedData(limits: SecurityLimits?) throws(OfficeError) -> Data {
            switch payload {
            case .uncompressed(let bytes):
                if let limits, bytes.count > limits.maxEntryUncompressedSize {
                    throw .securityLimitExceeded(
                        "Part '\(originalPath)' exceeds limit of \(limits.maxEntryUncompressedSize) bytes"
                    )
                }
                return bytes

            case .compressed(let slice):
                let maxEntry = limits?.maxEntryUncompressedSize ?? slice.uncompressedSize
                let maxRatio = limits?.maxCompressionRatio ?? slice.maxCompressionRatio
                if slice.uncompressedSize > maxEntry {
                    throw .securityLimitExceeded(
                        "Part '\(originalPath)' size (\(slice.uncompressedSize) bytes) exceeds limit of \(maxEntry) bytes"
                    )
                }
                if let cached = cache?.get() {
                    return cached
                }
                var effectiveLimits = limits ?? .standard
                effectiveLimits.maxEntryUncompressedSize = maxEntry
                effectiveLimits.maxCompressionRatio = maxRatio
                let entry = ZIPEntry(
                    path: originalPath,
                    payload: .compressed(slice),
                    compress: slice.method == ZIPArchive.methodDeflate
                )
                let decoded = try entry.decodedData(limits: effectiveLimits)
                cache?.set(decoded)
                return decoded
            }
        }

        func decodedOrEmpty() -> Data {
            (try? decodedData(limits: nil)) ?? Data()
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            if case .compressed(let a) = lhs.payload,
               case .compressed(let b) = rhs.payload {
                if a.uncompressedSize != b.uncompressedSize || a.crc32 != b.crc32 {
                    return false
                }
                if a.method == b.method && a.rawCompressed == b.rawCompressed {
                    return true
                }
            }
            return lhs.decodedOrEmpty() == rhs.decodedOrEmpty()
        }
    }

    private var partRecords: [String: PartRecord]

    public var defaultContentTypes: [String: String]
    public var overrideContentTypes: [String: String]
    public var relationshipsByPart: [String: [OPCRelationship]]

    /// Materialized view of all package parts.
    /// Prefer `partData(_:)` / `hasPart(_:)` / `removePart(_:)` / `partPaths` to avoid eager decompression.
    public var parts: [String: Data] {
        get {
            var dict: [String: Data] = [:]
            dict.reserveCapacity(partRecords.count)
            for record in partRecords.values {
                dict[record.originalPath] = record.decodedOrEmpty()
            }
            return dict
        }
        set {
            var updated: [String: PartRecord] = [:]
            updated.reserveCapacity(newValue.count)
            for (rawKey, newData) in newValue {
                let norm = Self.normalizePartPath(rawKey)
                guard norm != "/" else { continue }
                let canon = Self.canonicalKey(norm)
                if let existing = partRecords[canon], existing.decodedOrEmpty() == newData {
                    updated[canon] = existing
                } else {
                    updated[canon] = PartRecord(originalPath: norm, payload: .uncompressed(newData))
                }
            }
            partRecords = updated
        }
    }

    public init() {
        self.partRecords = [:]
        self.defaultContentTypes = [
            "rels": OPCContentTypes.relationships,
            "xml": "application/xml"
        ]
        self.overrideContentTypes = [:]
        self.relationshipsByPart = [:]
    }

    public init(data: Data, limits: SecurityLimits = .standard) throws(OfficeError) {
        let archive = try ZIPArchive(data: data, limits: limits)

        var parsedRecords: [String: PartRecord] = [:]
        parsedRecords.reserveCapacity(archive.entries.count)
        var parsedDefaults: [String: String] = [:]
        var parsedOverrides: [String: String] = [:]
        var parsedRelationships: [String: [OPCRelationship]] = [:]
        var foundContentTypes = false

        for entry in archive.entries {
            let trimmedPath = ZIPArchive.stripLeadingSlashes(entry.path)
            if (trimmedPath.hasSuffix("/") || trimmedPath.hasSuffix("\\")) && entry.uncompressedSize == 0 {
                continue
            }

            if ZIPArchive.asciiEqualsIgnoreCase(trimmedPath, "[Content_Types].xml") {
                foundContentTypes = true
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
                        let cleanExt = Self.stripLeadingDots(rawExt).lowercased()
                        guard !cleanExt.isEmpty else {
                            throw .malformedXML(part: "[Content_Types].xml", reason: "Malformed '<Default>' element")
                        }
                        parsedDefaults[cleanExt] = mime

                    case "Override":
                        guard let partName = child.attribute(localName: "PartName"), !partName.isEmpty,
                              let mime = child.attribute(localName: "ContentType"), !mime.isEmpty else {
                            throw .malformedXML(part: "[Content_Types].xml", reason: "Malformed '<Override>' element")
                        }
                        let normPart = Self.normalizePartPath(Self.percentDecodePath(partName))
                        if let existingKey = Self.existingCaseInsensitiveKey(for: normPart, in: parsedOverrides),
                           existingKey != normPart {
                            parsedOverrides.removeValue(forKey: existingKey)
                        }
                        parsedOverrides[normPart] = mime

                    default:
                        break
                    }
                }
            } else if let sourcePart = Self.sourcePartForRelsEntryPath(trimmedPath) {
                let relBytes = try entry.decodedData(limits: limits)
                let doc = try XMLTreeParser.parse(relBytes, partName: trimmedPath, limits: limits)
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
                if let existingKey = Self.existingCaseInsensitiveKey(for: sourcePart, in: parsedRelationships),
                   existingKey != sourcePart {
                    parsedRelationships.removeValue(forKey: existingKey)
                }
                parsedRelationships[sourcePart] = rels
            } else {
                let norm = Self.normalizePartPath(trimmedPath)
                guard norm != "/" else { continue }
                let canon = Self.canonicalKey(norm)
                parsedRecords[canon] = PartRecord(originalPath: norm, payload: entry.payload)
            }
        }

        guard foundContentTypes else {
            throw .missingRequiredPart("[Content_Types].xml")
        }

        // Align override and relationship keys to actual part casing when present
        var alignedOverrides: [String: String] = [:]
        alignedOverrides.reserveCapacity(parsedOverrides.count)
        for (partPath, mime) in parsedOverrides {
            let displayPath = parsedRecords[Self.canonicalKey(partPath)]?.originalPath ?? partPath
            alignedOverrides[displayPath] = mime
        }

        var alignedRels: [String: [OPCRelationship]] = [:]
        alignedRels.reserveCapacity(parsedRelationships.count)
        for (sourcePath, rels) in parsedRelationships {
            let displayPath = sourcePath == "/"
                ? "/"
                : (parsedRecords[Self.canonicalKey(sourcePath)]?.originalPath ?? sourcePath)
            alignedRels[displayPath] = rels
        }

        self.partRecords = parsedRecords
        self.defaultContentTypes = parsedDefaults
        self.overrideContentTypes = alignedOverrides
        self.relationshipsByPart = alignedRels
    }

    // MARK: - Path & URI Normalization

    public static func normalizePartPath(_ path: String) -> String {
        if path.isEmpty || path == "/" || path == "\\" {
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

    package static func hasURIScheme(_ target: String) -> Bool {
        let utf8 = target.utf8
        guard let first = utf8.first,
              (first >= 0x41 && first <= 0x5A) || (first >= 0x61 && first <= 0x7A) else {
            return false
        }
        var idx = utf8.index(after: utf8.startIndex)
        while idx != utf8.endIndex {
            let byte = utf8[idx]
            if byte == 0x3A { // ':'
                return true
            }
            let valid = (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
                || (byte >= 0x30 && byte <= 0x39)
                || byte == 0x2B || byte == 0x2D || byte == 0x2E
            if !valid {
                return false
            }
            utf8.formIndex(after: &idx)
        }
        return false
    }

    public static func resolveTarget(_ target: String, relativeTo sourcePart: String) -> String {
        if hasURIScheme(target) {
            return "/"
        }

        let withoutFragment: String
        if let hash = target.firstIndex(of: "#") {
            withoutFragment = String(target[..<hash])
        } else {
            withoutFragment = target
        }

        if withoutFragment.isEmpty {
            return normalizePartPath(sourcePart)
        }

        let decodedTarget = percentDecodePath(withoutFragment)
        if decodedTarget.hasPrefix("/") || decodedTarget.hasPrefix("\\") {
            return normalizePartPath(decodedTarget)
        }

        let normSource = normalizePartPath(sourcePart)
        if normSource == "/" {
            return normalizePartPath("/" + decodedTarget)
        }
        let sourceDir: String
        if let slash = normSource.lastIndex(of: "/"), slash != normSource.startIndex {
            sourceDir = String(normSource[..<slash])
        } else {
            sourceDir = ""
        }
        return normalizePartPath(sourceDir + "/" + decodedTarget)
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
        while common < maxCommon
            && ZIPArchive.asciiEqualsIgnoreCase(String(sourceSegments[common]), String(destSegments[common])) {
            common += 1
        }

        var relative: [String] = []
        let upCount = sourceSegments.count - common
        if upCount > 0 {
            relative.append(contentsOf: repeatElement("..", count: upCount))
        }
        for idx in common..<destSegments.count {
            relative.append(percentEncodeTargetSegment(destSegments[idx]))
        }
        return relative.joined(separator: "/")
    }

    // MARK: - Part Access & Mutation

    public var partPaths: [String] {
        partRecords.values.map(\.originalPath)
    }

    public func hasPart(_ path: String) -> Bool {
        let norm = Self.normalizePartPath(path)
        return partRecords[Self.canonicalKey(norm)] != nil
    }

    public mutating func removePart(_ path: String) {
        let norm = Self.normalizePartPath(path)
        partRecords.removeValue(forKey: Self.canonicalKey(norm))
        if let overrideKey = Self.existingCaseInsensitiveKey(for: norm, in: overrideContentTypes) {
            overrideContentTypes.removeValue(forKey: overrideKey)
        }
    }

    package func entryPayload(for path: String) -> ZIPEntryPayload? {
        let norm = Self.normalizePartPath(path)
        return partRecords[Self.canonicalKey(norm)]?.payload
    }

    package mutating func setEntryPayload(
        _ payload: ZIPEntryPayload,
        for path: String,
        contentType: String? = nil
    ) {
        let norm = Self.normalizePartPath(path)
        guard norm != "/" else { return }
        let canon = Self.canonicalKey(norm)
        let displayPath = partRecords[canon]?.originalPath ?? norm
        partRecords[canon] = PartRecord(originalPath: displayPath, payload: payload)
        if let contentType {
            setOverrideContentType(contentType, for: displayPath)
        }
    }

    public mutating func setXMLPart(
        _ path: String,
        contentType: String?,
        document: XMLDocument
    ) throws(OfficeError) {
        let norm = Self.normalizePartPath(path)
        guard norm != "/" else { return }
        let serialized = try XMLWriter.serialize(document)
        let canon = Self.canonicalKey(norm)
        let displayPath = partRecords[canon]?.originalPath ?? norm
        partRecords[canon] = PartRecord(originalPath: displayPath, payload: .uncompressed(serialized))
        if let contentType {
            setOverrideContentType(contentType, for: displayPath)
        }
    }

    public mutating func setBinaryPart(
        _ path: String,
        contentType: String? = nil,
        defaultExtensionType: (ext: String, mime: String)? = nil,
        data: Data
    ) {
        let norm = Self.normalizePartPath(path)
        guard norm != "/" else { return }
        let canon = Self.canonicalKey(norm)
        let displayPath = partRecords[canon]?.originalPath ?? norm
        partRecords[canon] = PartRecord(originalPath: displayPath, payload: .uncompressed(data))
        if let contentType {
            setOverrideContentType(contentType, for: displayPath)
        }
        if let defaultExtensionType {
            let cleanExt = Self.stripLeadingDots(defaultExtensionType.ext).lowercased()
            if !cleanExt.isEmpty {
                defaultContentTypes[cleanExt] = defaultExtensionType.mime
            }
        }
    }

    public func xmlPart(
        _ path: String,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> XMLDocument? {
        guard let data = try partData(path, limits: limits) else {
            return nil
        }
        let norm = Self.normalizePartPath(path)
        return try XMLTreeParser.parse(data, partName: norm, limits: limits)
    }

    public func partData(_ path: String) -> Data? {
        let norm = Self.normalizePartPath(path)
        guard let record = partRecords[Self.canonicalKey(norm)] else {
            return nil
        }
        return try? record.decodedData(limits: nil)
    }

    public func partData(_ path: String, limits: SecurityLimits) throws(OfficeError) -> Data? {
        let norm = Self.normalizePartPath(path)
        guard let record = partRecords[Self.canonicalKey(norm)] else {
            return nil
        }
        return try record.decodedData(limits: limits)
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
        let key: String
        if let existingKey = Self.existingCaseInsensitiveKey(for: normSource, in: relationshipsByPart) {
            key = existingKey
        } else if normSource != "/", let partPath = partRecords[Self.canonicalKey(normSource)]?.originalPath {
            key = partPath
        } else {
            key = normSource
        }

        var list = relationshipsByPart[key] ?? []
        let usedIds = Set(list.map(\.id))

        let chosenId: String
        if let preferredId, !preferredId.isEmpty, !usedIds.contains(preferredId) {
            chosenId = preferredId
        } else {
            var num = 1
            while usedIds.contains("rId\(num)") {
                num += 1
            }
            chosenId = "rId\(num)"
        }

        list.append(OPCRelationship(id: chosenId, type: type, target: target, isExternal: isExternal))
        relationshipsByPart[key] = list
        return chosenId
    }

    public func relationships(for sourcePart: String) -> [OPCRelationship] {
        let normSource = Self.normalizePartPath(sourcePart)
        if let exact = relationshipsByPart[normSource] {
            return exact
        }
        if let key = Self.existingCaseInsensitiveKey(for: normSource, in: relationshipsByPart) {
            return relationshipsByPart[key] ?? []
        }
        return []
    }

    // MARK: - Serialization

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
            let zipPath = ZIPArchive.stripLeadingSlashes(norm)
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
            let relsZipPath = Self.relsZipEntryPath(forSourcePart: item.sourcePath)
            let relsData = try Self.serializeRelationships(item.rels)
            bodyEntries.append(ZIPEntry(path: relsZipPath, data: relsData, compress: true))
        }

        bodyEntries.sort { $0.path < $1.path }
        entries.append(contentsOf: bodyEntries)

        let archive = ZIPArchive(entries: entries)
        return try archive.serialize(deterministicTimestamps: deterministicTimestamps, limits: limits)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.partRecords == rhs.partRecords else { return false }
        return Self.canonicalizedDict(lhs.defaultContentTypes, stripDots: true)
            == Self.canonicalizedDict(rhs.defaultContentTypes, stripDots: true)
            && Self.canonicalizedDict(lhs.overrideContentTypes, stripDots: false)
            == Self.canonicalizedDict(rhs.overrideContentTypes, stripDots: false)
            && Self.canonicalizedRels(lhs.relationshipsByPart)
            == Self.canonicalizedRels(rhs.relationshipsByPart)
    }

    // MARK: - Internal Helpers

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

    private mutating func setOverrideContentType(_ mime: String, for normPath: String) {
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

    private static func canonicalizedDict(_ dict: [String: String], stripDots: Bool) -> [String: String] {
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

    private static func canonicalizedRels(_ dict: [String: [OPCRelationship]]) -> [String: [OPCRelationship]] {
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
            children.append(XMLElement("Override", [("PartName", item.partName), ("ContentType", item.mime)]))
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
        let baseFile = String(fileName.dropLast(5))
        if segments.count == 2 {
            return normalizePartPath("/" + baseFile)
        }
        let dirPrefix = segments.dropLast(2).joined(separator: "/")
        return normalizePartPath("/" + dirPrefix + "/" + baseFile)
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

    private static func percentEncodeTargetSegment(_ segment: Substring) -> String {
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
