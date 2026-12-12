import Foundation

extension Presentation {
    public init(contentsOf url: URL, limits: SecurityLimits = .standard) throws(PPTXError) {
        let loaded: Data
        do {
            loaded = try Data(contentsOf: url)
        } catch {
            throw .ioError("Failed to read PPTX at \(url.path): \(error.localizedDescription)")
        }
        if loaded.count > limits.maxArchiveSize {
            throw .securityLimitExceeded(
                "Archive size (\(loaded.count) bytes) exceeds limit of \(limits.maxArchiveSize) bytes"
            )
        }
        try self.init(data: loaded, limits: limits)
    }

    public init(data: Data, limits: SecurityLimits = .standard) throws(PPTXError) {
        self = try PackageReader.read(data: data, limits: limits)
    }
}

private enum PackageReader {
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

    static func read(data: Data, limits: SecurityLimits) throws(PPTXError) -> Presentation {
        let package = try OPCPackage(data: data, limits: limits)

        let rootRels = relationshipsFromRoot(in: package)
        let presPath: String
        if let officeRel = rootRels.first(where: { isRelType($0.type, matching: OPCRelationshipTypes.officeDocument, suffix: "/officeDocument") }),
           !officeRel.isExternal {
            presPath = OPCPackage.resolveTarget(officeRel.target, relativeTo: "")
        } else {
            presPath = OPCPackage.normalizePartPath("/ppt/presentation.xml")
        }

        guard let presDoc = try package.xmlPart(presPath, limits: limits) else {
            throw .missingRequiredPart(presPath)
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

        let presRoot = presDoc.root
        let slideSize = parseSlideSize(presRoot.firstChild(localName: "sldSz"))
        let defaultLanguage = parseDefaultLanguage(presRoot.firstChild(localName: "defaultTextStyle")) ?? "en-US"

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
            var candidateID = SlideID(numericID.map { "slide-\($0)" } ?? "slide-\(index + 1)")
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
        var slideExtraRelationships: [String: [PreservedRelationship]] = [:]

        for entry in slideEntries {
            consumedSlideParts.insert(entry.partPath)
            let result = try readSlide(
                entry: entry,
                package: package,
                theme: theme,
                slideSize: slideSize,
                slideIDByPartPath: slideIDByPartPath,
                limits: limits
            )
            slides.append(result.slide)
            if let notesPath = result.notesPartPath {
                consumedNotesParts.insert(notesPath)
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
            slideExtraRelationships: slideExtraRelationships
        )

        var presentation = Presentation(
            slideSize: slideSize,
            theme: theme,
            defaultLanguage: defaultLanguage,
            properties: properties,
            sections: sections,
            slides: slides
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

    static func relIdAttribute(_ localName: String = "id", on element: XMLElement) -> String? {
        if let exact = element[attribute: "r:\(localName)"] {
            return exact
        }
        return element.attributes.first(where: { $0.prefix != nil && $0.localName == localName })?.value
    }

    static func readDocumentProperties(
        package: OPCPackage,
        rootRels: [OPCRelationship],
        limits: SecurityLimits
    ) throws(PPTXError) -> (DocumentProperties, Set<String>) {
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
        }

        return (props, consumed)
    }

    static func readTheme(
        package: OPCPackage,
        presPath: String,
        presRels: [OPCRelationship],
        limits: SecurityLimits
    ) throws(PPTXError) -> Theme {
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
                if let c = clrScheme.firstChild(localName: "dk1").flatMap(parseColorContainer) { palette.dark1 = c }
                if let c = clrScheme.firstChild(localName: "lt1").flatMap(parseColorContainer) { palette.light1 = c }
                if let c = clrScheme.firstChild(localName: "dk2").flatMap(parseColorContainer) { palette.dark2 = c }
                if let c = clrScheme.firstChild(localName: "lt2").flatMap(parseColorContainer) { palette.light2 = c }
                if let c = clrScheme.firstChild(localName: "accent1").flatMap(parseColorContainer) { palette.accent1 = c }
                if let c = clrScheme.firstChild(localName: "accent2").flatMap(parseColorContainer) { palette.accent2 = c }
                if let c = clrScheme.firstChild(localName: "accent3").flatMap(parseColorContainer) { palette.accent3 = c }
                if let c = clrScheme.firstChild(localName: "accent4").flatMap(parseColorContainer) { palette.accent4 = c }
                if let c = clrScheme.firstChild(localName: "accent5").flatMap(parseColorContainer) { palette.accent5 = c }
                if let c = clrScheme.firstChild(localName: "accent6").flatMap(parseColorContainer) { palette.accent6 = c }
                if let c = clrScheme.firstChild(localName: "hlink").flatMap(parseColorContainer) { palette.hyperlink = c }
                if let c = clrScheme.firstChild(localName: "folHlink").flatMap(parseColorContainer) { palette.followedHyperlink = c }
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

    private static func parseThemeFontGroup(_ groupEl: XMLElement) -> (FontSet, [String: String]) {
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

    static func parseSlideSize(_ sldSz: XMLElement?) -> SlideSize {
        guard let sldSz,
              let cxStr = sldSz.attribute(localName: "cx"),
              let cyStr = sldSz.attribute(localName: "cy"),
              let cx = Int64(cxStr),
              let cy = Int64(cyStr) else {
            return .widescreen16x9
        }
        return SlideSize(width: .emu(cx), height: .emu(cy))
    }

    static func parseDefaultLanguage(_ defaultTextStyle: XMLElement?) -> String? {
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
        in presRoot: XMLElement,
        slideIDByNumericID: [String: SlideID]
    ) -> [Presentation.Section] {
        var sections: [Presentation.Section] = []

        func scanSectionList(_ sectionLst: XMLElement) {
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
        var consumedChartParts: Set<String>
        var extraRelationships: [PreservedRelationship]
    }

    static func readSlide(
        entry: SlideEntry,
        package: OPCPackage,
        theme: Theme,
        slideSize: SlideSize,
        slideIDByPartPath: [String: SlideID],
        limits: SecurityLimits
    ) throws(PPTXError) -> SlideReadResult {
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
        if let layoutRel = slideRels.first(where: { isRelType($0.type, matching: OPCRelationshipTypes.slideLayout, suffix: "/slideLayout") }),
           !layoutRel.isExternal {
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
        if let notesRel = slideRels.first(where: { isRelType($0.type, matching: OPCRelationshipTypes.notesSlide, suffix: "/notesSlide") }),
           !notesRel.isExternal {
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

        for rel in slideRels where !context.consumedRelIds.contains(rel.id) {
            if isRelType(rel.type, matching: OPCRelationshipTypes.slideLayout, suffix: "/slideLayout")
                || isRelType(rel.type, matching: OPCRelationshipTypes.notesSlide, suffix: "/notesSlide") {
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
            consumedChartParts: context.consumedChartParts,
            extraRelationships: extraRels
        )
    }

    private static func inferLayoutKind(from layoutRoot: XMLElement) -> SlideLayoutKind {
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

    private static func parseBackground(
        _ bgEl: XMLElement,
        context: inout SlideReadContext
    ) throws(PPTXError) -> Slide.Background? {
        if let bgPr = bgEl.firstChild(localName: "bgPr") {
            if let solid = bgPr.firstChild(localName: "solidFill"),
               let color = parseColorContainer(solid) {
                return .solid(color)
            }
            if let grad = bgPr.firstChild(localName: "gradFill"),
               case .linearGradient(let stops, let angle) = parseGradientFill(grad) {
                return .linearGradient(stops: stops, angleDegrees: angle)
            }
            if let blipFill = bgPr.firstChild(localName: "blipFill"),
               let blip = blipFill.firstChild(localName: "blip"),
               let asset = try resolveImageAsset(from: blip, context: &context) {
                return .picture(asset)
            }
        }
        if let bgRef = bgEl.firstChild(localName: "bgRef"),
           let idx = bgRef.attribute(localName: "idx"),
           idx != "0",
           let color = parseColorContainer(bgRef) {
            return .solid(color)
        }
        return nil
    }

    private static func parseTransition(_ transEl: XMLElement) -> Slide.Transition? {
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
        switch effectEl.localName {
        case "morph": effect = .morph
        case "fade": effect = .fade
        case "cut": effect = .cut
        case "push": effect = .push
        case "wipe": effect = .wipe
        case "split": effect = .split
        case "dissolve": effect = .dissolve
        default:
            return nil
        }

        return Slide.Transition(
            effect,
            durationMilliseconds: duration,
            advanceOnClick: advanceOnClick,
            advanceAfterMilliseconds: advanceAfter
        )
    }

    private static func readSpeakerNotes(
        notesPath: String,
        package: OPCPackage,
        slideIDByPartPath: [String: SlideID],
        limits: SecurityLimits
    ) throws(PPTXError) -> SpeakerNotes? {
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
            guard phType == "body" || (phType == nil && phIdx == "1") else {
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
    private static func incrementElementCount(in context: inout SlideReadContext) throws(PPTXError) {
        context.elementCount += 1
        if context.elementCount > context.limits.maxElementsPerSlide {
            throw .securityLimitExceeded(
                "Slide element count (\(context.elementCount)) exceeds limit of \(context.limits.maxElementsPerSlide)"
            )
        }
    }

    static func parseShapeTree(
        _ container: XMLElement,
        slide: inout Slide,
        context: inout SlideReadContext,
        isTopLevel: Bool
    ) throws(PPTXError) -> [SlideElement] {
        var elements: [SlideElement] = []

        for child in container.elementChildren {
            switch child.localName {
            case "nvGrpSpPr", "grpSpPr":
                continue
            case "sp":
                try incrementElementCount(in: &context)
                if let parsed = parseShape(child, slide: &slide, context: &context, isTopLevel: isTopLevel) {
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
        _ sp: XMLElement,
        slide: inout Slide,
        context: inout SlideReadContext,
        isTopLevel: Bool
    ) -> SlideElement? {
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

        if spPr?.firstChild(localName: "custGeom") != nil || spPr?.firstChild(localName: "blipFill") != nil {
            return .preserved(
                makePreservedElement(
                    sp,
                    name: name,
                    frame: hasExplicitXfrm ? frame : nil,
                    context: &context
                )
            )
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
        let fill = parseFill(in: spPr, styleEl: styleEl)
        let stroke = parseStroke(spPr?.firstChild(localName: "ln"), styleEl: styleEl)
        let shadow = parseShadow(spPr?.firstChild(localName: "effectLst"))
        let textBody = sp.firstChild(localName: "txBody").map { parseTextBody($0, context: &context) }

        if isTopLevel, let ph = placeholder {
            let plain = textBody?.plainText ?? ""
            let isUnstyledConvenienceCandidate = fill == .none
                && stroke == nil
                && shadow == nil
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
        let isTextBoxCandidate = (placeholder != nil && prstGeomEl == nil)
            || (isTxBox && (geometryName == nil || geometryName == "rect"))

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
        _ pic: XMLElement,
        context: inout SlideReadContext
    ) throws(PPTXError) -> SlideElement {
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
              blip.firstChild(localName: "extLst") == nil || relIdAttribute("embed", on: blip) != nil,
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
        from blip: XMLElement,
        context: inout SlideReadContext
    ) throws(PPTXError) -> ImageAsset? {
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
        _ gf: XMLElement,
        context: inout SlideReadContext
    ) throws(PPTXError) -> SlideElement {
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
            if let chartDoc = try context.package.xmlPart(chartPath, limits: context.limits),
               let parsedChart = parseChartDocument(chartDoc.root) {
                context.consumedRelIds.insert(rId)
                context.consumedChartParts.insert(chartPath)
                for chartRel in context.package.relationships(for: chartPath)
                where !chartRel.isExternal && isRelType(chartRel.type, matching: OPCRelationshipTypes.package, suffix: "/package") {
                    let targetPart = OPCPackage.resolveTarget(chartRel.target, relativeTo: chartPath)
                    context.consumedChartParts.insert(targetPart)
                }
                return .chart(ChartElement(parsedChart, frame: frame, name: name, altText: altText))
            }
        }

        return .preserved(
            makePreservedElement(
                gf,
                name: name,
                frame: hasExplicitXfrm ? frame : nil,
                context: &context
            )
        )
    }

    private static func parseTable(
        _ tblEl: XMLElement,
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
                              let color = parseColorContainer(solid) {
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

    private static func parseChartDocument(_ chartSpaceRoot: XMLElement) -> SlideChart? {
        guard let chartEl = chartSpaceRoot.firstChild(localName: "chart"),
              let plotArea = chartEl.firstChild(localName: "plotArea") else {
            return nil
        }

        let ignoredPlotChildren: Set<String> = [
            "layout", "catAx", "valAx", "dateAx", "serAx", "spPr", "dTable", "extLst"
        ]
        let plotCharts = plotArea.elementChildren.filter { !ignoredPlotChildren.contains($0.localName) }
        guard plotCharts.count == 1, let plotEl = plotCharts.first else {
            return nil
        }

        let kind: ChartKind
        switch plotEl.localName {
        case "barChart", "bar3DChart":
            let dir = plotEl.firstChild(localName: "barDir")?.attribute(localName: "val") ?? "col"
            let grouping = plotEl.firstChild(localName: "grouping")?.attribute(localName: "val") ?? "clustered"
            let isStacked = grouping == "stacked" || grouping == "percentStacked"
            if dir == "bar" {
                kind = isStacked ? .barStacked : .barClustered
            } else {
                kind = isStacked ? .columnStacked : .columnClustered
            }
        case "lineChart", "line3DChart":
            kind = .line
        case "areaChart", "area3DChart":
            kind = .area
        case "pieChart", "pie3DChart":
            kind = .pie
        case "doughnutChart":
            kind = .doughnut
        default:
            return nil
        }

        let title = parseChartTitle(chartEl.firstChild(localName: "title"))
        let legendPosition: ChartLegendPosition
        if let legendEl = chartEl.firstChild(localName: "legend") {
            let rawPos = legendEl.firstChild(localName: "legendPos")?.attribute(localName: "val") ?? "b"
            if rawPos == "tr" {
                legendPosition = .right
            } else {
                legendPosition = ChartLegendPosition(rawValue: rawPos) ?? .bottom
            }
        } else {
            legendPosition = .none
        }

        var showsDataLabels = false
        if let dLbls = plotEl.firstChild(localName: "dLbls") {
            let flags = ["showVal", "showPercent", "showCatName", "showSerName"]
            for flag in flags where parseOptionalBool(dLbls.firstChild(localName: flag)?.attribute(localName: "val")) == true {
                showsDataLabels = true
                break
            }
        }

        var categories: [String] = []
        var series: [ChartSeries] = []
        var numberFormat = "General"

        for serEl in plotEl.children(localName: "ser") {
            let serName = parseChartSeriesName(serEl.firstChild(localName: "tx")) ?? ""
            let serColor = serEl.firstChild(localName: "spPr")?
                .firstChild(localName: "solidFill")
                .flatMap(parseColorContainer)

            if categories.isEmpty, let catEl = serEl.firstChild(localName: "cat") {
                categories = parseChartStringPoints(catEl)
            }

            let (vals, fmt) = parseChartNumericPoints(serEl.firstChild(localName: "val"))
            if let fmt, numberFormat == "General" {
                numberFormat = fmt
            }
            series.append(ChartSeries(name: serName, values: vals, color: serColor))
        }

        if categories.isEmpty, let maxLen = series.map({ $0.values.count }).max(), maxLen > 0 {
            categories = (1...maxLen).map { "\($0)" }
        }

        return SlideChart(
            kind,
            title: title,
            categories: categories,
            series: series,
            legendPosition: legendPosition,
            showsDataLabels: showsDataLabels,
            numberFormat: numberFormat
        )
    }

    private static func parseChartTitle(_ titleEl: XMLElement?) -> String? {
        guard let titleEl, let txEl = titleEl.firstChild(localName: "tx") else { return nil }
        if let rich = txEl.firstChild(localName: "rich") {
            let paras = rich.children(localName: "p").map { p in
                p.elementChildren.compactMap { child -> String? in
                    if child.localName == "r" || child.localName == "fld" {
                        return child.firstChild(localName: "t")?.textContent
                    }
                    if child.localName == "br" {
                        return "\n"
                    }
                    return nil
                }.joined()
            }
            return nonEmpty(paras.joined(separator: "\n"))
        }
        if let strRef = txEl.firstChild(localName: "strRef") {
            let pts = extractCachedStringPoints(from: strRef.firstChild(localName: "strCache"))
            return nonEmpty(pts.joined(separator: " "))
        }
        return nonEmptyElementText(txEl.firstChild(localName: "v"))
    }

    private static func parseChartSeriesName(_ txEl: XMLElement?) -> String? {
        guard let txEl else { return nil }
        if let v = nonEmptyElementText(txEl.firstChild(localName: "v")) {
            return v
        }
        if let strRef = txEl.firstChild(localName: "strRef") {
            return extractCachedStringPoints(from: strRef.firstChild(localName: "strCache")).first
        }
        return nil
    }

    private static func parseChartStringPoints(_ catEl: XMLElement) -> [String] {
        if let strCache = catEl.firstChild(localName: "strRef")?.firstChild(localName: "strCache")
            ?? catEl.firstChild(localName: "strLit") {
            return extractCachedStringPoints(from: strCache)
        }
        if let numCache = catEl.firstChild(localName: "numRef")?.firstChild(localName: "numCache")
            ?? catEl.firstChild(localName: "numLit") {
            return extractCachedStringPoints(from: numCache)
        }
        return []
    }

    private static func extractCachedStringPoints(from cacheEl: XMLElement?) -> [String] {
        guard let cacheEl else { return [] }
        let ptEls = cacheEl.children(localName: "pt")
        guard !ptEls.isEmpty else { return [] }
        let maxAllowedPoints = min(max(ptEls.count, 1) * 16, 100_000)
        let rawDeclaredCount = cacheEl.firstChild(localName: "ptCount")?
            .attribute(localName: "val")
            .flatMap(Int.init) ?? 0
        let declaredCount = min(max(rawDeclaredCount, 0), maxAllowedPoints)

        var indexed: [(Int, String)] = []
        var maxIdx = -1
        for (fallbackIdx, pt) in ptEls.enumerated() {
            let idx = pt.attribute(localName: "idx").flatMap(Int.init) ?? fallbackIdx
            if idx < 0 || idx >= maxAllowedPoints {
                continue
            }
            let val = pt.firstChild(localName: "v")?.textContent ?? ""
            indexed.append((idx, val))
            if idx > maxIdx { maxIdx = idx }
        }
        let count = min(max(declaredCount, maxIdx + 1), maxAllowedPoints)
        guard count > 0 else { return [] }
        var result = Array(repeating: "", count: count)
        for (idx, val) in indexed where idx >= 0 && idx < count {
            result[idx] = val
        }
        return result
    }

    private static func parseChartNumericPoints(_ valEl: XMLElement?) -> ([Double], String?) {
        guard let valEl,
              let cacheEl = valEl.firstChild(localName: "numRef")?.firstChild(localName: "numCache")
                ?? valEl.firstChild(localName: "numLit") else {
            return ([], nil)
        }
        let fmt = nonEmptyElementText(cacheEl.firstChild(localName: "formatCode"))
        let ptEls = cacheEl.children(localName: "pt")
        guard !ptEls.isEmpty else { return ([], fmt) }
        let maxAllowedPoints = min(max(ptEls.count, 1) * 16, 100_000)
        let rawDeclaredCount = cacheEl.firstChild(localName: "ptCount")?
            .attribute(localName: "val")
            .flatMap(Int.init) ?? 0
        let declaredCount = min(max(rawDeclaredCount, 0), maxAllowedPoints)

        var indexed: [(Int, Double)] = []
        var maxIdx = -1
        for (fallbackIdx, pt) in ptEls.enumerated() {
            let idx = pt.attribute(localName: "idx").flatMap(Int.init) ?? fallbackIdx
            if idx < 0 || idx >= maxAllowedPoints {
                continue
            }
            let val = Double(pt.firstChild(localName: "v")?.textContent ?? "0") ?? 0.0
            indexed.append((idx, val.isFinite ? val : 0.0))
            if idx > maxIdx { maxIdx = idx }
        }
        let count = min(max(declaredCount, maxIdx + 1), maxAllowedPoints)
        guard count > 0 else { return ([], fmt) }
        var result = Array(repeating: 0.0, count: count)
        for (idx, val) in indexed where idx >= 0 && idx < count {
            result[idx] = val
        }
        return (result, fmt)
    }

    private static func parseConnector(_ cxn: XMLElement, context: inout SlideReadContext) -> Connector {
        let cNvPr = cxn.firstChild(localName: "nvCxnSpPr")?.firstChild(localName: "cNvPr")
        let name = nonEmpty(cNvPr?.attribute(localName: "name"))
        let spPr = cxn.firstChild(localName: "spPr")
        let styleEl = cxn.firstChild(localName: "style")
        let (frame, _, _, flipH, flipV) = parseTransform(spPr?.firstChild(localName: "xfrm"))
        let preset = nonEmpty(spPr?.firstChild(localName: "prstGeom")?.attribute(localName: "prst")) ?? "line"
        let stroke = parseStroke(spPr?.firstChild(localName: "ln"), styleEl: styleEl) ?? StrokeStyle()
        return Connector(
            frame: frame,
            presetGeometry: preset,
            stroke: stroke,
            isFlippedHorizontally: flipH,
            isFlippedVertically: flipV,
            name: name
        )
    }

    private static func parseGroup(
        _ grp: XMLElement,
        slide: inout Slide,
        context: inout SlideReadContext
    ) throws(PPTXError) -> ShapeGroup {
        let cNvPr = grp.firstChild(localName: "nvGrpSpPr")?.firstChild(localName: "cNvPr")
        let name = nonEmpty(cNvPr?.attribute(localName: "name"))
        let altText = nonEmpty(cNvPr?.attribute(localName: "descr"))
        let xfrm = grp.firstChild(localName: "grpSpPr")?.firstChild(localName: "xfrm")
        let (frame, _, rotation, _, _) = parseTransform(xfrm)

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
            name: name,
            altText: altText
        )
    }

    private static func makePreservedElement(
        _ xml: XMLElement,
        name: String?,
        frame: SlideFrame?,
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

        let rels = collectRelationships(in: xml, relsById: context.relsById, consumedIds: &context.consumedRelIds)
        return PreservedElement(name: resolvedName, frame: resolvedFrame, xml: xml, relationships: rels)
    }
}

// MARK: - Text, Styles, Geometry & Preserved Store

extension PackageReader {
    static func parseTextBody(
        _ txBodyEl: XMLElement,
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

    private static func parseSpacingPoints(_ container: XMLElement?) -> Double? {
        guard let valStr = container?.firstChild(localName: "spcPts")?.attribute(localName: "val"),
              let val = Double(valStr) else {
            return nil
        }
        return val / 100.0
    }

    private static func parseRunProperties(
        _ rPr: XMLElement?,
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

        let color = rPr.firstChild(localName: "solidFill").flatMap(parseColorContainer)
        let highlight = rPr.firstChild(localName: "highlight").flatMap(parseColorContainer)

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
        _ hlinkEl: XMLElement?,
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

    static func parseTransform(_ xfrm: XMLElement?) -> (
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

    static func parseAdjustments(_ avLst: XMLElement?) -> [String: Int] {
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

    static func parseIsDecorative(_ cNvPr: XMLElement?) -> Bool {
        guard let extLst = cNvPr?.firstChild(localName: "extLst") else { return false }
        for ext in extLst.children(localName: "ext") {
            if let dec = ext.firstChild(localName: "decorative"),
               parseOptionalBool(dec.attribute(localName: "val")) == true {
                return true
            }
        }
        return false
    }

    static func parseFill(in spPr: XMLElement?, styleEl: XMLElement?) -> FillStyle {
        if let spPr {
            if spPr.firstChild(localName: "noFill") != nil {
                return .none
            }
            if let solid = spPr.firstChild(localName: "solidFill"),
               let color = parseColorContainer(solid) {
                return .solid(color)
            }
            if let grad = spPr.firstChild(localName: "gradFill") {
                return parseGradientFill(grad)
            }
        }
        if let fillRef = styleEl?.firstChild(localName: "fillRef"),
           let idx = fillRef.attribute(localName: "idx"),
           idx != "0",
           let color = parseColorContainer(fillRef) {
            return .solid(color)
        }
        return .none
    }

    static func parseGradientFill(_ gradEl: XMLElement) -> FillStyle {
        var stops: [GradientStop] = []
        if let gsLst = gradEl.firstChild(localName: "gsLst") {
            for gs in gsLst.children(localName: "gs") {
                let posRaw = Double(gs.attribute(localName: "pos") ?? "0") ?? 0
                if let color = parseColorContainer(gs) {
                    stops.append(GradientStop(position: posRaw / 100_000.0, color: color))
                }
            }
        }
        let angRaw = gradEl.firstChild(localName: "lin")?
            .attribute(localName: "ang")
            .flatMap(Double.init) ?? 5_400_000.0
        return stops.isEmpty ? .none : .linearGradient(stops: stops, angleDegrees: angRaw / 60_000.0)
    }

    static func parseStroke(_ lnEl: XMLElement?, styleEl: XMLElement?) -> StrokeStyle? {
        if let lnEl {
            if lnEl.firstChild(localName: "noFill") != nil {
                return nil
            }
            let width = lnEl.attribute(localName: "w").flatMap(Int64.init).map(Length.init(emu:)) ?? .pt(1)
            let color = lnEl.firstChild(localName: "solidFill").flatMap(parseColorContainer)
                ?? styleEl?.firstChild(localName: "lnRef").flatMap(parseColorContainer)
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
           let color = parseColorContainer(lnRef) {
            return StrokeStyle(width: .pt(1), color: color)
        }
        return nil
    }

    static func parseShadow(_ effectLst: XMLElement?) -> ShadowStyle? {
        guard let outer = effectLst?.firstChild(localName: "outerShdw") else { return nil }
        let blur = outer.attribute(localName: "blurRad").flatMap(Int64.init).map(Length.init(emu:)) ?? .pt(4)
        let dist = outer.attribute(localName: "dist").flatMap(Int64.init).map(Length.init(emu:)) ?? .pt(2)
        let dirRaw = outer.attribute(localName: "dir").flatMap(Double.init) ?? 5_400_000.0
        let parsedColor = parseColorContainer(outer) ?? .black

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

    static func parseColorContainer(_ container: XMLElement) -> SlideColor? {
        for child in container.elementChildren {
            if let parsed = parseColorElement(child) {
                return parsed
            }
        }
        return nil
    }

    static func parseColorElement(_ el: XMLElement) -> SlideColor? {
        let base: SlideColor
        switch el.localName {
        case "srgbClr":
            guard let val = nonEmpty(el.attribute(localName: "val")), val.count == 6 else { return nil }
            base = .hex(val)
        case "sysClr":
            guard let name = nonEmpty(el.attribute(localName: "val")) else { return nil }
            let fallbackHex = name.lowercased().contains("window") && !name.lowercased().contains("text")
                ? "FFFFFF"
                : "000000"
            let last = nonEmpty(el.attribute(localName: "lastClr")) ?? fallbackHex
            base = .system(name: name, lastRGB: last.uppercased())
        case "schemeClr":
            guard let raw = nonEmpty(el.attribute(localName: "val")),
                  let sc = SchemeColor(rawValue: raw) else {
                return nil
            }
            base = .scheme(sc)
        case "prstClr":
            guard let name = nonEmpty(el.attribute(localName: "val")) else { return nil }
            base = .preset(name)
        case "scrgbClr":
            let rRaw = Double(el.attribute(localName: "r") ?? "0") ?? 0
            let gRaw = Double(el.attribute(localName: "g") ?? "0") ?? 0
            let bRaw = Double(el.attribute(localName: "b") ?? "0") ?? 0
            let r = UInt8(clampedInt((rRaw / 100_000.0) * 255.0, min: 0, max: 255))
            let g = UInt8(clampedInt((gRaw / 100_000.0) * 255.0, min: 0, max: 255))
            let b = UInt8(clampedInt((bRaw / 100_000.0) * 255.0, min: 0, max: 255))
            base = .rgb(r, g, b)
        default:
            return nil
        }

        let transforms = parseColorTransforms(in: el)
        return transforms.isEmpty ? base : .modified(base, transforms)
    }

    private static func parseColorTransforms(in colorEl: XMLElement) -> [ColorTransform] {
        var list: [ColorTransform] = []
        for child in colorEl.elementChildren {
            guard let valStr = child.attribute(localName: "val"),
                  let raw = Double(valStr) else {
                continue
            }
            let pct = raw / 1_000.0
            switch child.localName {
            case "alpha": list.append(.alpha(pct))
            case "tint": list.append(.tint(pct))
            case "shade": list.append(.shade(pct))
            case "lumMod": list.append(.luminanceModulation(pct))
            case "lumOff": list.append(.luminanceOffset(pct))
            case "satMod": list.append(.saturationModulation(pct))
            default: break
            }
        }
        return list
    }

    static func collectRelationships(
        in element: XMLElement,
        relsById: [String: OPCRelationship],
        consumedIds: inout Set<String>
    ) -> [PreservedRelationship] {
        var collected: [PreservedRelationship] = []
        var seen: Set<String> = []

        func visit(_ el: XMLElement) {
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

    static func buildPreservedStore(
        package: OPCPackage,
        presPath: String,
        rootRels: [OPCRelationship],
        presRels: [OPCRelationship],
        consumedDocPropParts: Set<String>,
        consumedSlideParts: Set<String>,
        consumedNotesParts: Set<String>,
        consumedChartParts: Set<String>,
        slideExtraRelationships: [String: [PreservedRelationship]]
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

        var rawParts: [String: Data] = [:]
        for (rawPath, partBytes) in package.parts {
            let norm = OPCPackage.normalizePartPath(rawPath)
            if !excludedParts.contains(norm), !norm.hasSuffix(".rels") {
                rawParts[norm] = partBytes
            }
        }

        var preservedRelationshipsByPart: [String: [OPCRelationship]] = [:]
        for (sourcePart, rels) in package.relationshipsByPart where !rels.isEmpty {
            let normSource = sourcePart.isEmpty || sourcePart == "/" ? "" : OPCPackage.normalizePartPath(sourcePart)
            if normSource.isEmpty || excludedParts.contains(normSource) {
                continue
            }
            if rawParts[normSource] != nil {
                preservedRelationshipsByPart[normSource] = rels
            }
        }

        var contentTypesByPart: [String: String] = [:]
        for (partPath, ct) in package.overrideContentTypes {
            let norm = OPCPackage.normalizePartPath(partPath)
            if rawParts[norm] != nil {
                contentTypesByPart[norm] = ct
            }
        }

        let preservedRootRels = rootRels
            .filter { rel in
                !isRelType(rel.type, matching: OPCRelationshipTypes.officeDocument, suffix: "/officeDocument")
                    && !isRelType(rel.type, matching: OPCRelationshipTypes.coreProperties, suffix: "/coreProperties")
                    && !isRelType(rel.type, matching: OPCRelationshipTypes.extendedProperties, suffix: "/extendedProperties")
            }
            .map { PreservedRelationship(oldId: $0.id, type: $0.type, target: $0.target, isExternal: $0.isExternal) }

        let preservedPresRels = presRels
            .filter { rel in
                !isRelType(rel.type, matching: OPCRelationshipTypes.slide, suffix: "/slide")
            }
            .map { PreservedRelationship(oldId: $0.id, type: $0.type, target: $0.target, isExternal: $0.isExternal) }

        return PreservedPackageStore(
            rawParts: rawParts,
            contentTypesByPart: contentTypesByPart,
            defaultExtensions: package.defaultContentTypes,
            preservedRelationshipsByPart: preservedRelationshipsByPart,
            presentationRelationships: preservedPresRels,
            rootRelationships: preservedRootRels,
            slideExtraRelationships: slideExtraRelationships
        )
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    static func nonEmptyElementText(_ el: XMLElement?) -> String? {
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
