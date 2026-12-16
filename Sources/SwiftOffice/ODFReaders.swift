import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX

private typealias XMLElement = SwiftOfficeCore.XMLElement

// MARK: - .odt Reader

struct ODTContentReader {
    let archive: ZIPArchive
    let limits: SecurityLimits
    let catalog: ODFStyleCatalog

    private struct ListContext {
        var styleName: String?
        var level: Int
    }

    private struct InlineScope {
        var format: WordRunFormat
        var link: String?
    }

    private struct ReadState {
        var comments: [WordComment] = []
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
            throw .invalidArchive("Missing <office:text> body in .odt content.xml")
        }
        var state = ReadState()
        let blocks = try parseBlocks(in: textRoot, listStack: [], state: &state)
        return WordDocument(
            blocks: blocks,
            footnotes: state.footnotes,
            endnotes: state.endnotes,
            comments: state.comments,
            properties: pkg.properties
        )
    }

    private func parseBlocks(
        in container: XMLElement,
        listStack: [ListContext],
        state: inout ReadState
    ) throws(OfficeError) -> [WordBlock] {
        var blocks: [WordBlock] = []
        for child in container.elementChildren {
            switch ODFXML.localName(of: child.name) {
            case "h":
                blocks.append(.paragraph(try parseParagraph(child, isHeading: true, listCtx: listStack.last, state: &state)))
            case "p":
                blocks.append(.paragraph(try parseParagraph(child, isHeading: false, listCtx: listStack.last, state: &state)))
            case "list":
                try parseList(child, listStack: listStack, state: &state, into: &blocks)
            case "table":
                blocks.append(.table(try parseTable(child, state: &state)))
            case "section":
                blocks.append(contentsOf: try parseBlocks(in: child, listStack: listStack, state: &state))
            case "soft-page-break":
                blocks.append(.paragraph(WordParagraph(content: [.pageBreak])))
            case "frame":
                if let img = try parseFrameImage(child) { blocks.append(.paragraph(WordParagraph(content: [img]))) }
            default:
                break
            }
        }
        return blocks
    }

    private func parseList(
        _ listElem: XMLElement,
        listStack: [ListContext],
        state: inout ReadState,
        into blocks: inout [WordBlock]
    ) throws(OfficeError) {
        let styleName = ODFXML.attr(listElem, "text:style-name", local: "style-name") ?? listStack.last?.styleName
        var nextStack = listStack
        nextStack.append(ListContext(styleName: styleName, level: min(8, listStack.count)))
        for item in listElem.elementChildren {
            let local = ODFXML.localName(of: item.name)
            if local == "list-item" || local == "list-header" {
                blocks.append(contentsOf: try parseBlocks(in: item, listStack: nextStack, state: &state))
            }
        }
    }

    private func parseParagraph(
        _ elem: XMLElement,
        isHeading: Bool,
        listCtx: ListContext?,
        state: inout ReadState
    ) throws(OfficeError) -> WordParagraph {
        let resolved = catalog.resolve(
            styleName: ODFXML.attr(elem, "text:style-name", local: "style-name"),
            family: "paragraph"
        )
        let paraStyle: WordParagraphStyle
        if resolved.isTitle {
            paraStyle = .title
        } else if isHeading {
            let rawLvl = Int(ODFXML.attr(elem, "text:outline-level", local: "outline-level") ?? "1") ?? 1
            paraStyle = .heading(max(1, min(6, rawLvl)))
        } else if let lvl = resolved.outlineLevel, (1 ... 6).contains(lvl) {
            paraStyle = .heading(lvl)
        } else {
            paraStyle = .normal
        }

        let scope = InlineScope(
            format: WordRunFormat(
                bold: resolved.isBold,
                italic: resolved.isItalic,
                underline: resolved.isUnderline,
                fontName: resolved.fontName,
                fontSize: resolved.fontSize,
                color: resolved.fontColor
            ),
            link: nil
        )
        var inlines: [WordInline] = []
        try collectInlines(from: elem, scope: scope, state: &state, into: &inlines)

        let listItem: WordListItem?
        if let ctx = listCtx, !isHeading {
            let numbered = catalog.isNumberedList(styleName: ctx.styleName, level: ctx.level)
            listItem = WordListItem(kind: numbered ? .numbered : .bullet, level: ctx.level)
        } else {
            listItem = nil
        }
        return WordParagraph(content: inlines, style: paraStyle, alignment: resolved.alignment, list: listItem)
    }

    private func collectInlines(
        from element: XMLElement,
        scope: InlineScope,
        state: inout ReadState,
        into inlines: inout [WordInline]
    ) throws(OfficeError) {
        for node in element.children {
            if case .text(let str) = node {
                if !str.isEmpty { inlines.append(.text(WordRun(str, format: scope.format, link: scope.link))) }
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
                bold: spanRes.explicitBold ?? scope.format.bold,
                italic: spanRes.explicitItalic ?? scope.format.italic,
                underline: spanRes.explicitUnderline ?? scope.format.underline,
                fontName: spanRes.fontName ?? scope.format.fontName,
                fontSize: spanRes.fontSize ?? scope.format.fontSize,
                color: spanRes.fontColor ?? scope.format.color
            )
            try collectInlines(from: child, scope: InlineScope(format: merged, link: scope.link), state: &state, into: &inlines)
        case "s":
            let count = max(1, min(4096, Int(ODFXML.attr(child, "text:c", local: "c") ?? "1") ?? 1))
            let spaces = String(repeating: " ", count: count)
            inlines.append(.text(WordRun(spaces, format: scope.format, link: scope.link)))
        case "tab":
            inlines.append(.tab)
        case "line-break":
            inlines.append(.lineBreak)
        case "soft-page-break":
            inlines.append(.pageBreak)
        case "a":
            let href = ODFXML.attr(child, "xlink:href", local: "href") ?? scope.link
            try collectInlines(from: child, scope: InlineScope(format: scope.format, link: href), state: &state, into: &inlines)
        case "annotation":
            let author = ODFXML.firstChild(child, local: "creator")?.textContent
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawDate = ODFXML.firstChild(child, local: "date")?.textContent
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedDate = (rawDate?.isEmpty == false) ? rawDate : nil
            var commentState = ReadState()
            var bodyBlocks = try parseBlocks(in: child, listStack: [], state: &commentState)
            if bodyBlocks.isEmpty { bodyBlocks = [.paragraph(WordParagraph(content: []))] }
            let commentID = state.comments.count + 1
            state.comments.append(WordComment(id: commentID, author: author, date: normalizedDate, blocks: bodyBlocks))
            inlines.append(.commentReference(commentID))
        case "annotation-end":
            break
        case "note":
            let noteClass = ODFXML.attr(child, "text:note-class", local: "note-class")?.lowercased() ?? "footnote"
            var noteBlocks: [WordBlock] = []
            if let noteBody = ODFXML.firstChild(child, local: "note-body") {
                var noteState = ReadState()
                noteBlocks = try parseBlocks(in: noteBody, listStack: [], state: &noteState)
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
        case "frame":
            if let img = try parseFrameImage(child) {
                inlines.append(img)
            } else if let txbx = ODFXML.firstChild(child, local: "text-box") {
                try collectInlines(from: txbx, scope: scope, state: &state, into: &inlines)
            }
        default:
            try collectInlines(from: child, scope: scope, state: &state, into: &inlines)
        }
    }

    private func parseFrameImage(_ frame: XMLElement) throws(OfficeError) -> WordInline? {
        guard let imgNode = ODFXML.firstChild(frame, local: "image"),
              let href = ODFXML.attr(imgNode, "xlink:href", local: "href"), !href.isEmpty,
              let imgData = try ODFArchiveHelper.extractEntry(href, from: archive, limits: limits),
              !imgData.isEmpty else {
            return nil
        }
        let widthPt = ODFXML.parseLengthPoints(ODFXML.attr(frame, "svg:width", local: "width")) ?? 180.0
        let heightPt = ODFXML.parseLengthPoints(ODFXML.attr(frame, "svg:height", local: "height")) ?? 120.0
        return .image(WordImage(asset: ImageAsset(data: imgData), width: max(1, widthPt), height: max(1, heightPt)))
    }

    private func parseTable(_ tableElem: XMLElement, state: inout ReadState) throws(OfficeError) -> WordTable {
        var rows: [WordTableRow] = []
        var activeVertical: [Int: VerticalSpanTracker] = [:]
        for child in tableElem.elementChildren {
            let local = ODFXML.localName(of: child.name)
            if local == "table-header-rows" {
                for hRow in child.elementChildren where ODFXML.hasLocalName(hRow, "table-row") {
                    rows.append(try parseTableRow(hRow, isHeader: true, activeVertical: &activeVertical, state: &state))
                }
            } else if local == "table-row" {
                rows.append(try parseTableRow(child, isHeader: false, activeVertical: &activeVertical, state: &state))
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
            let rep = max(1, min(64, Int(repRaw) ?? 1))

            if local == "table-cell" {
                let cSpanRaw = ODFXML.attr(child, "table:number-columns-spanned", local: "number-columns-spanned") ?? "1"
                let rSpanRaw = ODFXML.attr(child, "table:number-rows-spanned", local: "number-rows-spanned") ?? "1"
                let cSpan = max(1, Int(cSpanRaw) ?? 1)
                let rSpan = max(1, Int(rSpanRaw) ?? 1)
                let parsed = try parseBlocks(in: child, listStack: [], state: &state)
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
                    gridCol += cSpan
                }
            } else if local == "covered-table-cell" {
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

    private struct TableScanState {
        var rowCursor = 1
        var populatedCells = 0
        var maxCells: Int
        var colDefaultStyles: [(start: Int, end: Int, styleName: String)] = []
    }

    private struct RowCellEntry {
        var colOffset: Int
        var repeatCount: Int
        var cell: Cell
        var colSpan: Int
        var rowSpan: Int
    }

    private struct DecodedCell {
        var cell: Cell
        var hasVisualStyle: Bool
        var colSpan: Int
        var rowSpan: Int
    }

    func read(pkg: LoadedODFPackage) throws(OfficeError) -> Workbook {
        guard let body = ODFXML.firstChild(pkg.contentRoot, local: "body"),
              let sheetRoot = ODFXML.firstChild(body, local: "spreadsheet") else {
            throw .invalidArchive("Missing <office:spreadsheet> body in .ods content.xml")
        }
        var uses1904 = false
        var definedNames: [String: String] = [:]
        var sheets: [Worksheet] = []

        for child in sheetRoot.elementChildren {
            switch ODFXML.localName(of: child.name) {
            case "calculation-settings":
                if let nullDate = ODFXML.firstChild(child, local: "null-date"),
                   (ODFXML.attr(nullDate, "table:date-value", local: "date-value") ?? "").hasPrefix("1904") {
                    uses1904 = true
                }
            case "named-expressions":
                parseNamedExpressions(child, into: &definedNames)
            case "table":
                sheets.append(try parseSheet(child, index: sheets.count + 1))
            default:
                break
            }
        }
        return Workbook(
            sheets: sheets,
            uses1904DateSystem: uses1904,
            definedNames: definedNames,
            properties: pkg.properties
        )
    }

    private func parseNamedExpressions(_ container: XMLElement, into map: inout [String: String]) {
        for child in container.elementChildren {
            guard let name = ODFXML.attr(child, "table:name", local: "name"), !name.isEmpty else { continue }
            let local = ODFXML.localName(of: child.name)
            if local == "named-range",
               let addr = ODFXML.attr(child, "table:cell-range-address", local: "cell-range-address") {
                map[name] = OpenFormulaConverter.toExcelFormula("[\(addr)]")
            } else if local == "named-expression",
                      let expr = ODFXML.attr(child, "table:expression", local: "expression") {
                map[name] = OpenFormulaConverter.toExcelFormula(expr)
            }
        }
    }

    private func parseSheet(_ tableElem: XMLElement, index: Int) throws(OfficeError) -> Worksheet {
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
        var scan = TableScanState(maxCells: max(100_000, limits.maxXMLNodeCount * 2))

        for child in tableElem.elementChildren {
            let local = ODFXML.localName(of: child.name)
            if local == "table-column" {
                try parseColumn(child, colCursor: &colCursor, scan: &scan, sheet: &sheet)
            } else if local == "table-column-group" {
                for subCol in child.elementChildren where ODFXML.hasLocalName(subCol, "table-column") {
                    try parseColumn(subCol, colCursor: &colCursor, scan: &scan, sheet: &sheet)
                }
            } else if local == "table-header-rows" || local == "table-rows" {
                for subRow in child.elementChildren where ODFXML.hasLocalName(subRow, "table-row") {
                    try parseRow(subRow, sheetName: cleanName, scan: &scan, sheet: &sheet)
                }
            } else if local == "table-row" {
                try parseRow(child, sheetName: cleanName, scan: &scan, sheet: &sheet)
            } else if local == "named-expressions" {
                parseNamedExpressions(child, into: &sheet.definedNames)
            }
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
                throw .securityLimitExceeded("ODS \(attributeName) cursor overflow")
            }
            return (1, next)
        }
        guard let count = Int(trimmed), count >= 1 else {
            throw .securityLimitExceeded("Invalid or overflowing ODS \(attributeName) '\(trimmed)'")
        }
        let (next, ov) = cursor.addingReportingOverflow(count)
        guard !ov, count <= maxAllowed else {
            throw .securityLimitExceeded("ODS \(attributeName) (\(count)) exceeds grid limit (\(maxAllowed))")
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
        guard scan.rowCursor <= 1_048_576 else { return }
        let styleName = ODFXML.attr(rowElem, "table:style-name", local: "style-name")
        let rowRes = catalog.resolve(styleName: styleName, family: "table-row")
        let rowHidden = ODFXML.attr(rowElem, "table:visibility", local: "visibility") == "collapse"
        let items = try extractRowEntries(in: rowElem, sheetName: sheetName, scan: scan)

        if items.isEmpty {
            if (rowHidden || rowRes.rowHeightPoints != nil) && rowRepeat <= 64 {
                let heightVal = rowHidden ? 0.0 : (rowRes.rowHeightPoints ?? 15.0)
                for off in 0 ..< rowRepeat where scan.rowCursor + off <= 1_048_576 {
                    sheet.rowHeights[scan.rowCursor + off] = heightVal
                    if rowHidden { sheet.hiddenRows.insert(scan.rowCursor + off) }
                }
            }
            scan.rowCursor = min(1_048_577, nextRowCursor)
            return
        }

        let cappedRepeat = min(rowRepeat, min(4096, 1_048_576 - scan.rowCursor + 1))
        for rOff in 0 ..< cappedRepeat {
            let targetRow = scan.rowCursor + rOff
            if rowHidden {
                sheet.rowHeights[targetRow] = 0
                sheet.hiddenRows.insert(targetRow)
            } else if let heightPt = rowRes.rowHeightPoints, heightPt > 0 {
                sheet.rowHeights[targetRow] = heightPt
            }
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
                guard targetCol <= 16_384 else { break }
                scan.populatedCells += 1
                guard scan.populatedCells <= scan.maxCells else {
                    throw .securityLimitExceeded("ODS cell count exceeds configured security limit")
                }
                sheet[targetRow, targetCol] = item.cell
                let hasSpan = item.colSpan > 1 || item.rowSpan > 1
                if isFirstRepeat, cOff == 0, hasSpan {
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
            if local == "covered-table-cell" {
                colCursor = nextCol
                continue
            }
            let colFallback = rowDefaultStyle ?? lookupColumnDefaultStyle(col: colCursor, in: scan.colDefaultStyles)
            let decoded = decodeCell(child, sheetName: sheetName, fallbackStyleName: colFallback)
            let isTrailing = idx == children.count - 1
            if isBlank(decoded.cell) && decoded.colSpan <= 1 && decoded.rowSpan <= 1 {
                if decoded.hasVisualStyle && !isTrailing && rep <= 256 {
                    items.append(RowCellEntry(
                        colOffset: colCursor,
                        repeatCount: rep,
                        cell: decoded.cell,
                        colSpan: 1,
                        rowSpan: 1
                    ))
                }
                colCursor = nextCol
                continue
            }
            let maxRep = isTrailing ? min(rep, 256) : min(rep, max(0, 16_384 - colCursor + 1))
            if maxRep >= 1, colCursor <= 16_384 {
                items.append(RowCellEntry(
                    colOffset: colCursor,
                    repeatCount: maxRep,
                    cell: decoded.cell,
                    colSpan: decoded.colSpan,
                    rowSpan: decoded.rowSpan
                ))
            }
            colCursor = nextCol
        }
        return items
    }

    private func lookupColumnDefaultStyle(
        col: Int,
        in ranges: [(start: Int, end: Int, styleName: String)]
    ) -> String? {
        for entry in ranges where col >= entry.start && col <= entry.end {
            return entry.styleName
        }
        return nil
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
        let colSpan = max(1, Int(ODFXML.attr(elem, "table:number-columns-spanned", local: "number-columns-spanned") ?? "1") ?? 1)
        let rowSpan = max(1, Int(ODFXML.attr(elem, "table:number-rows-spanned", local: "number-rows-spanned") ?? "1") ?? 1)

        var formula: String?
        if let rawF = ODFXML.attr(elem, "table:formula", local: "formula") {
            let conv = OpenFormulaConverter.toExcelFormula(rawF, currentSheet: sheetName)
            if !conv.isEmpty { formula = conv }
        }

        var link: String?
        let lines = elem.elementChildren.filter { ODFXML.hasLocalName($0, "p") }.map {
            ODFXML.extractPlainParagraphText($0, firstLink: &link)
        }
        let display = lines.joined(separator: "\n")
        let valType = ODFXML.attr(elem, "office:value-type", local: "value-type")?.lowercased() ?? ""
        let value = decodeCellValue(elem: elem, valueType: valType, displayText: display, hasFormula: formula != nil)

        var numberFormat = res.numberFormat
        if case .date = value, numberFormat == nil {
            numberFormat = "yyyy-mm-dd"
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
                fontColor: res.fontColor,
                backgroundColor: res.backgroundColor,
                isBold: res.isBold,
                isItalic: res.isItalic,
                numberFormat: numberFormat
            )
            cell = Cell(value, style: style, formula: formula, hyperlink: link)
        } else {
            cell = Cell(value, formula: formula, hyperlink: link)
        }
        return DecodedCell(cell: cell, hasVisualStyle: hasExplicitVisual, colSpan: colSpan, rowSpan: rowSpan)
    }

    private func decodeCellValue(elem: XMLElement, valueType: String, displayText: String, hasFormula: Bool) -> CellValue {
        if hasFormula && isErrorLiteral(displayText) { return .error(displayText) }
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
            if let parsedDate = parseODFDateValue(str) {
                return .date(parsedDate)
            }
            return str.isEmpty ? .blank : .text(str)
        case "time":
            let str = ODFXML.attr(elem, "office:time-value", local: "time-value") ?? displayText
            return str.isEmpty ? .blank : .text(str)
        case "string":
            let str = ODFXML.attr(elem, "office:string-value", local: "string-value") ?? displayText
            return isErrorLiteral(str) ? .error(str) : .text(str)
        default:
            if displayText.isEmpty { return .blank }
            return isErrorLiteral(displayText) ? .error(displayText) : .text(displayText)
        }
    }

    private func parseODFDateValue(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.count == 10 {
            return X509CertificateParser.parseISO8601Timestamp(trimmed + "T00:00:00Z")
        }
        if let exact = X509CertificateParser.parseISO8601Timestamp(trimmed) {
            return exact
        }
        return X509CertificateParser.parseISO8601Timestamp(trimmed + "Z")
    }

    private func isErrorLiteral(_ text: String) -> Bool {
        switch text {
        case "#NULL!", "#DIV/0!", "#VALUE!", "#REF!", "#NAME?", "#NUM!", "#N/A", "#SPILL!", "#CALC!":
            return true
        default:
            return false
        }
    }
}
