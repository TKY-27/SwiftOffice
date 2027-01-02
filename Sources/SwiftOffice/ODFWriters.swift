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

    struct NoteMaps {
        var comments: [Int: WordComment] = [:]
        var footnotes: [Int: WordNote] = [:]
        var endnotes: [Int: WordNote] = [:]
    }

    func write(_ original: WordDocument, report: ConversionIssues? = nil, password: String? = nil) throws(OfficeError) -> Data {
        // Text that was copied from another document may refer to its notes by numbers that are taken here.
        let (document, hasStray, _) = original.resolvingReferences(keepsOrphans: true)
        var registry = ODFWriterRegistry(password: password, report: report)
        if hasStray { registry.dropped("References to notes that were not copied") }
        registry.listNumbers = WordListNumbers(document)
        try registry.registerParagraphStyles(document)
        var notes = NoteMaps()
        for item in document.comments { notes.comments[item.id] = item }
        for item in document.footnotes { notes.footnotes[item.id] = item }
        for item in document.endnotes { notes.endnotes[item.id] = item }

        let bodyNodes = body(document, notes: notes, registry: &registry)

        let page = document.sections.first?.pageSetup ?? .letter
        var dims = ODFPageDimensions(widthPt: 612, heightPt: 792)
        if page.width.isFinite, page.height.isFinite, page.width > 0, page.height > 0 {
            dims = ODFPageDimensions(widthPt: page.width, heightPt: page.height, margins: page.margins)
        }
        return try registry.finalizePackage(
            format: .odt,
            properties: document.properties,
            pageDims: dims,
            bodyChild: XMLElement(odfName: "office:text", [:], elements: bodyNodes)
        )
    }

    func serializeBlocks(
        _ blocks: [WordBlock],
        notes: NoteMaps,
        registry: inout ODFWriterRegistry
    ) -> [SwiftOfficeCore.XMLElement] {
        guard registry.depth < 64 else { registry.tooDeep = true; return [] }
        registry.depth += 1
        defer { registry.depth -= 1 }
        var out: [XMLElement] = []
        var pendingList: [ListEntry] = []
        for block in blocks {
            if case .paragraph(let para) = block, let list = para.list {
                pendingList.append(ListEntry(item: list, paragraph: para))
                continue
            }
            if !pendingList.isEmpty {
                out += buildLists(pendingList, notes: notes, registry: &registry)
                pendingList.removeAll()
            }
            registry.listNumbers.endAnonymousLists()
            switch block {
            case .paragraph(let para):
                out += serializeParagraph(para, notes: notes, registry: &registry)
            case .table(let table):
                out.append(serializeTable(table, notes: notes, registry: &registry))
            case .pageBreak:
                out += serializeParagraph(WordParagraph(content: [.pageBreak]), notes: notes, registry: &registry)
            case .preserved(let node):
                out.append(XMLElement(odfName: "text:p", [:], elements: registry.preservedText(node)))
            }
        }
        if !pendingList.isEmpty { out += buildLists(pendingList, notes: notes, registry: &registry) }
        return out
    }

    /// Text beside the body, which counts its lists on its own.
    func serializeStory(
        _ blocks: [WordBlock], notes: NoteMaps, registry: inout ODFWriterRegistry
    ) -> [SwiftOfficeCore.XMLElement] {
        let outer = registry.listNumbers
        registry.listNumbers.startStory()
        defer { registry.listNumbers = outer }
        return serializeBlocks(blocks, notes: notes, registry: &registry)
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
            var indents: [Int: (left: Double, first: Double)] = [:]
            // A new list, also one inside an item, starts at 1.
            var next = 1
            while idx < entries.count, entries[idx].item.kind == rootKind {
                let level = max(0, min(8, entries[idx].item.level))
                let paragraph = entries[idx].paragraph
                if let indent = registry.wordStyles?.listIndents(paragraph) {
                    if let previous = indents[level], previous != indent { break }
                    indents[level] = indent
                }
                var nodes = serializeParagraph(paragraph, notes: notes, registry: &registry)
                var attributes: [String: String] = [:]
                if rootKind == .numbered {
                    let number = registry.listNumbers.next(for: entries[idx].item)
                    if number != (level == 0 ? next : 1), (0...Int(Int32.max)).contains(number) {
                        attributes["text:start-value"] = String(number)
                    }
                    if level == 0 { next = number &+ 1 }
                }
                for _ in 0 ..< level {
                    let item = XMLElement(odfName: "text:list-item", attributes, elements: nodes)
                    nodes = [XMLElement(odfName: "text:list", [:], elements: [item])]
                    attributes = [:]
                }
                items.append(XMLElement(odfName: "text:list-item", attributes, elements: nodes))
                idx += 1
            }
            let styleName = "L\(registry.autoStyles.count + 1)"
            registry.autoStyles.append(makeListStyle(name: styleName, numbered: rootKind == .numbered, indents: indents))
            result.append(XMLElement(odfName: "text:list", ["text:style-name": styleName], elements: items))
        }
        return result
    }

    private func pictureFrame(
        _ asset: ImageAsset, width: Double, height: Double, registry: inout ODFWriterRegistry
    ) -> XMLElement {
        XMLElement(odfName: "draw:frame", [
            "text:anchor-type": "as-char",
            "svg:width": ODFXML.formatPoints(width),
            "svg:height": ODFXML.formatPoints(height)
        ], elements: [
            XMLElement(odfName: "draw:image", [
                "xlink:href": registry.registerImage(asset.data), "xlink:type": "simple",
                "xlink:show": "embed", "xlink:actuate": "onLoad"
            ], elements: [])
        ])
    }

    private func appendRun(_ run: WordRun, registry: inout ODFWriterRegistry, into children: inout [XMLElement]) {
        if run.contentControl != nil { registry.flattenControl() }
        guard !run.text.isEmpty else { return }
        let styleName = registry.internTextStyle(run.format)
        let segs = ODFXML.encodeTextSegments(run.text, spanStyleName: styleName)
        if let href = run.hyperlink, !href.isEmpty {
            children.append(XMLElement(odfName: "text:a", ["xlink:type": "simple", "xlink:href": href], elements: segs))
        } else {
            children.append(contentsOf: segs)
        }
    }

    func appendInline(
        _ inline: WordInline,
        notes: NoteMaps,
        registry: inout ODFWriterRegistry,
        into children: inout [SwiftOfficeCore.XMLElement]
    ) {
        guard registry.depth < 64 else { registry.tooDeep = true; return }
        registry.depth += 1
        defer { registry.depth -= 1 }
        switch inline {
        case .text(let run):
            startComments(run.commentIDs, notes: notes, registry: &registry, into: &children)
            appendRun(run, registry: &registry, into: &children)
        case .lineBreak:
            children.append(XMLElement(odfName: "text:line-break", [:], elements: []))
        case .tab:
            children.append(XMLElement(odfName: "text:tab", [:], elements: []))
        case .pageBreak, .columnBreak:
            // Visible breaks are handled by serializeParagraph before serializing the runs.
            registry.dropped("Breaks in deleted text")
        case .image(let wordImg):
            guard !wordImg.image.data.isEmpty else { registry.dropped("Empty picture"); return }
            children.append(pictureFrame(wordImg.image, width: wordImg.width, height: wordImg.height, registry: &registry))
        case .shape(let shape):
            // ODF frames have no picture fill of their own, so the picture goes in front of the text.
            if let fill = shape.fillImage, !fill.data.isEmpty {
                children.append(pictureFrame(fill, width: shape.width, height: shape.height, registry: &registry))
            }
            registry.report?.warn("ODF_SHAPE_SIMPLIFIED", "Word shapes keep their picture fill and text only.")
            guard !shape.textBlocks.isEmpty else { break }
            children.append(XMLElement(odfName: "draw:frame", [
                "text:anchor-type": "as-char", "svg:width": ODFXML.formatPoints(max(1, shape.width))
            ], elements: [
                XMLElement(odfName: "draw:text-box", [
                    "fo:min-height": ODFXML.formatPoints(max(1, shape.height))
                ], elements: serializeStory(shape.textBlocks, notes: notes, registry: &registry))
            ]))
        case .commentReference(let reference):
            if registry.openComments.remove(reference.id) != nil {
                children.append(XMLElement(odfName: "office:annotation-end", ["office:name": "comment\(reference.id)"]))
            } else if let comment = notes.comments[reference.id] {
                children.append(serializeAnnotation(comment, registry: &registry))
            } else {
                registry.dropped("Comment references without a matching body")
            }
        case .footnoteReference(let reference):
            if let note = notes.footnotes[reference.id] {
                children.append(serializeNote(note, comments: notes.comments, noteClass: "footnote", prefix: "ftn", registry: &registry))
            } else {
                registry.dropped("Footnote references without a matching body")
            }
        case .endnoteReference(let reference):
            if let note = notes.endnotes[reference.id] {
                children.append(serializeNote(note, comments: notes.comments, noteClass: "endnote", prefix: "edn", registry: &registry))
            } else {
                registry.dropped("Endnote references without a matching body")
            }
        case .field(let field):
            children += fieldNodes(field, report: registry.report)
        case .ruby(let ruby):
            children.append(XMLElement(odfName: "text:ruby", [:], elements: [
                .odfText("text:ruby-base", [:], ruby.base), .odfText("text:ruby-text", [:], ruby.phonetic)
            ]))
        case .revision(let change):
            appendRevision(change, notes: notes, registry: &registry, into: &children)
        case .math(let math):
            registry.report?.warn("ODF_MATH_AS_TEXT", "Equations become plain text.")
            children += ODFXML.encodeTextSegments(math.text, spanStyleName: nil)
        case .preserved(let element):
            children += registry.preservedText(element)
        case .chart(let item):
            if let frame = registry.chartFrame(item.chart, width: item.width, height: item.height,
                                               name: item.altText, attributes: ["text:anchor-type": "as-char"]) {
                children.append(frame)
            }
        }
    }

    func startComments(
        _ ids: [Int], notes: NoteMaps, registry: inout ODFWriterRegistry, into children: inout [SwiftOfficeCore.XMLElement]
    ) {
        for id in ids {
            guard let comment = notes.comments[id], registry.openComments.insert(id).inserted else { continue }
            var node = serializeAnnotation(comment, registry: &registry)
            node.attributes.append(XMLAttribute("office:name", "comment\(id)"))
            children.append(node)
        }
    }

    private func serializeAnnotation(_ comment: WordComment, registry: inout ODFWriterRegistry) -> XMLElement {
        var elems: [XMLElement] = []
        if !comment.author.isEmpty {
            elems.append(XMLElement.odfText("dc:creator", [:], comment.author))
        }
        if let date = comment.date {
            elems.append(XMLElement.odfText("dc:date", [:], OPCPackage.formatW3CDTF(date)))
        }
        let bodyBlocks = serializeStory(comment.blocks, notes: NoteMaps(), registry: &registry).map { block in
            if block.localName == "p" || block.localName == "list" { return block }
            registry.report?.warn("ODF_ANNOTATION_AS_TEXT", "Headings and tables in comments become plain text.")
            return XMLElement.odfText("text:p", [:], block.textContent)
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
        comments: [Int: WordComment],
        noteClass: String,
        prefix: String,
        registry: inout ODFWriterRegistry
    ) -> XMLElement {
        var bodyBlocks = serializeStory(note.blocks, notes: NoteMaps(comments: comments), registry: &registry)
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
        if table.contentControl != nil { registry.flattenControl() }
        let maxCols = table.rows.reduce(1) { cur, row in
            max(cur, row.cells.reduce(0) { $0 + $1.columnSpan })
        }
        var children: [XMLElement] = []
        for index in 0..<max(maxCols, table.columnWidths.count) {
            var attrs: [String: String] = [:]
            if table.columnWidths.indices.contains(index), table.columnWidths[index] > 0 {
                attrs["table:style-name"] = registry.internColumnStyle(widthPt: table.columnWidths[index])
            }
            children.append(XMLElement(odfName: "table:table-column", attrs))
        }
        var headerRows: [XMLElement] = []
        var bodyRows: [XMLElement] = []

        for (rIdx, row) in table.rows.enumerated() {
            var cellNodes: [XMLElement] = []
            var gridCol = 0
            for cell in row.cells {
                let cSpan = cell.columnSpan
                if cell.verticalMerge == .continue {
                    for _ in 0 ..< cSpan {
                        cellNodes.append(XMLElement(odfName: "table:covered-table-cell", [:], elements: []))
                    }
                    gridCol += cSpan
                    continue
                }
                var attrs: [String: String] = [:]
                let rSpan = cell.verticalMerge == .restart
                    ? computeVerticalRowSpan(in: table.rows, startRow: rIdx, targetGridCol: gridCol) : 1
                attrs["table:style-name"] = registry.wordCellStyle(
                    cell, table: table, row: rIdx, columns: gridCol..<(gridCol + cSpan), width: maxCols, rowSpan: rSpan
                )
                if cSpan > 1 { attrs["table:number-columns-spanned"] = "\(cSpan)" }
                if rSpan > 1 { attrs["table:number-rows-spanned"] = "\(rSpan)" }
                var blocks = serializeBlocks(cell.blocks, notes: notes, registry: &registry)
                if blocks.isEmpty { blocks.append(XMLElement(odfName: "text:p", [:], elements: [])) }
                cellNodes.append(XMLElement(odfName: "table:table-cell", attrs, elements: blocks))
                for _ in 1 ..< cSpan { cellNodes.append(XMLElement(odfName: "table:covered-table-cell", [:], elements: [])) }
                gridCol += cSpan
            }
            var rowElem = XMLElement(odfName: "table:table-row", [:], elements: cellNodes)
            if let height = row.height, height > 0, height.isFinite {
                rowElem[attribute: "table:style-name"] = registry.internRowStyle(heightPt: height, exact: row.isExactHeight)
            }
            if row.isHeader && bodyRows.isEmpty { headerRows.append(rowElem) } else { bodyRows.append(rowElem) }
        }
        if !headerRows.isEmpty { children.append(XMLElement(odfName: "table:table-header-rows", [:], elements: headerRows)) }
        children.append(contentsOf: bodyRows)
        var node = XMLElement(odfName: "table:table", [:], elements: children)
        if let alignment = table.alignment {
            node[attribute: "table:style-name"] = registry.internTableStyle(display: true, alignment: alignment)
        }
        return node
    }

    private func computeVerticalRowSpan(in rows: [WordTableRow], startRow: Int, targetGridCol: Int) -> Int {
        var span = 1
        var rIdx = startRow + 1
        while rIdx < rows.count {
            var col = 0
            var matchedContinue = false
            for cell in rows[rIdx].cells {
                let cSpan = cell.columnSpan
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

    private func makeListStyle(name: String, numbered: Bool, indents: [Int: (left: Double, first: Double)]) -> XMLElement {
        let tag = numbered ? "text:list-level-style-number" : "text:list-level-style-bullet"
        let levels = (1 ... ((indents.keys.max() ?? 0) + 1)).map { lvl -> XMLElement in
            var attrs: [String: String] = ["text:level": "\(lvl)"]
            if numbered {
                attrs["style:num-suffix"] = "."
                attrs["style:num-format"] = "1"
            } else {
                attrs["text:bullet-char"] = "\u{2022}"
            }
            let left = ODFXML.formatOffset(indents[lvl - 1]?.left ?? Double(lvl * 36))
            let first = ODFXML.formatOffset(indents[lvl - 1]?.first ?? -18)
            let alignment = XMLElement(odfName: "style:list-level-label-alignment", [
                "fo:margin-left": left, "fo:text-indent": first,
                "text:label-followed-by": "listtab", "text:list-tab-stop-position": left
            ])
            return XMLElement(odfName: tag, attrs, elements: [
                XMLElement(odfName: "style:list-level-properties", [
                    "text:list-level-position-and-space-mode": "label-alignment"
                ], elements: [alignment])
            ])
        }
        return XMLElement(odfName: "text:list-style", ["style:name": name], elements: levels)
    }
}

// MARK: - Sparse .ods Writer

struct ODSContentWriter {
    private struct MergeSpan {
        var colSpan: Int
        var rowSpan: Int
    }

    private func calculationSettings(_ workbook: Workbook) -> XMLElement? {
        var settings: [XMLElement] = []
        if workbook.uses1904DateSystem {
            settings.append(XMLElement(odfName: "table:null-date", ["table:date-value": "1904-01-01"], elements: []))
        }
        if let iteration = workbook.iteration {
            settings.append(XMLElement(odfName: "table:iteration", [
                "table:status": "enable", "table:steps": String(iteration.maxIterations),
                "table:maximum-difference": String(iteration.maxChange)
            ], elements: []))
        }
        guard !settings.isEmpty || workbook.precisionAsShown else { return nil }
        let precision = workbook.precisionAsShown ? ["table:precision-as-shown": "true"] : [:]
        return XMLElement(odfName: "table:calculation-settings", precision, elements: settings)
    }

    func write(_ workbook: Workbook, report: ConversionIssues? = nil, password: String? = nil) throws(OfficeError) -> Data {
        var registry = ODFWriterRegistry(password: password, report: report)
        var children: [XMLElement] = []
        let originals = workbook.sheets
        let (workbook, isComplete) = workbook.withPlainReferences()
        if !isComplete { registry.dropped("Formulas with links to other workbooks or to missing parts of tables") }
        let names = workbook.allNames
        let workbookNames = Set(names.keys.map { $0.uppercased() })

        if let settings = ODFSheetSettings.document(workbook.sheets) {
            let data = try XMLWriter.serialize(settings)
            registry.mediaEntries.append(ODFMediaEntry(path: "settings.xml", mediaType: "text/xml", data: data))
        }
        if let settings = calculationSettings(workbook) { children.append(settings) }
        let hasCharts = workbook.sheets.contains { sheet in
            sheet.drawings.contains { if case .chart = $0.content { true } else { false } }
        }
        let resolved: Workbook?
        do {
            resolved = hasCharts ? try workbook.resolvedChartReferences() : nil
        } catch OfficeError.limitExceeded(let detail) {
            throw .limitExceeded(detail)
        } catch {
            report?.warn("ODF_CHART_CACHE", "Linked charts may use their last saved values.")
            resolved = nil
        }
        var validations: [XMLElement] = []
        let validationIndex = children.count
        let pivots = Set(workbook.pivotTables.map(\.targetSheetName))
        if workbook.interleavedLogicalTabNames.count > workbook.sheets.count { registry.dropped("Non-worksheet tabs") }
        for (index, sheet) in workbook.sheets.enumerated() {
            report?.location = .sheet(index, name: sheet.name)
            if pivots.contains(sheet.name) { registry.dropped("Interactive pivot tables") }
            if !sheet.sparklineGroups.isEmpty { registry.dropped("Sparklines") }
            if sheet.hasDataTables { registry.dropped("The calculation of what-if data tables") }
            if !sheet.tables.isEmpty { registry.dropped("Structured table definitions") }
            if sheet.autoFilterRange != nil { registry.dropped("AutoFilter settings") }
            if sheet.tabColor != nil { registry.dropped("Sheet tab colors") }
            if sheet.pageSetup != nil { registry.dropped("Worksheet print settings") }
            if sheet.hasPrintedHeaderOrFooter { registry.dropped("Worksheet headers and footers") }
            let knownNames = workbookNames.union(sheet.allNames.keys.map { $0.uppercased() })
            var spans: [ODFRuleSpan] = []
            for rule in sheet.dataValidations {
                let name = "val\(validations.count + 1)"
                guard let node = ODFSheetRules.validation(rule, name: name, sheet: sheet.name) else {
                    registry.dropped("Unsupported data validation conditions")
                    continue
                }
                validations.append(node)
                for range in rule.ranges { spans.append(ODFRuleSpan(range: range, validation: name)) }
            }
            let formats = ODFSheetRules.formats(sheet, spans: &spans, registry: &registry)
            var table = try serializeSheet(sheet, spans: spans, upperNames: knownNames, registry: &registry)
            table[attribute: "table:print-ranges"] = ODFSheetSettings.printRanges(originals[index], report: report)
            table.children += formats.map(XMLChild.element)
            let drawings = resolved?[sheet: sheet.name]?.drawings ?? sheet.drawings
            let shapes = registry.sheetDrawings(drawings, on: sheet)
            table.children.insert(contentsOf: shapes.map(XMLChild.element), at: 0)
            children.append(table)
        }
        if !validations.isEmpty {
            children.insert(XMLElement(odfName: "table:content-validations", [:], elements: validations), at: validationIndex)
        }
        if let global = namedExpressions(names, upperNames: workbookNames, report: report) { children.append(global) }
        return try registry.finalizePackage(
            format: .ods,
            properties: workbook.properties,
            pageDims: ODFPageDimensions(widthPt: 595, heightPt: 842),
            bodyChild: XMLElement(odfName: "office:spreadsheet", [:], elements: children)
        )
    }

    private func namedExpressions(_ names: [String: String], upperNames: Set<String>, report: ConversionIssues?) -> XMLElement? {
        let nodes = names.keys.sorted().compactMap { key -> XMLElement? in
            guard let expr = names[key], !expr.isEmpty else { return nil }
            let value = OpenFormulaConverter.toOpenFormula(expr, upperNames: upperNames, forStorage: true)
            guard !value.isEmpty else {
                report?.warn("ODF_CONTENT_DROPPED", "A named expression contains a spill or implicit-intersection operator.")
                return nil
            }
            return XMLElement(odfName: "table:named-expression", ["table:name": key, "table:expression": value])
        }
        return nodes.isEmpty ? nil : XMLElement(odfName: "table:named-expressions", [:], elements: nodes)
    }

    private func serializeSheet(
        _ sheet: Worksheet,
        spans: [ODFRuleSpan],
        upperNames: Set<String>,
        registry: inout ODFWriterRegistry
    ) throws(OfficeError) -> XMLElement {
        var cellsByRow: [Int: [Int: Cell]] = [:]
        var activeRowSet: Set<Int> = []
        var maxCol = 0

        for (addr, cell) in sheet.cells {
            if case .date(let date) = cell.value, !(-62_135_596_800.0..<253_402_300_800.0).contains(date.timeIntervalSince1970) {
                throw .unsupportedConversion("Date outside the supported calendar at \(addr)")
            }
            cellsByRow[addr.row, default: [:]][addr.column] = cell
            activeRowSet.insert(addr.row)
            if addr.column > maxCol { maxCol = addr.column }
        }
        // A comment on an empty address still needs a `<table:table-cell>` to carry its annotation.
        for addr in sheet.comments.keys where cellsByRow[addr.row]?[addr.column] == nil {
            cellsByRow[addr.row, default: [:]][addr.column] = Cell(.blank)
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
        var merges: [CellRange] = []
        // Rows between two of these numbers look alike. Merged ranges can cover the whole sheet, so nothing here visits
        // their cells one by one.
        var boundaries = Set(activeRowSet.flatMap { [$0, $0 + 1] })
        for span in spans {
            boundaries.formUnion([span.range.start.row, span.range.end.row + 1])
            maxCol = max(maxCol, span.range.end.column)
        }
        for range in sheet.mergedRanges {
            let norm = range.normalized
            let rSpan = max(1, norm.end.row - norm.start.row + 1)
            let cSpan = max(1, norm.end.column - norm.start.column + 1)
            if norm.end.column > maxCol { maxCol = norm.end.column }
            guard rSpan > 1 || cSpan > 1 else { continue }
            originsByRow[norm.start.row, default: [:]][norm.start.column] = MergeSpan(colSpan: cSpan, rowSpan: rSpan)
            merges.append(norm)
            boundaries.formUnion([norm.start.row, norm.start.row + 1, norm.end.row + 1])
        }
        merges.sort { $0.start < $1.start }

        var nodes = buildSparseColumnNodes(sheet: sheet, maxCol: max(1, maxCol), registry: &registry)
        if boundaries.isEmpty {
            nodes.append(XMLElement(odfName: "table:table-row", [:], elements: [
                XMLElement(odfName: "table:table-cell", [:], elements: [])
            ]))
        }
        var rules = ODFActiveRules(spans)
        var pendingMerges = merges[...]
        var openMerges: [CellRange] = []
        var budget = 4 * CellAddress.maxRow
        let bands = boundaries.union([1]).sorted()
        for (row, nextRow) in zip(bands, bands.dropFirst()) {
            openMerges.removeAll { $0.end.row < row }
            while let merge = pendingMerges.first, merge.start.row <= row {
                openMerges.append(merge)
                pendingMerges = pendingMerges.dropFirst()
            }
            budget -= openMerges.count
            guard budget >= 0 else { throw .outputTooLarge }
            var node = serializeSparseRow(
                row: row,
                sheet: sheet,
                rowCells: cellsByRow[row] ?? [:],
                rowOrigins: originsByRow[row] ?? [:],
                covered: Self.coveredColumns(inRow: row, by: openMerges),
                upperNames: upperNames,
                registry: &registry
            )
            if !spans.isEmpty {
                rules.apply(to: &node, row: row, registry: &registry)
            }
            if nextRow - row > 1 {
                node.attributes.append(XMLAttribute("table:number-rows-repeated", "\(nextRow - row)"))
            }
            nodes.append(node)
        }

        let names = sheet.allNames.filter { !ODFSheetSettings.printName($0.key) }
        if let local = namedExpressions(names, upperNames: upperNames, report: registry.report) { nodes.append(local) }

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

        // Equal neighbours share one element: a file can set the width of all 16,384 columns. A width that repeats for more
        // than 256 columns is the unused rest of a sheet to our reader.
        var runs: [(attributes: [String: String], count: Int)] = []
        func add(_ attributes: [String: String], count: Int = 1) {
            guard count > 0 else { return }
            if let last = runs.indices.last, runs[last].attributes == attributes, attributes.isEmpty || runs[last].count < 256 {
                runs[last].count += count
            } else {
                runs.append((attributes, count))
            }
        }
        var cursor = 1
        for col in specialCols {
            add([:], count: col - cursor)
            var attrs: [String: String] = [:]
            if sheet.hiddenColumns.contains(col) || (sheet.columnWidths[col] ?? 1) <= 0 {
                attrs["table:visibility"] = "collapse"
            } else if let chars = sheet.columnWidths[col], chars > 0 {
                attrs["table:style-name"] = registry.internColumnStyle(widthPt: chars * 7.0)
            }
            add(attrs)
            cursor = col + 1
        }
        add([:], count: maxCol - cursor + 1)
        return runs.map { run in
            var attributes = run.attributes
            if run.count > 1 { attributes["table:number-columns-repeated"] = "\(run.count)" }
            return XMLElement(odfName: "table:table-column", attributes, elements: [])
        }
    }

    /// The columns that merged ranges hide in a row, as sorted runs with gaps between them.
    private static func coveredColumns(inRow row: Int, by merges: [CellRange]) -> [ClosedRange<Int>] {
        var runs: [ClosedRange<Int>] = []
        for merge in merges.sorted(by: { $0.start.column < $1.start.column }) {
            let first = merge.start.row == row ? merge.start.column + 1 : merge.start.column
            guard first <= merge.end.column else { continue }
            if let last = runs.last, first <= last.upperBound + 1 {
                runs[runs.count - 1] = last.lowerBound...max(last.upperBound, merge.end.column)
            } else {
                runs.append(first...merge.end.column)
            }
        }
        return runs
    }

    private func serializeSparseRow(
        row: Int,
        sheet: Worksheet,
        rowCells: [Int: Cell],
        rowOrigins: [Int: MergeSpan],
        covered: [ClosedRange<Int>],
        upperNames: Set<String>,
        registry: inout ODFWriterRegistry
    ) -> XMLElement {
        var rowAttrs: [String: String] = [:]
        if sheet.hiddenRows.contains(row) && sheet.filteredRows.contains(row) {
            rowAttrs["table:visibility"] = "filter"
        } else if sheet.hiddenRows.contains(row) || (sheet.rowHeights[row] ?? 1) <= 0 {
            rowAttrs["table:visibility"] = "collapse"
        }
        if let height = sheet.rowHeights[row], height > 0 {
            rowAttrs["table:style-name"] = registry.internRowStyle(heightPt: height)
        }

        var cells: [XMLElement] = []
        var colCursor = 1
        var runs = covered[...]
        /// Adds the cells before `column` that have no content.
        func addEmptyCells(upTo column: Int) {
            func add(_ name: String, _ count: Int) {
                guard count > 0 else { return }
                let repeats = count > 1 ? ["table:number-columns-repeated": "\(count)"] : [:]
                cells.append(XMLElement(odfName: name, repeats, elements: []))
            }
            while let run = runs.first, run.lowerBound < column {
                add("table:table-cell", run.lowerBound - colCursor)
                let start = max(colCursor, run.lowerBound), end = min(run.upperBound + 1, column)
                add("table:covered-table-cell", end - start)
                colCursor = max(colCursor, end)
                guard run.upperBound < column else { return }
                runs = runs.dropFirst()
            }
            add("table:table-cell", column - colCursor)
            colCursor = column
        }
        for activeCol in Set(rowCells.keys).union(rowOrigins.keys).sorted() {
            addEmptyCells(upTo: activeCol)
            let comment = (try? CellAddress(row: row, column: activeCol)).flatMap { sheet.comments[$0] }
            var node = serializeCell(
                rowCells[activeCol] ?? Cell(.blank), address: CellAddress(uncheckedRow: row, column: activeCol),
                span: rowOrigins[activeCol], comment: comment,
                sheetName: sheet.name, upperNames: upperNames, registry: &registry
            )
            if runs.first?.contains(activeCol) == true { node.name = "table:covered-table-cell" }
            cells.append(node)
            colCursor = activeCol + 1
        }
        if let last = covered.last?.upperBound, last >= colCursor { addEmptyCells(upTo: last + 1) }
        if cells.isEmpty { cells = [XMLElement(odfName: "table:table-cell", [:], elements: [])] }
        return XMLElement(odfName: "table:table-row", rowAttrs, elements: cells)
    }

    private func serializeCell(
        _ cell: Cell,
        address: CellAddress,
        span: MergeSpan?,
        comment: CellComment?,
        sheetName: String,
        upperNames: Set<String>,
        registry: inout ODFWriterRegistry
    ) -> XMLElement {
        var attrs: [String: String] = [:]
        if let spanInfo = span {
            if spanInfo.colSpan > 1 { attrs["table:number-columns-spanned"] = "\(spanInfo.colSpan)" }
            if spanInfo.rowSpan > 1 { attrs["table:number-rows-spanned"] = "\(spanInfo.rowSpan)" }
        }
        if registry.report != nil {
            if cell.richTextSI != nil { registry.dropped("Formatting within individual cells") }
            if cell.phoneticText != nil { registry.dropped("Cell phonetic guides") }
        }
        if let formula = cell.formula, !formula.isEmpty {
            let converted = OpenFormulaConverter.toOpenFormula(formula, upperNames: upperNames, forStorage: true)
            if converted.isEmpty {
                registry.dropped("Spill or implicit-intersection formulas (only cached values are kept)")
            } else {
                attrs["table:formula"] = converted
                if let matrix = cell.legacyArrayRange ?? cell.spillTargetRange, matrix.start == address {
                    attrs["table:number-matrix-columns-spanned"] = String(matrix.columnCount)
                    attrs["table:number-matrix-rows-spanned"] = String(matrix.rowCount)
                }
            }
        } else if case .error(let error) = cell.value {
            // LibreOffice writes an error that someone typed in the same way.
            attrs["table:formula"] = "of:=" + error.rawValue
        }
        if let styleName = registry.internCellStyle(cell.style) {
            attrs["table:style-name"] = styleName
        }

        let link = cell.hyperlink.map { OpenFormulaConverter.toOpenLink($0, sheet: sheetName) }
        let displayStr: String?
        if let format = cell.style.numberFormat, registry.showsOnlyTime(format),
           let time = ODFNumberFormats.days(of: cell.value).flatMap(ODFNumberFormats.duration) {
            attrs["office:value-type"] = "time"
            attrs["office:time-value"] = time
            displayStr = time
        } else {
            displayStr = applyCellValueAttributes(cell.value, into: &attrs)
        }
        var children: [XMLElement] = []
        if let text = displayStr {
            children = buildCellParagraphs(text: text, hyperlink: link)
        } else if let href = cell.hyperlink, !href.isEmpty {
            children = buildCellParagraphs(text: href, hyperlink: link)
        }
        if let comment {
            // ODF 1.2 §9.1.4: <office:annotation> precedes the cell's <text:p> content.
            children.insert(serializeCellAnnotation(comment), at: 0)
        }
        return XMLElement(odfName: "table:table-cell", attrs, elements: children)
    }

    private func serializeCellAnnotation(_ comment: CellComment) -> XMLElement {
        var elems: [XMLElement] = []
        if !comment.author.isEmpty {
            elems.append(XMLElement.odfText("dc:creator", [:], comment.author))
        }
        for line in comment.text.split(separator: "\n", omittingEmptySubsequences: false) {
            elems.append(XMLElement(
                odfName: "text:p",
                [:],
                elements: ODFXML.encodeTextSegments(String(line), spanStyleName: nil)
            ))
        }
        return XMLElement(odfName: "office:annotation", [:], elements: elems)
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
            attrs["calcext:value-type"] = "error"
            return err.rawValue
        case .text(let str):
            attrs["office:value-type"] = "string"
            return str
        case .date(let date):
            let iso = ExcelDateEngine.formatISO8601UTC(date)
            let value = iso.hasSuffix("T00:00:00Z") ? String(iso.prefix(10)) : iso
            attrs["office:value-type"] = "date"
            attrs["office:date-value"] = value
            return value
        }
    }

    private func buildCellParagraphs(text: String, hyperlink: String?) -> [XMLElement] {
        // Excel can store control characters, OpenDocument cannot.
        let text = String(String.UnicodeScalarView(text.unicodeScalars.filter { XMLWriter.isValidXMLScalar($0.value) }))
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let segs = ODFXML.encodeTextSegments(String(line), spanStyleName: nil)
            if let href = hyperlink, !href.isEmpty {
                var anchor = XMLElement(odfName: "text:a", ["xlink:type": "simple", "xlink:href": href], elements: [])
                // LibreOffice leaves out a `text:span` in here and shows the address.
                anchor.children = segs.isEmpty ? [.text(href)] : segs.flatMap { $0.name == "text:span" ? $0.children : [.element($0)] }
                return XMLElement(odfName: "text:p", [:], elements: [anchor])
            }
            return XMLElement(odfName: "text:p", [:], elements: segs)
        }
    }
}
