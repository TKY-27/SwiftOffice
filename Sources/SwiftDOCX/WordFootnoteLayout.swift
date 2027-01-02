import SwiftOfficeCore
import SwiftOfficeRender

/// Lays out footnotes in rows that pages take one after the other, each note once for every width it is needed in.
final class WordFootnoteLayout {
    /// A line of a note, or a row of a table in it.
    struct Row {
        let content: WordColumn
        /// Distance from the row above.
        let gap: Double
        let startsNote: Bool
        /// Space after the last paragraph of a note.
        var spacingAfter = 0.0
    }

    /// The columns that the notes of a page stand in, which are those of its text.
    struct Area: Hashable {
        let width: Double
        let height: Double
        let linePitch: Double?
    }

    private struct Request: Hashable {
        let id: Int
        let area: Area
    }

    /// The line above the notes stands in a paragraph of its own.
    let separatorHeight: Double
    private let document: WordDocument
    private let notes: [Int: WordNote]
    private let numbers: WordNoteNumbers
    private let totalPages: Int?
    private var laidOut: [Request: Result<[Row], any Error>] = [:]

    init?(document: WordDocument, numbers: WordNoteNumbers, totalPages: Int?) {
        guard !document.footnotes.isEmpty else { return nil }
        (self.document, self.numbers, self.totalPages) = (document, numbers, totalPages)
        notes = Dictionary(document.footnotes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let normal = WordTextCascade(sheet: document.resolvedStyles, table: [], paragraph: WordParagraph())
        separatorHeight = OfficeTextFont.lineHeight(of: normal.appearance().style)
    }

    func rows(of id: Int, in area: Area) -> Result<[Row], any Error> {
        let request = Request(id: id, area: area)
        if let known = laidOut[request] { return known }
        let result = Result<[Row], any Error> { try compose(id, in: area) }
        laidOut[request] = result
        return result
    }

    private func compose(_ id: Int, in area: Area) throws -> [Row] {
        guard let note = notes[id] else { return [] }
        var flow = WordFlow(
            width: area.width, fullPageTextWidth: area.width, height: area.height, resolvedStyles: document.resolvedStyles,
            numberingMap: document.numberingMap, fieldContext: WordFieldRenderContext(totalPages: totalPages), linePitch: area.linePitch,
            structure: [WordStructure(parent: [WordFlow.noteNode(id, isEndnote: false)])]
        )
        flow.rowEnds = []
        try flow.compose(blocks(of: note))
        let ends = Dictionary(grouping: flow.rowEnds ?? [], by: \.column)
        var rows: [Row] = []
        for (index, column) in (flow.completed + [flow.current]).enumerated() {
            var start = WordRowEnd()
            // What comes behind the last row, such as the line below a table, is a row too.
            for end in (ends[index] ?? []) + [WordRowEnd(column, index: index, top: nil)] {
                let top = end.top ?? start.height
                guard end.height > start.height || end.hasMore(than: start) else { continue }
                rows.append(Row(content: column.part(from: start, to: end, top: top), gap: top - start.height, startsNote: rows.isEmpty))
                start = end
            }
        }
        if !rows.isEmpty { rows[rows.count - 1].spacingAfter = flow.spacing }
        return rows
    }

    /// The text of a note behind its number.
    private func blocks(of note: WordNote) -> [WordBlock] {
        var blocks = note.blocks
        guard case .paragraph(var first) = blocks.first else { return blocks }
        let label = numbers.footnotes[note.id].map { $0.value == nil ? "" : $0.label } ?? String(note.id)
        if note.origin.value != nil {
            // The file says how its notes look.
            first.content.insert(document.noteMark(label, before: first), at: 0)
        } else {
            for index in first.content.indices {
                guard case .text(var run) = first.content[index], run.format.fontSize == nil else { continue }
                run.format.fontSize = 9
                first.content[index] = .text(run)
            }
            let format = WordRunFormat(fontSize: 8.5, verticalPosition: .superscript)
            first.content.insert(.text(WordRun(label.isEmpty ? "" : label + " ", format: format)), at: 0)
            (first.spacingBefore, first.spacingAfter) = (1, 2)
        }
        blocks[0] = .paragraph(first)
        return blocks
    }

    // MARK: Pages

    /// How high rows stand in level columns, with the line above them; `nil` if that is more than `most`.
    func height(of rows: ArraySlice<Row>, columns: Int, most: Double) -> Double? {
        guard !rows.isEmpty else { return 0 }
        let room = most - separatorHeight + 0.01
        var total = 0.0
        for index in rows.indices {
            total += rows[index].content.height
            // Only one column has all the distances.
            if columns == 1 { total += Self.gap(above: index, in: rows, isTop: index == rows.startIndex) }
            guard total <= room * Double(columns) else { return nil }
        }
        if columns == 1 { return separatorHeight + total }
        var height = total / Double(columns)
        while height <= room {
            let filled = Self.fill(rows, columns: columns, height: height)
            if filled.count == rows.count { return separatorHeight + height }
            height = filled.nextHeight
        }
        return nil
    }

    /// Fills the bottom of a page with as many rows as fit below each other in `height`, but at least with one if there is
    /// nothing else on the page, and removes them from `rows`.
    func place(
        _ rows: inout ArraySlice<Row>, columns: Int, starts: [Double], height: Double, isOnlyContent: Bool, width: Double
    ) -> WordColumn? {
        let level = self.height(of: rows, columns: columns, most: height) ?? height
        var filled = Self.fill(rows, columns: columns, height: level - separatorHeight)
        if filled.count == 0, isOnlyContent { filled = ([1], 1, 0) }
        guard filled.count > 0 else { return nil }
        let line = OfficeFrame.pt(x: starts[0], y: separatorHeight / 2, width: min(144, width * 0.35), height: 0.6)
        var result = WordColumn(height: separatorHeight)
        result.elements = [.shape(AutoShape(.rectangle, frame: line, fill: .solid(.rgb(100, 100, 100)), stroke: nil))]
        var index = rows.startIndex
        for (column, count) in filled.counts.enumerated() {
            let (x, start) = (starts[column], index)
            var y = separatorHeight
            while index < start + count {
                let row = rows[index]
                y += Self.gap(above: index, in: rows, isTop: index == start)
                result.elements += row.content.placedBackground(x: x, y: y) + row.content.placed(x: x, y: y)
                y += row.content.height
                index += 1
            }
            result.height = max(result.height, y)
        }
        rows = rows[index...]
        return result
    }

    /// At the top of a column there is no space, unless the note begins there below the line above all notes.
    private static func gap(above index: Int, in rows: ArraySlice<Row>, isTop: Bool) -> Double {
        if isTop { return index == rows.startIndex && rows[index].startsNote ? rows[index].gap : 0 }
        return max(rows[index - 1].spacingAfter, rows[index].gap)
    }

    /// Fills one column after the other. `nextHeight` is the least height that takes another row in one of them.
    private static func fill(_ rows: ArraySlice<Row>, columns: Int, height: Double) -> (counts: [Int], count: Int, nextHeight: Double) {
        var (counts, index, next) = ([Int](), rows.startIndex, Double.infinity)
        for _ in 0..<columns where index < rows.endIndex {
            let start = index
            var used = 0.0
            while index < rows.endIndex {
                let bottom = used + gap(above: index, in: rows, isTop: index == start) + rows[index].content.height
                guard bottom <= height + 0.01 else {
                    next = min(next, bottom)
                    break
                }
                (used, index) = (bottom, index + 1)
            }
            counts.append(index - start)
        }
        return (counts, index - rows.startIndex, next)
    }
}

/// Where a row of a note ends in its column, and how many elements stand above that.
struct WordRowEnd {
    var column = 0
    /// Where the row starts; `nil` if it follows directly.
    var top: Double?
    var height = 0.0
    fileprivate var counts = (elements: 0, background: 0, page: 0, pageBackground: 0)

    init() {}

    init(_ content: WordColumn, index: Int, top: Double?) {
        (column, self.top, height) = (index, top, content.height)
        counts = (
            content.elements.count, content.backgroundElements.count, content.pageElements.count, content.pageBackgroundElements.count
        )
    }

    fileprivate func hasMore(than other: WordRowEnd) -> Bool { counts != other.counts }
}

private extension WordColumn {
    func part(from start: WordRowEnd, to end: WordRowEnd, top: Double) -> WordColumn {
        var part = WordColumn(height: end.height - top)
        part.elements = Array(elements[start.counts.elements..<end.counts.elements])
        part.backgroundElements = Array(backgroundElements[start.counts.background..<end.counts.background])
        part.pageElements = Array(pageElements[start.counts.page..<end.counts.page])
        part.pageBackgroundElements = Array(pageBackgroundElements[start.counts.pageBackground..<end.counts.pageBackground])
        part.elements = part.translated(x: 0, y: -top)
        part.backgroundElements = part.backgroundTranslated(x: 0, y: -top)
        return part
    }
}

// MARK: - Notes of a Page

/// The footnotes below the text that is being laid out. Measured in Word: they stand in as many columns as the text, all level;
/// a line needs room below it for the start of its note; and the note takes what it needs of that page and the next ones.
struct WordPageNotes {
    let layout: WordFootnoteLayout
    /// What earlier pages have left, and the notes of this one.
    var rows: ArraySlice<WordFootnoteLayout.Row> = []
    /// Bottom of the last line on the page that refers to a note.
    var floor = 0.0
    /// Notes that are on a page or in `rows`.
    var known: Set<Int> = []
    var byPage: [Int: WordColumn] = [:]
    /// Room that pages keep free in all columns, because a line in a later one refers to a note.
    var reserves: [Int: (height: Double, tries: Int)] = [:]
    /// A page that has to be laid out again with this room.
    var conflict: (page: Int, height: Double)?
}

extension WordFlow {
    private var columnsPerPage: Int { max(1, fieldContext.columnsPerPage) }
    private var pageIndex: Int { completed.count / columnsPerPage }
    /// The columns of the page that belong to this section.
    private var ownColumns: Range<Int> { (pageIndex == 0 ? takenColumns : 0)..<columnsPerPage }
    /// Where the text of the columns ends that are done on this page.
    private var bottomsBefore: [Double] { completed[(pageIndex * columnsPerPage)...].map { $0.height - $0.leading } }
    private var bottom: Double { max(bottomsBefore.max() ?? 0, current.height - current.leading) }

    /// shortcut: Word breaks the lines of a note for each column that it stands in; matters once such documents have notes.
    private var noteArea: WordFootnoteLayout.Area {
        WordFootnoteLayout.Area(width: columnWidths.min() ?? width, height: height, linePitch: linePitch)
    }

    /// The rows of notes, of the last one only the first. An error shows up again when the line is placed.
    private func firstRows(of ids: [Int], in layout: WordFootnoteLayout) -> [WordFootnoteLayout.Row] {
        ids.flatMap { id in
            guard case .success(let rows) = layout.rows(of: id, in: noteArea) else { return [WordFootnoteLayout.Row]() }
            return id == ids.last ? Array(rows.prefix(1)) : rows
        }
    }

    /// Where the text of the page has to end above its notes. For a line that also refers to `ids`, that is the lowest place
    /// where its note can begin. The lines below such a line, which ends at `floor`, make room for the whole note.
    func noteLimit(adding ids: [Int], floor: Double? = nil) -> Double {
        guard let notes else { return .infinity }
        let page = activeColumnMaxHeight
        let end = page - (notes.reserves[pageIndex]?.height ?? 0)
        let new = ids.filter { !notes.known.contains($0) }
        guard !new.isEmpty || !notes.rows.isEmpty else { return end }
        var rows = notes.rows
        if !new.isEmpty { rows += firstRows(of: new, in: notes.layout) }
        if floor != nil, let last = new.last, case .success(let own) = notes.layout.rows(of: last, in: noteArea) {
            rows += own.dropFirst()
        }
        let needed = notes.layout.height(of: rows, columns: ownColumns.count, most: page) ?? page
        guard floor != nil || new.isEmpty else { return min(end, page - needed) }
        return min(end, max(page - needed, floor ?? notes.floor, bottomsBefore.max() ?? 0))
    }

    /// The least that notes with these references take from a page.
    func noteHeightOnNextPage(_ ids: [Int]) -> Double {
        guard let notes, !ids.isEmpty else { return 0 }
        return notes.layout.height(of: firstRows(of: ids, in: notes.layout)[...], columns: columnsPerPage, most: height) ?? 0
    }

    /// The notes leave no line for text on the page that begins here.
    var notesFillPage: Bool {
        guard let notes, !notes.rows.isEmpty, notes.floor == 0, bottom == 0 else { return false }
        return noteLimit(adding: []) < 16
    }

    /// Adds the notes of a line or row that ends at `bottom`.
    mutating func addNotes(_ ids: [Int], bottom: Double) throws {
        let new = ids.filter { notes?.known.insert($0).inserted == true }
        guard !new.isEmpty, let layout = notes?.layout else { return }
        let rows = try new.flatMap { try layout.rows(of: $0, in: noteArea).get() }
        notes?.rows += rows
        // The lines of a page come in order, but those of a later column start at the top again.
        let floor = notes?.floor ?? 0
        notes?.floor = max(floor, bottom)
        if columnsPerPage > 1 { reserveRoomInAllColumns() }
    }

    /// Asks for a new layout of the page if the columns before this one leave no room for the notes.
    private mutating func reserveRoomInAllColumns() {
        guard let notes else { return }
        let (page, above) = (activeColumnMaxHeight, bottomsBefore)
        let end: Double
        if let needed = notes.layout.height(of: notes.rows, columns: ownColumns.count, most: page), page - needed >= notes.floor {
            guard (above.max() ?? 0) > page - needed + 0.01 else { return }
            end = page - needed
        } else {
            // The notes take the whole page but for the lines down to the one that refers to them, in level columns.
            end = (above.reduce(0, +) + notes.floor) / Double(ownColumns.count) + notes.layout.separatorHeight
        }
        let known = notes.reserves[pageIndex] ?? (0, 0)
        let conflict = (page: pageIndex, height: page - end)
        if conflict.height > known.height + 0.01, known.tries < 3 { self.notes?.conflict = conflict }
    }

    /// Puts notes below the text of the page. Text and notes never cover each other: what does not fit goes to the next page.
    mutating func closeNotes() {
        guard var own = notes, !own.rows.isEmpty, own.byPage[pageIndex] == nil else { return }
        notes = nil // Not to copy what other pages have.
        let columns = ownColumns
        if let placed = own.layout.place(
            &own.rows, columns: columns.count, starts: columns.map(columnStart), height: activeColumnMaxHeight - bottom,
            isOnlyContent: bottom == 0, width: fullPageTextWidth
        ) {
            own.byPage[pageIndex] = placed
        }
        own.floor = 0
        notes = own
    }

    /// Ends the section, with pages for what is left of its notes but none behind them.
    mutating func finishNotes() throws {
        closeNotes()
        while notes?.rows.isEmpty == false {
            repeat { try endColumn() } while completed.count % columnsPerPage != 0
            closeNotes()
        }
    }
}

// MARK: - Pages of Several Columns

extension WordFlow {
    /// Remembers the layout above a block. This and the next function keep copies off the stack of `compose`, which tables nest.
    @inline(never)
    func remember(_ starts: inout WordPageStarts, index: Int, frames: WordPendingFrames, chain: WordKeptChain?) {
        guard notes != nil, columnsPerPage > 1 else { return }
        starts.note(
            WordFlowRestart(flow: self, index: index, frames: frames, chain: chain), page: pageIndex,
            isAtTop: isAtTop && completed.count % columnsPerPage == 0
        )
    }

    /// Goes back to the start of a page whose first columns leave no room for the notes, and keeps that room free this time.
    @inline(never)
    mutating func beginPageAgain(
        from starts: inout WordPageStarts, index: inout Int, frames: inout WordPendingFrames, chain: inout WordKeptChain?
    ) -> Bool {
        guard let conflict = notes?.conflict, let start = starts.start(ofPage: conflict.page) else { return false }
        var reserves = notes?.reserves ?? [:]
        reserves[conflict.page] = (conflict.height, (reserves[conflict.page]?.tries ?? 0) + 1)
        starts = WordPageStarts()
        (frames, chain, index) = (start.frames, start.chain, start.index - 1)
        self = start.flow
        notes?.reserves = reserves
        return true
    }
}

/// The layout above a block, to begin again from there.
struct WordFlowRestart {
    let flow: WordFlow
    let index: Int
    let frames: WordPendingFrames
    let chain: WordKeptChain?
}

/// Finds the block that a page of several columns began in.
struct WordPageStarts {
    private var last: [WordFlowRestart] = []
    private var ofPage: [WordFlowRestart] = []
    private var page = -1

    init() {}

    /// Remembers the layout above a block.
    mutating func note(_ start: WordFlowRestart, page: Int, isAtTop: Bool) {
        if page != self.page {
            ofPage = isAtTop || last.isEmpty ? [start] : last
            self.page = page
        }
        last = [start]
    }

    func start(ofPage page: Int) -> WordFlowRestart? { page == self.page ? ofPage.first : last.first }
}
