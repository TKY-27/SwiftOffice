import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - WordDocument Pagination & Dynamic Field Fixed-Point Layout

struct WordHeadingRecord: Equatable {
    let level: Int
    let title: String
    let anchor: String
    let displayPage: Int
}

struct WordPaginationOutput {
    let pages: [OfficePage]
    let headings: [WordHeadingRecord]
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
        evenAndOddHeaders: Bool,
        isFirstInSection: Bool,
        pageNum: Int
    ) -> [WordBlock]? {
        if section.differentFirstPage && isFirstInSection {
            return section.firstPageHeader ?? firstHeader
        }
        if evenAndOddHeaders && pageNum % 2 == 0 {
            return section.evenPageHeader ?? evenHeader ?? section.header ?? defaultHeader
        }
        return section.header ?? defaultHeader
    }

    func selectFooter(
        for section: WordSection,
        evenAndOddHeaders: Bool,
        isFirstInSection: Bool,
        pageNum: Int
    ) -> [WordBlock]? {
        if section.differentFirstPage && isFirstInSection {
            return section.firstPageFooter ?? firstFooter
        }
        if evenAndOddHeaders && pageNum % 2 == 0 {
            return section.evenPageFooter ?? evenHeaderOrFooter(evenFooter, section.footer, defaultFooter)
        }
        return section.footer ?? defaultFooter
    }

    private func evenHeaderOrFooter(_ a: [WordBlock]?, _ b: [WordBlock]?, _ c: [WordBlock]?) -> [WordBlock]? {
        a ?? b ?? c
    }
}

extension WordDocument: PaginatedDocument {
    /// Paginates the document across all sections, headers/footers, columns, notes, and dynamic fields.
    /// Bounded fixed-point layout resolves `PAGE`, `NUMPAGES`, and multi-page `TOC` fields accurately.
    public func renderedPages() throws -> [OfficePage] {
        let allSections = sections
        guard !allSections.isEmpty else { return [] }

        let scan = Self.scanDynamicFields(in: allSections)
        if !scan.hasDynamic {
            return try paginate(sections: allSections, knownTotalPages: nil, knownHeadings: []).pages
        }

        var current = try paginate(sections: allSections, knownTotalPages: nil, knownHeadings: [])
        if !scan.hasTOC {
            return try paginate(
                sections: allSections,
                knownTotalPages: current.pages.count,
                knownHeadings: current.headings
            ).pages
        }

        var prevPageCount = -1
        var prevHeadings: [WordHeadingRecord] = []
        for _ in 2...4 {
            let next = try paginate(
                sections: allSections,
                knownTotalPages: current.pages.count,
                knownHeadings: current.headings
            )
            let converged = (next.pages.count == current.pages.count && next.headings == current.headings)
                || (next.pages.count == prevPageCount && next.headings == prevHeadings)
            prevPageCount = current.pages.count
            prevHeadings = current.headings
            current = next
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
        knownTotalPages: Int?,
        knownHeadings: [WordHeadingRecord]
    ) throws -> WordPaginationOutput {
        let footnotesByID = Dictionary(footnotes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var state = WordPaginationLoopState(
            footnotesByID: footnotesByID,
            knownTotalPages: knownTotalPages,
            knownHeadings: knownHeadings
        )
        for (secIdx, section) in allSections.enumerated() {
            try paginateSection(
                section,
                secIdx: secIdx,
                isLastSection: secIdx == allSections.count - 1,
                state: &state
            )
        }
        return WordPaginationOutput(pages: state.builtPages, headings: state.collectedHeadings)
    }
}

struct WordPaginationLoopState {
    let footnotesByID: [Int: WordNote]
    let knownTotalPages: Int?
    let knownHeadings: [WordHeadingRecord]
    var builtPages: [OfficePage] = []
    var collectedHeadings: [WordHeadingRecord] = []
    var remainingBudget = SecurityLimits.standard.maxXMLNodeCount
    var displayPage = 1
    var headingCounter = 1
    var inherited = WordInheritedHeaderFooterState()
    var previousPageEndY: Double?
    var previousPageBodyEnd: Double = 0
    var previousPageSetup: WordPageSetup?
    var previousUnusedColSlot: WordUnusedColumnSlot?
}

// MARK: - Section Pagination & Page Emission

extension WordDocument {
    private struct SectionPageGeometry {
        let colsCount: Int
        let colWidth: Double
        let colGap: Double
        let bodyStart: Double
        let bodyEnd: Double
    }

    func composeMarginColumn(
        _ blocks: [WordBlock]?,
        setup: WordPageSetup,
        pageNum: Int,
        knownTotalPages: Int?,
        knownHeadings: [WordHeadingRecord]
    ) throws -> WordColumn {
        guard let blocks, !blocks.isEmpty else { return WordColumn() }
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
            )
        )
        try flow.compose(blocks)
        return flow.completed.first ?? flow.current
    }

    private func computeSectionBodyBounds(
        for section: WordSection,
        state: WordPaginationLoopState
    ) throws -> (bodyStart: Double, bodyEnd: Double) {
        let setup = section.pageSetup
        let m = setup.margins
        guard [setup.width, setup.height, m.left, m.right, m.top, m.bottom, m.header, m.footer]
            .allSatisfy({ $0.isFinite && $0 >= 0 }),
              setup.textWidth >= 1,
              setup.height > m.top + m.bottom else {
            throw OfficeExportError.invalidPageSize
        }

        let sampleTop = try composeMarginColumn(
            state.inherited.selectHeader(
                for: section, evenAndOddHeaders: evenAndOddHeaders, isFirstInSection: true, pageNum: state.displayPage
            ),
            setup: setup, pageNum: state.displayPage,
            knownTotalPages: state.knownTotalPages, knownHeadings: state.knownHeadings
        )
        let sampleDefTop = try composeMarginColumn(
            state.inherited.selectHeader(
                for: section, evenAndOddHeaders: evenAndOddHeaders, isFirstInSection: false, pageNum: state.displayPage + 1
            ),
            setup: setup, pageNum: state.displayPage + 1,
            knownTotalPages: state.knownTotalPages, knownHeadings: state.knownHeadings
        )
        let sampleBot = try composeMarginColumn(
            state.inherited.selectFooter(
                for: section, evenAndOddHeaders: evenAndOddHeaders, isFirstInSection: true, pageNum: state.displayPage
            ),
            setup: setup, pageNum: state.displayPage,
            knownTotalPages: state.knownTotalPages, knownHeadings: state.knownHeadings
        )
        let sampleDefBot = try composeMarginColumn(
            state.inherited.selectFooter(
                for: section, evenAndOddHeaders: evenAndOddHeaders, isFirstInSection: false, pageNum: state.displayPage + 1
            ),
            setup: setup, pageNum: state.displayPage + 1,
            knownTotalPages: state.knownTotalPages, knownHeadings: state.knownHeadings
        )

        let maxTopH = max(sampleTop.height, sampleDefTop.height)
        let maxBotH = max(sampleBot.height, sampleDefBot.height)
        let bodyStart = maxTopH > 0 ? max(m.top, m.header + maxTopH) : m.top
        let bodyEnd = setup.height - (maxBotH > 0 ? max(m.bottom, m.footer + maxBotH) : m.bottom)
        guard bodyEnd - bodyStart >= 1 else { throw OfficeExportError.invalidPageSize }
        return (bodyStart, bodyEnd)
    }

    func paginateSection(
        _ section: WordSection,
        secIdx: Int,
        isLastSection: Bool,
        state: inout WordPaginationLoopState
    ) throws {
        let setup = section.pageSetup
        state.inherited.update(from: section)
        let (bodyStart, bodyEnd) = try computeSectionBodyBounds(for: section, state: state)

        let colsCount = max(1, min(12, section.columnCount))
        let colGap = colsCount > 1 ? max(0, section.columnSpacing) : 0
        let colWidth = max(18, (setup.textWidth - colGap * Double(colsCount - 1)) / Double(colsCount))

        var sectionBlocks = expandTOCBlocks(in: section.blocks, headings: state.knownHeadings, textWidth: colWidth)
        if isLastSection && !endnotes.isEmpty {
            sectionBlocks += buildEndnoteBlocks(endnotes, width: colWidth)
        }

        let remainingOnPrevPage: Double = if let prevY = state.previousPageEndY {
            state.previousPageBodyEnd - (prevY + 8)
        } else {
            0
        }
        let canContinue = secIdx > 0
            && section.breakType == .continuous
            && section.pageNumberStart == nil
            && state.previousPageSetup == setup
            && !state.builtPages.isEmpty
            && remainingOnPrevPage >= 36
        let canFillCol = secIdx > 0
            && section.breakType == .nextColumn
            && section.pageNumberStart == nil
            && state.previousPageSetup == setup
            && !state.builtPages.isEmpty
            && state.previousUnusedColSlot?.colsCount == colsCount

        if !canContinue && !canFillCol {
            if let explicitStart = section.pageNumberStart {
                state.displayPage = explicitStart
            } else if secIdx > 0 {
                if section.breakType == .evenPage && state.displayPage % 2 != 0 {
                    state.displayPage += 1
                } else if section.breakType == .oddPage && state.displayPage % 2 == 0 {
                    state.displayPage += 1
                }
            }
        }

        let activeStartPage = (canContinue || canFillCol) ? max(1, state.displayPage - 1) : state.displayPage
        let footnotesByID = state.footnotesByID
        let fieldCtx = WordFieldRenderContext(
            displayPage: activeStartPage,
            totalPages: state.knownTotalPages,
            headings: state.knownHeadings.map { ($0.level, $0.title, $0.displayPage) },
            columnsPerPage: colsCount
        )
        let makeFlow = { (firstH: Double?) in
            WordFlow(
                width: colWidth,
                fullPageTextWidth: setup.textWidth,
                height: bodyEnd - bodyStart,
                firstPageHeight: firstH,
                resolvedStyles: resolvedStyles,
                numberingMap: numberingMap,
                footnotesByID: footnotesByID,
                defaultCellTextDirection: section.textDirection,
                fieldContext: fieldCtx
            )
        }

        var flow = makeFlow(canContinue ? remainingOnPrevPage : nil)
        try flow.compose(sectionBlocks)
        if canContinue {
            let leading = Array((flow.completed + [flow.current]).prefix(colsCount))
            let maxLeadingH = leading.map(\.height).max() ?? 0
            if maxLeadingH > remainingOnPrevPage || !leading.allSatisfy({ $0.footnoteIDs.isEmpty }) {
                flow = makeFlow(nil)
                try flow.compose(sectionBlocks)
            }
        }

        try emitSectionPages(
            section: section,
            flow: flow,
            geometry: SectionPageGeometry(
                colsCount: colsCount,
                colWidth: colWidth,
                colGap: colGap,
                bodyStart: bodyStart,
                bodyEnd: bodyEnd
            ),
            canContinue: canContinue,
            canFillCol: canFillCol,
            state: &state
        )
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
            leftMargin: m.left,
            activeStartDisplayPage: activeStartDisplayPage,
            canContinue: canContinue,
            canFillCol: canFillCol,
            state: &state
        )

        recordSectionHeadings(
            flow.recordedHeadings,
            colsCount: geometry.colsCount,
            mergedFirstPage: mergedFirstPage,
            activeStartDisplayPage: mergedFirstPage ? activeStartDisplayPage : state.displayPage,
            state: &state
        )

        var pageBorderElements: [SlideElement] = []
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
        curPageNum: Int,
        geometry: SectionPageGeometry,
        pageBorderElements: [SlideElement],
        state: inout WordPaginationLoopState
    ) throws {
        guard state.builtPages.count < SecurityLimits.standard.maxSlideCount else {
            throw OfficeExportError.sceneTooComplex
        }
        let setup = section.pageSetup
        let m = setup.margins
        let size = SlideSize.pt(width: setup.width, height: setup.height)

        let topCol = try composeMarginColumn(
            state.inherited.selectHeader(
                for: section, evenAndOddHeaders: evenAndOddHeaders, isFirstInSection: isFirst, pageNum: curPageNum
            ),
            setup: setup, pageNum: curPageNum,
            knownTotalPages: state.knownTotalPages, knownHeadings: state.knownHeadings
        ).resolvingDynamicPageNumbers(displayPage: curPageNum, totalPages: state.knownTotalPages)
        let botCol = try composeMarginColumn(
            state.inherited.selectFooter(
                for: section, evenAndOddHeaders: evenAndOddHeaders, isFirstInSection: isFirst, pageNum: curPageNum
            ),
            setup: setup, pageNum: curPageNum,
            knownTotalPages: state.knownTotalPages, knownHeadings: state.knownHeadings
        ).resolvingDynamicPageNumbers(displayPage: curPageNum, totalPages: state.knownTotalPages)

        let pageStart = topCol.height > 0 ? max(m.top, m.header + topCol.height) : m.top
        let headerElements = topCol.translated(x: m.left, y: m.header)
        let footerElements = botCol.translated(x: m.left, y: setup.height - m.footer - botCol.height)

        var bodyBackground: [SlideElement] = pageBorderElements
        var bodyForeground: [SlideElement] = []
        var referencedFootnotes: [Int] = []
        var maxColBottom = pageStart

        for (cIdx, col) in pageCols.enumerated() {
            let colX = m.left + Double(cIdx) * (geometry.colWidth + geometry.colGap)
            let reevaluated = col.resolvingDynamicPageNumbers(
                displayPage: curPageNum,
                totalPages: state.knownTotalPages
            )
            bodyBackground += reevaluated.backgroundTranslated(x: colX, y: pageStart)
            bodyForeground += reevaluated.translated(x: colX, y: pageStart)
            maxColBottom = max(maxColBottom, pageStart + reevaluated.height)
            for fnID in reevaluated.footnoteIDs where !referencedFootnotes.contains(fnID) {
                referencedFootnotes.append(fnID)
            }
        }

        var footnoteElements: [SlideElement] = []
        if !referencedFootnotes.isEmpty {
            let fnCol = try composeFootnotes(
                ids: referencedFootnotes,
                footnotesByID: state.footnotesByID,
                width: setup.textWidth,
                maxHeight: max(36, (geometry.bodyEnd - pageStart) * 0.45),
                displayPage: curPageNum,
                totalPages: state.knownTotalPages
            )
            if fnCol.height > 0 {
                let fnY = max(pageStart, geometry.bodyEnd - fnCol.height)
                footnoteElements = fnCol.translated(x: m.left, y: fnY)
                maxColBottom = max(maxColBottom, geometry.bodyEnd)
            }
        }

        let combined = bodyBackground + headerElements + bodyForeground + footnoteElements + footerElements
        state.remainingBudget -= combined.count
        guard state.remainingBudget >= 0 else { throw OfficeExportError.sceneTooComplex }
        state.builtPages.append(OfficePage(size: size, elements: combined))

        state.previousPageEndY = maxColBottom
        state.previousPageBodyEnd = geometry.bodyEnd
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

// MARK: - Section Continuation, TOC Expansion & Footnote/Endnote Composition

extension WordDocument {
    func mergeLeadingColumnsIfPossible(
        allColumns: [WordColumn],
        colCursor: inout Int,
        colsCount: Int,
        colWidth: Double,
        colGap: Double,
        leftMargin: Double,
        activeStartDisplayPage: Int,
        canContinue: Bool,
        canFillCol: Bool,
        state: inout WordPaginationLoopState
    ) throws -> Bool {
        if canFillCol, let slot = state.previousUnusedColSlot {
            var lastPage = state.builtPages.removeLast()
            var nextSlot = slot.startCol
            while nextSlot < colsCount && colCursor < allColumns.count {
                let col = allColumns[colCursor].resolvingDynamicPageNumbers(
                    displayPage: activeStartDisplayPage,
                    totalPages: state.knownTotalPages
                )
                let colX = leftMargin + Double(nextSlot) * (slot.colWidth + slot.colGap)
                let appended = col.backgroundTranslated(x: colX, y: slot.pageStart)
                    + col.translated(x: colX, y: slot.pageStart)
                state.remainingBudget -= appended.count
                guard state.remainingBudget >= 0 else { throw OfficeExportError.sceneTooComplex }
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
            let startY = prevY + 8
            let remainingH = state.previousPageBodyEnd - startY
            let firstPageCols = Array(allColumns.prefix(colsCount))
            let maxFirstH = firstPageCols.map(\.height).max() ?? 0
            if maxFirstH <= remainingH && firstPageCols.allSatisfy({ $0.footnoteIDs.isEmpty }) {
                var lastPage = state.builtPages.removeLast()
                var maxPlacedBottom = startY
                for (cIdx, col) in firstPageCols.enumerated() {
                    let colX = leftMargin + Double(cIdx) * (colWidth + colGap)
                    let resolved = col.resolvingDynamicPageNumbers(
                        displayPage: activeStartDisplayPage,
                        totalPages: state.knownTotalPages
                    )
                    let appended = resolved.backgroundTranslated(x: colX, y: startY)
                        + resolved.translated(x: colX, y: startY)
                    state.remainingBudget -= appended.count
                    guard state.remainingBudget >= 0 else { throw OfficeExportError.sceneTooComplex }
                    lastPage.elements += appended
                    maxPlacedBottom = max(maxPlacedBottom, startY + resolved.height)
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
                displayPage: activeStartDisplayPage + pageOffset
            ))
        }
    }

    func expandTOCBlocks(
        in blocks: [WordBlock],
        headings: [WordHeadingRecord],
        textWidth: Double
    ) -> [WordBlock] {
        var expanded: [WordBlock] = []
        for block in blocks {
            guard case .paragraph(let para) = block else {
                expanded.append(block)
                continue
            }
            var tocLevel: Int?
            for inline in para.content {
                if case .field(let field) = inline, case .toc(let maxLvl) = field.kind {
                    tocLevel = maxLvl
                    break
                }
            }
            guard let maxLvl = tocLevel, !headings.isEmpty else {
                expanded.append(block)
                continue
            }
            let matching = headings.filter { $0.level <= maxLvl }
            if matching.isEmpty {
                expanded.append(block)
                continue
            }
            for item in matching {
                let indent = Double(max(0, item.level - 1)) * 14.0
                let linkTarget = "#\(item.anchor)"
                let entryPara = WordParagraph(
                    content: [
                        .text(WordRun(item.title, link: linkTarget)),
                        .tab,
                        .text(WordRun(String(item.displayPage), link: linkTarget))
                    ],
                    indentLeft: indent,
                    tabStops: [WordTabStop(positionPt: max(72, textWidth), alignment: .right, leader: .dot)]
                )
                expanded.append(.paragraph(entryPara))
            }
        }
        return expanded
    }

    func buildEndnoteBlocks(_ notes: [WordNote], width: Double) -> [WordBlock] {
        var result: [WordBlock] = []
        var sepPara = WordParagraph(
            content: [],
            spacingBefore: 14,
            spacingAfter: 6,
            borders: WordBorders(top: WordBorder(style: .single, widthPt: 0.5, colorHex: "666666"))
        )
        sepPara.indentRight = max(0, width * 0.65)
        result.append(.paragraph(sepPara))
        for note in notes {
            for (bIdx, blk) in note.blocks.enumerated() {
                if bIdx == 0, case .paragraph(var firstPara) = blk {
                    let markerRun = WordRun(
                        "\(note.id) ",
                        format: WordRunFormat(fontSize: 9, verticalPosition: .superscript)
                    )
                    firstPara.content.insert(.text(markerRun), at: 0)
                    firstPara.spacingAfter = 3
                    result.append(.paragraph(firstPara))
                } else {
                    result.append(blk)
                }
            }
        }
        return result
    }

    func composeFootnotes(
        ids: [Int],
        footnotesByID: [Int: WordNote],
        width: Double,
        maxHeight: Double,
        displayPage: Int,
        totalPages: Int?
    ) throws -> WordColumn {
        let matched = ids.compactMap { footnotesByID[$0] }
        guard !matched.isEmpty else { return WordColumn() }

        var blocks: [WordBlock] = []
        for note in matched {
            for (idx, blk) in note.blocks.enumerated() {
                if idx == 0, case .paragraph(var p) = blk {
                    let prefix = WordRun(
                        "\(note.id) ",
                        format: WordRunFormat(fontSize: 8.5, verticalPosition: .superscript)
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
            fieldContext: WordFieldRenderContext(displayPage: displayPage, totalPages: totalPages, headings: [])
        )
        let sepFrame = SlideFrame.pt(x: 0, y: 2, width: min(144, width * 0.35), height: 0.6)
        flow.current.elements.append(.shape(AutoShape(
            .rectangle, frame: sepFrame, fill: .solid(.rgb(100, 100, 100)), stroke: nil
        )))
        flow.current.height = 6
        try flow.compose(blocks)
        var combined = flow.current
        if combined.height > maxHeight {
            combined.height = maxHeight
        }
        return combined
    }
}

// MARK: - Internal Column & Dynamic Token Primitives

struct WordFieldRenderContext {
    var displayPage: Int = 1
    var totalPages: Int?
    var headings: [(level: Int, title: String, page: Int)] = []
    var columnsPerPage: Int = 1
}

let wordDynamicPageToken = "\u{FFF9}SWIFTOFFICE_PAGE\u{FFFB}"
let wordDynamicNumPagesToken = "\u{FFF9}SWIFTOFFICE_NUMPAGES\u{FFFB}"

struct WordColumn {
    var backgroundElements: [SlideElement] = []
    var elements: [SlideElement] = []
    var footnoteIDs: [Int] = []
    var height = 0.0

    func translated(x: Double, y: Double) -> [SlideElement] {
        Self.translate(elements, x: x, y: y)
    }

    func backgroundTranslated(x: Double, y: Double) -> [SlideElement] {
        Self.translate(backgroundElements, x: x, y: y)
    }

    private static func translate(_ list: [SlideElement], x: Double, y: Double) -> [SlideElement] {
        list.map { element in
            guard var frame = element.frame else { return element }
            var result = element
            frame.x += .pt(x)
            frame.y += .pt(y)
            result.frame = frame
            return result
        }
    }

    func resolvingDynamicPageNumbers(displayPage: Int, totalPages: Int?) -> WordColumn {
        let pageStr = String(displayPage)
        let totalStr = totalPages.map(String.init) ?? pageStr
        var copy = self
        copy.elements = elements.map { elem in
            guard case .textBox(var box) = elem else { return elem }
            var changed = false
            for pIdx in box.text.paragraphs.indices {
                for rIdx in box.text.paragraphs[pIdx].runs.indices {
                    let raw = box.text.paragraphs[pIdx].runs[rIdx].plainText
                    if raw.contains(wordDynamicPageToken) || raw.contains(wordDynamicNumPagesToken) {
                        let replaced = raw
                            .replacingOccurrences(of: wordDynamicPageToken, with: pageStr)
                            .replacingOccurrences(of: wordDynamicNumPagesToken, with: totalStr)
                        box.text.paragraphs[pIdx].runs[rIdx].content = .text(replaced)
                        changed = true
                    }
                }
            }
            return changed ? .textBox(box) : elem
        }
        return copy
    }
}

struct WordRecordedHeading {
    let level: Int
    let title: String
    let bookmark: String?
    let columnIndex: Int
}
