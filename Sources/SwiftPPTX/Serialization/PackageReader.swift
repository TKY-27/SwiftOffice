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
        var consumedRelIds: Set<String> = []
        var consumedChartParts: Set<String> = []
        var elementCount: Int = 0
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
        let presPath: String
        if let officeRel = rootRels.first(where: {
            isRelType($0.type, matching: OPCRelationshipTypes.officeDocument, suffix: "/officeDocument")
        }), !officeRel.isExternal {
            presPath = OPCPackage.resolveTarget(officeRel.target, relativeTo: "")
        } else {
            presPath = OPCPackage.normalizePartPath("/ppt/presentation.xml")
        }

        guard let presDoc = try package.xmlPart(presPath, limits: limits) else {
            throw .missingRequiredPart(presPath)
        }

        guard presDoc.root.localName == "presentation" else {
            throw .malformedXML(part: presPath, reason: "Expected a PresentationML presentation")
        }
        let (properties, consumedDocPropParts) = try readDocumentProperties(
            package: package,
            rootRels: rootRels,
            limits: limits
        )

        let presRels = package.relationships(for: presPath)
        let theme = try readTheme(
            package: package,
            presPath: presPath,
            presRels: presRels,
            limits: limits
        )
        let (commentAuthors, consumedCommentAuthorPart) = readCommentAuthors(
            package: package,
            presPath: presPath,
            presRels: presRels,
            limits: limits
        )
        let customTableStyles = readCustomTableStyles(
            package: package,
            presPath: presPath,
            presRels: presRels,
            limits: limits
        )

        let presRoot = presDoc.root
        let slideSize = parseSlideSize(presRoot.firstChild(localName: "sldSz"))
        let defaultLanguage = parseDefaultLanguage(presRoot.firstChild(localName: "defaultTextStyle")) ?? "en-US"
        let preservedHandoutMasterIdLst = presRoot.firstChild(localName: "handoutMasterIdLst")
        let handledPresChildren: Set<String> = [
            "sldMasterIdLst", "notesMasterIdLst", "handoutMasterIdLst",
            "sldIdLst", "sldSz", "notesSz"
        ]
        let preservedPresentationNodes = presRoot.elementChildren.filter {
            !handledPresChildren.contains($0.localName)
        }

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
                  !rel.isExternal else {
                continue
            }
            let partPath = OPCPackage.resolveTarget(rel.target, relativeTo: presPath)
            let numericID = sldIdEl[attribute: "id"]
            var customNameID: SlideID?
            if let slideDoc = try package.xmlPart(partPath, limits: limits),
               let cSldName = slideDoc.root.firstChild(localName: "cSld")?.attribute(localName: "name"),
               !cSldName.isEmpty {
                let candidate = SlideID(cSldName)
                if !usedSlideIDs.contains(candidate) {
                    customNameID = candidate
                }
            }
            var candidateID = customNameID ?? SlideID(numericID.map { "slide-\($0)" } ?? "slide-\(index + 1)")
            if usedSlideIDs.contains(candidateID) {
                candidateID = SlideID("slide-\(index + 1)-\(rId)")
            }
            usedSlideIDs.insert(candidateID)
            slideIDByPartPath[partPath] = candidateID
            if let numericID {
                slideIDByNumericID[numericID] = candidateID
            }
            slideEntries.append(SlideEntry(slideID: candidateID, xmlNumericID: numericID, partPath: partPath))
        }

        let sections = parseSections(in: presRoot, slideIDByNumericID: slideIDByNumericID)

        var slides: [Slide] = []
        slides.reserveCapacity(slideEntries.count)

        var consumedSlideParts: Set<String> = []
        var consumedNotesParts: Set<String> = []
        var consumedChartParts: Set<String> = []
        var consumedCommentParts: Set<String> = []
        if let consumedCommentAuthorPart {
            consumedCommentParts.insert(consumedCommentAuthorPart)
        }
        var slideExtraRelationships: [String: [PreservedRelationship]] = [:]

        for entry in slideEntries {
            consumedSlideParts.insert(entry.partPath)
            let result = try readSlide(
                entry: entry,
                package: package,
                theme: theme,
                slideSize: slideSize,
                slideIDByPartPath: slideIDByPartPath,
                commentAuthors: commentAuthors,
                limits: limits
            )
            slides.append(result.slide)
            if let notesPath = result.notesPartPath {
                consumedNotesParts.insert(notesPath)
            }
            if let commentPath = result.commentsPartPath {
                consumedCommentParts.insert(commentPath)
            }
            consumedChartParts.formUnion(result.consumedChartParts)
            if !result.extraRelationships.isEmpty {
                slideExtraRelationships[entry.partPath] = result.extraRelationships
            }
        }

        let preservedStore = buildPreservedStore(
            package: package,
            presPath: presPath,
            rootRels: rootRels,
            presRels: presRels,
            consumedDocPropParts: consumedDocPropParts,
            consumedSlideParts: consumedSlideParts,
            consumedNotesParts: consumedNotesParts,
            consumedChartParts: consumedChartParts,
            consumedCommentParts: consumedCommentParts,
            slideExtraRelationships: slideExtraRelationships,
            preservedHandoutMasterIdLst: preservedHandoutMasterIdLst,
            preservedPresentationNodes: preservedPresentationNodes,
            customTableStyles: customTableStyles
        )

        var presentation = Presentation(
            slideSize: slideSize,
            theme: theme,
            defaultLanguage: defaultLanguage,
            properties: properties,
            sections: sections,
            slides: slides,
            variant: variant
        )
        presentation.preservedStore = preservedStore
        return presentation
    }
}

// MARK: - Document Properties, Theme & Presentation Metadata

extension PackageReader {
    static func relationshipsFromRoot(in package: OPCPackage) -> [OPCRelationship] {
        let emptyRoot = package.relationships(for: "")
        if !emptyRoot.isEmpty { return emptyRoot }
        return package.relationships(for: "/")
    }

    static func isRelType(_ actual: String, matching expected: String, suffix: String) -> Bool {
        actual == expected || actual.hasSuffix(suffix)
    }

    static func relIdAttribute(_ localName: String = "id", on element: SwiftOfficeCore.XMLElement) -> String? {
        if let exact = element[attribute: "r:\(localName)"] {
            return exact
        }
        return element.attributes.first(where: { $0.prefix != nil && $0.localName == localName })?.value
    }

    static func readDocumentProperties(
        package: OPCPackage,
        rootRels: [OPCRelationship],
        limits: SecurityLimits
    ) throws(OfficeError) -> (DocumentProperties, Set<String>) {
        var props = DocumentProperties()
        var consumed: Set<String> = []

        let corePath: String
        if let rel = rootRels.first(where: { isRelType($0.type, matching: OPCRelationshipTypes.coreProperties, suffix: "/coreProperties") }),
           !rel.isExternal {
            corePath = OPCPackage.resolveTarget(rel.target, relativeTo: "")
        } else {
            corePath = OPCPackage.normalizePartPath("/docProps/core.xml")
        }

        if let coreDoc = try package.xmlPart(corePath, limits: limits) {
            consumed.insert(corePath)
            let root = coreDoc.root
            props.title = nonEmptyElementText(root.firstChild(localName: "title"))
            props.subject = nonEmptyElementText(root.firstChild(localName: "subject"))
            props.author = nonEmptyElementText(root.firstChild(localName: "creator"))
            props.lastModifiedBy = nonEmptyElementText(root.firstChild(localName: "lastModifiedBy"))
            props.description = nonEmptyElementText(root.firstChild(localName: "description"))
            props.category = nonEmptyElementText(root.firstChild(localName: "category"))
            if let kwElement = root.firstChild(localName: "keywords") {
                let valueChildren = kwElement.children(localName: "value")
                if !valueChildren.isEmpty {
                    props.keywords = valueChildren.compactMap { nonEmpty($0.textContent.trimmingCharacters(in: .whitespacesAndNewlines)) }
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

        let appPath: String
        if let rel = rootRels.first(where: { isRelType($0.type, matching: OPCRelationshipTypes.extendedProperties, suffix: "/extendedProperties") }),
           !rel.isExternal {
            appPath = OPCPackage.resolveTarget(rel.target, relativeTo: "")
        } else {
            appPath = OPCPackage.normalizePartPath("/docProps/app.xml")
        }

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
        if package.hasPart(customPath) {
            consumed.insert(customPath)
        }

        return (props, consumed)
    }

    static func readTheme(
        package: OPCPackage,
        presPath: String,
        presRels: [OPCRelationship],
        limits: SecurityLimits
    ) throws(OfficeError) -> Theme {
        var masterPath: String?
        if let masterRel = presRels.first(where: { isRelType($0.type, matching: OPCRelationshipTypes.slideMaster, suffix: "/slideMaster") }),
           !masterRel.isExternal {
            masterPath = OPCPackage.resolveTarget(masterRel.target, relativeTo: presPath)
        }

        var usesDarkMaster = false
        var themePath: String?

        if let masterPath {
            if let masterDoc = try package.xmlPart(masterPath, limits: limits),
               let clrMap = masterDoc.root.firstChild(localName: "clrMap") {
                let bg1 = clrMap.attribute(localName: "bg1")
                usesDarkMaster = (bg1 == "dk1" || bg1 == "dk2")
            }
            let masterRels = package.relationships(for: masterPath)
            if let themeRel = masterRels.first(where: { isRelType($0.type, matching: OPCRelationshipTypes.theme, suffix: "/theme") }),
               !themeRel.isExternal {
                themePath = OPCPackage.resolveTarget(themeRel.target, relativeTo: masterPath)
            }
        }

        if themePath == nil,
           let presThemeRel = presRels.first(where: { isRelType($0.type, matching: OPCRelationshipTypes.theme, suffix: "/theme") }),
           !presThemeRel.isExternal {
            themePath = OPCPackage.resolveTarget(presThemeRel.target, relativeTo: presPath)
        }

        let resolvedThemePath = themePath ?? OPCPackage.normalizePartPath("/ppt/theme/theme1.xml")
        guard let themeDoc = try package.xmlPart(resolvedThemePath, limits: limits) else {
            var fallback = Theme.office
            fallback.usesDarkMasterBackground = usesDarkMaster
            return fallback
        }

        let themeRoot = themeDoc.root
        let name = nonEmpty(themeRoot.attribute(localName: "name")) ?? "Office Theme"
        var palette = ThemePalette()
        var fonts = ThemeFonts()

        if let themeElements = themeRoot.firstChild(localName: "themeElements") {
            if let clrScheme = themeElements.firstChild(localName: "clrScheme") {
                if let c = clrScheme.firstChild(localName: "dk1").flatMap(DrawingMLColorReader.read) { palette.dark1 = c }
                if let c = clrScheme.firstChild(localName: "lt1").flatMap(DrawingMLColorReader.read) { palette.light1 = c }
                if let c = clrScheme.firstChild(localName: "dk2").flatMap(DrawingMLColorReader.read) { palette.dark2 = c }
                if let c = clrScheme.firstChild(localName: "lt2").flatMap(DrawingMLColorReader.read) { palette.light2 = c }
                if let c = clrScheme.firstChild(localName: "accent1").flatMap(DrawingMLColorReader.read) { palette.accent1 = c }
                if let c = clrScheme.firstChild(localName: "accent2").flatMap(DrawingMLColorReader.read) { palette.accent2 = c }
                if let c = clrScheme.firstChild(localName: "accent3").flatMap(DrawingMLColorReader.read) { palette.accent3 = c }
                if let c = clrScheme.firstChild(localName: "accent4").flatMap(DrawingMLColorReader.read) { palette.accent4 = c }
                if let c = clrScheme.firstChild(localName: "accent5").flatMap(DrawingMLColorReader.read) { palette.accent5 = c }
                if let c = clrScheme.firstChild(localName: "accent6").flatMap(DrawingMLColorReader.read) { palette.accent6 = c }
                if let c = clrScheme.firstChild(localName: "hlink").flatMap(DrawingMLColorReader.read) { palette.hyperlink = c }
                if let c = clrScheme.firstChild(localName: "folHlink").flatMap(DrawingMLColorReader.read) { palette.followedHyperlink = c }
            }

            if let fontScheme = themeElements.firstChild(localName: "fontScheme") {
                if let majorEl = fontScheme.firstChild(localName: "majorFont") {
                    let (fontSet, overrides) = parseThemeFontGroup(majorEl)
                    fonts.major = fontSet
                    fonts.majorScriptOverrides = overrides
                }
                if let minorEl = fontScheme.firstChild(localName: "minorFont") {
                    let (fontSet, overrides) = parseThemeFontGroup(minorEl)
                    fonts.minor = fontSet
                    fonts.minorScriptOverrides = overrides
                }
            }
        }

        return Theme(
            name: name,
            palette: palette,
            fonts: fonts,
            usesDarkMasterBackground: usesDarkMaster
        )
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
                    guard let numID = el[attribute: "id"] else { return nil }
                    return slideIDByNumericID[numID]
                }
                sections.append(Presentation.Section(name: name, slideIDs: mappedIDs))
            }
        }

        if let directLst = presRoot.firstChild(localName: "sectionLst") {
            scanSectionList(directLst)
        }
        if let extLst = presRoot.firstChild(localName: "extLst") {
            for ext in extLst.children(localName: "ext") {
                if let secLst = ext.firstChild(localName: "sectionLst") {
                    scanSectionList(secLst)
                }
            }
        }
        return sections
    }
}

// MARK: - Slide, Layout, Background, Transition & Notes

extension PackageReader {
    struct SlideReadResult {
        var slide: Slide
        var notesPartPath: String?
        var commentsPartPath: String?
        var consumedChartParts: Set<String>
        var extraRelationships: [PreservedRelationship]
    }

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
        var relsById: [String: OPCRelationship] = [:]
        for rel in slideRels {
            relsById[rel.id] = rel
        }

        var context = SlideReadContext(
            package: package,
            limits: limits,
            theme: theme,
            slideSize: slideSize,
            slidePath: entry.partPath,
            relsById: relsById,
            slideIDByPartPath: slideIDByPartPath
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

        let sldRoot = slideDoc.root
        let isHidden = parseOptionalBool(sldRoot.attribute(localName: "show")) == false
        let showsMasterShapes = parseOptionalBool(sldRoot.attribute(localName: "showMasterSp")) != false

        var slide = Slide(
            id: entry.slideID,
            layout: layoutKind,
            isHidden: isHidden,
            showsMasterShapes: showsMasterShapes
        )
        slide.customLayoutPartPath = customLayoutPath
        slide.sourcePartPath = entry.partPath

        for child in sldRoot.elementChildren {
            switch child.localName {
            case "cSld":
                if let bgEl = child.firstChild(localName: "bg") {
                    slide.background = try parseBackground(bgEl, context: &context)
                }
                if let spTree = child.firstChild(localName: "spTree") {
                    slide.elements = try parseShapeTree(
                        spTree,
                        slide: &slide,
                        context: &context,
                        isTopLevel: true
                    )
                }
            case "clrMapOvr":
                if child.firstChild(localName: "overrideClrMapping") != nil {
                    slide.preservedSlideNodes.append(child)
                }
            case "transition":
                if let parsed = parseTransition(child) {
                    slide.transition = parsed
                } else {
                    slide.preservedSlideNodes.append(child)
                }
            case "AlternateContent":
                if let choice = child.firstChild(localName: "Choice"),
                   let transEl = choice.firstChild(localName: "transition"),
                   let parsed = parseTransition(transEl) {
                    slide.transition = parsed
                } else if let fallback = child.firstChild(localName: "Fallback"),
                          let transEl = fallback.firstChild(localName: "transition"),
                          let parsed = parseTransition(transEl) {
                    slide.transition = parsed
                } else {
                    slide.preservedSlideNodes.append(child)
                }
            default:
                slide.preservedSlideNodes.append(child)
            }
        }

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
            let resolvedNotes = OPCPackage.resolveTarget(notesRel.target, relativeTo: entry.partPath)
            notesPartPath = resolvedNotes
            slide.notes = try readSpeakerNotes(
                notesPath: resolvedNotes,
                package: package,
                slideIDByPartPath: slideIDByPartPath,
                limits: limits
            )
        }

        var commentsPartPath: String?
        if let commentsRel = slideRels.first(where: { $0.type.hasSuffix(commentsRelSuffix) }),
           !commentsRel.isExternal {
            context.consumedRelIds.insert(commentsRel.id)
            let resolvedComments = OPCPackage.resolveTarget(commentsRel.target, relativeTo: entry.partPath)
            commentsPartPath = resolvedComments
            slide.comments = readSlideComments(
                commentsPath: resolvedComments,
                package: package,
                authors: commentAuthors,
                limits: limits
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
                    PreservedRelationship(
                        oldId: rel.id,
                        type: rel.type,
                        target: rel.target,
                        isExternal: rel.isExternal
                    )
                )
            }
        }

        return SlideReadResult(
            slide: slide,
            notesPartPath: notesPartPath,
            commentsPartPath: commentsPartPath,
            consumedChartParts: context.consumedChartParts,
            extraRelationships: extraRels
        )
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
                if t == "body" || t == "obj" {
                    bodyCount += 1
                }
            }
        }
        if phTypes.contains("ctrTitle") {
            return .titleSlide
        }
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
            if let themeFill = resolveThemeBackgroundFill(index: idx, phColor: baseColor, package: context.package) {
                return themeFill
            }
            return .solid(baseColor)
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
        let styleList = index >= 1001
            ? themeDoc.root.firstChild(localName: "themeElements")?
                .firstChild(localName: "fmtScheme")?
                .firstChild(localName: "bgFillStyleLst")
            : themeDoc.root.firstChild(localName: "themeElements")?
                .firstChild(localName: "fmtScheme")?
                .firstChild(localName: "fillStyleLst")
        guard let children = styleList?.elementChildren, listIndex < children.count else {
            return nil
        }
        let templateFill = substitutePhColor(in: children[listIndex], with: phColor)
        if templateFill.localName == "solidFill",
           let c = DrawingMLColorReader.read(templateFill) {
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
            for child in element.elementChildren {
                replacement.append(child)
            }
            return replacement
        }
        var copy = element
        copy.children = element.children.map { child in
            switch child {
            case .text(let s):
                return .text(s)
            case .element(let el):
                return .element(substitutePhColor(in: el, with: phColor))
            }
        }
        return copy
    }

    private static func parseTransition(_ transEl: SwiftOfficeCore.XMLElement) -> Slide.Transition? {
        let advanceOnClick = parseOptionalBool(transEl.attribute(localName: "advClick")) != false
        let advanceAfter = transEl.attribute(localName: "advTm").flatMap(Int.init)
        let duration: Int
        if let durStr = transEl.attribute(localName: "dur"), let ms = Int(durStr) {
            duration = ms
        } else {
            switch transEl.attribute(localName: "spd") {
            case "slow": duration = 1_000
            case "med": duration = 750
            case "fast": duration = 300
            default: duration = 500
            }
        }

        let effectChildren = transEl.elementChildren.filter { $0.localName != "sndAc" && $0.localName != "extLst" }
        guard let effectEl = effectChildren.first else {
            if advanceAfter != nil || !advanceOnClick {
                return Slide.Transition(
                    .none,
                    durationMilliseconds: duration,
                    advanceOnClick: advanceOnClick,
                    advanceAfterMilliseconds: advanceAfter
                )
            }
            return nil
        }

        let effect: Slide.Transition.Effect
        var direction: Slide.Transition.Direction?
        var orientation: Slide.Transition.Orientation?
        var splitDir: Slide.Transition.SplitDirection?
        var throughBlack = false
        var morphOption: Slide.Transition.MorphOption?

        switch effectEl.localName {
        case "morph":
            effect = .morph
            morphOption = effectEl.attribute(localName: "option").flatMap(Slide.Transition.MorphOption.init(rawValue:))
        case "fade":
            effect = .fade
            throughBlack = parseOptionalBool(effectEl.attribute(localName: "thruBlk")) == true
        case "cut":
            effect = .cut
            throughBlack = parseOptionalBool(effectEl.attribute(localName: "thruBlk")) == true
        case "push":
            effect = .push
            direction = effectEl.attribute(localName: "dir").flatMap(Slide.Transition.Direction.init(rawValue:))
        case "wipe":
            effect = .wipe
            direction = effectEl.attribute(localName: "dir").flatMap(Slide.Transition.Direction.init(rawValue:))
        case "split":
            effect = .split
            orientation = effectEl.attribute(localName: "orient").flatMap(Slide.Transition.Orientation.init(rawValue:))
            splitDir = effectEl.attribute(localName: "dir").flatMap(Slide.Transition.SplitDirection.init(rawValue:))
        case "dissolve":
            effect = .dissolve
        default:
            return nil
        }

        return Slide.Transition(
            effect,
            durationMilliseconds: duration,
            advanceOnClick: advanceOnClick,
            advanceAfterMilliseconds: advanceAfter,
            direction: direction,
            orientation: orientation,
            splitDirection: splitDir,
            throughBlack: throughBlack,
            morphOption: morphOption
        )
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
        var relsById: [String: OPCRelationship] = [:]
        for rel in notesRels { relsById[rel.id] = rel }

        var notesContext = SlideReadContext(
            package: package,
            limits: limits,
            theme: .office,
            slideSize: .widescreen16x9,
            slidePath: notesPath,
            relsById: relsById,
            slideIDByPartPath: slideIDByPartPath
        )

        for sp in spTree.children(localName: "sp") {
            let ph = sp.firstChild(localName: "nvSpPr")?.firstChild(localName: "nvPr")?.firstChild(localName: "ph")
            let phType = ph?.attribute(localName: "type")
            let phIdx = ph?.attribute(localName: "idx")
            guard phType == "body" || (phType == nil && (phIdx == "1" || phIdx == "3")) else {
                continue
            }
            if let txBodyEl = sp.firstChild(localName: "txBody") {
                let body = parseTextBody(txBodyEl, context: &notesContext)
                if !body.plainText.isEmpty {
                    return SpeakerNotes(body)
                }
            }
        }
        return nil
    }
}

// MARK: - Shape Tree Parsing

extension PackageReader {
    private static func incrementElementCount(in context: inout SlideReadContext) throws(OfficeError) {
        context.elementCount += 1
        if context.elementCount > context.limits.maxElementsPerSlide {
            throw .securityLimitExceeded(
                "Slide element count (\(context.elementCount)) exceeds limit of \(context.limits.maxElementsPerSlide)"
            )
        }
    }

    static func parseShapeTree(
        _ container: SwiftOfficeCore.XMLElement,
        slide: inout Slide,
        context: inout SlideReadContext,
        isTopLevel: Bool
    ) throws(OfficeError) -> [SlideElement] {
        var elements: [SlideElement] = []

        for child in container.elementChildren {
            switch child.localName {
            case "nvGrpSpPr", "grpSpPr":
                continue
            case "sp":
                try incrementElementCount(in: &context)
                if let parsed = try parseShape(child, slide: &slide, context: &context, isTopLevel: isTopLevel) {
                    elements.append(parsed)
                }
            case "pic":
                try incrementElementCount(in: &context)
                elements.append(try parsePicture(child, context: &context))
            case "graphicFrame":
                try incrementElementCount(in: &context)
                elements.append(try parseGraphicFrame(child, context: &context))
            case "cxnSp":
                try incrementElementCount(in: &context)
                elements.append(.connector(parseConnector(child, context: &context)))
            case "grpSp":
                try incrementElementCount(in: &context)
                elements.append(.group(try parseGroup(child, slide: &slide, context: &context)))
            default:
                try incrementElementCount(in: &context)
                elements.append(.preserved(makePreservedElement(child, name: nil, frame: nil, context: &context)))
            }
        }

        return elements
    }

    private static func parseShape(
        _ sp: SwiftOfficeCore.XMLElement,
        slide: inout Slide,
        context: inout SlideReadContext,
        isTopLevel: Bool
    ) throws(OfficeError) -> SlideElement? {
        let nvSpPr = sp.firstChild(localName: "nvSpPr")
        let cNvPr = nvSpPr?.firstChild(localName: "cNvPr")
        let cNvSpPr = nvSpPr?.firstChild(localName: "cNvSpPr")
        let nvPr = nvSpPr?.firstChild(localName: "nvPr")
        let spPr = sp.firstChild(localName: "spPr")
        let styleEl = sp.firstChild(localName: "style")

        let name = nonEmpty(cNvPr?.attribute(localName: "name"))
        let altText = nonEmpty(cNvPr?.attribute(localName: "descr"))
        let isDecorative = parseIsDecorative(cNvPr)
        let (frame, hasExplicitXfrm, rotation, flipH, flipV) = parseTransform(spPr?.firstChild(localName: "xfrm"))

        var parsedCustomGeom: CustomGeometry?
        if let custEl = spPr?.firstChild(localName: "custGeom") {
            guard let cg = try? CustomGeometry(xmlElement: custEl) else {
                return .preserved(
                    makePreservedElement(
                        sp,
                        name: name,
                        frame: hasExplicitXfrm ? frame : nil,
                        context: &context
                    )
                )
            }
            parsedCustomGeom = cg
        }
        var shapeBlipFill: FillStyle?
        if let bf = spPr?.firstChild(localName: "blipFill") {
            guard let blip = bf.firstChild(localName: "blip"),
                  let asset = try resolveImageAsset(from: blip, context: &context) else {
                return .preserved(
                    makePreservedElement(
                        sp,
                        name: name,
                        frame: hasExplicitXfrm ? frame : nil,
                        context: &context
                    )
                )
            }
            var crop = ImageCrop.none
            if let srcRect = bf.firstChild(localName: "srcRect") {
                let l = (Double(srcRect.attribute(localName: "l") ?? "0") ?? 0) / 1_000.0
                let t = (Double(srcRect.attribute(localName: "t") ?? "0") ?? 0) / 1_000.0
                let r = (Double(srcRect.attribute(localName: "r") ?? "0") ?? 0) / 1_000.0
                let b = (Double(srcRect.attribute(localName: "b") ?? "0") ?? 0) / 1_000.0
                crop = ImageCrop(leadingPercent: l, topPercent: t, trailingPercent: r, bottomPercent: b)
            }
            shapeBlipFill = .picture(asset, crop: crop)
        }

        let hyperlink = parseHyperlink(cNvPr?.firstChild(localName: "hlinkClick"), context: &context)
        let placeholder: PlaceholderDescriptor? = nvPr?.firstChild(localName: "ph").map { phEl in
            PlaceholderDescriptor(
                type: nonEmpty(phEl.attribute(localName: "type")),
                index: phEl.attribute(localName: "idx").flatMap(Int.init),
                size: nonEmpty(phEl.attribute(localName: "sz")),
                orientation: nonEmpty(phEl.attribute(localName: "orient"))
            )
        }

        let prstGeomEl = spPr?.firstChild(localName: "prstGeom")
        let geometryName = nonEmpty(prstGeomEl?.attribute(localName: "prst"))
        let adjustments = parseAdjustments(prstGeomEl?.firstChild(localName: "avLst"))
        let fill = shapeBlipFill ?? parseFill(in: spPr, styleEl: styleEl)
        let stroke = parseStroke(spPr?.firstChild(localName: "ln"), styleEl: styleEl)
        let shadow = parseShadow(spPr?.firstChild(localName: "effectLst"))
        let textBody = sp.firstChild(localName: "txBody").map { parseTextBody($0, context: &context) }

        if isTopLevel, let ph = placeholder {
            let plain = textBody?.plainText ?? ""
            let isUnstyledConvenienceCandidate = fill == .none
                && stroke == nil
                && shadow == nil
                && parsedCustomGeom == nil
                && (prstGeomEl == nil || geometryName == "rect")
                && adjustments.isEmpty
                && rotation == .zero
                && !flipH
                && !flipV
                && hyperlink == nil
                && isPlainUnstyledBody(textBody)
            let isPureInherited = !hasExplicitXfrm && prstGeomEl == nil && isUnstyledConvenienceCandidate

            let isSubtitleSlot = ph.type == "subTitle"
                || ((slide.layout == .sectionHeader || slide.layout == .titleAndContent || slide.layout == .titleOnly || slide.layout == .blank)
                    && (ph.type == "body" || ph.type == nil)
                    && ph.index == 1)

            if ph.type == "title" || ph.type == "ctrTitle" {
                let isSyntheticBlankTitle = slide.layout == .blank
                    && hasExplicitXfrm
                    && isUnstyledConvenienceCandidate
                    && frame == slide.layout.defaultTitleFrame(for: context.slideSize)
                if isPureInherited || isSyntheticBlankTitle {
                    if slide.title == nil {
                        slide.title = plain
                    }
                    return nil
                }
                if slide.title == nil, !plain.isEmpty {
                    slide.title = plain
                }
            } else if isSubtitleSlot {
                let isSyntheticExplicitSubtitle = (slide.layout == .titleOnly || slide.layout == .blank || ph.type == "subTitle")
                    && hasExplicitXfrm
                    && isUnstyledConvenienceCandidate
                    && frame == slide.layout.defaultContentFrame(for: context.slideSize)
                if isPureInherited || isSyntheticExplicitSubtitle {
                    if slide.subtitle == nil {
                        slide.subtitle = plain
                    }
                    return nil
                }
                if slide.subtitle == nil, !plain.isEmpty {
                    slide.subtitle = plain
                }
            }
        }

        let isTxBox = parseOptionalBool(cNvSpPr?.attribute(localName: "txBox")) == true
        let isTextBoxCandidate = parsedCustomGeom == nil && (
            (placeholder != nil && prstGeomEl == nil)
            || (isTxBox && (geometryName == nil || geometryName == "rect"))
        )

        if isTextBoxCandidate && shadow == nil && adjustments.isEmpty && !flipH && !flipV && !isDecorative {
            return .textBox(
                TextBox(
                    textBody ?? TextBody(""),
                    frame: hasExplicitXfrm ? frame : .zero,
                    fill: fill,
                    stroke: stroke,
                    rotation: rotation,
                    name: name,
                    altText: altText,
                    hyperlink: hyperlink,
                    placeholder: placeholder
                )
            )
        }

        return .shape(
            AutoShape(
                PresetGeometry(geometryName ?? "rect"),
                customGeometry: parsedCustomGeom,
                frame: hasExplicitXfrm ? frame : .zero,
                fill: fill,
                stroke: stroke,
                shadow: shadow,
                text: textBody,
                adjustments: adjustments,
                rotation: rotation,
                isFlippedHorizontally: flipH,
                isFlippedVertically: flipV,
                name: name,
                altText: altText,
                isDecorative: isDecorative,
                hyperlink: hyperlink,
                placeholder: placeholder
            )
        )
    }

    private static func isPlainUnstyledBody(_ body: TextBody?) -> Bool {
        guard let body else { return true }
        let defaultStyle = TextStyle()
        let defaultParaStyle = ParagraphStyle()
        guard body.insets == .defaultText,
              body.verticalAnchor == .top,
              body.wrapsText,
              body.autofit == .none,
              body.direction == .horizontal,
              body.columnCount == 1 else {
            return false
        }
        for para in body.paragraphs {
            var normalizedParaStyle = para.style
            if normalizedParaStyle.bullet == .none {
                normalizedParaStyle.bullet = .inherited
            }
            if normalizedParaStyle != defaultParaStyle { return false }
            for run in para.runs {
                var normalizedRunStyle = run.style
                normalizedRunStyle.language = nil
                if run.hyperlink != nil || normalizedRunStyle != defaultStyle {
                    return false
                }
                if case .field = run.content {
                    return false
                }
            }
        }
        return true
    }

    private static func parsePicture(
        _ pic: SwiftOfficeCore.XMLElement,
        context: inout SlideReadContext
    ) throws(OfficeError) -> SlideElement {
        let nvPicPr = pic.firstChild(localName: "nvPicPr")
        let cNvPr = nvPicPr?.firstChild(localName: "cNvPr")
        let nvPr = nvPicPr?.firstChild(localName: "nvPr")
        let blipFill = pic.firstChild(localName: "blipFill")
        let spPr = pic.firstChild(localName: "spPr")
        let styleEl = pic.firstChild(localName: "style")

        let name = nonEmpty(cNvPr?.attribute(localName: "name"))
        let altText = nonEmpty(cNvPr?.attribute(localName: "descr"))
        let (frame, hasExplicitXfrm, rotation, _, _) = parseTransform(spPr?.firstChild(localName: "xfrm"))

        guard let blip = blipFill?.firstChild(localName: "blip"),
              let asset = try resolveImageAsset(from: blip, context: &context) else {
            return .preserved(
                makePreservedElement(
                    pic,
                    name: name,
                    frame: hasExplicitXfrm ? frame : nil,
                    context: &context
                )
            )
        }

        let isDecorative = parseIsDecorative(cNvPr)
        let hyperlink = parseHyperlink(cNvPr?.firstChild(localName: "hlinkClick"), context: &context)
        let placeholder: PlaceholderDescriptor? = nvPr?.firstChild(localName: "ph").map { phEl in
            PlaceholderDescriptor(
                type: nonEmpty(phEl.attribute(localName: "type")),
                index: phEl.attribute(localName: "idx").flatMap(Int.init),
                size: nonEmpty(phEl.attribute(localName: "sz")),
                orientation: nonEmpty(phEl.attribute(localName: "orient"))
            )
        }

        let crop: ImageCrop
        if let srcRect = blipFill?.firstChild(localName: "srcRect") {
            let l = (Double(srcRect.attribute(localName: "l") ?? "0") ?? 0) / 1_000.0
            let t = (Double(srcRect.attribute(localName: "t") ?? "0") ?? 0) / 1_000.0
            let r = (Double(srcRect.attribute(localName: "r") ?? "0") ?? 0) / 1_000.0
            let b = (Double(srcRect.attribute(localName: "b") ?? "0") ?? 0) / 1_000.0
            crop = ImageCrop(leadingPercent: l, topPercent: t, trailingPercent: r, bottomPercent: b)
        } else {
            crop = .none
        }

        var opacity = 100.0
        if let alphaMod = blip.firstChild(localName: "alphaModFix"),
           let amtStr = alphaMod.attribute(localName: "amt"),
           let amt = Double(amtStr) {
            opacity = amt / 1_000.0
        }

        let maskName = nonEmpty(spPr?.firstChild(localName: "prstGeom")?.attribute(localName: "prst")) ?? "rect"
        let stroke = parseStroke(spPr?.firstChild(localName: "ln"), styleEl: styleEl)
        let shadow = parseShadow(spPr?.firstChild(localName: "effectLst"))

        return .picture(
            Picture(
                asset,
                frame: hasExplicitXfrm ? frame : .zero,
                placement: .stretch,
                crop: crop,
                maskGeometry: PresetGeometry(maskName),
                stroke: stroke,
                shadow: shadow,
                opacityPercent: opacity,
                rotation: rotation,
                name: name,
                altText: altText,
                isDecorative: isDecorative,
                hyperlink: hyperlink,
                placeholder: placeholder
            )
        )
    }

    private static func resolveImageAsset(
        from blip: SwiftOfficeCore.XMLElement,
        context: inout SlideReadContext
    ) throws(OfficeError) -> ImageAsset? {
        guard let embedId = relIdAttribute("embed", on: blip),
              let rel = context.relsById[embedId],
              !rel.isExternal else {
            return nil
        }
        let targetPath = OPCPackage.resolveTarget(rel.target, relativeTo: context.slidePath)
        guard let bytes = context.package.partData(targetPath) else {
            return nil
        }
        context.consumedRelIds.insert(embedId)
        let fileName = URL(fileURLWithPath: targetPath).lastPathComponent
        var asset = ImageAsset(
            data: bytes,
            formatHint: imageFormatFromFileName(fileName),
            suggestedFileName: fileName
        )
        do {
            let meta = try asset.inspectMetadata(limits: context.limits)
            asset.formatHint = meta.format
        } catch let error {
            if case .securityLimitExceeded = error {
                throw error
            }
        }
        return asset
    }

    private static func imageFormatFromFileName(_ fileName: String) -> ImageFormat? {
        let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        switch ext {
        case "png": return .png
        case "jpg", "jpeg": return .jpeg
        case "gif": return .gif
        case "bmp": return .bmp
        case "tif", "tiff": return .tiff
        case "svg": return .svg
        case "heic": return .heic
        case "webp": return .webp
        default: return nil
        }
    }

    private static func parseGraphicFrame(
        _ gf: SwiftOfficeCore.XMLElement,
        context: inout SlideReadContext
    ) throws(OfficeError) -> SlideElement {
        let cNvPr = gf.firstChild(localName: "nvGraphicFramePr")?.firstChild(localName: "cNvPr")
        let name = nonEmpty(cNvPr?.attribute(localName: "name"))
        let altText = nonEmpty(cNvPr?.attribute(localName: "descr"))
        let (frame, hasExplicitXfrm, _, _, _) = parseTransform(gf.firstChild(localName: "xfrm"))

        let graphicData = gf.firstChild(localName: "graphic")?.firstChild(localName: "graphicData")
        if let tblEl = graphicData?.firstChild(localName: "tbl") {
            let table = parseTable(tblEl, context: &context)
            return .table(TableElement(table, frame: frame, name: name, altText: altText))
        }

        if let chartRefEl = graphicData?.firstChild(localName: "chart"),
           let rId = relIdAttribute("id", on: chartRefEl),
           let rel = context.relsById[rId],
           !rel.isExternal {
            let chartPath = OPCPackage.resolveTarget(rel.target, relativeTo: context.slidePath)
            if let chartDoc = try context.package.xmlPart(chartPath, limits: context.limits) {
                var workbookLookup: (@Sendable (String) -> [String])?
                var workbookParts: [String] = []
                for chartRel in context.package.relationships(for: chartPath)
                where !chartRel.isExternal && isRelType(
                    chartRel.type,
                    matching: OPCRelationshipTypes.package,
                    suffix: "/package"
                ) {
                    let targetPart = OPCPackage.resolveTarget(chartRel.target, relativeTo: chartPath)
                    workbookParts.append(targetPart)
                    if workbookLookup == nil,
                       let wbData = try? context.package.partData(targetPart, limits: context.limits) {
                        workbookLookup = DrawingMLChartWorkbookCodec.makeLookup(
                            workbookData: wbData,
                            limits: context.limits
                        )
                    }
                }
                if let parsedChart = DrawingMLChartReader.read(
                    chartDoc.root,
                    values: workbookLookup,
                    preferReferencedValues: false
                ) {
                    context.consumedRelIds.insert(rId)
                    context.consumedChartParts.insert(chartPath)
                    for wbPart in workbookParts {
                        context.consumedChartParts.insert(wbPart)
                    }
                    return .chart(ChartElement(parsedChart, frame: frame, name: name, altText: altText))
                }
            }
        }

        var smartArtFallbacks: [SlideElement] = []
        if graphicData?.attribute(localName: "uri")?.contains("/diagram") == true {
            var candidateDrawingPath: String?
            // 1. Check graphicFrame nvPr/extLst for <dsp:dataModelExt relId="..."/>
            if let nvExtLst = gf.firstChild(localName: "nvGraphicFramePr")?
                .firstChild(localName: "nvPr")?.firstChild(localName: "extLst") {
                for ext in nvExtLst.children(localName: "ext") {
                    if let dmExt = ext.firstChild(localName: "dataModelExt"),
                       let dspRelId = dmExt.attribute(localName: "relId"),
                       let dspRel = context.relsById[dspRelId], !dspRel.isExternal {
                        candidateDrawingPath = OPCPackage.resolveTarget(dspRel.target, relativeTo: context.slidePath)
                    }
                }
            }
            // 2. Check diagram data part extLst or /data -> /drawing path convention
            if candidateDrawingPath == nil,
               let relIdsEl = graphicData?.firstChild(localName: "relIds"),
               let dmId = relIdAttribute("dm", on: relIdsEl),
               let dmRel = context.relsById[dmId], !dmRel.isExternal {
                let dataPath = OPCPackage.resolveTarget(dmRel.target, relativeTo: context.slidePath)
                if let dataDoc = try? context.package.xmlPart(dataPath, limits: context.limits),
                   let extLst = dataDoc.root.firstChild(localName: "extLst") {
                    for ext in extLst.children(localName: "ext") {
                        if let dmExt = ext.firstChild(localName: "dataModelExt"),
                           let dspRelId = dmExt.attribute(localName: "relId"),
                           let dspRel = context.relsById[dspRelId], !dspRel.isExternal {
                            candidateDrawingPath = OPCPackage.resolveTarget(dspRel.target, relativeTo: context.slidePath)
                        }
                    }
                }
                if candidateDrawingPath == nil {
                    let swapped = dataPath.replacingOccurrences(of: "/data", with: "/drawing")
                    if swapped != dataPath, context.package.hasPart(swapped) {
                        candidateDrawingPath = swapped
                    }
                }
            }
            // 3. Fallback to explicit slide diagramDrawing relationship if present
            if candidateDrawingPath == nil,
               let diagRel = context.relsById.values.first(where: { !$0.isExternal && $0.type.hasSuffix("/diagramDrawing") }) {
                candidateDrawingPath = OPCPackage.resolveTarget(diagRel.target, relativeTo: context.slidePath)
            }
            if let drawingPath = candidateDrawingPath,
               let dspDoc = try? context.package.xmlPart(drawingPath, limits: context.limits),
               let dspTree = dspDoc.root.firstChild(localName: "spTree") {
                let dspRels = context.package.relationships(for: drawingPath)
                let dspRelsById = Dictionary(dspRels.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                var dspCtx = context
                dspCtx.slidePath = drawingPath
                dspCtx.relsById = dspRelsById
                dspCtx.consumedRelIds = []
                var dummySlide = Slide(layout: .blank)
                if let parsed = try? parseShapeTree(dspTree, slide: &dummySlide, context: &dspCtx, isTopLevel: false),
                   !parsed.isEmpty {
                    let grpPr = dspTree.firstChild(localName: "grpSpPr")
                    let xfrm = grpPr?.firstChild(localName: "xfrm")
                    let chOff = xfrm?.firstChild(localName: "chOff")
                    let chExt = xfrm?.firstChild(localName: "chExt")
                    let childFrame: SlideFrame?
                    if let chExt,
                       let cx = chExt.attribute(localName: "cx").flatMap(Int64.init),
                       let cy = chExt.attribute(localName: "cy").flatMap(Int64.init), cx > 0, cy > 0 {
                        let ox = chOff?.attribute(localName: "x").flatMap(Int64.init) ?? 0
                        let oy = chOff?.attribute(localName: "y").flatMap(Int64.init) ?? 0
                        childFrame = SlideFrame(x: .emu(ox), y: .emu(oy), width: .emu(cx), height: .emu(cy))
                    } else {
                        var minX = Int64.max, minY = Int64.max, maxX = Int64.min, maxY = Int64.min
                        for el in parsed {
                            if let f = el.frame, f.width > .zero || f.height > .zero {
                                minX = min(minX, f.x.emu)
                                minY = min(minY, f.y.emu)
                                maxX = max(maxX, f.maxX.emu)
                                maxY = max(maxY, f.maxY.emu)
                            }
                        }
                        if minX < maxX && minY < maxY {
                            childFrame = SlideFrame(
                                x: .emu(minX), y: .emu(minY),
                                width: .emu(maxX - minX), height: .emu(maxY - minY)
                            )
                        } else {
                            childFrame = nil
                        }
                    }
                    smartArtFallbacks = [
                        .group(ShapeGroup(
                            frame: hasExplicitXfrm ? frame : (childFrame ?? .zero),
                            childCoordinateFrame: childFrame,
                            elements: parsed,
                            name: name,
                            altText: altText
                        ))
                    ]
                }
            }
        }

        return .preserved(
            makePreservedElement(
                gf,
                name: name,
                frame: hasExplicitXfrm ? frame : nil,
                fallbackElements: smartArtFallbacks,
                context: &context
            )
        )
    }

    private static func parseTable(
        _ tblEl: SwiftOfficeCore.XMLElement,
        context: inout SlideReadContext
    ) -> SlideTable {
        let tblPr = tblEl.firstChild(localName: "tblPr")
        let hasHeaderRow = parseOptionalBool(tblPr?.attribute(localName: "firstRow")) == true
        let hasBandedRows = parseOptionalBool(tblPr?.attribute(localName: "bandRow")) == true
        let hasBandedColumns = parseOptionalBool(tblPr?.attribute(localName: "bandCol")) == true
        let styleGUID = nonEmptyElementText(tblPr?.firstChild(localName: "tableStyleId"))
            ?? nonEmpty(tblPr?.attribute(localName: "tableStyleId"))

        let columnWidths = tblEl.firstChild(localName: "tblGrid")?
            .children(localName: "gridCol")
            .map { col in
                Length(emu: Int64(col.attribute(localName: "w") ?? "0") ?? 0)
            } ?? []

        var rows: [TableRow] = []
        for trEl in tblEl.children(localName: "tr") {
            let rowHeight = Length(emu: Int64(trEl.attribute(localName: "h") ?? "365760") ?? 365_760)
            var cells: [TableCell] = []

            for tcEl in trEl.children(localName: "tc") {
                if parseOptionalBool(tcEl.attribute(localName: "hMerge")) == true
                    || parseOptionalBool(tcEl.attribute(localName: "vMerge")) == true {
                    continue
                }
                let colSpan = max(1, Int(tcEl.attribute(localName: "gridSpan") ?? "1") ?? 1)
                let rowSpan = max(1, Int(tcEl.attribute(localName: "rowSpan") ?? "1") ?? 1)
                let tcPr = tcEl.firstChild(localName: "tcPr")
                let text = tcEl.firstChild(localName: "txBody").map { parseTextBody($0, context: &context) } ?? TextBody("")

                let marL = tcPr?.attribute(localName: "marL").flatMap(Int64.init).map(Length.init(emu:)) ?? SlideInsets.defaultText.leading
                let marR = tcPr?.attribute(localName: "marR").flatMap(Int64.init).map(Length.init(emu:)) ?? SlideInsets.defaultText.trailing
                let marT = tcPr?.attribute(localName: "marT").flatMap(Int64.init).map(Length.init(emu:)) ?? SlideInsets.defaultText.top
                let marB = tcPr?.attribute(localName: "marB").flatMap(Int64.init).map(Length.init(emu:)) ?? SlideInsets.defaultText.bottom
                let insets = SlideInsets(top: marT, leading: marL, bottom: marB, trailing: marR)

                let anchor = tcPr?.attribute(localName: "anchor").flatMap(VerticalTextAnchor.init(rawValue:)) ?? .top

                let cellFill: FillStyle?
                if let tcPr {
                    if tcPr.firstChild(localName: "noFill") != nil {
                        cellFill = FillStyle.none
                    } else if let solid = tcPr.firstChild(localName: "solidFill"),
                              let color = DrawingMLColorReader.read(solid) {
                        cellFill = .solid(color)
                    } else if let grad = tcPr.firstChild(localName: "gradFill") {
                        cellFill = parseGradientFill(grad)
                    } else {
                        cellFill = nil
                    }
                } else {
                    cellFill = nil
                }

                let borders = CellBorders(
                    top: parseStroke(tcPr?.firstChild(localName: "lnT"), styleEl: nil),
                    leading: parseStroke(tcPr?.firstChild(localName: "lnL"), styleEl: nil),
                    bottom: parseStroke(tcPr?.firstChild(localName: "lnB"), styleEl: nil),
                    trailing: parseStroke(tcPr?.firstChild(localName: "lnR"), styleEl: nil)
                )

                cells.append(
                    TableCell(
                        text: text,
                        fill: cellFill,
                        borders: borders,
                        insets: insets,
                        verticalAnchor: anchor,
                        columnSpan: colSpan,
                        rowSpan: rowSpan
                    )
                )
            }
            rows.append(TableRow(cells: cells, height: rowHeight))
        }

        return SlideTable(
            columnWidths: columnWidths,
            rows: rows,
            hasHeaderRow: hasHeaderRow,
            hasBandedRows: hasBandedRows,
            hasBandedColumns: hasBandedColumns,
            styleGUID: styleGUID,
            headerFill: nil,
            headerTextColor: nil,
            bandedRowFill: nil,
            gridBorder: nil
        )
    }

    private static func parseConnector(_ cxn: SwiftOfficeCore.XMLElement, context: inout SlideReadContext) -> Connector {
        let cNvPr = cxn.firstChild(localName: "nvCxnSpPr")?.firstChild(localName: "cNvPr")
        let name = nonEmpty(cNvPr?.attribute(localName: "name"))
        let spPr = cxn.firstChild(localName: "spPr")
        let styleEl = cxn.firstChild(localName: "style")
        let (frame, _, rotation, flipH, flipV) = parseTransform(spPr?.firstChild(localName: "xfrm"))
        let prstGeomEl = spPr?.firstChild(localName: "prstGeom")
        let preset = nonEmpty(prstGeomEl?.attribute(localName: "prst")) ?? "line"
        let adjustments = parseAdjustments(prstGeomEl?.firstChild(localName: "avLst"))
        let stroke = parseStroke(spPr?.firstChild(localName: "ln"), styleEl: styleEl) ?? StrokeStyle()
        return Connector(
            frame: frame,
            presetGeometry: preset,
            stroke: stroke,
            rotation: rotation,
            adjustments: adjustments,
            isFlippedHorizontally: flipH,
            isFlippedVertically: flipV,
            name: name
        )
    }

    private static func parseGroup(
        _ grp: SwiftOfficeCore.XMLElement,
        slide: inout Slide,
        context: inout SlideReadContext
    ) throws(OfficeError) -> ShapeGroup {
        let cNvPr = grp.firstChild(localName: "nvGrpSpPr")?.firstChild(localName: "cNvPr")
        let name = nonEmpty(cNvPr?.attribute(localName: "name"))
        let altText = nonEmpty(cNvPr?.attribute(localName: "descr"))
        let xfrm = grp.firstChild(localName: "grpSpPr")?.firstChild(localName: "xfrm")
        let (frame, _, rotation, flipH, flipV) = parseTransform(xfrm)

        var childCoordFrame: SlideFrame?
        if let chOff = xfrm?.firstChild(localName: "chOff"),
           let chExt = xfrm?.firstChild(localName: "chExt"),
           let x = chOff.attribute(localName: "x").flatMap(Int64.init),
           let y = chOff.attribute(localName: "y").flatMap(Int64.init),
           let cx = chExt.attribute(localName: "cx").flatMap(Int64.init),
           let cy = chExt.attribute(localName: "cy").flatMap(Int64.init) {
            childCoordFrame = SlideFrame(x: .emu(x), y: .emu(y), width: .emu(cx), height: .emu(cy))
        }

        let children = try parseShapeTree(grp, slide: &slide, context: &context, isTopLevel: false)
        return ShapeGroup(
            frame: frame,
            childCoordinateFrame: childCoordFrame,
            elements: children,
            rotation: rotation,
            isFlippedHorizontally: flipH,
            isFlippedVertically: flipV,
            name: name,
            altText: altText
        )
    }

    private static func makePreservedElement(
        _ xml: SwiftOfficeCore.XMLElement,
        name: String?,
        frame: SlideFrame?,
        fallbackElements: [SlideElement] = [],
        context: inout SlideReadContext
    ) -> PreservedElement {
        var resolvedName = name
        var resolvedFrame = frame
        if xml.localName == "AlternateContent",
           let inner = xml.firstChild(localName: "Choice")?.elementChildren.first
            ?? xml.firstChild(localName: "Fallback")?.elementChildren.first {
            if resolvedName == nil {
                resolvedName = nonEmpty(
                    inner.elementChildren.first?.firstChild(localName: "cNvPr")?.attribute(localName: "name")
                )
            }
            if resolvedFrame == nil {
                let innerXfrm = inner.firstChild(localName: "spPr")?.firstChild(localName: "xfrm")
                    ?? inner.firstChild(localName: "xfrm")
                let (parsedFrame, hasXfrm, _, _, _) = parseTransform(innerXfrm)
                if hasXfrm {
                    resolvedFrame = parsedFrame
                }
            }
        }

        var resolvedFallbacks = fallbackElements
        if resolvedFallbacks.isEmpty, xml.localName == "AlternateContent",
           let fb = xml.firstChild(localName: "Fallback") {
            var snapCtx = context
            var dummySlide = Slide(layout: .blank)
            if let parsed = try? parseShapeTree(fb, slide: &dummySlide, context: &snapCtx, isTopLevel: false) {
                let nonPreserved = parsed.filter {
                    if case .preserved = $0 { return false }
                    return true
                }
                if !nonPreserved.isEmpty {
                    resolvedFallbacks = nonPreserved
                }
            }
        }
        let rels = collectRelationships(in: xml, relsById: context.relsById, consumedIds: &context.consumedRelIds)
        return PreservedElement(
            name: resolvedName,
            frame: resolvedFrame,
            xml: xml,
            relationships: rels,
            fallbackElements: resolvedFallbacks
        )
    }
}

// MARK: - Text, Styles, Geometry & Preserved Store

extension PackageReader {
    static func parseTextBody(
        _ txBodyEl: SwiftOfficeCore.XMLElement,
        context: inout SlideReadContext
    ) -> TextBody {
        let bodyPr = txBodyEl.firstChild(localName: "bodyPr")

        let lIns = bodyPr?.attribute(localName: "lIns").flatMap(Int64.init).map(Length.init(emu:)) ?? SlideInsets.defaultText.leading
        let tIns = bodyPr?.attribute(localName: "tIns").flatMap(Int64.init).map(Length.init(emu:)) ?? SlideInsets.defaultText.top
        let rIns = bodyPr?.attribute(localName: "rIns").flatMap(Int64.init).map(Length.init(emu:)) ?? SlideInsets.defaultText.trailing
        let bIns = bodyPr?.attribute(localName: "bIns").flatMap(Int64.init).map(Length.init(emu:)) ?? SlideInsets.defaultText.bottom
        let insets = SlideInsets(top: tIns, leading: lIns, bottom: bIns, trailing: rIns)

        let anchor = bodyPr?.attribute(localName: "anchor").flatMap(VerticalTextAnchor.init(rawValue:)) ?? .top
        let wraps = bodyPr?.attribute(localName: "wrap") != "none"
        let direction = bodyPr?.attribute(localName: "vert").flatMap(TextDirection.init(rawValue:)) ?? .horizontal
        let colCount = max(1, bodyPr?.attribute(localName: "numCol").flatMap(Int.init) ?? 1)
        let colSpacing = bodyPr?.attribute(localName: "spcCol").flatMap(Int64.init).map(Length.init(emu:)) ?? .zero

        let autofit: TextAutofit
        if let norm = bodyPr?.firstChild(localName: "normAutofit") {
            let scaleRaw = Double(norm.attribute(localName: "fontScale") ?? "100000") ?? 100_000
            let reductionRaw = Double(norm.attribute(localName: "lnSpcReduction") ?? "0") ?? 0
            autofit = .shrinkText(
                fontScalePercent: clampedInt(scaleRaw / 1_000.0, min: 1, max: 100, fallback: 100),
                lineSpaceReductionPercent: clampedInt(reductionRaw / 1_000.0, min: 0, max: 99, fallback: 0)
            )
        } else if bodyPr?.firstChild(localName: "spAutoFit") != nil {
            autofit = .resizeShapeToFitText
        } else {
            autofit = .none
        }

        let paragraphs = txBodyEl.children(localName: "p").map { pEl -> TextParagraph in
            let pPr = pEl.firstChild(localName: "pPr")
            let alignment = pPr?.attribute(localName: "algn").flatMap(TextAlignment.init(rawValue:))
            let indentLevel = pPr?.attribute(localName: "lvl").flatMap(Int.init) ?? 0
            let isRTL = parseOptionalBool(pPr?.attribute(localName: "rtl")) == true

            let lineSpacing: Double? = pPr?
                .firstChild(localName: "lnSpc")?
                .firstChild(localName: "spcPct")?
                .attribute(localName: "val")
                .flatMap(Double.init)
                .map { $0 / 100_000.0 }

            let spaceBefore = parseSpacingPoints(pPr?.firstChild(localName: "spcBef"))
            let spaceAfter = parseSpacingPoints(pPr?.firstChild(localName: "spcAft"))

            let bullet: BulletStyle
            if pPr?.firstChild(localName: "buNone") != nil {
                bullet = .none
            } else if let buChar = pPr?.firstChild(localName: "buChar"),
                      let ch = buChar.attribute(localName: "char"),
                      !ch.isEmpty {
                let font = nonEmpty(pPr?.firstChild(localName: "buFont")?.attribute(localName: "typeface"))
                bullet = .character(ch, font: font)
            } else if let buAuto = pPr?.firstChild(localName: "buAutoNum") {
                let scheme = nonEmpty(buAuto.attribute(localName: "type")) ?? "arabicPeriod"
                let startAt = buAuto.attribute(localName: "startAt").flatMap(Int.init) ?? 1
                bullet = .numbered(scheme: scheme, startAt: startAt)
            } else {
                bullet = .inherited
            }

            var runs: [TextRun] = []
            var endParaStyle: TextStyle?

            for child in pEl.elementChildren {
                switch child.localName {
                case "r":
                    let (style, hlink) = parseRunProperties(child.firstChild(localName: "rPr"), context: &context)
                    let text = child.firstChild(localName: "t")?.textContent ?? ""
                    runs.append(TextRun(text, style: style, hyperlink: hlink))
                case "br":
                    let (style, hlink) = parseRunProperties(child.firstChild(localName: "rPr"), context: &context)
                    runs.append(TextRun(content: .lineBreak, style: style, hyperlink: hlink))
                case "fld":
                    let id = nonEmpty(child.attribute(localName: "id")) ?? "{CF27C6D7-9666-7C43-ADF2-B63D97DB3ABE}"
                    let fldType = nonEmpty(child.attribute(localName: "type")) ?? "slidenum"
                    let kind: TextFieldKind
                    switch fldType {
                    case "slidenum": kind = .slideNumber
                    case "ftr": kind = .footer
                    case "hdr": kind = .header
                    default: kind = .date(format: fldType)
                    }
                    let (style, hlink) = parseRunProperties(child.firstChild(localName: "rPr"), context: &context)
                    let display = child.firstChild(localName: "t")?.textContent ?? ""
                    runs.append(TextRun(content: .field(kind, id: id, displayText: display), style: style, hyperlink: hlink))
                case "endParaRPr":
                    let (style, _) = parseRunProperties(child, context: &context)
                    if style != TextStyle() {
                        endParaStyle = style
                    }
                default:
                    break
                }
            }

            let paraStyle = ParagraphStyle(
                alignment: alignment,
                indentLevel: indentLevel,
                bullet: bullet,
                lineSpacingMultiple: lineSpacing,
                spaceBeforePoints: spaceBefore,
                spaceAfterPoints: spaceAfter,
                isRightToLeft: isRTL
            )
            return TextParagraph(runs: runs, style: paraStyle, endParagraphStyle: endParaStyle)
        }

        return TextBody(
            paragraphs: paragraphs,
            insets: insets,
            verticalAnchor: anchor,
            wrapsText: wraps,
            autofit: autofit,
            direction: direction,
            columnCount: colCount,
            columnSpacing: colSpacing
        )
    }

    private static func parseSpacingPoints(_ container: SwiftOfficeCore.XMLElement?) -> Double? {
        guard let valStr = container?.firstChild(localName: "spcPts")?.attribute(localName: "val"),
              let val = Double(valStr) else {
            return nil
        }
        return val / 100.0
    }

    static func parseRunProperties(
        _ rPr: SwiftOfficeCore.XMLElement?,
        context: inout SlideReadContext
    ) -> (TextStyle, SlideHyperlink?) {
        guard let rPr else { return (TextStyle(), nil) }

        let fontSize = rPr.attribute(localName: "sz").flatMap(Double.init).map { $0 / 100.0 }
        let isBold = parseOptionalBool(rPr.attribute(localName: "b"))
        let isItalic = parseOptionalBool(rPr.attribute(localName: "i"))
        let isUnderlined: Bool? = rPr.attribute(localName: "u").map { $0 != "none" }
        let isStrikethrough: Bool? = rPr.attribute(localName: "strike").map { $0 != "noStrike" }
        let charSpacing = rPr.attribute(localName: "spc").flatMap(Double.init).map { $0 / 100.0 }
        let baseline = rPr.attribute(localName: "baseline").flatMap(Double.init).map { $0 / 1_000.0 }
        let isKumimoji = parseOptionalBool(rPr.attribute(localName: "kumimoji")) == true
        let language = nonEmpty(rPr.attribute(localName: "lang"))

        let color = rPr.firstChild(localName: "solidFill").flatMap(DrawingMLColorReader.read)
        let highlight = rPr.firstChild(localName: "highlight").flatMap(DrawingMLColorReader.read)

        let fonts = FontSet(
            latin: nonEmpty(rPr.firstChild(localName: "latin")?.attribute(localName: "typeface")),
            eastAsian: nonEmpty(rPr.firstChild(localName: "ea")?.attribute(localName: "typeface")),
            complexScript: nonEmpty(rPr.firstChild(localName: "cs")?.attribute(localName: "typeface")),
            symbol: nonEmpty(rPr.firstChild(localName: "sym")?.attribute(localName: "typeface"))
        )

        let hyperlink = parseHyperlink(rPr.firstChild(localName: "hlinkClick"), context: &context)

        let style = TextStyle(
            fontSize: fontSize,
            isBold: isBold,
            isItalic: isItalic,
            isUnderlined: isUnderlined,
            isStrikethrough: isStrikethrough,
            color: color,
            highlight: highlight,
            fonts: fonts,
            language: language,
            characterSpacingPoints: charSpacing,
            baselineOffsetPercent: baseline,
            isKumimoji: isKumimoji
        )
        return (style, hyperlink)
    }

    static func parseHyperlink(
        _ hlinkEl: SwiftOfficeCore.XMLElement?,
        context: inout SlideReadContext
    ) -> SlideHyperlink? {
        guard let hlinkEl else { return nil }
        let tooltip = nonEmpty(hlinkEl.attribute(localName: "tooltip"))
        let action = (hlinkEl.attribute(localName: "action") ?? "").lowercased()

        if action.contains("jump=nextslide") { return .nextSlide(tooltip: tooltip) }
        if action.contains("jump=previousslide") { return .previousSlide(tooltip: tooltip) }
        if action.contains("jump=firstslide") { return .firstSlide(tooltip: tooltip) }
        if action.contains("jump=lastslide") { return .lastSlide(tooltip: tooltip) }

        guard let rId = relIdAttribute("id", on: hlinkEl),
              let rel = context.relsById[rId] else {
            return nil
        }
        context.consumedRelIds.insert(rId)

        if rel.isExternal {
            if rel.target.hasPrefix("#") {
                let fragment = String(rel.target.dropFirst())
                if let matched = matchSlideFragment(fragment, in: context.slideIDByPartPath) {
                    return .slide(matched, tooltip: tooltip)
                }
            }
            return .url(rel.target, tooltip: tooltip)
        }

        let targetPath = OPCPackage.resolveTarget(rel.target, relativeTo: context.slidePath)
        if let targetSlideID = context.slideIDByPartPath[targetPath] {
            return .slide(targetSlideID, tooltip: tooltip)
        }
        return .url(rel.target, tooltip: tooltip)
    }

    private static func matchSlideFragment(_ fragment: String, in map: [String: SlideID]) -> SlideID? {
        let lower = fragment.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for (path, id) in map {
            let file = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent.lowercased()
            if lower == file || lower.replacingOccurrences(of: " ", with: "") == file {
                return id
            }
            if id.rawValue.lowercased() == lower {
                return id
            }
        }
        return nil
    }

    static func parseTransform(_ xfrm: SwiftOfficeCore.XMLElement?) -> (
        frame: SlideFrame,
        hasExplicit: Bool,
        rotation: RotationAngle,
        flipH: Bool,
        flipV: Bool
    ) {
        guard let xfrm else {
            return (.zero, false, .zero, false, false)
        }
        let rot = xfrm.attribute(localName: "rot").flatMap(Int32.init).map(RotationAngle.init(sixtiethsOfDegree:)) ?? .zero
        let flipH = parseOptionalBool(xfrm.attribute(localName: "flipH")) == true
        let flipV = parseOptionalBool(xfrm.attribute(localName: "flipV")) == true

        let off = xfrm.firstChild(localName: "off")
        let ext = xfrm.firstChild(localName: "ext")
        guard let x = off?.attribute(localName: "x").flatMap(Int64.init),
              let y = off?.attribute(localName: "y").flatMap(Int64.init),
              let cx = ext?.attribute(localName: "cx").flatMap(Int64.init),
              let cy = ext?.attribute(localName: "cy").flatMap(Int64.init) else {
            return (.zero, false, rot, flipH, flipV)
        }
        return (
            SlideFrame(x: .emu(x), y: .emu(y), width: .emu(cx), height: .emu(cy)),
            true,
            rot,
            flipH,
            flipV
        )
    }

    static func parseAdjustments(_ avLst: SwiftOfficeCore.XMLElement?) -> [String: Int] {
        guard let avLst else { return [:] }
        var result: [String: Int] = [:]
        for gd in avLst.children(localName: "gd") {
            guard let name = nonEmpty(gd.attribute(localName: "name")),
                  let fmla = gd.attribute(localName: "fmla") else {
                continue
            }
            let trimmed = fmla.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("val "),
               let val = Int(trimmed.dropFirst(4).trimmingCharacters(in: .whitespaces)) {
                result[name] = val
            } else if let val = Int(trimmed) {
                result[name] = val
            }
        }
        return result
    }

    static func parseIsDecorative(_ cNvPr: SwiftOfficeCore.XMLElement?) -> Bool {
        guard let extLst = cNvPr?.firstChild(localName: "extLst") else { return false }
        for ext in extLst.children(localName: "ext") {
            if let dec = ext.firstChild(localName: "decorative"),
               parseOptionalBool(dec.attribute(localName: "val")) == true {
                return true
            }
        }
        return false
    }

    static func parseFill(in spPr: SwiftOfficeCore.XMLElement?, styleEl: SwiftOfficeCore.XMLElement?) -> FillStyle {
        if let spPr {
            if spPr.firstChild(localName: "noFill") != nil {
                return .none
            }
            if let solid = spPr.firstChild(localName: "solidFill"),
               let color = DrawingMLColorReader.read(solid) {
                return .solid(color)
            }
            if let grad = spPr.firstChild(localName: "gradFill") {
                return parseGradientFill(grad)
            }
        }
        if let fillRef = styleEl?.firstChild(localName: "fillRef"),
           let idx = fillRef.attribute(localName: "idx"),
           idx != "0",
           let color = DrawingMLColorReader.read(fillRef) {
            return .solid(color)
        }
        return .none
    }

    static func parseGradientFill(_ gradEl: SwiftOfficeCore.XMLElement) -> FillStyle {
        var stops: [GradientStop] = []
        if let gsLst = gradEl.firstChild(localName: "gsLst") {
            for gs in gsLst.children(localName: "gs") {
                let posRaw = Double(gs.attribute(localName: "pos") ?? "0") ?? 0
                if let color = DrawingMLColorReader.read(gs) {
                    stops.append(GradientStop(position: posRaw / 100_000.0, color: color))
                }
            }
        }
        guard !stops.isEmpty else { return .none }
        if let pathEl = gradEl.firstChild(localName: "path") {
            let fillRect = pathEl.firstChild(localName: "fillToRect")
            let l = (fillRect?.attribute(localName: "l").flatMap(Double.init) ?? 50_000.0) / 100_000.0
            let t = (fillRect?.attribute(localName: "t").flatMap(Double.init) ?? 50_000.0) / 100_000.0
            let r = (fillRect?.attribute(localName: "r").flatMap(Double.init) ?? 50_000.0) / 100_000.0
            let b = (fillRect?.attribute(localName: "b").flatMap(Double.init) ?? 50_000.0) / 100_000.0
            let cx = min(max((l + (1.0 - r)) * 0.5, 0), 1)
            let cy = min(max((t + (1.0 - b)) * 0.5, 0), 1)
            return .radialGradient(stops: stops, centerX: cx, centerY: cy)
        }
        let angRaw = gradEl.firstChild(localName: "lin")?
            .attribute(localName: "ang")
            .flatMap(Double.init) ?? 5_400_000.0
        return .linearGradient(stops: stops, angleDegrees: angRaw / 60_000.0)
    }

    static func parseStroke(_ lnEl: SwiftOfficeCore.XMLElement?, styleEl: SwiftOfficeCore.XMLElement?) -> StrokeStyle? {
        if let lnEl {
            if lnEl.firstChild(localName: "noFill") != nil {
                return nil
            }
            let width = lnEl.attribute(localName: "w").flatMap(Int64.init).map(Length.init(emu:)) ?? .pt(1)
            let color = lnEl.firstChild(localName: "solidFill").flatMap(DrawingMLColorReader.read)
                ?? styleEl?.firstChild(localName: "lnRef").flatMap(DrawingMLColorReader.read)
                ?? .scheme(.tx1)
            let dash = lnEl.firstChild(localName: "prstDash")?
                .attribute(localName: "val")
                .flatMap(LineDash.init(rawValue:)) ?? .solid
            let head = lnEl.firstChild(localName: "headEnd")?
                .attribute(localName: "type")
                .flatMap(ArrowHead.init(rawValue:)) ?? .none
            let tail = lnEl.firstChild(localName: "tailEnd")?
                .attribute(localName: "type")
                .flatMap(ArrowHead.init(rawValue:)) ?? .none
            return StrokeStyle(width: width, color: color, dash: dash, headArrow: head, tailArrow: tail)
        }
        if let lnRef = styleEl?.firstChild(localName: "lnRef"),
           let idx = lnRef.attribute(localName: "idx"),
           idx != "0",
           let color = DrawingMLColorReader.read(lnRef) {
            return StrokeStyle(width: .pt(1), color: color)
        }
        return nil
    }

    static func parseShadow(_ effectLst: SwiftOfficeCore.XMLElement?) -> ShadowStyle? {
        guard let outer = effectLst?.firstChild(localName: "outerShdw") else { return nil }
        let blur = outer.attribute(localName: "blurRad").flatMap(Int64.init).map(Length.init(emu:)) ?? .pt(4)
        let dist = outer.attribute(localName: "dist").flatMap(Int64.init).map(Length.init(emu:)) ?? .pt(2)
        let dirRaw = outer.attribute(localName: "dir").flatMap(Double.init) ?? 5_400_000.0
        let parsedColor = DrawingMLColorReader.read(outer) ?? .black

        var baseColor = parsedColor
        var opacity = 100.0
        if case .modified(let inner, let transforms) = parsedColor {
            var remaining: [ColorTransform] = []
            for t in transforms {
                if case .alpha(let a) = t {
                    opacity = a
                } else {
                    remaining.append(t)
                }
            }
            baseColor = remaining.isEmpty ? inner : .modified(inner, remaining)
        }

        return ShadowStyle(
            blurRadius: blur,
            distance: dist,
            angleDegrees: dirRaw / 60_000.0,
            color: baseColor,
            opacityPercent: opacity
        )
    }

    static func collectRelationships(
        in element: SwiftOfficeCore.XMLElement,
        relsById: [String: OPCRelationship],
        consumedIds: inout Set<String>
    ) -> [PreservedRelationship] {
        var collected: [PreservedRelationship] = []
        var seen: Set<String> = []

        func visit(_ el: SwiftOfficeCore.XMLElement) {
            for attr in el.attributes where attr.prefix != nil {
                if let rel = relsById[attr.value] {
                    consumedIds.insert(rel.id)
                    if seen.insert(rel.id).inserted {
                        collected.append(
                            PreservedRelationship(
                                oldId: rel.id,
                                type: rel.type,
                                target: rel.target,
                                isExternal: rel.isExternal
                            )
                        )
                    }
                }
            }
            for child in el.elementChildren {
                visit(child)
            }
        }

        visit(element)
        return collected
    }

    static func readCommentAuthors(
        package: OPCPackage,
        presPath: String,
        presRels: [OPCRelationship],
        limits: SecurityLimits
    ) -> (authors: [String: CommentAuthorInfo], partPath: String?) {
        let authorPath: String
        if let rel = presRels.first(where: { !$0.isExternal && $0.type.hasSuffix(commentAuthorsRelSuffix) }) {
            authorPath = OPCPackage.resolveTarget(rel.target, relativeTo: presPath)
        } else {
            let fallback = OPCPackage.normalizePartPath("/ppt/commentAuthors.xml")
            guard package.hasPart(fallback) else { return ([:], nil) }
            authorPath = fallback
        }
        guard let doc = try? package.xmlPart(authorPath, limits: limits) else {
            return ([:], package.hasPart(authorPath) ? authorPath : nil)
        }
        var map: [String: CommentAuthorInfo] = [:]
        for cmAuthor in doc.root.children(localName: "cmAuthor") {
            guard let id = cmAuthor.attribute(localName: "id") else { continue }
            let name = cmAuthor.attribute(localName: "name") ?? ""
            let initials = cmAuthor.attribute(localName: "initials") ?? ""
            map[id] = CommentAuthorInfo(name: name, initials: initials)
        }
        return (map, authorPath)
    }

    static func readSlideComments(
        commentsPath: String,
        package: OPCPackage,
        authors: [String: CommentAuthorInfo],
        limits: SecurityLimits
    ) -> [SlideComment] {
        guard let doc = try? package.xmlPart(commentsPath, limits: limits) else {
            return []
        }
        var comments: [SlideComment] = []
        for cmEl in doc.root.children(localName: "cm") {
            let authorID = cmEl.attribute(localName: "authorId") ?? ""
            let info = authors[authorID] ?? CommentAuthorInfo(name: "", initials: "")
            let dt = nonEmpty(cmEl.attribute(localName: "dt"))
            let text = cmEl.firstChild(localName: "text")?.textContent ?? ""
            let posEl = cmEl.firstChild(localName: "pos")
            // ECMA-376 ST_Coordinate32Unqualified in p:cm/p:pos is measured in 1/8th points (1587.5 EMU)
            let rawX = posEl?.attribute(localName: "x").flatMap(Double.init) ?? 0.0
            let rawY = posEl?.attribute(localName: "y").flatMap(Double.init) ?? 0.0
            let pt = SlidePoint(x: .pt(rawX / 8.0), y: .pt(rawY / 8.0))
            comments.append(SlideComment(
                authorName: info.name,
                authorInitials: info.initials,
                text: text,
                position: pt,
                createdAt: dt
            ))
        }
        return comments
    }

    static func readCustomTableStyles(
        package: OPCPackage,
        presPath: String,
        presRels: [OPCRelationship],
        limits: SecurityLimits
    ) -> [String: ResolvedTableStylePalette] {
        let stylesPath: String
        if let rel = presRels.first(where: {
            !$0.isExternal && isRelType($0.type, matching: OPCRelationshipTypes.tableStyles, suffix: "/tableStyles")
        }) {
            stylesPath = OPCPackage.resolveTarget(rel.target, relativeTo: presPath)
        } else {
            stylesPath = OPCPackage.normalizePartPath("/ppt/tableStyles.xml")
        }
        guard let doc = try? package.xmlPart(stylesPath, limits: limits) else {
            return [:]
        }

        func extractSectionFill(_ section: SwiftOfficeCore.XMLElement?) -> SlideColor? {
            guard let tcStyle = section?.firstChild(localName: "tcStyle") else { return nil }
            if let fill = tcStyle.firstChild(localName: "fill") {
                if fill.firstChild(localName: "noFill") != nil {
                    return .noneColorPlaceholder
                }
                if let solid = fill.firstChild(localName: "solidFill") {
                    return DrawingMLColorReader.read(solid)
                }
            }
            if let fillRef = tcStyle.firstChild(localName: "fillRef"),
               fillRef.attribute(localName: "idx") != "0" {
                return DrawingMLColorReader.read(fillRef)
            }
            return nil
        }

        func extractSectionTextColor(_ section: SwiftOfficeCore.XMLElement?) -> SlideColor? {
            guard let tcTxStyle = section?.firstChild(localName: "tcTxStyle") else { return nil }
            return DrawingMLColorReader.read(tcTxStyle)
        }

        func extractWholeBorder(_ section: SwiftOfficeCore.XMLElement?) -> StrokeStyle? {
            guard let tcBdr = section?.firstChild(localName: "tcBdr") else { return nil }
            for tag in ["insideH", "insideV", "top", "bottom", "left", "right"] {
                if let bdr = tcBdr.firstChild(localName: tag),
                   let ln = bdr.firstChild(localName: "ln"),
                   let stroke = parseStroke(ln, styleEl: nil) {
                    return stroke
                }
            }
            return nil
        }

        var result: [String: ResolvedTableStylePalette] = [:]
        for styleEl in doc.root.children(localName: "tblStyle") {
            guard let styleID = nonEmpty(styleEl.attribute(localName: "styleId"))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
            else { continue }
            let wholeTbl = styleEl.firstChild(localName: "wholeTbl")
            let firstRow = styleEl.firstChild(localName: "firstRow")
            let band1H = styleEl.firstChild(localName: "band1H")

            let palette = ResolvedTableStylePalette(
                wholeFill: extractSectionFill(wholeTbl),
                headerFill: extractSectionFill(firstRow),
                headerTextColor: extractSectionTextColor(firstRow) ?? extractSectionTextColor(wholeTbl),
                bandedFill: extractSectionFill(band1H),
                gridBorder: extractWholeBorder(wholeTbl)
            )
            result[styleID] = palette
        }
        return result
    }

    static func buildPreservedStore(
        package: OPCPackage,
        presPath: String,
        rootRels: [OPCRelationship],
        presRels: [OPCRelationship],
        consumedDocPropParts: Set<String>,
        consumedSlideParts: Set<String>,
        consumedNotesParts: Set<String>,
        consumedChartParts: Set<String>,
        consumedCommentParts: Set<String>,
        slideExtraRelationships: [String: [PreservedRelationship]],
        preservedHandoutMasterIdLst: SwiftOfficeCore.XMLElement?,
        preservedPresentationNodes: [SwiftOfficeCore.XMLElement],
        customTableStyles: [String: ResolvedTableStylePalette]
    ) -> PreservedPackageStore {
        var excludedParts: Set<String> = [
            OPCPackage.normalizePartPath("/[Content_Types].xml"),
            OPCPackage.normalizePartPath("/_rels/.rels"),
            presPath
        ]
        excludedParts.formUnion(consumedDocPropParts)
        excludedParts.formUnion(consumedSlideParts)
        excludedParts.formUnion(consumedNotesParts)
        excludedParts.formUnion(consumedChartParts)
        excludedParts.formUnion(consumedCommentParts)

        // Prune consumed parts lazily on a copy of OPCPackage without decompressing untouched payloads!
        var lazySource = package
        var keptNormalizedPaths: Set<String> = []
        for rawPath in package.partPaths {
            let norm = OPCPackage.normalizePartPath(rawPath)
            if excludedParts.contains(norm)
                || norm.hasSuffix(".rels")
                || norm.hasPrefix("/ppt/comments/")
                || norm == "/ppt/commentAuthors.xml" {
                lazySource.removePart(norm)
            } else {
                keptNormalizedPaths.insert(norm)
            }
        }
        lazySource.relationshipsByPart.removeAll()

        var preservedRelationshipsByPart: [String: [OPCRelationship]] = [:]
        for (sourcePart, rels) in package.relationshipsByPart where !rels.isEmpty {
            let normSource = sourcePart.isEmpty || sourcePart == "/" ? "" : OPCPackage.normalizePartPath(sourcePart)
            if normSource.isEmpty || !keptNormalizedPaths.contains(normSource) {
                continue
            }
            preservedRelationshipsByPart[normSource] = rels
        }

        var contentTypesByPart: [String: String] = [:]
        for (partPath, ct) in package.overrideContentTypes {
            let norm = OPCPackage.normalizePartPath(partPath)
            if keptNormalizedPaths.contains(norm) {
                contentTypesByPart[norm] = ct
            }
        }

        let preservedRootRels = rootRels
            .filter { rel in
                !isRelType(rel.type, matching: OPCRelationshipTypes.officeDocument, suffix: "/officeDocument")
                    && !isRelType(rel.type, matching: OPCRelationshipTypes.coreProperties, suffix: "/coreProperties")
                    && !isRelType(rel.type, matching: OPCRelationshipTypes.extendedProperties, suffix: "/extendedProperties")
                    && !rel.type.hasSuffix("/custom-properties")
            }
            .map { PreservedRelationship(oldId: $0.id, type: $0.type, target: $0.target, isExternal: $0.isExternal) }

        let preservedPresRels = presRels
            .filter { rel in
                !isRelType(rel.type, matching: OPCRelationshipTypes.slide, suffix: "/slide")
                    && !rel.type.hasSuffix(commentAuthorsRelSuffix)
            }
            .map { PreservedRelationship(oldId: $0.id, type: $0.type, target: $0.target, isExternal: $0.isExternal) }

        return PreservedPackageStore(
            sourcePackage: lazySource,
            rawParts: [:],
            contentTypesByPart: contentTypesByPart,
            defaultExtensions: package.defaultContentTypes,
            preservedRelationshipsByPart: preservedRelationshipsByPart,
            presentationRelationships: preservedPresRels,
            rootRelationships: preservedRootRels,
            slideExtraRelationships: slideExtraRelationships,
            preservedHandoutMasterIdLst: preservedHandoutMasterIdLst,
            preservedPresentationNodes: preservedPresentationNodes,
            customTableStyles: customTableStyles
        )
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    static func nonEmptyElementText(_ el: SwiftOfficeCore.XMLElement?) -> String? {
        guard let el, !el.children.isEmpty else { return nil }
        return nonEmpty(el.textContent)
    }

    static func parseOptionalBool(_ raw: String?) -> Bool? {
        guard let raw else { return nil }
        switch raw.lowercased() {
        case "1", "true", "on", "t": return true
        case "0", "false", "off", "f": return false
        default: return nil
        }
    }

    static func parseISO8601Date(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fractional.date(from: trimmed) {
            return d
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: trimmed)
    }
}
