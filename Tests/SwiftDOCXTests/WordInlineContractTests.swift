import Foundation
import Testing
@testable import SwiftDOCX
import SwiftOfficeCore

@Suite struct WordInlineContractTests {
    private typealias Element = SwiftOfficeCore.XMLElement

    private func body(_ document: WordDocument) throws -> Element {
        let package = try OPCPackage(data: document.data())
        let xml = try #require(try package.xmlPart("/word/document.xml"))
        return try #require(xml.root.firstChild(named: "w:body"))
    }

    @Test func runPropertiesAndBreaks() throws {
        let format = WordRunFormat(isUnderlined: false, fontName: "Calibri", fontSize: 12, highlightColor: "FFFF00",
                                   verticalPosition: .subscript, characterSpacing: 1, styleID: "Emphasis")
        let paragraph = WordParagraph(content: [
            .text(WordRun("A\tB\nC", format: format)), .tab, .lineBreak, .pageBreak, .columnBreak,
            .text(WordRun("link", format: WordRunFormat(isUnderlined: true), hyperlink: "#home"))
        ], indentLeft: 36, firstLineIndent: -18, tabStops: [WordTabStop(position: 100, alignment: .right)], bookmarkName: "home")
        let root = try body(WordDocument(blocks: [.paragraph(paragraph)]))
        let p = try #require(root.firstChild(named: "w:p"))
        #expect(p.firstChild(named: "w:bookmarkStart")?[attribute: "w:name"] == "home")
        let markers = p.elementChildren.map(\.name).filter { $0 != "w:r" }
        #expect(markers == ["w:pPr", "w:bookmarkStart", "w:hyperlink", "w:bookmarkEnd"])
        let tabs = p.firstChild(named: "w:pPr")?.firstChild(named: "w:tabs")
        #expect(tabs?.children(named: "w:tab").count == 1)
        let indent = p.firstChild(named: "w:pPr")?.firstChild(named: "w:ind")
        #expect(indent?[attribute: "w:left"] == "720" && indent?[attribute: "w:hanging"] == "360")
        let runs = p.children(named: "w:r")
        let items = runs.flatMap(\.elementChildren).filter { $0.localName != "rPr" }
        #expect(items.map(\.name) == ["w:t", "w:tab", "w:t", "w:br", "w:t", "w:tab", "w:br", "w:br", "w:br"])
        #expect(items.compactMap { $0[attribute: "w:type"] } == ["page", "column"])
        let props = try #require(runs.first?.firstChild(named: "w:rPr"))
        for (name, value) in ["rStyle": "Emphasis", "spacing": "20", "sz": "24", "szCs": "24",
                              "highlight": "yellow", "u": "none", "vertAlign": "subscript"] {
            #expect(props.firstChild(named: "w:" + name)?[attribute: "w:val"] == value)
        }
        #expect(props.firstChild(named: "w:rFonts")?[attribute: "w:ascii"] == "Calibri")
        let link = p.firstChild(named: "w:hyperlink")?.firstChild(named: "w:r")?.firstChild(named: "w:rPr")
        #expect(link?.firstChild(named: "w:rStyle") != nil)
        #expect(link?.firstChild(named: "w:u")?[attribute: "w:val"] == "single")
    }

    @Test func rangesControlsAndNotes() throws {
        let plain = WordContentControlInfo(id: 11, alias: "Name", tag: "person", kind: .plainText)
        let box = WordContentControlInfo(id: 12, kind: .checkbox(isChecked: true))
        let paragraph = WordParagraph(content: [
            .text(WordRun("Jump", hyperlink: "#home", commentIDs: [1])),
            .text(WordRun("User", contentControl: plain, commentIDs: [2])),
            .text(WordRun("Yes", contentControl: box)),
            .footnoteReference(1), .endnoteReference(1), .commentReference(3)
        ], bookmarkName: "home")
        let comments = (1...4).map { WordComment(id: $0, author: "A", initials: "A", blocks: [.paragraph("Note")]) }
        let root = try body(WordDocument(
            blocks: [.paragraph(paragraph), .paragraph(WordParagraph(commentIDs: [4]))],
            footnotes: [WordNote(id: 1, blocks: [.paragraph("Foot")])],
            endnotes: [WordNote(id: 1, blocks: [.paragraph("End")])], comments: comments
        ))
        let paragraphs = root.children(named: "w:p")
        let p = try #require(paragraphs.first)
        let link = try #require(p.firstChild(named: "w:hyperlink"))
        let controls = p.children(named: "w:sdt")
        try #require(controls.count == 2)
        let content = try #require(controls[0].firstChild(named: "w:sdtContent"))
        for (parent, id) in [(link, "1"), (content, "2"), (p, "3"), (try #require(paragraphs.last), "4")] {
            for tag in ["w:commentRangeStart", "w:commentRangeEnd"] {
                #expect(parent.children(named: tag).contains { $0[attribute: "w:id"] == id })
            }
        }
        let properties = try #require(controls[0].firstChild(named: "w:sdtPr"))
        for name in ["alias", "tag", "id", "text"] { #expect(properties.firstChild(named: "w:" + name) != nil) }
        let check = controls[1].firstChild(named: "w:sdtPr")?.firstChild(named: "w14:checkbox")
        #expect(check?.firstChild(named: "w14:checked")?[attribute: "w14:val"] == "1")
        #expect(check?.firstChild(named: "w14:checkedState")?[attribute: "w14:val"] == "2612")
        #expect(check?.firstChild(named: "w14:uncheckedState")?[attribute: "w14:val"] == "2610")
        let runs = p.children(named: "w:r")
        for tag in ["footnoteReference", "endnoteReference"] {
            let run = try #require(runs.first { $0.firstChild(named: "w:" + tag) != nil })
            #expect(run.firstChild(named: "w:rPr")?.firstChild(named: "w:rStyle") != nil)
        }
        #expect(runs.contains { $0.firstChild(named: "w:commentReference")?[attribute: "w:id"] == "3" })
    }

    @Test func tableOfContentsAndRuby() throws {
        let ruby = WordRuby(base: "東", phonetic: "とう", phoneticFontSize: 6)
        let root = try body(WordDocument(blocks: [
            .paragraph(WordParagraph(content: [.field(.toc(maxLevel: 2))])),
            .heading("First", level: 1), .heading("Next", level: 2),
            .paragraph(WordParagraph(content: [.ruby(ruby)]))
        ]))
        let paragraphs = root.children(named: "w:p")
        let toc = try #require(paragraphs.first)
        let entries = toc.children(named: "w:r").flatMap(\.elementChildren)
        #expect(entries.compactMap { $0.name == "w:fldChar" ? $0[attribute: "w:fldCharType"] : nil } == ["begin", "separate", "end"])
        #expect(entries.contains { $0.name == "w:instrText" && $0.textContent.contains("TOC") })
        #expect(entries.contains { $0.name == "w:br" })
        let links = toc.children(named: "w:hyperlink")
        #expect(links.compactMap { $0.firstChild(named: "w:r")?.firstChild(named: "w:t")?.textContent } == ["First", "Next"])
        let node = paragraphs.last?.firstChild(named: "w:r")?.firstChild(named: "w:ruby")
        let properties = try #require(node?.firstChild(named: "w:rubyPr"))
        for (key, value) in ["rubyAlign": "center", "lid": "ja-JP", "hps": "12", "hpsBaseText": "22", "hpsRaise": "22"] {
            #expect(properties.firstChild(named: "w:" + key)?[attribute: "w:val"] == value)
        }
    }

    @Test("XML has no vertical tab or form feed, so they become line breaks", arguments: ["\u{B}", "\u{C}"])
    func lineBreakCharacters(_ character: String) throws {
        let document = WordDocument(blocks: [.paragraph(WordParagraph("A" + character + "B"))])
        #expect(try WordDocument(data: document.data()).plainText() == "A\nB")
    }

    @Test func movingImportedContentToAnotherDocument() throws {
        let xml = WordFixtures.wrap("""
        <w:p><w:r><w:rPr><w:rStyle w:val="Hyperlink"/></w:rPr><w:t>Text</w:t></w:r>
        <m:oMath xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math"><m:r><m:t>x</m:t></m:r></m:oMath></w:p>
        """)
        let source = try WordDocument(data: WordFixtures.package(document: xml))
        let inlines = try #require(source.paragraphs.first?.content)
        let run = try #require(inlines.first)
        guard case .math(var math) = inlines.last else {
            Issue.record("Expected inline math")
            return
        }
        math.isDisplay = true
        let drawing = WordPreservedElement(xml: Element("w:pict"))
        let paragraph = WordParagraph(content: [run, .math(math), .preserved(drawing)])
        let root = try body(WordDocument(blocks: [.paragraph(paragraph)]))
        let p = try #require(root.firstChild(named: "w:p"))
        #expect(p.firstChild(named: "m:oMathPara")?.firstChild(named: "m:oMath") != nil)
        #expect(p.children(named: "w:r").contains { $0.firstChild(named: "w:pict") != nil })
        #expect(p.firstChild(named: "w:r")?.firstChild(named: "w:rPr")?.firstChild(named: "w:rStyle") != nil)
    }
}
