import SwiftOfficeCore

/// What a formula gave for a cell that it fills together with others.
///
/// The sheet remembers it by the place of the cell. A mark on the cell would travel with it when it is copied.
struct FormulaResult: Sendable, Codable {
    let value: CellValue
    /// Files can have a formula inside the range of another one.
    let formula: String?

    init(_ cell: Cell) { (value, formula) = (cell.value, cell.formula) }

    func matches(_ cell: Cell?) -> Bool {
        guard let cell else { return value == .blank && formula == nil }
        return cell.value == value && cell.formula.isExactly(formula)
    }
}

/// Excel does not let a part of an array formula of old (`{=A1:A2}`) or of a what-if data table change, and neither does a
/// save: the next calculation would replace the new content.
extension Worksheet {
    /// Takes what the ranges of array formulas and data tables hold now for their results. Every importer has to call this.
    package mutating func recordArrayResults() {
        var results: [CellAddress: FormulaResult] = [:]
        for (address, cell) in cells where cell.isSpilledValue { results[address] = FormulaResult(cell) }
        visitArrayParts { address, cell, anchor in
            // An array formula stands in its first cell. A data table only has results.
            if let cell, address != anchor || cell.formula == nil { results[address] = FormulaResult(cell) }
        }
        formulaResults = results
    }

    package func editableText(in cell: Cell, at address: CellAddress) -> String? {
        guard case .text(let text) = cell.value, cell.formula == nil, !cell.isSpilledValue,
              formulaResults[address] == nil else { return nil }
        return text
    }

    /// Whether the content at `address` is not what the formula that fills the cell gave last.
    func isEdited(_ address: CellAddress) -> Bool {
        if let result = formulaResults[address] { return !result.matches(cells[address]) }
        return cells[address].map { $0.value != .blank || $0.formula != nil } ?? false
    }

    /// The definition of the data table that starts here, unless something else has replaced the table.
    func dataTable(at address: CellAddress) -> SwiftOfficeCore.XMLElement? {
        dataTables.isEmpty || cells[address] == nil || isEdited(address) ? nil : dataTables[address]
    }

    /// The first cell that was changed although it belongs to a formula that is still there, and where that formula is.
    func changedArrayPart() -> (cell: CellAddress, anchor: CellAddress)? {
        var changed: [CellAddress: CellAddress] = [:]
        var kept = Set<CellAddress>()
        visitArrayParts { address, cell, anchor in
            if address == anchor, cell?.legacyArrayRange != nil {
                kept.insert(anchor)
            } else if isEdited(address) {
                if changed[anchor] == nil { changed[anchor] = address }
            } else if cell != nil {
                kept.insert(anchor)
            }
        }
        // A range that was filled with something else as a whole is no longer a data table.
        return changed.filter { kept.contains($0.key) }.min { $0.value < $1.value }.map { ($0.value, $0.key) }
    }

    /// Goes through the cells in the ranges of array formulas and data tables, in order, and also through those that are gone.
    private func visitArrayParts(_ body: (CellAddress, Cell?, _ anchor: CellAddress) -> Void) {
        var ranges = dataTables.compactMap { $0.value[attribute: "ref"].flatMap { try? CellRange($0) }?.normalized }
        for (address, cell) in cells {
            if let range = cell.legacyArrayRange?.normalized, range.start == address { ranges.append(range) }
        }
        ranges.removeAll { $0.start == $0.end && dataTables[$0.start] == nil }
        guard !ranges.isEmpty else { return }
        ranges.sort { $0.start < $1.start }
        var index = SpillIndex(), next = 0
        for address in Set(cells.keys).union(formulaResults.keys).sorted() {
            while next < ranges.count, ranges[next].start <= address {
                index.insert(ranges[next])
                next += 1
            }
            if let anchor = index.anchor(at: address) { body(address, cells[address], anchor) }
        }
    }

    func checkArrayParts() throws(OfficeError) {
        guard let part = changedArrayPart() else { return }
        throw .invalidCell(Self.arrayPartMessage(cell: part.cell, anchor: part.anchor, sheet: name))
    }

    static func arrayPartMessage(cell: CellAddress, anchor: CellAddress, sheet: String) -> String {
        "\(cell) on sheet '\(sheet)' belongs to the array formula or data table at \(anchor). Excel does not allow changing a part "
            + "of it, and the next calculation would replace the new content. Change or remove the formula at \(anchor) first"
    }

    /// Whether calculation keeps the results of what-if data tables, but cannot renew them.
    package var hasDataTables: Bool { !dataTables.isEmpty }
}
