import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

// MARK: - Slide Shape ID Allocator (Preserves Explicit cNvPr[@id] Without Collisions)

struct SlideShapeIDAllocator {
    private var reservedExplicit: Set<Int>
    private var emitted: Set<Int> = [1]
    private var nextCandidate: Int = 2

    init(elements: [SlideElement]) {
        var seen: Set<Int> = [1]
        Self.collectReserved(in: elements, into: &seen)
        self.reservedExplicit = seen
    }

    mutating func allocate(preferred: UInt32? = nil) -> Int {
        if let p = preferred.map(Int.init), p >= 2, !emitted.contains(p) {
            emitted.insert(p)
            return p
        }
        while emitted.contains(nextCandidate) || reservedExplicit.contains(nextCandidate) {
            nextCandidate += 1
        }
        let assigned = nextCandidate
        nextCandidate += 1
        emitted.insert(assigned)
        return assigned
    }

    private static func collectReserved(in elements: [SlideElement], into seen: inout Set<Int>) {
        for element in elements {
            if let sid = element.shapeID.map(Int.init), sid >= 2 {
                seen.insert(sid)
            }
            switch element {
            case .group(let grp):
                collectReserved(in: grp.elements, into: &seen)
            case .preserved(let pres):
                collectPreservedXMLIDs(in: pres.xml, into: &seen)
            default:
                break
            }
        }
    }

    private static func collectPreservedXMLIDs(in xml: SwiftOfficeCore.XMLElement, into seen: inout Set<Int>) {
        if xml.localName == "cNvPr",
           let raw = xml.attribute(localName: "id"),
           let id = Int(raw),
           id >= 2 {
            seen.insert(id)
        }
        for child in xml.elementChildren {
            collectPreservedXMLIDs(in: child, into: &seen)
        }
    }
}

// MARK: - Slide, Notes, Comments, Background & Transition Serialization

extension PackageSerializer {
    mutating func serializeSlide(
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

        let shapeElements = try buildSlideShapeElements(for: slide, slidePartPath: slidePartPath)
        var cSldChildren: [SwiftOfficeCore.XMLElement] = []
        if let background = slide.background {
            cSldChildren.append(try serializeSlideBackground(background, slidePartPath: slidePartPath))
        }
        cSldChildren.append(SwiftOfficeCore.XMLElement("p:spTree", [], elements: shapeElements))

        var cSldAttrs: [(String, String)] = []
        let rawSlideID = slide.id.rawValue
        if !rawSlideID.isEmpty, !rawSlideID.hasPrefix("slide-"), UUID(uuidString: rawSlideID) == nil {
            cSldAttrs.append(("name", rawSlideID))
        }

        var slideChildren: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("p:cSld", cSldAttrs, elements: cSldChildren),
            Self.buildSlideColorMapOverride(for: slide)
        ]

        var usesP14TransitionAttr = false
        if let transition = slide.transition,
           let transitionNode = serializeTransition(transition, usesP14Dur: &usesP14TransitionAttr) {
            slideChildren.append(transitionNode)
        }

        let slideLevelRelRemap = restoreSlideExtraRelationships(for: slide, slidePartPath: slidePartPath)
        Self.appendPreservedSlideNodes(
            from: slide, relRemap: slideLevelRelRemap, into: &slideChildren
        )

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
        if slide.isHidden { slideAttrs.append(("show", "0")) }
        if !slide.showsMasterShapes { slideAttrs.append(("showMasterSp", "0")) }

        let slideDoc = SwiftOfficeCore.XMLDocument(
            root: SwiftOfficeCore.XMLElement("p:sld", slideAttrs, elements: slideChildren)
        )
        try package.setXMLPart(slidePartPath, contentType: OPCContentTypes.slide, document: slideDoc)

        if let notes = slide.notes, let notesPartPath {
            package.addRelationship(
                from: slidePartPath, type: OPCRelationshipTypes.notesSlide,
                target: OPCPackage.relativeTarget(to: notesPartPath, from: slidePartPath)
            )
            try serializeNotesSlide(
                notes, slideNumber: index + 1, slidePartPath: slidePartPath,
                notesPartPath: notesPartPath, notesMasterPartPath: notesMasterPartPath
            )
        }
        if !slide.comments.isEmpty, let commentsPartPath {
            package.addRelationship(
                from: slidePartPath, type: Self.commentsRelType,
                target: OPCPackage.relativeTarget(to: commentsPartPath, from: slidePartPath)
            )
            try serializeCommentsSlide(
                slide.comments, commentsPartPath: commentsPartPath,
                authorIDByKey: authorIDByKey, orderedAuthors: &orderedAuthors
            )
        }
    }

    private mutating func buildSlideShapeElements(
        for slide: Slide,
        slidePartPath: String
    ) throws(OfficeError) -> [SwiftOfficeCore.XMLElement] {
        var shapeElements: [SwiftOfficeCore.XMLElement] = [
            ThemeAndMasterSerializer.rootGroupNonVisualProps(),
            ThemeAndMasterSerializer.rootGroupShapeProps()
        ]
        var idAllocator = SlideShapeIDAllocator(elements: slide.elements)

        if let titleText = slide.title, !Self.hasTitlePlaceholder(in: slide.elements) {
            let phType = (slide.layout == .titleSlide) ? "ctrTitle" : "title"
            shapeElements.append(serializePlaceholderConvenienceShape(
                id: idAllocator.allocate(), name: "Title 1",
                placeholder: PlaceholderDescriptor(type: phType),
                frame: slide.layout.defaultTitleFrame(for: presentation.slideSize),
                plainText: titleText, inheritsLayoutGeometry: slide.layout != .blank,
                suppressBullets: false, slidePartPath: slidePartPath
            ))
        }
        if let subtitleText = slide.subtitle, !Self.hasSubtitlePlaceholder(in: slide.elements) {
            let phType = (slide.layout == .titleSlide) ? "subTitle" : "body"
            shapeElements.append(serializePlaceholderConvenienceShape(
                id: idAllocator.allocate(),
                name: (phType == "subTitle") ? "Subtitle 2" : "Content Placeholder 2",
                placeholder: PlaceholderDescriptor(type: phType, index: 1),
                frame: slide.layout.defaultContentFrame(for: presentation.slideSize),
                plainText: subtitleText,
                inheritsLayoutGeometry: slide.layout != .blank && slide.layout != .titleOnly,
                suppressBullets: phType == "body", slidePartPath: slidePartPath
            ))
        }

        for element in slide.elements {
            let xml = try serializeElement(
                element, idAllocator: &idAllocator,
                slidePartPath: slidePartPath, sourceSlidePartPath: slide.sourcePartPath
            )
            shapeElements.append(xml)
        }
        return shapeElements
    }

    private static func buildSlideColorMapOverride(for slide: Slide) -> SwiftOfficeCore.XMLElement {
        guard var preserved = slide.preservedSlideNodes.first(where: { $0.localName == "clrMapOvr" }) else {
            return SwiftOfficeCore.XMLElement(
                "p:clrMapOvr", [], elements: [SwiftOfficeCore.XMLElement("a:masterClrMapping")]
            )
        }
        preserved.name = "p:clrMapOvr"
        for idx in preserved.children.indices {
            if case .element(var inner) = preserved.children[idx],
               inner.localName == "overrideClrMapping" || inner.localName == "masterClrMapping" {
                inner.name = "a:\(inner.localName)"
                preserved.children[idx] = .element(inner)
            }
        }
        return preserved
    }

    private mutating func restoreSlideExtraRelationships(
        for slide: Slide,
        slidePartPath: String
    ) -> [String: String] {
        var slideLevelRelRemap: [String: String] = [:]
        guard let store = presentation.preservedStore, let srcPath = slide.sourcePartPath else {
            return slideLevelRelRemap
        }
        let normSrc = OPCPackage.normalizePartPath(srcPath)
        let extraRels = store.slideExtraRelationships[normSrc] ?? store.slideExtraRelationships[srcPath] ?? []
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
                let rawAbsTarget = OPCPackage.resolveTarget(rel.target, relativeTo: normSrc)
                guard let absTarget = resolveOutputPartPath(rawAbsTarget) else { continue }
                guard plannedSlidePaths.contains(absTarget) || package.hasPart(absTarget) else {
                    continue
                }
                finalTarget = OPCPackage.relativeTarget(to: absTarget, from: slidePartPath)
            }
            let newId = package.addRelationship(
                from: slidePartPath, type: rel.type, target: finalTarget,
                isExternal: rel.isExternal, preferredId: rel.oldId
            )
            slideLevelRelRemap[rel.oldId] = newId
        }
        return slideLevelRelRemap
    }

    private static func appendPreservedSlideNodes(
        from slide: Slide,
        relRemap: [String: String],
        into slideChildren: inout [SwiftOfficeCore.XMLElement]
    ) {
        guard !slide.preservedSlideNodes.isEmpty else { return }
        let filtered = slide.preservedSlideNodes.filter { node in
            let local = node.localName
            if local == "cSld" || local == "clrMapOvr" { return false }
            if slide.transition != nil && isTransitionPreservedNode(node) { return false }
            return true
        }.map { remapRelationshipAttributes(in: $0, using: relRemap) }

        if slide.transition == nil {
            for node in filtered where isTransitionPreservedNode(node) { slideChildren.append(node) }
        }
        for node in filtered where node.localName == "timing" { slideChildren.append(node) }
        for node in filtered where !isTransitionPreservedNode(node) && node.localName != "timing" && node.localName != "extLst" {
            slideChildren.append(node)
        }
        for node in filtered where node.localName == "extLst" { slideChildren.append(node) }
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
            commentsPartPath, contentType: Self.commentsContentType,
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
            from: notesPartPath, type: OPCRelationshipTypes.notesMaster,
            target: OPCPackage.relativeTarget(to: notesMasterPartPath, from: notesPartPath), preferredId: "rId1"
        )
        package.addRelationship(
            from: notesPartPath, type: OPCRelationshipTypes.slide,
            target: OPCPackage.relativeTarget(to: slidePartPath, from: notesPartPath), preferredId: "rId2"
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

        let notesBodyElement = serializeTextBody(notes.body, tagName: "p:txBody", partPath: notesPartPath)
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

        let slideNumPlaceholder = buildNotesSlideNumberPlaceholder(slideNumber: slideNumber)
        let spTree = SwiftOfficeCore.XMLElement("p:spTree", [], elements: [
            ThemeAndMasterSerializer.rootGroupNonVisualProps(),
            ThemeAndMasterSerializer.rootGroupShapeProps(),
            sldImgPlaceholder, notesTextPlaceholder, slideNumPlaceholder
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
        try package.setXMLPart(
            notesPartPath, contentType: OPCContentTypes.notesSlide,
            document: SwiftOfficeCore.XMLDocument(root: root)
        )
    }

    private func buildNotesSlideNumberPlaceholder(slideNumber: Int) -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement("p:sp", [], elements: [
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
    }

    private mutating func resolveLayoutPartPath(for slide: Slide) throws(OfficeError) -> String {
        if let custom = slide.customLayoutPartPath {
            let norm = OPCPackage.normalizePartPath(custom)
            if package.hasPart(norm) { return norm }
        }
        let standardPath = "ppt/slideLayouts/slideLayout\(slide.layout.rawValue).xml"
        if package.hasPart(standardPath) { return standardPath }

        if let firstLayout = package.partPaths.sorted().first(where: {
            $0.hasPrefix("/ppt/slideLayouts/") && $0.hasSuffix(".xml") && !$0.hasSuffix(".rels")
        }) {
            return firstLayout
        }

        let fallbackDoc = ThemeAndMasterSerializer.buildSlideLayoutDocument(
            kind: slide.layout, slideSize: presentation.slideSize, defaultLanguage: defaultLanguage
        )
        try package.setXMLPart(standardPath, contentType: OPCContentTypes.slideLayout, document: fallbackDoc)

        let activeMasterPath = package.partPaths.sorted().first(where: {
            $0.hasPrefix("/ppt/slideMasters/") && $0.hasSuffix(".xml") && !$0.hasSuffix(".rels")
        }) ?? "ppt/slideMasters/slideMaster1.xml"
        package.addRelationship(
            from: standardPath, type: OPCRelationshipTypes.slideMaster,
            target: OPCPackage.relativeTarget(to: activeMasterPath, from: standardPath), preferredId: "rId1"
        )
        if package.hasPart(activeMasterPath) {
            let normStandard = OPCPackage.normalizePartPath(standardPath)
            let alreadyLinked = package.relationships(for: activeMasterPath).contains {
                !$0.isExternal && OPCPackage.resolveTarget($0.target, relativeTo: activeMasterPath) == normStandard
            }
            if !alreadyLinked {
                package.addRelationship(
                    from: activeMasterPath, type: OPCRelationshipTypes.slideLayout,
                    target: OPCPackage.relativeTarget(to: standardPath, from: activeMasterPath)
                )
            }
        }
        return standardPath
    }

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
                from: slidePartPath, type: OPCRelationshipTypes.image,
                target: OPCPackage.relativeTarget(to: cached.partPath, from: slidePartPath)
            )
            fillElement = SwiftOfficeCore.XMLElement("a:blipFill", [("dpi", "0"), ("rotWithShape", "1")], elements: [
                SwiftOfficeCore.XMLElement("a:blip", [("r:embed", relId)]),
                SwiftOfficeCore.XMLElement("a:stretch", [], elements: [SwiftOfficeCore.XMLElement("a:fillRect")])
            ])
        }
        return SwiftOfficeCore.XMLElement("p:bg", [], elements: [
            SwiftOfficeCore.XMLElement("p:bgPr", [], elements: [
                fillElement, SwiftOfficeCore.XMLElement("a:effectLst")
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

        let speed: String = if transition.durationMilliseconds <= 300 {
            "fast"
        } else if transition.durationMilliseconds <= 750 {
            "med"
        } else {
            "slow"
        }

        func baseAttrs(includeP14Dur: Bool) -> [(String, String)] {
            var attrs: [(String, String)] = [("spd", speed)]
            if includeP14Dur {
                attrs.append(("p14:dur", String(max(0, transition.durationMilliseconds))))
            }
            attrs.append(("advClick", transition.advanceOnClick ? "1" : "0"))
            if let advTm = transition.advanceAfterMilliseconds {
                attrs.append(("advTm", String(max(0, advTm))))
            }
            return attrs
        }

        usesP14Dur = true
        if transition.effect == .morph {
            let optVal = (transition.morphOption ?? .byObject).rawValue
            return SwiftOfficeCore.XMLElement(
                "mc:AlternateContent",
                [("xmlns:mc", OPCNamespaces.markupCompatibility), ("xmlns:p159", OPCNamespaces.p159)],
                elements: [
                    SwiftOfficeCore.XMLElement("mc:Choice", [("Requires", "p159")], elements: [
                        SwiftOfficeCore.XMLElement("p:transition", baseAttrs(includeP14Dur: true), elements: [
                            SwiftOfficeCore.XMLElement("p159:morph", [("option", optVal)])
                        ])
                    ]),
                    SwiftOfficeCore.XMLElement("mc:Fallback", [], elements: [
                        SwiftOfficeCore.XMLElement("p:transition", baseAttrs(includeP14Dur: false), elements: [
                            SwiftOfficeCore.XMLElement("p:fade")
                        ])
                    ])
                ]
            )
        }

        let effectChildren = Self.buildTransitionEffectChildren(for: transition)
        return SwiftOfficeCore.XMLElement("p:transition", baseAttrs(includeP14Dur: true), elements: effectChildren)
    }

    private static func buildTransitionEffectChildren(for transition: Slide.Transition) -> [SwiftOfficeCore.XMLElement] {
        switch transition.effect {
        case .none, .morph:
            return []
        case .fade:
            return [SwiftOfficeCore.XMLElement("p:fade", transition.throughBlack ? [("thruBlk", "1")] : [])]
        case .cut:
            return [SwiftOfficeCore.XMLElement("p:cut", transition.throughBlack ? [("thruBlk", "1")] : [])]
        case .push:
            return [SwiftOfficeCore.XMLElement("p:push", transition.direction.map { [("dir", $0.rawValue)] } ?? [])]
        case .wipe:
            return [SwiftOfficeCore.XMLElement("p:wipe", transition.direction.map { [("dir", $0.rawValue)] } ?? [])]
        case .split:
            var attrs: [(String, String)] = []
            if let orient = transition.orientation { attrs.append(("orient", orient.rawValue)) }
            if let dir = transition.splitDirection { attrs.append(("dir", dir.rawValue)) }
            return [SwiftOfficeCore.XMLElement("p:split", attrs)]
        case .dissolve:
            return [SwiftOfficeCore.XMLElement("p:dissolve")]
        }
    }
}
