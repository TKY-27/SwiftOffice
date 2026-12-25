import Foundation
import SwiftOffice
import Testing
@testable import SwiftOfficeCore

/// "が" is one code point, or "か" with a mark behind it, as in the names of files on a Mac. Swift calls the two equal, but
/// changing one into the other is an edit like any other.
@Suite("Edits that only change how characters are encoded")
struct TextEncodingTests {
    static let split = "e\u{301} \u{304B}\u{3099}"
    static let joined = "\u{E9} \u{304C}"

    private static func expect(_ found: String?, _ expected: String, _ what: String) {
        #expect(found.map { Array($0.unicodeScalars) } == Array(expected.unicodeScalars), "\(what)")
    }

    private static func text(_ blocks: [WordBlock]?) -> String? {
        guard case .paragraph(let paragraph)? = blocks?.first else { return nil }
        return paragraph.plainText
    }

    private static let texts: [(name: String, path: WritableKeyPath<WordDocument, String?> & Sendable)] = [
        ("title", \.properties.title), ("author", \.properties.author), ("subject", \.properties.subject),
        ("description", \.properties.description), ("company", \.properties.company)
    ]

    @Test("Word: text, properties, comments, fields and descriptions")
    func word() throws {
        var document = WordDocument(blocks: [
            .paragraph(Self.split), .paragraph(Self.split),
            .table(WordTable([[Self.split]])),
            .paragraph(WordParagraph(content: [
                .field(WordField(kind: .custom("QUOTE"), cachedResult: Self.split)), .ruby(WordRuby(base: Self.split, phonetic: "x")),
                .shape(WordShape(width: 50, height: 50, textBlocks: [.paragraph(Self.split)], altText: Self.split))
            ]))
        ])
        document.sections[0].header = [.paragraph(Self.split)]
        for (_, path) in Self.texts { document[keyPath: path] = Self.split }
        document.properties.keywords = [Self.split]
        document.properties.customProperties = ["Key": .string(Self.split)]
        document.comments = [WordComment(id: 1, author: Self.split, text: Self.split)]
        let source = try WordDocument(data: document.data())

        var replaced = source
        #expect(replaced.replaceText(Self.split, with: Self.joined) > 0)
        let result = try WordDocument(data: replaced.data())
        for index in 0...1 { Self.expect(result.paragraphs[index].plainText, Self.joined, "replaced paragraph \(index)") }

        var edited = source
        edited.sections[0].blocks[0] = .paragraph(Self.joined)
        edited.sections[0].header = [.paragraph(Self.joined)]
        for (_, path) in Self.texts { edited[keyPath: path] = Self.joined }
        edited.properties.keywords = [Self.joined]
        edited.properties.customProperties = ["Key": .string(Self.joined)]
        edited.comments[0].author = Self.joined
        edited.comments[0].blocks = [.paragraph(Self.joined)]
        if case .paragraph(var paragraph) = edited.sections[0].blocks[3] {
            for index in paragraph.content.indices {
                switch paragraph.content[index] {
                case .field(var field): field.cachedResult = Self.joined; paragraph.content[index] = .field(field)
                case .ruby(var ruby): ruby.base = Self.joined; paragraph.content[index] = .ruby(ruby)
                case .shape(var shape):
                    (shape.altText, shape.textBlocks) = (Self.joined, [.paragraph(Self.joined)])
                    paragraph.content[index] = .shape(shape)
                default: break
                }
            }
            edited.sections[0].blocks[3] = .paragraph(paragraph)
        }
        let saved = try WordDocument(data: edited.data())
        Self.expect(saved.paragraphs[0].plainText, Self.joined, "paragraph")
        Self.expect(saved.paragraphs[1].plainText, Self.split, "untouched paragraph")
        Self.expect(Self.text(saved.sections[0].header), Self.joined, "header")
        for (name, path) in Self.texts { Self.expect(saved[keyPath: path], Self.joined, name) }
        Self.expect(saved.properties.keywords.first, Self.joined, "keyword")
        #expect(saved.properties.customProperties["Key"] == .string(Self.joined))
        Self.expect(saved.comments.first?.author, Self.joined, "comment author")
        Self.expect(saved.comments.first?.plainText, Self.joined, "comment")
        guard case .paragraph(let paragraph) = saved.sections[0].blocks[3] else { Issue.record("no paragraph"); return }
        for inline in paragraph.content {
            switch inline {
            case .field(let field): Self.expect(field.cachedResult, Self.joined, "field")
            case .ruby(let ruby): Self.expect(ruby.base, Self.joined, "ruby")
            case .shape(let shape):
                Self.expect(shape.altText, Self.joined, "alternative text")
                Self.expect(Self.text(shape.textBlocks), Self.joined, "text box")
            default: break
            }
        }
    }

    @Test("Excel: cells, formulas, notes, links, names and tables")
    func excel() throws {
        var sheet = Worksheet(name: Self.split, rows: [[Cell(.text(Self.split)), Cell(.text(Self.joined))], [Cell(.text(Self.joined))]])
        sheet["C1"] = Cell(formula: "LEN(\"\(Self.split)\")")
        sheet["C2"] = Cell(formula: "LEN(\"\(Self.joined)\")")
        sheet["D1"] = Cell("x", hyperlink: "https://example.com/#\(Self.split)")
        sheet.comments[try CellAddress("A1")] = CellComment(author: Self.split, text: Self.split)
        sheet.tables = [SpreadsheetTable(name: "Data", sheetName: Self.split, range: try CellRange("F1:F2"), columnNames: [Self.split])]
        var book = Workbook(sheets: [sheet])
        book.recalculate()
        #expect(book.sheets[0]["C1"]?.value == .number(5) && book.sheets[0]["C2"]?.value == .number(3))

        let source = try Workbook(data: book.data())
        Self.expect(source.sheets[0]["A1"]?.value.stringValue, Self.split, "new cell")
        Self.expect(source.sheets[0]["B1"]?.value.stringValue, Self.joined, "new cell beside it")

        var edited = source
        edited.sheets[0].name = Self.joined
        edited.sheets[0]["A1"]?.value = .text(Self.joined)
        edited.sheets[0]["A2"]?.value = .text(Self.split)
        edited.sheets[0]["C1"]?.formula = "LEN(\"\(Self.joined)\")"
        edited.sheets[0]["D1"]?.hyperlink = "https://example.com/#\(Self.joined)"
        edited.sheets[0].comments[try CellAddress("A1")] = CellComment(author: Self.joined, text: Self.joined)
        edited.sheets[0].tables[0].columnNames = [Self.joined]
        let saved = try Workbook(data: edited.data()).sheets[0]
        Self.expect(saved.name, Self.joined, "sheet name")
        Self.expect(saved["A1"]?.value.stringValue, Self.joined, "cell")
        Self.expect(saved["A2"]?.value.stringValue, Self.split, "cell back")
        Self.expect(saved["C1"]?.formula, "LEN(\"\(Self.joined)\")", "formula")
        Self.expect(saved["D1"]?.hyperlink, "https://example.com/#\(Self.joined)", "link")
        Self.expect(saved.comments[try CellAddress("A1")]?.text, Self.joined, "note")
        Self.expect(saved.tables[0].columnNames.first, Self.joined, "column")
        Self.expect(saved["F1"]?.value.stringValue, Self.joined, "header of the column")

        var replaced = source
        _ = replaced.replaceText(Self.split, with: Self.joined)
        Self.expect(try Workbook(data: replaced.data()).sheets[0]["A1"]?.value.stringValue, Self.joined, "replaced cell")
    }

    @Test("PowerPoint: titles, shapes, tables, charts, notes, comments and sections")
    func powerPoint() throws {
        let frame = OfficeFrame.inches(x: 1, y: 1, width: 3, height: 1)
        func deck(_ text: String) -> Presentation {
            let slide = Slide(id: "one", title: text, elements: [
                .textBox(TextBox(TextBody(text), frame: frame, name: text, altText: text)),
                .table(SlideTableElement(
                    SlideTable(columnWidths: [.pt(90)], rows: [SlideTableRow(cells: [SlideTableCell(text)])]), frame: frame
                )),
                .chart(ChartElement(OfficeChart(
                    .columnClustered, title: text, categories: [text], series: [ChartSeries(name: text, values: [1])]
                ), frame: frame))
            ], notes: SpeakerNotes(text), comments: [SlideComment(author: text, text: text)])
            var result = Presentation(slides: [slide])
            result.sections = [Presentation.Section(name: text, slideIDs: ["one"])]
            result.properties.title = text
            return result
        }
        let source = try Presentation(data: deck(Self.split).data())
        var edited = source
        let wanted = deck(Self.joined).slides[0]
        edited.slides[0].title = Self.joined
        edited.slides[0].notes = wanted.notes
        edited.slides[0].comments[0].text = Self.joined
        edited.slides[0].comments[0].author = Self.joined
        edited.sections[0].name = Self.joined
        edited.properties.title = Self.joined
        for index in edited.slides[0].elements.indices {
            switch (edited.slides[0].elements[index], wanted.elements[index]) {
            case (.textBox(var old), .textBox(let new)):
                (old.text, old.name, old.altText) = (new.text, new.name, new.altText)
                edited.slides[0].elements[index] = .textBox(old)
            case (.table(var old), .table(let new)):
                old.table.rows[0].cells[0].text = new.table.rows[0].cells[0].text
                edited.slides[0].elements[index] = .table(old)
            case (.chart(var old), .chart(let new)):
                (old.chart.title, old.chart.categories) = (new.chart.title, new.chart.categories)
                old.chart.series[0].name = new.chart.series[0].name
                edited.slides[0].elements[index] = .chart(old)
            default: Issue.record("other elements")
            }
        }
        let saved = try Presentation(data: edited.data())
        let slide = saved.slides[0]
        Self.expect(slide.title, Self.joined, "title")
        Self.expect(slide.notes?.body.plainText, Self.joined, "notes")
        Self.expect(slide.comments.first?.text, Self.joined, "comment")
        Self.expect(slide.comments.first?.author, Self.joined, "comment author")
        Self.expect(saved.sections.first?.name, Self.joined, "section")
        Self.expect(saved.properties.title, Self.joined, "document title")
        for element in slide.elements {
            switch element {
            case .textBox(let box):
                Self.expect(box.text.plainText, Self.joined, "text box")
                Self.expect(box.name, Self.joined, "name")
                Self.expect(box.altText, Self.joined, "alternative text")
            case .table(let table): Self.expect(table.table.rows[0].cells[0].text.plainText, Self.joined, "table")
            case .chart(let chart):
                Self.expect(chart.chart.title, Self.joined, "chart title")
                Self.expect(chart.chart.categories.first, Self.joined, "chart category")
                Self.expect(chart.chart.series.first?.name, Self.joined, "chart series")
            default: break
            }
        }

        var replaced = source
        #expect(replaced.replaceText(Self.split, with: Self.joined) > 0)
        Self.expect(try Presentation(data: replaced.data()).slides[0].title, Self.joined, "replaced title")
    }

    /// `==` of these types names every field that belongs to the content. When this fails, add the new field there unless it
    /// only remembers the source, then change the number.
    @Test("Types with their own == have the fields that it compares")
    func comparedFields() {
        let box = TextBox("a", frame: .zero), frame = OfficeFrame.zero
        let line = Connector(from: OfficePoint(x: .zero, y: .zero), to: OfficePoint(x: .zero, y: .zero))
        for (value, count) in [
            (WordRun("a") as Any, 6), (WordRuby(base: "a", phonetic: "b"), 4), (WordField(kind: .page), 4),
            (WordComment(id: 1, author: "a", text: "b"), 7), (WordInlineRevision(type: .insertion, content: []), 5),
            (WordContentControlInfo(), 5), (box, 11), (AutoShape(.rectangle, frame: frame), 18), (line, 10),
            (ShapeGroup(frame: frame, elements: []), 11), (ChartSeries(name: "a", values: []), 10),
            (OfficeChart(.pie, categories: [], series: []), 21), (DocumentProperties(), 18), (CellComment(text: "a"), 2)
        ] {
            #expect(Mirror(reflecting: value).children.count == count, "\(type(of: value))")
        }
    }
}
