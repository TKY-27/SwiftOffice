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

public enum OPCNamespaces: Sendable {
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

public enum OPCRelationshipTypes: Sendable {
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

public enum OPCContentTypes: Sendable {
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

final class DecodedSliceCache: @unchecked Sendable {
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
    static let storedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp",
        "xlsx", "docx", "pptx", "zip",
        "mp4", "m4a", "mov", "avi", "wmv", "mp3", "wav",
        "woff", "woff2"
    ]

    struct PartRecord: Sendable, Equatable {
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

    var partRecords: [String: PartRecord]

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
                if foundContentTypes {
                    throw .invalidArchive("Duplicate '[Content_Types].xml' entry in OPC package")
                }
                foundContentTypes = true
                try Self.parseContentTypesEntry(
                    entry: entry,
                    limits: limits,
                    defaults: &parsedDefaults,
                    overrides: &parsedOverrides
                )
            } else if let sourcePart = Self.sourcePartForRelsEntryPath(trimmedPath) {
                if Self.existingCaseInsensitiveKey(for: sourcePart, in: parsedRelationships) != nil {
                    let msg = "Duplicate relationships part '\(trimmedPath)' for '\(sourcePart)' in OPC package"
                    throw .invalidArchive(msg)
                }
                parsedRelationships[sourcePart] = try Self.parseRelationshipsEntry(
                    entry: entry,
                    partName: trimmedPath,
                    limits: limits
                )
            } else {
                let norm = Self.normalizePartPath(Self.percentDecodePath(trimmedPath))
                guard norm != "/" else { continue }
                let canon = Self.canonicalKey(norm)
                if parsedRecords[canon] != nil {
                    throw .invalidArchive("Duplicate normalized part '\(norm)' in OPC package")
                }
                parsedRecords[canon] = PartRecord(originalPath: norm, payload: entry.payload)
            }
        }

        guard foundContentTypes else {
            throw .missingRequiredPart("[Content_Types].xml")
        }

        self.partRecords = parsedRecords
        self.defaultContentTypes = parsedDefaults
        self.overrideContentTypes = Self.alignOverridesToPartCasing(parsedOverrides, records: parsedRecords)
        self.relationshipsByPart = Self.alignRelationshipsToPartCasing(
            parsedRelationships,
            records: parsedRecords
        )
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
}

// MARK: - Part Access, Relationships & Path Normalization

extension OPCPackage {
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
        if hasURIScheme(target) || target.hasPrefix("//") || target.hasPrefix("\\\\") {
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
        if decodedTarget.hasPrefix("//") || decodedTarget.hasPrefix("\\\\") {
            return "/"
        }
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

    public static func resolveInternalTarget(
        of relationship: OPCRelationship,
        relativeTo sourcePart: String
    ) -> String? {
        guard !relationship.isExternal else { return nil }
        let resolved = resolveTarget(relationship.target, relativeTo: sourcePart)
        return resolved == "/" ? nil : resolved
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
        if norm != "/", let relKey = Self.existingCaseInsensitiveKey(for: norm, in: relationshipsByPart) {
            relationshipsByPart.removeValue(forKey: relKey)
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
}
