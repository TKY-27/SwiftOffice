import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
#if canImport(Darwin)
import CoreFoundation
#endif

// MARK: - Paragraph and Inline Layout State

struct WordPendingTabStop {
    let stop: WordTabStop
    let startAdvance: Double
}

/// A list number or bullet, placed on its paragraph's first line.
struct WordListMarker {
    let text: String
    let style: TextStyle
    let x: Double
    let width: Double
}

struct WordParagraphLayoutState {
    var usableWidth: Double
    var fullColumnWidth: Double
    let maxColumnHeight: Double
    var firstIndent: Double
    var indent: Double
    let pointSize: Double
    let effectiveAlignment: WordAlignment?
    let effectiveRTL: Bool
    let lineSpacingRule: WordLineSpacingRule
    let hangsPunctuation: Bool
    var firstLine = true
    /// Whether a page or column break comes before all lines.
    var startsWithBreak = false
    var hasObjects = false
    let cascade: WordTextCascade
    let defaultStyle: TextStyle
    /// Height of a line without text.
    let emptyHeight: Double
    let lineSpacing: Double
    /// Distance between grid lines the text snaps to (`w:docGrid`).
    let linePitch: Double?
    let tabStops: [WordTabStop]
    var marker: WordListMarker?

    var lineColumns: [WordColumn] = []
    /// Where the text goes on behind each of them.
    var lineEnds: [WordLinePosition] = []
    /// The inline behind the last one that is in `runs` or on a line, and what is left of the text before it.
    var nextInline = 0
    var unitsLeft = 0
    var line: WordLine
    var pendingTab: WordPendingTabStop?
    var runs: [TextRun] = []
    /// Where the paragraph starts in its column.
    var top = 0.0
    /// How much of the distance above it is its own space before.
    var lead = 0.0
    /// What stands beside the lines, if anything does.
    var space: WordWrapSpace?
    /// Parts of the current line that end at an object, and the gaps behind the next ones.
    private var parts: [WordColumn] = []
    private var gaps: ArraySlice<(left: Double, right: Double)> = []
    /// How far the current line went down to find a gap.
    private var skipped = 0.0
    /// Floating objects by their place from the top of the paragraph or of the page.
    var objects = WordColumn()
    /// Where the parts of the paragraph belong. Of one element, to keep what nests on the stack small.
    var path: [WordParagraphPath] = []
    /// What the lines above and below the paragraph take.
    var borderRoom = (above: 0.0, below: 0.0)

    /// The line, or the paragraph so far, has something to show.
    var hasContent: Bool { !line.isEmpty || !parts.isEmpty || hasObjects }

    init(
        usableWidth: Double,
        fullColumnWidth: Double,
        maxColumnHeight: Double,
        firstIndent: Double,
        indent: Double,
        pointSize: Double,
        effectiveAlignment: WordAlignment?,
        effectiveRTL: Bool,
        cascade: WordTextCascade,
        defaultStyle: TextStyle,
        emptyHeight: Double,
        metrics: WordParagraphMetrics,
        linePitch: Double?,
        tabStops: [WordTabStop],
        marker: WordListMarker?
    ) {
        self.usableWidth = usableWidth
        self.fullColumnWidth = fullColumnWidth
        self.maxColumnHeight = maxColumnHeight
        self.firstIndent = firstIndent
        self.indent = indent
        self.pointSize = pointSize
        self.effectiveAlignment = effectiveAlignment
        self.effectiveRTL = effectiveRTL
        self.cascade = cascade
        self.defaultStyle = defaultStyle
        self.emptyHeight = emptyHeight
        self.lineSpacingRule = metrics.lineSpacingRule
        self.lineSpacing = metrics.lineSpacingRule == .multiple
            ? min(10, max(0.5, metrics.lineSpacing)) : metrics.lineSpacing
        self.linePitch = metrics.snapsToGrid ? linePitch : nil
        self.tabStops = tabStops
        self.marker = marker
        self.hangsPunctuation = metrics.hangsPunctuation
        self.line = WordLine(left: firstIndent, right: usableWidth)
    }

    /// Joins neighbours that look the same, as Word does: editing leaves many of them, even between a letter and its vowel sign.
    mutating func append(_ added: [TextRun]) {
        for run in added {
            if let last = runs.last, last.style == run.style, last.hyperlink == run.hyperlink,
               case .text(let before) = last.content, case .text(let text) = run.content {
                runs[runs.count - 1].content = .text(before + text)
            } else {
                runs.append(run)
            }
        }
    }

    /// Adds a run that has a level for every character, or none in a paragraph that only goes from left to right.
    mutating func append(_ run: TextRun, levels: [UInt8]) {
        runs += levels.isEmpty ? [run] : run.cut(at: levels[...])
    }

    /// Begins a line, in the first gap beside the objects around it.
    mutating func startLine() {
        let left = firstLine ? firstIndent : indent
        line = WordLine(left: left, right: usableWidth)
        (gaps, skipped) = ([], 0)
        guard space != nil else { return }
        let height = WordLine(left: 0, right: usableWidth).column(in: self, justify: false, marker: nil).height
        space?.turn(forLineOf: height)
        // The indents move with the first gap, so that lines stay aligned below each other.
        let start = min(marker?.x ?? firstIndent, firstIndent, indent)
        guard let found = space?.gaps(height: height, left: start, right: usableWidth), let first = found.gaps.first else { return }
        line = WordLine(left: first.left + left - start, right: first.right)
        line.shift = first.left - start
        skipped = found.skipped
        gaps = found.gaps.dropFirst()
    }

    /// The line is full: goes on in the next gap or, without any, on the next line.
    mutating func finishLine(justified: Bool = false) {
        guard let gap = gaps.popFirst() else { return endLine(justified: justified) }
        endPart(justified: justified)
        line = WordLine(left: gap.left, right: gap.right)
    }

    /// Nothing follows on the line, even if there is room.
    mutating func endLine(justified: Bool = false) {
        endPart(justified: justified)
        let height = parts.lazy.map(\.height).max() ?? 0
        if parts.count == 1, let lower = space?.gaps(height: height, left: line.left, right: line.left + line.advance),
           lower.skipped > skipped, let gap = lower.gaps.first, gap == (line.left, line.left + line.advance) {
            // The line became higher than the room above an object.
            skipped = lower.skipped
        }
        var result = WordColumn(height: skipped + height)
        result.leading = parts.lazy.map(\.leading).min() ?? 0
        for part in parts {
            // Parts of different height stand on the same base.
            let y = result.height - part.height
            result.backgroundElements += part.backgroundTranslated(x: 0, y: y)
            result.elements += part.translated(x: 0, y: y)
            result.footnoteIDs += part.footnoteIDs
        }
        parts.removeAll(keepingCapacity: true)
        firstLine = false
        appendBlock(result)
    }

    private mutating func endPart(justified: Bool) {
        pendingTab = nil
        parts.append(line.column(in: self, justify: justified, marker: firstLine && parts.isEmpty ? marker : nil))
    }

    /// Adds something that takes the whole width.
    mutating func appendBlock(_ column: WordColumn) {
        lineColumns.append(column)
        lineEnds.append(WordLinePosition(inline: nextInline, units: unitsLeft))
        space?.advance(by: column.height)
        startLine()
    }

    /// The finished lines, with the objects at the first one. The paragraph's borders stand above its first line and below
    /// its last.
    mutating func takeLines(isEnd: Bool = false) -> [WordColumn] {
        if borderRoom.above > 0, let first = lineColumns.first {
            var moved = WordColumn(footnoteIDs: first.footnoteIDs, height: first.height + borderRoom.above)
            moved.backgroundElements = first.backgroundTranslated(x: 0, y: borderRoom.above)
            moved.elements = first.translated(x: 0, y: borderRoom.above)
            moved.leading = first.leading
            lineColumns[0] = moved
            borderRoom.above = 0
        }
        if isEnd, !lineColumns.isEmpty { lineColumns[lineColumns.count - 1].height += borderRoom.below }
        if hasObjects, !lineColumns.isEmpty {
            lineColumns[0].backgroundElements = objects.backgroundElements + lineColumns[0].backgroundElements
            lineColumns[0].elements += objects.elements
            lineColumns[0].pageElements += objects.pageElements
            lineColumns[0].pageBackgroundElements += objects.pageBackgroundElements
            (objects, hasObjects) = (WordColumn(), false)
        }
        if !path.isEmpty { for index in lineColumns.indices { path[0].apply(to: &lineColumns[index]) } }
        defer { lineColumns.removeAll() }
        return lineColumns
    }

    /// Moves to the next tab stop: a custom one, the hanging indent, or a multiple of the default distance.
    mutating func appendTab(style: TextStyle, defaultStop: Double) {
        flushRuns()
        let start = line.advance
        let x = line.left + start
        let hanging = x < indent - 0.5 ? indent : .infinity
        if let stop = tabStops.first(where: { $0.position > x + 1 }), stop.position <= hanging {
            if stop.alignment == .left {
                let target = min(line.right - line.left, max(start, stop.position - line.left))
                appendLeader(stop: stop, fromAdvance: start, width: max(0, target - start))
            } else {
                pendingTab = WordPendingTabStop(stop: stop, startAdvance: start)
            }
        } else {
            let target = min(hanging, (((x + 1) / defaultStop).rounded(.down) + 1) * defaultStop)
            guard target < line.right else {
                finishLine()
                return
            }
            line.advance = target - line.left
        }
        if style.isUnderlined == true, line.advance > start {
            line.appendRule(from: start, to: line.advance, style: style, defaultStyle: defaultStyle)
        }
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
        let count = clampedInt((tabWidth - 2) / charWidth - 0.5, min: 1, max: 1000)
        let textH = (defaultStyle.fontSize ?? 11) * 1.2
        let tabFrame = OfficeFrame.pt(x: fromAdvance, y: 0, width: tabWidth, height: textH)
        var leaderBody = TextBody(
            String(repeating: leaderChar, count: count),
            style: defaultStyle,
            insets: .zero
        )
        leaderBody.wrapsText = false
        line.append(.textBox(TextBox(leaderBody, frame: tabFrame)).asArtifact(), frame: tabFrame, isText: true)
    }

    /// Objects take a part of the line.
    private var isNarrowed: Bool { space != nil && (!gaps.isEmpty || !parts.isEmpty || line.shift > 0 || line.right < usableWidth) }

    mutating func flushRuns() {
        if cascade.sheet.layout.compressesPunctuation { runs = WordPunctuation.compressed(runs) }
        if let pending = pendingTab {
            pendingTab = nil
            flushPendingTab(pending)
            return
        }
        guard !runs.isEmpty else { return }
        var text = WordTypesetter(runs, hangsPunctuation: hangsPunctuation)
        var pStyle = ParagraphStyle()
        pStyle.isRightToLeft = effectiveRTL
        defer { unitsLeft = 0 }
        while !text.finished {
            unitsLeft = text.unitsLeft
            let space = line.right - line.left - line.advance
            if space < 1 && !line.isEmpty { finishLine(); continue }
            // A word that is too long for the gap beside an object is not cut there.
            if isNarrowed, !text.nextWordFits(space) { finishLine(); continue }
            let piece = text.take(width: max(1, space))
            // Spaces alone do not make a line higher than an empty one.
            let height = piece.runs.allSatisfy { $0.plainText.allSatisfy(WordLineBreaker.isSpace) }
                ? min(piece.height, emptyHeight) : piece.height
            let natural = min(maxColumnHeight, max(height, 1))
            let frame = OfficeFrame.pt(x: line.advance, y: 0, width: piece.width, height: natural)
            var body = TextBody(
                paragraphs: [TextParagraph(runs: piece.runs, style: pStyle)],
                insets: .zero,
                wrapsText: false
            )
            if piece.height > maxColumnHeight { body.autofit = .shrinkText() }
            line.append(.textBox(TextBox(body, frame: frame)), frame: frame, isText: true)
            unitsLeft = text.unitsLeft
            if !text.finished { finishLine(justified: true) }
        }
        runs.removeAll(keepingCapacity: true)
    }

    private mutating func flushPendingTab(_ pending: WordPendingTabStop) {
        guard !runs.isEmpty else {
            let targetAdv = min(line.right - line.left, max(pending.startAdvance, pending.stop.position - line.left))
            appendLeader(stop: pending.stop, fromAdvance: pending.startAdvance, width: max(0, targetAdv - pending.startAdvance))
            return
        }
        let fullAvailable = max(1, line.right - line.left)
        var ts = WordTypesetter(runs, hangsPunctuation: hangsPunctuation)
        let piece = ts.take(width: fullAvailable)
        let desiredX: Double
        switch pending.stop.alignment {
        case .left:
            desiredX = pending.stop.position
        case .right:
            desiredX = pending.stop.position - piece.width
        case .center:
            desiredX = pending.stop.position - piece.width / 2
        case .decimal:
            let fullStr = runs.map(\.plainText).joined()
            if let dotRange = fullStr.range(of: ".") {
                let prefix = String(fullStr[..<dotRange.lowerBound])
                let prefixStyle = runs.first?.style ?? defaultStyle
                var prefixTs = WordTypesetter([TextRun(prefix, style: prefixStyle)])
                let prefixW = prefix.isEmpty ? 0 : prefixTs.take(width: fullAvailable).width
                desiredX = pending.stop.position - prefixW
            } else {
                desiredX = pending.stop.position - piece.width
            }
        }
        let maxStartAdv = max(pending.startAdvance, line.right - line.left - piece.width)
        let targetAdv = min(maxStartAdv, max(pending.startAdvance, desiredX - line.left))
        appendLeader(stop: pending.stop, fromAdvance: pending.startAdvance, width: max(0, targetAdv - pending.startAdvance))

        let natural = min(maxColumnHeight, max(piece.height, 1))
        let frame = OfficeFrame.pt(x: line.advance, y: 0, width: piece.width, height: natural)
        var pStyle = ParagraphStyle()
        pStyle.isRightToLeft = effectiveRTL
        let body = TextBody(
            paragraphs: [TextParagraph(runs: piece.runs, style: pStyle)],
            insets: .zero,
            wrapsText: false
        )
        line.append(.textBox(TextBox(body, frame: frame)), frame: frame, isText: true)
        defer { unitsLeft = 0 }
        if !ts.finished {
            unitsLeft = ts.unitsLeft
            finishLine(justified: false)
            while !ts.finished {
                let space = line.right - line.left - line.advance
                let nextPiece = ts.take(width: max(1, space))
                let nH = min(maxColumnHeight, max(nextPiece.height, 1))
                let nFrame = OfficeFrame.pt(x: line.advance, y: 0, width: nextPiece.width, height: nH)
                let nBody = TextBody(
                    paragraphs: [TextParagraph(runs: nextPiece.runs, style: pStyle)],
                    insets: .zero,
                    wrapsText: false
                )
                line.append(.textBox(TextBox(nBody, frame: nFrame)), frame: nFrame, isText: true)
                unitsLeft = ts.unitsLeft
                if !ts.finished { finishLine(justified: true) }
            }
        }
        runs.removeAll(keepingCapacity: true)
    }
}

// MARK: - WordLine and Typesetter

struct WordLine {
    let left: Double
    /// Where the line has to end.
    let right: Double
    /// How far an object pushes the line and its number to the side.
    var shift = 0.0
    var elements: [PageElement] = []
    var elementBottomOffsets: [Double] = []
    /// Start and width of what each element belongs to: itself, or the formula or furigana it is a part of.
    var elementBlocks: [(start: Double, width: Double)] = []
    var footnoteIDs: [Int] = []
    var advance = 0.0
    var height = 0.0
    /// Tallest text on the line; line spacing scales text but not pictures.
    var textHeight = 0.0
    var ascentHeight = 0.0
    var extraDescent = 0.0
    var hasMultiLayerItems = false
    /// Drawings on the baseline, by their place among the elements, and the height of the tallest.
    var drawings: Set<Int> = []
    var drawingHeight = 0.0

    var isEmpty: Bool {
        elements.isEmpty && footnoteIDs.isEmpty
    }

    /// Underlines a tab, which has no glyph to carry the decoration.
    mutating func appendRule(from start: Double, to end: Double, style: TextStyle, defaultStyle: TextStyle) {
        let size = style.fontSize ?? 11
        let frame = OfficeFrame.pt(x: start, y: 0, width: end - start, height: max(0.5, size * 0.05))
        let color = style.color ?? .black
        appendPositioned(
            .shape(AutoShape(.rectangle, frame: frame, fill: .solid(color), stroke: nil)), bottomOffset: size * 0.17
        )
        textHeight = max(textHeight, size * 1.2)
        height = max(height, size * 1.2)
        ascentHeight = max(ascentHeight, size * 1.2)
    }

    mutating func append(_ element: PageElement, frame: OfficeFrame, isText: Bool = false) {
        if isText {
            textHeight = max(textHeight, frame.height.points)
        } else if drawings.contains(elements.count) {
            drawingHeight = max(drawingHeight, frame.height.points)
        }
        elements.append(element)
        elementBottomOffsets.append(0)
        elementBlocks.append((frame.x.points, frame.width.points))
        advance += frame.width.points
        height = max(height, frame.height.points)
        ascentHeight = max(ascentHeight, frame.height.points)
    }

    mutating func appendPositioned(_ element: PageElement, bottomOffset: Double) {
        elements.append(element)
        elementBottomOffsets.append(bottomOffset)
        elementBlocks.append((element.frame?.x.points ?? advance, element.frame?.width.points ?? 0))
        hasMultiLayerItems = true
    }

    mutating func appendMathBox(_ box: OMMLMathBox, textDescent: Double) {
        let positioned = box.translated(dx: advance, dy: 0)
        for el in positioned {
            guard let frame = el.frame else { continue }
            let aboveNormalBottom = textDescent + (box.ascent - frame.y.points - frame.height.points)
            elements.append(el)
            elementBottomOffsets.append(aboveNormalBottom)
            elementBlocks.append((advance, box.width))
        }
        advance += box.width
        ascentHeight = max(ascentHeight, box.ascent + textDescent)
        extraDescent = max(extraDescent, max(0, box.descent - textDescent))
        height = max(height, ascentHeight + extraDescent)
        hasMultiLayerItems = true
    }

    func column(in state: WordParagraphLayoutState, justify: Bool, marker: WordListMarker?) -> WordColumn {
        // Drawings stand on the baseline. About a fifth of a line of text is below it.
        let textDescent = drawings.isEmpty ? 0 : textHeight / 5
        let contentHeight = max(height, ascentHeight + extraDescent, drawingHeight + textDescent)
        // Furigana and formulas belong to the text. A line that holds only pictures is at least as high as an empty one.
        // Floating objects are not on the line: it is as high as without them.
        let natural = textHeight == 0 && !hasMultiLayerItems ? state.emptyHeight : max(textHeight, hasMultiLayerItems ? contentHeight : 0)
        // Text and pictures on a grid take whole grid lines, however small they are.
        func snap(_ height: Double) -> Double {
            state.linePitch.map { pitch in max(1, ((height - 0.05) / pitch).rounded(.up)) * pitch } ?? height
        }
        let snapped = snap(natural)
        // Line spacing scales the text. Below a higher picture stands what it adds to a line of text.
        let lineHeight: Double = switch state.lineSpacingRule {
        case .multiple where contentHeight > natural: max(snap(contentHeight), snapped) + max(0, state.lineSpacing - 1) * snapped
        case .multiple: snapped * state.lineSpacing
        case .exact: max(1, state.lineSpacing)
        case .atLeast: max(snap(contentHeight), max(snapped, state.lineSpacing))
        }
        let h = min(state.maxColumnHeight, max(1, lineHeight))
        // Room above and below the text. LibreOffice puts the baseline at four fifths of an exact height.
        let spare = max(0, h - max(natural, contentHeight))
        let (above, below): (Double, Double) = switch state.lineSpacingRule {
        case .exact: ((h - natural) * 0.8, (h - natural) * 0.2)
        case _ where state.linePitch != nil: (spare / 2, spare / 2)
        case .atLeast: (spare, 0)
        case .multiple: (0, 0)
        }

        let padding = max(0, right - left - advance)
        let offset = state.effectiveAlignment == .center ? padding / 2 : (state.effectiveAlignment == .right ? padding : 0)
        // Lines are laid out from where they start, which is the right edge if text runs from right to left.
        func mirrored(_ x: Double, width: Double) -> Double { state.effectiveRTL ? state.fullColumnWidth - x - width : x }
        var result = WordColumn(footnoteIDs: footnoteIDs, height: h)
        if state.lineSpacingRule == .multiple, state.lineSpacing > 1 { result.leading = max(0, h - max(snapped, contentHeight)) }
        let isSingleText = elements.count == 1 && !hasMultiLayerItems && elementBottomOffsets.first == 0
            && textHeight > 0
        if let marker {
            let markerHeight = OfficeTextFont.lineHeight(of: marker.style)
            var body = TextBody(marker.text, style: marker.style, alignment: .leading, insets: .zero)
            body.wrapsText = false
            body.paragraphs[0].style.isRightToLeft = state.effectiveRTL
            let frame = OfficeFrame.pt(
                x: mirrored(marker.x + shift, width: marker.width),
                y: isSingleText || elements.isEmpty ? above : h - below - extraDescent - markerHeight,
                width: marker.width,
                height: markerHeight
            )
            result.elements.append(.textBox(TextBox(body, frame: frame)).enclosed(in: [SemanticLists.label]))
        }
        for (idx, var element) in elements.enumerated() {
            guard var box = element.frame else { continue }
            let bottomOffset = drawings.contains(idx) ? textDescent : elementBottomOffsets[idx]
            var block = idx < elementBlocks.count ? elementBlocks[idx] : (start: box.x.points, width: box.width.points)
            if isSingleText, case .textBox(var text) = element {
                box.y = .pt(above)
                box.height = .pt(h - above)
                text.text.paragraphs[0].style.isRightToLeft = state.effectiveRTL
                if state.effectiveAlignment == .justified, justify, Self.canStretch(text.text.plainText) {
                    // A tab may stand before the text.
                    box.width = .pt(right - left - block.start)
                    block.width = box.width.points
                    text.text.paragraphs[0].style.alignment = .distributed
                }
                element = .textBox(text)
            } else {
                box.y = .pt(h - below - extraDescent - bottomOffset - box.height.points)
            }
            box.x += .pt(mirrored(left + offset + block.start, width: block.width) - block.start)
            element.frame = box
            result.elements.append(element)
        }
        return result
    }

    /// Word widens the spaces between words and the gaps between East Asian characters, never a lone word.
    private static func canStretch(_ text: String) -> Bool {
        let content = text.trimmingCharacters(in: .whitespaces)
        return content.count > 1 && content.contains {
            $0 == " " || HeuristicTextMeasurer.isCJKOrFullwidthCharacter($0)
        }
    }
}

struct WordTypesetter {
    private let runs: [TextRun]
    /// Offset in `text` where each run ends.
    private let runEnds: [Int]
    private let text: NSString
    private var offset = 0
    private var index = 0
    private var breaker: WordLineBreaker

    var finished: Bool { offset >= text.length }
    var unitsLeft: Int { text.length - offset }

    init(_ runs: [TextRun], hangsPunctuation: Bool = true) {
        self.runs = runs
        var end = 0
        runEnds = runs.map { run in
            end += run.plainText.utf16.count
            return end
        }
        text = runs.map(\.plainText).joined() as NSString
        breaker = WordLineBreaker(runs, hangsPunctuation: hangsPunctuation)
    }

    /// The runs of `range`, cut to it; `first` is a run at or before its start.
    private static func slice(
        _ runs: [TextRun],
        ends: [Int],
        of text: NSString,
        in range: Range<Int>,
        startingAt first: Int
    ) -> [TextRun] {
        var result: [TextRun] = []
        var position = range.lowerBound
        var index = first
        while index < runs.count, position < range.upperBound {
            let next = min(range.upperBound, ends[index])
            if next > position {
                var run = runs[index]
                run.content = .text(text.substring(with: NSRange(location: position, length: next - position)))
                result.append(run)
                position = next
            }
            index += 1
        }
        return result
    }

    /// Whether something fits into `width` without cutting a word.
    func nextWordFits(_ width: Double) -> Bool { breaker.nextWordFits(width) }

    mutating func take(width: Double) -> (runs: [TextRun], width: Double, height: Double) {
        let (length, advance, height) = breaker.next(width: width)
        let limit = min(offset + length, text.length)
        let isBroken = limit < text.length
        var result = Self.slice(runs, ends: runEnds, of: text, in: offset..<limit, startingAt: index)
        for index in result.indices where result[index].plainText.contains(KinsokuTextLayout.softHyphen) {
            var shown = result[index].plainText
            let endsLine = isBroken && index == result.indices.last && shown.last == KinsokuTextLayout.softHyphen
            shown.removeAll { $0 == KinsokuTextLayout.softHyphen }
            result[index].content = .text(endsLine ? shown + "-" : shown)
        }
        offset = limit
        while index < runs.count, runEnds[index] <= offset { index += 1 }
        return (result, min(width, max(1, advance)), height)
    }
}

/// Brackets, commas and full stops of East Asian text fill half of their square. Next to each other, one blank half is left out.
enum WordPunctuation {
    private static let closing: Set<Character> = [
        "\u{3001}", "\u{3002}", "\u{FF0C}", "\u{FF0E}", "\u{FF09}", "\u{FF3D}", "\u{FF5D}", "\u{300D}", "\u{300F}", "\u{3011}", "\u{3015}",
        "\u{3009}", "\u{300B}"
    ]
    private static let opening: Set<Character> = [
        "\u{FF08}", "\u{FF3B}", "\u{FF5B}", "\u{300C}", "\u{300E}", "\u{3010}", "\u{3014}", "\u{3008}", "\u{300A}"
    ]

    static func compressed(_ runs: [TextRun]) -> [TextRun] {
        // The first character behind each run, however many empty ones follow it.
        var following: [Character?] = [nil]
        for run in runs.dropFirst().reversed() { following.append(run.plainText.first ?? following.last ?? nil) }
        var result: [TextRun] = []
        for (run, following) in zip(runs, following.reversed()) {
            let text = run.plainText
            var part = ""
            func close(narrowed: Bool) {
                guard !part.isEmpty else { return }
                var piece = run
                piece.content = .text(part)
                if narrowed { piece.style.characterSpacing = (run.style.characterSpacing ?? 0) - (run.style.fontSize ?? 11) / 2 }
                result.append(piece)
                part = ""
            }
            for (character, next) in zip(text, text.dropFirst().map(Optional.init) + [following]) {
                guard let next, isPair(character, next), isFullWidth(character, in: run.style) else {
                    part.append(character)
                    continue
                }
                close(narrowed: false)
                part = String(character)
                close(narrowed: true)
            }
            close(narrowed: false)
        }
        return result
    }

    private static func isPair(_ first: Character, _ second: Character) -> Bool {
        closing.contains(first) ? closing.contains(second) || opening.contains(second) : opening.contains(first) && opening.contains(second)
    }

    /// Proportional fonts have no blank halves.
    private static func isFullWidth(_ character: Character, in style: TextStyle) -> Bool {
        OfficeTextFont.resolve(style, theme: .office).advanceFactor(character) > 0.95
    }
}

/// Breaks lines with the advances that the painters use.
struct WordLineBreaker {
    private struct Glyph {
        let character: Character
        let advance: Double
        let height: Double
        /// A dictionary finds a word starting here, in a script that writes no spaces.
        let startsWord: Bool
        /// Width of the hyphen that a soft hyphen turns into at the end of a line.
        let hyphen: Double
    }

    private let glyphs: [Glyph]
    private let hangsPunctuation: Bool
    private var cursor = 0

    init(_ runs: [TextRun], hangsPunctuation: Bool = true) {
        self.hangsPunctuation = hangsPunctuation
        var glyphs: [Glyph] = []
        var font = OfficeTextFont.resolve(runs.first?.style ?? TextStyle(), theme: .office)
        var (runIndex, fontRun) = (0, 0)
        var runEnd = runs.first?.plainText.utf16.count ?? 0
        var offset = 0
        let text = runs.map(\.plainText).joined()
        let wordStarts = Self.wordStarts(in: text)
        let shaped = Self.shapedAdvances(of: runs, text: text)
        for character in text {
            while offset >= runEnd, runIndex + 1 < runs.count {
                runIndex += 1
                runEnd += runs[runIndex].plainText.utf16.count
            }
            let style = runs[runIndex].style
            if runIndex != fontRun {
                font = .resolve(style, theme: .office)
                fontRun = runIndex
            }
            let size = style.fontSize ?? 11
            glyphs.append(Glyph(
                character: character,
                advance: shaped.isEmpty
                    ? font.advance(character, style: style, fontSize: size, fontScale: 1) : shaped[glyphs.count],
                height: size * (HeuristicTextMeasurer.isCJKOrFullwidthCharacter(character)
                    ? OfficeTextFont.standardLineHeight : font.lineHeight),
                startsWord: wordStarts.contains(offset),
                hyphen: character == KinsokuTextLayout.softHyphen
                    ? font.advance("-", style: style, fontSize: size, fontScale: 1) : 0
            ))
            offset += character.utf16.count
        }
        self.glyphs = glyphs
    }

    /// Advances of all characters where some of them depend on their neighbours, across runs; otherwise empty.
    private static func shapedAdvances(of runs: [TextRun], text: String) -> [Double] {
        guard ComplexScript.isPresent(in: text) else { return [] }
        // A mark at the start of a run belongs to the character that ends the run before.
        var byOffset: [Int: Double] = [:]
        var offset = 0
        let texts = runs.map(\.plainText)
        for (index, run) in runs.enumerated() where !texts[index].isEmpty {
            let context = TextContext(
                before: texts[..<index].last { !$0.isEmpty }?.last, after: texts[(index + 1)...].first { !$0.isEmpty }?.first
            )
            let advances = OfficeTextFont.resolve(run.style, theme: .office)
                .advances(of: texts[index], context: context, style: run.style, fontSize: run.style.fontSize ?? 11)
            for (character, advance) in zip(texts[index], advances) {
                byOffset[offset] = advance
                offset += character.utf16.count
            }
        }
        offset = 0
        return text.map { character in
            defer { offset += character.utf16.count }
            return (offset..<(offset + character.utf16.count)).reduce(0) { $0 + (byOffset[$1] ?? 0) }
        }
    }

    func nextWordFits(_ width: Double) -> Bool {
        var advance = 0.0
        for index in cursor..<glyphs.count {
            if index > cursor, canBreak(before: index) || Self.isSpace(glyphs[index].character) { return true }
            advance += glyphs[index].advance
            if advance > width { return false }
        }
        return true
    }

    /// The next line's length in UTF-16 units, its advance and its height.
    mutating func next(width: Double) -> (length: Int, advance: Double, height: Double) {
        let start = cursor
        var end = start
        var advance = 0.0
        // Spaces may hang past the margin.
        while end < glyphs.count, end == start || Self.isSpace(glyphs[end].character) || advance + glyphs[end].advance <= width {
            advance += glyphs[end].advance
            end += 1
        }
        if end > start, end < glyphs.count, hangsPunctuation, Self.canHang(glyphs[end].character) { end += 1 }
        while end < glyphs.count, Self.isSpace(glyphs[end].character) { end += 1 }
        if end < glyphs.count {
            var candidate = end
            func fits(_ hyphen: Double) -> Bool {
                hyphen == 0 || glyphs[start..<candidate].reduce(hyphen) { $0 + $1.advance } <= width
            }
            while candidate > start, !canBreak(before: candidate) || !fits(glyphs[candidate - 1].hyphen) { candidate -= 1 }
            if candidate > start { end = candidate }
        }
        cursor = end
        let line = glyphs[start..<end]
        // The size of spaces does not matter next to other characters.
        var height = line.reduce(0) { Self.isSpace($1.character) ? $0 : max($0, $1.height) }
        if height == 0 { height = line.reduce(0) { max($0, $1.height) } }
        let length = line.reduce(0) { $0 + $1.character.utf16.count }
        return (length, line.reduce(end < glyphs.count ? glyphs[end - 1].hyphen : 0) { $0 + $1.advance }, height)
    }

    private func canBreak(before index: Int) -> Bool {
        let previous = glyphs[index - 1].character
        let next = glyphs[index].character
        if Self.isSpace(next) || next == KinsokuTextLayout.softHyphen { return false }
        if Self.isSpace(previous) { return true }
        if HeuristicTextMeasurer.isLineStartProhibited(next) || HeuristicTextMeasurer.isLineEndProhibited(previous) {
            return false
        }
        if previous == next, HeuristicTextMeasurer.isInseparableCharacter(next) { return false }
        // Long addresses break behind a slash; dates and fractions do not.
        if previous == "/" { return next != "/" && !next.isNumber }
        return glyphs[index].startsWord
            || "-\u{00AD}\u{2010}\u{2013}\u{2014}".contains(previous)
            || HeuristicTextMeasurer.isCJKOrFullwidthCharacter(previous)
            || HeuristicTextMeasurer.isCJKOrFullwidthCharacter(next)
    }

    /// UTF-16 offsets of words between two characters of Thai, Lao, Burmese or Khmer.
    private static func wordStarts(in text: String) -> Set<Int> {
        #if canImport(Darwin)
        func isUnspaced(_ unit: UInt16) -> Bool {
            (0x0E00...0x0EFF).contains(unit) || (0x1000...0x109F).contains(unit) || (0x1780...0x17FF).contains(unit)
        }
        guard text.utf16.contains(where: isUnspaced) else { return [] }
        let units = Array(text.utf16)
        let range = CFRange(location: 0, length: units.count)
        guard let tokenizer = CFStringTokenizerCreate(
            nil, text as CFString, range, kCFStringTokenizerUnitWordBoundary, nil
        ) else { return [] }
        var starts: Set<Int> = []
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let start = CFStringTokenizerGetCurrentTokenRange(tokenizer).location
            if start > 0, start < units.count, isUnspaced(units[start - 1]), isUnspaced(units[start]) { starts.insert(start) }
        }
        return starts
        #else
        // shortcut: no dictionary outside Apple platforms, so these scripts break anywhere; add one when they matter there.
        return []
        #endif
    }

    /// Punctuation that stands in the margin instead of on the next line.
    private static func canHang(_ character: Character) -> Bool { "\u{3001}\u{3002}\u{FF0C}\u{FF0E}".contains(character) }

    /// Whitespace that a line may end with; no-break spaces hold their neighbours together.
    static func isSpace(_ character: Character) -> Bool {
        character.isWhitespace && character != "\u{00A0}" && character != "\u{202F}"
    }
}
