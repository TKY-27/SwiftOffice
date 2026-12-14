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

    func read(pkg: LoadedODFPackage) throws(OfficeError) -> WordDocument {
        guard let body = ODFXML.firstChild(pkg.contentRoot, local: "body"),
              let textRoot = ODFXML.firstChild(body, local: "text") else {
            throw .invalidArchive("Missing <office:text> body in .odt content.xml")
        }
        return WordDocument(blocks: try parseBlocks(in: textRoot, listStack: []), properties: pkg.properties)
    }

    private func parseBlocks(in container: XMLElement, listStack: [ListContext]) throws(OfficeError) -> [WordBlock] {
        var blocks: [WordBlock] = []
        for child in container.elementChildren {
            switch ODFXML.localName(of: child.name) {
            case "h":
                blocks.append(.paragraph(try parseParagraph(child, isHeading: true, listCtx: listStack.last)))
            case "p":
                blocks.append(.paragraph(try parseParagraph(child, isHeading: false, listCtx: listStack.last)))
            case "list":
                try parseList(child, listStack: listStack, into: &blocks)
            case "table":
                blocks.append(.table(try parseTable(child)))
            case "section":
                blocks.append(contentsOf: try parseBlocks(in: child, listStack: listStack))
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
        into blocks: inout [WordBlock]
    ) throws(OfficeError) {
        let styleName = ODFXML.attr(listElem, "text:style-name", local: "style-name") ?? listStack.last?.styleName
        var nextStack = listStack
        nextStack.append(ListContext(styleName: styleName, level: min(8, listStack.count)))
        for item in listElem.elementChildren {
            let local = ODFXML.localName(of: item.name)
            if local == "list-item" || local == "list-header" {
                blocks.append(contentsOf: try parseBlocks(in: item, listStack: nextStack))
            }
        }
    }

    private func parseParagraph(
        _ elem: XMLElement,
        isHeading: Bool,
        listCtx: ListContext?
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
        try collectInlines(from: elem, scope: scope, into: &inlines)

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
        into inlines: inout [WordInline]
    ) throws(OfficeError) {
        for node in element.children {
            if case .text(let str) = node {
                if !str.isEmpty { inlines.append(.text(WordRun(str, format: scope.format, link: scope.link))) }
            } else if case .element(let child) = node {
                try collectChildInline(child, scope: scope, into: &inlines)
            }
        }
    }

    private func collectChildInline(
        _ child: XMLElement,
        scope: InlineScope,
        into inlines: inout [WordInline]
    ) throws(OfficeError) {
        switch ODFXML.localName(of: child.name) {
        case "span":
            let spanRes = catalog.resolve(
                styleName: ODFXML.attr(child, "text:style-name", local: "style-name"),
                family: "text"
            )
            let merged = WordRunFormat(
                bold: spanRes.isBold || scope.format.bold,
                italic: spanRes.isItalic || scope.format.italic,
                underline: spanRes.isUnderline || scope.format.underline,
                fontName: spanRes.fontName ?? scope.format.fontName,
                fontSize: spanRes.fontSize ?? scope.format.fontSize,
                color: spanRes.fontColor ?? scope.format.color
            )
            try collectInlines(from: child, scope: InlineScope(format: merged, link: scope.link), into: &inlines)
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
            try collectInlines(from: child, scope: InlineScope(format: scope.format, link: href), into: &inlines)
        case "frame":
            if let img = try parseFrameImage(child) {
                inlines.append(img)
            } else if let txbx = ODFXML.firstChild(child, local: "text-box") {
                try collectInlines(from: txbx, scope: scope, into: &inlines)
            }
        default:
            try collectInlines(from: child, scope: scope, into: &inlines)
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

    private func parseTable(_ tableElem: XMLElement) throws(OfficeError) -> WordTable {
        var rows: [WordTableRow] = []
        for child in tableElem.elementChildren {
            let local = ODFXML.localName(of: child.name)
            if local == "table-header-rows" {
                for hRow in child.elementChildren where ODFXML.hasLocalName(hRow, "table-row") {
                    rows.append(try parseTableRow(hRow, isHeader: true))
                }
            } else if local == "table-row" {
                rows.append(try parseTableRow(child, isHeader: false))
            }
        }
        return WordTable(rows: rows)
    }

    private func parseTableRow(_ rowElem: XMLElement, isHeader: Bool) throws(OfficeError) -> WordTableRow {
        var cells: [WordTableCell] = []
        for child in rowElem.elementChildren where ODFXML.hasLocalName(child, "table-cell") {
            let spanRaw = ODFXML.attr(child, "table:number-columns-spanned", local: "number-columns-spanned") ?? "1"
            let repRaw = ODFXML.attr(child, "table:number-columns-repeated", local: "number-columns-repeated") ?? "1"
            let span = max(1, Int(spanRaw) ?? 1)
            let rep = max(1, min(64, Int(repRaw) ?? 1))
            let parsed = try parseBlocks(in: child, listStack: [])
            let blocks = parsed.isEmpty ? [.paragraph(WordParagraph(content: []))] : parsed
            let cell = WordTableCell(blocks: blocks, columnSpan: span)
            for _ in 0 ..< rep { cells.append(cell) }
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
        if ODFXML.attr(tableElem, "table:display", local: "display")?.lowercased() == "false" {
            sheet.isHidden = true
        }
        var colCursor = 1
        var scan = TableScanState(maxCells: max(100_000, limits.maxXMLNodeCount * 2))

        for child in tableElem.elementChildren {
            let local = ODFXML.localName(of: child.name)
            if local == "table-column" {
                try parseColumn(child, colCursor: &colCursor, sheet: &sheet)
            } else if local == "table-header-rows" || local == "table-rows" {
                for subRow in child.elementChildren where ODFXML.hasLocalName(subRow, "table-row") {
                    try parseRow(subRow, sheetName: cleanName, scan: &scan, sheet: &sheet)
                }
            } else if local == "table-row" {
                try parseRow(child, sheetName: cleanName, scan: &scan, sheet: &sheet)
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
        sheet: inout Worksheet
    ) throws(OfficeError) {
        let repRaw = ODFXML.attr(colElem, "table:number-columns-repeated", local: "number-columns-repeated")
        let (rep, nextCol) = try Self.parseValidatedRepeatCount(
            repRaw,
            maxAllowed: 16_384,
            cursor: colCursor,
            attributeName: "table:number-columns-repeated"
        )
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
        let items = try extractRowEntries(in: rowElem, sheetName: sheetName)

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
        sheetName: String
    ) throws(OfficeError) -> [RowCellEntry] {
        var colCursor = 1
        var items: [RowCellEntry] = []
        let children = rowElem.elementChildren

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
            let decoded = decodeCell(child, sheetName: sheetName)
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

    private func isBlank(_ cell: Cell) -> Bool {
        if case .blank = cell.value, cell.formula == nil, cell.hyperlink == nil { return true }
        return false
    }

    private func decodeCell(_ elem: XMLElement, sheetName: String) -> DecodedCell {
        let res = catalog.resolve(styleName: ODFXML.attr(elem, "table:style-name", local: "style-name"), family: "table-cell")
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

        let hasStyle = res.fontName != nil || res.fontSize != nil || res.fontColor != nil
            || res.backgroundColor != nil || res.isBold || res.isItalic || res.numberFormat != nil

        let cell: Cell
        if hasStyle {
            let style = CellStyle(
                fontName: res.fontName,
                fontSize: res.fontSize,
                fontColor: res.fontColor,
                backgroundColor: res.backgroundColor,
                isBold: res.isBold,
                isItalic: res.isItalic,
                numberFormat: res.numberFormat
            )
            cell = Cell(value, style: style, formula: formula, hyperlink: link)
        } else {
            cell = Cell(value, formula: formula, hyperlink: link)
        }
        return DecodedCell(cell: cell, hasVisualStyle: hasStyle, colSpan: colSpan, rowSpan: rowSpan)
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

    private func isErrorLiteral(_ text: String) -> Bool {
        switch text {
        case "#NULL!", "#DIV/0!", "#VALUE!", "#REF!", "#NAME?", "#NUM!", "#N/A", "#SPILL!", "#CALC!":
            return true
        default:
            return false
        }
    }
}

// MARK: - .odp Reader

struct ODPContentReader {
    let archive: ZIPArchive
    let limits: SecurityLimits
    let catalog: ODFStyleCatalog

    private struct SlideAccumulator {
        var title: String?
        var subtitle: String?
        var elements: [SlideElement] = []
        var notes: TextBody?
    }

    func read(pkg: LoadedODFPackage) throws(OfficeError) -> Presentation {
        guard let body = ODFXML.firstChild(pkg.contentRoot, local: "body"),
              let presRoot = ODFXML.firstChild(body, local: "presentation") else {
            throw .invalidArchive("Missing <office:presentation> body in .odp content.xml")
        }
        var slides: [Slide] = []
        for page in presRoot.elementChildren where ODFXML.hasLocalName(page, "page") {
            slides.append(try parseSlide(page))
        }
        return Presentation(properties: pkg.properties, slides: slides)
    }

    private func parseSlide(_ pageElem: XMLElement) throws(OfficeError) -> Slide {
        var acc = SlideAccumulator()
        for child in pageElem.elementChildren {
            let local = ODFXML.localName(of: child.name)
            if local == "notes" {
                acc.notes = parseNotesContainer(child)
            } else if local == "frame" {
                try parseFrame(child, acc: &acc)
            }
        }
        var slide = Slide(
            layout: .titleAndContent,
            title: acc.title,
            subtitle: acc.subtitle,
            elements: acc.elements,
            notes: acc.notes.map { SpeakerNotes($0) }
        )
        if ODFXML.attr(pageElem, "presentation:visibility", local: "visibility")?.lowercased() == "hidden" {
            slide.isHidden = true
        }
        return slide
    }

    private func parseFrame(_ frameElem: XMLElement, acc: inout SlideAccumulator) throws(OfficeError) {
        let presClass = ODFXML.attr(frameElem, "presentation:class", local: "class")?.lowercased() ?? ""
        let xPt = ODFXML.parseLengthPoints(ODFXML.attr(frameElem, "svg:x", local: "x")) ?? 48.0
        let yPt = ODFXML.parseLengthPoints(ODFXML.attr(frameElem, "svg:y", local: "y")) ?? 96.0
        let wPt = max(1, ODFXML.parseLengthPoints(ODFXML.attr(frameElem, "svg:width", local: "width")) ?? 600.0)
        let hPt = max(1, ODFXML.parseLengthPoints(ODFXML.attr(frameElem, "svg:height", local: "height")) ?? 120.0)
        let frame = SlideFrame.pt(x: xPt, y: yPt, width: wPt, height: hPt)

        if presClass == "notes", let txbx = ODFXML.firstChild(frameElem, local: "text-box") {
            acc.notes = parseTextBody(txbx)
            return
        }
        if let txbx = ODFXML.firstChild(frameElem, local: "text-box") {
            let plain = extractContainerPlainText(txbx).trimmingCharacters(in: .whitespacesAndNewlines)
            if presClass == "title" && acc.title == nil {
                acc.title = plain
            } else if presClass == "subtitle" && acc.subtitle == nil {
                acc.subtitle = plain
            } else if !plain.isEmpty {
                acc.elements.append(.textBox(TextBox(parseTextBody(txbx), frame: frame)))
            }
            return
        }
        if let imgNode = ODFXML.firstChild(frameElem, local: "image"),
           let href = ODFXML.attr(imgNode, "xlink:href", local: "href"),
           let imgData = try ODFArchiveHelper.extractEntry(href, from: archive, limits: limits),
           !imgData.isEmpty {
            acc.elements.append(.picture(Picture(ImageAsset(data: imgData), frame: frame)))
            return
        }
        if let tblNode = ODFXML.firstChild(frameElem, local: "table") {
            let grid = parseTableGrid(tblNode)
            if !grid.isEmpty {
                let tbl = SlideTable(
                    headers: grid.count > 1 ? grid[0] : [],
                    rows: grid.count > 1 ? Array(grid.dropFirst()) : grid,
                    totalWidth: frame.size.width
                )
                acc.elements.append(.table(TableElement(tbl, frame: frame)))
            }
        }
    }

    private func parseNotesContainer(_ notesElem: XMLElement) -> TextBody? {
        var paras: [TextParagraph] = []
        for frame in notesElem.elementChildren where ODFXML.hasLocalName(frame, "frame") {
            let cls = ODFXML.attr(frame, "presentation:class", local: "class")?.lowercased() ?? ""
            guard cls == "notes" || cls.isEmpty,
                  let txbx = ODFXML.firstChild(frame, local: "text-box"),
                  !extractContainerPlainText(txbx).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            paras.append(contentsOf: parseParagraphs(txbx))
        }
        return paras.isEmpty ? nil : TextBody(paragraphs: paras)
    }

    private func parseTextBody(_ container: XMLElement) -> TextBody {
        let paras = parseParagraphs(container)
        return paras.isEmpty
            ? TextBody(paragraphs: [TextParagraph(runs: [TextRun("", style: TextStyle())])])
            : TextBody(paragraphs: paras)
    }

    private func parseParagraphs(_ container: XMLElement) -> [TextParagraph] {
        var paragraphs: [TextParagraph] = []
        for child in container.elementChildren {
            let local = ODFXML.localName(of: child.name)
            if local == "p" || local == "h" {
                let pRes = catalog.resolve(
                    styleName: ODFXML.attr(child, "text:style-name", local: "style-name"),
                    family: "paragraph"
                )
                var runs: [TextRun] = []
                collectRuns(from: child, base: pRes, hyperlink: nil, into: &runs)
                if runs.isEmpty {
                    runs.append(TextRun("", style: TextStyle(fontSize: pRes.fontSize, isBold: pRes.isBold, isItalic: pRes.isItalic)))
                }
                paragraphs.append(TextParagraph(runs: runs))
            } else if local == "list" {
                for item in child.elementChildren where ODFXML.hasLocalName(item, "list-item") {
                    paragraphs.append(contentsOf: parseParagraphs(item))
                }
            }
        }
        return paragraphs
    }

    private func collectRuns(
        from elem: XMLElement,
        base: ODFResolvedStyle,
        hyperlink: SlideHyperlink?,
        into runs: inout [TextRun]
    ) {
        let style = TextStyle(fontSize: base.fontSize, isBold: base.isBold, isItalic: base.isItalic)
        for node in elem.children {
            if case .text(let str) = node {
                if !str.isEmpty { runs.append(TextRun(str, style: style, hyperlink: hyperlink)) }
            } else if case .element(let child) = node {
                switch ODFXML.localName(of: child.name) {
                case "span":
                    var merged = catalog.resolve(
                        styleName: ODFXML.attr(child, "text:style-name", local: "style-name"),
                        family: "text"
                    )
                    merged.fontSize = merged.fontSize ?? base.fontSize
                    merged.isBold = merged.isBold || base.isBold
                    merged.isItalic = merged.isItalic || base.isItalic
                    collectRuns(from: child, base: merged, hyperlink: hyperlink, into: &runs)
                case "a":
                    let nextLink = ODFXML.attr(child, "xlink:href", local: "href").map { SlideHyperlink.url($0) } ?? hyperlink
                    collectRuns(from: child, base: base, hyperlink: nextLink, into: &runs)
                case "s":
                    let count = max(1, min(256, Int(ODFXML.attr(child, "text:c", local: "c") ?? "1") ?? 1))
                    runs.append(TextRun(String(repeating: " ", count: count), style: style, hyperlink: hyperlink))
                case "tab":
                    runs.append(TextRun("\t", style: style, hyperlink: hyperlink))
                case "line-break":
                    runs.append(TextRun("\n", style: style, hyperlink: hyperlink))
                default:
                    collectRuns(from: child, base: base, hyperlink: hyperlink, into: &runs)
                }
            }
        }
    }

    private func extractContainerPlainText(_ container: XMLElement) -> String {
        var lines: [String] = []
        var dummyLink: String?
        for child in container.elementChildren {
            let local = ODFXML.localName(of: child.name)
            if local == "p" || local == "h" {
                lines.append(ODFXML.extractPlainParagraphText(child, firstLink: &dummyLink))
            } else if local == "list" {
                for item in child.elementChildren where ODFXML.hasLocalName(item, "list-item") {
                    lines.append(extractContainerPlainText(item))
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    private func parseTableGrid(_ tableElem: XMLElement) -> [[String]] {
        var grid: [[String]] = []
        var dummyLink: String?
        for rowElem in tableElem.elementChildren where ODFXML.hasLocalName(rowElem, "table-row") {
            var rowVals: [String] = []
            for cellElem in rowElem.elementChildren where ODFXML.hasLocalName(cellElem, "table-cell") {
                let cellLines = cellElem.elementChildren.filter { ODFXML.hasLocalName($0, "p") }.map {
                    ODFXML.extractPlainParagraphText($0, firstLink: &dummyLink)
                }
                rowVals.append(cellLines.joined(separator: "\n"))
            }
            if !rowVals.isEmpty { grid.append(rowVals) }
        }
        return grid
    }
}
