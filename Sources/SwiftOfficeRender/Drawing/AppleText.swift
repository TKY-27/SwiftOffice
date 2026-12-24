import SwiftOfficeCore
#if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
import CoreGraphics
import CoreText
import Foundation

/// Emits clickable PDF link and internal destination annotations into a `CGPDFContext`.
struct ApplePDFLinkRecorder {
    let pageIndex: Int
    let pageCount: Int
    let slideIDToIndex: [SlideID: Int]

    func record(_ hyperlink: OfficeHyperlink?, localRect: CGRect, in context: CGContext) {
        guard let hyperlink, localRect.width > 0, localRect.height > 0 else { return }
        let pdfRect = localRect.applying(context.ctm).standardized
        guard pdfRect.width > 0, pdfRect.height > 0 else { return }

        switch hyperlink {
        case .url(let raw, _):
            if let safeURL = LinkSafety.exportAddress(raw).flatMap(URL.init(string:)) {
                context.setURL(safeURL as CFURL, for: pdfRect)
            }
        case .slide(let targetID, _):
            if let target = slideIDToIndex[targetID] {
                context.setDestination(Self.destinationName(for: target), for: pdfRect)
            }
        case .nextSlide:
            if pageIndex + 1 < pageCount {
                context.setDestination(Self.destinationName(for: pageIndex + 1), for: pdfRect)
            }
        case .previousSlide:
            if pageIndex > 0 {
                context.setDestination(Self.destinationName(for: pageIndex - 1), for: pdfRect)
            }
        case .firstSlide:
            if pageCount > 0 {
                context.setDestination(Self.destinationName(for: 0), for: pdfRect)
            }
        case .lastSlide:
            if pageCount > 0 {
                context.setDestination(Self.destinationName(for: pageCount - 1), for: pdfRect)
            }
        }
    }

    static func destinationName(for pageIndex: Int) -> CFString {
        "slide-\(pageIndex + 1)" as CFString
    }
}

/// Per-run decorations CoreText does not draw itself (underline, strikethrough, highlightColor, baseline shift, hyperlink).
private final class RunDecoration: NSObject {
    let underline: Bool
    let strikethrough: Bool
    let highlightColor: CGColor?
    let color: CGColor
    let fontSize: CGFloat
    let baselineShift: CGFloat
    let hyperlink: OfficeHyperlink?

    init(
        underline: Bool,
        strikethrough: Bool,
        highlightColor: CGColor?,
        color: CGColor,
        fontSize: CGFloat,
        baselineShift: CGFloat,
        hyperlink: OfficeHyperlink?
    ) {
        self.underline = underline
        self.strikethrough = strikethrough
        self.highlightColor = highlightColor
        self.color = color
        self.fontSize = fontSize
        self.baselineShift = baselineShift
        self.hyperlink = hyperlink
    }
}

/// Lays out and draws a `TextBody` with CoreText into a y-down, point-unit context.
struct AppleText {
    let context: CGContext
    let theme: Theme
    var linkRecorder: ApplePDFLinkRecorder?

    private static let decorationKey = NSAttributedString.Key("SwiftOffice.RunDecoration")
    private static let defaultFontSize = 18.0
    private static let bulletHanging: CGFloat = 18
    private static let levelStep: CGFloat = 27

    private struct Line {
        var ctLine: CTLine?
        var x: CGFloat
        var spaceBefore: CGFloat
        var height: CGFloat
        var baseline: CGFloat
        var spaceAfter: CGFloat
        var bullet: (line: CTLine, x: CGFloat)?
    }

    func draw(_ body: TextBody, in frame: CGRect, usesMajorFont: Bool) {
        let insets = body.insets
        let rect = CGRect(
            x: frame.minX + insets.leading.points,
            y: frame.minY + insets.top.points,
            width: max(frame.width - insets.leading.points - insets.trailing.points, 1),
            height: max(frame.height - insets.top.points - insets.bottom.points, 1)
        )
        context.saveGState()
        defer { context.restoreGState() }
        switch body.direction {
        case .horizontal:
            drawHorizontal(body, in: rect, major: usesMajorFont)
        case .rotate90:
            context.translateBy(x: rect.maxX, y: rect.minY)
            context.rotate(by: .pi / 2)
            drawHorizontal(body, in: CGRect(x: 0, y: 0, width: rect.height, height: rect.width), major: usesMajorFont)
        case .rotate270:
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.rotate(by: -.pi / 2)
            drawHorizontal(body, in: CGRect(x: 0, y: 0, width: rect.height, height: rect.width), major: usesMajorFont)
        case .eastAsianVertical, .stacked:
            drawVertical(body, in: rect, major: usesMajorFont)
        }
    }

    // MARK: - Horizontal layout

    private func drawHorizontal(_ body: TextBody, in rect: CGRect, major: Bool) {
        let columns = body.columnCount
        let spacing = body.columnSpacing.points
        let columnWidth = max((rect.width - spacing * CGFloat(columns - 1)) / CGFloat(columns), 1)

        var fontScale = 1.0
        var lineReduction = 0.0
        if case .shrinkText(let scalePercent, let reductionPercent) = body.autofit {
            fontScale = Double(min(max(scalePercent, 1), 100)) / 100
            lineReduction = Double(min(max(reductionPercent, 0), 90)) / 100
        }
        var lines = layout(body, width: columnWidth, fontScale: fontScale, lineReduction: lineReduction, major: major)
        if case .shrinkText = body.autofit {
            var attempts = 0
            while totalHeight(lines) > rect.height * CGFloat(columns), attempts < 14, fontScale > 0.25 {
                fontScale *= 0.9
                lineReduction = min(lineReduction + 0.02, 0.2)
                lines = layout(
                    body,
                    width: columnWidth,
                    fontScale: fontScale,
                    lineReduction: lineReduction,
                    major: major
                )
                attempts += 1
            }
        }

        let total = totalHeight(lines)
        var y: CGFloat
        switch body.verticalAnchor {
        case .top: y = 0
        case .middle: y = columns == 1 ? (rect.height - total) / 2 : 0
        case .bottom: y = columns == 1 ? rect.height - total : 0
        }

        let savedMatrix = context.textMatrix
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        defer { context.textMatrix = savedMatrix }

        var column = 0
        for line in lines {
            if columns > 1, column < columns - 1, y > 0, y + line.spaceBefore + line.height > rect.height {
                column += 1
                y = 0
            }
            y += line.spaceBefore
            let originX = rect.minX + CGFloat(column) * (columnWidth + spacing)
            let baseline = rect.minY + y + line.baseline
            if let bullet = line.bullet {
                drawLine(bullet.line, origin: CGPoint(x: originX + bullet.x, y: baseline))
            }
            if let ctLine = line.ctLine {
                drawLine(ctLine, origin: CGPoint(x: originX + line.x, y: baseline))
            }
            y += line.height + line.spaceAfter
        }
    }

    private func totalHeight(_ lines: [Line]) -> CGFloat {
        lines.reduce(0) { $0 + $1.spaceBefore + $1.height + $1.spaceAfter }
    }

    private func layout(
        _ body: TextBody,
        width: CGFloat,
        fontScale: Double,
        lineReduction: Double,
        major: Bool
    ) -> [Line] {
        var lines: [Line] = []
        var numbering: [Int: Int] = [:]

        for paragraph in body.paragraphs {
            let style = paragraph.style
            let level = style.indentLevel
            let firstStyle = paragraph.runs.first {
                if case .lineBreak = $0.content { return false }
                return true
            }?.style ?? paragraph.endParagraphStyle ?? TextStyle()
            let baseSize = (firstStyle.fontSize ?? Self.defaultFontSize) * fontScale

            var bulletText: String?
            switch style.bullet {
            case .character(let char, _):
                if !paragraph.plainText.isEmpty { bulletText = char }
            case .numbered(let scheme, let startAt):
                if !paragraph.plainText.isEmpty {
                    let index = numbering[level].map { $0 == Int.max ? $0 : $0 + 1 } ?? startAt
                    numbering[level] = index
                    bulletText = KinsokuTextLayout.autoNumber(index, scheme: scheme)
                }
            case .none, .inherited:
                numbering[level] = nil
            }
            numbering = numbering.filter { $0.key <= level }

            let margin = CGFloat(level) * Self.levelStep + (bulletText == nil ? 0 : Self.bulletHanging)
            let available = max(width - margin, 1)
            let isRightToLeft = style.isRightToLeft
            let marginLeft = isRightToLeft ? 0 : margin
            let breakWidth = body.wrapsText ? available : 1_000_000
            let multiple = max((style.lineSpacingMultiple ?? 1) - lineReduction, 0.1)
            let alignment = style.alignment ?? (isRightToLeft ? .trailing : .leading)

            let bulletLine = bulletText.map {
                makeBulletLine(
                    $0, bullet: style.bullet, style: firstStyle, size: baseSize, major: major, isRightToLeft: isRightToLeft
                )
            }

            let segments = Self.splitAtLineBreaks(TextRun.directed(paragraph.runs, isRightToLeft: isRightToLeft))
            var paragraphLines: [Line] = []
            for segment in segments {
                let attributed = attributedString(segment, fontScale: fontScale, major: major, isRightToLeft: isRightToLeft)
                let segmentSize = segment.map { ($0.style.fontSize ?? Self.defaultFontSize) * fontScale }.max() ?? baseSize
                guard attributed.length > 0 else {
                    let height = 1.2 * baseSize * multiple
                    paragraphLines.append(Line(
                        ctLine: nil, x: marginLeft, spaceBefore: 0,
                        height: height, baseline: height * 0.8, spaceAfter: 0
                    ))
                    continue
                }
                let typesetter = CTTypesetterCreateWithAttributedString(attributed)
                let length = attributed.length
                var start = 0
                while start < length {
                    var count = CTTypesetterSuggestLineBreak(typesetter, start, Double(breakWidth))
                    if count <= 0 { count = 1 }
                    var ctLine = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
                    let isLast = start + count >= length
                    var isStretched = false
                    if alignment == .distributed || (alignment == .justified && !isLast),
                       let justified = CTLineCreateJustifiedLine(ctLine, 1.0, Double(available)) {
                        ctLine = justified
                        isStretched = true
                    }
                    var ascent: CGFloat = 0
                    var descent: CGFloat = 0
                    var leading: CGFloat = 0
                    let trailing = CGFloat(CTLineGetTrailingWhitespaceWidth(ctLine))
                    let lineWidth = CGFloat(CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading)) - trailing
                    let natural = ascent + descent
                    let height = max(natural + leading, 1.2 * segmentSize) * multiple
                    // What a right-to-left line does not fill is on its left. So are the spaces that it ends with, before
                    // the origin of the line.
                    let isRagged = !isStretched && (alignment == .justified || alignment == .distributed)
                    let side = isRightToLeft && isRagged ? .trailing : alignment
                    let x = marginLeft + Self.offset(of: side, slack: available - lineWidth)
                    paragraphLines.append(Line(
                        ctLine: ctLine, x: x, spaceBefore: 0, height: height,
                        baseline: ascent + (height - natural) / 2, spaceAfter: 0
                    ))
                    start += count
                }
            }

            if let bulletLine, !paragraphLines.isEmpty {
                let bulletWidth = isRightToLeft ? CGFloat(CTLineGetTypographicBounds(bulletLine, nil, nil, nil)) : 0
                let bulletX = isRightToLeft ? available + Self.bulletHanging - bulletWidth : marginLeft - Self.bulletHanging
                paragraphLines[0].bullet = (bulletLine, bulletX)
            }
            if !paragraphLines.isEmpty {
                paragraphLines[0].spaceBefore = (style.spacingBefore ?? 0) * fontScale
                paragraphLines[paragraphLines.count - 1].spaceAfter += (style.spacingAfter ?? 0) * fontScale
            }
            lines.append(contentsOf: paragraphLines)
        }
        return lines
    }

    private static func offset(of alignment: OfficeTextAlignment, slack: CGFloat) -> CGFloat {
        switch alignment {
        case .center: slack / 2
        case .trailing: slack
        case .leading, .justified, .distributed: 0
        }
    }

    private static func splitAtLineBreaks(_ runs: [TextRun]) -> [[TextRun]] {
        var segments: [[TextRun]] = [[]]
        for run in runs {
            if case .lineBreak = run.content {
                segments.append([])
            } else {
                segments[segments.count - 1].append(run)
            }
        }
        return segments
    }

    private func drawLine(_ line: CTLine, origin: CGPoint) {
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return }
        for run in runs where CTRunGetGlyphCount(run) > 0 {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let decoration = attributes[Self.decorationKey] as? RunDecoration
            let baseline = origin.y - (decoration?.baselineShift ?? 0)

            var firstPosition = CGPoint.zero
            CTRunGetPositions(run, CFRange(location: 0, length: 1), &firstPosition)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, nil))
            // Positions do not include the stretch of a substitute font, but the width does.
            let x = origin.x + firstPosition.x * CTRunGetTextMatrix(run).a
            let runRect = CGRect(x: x, y: baseline - ascent, width: width, height: ascent + descent)

            if let highlightColor = decoration?.highlightColor {
                context.setFillColor(highlightColor)
                context.fill(runRect)
            }
            if let hyperlink = decoration?.hyperlink {
                linkRecorder?.record(hyperlink, localRect: runRect, in: context)
            }
            // CoreText leaves a font's own matrix (stretched substitutes, imitated italics) to the caller.
            context.textMatrix = CTRunGetTextMatrix(run).concatenating(CGAffineTransform(scaleX: 1, y: -1))
            context.textPosition = CGPoint(x: origin.x, y: baseline)
            CTRunDraw(run, context, CFRange(location: 0, length: 0))

            guard let decoration, decoration.underline || decoration.strikethrough else { continue }
            context.setFillColor(decoration.color)
            let lines = TextLineBar.bars(
                underline: decoration.underline, strikethrough: decoration.strikethrough, fontSize: decoration.fontSize
            )
            for line in lines { context.fill(CGRect(x: x, y: baseline + line.offset, width: width, height: line.thickness)) }
        }
    }

    // MARK: - Attributed strings

    private func attributedString(
        _ runs: [TextRun], fontScale: Double, major: Bool, isRightToLeft: Bool = false
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let paragraphStyle = Self.paragraphStyle(isRightToLeft: isRightToLeft)
        // CoreText sees one line of the paragraph, so it is told the levels that the text has there. Its attribute for
        // writing directions loses the order of digits at the start of a line; the characters for overrides do not.
        let baseLevel = isRightToLeft ? 1 : 0
        var openOverrides = 0
        for run in runs {
            let text = Self.glyphText(run)
            guard !text.isEmpty else { continue }
            let style = run.style
            var controls = ""
            if let level = style.bidiLevel {
                let wanted = max(0, Int(level) - baseLevel) + 1
                controls = String(repeating: "\u{202C}", count: max(0, openOverrides - wanted))
                for depth in min(openOverrides, wanted)..<wanted {
                    controls += (baseLevel + depth).isMultiple(of: 2) ? "\u{202D}" : "\u{202E}"
                }
                openOverrides = wanted
            }
            var size = (style.fontSize ?? Self.defaultFontSize) * fontScale
            let shift = size * (style.baselineOffsetPercent ?? 0) / 100
            if shift != 0 { size *= 2.0 / 3.0 }
            let foreground = cgColor(run.hyperlink == nil ? (style.color ?? .scheme(.text1)) : .scheme(.hyperlink))
            let decoration = RunDecoration(
                underline: style.isUnderlined == true || run.hyperlink != nil,
                strikethrough: style.isStrikethrough == true,
                highlightColor: style.highlightColor.map(cgColor),
                color: foreground,
                fontSize: size,
                baselineShift: shift,
                hyperlink: run.hyperlink
            )
            let textFont = OfficeTextFont.resolve(style, theme: theme, usesMajor: major)
            let segments = textFont.faces(of: text, language: style.language).flatMap { part in
                part.face == nil ? Self.scriptSegments(part.text).map { ($0.0, $0.1, nil) } : [(part.text, false, part.face)]
            }
            for (segment, isEastAsian, face) in segments {
                let natural = face.map { CoreTextFontCache.shaped($0, for: textFont, size: CGFloat(size)) }
                    ?? font(for: style, eastAsian: isEastAsian, size: size, major: major)
                let resolved = CoreTextFontCache.stretched(natural, by: style.characterScale ?? 1)
                var attributes: [NSAttributedString.Key: Any] = [
                    NSAttributedString.Key(kCTFontAttributeName as String): resolved.font,
                    NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraphStyle,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): foreground,
                    Self.decorationKey: decoration
                ]
                if face == nil {
                    // Office kerns and joins letters only on request, and lines were broken without either.
                    attributes[NSAttributedString.Key(kCTKernAttributeName as String)] = (style.characterSpacing ?? 0) * fontScale
                    attributes[NSAttributedString.Key(kCTLigatureAttributeName as String)] = 0
                }
                if resolved.syntheticBold {
                    attributes[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = -3.0
                    attributes[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = foreground
                }
                result.append(NSAttributedString(string: controls + segment, attributes: attributes))
                controls = ""
            }
        }
        return result
    }

    /// CoreText finds the glyphs of a picture font only where the font has them, so its signs go back there.
    private static func glyphText(_ run: TextRun) -> String {
        let text = run.shownText
        guard let font = run.style.fonts.latin?.lowercased(), SymbolFont.isPictureFont(font) else { return text }
        guard OfficeFontRegistry.shared.resolveCustomFont(family: font, bold: false, italic: false) != nil
            || OfficeFontRegistry.shared.installedFont(family: font, bold: false, italic: false) != nil else {
            return SymbolFont.widespread(text, font: font)
        }
        return String(String.UnicodeScalarView(text.unicodeScalars.map { sign in
            SymbolFont.fonts(with: sign).first { $0.font == font }.flatMap { Unicode.Scalar($0.place) } ?? sign
        }))
    }

    private func makeBulletLine(
        _ text: String,
        bullet: BulletStyle,
        style: TextStyle,
        size: Double,
        major: Bool,
        isRightToLeft: Bool
    ) -> CTLine {
        var bulletStyle = style
        bulletStyle.isUnderlined = false
        bulletStyle.isStrikethrough = false
        bulletStyle.highlightColor = nil
        bulletStyle.baselineOffsetPercent = nil
        if case .character(_, let fontName?) = bullet {
            bulletStyle.fonts = FontSet(latin: fontName, eastAsian: style.fonts.eastAsian)
        }
        bulletStyle.fontSize = size
        let attributed = attributedString([TextRun(text, style: bulletStyle)], fontScale: 1, major: major, isRightToLeft: isRightToLeft)
        return CTLineCreateWithAttributedString(attributed)
    }

    /// Without one, the first letter would decide about the direction.
    private static func paragraphStyle(isRightToLeft: Bool) -> CTParagraphStyle {
        var direction: CTWritingDirection = isRightToLeft ? .rightToLeft : .leftToRight
        return withUnsafePointer(to: &direction) { value in
            var setting = CTParagraphStyleSetting(
                spec: .baseWritingDirection, valueSize: MemoryLayout<CTWritingDirection>.size, value: value
            )
            return CTParagraphStyleCreate(&setting, 1)
        }
    }

    private func cgColor(_ color: OfficeColor) -> CGColor {
        let c = theme.resolveRGBA(color)
        return CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
    }

    // MARK: - Vertical (East Asian) text

    private func drawVertical(_ body: TextBody, in rect: CGRect, major: Bool) {
        let combined = NSMutableAttributedString()
        for (index, paragraph) in body.paragraphs.enumerated() {
            if index > 0 { combined.append(NSAttributedString(string: "\n")) }
            let runs = paragraph.runs.map { run -> TextRun in
                if case .lineBreak = run.content { return TextRun("\u{2028}", style: run.style) }
                return run
            }
            combined.append(attributedString(runs, fontScale: 1, major: major))
        }
        guard combined.length > 0 else { return }
        combined.addAttribute(
            NSAttributedString.Key(kCTVerticalFormsAttributeName as String),
            value: true,
            range: NSRange(location: 0, length: combined.length)
        )
        let framesetter = CTFramesetterCreateWithAttributedString(combined)
        let path = CGPath(rect: CGRect(origin: .zero, size: rect.size), transform: nil)
        let attributes = [kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue] as CFDictionary
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, attributes)

        let savedMatrix = context.textMatrix
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        CTFrameDraw(frame, context)
        context.restoreGState()
        context.textMatrix = savedMatrix
    }

    // MARK: - Fonts

    private func font(
        for style: TextStyle,
        eastAsian: Bool,
        size: Double,
        major: Bool
    ) -> CoreTextFontCache.ResolvedCTFont {
        guard eastAsian else {
            let font = OfficeTextFont.resolve(style, theme: theme, usesMajor: major)
            return CoreTextFontCache.latin(font, size: CGFloat(size))
        }
        let themeSet = major ? theme.fonts.major : theme.fonts.minor
        let script = Self.scriptTag(for: style.language)
        let resolvedEA = theme.fonts.resolvedEastAsian(major: major, language: style.language)
        let rawCandidates = [style.fonts.eastAsian, themeSet.eastAsian, resolvedEA]
        let fallback = switch script {
        case "Hans": "PingFang SC"
        case "Hant": "PingFang TC"
        case "Hang": "Apple SD Gothic Neo"
        default: "Hiragino Sans"
        }

        let resolvedCandidates = rawCandidates.map { candidate in
            candidate.map { resolveThemeReference($0, language: style.language) }
        }
        return CoreTextFontCache.resolve(
            candidates: resolvedCandidates,
            fallback: fallback,
            size: CGFloat(size),
            bold: style.isBold == true,
            italic: style.isItalic == true
        )
    }

    private func resolveThemeReference(_ name: String, language: String?) -> String {
        guard name.hasPrefix("+mj") || name.hasPrefix("+mn") else { return name }
        if let resolved = theme.fonts.resolveTypefaceToken(name, language: language), !resolved.isEmpty {
            return resolved
        }
        return "Hiragino Sans"
    }

    private static func scriptTag(for language: String?) -> String {
        guard let language = language?.lowercased() else { return "Jpan" }
        if language.contains("hant") || language.contains("tw") || language.contains("hk") || language.contains("mo") {
            return "Hant"
        }
        if language.hasPrefix("zh") { return "Hans" }
        if language.hasPrefix("ko") { return "Hang" }
        return "Jpan"
    }

    private static func scriptSegments(_ text: String) -> [(String, Bool)] {
        var segments: [(String, Bool)] = []
        var current = ""
        var currentIsEastAsian = false
        for character in text {
            let isEA = isEastAsian(character)
            if !current.isEmpty, isEA != currentIsEastAsian {
                segments.append((current, currentIsEastAsian))
                current = ""
            }
            currentIsEastAsian = isEA
            current.append(character)
        }
        if !current.isEmpty { segments.append((current, currentIsEastAsian)) }
        return segments
    }

    private static func isEastAsian(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first?.value else { return false }
        switch scalar {
        case 0x1100...0x11FF, 0x2E80...0x9FFF, 0xA960...0xA97F, 0xAC00...0xD7FF,
             0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFFEF, 0x20000...0x3FFFF:
            return true
        default:
            return false
        }
    }
}
#endif
