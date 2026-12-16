import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX

private typealias XMLElement = SwiftOfficeCore.XMLElement

// MARK: - .odt Writer

struct ODTContentWriter {
    private struct ListEntry {
        var item: WordListItem
        var paragraph: WordParagraph
    }

    private struct NoteMaps {
        var comments: [Int: WordComment] = [:]
        var footnotes: [Int: WordNote] = [:]
        var endnotes: [Int: WordNote] = [:]
    }

    func write(_ document: WordDocument) throws(OfficeError) -> Data {
        var registry = ODFWriterRegistry()
        var notes = NoteMaps()
        for item in document.comments { notes.comments[item.id] = item }
        for item in document.footnotes { notes.footnotes[item.id] = item }
        for item in document.endnotes { notes.endnotes[item.id] = item }

        var allBlocks: [WordBlock] = []
        if !document.sections.isEmpty {
            for (secIdx, section) in document.sections.enumerated() {
                if secIdx > 0 { allBlocks.append(.paragraph(WordParagraph(content: [.pageBreak]))) }
                allBlocks.append(contentsOf: section.blocks)
            }
        } else {
            allBlocks = document.blocks
        }

        let bodyNodes = serializeBlocks(allBlocks, notes: notes, registry: &registry)
        registry.autoStyles.append(makeListStyle(name: "L_bullet", numbered: false))
        registry.autoStyles.append(makeListStyle(name: "L_num", numbered: true))

        return try registry.finalizePackage(
            format: .odt,
            properties: document.properties,
            pageDims: ODFPageDimensions(widthPt: 612, heightPt: 792),
            bodyChild: XMLElement(odfName: "office:text", [:], elements: bodyNodes)
        )
    }

    private func serializeBlocks(
        _ blocks: [WordBlock],
        notes: NoteMaps,
        registry: inout ODFWriterRegistry
    ) -> [XMLElement] {
        var out: [XMLElement] = []
        var pendingList: [ListEntry] = []

        for block in blocks {
            if case .paragraph(let para) = block {
                if let listInfo = para.list {
                    pendingList.append(ListEntry(item: listInfo, paragraph: para))
                } else {
                    if !pendingList.isEmpty {
                        out.append(contentsOf: buildLists(pendingList, notes: notes, registry: &registry))
                        pendingList.removeAll()
                    }
                    out.append(serializeParagraph(para, notes: notes, registry: &registry))
                }
            } else if case .table(let table) = block {
                if !pendingList.isEmpty {
                    out.append(contentsOf: buildLists(pendingList, notes: notes, registry: &registry))
                    pendingList.removeAll()
                }
                out.append(serializeTable(table, notes: notes, registry: &registry))
            } else if case .pageBreak = block {
                if !pendingList.isEmpty {
                    out.append(contentsOf: buildLists(pendingList, notes: notes, registry: &registry))
                    pendingList.removeAll()
                }
                out.append(serializeParagraph(WordParagraph(content: [.pageBreak]), notes: notes, registry: &registry))
            }
        }
        if !pendingList.isEmpty { out.append(contentsOf: buildLists(pendingList, notes: notes, registry: &registry)) }
        return out
    }

    private func buildLists(
        _ entries: [ListEntry],
        notes: NoteMaps,
        registry: inout ODFWriterRegistry
    ) -> [XMLElement] {
        var result: [XMLElement] = []
        var idx = 0
        while idx < entries.count {
            let rootKind = entries[idx].item.kind
            var items: [XMLElement] = []
            while idx < entries.count, entries[idx].item.kind == rootKind {
                var node = serializeParagraph(entries[idx].paragraph, notes: notes, registry: &registry)
                for _ in 0 ..< max(0, min(8, entries[idx].item.level)) {
                    node = XMLElement(odfName: "text:list", [:], elements: [XMLElement(odfName: "text:list-item", [:], elements: [node])])
                }
                items.append(XMLElement(odfName: "text:list-item", [:], elements: [node]))
                idx += 1
            }
            let styleName = rootKind == .numbered ? "L_num" : "L_bullet"
            result.append(XMLElement(odfName: "text:list", ["text:style-name": styleName], elements: items))
        }
        return result
    }

    private func serializeParagraph(
        _ para: WordParagraph,
        notes: NoteMaps,
        registry: inout ODFWriterRegistry
    ) -> XMLElement {
        var tag = "text:p"
        var parent = "Standard"
        var attrs: [String: String] = [:]

        if case .title = para.style {
            parent = "Title"
        } else if case .heading(let level) = para.style {
            let clamped = max(1, min(6, level))
            tag = "text:h"
            attrs["text:outline-level"] = "\(clamped)"
            parent = "Heading_20_\(clamped)"
        }

        let hasBreak = para.content.contains {
            if case .pageBreak = $0 { return true }
            return false
        }
        if para.alignment != nil || hasBreak {
            attrs["text:style-name"] = registry.internParagraphStyle(
                parent: parent,
                alignment: para.alignment,
                pageBreakBefore: hasBreak && para.content.count == 1
            )
        } else if parent != "Standard" {
            attrs["text:style-name"] = parent
        }

        var children: [XMLElement] = []
        for inline in para.content {
            appendInline(
                inline,
                singleElementParagraph: para.content.count == 1,
                notes: notes,
                registry: &registry,
                into: &children
            )
        }
        return XMLElement(odfName: tag, attrs, elements: children)
    }

    private func appendInline(
        _ inline: WordInline,
        singleElementParagraph: Bool,
        notes: NoteMaps,
        registry: inout ODFWriterRegistry,
        into children: inout [XMLElement]
    ) {
        switch inline {
        case .text(let run) where !run.text.isEmpty:
            let fmt = run.format
            let styleName = registry.internTextStyle(ODFTextFormatSpec(
                bold: fmt.bold, italic: fmt.italic, underline: fmt.underline,
                fontSize: fmt.fontSize, fontName: fmt.fontName, color: fmt.color
            ))
            let segs = ODFXML.encodeTextSegments(run.text, spanStyleName: styleName)
            if let href = run.link, !href.isEmpty {
                children.append(XMLElement(odfName: "text:a", ["xlink:type": "simple", "xlink:href": href], elements: segs))
            } else {
                children.append(contentsOf: segs)
            }
        case .lineBreak:
            children.append(XMLElement(odfName: "text:line-break", [:], elements: []))
        case .tab:
            children.append(XMLElement(odfName: "text:tab", [:], elements: []))
        case .pageBreak where !singleElementParagraph:
            children.append(XMLElement(odfName: "text:soft-page-break", [:], elements: []))
        case .image(let wordImg) where !wordImg.asset.data.isEmpty:
            let mediaPath = registry.registerImage(wordImg.asset.data)
            children.append(XMLElement(odfName: "draw:frame", [
                "text:anchor-type": "as-char",
                "svg:width": ODFXML.formatPoints(wordImg.width),
                "svg:height": ODFXML.formatPoints(wordImg.height)
            ], elements: [
                XMLElement(odfName: "draw:image", [
                    "xlink:href": mediaPath, "xlink:type": "simple",
                    "xlink:show": "embed", "xlink:actuate": "onLoad"
                ], elements: [])
            ]))
        case .commentReference(let id):
            if let comment = notes.comments[id] {
                children.append(serializeAnnotation(comment, registry: &registry))
            }
        case .footnoteReference(let id):
            if let note = notes.footnotes[id] {
                children.append(serializeNote(note, noteClass: "footnote", prefix: "ftn", registry: &registry))
            }
        case .endnoteReference(let id):
            if let note = notes.endnotes[id] {
                children.append(serializeNote(note, noteClass: "endnote", prefix: "edn", registry: &registry))
            }
        default:
            break
        }
    }

    private func serializeAnnotation(_ comment: WordComment, registry: inout ODFWriterRegistry) -> XMLElement {
        var elems: [XMLElement] = []
        if !comment.author.isEmpty {
            elems.append(XMLElement.odfText("dc:creator", [:], comment.author))
        }
        if let rawDate = comment.date?.trimmingCharacters(in: .whitespacesAndNewlines), !rawDate.isEmpty {
            let parsed = OPCPackage.parseW3CDTF(rawDate)
                ?? X509CertificateParser.parseISO8601Timestamp(rawDate)
                ?? (rawDate.count == 10 ? X509CertificateParser.parseISO8601Timestamp(rawDate + "T00:00:00Z") : nil)
            if let validDate = parsed {
                elems.append(XMLElement.odfText("dc:date", [:], OPCPackage.formatW3CDTF(validDate)))
            }
        }
        let bodyBlocks = serializeBlocks(comment.blocks, notes: NoteMaps(), registry: &registry).filter {
            let local = ODFXML.localName(of: $0.name)
            return local == "p" || local == "list"
        }
        if bodyBlocks.isEmpty {
            elems.append(XMLElement(odfName: "text:p", [:], elements: []))
        } else {
            elems.append(contentsOf: bodyBlocks)
        }
        return XMLElement(odfName: "office:annotation", [:], elements: elems)
    }

    private func serializeNote(
        _ note: WordNote,
        noteClass: String,
        prefix: String,
        registry: inout ODFWriterRegistry
    ) -> XMLElement {
        var bodyBlocks = serializeBlocks(note.blocks, notes: NoteMaps(), registry: &registry)
        if bodyBlocks.isEmpty {
            bodyBlocks = [XMLElement(odfName: "text:p", [:], elements: [])]
        }
        return XMLElement(
            odfName: "text:note",
            ["text:id": "\(prefix)\(note.id)", "text:note-class": noteClass],
            elements: [
                XMLElement.odfText("text:note-citation", [:], "\(note.id)"),
                XMLElement(odfName: "text:note-body", [:], elements: bodyBlocks)
            ]
        )
    }

    private func serializeTable(
        _ table: WordTable,
        notes: NoteMaps,
        registry: inout ODFWriterRegistry
    ) -> XMLElement {
        let maxCols = table.rows.reduce(1) { cur, row in
            max(cur, row.cells.reduce(0) { $0 + max(1, $1.columnSpan) })
        }
        var children: [XMLElement] = [
            XMLElement(odfName: "table:table-column", maxCols > 1 ? ["table:number-columns-repeated": "\(maxCols)"] : [:], elements: [])
        ]
        var headerRows: [XMLElement] = []
        var bodyRows: [XMLElement] = []

        for (rIdx, row) in table.rows.enumerated() {
            var cellNodes: [XMLElement] = []
            var gridCol = 0
            for cell in row.cells {
                let cSpan = max(1, cell.columnSpan)
                if cell.verticalMerge == .continue {
                    for _ in 0 ..< cSpan {
                        cellNodes.append(XMLElement(odfName: "table:covered-table-cell", [:], elements: []))
                    }
                    gridCol += cSpan
                    continue
                }
                var attrs: [String: String] = [:]
                if cSpan > 1 { attrs["table:number-columns-spanned"] = "\(cSpan)" }
                if cell.verticalMerge == .restart {
                    let rSpan = computeVerticalRowSpan(in: table.rows, startRow: rIdx, targetGridCol: gridCol)
                    if rSpan > 1 { attrs["table:number-rows-spanned"] = "\(rSpan)" }
                }
                var blocks = serializeBlocks(cell.blocks, notes: notes, registry: &registry)
                if blocks.isEmpty { blocks.append(XMLElement(odfName: "text:p", [:], elements: [])) }
                cellNodes.append(XMLElement(odfName: "table:table-cell", attrs, elements: blocks))
                for _ in 1 ..< cSpan { cellNodes.append(XMLElement(odfName: "table:covered-table-cell", [:], elements: [])) }
                gridCol += cSpan
            }
            let rowElem = XMLElement(odfName: "table:table-row", [:], elements: cellNodes)
            if row.isHeader && bodyRows.isEmpty { headerRows.append(rowElem) } else { bodyRows.append(rowElem) }
        }
        if !headerRows.isEmpty { children.append(XMLElement(odfName: "table:table-header-rows", [:], elements: headerRows)) }
        children.append(contentsOf: bodyRows)
        return XMLElement(odfName: "table:table", [:], elements: children)
    }

    private func computeVerticalRowSpan(in rows: [WordTableRow], startRow: Int, targetGridCol: Int) -> Int {
        var span = 1
        var rIdx = startRow + 1
        while rIdx < rows.count {
            var col = 0
            var matchedContinue = false
            for cell in rows[rIdx].cells {
                let cSpan = max(1, cell.columnSpan)
                if col == targetGridCol {
                    matchedContinue = (cell.verticalMerge == .continue)
                    break
                }
                col += cSpan
            }
            guard matchedContinue else { break }
            span += 1
            rIdx += 1
        }
        return span
    }

    private func makeListStyle(name: String, numbered: Bool) -> XMLElement {
        let tag = numbered ? "text:list-level-style-number" : "text:list-level-style-bullet"
        let levels = (1 ... 9).map { lvl -> XMLElement in
            var attrs: [String: String] = ["text:level": "\(lvl)"]
            if numbered {
                attrs["style:num-suffix"] = "."
                attrs["style:num-format"] = "1"
            } else {
                attrs["text:bullet-char"] = "\u{2022}"
            }
            return XMLElement(odfName: tag, attrs, elements: [
                XMLElement(
                    odfName: "style:list-level-properties",
                    ["text:space-before": "\(lvl * 18)pt", "text:min-label-width": "16pt"],
                    elements: []
                )
            ])
        }
        return XMLElement(odfName: "text:list-style", ["style:name": name], elements: levels)
    }
}

// MARK: - Sparse O(Populated) .ods Writer

struct ODSContentWriter {
    private struct MergeSpan {
        var colSpan: Int
        var rowSpan: Int
    }

    func write(_ workbook: Workbook) throws(OfficeError) -> Data {
        var registry = ODFWriterRegistry()
        var children: [XMLElement] = []
        let workbookDefinedNames = Set(workbook.definedNames.keys)

        if workbook.uses1904DateSystem {
            children.append(XMLElement(odfName: "table:calculation-settings", [:], elements: [
                XMLElement(odfName: "table:null-date", ["table:date-value": "1904-01-01"], elements: [])
            ]))
        }
        for sheet in workbook.sheets {
            let knownNames = workbookDefinedNames.union(sheet.definedNames.keys)
            children.append(serializeSheet(sheet, definedNames: knownNames, registry: &registry))
        }
        if !workbook.definedNames.isEmpty {
            let named = workbook.definedNames.keys.sorted().compactMap { key -> XMLElement? in
                guard let expr = workbook.definedNames[key], !expr.isEmpty else { return nil }
                return XMLElement(odfName: "table:named-expression", [
                    "table:name": key,
                    "table:expression": OpenFormulaConverter.toOpenFormula(expr, definedNames: workbookDefinedNames)
                ], elements: [])
            }
            if !named.isEmpty { children.append(XMLElement(odfName: "table:named-expressions", [:], elements: named)) }
        }

        return try registry.finalizePackage(
            format: .ods,
            properties: workbook.properties,
            pageDims: ODFPageDimensions(widthPt: 595, heightPt: 842),
            bodyChild: XMLElement(odfName: "office:spreadsheet", [:], elements: children)
        )
    }

    private func serializeSheet(
        _ sheet: Worksheet,
        definedNames: Set<String>,
        registry: inout ODFWriterRegistry
    ) -> XMLElement {
        var cellsByRow: [Int: [Int: Cell]] = [:]
        var activeRowSet: Set<Int> = []
        var maxCol = 0

        for (addr, cell) in sheet.cells {
            cellsByRow[addr.row, default: [:]][addr.column] = cell
            activeRowSet.insert(addr.row)
            if addr.column > maxCol { maxCol = addr.column }
        }
        for (row, _) in sheet.rowHeights where row >= 1 && row <= CellAddress.maxRow {
            activeRowSet.insert(row)
        }
        for row in sheet.hiddenRows where row >= 1 && row <= CellAddress.maxRow {
            activeRowSet.insert(row)
        }
        for col in sheet.columnWidths.keys where col > maxCol && col <= CellAddress.maxColumn {
            maxCol = col
        }
        for col in sheet.hiddenColumns where col > maxCol && col <= CellAddress.maxColumn {
            maxCol = col
        }

        var originsByRow: [Int: [Int: MergeSpan]] = [:]
        var coveredByRow: [Int: Set<Int>] = [:]
        for range in sheet.mergedRanges {
            let norm = range.normalized
            let rSpan = max(1, norm.end.row - norm.start.row + 1)
            let cSpan = max(1, norm.end.column - norm.start.column + 1)
            if norm.end.column > maxCol { maxCol = norm.end.column }
            guard rSpan > 1 || cSpan > 1 else { continue }
            originsByRow[norm.start.row, default: [:]][norm.start.column] = MergeSpan(colSpan: cSpan, rowSpan: rSpan)
            for row in norm.start.row ... norm.end.row {
                activeRowSet.insert(row)
                for col in norm.start.column ... norm.end.column where row != norm.start.row || col != norm.start.column {
                    coveredByRow[row, default: []].insert(col)
                }
            }
        }

        var nodes = buildSparseColumnNodes(sheet: sheet, maxCol: max(1, maxCol), registry: &registry)
        let activeRows = activeRowSet.sorted()
        if activeRows.isEmpty {
            nodes.append(XMLElement(odfName: "table:table-row", [:], elements: [
                XMLElement(odfName: "table:table-cell", [:], elements: [])
            ]))
        } else {
            var rowCursor = 1
            for activeRow in activeRows {
                if activeRow > rowCursor {
                    let gap = activeRow - rowCursor
                    let gapAttrs = gap > 1 ? ["table:number-rows-repeated": "\(gap)"] : [:]
                    nodes.append(XMLElement(odfName: "table:table-row", gapAttrs, elements: [
                        XMLElement(odfName: "table:table-cell", [:], elements: [])
                    ]))
                }
                nodes.append(serializeSparseRow(
                    row: activeRow,
                    sheet: sheet,
                    rowCells: cellsByRow[activeRow] ?? [:],
                    rowOrigins: originsByRow[activeRow] ?? [:],
                    rowCovered: coveredByRow[activeRow] ?? [],
                    definedNames: definedNames,
                    registry: &registry
                ))
                rowCursor = activeRow + 1
            }
        }

        if !sheet.definedNames.isEmpty {
            let localNamed = sheet.definedNames.keys.sorted().compactMap { key -> XMLElement? in
                guard let expr = sheet.definedNames[key], !expr.isEmpty else { return nil }
                return XMLElement(odfName: "table:named-expression", [
                    "table:name": key,
                    "table:expression": OpenFormulaConverter.toOpenFormula(expr, definedNames: definedNames)
                ], elements: [])
            }
            if !localNamed.isEmpty {
                nodes.append(XMLElement(odfName: "table:named-expressions", [:], elements: localNamed))
            }
        }

        var tableAttrs: [String: String] = ["table:name": sheet.name]
        if sheet.isHidden || sheet.visibility != .visible {
            tableAttrs["table:style-name"] = registry.internTableStyle(display: false)
        }
        return XMLElement(odfName: "table:table", tableAttrs, elements: nodes)
    }

    private func buildSparseColumnNodes(
        sheet: Worksheet,
        maxCol: Int,
        registry: inout ODFWriterRegistry
    ) -> [XMLElement] {
        let specialCols = Set(sheet.columnWidths.keys).union(sheet.hiddenColumns)
            .filter { $0 >= 1 && $0 <= maxCol }
            .sorted()
        if specialCols.isEmpty {
            let attrs = maxCol > 1 ? ["table:number-columns-repeated": "\(maxCol)"] : [:]
            return [XMLElement(odfName: "table:table-column", attrs, elements: [])]
        }

        var nodes: [XMLElement] = []
        var cursor = 1
        for col in specialCols {
            if col > cursor {
                let gap = col - cursor
                let gapAttrs = gap > 1 ? ["table:number-columns-repeated": "\(gap)"] : [:]
                nodes.append(XMLElement(odfName: "table:table-column", gapAttrs, elements: []))
            }
            var attrs: [String: String] = [:]
            if sheet.hiddenColumns.contains(col) || (sheet.columnWidths[col] ?? 1) <= 0 {
                attrs["table:visibility"] = "collapse"
            } else if let chars = sheet.columnWidths[col], chars > 0 {
                attrs["table:style-name"] = registry.internColumnStyle(widthPt: chars * 7.0)
            }
            nodes.append(XMLElement(odfName: "table:table-column", attrs, elements: []))
            cursor = col + 1
        }
        if cursor <= maxCol {
            let tail = maxCol - cursor + 1
            let tailAttrs = tail > 1 ? ["table:number-columns-repeated": "\(tail)"] : [:]
            nodes.append(XMLElement(odfName: "table:table-column", tailAttrs, elements: []))
        }
        return nodes
    }

    private func serializeSparseRow(
        row: Int,
        sheet: Worksheet,
        rowCells: [Int: Cell],
        rowOrigins: [Int: MergeSpan],
        rowCovered: Set<Int>,
        definedNames: Set<String>,
        registry: inout ODFWriterRegistry
    ) -> XMLElement {
        var rowAttrs: [String: String] = [:]
        if sheet.hiddenRows.contains(row) || (sheet.rowHeights[row] ?? 1) <= 0 {
            rowAttrs["table:visibility"] = "collapse"
        } else if let height = sheet.rowHeights[row], height > 0 {
            rowAttrs["table:style-name"] = registry.internRowStyle(heightPt: height)
        }

        let activeCols = Set(rowCells.keys).union(rowOrigins.keys).union(rowCovered).sorted()
        guard !activeCols.isEmpty else {
            return XMLElement(odfName: "table:table-row", rowAttrs, elements: [
                XMLElement(odfName: "table:table-cell", [:], elements: [])
            ])
        }

        var cells: [XMLElement] = []
        var colCursor = 1
        for activeCol in activeCols {
            if activeCol > colCursor {
                let gap = activeCol - colCursor
                let gapAttrs = gap > 1 ? ["table:number-columns-repeated": "\(gap)"] : [:]
                cells.append(XMLElement(odfName: "table:table-cell", gapAttrs, elements: []))
            }
            if rowCovered.contains(activeCol) {
                cells.append(XMLElement(odfName: "table:covered-table-cell", [:], elements: []))
            } else {
                let cell = rowCells[activeCol] ?? Cell(.blank)
                cells.append(serializeCell(cell, span: rowOrigins[activeCol], definedNames: definedNames, registry: &registry))
            }
            colCursor = activeCol + 1
        }
        return XMLElement(odfName: "table:table-row", rowAttrs, elements: cells)
    }

    private func serializeCell(
        _ cell: Cell,
        span: MergeSpan?,
        definedNames: Set<String>,
        registry: inout ODFWriterRegistry
    ) -> XMLElement {
        var attrs: [String: String] = [:]
        if let spanInfo = span {
            if spanInfo.colSpan > 1 { attrs["table:number-columns-spanned"] = "\(spanInfo.colSpan)" }
            if spanInfo.rowSpan > 1 { attrs["table:number-rows-spanned"] = "\(spanInfo.rowSpan)" }
        }
        if let formula = cell.formula, !formula.isEmpty {
            attrs["table:formula"] = OpenFormulaConverter.toOpenFormula(formula, definedNames: definedNames)
        }
        if let styleName = registry.internCellStyle(cell.style) {
            attrs["table:style-name"] = styleName
        }

        let displayStr = applyCellValueAttributes(cell.value, into: &attrs)
        var children: [XMLElement] = []
        if let text = displayStr {
            children = buildCellParagraphs(text: text, hyperlink: cell.hyperlink)
        } else if let href = cell.hyperlink, !href.isEmpty {
            children = buildCellParagraphs(text: href, hyperlink: href)
        }
        return XMLElement(odfName: "table:table-cell", attrs, elements: children)
    }

    private func applyCellValueAttributes(_ value: CellValue, into attrs: inout [String: String]) -> String? {
        switch value {
        case .blank:
            return nil
        case .number(let num):
            attrs["office:value-type"] = "float"
            let clean = (num.isFinite && num == num.rounded() && abs(num) < 1e15) ? String(Int64(num)) : String(num)
            attrs["office:value"] = clean
            return clean
        case .boolean(let flag):
            attrs["office:value-type"] = "boolean"
            attrs["office:boolean-value"] = flag ? "true" : "false"
            return flag ? "TRUE" : "FALSE"
        case .error(let err):
            attrs["office:value-type"] = "string"
            return err
        case .text(let str):
            attrs["office:value-type"] = "string"
            return str
        case .date(let date):
            let iso = OPCPackage.formatW3CDTF(date)
            attrs["office:value-type"] = "date"
            attrs["office:date-value"] = String(iso.prefix(10))
            return String(iso.prefix(10))
        }
    }

    private func buildCellParagraphs(text: String, hyperlink: String?) -> [XMLElement] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let segs = ODFXML.encodeTextSegments(String(line), spanStyleName: nil)
            if let href = hyperlink, !href.isEmpty {
                let inner = segs.isEmpty ? [XMLElement.odfText("text:span", [:], href)] : segs
                return XMLElement(odfName: "text:p", [:], elements: [
                    XMLElement(odfName: "text:a", ["xlink:type": "simple", "xlink:href": href], elements: inner)
                ])
            }
            return XMLElement(odfName: "text:p", [:], elements: segs)
        }
    }
}

// MARK: - Direct Typed .odp Writer (Zero Mirror Reflection)

struct ODPContentWriter {
    func write(_ presentation: Presentation) throws(OfficeError) -> Data {
        var registry = ODFWriterRegistry()
        let dims = ODFPageDimensions(
            widthPt: max(72, presentation.slideSize.width.points),
            heightPt: max(72, presentation.slideSize.height.points)
        )
        let pages = presentation.slides.enumerated().map { idx, slide in
            serializeSlide(slide, pageIndex: idx + 1, dims: dims, registry: &registry)
        }
        return try registry.finalizePackage(
            format: .odp,
            properties: presentation.properties,
            pageDims: dims,
            bodyChild: XMLElement(odfName: "office:presentation", [:], elements: pages)
        )
    }

    private func serializeSlide(
        _ slide: Slide,
        pageIndex: Int,
        dims: ODFPageDimensions,
        registry: inout ODFWriterRegistry
    ) -> XMLElement {
        var nodes: [XMLElement] = []
        let contentW = max(120.0, dims.widthPt - 96.0)

        if let title = slide.title, !title.isEmpty {
            let tStyle = registry.internTextStyle(ODFTextFormatSpec(bold: true, fontSize: 28))
            nodes.append(makeTextFrame(
                presClass: "title",
                rect: ODFFrameRect(xPt: 48, yPt: 32, widthPt: contentW, heightPt: 68),
                paragraphs: [XMLElement(odfName: "text:p", [:], elements: ODFXML.encodeTextSegments(title, spanStyleName: tStyle))]
            ))
        }
        if let subtitle = slide.subtitle, !subtitle.isEmpty {
            let sStyle = registry.internTextStyle(ODFTextFormatSpec(fontSize: 20))
            nodes.append(makeTextFrame(
                presClass: "subtitle",
                rect: ODFFrameRect(xPt: 48, yPt: 108, widthPt: contentW, heightPt: 48),
                paragraphs: [XMLElement(odfName: "text:p", [:], elements: ODFXML.encodeTextSegments(subtitle, spanStyleName: sStyle))]
            ))
        }
        for (idx, elem) in slide.elements.enumerated() {
            nodes.append(contentsOf: serializeElement(elem, fallbackY: 164.0 + Double(idx) * 90.0, registry: &registry))
        }
        if let notes = slide.notes {
            let noteParas = serializeTextBody(notes.body, registry: &registry)
            if !noteParas.isEmpty {
                nodes.append(XMLElement(odfName: "presentation:notes", [:], elements: [
                    makeTextFrame(
                        presClass: "notes",
                        rect: ODFFrameRect(xPt: 48, yPt: 360, widthPt: 500, heightPt: 200),
                        paragraphs: noteParas
                    )
                ]))
            }
        }
        var pageAttrs: [String: String] = ["draw:name": "page\(pageIndex)", "draw:master-page-name": "Standard"]
        if slide.isHidden { pageAttrs["presentation:visibility"] = "hidden" }
        return XMLElement(odfName: "draw:page", pageAttrs, elements: nodes)
    }

    private func makeTextFrame(presClass: String?, rect: ODFFrameRect, paragraphs: [XMLElement]) -> XMLElement {
        var attrs = rectAttributes(rect)
        if let cls = presClass { attrs["presentation:class"] = cls }
        return XMLElement(odfName: "draw:frame", attrs, elements: [
            XMLElement(odfName: "draw:text-box", [:], elements: paragraphs)
        ])
    }

    private func frameToRect(_ frame: SlideFrame, fallbackY: Double) -> ODFFrameRect {
        let wPt = frame.width.points
        let hPt = frame.height.points
        return ODFFrameRect(
            xPt: wPt > 0 ? frame.x.points : 64.0,
            yPt: hPt > 0 ? frame.y.points : fallbackY,
            widthPt: wPt > 0 ? wPt : 832.0,
            heightPt: hPt > 0 ? hPt : 96.0
        )
    }

    private func serializeElement(
        _ element: SlideElement,
        fallbackY: Double,
        registry: inout ODFWriterRegistry
    ) -> [XMLElement] {
        switch element {
        case .textBox(let box):
            let rect = frameToRect(box.frame, fallbackY: fallbackY)
            return [makeTextFrame(presClass: nil, rect: rect, paragraphs: serializeTextBody(box.text, registry: &registry))]

        case .shape(let shape):
            let rect = frameToRect(shape.frame, fallbackY: fallbackY)
            var shapeChildren: [XMLElement] = []
            if let body = shape.text, !body.plainText.isEmpty {
                shapeChildren.append(contentsOf: serializeTextBody(body, registry: &registry))
            }
            let odfGeomType: String = switch shape.geometry.ooxmlName {
            case "ellipse": "ellipse"
            case "roundRect": "round-rectangle"
            case "diamond": "diamond"
            case "triangle": "isosceles-triangle"
            default: "rectangle"
            }
            shapeChildren.append(XMLElement(
                odfName: "draw:enhanced-geometry",
                ["draw:type": odfGeomType],
                elements: []
            ))
            return [XMLElement(odfName: "draw:custom-shape", rectAttributes(rect), elements: shapeChildren)]

        case .picture(let pic):
            guard !pic.image.data.isEmpty else { return [] }
            let rect = frameToRect(pic.frame, fallbackY: fallbackY)
            let path = registry.registerImage(pic.image.data)
            return [XMLElement(odfName: "draw:frame", rectAttributes(rect), elements: [
                XMLElement(odfName: "draw:image", [
                    "xlink:href": path, "xlink:type": "simple",
                    "xlink:show": "embed", "xlink:actuate": "onLoad"
                ], elements: [])
            ])]

        case .table(let tblElem):
            let rows = tblElem.table.rows.map { row in row.cells.map(\.text.plainText) }
            guard !rows.isEmpty else { return [] }
            let rect = frameToRect(tblElem.frame, fallbackY: fallbackY)
            let cols = rows.map(\.count).max() ?? 1
            var tblChildren: [XMLElement] = [
                XMLElement(odfName: "table:table-column", cols > 1 ? ["table:number-columns-repeated": "\(cols)"] : [:], elements: [])
            ]
            for row in rows {
                let cells = row.map { str in
                    XMLElement(odfName: "table:table-cell", [:], elements: [
                        XMLElement(odfName: "text:p", [:], elements: ODFXML.encodeTextSegments(str, spanStyleName: nil))
                    ])
                }
                tblChildren.append(XMLElement(odfName: "table:table-row", [:], elements: cells))
            }
            return [XMLElement(odfName: "draw:frame", rectAttributes(rect), elements: [
                XMLElement(odfName: "table:table", [:], elements: tblChildren)
            ])]

        case .group(let grp):
            let groupChildren = grp.elements.enumerated().flatMap { idx, child in
                serializeElement(child, fallbackY: fallbackY + Double(idx) * 40.0, registry: &registry)
            }
            guard !groupChildren.isEmpty else { return [] }
            return [XMLElement(odfName: "draw:g", [:], elements: groupChildren)]

        case .chart, .connector:
            return []

        case .preserved(let pres):
            return pres.fallbackElements.enumerated().flatMap { idx, child in
                serializeElement(child, fallbackY: fallbackY + Double(idx) * 40.0, registry: &registry)
            }
        }
    }

    private func rectAttributes(_ rect: ODFFrameRect) -> [String: String] {
        [
            "svg:x": ODFXML.formatPoints(rect.xPt),
            "svg:y": ODFXML.formatPoints(rect.yPt),
            "svg:width": ODFXML.formatPoints(max(1, rect.widthPt)),
            "svg:height": ODFXML.formatPoints(max(1, rect.heightPt))
        ]
    }

    private func serializeTextBody(_ body: TextBody, registry: inout ODFWriterRegistry) -> [XMLElement] {
        body.paragraphs.map { para in
            var nodes: [XMLElement] = []
            for run in para.runs {
                let text = run.plainText
                guard !text.isEmpty else { continue }
                let style = run.style
                let styleName = registry.internTextStyle(ODFTextFormatSpec(
                    bold: style.isBold ?? false,
                    italic: style.isItalic ?? false,
                    underline: style.isUnderlined ?? false,
                    fontSize: style.fontSize,
                    fontName: style.fonts.latin
                ))
                let segs = ODFXML.encodeTextSegments(text, spanStyleName: styleName)
                if case .url(let href, _) = run.hyperlink, !href.isEmpty {
                    nodes.append(XMLElement(odfName: "text:a", ["xlink:type": "simple", "xlink:href": href], elements: segs))
                } else {
                    nodes.append(contentsOf: segs)
                }
            }
            return XMLElement(odfName: "text:p", [:], elements: nodes)
        }
    }
}
