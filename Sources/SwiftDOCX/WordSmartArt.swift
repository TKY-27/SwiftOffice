import SwiftOfficeCore
import SwiftOfficeRender

extension WordDocument {
    /// The SmartArt objects of the document in reading order, also those in headers, footers, notes and comments.
    public var smartArt: [SmartArtDiagram] {
        var found: [SmartArtDiagram] = []
        func visit(_ blocks: [WordBlock]?) {
            for block in blocks ?? [] {
                switch block {
                case .paragraph(let paragraph): visit(paragraph.content)
                case .table(let table): for row in table.rows { for cell in row.cells { visit(cell.blocks) } }
                case .preserved(let element): found += element.smartArt
                case .pageBreak: break
                }
            }
        }
        func visit(_ inlines: [WordInline]) {
            for inline in inlines {
                switch inline {
                case .revision(let revision): visit(revision.content)
                case .shape(let shape): visit(shape.textBlocks)
                case .preserved(let element): found += element.smartArt
                default: break
                }
            }
        }
        for section in sections {
            visit(section.blocks)
            for part in [
                section.header, section.footer, section.firstPageHeader, section.firstPageFooter, section.evenPageHeader,
                section.evenPageFooter
            ] { visit(part) }
        }
        for note in footnotes + endnotes { visit(note.blocks) }
        for comment in comments { visit(comment.blocks) }
        return found
    }
}

extension WordPreservedElement {
    /// Read from the file when somebody asks, because pages and saving do not need it.
    fileprivate var smartArt: [SmartArtDiagram] {
        guard let source = drawing.value?.source else { return [] }
        return relationships.filter { !$0.isExternal && $0.type.hasSuffix("/diagramData") }.compactMap { link in
            (try? source.package.xmlPart(link.target, limits: source.limits)?.root).flatMap { $0 }.flatMap(SmartArtDiagram.init)
        }
    }
}
