import Foundation
import SwiftOfficeCore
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

package protocol ScaledTextMeasuring: TextMeasuring {
    func measure(
        _ body: TextBody,
        availableWidth: Length,
        defaultFontSize: Double,
        fontScale: Double
    ) -> TextLayoutMetrics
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

        let scaledMeasurer = self as? any ScaledTextMeasuring
        var low = 25
        var high = base.recommendedFontScalePercent
        var best = 25
        while low <= high {
            let mid = (low + high) / 2
            let factor = Double(mid) / 100.0
            let trial: TextLayoutMetrics
            if let scaledMeasurer {
                trial = scaledMeasurer.measure(
                    body,
                    availableWidth: availableSize.width,
                    defaultFontSize: defaultFontSize,
                    fontScale: factor
                )
            } else {
                let scaled = Self.scaledBody(body, factor: factor, defaultFontSize: defaultFontSize)
                trial = measure(
                    scaled,
                    availableWidth: availableSize.width,
                    defaultFontSize: defaultFontSize * factor
                )
            }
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

    private static func scaledBody(_ body: TextBody, factor: Double, defaultFontSize: Double) -> TextBody {
        var copy = body
        copy.paragraphs = body.paragraphs.map { paragraph in
            var p = paragraph
            p.style.spaceBeforePoints = p.style.spaceBeforePoints.map { $0 * factor }
            p.style.spaceAfterPoints = p.style.spaceAfterPoints.map { $0 * factor }
            if var endStyle = p.endParagraphStyle {
                endStyle.fontSize = (endStyle.fontSize ?? defaultFontSize) * factor
                p.endParagraphStyle = endStyle
            }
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

// MARK: - Shared Kinsoku Tokenizer & Styled-Run Layout

package struct KinsokuStyledSpan: Sendable {
    package var text: String
    package var style: TextStyle
    package var hyperlink: SlideHyperlink?
    package var fontSize: Double
    package var widthPoints: Double
}

package struct KinsokuLaidOutLine: Sendable {
    package var spans: [KinsokuStyledSpan]
    package var bullet: KinsokuStyledSpan?
    package var indentPoints: Double
    package var bulletOffsetPoints: Double
    package var availableWidthPoints: Double
    package var textWidthPoints: Double
    package var maxFontSize: Double
    package var lineHeightPoints: Double
    package var spaceBeforePoints: Double
    package var spaceAfterPoints: Double
    package var alignment: TextAlignment
    package var isRightToLeft: Bool
    package var isLastInSegment: Bool
    package var hadTrailingWhitespace: Bool = false
}

package enum KinsokuTextLayout {
    package static let bulletHangingPoints = 18.0
    package static let levelStepPoints = 27.0

    package struct IndexedGrapheme {
        var character: Character
        var runIndex: Int
        var fontSize: Double
        var advancePoints: Double
        var isWhitespace: Bool
        var isCJKOrFullwidth: Bool
        var isLatinWordChar: Bool
    }

    package struct BreakToken {
        var graphemes: [IndexedGrapheme]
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

    package static func tokenizeWithKinsoku(_ graphemes: [IndexedGrapheme]) -> [BreakToken] {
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
            } else if HeuristicTextMeasurer.isInseparableCharacter(g.character) {
                var group = [g]
                var w = g.advancePoints
                var mf = g.fontSize
                i += 1
                while i < graphemes.count && graphemes[i].character == g.character {
                    group.append(graphemes[i])
                    w += graphemes[i].advancePoints
                    mf = max(mf, graphemes[i].fontSize)
                    i += 1
                }
                base.append(BreakToken(graphemes: group, widthPoints: w, maxFontSize: mf, isAllWhitespace: false))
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

        // Forward-bind line-end prohibited tokens (including across intervening whitespace after an opening bracket).
        var forwardBound: [BreakToken] = []
        forwardBound.reserveCapacity(base.count)
        var pendingPrefix: BreakToken?
        for token in base {
            if var prefix = pendingPrefix {
                prefix.append(token)
                if token.isAllWhitespace {
                    pendingPrefix = prefix
                } else if let lastChar = prefix.graphemes.last?.character,
                          HeuristicTextMeasurer.isLineEndProhibited(lastChar) {
                    pendingPrefix = prefix
                } else {
                    forwardBound.append(prefix)
                    pendingPrefix = nil
                }
            } else if !token.isAllWhitespace,
                      let lastChar = token.graphemes.last?.character,
                      HeuristicTextMeasurer.isLineEndProhibited(lastChar) {
                pendingPrefix = token
            } else {
                forwardBound.append(token)
            }
        }
        if let remaining = pendingPrefix {
            forwardBound.append(remaining)
        }

        // Backward-bind line-start prohibited tokens.
        var result: [BreakToken] = []
        result.reserveCapacity(forwardBound.count)
        for token in forwardBound {
            if !token.isAllWhitespace,
               let firstChar = token.graphemes.first?.character,
               HeuristicTextMeasurer.isLineStartProhibited(firstChar),
               !result.isEmpty,
               !result[result.count - 1].isAllWhitespace {
                result[result.count - 1].append(token)
            } else {
                result.append(token)
            }
        }
        return result
    }

    package static func trailingWhitespaceWidth(of tokens: [BreakToken]) -> Double {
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

    package static func layoutLines(
        body: TextBody,
        columnWidthPoints: Double,
        fontScale: Double = 1.0,
        lineReduction: Double = 0.0,
        defaultFontSize: Double = 18.0,
        measureGrapheme: (Character, TextStyle, Double) -> Double
    ) -> [KinsokuLaidOutLine] {
        var allLines: [KinsokuLaidOutLine] = []
        var numbering: [Int: Int] = [:]

        for paragraph in body.paragraphs {
            let pStyle = paragraph.style
            let level = pStyle.indentLevel
            let firstRunStyle = paragraph.runs.first(where: {
                if case .lineBreak = $0.content { return false }
                return true
            })?.style ?? paragraph.endParagraphStyle ?? TextStyle()
            let baseSize = max(1.0, (firstRunStyle.fontSize ?? defaultFontSize) * fontScale)

            var bulletString: String?
            switch pStyle.bullet {
            case .character(let ch, _):
                if !paragraph.plainText.isEmpty { bulletString = ch }
            case .numbered(let scheme, let startAt):
                if !paragraph.plainText.isEmpty {
                    let idx = numbering[level].map { $0 == Int.max ? $0 : $0 + 1 } ?? startAt
                    numbering[level] = idx
                    bulletString = autoNumber(idx, scheme: scheme)
                }
            case .none, .inherited:
                numbering[level] = nil
            }
            numbering = numbering.filter { $0.key <= level }

            let marginLeft = Double(level) * levelStepPoints + (bulletString == nil ? 0.0 : bulletHangingPoints)
            let available = max(1.0, columnWidthPoints - marginLeft)
            let breakLimit = body.wrapsText ? available : .greatestFiniteMagnitude
            let lineMultiple = max((pStyle.lineSpacingMultiple ?? 1.2) - lineReduction, 0.2)
            let alignment = pStyle.alignment ?? (pStyle.isRightToLeft ? .trailing : .leading)

            var bulletSpan: KinsokuStyledSpan?
            if let bulletString {
                var bStyle = firstRunStyle
                bStyle.isUnderlined = false
                bStyle.isStrikethrough = false
                bStyle.highlight = nil
                bStyle.baselineOffsetPercent = nil
                if case .character(_, let bFont?) = pStyle.bullet {
                    bStyle.fonts = FontSet(latin: bFont, eastAsian: firstRunStyle.fonts.eastAsian)
                }
                bStyle.fontSize = baseSize
                var bw = 0.0
                for ch in bulletString {
                    bw += measureGrapheme(ch, bStyle, baseSize)
                }
                bulletSpan = KinsokuStyledSpan(
                    text: bulletString,
                    style: bStyle,
                    hyperlink: nil,
                    fontSize: baseSize,
                    widthPoints: bw
                )
            }

            // Split runs at explicit line breaks
            var segments: [[TextRun]] = [[]]
            for run in paragraph.runs {
                if case .lineBreak = run.content {
                    segments.append([])
                } else {
                    segments[segments.count - 1].append(run)
                }
            }

            var paragraphLines: [KinsokuLaidOutLine] = []
            for segRuns in segments {
                var segGraphemes: [IndexedGrapheme] = []
                for (rIdx, run) in segRuns.enumerated() {
                    let text = run.plainText
                    guard !text.isEmpty else { continue }
                    let rSize = max(1.0, (run.style.fontSize ?? defaultFontSize) * fontScale)
                    for ch in text {
                        if ch == "\n" || ch == "\r" { continue }
                        let adv = measureGrapheme(ch, run.style, rSize)
                        let isSpace = ch == " " || ch == "\t" || ch == "\u{00A0}"
                        let isCJK = HeuristicTextMeasurer.isCJKOrFullwidthCharacter(ch)
                        let isWord = !isSpace && !isCJK && HeuristicTextMeasurer.isLatinWordCharacter(ch)
                        segGraphemes.append(IndexedGrapheme(
                            character: ch,
                            runIndex: rIdx,
                            fontSize: rSize,
                            advancePoints: adv,
                            isWhitespace: isSpace,
                            isCJKOrFullwidth: isCJK,
                            isLatinWordChar: isWord
                        ))
                    }
                }

                if segGraphemes.isEmpty {
                    let h = baseSize * lineMultiple
                    paragraphLines.append(KinsokuLaidOutLine(
                        spans: [],
                        bullet: nil,
                        indentPoints: marginLeft,
                        bulletOffsetPoints: max(0.0, marginLeft - bulletHangingPoints),
                        availableWidthPoints: available,
                        textWidthPoints: 0.0,
                        maxFontSize: baseSize,
                        lineHeightPoints: h,
                        spaceBeforePoints: 0.0,
                        spaceAfterPoints: 0.0,
                        alignment: alignment,
                        isRightToLeft: pStyle.isRightToLeft,
                        isLastInSegment: true
                    ))
                    continue
                }

                let tokens = tokenizeWithKinsoku(segGraphemes)
                var lineTokens: [BreakToken] = []
                var lineWidth = 0.0
                var lineMaxFont = baseSize
                var segLines: [KinsokuLaidOutLine] = []

                func flushSegLine(isLast: Bool) {
                    let trailW = trailingWhitespaceWidth(of: lineTokens)
                    let visibleW = max(0.0, lineWidth - trailW)
                    let spans = buildSpans(from: lineTokens, runs: segRuns, trimTrailingWhitespace: true)
                    let h = lineMaxFont * lineMultiple
                    segLines.append(KinsokuLaidOutLine(
                        spans: spans,
                        bullet: nil,
                        indentPoints: marginLeft,
                        bulletOffsetPoints: max(0.0, marginLeft - bulletHangingPoints),
                        availableWidthPoints: available,
                        textWidthPoints: visibleW,
                        maxFontSize: lineMaxFont,
                        lineHeightPoints: h,
                        spaceBeforePoints: 0.0,
                        spaceAfterPoints: 0.0,
                        alignment: alignment,
                        isRightToLeft: pStyle.isRightToLeft,
                        isLastInSegment: isLast,
                        hadTrailingWhitespace: trailW > 0
                    ))
                    lineTokens.removeAll(keepingCapacity: true)
                    lineWidth = 0.0
                    lineMaxFont = baseSize
                }

                for token in tokens {
                    if lineTokens.isEmpty && token.isAllWhitespace { continue }
                    if breakLimit.isFinite && !lineTokens.isEmpty && (lineWidth + token.nonWhitespaceWidth > breakLimit) {
                        flushSegLine(isLast: false)
                        if token.isAllWhitespace { continue }
                    }
                    if !breakLimit.isFinite || token.nonWhitespaceWidth <= breakLimit || token.graphemes.count <= 1 {
                        lineTokens.append(token)
                        lineWidth += token.widthPoints
                        lineMaxFont = max(lineMaxFont, token.maxFontSize)
                    } else {
                        for g in token.graphemes {
                            if !lineTokens.isEmpty && (lineWidth + g.advancePoints > breakLimit) {
                                flushSegLine(isLast: false)
                            }
                            lineTokens.append(BreakToken(
                                graphemes: [g],
                                widthPoints: g.advancePoints,
                                maxFontSize: g.fontSize,
                                isAllWhitespace: g.isWhitespace
                            ))
                            lineWidth += g.advancePoints
                            lineMaxFont = max(lineMaxFont, g.fontSize)
                        }
                    }
                }
                if !lineTokens.isEmpty || segLines.isEmpty {
                    flushSegLine(isLast: true)
                } else {
                    segLines[segLines.count - 1].isLastInSegment = true
                }
                paragraphLines.append(contentsOf: segLines)
            }

            if let bulletSpan, !paragraphLines.isEmpty {
                paragraphLines[0].bullet = bulletSpan
            }
            if !paragraphLines.isEmpty {
                paragraphLines[0].spaceBeforePoints = (pStyle.spaceBeforePoints ?? 0.0) * fontScale
                paragraphLines[paragraphLines.count - 1].spaceAfterPoints += (pStyle.spaceAfterPoints ?? 0.0) * fontScale
            }
            allLines.append(contentsOf: paragraphLines)
        }

        return allLines
    }

    private static func buildSpans(
        from tokens: [BreakToken],
        runs: [TextRun],
        trimTrailingWhitespace: Bool
    ) -> [KinsokuStyledSpan] {
        var flat: [IndexedGrapheme] = []
        for t in tokens {
            flat.append(contentsOf: t.graphemes)
        }
        if trimTrailingWhitespace {
            while let last = flat.last, last.isWhitespace {
                flat.removeLast()
            }
        }
        guard !flat.isEmpty else { return [] }

        var spans: [KinsokuStyledSpan] = []
        var curIdx = flat[0].runIndex
        var curText = ""
        var curWidth = 0.0
        var curSize = flat[0].fontSize

        for g in flat {
            if g.runIndex != curIdx {
                let run = runs[curIdx]
                spans.append(KinsokuStyledSpan(
                    text: curText,
                    style: run.style,
                    hyperlink: run.hyperlink,
                    fontSize: curSize,
                    widthPoints: curWidth
                ))
                curIdx = g.runIndex
                curText = ""
                curWidth = 0.0
                curSize = g.fontSize
            }
            curText.append(g.character)
            curWidth += g.advancePoints
        }
        if !curText.isEmpty {
            let run = runs[curIdx]
            spans.append(KinsokuStyledSpan(
                text: curText,
                style: run.style,
                hyperlink: run.hyperlink,
                fontSize: curSize,
                widthPoints: curWidth
            ))
        }
        return spans
    }

    package static func autoNumber(_ n: Int, scheme: String) -> String {
        let value: String
        if scheme.hasPrefix("alphaLc") {
            value = alpha(n).lowercased()
        } else if scheme.hasPrefix("alphaUc") {
            value = alpha(n)
        } else if scheme.hasPrefix("romanLc") {
            value = roman(n).lowercased()
        } else if scheme.hasPrefix("romanUc") {
            value = roman(n)
        } else if scheme.hasPrefix("circleNum"), (1...20).contains(n),
                  let circled = UnicodeScalar(0x2460 + n - 1) {
            return String(Character(circled))
        } else {
            value = String(n)
        }
        if scheme.hasSuffix("ParenBoth") { return "(\(value))" }
        if scheme.hasSuffix("ParenR") { return "\(value))" }
        if scheme.hasSuffix("Plain") { return value }
        return "\(value)."
    }

    private static func alpha(_ n: Int) -> String {
        guard (1...32_767).contains(n) else { return String(n) }
        let letter = Character(UnicodeScalar(UInt8(65 + (n - 1) % 26)))
        return String(repeating: letter, count: (n - 1) / 26 + 1)
    }

    private static func roman(_ n: Int) -> String {
        guard (1...3_999).contains(n) else { return String(n) }
        let table: [(Int, String)] = [
            (1_000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"),
            (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")
        ]
        var remaining = n
        var out = ""
        for (value, symbol) in table {
            while remaining >= value {
                out += symbol
                remaining -= value
            }
        }
        return out
    }
}

// MARK: - Heuristic Platform-Independent Measurer

public struct HeuristicTextMeasurer: ScaledTextMeasuring, Sendable {
    private static let defaultLineSpacing = 1.2
    private static let indentStepPoints = 24.0

    public init() {}

    public func measure(
        _ body: TextBody,
        availableWidth: Length,
        defaultFontSize: Double = 18.0
    ) -> TextLayoutMetrics {
        measure(body, availableWidth: availableWidth, defaultFontSize: defaultFontSize, fontScale: 1.0)
    }

    package func measure(
        _ body: TextBody,
        availableWidth: Length,
        defaultFontSize: Double,
        fontScale: Double
    ) -> TextLayoutMetrics {
        let scale = (fontScale.isFinite && fontScale > 0) ? fontScale : 1.0
        let baseFontSize = ((defaultFontSize.isFinite && defaultFontSize > 0) ? defaultFontSize : 18.0) * scale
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
            let spaceBefore = max(0.0, (paragraph.style.spaceBeforePoints ?? 0.0) * scale)
            let spaceAfter = max(0.0, (paragraph.style.spaceAfterPoints ?? 0.0) * scale)
            let paragraphDefaultSize = Self.dominantFontSize(in: paragraph, fallback: baseFontSize, fontScale: scale)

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

            let hardSegments = Self.splitOnHardLineBreaks(
                paragraph: paragraph,
                defaultFontSize: paragraphDefaultSize,
                fontScale: scale
            )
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
            hasWidthConstraint: availableWidth > .zero,
            appliedFontScale: scale
        )

        if isVertical {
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

    private struct WrappedLine {
        let widthPoints: Double
        let maxFontSize: Double
    }

    private static func dominantFontSize(in paragraph: TextParagraph, fallback: Double, fontScale: Double) -> Double {
        var maxFound: Double?
        for run in paragraph.runs {
            if let size = run.style.fontSize, size.isFinite, size > 0 {
                let scaled = size * fontScale
                maxFound = max(maxFound ?? scaled, scaled)
            }
        }
        if let maxFound { return maxFound }
        if let endSize = paragraph.endParagraphStyle?.fontSize, endSize.isFinite, endSize > 0 {
            return endSize * fontScale
        }
        return fallback
    }

    private static func splitOnHardLineBreaks(
        paragraph: TextParagraph,
        defaultFontSize: Double,
        fontScale: Double
    ) -> [(graphemes: [KinsokuTextLayout.IndexedGrapheme], emptyFontSize: Double)] {
        var segments: [(graphemes: [KinsokuTextLayout.IndexedGrapheme], emptyFontSize: Double)] = []
        var current: [KinsokuTextLayout.IndexedGrapheme] = []
        var currentFallbackSize = defaultFontSize

        for (rIdx, run) in paragraph.runs.enumerated() {
            let rawSize = run.style.fontSize.flatMap { $0.isFinite && $0 > 0 ? $0 * fontScale : nil }
            let fontSize = rawSize ?? defaultFontSize
            let tracking = (run.style.characterSpacingPoints.flatMap { $0.isFinite ? $0 * fontScale : nil }) ?? 0.0
            currentFallbackSize = fontSize

            switch run.content {
            case .lineBreak:
                segments.append((current, currentFallbackSize))
                current = []
            case .text(let s):
                for ch in s {
                    current.append(makeGrapheme(ch, runIndex: rIdx, fontSize: fontSize, tracking: tracking))
                }
            case .field(_, _, let display):
                for ch in display {
                    current.append(makeGrapheme(ch, runIndex: rIdx, fontSize: fontSize, tracking: tracking))
                }
            }
        }
        segments.append((current, currentFallbackSize))
        return segments
    }

    private static func makeGrapheme(
        _ ch: Character,
        runIndex: Int,
        fontSize: Double,
        tracking: Double
    ) -> KinsokuTextLayout.IndexedGrapheme {
        let widthFactor = characterWidthFactor(ch)
        let advance = max(0.0, widthFactor * fontSize + (widthFactor > 0 ? tracking : 0.0))
        let isSpace = ch == " " || ch == "\t" || ch == "\u{00A0}"
        let isCJK = isCJKOrFullwidthCharacter(ch)
        let isWord = !isSpace && !isCJK && isLatinWordCharacter(ch)
        return KinsokuTextLayout.IndexedGrapheme(
            character: ch,
            runIndex: runIndex,
            fontSize: fontSize,
            advancePoints: advance,
            isWhitespace: isSpace,
            isCJKOrFullwidth: isCJK,
            isLatinWordChar: isWord
        )
    }

    private static func wrapSegment(
        _ segment: (graphemes: [KinsokuTextLayout.IndexedGrapheme], emptyFontSize: Double),
        limitPoints: Double,
        isVertical: Bool
    ) -> [WrappedLine] {
        guard !segment.graphemes.isEmpty else {
            return [WrappedLine(widthPoints: 0.0, maxFontSize: segment.emptyFontSize)]
        }

        var adjusted = segment.graphemes
        if isVertical {
            adjusted = adjusted.map { g in
                var copy = g
                copy.advancePoints = g.isCJKOrFullwidth ? g.fontSize : max(g.advancePoints, g.fontSize * 0.6)
                return copy
            }
        }

        let rawTokens = KinsokuTextLayout.tokenizeWithKinsoku(adjusted)
        guard limitPoints.isFinite else {
            let totalW = rawTokens.reduce(0.0) { $0 + $1.widthPoints }
            let trailingSpace = KinsokuTextLayout.trailingWhitespaceWidth(of: rawTokens)
            let maxF = rawTokens.reduce(segment.emptyFontSize) { max($0, $1.maxFontSize) }
            return [WrappedLine(widthPoints: max(0.0, totalW - trailingSpace), maxFontSize: maxF)]
        }

        var lines: [WrappedLine] = []
        var lineTokens: [KinsokuTextLayout.BreakToken] = []
        var lineWidth = 0.0
        var lineMaxFont = segment.emptyFontSize

        func flushLine() {
            let visibleW = max(0.0, lineWidth - KinsokuTextLayout.trailingWhitespaceWidth(of: lineTokens))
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
                for g in token.graphemes {
                    if !lineTokens.isEmpty && (lineWidth + g.advancePoints > limitPoints) {
                        flushLine()
                    }
                    let single = KinsokuTextLayout.BreakToken(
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
        hasWidthConstraint: Bool,
        appliedFontScale: Double
    ) -> Int {
        var scale = 100
        if appliedFontScale == 1.0, case .shrinkText(let explicitScale, _) = body.autofit {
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

    package static func isCJKOrFullwidthCharacter(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            let v = scalar.value
            if (0x1100...0x11FF).contains(v)
                || (0x2600...0x27BF).contains(v)
                || (0x2E80...0x9FFF).contains(v)
                || (0xAC00...0xD7AF).contains(v)
                || (0xF900...0xFAFF).contains(v)
                || (0xFE10...0xFE6F).contains(v)
                || (0xFF01...0xFF60).contains(v)
                || (0xFFE0...0xFFE6).contains(v)
                || (0x1F1E6...0x1F1FF).contains(v)
                || (0x1F300...0x1FAFF).contains(v)
                || (0x20000...0x323AF).contains(v) {
                return true
            }
        }
        return false
    }

    package static func isLatinWordCharacter(_ ch: Character) -> Bool {
        guard let first = ch.unicodeScalars.first else { return false }
        if ch == "-" || ch == "_" || ch == "'" || ch == "\u{2019}" {
            return true
        }
        return first.properties.isAlphabetic || first.properties.numericType != nil
    }

    package static func isInseparableCharacter(_ ch: Character) -> Bool {
        ch == "\u{2026}" || ch == "\u{2025}" || ch == "\u{2014}" || ch == "\u{2015}"
    }

    private static let lineStartProhibitedSet: Set<Character> = [
        ")", "]", "}", "›", "»", "’", "”",
        "）", "］", "｝", "〉", "》", "」", "』", "】", "〕", "〗", "〘", "〙", "〛", "｠", "｣",
        ".", ",", ":", ";", "!", "?",
        "、", "。", "，", "．", "・", "：", "；", "？", "！", "‼", "⁇", "⁈", "⁉", "｡", "､", "･",
        "ー", "ｰ", "々", "〻", "ゝ", "ゞ", "ヽ", "ヾ", "‐", "゠", "–", "〜", "～",
        "ぁ", "ぃ", "ぅ", "ぇ", "ぉ", "っ", "ゃ", "ゅ", "ょ", "ゎ", "ゕ", "ゖ",
        "ァ", "ィ", "ゥ", "ェ", "ォ", "ッ", "ャ", "ュ", "ョ", "ヮ", "ヵ", "ヶ",
        "ｧ", "ｨ", "ｩ", "ｪ", "ｫ", "ｯ", "ｬ", "ｭ", "ｮ",
        "°", "′", "″", "℃", "%", "％", "‰"
    ]

    private static let lineEndProhibitedSet: Set<Character> = [
        "(", "[", "{", "‹", "«", "‘", "“",
        "（", "［", "｛", "〈", "《", "「", "『", "【", "〔", "〖", "〘", "〚", "｟", "｢",
        "$", "£", "¥", "€", "₩", "＄", "￡", "￥", "￦"
    ]

    package static func isLineStartProhibited(_ ch: Character) -> Bool {
        if lineStartProhibitedSet.contains(ch) {
            return true
        }
        if let v = ch.unicodeScalars.first?.value, (0x31F0...0x31FF).contains(v) {
            return true
        }
        return false
    }

    package static func isLineEndProhibited(_ ch: Character) -> Bool {
        lineEndProhibitedSet.contains(ch)
    }
}

// MARK: - CoreText Font Cache & Native Measurer (Apple Platforms)

#if canImport(CoreText)
package enum CoreTextFontCache {
    package struct ResolvedCTFont: @unchecked Sendable {
        package let font: CTFont
        package let syntheticBold: Bool
    }

    private struct CacheKey: Hashable {
        let name: String
        let sizeTenths: Int
        let bold: Bool
        let italic: Bool
    }

    private final class Storage: @unchecked Sendable {
        private let lock = NSLock()
        private var resolvedCache: [CacheKey: ResolvedCTFont] = [:]
        private var installedLookup: [String: String?] = [:]

        func resolve(
            candidates: [String?],
            fallback: String,
            size: CGFloat,
            bold: Bool,
            italic: Bool
        ) -> ResolvedCTFont {
            let quantized = max(1, Int((Double(size) * 10.0).rounded()))
            let primaryName = candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? fallback
            let key = CacheKey(
                name: "\(primaryName)|\(fallback)",
                sizeTenths: quantized,
                bold: bold,
                italic: italic
            )

            lock.lock()
            if let hit = resolvedCache[key] {
                lock.unlock()
                return hit
            }
            lock.unlock()

            let ptSize = CGFloat(quantized) / 10.0
            var baseFont: CTFont?
            for case let rawName? in candidates {
                let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("+") else { continue }
                if let matchedName = matchedInstalledFontName(for: trimmed) {
                    baseFont = CTFontCreateWithName(matchedName as CFString, ptSize, nil)
                    break
                }
                if let aliased = CoreTextFontCache.alias(for: trimmed),
                   let matchedAlias = matchedInstalledFontName(for: aliased) {
                    baseFont = CTFontCreateWithName(matchedAlias as CFString, ptSize, nil)
                    break
                }
            }

            let unwrappedBase: CTFont
            if let baseFont {
                unwrappedBase = baseFont
            } else if let fbName = matchedInstalledFontName(for: fallback) {
                unwrappedBase = CTFontCreateWithName(fbName as CFString, ptSize, nil)
            } else {
                unwrappedBase = CTFontCreateWithName(fallback as CFString, ptSize, nil)
            }

            let resolved = Self.applyTraits(unwrappedBase, bold: bold, italic: italic, size: ptSize)
            lock.lock()
            if resolvedCache.count >= 2_048 {
                resolvedCache.removeAll(keepingCapacity: true)
            }
            resolvedCache[key] = resolved
            lock.unlock()
            return resolved
        }

        private func matchedInstalledFontName(for requested: String) -> String? {
            let norm = CoreTextFontCache.normalized(requested)
            guard !norm.isEmpty else { return nil }

            lock.lock()
            if let cached = installedLookup[norm] {
                lock.unlock()
                return cached
            }
            lock.unlock()

            var foundPostScript: String?
            let descriptor = CTFontDescriptorCreateWithAttributes(
                [kCTFontFamilyNameAttribute: requested] as CFDictionary
            )
            let byFamily = CTFontCreateWithFontDescriptor(descriptor, 12.0, nil)
            if CoreTextFontCache.normalized(CTFontCopyFamilyName(byFamily) as String) == norm {
                foundPostScript = CTFontCopyPostScriptName(byFamily) as String
            } else {
                let byName = CTFontCreateWithName(requested as CFString, 12.0, nil)
                let ps = CTFontCopyPostScriptName(byName) as String
                let full = CTFontCopyFullName(byName) as String
                let fam = CTFontCopyFamilyName(byName) as String
                if CoreTextFontCache.normalized(ps) == norm
                    || CoreTextFontCache.normalized(full) == norm
                    || CoreTextFontCache.normalized(fam) == norm {
                    foundPostScript = ps
                }
            }

            lock.lock()
            if installedLookup.count >= 1_024 {
                installedLookup.removeAll(keepingCapacity: true)
            }
            installedLookup[norm] = foundPostScript
            lock.unlock()
            return foundPostScript
        }

        private static func applyTraits(
            _ font: CTFont,
            bold: Bool,
            italic: Bool,
            size: CGFloat
        ) -> ResolvedCTFont {
            guard bold || italic else {
                return ResolvedCTFont(font: font, syntheticBold: false)
            }
            var wanted: CTFontSymbolicTraits = []
            if bold { wanted.insert(.traitBold) }
            if italic { wanted.insert(.traitItalic) }
            if let styled = CTFontCreateCopyWithSymbolicTraits(font, size, nil, wanted, wanted) {
                return ResolvedCTFont(font: styled, syntheticBold: false)
            }
            var result = font
            var syntheticBold = bold
            if bold, let boldFont = CTFontCreateCopyWithSymbolicTraits(font, size, nil, .traitBold, .traitBold) {
                result = boldFont
                syntheticBold = false
            }
            if italic {
                var skew = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
                result = CTFontCreateCopyWithAttributes(result, size, &skew, nil)
            }
            return ResolvedCTFont(font: result, syntheticBold: syntheticBold)
        }
    }

    private static let storage = Storage()

    package static func resolve(
        candidates: [String?],
        fallback: String,
        size: CGFloat,
        bold: Bool,
        italic: Bool
    ) -> ResolvedCTFont {
        storage.resolve(candidates: candidates, fallback: fallback, size: size, bold: bold, italic: italic)
    }

    package static func normalized(_ name: String) -> String {
        name.lowercased().filter { !$0.isWhitespace && $0 != "-" }
    }

    package static func alias(for name: String) -> String? {
        let key = normalized(name)
        let table: [(prefixes: [String], replacement: String)] = [
            (
                [
                    "yugothic", "游ゴシック", "meiryo", "メイリオ", "msgothic", "mspgothic",
                    "ｍｓゴシック", "ｍｓｐゴシック", "bizud", "notosansjp", "notosanscjk"
                ],
                "Hiragino Sans"
            ),
            (["yumincho", "游明朝", "msmincho", "mspmincho", "ｍｓ明朝", "ｍｓｐ明朝"], "Hiragino Mincho ProN"),
            (["dengxian", "等线", "microsoftyahei", "simhei", "simsun"], "PingFang SC"),
            (["malgungothic", "맑은고딕"], "Apple SD Gothic Neo"),
            (["aptos", "calibri", "segoeui", "arial", "tahoma", "verdana"], "Helvetica Neue"),
            (["cambria", "timesnewroman", "georgia"], "Times New Roman"),
            (["consolas", "couriernew", "cascadia"], "Menlo")
        ]
        return table.first { entry in entry.prefixes.contains { key.hasPrefix($0) } }?.replacement
    }
}

public struct CoreTextMeasurer: ScaledTextMeasuring, Sendable {
    private static let indentStepPoints: CGFloat = 24.0

    public init() {}

    public func measure(
        _ body: TextBody,
        availableWidth: Length,
        defaultFontSize: Double = 18.0
    ) -> TextLayoutMetrics {
        measure(body, availableWidth: availableWidth, defaultFontSize: defaultFontSize, fontScale: 1.0)
    }

    package func measure(
        _ body: TextBody,
        availableWidth: Length,
        defaultFontSize: Double,
        fontScale: Double
    ) -> TextLayoutMetrics {
        let scale = (fontScale.isFinite && fontScale > 0) ? fontScale : 1.0
        let baseFontSize = CGFloat(((defaultFontSize.isFinite && defaultFontSize > 0) ? defaultFontSize : 18.0) * scale)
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

        let attributed = Self.buildAttributedString(
            for: body,
            defaultFontSize: baseFontSize,
            fontScale: CGFloat(scale),
            isVertical: isVertical
        )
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

        var recommendedScale = 100
        if scale == 1.0, case .shrinkText(let explicitScale, _) = body.autofit {
            recommendedScale = min(max(explicitScale, 25), 100)
        }
        if availableWidth > .zero && singleColumnLimitPoints > 0 && maxLineAdvance > singleColumnLimitPoints {
            let ratio = Int(floor((Double(singleColumnLimitPoints) / Double(maxLineAdvance)) * 100.0))
            recommendedScale = min(recommendedScale, min(max(ratio, 25), 100))
        }

        if isVertical {
            let flowExtent = max(Double(suggestedSize.height), Double(maxLineAdvance))
            let stackExtent = Double(suggestedSize.width) / Double(colCount)
            return TextLayoutMetrics(
                lineCount: lineCount,
                requiredHeight: Length.pt(flowExtent) + flowPadding,
                widestLine: Length.pt(stackExtent) + stackPadding,
                recommendedFontScalePercent: recommendedScale
            )
        } else {
            let totalSingleColumnHeight = Double(suggestedSize.height)
            let balancedHeight = totalSingleColumnHeight / Double(colCount)
            let activeCols = min(colCount, max(1, lineCount))
            let totalWidthPoints: Double
            if activeCols <= 1 || singleColumnLimitPoints <= 0 {
                totalWidthPoints = max(Double(maxLineAdvance), Double(suggestedSize.width))
            } else {
                let colSpan = Double(singleColumnLimitPoints) + body.columnSpacing.points
                totalWidthPoints = Double(activeCols - 1) * colSpan
                    + min(Double(singleColumnLimitPoints), Double(maxLineAdvance))
            }
            return TextLayoutMetrics(
                lineCount: lineCount,
                requiredHeight: Length.pt(balancedHeight) + stackPadding,
                widestLine: Length.pt(totalWidthPoints),
                recommendedFontScalePercent: recommendedScale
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
        fontScale: CGFloat = 1.0,
        isVertical: Bool
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        var numbering: [Int: Int] = [:]

        for (pIndex, paragraph) in body.paragraphs.enumerated() {
            if pIndex > 0 {
                let prev = body.paragraphs[pIndex - 1]
                let prevStyle = prev.endParagraphStyle ?? TextStyle()
                let prevParagraphStyle = makeCTParagraphStyle(for: prev, fontScale: fontScale)
                let nlAttrs = makeAttributes(
                    style: prevStyle,
                    paragraphStyle: prevParagraphStyle,
                    defaultFontSize: defaultFontSize,
                    fontScale: fontScale,
                    isVertical: isVertical,
                    sampleText: "\n"
                )
                result.append(NSAttributedString(string: "\n", attributes: nlAttrs))
            }

            let ctParagraphStyle = makeCTParagraphStyle(for: paragraph, fontScale: fontScale)
            let level = paragraph.style.indentLevel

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
                    fontScale: fontScale,
                    isVertical: isVertical,
                    sampleText: prefix
                )
                result.append(NSAttributedString(string: prefix, attributes: bAttrs))
            case .numbered(let scheme, let startAt) where !paragraph.plainText.isEmpty:
                let idx = numbering[level].map { $0 == Int.max ? $0 : $0 + 1 } ?? startAt
                numbering[level] = idx
                let bStyle = paragraph.runs.first?.style ?? paragraph.endParagraphStyle ?? TextStyle()
                let prefix = "\(KinsokuTextLayout.autoNumber(idx, scheme: scheme)) "
                let bAttrs = makeAttributes(
                    style: bStyle,
                    paragraphStyle: ctParagraphStyle,
                    defaultFontSize: defaultFontSize,
                    fontScale: fontScale,
                    isVertical: isVertical,
                    sampleText: prefix
                )
                result.append(NSAttributedString(string: prefix, attributes: bAttrs))
            default:
                numbering[level] = nil
            }
            numbering = numbering.filter { $0.key <= level }

            var appendedContent = false
            for run in paragraph.runs {
                let textPiece: String
                switch run.content {
                case .text(let s):
                    textPiece = s
                case .lineBreak:
                    textPiece = "\u{2028}"
                case .field(_, _, let display):
                    textPiece = display
                }

                guard !textPiece.isEmpty else { continue }
                let attrs = makeAttributes(
                    style: run.style,
                    paragraphStyle: ctParagraphStyle,
                    defaultFontSize: defaultFontSize,
                    fontScale: fontScale,
                    isVertical: isVertical,
                    sampleText: textPiece
                )
                result.append(NSAttributedString(string: textPiece, attributes: attrs))
                appendedContent = true
            }

            if !appendedContent {
                let emptyStyle = paragraph.endParagraphStyle ?? TextStyle()
                let attrs = makeAttributes(
                    style: emptyStyle,
                    paragraphStyle: ctParagraphStyle,
                    defaultFontSize: defaultFontSize,
                    fontScale: fontScale,
                    isVertical: isVertical,
                    sampleText: " "
                )
                result.append(NSAttributedString(string: "\u{200B}", attributes: attrs))
            }
        }

        return result
    }

    private static func makeCTParagraphStyle(
        for paragraph: TextParagraph,
        fontScale: CGFloat
    ) -> CTParagraphStyle {
        var lineHeightMultiple = CGFloat(max(0.5, paragraph.style.lineSpacingMultiple ?? 1.2))
        var spaceBefore = CGFloat(max(0.0, paragraph.style.spaceBeforePoints ?? 0.0)) * fontScale
        var spaceAfter = CGFloat(max(0.0, paragraph.style.spaceAfterPoints ?? 0.0)) * fontScale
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
        fontScale: CGFloat,
        isVertical: Bool,
        sampleText: String
    ) -> [NSAttributedString.Key: Any] {
        let size: CGFloat
        if let s = style.fontSize, s.isFinite, s > 0 {
            size = CGFloat(s) * fontScale
        } else {
            size = defaultFontSize
        }

        let containsEastAsian = sampleText.unicodeScalars.contains {
            (0x2E80...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value)
        }

        let candidates: [String?] = containsEastAsian
            ? [style.fonts.eastAsian, style.fonts.latin]
            : [style.fonts.latin, style.fonts.eastAsian]
        let fallback = containsEastAsian ? "Hiragino Sans" : "Helvetica Neue"
        let resolved = CoreTextFontCache.resolve(
            candidates: candidates,
            fallback: fallback,
            size: size,
            bold: style.isBold == true,
            italic: style.isItalic == true
        )

        var attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): resolved.font,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraphStyle
        ]

        if let tracking = style.characterSpacingPoints, tracking.isFinite, tracking != 0 {
            attrs[NSAttributedString.Key(kCTKernAttributeName as String)] = CGFloat(tracking) * fontScale
        }
        if isVertical {
            attrs[NSAttributedString.Key(kCTVerticalFormsAttributeName as String)] = true
        }
        return attrs
    }
}
#endif
