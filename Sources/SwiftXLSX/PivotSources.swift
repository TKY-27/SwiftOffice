import SwiftOfficeCore

extension PivotTable.NamedSource {
    /// The range of a table without its totals, or of a defined name that is a plain reference or another name. `names` are those
    /// of the workbook.
    func area(in sheets: [Worksheet], names: [String: String], depth: Int = 0) -> (sheet: String, range: CellRange)? {
        func matches(_ other: String) -> Bool { other.caseInsensitiveCompare(name) == .orderedSame }
        for sheet in sheets {
            guard let table = sheet.tables.first(where: { matches($0.name) }) else { continue }
            let range = table.range.normalized
            guard table.hasTotalsRow, range.end.row > range.start.row else { return (sheet.name, range) }
            let end = CellAddress(uncheckedRow: range.end.row - 1, column: range.end.column)
            return (sheet.name, CellRange(uncheckedStart: range.start, end: end))
        }
        let local = sheet.flatMap { home in sheets.first { $0.name.caseInsensitiveCompare(home) == .orderedSame } }?.allNames ?? [:]
        guard depth < 8, var text = (local.first { matches($0.key) } ?? names.first { matches($0.key) })?.value else { return nil }
        if text.hasPrefix("=") { text.removeFirst() }
        if let source = try? WorksheetChartSource(text), let home = source.sheet, source.ranges.count == 1 {
            return (home, source.ranges[0].normalized)
        }
        var next = PivotTable.NamedSource(name: text, sheet: sheet)
        if let bang = text.lastIndex(of: "!") {
            var home = String(text[..<bang])
            if home.count > 1, home.hasPrefix("'"), home.hasSuffix("'") {
                home = String(home.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
            }
            next = PivotTable.NamedSource(name: String(text[text.index(after: bang)...]), sheet: home)
        }
        return next.area(in: sheets, names: names, depth: depth + 1)
    }
}

extension PivotTable {
    /// The same table with the range that the name of its source stands for now; `nil` if there is none.
    func followingSource(in book: Workbook) -> PivotTable? {
        guard let source = namedSource else { return self }
        guard let area = source.area(in: book.sheets, names: book.allNames) else { return nil }
        var result = self
        (result.sourceSheetName, result.sourceRange) = (area.sheet, area.range)
        result.namedSource = source
        return result
    }
}

extension Workbook {
    /// The name to write for the source of a pivot table, unless it is gone. It may cover another range than at the last refresh:
    /// the next one follows it.
    func existingNamedSource(of pivot: PivotTable) -> PivotTable.NamedSource? {
        guard let source = pivot.namedSource else { return nil }
        let home = source.sheet.flatMap { self[sheet: $0] }
        let names = Array((home?.allNames ?? [:]).keys) + Array(allNames.keys) + sheets.flatMap(\.tables).map(\.name)
        return names.contains { $0.caseInsensitiveCompare(source.name) == .orderedSame } ? source : nil
    }
}
