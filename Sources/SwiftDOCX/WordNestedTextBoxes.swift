import SwiftOfficeCore

/// Word refuses a whole document with a shape that has text inside a comment, a footnote, an endnote or another shape.
/// Shapes without text may stand there. Other formats allow both.
extension WordDocument {
    /// Text boxes that keep Word from opening the document. Those that the file had already are left alone.
    func nestedTextBoxIssues() -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        func check(_ blocks: [WordBlock], isInside: Bool, _ location: DocumentLocation) {
            Self.visitTextBoxes(in: blocks) { shape in
                let isFromFile = importToken != nil && shape.source.value?.token === importToken
                if isInside, !isFromFile {
                    issues.append(ValidationIssue(
                        severity: .error, code: "DOCX_NESTED_TEXT_BOX", location: location,
                        message: "Word does not open a document with a text box in a comment, a note or another text box."
                    ))
                }
                check(shape.textBlocks, isInside: true, location)
            }
        }
        for (index, section) in sections.enumerated() {
            let parts = [
                section.header, section.footer, section.firstPageHeader, section.firstPageFooter, section.evenPageHeader,
                section.evenPageFooter
            ]
            for blocks in [section.blocks] + parts.compactMap({ $0 }) { check(blocks, isInside: false, .section(index)) }
        }
        for note in footnotes { check(note.blocks, isInside: true, .part("/word/footnotes.xml")) }
        for note in endnotes { check(note.blocks, isInside: true, .part("/word/endnotes.xml")) }
        for comment in comments { check(comment.blocks, isInside: true, .part("/word/comments.xml")) }
        return issues
    }

    private static func visitTextBoxes(in blocks: [WordBlock], _ body: (WordShape) -> Void) {
        func visit(_ inlines: [WordInline]) {
            for inline in inlines {
                if case .shape(let shape) = inline, !shape.textBlocks.isEmpty { body(shape) }
                if case .revision(let change) = inline { visit(change.content) }
            }
        }
        for block in blocks {
            switch block {
            case .paragraph(let paragraph): visit(paragraph.content)
            case .table(let table): for row in table.rows { for cell in row.cells { visitTextBoxes(in: cell.blocks, body) } }
            case .pageBreak, .preserved: break
            }
        }
    }

    /// Puts the content of these text boxes behind the paragraph that holds them. Returns whether there were any.
    package mutating func unpackNestedTextBoxes() -> Bool {
        var found = false
        func unpack(_ blocks: inout [WordBlock], isInside: Bool) {
            var holdsAny = false
            Self.visitTextBoxes(in: blocks) { _ in holdsAny = true }
            guard holdsAny else { return }
            blocks = blocks.flatMap { block -> [WordBlock] in
                switch block {
                case .paragraph(var paragraph):
                    var unpacked: [WordBlock] = []
                    paragraph.content = inlines(paragraph.content, isInside: isInside, &unpacked)
                    return (paragraph.content.isEmpty && !unpacked.isEmpty ? [] : [.paragraph(paragraph)]) + unpacked
                case .table(var table):
                    for row in table.rows.indices {
                        for cell in table.rows[row].cells.indices {
                            unpack(&table.rows[row].cells[cell].blocks, isInside: isInside)
                        }
                    }
                    return [.table(table)]
                case .pageBreak, .preserved:
                    return [block]
                }
            }
        }
        func inlines(_ content: [WordInline], isInside: Bool, _ unpacked: inout [WordBlock]) -> [WordInline] {
            var kept: [WordInline] = []
            for inline in content {
                switch inline {
                case .shape(var shape) where !shape.textBlocks.isEmpty:
                    var text = shape.textBlocks
                    unpack(&text, isInside: true)
                    if isInside {
                        found = true
                        unpacked += text
                    } else {
                        shape.textBlocks = text
                        kept.append(.shape(shape))
                    }
                case .revision(var change):
                    change.content = inlines(change.content, isInside: isInside, &unpacked)
                    kept.append(.revision(change))
                default:
                    kept.append(inline)
                }
            }
            return kept
        }
        for index in sections.indices {
            unpack(&sections[index].blocks, isInside: false)
            let parts: [WritableKeyPath<WordSection, [WordBlock]?>] = [
                \.header, \.footer, \.firstPageHeader, \.firstPageFooter, \.evenPageHeader, \.evenPageFooter
            ]
            for part in parts {
                guard var blocks = sections[index][keyPath: part] else { continue }
                unpack(&blocks, isInside: false)
                sections[index][keyPath: part] = blocks
            }
        }
        for index in footnotes.indices { unpack(&footnotes[index].blocks, isInside: true) }
        for index in endnotes.indices { unpack(&endnotes[index].blocks, isInside: true) }
        for index in comments.indices { unpack(&comments[index].blocks, isInside: true) }
        return found
    }
}
