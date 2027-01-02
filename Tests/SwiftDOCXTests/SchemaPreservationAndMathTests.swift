import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftDOCX

@Suite("WordprocessingML ECMA-376 XSD Conformance, Office Math, Style Inheritance & Subtree Preservation")
struct SchemaPreservationAndMathTests {

    // MARK: - 1. <w:r><w:ruby> XSD Conformance & Legacy <w:p><w:ruby> Fallback

    @Test func rubySerializesInsideRunPerXSDAndReadsLegacyDirectParagraphRuby() throws {
        let ruby = WordRuby(base: "東京", phonetic: "とうきょう", phoneticFontSize: 6)
        let doc = WordDocument(blocks: [
            .paragraph(WordParagraph(content: [
                .text(WordRun("拠点: ")),
                .ruby(ruby)
            ]))
        ])
        let bytes = try doc.data()
        let pkg = try OPCPackage(data: bytes)
        let xmlDoc = try XMLTreeParser.parse(#require(try pkg.partData("/word/document.xml", limits: .standard)))

        let p = try #require(xmlDoc.root.firstChild(localName: "body")?.firstChild(localName: "p"))
        // Direct children of <w:p> must not include bare <w:ruby>; <w:ruby> must live inside <w:r>
        #expect(p.firstChild(localName: "ruby") == nil)
        let runs = p.children(localName: "r")
        #expect(runs.contains { $0.firstChild(localName: "ruby") != nil })

        let reopened = try WordDocument(data: bytes)
        #expect(reopened.plainText().contains("拠点: 東京"))
        let inlines = reopened.paragraphs[0].content
        let parsedRuby = inlines.compactMap { item -> WordRuby? in
            if case .ruby(let r) = item { return r }
            return nil
        }
        #expect(parsedRuby == [ruby])

        // Also verify legacy non-conformant <w:p><w:ruby> packages still parse cleanly
        var legacyPkg = pkg
        let legacyDocXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body>
            <w:p>
              <w:ruby>
                <w:rubyPr><w:hps w:val="12"/></w:rubyPr>
                <w:rt><w:r><w:t>おおさか</w:t></w:r></w:rt>
                <w:rubyBase><w:r><w:t>大阪</w:t></w:r></w:rubyBase>
              </w:ruby>
            </w:p>
          </w:body>
        </w:document>
        """
        legacyPkg.setBinaryPart(
            "/word/document.xml",
            contentType: OfficePackageVariant.docx.mainContentType,
            data: Data(legacyDocXML.utf8)
        )
        let legacyOpened = try WordDocument(data: legacyPkg.serialize())
        #expect(legacyOpened.plainText() == "大阪")
    }

    // MARK: - 2. settings.xml CT_FtnEdnSepRef & sectPr Strict XSD Child Sequence

    @Test func settingsFootnoteSeparatorAndSectPrStrictXSDSequence() throws {
        let border = WordBorder(style: .double, width: 1.5, color: "1F4E79", space: 12)
        let doc = WordDocument(
            blocks: [
                .paragraph(WordParagraph(content: [
                    .text(WordRun("Body with note")),
                    .footnoteReference(1),
                    .columnBreak,
                    .text(WordRun("Column 2")),
                    .endnoteReference(1)
                ]))
            ],
            pageSetup: .a4,
            header: [.paragraph("Default Header")],
            footer: [.paragraph("Default Footer")],
            firstPageHeader: [.paragraph("First Header")],
            evenPageHeader: [.paragraph("Even Header")],
            hasDifferentFirstPage: true,
            hasDifferentEvenPages: true,
            columnCount: 2,
            columnSpacing: 24,
            pageNumberStart: 5,
            footnotes: [WordNote(id: 1, blocks: [.paragraph("Footnote text")])],
            endnotes: [WordNote(id: 1, blocks: [.paragraph("Endnote text")])],
            pageBorders: .box(border),
            textDirection: .leftToRightTopToBottom,
            isRightToLeft: true
        )

        let bytes = try doc.data()
        let pkg = try OPCPackage(data: bytes)

        // Check settings.xml: CT_FtnEdnSepRef allows only w:id on <w:footnote> inside <w:footnotePr>, never w:type
        let settingsDoc = try XMLTreeParser.parse(#require(try pkg.partData("/word/settings.xml", limits: .standard)))
        let ftnRefs = settingsDoc.root.firstChild(localName: "footnotePr")?.children(localName: "footnote") ?? []
        #expect(!ftnRefs.isEmpty)
        for ref in ftnRefs {
            #expect(ref.attribute(localName: "type") == nil)
            #expect(ref.attribute(localName: "id") != nil)
        }
        let settingsNames = settingsDoc.root.elementChildren.map(\.localName)
        if let evenIdx = settingsNames.firstIndex(of: "evenAndOddHeaders"),
           let ftnIdx = settingsNames.firstIndex(of: "footnotePr") {
            #expect(evenIdx < ftnIdx)
        }

        // Check sectPr child sequence in document.xml
        let docXML = try XMLTreeParser.parse(#require(try pkg.partData("/word/document.xml", limits: .standard)))
        let sectPr = try #require(docXML.root.firstChild(localName: "body")?.firstChild(localName: "sectPr"))
        let sectNames = sectPr.elementChildren.map(\.localName)
        let sortedNames = WordSchema.sortSectPrChildren(sectPr.elementChildren).map(\.localName)
        #expect(sectNames == sortedNames)

        // Round-trip verification
        let reopened = try WordDocument(data: bytes)
        #expect(reopened.sections[0].pageBorders == .box(border))
        #expect(reopened.sections[0].columnCount == 2)
        #expect(reopened.sections[0].pageNumberStart == 5)
        #expect(reopened.hasDifferentEvenPages)
        #expect(reopened.sections[0].hasDifferentFirstPage)
        #expect(reopened.sections[0].isRightToLeft)
        #expect(reopened.paragraphs[0].content.contains(.columnBreak))
    }

    // MARK: - 3. Office Math (m:oMath & m:oMathPara) & w14:checkbox SDT Namespace Hygiene

    @Test func officeMathInlineDisplayAndCheckboxContentControlRoundTrip() throws {
        let checkboxInfo = WordContentControlInfo(
            id: 77,
            alias: "Agree",
            tag: "agree_box",
            kind: .checkbox(isChecked: true)
        )
        let doc = WordDocument(blocks: [
            .paragraph(WordParagraph(content: [
                .text(WordRun("Inline energy: ")),
                .math(WordMath("E = mc^2", isDisplay: false))
            ])),
            .paragraph(WordParagraph(content: [
                .math(WordMath("∫_0^∞ e^(-x^2) dx = √π / 2", isDisplay: true))
            ])),
            .paragraph(WordParagraph(
                content: [.text(WordRun("☑ Accepted"))],
                contentControl: checkboxInfo
            ))
        ])

        let bytes = try doc.data()
        let pkg = try OPCPackage(data: bytes)
        let docString = try String(decoding: #require(try pkg.partData("/word/document.xml", limits: .standard)), as: UTF8.self)
        #expect(docString.contains("xmlns:m=\"http://schemas.openxmlformats.org/officeDocument/2006/math\""))
        #expect(docString.contains("<m:oMath>"))
        #expect(docString.contains("<m:oMathPara>"))
        #expect(docString.contains("w14:checkbox"))
        #expect(docString.contains("mc:Ignorable="))

        let reopened = try WordDocument(data: bytes)
        #expect(reopened.plainText().contains("E = mc^2"))
        #expect(reopened.plainText().contains("∫_0^∞ e^(-x^2) dx = √π / 2"))
        let controls = reopened.contentControls
        #expect(controls.contains { $0.tag == "agree_box" && $0.kind == .checkbox(isChecked: true) })

        // Render to SVG & PDF to verify math and checkbox layout without warnings
        let pages = try reopened.pages()
        #expect(pages.count == 1)
        let svg = try String(decoding: pages.page(at: 0).export(.svg), as: UTF8.self)
        #expect(svg.contains("mc^2"))
        let pdf = try PDFDrawing.render([pages.page(at: 0)])
        #expect(pdf.starts(with: Data("%PDF-1.4".utf8)))
    }

    // MARK: - 4. Custom Numbering Formats & Multi-Hop basedOn Style Inheritance

    @Test(arguments: [
        (1, "upperRoman", "I"),
        (4, "upperRoman", "IV"),
        (9, "lowerRoman", "ix"),
        (27, "upperLetter", "AA"),
        (1, "decimalZero", "01"),
        (1, "ordinal", "1st"),
        (12, "ordinal", "12th"),
        (23, "ordinal", "23rd"),
        (3, "aiueoFullWidth", "ウ"),
        (2, "iroha", "ﾛ"),
        (24, "japaneseCounting", "二十四"),
        (305, "japaneseCounting", "三百五"),
        (2, "decimalFullWidth", "２")
    ])
    func wordNumberingFormatterCoversInternationalFormats(value: Int, format: String, expected: String) {
        #expect(WordNumberingFormatter.formatNumber(value, format: format) == expected)
    }

    @Test func wingdingsPrivateUseBulletsAndBasedOnStyleChainInheritance() throws {
        #expect(WordNumberingFormatter.bullet("\u{F0B7}", font: nil) == "•")
        #expect(WordNumberingFormatter.bullet("\u{F0A7}", font: nil) == "▪")
        #expect(WordNumberingFormatter.bullet("\u{F0FC}", font: "Wingdings") == "✓")
        #expect(WordNumberingFormatter.bullet("\u{F0FC}", font: "Another font") == "•")

        // Build a package with a 3-hop basedOn style chain: LeafStyle -> MidStyle -> BaseStyle
        let baseDoc = WordDocument(blocks: [.paragraph(WordParagraph("Inherited text", style: .custom("LeafStyle")))])
        var pkg = try OPCPackage(data: baseDoc.data())
        let stylesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:style w:type="paragraph" w:styleId="BaseStyle">
            <w:name w:val="Base Style"/>
            <w:pPr><w:jc w:val="center"/></w:pPr>
            <w:rPr><w:sz w:val="36"/><w:color w:val="1F4E79"/></w:rPr>
          </w:style>
          <w:style w:type="paragraph" w:styleId="MidStyle">
            <w:name w:val="Mid Style"/>
            <w:basedOn w:val="BaseStyle"/>
            <w:rPr><w:b/></w:rPr>
          </w:style>
          <w:style w:type="paragraph" w:styleId="LeafStyle">
            <w:name w:val="Leaf Style"/>
            <w:basedOn w:val="MidStyle"/>
            <w:rPr><w:i/></w:rPr>
          </w:style>
        </w:styles>
        """
        pkg.setBinaryPart(
            "/word/styles.xml",
            contentType: "application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml",
            data: Data(stylesXML.utf8)
        )

        let loaded = try WordDocument(data: pkg.serialize())
        let chain = loaded.resolvedStyles.styleChain(startingAt: "LeafStyle")
        #expect(chain.map(\.styleID) == ["BaseStyle", "MidStyle", "LeafStyle"])
        let svg = try String(decoding: loaded.pages().page(at: 0).export(.svg), as: UTF8.self)
        #expect(svg.contains("1F4E79") || svg.contains("#1F4E79") || svg.contains("Inherited text"))
    }

    // MARK: - 5. Preserved OOXML Subtrees, WrapPolygon, Template Variants & TOC Bookmarks

    @Test func preservedElementWrapPolygonTemplateVariantAndTOCRoundTrip() throws {
        let png = try PNGCodec.encodeRGBA(width: 2, height: 2, rgba: [UInt8](repeating: 200, count: 16))
        let asset = ImageAsset(data: png, formatHint: .png, suggestedFileName: "icon.png")
        var img = WordImage(
            image: asset,
            width: 48,
            height: 48,
            altText: "Icon",
            placement: .floating(horizontalOffset: 12, verticalOffset: 18, wrap: .tight)
        )
        let poly = SwiftOfficeCore.XMLElement(
            "wp:wrapPolygon",
            attributes: [XMLAttribute("edited", "0")],
            children: [
                .element(SwiftOfficeCore.XMLElement("wp:start", [("x", "0"), ("y", "0")])),
                .element(SwiftOfficeCore.XMLElement("wp:lineTo", [("x", "21600"), ("y", "0")])),
                .element(SwiftOfficeCore.XMLElement("wp:lineTo", [("x", "21600"), ("y", "21600")])),
                .element(SwiftOfficeCore.XMLElement("wp:lineTo", [("x", "0"), ("y", "21600")])),
                .element(SwiftOfficeCore.XMLElement("wp:lineTo", [("x", "0"), ("y", "0")]))
            ]
        )
        img.preservedWrapPolygon = poly

        let customSubtree = WordPreservedElement(
            elementName: "customXml",
            plainText: "CustomTagPayload",
            xml: SwiftOfficeCore.XMLElement(
                "w:customXml",
                attributes: [XMLAttribute("w:element", "spec")],
                children: [
                    .element(SwiftOfficeCore.XMLElement("w:p", children: [
                        .element(SwiftOfficeCore.XMLElement("w:r", children: [
                            .element(SwiftOfficeCore.XMLElement("w:t", children: [.text("CustomTagPayload")]))
                        ]))
                    ]))
                ]
            )
        )

        let doc = WordDocument(
            blocks: [
                .paragraph(WordParagraph(content: [.field(.toc(maxLevel: 2))])),
                .heading("Chapter One", level: 1),
                .paragraph(WordParagraph(content: [.image(img)])),
                .preserved(customSubtree),
                .heading("Chapter Two", level: 2)
            ],
            variant: .dotx
        )

        let saved = try doc.data()
        let pkg = try OPCPackage(data: saved)
        #expect(try pkg.officeVariant() == .dotx)
        let rawDocXML = try String(decoding: #require(try pkg.partData("/word/document.xml", limits: .standard)), as: UTF8.self)
        #expect(rawDocXML.contains("wp:wrapPolygon"))
        #expect(rawDocXML.contains("_Toc"))
        #expect(rawDocXML.contains("w:customXml"))

        let reopened = try WordDocument(data: saved)
        #expect(reopened.variant == OfficePackageVariant.dotx)
        #expect(reopened.plainText().contains("CustomTagPayload"))
        let headings = reopened.paragraphs.filter {
            if case .heading = $0.style { return true }
            return false
        }
        #expect(headings.count == 2)
    }
}
