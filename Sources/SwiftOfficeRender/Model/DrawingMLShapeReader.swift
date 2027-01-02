import Foundation
import SwiftOfficeCore

/// `a:xfrm`.
package struct DrawingMLTransform {
    package var frame: OfficeFrame
    package var hasExplicit: Bool
    /// Degrees, clockwise.
    package var rotation: Double
    package var flipH: Bool
    package var flipV: Bool
}

/// Reads what shapes on slides and sheets have in common: their place, fill, line and text.
package protocol DrawingMLShapeReader {}

extension DrawingMLShapeReader {
    package static func parseTextBody(
        _ txBodyEl: SwiftOfficeCore.XMLElement,
        hyperlink: (SwiftOfficeCore.XMLElement?) -> OfficeHyperlink?
    ) -> TextBody {
        let bodyPr = txBodyEl.firstChild(localName: "bodyPr")
        let lIns = bodyPr?.attribute(localName: "lIns").flatMap(Int64.init).map(Length.init(emu:)) ?? OfficeInsets.defaultText.leading
        let tIns = bodyPr?.attribute(localName: "tIns").flatMap(Int64.init).map(Length.init(emu:)) ?? OfficeInsets.defaultText.top
        let rIns = bodyPr?.attribute(localName: "rIns").flatMap(Int64.init).map(Length.init(emu:)) ?? OfficeInsets.defaultText.trailing
        let bIns = bodyPr?.attribute(localName: "bIns").flatMap(Int64.init).map(Length.init(emu:)) ?? OfficeInsets.defaultText.bottom
        let insets = OfficeInsets(top: tIns, leading: lIns, bottom: bIns, trailing: rIns)

        let anchor = bodyPr?.attribute(localName: "anchor").flatMap(VerticalTextAnchor.init(rawValue:)) ?? .top
        let wraps = bodyPr?.attribute(localName: "wrap") != "none"
        let direction = bodyPr?.attribute(localName: "vert").flatMap(TextDirection.init(rawValue:)) ?? .horizontal
        let colCount = max(1, bodyPr?.attribute(localName: "numCol").flatMap(Int.init) ?? 1)
        let colSpacing = bodyPr?.attribute(localName: "spcCol").flatMap(Int64.init).map(Length.init(emu:)) ?? .zero

        let autofit: TextAutofit
        if let norm = bodyPr?.firstChild(localName: "normAutofit") {
            let scaleRaw = DrawingMLColorReader.percentageThousandths(norm.attribute(localName: "fontScale")) ?? 100_000
            let reductionRaw = DrawingMLColorReader.percentageThousandths(norm.attribute(localName: "lnSpcReduction")) ?? 0
            autofit = .shrinkText(
                fontScalePercent: clampedInt(scaleRaw / 1_000.0, min: 1, max: 100, fallback: 100),
                lineSpaceReductionPercent: clampedInt(reductionRaw / 1_000.0, min: 0, max: 99, fallback: 0)
            )
        } else if bodyPr?.firstChild(localName: "spAutoFit") != nil {
            autofit = .resizeShapeToFitText
        } else {
            autofit = .none
        }

        let paragraphs = txBodyEl.children(localName: "p").map { parseParagraph($0, hyperlink: hyperlink) }
        var body = TextBody(
            paragraphs: paragraphs, insets: insets, verticalAnchor: anchor,
            wrapsText: wraps, autofit: autofit, direction: direction,
            columnCount: colCount, columnSpacing: colSpacing
        )
        body.spacesEnds = parseOptionalBool(bodyPr?.attribute(localName: "spcFirstLastPara"))
        body.inheritsAutofit = autofit == .none && bodyPr?.firstChild(localName: "noAutofit") == nil
        body.listStyle = txBodyEl.firstChild(localName: "lstStyle").flatMap { $0.elementChildren.isEmpty ? nil : $0 }
        return body
    }

    private static func parseParagraph(
        _ pEl: SwiftOfficeCore.XMLElement,
        hyperlink: (SwiftOfficeCore.XMLElement?) -> OfficeHyperlink?
    ) -> TextParagraph {
        let pPr = pEl.firstChild(localName: "pPr")
        let alignment = pPr?.attribute(localName: "algn").flatMap(OfficeTextAlignment.init(rawValue:))
        let indentLevel = pPr?.attribute(localName: "lvl").flatMap(Int.init) ?? 0

        let look = pPr.map(ParagraphLook.init) ?? ParagraphLook()
        func points(_ spacing: ParagraphLook.Spacing?) -> Double? { if case .points(let points)? = spacing { points } else { nil } }
        let lineSpacing: Double? = if case .percent(let share)? = look.lineSpacing { share } else { nil }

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

        let defaults = pPr?.firstChild(localName: "defRPr").map { parseRunProperties($0, hyperlink: hyperlink) }
        func properties(_ node: SwiftOfficeCore.XMLElement?) -> (TextStyle, OfficeHyperlink?) {
            let (style, link) = parseRunProperties(node, hyperlink: hyperlink)
            guard let defaults else { return (style, link) }
            let inheritsKumimoji = node?.attribute(localName: "kumimoji") == nil
            return (style.inheritingRunDefaults(defaults.0, inheritsKumimoji: inheritsKumimoji), link ?? defaults.1)
        }

        var runs: [TextRun] = []
        var endParaStyle = defaults?.0
        for child in pEl.elementChildren {
            switch child.localName {
            case "r":
                let (style, hlink) = properties(child.firstChild(localName: "rPr"))
                let text = child.firstChild(localName: "t")?.textContent ?? ""
                runs.append(TextRun(text, style: style, hyperlink: hlink))
            case "br":
                let (style, hlink) = properties(child.firstChild(localName: "rPr"))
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
                let (style, hlink) = properties(child.firstChild(localName: "rPr"))
                let display = child.firstChild(localName: "t")?.textContent ?? ""
                runs.append(TextRun(content: .field(kind, id: id, displayText: display), style: style, hyperlink: hlink))
            case "endParaRPr":
                let (style, _) = properties(child)
                if style != TextStyle() { endParaStyle = style }
            default:
                break
            }
        }

        var paraStyle = ParagraphStyle(
            alignment: alignment, indentLevel: indentLevel, bullet: bullet,
            lineSpacingMultiple: lineSpacing, spacingBefore: points(look.spaceBefore),
            spacingAfter: points(look.spaceAfter)
        )
        paraStyle.look = look
        paraStyle.statedDirection = parseOptionalBool(pPr?.attribute(localName: "rtl"))
        return TextParagraph(runs: runs, style: paraStyle, endParagraphStyle: endParaStyle)
    }

    package static func parseRunProperties(
        _ rPr: SwiftOfficeCore.XMLElement?,
        hyperlink: (SwiftOfficeCore.XMLElement?) -> OfficeHyperlink?
    ) -> (TextStyle, OfficeHyperlink?) {
        guard let rPr else { return (TextStyle(), nil) }

        // The schema allows 1 to 4,000 points.
        let fontSize = rPr.attribute(localName: "sz").flatMap { DrawingMLColorReader.number($0) }.flatMap { size in
            size.isFinite ? min(max(size / 100, 1), 4_000) : nil
        }
        let isBold = parseOptionalBool(rPr.attribute(localName: "b"))
        let isItalic = parseOptionalBool(rPr.attribute(localName: "i"))
        let isUnderlined: Bool? = rPr.attribute(localName: "u").map { $0 != "none" }
        let isStrikethrough: Bool? = rPr.attribute(localName: "strike").map { $0 != "noStrike" }
        let charSpacing = rPr.attribute(localName: "spc").flatMap { DrawingMLColorReader.number($0) }.map { $0 / 100.0 }
        let baseline = DrawingMLColorReader.percentageThousandths(rPr.attribute(localName: "baseline")).map { $0 / 1_000.0 }
        let isKumimoji = parseOptionalBool(rPr.attribute(localName: "kumimoji")) == true
        let language = nonEmpty(rPr.attribute(localName: "lang"))

        let color = rPr.firstChild(localName: "solidFill").flatMap(DrawingMLColorReader.read)
        let highlightColor = rPr.firstChild(localName: "highlight").flatMap(DrawingMLColorReader.read)

        let fonts = FontSet(
            latin: nonEmpty(rPr.firstChild(localName: "latin")?.attribute(localName: "typeface")),
            eastAsian: nonEmpty(rPr.firstChild(localName: "ea")?.attribute(localName: "typeface")),
            complexScript: nonEmpty(rPr.firstChild(localName: "cs")?.attribute(localName: "typeface")),
            symbol: nonEmpty(rPr.firstChild(localName: "sym")?.attribute(localName: "typeface"))
        )

        let link = hyperlink(rPr.firstChild(localName: "hlinkClick"))
        let style = TextStyle(
            fontSize: fontSize, isBold: isBold, isItalic: isItalic,
            isUnderlined: isUnderlined, isStrikethrough: isStrikethrough,
            color: color, highlightColor: highlightColor, fonts: fonts, language: language,
            characterSpacing: charSpacing, baselineOffsetPercent: baseline, isKumimoji: isKumimoji
        )
        return (style, link)
    }

    package static func parseTransform(_ xfrm: SwiftOfficeCore.XMLElement?) -> DrawingMLTransform {
        guard let xfrm else {
            return DrawingMLTransform(frame: .zero, hasExplicit: false, rotation: .zero, flipH: false, flipV: false)
        }
        let rot = xfrm.attribute(localName: "rot").flatMap(Int32.init).map { RotationAngle(units: $0).degrees } ?? 0
        let flipH = parseOptionalBool(xfrm.attribute(localName: "flipH")) == true
        let flipV = parseOptionalBool(xfrm.attribute(localName: "flipV")) == true

        let off = xfrm.firstChild(localName: "off")
        let ext = xfrm.firstChild(localName: "ext")
        guard let x = off?.attribute(localName: "x").flatMap(Int64.init),
              let y = off?.attribute(localName: "y").flatMap(Int64.init),
              let cx = ext?.attribute(localName: "cx").flatMap(Int64.init),
              let cy = ext?.attribute(localName: "cy").flatMap(Int64.init) else {
            return DrawingMLTransform(frame: .zero, hasExplicit: false, rotation: rot, flipH: flipH, flipV: flipV)
        }
        return DrawingMLTransform(
            frame: OfficeFrame(x: .emu(x), y: .emu(y), width: .emu(cx), height: .emu(cy)),
            hasExplicit: true,
            rotation: rot,
            flipH: flipH,
            flipV: flipV
        )
    }

    package static func parseAdjustments(_ avLst: SwiftOfficeCore.XMLElement?) -> [String: Int] {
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

    /// `theme` is the `fmtScheme` of the theme. A shape without a fill of its own names one of its fills and a color.
    package static func parseFill(
        in spPr: SwiftOfficeCore.XMLElement?,
        styleEl: SwiftOfficeCore.XMLElement?,
        theme: SwiftOfficeCore.XMLElement? = nil
    ) -> OfficeFillStyle {
        if let stated = spPr?.elementChildren.lazy.compactMap(parseStatedFill).first { return stated }
        guard let reference = styleEl?.firstChild(localName: "fillRef"), reference.attribute(localName: "idx") != "0",
              let color = DrawingMLColorReader.read(reference) else { return .none }
        return themeElement(reference, color: color, in: theme, lists: ("fillStyleLst", "bgFillStyleLst"))
            .flatMap(parseStatedFill) ?? .solid(color)
    }

    /// `nil` for an element that is not a fill, or that needs more than its XML.
    private static func parseStatedFill(_ element: SwiftOfficeCore.XMLElement) -> OfficeFillStyle? {
        switch element.localName {
        case "noFill": return OfficeFillStyle.none
        case "solidFill": return DrawingMLColorReader.read(element).map(OfficeFillStyle.solid)
        case "gradFill": return parseGradientFill(element)
        case "pattFill":
            return .pattern(
                nonEmpty(element.attribute(localName: "prst")) ?? "pct5",
                foreground: element.firstChild(localName: "fgClr").flatMap(DrawingMLColorReader.read) ?? .black,
                background: element.firstChild(localName: "bgClr").flatMap(DrawingMLColorReader.read) ?? .white
            )
        default: return nil
        }
    }

    /// The format of the theme that `reference` counts from 1, or from 1001 in the second list, with `color` in the place
    /// that the theme leaves open.
    private static func themeElement(
        _ reference: SwiftOfficeCore.XMLElement, color: OfficeColor, in theme: SwiftOfficeCore.XMLElement?,
        lists: (first: String, second: String?)
    ) -> SwiftOfficeCore.XMLElement? {
        guard let index = reference.attribute(localName: "idx").flatMap(Int.init), index > 0,
              let list = index > 1_000 ? lists.second : lists.first,
              let formats = theme?.firstChild(localName: list)?.elementChildren else { return nil }
        let position = (index - 1) % 1_000
        return formats.indices.contains(position) ? filled(formats[position], with: color) : nil
    }

    private static func filled(_ element: SwiftOfficeCore.XMLElement, with color: OfficeColor) -> SwiftOfficeCore.XMLElement {
        if element.localName == "schemeClr", element.attribute(localName: "val") == "phClr" {
            var replacement = DrawingMLChartWriter.colorElement(color)
            for child in element.elementChildren { replacement.append(child) }
            return replacement
        }
        var copy = element
        copy.children = element.children.map { child in
            if case .element(let inner) = child { .element(filled(inner, with: color)) } else { child }
        }
        return copy
    }

    package static func parseGradientFill(_ gradEl: SwiftOfficeCore.XMLElement) -> OfficeFillStyle {
        var stops: [GradientStop] = []
        if let gsLst = gradEl.firstChild(localName: "gsLst") {
            for gs in gsLst.children(localName: "gs") {
                let posRaw = DrawingMLColorReader.percentageThousandths(gs.attribute(localName: "pos")) ?? 0
                if let color = DrawingMLColorReader.read(gs) {
                    stops.append(GradientStop(position: posRaw / 100_000.0, color: color))
                }
            }
        }
        guard !stops.isEmpty else { return .none }
        if let pathEl = gradEl.firstChild(localName: "path") {
            let (cx, cy) = parseRadialFillCenter(pathEl.firstChild(localName: "fillToRect"))
            if let path = pathEl.attribute(localName: "path").flatMap(GradientPath.init) {
                return .pathGradient(stops: stops, path: path, centerX: cx, centerY: cy)
            }
            return .radialGradient(stops: stops, centerX: cx, centerY: cy)
        }
        let angRaw = DrawingMLColorReader.number(gradEl.firstChild(localName: "lin")?.attribute(localName: "ang")) ?? 5_400_000.0
        return .linearGradient(stops: stops, angleDegrees: angRaw / 60_000.0)
    }

    private static func parseRadialFillCenter(_ fillRect: SwiftOfficeCore.XMLElement?) -> (Double, Double) {
        // A side that the file leaves out is at the edge of the shape, so `l="100000" t="100000"` alone is the corner at the bottom.
        func side(_ name: String) -> Double {
            (DrawingMLColorReader.percentageThousandths(fillRect?.attribute(localName: name)) ?? 0) / 100_000
        }
        let (l, t, r, b) = (side("l"), side("t"), side("r"), side("b"))
        return (min(max((l + (1.0 - r)) * 0.5, 0), 1), min(max((t + (1.0 - b)) * 0.5, 0), 1))
    }

    /// `theme` is the `fmtScheme` of the theme. It has what the line of the shape leaves open.
    package static func parseStroke(
        _ lnEl: SwiftOfficeCore.XMLElement?,
        styleEl: SwiftOfficeCore.XMLElement?,
        theme: SwiftOfficeCore.XMLElement? = nil
    ) -> OfficeStrokeStyle? {
        let reference = styleEl?.firstChild(localName: "lnRef").flatMap { $0.attribute(localName: "idx") == "0" ? nil : $0 }
        let color = reference.flatMap(DrawingMLColorReader.read)
        let base = reference.flatMap { reference in
            color.flatMap { themeElement(reference, color: $0, in: theme, lists: ("lnStyleLst", nil)) }
        }
        if let line = lnEl.map({ own in base.map { merged(own, over: $0) } ?? own }) ?? base {
            // A line that nobody gives a color is not drawn.
            guard line.firstChild(localName: "noFill") == nil,
                  color != nil || line.elementChildren.contains(where: { $0.localName.hasSuffix("Fill") }) else { return nil }
            return buildExplicitLineStroke(line, color: color)
        }
        return color.map { OfficeStrokeStyle(width: .pt(1), color: $0) }
    }

    /// The line `own` with the attributes and parts of `base` that it does not name.
    private static func merged(
        _ own: SwiftOfficeCore.XMLElement, over base: SwiftOfficeCore.XMLElement
    ) -> SwiftOfficeCore.XMLElement {
        func part(_ element: SwiftOfficeCore.XMLElement) -> String {
            switch element.localName {
            case let name where name.hasSuffix("Fill"): "fill"
            case let name where name.hasSuffix("Dash"): "dash"
            case "round", "bevel", "miter": "join"
            case let name: name
            }
        }
        var line = own
        line.attributes += base.attributes.filter { own[attribute: $0.localName] == nil }
        let named = Set(own.elementChildren.map(part))
        for child in base.elementChildren where !named.contains(part(child)) { line.append(child) }
        return line
    }

    private static func buildExplicitLineStroke(_ lnEl: SwiftOfficeCore.XMLElement, color reference: OfficeColor?) -> OfficeStrokeStyle {
        let width = lnEl.attribute(localName: "w").flatMap(Int64.init).map(Length.init(emu:)) ?? .pt(1)
        // shortcut: a line in a gradient has its middle color; strokes in several colors need painters of their own.
        let stops = lnEl.firstChild(localName: "gradFill")?.firstChild(localName: "gsLst")?.children(localName: "gs") ?? []
        let middle = stops.min { abs(position(of: $0) - 50_000) < abs(position(of: $1) - 50_000) }
        let color = (lnEl.firstChild(localName: "solidFill") ?? middle).flatMap(DrawingMLColorReader.read)
            ?? reference ?? .scheme(.text1)
        let dash = lnEl.firstChild(localName: "prstDash")?.attribute(localName: "val").flatMap(LineDash.init(rawValue:)) ?? .solid
        let head = lnEl.firstChild(localName: "headEnd")?.attribute(localName: "type").flatMap(ArrowHead.init(rawValue:)) ?? .none
        let tail = lnEl.firstChild(localName: "tailEnd")?.attribute(localName: "type").flatMap(ArrowHead.init(rawValue:)) ?? .none
        return OfficeStrokeStyle(width: width, color: color, dash: dash, headArrow: head, tailArrow: tail)
    }

    private static func position(of stop: SwiftOfficeCore.XMLElement) -> Double {
        DrawingMLColorReader.percentageThousandths(stop.attribute(localName: "pos")) ?? 0
    }

    /// The part of a picture that fills a shape, after `a:srcRect` and after `a:fillRect`, which can reach beyond the shape.
    package static func parseCrop(of fill: SwiftOfficeCore.XMLElement) -> ImageCrop {
        func sides(_ node: SwiftOfficeCore.XMLElement?) -> [Double] {
            ["l", "t", "r", "b"].map { (DrawingMLColorReader.percentageThousandths(node?.attribute(localName: $0)) ?? 0) / 1_000 }
        }
        let own = sides(fill.firstChild(localName: "srcRect"))
        let place = sides(fill.firstChild(localName: "stretch")?.firstChild(localName: "fillRect")).map { min($0, 0) }
        func cut(_ side: Int) -> Double {
            let other = (side + 2) % 4, shown = 100 - own[side] - own[other]
            return own[side] - place[side] / (100 - place[side] - place[other]) * shown
        }
        return ImageCrop(leadingPercent: cut(0), topPercent: cut(1), trailingPercent: cut(2), bottomPercent: cut(3))
    }

    /// In percent.
    package static func parseOpacity(of blip: SwiftOfficeCore.XMLElement) -> Double {
        let amount = DrawingMLColorReader.percentageThousandths(blip.firstChild(localName: "alphaModFix")?.attribute(localName: "amt"))
        return min(max((amount ?? 100_000) / 1_000, 0), 100)
    }

    package static func parseShadow(_ effectLst: SwiftOfficeCore.XMLElement?) -> OfficeShadowStyle? {
        guard let outer = effectLst?.firstChild(localName: "outerShdw") else { return nil }
        let blur = outer.attribute(localName: "blurRad").flatMap(Int64.init).map(Length.init(emu:)) ?? .pt(4)
        let dist = outer.attribute(localName: "dist").flatMap(Int64.init).map(Length.init(emu:)) ?? .pt(2)
        let dirRaw = DrawingMLColorReader.number(outer.attribute(localName: "dir")) ?? 5_400_000.0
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
        return OfficeShadowStyle(
            blurRadius: blur, distance: dist, angleDegrees: dirRaw / 60_000.0,
            color: baseColor, opacityPercent: opacity
        )
    }

    package static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    package static func parseOptionalBool(_ raw: String?) -> Bool? {
        guard let raw else { return nil }
        switch raw.lowercased() {
        case "1", "true", "on", "t": return true
        case "0", "false", "off", "f": return false
        default: return nil
        }
    }
}
