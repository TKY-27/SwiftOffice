import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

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
        try SharedAtomicFileWriter.write(archiveData, to: destinationURL)
    }
}

// MARK: - Package Serializer

struct PackageSerializer {
    static let commentAuthorsRelType =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/commentAuthors"
    static let commentsRelType =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/comments"
    static let videoRelType =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/video"
    static let audioRelType =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/audio"
    static let office2007MediaRelType =
        "http://schemas.microsoft.com/office/2007/relationships/media"
    static let p14MediaExtURI = "{DAA4B4D4-6D71-4841-9C94-3DE7FCFB9230}"
    static let commentAuthorsContentType =
        "application/vnd.openxmlformats-officedocument.presentationml.commentAuthors+xml"
    static let commentsContentType =
        "application/vnd.openxmlformats-officedocument.presentationml.comments+xml"
    static let deterministicEpochDate = Date(timeIntervalSince1970: 315_532_800)

    struct CachedMedia {
        let partPath: String
        let metadata: ImageMetadata
    }

    struct AuthorKey: Hashable {
        let name: String
        let initials: String
    }

    let presentation: Presentation
    let options: WriteOptions
    let defaultLanguage: String
    let resolvedNumericSlideIDs: [UInt32]
    let slideIndexByID: [SlideID: Int]
    let outputSlidePathBySourcePath: [String: String]
    let plannedSlidePaths: Set<String>
    let hasImportedSourceSlidePaths: Bool

    var package = OPCPackage()
    var presRelRemap: [String: String] = [:]
    var mediaByInputHash: [String: CachedMedia] = [:]
    var mediaPartByNormalizedKey: [String: CachedMedia] = [:]
    var binaryMediaPartByHash: [String: String] = [:]
    var preservedMediaPaths: [String] = []
    var preservedMediaPathByHash: [String: String] = [:]
    var didHashPreservedMedia = false

    var nextImageIndex = 1
    var nextMediaIndex = 1
    var nextChartIndex = 1
    var nextWorkbookIndex = 1
    var nextThemeIndex = 2

    init(presentation: Presentation, options: WriteOptions) {
        self.presentation = presentation
        self.options = options
        let trimmedLang = presentation.defaultLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        self.defaultLanguage = trimmedLang.isEmpty ? "en-US" : trimmedLang
        let numericIDs = Presentation.resolveNumericSlideIDs(for: presentation.slides)
        self.resolvedNumericSlideIDs = numericIDs

        var map: [SlideID: Int] = [:]
        var slidePathMap: [String: String] = [:]
        var plannedSlides: Set<String> = []
        var sawSourcePath = false

        for (idx, slide) in presentation.slides.enumerated() {
            if map[slide.id] == nil {
                map[slide.id] = idx
            }
            let outPath = "/ppt/slides/slide\(idx + 1).xml"
            plannedSlides.insert(outPath)
            if let src = slide.sourcePartPath {
                sawSourcePath = true
                let normSrc = OPCPackage.normalizePartPath(src)
                if slidePathMap[normSrc] == nil {
                    slidePathMap[normSrc] = outPath
                }
            }
        }
        for (idx, slide) in presentation.slides.enumerated()
        where Presentation.explicitNumericSlideID(slide.id) == nil {
            let assignedID = SlideID("slide-\(numericIDs[idx])")
            if map[assignedID] == nil {
                map[assignedID] = idx
            }
        }
        self.slideIndexByID = map
        self.outputSlidePathBySourcePath = slidePathMap
        self.plannedSlidePaths = plannedSlides
        self.hasImportedSourceSlidePaths = sawSourcePath
    }

    func resolveOutputPartPath(_ normalizedTarget: String, fallbackSlidePath: String? = nil) -> String? {
        if normalizedTarget.hasPrefix("/ppt/slides/") {
            if let mapped = outputSlidePathBySourcePath[normalizedTarget] {
                return mapped
            }
            if !hasImportedSourceSlidePaths && plannedSlidePaths.contains(normalizedTarget) {
                return normalizedTarget
            }
            return fallbackSlidePath
        }
        return normalizedTarget
    }
}

// MARK: - Top-Level Package Assembly & Master Hydration

extension PackageSerializer {
    mutating func serialize() throws(OfficeError) -> Data {
        try enforceSecurityLimits()

        let hasAnyNotes = presentation.slides.contains { $0.notes != nil }
        let presentationPart = "ppt/presentation.xml"

        var slideMasterRelIds: [String] = []
        var notesMasterRelId: String?
        var notesMasterPartPath = "ppt/notesMasters/notesMaster1.xml"
        var handoutMasterRelId: String?

        if let store = presentation.preservedStore {
            let outcome = try hydratePreservedStore(store)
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
            notesMasterRelId = try emitFallbackNotesMaster(
                notesMasterPartPath: notesMasterPartPath, presentationPart: presentationPart
            )
        }

        let slideRelIds = try serializeAllSlidesAndComments(
            presentationPart: presentationPart, notesMasterPartPath: notesMasterPartPath
        )
        try ensureStandardPresentationSupportParts(presentationPart: presentationPart)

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

        try writeRootRelationshipsAndDocumentProperties(presentationPart: presentationPart)
        pruneUnreachableParts()

        return try package.serialize(
            deterministicTimestamps: options.deterministicTimestamps,
            limits: options.limits
        )
    }

    private mutating func pruneUnreachableParts() {
        var reachableLower: Set<String> = []
        var queue: [String] = []

        for rootKey in ["", "/"] {
            for rel in package.relationships(for: rootKey) where !rel.isExternal {
                let target = OPCPackage.resolveTarget(rel.target, relativeTo: "")
                if reachableLower.insert(target.lowercased()).inserted {
                    queue.append(target)
                }
            }
        }
        for rawPath in package.partPaths {
            let norm = OPCPackage.normalizePartPath(rawPath)
            if norm.hasPrefix("/docProps/") || norm.hasPrefix("/_xmlsignatures/") {
                if reachableLower.insert(norm.lowercased()).inserted {
                    queue.append(norm)
                }
            }
        }

        var head = 0
        while head < queue.count {
            let current = queue[head]
            head += 1
            for rel in package.relationships(for: current) where !rel.isExternal {
                let target = OPCPackage.resolveTarget(rel.target, relativeTo: current)
                if reachableLower.insert(target.lowercased()).inserted {
                    queue.append(target)
                }
            }
        }

        for rawPath in package.partPaths {
            let norm = OPCPackage.normalizePartPath(rawPath)
            if norm.caseInsensitiveCompare("/[Content_Types].xml") == .orderedSame || norm.hasSuffix(".rels") {
                continue
            }
            if !reachableLower.contains(norm.lowercased()) {
                package.removePart(norm)
            }
        }
    }

    private mutating func emitFallbackNotesMaster(
        notesMasterPartPath: String,
        presentationPart: String
    ) throws(OfficeError) -> String {
        let notesThemePath = "ppt/theme/theme\(nextThemeIndex).xml"
        nextThemeIndex += 1
        let notesTheme = Theme(
            name: "Office Theme", palette: ThemePalette(),
            fonts: presentation.theme.fonts, usesDarkMasterBackground: false
        )
        try package.setXMLPart(
            notesThemePath, contentType: OPCContentTypes.theme,
            document: ThemeAndMasterSerializer.buildThemeDocument(notesTheme)
        )
        try package.setXMLPart(
            notesMasterPartPath, contentType: OPCContentTypes.notesMaster,
            document: ThemeAndMasterSerializer.buildNotesMasterDocument(defaultLanguage: defaultLanguage)
        )
        package.addRelationship(
            from: notesMasterPartPath, type: OPCRelationshipTypes.theme,
            target: OPCPackage.relativeTarget(to: notesThemePath, from: notesMasterPartPath), preferredId: "rId1"
        )
        return package.addRelationship(
            from: presentationPart, type: OPCRelationshipTypes.notesMaster,
            target: OPCPackage.relativeTarget(to: notesMasterPartPath, from: presentationPart)
        )
    }

    private mutating func serializeAllSlidesAndComments(
        presentationPart: String,
        notesMasterPartPath: String
    ) throws(OfficeError) -> [String] {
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

        var slideRelIds: [String] = []
        var nextNotesIndex = 1
        var nextCommentsIndex = 1
        for (index, slide) in presentation.slides.enumerated() {
            let slidePartPath = "ppt/slides/slide\(index + 1).xml"
            let sldRelId = package.addRelationship(
                from: presentationPart, type: OPCRelationshipTypes.slide,
                target: OPCPackage.relativeTarget(to: slidePartPath, from: presentationPart)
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
                slide, index: index, slidePartPath: slidePartPath,
                notesPartPath: notesPartPath, notesMasterPartPath: notesMasterPartPath,
                commentsPartPath: commentsPartPath, authorIDByKey: authorIDByKey,
                orderedAuthors: &orderedAuthors
            )
        }

        if !orderedAuthors.isEmpty {
            try emitCommentAuthorsPart(orderedAuthors, presentationPart: presentationPart)
        }
        return slideRelIds
    }

    private mutating func emitCommentAuthorsPart(
        _ orderedAuthors: [(id: Int, name: String, initials: String, lastIdx: Int)],
        presentationPart: String
    ) throws(OfficeError) {
        let authorsPath = "ppt/commentAuthors.xml"
        let authorEls = orderedAuthors.map { entry in
            SwiftOfficeCore.XMLElement("p:cmAuthor", [
                ("id", String(entry.id)), ("name", entry.name),
                ("initials", entry.initials), ("lastIdx", String(max(1, entry.lastIdx))),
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
            from: presentationPart, type: Self.commentAuthorsRelType,
            target: OPCPackage.relativeTarget(to: authorsPath, from: presentationPart)
        )
    }

    private mutating func writeRootRelationshipsAndDocumentProperties(
        presentationPart: String
    ) throws(OfficeError) {
        package.addRelationship(
            from: "", type: OPCRelationshipTypes.officeDocument, target: presentationPart, preferredId: "rId1"
        )
        package.addRelationship(
            from: "", type: OPCRelationshipTypes.coreProperties, target: "docProps/core.xml", preferredId: "rId2"
        )
        package.addRelationship(
            from: "", type: OPCRelationshipTypes.extendedProperties, target: "docProps/app.xml", preferredId: "rId3"
        )

        let appName = options.generatorName.isEmpty ? "SwiftOffice" : options.generatorName
        let appDoc = ThemeAndMasterSerializer.buildExtendedPropertiesDocument(
            presentation: presentation, generatorName: appName
        )
        try package.setXMLPart("docProps/app.xml", contentType: OPCContentTypes.extendedProperties, document: appDoc)

        var effectiveProps = presentation.properties
        if effectiveProps.author == nil { effectiveProps.author = appName }
        if effectiveProps.revision == nil { effectiveProps.revision = 1 }
        if effectiveProps.lastModifiedBy == nil { effectiveProps.lastModifiedBy = effectiveProps.author ?? appName }
        if options.deterministicTimestamps {
            let fallbackCreated = effectiveProps.created ?? Self.deterministicEpochDate
            effectiveProps.created = fallbackCreated
            effectiveProps.modified = effectiveProps.modified ?? fallbackCreated
        } else {
            let now = Date()
            effectiveProps.created = effectiveProps.created ?? now
            effectiveProps.modified = now
        }
        if effectiveProps.application == nil { effectiveProps.application = appName }

        try package.writeDocumentProperties(
            effectiveProps, defaultApplication: appName, limits: options.limits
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
                    from: "", type: rel.type, target: rel.target,
                    isExternal: rel.isExternal, preferredId: rel.oldId
                )
            }
        }
    }

    private static func mainPresentationContentType(for variant: OfficePackageVariant) -> String {
        switch variant {
        case .potx: return "application/vnd.openxmlformats-officedocument.presentationml.template.main+xml"
        case .ppsx: return "application/vnd.openxmlformats-officedocument.presentationml.slideshow.main+xml"
        case .pptm: return "application/vnd.ms-powerpoint.presentation.macroEnabled.main+xml"
        case .potm: return "application/vnd.ms-powerpoint.template.macroEnabled.main+xml"
        case .ppsm: return "application/vnd.ms-powerpoint.slideshow.macroEnabled.main+xml"
        default: return OPCContentTypes.presentation
        }
    }

    private func enforceSecurityLimits() throws(OfficeError) {
        if presentation.slides.count > options.limits.maxSlideCount {
            throw .securityLimitExceeded(
                "Slide count \(presentation.slides.count) exceeds limit \(options.limits.maxSlideCount)."
            )
        }
        for (idx, slide) in presentation.slides.enumerated() {
            let count = try Self.countElements(
                in: slide.elements, depth: 0, maxDepth: options.limits.maxXMLDepth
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
}

// MARK: - Standard Master & Preserved Store Hydration

extension PackageSerializer {
    private mutating func emitStandardThemeMasterAndLayouts(into presentationPart: String) throws(OfficeError) -> String {
        let themePath = "ppt/theme/theme1.xml"
        let masterPath = "ppt/slideMasters/slideMaster1.xml"

        try package.setXMLPart(
            themePath, contentType: OPCContentTypes.theme,
            document: ThemeAndMasterSerializer.buildThemeDocument(presentation.theme)
        )

        var layoutRelIds: [String] = []
        for kind in SlideLayoutKind.allCases {
            let layoutPath = "ppt/slideLayouts/slideLayout\(kind.rawValue).xml"
            let layoutDoc = ThemeAndMasterSerializer.buildSlideLayoutDocument(
                kind: kind, slideSize: presentation.slideSize, defaultLanguage: defaultLanguage
            )
            try package.setXMLPart(layoutPath, contentType: OPCContentTypes.slideLayout, document: layoutDoc)

            package.addRelationship(
                from: layoutPath, type: OPCRelationshipTypes.slideMaster,
                target: OPCPackage.relativeTarget(to: masterPath, from: layoutPath), preferredId: "rId1"
            )
            let rId = package.addRelationship(
                from: masterPath, type: OPCRelationshipTypes.slideLayout,
                target: OPCPackage.relativeTarget(to: layoutPath, from: masterPath), preferredId: "rId\(kind.rawValue)"
            )
            layoutRelIds.append(rId)
        }

        package.addRelationship(
            from: masterPath, type: OPCRelationshipTypes.theme,
            target: OPCPackage.relativeTarget(to: themePath, from: masterPath), preferredId: "rId12"
        )

        let masterDoc = ThemeAndMasterSerializer.buildSlideMasterDocument(
            theme: presentation.theme, slideSize: presentation.slideSize,
            layoutRelIds: layoutRelIds, defaultLanguage: defaultLanguage
        )
        try package.setXMLPart(masterPath, contentType: OPCContentTypes.slideMaster, document: masterDoc)

        return package.addRelationship(
            from: presentationPart, type: OPCRelationshipTypes.slideMaster,
            target: OPCPackage.relativeTarget(to: masterPath, from: presentationPart), preferredId: "rId1"
        )
    }

    private mutating func hydratePreservedStore(
        _ store: PreservedPackageStore
    ) throws(OfficeError) -> (
        slideMasterRelIds: [String],
        notesMasterRelId: String?,
        notesMasterPartPath: String?,
        handoutMasterRelId: String?
    ) {
        let preservedElementTargets = collectPreservedElementTargets()
        for (ext, mime) in store.defaultExtensions {
            let cleanExt = ext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !cleanExt.isEmpty, !cleanExt.contains("printersettings") {
                package.defaultContentTypes[cleanExt] = mime
            }
        }

        copyPreservedStoreParts(from: store, preservedElementTargets: preservedElementTargets)
        copyPreservedPartRelationships(from: store)
        let outcome = try restorePresentationLevelRelationships(from: store)
        try syncMutatedPreservedThemeIfNeeded(from: store, slideMasterRelIds: outcome.slideMasterRelIds)
        return outcome
    }

    private mutating func syncMutatedPreservedThemeIfNeeded(
        from store: PreservedPackageStore,
        slideMasterRelIds: [String]
    ) throws(OfficeError) {
        guard let importedTheme = store.importedTheme, importedTheme != presentation.theme else {
            return
        }
        let presentationPart = "ppt/presentation.xml"
        let presRels = package.relationships(for: presentationPart)

        var primaryMasterPath: String?
        if let firstMasterRelId = slideMasterRelIds.first,
           let masterRel = presRels.first(where: { $0.id == firstMasterRelId && !$0.isExternal }) {
            primaryMasterPath = OPCPackage.resolveTarget(masterRel.target, relativeTo: presentationPart)
        }

        var primaryThemePath: String?
        if let masterPath = primaryMasterPath,
           let themeRel = package.relationships(for: masterPath).first(where: {
               $0.type == OPCRelationshipTypes.theme && !$0.isExternal
           }) {
            primaryThemePath = OPCPackage.resolveTarget(themeRel.target, relativeTo: masterPath)
        }
        if primaryThemePath == nil,
           let presThemeRel = presRels.first(where: { $0.type == OPCRelationshipTypes.theme && !$0.isExternal }) {
            primaryThemePath = OPCPackage.resolveTarget(presThemeRel.target, relativeTo: presentationPart)
        }

        let targetThemePath = primaryThemePath ?? "ppt/theme/theme1.xml"
        try package.setXMLPart(
            targetThemePath,
            contentType: OPCContentTypes.theme,
            document: ThemeAndMasterSerializer.buildThemeDocument(presentation.theme)
        )

        if importedTheme.usesDarkMasterBackground != presentation.theme.usesDarkMasterBackground,
           let masterPath = primaryMasterPath,
           let masterBytes = store.partData(masterPath),
           var masterDoc = try? XMLTreeParser.parse(masterBytes, partName: masterPath) {
            let newClrMap = ThemeAndMasterSerializer.buildColorMapElement(
                isDarkMaster: presentation.theme.usesDarkMasterBackground
            )
            if let clrIdx = masterDoc.root.children.firstIndex(where: {
                if case .element(let el) = $0 { return el.localName == "clrMap" }
                return false
            }) {
                masterDoc.root.children[clrIdx] = .element(newClrMap)
                try package.setXMLPart(masterPath, contentType: OPCContentTypes.slideMaster, document: masterDoc)
            }
        }
    }

    private func collectPreservedElementTargets() -> Set<String> {
        var targets: Set<String> = []
        let maxDepth = options.limits.maxXMLDepth
        func collect(in elements: [SlideElement], sourceSlide: String, depth: Int) {
            guard depth <= maxDepth else { return }
            for el in elements {
                switch el {
                case .preserved(let p):
                    for rel in p.relationships where !rel.isExternal {
                        let isRoot = rel.target.hasPrefix("/")
                            || rel.target.hasPrefix("ppt/")
                            || rel.target.hasPrefix("customXml/")
                        let rawResolved = isRoot
                            ? OPCPackage.normalizePartPath(rel.target)
                            : OPCPackage.resolveTarget(rel.target, relativeTo: sourceSlide)
                        if let resolved = resolveOutputPartPath(rawResolved) {
                            targets.insert(resolved)
                        }
                    }
                case .group(let g):
                    collect(in: g.elements, sourceSlide: sourceSlide, depth: depth + 1)
                default:
                    break
                }
            }
        }
        for (idx, slide) in presentation.slides.enumerated() {
            let src = OPCPackage.normalizePartPath(slide.sourcePartPath ?? "ppt/slides/slide\(idx + 1).xml")
            collect(in: slide.elements, sourceSlide: src, depth: 0)
        }
        return targets
    }

    private mutating func copyPreservedStoreParts(
        from store: PreservedPackageStore,
        preservedElementTargets: Set<String>
    ) {
        for rawKey in store.allPreservedPartPaths.sorted() {
            let norm = OPCPackage.normalizePartPath(rawKey)
            let rel = norm.hasPrefix("/") ? String(norm.dropFirst()) : norm
            guard Self.shouldCopyPreservedPart(rel: rel, preservedElementTargets: preservedElementTargets) else {
                continue
            }
            guard let payload = store.entryPayload(for: norm) else { continue }
            let contentType = store.contentTypesByPart[norm] ?? store.contentTypesByPart[rel]
            package.setEntryPayload(payload, for: norm, contentType: contentType)
            updatePartCounters(forRelativePath: rel, normalizedPath: norm)
        }
    }

    private static func shouldCopyPreservedPart(
        rel: String,
        preservedElementTargets: Set<String>
    ) -> Bool {
        guard !rel.isEmpty, !rel.hasSuffix(".rels") else { return false }
        if rel.caseInsensitiveCompare("[Content_Types].xml") == .orderedSame { return false }
        if rel == "_rels/.rels" || rel == "ppt/presentation.xml" || rel == "ppt/_rels/presentation.xml.rels" { return false }
        if rel == "docProps/core.xml" || rel == "docProps/app.xml" || rel == "docProps/custom.xml" { return false }
        if rel.hasPrefix("ppt/printerSettings/") || rel.hasPrefix("ppt/comments/") || rel == "ppt/commentAuthors.xml" { return false }
        if isIndexedPartOrRels(rel, directory: "ppt/slides", prefix: "slide", ext: ".xml") { return false }
        if isIndexedPartOrRels(rel, directory: "ppt/notesSlides", prefix: "notesSlide", ext: ".xml") { return false }
        if let chartOwner = indexedPartOwner(rel, directory: "ppt/charts", prefix: "chart", ext: ".xml"),
           !preservedElementTargets.contains(OPCPackage.normalizePartPath(chartOwner)) {
            return false
        }
        return true
    }

    private mutating func updatePartCounters(forRelativePath rel: String, normalizedPath norm: String) {
        if let idx = Self.extractTrailingNumber(in: rel, directory: "ppt/media/", prefix: "image") {
            nextImageIndex = max(nextImageIndex, idx + 1)
        }
        if let idx = Self.extractTrailingNumber(in: rel, directory: "ppt/media/", prefix: "media") {
            nextMediaIndex = max(nextMediaIndex, idx + 1)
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

    private mutating func copyPreservedPartRelationships(from store: PreservedPackageStore) {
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
    }

    private mutating func restorePresentationLevelRelationships(
        from store: PreservedPackageStore
    ) throws(OfficeError) -> (
        slideMasterRelIds: [String],
        notesMasterRelId: String?,
        notesMasterPartPath: String?,
        handoutMasterRelId: String?
    ) {
        let presentationPart = "ppt/presentation.xml"
        var slideMasterRelIds: [String] = []
        var notesMasterRelId: String?
        var notesMasterPartPath: String?
        var handoutMasterRelId: String?

        for rel in store.presentationRelationships {
            if rel.type == OPCRelationshipTypes.slide || rel.type == Self.commentAuthorsRelType { continue }
            if rel.type.lowercased().contains("printersettings") || rel.target.lowercased().contains("printersettings") {
                continue
            }
            if rel.isExternal {
                let rId = package.addRelationship(
                    from: presentationPart, type: rel.type, target: rel.target,
                    isExternal: true, preferredId: rel.oldId
                )
                presRelRemap[rel.oldId] = rId
                continue
            }
            let resolvedTarget = OPCPackage.resolveTarget(rel.target, relativeTo: presentationPart)
            guard package.hasPart(resolvedTarget) else { continue }

            let rId = package.addRelationship(
                from: presentationPart, type: rel.type, target: rel.target, preferredId: rel.oldId
            )
            presRelRemap[rel.oldId] = rId
            if rel.type == OPCRelationshipTypes.notesMaster {
                notesMasterRelId = rId
                notesMasterPartPath = resolvedTarget
            } else if rel.type == OPCRelationshipTypes.slideMaster {
                slideMasterRelIds.append(rId)
            } else if rel.type.hasSuffix("/handoutMaster") {
                handoutMasterRelId = rId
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
                    path, contentType: OPCContentTypes.presProps,
                    document: ThemeAndMasterSerializer.buildPresentationPropertiesDocument()
                )
            }
            package.addRelationship(
                from: presentationPart, type: OPCRelationshipTypes.presProps,
                target: OPCPackage.relativeTarget(to: path, from: presentationPart)
            )
        }
        if !hasType(OPCRelationshipTypes.viewProps) {
            let path = "ppt/viewProps.xml"
            if !package.hasPart(path) {
                try package.setXMLPart(
                    path, contentType: OPCContentTypes.viewProps,
                    document: ThemeAndMasterSerializer.buildViewPropertiesDocument()
                )
            }
            package.addRelationship(
                from: presentationPart, type: OPCRelationshipTypes.viewProps,
                target: OPCPackage.relativeTarget(to: path, from: presentationPart)
            )
        }
        if !hasType(OPCRelationshipTypes.tableStyles) {
            let path = "ppt/tableStyles.xml"
            if !package.hasPart(path) {
                try package.setXMLPart(
                    path, contentType: OPCContentTypes.tableStyles,
                    document: ThemeAndMasterSerializer.buildTableStylesDocument()
                )
            }
            package.addRelationship(
                from: presentationPart, type: OPCRelationshipTypes.tableStyles,
                target: OPCPackage.relativeTarget(to: path, from: presentationPart)
            )
        }
        if !hasType(OPCRelationshipTypes.theme) {
            let path = "ppt/theme/theme1.xml"
            if !package.hasPart(path) {
                try package.setXMLPart(
                    path, contentType: OPCContentTypes.theme,
                    document: ThemeAndMasterSerializer.buildThemeDocument(presentation.theme)
                )
            }
            package.addRelationship(
                from: presentationPart, type: OPCRelationshipTypes.theme,
                target: OPCPackage.relativeTarget(to: path, from: presentationPart)
            )
        }
    }

    private func buildPresentationDocument(
        slideMasterRelIds: [String],
        notesMasterRelId: String?,
        handoutMasterRelId: String?,
        slideRelIds: [String]
    ) -> SwiftOfficeCore.XMLDocument {
        var children: [SwiftOfficeCore.XMLElement] = []

        let sldMasterEntries = slideMasterRelIds.enumerated().map { idx, relId in
            SwiftOfficeCore.XMLElement(
                "p:sldMasterId", [("id", String(UInt64(2_147_483_648) + UInt64(idx))), ("r:id", relId)]
            )
        }
        children.append(SwiftOfficeCore.XMLElement("p:sldMasterIdLst", [], elements: sldMasterEntries))

        if let notesMasterRelId {
            children.append(buildNotesMasterIdList(notesMasterRelId: notesMasterRelId))
        }

        if let handoutMasterRelId {
            children.append(buildHandoutMasterIdList(handoutMasterRelId: handoutMasterRelId))
        }

        if !slideRelIds.isEmpty {
            let sldEntries = slideRelIds.enumerated().map { idx, relId in
                SwiftOfficeCore.XMLElement("p:sldId", [("id", String(resolvedNumericSlideIDs[idx])), ("r:id", relId)])
            }
            children.append(SwiftOfficeCore.XMLElement("p:sldIdLst", [], elements: sldEntries))
        }
        children.append(SwiftOfficeCore.XMLElement("p:sldSz", [
            ("cx", String(max(0, presentation.slideSize.width.emu))),
            ("cy", String(max(0, presentation.slideSize.height.emu)))
        ]))
        children.append(SwiftOfficeCore.XMLElement("p:notesSz", [("cx", "6858000"), ("cy", "9144000")]))
        appendPreservedPresentationChildren(into: &children)
        let root = SwiftOfficeCore.XMLElement(
            "p:presentation",
            [
                ("xmlns:a", OPCNamespaces.drawingML), ("xmlns:r", OPCNamespaces.relationships),
                ("xmlns:p", OPCNamespaces.presentationML), ("saveSubsetFonts", "1"), ("autoCompressPictures", "0")
            ],
            elements: children
        )
        return SwiftOfficeCore.XMLDocument(root: root)
    }

    private func buildNotesMasterIdList(notesMasterRelId: String) -> SwiftOfficeCore.XMLElement {
        if let preservedNotes = presentation.preservedStore?.preservedNotesMasterIdLst,
           let firstChild = preservedNotes.firstChild(localName: "notesMasterId") {
            var idNode = firstChild
            idNode[attribute: "r:id"] = notesMasterRelId
            return SwiftOfficeCore.XMLElement("p:notesMasterIdLst", [], elements: [idNode])
        }
        return SwiftOfficeCore.XMLElement("p:notesMasterIdLst", [], elements: [
            SwiftOfficeCore.XMLElement("p:notesMasterId", [("r:id", notesMasterRelId)])
        ])
    }

    private func buildHandoutMasterIdList(handoutMasterRelId: String) -> SwiftOfficeCore.XMLElement {
        if let preservedHandout = presentation.preservedStore?.preservedHandoutMasterIdLst,
           let firstChild = preservedHandout.firstChild(localName: "handoutMasterId") {
            var idNode = firstChild
            idNode[attribute: "r:id"] = handoutMasterRelId
            return SwiftOfficeCore.XMLElement("p:handoutMasterIdLst", [], elements: [idNode])
        }
        return SwiftOfficeCore.XMLElement("p:handoutMasterIdLst", [], elements: [
            SwiftOfficeCore.XMLElement("p:handoutMasterId", [("r:id", handoutMasterRelId)])
        ])
    }

    private func appendPreservedPresentationChildren(into children: inout [SwiftOfficeCore.XMLElement]) {
        let rawNodes = presentation.preservedStore?.preservedPresentationNodes ?? []
        let preservedNodes = presRelRemap.isEmpty
            ? rawNodes
            : rawNodes.map { Self.remapRelationshipAttributes(in: $0, using: presRelRemap) }
        for tagName in ["smartTags", "embeddedFontLst", "custShowLst", "photoAlbum", "custDataLst", "kinsoku"] {
            for node in preservedNodes where node.localName == tagName { children.append(node) }
        }
        if var preservedDefaultStyle = preservedNodes.first(where: { $0.localName == "defaultTextStyle" }) {
            let importedLang = presentation.preservedStore?.importedDefaultLanguage?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveImportedLang = (importedLang?.isEmpty == false) ? importedLang : nil
            if let effectiveImportedLang, effectiveImportedLang != defaultLanguage {
                if Self.patchDefaultRunLanguages(in: &preservedDefaultStyle, to: defaultLanguage) {
                    children.append(preservedDefaultStyle)
                } else {
                    children.append(ThemeAndMasterSerializer.buildDefaultTextStyle(defaultLanguage: defaultLanguage))
                }
            } else {
                children.append(preservedDefaultStyle)
            }
        } else {
            children.append(ThemeAndMasterSerializer.buildDefaultTextStyle(defaultLanguage: defaultLanguage))
        }
        for node in preservedNodes where node.localName == "modifyVerifier" { children.append(node) }
        var extChildren: [SwiftOfficeCore.XMLElement] = []
        let sectionExtURI = "{521415D9-36F7-43E2-AB2F-B90AF26B5E84}"
        for node in preservedNodes where node.localName == "extLst" {
            for ext in node.children(localName: "ext") where ext.attribute(localName: "uri") != sectionExtURI {
                extChildren.append(ext)
            }
        }
        if !presentation.sections.isEmpty { extChildren.append(buildSectionsExtension(uri: sectionExtURI)) }
        if !extChildren.isEmpty {
            children.append(SwiftOfficeCore.XMLElement("p:extLst", [], elements: extChildren))
        }
    }

    private static func patchDefaultRunLanguages(
        in element: inout SwiftOfficeCore.XMLElement, to language: String
    ) -> Bool {
        var patchedAny = false
        if element.localName == "defRPr" { element[attribute: "lang"] = language; patchedAny = true }
        for idx in element.children.indices {
            if case .element(var child) = element.children[idx],
               patchDefaultRunLanguages(in: &child, to: language) {
                patchedAny = true; element.children[idx] = .element(child)
            }
        }
        return patchedAny
    }

    private func buildSectionsExtension(uri: String) -> SwiftOfficeCore.XMLElement {
        var seenNums = Set<UInt32>()
        let sectionElements = presentation.sections.enumerated().map { secIdx, section -> SwiftOfficeCore.XMLElement in
            let sectionGUID = options.deterministicTimestamps
                ? String(format: "{10000000-0000-4000-8000-%012X}", secIdx + 1)
                : "{\(UUID().uuidString.uppercased())}"
            let sldIdElements = section.slideIDs.compactMap { id -> SwiftOfficeCore.XMLElement? in
                guard let sldIdx = slideIndexByID[id] else { return nil }
                let num = resolvedNumericSlideIDs[sldIdx]
                guard seenNums.insert(num).inserted else { return nil }
                return SwiftOfficeCore.XMLElement("p14:sldId", [("id", String(num))])
            }
            return SwiftOfficeCore.XMLElement(
                "p14:section", [("name", section.name), ("id", sectionGUID)],
                elements: [SwiftOfficeCore.XMLElement("p14:sldIdLst", [], elements: sldIdElements)]
            )
        }
        let sectionLst = SwiftOfficeCore.XMLElement(
            "p14:sectionLst", [("xmlns:p14", OPCNamespaces.p14)], elements: sectionElements
        )
        return SwiftOfficeCore.XMLElement("p:ext", [("uri", uri)], elements: [sectionLst])
    }
}
