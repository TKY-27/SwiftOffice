import Foundation
import SwiftOffice
import Testing

@Suite("Searching documents")
struct SearchTests {
    private static func cell(_ texts: String...) -> WordTableCell { WordTableCell(blocks: texts.map { .paragraph($0) }) }

    private static var word: OfficeDocument {
        let box = WordShape(width: 90, height: 40, textBlocks: [.paragraph("in-box")])
        let two = WordShape(width: 90, height: 40, textBlocks: [
            .paragraph("x"), .table(WordTable(rows: [WordTableRow(cells: [cell("in-box-table")])]))
        ])
        let revision = WordInlineRevision(type: .insertion, author: "A", content: [.text(WordRun("in-change")), .shape(two)])
        let nested = WordTable(rows: [WordTableRow(cells: [cell("x", "in-nested")])])
        let table = WordTable(rows: [
            WordTableRow(cells: [cell("x"), cell("in-table")]),
            WordTableRow(cells: [WordTableCell(blocks: [.table(nested), .paragraph("x")])])
        ])
        let hidden = WordRun("in-hidden", format: WordRunFormat(isHidden: true))
        return OfficeDocument(WordDocument(
            sections: [
                WordSection(
                    blocks: [
                        .paragraph("in-body"), .table(table),
                        .paragraph(WordParagraph(content: [.text(WordRun("split ")), .shape(box), .revision(revision)])),
                        .paragraph(WordParagraph(content: [.text(hidden), .ruby(WordRuby(base: "in-base", phonetic: "in-phonetic"))]))
                    ],
                    header: [.paragraph("in-header")], firstPageFooter: [.paragraph("x"), .paragraph("in-first")]
                ),
                WordSection(blocks: [.paragraph("in-second")], evenPageFooter: [.paragraph("in-even")])
            ],
            footnotes: [WordNote(id: 5, text: "in-footnote")], endnotes: [WordNote(id: 7, text: "in-endnote")],
            comments: [WordComment(id: 3, author: "A", text: "in-comment")]
        ))
    }

    private static func workbook() throws -> OfficeDocument {
        var sheet = Worksheet(name: "S", rows: [["x", "in-cell"]])
        sheet.comments[try CellAddress("A1")] = CellComment(author: "A", text: "in-note")
        return OfficeDocument(Workbook(sheets: [sheet]))
    }

    private static var deck: OfficeDocument {
        var slide = Slide(title: "in-title")
        slide.notes = "in-speaker-notes"
        slide.comments = [SlideComment(author: "A", text: "in-slide-comment")]
        var deck = Presentation(slides: [Slide(title: "x"), slide])
        deck.properties.title = "in-document-title"
        return OfficeDocument(deck)
    }

    @Test func findsTextWhereverReplacingChangesIt() throws {
        let places: [(OfficeDocument, [String: String])] = [
            (Self.word, [
                "in-body": "paragraph 1", "in-table": "table 1, row 1, column 2",
                "in-nested": "table 1, row 2, column 1, table 1, row 1, column 1, paragraph 2",
                "in-box": "paragraph 2, text box 1", "in-change": "paragraph 2",
                "in-box-table": "paragraph 2, text box 2, table 1, row 1, column 1",
                "in-hidden": "paragraph 3", "in-base": "paragraph 3", "in-phonetic": "paragraph 3", "in-second": "paragraph 4",
                "in-header": "header of section 1", "in-first": "first-page footer of section 1, paragraph 2",
                "in-even": "even-page footer of section 2",
                "in-footnote": "footnote 1", "in-endnote": "endnote 1", "in-comment": "comment 1"
            ]),
            (try Self.workbook(), ["in-cell": "S!B1", "in-note": "note on S!A1"]),
            (Self.deck, [
                "in-title": "slide 2", "in-speaker-notes": "slide 2", "in-slide-comment": "slide 2, comment 1",
                "in-document-title": "document title"
            ])
        ]
        for (document, expected) in places {
            for (text, location) in expected {
                let matches = document.search(text.uppercased())
                #expect(matches.map(\.place).contains(location), "\(text): \(matches.map(\.place))")
                #expect(matches.allSatisfy { $0.text.contains(text) } && document.search(text.uppercased(), caseSensitive: true).isEmpty)
                var edited = document
                #expect(edited.replaceText(text, with: "") == matches.count)
                #expect(edited.search(text).isEmpty, "\(text)")
            }
        }
    }

    /// With the whole text around each match, a small file with many of them filled the memory.
    @Test func matchesBringTheTextNextToThem() {
        let text = (0..<1_000).map { "word\($0) " }.joined()
        let matches = OfficeDocument(WordDocument(blocks: [.paragraph(WordParagraph(text))])).search("word5")
        #expect(matches.count == 111)
        #expect(matches.allSatisfy { $0.before.count <= 200 && $0.after.count <= 200 && text.contains($0.text) })
        #expect(matches[0].before.hasSuffix("word3 word4 ") && matches[0].after.hasPrefix(" word6 word7 "))
    }

    @Test func aCellIsCheckedOnceForEachRule() throws {
        var sheet = Worksheet(name: "S", rows: (1...4).map { [Cell(.number(Double($0))), Cell(.number(9))] })
        sheet.dataValidations = [
            DataValidation(ranges: [try CellRange("A2:A9"), try CellRange("A1:B2")], type: .whole, operator: .lessThan, formula1: "3"),
            DataValidation(ranges: [try CellRange("B4:B4")], type: .whole, operator: .lessThan, formula1: "3")
        ]
        let places = Workbook(sheets: [sheet]).validateDataValidations().compactMap(\.elementName)
        #expect(places == ["S!B1", "S!B2", "S!A3", "S!A4", "S!B4"])
    }

    @Test func differencesAreCountedFromOne() {
        func document(_ first: String, _ second: String, _ footer: String) -> OfficeDocument {
            OfficeDocument(WordDocument(sections: [
                WordSection(blocks: [.paragraph("same"), .paragraph(first)]),
                WordSection(blocks: [.paragraph(second)], footer: [.paragraph(footer)])
            ]))
        }
        let diff = document("a", "b", "c").diff(against: document("A", "B", "C"))
        #expect(diff.entries.map(\.path) == ["block[2]", "section[2].block[1]", "section[2].footer.block[1]"])
    }
}
