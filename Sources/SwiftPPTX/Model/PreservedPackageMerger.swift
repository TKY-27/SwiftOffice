import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

/// How slides move to a page of another size: as large as possible, and in the middle.
private struct SlideFit {
    let scale: Double
    let dx: Length
    let dy: Length

    /// `nil` when nothing has to move.
    init?(from source: OfficeSize, to target: OfficeSize) {
        guard source != target, source.width > .zero, source.height > .zero, target.width > .zero, target.height > .zero else { return nil }
        scale = min(target.width.points / source.width.points, target.height.points / source.height.points)
        dx = (target.width - source.width * scale) / 2
        dy = (target.height - source.height * scale) / 2
    }

    /// A master or layout with its shapes moved. Slides take the places of their placeholders from there.
    func applied(to data: Data, path: String) -> Data? {
        guard var document = try? XMLTreeParser.parse(data, partName: path) else { return nil }
        document.root.mapElements { common in
            guard common.localName == "cSld" else { return }
            common.mapElements { tree in
                guard tree.localName == "spTree" else { return }
                tree.mapElements { shape in
                    // This one belongs to the tree itself.
                    guard shape.localName != "grpSpPr" else { return }
                    PackageSerializer.updateTopLevelTransform(of: &shape) { child in
                        guard child.localName == "off" || child.localName == "ext" else { return }
                        for (name, shift) in [("x", dx), ("y", dy), ("cx", .zero), ("cy", .zero)] {
                            guard let old = child[attribute: name].flatMap(Int64.init) else { continue }
                            child[attribute: name] = String((Length(emu: old) * scale + shift).emu)
                        }
                    }
                }
            }
        }
        return try? XMLWriter.serialize(document)
    }
}

enum PreservedPackageMerger {
    static func append(_ other: Presentation, into target: inout Presentation) {
        guard !other.slides.isEmpty else { return }

        if target.slides.isEmpty && target.preservedStore == nil && !target.usesCustomLayout {
            target.slideSize = other.slideSize
            target.theme = other.theme
        }
        var incomingSlides = prepareIncomingSlides(from: other, existingSlides: target.slides)
        let fit = SlideFit(from: other.slideSize, to: target.slideSize)
        if let fit { fitSlides(&incomingSlides, fit) }
        var sourceStore = other.preservedStore
        if sourceStore == nil && other.theme != target.theme {
            sourceStore = makeStandardStore(for: other)
            for index in incomingSlides.indices {
                let number = incomingSlides[index].layout.number
                incomingSlides[index].customLayoutPartPath = "/ppt/slideLayouts/slideLayout\(number).xml"
            }
        }
        if let otherStore = sourceStore {
            ensureTargetHasPreservedStore(&target)
            if var baseStore = target.preservedStore {
                baseStore.mergeGeneration += 1
                mergeStore(otherStore, into: &baseStore, incomingSlides: &incomingSlides, fit: fit)
                target.preservedStore = baseStore
            }
        }

        mergeSections(of: other, incomingSlides, into: &target)
        appendPreparedSlides(incomingSlides, into: &target)
    }

    private static func prepareIncomingSlides(
        from other: Presentation,
        existingSlides: [Slide]
    ) -> [Slide] {
        var usedSlideIDs = Set(existingSlides.map(\.id))
        let usedNumbers = Set(existingSlides.compactMap(Presentation.preferredNumericSlideID))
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
                   usedNumbers.contains(pNum) {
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
        if target.slides.isEmpty && !target.usesCustomLayout {
            target.preservedStore = PreservedPackageStore(
                importedTheme: target.theme,
                importedDefaultLanguage: target.defaultLanguage,
                mergeGeneration: 0
            )
            return
        }
        let seeded = makeStandardStore(for: target)
        for sIdx in target.slides.indices where target.slides[sIdx].customLayoutPartPath == nil {
            let layoutNum = target.slides[sIdx].layout.number
            target.slides[sIdx].customLayoutPartPath = "/ppt/slideLayouts/slideLayout\(layoutNum).xml"
        }
        target.preservedStore = seeded
    }

    /// The sections of the added slides follow the others. Every slide is in a section if there are any, as in PowerPoint.
    private static func mergeSections(of other: Presentation, _ incomingSlides: [Slide], into target: inout Presentation) {
        guard !other.sections.isEmpty else { return }
        let newIDs = Dictionary(zip(other.slides, incomingSlides).map { ($0.id, $1.id) }, uniquingKeysWith: { first, _ in first })
        var sections = other.sections
        for index in sections.indices { sections[index].slideIDs = sections[index].slideIDs.compactMap { newIDs[$0] } }
        for (index, slide) in incomingSlides.enumerated() where !sections.contains(where: { $0.slideIDs.contains(slide.id) }) {
            let previous = index > 0 ? incomingSlides[index - 1].id : nil
            let place = sections.firstIndex { section in previous.map(section.slideIDs.contains) ?? true } ?? 0
            let position = previous.flatMap { sections[place].slideIDs.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            sections[place].slideIDs.insert(slide.id, at: position)
        }
        if target.sections.isEmpty, !target.slides.isEmpty {
            target.sections = [Presentation.Section(name: "Default Section", slideIDs: target.slides.map(\.id))]
        }
        target.sections += sections
    }

    private static func appendPreparedSlides(_ incomingSlides: [Slide], into target: inout Presentation) {
        // prepareIncomingSlides already deduplicated the full batch.
        let sectionIDs = Set(target.sections.flatMap(\.slideIDs))
        for slide in incomingSlides {
            target.slides.append(slide.customLayoutPartPath == nil ? target.resolvedSlide(slide) : slide)
            if !target.sections.isEmpty && !sectionIDs.contains(slide.id) {
                target.sections[target.sections.count - 1].slideIDs.append(slide.id)
            }
        }
    }

    private static func fitSlides(_ slides: inout [Slide], _ fit: SlideFit) {
        let scale = fit.scale
        for index in slides.indices {
            for pos in slides[index].elements.indices {
                var element = slides[index].elements[pos]
                guard let frame = element.frame, frame != .zero else { continue }
                switch element {
                case .group(var group) where group.childCoordinateFrame == nil:
                    group.childCoordinateFrame = frame
                    element = .group(group)
                case .table(var table):
                    table.table.columnWidths = table.table.columnWidths.map { $0 * scale }
                    for row in table.table.rows.indices {
                        table.table.rows[row].height = scale * table.table.rows[row].height
                    }
                    element = .table(table)
                default: break
                }
                element.frame = OfficeFrame(x: frame.x * scale + fit.dx, y: frame.y * scale + fit.dy,
                                           width: frame.width * scale, height: frame.height * scale)
                slides[index].elements[pos] = element
            }
        }
    }
}

// MARK: - PreservedPackageStore Merging and Part Remapping

extension PreservedPackageMerger {
    private static func makeStandardStore(for presentation: Presentation) -> PreservedPackageStore {
        let lang = presentation.defaultLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultLang = lang.isEmpty ? "en-US" : lang
        var rawParts: PartDictionary<Data> = [:]
        var contentTypes: PartDictionary<String> = [:]
        var relsByPart: PartDictionary<[OPCRelationship]> = [:]

        let themePath = "/ppt/theme/theme1.xml"
        let masterPath = "/ppt/slideMasters/slideMaster1.xml"

        let themeDoc = ThemeAndMasterSerializer.buildThemeDocument(presentation.theme)
        rawParts[themePath] = (try? XMLWriter.serialize(themeDoc)) ?? Data()
        contentTypes[themePath] = OPCContentTypes.theme

        var layoutRelIds: [String] = []
        var masterRels: [OPCRelationship] = []
        for kind in SlideLayoutKind.allCases {
            let layoutPath = "/ppt/slideLayouts/slideLayout\(kind.number).xml"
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
        incomingSlides: inout [Slide],
        fit: SlideFit?
    ) {
        let gen = baseStore.mergeGeneration
        for (ext, mime) in otherStore.defaultExtensions where baseStore.defaultExtensions[ext] == nil {
            baseStore.defaultExtensions[ext] = mime
        }
        let styleRemap = mergeTableStyles(from: otherStore, into: &baseStore)
        for (guid, palette) in otherStore.customTableStyles {
            baseStore.customTableStyles[styleRemap[guid] ?? guid] = palette
        }

        // Part names that differ only in case are the same name.
        var reservedPaths = Set(baseStore.allPreservedPartPaths.map { OPCPackage.canonicalKey(OPCPackage.normalizePartPath($0)) })
        // Classic comments are held apart from the raw parts until save.
        for slide in baseStore.originalSlides.values {
            if let path = slide.comments?.path { reservedPaths.insert(OPCPackage.canonicalKey(path)) }
        }
        let candidatePaths = otherStore.allPreservedPartPaths
            .map(OPCPackage.normalizePartPath)
            .filter(isMergeablePreservedPart)
            .sorted()

        let pass1 = candidatePaths.filter { !$0.hasPrefix("/ppt/slideMasters/") && !$0.hasPrefix("/ppt/slideLayouts/") }
        let pass2 = candidatePaths.filter { $0.hasPrefix("/ppt/slideMasters/") }
        let pass3 = candidatePaths.filter { $0.hasPrefix("/ppt/slideLayouts/") }

        var partRemap: PartDictionary<String> = [:]
        // Masters and layouts point to each other, so one comparison answers for the whole family.
        var sameParts: Set<String> = []
        func hasSamePart(_ path: String) -> Bool {
            if sameParts.contains(OPCPackage.canonicalKey(path)) { return true }
            guard let parts = baseStore.partsMatching(path, of: otherStore, from: path) else { return false }
            sameParts.formUnion(parts.filter { $0.key == $0.value }.keys)
            return true
        }
        let singletonSupportParts: Set<String> = ["/ppt/presProps.xml", "/ppt/viewProps.xml", "/ppt/tableStyles.xml"]

        for norm in pass1 + pass2 + pass3 {
            if singletonSupportParts.contains(norm), baseStore.hasPart(norm) {
                partRemap[norm] = norm
                continue
            }
            guard otherStore.hasPart(norm) else { continue }
            if reservedPaths.insert(OPCPackage.canonicalKey(norm)).inserted {
                partRemap[norm] = norm
            } else if otherStore.contentTypesByPart[norm] != ModernComments.contentType, hasSamePart(norm) {
                partRemap[norm] = norm
            } else {
                let allocated = allocateUniquePartPath(for: norm, generation: gen, reserved: &reservedPaths)
                partRemap[norm] = allocated
            }
        }

        copyRemappedParts(
            candidatePaths: candidatePaths, partRemap: partRemap,
            otherStore: otherStore, into: &baseStore, fit: fit
        )
        mergePresentationRelationships(from: otherStore, partRemap: partRemap, into: &baseStore, gen: gen)
        ModernComments.mergeAuthors(from: otherStore, into: &baseStore, partRemap: partRemap, generation: gen)
        remapIncomingSlides(&incomingSlides, otherStore: otherStore, into: &baseStore,
                            partRemap: partRemap, styleRemap: styleRemap, gen: gen)
    }

    private static func mergeTableStyles(
        from other: PreservedPackageStore, into base: inout PreservedPackageStore
    ) -> [String: String] {
        let path = "/ppt/tableStyles.xml"
        guard let incoming = other.partData(path), let current = base.partData(path), incoming != current,
              let source = try? XMLTreeParser.parse(incoming, partName: path),
              var destination = try? XMLTreeParser.parse(current, partName: path) else { return [:] }
        var existing: [String: SwiftOfficeCore.XMLElement] = [:]
        for node in destination.root.children(localName: "tblStyle") {
            if let id = node[attribute: "styleId"] { existing[id.uppercased()] = node }
        }
        var remap: [String: String] = [:]
        for var node in source.root.children(localName: "tblStyle") {
            guard let id = node[attribute: "styleId"]?.uppercased(), existing[id] != node else { continue }
            if existing[id] != nil {
                let fresh = "{\(UUID().uuidString)}"
                node[attribute: "styleId"] = fresh
                remap[id] = fresh
            }
            for attr in source.root.attributes where attr.isNamespaceDeclaration && destination.root[attribute: attr.name] != attr.value {
                if node[attribute: attr.name] == nil { node.attributes.append(attr) }
            }
            destination.root.append(node)
        }
        guard let data = try? XMLWriter.serialize(destination) else { return [:] }
        base.rawParts[path] = data
        return remap
    }

    private static func copyRemappedParts(
        candidatePaths: [String],
        partRemap: PartDictionary<String>,
        otherStore: PreservedPackageStore,
        into baseStore: inout PreservedPackageStore,
        fit: SlideFit?
    ) {
        for norm in candidatePaths {
            guard let destNorm = partRemap[norm] else { continue }
            if destNorm == norm, baseStore.hasPart(destNorm) { continue }
            guard let bytes = otherStore.partData(norm) else { continue }
            // The same extension can stand for another type in the other file.
            let type = otherStore.contentType(for: norm)
            let isInherited = type?.hasSuffix(".slideMaster+xml") == true || type?.hasSuffix(".slideLayout+xml") == true
            baseStore.rawParts[destNorm] = isInherited ? fit?.applied(to: bytes, path: norm) ?? bytes : bytes
            if type != baseStore.contentType(for: destNorm) { baseStore.contentTypesByPart[destNorm] = type }
            if otherStore.office2007Charts.contains(OPCPackage.canonicalKey(norm)) {
                baseStore.office2007Charts.insert(OPCPackage.canonicalKey(destNorm))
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
        partRemap: PartDictionary<String>,
        into baseStore: inout PreservedPackageStore,
        gen: Int
    ) {
        let presPart = "/ppt/presentation.xml"
        for rel in otherStore.presentationRelationships
        where rel.type.hasSuffix("/slideMaster") && !rel.isExternal {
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
        partRemap: PartDictionary<String>,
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
        partRemap: PartDictionary<String>,
        styleRemap: [String: String],
        gen: Int
    ) {
        var effectivePartRemap = partRemap
        for idx in incomingSlides.indices {
            let oldSrc = OPCPackage.normalizePartPath(
                incomingSlides[idx].sourcePartPath ?? "/ppt/slides/slide\(idx + 1).xml"
            )
            let namespaced = "/ppt/slides/__merged_\(gen)_\(idx + 1).xml"
            if !incomingSlides[idx].isSourceCopy { effectivePartRemap[oldSrc] = namespaced }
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
                partRemap: effectivePartRemap, styleRemap: styleRemap
            )

            if var original = otherStore.original(for: incomingSlides[idx]) {
                original.isMerged = true
                original.part.remap(to: namespacedSrc, using: effectivePartRemap)
                if let path = original.notes?.path { original.notes?.remap(to: path, using: effectivePartRemap) }
                baseStore.originalSlides[namespacedSrc] = original
            }
            incomingSlides[idx].sourcePartPath = namespacedSrc
            incomingSlides[idx].isSourceCopy = false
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
        if rel.hasPrefix("ppt/slides/") || rel.hasPrefix("ppt/notesSlides/") { return false }
        return true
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
            if reserved.insert(OPCPackage.canonicalKey(candidate)).inserted { return candidate }
        }
    }

    private static func remapPreservedElementTargets(
        in elements: inout [PageElement],
        oldSlideSrc: String,
        namespacedSrc: String,
        partRemap: PartDictionary<String>,
        styleRemap: [String: String]
    ) {
        for idx in elements.indices {
            switch elements[idx] {
            case .table(var table):
                if let old = table.table.styleGUID?.uppercased(), let updated = styleRemap[old] {
                    table.table.styleGUID = updated
                    elements[idx] = .table(table)
                }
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
                if let path = c.source?.path { c.source?.path = partRemap[path] ?? path }
                elements[idx] = .chart(c)
            case .group(var g):
                remapPreservedElementTargets(
                    in: &g.elements, oldSlideSrc: oldSlideSrc, namespacedSrc: namespacedSrc,
                    partRemap: partRemap, styleRemap: styleRemap
                )
                elements[idx] = .group(g)
            default:
                break
            }
        }
    }

    static func maxNumericSlideSuffix(in slides: [Slide]) -> Int {
        slides.compactMap(Presentation.preferredNumericSlideID).max().map(Int.init) ?? 255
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

    private static func remapLink(_ link: OfficeHyperlink?, using map: [SlideID: SlideID]) -> OfficeHyperlink? {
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
        _ element: PageElement,
        using map: [SlideID: SlideID]
    ) -> PageElement {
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

extension PreservedPackageStore.OriginalPart {
    mutating func remap(to destination: String, using paths: PartDictionary<String>) {
        for index in relationships.indices where !relationships[index].isExternal {
            let target = OPCPackage.resolveTarget(relationships[index].target, relativeTo: path)
            relationships[index].target = OPCPackage.relativeTarget(to: paths[target] ?? target, from: destination)
        }
        path = destination
    }
}
