import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

// MARK: - Shape Tree, Media, GraphicFrame, Table, Connector & Group Parsing

extension PackageReader {
    private static func incrementElementCount(in context: inout SlideReadContext) throws(OfficeError) {
        context.elementCount += 1
        if context.elementCount > context.limits.maxElementsPerSlide {
            throw .securityLimitExceeded(
                "Slide element count (\(context.elementCount)) exceeds limit of \(context.limits.maxElementsPerSlide)"
            )
        }
    }

    static func parseShapeID(_ cNvPr: SwiftOfficeCore.XMLElement?) -> UInt32? {
        guard let raw = cNvPr?.attribute(localName: "id"),
              let id = UInt32(raw),
              id >= 2 else {
            return nil
        }
        return id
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
        let shapeID = parseShapeID(cNvPr)
        let name = nonEmpty(cNvPr?.attribute(localName: "name"))
        let altText = nonEmpty(cNvPr?.attribute(localName: "descr"))
        let isDecorative = parseIsDecorative(cNvPr)
        let spPr = sp.firstChild(localName: "spPr")
        let parsedXfrm = parseTransform(spPr?.firstChild(localName: "xfrm"))
        let (frame, hasExplicitXfrm, rotation) = (parsedXfrm.frame, parsedXfrm.hasExplicit, parsedXfrm.rotation)
        let (flipH, flipV) = (parsedXfrm.flipH, parsedXfrm.flipV)

        var parsedCustomGeom: CustomGeometry?
        if let custEl = spPr?.firstChild(localName: "custGeom") {
            guard let cg = try? CustomGeometry(xmlElement: custEl) else {
                return .preserved(
                    makePreservedElement(sp, name: name, frame: hasExplicitXfrm ? frame : nil, context: &context)
                )
            }
            parsedCustomGeom = cg
        }

        let shapeBlipFill: FillStyle?
        if let bf = spPr?.firstChild(localName: "blipFill") {
            guard let parsedBF = try parseShapeBlipFill(bf, context: &context) else {
                return .preserved(
                    makePreservedElement(sp, name: name, frame: hasExplicitXfrm ? frame : nil, context: &context)
                )
            }
            shapeBlipFill = parsedBF
        } else {
            shapeBlipFill = nil
        }

        let hyperlink = parseHyperlink(cNvPr?.firstChild(localName: "hlinkClick"), context: &context)
        let placeholder = parsePlaceholderDescriptor(nvSpPr?.firstChild(localName: "nvPr")?.firstChild(localName: "ph"))
        let prstGeomEl = spPr?.firstChild(localName: "prstGeom")
        let geometryName = nonEmpty(prstGeomEl?.attribute(localName: "prst"))
        let adjustments = parseAdjustments(prstGeomEl?.firstChild(localName: "avLst"))
        let styleEl = sp.firstChild(localName: "style")
        let fill = shapeBlipFill ?? parseFill(in: spPr, styleEl: styleEl)
        let stroke = parseStroke(spPr?.firstChild(localName: "ln"), styleEl: styleEl)
        let shadow = parseShadow(spPr?.firstChild(localName: "effectLst"))
        let textBody = sp.firstChild(localName: "txBody").map { parseTextBody($0, context: &context) }

        if isTopLevel, let ph = placeholder {
            let isTargetedByTiming = shapeID.map { context.referencedTimingShapeIDs.contains($0) } ?? false
            let folded = foldTopLevelConveniencePlaceholder(
                ph: ph, textBody: textBody, slide: &slide, slideSize: context.slideSize,
                hasExplicitXfrm: hasExplicitXfrm, frame: frame, prstGeomEl: prstGeomEl,
                geometryName: geometryName, parsedCustomGeom: parsedCustomGeom,
                adjustments: adjustments, fill: fill, stroke: stroke, shadow: shadow,
                rotation: rotation, flipH: flipH, flipV: flipV, hyperlink: hyperlink,
                keepElementForTiming: isTargetedByTiming
            )
            if folded { return nil }
        }

        let isTxBox = parseOptionalBool(nvSpPr?.firstChild(localName: "cNvSpPr")?.attribute(localName: "txBox")) == true
        let isTextBoxCandidate = parsedCustomGeom == nil && (
            (placeholder != nil && prstGeomEl == nil)
            || (isTxBox && (geometryName == nil || geometryName == "rect"))
        )
        if isTextBoxCandidate && shadow == nil && adjustments.isEmpty && !flipH && !flipV && !isDecorative {
            return .textBox(
                TextBox(
                    textBody ?? TextBody(""),
                    frame: hasExplicitXfrm ? frame : .zero,
                    fill: fill, stroke: stroke, rotation: rotation,
                    name: name, altText: altText, hyperlink: hyperlink,
                    placeholder: placeholder, shapeID: shapeID
                )
            )
        }

        return .shape(
            AutoShape(
                PresetGeometry(geometryName ?? "rect"),
                customGeometry: parsedCustomGeom,
                frame: hasExplicitXfrm ? frame : .zero,
                fill: fill, stroke: stroke, shadow: shadow, text: textBody,
                adjustments: adjustments, rotation: rotation,
                isFlippedHorizontally: flipH, isFlippedVertically: flipV,
                name: name, altText: altText, isDecorative: isDecorative,
                hyperlink: hyperlink, placeholder: placeholder, shapeID: shapeID
            )
        )
    }

    private static func parseShapeBlipFill(
        _ bf: SwiftOfficeCore.XMLElement,
        context: inout SlideReadContext
    ) throws(OfficeError) -> FillStyle? {
        guard let blip = bf.firstChild(localName: "blip"),
              let asset = try resolveImageAsset(from: blip, context: &context) else {
            return nil
        }
        return .picture(asset, crop: parseSrcRectCrop(bf.firstChild(localName: "srcRect")))
    }

    private static func parsePlaceholderDescriptor(_ phEl: SwiftOfficeCore.XMLElement?) -> PlaceholderDescriptor? {
        phEl.map { el in
            PlaceholderDescriptor(
                type: nonEmpty(el.attribute(localName: "type")),
                index: el.attribute(localName: "idx").flatMap(Int.init),
                size: nonEmpty(el.attribute(localName: "sz")),
                orientation: nonEmpty(el.attribute(localName: "orient"))
            )
        }
    }

    private static func foldTopLevelConveniencePlaceholder(
        ph: PlaceholderDescriptor,
        textBody: TextBody?,
        slide: inout Slide,
        slideSize: SlideSize,
        hasExplicitXfrm: Bool,
        frame: SlideFrame,
        prstGeomEl: SwiftOfficeCore.XMLElement?,
        geometryName: String?,
        parsedCustomGeom: CustomGeometry?,
        adjustments: [String: Int],
        fill: FillStyle,
        stroke: StrokeStyle?,
        shadow: ShadowStyle?,
        rotation: RotationAngle,
        flipH: Bool,
        flipV: Bool,
        hyperlink: SlideHyperlink?,
        keepElementForTiming: Bool
    ) -> Bool {
        let plain = textBody?.plainText ?? ""
        let isUnstyled = fill == .none && stroke == nil && shadow == nil
            && parsedCustomGeom == nil && (prstGeomEl == nil || geometryName == "rect")
            && adjustments.isEmpty && rotation == .zero && !flipH && !flipV
            && hyperlink == nil && isPlainUnstyledBody(textBody)
        let isPureInherited = !hasExplicitXfrm && prstGeomEl == nil && isUnstyled

        let layoutsWithBodyIdx1: Set<SlideLayoutKind> = [.sectionHeader, .titleAndContent, .titleOnly, .blank]
        let isSubtitleSlot = ph.type == "subTitle"
            || (layoutsWithBodyIdx1.contains(slide.layout) && (ph.type == "body" || ph.type == nil) && ph.index == 1)

        if ph.type == "title" || ph.type == "ctrTitle" {
            let isSyntheticBlank = slide.layout == .blank && hasExplicitXfrm && isUnstyled
                && frame == slide.layout.defaultTitleFrame(for: slideSize)
            if (isPureInherited || isSyntheticBlank) && !keepElementForTiming {
                if slide.title == nil { slide.title = plain }
                return true
            }
            if slide.title == nil, !plain.isEmpty { slide.title = plain }
        } else if isSubtitleSlot {
            let isSyntheticSub = (slide.layout == .titleOnly || slide.layout == .blank || ph.type == "subTitle")
                && hasExplicitXfrm && isUnstyled
                && frame == slide.layout.defaultContentFrame(for: slideSize)
            if (isPureInherited || isSyntheticSub) && !keepElementForTiming {
                if slide.subtitle == nil { slide.subtitle = plain }
                return true
            }
            if slide.subtitle == nil, !plain.isEmpty { slide.subtitle = plain }
        }
        return false
    }

    private static func isPlainUnstyledBody(_ body: TextBody?) -> Bool {
        guard let body else { return true }
        let defaultStyle = TextStyle()
        let defaultParaStyle = ParagraphStyle()
        guard body.insets == .defaultText, body.verticalAnchor == .top, body.wrapsText,
              body.autofit == .none, body.direction == .horizontal, body.columnCount == 1 else {
            return false
        }
        for para in body.paragraphs {
            var normPara = para.style
            if normPara.bullet == .none { normPara.bullet = .inherited }
            if normPara != defaultParaStyle { return false }
            for run in para.runs {
                var normRun = run.style
                normRun.language = nil
                if run.hyperlink != nil || normRun != defaultStyle { return false }
                if case .field = run.content { return false }
            }
        }
        return true
    }
}

// MARK: - Picture & Audio/Video Media Parsing

extension PackageReader {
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

        let shapeID = parseShapeID(cNvPr)
        let name = nonEmpty(cNvPr?.attribute(localName: "name"))
        let altText = nonEmpty(cNvPr?.attribute(localName: "descr"))
        let parsedXfrm = parseTransform(spPr?.firstChild(localName: "xfrm"))
        let (frame, hasExplicitXfrm, rotation) = (parsedXfrm.frame, parsedXfrm.hasExplicit, parsedXfrm.rotation)

        guard let blip = blipFill?.firstChild(localName: "blip"),
              let asset = try resolveImageAsset(from: blip, context: &context) else {
            return .preserved(
                makePreservedElement(pic, name: name, frame: hasExplicitXfrm ? frame : nil, context: &context)
            )
        }

        let isDecorative = parseIsDecorative(cNvPr)
        let hlinkEl = cNvPr?.firstChild(localName: "hlinkClick")
        let isMediaClick = hlinkEl?.attribute(localName: "action")?.lowercased() == "ppaction://media"
        let hyperlink = isMediaClick ? nil : parseHyperlink(hlinkEl, context: &context)
        let media = try parsePictureMedia(nvPr: nvPr, hasMediaClickAction: isMediaClick, context: &context)
        let placeholder = parsePlaceholderDescriptor(nvPr?.firstChild(localName: "ph"))
        let crop = parseSrcRectCrop(blipFill?.firstChild(localName: "srcRect"))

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
                placeholder: placeholder,
                media: media,
                shapeID: shapeID
            )
        )
    }

    private static func parseSrcRectCrop(_ srcRect: SwiftOfficeCore.XMLElement?) -> ImageCrop {
        guard let srcRect else { return .none }
        let l = (Double(srcRect.attribute(localName: "l") ?? "0") ?? 0) / 1_000.0
        let t = (Double(srcRect.attribute(localName: "t") ?? "0") ?? 0) / 1_000.0
        let r = (Double(srcRect.attribute(localName: "r") ?? "0") ?? 0) / 1_000.0
        let b = (Double(srcRect.attribute(localName: "b") ?? "0") ?? 0) / 1_000.0
        return ImageCrop(leadingPercent: l, topPercent: t, trailingPercent: r, bottomPercent: b)
    }

    private static func parsePictureMedia(
        nvPr: SwiftOfficeCore.XMLElement?,
        hasMediaClickAction: Bool,
        context: inout SlideReadContext
    ) throws(OfficeError) -> PictureMedia? {
        guard let nvPr else { return nil }
        let videoEl = nvPr.firstChild(localName: "videoFile") ?? nvPr.firstChild(localName: "quickTimeFile")
        let audioEl = nvPr.firstChild(localName: "audioFile") ?? nvPr.firstChild(localName: "wavAudioFile")
        let p14MediaEl = nvPr.firstChild(localName: "extLst")?
            .children(localName: "ext")
            .compactMap { $0.firstChild(localName: "media") }
            .first

        guard videoEl != nil || audioEl != nil || p14MediaEl != nil else {
            return nil
        }

        var embeddedData: Data?
        var externalTarget: String?
        var fileName: String?
        var contentType: String?
        var inferredKind: MediaKind?

        func inspectMediaElement(_ el: SwiftOfficeCore.XMLElement?, explicitKind: MediaKind?) throws(OfficeError) {
            guard let el else { return }
            if let k = explicitKind, inferredKind == nil { inferredKind = k }
            for attrName in ["embed", "link"] {
                guard let rId = relIdAttribute(attrName, on: el),
                      let rel = context.relsById[rId] else { continue }
                context.consumedRelIds.insert(rId)
                if rel.isExternal {
                    if rel.target.uppercased() != "NULL", !rel.target.isEmpty, externalTarget == nil {
                        externalTarget = rel.target
                    }
                    if inferredKind == nil {
                        inferredKind = inferMediaKind(fromPath: rel.target, relType: rel.type, contentType: nil)
                    }
                } else {
                    let targetPath = OPCPackage.resolveTarget(rel.target, relativeTo: context.slidePath)
                    if embeddedData == nil, context.package.hasPart(targetPath) {
                        embeddedData = try context.package.partData(targetPath, limits: context.limits)
                        fileName = URL(fileURLWithPath: targetPath).lastPathComponent
                        contentType = context.package.overrideContentTypes[targetPath]
                            ?? context.package.defaultContentTypes[URL(fileURLWithPath: targetPath).pathExtension.lowercased()]
                    }
                    if inferredKind == nil {
                        inferredKind = inferMediaKind(fromPath: targetPath, relType: rel.type, contentType: contentType)
                    }
                }
            }
        }

        try inspectMediaElement(p14MediaEl, explicitKind: nil)
        try inspectMediaElement(videoEl, explicitKind: .video)
        try inspectMediaElement(audioEl, explicitKind: .audio)

        let finalKind = inferredKind ?? .video
        guard embeddedData != nil || externalTarget != nil else { return nil }

        return PictureMedia(
            kind: finalKind,
            data: embeddedData,
            externalTarget: embeddedData == nil ? externalTarget : nil,
            suggestedFileName: fileName,
            contentType: contentType,
            hasStandardMediaTag: videoEl != nil || audioEl != nil,
            hasP14MediaExtension: p14MediaEl != nil,
            hasMediaClickAction: hasMediaClickAction
        )
    }

    private static func inferMediaKind(fromPath path: String, relType: String, contentType: String?) -> MediaKind {
        let lowerRel = relType.lowercased()
        if lowerRel.contains("/audio") { return .audio }
        if lowerRel.contains("/video") { return .video }
        if let ct = contentType?.lowercased(), ct.hasPrefix("audio/") { return .audio }
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        let audioExts: Set<String> = ["mp3", "wav", "m4a", "aac", "ogg", "wma", "flac"]
        return audioExts.contains(ext) ? .audio : .video
    }

    static func resolveImageAsset(
        from blip: SwiftOfficeCore.XMLElement,
        context: inout SlideReadContext
    ) throws(OfficeError) -> ImageAsset? {
        guard let embedId = relIdAttribute("embed", on: blip),
              let rel = context.relsById[embedId],
              !rel.isExternal else {
            return nil
        }
        let targetPath = OPCPackage.resolveTarget(rel.target, relativeTo: context.slidePath)
        guard let bytes = try context.package.partData(targetPath, limits: context.limits) else { return nil }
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
        } catch let officeErr {
            if case .securityLimitExceeded = officeErr { throw officeErr }
        }
        return asset
    }

    private static func imageFormatFromFileName(_ fileName: String) -> ImageFormat? {
        switch URL(fileURLWithPath: fileName).pathExtension.lowercased() {
        case "png": return .png
        case "jpg", "jpeg": return .jpeg
        case "gif": return .gif
        case "bmp": return .bmp
        case "tif", "tiff": return .tiff
        case "emf": return .emf
        case "wmf": return .wmf
        case "svg": return .svg
        case "heic": return .heic
        case "webp": return .webp
        default: return nil
        }
    }
}

// MARK: - GraphicFrame, Table, Connector, Group & PreservedElement

extension PackageReader {
    private static func parseGraphicFrame(
        _ gf: SwiftOfficeCore.XMLElement,
        context: inout SlideReadContext
    ) throws(OfficeError) -> SlideElement {
        let cNvPr = gf.firstChild(localName: "nvGraphicFramePr")?.firstChild(localName: "cNvPr")
        let shapeID = parseShapeID(cNvPr)
        let name = nonEmpty(cNvPr?.attribute(localName: "name"))
        let altText = nonEmpty(cNvPr?.attribute(localName: "descr"))
        let parsedXfrm = parseTransform(gf.firstChild(localName: "xfrm"))
        let (frame, hasExplicitXfrm) = (parsedXfrm.frame, parsedXfrm.hasExplicit)

        let graphicData = gf.firstChild(localName: "graphic")?.firstChild(localName: "graphicData")
        if let tblEl = graphicData?.firstChild(localName: "tbl") {
            let table = parseTable(tblEl, context: &context)
            return .table(TableElement(table, frame: frame, name: name, altText: altText, shapeID: shapeID))
        }

        if let chartEl = try parseChartGraphicData(
            graphicData, frame: frame, name: name, altText: altText, shapeID: shapeID, context: &context
        ) {
            return chartEl
        }

        let smartArtFallbacks = extractSmartArtFallbacks(
            from: gf, graphicData: graphicData, frame: frame, hasExplicitXfrm: hasExplicitXfrm,
            name: name, altText: altText, context: context
        )
        return .preserved(
            makePreservedElement(
                gf, name: name, frame: hasExplicitXfrm ? frame : nil,
                fallbackElements: smartArtFallbacks, shapeID: shapeID, context: &context
            )
        )
    }

    private static func parseChartGraphicData(
        _ graphicData: SwiftOfficeCore.XMLElement?,
        frame: SlideFrame,
        name: String?,
        altText: String?,
        shapeID: UInt32?,
        context: inout SlideReadContext
    ) throws(OfficeError) -> SlideElement? {
        guard let chartRefEl = graphicData?.firstChild(localName: "chart"),
              let rId = relIdAttribute("id", on: chartRefEl),
              let rel = context.relsById[rId],
              !rel.isExternal else {
            return nil
        }
        let chartPath = OPCPackage.resolveTarget(rel.target, relativeTo: context.slidePath)
        guard let chartDoc = try context.package.xmlPart(chartPath, limits: context.limits) else {
            return nil
        }
        var workbookLookup: (@Sendable (String) -> [String])?
        var workbookParts: [String] = []
        var extraChartRels: [PreservedRelationship] = []
        for chartRel in context.package.relationships(for: chartPath) {
            if !chartRel.isExternal,
               isRelType(chartRel.type, matching: OPCRelationshipTypes.package, suffix: "/package") {
                let targetPart = OPCPackage.resolveTarget(chartRel.target, relativeTo: chartPath)
                workbookParts.append(targetPart)
                if workbookLookup == nil,
                   let wbData = try? context.package.partData(targetPart, limits: context.limits) {
                    workbookLookup = DrawingMLChartWorkbookCodec.makeLookup(
                        workbookData: wbData, limits: context.limits
                    )
                }
            } else if chartRel.isExternal {
                extraChartRels.append(PreservedRelationship(
                    oldId: chartRel.id, type: chartRel.type, target: chartRel.target, isExternal: true
                ))
            } else {
                let absTarget = OPCPackage.resolveTarget(chartRel.target, relativeTo: chartPath)
                extraChartRels.append(PreservedRelationship(
                    oldId: chartRel.id, type: chartRel.type, target: absTarget, isExternal: false
                ))
            }
        }
        guard let parsedChart = DrawingMLChartReader.read(
            chartDoc.root, values: workbookLookup, preferReferencedValues: false
        ) else {
            return nil
        }
        context.consumedRelIds.insert(rId)
        context.consumedChartParts.insert(chartPath)
        for wbPart in workbookParts { context.consumedChartParts.insert(wbPart) }
        var chartElement = ChartElement(parsedChart, frame: frame, name: name, altText: altText, shapeID: shapeID)
        chartElement.preservedChartRelationships = extraChartRels
        return .chart(chartElement)
    }

    private static func extractSmartArtFallbacks(
        from gf: SwiftOfficeCore.XMLElement,
        graphicData: SwiftOfficeCore.XMLElement?,
        frame: SlideFrame,
        hasExplicitXfrm: Bool,
        name: String?,
        altText: String?,
        context: SidebarContextAlias
    ) -> [SlideElement] {
        guard graphicData?.attribute(localName: "uri")?.contains("/diagram") == true else { return [] }
        let drawingPath = resolveSmartArtDrawingPath(from: gf, graphicData: graphicData, context: context)
        guard let drawingPath,
              let dspDoc = try? context.package.xmlPart(drawingPath, limits: context.limits),
              let dspTree = dspDoc.root.firstChild(localName: "spTree") else {
            return []
        }
        let dspRels = context.package.relationships(for: drawingPath)
        var dspCtx = context
        dspCtx.slidePath = drawingPath
        dspCtx.relsById = Dictionary(dspRels.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        dspCtx.consumedRelIds = []
        var dummySlide = Slide(layout: .blank)
        guard let parsed = try? parseShapeTree(dspTree, slide: &dummySlide, context: &dspCtx, isTopLevel: false),
              !parsed.isEmpty else {
            return []
        }
        let childFrame = resolveSmartArtChildFrame(dspTree: dspTree, parsedElements: parsed)
        return [
            .group(ShapeGroup(
                frame: hasExplicitXfrm ? frame : (childFrame ?? .zero),
                childCoordinateFrame: childFrame, elements: parsed, name: name, altText: altText
            ))
        ]
    }

    private typealias SidebarContextAlias = SlideReadContext

    private static func resolveSmartArtDrawingPath(
        from gf: SwiftOfficeCore.XMLElement,
        graphicData: SwiftOfficeCore.XMLElement?,
        context: SlideReadContext
    ) -> String? {
        if let nvExtLst = gf.firstChild(localName: "nvGraphicFramePr")?
            .firstChild(localName: "nvPr")?.firstChild(localName: "extLst") {
            for ext in nvExtLst.children(localName: "ext") {
                if let dmExt = ext.firstChild(localName: "dataModelExt"),
                   let dspRelId = dmExt.attribute(localName: "relId"),
                   let dspRel = context.relsById[dspRelId], !dspRel.isExternal {
                    return OPCPackage.resolveTarget(dspRel.target, relativeTo: context.slidePath)
                }
            }
        }
        if let relIdsEl = graphicData?.firstChild(localName: "relIds"),
           let dmId = relIdAttribute("dm", on: relIdsEl),
           let dmRel = context.relsById[dmId], !dmRel.isExternal {
            let dataPath = OPCPackage.resolveTarget(dmRel.target, relativeTo: context.slidePath)
            if let dataDoc = try? context.package.xmlPart(dataPath, limits: context.limits),
               let extLst = dataDoc.root.firstChild(localName: "extLst") {
                for ext in extLst.children(localName: "ext") {
                    if let dmExt = ext.firstChild(localName: "dataModelExt"),
                       let dspRelId = dmExt.attribute(localName: "relId"),
                       let dspRel = context.relsById[dspRelId], !dspRel.isExternal {
                        return OPCPackage.resolveTarget(dspRel.target, relativeTo: context.slidePath)
                    }
                }
            }
            let swapped = dataPath.replacingOccurrences(of: "/data", with: "/drawing")
            if swapped != dataPath, context.package.hasPart(swapped) { return swapped }
        }
        return context.relsById.values.first(where: { !$0.isExternal && $0.type.hasSuffix("/diagramDrawing") })
            .map { OPCPackage.resolveTarget($0.target, relativeTo: context.slidePath) }
    }

    private static func resolveSmartArtChildFrame(
        dspTree: SwiftOfficeCore.XMLElement,
        parsedElements: [SlideElement]
    ) -> SlideFrame? {
        let xfrm = dspTree.firstChild(localName: "grpSpPr")?.firstChild(localName: "xfrm")
        let chOff = xfrm?.firstChild(localName: "chOff")
        if let chExt = xfrm?.firstChild(localName: "chExt"),
           let cx = chExt.attribute(localName: "cx").flatMap(Int64.init),
           let cy = chExt.attribute(localName: "cy").flatMap(Int64.init), cx > 0, cy > 0 {
            let ox = chOff?.attribute(localName: "x").flatMap(Int64.init) ?? 0
            let oy = chOff?.attribute(localName: "y").flatMap(Int64.init) ?? 0
            return SlideFrame(x: .emu(ox), y: .emu(oy), width: .emu(cx), height: .emu(cy))
        }
        var (minX, minY, maxX, maxY) = (Int64.max, Int64.max, Int64.min, Int64.min)
        for el in parsedElements {
            if let f = el.frame, f.width > .zero || f.height > .zero {
                minX = min(minX, f.x.emu); minY = min(minY, f.y.emu)
                maxX = max(maxX, f.maxX.emu); maxY = max(maxY, f.maxY.emu)
            }
        }
        guard minX < maxX, minY < maxY else { return nil }
        return SlideFrame(x: .emu(minX), y: .emu(minY), width: .emu(maxX - minX), height: .emu(maxY - minY))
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
            .map { Length(emu: Int64($0.attribute(localName: "w") ?? "0") ?? 0) } ?? []

        let rows = tblEl.children(localName: "tr").map { trEl -> TableRow in
            let rowHeight = Length(emu: Int64(trEl.attribute(localName: "h") ?? "365760") ?? 365_760)
            let cells = trEl.children(localName: "tc").compactMap { tcEl -> TableCell? in
                if parseOptionalBool(tcEl.attribute(localName: "hMerge")) == true
                    || parseOptionalBool(tcEl.attribute(localName: "vMerge")) == true {
                    return nil
                }
                return parseTableCell(tcEl, context: &context)
            }
            return TableRow(cells: cells, height: rowHeight)
        }

        return SlideTable(
            columnWidths: columnWidths, rows: rows,
            hasHeaderRow: hasHeaderRow, hasBandedRows: hasBandedRows, hasBandedColumns: hasBandedColumns,
            styleGUID: styleGUID, headerFill: nil, headerTextColor: nil, bandedRowFill: nil, gridBorder: nil
        )
    }

    private static func parseTableCell(
        _ tcEl: SwiftOfficeCore.XMLElement,
        context: inout SlideReadContext
    ) -> TableCell {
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

        let cellFill: FillStyle? = if let tcPr {
            if tcPr.firstChild(localName: "noFill") != nil {
                FillStyle.none
            } else if let solid = tcPr.firstChild(localName: "solidFill"), let color = DrawingMLColorReader.read(solid) {
                .solid(color)
            } else if let grad = tcPr.firstChild(localName: "gradFill") {
                parseGradientFill(grad)
            } else {
                nil
            }
        } else {
            nil
        }

        let borders = CellBorders(
            top: parseStroke(tcPr?.firstChild(localName: "lnT"), styleEl: nil),
            leading: parseStroke(tcPr?.firstChild(localName: "lnL"), styleEl: nil),
            bottom: parseStroke(tcPr?.firstChild(localName: "lnB"), styleEl: nil),
            trailing: parseStroke(tcPr?.firstChild(localName: "lnR"), styleEl: nil)
        )
        return TableCell(
            text: text, fill: cellFill, borders: borders, insets: insets,
            verticalAnchor: anchor, columnSpan: colSpan, rowSpan: rowSpan
        )
    }

    private static func parseConnector(
        _ cxn: SwiftOfficeCore.XMLElement,
        context: inout SlideReadContext
    ) -> Connector {
        let cNvPr = cxn.firstChild(localName: "nvCxnSpPr")?.firstChild(localName: "cNvPr")
        let shapeID = parseShapeID(cNvPr)
        let name = nonEmpty(cNvPr?.attribute(localName: "name"))
        let spPr = cxn.firstChild(localName: "spPr")
        let styleEl = cxn.firstChild(localName: "style")
        let parsedXfrm = parseTransform(spPr?.firstChild(localName: "xfrm"))
        let prstGeomEl = spPr?.firstChild(localName: "prstGeom")
        let preset = nonEmpty(prstGeomEl?.attribute(localName: "prst")) ?? "line"
        let adjustments = parseAdjustments(prstGeomEl?.firstChild(localName: "avLst"))
        let stroke = parseStroke(spPr?.firstChild(localName: "ln"), styleEl: styleEl) ?? StrokeStyle()
        return Connector(
            frame: parsedXfrm.frame, presetGeometry: preset, stroke: stroke, rotation: parsedXfrm.rotation,
            adjustments: adjustments, isFlippedHorizontally: parsedXfrm.flipH, isFlippedVertically: parsedXfrm.flipV,
            name: name, shapeID: shapeID
        )
    }

    private static func parseGroup(
        _ grp: SwiftOfficeCore.XMLElement,
        slide: inout Slide,
        context: inout SlideReadContext
    ) throws(OfficeError) -> ShapeGroup {
        let cNvPr = grp.firstChild(localName: "nvGrpSpPr")?.firstChild(localName: "cNvPr")
        let shapeID = parseShapeID(cNvPr)
        let name = nonEmpty(cNvPr?.attribute(localName: "name"))
        let altText = nonEmpty(cNvPr?.attribute(localName: "descr"))
        let xfrm = grp.firstChild(localName: "grpSpPr")?.firstChild(localName: "xfrm")
        let parsedXfrm = parseTransform(xfrm)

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
            frame: parsedXfrm.frame, childCoordinateFrame: childCoordFrame, elements: children,
            rotation: parsedXfrm.rotation,
            isFlippedHorizontally: parsedXfrm.flipH, isFlippedVertically: parsedXfrm.flipV,
            name: name, altText: altText, shapeID: shapeID
        )
    }

    private static func makePreservedElement(
        _ xml: SwiftOfficeCore.XMLElement,
        name: String?,
        frame: SlideFrame?,
        fallbackElements: [SlideElement] = [],
        shapeID: UInt32? = nil,
        context: inout SlideReadContext
    ) -> PreservedElement {
        var resolvedName = name
        var resolvedFrame = frame
        var resolvedShapeID = shapeID ?? parseTopLevelCNvPrShapeID(in: xml)
        if xml.localName == "AlternateContent",
           let inner = xml.firstChild(localName: "Choice")?.elementChildren.first
            ?? xml.firstChild(localName: "Fallback")?.elementChildren.first {
            let innerCNvPr = inner.elementChildren.first?.firstChild(localName: "cNvPr")
            if resolvedName == nil { resolvedName = nonEmpty(innerCNvPr?.attribute(localName: "name")) }
            if resolvedShapeID == nil { resolvedShapeID = parseShapeID(innerCNvPr) }
            if resolvedFrame == nil {
                let innerXfrm = inner.firstChild(localName: "spPr")?.firstChild(localName: "xfrm")
                    ?? inner.firstChild(localName: "xfrm")
                let parsedXfrm = parseTransform(innerXfrm)
                if parsedXfrm.hasExplicit { resolvedFrame = parsedXfrm.frame }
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
                if !nonPreserved.isEmpty { resolvedFallbacks = nonPreserved }
            }
        }
        let rels = collectRelationships(in: xml, relsById: context.relsById, consumedIds: &context.consumedRelIds)
        return PreservedElement(
            name: resolvedName, frame: resolvedFrame, xml: xml,
            relationships: rels, fallbackElements: resolvedFallbacks, shapeID: resolvedShapeID
        )
    }

    private static func parseTopLevelCNvPrShapeID(in xml: SwiftOfficeCore.XMLElement) -> UInt32? {
        for child in xml.elementChildren where child.localName.hasPrefix("nv") {
            if let id = parseShapeID(child.firstChild(localName: "cNvPr")) { return id }
        }
        return nil
    }
}
