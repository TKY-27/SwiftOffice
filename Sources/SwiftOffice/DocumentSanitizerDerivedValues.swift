import Foundation
import SwiftOfficeCore
import SwiftXLSX

/// Coordinates refer to the original sheet. Sanitization clears rows and columns without shifting them.
struct SheetRedactions {
    let hidden: Bool
    let rows: Set<Int>
    let columns: Set<Int>
    private var removedRows = [Int: [Int]]()
    var hasRemovedValues: Bool { hidden || !removedRows.isEmpty }
    var masked = Set<CellAddress>()
    var derived = Set<CellAddress>()
    var changedPivotCells = Set<CellAddress>()

    init(_ sheet: Worksheet) {
        hidden = sheet.isHidden
        rows = sheet.hiddenRows.union(sheet.rowHeights.filter { $0.value <= 0 }.keys)
        columns = sheet.hiddenColumns.union(sheet.columnWidths.filter { $0.value <= 0 }.keys)
        guard !hidden else { return }
        for (address, cell) in sheet.cells where cell.value != .blank || cell.formula != nil {
            let concealed = rows.contains(address.row) || columns.contains(address.column)
            if !concealed {
                guard let code = cell.formatCode, ParsedFormat.parse(code).masks(cell.formatValue) else { continue }
                masked.insert(address)
            }
            removedRows[address.column, default: []].append(address.row)
        }
        for column in removedRows.keys { removedRows[column]?.sort() }
    }

    mutating func markChanged(_ cells: Set<CellAddress>) {
        for cell in cells { removedRows[cell.column, default: []].append(cell.row) }
        for column in Set(cells.map(\.column)) { removedRows[column]?.sort() }
    }

    func intersects(_ range: CellRange) -> Bool {
        if hidden { return true }
        let area = range.normalized
        guard !removedRows.isEmpty else { return false }
        let columns = area.start.column...area.end.column
        func hits(_ column: Int) -> Bool {
            guard let rows = removedRows[column] else { return false }
            var low = 0, high = rows.count
            while low < high {
                let mid = (low + high) / 2
                if rows[mid] < area.start.row { low = mid + 1 } else { high = mid }
            }
            return low < rows.count && rows[low] <= area.end.row
        }
        if columns.count < removedRows.count { return columns.contains(where: hits) }
        return removedRows.keys.contains { columns.contains($0) && hits($0) }
    }

    func collapses(from: CellAddress, to: CellAddress, endsAtLeft: Bool, endsAtTop: Bool) -> Bool {
        func covered(_ start: Int, _ end: Int, _ edge: Bool, by hidden: Set<Int>) -> Bool {
            let last = edge && end > start ? end - 1 : end
            guard last >= start, last - start < hidden.count else { return false }
            return (start...last).allSatisfy(hidden.contains)
        }
        return covered(from.row, to.row, endsAtTop, by: rows) || covered(from.column, to.column, endsAtLeft, by: columns)
    }
}

struct WorkbookRedactions {
    private struct Location: Hashable {
        let sheet: String
        let address: CellAddress
    }

    private struct Reference {
        let sheet: String
        let range: CellRange
    }

    private(set) var sheets: [String: SheetRedactions] = [:]
    private var hasRemovedValues = false
    private var order: [String] = []
    private var names: [String: [String: String]] = [:]

    init() {}

    init(_ book: Workbook) {
        for sheet in book.sheets {
            let name = sheet.name.lowercased()
            order.append(name)
            let removed = SheetRedactions(sheet)
            if removed.hasRemovedValues { hasRemovedValues = true }
            if removed.hidden || !removed.rows.isEmpty || !removed.columns.isEmpty || !removed.masked.isEmpty {
                sheets[name] = removed
            }
        }
        guard hasRemovedValues else { return }
        let plain = book.sheets.contains { !$0.tables.isEmpty } ? book.withPlainReferences().workbook : book
        for (name, formula) in plain.allNames { names["", default: [:]][name.lowercased()] = formula }
        for sheet in plain.sheets {
            for (name, formula) in sheet.allNames { names[sheet.name.lowercased(), default: [:]][name.lowercased()] = formula }
        }
        traceDependencies(in: plain, original: book)
    }

    func invalidPivotSource(_ pivot: PivotTable) -> Bool {
        guard let sheet = sheets[pivot.sourceSheetName.lowercased()] else { return false }
        return sheet.derived.contains(where: pivot.sourceRange.contains)
            || sheet.changedPivotCells.contains(where: pivot.sourceRange.contains)
    }

    // A refresh may move a total or remove its entire result grid. Keep refreshed values, invalidate their old consumers.
    mutating func trackPivotChanges(
        _ footprints: [PreSanitizePivotFootprint], before: Workbook, after: inout Workbook, report: inout SanitizeReport
    ) {
        guard hasRemovedValues, !footprints.isEmpty else { return }
        func origin(_ pivot: PivotTable) -> Location {
            Location(sheet: pivot.targetSheetName.lowercased(), address: pivot.targetOrigin)
        }
        let dropped = Set(before.pivotTables.map(origin)).subtracting(after.pivotTables.map(origin))
        var changed = false
        for footprint in footprints {
            let name = footprint.targetSheetName.lowercased()
            guard let old = before[sheet: footprint.targetSheetName], let new = after[sheet: footprint.targetSheetName] else { continue }
            // A downstream pivot can temporarily protect a dropped grid because it still reads those cells.
            let droppedGrid = dropped.contains { $0.sheet == name && footprint.range.contains($0.address) }
            let different = Set(old.cells.compactMap { address, cell -> CellAddress? in
                guard footprint.range.contains(address), cell.value != .blank,
                      droppedGrid || new.cells[address]?.value != cell.value else { return nil }
                return address
            }).subtracting(sheets[name]?.changedPivotCells ?? [])
            guard !different.isEmpty else { continue }
            sheets[name, default: SheetRedactions(new)].changedPivotCells.formUnion(different)
            sheets[name]?.markChanged(different)
            changed = true
        }
        guard changed else { return }
        let plain = after.sheets.contains { !$0.tables.isEmpty } ? after.withPlainReferences().workbook : after
        traceDependencies(in: plain, original: after)
        for index in after.sheets.indices {
            if let removed = sheets[after.sheets[index].name.lowercased()] {
                DocumentSanitizer.clearDerivedValues(&after.sheets[index], removed: removed, report: &report)
            }
        }
    }

    private func targets(_ qualifier: SheetQualifier?, home: String) -> [String] {
        switch qualifier {
        case nil: return [home]
        case .single(let name): return [name == "[0]" ? home : name.lowercased()]
        case .range(let start, let end):
            guard let a = order.firstIndex(of: start.lowercased()), let b = order.firstIndex(of: end.lowercased()) else { return [] }
            return Array(order[min(a, b)...max(a, b)])
        }
    }

    // Resolve constant offsets without evaluating volatile or unknown functions elsewhere in the expression.
    private func offset(_ tokens: ArraySlice<FormulaToken>, home: String) -> (reference: Reference, next: Int)? {
        var rest = tokens
        guard rest.popFirst() == .leftParen else { return nil }
        var sheet = home
        if case .sheetPrefix(.single(let name)) = rest.first { sheet = name.lowercased(); rest.removeFirst() }
        guard case .cellRef(let origin, _, _) = rest.popFirst() else { return nil }
        var args = [Int]()
        while rest.first == .comma, args.count < 4 {
            rest.removeFirst()
            let negative = rest.first == .minus
            if negative { rest.removeFirst() }
            guard case .number(let raw) = rest.popFirst(), raw >= 0, raw <= Double(CellAddress.maxRow),
                  let value = Int(exactly: raw) else { return nil }
            args.append(negative ? -value : value)
        }
        guard args.count >= 2, rest.popFirst() == .rightParen else { return nil }
        let height = args.count > 2 ? args[2] : 1, width = args.count > 3 ? args[3] : 1
        guard height > 0, width > 0,
              let start = try? CellAddress(row: origin.row + args[0], column: origin.column + args[1]),
              let end = try? CellAddress(row: start.row + height - 1, column: start.column + width - 1) else { return nil }
        return (Reference(sheet: sheet, range: CellRange(uncheckedStart: start, end: end)), rest.startIndex)
    }

    private func isPlainReference(_ target: String) -> Bool {
        guard let tokens = try? FormulaLexer().tokenize(target) else { return false }
        return tokens.allSatisfy {
            switch $0 {
            case .sheetPrefix, .cellRef, .columnRange, .rowRange, .colon, .eof: return true
            default: return false
            }
        }
    }

    // Resolve names iteratively so circular definitions do not recurse. A range is kept as one rectangle.
    private func references(_ formula: String, home: String, chart: Bool = false) -> (areas: [Reference], dynamic: Bool) {
        var dynamic = false
        var pending = [(formula, home)]
        var visited = Set<String>()
        var result = [Reference]()
        while let (text, sheet) = pending.popLast() {
            let local = text.replacingOccurrences(of: "[0]!", with: "")
            guard let tokens = try? FormulaLexer().tokenize(local) else { dynamic = true; continue }
            var qualifier: SheetQualifier?
            var index = 0
            while index < tokens.count {
                let token = tokens[index]
                index += 1
                if case .sheetPrefix(let prefix) = token { qualifier = prefix; continue }
                let sources = targets(qualifier, home: sheet)
                qualifier = nil
                let range: CellRange
                switch token {
                case .cellRef(let first, _, _):
                    var last = first
                    if index + 1 < tokens.count, tokens[index] == .colon, case .cellRef(let end, _, _) = tokens[index + 1] {
                        last = end
                        index += 2
                    }
                    range = CellRange(uncheckedStart: first, end: last).normalized
                case .columnRange(let first, _, let last, _):
                    range = CellRange(uncheckedStart: CellAddress(uncheckedRow: 1, column: first),
                                      end: CellAddress(uncheckedRow: CellAddress.maxRow, column: last)).normalized
                case .rowRange(let first, _, let last, _):
                    range = CellRange(uncheckedStart: CellAddress(uncheckedRow: first, column: 1),
                                      end: CellAddress(uncheckedRow: last, column: CellAddress.maxColumn)).normalized
                case .identifier(let raw):
                    let name = raw.lowercased()
                    for source in sources where visited.insert(source + "!" + name).inserted {
                        if let body = names[source]?[name] ?? names[""]?[name] { pending.append((body, source)) }
                    }
                    continue
                case .colon where !chart:
                    // A1:B2 was consumed above. Expression endpoints can enclose other removed cells.
                    dynamic = true
                    continue
                case .functionName(let name) where ["INDIRECT", "OFFSET", "GETPIVOTDATA"].contains(name.uppercased()):
                    if !chart, name.uppercased() == "INDIRECT", index + 2 < tokens.count,
                       case .string(let target) = tokens[index + 1], tokens[index + 2] == .rightParen, isPlainReference(target) {
                        pending.append((target, sheet))
                    } else if !chart, name.uppercased() == "OFFSET", let ref = offset(tokens[index...], home: sheet) {
                        result.append(ref.reference)
                        index = ref.next
                    } else {
                        dynamic = true
                    }
                    continue
                default: continue
                }
                for source in sources { result.append(Reference(sheet: source, range: range)) }
            }
        }
        return (result, dynamic)
    }

    func affectsChart(_ formula: String) -> Bool {
        guard hasRemovedValues else { return false }
        let refs = references(formula, home: order.first ?? "", chart: true)
        return refs.dynamic || refs.areas.contains { sheets[$0.sheet]?.intersects($0.range) == true }
    }

    // Dynamic references cannot be resolved from the formula text alone. Compare their results after removing the inputs.
    private func changedResults(_ candidates: [Location: CellValue], in book: Workbook) -> [Location] {
        guard !candidates.isEmpty else { return [] }
        var copy = book
        copy.sheets.removeAll { $0.isHidden }
        var indices = [String: Int]()
        for index in copy.sheets.indices {
            let home = copy.sheets[index].name.lowercased()
            indices[home] = index
            guard let removed = sheets[home] else { continue }
            for address in copy.sheets[index].cells.keys where removed.rows.contains(address.row)
                || removed.columns.contains(address.column) || removed.masked.contains(address) {
                copy.sheets[index].cells[address] = nil
            }
        }
        for target in candidates.keys {
            guard let index = indices[target.sheet] else { continue }
            copy.sheets[index].cells[target.address]?.value = .blank
        }
        copy = copy.withMissingResults()
        return candidates.compactMap { target, value in
            guard let index = indices[target.sheet] else { return nil }
            return copy.sheets[index].cells[target.address]?.value == value ? nil : target
        }
    }

    private mutating func traceDependencies(in book: Workbook, original: Workbook) {
        var direct = [Location: [Location]]()
        var ranges = [String: [(CellRange, Location)]]()
        var pending = Set<Location>()
        var dynamic = [Location: CellValue]()
        for (index, sheet) in book.sheets.enumerated() where !sheet.isHidden {
            let home = sheet.name.lowercased()
            for (address, cell) in sheet.cells {
                guard let formula = cell.formula ?? original.sheets[index].cells[address]?.formula else { continue }
                let target = Location(sheet: home, address: address)
                if let spill = cell.spillTargetRange ?? cell.legacyArrayRange {
                    for key in sheet.cells.keys where key != address && spill.contains(key) {
                        direct[target, default: []].append(Location(sheet: home, address: key))
                    }
                    if sheets[home]?.intersects(CellRange(uncheckedStart: address, end: address)) == true { pending.insert(target) }
                }
                let refs = references(formula, home: home)
                if refs.dynamic, !DocumentSanitizer.spreadsheetFormulaHasExternalTarget(formula) {
                    dynamic[target] = cell.value
                }
                for ref in refs.areas {
                    if sheets[ref.sheet]?.intersects(ref.range) == true {
                        pending.insert(target)
                        break
                    }
                    if ref.range.start == ref.range.end {
                        direct[Location(sheet: ref.sheet, address: ref.range.start), default: []].append(target)
                    } else {
                        ranges[ref.sheet, default: []].append((ref.range, target))
                    }
                }
            }
        }
        pending.formUnion(changedResults(dynamic, in: original))
        let sources = Dictionary(book.sheets.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        var newlyDerived = [String: Set<CellAddress>]()
        while let target = pending.popFirst() {
            guard let sheet = sources[target.sheet],
                  sheets[target.sheet, default: SheetRedactions(sheet)].derived.insert(target.address).inserted else { continue }
            newlyDerived[target.sheet, default: []].insert(target.address)
            pending.formUnion(direct[target] ?? [])
            for (range, next) in ranges[target.sheet] ?? [] where range.contains(target.address) { pending.insert(next) }
        }
        for (name, cells) in newlyDerived { sheets[name]?.markChanged(cells) }
    }
}

extension DocumentSanitizer {
    static func fillMissingPivotInputs(in book: inout Workbook, redactions: WorkbookRedactions) {
        guard !book.pivotTables.isEmpty else { return }
        var calculated: Workbook?
        for pivot in book.pivotTables {
            let home = pivot.sourceSheetName.lowercased()
            guard let index = book.sheets.firstIndex(where: { $0.name.lowercased() == home }),
                  !redactions.invalidPivotSource(pivot) else { continue }
            for (address, cell) in book.sheets[index].cells
                where cell.formula != nil && cell.value == .blank && pivot.sourceRange.contains(address) {
                if calculated == nil { calculated = book.withMissingResults() }
                book.sheets[index].cells[address]?.value = calculated?.sheets[index].cells[address]?.value ?? .blank
            }
        }
    }

    static func dropReferences(
        toWorkbooksAfter links: Int, in book: inout Workbook, removeExternal: Bool, report: inout SanitizeReport
    ) {
        var dropped = 0
        func leavesFile(_ formula: String) -> Bool {
            (removeExternal && spreadsheetFormulaHasExternalTarget(formula)) ||
                Cell.externalWorkbooks(in: formula).contains { !(0...links).contains(Int($0) ?? -1) }
        }
        func drop(from names: inout [String: String]) {
            for (name, formula) in names where leavesFile(formula) {
                names[name] = nil
                dropped += 1
            }
        }
        drop(from: &book.definedNames)
        for index in book.sheets.indices {
            drop(from: &book.sheets[index].definedNames)
            dropped += book.sheets[index].dropRules(where: leavesFile)
            for (address, cell) in book.sheets[index].cells where cell.formula.map(leavesFile) == true {
                if cell.value == .blank, let formula = cell.formula,
                   case .functionCall(let name, let args) = try? FormulaParser().parse(formula),
                   name.uppercased() == "HYPERLINK", args.count == 2, case .string(let label) = args[1] {
                    book.sheets[index].cells[address]?.value = .text(label)
                }
                book.sheets[index].cells[address]?.formula = nil
                dropped += 1
            }
        }
        report.removedExternalLinks += dropped
    }

    static func stripMaskedCells(_ sheet: inout Worksheet, removed: SheetRedactions, report: inout SanitizeReport) {
        for address in removed.masked {
            guard sheet.cells.removeValue(forKey: address) != nil else { continue }
            sheet.comments[address] = nil
            for index in sheet.tables.indices {
                let table = sheet.tables[index]
                let offset = address.column - table.range.start.column
                if table.hasHeaderRow, address.row == table.range.start.row, table.columnNames.indices.contains(offset) {
                    sheet.tables[index].columnNames[offset] = "Column\(offset + 1)"
                }
            }
            report.removedMaskedCells += 1
        }
        clearDerivedValues(&sheet, removed: removed, report: &report)
    }

    static func clearDerivedValues(_ sheet: inout Worksheet, removed: SheetRedactions, report: inout SanitizeReport) {
        for address in removed.derived {
            guard var cell = sheet.cells[address], cell.value != .blank else { continue }
            cell.value = .blank
            cell.phoneticText = nil
            cell.richTextSI = nil
            sheet.cells[address] = cell
            report.scrubbedDerivedCaches += 1
        }
    }
}
