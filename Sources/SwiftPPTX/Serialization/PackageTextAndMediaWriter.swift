import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

// MARK: - DrawingML Text Serialization

extension PackageSerializer {
    mutating func serializeTextBody(
        _ body: TextBody,
        tagName: String,
        partPath: String
    ) -> SwiftOfficeCore.XMLElement {
        var bodyPrAttrs: [(String, String)] = [
            ("vert", body.direction.rawValue),
            ("lIns", String(body.insets.leading.emu)),
            ("tIns", String(body.insets.top.emu)),
            ("rIns", String(body.insets.trailing.emu)),
            ("bIns", String(body.insets.bottom.emu)),
            ("wrap", body.wrapsText ? "square" : "none")
        ]
        if body.columnCount > 1 {
            bodyPrAttrs.append(("numCol", String(body.columnCount)))
            if body.columnSpacing.emu > 0 {
                bodyPrAttrs.append(("spcCol", String(body.columnSpacing.emu)))
            }
        }
        bodyPrAttrs.append(("rtlCol", "0"))
        bodyPrAttrs.append(("anchor", body.verticalAnchor.rawValue))

        let autofitElement: SwiftOfficeCore.XMLElement = switch body.autofit {
        case .none:
            SwiftOfficeCore.XMLElement("a:noAutofit")
        case .shrinkText(let scalePct, let reductionPct):
            Self.buildNormAutofitElement(scalePct: scalePct, reductionPct: reductionPct)
        case .resizeShapeToFitText:
            SwiftOfficeCore.XMLElement("a:spAutoFit")
        }

        let states = body.autofit != .none || !body.inheritsAutofit
        let sourceParagraphs = body.paragraphs.isEmpty ? [TextParagraph(runs: [])] : body.paragraphs
        let paragraphElements = sourceParagraphs.map { serializeParagraph($0, partPath: partPath) }
        let children: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("a:bodyPr", bodyPrAttrs, elements: states ? [autofitElement] : []),
            body.listStyle ?? SwiftOfficeCore.XMLElement("a:lstStyle")
        ] + paragraphElements

        return SwiftOfficeCore.XMLElement(tagName, [], elements: children)
    }

    private static func buildNormAutofitElement(scalePct: Int, reductionPct: Int) -> SwiftOfficeCore.XMLElement {
        var autofitAttrs: [(String, String)] = []
        let clampedScale = min(max(scalePct, 1), 100)
        let clampedReduction = min(max(reductionPct, 0), 99)
        if clampedScale != 100 { autofitAttrs.append(("fontScale", String(clampedScale * 1_000))) }
        if clampedReduction != 0 { autofitAttrs.append(("lnSpcReduction", String(clampedReduction * 1_000))) }
        return SwiftOfficeCore.XMLElement("a:normAutofit", autofitAttrs)
    }

    mutating func serializeParagraph(
        _ paragraph: TextParagraph,
        partPath: String
    ) -> SwiftOfficeCore.XMLElement {
        var children: [SwiftOfficeCore.XMLElement] = []
        if let pPr = buildParagraphProperties(paragraph.style) {
            children.append(pPr)
        }
        for run in paragraph.runs {
            appendSerializedRun(run, partPath: partPath, into: &children)
        }
        let endStyle = paragraph.endParagraphStyle ?? paragraph.runs.last?.style ?? TextStyle()
        children.append(
            serializeRunProperties(tagName: "a:endParaRPr", style: endStyle, hyperlink: nil, partPath: partPath)
        )
        return SwiftOfficeCore.XMLElement("a:p", [], elements: children)
    }

    private mutating func appendSerializedRun(
        _ run: TextRun,
        partPath: String,
        into children: inout [SwiftOfficeCore.XMLElement]
    ) {
        switch run.content {
        case .text(let rawText):
            let normalized = rawText.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            if normalized.contains("\n") {
                let segments = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                for (segIdx, seg) in segments.enumerated() {
                    if segIdx > 0 {
                        let brPr = serializeRunProperties(tagName: "a:rPr", style: run.style, hyperlink: nil, partPath: partPath)
                        children.append(SwiftOfficeCore.XMLElement("a:br", [], elements: [brPr]))
                    }
                    if !seg.isEmpty {
                        let rPr = serializeRunProperties(tagName: "a:rPr", style: run.style, hyperlink: run.hyperlink, partPath: partPath)
                        children.append(SwiftOfficeCore.XMLElement("a:r", [], elements: [rPr, DrawingMLXML.textElement("a:t", text: seg)]))
                    }
                }
            } else {
                let rPr = serializeRunProperties(tagName: "a:rPr", style: run.style, hyperlink: run.hyperlink, partPath: partPath)
                children.append(SwiftOfficeCore.XMLElement("a:r", [], elements: [rPr, DrawingMLXML.textElement("a:t", text: normalized)]))
            }
        case .lineBreak:
            let brPr = serializeRunProperties(tagName: "a:rPr", style: run.style, hyperlink: nil, partPath: partPath)
            children.append(SwiftOfficeCore.XMLElement("a:br", [], elements: [brPr]))
        case .field(let kind, let fieldId, let displayText):
            let rPr = serializeRunProperties(tagName: "a:rPr", style: run.style, hyperlink: run.hyperlink, partPath: partPath)
            let guid = fieldId.isEmpty ? "{CF27C6D7-9666-7C43-ADF2-B63D97DB3ABE}" : fieldId
            children.append(SwiftOfficeCore.XMLElement(
                "a:fld", [("id", guid), ("type", kind.ooxmlType)],
                elements: [rPr, DrawingMLXML.textElement("a:t", text: displayText)]
            ))
        }
    }

    private func buildParagraphProperties(_ style: ParagraphStyle) -> SwiftOfficeCore.XMLElement? {
        var attrs = Self.buildParagraphIndentAttributes(style)
        if let alignment = style.alignment { attrs.append(("algn", alignment.rawValue)) }
        if let isRightToLeft = style.statedDirection { attrs.append(("rtl", isRightToLeft ? "1" : "0")) }

        var children: [SwiftOfficeCore.XMLElement] = []
        if let lineMult = style.lineSpacingMultiple, lineMult.isFinite, lineMult > 0 {
            let pct = clampedInt(lineMult * 100_000.0, min: 1, max: 13_200_000, fallback: 100_000)
            children.append(SwiftOfficeCore.XMLElement("a:lnSpc", [], elements: [
                SwiftOfficeCore.XMLElement("a:spcPct", [("val", String(pct))])
            ]))
        }
        if let bef = style.spacingBefore, bef.isFinite, bef >= 0 {
            let pts = clampedInt(bef * 100.0, min: 0, max: 158_400)
            children.append(SwiftOfficeCore.XMLElement("a:spcBef", [], elements: [
                SwiftOfficeCore.XMLElement("a:spcPts", [("val", String(pts))])
            ]))
        }
        if let aft = style.spacingAfter, aft.isFinite, aft >= 0 {
            let pts = clampedInt(aft * 100.0, min: 0, max: 158_400)
            children.append(SwiftOfficeCore.XMLElement("a:spcAft", [], elements: [
                SwiftOfficeCore.XMLElement("a:spcPts", [("val", String(pts))])
            ]))
        }
        Self.appendParagraphBulletChildren(for: style.bullet, into: &children)

        guard !attrs.isEmpty || !children.isEmpty else { return nil }
        return SwiftOfficeCore.XMLElement("a:pPr", attrs, elements: children)
    }

    private static func buildParagraphIndentAttributes(_ style: ParagraphStyle) -> [(String, String)] {
        var attrs: [(String, String)] = []
        let clampedLevel = min(max(style.indentLevel, 0), 8)
        switch style.bullet {
        case .character, .numbered:
            let hanging: Int64 = 228_600
            let step: Int64 = 342_900
            attrs.append(("marL", String(hanging + Int64(clampedLevel) * step)))
            attrs.append(("indent", String(-hanging)))
            if clampedLevel > 0 { attrs.append(("lvl", String(clampedLevel))) }
        case .none:
            if clampedLevel > 0 {
                attrs.append(("marL", String(Int64(clampedLevel) * 342_900)))
                attrs.append(("lvl", String(clampedLevel)))
            }
        case .inherited:
            if clampedLevel > 0 { attrs.append(("lvl", String(clampedLevel))) }
        }
        return attrs
    }

    private static func appendParagraphBulletChildren(
        for bullet: BulletStyle,
        into children: inout [SwiftOfficeCore.XMLElement]
    ) {
        switch bullet {
        case .inherited:
            break
        case .none:
            children.append(SwiftOfficeCore.XMLElement("a:buNone"))
        case .character(let ch, let font):
            if let font, !font.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                children.append(SwiftOfficeCore.XMLElement("a:buFont", [("typeface", font)]))
            }
            let scalarChar = ch.isEmpty ? "•" : String(ch.prefix(1))
            children.append(SwiftOfficeCore.XMLElement("a:buChar", [("char", scalarChar)]))
        case .numbered(let scheme, let startAt):
            let cleanScheme = scheme.isEmpty ? "arabicPeriod" : scheme
            var numAttrs: [(String, String)] = [("type", cleanScheme)]
            if startAt > 1 { numAttrs.append(("startAt", String(startAt))) }
            children.append(SwiftOfficeCore.XMLElement("a:buAutoNum", numAttrs))
        }
    }

    private mutating func serializeRunProperties(
        tagName: String,
        style: TextStyle,
        hyperlink: OfficeHyperlink?,
        partPath: String
    ) -> SwiftOfficeCore.XMLElement {
        let attrs = buildRunCharacterAttributes(for: style)
        var children: [SwiftOfficeCore.XMLElement] = []
        if let color = style.color {
            children.append(SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [DrawingMLXML.color(color)]))
        }
        if let highlightColor = style.highlightColor {
            children.append(SwiftOfficeCore.XMLElement("a:highlight", [], elements: [DrawingMLXML.color(highlightColor)]))
        }
        Self.appendRunFontChildren(for: style.fonts, into: &children)
        if let hyperlink, let hlinkElement = serializeHyperlink(hyperlink, from: partPath) {
            children.append(hlinkElement)
        }
        return SwiftOfficeCore.XMLElement(tagName, attrs, elements: children)
    }

    private func buildRunCharacterAttributes(for style: TextStyle) -> [(String, String)] {
        var attrs: [(String, String)] = []
        if style.isKumimoji { attrs.append(("kumimoji", "1")) }
        let trimmedLang = style.language?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        attrs.append(("lang", trimmedLang.isEmpty ? defaultLanguage : trimmedLang))
        if let fontSize = style.fontSize, fontSize.isFinite, fontSize > 0 {
            attrs.append(("sz", String(clampedInt(fontSize * 100.0, min: 100, max: 400_000, fallback: 1_800))))
        }
        Self.appendRunStyleFlags(for: style, into: &attrs)
        attrs.append(("dirty", "0"))
        return attrs
    }

    private static func appendRunStyleFlags(for style: TextStyle, into attrs: inout [(String, String)]) {
        if let isBold = style.isBold { attrs.append(("b", isBold ? "1" : "0")) }
        if let isItalic = style.isItalic { attrs.append(("i", isItalic ? "1" : "0")) }
        if let isUnderlined = style.isUnderlined { attrs.append(("u", isUnderlined ? "sng" : "none")) }
        if let isStrikethrough = style.isStrikethrough { attrs.append(("strike", isStrikethrough ? "sngStrike" : "noStrike")) }
        if let spc = style.characterSpacing, spc.isFinite {
            attrs.append(("spc", String(clampedInt(spc * 100.0, min: -400_000, max: 400_000))))
        }
        if let baseline = style.baselineOffsetPercent, baseline.isFinite, baseline != 0 {
            let baseVal = clampedInt(baseline * 1_000.0, min: -100_000, max: 100_000)
            if baseVal != 0 { attrs.append(("baseline", String(baseVal))) }
        }
    }

    private static func appendRunFontChildren(
        for fonts: FontSet,
        into children: inout [SwiftOfficeCore.XMLElement]
    ) {
        if let latin = fonts.latin?.trimmingCharacters(in: .whitespacesAndNewlines), !latin.isEmpty {
            children.append(SwiftOfficeCore.XMLElement("a:latin", [("typeface", latin)]))
        }
        if let ea = fonts.eastAsian?.trimmingCharacters(in: .whitespacesAndNewlines), !ea.isEmpty {
            children.append(SwiftOfficeCore.XMLElement("a:ea", [("typeface", ea)]))
        }
        if let cs = fonts.complexScript?.trimmingCharacters(in: .whitespacesAndNewlines), !cs.isEmpty {
            children.append(SwiftOfficeCore.XMLElement("a:cs", [("typeface", cs)]))
        }
        if let sym = fonts.symbol?.trimmingCharacters(in: .whitespacesAndNewlines), !sym.isEmpty {
            children.append(SwiftOfficeCore.XMLElement("a:sym", [("typeface", sym)]))
        }
    }
}

// MARK: - Image and Audio/Video Media Deduplication and Common Shape Helpers

extension PackageSerializer {
    private mutating func ensurePreservedMediaHashed() {
        guard !didHashPreservedMedia, !preservedMediaPaths.isEmpty else { return }
        didHashPreservedMedia = true
        for path in preservedMediaPaths where package.hasPart(path) {
            if let bytes = package.partData(path) {
                let sha = SHA256Hasher.hashHex(bytes)
                preservedMediaPathsByHash[sha, default: []].append(path)
            }
        }
        guard let store = presentation.preservedStore else { return }
        let slides = store.originalSlides.values.map { ($0.part.path, $0.part.relationships) }
        for (part, relationships) in slides + store.preservedRelationshipsByPart.map({ ($0.key, $0.value) }) {
            for relationship in relationships where !relationship.isExternal {
                guard let kind = MediaKind(rawValue: Self.relationshipKind(relationship.type)) else { continue }
                let path = OPCPackage.resolveTarget(relationship.target, relativeTo: part)
                preservedMediaKinds[resolveOutputPartPath(path) ?? path] = kind
            }
        }
    }

    mutating func embedImage(_ asset: ImageAsset) throws(OfficeError) -> CachedMedia {
        let inputHash = asset.sha256Hex
        if let existing = mediaByInputHash[inputHash] { return existing }

        let embeddedAsset: ImageAsset
        let metadata: ImageMetadata
        if options.normalizesPictures {
            let normalized = try asset.normalizedForEmbedding(limits: options.limits)
            embeddedAsset = normalized.asset
            metadata = normalized.metadata
        } else {
            metadata = try asset.metadata(limits: options.limits)
            embeddedAsset = asset
        }

        let normalizedHash = (!options.normalizesPictures || embeddedAsset.data == asset.data)
            ? inputHash : embeddedAsset.sha256Hex
        let dedupKey = "\(normalizedHash):\(metadata.format.rawValue)"
        if let deduplicated = mediaPartByNormalizedKey[dedupKey] {
            mediaByInputHash[inputHash] = deduplicated
            return deduplicated
        }

        ensurePreservedMediaHashed()
        if let preservedPath = preservedMediaPathsByHash[normalizedHash]?.first, package.hasPart(preservedPath) {
            let cached = CachedMedia(partPath: preservedPath, metadata: metadata)
            mediaByInputHash[inputHash] = cached
            mediaPartByNormalizedKey[dedupKey] = cached
            return cached
        }

        let ext = metadata.format.fileExtension
        let mediaPartPath = allocateAvailablePartPath(
            directory: "ppt/media", prefix: "image", ext: ext, counter: &nextImageIndex
        )
        package.setBinaryPart(
            mediaPartPath, defaultExtensionType: (ext: ext, mime: metadata.format.mimeType), data: embeddedAsset.data
        )
        let cached = CachedMedia(partPath: mediaPartPath, metadata: metadata)
        mediaByInputHash[inputHash] = cached
        mediaPartByNormalizedKey[dedupKey] = cached
        return cached
    }

    mutating func embedMediaBinary(
        data: Data,
        suggestedFileName: String?,
        contentType: String?,
        kind: MediaKind
    ) -> String {
        // PowerPoint refuses a file in which one part serves as video and as audio.
        let hash = SHA256Hasher.hashHex(data), key = "\(kind.rawValue):\(hash)"
        if let existing = binaryMediaPartByHash[key] { return existing }

        ensurePreservedMediaHashed()
        let (ext, mime) = Self.resolveMediaExtensionAndMime(
            suggestedFileName: suggestedFileName, contentType: contentType, kind: kind
        )
        if let preservedPath = preservedMediaPathsByHash[hash]?.first(where: { preservedMediaKinds[$0, default: kind] == kind }),
           package.hasPart(preservedPath) {
            preservedMediaKinds[preservedPath] = kind
            let pExt = URL(fileURLWithPath: preservedPath).pathExtension.lowercased()
            if !pExt.isEmpty && package.defaultContentTypes[pExt] == nil {
                package.defaultContentTypes[pExt] = Self.mimeTypeForMediaExtension(pExt, fallback: mime)
            }
            binaryMediaPartByHash[key] = preservedPath
            return preservedPath
        }

        let mediaPartPath = allocateAvailablePartPath(
            directory: "ppt/media", prefix: "media", ext: ext, counter: &nextMediaIndex
        )
        package.setBinaryPart(mediaPartPath, defaultExtensionType: (ext: ext, mime: mime), data: data)
        binaryMediaPartByHash[key] = mediaPartPath
        return mediaPartPath
    }

    private static func resolveMediaExtensionAndMime(
        suggestedFileName: String?,
        contentType: String?,
        kind: MediaKind
    ) -> (ext: String, mime: String) {
        let fallbackExt = (kind == .audio) ? "mp3" : "mp4"
        let fallbackMime = (kind == .audio) ? "audio/mpeg" : "video/mp4"
        let fileExt = suggestedFileName
            .map { URL(fileURLWithPath: $0).pathExtension.lowercased() }
            .flatMap { $0.isEmpty ? nil : $0 }

        if let fileExt {
            let cleanMime = contentType?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedMime = (cleanMime?.isEmpty == false)
                ? cleanMime! : mimeTypeForMediaExtension(fileExt, fallback: fallbackMime)
            return (fileExt, resolvedMime)
        }
        if let ct = contentType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !ct.isEmpty {
            let ext = extensionForMediaMimeType(ct, fallback: fallbackExt)
            return (ext, ct)
        }
        return (fallbackExt, fallbackMime)
    }

    private static func mimeTypeForMediaExtension(_ ext: String, fallback: String) -> String {
        switch ext {
        case "mp4", "m4v": return "video/mp4"
        case "mov", "qt": return "video/quicktime"
        case "webm": return "video/webm"
        case "avi": return "video/x-msvideo"
        case "wmv": return "video/x-ms-wmv"
        case "mpg", "mpeg": return "video/mpeg"
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        case "m4a": return "audio/mp4"
        case "aac": return "audio/aac"
        case "ogg", "oga": return "audio/ogg"
        case "wma": return "audio/x-ms-wma"
        case "flac": return "audio/flac"
        default: return fallback
        }
    }

    private static func extensionForMediaMimeType(_ mime: String, fallback: String) -> String {
        switch mime {
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        case "video/webm": return "webm"
        case "video/x-msvideo": return "avi"
        case "video/x-ms-wmv": return "wmv"
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/wav", "audio/x-wav": return "wav"
        case "audio/mp4", "audio/x-m4a": return "m4a"
        case "audio/aac": return "aac"
        case "audio/ogg": return "ogg"
        case "audio/x-ms-wma": return "wma"
        case "audio/flac": return "flac"
        default: return fallback
        }
    }

    func allocateAvailablePartPath(
        directory: String,
        prefix: String,
        ext: String,
        counter: inout Int
    ) -> String {
        while true {
            let candidate = "\(directory)/\(prefix)\(counter).\(ext)"
            counter += 1
            if !package.hasPart(candidate) { return candidate }
        }
    }

    mutating func buildNonVisualDrawingProps(
        id: Int,
        name: String,
        altText: String?,
        isDecorative: Bool,
        hyperlink: OfficeHyperlink?,
        partPath: String,
        mediaClickAction: Bool = false
    ) -> SwiftOfficeCore.XMLElement {
        var attrs: [(String, String)] = [("id", String(id)), ("name", name)]
        if let altText, !altText.isEmpty { attrs.append(("descr", altText)) }

        var children: [SwiftOfficeCore.XMLElement] = []
        if let hyperlink, let hlinkElement = serializeHyperlink(hyperlink, from: partPath) {
            children.append(hlinkElement)
        } else if mediaClickAction {
            children.append(SwiftOfficeCore.XMLElement("a:hlinkClick", [("r:id", ""), ("action", "ppaction://media")]))
        }
        if isDecorative {
            children.append(
                SwiftOfficeCore.XMLElement("a:extLst", [], elements: [
                    SwiftOfficeCore.XMLElement("a:ext", [("uri", "{C183D7F6-B498-43B3-948B-1728B52AA6E4}")], elements: [
                        SwiftOfficeCore.XMLElement("adec:decorative", [("xmlns:adec", OPCNamespaces.adec), ("val", "1")])
                    ])
                ])
            )
        }
        return SwiftOfficeCore.XMLElement("p:cNvPr", attrs, elements: children)
    }

    mutating func serializeHyperlink(
        _ hyperlink: OfficeHyperlink,
        from partPath: String
    ) -> SwiftOfficeCore.XMLElement? {
        func makeClick(rId: String?, action: String?, tooltip: String?) -> SwiftOfficeCore.XMLElement {
            var attrs = [("r:id", rId ?? "")]
            if let action { attrs.append(("action", action)) }
            if let tooltip, !tooltip.isEmpty { attrs.append(("tooltip", tooltip)) }
            return SwiftOfficeCore.XMLElement("a:hlinkClick", attrs)
        }

        switch hyperlink {
        case .url(let urlString, let tooltip):
            guard !urlString.isEmpty else { return nil }
            let rId = package.addRelationship(
                from: partPath, type: OPCRelationshipTypes.hyperlink, target: urlString, isExternal: true
            )
            return makeClick(rId: rId, action: nil, tooltip: tooltip)

        case .slide(let targetSlideID, let tooltip):
            guard let targetIdx = slideIndexByID[targetSlideID] else { return nil }
            let targetPart = slidePaths[targetIdx]
            let rId = package.addRelationship(
                from: partPath, type: OPCRelationshipTypes.slide,
                target: OPCPackage.relativeTarget(to: targetPart, from: partPath)
            )
            return makeClick(rId: rId, action: "ppaction://hlinksldjump", tooltip: tooltip)

        case .nextSlide(let tooltip):
            return makeClick(rId: nil, action: "ppaction://hlinkshowjump?jump=nextslide", tooltip: tooltip)
        case .previousSlide(let tooltip):
            return makeClick(rId: nil, action: "ppaction://hlinkshowjump?jump=previousslide", tooltip: tooltip)
        case .firstSlide(let tooltip):
            return makeClick(rId: nil, action: "ppaction://hlinkshowjump?jump=firstslide", tooltip: tooltip)
        case .lastSlide(let tooltip):
            return makeClick(rId: nil, action: "ppaction://hlinkshowjump?jump=lastslide", tooltip: tooltip)
        }
    }

    func buildTransform2D(
        frame: OfficeFrame,
        rotation: Double,
        flipH: Bool = false,
        flipV: Bool = false
    ) -> SwiftOfficeCore.XMLElement {
        var attrs: [(String, String)] = []
        if RotationAngle.degrees(rotation).units != 0 { attrs.append(("rot", String(RotationAngle.degrees(rotation).units))) }
        if flipH { attrs.append(("flipH", "1")) }
        if flipV { attrs.append(("flipV", "1")) }
        return SwiftOfficeCore.XMLElement("a:xfrm", attrs, elements: [
            SwiftOfficeCore.XMLElement("a:off", [("x", String(frame.x.emu)), ("y", String(frame.y.emu))]),
            SwiftOfficeCore.XMLElement("a:ext", [("cx", String(max(0, frame.width.emu))), ("cy", String(max(0, frame.height.emu)))])
        ])
    }

    func serializePlaceholder(_ ph: PlaceholderDescriptor) -> SwiftOfficeCore.XMLElement {
        var attrs: [(String, String)] = []
        if let kind = ph.kind, !kind.rawValue.isEmpty { attrs.append(("type", kind.rawValue)) }
        if let orientation = ph.orientation { attrs.append(("orient", orientation.rawValue)) }
        if let size = ph.size { attrs.append(("sz", size.rawValue)) }
        if let idx = ph.index { attrs.append(("idx", String(idx))) }
        return SwiftOfficeCore.XMLElement("p:ph", attrs)
    }

    static func isTransitionPreservedNode(_ node: SwiftOfficeCore.XMLElement) -> Bool {
        if node.localName == "transition" { return true }
        if node.localName == "AlternateContent" {
            let c = node.firstChild(localName: "Choice")?.firstChild(localName: "transition") != nil
            let f = node.firstChild(localName: "Fallback")?.firstChild(localName: "transition") != nil
            return c || f
        }
        return false
    }

    static func remapRelationshipAttributes(
        in element: SwiftOfficeCore.XMLElement,
        using map: [String: String]
    ) -> SwiftOfficeCore.XMLElement {
        guard !map.isEmpty else { return element }
        var updated = element
        for idx in updated.attributes.indices {
            let attr = updated.attributes[idx]
            if element.isRelationshipAttribute(attr), let replacement = map[attr.value] {
                updated.attributes[idx].value = replacement
            }
        }
        updated.children = updated.children.map { child in
            switch child {
            case .text(let s): .text(s)
            case .element(let el): .element(remapRelationshipAttributes(in: el, using: map))
            }
        }
        return updated
    }

    static func reassignShapeIDs(
        in element: inout SwiftOfficeCore.XMLElement,
        idAllocator: inout SlideShapeIDAllocator,
        preferredTopID: UInt32?,
        overrideTopName: String?
    ) {
        var didAssignTop = false
        let isAlternate = element.localName == "AlternateContent"
        var alternateIDs: [UInt32: Int] = [:]
        func visit(_ el: inout SwiftOfficeCore.XMLElement) {
            if el.localName == "cNvPr" {
                let existingXMLID = el.attribute(localName: "id").flatMap(UInt32.init)
                let preferred = didAssignTop ? existingXMLID : (preferredTopID ?? existingXMLID)
                let assignedId: Int
                if let existingXMLID, let shared = alternateIDs[existingXMLID] {
                    assignedId = shared
                } else {
                    assignedId = idAllocator.allocate(preferred: preferred)
                    if isAlternate, let existingXMLID {
                        alternateIDs[existingXMLID] = assignedId
                    }
                }
                el[attribute: "id"] = String(assignedId)
                if !didAssignTop {
                    didAssignTop = true
                    if let overrideTopName { el[attribute: "name"] = overrideTopName }
                }
            }
            for idx in el.children.indices {
                if case .element(var child) = el.children[idx] {
                    visit(&child)
                    el.children[idx] = .element(child)
                }
            }
        }
        visit(&element)
    }

    static func applyTopLevelFrame(_ frame: OfficeFrame, to element: inout SwiftOfficeCore.XMLElement) {
        func updateXfrm(_ xfrm: inout SwiftOfficeCore.XMLElement) {
            for idx in xfrm.children.indices {
                if case .element(var child) = xfrm.children[idx] {
                    if child.localName == "off" {
                        child[attribute: "x"] = String(frame.x.emu)
                        child[attribute: "y"] = String(frame.y.emu)
                        xfrm.children[idx] = .element(child)
                    } else if child.localName == "ext" {
                        child[attribute: "cx"] = String(max(0, frame.width.emu))
                        child[attribute: "cy"] = String(max(0, frame.height.emu))
                        xfrm.children[idx] = .element(child)
                    }
                }
            }
        }
        if element.localName == "AlternateContent" {
            element.mapElements { branch in branch.mapElements { applyTopLevelFrame(frame, to: &$0) } }
            return
        }
        for idx in element.children.indices {
            if case .element(var child) = element.children[idx] {
                if child.localName == "xfrm" {
                    updateXfrm(&child)
                    element.children[idx] = .element(child)
                    return
                }
                if child.localName == "spPr" || child.localName == "grpSpPr" {
                    for subIdx in child.children.indices {
                        if case .element(var sub) = child.children[subIdx], sub.localName == "xfrm" {
                            updateXfrm(&sub)
                            child.children[subIdx] = .element(sub)
                            element.children[idx] = .element(child)
                            return
                        }
                    }
                }
            }
        }
    }

    static func isIndexedPartOrRels(_ path: String, directory: String, prefix: String, ext: String) -> Bool {
        indexedPartOwner(path, directory: directory, prefix: prefix, ext: ext) != nil
    }

    static func indexedPartOwner(_ path: String, directory: String, prefix: String, ext: String) -> String? {
        let directPrefix = "\(directory)/\(prefix)"
        if path.hasPrefix(directPrefix), path.hasSuffix(ext) {
            let middle = path.dropFirst(directPrefix.count).dropLast(ext.count)
            if !middle.isEmpty, middle.allSatisfy(\.isNumber) { return path }
        }
        let relsPrefix = "\(directory)/_rels/\(prefix)"
        let relsSuffix = "\(ext).rels"
        if path.hasPrefix(relsPrefix), path.hasSuffix(relsSuffix) {
            let middle = path.dropFirst(relsPrefix.count).dropLast(relsSuffix.count)
            if !middle.isEmpty, middle.allSatisfy(\.isNumber) {
                return "\(directory)/\(prefix)\(middle)\(ext)"
            }
        }
        return nil
    }

    static func extractTrailingNumber(in path: String, directory: String, prefix: String) -> Int? {
        let fullPrefix = "\(directory)\(prefix)"
        guard path.hasPrefix(fullPrefix) else { return nil }
        let remainder = path.dropFirst(fullPrefix.count)
        let digits = remainder.prefix(while: \.isNumber)
        guard !digits.isEmpty else { return nil }
        return Int(digits)
    }
}
