import Foundation
@testable import SwiftOffice
import SwiftOfficeCore
import Testing

@Suite("Comparing and checking documents")
struct CompareAndCheckTests {
    private static let chart = OfficeChart(
        .columnClustered, title: "Sales", categories: ["North", "South"],
        series: [ChartSeries(name: "2025", values: [1, 2]), ChartSeries(name: "2026", values: [3, 4])]
    )

    private static func changed(_ change: (inout OfficeChart) -> Void) -> OfficeChart {
        var chart = chart
        change(&chart)
        return chart
    }

    private static let otherCharts = [
        changed { $0.title = "Costs" }, changed { $0.categories[1] = "East" }, changed { $0.series[1].name = "2027" },
        changed { $0.series[0].values[1] = 5 }, changed { $0.series[0].xValues = [1, 2] }, changed { $0.series[0].bubbleSizes = [1, 2] },
        changed { $0.valueAxisTitle = "EUR" }, changed { $0.series[0].blankPoints = [1] }
    ]

    private static func paths(_ old: OfficeDocument, _ new: OfficeDocument) -> [String] { old.diff(against: new).entries.map(\.path) }

    @Test func identicalDisplayDoesNotHideCellTypeChangesOrTabOrder() {
        let values = Worksheet(name: "Data", rows: [[1, true]])
        let labels = Worksheet(name: "Data", rows: [["1", "TRUE"]])
        let extra = Worksheet(name: "Totals")
        let original = OfficeDocument(Workbook(sheets: [values, extra]))
        let changed = OfficeDocument(Workbook(sheets: [labels, extra]))
        let entries = original.diff(against: changed).entries
        #expect(entries.map(\.path) == ["Data!A1", "Data!B1"])
        #expect(entries.allSatisfy { $0.kind == .modified && $0.before != $0.after })
        let reordered = OfficeDocument(Workbook(sheets: [extra, values]))
        #expect(Self.paths(original, reordered) == ["sheet.order"])
        #expect(Self.paths(original, original).isEmpty)
    }

    @Test func differencesOfNotesPicturesAndChartsInSheets() throws {
        let cell = try CellAddress("B2")
        func book(note: CellComment? = nil, picture: Data? = nil, chart: OfficeChart? = nil) throws -> OfficeDocument {
            var sheet = Worksheet(name: "S", rows: [["x"]])
            sheet.comments[cell] = note
            if let picture { sheet.addPicture(ImageAsset(data: picture, formatHint: .png), at: cell, size: .pt(width: 9, height: 9)) }
            if let chart { sheet.addChart(chart, at: cell, size: .pt(width: 200, height: 100)) }
            return OfficeDocument(Workbook(sheets: [sheet]))
        }
        let note = CellComment(author: "A", text: "old")
        let old = try book(note: note, picture: Fixture.png, chart: Self.chart)
        #expect(Self.paths(old, old).isEmpty)
        let edited = CellComment(author: "A", text: "new")
        #expect(Self.paths(old, try book(note: edited, picture: Fixture.png, chart: Self.chart)) == ["S!B2.note"])
        #expect(Self.paths(old, try book(picture: Fixture.png, chart: Self.chart)) == ["S!B2.note"])
        #expect(Self.paths(old, try book(note: note, picture: Fixture.png + [0], chart: Self.chart)) == ["S!drawing[1]"])
        #expect(Self.paths(old, try book(note: note, picture: Fixture.png)) == ["S!drawing[2]"])
        for chart in Self.otherCharts {
            #expect(Self.paths(old, try book(note: note, picture: Fixture.png, chart: chart)) == ["S!drawing[2]"], "\(chart)")
        }
    }

    @Test func differencesOfChartsOnSlidesAndPages() {
        func deck(_ chart: OfficeChart) -> OfficeDocument {
            OfficeDocument(Presentation(slides: [Slide(title: "T", elements: [
                .chart(ChartElement(chart, frame: .pt(x: 10, y: 90, width: 300, height: 200)))
            ])]))
        }
        func letter(_ chart: OfficeChart) -> OfficeDocument {
            let inline = WordInline.chart(WordChart(chart, width: 200, height: 100))
            return OfficeDocument(WordDocument(blocks: [.paragraph(WordParagraph(content: [inline]))]))
        }
        for chart in Self.otherCharts {
            #expect(Self.paths(deck(Self.chart), deck(chart)).count == 1, "\(chart)")
            #expect(Self.paths(letter(Self.chart), letter(chart)) == ["block[1]"], "\(chart)")
        }
    }

    @Test func searchCountsALabelOfAChartOnce() {
        let element = PageElement.chart(ChartElement(Self.chart, frame: .pt(x: 10, y: 90, width: 300, height: 200)))
        var deck = OfficeDocument(Presentation(slides: [Slide(title: "T", elements: [element])]))
        for text in ["North", "2026", "Sales"] {
            #expect(deck.search(text).count == 1)
            #expect(deck.replaceText(text, with: "x") == 1)
        }
        #expect(deck.plainText().contains("South: 2") && deck.plainText().contains("South: 4"))
    }

    // MARK: Modern comments

    /// A slide with a comment of PowerPoint 2021 and an answer to it.
    private static func threadedDeck() throws -> Data {
        var package = try OPCPackage(data: Presentation(slides: [Slide(title: "T")]).data())
        let office = "http://schemas.microsoft.com/office", slide = "/ppt/slides/slide1.xml"
        func text(_ runs: String...) -> String {
            "<p188:txBody><a:bodyPr/><a:p>\(runs.map { "<a:r><a:t>\($0)</a:t></a:r>" }.joined())</a:p></p188:txBody>"
        }
        let xml = "<p188:cmLst xmlns:a=\"\(OPCNamespaces.drawingML)\" xmlns:p188=\"\(office)/powerpoint/2018/8/main\">"
            + "<p188:cm id=\"{1}\" authorId=\"{A}\"><p188:replyLst><p188:reply id=\"{2}\" authorId=\"{A}\">\(text("Faster {{WHO}}"))"
            + "</p188:reply></p188:replyLst>\(text("Make this ", "colorful"))</p188:cm></p188:cmLst>"
        package.setBinaryPart(
            "/ppt/comments/modernComment_1.xml", contentType: "application/vnd.ms-powerpoint.comments+xml", data: Data(xml.utf8)
        )
        package.addRelationship(
            from: slide, type: "\(office)/2018/10/relationships/comments", target: "../comments/modernComment_1.xml", preferredId: "rIdC"
        )
        return try package.serialize()
    }

    @Test func modernCommentsAreFoundReplacedAndCompared() throws {
        let old = try OfficeDocument(data: Self.threadedDeck())
        #expect(old.search("this color").map(\.place) == ["slide 1, comment 1"])
        #expect(old.search("faster").map(\.place) == ["slide 1, comment 2"])
        #expect(old.placeholders() == ["{{WHO}}"])

        var new = old
        #expect(new.replaceText("this color", with: "that color") == 1)
        #expect(new.replaceText("Faster", with: "Slower") == 1)
        let saved = try OfficeDocument(data: new.data())
        #expect(saved.search("Make that colorful").count == 1 && saved.search("Slower").count == 1)
        #expect(Self.paths(old, saved) == ["slide[1].comment[1]", "slide[1].comment[2]"])
    }

    @Test func copiesOfASlideCountTheirModernComments() throws {
        var deck = try Presentation(data: Self.threadedDeck())
        deck.append(deck.slides[0])
        var document = OfficeDocument(deck)
        #expect(document.search("Faster").count == 2)
        #expect(document.replaceText("Faster", with: "Slower") == 2)
        #expect(try OfficeDocument(data: document.data()).search("Slower").count == 2)
    }

    @Test func sanitizingReportsModernComments() throws {
        let (clean, report) = try OfficeDocument(data: Self.threadedDeck()).sanitized(options: .standard)
        #expect(report.removedComments == 2)
        #expect(clean.search("Faster").isEmpty)
    }

    // MARK: Missing relationships

    /// The document with `xml` before the last end tag of a part.
    private static func inserting(_ xml: String, in path: String, of data: Data) throws -> OPCPackage {
        var package = try OPCPackage(data: data)
        var text = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        text.insert(contentsOf: xml, at: try #require(text.range(of: "</", options: .backwards)).lowerBound)
        package.setBinaryPart(path, data: Data(text.utf8))
        return package
    }

    private static func missing(_ package: OPCPackage) throws -> [ValidationIssue] {
        let report = try OfficeDocument(data: package.serialize()).validate()
        return report.issues.filter { $0.code.hasSuffix("_MISSING_RELATIONSHIP") }
    }

    @Test func namesOfMissingRelationshipsAreWarnings() throws {
        let namespace = "xmlns:q=\"\(OPCNamespaces.relationships)\""
        let word = try WordDocument(blocks: [.paragraph("x")]).data()
        let book = try Workbook(sheets: [Worksheet(name: "S", rows: [["x"]])]).data()
        let deck = try Presentation(slides: [Slide(title: "T")]).data()
        let files = [
            (word, "/word/styles.xml", "DOCX_"), (book, "/xl/worksheets/sheet1.xml", "XLSX_"), (deck, "/ppt/slides/slide1.xml", "PPTX_")
        ]
        for (data, path, prefix) in files {
            #expect(try Self.missing(OPCPackage(data: data)).isEmpty)
            // The prefix is free, and a declaration can follow the attribute that needs it.
            let xml = "<extLst><ext uri=\"{1}\"><y q:embed='gone' \(namespace) q:link=\"\"/></ext></extLst>"
            var package = try Self.inserting(xml, in: path, of: data)
            let issues = try Self.missing(package)
            #expect(issues.map(\.code) == [prefix + "MISSING_RELATIONSHIP"] && issues.first?.severity == .warning)
            #expect(issues.first?.location == .part(path) && issues.first?.message.contains(": gone.") == true)
            package.addRelationship(from: path, type: "urn:x", target: "https://example.com", isExternal: true, preferredId: "gone")
            #expect(try Self.missing(package).isEmpty)
        }
    }

    @Test func textThatLooksLikeAReferenceIsNone() throws {
        let namespace = "xmlns:r=\"\(OPCNamespaces.relationships)\""
        let xml = "<extLst \(namespace)><!-- r:id=\"a\" --><ext uri=\"{1}\"> r:id=\"b\" </ext><ext xmlns:s=\"urn:s\" s:id=\"c\"/></extLst>"
        let deck = try Presentation(slides: [Slide(title: "T")]).data()
        #expect(try Self.missing(Self.inserting(xml, in: "/ppt/slides/slide1.xml", of: deck)).isEmpty)
    }
}
