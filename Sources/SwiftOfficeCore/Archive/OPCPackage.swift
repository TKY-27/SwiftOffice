import Foundation

package struct OPCRelationship: Sendable, Hashable, Codable {
    package var id: String
    package var type: String
    package var target: String
    package var isExternal: Bool
    var extraAttributes: [XMLAttribute]?

    package init(id: String, type: String, target: String, isExternal: Bool = false) {
        self.id = id
        self.type = type
        self.target = target
        self.isExternal = isExternal
    }
}

package enum OPCNamespaces: Sendable {
    package static let presentationML = "http://schemas.openxmlformats.org/presentationml/2006/main"
    package static let drawingML = "http://schemas.openxmlformats.org/drawingml/2006/main"
    package static let chartML = "http://schemas.openxmlformats.org/drawingml/2006/chart"
    package static let relationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    package static let packageRelationships = "http://schemas.openxmlformats.org/package/2006/relationships"
    package static let contentTypes = "http://schemas.openxmlformats.org/package/2006/content-types"
    package static let markupCompatibility = "http://schemas.openxmlformats.org/markup-compatibility/2006"
    package static let p14 = "http://schemas.microsoft.com/office/powerpoint/2010/main"
    package static let p15 = "http://schemas.microsoft.com/office/powerpoint/2012/main"
    package static let p159 = "http://schemas.microsoft.com/office/powerpoint/2015/09/main"
    package static let a14 = "http://schemas.microsoft.com/office/drawing/2010/main"
    package static let a16 = "http://schemas.microsoft.com/office/drawing/2014/main"
    package static let adec = "http://schemas.microsoft.com/office/drawing/2017/decorative"
    package static let coreProperties = "http://schemas.openxmlformats.org/package/2006/metadata/core-properties"
    package static let extendedProperties = "http://schemas.openxmlformats.org/officeDocument/2006/extended-properties"
    package static let dc = "http://purl.org/dc/elements/1.1/"
    package static let dcterms = "http://purl.org/dc/terms/"
    package static let xsi = "http://www.w3.org/2001/XMLSchema-instance"
}

package enum OPCRelationshipTypes: Sendable {
    package static let officeDocument = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument"
    package static let coreProperties = "http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties"
    package static let extendedProperties = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties"
    package static let thumbnail = "http://schemas.openxmlformats.org/package/2006/relationships/metadata/thumbnail"
    package static let slideMaster = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster"
    package static let slideLayout = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout"
    package static let slide = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide"
    package static let notesMaster = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesMaster"
    package static let notesSlide = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesSlide"
    package static let theme = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme"
    package static let presProps = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/presProps"
    package static let viewProps = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/viewProps"
    package static let tableStyles = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/tableStyles"
    package static let image = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/image"
    package static let chart = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/chart"
    package static let package = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/package"
    package static let hyperlink = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink"
}

package enum OPCContentTypes: Sendable {
    package static let presentation = "application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"
    package static let slideMaster = "application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"
    package static let slideLayout = "application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"
    package static let slide = "application/vnd.openxmlformats-officedocument.presentationml.slide+xml"
    package static let notesMaster = "application/vnd.openxmlformats-officedocument.presentationml.notesMaster+xml"
    package static let notesSlide = "application/vnd.openxmlformats-officedocument.presentationml.notesSlide+xml"
    package static let presProps = "application/vnd.openxmlformats-officedocument.presentationml.presProps+xml"
    package static let viewProps = "application/vnd.openxmlformats-officedocument.presentationml.viewProps+xml"
    package static let tableStyles = "application/vnd.openxmlformats-officedocument.presentationml.tableStyles+xml"
    package static let theme = "application/vnd.openxmlformats-officedocument.theme+xml"
    package static let chart = "application/vnd.openxmlformats-officedocument.drawingml.chart+xml"
    package static let coreProperties = "application/vnd.openxmlformats-package.core-properties+xml"
    package static let extendedProperties = "application/vnd.openxmlformats-officedocument.extended-properties+xml"
    package static let relationships = "application/vnd.openxmlformats-package.relationships+xml"
    package static let xlsx = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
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

package struct OPCPackage: Sendable, Equatable {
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
                    throw .limitExceeded(
                        "Part '\(originalPath)' exceeds limit of \(limits.maxEntryUncompressedSize) bytes"
                    )
                }
                return bytes

            case .compressed(let slice):
                let maxEntry = limits?.maxEntryUncompressedSize ?? slice.uncompressedSize
                let maxRatio = limits?.maxCompressionRatio ?? slice.maxCompressionRatio
                if slice.uncompressedSize > maxEntry {
                    throw .limitExceeded(
                        "Part '\(originalPath)' size (\(slice.uncompressedSize) bytes) exceeds limit of \(maxEntry) bytes"
                    )
                }
                if slice.method == ZIPArchive.methodDeflate {
                    try ZIPArchive.validateEntryRatio(
                        compressed: slice.rawCompressed.count, uncompressed: slice.uncompressedSize, maxRatio: maxRatio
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
            guard let left = try? lhs.decodedData(limits: nil), let right = try? rhs.decodedData(limits: nil) else { return false }
            return left == right
        }
    }

    private struct RelIDState: Sendable {
        var used: Set<String>
        var nextNum: Int
    }

    var partRecords: [String: PartRecord]

    package var defaultContentTypes: [String: String]
    package var overrideContentTypes: PartDictionary<String>
    private var relationshipEntries: PartDictionary<[OPCRelationship]>
    private var relIDStateByKey: [String: RelIDState] = [:]

    package var relationshipsByPart: PartDictionary<[OPCRelationship]> {
        get { relationshipEntries }
        _modify {
            relIDStateByKey.removeAll(keepingCapacity: false)
            yield &relationshipEntries
        }
    }
    /// Set while a reader opens the file.
    package private(set) weak var meter: ReadMeter?

    package func decodedParts(limits: SecurityLimits = .standard) throws(OfficeError) -> [String: Data] {
        guard partRecords.count <= limits.maxEntryCount else { throw .limitExceeded("Too many OPC parts") }
        var result = [String: Data](minimumCapacity: partRecords.count)
        var remaining = limits.maxTotalUncompressedSize
        for record in partRecords.values {
            var partLimits = limits
            partLimits.maxEntryUncompressedSize = min(remaining, limits.maxEntryUncompressedSize)
            let bytes = try record.decodedData(limits: partLimits)
            remaining -= bytes.count
            result[record.originalPath] = bytes
        }
        return result
    }

    /// Materialized view of readable parts. Use `decodedParts(limits:)` to report decoding errors.
    /// Prefer `partData(_:)` / `hasPart(_:)` / `removePart(_:)` / `partPaths` to avoid eager decompression.
    package var parts: [String: Data] {
        get {
            var dict: [String: Data] = [:]
            dict.reserveCapacity(partRecords.count)
            for record in partRecords.values {
                dict[record.originalPath] = try? record.decodedData(limits: nil)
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
                if let existing = partRecords[canon], (try? existing.decodedData(limits: nil)) == newData {
                    updated[canon] = existing
                } else {
                    updated[canon] = PartRecord(originalPath: norm, payload: .uncompressed(newData))
                }
            }
            partRecords = updated
        }
    }

    package init() {
        self.partRecords = [:]
        self.defaultContentTypes = [
            "rels": OPCContentTypes.relationships,
            "xml": "application/xml"
        ]
        self.overrideContentTypes = [:]
        self.relationshipEntries = [:]
    }

    package init(data: Data, limits: SecurityLimits = .standard) throws(OfficeError) {
        try self.init(archive: ZIPArchive(data: data, limits: limits), limits: limits)
    }

    /// Reuses ZIP entries and their compressed slices. ZIP byte limits are checked when opening the archive.
    package init(archive: ZIPArchive, limits: SecurityLimits = .default) throws(OfficeError) {
        guard archive.entries.count <= limits.maxEntryCount else { throw .limitExceeded("Too many OPC entries") }
        var total = 0
        var parsedRecords: [String: PartRecord] = [:]
        parsedRecords.reserveCapacity(archive.entries.count)
        var parsedDefaults: [String: String] = [:]
        var parsedOverrides: PartDictionary<String> = [:]
        var parsedRelationships: PartDictionary<[OPCRelationship]> = [:]
        var foundContentTypes = false

        for entry in archive.entries {
            let size = entry.uncompressedSize
            let (next, overflow) = total.addingReportingOverflow(size)
            guard size >= 0, size <= limits.maxEntryUncompressedSize, !overflow, next <= limits.maxTotalUncompressedSize else {
                throw .limitExceeded("OPC entry or total size exceeds the configured limit")
            }
            total = next
            let trimmedPath = ZIPArchive.stripLeadingSlashes(entry.path)
            if (trimmedPath.hasSuffix("/") || trimmedPath.hasSuffix("\\")) && entry.uncompressedSize == 0 {
                continue
            }

            let norm = Self.normalizePartPath(Self.percentDecodePath(trimmedPath))
            if ZIPArchive.asciiEqualsIgnoreCase(norm, "/[Content_Types].xml") {
                if foundContentTypes {
                    throw .damaged("Duplicate '[Content_Types].xml' entry in OPC package")
                }
                foundContentTypes = true
                try Self.parseContentTypesEntry(
                    entry: entry,
                    limits: limits,
                    defaults: &parsedDefaults,
                    overrides: &parsedOverrides
                )
            } else if let sourcePart = Self.sourcePartForRelsEntryPath(norm) {
                if parsedRelationships[sourcePart] != nil {
                    let msg = "Duplicate relationships part '\(trimmedPath)' for '\(sourcePart)' in OPC package"
                    throw .damaged(msg)
                }
                parsedRelationships[sourcePart] = try Self.parseRelationshipsEntry(
                    entry: entry,
                    partName: trimmedPath,
                    limits: limits
                )
            } else {
                guard norm != "/" else { continue }
                let canon = Self.canonicalKey(norm)
                if parsedRecords[canon] != nil {
                    throw .damaged("Duplicate normalized part '\(norm)' in OPC package")
                }
                parsedRecords[canon] = PartRecord(originalPath: norm, payload: entry.payload)
            }
        }

        guard foundContentTypes else {
            throw .missingPart("[Content_Types].xml")
        }

        self.partRecords = parsedRecords
        self.defaultContentTypes = parsedDefaults
        self.overrideContentTypes = Self.alignToPartCasing(parsedOverrides, records: parsedRecords)
        self.relationshipEntries = Self.alignToPartCasing(parsedRelationships, records: parsedRecords)
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.partRecords == rhs.partRecords else { return false }
        func nonempty(_ package: Self) -> [String: [OPCRelationship]] {
            package.relationshipsByPart.byCanonicalKey.filter { !$0.value.isEmpty }
        }
        return Self.canonicalizedExtensions(lhs.defaultContentTypes) == Self.canonicalizedExtensions(rhs.defaultContentTypes)
            && lhs.overrideContentTypes.byCanonicalKey == rhs.overrideContentTypes.byCanonicalKey
            && nonempty(lhs) == nonempty(rhs)
    }
}

// MARK: - Part Access, Relationships and Path Normalization

extension OPCPackage {
    package static func normalizePartPath(_ path: String) -> String {
        if path.isEmpty || path == "/" || path == "\\" {
            return "/"
        }
        if isAlreadyNormalized(path) {
            return path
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

    private static func isAlreadyNormalized(_ path: String) -> Bool {
        var copy = path
        return copy.withUTF8 { buf in
            let count = buf.count
            guard count >= 2, buf[0] == 0x2F, buf[count - 1] != 0x2F else { return false }
            var i = 0
            while i < count {
                let b = buf[i]
                if b == 0x5C { return false } // '\'
                if b == 0x2F {
                    let next = i + 1
                    if next >= count || buf[next] == 0x2F { return false }
                    if buf[next] == 0x2E {
                        let afterDot = next + 1
                        if afterDot == count || buf[afterDot] == 0x2F { return false }
                        if buf[afterDot] == 0x2E && (afterDot + 1 == count || buf[afterDot + 1] == 0x2F) {
                            return false
                        }
                    }
                }
                i += 1
            }
            return true
        }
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

    package static func resolveTarget(_ target: String, relativeTo sourcePart: String) -> String {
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

    package static func resolveInternalTarget(
        of relationship: OPCRelationship,
        relativeTo sourcePart: String
    ) -> String? {
        guard !relationship.isExternal else { return nil }
        let resolved = resolveTarget(relationship.target, relativeTo: sourcePart)
        return resolved == "/" ? nil : resolved
    }

    package static func relativeTarget(to destinationPart: String, from sourcePart: String) -> String {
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

    package var partPaths: [String] {
        partRecords.values.map(\.originalPath)
    }

    package static func canonicalPartKey(_ path: String) -> String {
        canonicalKey(normalizePartPath(path))
    }

    package func hasPart(_ path: String) -> Bool {
        partRecords[Self.canonicalPartKey(path)] != nil
    }

    package mutating func removePart(_ path: String) {
        let norm = Self.normalizePartPath(path)
        let canon = Self.canonicalKey(norm)
        partRecords.removeValue(forKey: canon)
        overrideContentTypes.removeValue(forKey: norm)
        if norm != "/" {
            relationshipEntries.removeValue(forKey: norm)
            relIDStateByKey.removeValue(forKey: canon)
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
            overrideContentTypes[displayPath] = contentType
        }
    }

    package mutating func setXMLPart(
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
            overrideContentTypes[displayPath] = contentType
        }
    }

    package mutating func setBinaryPart(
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
            overrideContentTypes[displayPath] = contentType
        }
        if let defaultExtensionType {
            let cleanExt = Self.stripLeadingDots(defaultExtensionType.ext).lowercased()
            if !cleanExt.isEmpty {
                defaultContentTypes[cleanExt] = defaultExtensionType.mime
            }
        }
    }

    package func xmlPart(
        _ path: String,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> XMLDocument? {
        guard let data = try partData(path, limits: limits) else {
            return nil
        }
        let norm = Self.normalizePartPath(path)
        try meter?.countRead(of: Self.canonicalKey(norm), size: data.count)
        return try XMLTreeParser.parse(data, partName: norm, limits: limits)
    }

    /// Parses a part while streaming its `element` children of the `parent` path to `body`.
    package func xmlPart(
        _ path: String,
        limits: SecurityLimits,
        streaming element: String,
        in parent: [String],
        _ body: (XMLElement) throws(OfficeError) -> Void
    ) throws(OfficeError) -> XMLDocument? {
        guard let data = try partData(path, limits: limits) else { return nil }
        return try xmlPart(data: data, path: path, limits: limits, streaming: element, in: parent, body)
    }

    package func xmlPart(
        data: Data,
        path: String,
        limits: SecurityLimits,
        streaming element: String,
        in parent: [String],
        _ body: (XMLElement) throws(OfficeError) -> Void
    ) throws(OfficeError) -> XMLDocument {
        let norm = Self.normalizePartPath(path)
        try meter?.countRead(of: Self.canonicalKey(norm), size: data.count)
        return try XMLTreeParser.parse(
            data, partName: norm, limits: limits, streaming: element, in: parent, body
        )
    }

    package func metered(by meter: ReadMeter) -> OPCPackage {
        var package = self
        package.meter = meter
        return package
    }

    package func partData(_ path: String) -> Data? {
        let norm = Self.normalizePartPath(path)
        guard let record = partRecords[Self.canonicalKey(norm)] else {
            return nil
        }
        return try? record.decodedData(limits: nil)
    }

    package func partData(_ path: String, limits: SecurityLimits) throws(OfficeError) -> Data? {
        let norm = Self.normalizePartPath(path)
        guard let record = partRecords[Self.canonicalKey(norm)] else {
            return nil
        }
        return try record.decodedData(limits: limits)
    }

    @discardableResult
    package mutating func addRelationship(
        from sourcePart: String,
        type: String,
        target: String,
        isExternal: Bool = false,
        preferredId: String? = nil
    ) -> String {
        let normSource = Self.normalizePartPath(sourcePart)
        let canon = Self.canonicalKey(normSource)
        let key = partRecords[canon]?.originalPath ?? normSource

        // Remove state before mutating its Set so it stays uniquely referenced (no CoW copy).
        var state: RelIDState
        if let cached = relIDStateByKey.removeValue(forKey: canon) {
            state = cached
        } else {
            let list = relationshipEntries[key] ?? []
            var used = Set<String>(minimumCapacity: list.count + 4)
            for rel in list { used.insert(rel.id) }
            state = RelIDState(used: used, nextNum: 1)
        }
        let chosenId: String
        if let preferredId, !preferredId.isEmpty, !state.used.contains(preferredId) {
            chosenId = preferredId
        } else {
            var num = state.nextNum
            while state.used.contains("rId\(num)") {
                num += 1
            }
            chosenId = "rId\(num)"
            state.nextNum = num + 1
        }
        state.used.insert(chosenId)
        relIDStateByKey[canon] = state

        let relationship = OPCRelationship(id: chosenId, type: type, target: target, isExternal: isExternal)
        // Mutate in place via PartDictionary._modify without holding a separate reference to the array.
        if relationshipEntries[key]?.append(relationship) == nil { relationshipEntries[key] = [relationship] }
        return chosenId
    }

    package func relationships(for sourcePart: String) -> [OPCRelationship] {
        relationshipEntries[Self.normalizePartPath(sourcePart)] ?? []
    }
}
