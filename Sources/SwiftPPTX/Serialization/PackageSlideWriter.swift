import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

// MARK: - Shape IDs of a Slide

struct SlideShapeIDAllocator {
    /// The numbers of all shapes, also of those in groups and in objects that are only kept.
    let reservedExplicit: Set<Int>
    /// Those that animations name. A new shape must not get the animation of one that is gone.
    private let animated: Set<Int>
    private var emitted: Set<Int> = [1]
    private var nextCandidate: Int = 2

    init(for slide: Slide) {
        var seen: Set<Int> = [1]
        Self.collectReserved(in: slide.elements, into: &seen)
        reservedExplicit = seen
        animated = Set(slide.animatedShapeIDs.compactMap { Int(exactly: $0) })
    }

    mutating func allocate(preferred: UInt32? = nil) -> Int {
        if let p = preferred.map(Int.init), p >= 2, !emitted.contains(p) {
            emitted.insert(p)
            return p
        }
        while emitted.contains(nextCandidate) || reservedExplicit.contains(nextCandidate) || animated.contains(nextCandidate) {
            nextCandidate += 1
        }
        let assigned = nextCandidate
        nextCandidate += 1
        emitted.insert(assigned)
        return assigned
    }

    private static func collectReserved(in elements: [PageElement], into seen: inout Set<Int>) {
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

// MARK: - Slide, Notes, Comments, Background and Transition Serialization

extension PackageSerializer {
    mutating func serializeSlide(
        _ slide: Slide,
        index: Int,
        slidePartPath: String,
        notesPartPath: String?,
        notesMasterPartPath: String,
        comments: CommentPlan.Target?,
        threadPath: String?
    ) throws(OfficeError) {
        let layoutTargetPath = try resolveLayoutPartPath(for: slide)
        let original = presentation.preservedStore?.original(for: slide)
        reserveSlideRelationships(slide, original: original)
        if let original {
            var targets = ["slideLayout": layoutTargetPath]
            targets["notesSlide"] = notesPartPath
            targets["comments"] = comments?.path
            var obsolete: Set<String> = comments == nil ? ["comments"] : []
            targets[ModernComments.relationshipKind] = threadPath
            // The old target can be the part of a copy by now.
            if notesPartPath == nil { obsolete.insert("notesSlide") }
            let dropped = try restoreRelationships(
                from: original.part, to: slidePartPath, overrides: targets,
                sanitize: Self.preservedExternalIDs(in: original.model.elements), omitting: obsolete
            )
            ensureRelationship(from: slidePartPath, to: layoutTargetPath, type: OPCRelationshipTypes.slideLayout)
            try writeImportedSlide(slide, original: original, path: slidePartPath, sanitize: dropped)
        } else {
            ensureRelationship(from: slidePartPath, to: layoutTargetPath, type: OPCRelationshipTypes.slideLayout)
            try writeNewSlide(slide, slidePartPath: slidePartPath)
        }
        if let notesPartPath {
            ensureRelationship(from: slidePartPath, to: notesPartPath, type: OPCRelationshipTypes.notesSlide)
            if let original, let source = original.notes {
                try writeImportedNotes(
                    slide.notes, original: original.model.notes, source: source, bodyIndex: original.notesBodyIndex,
                    sourceSlide: original.part.path,
                    path: notesPartPath, slidePath: slidePartPath, masterPath: notesMasterPartPath
                )
            } else if let notes = slide.notes {
                try serializeNotesSlide(
                    notes, slideNumber: index + 1, slidePartPath: slidePartPath,
                    notesPartPath: notesPartPath, notesMasterPartPath: notesMasterPartPath
                )
            }
        }
        if let comments {
            ensureRelationship(from: slidePartPath, to: comments.path, type: Self.commentsRelType)
            switch comments {
            case .source(let part):
                package.setBinaryPart(part.path, contentType: Self.commentsContentType, data: part.bytes)
                package.relationshipsByPart[part.path] = part.relationships
            case .generated(let path, let numbers):
                if let original, let part = original.comments, slide.comments == original.model.comments,
                   slide.comments.map(\.source) == original.model.comments.map(\.source) {
                    let xml = try CommentPlan.renumber(part, comments: slide.comments, numbers: numbers, limits: options.limits)
                    try package.setXMLPart(path, contentType: Self.commentsContentType, document: xml)
                    _ = try restoreRelationships(from: part, to: path, overrides: [:])
                } else {
                    try serializeCommentsSlide(slide.comments, commentsPartPath: path, numbers: numbers)
                }
            }
        }
    }

    private mutating func ensureRelationship(from path: String, to target: String, type: String) {
        let kind = Self.relationshipKind(type)
        guard !package.relationships(for: path).contains(where: { !$0.isExternal && Self.relationshipKind($0.type) == kind }) else {
            return
        }
        addContentRelationship(from: path, type: type, target: OPCPackage.relativeTarget(to: target, from: path))
    }

    private mutating func writeNewSlide(_ slide: Slide, slidePartPath: String) throws(OfficeError) {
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
        let source = slide.preservedSlideNodes.first(where: Self.isTransitionPreservedNode)?.withoutLinkedSounds()
        if let transitionNode = transitionXML(for: slide, source: source, usesP14Dur: &usesP14TransitionAttr) {
            slideChildren.append(transitionNode)
        }

        Self.appendPreservedSlideNodes(from: slide, into: &slideChildren)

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

        var root = SwiftOfficeCore.XMLElement("p:sld", slideAttrs, elements: slideChildren)
        root.preserveRootAttributes(slide.preservedRootAttributes)
        let slideDoc = SwiftOfficeCore.XMLDocument(root: root)
        try package.setXMLPart(slidePartPath, contentType: OPCContentTypes.slide, document: slideDoc)
    }

    private mutating func buildSlideShapeElements(
        for slide: Slide,
        slidePartPath: String
    ) throws(OfficeError) -> [SwiftOfficeCore.XMLElement] {
        var shapeElements: [SwiftOfficeCore.XMLElement] = [
            ThemeAndMasterSerializer.rootGroupNonVisualProps(),
            ThemeAndMasterSerializer.rootGroupShapeProps()
        ]
        var idAllocator = SlideShapeIDAllocator(for: slide)

        if slide.elementIndex(of: .title) == nil, let titleText = slide.storedTitle {
            shapeElements.append(placeholder(true, text: titleText, slide: slide, id: idAllocator.allocate(), path: slidePartPath))
        }
        if slide.elementIndex(of: .subtitle) == nil, let subtitleText = slide.storedSubtitle {
            shapeElements.append(placeholder(false, text: subtitleText, slide: slide, id: idAllocator.allocate(), path: slidePartPath))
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

    private static func appendPreservedSlideNodes(
        from slide: Slide,
        into slideChildren: inout [SwiftOfficeCore.XMLElement]
    ) {
        guard !slide.preservedSlideNodes.isEmpty else { return }
        let filtered = slide.preservedSlideNodes.filter { node in
            let local = node.localName
            if local == "cSld" || local == "clrMapOvr" { return false }
            return !isTransitionPreservedNode(node)
        }
        for node in filtered where node.localName == "timing" { slideChildren.append(node) }
        for node in filtered where node.localName != "timing" && node.localName != "extLst" {
            slideChildren.append(node)
        }
        for node in filtered where node.localName == "extLst" { slideChildren.append(node) }
    }

    private mutating func serializeCommentsSlide(
        _ comments: [SlideComment],
        commentsPartPath: String,
        numbers: [SlideComment.Source]
    ) throws(OfficeError) {
        let fallbackDT = options.isReproducible
            ? "1980-01-01T00:00:00.000"
            : "2026-01-01T00:00:00.000"
        var cmElements: [SwiftOfficeCore.XMLElement] = []
        cmElements.reserveCapacity(comments.count)

        for (comment, number) in zip(comments, numbers) {
            let posX = Int((comment.position.x.points * 8.0).rounded())
            let posY = Int((comment.position.y.points * 8.0).rounded())
            let rawDT = (comment.timestamp ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let dt = rawDT.contains("T") ? rawDT : (rawDT.count == 10 ? "\(rawDT)T00:00:00Z" : fallbackDT)
            cmElements.append(
                SwiftOfficeCore.XMLElement(
                    "p:cm",
                    [("authorId", String(number.authorID)), ("dt", dt), ("idx", String(number.index))],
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

    mutating func serializeNotesSlide(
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
        if let custom = slide.customLayoutPartPath,
           presentation.preservedStore?.original(for: slide).map({ $0.model.layout == slide.layout }) ?? true {
            let norm = OPCPackage.normalizePartPath(custom)
            if package.hasPart(norm) { return norm }
        }
        if let path = generatedLayouts[slide.layout] { return path }
        if let existing = package.matchingLayout(for: slide.layout, limits: options.limits) { return existing }
        let targetLayoutPath = unusedPartPath("ppt/slideLayouts/slideLayout", startingAt: slide.layout.number)

        let fallbackDoc = ThemeAndMasterSerializer.buildSlideLayoutDocument(
            kind: slide.layout, slideSize: presentation.slideSize, defaultLanguage: defaultLanguage
        )
        try package.setXMLPart(targetLayoutPath, contentType: OPCContentTypes.slideLayout, document: fallbackDoc)

        guard let activeMasterPath = package.firstSlideMasterPath else { throw .missingPart("Slide master") }
        package.addRelationship(
            from: targetLayoutPath, type: OPCRelationshipTypes.slideMaster,
            target: OPCPackage.relativeTarget(to: activeMasterPath, from: targetLayoutPath), preferredId: "rId1"
        )
        try registerLayoutOnSlideMaster(layoutPath: targetLayoutPath, masterPath: activeMasterPath)
        generatedLayouts[slide.layout] = targetLayoutPath
        return targetLayoutPath
    }

    private mutating func registerLayoutOnSlideMaster(
        layoutPath: String,
        masterPath: String
    ) throws(OfficeError) {
        let normLayout = OPCPackage.normalizePartPath(layoutPath)
        let layoutRelId: String
        if let existingRel = package.relationships(for: masterPath).first(where: {
            !$0.isExternal && OPCPackage.resolveTarget($0.target, relativeTo: masterPath) == normLayout
        }) {
            layoutRelId = existingRel.id
        } else {
            layoutRelId = package.addRelationship(
                from: masterPath, type: OPCRelationshipTypes.slideLayout,
                target: OPCPackage.relativeTarget(to: layoutPath, from: masterPath)
            )
        }

        guard var masterDoc = try package.xmlPart(masterPath, limits: options.limits) else { return }
        // IDs are finalized across all masters after the last layout has been added.
        let newEntry = SwiftOfficeCore.XMLElement("p:sldLayoutId", [("r:id", layoutRelId)])
        if let idx = masterDoc.root.children.firstIndex(where: {
            if case .element(let el) = $0 { return el.localName == "sldLayoutIdLst" }
            return false
        }), case .element(var listEl) = masterDoc.root.children[idx] {
            let hasRel = listEl.children(localName: "sldLayoutId").contains {
                PackageReader.relIdAttribute("id", on: $0) == layoutRelId
            }
            if !hasRel {
                listEl.append(newEntry)
                masterDoc.root.children[idx] = .element(listEl)
                try package.setXMLPart(masterPath, contentType: OPCContentTypes.slideMaster, document: masterDoc)
            }
        } else {
            let listEl = SwiftOfficeCore.XMLElement("p:sldLayoutIdLst", [], elements: [newEntry])
            let insertAfterIdx = masterDoc.root.children.lastIndex(where: {
                if case .element(let el) = $0 { return el.localName == "cSld" || el.localName == "clrMap" }
                return false
            }).map { $0 + 1 } ?? masterDoc.root.children.endIndex
            masterDoc.root.children.insert(.element(listEl), at: insertAfterIdx)
            try package.setXMLPart(masterPath, contentType: OPCContentTypes.slideMaster, document: masterDoc)
        }
    }

    mutating func serializeSlideBackground(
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
        case .rectangularGradient(let stops, let centerX, let centerY):
            fillElement = DrawingMLXML.radialGradientFill(stops: stops, path: "rect", centerX: centerX, centerY: centerY)
        case .picture(let asset, let opacity):
            fillElement = try serializeFill(.picture(asset, opacityPercent: opacity), partPath: slidePartPath)
        }
        return SwiftOfficeCore.XMLElement("p:bg", [], elements: [
            SwiftOfficeCore.XMLElement("p:bgPr", [], elements: [
                fillElement, SwiftOfficeCore.XMLElement("a:effectLst")
            ])
        ])
    }

    /// The transition as `source` has it, as long as it is the same. One that has changed keeps the sound and the extensions.
    func transitionXML(
        for slide: Slide, source: SwiftOfficeCore.XMLElement?, usesP14Dur: inout Bool
    ) -> SwiftOfficeCore.XMLElement? {
        if let source, PackageReader.transition(in: source) == slide.transition {
            usesP14Dur = true
            return source
        }
        guard let transition = slide.transition, var xml = serializeTransition(transition, usesP14Dur: &usesP14Dur) else { return nil }
        xml.appendToTransitions(source?.keptTransitionParts() ?? [])
        return xml
    }

    func serializeTransition(
        _ transition: Slide.Transition,
        usesP14Dur: inout Bool
    ) -> SwiftOfficeCore.XMLElement? {
        if transition.effect == .none && transition.advancesOnClick && transition.advanceAfterMilliseconds == nil {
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
            attrs.append(("advClick", transition.advancesOnClick ? "1" : "0"))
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
            return [SwiftOfficeCore.XMLElement("p:fade", transition.goesThroughBlack ? [("thruBlk", "1")] : [])]
        case .cut:
            return [SwiftOfficeCore.XMLElement("p:cut", transition.goesThroughBlack ? [("thruBlk", "1")] : [])]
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

extension PackageSerializer {
    // PowerPoint shares a single unsigned ID space across the presentation and every master's layouts.
    // `kept` are the IDs that the masters have in the presentation part of the source, which stays as it is.
    mutating func masterEntries(_ relIDs: [String], keeping kept: [String]) throws(OfficeError) -> [SwiftOfficeCore.XMLElement] {
        let presentationPath = "/ppt/presentation.xml"
        let relationships = Dictionary(package.relationships(for: presentationPath).map { ($0.id, $0) },
                                       uniquingKeysWith: { first, _ in first })
        var seenMasters = Set<String>()
        var used = Set(kept.compactMap { UInt32($0) })
        var next: UInt32 = 2_147_483_648
        func allocate(_ preferred: String? = nil) -> String {
            if let preferred, let id = UInt32(preferred), id >= 2_147_483_648, used.insert(id).inserted {
                return preferred
            }
            while !used.insert(next).inserted { next += 1 }
            return String(next)
        }
        var entries: [SwiftOfficeCore.XMLElement] = []
        for (index, relID) in relIDs.enumerated() {
            guard let rel = relationships[relID], !rel.isExternal, rel.type.hasSuffix("/slideMaster") else { continue }
            let path = OPCPackage.resolveTarget(rel.target, relativeTo: presentationPath)
            guard seenMasters.insert(OPCPackage.canonicalKey(path)).inserted else { continue }
            let id = index < kept.count ? kept[index] : allocate()
            entries.append(SwiftOfficeCore.XMLElement("p:sldMasterId", [("id", id), ("r:id", relID)]))
            guard var doc = try package.xmlPart(path, limits: options.limits),
                  let index = doc.root.children.firstIndex(where: {
                      if case .element(let node) = $0 { return node.localName == "sldLayoutIdLst" }
                      return false
                  }), case .element(var list) = doc.root.children[index] else { continue }
            var changed = false
            for pos in list.children.indices {
                guard case .element(var item) = list.children[pos], item.localName == "sldLayoutId" else { continue }
                let old = item[attribute: "id"]
                let id = allocate(old)
                if old != id {
                    item[attribute: "id"] = id
                    list.children[pos] = .element(item)
                    changed = true
                }
            }
            if changed {
                doc.root.children[index] = .element(list)
                try package.setXMLPart(path, contentType: OPCContentTypes.slideMaster, document: doc)
            }
        }
        return entries
    }
}

extension OPCPackage {
    var firstSlideMasterPath: String? {
        let path = "/ppt/presentation.xml"
        return relationships(for: path).first { !$0.isExternal && $0.type.hasSuffix("/slideMaster") }
            .map { Self.resolveTarget($0.target, relativeTo: path) }
    }

    func matchingLayout(for kind: SlideLayoutKind, limits: SecurityLimits) -> String? {
        func matches(_ path: String) -> Bool {
            guard let root = try? xmlPart(path, limits: limits)?.root else { return false }
            return root.localName == "sldLayout" && root.attribute(localName: "type") == kind.ooxmlType
        }
        let preferred = "/ppt/slideLayouts/slideLayout\(kind.number).xml"
        if matches(preferred) { return preferred }
        return partPaths.sorted().first {
            $0 != preferred && $0.hasPrefix("/ppt/slideLayouts/") && $0.hasSuffix(".xml") && matches($0)
        }
    }
}

private extension SwiftOfficeCore.XMLElement {
    mutating func appendToTransitions(_ nodes: [SwiftOfficeCore.XMLElement]) {
        if localName == "transition" {
            children += nodes.map { .element($0) }
        } else {
            mapElements { $0.appendToTransitions(nodes) }
        }
    }

    /// The sound and the extensions, with the namespaces that the elements around them declare.
    func keptTransitionParts() -> [SwiftOfficeCore.XMLElement] {
        let parts = localName == "transition"
            ? elementChildren.filter { ["sndAc", "extLst"].contains($0.localName) }
            : elementChildren.first { $0.localName == "transition" || $0.firstChild(localName: "transition") != nil }?
                .keptTransitionParts() ?? []
        let scope = attributes.filter { $0.isNamespaceDeclaration || $0.hasLocalName("Ignorable") }
        return parts.map { part in
            var part = part
            part.preserveRootAttributes(scope)
            return part
        }
    }

    /// Without sounds in another part: a slide of another file does not have that part.
    func withoutLinkedSounds() -> SwiftOfficeCore.XMLElement {
        var copy = self
        copy.children.removeAll {
            if case .element(let node) = $0 { node.localName == "sndAc" && !node.relationshipIDs.isEmpty } else { false }
        }
        copy.mapElements { $0 = $0.withoutLinkedSounds() }
        return copy
    }
}
