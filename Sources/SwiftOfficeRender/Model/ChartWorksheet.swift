import SwiftOfficeCore

/// The cells of a worksheet part, changed in place.
struct ChartSheetXML {
    private var root: XMLElement
    private let dataIndex: Int
    private let prefix: String
    /// Rows and their cells by number, which the file may leave out.
    private var rows: [(number: Int, element: XMLElement, cells: [(column: Int, element: XMLElement)])] = []
    /// Cells that a formula in another cell fills.
    private var filled: [ChartRange] = []
    private let merged: [ChartRange]

    /// What a cell holds, as far as a chart can show it.
    enum Content {
        case empty
        case number(Double, style: Int)
        case text(String)
        /// An error, a truth value or a date as text.
        case other
    }

    init?(_ root: XMLElement) {
        guard let index = root.childIndex("sheetData"), case .element(let data) = root.children[index] else { return nil }
        self.root = root
        dataIndex = index
        prefix = root.prefix.map { $0 + ":" } ?? ""
        func ranges(_ nodes: [XMLElement]) -> [ChartRange] {
            nodes.compactMap { $0.attribute(localName: "ref").flatMap { try? ChartRange("x!" + $0) } }
        }
        merged = ranges(root.children(localName: "mergeCells").flatMap(\.elementChildren))
        for row in data.children(localName: "row") {
            let number = row.attribute(localName: "r").flatMap(Int.init) ?? (rows.last?.number ?? 0) + 1
            var cells: [(column: Int, element: XMLElement)] = []
            for cell in row.children(localName: "c") {
                let column = cell.attribute(localName: "r").flatMap { ChartCell($0) }?.column ?? (cells.last?.column ?? 0) + 1
                guard column > cells.last?.column ?? 0 else { return nil }
                cells.append((column, cell))
            }
            guard number > rows.last?.number ?? 0, number <= 1_048_576 else { return nil }
            rows.append((number, row, cells))
            filled += ranges(cells.compactMap { $0.element.firstChild(localName: "f") }.filter {
                ["array", "dataTable"].contains($0.attribute(localName: "t"))
            })
        }
    }

    /// The place of a row, or where it would go.
    private func rowIndex(_ number: Int) -> Int {
        var low = 0, high = rows.count
        while low < high {
            let middle = (low + high) / 2
            if rows[middle].number < number { low = middle + 1 } else { high = middle }
        }
        return low
    }

    private func cell(_ cell: ChartCell) -> XMLElement? {
        let index = rowIndex(cell.row)
        guard rows.indices.contains(index), rows[index].number == cell.row else { return nil }
        return rows[index].cells.first { $0.column == cell.column }?.element
    }

    func isOccupied(_ target: ChartCell) -> Bool {
        cell(target).map { node in
            node.firstChild(localName: "f") != nil || ["v", "is"].contains { !(node.firstChild(localName: $0)?.textContent ?? "").isEmpty }
        } ?? false
    }

    func content(of target: ChartCell, strings: [String]) -> Content {
        guard let node = cell(target) else { return .empty }
        let value = node.firstChild(localName: "v")?.textContent ?? ""
        switch node.attribute(localName: "t") ?? "n" {
        case "n": return value.isEmpty ? .empty : Double(value).map {
            .number($0, style: node.attribute(localName: "s").flatMap(Int.init) ?? 0)
        } ?? .other
        case "s": return Int(value).flatMap { strings.indices.contains($0) ? .text(strings[$0]) : nil } ?? .other
        case "str": return .text(value)
        case "inlineStr":
            let text = node.firstChild(localName: "is")
            let runs = text?.children(localName: "r").compactMap { $0.firstChild(localName: "t")?.textContent } ?? []
            return .text(text?.firstChild(localName: "t")?.textContent ?? runs.joined())
        default: return .other
        }
    }

    /// Refuses cells whose value is not their own: with a formula, filled by one, or covered by a merged cell.
    func checkCanWrite(_ target: ChartCell, isNew: Bool) throws(ChartWorkbookProblem) {
        if cell(target)?.firstChild(localName: "f") != nil || filled.contains(where: { $0.contains(target) }) {
            throw ChartWorkbookProblem("the cell \(target) has a formula.")
        }
        if merged.contains(where: { $0.contains(target) && (isNew || $0.start != target) }) {
            throw ChartWorkbookProblem("the cell \(target) is part of a merged cell.")
        }
    }

    /// Charts leave out the cells of hidden rows and columns.
    func hidesAny(of range: ChartRange) -> Bool {
        func isHidden(_ node: XMLElement) -> Bool {
            DrawingMLChartReader.parseOptionalBool(node.attribute(localName: "hidden")) == true
        }
        let columns = root.children(localName: "cols").flatMap { $0.children(localName: "col") }
        return rows.contains { range.rows.contains($0.number) && isHidden($0.element) } || columns.contains { node in
            guard isHidden(node), let first = node.attribute(localName: "min").flatMap(Int.init),
                  let last = node.attribute(localName: "max").flatMap(Int.init) else { return false }
            return first <= range.columns.upperBound && last >= range.columns.lowerBound
        }
    }

    /// Changes the value of a cell and nothing else about it. A new cell looks like its neighbour.
    mutating func set(
        _ value: ChartWorkbookEditor.Value, at target: ChartCell, like neighbor: ChartCell?, keepsText: Bool = false
    ) {
        let old = cell(target)
        var node = old ?? XMLElement(prefix + "c", [("r", target.description)])
        if old == nil, let style = neighbor.flatMap(cell)?.attribute(localName: "s") { node[attribute: "s"] = style }
        let wasNumber = old != nil && ["n", ""].contains(node.attribute(localName: "t") ?? "") && node.firstChild(localName: "v") != nil
        node.children.removeAll { if case .element(let child) = $0 { ["v", "is"].contains(child.localName) } else { true } }
        for name in ["t", "vm"] { node[attribute: name] = nil }
        var number: Double?
        switch value {
        case .number(let value): number = value
        case .text(let text): number = wasNumber && !keepsText ? Double(text) : nil
        case .blank: break
        }
        if let number {
            node.children.insert(.element(XMLElement(prefix + "v", text: DrawingMLChartWriter.formatNumericValue(number))), at: 0)
        } else if case .text(let text) = value, !text.isEmpty {
            node[attribute: "t"] = "inlineStr"
            let words = XMLElement(prefix + "t", [("xml:space", "preserve")], text: text)
            node.children.insert(.element(XMLElement(prefix + "is", elements: [words])), at: 0)
        }
        insert(node, at: target)
    }

    private mutating func insert(_ node: XMLElement, at target: ChartCell) {
        let index = rowIndex(target.row)
        if !rows.indices.contains(index) || rows[index].number != target.row {
            // Rows without a number follow each other, like cells without an address below.
            for other in rows.indices where rows[other].element.attribute(localName: "r") == nil {
                rows[other].element[attribute: "r"] = String(rows[other].number)
            }
            rows.insert((target.row, XMLElement(prefix + "row", [("r", String(target.row))]), []), at: index)
        }
        if let found = rows[index].cells.firstIndex(where: { $0.column == target.column }) {
            rows[index].cells[found].element = node
        } else {
            let place = rows[index].cells.firstIndex { $0.column > target.column } ?? rows[index].cells.count
            // Cells without an address follow each other. An insertion moves them unless each gets its own.
            for other in rows[index].cells.indices {
                let address = ChartCell(row: target.row, column: rows[index].cells[other].column)
                rows[index].cells[other].element[attribute: "r"] = address.description
            }
            rows[index].cells.insert((target.column, node), at: place)
            // Only a hint for the reader, and no longer right.
            rows[index].element[attribute: "spans"] = nil
        }
        extendDimension(to: target)
    }

    /// The worksheet with the changed cells.
    var element: XMLElement {
        guard case .element(var data) = root.children[dataIndex] else { return root }
        var root = root
        data.children = rows.map { row in
            var element = row.element
            let others = element.children.filter { if case .element(let node) = $0 { node.localName != "c" } else { false } }
            element.children = row.cells.map { .element($0.element) } + others
            return .element(element)
        }
        root.children[dataIndex] = .element(data)
        return root
    }

    private mutating func extendDimension(to cell: ChartCell) {
        guard let index = root.childIndex("dimension"), case .element(var node) = root.children[index],
              let range = node.attribute(localName: "ref").flatMap({ try? ChartRange("x!" + $0) }),
              !range.rows.contains(cell.row) || !range.columns.contains(cell.column) else { return }
        let first = ChartCell(row: min(range.rows.lowerBound, cell.row), column: min(range.columns.lowerBound, cell.column))
        let last = ChartCell(row: max(range.rows.upperBound, cell.row), column: max(range.columns.upperBound, cell.column))
        node[attribute: "ref"] = "\(first):\(last)"
        root.children[index] = .element(node)
    }
}

/// A table part. Excel repairs a file in which it does not fit the cells.
struct ChartTable {
    private(set) var element: XMLElement

    init(_ element: XMLElement) { self.element = element }

    private var range: ChartRange? { element.attribute(localName: "ref").flatMap { try? ChartRange("x!" + $0) } }
    private var hasHeader: Bool { element.attribute(localName: "headerRowCount") != "0" }
    private var totals: Int { element.attribute(localName: "totalsRowCount").flatMap(Int.init).map { min(max($0, 0), 1_048_576) } ?? 0 }

    func contains(_ cell: ChartCell) -> Bool {
        range?.contains(cell) ?? false
    }

    func totalsContain(_ cell: ChartCell) -> Bool {
        totals > 0 && contains(cell) && cell.row > (range?.rows.upperBound ?? 0) - totals
    }

    /// The name of the column whose header is in this cell.
    func header(at cell: ChartCell) -> String? {
        guard hasHeader, contains(cell), let range, cell.row == range.rows.lowerBound else { return nil }
        let columns = element.firstChild(localName: "tableColumns")?.elementChildren ?? []
        let index = cell.column - range.columns.lowerBound
        return columns.indices.contains(index) ? columns[index].attribute(localName: "name") : nil
    }

    mutating func rename(_ cell: ChartCell, to name: String) throws(ChartWorkbookProblem) {
        guard let range, let index = element.childIndex("tableColumns"),
              case .element(var columns) = element.children[index] else { return }
        let position = cell.column - range.columns.lowerBound
        var nodes = columns.elementChildren
        guard nodes.indices.contains(position) else { return }
        try Self.check(name, in: nodes.enumerated().filter { $0.offset != position }.map(\.element))
        nodes[position][attribute: "name"] = Self.escaped(name)
        columns.children = nodes.map { .element($0) }
        element.children[index] = .element(columns)
    }

    /// The table with the rows or columns up to `end`, if it ended together with the data.
    func extended(from old: ChartRange, to end: ChartCell) -> Self {
        guard let range, range.rows.contains(old.rows.lowerBound), range.columns.contains(old.columns.lowerBound),
              range.rows.upperBound == old.rows.upperBound, end.row > range.rows.upperBound else { return self }
        return resized(range.with(rows: range.rows.lowerBound...end.row))
    }

    /// The table with a column for a new series that starts right behind it.
    func appending(
        _ name: String, at cell: ChartCell, beside neighbor: ChartCell, isDown: Bool
    ) throws(ChartWorkbookProblem) -> Self {
        guard let range, contains(neighbor) else { return self }
        guard isDown else {
            // A series in a row is one more row of the table.
            return cell.row == range.rows.upperBound + 1 && totals == 0 ? resized(range.with(rows: range.rows.lowerBound...cell.row)) : self
        }
        guard cell.column == range.columns.upperBound + 1, hasHeader, cell.row == range.rows.lowerBound else { return self }
        var copy = resized(range.with(columns: range.columns.lowerBound...cell.column))
        guard let index = copy.element.childIndex("tableColumns"), case .element(var columns) = copy.element.children[index] else {
            return self
        }
        let nodes = columns.elementChildren
        try Self.check(name, in: nodes)
        let id = nextNumber(after: nodes.compactMap { $0.attribute(localName: "id").flatMap(Int.init) })
        let tag = nodes.first?.name ?? "tableColumn"
        columns.append(XMLElement(tag, [("id", String(id)), ("name", Self.escaped(name))]))
        columns[attribute: "count"] = String(nodes.count + 1)
        copy.element.children[index] = .element(columns)
        return copy
    }

    private func resized(_ range: ChartRange) -> Self {
        var copy = self
        let first = ChartCell(row: range.rows.lowerBound, column: range.columns.lowerBound)
        copy.element[attribute: "ref"] = "\(first):\(range.end)"
        if let index = element.childIndex("autoFilter"), case .element(var filter) = element.children[index] {
            filter[attribute: "ref"] = "\(first):\(ChartCell(row: range.rows.upperBound - totals, column: range.columns.upperBound))"
            copy.element.children[index] = .element(filter)
        }
        return copy
    }

    private static func check(_ name: String, in columns: [XMLElement]) throws(ChartWorkbookProblem) {
        guard !name.isEmpty else { throw ChartWorkbookProblem("a table column needs a name.") }
        guard !columns.contains(where: { $0.attribute(localName: "name")?.lowercased() == escaped(name).lowercased() }) else {
            throw ChartWorkbookProblem("its table already has a column \(name).")
        }
    }

    private static func escaped(_ name: String) -> String { name.replacing("\n", with: "_x000a_") }
}
