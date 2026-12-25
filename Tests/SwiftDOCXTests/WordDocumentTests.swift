import Foundation
import Testing
@testable import SwiftDOCX

@Suite("DOCX import")
struct WordImportTests {
    let document: WordDocument

    init() throws {
        document = try WordDocument(data: WordFixtures.package())
    }

    @Test func resolvesStylesByNameNotLocalizedID() {
        let paragraphs = WordFixtures.paragraphs(document.blocks)
        #expect(paragraphs[0].style == .title)
        #expect(paragraphs[0].plainText == "Quarterly Report")
        #expect(paragraphs[1].style == .heading(1))
        #expect(paragraphs.first { $0.plainText == "Quoted" }?.style == .custom("Zitat"))
    }

    @Test func readsRunsFormattingAndSkipsNonVisibleMarkup() {
        let paragraph = WordFixtures.paragraphs(document.blocks)[2]
        var strong = WordRunFormat(isBold: true, isUnderlined: true, fontName: "Georgia", fontSize: 14,
                                   color: "FF0000", highlightColor: "FFFF00")
        strong.isItalic = false // the fixture says `<w:i w:val="0"/>`, which differs from not mentioning italic
        #expect(paragraph.content == [
            .text(WordRun("Revenue grew")),
            .text(WordRun(" strongly", format: strong)),
            .revision(WordInlineRevision(type: .deletion, content: [.text(WordRun("deleted"))])),
            .revision(WordInlineRevision(type: .insertion, content: [.text(WordRun("."))])),
            .field(.page(cachedResult: "1")),
            .tab,
            .text(WordRun("H")),
            .text(WordRun("2", format: WordRunFormat(verticalPosition: .subscript))),
            .text(WordRun("O")),
            .lineBreak,
            .text(WordRun("next"))
        ])
        #expect(paragraph.plainText == "Revenue grew strongly.1\tH2O\nnext")
        #expect(paragraph.alignment == .justified)
        #expect(paragraph.spacingBefore == 6)
        #expect(paragraph.spacingAfter == 12)
        #expect(paragraph.lineSpacing == 1.5)
        #expect(paragraph.indentLeft == 36)
        #expect(paragraph.firstLineIndent == -18)
    }

    @Test func readsExternalAndInternalLinks() {
        let paragraph = WordFixtures.paragraphs(document.blocks)[3]
        #expect(paragraph.content == [
            .text(WordRun("Example", hyperlink: "https://example.com/a?b=1")),
            .text(WordRun(" and ")),
            .text(WordRun("back", hyperlink: "#Summary"))
        ])
    }

    @Test func readsListsFromDirectAndStyleNumbering() {
        let lists = WordFixtures.paragraphs(document.blocks).compactMap(\.list)
        #expect(lists == [
            WordListItem(kind: .bullet, level: 0, numberingID: 7),
            WordListItem(kind: .numbered, level: 1, numberingID: 7),
            WordListItem(kind: .numbered, level: 0, numberingID: 9)
        ])
    }

    @Test func readsTableInsideContentControl() throws {
        let table = try #require(WordFixtures.tables(document.blocks).first)
        #expect(table.columnWidths == [144, 144, 72])
        #expect(table.hasBorders)
        #expect(table.columnCount == 3)
        #expect(table.rows.map(\.isHeader) == [true, false])
        let header = table.rows[0].cells
        #expect(header[0].columnSpan == 2)
        #expect(header[0].backgroundColor == "D9E2F3")
        #expect(header[1].verticalMerge == .restart)
        #expect(table.rows[1].cells.map { WordPlainText.blocks($0.blocks) } == ["EU", "US", ""])
        #expect(table.rows[1].cells[2].verticalMerge == .continue)
    }

    @Test func readsPageBreakImagePageSetupAndDefaultHeader() throws {
        #expect(document.blocks.contains(.pageBreak))
        let image = try #require(WordFixtures.paragraphs(document.blocks).last?.content.first)
        guard case .image(let picture) = image else { Issue.record("expected image"); return }
        #expect(picture.image.data == WordFixtures.png)
        #expect(picture.image.formatHint == .png)
        #expect(picture.width == 100 && picture.height == 50)
        #expect(picture.altText == "Logo")

        #expect(document.sections[0].pageSetup.width == 841.9 && document.sections[0].pageSetup.height == 595.3)
        #expect(document.sections[0].pageSetup.isLandscape)
        #expect(document.sections[0].pageSetup.margins == WordMargins(top: 72, left: 54, bottom: 72, right: 54, header: 35.4, footer: 35.4))
        #expect(document.sections[0].header == [.paragraph("Default header")])
        #expect(document.sections[0].footer == nil)
    }

    @Test func rejectsNonWordAndMalformedInput() throws {
        #expect(throws: OfficeError.self) { try WordDocument(data: Data("not a zip".utf8)) }

        var presentation = OPCPackage()
        presentation.setBinaryPart("/ppt/presentation.xml",
                                   contentType: OfficeFormat.presentation.mimeType + ".main+xml", data: Data("<p/>".utf8))
        presentation.addRelationship(from: "/", type: WordFixtures.rels + "officeDocument", target: "ppt/presentation.xml")
        let data = try presentation.serialize()
        #expect(throws: OfficeError.self) { try WordDocument(data: data) }

        let tight = SecurityLimits(maxXMLDepth: 4)
        #expect(throws: OfficeError.self) { try WordDocument(data: WordFixtures.package(), limits: tight) }
    }

    #if !os(WASI) // The library opens and saves no files there.
    @Test func readsFromFileURL() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("swiftdocx-\(UUID().uuidString).docx")
        defer { try? FileManager.default.removeItem(at: url) }
        try WordFixtures.package().write(to: url)
        #expect(try WordDocument(contentsOf: url).blocks == document.blocks)
    }
    #endif
}

@Suite("DOCX export and editing")
struct WordExportTests {
    static func authored() throws -> WordDocument {
        let image = WordImage(image: ImageAsset(data: WordFixtures.png), width: 20, height: 20, altText: "Dot")
        var intro = WordParagraph(content: [
            .text(WordRun("Bold", format: WordRunFormat(isBold: true, color: "1F4E79"))),
            .text(WordRun(" and ")),
            .text(WordRun("link", hyperlink: "https://swift.org")),
            .text(WordRun(" ", hyperlink: nil)),
            .text(WordRun("marked", format: WordRunFormat(highlightColor: "123456"))),
            .image(image)
        ], alignment: .center)
        intro.spacingAfter = 10
        intro.lineSpacing = 1.15
        return WordDocument(
            blocks: [
                .paragraph("Title", style: .title),
                .heading("Intro", level: 2),
                .paragraph(intro),
                .listItem("one", kind: .numbered),
                .listItem("two", kind: .numbered),
                .listItem("dot", kind: .bullet, level: 1),
                .paragraph("break"),
                .listItem("restart", kind: .numbered),
                .pageBreak,
                .table(WordTable([["A", "B"], ["1", "2"]]))
            ],
            pageSetup: .a4,
            header: [.paragraph("Head")],
            footer: [.paragraph(WordParagraph(content: [.image(image)]))]
        )
    }

    @Test func authoredDocumentRoundTripsThroughDOCX() throws {
        let original = try Self.authored()
        let reread = try WordDocument(data: original.data())

        #expect(reread.sections[0].pageSetup == original.sections[0].pageSetup)
        #expect(reread.sections[0].header == original.sections[0].header)
        #expect(WordFixtures.tables(reread.blocks).first?.rows.map { $0.cells.map { WordPlainText.blocks($0.blocks) } }
                == [["A", "B"], ["1", "2"]])
        #expect(WordFixtures.tables(reread.blocks).first?.rows.map(\.isHeader) == [true, false])
        #expect(reread.blocks.contains(.pageBreak))

        let paragraphs = WordFixtures.paragraphs(reread.blocks)
        #expect(paragraphs[0].style == .title)
        #expect(paragraphs[1].style == .heading(2))
        let intro = paragraphs[2]
        #expect(intro.alignment == .center && intro.spacingAfter == 10 && intro.lineSpacing == 1.15)
        #expect(Array(intro.content.prefix(5)) == [
            .text(WordRun("Bold", format: WordRunFormat(isBold: true, color: "1F4E79"))),
            .text(WordRun(" and ")),
            .text(WordRun("link", hyperlink: "https://swift.org")),
            .text(WordRun(" ")),
            .text(WordRun("marked", format: WordRunFormat(highlightColor: "123456")))
        ])
        guard case .image(let image)? = intro.content.last else { Issue.record("missing image"); return }
        #expect(image.image.data == WordFixtures.png && image.width == 20 && image.altText == "Dot")
        guard case .paragraph(let footer)? = reread.sections[0].footer?.first, case .image(let footerImage)? = footer.content.first else {
            Issue.record("missing footer image"); return
        }
        #expect(footerImage.image.data == WordFixtures.png)

        let lists = paragraphs.compactMap(\.list)
        #expect(lists.map(\.kind) == [.numbered, .numbered, .bullet, .numbered])
        #expect(lists.map(\.level) == [0, 0, 1, 0])
        // Two separate numbered lists use different numbering instances so the second restarts.
        #expect(lists[0].numberingID == lists[1].numberingID)
        #expect(lists[3].numberingID != lists[0].numberingID)
    }

    @Test func writesWellFormedOPCPackage() throws {
        let package = try OPCPackage(data: Self.authored().data())
        #expect(try package.officeFormat() == .word)
        let main = package.relationships(for: "/word/document.xml")
        #expect(main.contains { $0.type.hasSuffix("/hyperlink") && $0.isExternal && $0.target == "https://swift.org" })
        #expect(main.filter { $0.type.hasSuffix("/image") }.count == 1)
        #expect(package.relationships(for: "/word/footer1.xml").contains { $0.type.hasSuffix("/image") })
        // The same picture used in body and footer is stored once.
        #expect(package.parts.keys.filter { $0.hasPrefix("/word/media/") }.count == 1)
        #expect(package.defaultContentTypes["png"] == "image/png")
        for path in ["/word/document.xml", "/word/styles.xml", "/word/numbering.xml", "/word/header1.xml", "/word/footer1.xml"] {
            #expect(package.overrideContentTypes[path] != nil, "\(path)")
            #expect(try package.xmlPart(path) != nil)
        }
        let styles = String(decoding: try #require(package.partData("/word/styles.xml")), as: UTF8.self)
        #expect(styles.contains("w:val=\"heading 2\""))
        #expect(styles.contains("w:styleId=\"Hyperlink\""))
    }

    @Test func imageSizeDefaultsToPixelsAt96DPI() throws {
        let image = try WordImage(image: ImageAsset(data: WordFixtures.png))
        #expect(image.width == 0.75 && image.height == 0.75)
        #expect(throws: OfficeError.self) { try WordImage(image: ImageAsset(data: Data("nope".utf8))) }
    }

    @Test func textOnlyEditPreservesUnmodeledWordMarkup() throws {
        let source = try WordFixtures.package()
        var doc = try WordDocument(data: source)
        #expect(doc.replaceText("Revenue grew", with: "Sales rose") == 1)
        let bytes = try doc.data()
        let edited = try OPCPackage(data: bytes)
        let main = try #require(edited.partData("/word/document.xml"))
        let xml = String(decoding: main, as: UTF8.self)
        #expect(xml.contains("w:proofErr"))
        #expect(xml.contains("w:instrText"))
        #expect(xml.contains("w:titlePg"))
        #expect(try WordDocument(data: bytes).plainText().contains("Sales rose"))
    }

    @Test func unchangedImportIsReturnedByteForByte() throws {
        let source = try WordFixtures.package()
        #expect(try WordDocument(data: source).data() == source)
    }

    @Test func editingRegeneratesBodyButPreservesUnrelatedParts() throws {
        let source = try WordFixtures.package()
        var document = try WordDocument(data: source)
        #expect(document.sections[0].firstPageHeader == [.paragraph("First header")])
        #expect(document.sections[0].hasDifferentFirstPage)
        #expect(document.replaceText("Quarterly", with: "Annual") == 1)
        document.sections[0].header = [.paragraph("New header")]
        document.sections[0].firstPageHeader = nil
        document.sections[0].hasDifferentFirstPage = false
        let output = try document.data()
        let before = try OPCPackage(data: source)
        let after = try OPCPackage(data: output)

        #expect(after.partData("/customXml/item1.xml") == WordFixtures.customXML)
        #expect(after.partData("/word/styles.xml") == before.partData("/word/styles.xml"))
        #expect(after.relationships(for: "/word/document.xml").contains { $0.type.hasSuffix("/customXml") })
        // Old headers are dropped once nothing references them; the image is re-added.
        #expect(after.parts.keys.filter { $0.contains("header") }.count == 1)
        #expect(after.parts.keys.filter { $0.hasPrefix("/word/media/") }.count == 1)
        let document2 = String(decoding: try #require(after.partData("/word/document.xml")), as: UTF8.self)
        #expect(document2.contains("mc:Ignorable=\"w14\"") && document2.contains("xmlns:w14="))
        #expect(document2.contains("<w:cols w:space=\"708\""))
        #expect(!document2.contains("titlePg"))

        let reread = try WordDocument(data: output)
        #expect(WordFixtures.paragraphs(reread.blocks)[0].plainText == "Annual Report")
        #expect(reread.sections[0].header == [.paragraph("New header")])
        // Imported numbering instances (custom bullet glyph, roman numerals) are reused.
        #expect(WordFixtures.paragraphs(reread.blocks).compactMap(\.list?.numberingID) == [7, 7, 9])
        #expect(WordFixtures.paragraphs(reread.blocks).first { $0.plainText == "Quoted" }?.style == .custom("Zitat"))
        #expect(WordFixtures.paragraphs(reread.blocks)[1].style == .heading(1))
        #expect(reread.sections[0].pageSetup == document.sections[0].pageSetup)
    }

    #if !os(WASI) // The library opens and saves no files there.
    @Test func writesToFileURLAtomically() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("swiftdocx-\(UUID().uuidString).docx")
        defer { try? FileManager.default.removeItem(at: url) }
        let document = WordDocument(blocks: [.paragraph("Saved")])
        try document.write(to: url)
        #expect(try WordDocument(contentsOf: url).plainText() == "Saved")
        #expect(throws: OfficeError.self) { try document.write(to: URL(string: "https://example.com/x.docx")!) }
    }
    #endif

    @Test func codableKeepsContentButNotTheSourcePackage() throws {
        let imported = try WordDocument(data: WordFixtures.package())
        let json = try JSONEncoder().encode(imported)
        let decoded = try JSONDecoder().decode(WordDocument.self, from: json)
        #expect(decoded.sections == imported.sections)
        // Unmodeled source parts (custom XML, comments, deleted text) never leak into the encoding.
        #expect(!String(decoding: json, as: UTF8.self).contains(WordFixtures.customXML.base64EncodedString()))
        let exported = try OPCPackage(data: decoded.data())
        #expect(exported.partData("/customXml/item1.xml") == nil)
        #expect(try WordDocument(data: exported.serialize()).plainText() == imported.plainText())
    }
}

@Suite("DOCX text editing and conversion")
struct WordTextTests {
    @Test func replaceTextSpansRunsAndKeepsFirstRunFormat() {
        let bold = WordRunFormat(isBold: true)
        var document = WordDocument(
            blocks: [
                .paragraph(WordParagraph(content: [
                    .text(WordRun("Hel", format: bold)), .text(WordRun("lo world, hello")), .tab, .text(WordRun("Hello"))
                ])),
                .table(WordTable([["Hello"]], hasHeaderRow: false))
            ],
            footer: [.paragraph("Hello footer")]
        )
        #expect(document.replaceText("Hello", with: "Bye") == 4)
        #expect(document.replaceText("", with: "x") == 0)
        guard case .paragraph(let paragraph) = document.blocks[0] else { Issue.record("expected paragraph"); return }
        #expect(paragraph.content == [
            .text(WordRun("Bye", format: bold)), .text(WordRun(" world, hello")), .tab, .text(WordRun("Bye"))
        ])
        #expect(document.plainText() == "Bye world, hello\tBye\nBye")
        #expect(document.sections[0].footer == [.paragraph("Bye footer")])
    }

    @Test func markdownUsesGFMConstructs() {
        let document = WordDocument(blocks: [
            .heading("Intro", level: 2),
            .paragraph(WordParagraph(content: [
                .text(WordRun("Use ")), .text(WordRun("bold ", format: WordRunFormat(isBold: true))),
                .text(WordRun("docs", hyperlink: "https://swift.org")), .text(WordRun(" a*b"))
            ])),
            .listItem("one", kind: .numbered),
            .listItem("sub", kind: .bullet, level: 1),
            .table(WordTable([["H|1", "H2"], ["a", "b"]]))
        ])
        #expect(document.markdown() == """
        ## Intro

        Use **bold** [docs](https://swift.org) a\\*b

        1. one
           - sub

        | H\\|1 | H2 |
        | --- | --- |
        | a | b |
        """)
    }

    @Test func htmlEscapesTextNestsListsAndDropsUnsafeLinks() throws {
        let document = WordDocument(
            blocks: [
                .heading("A & B", level: 1),
                .paragraph(WordParagraph(content: [
                    .text(WordRun("<script>", hyperlink: "javascript:alert(1)")),
                    .text(WordRun("ok", format: WordRunFormat(isItalic: true, color: "FF0000"), hyperlink: "https://e.com/?a=1&b=2"))
                ])),
                .listItem("one", kind: .numbered),
                .listItem("nested", kind: .bullet, level: 1),
                .listItem("two", kind: .numbered),
                .table(WordTable(rows: [
                    WordTableRow(cells: [WordTableCell(blocks: [.paragraph("M")], verticalMerge: .restart), WordTableCell("x")]),
                    WordTableRow(cells: [WordTableCell(verticalMerge: .continue), WordTableCell("y")])
                ])),
                .paragraph(WordParagraph(content: [
                    .image(WordImage(image: ImageAsset(data: WordFixtures.png), width: 10, height: 10, altText: "a\"b"))
                ]))
            ],
            header: [.paragraph("Top")]
        )
        let html = try document.html()
        #expect(html.hasPrefix("<!DOCTYPE html>"))
        #expect(html.contains("<h1>A &amp; B</h1>"))
        let expectedLinkHTML = "<p>&lt;script&gt;<a href=\"https://e.com/?a=1&amp;b=2\">"
            + "<em><span style=\"color: #FF0000\">ok</span></em></a></p>"
        #expect(html.contains(expectedLinkHTML))
        #expect(!html.contains("javascript:"))
        #expect(html.contains("<ol>\n<li>one<ul>\n<li>nested</li></ul>\n</li>\n<li>two</li></ol>"))
        #expect(html.contains("<td rowspan=\"2\"><p>M</p>\n</td><td><p>x</p>\n</td></tr>\n<tr><td><p>y</p>\n</td></tr>"))
        #expect(html.contains("<img src=\"data:image/png;base64,\(WordFixtures.png.base64EncodedString())\" alt=\"a&quot;b\""))
        #expect(html.contains("<header>\n<p>Top</p>\n</header>"))
    }
}
