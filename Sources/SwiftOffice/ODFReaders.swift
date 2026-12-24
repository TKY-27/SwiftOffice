import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX

private typealias XMLElement = SwiftOfficeCore.XMLElement

// MARK: - .odt Reader

struct ODTContentReader {
    let pictures: ODFPictures
    let limits: SecurityLimits
    let catalog: ODFStyleCatalog

    struct ListContext {
        var styleName: String?
        var level: Int
        /// Number that the file gives to the item.
        var start: Int?
    }

    private struct InlineScope {
        var format: WordRunFormat
        var link: String?
    }

    struct ReadState {
        let report = ConversionIssues()
        var comments: [WordComment] = []
        var ends: Set<Data> = []
        var active: [Data: Int] = [:]
        var runLinks = 0
        var masters: Set<String> = []
        var flow = Flow()
        var moveCommentAnchors = false
        var controls: [String: String] = [:]
        /// Last number per level of the current list, and of lists that another one may continue.
        var listCounts: [Int: Int] = [:]
        var finishedLists: [String: [Int: Int]] = [:]
        /// What Word would show.
        var listNumbers = WordListNumbers()

        mutating func findRangeEnds(in root: SwiftOfficeCore.XMLElement) {
            var pending = [root]
            while let element = pending.popLast() {
                if ODFXML.hasLocalName(element, "annotation-end"),
                   let name = ODFXML.attr(element, "office:name", local: "name") {
                    ends.insert(Data(name.utf8))
                }
                pending.append(contentsOf: element.elementChildren)
            }
        }

        mutating func activeIDs(limit: Int) throws(OfficeError) -> [Int] {
            guard runLinks <= limit, active.count <= limit - runLinks else { throw .limitExceeded("Too many comment spans") }
            runLinks += active.count
            return active.values.sorted()
        }
        var footnotes: [WordNote] = []
        var endnotes: [WordNote] = []
    }

    private struct VerticalSpanTracker {
        var remainingRows: Int
        var colSpan: Int
    }

    func read(pkg: LoadedODFPackage) throws(OfficeError) -> WordDocument {
        guard let body = ODFXML.firstChild(pkg.contentRoot, local: "body"),
              let textRoot = ODFXML.firstChild(body, local: "text") else {
            throw .damaged("Missing <office:text> body in .odt content.xml")
        }
        var state = ReadState()
        state.report.location = .section(0)
        state.findRangeEnds(in: textRoot)
        if let forms = ODFXML.firstChild(textRoot, local: "forms") { state.controls = Self.controlLabels(forms) }
        if let masters = pkg.masterStyles {
            state.findRangeEnds(in: masters)
            if let first = ODFXML.firstChild(masters, local: "master-page") {
                state.flow.master = ODFXML.attr(first, "style:name", local: "name")
            }
        }
        var section = WordSection(blocks: try parseBlocks(in: textRoot, listStack: [], state: &state))
        if let page = pkg.pageLayouts.page(of: state.flow.first) { section.pageSetup = page }
        if let masters = pkg.masterStyles, let masterCatalog = pkg.masterCatalog {
            let reader = ODTContentReader(pictures: pictures, limits: limits, catalog: masterCatalog)
            try reader.readHeaders(masters, section: &section, state: &state)
        }
        var doc = WordDocument(
            sections: [section], hasDifferentEvenPages: section.evenPageHeader != nil || section.evenPageFooter != nil,
            footnotes: state.footnotes, endnotes: state.endnotes, comments: state.comments, properties: pkg.properties
        )
        catalog.installStyles(in: &doc)
        if doc.unpackNestedTextBoxes() {
            state.report.warn("ODT_TEXT_BOX_UNPACKED",
                "The text of text boxes in notes, comments and other text boxes stands behind their paragraph.")
        }
        doc.importIssues = state.report.issues
        return doc
    }

    func parseBlocks(
        in container: SwiftOfficeCore.XMLElement,
        listStack: [ListContext],
        state: inout ReadState
    ) throws(OfficeError) -> [WordBlock] {
        var blocks: [WordBlock] = []
        for child in container.elementChildren {
            switch ODFXML.localName(of: child.name) {
            case "h", "p":
                // Only the first paragraph of a list item receives a number.
                let hasLabel = blocks.isEmpty && !ODFXML.hasLocalName(container, "list-header")
                blocks.append(.paragraph(try parseParagraph(child, hasLabel: hasLabel, listCtx: listStack.last, state: &state)))
            case "list":
                try parseList(child, listStack: listStack, state: &state, into: &blocks)
            case "table":
                let name = ODFXML.attr(child, "table:style-name", local: "style-name")
                let resolved = catalog.resolve(styleName: name, family: "table")
                if let master = resolved.masterPage { state.masters.insert(master) }
                switch state.flow.begin(resolved) {
                case .page: blocks.append(.pageBreak)
                case .column: blocks.append(.paragraph(WordParagraph(content: [.columnBreak])))
                case .auto: break
                }
                state.listNumbers.endAnonymousLists()
                blocks.append(.table(try parseTable(child, state: &state)))
            case "section", "index-body", "index-title", "list-item", "list-header", "text-box", "g", "a", "change-region":
                blocks.append(contentsOf: try parseBlocks(in: child, listStack: listStack, state: &state))
            case "numbered-paragraph":
                let level = Int(ODFXML.attr(child, "text:level", local: "level") ?? "") ?? 1
                let name = ODFXML.attr(child, "text:style-name", local: "style-name")
                let start = ODFXML.attr(child, "text:start-value", local: "start-value").flatMap(Int.init)
                let ctx = ListContext(styleName: name, level: min(9, max(1, level)) - 1, start: start)
                blocks.append(contentsOf: try parseBlocks(in: child, listStack: listStack + [ctx], state: &state))
            case "table-of-content", "illustration-index", "table-index", "object-index", "user-index",
                 "alphabetical-index", "bibliography":
                blocks.append(contentsOf: try indexBlocks(child, state: &state))
            case "soft-page-break":
                // A cached page boundary from the last layout, not an instruction to start a page.
                continue
            case "tracked-changes":
                if !child.elementChildren.isEmpty { state.report.dropped("Revision history") }
            case "forms":
                if !child.elementChildren.isEmpty { state.report.dropped("Interactive forms") }
            case "binary-data", "event-listeners", "image", "object", "object-ole", "plugin", "applet", "floating-frame",
                 "sequence-decls", "variable-decls", "user-field-decls", "dde-connection-decls", "alphabetical-index-auto-mark-file",
                 "change", "change-start", "change-end", "creator", "date", "sender-initials", "title", "desc", "enhanced-geometry":
                continue
            case "annotation", "annotation-end", "note":
                var content: [WordInline] = []
                let scope = InlineScope(format: WordRunFormat(), link: nil)
                try collectChildInline(child, scope: scope, state: &state, into: &content)
                blocks.append(.paragraph(WordParagraph(content: content)))
            default:
                if Self.isDrawing(child) {
                    let content = try drawing(child, state: &state)
                    if !content.isEmpty { blocks.append(.paragraph(WordParagraph(content: content))) }
                } else {
                    blocks.append(contentsOf: try parseBlocks(in: child, listStack: listStack, state: &state))
                    if child.children.contains(where: {
                        guard case .text(let value) = $0 else { return false }
                        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    }) {
                        state.report.dropped("Unrecognized block text")
                    }
                }
            }
        }
        return blocks
    }

    private func parseParagraph(
        _ elem: XMLElement,
        hasLabel: Bool,
        listCtx: ListContext?,
        state: inout ReadState
    ) throws(OfficeError) -> WordParagraph {
        let name = elem.attribute(localName: "style-name")
        let resolved = catalog.resolve(styleName: name, family: "paragraph")
        if let master = resolved.masterPage { state.masters.insert(master) }
        let before = state.flow.begin(resolved)
        let heading = elem.localName == "h" ? Int(elem.attribute(localName: "outline-level") ?? "1") ?? 1 : nil
        let automatic = name.flatMap { catalog.stylesByKey["paragraph|" + $0] }?.isCommon == false
        var paragraph = automatic ? resolved.paragraph.own : WordParagraph()
        paragraph.style = catalog.paragraphStyle(resolved, heading: heading)
        let scope = InlineScope(format: automatic ? resolved.paragraph.text : WordRunFormat(), link: nil)
        var inlines: [WordInline] = []
        try collectInlines(from: elem, scope: scope, state: &state, into: &inlines)

        if var ctx = listCtx {
            ctx.styleName = ctx.styleName ?? resolved.paragraph.listStyle
            if hasLabel { paragraph.list = nextItem(of: ctx, state: &state) }
            if let list = ctx.styleName, let indent = catalog.listIndents[list]?[ctx.level + 1] {
                indent.apply(to: &paragraph, inherited: resolved.paragraph.effective)
            }
        }
        if paragraph.list == nil { state.listNumbers.endAnonymousLists() }
        if before == .column { inlines.insert(.columnBreak, at: 0) }
        let bookmarks = elem.elementChildren.compactMap { node -> String? in
            guard ["bookmark", "bookmark-start"].contains(ODFXML.localName(of: node.name)) else { return nil }
            return ODFXML.attr(node, "text:name", local: "name")
        }
        paragraph.content = inlines
        paragraph.startsNewPage = before == .page ? true : nil
        paragraph.bookmarks = bookmarks
        return paragraph
    }

    private func collectInlines(
        from element: XMLElement,
        scope: InlineScope,
        state: inout ReadState,
        into inlines: inout [WordInline]
    ) throws(OfficeError) {
        for node in element.children {
            if case .text(let str) = node {
                if !str.isEmpty {
                    let ids = try state.activeIDs(limit: limits.maxXMLNodeCount)
                    inlines.append(.text(WordRun(str, format: scope.format, hyperlink: scope.link, commentIDs: ids)))
                }
            } else if case .element(let child) = node {
                try collectChildInline(child, scope: scope, state: &state, into: &inlines)
            }
        }
    }

    private func collectChildInline(
        _ child: XMLElement,
        scope: InlineScope,
        state: inout ReadState,
        into inlines: inout [WordInline]
    ) throws(OfficeError) {
        switch ODFXML.localName(of: child.name) {
        case "span":
            let spanRes = catalog.resolve(
                styleName: ODFXML.attr(child, "text:style-name", local: "style-name"),
                family: "text"
            )
            let merged = WordRunFormat(
                isBold: spanRes.explicitBold ?? scope.format.isBold,
                isItalic: spanRes.explicitItalic ?? scope.format.isItalic,
                isUnderlined: spanRes.explicitUnderline ?? scope.format.isUnderlined,
                fontName: spanRes.fontName ?? scope.format.fontName,
                fontSize: spanRes.fontSize ?? scope.format.fontSize,
                color: spanRes.fontColor.map(OfficeColor.hex) ?? scope.format.color
            )
            try collectInlines(from: child, scope: InlineScope(format: merged, link: scope.link), state: &state, into: &inlines)
        case "s":
            let count = ODFRepeats.count(child, "text:c", local: "c", max: ODFRepeats.maxSpaces)
            let spaces = String(repeating: " ", count: count)
            let ids = try state.activeIDs(limit: limits.maxXMLNodeCount)
            inlines.append(.text(WordRun(spaces, format: scope.format, hyperlink: scope.link, commentIDs: ids)))
        case "tab":
            inlines.append(.tab)
        case "line-break":
            inlines.append(.lineBreak)
        case "soft-page-break", "bookmark", "bookmark-start", "bookmark-end":
            break
        case "a":
            let href = ODFXML.attr(child, "xlink:href", local: "href") ?? scope.link
            try collectInlines(from: child, scope: InlineScope(format: scope.format, link: href), state: &state, into: &inlines)
        case "annotation":
            let author = ODFXML.firstChild(child, local: "creator")?.textContent
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let date = ODFXML.firstChild(child, local: "date").flatMap { OPCPackage.parseW3CDTF($0.textContent) }
            let initials = ODFXML.firstChild(child, local: "sender-initials")?.textContent
            var bodyBlocks = try separateStory(child, state: &state)
            if bodyBlocks.isEmpty { bodyBlocks = [.paragraph(WordParagraph(content: []))] }
            let commentID = state.comments.count + 1
            state.comments.append(WordComment(id: commentID, author: author, initials: initials, date: date, blocks: bodyBlocks))
            if state.moveCommentAnchors {
                state.report.warn("ODT_COMMENT_MOVED", "Comments in notes, headers and footers are anchored in the main text.")
            } else if let name = ODFXML.attr(child, "office:name", local: "name"), state.ends.contains(Data(name.utf8)) {
                state.active[Data(name.utf8)] = commentID
            } else {
                inlines.append(.commentReference(commentID))
            }
        case "annotation-end":
            if let name = ODFXML.attr(child, "office:name", local: "name"), let id = state.active.removeValue(forKey: Data(name.utf8)) {
                inlines.append(.commentReference(id))
            }
        case "note":
            let noteClass = ODFXML.attr(child, "text:note-class", local: "note-class")?.lowercased() ?? "footnote"
            let firstComment = state.comments.count
            var noteBlocks: [WordBlock] = []
            if let noteBody = ODFXML.firstChild(child, local: "note-body") {
                noteBlocks = try separateStory(noteBody, moveAnchors: true, state: &state)
            }
            if noteBlocks.isEmpty { noteBlocks = [.paragraph(WordParagraph(content: []))] }
            if noteClass == "endnote" {
                let noteID = state.endnotes.count + 1
                state.endnotes.append(WordNote(id: noteID, blocks: noteBlocks))
                inlines.append(.endnoteReference(noteID))
            } else {
                let noteID = state.footnotes.count + 1
                state.footnotes.append(WordNote(id: noteID, blocks: noteBlocks))
                inlines.append(.footnoteReference(noteID))
            }
            if !state.moveCommentAnchors {
                for comment in state.comments.dropFirst(firstComment) { inlines.append(.commentReference(comment.id)) }
            }
        case "ruby":
            let base = ODFXML.firstChild(child, local: "ruby-base")?.textContent ?? ""
            let phonetic = ODFXML.firstChild(child, local: "ruby-text")?.textContent ?? ""
            inlines.append(.ruby(WordRuby(base: base, phonetic: phonetic, format: scope.format)))
        case "binary-data", "event-listeners", "change", "change-start", "change-end":
            break
        case "g":
            try collectInlines(from: child, scope: scope, state: &state, into: &inlines)
        default:
            if Self.isDrawing(child) {
                inlines.append(contentsOf: try drawing(child, state: &state))
            } else {
                // Fields and inline wrappers carry the text displayed by the source application.
                try collectInlines(from: child, scope: scope, state: &state, into: &inlines)
            }
        }
    }

    func parseFrameImage(_ frame: SwiftOfficeCore.XMLElement) throws(OfficeError) -> WordInline? {
        guard let imgNode = ODFXML.firstChild(frame, local: "image"),
              let href = ODFXML.attr(imgNode, "xlink:href", local: "href"), !href.isEmpty,
              let imgData = try pictures.data(href),
              !imgData.isEmpty else {
            return nil
        }
        let widthPt = ODFXML.parseLengthPoints(ODFXML.attr(frame, "svg:width", local: "width")) ?? 180.0
        let heightPt = ODFXML.parseLengthPoints(ODFXML.attr(frame, "svg:height", local: "height")) ?? 120.0
        return .image(WordImage(image: ImageAsset(data: imgData), width: max(1, widthPt), height: max(1, heightPt)))
    }

    private func parseTable(_ tableElem: XMLElement, state: inout ReadState) throws(OfficeError) -> WordTable {
        var rows: [WordTableRow] = []
        var activeVertical: [Int: VerticalSpanTracker] = [:]
        var pending = tableElem.elementChildren.reversed().map { ($0, false) }
        while let (child, header) = pending.popLast() {
            let name = ODFXML.localName(of: child.name)
            if name == "table-row" {
                rows.append(try parseTableRow(child, isHeader: header, activeVertical: &activeVertical, state: &state))
                if let count = ODFXML.attr(child, "table:number-rows-repeated", local: "number-rows-repeated"), count != "1" {
                    state.report.dropped("Repeated table rows")
                }
            } else if ["table-header-rows", "table-row-group", "table-rows"].contains(name) {
                pending.append(contentsOf: child.elementChildren.reversed().map { ($0, header || name == "table-header-rows") })
            }
        }
        return WordTable(rows: rows)
    }

    private func parseTableRow(
        _ rowElem: XMLElement,
        isHeader: Bool,
        activeVertical: inout [Int: VerticalSpanTracker],
        state: inout ReadState
    ) throws(OfficeError) -> WordTableRow {
        var cells: [WordTableCell] = []
        var gridCol = 0
        var horizontalCoverUntil = 0

        for child in rowElem.elementChildren {
            let local = ODFXML.localName(of: child.name)
            let repRaw = ODFXML.attr(child, "table:number-columns-repeated", local: "number-columns-repeated") ?? "1"
            let rep = max(1, min(ODFRepeats.maxTextCells, Int(repRaw) ?? 1))

            guard gridCol <= 16_384 - rep else { throw .limitExceeded("ODT table is too wide") }
            if Int(repRaw) != rep { state.report.dropped("Repeated table cells") }
            if local == "table-cell" {
                let cSpanRaw = ODFXML.attr(child, "table:number-columns-spanned", local: "number-columns-spanned") ?? "1"
                let rSpanRaw = ODFXML.attr(child, "table:number-rows-spanned", local: "number-rows-spanned") ?? "1"
                let cSpan = max(1, min(16_384, Int(cSpanRaw) ?? 1))
                let rSpan = max(1, min(1_048_576, Int(rSpanRaw) ?? 1))
                let outerFlow = state.flow
                state.flow = Flow()
                let parsed = try parseBlocks(in: child, listStack: [], state: &state)
                state.flow = outerFlow
                let blocks = parsed.isEmpty ? [.paragraph(WordParagraph(content: []))] : parsed
                let vMerge: WordVerticalMerge? = rSpan > 1 ? .restart : nil
                let cell = WordTableCell(blocks: blocks, columnSpan: cSpan, verticalMerge: vMerge)
                for _ in 0 ..< rep {
                    if rSpan > 1 {
                        activeVertical[gridCol] = VerticalSpanTracker(remainingRows: rSpan - 1, colSpan: cSpan)
                    } else {
                        activeVertical.removeValue(forKey: gridCol)
                    }
                    cells.append(cell)
                    horizontalCoverUntil = gridCol + cSpan
                    gridCol += 1
                }
            } else if local == "covered-table-cell" {
                if !child.elementChildren.isEmpty { state.report.dropped("Covered Word table cell content") }
                for _ in 0 ..< rep {
                    if gridCol < horizontalCoverUntil {
                        gridCol += 1
                    } else if let tracker = activeVertical[gridCol] {
                        cells.append(WordTableCell(
                            blocks: [.paragraph(WordParagraph(content: []))],
                            columnSpan: tracker.colSpan,
                            verticalMerge: .continue
                        ))
                        if tracker.remainingRows > 1 {
                            activeVertical[gridCol] = VerticalSpanTracker(
                                remainingRows: tracker.remainingRows - 1,
                                colSpan: tracker.colSpan
                            )
                        } else {
                            activeVertical.removeValue(forKey: gridCol)
                        }
                        horizontalCoverUntil = gridCol + tracker.colSpan
                        gridCol += 1
                    } else {
                        gridCol += 1
                    }
                }
            }
        }
        return WordTableRow(cells: cells, isHeader: isHeader)
    }
}

// MARK: - .ods Reader

struct ODSContentReader {
    let limits: SecurityLimits
    let catalog: ODFStyleCatalog
    private var names = OpenFormulaNames([])

    init(limits: SecurityLimits, catalog: ODFStyleCatalog) {
        self.limits = limits
        self.catalog = catalog
    }

    private struct TableScanState {
        var rowCursor = 1
        /// Cells a repeat count may still add. Cells written in the file are already bounded by its node count.
        var remainingCopies: Int
        var colDefaultStyles: [(start: Int, end: Int, styleName: String)] = []
    }

    private struct RowCellEntry {
        var colOffset: Int
        var repeatCount: Int
        var cell: Cell
        var colSpan: Int
        var rowSpan: Int
        var comment: CellComment?
        var matrixRows: Int?
        var matrixColumns: Int?

        /// Styled blanks are visual-only, so capping their repeats loses no data.
        var carriesData: Bool {
            if comment != nil || colSpan > 1 || rowSpan > 1 || cell.formula != nil || cell.hyperlink != nil {
                return true
            }
            if case .blank = cell.value { return false }
            return true
        }
    }

    private struct DecodedCell {
        var cell: Cell
        var hasVisualStyle: Bool
        var colSpan: Int
        var rowSpan: Int
        var comment: CellComment?
    }

    /// Excel grid bounds; ODS repeats carrying data beyond them cannot be represented.
    private static let maxGridRow = 1_048_576
    private static let maxGridColumn = 16_384

    mutating func read(pkg: LoadedODFPackage) throws(OfficeError) -> Workbook {
        guard let body = ODFXML.firstChild(pkg.contentRoot, local: "body"),
              let sheetRoot = ODFXML.firstChild(body, local: "spreadsheet") else {
            throw .damaged("Missing <office:spreadsheet> body in .ods content.xml")
        }
        // The names stand behind the sheets that use them.
        let inSheets = sheetRoot.elementChildren.filter { ODFXML.hasLocalName($0, "table") }.flatMap(\.elementChildren)
        let containers = (sheetRoot.elementChildren + inSheets).filter {
            ["named-expressions", "database-ranges"].contains(ODFXML.localName(of: $0.name))
        }
        names = OpenFormulaNames(containers.flatMap(\.elementChildren).compactMap {
            ODFXML.attr($0, "table:name", local: "name")
        })
        let report = ConversionIssues()
        var uses1904 = false
        var precisionAsShown = false
        var iteration: IterativeCalculationOptions?
        var definedNames: [String: String] = [:]
        var sheets: [Worksheet] = []
        var remainingCopies = max(100_000, limits.maxXMLNodeCount / 4)

        for child in sheetRoot.elementChildren {
            report.location = nil
            if ODFXML.hasLocalName(child, "table") {
                let name = ODFXML.attr(child, "table:name", local: "name") ?? "Sheet\(sheets.count + 1)"
                report.location = .sheet(sheets.count, name: name)
            }
            ODFXML.reportOmissions(in: child, sheet: true, report: report)
            switch ODFXML.localName(of: child.name) {
            case "calculation-settings":
                let precision = ODFXML.attr(child, "table:precision-as-shown", local: "precision-as-shown")
                precisionAsShown = precision == "true" || precision == "1"
                if let nullDate = ODFXML.firstChild(child, local: "null-date"),
                   (ODFXML.attr(nullDate, "table:date-value", local: "date-value") ?? "").hasPrefix("1904") {
                    uses1904 = true
                }
                if let node = ODFXML.firstChild(child, local: "iteration"),
                   ODFXML.attr(node, "table:status", local: "status") == "enable" {
                    let steps = ODFXML.attr(node, "table:steps", local: "steps").flatMap(Int.init) ?? 100
                    let change = ODFXML.attr(node, "table:maximum-difference", local: "maximum-difference").flatMap(Double.init)
                    iteration = IterativeCalculationOptions(maxIterations: min(32_767, steps), maxChange: change ?? 0.001)
                }
            case "named-expressions", "database-ranges":
                parseNamedExpressions(child, into: &definedNames)
            case "table":
                sheets.append(try parseSheet(child, index: sheets.count + 1, remainingCopies: &remainingCopies))
            default:
                break
            }
        }
        var book = Workbook(
            sheets: sheets,
            uses1904DateSystem: uses1904,
            definedNames: definedNames,
            properties: pkg.properties
        )
        book.importIssues = report.issues
        book.precisionAsShown = precisionAsShown
        book.iteration = iteration
        return book
    }

    private func parseNamedExpressions(_ container: XMLElement, into map: inout [String: String]) {
        // Names that differ only in upper and lower case are one name, for formulas and for Excel.
        var spellings = Dictionary(map.keys.map { ($0.lowercased(), $0) }) { $1 }
        for child in container.elementChildren {
            guard let name = ODFXML.attr(child, "table:name", local: "name"), !name.isEmpty else { continue }
            let clean = names.excelName(name), key = spellings[clean.lowercased(), default: clean]
            defer { if map[key] != nil { spellings[clean.lowercased()] = key } }
            let local = ODFXML.localName(of: child.name)
            // A database range may have the name of an expression. Formulas mean the expression.
            if local == "database-range", !name.hasPrefix("__Anonymous_"), map[key] == nil,
               let addr = ODFXML.attr(child, "table:target-range-address", local: "target-range-address") {
                let ref = OpenFormulaConverter.toExcelFormula("[\(addr)]")
                guard let bang = ref.lastIndex(of: "!"), let range = try? CellRange(String(ref[ref.index(after: bang)...])) else {
                    continue
                }
                let start = range.start.formattedA1(isColumnAbsolute: true, isRowAbsolute: true)
                let end = range.end.formattedA1(isColumnAbsolute: true, isRowAbsolute: true)
                map[key] = String(ref[...bang]) + start + ":" + end
            } else if local == "named-range",
               let addr = ODFXML.attr(child, "table:cell-range-address", local: "cell-range-address") {
                map[key] = OpenFormulaConverter.toExcelFormula("[\(addr)]")
            } else if local == "named-expression",
                      let expr = ODFXML.attr(child, "table:expression", local: "expression") {
                map[key] = OpenFormulaConverter.toExcelFormula(expr, names: names)
            }
        }
    }

    private func parseSheet(
        _ tableElem: XMLElement,
        index: Int,
        remainingCopies: inout Int
    ) throws(OfficeError) -> Worksheet {
        let rawName = ODFXML.attr(tableElem, "table:name", local: "name") ?? "Sheet\(index)"
        let cleanName = rawName.isEmpty ? "Sheet\(index)" : rawName
        var sheet = Worksheet(name: cleanName)
        let tableStyleName = ODFXML.attr(tableElem, "table:style-name", local: "style-name")
        let tableRes = catalog.resolve(styleName: tableStyleName, family: "table")
        if ODFXML.attr(tableElem, "table:display", local: "display")?.lowercased() == "false"
            || tableRes.tableDisplay == false {
            sheet.visibility = .hidden
        }
        var colCursor = 1
        var scan = TableScanState(remainingCopies: remainingCopies)
        defer { remainingCopies = scan.remainingCopies }

        var pending = Array(tableElem.elementChildren.reversed())
        while let child = pending.popLast() {
            let local = ODFXML.localName(of: child.name)
            if local == "table-column" {
                try parseColumn(child, colCursor: &colCursor, scan: &scan, sheet: &sheet)
            } else if ["table-column-group", "table-header-columns", "table-columns",
                       "table-row-group", "table-header-rows", "table-rows"].contains(local) {
                pending.append(contentsOf: child.elementChildren.reversed())
            } else if local == "table-row" {
                try parseRow(child, sheetName: cleanName, scan: &scan, sheet: &sheet)
            } else if local == "named-expressions" {
                parseNamedExpressions(child, into: &sheet.definedNames)
            }
        }
        OpenFormulaConverter.resolveLabels(in: &sheet)
        // Calc keeps formulas that it cannot read, with an error as the result. Excel files cannot hold them.
        for (address, cell) in sheet.cells {
            guard let formula = cell.formula, Cell.formulaProblem(formula, externalLinks: 0) != nil else { continue }
            sheet.cells[address]?.formula = nil
            sheet.cells[address]?.lostLegacyFormula = true
        }
        return sheet
    }

    private static func parseValidatedRepeatCount(
        _ raw: String?,
        maxAllowed: Int,
        cursor: Int,
        attributeName: String
    ) throws(OfficeError) -> (repeatCount: Int, nextCursor: Int) {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            let (next, ov) = cursor.addingReportingOverflow(1)
            guard !ov else {
                throw .limitExceeded("ODS \(attributeName) cursor overflow")
            }
            return (1, next)
        }
        guard let count = Int(trimmed), count >= 1 else {
            throw .limitExceeded("Invalid or overflowing ODS \(attributeName) '\(trimmed)'")
        }
        let (next, ov) = cursor.addingReportingOverflow(count)
        guard !ov, count <= maxAllowed else {
            throw .limitExceeded("ODS \(attributeName) (\(count)) exceeds grid limit (\(maxAllowed))")
        }
        return (count, next)
    }

    private func parseColumn(
        _ colElem: XMLElement,
        colCursor: inout Int,
        scan: inout TableScanState,
        sheet: inout Worksheet
    ) throws(OfficeError) {
        let repRaw = ODFXML.attr(colElem, "table:number-columns-repeated", local: "number-columns-repeated")
        let (rep, nextCol) = try Self.parseValidatedRepeatCount(
            repRaw,
            maxAllowed: 16_384,
            cursor: colCursor,
            attributeName: "table:number-columns-repeated"
        )
        if let defStyle = ODFXML.attr(colElem, "table:default-cell-style-name", local: "default-cell-style-name"),
           !defStyle.isEmpty, colCursor <= 16_384 {
            scan.colDefaultStyles.append((colCursor, min(16_384, colCursor + rep - 1), defStyle))
        }
        let styleName = ODFXML.attr(colElem, "table:style-name", local: "style-name")
        let resolved = catalog.resolve(styleName: styleName, family: "table-column")
        let vis = ODFXML.attr(colElem, "table:visibility", local: "visibility")
        if vis == "collapse" || vis == "filter" {
            for off in 0 ..< min(rep, 256) where colCursor + off <= 16_384 {
                sheet.columnWidths[colCursor + off] = 0
                sheet.hiddenColumns.insert(colCursor + off)
            }
        } else if let widthPt = resolved.columnWidthPoints, widthPt > 0, rep <= 256 {
            let chars = (widthPt / 7.0 * 100.0).rounded() / 100.0
            for off in 0 ..< rep where colCursor + off <= 16_384 { sheet.columnWidths[colCursor + off] = chars }
        }
        colCursor = min(16_385, nextCol)
    }

    private func parseRow(
        _ rowElem: XMLElement,
        sheetName: String,
        scan: inout TableScanState,
        sheet: inout Worksheet
    ) throws(OfficeError) {
        let repRaw = ODFXML.attr(rowElem, "table:number-rows-repeated", local: "number-rows-repeated")
        let (rowRepeat, nextRowCursor) = try Self.parseValidatedRepeatCount(
            repRaw,
            maxAllowed: 1_048_576,
            cursor: scan.rowCursor,
            attributeName: "table:number-rows-repeated"
        )
        let items = try extractRowEntries(in: rowElem, sheetName: sheetName, scan: scan)
        let carriesData = items.contains(where: \.carriesData)
        if carriesData, scan.rowCursor + rowRepeat - 1 > Self.maxGridRow {
            throw .limitExceeded(
                "ODS row \(scan.rowCursor) repeated \(rowRepeat)x with cell data exceeds the \(Self.maxGridRow)-row grid"
            )
        }
        guard scan.rowCursor <= Self.maxGridRow else { return }
        let styleName = ODFXML.attr(rowElem, "table:style-name", local: "style-name")
        let rowRes = catalog.resolve(styleName: styleName, family: "table-row")
        let visibility = ODFXML.attr(rowElem, "table:visibility", local: "visibility")
        let rowHidden = visibility == "collapse" || visibility == "filter"

        if items.isEmpty {
            if (rowHidden || rowRes.rowHeightPoints != nil) && rowRepeat <= 64 {
                let heightVal = rowHidden ? 0.0 : (rowRes.rowHeightPoints ?? 15.0)
                for off in 0 ..< rowRepeat where scan.rowCursor + off <= 1_048_576 {
                    sheet.rowHeights[scan.rowCursor + off] = heightVal
                    if rowHidden { sheet.hiddenRows.insert(scan.rowCursor + off) }
                    if visibility == "filter" { sheet.filteredRows.insert(scan.rowCursor + off) }
                }
            }
            scan.rowCursor = min(1_048_577, nextRowCursor)
            return
        }

        // Rows with data materialize every repeat (bounded by the cell budget); styled-blank-only rows stay capped.
        let materializedRepeat = carriesData
            ? rowRepeat
            : min(rowRepeat, min(4096, Self.maxGridRow - scan.rowCursor + 1))
        for rOff in 0 ..< materializedRepeat {
            let targetRow = scan.rowCursor + rOff
            if rowHidden {
                sheet.rowHeights[targetRow] = 0
                sheet.hiddenRows.insert(targetRow)
                if visibility == "filter" { sheet.filteredRows.insert(targetRow) }
            } else if let heightPt = rowRes.rowHeightPoints, heightPt > 0 {
                sheet.rowHeights[targetRow] = heightPt
            }
            guard carriesData || rOff == 0 || scan.remainingCopies > 0 else { continue }
            try populateRowItems(items, targetRow: targetRow, isFirstRepeat: rOff == 0, scan: &scan, sheet: &sheet)
        }
        scan.rowCursor = min(1_048_577, nextRowCursor)
    }

    private func populateRowItems(
        _ items: [RowCellEntry],
        targetRow: Int,
        isFirstRepeat: Bool,
        scan: inout TableScanState,
        sheet: inout Worksheet
    ) throws(OfficeError) {
        for item in items {
            for cOff in 0 ..< item.repeatCount {
                let targetCol = item.colOffset + cOff
                guard targetCol <= Self.maxGridColumn else { break }
                if !isFirstRepeat || cOff > 0 {
                    guard scan.remainingCopies > 0 else {
                        if !item.carriesData { break }
                        throw .limitExceeded("ODS repeated cell count exceeds configured security limit")
                    }
                    scan.remainingCopies -= 1
                }
                var cell = item.cell
                if cell.formula != nil {
                    if let rows = item.matrixRows, let cols = item.matrixColumns,
                       (1...Self.maxGridRow).contains(rows), (1...Self.maxGridColumn).contains(cols) {
                        cell.legacyArrayRange = try? CellRange(
                            start: CellAddress(row: targetRow, column: targetCol),
                            end: CellAddress(row: targetRow + rows - 1, column: targetCol + cols - 1)
                        )
                    }
                    cell.usesImplicitIntersection = cell.legacyArrayRange == nil
                }
                sheet[targetRow, targetCol] = cell
                if let comment = item.comment, let address = try? CellAddress(row: targetRow, column: targetCol) {
                    sheet.comments[address] = comment
                }
                let hasSpan = item.colSpan > 1 || item.rowSpan > 1
                let emitSpan = isFirstRepeat || item.rowSpan == 1
                if emitSpan, cOff == 0, hasSpan {
                    if let range = try? CellRange(
                        start: CellAddress(row: targetRow, column: targetCol),
                        end: CellAddress(
                            row: min(1_048_576, targetRow + item.rowSpan - 1),
                            column: min(16_384, targetCol + item.colSpan - 1)
                        )
                    ) {
                        sheet.mergedRanges.append(range)
                    }
                }
            }
        }
    }

    private func extractRowEntries(
        in rowElem: XMLElement,
        sheetName: String,
        scan: TableScanState
    ) throws(OfficeError) -> [RowCellEntry] {
        var colCursor = 1
        var items: [RowCellEntry] = []
        let children = rowElem.elementChildren
        let rowDefaultStyle = ODFXML.attr(rowElem, "table:default-cell-style-name", local: "default-cell-style-name")

        for (idx, child) in children.enumerated() {
            let local = ODFXML.localName(of: child.name)
            guard local == "table-cell" || local == "covered-table-cell" else { continue }
            let repRaw = ODFXML.attr(child, "table:number-columns-repeated", local: "number-columns-repeated")
            let (rep, nextCol) = try Self.parseValidatedRepeatCount(
                repRaw,
                maxAllowed: 16_384,
                cursor: colCursor,
                attributeName: "table:number-columns-repeated"
            )
            // A merge hides covered cells. Calc retains their values and formulas when the merge is removed.
            let colFallback = rowDefaultStyle ?? lookupColumnDefaultStyle(col: colCursor, in: scan.colDefaultStyles)
            let decoded = decodeCell(child, sheetName: sheetName, fallbackStyleName: colFallback)
            let isTrailing = idx == children.count - 1
            if isBlank(decoded.cell) && decoded.colSpan <= 1 && decoded.rowSpan <= 1 && decoded.comment == nil {
                if local == "table-cell", decoded.hasVisualStyle && !isTrailing && rep <= 256 {
                    items.append(RowCellEntry(
                        colOffset: colCursor,
                        repeatCount: rep,
                        cell: decoded.cell,
                        colSpan: 1,
                        rowSpan: 1,
                        comment: nil
                    ))
                }
                colCursor = nextCol
                continue
            }
            // Repeats of a cell with data are materialized in full; truncating them would silently drop values.
            guard colCursor + rep - 1 <= Self.maxGridColumn else {
                throw .limitExceeded(
                    "ODS cell at column \(colCursor) repeated \(rep)x exceeds the \(Self.maxGridColumn)-column grid"
                )
            }
            items.append(RowCellEntry(
                colOffset: colCursor,
                repeatCount: rep,
                cell: decoded.cell,
                colSpan: decoded.colSpan,
                rowSpan: decoded.rowSpan,
                comment: decoded.comment,
                matrixRows: ODFXML.attr(child, "table:number-matrix-rows-spanned", local: "number-matrix-rows-spanned").flatMap(Int.init),
                matrixColumns: ODFXML.attr(
                    child, "table:number-matrix-columns-spanned", local: "number-matrix-columns-spanned"
                ).flatMap(Int.init)
            ))
            colCursor = nextCol
        }
        return items
    }

    private func lookupColumnDefaultStyle(
        col: Int,
        in ranges: [(start: Int, end: Int, styleName: String)]
    ) -> String? {
        // The ranges follow each other from left to right, and a sheet can have thousands.
        var low = 0, high = ranges.count
        while low < high {
            let middle = (low + high) / 2
            if ranges[middle].end < col { low = middle + 1 } else { high = middle }
        }
        return low < ranges.count && ranges[low].start <= col ? ranges[low].styleName : nil
    }

    private func isBlank(_ cell: Cell) -> Bool {
        if case .blank = cell.value, cell.formula == nil, cell.hyperlink == nil { return true }
        return false
    }

    private func decodeCell(
        _ elem: XMLElement,
        sheetName: String,
        fallbackStyleName: String?
    ) -> DecodedCell {
        let explicitStyle = ODFXML.attr(elem, "table:style-name", local: "style-name")
        let res = catalog.resolve(styleName: explicitStyle ?? fallbackStyleName, family: "table-cell")
        let columns = ODFXML.attr(elem, "table:number-columns-spanned", local: "number-columns-spanned").flatMap(Int.init)
        let rows = ODFXML.attr(elem, "table:number-rows-spanned", local: "number-rows-spanned").flatMap(Int.init)
        let colSpan = max(1, min(Self.maxGridColumn, columns ?? 1))
        let rowSpan = max(1, min(1_048_576, rows ?? 1))

        var formula: String?
        if let rawF = ODFXML.attr(elem, "table:formula", local: "formula") {
            let conv = OpenFormulaConverter.toExcelFormula(rawF, currentSheet: sheetName, names: names)
            if !conv.isEmpty { formula = conv }
        }
        let hasFormula = formula != nil
        // An error that someone typed is a formula in OpenDocument: `of:=#N/A`.
        if let text = formula, Self.error(text) != nil { formula = nil }

        var link: String?
        let lines = ODFXML.paragraphs(in: elem).map {
            ODFXML.extractPlainParagraphText($0, firstLink: &link)
        }
        let display = lines.joined(separator: "\n")
        let valType = ODFXML.attr(elem, "office:value-type", local: "value-type")?.lowercased() ?? ""
        let value = decodeCellValue(elem: elem, valueType: valType, displayText: display, hasFormula: hasFormula)

        var numberFormat = res.numberFormat
        if case .date(let date) = value, numberFormat == nil {
            let seconds = date.timeIntervalSince1970
            if seconds.truncatingRemainder(dividingBy: 86_400) == 0 {
                numberFormat = "yyyy-mm-dd"
            } else {
                numberFormat = seconds == floor(seconds) ? "yyyy-mm-dd hh:mm:ss" : "yyyy-mm-dd hh:mm:ss.000"
            }
        } else if valType == "time", numberFormat == nil {
            numberFormat = "[h]:mm:ss"
        }

        let hasExplicitVisual = explicitStyle != nil && (
            res.fontName != nil || res.fontSize != nil || res.fontColor != nil
                || res.backgroundColor != nil || res.isBold || res.isItalic || numberFormat != nil
        )
        let hasAnyStyle = res.fontName != nil || res.fontSize != nil || res.fontColor != nil
            || res.backgroundColor != nil || res.isBold || res.isItalic || numberFormat != nil

        let cell: Cell
        if hasAnyStyle {
            let style = CellStyle(
                fontName: res.fontName,
                fontSize: res.fontSize,
                fontColor: res.fontColor.map(OfficeColor.hex),
                backgroundColor: res.backgroundColor.map(OfficeColor.hex),
                isBold: res.isBold,
                isItalic: res.isItalic,
                numberFormat: numberFormat
            )
            cell = Cell(value, style: style, formula: formula, hyperlink: link)
        } else {
            cell = Cell(value, formula: formula, hyperlink: link)
        }
        return DecodedCell(
            cell: cell,
            hasVisualStyle: hasExplicitVisual,
            colSpan: colSpan,
            rowSpan: rowSpan,
            comment: decodeAnnotation(in: elem)
        )
    }

    private func decodeAnnotation(in cellElem: XMLElement) -> CellComment? {
        guard let note = ODFXML.firstChild(cellElem, local: "annotation") else { return nil }
        var ignoredLink: String?
        let text = ODFXML.paragraphs(in: note).map {
            ODFXML.extractPlainParagraphText($0, firstLink: &ignoredLink)
        }.joined(separator: "\n")
        let author = ODFXML.firstChild(note, local: "creator")?.textContent ?? ""
        return CellComment(author: author, text: text)
    }

    private func decodeCellValue(elem: XMLElement, valueType: String, displayText: String, hasFormula: Bool) -> CellValue {
        // OpenDocument has no type for errors. LibreOffice adds one of its own, and otherwise only a formula has them.
        let kind = elem.attributes.first { $0.name.hasSuffix(":value-type") && !$0.name.hasPrefix("office:") }?.value
        if kind.map({ $0 == "error" }) ?? hasFormula, let error = Self.error(displayText) { return .error(error) }
        switch valueType {
        case "float", "percentage", "currency":
            if let numStr = ODFXML.attr(elem, "office:value", local: "value"),
               let num = Double(numStr), num.isFinite {
                return .number(num)
            }
            return displayText.isEmpty ? .blank : .text(displayText)
        case "boolean":
            if let boolStr = ODFXML.attr(elem, "office:boolean-value", local: "boolean-value") {
                return .boolean(boolStr.lowercased() == "true")
            }
            return .boolean(displayText.lowercased() == "true")
        case "date":
            let str = ODFXML.attr(elem, "office:date-value", local: "date-value") ?? displayText
            if let parsedDate = ExcelDateEngine.parseISO8601Date(str) {
                return .date(parsedDate)
            }
            return str.isEmpty ? .blank : .text(str)
        case "time":
            let str = ODFXML.attr(elem, "office:time-value", local: "time-value") ?? displayText
            if let days = timeSerial(str) { return .number(days) }
            return str.isEmpty ? .blank : .text(str)
        case "string":
            let str = ODFXML.attr(elem, "office:string-value", local: "string-value") ?? displayText
            return .text(str)
        default:
            if displayText.isEmpty { return .blank }
            return .text(displayText)
        }
    }

    // ODF time values are durations. Hours can exceed 24, including the date part of a serial.
    private func timeSerial(_ text: String) -> Double? {
        let negative = text.hasPrefix("-")
        var rest = text.dropFirst(negative ? 1 : 0)
        guard rest.first == "P" else { return nil }
        rest = rest.dropFirst()
        var seconds = 0.0
        if let day = rest.firstIndex(of: "D") {
            guard let days = UInt(rest[..<day]) else { return nil }
            seconds = Double(days) * 86_400
            rest = rest[rest.index(after: day)...]
            if rest.isEmpty { return negative ? -Double(days) : Double(days) }
        }
        guard rest.first == "T", rest.count > 1 else { return nil }
        rest = rest.dropFirst()
        for (unit, factor) in [("H" as Character, 3600.0), ("M", 60.0), ("S", 1.0)] {
            guard let index = rest.firstIndex(of: unit) else { continue }
            guard let value = Double(rest[..<index]), value >= 0 else { return nil }
            seconds += value * factor
            rest = rest[rest.index(after: index)...]
        }
        guard rest.isEmpty && seconds.isFinite else { return nil }
        return (negative ? -seconds : seconds) / 86_400
    }

    /// `#GETTING_DATA` and the like can be text that someone wrote.
    private static func error(_ text: String) -> ExcelError? {
        let known: Set<ExcelError> = [.null, .div0, .value, .ref, .name, .num, .na, .spill, .calc]
        return ExcelError(rawValue: text).flatMap { known.contains($0) ? $0 : nil }
    }
}
