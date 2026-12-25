import Foundation
import SwiftOfficeCore

struct TableRename {
    let oldName: String
    var name: String
    let sheet: String
    let range: CellRange
    var columns: [String: String]

    func column(_ old: String) -> String { columns[old.lowercased()] ?? old }

    mutating func append(_ edit: TableRename) {
        name = edit.name
        let intermediate = Set(columns.values.map { $0.lowercased() })
        columns = columns.mapValues(edit.column)
        for (key, value) in edit.columns where !intermediate.contains(key) { columns[key] = value }
    }

    func rewrite(_ token: String, qualified: Bool) -> String? {
        let prefix = token.prefix { $0 != "[" }
        let renamed = qualified && oldName != name ? name : String(prefix)
        let body = token.dropFirst(prefix.count)
        guard !body.isEmpty, !columns.isEmpty else { return renamed == prefix ? nil : renamed + body }
        let updated = StructuredReference.mapColumns(in: body) { columns[$0.lowercased()] }
        let result = renamed + updated
        return result == token ? nil : result
    }
}

extension StructuredReference {
    /// Replace only the leaf names of an already lexed bracket group. Keep specifiers and punctuation verbatim.
    static func mapColumns(in body: Substring, _ transform: (String) -> String?) -> String {
        var result = ""
        var start = body.startIndex, i = start
        var leaf: String.Index?
        while i < body.endIndex {
            let ch = body[i]
            let next = body.index(after: i)
            if ch == "'" && next < body.endIndex {
                i = body.index(after: next)
                continue
            }
            defer { i = next }
            if ch == "[" { leaf = next }
            guard ch == "]", var begin = leaf else { continue }
            leaf = nil
            let row = begin < i && body[begin] == "@"
            if row { begin = body.index(after: begin) }
            guard begin < i, body[begin] != "#" else { continue }
            let old = unescapeToken(String(body[begin..<i]))
            guard let name = transform(old), name != old else { continue }
            result += body[start..<begin]
            let escaped = escapeColumn(name)
            let simple = !name.contains { !$0.isLetter && !$0.isNumber && $0 != "_" }
            if simple && body[..<begin] == "[@[" && body[i...] == "]]" { return "[@" + escaped + "]" }
            result += row && !simple ? "[" + escaped + "]" : escaped
            start = i
        }
        return result + body[start...]
    }
}

extension SpreadsheetTable {
    struct ReferenceFailure: Error { let error: ExcelError }

    /// The cells that a reference to this table means in a formula of `row`.
    func cells(of reference: StructuredReference, row: Int?) -> Result<CellRange, ReferenceFailure> {
        func cells(_ rows: ClosedRange<Int>, _ columns: ClosedRange<Int>) -> Result<CellRange, ReferenceFailure> {
            .success(CellRange(
                uncheckedStart: CellAddress(uncheckedRow: rows.lowerBound, column: columns.lowerBound),
                end: CellAddress(uncheckedRow: rows.upperBound, column: columns.upperBound)
            ))
        }
        let missing = Result<CellRange, ReferenceFailure>.failure(ReferenceFailure(error: .ref))
        let area = range.normalized
        let firstRow = area.start.row + (hasHeaderRow ? 1 : 0), lastRow = area.end.row - (hasTotalsRow ? 1 : 0)
        var columns = area.start.column...area.end.column
        if let name = reference.startColumn {
            func place(_ name: String) -> Int? {
                columnNames.firstIndex { $0.caseInsensitiveCompare(name) == .orderedSame }.map { area.start.column + $0 }
            }
            guard let first = place(name), let last = place(reference.endColumn ?? name) else { return missing }
            columns = min(first, last)...max(first, last)
        }
        if reference.items.contains(.thisRow) {
            guard let row, row >= firstRow, row <= lastRow else { return .failure(ReferenceFailure(error: .value)) }
            return cells(row...row, columns)
        }
        var rows: ClosedRange<Int>?
        for item in reference.items.isEmpty ? [.data] : reference.items {
            let part: ClosedRange<Int>
            switch item {
            case .all: part = area.start.row...area.end.row
            case .data where firstRow <= lastRow: part = firstRow...lastRow
            case .headers where hasHeaderRow: part = area.start.row...area.start.row
            case .totals where hasTotalsRow: part = area.end.row...area.end.row
            default: return missing
            }
            rows = rows.map { min($0.lowerBound, part.lowerBound)...max($0.upperBound, part.upperBound) } ?? part
        }
        return rows.map { cells($0, columns) } ?? missing
    }
}

extension Workbook {
    /// For formats that know neither references to tables nor numbered links: the first become plain references, and formulas
    /// with the second lose their text and keep their result. `isComplete` is `false` if there were such formulas.
    package func withPlainReferences() -> (workbook: Workbook, isComplete: Bool) {
        var tables: [String: (sheet: String, table: SpreadsheetTable)] = [:]
        for sheet in sheets {
            for table in sheet.tables { tables[table.name.lowercased()] = (sheet.name, table) }
        }
        var isComplete = true
        func plain(_ formula: String, on sheet: Worksheet?, at address: CellAddress?) -> String? {
            let isStructured = formula.utf8.contains(UInt8(ascii: "["))
            guard isStructured || !tables.isEmpty else { return formula }
            var isLost = Cell.externalWorkbooks(in: formula).contains { $0 != "0" }
            let text = isLost ? formula : FormulaLexer.mapReferences(in: formula, tables: true, table: { name, token in
                let own = address.flatMap { address in sheet?.tables.first { $0.range.contains(address) }?.name }
                guard let (home, table) = (name ?? own).flatMap({ tables[$0.lowercased()] }) else {
                    isLost = isLost || token.contains("[")
                    return nil
                }
                let body = token.drop { $0 != "[" }.dropFirst().dropLast()
                let reference = StructuredReference.parseLexicalBody(String(body), tableName: name)
                guard case .success(let range) = table.cells(of: reference, row: address?.row) else {
                    isLost = true
                    return nil
                }
                let isRow = reference.items.contains(.thisRow)
                func cell(_ address: CellAddress) -> String { address.formattedA1(isColumnAbsolute: true, isRowAbsolute: !isRow) }
                let prefix = home == sheet?.name ? "" : ExcelNameNormalizer.formatSheetPrefix(.single(home))
                return prefix + (range.start == range.end ? cell(range.start) : cell(range.start) + ":" + cell(range.end))
            }, sheet: { _ in nil })
            if isLost { isComplete = false }
            return isLost ? nil : text
        }
        var copy = self
        copy.definedNames = allNames.compactMapValues { plain($0, on: nil, at: nil) }
        copy.keptNames = []
        for index in sheets.indices {
            let sheet = sheets[index]
            copy.sheets[index].definedNames = sheet.allNames.compactMapValues { plain($0, on: sheet, at: nil) }
            copy.sheets[index].keptNames = []
            var cells = sheet.cells
            for (address, cell) in sheet.cells {
                guard let formula = cell.formula, !formula.isEmpty else { continue }
                let text = plain(formula, on: sheet, at: address)
                guard text != formula else { continue }
                cells[address]?.formula = text
                cells[address]?.legacyArrayRange = cell.legacyArrayRange
            }
            copy.sheets[index].cells = cells
        }
        return (copy, isComplete)
    }
}

extension SheetRenames {
    func scope(on sheet: String, at address: CellAddress) -> String? {
        tables.values.first { $0.sheet.caseInsensitiveCompare(sheet) == .orderedSame && $0.range.contains(address) }?.oldName
    }

    func scope(on sheet: String, ranges: [CellRange]) -> String? {
        guard let first = ranges.first, let key = scope(on: sheet, at: first.normalized.start),
              let table = tables[key.lowercased()],
              ranges.allSatisfy({ table.range.contains($0.start) && table.range.contains($0.end) }) else { return nil }
        return key
    }

    func table(on sheet: String, range: CellRange) -> TableRename? {
        tables.values.first {
            $0.sheet.caseInsensitiveCompare(sheet) == .orderedSame && $0.range.start == range.start
                && $0.range.end.column == range.end.column && $0.range.end.row >= range.end.row
        }
    }
}

extension Worksheet {
    func headerValues() -> [CellAddress: CellValue] {
        var values: [CellAddress: CellValue] = [:]
        for table in tables where table.hasHeaderRow {
            let range = table.range.normalized
            for column in range.start.column...range.end.column {
                let addr = CellAddress(uncheckedRow: range.start.row, column: column)
                values[addr] = cells[addr]?.value ?? .blank
            }
        }
        return values
    }

    mutating func recordHeaderEdits(_ before: [CellAddress: CellValue]) {
        for (addr, value) in before where value != (cells[addr]?.value ?? .blank) { editedHeaders.insert(addr) }
    }

    // Match the whole collection in passes. A moved table must not claim another table's old position.
    private func tableMatches(in previous: [SpreadsheetTable]) -> [Int: Int] {
        var remaining = Set(previous.indices)
        var matches: [Int: Int] = [:]
        func match<Key: Hashable>(_ key: (SpreadsheetTable) -> Key?) {
            var byKey: [Key: Int] = [:]
            for index in previous.indices where remaining.contains(index) {
                if let value = key(previous[index]), byKey[value] == nil { byKey[value] = index }
            }
            for index in tables.indices where matches[index] == nil {
                guard let value = key(tables[index]), let old = byKey.removeValue(forKey: value) else { continue }
                matches[index] = old
                remaining.remove(old)
            }
        }
        match { $0.sourcePath }
        match { $0.name.lowercased() }
        match { $0.range.normalized.start }
        if remaining.count == 1, matches.count + 1 == tables.count,
           let index = tables.indices.first(where: { matches[$0] == nil }) { matches[index] = remaining.first }
        return matches
    }

    /// Finishes edits of tables. Returns the new names by the old name of the table in lowercase.
    mutating func resolveTableEdits(epoch1904: Bool) -> [String: TableRename] {
        guard previousTables != nil || !editedHeaders.isEmpty else { return [:] }
        var renames: [String: TableRename] = [:]
        let previous = previousTables ?? tables
        let matches = tableMatches(in: previous)
        defer { previousTables = nil; editedHeaders.removeAll() }
        for i in tables.indices {
            var table = tables[i]
            let range = table.range.normalized
            let prior = matches[i].map { previous[$0] }
            let old = prior ?? table
            if !old.name.isExactly(table.name) {
                let clean = Workbook.sanitizeTableIdentifier(table.name, fallbackIndex: i + 1)
                table.sanitizedFrom = clean == table.name ? nil : table.name
                table.name = clean
            }
            let names = headerNames(for: table, previous: prior, epoch1904: epoch1904)
            let sameWidth = old.columnNames.count == table.columnNames.count && names.count == table.columnNames.count
            table.columnNames = names
            tables[i] = table
            if table.hasHeaderRow { table.syncHeaders(in: &cells) }
            var columns = [String: String]()
            // A shorter model can mean a removed middle column. Do not retarget its references to its successor.
            let wider = range.columnCount > old.range.columnCount && names.count > old.columnNames.count
            if sameWidth || wider, prior != nil || !editedHeaders.isEmpty {
                let oldKeys = wider ? Set(old.columnNames.map { $0.lowercased() }) : []
                let newKeys = wider ? Set(names.map { $0.lowercased() }) : []
                for (before, after) in zip(old.columnNames, names) where !before.isExactly(after) {
                    // Inserting a column shifts surviving names without renaming them.
                    if newKeys.contains(before.lowercased()) || oldKeys.contains(after.lowercased()) { continue }
                    columns[before.lowercased()] = after
                }
            }
            if !old.name.isExactly(table.name) || !columns.isEmpty {
                renames[old.name.lowercased()] = TableRename(
                    oldName: old.name, name: table.name, sheet: name, range: range, columns: columns
                )
            }
        }
        return renames
    }

    private func headerNames(for table: SpreadsheetTable, previous: SpreadsheetTable?, epoch1904: Bool) -> [String] {
        let range = table.range.normalized
        let old = previous?.columnNames ?? []
        var names = [String](), edited = [Int](), fixed = [Int]()
        for i in 0..<range.columnCount {
            let address = CellAddress(uncheckedRow: range.start.row, column: range.start.column + i)
            let header = table.hasHeaderRow ? cells[address] : nil
            let fromCell = table.hasHeaderRow && editedHeaders.contains(address)
            var value = table.columnNames.indices.contains(i) ? table.columnNames[i] : ""
            if fromCell || value.isEmpty && !old.indices.contains(i) {
                if let header {
                    if case .text(let text) = header.value {
                        value = text
                    } else {
                        value = SpreadsheetFormat.display(header, epoch1904: epoch1904)
                    }
                } else { value = "" }
            }
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { value = "Column\(i + 1)" }
            names.append(value)
            if old.indices.contains(i) && old[i] == value { fixed.append(i) } else { edited.append(i) }
        }
        var used = Set<String>()
        for i in fixed + edited {
            let base = names[i]
            var suffix = 2
            while !used.insert(names[i].lowercased()).inserted {
                names[i] = base + String(suffix)
                suffix += 1
            }
        }
        return names
    }
}

extension SheetRenames {
    func tableScope(_ node: SwiftOfficeCore.XMLElement, sheet: String?) -> String? {
        switch node.localName {
        case "table": return node[attribute: "displayName"] ?? node[attribute: "name"]
        case "pivotCacheDefinition":
            guard let source = node.firstChild(localName: "cacheSource")?.firstChild(localName: "worksheetSource"),
                  source.attribute(localName: "id") == nil else { return nil }
            if let name = source[attribute: "name"] { return name }
            if let tab = source[attribute: "sheet"], let ref = source[attribute: "ref"], let range = try? CellRange(ref) {
                return table(on: tab, range: range)?.oldName
            }
        case "c":
            if !tables.isEmpty, let sheet, let ref = node[attribute: "r"], let address = try? CellAddress(ref) {
                return scope(on: sheet, at: address)
            }
        case "dataValidation", "conditionalFormatting":
            if !tables.isEmpty, let sheet, let refs = node[attribute: "sqref"] ?? node.firstChild(localName: "sqref")?.textContent {
                let ranges = refs.split(separator: " ").compactMap { ref in
                    (try? CellRange(String(ref))) ?? (try? CellAddress(String(ref))).map { CellRange(uncheckedStart: $0, end: $0) }
                }
                return scope(on: sheet, ranges: ranges)
            }
        default: break
        }
        return nil
    }
}

struct ReferenceTargets {
    let tabs: Set<String>
    var columns: [String: Set<String>] = [:]

    init(_ book: Workbook) {
        tabs = Set(book.interleavedLogicalTabNames.map { $0.lowercased() })
        for sheet in book.sheets {
            for table in sheet.tables {
                columns[table.name.lowercased()] = Set(table.columnNames.prefix(table.range.columnCount).map { $0.lowercased() })
            }
        }
    }
}

extension Worksheet {
    func tableName(for ranges: [CellRange]) -> String? {
        guard !ranges.isEmpty else { return nil }
        return tables.first { table in
            ranges.allSatisfy { table.range.contains($0.start) && table.range.contains($0.end) }
        }?.name
    }
}

/// What a table says about a cell of its totals row. Excel refuses a file in which it differs from the cell.
struct TableTotal: Equatable {
    private(set) var label: String?
    private(set) var formula: String?

    init(_ cell: Cell?) {
        formula = cell?.formula
        if formula == nil, case .text(let text)? = cell?.value { label = text }
    }

    /// The names of `SUBTOTAL(101,…)` and so on.
    private static let functions = [
        101: "average", 102: "countNums", 103: "count", 104: "max", 105: "min", 107: "stdDev", 109: "sum", 110: "var"
    ]

    /// `label` is the text as XML has it.
    func write(to column: inout SwiftOfficeCore.XMLElement, name: String, table: String, label: String?) {
        column[attribute: "totalsRowLabel"] = label
        let function = function(ofColumn: name, table: table)
        column[attribute: "totalsRowFunction"] = formula == nil ? nil : function ?? "custom"
        let custom = function == nil ? formula.map(ExcelNameNormalizer.qualifyFormulaForXML) : nil
        column.replaceOrderedChild(
            "totalsRowFormula", with: custom.map { SwiftOfficeCore.XMLElement("totalsRowFormula", text: $0) },
            order: ["calculatedColumnFormula": 10, "totalsRowFormula": 20, "xmlColumnPr": 30, "extLst": 40]
        )
    }

    /// `sum` for `SUBTOTAL(109,[Amount])` in the column `Amount`.
    private func function(ofColumn name: String, table: String) -> String? {
        guard let formula, case .functionCall(let call, let arguments)? = try? FormulaParser().parse(formula),
              call.uppercased() == "SUBTOTAL", arguments.count == 2, case .number(let number) = arguments[0],
              case .structuredReference(let reference) = arguments[1], let function = Self.functions[Int(exactly: number) ?? 0],
              (reference.tableName ?? table).caseInsensitiveCompare(table) == .orderedSame,
              reference.items.isEmpty || reference.items == [.data], reference.endColumn ?? name == reference.startColumn ?? "",
              reference.startColumn?.caseInsensitiveCompare(name) == .orderedSame else { return nil }
        return function
    }
}

extension SpreadsheetTable {
    /// The totals row, one for each column.
    func totals(in cells: [CellAddress: Cell]) -> [TableTotal] {
        guard hasTotalsRow else { return [] }
        let area = range.normalized
        return (area.start.column...area.end.column).map { column in
            TableTotal(cells[CellAddress(uncheckedRow: area.end.row, column: column)])
        }
    }

    func syncHeaders(in cells: inout [CellAddress: Cell]) {
        for (offset, value) in columnNames.prefix(range.columnCount).enumerated() {
            let address = CellAddress(uncheckedRow: range.start.row, column: range.start.column + offset)
            var cell = cells[address] ?? Cell()
            guard cell.value != .text(value) || cell.formula != nil else { continue }
            cell.value = .text(value)
            cell.formula = nil
            cell.richTextSI = nil
            cells[address] = cell
        }
    }
}
