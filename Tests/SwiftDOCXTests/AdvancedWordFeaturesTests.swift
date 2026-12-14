import Foundation
import Testing
@testable import SwiftDOCX
#if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
import CoreGraphics
#endif

@Suite("Advanced DOCX Sections, Fields, Notes, Revisions, Ruby, Drawings & Validation")
struct AdvancedWordFeaturesTests {
    @Test func multiSectionHeadersColumnsAndPageOrientationRoundTrip() throws {
        let sec1 = WordSection(
            blocks: [
                .heading("Chapter 1", level: 1),
                .paragraph("Two-column portrait section content with enough words to lay out cleanly."),
                .paragraph("Second paragraph in the two-column flow.")
            ],
            pageSetup: .letter,
            header: [.paragraph("Ch1 Default Header")],
            footer: [.paragraph("Ch1 Default Footer")],
            firstPageHeader: [.paragraph("Ch1 Cover Header")],
            differentFirstPage: true,
            columnCount: 2,
            columnSpacing: 24,
            pageNumberStart: 1
        )
        let sec2 = WordSection(
            blocks: [
                .heading("Appendix Landscape", level: 1),
                .paragraph("Wide appendix table section."),
                .pageBreak,
                .paragraph("Even page in appendix.")
            ],
            pageSetup: .a4Landscape,
            header: [.paragraph("Appendix Odd Header")],
            evenPageHeader: [.paragraph("Appendix Even Header")],
            breakType: .nextPage
        )

        let doc = WordDocument(sections: [sec1, sec2], evenAndOddHeaders: true)
        let bytes = try doc.data()
        let reread = try WordDocument(data: bytes)

        #expect(reread.sections.count == 2)
        #expect(reread.evenAndOddHeaders)
        #expect(reread.sections[0].columnCount == 2)
        #expect(reread.sections[0].columnSpacing == 24)
        #expect(reread.sections[0].differentFirstPage)
        #expect(reread.sections[0].firstPageHeader == [.paragraph("Ch1 Cover Header")])
        #expect(reread.sections[0].header == [.paragraph("Ch1 Default Header")])
        #expect(reread.sections[1].pageSetup.isLandscape)
        #expect(reread.sections[1].evenPageHeader == [.paragraph("Appendix Even Header")])

        let pages = try reread.renderedPages()
        #expect(pages.count == 3)
        #expect(pages[0].size == .pt(width: 612, height: 792))
        #expect(pages[1].size == .pt(width: 841.9, height: 595.3))
        let page1Texts = pages[0].elements.compactMap { el -> String? in
            if case .textBox(let tb) = el { return tb.text.plainText }
            return nil
        }
        #expect(page1Texts.contains("Ch1 Cover Header"))
        let page3Texts = pages[2].elements.compactMap { el -> String? in
            if case .textBox(let tb) = el { return tb.text.plainText }
            return nil
        }
        #expect(page3Texts.contains("Appendix Odd Header"))
    }

    @Test func twoPassDynamicFieldsResolvePageNumPagesAndTOC() throws {
        let footerPara = WordParagraph(content: [
            .text(WordRun("Page ")),
            .field(.page()),
            .text(WordRun(" of ")),
            .field(.numPages())
        ], alignment: .center)

        let tocPara = WordParagraph(content: [.field(.toc(maxLevel: 2))])
        let doc = WordDocument(
            blocks: [
                .heading("Table of Contents", level: 1),
                .paragraph(tocPara),
                .pageBreak,
                .heading("Architecture", level: 1),
                .paragraph("Core design."),
                .pageBreak,
                .heading("Benchmarks", level: 2),
                .paragraph("Throughput metrics.")
            ],
            footer: [.paragraph(footerPara)]
        )

        let reopened = try WordDocument(data: doc.data())
        let pages = try reopened.renderedPages()
        #expect(pages.count == 3)

        func pageText(_ page: OfficePage) -> String {
            page.elements.compactMap { el -> String? in
                if case .textBox(let tb) = el { return tb.text.plainText }
                return nil
            }.joined(separator: " ")
        }

        let p1 = pageText(pages[0])
        let p2 = pageText(pages[1])
        let p3 = pageText(pages[2])

        #expect(p1.contains("Page") && p1.contains("1") && p1.contains("3"))
        #expect(p2.contains("2") && p2.contains("3"))
        #expect(p3.contains("3"))
        #expect(p1.contains("Architecture") && p1.contains("Benchmarks"))
    }

    @Test func footnotesEndnotesCommentsRevisionsAndContentControlsRoundTrip() throws {
        let para = WordParagraph(
            content: [
                .text(WordRun(" Core statement", contentControl: WordContentControlInfo(
                    id: 101, alias: "StatementField", tag: "stmt", kind: .plainText
                ))),
                .footnoteReference(1),
                .endnoteReference(1),
                .commentReference(1),
                .revision(WordInlineRevision(
                    id: 10, type: .insertion, author: "Alice", date: "2026-12-01T09:00:00Z",
                    content: [.text(WordRun(" (verified)"))]
                )),
                .revision(WordInlineRevision(
                    id: 11, type: .deletion, author: "Bob", date: "2026-12-01T08:00:00Z",
                    content: [.text(WordRun(" (draft)"))]
                ))
            ],
            contentControl: WordContentControlInfo(
                id: 102, alias: "ApproveBox", tag: "approved", kind: .checkbox(isChecked: true)
            )
        )

        let doc = WordDocument(
            blocks: [.paragraph(para)],
            footnotes: [WordNote(id: 1, blocks: [.paragraph("Primary archival citation.")])],
            endnotes: [WordNote(id: 1, blocks: [.paragraph("Extended methodology note.")])],
            comments: [WordComment(id: 1, author: "Reviewer", initials: "RV", blocks: [.paragraph("Looks solid.")])]
        )

        let reread = try WordDocument(data: doc.data())
        #expect(reread.footnotes.count == 1)
        #expect(reread.endnotes.count == 1)
        #expect(reread.comments.count == 1)
        #expect(reread.comments[0].author == "Reviewer")
        #expect(reread.revisions.count == 2)
        #expect(reread.contentControls.count == 2)
        #expect(!reread.validate().hasErrors)

        let fullText = reread.extractPlainText(options: WordTextOptions(
            includeFootnotesAndEndnotes: true,
            includeComments: true
        ))
        #expect(fullText.contains("(verified)"))
        #expect(!fullText.contains("(draft)"))
        #expect(fullText.contains("[1] Primary archival citation."))
        #expect(fullText.contains("[Reviewer] Looks solid."))

        let accepted = reread.acceptingAllRevisions()
        #expect(accepted.revisions.isEmpty)
        #expect(accepted.extractPlainText().contains("(verified)"))

        let rejected = reread.rejectingAllRevisions()
        #expect(rejected.revisions.isEmpty)
        #expect(rejected.extractPlainText().contains("(draft)"))
        #expect(!rejected.extractPlainText().contains("(verified)"))

        let pages = try reread.renderedPages()
        #expect(pages.count == 1)
    }

    private static func makeStyledCapabilitiesTable() -> WordTable {
        WordTable(
            rows: [
                WordTableRow(
                    cells: [
                        WordTableCell(
                            blocks: [.paragraph("Metric")],
                            backgroundColor: "1F4E79",
                            verticalAlignment: .center
                        ),
                        WordTableCell(
                            blocks: [.paragraph("Score")],
                            backgroundColor: "1F4E79",
                            verticalAlignment: .center
                        )
                    ],
                    isHeader: true,
                    height: 24,
                    isExactHeight: true
                ),
                WordTableRow(cells: [
                    WordTableCell(
                        blocks: [.paragraph("Compatibility")],
                        borders: WordBorders.box(WordBorder(style: .single, widthPt: 1, colorHex: "4472C4")),
                        padding: WordCellPadding(top: 6, bottom: 6, left: 8, right: 8),
                        verticalAlignment: .bottom
                    ),
                    WordTableCell("100%")
                ])
            ],
            columnWidths: [200, 120],
            borders: WordBorders.all(WordBorder(style: .single, widthPt: 1, colorHex: "2F528F")),
            cellPadding: WordCellPadding(top: 4, bottom: 4, left: 6, right: 6),
            alignment: .center
        )
    }

    @Test func rubyBordersFloatingImageCustomShapeAndEmbeddedChart() throws {
        let rubyPara = WordParagraph(
            content: [
                .ruby(WordRuby(base: "東京", phonetic: "とうきょう", format: WordRunFormat(bold: true, fontSize: 14))),
                .text(WordRun("本社レポート", format: WordRunFormat(
                    underlineStyle: .wave, underlineColor: "1F4E79", smallCaps: true, characterSpacing: 1.0
                )))
            ],
            shadingColor: "F2F6FC",
            borders: WordBorders.box(WordBorder(style: .double, widthPt: 1.5, colorHex: "1F4E79"))
        )

        let floatingImg = WordImage(
            asset: ImageAsset(data: WordFixtures.png),
            width: 48,
            height: 48,
            altText: "Floating Badge",
            placement: .floating(horizontalOffset: 360, verticalOffset: 4, wrap: .square)
        )

        let customTriangle = CustomGeometry(
            paths: [CustomPath(width: 100, height: 100, commands: [
                .moveTo(x: 50, y: 0),
                .lineTo(x: 100, y: 100),
                .lineTo(x: 0, y: 100),
                .close
            ])]
        )
        let shape = WordShape(
            geometry: .roundedRectangle,
            customGeometry: customTriangle,
            width: 120,
            height: 60,
            fillColor: "2E75B6",
            strokeColor: "1F4E79",
            strokeWidth: 1.5,
            textBlocks: [.paragraph("KPI Badge")],
            altText: "Custom Badge"
        )

        let chart = SlideChart(
            .radarFilled,
            title: "Capability Matrix",
            categories: ["DOCX", "XLSX", "PPTX", "PDF", "SVG"],
            series: [ChartSeries(name: "SwiftOffice", values: [98, 99, 99, 97, 98])]
        )
        let wordChart = WordChart(chart, width: 360, height: 220, altText: "Radar Chart")
        let styledTable = Self.makeStyledCapabilitiesTable()

        let doc = WordDocument(blocks: [
            .paragraph(rubyPara),
            .paragraph(WordParagraph(content: [.image(floatingImg), .shape(shape)])),
            .paragraph(WordParagraph(content: [.chart(wordChart)])),
            .table(styledTable)
        ])

        let data = try doc.data()
        let reread = try WordDocument(data: data)
        #expect(!reread.validate().hasErrors)
        #expect(reread.extractPlainText(options: WordTextOptions(formatRubyWithParentheses: true))
            .contains("東京(とうきょう)"))
        #expect(reread.extractMarkdown().contains("<ruby>東京<rt>とうきょう</rt></ruby>"))
        #expect(reread.html().contains("<ruby>東京<rt>とうきょう</rt></ruby>"))

        let pages = try reread.renderedPages()
        #expect(!pages.isEmpty)
        let svg = String(decoding: try OfficePages(pages).export(.svg), as: UTF8.self)
        #expect(svg.contains("とうきょう"))
        #expect(svg.contains("Capability Matrix"))

        #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
        let pdfBytes = try reread.export(.pdf)
        let provider = try #require(CGDataProvider(data: pdfBytes as CFData))
        let pdf = try #require(CGPDFDocument(provider))
        #expect(pdf.numberOfPages >= 1)
        #endif
    }

    @Test func validatorCatchesBrokenReferencesAndUnsafeLinks() {
        let badPara = WordParagraph(content: [
            .text(WordRun("Click", link: "javascript:evil()")),
            .footnoteReference(99)
        ])
        let badDoc = WordDocument(blocks: [.paragraph(badPara)])
        let report = badDoc.validate()
        #expect(report.hasErrors)
        #expect(report.issues.contains { $0.code == "DOCX_UNSAFE_HYPERLINK" })
        #expect(report.issues.contains { $0.code == "DOCX_UNRESOLVED_FOOTNOTE" })
    }
}
