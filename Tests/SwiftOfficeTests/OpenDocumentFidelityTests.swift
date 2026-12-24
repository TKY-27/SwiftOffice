import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX
import Testing
@testable import SwiftOffice

/// Places, numbers and references that have to survive the way to OpenDocument and back.
struct OpenDocumentFidelityTests {
    private func reopened(_ document: OfficeDocument, _ format: OfficeSaveFormat) throws -> OfficeDocument {
        try OfficeDocument(data: document.convertData(to: format))
    }

    private func word(_ document: WordDocument) throws -> WordDocument {
        guard case .word(let result) = try reopened(.word(document), .odt) else { throw OfficeError.invalidArgument("Not a text") }
        return result
    }

    private func slide(_ elements: [PageElement]) throws -> [PageElement] {
        let deck = Presentation(slides: [Slide(layout: .blank, elements: elements)])
        guard case .presentation(let result) = try reopened(.presentation(deck), .odp) else {
            throw OfficeError.invalidArgument("Not a presentation")
        }
        return result.slides[0].elements
    }

    private func content(_ document: OfficeDocument, _ format: OfficeSaveFormat) throws -> String {
        let archive = try ZIPArchive(data: document.convertData(to: format))
        let entry = try #require(archive.entries.first { $0.path == "content.xml" })
        return String(decoding: entry.data, as: UTF8.self)
    }

    private func isClose(_ frame: OfficeFrame?, _ x: Double, _ y: Double, _ width: Double, _ height: Double) -> Bool {
        guard let frame else { return false }
        let pairs = [(frame.x.points, x), (frame.y.points, y), (frame.width.points, width), (frame.height.points, height)]
        return pairs.allSatisfy { abs($0.0 - $0.1) < 0.1 }
    }

    // MARK: Text

    @Test func copiedFootnotesStayWithTheirText() throws {
        func document(_ name: String) throws -> WordDocument {
            let paragraph = WordParagraph(content: [.text(WordRun(name)), .footnoteReference(1)])
            let note = WordNote(id: 1, text: "Note of \(name)")
            return try WordDocument(data: WordDocument(blocks: [.paragraph(paragraph)], footnotes: [note]).data())
        }
        var first = try document("One")
        let second = try document("Two")
        first.sections[0].blocks += second.blocks
        first.footnotes += second.footnotes
        let result = try word(first)
        #expect(result.footnotes.map(\.plainText) == ["Note of One", "Note of Two"])
        let references = result.blocks.compactMap { block -> Int? in
            guard case .paragraph(let paragraph) = block else { return nil }
            for case .footnoteReference(let reference) in paragraph.content { return reference.id }
            return nil
        }
        #expect(references == result.footnotes.map(\.id))
    }

    @Test func listsKeepTheirNumbers() throws {
        func item(_ text: String, level: Int = 0, start: Int? = nil) -> WordBlock {
            let list = WordListItem(kind: .numbered, level: level, restartsNumbering: start != nil, startAt: start)
            return .paragraph(WordParagraph(content: [.text(WordRun(text))], list: list))
        }
        let blocks: [WordBlock] = [
            item("a", start: 4), item("b"), item("b1", level: 1), item("b2", level: 1), item("c"),
            .paragraph("between"),
            item("d", start: 12), item("e"), item("f", start: 1)
        ]
        let document = WordDocument(blocks: blocks)
        let options = PlainTextOptions(includesListMarkers: true)
        let text = document.plainText(options: options)
        #expect(text.contains("5. b\n") && text.contains("12. d\n13. e\n1. f"))
        #expect(try word(document).plainText(options: options) == text)
    }

    @Test func numbersOfOtherApplicationsAreRead() throws {
        // The second list goes on, the third is new and stands right behind it, and the style of the fourth starts at 3.
        let lists = """
        <text:list xml:id="l1" text:style-name="L"><text:list-item><text:p>a</text:p></text:list-item>\
        <text:list-item><text:p>b</text:p></text:list-item></text:list><text:p>x</text:p>\
        <text:list text:continue-list="l1" text:style-name="L"><text:list-item><text:p>c</text:p></text:list-item></text:list>\
        <text:list text:style-name="L"><text:list-item><text:p>d</text:p></text:list-item></text:list>\
        <text:list text:style-name="M"><text:list-item><text:p>e</text:p></text:list-item></text:list>
        """
        let styles = """
        <text:list-style style:name="L"><text:list-level-style-number text:level="1" style:num-format="1"/></text:list-style>\
        <text:list-style style:name="M"><text:list-level-style-number text:level="1" style:num-format="1" \
        text:start-value="3"/></text:list-style>
        """
        let xml = """
        <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" \
        xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" \
        xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" office:version="1.3">\
        <office:automatic-styles>\(styles)</office:automatic-styles>\
        <office:body><office:text>\(lists)</office:text></office:body></office:document-content>
        """
        let mimeType = "application/vnd.oasis.opendocument.text"
        let data = try ODFZIPPacker.pack(mimeType: mimeType, parts: [
            ODFArchivePart(path: "content.xml", data: Data(xml.utf8), compress: true)
        ])
        guard case .word(let document) = try OfficeDocument(data: data) else {
            Issue.record("Not a text")
            return
        }
        let text = document.plainText(options: PlainTextOptions(includesListMarkers: true))
        #expect(text == "1. a\n2. b\nx\n3. c\n1. d\n3. e")
    }

    @Test func paperAndMarginsAreRead() throws {
        let page = WordPageSetup(width: 595, height: 842, margins: WordMargins(top: 50, left: 60, bottom: 70, right: 80))
        let result = try word(WordDocument(sections: [WordSection(blocks: [.paragraph("Text")], pageSetup: page)]))
        let read = result.sections[0].pageSetup
        #expect(abs(read.width - 595) < 0.1 && abs(read.height - 842) < 0.1)
        #expect(read.margins.top == 50 && read.margins.left == 60 && read.margins.bottom == 70 && read.margins.right == 80)
    }

    /// The heights are those that LibreOffice 26.8 gives a header of so many lines, with 0.8 cm below it.
    @Test("Headers take their room from the page", arguments: [
        (1, "fo:min-height=\"0cm\"", 36.5), (1, "fo:min-height=\"1cm\"", 36.5), (1, "fo:min-height=\"2cm\"", 56.7),
        (3, "fo:min-height=\"1cm\"", 64.1), (3, "svg:height=\"2cm\"", 56.7), (0, "fo:min-height=\"2cm\"", 0),
        (1, "style:dynamic-spacing=\"true\" fo:min-height=\"1cm\"", 28.3), (1, "style:dynamic-spacing=\"true\" fo:min-height=\"2cm\"", 56.7)
    ])
    func headerRoom(lines: Int, height: String, expected: Double) throws {
        let header = lines == 0 ? "" : "<style:header>" + String(repeating: "<text:p>Line</text:p>", count: lines) + "</style:header>"
        let styles = """
        <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" \
        xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" \
        xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0" \
        xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0">\
        <office:automatic-styles><style:page-layout style:name="A"><style:page-layout-properties fo:page-width="28cm" \
        fo:page-height="21cm" fo:margin="1in"/><style:header-style><style:header-footer-properties \(height) \
        fo:margin-bottom="0.8cm"/></style:header-style></style:page-layout></office:automatic-styles>\
        <office:master-styles><style:master-page style:name="M" style:page-layout-name="A">\(header)</style:master-page>\
        </office:master-styles></office:document-styles>
        """
        let layouts = ODFPageLayouts(try XMLTreeParser.parseODF(Data(styles.utf8), partName: "styles.xml", limits: .standard).root)
        let page = try #require(layouts.page(of: nil))
        #expect(page == layouts.page(of: "M") && page == layouts.page(of: "Unknown"))
        #expect(abs(page.width - 793.7) < 0.1 && abs(page.height - 595.3) < 0.1)
        #expect(abs(page.margins.top - 72 - expected) < 0.2 && page.margins.bottom == 72)
        #expect(page.margins.header == (lines == 0 ? 36 : 72))
    }

    // MARK: Slides

    @Test func slidesKeepTheirSize() throws {
        let box = TextBox("Internal use only", frame: .pt(x: 40, y: 490, width: 300, height: 40))
        let deck = Presentation(slideSize: .standard4x3, slides: [Slide(layout: .blank, elements: [.textBox(box)])])
        guard case .presentation(let result) = try reopened(.presentation(deck), .odp) else {
            Issue.record("Not a presentation")
            return
        }
        #expect(abs((result.slideSize.width - deck.slideSize.width).points) < 0.1)
        #expect(abs((result.slideSize.height - deck.slideSize.height).points) < 0.1)
    }

    @Test func groupedShapesKeepTheirPlace() throws {
        let inner = OfficeFrame.pt(x: 0, y: 0, width: 100, height: 100)
        let group = ShapeGroup(frame: .pt(x: 360, y: 288, width: 200, height: 100), childCoordinateFrame: inner, elements: [
            .textBox(TextBox("A", frame: .pt(x: 0, y: 0, width: 50, height: 50))),
            .textBox(TextBox("B", frame: .pt(x: 50, y: 50, width: 50, height: 50)))
        ])
        guard case .group(let result)? = try slide([.group(group)]).first else {
            Issue.record("No group")
            return
        }
        #expect(isClose(result.elements[0].frame, 360, 288, 100, 50))
        #expect(isClose(result.elements[1].frame, 460, 338, 100, 50))
    }

    @Test func turnedAndFlippedGroupsKeepTheirPlace() throws {
        let group = ShapeGroup(frame: .pt(x: 100, y: 100, width: 200, height: 100), elements: [
            .shape(AutoShape(frame: .pt(x: 100, y: 100, width: 40, height: 20), rotation: 10))
        ], rotation: 90, isFlippedHorizontally: true)
        guard case .group(let result)? = try slide([.group(group)]).first, case .shape(let shape)? = result.elements.first else {
            Issue.record("No group")
            return
        }
        // Mirrored to the right edge, then turned around the middle of the group, which puts it at the bottom right.
        #expect(isClose(shape.frame, 220, 220, 40, 20))
        #expect(abs(shape.rotation - 80) < 0.01)
    }

    @Test func turnedObjectsAndLinesKeepTheirPlace() throws {
        let frame = OfficeFrame.pt(x: 200, y: 100, width: 160, height: 40)
        let line = Connector(from: .pt(x: 60, y: 300), to: .pt(x: 200, y: 200), stroke: OfficeStrokeStyle())
        let result = try slide([
            .shape(AutoShape(frame: frame, rotation: 30)),
            .textBox(TextBox(TextBody("Text"), frame: frame, rotation: -45)),
            .textBox(TextBox("Outside", frame: .pt(x: -50, y: 10, width: 80, height: 20))),
            .connector(line)
        ])
        guard result.count == 4, case .shape(let shape) = result[0], case .textBox(let text) = result[1],
              case .connector(let back) = result[3] else {
            Issue.record("Other elements: \(result)")
            return
        }
        #expect(isClose(shape.frame, 200, 100, 160, 40) && abs(shape.rotation - 30) < 0.01)
        #expect(isClose(text.frame, 200, 100, 160, 40) && abs(text.rotation + 45) < 0.01)
        #expect(isClose(result[2].frame, -50, 10, 80, 20))
        #expect(isClose(back.frame, 60, 200, 140, 100))
        #expect(back.isFlippedVertically && !back.isFlippedHorizontally)
    }

    @Test func mergedTableCellsStayMerged() throws {
        let table = SlideTable(columnWidths: [.pt(100), .pt(100), .pt(100)], rows: [
            SlideTableRow(cells: [SlideTableCell("Merged", columnSpan: 2, rowSpan: 2), SlideTableCell("c1")]),
            SlideTableRow(cells: [SlideTableCell("c2")]),
            SlideTableRow(cells: [SlideTableCell("a3"), SlideTableCell("b3"), SlideTableCell("c3")])
        ])
        let element = SlideTableElement(table, frame: .pt(x: 0, y: 0, width: 300, height: 90))
        guard case .table(let result)? = try slide([.table(element)]).first else {
            Issue.record("No table")
            return
        }
        #expect(result.table.rows.map { $0.cells.map(\.text.plainText) } == [["Merged", "c1"], ["c2"], ["a3", "b3", "c3"]])
        #expect(result.table.rows[0].cells[0].columnSpan == 2)
        #expect(result.table.rows[0].cells[0].rowSpan == 2)
    }

    @Test func shapesKeepTheirColors() throws {
        let shape = AutoShape(frame: .pt(x: 0, y: 0, width: 90, height: 90), fill: .hex("DC2626"),
                              stroke: OfficeStrokeStyle(width: .pt(2), color: .hex("111827")))
        let xml = try content(.presentation(Presentation(slides: [Slide(layout: .blank, elements: [.shape(shape)])])), .odp)
        #expect(xml.contains("draw:fill-color=\"#DC2626\""))
        #expect(xml.contains("svg:stroke-color=\"#111827\""))
        #expect(xml.contains("svg:stroke-width=\"2pt\""))
    }

    // MARK: Sheets

    @Test func calculationSettingsSurvive() throws {
        var book = Workbook()
        book.sheets[0]["A1"] = 1.5
        book.iteration = IterativeCalculationOptions(maxIterations: 50, maxChange: 0.01)
        book.precisionAsShown = true
        for format in [OfficeSaveFormat.ods, .xlsx] {
            guard case .spreadsheet(let result) = try reopened(.spreadsheet(book), format) else {
                Issue.record("Not a workbook")
                return
            }
            #expect(result.iteration == book.iteration)
            #expect(result.precisionAsShown)
        }
    }
}
