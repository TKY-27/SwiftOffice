import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
#if canImport(CoreText)
import CoreText
#endif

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
        var prevHeadings: [HeadingRecord] = []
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

    private struct HeadingRecord: Equatable {
        let level: Int
        let title: String
        let anchor: String
        let displayPage: Int
    }

    private struct PaginationOutput {
        let pages: [OfficePage]
        let headings: [HeadingRecord]
    }

    private static func scanDynamicFields(in sections: [WordSection]) -> (hasDynamic: Bool, hasTOC: Bool) {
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
        knownHeadings: [HeadingRecord]
    ) throws -> PaginationOutput {
        let footnotesByID = Dictionary(footnotes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var builtPages: [OfficePage] = []
        var collectedHeadings: [HeadingRecord] = []
        var remainingBudget = SecurityLimits.standard.maxXMLNodeCount
        var displayPage = 1
        var headingCounter = 1

        var inheritedDefaultHeader: [WordBlock]?
        var inheritedFirstHeader: [WordBlock]?
        var inheritedEvenHeader: [WordBlock]?
        var inheritedDefaultFooter: [WordBlock]?
        var inheritedFirstFooter: [WordBlock]?
        var inheritedEvenFooter: [WordBlock]?

        var previousPageEndY: Double?
        var previousPageBodyEnd: Double = 0
        var previousPageSetup: WordPageSetup?
        var previousUnusedColSlot: (startCol: Int, colsCount: Int, colWidth: Double, colGap: Double, pageStart: Double)?

        for (secIdx, section) in allSections.enumerated() {
            let isLastSection = secIdx == allSections.count - 1
            let setup = section.pageSetup
            let m = setup.margins
            guard [setup.width, setup.height, m.left, m.right, m.top, m.bottom, m.header, m.footer]
                .allSatisfy({ $0.isFinite && $0 >= 0 }),
                  setup.textWidth >= 1,
                  setup.height > m.top + m.bottom else {
                throw OfficeExportError.invalidPageSize
            }

            if let h = section.header { inheritedDefaultHeader = h }
            if let fh = section.firstPageHeader { inheritedFirstHeader = fh }
            if let eh = section.evenPageHeader { inheritedEvenHeader = eh }
            if let f = section.footer { inheritedDefaultFooter = f }
            if let ff = section.firstPageFooter { inheritedFirstFooter = ff }
            if let ef = section.evenPageFooter { inheritedEvenFooter = ef }

            func selectHeader(isFirstInSection: Bool, pageNum: Int) -> [WordBlock]? {
                if section.differentFirstPage && isFirstInSection {
                    return section.firstPageHeader ?? inheritedFirstHeader
                }
                if evenAndOddHeaders && pageNum % 2 == 0 {
                    return section.evenPageHeader ?? inheritedEvenHeader ?? section.header ?? inheritedDefaultHeader
                }
                return section.header ?? inheritedDefaultHeader
            }

            func selectFooter(isFirstInSection: Bool, pageNum: Int) -> [WordBlock]? {
                if section.differentFirstPage && isFirstInSection {
                    return section.firstPageFooter ?? inheritedFirstFooter
                }
                if evenAndOddHeaders && pageNum % 2 == 0 {
                    return section.evenPageFooter ?? inheritedEvenFooter ?? section.footer ?? inheritedDefaultFooter
                }
                return section.footer ?? inheritedDefaultFooter
            }

            func composeMargin(_ blocks: [WordBlock]?, pageNum: Int) throws -> WordColumn {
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

            let sampleTop = try composeMargin(selectHeader(isFirstInSection: true, pageNum: displayPage), pageNum: displayPage)
            let sampleDefaultTop = try composeMargin(
                selectHeader(isFirstInSection: false, pageNum: displayPage + 1),
                pageNum: displayPage + 1
            )
            let sampleBottom = try composeMargin(selectFooter(isFirstInSection: true, pageNum: displayPage), pageNum: displayPage)
            let sampleDefaultBottom = try composeMargin(
                selectFooter(isFirstInSection: false, pageNum: displayPage + 1),
                pageNum: displayPage + 1
            )

            let maxTopH = max(sampleTop.height, sampleDefaultTop.height)
            let maxBotH = max(sampleBottom.height, sampleDefaultBottom.height)
            let bodyStart = maxTopH > 0 ? max(m.top, m.header + maxTopH) : m.top
            let bodyEnd = setup.height - (maxBotH > 0 ? max(m.bottom, m.footer + maxBotH) : m.bottom)
            guard bodyEnd - bodyStart >= 1 else { throw OfficeExportError.invalidPageSize }

            let colsCount = max(1, min(12, section.columnCount))
            let colGap = colsCount > 1 ? max(0, section.columnSpacing) : 0
            let totalGap = colGap * Double(colsCount - 1)
            let colWidth = max(18, (setup.textWidth - totalGap) / Double(colsCount))

            var sectionBlocks = expandTOCBlocks(in: section.blocks, headings: knownHeadings, textWidth: colWidth)
            if isLastSection && !endnotes.isEmpty {
                sectionBlocks += buildEndnoteBlocks(endnotes, width: colWidth)
            }

            // Check if this section continues directly onto the previous section's last page
            let canContinueOnSamePage = secIdx > 0
                && section.breakType == .continuous
                && section.pageNumberStart == nil
                && previousPageSetup == setup
                && !builtPages.isEmpty
                && (previousPageEndY ?? bodyEnd) + 24 < bodyEnd

            let canFillRemainingColumn = secIdx > 0
                && section.breakType == .nextColumn
                && section.pageNumberStart == nil
                && previousPageSetup == setup
                && !builtPages.isEmpty
                && previousUnusedColSlot != nil
                && previousUnusedColSlot?.colsCount == colsCount

            if !canContinueOnSamePage && !canFillRemainingColumn {
                if let explicitStart = section.pageNumberStart {
                    displayPage = explicitStart
                } else if secIdx > 0 {
                    if section.breakType == .evenPage && displayPage % 2 != 0 {
                        displayPage += 1
                    } else if section.breakType == .oddPage && displayPage % 2 == 0 {
                        displayPage += 1
                    }
                }
            }

            var flow = WordFlow(
                width: colWidth,
                fullPageTextWidth: setup.textWidth,
                height: bodyEnd - bodyStart,
                resolvedStyles: resolvedStyles,
                numberingMap: numberingMap,
                footnotesByID: footnotesByID,
                defaultCellTextDirection: section.textDirection,
                fieldContext: WordFieldRenderContext(
                    displayPage: displayPage,
                    totalPages: knownTotalPages,
                    headings: knownHeadings.map { ($0.level, $0.title, $0.displayPage) },
                    columnsPerPage: colsCount
                )
            )
            try flow.compose(sectionBlocks)

            let allColumns = flow.completed + [flow.current]
            var colCursor = 0
            let activeStartDisplayPage = (canContinueOnSamePage || canFillRemainingColumn)
                ? max(1, displayPage - 1)
                : displayPage

            // Attach columns to previous page for `.nextColumn` or `.continuous` when space permits
            var mergedFirstPage = false
            if canFillRemainingColumn, let slot = previousUnusedColSlot {
                var lastPage = builtPages.removeLast()
                var nextSlot = slot.startCol
                while nextSlot < colsCount && colCursor < allColumns.count {
                    let col = allColumns[colCursor].resolvingDynamicPageNumbers(
                        displayPage: activeStartDisplayPage,
                        totalPages: knownTotalPages
                    )
                    let colX = m.left + Double(nextSlot) * (slot.colWidth + slot.colGap)
                    let appended = col.backgroundTranslated(x: colX, y: slot.pageStart)
                        + col.translated(x: colX, y: slot.pageStart)
                    remainingBudget -= appended.count
                    guard remainingBudget >= 0 else { throw OfficeExportError.sceneTooComplex }
                    lastPage.elements += appended
                    colCursor += 1
                    nextSlot += 1
                }
                builtPages.append(lastPage)
                mergedFirstPage = true
                if nextSlot < colsCount {
                    previousUnusedColSlot = (nextSlot, colsCount, slot.colWidth, slot.colGap, slot.pageStart)
                } else {
                    previousUnusedColSlot = nil
                }
            } else if canContinueOnSamePage,
                      let prevY = previousPageEndY {
                let startY = prevY + 8
                let remainingH = previousPageBodyEnd - startY
                let firstPageCols = Array(allColumns.prefix(colsCount))
                let maxFirstH = firstPageCols.map(\.height).max() ?? 0
                if maxFirstH <= remainingH && firstPageCols.allSatisfy({ $0.footnoteIDs.isEmpty }) {
                    var lastPage = builtPages.removeLast()
                    var maxPlacedBottom = startY
                    for (cIdx, col) in firstPageCols.enumerated() {
                        let colX = m.left + Double(cIdx) * (colWidth + colGap)
                        let resolved = col.resolvingDynamicPageNumbers(
                            displayPage: activeStartDisplayPage,
                            totalPages: knownTotalPages
                        )
                        let appended = resolved.backgroundTranslated(x: colX, y: startY)
                            + resolved.translated(x: colX, y: startY)
                        remainingBudget -= appended.count
                        guard remainingBudget >= 0 else { throw OfficeExportError.sceneTooComplex }
                        lastPage.elements += appended
                        maxPlacedBottom = max(maxPlacedBottom, startY + resolved.height)
                    }
                    builtPages.append(lastPage)
                    colCursor += firstPageCols.count
                    mergedFirstPage = true
                    previousPageEndY = maxPlacedBottom
                }
            }

            for h in flow.recordedHeadings {
                let pageOffset: Int
                if mergedFirstPage {
                    pageOffset = h.columnIndex < colsCount ? 0 : ((h.columnIndex - colsCount) / colsCount) + 1
                } else {
                    pageOffset = h.columnIndex / colsCount
                }
                let anchor: String
                if let explicit = h.bookmark, !explicit.isEmpty {
                    anchor = explicit
                } else {
                    anchor = "_Toc\(headingCounter)"
                }
                headingCounter += 1
                collectedHeadings.append(HeadingRecord(
                    level: h.level,
                    title: h.title,
                    anchor: anchor,
                    displayPage: activeStartDisplayPage + pageOffset
                ))
            }

            let size = SlideSize.pt(width: setup.width, height: setup.height)
            var pageBorderElements: [SlideElement] = []
            if let pgBorders = section.pageBorders {
                let bdrX = max(12, m.left * 0.5)
                let bdrY = max(12, m.top * 0.5)
                let bdrW = max(1, setup.width - bdrX - max(12, m.right * 0.5))
                let bdrH = max(1, setup.height - bdrY - max(12, m.bottom * 0.5))
                WordFlow.appendBorderShapesStatic(
                    pgBorders,
                    rect: (x: bdrX, y: bdrY, w: bdrW, h: bdrH),
                    into: &pageBorderElements
                )
            }

            var pageInSection = mergedFirstPage ? 1 : 0
            while colCursor < allColumns.count {
                let isFirst = pageInSection == 0
                let currentDisplayPage = displayPage
                let pageCols = Array(allColumns[colCursor..<min(colCursor + colsCount, allColumns.count)])
                colCursor += colsCount
                pageInSection += 1
                displayPage += 1

                guard builtPages.count < SecurityLimits.standard.maxSlideCount else {
                    throw OfficeExportError.sceneTooComplex
                }

                let topCol = try composeMargin(
                    selectHeader(isFirstInSection: isFirst, pageNum: currentDisplayPage),
                    pageNum: currentDisplayPage
                ).resolvingDynamicPageNumbers(displayPage: currentDisplayPage, totalPages: knownTotalPages)
                let botCol = try composeMargin(
                    selectFooter(isFirstInSection: isFirst, pageNum: currentDisplayPage),
                    pageNum: currentDisplayPage
                ).resolvingDynamicPageNumbers(displayPage: currentDisplayPage, totalPages: knownTotalPages)

                let pageStart = topCol.height > 0 ? max(m.top, m.header + topCol.height) : m.top
                let headerElements = topCol.translated(x: m.left, y: m.header)
                let footerElements = botCol.translated(x: m.left, y: setup.height - m.footer - botCol.height)

                var bodyBackground: [SlideElement] = pageBorderElements
                var bodyForeground: [SlideElement] = []
                var referencedFootnotes: [Int] = []
                var referencedFootnoteSet: Set<Int> = []
                var maxColBottom = pageStart

                for (cIdx, col) in pageCols.enumerated() {
                    let colX = m.left + Double(cIdx) * (colWidth + colGap)
                    let reevaluated = col.resolvingDynamicPageNumbers(
                        displayPage: currentDisplayPage,
                        totalPages: knownTotalPages
                    )
                    bodyBackground += reevaluated.backgroundTranslated(x: colX, y: pageStart)
                    bodyForeground += reevaluated.translated(x: colX, y: pageStart)
                    maxColBottom = max(maxColBottom, pageStart + reevaluated.height)
                    for fnID in reevaluated.footnoteIDs where referencedFootnoteSet.insert(fnID).inserted {
                        referencedFootnotes.append(fnID)
                    }
                }

                var footnoteElements: [SlideElement] = []
                if !referencedFootnotes.isEmpty {
                    let fnCol = try composeFootnotes(
                        ids: referencedFootnotes,
                        footnotesByID: footnotesByID,
                        width: setup.textWidth,
                        maxHeight: max(36, (bodyEnd - pageStart) * 0.45),
                        displayPage: currentDisplayPage,
                        totalPages: knownTotalPages
                    )
                    if fnCol.height > 0 {
                        let fnY = max(pageStart, bodyEnd - fnCol.height)
                        footnoteElements = fnCol.translated(x: m.left, y: fnY)
                        maxColBottom = max(maxColBottom, bodyEnd)
                    }
                }

                let combined = bodyBackground + headerElements + bodyForeground + footnoteElements + footerElements
                remainingBudget -= combined.count
                guard remainingBudget >= 0 else { throw OfficeExportError.sceneTooComplex }
                builtPages.append(OfficePage(size: size, elements: combined))

                previousPageEndY = maxColBottom
                previousPageBodyEnd = bodyEnd
                previousPageSetup = setup
                if pageCols.count < colsCount {
                    previousUnusedColSlot = (pageCols.count, colsCount, colWidth, colGap, pageStart)
                } else {
                    previousUnusedColSlot = nil
                }
            }
            if !mergedFirstPage && allColumns.isEmpty {
                previousPageSetup = setup
            }
        }

        return PaginationOutput(pages: builtPages, headings: collectedHeadings)
    }

    private func expandTOCBlocks(
        in blocks: [WordBlock],
        headings: [HeadingRecord],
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

    private func buildEndnoteBlocks(_ notes: [WordNote], width: Double) -> [WordBlock] {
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

    private func composeFootnotes(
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
                    let prefix = WordRun("\(note.id) ", format: WordRunFormat(fontSize: 8.5, verticalPosition: .superscript))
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

// MARK: - Internal Layout Engine

private struct WordFieldRenderContext {
    var displayPage: Int = 1
    var totalPages: Int?
    var headings: [(level: Int, title: String, page: Int)] = []
    var columnsPerPage: Int = 1
}

private let dynamicPageToken = "\u{FFF9}SWIFTOFFICE_PAGE\u{FFFB}"
private let dynamicNumPagesToken = "\u{FFF9}SWIFTOFFICE_NUMPAGES\u{FFFB}"

private struct WordColumn {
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
                    if raw.contains(dynamicPageToken) || raw.contains(dynamicNumPagesToken) {
                        let replaced = raw
                            .replacingOccurrences(of: dynamicPageToken, with: pageStr)
                            .replacingOccurrences(of: dynamicNumPagesToken, with: totalStr)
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

private struct RecordedHeading {
    let level: Int
    let title: String
    let bookmark: String?
    let columnIndex: Int
}

/// Coordinates are local to a body column, header, footer, or table cell.
private struct WordFlow {
    let width: Double
    var fullPageTextWidth: Double = 0
    let height: Double
    var depth = 0
    var resolvedStyles = WordResolvedStyleSheet()
    var numberingMap = WordNumberingMap()
    var footnotesByID: [Int: WordNote] = [:]
    var defaultCellTextDirection: WordTextDirection?
    var fieldContext = WordFieldRenderContext()

    var completed: [WordColumn] = []
    var completedElementCount = 0
    var current = WordColumn()
    var currentFootnoteSet: Set<Int> = []
    var spacing = 0.0
    var counters: [Int: [Int: Int]] = [:]
    var recordedHeadings: [RecordedHeading] = []

    mutating func compose(_ blocks: [WordBlock]) throws {
        guard depth < SecurityLimits.standard.maxXMLDepth else { throw OfficeExportError.sceneTooComplex }
        for (idx, block) in blocks.enumerated() {
            switch block {
            case .pageBreak:
                try advanceToNextPage()
            case .preserved(let node):
                if !node.plainText.isEmpty {
                    let nextBlock = (idx + 1 < blocks.count) ? blocks[idx + 1] : nil
                    try compose(WordParagraph(node.plainText), nextBlock: nextBlock)
                }
            case .paragraph(let paragraph):
                let nextBlock = (idx + 1 < blocks.count) ? blocks[idx + 1] : nil
                try compose(paragraph, nextBlock: nextBlock)
            case .table(let table):
                try compose(table)
            }
        }
    }

    /// Advances to the next column (or next page in single-column layout).
    mutating func nextColumn() throws {
        let maxCols = SecurityLimits.standard.maxSlideCount * max(1, fieldContext.columnsPerPage)
        guard completed.count + 1 < maxCols else {
            throw OfficeExportError.sceneTooComplex
        }
        completedElementCount += current.elements.count + current.backgroundElements.count
        completed.append(current)
        current = WordColumn()
        currentFootnoteSet.removeAll(keepingCapacity: true)
        spacing = 0
    }

    /// Advances past all remaining columns on the current page to start a fresh page.
    mutating func advanceToNextPage() throws {
        let colsPerPage = max(1, fieldContext.columnsPerPage)
        repeat {
            try nextColumn()
        } while colsPerPage > 1 && (completed.count % colsPerPage != 0)
    }

    private var currentPageFootnoteIDs: [Int] {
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

    private var reservedFootnoteHeight: Double {
        let pageIDs = currentPageFootnoteIDs
        guard !pageIDs.isEmpty else { return 0 }
        let noteWidth = fullPageTextWidth > 0 ? fullPageTextWidth : width
        var est = 10.0
        for id in pageIDs {
            if let note = footnotesByID[id] {
                let chars = max(20, WordPlainText.blocks(note.blocks).count)
                let lines = max(1, Int(ceil(Double(chars) / max(15.0, noteWidth / 5.5))))
                est += Double(lines) * 12.5 + 3.0
            }
        }
        return min(height * 0.45, est)
    }

    mutating func place(_ column: WordColumn) throws {
        let previousFootnotes = current.footnoteIDs
        let previousSet = currentFootnoteSet
        for fnID in column.footnoteIDs where currentFootnoteSet.insert(fnID).inserted {
            current.footnoteIDs.append(fnID)
        }
        let effectiveLimit = max(16, height - reservedFootnoteHeight)
        if current.height > 0, current.height + spacing + column.height > effectiveLimit {
            current.footnoteIDs = previousFootnotes
            currentFootnoteSet = previousSet
            try nextColumn()
            for fnID in column.footnoteIDs where currentFootnoteSet.insert(fnID).inserted {
                current.footnoteIDs.append(fnID)
            }
        }
        let yOffset = current.height + spacing
        current.backgroundElements += column.backgroundTranslated(x: 0, y: yOffset)
        current.elements += column.translated(x: 0, y: yOffset)
        current.height += column.height + spacing
        spacing = 0
        let totalNodes = current.elements.count + current.backgroundElements.count + completedElementCount
        guard totalNodes <= SecurityLimits.standard.maxXMLNodeCount else {
            throw OfficeExportError.sceneTooComplex
        }
    }

    mutating func marker(for list: WordListItem?) -> (text: String?, levelDef: WordNumberingLevel?) {
        guard let list else {
            counters[0] = nil
            return (nil, nil)
        }
        let formatted = WordNumberingFormatter.formatMarker(
            for: list,
            numbering: numberingMap,
            counters: &counters
        )
        return (formatted.marker.isEmpty ? nil : formatted.marker, formatted.levelDef)
    }

    mutating func compose(_ paragraph: WordParagraph, nextBlock: WordBlock? = nil) throws {
        let inheritedChain = resolvedStyles.inheritedStyle(for: paragraph.style)
            .map { resolvedStyles.styleChain(startingAt: $0.styleID) } ?? []

        let effectivePageBreakBefore = paragraph.pageBreakBefore
            || (inheritedChain.compactMap(\.pageBreakBefore).last ?? false)
        let effectiveKeepNext = paragraph.keepNext
            || (inheritedChain.compactMap(\.keepNext).last ?? false)
        let effectiveKeepLines = paragraph.keepLines
            || (inheritedChain.compactMap(\.keepLines).last ?? false)
        let effectiveRTL = paragraph.isRightToLeft
            || (inheritedChain.compactMap(\.isRightToLeft).last ?? false)

        if effectivePageBreakBefore && current.height > 0 {
            try advanceToNextPage()
        }

        let defaultStyle = paragraph.renderStyle(resolvedStyles: resolvedStyles, chain: inheritedChain)
        let pointSize = defaultStyle.fontSize ?? 11
        let fallbackAlignment: WordAlignment? = effectiveRTL ? .right : nil
        let effectiveAlignment = paragraph.alignment
            ?? inheritedChain.compactMap(\.alignment).last
            ?? fallbackAlignment

        let rawLineSpacing = paragraph.lineSpacing
            ?? inheritedChain.compactMap(\.lineSpacing).last
            ?? resolvedStyles.defaultLineSpacing
            ?? 1.08
        let lineSpacingRule = paragraph.lineSpacingRule
            ?? inheritedChain.compactMap(\.lineSpacingRule).last
            ?? resolvedStyles.defaultLineSpacingRule
            ?? .multiple
        let lineSpacing = lineSpacingRule == .multiple ? min(10, max(0.5, rawLineSpacing)) : rawLineSpacing

        let (markerText, levelDef) = marker(for: paragraph.list)
        let listIndent = paragraph.list.map { list -> Double in
            if let defLeft = levelDef?.indentLeft { return defLeft }
            return 18.0 * Double(1 + min(8, max(0, list.level)))
        } ?? 0
        let rawLeft = paragraph.indentLeft ?? inheritedChain.compactMap(\.indentLeft).last ?? listIndent
        let rawRight = paragraph.indentRight ?? inheritedChain.compactMap(\.indentRight).last ?? 0
        let rightIndent = max(0, min(width * 0.6, rawRight))
        let usableWidth = max(12, width - rightIndent)
        let indent = min(usableWidth - 1, max(0, rawLeft))
        let rawFirst = paragraph.firstLineIndent
            ?? inheritedChain.compactMap(\.firstLineIndent).last
            ?? (markerText != nil ? 0 : (levelDef?.firstLineIndent ?? 0))
        let first = min(usableWidth - 1, max(0, indent + (markerText == nil ? rawFirst : 0)))

        let isHeading: Bool
        let headingLvl: Int?
        switch paragraph.style {
        case .heading(let lvl):
            isHeading = true
            headingLvl = min(max(lvl, 1), 9)
        case .title:
            isHeading = true
            headingLvl = nil
        case .custom:
            if let outline = inheritedChain.compactMap(\.outlineLevel).last, (0...8).contains(outline) {
                isHeading = true
                headingLvl = outline + 1
            } else {
                isHeading = false
                headingLvl = nil
            }
        case .normal:
            isHeading = false
            headingLvl = nil
        }

        let inheritedBefore = inheritedChain.compactMap(\.spacingBefore).last
        if current.height > 0 {
            spacing = max(spacing, paragraph.spacingBefore ?? inheritedBefore ?? (isHeading ? 12 : 0))
            let keepWithNextExtra = (effectiveKeepNext && nextBlock != nil) ? 28.0 : 0.0
            if (isHeading || effectiveKeepNext)
                && current.height + spacing + pointSize * 1.3 + 18 + keepWithNextExtra > height - reservedFootnoteHeight {
                try nextColumn()
            }
        }

        if let headingLvl, depth == 0 {
            let text = paragraph.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                recordedHeadings.append(RecordedHeading(
                    level: headingLvl,
                    title: text,
                    bookmark: paragraph.bookmarks.first,
                    columnIndex: completed.count
                ))
            }
        }

        struct PendingTabStop {
            let stop: WordTabStop
            let startAdvance: Double
        }

        var lineColumns: [WordColumn] = []
        var line = WordLine(left: first)
        var firstLine = true
        var pendingTab: PendingTabStop?

        func finishLine(justified: Bool = false) {
            pendingTab = nil
            let column = line.column(
                width: usableWidth,
                maxHeight: height,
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

        func appendLeader(stop: WordTabStop, fromAdvance: Double, width tabWidth: Double) {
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
            line.elements.append(.textBox(TextBox(leaderBody, frame: tabFrame)))
            line.advance = fromAdvance + tabWidth
            line.height = max(line.height, textH)
        }

        var runs: [TextRun] = []
        func flushRuns() {
            if let pending = pendingTab {
                pendingTab = nil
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
                let leaderW = max(0, targetAdv - pending.startAdvance)
                appendLeader(stop: pending.stop, fromAdvance: pending.startAdvance, width: leaderW)

                let natural = min(height, max(piece.height, 1))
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
                        let nH = min(height, max(nextPiece.height, 1))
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
                return
            }

            guard !runs.isEmpty else { return }
            var text = WordTypesetter(runs)
            var pStyle = ParagraphStyle()
            pStyle.isRightToLeft = effectiveRTL
            while !text.finished {
                let space = usableWidth - line.left - line.advance
                if space < 1 && !line.elements.isEmpty { finishLine(); continue }
                let piece = text.take(width: max(1, space))
                let natural = min(height, max(piece.height, 1))
                let frame = SlideFrame.pt(x: line.advance, y: 0, width: piece.width, height: natural)
                var body = TextBody(
                    paragraphs: [TextParagraph(runs: piece.runs, style: pStyle)],
                    insets: .zero,
                    wrapsText: false
                )
                if piece.height > height { body.autofit = .shrinkText() }
                line.append(.textBox(TextBox(body, frame: frame)), frame: frame)
                if !text.finished { finishLine(justified: true) }
            }
            runs.removeAll(keepingCapacity: true)
        }

        let effectiveBorders = paragraph.borders ?? inheritedChain.compactMap(\.borders).last
        let effectiveShading = paragraph.shadingColor ?? inheritedChain.compactMap(\.shadingColor).last
        let flattenedInlines = flattenForRendering(paragraph.content)

        for inline in flattenedInlines {
            switch inline {
            case .text(let run):
                let style = run.renderStyle(inheriting: defaultStyle, resolvedStyles: resolvedStyles)
                let isAllCaps = run.format.allCaps
                    || (run.format.styleID.flatMap { resolvedStyles.styleChain(startingAt: $0).compactMap(\.allCaps).last } ?? false)
                let isSmallCaps = run.format.smallCaps
                    || (run.format.styleID.flatMap { resolvedStyles.styleChain(startingAt: $0).compactMap(\.smallCaps).last } ?? false)
                let transformedText = (isAllCaps || isSmallCaps) ? run.text.uppercased() : run.text
                let segments = transformedText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                for (index, segment) in segments.enumerated() {
                    if index > 0 { flushRuns(); finishLine() }
                    if !segment.isEmpty {
                        runs.append(TextRun(String(segment), style: style, hyperlink: run.link.map { .url($0) }))
                    }
                }
            case .tab:
                if paragraph.tabStops.isEmpty {
                    runs.append(TextRun("\t", style: defaultStyle))
                } else {
                    flushRuns()
                    let currentX = line.left + line.advance
                    if let stop = paragraph.tabStops.first(where: { $0.positionPt > currentX + 1 }) {
                        if stop.alignment == .left {
                            let targetAdv = min(usableWidth - line.left, max(line.advance, stop.positionPt - line.left))
                            appendLeader(stop: stop, fromAdvance: line.advance, width: max(0, targetAdv - line.advance))
                        } else {
                            pendingTab = PendingTabStop(stop: stop, startAdvance: line.advance)
                        }
                    } else {
                        runs.append(TextRun("\t", style: defaultStyle))
                    }
                }
            case .lineBreak:
                flushRuns()
                finishLine()
            case .columnBreak:
                flushRuns()
                if !line.elements.isEmpty { finishLine() }
                try emitParagraphLines(
                    lineColumns,
                    keepLines: effectiveKeepLines,
                    shadingColor: effectiveShading,
                    borders: effectiveBorders,
                    width: usableWidth
                )
                lineColumns.removeAll()
                try nextColumn()
            case .pageBreak:
                flushRuns()
                if !line.elements.isEmpty { finishLine() }
                try emitParagraphLines(
                    lineColumns,
                    keepLines: effectiveKeepLines,
                    shadingColor: effectiveShading,
                    borders: effectiveBorders,
                    width: usableWidth
                )
                lineColumns.removeAll()
                try advanceToNextPage()
            case .footnoteReference(let id):
                var supFmt = WordRunFormat(fontSize: pointSize, verticalPosition: .superscript)
                supFmt.color = "333333"
                let supStyle = WordRun(String(id), format: supFmt)
                    .renderStyle(inheriting: defaultStyle, resolvedStyles: resolvedStyles)
                runs.append(TextRun(String(id), style: supStyle))
                if !line.footnoteIDs.contains(id) {
                    line.footnoteIDs.append(id)
                }
            case .endnoteReference(let id):
                let supFmt = WordRunFormat(fontSize: pointSize, verticalPosition: .superscript)
                let supStyle = WordRun(String(id), format: supFmt)
                    .renderStyle(inheriting: defaultStyle, resolvedStyles: resolvedStyles)
                runs.append(TextRun(String(id), style: supStyle))
            case .math(let math):
                var mathStyle = defaultStyle
                mathStyle.isItalic = true
                mathStyle.fonts = FontSet(
                    latin: "Cambria Math",
                    eastAsian: defaultStyle.fonts.eastAsian ?? "Cambria Math",
                    complexScript: "Cambria Math"
                )
                if math.isDisplay {
                    flushRuns()
                    if !line.elements.isEmpty { finishLine() }
                    var ts = WordTypesetter([TextRun(math.text, style: mathStyle)])
                    let piece = ts.take(width: max(1, usableWidth - line.left))
                    let frame = SlideFrame.pt(
                        x: max(0, (usableWidth - piece.width) / 2),
                        y: 0,
                        width: piece.width,
                        height: max(piece.height, pointSize * 1.35)
                    )
                    let body = TextBody(math.text, style: mathStyle, alignment: .center, insets: .zero)
                    var mathCol = WordColumn(height: frame.height.points)
                    mathCol.elements.append(.textBox(TextBox(body, frame: frame)))
                    lineColumns.append(mathCol)
                } else {
                    let parts = math.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                    for (idx, part) in parts.enumerated() {
                        if idx > 0 { flushRuns(); finishLine() }
                        if !part.isEmpty {
                            runs.append(TextRun(String(part), style: mathStyle))
                        }
                    }
                }
            case .ruby(let ruby):
                flushRuns()
                let baseStyle = WordRun(ruby.base, format: ruby.format)
                    .renderStyle(inheriting: defaultStyle, resolvedStyles: resolvedStyles)
                let baseFontSz = baseStyle.fontSize ?? pointSize
                let rtFontSz = ruby.phoneticFontSize ?? max(5.5, baseFontSz * 0.5)
                var rtStyle = baseStyle
                rtStyle.fontSize = rtFontSz

                var baseTs = WordTypesetter([TextRun(ruby.base, style: baseStyle)])
                let baseMeas = baseTs.take(width: 10_000)
                let rtMeas: (runs: [TextRun], width: Double, height: Double)
                if ruby.phonetic.isEmpty {
                    rtMeas = (runs: [], width: 0.0, height: 0.0)
                } else {
                    var rtTs = WordTypesetter([TextRun(ruby.phonetic, style: rtStyle)])
                    rtMeas = rtTs.take(width: 10_000)
                }
                let boxW = max(baseMeas.width, rtMeas.width)
                let rtH = ruby.phonetic.isEmpty ? 0.0 : max(rtMeas.height, rtFontSz * 1.15)
                let baseH = max(baseMeas.height, baseFontSz * 1.2)
                let totalH = rtH + baseH

                if line.advance > 0 && line.advance + boxW > usableWidth - line.left {
                    finishLine()
                }
                let startX = line.advance
                if !ruby.phonetic.isEmpty {
                    var rtBody = TextBody(ruby.phonetic, style: rtStyle, alignment: .center, insets: .zero)
                    rtBody.wrapsText = false
                    let rtFrame = SlideFrame.pt(x: startX, y: 0, width: boxW, height: rtH)
                    line.elements.append(.textBox(TextBox(rtBody, frame: rtFrame)))
                }
                var baseBody = TextBody(ruby.base, style: baseStyle, alignment: .center, insets: .zero)
                baseBody.wrapsText = false
                let baseFrame = SlideFrame.pt(x: startX, y: rtH, width: boxW, height: baseH)
                line.elements.append(.textBox(TextBox(baseBody, frame: baseFrame)))
                line.advance += boxW
                line.height = max(line.height, totalH)
                line.preserveInternalY = true
            case .image(let image):
                flushRuns()
                guard image.width.isFinite, image.height.isFinite, image.width > 0, image.height > 0 else { continue }
                switch image.placement {
                case .inline:
                    if line.advance > 0 && line.advance + image.width > usableWidth - line.left { finishLine() }
                    let factor = min(1, (usableWidth - line.left) / image.width, height / image.height)
                    let frame = SlideFrame.pt(
                        x: line.advance,
                        y: 0,
                        width: image.width * factor,
                        height: image.height * factor
                    )
                    line.append(
                        .picture(Picture(image.asset, frame: frame, placement: .stretch, altText: image.altText)),
                        frame: frame
                    )
                case .floating(let hOffset, let vOffset, let wrap):
                    let factor = min(1, width / image.width, height / image.height)
                    let picW = image.width * factor
                    let picH = image.height * factor
                    let picX = max(0, min(width - picW, hOffset))
                    let picY = max(0, vOffset)
                    let frame = SlideFrame.pt(x: picX, y: picY, width: picW, height: picH)
                    let picEl = SlideElement.picture(
                        Picture(image.asset, frame: frame, placement: .stretch, altText: image.altText)
                    )
                    if wrap == .behindText {
                        line.backgroundElements.append(picEl)
                    } else if wrap == .topAndBottom {
                        if !line.elements.isEmpty { finishLine() }
                        var floatCol = WordColumn(height: picH + 4)
                        floatCol.elements.append(picEl)
                        lineColumns.append(floatCol)
                    } else {
                        line.elements.append(picEl)
                        line.height = max(line.height, picY + picH)
                        line.preserveInternalY = true
                    }
                }
            case .shape(let wordShape):
                flushRuns()
                guard wordShape.width.isFinite, wordShape.height.isFinite,
                      wordShape.width > 0, wordShape.height > 0 else { continue }
                if line.advance > 0 && line.advance + wordShape.width > usableWidth - line.left { finishLine() }
                let factor = min(1, (usableWidth - line.left) / wordShape.width, height / wordShape.height)
                let frame = SlideFrame.pt(
                    x: line.advance,
                    y: 0,
                    width: wordShape.width * factor,
                    height: wordShape.height * factor
                )
                let fill: FillStyle = wordShape.fillColor.map { .solid(.hex($0)) } ?? .none
                let stroke: StrokeStyle? = wordShape.strokeColor.map {
                    StrokeStyle(
                        width: .pt(max(0.5, wordShape.strokeWidth)),
                        color: .hex($0),
                        dash: wordShape.isDashed ? .dash : .solid
                    )
                }
                var shapeCounters: [Int: [Int: Int]] = [:]
                let textParagraphs: [TextParagraph] = wordShape.textBlocks.compactMap { blk in
                    guard case .paragraph(let p) = blk else { return nil }
                    let pChain = resolvedStyles.inheritedStyle(for: p.style)
                        .map { resolvedStyles.styleChain(startingAt: $0.styleID) } ?? []
                    let pStyle = p.renderStyle(resolvedStyles: resolvedStyles, chain: pChain)
                    var tRuns: [TextRun] = []
                    if let list = p.list {
                        let mText = WordNumberingFormatter.formatMarker(
                            for: list,
                            numbering: numberingMap,
                            counters: &shapeCounters
                        ).marker
                        if !mText.isEmpty {
                            tRuns.append(TextRun("\(mText) ", style: pStyle))
                        }
                    } else {
                        shapeCounters[0] = nil
                    }
                    for item in flattenForRendering(p.content) {
                        switch item {
                        case .text(let r):
                            let rStyle = r.renderStyle(inheriting: pStyle, resolvedStyles: resolvedStyles)
                            tRuns.append(TextRun(r.text, style: rStyle, hyperlink: r.link.map { .url($0) }))
                        case .math(let m):
                            var mStyle = pStyle
                            mStyle.isItalic = true
                            tRuns.append(TextRun(m.text, style: mStyle))
                        case .ruby(let rb):
                            tRuns.append(TextRun(rb.base, style: pStyle))
                        case .lineBreak:
                            tRuns.append(.lineBreak)
                        default:
                            break
                        }
                    }
                    if tRuns.isEmpty {
                        tRuns = [TextRun(p.plainText, style: pStyle)]
                    }
                    let align: TextAlignment = switch p.alignment {
                    case .left: .leading
                    case .right: .trailing
                    case .justify: .justified
                    case .center, nil: .center
                    }
                    var paraStyle = ParagraphStyle(alignment: align)
                    paraStyle.isRightToLeft = p.isRightToLeft
                    return TextParagraph(runs: tRuns, style: paraStyle)
                }
                let anchor: VerticalTextAnchor = switch wordShape.verticalAlignment {
                case .top: .top
                case .center: .middle
                case .bottom: .bottom
                }
                let textBody: TextBody? = textParagraphs.isEmpty ? nil : TextBody(
                    paragraphs: textParagraphs,
                    insets: SlideInsets(
                        top: .pt(wordShape.padding.top),
                        leading: .pt(wordShape.padding.left),
                        bottom: .pt(wordShape.padding.bottom),
                        trailing: .pt(wordShape.padding.right)
                    ),
                    verticalAnchor: anchor
                )
                let autoShape = AutoShape(
                    wordShape.geometry,
                    customGeometry: wordShape.customGeometry,
                    frame: frame,
                    fill: fill,
                    stroke: stroke,
                    text: textBody,
                    rotation: .degrees(wordShape.rotationDegrees)
                )
                line.append(.shape(autoShape), frame: frame)
            case .chart(let wordChart):
                flushRuns()
                guard wordChart.width.isFinite, wordChart.height.isFinite,
                      wordChart.width > 0, wordChart.height > 0 else { continue }
                if !line.elements.isEmpty { finishLine() }
                let factor = min(1, (usableWidth - line.left) / wordChart.width, height / wordChart.height)
                let frame = SlideFrame.pt(
                    x: line.left,
                    y: 0,
                    width: wordChart.width * factor,
                    height: wordChart.height * factor
                )
                var chartCol = WordColumn(height: frame.height.points)
                chartCol.elements.append(.chart(ChartElement(wordChart.chart, frame: frame)))
                lineColumns.append(chartCol)
            case .preserved(let node):
                if !node.plainText.isEmpty {
                    runs.append(TextRun(node.plainText, style: defaultStyle))
                }
            case .field, .commentReference, .revision:
                break
            }
        }

        flushRuns()
        let endsWithBreak = paragraph.content.last == .pageBreak || paragraph.content.last == .columnBreak
        if !line.elements.isEmpty || (lineColumns.isEmpty && !endsWithBreak) {
            finishLine()
        }

        try emitParagraphLines(
            lineColumns,
            keepLines: effectiveKeepLines,
            shadingColor: effectiveShading,
            borders: effectiveBorders,
            width: usableWidth
        )

        let inheritedAfter = inheritedChain.compactMap(\.spacingAfter).last
        let fallbackAfter: Double = switch paragraph.style {
        case .heading: 0
        case .title: 4
        default: depth == 0 ? (resolvedStyles.defaultSpacingAfter ?? 8) : 0
        }
        spacing = max(0, paragraph.spacingAfter ?? inheritedAfter ?? fallbackAfter)
    }

    private func flattenForRendering(_ inlines: [WordInline]) -> [WordInline] {
        var result: [WordInline] = []
        for item in inlines {
            switch item {
            case .revision(let rev):
                if rev.type == .insertion {
                    result += flattenForRendering(rev.content)
                }
            case .field(let field):
                let tokenText: String
                switch field.kind {
                case .page:
                    tokenText = dynamicPageToken
                case .numPages:
                    tokenText = dynamicNumPagesToken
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

    private mutating func emitParagraphLines(
        _ lineColumns: [WordColumn],
        keepLines: Bool,
        shadingColor: String?,
        borders: WordBorders?,
        width: Double
    ) throws {
        guard !lineColumns.isEmpty else { return }

        let totalParaHeight = lineColumns.reduce(0.0) { $0 + $1.height }
        if keepLines && lineColumns.count > 1 && current.height > 0 {
            let available = height - reservedFootnoteHeight
            if current.height + spacing + totalParaHeight > available && totalParaHeight <= available {
                try nextColumn()
            }
        }

        let hasDecorations = shadingColor != nil || borders != nil
        if !hasDecorations {
            for col in lineColumns {
                try place(col)
            }
            return
        }

        var blockCol = WordColumn(height: totalParaHeight)
        if let shdHex = shadingColor {
            let bgFrame = SlideFrame.pt(x: 0, y: 0, width: width, height: max(1, totalParaHeight))
            blockCol.backgroundElements.append(
                .shape(AutoShape(.rectangle, frame: bgFrame, fill: .solid(.hex(shdHex)), stroke: nil))
            )
        }
        var yCursor = 0.0
        var blockFootnoteSet = Set<Int>()
        for col in lineColumns {
            blockCol.backgroundElements += col.backgroundTranslated(x: 0, y: yCursor)
            blockCol.elements += col.translated(x: 0, y: yCursor)
            for fnID in col.footnoteIDs where blockFootnoteSet.insert(fnID).inserted {
                blockCol.footnoteIDs.append(fnID)
            }
            yCursor += col.height
        }
        if let borders {
            Self.appendBorderShapesStatic(
                borders,
                rect: (x: 0, y: 0, w: width, h: max(1, totalParaHeight)),
                into: &blockCol.elements
            )
        }
        if totalParaHeight <= height - reservedFootnoteHeight {
            try place(blockCol)
        } else {
            for col in lineColumns {
                try place(col)
            }
        }
    }

    static func appendBorderShapesStatic(
        _ borders: WordBorders,
        rect: (x: Double, y: Double, w: Double, h: Double),
        into elements: inout [SlideElement]
    ) {
        func rule(_ border: WordBorder?, frame: SlideFrame) {
            guard let border, border.style != .none, border.widthPt > 0 else { return }
            let color: SlideColor = border.colorHex.map(SlideColor.hex) ?? .black
            elements.append(.shape(AutoShape(.rectangle, frame: frame, fill: .solid(color), stroke: nil)))
        }
        if let top = borders.top {
            let t = max(0.5, top.widthPt)
            rule(top, frame: .pt(x: rect.x, y: rect.y, width: rect.w, height: t))
        }
        if let bottom = borders.bottom {
            let t = max(0.5, bottom.widthPt)
            rule(bottom, frame: .pt(x: rect.x, y: max(rect.y, rect.y + rect.h - t), width: rect.w, height: t))
        }
        if let left = borders.left {
            let t = max(0.5, left.widthPt)
            rule(left, frame: .pt(x: rect.x, y: rect.y, width: t, height: rect.h))
        }
        if let right = borders.right {
            let t = max(0.5, right.widthPt)
            rule(right, frame: .pt(x: max(rect.x, rect.x + rect.w - t), y: rect.y, width: t, height: rect.h))
        }
    }
}

private struct WordLine {
    let left: Double
    var backgroundElements: [SlideElement] = []
    var elements: [SlideElement] = []
    var footnoteIDs: [Int] = []
    var advance = 0.0
    var height = 0.0
    var preserveInternalY = false

    mutating func append(_ element: SlideElement, frame: SlideFrame) {
        elements.append(element)
        advance += frame.width.points
        height = max(height, frame.height.points)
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
        let computedLineH: Double
        switch lineSpacingRule {
        case .multiple:
            computedLineH = max(height, textHeight * lineSpacing)
        case .exact:
            computedLineH = max(1, lineSpacing)
        case .atLeast:
            computedLineH = max(height, max(textHeight, lineSpacing))
        }
        let h = min(maxHeight, computedLineH)
        let padding = max(0, width - left - advance)
        let offset = alignment == .center ? padding / 2 : (alignment == .right ? padding : 0)
        var result = WordColumn(backgroundElements: backgroundElements, footnoteIDs: footnoteIDs, height: h)
        if let marker {
            let body = TextBody(marker, style: style, alignment: .trailing, insets: .zero)
            let frame = SlideFrame.pt(
                x: max(0, left - 36),
                y: h - textHeight,
                width: max(1, min(left, 36) - 4),
                height: textHeight
            )
            result.elements.append(.textBox(TextBox(body, frame: frame)))
        }
        for var element in elements {
            guard var box = element.frame else { continue }
            box.x += .pt(left + offset)
            if elements.count == 1, !preserveInternalY, case .textBox(var text) = element {
                box.height = .pt(h)
                text.text.paragraphs[0].style.isRightToLeft = isRightToLeft
                if alignment == .justify, justify {
                    box.width = .pt(width - left)
                    text.text.paragraphs[0].style.alignment = .distributed
                }
                element = .textBox(text)
            } else if !preserveInternalY {
                box.y = .pt(h - box.height.points)
            } else if h > height {
                box.y += .pt(h - height)
            }
            element.frame = box
            result.elements.append(element)
        }
        return result
    }
}

private extension WordParagraph {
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

        if let defFont = resolvedStyles.defaultFontName {
            base.fonts = FontSet(
                latin: defFont,
                eastAsian: resolvedStyles.defaultEastAsianFontName ?? defFont,
                complexScript: defFont
            )
        }
        for def in chain {
            if let sz = def.fontSize { base.fontSize = sz }
            if let b = def.bold { base.isBold = b }
            if let i = def.italic { base.isItalic = i }
            if let u = def.underline { base.isUnderlined = u }
            if let s = def.strikethrough { base.isStrikethrough = s }
            if let c = def.color { base.color = .hex(c) }
            if let hl = def.highlightColor { base.highlight = .hex(hl) }
            if let sp = def.characterSpacing { base.characterSpacingPoints = sp }
            if def.fontName != nil || def.eastAsianFontName != nil {
                let latin = def.fontName ?? base.fonts.latin
                let ea = def.eastAsianFontName ?? base.fonts.eastAsian ?? latin
                base.fonts = FontSet(latin: latin, eastAsian: ea, complexScript: latin)
            }
        }
        return base
    }
}

private extension WordRun {
    func renderStyle(inheriting paragraphBase: TextStyle, resolvedStyles: WordResolvedStyleSheet) -> TextStyle {
        var base = paragraphBase
        let charChain = format.styleID.map { resolvedStyles.styleChain(startingAt: $0) } ?? []
        var inheritedSmallCaps = false
        var inheritedAllCaps = false
        var inheritedVertPos: WordVerticalPosition?

        for def in charChain {
            if let sz = def.fontSize { base.fontSize = sz }
            if let b = def.bold { base.isBold = b }
            if let i = def.italic { base.isItalic = i }
            if let u = def.underline { base.isUnderlined = u }
            if let s = def.strikethrough { base.isStrikethrough = s }
            if let c = def.color { base.color = .hex(c) }
            if let hl = def.highlightColor { base.highlight = .hex(hl) }
            if let sp = def.characterSpacing { base.characterSpacingPoints = sp }
            if let sc = def.smallCaps { inheritedSmallCaps = sc }
            if let ac = def.allCaps { inheritedAllCaps = ac }
            if let vp = def.verticalPosition { inheritedVertPos = vp }
            if def.fontName != nil || def.eastAsianFontName != nil {
                let latin = def.fontName ?? base.fonts.latin
                let ea = def.eastAsianFontName ?? base.fonts.eastAsian ?? latin
                base.fonts = FontSet(latin: latin, eastAsian: ea, complexScript: latin)
            }
        }

        let f = format
        var size = min(1_638, max(1, f.fontSize ?? base.fontSize ?? 11))
        let isSmallCaps = f.smallCaps || inheritedSmallCaps
        let isAllCaps = f.allCaps || inheritedAllCaps
        if isSmallCaps && !isAllCaps {
            size = max(1, size * 0.85)
        }
        let vertPos = f.verticalPosition != .baseline ? f.verticalPosition : (inheritedVertPos ?? .baseline)
        let offset: Double? = switch vertPos {
        case .baseline: nil
        case .superscript: 35
        case .subscript: -20
        }
        let fonts: FontSet
        if f.fontName != nil || f.eastAsianFontName != nil {
            let latin = f.fontName ?? base.fonts.latin
            let ea = f.eastAsianFontName ?? latin ?? base.fonts.eastAsian
            fonts = FontSet(latin: latin, eastAsian: ea, complexScript: latin)
        } else {
            fonts = base.fonts
        }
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
}

/// Measure the entire run sequence together so line breaks can cross formatting boundaries.
private struct WordTypesetter {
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
        "ー", "ｰ", "々", "〻", "ゝ", "ゞ", "ヽ", "ヾ", "‐", "゠", "–", "〜", "～",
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
                    // CJK Kinsoku shori: avoid starting next line with prohibited punctuation/small kana,
                    // or ending current line with an opening bracket / currency symbol.
                    let nextCh = characters[charCursor + charCount]
                    let prevCh = characters[charCursor + charCount - 1]
                    if charCount > 1 && (Self.lineStartProhibited.contains(nextCh) || Self.lineEndProhibited.contains(prevCh)) {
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
            if ch.isWhitespace {
                lastSpaceSlot = (charCount, cumulativeAdvance)
            }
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
        let advance = cumulativeAdvance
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
}

// MARK: - Table Layout

private extension WordFlow {
    private struct ActiveMergedStyle {
        let fill: FillStyle
        let left: WordBorder?
        let right: WordBorder?
        let bottom: WordBorder?
    }

    private struct MergedPageOrigin {
        let bgElementIndex: Int?
        let leftBorderIndex: Int?
        let rightBorderIndex: Int?
        let bottomBorderIndex: Int?
    }

    mutating func compose(_ table: WordTable) throws {
        let maxColumns = 256
        var count = table.columnWidths.count
        for row in table.rows {
            var columns = 0
            for cell in row.cells {
                guard cell.columnSpan > 0, cell.columnSpan <= maxColumns - columns else {
                    throw OfficeExportError.sceneTooComplex
                }
                columns += cell.columnSpan
            }
            count = max(count, columns)
        }
        guard count > 0 else { return }
        guard count <= maxColumns, height > 8 else { throw OfficeExportError.sceneTooComplex }
        let explicit = table.columnWidths
        let valid = explicit.count == count && explicit.allSatisfy { $0.isFinite && $0 > 0 }
        let total = valid ? explicit.reduce(0, +) : 0
        let factor = total > 0 ? min(1, width / total) : 1
        let widths = valid && total.isFinite
            ? explicit.map { $0 * factor }
            : Array(repeating: width / Double(count), count: count)

        let defaultPad = table.cellPadding ?? WordCellPadding(top: 3, bottom: 3, left: 4, right: 4)
        var headers = WordColumn()
        var heading = true
        var activeMerges: [Int: ActiveMergedStyle] = [:]
        var mergeOrigins: [Int: MergedPageOrigin] = [:]

        let defaultGridBorder = table.hasBorders ? WordBorder(style: .single, widthPt: 0.5, colorHex: nil) : nil
        let outerTop = table.borders?.top ?? defaultGridBorder
        let outerBottom = table.borders?.bottom ?? defaultGridBorder
        let outerLeft = table.borders?.left ?? defaultGridBorder
        let outerRight = table.borders?.right ?? defaultGridBorder
        let insideH = table.borders?.insideHorizontal ?? defaultGridBorder
        let insideV = table.borders?.insideVertical ?? defaultGridBorder

        let totalRows = table.rows.count
        for (rowIdx, row) in table.rows.enumerated() {
            let isLastRow = rowIdx == totalRows - 1
            if !row.isHeader { heading = false }
            let effectiveHeaderH = headers.height < height * 0.65 ? headers.height : 0
            let available = max(12, height - effectiveHeaderH)

            struct CellLayoutSlice {
                let index: Int
                let colEnd: Int
                let x: Double
                let width: Double
                let pad: WordCellPadding
                let vAlign: WordVerticalAlignment
                let textDir: WordTextDirection?
                let fill: FillStyle
                let resolvedBorders: WordBorders
                let columns: [WordColumn]
            }

            var cells: [CellLayoutSlice] = []
            var position = 0
            var x = 0.0
            let cellComposeLimit = row.cantSplit ? max(available, 4_000) : available

            for cell in row.cells {
                let spanCols = max(1, cell.columnSpan)
                let colEnd = min(count, position + spanCols)
                let span = widths[position..<colEnd].reduce(0, +)
                let pad = cell.padding ?? defaultPad
                let hPad = pad.left + pad.right
                let vPad = pad.top + pad.bottom
                let effectiveDir = cell.textDirection ?? defaultCellTextDirection
                let isVertCell = effectiveDir == .topToBottomRightToLeft || effectiveDir == .bottomToTopLeftToRight

                var flow = WordFlow(
                    width: isVertCell ? max(2, available - vPad) : max(1, span - hPad),
                    fullPageTextWidth: fullPageTextWidth,
                    height: isVertCell ? max(1, span - hPad) : max(2, cellComposeLimit - vPad),
                    depth: depth + 1,
                    resolvedStyles: resolvedStyles,
                    numberingMap: numberingMap,
                    defaultCellTextDirection: effectiveDir,
                    fieldContext: fieldContext
                )
                if cell.verticalMerge != .continue {
                    try flow.compose(cell.blocks)
                }

                let fill: FillStyle = cell.backgroundColor.map { .solid(.hex($0)) }
                    ?? (cell.verticalMerge == .continue ? activeMerges[position]?.fill : nil) ?? .none

                let defaultTop = rowIdx == 0 ? outerTop : insideH
                let defaultBottom = isLastRow ? outerBottom : insideH
                let defaultLeft = position == 0 ? outerLeft : insideV
                let defaultRight = colEnd == count ? outerRight : insideV

                let resolvedBorders: WordBorders
                if cell.verticalMerge == .continue, let inherited = activeMerges[position] {
                    resolvedBorders = WordBorders(
                        top: cell.borders?.top ?? insideH,
                        bottom: cell.borders?.bottom ?? inherited.bottom ?? defaultBottom,
                        left: cell.borders?.left ?? inherited.left ?? defaultLeft,
                        right: cell.borders?.right ?? inherited.right ?? defaultRight
                    )
                } else if let explicit = cell.borders, table.borders == nil {
                    resolvedBorders = explicit
                } else {
                    resolvedBorders = WordBorders(
                        top: cell.borders?.top ?? defaultTop,
                        bottom: cell.borders?.bottom ?? defaultBottom,
                        left: cell.borders?.left ?? defaultLeft,
                        right: cell.borders?.right ?? defaultRight
                    )
                }

                if cell.verticalMerge == .restart {
                    activeMerges[position] = ActiveMergedStyle(
                        fill: fill,
                        left: resolvedBorders.left,
                        right: resolvedBorders.right,
                        bottom: resolvedBorders.bottom
                    )
                } else if cell.verticalMerge == nil {
                    activeMerges[position] = nil
                }

                var builtCols = flow.completed + [flow.current]
                if isVertCell {
                    builtCols = Self.applyVerticalTextDirection(
                        to: builtCols,
                        direction: effectiveDir == .bottomToTopLeftToRight ? .rotate270 : .eastAsianVertical
                    )
                }

                cells.append(CellLayoutSlice(
                    index: position,
                    colEnd: colEnd,
                    x: x,
                    width: span,
                    pad: pad,
                    vAlign: cell.verticalAlignment ?? .top,
                    textDir: effectiveDir,
                    fill: fill,
                    resolvedBorders: resolvedBorders,
                    columns: builtCols
                ))
                x += span
                position = colEnd
            }

            // Re-flow if a `cantSplit` row actually exceeds an entire blank page so it splits rather than clips
            if row.cantSplit {
                let singleChunkH = cells.compactMap { slice -> Double? in
                    guard let first = slice.columns.first else { return nil }
                    return first.height + slice.pad.top + slice.pad.bottom
                }.max() ?? 0
                if singleChunkH > available {
                    var reflowedCells: [CellLayoutSlice] = []
                    for (slice, model) in zip(cells, row.cells) {
                        var subFlow = WordFlow(
                            width: max(1, slice.width - slice.pad.left - slice.pad.right),
                            fullPageTextWidth: fullPageTextWidth,
                            height: max(2, available - slice.pad.top - slice.pad.bottom),
                            depth: depth + 1,
                            resolvedStyles: resolvedStyles,
                            numberingMap: numberingMap,
                            defaultCellTextDirection: slice.textDir,
                            fieldContext: fieldContext
                        )
                        if model.verticalMerge != .continue { try subFlow.compose(model.blocks) }
                        reflowedCells.append(CellLayoutSlice(
                            index: slice.index, colEnd: slice.colEnd, x: slice.x, width: slice.width,
                            pad: slice.pad, vAlign: slice.vAlign, textDir: slice.textDir,
                            fill: slice.fill, resolvedBorders: slice.resolvedBorders,
                            columns: subFlow.completed + [subFlow.current]
                        ))
                    }
                    cells = reflowedCells
                }
            }

            let chunks = max(1, cells.map { $0.columns.count }.max() ?? 0)
            for chunkIdx in 0..<chunks {
                let tallest = cells.compactMap { slice -> Double? in
                    guard slice.columns.indices.contains(chunkIdx) else { return nil }
                    return slice.columns[chunkIdx].height + slice.pad.top + slice.pad.bottom
                }.max() ?? 0
                let minRowH = row.height ?? 17
                let computedH = row.isExactHeight && row.height != nil ? minRowH : max(minRowH, tallest)
                let rowHeight = min(available, computedH)

                let pageLimit = max(16, height - reservedFootnoteHeight)
                if current.height > 0, current.height + spacing + rowHeight > pageLimit {
                    try nextColumn()
                    mergeOrigins.removeAll()
                    if effectiveHeaderH > 0 { try place(headers) }
                }

                var fragment = WordColumn(height: rowHeight)
                let baseCount = current.elements.count

                for (cell, model) in zip(cells, row.cells) {
                    if model.verticalMerge == .continue,
                       chunkIdx == 0,
                       let origin = mergeOrigins[cell.index] {
                        var extended = false
                        if let bgIdx = origin.bgElementIndex,
                           current.elements.indices.contains(bgIdx),
                           var frame = current.elements[bgIdx].frame {
                            frame.height += .pt(rowHeight)
                            current.elements[bgIdx].frame = frame
                            extended = true
                        }
                        if let lIdx = origin.leftBorderIndex,
                           current.elements.indices.contains(lIdx),
                           var frame = current.elements[lIdx].frame {
                            frame.height += .pt(rowHeight)
                            current.elements[lIdx].frame = frame
                            extended = true
                        }
                        if let rIdx = origin.rightBorderIndex,
                           current.elements.indices.contains(rIdx),
                           var frame = current.elements[rIdx].frame {
                            frame.height += .pt(rowHeight)
                            current.elements[rIdx].frame = frame
                            extended = true
                        }
                        if let bIdx = origin.bottomBorderIndex,
                           current.elements.indices.contains(bIdx),
                           var frame = current.elements[bIdx].frame {
                            frame.y += .pt(rowHeight)
                            current.elements[bIdx].frame = frame
                            extended = true
                        }
                        if extended { continue }
                    }

                    let bdrs = cell.resolvedBorders
                    func borderStroke(_ border: WordBorder?) -> StrokeStyle? {
                        guard let border, border.style != .none, border.widthPt > 0 else { return nil }
                        let dash: LineDash = switch border.style {
                        case .dashed: .dash
                        case .dotted: .dot
                        default: .solid
                        }
                        return StrokeStyle(
                            width: .pt(max(0.5, border.widthPt)),
                            color: border.colorHex.map(SlideColor.hex) ?? .black,
                            dash: dash
                        )
                    }
                    let topS = borderStroke(bdrs.top)
                    let bottomS = borderStroke(bdrs.bottom)
                    let leftS = borderStroke(bdrs.left)
                    let rightS = borderStroke(bdrs.right)
                    let isUniformBorder = topS == bottomS && bottomS == leftS && leftS == rightS

                    let bgFrame = SlideFrame.pt(x: cell.x, y: 0, width: cell.width, height: rowHeight)
                    var bgIdx: Int?
                    if isUniformBorder {
                        if cell.fill != .none || topS != nil {
                            bgIdx = baseCount + fragment.elements.count
                            fragment.elements.append(.shape(AutoShape(
                                .rectangle, frame: bgFrame, fill: cell.fill, stroke: topS
                            )))
                        }
                    } else if cell.fill != .none {
                        bgIdx = baseCount + fragment.elements.count
                        fragment.elements.append(.shape(AutoShape(
                            .rectangle, frame: bgFrame, fill: cell.fill, stroke: nil
                        )))
                    }

                    if cell.columns.indices.contains(chunkIdx) {
                        let contentCol = cell.columns[chunkIdx]
                        let extraV = max(0, rowHeight - cell.pad.top - cell.pad.bottom - contentCol.height)
                        let yInset: Double = switch cell.vAlign {
                        case .top: cell.pad.top
                        case .center: cell.pad.top + extraV / 2
                        case .bottom: cell.pad.top + extraV
                        }
                        fragment.elements += contentCol.translated(x: cell.x + cell.pad.left, y: yInset)
                    }

                    var leftIdx: Int?
                    var rightIdx: Int?
                    var bottomIdx: Int?

                    if !isUniformBorder {
                        if let s = topS {
                            fragment.elements.append(.connector(Connector(
                                frame: .pt(x: cell.x, y: 0, width: cell.width, height: 0),
                                stroke: s
                            )))
                        }
                        if let s = bottomS {
                            bottomIdx = baseCount + fragment.elements.count
                            fragment.elements.append(.connector(Connector(
                                frame: .pt(x: cell.x, y: rowHeight, width: cell.width, height: 0),
                                stroke: s
                            )))
                        }
                        if let s = leftS {
                            leftIdx = baseCount + fragment.elements.count
                            fragment.elements.append(.connector(Connector(
                                frame: .pt(x: cell.x, y: 0, width: 0, height: rowHeight),
                                stroke: s
                            )))
                        }
                        if let s = rightS {
                            rightIdx = baseCount + fragment.elements.count
                            fragment.elements.append(.connector(Connector(
                                frame: .pt(x: cell.x + cell.width, y: 0, width: 0, height: rowHeight),
                                stroke: s
                            )))
                        }
                    }

                    if model.verticalMerge != nil {
                        mergeOrigins[cell.index] = MergedPageOrigin(
                            bgElementIndex: bgIdx,
                            leftBorderIndex: leftIdx,
                            rightBorderIndex: rightIdx,
                            bottomBorderIndex: bottomIdx
                        )
                    } else {
                        mergeOrigins[cell.index] = nil
                    }
                }

                try place(fragment)
                if heading && headers.height + rowHeight < height * 0.65 {
                    headers.elements += fragment.translated(x: 0, y: headers.height)
                    headers.height += rowHeight
                }
            }
        }
        spacing = 6
    }

    private static func applyVerticalTextDirection(
        to columns: [WordColumn],
        direction: TextDirection
    ) -> [WordColumn] {
        columns.map { col in
            var copy = col
            copy.elements = col.elements.map { el in
                guard case .textBox(var box) = el else { return el }
                box.text.direction = direction
                return .textBox(box)
            }
            return copy
        }
    }
}
