import Foundation
import SwiftOfficeCore

extension FormulaEvaluationEngine {
    /// A pivot table with the data it stands for.
    struct PivotData {
        let pivot: PivotTable
        let range: CellRange
        let snapshot: PivotSnapshot
    }

    /// `GETPIVOTDATA(data_field, pivot_table, [field1, item1], ...)`, calculated from the source of the pivot table. Excel shows
    /// the same number after a refresh.
    mutating func evalGetPivotData(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        guard arguments.count >= 2, arguments.count % 2 == 0 else { throw arguments.count == 3 ? .ref : .value }
        let place: ReferenceArea
        switch evaluateAST(arguments[1], context: context) {
        case .reference(let reference):
            guard let area = singleArea(of: reference) else { throw .ref }
            place = area
        case .scalar(.error(let error)): throw error
        default: throw .ref
        }
        guard let data = try pivotData(at: place.rawRange.normalized.start, onSheetAt: place.startSheetIndex) else { throw .ref }
        // Excel wants the name of the value itself: with a cell, it needs `H1&""`.
        if case .reference = evaluateAST(arguments[0], context: context) { throw .ref }
        let uses1904 = workbook.uses1904DateSystem
        // Each argument can be a list, as in `GETPIVOTDATA("Sales",A3,"Region",D1:D5)`.
        let values = [arguments[0]] + arguments.dropFirst(2)
        return try liftArgs(Array(values), arity: 1...255, context: context) { a throws(ExcelError) in
            var items: [(field: String, item: ScalarValue)] = []
            for index in stride(from: 1, to: values.count, by: 2) { items.append((try a.str(index), a.value(index + 1))) }
            return try data.value(of: try a.str(0), at: items, uses1904: uses1904)
        }
    }

    /// The pivot table that covers a cell. The last one counts, as for tables on top of each other.
    private mutating func pivotData(at address: CellAddress, onSheetAt sheetIndex: Int) throws(ExcelError) -> PivotData? {
        for (index, pivot) in workbook.pivotTables.enumerated().reversed() {
            guard let target = sheetIndexByLowerName[pivot.targetSheetName.lowercased()], target == sheetIndex,
                  pivot.targetOrigin.row <= address.row, pivot.targetOrigin.column <= address.column else { continue }
            let data: PivotData
            if let known = pivotDataCache[index] {
                data = known
            } else {
                guard let source = sheetIndexByLowerName[pivot.sourceSheetName.lowercased()] else { throw .ref }
                ensureFormulasEvaluated(onSheetAt: source, in: pivot.sourceRange.normalized)
                missingInput.spend(Int(min(pivot.sourceRange.cellCount, 1_000_000)))
                guard let snapshot = try? PivotTableEngine.buildSnapshot(for: pivot, in: workbook),
                      let layout = try? PivotTableEngine.computeLayoutBounds(for: pivot, snapshot: snapshot) else { throw .ref }
                // Excel lays tables out in other ways too, and the file says how many cells they take.
                let range = workbook.sheets[target].pivotRanges[pivot.targetOrigin] ?? layout.range
                data = PivotData(pivot: pivot, range: range, snapshot: snapshot)
                pivotDataCache[index] = data
            }
            if data.range.contains(address) { return data }
        }
        return nil
    }
}

extension FormulaEvaluationEngine.PivotData {
    private static func isSame(_ first: String, _ second: String) -> Bool { first.caseInsensitiveCompare(second) == .orderedSame }

    /// `#REF!` for everything that the pivot table does not show.
    func value(of name: String, at items: [(field: String, item: ScalarValue)], uses1904: Bool) throws(ExcelError) -> ScalarValue {
        let position = pivot.valueFields.firstIndex { Self.isSame($0.resolvedDisplayName, name) }
            ?? pivot.valueFields.firstIndex { Self.isSame($0.sourceColumn, name) }
        guard let position else { throw .ref }
        var wanted: [Int: ScalarValue] = [:]
        for (field, item) in items {
            guard let column = snapshot.headers.firstIndex(where: { Self.isSame($0, field) }),
                  wanted[column] == nil || wanted[column] == item else { throw .ref }
            wanted[column] = item
        }
        for (column, filter) in zip(snapshot.filterFieldIndices, pivot.filterFields) {
            guard let item = wanted.removeValue(forKey: column) else { continue }
            // Only the one item that the filter keeps has a value.
            let shown = snapshot.sharedItemsByField[column].filter {
                filter.selectedKeys?.contains($0.filterToken(uses1904: uses1904).lowercased()) ?? true
            }
            guard shown.count == 1, Self.matches(shown[0], item, uses1904: uses1904) else { throw .ref }
        }
        let rows = snapshot.rowFieldIndices.filter { wanted[$0] != nil }, columns = snapshot.colFieldIndices.filter { wanted[$0] != nil }
        guard rows.count + columns.count == wanted.count else { throw .ref }
        // A total is there only if the pivot table shows it.
        if rows.isEmpty, !snapshot.rowFieldIndices.isEmpty, !pivot.showsColumnGrandTotals { throw .ref }
        if columns.isEmpty, !snapshot.colFieldIndices.isEmpty, !pivot.showsRowGrandTotals { throw .ref }
        guard showsTotal(of: rows, in: snapshot.rowFieldIndices), showsTotal(of: columns, in: snapshot.colFieldIndices) else { throw .ref }
        // Both ends of a cell have to be there, but the cell itself can be empty.
        for (axis, tuples) in [(snapshot.rowFieldIndices, snapshot.rowTuples), (snapshot.colFieldIndices, snapshot.colTuples)] {
            let isShown = tuples.contains { tuple in
                zip(axis, tuple.items).allSatisfy { column, key in
                    wanted[column].map { Self.matches(key, $0, uses1904: uses1904) } ?? true
                }
            }
            guard isShown else { throw .ref }
        }
        let records = snapshot.filteredRecords.filter { record in
            wanted.allSatisfy { Self.matches(record[$0], $1, uses1904: uses1904) }
        }
        let field = pivot.valueFields[position]
        return ScalarValue(PivotTableEngine.evaluateAggregation(
            field.aggregation, records: records, fieldIndex: snapshot.valueFieldIndices[position]
        ))
    }

    /// An outer field can have subtotals, but an inner one alone has none.
    private func showsTotal(of wanted: [Int], in axis: [Int]) -> Bool {
        guard let last = wanted.last, wanted.count < axis.count else { return true }
        return axis.prefix(wanted.count).elementsEqual(wanted) && pivot.subtotalFields.contains { Self.isSame($0, snapshot.headers[last]) }
    }

    private static func matches(_ key: PivotBucketKey, _ item: ScalarValue, uses1904: Bool) -> Bool {
        switch item {
        case .number(let number):
            if case .number(let own) = key { return own == number }
            if case .date(let own) = key { return own == number }
            return isSame(key.filterToken(uses1904: uses1904), SpreadsheetFormat.canonicalNumberString(number))
        case .date(let date):
            return matches(key, .number(ExcelDateConverter.dateToSerial(date, uses1904: uses1904)), uses1904: uses1904)
        case .text(let text):
            return isSame(key.filterToken(uses1904: uses1904), text) || key == .blank && isSame(text, "(blank)")
        case .boolean(let flag): return key == .boolean(flag)
        case .blank: return key == .blank
        case .error: return false
        }
    }
}
