import SwiftOfficeCore
import Foundation
#if canImport(CoreText)
import CoreGraphics
import CoreText
#endif

public struct TextLayoutMetrics: Sendable, Hashable {
    public var lineCount: Int
    public var requiredHeight: Length
    public var widestLine: Length
    public var recommendedFontScalePercent: Int

    public init(
        lineCount: Int,
        requiredHeight: Length,
        widestLine: Length,
        recommendedFontScalePercent: Int
    ) {
        self.lineCount = max(0, lineCount)
        self.requiredHeight = max(.zero, requiredHeight)
        self.widestLine = max(.zero, widestLine)
        self.recommendedFontScalePercent = min(max(recommendedFontScalePercent, 25), 100)
    }
}

public protocol TextMeasuring: Sendable {
    func measure(_ body: TextBody, availableWidth: Length, defaultFontSize: Double) -> TextLayoutMetrics
}

extension TextMeasuring {
    /// Measures `body` against both horizontal and vertical constraints, computing a `25...100`
    /// shrink-to-fit `recommendedFontScalePercent` when the text overflows `availableSize`.
    public func measure(
        _ body: TextBody,
        in availableSize: SlideSize,
        defaultFontSize: Double = 18.0
    ) -> TextLayoutMetrics {
        var base = measure(body, availableWidth: availableSize.width, defaultFontSize: defaultFontSize)
        guard availableSize.height > .zero, base.requiredHeight > availableSize.height else {
            return base
        }

        var low = 25
        var high = base.recommendedFontScalePercent
        var best = 25
        while low <= high {
            let mid = (low + high) / 2
            let scaled = Self.scaledBody(body, percent: mid, defaultFontSize: defaultFontSize)
            let trial = measure(scaled, availableWidth: availableSize.width, defaultFontSize: defaultFontSize * Double(mid) / 100.0)
            if trial.requiredHeight <= availableSize.height && trial.recommendedFontScalePercent == 100 {
                best = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        base.recommendedFontScalePercent = min(base.recommendedFontScalePercent, best)
        return base
    }

    fileprivate static func scaledBody(_ body: TextBody, percent: Int, defaultFontSize: Double) -> TextBody {
        let factor = Double(percent) / 100.0
        var copy = body
        copy.paragraphs = body.paragraphs.map { paragraph in
            var p = paragraph
            p.style.spaceBeforePoints = p.style.spaceBeforePoints.map { $0 * factor }
            p.style.spaceAfterPoints = p.style.spaceAfterPoints.map { $0 * factor }
            if var endStyle = p.endParagraphStyle { endStyle.fontSize = (endStyle.fontSize ?? defaultFontSize) * factor; p.endParagraphStyle = endStyle }
            p.runs = p.runs.map { run in
                var r = run
                r.style.fontSize = (r.style.fontSize ?? defaultFontSize) * factor
                r.style.characterSpacingPoints = r.style.characterSpacingPoints.map { $0 * factor }
                return r
            }
            return p
        }
        return copy
    }
}

public enum DefaultTextMeasurer {
    public static var shared: any TextMeasuring {
        #if canImport(CoreText)
        return CoreTextMeasurer()
        #else
        return HeuristicTextMeasurer()
        #endif
    }
}

// MARK: - Heuristic Platform-Independent Measurer

public struct HeuristicTextMeasurer: TextMeasuring, Sendable {
    private static let defaultLineSpacing = 1.2
    private static let indentStepPoints = 24.0

    public init() {}

    public func measure(
        _ body: TextBody,
        availableWidth: Length,
        defaultFontSize: Double = 18.0
    ) -> TextLayoutMetrics {
        let baseFontSize = (defaultFontSize.isFinite && defaultFontSize > 0) ? defaultFontSize : 18.0
        let isVertical = body.direction == .eastAsianVertical

        let flowPadding = isVertical
            ? (body.insets.top + body.insets.bottom)
            : (body.insets.leading + body.insets.trailing)
        let stackPadding = isVertical
            ? (body.insets.leading + body.insets.trailing)
            : (body.insets.top + body.insets.bottom)

        let colCount = max(1, body.columnCount)
        let totalColumnGap = body.columnSpacing * (colCount - 1)
        let interiorFlowLength = max(.zero, availableWidth - flowPadding)
        let singleColumnLimitPoints = max(0.0, (interiorFlowLength - totalColumnGap).points / Double(colCount))

        var allLineHeights: [Double] = []
        var maxSingleColumnLinePoints = 0.0
        var totalLineCount = 0

        for paragraph in body.paragraphs {
            let lineSpacing = max(0.5, paragraph.style.lineSpacingMultiple ?? Self.defaultLineSpacing)
            let spaceBefore = max(0.0, paragraph.style.spaceBeforePoints ?? 0.0)
            let spaceAfter = max(0.0, paragraph.style.spaceAfterPoints ?? 0.0)
            let paragraphDefaultSize = Self.dominantFontSize(in: paragraph, fallback: baseFontSize)

            let indentPoints = Double(paragraph.style.indentLevel) * Self.indentStepPoints
            let bulletPrefixPoints: Double
            switch paragraph.style.bullet {
            case .character, .numbered:
                bulletPrefixPoints = paragraph.plainText.isEmpty ? 0.0 : paragraphDefaultSize * 1.1
            case .inherited, .none:
                bulletPrefixPoints = 0.0
            }

            let effectiveLimitPoints: Double
            if body.wrapsText && availableWidth > .zero {
                effectiveLimitPoints = max(1.0, singleColumnLimitPoints - indentPoints - bulletPrefixPoints)
            } else {
                effectiveLimitPoints = .greatestFiniteMagnitude
            }

            let hardSegments = Self.splitOnHardLineBreaks(paragraph: paragraph, defaultFontSize: paragraphDefaultSize)
            for (segIdx, segment) in hardSegments.enumerated() {
                let wrappedLines = Self.wrapSegment(
                    segment,
                    limitPoints: effectiveLimitPoints,
                    isVertical: isVertical
                )

                for (lineIdx, line) in wrappedLines.enumerated() {
                    let isFirstLineOfParagraph = (segIdx == 0 && lineIdx == 0)
                    let isLastLineOfParagraph = (segIdx == hardSegments.count - 1 && lineIdx == wrappedLines.count - 1)

                    let linePrefix = indentPoints + (isFirstLineOfParagraph ? bulletPrefixPoints : 0.0)
                    let fullLineAdvance = linePrefix + line.widthPoints
                    if fullLineAdvance > maxSingleColumnLinePoints {
                        maxSingleColumnLinePoints = fullLineAdvance
                    }

                    var lineStackPoints = line.maxFontSize * lineSpacing
                    if isFirstLineOfParagraph {
                        lineStackPoints += spaceBefore
                    }
                    if isLastLineOfParagraph {
                        lineStackPoints += spaceAfter
                    }
                    allLineHeights.append(lineStackPoints)
                    totalLineCount += 1
                }
            }
        }

        let stackedPoints = Self.distributeAcrossColumns(lineHeights: allLineHeights, columns: colCount)
        let activeColumns = min(colCount, max(1, totalLineCount))
        let multiColumnFlowPoints: Double
        if activeColumns <= 1 || singleColumnLimitPoints <= 0 {
            multiColumnFlowPoints = maxSingleColumnLinePoints
        } else {
            multiColumnFlowPoints = Double(activeColumns - 1) * (singleColumnLimitPoints + body.columnSpacing.points)
                + min(singleColumnLimitPoints, maxSingleColumnLinePoints)
        }

        let recommendedScale = Self.computeRecommendedScale(
            body: body,
            maxLinePoints: maxSingleColumnLinePoints,
            limitPoints: singleColumnLimitPoints,
            hasWidthConstraint: availableWidth > .zero
        )

        if isVertical {
            // In East Asian vertical layout (`eaVert`), lines run top-to-bottom (Y) and stack right-to-left (X).
            let requiredHeight = Length.pt(maxSingleColumnLinePoints) + flowPadding
            let widestLine = Length.pt(stackedPoints) + stackPadding
            return TextLayoutMetrics(
                lineCount: totalLineCount,
                requiredHeight: requiredHeight,
                widestLine: widestLine,
                recommendedFontScalePercent: recommendedScale
            )
        } else {
            let requiredHeight = Length.pt(stackedPoints) + stackPadding
            let widestLine = Length.pt(multiColumnFlowPoints)
            return TextLayoutMetrics(
                lineCount: totalLineCount,
                requiredHeight: requiredHeight,
                widestLine: widestLine,
                recommendedFontScalePercent: recommendedScale
            )
        }
    }

    // MARK: Heuristic Internals

    private struct StyledGrapheme {
        let character: Character
        let fontSize: Double
        let advancePoints: Double
        let isWhitespace: Bool
        let isCJKOrFullwidth: Bool
        let isLatinWordChar: Bool
    }

    private struct BreakToken {
        var graphemes: [StyledGrapheme]
        var widthPoints: Double
        var maxFontSize: Double
        var isAllWhitespace: Bool

        var nonWhitespaceWidth: Double {
            if isAllWhitespace { return 0 }
            var total = widthPoints
            for g in graphemes.reversed() {
                if g.isWhitespace {
                    total -= g.advancePoints
                } else {
                    break
                }
            }
            return max(0, total)
        }

        mutating func append(_ other: BreakToken) {
            graphemes.append(contentsOf: other.graphemes)
            widthPoints += other.widthPoints
            maxFontSize = max(maxFontSize, other.maxFontSize)
            isAllWhitespace = isAllWhitespace && other.isAllWhitespace
        }
    }

    private struct WrappedLine {
        let widthPoints: Double
        let maxFontSize: Double
    }

    private static func dominantFontSize(in paragraph: TextParagraph, fallback: Double) -> Double {
        var maxFound: Double?
        for run in paragraph.runs {
            if let size = run.style.fontSize, size.isFinite, size > 0 {
                maxFound = max(maxFound ?? size, size)
            }
        }
        if let maxFound { return maxFound }
        if let endSize = paragraph.endParagraphStyle?.fontSize, endSize.isFinite, endSize > 0 {
            return endSize
        }
        return fallback
    }

    private static func splitOnHardLineBreaks(
        paragraph: TextParagraph,
        defaultFontSize: Double
    ) -> [(graphemes: [StyledGrapheme], emptyFontSize: Double)] {
        var segments: [(graphemes: [StyledGrapheme], emptyFontSize: Double)] = []
        var current: [StyledGrapheme] = []
        var currentFallbackSize = defaultFontSize

        for run in paragraph.runs {
            let fontSize = (run.style.fontSize.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }) ?? defaultFontSize
            let tracking = (run.style.characterSpacingPoints.flatMap { $0.isFinite ? $0 : nil }) ?? 0.0
            currentFallbackSize = fontSize

            switch run.content {
            case .lineBreak:
                segments.append((current, currentFallbackSize))
                current = []
            case .text(let s):
                for ch in s {
                    current.append(makeGrapheme(ch, fontSize: fontSize, tracking: tracking))
                }
            case .field(_, _, let display):
                for ch in display {
                    current.append(makeGrapheme(ch, fontSize: fontSize, tracking: tracking))
                }
            }
        }
        segments.append((current, currentFallbackSize))
        return segments
    }

    private static func makeGrapheme(_ ch: Character, fontSize: Double, tracking: Double) -> StyledGrapheme {
        let widthFactor = characterWidthFactor(ch)
        let advance = max(0.0, widthFactor * fontSize + (widthFactor > 0 ? tracking : 0.0))
        let isSpace = ch == " " || ch == "\t" || ch == "\u{00A0}"
        let isCJK = isCJKOrFullwidthCharacter(ch)
        let isWord = !isSpace && !isCJK && isLatinWordCharacter(ch)
        return StyledGrapheme(
            character: ch,
            fontSize: fontSize,
            advancePoints: advance,
            isWhitespace: isSpace,
            isCJKOrFullwidth: isCJK,
            isLatinWordChar: isWord
        )
    }

    private static func wrapSegment(
        _ segment: (graphemes: [StyledGrapheme], emptyFontSize: Double),
        limitPoints: Double,
        isVertical: Bool
    ) -> [WrappedLine] {
        guard !segment.graphemes.isEmpty else {
            return [WrappedLine(widthPoints: 0.0, maxFontSize: segment.emptyFontSize)]
        }

        var adjusted = segment.graphemes
        if isVertical {
            adjusted = adjusted.map { g in
                let vertAdvance = g.isCJKOrFullwidth ? g.fontSize : max(g.advancePoints, g.fontSize * 0.6)
                return StyledGrapheme(
                    character: g.character,
                    fontSize: g.fontSize,
                    advancePoints: vertAdvance,
                    isWhitespace: g.isWhitespace,
                    isCJKOrFullwidth: g.isCJKOrFullwidth,
                    isLatinWordChar: g.isLatinWordChar
                )
            }
        }

        let rawTokens = tokenizeWithKinsoku(adjusted)
        guard limitPoints.isFinite else {
            let totalW = rawTokens.reduce(0.0) { $0 + $1.widthPoints }
            let trailingSpace = trailingWhitespaceWidth(of: rawTokens)
            let maxF = rawTokens.reduce(segment.emptyFontSize) { max($0, $1.maxFontSize) }
            return [WrappedLine(widthPoints: max(0.0, totalW - trailingSpace), maxFontSize: maxF)]
        }

        var lines: [WrappedLine] = []
        var lineTokens: [BreakToken] = []
        var lineWidth = 0.0
        var lineMaxFont = segment.emptyFontSize

        func flushLine() {
            let visibleW = max(0.0, lineWidth - trailingWhitespaceWidth(of: lineTokens))
            lines.append(WrappedLine(widthPoints: visibleW, maxFontSize: lineMaxFont))
            lineTokens.removeAll(keepingCapacity: true)
            lineWidth = 0.0
            lineMaxFont = segment.emptyFontSize
        }

        for token in rawTokens {
            if lineTokens.isEmpty && token.isAllWhitespace {
                continue
            }

            if !lineTokens.isEmpty && (lineWidth + token.nonWhitespaceWidth > limitPoints) {
                flushLine()
                if token.isAllWhitespace {
                    continue
                }
            }

            if token.nonWhitespaceWidth <= limitPoints || token.graphemes.count <= 1 {
                lineTokens.append(token)
                lineWidth += token.widthPoints
                lineMaxFont = max(lineMaxFont, token.maxFontSize)
            } else {
                // Emergency character-level break for oversized unbroken tokens (e.g. long URLs).
                for g in token.graphemes {
                    if !lineTokens.isEmpty && (lineWidth + g.advancePoints > limitPoints) {
                        flushLine()
                    }
                    let single = BreakToken(
                        graphemes: [g],
                        widthPoints: g.advancePoints,
                        maxFontSize: g.fontSize,
                        isAllWhitespace: g.isWhitespace
                    )
                    lineTokens.append(single)
                    lineWidth += g.advancePoints
                    lineMaxFont = max(lineMaxFont, g.fontSize)
                }
            }
        }

        if !lineTokens.isEmpty || lines.isEmpty {
            flushLine()
        }
        return lines
    }

    private static func trailingWhitespaceWidth(of tokens: [BreakToken]) -> Double {
        var trailing = 0.0
        for token in tokens.reversed() {
            if token.isAllWhitespace {
                trailing += token.widthPoints
            } else {
                trailing += (token.widthPoints - token.nonWhitespaceWidth)
                break
            }
        }
        return trailing
    }

    private static func tokenizeWithKinsoku(_ graphemes: [StyledGrapheme]) -> [BreakToken] {
        // Step 1: Segment into Latin words, whitespace runs, and individual CJK/punctuation clusters.
        var base: [BreakToken] = []
        var i = 0
        while i < graphemes.count {
            let g = graphemes[i]
            if g.isWhitespace {
                var group = [g]
                var w = g.advancePoints
                var mf = g.fontSize
                i += 1
                while i < graphemes.count && graphemes[i].isWhitespace {
                    group.append(graphemes[i])
                    w += graphemes[i].advancePoints
                    mf = max(mf, graphemes[i].fontSize)
                    i += 1
                }
                base.append(BreakToken(graphemes: group, widthPoints: w, maxFontSize: mf, isAllWhitespace: true))
            } else if g.isLatinWordChar {
                var group = [g]
                var w = g.advancePoints
                var mf = g.fontSize
                i += 1
                while i < graphemes.count && graphemes[i].isLatinWordChar {
                    let next = graphemes[i]
                    group.append(next)
                    w += next.advancePoints
                    mf = max(mf, next.fontSize)
                    i += 1
                    if next.character == "-" {
                        break
                    }
                }
                base.append(BreakToken(graphemes: group, widthPoints: w, maxFontSize: mf, isAllWhitespace: false))
            } else {
                base.append(
                    BreakToken(
                        graphemes: [g],
                        widthPoints: g.advancePoints,
                        maxFontSize: g.fontSize,
                        isAllWhitespace: false
                    )
                )
                i += 1
            }
        }

        guard base.count > 1 else { return base }

        // Step 2: Forward-bind line-end prohibited tokens (opening brackets, currency prefixes).
        var forwardBound: [BreakToken] = []
        forwardBound.reserveCapacity(base.count)
        var pendingPrefix: BreakToken?
        for token in base {
            if var prefix = pendingPrefix {
                prefix.append(token)
                if !token.isAllWhitespace,
                   let lastChar = prefix.graphemes.last?.character,
                   isLineEndProhibited(lastChar) {
                    pendingPrefix = prefix
                } else {
                    forwardBound.append(prefix)
                    pendingPrefix = nil
                }
            } else if !token.isAllWhitespace,
                      let lastChar = token.graphemes.last?.character,
                      isLineEndProhibited(lastChar) {
                pendingPrefix = token
            } else {
                forwardBound.append(token)
            }
        }
        if let remaining = pendingPrefix {
            forwardBound.append(remaining)
        }

        // Step 3: Backward-bind line-start prohibited tokens (closing brackets, punctuation, small kana, ー).
        var result: [BreakToken] = []
        result.reserveCapacity(forwardBound.count)
        for token in forwardBound {
            if !token.isAllWhitespace,
               let firstChar = token.graphemes.first?.character,
               isLineStartProhibited(firstChar),
               !result.isEmpty,
               !result[result.count - 1].isAllWhitespace {
                result[result.count - 1].append(token)
            } else {
                result.append(token)
            }
        }

        return result
    }

    private static func distributeAcrossColumns(lineHeights: [Double], columns: Int) -> Double {
        guard !lineHeights.isEmpty else { return 0.0 }
        guard columns > 1 else {
            return lineHeights.reduce(0.0, +)
        }

        let total = lineHeights.reduce(0.0, +)
        let targetPerColumn = total / Double(columns)
        var maxColumnHeight = 0.0
        var currentColumnHeight = 0.0
        var columnIndex = 0

        for h in lineHeights {
            if columnIndex < columns - 1
                && currentColumnHeight > 0
                && (currentColumnHeight + h * 0.5 > targetPerColumn) {
                maxColumnHeight = max(maxColumnHeight, currentColumnHeight)
                currentColumnHeight = h
                columnIndex += 1
            } else {
                currentColumnHeight += h
            }
        }
        maxColumnHeight = max(maxColumnHeight, currentColumnHeight)
        return maxColumnHeight
    }

    private static func computeRecommendedScale(
        body: TextBody,
        maxLinePoints: Double,
        limitPoints: Double,
        hasWidthConstraint: Bool
    ) -> Int {
        var scale = 100
        if case .shrinkText(let explicitScale, _) = body.autofit {
            scale = min(max(explicitScale, 25), 100)
        }
        if hasWidthConstraint && limitPoints > 0 && maxLinePoints > limitPoints {
            let ratio = Int(floor((limitPoints / maxLinePoints) * 100.0))
            scale = min(scale, min(max(ratio, 25), 100))
        }
        return scale
    }

    // MARK: Character Metrics & Kinsoku Tables

    private static let narrowASCIISet: Set<Character> = [
        "i", "l", "I", "1", ".", ",", ":", ";", "!", "|", "'", "\""
    ]

    private static let wideASCIISet: Set<Character> = [
        "W", "M", "@", "%"
    ]

    package static func characterWidthFactor(_ ch: Character) -> Double {
        if ch == "\t" {
            return 0.28 * 4.0
        }
        if ch == " " || ch == "\u{00A0}" {
            return 0.28
        }

        let scalars = ch.unicodeScalars
        guard let first = scalars.first else { return 0.0 }

        if scalars.count == 1 && isZeroWidthOrCombining(first) {
            return 0.0
        }
        if isCJKOrFullwidthCharacter(ch) {
            return 1.0
        }
        if (0xFF61...0xFF9F).contains(first.value) {
            // Halfwidth Katakana
            return 0.50
        }
        if narrowASCIISet.contains(ch) {
            return 0.30
        }
        if wideASCIISet.contains(ch) {
            return 0.82
        }
        return 0.54
    }

    private static func isZeroWidthOrCombining(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format:
            return true
        default:
            let v = scalar.value
            return (0x200B...0x200D).contains(v) || (0xFE00...0xFE0F).contains(v)
        }
    }

    private static func isCJKOrFullwidthCharacter(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            let v = scalar.value
            if (0x1100...0x11FF).contains(v)        // Hangul Jamo
                || (0x2E80...0x9FFF).contains(v)    // CJK Radicals, Symbols, Kana, Bopomofo, Ideographs
                || (0xAC00...0xD7AF).contains(v)    // Hangul Syllables
                || (0xF900...0xFAFF).contains(v)    // CJK Compatibility Ideographs
                || (0xFE10...0xFE6F).contains(v)    // Vertical & CJK Compatibility Forms
                || (0xFF01...0xFF60).contains(v)    // Fullwidth ASCII
                || (0xFFE0...0xFFE6).contains(v)    // Fullwidth Currency/Symbols
                || (0x1F300...0x1FAFF).contains(v)  // Pictographs / Emoji
                || (0x20000...0x323AF).contains(v) { // CJK Unified Ideographs Extensions B..H
                return true
            }
        }
        return false
    }

    private static func isLatinWordCharacter(_ ch: Character) -> Bool {
        guard let first = ch.unicodeScalars.first else { return false }
        if ch == "-" || ch == "_" || ch == "'" || ch == "\u{2019}" {
            return true
        }
        return first.properties.isAlphabetic || first.properties.numericType != nil
    }

    private static let lineStartProhibitedSet: Set<Character> = [
        // Closing brackets & quotes
        ")", "]", "}", "›", "»", "’", "”",
        "）", "］", "｝", "〉", "》", "」", "』", "】", "〕", "〗", "〘", "〙", "〛", "｠", "｣",
        // Sentence & clause punctuation
        ".", ",", ":", ";", "!", "?",
        "、", "。", "，", "．", "・", "：", "；", "？", "！", "‼", "⁇", "⁈", "⁉", "｡", "､", "･",
        // Prolonged sound mark, iteration marks, hyphens, wave dashes
        "ー", "ｰ", "々", "〻", "ゝ", "ゞ", "ヽ", "ヾ", "‐", "゠", "–", "〜", "～",
        // Small Hiragana & Katakana
        "ぁ", "ぃ", "ぅ", "ぇ", "ぉ", "っ", "ゃ", "ゅ", "ょ", "ゎ", "ゕ", "ゖ",
        "ァ", "ィ", "ゥ", "ェ", "ォ", "ッ", "ャ", "ュ", "ョ", "ヮ", "ヵ", "ヶ",
        "ｧ", "ｨ", "ｩ", "ｪ", "ｫ", "ｯ", "ｬ", "ｭ", "ｮ",
        // Unit / degree symbols
        "°", "′", "″", "℃", "%", "％", "‰"
    ]

    private static let lineEndProhibitedSet: Set<Character> = [
        // Opening brackets & quotes
        "(", "[", "{", "‹", "«", "‘", "“",
        "（", "［", "｛", "〈", "《", "「", "『", "【", "〔", "〖", "〘", "〚", "｟", "｢",
        // Currency prefixes
        "$", "£", "¥", "€", "₩", "＄", "￡", "￥", "￦"
    ]

    private static func isLineStartProhibited(_ ch: Character) -> Bool {
        if lineStartProhibitedSet.contains(ch) {
            return true
        }
        if let v = ch.unicodeScalars.first?.value, (0x31F0...0x31FF).contains(v) {
            return true
        }
        return false
    }

    private static func isLineEndProhibited(_ ch: Character) -> Bool {
        lineEndProhibitedSet.contains(ch)
    }
}

// MARK: - CoreText Native Measurer (Apple Platforms)

#if canImport(CoreText)
public struct CoreTextMeasurer: TextMeasuring, Sendable {
    private static let indentStepPoints: CGFloat = 24.0

    public init() {}

    public func measure(
        _ body: TextBody,
        availableWidth: Length,
        defaultFontSize: Double = 18.0
    ) -> TextLayoutMetrics {
        let baseFontSize = CGFloat((defaultFontSize.isFinite && defaultFontSize > 0) ? defaultFontSize : 18.0)
        let isVertical = body.direction == .eastAsianVertical

        let flowPadding = isVertical
            ? (body.insets.top + body.insets.bottom)
            : (body.insets.leading + body.insets.trailing)
        let stackPadding = isVertical
            ? (body.insets.leading + body.insets.trailing)
            : (body.insets.top + body.insets.bottom)

        let colCount = max(1, body.columnCount)
        let totalColumnGap = body.columnSpacing * (colCount - 1)
        let interiorFlowLength = max(.zero, availableWidth - flowPadding)
        let singleColumnLimitPoints = max(0.0, CGFloat((interiorFlowLength - totalColumnGap).points) / CGFloat(colCount))

        let wrapLimit: CGFloat
        if body.wrapsText && availableWidth > .zero {
            wrapLimit = max(1.0, singleColumnLimitPoints)
        } else {
            wrapLimit = 10_000_000.0
        }

        let attributed = Self.buildAttributedString(for: body, defaultFontSize: baseFontSize, isVertical: isVertical)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)

        let frameAttributes: CFDictionary?
        let suggestConstraints: CGSize
        let frameRect: CGRect

        if isVertical {
            frameAttributes = [
                kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue
            ] as CFDictionary
            suggestConstraints = CGSize(width: CGFloat.greatestFiniteMagnitude, height: wrapLimit)
            frameRect = CGRect(x: 0, y: 0, width: 10_000_000.0, height: wrapLimit)
        } else {
            frameAttributes = nil
            suggestConstraints = CGSize(width: wrapLimit, height: CGFloat.greatestFiniteMagnitude)
            frameRect = CGRect(x: 0, y: 0, width: wrapLimit, height: 10_000_000.0)
        }

        var fitRange = CFRange(location: 0, length: 0)
        let suggestedSize = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: attributed.length),
            frameAttributes,
            suggestConstraints,
            &fitRange
        )

        let path = CGPath(rect: frameRect, transform: nil)
        let frame = CTFramesetterCreateFrame(
            framesetter,
            CFRange(location: 0, length: attributed.length),
            path,
            frameAttributes
        )
        let ctLines = CTFrameGetLines(frame)
        let lineCount = max(body.paragraphs.count, CFArrayGetCount(ctLines))

        var maxLineAdvance: CGFloat = 0.0
        let rawLineCount = CFArrayGetCount(ctLines)
        for idx in 0..<rawLineCount {
            let unsafePtr = CFArrayGetValueAtIndex(ctLines, idx)
            let ctLine = unsafeBitCast(unsafePtr, to: CTLine.self)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let typoWidth = CGFloat(CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading))
            let trailing = CGFloat(CTLineGetTrailingWhitespaceWidth(ctLine))
            let indentOffset = Self.headIndentForLine(ctLine, in: attributed)
            let visible = max(0.0, typoWidth - trailing) + indentOffset
            if visible > maxLineAdvance {
                maxLineAdvance = visible
            }
        }

        var scale = 100
        if case .shrinkText(let explicitScale, _) = body.autofit {
            scale = min(max(explicitScale, 25), 100)
        }
        if availableWidth > .zero && singleColumnLimitPoints > 0 && maxLineAdvance > singleColumnLimitPoints {
            let ratio = Int(floor((Double(singleColumnLimitPoints) / Double(maxLineAdvance)) * 100.0))
            scale = min(scale, min(max(ratio, 25), 100))
        }

        if isVertical {
            let flowExtent = max(Double(suggestedSize.height), Double(maxLineAdvance))
            let stackExtent = Double(suggestedSize.width) / Double(colCount)
            return TextLayoutMetrics(
                lineCount: lineCount,
                requiredHeight: Length.pt(flowExtent) + flowPadding,
                widestLine: Length.pt(stackExtent) + stackPadding,
                recommendedFontScalePercent: scale
            )
        } else {
            let totalSingleColumnHeight = Double(suggestedSize.height)
            let balancedHeight = totalSingleColumnHeight / Double(colCount)
            let activeCols = min(colCount, max(1, lineCount))
            let totalWidthPoints: Double
            if activeCols <= 1 || singleColumnLimitPoints <= 0 {
                totalWidthPoints = max(Double(maxLineAdvance), Double(suggestedSize.width))
            } else {
                totalWidthPoints = Double(activeCols - 1) * (Double(singleColumnLimitPoints) + body.columnSpacing.points)
                    + min(Double(singleColumnLimitPoints), Double(maxLineAdvance))
            }
            return TextLayoutMetrics(
                lineCount: lineCount,
                requiredHeight: Length.pt(balancedHeight) + stackPadding,
                widestLine: Length.pt(totalWidthPoints),
                recommendedFontScalePercent: scale
            )
        }
    }

    private static func headIndentForLine(_ line: CTLine, in attributed: NSAttributedString) -> CGFloat {
        let range = CTLineGetStringRange(line)
        guard range.location >= 0, range.location < attributed.length,
              let pStyle = attributed.attribute(
                  NSAttributedString.Key(kCTParagraphStyleAttributeName as String),
                  at: range.location,
                  effectiveRange: nil
              ),
              CFGetTypeID(pStyle as CFTypeRef) == CTParagraphStyleGetTypeID()
        else {
            return 0.0
        }
        let ctStyle = unsafeBitCast(pStyle as AnyObject, to: CTParagraphStyle.self)
        var indent: CGFloat = 0.0
        if CTParagraphStyleGetValueForSpecifier(
            ctStyle,
            .headIndent,
            MemoryLayout<CGFloat>.size,
            &indent
        ) {
            return max(0.0, indent)
        }
        return 0.0
    }

    package static func buildAttributedString(
        for body: TextBody,
        defaultFontSize: CGFloat,
        isVertical: Bool
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()

        for (pIndex, paragraph) in body.paragraphs.enumerated() {
            if pIndex > 0 {
                let prevStyle = body.paragraphs[pIndex - 1].endParagraphStyle ?? TextStyle(fontSize: Double(defaultFontSize))
                let prevParagraphStyle = makeCTParagraphStyle(for: body.paragraphs[pIndex - 1], baseFontSize: defaultFontSize)
                let nlAttrs = makeAttributes(
                    style: prevStyle,
                    paragraphStyle: prevParagraphStyle,
                    defaultFontSize: defaultFontSize,
                    isVertical: isVertical,
                    sampleText: "\n"
                )
                result.append(NSAttributedString(string: "\n", attributes: nlAttrs))
            }

            let ctParagraphStyle = makeCTParagraphStyle(for: paragraph, baseFontSize: defaultFontSize)

            switch paragraph.style.bullet {
            case .character(let symbol, let bulletFont) where !paragraph.plainText.isEmpty:
                var bStyle = paragraph.runs.first?.style ?? paragraph.endParagraphStyle ?? TextStyle()
                if let bulletFont {
                    bStyle.fonts = .uniform(bulletFont)
                }
                let prefix = "\(symbol) "
                let bAttrs = makeAttributes(
                    style: bStyle,
                    paragraphStyle: ctParagraphStyle,
                    defaultFontSize: defaultFontSize,
                    isVertical: isVertical,
                    sampleText: prefix
                )
                result.append(NSAttributedString(string: prefix, attributes: bAttrs))
            case .numbered(_, let startAt) where !paragraph.plainText.isEmpty:
                let bStyle = paragraph.runs.first?.style ?? paragraph.endParagraphStyle ?? TextStyle()
                let prefix = "\(startAt + pIndex). "
                let bAttrs = makeAttributes(
                    style: bStyle,
                    paragraphStyle: ctParagraphStyle,
                    defaultFontSize: defaultFontSize,
                    isVertical: isVertical,
                    sampleText: prefix
                )
                result.append(NSAttributedString(string: prefix, attributes: bAttrs))
            default:
                break
            }

            var appendedContent = false
            for run in paragraph.runs {
                let textPiece: String
                switch run.content {
                case .text(let s):
                    textPiece = s
                case .lineBreak:
                    // U+2028 forces a soft line break without ending the paragraph.
                    textPiece = "\u{2028}"
                case .field(_, _, let display):
                    textPiece = display
                }

                guard !textPiece.isEmpty else { continue }
                let attrs = makeAttributes(
                    style: run.style,
                    paragraphStyle: ctParagraphStyle,
                    defaultFontSize: defaultFontSize,
                    isVertical: isVertical,
                    sampleText: textPiece
                )
                result.append(NSAttributedString(string: textPiece, attributes: attrs))
                appendedContent = true
            }

            if !appendedContent {
                let emptyStyle = paragraph.endParagraphStyle ?? TextStyle(fontSize: Double(defaultFontSize))
                let attrs = makeAttributes(
                    style: emptyStyle,
                    paragraphStyle: ctParagraphStyle,
                    defaultFontSize: defaultFontSize,
                    isVertical: isVertical,
                    sampleText: " "
                )
                // Zero-width space preserves vertical line metrics without inflating widestLine.
                result.append(NSAttributedString(string: "\u{200B}", attributes: attrs))
            }
        }

        return result
    }

    private static func makeCTParagraphStyle(
        for paragraph: TextParagraph,
        baseFontSize: CGFloat
    ) -> CTParagraphStyle {
        var lineHeightMultiple = CGFloat(max(0.5, paragraph.style.lineSpacingMultiple ?? 1.2))
        var spaceBefore = CGFloat(max(0.0, paragraph.style.spaceBeforePoints ?? 0.0))
        var spaceAfter = CGFloat(max(0.0, paragraph.style.spaceAfterPoints ?? 0.0))
        var headIndent = CGFloat(paragraph.style.indentLevel) * indentStepPoints
        var firstLineIndent = headIndent

        return withUnsafePointer(to: &lineHeightMultiple) { lhmPtr in
            withUnsafePointer(to: &spaceBefore) { sbPtr in
                withUnsafePointer(to: &spaceAfter) { saPtr in
                    withUnsafePointer(to: &headIndent) { hiPtr in
                        withUnsafePointer(to: &firstLineIndent) { fliPtr in
                            let settings: [CTParagraphStyleSetting] = [
                                CTParagraphStyleSetting(
                                    spec: .lineHeightMultiple,
                                    valueSize: MemoryLayout<CGFloat>.size,
                                    value: lhmPtr
                                ),
                                CTParagraphStyleSetting(
                                    spec: .paragraphSpacingBefore,
                                    valueSize: MemoryLayout<CGFloat>.size,
                                    value: sbPtr
                                ),
                                CTParagraphStyleSetting(
                                    spec: .paragraphSpacing,
                                    valueSize: MemoryLayout<CGFloat>.size,
                                    value: saPtr
                                ),
                                CTParagraphStyleSetting(
                                    spec: .headIndent,
                                    valueSize: MemoryLayout<CGFloat>.size,
                                    value: hiPtr
                                ),
                                CTParagraphStyleSetting(
                                    spec: .firstLineHeadIndent,
                                    valueSize: MemoryLayout<CGFloat>.size,
                                    value: fliPtr
                                )
                            ]
                            return settings.withUnsafeBufferPointer { buf in
                                CTParagraphStyleCreate(buf.baseAddress, settings.count)
                            }
                        }
                    }
                }
            }
        }
    }

    private static func makeAttributes(
        style: TextStyle,
        paragraphStyle: CTParagraphStyle,
        defaultFontSize: CGFloat,
        isVertical: Bool,
        sampleText: String
    ) -> [NSAttributedString.Key: Any] {
        let size: CGFloat
        if let s = style.fontSize, s.isFinite, s > 0 {
            size = CGFloat(s)
        } else {
            size = defaultFontSize
        }

        let containsEastAsian = sampleText.unicodeScalars.contains {
            (0x2E80...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value)
        }

        let fontName: String
        if containsEastAsian, let ea = style.fonts.eastAsian, !ea.isEmpty {
            fontName = ea
        } else if let latin = style.fonts.latin, !latin.isEmpty {
            fontName = latin
        } else if let ea = style.fonts.eastAsian, !ea.isEmpty {
            fontName = ea
        } else {
            fontName = containsEastAsian ? "Hiragino Sans" : "Helvetica Neue"
        }

        var font = CTFontCreateWithName(fontName as CFString, size, nil)
        var traits: CTFontSymbolicTraits = []
        if style.isBold == true { traits.insert(.traitBold) }
        if style.isItalic == true { traits.insert(.traitItalic) }
        if !traits.isEmpty,
           let styledFont = CTFontCreateCopyWithSymbolicTraits(font, size, nil, traits, traits) {
            font = styledFont
        }

        var attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraphStyle
        ]

        if let tracking = style.characterSpacingPoints, tracking.isFinite, tracking != 0 {
            attrs[NSAttributedString.Key(kCTKernAttributeName as String)] = CGFloat(tracking)
        }
        if isVertical {
            attrs[NSAttributedString.Key(kCTVerticalFormsAttributeName as String)] = true
        }
        return attrs
    }
}
#endif
