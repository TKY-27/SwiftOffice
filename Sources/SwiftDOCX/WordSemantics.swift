import SwiftOfficeCore
import SwiftOfficeRender

/// Where the parts of a paragraph belong in the structure of the document.
struct WordParagraphPath {
    /// The paragraph, or the text of a list item.
    var text: [SemanticNode] = []
    /// The number or bullet in front of it.
    var label: [SemanticNode] = []
    /// Shapes with text of their own stand behind the paragraph, not in it.
    var surroundings: [SemanticNode] = []
    /// The ID for the next of these shapes.
    var nextID = 0
    var rubyCount = 0

    mutating func apply(to column: inout WordColumn) {
        tag(&column.backgroundElements)
        tag(&column.elements)
        tag(&column.pageElements)
        tag(&column.pageBackgroundElements)
    }

    private mutating func tag(_ elements: inout [PageElement]) {
        for index in elements.indices {
            switch elements[index] {
            case .textBox where elements[index].semantics.isLabel:
                elements[index].semantics = label
            case .textBox, .picture, .chart:
                elements[index] = elements[index].enclosed(in: text)
            case .shape(let shape) where shape.text == nil:
                if shape.altText != nil { elements[index] = elements[index].enclosed(in: text) }
            case .shape, .group:
                elements[index] = elements[index].enclosed(in: surroundings + [SemanticNode(.section, id: nextID)])
                nextID += 1
            case .connector, .table, .preserved:
                break
            }
        }
    }
}

private extension [SemanticNode] {
    var isLabel: Bool {
        if case .listLabel = first?.role { true } else { false }
    }
}

/// Where a flow stands in the structure of the document.
struct WordStructure {
    /// What all of its text belongs to.
    var parent: [SemanticNode] = []
    var nextID = 0
    var lists = SemanticLists()
}

extension WordParagraphLayoutState {
    /// The node of another reading above characters. Its number tells those of one paragraph apart.
    mutating func nextRuby() -> SemanticNode {
        path[0].rubyCount += 1
        return SemanticNode(.ruby, id: path[0].rubyCount, isLocal: true)
    }
}

extension WordFlow {
    /// Notes stand behind everything else, in the order of their numbers.
    static func noteNode(_ id: Int, isEndnote: Bool) -> SemanticNode {
        SemanticNode(.note, id: (isEndnote ? 600_000_000 : 500_000_000) + min(max(id, 0), 99_999_999))
    }

    /// Takes the place of a table in the structure, and returns its path.
    mutating func beginPart(_ table: WordTable) -> [SemanticNode] {
        if structure.isEmpty { structure = [WordStructure()] }
        defer { structure[0].nextID += 1 }
        structure[0].lists.end()
        return structure[0].parent + [SemanticNode(.table(table.semantics), id: structure[0].nextID)]
    }

    /// The place of a paragraph in the structure.
    mutating func beginPart(_ paragraph: WordParagraph, headingLevel: Int?) -> WordParagraphPath {
        if structure.isEmpty { structure = [WordStructure()] }
        var parent = structure[0].parent
        if case .endnote(let note) = paragraph.layoutOrigin.value { parent.append(Self.noteNode(Int(note), isEndnote: true)) }
        let id = structure[0].nextID
        var path = WordParagraphPath(surroundings: parent, nextID: id + 1)
        if let list = paragraph.list {
            let item = structure[0].lists.item(level: list.level, key: list.numberingID, isOrdered: list.kind == .numbered, id: id)
            path.text = parent + item + [SemanticLists.body]
            path.label = parent + item + [SemanticLists.label]
        }
        if let headingLevel, !paragraph.isTOCEntry {
            // A numbered heading is no item of a list. Its number is the start of its text.
            structure[0].lists.end()
            let title = paragraph.plainText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            path.text = parent + [SemanticNode(.heading(headingLevel), id: id, title: title)]
            path.label = path.text
        } else if paragraph.list == nil {
            structure[0].lists.end()
            path.text = parent + [SemanticNode(.paragraph, id: id)]
        }
        return path
    }
}

extension WordTable {
    var semantics: SemanticTable {
        SemanticTable {
            let grid = grid
            let headerCount = rows.prefix { $0.isHeader }.count
            return rows.indices.flatMap { row in
                zip(rows[row].cells, grid[row].columns).compactMap { cell, columns -> SemanticTable.Cell? in
                    guard !columns.isEmpty else { return nil }
                    // What continues a cell from above is covered by it.
                    let end = cell.verticalMerge == .restart ? grid[row].mergeEnds[columns.lowerBound] ?? row : row
                    return SemanticTable.Cell(
                        rows: row...max(row, end), columns: ClosedRange(columns), scope: row < headerCount ? .column : nil
                    )
                }
            }
        }
    }
}

extension SwiftOfficeCore.XMLElement {
    /// `wp:docPr` of a `w:drawing`. Drawings nest deeply and are laid out on small stacks, so this does not search.
    var drawingProperties: SwiftOfficeCore.XMLElement? {
        (firstChild(localName: "inline") ?? firstChild(localName: "anchor"))?.firstChild(localName: "docPr")
    }

    /// Whether the author has marked this drawing as decoration.
    var isDecorativeDrawing: Bool {
        let marks = drawingProperties?.firstChild(localName: "extLst")?.children(localName: "ext")
            .compactMap { $0.firstChild(localName: "decorative")?.attribute(localName: "val") } ?? []
        return marks.contains("1") || marks.contains("true")
    }
}

extension WordDocument {
    /// The language of the text, as the defaults of the file have it: they name one for Latin and one for East Asian text.
    var textLanguage: String? {
        guard let stated = resolvedStyles.languages.value?.value else { return nil }
        guard let eastAsian = stated.eastAsian else { return stated.latin }
        var (letters, wide) = (0, 0)
        for case .paragraph(let paragraph) in sections.lazy.flatMap(\.blocks).prefix(100) {
            for scalar in paragraph.plainText.unicodeScalars where scalar.properties.isAlphabetic {
                letters += 1
                if scalar.value >= 0x1100 { wide += 1 }
            }
        }
        return wide * 2 > letters ? eastAsian : stated.latin
    }
}
