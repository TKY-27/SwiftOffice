#if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
import CoreGraphics
#endif
import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - WordDocument Pagination and Dynamic Field Fixed-Point Layout

struct WordHeadingRecord: Equatable {
    let level: Int
    let title: String
    let anchor: String
    let displayPage: Int
    /// The page number in the format of the section.
    let pageLabel: String
    /// The heading has the text of the file.
    var isRead = false
}

struct WordPaginationOutput {
    let pages: [OfficePage]
    let headings: [WordHeadingRecord]
    let footnotePages: [Int: Int]
    let restartsFootnotesOnPages: Bool

    /// Whether the next layout with these results would be the same again.
    func isSettled(after other: WordPaginationOutput) -> Bool {
        pages.count == other.pages.count && headings == other.headings
            && (!restartsFootnotesOnPages || footnotePages == other.footnotePages)
    }
}

/// Where the text of a page stands between header and footer, from the top of the page.
struct WordPageBody: Equatable {
    let start: Double
    let end: Double
    var height: Double { end - start }

    /// Which of three samples stands for a page: the first of a section can differ, and the others alternate.
    static func index(ofPage page: Int) -> Int { page == 0 ? 0 : 2 - page % 2 }
}

/// How high the footnotes are in lines of a width, and the line above them.
struct WordFootnoteHeights {
    var width = 0.0
    var separator = 0.0
    var byID: [Int: Double] = [:]
}

struct WordUnusedColumnSlot {
    let startCol: Int
    let colsCount: Int
    let colWidth: Double
    let colGap: Double
    let pageStart: Double
}

struct WordBorderRect {
    let x: Double
    let y: Double
    let w: Double
    let h: Double
}

struct WordInheritedHeaderFooterState {
    var defaultHeader: [WordBlock]?
    var firstHeader: [WordBlock]?
    var evenHeader: [WordBlock]?
    var defaultFooter: [WordBlock]?
    var firstFooter: [WordBlock]?
    var evenFooter: [WordBlock]?

    mutating func update(from section: WordSection) {
        if let h = section.header { defaultHeader = h }
        if let fh = section.firstPageHeader { firstHeader = fh }
        if let eh = section.evenPageHeader { evenHeader = eh }
        if let f = section.footer { defaultFooter = f }
        if let ff = section.firstPageFooter { firstFooter = ff }
        if let ef = section.evenPageFooter { evenFooter = ef }
    }

    func selectHeader(
        for section: WordSection,
        hasDifferentEvenPages: Bool,
        isFirstInSection: Bool,
        pageNum: Int
    ) -> [WordBlock]? {
        if section.hasDifferentFirstPage && isFirstInSection {
            return section.firstPageHeader ?? firstHeader
        }
        if hasDifferentEvenPages && pageNum % 2 == 0 {
            return section.evenPageHeader ?? evenHeader ?? section.header ?? defaultHeader
        }
        return section.header ?? defaultHeader
    }

    func selectFooter(
        for section: WordSection,
        hasDifferentEvenPages: Bool,
        isFirstInSection: Bool,
        pageNum: Int
    ) -> [WordBlock]? {
        if section.hasDifferentFirstPage && isFirstInSection {
            return section.firstPageFooter ?? firstFooter
        }
        if hasDifferentEvenPages && pageNum % 2 == 0 {
            return section.evenPageFooter ?? evenHeaderOrFooter(evenFooter, section.footer, defaultFooter)
        }
        return section.footer ?? defaultFooter
    }

    private func evenHeaderOrFooter(_ a: [WordBlock]?, _ b: [WordBlock]?, _ c: [WordBlock]?) -> [WordBlock]? {
        a ?? b ?? c
    }
}

extension WordDocument: OfficeDocumentModel {
    /// Lays out the whole document: a change on one page can move the text of all later ones. Keep the result
    /// while you go through its pages.
    public func pages() throws -> OfficePages {
        var document = resolvingReferences().document
        document.resolvedStyles = resolvedStyles.completed(home: importToken)
        return try OfficePages(document.layoutPages())
    }

    /// Lays out the document, like `pages()`.
    public func pageCount() throws -> Int {
        try pages().count
    }

    /// One page by zero-based index. Every call lays out the document again; use `pages()` for several pages.
    public func page(at index: Int) throws -> OfficePage {
        try pages().page(at: index)
    }

    /// HTML comes from the text of the document; the other formats show its pages.
    public func export(_ format: OfficeExportFormat) throws -> Data {
        try format == .html ? Data(html().utf8) : pages().export(format)
    }

    /// Writes one file per page and returns their locations. Existing files are never overwritten.
    @discardableResult
    public func exportPages(_ format: OfficeExportFormat, to directory: URL) throws -> [URL] {
        try pages().exportPages(format, to: directory)
    }

    #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
    /// One page by zero-based index, with `scale` pixels per point.
    public func renderPage(at index: Int, scale: Double = 2) throws -> CGImage {
        try page(at: index).render(scale: scale)
    }

    /// One page by zero-based index, with at most `maxPixelSize` pixels on its longer side.
    public func thumbnail(at index: Int, maxPixelSize: Int = 320) throws -> CGImage {
        try page(at: index).thumbnail(maxPixelSize: maxPixelSize)
    }
    #endif

    /// Bounded fixed-point layout resolves `PAGE`, `NUMPAGES`, and multi-page `TOC` fields accurately, and footnotes that
    /// start again on every page.
    private func layoutPages() throws -> [OfficePage] {
        let allSections = sections
        let scan = Self.scanDynamicFields(in: allSections)
        var current = try paginate(sections: allSections, known: nil)
        guard scan.hasDynamic || current.restartsFootnotesOnPages else { return current.pages }
        if !scan.hasTOC && !current.restartsFootnotesOnPages {
            return try paginate(sections: allSections, known: current).pages
        }

        var previous: WordPaginationOutput?
        for _ in 2...4 {
            let next = try paginate(sections: allSections, known: current)
            let converged = next.isSettled(after: current) || previous.map(next.isSettled) ?? false
            (previous, current) = (current, next)
            if converged { break }
        }
        return current.pages
    }

    private static func scanDynamicFields(
        in sections: [WordSection]
    ) -> (hasDynamic: Bool, hasTOC: Bool) {
        var hasDynamic = false
        var hasTOC = false

        func checkBlocks(_ blocks: [WordBlock]?) {
            guard let blocks else { return }
            for block in blocks {
                switch block {
                case .pageBreak, .preserved:
                    continue
                case .paragraph(let para):
                    checkInlines(para.content)
                case .table(let tbl):
                    for row in tbl.rows {
                        for cell in row.cells { checkBlocks(cell.blocks) }
                    }
                }
            }
        }

        func checkInlines(_ inlines: [WordInline]) {
            for item in inlines {
                switch item {
                case .field(let f):
                    switch f.kind {
                    case .toc:
                        hasDynamic = true
                        hasTOC = true
                    case .page, .numPages:
                        hasDynamic = true
                    default:
                        break
                    }
                case .revision(let rev):
                    checkInlines(rev.content)
                case .shape(let s):
                    checkBlocks(s.textBlocks)
                case .preserved(let node) where node.drawing.value != nil:
                    if ["instrText", "fldSimple"].contains(where: { node.xml.firstDescendant(localName: $0) != nil }) { hasDynamic = true }
                default:
                    break
                }
            }
        }

        for sec in sections {
            checkBlocks(sec.blocks)
            checkBlocks(sec.header)
            checkBlocks(sec.footer)
            checkBlocks(sec.firstPageHeader)
            checkBlocks(sec.firstPageFooter)
            checkBlocks(sec.evenPageHeader)
            checkBlocks(sec.evenPageFooter)
            if hasDynamic && hasTOC { break }
        }
        return (hasDynamic, hasTOC)
    }

    private func paginate(
        sections allSections: [WordSection],
        known: WordPaginationOutput?
    ) throws -> WordPaginationOutput {
        let footnotesByID = Dictionary(footnotes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var state = WordPaginationLoopState(
            footnotesByID: footnotesByID,
            knownTotalPages: known?.pages.count,
            knownHeadings: known?.headings ?? [],
            noteNumbers: WordNoteNumbers(
                sections: allSections, settings: resolvedStyles.layout, pages: known?.footnotePages ?? [:]
            )
        )
        for (secIdx, var section) in allSections.enumerated() {
            let gutter = max(0, section.pageSetup.margins.gutter)
            section.pageSetup.margins.gutter = 0
            if resolvedStyles.layout.hasGutterAtTop {
                section.pageSetup.margins.top += gutter
            } else {
                section.pageSetup.margins.left += gutter
            }
            try paginateSection(
                section,
                secIdx: secIdx,
                next: allSections.dropFirst(secIdx + 1).first,
                state: &state
            )
        }
        return WordPaginationOutput(
            pages: state.builtPages, headings: state.collectedHeadings, footnotePages: state.footnotePages,
            restartsFootnotesOnPages: state.noteNumbers.restartsOnPages
        )
    }
}

struct WordPaginationLoopState {
    let footnotesByID: [Int: WordNote]
    let knownTotalPages: Int?
    let knownHeadings: [WordHeadingRecord]
    let noteNumbers: WordNoteNumbers
    var builtPages: [OfficePage] = []
    var collectedHeadings: [WordHeadingRecord] = []
    var footnotePages: [Int: Int] = [:]
    var footnoteHeights = WordFootnoteHeights()
    var remainingBudget = SecurityLimits.standard.maxXMLNodeCount
    var displayPage = 1
    var headingCounter = 1
    var inherited = WordInheritedHeaderFooterState()
    var previousPageEndY: Double?
    var previousPageBodyEnd: Double = 0
    var previousPageHasFootnotes = false
    /// What text goes around on the last page, from its corner.
    var previousAreas: [WordWrapArea] = []
    /// Space after the last paragraph of the section before.
    var previousSpacing = 0.0
    var previousPageSetup: WordPageSetup?
    var previousUnusedColSlot: WordUnusedColumnSlot?
    /// List counts carried from section to section.
    var counters = WordListCounters()
}

extension WordSection {
    /// A page number in the format of `w:pgNumType`.
    func pageLabel(_ number: Int) -> String {
        let format = preservedSectPr?.firstChild(localName: "pgNumType")?.attribute(localName: "fmt") ?? "decimal"
        return format == "decimal" ? String(number) : WordNumberingFormatter.formatNumber(number, format: format)
    }

    /// Line distance of the document grid. Without a `w:type` the grid only guides drawing.
    var linePitch: Double? {
        guard let grid = preservedSectPr?.firstChild(localName: "docGrid"),
              ["lines", "linesAndChars", "snapToChars"].contains(grid.attribute(localName: "type") ?? ""),
              let pitch = grid.points("linePitch"), pitch >= 1 else { return nil }
        return pitch
    }
}

// MARK: - Section Pagination and Page Emission

extension WordDocument {
    private struct SectionPageGeometry {
        let colsCount: Int
        let colWidth: Double
        let colGap: Double
        let bodies: [WordPageBody]
    }

    func composeMarginColumn(
        _ blocks: [WordBlock]?,
        section: WordSection,
        pageNum: Int,
        knownTotalPages: Int?,
        knownHeadings: [WordHeadingRecord]
    ) throws -> WordColumn {
        guard let blocks, !blocks.isEmpty else { return WordColumn() }
        let setup = section.pageSetup
        var flow = WordFlow(
            width: setup.textWidth,
            fullPageTextWidth: setup.textWidth,
            height: max(36, setup.height * 0.45),
            resolvedStyles: resolvedStyles,
            numberingMap: numberingMap,
            fieldContext: WordFieldRenderContext(
                displayPage: pageNum,
                totalPages: knownTotalPages,
                headings: knownHeadings.map { ($0.level, $0.title, $0.displayPage) }
            ),
            linePitch: section.linePitch,
            isMargin: true,
            pageSetup: setup,
            marginTop: setup.margins.header
        )
        try flow.compose(blocks)
        var column = flow.completed.first ?? flow.current
        if flow.completed.isEmpty { column.height += flow.spacing }
        column.wrapAreas = (flow.wrapAreas[0] ?? []) + (flow.wrapAreas[WordFlow.bodyOnly] ?? [])
        return column
    }

    /// The text areas of a section's first page, the one after it and the next, which has the same side as the first,
    /// and what headers and footers keep free on them; see `WordFlow.marginAreas`.
    private func pageBodies(
        of section: WordSection,
        state: WordPaginationLoopState
    ) throws -> (bodies: [WordPageBody], areas: [[WordWrapArea]]) {
        let setup = section.pageSetup
        let m = setup.margins
        guard [setup.width, setup.height, m.left, m.right, m.top, m.bottom, m.header, m.footer]
            .allSatisfy({ $0.isFinite && $0 >= 0 }),
              setup.textWidth >= 1,
              setup.height > m.top + m.bottom else {
            throw OfficeError.invalidPageSize
        }

        let samples = try (0..<3).map { offset -> (header: WordColumn, footer: WordColumn) in
            let page = state.displayPage + offset
            func column(_ blocks: [WordBlock]?) throws -> WordColumn {
                try composeMarginColumn(
                    blocks, section: section, pageNum: page, knownTotalPages: state.knownTotalPages, knownHeadings: state.knownHeadings
                )
            }
            return (
                try column(state.inherited.selectHeader(
                    for: section, hasDifferentEvenPages: hasDifferentEvenPages, isFirstInSection: offset == 0, pageNum: page
                )),
                try column(state.inherited.selectFooter(
                    for: section, hasDifferentEvenPages: hasDifferentEvenPages, isFirstInSection: offset == 0, pageNum: page
                ))
            )
        }
        var areas = samples.map { header, footer in
            header.wrapAreas.map { $0.moved(x: 0, y: m.header) }
                + footer.wrapAreas.map { $0.moved(x: 0, y: setup.height - m.footer - footer.height) }
        }
        if areas.allSatisfy(\.isEmpty) { areas = [] }
        // A negative margin holds even where the header or footer needs more room.
        let written = section.preservedSectPr?.firstChild(localName: "pgMar")
        let (isTopFixed, isBottomFixed) = ((written?.points("top") ?? 0) < 0, (written?.points("bottom") ?? 0) < 0)
        // Text area that a page keeps however tall its header and footer are.
        let room = min(36, setup.height - m.top - m.bottom)
        let bodies = samples.map { header, footer in
            let start = header.height > 0 && !isTopFixed ? max(m.top, m.header + header.height) : m.top
            let end = setup.height - (footer.height > 0 && !isBottomFixed ? max(m.bottom, m.footer + footer.height) : m.bottom)
            guard end - start < room else { return WordPageBody(start: start, end: end) }
            // Header and footer leave no page: keep a strip of text above the bottom margin, over what does not fit.
            let last = min(max(end, start + room), setup.height - m.bottom)
            return WordPageBody(start: last - room, end: last)
        }
        return (bodies, areas)
    }

    /// The blocks of a section with its contents table and, at the end of the document, the endnotes.
    private func blocks(of section: WordSection, isLast: Bool, width: Double, state: WordPaginationLoopState) -> [WordBlock] {
        var blocks = expandTOCBlocks(in: section.blocks, headings: state.knownHeadings, textWidth: width)
        // An empty paragraph that only carries the section break takes no line, as LibreOffice found in documents of Word.
        if !isLast, blocks.count > 1, let source = section.source.value, source.breakParagraph == nil,
           case .paragraph(let carrier) = blocks.last, carrier.content.isEmpty, carrier.list == nil {
            blocks.removeLast()
        }
        if isLast && !state.noteNumbers.endnoteOrder.isEmpty {
            blocks += buildEndnoteBlocks(state.noteNumbers, width: width)
        }
        return blocks
    }

    func paginateSection(
        _ section: WordSection,
        secIdx: Int,
        next: WordSection?,
        state: inout WordPaginationLoopState
    ) throws {
        let setup = section.pageSetup
        state.inherited.update(from: section)
        var (bodies, marginAreas) = try pageBodies(of: section, state: state)

        let colsCount = max(1, min(12, section.columnCount))
        let colGap = colsCount > 1 ? max(0, section.columnSpacing) : 0
        let colWidth = max(18, (setup.textWidth - colGap * Double(colsCount - 1)) / Double(colsCount))

        let sectionBlocks = blocks(of: section, isLast: next == nil, width: colWidth, state: state)
        let remainingOnPrevPage = state.previousPageEndY.map { state.previousPageBodyEnd - $0 } ?? 0
        // Margins and columns can change on a page, but not its size.
        let canContinue = secIdx > 0
            && section.breakType == .continuous
            && state.previousPageSetup?.width == setup.width
            && state.previousPageSetup?.height == setup.height
            && !state.builtPages.isEmpty
            && remainingOnPrevPage >= 8
        let canFillCol = secIdx > 0
            && section.breakType == .nextColumn
            && section.pageNumberStart == nil
            && state.previousPageSetup == setup
            && !state.builtPages.isEmpty
            && state.previousUnusedColSlot?.colsCount == colsCount

        if canContinue, !state.previousAreas.isEmpty {
            // Text goes around the objects of the section above on the page that both share.
            if marginAreas.isEmpty { marginAreas = [[], [], []] }
            marginAreas[0] += state.previousAreas.map { $0.moved(x: -setup.margins.left, y: 0) }
        }
        Self.numberFirstPage(of: section, isFirst: secIdx == 0, startsPage: !canContinue && !canFillCol, state: &state)

        let activeStartPage = (canContinue || canFillCol) ? max(1, state.displayPage - 1) : state.displayPage
        let (footnotesByID, noteNumbers) = (state.footnotesByID, state.noteNumbers)
        let fieldCtx = WordFieldRenderContext(
            displayPage: activeStartPage,
            totalPages: state.knownTotalPages,
            headings: state.knownHeadings.map { ($0.level, $0.title, $0.displayPage) },
            columnsPerPage: colsCount
        )
        let counters = state.counters
        let spacingAbove = state.previousSpacing
        try measureFootnotes(in: section, state: &state)
        let footnoteHeights = state.footnoteHeights
        let makeFlow = { (leadingHeights: [Double], isBelowText: Bool) in
            var flow = WordFlow(
                width: colWidth,
                fullPageTextWidth: setup.textWidth,
                height: bodies.map(\.height).min() ?? 0,
                leadingPageHeights: leadingHeights,
                resolvedStyles: resolvedStyles,
                numberingMap: numberingMap,
                footnotesByID: footnotesByID,
                footnoteHeights: footnoteHeights,
                noteNumbers: noteNumbers,
                defaultCellTextDirection: section.textDirection,
                fieldContext: fieldCtx,
                linePitch: section.linePitch,
                pageSetup: setup,
                bodies: bodies,
                marginAreas: marginAreas,
                counters: counters
            )
            if isBelowText { flow.spacingAbove = spacingAbove }
            return flow
        }
        let isBalanced = colsCount > 1 && next?.breakType == .continuous
            && section.preservedSectPr?.firstChild(localName: "noColumnBalance") == nil
        func layOut(from leadingHeights: [Double], isBelowText: Bool) throws -> WordFlow {
            let flow = try Self.layOut(sectionBlocks) { makeFlow(leadingHeights, isBelowText) }
            guard isBalanced else { return flow }
            return try Self.balanced(flow, columns: colsCount) { heights in
                try Self.layOut(sectionBlocks) { makeFlow(heights, isBelowText) }
            }
        }
        var flow = try layOut(from: canContinue ? [remainingOnPrevPage] : [], isBelowText: canContinue)
        if canContinue {
            let leading = Array((flow.completed + [flow.current]).prefix(colsCount))
            let maxLeadingH = leading.map(\.height).max() ?? 0
            if maxLeadingH > remainingOnPrevPage || (state.previousPageHasFootnotes && leading.contains { !$0.footnoteIDs.isEmpty }) {
                flow = try layOut(from: [], isBelowText: false)
            }
        }
        state.counters = flow.counters
        state.previousSpacing = flow.spacing
        let isOnSharedPage = canContinue && flow.completed.count < colsCount
        state.previousAreas = (isOnSharedPage ? state.previousAreas : []) + flow.areasOnLastPage(leftMargin: setup.margins.left)

        try emitSectionPages(
            section: section,
            flow: flow,
            geometry: SectionPageGeometry(
                colsCount: colsCount,
                colWidth: colWidth,
                colGap: colGap,
                bodies: bodies
            ),
            canContinue: canContinue,
            canFillCol: canFillCol,
            state: &state
        )
    }

    private static func numberFirstPage(
        of section: WordSection, isFirst: Bool, startsPage: Bool, state: inout WordPaginationLoopState
    ) {
        if let start = section.pageNumberStart {
            // A file may ask for any number, and the pages after it count on. On a page that has begun, the next one does.
            state.displayPage = min(max(start, 0), Int(Int32.max)) + (startsPage ? 0 : 1)
        } else if startsPage, !isFirst {
            if section.breakType == .evenPage && state.displayPage % 2 != 0 {
                state.displayPage += 1
            } else if section.breakType == .oddPage && state.displayPage % 2 == 0 {
                state.displayPage += 1
            }
        }
    }

    /// Before a section that goes on below, the columns of the last page are about equally high: as low as they can be
    /// without needing another one.
    private static func balanced(
        _ flow: WordFlow, columns: Int, layOut: ([Double]) throws -> WordFlow
    ) throws -> WordFlow {
        let lastPage = flow.completed.count / columns
        let heights = (0..<lastPage).map(flow.height(ofPage:))
        let content = (flow.completed.dropFirst(lastPage * columns) + [flow.current]).map(\.height)
        // Lines do not divide evenly, so a few more points than the average are needed.
        let average = content.reduce(0, +) / Double(columns)
        for height in stride(from: average, to: content.max() ?? 0, by: 6).prefix(12) {
            let attempt = try layOut(heights + [height])
            if attempt.completed.count < (lastPage + 1) * columns { return attempt }
        }
        return flow
    }

    private static func layOut(_ blocks: [WordBlock], in makeFlow: () -> WordFlow) throws -> WordFlow {
        var flow = makeFlow()
        try flow.compose(blocks)
        // Text above an object that reaches up to it is laid out again, which can move the object.
        for _ in 0..<4 where !flow.earlierAreas.isEmpty {
            let previous = flow
            flow = makeFlow()
            (flow.wrapAreas, flow.pushedAnchors) = (previous.earlierAreas, previous.pushedAnchors)
            try flow.compose(blocks)
            // An object that pushes its own paragraph to the next column goes there with it.
            let pushed = previous.raisedAnchors.filter { flow.anchorColumns[$0, default: 0] > previous.anchorColumns[$0, default: 0] }
            if !pushed.isEmpty {
                flow = makeFlow()
                flow.pushedAnchors = previous.pushedAnchors.union(pushed)
                try flow.compose(blocks)
            } else if flow.earlierAreas == previous.earlierAreas {
                break
            }
        }
        return flow
    }

    private func emitSectionPages(
        section: WordSection,
        flow: WordFlow,
        geometry: SectionPageGeometry,
        canContinue: Bool,
        canFillCol: Bool,
        state: inout WordPaginationLoopState
    ) throws {
        let setup = section.pageSetup
        let m = setup.margins
        let allColumns = flow.completed + [flow.current]
        var colCursor = 0
        let activeStartDisplayPage = (canContinue || canFillCol) ? max(1, state.displayPage - 1) : state.displayPage
        let mergedFirstPage = try mergeLeadingColumnsIfPossible(
            allColumns: allColumns,
            colCursor: &colCursor,
            colsCount: geometry.colsCount,
            colWidth: geometry.colWidth,
            colGap: geometry.colGap,
            section: section,
            displayPage: activeStartDisplayPage,
            canContinue: canContinue,
            canFillCol: canFillCol,
            state: &state
        )

        recordSectionHeadings(
            flow.recordedHeadings,
            colsCount: geometry.colsCount,
            mergedFirstPage: mergedFirstPage,
            activeStartDisplayPage: mergedFirstPage ? activeStartDisplayPage : state.displayPage,
            pageLabel: section.pageLabel,
            state: &state
        )

        var pageBorderElements: [PageElement] = []
        if let pgBorders = section.pageBorders {
            let bdrX = max(12, m.left * 0.5)
            let bdrY = max(12, m.top * 0.5)
            let bdrW = max(1, setup.width - bdrX - max(12, m.right * 0.5))
            let bdrH = max(1, setup.height - bdrY - max(12, m.bottom * 0.5))
            WordFlow.appendBorderShapesStatic(
                pgBorders,
                rect: WordBorderRect(x: bdrX, y: bdrY, w: bdrW, h: bdrH),
                into: &pageBorderElements
            )
        }

        var pageInSection = mergedFirstPage ? 1 : 0
        while colCursor < allColumns.count {
            let isFirst = pageInSection == 0
            let curPageNum = state.displayPage
            let endIdx = min(colCursor + geometry.colsCount, allColumns.count)
            let pageCols = Array(allColumns[colCursor..<endIdx])
            colCursor += geometry.colsCount
            pageInSection += 1
            state.displayPage += 1

            try emitSingleSectionPage(
                section: section,
                pageCols: pageCols,
                isFirst: isFirst,
                body: geometry.bodies[WordPageBody.index(ofPage: pageInSection - 1)],
                curPageNum: curPageNum,
                geometry: geometry,
                pageBorderElements: pageBorderElements,
                state: &state
            )
        }
        if !mergedFirstPage && allColumns.isEmpty {
            state.previousPageSetup = setup
        }
    }

    private func emitSingleSectionPage(
        section: WordSection,
        pageCols: [WordColumn],
        isFirst: Bool,
        body: WordPageBody,
        curPageNum: Int,
        geometry: SectionPageGeometry,
        pageBorderElements: [PageElement],
        state: inout WordPaginationLoopState
    ) throws {
        guard state.builtPages.count < SecurityLimits.standard.maxSlideCount else {
            throw OfficeError.sceneTooComplex
        }
        let setup = section.pageSetup
        let m = setup.margins
        let size = OfficeSize.pt(width: setup.width, height: setup.height)

        let topCol = try composeMarginColumn(
            state.inherited.selectHeader(
                for: section, hasDifferentEvenPages: hasDifferentEvenPages, isFirstInSection: isFirst, pageNum: curPageNum
            ),
            section: section, pageNum: curPageNum,
            knownTotalPages: state.knownTotalPages, knownHeadings: state.knownHeadings
        ).resolvingDynamicPageNumbers(page: section.pageLabel(curPageNum), totalPages: state.knownTotalPages)
        let botCol = try composeMarginColumn(
            state.inherited.selectFooter(
                for: section, hasDifferentEvenPages: hasDifferentEvenPages, isFirstInSection: isFirst, pageNum: curPageNum
            ),
            section: section, pageNum: curPageNum,
            knownTotalPages: state.knownTotalPages, knownHeadings: state.knownHeadings
        ).resolvingDynamicPageNumbers(page: section.pageLabel(curPageNum), totalPages: state.knownTotalPages)

        let pageStart = body.start
        // shortcut: objects that count from the page move along with the text; matters once such a page has some.
        let left = resolvedStyles.layout.mirrorsMargins && curPageNum % 2 == 0 ? m.right : m.left
        let footerY = setup.height - m.footer - botCol.height
        let headerElements = topCol.placed(x: left, y: m.header)
        let footerElements = botCol.placed(x: left, y: footerY)

        var bodyBackground = topCol.placedBackground(x: left, y: m.header)
            + botCol.placedBackground(x: left, y: footerY) + pageBorderElements
        var bodyForeground: [PageElement] = []
        var referencedFootnotes: [Int] = []
        var maxColBottom = pageStart
        // `w:vAlign`: the text stands in the middle or at the bottom of the page.
        let textHeight = pageCols.map(\.height).max() ?? 0
        let textTop = switch section.preservedSectPr?.firstChild(localName: "vAlign")?.attribute(localName: "val") {
        case "center": pageStart + max(0, body.height - textHeight) / 2
        case "bottom": pageStart + max(0, body.height - textHeight)
        default: pageStart
        }

        for (cIdx, col) in pageCols.enumerated() {
            let colX = left + Double(cIdx) * (geometry.colWidth + geometry.colGap)
            let reevaluated = col.resolvingDynamicPageNumbers(
                page: section.pageLabel(curPageNum),
                totalPages: state.knownTotalPages
            )
            bodyBackground += reevaluated.placedBackground(x: colX, y: textTop)
            bodyForeground += reevaluated.placed(x: colX, y: textTop)
            maxColBottom = max(maxColBottom, textTop + reevaluated.height)
            for fnID in reevaluated.footnoteIDs where !referencedFootnotes.contains(fnID) {
                referencedFootnotes.append(fnID)
                state.footnotePages[fnID] = state.footnotePages[fnID] ?? state.builtPages.count
            }
        }

        var footnoteElements: [PageElement] = []
        var bodyEnd = body.end
        if !referencedFootnotes.isEmpty {
            let fnCol = try composeFootnotes(
                ids: referencedFootnotes,
                footnotesByID: state.footnotesByID,
                numbers: state.noteNumbers,
                section: section,
                maxHeight: max(36, (body.end - pageStart) * 0.45),
                displayPage: curPageNum,
                totalPages: state.knownTotalPages
            )
            if fnCol.height > 0 {
                let fnY = max(pageStart, body.end - fnCol.height)
                footnoteElements = fnCol.translated(x: left, y: fnY)
                bodyEnd = fnY
            }
        }

        let combined = bodyBackground + headerElements + bodyForeground + footnoteElements + footerElements
        state.remainingBudget -= combined.count
        guard state.remainingBudget >= 0 else { throw OfficeError.sceneTooComplex }
        state.builtPages.append(OfficePage(size: size, elements: combined, theme: resolvedStyles.theme))

        state.previousPageEndY = maxColBottom
        state.previousPageBodyEnd = bodyEnd
        state.previousPageHasFootnotes = !referencedFootnotes.isEmpty
        state.previousPageSetup = setup
        if pageCols.count < geometry.colsCount {
            state.previousUnusedColSlot = WordUnusedColumnSlot(
                startCol: pageCols.count,
                colsCount: geometry.colsCount,
                colWidth: geometry.colWidth,
                colGap: geometry.colGap,
                pageStart: pageStart
            )
        } else {
            state.previousUnusedColSlot = nil
        }
    }
}

// MARK: - Section Continuation, TOC Expansion and Footnote/Endnote Composition

extension WordDocument {
    func mergeLeadingColumnsIfPossible(
        allColumns: [WordColumn],
        colCursor: inout Int,
        colsCount: Int,
        colWidth: Double,
        colGap: Double,
        section: WordSection,
        displayPage: Int,
        canContinue: Bool,
        canFillCol: Bool,
        state: inout WordPaginationLoopState
    ) throws -> Bool {
        let leftMargin = section.pageSetup.margins.left
        let pageLabel = section.pageLabel(displayPage)
        if canFillCol, let slot = state.previousUnusedColSlot {
            var lastPage = state.builtPages.removeLast()
            var nextSlot = slot.startCol
            while nextSlot < colsCount && colCursor < allColumns.count {
                let col = allColumns[colCursor].resolvingDynamicPageNumbers(
                    page: pageLabel,
                    totalPages: state.knownTotalPages
                )
                let colX = leftMargin + Double(nextSlot) * (slot.colWidth + slot.colGap)
                let appended = col.placedBackground(x: colX, y: slot.pageStart) + col.placed(x: colX, y: slot.pageStart)
                state.remainingBudget -= appended.count
                guard state.remainingBudget >= 0 else { throw OfficeError.sceneTooComplex }
                lastPage.elements += appended
                colCursor += 1
                nextSlot += 1
            }
            state.builtPages.append(lastPage)
            state.previousUnusedColSlot = nextSlot < colsCount ? WordUnusedColumnSlot(
                startCol: nextSlot, colsCount: colsCount,
                colWidth: slot.colWidth, colGap: slot.colGap, pageStart: slot.pageStart
            ) : nil
            return true
        }
        if canContinue, let prevY = state.previousPageEndY {
            let startY = prevY
            let remainingH = state.previousPageBodyEnd - startY
            let firstPageCols = Array(allColumns.prefix(colsCount))
            let maxFirstH = firstPageCols.map(\.height).max() ?? 0
            let notes = firstPageCols.flatMap(\.footnoteIDs).reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }
            if maxFirstH <= remainingH && (notes.isEmpty || !state.previousPageHasFootnotes) {
                var lastPage = state.builtPages.removeLast()
                var maxPlacedBottom = startY
                for (cIdx, col) in firstPageCols.enumerated() {
                    let colX = leftMargin + Double(cIdx) * (colWidth + colGap)
                    let resolved = col.resolvingDynamicPageNumbers(
                        page: pageLabel,
                        totalPages: state.knownTotalPages
                    )
                    let appended = resolved.placedBackground(x: colX, y: startY) + resolved.placed(x: colX, y: startY)
                    state.remainingBudget -= appended.count
                    guard state.remainingBudget >= 0 else { throw OfficeError.sceneTooComplex }
                    lastPage.elements += appended
                    maxPlacedBottom = max(maxPlacedBottom, startY + resolved.height)
                }
                if !notes.isEmpty {
                    let column = try composeFootnotes(
                        ids: notes, footnotesByID: state.footnotesByID, numbers: state.noteNumbers, section: section,
                        maxHeight: max(36, state.previousPageBodyEnd * 0.45), displayPage: displayPage, totalPages: state.knownTotalPages
                    )
                    state.previousPageBodyEnd = max(maxPlacedBottom, state.previousPageBodyEnd - column.height)
                    state.previousPageHasFootnotes = true
                    lastPage.elements += column.translated(x: leftMargin, y: state.previousPageBodyEnd)
                    for id in notes { state.footnotePages[id] = state.footnotePages[id] ?? state.builtPages.count }
                }
                state.builtPages.append(lastPage)
                colCursor += firstPageCols.count
                state.previousPageEndY = maxPlacedBottom
                state.previousUnusedColSlot = firstPageCols.count < colsCount ? WordUnusedColumnSlot(
                    startCol: firstPageCols.count, colsCount: colsCount,
                    colWidth: colWidth, colGap: colGap, pageStart: startY
                ) : nil
                return true
            }
        }
        return false
    }

    func recordSectionHeadings(
        _ headings: [WordRecordedHeading],
        colsCount: Int,
        mergedFirstPage: Bool,
        activeStartDisplayPage: Int,
        pageLabel: (Int) -> String,
        state: inout WordPaginationLoopState
    ) {
        for h in headings {
            let pageOffset: Int
            if mergedFirstPage {
                pageOffset = h.columnIndex < colsCount ? 0 : ((h.columnIndex - colsCount) / colsCount) + 1
            } else {
                pageOffset = h.columnIndex / colsCount
            }
            let anchor = (h.bookmark?.isEmpty == false) ? (h.bookmark ?? "") : "_Toc\(state.headingCounter)"
            state.headingCounter += 1
            state.collectedHeadings.append(WordHeadingRecord(
                level: h.level,
                title: h.title,
                anchor: anchor,
                displayPage: activeStartDisplayPage + pageOffset,
                pageLabel: pageLabel(activeStartDisplayPage + pageOffset),
                isRead: h.isRead
            ))
        }
    }

    func buildEndnoteBlocks(_ numbers: WordNoteNumbers, width: Double) -> [WordBlock] {
        var result: [WordBlock] = []
        let isRead = endnotes.contains { $0.origin.value != nil }
        var sepPara = WordParagraph(
            content: [],
            spacingBefore: isRead ? nil : 14,
            spacingAfter: isRead ? 0 : 6,
            borders: WordBorders(top: WordBorder(style: .single, width: 0.5, color: "666666"))
        )
        sepPara.indentRight = max(0, width * 0.65)
        result.append(.paragraph(sepPara))
        let notesByID = Dictionary(endnotes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for note in numbers.endnoteOrder.compactMap({ notesByID[$0] }) {
            for (bIdx, blk) in note.blocks.enumerated() {
                if bIdx == 0, case .paragraph(var firstPara) = blk {
                    let label = numbers.endnotes[note.id].map { $0.value == nil ? "" : $0.label } ?? String(note.id)
                    if note.origin.value != nil {
                        // The file says how its notes look.
                        firstPara.content.insert(noteMark(label, before: firstPara), at: 0)
                    } else {
                        let format = WordRunFormat(fontSize: 9, verticalPosition: .superscript)
                        firstPara.content.insert(.text(WordRun(label.isEmpty ? "" : label + " ", format: format)), at: 0)
                        firstPara.spacingAfter = 3
                    }
                    result.append(.paragraph(firstPara))
                } else {
                    result.append(blk)
                }
            }
        }
        return result
    }

    /// The number at the start of a note. Files usually have the space behind it.
    private func noteMark(_ label: String, before paragraph: WordParagraph) -> WordInline {
        let hasSpace = label.isEmpty || paragraph.plainText.first?.isWhitespace == true
        return .text(WordRun(hasSpace ? label : label + " ", format: WordRunFormat(verticalPosition: .superscript)))
    }

    /// The line above the notes stands in a paragraph of its own.
    var footnoteSeparatorHeight: Double {
        let normal = WordTextCascade(sheet: resolvedStyles, table: [], paragraph: WordParagraph())
        return OfficeTextFont.lineHeight(of: normal.appearance().style)
    }

    private func measureFootnotes(in section: WordSection, state: inout WordPaginationLoopState) throws {
        let width = section.pageSetup.textWidth
        guard !state.footnotesByID.isEmpty, state.footnoteHeights.width != width else { return }
        let separator = footnoteSeparatorHeight
        let heights = try state.footnotesByID.mapValues { note in
            try composeFootnotes(
                ids: [note.id], footnotesByID: state.footnotesByID, numbers: state.noteNumbers, section: section,
                maxHeight: .greatestFiniteMagnitude, displayPage: state.displayPage, totalPages: state.knownTotalPages
            ).height - separator
        }
        state.footnoteHeights = WordFootnoteHeights(width: width, separator: separator, byID: heights)
    }

    func composeFootnotes(
        ids: [Int],
        footnotesByID: [Int: WordNote],
        numbers: WordNoteNumbers,
        section: WordSection,
        maxHeight: Double,
        displayPage: Int,
        totalPages: Int?
    ) throws -> WordColumn {
        let width = section.pageSetup.textWidth
        let matched = ids.compactMap { footnotesByID[$0] }
        guard !matched.isEmpty else { return WordColumn() }

        var blocks: [WordBlock] = []
        for note in matched {
            for (idx, blk) in note.blocks.enumerated() {
                if idx == 0, case .paragraph(var p) = blk {
                    let label = numbers.footnotes[note.id].map { $0.value == nil ? "" : $0.label } ?? String(note.id)
                    if note.origin.value != nil {
                        // The file says how its notes look.
                        p.content.insert(noteMark(label, before: p), at: 0)
                        blocks.append(.paragraph(p))
                        continue
                    }
                    let prefix = WordRun(
                        label.isEmpty ? "" : label + " ", format: WordRunFormat(fontSize: 8.5, verticalPosition: .superscript)
                    )
                    var adjusted: [WordInline] = [.text(prefix)]
                    for item in p.content {
                        if case .text(var r) = item {
                            if r.format.fontSize == nil { r.format.fontSize = 9 }
                            adjusted.append(.text(r))
                        } else {
                            adjusted.append(item)
                        }
                    }
                    p.content = adjusted
                    p.spacingBefore = 1
                    p.spacingAfter = 2
                    blocks.append(.paragraph(p))
                } else {
                    blocks.append(blk)
                }
            }
        }

        var flow = WordFlow(
            width: width,
            fullPageTextWidth: width,
            height: max(maxHeight, 1_000),
            resolvedStyles: resolvedStyles,
            numberingMap: numberingMap,
            fieldContext: WordFieldRenderContext(displayPage: displayPage, totalPages: totalPages, headings: []),
            linePitch: section.linePitch
        )
        let separator = footnoteSeparatorHeight
        let sepFrame = OfficeFrame.pt(x: 0, y: separator / 2, width: min(144, width * 0.35), height: 0.6)
        flow.current.elements.append(.shape(AutoShape(
            .rectangle, frame: sepFrame, fill: .solid(.rgb(100, 100, 100)), stroke: nil
        )))
        flow.current.height = separator
        try flow.compose(blocks)
        var combined = flow.current
        if combined.height > maxHeight {
            combined.height = maxHeight
        }
        return combined
    }
}

// MARK: - Column and Dynamic Token Primitives

struct WordFieldRenderContext {
    var displayPage: Int = 1
    var totalPages: Int?
    var headings: [(level: Int, title: String, page: Int)] = []
    var columnsPerPage: Int = 1
}

/// Stand for page numbers until those are known. They are as wide as a digit, because lines are broken with them.
/// Search for them with `.literal`: other searches ignore the characters that mark them.
let wordDynamicPageToken = "0\u{FFF9}"
let wordDynamicNumPagesToken = "0\u{FFFB}"

struct WordColumn {
    var backgroundElements: [PageElement] = []
    var elements: [PageElement] = []
    /// Objects placed at a height of the page: `x` counts from the column, `y` from the top of the page.
    var pageElements: [PageElement] = []
    var pageBackgroundElements: [PageElement] = []
    var footnoteIDs: [Int] = []
    var height = 0.0
    /// The part of a line below its text that line spacing adds.
    var leading = 0.0
    /// What the objects of a header or footer keep free, from its top.
    var wrapAreas: [WordWrapArea] = []

    /// Everything behind the text, for a column whose text starts at `x`, `y`.
    func placedBackground(x: Double, y: Double) -> [PageElement] {
        Self.translate(pageBackgroundElements, x: x, y: 0) + backgroundTranslated(x: x, y: y)
    }

    /// The text and everything in front of it.
    func placed(x: Double, y: Double) -> [PageElement] {
        translated(x: x, y: y) + Self.translate(pageElements, x: x, y: 0)
    }

    func translated(x: Double, y: Double) -> [PageElement] {
        Self.translate(elements, x: x, y: y)
    }

    func backgroundTranslated(x: Double, y: Double) -> [PageElement] {
        Self.translate(backgroundElements, x: x, y: y)
    }

    private static func translate(_ list: [PageElement], x: Double, y: Double) -> [PageElement] {
        list.map { element in
            guard var frame = element.frame else { return element }
            var result = element
            frame.x += .pt(x)
            frame.y += .pt(y)
            result.frame = frame
            return result
        }
    }

    func resolvingDynamicPageNumbers(page: String, totalPages: Int?) -> WordColumn {
        let totalStr = totalPages.map(String.init) ?? page
        func resolve(_ body: inout TextBody) {
            for pIdx in body.paragraphs.indices {
                for rIdx in body.paragraphs[pIdx].runs.indices {
                    let raw = body.paragraphs[pIdx].runs[rIdx].plainText
                    if raw.unicodeScalars.contains(where: { $0 == "\u{FFF9}" || $0 == "\u{FFFB}" }) {
                        let replaced = raw
                            .replacingOccurrences(of: wordDynamicPageToken, with: page, options: .literal)
                            .replacingOccurrences(of: wordDynamicNumPagesToken, with: totalStr, options: .literal)
                        body.paragraphs[pIdx].runs[rIdx].content = .text(replaced)
                    }
                }
            }
        }
        func resolved(_ element: PageElement) -> PageElement {
            switch element {
            case .textBox(var box):
                resolve(&box.text)
                return .textBox(box)
            case .shape(var shape):
                guard var text = shape.text else { return element }
                resolve(&text)
                shape.text = text
                return .shape(shape)
            case .group(var group):
                group.elements = group.elements.map(resolved)
                return .group(group)
            default: return element
            }
        }
        var copy = self
        copy.elements = elements.map(resolved)
        copy.pageElements = pageElements.map(resolved)
        copy.backgroundElements = backgroundElements.map(resolved)
        copy.pageBackgroundElements = pageBackgroundElements.map(resolved)
        return copy
    }
}

struct WordRecordedHeading {
    let level: Int
    let title: String
    let bookmark: String?
    let columnIndex: Int
    var isRead = false
}
