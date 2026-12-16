import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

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

        let paragraphs = txBodyEl.children(localName: "p").map { parseParagraph($0, context: &context) }
        return TextBody(
            paragraphs: paragraphs, insets: insets, verticalAnchor: anchor,
            wrapsText: wraps, autofit: autofit, direction: direction,
            columnCount: colCount, columnSpacing: colSpacing
        )
    }

    private static func parseParagraph(
        _ pEl: SwiftOfficeCore.XMLElement,
        context: inout SlideReadContext
    ) -> TextParagraph {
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
                  let ch = buChar.attribute(localName: "char"), !ch.isEmpty {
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
                let kind: TextFieldKind = switch fldType {
                case "slidenum": .slideNumber
                case "ftr": .footer
                case "hdr": .header
                default: .date(format: fldType)
                }
                let (style, hlink) = parseRunProperties(child.firstChild(localName: "rPr"), context: &context)
                let display = child.firstChild(localName: "t")?.textContent ?? ""
                runs.append(TextRun(content: .field(kind, id: id, displayText: display), style: style, hyperlink: hlink))
            case "endParaRPr":
                let (style, _) = parseRunProperties(child, context: &context)
                if style != TextStyle() { endParaStyle = style }
            default:
                break
            }
        }

        let paraStyle = ParagraphStyle(
            alignment: alignment, indentLevel: indentLevel, bullet: bullet,
            lineSpacingMultiple: lineSpacing, spaceBeforePoints: spaceBefore,
            spaceAfterPoints: spaceAfter, isRightToLeft: isRTL
        )
        return TextParagraph(runs: runs, style: paraStyle, endParagraphStyle: endParaStyle)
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
            fontSize: fontSize, isBold: isBold, isItalic: isItalic,
            isUnderlined: isUnderlined, isStrikethrough: isStrikethrough,
            color: color, highlight: highlight, fonts: fonts, language: language,
            characterSpacingPoints: charSpacing, baselineOffsetPercent: baseline, isKumimoji: isKumimoji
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

        if action == "ppaction://media" { return nil }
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
            if id.rawValue.lowercased() == lower { return id }
        }
        return nil
    }

    struct ParsedTransform {
        var frame: SlideFrame
        var hasExplicit: Bool
        var rotation: RotationAngle
        var flipH: Bool
        var flipV: Bool
    }

    static func parseTransform(_ xfrm: SwiftOfficeCore.XMLElement?) -> ParsedTransform {
        guard let xfrm else {
            return ParsedTransform(frame: .zero, hasExplicit: false, rotation: .zero, flipH: false, flipV: false)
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
            return ParsedTransform(frame: .zero, hasExplicit: false, rotation: rot, flipH: flipH, flipV: flipV)
        }
        return ParsedTransform(
            frame: SlideFrame(x: .emu(x), y: .emu(y), width: .emu(cx), height: .emu(cy)),
            hasExplicit: true,
            rotation: rot,
            flipH: flipH,
            flipV: flipV
        )
    }

    static func parseAdjustments(_ avLst: SwiftOfficeCore.XMLElement?) -> [String: Int] {
        guard let avLst else { return [:] }
        var result: [String: Int] = [:]
        for gd in avLst.children(localName: "gd") {
            guard let name = nonEmpty(gd.attribute(localName: "name")),
                  let fmla = gd.attribute(localName: "fmla") else { continue }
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
            if spPr.firstChild(localName: "noFill") != nil { return .none }
            if let solid = spPr.firstChild(localName: "solidFill"),
               let color = DrawingMLColorReader.read(solid) {
                return .solid(color)
            }
            if let grad = spPr.firstChild(localName: "gradFill") {
                return parseGradientFill(grad)
            }
        }
        if let fillRef = styleEl?.firstChild(localName: "fillRef"),
           fillRef.attribute(localName: "idx") != "0",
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
            let (cx, cy) = parseRadialFillCenter(pathEl.firstChild(localName: "fillToRect"))
            return .radialGradient(stops: stops, centerX: cx, centerY: cy)
        }
        let angRaw = gradEl.firstChild(localName: "lin")?.attribute(localName: "ang").flatMap(Double.init) ?? 5_400_000.0
        return .linearGradient(stops: stops, angleDegrees: angRaw / 60_000.0)
    }

    private static func parseRadialFillCenter(_ fillRect: SwiftOfficeCore.XMLElement?) -> (Double, Double) {
        let l = (fillRect?.attribute(localName: "l").flatMap(Double.init) ?? 50_000.0) / 100_000.0
        let t = (fillRect?.attribute(localName: "t").flatMap(Double.init) ?? 50_000.0) / 100_000.0
        let r = (fillRect?.attribute(localName: "r").flatMap(Double.init) ?? 50_000.0) / 100_000.0
        let b = (fillRect?.attribute(localName: "b").flatMap(Double.init) ?? 50_000.0) / 100_000.0
        return (min(max((l + (1.0 - r)) * 0.5, 0), 1), min(max((t + (1.0 - b)) * 0.5, 0), 1))
    }

    static func parseStroke(_ lnEl: SwiftOfficeCore.XMLElement?, styleEl: SwiftOfficeCore.XMLElement?) -> StrokeStyle? {
        if let lnEl {
            guard lnEl.firstChild(localName: "noFill") == nil else { return nil }
            return buildExplicitLineStroke(lnEl, styleEl: styleEl)
        }
        if let lnRef = styleEl?.firstChild(localName: "lnRef"),
           lnRef.attribute(localName: "idx") != "0",
           let color = DrawingMLColorReader.read(lnRef) {
            return StrokeStyle(width: .pt(1), color: color)
        }
        return nil
    }

    private static func buildExplicitLineStroke(
        _ lnEl: SwiftOfficeCore.XMLElement,
        styleEl: SwiftOfficeCore.XMLElement?
    ) -> StrokeStyle {
        let width = lnEl.attribute(localName: "w").flatMap(Int64.init).map(Length.init(emu:)) ?? .pt(1)
        let color = lnEl.firstChild(localName: "solidFill").flatMap(DrawingMLColorReader.read)
            ?? styleEl?.firstChild(localName: "lnRef").flatMap(DrawingMLColorReader.read)
            ?? .scheme(.tx1)
        let dash = lnEl.firstChild(localName: "prstDash")?.attribute(localName: "val").flatMap(LineDash.init(rawValue:)) ?? .solid
        let head = lnEl.firstChild(localName: "headEnd")?.attribute(localName: "type").flatMap(ArrowHead.init(rawValue:)) ?? .none
        let tail = lnEl.firstChild(localName: "tailEnd")?.attribute(localName: "type").flatMap(ArrowHead.init(rawValue:)) ?? .none
        return StrokeStyle(width: width, color: color, dash: dash, headArrow: head, tailArrow: tail)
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
                if case .alpha(let a) = t { opacity = a } else { remaining.append(t) }
            }
            baseColor = remaining.isEmpty ? inner : .modified(inner, remaining)
        }
        return ShadowStyle(
            blurRadius: blur, distance: dist, angleDegrees: dirRaw / 60_000.0,
            color: baseColor, opacityPercent: opacity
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

// MARK: - Comments, Custom Table Styles & Preserved Store Construction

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
            return SlideComment(
                authorName: info.name, authorInitials: info.initials, text: text,
                position: SlidePoint(x: .pt(rawX / 8.0), y: .pt(rawY / 8.0)), createdAt: dt
            )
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

    private static func extractTableSectionFill(_ section: SwiftOfficeCore.XMLElement?) -> SlideColor? {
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

    private static func extractTableSectionTextColor(_ section: SwiftOfficeCore.XMLElement?) -> SlideColor? {
        section?.firstChild(localName: "tcTxStyle").flatMap(DrawingMLColorReader.read)
    }

    private static func extractTableWholeBorder(_ section: SwiftOfficeCore.XMLElement?) -> StrokeStyle? {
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
        consumedChartParts: Set<String>,
        consumedCommentParts: Set<String>,
        slideExtraRelationships: [String: [PreservedRelationship]],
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
        excludedParts.formUnion(consumedChartParts)
        excludedParts.formUnion(consumedCommentParts)

        var lazySource = package
        var keptNormalizedPaths: Set<String> = []
        for rawPath in package.partPaths {
            let norm = OPCPackage.normalizePartPath(rawPath)
            if excludedParts.contains(norm) || norm.hasSuffix(".rels")
                || norm.hasPrefix("/ppt/comments/") || norm == "/ppt/commentAuthors.xml" {
                lazySource.removePart(norm)
            } else {
                keptNormalizedPaths.insert(norm)
            }
        }
        lazySource.relationshipsByPart.removeAll()

        var preservedRelationshipsByPart: [String: [OPCRelationship]] = [:]
        for (sourcePart, rels) in package.relationshipsByPart where !rels.isEmpty {
            let normSource = (sourcePart.isEmpty || sourcePart == "/") ? "" : OPCPackage.normalizePartPath(sourcePart)
            if normSource.isEmpty || !keptNormalizedPaths.contains(normSource) { continue }
            preservedRelationshipsByPart[normSource] = rels
        }

        var contentTypesByPart: [String: String] = [:]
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

        let preservedPresRels = presRels.filter { rel in
            !isRelType(rel.type, matching: OPCRelationshipTypes.slide, suffix: "/slide")
                && !rel.type.hasSuffix(commentAuthorsRelSuffix)
        }.map { PreservedRelationship(oldId: $0.id, type: $0.type, target: $0.target, isExternal: $0.isExternal) }

        return PreservedPackageStore(
            sourcePackage: lazySource,
            rawParts: [:],
            contentTypesByPart: contentTypesByPart,
            defaultExtensions: package.defaultContentTypes,
            preservedRelationshipsByPart: preservedRelationshipsByPart,
            presentationRelationships: preservedPresRels,
            rootRelationships: preservedRootRels,
            slideExtraRelationships: slideExtraRelationships,
            preservedNotesMasterIdLst: preservedNotesMasterIdLst,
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
        if let d = fractional.date(from: trimmed) { return d }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: trimmed)
    }
}
