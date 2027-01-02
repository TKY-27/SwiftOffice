import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

extension Presentation {
    /// Opens a `.pptx`, `.pptm`, `.potx`, `.potm`, `.ppsx` or `.ppsm` file. Use `OfficeDocument` for `.ppt` and `.odp`.
    ///
    /// Throws `OfficeError.passwordRequired` or `.wrongPassword` for a protected file; other files ignore `password`.
    /// Files with macros throw `.macrosNotAllowed` unless `allowMacros` is `true`. Macros are never run.
    public init(
        contentsOf url: URL,
        password: String? = nil,
        limits: SecurityLimits = .standard,
        allowMacros: Bool = false
    ) throws {
        try self.init(
            data: limits.readLocalFile(url),
            password: password,
            limits: limits,
            allowMacros: allowMacros
        )
    }

    /// Opens the content of a presentation file. See `init(contentsOf:password:limits:allowMacros:)` for formats and errors.
    public init(
        data: Data,
        password: String? = nil,
        limits: SecurityLimits = .standard,
        allowMacros: Bool = false
    ) throws {
        try self.init(
            package: OPCPackage(data: OOXMLCrypto.open(data, password: password, limits: limits), limits: limits),
            limits: limits,
            allowMacros: allowMacros
        )
    }

    package init(
        package: OPCPackage,
        limits: SecurityLimits,
        allowMacros: Bool = false
    ) throws(OfficeError) {
        self = try PackageReader.read(
            package: package,
            limits: limits,
            allowMacros: allowMacros
        )
    }
}

enum PackageReader {
    static let commentAuthorsRelSuffix = "/commentAuthors"
    static let commentsRelSuffix = "/comments"

    struct CommentAuthorInfo {
        var name: String
        var initials: String
    }

    struct SlideEntry {
        var slideID: SlideID
        var xmlNumericID: String?
        var partPath: String
    }

    struct SlideReadContext {
        var package: OPCPackage
        var limits: SecurityLimits
        var theme: Theme
        var slideSize: OfficeSize
        var themePath: String?
        var slidePath: String
        var relsById: [String: OPCRelationship]
        var slideIDByPartPath: [String: SlideID]
        var shapeNamespaces: [String: String] = [:]
        var referencedTimingShapeIDs: Set<UInt32> = []
        var foldedShapes: [Int: TextBody] = [:]
        var recoveredDrawings: Set<SmartArtParts.Recovery> = []
        var diagramIDs: Set<String> = []
        var inDiagram = false
        /// What text without a language of its own is in.
        var defaultLanguage: String?
        /// Fills and lines of the theme, which styles of shapes refer to.
        lazy var formatScheme: SwiftOfficeCore.XMLElement? = (try? package.themeRoot(themePath ?? "/ppt/theme/theme1.xml", limits: limits))?
            .firstChild(localName: "themeElements")?.firstChild(localName: "fmtScheme")
        var hasSeveralTitles = false
        var hasSeveralSubtitles = false
        var elementCount: Int = 0
    }

    static func read(
        package: OPCPackage,
        limits: SecurityLimits,
        allowMacros: Bool = false
    ) throws(OfficeError) -> Presentation {
        let meter = ReadMeter(limits: limits)
        defer { withExtendedLifetime(meter) {} }
        let package = package.metered(by: meter)
        let detectedFormat = try package.officeFormat(allowMacros: allowMacros)
        guard detectedFormat == .presentation else {
            throw .wrongFileType("Expected a PresentationML (.pptx) package, found \(detectedFormat.rawValue)")
        }
        let variant = try package.officeVariant()
        let rootRels = relationshipsFromRoot(in: package)
        let presPath = resolvePresentationPartPath(from: rootRels)
        guard var presDoc = try package.xmlPart(presPath, limits: limits) else {
            throw .missingPart(presPath)
        }
        guard presDoc.root.localName == "presentation" else {
            throw .damaged("Expected a PresentationML presentation", part: presPath)
        }

        presDoc.root.bindRelationshipPrefixes()
        let (properties, propertyParts) = try readDocumentProperties(
            package: package, rootRels: rootRels, limits: limits
        )
        let presRels = mastersInOrder(package.relationships(for: presPath), of: presDoc.root)
        let theme = try readTheme(package: package, presPath: presPath, presRels: presRels, limits: limits)
        let (commentAuthors, consumedCommentAuthorPart) = readCommentAuthors(
            package: package, presPath: presPath, presRels: presRels, limits: limits
        )
        let customTableStyles = readCustomTableStyles(
            package: package, presPath: presPath, presRels: presRels, limits: limits
        )

        return try buildPresentationFromRoot(
            presRoot: presDoc.root,
            presPath: presPath,
            package: package,
            rootRels: rootRels,
            presRels: presRels,
            theme: theme,
            properties: properties,
            variant: variant,
            commentAuthors: commentAuthors,
            consumedCommentAuthorPart: consumedCommentAuthorPart,
            propertyParts: propertyParts,
            customTableStyles: customTableStyles,
            limits: limits
        )
    }

    private static func resolvePresentationPartPath(from rootRels: [OPCRelationship]) -> String {
        if let officeRel = rootRels.first(where: {
            isRelType($0.type, matching: OPCRelationshipTypes.officeDocument, suffix: "/officeDocument")
        }), !officeRel.isExternal {
            return OPCPackage.resolveTarget(officeRel.target, relativeTo: "")
        }
        return OPCPackage.normalizePartPath("/ppt/presentation.xml")
    }

    private static func buildPresentationFromRoot(
        presRoot: SwiftOfficeCore.XMLElement,
        presPath: String,
        package: OPCPackage,
        rootRels: [OPCRelationship],
        presRels: [OPCRelationship],
        theme: Theme,
        properties: DocumentProperties,
        variant: OfficePackageVariant,
        commentAuthors: [String: CommentAuthorInfo],
        consumedCommentAuthorPart: String?,
        propertyParts: [PreservedPackageStore.PropertyPart],
        customTableStyles: [String: ResolvedTableStylePalette],
        limits: SecurityLimits
    ) throws(OfficeError) -> Presentation {
        let slideSize = parseSlideSize(presRoot.firstChild(localName: "sldSz"))
        let defaultLanguage = parseDefaultLanguage(presRoot.firstChild(localName: "defaultTextStyle")) ?? "en-US"
        let preservedNotesMasterIdLst = presRoot.firstChild(localName: "notesMasterIdLst")
        let preservedHandoutMasterIdLst = presRoot.firstChild(localName: "handoutMasterIdLst")
        let handledPresChildren: Set<String> = [
            "sldMasterIdLst", "notesMasterIdLst", "handoutMasterIdLst", "sldIdLst", "sldSz", "notesSz"
        ]
        let preservedPresentationNodes = presRoot.elementChildren.filter {
            !handledPresChildren.contains($0.localName)
        }

        let (slideEntries, slideIDByPartPath, slideIDByNumericID) = try indexSlideEntries(
            in: presRoot, presPath: presPath, presRels: presRels, package: package, limits: limits
        )
        let sections = parseSections(in: presRoot, slideIDByNumericID: slideIDByNumericID)

        var originals: [String: PreservedPackageStore.OriginalSlide] = [:]
        var slides: [Slide] = []
        slides.reserveCapacity(slideEntries.count)
        var consumedSlideParts: Set<String> = []
        var consumedNotesParts: Set<String> = []
        var consumedCommentParts: Set<String> = []
        if let consumedCommentAuthorPart { consumedCommentParts.insert(consumedCommentAuthorPart) }

        var diagrams = SmartArtRecovery(package: package)
        for entry in slideEntries {
            consumedSlideParts.insert(entry.partPath)
            let result = try readSlide(
                entry: entry, package: package, diagrams: &diagrams, theme: theme, slideSize: slideSize, language: defaultLanguage,
                slideIDByPartPath: slideIDByPartPath, commentAuthors: commentAuthors, limits: limits
            )
            slides.append(result.model)
            originals[entry.partPath] = result
            if let notes = result.notes { consumedNotesParts.insert(notes.path) }
            if let comments = result.comments { consumedCommentParts.insert(comments.path) }
        }

        var preservedStore = buildPreservedStore(
            package: diagrams.package, presPath: presPath, rootRels: rootRels, presRels: presRels,
            consumedDocPropParts: Set(propertyParts.map(\.path)), consumedSlideParts: consumedSlideParts,
            consumedNotesParts: consumedNotesParts,
            consumedCommentParts: consumedCommentParts,
            preservedNotesMasterIdLst: preservedNotesMasterIdLst,
            preservedHandoutMasterIdLst: preservedHandoutMasterIdLst,
            preservedPresentationNodes: preservedPresentationNodes, customTableStyles: customTableStyles
        )
        preservedStore.importedPackage = package
        preservedStore.originalSlides = originals
        preservedStore.originalSlidePaths = slideEntries.map(\.partPath)
        preservedStore.originalSlideSize = slideSize
        preservedStore.propertyParts = propertyParts
        if package.isFromOffice2007(limits: limits) {
            preservedStore.office2007Charts = Set(package.partPaths.filter(package.isChart).map(OPCPackage.canonicalKey))
        }
        preservedStore.originalSections = sections
        preservedStore.originalPresentation = try originalPart(presPath, in: package, limits: limits)
        preservedStore.originalCommentAuthors = try originalPart(consumedCommentAuthorPart, in: package, limits: limits)
        preservedStore.presentationRootAttributes = presRoot.attributes
        preservedStore.importedTheme = theme
        preservedStore.importedDefaultLanguage = defaultLanguage

        var presentation = Presentation(
            slideSize: slideSize, theme: theme, defaultLanguage: defaultLanguage,
            properties: properties, sections: sections, slides: slides, variant: variant
        )
        presentation.preservedStore = preservedStore
        return presentation
    }

    /// The first master decides the theme. Its place among the relationships means nothing, and a save sorts them.
    private static func mastersInOrder(
        _ relationships: [OPCRelationship], of presentation: SwiftOfficeCore.XMLElement
    ) -> [OPCRelationship] {
        guard let list = presentation.firstChild(localName: "sldMasterIdLst") else { return relationships }
        var byID: [String: OPCRelationship] = [:]
        for rel in relationships where !rel.isExternal && rel.type.hasSuffix("/slideMaster") {
            byID[rel.id] = rel
        }
        var ordered: [OPCRelationship] = []
        for node in list.children(localName: "sldMasterId") {
            if let id = relIdAttribute(on: node), let rel = byID.removeValue(forKey: id) { ordered.append(rel) }
        }
        let listed = Set(ordered.map(\.id))
        return ordered + relationships.filter { !listed.contains($0.id) }
    }

    private static func originalPart(
        _ path: String?, in package: OPCPackage, limits: SecurityLimits
    ) throws(OfficeError) -> PreservedPackageStore.OriginalPart? {
        guard let path, let bytes = try package.partData(path, limits: limits) else { return nil }
        return .init(path, bytes: bytes, package: package)
    }

    private static func indexSlideEntries(
        in presRoot: SwiftOfficeCore.XMLElement,
        presPath: String,
        presRels: [OPCRelationship],
        package: OPCPackage,
        limits: SecurityLimits
    ) throws(OfficeError) -> ([SlideEntry], [String: SlideID], [String: SlideID]) {
        let presRelsById = Dictionary(presRels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let sldIdElements = presRoot.firstChild(localName: "sldIdLst")?.children(localName: "sldId") ?? []
        if sldIdElements.count > limits.maxSlideCount {
            throw .limitExceeded(
                "Slide count (\(sldIdElements.count)) exceeds limit of \(limits.maxSlideCount)"
            )
        }

        var slideEntries: [SlideEntry] = []
        var usedSlideIDs: Set<SlideID> = []
        var slideIDByPartPath: [String: SlideID] = [:]
        var slideIDByNumericID: [String: SlideID] = [:]

        for (index, sldIdEl) in sldIdElements.enumerated() {
            guard let rId = relIdAttribute("id", on: sldIdEl),
                  let rel = presRelsById[rId], !rel.isExternal,
                  isRelType(rel.type, matching: OPCRelationshipTypes.slide, suffix: "/slide") else { continue }
            let partPath = OPCPackage.resolveTarget(rel.target, relativeTo: presPath)
            guard slideIDByPartPath[partPath] == nil else { continue }
            let numericID = sldIdEl[attribute: "id"]
            var customNameID: SlideID?
            guard let slideDoc = try package.xmlPart(partPath, limits: limits) else { throw .missingPart(partPath) }
            if let cSldName = slideDoc.root.firstChild(localName: "cSld")?.attribute(localName: "name"),
               !cSldName.isEmpty {
                let candidate = SlideID(cSldName)
                if !usedSlideIDs.contains(candidate) { customNameID = candidate }
            }
            var candidateID = customNameID ?? SlideID(numericID.map { "slide-\($0)" } ?? "slide-\(index + 1)")
            if usedSlideIDs.contains(candidateID) {
                candidateID = SlideID("slide-\(index + 1)-\(rId)")
            }
            usedSlideIDs.insert(candidateID)
            slideIDByPartPath[partPath] = candidateID
            if let numericID { slideIDByNumericID[numericID] = candidateID }
            slideEntries.append(SlideEntry(slideID: candidateID, xmlNumericID: numericID, partPath: partPath))
        }
        return (slideEntries, slideIDByPartPath, slideIDByNumericID)
    }
}

// MARK: - Document Properties, Theme and Presentation Metadata

extension PackageReader {
    static func relationshipsFromRoot(in package: OPCPackage) -> [OPCRelationship] {
        let emptyRoot = package.relationships(for: "")
        return emptyRoot.isEmpty ? package.relationships(for: "/") : emptyRoot
    }

    static func isRelType(_ actual: String, matching expected: String, suffix: String) -> Bool {
        actual == expected || actual.hasSuffix(suffix)
    }

    static func relIdAttribute(_ localName: String = "id", on element: SwiftOfficeCore.XMLElement) -> String? {
        element.attributes.first { $0.localName == localName && element.isRelationshipAttribute($0) }?.value
    }

    static func readDocumentProperties(
        package: OPCPackage,
        rootRels: [OPCRelationship],
        limits: SecurityLimits
    ) throws(OfficeError) -> (DocumentProperties, [PreservedPackageStore.PropertyPart]) {
        var parts: [PreservedPackageStore.PropertyPart] = []
        for suffix in ["/core-properties", "/extended-properties", "/custom-properties"] {
            guard let rel = OPCPackage.documentPropertyRelationship(suffix, in: rootRels) else { continue }
            let path = OPCPackage.resolveTarget(rel.target, relativeTo: "/")
            guard let bytes = try package.partData(path, limits: limits) else { continue }
            parts.append(.init(
                id: rel.id, type: rel.type, path: path, contentType: package.overrideContentTypes[path], bytes: bytes
            ))
        }
        return (try package.readDocumentProperties(limits: limits), parts)
    }

    static func readTheme(
        package: OPCPackage,
        presPath: String,
        presRels: [OPCRelationship],
        limits: SecurityLimits
    ) throws(OfficeError) -> Theme {
        let (usesDarkMaster, themePath) = try resolveMasterDarkFlagAndThemePath(
            package: package, presPath: presPath, presRels: presRels, limits: limits
        )
        do {
            if let root = try package.themeRoot(themePath ?? "/ppt/theme/theme1.xml", limits: limits) {
                return parseTheme(root, usesDarkMaster: usesDarkMaster)
            }
        } catch {
            if case .limitExceeded = error { throw error }
            if themePath != nil { throw error }
        }
        var fallback = Theme.office
        fallback.usesDarkMasterBackground = usesDarkMaster
        return fallback
    }

    static func parseTheme(_ themeRoot: SwiftOfficeCore.XMLElement, usesDarkMaster: Bool) -> Theme {
        let name = nonEmpty(themeRoot.attribute(localName: "name")) ?? "Office Theme"
        let (palette, fonts) = parseThemeElements(themeRoot.firstChild(localName: "themeElements"))
        return Theme(name: name, palette: palette, fonts: fonts, usesDarkMasterBackground: usesDarkMaster)
    }

    private static func resolveMasterDarkFlagAndThemePath(
        package: OPCPackage,
        presPath: String,
        presRels: [OPCRelationship],
        limits: SecurityLimits
    ) throws(OfficeError) -> (Bool, String?) {
        var usesDarkMaster = false
        var themePath: String?
        if let masterRel = presRels.first(where: {
            !$0.isExternal && isRelType($0.type, matching: OPCRelationshipTypes.slideMaster, suffix: "/slideMaster")
        }) {
            let masterPath = OPCPackage.resolveTarget(masterRel.target, relativeTo: presPath)
            if let masterDoc = try package.xmlPart(masterPath, limits: limits),
               let clrMap = masterDoc.root.firstChild(localName: "clrMap") {
                let bg1 = clrMap.attribute(localName: "bg1")
                usesDarkMaster = (bg1 == "dk1" || bg1 == "dk2")
            }
            let masterRels = package.relationships(for: masterPath)
            if let themeRel = masterRels.first(where: {
                !$0.isExternal && isRelType($0.type, matching: OPCRelationshipTypes.theme, suffix: "/theme")
            }) {
                themePath = OPCPackage.resolveTarget(themeRel.target, relativeTo: masterPath)
            }
        }
        if themePath == nil,
           let presThemeRel = presRels.first(where: {
               !$0.isExternal && isRelType($0.type, matching: OPCRelationshipTypes.theme, suffix: "/theme")
           }) {
            themePath = OPCPackage.resolveTarget(presThemeRel.target, relativeTo: presPath)
        }
        return (usesDarkMaster, themePath)
    }

    private static func parseThemeElements(_ themeElements: SwiftOfficeCore.XMLElement?) -> (ThemePalette, ThemeFonts) {
        var palette = ThemePalette()
        var fonts = ThemeFonts()
        if let clrScheme = themeElements?.firstChild(localName: "clrScheme") {
            populateBaseColorScheme(&palette, from: clrScheme)
            populateAccentColorScheme(&palette, from: clrScheme)
        }
        if let fontScheme = themeElements?.firstChild(localName: "fontScheme") {
            if let majorEl = fontScheme.firstChild(localName: "majorFont") {
                (fonts.major, fonts.majorScriptOverrides) = parseThemeFontGroup(majorEl)
            }
            if let minorEl = fontScheme.firstChild(localName: "minorFont") {
                (fonts.minor, fonts.minorScriptOverrides) = parseThemeFontGroup(minorEl)
            }
        }
        return (palette, fonts)
    }

    private static func populateBaseColorScheme(_ palette: inout ThemePalette, from clrScheme: SwiftOfficeCore.XMLElement) {
        if let c = clrScheme.firstChild(localName: "dk1").flatMap(DrawingMLColorReader.read) { palette.dark1 = c }
        if let c = clrScheme.firstChild(localName: "lt1").flatMap(DrawingMLColorReader.read) { palette.light1 = c }
        if let c = clrScheme.firstChild(localName: "dk2").flatMap(DrawingMLColorReader.read) { palette.dark2 = c }
        if let c = clrScheme.firstChild(localName: "lt2").flatMap(DrawingMLColorReader.read) { palette.light2 = c }
        if let c = clrScheme.firstChild(localName: "hlink").flatMap(DrawingMLColorReader.read) { palette.hyperlink = c }
        if let c = clrScheme.firstChild(localName: "folHlink").flatMap(DrawingMLColorReader.read) { palette.followedHyperlink = c }
    }

    private static func populateAccentColorScheme(_ palette: inout ThemePalette, from clrScheme: SwiftOfficeCore.XMLElement) {
        if let c = clrScheme.firstChild(localName: "accent1").flatMap(DrawingMLColorReader.read) { palette.accent1 = c }
        if let c = clrScheme.firstChild(localName: "accent2").flatMap(DrawingMLColorReader.read) { palette.accent2 = c }
        if let c = clrScheme.firstChild(localName: "accent3").flatMap(DrawingMLColorReader.read) { palette.accent3 = c }
        if let c = clrScheme.firstChild(localName: "accent4").flatMap(DrawingMLColorReader.read) { palette.accent4 = c }
        if let c = clrScheme.firstChild(localName: "accent5").flatMap(DrawingMLColorReader.read) { palette.accent5 = c }
        if let c = clrScheme.firstChild(localName: "accent6").flatMap(DrawingMLColorReader.read) { palette.accent6 = c }
    }

    private static func parseThemeFontGroup(_ groupEl: SwiftOfficeCore.XMLElement) -> (FontSet, [String: String]) {
        let latin = nonEmpty(groupEl.firstChild(localName: "latin")?.attribute(localName: "typeface"))
        let ea = nonEmpty(groupEl.firstChild(localName: "ea")?.attribute(localName: "typeface"))
        let cs = nonEmpty(groupEl.firstChild(localName: "cs")?.attribute(localName: "typeface"))
        let sym = nonEmpty(groupEl.firstChild(localName: "sym")?.attribute(localName: "typeface"))
        var overrides: [String: String] = [:]
        for fontEl in groupEl.children(localName: "font") {
            if let script = nonEmpty(fontEl.attribute(localName: "script")),
               let typeface = nonEmpty(fontEl.attribute(localName: "typeface")) {
                overrides[script] = typeface
            }
        }
        return (FontSet(latin: latin, eastAsian: ea, complexScript: cs, symbol: sym), overrides)
    }

    static func parseSlideSize(_ sldSz: SwiftOfficeCore.XMLElement?) -> OfficeSize {
        guard let sldSz,
              let cxStr = sldSz.attribute(localName: "cx"),
              let cyStr = sldSz.attribute(localName: "cy"),
              let cx = Int64(cxStr),
              let cy = Int64(cyStr) else {
            return .widescreen16x9
        }
        return OfficeSize(width: .emu(cx), height: .emu(cy))
    }

    static func parseDefaultLanguage(_ defaultTextStyle: SwiftOfficeCore.XMLElement?) -> String? {
        guard let defaultTextStyle else { return nil }
        for child in defaultTextStyle.elementChildren {
            if let defRPr = child.firstChild(localName: "defRPr"),
               let lang = nonEmpty(defRPr.attribute(localName: "lang")) {
                return lang
            }
        }
        return nil
    }

    static func parseSections(
        in presRoot: SwiftOfficeCore.XMLElement,
        slideIDByNumericID: [String: SlideID]
    ) -> [Presentation.Section] {
        var sections: [Presentation.Section] = []
        func scanSectionList(_ sectionLst: SwiftOfficeCore.XMLElement) {
            for secEl in sectionLst.children(localName: "section") {
                let name = secEl.attribute(localName: "name") ?? ""
                let sldIdEls = secEl.firstChild(localName: "sldIdLst")?.children(localName: "sldId") ?? []
                let mappedIDs = sldIdEls.compactMap { el -> SlideID? in
                    el[attribute: "id"].flatMap { slideIDByNumericID[$0] }
                }
                sections.append(Presentation.Section(name: name, slideIDs: mappedIDs))
            }
        }
        if let directLst = presRoot.firstChild(localName: "sectionLst") { scanSectionList(directLst) }
        if let extLst = presRoot.firstChild(localName: "extLst") {
            for ext in extLst.children(localName: "ext") {
                if let secLst = ext.firstChild(localName: "sectionLst") { scanSectionList(secLst) }
            }
        }
        return sections
    }
}

// MARK: - Slide, Layout, Background, Transition and Notes

extension PackageReader {
    static func readSlide(
        entry: SlideEntry,
        package: OPCPackage,
        diagrams: inout SmartArtRecovery,
        theme: Theme,
        slideSize: OfficeSize,
        language: String,
        slideIDByPartPath: [String: SlideID],
        commentAuthors: [String: CommentAuthorInfo],
        limits: SecurityLimits
    ) throws(OfficeError) -> PreservedPackageStore.OriginalSlide {
        guard let bytes = try package.partData(entry.partPath, limits: limits) else {
            throw .missingPart(entry.partPath)
        }

        let slideRels = package.relationships(for: entry.partPath)
        let relsById = Dictionary(slideRels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Indexing needs only the name. Keep a full slide tree alive only while reading this slide.
        guard var sldRoot = try package.xmlPart(entry.partPath, limits: limits)?.root else { throw .missingPart(entry.partPath) }
        sldRoot.bindRelationshipPrefixes()

        var context = SlideReadContext(
            package: package,
            limits: limits,
            theme: theme,
            slideSize: slideSize,
            slidePath: entry.partPath,
            relsById: relsById,
            slideIDByPartPath: slideIDByPartPath,
            referencedTimingShapeIDs: collectTimingTargetShapeIDs(in: sldRoot)
        )
        context.defaultLanguage = language

        var layoutKind: SlideLayoutKind = .blank
        var customLayoutPath: String?
        if let layoutRel = slideRels.first(where: {
            isRelType($0.type, matching: OPCRelationshipTypes.slideLayout, suffix: "/slideLayout")
        }), !layoutRel.isExternal {
            let resolvedLayout = OPCPackage.resolveTarget(layoutRel.target, relativeTo: entry.partPath)
            customLayoutPath = resolvedLayout
            if let master = relatedPath(from: resolvedLayout, type: "/slideMaster", in: package) {
                context.themePath = relatedPath(from: master, type: "/theme", in: package)
            }
            if let layoutDoc = try package.xmlPart(resolvedLayout, limits: limits) {
                layoutKind = inferLayoutKind(from: layoutDoc.root)
            }
        }

        var slide = Slide(
            id: entry.slideID,
            layout: layoutKind,
            isHidden: parseOptionalBool(sldRoot.attribute(localName: "show")) == false,
            showsMasterShapes: parseOptionalBool(sldRoot.attribute(localName: "showMasterSp")) != false
        )
        slide.customLayoutPartPath = customLayoutPath
        slide.sourcePartPath = entry.partPath
        slide.sourceIdentity = UUID()
        slide.preservedRootAttributes = sldRoot.attributes.filter { $0.name != "show" && $0.name != "showMasterSp" }
        slide.preservedNumericSlideID = entry.xmlNumericID.flatMap(UInt32.init)

        try populateSlideBodyNodes(&slide, from: sldRoot, context: &context)
        let (notesPartPath, commentsPartPath, notesBodyIndex) = try readSlideAncillaryParts(
            for: &slide, entryPath: entry.partPath, slideRels: slideRels,
            commentAuthors: commentAuthors, context: context
        )

        let references = sldRoot.relationshipIDs
        var part = PreservedPackageStore.OriginalPart(entry.partPath, bytes: bytes, package: package)
        if !context.recoveredDrawings.isEmpty {
            try diagrams.restore(context, references: references, root: &sldRoot, slide: &slide, part: &part)
        }
        slide.markElements()
        return PreservedPackageStore.OriginalSlide(
            model: slide, part: part,
            notes: try originalPart(notesPartPath, in: package, limits: limits),
            comments: try originalPart(commentsPartPath, in: package, limits: limits),
            foldedShapes: context.foldedShapes, relationshipIDs: references.union(context.diagramIDs), notesBodyIndex: notesBodyIndex
        )
    }

    private static func collectTimingTargetShapeIDs(in sldRoot: SwiftOfficeCore.XMLElement) -> Set<UInt32> {
        var result: Set<UInt32> = []
        func visit(_ el: SwiftOfficeCore.XMLElement) {
            if el.localName == "spTgt",
               let spid = el.attribute(localName: "spid").flatMap(UInt32.init),
               spid >= 2 {
                result.insert(spid)
            }
            for child in el.elementChildren { visit(child) }
        }
        for child in sldRoot.elementChildren where child.localName == "timing" {
            visit(child)
        }
        return result
    }

    private static func populateSlideBodyNodes(
        _ slide: inout Slide,
        from sldRoot: SwiftOfficeCore.XMLElement,
        context: inout SlideReadContext
    ) throws(OfficeError) {
        for child in sldRoot.elementChildren {
            switch child.localName {
            case "cSld":
                if let bgEl = child.firstChild(localName: "bg") {
                    slide.background = try parseBackground(bgEl, context: &context)
                }
                if let spTree = child.firstChild(localName: "spTree") {
                    context.shapeNamespaces = MarkupCompatibility.collectNamespaces(on: child)
                    slide.elements = try parseShapeTree(spTree, slide: &slide, context: &context, isTopLevel: true)
                }
            case "clrMapOvr":
                slide.preservedSlideNodes.append(child)
            case "transition", "AlternateContent":
                slide.transition = transition(in: child) ?? slide.transition
                slide.preservedSlideNodes.append(child)
            default:
                slide.preservedSlideNodes.append(child)
            }
        }
    }

    private static func readSlideAncillaryParts(
        for slide: inout Slide,
        entryPath: String,
        slideRels: [OPCRelationship],
        commentAuthors: [String: CommentAuthorInfo],
        context: SlideReadContext
    ) throws(OfficeError) -> (String?, String?, Int?) {
        var notesBodyIndex: Int?
        var notesPartPath: String?
        if let notesRel = slideRels.first(where: {
            isRelType($0.type, matching: OPCRelationshipTypes.notesSlide, suffix: "/notesSlide")
        }), !notesRel.isExternal {
            let resolvedNotes = OPCPackage.resolveTarget(notesRel.target, relativeTo: entryPath)
            notesPartPath = resolvedNotes
            (slide.notes, notesBodyIndex) = try readSpeakerNotes(
                notesPath: resolvedNotes, package: context.package,
                slideIDByPartPath: context.slideIDByPartPath, limits: context.limits
            )
        }

        var commentsPartPath: String?
        if let commentsRel = slideRels.first(where: {
            $0.type.hasSuffix(commentsRelSuffix) && $0.type != ModernComments.relationshipType
        }),
           !commentsRel.isExternal {
            let resolvedComments = OPCPackage.resolveTarget(commentsRel.target, relativeTo: entryPath)
            commentsPartPath = resolvedComments
            slide.comments = readSlideComments(
                commentsPath: resolvedComments, package: context.package,
                authors: commentAuthors, limits: context.limits
            )
        }

        return (notesPartPath, commentsPartPath, notesBodyIndex)
    }

    private static func inferLayoutKind(from layoutRoot: SwiftOfficeCore.XMLElement) -> SlideLayoutKind {
        if let typeStr = layoutRoot.attribute(localName: "type"),
           let kind = SlideLayoutKind.from(ooxmlType: typeStr) {
            return kind
        }
        guard let spTree = layoutRoot.firstChild(localName: "cSld")?.firstChild(localName: "spTree") else {
            return .blank
        }
        var phTypes: Set<String> = []
        var bodyCount = 0
        for sp in spTree.children(localName: "sp") {
            if let ph = sp.firstChild(localName: "nvSpPr")?.firstChild(localName: "nvPr")?.firstChild(localName: "ph") {
                let t = ph.attribute(localName: "type") ?? "body"
                phTypes.insert(t)
                if t == "body" || t == "obj" { bodyCount += 1 }
            }
        }
        if phTypes.contains("ctrTitle") { return .titleSlide }
        if phTypes.contains("title") {
            if bodyCount >= 2 { return .twoContent }
            if bodyCount == 1 { return .titleAndContent }
            return .titleOnly
        }
        return .blank
    }

    static func relatedPath(from path: String, type: String, in package: OPCPackage) -> String? {
        package.relationships(for: path).first { !$0.isExternal && $0.type.hasSuffix(type) }
            .map { OPCPackage.resolveTarget($0.target, relativeTo: path) }
    }

    static func parseBackground(
        _ bgEl: SwiftOfficeCore.XMLElement,
        context: inout SlideReadContext
    ) throws(OfficeError) -> Slide.Background? {
        if let bgPr = bgEl.firstChild(localName: "bgPr") {
            if let solid = bgPr.firstChild(localName: "solidFill"),
               let color = DrawingMLColorReader.read(solid) {
                return .solid(color)
            }
            if let grad = bgPr.firstChild(localName: "gradFill") {
                switch parseGradientFill(grad) {
                case .linearGradient(let stops, let angle):
                    return .linearGradient(stops: stops, angleDegrees: angle)
                case .radialGradient(let stops, let cx, let cy):
                    return .radialGradient(stops: stops, centerX: cx, centerY: cy)
                case .pathGradient(let stops, _, let cx, let cy):
                    return .rectangularGradient(stops: stops, centerX: cx, centerY: cy)
                default:
                    break
                }
            }
            if let blipFill = bgPr.firstChild(localName: "blipFill"),
               let blip = blipFill.firstChild(localName: "blip"),
               let asset = try resolveImageAsset(from: blip, context: &context) {
                return .picture(asset, opacityPercent: parseOpacity(of: blip))
            }
        }
        if let bgRef = bgEl.firstChild(localName: "bgRef"),
           let idxStr = bgRef.attribute(localName: "idx"),
           let idx = Int(idxStr),
           idx != 0,
           let baseColor = DrawingMLColorReader.read(bgRef) {
            let reference = SwiftOfficeCore.XMLElement("a:style", elements: [
                SwiftOfficeCore.XMLElement("a:fillRef", [("idx", String(idx))], elements: bgRef.elementChildren)
            ])
            switch parseFill(in: nil, styleEl: reference, theme: context.formatScheme) {
            case .solid(let color): return .solid(color)
            case .linearGradient(let stops, let angle): return .linearGradient(stops: stops, angleDegrees: angle)
            case .radialGradient(let stops, let cx, let cy): return .radialGradient(stops: stops, centerX: cx, centerY: cy)
            case .pathGradient(let stops, _, let cx, let cy): return .rectangularGradient(stops: stops, centerX: cx, centerY: cy)
            case .none, .picture, .pattern: return .solid(baseColor)
            }
        }
        return nil
    }

    /// What the model has of `p:transition`, also inside of a choice for newer versions.
    static func transition(in node: SwiftOfficeCore.XMLElement) -> Slide.Transition? {
        if node.localName == "transition" { return parseTransition(node) }
        return ["Choice", "Fallback"].lazy
            .compactMap { node.firstChild(localName: $0)?.firstChild(localName: "transition").flatMap(parseTransition) }.first
    }

    private static func parseTransition(_ transEl: SwiftOfficeCore.XMLElement) -> Slide.Transition? {
        let advancesOnClick = parseOptionalBool(transEl.attribute(localName: "advClick")) != false
        let advanceAfter = transEl.attribute(localName: "advTm").flatMap(Int.init)
        let duration: Int = if let durStr = transEl.attribute(localName: "dur"), let ms = Int(durStr) {
            ms
        } else {
            switch transEl.attribute(localName: "spd") {
            case "slow": 1_000
            case "med": 750
            case "fast": 300
            default: 500
            }
        }

        let effectChildren = transEl.elementChildren.filter { $0.localName != "sndAc" && $0.localName != "extLst" }
        guard let effectEl = effectChildren.first else {
            if advanceAfter != nil || !advancesOnClick {
                return Slide.Transition(
                    .none, durationMilliseconds: duration,
                    advancesOnClick: advancesOnClick, advanceAfterMilliseconds: advanceAfter
                )
            }
            return nil
        }

        return buildTransitionEffect(
            from: effectEl,
            duration: duration,
            advancesOnClick: advancesOnClick,
            advanceAfterMilliseconds: advanceAfter
        )
    }

    private static func buildTransitionEffect(
        from effectEl: SwiftOfficeCore.XMLElement,
        duration: Int,
        advancesOnClick: Bool,
        advanceAfterMilliseconds advAfter: Int?
    ) -> Slide.Transition? {
        let thru = parseOptionalBool(effectEl.attribute(localName: "thruBlk")) == true
        let dir = effectEl.attribute(localName: "dir").flatMap(Slide.Transition.Direction.init(rawValue:))
        func make(
            _ effect: Slide.Transition.Effect,
            direction: Slide.Transition.Direction? = nil,
            orientation: Slide.Transition.Orientation? = nil,
            splitDir: Slide.Transition.SplitDirection? = nil,
            thruBlk: Bool = false,
            morphOpt: Slide.Transition.MorphOption? = nil
        ) -> Slide.Transition {
            Slide.Transition(
                effect, durationMilliseconds: duration, advancesOnClick: advancesOnClick,
                advanceAfterMilliseconds: advAfter, direction: direction,
                orientation: orientation, splitDirection: splitDir,
                goesThroughBlack: thruBlk, morphOption: morphOpt
            )
        }
        switch effectEl.localName {
        case "morph":
            let opt = effectEl.attribute(localName: "option").flatMap(Slide.Transition.MorphOption.init(rawValue:))
            return make(.morph, morphOpt: opt)
        case "fade": return make(.fade, thruBlk: thru)
        case "cut": return make(.cut, thruBlk: thru)
        case "push": return make(.push, direction: dir)
        case "wipe": return make(.wipe, direction: dir)
        case "split":
            let orient = effectEl.attribute(localName: "orient").flatMap(Slide.Transition.Orientation.init(rawValue:))
            let sDir = effectEl.attribute(localName: "dir").flatMap(Slide.Transition.SplitDirection.init(rawValue:))
            return make(.split, orientation: orient, splitDir: sDir)
        case "dissolve": return make(.dissolve)
        default: return nil
        }
    }

    private static func readSpeakerNotes(
        notesPath: String,
        package: OPCPackage,
        slideIDByPartPath: [String: SlideID],
        limits: SecurityLimits
    ) throws(OfficeError) -> (SpeakerNotes?, Int?) {
        guard let notesDoc = try package.xmlPart(notesPath, limits: limits),
              let spTree = notesDoc.root.firstChild(localName: "cSld")?.firstChild(localName: "spTree") else {
            return (nil, nil)
        }
        let notesRels = package.relationships(for: notesPath)
        let relsById = Dictionary(notesRels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var notesContext = SlideReadContext(
            package: package, limits: limits, theme: .office, slideSize: .widescreen16x9,
            slidePath: notesPath, relsById: relsById, slideIDByPartPath: slideIDByPartPath
        )

        var firstBody: Int?
        for (index, sp) in spTree.children(localName: "sp").enumerated() {
            let ph = sp.firstChild(localName: "nvSpPr")?.firstChild(localName: "nvPr")?.firstChild(localName: "ph")
            let phType = ph?.attribute(localName: "type")
            let phIdx = ph?.attribute(localName: "idx")
            guard phType == "body" || (phType == nil && (phIdx == "1" || phIdx == "3")) else { continue }
            if firstBody == nil { firstBody = index }
            if let txBodyEl = sp.firstChild(localName: "txBody") {
                let body = parseTextBody(txBodyEl, context: &notesContext)
                if !body.plainText.isEmpty { return (SpeakerNotes(body), index) }
            }
        }
        return (nil, firstBody)
    }
}
