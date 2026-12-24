import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Column Flow, Paragraph Layout, 2D Visual Math, Ruby and Floating Drawings

struct WordFlow {
    let width: Double
    var fullPageTextWidth: Double = 0
    let height: Double
    /// Heights of the first pages where they differ from `height`.
    var leadingPageHeights: [Double] = []
    var depth = 0
    var resolvedStyles = WordResolvedStyleSheet()
    var numberingMap = WordNumberingMap()
    var footnotesByID: [Int: WordNote] = [:]
    var noteNumbers = WordNoteNumbers()
    var defaultCellTextDirection: WordTextDirection?
    var fieldContext = WordFieldRenderContext()
    /// Distance between lines of the document grid, where the section has one.
    var linePitch: Double?
    /// Whether this is a header or footer, but not a cell in one.
    var isMargin = false
    /// The page this column stands on; `nil` in cells and notes, where objects are placed relative to the text.
    var pageSetup: WordPageSetup?
    /// Where the text of a page starts, from its top.
    var bodyTop = 0.0
    /// What headers and footers keep free, from the top of the page: on the first page, the second and the third, which repeat.
    var marginAreas: [[WordWrapArea]] = []
    /// By column, what text goes around. Areas are known from an earlier run where objects reach above their paragraph.
    var wrapAreas: [Int: [WordWrapArea]] = [:]
    /// The areas that text above them did not know when it was laid out.
    var earlierAreas: [Int: [WordWrapArea]] = [:]
    /// Counts the paragraphs with objects that text goes around; the same in every run.
    var anchorCount = 0
    /// The columns of these paragraphs, those whose objects reach above them, and those that have to start in the next column.
    var anchorColumns: [Int: Int] = [:]
    var raisedAnchors: Set<Int> = []
    var pushedAnchors: Set<Int> = []
    /// How far down the objects of a cell reach.
    var objectBottom = 0.0
    /// Text properties the table style gives the cell being laid out.
    var tableStyle: [WordResolvedStyle] = []
    var counters = WordListCounters()

    var completed: [WordColumn] = []
    var completedElementCount = 0
    var current = WordColumn()
    var currentFootnoteSet: Set<Int> = []
    var spacing = 0.0
    /// Space before the next paragraph also applies at the top of the column: the story starts here, or
    /// a hard break does. After an automatic break Word drops it.
    var keepsSpacingAtTop = true
    /// Style and contextual spacing of the paragraph directly above.
    var paragraphAbove: (style: String, isContextual: Bool)?
    var recordedHeadings: [WordRecordedHeading] = []

    var activeColumnMaxHeight: Double {
        let page = completed.count / max(1, fieldContext.columnsPerPage)
        return page < leadingPageHeights.count ? leadingPageHeights[page] : height
    }

    /// Each level needs some 40 KB of stack, and threads often have only 512 KB. The content of deeper tables follows
    /// without a grid.
    static let maxTableNesting = 8
    /// The same for text boxes in VML and groups, at some 50 KB, and 80 KB in debug builds. Of deeper
    /// ones, only the text is shown.
    static let maxDrawingNesting = 3

    mutating func compose(_ blocks: [WordBlock]) throws {
        guard depth < SecurityLimits.standard.maxXMLDepth else { throw OfficeError.sceneTooComplex }
        var frames = WordPendingFrames()
        var idx = 0
        while true {
            // Cells, notes and text boxes keep framed paragraphs in the text, as LibreOffice does.
            if pageSetup != nil { idx = try takeFrames(from: blocks, at: idx, into: &frames) }
            guard idx < blocks.count else { break }
            defer { idx += 1 }
            switch blocks[idx] {
            case .pageBreak:
                try place(&frames)
                try advanceToNextPage()
            case .preserved(let node):
                if !node.plainText.isEmpty {
                    let nextBlock = (idx + 1 < blocks.count) ? blocks[idx + 1] : nil
                    try compose(WordParagraph(node.plainText), with: &frames, nextBlock: nextBlock)
                }
            case .paragraph(let paragraph):
                let nextBlock = (idx + 1 < blocks.count) ? blocks[idx + 1] : nil
                try compose(paragraph, with: &frames, nextBlock: nextBlock)
            case .table(let table):
                try place(&frames)
                if depth < Self.maxTableNesting {
                    try compose(table)
                } else {
                    try compose(table.rows.flatMap(\.cells).flatMap(\.blocks))
                }
                paragraphAbove = nil
            }
        }
        try place(&frames)
    }

    /// Lays out a cell's blocks, including the space after the last paragraph, which Word keeps in cells.
    mutating func composeCell(_ blocks: [WordBlock]) throws {
        try compose(blocks)
        current.height += spacing
        spacing = 0
        // A cell is as high as the objects in it that text goes around.
        current.height = max(current.height, objectBottom)
    }

    mutating func nextColumn() throws {
        let maxCols = SecurityLimits.standard.maxSlideCount * max(1, fieldContext.columnsPerPage)
        guard completed.count + 1 < maxCols else {
            throw OfficeError.sceneTooComplex
        }
        completedElementCount += current.elements.count + current.backgroundElements.count
        completed.append(current)
        current = WordColumn()
        currentFootnoteSet.removeAll(keepingCapacity: true)
        spacing = 0
        keepsSpacingAtTop = false
    }

    mutating func advanceToNextPage() throws {
        let colsPerPage = max(1, fieldContext.columnsPerPage)
        repeat {
            try nextColumn()
        } while colsPerPage > 1 && (completed.count % colsPerPage != 0)
        keepsSpacingAtTop = true
    }

    var currentPageFootnoteIDs: [Int] {
        guard depth == 0, !footnotesByID.isEmpty else { return [] }
        let colsPerPage = max(1, fieldContext.columnsPerPage)
        let pageStart = (completed.count / colsPerPage) * colsPerPage
        var ids: [Int] = []
        var seen = Set<Int>()
        if pageStart < completed.count {
            for col in completed[pageStart..<completed.count] {
                for id in col.footnoteIDs where seen.insert(id).inserted {
                    ids.append(id)
                }
            }
        }
        for id in current.footnoteIDs where seen.insert(id).inserted {
            ids.append(id)
        }
        return ids
    }

    var reservedFootnoteHeight: Double {
        footnoteHeight(for: currentPageFootnoteIDs)
    }

    func footnoteHeight(for noteIDs: [Int]) -> Double {
        guard depth == 0, !footnotesByID.isEmpty, !noteIDs.isEmpty else { return 0 }
        let noteWidth = fullPageTextWidth > 0 ? fullPageTextWidth : width
        var est = 10.0
        for id in noteIDs {
            if let note = footnotesByID[id] {
                let chars = max(20, WordPlainText.blocks(note.blocks).count)
                let lines = max(1, Int(ceil(Double(chars) / max(15.0, noteWidth / 5.5))))
                est += Double(lines) * 12.5 + 3.0
            }
        }
        return min(activeColumnMaxHeight * 0.45, est)
    }

    func effectiveColumnLimit(adding extraFootnoteIDs: [Int]) -> Double {
        var combined = currentPageFootnoteIDs
        for id in extraFootnoteIDs where !combined.contains(id) {
            combined.append(id)
        }
        return max(16, activeColumnMaxHeight - footnoteHeight(for: combined))
    }

    mutating func placeDirectly(_ column: WordColumn) throws {
        for fnID in column.footnoteIDs where currentFootnoteSet.insert(fnID).inserted {
            current.footnoteIDs.append(fnID)
        }
        let yOffset = current.height + spacing
        current.backgroundElements += column.backgroundTranslated(x: 0, y: yOffset)
        current.elements += column.translated(x: 0, y: yOffset)
        current.pageElements += column.pageElements
        current.pageBackgroundElements += column.pageBackgroundElements
        current.height += column.height + spacing
        spacing = 0
        let totalNodes = current.elements.count + current.backgroundElements.count + completedElementCount
        guard totalNodes <= SecurityLimits.standard.maxXMLNodeCount else {
            throw OfficeError.sceneTooComplex
        }
    }

    /// The list level's definition and marker text; counts the paragraph.
    mutating func marker(for list: WordListItem?) -> (text: String, level: WordNumberingLevel?) {
        guard let list else {
            counters.endAnonymousLists()
            return ("", nil)
        }
        let formatted = WordNumberingFormatter.formatMarker(for: list, numbering: numberingMap, counters: &counters)
        if let level = formatted.levelDef { return (formatted.marker, level) }
        // The indents this library writes for lists created in code.
        let depth = Double(1 + min(8, max(0, list.level)))
        return (formatted.marker, WordNumberingLevel(indentLeft: 36 * depth, firstLineIndent: -18))
    }

    /// Where the marker goes and where the first line's text starts after it.
    private func placeMarker(
        _ text: String,
        level: WordNumberingLevel?,
        cascade: WordTextCascade,
        tabStops: [WordTabStop],
        metrics: WordParagraphMetrics
    ) -> (marker: WordListMarker, textStart: Double)? {
        guard !text.isEmpty else { return nil }
        var format = WordRunFormat()
        if let own = level?.markerStyle {
            format.isBold = own.isBold
            format.isItalic = own.isItalic
            format.color = own.color
            format.fontSize = own.fontSize
            // Symbol fonts are already mapped to Unicode glyphs.
            if level?.kind == .numbered { format.fontName = own.fontName }
        }
        let style = cascade.appearance(of: format).style
        var typesetter = WordTypesetter([TextRun(text, style: style)])
        let width = typesetter.take(width: 10_000).width
        let anchor = max(0, metrics.indentLeft + metrics.firstLineIndent)
        let x: Double = switch level?.justification {
        case "right", "end": max(0, anchor - width)
        case "center": max(0, anchor - width / 2)
        default: anchor
        }
        let end = x + width
        let textStart: Double
        switch level?.suffix {
        case "nothing":
            textStart = end
        case "space":
            textStart = end + (style.fontSize ?? 11) * 0.25
        default:
            let hanging = metrics.indentLeft > end - 0.5 ? metrics.indentLeft : .infinity
            let custom = tabStops.first { $0.position > end }?.position ?? .infinity
            let interval = resolvedStyles.layout.defaultTabStop
            let next = min(hanging, custom)
            textStart = next.isFinite ? next : ((end / interval).rounded(.down) + 1) * interval
        }
        return (WordListMarker(text: text, style: style, x: x, width: width + 1), textStart)
    }

    static func appendBorderShapesStatic(
        _ borders: WordBorders,
        rect: WordBorderRect,
        into elements: inout [PageElement]
    ) {
        func rule(_ border: WordBorder?, frame: OfficeFrame) {
            guard let border, border.style != .none, border.width > 0 else { return }
            let color: OfficeColor = border.color ?? .black
            elements.append(.shape(AutoShape(.rectangle, frame: frame, fill: .solid(color), stroke: nil)))
        }
        if let top = borders.top {
            let t = max(0.5, top.width)
            rule(top, frame: .pt(x: rect.x, y: rect.y, width: rect.w, height: t))
        }
        if let bottom = borders.bottom {
            let t = max(0.5, bottom.width)
            rule(bottom, frame: .pt(x: rect.x, y: max(rect.y, rect.y + rect.h - t), width: rect.w, height: t))
        }
        if let left = borders.left {
            let t = max(0.5, left.width)
            rule(left, frame: .pt(x: rect.x, y: rect.y, width: t, height: rect.h))
        }
        if let right = borders.right {
            let t = max(0.5, right.width)
            rule(right, frame: .pt(x: max(rect.x, rect.x + rect.w - t), y: rect.y, width: t, height: rect.h))
        }
    }
}

// MARK: - WordFlow Paragraph and Inline Composition

/// A paragraph that is ready for its lines.
private struct WordParagraphStart {
    var state: WordParagraphLayoutState
    let rules: WordParagraphBreakRules
    let headingLevel: Int?
    let spacingAfter: Double
}

extension WordFlow {
    /// Boxes in the paragraph call this again, so whatever takes much stack is in functions that have returned by then.
    /// Returns the column of the first line.
    @discardableResult
    mutating func compose(_ paragraph: WordParagraph, nextBlock: WordBlock? = nil) throws -> Int {
        let inlines = flattenForRendering(paragraph.content)
        let objects = inlines.compactMap(WordFloatingObject.init)
        let isAnchor = objects.contains(where: \.movesText)
        try startColumn(for: paragraph, isAnchor: isAnchor)
        let before = !objects.isEmpty || currentWrapAreas.contains { $0.bottom > current.height } ? [self] : []
        var start = start(paragraph, inlines: inlines, nextBlock: nextBlock)
        let firstColumn = try layoutParagraphInlines(inlines, paragraph: paragraph, rules: start.rules, state: &start.state)
        if let before = before.first, firstColumn > before.completed.count, before.current.height > 0, !start.state.startsWithBreak {
            // The paragraph moved to the next column, where it has no space before and other objects stand beside its lines.
            self = before
            try nextColumn()
            return try compose(paragraph, nextBlock: nextBlock)
        }
        if isAnchor {
            anchorColumns[anchorCount] = firstColumn
            anchorCount += 1
        }
        let title = paragraph.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let headingLevel = start.headingLevel, depth == 0, !title.isEmpty {
            recordedHeadings.append(WordRecordedHeading(
                level: headingLevel, title: title, bookmark: paragraph.bookmarks.first, columnIndex: firstColumn
            ))
        }
        spacing = start.spacingAfter
        return firstColumn
    }

    /// Goes to the next page or column where the paragraph asks for it.
    private mutating func startColumn(for paragraph: WordParagraph, isAnchor: Bool) throws {
        let cascade = WordTextCascade(sheet: resolvedStyles, table: tableStyle, paragraph: paragraph)
        if paragraph.startsNewPage ?? cascade.inherited(\.startsNewPage) ?? false, current.height > 0 {
            try advanceToNextPage()
        }
        if isAnchor, current.height > 0, pushedAnchors.contains(anchorCount) { try nextColumn() }
    }

    private mutating func start(_ paragraph: WordParagraph, inlines: [WordInline], nextBlock: WordBlock?) -> WordParagraphStart {
        let cascade = WordTextCascade(sheet: resolvedStyles, table: tableStyle, paragraph: paragraph)
        let headingLevel = Self.headingLevel(for: paragraph.style, chain: cascade.paragraph)
        let keepsWithNext = paragraph.keepsWithNext ?? cascade.inherited(\.keepsWithNext) ?? false
        let keepsLinesTogether = paragraph.keepsLinesTogether ?? cascade.inherited(\.keepsLinesTogether) ?? false
        let isRTL = paragraph.isRightToLeft ?? cascade.inherited(\.isRightToLeftParagraph) ?? false
        let (markerText, listLevel) = marker(for: paragraph.list)
        let metrics = WordParagraphMetrics(paragraph, cascade: cascade, listLevel: listLevel)
        let defaultStyle = cascade.appearance().style
        let usableWidth = max(12, width - max(0, min(width * 0.6, metrics.indentRight)))
        let indent = min(usableWidth - 1, max(0, metrics.indentLeft))
        let tabStops = cascade.tabStops(for: paragraph)
        let placed = placeMarker(markerText, level: listLevel, cascade: cascade, tabStops: tabStops, metrics: metrics)
        let firstIndent = min(usableWidth - 1, max(0, placed?.textStart ?? indent + metrics.firstLineIndent))

        let lead = applySpacingBefore(metrics, style: cascade.paragraph.last?.styleID ?? String(describing: paragraph.style))
        var state = WordParagraphLayoutState(
            usableWidth: usableWidth, fullColumnWidth: width, maxColumnHeight: activeColumnMaxHeight,
            firstIndent: firstIndent, indent: indent, pointSize: defaultStyle.fontSize ?? 11,
            effectiveAlignment: paragraph.alignment ?? cascade.inherited(\.alignment),
            effectiveRTL: isRTL, cascade: cascade, defaultStyle: defaultStyle, metrics: metrics,
            linePitch: linePitch, tabStops: tabStops, marker: placed?.marker
        )
        startLines(of: &state, with: inlines[...], lead: lead)
        let edges = (left: max(0, min(indent, indent + metrics.firstLineIndent)), right: usableWidth)
        let rules = WordParagraphBreakRules(
            keepsLinesTogether: keepsLinesTogether, widowControl: metrics.widowControl, keepsWithNext: keepsWithNext && nextBlock != nil,
            shading: paragraph.shadingColor ?? cascade.inherited(\.shadingColor),
            borders: paragraph.borders ?? cascade.inherited(\.borders),
            left: isRTL ? width - edges.right : edges.left, right: isRTL ? width - edges.left : edges.right
        )
        return WordParagraphStart(state: state, rules: rules, headingLevel: headingLevel, spacingAfter: metrics.spacingAfter)
    }

    /// Starts the lines of a paragraph, or those behind a break in it, where the column has been filled to. The objects
    /// before the next break stand in the same column.
    private mutating func startLines(
        of state: inout WordParagraphLayoutState, with inlines: ArraySlice<WordInline>, lead: Double = 0
    ) {
        (state.top, state.lead) = (current.height + spacing, lead)
        reserveAreas(for: inlines.prefix { $0 != .pageBreak && $0 != .columnBreak }, paragraphTop: state.top, lead: lead)
        state.space = wrapSpace(from: state.top, isRightToLeft: state.effectiveRTL)
        state.startLine()
    }

    /// Resolves the gap to the paragraph above. By default Word keeps the larger of the two distances. Returns what the
    /// space before the paragraph adds to the space after the one above.
    private mutating func applySpacingBefore(_ metrics: WordParagraphMetrics, style: String) -> Double {
        let isSameStyle = paragraphAbove?.style == style
        let before = metrics.contextualSpacing && isSameStyle ? 0 : metrics.spacingBefore
        if current.height > 0, isSameStyle, paragraphAbove?.isContextual == true { spacing = 0 }
        let after = spacing
        if current.height > 0 {
            spacing = resolvedStyles.layout.addsParagraphSpacing ? spacing + before : max(spacing, before)
        } else if keepsSpacingAtTop {
            spacing = before
        }
        paragraphAbove = (style, metrics.contextualSpacing)
        return spacing - after
    }

    private static func headingLevel(for style: WordParagraphStyle, chain: [WordResolvedStyle]) -> Int? {
        switch style {
        case .heading(let level): min(max(level, 1), 9)
        case .custom: chain.compactMap(\.outlineLevel).last.flatMap { (0...8).contains($0) ? $0 + 1 : nil }
        case .title, .normal: nil
        }
    }

    private mutating func layoutParagraphInlines(
        _ flattened: [WordInline],
        paragraph: WordParagraph,
        rules: WordParagraphBreakRules,
        state: inout WordParagraphLayoutState
    ) throws -> Int {
        var firstColumn: Int?
        func note(_ column: Int?) { firstColumn = firstColumn ?? column }
        let appearances = flattened.map { inline -> WordRunAppearance? in
            guard case .text(let run) = inline else { return nil }
            return state.cascade.appearance(of: run.format, link: run.hyperlink)
        }
        let levels = directionLevels(of: flattened, appearances: appearances, isRightToLeft: state.effectiveRTL)
        for (index, inline) in flattened.enumerated() {
            let ownLevels = levels?[index] ?? []
            switch inline {
            case .columnBreak:
                state.flushRuns()
                if state.hasContent { state.endLine() }
                note(try emitParagraphLines(state.takeLines(), rules: rules))
                state.startsWithBreak = firstColumn == nil
                try nextColumn()
                startLines(of: &state, with: flattened[(index + 1)...])
            case .pageBreak:
                state.flushRuns()
                if state.hasContent { state.endLine() }
                note(try emitParagraphLines(state.takeLines(), rules: rules))
                state.startsWithBreak = firstColumn == nil
                try advanceToNextPage()
                startLines(of: &state, with: flattened[(index + 1)...])
            case .shape(let wordShape):
                try appendShapeInline(wordShape, state: &state)
            case .preserved(let node) where node.drawing.value?.object != nil:
                try appendDrawnObject(in: node, state: &state)
            default:
                append(inline, appearance: appearances[index], levels: ownLevels, state: &state)
            }
        }

        state.flushRuns()
        let endsWithBreak = paragraph.content.last == .pageBreak || paragraph.content.last == .columnBreak
        if state.hasContent || (state.lineColumns.isEmpty && !endsWithBreak) {
            // `w:jc="distribute"` stretches the last line too.
            let jc = paragraph.source.value?.firstChild("pPr")?.firstChild(localName: "jc")
            state.endLine(justified: jc?.attribute(localName: "val") == "distribute")
        }
        note(try emitParagraphLines(state.takeLines(), rules: rules))
        return firstColumn ?? completed.count
    }
}

// MARK: - Inline Element Handlers (Text, Math, Ruby and Drawings)

extension WordFlow {
    /// Everything that neither holds paragraphs of its own nor ends a column.
    private func append(
        _ inline: WordInline, appearance: WordRunAppearance?, levels: [UInt8], state: inout WordParagraphLayoutState
    ) {
        switch inline {
        case .text(let run):
            guard let appearance = appearance else { break }
            appendTextInline(run, appearance: appearance, levels: levels, state: &state)
        case .tab:
            state.appendTab(style: state.defaultStyle, defaultStop: resolvedStyles.layout.defaultTabStop)
        case .lineBreak:
            state.flushRuns()
            state.endLine(justified: !resolvedStyles.layout.keepsBrokenLinesRagged)
        case .footnoteReference(let reference):
            var supFmt = WordRunFormat(fontSize: state.pointSize, verticalPosition: .superscript)
            supFmt.color = "333333"
            let supStyle = state.cascade.appearance(of: supFmt).style
            state.append(TextRun(noteLabel(inline), style: supStyle), levels: levels)
            if !state.line.footnoteIDs.contains(reference.id) {
                state.line.footnoteIDs.append(reference.id)
            }
        case .endnoteReference:
            let supFmt = WordRunFormat(fontSize: state.pointSize, verticalPosition: .superscript)
            let supStyle = state.cascade.appearance(of: supFmt).style
            state.append(TextRun(noteLabel(inline), style: supStyle), levels: levels)
        case .math(let math):
            appendMathInline(math, level: levels.first, state: &state)
        case .ruby(let ruby):
            appendRubyInline(ruby, state: &state)
        case .image(let image):
            appendImageInline(image, state: &state)
        case .chart(let wordChart):
            appendChartInline(wordChart, state: &state)
        case .preserved(let node):
            if !node.plainText.isEmpty {
                state.append(TextRun(node.plainText, style: state.defaultStyle), levels: levels)
            }
        case .shape, .pageBreak, .columnBreak, .field, .commentReference, .revision:
            break
        }
    }

    private func noteLabel(_ reference: WordInline) -> String {
        switch reference {
        case .footnoteReference(let note): noteNumbers.footnotes[note.id]?.label ?? String(note.id)
        case .endnoteReference(let note): noteNumbers.endnotes[note.id]?.label ?? String(note.id)
        default: ""
        }
    }

    /// The bidirectional level of every character of a paragraph's inlines, or `nil` if it only goes from left to right.
    private func directionLevels(
        of inlines: [WordInline], appearances: [WordRunAppearance?], isRightToLeft: Bool
    ) -> [[UInt8]]? {
        guard isRightToLeft || zip(inlines, appearances).contains(where: { inline, appearance in
            guard case .text(let run) = inline, let appearance else { return false }
            return appearance.complexStyle.isRightToLeft == true || BidirectionalText.needsReordering(run.text)
        }) else { return nil }
        let texts = zip(inlines, appearances).map { inline, appearance -> (text: String, isMarked: Bool) in
            switch inline {
            case .text(let run):
                guard let appearance, !appearance.isHidden else { return ("", false) }
                var text = appearance.rendered(run.text)
                for token in [wordDynamicPageToken, wordDynamicNumPagesToken] {
                    text = text.replacingOccurrences(of: token, with: String(repeating: "0", count: token.count), options: .literal)
                }
                return (text, appearance.complexStyle.isRightToLeft == true)
            case .tab: return ("\t", false)
            case .lineBreak, .columnBreak, .pageBreak: return ("\n", false)
            case .footnoteReference, .endnoteReference: return (noteLabel(inline), false)
            case .preserved(let node): return (node.drawing.value?.object == nil ? node.plainText : "\u{FFFC}", false)
            case .commentReference, .field, .revision: return ("", false)
            case .image, .shape, .chart, .ruby, .math: return ("\u{FFFC}", false)
            }
        }
        return BidirectionalText.levels(of: texts, isRightToLeft: isRightToLeft)
    }

    /// `levels` has one level for every character, or none in a paragraph that only goes from left to right.
    private func appendTextInline(
        _ run: WordRun, appearance: WordRunAppearance, levels: [UInt8], state: inout WordParagraphLayoutState
    ) {
        guard !appearance.isHidden else { return }
        var segment = ""
        var start = 0
        func flush() {
            guard !segment.isEmpty else { return }
            let runs = appearance.runs(of: segment, hyperlink: run.hyperlink.map { .url($0) })
            state.append(levels.isEmpty ? runs : runs.flatMap { part in
                defer { start += part.plainText.count }
                return part.cut(at: levels[start...])
            })
            segment = ""
        }
        for (index, character) in appearance.rendered(run.text).enumerated() {
            if segment.isEmpty { start = index }
            if character == "\t" {
                flush()
                state.appendTab(style: appearance.style, defaultStop: resolvedStyles.layout.defaultTabStop)
            } else if character.isNewline {
                flush()
                state.flushRuns()
                state.endLine(justified: !resolvedStyles.layout.keepsBrokenLinesRagged)
            } else {
                segment.append(character)
            }
        }
        flush()
    }

    private func appendMathInline(_ math: WordMath, level: UInt8?, state: inout WordParagraphLayoutState) {
        var mathStyle = state.defaultStyle
        mathStyle.isItalic = true
        mathStyle.fonts = FontSet(
            latin: "Cambria Math",
            eastAsian: state.defaultStyle.fonts.eastAsian ?? "Cambria Math",
            complexScript: "Cambria Math"
        )

        if math.isDisplay {
            state.flushRuns()
            if state.hasContent { state.endLine() }
            if !math.nodes.isEmpty {
                let box = OMMLMathRenderer.layout(math.nodes, baseStyle: state.defaultStyle, isDisplay: true)
                let colH = max(box.height + 4, state.pointSize * 1.35)
                let xOffset = max(0, (state.usableWidth - box.width) / 2)
                let yOffset = max(0, (colH - box.height) / 2)
                var mathCol = WordColumn(height: colH)
                mathCol.elements = box.translated(dx: xOffset, dy: yOffset)
                state.appendBlock(mathCol)
            } else {
                var ts = WordTypesetter([TextRun(math.text, style: mathStyle)])
                let piece = ts.take(width: max(1, state.line.right - state.line.left))
                let frame = OfficeFrame.pt(
                    x: max(0, (state.usableWidth - piece.width) / 2),
                    y: 0,
                    width: piece.width,
                    height: max(piece.height, state.pointSize * 1.35)
                )
                let body = TextBody(math.text, style: mathStyle, alignment: .center, insets: .zero)
                var mathCol = WordColumn(height: frame.height.points)
                mathCol.elements.append(.textBox(TextBox(body, frame: frame)))
                state.appendBlock(mathCol)
            }
            return
        }

        if !math.nodes.isEmpty && OMMLMathRenderer.hasStructuredConstructs(math.nodes) {
            state.flushRuns()
            let box = OMMLMathRenderer.layout(math.nodes, baseStyle: state.defaultStyle, isDisplay: false)
            if state.line.advance > 0 && state.line.advance + box.width > state.line.right - state.line.left {
                state.finishLine()
            }
            state.line.appendMathBox(box, textDescent: state.pointSize * 0.24)
            return
        }

        // Formulas always go from left to right.
        mathStyle.bidiLevel = level.map { $0 + $0 % 2 }
        let parts = math.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (idx, part) in parts.enumerated() {
            if idx > 0 { state.flushRuns(); state.endLine() }
            if !part.isEmpty {
                state.runs.append(TextRun(String(part), style: mathStyle))
            }
        }
    }

    /// Places furigana (`rt`) directly centered above `base` while keeping `base` on the exact same
    /// baseline (`bottomOffset == 0`) as adjacent runs on the line.
    private func appendRubyInline(_ ruby: WordRuby, state: inout WordParagraphLayoutState) {
        state.flushRuns()
        let baseStyle = state.cascade.appearance(of: ruby.format).style
        let baseFontSz = baseStyle.fontSize ?? state.pointSize
        let rtFontSz = ruby.phoneticFontSize ?? max(5.5, baseFontSz * 0.5)
        var rtStyle = baseStyle
        rtStyle.fontSize = rtFontSz

        var baseTs = WordTypesetter([TextRun(ruby.base, style: baseStyle)])
        let baseMeas = baseTs.take(width: 10_000)
        let rtWidth: Double
        let rtHeight: Double
        if ruby.phonetic.isEmpty {
            rtWidth = 0
            rtHeight = 0
        } else {
            var rtTs = WordTypesetter([TextRun(ruby.phonetic, style: rtStyle)])
            let m = rtTs.take(width: 10_000)
            rtWidth = m.width
            rtHeight = max(m.height, rtFontSz * 1.15)
        }
        let boxW = max(baseMeas.width, rtWidth)
        let baseH = max(baseMeas.height, baseFontSz * 1.2)

        if state.line.advance > 0 && state.line.advance + boxW > state.line.right - state.line.left {
            state.finishLine()
        }
        let startX = state.line.advance
        if !ruby.phonetic.isEmpty {
            var rtBody = TextBody(ruby.phonetic, style: rtStyle, alignment: .center, insets: .zero)
            rtBody.wrapsText = false
            let rtFrame = OfficeFrame.pt(x: startX, y: 0, width: boxW, height: rtHeight)
            state.line.appendPositioned(.textBox(TextBox(rtBody, frame: rtFrame)), bottomOffset: baseH)
        }
        var baseBody = TextBody(ruby.base, style: baseStyle, alignment: .center, insets: .zero)
        baseBody.wrapsText = false
        let baseFrame = OfficeFrame.pt(x: startX, y: 0, width: boxW, height: baseH)
        state.line.appendPositioned(.textBox(TextBox(baseBody, frame: baseFrame)), bottomOffset: 0)
        state.line.advance += boxW
        state.line.height = max(state.line.height, baseH + rtHeight)
        state.line.ascentHeight = max(state.line.ascentHeight, baseH + rtHeight)
    }

    /// Puts a drawing into the line, or into the next one if it does not fit behind the text. Larger ones shrink.
    func placeInline(
        width: Double, height: Double, state: inout WordParagraphLayoutState, _ element: (OfficeFrame) throws -> PageElement?
    ) rethrows {
        if state.line.advance > 0 && state.line.advance + width > state.line.right - state.line.left {
            state.finishLine()
        }
        let factor = min(1, (state.line.right - state.line.left) / width, state.maxColumnHeight / height)
        let frame = OfficeFrame.pt(x: state.line.advance, y: 0, width: width * factor, height: height * factor)
        if let element = try element(frame) { state.line.append(element, frame: frame) }
    }

    private func appendImageInline(_ image: WordImage, state: inout WordParagraphLayoutState) {
        state.flushRuns()
        guard image.width.isFinite, image.height.isFinite, image.width > 0, image.height > 0 else { return }
        switch image.placement {
        case .inline:
            placeInline(width: image.width, height: image.height, state: &state) { .picture(Self.picture(image, frame: $0)) }
        case .floating:
            guard let object = WordFloatingObject(.image(image)) else { return }
            placeFloatingDrawing(.picture(Self.picture(image, frame: .zero)), object, state: &state)
        }
    }

    /// The picture, cut and turned as in the file.
    private static func picture(_ image: WordImage, frame: OfficeFrame) -> Picture {
        Picture(
            image.image, frame: frame, placement: .stretch,
            crop: ImageCrop(srcRect: image.source.value?.core.first?.firstDescendant(localName: "srcRect")),
            rotation: image.rotation, altText: image.altText
        )
    }

    private func appendShapeInline(_ wordShape: WordShape, state: inout WordParagraphLayoutState) throws {
        state.flushRuns()
        let look = WordShapeLook(wordShape.source.value?.core.first?.firstDescendant(localName: "spPr"))
        guard let makeShape = try element(for: wordShape, look: look) else { return }
        switch wordShape.placement {
        case .inline:
            placeInline(width: wordShape.width, height: wordShape.height, state: &state, makeShape)
        case .floating:
            guard let object = WordFloatingObject(.shape(wordShape)) else { return }
            placeFloatingDrawing(makeShape(.zero), object, state: &state)
        }
    }

    /// Lays out a shape, which can then be put into any frame; `nil` if it has no size. Text of its own flows as on a page
    /// with `flowsText`, and otherwise only if there is more than text.
    func element(for wordShape: WordShape, look: WordShapeLook, flowsText: Bool = false) throws -> ((OfficeFrame) -> PageElement)? {
        let isLine = WordShape.isLine(wordShape.geometry) && wordShape.customGeometry == nil
        guard wordShape.width.isFinite, wordShape.height.isFinite, min(wordShape.width, wordShape.height) >= 0,
              min(wordShape.width, wordShape.height) > 0 || (isLine && max(wordShape.width, wordShape.height) > 0) else { return nil }
        let contents = try layOutDrawings(in: wordShape, look: look, flowsText: flowsText)
        let textBody = contents == nil ? buildShapeTextBody(wordShape) : nil
        let fill: OfficeFillStyle = wordShape.fillImage.map { .picture($0) } ?? wordShape.fillColor.map { .solid($0) } ?? .none
        let stroke: OfficeStrokeStyle? = wordShape.strokeColor.map {
            OfficeStrokeStyle(
                width: .pt(max(0.5, wordShape.strokeWidth)),
                color: $0,
                dash: wordShape.isDashed ? .dash : .solid,
                headArrow: isLine ? look.headArrow : .none,
                tailArrow: isLine ? look.tailArrow : .none
            )
        }
        return { frame in
            if isLine {
                var line = Connector(
                    frame: frame, geometry: wordShape.geometry, stroke: stroke ?? OfficeStrokeStyle(), rotation: wordShape.rotation,
                    isFlippedHorizontally: look.isFlippedHorizontally, isFlippedVertically: look.isFlippedVertically
                )
                line.adjustments = look.adjustments
                return .connector(line)
            }
            var shape = AutoShape(
                wordShape.geometry,
                customGeometry: wordShape.customGeometry,
                frame: frame,
                fill: fill,
                stroke: stroke,
                text: textBody,
                rotation: wordShape.rotation
            )
            shape.adjustments = look.adjustments
            (shape.isFlippedHorizontally, shape.isFlippedVertically) = (look.isFlippedHorizontally, look.isFlippedVertically)
            return contents.map { $0.group(with: shape) } ?? .shape(shape)
        }
    }

    private func appendChartInline(_ wordChart: WordChart, state: inout WordParagraphLayoutState) {
        state.flushRuns()
        guard wordChart.width.isFinite, wordChart.height.isFinite,
              wordChart.width > 0, wordChart.height > 0 else { return }
        switch wordChart.placement {
        case .inline:
            if state.hasContent { state.endLine() }
            let factor = min(
                1,
                (state.line.right - state.line.left) / wordChart.width,
                state.maxColumnHeight / wordChart.height
            )
            let frame = OfficeFrame.pt(
                x: state.line.left,
                y: 0,
                width: wordChart.width * factor,
                height: wordChart.height * factor
            )
            var chartCol = WordColumn(height: frame.height.points)
            chartCol.elements.append(.chart(ChartElement(wordChart.chart, frame: frame)))
            state.appendBlock(chartCol)
        case .floating:
            guard let object = WordFloatingObject(.chart(wordChart)) else { return }
            placeFloatingDrawing(.chart(ChartElement(wordChart.chart)), object, state: &state)
        }
    }

    func flattenForRendering(_ inlines: [WordInline]) -> [WordInline] {
        var result: [WordInline] = []
        for item in inlines {
            switch item {
            case .text(let run) where run.format.isHidden == true:
                break
            case .revision(let rev):
                if rev.type == .insertion {
                    result += flattenForRendering(rev.content)
                }
            case .preserved(var node):
                node.drawing.value = depth < Self.maxDrawingNesting ? node.drawing.value?.read(node.xml) : nil
                result.append(.preserved(node))
            case .field(let field) where field.format.isHidden == true:
                break
            case .field(let field):
                let tokenText: String
                switch field.kind {
                case .page:
                    tokenText = wordDynamicPageToken
                case .numPages:
                    tokenText = wordDynamicNumPagesToken
                case .toc:
                    tokenText = field.cachedResult ?? ""
                default:
                    tokenText = field.evaluatedText(
                        pageNumber: fieldContext.displayPage,
                        totalPages: fieldContext.totalPages
                    )
                }
                if !tokenText.isEmpty {
                    result.append(.text(WordRun(tokenText, format: field.format)))
                }
            case .commentReference:
                break
            default:
                result.append(item)
            }
        }
        return result
    }

    /// Places a paragraph's lines, breaking between columns by its rules. Returns the first line's column.
    private mutating func emitParagraphLines(
        _ lines: [WordColumn],
        rules: WordParagraphBreakRules
    ) throws -> Int? {
        guard !lines.isEmpty else { return nil }
        let total = lines.reduce(0.0) { $0 + $1.height }
        // Room for the first line of the paragraph below.
        let companion = rules.keepsWithNext ? 28.0 : 0
        if current.height > 0, (rules.keepsLinesTogether && lines.count > 1) || rules.keepsWithNext {
            let available = effectiveColumnLimit(adding: lines.flatMap(\.footnoteIDs))
            if current.height + spacing + total + companion > available, total + companion <= available {
                try nextColumn()
            }
        }

        var firstColumn: Int?
        var index = 0
        while index < lines.count {
            let fitting = lineCountThatFits(lines[index...])
            var count = fitting
            let remaining = lines.count - index
            if rules.widowControl, count < remaining {
                if remaining - count == 1 { count -= 1 }
                if index == 0, count == 1 { count = 0 }
            }
            if count <= 0 {
                if current.height > 0 {
                    try nextColumn()
                    continue
                }
                count = max(1, fitting)
            }
            firstColumn = firstColumn ?? completed.count
            try placeDirectly(rules.decorate(lines[index..<(index + count)]))
            index += count
            if index < lines.count { try nextColumn() }
        }
        return firstColumn
    }

    private func lineCountThatFits(_ lines: ArraySlice<WordColumn>) -> Int {
        var bottom = current.height + spacing
        var footnotes: [Int] = []
        var limit = effectiveColumnLimit(adding: footnotes)
        var count = 0
        for line in lines {
            if !line.footnoteIDs.isEmpty {
                footnotes += line.footnoteIDs
                limit = effectiveColumnLimit(adding: footnotes)
            }
            bottom += line.height
            guard bottom <= limit + 0.01 else { break }
            count += 1
        }
        return count
    }
}

/// How a paragraph may break between columns, and the box drawn around each part of it.
struct WordParagraphBreakRules {
    let keepsLinesTogether: Bool
    let widowControl: Bool
    let keepsWithNext: Bool
    let shading: OfficeColor?
    let borders: WordBorders?
    let left: Double
    let right: Double

    /// Stacks `lines` into one column with the paragraph's shading and borders.
    func decorate(_ lines: ArraySlice<WordColumn>) -> WordColumn {
        var column = WordColumn(height: lines.reduce(0.0) { $0 + $1.height })
        // Side borders stand outside the text, at the distance they ask for; shading reaches up to them.
        func outset(_ border: WordBorder?) -> Double {
            guard let border, border.style != .none, border.width > 0 else { return 0 }
            return border.space + max(0.5, border.width)
        }
        let boxLeft = left - outset(borders?.left)
        let boxWidth = right + outset(borders?.right) - boxLeft
        let boxHeight = max(1, column.height)
        if let shading {
            let frame = OfficeFrame.pt(x: boxLeft, y: 0, width: boxWidth, height: boxHeight)
            column.backgroundElements.append(
                .shape(AutoShape(.rectangle, frame: frame, fill: .solid(shading), stroke: nil))
            )
        }
        var y = 0.0
        for line in lines {
            column.backgroundElements += line.backgroundTranslated(x: 0, y: y)
            column.elements += line.translated(x: 0, y: y)
            column.pageElements += line.pageElements
            column.pageBackgroundElements += line.pageBackgroundElements
            for id in line.footnoteIDs where !column.footnoteIDs.contains(id) { column.footnoteIDs.append(id) }
            y += line.height
        }
        if let borders {
            WordFlow.appendBorderShapesStatic(
                borders, rect: WordBorderRect(x: boxLeft, y: 0, w: boxWidth, h: boxHeight), into: &column.elements
            )
        }
        return column
    }
}

extension WordShape {
    /// Lines and connectors, which have no inside.
    static func isLine(_ geometry: PresetGeometry) -> Bool {
        let name = geometry.ooxmlName
        return name == "line" || (name.contains("Connector") && name != "flowChartConnector")
    }
}
