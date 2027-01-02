import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

/// Settings for `Presentation.data(password:options:)` and `write(to:password:options:)`.
public struct PresentationWriteOptions: Sendable, Hashable {
    /// Throws `OfficeError.invalidContent` when `validate()` finds errors or links to unsafe addresses. If `false`,
    /// only invalid colors and content that cannot be written stop the save.
    public var validatesBeforeWriting: Bool
    /// Turns pictures upright and converts formats that Office does not know. If `false`, pictures are written as they
    /// are.
    public var normalizesPictures: Bool
    /// If `true`, equal content gives equal files: the current time is not used. If `false`, `properties.modified`
    /// becomes the time of saving.
    public var isReproducible: Bool
    /// Name of your application, used when `properties.application` is `nil`.
    public var generatorName: String
    /// Largest sizes to write.
    public var limits: SecurityLimits

    public init(
        validatesBeforeWriting: Bool = false,
        normalizesPictures: Bool = true,
        isReproducible: Bool = true,
        generatorName: String = "SwiftOffice",
        limits: SecurityLimits = .standard
    ) {
        self.validatesBeforeWriting = validatesBeforeWriting
        self.normalizesPictures = normalizesPictures
        self.isReproducible = isReproducible
        self.generatorName = generatorName
        self.limits = limits
    }
}

extension Presentation {
    /// The presentation as a file of the type in `variant`. A password encrypts it; an empty one throws
    /// `OfficeError.invalidArgument`.
    ///
    /// Throws `OfficeError.unsupportedPicture` for pictures that cannot be read or converted, which `validate()`
    /// reports only as a warning or not at all, and `.invalidContent` for invalid colors.
    public func data(password: String? = nil, options: PresentationWriteOptions = PresentationWriteOptions()) throws -> Data {
        try data(password: password, options: options, output: nil)
    }

    public func data(
        password: String? = nil, options: PresentationWriteOptions = PresentationWriteOptions(), conformance: OOXMLConformance
    ) throws -> Data {
        try data(password: password, options: options, output: conformance)
    }

    private func data(password: String?, options: PresentationWriteOptions, output: OOXMLConformance?) throws -> Data {
        if options.validatesBeforeWriting {
            let report = validate(limits: options.limits)
            // Opt-in strict writing also rejects links that serialization would silently discard.
            if report.hasErrors || report.issues.contains(where: { $0.code == "PPTX_UNSAFE_HYPERLINK" }) {
                throw OfficeError.invalidContent(report)
            }
        } else {
            let issues = colorIssues()
            if !issues.isEmpty { throw OfficeError.invalidContent(ValidationReport(issues: issues)) }
        }
        var serializer = PackageSerializer(presentation: self, options: options)
        return try OOXMLCrypto.protect(serializer.serialize(conformance: output), password: password, limits: options.limits)
    }

    /// Saves the presentation to a local file. The folder must exist. A failure leaves an existing file as it was.
    ///
    /// The extension of `url` decides the type: a template opened from `.potx` becomes a
    /// presentation in a `.pptx` file, and types without macros leave them out. An extension that is unknown or missing keeps
    /// `variant`, and one of another format throws `OfficeError.unsupportedConversion`.
    ///
    /// Throws the errors of `data(password:options:)`, and `OfficeError.fileAccess` when the file cannot be written.
    public func write(
        to url: URL,
        password: String? = nil,
        options: PresentationWriteOptions = PresentationWriteOptions()
    ) throws {
        guard url.isFileURL else {
            throw OfficeError.invalidArgument("Destination URL must be a file URL: \(url.absoluteString)")
        }
        let destinationURL = url.standardizedFileURL
        let parentDirectory = destinationURL.deletingLastPathComponent()

        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: parentDirectory.path, isDirectory: &isDirectory)
        guard exists, isDirectory.boolValue else {
            throw OfficeError.fileAccess("Parent directory does not exist: \(parentDirectory.path)")
        }

        var deck = self
        deck.variant = try variant.named(by: url)
        let archiveData = try deck.data(password: password, options: options)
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

    let presentation: Presentation
    let options: PresentationWriteOptions
    let defaultLanguage: String
    let resolvedNumericSlideIDs: [UInt32]
    let slideIndexByID: [SlideID: Int]
    let outputSlidePathBySourcePath: [String: String]
    let slidePaths: [String]
    let plannedSlidePaths: Set<String>
    let keepSourceOrder: Bool
    let hasImportedSourceSlidePaths: Bool

    var package = OPCPackage()
    var presRelRemap: [String: String] = [:]
    var reservedSlideIDs: Set<String> = []
    var nextSlideRelationship = 1
    var mediaByInputHash: [String: CachedMedia] = [:]
    var mediaPartByNormalizedKey: [String: CachedMedia] = [:]
    var binaryMediaPartByHash: [String: String] = [:]
    /// What the slides, layouts and masters of the source play the media parts as.
    var preservedMediaKinds: [String: MediaKind] = [:]
    var preservedMediaPaths: [String] = []
    var preservedMediaPathsByHash: [String: [String]] = [:]
    var didHashPreservedMedia = false

    var nextImageIndex = 1
    var nextMediaIndex = 1
    var nextChartIndex = 1
    var nextWorkbookIndex = 1
    var generatedLayouts: [SlideLayoutKind: String] = [:]
    var checkedThemes: PartDictionary<String> = [:]
    var generatedThemePath: String?
    let chartUses: [String: Int]
    /// Whether this copy only shows how the source would be written, to compare an edit with it.
    var isBaseline = false

    init(presentation: Presentation, options: PresentationWriteOptions) {
        self.presentation = presentation
        self.options = options
        chartUses = Self.countChartUses(in: presentation)
        let trimmedLang = presentation.defaultLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        self.defaultLanguage = trimmedLang.isEmpty ? "en-US" : trimmedLang
        let numericIDs = Presentation.resolveNumericSlideIDs(for: presentation.slides)
        self.resolvedNumericSlideIDs = numericIDs

        var map: [SlideID: Int] = [:]
        var slidePathMap: [String: String] = [:]
        let store = presentation.preservedStore
        let inOrder = store?.originalSlidePaths.count == presentation.slides.count && presentation.slides.indices.allSatisfy {
            store?.original(for: presentation.slides[$0])?.part.path == store?.originalSlidePaths[$0]
        }
        keepSourceOrder = inOrder
        let paths: [String]
        if inOrder, let store {
            paths = store.originalSlidePaths
        } else {
            paths = presentation.slides.indices.map { "/ppt/slides/slide\($0 + 1).xml" }
        }
        slidePaths = paths
        var sawSourcePath = store?.originalSlidePaths.isEmpty == false

        for (idx, slide) in presentation.slides.enumerated() {
            if map[slide.id] == nil {
                map[slide.id] = idx
            }
            let outPath = paths[idx]
            if let src = slide.sourcePartPath, !slide.isSourceCopy {
                sawSourcePath = true
                let normSrc = OPCPackage.normalizePartPath(src)
                if slidePathMap[normSrc] == nil || store?.original(for: slide)?.model.id == slide.id {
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
        self.plannedSlidePaths = Set(paths)
        self.hasImportedSourceSlidePaths = sawSourcePath
    }

    func resolveOutputPartPath(_ normalizedTarget: String, fallbackSlidePath: String? = nil) -> String? {
        if let mapped = outputSlidePathBySourcePath[normalizedTarget] { return mapped }
        if normalizedTarget.hasPrefix("/ppt/slides/") || presentation.preservedStore?.originalSlides[normalizedTarget] != nil {
            if !hasImportedSourceSlidePaths && plannedSlidePaths.contains(normalizedTarget) {
                return normalizedTarget
            }
            return fallbackSlidePath
        }
        return normalizedTarget
    }
}

// MARK: - Top-Level Package Assembly and Master Hydration

extension PackageSerializer {
    mutating func serialize(conformance: OOXMLConformance? = nil) throws(OfficeError) -> Data {
        if let error = presentation.mergeError { throw error }
        try enforceSecurityLimits()

        let hasAnyNotes = presentation.slides.contains {
            let original = presentation.preservedStore?.original(for: $0)
            return $0.notes != nil || (original?.notes != nil && original?.model.notes == nil)
        }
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
            notesMasterPartPath = unusedPartPath("ppt/notesMasters/notesMaster")
            notesMasterRelId = try emitFallbackNotesMaster(
                notesMasterPartPath: notesMasterPartPath, presentationPart: presentationPart
            )
        }

        let slideRelIds = try serializeAllSlidesAndComments(
            presentationPart: presentationPart, notesMasterPartPath: notesMasterPartPath
        )
        try ensureStandardPresentationSupportParts(presentationPart: presentationPart)

        try writePresentation(
            slideMasterRelIds: slideMasterRelIds, notesMasterRelId: notesMasterRelId,
            handoutMasterRelId: handoutMasterRelId, slideRelIds: slideRelIds
        )

        try writeRootRelationshipsAndDocumentProperties(presentationPart: presentationPart)
        pruneUnreachableParts()
        if let charts = presentation.preservedStore?.office2007Charts, !charts.isEmpty,
           !package.isFromOffice2007(limits: options.limits) {
            let paths = package.partPaths.filter { charts.contains(OPCPackage.canonicalKey($0)) }
            try package.fillInOffice2007Charts(paths, limits: options.limits)
        }
        try package.repairChartReferences(keepsFileLinks: false, limits: options.limits)

        package.removeMacros(savingAs: presentation.variant)
        if let conformance {
            let root = presentation.preservedStore?.presentationRootAttributes ?? []
            let keepStrict = conformance == .preserve && OPCPackage.strictRoot(root)
            try package.translateStrictAddresses(limits: options.limits, toStrict: conformance == .strict || keepStrict)
        }
        return try package.serialize(
            isReproducible: options.isReproducible,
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
        let notesThemePath = unusedPartPath("ppt/theme/theme", startingAt: 2)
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
        let comments = try CommentPlan(presentation: presentation, limits: options.limits)
        let store = presentation.preservedStore
        let threads = try writeModernComments()
        let originalRels = store?.originalPresentation?.relationships ?? []
        let slideRels = originalRels.filter { !$0.isExternal && $0.type.hasSuffix("/slide") }
        let sourcePath = store?.originalPresentation?.path ?? presentationPart
        let sourceByPath = Dictionary(slideRels.map {
            (OPCPackage.resolveTarget($0.target, relativeTo: sourcePath), $0)
        }, uniquingKeysWith: { first, _ in first })
        var slideRelIds: [String] = []
        var nextNotesIndex = 1
        let reservedNotes = Set(keepSourceOrder ? store?.originalSlides.values.compactMap { $0.notes?.path } ?? [] : [])
        for (index, slide) in presentation.slides.enumerated() {
            let slidePartPath = slidePaths[index]
            let original = store?.original(for: slide)
            let source = slide.isSourceCopy ? nil : original.flatMap { sourceByPath[$0.part.path] }
            let sldRelId = package.addRelationship(
                from: presentationPart, type: source?.type ?? OPCRelationshipTypes.slide,
                target: OPCPackage.relativeTarget(to: slidePartPath, from: presentationPart), preferredId: source?.id
            )
            if let source, let original, outputSlidePathBySourcePath[original.part.path] == slidePartPath {
                presRelRemap[source.id] = sldRelId
            }
            slideRelIds.append(sldRelId)

            var notesPartPath: String?
            if slide.notes != nil || (original?.notes != nil && original?.model.notes == nil) {
                if keepSourceOrder, let path = original?.notes?.path {
                    notesPartPath = path
                } else {
                    while reservedNotes.contains("/ppt/notesSlides/notesSlide\(nextNotesIndex).xml") { nextNotesIndex += 1 }
                    notesPartPath = "/ppt/notesSlides/notesSlide\(nextNotesIndex).xml"
                    nextNotesIndex += 1
                }
            }
            try serializeSlide(
                slide.withUniqueAnimatedShapes(original: original?.model), index: index, slidePartPath: slidePartPath,
                notesPartPath: notesPartPath, notesMasterPartPath: notesMasterPartPath,
                comments: comments.targets[index], threadPath: threads[index]
            )
        }

        func hasThread(_ relationships: [OPCRelationship]) -> Bool { relationships.contains(where: ModernComments.isThread) }
        if store?.originalSlides.values.contains(where: { hasThread($0.part.relationships) }) == true,
           !slidePaths.contains(where: { hasThread(package.relationships(for: $0)) }) {
            // Nobody commented on the slides that are left.
            package.relationshipsByPart[OPCPackage.normalizePartPath(presentationPart)]?.removeAll {
                $0.type == ModernComments.authorsRelationshipType
            }
        }
        if let authors = comments.authors {
            switch authors {
            case .original(let part):
                package.setBinaryPart(part.path, contentType: Self.commentAuthorsContentType, data: part.bytes)
            case .updated(let path, let document):
                try package.setXMLPart(path, contentType: Self.commentAuthorsContentType, document: document)
            }
            let rel = originalRels.first { $0.type.hasSuffix("/commentAuthors") }
            package.addRelationship(
                from: presentationPart, type: rel?.type ?? Self.commentAuthorsRelType,
                target: OPCPackage.relativeTarget(to: authors.path, from: presentationPart), preferredId: rel?.id
            )
        }
        return slideRelIds
    }

    private mutating func writeRootRelationshipsAndDocumentProperties(
        presentationPart: String
    ) throws(OfficeError) {
        package.addRelationship(
            from: "", type: OPCRelationshipTypes.officeDocument, target: presentationPart, preferredId: "rId1"
        )
        let appName = options.generatorName.isEmpty ? "SwiftOffice" : options.generatorName
        try writeExtendedProperties(application: appName)

        var effectiveProps = presentation.properties
        let isOpened = presentation.preservedStore?.propertyParts.isEmpty == false
        if !isOpened { effectiveProps.application = effectiveProps.application ?? appName }
        if !options.isReproducible { effectiveProps.modified = Date() }
        try package.writeDocumentProperties(effectiveProps, defaultApplication: appName, limits: options.limits)

        if let store = presentation.preservedStore {
            for rel in store.rootRelationships {
                if rel.type == OPCRelationshipTypes.officeDocument
                    || rel.type == OPCRelationshipTypes.coreProperties
                    || rel.type == OPCRelationshipTypes.extendedProperties
                    || rel.type == OPCPackage.customPropertiesRelType {
                    continue
                }
                var target = rel.target
                if rel.type.hasSuffix("/theme") {
                    guard !rel.isExternal else { continue }
                    let path = try checkedThemePath(OPCPackage.resolveTarget(target, relativeTo: "/"))
                    target = OPCPackage.relativeTarget(to: path, from: "/")
                } else if !rel.isExternal, !package.hasPart(OPCPackage.normalizePartPath(target)) {
                    continue
                }
                package.addRelationship(
                    from: "", type: rel.type, target: target,
                    isExternal: rel.isExternal, preferredId: rel.oldId
                )
            }
        }
    }

    static func mainPresentationContentType(for variant: OfficePackageVariant) -> String {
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
            throw .limitExceeded(
                "Slide count \(presentation.slides.count) exceeds limit \(options.limits.maxSlideCount)."
            )
        }
        for (idx, slide) in presentation.slides.enumerated() {
            let count = try Self.countElements(
                in: slide.elements, depth: 0, maxDepth: options.limits.maxXMLDepth
            )
            if count > options.limits.maxElementsPerSlide {
                throw .limitExceeded(
                    "Slide \(idx + 1) element count \(count) exceeds limit \(options.limits.maxElementsPerSlide)."
                )
            }
        }
    }

    private static func countElements(
        in elements: [PageElement],
        depth: Int,
        maxDepth: Int
    ) throws(OfficeError) -> Int {
        var total = 0
        for el in elements {
            total += 1
            if case .group(let grp) = el {
                let nextDepth = depth + 1
                if nextDepth > maxDepth {
                    throw .limitExceeded(
                        "Nested ShapeGroup depth (\(nextDepth)) exceeds limit of \(maxDepth)."
                    )
                }
                total += try countElements(in: grp.elements, depth: nextDepth, maxDepth: maxDepth)
            }
        }
        return total
    }
}

// MARK: - Standard Master and Preserved Store Hydration

extension PackageSerializer {
    mutating func emitStandardThemeMasterAndLayouts(into presentationPart: String) throws(OfficeError) -> String {
        let themePath = try modelThemePath()
        let masterPath = unusedPartPath("ppt/slideMasters/slideMaster")

        var layoutRelIds: [String] = []
        for kind in SlideLayoutKind.allCases {
            let layoutPath = unusedPartPath("ppt/slideLayouts/slideLayout", startingAt: kind.number)
            generatedLayouts[kind] = layoutPath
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
                target: OPCPackage.relativeTarget(to: layoutPath, from: masterPath), preferredId: "rId\(kind.number)"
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
        for (ext, mime) in store.defaultExtensions {
            let cleanExt = ext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !cleanExt.isEmpty, !cleanExt.contains("printersettings") {
                package.defaultContentTypes[cleanExt] = mime
            }
        }

        copyPreservedStoreParts(from: store)
        try copyPreservedPartRelationships(from: store)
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
               $0.type.hasSuffix("/theme") && !$0.isExternal
           }) {
            primaryThemePath = OPCPackage.resolveTarget(themeRel.target, relativeTo: masterPath)
        }
        if primaryThemePath == nil,
           let presThemeRel = presRels.first(where: { $0.type.hasSuffix("/theme") && !$0.isExternal }) {
            primaryThemePath = OPCPackage.resolveTarget(presThemeRel.target, relativeTo: presentationPart)
        }

        if let primaryThemePath {
            try package.setXMLPart(
                primaryThemePath, contentType: OPCContentTypes.theme,
                document: ThemeAndMasterSerializer.buildThemeDocument(presentation.theme)
            )
        } else {
            _ = try modelThemePath()
        }

        if importedTheme.usesDarkMasterBackground != presentation.theme.usesDarkMasterBackground,
           let masterPath = primaryMasterPath,
           let masterBytes = package.partData(masterPath),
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

    private mutating func copyPreservedStoreParts(from store: PreservedPackageStore) {
        for rawKey in store.allPreservedPartPaths.sorted() {
            let norm = OPCPackage.normalizePartPath(rawKey)
            let rel = norm.hasPrefix("/") ? String(norm.dropFirst()) : norm
            guard Self.shouldCopyPreservedPart(rel: rel) else {
                continue
            }
            guard let payload = store.entryPayload(for: norm) else { continue }
            let contentType = store.contentTypesByPart[norm] ?? store.contentTypesByPart[rel]
            package.setEntryPayload(payload, for: norm, contentType: contentType)
            updatePartCounters(forRelativePath: rel, normalizedPath: norm)
        }
    }

    static func isPresentationPart(_ path: String) -> Bool {
        OPCPackage.canonicalKey(OPCPackage.normalizePartPath(path)) == "/ppt/presentation.xml"
    }

    private static func shouldCopyPreservedPart(rel: String) -> Bool {
        guard !rel.isEmpty, !rel.hasSuffix(".rels") else { return false }
        if rel.caseInsensitiveCompare("[Content_Types].xml") == .orderedSame { return false }
        if isPresentationPart(rel) || rel == "_rels/.rels" || rel == "ppt/_rels/presentation.xml.rels" { return false }
        if rel == "docProps/core.xml" || rel == "docProps/app.xml" || rel == "docProps/custom.xml" { return false }
        if isIndexedPartOrRels(rel, directory: "ppt/slides", prefix: "slide", ext: ".xml") { return false }
        if isIndexedPartOrRels(rel, directory: "ppt/notesSlides", prefix: "notesSlide", ext: ".xml") { return false }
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
    }

    private mutating func copyPreservedPartRelationships(from store: PreservedPackageStore) throws(OfficeError) {
        for sourceKey in store.preservedRelationshipsByPart.keys.sorted() {
            guard let rels = store.preservedRelationshipsByPart[sourceKey], !rels.isEmpty else { continue }
            let normSource = OPCPackage.normalizePartPath(sourceKey)
            guard normSource != "/", package.hasPart(normSource) else { continue }
            var existing = package.relationshipsByPart[normSource] ?? []
            var seenIds = Set(existing.map(\.id))
            var lostSlide = false
            for var rel in rels where seenIds.insert(rel.id).inserted {
                if rel.isExternal && rel.type.hasSuffix("/theme") { continue }
                if !rel.isExternal {
                    let path = OPCPackage.resolveTarget(rel.target, relativeTo: normSource)
                    let resolved = try rel.type.hasSuffix("/theme") ? checkedThemePath(path) : resolveOutputPartPath(path)
                    guard let destination = resolved else {
                        lostSlide = true
                        continue
                    }
                    if destination != path { rel.target = OPCPackage.relativeTarget(to: destination, from: normSource) }
                }
                existing.append(rel)
            }
            package.relationshipsByPart[normSource] = existing
            if lostSlide { try package.removeLostReferences(from: normSource, limits: options.limits) }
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

        var masters: [String: String] = [:]
        for rel in store.presentationRelationships {
            if rel.type == OPCRelationshipTypes.slide || rel.type == Self.commentAuthorsRelType { continue }
            if rel.isExternal {
                if rel.type.hasSuffix("/theme") || rel.type.hasSuffix("/slideMaster") { continue }
                if rel.type.lowercased().contains("printersettings") || rel.target.lowercased().contains("printersettings") {
                    continue
                }
                let rId = package.addRelationship(
                    from: presentationPart, type: rel.type, target: rel.target,
                    isExternal: true, preferredId: rel.oldId
                )
                presRelRemap[rel.oldId] = rId
                continue
            }
            let path = OPCPackage.resolveTarget(rel.target, relativeTo: presentationPart)
            let resolvedTarget = try rel.type.hasSuffix("/theme") ? checkedThemePath(path) : path
            guard package.hasPart(resolvedTarget) else { continue }
            let key = OPCPackage.canonicalKey(resolvedTarget)
            if rel.type.hasSuffix("/slideMaster"), let existing = masters[key] {
                presRelRemap[rel.oldId] = existing
                continue
            }
            let target = path == resolvedTarget
                ? rel.target : OPCPackage.relativeTarget(to: resolvedTarget, from: presentationPart)
            let rId = package.addRelationship(
                from: presentationPart, type: rel.type, target: target, preferredId: rel.oldId
            )
            presRelRemap[rel.oldId] = rId
            if rel.type.hasSuffix("/notesMaster") {
                notesMasterRelId = rId
                notesMasterPartPath = resolvedTarget
            } else if rel.type.hasSuffix("/slideMaster") {
                masters[key] = rId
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
            existingRels.contains { !$0.isExternal && Self.relationshipKind($0.type) == Self.relationshipKind(targetType) }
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
            let theme = package.firstSlideMasterPath.flatMap { path in
                package.relationships(for: path).first { !$0.isExternal && $0.type.hasSuffix("/theme") }
                    .map { OPCPackage.resolveTarget($0.target, relativeTo: path) }
            }
            let path = try checkedThemePath(theme ?? generatedThemePath ?? "/ppt/theme/theme1.xml")
            package.addRelationship(
                from: presentationPart, type: OPCRelationshipTypes.theme,
                target: OPCPackage.relativeTarget(to: path, from: presentationPart)
            )
        }
    }

    mutating func buildPresentationDocument(
        slideMasterRelIds: [String],
        masterIDs: [String],
        notesMasterRelId: String?,
        handoutMasterRelId: String?,
        slideRelIds: [String]
    ) throws(OfficeError) -> SwiftOfficeCore.XMLDocument {
        var children: [SwiftOfficeCore.XMLElement] = []
        let sldMasterEntries = try masterEntries(slideMasterRelIds, keeping: masterIDs)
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
        var root = SwiftOfficeCore.XMLElement(
            "p:presentation",
            [
                ("xmlns:a", OPCNamespaces.drawingML), ("xmlns:r", OPCNamespaces.relationships),
                ("xmlns:p", OPCNamespaces.presentationML), ("saveSubsetFonts", "1"), ("autoCompressPictures", "0")
            ],
            elements: children
        )
        root.preserveRootAttributes(presentation.preservedStore?.presentationRootAttributes ?? [])
        return SwiftOfficeCore.XMLDocument(root: root)
    }

    private func buildNotesMasterIdList(notesMasterRelId: String) -> SwiftOfficeCore.XMLElement {
        if let preservedNotes = presentation.preservedStore?.preservedNotesMasterIdLst,
           let firstChild = preservedNotes.firstChild(localName: "notesMasterId") {
            var idNode = firstChild
            idNode.attributes.removeAll { $0.localName == "id" && firstChild.isRelationshipAttribute($0) }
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
            idNode.attributes.removeAll { $0.localName == "id" && firstChild.isRelationshipAttribute($0) }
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

    /// The IDs that the source gives to the sections of each name, last one first.
    private func sourceSectionIDs(uri: String) -> [String: [String]] {
        var ids: [String: [String]] = [:]
        var seen = Set<String>()
        let nodes = presentation.preservedStore?.preservedPresentationNodes ?? []
        for ext in nodes.filter({ $0.localName == "extLst" }).flatMap({ $0.children(localName: "ext") })
        where ext.attribute(localName: "uri") == uri {
            for section in (ext.firstChild(localName: "sectionLst")?.children(localName: "section") ?? []).reversed() {
                guard let id = section.attribute(localName: "id")?.uppercased(), seen.insert(id).inserted else { continue }
                ids[section.attribute(localName: "name") ?? "", default: []].append(id)
            }
        }
        return ids
    }

    private func buildSectionsExtension(uri: String) -> SwiftOfficeCore.XMLElement {
        var seenNums = Set<UInt32>()
        var sourceIDs = sourceSectionIDs(uri: uri)
        var usedIDs = Set(sourceIDs.values.joined())
        var nextID = 1
        func newID() -> String {
            guard options.isReproducible else { return "{\(UUID().uuidString.uppercased())}" }
            var id: String
            repeat {
                id = String(format: "{10000000-0000-4000-8000-%012X}", nextID)
                nextID += 1
            } while !usedIDs.insert(id).inserted
            return id
        }
        let sectionElements = presentation.sections.map { section -> SwiftOfficeCore.XMLElement in
            let sectionGUID = sourceIDs[section.name]?.popLast() ?? newID()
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
