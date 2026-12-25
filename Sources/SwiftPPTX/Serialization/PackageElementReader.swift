import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

// MARK: - Shape Tree, Media, GraphicFrame, Table, Connector and Group Parsing

extension PackageReader {
    private static func incrementElementCount(in context: inout SlideReadContext) throws(OfficeError) {
        context.elementCount += 1
        if context.elementCount > context.limits.maxElementsPerSlide {
            throw .limitExceeded(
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
    ) throws(OfficeError) -> [PageElement] {
        var elements: [PageElement] = []
        let inherited = context.shapeNamespaces
        context.shapeNamespaces = MarkupCompatibility.collectNamespaces(on: container, inheriting: inherited)
        defer { context.shapeNamespaces = inherited }

        if isTopLevel {
            let roles = container.elementChildren.compactMap(\.textRole)
            context.hasSeveralTitles = roles.count { $0 == .title } > 1
            context.hasSeveralSubtitles = roles.count { $0 == .subtitle } > 1
        }
        for (position, child) in container.elementChildren.enumerated() {
            let properties = child.elementChildren.first?.firstChild(localName: "cNvPr")
            if parseOptionalBool(properties?.attribute(localName: "hidden")) == true, let id = parseShapeID(properties) {
                context.hiddenShapeIDs.insert(id)
            }
            switch child.localName {
            case "nvGrpSpPr", "grpSpPr":
                continue
            case "sp":
                try incrementElementCount(in: &context)
                if let parsed = try parseShape(child, slide: &slide, context: &context, topLevelIndex: isTopLevel ? position : nil) {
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
        topLevelIndex: Int?
    ) throws(OfficeError) -> PageElement? {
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

        let shapeBlipFill: OfficeFillStyle?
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
        let theme = styleEl == nil ? nil : context.formatScheme
        let fill = shapeBlipFill ?? parseFill(in: spPr, styleEl: styleEl, theme: theme)
        let stroke = parseStroke(spPr?.firstChild(localName: "ln"), styleEl: styleEl, theme: theme)
        let shadow = parseShadow(spPr?.firstChild(localName: "effectLst"))
        var textBody = sp.firstChild(localName: "txBody").map { parseTextBody($0, context: &context) }
        if let reference = styleEl?.firstChild(localName: "fontRef") {
            let font = reference.attribute(localName: "idx") == "major" ? "+mj-lt" : nil
            textBody?.shapeStyle = TextStyle(color: DrawingMLColorReader.read(reference), fonts: FontSet(latin: font))
        }

        if let topLevelIndex, let ph = placeholder {
            let isTargetedByTiming = shapeID.map { context.referencedTimingShapeIDs.contains($0) } ?? false
            let folded = foldTopLevelConveniencePlaceholder(
                ph: ph, textBody: textBody, slide: &slide, slideSize: context.slideSize,
                hasExplicitXfrm: hasExplicitXfrm, frame: frame, prstGeomEl: prstGeomEl,
                geometryName: geometryName, parsedCustomGeom: parsedCustomGeom,
                adjustments: adjustments, fill: fill, stroke: stroke, shadow: shadow,
                rotation: rotation, flipH: flipH, flipV: flipV, hyperlink: hyperlink,
                // The property stands for one placeholder only, so with several of them each stays an element.
                keepElement: isTargetedByTiming || shapeID.map { context.hiddenShapeIDs.contains($0) } ?? false
                    || (SlideTextRole(ph) == .title ? context.hasSeveralTitles : context.hasSeveralSubtitles)
            )
            if folded {
                context.foldedShapes[topLevelIndex] = textBody ?? TextBody(paragraphs: [])
                return nil
            }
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
    ) throws(OfficeError) -> OfficeFillStyle? {
        guard let blip = bf.firstChild(localName: "blip"),
              let asset = try resolveImageAsset(from: blip, context: &context) else {
            return nil
        }
        return .picture(
            asset, crop: parseSrcRectCrop(bf.firstChild(localName: "srcRect")), opacityPercent: parseOpacity(of: blip)
        )
    }

    static func parsePlaceholderDescriptor(_ phEl: SwiftOfficeCore.XMLElement?) -> PlaceholderDescriptor? {
        phEl.map { el in
            PlaceholderDescriptor(
                kind: nonEmpty(el.attribute(localName: "type")).map(PlaceholderDescriptor.Kind.init(rawValue:)),
                index: el.attribute(localName: "idx").flatMap(Int.init),
                size: el.attribute(localName: "sz").flatMap(PlaceholderDescriptor.Size.init(rawValue:)),
                orientation: el.attribute(localName: "orient").flatMap(PlaceholderDescriptor.Orientation.init(rawValue:))
            )
        }
    }

    private static func foldTopLevelConveniencePlaceholder(
        ph: PlaceholderDescriptor,
        textBody: TextBody?,
        slide: inout Slide,
        slideSize: OfficeSize,
        hasExplicitXfrm: Bool,
        frame: OfficeFrame,
        prstGeomEl: SwiftOfficeCore.XMLElement?,
        geometryName: String?,
        parsedCustomGeom: CustomGeometry?,
        adjustments: [String: Int],
        fill: OfficeFillStyle,
        stroke: OfficeStrokeStyle?,
        shadow: OfficeShadowStyle?,
        rotation: Double,
        flipH: Bool,
        flipV: Bool,
        hyperlink: OfficeHyperlink?,
        keepElement: Bool
    ) -> Bool {
        let plain = textBody?.plainText ?? ""
        let isUnstyled = fill == .none && stroke == nil && shadow == nil
            && parsedCustomGeom == nil && (prstGeomEl == nil || geometryName == "rect")
            && adjustments.isEmpty && rotation == 0 && !flipH && !flipV
            && hyperlink == nil && isPlainUnstyledBody(textBody)
        let isPureInherited = !hasExplicitXfrm && prstGeomEl == nil && isUnstyled

        let layoutsWithBodyIdx1: Set<SlideLayoutKind> = [.sectionHeader, .titleAndContent, .titleOnly, .blank]
        let isSubtitleSlot = ph.kind == .subtitle
            || (layoutsWithBodyIdx1.contains(slide.layout) && (ph.kind == .body || ph.kind == nil) && ph.index == 1)

        if ph.isTitle {
            let isSyntheticBlank = slide.layout == .blank && hasExplicitXfrm && isUnstyled
                && frame == slide.layout.defaultTitleFrame(for: slideSize)
            if (isPureInherited || isSyntheticBlank) && !keepElement {
                slide.storedTitle = plain
                return true
            }
        } else if isSubtitleSlot {
            let isSyntheticSub = (slide.layout == .titleOnly || slide.layout == .blank || ph.kind == .subtitle)
                && hasExplicitXfrm && isUnstyled
                && frame == slide.layout.defaultContentFrame(for: slideSize)
            if (isPureInherited || isSyntheticSub) && !keepElement {
                slide.storedSubtitle = plain
                return true
            }
        }
        return false
    }

    private static func isPlainUnstyledBody(_ body: TextBody?) -> Bool {
        guard let body else { return true }
        let defaultStyle = TextStyle()
        let defaultParaStyle = ParagraphStyle()
        guard body.listStyle == nil, body.insets == .defaultText, body.verticalAnchor == .top, body.wrapsText,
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

// MARK: - Picture and Audio/Video Media Parsing

extension PackageReader {
    private static func parsePicture(
        _ pic: SwiftOfficeCore.XMLElement,
        context: inout SlideReadContext
    ) throws(OfficeError) -> PageElement {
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

        let maskName = nonEmpty(spPr?.firstChild(localName: "prstGeom")?.attribute(localName: "prst")) ?? "rect"
        let stroke = parseStroke(
            spPr?.firstChild(localName: "ln"), styleEl: styleEl, theme: styleEl == nil ? nil : context.formatScheme
        )
        let shadow = parseShadow(spPr?.firstChild(localName: "effectLst"))

        var picture = Picture(
            asset,
            frame: hasExplicitXfrm ? frame : .zero,
            placement: .stretch,
            crop: crop,
            maskGeometry: PresetGeometry(maskName),
            stroke: stroke,
            shadow: shadow,
            opacityPercent: parseOpacity(of: blip),
            rotation: rotation,
            name: name,
            altText: altText,
            isDecorative: isDecorative,
            hyperlink: hyperlink,
            placeholder: placeholder,
            media: media,
            shapeID: shapeID
        )
        picture.isGrayscale = blip.firstChild(localName: "grayscl") != nil
        return .picture(picture)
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
        let fileName = URL(fileURLWithPath: targetPath).lastPathComponent
        var asset = ImageAsset(
            data: bytes,
            formatHint: imageFormatFromFileName(fileName),
            suggestedFileName: fileName
        )
        do {
            let meta = try asset.metadata(limits: context.limits)
            asset.formatHint = meta.format
        } catch let officeErr {
            if case .limitExceeded = officeErr { throw officeErr }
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

// MARK: - GraphicFrame, Table, Connector, Group and PreservedElement

extension PackageReader {
    private static func parseGraphicFrame(
        _ gf: SwiftOfficeCore.XMLElement,
        context: inout SlideReadContext
    ) throws(OfficeError) -> PageElement {
        let cNvPr = gf.firstChild(localName: "nvGraphicFramePr")?.firstChild(localName: "cNvPr")
        let shapeID = parseShapeID(cNvPr)
        let name = nonEmpty(cNvPr?.attribute(localName: "name"))
        let altText = nonEmpty(cNvPr?.attribute(localName: "descr"))
        let parsedXfrm = parseTransform(gf.firstChild(localName: "xfrm"))
        let (frame, hasExplicitXfrm) = (parsedXfrm.frame, parsedXfrm.hasExplicit)

        let graphicData = gf.firstChild(localName: "graphic")?.firstChild(localName: "graphicData")
        if let tblEl = graphicData?.firstChild(localName: "tbl") {
            let table = parseTable(tblEl, context: &context)
            var element = SlideTableElement(table, frame: frame, name: name, altText: altText, shapeID: shapeID)
            // The rows and columns of a file stay as they are.
            element.table = table
            return .table(element)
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
        var element = makePreservedElement(
            gf, name: name, frame: hasExplicitXfrm ? frame : nil,
            fallbackElements: smartArtFallbacks, shapeID: shapeID, context: &context
        )
        if smartArtFallbacks.isEmpty, let model = SmartArtParts(in: gf, of: context.slidePath, Array(context.relsById.values)),
           let root = try? context.package.xmlPart(model.data, limits: context.limits)?.root {
            element.undrawnText = SmartArtParts.text(root)
        }
        return .preserved(element)
    }

    private static func parseChartGraphicData(
        _ graphicData: SwiftOfficeCore.XMLElement?,
        frame: OfficeFrame,
        name: String?,
        altText: String?,
        shapeID: UInt32?,
        context: inout SlideReadContext
    ) throws(OfficeError) -> PageElement? {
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
        let workbook = context.package.relationships(for: chartPath).first {
            !$0.isExternal && isRelType($0.type, matching: OPCRelationshipTypes.package, suffix: "/package")
        }
        if let workbook, let data = try? context.package.partData(
            OPCPackage.resolveTarget(workbook.target, relativeTo: chartPath), limits: context.limits
        ) {
            workbookLookup = DrawingMLChartWorkbookCodec.makeLookup(workbookData: data, limits: context.limits)
        }
        guard let parsedChart = DrawingMLChartReader.read(
            chartDoc.root, values: workbookLookup, preferReferencedValues: false
        ) else {
            return nil
        }
        var chartElement = ChartElement(parsedChart, frame: frame, name: name, altText: altText, shapeID: shapeID)
        chartElement.source = ChartSource(path: chartPath, package: context.package, chart: parsedChart)
        return .chart(chartElement)
    }

    private static func extractSmartArtFallbacks(
        from gf: SwiftOfficeCore.XMLElement,
        graphicData: SwiftOfficeCore.XMLElement?,
        frame: OfficeFrame,
        hasExplicitXfrm: Bool,
        name: String?,
        altText: String?,
        context: SidebarContextAlias
    ) -> [PageElement] {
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
        parsedElements: [PageElement]
    ) -> OfficeFrame? {
        let xfrm = dspTree.firstChild(localName: "grpSpPr")?.firstChild(localName: "xfrm")
        let chOff = xfrm?.firstChild(localName: "chOff")
        if let chExt = xfrm?.firstChild(localName: "chExt"),
           let cx = chExt.attribute(localName: "cx").flatMap(Int64.init),
           let cy = chExt.attribute(localName: "cy").flatMap(Int64.init), cx > 0, cy > 0 {
            let ox = chOff?.attribute(localName: "x").flatMap(Int64.init) ?? 0
            let oy = chOff?.attribute(localName: "y").flatMap(Int64.init) ?? 0
            return OfficeFrame(x: .emu(ox), y: .emu(oy), width: .emu(cx), height: .emu(cy))
        }
        var (minX, minY, maxX, maxY) = (Int64.max, Int64.max, Int64.min, Int64.min)
        for el in parsedElements {
            if let f = el.frame, f.width > .zero || f.height > .zero {
                minX = min(minX, f.x.emu); minY = min(minY, f.y.emu)
                maxX = max(maxX, f.maxX.emu); maxY = max(maxY, f.maxY.emu)
            }
        }
        guard minX < maxX, minY < maxY else { return nil }
        return OfficeFrame(x: .emu(minX), y: .emu(minY), width: .emu(maxX - minX), height: .emu(maxY - minY))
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

        let rows = tblEl.children(localName: "tr").map { trEl -> SlideTableRow in
            let rowHeight = Length(emu: Int64(trEl.attribute(localName: "h") ?? "365760") ?? 365_760)
            let cells = trEl.children(localName: "tc").compactMap { tcEl -> SlideTableCell? in
                if parseOptionalBool(tcEl.attribute(localName: "hMerge")) == true
                    || parseOptionalBool(tcEl.attribute(localName: "vMerge")) == true {
                    return nil
                }
                return parseTableCell(tcEl, context: &context)
            }
            return SlideTableRow(cells: cells, height: rowHeight)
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
    ) -> SlideTableCell {
        let colSpan = max(1, Int(tcEl.attribute(localName: "gridSpan") ?? "1") ?? 1)
        let rowSpan = max(1, Int(tcEl.attribute(localName: "rowSpan") ?? "1") ?? 1)
        let tcPr = tcEl.firstChild(localName: "tcPr")
        let text = tcEl.firstChild(localName: "txBody").map { parseTextBody($0, context: &context) } ?? TextBody("")

        let marL = tcPr?.attribute(localName: "marL").flatMap(Int64.init).map(Length.init(emu:)) ?? OfficeInsets.defaultText.leading
        let marR = tcPr?.attribute(localName: "marR").flatMap(Int64.init).map(Length.init(emu:)) ?? OfficeInsets.defaultText.trailing
        let marT = tcPr?.attribute(localName: "marT").flatMap(Int64.init).map(Length.init(emu:)) ?? OfficeInsets.defaultText.top
        let marB = tcPr?.attribute(localName: "marB").flatMap(Int64.init).map(Length.init(emu:)) ?? OfficeInsets.defaultText.bottom
        let insets = OfficeInsets(top: marT, leading: marL, bottom: marB, trailing: marR)
        let anchor = tcPr?.attribute(localName: "anchor").flatMap(VerticalTextAnchor.init(rawValue:)) ?? .top

        let cellFill: OfficeFillStyle? = if let tcPr {
            if tcPr.firstChild(localName: "noFill") != nil {
                OfficeFillStyle.none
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

        let borders = SlideTableCellBorders(
            top: parseStroke(tcPr?.firstChild(localName: "lnT"), styleEl: nil),
            leading: parseStroke(tcPr?.firstChild(localName: "lnL"), styleEl: nil),
            bottom: parseStroke(tcPr?.firstChild(localName: "lnB"), styleEl: nil),
            trailing: parseStroke(tcPr?.firstChild(localName: "lnR"), styleEl: nil)
        )
        return SlideTableCell(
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
        let stroke = parseStroke(
            spPr?.firstChild(localName: "ln"), styleEl: styleEl, theme: styleEl == nil ? nil : context.formatScheme
        ) ?? OfficeStrokeStyle()
        return Connector(
            frame: parsedXfrm.frame, geometry: PresetGeometry(preset), stroke: stroke, rotation: parsedXfrm.rotation,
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

        var childCoordFrame: OfficeFrame?
        if let chOff = xfrm?.firstChild(localName: "chOff"),
           let chExt = xfrm?.firstChild(localName: "chExt"),
           let x = chOff.attribute(localName: "x").flatMap(Int64.init),
           let y = chOff.attribute(localName: "y").flatMap(Int64.init),
           let cx = chExt.attribute(localName: "cx").flatMap(Int64.init),
           let cy = chExt.attribute(localName: "cy").flatMap(Int64.init) {
            childCoordFrame = OfficeFrame(x: .emu(x), y: .emu(y), width: .emu(cx), height: .emu(cy))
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
        frame: OfficeFrame?,
        fallbackElements: [PageElement] = [],
        shapeID: UInt32? = nil,
        context: inout SlideReadContext
    ) -> PreservedElement {
        var xml = xml
        for prefix in context.shapeNamespaces.keys.sorted() {
            let key = prefix.isEmpty ? "xmlns" : "xmlns:\(prefix)"
            if xml[attribute: key] == nil { xml[attribute: key] = context.shapeNamespaces[prefix] }
        }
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
        let rels = collectRelationships(in: xml, relsById: context.relsById)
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
