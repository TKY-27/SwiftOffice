import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftDOCX

@Suite("WordprocessingML Revisions, Split-Run Templates, Multi-Section & Table Edge Cases")
struct WordEdgeCaseMatrixTests {
    @Test func acceptAllRevisionsKeepsInsertionsAndDropsDeletions() {
        var doc = WordDocument(
            blocks: [.paragraph(WordParagraph(content: [
                .text(WordRun("Keep ")),
                .revision(WordInlineRevision(id: 1, type: .deletion, author: "A", content: [.text(WordRun("Old "))])),
                .revision(WordInlineRevision(id: 2, type: .insertion, author: "B", content: [.text(WordRun("New"))]))
            ]))],
            header: [.paragraph(WordParagraph(content: [
                .revision(WordInlineRevision(id: 3, type: .insertion, author: "B", content: [.text(WordRun("Hdr"))]))
            ]))]
        )
        doc.acceptAllRevisions()
        #expect(doc.extractPlainText() == "Keep New")
        #expect(doc.revisions.isEmpty)
    }

    @Test func rejectAllRevisionsRestoresDeletionsAndDropsInsertions() {
        var doc = WordDocument(
            blocks: [.paragraph(WordParagraph(content: [
                .text(WordRun("Keep ")),
                .revision(WordInlineRevision(id: 1, type: .deletion, author: "A", content: [.text(WordRun("Old"))])),
                .revision(WordInlineRevision(id: 2, type: .insertion, author: "B", content: [.text(WordRun("New"))]))
            ]))]
        )
        doc.rejectAllRevisions()
        #expect(doc.extractPlainText() == "Keep Old")
        #expect(doc.revisions.isEmpty)
    }

    @Test func splitRunPlaceholderSubstitutionPreservesLeadingRunTypography() throws {
        let boldBlue = WordRunFormat(bold: true, color: "1F4E79")
        var doc = WordDocument(blocks: [
            .paragraph(WordParagraph(content: [
                .text(WordRun("{{", format: boldBlue)),
                .text(WordRun("ORG", format: WordRunFormat(italic: true))),
                .text(WordRun("}}"))
            ]))
        ])
        #expect(doc.replaceText("{{ORG}}", with: "Tokyo Lab") == 1)
        let reopened = try WordDocument(data: doc.data())
        #expect(reopened.extractPlainText() == "Tokyo Lab")
        guard case .text(let firstRun) = reopened.paragraphs[0].content[0] else {
            Issue.record("Expected text run")
            return
        }
        #expect(firstRun.format.bold)
        #expect(firstRun.format.color == "1F4E79")
    }

    @Test func surgicalTemplatePatcherSwapsTokensSimultaneouslyWithoutCascade() throws {
        let initial = try WordDocument(blocks: [.paragraph("Left={{L}}, Right={{R}}")]).data()
        var doc = try WordDocument(data: initial)
        #expect(doc.replaceText(["{{L}}": "{{R}}", "{{R}}": "{{L}}"]) == 2)
        let reopened = try WordDocument(data: doc.data())
        #expect(reopened.extractPlainText() == "Left={{R}}, Right={{L}}")
    }

    @Test func mixedPortraitAndLandscapeSectionsProduceDistinctPageDimensions() throws {
        let doc = WordDocument(
            blocks: [.paragraph("Portrait Letter Page")],
            pageSetup: .letter,
            additionalSections: [
                WordSection(blocks: [.paragraph("Landscape A4 Page")], pageSetup: .a4Landscape)
            ]
        )
        let pages = try doc.pages()
        #expect(pages.count == 2)
        let p0 = try pages.page(at: 0).size
        let p1 = try pages.page(at: 1).size
        #expect(p0.width < p0.height)
        #expect(p1.width > p1.height)
    }

    @Test func differentFirstPageAndEvenOddHeadersRenderPerPageParity() throws {
        let doc = WordDocument(
            blocks: [
                .paragraph("Page 1"),
                .pageBreak,
                .paragraph("Page 2"),
                .pageBreak,
                .paragraph("Page 3")
            ],
            header: [.paragraph("ODD_HDR")],
            firstPageHeader: [.paragraph("FIRST_HDR")],
            evenPageHeader: [.paragraph("EVEN_HDR")],
            differentFirstPage: true,
            evenAndOddHeaders: true
        )
        let pages = try doc.pages()
        #expect(pages.count == 3)
        let svg1 = try String(decoding: pages.page(at: 0).export(.svg), as: UTF8.self)
        let svg2 = try String(decoding: pages.page(at: 1).export(.svg), as: UTF8.self)
        let svg3 = try String(decoding: pages.page(at: 2).export(.svg), as: UTF8.self)
        #expect(svg1.contains("FIRST_HDR"))
        #expect(svg2.contains("EVEN_HDR"))
        #expect(svg3.contains("ODD_HDR"))
    }

    @Test func uniformTableCellBordersEmitSingleRectangleWhileMixedEmitEdgeConnectors() throws {
        let uniform = WordBorders.box(WordBorder(style: .single, widthPt: 1, colorHex: "000000"))
        let mixed = WordBorders(top: WordBorder(style: .thick, widthPt: 2, colorHex: "FF0000"))
        let tbl = WordTable(rows: [
            WordTableRow(cells: [
                WordTableCell(blocks: [.paragraph("Uniform")], borders: uniform),
                WordTableCell(blocks: [.paragraph("Mixed")], borders: mixed)
            ])
        ])
        let page = try WordDocument(blocks: [.table(tbl)]).pages().page(at: 0)
        let connectors = page.elements.filter {
            if case .connector = $0 { return true }
            return false
        }
        #expect(connectors.count == 1)
    }

    @Test func paragraphTabStopsWithDotLeadersRoundTripAndRender() throws {
        let para = WordParagraph(
            content: [.text(WordRun("Chapter 1")), .tab, .text(WordRun("12"))],
            tabStops: [WordTabStop(positionPt: 400, alignment: .right, leader: .dot)]
        )
        let reopened = try WordDocument(data: WordDocument(blocks: [.paragraph(para)]).data())
        #expect(reopened.paragraphs[0].tabStops.first?.leader == .dot)
        let svg = try String(decoding: reopened.pages().page(at: 0).export(.svg), as: UTF8.self)
        #expect(svg.contains("Chapter 1"))
    }

    @Test func dropDownAndDateStructuredDocumentTagsRoundTrip() throws {
        let dd = WordContentControlInfo(id: 10, alias: "Tier", tag: "tier", kind: .dropDownList(options: ["Pro", "Enterprise"]))
        let dt = WordContentControlInfo(id: 11, alias: "Signed", tag: "signed", kind: .date(format: "yyyy-MM-dd"))
        let doc = WordDocument(blocks: [
            .paragraph(WordParagraph(content: [.text(WordRun("Enterprise"))], contentControl: dd)),
            .paragraph(WordParagraph(content: [.text(WordRun("2026-12-13"))], contentControl: dt))
        ])
        let reopened = try WordDocument(data: doc.data())
        #expect(reopened.contentControls.count == 2)
        #expect(reopened.contentControls[0].kind == .dropDownList(options: ["Pro", "Enterprise"]))
        #expect(reopened.contentControls[1].kind == .date(format: "yyyy-MM-dd"))
    }

    @Test func htmlExportEscapesScriptTagsAndDropsUnsafeJavascriptLinks() {
        let run = WordRun("<script>alert(1)</script>", link: "javascript:alert(1)")
        let doc = WordDocument(blocks: [.paragraph(WordParagraph(content: [.text(run)]))])
        let html = doc.html()
        #expect(html.contains("&lt;script&gt;"))
        #expect(!html.contains("javascript:"))
    }

    @Test func markdownExportRendersHeadingsInlineStylesTablesAndLists() {
        let doc = WordDocument(blocks: [
            .heading("Spec", level: 2),
            .paragraph(WordParagraph(content: [
                .text(WordRun("Bold", format: WordRunFormat(bold: true))),
                .text(WordRun(" and ")),
                .text(WordRun("Code", format: WordRunFormat(italic: true)))
            ])),
            .table(WordTable([["K", "V"], ["A", "1"]]))
        ])
        let md = doc.extractMarkdown()
        #expect(md.contains("## Spec"))
        #expect(md.contains("**Bold**"))
        #expect(md.contains("*Code*"))
        #expect(md.contains("| K | V |"))
    }

    @Test func wordValidatorReportsUnsafeExternalLinkAsError() {
        let run = WordRun("Bad link", link: "javascript:void(0)")
        let doc = WordDocument(blocks: [.paragraph(WordParagraph(content: [.text(run)]))])
        let report = doc.validate()
        #expect(report.hasErrors)
    }
}
