import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftDOCX

@Suite("Phase 5 Root-Cause Remediation: OMML Parser/Renderer, WordTemplate, WordWriter & Continuous Layout")
struct Phase5RemediationTests {

    @Test("OMMLLaTeXParser terminates in O(N) on leading scripts/arbitrary strings and parses recursive styled commands")
    func latexParserTerminatesOnLeadingScriptsArbitraryFuzzAndRecursiveStyledCommands() {
        let preNodes = OMMLLaTeXParser.parse("_1^2 X")
        #expect(preNodes.count == 1)
        if case let .preSubSuperscript(sub, sup, base) = preNodes[0] {
            #expect(OMMLSerializer.plainText(sub) == "1")
            #expect(OMMLSerializer.plainText(sup) == "2")
            #expect(OMMLSerializer.plainText(base) == "X")
        } else {
            Issue.record("Expected leading _1^2 X to emit .preSubSuperscript, got \(preNodes)")
        }

        let adversarialSamples = [
            "_1", "^2", "_a^b", "__^^", "}&_^\\{", "^^^___}}}",
            "\\mathbf{\\alpha + \\beta}", "\\mathbb{R}^n", "\\mathcal{L}", "\\mathrm{\\Delta x}",
            "\\begin{aligned} a &= b & c &= d \\\\ x &= y & u &= v \\end{aligned}"
        ]
        for sample in adversarialSamples {
            let parsed = OMMLLaTeXParser.parse(sample)
            #expect(!parsed.isEmpty || sample.isEmpty)
        }

        let boldAlpha = OMMLLaTeXParser.parse(#"\mathbf{\alpha}"#)
        #expect(OMMLSerializer.plainText(boldAlpha) == "α")
        #expect(OMMLFormatter.toLaTeX(boldAlpha) == #"\mathbf{\alpha}"#)

        let bbR = OMMLLaTeXParser.parse(#"\mathbb{R}"#)
        #expect(OMMLFormatter.toLaTeX(bbR) == #"\mathbb{R}"#)

        let calL = OMMLLaTeXParser.parse(#"\mathcal{L}"#)
        #expect(OMMLFormatter.toLaTeX(calL) == #"\mathcal{L}"#)

        let rmDelta = OMMLLaTeXParser.parse(#"\mathrm{\Delta x}"#)
        #expect(OMMLSerializer.plainText(rmDelta) == "Δx")
        #expect(OMMLFormatter.toLaTeX(rmDelta).contains(#"\mathrm{"#))

        let multiCol = OMMLLaTeXParser.parse(#"\begin{aligned} a &= b & c &= d \end{aligned}"#)
        let multiPlain = OMMLSerializer.plainText(multiCol)
        #expect(multiPlain.contains("a=b") && multiPlain.contains("c=d") && multiPlain != "a=bc=d")
    }

    @Test("OMML phantom defaults show=true, nested matrices preserve ']]', and renderer draws diagonal strikes & centered delimiters")
    func ommlPhantomShowDefaultNestedMatrixPlainTextDiagonalStrikesAndSymmetricDelimiters() throws {
        let phantXML = """
        <m:oMath xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math">
          <m:phant>
            <m:phantPr><m:zeroWid/></m:phantPr>
            <m:e><m:r><m:t>VISIBLE</m:t></m:r></m:e>
          </m:phant>
        </m:oMath>
        """
        let phantDoc = try XMLTreeParser.parse(Data(phantXML.utf8), partName: "phant.xml")
        let phantNodes = OMMLSerializer.parse(phantDoc.root)
        #expect(phantNodes.count == 1)
        if case let .phantom(opts, base) = phantNodes[0] {
            #expect(opts.show)
            #expect(opts.zeroWidth)
            #expect(OMMLSerializer.plainText(base) == "VISIBLE")
        } else {
            Issue.record("Expected .phantom node")
        }

        let innerM1: OMMLNode = .matrix(rows: [[[.run("1")], [.run("2")]]])
        let innerM2: OMMLNode = .matrix(rows: [[[.run("3")], [.run("4")]]])
        let nestedMatrix: OMMLNode = .matrix(rows: [[[innerM1]], [[innerM2]]])
        let nestedPlain = OMMLSerializer.plainText([nestedMatrix])
        #expect(nestedPlain == "[[1, 2]; [3, 4]]")
        #expect(nestedPlain.hasSuffix("]]"))
        let nestedRowMatrix: OMMLNode = .matrix(rows: [[[innerM1], [innerM2]]])
        #expect(OMMLSerializer.plainText([nestedRowMatrix]) == "[[1, 2], [3, 4]]")

        var mathPkg = OPCPackage()
        mathPkg.addRelationship(from: "/", type: OPCRelationshipTypes.officeDocument, target: "word/document.xml")
        let strikeAndDelimDocXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="\(WordNamespaces.w)" xmlns:m="\(WordSchema.mathNamespace)">
          <w:body>
            <w:p>
              <m:oMathPara><m:oMath>
                <m:borderBox>
                  <m:borderBoxPr><m:strikeBLTR/><m:strikeTLBR/></m:borderBoxPr>
                  <m:e><m:r><m:t>CANCEL</m:t></m:r></m:e>
                </m:borderBox>
                <m:d>
                  <m:dPr><m:begChr m:val="("/><m:endChr m:val=")"/></m:dPr>
                  <m:e>
                    <m:f>
                      <m:num><m:r><m:t>A</m:t></m:r></m:num>
                      <m:den><m:r><m:t>B</m:t></m:r></m:den>
                    </m:f>
                  </m:e>
                </m:d>
              </m:oMath></m:oMathPara>
            </w:p>
            <w:sectPr/>
          </w:body>
        </w:document>
        """
        mathPkg.setBinaryPart(
            "/word/document.xml",
            contentType: WordContentTypes.document,
            data: Data(strikeAndDelimDocXML.utf8)
        )
        let doc = try WordDocument(data: mathPkg.serialize())
        let page = try #require(doc.renderedPages().first)

        let customShapes = page.elements.compactMap { el -> AutoShape? in
            guard case .shape(let sh) = el, sh.customGeometry != nil else { return nil }
            return sh
        }
        let diagonalShapes = customShapes.filter { sh in
            sh.customGeometry?.paths.first?.commands.contains { cmd in
                if case .lineTo = cmd { return true }
                return false
            } == true
        }
        let curvedDelimiters = customShapes.filter { sh in
            sh.customGeometry?.paths.first?.commands.contains { cmd in
                if case .cubicBezTo = cmd { return true }
                return false
            } == true
        }
        #expect(diagonalShapes.count == 2)
        #expect(curvedDelimiters.count == 2)
        let openParen = curvedDelimiters[0]
        let closeParen = curvedDelimiters[1]
        #expect(abs(openParen.frame.y.points - closeParen.frame.y.points) < 0.01)
        #expect(abs(openParen.frame.height.points - closeParen.frame.height.points) < 0.01)
    }

    @Test("WordTemplate skips unclosed '{{', substitutes '{{ NAME }}', and WordWriter prevents ID/header/note collisions")
    func wordTemplateUnclosedBracesWhitespaceTokensAndWriterPreservedIDHeaderNoteHygiene() throws {
        let tplSource = WordDocument(blocks: [
            .paragraph("Broken {{ stray\nand unclosed {{ before {{ NAME }} plus {{ROLE}}!")
        ])
        let tpl = WordTemplate(document: tplSource)
        let discovered = tpl.placeholders()
        #expect(discovered.map(\.name) == ["NAME", "ROLE"])
        #expect(discovered.first?.token == "{{ NAME }}")

        let rendered = tpl.render(["NAME": "Katherine Johnson", "ROLE": "Lead Engineer"])
        #expect(rendered.extractPlainText().contains("Katherine Johnson plus Lead Engineer!"))

        let seedBytes = try Self.makePreservedIDSharedHeaderAndNotesFixture()
        var doc = try WordDocument(data: seedBytes)

        let png = try PNGCodec.encodeRGBA(width: 2, height: 2, rgba: [UInt8](repeating: 120, count: 16))
        let img = WordImage(asset: ImageAsset(data: png, formatHint: .png), width: 24, height: 24, altText: "NewImg")
        doc.blocks.append(.paragraph(WordParagraph(
            content: [.image(img), .text(WordRun("Bookmarked"))],
            bookmarkName: "new_anchor"
        )))
        doc.footnotes.removeAll()

        let outBytes = try doc.data()
        let outPkg = try OPCPackage(data: outBytes)
        let mainXML = String(decoding: try #require(outPkg.partData("/word/document.xml")), as: UTF8.self)

        #expect(mainXML.components(separatedBy: "docPr id=\"40\"").count == 2)
        #expect(mainXML.components(separatedBy: "<w:bookmarkStart w:id=\"25\"").count == 2)
        #expect(mainXML.contains("<w:bookmarkStart w:id=\"26\""))
        #expect(mainXML.contains("docPr id=\"41\"") || mainXML.contains("cNvPr id=\"42\""))

        let rawHdr1 = String(decoding: try #require(outPkg.partData("/word/header1.xml")), as: UTF8.self)
        #expect(rawHdr1.contains("SharedUntouchedCustomAttr"))
        #expect(!outPkg.hasPart("/word/header2.xml"))

        let rawSettings = String(decoding: try #require(outPkg.partData("/word/settings.xml")), as: UTF8.self)
        #expect(!rawSettings.contains("<w:footnotePr"))
        #expect(!rawSettings.contains("<w:footnote "))
    }

    @Test("Continuous 2-column section composes directly below 1-column intro on Page 1")
    func continuousMultiColumnSectionStartsOnSamePageBelowSingleColumnIntro() throws {
        let introSection = WordSection(
            blocks: [
                .paragraph(WordParagraph("Executive Architecture Brief", style: .heading(1))),
                .paragraph("Single-column introduction right at the top of page one.")
            ],
            pageSetup: .letter,
            breakType: .nextPage,
            columnCount: 1
        )
        let twoColSection = WordSection(
            blocks: [
                .paragraph("Column one body paragraph right below the introduction."),
                .paragraph("Second paragraph flowing cleanly within the continuous two-column region.")
            ],
            pageSetup: .letter,
            breakType: .continuous,
            columnCount: 2,
            columnSpacing: 24
        )
        let doc = WordDocument(sections: [introSection, twoColSection])
        let pages = try doc.renderedPages()
        #expect(pages.count == 1)

        let boxes = pages[0].elements.compactMap { el -> TextBox? in
            if case .textBox(let b) = el { return b }
            return nil
        }
        let introBox = try #require(boxes.first { $0.text.plainText.contains("Single-column introduction") })
        let colBox = try #require(boxes.first { $0.text.plainText.contains("Column one body") })
        #expect(introBox.frame.y.points < colBox.frame.y.points)
    }

    private static func makePreservedIDSharedHeaderAndNotesFixture() throws -> Data {
        var pkg = OPCPackage()
        let mainPath = "/word/document.xml"
        pkg.addRelationship(from: "/", type: OPCRelationshipTypes.officeDocument, target: "word/document.xml")
        let hdrRel = pkg.addRelationship(from: mainPath, type: WordRelationshipTypes.header, target: "header1.xml")
        _ = pkg.addRelationship(from: mainPath, type: WordRelationshipTypes.footnotes, target: "footnotes.xml")
        _ = pkg.addRelationship(from: mainPath, type: WordRelationshipTypes.settings, target: "settings.xml")

        let headerXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:hdr xmlns:w="\(WordNamespaces.w)">
          <w:p w:rsidR="00AA11BB"><w:r><w:t>SharedUntouchedCustomAttr</w:t></w:r></w:p>
        </w:hdr>
        """
        pkg.setBinaryPart("/word/header1.xml", contentType: WordContentTypes.header, data: Data(headerXML.utf8))

        let footnotesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:footnotes xmlns:w="\(WordNamespaces.w)">
          <w:footnote w:type="separator" w:id="-1"><w:p/></w:footnote>
          <w:footnote w:id="1"><w:p><w:r><w:t>Initial note</w:t></w:r></w:p></w:footnote>
        </w:footnotes>
        """
        pkg.setBinaryPart("/word/footnotes.xml", contentType: WordContentTypes.footnotes, data: Data(footnotesXML.utf8))

        let settingsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:settings xmlns:w="\(WordNamespaces.w)">
          <w:footnotePr>
            <w:footnote w:id="-1"/>
            <w:footnote w:id="0"/>
          </w:footnotePr>
        </w:settings>
        """
        pkg.setBinaryPart("/word/settings.xml", contentType: WordContentTypes.settings, data: Data(settingsXML.utf8))

        let docXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="\(WordNamespaces.w)" xmlns:r="\(OPCNamespaces.relationships)"
          xmlns:wp="\(WordNamespaces.wp)" xmlns:a="\(OPCNamespaces.drawingML)"
          xmlns:wps="\(WordNamespaces.wps)"
          xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" mc:Ignorable="wps">
          <w:body>
            <w:p>
              <w:r><w:drawing><wp:inline>
                <wp:extent cx="635000" cy="635000"/>
                <wp:docPr id="40" name="PreservedShape"/>
                <w:bookmarkStart w:id="25" w:name="preserved_bm"/>
                <w:bookmarkEnd w:id="25"/>
              </wp:inline></w:drawing></w:r>
              <w:pPr><w:sectPr><w:headerReference w:type="default" r:id="\(hdrRel)"/></w:sectPr></w:pPr>
            </w:p>
            <w:p><w:r><w:t>Section 2 sharing header1</w:t></w:r></w:p>
            <w:sectPr><w:headerReference w:type="default" r:id="\(hdrRel)"/></w:sectPr>
          </w:body>
        </w:document>
        """
        pkg.setBinaryPart(mainPath, contentType: WordContentTypes.document, data: Data(docXML.utf8))
        return try pkg.serialize()
    }
}
