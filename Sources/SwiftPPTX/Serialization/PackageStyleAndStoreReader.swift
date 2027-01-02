import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

// MARK: - Text, Styles, Geometry and Preserved Store

extension PackageReader: DrawingMLShapeReader {
    static func parseTextBody(_ element: SwiftOfficeCore.XMLElement, context: inout SlideReadContext) -> TextBody {
        parseTextBody(element) { parseHyperlink($0, context: &context) }
    }

    static func parseRunProperties(
        _ element: SwiftOfficeCore.XMLElement?, context: inout SlideReadContext
    ) -> (TextStyle, OfficeHyperlink?) {
        parseRunProperties(element) { parseHyperlink($0, context: &context) }
    }

    static func parseHyperlink(
        _ hlinkEl: SwiftOfficeCore.XMLElement?,
        context: inout SlideReadContext
    ) -> OfficeHyperlink? {
        guard let hlinkEl else { return nil }
        let tooltip = nonEmpty(hlinkEl.attribute(localName: "tooltip"))
        let action = (hlinkEl.attribute(localName: "action") ?? "").lowercased()

        if action == "ppaction://media" { return nil }
        if action.contains("jump=nextslide") { return .nextSlide(tooltip: tooltip) }
        if action.contains("jump=previousslide") { return .previousSlide(tooltip: tooltip) }
        if action.contains("jump=firstslide") { return .firstSlide(tooltip: tooltip) }
        if action.contains("jump=lastslide") { return .lastSlide(tooltip: tooltip) }

        guard let rId = relIdAttribute("id", on: hlinkEl),
              let rel = context.relsById[rId] else {
            return nil
        }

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
            if id.rawValue.lowercased() == lower { return id }
        }
        return nil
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

    static func collectRelationships(
        in element: SwiftOfficeCore.XMLElement,
        relsById: [String: OPCRelationship]
    ) -> [PreservedRelationship] {
        var collected: [PreservedRelationship] = []
        var seen: Set<String> = []
        func visit(_ el: SwiftOfficeCore.XMLElement) {
            for attr in el.attributes where el.isRelationshipAttribute(attr) {
                if let rel = relsById[attr.value] {
                    if seen.insert(rel.id).inserted {
                        collected.append(
                            PreservedRelationship(oldId: rel.id, type: rel.type, target: rel.target, isExternal: rel.isExternal)
                        )
                    }
                }
            }
            for child in el.elementChildren { visit(child) }
        }
        visit(element)
        return collected
    }
}

// MARK: - Comments, Custom Table Styles and Preserved Store Construction

extension PackageReader {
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
        guard let doc = try? package.xmlPart(commentsPath, limits: limits) else { return [] }
        return doc.root.children(localName: "cm").map { cmEl in
            let authorID = cmEl.attribute(localName: "authorId") ?? ""
            let info = authors[authorID] ?? CommentAuthorInfo(name: "", initials: "")
            let dt = normalizeCommentTimestamp(cmEl.attribute(localName: "dt"))
            let text = cmEl.firstChild(localName: "text")?.textContent ?? ""
            let posEl = cmEl.firstChild(localName: "pos")
            let rawX = posEl?.attribute(localName: "x").flatMap(Double.init) ?? 0.0
            let rawY = posEl?.attribute(localName: "y").flatMap(Double.init) ?? 0.0
            var comment = SlideComment(
                author: info.name, initials: info.initials, text: text,
                position: OfficePoint(x: .pt(rawX / 8.0), y: .pt(rawY / 8.0))
            )
            comment.timestamp = dt
            if let author = UInt32(authorID), let index = cmEl.attribute(localName: "idx").flatMap(UInt32.init) {
                comment.source = SlideComment.Source(authorID: author, index: index)
            }
            return comment
        }
    }

    private static func normalizeCommentTimestamp(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        let chars = Array(trimmed)
        if chars.count == 10, chars[4] == "-", chars[7] == "-",
           chars.enumerated().allSatisfy({ $0.offset == 4 || $0.offset == 7 || $0.element.isASCII && $0.element.isNumber }) {
            return "\(trimmed)T00:00:00Z"
        }
        return trimmed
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
        guard let doc = try? package.xmlPart(stylesPath, limits: limits) else { return [:] }

        var result: [String: ResolvedTableStylePalette] = [:]
        for styleEl in doc.root.children(localName: "tblStyle") {
            guard let styleID = nonEmpty(styleEl.attribute(localName: "styleId"))?
                .trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            else { continue }
            let wholeTbl = styleEl.firstChild(localName: "wholeTbl")
            let firstRow = styleEl.firstChild(localName: "firstRow")
            let band1H = styleEl.firstChild(localName: "band1H")
            result[styleID] = ResolvedTableStylePalette(
                wholeFill: extractTableSectionFill(wholeTbl),
                headerFill: extractTableSectionFill(firstRow),
                headerTextColor: extractTableSectionTextColor(firstRow) ?? extractTableSectionTextColor(wholeTbl),
                bandedFill: extractTableSectionFill(band1H),
                gridBorder: extractTableWholeBorder(wholeTbl)
            )
        }
        return result
    }

    private static func extractTableSectionFill(_ section: SwiftOfficeCore.XMLElement?) -> OfficeColor? {
        guard let tcStyle = section?.firstChild(localName: "tcStyle") else { return nil }
        if let fill = tcStyle.firstChild(localName: "fill") {
            if fill.firstChild(localName: "noFill") != nil { return .noneColorPlaceholder }
            if let solid = fill.firstChild(localName: "solidFill") { return DrawingMLColorReader.read(solid) }
        }
        if let fillRef = tcStyle.firstChild(localName: "fillRef"), fillRef.attribute(localName: "idx") != "0" {
            return DrawingMLColorReader.read(fillRef)
        }
        return nil
    }

    private static func extractTableSectionTextColor(_ section: SwiftOfficeCore.XMLElement?) -> OfficeColor? {
        section?.firstChild(localName: "tcTxStyle").flatMap(DrawingMLColorReader.read)
    }

    private static func extractTableWholeBorder(_ section: SwiftOfficeCore.XMLElement?) -> OfficeStrokeStyle? {
        guard let tcBdr = section?.firstChild(localName: "tcBdr") else { return nil }
        for tag in ["insideH", "insideV", "top", "bottom", "left", "right"] {
            if let ln = tcBdr.firstChild(localName: tag)?.firstChild(localName: "ln"),
               let stroke = parseStroke(ln, styleEl: nil) {
                return stroke
            }
        }
        return nil
    }

    static func buildPreservedStore(
        package: OPCPackage,
        presPath: String,
        rootRels: [OPCRelationship],
        presRels: [OPCRelationship],
        consumedDocPropParts: Set<String>,
        consumedSlideParts: Set<String>,
        consumedNotesParts: Set<String>,
        consumedCommentParts: Set<String>,
        preservedNotesMasterIdLst: SwiftOfficeCore.XMLElement?,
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
        excludedParts.formUnion(consumedCommentParts)

        let modernComments = Set(package.relationshipsByPart.flatMap { source, relationships in
            relationships.filter(ModernComments.isThread).map {
                OPCPackage.canonicalKey(OPCPackage.resolveTarget($0.target, relativeTo: source))
            }
        })
        var lazySource = package
        var keptNormalizedPaths: Set<String> = []
        for rawPath in package.partPaths {
            let norm = OPCPackage.normalizePartPath(rawPath)
            if excludedParts.contains(norm) || norm.hasSuffix(".rels")
                || norm == "/ppt/commentAuthors.xml"
                || norm.hasPrefix("/ppt/comments/") && !modernComments.contains(OPCPackage.canonicalKey(norm)) {
                lazySource.removePart(norm)
            } else {
                keptNormalizedPaths.insert(norm)
            }
        }
        lazySource.relationshipsByPart.removeAll()

        var preservedRelationshipsByPart: PartDictionary<[OPCRelationship]> = [:]
        for (sourcePart, rels) in package.relationshipsByPart where !rels.isEmpty {
            let normSource = (sourcePart.isEmpty || sourcePart == "/") ? "" : OPCPackage.normalizePartPath(sourcePart)
            if normSource.isEmpty || !keptNormalizedPaths.contains(normSource) { continue }
            preservedRelationshipsByPart[normSource] = rels
        }

        var contentTypesByPart: PartDictionary<String> = [:]
        for path in keptNormalizedPaths where modernComments.contains(OPCPackage.canonicalKey(path)) {
            contentTypesByPart[path] = ModernComments.contentType
        }
        for (partPath, ct) in package.overrideContentTypes {
            let norm = OPCPackage.normalizePartPath(partPath)
            if keptNormalizedPaths.contains(norm) { contentTypesByPart[norm] = ct }
        }

        let preservedRootRels = rootRels.filter { rel in
            !isRelType(rel.type, matching: OPCRelationshipTypes.officeDocument, suffix: "/officeDocument")
                && !isRelType(rel.type, matching: OPCRelationshipTypes.coreProperties, suffix: "/coreProperties")
                && !isRelType(rel.type, matching: OPCRelationshipTypes.extendedProperties, suffix: "/extendedProperties")
                && !rel.type.hasSuffix("/custom-properties")
        }.map { PreservedRelationship(oldId: $0.id, type: $0.type, target: $0.target, isExternal: $0.isExternal) }

        var masters = Set<String>()
        let preservedPresRels = presRels.filter { rel in
            if !rel.isExternal, rel.type.hasSuffix("/slideMaster") {
                let path = OPCPackage.resolveTarget(rel.target, relativeTo: presPath)
                return masters.insert(OPCPackage.canonicalKey(path)).inserted
            }
            return !isRelType(rel.type, matching: OPCRelationshipTypes.slide, suffix: "/slide")
                && !rel.type.hasSuffix(commentAuthorsRelSuffix)
        }.map { rel in
            // Merged and authored relationships share the output presentation's base path.
            var target = rel.target
            if !rel.isExternal, presPath != "/ppt/presentation.xml" {
                let path = OPCPackage.resolveTarget(target, relativeTo: presPath)
                target = OPCPackage.relativeTarget(to: path, from: "/ppt/presentation.xml")
            }
            return PreservedRelationship(oldId: rel.id, type: rel.type, target: target, isExternal: rel.isExternal)
        }

        return PreservedPackageStore(
            sourcePackage: lazySource,
            rawParts: [:],
            contentTypesByPart: contentTypesByPart,
            defaultExtensions: package.defaultContentTypes,
            preservedRelationshipsByPart: preservedRelationshipsByPart,
            presentationRelationships: preservedPresRels,
            rootRelationships: preservedRootRels,
            preservedNotesMasterIdLst: preservedNotesMasterIdLst,
            preservedHandoutMasterIdLst: preservedHandoutMasterIdLst,
            preservedPresentationNodes: preservedPresentationNodes,
            customTableStyles: customTableStyles
        )
    }

    static func nonEmptyElementText(_ el: SwiftOfficeCore.XMLElement?) -> String? {
        guard let el, !el.children.isEmpty else { return nil }
        return nonEmpty(el.textContent)
    }
}
