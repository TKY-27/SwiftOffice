import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Column Flow, Paragraph Layout, 2D Visual Math, Ruby and Floating Drawings

struct WordFlow {
    /// Of the current column.
    var width: Double
    var fullPageTextWidth: Double = 0
    let height: Double
    /// Heights of the first pages where they differ from `height`.
    var leadingPageHeights: [Double] = []
    var depth = 0
    var resolvedStyles = WordResolvedStyleSheet()
    var numberingMap = WordNumberingMap()
    /// `nil` without footnotes, and in cells, whose references count for the row of the table.
    var notes: WordPageNotes?
    /// Widths and places of the columns of a page if they differ.
    var columnWidths: [Double] = []
    var columnStarts: [Double] = []
    /// Columns of the first page that the section above has filled.
    var takenColumns = 0
    var noteNumbers = WordNoteNumbers()
    var defaultCellTextDirection: WordTextDirection?
    var fieldContext = WordFieldRenderContext()
    /// Distance between lines of the document grid, where the section has one.
    var linePitch: Double?
    /// Word ignores page and column breaks in tables.
    var isInCell = false
    /// Whether this is a header or footer, but not a cell in one.
    var isMargin = false
    // Flags stand together: what nests on the stack has dozens of copies of this value, and each gap between fields counts.
    /// Space before the next paragraph also applies at the top of the column: the story starts here, or the paragraph
    /// asks for a new page itself. After other breaks Word drops it.
    var keepsSpacingAtTop = true
    /// Whether the paragraph that is being laid out shares its borders with the ones directly above and below.
    var isJoinedAbove = false
    var isJoinedBelow = false
    /// The page this column stands on; `nil` in cells and notes, where objects are placed relative to the text.
    var pageSetup: WordPageSetup?
    /// Where the text of a header or footer starts, from the top of the page.
    var marginTop = 0.0
    /// Text areas of the section's pages; see `WordPageBody.index(ofPage:)`.
    var bodies: [WordPageBody] = []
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
    /// Where the text stands in the structure of the document. Of one element, to keep what nests on the stack small.
    var structure: [WordStructure] = []

    var completed: [WordColumn] = []
    var completedElementCount = 0
    var current = WordColumn()
    var currentFootnoteSet: Set<Int> = []
    /// Where the rows of a footnote end, which pages may break between; `nil` in other text.
    var rowEnds: [WordRowEnd]?
    var rowTop: Double?
    var spacing = 0.0
    /// The page whose columns end early, so that they are about equally high.
    var balancedPage: (index: Int, height: Double)?
    /// Space after the text of the section before, if this one starts below it on the same page.
    var spacingAbove: Double?
    /// What the distance to the next paragraph depends on in the one directly above.
    var paragraphAbove: (style: String, isContextual: Bool, isAfterAutomatic: Bool, list: Int?)?
    var recordedHeadings: [WordRecordedHeading] = []
    /// The column of the first row of the last table.
    var firstTableColumn: Int?

    /// Nothing stands above, so that the next column has no more room than this one.
    var isAtTop: Bool { current.height == 0 && spacingAbove == nil }

    var activeColumnMaxHeight: Double {
        height(ofPage: completed.count / max(1, fieldContext.columnsPerPage))
    }

    func height(ofPage page: Int) -> Double {
        if page < leadingPageHeights.count { return leadingPageHeights[page] }
        return bodies.isEmpty ? height : bodies[WordPageBody.index(ofPage: page)].height
    }

    /// The most that anything can be high here, however little room is left.
    var fullHeight: Double {
        bodies.isEmpty ? height : bodies[WordPageBody.index(ofPage: completed.count / max(1, fieldContext.columnsPerPage))].height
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
        var chain: WordKeptChain?
        // A line in a later column can need room for its note in the first one.
        var starts = WordPageStarts()
        while true {
            // Cells, notes and text boxes keep framed paragraphs in the text, as LibreOffice does.
            if pageSetup != nil { idx = try takeFrames(from: blocks, at: idx, into: &frames) }
            guard idx < blocks.count else { break }
            remember(&starts, index: idx, frames: frames, chain: chain)
            let keepsWithNext = self.keepsWithNext(blocks[idx])
            if keepsWithNext, chain == nil {
                chain = WordKeptChain(start: isAtTop ? [] : [self], index: idx, frames: frames)
            }
            let columnAbove = completed.count
            firstTableColumn = nil
            (isJoinedAbove, isJoinedBelow) = (isJoinedBelow, sharesBorders(blocks, idx))
            var column: Int?
            defer { idx += 1 }
            switch blocks[idx] {
            case .pageBreak where isInCell: break
            case .pageBreak:
                chain = nil
                try place(&frames)
                try advanceToNextPage()
            case .preserved(let node):
                if !node.plainText.isEmpty {
                    column = try compose(WordParagraph(node.plainText), with: &frames)
                }
            case .paragraph(let paragraph):
                column = try compose(paragraph, with: &frames)
            case .table(let table) where try takeTable(table, into: &frames):
                break
            case .table(let table):
                try place(&frames)
                if depth < Self.maxTableNesting {
                    try compose(table)
                } else {
                    try compose(table.rows.flatMap(\.cells).flatMap(\.blocks))
                }
                paragraphAbove = nil
                column = firstTableColumn
            }
            if beginPageAgain(from: &starts, index: &idx, frames: &frames, chain: &chain) { continue }
            if let kept = chain, kept.index < idx, let column, column > columnAbove {
                if let start = kept.start.first, start.completed.count == columnAbove, !startsPage(blocks[idx]) {
                    // The paragraphs above belong to what did not fit, so all of them go to the next column.
                    (self, frames, idx) = (start, kept.frames, kept.index - 1)
                    try nextColumn()
                    chain = nil
                    continue
                }
                chain = WordKeptChain(start: [], index: idx, frames: frames)
            }
            if !keepsWithNext { chain = nil }
        }
        try place(&frames)
    }

    func keepsWithNext(_ block: WordBlock) -> Bool {
        guard case .paragraph(let paragraph) = block else { return false }
        return paragraph.keepsWithNext
            ?? WordTextCascade(sheet: resolvedStyles, table: tableStyle, paragraph: paragraph).inherited(\.keepsWithNext) ?? false
    }

    /// Whether one box is around a paragraph and the block below it.
    private func sharesBorders(_ blocks: [WordBlock], _ index: Int) -> Bool {
        guard index + 1 < blocks.count, case .paragraph(let upper) = blocks[index], case .paragraph(let lower) = blocks[index + 1],
              let box = box(of: upper) else { return false }
        return box == self.box(of: lower)
    }

    private func box(of paragraph: WordParagraph) -> WordParagraphBox? {
        WordParagraphBox(paragraph, cascade: WordTextCascade(sheet: resolvedStyles, table: tableStyle, paragraph: paragraph))
    }

    private func startsPage(_ block: WordBlock) -> Bool {
        guard case .paragraph(let paragraph) = block else { return false }
        if [.pageBreak, .columnBreak].contains(paragraph.content.first) { return true }
        return paragraph.startsNewPage
            ?? WordTextCascade(sheet: resolvedStyles, table: tableStyle, paragraph: paragraph).inherited(\.startsNewPage) ?? false
    }

    /// Lays out a cell's blocks, including the space after the last paragraph, which Word keeps in cells.
    mutating func composeCell(_ blocks: [WordBlock]) throws {
        var blocks = blocks[...]
        // A cell has to end with a paragraph. Behind a table, Word gives an empty one no height.
        if case .paragraph(let last) = blocks.last, last.content.isEmpty, last.list == nil, case .table = blocks.dropLast().last {
            blocks.removeLast()
        }
        try compose(Array(blocks))
        if paragraphAbove?.isAfterAutomatic != true { current.height += spacing }
        spacing = 0
        // A cell is as high as the objects in it that text goes around.
        current.height = max(current.height, objectBottom)
    }

    /// Goes on in the next column that has room above the footnotes.
    mutating func nextColumn() throws {
        repeat { try endColumn() } while notesFillPage
    }

    mutating func endColumn() throws {
        let maxCols = SecurityLimits.standard.maxSlideCount * max(1, fieldContext.columnsPerPage)
        guard completed.count + 1 < maxCols else {
            throw OfficeError.sceneTooComplex
        }
        if (completed.count + 1) % max(1, fieldContext.columnsPerPage) == 0 { closeNotes() }
        completedElementCount += current.elements.count + current.backgroundElements.count
        completed.append(current)
        current = WordColumn()
        if !columnWidths.isEmpty { width = columnWidths[completed.count % columnWidths.count] }
        currentFootnoteSet.removeAll(keepingCapacity: true)
        spacing = 0
        keepsSpacingAtTop = false
        spacingAbove = nil
    }

    mutating func advanceToNextPage() throws {
        let colsPerPage = max(1, fieldContext.columnsPerPage)
        repeat {
            try nextColumn()
        } while colsPerPage > 1 && (completed.count % colsPerPage != 0)
    }

    /// Where text has to end in this column if it also refers to the notes `ids`; see `noteLimit(adding:floor:)`.
    func effectiveColumnLimit(adding ids: [Int], floor: Double? = nil) -> Double {
        let page = completed.count / max(1, fieldContext.columnsPerPage)
        let end = balancedPage.flatMap { $0.index == page ? $0.height : nil } ?? .infinity
        return max(16, min(end, activeColumnMaxHeight, noteLimit(adding: ids, floor: floor)))
    }

    mutating func placeDirectly(_ column: WordColumn) throws {
        for fnID in column.footnoteIDs where currentFootnoteSet.insert(fnID).inserted {
            current.footnoteIDs.append(fnID)
        }
        let yOffset = current.height + spacing
        try addNotes(column.footnoteIDs, bottom: yOffset + (column.referenceEnd ?? column.height))
        if rowEnds != nil { rowTop = rowTop ?? yOffset }
        current.backgroundElements += column.backgroundTranslated(x: 0, y: yOffset)
        current.elements += column.translated(x: 0, y: yOffset)
        current.pageElements += column.pageElements
        current.pageBackgroundElements += column.pageBackgroundElements
        current.height += column.height + spacing
        current.leading = column.leading
        spacing = 0
        let totalNodes = current.elements.count + current.backgroundElements.count + completedElementCount
        guard totalNodes <= SecurityLimits.standard.maxXMLNodeCount else {
            throw OfficeError.sceneTooComplex
        }
    }

    /// A page may break below what has been placed.
    mutating func endRow() {
        guard rowEnds != nil, let top = rowTop else { return }
        rowEnds?.append(WordRowEnd(current, index: completed.count, top: top))
        rowTop = nil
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
        format mark: WordRunFormat,
        cascade: WordTextCascade,
        tabStops: [WordTabStop],
        metrics: WordParagraphMetrics
    ) -> (marker: WordListMarker, textStart: Double)? {
        guard !text.isEmpty else { return nil }
        // The number looks like the mark at the end of the paragraph, unless the list says otherwise.
        var format = mark
        format.isUnderlined = false
        if let own = level?.markerStyle {
            format.isBold = own.isBold ?? format.isBold
            format.isItalic = own.isItalic ?? format.isItalic
            format.color = own.color ?? format.color
            format.fontSize = own.fontSize ?? format.fontSize
            // Bullets are Unicode by now, but the signs of picture fonts are drawn best with those.
            if level?.kind == .numbered || SymbolFont.isPictureFont(own.fontName) { format.fontName = own.fontName ?? format.fontName }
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

/// The lines around a paragraph. Neighbours with the same ones share a box.
struct WordParagraphBox: Equatable {
    let borders: WordBorders
    private let left: Double
    private let right: Double

    init?(_ paragraph: WordParagraph, cascade: WordTextCascade) {
        guard let borders = paragraph.borders ?? cascade.inherited(\.borders) else { return nil }
        let metrics = WordParagraphMetrics(paragraph, cascade: cascade, listLevel: nil)
        (self.borders, left, right) = (borders, metrics.indentLeft, metrics.indentRight)
    }

    /// Room between the text and the other side of a line above or below it.
    static func height(of border: WordBorder?) -> Double {
        let thickness = WordBorder.thickness(border)
        return thickness > 0 ? max(0, border?.space ?? 0) + thickness : 0
    }
}

extension WordBorder {
    /// What the whole border takes. The file gives the width of a single line, and gaps are as wide as the lines.
    static func thickness(_ border: WordBorder?) -> Double {
        guard let border, border.style != .none, border.width > 0 else { return 0 }
        return switch border.style {
        case .double: border.width * 3
        case .triple: border.width * 5
        default: border.width
        }
    }
}

/// Paragraphs that have to stand in one column with the block below them.
struct WordKeptChain {
    /// The layout above the first of them; empty if that stands at the top of a column and cannot go anywhere.
    let start: [WordFlow]
    let index: Int
    let frames: WordPendingFrames
}

/// A paragraph that is ready for its lines.
private struct WordParagraphStart {
    var state: WordParagraphLayoutState
    var rules: WordParagraphBreakRules
    let headingLevel: Int?
    let spacingAfter: Double
}

extension WordFlow {
    /// Boxes in the paragraph call this again, so whatever takes much stack is in functions that have returned by then.
    /// Returns the column of the first line.
    @discardableResult
    mutating func compose(_ paragraph: WordParagraph) throws -> Int {
        let inlines = flattenForRendering(paragraph.content)
        let objects = inlines.compactMap(WordFloatingObject.init)
        let isAnchor = objects.contains(where: \.movesText)
        try startColumn(for: paragraph, isAnchor: isAnchor)
        let before = !objects.isEmpty || !columnWidths.isEmpty || currentWrapAreas.contains { $0.bottom > current.height } ? [self] : []
        // At its top too, a column can have no room left below the objects of other paragraphs. The paragraph takes its own ones
        // along, which helps where notes take room from them.
        let isCovered = wrapAreas[completed.count]?.isEmpty == false || (isAnchor && notes?.rows.isEmpty == false)
        let coveredColumn = isCovered ? completed.count : nil
        var start = start(paragraph, inlines: inlines)
        start.rules.coveredColumn = coveredColumn
        start.state.path = [beginPart(paragraph, headingLevel: start.headingLevel)]
        let firstColumn = try layoutParagraphInlines(inlines, paragraph: paragraph, rules: start.rules, state: &start.state)
        if let before = before.first, firstColumn > before.completed.count,
           !before.isAtTop || coveredColumn != nil, !start.state.startsWithBreak {
            // The paragraph moved to the next column, where it has no space before and other objects stand beside its lines.
            self = before
            try nextColumn()
            return try compose(paragraph)
        }
        structure[0].nextID = start.state.path[0].nextID
        if isAnchor {
            anchorColumns[anchorCount] = firstColumn
            anchorCount += 1
        }
        let title = paragraph.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let headingLevel = start.headingLevel, depth == 0, !title.isEmpty, !paragraph.isTOCEntry {
            recordedHeadings.append(WordRecordedHeading(
                level: headingLevel, title: title, bookmarks: paragraph.bookmarks, columnIndex: firstColumn,
                isRead: paragraph.source.value.map { $0.original.content == paragraph.content && $0.original.style == paragraph.style }
                    ?? false
            ))
        }
        spacing = start.spacingAfter
        return firstColumn
    }

    /// Goes to the next page or column where the paragraph asks for it.
    private mutating func startColumn(for paragraph: WordParagraph, isAnchor: Bool) throws {
        let cascade = WordTextCascade(sheet: resolvedStyles, table: tableStyle, paragraph: paragraph)
        if paragraph.startsNewPage ?? cascade.inherited(\.startsNewPage) ?? false, !isAtTop {
            try advanceToNextPage()
            keepsSpacingAtTop = true
        }
        if isAnchor, !isAtTop, pushedAnchors.contains(anchorCount) { try nextColumn() }
    }

    private mutating func start(_ paragraph: WordParagraph, inlines: [WordInline]) -> WordParagraphStart {
        let cascade = WordTextCascade(sheet: resolvedStyles, table: tableStyle, paragraph: paragraph)
        let headingLevel = Self.headingLevel(for: paragraph.style, chain: cascade.paragraph)
        let keepsLinesTogether = paragraph.keepsLinesTogether ?? cascade.inherited(\.keepsLinesTogether) ?? false
        let isRTL = paragraph.isRightToLeft ?? cascade.inherited(\.isRightToLeftParagraph) ?? false
        let (markerText, listLevel) = marker(for: paragraph.list)
        let metrics = WordParagraphMetrics(paragraph, cascade: cascade, listLevel: listLevel, linePitch: linePitch)
        let defaultStyle = cascade.appearance().style
        let usableWidth = max(12, width - min(width * 0.6, metrics.indentRight))
        let indent = min(usableWidth - 1, metrics.indentLeft)
        let tabStops = cascade.tabStops(for: paragraph)
        let placed = placeMarker(
            markerText, level: listLevel, format: paragraph.mark.value?.value ?? WordRunFormat(), cascade: cascade,
            tabStops: tabStops, metrics: metrics
        )
        let firstIndent = min(usableWidth - 1, placed?.textStart ?? indent + metrics.firstLineIndent)

        let lead = applySpacingBefore(
            metrics, style: cascade.paragraph.last?.styleID ?? String(describing: paragraph.style), list: paragraph.list?.numberingID
        )
        var state = WordParagraphLayoutState(
            usableWidth: usableWidth, fullColumnWidth: width, maxColumnHeight: fullHeight,
            firstIndent: firstIndent, indent: indent, pointSize: defaultStyle.fontSize ?? 11,
            effectiveAlignment: paragraph.alignment ?? cascade.inherited(\.alignment),
            effectiveRTL: isRTL, cascade: cascade, defaultStyle: defaultStyle,
            emptyHeight: OfficeTextFont.lineHeight(of: paragraph.mark.value.map { cascade.appearance(of: $0.value).style } ?? defaultStyle),
            metrics: metrics,
            linePitch: linePitch, tabStops: tabStops, marker: placed?.marker
        )
        startLines(of: &state, with: inlines[...], lead: lead)
        let edges = (left: min(indent, indent + metrics.firstLineIndent), right: usableWidth)
        let isJoinedAbove = isJoinedAbove && current.height > 0
        var borders = paragraph.borders ?? cascade.inherited(\.borders)
        if isJoinedAbove { borders?.top = nil }
        if isJoinedBelow { borders?.bottom = nil }
        state.borderRoom = (WordParagraphBox.height(of: borders?.top), WordParagraphBox.height(of: borders?.bottom))
        let rules = WordParagraphBreakRules(
            keepsLinesTogether: keepsLinesTogether, widowControl: metrics.widowControl,
            shading: cascade.shading(for: paragraph),
            borders: borders, gapAbove: isJoinedAbove ? spacing : 0,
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
    private mutating func applySpacingBefore(_ metrics: WordParagraphMetrics, style: String, list: Int?) -> Double {
        let isSameStyle = paragraphAbove?.style == style
        let isSameList = list != nil && list == paragraphAbove?.list
        let isFirst = completed.isEmpty && isAtTop
        let leavesOut = (metrics.contextualSpacing && isSameStyle) || (metrics.isBeforeAutomatic && (isSameList || isFirst))
        let before = leavesOut ? 0 : metrics.spacingBefore
        if current.height > 0, isSameList, paragraphAbove?.isAfterAutomatic == true { spacing = 0 }
        if let above = spacingAbove, current.height == 0 { spacing = above }
        if current.height > 0, isSameStyle, paragraphAbove?.isContextual == true { spacing = 0 }
        let after = spacing
        if current.height > 0 || spacingAbove != nil {
            spacing = resolvedStyles.layout.addsParagraphSpacing ? spacing + before : max(spacing, before)
        } else {
            spacing = keepsSpacingAtTop ? before : 0
        }
        paragraphAbove = (style, metrics.contextualSpacing, metrics.isAfterAutomatic, list)
        return spacing - after
    }

    private static func headingLevel(for style: WordParagraphStyle, chain: [WordResolvedStyle]) -> Int? {
        switch style {
        case .heading(let level): min(max(level, 1), 9)
        case .custom: chain.compactMap(\.outlineLevel).last.flatMap { (0...8).contains($0) ? $0 + 1 : nil }
        case .title, .normal: nil
        }
    }

    /// Returns the column of the first line.
    private mutating func layoutParagraphInlines(
        _ flattened: [WordInline],
        paragraph: WordParagraph,
        rules: WordParagraphBreakRules,
        state: inout WordParagraphLayoutState
    ) throws -> Int {
        var (inlines, rules, firstColumn) = (flattened, rules, Int?.none)
        if !columnWidths.isEmpty { inlines = separated(inlines, cascade: state.cascade) }
        while let position = try layoutLines(inlines, paragraph: paragraph, rules: rules, firstColumn: &firstColumn, state: &state) {
            // Nothing stands in the column above: the whole paragraph is laid out again.
            if firstColumn == nil, !state.startsWithBreak { return completed.count }
            inlines = rest(of: inlines, from: position)
            (state, rules) = continued(state, rules: rules)
            startLines(of: &state, with: inlines[...])
        }
        return firstColumn ?? completed.count
    }

    /// Lays out text and places its lines, up to a column of another width. Returns where the text goes on there.
    private mutating func layoutLines(
        _ flattened: [WordInline],
        paragraph: WordParagraph,
        rules: WordParagraphBreakRules,
        firstColumn: inout Int?,
        state: inout WordParagraphLayoutState
    ) throws -> WordLinePosition? {
        var start = WordLinePosition(inline: 0, units: 0)
        func place(isEnd: Bool = false) throws -> WordLinePosition? {
            let ends = [start] + state.lineEnds
            state.lineEnds.removeAll()
            let placed = try emitParagraphLines(state.takeLines(isEnd: isEnd), rules: rules, width: state.fullColumnWidth)
            firstColumn = firstColumn ?? placed.firstColumn
            return placed.rest.map { ends[$0] }
        }
        let appearances = flattened.map { inline -> WordRunAppearance? in
            guard case .text(let run) = inline else { return nil }
            return state.cascade.appearance(of: run.format, link: run.hyperlink)
        }
        let levels = directionLevels(of: flattened, appearances: appearances, isRightToLeft: state.effectiveRTL)
        for (index, inline) in flattened.enumerated() {
            let ownLevels = levels?[index] ?? []
            switch inline {
            case .columnBreak where isInCell, .pageBreak where isInCell: break
            case .columnBreak, .pageBreak:
                state.flushRuns()
                if state.hasContent { state.endLine() }
                if let rest = try place() { return rest }
                state.startsWithBreak = firstColumn == nil
                if inline == .pageBreak { try advanceToNextPage() } else { try nextColumn() }
                start = WordLinePosition(inline: index + 1, units: 0)
                if needsNewLines(rules, laidOutFor: state.fullColumnWidth) { return start }
                startLines(of: &state, with: flattened[(index + 1)...])
            case .shape(let wordShape):
                try appendShapeInline(wordShape, state: &state)
            case .preserved(let node) where node.drawing.value?.object != nil:
                try appendDrawnObject(in: node, state: &state)
            default:
                append(inline, appearance: appearances[index], levels: ownLevels, state: &state)
            }
            state.nextInline = index + 1
            // The line that a break ends has it behind its text.
            if inline.endsLine, let last = state.lineEnds.indices.last {
                state.lineEnds[last] = WordLinePosition(inline: index + 1, units: 0)
            }
        }

        state.flushRuns()
        let endsWithBreak = paragraph.content.last == .pageBreak || paragraph.content.last == .columnBreak
        // Behind a line break at the end, the paragraph has one more line.
        if state.hasContent || flattened.last == .lineBreak || (state.lineColumns.isEmpty && !endsWithBreak) {
            // `w:jc="distribute"` stretches the last line too.
            let jc = paragraph.source.value?.firstChild("pPr")?.firstChild(localName: "jc")
            state.endLine(justified: jc?.attribute(localName: "val") == "distribute")
        }
        return try place(isEnd: true)
    }
}

private extension WordInline {
    /// A line break, also as a character of a run.
    var endsLine: Bool {
        if case .text(let run) = self { return run.text.first?.isNewline == true }
        return self == .lineBreak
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
                var style = state.defaultStyle
                if let font = node.pictureFont { style.fonts.latin = font }
                state.append(TextRun(node.plainText, style: style), levels: levels)
            } else {
                reserveRoom(for: node, state: &state)
            }
        case .shape, .pageBreak, .columnBreak, .field, .commentReference, .revision:
            break
        }
    }

    func noteLabel(_ reference: WordInline) -> String {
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
        let node = state.nextRuby()
        if !ruby.phonetic.isEmpty {
            var rtBody = TextBody(ruby.phonetic, style: rtStyle, alignment: .center, insets: .zero)
            rtBody.wrapsText = false
            let rtFrame = OfficeFrame.pt(x: startX, y: 0, width: boxW, height: rtHeight)
            let reading = PageElement.textBox(TextBox(rtBody, frame: rtFrame)).enclosed(in: [node, SemanticNode(.rubyText, id: 1)])
            state.line.appendPositioned(reading, bottomOffset: baseH)
        }
        var baseBody = TextBody(ruby.base, style: baseStyle, alignment: .center, insets: .zero)
        baseBody.wrapsText = false
        let baseFrame = OfficeFrame.pt(x: startX, y: 0, width: boxW, height: baseH)
        let base = PageElement.textBox(TextBox(baseBody, frame: baseFrame))
        state.line.appendPositioned(
            ruby.phonetic.isEmpty ? base : base.enclosed(in: [node, SemanticNode(.rubyBase, id: 0)]), bottomOffset: 0
        )
        state.line.advance += boxW
        state.line.height = max(state.line.height, baseH + rtHeight)
        state.line.ascentHeight = max(state.line.ascentHeight, baseH + rtHeight)
    }

    /// A drawing in the line that cannot be shown, such as SmartArt, leaves its room empty.
    private func reserveRoom(for node: WordPreservedElement, state: inout WordParagraphLayoutState) {
        guard let extent = node.xml.firstDescendant(localName: "inline")?.firstChild(localName: "extent"),
              let width = extent.attribute(localName: "cx").flatMap(Double.init).map({ $0 / WordXML.emuPerPoint }),
              let height = extent.attribute(localName: "cy").flatMap(Double.init).map({ $0 / WordXML.emuPerPoint }),
              (1...1_584).contains(width), (1...1_584).contains(height) else { return }
        state.flushRuns()
        placeInline(width: width, height: height, state: &state) {
            .shape(AutoShape(.rectangle, frame: $0, fill: .none, stroke: nil))
        }
    }

    /// Puts a drawing into the line, or into the next one if it does not fit behind the text. Those that are
    /// higher than the page or wider than a cell shrink. Wider than the text, they reach into the margin.
    /// A lowered one reaches as far down as the text, others stand on the baseline.
    func placeInline(
        width: Double, height: Double, isLowered: Bool = false, state: inout WordParagraphLayoutState,
        _ element: (OfficeFrame) throws -> PageElement?
    ) rethrows {
        if state.line.advance > 0 && state.line.advance + width > state.line.right - state.line.left {
            state.finishLine()
        }
        let factor = min(1, isInCell ? (state.line.right - state.line.left) / width : 1, state.maxColumnHeight / height)
        let frame = OfficeFrame.pt(x: state.line.advance, y: 0, width: width * factor, height: height * factor)
        guard let element = try element(frame) else { return }
        if !isLowered { state.line.drawings.insert(state.line.elements.count) }
        state.line.append(element, frame: frame)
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
            rotation: image.rotation, altText: image.altText,
            isDecorative: image.source.value?.core.first?.isDecorativeDrawing == true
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
                rotation: wordShape.rotation,
                altText: textBody == nil ? wordShape.altText : nil,
                isDecorative: wordShape.source.value?.core.first?.isDecorativeDrawing == true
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
                1, isInCell ? (state.line.right - state.line.left) / wordChart.width : 1, state.maxColumnHeight / wordChart.height
            )
            let frame = OfficeFrame.pt(
                x: state.line.left,
                y: 0,
                width: wordChart.width * factor,
                height: wordChart.height * factor
            )
            var chartCol = WordColumn(height: frame.height.points)
            chartCol.elements.append(.chart(ChartElement(wordChart.chart, frame: frame, altText: wordChart.altText)))
            state.appendBlock(chartCol)
        case .floating:
            guard let object = WordFloatingObject(.chart(wordChart)) else { return }
            placeFloatingDrawing(.chart(ChartElement(wordChart.chart, altText: wordChart.altText)), object, state: &state)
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
                case .page where !field.isLocked:
                    tokenText = wordDynamicPageToken
                case .numPages where !field.isLocked:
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

    /// Places a paragraph's lines, breaking between columns by its rules. Returns the first line's column and the first line
    /// that is left because it comes to a column of another width.
    private mutating func emitParagraphLines(
        _ lines: [WordColumn],
        rules: WordParagraphBreakRules,
        width: Double
    ) throws -> (firstColumn: Int?, rest: Int?) {
        guard !lines.isEmpty else { return (nil, nil) }
        let total = lines.reduce(0.0) { $0 + $1.height }
        if !isAtTop, rules.keepsLinesTogether, lines.count > 1 {
            let available = effectiveColumnLimit(adding: lines.flatMap(\.footnoteIDs))
            if current.height + spacing + total > available, total <= available {
                try nextColumn()
                if needsNewLines(rules, laidOutFor: width) { return (nil, 0) }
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
                if !isAtTop || rules.coveredColumn == completed.count {
                    try nextColumn()
                    if needsNewLines(rules, laidOutFor: width) { return (firstColumn, index) }
                    continue
                }
                count = max(1, fitting)
            }
            firstColumn = firstColumn ?? completed.count
            // The lines of a footnote are rows of their own, unless there is a box around them.
            let step = rowEnds != nil && rules.borders == nil ? 1 : count
            for start in stride(from: index, to: index + count, by: step) {
                try placeDirectly(rules.decorate(lines[start..<(start + step)], gapAbove: start == 0 ? rules.gapAbove : 0))
                endRow()
            }
            index += count
            if index < lines.count {
                try nextColumn()
                if needsNewLines(rules, laidOutFor: width) { return (firstColumn, index) }
            }
        }
        return (firstColumn, nil)
    }

    private func lineCountThatFits(_ lines: ArraySlice<WordColumn>) -> Int {
        var bottom = current.height + spacing
        var footnotes: [Int] = []
        var limit = effectiveColumnLimit(adding: [])
        var count = 0
        for line in lines {
            bottom += line.height
            // What a line spacing above 1 adds below the last line may stand in the margin.
            let end = bottom - line.leading
            guard end <= limit + 0.01 else { break }
            if !line.footnoteIDs.isEmpty {
                footnotes += line.footnoteIDs
                guard end <= effectiveColumnLimit(adding: footnotes) + 0.01 else { break }
                limit = effectiveColumnLimit(adding: footnotes, floor: end)
            }
            count += 1
        }
        return count
    }
}

/// How a paragraph may break between columns, and the box drawn around each part of it.
struct WordParagraphBreakRules {
    let keepsLinesTogether: Bool
    let widowControl: Bool
    let shading: OfficeColor?
    let borders: WordBorders?
    /// Distance from the paragraph above if one box is around both.
    var gapAbove = 0.0
    /// The column that the paragraph starts in, if objects stand there and it may leave them.
    var coveredColumn: Int?
    let left: Double
    var right: Double
    /// How often the paragraph has come to a column of another width.
    var widthChanges = 0

    /// Stacks `lines` into one column with the paragraph's shading and borders.
    func decorate(_ lines: ArraySlice<WordColumn>, gapAbove: Double = 0) -> WordColumn {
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
            if !line.footnoteIDs.isEmpty { column.referenceEnd = y - line.leading }
        }
        column.leading = lines.last?.leading ?? 0
        if let borders {
            WordFlow.appendBorderShapesStatic(
                borders, rect: WordBorderRect(x: boxLeft, y: -gapAbove, w: boxWidth, h: boxHeight + gapAbove), into: &column.elements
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
