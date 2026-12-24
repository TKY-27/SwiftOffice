import Foundation
import SwiftOfficeCore

// MARK: - Wrapped Text with Kinsoku Rules

extension SoftwarePagePainter {
    func paintTextBody(
        _ body: TextBody,
        in frame: CanvasRect,
        usesMajorFont: Bool,
        into canvas: inout SoftwareCanvas
    ) {
        let box = CanvasRect(
            x: frame.x + body.insets.leading.points,
            y: frame.y + body.insets.top.points,
            width: max(1.0, frame.width - body.insets.leading.points - body.insets.trailing.points),
            height: max(1.0, frame.height - body.insets.top.points - body.insets.bottom.points)
        )

        canvas.saveState()
        switch body.direction {
        case .horizontal:
            paintHorizontalText(body, in: box, usesMajorFont: usesMajorFont, into: &canvas)
        case .rotate90:
            canvas.translateBy(x: box.x + box.width, y: box.y)
            canvas.rotate(byDegrees: 90.0)
            paintHorizontalText(
                body,
                in: CanvasRect(x: 0, y: 0, width: box.height, height: box.width),
                usesMajorFont: usesMajorFont,
                into: &canvas
            )
        case .rotate270:
            canvas.translateBy(x: box.x, y: box.y + box.height)
            canvas.rotate(byDegrees: -90.0)
            paintHorizontalText(
                body,
                in: CanvasRect(x: 0, y: 0, width: box.height, height: box.width),
                usesMajorFont: usesMajorFont,
                into: &canvas
            )
        case .eastAsianVertical, .stacked:
            paintVerticalText(body, in: box, usesMajorFont: usesMajorFont, into: &canvas)
        }
        canvas.restoreState()
    }

    private func paintHorizontalText(
        _ body: TextBody,
        in rect: CanvasRect,
        usesMajorFont: Bool,
        into canvas: inout SoftwareCanvas
    ) {
        let columns = max(1, body.columnCount)
        let spacing = body.columnSpacing.points
        let colWidth = max(1.0, (rect.width - spacing * Double(columns - 1)) / Double(columns))

        var (fontScale, lineReduction) = (1.0, 0.0)
        if case .shrinkText(let scalePct, let redPct) = body.autofit {
            fontScale = Double(min(max(scalePct, 1), 100)) / 100.0
            lineReduction = Double(min(max(redPct, 0), 90)) / 100.0
        }

        let lines = layoutFittedLines(
            body: body,
            colWidth: colWidth,
            maxHeight: rect.height * Double(columns),
            usesMajorFont: usesMajorFont,
            fontScale: &fontScale,
            lineReduction: &lineReduction
        )

        let totalH = Self.stackedHeight(of: lines)
        var curY: Double = if columns > 1 {
            0.0
        } else {
            switch body.verticalAnchor {
            case .top: 0.0
            case .middle: (rect.height - totalH) * 0.5
            case .bottom: rect.height - totalH
            }
        }

        var col = 0
        for line in lines {
            if columns > 1, col < columns - 1, curY > 0,
               curY + line.spacingBefore + line.lineHeightPoints > rect.height {
                col += 1
                curY = 0.0
            }
            curY += line.spacingBefore
            let originX = rect.x + Double(col) * (colWidth + spacing)
            let baselineY = rect.y + curY + line.lineHeightPoints * 0.5 + line.maxFontSize * 0.33
            paintLaidOutLine(
                line,
                originX: originX,
                baselineY: baselineY,
                fontScale: fontScale,
                usesMajorFont: usesMajorFont,
                into: &canvas
            )
            curY += line.lineHeightPoints + line.spacingAfter
        }
    }

    private func layoutFittedLines(
        body: TextBody,
        colWidth: Double,
        maxHeight: Double,
        usesMajorFont: Bool,
        fontScale: inout Double,
        lineReduction: inout Double
    ) -> [KinsokuLaidOutLine] {
        func layout() -> [KinsokuLaidOutLine] {
            KinsokuTextLayout.layoutLines(
                body: body, columnWidthPoints: colWidth, fontScale: fontScale, lineReduction: lineReduction,
                theme: theme, usesMajorFont: usesMajorFont
            )
        }

        var lines = layout()

        let shouldAutoShrink: Bool
        switch body.autofit {
        case .shrinkText:
            shouldAutoShrink = true
        default:
            shouldAutoShrink = false
        }

        if shouldAutoShrink {
            var attempts = 0
            while Self.stackedHeight(of: lines) > maxHeight, attempts < 12, fontScale > 0.25 {
                fontScale *= 0.9
                lineReduction = min(lineReduction + 0.02, 0.2)
                lines = layout()
                attempts += 1
            }
        }
        return lines
    }

    private func paintLaidOutLine(
        _ line: KinsokuLaidOutLine,
        originX: Double,
        baselineY: Double,
        fontScale: Double,
        usesMajorFont: Bool,
        into canvas: inout SoftwareCanvas
    ) {
        if !line.bullet.isEmpty {
            var cursorX = originX + line.bulletOffsetPoints
            for span in line.visualBullet {
                cursorX += paintSpan(
                    span,
                    atX: cursorX,
                    baselineY: baselineY,
                    fontScale: fontScale,
                    usesMajorFont: usesMajorFont,
                    into: &canvas
                )
            }
        }
        guard !line.spans.isEmpty else { return }

        let slack = line.availableWidthPoints - line.textWidthPoints
        var cursorX = originX + line.indentPoints
        switch line.alignment {
        case .center:
            cursorX += slack * 0.5
        case .trailing:
            cursorX += slack
        case .leading, .justified, .distributed:
            break
        }

        for span in line.visualSpans {
            cursorX += paintSpan(
                span,
                atX: cursorX,
                baselineY: baselineY,
                fontScale: fontScale,
                usesMajorFont: usesMajorFont,
                into: &canvas
            )
        }
    }

    private static let verticalRotatedCJKChars: Set<Character> = [
        "\u{30FC}", "\u{301C}", "\u{FF5E}", "\u{2014}", "\u{2013}", "\u{2015}",
        "\u{2026}", "\u{2025}",
        "「", "」", "『", "』", "（", "）", "【", "】",
        "〈", "〉", "《", "》", "〔", "〕", "［", "］", "｛", "｝"
    ]

    static func shouldRotateClockwiseInEastAsianVertical(_ ch: Character) -> Bool {
        if verticalRotatedCJKChars.contains(ch) {
            return true
        }
        return ch.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value <= 0x024F }
    }

    private func paintVerticalText(
        _ body: TextBody,
        in rect: CanvasRect,
        usesMajorFont: Bool,
        into canvas: inout SoftwareCanvas
    ) {
        let isEastAsianVert = body.direction == .eastAsianVertical
        var fontScale = 1.0
        if case .shrinkText(let pct, _) = body.autofit {
            fontScale = Double(min(max(pct, 25), 100)) / 100.0
        }
        var right = rect.x + rect.width
        for paragraph in body.paragraphs {
            let em = max(1.0, (paragraph.runs.compactMap(\.style.fontSize).max() ?? 18.0) * fontScale)
            let advance = em * max(0.5, paragraph.style.lineSpacingMultiple ?? 1.2)
            var curY = rect.y
            right -= (paragraph.style.spacingBefore ?? 0.0) * fontScale

            for run in paragraph.runs {
                let size = max(1.0, (run.style.fontSize ?? 18.0) * fontScale)
                let tracking = (run.style.characterSpacing ?? 0.0) * fontScale
                for ch in run.plainText {
                    let rotateCW = isEastAsianVert && Self.shouldRotateClockwiseInEastAsianVertical(ch)
                    let chW = measureGrapheme(
                        ch, style: run.style, fontSize: size, fontScale: fontScale, usesMajorFont: usesMajorFont
                    )
                    let rawW = max(0.0, chW - tracking)
                    let isASCIIOrLatin = ch.unicodeScalars.allSatisfy { $0.value <= 0x024F }
                    let flowAdvance = rotateCW ? (isASCIIOrLatin ? max(size * 0.25, rawW) : max(size, rawW)) : size
                    if ch.isNewline || (body.wrapsText && curY > rect.y && curY + flowAdvance > rect.maxY) {
                        right -= advance
                        curY = rect.y
                    }
                    if ch.isNewline { continue }
                    let span = KinsokuStyledSpan(
                        text: String(ch), style: run.style, hyperlink: run.hyperlink, fontSize: size, widthPoints: chW
                    )
                    let cx = right - em * 0.5
                    if rotateCW {
                        canvas.saveState()
                        canvas.translateBy(x: cx - size * 0.33, y: curY)
                        canvas.rotate(byDegrees: 90.0)
                        _ = paintSpan(
                            span,
                            atX: 0.0,
                            baselineY: 0.0,
                            fontScale: fontScale,
                            usesMajorFont: usesMajorFont,
                            into: &canvas
                        )
                        canvas.restoreState()
                    } else {
                        _ = paintSpan(
                            span,
                            atX: cx - chW * 0.5,
                            baselineY: curY + size * 0.85,
                            fontScale: fontScale,
                            usesMajorFont: usesMajorFont,
                            into: &canvas
                        )
                    }
                    curY += flowAdvance + tracking
                }
            }
            right -= advance + (paragraph.style.spacingAfter ?? 0.0) * fontScale
        }
    }

    private func splitIntoScriptSubruns(
        _ text: String,
        style: TextStyle,
        usesMajorFont: Bool
    ) -> [(text: String, family: String?)] {
        var subruns: [(text: String, family: String?)] = []
        for ch in text {
            let fam = resolveFontFamily(for: ch, style: style, usesMajorFont: usesMajorFont)
            if let lastIdx = subruns.indices.last, subruns[lastIdx].family == fam {
                subruns[lastIdx].text.append(ch)
            } else {
                subruns.append((String(ch), fam))
            }
        }
        return subruns
    }

    @discardableResult
    private func paintSpan(
        _ span: KinsokuStyledSpan,
        atX startX: Double,
        baselineY rawBaselineY: Double,
        fontScale: Double,
        usesMajorFont: Bool,
        into canvas: inout SoftwareCanvas
    ) -> Double {
        guard !span.text.isEmpty else { return 0.0 }
        if let (plain, scale) = span.unstretched {
            canvas.saveState()
            canvas.translateBy(x: startX, y: 0)
            canvas.scaleBy(x: scale, y: 1)
            paintSpan(plain, atX: 0, baselineY: rawBaselineY, fontScale: fontScale, usesMajorFont: usesMajorFont, into: &canvas)
            canvas.restoreState()
            return span.widthPoints
        }
        let style = span.style
        var renderSize = span.fontSize
        let baselineShift = renderSize * (style.baselineOffsetPercent ?? 0.0) / 100.0
        if baselineShift != 0.0 { renderSize *= OfficeTextFont.raisedTextScale }
        let baselineY = rawBaselineY - baselineShift

        let tracking = (style.characterSpacing ?? 0.0) * fontScale
        let estWidth = max(1.0, span.widthPoints)

        if let hl = style.highlightColor {
            let hlColor = resolveCanvasColor(hl)
            if hlColor.a > 0 {
                let hlRect = CanvasRect(
                    x: startX, y: baselineY - renderSize * 0.82, width: estWidth, height: renderSize * 1.05
                )
                canvas.fillRect(hlRect, color: hlColor)
            }
        }

        let fgSlideColor = span.hyperlink != nil ? .scheme(.hyperlink) : (style.color ?? .scheme(.text1))
        let fg = resolveCanvasColor(fgSlideColor)
        let isBold = style.isBold == true
        let isItalic = style.isItalic == true

        var cursorX = startX
        if span.needsShaping {
            let font = OfficeTextFont.resolve(style, theme: theme, usesMajor: usesMajorFont)
            for piece in span.pieces {
                for chunk in PDFFontEmbedder.chunks(of: piece.text, context: piece.context, language: style.language, font: font) {
                    canvas.drawChunk(
                        chunk, font: font, at: CanvasPoint(x: cursorX, y: baselineY), fontSize: renderSize,
                        tracking: tracking, color: fg
                    )
                    cursorX += chunk.advanceFactorSum * renderSize + Double(chunk.characterCount) * tracking
                }
                cursorX += piece.extraAdvance
            }
        } else if tracking == 0.0 && span.extraAdvances.isEmpty {
            cursorX = paintUntrackedSubruns(
                span: span,
                startX: startX,
                baselineY: baselineY,
                renderSize: renderSize,
                usesMajorFont: usesMajorFont,
                color: fg,
                into: &canvas
            )
        } else {
            for (index, ch) in span.text.enumerated() {
                let chStr = String(ch)
                let fam = resolveFontFamily(for: ch, style: style, usesMajorFont: usesMajorFont)
                canvas.drawText(
                    chStr,
                    at: CanvasPoint(x: cursorX, y: baselineY),
                    fontSize: renderSize,
                    fontFamily: fam,
                    color: fg,
                    bold: isBold,
                    italic: isItalic,
                    isBaselineOrigin: true
                )
                let adv = SoftwareCanvas.measureTextWidthStatic(
                    chStr, fontSize: renderSize, fontFamily: fam, bold: isBold, italic: isItalic
                )
                let extra = index < span.extraAdvances.count ? span.extraAdvances[index] : 0.0
                cursorX += max(0.0, adv + tracking + extra)
            }
        }

        let spanAdv = max(span.widthPoints, cursorX - startX)
        appendTextDecorations(
            style: style,
            hasHyperlink: span.hyperlink != nil,
            startX: startX,
            baselineY: baselineY,
            renderSize: renderSize,
            spanAdv: spanAdv,
            color: fg,
            into: &canvas
        )
        return spanAdv
    }

    private func paintUntrackedSubruns(
        span: KinsokuStyledSpan,
        startX: Double,
        baselineY: Double,
        renderSize: Double,
        usesMajorFont: Bool,
        color fg: CanvasRGBA,
        into canvas: inout SoftwareCanvas
    ) -> Double {
        let style = span.style
        let isBold = style.isBold == true
        let isItalic = style.isItalic == true
        let subruns = splitIntoScriptSubruns(span.text, style: style, usesMajorFont: usesMajorFont)
        if subruns.count <= 1 {
            canvas.drawText(
                span.text,
                at: CanvasPoint(x: startX, y: baselineY),
                fontSize: renderSize,
                fontFamily: subruns.first?.family,
                color: fg,
                bold: isBold,
                italic: isItalic,
                isBaselineOrigin: true
            )
            return startX + span.widthPoints
        }
        var cursorX = startX
        for sub in subruns {
            canvas.drawText(
                sub.text,
                at: CanvasPoint(x: cursorX, y: baselineY),
                fontSize: renderSize,
                fontFamily: sub.family,
                color: fg,
                bold: isBold,
                italic: isItalic,
                isBaselineOrigin: true
            )
            cursorX += SoftwareCanvas.measureTextWidthStatic(
                sub.text,
                fontSize: renderSize,
                fontFamily: sub.family,
                bold: isBold,
                italic: isItalic
            )
        }
        return cursorX
    }

    private func appendTextDecorations(
        style: TextStyle,
        hasHyperlink: Bool,
        startX: Double,
        baselineY: Double,
        renderSize: Double,
        spanAdv: Double,
        color: CanvasRGBA,
        into canvas: inout SoftwareCanvas
    ) {
        guard color.a > 0 else { return }
        let lines = TextLineBar.bars(
            underline: style.isUnderlined == true || hasHyperlink, strikethrough: style.isStrikethrough == true, fontSize: renderSize
        )
        for line in lines {
            canvas.fillRect(CanvasRect(x: startX, y: baselineY + line.offset, width: spanAdv, height: line.thickness), color: color)
        }
    }

    private func measureGrapheme(
        _ ch: Character,
        style: TextStyle,
        fontSize: Double,
        fontScale: Double,
        usesMajorFont: Bool
    ) -> Double {
        OfficeTextFont.resolve(style, theme: theme, usesMajor: usesMajorFont)
            .advance(ch, style: style, fontSize: fontSize, fontScale: fontScale)
    }

    private func resolveFontFamily(for ch: Character, style: TextStyle, usesMajorFont: Bool) -> String? {
        let defaults = usesMajorFont ? theme.fonts.major : theme.fonts.minor
        let themeEA = theme.fonts.resolvedEastAsian(major: usesMajorFont, language: style.language)
        let primary = HeuristicTextMeasurer.isCJKOrFullwidthCharacter(ch)
            ? (style.fonts.eastAsian ?? themeEA)
            : (style.fonts.latin ?? defaults.latin)
        let raw = primary ?? style.fonts.latin ?? defaults.latin ?? style.fonts.eastAsian ?? themeEA
        return theme.fonts.resolveTypefaceToken(raw, language: style.language)
    }

    private static func stackedHeight(of lines: [KinsokuLaidOutLine]) -> Double {
        lines.reduce(0.0) { $0 + $1.spacingBefore + $1.lineHeightPoints + $1.spacingAfter }
    }
}
