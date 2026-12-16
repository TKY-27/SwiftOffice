import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

enum PreservedPackageMerger {
    static func append(_ other: Presentation, into target: inout Presentation) {
        guard !other.slides.isEmpty else { return }

        var incomingSlides = prepareIncomingSlides(from: other, existingSlides: target.slides)
        if let otherStore = other.preservedStore {
            ensureTargetHasPreservedStore(&target)
            if var baseStore = target.preservedStore {
                baseStore.mergeGeneration += 1
                mergeStore(otherStore, into: &baseStore, incomingSlides: &incomingSlides)
                target.preservedStore = baseStore
            }
        }

        appendPreparedSlides(incomingSlides, into: &target)
    }

    private static func prepareIncomingSlides(
        from other: Presentation,
        existingSlides: [Slide]
    ) -> [Slide] {
        var usedSlideIDs = Set(existingSlides.map(\.id))
        let nonAutoIncoming = Set(other.slides.map(\.id).filter { !isPositionalAutoSlideID($0) })
        let otherExplicitIDs = Set(other.slides.map(\.id))
        var nextNum = max(256 + existingSlides.count, maxNumericSlideSuffix(in: existingSlides) + 1)
        var slideIDRemap: [SlideID: SlideID] = [:]
        var incomingSlides = other.slides

        for idx in incomingSlides.indices {
            let origID = incomingSlides[idx].id
            if isPositionalAutoSlideID(origID) || usedSlideIDs.contains(origID) {
                let assigned = allocateMergedSlideID(
                    for: origID, used: &usedSlideIDs, reservedIncoming: nonAutoIncoming,
                    remap: &slideIDRemap, nextNum: &nextNum
                )
                incomingSlides[idx].id = assigned
                incomingSlides[idx].preservedNumericSlideID = nil
            } else {
                usedSlideIDs.insert(origID)
                if let pNum = incomingSlides[idx].preservedNumericSlideID,
                   existingSlides.contains(where: { Presentation.preferredNumericSlideID(for: $0) == pNum }) {
                    incomingSlides[idx].preservedNumericSlideID = nil
                }
            }
            let origPositional = SlideID("slide-\(256 + idx)")
            if !otherExplicitIDs.contains(origPositional), slideIDRemap[origPositional] == nil {
                slideIDRemap[origPositional] = incomingSlides[idx].id
            }
        }

        if !slideIDRemap.isEmpty {
            for idx in incomingSlides.indices {
                remapInternalSlideHyperlinks(on: &incomingSlides[idx], using: slideIDRemap)
            }
        }
        return incomingSlides
    }

    private static func allocateMergedSlideID(
        for origID: SlideID,
        used: inout Set<SlideID>,
        reservedIncoming: Set<SlideID>,
        remap: inout [SlideID: SlideID],
        nextNum: inout Int
    ) -> SlideID {
        if let mapped = remap[origID], !used.contains(mapped) {
            used.insert(mapped)
            return mapped
        }
        while used.contains(SlideID("slide-\(nextNum)")) || reservedIncoming.contains(SlideID("slide-\(nextNum)")) {
            nextNum += 1
        }
        let fresh = SlideID("slide-\(nextNum)")
        nextNum += 1
        used.insert(fresh)
        if remap[origID] == nil {
            remap[origID] = fresh
        }
        return fresh
    }

    private static func isPositionalAutoSlideID(_ id: SlideID) -> Bool {
        let raw = id.rawValue
        guard raw.hasPrefix("slide-") else { return false }
        let suffix = raw.dropFirst(6)
        return !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
    }

    private static func ensureTargetHasPreservedStore(_ target: inout Presentation) {
        guard target.preservedStore == nil else { return }
        if target.slides.isEmpty {
            target.preservedStore = PreservedPackageStore(
                importedTheme: target.theme,
                importedDefaultLanguage: target.defaultLanguage,
                mergeGeneration: 0
            )
            return
        }
        let seeded = makeStandardStore(for: target)
        for sIdx in target.slides.indices where target.slides[sIdx].customLayoutPartPath == nil {
            let layoutNum = target.slides[sIdx].layout.rawValue
            target.slides[sIdx].customLayoutPartPath = "/ppt/slideLayouts/slideLayout\(layoutNum).xml"
        }
        target.preservedStore = seeded
    }

    private static func appendPreparedSlides(_ incomingSlides: [Slide], into target: inout Presentation) {
        for slide in incomingSlides {
            if slide.customLayoutPartPath != nil {
                target.slides.append(slide)
                if !target.sections.isEmpty && !target.sections.contains(where: { $0.slideIDs.contains(slide.id) }) {
                    target.sections[target.sections.count - 1].slideIDs.append(slide.id)
                }
            } else {
                target.addSlide(slide)
            }
        }
    }
}

// MARK: - PreservedPackageStore Merging & Part Remapping

extension PreservedPackageMerger {
    private static func makeStandardStore(for presentation: Presentation) -> PreservedPackageStore {
        let lang = presentation.defaultLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultLang = lang.isEmpty ? "en-US" : lang
        var rawParts: [String: Data] = [:]
        var contentTypes: [String: String] = [:]
        var relsByPart: [String: [OPCRelationship]] = [:]

        let themePath = "/ppt/theme/theme1.xml"
        let masterPath = "/ppt/slideMasters/slideMaster1.xml"

        let themeDoc = ThemeAndMasterSerializer.buildThemeDocument(presentation.theme)
        rawParts[themePath] = (try? XMLWriter.serialize(themeDoc)) ?? Data()
        contentTypes[themePath] = OPCContentTypes.theme

        var layoutRelIds: [String] = []
        var masterRels: [OPCRelationship] = []
        for kind in SlideLayoutKind.allCases {
            let layoutPath = "/ppt/slideLayouts/slideLayout\(kind.rawValue).xml"
            let doc = ThemeAndMasterSerializer.buildSlideLayoutDocument(
                kind: kind, slideSize: presentation.slideSize, defaultLanguage: defaultLang
            )
            rawParts[layoutPath] = (try? XMLWriter.serialize(doc)) ?? Data()
            contentTypes[layoutPath] = OPCContentTypes.slideLayout
            relsByPart[layoutPath] = [
                OPCRelationship(
                    id: "rId1",
                    type: OPCRelationshipTypes.slideMaster,
                    target: OPCPackage.relativeTarget(to: masterPath, from: layoutPath)
                )
            ]
            let rId = "rId\(kind.rawValue)"
            layoutRelIds.append(rId)
            masterRels.append(
                OPCRelationship(
                    id: rId,
                    type: OPCRelationshipTypes.slideLayout,
                    target: OPCPackage.relativeTarget(to: layoutPath, from: masterPath)
                )
            )
        }

        masterRels.append(
            OPCRelationship(
                id: "rId12",
                type: OPCRelationshipTypes.theme,
                target: OPCPackage.relativeTarget(to: themePath, from: masterPath)
            )
        )
        let masterDoc = ThemeAndMasterSerializer.buildSlideMasterDocument(
            theme: presentation.theme, slideSize: presentation.slideSize,
            layoutRelIds: layoutRelIds, defaultLanguage: defaultLang
        )
        rawParts[masterPath] = (try? XMLWriter.serialize(masterDoc)) ?? Data()
        contentTypes[masterPath] = OPCContentTypes.slideMaster
        relsByPart[masterPath] = masterRels

        let presRels = [
            PreservedRelationship(
                oldId: "rId1",
                type: OPCRelationshipTypes.slideMaster,
                target: "slideMasters/slideMaster1.xml",
                isExternal: false
            ),
            PreservedRelationship(
                oldId: "rId2",
                type: OPCRelationshipTypes.theme,
                target: "theme/theme1.xml",
                isExternal: false
            )
        ]
        return PreservedPackageStore(
            rawParts: rawParts, contentTypesByPart: contentTypes,
            preservedRelationshipsByPart: relsByPart, presentationRelationships: presRels,
            importedTheme: presentation.theme, importedDefaultLanguage: presentation.defaultLanguage
        )
    }

    private static func mergeStore(
        _ otherStore: PreservedPackageStore,
        into baseStore: inout PreservedPackageStore,
        incomingSlides: inout [Slide]
    ) {
        let gen = baseStore.mergeGeneration
        for (ext, mime) in otherStore.defaultExtensions where baseStore.defaultExtensions[ext] == nil {
            baseStore.defaultExtensions[ext] = mime
        }
        for (guid, palette) in otherStore.customTableStyles where baseStore.customTableStyles[guid] == nil {
            baseStore.customTableStyles[guid] = palette
        }

        var reservedPaths = Set(baseStore.allPreservedPartPaths.map(OPCPackage.normalizePartPath))
        let candidatePaths = otherStore.allPreservedPartPaths
            .map(OPCPackage.normalizePartPath)
            .filter(isMergeablePreservedPart)
            .sorted()

        let pass1 = candidatePaths.filter { !$0.hasPrefix("/ppt/slideMasters/") && !$0.hasPrefix("/ppt/slideLayouts/") }
        let pass2 = candidatePaths.filter { $0.hasPrefix("/ppt/slideMasters/") }
        let pass3 = candidatePaths.filter { $0.hasPrefix("/ppt/slideLayouts/") }

        var partRemap: [String: String] = [:]
        let singletonSupportParts: Set<String> = ["/ppt/presProps.xml", "/ppt/viewProps.xml", "/ppt/tableStyles.xml"]

        for norm in pass1 + pass2 + pass3 {
            if singletonSupportParts.contains(norm), baseStore.hasPart(norm) {
                partRemap[norm] = norm
                continue
            }
            guard let otherBytes = otherStore.partData(norm) else { continue }
            if !baseStore.hasPart(norm) && !reservedPaths.contains(norm) {
                partRemap[norm] = norm
                reservedPaths.insert(norm)
            } else if canReuseIdenticalPart(
                at: norm, otherBytes: otherBytes, otherStore: otherStore, baseStore: baseStore, partRemap: partRemap
            ) {
                partRemap[norm] = norm
            } else {
                let allocated = allocateUniquePartPath(for: norm, generation: gen, reserved: &reservedPaths)
                partRemap[norm] = allocated
            }
        }

        var maxLayoutID = maxSlideLayoutID(in: baseStore)
        copyRemappedParts(
            candidatePaths: candidatePaths, partRemap: partRemap,
            otherStore: otherStore, into: &baseStore, maxLayoutID: &maxLayoutID
        )
        mergePresentationRelationships(from: otherStore, partRemap: partRemap, into: &baseStore, gen: gen)
        remapIncomingSlides(&incomingSlides, otherStore: otherStore, into: &baseStore, partRemap: partRemap, gen: gen)
    }

    private static func copyRemappedParts(
        candidatePaths: [String],
        partRemap: [String: String],
        otherStore: PreservedPackageStore,
        into baseStore: inout PreservedPackageStore,
        maxLayoutID: inout UInt64
    ) {
        for norm in candidatePaths {
            guard let destNorm = partRemap[norm] else { continue }
            if destNorm == norm, baseStore.hasPart(destNorm) { continue }
            guard var bytes = otherStore.partData(norm) else { continue }

            if destNorm.hasPrefix("/ppt/slideMasters/"), destNorm != norm,
               let updated = renumberSlideMasterLayoutIDs(in: bytes, startingAfter: &maxLayoutID) {
                bytes = updated
            }
            baseStore.rawParts[destNorm] = bytes
            let relNoSlash = norm.hasPrefix("/") ? String(norm.dropFirst()) : norm
            if let ct = otherStore.contentTypesByPart[norm] ?? otherStore.contentTypesByPart[relNoSlash] {
                baseStore.contentTypesByPart[destNorm] = ct
            }

            if let oldRels = otherStore.preservedRelationshipsByPart[norm], !oldRels.isEmpty {
                let remappedRels = oldRels.map { rel -> OPCRelationship in
                    guard !rel.isExternal else { return rel }
                    let absOld = OPCPackage.resolveTarget(rel.target, relativeTo: norm)
                    let absNew = partRemap[absOld] ?? absOld
                    return OPCRelationship(
                        id: rel.id,
                        type: rel.type,
                        target: OPCPackage.relativeTarget(to: absNew, from: destNorm),
                        isExternal: false
                    )
                }
                baseStore.preservedRelationshipsByPart[destNorm] = remappedRels
            }
        }
    }

    private static func mergePresentationRelationships(
        from otherStore: PreservedPackageStore,
        partRemap: [String: String],
        into baseStore: inout PreservedPackageStore,
        gen: Int
    ) {
        let presPart = "/ppt/presentation.xml"
        for rel in otherStore.presentationRelationships
        where rel.type == OPCRelationshipTypes.slideMaster && !rel.isExternal {
            let absOld = OPCPackage.resolveTarget(rel.target, relativeTo: presPart)
            let absNew = partRemap[absOld] ?? absOld
            let relTarget = OPCPackage.relativeTarget(to: absNew, from: presPart)
            let alreadyRegistered = baseStore.presentationRelationships.contains {
                !$0.isExternal && OPCPackage.resolveTarget($0.target, relativeTo: presPart) == absNew
            }
            if !alreadyRegistered {
                baseStore.presentationRelationships.append(
                    PreservedRelationship(
                        oldId: "rId_m\(gen)_\(rel.oldId)",
                        type: rel.type,
                        target: relTarget,
                        isExternal: false
                    )
                )
            }
        }

        var fontRelIDRemap: [String: String] = [:]
        for rel in otherStore.presentationRelationships where !rel.isExternal && rel.type.hasSuffix("/font") {
            let absOld = OPCPackage.resolveTarget(rel.target, relativeTo: presPart)
            let absNew = partRemap[absOld] ?? absOld
            if let existing = baseStore.presentationRelationships.first(where: {
                !$0.isExternal && OPCPackage.resolveTarget($0.target, relativeTo: presPart) == absNew
            }) {
                fontRelIDRemap[rel.oldId] = existing.oldId
            } else {
                let mergedOldId = "rId_m\(gen)_\(rel.oldId)"
                baseStore.presentationRelationships.append(
                    PreservedRelationship(
                        oldId: mergedOldId,
                        type: rel.type,
                        target: OPCPackage.relativeTarget(to: absNew, from: presPart),
                        isExternal: false
                    )
                )
                fontRelIDRemap[rel.oldId] = mergedOldId
            }
        }

        if !fontRelIDRemap.isEmpty {
            mergeEmbeddedFontLists(from: otherStore, relRemap: fontRelIDRemap, into: &baseStore)
        }
        mergeSingletonMasterRelationship(
            type: OPCRelationshipTypes.notesMaster, suffix: "/notesMaster",
            from: otherStore, partRemap: partRemap, into: &baseStore, gen: gen
        )
        if baseStore.preservedNotesMasterIdLst == nil {
            baseStore.preservedNotesMasterIdLst = otherStore.preservedNotesMasterIdLst
        }
        mergeSingletonMasterRelationship(
            type: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/handoutMaster",
            suffix: "/handoutMaster",
            from: otherStore, partRemap: partRemap, into: &baseStore, gen: gen
        )
        if baseStore.preservedHandoutMasterIdLst == nil {
            baseStore.preservedHandoutMasterIdLst = otherStore.preservedHandoutMasterIdLst
        }
    }

    private static func mergeSingletonMasterRelationship(
        type: String,
        suffix: String,
        from otherStore: PreservedPackageStore,
        partRemap: [String: String],
        into baseStore: inout PreservedPackageStore,
        gen: Int
    ) {
        let hasExisting = baseStore.presentationRelationships.contains {
            !$0.isExternal && ($0.type == type || $0.type.hasSuffix(suffix))
        }
        guard !hasExisting,
              let incoming = otherStore.presentationRelationships.first(where: {
                  !$0.isExternal && ($0.type == type || $0.type.hasSuffix(suffix))
              }) else {
            return
        }
        let presPart = "/ppt/presentation.xml"
        let absOld = OPCPackage.resolveTarget(incoming.target, relativeTo: presPart)
        let absNew = partRemap[absOld] ?? absOld
        baseStore.presentationRelationships.append(
            PreservedRelationship(
                oldId: "rId_m\(gen)_\(incoming.oldId)",
                type: incoming.type,
                target: OPCPackage.relativeTarget(to: absNew, from: presPart),
                isExternal: false
            )
        )
    }

    private static func mergeEmbeddedFontLists(
        from otherStore: PreservedPackageStore,
        relRemap: [String: String],
        into baseStore: inout PreservedPackageStore
    ) {
        let incomingFonts = otherStore.preservedPresentationNodes
            .filter { $0.localName == "embeddedFontLst" }
            .flatMap { $0.children(localName: "embeddedFont") }
            .map { PackageSerializer.remapRelationshipAttributes(in: $0, using: relRemap) }
        guard !incomingFonts.isEmpty else { return }

        if let existingIdx = baseStore.preservedPresentationNodes.firstIndex(where: {
            $0.localName == "embeddedFontLst"
        }) {
            var fontListNode = baseStore.preservedPresentationNodes[existingIdx]
            for fontEl in incomingFonts {
                let tf = fontEl.firstChild(localName: "font")?.attribute(localName: "typeface")?.lowercased()
                if let tf, !tf.isEmpty,
                   let matchIdx = fontListNode.children.firstIndex(where: { child in
                       guard case .element(let el) = child, el.localName == "embeddedFont" else { return false }
                       return el.firstChild(localName: "font")?.attribute(localName: "typeface")?.lowercased() == tf
                   }),
                   case .element(var existingFont) = fontListNode.children[matchIdx] {
                    for variant in ["regular", "bold", "italic", "boldItalic"]
                    where existingFont.firstChild(localName: variant) == nil {
                        if let vEl = fontEl.firstChild(localName: variant) {
                            existingFont.children.append(.element(vEl))
                        }
                    }
                    fontListNode.children[matchIdx] = .element(existingFont)
                } else {
                    fontListNode.children.append(.element(fontEl))
                }
            }
            baseStore.preservedPresentationNodes[existingIdx] = fontListNode
        } else {
            baseStore.preservedPresentationNodes.append(
                SwiftOfficeCore.XMLElement("p:embeddedFontLst", [], elements: incomingFonts)
            )
        }
    }

    private static func remapIncomingSlides(
        _ incomingSlides: inout [Slide],
        otherStore: PreservedPackageStore,
        into baseStore: inout PreservedPackageStore,
        partRemap: [String: String],
        gen: Int
    ) {
        var effectivePartRemap = partRemap
        for idx in incomingSlides.indices {
            let oldSrc = OPCPackage.normalizePartPath(
                incomingSlides[idx].sourcePartPath ?? "/ppt/slides/slide\(idx + 1).xml"
            )
            let namespaced = "/ppt/slides/__merged_\(gen)_\(idx + 1).xml"
            effectivePartRemap[oldSrc] = namespaced
            let positional = "/ppt/slides/slide\(idx + 1).xml"
            if effectivePartRemap[positional] == nil {
                effectivePartRemap[positional] = namespaced
            }
        }

        for idx in incomingSlides.indices {
            if let oldLayout = incomingSlides[idx].customLayoutPartPath {
                let normLayout = OPCPackage.normalizePartPath(oldLayout)
                incomingSlides[idx].customLayoutPartPath = effectivePartRemap[normLayout] ?? normLayout
            }

            let oldSlideSrc = OPCPackage.normalizePartPath(
                incomingSlides[idx].sourcePartPath ?? "/ppt/slides/slide\(idx + 1).xml"
            )
            let namespacedSrc = "/ppt/slides/__merged_\(gen)_\(idx + 1).xml"

            remapPreservedElementTargets(
                in: &incomingSlides[idx].elements,
                oldSlideSrc: oldSlideSrc,
                namespacedSrc: namespacedSrc,
                partRemap: effectivePartRemap
            )

            let oldExtra = otherStore.slideExtraRelationships[oldSlideSrc]
                ?? (incomingSlides[idx].sourcePartPath.flatMap { otherStore.slideExtraRelationships[$0] })
                ?? []
            if !oldExtra.isEmpty {
                let remappedExtra = oldExtra.map { rel -> PreservedRelationship in
                    guard !rel.isExternal else { return rel }
                    let absOld = OPCPackage.resolveTarget(rel.target, relativeTo: oldSlideSrc)
                    let absNew = effectivePartRemap[absOld] ?? absOld
                    return PreservedRelationship(
                        oldId: rel.oldId,
                        type: rel.type,
                        target: OPCPackage.relativeTarget(to: absNew, from: namespacedSrc),
                        isExternal: false
                    )
                }
                baseStore.slideExtraRelationships[namespacedSrc] = remappedExtra
            }
            incomingSlides[idx].sourcePartPath = namespacedSrc
        }
    }
}

// MARK: - Helpers

extension PreservedPackageMerger {
    private static func isMergeablePreservedPart(_ norm: String) -> Bool {
        let rel = norm.hasPrefix("/") ? String(norm.dropFirst()) : norm
        guard !rel.isEmpty, !rel.hasSuffix(".rels") else { return false }
        if rel.caseInsensitiveCompare("[Content_Types].xml") == .orderedSame { return false }
        if rel == "_rels/.rels" || rel == "ppt/presentation.xml" { return false }
        if rel.hasPrefix("docProps/") || rel.hasPrefix("ppt/printerSettings/") { return false }
        if rel.hasPrefix("ppt/comments/") || rel == "ppt/commentAuthors.xml" { return false }
        if rel.hasPrefix("ppt/slides/") || rel.hasPrefix("ppt/notesSlides/") { return false }
        return true
    }

    private static func canReuseIdenticalPart(
        at norm: String,
        otherBytes: Data,
        otherStore: PreservedPackageStore,
        baseStore: PreservedPackageStore,
        partRemap: [String: String]
    ) -> Bool {
        guard baseStore.partData(norm) == otherBytes else { return false }
        let otherRels = (otherStore.preservedRelationshipsByPart[norm] ?? []).filter { !$0.isExternal }
        let baseRels = (baseStore.preservedRelationshipsByPart[norm] ?? []).filter { !$0.isExternal }
        guard otherRels.count == baseRels.count else { return false }
        let otherTargets = Set(otherRels.map { rel -> String in
            let resolved = OPCPackage.resolveTarget(rel.target, relativeTo: norm)
            return partRemap[resolved] ?? resolved
        })
        let baseTargets = Set(baseRels.map { OPCPackage.resolveTarget($0.target, relativeTo: norm) })
        return otherTargets == baseTargets
    }

    private static func allocateUniquePartPath(
        for norm: String,
        generation: Int,
        reserved: inout Set<String>
    ) -> String {
        let url = URL(fileURLWithPath: norm)
        let dir = url.deletingLastPathComponent().path
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        var attempt = 1
        while true {
            let suffix = attempt == 1 ? "_m\(generation)" : "_m\(generation)_\(attempt)"
            let fileName = ext.isEmpty ? "\(stem)\(suffix)" : "\(stem)\(suffix).\(ext)"
            let candidate = OPCPackage.normalizePartPath("\(dir)/\(fileName)")
            attempt += 1
            if !reserved.contains(candidate) {
                reserved.insert(candidate)
                return candidate
            }
        }
    }

    private static func maxSlideLayoutID(in store: PreservedPackageStore) -> UInt64 {
        var highest: UInt64 = 2_147_483_700
        for path in store.allPreservedPartPaths.map(OPCPackage.normalizePartPath)
        where path.hasPrefix("/ppt/slideMasters/") && path.hasSuffix(".xml") {
            guard let bytes = store.partData(path),
                  let doc = try? XMLTreeParser.parse(bytes, partName: path) else { continue }
            for el in doc.root.firstChild(localName: "sldLayoutIdLst")?.children(localName: "sldLayoutId") ?? [] {
                if let idStr = el[attribute: "id"], let val = UInt64(idStr) {
                    highest = max(highest, val)
                }
            }
        }
        return highest
    }

    private static func renumberSlideMasterLayoutIDs(in bytes: Data, startingAfter maxID: inout UInt64) -> Data? {
        guard var doc = try? XMLTreeParser.parse(bytes, partName: "slideMaster.xml"),
              let listIdx = doc.root.children.firstIndex(where: {
                  if case .element(let el) = $0 { return el.localName == "sldLayoutIdLst" }
                  return false
              }),
              case .element(var listEl) = doc.root.children[listIdx] else {
            return nil
        }
        for cIdx in listEl.children.indices {
            if case .element(var child) = listEl.children[cIdx], child.localName == "sldLayoutId" {
                maxID += 1
                child[attribute: "id"] = String(maxID)
                listEl.children[cIdx] = .element(child)
            }
        }
        doc.root.children[listIdx] = .element(listEl)
        return try? XMLWriter.serialize(doc)
    }

    private static func remapPreservedElementTargets(
        in elements: inout [SlideElement],
        oldSlideSrc: String,
        namespacedSrc: String,
        partRemap: [String: String]
    ) {
        for idx in elements.indices {
            switch elements[idx] {
            case .preserved(var p):
                p.relationships = p.relationships.map { rel in
                    guard !rel.isExternal else { return rel }
                    let absOld: String
                    if rel.target.hasPrefix("/") || rel.target.hasPrefix("ppt/") || rel.target.hasPrefix("customXml/") {
                        absOld = OPCPackage.normalizePartPath(rel.target)
                    } else {
                        absOld = OPCPackage.resolveTarget(rel.target, relativeTo: oldSlideSrc)
                    }
                    let absNew = partRemap[absOld] ?? absOld
                    return PreservedRelationship(
                        oldId: rel.oldId,
                        type: rel.type,
                        target: OPCPackage.relativeTarget(to: absNew, from: namespacedSrc),
                        isExternal: false
                    )
                }
                elements[idx] = .preserved(p)
            case .chart(var c):
                c.preservedChartRelationships = c.preservedChartRelationships.map { rel in
                    guard !rel.isExternal else { return rel }
                    let absOld = OPCPackage.normalizePartPath(rel.target)
                    let absNew = partRemap[absOld] ?? absOld
                    return PreservedRelationship(
                        oldId: rel.oldId, type: rel.type, target: absNew, isExternal: false
                    )
                }
                elements[idx] = .chart(c)
            case .group(var g):
                remapPreservedElementTargets(
                    in: &g.elements, oldSlideSrc: oldSlideSrc, namespacedSrc: namespacedSrc, partRemap: partRemap
                )
                elements[idx] = .group(g)
            default:
                break
            }
        }
    }

    static func maxNumericSlideSuffix(in slides: [Slide]) -> Int {
        var highest = 255
        for slide in slides {
            if let pNum = slide.preservedNumericSlideID {
                highest = max(highest, Int(pNum))
            }
            let raw = slide.id.rawValue
            if let direct = Int(raw) {
                highest = max(highest, direct)
            } else if raw.hasPrefix("slide-"),
                      let parsed = Int(raw.dropFirst(6).prefix(while: \.isNumber)) {
                highest = max(highest, parsed)
            }
        }
        return highest
    }

    private static func remapInternalSlideHyperlinks(on slide: inout Slide, using map: [SlideID: SlideID]) {
        for idx in slide.elements.indices {
            slide.elements[idx] = remapElementHyperlinks(slide.elements[idx], using: map)
        }
        if var notes = slide.notes {
            remapBodyHyperlinks(&notes.body, using: map)
            slide.notes = notes
        }
    }

    private static func remapLink(_ link: SlideHyperlink?, using map: [SlideID: SlideID]) -> SlideHyperlink? {
        guard case .slide(let target, let tip)? = link, let replacement = map[target] else {
            return link
        }
        return .slide(replacement, tooltip: tip)
    }

    private static func remapBodyHyperlinks(_ body: inout TextBody, using map: [SlideID: SlideID]) {
        for pIdx in body.paragraphs.indices {
            for rIdx in body.paragraphs[pIdx].runs.indices {
                let current = body.paragraphs[pIdx].runs[rIdx].hyperlink
                body.paragraphs[pIdx].runs[rIdx].hyperlink = remapLink(current, using: map)
            }
        }
    }

    private static func remapElementHyperlinks(
        _ element: SlideElement,
        using map: [SlideID: SlideID]
    ) -> SlideElement {
        switch element {
        case .textBox(var tb):
            tb.hyperlink = remapLink(tb.hyperlink, using: map)
            remapBodyHyperlinks(&tb.text, using: map)
            return .textBox(tb)
        case .shape(var sh):
            sh.hyperlink = remapLink(sh.hyperlink, using: map)
            if var body = sh.text {
                remapBodyHyperlinks(&body, using: map)
                sh.text = body
            }
            return .shape(sh)
        case .picture(var pic):
            pic.hyperlink = remapLink(pic.hyperlink, using: map)
            return .picture(pic)
        case .table(var tbl):
            for r in tbl.table.rows.indices {
                for c in tbl.table.rows[r].cells.indices {
                    remapBodyHyperlinks(&tbl.table.rows[r].cells[c].text, using: map)
                }
            }
            return .table(tbl)
        case .group(var grp):
            grp.elements = grp.elements.map { remapElementHyperlinks($0, using: map) }
            return .group(grp)
        case .preserved(var pres):
            pres.fallbackElements = pres.fallbackElements.map { remapElementHyperlinks($0, using: map) }
            return .preserved(pres)
        default:
            return element
        }
    }
}
