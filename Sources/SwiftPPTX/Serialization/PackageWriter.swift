import SwiftOfficeRender
import SwiftOfficeCore
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public struct WriteOptions: Sendable, Hashable {
    public var validateBeforeWrite: Bool
    public var normalizeImages: Bool
    public var deterministicTimestamps: Bool
    public var generatorName: String
    public var limits: SecurityLimits

    public init(
        validateBeforeWrite: Bool = false,
        normalizeImages: Bool = true,
        deterministicTimestamps: Bool = true,
        generatorName: String = "SwiftOffice",
        limits: SecurityLimits = .standard
    ) {
        self.validateBeforeWrite = validateBeforeWrite
        self.normalizeImages = normalizeImages
        self.deterministicTimestamps = deterministicTimestamps
        self.generatorName = generatorName
        self.limits = limits
    }
}

extension Presentation {
    public func data(options: WriteOptions = WriteOptions()) throws(OfficeError) -> Data {
        if options.validateBeforeWrite {
            let report = validate(limits: options.limits)
            if report.hasErrors {
                throw .validationFailed(report)
            }
        }
        var serializer = PackageSerializer(presentation: self, options: options)
        return try serializer.serialize()
    }

    public func write(to url: URL, options: WriteOptions = WriteOptions()) throws(OfficeError) {
        guard url.isFileURL else {
            throw .ioError("Destination URL must be a file URL: \(url.absoluteString)")
        }
        let destinationURL = url.standardizedFileURL
        let parentDirectory = destinationURL.deletingLastPathComponent()

        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: parentDirectory.path, isDirectory: &isDirectory)
        guard exists, isDirectory.boolValue else {
            throw .ioError("Parent directory does not exist: \(parentDirectory.path)")
        }

        let archiveData = try data(options: options)
        try AtomicFileWriter.write(archiveData, to: destinationURL, in: parentDirectory)
    }
}

// MARK: - Atomic POSIX File Writer

private enum AtomicFileWriter {
    static func write(_ data: Data, to destinationURL: URL, in parentDirectory: URL) throws(OfficeError) {
        let tempFileName = ".\(destinationURL.lastPathComponent).\(UUID().uuidString.lowercased()).tmp"
        let tempURL = parentDirectory.appendingPathComponent(tempFileName)
        let tempPath = tempURL.path
        let destinationPath = destinationURL.path

        let fd = tempPath.withCString { cPath in
            open(cPath, O_WRONLY | O_CREAT | O_EXCL, mode_t(0o644))
        }
        guard fd >= 0 else {
            let err = errno
            throw .ioError("Failed to create temporary file at \(tempPath): \(DarwinOrLibc.describeErrno(err))")
        }

        var isClosed = false
        func cleanupOnFailure() {
            if !isClosed {
                _ = close(fd)
                isClosed = true
            }
            _ = tempPath.withCString { unlink($0) }
        }

        do throws(OfficeError) {
            try data.withTypedUnsafeBytes { rawBuffer throws(OfficeError) in
                guard let baseAddress = rawBuffer.baseAddress else { return }
                var totalWritten = 0
                let totalCount = rawBuffer.count
                while totalWritten < totalCount {
                    let remaining = totalCount - totalWritten
                    let written = DarwinOrLibc.writeBytes(fd: fd, buffer: baseAddress.advanced(by: totalWritten), count: remaining)
                    if written < 0 {
                        let err = errno
                        if err == EINTR { continue }
                        throw .ioError("Failed writing data to \(tempPath): \(DarwinOrLibc.describeErrno(err))")
                    }
                    totalWritten += written
                }
            }

            if fsync(fd) != 0 {
                let err = errno
                throw .ioError("Failed syncing temporary file \(tempPath): \(DarwinOrLibc.describeErrno(err))")
            }

            if close(fd) != 0 {
                let err = errno
                isClosed = true
                throw .ioError("Failed closing temporary file \(tempPath): \(DarwinOrLibc.describeErrno(err))")
            }
            isClosed = true

            let renameResult = tempPath.withCString { src in
                destinationPath.withCString { dst in
                    rename(src, dst)
                }
            }
            if renameResult != 0 {
                let err = errno
                throw .ioError("Failed moving temporary file into place at \(destinationPath): \(DarwinOrLibc.describeErrno(err))")
            }
        } catch {
            cleanupOnFailure()
            throw error
        }
    }
}

private enum DarwinOrLibc {
    static func writeBytes(fd: Int32, buffer: UnsafeRawPointer, count: Int) -> Int {
        #if canImport(Darwin)
        return Darwin.write(fd, buffer, count)
        #elseif canImport(Glibc)
        return Glibc.write(fd, buffer, count)
        #elseif canImport(Musl)
        return Musl.write(fd, buffer, count)
        #endif
    }

    static func describeErrno(_ err: Int32) -> String {
        if let code = POSIXErrorCode(rawValue: err) {
            return "POSIX error \(code.rawValue) (errno \(err))"
        }
        return "errno \(err)"
    }
}

// MARK: - Package Serializer

private struct PackageSerializer {
    private static let commentAuthorsRelType =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/commentAuthors"
    private static let commentsRelType =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/comments"
    private static let commentAuthorsContentType =
        "application/vnd.openxmlformats-officedocument.presentationml.commentAuthors+xml"
    private static let commentsContentType =
        "application/vnd.openxmlformats-officedocument.presentationml.comments+xml"
    private static let deterministicEpochDate = Date(timeIntervalSince1970: 315_532_800)

    private struct CachedMedia {
        let partPath: String
        let metadata: ImageMetadata
    }

    private struct AuthorKey: Hashable {
        let name: String
        let initials: String
    }

    private let presentation: Presentation
    private let options: WriteOptions
    private let defaultLanguage: String
    private let slideIndexByID: [SlideID: Int]

    private var package = OPCPackage()
    private var mediaByInputHash: [String: CachedMedia] = [:]
    private var mediaPartByNormalizedKey: [String: CachedMedia] = [:]
    private var preservedMediaPaths: [String] = []
    private var preservedMediaPathByHash: [String: String] = [:]
    private var didHashPreservedMedia = false

    private var nextImageIndex = 1
    private var nextChartIndex = 1
    private var nextWorkbookIndex = 1
    private var nextThemeIndex = 2

    init(presentation: Presentation, options: WriteOptions) {
        self.presentation = presentation
        self.options = options
        let trimmedLang = presentation.defaultLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        self.defaultLanguage = trimmedLang.isEmpty ? "en-US" : trimmedLang

        var map: [SlideID: Int] = [:]
        for (idx, slide) in presentation.slides.enumerated() where map[slide.id] == nil {
            map[slide.id] = idx
        }
        self.slideIndexByID = map
    }

    mutating func serialize() throws(OfficeError) -> Data {
        try enforceSecurityLimits()

        let hasAnyNotes = presentation.slides.contains { $0.notes != nil }
        let presentationPart = "ppt/presentation.xml"

        var slideMasterRelIds: [String] = []
        var notesMasterRelId: String?
        var notesMasterPartPath = "ppt/notesMasters/notesMaster1.xml"
        var handoutMasterRelId: String?

        if let store = presentation.preservedStore {
            let outcome = try hydratePreservedStore(store, hasAnyNotes: hasAnyNotes)
            slideMasterRelIds = outcome.slideMasterRelIds
            notesMasterRelId = outcome.notesMasterRelId
            handoutMasterRelId = outcome.handoutMasterRelId
            if let existingNotesMasterPath = outcome.notesMasterPartPath {
                notesMasterPartPath = existingNotesMasterPath
            }
        } else {
            let masterRelId = try emitStandardThemeMasterAndLayouts(into: presentationPart)
            slideMasterRelIds = [masterRelId]
        }

        if hasAnyNotes && notesMasterRelId == nil {
            let notesThemePath = "ppt/theme/theme\(nextThemeIndex).xml"
            nextThemeIndex += 1
            let notesTheme = Theme(
                name: "Office Theme",
                palette: ThemePalette(),
                fonts: presentation.theme.fonts,
                usesDarkMasterBackground: false
            )
            try package.setXMLPart(
                notesThemePath,
                contentType: OPCContentTypes.theme,
                document: ThemeAndMasterSerializer.buildThemeDocument(notesTheme)
            )
            try package.setXMLPart(
                notesMasterPartPath,
                contentType: OPCContentTypes.notesMaster,
                document: ThemeAndMasterSerializer.buildNotesMasterDocument(defaultLanguage: defaultLanguage)
            )
            let relToNotesTheme = OPCPackage.relativeTarget(to: notesThemePath, from: notesMasterPartPath)
            package.addRelationship(
                from: notesMasterPartPath,
                type: OPCRelationshipTypes.theme,
                target: relToNotesTheme,
                preferredId: "rId1"
            )
            let relToNotesMaster = OPCPackage.relativeTarget(to: notesMasterPartPath, from: presentationPart)
            notesMasterRelId = package.addRelationship(
                from: presentationPart,
                type: OPCRelationshipTypes.notesMaster,
                target: relToNotesMaster
            )
        }

        // Pre-index comment authors if any slide carries comments
        var authorIDByKey: [AuthorKey: Int] = [:]
        var orderedAuthors: [(id: Int, name: String, initials: String, lastIdx: Int)] = []
        for slide in presentation.slides {
            for comment in slide.comments {
                let key = AuthorKey(name: comment.authorName, initials: comment.authorInitials)
                if authorIDByKey[key] == nil {
                    let id = orderedAuthors.count
                    authorIDByKey[key] = id
                    orderedAuthors.append((id: id, name: comment.authorName, initials: comment.authorInitials, lastIdx: 0))
                }
            }
        }

        // Serialize slides, speaker notes, and comments
        var slideRelIds: [String] = []
        var nextNotesIndex = 1
        var nextCommentsIndex = 1
        for (index, slide) in presentation.slides.enumerated() {
            let slidePartPath = "ppt/slides/slide\(index + 1).xml"
            let slideRelTarget = OPCPackage.relativeTarget(to: slidePartPath, from: presentationPart)
            let sldRelId = package.addRelationship(
                from: presentationPart,
                type: OPCRelationshipTypes.slide,
                target: slideRelTarget
            )
            slideRelIds.append(sldRelId)

            var notesPartPath: String?
            if slide.notes != nil {
                notesPartPath = "ppt/notesSlides/notesSlide\(nextNotesIndex).xml"
                nextNotesIndex += 1
            }

            var commentsPartPath: String?
            if !slide.comments.isEmpty {
                commentsPartPath = "ppt/comments/comment\(nextCommentsIndex).xml"
                nextCommentsIndex += 1
            }

            try serializeSlide(
                slide,
                index: index,
                slidePartPath: slidePartPath,
                notesPartPath: notesPartPath,
                notesMasterPartPath: notesMasterPartPath,
                commentsPartPath: commentsPartPath,
                authorIDByKey: authorIDByKey,
                orderedAuthors: &orderedAuthors
            )
        }

        if !orderedAuthors.isEmpty {
            let authorsPath = "ppt/commentAuthors.xml"
            let authorEls = orderedAuthors.map { entry in
                SwiftOfficeCore.XMLElement("p:cmAuthor", [
                    ("id", String(entry.id)),
                    ("name", entry.name),
                    ("initials", entry.initials),
                    ("lastIdx", String(max(1, entry.lastIdx))),
                    ("clrIdx", String(entry.id))
                ])
            }
            let authorsDoc = SwiftOfficeCore.XMLDocument(
                root: SwiftOfficeCore.XMLElement(
                    "p:cmAuthorLst",
                    [
                        ("xmlns:a", OPCNamespaces.drawingML),
                        ("xmlns:r", OPCNamespaces.relationships),
                        ("xmlns:p", OPCNamespaces.presentationML)
                    ],
                    elements: authorEls
                )
            )
            try package.setXMLPart(authorsPath, contentType: Self.commentAuthorsContentType, document: authorsDoc)
            package.addRelationship(
                from: presentationPart,
                type: Self.commentAuthorsRelType,
                target: OPCPackage.relativeTarget(to: authorsPath, from: presentationPart)
            )
        }

        try ensureStandardPresentationSupportParts(presentationPart: presentationPart)

        // Emit ppt/presentation.xml with variant-appropriate main content type
        let presentationDoc = buildPresentationDocument(
            slideMasterRelIds: slideMasterRelIds,
            notesMasterRelId: notesMasterRelId,
            handoutMasterRelId: handoutMasterRelId,
            slideRelIds: slideRelIds
        )
        try package.setXMLPart(
            presentationPart,
            contentType: Self.mainPresentationContentType(for: presentation.variant),
            document: presentationDoc
        )

        // Root relationships & unified document properties (`docProps/core.xml`, `docProps/app.xml`, `docProps/custom.xml`)
        package.addRelationship(
            from: "",
            type: OPCRelationshipTypes.officeDocument,
            target: presentationPart,
            preferredId: "rId1"
        )
        package.addRelationship(
            from: "",
            type: OPCRelationshipTypes.coreProperties,
            target: "docProps/core.xml",
            preferredId: "rId2"
        )
        package.addRelationship(
            from: "",
            type: OPCRelationshipTypes.extendedProperties,
            target: "docProps/app.xml",
            preferredId: "rId3"
        )

        let appName = options.generatorName.isEmpty ? "SwiftOffice" : options.generatorName
        let appDoc = ThemeAndMasterSerializer.buildExtendedPropertiesDocument(
            presentation: presentation,
            generatorName: appName
        )
        try package.setXMLPart("docProps/app.xml", contentType: OPCContentTypes.extendedProperties, document: appDoc)

        var effectiveProps = presentation.properties
        if effectiveProps.author == nil {
            effectiveProps.author = appName
        }
        if effectiveProps.revision == nil {
            effectiveProps.revision = 1
        }
        if effectiveProps.lastModifiedBy == nil {
            effectiveProps.lastModifiedBy = effectiveProps.author ?? appName
        }
        if options.deterministicTimestamps {
            let fallbackCreated = effectiveProps.created ?? Self.deterministicEpochDate
            effectiveProps.created = fallbackCreated
            effectiveProps.modified = effectiveProps.modified ?? fallbackCreated
        } else {
            let now = Date()
            effectiveProps.created = effectiveProps.created ?? now
            effectiveProps.modified = now
        }
        if effectiveProps.application == nil {
            effectiveProps.application = appName
        }
        try package.writeDocumentProperties(
            effectiveProps,
            defaultApplication: appName,
            limits: options.limits
        )

        if let store = presentation.preservedStore {
            for rel in store.rootRelationships {
                if rel.type == OPCRelationshipTypes.officeDocument
                    || rel.type == OPCRelationshipTypes.coreProperties
                    || rel.type == OPCRelationshipTypes.extendedProperties
                    || rel.type == OPCPackage.customPropertiesRelType {
                    continue
                }
                if !rel.isExternal {
                    let targetPart = OPCPackage.normalizePartPath(rel.target)
                    guard package.hasPart(targetPart) else { continue }
                }
                package.addRelationship(
                    from: "",
                    type: rel.type,
                    target: rel.target,
                    isExternal: rel.isExternal,
                    preferredId: rel.oldId
                )
            }
        }

        return try package.serialize(
            deterministicTimestamps: options.deterministicTimestamps,
            limits: options.limits
        )
    }

    private static func mainPresentationContentType(for variant: OfficePackageVariant) -> String {
        switch variant {
        case .potx:
            return "application/vnd.openxmlformats-officedocument.presentationml.template.main+xml"
        case .ppsx:
            return "application/vnd.openxmlformats-officedocument.presentationml.slideshow.main+xml"
        case .pptm:
            return "application/vnd.ms-powerpoint.presentation.macroEnabled.main+xml"
        case .potm:
            return "application/vnd.ms-powerpoint.template.macroEnabled.main+xml"
        case .ppsm:
            return "application/vnd.ms-powerpoint.slideshow.macroEnabled.main+xml"
        default:
            return OPCContentTypes.presentation
        }
    }

    // MARK: - Security Limits

    private func enforceSecurityLimits() throws(OfficeError) {
        if presentation.slides.count > options.limits.maxSlideCount {
            throw .securityLimitExceeded(
                "Slide count \(presentation.slides.count) exceeds limit \(options.limits.maxSlideCount)."
            )
        }
        for (idx, slide) in presentation.slides.enumerated() {
            let count = try Self.countElements(
                in: slide.elements,
                depth: 0,
                maxDepth: options.limits.maxXMLDepth
            )
            if count > options.limits.maxElementsPerSlide {
                throw .securityLimitExceeded(
                    "Slide \(idx + 1) element count \(count) exceeds limit \(options.limits.maxElementsPerSlide)."
                )
            }
        }
    }

    private static func countElements(
        in elements: [SlideElement],
        depth: Int,
        maxDepth: Int
    ) throws(OfficeError) -> Int {
        var total = 0
        for el in elements {
            total += 1
            if case .group(let grp) = el {
                let nextDepth = depth + 1
                if nextDepth > maxDepth {
                    throw .securityLimitExceeded(
                        "Nested ShapeGroup depth (\(nextDepth)) exceeds limit of \(maxDepth)."
                    )
                }
                total += try countElements(in: grp.elements, depth: nextDepth, maxDepth: maxDepth)
            }
        }
        return total
    }

    // MARK: - Standard Master & Preserved Store Hydration

    private mutating func emitStandardThemeMasterAndLayouts(into presentationPart: String) throws(OfficeError) -> String {
        let themePath = "ppt/theme/theme1.xml"
        let masterPath = "ppt/slideMasters/slideMaster1.xml"

        try package.setXMLPart(
            themePath,
            contentType: OPCContentTypes.theme,
            document: ThemeAndMasterSerializer.buildThemeDocument(presentation.theme)
        )

        var layoutRelIds: [String] = []
        for kind in SlideLayoutKind.allCases {
            let layoutPath = "ppt/slideLayouts/slideLayout\(kind.rawValue).xml"
            let layoutDoc = ThemeAndMasterSerializer.buildSlideLayoutDocument(
                kind: kind,
                slideSize: presentation.slideSize,
                defaultLanguage: defaultLanguage
            )
            try package.setXMLPart(layoutPath, contentType: OPCContentTypes.slideLayout, document: layoutDoc)

            let relToMaster = OPCPackage.relativeTarget(to: masterPath, from: layoutPath)
            package.addRelationship(
                from: layoutPath,
                type: OPCRelationshipTypes.slideMaster,
                target: relToMaster,
                preferredId: "rId1"
            )

            let relToLayout = OPCPackage.relativeTarget(to: layoutPath, from: masterPath)
            let rId = package.addRelationship(
                from: masterPath,
                type: OPCRelationshipTypes.slideLayout,
                target: relToLayout,
                preferredId: "rId\(kind.rawValue)"
            )
            layoutRelIds.append(rId)
        }

        let relToTheme = OPCPackage.relativeTarget(to: themePath, from: masterPath)
        package.addRelationship(
            from: masterPath,
            type: OPCRelationshipTypes.theme,
            target: relToTheme,
            preferredId: "rId12"
        )

        let masterDoc = ThemeAndMasterSerializer.buildSlideMasterDocument(
            theme: presentation.theme,
            slideSize: presentation.slideSize,
            layoutRelIds: layoutRelIds,
            defaultLanguage: defaultLanguage
        )
        try package.setXMLPart(masterPath, contentType: OPCContentTypes.slideMaster, document: masterDoc)

        let relToMasterFromPres = OPCPackage.relativeTarget(to: masterPath, from: presentationPart)
        return package.addRelationship(
            from: presentationPart,
            type: OPCRelationshipTypes.slideMaster,
            target: relToMasterFromPres,
            preferredId: "rId1"
        )
    }

    private mutating func hydratePreservedStore(
        _ store: PreservedPackageStore,
        hasAnyNotes: Bool
    ) throws(OfficeError) -> (
        slideMasterRelIds: [String],
        notesMasterRelId: String?,
        notesMasterPartPath: String?,
        handoutMasterRelId: String?
    ) {
        let presentationPart = "ppt/presentation.xml"

        // Identify all targets referenced directly by PreservedElement instances so we never drop them
        var preservedElementTargets: Set<String> = []
        let maxGroupDepth = options.limits.maxXMLDepth
        func collectPreservedTargets(in elements: [SlideElement], sourceSlide: String, depth: Int) {
            guard depth <= maxGroupDepth else { return }
            for el in elements {
                switch el {
                case .preserved(let p):
                    for rel in p.relationships where !rel.isExternal {
                        let resolved: String
                        if rel.target.hasPrefix("/") || rel.target.hasPrefix("ppt/") || rel.target.hasPrefix("customXml/") {
                            resolved = OPCPackage.normalizePartPath(rel.target)
                        } else {
                            resolved = OPCPackage.resolveTarget(rel.target, relativeTo: sourceSlide)
                        }
                        preservedElementTargets.insert(resolved)
                    }
                case .group(let g):
                    collectPreservedTargets(in: g.elements, sourceSlide: sourceSlide, depth: depth + 1)
                default:
                    break
                }
            }
        }
        for (idx, slide) in presentation.slides.enumerated() {
            let src = OPCPackage.normalizePartPath(slide.sourcePartPath ?? "ppt/slides/slide\(idx + 1).xml")
            collectPreservedTargets(in: slide.elements, sourceSlide: src, depth: 0)
        }

        for (ext, mime) in store.defaultExtensions {
            let cleanExt = ext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !cleanExt.isEmpty, !cleanExt.contains("printersettings") {
                package.defaultContentTypes[cleanExt] = mime
            }
        }

        for rawKey in store.allPreservedPartPaths.sorted() {
            let norm = OPCPackage.normalizePartPath(rawKey)
            let rel = norm.hasPrefix("/") ? String(norm.dropFirst()) : norm
            guard !rel.isEmpty, !rel.hasSuffix(".rels") else { continue }
            if rel.caseInsensitiveCompare("[Content_Types].xml") == .orderedSame { continue }
            if rel == "_rels/.rels" { continue }
            if rel == "ppt/presentation.xml" || rel == "ppt/_rels/presentation.xml.rels" { continue }
            if rel == "docProps/core.xml" || rel == "docProps/app.xml" || rel == "docProps/custom.xml" { continue }
            if rel.hasPrefix("ppt/printerSettings/") { continue }
            if rel.hasPrefix("ppt/comments/") || rel == "ppt/commentAuthors.xml" { continue }
            if Self.isIndexedPartOrRels(rel, directory: "ppt/slides", prefix: "slide", ext: ".xml") { continue }
            if Self.isIndexedPartOrRels(rel, directory: "ppt/notesSlides", prefix: "notesSlide", ext: ".xml") { continue }
            if let chartOwner = Self.indexedPartOwner(rel, directory: "ppt/charts", prefix: "chart", ext: ".xml"),
               !preservedElementTargets.contains(OPCPackage.normalizePartPath(chartOwner)) {
                continue
            }

            guard let payload = store.entryPayload(for: norm) else { continue }
            let contentType = store.contentTypesByPart[norm] ?? store.contentTypesByPart[rel]
            package.setEntryPayload(payload, for: norm, contentType: contentType)

            if let idx = Self.extractTrailingNumber(in: rel, directory: "ppt/media/", prefix: "image") {
                nextImageIndex = max(nextImageIndex, idx + 1)
            }
            if rel.hasPrefix("ppt/media/") {
                preservedMediaPaths.append(norm)
            }
            if let idx = Self.extractTrailingNumber(in: rel, directory: "ppt/charts/", prefix: "chart") {
                nextChartIndex = max(nextChartIndex, idx + 1)
            }
            if let idx = Self.extractTrailingNumber(in: rel, directory: "ppt/embeddings/", prefix: "Microsoft_Excel_Worksheet") {
                nextWorkbookIndex = max(nextWorkbookIndex, idx + 1)
            }
            if let idx = Self.extractTrailingNumber(in: rel, directory: "ppt/theme/", prefix: "theme") {
                nextThemeIndex = max(nextThemeIndex, idx + 1)
            }
        }

        for sourceKey in store.preservedRelationshipsByPart.keys.sorted() {
            guard let rels = store.preservedRelationshipsByPart[sourceKey], !rels.isEmpty else { continue }
            let normSource = OPCPackage.normalizePartPath(sourceKey)
            guard normSource != "/", package.hasPart(normSource) else { continue }
            var existing = package.relationshipsByPart[normSource] ?? []
            var seenIds = Set(existing.map(\.id))
            for rel in rels where seenIds.insert(rel.id).inserted {
                existing.append(rel)
            }
            package.relationshipsByPart[normSource] = existing
        }

        var slideMasterRelIds: [String] = []
        var notesMasterRelId: String?
        var notesMasterPartPath: String?
        var handoutMasterRelId: String?

        for rel in store.presentationRelationships {
            if rel.type == OPCRelationshipTypes.slide || rel.type == Self.commentAuthorsRelType { continue }
            if rel.type.lowercased().contains("printersettings") || rel.target.lowercased().contains("printersettings") {
                continue
            }

            if !rel.isExternal {
                let resolvedTarget = OPCPackage.resolveTarget(rel.target, relativeTo: presentationPart)
                guard package.hasPart(resolvedTarget) else { continue }

                if rel.type == OPCRelationshipTypes.notesMaster {
                    let rId = package.addRelationship(
                        from: presentationPart,
                        type: rel.type,
                        target: rel.target,
                        preferredId: rel.oldId
                    )
                    notesMasterRelId = rId
                    notesMasterPartPath = resolvedTarget
                    continue
                }

                let rId = package.addRelationship(
                    from: presentationPart,
                    type: rel.type,
                    target: rel.target,
                    preferredId: rel.oldId
                )
                if rel.type == OPCRelationshipTypes.slideMaster {
                    slideMasterRelIds.append(rId)
                } else if rel.type.hasSuffix("/handoutMaster") {
                    handoutMasterRelId = rId
                }
            } else {
                package.addRelationship(
                    from: presentationPart,
                    type: rel.type,
                    target: rel.target,
                    isExternal: true,
                    preferredId: rel.oldId
                )
            }
        }

        if slideMasterRelIds.isEmpty {
            let masterRelId = try emitStandardThemeMasterAndLayouts(into: presentationPart)
            slideMasterRelIds = [masterRelId]
        }

        return (slideMasterRelIds, notesMasterRelId, notesMasterPartPath, handoutMasterRelId)
    }

    private mutating func ensureStandardPresentationSupportParts(presentationPart: String) throws(OfficeError) {
        let existingRels = package.relationships(for: presentationPart)
        let hasType: (String) -> Bool = { targetType in
            existingRels.contains { $0.type == targetType }
        }

        if !hasType(OPCRelationshipTypes.presProps) {
            let path = "ppt/presProps.xml"
            if !package.hasPart(path) {
                try package.setXMLPart(
                    path,
                    contentType: OPCContentTypes.presProps,
                    document: ThemeAndMasterSerializer.buildPresentationPropertiesDocument()
                )
            }
            package.addRelationship(
                from: presentationPart,
                type: OPCRelationshipTypes.presProps,
                target: OPCPackage.relativeTarget(to: path, from: presentationPart)
            )
        }

        if !hasType(OPCRelationshipTypes.viewProps) {
            let path = "ppt/viewProps.xml"
            if !package.hasPart(path) {
                try package.setXMLPart(
                    path,
                    contentType: OPCContentTypes.viewProps,
                    document: ThemeAndMasterSerializer.buildViewPropertiesDocument()
                )
            }
            package.addRelationship(
                from: presentationPart,
                type: OPCRelationshipTypes.viewProps,
                target: OPCPackage.relativeTarget(to: path, from: presentationPart)
            )
        }

        if !hasType(OPCRelationshipTypes.tableStyles) {
            let path = "ppt/tableStyles.xml"
            if !package.hasPart(path) {
                try package.setXMLPart(
                    path,
                    contentType: OPCContentTypes.tableStyles,
                    document: ThemeAndMasterSerializer.buildTableStylesDocument()
                )
            }
            package.addRelationship(
                from: presentationPart,
                type: OPCRelationshipTypes.tableStyles,
                target: OPCPackage.relativeTarget(to: path, from: presentationPart)
            )
        }

        if !hasType(OPCRelationshipTypes.theme) {
            let path = "ppt/theme/theme1.xml"
            if !package.hasPart(path) {
                try package.setXMLPart(
                    path,
                    contentType: OPCContentTypes.theme,
                    document: ThemeAndMasterSerializer.buildThemeDocument(presentation.theme)
                )
            }
            package.addRelationship(
                from: presentationPart,
                type: OPCRelationshipTypes.theme,
                target: OPCPackage.relativeTarget(to: path, from: presentationPart)
            )
        }
    }

    // MARK: - Presentation XML (ppt/presentation.xml)

    private func buildPresentationDocument(
        slideMasterRelIds: [String],
        notesMasterRelId: String?,
        handoutMasterRelId: String?,
        slideRelIds: [String]
    ) -> SwiftOfficeCore.XMLDocument {
        var children: [SwiftOfficeCore.XMLElement] = []

        // 1. sldMasterIdLst
        let sldMasterEntries = slideMasterRelIds.enumerated().map { idx, relId in
            SwiftOfficeCore.XMLElement(
                "p:sldMasterId",
                [("id", String(UInt64(2_147_483_648) + UInt64(idx))), ("r:id", relId)]
            )
        }
        children.append(SwiftOfficeCore.XMLElement("p:sldMasterIdLst", [], elements: sldMasterEntries))

        // 2. notesMasterIdLst (immediately after <p:sldMasterIdLst> per ECMA-376 CT_Presentation & Keynote)
        if let notesMasterRelId {
            children.append(
                SwiftOfficeCore.XMLElement("p:notesMasterIdLst", [], elements: [
                    SwiftOfficeCore.XMLElement("p:notesMasterId", [("r:id", notesMasterRelId)])
                ])
            )
        }

        // 3. handoutMasterIdLst (preserved when target part exists)
        if let handoutMasterRelId {
            if let preservedHandout = presentation.preservedStore?.preservedHandoutMasterIdLst,
               let firstChild = preservedHandout.firstChild(localName: "handoutMasterId") {
                var idNode = firstChild
                idNode[attribute: "r:id"] = handoutMasterRelId
                children.append(SwiftOfficeCore.XMLElement("p:handoutMasterIdLst", [], elements: [idNode]))
            } else {
                children.append(
                    SwiftOfficeCore.XMLElement("p:handoutMasterIdLst", [], elements: [
                        SwiftOfficeCore.XMLElement("p:handoutMasterId", [("r:id", handoutMasterRelId)])
                    ])
                )
            }
        }

        // 4. sldIdLst
        if !slideRelIds.isEmpty {
            let sldEntries = slideRelIds.enumerated().map { idx, relId in
                SwiftOfficeCore.XMLElement("p:sldId", [("id", String(256 + idx)), ("r:id", relId)])
            }
            children.append(SwiftOfficeCore.XMLElement("p:sldIdLst", [], elements: sldEntries))
        }

        // 5. sldSz (NO `type` attribute per Keynote compatibility)
        children.append(
            SwiftOfficeCore.XMLElement("p:sldSz", [
                ("cx", String(max(0, presentation.slideSize.width.emu))),
                ("cy", String(max(0, presentation.slideSize.height.emu)))
            ])
        )
        // 6. notesSz
        children.append(SwiftOfficeCore.XMLElement("p:notesSz", [("cx", "6858000"), ("cy", "9144000")]))

        // 7. Preserved CT_Presentation children in strict ECMA-376 XSD order:
        // smartTags -> embeddedFontLst -> custShowLst -> photoAlbum -> custDataLst -> kinsoku -> defaultTextStyle -> modifyVerifier -> extLst
        let preservedNodes = presentation.preservedStore?.preservedPresentationNodes ?? []
        let preStyleOrder = ["smartTags", "embeddedFontLst", "custShowLst", "photoAlbum", "custDataLst", "kinsoku"]
        for tagName in preStyleOrder {
            for node in preservedNodes where node.localName == tagName {
                children.append(node)
            }
        }

        if let preservedDefaultStyle = preservedNodes.first(where: { $0.localName == "defaultTextStyle" }) {
            children.append(preservedDefaultStyle)
        } else {
            children.append(ThemeAndMasterSerializer.buildDefaultTextStyle(defaultLanguage: defaultLanguage))
        }

        for node in preservedNodes where node.localName == "modifyVerifier" {
            children.append(node)
        }

        var extChildren: [SwiftOfficeCore.XMLElement] = []
        let sectionExtURI = "{521415D9-36F7-43E2-AB2F-B90AF26B5E84}"
        for node in preservedNodes where node.localName == "extLst" {
            for ext in node.children(localName: "ext") where ext.attribute(localName: "uri") != sectionExtURI {
                extChildren.append(ext)
            }
        }

        if !presentation.sections.isEmpty {
            let sectionElements = presentation.sections.enumerated().map { secIdx, section -> SwiftOfficeCore.XMLElement in
                let sectionGUID = options.deterministicTimestamps
                    ? String(format: "{10000000-0000-4000-8000-%012X}", secIdx + 1)
                    : "{\(UUID().uuidString.uppercased())}"
                let sldIdElements = section.slideIDs.compactMap { id -> SwiftOfficeCore.XMLElement? in
                    guard let sldIdx = slideIndexByID[id] else { return nil }
                    return SwiftOfficeCore.XMLElement("p14:sldId", [("id", String(256 + sldIdx))])
                }
                return SwiftOfficeCore.XMLElement(
                    "p14:section",
                    [("name", section.name), ("id", sectionGUID)],
                    elements: [SwiftOfficeCore.XMLElement("p14:sldIdLst", [], elements: sldIdElements)]
                )
            }

            let sectionLst = SwiftOfficeCore.XMLElement(
                "p14:sectionLst",
                [("xmlns:p14", OPCNamespaces.p14)],
                elements: sectionElements
            )
            extChildren.append(
                SwiftOfficeCore.XMLElement(
                    "p:ext",
                    [("uri", sectionExtURI)],
                    elements: [sectionLst]
                )
            )
        }

        if !extChildren.isEmpty {
            children.append(SwiftOfficeCore.XMLElement("p:extLst", [], elements: extChildren))
        }

        let root = SwiftOfficeCore.XMLElement(
            "p:presentation",
            [
                ("xmlns:a", OPCNamespaces.drawingML),
                ("xmlns:r", OPCNamespaces.relationships),
                ("xmlns:p", OPCNamespaces.presentationML),
                ("saveSubsetFonts", "1"),
                ("autoCompressPictures", "0")
            ],
            elements: children
        )
        return SwiftOfficeCore.XMLDocument(root: root)
    }

    // MARK: - Slide & Notes Serialization

    private mutating func serializeSlide(
        _ slide: Slide,
        index: Int,
        slidePartPath: String,
        notesPartPath: String?,
        notesMasterPartPath: String,
        commentsPartPath: String?,
        authorIDByKey: [AuthorKey: Int],
        orderedAuthors: inout [(id: Int, name: String, initials: String, lastIdx: Int)]
    ) throws(OfficeError) {
        let layoutTargetPath = try resolveLayoutPartPath(for: slide)
        package.addRelationship(
            from: slidePartPath,
            type: OPCRelationshipTypes.slideLayout,
            target: OPCPackage.relativeTarget(to: layoutTargetPath, from: slidePartPath),
            preferredId: "rId1"
        )

        var shapeElements: [SwiftOfficeCore.XMLElement] = [
            ThemeAndMasterSerializer.rootGroupNonVisualProps(),
            ThemeAndMasterSerializer.rootGroupShapeProps()
        ]
        var nextShapeId = 2

        // Convenience title placeholder if slide.title != nil and not already represented in slide.elements
        if let titleText = slide.title, !Self.hasTitlePlaceholder(in: slide.elements) {
            let phType = (slide.layout == .titleSlide) ? "ctrTitle" : "title"
            let titleFrame = slide.layout.defaultTitleFrame(for: presentation.slideSize)
            let inheritsGeometry = slide.layout != .blank
            let titleShape = serializePlaceholderConvenienceShape(
                id: nextShapeId,
                name: "Title 1",
                placeholder: PlaceholderDescriptor(type: phType),
                frame: titleFrame,
                plainText: titleText,
                inheritsLayoutGeometry: inheritsGeometry,
                suppressBullets: false,
                slidePartPath: slidePartPath
            )
            shapeElements.append(titleShape)
            nextShapeId += 1
        }

        // Convenience subtitle/body placeholder if slide.subtitle != nil and not already represented
        if let subtitleText = slide.subtitle, !Self.hasSubtitlePlaceholder(in: slide.elements) {
            let phType = (slide.layout == .titleSlide) ? "subTitle" : "body"
            let subFrame = slide.layout.defaultContentFrame(for: presentation.slideSize)
            let inheritsGeometry = slide.layout != .blank && slide.layout != .titleOnly
            let subShape = serializePlaceholderConvenienceShape(
                id: nextShapeId,
                name: (phType == "subTitle") ? "Subtitle 2" : "Content Placeholder 2",
                placeholder: PlaceholderDescriptor(type: phType, index: 1),
                frame: subFrame,
                plainText: subtitleText,
                inheritsLayoutGeometry: inheritsGeometry,
                suppressBullets: phType == "body",
                slidePartPath: slidePartPath
            )
            shapeElements.append(subShape)
            nextShapeId += 1
        }

        for element in slide.elements {
            let xml = try serializeElement(
                element,
                nextShapeId: &nextShapeId,
                slidePartPath: slidePartPath,
                sourceSlidePartPath: slide.sourcePartPath
            )
            shapeElements.append(xml)
        }

        var cSldChildren: [SwiftOfficeCore.XMLElement] = []
        if let background = slide.background {
            cSldChildren.append(try serializeSlideBackground(background, slidePartPath: slidePartPath))
        }
        cSldChildren.append(SwiftOfficeCore.XMLElement("p:spTree", [], elements: shapeElements))

        var cSldAttrs: [(String, String)] = []
        let rawSlideID = slide.id.rawValue
        if !rawSlideID.isEmpty,
           !rawSlideID.hasPrefix("slide-"),
           UUID(uuidString: rawSlideID) == nil {
            cSldAttrs.append(("name", rawSlideID))
        }

        var slideChildren: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("p:cSld", cSldAttrs, elements: cSldChildren),
            SwiftOfficeCore.XMLElement("p:clrMapOvr", [], elements: [SwiftOfficeCore.XMLElement("a:masterClrMapping")])
        ]

        var usesP14TransitionAttr = false
        if let transition = slide.transition,
           let transitionNode = serializeTransition(transition, usesP14Dur: &usesP14TransitionAttr) {
            slideChildren.append(transitionNode)
        }

        // Carry forward any slide-level extra relationships and preserved nodes (e.g. <p:timing>, <p:extLst>)
        var slideLevelRelRemap: [String: String] = [:]
        if let store = presentation.preservedStore, let srcPath = slide.sourcePartPath {
            let normSrc = OPCPackage.normalizePartPath(srcPath)
            let extraRels = store.slideExtraRelationships[normSrc]
                ?? store.slideExtraRelationships[srcPath]
                ?? []
            for rel in extraRels {
                if rel.type == OPCRelationshipTypes.slideLayout
                    || rel.type == OPCRelationshipTypes.notesSlide
                    || rel.type == Self.commentsRelType {
                    continue
                }
                if rel.type.lowercased().contains("printersettings") || rel.target.lowercased().contains("printersettings") {
                    continue
                }
                let finalTarget: String
                if rel.isExternal {
                    finalTarget = rel.target
                } else {
                    let absTarget = OPCPackage.resolveTarget(rel.target, relativeTo: normSrc)
                    guard package.hasPart(absTarget) else { continue }
                    finalTarget = OPCPackage.relativeTarget(to: absTarget, from: slidePartPath)
                }
                let newId = package.addRelationship(
                    from: slidePartPath,
                    type: rel.type,
                    target: finalTarget,
                    isExternal: rel.isExternal,
                    preferredId: rel.oldId
                )
                slideLevelRelRemap[rel.oldId] = newId
            }
        }

        if !slide.preservedSlideNodes.isEmpty {
            let filtered = slide.preservedSlideNodes.filter { node in
                let local = node.localName
                if local == "cSld" || local == "clrMapOvr" { return false }
                if slide.transition != nil && Self.isTransitionPreservedNode(node) { return false }
                return true
            }.map { Self.remapRelationshipAttributes(in: $0, using: slideLevelRelRemap) }

            // Maintain ECMA-376 CT_Slide sequence: transition -> timing -> extLst
            if slide.transition == nil {
                for node in filtered where Self.isTransitionPreservedNode(node) {
                    slideChildren.append(node)
                }
            }
            for node in filtered where node.localName == "timing" {
                slideChildren.append(node)
            }
            for node in filtered where !Self.isTransitionPreservedNode(node) && node.localName != "timing" && node.localName != "extLst" {
                slideChildren.append(node)
            }
            for node in filtered where node.localName == "extLst" {
                slideChildren.append(node)
            }
        }

        var slideAttrs: [(String, String)] = [
            ("xmlns:a", OPCNamespaces.drawingML),
            ("xmlns:r", OPCNamespaces.relationships),
            ("xmlns:p", OPCNamespaces.presentationML)
        ]
        if usesP14TransitionAttr {
            slideAttrs.append(("xmlns:mc", OPCNamespaces.markupCompatibility))
            slideAttrs.append(("xmlns:p14", OPCNamespaces.p14))
            slideAttrs.append(("mc:Ignorable", "p14"))
        }
        if slide.isHidden {
            slideAttrs.append(("show", "0"))
        }
        if !slide.showsMasterShapes {
            slideAttrs.append(("showMasterSp", "0"))
        }

        let slideDoc = SwiftOfficeCore.XMLDocument(root: SwiftOfficeCore.XMLElement("p:sld", slideAttrs, elements: slideChildren))
        try package.setXMLPart(slidePartPath, contentType: OPCContentTypes.slide, document: slideDoc)

        if let notes = slide.notes, let notesPartPath {
            package.addRelationship(
                from: slidePartPath,
                type: OPCRelationshipTypes.notesSlide,
                target: OPCPackage.relativeTarget(to: notesPartPath, from: slidePartPath)
            )
            try serializeNotesSlide(
                notes,
                slideNumber: index + 1,
                slidePartPath: slidePartPath,
                notesPartPath: notesPartPath,
                notesMasterPartPath: notesMasterPartPath
            )
        }

        if !slide.comments.isEmpty, let commentsPartPath {
            package.addRelationship(
                from: slidePartPath,
                type: Self.commentsRelType,
                target: OPCPackage.relativeTarget(to: commentsPartPath, from: slidePartPath)
            )
            try serializeCommentsSlide(
                slide.comments,
                commentsPartPath: commentsPartPath,
                authorIDByKey: authorIDByKey,
                orderedAuthors: &orderedAuthors
            )
        }
    }

    private mutating func serializeCommentsSlide(
        _ comments: [SlideComment],
        commentsPartPath: String,
        authorIDByKey: [AuthorKey: Int],
        orderedAuthors: inout [(id: Int, name: String, initials: String, lastIdx: Int)]
    ) throws(OfficeError) {
        let fallbackDT = options.deterministicTimestamps
            ? "1980-01-01T00:00:00.000"
            : "2026-01-01T00:00:00.000"
        var cmElements: [SwiftOfficeCore.XMLElement] = []
        cmElements.reserveCapacity(comments.count)

        for comment in comments {
            let key = AuthorKey(name: comment.authorName, initials: comment.authorInitials)
            let authorID = authorIDByKey[key] ?? 0
            var commentIdx = 1
            if authorID >= 0 && authorID < orderedAuthors.count {
                orderedAuthors[authorID].lastIdx += 1
                commentIdx = orderedAuthors[authorID].lastIdx
            }
            let posX = Int((comment.position.x.points * 8.0).rounded())
            let posY = Int((comment.position.y.points * 8.0).rounded())
            let dt = comment.createdAt ?? fallbackDT
            cmElements.append(
                SwiftOfficeCore.XMLElement(
                    "p:cm",
                    [("authorId", String(authorID)), ("dt", dt), ("idx", String(commentIdx))],
                    elements: [
                        SwiftOfficeCore.XMLElement("p:pos", [("x", String(posX)), ("y", String(posY))]),
                        DrawingMLXML.textElement("p:text", text: comment.text)
                    ]
                )
            )
        }

        let root = SwiftOfficeCore.XMLElement(
            "p:cmLst",
            [
                ("xmlns:a", OPCNamespaces.drawingML),
                ("xmlns:r", OPCNamespaces.relationships),
                ("xmlns:p", OPCNamespaces.presentationML)
            ],
            elements: cmElements
        )
        try package.setXMLPart(
            commentsPartPath,
            contentType: Self.commentsContentType,
            document: SwiftOfficeCore.XMLDocument(root: root)
        )
    }

    private mutating func serializeNotesSlide(
        _ notes: SpeakerNotes,
        slideNumber: Int,
        slidePartPath: String,
        notesPartPath: String,
        notesMasterPartPath: String
    ) throws(OfficeError) {
        package.addRelationship(
            from: notesPartPath,
            type: OPCRelationshipTypes.notesMaster,
            target: OPCPackage.relativeTarget(to: notesMasterPartPath, from: notesPartPath),
            preferredId: "rId1"
        )
        package.addRelationship(
            from: notesPartPath,
            type: OPCRelationshipTypes.slide,
            target: OPCPackage.relativeTarget(to: slidePartPath, from: notesPartPath),
            preferredId: "rId2"
        )

        let sldImgPlaceholder = SwiftOfficeCore.XMLElement("p:sp", [], elements: [
            SwiftOfficeCore.XMLElement("p:nvSpPr", [], elements: [
                SwiftOfficeCore.XMLElement("p:cNvPr", [("id", "2"), ("name", "Slide Image Placeholder 1")]),
                SwiftOfficeCore.XMLElement("p:cNvSpPr", [], elements: [
                    SwiftOfficeCore.XMLElement("a:spLocks", [("noGrp", "1"), ("noRot", "1"), ("noChangeAspect", "1")])
                ]),
                SwiftOfficeCore.XMLElement("p:nvPr", [], elements: [
                    SwiftOfficeCore.XMLElement("p:ph", [("type", "sldImg"), ("idx", "2")])
                ])
            ]),
            SwiftOfficeCore.XMLElement("p:spPr")
        ])

        let notesBodyElement = serializeTextBody(
            notes.body,
            tagName: "p:txBody",
            partPath: notesPartPath
        )
        let notesTextPlaceholder = SwiftOfficeCore.XMLElement("p:sp", [], elements: [
            SwiftOfficeCore.XMLElement("p:nvSpPr", [], elements: [
                SwiftOfficeCore.XMLElement("p:cNvPr", [("id", "3"), ("name", "Notes Placeholder 2")]),
                SwiftOfficeCore.XMLElement("p:cNvSpPr", [], elements: [
                    SwiftOfficeCore.XMLElement("a:spLocks", [("noGrp", "1")])
                ]),
                SwiftOfficeCore.XMLElement("p:nvPr", [], elements: [
                    SwiftOfficeCore.XMLElement("p:ph", [("type", "body"), ("idx", "3"), ("sz", "quarter")])
                ])
            ]),
            SwiftOfficeCore.XMLElement("p:spPr"),
            notesBodyElement
        ])

        let slideNumPlaceholder = SwiftOfficeCore.XMLElement("p:sp", [], elements: [
            SwiftOfficeCore.XMLElement("p:nvSpPr", [], elements: [
                SwiftOfficeCore.XMLElement("p:cNvPr", [("id", "4"), ("name", "Slide Number Placeholder 3")]),
                SwiftOfficeCore.XMLElement("p:cNvSpPr", [], elements: [
                    SwiftOfficeCore.XMLElement("a:spLocks", [("noGrp", "1")])
                ]),
                SwiftOfficeCore.XMLElement("p:nvPr", [], elements: [
                    SwiftOfficeCore.XMLElement("p:ph", [("type", "sldNum"), ("idx", "5"), ("sz", "quarter")])
                ])
            ]),
            SwiftOfficeCore.XMLElement("p:spPr"),
            SwiftOfficeCore.XMLElement("p:txBody", [], elements: [
                SwiftOfficeCore.XMLElement("a:bodyPr"),
                SwiftOfficeCore.XMLElement("a:lstStyle"),
                SwiftOfficeCore.XMLElement("a:p", [], elements: [
                    SwiftOfficeCore.XMLElement(
                        "a:fld",
                        [("id", "{CF27C6D7-9666-7C43-ADF2-B63D97DB3ABE}"), ("type", "slidenum")],
                        elements: [
                            SwiftOfficeCore.XMLElement("a:rPr", [("lang", defaultLanguage), ("smtClean", "0")]),
                            SwiftOfficeCore.XMLElement("a:t", text: String(slideNumber))
                        ]
                    ),
                    SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
                ])
            ])
        ])

        let spTree = SwiftOfficeCore.XMLElement("p:spTree", [], elements: [
            ThemeAndMasterSerializer.rootGroupNonVisualProps(),
            ThemeAndMasterSerializer.rootGroupShapeProps(),
            sldImgPlaceholder,
            notesTextPlaceholder,
            slideNumPlaceholder
        ])

        let root = SwiftOfficeCore.XMLElement(
            "p:notes",
            [
                ("xmlns:a", OPCNamespaces.drawingML),
                ("xmlns:r", OPCNamespaces.relationships),
                ("xmlns:p", OPCNamespaces.presentationML)
            ],
            elements: [
                SwiftOfficeCore.XMLElement("p:cSld", [], elements: [spTree]),
                SwiftOfficeCore.XMLElement("p:clrMapOvr", [], elements: [SwiftOfficeCore.XMLElement("a:masterClrMapping")])
            ]
        )
        try package.setXMLPart(notesPartPath, contentType: OPCContentTypes.notesSlide, document: SwiftOfficeCore.XMLDocument(root: root))
    }

    private mutating func resolveLayoutPartPath(for slide: Slide) throws(OfficeError) -> String {
        if let custom = slide.customLayoutPartPath {
            let norm = OPCPackage.normalizePartPath(custom)
            if package.hasPart(norm) {
                return norm
            }
        }

        let standardPath = "ppt/slideLayouts/slideLayout\(slide.layout.rawValue).xml"
        if package.hasPart(standardPath) {
            return standardPath
        }

        if let firstLayout = package.partPaths.sorted().first(where: {
            $0.hasPrefix("/ppt/slideLayouts/") && $0.hasSuffix(".xml") && !$0.hasSuffix(".rels")
        }) {
            return firstLayout
        }

        let fallbackDoc = ThemeAndMasterSerializer.buildSlideLayoutDocument(
            kind: slide.layout,
            slideSize: presentation.slideSize,
            defaultLanguage: defaultLanguage
        )
        try package.setXMLPart(standardPath, contentType: OPCContentTypes.slideLayout, document: fallbackDoc)

        let activeMasterPath = package.partPaths.sorted().first(where: {
            $0.hasPrefix("/ppt/slideMasters/") && $0.hasSuffix(".xml") && !$0.hasSuffix(".rels")
        }) ?? "ppt/slideMasters/slideMaster1.xml"
        package.addRelationship(
            from: standardPath,
            type: OPCRelationshipTypes.slideMaster,
            target: OPCPackage.relativeTarget(to: activeMasterPath, from: standardPath),
            preferredId: "rId1"
        )
        if package.hasPart(activeMasterPath) {
            let normStandard = OPCPackage.normalizePartPath(standardPath)
            let alreadyLinked = package.relationships(for: activeMasterPath).contains {
                !$0.isExternal && OPCPackage.resolveTarget($0.target, relativeTo: activeMasterPath) == normStandard
            }
            if !alreadyLinked {
                package.addRelationship(
                    from: activeMasterPath,
                    type: OPCRelationshipTypes.slideLayout,
                    target: OPCPackage.relativeTarget(to: standardPath, from: activeMasterPath)
                )
            }
        }
        return standardPath
    }

    // MARK: - Slide Background & Transitions

    private mutating func serializeSlideBackground(
        _ background: Slide.Background,
        slidePartPath: String
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let fillElement: SwiftOfficeCore.XMLElement
        switch background {
        case .solid(let color):
            fillElement = SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [DrawingMLXML.color(color)])
        case .linearGradient(let stops, let angleDegrees):
            fillElement = DrawingMLXML.gradientFill(stops: stops, angleDegrees: angleDegrees)
        case .radialGradient(let stops, let centerX, let centerY):
            fillElement = DrawingMLXML.radialGradientFill(stops: stops, centerX: centerX, centerY: centerY)
        case .picture(let asset):
            let cached = try embedImage(asset)
            let relId = package.addRelationship(
                from: slidePartPath,
                type: OPCRelationshipTypes.image,
                target: OPCPackage.relativeTarget(to: cached.partPath, from: slidePartPath)
            )
            fillElement = SwiftOfficeCore.XMLElement("a:blipFill", [("dpi", "0"), ("rotWithShape", "1")], elements: [
                SwiftOfficeCore.XMLElement("a:blip", [("r:embed", relId)]),
                SwiftOfficeCore.XMLElement("a:stretch", [], elements: [SwiftOfficeCore.XMLElement("a:fillRect")])
            ])
        }

        return SwiftOfficeCore.XMLElement("p:bg", [], elements: [
            SwiftOfficeCore.XMLElement("p:bgPr", [], elements: [
                fillElement,
                SwiftOfficeCore.XMLElement("a:effectLst")
            ])
        ])
    }

    private func serializeTransition(
        _ transition: Slide.Transition,
        usesP14Dur: inout Bool
    ) -> SwiftOfficeCore.XMLElement? {
        if transition.effect == .none && transition.advanceOnClick && transition.advanceAfterMilliseconds == nil {
            return nil
        }

        let speed: String
        if transition.durationMilliseconds <= 300 {
            speed = "fast"
        } else if transition.durationMilliseconds <= 750 {
            speed = "med"
        } else {
            speed = "slow"
        }

        func baseAttrs(includeP14Dur: Bool, extraNS: [(String, String)] = []) -> [(String, String)] {
            var attrs = extraNS
            attrs.append(("spd", speed))
            if includeP14Dur {
                attrs.append(("p14:dur", String(max(0, transition.durationMilliseconds))))
            }
            attrs.append(("advClick", transition.advanceOnClick ? "1" : "0"))
            if let advTm = transition.advanceAfterMilliseconds {
                attrs.append(("advTm", String(max(0, advTm))))
            }
            return attrs
        }

        if transition.effect == .morph {
            usesP14Dur = true
            let optVal = (transition.morphOption ?? .byObject).rawValue
            let choiceTransition = SwiftOfficeCore.XMLElement(
                "p:transition",
                baseAttrs(includeP14Dur: true),
                elements: [SwiftOfficeCore.XMLElement("p159:morph", [("option", optVal)])]
            )
            let fallbackTransition = SwiftOfficeCore.XMLElement(
                "p:transition",
                baseAttrs(includeP14Dur: false),
                elements: [SwiftOfficeCore.XMLElement("p:fade")]
            )
            return SwiftOfficeCore.XMLElement(
                "mc:AlternateContent",
                [
                    ("xmlns:mc", OPCNamespaces.markupCompatibility),
                    ("xmlns:p159", OPCNamespaces.p159)
                ],
                elements: [
                    SwiftOfficeCore.XMLElement("mc:Choice", [("Requires", "p159")], elements: [choiceTransition]),
                    SwiftOfficeCore.XMLElement("mc:Fallback", [], elements: [fallbackTransition])
                ]
            )
        }

        usesP14Dur = true
        var effectChildren: [SwiftOfficeCore.XMLElement] = []
        switch transition.effect {
        case .none:
            break
        case .fade:
            let attrs: [(String, String)] = transition.throughBlack ? [("thruBlk", "1")] : []
            effectChildren.append(SwiftOfficeCore.XMLElement("p:fade", attrs))
        case .cut:
            let attrs: [(String, String)] = transition.throughBlack ? [("thruBlk", "1")] : []
            effectChildren.append(SwiftOfficeCore.XMLElement("p:cut", attrs))
        case .push:
            let attrs: [(String, String)] = transition.direction.map { [("dir", $0.rawValue)] } ?? []
            effectChildren.append(SwiftOfficeCore.XMLElement("p:push", attrs))
        case .wipe:
            let attrs: [(String, String)] = transition.direction.map { [("dir", $0.rawValue)] } ?? []
            effectChildren.append(SwiftOfficeCore.XMLElement("p:wipe", attrs))
        case .split:
            var attrs: [(String, String)] = []
            if let orient = transition.orientation { attrs.append(("orient", orient.rawValue)) }
            if let dir = transition.splitDirection { attrs.append(("dir", dir.rawValue)) }
            effectChildren.append(SwiftOfficeCore.XMLElement("p:split", attrs))
        case .dissolve:
            effectChildren.append(SwiftOfficeCore.XMLElement("p:dissolve"))
        case .morph:
            break
        }
        return SwiftOfficeCore.XMLElement("p:transition", baseAttrs(includeP14Dur: true), elements: effectChildren)
    }

    // MARK: - Slide Elements Serialization

    private mutating func serializePlaceholderConvenienceShape(
        id: Int,
        name: String,
        placeholder: PlaceholderDescriptor,
        frame: SlideFrame,
        plainText: String,
        inheritsLayoutGeometry: Bool,
        suppressBullets: Bool,
        slidePartPath: String
    ) -> SwiftOfficeCore.XMLElement {
        let paragraph = TextParagraph(
            runs: plainText.isEmpty ? [] : [TextRun(plainText)],
            style: ParagraphStyle(bullet: suppressBullets ? .none : .inherited)
        )
        if inheritsLayoutGeometry {
            let cNvPr = buildNonVisualDrawingProps(
                id: id,
                name: name,
                altText: nil,
                isDecorative: false,
                hyperlink: nil,
                partPath: slidePartPath
            )
            let cNvSpPr = SwiftOfficeCore.XMLElement("p:cNvSpPr", [], elements: [
                SwiftOfficeCore.XMLElement("a:spLocks", [("noGrp", "1")])
            ])
            let nvPr = SwiftOfficeCore.XMLElement("p:nvPr", [], elements: [serializePlaceholder(placeholder)])
            let paragraphEl = serializeParagraph(paragraph, partPath: slidePartPath)
            let txBody = SwiftOfficeCore.XMLElement("p:txBody", [], elements: [
                SwiftOfficeCore.XMLElement("a:bodyPr"),
                SwiftOfficeCore.XMLElement("a:lstStyle"),
                paragraphEl
            ])
            return SwiftOfficeCore.XMLElement("p:sp", [], elements: [
                SwiftOfficeCore.XMLElement("p:nvSpPr", [], elements: [cNvPr, cNvSpPr, nvPr]),
                SwiftOfficeCore.XMLElement("p:spPr"),
                txBody
            ])
        }

        let body = TextBody(paragraphs: [paragraph], insets: .defaultText, autofit: .none)
        let box = TextBox(
            body,
            frame: frame,
            fill: .none,
            name: name,
            placeholder: placeholder
        )
        return (try? serializeTextBox(box, id: id, slidePartPath: slidePartPath)) ?? SwiftOfficeCore.XMLElement("p:sp")
    }

    private mutating func serializeElement(
        _ element: SlideElement,
        nextShapeId: inout Int,
        slidePartPath: String,
        sourceSlidePartPath: String?,
        groupDepth: Int = 0
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        switch element {
        case .textBox(let tb):
            let id = nextShapeId
            nextShapeId += 1
            return try serializeTextBox(tb, id: id, slidePartPath: slidePartPath)

        case .shape(let shape):
            let id = nextShapeId
            nextShapeId += 1
            return try serializeAutoShape(shape, id: id, slidePartPath: slidePartPath)

        case .picture(let pic):
            let id = nextShapeId
            nextShapeId += 1
            return try serializePicture(pic, id: id, slidePartPath: slidePartPath)

        case .connector(let cxn):
            let id = nextShapeId
            nextShapeId += 1
            return serializeConnector(cxn, id: id)

        case .table(let tbl):
            let id = nextShapeId
            nextShapeId += 1
            return serializeTable(tbl, id: id, slidePartPath: slidePartPath)

        case .chart(let chartEl):
            let id = nextShapeId
            nextShapeId += 1
            return try serializeChart(chartEl, id: id, slidePartPath: slidePartPath)

        case .group(let grp):
            let nextDepth = groupDepth + 1
            if nextDepth > options.limits.maxXMLDepth {
                throw .securityLimitExceeded(
                    "Nested ShapeGroup depth (\(nextDepth)) exceeds limit of \(options.limits.maxXMLDepth)."
                )
            }
            let groupId = nextShapeId
            nextShapeId += 1
            return try serializeGroup(
                grp,
                id: groupId,
                nextShapeId: &nextShapeId,
                slidePartPath: slidePartPath,
                sourceSlidePartPath: sourceSlidePartPath,
                groupDepth: nextDepth
            )

        case .preserved(let preserved):
            return serializePreservedElement(
                preserved,
                nextShapeId: &nextShapeId,
                slidePartPath: slidePartPath,
                sourceSlidePartPath: sourceSlidePartPath
            )
        }
    }

    private mutating func serializeFill(
        _ fill: FillStyle,
        partPath: String
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        if case .picture(let asset, let crop) = fill {
            let cached = try embedImage(asset)
            let relId = package.addRelationship(
                from: partPath,
                type: OPCRelationshipTypes.image,
                target: OPCPackage.relativeTarget(to: cached.partPath, from: partPath)
            )
            var children: [SwiftOfficeCore.XMLElement] = [SwiftOfficeCore.XMLElement("a:blip", [("r:embed", relId)])]
            if !crop.isZero {
                children.append(SwiftOfficeCore.XMLElement("a:srcRect", [
                    ("l", String(Int((crop.leadingPercent * 1_000.0).rounded()))),
                    ("t", String(Int((crop.topPercent * 1_000.0).rounded()))),
                    ("r", String(Int((crop.trailingPercent * 1_000.0).rounded()))),
                    ("b", String(Int((crop.bottomPercent * 1_000.0).rounded())))
                ]))
            }
            children.append(SwiftOfficeCore.XMLElement("a:stretch", [], elements: [SwiftOfficeCore.XMLElement("a:fillRect")]))
            return SwiftOfficeCore.XMLElement("a:blipFill", [("dpi", "0"), ("rotWithShape", "1")], elements: children)
        }
        return DrawingMLXML.fill(fill)
    }

    private mutating func serializeTextBox(
        _ tb: TextBox,
        id: Int,
        slidePartPath: String
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let cNvPr = buildNonVisualDrawingProps(
            id: id,
            name: tb.name ?? "TextBox \(id)",
            altText: tb.altText,
            isDecorative: false,
            hyperlink: tb.hyperlink,
            partPath: slidePartPath
        )

        let cNvSpPr: SwiftOfficeCore.XMLElement
        let nvPr: SwiftOfficeCore.XMLElement
        if let ph = tb.placeholder {
            cNvSpPr = SwiftOfficeCore.XMLElement("p:cNvSpPr", [], elements: [SwiftOfficeCore.XMLElement("a:spLocks", [("noGrp", "1")])])
            nvPr = SwiftOfficeCore.XMLElement("p:nvPr", [], elements: [serializePlaceholder(ph)])
        } else {
            cNvSpPr = SwiftOfficeCore.XMLElement("p:cNvSpPr", [("txBox", "1")])
            nvPr = SwiftOfficeCore.XMLElement("p:nvPr")
        }

        let inheritsPlaceholderXfrm = tb.placeholder != nil && tb.frame == .zero && tb.rotation == .zero
        var spPrChildren: [SwiftOfficeCore.XMLElement] = []
        if !inheritsPlaceholderXfrm {
            spPrChildren.append(buildTransform2D(frame: tb.frame, rotation: tb.rotation))
            spPrChildren.append(
                SwiftOfficeCore.XMLElement("a:prstGeom", [("prst", "rect")], elements: [SwiftOfficeCore.XMLElement("a:avLst")])
            )
            spPrChildren.append(try serializeFill(tb.fill, partPath: slidePartPath))
        } else if tb.fill != .none {
            spPrChildren.append(try serializeFill(tb.fill, partPath: slidePartPath))
        }
        if let stroke = tb.stroke {
            spPrChildren.append(DrawingMLXML.line(stroke))
        }

        return SwiftOfficeCore.XMLElement("p:sp", [], elements: [
            SwiftOfficeCore.XMLElement("p:nvSpPr", [], elements: [cNvPr, cNvSpPr, nvPr]),
            SwiftOfficeCore.XMLElement("p:spPr", [], elements: spPrChildren),
            serializeTextBody(tb.text, tagName: "p:txBody", partPath: slidePartPath)
        ])
    }

    private mutating func serializeAutoShape(
        _ shape: AutoShape,
        id: Int,
        slidePartPath: String
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let cNvPr = buildNonVisualDrawingProps(
            id: id,
            name: shape.name ?? "Shape \(id)",
            altText: shape.altText,
            isDecorative: shape.isDecorative,
            hyperlink: shape.hyperlink,
            partPath: slidePartPath
        )

        let cNvSpPr: SwiftOfficeCore.XMLElement
        let nvPr: SwiftOfficeCore.XMLElement
        if let ph = shape.placeholder {
            cNvSpPr = SwiftOfficeCore.XMLElement("p:cNvSpPr", [], elements: [SwiftOfficeCore.XMLElement("a:spLocks", [("noGrp", "1")])])
            nvPr = SwiftOfficeCore.XMLElement("p:nvPr", [], elements: [serializePlaceholder(ph)])
        } else {
            cNvSpPr = SwiftOfficeCore.XMLElement("p:cNvSpPr")
            nvPr = SwiftOfficeCore.XMLElement("p:nvPr")
        }

        let avElements = shape.adjustments.keys.sorted().compactMap { key -> SwiftOfficeCore.XMLElement? in
            guard let val = shape.adjustments[key] else { return nil }
            return SwiftOfficeCore.XMLElement("a:gd", [("name", key), ("fmla", "val \(val)")])
        }
        let geomName = shape.geometry.ooxmlName.isEmpty ? "rect" : shape.geometry.ooxmlName

        let geomElement: SwiftOfficeCore.XMLElement
        if var customGeom = shape.customGeometry {
            if !shape.adjustments.isEmpty {
                var merged = customGeom.adjustValues
                for key in shape.adjustments.keys.sorted() {
                    if let val = shape.adjustments[key] {
                        if let idx = merged.firstIndex(where: { $0.name == key }) {
                            merged[idx] = GeometryGuide(name: key, formula: "val \(val)")
                        } else {
                            merged.append(GeometryGuide(name: key, formula: "val \(val)"))
                        }
                    }
                }
                customGeom.adjustValues = merged
            }
            geomElement = customGeom.toXMLElement(namespacePrefix: "a")
        } else {
            geomElement = SwiftOfficeCore.XMLElement("a:prstGeom", [("prst", geomName)], elements: [
                SwiftOfficeCore.XMLElement("a:avLst", [], elements: avElements)
            ])
        }

        let inheritsPlaceholderXfrm = shape.placeholder != nil
            && shape.frame == .zero
            && shape.rotation == .zero
            && !shape.isFlippedHorizontally
            && !shape.isFlippedVertically

        var spPrChildren: [SwiftOfficeCore.XMLElement] = []
        if !inheritsPlaceholderXfrm {
            spPrChildren.append(
                buildTransform2D(
                    frame: shape.frame,
                    rotation: shape.rotation,
                    flipH: shape.isFlippedHorizontally,
                    flipV: shape.isFlippedVertically
                )
            )
            spPrChildren.append(geomElement)
            spPrChildren.append(try serializeFill(shape.fill, partPath: slidePartPath))
        } else {
            if shape.customGeometry != nil || geomName != "rect" || !shape.adjustments.isEmpty {
                spPrChildren.append(geomElement)
            }
            if shape.fill != .none {
                spPrChildren.append(try serializeFill(shape.fill, partPath: slidePartPath))
            }
        }
        if let stroke = shape.stroke {
            spPrChildren.append(DrawingMLXML.line(stroke))
        }
        if let shadow = shape.shadow {
            spPrChildren.append(SwiftOfficeCore.XMLElement("a:effectLst", [], elements: [DrawingMLXML.outerShadow(shadow)]))
        }

        let txBodyElement: SwiftOfficeCore.XMLElement
        if let body = shape.text {
            txBodyElement = serializeTextBody(body, tagName: "p:txBody", partPath: slidePartPath)
        } else {
            txBodyElement = SwiftOfficeCore.XMLElement("p:txBody", [], elements: [
                SwiftOfficeCore.XMLElement("a:bodyPr", [("rtlCol", "0"), ("anchor", "ctr")]),
                SwiftOfficeCore.XMLElement("a:lstStyle"),
                SwiftOfficeCore.XMLElement("a:p", [], elements: [
                    SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
                ])
            ])
        }

        return SwiftOfficeCore.XMLElement("p:sp", [], elements: [
            SwiftOfficeCore.XMLElement("p:nvSpPr", [], elements: [cNvPr, cNvSpPr, nvPr]),
            SwiftOfficeCore.XMLElement("p:spPr", [], elements: spPrChildren),
            txBodyElement
        ])
    }

    private mutating func serializePicture(
        _ picture: Picture,
        id: Int,
        slidePartPath: String
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let cached = try embedImage(picture.image)
        let metadata = cached.metadata
        let inheritsPlaceholderXfrm = picture.placeholder != nil
            && picture.frame == .zero
            && picture.rotation == .zero

        let placedFrame: SlideFrame
        let computedCrop: ImageCrop
        if inheritsPlaceholderXfrm {
            placedFrame = .zero
            computedCrop = picture.crop
        } else {
            let orientedSize = (5...8).contains(metadata.exifOrientation)
                ? (width: metadata.pixelHeight, height: metadata.pixelWidth)
                : (width: metadata.pixelWidth, height: metadata.pixelHeight)
            (placedFrame, computedCrop) = ImageAsset.computePlacement(
                imageSize: orientedSize,
                dpi: (x: metadata.dpiX, y: metadata.dpiY),
                targetFrame: picture.frame,
                placement: picture.placement,
                manualCrop: picture.crop
            )
        }

        let relTarget = OPCPackage.relativeTarget(to: cached.partPath, from: slidePartPath)
        let embedRelId = package.addRelationship(
            from: slidePartPath,
            type: OPCRelationshipTypes.image,
            target: relTarget
        )

        let cNvPr = buildNonVisualDrawingProps(
            id: id,
            name: picture.name ?? "Picture \(id)",
            altText: picture.altText,
            isDecorative: picture.isDecorative,
            hyperlink: picture.hyperlink,
            partPath: slidePartPath
        )

        let nvPr: SwiftOfficeCore.XMLElement
        if let ph = picture.placeholder {
            nvPr = SwiftOfficeCore.XMLElement("p:nvPr", [], elements: [serializePlaceholder(ph)])
        } else {
            nvPr = SwiftOfficeCore.XMLElement("p:nvPr")
        }

        var blipChildren: [SwiftOfficeCore.XMLElement] = []
        if picture.opacityPercent < 100 {
            let amt = min(max(Int((picture.opacityPercent * 1_000.0).rounded()), 0), 100_000)
            blipChildren.append(SwiftOfficeCore.XMLElement("a:alphaModFix", [("amt", String(amt))]))
        }

        var blipFillChildren: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("a:blip", [("r:embed", embedRelId)], elements: blipChildren)
        ]

        if !computedCrop.isZero {
            var cropAttrs: [(String, String)] = []
            let l = Int((computedCrop.leadingPercent * 1_000.0).rounded())
            let t = Int((computedCrop.topPercent * 1_000.0).rounded())
            let r = Int((computedCrop.trailingPercent * 1_000.0).rounded())
            let b = Int((computedCrop.bottomPercent * 1_000.0).rounded())
            if l != 0 { cropAttrs.append(("l", String(l))) }
            if t != 0 { cropAttrs.append(("t", String(t))) }
            if r != 0 { cropAttrs.append(("r", String(r))) }
            if b != 0 { cropAttrs.append(("b", String(b))) }
            if !cropAttrs.isEmpty {
                blipFillChildren.append(SwiftOfficeCore.XMLElement("a:srcRect", cropAttrs))
            }
        }
        blipFillChildren.append(SwiftOfficeCore.XMLElement("a:stretch", [], elements: [SwiftOfficeCore.XMLElement("a:fillRect")]))

        let maskGeom = picture.maskGeometry.ooxmlName.isEmpty ? "rect" : picture.maskGeometry.ooxmlName
        var spPrChildren: [SwiftOfficeCore.XMLElement] = []
        if !inheritsPlaceholderXfrm {
            spPrChildren.append(buildTransform2D(frame: placedFrame, rotation: picture.rotation))
            spPrChildren.append(
                SwiftOfficeCore.XMLElement("a:prstGeom", [("prst", maskGeom)], elements: [SwiftOfficeCore.XMLElement("a:avLst")])
            )
        } else if maskGeom != "rect" {
            spPrChildren.append(
                SwiftOfficeCore.XMLElement("a:prstGeom", [("prst", maskGeom)], elements: [SwiftOfficeCore.XMLElement("a:avLst")])
            )
        }
        if let stroke = picture.stroke {
            spPrChildren.append(DrawingMLXML.line(stroke))
        }
        if let shadow = picture.shadow {
            spPrChildren.append(SwiftOfficeCore.XMLElement("a:effectLst", [], elements: [DrawingMLXML.outerShadow(shadow)]))
        }

        return SwiftOfficeCore.XMLElement("p:pic", [], elements: [
            SwiftOfficeCore.XMLElement("p:nvPicPr", [], elements: [
                cNvPr,
                SwiftOfficeCore.XMLElement("p:cNvPicPr", [], elements: [SwiftOfficeCore.XMLElement("a:picLocks", [("noChangeAspect", "1")])]),
                nvPr
            ]),
            SwiftOfficeCore.XMLElement("p:blipFill", [], elements: blipFillChildren),
            SwiftOfficeCore.XMLElement("p:spPr", [], elements: spPrChildren)
        ])
    }

    private func serializeConnector(_ cxn: Connector, id: Int) -> SwiftOfficeCore.XMLElement {
        let geom = cxn.presetGeometry.isEmpty ? "line" : cxn.presetGeometry
        let avElements = cxn.adjustments.keys.sorted().compactMap { key -> SwiftOfficeCore.XMLElement? in
            guard let val = cxn.adjustments[key] else { return nil }
            return SwiftOfficeCore.XMLElement("a:gd", [("name", key), ("fmla", "val \(val)")])
        }
        return SwiftOfficeCore.XMLElement("p:cxnSp", [], elements: [
            SwiftOfficeCore.XMLElement("p:nvCxnSpPr", [], elements: [
                SwiftOfficeCore.XMLElement("p:cNvPr", [("id", String(id)), ("name", cxn.name ?? "Connector \(id)")]),
                SwiftOfficeCore.XMLElement("p:cNvCxnSpPr"),
                SwiftOfficeCore.XMLElement("p:nvPr")
            ]),
            SwiftOfficeCore.XMLElement("p:spPr", [], elements: [
                buildTransform2D(
                    frame: cxn.frame,
                    rotation: cxn.rotation,
                    flipH: cxn.isFlippedHorizontally,
                    flipV: cxn.isFlippedVertically
                ),
                SwiftOfficeCore.XMLElement("a:prstGeom", [("prst", geom)], elements: [
                    SwiftOfficeCore.XMLElement("a:avLst", [], elements: avElements)
                ]),
                DrawingMLXML.line(cxn.stroke)
            ])
        ])
    }

    private mutating func serializeGroup(
        _ group: ShapeGroup,
        id: Int,
        nextShapeId: inout Int,
        slidePartPath: String,
        sourceSlidePartPath: String?,
        groupDepth: Int
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let cNvPr = buildNonVisualDrawingProps(
            id: id,
            name: group.name ?? "Group \(id)",
            altText: group.altText,
            isDecorative: false,
            hyperlink: nil,
            partPath: slidePartPath
        )

        let childSpace = group.childCoordinateFrame ?? group.frame
        var xfrmAttrs: [(String, String)] = []
        if group.rotation.sixtiethsOfDegree != 0 {
            xfrmAttrs.append(("rot", String(group.rotation.sixtiethsOfDegree)))
        }
        if group.isFlippedHorizontally {
            xfrmAttrs.append(("flipH", "1"))
        }
        if group.isFlippedVertically {
            xfrmAttrs.append(("flipV", "1"))
        }
        let xfrm = SwiftOfficeCore.XMLElement("a:xfrm", xfrmAttrs, elements: [
            SwiftOfficeCore.XMLElement("a:off", [("x", String(group.frame.x.emu)), ("y", String(group.frame.y.emu))]),
            SwiftOfficeCore.XMLElement(
                "a:ext",
                [("cx", String(max(0, group.frame.width.emu))), ("cy", String(max(0, group.frame.height.emu)))]
            ),
            SwiftOfficeCore.XMLElement("a:chOff", [("x", String(childSpace.x.emu)), ("y", String(childSpace.y.emu))]),
            SwiftOfficeCore.XMLElement(
                "a:chExt",
                [("cx", String(max(0, childSpace.width.emu))), ("cy", String(max(0, childSpace.height.emu)))]
            )
        ])

        var children: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("p:nvGrpSpPr", [], elements: [
                cNvPr,
                SwiftOfficeCore.XMLElement("p:cNvGrpSpPr"),
                SwiftOfficeCore.XMLElement("p:nvPr")
            ]),
            SwiftOfficeCore.XMLElement("p:grpSpPr", [], elements: [xfrm])
        ]

        for child in group.elements {
            children.append(
                try serializeElement(
                    child,
                    nextShapeId: &nextShapeId,
                    slidePartPath: slidePartPath,
                    sourceSlidePartPath: sourceSlidePartPath,
                    groupDepth: groupDepth
                )
            )
        }

        return SwiftOfficeCore.XMLElement("p:grpSp", [], elements: children)
    }

    // MARK: - Table Serialization

    private mutating func serializeTable(
        _ tableElement: TableElement,
        id: Int,
        slidePartPath: String
    ) -> SwiftOfficeCore.XMLElement {
        let table = tableElement.table
        let cNvPr = buildNonVisualDrawingProps(
            id: id,
            name: tableElement.name ?? "Table \(id)",
            altText: tableElement.altText,
            isDecorative: false,
            hyperlink: nil,
            partPath: slidePartPath
        )

        let gridModel = ResolvedTableGrid(table: table, maxColumns: 1_024)
        let inferredCols = max(1, gridModel.colCount)
        let resolvedWidths: [Length]
        if table.columnWidths.count >= inferredCols {
            resolvedWidths = Array(table.columnWidths.prefix(inferredCols))
        } else if table.columnWidths.isEmpty {
            let fallbackTotal = tableElement.frame.width.emu > 0 ? tableElement.frame.width : .inches(10)
            resolvedWidths = SlideTable.distributeWidth(fallbackTotal, across: inferredCols)
        } else {
            var padded = table.columnWidths
            let extraWidth = padded.last ?? .inches(1.5)
            while padded.count < inferredCols {
                padded.append(extraWidth)
            }
            resolvedWidths = padded
        }

        let colCount = resolvedWidths.count
        let rowCount = gridModel.rowCount

        var tblPrAttrs: [(String, String)] = []
        if table.hasHeaderRow { tblPrAttrs.append(("firstRow", "1")) }
        if table.hasBandedRows { tblPrAttrs.append(("bandRow", "1")) }
        if table.hasBandedColumns { tblPrAttrs.append(("bandCol", "1")) }

        var tblPrChildren: [SwiftOfficeCore.XMLElement] = []
        if let styleGUID = table.styleGUID, !styleGUID.isEmpty {
            tblPrChildren.append(SwiftOfficeCore.XMLElement("a:tableStyleId", text: styleGUID))
        }
        let tblPr = SwiftOfficeCore.XMLElement("a:tblPr", tblPrAttrs, elements: tblPrChildren)

        let tblGrid = SwiftOfficeCore.XMLElement(
            "a:tblGrid",
            [],
            elements: resolvedWidths.map { SwiftOfficeCore.XMLElement("a:gridCol", [("w", String(max(0, $0.emu)))]) }
        )

        var trElements: [SwiftOfficeCore.XMLElement] = []
        for r in 0..<rowCount {
            let rowHeight = max(0, table.rows[r].height.emu)
            var tcElements: [SwiftOfficeCore.XMLElement] = []
            let isHeaderRow = table.hasHeaderRow && r == 0

            for c in 0..<colCount {
                let slot: ResolvedTableGrid.Slot = c < gridModel.colCount ? gridModel.slots[r][c] : .empty
                switch slot {
                case .origin(let cell, let cSpan, let rSpan):
                    var tcAttrs: [(String, String)] = []
                    if rSpan > 1 { tcAttrs.append(("rowSpan", String(rSpan))) }
                    if cSpan > 1 { tcAttrs.append(("gridSpan", String(cSpan))) }

                    var adjustedBody = cell.text
                    if isHeaderRow, let hdrTextColor = table.headerTextColor {
                        for pIdx in adjustedBody.paragraphs.indices {
                            for rIdx in adjustedBody.paragraphs[pIdx].runs.indices
                            where adjustedBody.paragraphs[pIdx].runs[rIdx].style.color == nil {
                                adjustedBody.paragraphs[pIdx].runs[rIdx].style.color = hdrTextColor
                            }
                        }
                    }

                    let txBody = serializeTextBody(adjustedBody, tagName: "a:txBody", partPath: slidePartPath)
                    let tcPr = buildTableCellProperties(cell: cell, rowIndex: r, table: table)
                    tcElements.append(SwiftOfficeCore.XMLElement("a:tc", tcAttrs, elements: [txBody, tcPr]))

                case .continuation(let hMerge, let vMerge, let originCell):
                    var tcAttrs: [(String, String)] = []
                    if hMerge { tcAttrs.append(("hMerge", "1")) }
                    if vMerge { tcAttrs.append(("vMerge", "1")) }
                    let emptyTxBody = SwiftOfficeCore.XMLElement("a:txBody", [], elements: [
                        SwiftOfficeCore.XMLElement("a:bodyPr"),
                        SwiftOfficeCore.XMLElement("a:lstStyle"),
                        SwiftOfficeCore.XMLElement("a:p", [], elements: [
                            SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
                        ])
                    ])
                    let tcPr = buildTableCellProperties(cell: originCell, rowIndex: r, table: table)
                    tcElements.append(SwiftOfficeCore.XMLElement("a:tc", tcAttrs, elements: [emptyTxBody, tcPr]))

                case .empty:
                    let emptyCell = TableCell("")
                    let txBody = serializeTextBody(emptyCell.text, tagName: "a:txBody", partPath: slidePartPath)
                    let tcPr = buildTableCellProperties(cell: emptyCell, rowIndex: r, table: table)
                    tcElements.append(SwiftOfficeCore.XMLElement("a:tc", [], elements: [txBody, tcPr]))
                }
            }

            trElements.append(SwiftOfficeCore.XMLElement("a:tr", [("h", String(rowHeight))], elements: tcElements))
        }

        let totalWidthEmu = tableElement.frame.width.emu > 0
            ? tableElement.frame.width.emu
            : resolvedWidths.reduce(Int64(0)) { $0 + max(0, $1.emu) }
        let totalHeightEmu = tableElement.frame.height.emu > 0
            ? tableElement.frame.height.emu
            : table.totalHeight.emu

        let xfrm = SwiftOfficeCore.XMLElement("p:xfrm", [], elements: [
            SwiftOfficeCore.XMLElement("a:off", [("x", String(tableElement.frame.x.emu)), ("y", String(tableElement.frame.y.emu))]),
            SwiftOfficeCore.XMLElement("a:ext", [("cx", String(max(0, totalWidthEmu))), ("cy", String(max(0, totalHeightEmu)))])
        ])

        let tbl = SwiftOfficeCore.XMLElement("a:tbl", [], elements: [tblPr, tblGrid] + trElements)

        return SwiftOfficeCore.XMLElement("p:graphicFrame", [], elements: [
            SwiftOfficeCore.XMLElement("p:nvGraphicFramePr", [], elements: [
                cNvPr,
                SwiftOfficeCore.XMLElement("p:cNvGraphicFramePr", [], elements: [
                    SwiftOfficeCore.XMLElement("a:graphicFrameLocks", [("noGrp", "1")])
                ]),
                SwiftOfficeCore.XMLElement("p:nvPr")
            ]),
            xfrm,
            SwiftOfficeCore.XMLElement("a:graphic", [], elements: [
                SwiftOfficeCore.XMLElement("a:graphicData", [("uri", "http://schemas.openxmlformats.org/drawingml/2006/table")], elements: [tbl])
            ])
        ])
    }

    private func buildTableCellProperties(
        cell: TableCell,
        rowIndex: Int,
        table: SlideTable
    ) -> SwiftOfficeCore.XMLElement {
        let attrs: [(String, String)] = [
            ("marL", String(cell.insets.leading.emu)),
            ("marR", String(cell.insets.trailing.emu)),
            ("marT", String(cell.insets.top.emu)),
            ("marB", String(cell.insets.bottom.emu)),
            ("anchor", cell.verticalAnchor.rawValue)
        ]

        // Strict ECMA-376 CT_TableCellProperties child sequence: lnL -> lnR -> lnT -> lnB -> Fill
        var children: [SwiftOfficeCore.XMLElement] = []
        if let left = cell.borders.leading ?? table.gridBorder {
            children.append(DrawingMLXML.line(left, tagName: "a:lnL"))
        }
        if let right = cell.borders.trailing ?? table.gridBorder {
            children.append(DrawingMLXML.line(right, tagName: "a:lnR"))
        }
        if let top = cell.borders.top ?? table.gridBorder {
            children.append(DrawingMLXML.line(top, tagName: "a:lnT"))
        }
        if let bottom = cell.borders.bottom ?? table.gridBorder {
            children.append(DrawingMLXML.line(bottom, tagName: "a:lnB"))
        }

        if let explicitFill = cell.fill {
            children.append(DrawingMLXML.fill(explicitFill))
        } else if table.hasHeaderRow && rowIndex == 0, let headerFill = table.headerFill {
            children.append(SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [DrawingMLXML.color(headerFill)]))
        } else if table.hasBandedRows, let bandedFill = table.bandedRowFill {
            let isBandedRow = (table.hasHeaderRow ? rowIndex : rowIndex + 1) % 2 == 1
            if isBandedRow {
                children.append(SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [DrawingMLXML.color(bandedFill)]))
            }
        }

        return SwiftOfficeCore.XMLElement("a:tcPr", attrs, elements: children)
    }

    // MARK: - Chart Element Serialization

    private mutating func serializeChart(
        _ chartElement: ChartElement,
        id: Int,
        slidePartPath: String
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let chartPartPath = allocateAvailablePartPath(
            directory: "ppt/charts",
            prefix: "chart",
            ext: "xml",
            counter: &nextChartIndex
        )
        let workbookPartPath = allocateAvailablePartPath(
            directory: "ppt/embeddings",
            prefix: "Microsoft_Excel_Worksheet",
            ext: "xlsx",
            counter: &nextWorkbookIndex
        )

        let workbookData = try DrawingMLChartWorkbookCodec.buildWorkbookData(
            for: chartElement.chart,
            deterministicTimestamps: options.deterministicTimestamps,
            limits: options.limits
        )
        package.setBinaryPart(
            workbookPartPath,
            defaultExtensionType: (ext: "xlsx", mime: OPCContentTypes.xlsx),
            data: workbookData
        )

        let workbookRelId = package.addRelationship(
            from: chartPartPath,
            type: OPCRelationshipTypes.package,
            target: OPCPackage.relativeTarget(to: workbookPartPath, from: chartPartPath),
            preferredId: "rId1"
        )

        let chartDoc = DrawingMLChartWriter.buildChartDocument(
            for: chartElement.chart,
            workbookRelId: workbookRelId,
            defaultLanguage: defaultLanguage
        )
        try package.setXMLPart(chartPartPath, contentType: OPCContentTypes.chart, document: chartDoc)

        let slideChartRelId = package.addRelationship(
            from: slidePartPath,
            type: OPCRelationshipTypes.chart,
            target: OPCPackage.relativeTarget(to: chartPartPath, from: slidePartPath)
        )

        let cNvPr = buildNonVisualDrawingProps(
            id: id,
            name: chartElement.name ?? "Chart \(id)",
            altText: chartElement.altText,
            isDecorative: false,
            hyperlink: nil,
            partPath: slidePartPath
        )

        let widthEmu = chartElement.frame.width.emu > 0 ? chartElement.frame.width.emu : Length.inches(6).emu
        let heightEmu = chartElement.frame.height.emu > 0 ? chartElement.frame.height.emu : Length.inches(4).emu

        return SwiftOfficeCore.XMLElement("p:graphicFrame", [], elements: [
            SwiftOfficeCore.XMLElement("p:nvGraphicFramePr", [], elements: [
                cNvPr,
                SwiftOfficeCore.XMLElement("p:cNvGraphicFramePr"),
                SwiftOfficeCore.XMLElement("p:nvPr")
            ]),
            SwiftOfficeCore.XMLElement("p:xfrm", [], elements: [
                SwiftOfficeCore.XMLElement("a:off", [("x", String(chartElement.frame.x.emu)), ("y", String(chartElement.frame.y.emu))]),
                SwiftOfficeCore.XMLElement("a:ext", [("cx", String(max(0, widthEmu))), ("cy", String(max(0, heightEmu)))])
            ]),
            SwiftOfficeCore.XMLElement("a:graphic", [], elements: [
                SwiftOfficeCore.XMLElement("a:graphicData", [("uri", OPCNamespaces.chartML)], elements: [
                    SwiftOfficeCore.XMLElement(
                        "c:chart",
                        [
                            ("xmlns:c", OPCNamespaces.chartML),
                            ("xmlns:r", OPCNamespaces.relationships),
                            ("r:id", slideChartRelId)
                        ]
                    )
                ])
            ])
        ])
    }

    // MARK: - Preserved Element Serialization

    private mutating func serializePreservedElement(
        _ preserved: PreservedElement,
        nextShapeId: inout Int,
        slidePartPath: String,
        sourceSlidePartPath: String?
    ) -> SwiftOfficeCore.XMLElement {
        var relMap: [String: String] = [:]
        let baseSlide = OPCPackage.normalizePartPath(sourceSlidePartPath ?? slidePartPath)

        for rel in preserved.relationships {
            let finalTarget: String
            if rel.isExternal {
                finalTarget = rel.target
            } else {
                let absTarget: String
                if rel.target.hasPrefix("/") || rel.target.hasPrefix("ppt/") || rel.target.hasPrefix("customXml/") {
                    absTarget = OPCPackage.normalizePartPath(rel.target)
                } else {
                    absTarget = OPCPackage.resolveTarget(rel.target, relativeTo: baseSlide)
                }
                finalTarget = OPCPackage.relativeTarget(to: absTarget, from: slidePartPath)
            }
            let newId = package.addRelationship(
                from: slidePartPath,
                type: rel.type,
                target: finalTarget,
                isExternal: rel.isExternal
            )
            relMap[rel.oldId] = newId
        }

        var element = Self.remapRelationshipAttributes(in: preserved.xml, using: relMap)
        Self.reassignShapeIDs(in: &element, nextShapeId: &nextShapeId, overrideTopName: preserved.name)
        if let frame = preserved.frame {
            Self.applyTopLevelFrame(frame, to: &element)
        }
        return element
    }

    // MARK: - DrawingML Text Serialization

    private mutating func serializeTextBody(
        _ body: TextBody,
        tagName: String,
        partPath: String
    ) -> SwiftOfficeCore.XMLElement {
        var bodyPrAttrs: [(String, String)] = [
            ("vert", body.direction.rawValue),
            ("lIns", String(body.insets.leading.emu)),
            ("tIns", String(body.insets.top.emu)),
            ("rIns", String(body.insets.trailing.emu)),
            ("bIns", String(body.insets.bottom.emu)),
            ("wrap", body.wrapsText ? "square" : "none")
        ]
        if body.columnCount > 1 {
            bodyPrAttrs.append(("numCol", String(body.columnCount)))
            if body.columnSpacing.emu > 0 {
                bodyPrAttrs.append(("spcCol", String(body.columnSpacing.emu)))
            }
        }
        bodyPrAttrs.append(("rtlCol", "0"))
        bodyPrAttrs.append(("anchor", body.verticalAnchor.rawValue))

        let autofitElement: SwiftOfficeCore.XMLElement
        switch body.autofit {
        case .none:
            autofitElement = SwiftOfficeCore.XMLElement("a:noAutofit")
        case .shrinkText(let scalePct, let reductionPct):
            var autofitAttrs: [(String, String)] = []
            let clampedScale = min(max(scalePct, 1), 100)
            let clampedReduction = min(max(reductionPct, 0), 99)
            if clampedScale != 100 {
                autofitAttrs.append(("fontScale", String(clampedScale * 1_000)))
            }
            if clampedReduction != 0 {
                autofitAttrs.append(("lnSpcReduction", String(clampedReduction * 1_000)))
            }
            autofitElement = SwiftOfficeCore.XMLElement("a:normAutofit", autofitAttrs)
        case .resizeShapeToFitText:
            autofitElement = SwiftOfficeCore.XMLElement("a:spAutoFit")
        }

        let sourceParagraphs = body.paragraphs.isEmpty ? [TextParagraph(runs: [])] : body.paragraphs
        let paragraphElements = sourceParagraphs.map { p in
            serializeParagraph(p, partPath: partPath)
        }

        let children: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("a:bodyPr", bodyPrAttrs, elements: [autofitElement]),
            SwiftOfficeCore.XMLElement("a:lstStyle")
        ] + paragraphElements

        return SwiftOfficeCore.XMLElement(tagName, [], elements: children)
    }

    private mutating func serializeParagraph(
        _ paragraph: TextParagraph,
        partPath: String
    ) -> SwiftOfficeCore.XMLElement {
        var children: [SwiftOfficeCore.XMLElement] = []

        if let pPr = buildParagraphProperties(paragraph.style) {
            children.append(pPr)
        }

        for run in paragraph.runs {
            switch run.content {
            case .text(let rawText):
                let normalized = rawText
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
                if normalized.contains("\n") {
                    let segments = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                    for (segIdx, seg) in segments.enumerated() {
                        if segIdx > 0 {
                            let brPr = serializeRunProperties(
                                tagName: "a:rPr",
                                style: run.style,
                                hyperlink: nil,
                                partPath: partPath
                            )
                            children.append(SwiftOfficeCore.XMLElement("a:br", [], elements: [brPr]))
                        }
                        if !seg.isEmpty {
                            let rPr = serializeRunProperties(
                                tagName: "a:rPr",
                                style: run.style,
                                hyperlink: run.hyperlink,
                                partPath: partPath
                            )
                            children.append(SwiftOfficeCore.XMLElement("a:r", [], elements: [
                                rPr,
                                DrawingMLXML.textElement("a:t", text: seg)
                            ]))
                        }
                    }
                } else {
                    let rPr = serializeRunProperties(
                        tagName: "a:rPr",
                        style: run.style,
                        hyperlink: run.hyperlink,
                        partPath: partPath
                    )
                    children.append(SwiftOfficeCore.XMLElement("a:r", [], elements: [
                        rPr,
                        DrawingMLXML.textElement("a:t", text: normalized)
                    ]))
                }

            case .lineBreak:
                let brPr = serializeRunProperties(
                    tagName: "a:rPr",
                    style: run.style,
                    hyperlink: nil,
                    partPath: partPath
                )
                children.append(SwiftOfficeCore.XMLElement("a:br", [], elements: [brPr]))

            case .field(let kind, let fieldId, let displayText):
                let rPr = serializeRunProperties(
                    tagName: "a:rPr",
                    style: run.style,
                    hyperlink: run.hyperlink,
                    partPath: partPath
                )
                let guid = fieldId.isEmpty ? "{CF27C6D7-9666-7C43-ADF2-B63D97DB3ABE}" : fieldId
                children.append(SwiftOfficeCore.XMLElement(
                    "a:fld",
                    [("id", guid), ("type", kind.ooxmlType)],
                    elements: [
                        rPr,
                        DrawingMLXML.textElement("a:t", text: displayText)
                    ]
                ))
            }
        }

        let endStyle = paragraph.endParagraphStyle ?? paragraph.runs.last?.style ?? TextStyle()
        children.append(
            serializeRunProperties(
                tagName: "a:endParaRPr",
                style: endStyle,
                hyperlink: nil,
                partPath: partPath
            )
        )

        return SwiftOfficeCore.XMLElement("a:p", [], elements: children)
    }

    private func buildParagraphProperties(_ style: ParagraphStyle) -> SwiftOfficeCore.XMLElement? {
        var attrs: [(String, String)] = []
        let clampedLevel = min(max(style.indentLevel, 0), 8)

        switch style.bullet {
        case .character, .numbered:
            let hanging: Int64 = 228_600
            let step: Int64 = 342_900
            attrs.append(("marL", String(hanging + Int64(clampedLevel) * step)))
            attrs.append(("indent", String(-hanging)))
            if clampedLevel > 0 {
                attrs.append(("lvl", String(clampedLevel)))
            }
        case .none:
            if clampedLevel > 0 {
                attrs.append(("marL", String(Int64(clampedLevel) * 342_900)))
                attrs.append(("lvl", String(clampedLevel)))
            }
        case .inherited:
            if clampedLevel > 0 {
                attrs.append(("lvl", String(clampedLevel)))
            }
        }

        if let alignment = style.alignment {
            attrs.append(("algn", alignment.rawValue))
        }
        if style.isRightToLeft {
            attrs.append(("rtl", "1"))
        }

        // Strict ECMA-376 CT_TextParagraphProperties sequence: lnSpc -> spcBef -> spcAft -> buFont -> buNone/buChar/buAutoNum
        var children: [SwiftOfficeCore.XMLElement] = []
        if let lineMult = style.lineSpacingMultiple, lineMult.isFinite, lineMult > 0 {
            let pct = clampedInt(lineMult * 100_000.0, min: 1, max: 13_200_000, fallback: 100_000)
            children.append(SwiftOfficeCore.XMLElement("a:lnSpc", [], elements: [
                SwiftOfficeCore.XMLElement("a:spcPct", [("val", String(pct))])
            ]))
        }
        if let bef = style.spaceBeforePoints, bef.isFinite, bef >= 0 {
            let pts = clampedInt(bef * 100.0, min: 0, max: 158_400)
            children.append(SwiftOfficeCore.XMLElement("a:spcBef", [], elements: [
                SwiftOfficeCore.XMLElement("a:spcPts", [("val", String(pts))])
            ]))
        }
        if let aft = style.spaceAfterPoints, aft.isFinite, aft >= 0 {
            let pts = clampedInt(aft * 100.0, min: 0, max: 158_400)
            children.append(SwiftOfficeCore.XMLElement("a:spcAft", [], elements: [
                SwiftOfficeCore.XMLElement("a:spcPts", [("val", String(pts))])
            ]))
        }

        switch style.bullet {
        case .inherited:
            break
        case .none:
            children.append(SwiftOfficeCore.XMLElement("a:buNone"))
        case .character(let ch, let font):
            if let font, !font.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                children.append(SwiftOfficeCore.XMLElement("a:buFont", [("typeface", font)]))
            }
            let scalarChar = ch.isEmpty ? "•" : String(ch.prefix(1))
            children.append(SwiftOfficeCore.XMLElement("a:buChar", [("char", scalarChar)]))
        case .numbered(let scheme, let startAt):
            let cleanScheme = scheme.isEmpty ? "arabicPeriod" : scheme
            var numAttrs: [(String, String)] = [("type", cleanScheme)]
            if startAt > 1 {
                numAttrs.append(("startAt", String(startAt)))
            }
            children.append(SwiftOfficeCore.XMLElement("a:buAutoNum", numAttrs))
        }

        guard !attrs.isEmpty || !children.isEmpty else {
            return nil
        }
        return SwiftOfficeCore.XMLElement("a:pPr", attrs, elements: children)
    }

    private mutating func serializeRunProperties(
        tagName: String,
        style: TextStyle,
        hyperlink: SlideHyperlink?,
        partPath: String
    ) -> SwiftOfficeCore.XMLElement {
        var attrs: [(String, String)] = []
        if style.isKumimoji {
            attrs.append(("kumimoji", "1"))
        }
        let lang = (style.language?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? defaultLanguage
        attrs.append(("lang", lang))

        if let fontSize = style.fontSize, fontSize.isFinite, fontSize > 0 {
            let hundredths = clampedInt(fontSize * 100.0, min: 100, max: 400_000, fallback: 1_800)
            attrs.append(("sz", String(hundredths)))
        }
        if let isBold = style.isBold {
            attrs.append(("b", isBold ? "1" : "0"))
        }
        if let isItalic = style.isItalic {
            attrs.append(("i", isItalic ? "1" : "0"))
        }
        if let isUnderlined = style.isUnderlined {
            attrs.append(("u", isUnderlined ? "sng" : "none"))
        }
        if let isStrikethrough = style.isStrikethrough {
            attrs.append(("strike", isStrikethrough ? "sngStrike" : "noStrike"))
        }
        if let spc = style.characterSpacingPoints, spc.isFinite {
            attrs.append(("spc", String(clampedInt(spc * 100.0, min: -400_000, max: 400_000))))
        }
        if let baseline = style.baselineOffsetPercent, baseline.isFinite, baseline != 0 {
            let baseVal = clampedInt(baseline * 1_000.0, min: -100_000, max: 100_000)
            if baseVal != 0 {
                attrs.append(("baseline", String(baseVal)))
            }
        }
        attrs.append(("dirty", "0"))

        // Strict ECMA-376 CT_TextCharacterProperties sequence:
        // ln -> fill -> effects -> highlight -> underline -> latin -> ea -> cs -> sym -> hlinkClick
        var children: [SwiftOfficeCore.XMLElement] = []
        if let color = style.color {
            children.append(SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [DrawingMLXML.color(color)]))
        }
        if let highlight = style.highlight {
            children.append(SwiftOfficeCore.XMLElement("a:highlight", [], elements: [DrawingMLXML.color(highlight)]))
        }

        // CRITICAL: Emit a:latin / a:ea / a:cs / a:sym ONLY when non-empty typeface is present!
        if let latin = style.fonts.latin?.trimmingCharacters(in: .whitespacesAndNewlines), !latin.isEmpty {
            children.append(SwiftOfficeCore.XMLElement("a:latin", [("typeface", latin)]))
        }
        if let ea = style.fonts.eastAsian?.trimmingCharacters(in: .whitespacesAndNewlines), !ea.isEmpty {
            children.append(SwiftOfficeCore.XMLElement("a:ea", [("typeface", ea)]))
        }
        if let cs = style.fonts.complexScript?.trimmingCharacters(in: .whitespacesAndNewlines), !cs.isEmpty {
            children.append(SwiftOfficeCore.XMLElement("a:cs", [("typeface", cs)]))
        }
        if let sym = style.fonts.symbol?.trimmingCharacters(in: .whitespacesAndNewlines), !sym.isEmpty {
            children.append(SwiftOfficeCore.XMLElement("a:sym", [("typeface", sym)]))
        }

        if let hyperlink, let hlinkElement = serializeHyperlink(hyperlink, from: partPath) {
            children.append(hlinkElement)
        }

        return SwiftOfficeCore.XMLElement(tagName, attrs, elements: children)
    }

    // MARK: - Media Deduplication & Common Shape Helpers

    private mutating func embedImage(_ asset: ImageAsset) throws(OfficeError) -> CachedMedia {
        let inputHash = asset.sha256Hex
        if let existing = mediaByInputHash[inputHash] {
            return existing
        }

        let embeddedAsset: ImageAsset
        let metadata: ImageMetadata
        if options.normalizeImages {
            let normalized = try asset.normalizedForEmbedding(limits: options.limits)
            embeddedAsset = normalized.asset
            metadata = normalized.metadata
        } else {
            metadata = try asset.inspectMetadata(limits: options.limits)
            embeddedAsset = asset
        }

        let normalizedHash: String
        if !options.normalizeImages || embeddedAsset.data == asset.data {
            normalizedHash = inputHash
        } else {
            normalizedHash = embeddedAsset.sha256Hex
        }
        let dedupKey = "\(normalizedHash):\(metadata.format.rawValue)"
        if let deduplicated = mediaPartByNormalizedKey[dedupKey] {
            mediaByInputHash[inputHash] = deduplicated
            return deduplicated
        }

        if !didHashPreservedMedia && !preservedMediaPaths.isEmpty {
            didHashPreservedMedia = true
            for path in preservedMediaPaths where package.hasPart(path) {
                if let bytes = package.partData(path) {
                    let sha = SHA256Hasher.hashHex(bytes)
                    if preservedMediaPathByHash[sha] == nil {
                        preservedMediaPathByHash[sha] = path
                    }
                }
            }
        }

        if let preservedPath = preservedMediaPathByHash[normalizedHash],
           package.hasPart(preservedPath) {
            let cached = CachedMedia(partPath: preservedPath, metadata: metadata)
            mediaByInputHash[inputHash] = cached
            mediaPartByNormalizedKey[dedupKey] = cached
            return cached
        }

        let ext = metadata.format.fileExtension
        let mediaPartPath = allocateAvailablePartPath(
            directory: "ppt/media",
            prefix: "image",
            ext: ext,
            counter: &nextImageIndex
        )
        package.setBinaryPart(
            mediaPartPath,
            defaultExtensionType: (ext: ext, mime: metadata.format.mimeType),
            data: embeddedAsset.data
        )

        let cached = CachedMedia(partPath: mediaPartPath, metadata: metadata)
        mediaByInputHash[inputHash] = cached
        mediaPartByNormalizedKey[dedupKey] = cached
        return cached
    }

    private func allocateAvailablePartPath(
        directory: String,
        prefix: String,
        ext: String,
        counter: inout Int
    ) -> String {
        while true {
            let candidate = "\(directory)/\(prefix)\(counter).\(ext)"
            counter += 1
            if !package.hasPart(candidate) {
                return candidate
            }
        }
    }

    private mutating func buildNonVisualDrawingProps(
        id: Int,
        name: String,
        altText: String?,
        isDecorative: Bool,
        hyperlink: SlideHyperlink?,
        partPath: String
    ) -> SwiftOfficeCore.XMLElement {
        var attrs: [(String, String)] = [
            ("id", String(id)),
            ("name", name)
        ]
        if let altText, !altText.isEmpty {
            attrs.append(("descr", altText))
        }

        var children: [SwiftOfficeCore.XMLElement] = []
        if let hyperlink, let hlinkElement = serializeHyperlink(hyperlink, from: partPath) {
            children.append(hlinkElement)
        }
        if isDecorative {
            children.append(
                SwiftOfficeCore.XMLElement("a:extLst", [], elements: [
                    SwiftOfficeCore.XMLElement("a:ext", [("uri", "{C183D7F6-B498-43B3-948B-1728B52AA6E4}")], elements: [
                        SwiftOfficeCore.XMLElement(
                            "adec:decorative",
                            [("xmlns:adec", OPCNamespaces.adec), ("val", "1")]
                        )
                    ])
                ])
            )
        }

        return SwiftOfficeCore.XMLElement("p:cNvPr", attrs, elements: children)
    }

    private mutating func serializeHyperlink(
        _ hyperlink: SlideHyperlink,
        from partPath: String
    ) -> SwiftOfficeCore.XMLElement? {
        func makeClick(rId: String?, action: String?, tooltip: String?) -> SwiftOfficeCore.XMLElement {
            var attrs: [(String, String)] = []
            if let rId {
                attrs.append(("r:id", rId))
            }
            if let action {
                attrs.append(("action", action))
            }
            if let tooltip, !tooltip.isEmpty {
                attrs.append(("tooltip", tooltip))
            }
            return SwiftOfficeCore.XMLElement("a:hlinkClick", attrs)
        }

        switch hyperlink {
        case .url(let urlString, let tooltip):
            guard !urlString.isEmpty else { return nil }
            let rId = package.addRelationship(
                from: partPath,
                type: OPCRelationshipTypes.hyperlink,
                target: urlString,
                isExternal: true
            )
            return makeClick(rId: rId, action: nil, tooltip: tooltip)

        case .slide(let targetSlideID, let tooltip):
            guard let targetIdx = slideIndexByID[targetSlideID] else { return nil }
            let targetPart = "ppt/slides/slide\(targetIdx + 1).xml"
            let relTarget = OPCPackage.relativeTarget(to: targetPart, from: partPath)
            let rId = package.addRelationship(
                from: partPath,
                type: OPCRelationshipTypes.slide,
                target: relTarget
            )
            return makeClick(rId: rId, action: "ppaction://hlinksldjump", tooltip: tooltip)

        case .nextSlide(let tooltip):
            return makeClick(rId: nil, action: "ppaction://hlinkshowjump?jump=nextslide", tooltip: tooltip)
        case .previousSlide(let tooltip):
            return makeClick(rId: nil, action: "ppaction://hlinkshowjump?jump=previousslide", tooltip: tooltip)
        case .firstSlide(let tooltip):
            return makeClick(rId: nil, action: "ppaction://hlinkshowjump?jump=firstslide", tooltip: tooltip)
        case .lastSlide(let tooltip):
            return makeClick(rId: nil, action: "ppaction://hlinkshowjump?jump=lastslide", tooltip: tooltip)
        }
    }

    private func buildTransform2D(
        frame: SlideFrame,
        rotation: RotationAngle,
        flipH: Bool = false,
        flipV: Bool = false
    ) -> SwiftOfficeCore.XMLElement {
        var attrs: [(String, String)] = []
        if rotation.sixtiethsOfDegree != 0 {
            attrs.append(("rot", String(rotation.sixtiethsOfDegree)))
        }
        if flipH {
            attrs.append(("flipH", "1"))
        }
        if flipV {
            attrs.append(("flipV", "1"))
        }
        return SwiftOfficeCore.XMLElement("a:xfrm", attrs, elements: [
            SwiftOfficeCore.XMLElement("a:off", [("x", String(frame.x.emu)), ("y", String(frame.y.emu))]),
            SwiftOfficeCore.XMLElement("a:ext", [("cx", String(max(0, frame.width.emu))), ("cy", String(max(0, frame.height.emu)))])
        ])
    }

    private func serializePlaceholder(_ ph: PlaceholderDescriptor) -> SwiftOfficeCore.XMLElement {
        var attrs: [(String, String)] = []
        if let type = ph.type, !type.isEmpty {
            attrs.append(("type", type))
        }
        if let orient = ph.orientation, !orient.isEmpty {
            attrs.append(("orient", orient))
        }
        if let sz = ph.size, !sz.isEmpty {
            attrs.append(("sz", sz))
        }
        if let idx = ph.index {
            attrs.append(("idx", String(idx)))
        }
        return SwiftOfficeCore.XMLElement("p:ph", attrs)
    }

    // MARK: - Preserved XML Helpers

    private static func isTransitionPreservedNode(_ node: SwiftOfficeCore.XMLElement) -> Bool {
        if node.localName == "transition" {
            return true
        }
        if node.localName == "AlternateContent" {
            let choiceHasTransition = node.firstChild(localName: "Choice")?.firstChild(localName: "transition") != nil
            let fallbackHasTransition = node.firstChild(localName: "Fallback")?.firstChild(localName: "transition") != nil
            return choiceHasTransition || fallbackHasTransition
        }
        return false
    }

    private static func hasTitlePlaceholder(in elements: [SlideElement]) -> Bool {
        for element in elements {
            let ph: PlaceholderDescriptor?
            switch element {
            case .textBox(let v): ph = v.placeholder
            case .shape(let v): ph = v.placeholder
            case .picture(let v): ph = v.placeholder
            default: ph = nil
            }
            if let type = ph?.type, type == "title" || type == "ctrTitle" {
                return true
            }
        }
        return false
    }

    private static func hasSubtitlePlaceholder(in elements: [SlideElement]) -> Bool {
        for element in elements {
            let ph: PlaceholderDescriptor?
            switch element {
            case .textBox(let v): ph = v.placeholder
            case .shape(let v): ph = v.placeholder
            case .picture(let v): ph = v.placeholder
            default: ph = nil
            }
            if ph?.index == 1 || ph?.type == "subTitle" {
                return true
            }
        }
        return false
    }

    private static func remapRelationshipAttributes(
        in element: SwiftOfficeCore.XMLElement,
        using map: [String: String]
    ) -> SwiftOfficeCore.XMLElement {
        guard !map.isEmpty else { return element }
        var updated = element
        for idx in updated.attributes.indices {
            let attr = updated.attributes[idx]
            if attr.prefix == "r", let replacement = map[attr.value] {
                updated.attributes[idx].value = replacement
            }
        }
        updated.children = updated.children.map { child in
            switch child {
            case .text(let s):
                return .text(s)
            case .element(let el):
                return .element(remapRelationshipAttributes(in: el, using: map))
            }
        }
        return updated
    }

    private static func reassignShapeIDs(
        in element: inout SwiftOfficeCore.XMLElement,
        nextShapeId: inout Int,
        overrideTopName: String?
    ) {
        var didAssignTop = false
        func visit(_ el: inout SwiftOfficeCore.XMLElement) {
            if el.localName == "cNvPr" {
                let assignedId = nextShapeId
                nextShapeId += 1
                el[attribute: "id"] = String(assignedId)
                if !didAssignTop {
                    didAssignTop = true
                    if let overrideTopName {
                        el[attribute: "name"] = overrideTopName
                    }
                }
            }
            for idx in el.children.indices {
                if case .element(var child) = el.children[idx] {
                    visit(&child)
                    el.children[idx] = .element(child)
                }
            }
        }
        visit(&element)
    }

    private static func applyTopLevelFrame(_ frame: SlideFrame, to element: inout SwiftOfficeCore.XMLElement) {
        func updateXfrm(_ xfrm: inout SwiftOfficeCore.XMLElement) {
            for idx in xfrm.children.indices {
                if case .element(var child) = xfrm.children[idx] {
                    if child.localName == "off" {
                        child[attribute: "x"] = String(frame.x.emu)
                        child[attribute: "y"] = String(frame.y.emu)
                        xfrm.children[idx] = .element(child)
                    } else if child.localName == "ext" {
                        child[attribute: "cx"] = String(max(0, frame.width.emu))
                        child[attribute: "cy"] = String(max(0, frame.height.emu))
                        xfrm.children[idx] = .element(child)
                    }
                }
            }
        }

        for idx in element.children.indices {
            if case .element(var child) = element.children[idx] {
                if child.localName == "xfrm" {
                    updateXfrm(&child)
                    element.children[idx] = .element(child)
                    return
                }
                if child.localName == "spPr" || child.localName == "grpSpPr" {
                    for subIdx in child.children.indices {
                        if case .element(var sub) = child.children[subIdx], sub.localName == "xfrm" {
                            updateXfrm(&sub)
                            child.children[subIdx] = .element(sub)
                            element.children[idx] = .element(child)
                            return
                        }
                    }
                }
            }
        }
    }

    private static func isIndexedPartOrRels(_ path: String, directory: String, prefix: String, ext: String) -> Bool {
        indexedPartOwner(path, directory: directory, prefix: prefix, ext: ext) != nil
    }

    private static func indexedPartOwner(_ path: String, directory: String, prefix: String, ext: String) -> String? {
        let directPrefix = "\(directory)/\(prefix)"
        if path.hasPrefix(directPrefix), path.hasSuffix(ext) {
            let middle = path.dropFirst(directPrefix.count).dropLast(ext.count)
            if !middle.isEmpty, middle.allSatisfy(\.isNumber) {
                return path
            }
        }
        let relsPrefix = "\(directory)/_rels/\(prefix)"
        let relsSuffix = "\(ext).rels"
        if path.hasPrefix(relsPrefix), path.hasSuffix(relsSuffix) {
            let middle = path.dropFirst(relsPrefix.count).dropLast(relsSuffix.count)
            if !middle.isEmpty, middle.allSatisfy(\.isNumber) {
                return "\(directory)/\(prefix)\(middle)\(ext)"
            }
        }
        return nil
    }

    private static func extractTrailingNumber(in path: String, directory: String, prefix: String) -> Int? {
        let fullPrefix = "\(directory)\(prefix)"
        guard path.hasPrefix(fullPrefix) else { return nil }
        let remainder = path.dropFirst(fullPrefix.count)
        let digits = remainder.prefix(while: \.isNumber)
        guard !digits.isEmpty else { return nil }
        return Int(digits)
    }
}
