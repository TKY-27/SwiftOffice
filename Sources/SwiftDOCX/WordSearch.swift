import SwiftOfficeCore

// MARK: - Finding Text

extension WordDocument {
    /// Every paragraph that contains a text for which `isMatch` holds, with a location for people. Looks at all that
    /// `replaceText(_:)` changes, also at hidden text and at the parts of fields, ruby and equations.
    package func searchText(_ isMatch: @escaping (String) -> Bool) -> [(location: DocumentLocation, place: String, text: String)] {
        var search = WordSearch(isMatch: isMatch)
        // Paragraphs and tables of the body count through all sections.
        var counters = WordSearch.Counters()
        for (index, section) in sections.enumerated() {
            search.location = .section(index)
            search.visit(section.blocks, in: "", counting: &counters)
        }
        let slots: [(String, KeyPath<WordSection, [WordBlock]?>)] = [
            ("header", \.header), ("first-page header", \.firstPageHeader), ("even-page header", \.evenPageHeader),
            ("footer", \.footer), ("first-page footer", \.firstPageFooter), ("even-page footer", \.evenPageFooter)
        ]
        for (index, section) in sections.enumerated() {
            search.location = .section(index)
            for (name, path) in slots {
                search.visit(section[keyPath: path] ?? [], in: sections.count > 1 ? "\(name) of section \(index + 1)" : name)
            }
        }
        search.location = .part("/word/footnotes.xml")
        for (index, note) in footnotes.enumerated() { search.visit(note.blocks, in: "footnote \(index + 1)") }
        search.location = .part("/word/endnotes.xml")
        for (index, note) in endnotes.enumerated() { search.visit(note.blocks, in: "endnote \(index + 1)") }
        search.location = .part("/word/comments.xml")
        for (index, comment) in comments.enumerated() { search.visit(comment.blocks, in: "comment \(index + 1)") }
        return search.found
    }
}

private struct WordSearch {
    let isMatch: (String) -> Bool
    var location = DocumentLocation.section(0)
    var found: [(location: DocumentLocation, place: String, text: String)] = []

    struct Counters {
        var paragraphs = 0, tables = 0, objects = 0
    }

    mutating func visit(_ blocks: [WordBlock], in place: String) {
        var counters = Counters()
        visit(blocks, in: place, counting: &counters)
    }

    mutating func visit(_ blocks: [WordBlock], in place: String, counting counters: inout Counters) {
        // A single paragraph in a cell, note or text box needs no number.
        let needsNumber = place.isEmpty || blocks.count > 1
        func numbered(_ name: String, _ number: Int) -> String {
            [place, needsNumber || name != "paragraph" ? "\(name) \(number)" : ""].filter { !$0.isEmpty }.joined(separator: ", ")
        }
        for block in blocks {
            switch block {
            case .pageBreak: break
            case .preserved(let object):
                counters.objects += 1
                add([object.plainText] + WordPlaceholders.scopes(in: [block]), at: numbered("object", counters.objects))
            case .paragraph(let paragraph):
                counters.paragraphs += 1
                visit(paragraph, at: numbered("paragraph", counters.paragraphs))
            case .table(let table):
                counters.tables += 1
                for (row, content) in table.rows.enumerated() {
                    for (column, cell) in content.cells.enumerated() {
                        visit(cell.blocks, in: "\(numbered("table", counters.tables)), row \(row + 1), column \(column + 1)")
                    }
                }
            }
        }
    }

    private mutating func visit(_ paragraph: WordParagraph, at place: String) {
        var own = paragraph
        var boxes: [WordShape] = []
        own.content.takeShapes(into: &boxes)
        add([own.plainText] + WordPlaceholders.scopes(in: [.paragraph(own)]), at: place)
        for (index, box) in boxes.enumerated() { visit(box.textBlocks, in: "\(place), text box \(index + 1)") }
    }

    /// The first text is what people see; the others are what it hides.
    private mutating func add(_ texts: [String], at place: String) {
        guard let match = texts.first(where: isMatch) else { return }
        found.append((location, place, match))
    }
}

extension [WordInline] {
    fileprivate mutating func takeShapes(into shapes: inout [WordShape]) {
        self = compactMap { inline in
            switch inline {
            case .shape(let shape):
                shapes.append(shape)
                return nil
            case .revision(var revision) where revision.type == .insertion:
                revision.content.takeShapes(into: &shapes)
                return .revision(revision)
            default: return inline
            }
        }
    }
}
