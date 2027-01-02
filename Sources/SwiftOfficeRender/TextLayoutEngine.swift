import Foundation
#if canImport(WASILibc)
import WASILibc
#elseif canImport(ucrt)
import ucrt
#endif
import SwiftOfficeCore

// MARK: - Shared Kinsoku Tokenizer and Styled-Run Layout

package struct KinsokuStyledSpan: Sendable {
    package var text: String
    package var style: TextStyle
    package var hyperlink: OfficeHyperlink?
    package var fontSize: Double
    package var widthPoints: Double
    /// Space added after each character to fill a justified line; empty when there is none.
    package var extraAdvances: [Double] = []
    package var context = TextContext()
}

package struct KinsokuLaidOutLine: Sendable {
    package var spans: [KinsokuStyledSpan]
    package var bullet: [KinsokuStyledSpan]
    package var indentPoints: Double
    package var bulletOffsetPoints: Double
    package var availableWidthPoints: Double
    package var textWidthPoints: Double
    package var maxFontSize: Double
    package var lineHeightPoints: Double
    package var spacingBefore: Double
    package var spacingAfter: Double
    package var alignment: OfficeTextAlignment
    package var isRightToLeft: Bool
    package var isLastInSegment: Bool
    package var hadTrailingWhitespace: Bool = false
    /// The line is justified to its full available width.
    package var isStretched: Bool = false
    /// Index of its paragraph in the text.
    package var paragraph = 0

    /// From the top of the line. What a line is higher or lower than usual is above the text for three quarters, as measured
    /// in PowerPoint for Mac 16.
    package var baselinePoints: Double { lineHeightPoints * ParagraphStyle.shareAboveText + maxFontSize * 0.03 }

    /// Where the bullet starts. It goes with text that is centered or on the other side.
    package var bulletStartPoints: Double {
        let slack = availableWidthPoints - textWidthPoints
        let shift: Double = switch alignment {
        case .center: isRightToLeft ? -slack / 2 : slack / 2
        case .trailing: isRightToLeft ? 0 : slack
        case .leading: isRightToLeft ? -slack : 0
        case .justified, .distributed: 0
        }
        return bulletOffsetPoints + shift
    }
}

package enum KinsokuTextLayout {
    /// Invisible, but a line may end behind it, with a hyphen then.
    package static let softHyphen: Character = "\u{00AD}"

    package struct IndexedGrapheme {
        var character: Character
        var runIndex: Int
        var fontSize: Double
        var advancePoints: Double
        var isWhitespace: Bool
        var isCJKOrFullwidth: Bool
        var isLatinWordChar: Bool
        /// Width of the hyphen that a soft hyphen turns into at the end of a line.
        var hyphenPoints = 0.0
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
        let base = buildBaseTokens(graphemes)
        guard base.count > 1 else { return base }
        let forwardBound = bindForwardProhibitedTokens(base)
        return bindBackwardProhibitedTokens(forwardBound)
    }

    private static func buildBaseTokens(_ graphemes: [IndexedGrapheme]) -> [BreakToken] {
        var base: [BreakToken] = []
        var i = 0
        while i < graphemes.count {
            let g = graphemes[i]
            if g.isWhitespace {
                var (group, w, mf) = ([g], g.advancePoints, g.fontSize)
                i += 1
                while i < graphemes.count && graphemes[i].isWhitespace {
                    group.append(graphemes[i])
                    w += graphemes[i].advancePoints
                    mf = max(mf, graphemes[i].fontSize)
                    i += 1
                }
                base.append(BreakToken(graphemes: group, widthPoints: w, maxFontSize: mf, isAllWhitespace: true))
            } else if HeuristicTextMeasurer.isInseparableCharacter(g.character) {
                var (group, w, mf) = ([g], g.advancePoints, g.fontSize)
                i += 1
                while i < graphemes.count && graphemes[i].character == g.character {
                    group.append(graphemes[i])
                    w += graphemes[i].advancePoints
                    mf = max(mf, graphemes[i].fontSize)
                    i += 1
                }
                base.append(BreakToken(graphemes: group, widthPoints: w, maxFontSize: mf, isAllWhitespace: false))
            } else if g.isLatinWordChar {
                var (group, w, mf) = ([g], g.advancePoints, g.fontSize)
                i += 1
                while i < graphemes.count && graphemes[i].isLatinWordChar {
                    let next = graphemes[i]
                    group.append(next)
                    w += next.advancePoints
                    mf = max(mf, next.fontSize)
                    i += 1
                    if next.character == "-" || next.character == softHyphen { break }
                }
                base.append(BreakToken(graphemes: group, widthPoints: w, maxFontSize: mf, isAllWhitespace: false))
            } else {
                base.append(BreakToken(
                    graphemes: [g], widthPoints: g.advancePoints,
                    maxFontSize: g.fontSize, isAllWhitespace: false
                ))
                i += 1
            }
        }
        return base
    }

    private static func bindForwardProhibitedTokens(_ base: [BreakToken]) -> [BreakToken] {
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
        return forwardBound
    }

    private static func bindBackwardProhibitedTokens(_ tokens: [BreakToken]) -> [BreakToken] {
        var result: [BreakToken] = []
        result.reserveCapacity(tokens.count)
        for token in tokens {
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
}

// MARK: - Paragraph Line Layout and Auto-Numbering

extension KinsokuTextLayout {
    private struct ParagraphLayoutParams {
        let baseSize: Double
        /// Where the first line starts, and the others.
        let starts: (first: Double, others: Double)
        let bulletOffset: Double
        let width: Double
        let wraps: Bool
        let lineHeight: (Double) -> Double
        let alignment: OfficeTextAlignment
        let isRightToLeft: Bool

        func available(isFirst: Bool) -> Double { max(1, width - (isFirst ? starts.first : starts.others)) }
    }

    package static func layoutLines(
        body: TextBody,
        columnWidthPoints: Double,
        fontScale: Double = 1.0,
        lineReduction: Double = 0.0,
        defaultFontSize: Double = 18.0,
        theme: Theme,
        usesMajorFont: Bool = false
    ) -> [KinsokuLaidOutLine] {
        let measure = { (style: TextStyle, text: String, size: Double, context: TextContext) -> [Double] in
            OfficeTextFont.resolve(style, theme: theme, usesMajor: usesMajorFont)
                .advances(of: text, context: context, style: style, fontSize: size, fontScale: fontScale)
        }
        var allLines: [KinsokuLaidOutLine] = []
        var numbering: [Int: Int] = [:]

        for (place, paragraph) in body.paragraphs.enumerated() {
            let pStyle = paragraph.style
            let firstRunStyle = paragraph.runs.first(where: {
                if case .lineBreak = $0.content { return false }
                return true
            })?.style ?? paragraph.endParagraphStyle ?? TextStyle()
            let baseSize = max(1.0, (firstRunStyle.fontSize ?? defaultFontSize) * fontScale)

            let isRightToLeft = pStyle.isRightToLeft
            let bullet = resolveBullet(
                paragraph: paragraph,
                firstRunStyle: firstRunStyle,
                baseSize: baseSize,
                fontScale: fontScale,
                numbering: &numbering,
                measure: measure
            )

            let bulletWidth = bullet.reduce(0) { $0 + $1.widthPoints }
            let starts = pStyle.starts(bulletWidth: bullet.isEmpty ? nil : bulletWidth)
            let params = ParagraphLayoutParams(
                baseSize: baseSize,
                starts: (starts.first, starts.margin),
                // From right to left, the margin and the bullet in it are on the right.
                bulletOffset: isRightToLeft ? columnWidthPoints - starts.bullet - bulletWidth : starts.bullet,
                width: columnWidthPoints,
                wraps: body.wrapsText,
                lineHeight: { pStyle.lineHeight(of: $0, scale: fontScale, reduction: lineReduction) },
                alignment: pStyle.alignment ?? (isRightToLeft ? .trailing : .leading),
                isRightToLeft: isRightToLeft
            )

            var paragraphLines: [KinsokuLaidOutLine] = []
            for segRuns in splitIntoHardSegments(TextRun.directed(paragraph.runs, isRightToLeft: isRightToLeft)) {
                let segGraphemes = collectSegmentGraphemes(
                    segRuns: segRuns,
                    defaultFontSize: defaultFontSize,
                    fontScale: fontScale,
                    measure: measure
                )
                if segGraphemes.isEmpty {
                    paragraphLines.append(makeEmptySegmentLine(params: params, isFirst: paragraphLines.isEmpty))
                } else {
                    let tokens = tokenizeWithKinsoku(segGraphemes)
                    paragraphLines.append(contentsOf: wrapSegmentTokens(
                        tokens: tokens, segRuns: segRuns, params: params, isFirst: paragraphLines.isEmpty
                    ))
                }
            }

            if !paragraphLines.isEmpty {
                paragraphLines[0].bullet = bullet
            }
            if !paragraphLines.isEmpty {
                let space = pStyle.space(around: paragraph.largestSize(default: defaultFontSize) * fontScale, scale: fontScale)
                // PowerPoint leaves no space at the ends of a text, unless the file asks for it.
                if place > 0 || body.spacesEnds == true { paragraphLines[0].spacingBefore = space.before }
                if place < body.paragraphs.count - 1 || body.spacesEnds == true {
                    paragraphLines[paragraphLines.count - 1].spacingAfter += space.after
                }
            }
            if params.alignment == .justified || params.alignment == .distributed {
                for index in paragraphLines.indices {
                    stretch(&paragraphLines[index])
                    if isRightToLeft, !paragraphLines[index].isStretched { paragraphLines[index].alignment = .trailing }
                }
            }
            for index in paragraphLines.indices { paragraphLines[index].paragraph = place }
            allLines.append(contentsOf: paragraphLines)
        }

        return allLines
    }

    /// Fills a justified line to the margin: at spaces and beside East Asian characters, or between all
    /// characters when it has neither. `.justified` leaves a paragraph's last line as it is.
    private static func stretch(_ line: inout KinsokuLaidOutLine) {
        guard line.alignment == .distributed || !line.isLastInSegment else { return }
        let characters = line.spans.flatMap { Array($0.text) }
        guard characters.count > 1 else { return }
        // Letters that connect are never pulled apart.
        if line.spans.contains(where: \.needsShaping), !characters.contains(where: \.isWhitespace) { return }
        line.isStretched = true
        let slack = line.availableWidthPoints - line.textWidthPoints
        guard slack > 0.25 else { return }

        func isSpace(_ character: Character) -> Bool { character == " " || character == "\u{00A0}" }
        let isWide = characters.map { HeuristicTextMeasurer.isCJKOrFullwidthCharacter($0) }
        var gaps = (0..<(characters.count - 1)).map { index in
            isSpace(characters[index])
                || ((isWide[index] || isWide[index + 1]) && !isSpace(characters[index + 1]))
        }
        if !gaps.contains(true) { gaps = gaps.map { _ in true } }
        let share = slack / Double(gaps.filter { $0 }.count)

        var start = 0
        for index in line.spans.indices {
            let end = start + line.spans[index].text.count
            line.spans[index].extraAdvances = (start..<end).map { $0 < gaps.count && gaps[$0] ? share : 0 }
            line.spans[index].widthPoints += line.spans[index].extraAdvances.reduce(0, +)
            start = end
        }
        line.textWidthPoints = line.availableWidthPoints
    }

    /// Size of `body` laid out at `width`, with the advances and line heights that the painters use.
    package static func size(
        of body: TextBody, width: Double, defaultFontSize: Double, theme: Theme = .office
    ) -> (width: Double, height: Double) {
        let insets = body.insets
        let lines = layoutLines(
            body: body,
            columnWidthPoints: max(1, width - insets.leading.points - insets.trailing.points),
            defaultFontSize: defaultFontSize,
            theme: theme
        )
        let height = lines.reduce(0.0) { $0 + $1.spacingBefore + $1.lineHeightPoints + $1.spacingAfter }
        return (lines.map { $0.indentPoints + $0.textWidthPoints }.max() ?? 0, height + insets.top.points + insets.bottom.points)
    }

    private static func resolveBullet(
        paragraph: TextParagraph,
        firstRunStyle: TextStyle,
        baseSize: Double,
        fontScale: Double,
        numbering: inout [Int: Int],
        measure: (TextStyle, String, Double, TextContext) -> [Double]
    ) -> [KinsokuStyledSpan] {
        let pStyle = paragraph.style
        let level = pStyle.indentLevel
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

        guard let bulletString else { return [] }
        let bStyle = pStyle.bulletStyle(beside: firstRunStyle, size: baseSize, scale: fontScale)
        let size = bStyle.fontSize ?? baseSize
        return TextRun.directed([TextRun(bulletString, style: bStyle)], isRightToLeft: pStyle.isRightToLeft).map { run in
            KinsokuStyledSpan(
                text: run.shownText, style: run.style, hyperlink: nil, fontSize: size,
                widthPoints: measure(run.style, run.shownText, size, TextContext()).reduce(0, +)
            )
        }
    }

    private static func splitIntoHardSegments(_ runs: [TextRun]) -> [[TextRun]] {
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

    private static func collectSegmentGraphemes(
        segRuns: [TextRun],
        defaultFontSize: Double,
        fontScale: Double,
        measure: (TextStyle, String, Double, TextContext) -> [Double]
    ) -> [IndexedGrapheme] {
        var segGraphemes: [IndexedGrapheme] = []
        for (rIdx, run) in segRuns.enumerated() {
            let text = run.shownText
            guard !text.isEmpty else { continue }
            let rSize = max(1.0, (run.style.fontSize ?? defaultFontSize) * fontScale)
            let context = TextContext(
                before: segRuns[..<rIdx].last { !$0.plainText.isEmpty }?.plainText.last,
                after: segRuns[(rIdx + 1)...].first { !$0.plainText.isEmpty }?.plainText.first
            )
            let hyphen = text.contains(softHyphen) ? measure(run.style, "-", rSize, TextContext()).reduce(0, +) : 0
            for (ch, adv) in zip(text, measure(run.style, text, rSize, context)) where ch != "\n" && ch != "\r" {
                let isSpace = ch == " " || ch == "\t" || ch == "\u{00A0}"
                let isCJK = HeuristicTextMeasurer.isCJKOrFullwidthCharacter(ch)
                let isWord = !isSpace && !isCJK && HeuristicTextMeasurer.isLatinWordCharacter(ch)
                segGraphemes.append(IndexedGrapheme(
                    character: ch, runIndex: rIdx, fontSize: rSize, advancePoints: adv,
                    isWhitespace: isSpace, isCJKOrFullwidth: isCJK, isLatinWordChar: isWord,
                    hyphenPoints: ch == softHyphen ? hyphen : 0
                ))
            }
        }
        return segGraphemes
    }

    private static func makeEmptySegmentLine(params: ParagraphLayoutParams, isFirst: Bool) -> KinsokuLaidOutLine {
        KinsokuLaidOutLine(
            spans: [],
            bullet: [],
            indentPoints: params.isRightToLeft ? 0 : isFirst ? params.starts.first : params.starts.others,
            bulletOffsetPoints: params.bulletOffset,
            availableWidthPoints: params.available(isFirst: isFirst),
            textWidthPoints: 0.0,
            maxFontSize: params.baseSize,
            lineHeightPoints: params.lineHeight(params.baseSize),
            spacingBefore: 0.0,
            spacingAfter: 0.0,
            alignment: params.alignment,
            isRightToLeft: params.isRightToLeft,
            isLastInSegment: true
        )
    }

    private static func wrapSegmentTokens(
        tokens: [BreakToken],
        segRuns: [TextRun],
        params: ParagraphLayoutParams,
        isFirst: Bool
    ) -> [KinsokuLaidOutLine] {
        var lineTokens: [BreakToken] = []
        var lineWidth = 0.0
        var lineMaxFont = params.baseSize
        var segLines: [KinsokuLaidOutLine] = []

        func flushSegLine(isLast: Bool) {
            if !isLast, let token = lineTokens.indices.last, let end = lineTokens[token].graphemes.indices.last {
                let width = lineTokens[token].graphemes[end].hyphenPoints
                if width > 0 {
                    lineTokens[token].graphemes[end].character = "-"
                    lineTokens[token].graphemes[end].advancePoints = width
                    lineWidth += width
                }
            }
            let trailW = trailingWhitespaceWidth(of: lineTokens)
            let visibleW = max(0.0, lineWidth - trailW)
            let spans = buildSpans(from: lineTokens, runs: segRuns)
            segLines.append(KinsokuLaidOutLine(
                spans: spans,
                bullet: [],
                indentPoints: params.isRightToLeft ? 0 : isFirst && segLines.isEmpty ? params.starts.first : params.starts.others,
                bulletOffsetPoints: params.bulletOffset,
                availableWidthPoints: params.available(isFirst: isFirst && segLines.isEmpty),
                textWidthPoints: visibleW,
                maxFontSize: lineMaxFont,
                lineHeightPoints: params.lineHeight(lineMaxFont),
                spacingBefore: 0.0,
                spacingAfter: 0.0,
                alignment: params.alignment,
                isRightToLeft: params.isRightToLeft,
                isLastInSegment: isLast,
                hadTrailingWhitespace: trailW > 0
            ))
            lineTokens.removeAll(keepingCapacity: true)
            lineWidth = 0.0
            lineMaxFont = params.baseSize
        }

        // The first line can have another width than the rest.
        var breakLimit: Double { params.wraps ? params.available(isFirst: isFirst && segLines.isEmpty) : .greatestFiniteMagnitude }
        for token in tokens {
            // Spaces are dropped where a line wraps, not where the text starts with them.
            if lineTokens.isEmpty && token.isAllWhitespace && !segLines.isEmpty { continue }
            // shortcut: a word also needs the room of its hyphen where the rest of it would be narrower than that.
            let needed = token.nonWhitespaceWidth + (token.graphemes.last?.hyphenPoints ?? 0)
            if breakLimit.isFinite && !lineTokens.isEmpty && (lineWidth + needed > breakLimit) {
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
                        graphemes: [g], widthPoints: g.advancePoints,
                        maxFontSize: g.fontSize, isAllWhitespace: g.isWhitespace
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
        return segLines
    }

    private static func buildSpans(
        from tokens: [BreakToken],
        runs: [TextRun]
    ) -> [KinsokuStyledSpan] {
        var flat: [IndexedGrapheme] = []
        for t in tokens {
            flat.append(contentsOf: t.graphemes)
        }
        while let last = flat.last, last.isWhitespace {
            flat.removeLast()
        }
        guard !flat.isEmpty else { return [] }

        var spans: [KinsokuStyledSpan] = []
        var curIdx = flat[0].runIndex
        var curText = ""
        var curWidth = 0.0
        var curSize = flat[0].fontSize

        for g in flat where g.character != softHyphen {
            if g.runIndex != curIdx {
                let run = runs[curIdx]
                spans.append(KinsokuStyledSpan(
                    text: curText, style: run.style, hyperlink: run.hyperlink,
                    fontSize: curSize, widthPoints: curWidth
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
                text: curText, style: run.style, hyperlink: run.hyperlink,
                fontSize: curSize, widthPoints: curWidth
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

// MARK: - Heuristic Character Metrics, Kinsoku Classification and Line Wrapping

extension HeuristicTextMeasurer {
    struct WrappedLine {
        let widthPoints: Double
        let maxFontSize: Double
    }

    static func dominantFontSize(
        in paragraph: TextParagraph,
        fallback: Double,
        fontScale: Double
    ) -> Double {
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

    static func distributeAcrossColumns(lineHeights: [Double], columns: Int) -> Double {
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
        return max(maxColumnHeight, currentColumnHeight)
    }

    static func computeRecommendedScale(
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

    static func splitOnHardLineBreaks(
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
            let tracking = (run.style.characterSpacing.flatMap { $0.isFinite ? $0 * fontScale : nil }) ?? 0.0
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

    static func wrapSegment(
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
            if lineTokens.isEmpty && token.isAllWhitespace { continue }
            if !lineTokens.isEmpty && (lineWidth + token.nonWhitespaceWidth > limitPoints) {
                flushLine()
                if token.isAllWhitespace { continue }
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
                        graphemes: [g], widthPoints: g.advancePoints,
                        maxFontSize: g.fontSize, isAllWhitespace: g.isWhitespace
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
        if ch.isASCII { return false }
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
        if let ascii = ch.asciiValue {
            return (0x61...0x7A).contains(ascii | 0x20) || (0x30...0x39).contains(ascii) || [0x2D, 0x5F, 0x27].contains(ascii)
        }
        guard let first = ch.unicodeScalars.first else { return false }
        if ch == "\u{2019}" || ch == KinsokuTextLayout.softHyphen { return true }
        return first.properties.isAlphabetic || first.properties.numericType != nil
    }

    package static func isInseparableCharacter(_ ch: Character) -> Bool {
        ch == "\u{2026}" || ch == "\u{2025}" || ch == "\u{2014}" || ch == "\u{2015}"
    }

    private static let lineStartProhibitedSet: Set<Character> = [
        ")", "]", "}", "›", "»", "’", "”",
        "）", "］", "｝", "〉", "》", "」", "』", "】", "〕", "〗", "〙", "〛", "｠", "｣",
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
