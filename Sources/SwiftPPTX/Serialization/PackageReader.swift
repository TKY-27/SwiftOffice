import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

extension Presentation {
    public init(
        contentsOf url: URL,
        limits: SecurityLimits = .standard,
        allowMacroAndTemplateVariants: Bool = false
    ) throws(OfficeError) {
        try self.init(
            data: limits.readLocalFile(url),
            limits: limits,
            allowMacroAndTemplateVariants: allowMacroAndTemplateVariants
        )
    }

    public init(
        data: Data,
        limits: SecurityLimits = .standard,
        allowMacroAndTemplateVariants: Bool = false
    ) throws(OfficeError) {
        try self.init(
            package: OPCPackage(data: data, limits: limits),
            limits: limits,
            allowMacroAndTemplateVariants: allowMacroAndTemplateVariants
        )
    }

    package init(
        package: OPCPackage,
        limits: SecurityLimits,
        allowMacroAndTemplateVariants: Bool = false
    ) throws(OfficeError) {
        self = try PackageReader.read(
            package: package,
            limits: limits,
            allowMacroAndTemplateVariants: allowMacroAndTemplateVariants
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
        var slideSize: SlideSize
        var slidePath: String
        var relsById: [String: OPCRelationship]
        var slideIDByPartPath: [String: SlideID]
        var referencedTimingShapeIDs: Set<UInt32> = []
        var consumedRelIds: Set<String> = []
        var consumedChartParts: Set<String> = []
        var elementCount: Int = 0
    }

    struct SlideReadResult {
        var slide: Slide
        var notesPartPath: String?
        var commentsPartPath: String?
        var consumedChartParts: Set<String>
        var extraRelationships: [PreservedRelationship]
    }

    static func read(
        package: OPCPackage,
        limits: SecurityLimits,
        allowMacroAndTemplateVariants: Bool = false
    ) throws(OfficeError) -> Presentation {
        let detectedFormat = try package.officeFormat(allowMacroAndTemplateVariants: allowMacroAndTemplateVariants)
        guard detectedFormat == .pptx else {
            throw .invalidArchive("Expected a PresentationML (.pptx) package, found \(detectedFormat.rawValue)")
        }
        let variant = try package.officeVariant()
        if !allowMacroAndTemplateVariants && variant.isMacroEnabled {
            throw .invalidArchive(
                "Presentation variant '\(variant.rawValue)' requires allowMacroAndTemplateVariants: true"
            )
        }

        let rootRels = relationshipsFromRoot(in: package)
        let presPath = resolvePresentationPartPath(from: rootRels)
        guard let presDoc = try package.xmlPart(presPath, limits: limits) else {
            throw .missingRequiredPart(presPath)
        }
        guard presDoc.root.localName == "presentation" else {
            throw .malformedXML(part: presPath, reason: "Expected a PresentationML presentation")
        }

        let (properties, consumedDocPropParts) = try readDocumentProperties(
            package: package, rootRels: rootRels, limits: limits
        )
        let presRels = package.relationships(for: presPath)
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
            consumedDocPropParts: consumedDocPropParts,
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
        consumedDocPropParts: Set<String>,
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

        var slides: [Slide] = []
        slides.reserveCapacity(slideEntries.count)
        var consumedSlideParts: Set<String> = []
        var consumedNotesParts: Set<String> = []
        var consumedChartParts: Set<String> = []
        var consumedCommentParts: Set<String> = []
        if let consumedCommentAuthorPart { consumedCommentParts.insert(consumedCommentAuthorPart) }
        var slideExtraRelationships: [String: [PreservedRelationship]] = [:]

        for entry in slideEntries {
            consumedSlideParts.insert(entry.partPath)
            let result = try readSlide(
                entry: entry, package: package, theme: theme, slideSize: slideSize,
                slideIDByPartPath: slideIDByPartPath, commentAuthors: commentAuthors, limits: limits
            )
            slides.append(result.slide)
            if let notesPath = result.notesPartPath { consumedNotesParts.insert(notesPath) }
            if let commentPath = result.commentsPartPath { consumedCommentParts.insert(commentPath) }
            consumedChartParts.formUnion(result.consumedChartParts)
            if !result.extraRelationships.isEmpty {
                slideExtraRelationships[entry.partPath] = result.extraRelationships
            }
        }

        var preservedStore = buildPreservedStore(
            package: package, presPath: presPath, rootRels: rootRels, presRels: presRels,
            consumedDocPropParts: consumedDocPropParts, consumedSlideParts: consumedSlideParts,
            consumedNotesParts: consumedNotesParts, consumedChartParts: consumedChartParts,
            consumedCommentParts: consumedCommentParts, slideExtraRelationships: slideExtraRelationships,
            preservedNotesMasterIdLst: preservedNotesMasterIdLst,
            preservedHandoutMasterIdLst: preservedHandoutMasterIdLst,
            preservedPresentationNodes: preservedPresentationNodes, customTableStyles: customTableStyles
        )
        preservedStore.importedTheme = theme
        preservedStore.importedDefaultLanguage = defaultLanguage

        var presentation = Presentation(
            slideSize: slideSize, theme: theme, defaultLanguage: defaultLanguage,
            properties: properties, sections: sections, slides: slides, variant: variant
        )
        presentation.preservedStore = preservedStore
        return presentation
    }

    private static func indexSlideEntries(
        in presRoot: SwiftOfficeCore.XMLElement,
        presPath: String,
        presRels: [OPCRelationship],
        package: OPCPackage,
        limits: SecurityLimits
    ) throws(OfficeError) -> ([SlideEntry], [String: SlideID], [String: SlideID]) {
        let presRelsById = Dictionary(uniqueKeysWithValues: presRels.map { ($0.id, $0) })
        let sldIdElements = presRoot.firstChild(localName: "sldIdLst")?.children(localName: "sldId") ?? []
        if sldIdElements.count > limits.maxSlideCount {
            throw .securityLimitExceeded(
                "Slide count (\(sldIdElements.count)) exceeds limit of \(limits.maxSlideCount)"
            )
        }

        var slideEntries: [SlideEntry] = []
        var usedSlideIDs: Set<SlideID> = []
        var slideIDByPartPath: [String: SlideID] = [:]
        var slideIDByNumericID: [String: SlideID] = [:]

        for (index, sldIdEl) in sldIdElements.enumerated() {
            guard let rId = relIdAttribute("id", on: sldIdEl),
                  let rel = presRelsById[rId],
                  !rel.isExternal else { continue }
            let partPath = OPCPackage.resolveTarget(rel.target, relativeTo: presPath)
            let numericID = sldIdEl[attribute: "id"]
            var customNameID: SlideID?
            if let slideDoc = try package.xmlPart(partPath, limits: limits),
               let cSldName = slideDoc.root.firstChild(localName: "cSld")?.attribute(localName: "name"),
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

// MARK: - Document Properties, Theme & Presentation Metadata

extension PackageReader {
    static func relationshipsFromRoot(in package: OPCPackage) -> [OPCRelationship] {
        let emptyRoot = package.relationships(for: "")
        return emptyRoot.isEmpty ? package.relationships(for: "/") : emptyRoot
    }

    static func isRelType(_ actual: String, matching expected: String, suffix: String) -> Bool {
        actual == expected || actual.hasSuffix(suffix)
    }

    static func relIdAttribute(_ localName: String = "id", on element: SwiftOfficeCore.XMLElement) -> String? {
        if let exact = element[attribute: "r:\(localName)"] { return exact }
        return element.attributes.first(where: { $0.prefix != nil && $0.localName == localName })?.value
    }

    static func readDocumentProperties(
        package: OPCPackage,
        rootRels: [OPCRelationship],
        limits: SecurityLimits
    ) throws(OfficeError) -> (DocumentProperties, Set<String>) {
        var props = DocumentProperties()
        var consumed: Set<String> = []

        let corePath = resolveRootTarget(
            in: rootRels, type: OPCRelationshipTypes.coreProperties,
            suffix: "/coreProperties", fallback: "/docProps/core.xml"
        )
        if let coreDoc = try package.xmlPart(corePath, limits: limits) {
            consumed.insert(corePath)
            populateCoreProperties(&props, from: coreDoc.root)
        }

        let appPath = resolveRootTarget(
            in: rootRels, type: OPCRelationshipTypes.extendedProperties,
            suffix: "/extendedProperties", fallback: "/docProps/app.xml"
        )
        if let appDoc = try package.xmlPart(appPath, limits: limits) {
            consumed.insert(appPath)
            props.company = nonEmptyElementText(appDoc.root.firstChild(localName: "Company"))
            props.manager = nonEmptyElementText(appDoc.root.firstChild(localName: "Manager"))
            props.application = nonEmptyElementText(appDoc.root.firstChild(localName: "Application"))
            props.appVersion = nonEmptyElementText(appDoc.root.firstChild(localName: "AppVersion"))
            props.totalEditingMinutes = nonEmptyElementText(appDoc.root.firstChild(localName: "TotalTime")).flatMap(Int.init)
        }

        let unified = try package.readDocumentProperties(limits: limits)
        if props.revision == nil { props.revision = unified.revision }
        if props.contentStatus == nil { props.contentStatus = unified.contentStatus }
        if props.lastPrinted == nil { props.lastPrinted = unified.lastPrinted }
        props.customProperties = unified.customProperties
        let customPath = OPCPackage.normalizePartPath("/docProps/custom.xml")
        if package.hasPart(customPath) { consumed.insert(customPath) }

        return (props, consumed)
    }

    private static func resolveRootTarget(
        in rootRels: [OPCRelationship],
        type: String,
        suffix: String,
        fallback: String
    ) -> String {
        if let rel = rootRels.first(where: { isRelType($0.type, matching: type, suffix: suffix) }),
           !rel.isExternal {
            return OPCPackage.resolveTarget(rel.target, relativeTo: "")
        }
        return OPCPackage.normalizePartPath(fallback)
    }

    private static func populateCoreProperties(
        _ props: inout DocumentProperties,
        from root: SwiftOfficeCore.XMLElement
    ) {
        props.title = nonEmptyElementText(root.firstChild(localName: "title"))
        props.subject = nonEmptyElementText(root.firstChild(localName: "subject"))
        props.author = nonEmptyElementText(root.firstChild(localName: "creator"))
        props.lastModifiedBy = nonEmptyElementText(root.firstChild(localName: "lastModifiedBy"))
        props.description = nonEmptyElementText(root.firstChild(localName: "description"))
        props.category = nonEmptyElementText(root.firstChild(localName: "category"))
        if let kwElement = root.firstChild(localName: "keywords") {
            let valueChildren = kwElement.children(localName: "value")
            if !valueChildren.isEmpty {
                props.keywords = valueChildren.compactMap {
                    nonEmpty($0.textContent.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            } else if let raw = nonEmptyElementText(kwElement) {
                props.keywords = raw
                    .split(whereSeparator: { $0 == "," || $0 == ";" })
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            }
        }
        if let createdStr = nonEmptyElementText(root.firstChild(localName: "created")) {
            props.created = parseISO8601Date(createdStr)
        }
        if let modifiedStr = nonEmptyElementText(root.firstChild(localName: "modified")) {
            props.modified = parseISO8601Date(modifiedStr)
        }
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
        let resolvedThemePath = themePath ?? OPCPackage.normalizePartPath("/ppt/theme/theme1.xml")
        guard let themeDoc = try package.xmlPart(resolvedThemePath, limits: limits) else {
            var fallback = Theme.office
            fallback.usesDarkMasterBackground = usesDarkMaster
            return fallback
        }

        let themeRoot = themeDoc.root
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
            isRelType($0.type, matching: OPCRelationshipTypes.slideMaster, suffix: "/slideMaster")
        }), !masterRel.isExternal {
            let masterPath = OPCPackage.resolveTarget(masterRel.target, relativeTo: presPath)
            if let masterDoc = try package.xmlPart(masterPath, limits: limits),
               let clrMap = masterDoc.root.firstChild(localName: "clrMap") {
                let bg1 = clrMap.attribute(localName: "bg1")
                usesDarkMaster = (bg1 == "dk1" || bg1 == "dk2")
            }
            let masterRels = package.relationships(for: masterPath)
            if let themeRel = masterRels.first(where: {
                isRelType($0.type, matching: OPCRelationshipTypes.theme, suffix: "/theme")
            }), !themeRel.isExternal {
                themePath = OPCPackage.resolveTarget(themeRel.target, relativeTo: masterPath)
            }
        }
        if themePath == nil,
           let presThemeRel = presRels.first(where: {
               isRelType($0.type, matching: OPCRelationshipTypes.theme, suffix: "/theme")
           }), !presThemeRel.isExternal {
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

    static func parseSlideSize(_ sldSz: SwiftOfficeCore.XMLElement?) -> SlideSize {
        guard let sldSz,
              let cxStr = sldSz.attribute(localName: "cx"),
              let cyStr = sldSz.attribute(localName: "cy"),
              let cx = Int64(cxStr),
              let cy = Int64(cyStr) else {
            return .widescreen16x9
        }
        return SlideSize(width: .emu(cx), height: .emu(cy))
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

// MARK: - Slide, Layout, Background, Transition & Notes

extension PackageReader {
    static func readSlide(
        entry: SlideEntry,
        package: OPCPackage,
        theme: Theme,
        slideSize: SlideSize,
        slideIDByPartPath: [String: SlideID],
        commentAuthors: [String: CommentAuthorInfo],
        limits: SecurityLimits
    ) throws(OfficeError) -> SlideReadResult {
        guard let slideDoc = try package.xmlPart(entry.partPath, limits: limits) else {
            throw .missingRequiredPart(entry.partPath)
        }

        let slideRels = package.relationships(for: entry.partPath)
        let relsById = Dictionary(slideRels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let sldRoot = slideDoc.root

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

        var layoutKind: SlideLayoutKind = .blank
        var customLayoutPath: String?
        if let layoutRel = slideRels.first(where: {
            isRelType($0.type, matching: OPCRelationshipTypes.slideLayout, suffix: "/slideLayout")
        }), !layoutRel.isExternal {
            context.consumedRelIds.insert(layoutRel.id)
            let resolvedLayout = OPCPackage.resolveTarget(layoutRel.target, relativeTo: entry.partPath)
            customLayoutPath = resolvedLayout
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
        slide.preservedNumericSlideID = entry.xmlNumericID.flatMap(UInt32.init)

        try populateSlideBodyNodes(&slide, from: sldRoot, context: &context)
        let (notesPartPath, commentsPartPath, extraRels) = try readSlideAncillaryPartsAndRels(
            for: &slide, entryPath: entry.partPath, slideRels: slideRels,
            relsById: relsById, commentAuthors: commentAuthors, context: &context
        )

        return SlideReadResult(
            slide: slide,
            notesPartPath: notesPartPath,
            commentsPartPath: commentsPartPath,
            consumedChartParts: context.consumedChartParts,
            extraRelationships: extraRels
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
                    slide.elements = try parseShapeTree(spTree, slide: &slide, context: &context, isTopLevel: true)
                }
            case "clrMapOvr":
                if child.firstChild(localName: "overrideClrMapping") != nil
                    || child.firstChild(localName: "masterClrMapping") == nil {
                    slide.preservedSlideNodes.append(child)
                }
            case "transition":
                if let parsed = parseTransition(child) {
                    slide.transition = parsed
                } else {
                    slide.preservedSlideNodes.append(child)
                }
            case "AlternateContent":
                let choiceTrans = child.firstChild(localName: "Choice")?.firstChild(localName: "transition")
                let fbTrans = child.firstChild(localName: "Fallback")?.firstChild(localName: "transition")
                if let parsed = choiceTrans.flatMap(parseTransition) ?? fbTrans.flatMap(parseTransition) {
                    slide.transition = parsed
                } else {
                    slide.preservedSlideNodes.append(child)
                }
            default:
                slide.preservedSlideNodes.append(child)
            }
        }
    }

    private static func readSlideAncillaryPartsAndRels(
        for slide: inout Slide,
        entryPath: String,
        slideRels: [OPCRelationship],
        relsById: [String: OPCRelationship],
        commentAuthors: [String: CommentAuthorInfo],
        context: inout SlideReadContext
    ) throws(OfficeError) -> (String?, String?, [PreservedRelationship]) {
        var extraRels: [PreservedRelationship] = []
        var seenExtraIds: Set<String> = []
        for node in slide.preservedSlideNodes {
            let collected = collectRelationships(in: node, relsById: relsById, consumedIds: &context.consumedRelIds)
            for rel in collected where seenExtraIds.insert(rel.oldId).inserted {
                extraRels.append(rel)
            }
        }

        var notesPartPath: String?
        if let notesRel = slideRels.first(where: {
            isRelType($0.type, matching: OPCRelationshipTypes.notesSlide, suffix: "/notesSlide")
        }), !notesRel.isExternal {
            context.consumedRelIds.insert(notesRel.id)
            let resolvedNotes = OPCPackage.resolveTarget(notesRel.target, relativeTo: entryPath)
            notesPartPath = resolvedNotes
            slide.notes = try readSpeakerNotes(
                notesPath: resolvedNotes, package: context.package,
                slideIDByPartPath: context.slideIDByPartPath, limits: context.limits
            )
        }

        var commentsPartPath: String?
        if let commentsRel = slideRels.first(where: { $0.type.hasSuffix(commentsRelSuffix) }),
           !commentsRel.isExternal {
            context.consumedRelIds.insert(commentsRel.id)
            let resolvedComments = OPCPackage.resolveTarget(commentsRel.target, relativeTo: entryPath)
            commentsPartPath = resolvedComments
            slide.comments = readSlideComments(
                commentsPath: resolvedComments, package: context.package,
                authors: commentAuthors, limits: context.limits
            )
        }

        for rel in slideRels where !context.consumedRelIds.contains(rel.id) {
            if isRelType(rel.type, matching: OPCRelationshipTypes.slideLayout, suffix: "/slideLayout")
                || isRelType(rel.type, matching: OPCRelationshipTypes.notesSlide, suffix: "/notesSlide")
                || rel.type.hasSuffix(commentsRelSuffix) {
                continue
            }
            if seenExtraIds.insert(rel.id).inserted {
                extraRels.append(
                    PreservedRelationship(oldId: rel.id, type: rel.type, target: rel.target, isExternal: rel.isExternal)
                )
            }
        }
        return (notesPartPath, commentsPartPath, extraRels)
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
                default:
                    break
                }
            }
            if let blipFill = bgPr.firstChild(localName: "blipFill"),
               let blip = blipFill.firstChild(localName: "blip"),
               let asset = try resolveImageAsset(from: blip, context: &context) {
                return .picture(asset)
            }
        }
        if let bgRef = bgEl.firstChild(localName: "bgRef"),
           let idxStr = bgRef.attribute(localName: "idx"),
           let idx = Int(idxStr),
           idx != 0,
           let baseColor = DrawingMLColorReader.read(bgRef) {
            return resolveThemeBackgroundFill(index: idx, phColor: baseColor, package: context.package)
                ?? .solid(baseColor)
        }
        return nil
    }

    private static func resolveThemeBackgroundFill(
        index: Int,
        phColor: SlideColor,
        package: OPCPackage
    ) -> Slide.Background? {
        let listIndex = index >= 1001 ? (index - 1001) : (index - 1)
        guard listIndex >= 0 else { return nil }
        let themePath = package.partPaths.sorted().first {
            $0.hasPrefix("/ppt/theme/") && $0.hasSuffix(".xml") && !$0.hasSuffix(".rels")
        } ?? "/ppt/theme/theme1.xml"
        guard let themeDoc = try? package.xmlPart(themePath) else { return nil }
        let fmtScheme = themeDoc.root.firstChild(localName: "themeElements")?.firstChild(localName: "fmtScheme")
        let styleList = index >= 1001
            ? fmtScheme?.firstChild(localName: "bgFillStyleLst")
            : fmtScheme?.firstChild(localName: "fillStyleLst")
        guard let children = styleList?.elementChildren, listIndex < children.count else { return nil }

        let templateFill = substitutePhColor(in: children[listIndex], with: phColor)
        if templateFill.localName == "solidFill", let c = DrawingMLColorReader.read(templateFill) {
            return .solid(c)
        }
        if templateFill.localName == "gradFill" {
            switch parseGradientFill(templateFill) {
            case .linearGradient(let stops, let angle):
                return .linearGradient(stops: stops, angleDegrees: angle)
            case .radialGradient(let stops, let cx, let cy):
                return .radialGradient(stops: stops, centerX: cx, centerY: cy)
            default:
                break
            }
        }
        return nil
    }

    private static func substitutePhColor(
        in element: SwiftOfficeCore.XMLElement,
        with phColor: SlideColor
    ) -> SwiftOfficeCore.XMLElement {
        if element.localName == "schemeClr", element.attribute(localName: "val") == "phClr" {
            var replacement = DrawingMLXML.color(phColor)
            for child in element.elementChildren { replacement.append(child) }
            return replacement
        }
        var copy = element
        copy.children = element.children.map { child in
            switch child {
            case .text(let s): .text(s)
            case .element(let el): .element(substitutePhColor(in: el, with: phColor))
            }
        }
        return copy
    }

    private static func parseTransition(_ transEl: SwiftOfficeCore.XMLElement) -> Slide.Transition? {
        let advanceOnClick = parseOptionalBool(transEl.attribute(localName: "advClick")) != false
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
            if advanceAfter != nil || !advanceOnClick {
                return Slide.Transition(
                    .none, durationMilliseconds: duration,
                    advanceOnClick: advanceOnClick, advanceAfterMilliseconds: advanceAfter
                )
            }
            return nil
        }

        return buildTransitionEffect(
            from: effectEl,
            duration: duration,
            advanceOnClick: advanceOnClick,
            advanceAfterMilliseconds: advanceAfter
        )
    }

    private static func buildTransitionEffect(
        from effectEl: SwiftOfficeCore.XMLElement,
        duration: Int,
        advanceOnClick: Bool,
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
                effect, durationMilliseconds: duration, advanceOnClick: advanceOnClick,
                advanceAfterMilliseconds: advAfter, direction: direction,
                orientation: orientation, splitDirection: splitDir,
                throughBlack: thruBlk, morphOption: morphOpt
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
    ) throws(OfficeError) -> SpeakerNotes? {
        guard let notesDoc = try package.xmlPart(notesPath, limits: limits),
              let spTree = notesDoc.root.firstChild(localName: "cSld")?.firstChild(localName: "spTree") else {
            return nil
        }
        let notesRels = package.relationships(for: notesPath)
        let relsById = Dictionary(notesRels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var notesContext = SlideReadContext(
            package: package, limits: limits, theme: .office, slideSize: .widescreen16x9,
            slidePath: notesPath, relsById: relsById, slideIDByPartPath: slideIDByPartPath
        )

        for sp in spTree.children(localName: "sp") {
            let ph = sp.firstChild(localName: "nvSpPr")?.firstChild(localName: "nvPr")?.firstChild(localName: "ph")
            let phType = ph?.attribute(localName: "type")
            let phIdx = ph?.attribute(localName: "idx")
            guard phType == "body" || (phType == nil && (phIdx == "1" || phIdx == "3")) else { continue }
            if let txBodyEl = sp.firstChild(localName: "txBody") {
                let body = parseTextBody(txBodyEl, context: &notesContext)
                if !body.plainText.isEmpty { return SpeakerNotes(body) }
            }
        }
        return nil
    }
}
