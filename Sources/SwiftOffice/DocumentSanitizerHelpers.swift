import Foundation
import SwiftOfficeCore
import SwiftPPTX
import SwiftXLSX

// MARK: - Excel and PowerPoint Sanitizing Helpers

extension DocumentSanitizer {
    private static let externalSpreadsheetFunctions: Set<String> = [
        "WEBSERVICE", "RTD", "CALL", "REGISTER", "REGISTER.ID", "SQL.REQUEST",
        "CUBEMEMBER", "CUBEVALUE", "CUBESET", "CUBERANKEDMEMBER", "CUBEKPIMEMBER",
        "CUBEMEMBERPROPERTY", "CUBESETCOUNT", "IMPORTDATA", "IMPORTXML",
        "IMPORTHTML", "IMPORTFEED", "IMAGE", "STOCKHISTORY", "TRANSLATE", "DETECTLANGUAGE", "COPILOT", "PY"
    ]

    static func spreadsheetFormulaHasExternalTarget(_ formula: String) -> Bool {
        let trimmed = formula.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.contains("\\\\") || containsUnquotedPipeOrExternalBracket(trimmed) {
            return true
        }
        for segment in extractQuotedOrBracketedSegments(from: trimmed)
        where UnsafeLinkDetector.isUnsafeFormulaLiteral(segment) {
            return true
        }
        return containsExternalFunctionCall(trimmed)
    }

    private static func containsUnquotedPipeOrExternalBracket(_ expr: String) -> Bool {
        let chars = Array(expr)
        var idx = 0
        var inDouble = false
        var inSingle = false
        var singleHadBracket = false
        var structuredDepth = 0

        while idx < chars.count {
            let ch = chars[idx]
            if structuredDepth > 0 {
                // Inside a structured reference (`Sales[[#Data],[Budget.xlsx]]`): column names are opaque,
                // `'` escapes the next character, and nothing here can name an external workbook.
                if ch == "'" {
                    idx += 2
                    continue
                }
                if ch == "[" { structuredDepth += 1 } else if ch == "]" { structuredDepth -= 1 }
                idx += 1
                continue
            }
            if inDouble {
                if ch == "\"" {
                    if idx + 1 < chars.count && chars[idx + 1] == "\"" {
                        idx += 2
                        continue
                    }
                    inDouble = false
                }
                idx += 1
                continue
            }
            if inSingle {
                if ch == "[" { singleHadBracket = true }
                if ch == "'" {
                    if idx + 1 < chars.count && chars[idx + 1] == "'" {
                        idx += 2
                        continue
                    }
                    inSingle = false
                    if singleHadBracket && idx + 1 < chars.count && chars[idx + 1] == "!" {
                        return true
                    }
                    singleHadBracket = false
                }
                idx += 1
                continue
            }
            if ch == "\"" {
                inDouble = true
            } else if ch == "'" {
                inSingle = true
                singleHadBracket = false
            } else if ch == "|" {
                return true
            } else if ch == "[" {
                if isExternalWorkbookBracket(chars, openIndex: idx) { return true }
                structuredDepth = 1
            }
            idx += 1
        }
        return false
    }

    private static func isExternalWorkbookBracket(_ chars: [Character], openIndex: Int) -> Bool {
        guard let closeIndex = chars[(openIndex + 1)...].firstIndex(of: "]") else { return false }
        let inner = String(chars[(openIndex + 1) ..< closeIndex]).lowercased()
        // `[0]!Name` is the workbook itself.
        if inner == "0" { return false }
        let precededByTableIdent: Bool = {
            guard openIndex > 0 else { return false }
            let prev = chars[openIndex - 1]
            return isFormulaIdentChar(prev) || prev == "]"
        }()
        // `Table[Col.xlsx]`, `[@[Col.csv]]`, `[[#Data],…]` are structured references, so a workbook-like
        // extension there is a column name, not an external `[Book.xlsx]Sheet!A1` prefix.
        let isStructuredReference = precededByTableIdent
            || inner.hasPrefix("[") || inner.hasPrefix("@") || inner.hasPrefix("#")
        let workbookExts = [".xlsx", ".xlsm", ".xlsb", ".xls", ".xltx", ".xltm", ".ods", ".csv"]
        if !isStructuredReference, workbookExts.contains(where: { inner.hasSuffix($0) }) {
            return true
        }
        if !precededByTableIdent, closeIndex + 1 < chars.count {
            let next = chars[closeIndex + 1]
            if next == "!" || next == "'" || next.isLetter || next == "_" {
                return true
            }
        }
        var cursor = closeIndex + 1
        while cursor < chars.count {
            let ch = chars[cursor]
            if ch == "!" { return true }
            if ch == "," || ch == ";" || ch == ")" || ch == "(" || ch == "+" || ch == "-"
                || ch == "*" || ch == "/" || ch == "=" || ch == "<" || ch == ">"
                || ch == "&" || ch == "^" || ch == ":" || ch == "[" {
                return false
            }
            cursor += 1
        }
        return false
    }

    private static func extractQuotedOrBracketedSegments(from expr: String) -> [String] {
        var results: [String] = []
        let chars = Array(expr)
        var idx = 0
        while idx < chars.count {
            let ch = chars[idx]
            if ch == "\"" || ch == "'" || ch == "[" {
                let closer: Character = ch == "[" ? "]" : ch
                idx += 1
                var buf = ""
                while idx < chars.count {
                    if chars[idx] == closer {
                        if closer != "[" && idx + 1 < chars.count && chars[idx + 1] == closer {
                            buf.append(closer)
                            idx += 2
                            continue
                        }
                        break
                    }
                    buf.append(chars[idx])
                    idx += 1
                }
                if !buf.isEmpty { results.append(buf) }
            }
            idx += 1
        }
        return results
    }

    private static func containsExternalFunctionCall(_ expr: String) -> Bool {
        let chars = Array(expr)
        var idx = 0
        while idx < chars.count {
            let ch = chars[idx]
            if ch == "[" {
                idx = skipBrackets(chars, from: idx)
                continue
            }
            if ch == "\"" || ch == "'" {
                idx = skipQuotedLiteral(chars, from: idx)
                continue
            }
            if ch.isLetter || ch == "_" {
                let start = idx
                while idx < chars.count && isFormulaIdentChar(chars[idx]) {
                    idx += 1
                }
                var lookahead = idx
                while lookahead < chars.count && chars[lookahead].isWhitespace {
                    lookahead += 1
                }
                var fnName = String(chars[start ..< idx]).uppercased()
                // `MAP(A1:A3,_xleta.WEBSERVICE)` passes the function itself. Without the prefix it is a defined name.
                let isFunctionValue = fnName.contains("_XLETA.")
                for prefix in ["_XLFN.", "_XLWS.", "_XLETA."] where fnName.hasPrefix(prefix) { fnName.removeFirst(prefix.count) }
                if isFunctionValue && (externalSpreadsheetFunctions.contains(fnName) || fnName.hasPrefix("CUBE")) { return true }
                if lookahead < chars.count && chars[lookahead] == "(" {
                    if externalSpreadsheetFunctions.contains(fnName) || fnName.hasPrefix("CUBE") {
                        return true
                    }
                    if fnName == "HYPERLINK" && hyperlinkCallIsUnsafe(chars, openParen: lookahead) {
                        return true
                    }
                }
                continue
            }
            idx += 1
        }
        return false
    }

    private static func isFormulaIdentChar(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_" || ch == "."
    }

    private static func skipQuotedLiteral(_ chars: [Character], from start: Int) -> Int {
        let quote = chars[start]
        var idx = start + 1
        while idx < chars.count {
            if chars[idx] == quote {
                if idx + 1 < chars.count && chars[idx + 1] == quote {
                    idx += 2
                    continue
                }
                break
            }
            idx += 1
        }
        return idx + 1
    }

    /// A structured reference such as `Sales[[#Data],[a'#b]]`, where `'` escapes the next character. Without an end it is none.
    private static func skipBrackets(_ chars: [Character], from start: Int) -> Int {
        var idx = start
        var depth = 0
        while idx < chars.count {
            switch chars[idx] {
            case "'": idx += 1
            case "[": depth += 1
            case "]": depth -= 1
            default: break
            }
            idx += 1
            if depth == 0 { return idx }
        }
        return start + 1
    }

    private static func hyperlinkCallIsUnsafe(_ chars: [Character], openParen: Int) -> Bool {
        var idx = openParen + 1
        while idx < chars.count && chars[idx].isWhitespace { idx += 1 }
        guard idx < chars.count && chars[idx] == "\"" else {
            return true
        }
        idx += 1
        var literal = ""
        while idx < chars.count {
            if chars[idx] == "\"" {
                if idx + 1 < chars.count && chars[idx + 1] == "\"" {
                    literal.append("\"")
                    idx += 2
                    continue
                }
                break
            }
            literal.append(chars[idx])
            idx += 1
        }
        guard idx < chars.count && chars[idx] == "\"" else { return true }
        idx += 1
        while idx < chars.count && chars[idx].isWhitespace { idx += 1 }
        guard idx < chars.count && (chars[idx] == "," || chars[idx] == ";" || chars[idx] == ")") else {
            return true
        }
        return UnsafeLinkDetector.isUnsafeOrExternal(literal)
    }

    static func stripSheetLinks(_ sheet: inout Worksheet) -> Int {
        var removed = 0
        for (name, expr) in sheet.definedNames where spreadsheetFormulaHasExternalTarget(expr) {
            sheet.definedNames.removeValue(forKey: name)
            removed += 1
        }
        for addr in Array(sheet.cells.keys) {
            guard var cell = sheet.cells[addr] else { continue }
            var changed = false
            if let link = cell.hyperlink, UnsafeLinkDetector.isUnsafeOrExternal(link) {
                cell.hyperlink = nil
                removed += 1
                changed = true
            }
            if let formula = cell.formula, spreadsheetFormulaHasExternalTarget(formula) {
                cell.formula = nil
                removed += 1
                changed = true
            }
            if changed {
                sheet.cells[addr] = cell
            }
        }
        removed += stripSheetValidationAndConditionalLinks(&sheet)
        return removed
    }

    private static func stripSheetValidationAndConditionalLinks(_ sheet: inout Worksheet) -> Int {
        var removed = 0
        var keptValidations: [DataValidation] = []
        for validation in sheet.dataValidations {
            let ext1 = validation.formula1.map(spreadsheetFormulaHasExternalTarget) ?? false
            let ext2 = validation.formula2.map(spreadsheetFormulaHasExternalTarget) ?? false
            if ext1 { removed += 1 }
            if ext2 { removed += 1 }
            if !ext1 && !ext2 {
                keptValidations.append(validation)
            }
        }
        sheet.dataValidations = keptValidations

        var keptRules: [ConditionalFormatRule] = []
        for var rule in sheet.conditionalFormats {
            let hadFormulas = !rule.formulas.isEmpty
            var cleanFormulas: [String] = []
            for expr in rule.formulas {
                if spreadsheetFormulaHasExternalTarget(expr) {
                    removed += 1
                } else {
                    cleanFormulas.append(expr)
                }
            }
            rule.formulas = cleanFormulas
            if !hadFormulas || !cleanFormulas.isEmpty {
                keptRules.append(rule)
            }
        }
        sheet.conditionalFormats = keptRules
        return removed
    }

    static func stripHiddenSheetRowsAndColumns(_ sheet: inout Worksheet) -> Int {
        let hiddenRows = sheet.hiddenRows.union(sheet.rowHeights.filter { $0.value <= 0 }.map(\.key))
        let hiddenCols = sheet.hiddenColumns.union(sheet.columnWidths.filter { $0.value <= 0 }.map(\.key))
        guard !hiddenRows.isEmpty || !hiddenCols.isEmpty else { return 0 }

        var removed = hiddenRows.count + hiddenCols.count
        sheet.hiddenRows.removeAll()
        sheet.hiddenColumns.removeAll()
        for row in hiddenRows { sheet.rowHeights.removeValue(forKey: row) }
        for col in hiddenCols { sheet.columnWidths.removeValue(forKey: col) }

        for addr in Array(sheet.cells.keys)
        where hiddenRows.contains(addr.row) || hiddenCols.contains(addr.column) {
            sheet.cells.removeValue(forKey: addr)
            sheet.comments.removeValue(forKey: addr)
            removed += 1
        }
        for addr in Array(sheet.comments.keys)
        where hiddenRows.contains(addr.row) || hiddenCols.contains(addr.column) {
            sheet.comments.removeValue(forKey: addr)
        }
        if !sheet.tables.isEmpty {
            var keptTables: [SpreadsheetTable] = []
            for var table in sheet.tables {
                let norm = table.range.normalized
                if table.hasHeaderRow && hiddenRows.contains(norm.start.row) {
                    removed += 1
                    continue
                }
                let colCount = norm.columnCount
                if !hiddenCols.isEmpty {
                    while table.columnNames.count < colCount {
                        table.columnNames.append("Column\(table.columnNames.count + 1)")
                    }
                    for offset in 0..<colCount where hiddenCols.contains(norm.start.column + offset) {
                        table.columnNames[offset] = "Column\(offset + 1)"
                    }
                }
                keptTables.append(table)
            }
            sheet.tables = keptTables
        }
        return removed
    }

    static func sanitizeSlideElements(
        _ elements: inout [PageElement],
        removesExternalLinks: Bool,
        stripUnmodeled: Bool,
        removedSlides: Set<SlideID>,
        report: inout SanitizeReport
    ) {
        var out: [PageElement] = []
        out.reserveCapacity(elements.count)
        for element in elements {
            switch element {
            case .preserved(var pres):
                sanitizeSlidePreserved(
                    &pres,
                    into: &out,
                    removesExternalLinks: removesExternalLinks,
                    stripUnmodeled: stripUnmodeled,
                    removedSlides: removedSlides,
                    report: &report
                )
            case .textBox(var tb):
                cleanSlideHyperlink(
                    &tb.hyperlink,
                    stripExternal: removesExternalLinks,
                    removedSlides: removedSlides,
                    report: &report
                )
                let bodyRemoved = sanitizeSlideTextBody(
                    &tb.text,
                    stripExternal: removesExternalLinks,
                    removedSlides: removedSlides
                )
                if removesExternalLinks { report.removedExternalLinks += bodyRemoved }
                out.append(.textBox(tb))
            case .shape(var sp):
                cleanSlideHyperlink(
                    &sp.hyperlink,
                    stripExternal: removesExternalLinks,
                    removedSlides: removedSlides,
                    report: &report
                )
                if var body = sp.text {
                    let count = sanitizeSlideTextBody(
                        &body,
                        stripExternal: removesExternalLinks,
                        removedSlides: removedSlides
                    )
                    if removesExternalLinks { report.removedExternalLinks += count }
                    sp.text = body
                }
                out.append(.shape(sp))
            case .picture(var pic):
                cleanSlideHyperlink(
                    &pic.hyperlink,
                    stripExternal: removesExternalLinks,
                    removedSlides: removedSlides,
                    report: &report
                )
                out.append(.picture(pic))
            case .table(var tbl):
                sanitizeSlideTable(
                    &tbl.table,
                    stripExternal: removesExternalLinks,
                    removedSlides: removedSlides,
                    report: &report
                )
                out.append(.table(tbl))
            case .group(var grp):
                sanitizeSlideElements(
                    &grp.elements,
                    removesExternalLinks: removesExternalLinks,
                    stripUnmodeled: stripUnmodeled,
                    removedSlides: removedSlides,
                    report: &report
                )
                out.append(.group(grp))
            case .chart, .connector:
                out.append(element)
            }
        }
        elements = out
    }

    private static func sanitizeSlidePreserved(
        _ pres: inout PreservedElement,
        into out: inout [PageElement],
        removesExternalLinks: Bool,
        stripUnmodeled: Bool,
        removedSlides: Set<SlideID>,
        report: inout SanitizeReport
    ) {
        if stripUnmodeled {
            report.removedUnsupportedItems += 1
            if !pres.fallbackElements.isEmpty {
                var fallbacks = pres.fallbackElements
                sanitizeSlideElements(
                    &fallbacks,
                    removesExternalLinks: removesExternalLinks,
                    stripUnmodeled: stripUnmodeled,
                    removedSlides: removedSlides,
                    report: &report
                )
                out.append(contentsOf: fallbacks)
            }
            return
        }
        if removesExternalLinks {
            var kept: [PreservedRelationship] = []
            var removedIDs = Set<String>()
            for rel in pres.relationships {
                if isExternalRelationship(rel) {
                    removedIDs.insert(rel.oldId)
                    report.removedExternalLinks += 1
                } else {
                    kept.append(rel)
                }
            }
            pres.relationships = kept
            if !removedIDs.isEmpty {
                stripXMLRelationshipAttributes(in: &pres.xml, matching: removedIDs)
            }
        }
        if !pres.fallbackElements.isEmpty {
            sanitizeSlideElements(
                &pres.fallbackElements,
                removesExternalLinks: removesExternalLinks,
                stripUnmodeled: stripUnmodeled,
                removedSlides: removedSlides,
                report: &report
            )
        }
        out.append(.preserved(pres))
    }

    private static func sanitizeSlideTable(
        _ table: inout SlideTable,
        stripExternal: Bool,
        removedSlides: Set<SlideID>,
        report: inout SanitizeReport
    ) {
        guard stripExternal || !removedSlides.isEmpty else { return }
        for rIdx in table.rows.indices {
            for cIdx in table.rows[rIdx].cells.indices {
                let count = sanitizeSlideTextBody(
                    &table.rows[rIdx].cells[cIdx].text,
                    stripExternal: stripExternal,
                    removedSlides: removedSlides
                )
                if stripExternal { report.removedExternalLinks += count }
            }
        }
    }

    private static func cleanSlideHyperlink(
        _ link: inout OfficeHyperlink?,
        stripExternal: Bool,
        removedSlides: Set<SlideID>,
        report: inout SanitizeReport
    ) {
        guard let current = link else { return }
        switch current {
        case .url(let target, _):
            if stripExternal && UnsafeLinkDetector.isUnsafeOrExternal(target) {
                link = nil
                report.removedExternalLinks += 1
            }
        case .slide(let targetID, _):
            if removedSlides.contains(targetID) {
                link = nil
            }
        case .nextSlide, .previousSlide, .firstSlide, .lastSlide:
            break
        }
    }

    static func sanitizeSlideTextBody(
        _ body: inout TextBody,
        stripExternal: Bool = true,
        removedSlides: Set<SlideID>
    ) -> Int {
        guard stripExternal || !removedSlides.isEmpty else { return 0 }
        var removed = 0
        for pIdx in body.paragraphs.indices {
            for rIdx in body.paragraphs[pIdx].runs.indices {
                guard let current = body.paragraphs[pIdx].runs[rIdx].hyperlink else { continue }
                switch current {
                case .url(let target, _):
                    if stripExternal && UnsafeLinkDetector.isUnsafeOrExternal(target) {
                        body.paragraphs[pIdx].runs[rIdx].hyperlink = nil
                        removed += 1
                    }
                case .slide(let targetID, _):
                    if removedSlides.contains(targetID) {
                        body.paragraphs[pIdx].runs[rIdx].hyperlink = nil
                    }
                case .nextSlide, .previousSlide, .firstSlide, .lastSlide:
                    break
                }
            }
        }
        return removed
    }
}
