import Foundation

/// What a part of a page is to a screen reader.
package enum SemanticRole: Sendable {
    package enum HeaderScope: String, Sendable {
        case row = "Row"
        case column = "Column"
    }

    /// Content that is skipped when a page is read.
    package enum Artifact: Sendable {
        case layout, pageHeader, pageFooter
        /// Rows at the top of a page that stood on an earlier one. They are read where they come first, so that a page on its own
        /// still has them. The ID of the node tells one repetition from another.
        case repetition
    }

    case document
    case section
    /// The level in the document, from 1. Files that skip levels get others.
    case heading(Int)
    case paragraph
    case list(ordered: Bool)
    case listItem
    case listLabel
    case listBody
    case table(SemanticTable)
    case tableRow
    /// `rowSpan` counts all rows of the document, also those that are not exported.
    case tableHeader(scope: HeaderScope, rowSpan: Int, columnSpan: Int)
    case tableCell(rowSpan: Int, columnSpan: Int)
    /// Where it stands follows from what is painted.
    case figure(altText: String)
    case link
    case ruby
    case rubyBase
    case rubyText
    case note
    case artifact(Artifact)

    /// Text goes directly into it. Others hold paragraphs.
    var holdsText: Bool {
        switch self {
        case .heading, .paragraph, .listLabel, .listBody, .figure, .link, .ruby, .rubyBase, .rubyText: true
        case .document, .section, .list, .listItem, .table, .tableRow, .tableHeader, .tableCell, .note, .artifact: false
        }
    }
}

/// One step on the way from the document to an element. Elements keep their whole path: it stays with them when a layout moves
/// them, cuts pages between them or breaks a table or chart down into shapes, and equal paths meet in one structure element.
package struct SemanticNode: Sendable {
    package let role: SemanticRole
    /// Tells the children of a node apart. They are read in this order, wherever they are painted.
    package let id: Int
    /// Only means something on one page, and is read where it is painted.
    package let isLocal: Bool
    /// The text of a heading or the name of a section.
    package let title: String?
    /// For a cell over several rows that goes on here, on a page behind its first row.
    package var isContinued = false

    package init(_ role: SemanticRole, id: Int = 0, isLocal: Bool = false, title: String? = nil) {
        (self.role, self.id, self.isLocal, self.title) = (role, id, isLocal, title)
    }

    package static func artifact(_ kind: SemanticRole.Artifact = .layout) -> SemanticNode { SemanticNode(.artifact(kind)) }
}

/// The rows and cells of a table, also those without text: every row has to fill all columns.
package struct SemanticTable: Sendable {
    package struct Cell: Sendable {
        let rows: ClosedRange<Int>
        let columns: ClosedRange<Int>
        /// `nil` for a cell with data.
        let scope: SemanticRole.HeaderScope?

        package init(rows: ClosedRange<Int>, columns: ClosedRange<Int>, scope: SemanticRole.HeaderScope? = nil) {
            (self.rows, self.columns, self.scope) = (rows, columns, scope)
        }
    }

    /// Only asked for when a file is tagged.
    private let cells: @Sendable () -> [Cell]

    package init(_ cells: @escaping @Sendable () -> [Cell]) { self.cells = cells }

    /// The nodes of each row. Rows and columns in which no cell begins are left out, and gaps become empty cells. Only looks at
    /// cells and at what reaches down from above, so that a wide table with few cells is no more work than its cells.
    func rows() throws(OfficeError) -> [(row: SemanticNode, cells: [SemanticNode])] {
        let cells = cells()
        let columns = Set(cells.map(\.columns.lowerBound)).sorted()
        /// The place of the first column from `column` on.
        func place(_ column: Int) -> Int {
            var (low, high) = (0, columns.count)
            while low < high {
                let middle = (low + high) / 2
                if columns[middle] < column { low = middle + 1 } else { high = middle }
            }
            return low
        }
        let byRow = Dictionary(grouping: cells, by: \.rows.lowerBound)
        var work = SecurityLimits.standard.maxXMLNodeCount
        /// Cells from above that reach into the row, by place.
        var above: [(places: Range<Int>, lastRow: Int)] = []
        var result: [(row: SemanticNode, cells: [SemanticNode])] = []
        for row in byRow.keys.sorted() {
            above.removeAll { $0.lastRow < row }
            var nodes: [SemanticNode] = []
            var reaching: [(places: Range<Int>, lastRow: Int)] = []
            var (next, covered) = (0, above[...])
            /// Skips what is covered and fills what is free, up to `end`.
            func advance(to end: Int) {
                while next < end {
                    if let first = covered.first, first.places.lowerBound <= next {
                        next = max(next, first.places.upperBound)
                        covered.removeFirst()
                        continue
                    }
                    let free = min(end, covered.first?.places.lowerBound ?? end)
                    nodes.append(SemanticNode(.tableCell(rowSpan: 1, columnSpan: free - next), id: columns[next]))
                    next = free
                }
            }
            for cell in (byRow[row] ?? []).sorted(by: { $0.columns.lowerBound < $1.columns.lowerBound }) {
                let start = place(cell.columns.lowerBound)
                advance(to: start)
                while let first = covered.first, first.places.lowerBound <= start {
                    next = max(next, first.places.upperBound)
                    covered.removeFirst()
                }
                // Something from above or beside is there already.
                guard next == start else { continue }
                let end = min(place(cell.columns.upperBound + 1), covered.first?.places.lowerBound ?? columns.count)
                let (rowSpan, columnSpan) = (cell.rows.count, end - start)
                nodes.append(SemanticNode(
                    cell.scope.map { .tableHeader(scope: $0, rowSpan: rowSpan, columnSpan: columnSpan) }
                        ?? .tableCell(rowSpan: rowSpan, columnSpan: columnSpan),
                    id: cell.columns.lowerBound
                ))
                if rowSpan > 1 { reaching.append((start..<end, cell.rows.upperBound)) }
                next = end
            }
            advance(to: columns.count)
            work -= nodes.count + above.count
            guard work >= 0 else { throw .sceneTooComplex }
            if !reaching.isEmpty { above = (above + reaching).sorted { $0.places.lowerBound < $1.places.lowerBound } }
            result.append((SemanticNode(.tableRow, id: row), nodes))
        }
        return result
    }

    /// The steps from a table to one of its cells.
    package static func path(row: Int, column: Int) -> [SemanticNode] {
        // What kind of cell it is follows from the table.
        [SemanticNode(.tableRow, id: row), SemanticNode(.tableCell(rowSpan: 1, columnSpan: 1), id: column)]
    }
}

/// Puts paragraphs with bullets or numbers that follow each other into lists, and deeper ones into lists inside an item.
package struct SemanticLists: Sendable {
    private struct Kind: Equatable {
        let level: Int
        let key: Int?
        let isOrdered: Bool
    }

    /// The lists around the next item, with the paths of each and of its last item.
    private var open: [(kind: Kind, list: [SemanticNode], item: [SemanticNode])] = []

    package init() {}

    /// The path of the next item. Its children are a `.listLabel` with the ID 0 and a `.listBody` with the ID 1. Another `key`
    /// begins another list.
    package mutating func item(level: Int, key: Int? = nil, isOrdered: Bool, id: Int) -> [SemanticNode] {
        let kind = Kind(level: level, key: key, isOrdered: isOrdered)
        while let last = open.last, last.kind.level >= level, last.kind != kind {
            open.removeLast()
        }
        let list: [SemanticNode]
        if let last = open.last, last.kind == kind {
            list = last.list
            open.removeLast()
        } else {
            let parent = open.last.map { $0.item + [Self.body] } ?? []
            list = parent + [SemanticNode(.list(ordered: isOrdered), id: id)]
        }
        let item = list + [SemanticNode(.listItem, id: id)]
        open.append((kind, list, item))
        return item
    }

    package mutating func end() { open.removeAll() }

    package static let label = SemanticNode(.listLabel, id: 0)
    package static let body = SemanticNode(.listBody, id: 1)
}

extension PageElement {
    /// The path from the document to what this element belongs to. Without one, the kind of the element decides.
    package var semantics: [SemanticNode] {
        get {
            switch self {
            case .textBox(let v): v.semantics.value
            case .shape(let v): v.semantics.value
            case .picture(let v): v.semantics.value
            case .table(let v): v.semantics.value
            case .chart(let v): v.semantics.value
            case .connector(let v): v.semantics.value
            case .group(let v): v.semantics.value
            case .preserved(let v): v.semantics.value
            }
        }
        set {
            switch self {
            case .textBox(var v): v.semantics.value = newValue; self = .textBox(v)
            case .shape(var v): v.semantics.value = newValue; self = .shape(v)
            case .picture(var v): v.semantics.value = newValue; self = .picture(v)
            case .table(var v): v.semantics.value = newValue; self = .table(v)
            case .chart(var v): v.semantics.value = newValue; self = .chart(v)
            case .connector(var v): v.semantics.value = newValue; self = .connector(v)
            case .group(var v): v.semantics.value = newValue; self = .group(v)
            case .preserved(var v): v.semantics.value = newValue; self = .preserved(v)
            }
        }
    }

    /// The element inside `path`.
    package func enclosed(in path: [SemanticNode]) -> PageElement {
        var result = self
        result.semantics = path + semantics
        return result
    }

    /// The element as a part of its table that shows something but has no text.
    package func asDecoration(in path: [SemanticNode]) -> PageElement {
        var result = self
        result.semantics = path + [.artifact()]
        return result
    }

    /// The element as a repetition of what stands on an earlier page; see `SemanticRole.Artifact.repetition`.
    package func asRepetition(_ number: Int) -> PageElement {
        var result = self
        if !semantics.isEmpty { result.semantics = [SemanticNode(.artifact(.repetition), id: number)] + semantics }
        return result
    }

    /// The element as something that is skipped when the page is read.
    package func asArtifact(_ kind: SemanticRole.Artifact = .layout) -> PageElement {
        var result = self
        result.semantics = [.artifact(kind)]
        return result
    }
}
