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

        let paragraphs = txBodyEl.children(localName: "p").map { parseParagraph($0, hyperlink: hyperlink) }
        var body = TextBody(
            paragraphs: paragraphs, insets: insets, verticalAnchor: anchor,
            wrapsText: wraps, autofit: autofit, direction: direction,
            columnCount: colCount, columnSpacing: colSpacing
        )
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
                let (style, hlink) = parseRunProperties(child.firstChild(localName: "rPr"), hyperlink: hyperlink)
                let text = child.firstChild(localName: "t")?.textContent ?? ""
                runs.append(TextRun(text, style: style, hyperlink: hlink))
            case "br":
                let (style, hlink) = parseRunProperties(child.firstChild(localName: "rPr"), hyperlink: hyperlink)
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
                let (style, hlink) = parseRunProperties(child.firstChild(localName: "rPr"), hyperlink: hyperlink)
                let display = child.firstChild(localName: "t")?.textContent ?? ""
                runs.append(TextRun(content: .field(kind, id: id, displayText: display), style: style, hyperlink: hlink))
            case "endParaRPr":
                let (style, _) = parseRunProperties(child, hyperlink: hyperlink)
                if style != TextStyle() { endParaStyle = style }
            default:
                break
            }
        }

        var paraStyle = ParagraphStyle(
            alignment: alignment, indentLevel: indentLevel, bullet: bullet,
            lineSpacingMultiple: lineSpacing, spacingBefore: spaceBefore,
            spacingAfter: spaceAfter
        )
        paraStyle.statedDirection = parseOptionalBool(pPr?.attribute(localName: "rtl"))
        return TextParagraph(runs: runs, style: paraStyle, endParagraphStyle: endParaStyle)
    }

    private static func parseSpacingPoints(_ container: SwiftOfficeCore.XMLElement?) -> Double? {
        guard let valStr = container?.firstChild(localName: "spcPts")?.attribute(localName: "val"),
              let val = Double(valStr) else {
            return nil
        }
        return val / 100.0
    }

    package static func parseRunProperties(
        _ rPr: SwiftOfficeCore.XMLElement?,
        hyperlink: (SwiftOfficeCore.XMLElement?) -> OfficeHyperlink?
    ) -> (TextStyle, OfficeHyperlink?) {
        guard let rPr else { return (TextStyle(), nil) }

        // The schema allows 1 to 4,000 points.
        let fontSize = rPr.attribute(localName: "sz").flatMap(Double.init).flatMap { size in
            size.isFinite ? min(max(size / 100, 1), 4_000) : nil
        }
        let isBold = parseOptionalBool(rPr.attribute(localName: "b"))
        let isItalic = parseOptionalBool(rPr.attribute(localName: "i"))
        let isUnderlined: Bool? = rPr.attribute(localName: "u").map { $0 != "none" }
        let isStrikethrough: Bool? = rPr.attribute(localName: "strike").map { $0 != "noStrike" }
        let charSpacing = rPr.attribute(localName: "spc").flatMap(Double.init).map { $0 / 100.0 }
        let baseline = rPr.attribute(localName: "baseline").flatMap(Double.init).map { $0 / 1_000.0 }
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

    package static func parseFill(in spPr: SwiftOfficeCore.XMLElement?, styleEl: SwiftOfficeCore.XMLElement?) -> OfficeFillStyle {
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

    package static func parseGradientFill(_ gradEl: SwiftOfficeCore.XMLElement) -> OfficeFillStyle {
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

    package static func parseStroke(_ lnEl: SwiftOfficeCore.XMLElement?, styleEl: SwiftOfficeCore.XMLElement?) -> OfficeStrokeStyle? {
        if let lnEl {
            guard lnEl.firstChild(localName: "noFill") == nil else { return nil }
            return buildExplicitLineStroke(lnEl, styleEl: styleEl)
        }
        if let lnRef = styleEl?.firstChild(localName: "lnRef"),
           lnRef.attribute(localName: "idx") != "0",
           let color = DrawingMLColorReader.read(lnRef) {
            return OfficeStrokeStyle(width: .pt(1), color: color)
        }
        return nil
    }

    private static func buildExplicitLineStroke(
        _ lnEl: SwiftOfficeCore.XMLElement,
        styleEl: SwiftOfficeCore.XMLElement?
    ) -> OfficeStrokeStyle {
        let width = lnEl.attribute(localName: "w").flatMap(Int64.init).map(Length.init(emu:)) ?? .pt(1)
        let color = lnEl.firstChild(localName: "solidFill").flatMap(DrawingMLColorReader.read)
            ?? styleEl?.firstChild(localName: "lnRef").flatMap(DrawingMLColorReader.read)
            ?? .scheme(.text1)
        let dash = lnEl.firstChild(localName: "prstDash")?.attribute(localName: "val").flatMap(LineDash.init(rawValue:)) ?? .solid
        let head = lnEl.firstChild(localName: "headEnd")?.attribute(localName: "type").flatMap(ArrowHead.init(rawValue:)) ?? .none
        let tail = lnEl.firstChild(localName: "tailEnd")?.attribute(localName: "type").flatMap(ArrowHead.init(rawValue:)) ?? .none
        return OfficeStrokeStyle(width: width, color: color, dash: dash, headArrow: head, tailArrow: tail)
    }

    package static func parseShadow(_ effectLst: SwiftOfficeCore.XMLElement?) -> OfficeShadowStyle? {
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
