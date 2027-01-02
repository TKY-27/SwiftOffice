import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import Testing
@testable import SwiftOffice

private typealias XMLElement = SwiftOfficeCore.XMLElement

struct ODTParagraphTests {
    private func read(_ styles: String, _ body: String, common: String = "", masters: String = "") throws -> WordDocument {
        let namespaces = """
        xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0"
          xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0"
          xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" office:version="1.3"
        """
        let sheet = """
        <office:document-styles \(namespaces)><office:styles>\(common)</office:styles>\(masters)</office:document-styles>
        """
        let xml = """
        <office:document-content \(namespaces)><office:automatic-styles>\(styles)</office:automatic-styles>
        <office:body><office:text>\(body)</office:text></office:body></office:document-content>
        """
        let data = try ODFZIPPacker.pack(mimeType: "application/vnd.oasis.opendocument.text", parts: [
            ODFArchivePart(path: "styles.xml", data: Data(sheet.utf8), compress: true),
            ODFArchivePart(path: "content.xml", data: Data(xml.utf8), compress: true)
        ])
        guard case .word(let doc) = try OfficeDocument(data: data) else { throw OfficeError.invalidArgument("Not text") }
        return doc
    }

    private func root(_ data: Data, _ part: String) throws -> XMLElement {
        let archive = try ZIPArchive(data: data)
        let entry = try #require(archive.entries.first { $0.path == part })
        return try XMLTreeParser.parseODF(entry.data, partName: part, limits: .standard).root
    }

    private func paragraphs(_ doc: WordDocument) -> [WordParagraph] {
        doc.blocks.compactMap { if case .paragraph(let p) = $0 { p } else { nil } }
    }

    @Test func hiddenTextStyleSurvivesRoundTrip() throws {
        let styles = """
        <style:style style:name="Secret" style:family="text"><style:text-properties text:display="none"/></style:style>
        """
        let doc = try read(styles, #"<text:p><text:span text:style-name="Secret">Private</text:span>Public</text:p>"#)
        let bytes = try OfficeDocument(doc).convertData(to: .odt)
        guard case .word(let reopened) = try OfficeDocument(data: bytes) else {
            Issue.record("Expected OpenDocument Text")
            return
        }
        for version in [doc, reopened] {
            let runs = try #require(version.paragraphs.first).content.compactMap { item -> WordRun? in
                if case .text(let run) = item { run } else { nil }
            }
            #expect(runs.map(\.text) == ["Private", "Public"])
            #expect(runs.first?.format.isHidden == true)
            #expect(runs.last?.format.isHidden != true)
        }
    }

    @Test func everyStyleNameIsThereOnce() throws {
        let common = ["Standard", "Normal", "Body", "body"].map { name in
            "<style:style style:family=\"paragraph\" style:name=\"\(name)\"/>"
        }.joined()
        let styles = try root(read("", "<text:p text:style-name=\"Normal\">Hello</text:p>", common: common).data(), "word/styles.xml")
        let names = styles.elementChildren.compactMap { $0.firstChild(localName: "name")?.attribute(localName: "val") }
        #expect(names.sorted() == ["Body", "Normal", "Normal (ODF)", "body (ODF)"])
    }

    @Test func automaticStylesAndOverrides() throws {
        let styles = """
        <style:style style:family="paragraph" style:name="P1" style:parent-style-name="Body">
          <style:paragraph-properties fo:margin-top="150%" fo:margin-bottom="3mm" fo:margin-left="50%"
            fo:margin-right="-1pc" fo:text-indent="-50%" fo:line-height="125%" fo:keep-with-next="auto"
            fo:keep-together="always" fo:widows="3" fo:orphans="0" style:contextual-spacing="true"
            fo:background-color="#CCEEFF" fo:border="1pt double #224466" fo:border-left="none" fo:padding="2pt">
            <style:tab-stops><style:tab-stop style:position="12pt" style:type="char" style:char="." style:leader-text="."/>
            <style:tab-stop style:position="2in" style:type="right" style:leader-style="dash"/></style:tab-stops>
          </style:paragraph-properties>
        </style:style>
        """
        let common = """
        <style:default-style style:family="paragraph"><style:paragraph-properties fo:margin="4pt"/></style:default-style>
        <style:style style:family="paragraph" style:name="Body"><style:paragraph-properties fo:margin-left="1in"
          fo:margin-top="200%" fo:text-indent="1pc" fo:keep-with-next="always"/></style:style>
        """
        let doc = try read(styles, "<text:p text:style-name=\"P1\">Hello</text:p>", common: common)
        let p = try #require(paragraphs(doc).first)
        #expect(p.style == .custom("Body"))
        #expect(p.spacingBefore == 12)
        #expect(abs((p.spacingAfter ?? 0) - 8.504) < 0.001)
        #expect(p.indentLeft == 36 && p.indentRight == -12 && p.firstLineIndent == -6)
        #expect(p.lineSpacingRule == .multiple && p.lineSpacing == 1.25)
        #expect(p.keepsWithNext == false && p.keepsLinesTogether == true)
        #expect(p.hasWidowControl == true && p.hasContextualSpacing == true)
        #expect(p.shadingColor == "CCEEFF")
        #expect(p.borders?.left?.style == WordBorderStyle.none)
        #expect(p.borders?.bottom == WordBorder(style: .double, width: 1, color: "224466", space: 2))
        #expect(p.tabStops == [
            WordTabStop(position: 48, alignment: .decimal, leader: .dot),
            WordTabStop(position: 180, alignment: .right, leader: .hyphen)
        ])
        let copy = try #require(paragraphs(WordDocument(data: doc.data())).first)
        #expect(copy.hasContextualSpacing == true && copy.hasWidowControl == true && copy.keepsWithNext == false)
        #expect(copy.tabStops == p.tabStops && copy.firstLineIndent == -6)
    }

    @Test func commonStylesReachWordAndReturnWithoutDirectFormatting() throws {
        let common = """
        <style:default-style style:family="paragraph"><style:paragraph-properties fo:margin-bottom="8pt"/></style:default-style>
        <style:style style:family="paragraph" style:name="Standard"><style:paragraph-properties fo:margin-top="6pt"/></style:style>
        <style:style style:family="paragraph" style:name="Heading_20_8" style:parent-style-name="Standard">
          <style:paragraph-properties fo:line-height="18pt" fo:margin-top="200%"/>
          <style:text-properties fo:font-size="15pt" fo:font-weight="bold"/>
        </style:style>
        <style:style style:family="paragraph" style:name="Callout" style:display-name="My callout" style:parent-style-name="Heading_20_8">
          <style:paragraph-properties style:line-height-at-least="24pt" fo:keep-together="always"/>
        </style:style>
        """
        let body = """
        <text:h text:outline-level="8" text:style-name="Heading_20_8">A</text:h><text:p text:style-name="Callout">B</text:p>
        """
        let doc = try read("", body, common: common)
        #expect(paragraphs(doc).map(\.style) == [.heading(8), .custom("Callout")])
        #expect(paragraphs(doc).allSatisfy { $0.spacingBefore == nil && $0.lineSpacing == nil })
        let data = try doc.data()
        let styles = try root(data, "word/styles.xml")
        let defs = styles.children(localName: "style")
        let heading = try #require(defs.first { $0[attribute: "w:styleId"] == "Heading8" })
        let spacing = try #require(heading.firstChild(localName: "pPr")?.firstChild(localName: "spacing"))
        #expect(spacing[attribute: "w:before"] == "240" && spacing[attribute: "w:lineRule"] == "exact")
        #expect(heading.firstChild(localName: "rPr")?.firstChild(localName: "sz")?[attribute: "w:val"] == "30")
        let custom = try #require(defs.first { $0[attribute: "w:styleId"] == "Callout" })
        #expect(custom.firstChild(localName: "basedOn")?[attribute: "w:val"] == "Heading8")
        let back = try OfficeDocument(data: data).convertData(to: .odt)
        let named = try #require(root(back, "styles.xml").firstChild(localName: "styles"))
        let callout = try #require(named.elementChildren.first { $0[attribute: "style:display-name"] == "My callout" })
        #expect(callout[attribute: "style:parent-style-name"] == "Heading_20_8")
        #expect(callout.firstChild(localName: "paragraph-properties")?[attribute: "style:line-height-at-least"] == "24pt")
        let base = try #require(named.firstChild(localName: "default-style")?.firstChild(localName: "paragraph-properties"))
        #expect(base[attribute: "fo:margin-bottom"] == "8pt")
        let content = try root(back, "content.xml")
        let text = try #require(content.firstChild(localName: "body")?.firstChild(localName: "text"))
        #expect(text.elementChildren.map { $0[attribute: "text:style-name"] } == ["Heading_20_8", "Callout"])
    }

    @Test func directPropertiesWrittenToODF() throws {
        let p = WordParagraph(
            content: [.text(WordRun("A"))], spacingBefore: 3, spacingAfter: 7, lineSpacing: 1.5, indentLeft: 18,
            indentRight: -3, firstLineIndent: -9, keepsWithNext: true, keepsLinesTogether: false,
            hasWidowControl: false, hasContextualSpacing: true, shadingColor: "AABBCC",
            borders: WordBorders(top: WordBorder(style: .dashed, width: 1.5, color: "112233", space: 3)),
            tabStops: [WordTabStop(position: 42, alignment: .center, leader: .underscore), WordTabStop(position: 72, alignment: .decimal)]
        )
        var exact = p
        exact.lineSpacing = 17
        exact.lineSpacingRule = .exact
        exact.firstLineIndent = 5
        var minimum = exact
        minimum.lineSpacingRule = .atLeast
        let doc = WordDocument(blocks: [p, exact, minimum].map(WordBlock.paragraph))
        let data = try OfficeDocument.word(doc).convertData(to: .odt)
        let styles = try #require(root(data, "content.xml").firstChild(localName: "automatic-styles"))
        let props = styles.elementChildren.compactMap { $0.firstChild(localName: "paragraph-properties") }
        try #require(props.count == 3)
        let expected = [
            "fo:margin-top": "3pt", "fo:margin-bottom": "7pt", "fo:margin-left": "18pt", "fo:margin-right": "-3pt",
            "fo:text-indent": "-9pt", "fo:line-height": "150%", "fo:keep-with-next": "always", "fo:keep-together": "auto",
            "fo:widows": "0", "fo:orphans": "0", "style:contextual-spacing": "true", "fo:background-color": "#AABBCC",
            "fo:border-top": "1.5pt dashed #112233", "fo:padding-top": "3pt"
        ]
        for (name, value) in expected { #expect(props[0][attribute: name] == value) }
        #expect(props[1][attribute: "fo:line-height"] == "17pt" && props[1][attribute: "fo:text-indent"] == "5pt")
        #expect(props[2][attribute: "style:line-height-at-least"] == "17pt" && props[2][attribute: "fo:line-height"] == nil)
        let tabs = try #require(props[0].firstChild(localName: "tab-stops")?.elementChildren)
        #expect(tabs.first?[attribute: "style:leader-text"] == "_" && tabs.last?[attribute: "style:type"] == "char")
        guard case .word(let copy) = try OfficeDocument(data: data) else { Issue.record("Missing text"); return }
        #expect(paragraphs(copy).first?.tabStops == p.tabStops)
        #expect(paragraphs(copy).map(\.lineSpacingRule) == [.multiple, .exact, .atLeast])
    }

    @Test func headerAndBodyHaveSeparateAutomaticStylesAndCanResetDefaults() throws {
        let defaults = """
        <style:default-style style:family="paragraph"><style:paragraph-properties fo:background-color="#223344"
          style:line-height-at-least="18pt" style:tab-stop-distance="30pt"><style:tab-stops>
          <style:tab-stop style:position="36pt"/></style:tab-stops></style:paragraph-properties></style:default-style>
        """
        let header = """
        <office:automatic-styles><style:style style:family="paragraph" style:name="P1">
        <style:paragraph-properties fo:margin-top="12pt"/></style:style></office:automatic-styles>
        <office:master-styles><style:master-page style:name="Page" style:page-layout-name="Layout">
        <style:header><text:p text:style-name="P1">Head</text:p></style:header></style:master-page></office:master-styles>
        """
        let styles = """
        <style:style style:family="paragraph" style:name="P1"><style:paragraph-properties fo:margin-top="0pt"
        fo:background-color="transparent" fo:line-height="normal" fo:orphans="0" style:contextual-spacing="false">
        <style:tab-stops/></style:paragraph-properties></style:style>
        """
        let doc = try read(styles, "<text:p text:style-name=\"P1\">Body</text:p>", common: defaults, masters: header)
        guard case .paragraph(let head) = doc.sections.first?.header?.first else { Issue.record("Missing header"); return }
        #expect(head.spacingBefore == 12)
        let p = try #require(paragraphs(doc).first)
        #expect(p.spacingBefore == 0 && p.lineSpacing == 1 && p.lineSpacingRule == .multiple)
        #expect(p.hasWidowControl == false && p.hasContextualSpacing == false)
        let data = try doc.data()
        let settings = try root(data, "word/settings.xml")
        #expect(settings.firstChild(localName: "defaultTabStop")?[attribute: "w:val"] == "600")
        #expect(settings.firstChild(localName: "compat")?.firstChild(localName: "doNotUseHTMLParagraphAutoSpacing") != nil)
        let body = try #require(root(data, "word/document.xml").firstChild(localName: "body"))
        let props = try #require(body.firstChild(localName: "p")?.firstChild(localName: "pPr"))
        #expect(props.firstChild(localName: "shd")?[attribute: "w:fill"] == "auto")
        #expect(props.firstChild(localName: "tabs")?.firstChild(localName: "tab")?[attribute: "w:val"] == "clear")
    }

    @Test func headingsInListsKeepTheirIndentWithOrWithoutALabel() throws {
        let styles = """
        <text:list-style style:name="L"><text:list-level-style-bullet text:level="1" text:bullet-char="•">
        <style:list-level-properties text:list-level-position-and-space-mode="label-alignment">
        <style:list-level-label-alignment text:label-followed-by="listtab" fo:margin-left="36pt" fo:text-indent="-18pt"/>
        </style:list-level-properties></text:list-level-style-bullet></text:list-style>
        """
        let body = """
        <text:list text:style-name="L">
        <text:list-header><text:h text:outline-level="2">Header</text:h></text:list-header>
        <text:list-item><text:h text:outline-level="2">Label</text:h><text:p>Continuation</text:p></text:list-item>
        </text:list>
        """
        let ps = paragraphs(try read(styles, body))
        #expect(ps.map(\.list?.kind) == [nil, .bullet, nil])
        #expect(ps.map(\.indentLeft) == [36, 36, 36])
        #expect(ps.map(\.firstLineIndent) == [0, -18, 0])
    }

    @Test func listLevelIndentsAndOverrides() throws {
        let styles = """
        <text:list-style style:name="L"><text:list-level-style-bullet text:level="1" text:bullet-char="*">
          <style:list-level-properties text:space-before="9pt" text:min-label-width="12pt"/>
        </text:list-level-style-bullet><text:list-level-style-number text:level="2" style:num-format="1">
          <style:list-level-properties text:list-level-position-and-space-mode="label-alignment">
            <style:list-level-label-alignment text:label-followed-by="listtab" text:list-tab-stop-position="55pt"
              fo:margin-left="52pt" fo:text-indent="-16pt"/>
          </style:list-level-properties></text:list-level-style-number></text:list-style>
        <style:style style:name="Extra" style:family="paragraph"><style:paragraph-properties fo:margin-left="4pt"/></style:style>
        """
        let body = """
        <text:list text:style-name="L"><text:list-item><text:p text:style-name="Extra">A</text:p>
        <text:list><text:list-item><text:p>B</text:p></text:list-item>
        <text:list-item><text:p text:style-name="Extra">C</text:p></text:list-item></text:list></text:list-item></text:list>
        """
        let doc = try read(styles, body)
        let ps = paragraphs(doc)
        #expect(ps.map(\.indentLeft) == [25, 52, 4])
        #expect(ps.map(\.firstLineIndent) == [-12, -16, 0])
        #expect(ps.map(\.list?.level) == [0, 1, 1])
        #expect(ps.dropFirst().first?.tabStops == [WordTabStop(position: 55)])
        let back = try OfficeDocument(data: doc.data()).convertData(to: .odt)
        let content = try root(back, "content.xml")
        let lists = try #require(content.firstChild(localName: "automatic-styles")?.children(localName: "list-style"))
        let labels = lists.flatMap(\.elementChildren).compactMap {
            $0.firstChild(localName: "list-level-properties")?.firstChild(localName: "list-level-label-alignment")
        }
        #expect(labels.contains { $0[attribute: "fo:margin-left"] == "52pt" && $0[attribute: "fo:text-indent"] == "-16pt" })
    }
}
