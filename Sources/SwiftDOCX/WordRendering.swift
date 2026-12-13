import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
#if canImport(CoreText)
import CoreText
#endif

extension WordDocument: PaginatedDocument {
    /// Paginate the document across all sections, headers/footers, columns, notes, and dynamic fields.
    /// Two-pass layout resolves `PAGE`, `NUMPAGES`, and `TOC` fields accurately.
    public func renderedPages() throws -> [OfficePage] {
        let allSections = sections
        guard !allSections.isEmpty else { return [] }

        let needsTwoPass = Self.containsDynamicFields(in: allSections)
        if !needsTwoPass {
            return try paginate(sections: allSections, knownTotalPages: nil, knownHeadings: []).pages
        }

        let firstPass = try paginate(sections: allSections, knownTotalPages: nil, knownHeadings: [])
        let secondPass = try paginate(
            sections: allSections,
            knownTotalPages: firstPass.pages.count,
            knownHeadings: firstPass.headings
        )
        return secondPass.pages
    }

    private struct HeadingRecord {
        let level: Int
        let title: String
        let displayPage: Int
    }

    private struct PaginationOutput {
        let pages: [OfficePage]
        let headings: [HeadingRecord]
    }

    private static func containsDynamicFields(in sections: [WordSection]) -> Bool {
        func checkBlocks(_ blocks: [WordBlock]?) -> Bool {
            guard let blocks else { return false }
            for block in blocks {
                switch block {
                case .pageBreak:
                    continue
                case .paragraph(let para):
                    if checkInlines(para.content) { return true }
                case .table(let tbl):
                    for row in tbl.rows {
                        for cell in row.cells where checkBlocks(cell.blocks) { return true }
                    }
                }
            }
            return false
        }

        func checkInlines(_ inlines: [WordInline]) -> Bool {
            for item in inlines {
                switch item {
                case .field(let f):
                    switch f.kind {
                    case .page, .numPages, .toc: return true
                    default: break
                    }
                case .revision(let rev):
                    if checkInlines(rev.content) { return true }
                case .shape(let s):
                    if checkBlocks(s.textBlocks) { return true }
                default:
                    break
                }
            }
            return false
        }

        for sec in sections {
            if checkBlocks(sec.blocks)
                || checkBlocks(sec.header) || checkBlocks(sec.footer)
                || checkBlocks(sec.firstPageHeader) || checkBlocks(sec.firstPageFooter)
                || checkBlocks(sec.evenPageHeader) || checkBlocks(sec.evenPageFooter) {
                return true
            }
        }
        return false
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

        var inheritedDefaultHeader: [WordBlock]?
        var inheritedFirstHeader: [WordBlock]?
        var inheritedEvenHeader: [WordBlock]?
        var inheritedDefaultFooter: [WordBlock]?
        var inheritedFirstFooter: [WordBlock]?
        var inheritedEvenFooter: [WordBlock]?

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

            if let explicitStart = section.pageNumberStart {
                displayPage = explicitStart
            } else if secIdx > 0 {
                if section.breakType == .evenPage && displayPage % 2 != 0 {
                    displayPage += 1
                } else if section.breakType == .oddPage && displayPage % 2 == 0 {
                    displayPage += 1
                }
            }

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
                var flow = WordFlow(
                    width: setup.textWidth,
                    height: setup.height,
                    resolvedStyles: resolvedStyles,
                    fieldContext: WordFieldRenderContext(
                        displayPage: pageNum,
                        totalPages: knownTotalPages,
                        headings: knownHeadings.map { ($0.level, $0.title, $0.displayPage) }
                    )
                )
                try flow.compose(blocks ?? [])
                guard flow.completed.isEmpty else { throw OfficeExportError.invalidPageSize }
                return flow.current
            }

            // Measure baseline top/bottom bounds for body flow
            let sampleTop = try composeMargin(selectHeader(isFirstInSection: true, pageNum: displayPage), pageNum: displayPage)
            let sampleDefaultTop = try composeMargin(selectHeader(isFirstInSection: false, pageNum: displayPage + 1), pageNum: displayPage + 1)
            let sampleBottom = try composeMargin(selectFooter(isFirstInSection: true, pageNum: displayPage), pageNum: displayPage)
            let sampleDefaultBottom = try composeMargin(selectFooter(isFirstInSection: false, pageNum: displayPage + 1), pageNum: displayPage + 1)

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

            var flow = WordFlow(
                width: colWidth,
                height: bodyEnd - bodyStart,
                resolvedStyles: resolvedStyles,
                footnotesByID: footnotesByID,
                fieldContext: WordFieldRenderContext(
                    displayPage: displayPage,
                    totalPages: knownTotalPages,
                    headings: knownHeadings.map { ($0.level, $0.title, $0.displayPage) },
                    columnsPerPage: colsCount
                )
            )
            try flow.compose(sectionBlocks)

            let allColumns = flow.completed + [flow.current]
            for h in flow.recordedHeadings {
                let pageOffset = h.columnIndex / colsCount
                collectedHeadings.append(HeadingRecord(
                    level: h.level,
                    title: h.title,
                    displayPage: displayPage + pageOffset
                ))
            }

            let size = SlideSize.pt(width: setup.width, height: setup.height)
            var colCursor = 0
            var pageInSection = 0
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

                var bodyBackground: [SlideElement] = []
                var bodyForeground: [SlideElement] = []
                var referencedFootnotes: [Int] = []

                for (cIdx, col) in pageCols.enumerated() {
                    let colX = m.left + Double(cIdx) * (colWidth + colGap)
                    let reevaluated = col.resolvingDynamicPageNumbers(
                        displayPage: currentDisplayPage,
                        totalPages: knownTotalPages
                    )
                    bodyBackground += reevaluated.backgroundTranslated(x: colX, y: pageStart)
                    bodyForeground += reevaluated.translated(x: colX, y: pageStart)
                    for fnID in reevaluated.footnoteIDs where !referencedFootnotes.contains(fnID) {
                        referencedFootnotes.append(fnID)
                    }
                }

                var footnoteElements: [SlideElement] = []
                if !referencedFootnotes.isEmpty {
                    let fnCol = try composeFootnotes(
                        ids: referencedFootnotes,
                        footnotesByID: footnotesByID,
                        width: setup.textWidth,
                        maxHeight: max(36, (bodyEnd - pageStart) * 0.4),
                        displayPage: currentDisplayPage,
                        totalPages: knownTotalPages
                    )
                    if fnCol.height > 0 {
                        let fnY = max(pageStart, bodyEnd - fnCol.height)
                        footnoteElements = fnCol.translated(x: m.left, y: fnY)
                    }
                }

                let combined = bodyBackground + headerElements + bodyForeground + footnoteElements + footerElements
                remainingBudget -= combined.count
                guard remainingBudget >= 0 else { throw OfficeExportError.sceneTooComplex }
                builtPages.append(OfficePage(size: size, elements: combined))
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
                let entryPara = WordParagraph(
                    content: [
                        .text(WordRun(item.title)),
                        .tab,
                        .text(WordRun(String(item.displayPage)))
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
            height: maxHeight,
            resolvedStyles: resolvedStyles,
            fieldContext: WordFieldRenderContext(displayPage: displayPage, totalPages: totalPages, headings: [])
        )
        let sepFrame = SlideFrame.pt(x: 0, y: 2, width: min(144, width * 0.35), height: 0.6)
        flow.current.elements.append(.shape(AutoShape(.rectangle, frame: sepFrame, fill: .solid(.rgb(100, 100, 100)), stroke: nil)))
        flow.current.height = 6
        try flow.compose(blocks)
        return flow.current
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

/// Coordinates are local to a body column, header, footer, or table cell.
private struct WordFlow {
    let width: Double
    let height: Double
    var depth = 0
    var resolvedStyles = WordResolvedStyleSheet()
    var footnotesByID: [Int: WordNote] = [:]
    var fieldContext = WordFieldRenderContext()

    var completed: [WordColumn] = []
    var completedElementCount = 0
    var current = WordColumn()
    var spacing = 0.0
    var counters: [Int: [Int: Int]] = [:]
    var recordedHeadings: [(level: Int, title: String, columnIndex: Int)] = []

    mutating func compose(_ blocks: [WordBlock]) throws {
        guard depth < SecurityLimits.standard.maxXMLDepth else { throw OfficeExportError.sceneTooComplex }
        for (idx, block) in blocks.enumerated() {
            switch block {
            case .pageBreak:
                try nextPage()
            case .paragraph(let paragraph):
                let nextBlock = (idx + 1 < blocks.count) ? blocks[idx + 1] : nil
                try compose(paragraph, nextBlock: nextBlock)
            case .table(let table):
                try compose(table)
            }
        }
    }

    mutating func nextPage() throws {
        guard completed.count + 1 < SecurityLimits.standard.maxSlideCount * max(1, fieldContext.columnsPerPage) else {
            throw OfficeExportError.sceneTooComplex
        }
        completedElementCount += current.elements.count + current.backgroundElements.count
        completed.append(current)
        current = WordColumn()
        spacing = 0
    }

    private var reservedFootnoteHeight: Double {
        guard depth == 0, !current.footnoteIDs.isEmpty, !footnotesByID.isEmpty else { return 0 }
        var est = 10.0
        for id in current.footnoteIDs {
            if let note = footnotesByID[id] {
                let chars = max(20, WordPlainText.blocks(note.blocks).count)
                let lines = max(1, Int(ceil(Double(chars) / max(15.0, width / 5.5))))
                est += Double(lines) * 12.5 + 3.0
            }
        }
        return min(height * 0.4, est)
    }

    mutating func place(_ column: WordColumn) throws {
        let previousFootnotes = current.footnoteIDs
        for fnID in column.footnoteIDs where !current.footnoteIDs.contains(fnID) {
            current.footnoteIDs.append(fnID)
        }
        let effectiveLimit = max(16, height - reservedFootnoteHeight)
        if current.height > 0, current.height + spacing + column.height > effectiveLimit {
            current.footnoteIDs = previousFootnotes
            try nextPage()
            for fnID in column.footnoteIDs where !current.footnoteIDs.contains(fnID) {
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

    mutating func marker(for list: WordListItem?) -> String? {
        guard let list else {
            counters[0] = nil
            return nil
        }
        guard list.kind == .numbered else { return "•" }
        let key = list.numberingID ?? 0
        let level = min(8, max(0, list.level))
        var levels = (counters[key] ?? [:]).filter { $0.key <= level }
        levels[level, default: 0] += 1
        counters[key] = levels
        return "\(levels[level] ?? 1)."
    }

    mutating func compose(_ paragraph: WordParagraph, nextBlock: WordBlock? = nil) throws {
        if paragraph.pageBreakBefore && current.height > 0 {
            try nextPage()
        }

        let inheritedChain = resolvedStyles.inheritedStyle(for: paragraph.style)
            .map { resolvedStyles.styleChain(startingAt: $0.styleID) } ?? []
        let defaultStyle = paragraph.renderStyle(resolvedStyles: resolvedStyles, chain: inheritedChain)
        let pointSize = defaultStyle.fontSize ?? 11
        let effectiveAlignment = paragraph.alignment ?? inheritedChain.compactMap(\.alignment).last

        let rawLineSpacing = paragraph.lineSpacing
            ?? inheritedChain.compactMap(\.lineSpacing).last
            ?? resolvedStyles.defaultLineSpacing
            ?? 1.08
        let lineSpacingRule = paragraph.lineSpacingRule ?? .multiple
        let lineSpacing = lineSpacingRule == .multiple ? min(10, max(0.5, rawLineSpacing)) : rawLineSpacing

        let marker = marker(for: paragraph.list)
        let listIndent = paragraph.list.map { 18.0 * Double(1 + min(8, max(0, $0.level))) } ?? 0
        let rawLeft = paragraph.indentLeft ?? inheritedChain.compactMap(\.indentLeft).last ?? listIndent
        let rightIndent = max(0, min(width * 0.6, paragraph.indentRight ?? 0))
        let usableWidth = max(12, width - rightIndent)
        let indent = min(usableWidth - 1, max(0, rawLeft))
        let rawFirst = paragraph.firstLineIndent ?? inheritedChain.compactMap(\.firstLineIndent).last ?? 0
        let first = min(usableWidth - 1, max(0, indent + (marker == nil ? rawFirst : 0)))

        let isHeading: Bool
        let headingLvl: Int?
        switch paragraph.style {
        case .heading(let lvl):
            isHeading = true
            headingLvl = min(max(lvl, 1), 9)
        case .title:
            isHeading = true
            headingLvl = nil
        default:
            isHeading = defaultStyle.isBold == true
            headingLvl = nil
        }

        let inheritedBefore = inheritedChain.compactMap(\.spacingBefore).last
        if current.height > 0 {
            spacing = max(spacing, paragraph.spacingBefore ?? inheritedBefore ?? (isHeading ? 12 : 0))
            let keepWithNextExtra = (paragraph.keepNext && nextBlock != nil) ? 28.0 : 0.0
            if (isHeading || paragraph.keepNext)
                && current.height + spacing + pointSize * 1.3 + 18 + keepWithNextExtra > height - reservedFootnoteHeight {
                try nextPage()
            }
        }

        if let headingLvl, depth == 0 {
            let text = paragraph.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                recordedHeadings.append((level: headingLvl, title: text, columnIndex: completed.count))
            }
        }

        var lineColumns: [WordColumn] = []
        var line = WordLine(left: first)
        var firstLine = true

        func finishLine(justified: Bool = false) {
            let column = line.column(
                width: usableWidth,
                maxHeight: height,
                alignment: effectiveAlignment,
                justify: justified,
                style: defaultStyle,
                lineSpacing: lineSpacing,
                lineSpacingRule: lineSpacingRule,
                marker: firstLine ? marker : nil
            )
            lineColumns.append(column)
            line = WordLine(left: indent)
            firstLine = false
        }

        var runs: [TextRun] = []
        func flushRuns() {
            guard !runs.isEmpty else { return }
            var text = WordTypesetter(runs)
            while !text.finished {
                let space = usableWidth - line.left - line.advance
                if space < 1 && !line.elements.isEmpty { finishLine(); continue }
                let piece = text.take(width: max(1, space))
                let natural = min(height, max(piece.height, 1))
                let frame = SlideFrame.pt(x: line.advance, y: 0, width: piece.width, height: natural)
                var body = TextBody(paragraphs: [TextParagraph(runs: piece.runs)], insets: .zero, wrapsText: false)
                if piece.height > height { body.autofit = .shrinkText() }
                line.append(.textBox(TextBox(body, frame: frame)), frame: frame)
                if !text.finished { finishLine(justified: true) }
            }
            runs.removeAll(keepingCapacity: true)
        }

        let flattenedInlines = flattenForRendering(paragraph.content)
        for inline in flattenedInlines {
            switch inline {
            case .text(let run):
                let style = run.renderStyle(inheriting: defaultStyle)
                let transformedText: String
                if run.format.allCaps || run.format.smallCaps {
                    transformedText = run.text.uppercased()
                } else {
                    transformedText = run.text
                }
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
                    if let stop = paragraph.tabStops.first(where: { $0.positionPt > currentX + 2 }) {
                        let tabWidth = min(usableWidth - currentX, max(4, stop.positionPt - currentX))
                        let textH = (defaultStyle.fontSize ?? 11) * 1.2
                        let tabFrame = SlideFrame.pt(x: line.advance, y: 0, width: tabWidth, height: textH)
                        if stop.leader != .none {
                            let leaderChar: String = switch stop.leader {
                            case .dot: "."
                            case .hyphen: "-"
                            case .underscore: "_"
                            case .none: " "
                            }
                            let charWidth = max(2.5, (defaultStyle.fontSize ?? 11) * 0.32)
                            let count = max(1, Int((tabWidth - 4) / charWidth))
                            var leaderBody = TextBody(
                                String(repeating: leaderChar, count: count),
                                style: defaultStyle,
                                insets: .zero
                            )
                            leaderBody.wrapsText = false
                            line.append(.textBox(TextBox(leaderBody, frame: tabFrame)), frame: tabFrame)
                        } else {
                            line.advance += tabWidth
                        }
                    } else {
                        runs.append(TextRun("\t", style: defaultStyle))
                    }
                }
            case .lineBreak:
                flushRuns()
                finishLine()
            case .pageBreak:
                flushRuns()
                if !line.elements.isEmpty { finishLine() }
                try emitParagraphLines(lineColumns, paragraph: paragraph, width: usableWidth)
                lineColumns.removeAll()
                try nextPage()
            case .footnoteReference(let id):
                var supFmt = WordRunFormat(fontSize: pointSize, verticalPosition: .superscript)
                supFmt.color = "333333"
                let supStyle = WordRun(String(id), format: supFmt).renderStyle(inheriting: defaultStyle)
                runs.append(TextRun(String(id), style: supStyle))
                line.footnoteIDs.append(id)
            case .endnoteReference(let id):
                let supFmt = WordRunFormat(fontSize: pointSize, verticalPosition: .superscript)
                let supStyle = WordRun(String(id), format: supFmt).renderStyle(inheriting: defaultStyle)
                runs.append(TextRun(String(id), style: supStyle))
            case .ruby(let ruby):
                flushRuns()
                let baseStyle = WordRun(ruby.base, format: ruby.format).renderStyle(inheriting: defaultStyle)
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
                    let frame = SlideFrame.pt(x: line.advance, y: 0, width: image.width * factor, height: image.height * factor)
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
                let textParagraphs: [TextParagraph] = wordShape.textBlocks.compactMap { blk in
                    guard case .paragraph(let p) = blk else { return nil }
                    let pStyle = p.renderStyle(resolvedStyles: resolvedStyles, chain: [])
                    var tPara = TextParagraph(
                        runs: [TextRun(p.plainText, style: pStyle)],
                        style: ParagraphStyle(alignment: .center)
                    )
                    if p.alignment == .left { tPara.style.alignment = .leading }
                    if p.alignment == .right { tPara.style.alignment = .trailing }
                    return tPara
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
            case .field, .commentReference, .revision:
                break
            }
        }

        flushRuns()
        if !line.elements.isEmpty || (lineColumns.isEmpty && paragraph.content.last != .pageBreak) {
            finishLine()
        }

        try emitParagraphLines(lineColumns, paragraph: paragraph, width: usableWidth)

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
        paragraph: WordParagraph,
        width: Double
    ) throws {
        guard !lineColumns.isEmpty else { return }

        let totalParaHeight = lineColumns.reduce(0.0) { $0 + $1.height }
        if paragraph.keepLines && lineColumns.count > 1 && current.height > 0 {
            let available = height - reservedFootnoteHeight
            if current.height + spacing + totalParaHeight > available && totalParaHeight <= available {
                try nextPage()
            }
        }

        let hasDecorations = paragraph.shadingColor != nil || paragraph.borders != nil
        if !hasDecorations {
            for col in lineColumns {
                try place(col)
            }
            return
        }

        // Group decorated paragraph lines into a single decorated block if it fits, or decorate per line
        var blockCol = WordColumn(height: totalParaHeight)
        if let shdHex = paragraph.shadingColor {
            let bgFrame = SlideFrame.pt(x: 0, y: 0, width: width, height: max(1, totalParaHeight))
            blockCol.backgroundElements.append(
                .shape(AutoShape(.rectangle, frame: bgFrame, fill: .solid(.hex(shdHex)), stroke: nil))
            )
        }
        var yCursor = 0.0
        for col in lineColumns {
            blockCol.backgroundElements += col.backgroundTranslated(x: 0, y: yCursor)
            blockCol.elements += col.translated(x: 0, y: yCursor)
            for fnID in col.footnoteIDs where !blockCol.footnoteIDs.contains(fnID) {
                blockCol.footnoteIDs.append(fnID)
            }
            yCursor += col.height
        }
        if let borders = paragraph.borders {
            appendBorderShapes(borders, rect: (x: 0, y: 0, w: width, h: max(1, totalParaHeight)), into: &blockCol.elements)
        }
        if totalParaHeight <= height - reservedFootnoteHeight {
            try place(blockCol)
        } else {
            for col in lineColumns {
                try place(col)
            }
        }
    }

    fileprivate func appendBorderShapes(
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
                x: max(0, left - 32),
                y: h - textHeight,
                width: max(1, min(left, 32) - 4),
                height: textHeight
            )
            result.elements.append(.textBox(TextBox(body, frame: frame)))
        }
        for var element in elements {
            guard var box = element.frame else { continue }
            box.x += .pt(left + offset)
            if elements.count == 1, !preserveInternalY, case .textBox(var text) = element {
                box.height = .pt(h)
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
        switch style {
        case .title:
            base = TextStyle(fontSize: 28, isBold: true)
        case .heading(let level):
            let sizes = [16.0, 13, 12, 11, 11, 11, 11, 11, 11]
            base = TextStyle(fontSize: sizes[min(max(level, 1), sizes.count) - 1], isBold: true)
        case .normal:
            base = TextStyle(fontSize: resolvedStyles.defaultFontSize ?? 11)
        case .custom:
            base = TextStyle(fontSize: resolvedStyles.defaultFontSize ?? 11)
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
    func renderStyle(inheriting base: TextStyle) -> TextStyle {
        let f = format
        var size = min(1_638, max(1, f.fontSize ?? base.fontSize ?? 11))
        if f.smallCaps && !f.allCaps {
            size = max(1, size * 0.85)
        }
        let offset: Double? = switch f.verticalPosition {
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
            highlight: f.highlightColor.map(SlideColor.hex),
            fonts: fonts,
            characterSpacingPoints: f.characterSpacing,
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
    private var characters: Substring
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
        characters = string[...]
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
        var length = 0
        var advance = 0.0
        var height = 0.0
        var runIndex = index
        var end = runStart + runs[runIndex].plainText.utf16.count
        var lastSpace: (Int, Double)?
        for ch in characters {
            while offset + length >= end, runIndex + 1 < runs.count {
                runIndex += 1
                end += runs[runIndex].plainText.utf16.count
            }
            let size = runs[runIndex].style.fontSize ?? 11
            let delta = HeuristicTextMeasurer.characterWidthFactor(ch) * size
            if length > 0 && advance + delta > width {
                if let lastSpace, delta < size { (length, advance) = lastSpace }
                break
            }
            length += ch.utf16.count
            advance += delta
            if ch.isWhitespace { lastSpace = (length, advance) }
        }
        characters = characters[characters.utf16.index(characters.startIndex, offsetBy: length)...]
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
        var activeFills: [Int: FillStyle] = [:]
        var mergeOrigins: [Int: Int] = [:]

        let defaultBorderStroke: StrokeStyle? = {
            if let b = table.borders?.top ?? table.borders?.insideHorizontal ?? table.borders?.left,
               b.style != .none, b.widthPt > 0 {
                let col: SlideColor = b.colorHex.map(SlideColor.hex) ?? .black
                return StrokeStyle(width: .pt(max(0.5, b.widthPt)), color: col)
            }
            return table.hasBorders ? StrokeStyle(width: .pt(0.5), color: .black) : nil
        }()

        for row in table.rows {
            if !row.isHeader { heading = false }
            let available = height - headers.height
            guard available > 8 else { throw OfficeExportError.invalidPageSize }

            struct CellLayoutSlice {
                let index: Int
                let x: Double
                let width: Double
                let pad: WordCellPadding
                let vAlign: WordVerticalAlignment
                let fill: FillStyle
                let customStroke: StrokeStyle?
                let columns: [WordColumn]
            }

            var cells: [CellLayoutSlice] = []
            var position = 0
            var x = 0.0
            for cell in row.cells {
                let span = widths[position..<(position + cell.columnSpan)].reduce(0, +)
                let pad = cell.padding ?? defaultPad
                let hPad = pad.left + pad.right
                let vPad = pad.top + pad.bottom
                var flow = WordFlow(
                    width: max(1, span - hPad),
                    height: max(2, available - vPad),
                    depth: depth + 1,
                    resolvedStyles: resolvedStyles,
                    fieldContext: fieldContext
                )
                if cell.verticalMerge != .continue { try flow.compose(cell.blocks) }
                let fill: FillStyle = cell.backgroundColor.map { .solid(.hex($0)) }
                    ?? (cell.verticalMerge == .continue ? activeFills[position] : nil) ?? .none
                if cell.verticalMerge == .restart { activeFills[position] = fill }
                if cell.verticalMerge == nil { activeFills[position] = nil }

                let cellStroke: StrokeStyle?
                if let cb = cell.borders?.top ?? cell.borders?.bottom ?? cell.borders?.left ?? cell.borders?.right {
                    if cb.style == .none || cb.widthPt <= 0 {
                        cellStroke = nil
                    } else {
                        cellStroke = StrokeStyle(
                            width: .pt(max(0.5, cb.widthPt)),
                            color: cb.colorHex.map(SlideColor.hex) ?? .black
                        )
                    }
                } else {
                    cellStroke = defaultBorderStroke
                }

                cells.append(CellLayoutSlice(
                    index: position,
                    x: x,
                    width: span,
                    pad: pad,
                    vAlign: cell.verticalAlignment ?? .top,
                    fill: fill,
                    customStroke: cellStroke,
                    columns: flow.completed + [flow.current]
                ))
                x += span
                position += cell.columnSpan
            }

            let chunks = cells.map { $0.columns.count }.max() ?? 0
            for chunkIdx in 0..<chunks {
                let tallest = cells.compactMap { slice -> Double? in
                    guard slice.columns.indices.contains(chunkIdx) else { return nil }
                    return slice.columns[chunkIdx].height + slice.pad.top + slice.pad.bottom
                }.max() ?? 0
                let minRowH = row.height ?? 17
                let computedH = row.isExactHeight && row.height != nil ? minRowH : max(minRowH, tallest)
                let rowHeight = min(available, computedH)

                if current.height > 0, current.height + spacing + rowHeight > height - reservedFootnoteHeight {
                    try nextPage()
                    mergeOrigins.removeAll()
                    if headers.height > 0 { try place(headers) }
                }
                var fragment = WordColumn(height: rowHeight)
                for (cell, model) in zip(cells, row.cells) {
                    if model.verticalMerge == .continue,
                       let origin = mergeOrigins[cell.index],
                       current.elements.indices.contains(origin),
                       var previous = current.elements[origin].frame {
                        previous.height += .pt(rowHeight)
                        current.elements[origin].frame = previous
                        continue
                    }
                    mergeOrigins[cell.index] = model.verticalMerge == nil
                        ? nil : current.elements.count + fragment.elements.count
                    let frame = SlideFrame.pt(x: cell.x, y: 0, width: cell.width, height: rowHeight)
                    fragment.elements.append(.shape(AutoShape(
                        .rectangle, frame: frame, fill: cell.fill, stroke: cell.customStroke
                    )))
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
                }
                try place(fragment)
                if heading {
                    headers.elements += fragment.translated(x: 0, y: headers.height)
                    headers.height += rowHeight
                }
            }
        }
        spacing = 6
    }
}
