import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
#if canImport(CoreText)
import CoreText
#endif

// MARK: - Paragraph & Inline Layout State

struct WordPendingTabStop {
    let stop: WordTabStop
    let startAdvance: Double
}

struct WordParagraphLayoutState {
    let usableWidth: Double
    let fullColumnWidth: Double
    let maxColumnHeight: Double
    let indent: Double
    let pointSize: Double
    let effectiveAlignment: WordAlignment?
    let effectiveRTL: Bool
    let defaultStyle: TextStyle
    let lineSpacing: Double
    let lineSpacingRule: WordLineSpacingRule
    let markerText: String?

    var lineColumns: [WordColumn] = []
    var line: WordLine
    var firstLine = true
    var pendingTab: WordPendingTabStop?
    var runs: [TextRun] = []

    init(
        usableWidth: Double,
        fullColumnWidth: Double,
        maxColumnHeight: Double,
        firstIndent: Double,
        indent: Double,
        pointSize: Double,
        effectiveAlignment: WordAlignment?,
        effectiveRTL: Bool,
        defaultStyle: TextStyle,
        lineSpacing: Double,
        lineSpacingRule: WordLineSpacingRule,
        markerText: String?
    ) {
        self.usableWidth = usableWidth
        self.fullColumnWidth = fullColumnWidth
        self.maxColumnHeight = maxColumnHeight
        self.indent = indent
        self.pointSize = pointSize
        self.effectiveAlignment = effectiveAlignment
        self.effectiveRTL = effectiveRTL
        self.defaultStyle = defaultStyle
        self.lineSpacing = lineSpacing
        self.lineSpacingRule = lineSpacingRule
        self.markerText = markerText
        self.line = WordLine(left: firstIndent)
    }

    mutating func finishLine(justified: Bool = false) {
        pendingTab = nil
        let column = line.column(
            width: usableWidth,
            maxHeight: maxColumnHeight,
            alignment: effectiveAlignment,
            justify: justified,
            isRightToLeft: effectiveRTL,
            style: defaultStyle,
            lineSpacing: lineSpacing,
            lineSpacingRule: lineSpacingRule,
            marker: firstLine ? markerText : nil
        )
        lineColumns.append(column)
        line = WordLine(left: indent)
        firstLine = false
    }

    mutating func appendLeader(stop: WordTabStop, fromAdvance: Double, width tabWidth: Double) {
        guard stop.leader != .none, tabWidth >= 4 else {
            line.advance = fromAdvance + tabWidth
            return
        }
        let leaderChar: String = switch stop.leader {
        case .dot: "."
        case .hyphen: "-"
        case .underscore: "_"
        case .none: " "
        }
        let charWidth = max(2.5, (defaultStyle.fontSize ?? 11) * 0.32)
        let count = max(1, Int((tabWidth - 2) / charWidth))
        let textH = (defaultStyle.fontSize ?? 11) * 1.2
        let tabFrame = SlideFrame.pt(x: fromAdvance, y: 0, width: tabWidth, height: textH)
        var leaderBody = TextBody(
            String(repeating: leaderChar, count: count),
            style: defaultStyle,
            insets: .zero
        )
        leaderBody.wrapsText = false
        line.append(.textBox(TextBox(leaderBody, frame: tabFrame)), frame: tabFrame)
    }

    mutating func flushRuns() {
        if let pending = pendingTab {
            pendingTab = nil
            flushPendingTab(pending)
            return
        }
        guard !runs.isEmpty else { return }
        var text = WordTypesetter(runs)
        var pStyle = ParagraphStyle()
        pStyle.isRightToLeft = effectiveRTL
        while !text.finished {
            let space = usableWidth - line.left - line.advance
            if space < 1 && !line.isEmpty { finishLine(); continue }
            let piece = text.take(width: max(1, space))
            let natural = min(maxColumnHeight, max(piece.height, 1))
            let frame = SlideFrame.pt(x: line.advance, y: 0, width: piece.width, height: natural)
            var body = TextBody(
                paragraphs: [TextParagraph(runs: piece.runs, style: pStyle)],
                insets: .zero,
                wrapsText: false
            )
            if piece.height > maxColumnHeight { body.autofit = .shrinkText() }
            line.append(.textBox(TextBox(body, frame: frame)), frame: frame)
            if !text.finished { finishLine(justified: true) }
        }
        runs.removeAll(keepingCapacity: true)
    }

    private mutating func flushPendingTab(_ pending: WordPendingTabStop) {
        guard !runs.isEmpty else {
            let targetAdv = min(usableWidth - line.left, max(pending.startAdvance, pending.stop.positionPt - line.left))
            appendLeader(stop: pending.stop, fromAdvance: pending.startAdvance, width: max(0, targetAdv - pending.startAdvance))
            return
        }
        let fullAvailable = max(1, usableWidth - line.left)
        var ts = WordTypesetter(runs)
        let piece = ts.take(width: fullAvailable)
        let desiredX: Double
        switch pending.stop.alignment {
        case .left:
            desiredX = pending.stop.positionPt
        case .right:
            desiredX = pending.stop.positionPt - piece.width
        case .center:
            desiredX = pending.stop.positionPt - piece.width / 2
        case .decimal:
            let fullStr = runs.map(\.plainText).joined()
            if let dotRange = fullStr.range(of: ".") {
                let prefix = String(fullStr[..<dotRange.lowerBound])
                let prefixStyle = runs.first?.style ?? defaultStyle
                var prefixTs = WordTypesetter([TextRun(prefix, style: prefixStyle)])
                let prefixW = prefix.isEmpty ? 0 : prefixTs.take(width: fullAvailable).width
                desiredX = pending.stop.positionPt - prefixW
            } else {
                desiredX = pending.stop.positionPt - piece.width
            }
        }
        let maxStartAdv = max(pending.startAdvance, usableWidth - line.left - piece.width)
        let targetAdv = min(maxStartAdv, max(pending.startAdvance, desiredX - line.left))
        appendLeader(stop: pending.stop, fromAdvance: pending.startAdvance, width: max(0, targetAdv - pending.startAdvance))

        let natural = min(maxColumnHeight, max(piece.height, 1))
        let frame = SlideFrame.pt(x: line.advance, y: 0, width: piece.width, height: natural)
        var pStyle = ParagraphStyle()
        pStyle.isRightToLeft = effectiveRTL
        let body = TextBody(
            paragraphs: [TextParagraph(runs: piece.runs, style: pStyle)],
            insets: .zero,
            wrapsText: false
        )
        line.append(.textBox(TextBox(body, frame: frame)), frame: frame)
        if !ts.finished {
            finishLine(justified: false)
            while !ts.finished {
                let space = usableWidth - line.left - line.advance
                let nextPiece = ts.take(width: max(1, space))
                let nH = min(maxColumnHeight, max(nextPiece.height, 1))
                let nFrame = SlideFrame.pt(x: line.advance, y: 0, width: nextPiece.width, height: nH)
                let nBody = TextBody(
                    paragraphs: [TextParagraph(runs: nextPiece.runs, style: pStyle)],
                    insets: .zero,
                    wrapsText: false
                )
                line.append(.textBox(TextBox(nBody, frame: nFrame)), frame: nFrame)
                if !ts.finished { finishLine(justified: true) }
            }
        }
        runs.removeAll(keepingCapacity: true)
    }
}

// MARK: - Baseline-Accurate WordLine, Style Inheritance & Typesetter

struct WordLine {
    let left: Double
    var backgroundElements: [SlideElement] = []
    var elements: [SlideElement] = []
    var elementBottomOffsets: [Double] = []
    var fixedElements: [SlideElement] = []
    var footnoteIDs: [Int] = []
    var advance = 0.0
    var height = 0.0
    var ascentHeight = 0.0
    var extraDescent = 0.0
    var hasMultiLayerItems = false

    var isEmpty: Bool {
        elements.isEmpty && fixedElements.isEmpty && backgroundElements.isEmpty
    }

    mutating func append(_ element: SlideElement, frame: SlideFrame) {
        elements.append(element)
        elementBottomOffsets.append(0)
        advance += frame.width.points
        height = max(height, frame.height.points)
        ascentHeight = max(ascentHeight, frame.height.points)
    }

    mutating func appendPositioned(_ element: SlideElement, bottomOffset: Double) {
        elements.append(element)
        elementBottomOffsets.append(bottomOffset)
        hasMultiLayerItems = true
    }

    mutating func appendMathBox(_ box: OMMLMathBox, textDescent: Double) {
        let positioned = box.translated(dx: advance, dy: 0)
        for el in positioned {
            guard let frame = el.frame else { continue }
            let aboveNormalBottom = textDescent + (box.ascent - frame.y.points - frame.height.points)
            elements.append(el)
            elementBottomOffsets.append(aboveNormalBottom)
        }
        advance += box.width
        ascentHeight = max(ascentHeight, box.ascent + textDescent)
        extraDescent = max(extraDescent, max(0, box.descent - textDescent))
        height = max(height, ascentHeight + extraDescent)
        hasMultiLayerItems = true
    }

    func column(
        width: Double,
        maxHeight: Double,
        alignment: WordAlignment?,
        justify: Bool,
        isRightToLeft: Bool,
        style: TextStyle,
        lineSpacing: Double,
        lineSpacingRule: WordLineSpacingRule,
        marker: String?
    ) -> WordColumn {
        let textHeight = (style.fontSize ?? 11) * 1.2
        let contentHeight = max(height, ascentHeight + extraDescent)
        let computedLineH: Double
        switch lineSpacingRule {
        case .multiple:
            computedLineH = max(contentHeight, textHeight * lineSpacing)
        case .exact:
            computedLineH = max(1, lineSpacing)
        case .atLeast:
            computedLineH = max(contentHeight, max(textHeight, lineSpacing))
        }
        let h = min(maxHeight, computedLineH)
        let padding = max(0, width - left - advance)
        let offset = alignment == .center ? padding / 2 : (alignment == .right ? padding : 0)
        var result = WordColumn(backgroundElements: backgroundElements, footnoteIDs: footnoteIDs, height: h)
        if let marker {
            let body = TextBody(marker, style: style, alignment: .trailing, insets: .zero)
            let frame = SlideFrame.pt(
                x: max(0, left - 36),
                y: h - extraDescent - textHeight,
                width: max(1, min(left, 36) - 4),
                height: textHeight
            )
            result.elements.append(.textBox(TextBox(body, frame: frame)))
        }
        for (idx, var element) in elements.enumerated() {
            guard var box = element.frame else { continue }
            let bottomOffset = idx < elementBottomOffsets.count ? elementBottomOffsets[idx] : 0
            box.x += .pt(left + offset)
            if elements.count == 1, !hasMultiLayerItems, bottomOffset == 0, case .textBox(var text) = element {
                box.height = .pt(h)
                text.text.paragraphs[0].style.isRightToLeft = isRightToLeft
                if alignment == .justify, justify {
                    box.width = .pt(width - left)
                    text.text.paragraphs[0].style.alignment = .distributed
                }
                element = .textBox(text)
            } else {
                box.y = .pt(h - extraDescent - bottomOffset - box.height.points)
            }
            element.frame = box
            result.elements.append(element)
        }
        result.elements += fixedElements
        return result
    }
}

enum WordStyleCascadeHelper {
    static func applyStyleDefinition(_ def: WordResolvedStyle, into base: inout TextStyle) {
        if let sz = def.fontSize { base.fontSize = sz }
        if let b = def.bold { base.isBold = b }
        if let i = def.italic { base.isItalic = i }
        if let u = def.underline { base.isUnderlined = u }
        if let s = def.strikethrough { base.isStrikethrough = s }
        if let c = def.color { base.color = .hex(c) }
        if let hl = def.highlightColor { base.highlight = .hex(hl) }
        if let sp = def.characterSpacing { base.characterSpacingPoints = sp }
        if def.fontName != nil || def.eastAsianFontName != nil || def.complexScriptFontName != nil {
            let latin = def.fontName ?? base.fonts.latin
            let ea = def.eastAsianFontName ?? base.fonts.eastAsian ?? latin
            let cs = def.complexScriptFontName ?? base.fonts.complexScript ?? latin
            base.fonts = FontSet(latin: latin, eastAsian: ea, complexScript: cs)
        }
    }
}

extension WordParagraph {
    func renderStyle(resolvedStyles: WordResolvedStyleSheet, chain: [WordResolvedStyle]) -> TextStyle {
        var base: TextStyle
        let defSize = resolvedStyles.defaultFontSize
        switch style {
        case .title:
            base = TextStyle(fontSize: 28, isBold: true)
        case .heading(let level):
            let sizes = [16.0, 13, 12, 11, 11, 11, 11, 11, 11]
            base = TextStyle(fontSize: sizes[min(max(level, 1), sizes.count) - 1], isBold: true)
        case .normal, .custom:
            base = TextStyle(fontSize: defSize ?? 11)
        }

        if let fallbackFont = resolvedStyles.defaultFontName ?? resolvedStyles.defaultEastAsianFontName {
            let latin = resolvedStyles.defaultFontName ?? fallbackFont
            let ea = resolvedStyles.defaultEastAsianFontName ?? latin
            let cs = resolvedStyles.defaultComplexScriptFontName ?? latin
            base.fonts = FontSet(latin: latin, eastAsian: ea, complexScript: cs)
        }
        for def in chain {
            WordStyleCascadeHelper.applyStyleDefinition(def, into: &base)
        }
        return base
    }
}

extension WordRun {
    func renderStyle(inheriting paragraphBase: TextStyle, resolvedStyles: WordResolvedStyleSheet) -> TextStyle {
        var base = paragraphBase
        let charChain = format.styleID.map { resolvedStyles.styleChain(startingAt: $0) } ?? []
        for def in charChain {
            WordStyleCascadeHelper.applyStyleDefinition(def, into: &base)
        }
        let inheritedSmallCaps = charChain.compactMap(\.smallCaps).last ?? false
        let inheritedAllCaps = charChain.compactMap(\.allCaps).last ?? false
        let inheritedVertPos = charChain.compactMap(\.verticalPosition).last

        let f = format
        var size = min(1_638, max(1, f.fontSize ?? base.fontSize ?? 11))
        if (f.smallCaps || inheritedSmallCaps) && !(f.allCaps || inheritedAllCaps) {
            size = max(1, size * 0.85)
        }
        let vertPos = f.verticalPosition != .baseline ? f.verticalPosition : (inheritedVertPos ?? .baseline)
        let offset: Double? = switch vertPos {
        case .baseline: nil
        case .superscript: 35
        case .subscript: -20
        }
        let fonts = Self.resolveFonts(format: f, inheriting: base.fonts)
        return TextStyle(
            fontSize: offset == nil ? size : size * 0.7,
            isBold: f.bold || base.isBold == true,
            isItalic: f.italic || base.isItalic == true,
            isUnderlined: f.underline || base.isUnderlined == true || link != nil,
            isStrikethrough: f.strikethrough || base.isStrikethrough == true,
            color: f.color.map(SlideColor.hex) ?? (link != nil ? .scheme(.hlink) : base.color),
            highlight: f.highlightColor.map(SlideColor.hex) ?? base.highlight,
            fonts: fonts,
            characterSpacingPoints: f.characterSpacing ?? base.characterSpacingPoints,
            baselineOffsetPercent: offset
        )
    }

    private static func resolveFonts(format: WordRunFormat, inheriting base: FontSet) -> FontSet {
        guard format.fontName != nil
            || format.eastAsianFontName != nil
            || format.complexScriptFontName != nil else {
            return base
        }
        let latin = format.fontName ?? base.latin
        let ea = format.eastAsianFontName ?? base.eastAsian ?? latin
        let cs = format.complexScriptFontName ?? base.complexScript ?? latin
        return FontSet(latin: latin, eastAsian: ea, complexScript: cs)
    }
}

struct WordTypesetter {
    private let runs: [TextRun]
    private let text: NSString
    private var offset = 0
    private var index = 0
    private var runStart = 0
    #if canImport(CoreText)
    private let typesetter: CTTypesetter
    #else
    private var characters: [Character]
    private var charCursor = 0

    private static let lineStartProhibited: Set<Character> = [
        ")", "]", "}", "›", "»", "’", "”",
        "）", "］", "｝", "〉", "》", "」", "』", "】", "〕", "〗", "〘", "〙", "〛",
        ".", ",", ":", ";", "!", "?",
        "、", "。", "，", "．", "・", "：", "；", "？", "！", "‼", "⁇", "⁈", "⁉", "｡", "､", "･",
        "ー", "ｰ", "々", "セ", "ゝ", "ゞ", "ヽ", "ヾ", "‐", "゠", "–", "〜", "～",
        "ぁ", "ぃ", "ぅ", "ぇ", "ぉ", "っ", "ゃ", "ゅ", "ょ", "ゎ", "ゕ", "ゖ",
        "ァ", "ィ", "ゥ", "ェ", "ォ", "ッ", "ャ", "ュ", "ョ", "ヮ", "ヵ", "ヶ",
        "°", "′", "″", "℃", "%", "％", "‰"
    ]

    private static let lineEndProhibited: Set<Character> = [
        "(", "[", "{", "‹", "«", "‘", "“",
        "（", "［", "｛", "〈", "《", "「", "『", "【", "〔", "〖", "〙",
        "$", "¥", "£", "€", "￥", "＄"
    ]
    #endif

    var finished: Bool { offset >= text.length }

    init(_ runs: [TextRun]) {
        self.runs = runs
        let string = runs.map(\.plainText).joined()
        text = string as NSString
        #if canImport(CoreText)
        let body = TextBody(paragraphs: [TextParagraph(runs: runs)], insets: .zero)
        let attributed = CoreTextMeasurer.buildAttributedString(for: body, defaultFontSize: 11, isVertical: false)
        typesetter = CTTypesetterCreateWithAttributedString(attributed)
        #else
        characters = Array(string)
        #endif
    }

    mutating func take(width: Double) -> (runs: [TextRun], width: Double, height: Double) {
        #if canImport(CoreText)
        var length = CTTypesetterSuggestLineBreak(typesetter, offset, width)
        if length == 0 { length = text.rangeOfComposedCharacterSequence(at: offset).length }
        let line = CTTypesetterCreateLine(typesetter, CFRange(location: offset, length: length))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let advance = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        var height = Double(ascent + descent + leading)
        #else
        let measured = takeHeuristic(width: width)
        let length = measured.length
        let advance = measured.advance
        var height = measured.height
        #endif

        let limit = min(offset + length, text.length)
        var result: [TextRun] = []
        while index < runs.count, offset < limit {
            var run = runs[index]
            let end = runStart + run.plainText.utf16.count
            let next = min(limit, end)
            if next > offset {
                run.content = .text(text.substring(with: NSRange(location: offset, length: next - offset)))
                result.append(run)
                height = max(height, (run.style.fontSize ?? 11) * 1.2)
            }
            offset = next
            if offset == end {
                index += 1
                runStart = end
            }
        }
        return (result, min(width, max(1, advance)), height)
    }

    #if !canImport(CoreText)
    private mutating func takeHeuristic(width: Double) -> (length: Int, advance: Double, height: Double) {
        var charCount = 0
        var utf16Lengths: [Int] = []
        var advances: [Double] = []
        var cumulativeAdvance = 0.0
        var height = 0.0
        var runIndex = index
        var end = runStart + runs[runIndex].plainText.utf16.count
        var lastSpaceSlot: (count: Int, advance: Double)?

        while charCursor + charCount < characters.count {
            let ch = characters[charCursor + charCount]
            let chUTF16 = ch.utf16.count
            var utf16SoFar = utf16Lengths.reduce(0, +)
            while offset + utf16SoFar >= end, runIndex + 1 < runs.count {
                runIndex += 1
                end += runs[runIndex].plainText.utf16.count
            }
            let size = runs[runIndex].style.fontSize ?? 11
            let tracking = runs[runIndex].style.characterSpacingPoints ?? 0
            let delta = max(0, HeuristicTextMeasurer.characterWidthFactor(ch) * size + tracking)

            if charCount > 0 && cumulativeAdvance + delta > width {
                if let space = lastSpaceSlot, delta < size * 0.9 {
                    charCount = space.count
                    cumulativeAdvance = space.advance
                } else {
                    let nextCh = characters[charCursor + charCount]
                    let prevCh = characters[charCursor + charCount - 1]
                    if charCount > 1
                        && (Self.lineStartProhibited.contains(nextCh) || Self.lineEndProhibited.contains(prevCh)) {
                        charCount -= 1
                        cumulativeAdvance = charCount > 0 ? advances[charCount - 1] : 0
                    }
                }
                break
            }
            charCount += 1
            utf16SoFar += chUTF16
            cumulativeAdvance += delta
            utf16Lengths.append(chUTF16)
            advances.append(cumulativeAdvance)
            height = max(height, size * 1.2)
            if ch.isWhitespace { lastSpaceSlot = (charCount, cumulativeAdvance) }
        }
        if charCount == 0 && charCursor < characters.count {
            let ch = characters[charCursor]
            charCount = 1
            utf16Lengths = [ch.utf16.count]
            let size = runs[min(index, runs.count - 1)].style.fontSize ?? 11
            cumulativeAdvance = HeuristicTextMeasurer.characterWidthFactor(ch) * size
            height = max(height, size * 1.2)
        }
        let length = utf16Lengths.prefix(charCount).reduce(0, +)
        charCursor += charCount
        return (length, cumulativeAdvance, height)
    }
    #endif
}
