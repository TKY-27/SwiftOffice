import Foundation
import SwiftDOCX
import Testing

@Suite("Word document API")
struct WordAPITests {
    private static let twoSections = WordDocument(sections: [
        WordSection(blocks: [.paragraph("one")], header: [.paragraph("top")]),
        WordSection(blocks: [.paragraph("two")], pageSetup: .a4Landscape)
    ])

    // MARK: - Sections

    @Test func aDocumentAlwaysHasASection() throws {
        var document = WordDocument(sections: [])
        #expect(document.sections == [WordSection()] && document.blocks.isEmpty)
        document.sections.removeAll()
        document.append(.paragraph("text"))
        #expect(document.sections == [WordSection(blocks: [.paragraph("text")])])
        let decoded = try JSONDecoder().decode(WordDocument.self, from: Data(#"{"sections":[]}"#.utf8))
        #expect(decoded.sections == [WordSection()])
    }

    @Test func blocksSpanTheSectionsAndNewOnesGoToTheLast() throws {
        var document = Self.twoSections
        document.append(.paragraph("three"))
        document.append(contentsOf: [.paragraph("four"), .paragraph("five")])
        #expect(document.sections.map(\.paragraphs.count) == [1, 4])
        let reopened = try WordDocument(data: document.data())
        #expect(reopened.blocks == document.blocks && reopened.plainText() == "one\ntwo\nthree\nfour\nfive")
        #expect(reopened.sections[1].pageSetup.isLandscape && !reopened.sections[0].pageSetup.isLandscape)
    }

    @Test func updatingParagraphsReachesEveryStoryOfTheSections() throws {
        var document = Self.twoSections
        document.append(.table(WordTable([["cell"]], hasHeaderRow: false)))
        let box = WordShape(width: 90, height: 40, textBlocks: [.paragraph("box")])
        let inserted = WordInlineRevision(type: .insertion, content: [
            .shape(WordShape(width: 90, height: 40, textBlocks: [.paragraph("new box")]))
        ])
        document.append(.paragraph(WordParagraph(content: [.text(WordRun("around ")), .shape(box), .revision(inserted)])))
        var seen: [String] = []
        document.updateParagraphs { paragraph in
            if case .text(let run)? = paragraph.content.first { seen.append(run.text) }
            paragraph.alignment = .center
        }
        #expect(seen == ["one", "two", "cell", "around ", "box", "new box"])
        #expect(document.sections[0].header == [.paragraph("top")])
        var reopened = try WordDocument(data: document.data())
        var alignments: [WordAlignment?] = []
        reopened.updateParagraphs { alignments.append($0.alignment) }
        #expect(alignments == Array(repeating: .center, count: 6))

        document.updateParagraphs(includesHeadersAndFooters: true) { $0.content = [.text(WordRun("x"))] }
        #expect(document.sections[0].header == [.paragraph("x")] && document.plainText() == "x\nx\nx\nx")
    }

    @Test func aFailedUpdateStopsWithTheError() {
        struct Stop: Error {}
        var document = Self.twoSections
        #expect(throws: Stop.self) { try document.updateParagraphs { _ in throw Stop() } }
        #expect(document == Self.twoSections)
    }

    // MARK: - Colours

    private static func colored(_ color: OfficeColor) -> [WordDocument] {
        let border = WordBorders.all(WordBorder(color: color))
        let cell = WordTableCell(blocks: [.paragraph("x")], backgroundColor: color)
        let format = WordRunFormat(color: color, highlightColor: color, underlineStyle: .double, underlineColor: color)
        let run = WordInline.text(WordRun("x", format: format))
        let inserted = WordInline.revision(WordInlineRevision(type: .insertion, content: [run]))
        let shape = WordInline.shape(WordShape(width: 90, height: 40, fillColor: color, strokeColor: color, textBlocks: []))
        let text = WordBlock.paragraph(WordParagraph(content: [run]))
        return [
            WordDocument(blocks: [text]),
            WordDocument(blocks: [.paragraph(WordParagraph(content: [inserted]))]),
            WordDocument(blocks: [.paragraph(WordParagraph(content: [], shadingColor: color, borders: border))]),
            WordDocument(blocks: [.table(WordTable(rows: [WordTableRow(cells: [cell])], borders: border))]),
            WordDocument(blocks: [.paragraph(WordParagraph(content: [shape]))]),
            WordDocument(blocks: [.paragraph("x")], footer: [text]),
            WordDocument(blocks: [.paragraph("x")], comments: [WordComment(id: 1, author: "A", blocks: [text])]),
            WordDocument(blocks: [.paragraph("x")], pageBorders: border)
        ]
    }

    @Test func colorsWorkWithAndWithoutTheHash() throws {
        for (plain, hashed) in zip(Self.colored("C0504D"), Self.colored("#c0504d")) {
            #expect(!hashed.validate().issues.contains { $0.code == "DOCX_INVALID_COLOR" })
            let reopened = try WordDocument(data: hashed.data())
            #expect(try reopened.sections == WordDocument(data: plain.data()).sections)
            #expect(try String(decoding: JSONEncoder().encode(reopened), as: UTF8.self).contains("C0504D"))
        }
    }

    @Test(arguments: ["red", "#FFF", "FF0000FF", "auto", "", "##FF000", "ＦＦ００００"])
    func otherColorsAreErrors(color: String) throws {
        for document in Self.colored(.hex(color)) {
            #expect(document.validate().issues.filter { $0.code == "DOCX_INVALID_COLOR" && $0.severity == .error }.count == 1)
            do {
                _ = try document.data()
                Issue.record("A file cannot hold \(color)")
            } catch OfficeError.invalidContent(let report) {
                #expect(report.issues.map(\.code) == ["DOCX_INVALID_COLOR"])
            }
        }
    }

    // MARK: - Comments, tracked changes and JSON

    @Test func datesOfCommentsAndChangesSurviveAsWritten() throws {
        let body = """
        <w:p><w:ins w:id="1" w:author="A" w:date="2026-03-04T05:06:07+09:00"><w:r><w:t>new</w:t></w:r></w:ins></w:p>
        """
        var document = try WordDocument(data: WordFixtures.package(document: WordFixtures.wrap(body)))
        #expect(document.revisions.first?.date == testDate("2026-03-03T20:06:07Z"))
        document.append(.paragraph("more"))
        document.comments = [WordComment(id: 4, author: "B", initials: "BB", date: testDate("2026-01-02T03:04:05Z"), text: "c")]
        let reopened = try WordDocument(data: document.data())
        #expect(reopened == document && reopened.comments[0].date == testDate("2026-01-02T03:04:05Z"))
        let json = try String(decoding: JSONEncoder().encode(reopened), as: UTF8.self)
        #expect(json.contains(#""date":"2026-03-04T05:06:07+09:00""#) && json.contains(#""date":"2026-01-02T03:04:05Z""#))
        #expect(try JSONDecoder().decode(WordDocument.self, from: Data(json.utf8)) == document)
        let broken = Data(json.replacingOccurrences(of: "2026-01-02T03:04:05Z", with: "yesterday").utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(WordDocument.self, from: broken) }
    }

    @Test func jsonKeysAreTheNamesOfTheProperties() throws {
        let format = WordRunFormat(isBold: true, isItalic: true, isUnderlined: true, isStrikethrough: true, isAllCaps: true)
        let run = WordRun("x", format: format, hyperlink: "https://example.com")
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(run)) as? [String: Any])
        #expect(Set(object.keys) == ["text", "format", "hyperlink"])
        let flags = try #require(object["format"] as? [String: Any])
        #expect(Set(flags.keys) == ["isBold", "isItalic", "isUnderlined", "isStrikethrough", "isAllCaps"])
        let border = try JSONSerialization.jsonObject(with: JSONEncoder().encode(WordBorder(color: "FF0000"))) as? [String: Any]
        #expect(border.map { Set($0.keys) } == ["style", "width", "color", "space"])
    }

    // MARK: - Pages and files

    @Test func pagesTextAndFiles() throws {
        var document = Self.twoSections
        document.footnotes = [WordNote(id: 1, text: "note")]
        let pages = try document.pages()
        #expect(try pages.count == 2 && document.pageCount() == 2 && document.page(at: 1) == pages.page(at: 1))
        #expect(throws: OfficeError.pageOutOfRange(2)) { try document.page(at: 2) }
        #expect(document.plainText() == "one\ntwo")
        #expect(document.plainText(options: .everything) == "top\none\ntwo\n[1] note")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try document.exportPages(.svg, to: folder).count == 2)
    }

    @Test func templatesRefuseMacrosUnlessAllowed() throws {
        var document = Self.twoSections
        document.variant = .docm
        let data = try document.data()
        do {
            _ = try WordDocument(data: data)
            Issue.record("Macros need consent")
        } catch OfficeError.macrosNotAllowed {
            #expect(try WordDocument(data: data, allowMacros: true).variant == .docm)
        }
    }
}
