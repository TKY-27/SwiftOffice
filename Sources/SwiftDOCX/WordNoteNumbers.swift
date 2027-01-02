import Foundation
import SwiftOfficeCore

/// `w:footnotePr` or `w:endnotePr`: how notes are numbered.
struct WordNoteFormat: Sendable, Hashable {
    enum Restart: String { case continuous, eachSect, eachPage }

    var numFmt: String
    var start = 1
    var restart = Restart.continuous

    /// Word numbers footnotes 1, 2, 3 and endnotes i, ii, iii.
    static let footnotes = WordNoteFormat(numFmt: "decimal")
    static let endnotes = WordNoteFormat(numFmt: "lowerRoman")

    /// These settings with what `element` says instead.
    func overridden(by element: SwiftOfficeCore.XMLElement?) -> WordNoteFormat {
        func value(_ name: String) -> String? { element?.firstChild(localName: name)?.attribute(localName: "val") }
        var result = self
        result.numFmt = value("numFmt") ?? numFmt
        result.start = value("numStart").flatMap(Int.init) ?? start
        result.restart = value("numRestart").map { Restart(rawValue: $0) ?? .continuous } ?? restart
        return result
    }
}

/// What footnotes and endnotes are called: the number of their place in the text, not their `w:id`.
struct WordNoteNumbers {
    struct Number {
        /// `nil` for a note whose reference has a mark of its own.
        let value: Int?
        let label: String

        static let ownMark = Number(value: nil, label: "")
    }

    private(set) var footnotes: [Int: Number] = [:]
    private(set) var endnotes: [Int: Number] = [:]
    /// Endnotes in the order in which the text refers to them.
    private(set) var endnoteOrder: [Int] = []

    /// Whether footnotes start again on every page, so that their numbers depend on the layout.
    private(set) var restartsOnPages = false

    init() {}

    /// `pages` has the pages of footnotes, where they are known. Without them, numbers that start again on every page continue.
    init(sections: [WordSection], settings: WordLayoutSettings, pages: [Int: Int] = [:]) {
        var next = (footnote: settings.footnotes.start, endnote: settings.endnotes.start)
        var page: Int?
        for (index, section) in sections.enumerated() {
            let scope = ["w": WordNamespaces.w]
            let footnoteProperties = WordSchema.wordChild("footnotePr", of: section.preservedSectPr, inheriting: scope)
            let endnoteProperties = WordSchema.wordChild("endnotePr", of: section.preservedSectPr, inheriting: scope)
            let footnoteFormat = settings.footnotes.overridden(by: footnoteProperties)
            let endnoteFormat = settings.endnotes.overridden(by: endnoteProperties)
            if index == 0 || footnoteFormat.restart == .eachSect { next.footnote = footnoteFormat.start }
            if index == 0 || endnoteFormat.restart == .eachSect { next.endnote = endnoteFormat.start }
            Self.visitReferences(in: section.blocks) { reference in
                switch reference {
                case .footnoteReference(let note) where note.hasOwnMark.value == true:
                    footnotes[note.id] = footnotes[note.id] ?? .ownMark
                case .endnoteReference(let note) where note.hasOwnMark.value == true:
                    if endnotes[note.id] == nil { endnoteOrder.append(note.id) }
                    endnotes[note.id] = endnotes[note.id] ?? .ownMark
                case .footnoteReference(let note) where footnotes[note.id] == nil:
                    if footnoteFormat.restart == .eachPage {
                        restartsOnPages = true
                        if let own = pages[note.id], own != page { (page, next.footnote) = (own, footnoteFormat.start) }
                    }
                    footnotes[note.id] = Self.number(&next.footnote, footnoteFormat)
                case .endnoteReference(let note) where endnotes[note.id] == nil:
                    endnotes[note.id] = Self.number(&next.endnote, endnoteFormat)
                    endnoteOrder.append(note.id)
                default: break
                }
            }
        }
    }

    private static func number(_ next: inout Int, _ format: WordNoteFormat) -> Number {
        defer { next = next == .max ? next : next + 1 }
        return Number(value: next, label: WordNumberingFormatter.formatNumber(next, format: format.numFmt))
    }

    /// Calls `visit` with every note reference in reading order.
    static func visitReferences(in blocks: [WordBlock], _ visit: (WordInline) -> Void) {
        for block in blocks {
            switch block {
            case .paragraph(let paragraph): visitReferences(in: paragraph.content, visit)
            case .table(let table):
                for row in table.rows { for cell in row.cells { visitReferences(in: cell.blocks, visit) } }
            default: break
            }
        }
    }

    private static func visitReferences(in inlines: [WordInline], _ visit: (WordInline) -> Void) {
        for inline in inlines {
            switch inline {
            case .footnoteReference, .endnoteReference: visit(inline)
            case .shape(let shape): visitReferences(in: shape.textBlocks, visit)
            case .revision(let revision) where revision.type == .insertion: visitReferences(in: revision.content, visit)
            default: break
            }
        }
    }
}
