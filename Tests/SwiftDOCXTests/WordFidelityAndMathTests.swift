import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftDOCX

@Suite("Word fidelity and template patching")
struct WordFidelityTests {

    private static func makeSurgicalTemplateFixture() throws -> Data {
        var pkg = OPCPackage()
        let mainPath = "/word/document.xml"
        pkg.addRelationship(from: "/", type: OPCRelationshipTypes.officeDocument, target: "word/document.xml")
        let hdrRel = pkg.addRelationship(from: mainPath, type: WordRelationshipTypes.header, target: "header1.xml")
        _ = pkg.addRelationship(from: mainPath, type: WordRelationshipTypes.footnotes, target: "footnotes.xml")

        let headerXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:hdr xmlns:w="\(WordNamespaces.w)">
          <w:p>
            <w:r><w:t xml:space="preserve">Header {{HDR}} Page </w:t></w:r>
            <w:r><w:fldChar w:fldCharType="begin"/></w:r>
            <w:r><w:instrText xml:space="preserve"> PAGE </w:instrText></w:r>
            <w:r><w:fldChar w:fldCharType="separate"/></w:r>
            <w:r><w:t>1</w:t></w:r>
            <w:r><w:fldChar w:fldCharType="end"/></w:r>
          </w:p>
        </w:hdr>
        """
        pkg.setBinaryPart("/word/header1.xml", contentType: WordContentTypes.header, data: Data(headerXML.utf8))

        let footnotesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:footnotes xmlns:w="\(WordNamespaces.w)">
          <w:footnote w:id="1"><w:p><w:r><w:t>Note: {{NOTE}}</w:t></w:r></w:p></w:footnote>
        </w:footnotes>
        """
        pkg.setBinaryPart("/word/footnotes.xml", contentType: WordContentTypes.footnotes, data: Data(footnotesXML.utf8))

        let docXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="\(WordNamespaces.w)" xmlns:r="\(OPCNamespaces.relationships)"
          xmlns:wp="\(WordNamespaces.wp)" xmlns:a="\(OPCNamespaces.drawingML)"
          xmlns:wps="\(WordNamespaces.wps)"
          xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"
          xmlns:v="urn:schemas-microsoft-com:vml" mc:Ignorable="wps">
          <w:body>
            <w:p>
              <w:r><w:fldChar w:fldCharType="begin"/></w:r>
              <w:r><w:instrText xml:space="preserve"> MERGEFIELD "{{NAME}}" </w:instrText></w:r>
              <w:r><w:fldChar w:fldCharType="separate"/></w:r>
              <w:r><w:t>cached</w:t></w:r>
              <w:r><w:fldChar w:fldCharType="end"/></w:r>
              <w:r><w:rPr><w:b/></w:rPr><w:t xml:space="preserve"> Hello {{</w:t></w:r>
              <w:r><w:rPr><w:b/></w:rPr><w:t>NAME}}!</w:t></w:r>
              <w:r><w:footnoteReference w:id="1"/></w:r>
              <w:pPr><w:sectPr><w:headerReference w:type="default" r:id="\(hdrRel)"/></w:sectPr></w:pPr>
            </w:p>
            <w:p>
              <mc:AlternateContent>
                <mc:Choice Requires="wps">
                  <w:r><w:drawing><wp:inline>
                    <wp:extent cx="1270000" cy="635000"/>
                    <wp:docPr id="1" name="Shape 1"/>
                    <a:graphic><a:graphicData uri="\(WordNamespaces.wps)">
                      <wps:wsp><wps:spPr><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></wps:spPr>
                        <wps:txbx><w:txbxContent><w:p><w:r><w:t>Box: {{BOX}}</w:t></w:r></w:p></w:txbxContent></wps:txbx>
                        <wps:bodyPr/></wps:wsp>
                    </a:graphicData></a:graphic>
                  </wp:inline></w:drawing></w:r>
                </mc:Choice>
                <mc:Fallback>
                  <w:r><w:pict><v:shape><v:textbox>
                    <w:txbxContent><w:p><w:r><w:t>Box: {{BOX}}</w:t></w:r></w:p></w:txbxContent>
                  </v:textbox></v:shape></w:pict></w:r>
                </mc:Fallback>
              </mc:AlternateContent>
            </w:p>
            <w:sectPr><w:headerReference w:type="default" r:id="\(hdrRel)"/></w:sectPr>
          </w:body>
        </w:document>
        """
        pkg.setBinaryPart(mainPath, contentType: WordContentTypes.document, data: Data(docXML.utf8))
        return try pkg.serialize()
    }

    @Test func templateSurgicalPatchingHandlesDrawingsAlternateContentSharedHeadersFieldsAndNewlinesTabs() throws {
        var rendered = try WordDocument(data: Self.makeSurgicalTemplateFixture())
        #expect(Set(rendered.placeholders()) == ["{{HDR}}", "{{NAME}}", "{{BOX}}", "{{NOTE}}"])
        rendered.replaceText([
            "{{HDR}}": "{{HDR}}-Once",
            "{{NAME}}": "Ada\nLovelace",
            "{{BOX}}": "R1\nR2\tCol2",
            "{{NOTE}}": "Verified"
        ])
        let outBytes = try rendered.data()
        let outPkg = try OPCPackage(data: outBytes)

        let rawHdr = String(decoding: try #require(outPkg.partData("/word/header1.xml")), as: UTF8.self)
        #expect(rawHdr.contains("Header {{HDR}}-Once Page "))
        #expect(!rawHdr.contains("{{HDR}}-Once-Once"))
        #expect(rawHdr.contains("<w:instrText xml:space=\"preserve\"> PAGE </w:instrText>"))

        let rawMain = String(decoding: try #require(outPkg.partData("/word/document.xml")), as: UTF8.self)
        #expect(rawMain.contains("MERGEFIELD &quot;{{NAME}}&quot;") || rawMain.contains("MERGEFIELD \"{{NAME}}\""))
        #expect(rawMain.contains("<w:br"))
        #expect(rawMain.contains("<w:tab"))
        #expect(rawMain.components(separatedBy: "Box: R1").count == 3)

        let reopened = try WordDocument(data: outBytes)
        #expect(reopened.sections.count == 2)
        #expect(reopened.sections[0].header == rendered.sections[0].header)
        #expect(reopened.sections[1].header == rendered.sections[1].header)
        #expect(reopened.plainText().contains("Ada\nLovelace"))
        #expect(reopened.footnotes.first?.plainText == "Note: Verified")
    }

    /// Text copied from Word has a vertical tab where a line ends.
    @Test(arguments: ["\n", "\r\n", "\u{B}", "\u{C}", "\u{2028}", "\u{85}"])
    func lineEndsInReplacementsBecomeBreaks(lineEnd: String) throws {
        var document = try WordDocument(data: WordDocument(blocks: [.paragraph("Dear {{NAME}}")]).data())
        document.replaceText(["{{NAME}}": "A\(lineEnd)B"])
        let package = try OPCPackage(data: document.data())
        let xml = String(decoding: try #require(package.partData("/word/document.xml")), as: UTF8.self)
        #expect(xml.contains("<w:br/>") && xml.contains("B</w:t>"))
    }

    @Test func paragraphWithOwnTextAndAlternateContentTextboxReplacesBoth() throws {
        var pkg = OPCPackage()
        let mainPath = "/word/document.xml"
        pkg.addRelationship(from: "/", type: OPCRelationshipTypes.officeDocument, target: "word/document.xml")
        let docXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="\(WordNamespaces.w)" xmlns:wp="\(WordNamespaces.wp)"
          xmlns:a="\(OPCNamespaces.drawingML)" xmlns:wps="\(WordNamespaces.wps)"
          xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"
          xmlns:v="urn:schemas-microsoft-com:vml" mc:Ignorable="wps">
          <w:body>
            <w:p>
              <w:r><w:t xml:space="preserve">Lead {{TOKEN}} </w:t></w:r>
              <mc:AlternateContent>
                <mc:Choice Requires="wps">
                  <w:r><w:drawing><wp:inline>
                    <wp:extent cx="1270000" cy="635000"/>
                    <wp:docPr id="1" name="Shape 1"/>
                    <a:graphic><a:graphicData uri="\(WordNamespaces.wps)">
                      <wps:wsp><wps:spPr><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></wps:spPr>
                        <wps:txbx><w:txbxContent><w:p><w:r><w:t>Choice {{TOKEN}}</w:t></w:r></w:p></w:txbxContent></wps:txbx>
                        <wps:bodyPr/></wps:wsp>
                    </a:graphicData></a:graphic>
                  </wp:inline></w:drawing></w:r>
                </mc:Choice>
                <mc:Fallback>
                  <w:r><w:pict><v:shape><v:textbox>
                    <w:txbxContent><w:p><w:r><w:t>Fallback {{TOKEN}}</w:t></w:r></w:p></w:txbxContent>
                  </v:textbox></v:shape></w:pict></w:r>
                </mc:Fallback>
              </mc:AlternateContent>
              <w:r><w:t xml:space="preserve"> Tail {{TOKEN}}</w:t></w:r>
            </w:p>
            <w:sectPr/>
          </w:body>
        </w:document>
        """
        pkg.setBinaryPart(mainPath, contentType: WordContentTypes.document, data: Data(docXML.utf8))
        var doc = try WordDocument(data: try pkg.serialize())
        doc.replaceText(["{{TOKEN}}": "REPLACED"])
        let outPkg = try OPCPackage(data: try doc.data())
        let rawMain = String(decoding: try #require(outPkg.partData(mainPath)), as: UTF8.self)
        #expect(!rawMain.contains("{{TOKEN}}"))
        #expect(rawMain.contains("Lead REPLACED "))
        #expect(rawMain.contains("Choice REPLACED"))
        #expect(rawMain.contains("Fallback REPLACED"))
        #expect(rawMain.contains(" Tail REPLACED"))
    }

    @Test func multiSectionSectPrAttachesToLastParagraphAndNeverMultipliesBlankParagraphs() throws {
        var s1 = WordSection(blocks: [.paragraph("Section 1 text")], pageSetup: .letter)
        s1.hasDifferentFirstPage = false
        let s2 = WordSection(
            blocks: [.table(WordTable([["A", "B"], ["1", "2"]]))],
            pageSetup: .a4,
            breakType: .nextPage
        )
        let s3 = WordSection(blocks: [], pageSetup: .letterLandscape, breakType: .continuous)
        let s4 = WordSection(blocks: [.paragraph("Section 4 end")], pageSetup: .letter, breakType: .oddPage)

        let doc = WordDocument(sections: [s1, s2, s3, s4])
        let data1 = try doc.data()
        let pkg1 = try OPCPackage(data: data1)
        let root1 = try #require(pkg1.xmlPart("/word/document.xml")?.root)
        let bodyChildren = try #require(root1.firstChild(localName: "body")).elementChildren

        #expect(bodyChildren[0].localName == "p")
        let s1SectPr = try #require(bodyChildren[0].firstChild(localName: "pPr")?.firstChild(localName: "sectPr"))
        #expect(s1SectPr.firstChild(localName: "titlePg") == nil)

        let doc1 = try WordDocument(data: data1)
        #expect(doc1.sections.map { $0.blocks.count } == [1, 1, 0, 1])

        var edited = doc1
        edited.sections[3].blocks.append(.paragraph("Appended"))
        let doc2 = try WordDocument(data: edited.data())
        #expect(doc2.sections.map { $0.blocks.count } == [1, 1, 0, 2])
    }

    @Test func namespaceScopedRelationshipRemappingIgnoresNonRelationshipAttributes() throws {
        var pkg = OPCPackage()
        let mainPath = "/word/document.xml"
        pkg.addRelationship(from: "/", type: OPCRelationshipTypes.officeDocument, target: "word/document.xml")
        pkg.setBinaryPart("/word/customXml/item1.xml", contentType: "application/xml", data: Data("<x/>".utf8))
        let oldRelID = pkg.addRelationship(
            from: mainPath,
            type: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/customXml",
            target: "customXml/item1.xml"
        )
        _ = pkg.addRelationship(
            from: mainPath,
            type: OPCRelationshipTypes.hyperlink,
            target: "https://example.com",
            isExternal: true
        )
        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="\(WordNamespaces.w)" xmlns:r="\(OPCNamespaces.relationships)">
          <w:body>
            <w:bookmarkEnd w:id="\(oldRelID)"/>
            <w:altChunk w:name="nonRelVal" w:val="\(oldRelID)" r:id="\(oldRelID)"/>
          </w:body>
        </w:document>
        """
        pkg.setBinaryPart(mainPath, contentType: WordContentTypes.document, data: Data(xml.utf8))

        var doc = try WordDocument(data: pkg.serialize())
        doc.append(.paragraph(WordParagraph(content: [.text(WordRun("Link", hyperlink: "https://swift.org"))])))
        let savedPkg = try OPCPackage(data: doc.data())
        let savedXML = String(decoding: try #require(savedPkg.partData(mainPath)), as: UTF8.self)
        #expect(savedXML.contains("w:name=\"nonRelVal\" w:val=\"\(oldRelID)\""))
    }

    @Test func textDirectionNormalizesLegacyLrBtAndTitlePgRespectsExplicitZero() throws {
        var pkg = OPCPackage()
        let mainPath = "/word/document.xml"
        pkg.addRelationship(from: "/", type: OPCRelationshipTypes.officeDocument, target: "word/document.xml")
        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="\(WordNamespaces.w)">
          <w:body>
            <w:p><w:r><w:t>Vertical</w:t></w:r></w:p>
            <w:sectPr>
              <w:titlePg w:val="0"/>
              <w:textDirection w:val="lrBt"/>
            </w:sectPr>
          </w:body>
        </w:document>
        """
        pkg.setBinaryPart(mainPath, contentType: WordContentTypes.document, data: Data(xml.utf8))

        var doc = try WordDocument(data: pkg.serialize())
        #expect(doc.sections[0].hasDifferentFirstPage == false)
        #expect(doc.sections[0].textDirection == .bottomToTopLeftToRight)

        doc.append(.paragraph("Force write"))
        let savedPkg = try OPCPackage(data: doc.data())
        let savedXML = String(decoding: try #require(savedPkg.partData(mainPath)), as: UTF8.self)
        #expect(savedXML.contains("w:val=\"btLr\""))
        #expect(!savedXML.contains("lrBt"))
        #expect(try WordDocument(data: doc.data()).sections[0].hasDifferentFirstPage == false)
    }

    @Test func combinedExternalAndAnchorHyperlinkPreservesFragmentAcrossFormats() throws {
        let target = "https://example.com/guide#Section2"
        let doc = WordDocument(blocks: [
            .paragraph(WordParagraph(content: [.text(WordRun("Jump", hyperlink: target))]))
        ])
        let bytes = try doc.data()
        let pkg = try OPCPackage(data: bytes)
        let mainRoot = try #require(pkg.xmlPart("/word/document.xml")?.root)
        let hlink = try #require(mainRoot.firstDescendant(localName: "hyperlink"))
        #expect(hlink.attribute(localName: "anchor") == "Section2")
        let relID = try #require(hlink.attribute(localName: "id"))
        let rel = try #require(pkg.relationships(for: "/word/document.xml").first { $0.id == relID })
        #expect(rel.target == "https://example.com/guide")

        let reopened = try WordDocument(data: bytes)
        if case .text(let run) = reopened.paragraphs[0].content.first {
            #expect(run.hyperlink == target)
        } else {
            Issue.record("Expected linked WordRun")
        }
        #expect(try reopened.html().contains("href=\"https://example.com/guide#Section2\""))
        #expect(reopened.markdown().contains("[Jump](https://example.com/guide#Section2)"))
    }

    @Test func floatingAnchorPlacementRoundTripsAndRendersOnWordShapeAndWordChart() throws {
        let shape = WordShape(
            geometry: .roundedRectangle,
            width: 140,
            height: 60,
            textBlocks: [.paragraph("Callout")],
            altText: "Floating Box",
            placement: .floating(horizontalOffset: 48, verticalOffset: 32, wrap: .behindText),
            horizontalAnchor: .page,
            verticalAnchor: .margin
        )
        let chartModel = OfficeChart(
            .barClustered,
            title: "Sales",
            categories: ["Q1", "Q2"],
            series: [ChartSeries(name: "2026", values: [12, 19])]
        )
        let chart = WordChart(
            chartModel,
            width: 240,
            height: 150,
            altText: "Sales Chart",
            placement: .floating(horizontalOffset: 72, verticalOffset: 40, wrap: .square),
            horizontalAnchor: .column,
            verticalAnchor: .paragraph
        )

        let doc = WordDocument(blocks: [
            .paragraph(WordParagraph(content: [.text(WordRun("Anchor host")), .shape(shape), .chart(chart)]))
        ])
        let bytes = try doc.data()
        let pkg = try OPCPackage(data: bytes)
        let rawXML = String(decoding: try #require(pkg.partData("/word/document.xml")), as: UTF8.self)
        #expect(rawXML.contains("<wp:anchor"))
        #expect(rawXML.contains("behindDoc=\"1\""))
        #expect(rawXML.contains("<wp:wrapSquare"))

        let reopened = try WordDocument(data: bytes)
        let inlines = reopened.paragraphs[0].content
        let parsedShape = try #require(inlines.compactMap { item -> WordShape? in
            if case .shape(let s) = item { return s }
            return nil
        }.first)
        let parsedChart = try #require(inlines.compactMap { item -> WordChart? in
            if case .chart(let c) = item { return c }
            return nil
        }.first)
        #expect(parsedShape.placement == shape.placement)
        #expect(parsedShape.horizontalAnchor == .page)
        #expect(parsedShape.verticalAnchor == .margin)
        #expect(parsedChart.placement == chart.placement)
        #expect(try !reopened.allPages()[0].elements.isEmpty)
    }

    @Test func multiParagraphAndMultiRunCommentSpansRoundTripLosslessly() throws {
        let emptyMiddle = WordParagraph(content: [], commentIDs: [42])
        let p3 = WordParagraph(content: [
            .text(WordRun("spanned end", commentIDs: [42])),
            .commentReference(42),
            .text(WordRun(" suffix"))
        ])
        let p1 = WordParagraph(content: [
            .text(WordRun("Prefix ")),
            .text(WordRun("spanned first", commentIDs: [42]))
        ])
        let doc = WordDocument(
            blocks: [.paragraph(p1), .paragraph(emptyMiddle), .paragraph(p3)],
            comments: [WordComment(id: 42, author: "Reviewer", text: "Multi-paragraph note")]
        )

        let bytes = try doc.data()
        let pkg = try OPCPackage(data: bytes)
        let rawXML = String(decoding: try #require(pkg.partData("/word/document.xml")), as: UTF8.self)
        #expect(rawXML.components(separatedBy: "commentRangeStart").count == 2)
        #expect(rawXML.components(separatedBy: "commentRangeEnd").count == 2)

        let reopened = try WordDocument(data: bytes)
        #expect(reopened.paragraphs.count == 3)
        #expect(reopened.paragraphs[1].commentIDs == [42])
        if case .text(let firstEndRun) = reopened.paragraphs[2].content.first {
            #expect(firstEndRun.commentIDs == [42])
        } else {
            Issue.record("Expected spanned run in paragraph 3")
        }
    }
}

@Suite("Numbering Continuation, Table Styles, Font Slots, Ruby Baseline & Link Security")
struct WordStylingLayoutAndSecurityTests {

    @Test func numberedListContinuesWithoutUnwantedStartOverrideAndSupportsExplicitRestart() throws {
        let restarted = WordListItem(kind: .numbered, level: 0, restartsNumbering: true, startAt: 1)
        let doc = WordDocument(blocks: [
            .listItem("First", kind: .numbered, level: 0),
            .listItem("Second", kind: .numbered, level: 0),
            .listItem("Third", kind: .numbered, level: 0),
            .paragraph(WordParagraph("RestartedFirst", list: restarted)),
            .listItem("RestartedSecond", kind: .numbered, level: 0)
        ])

        let bytes = try doc.data()
        let pkg = try OPCPackage(data: bytes)
        let numXML = String(decoding: try #require(pkg.partData("/word/numbering.xml")), as: UTF8.self)
        #expect(numXML.components(separatedBy: "startOverride").count == 2)

        let plain = doc.plainText(options: PlainTextOptions(includesListMarkers: true))
        #expect(plain.contains("1. First"))
        #expect(plain.contains("2. Second"))
        #expect(plain.contains("3. Third"))
        #expect(plain.contains("1. RestartedFirst"))
        #expect(plain.contains("2. RestartedSecond"))

        let md = doc.markdown()
        #expect(md.contains("1. First") && md.contains("2. Second") && md.contains("3. Third"))

        let reopened = try WordDocument(data: bytes)
        #expect(reopened.paragraphs[0].list?.restartsNumbering == false)
        #expect(reopened.paragraphs[1].list?.restartsNumbering == false)
        #expect(reopened.paragraphs[3].list?.restartsNumbering == true)
    }

    @Test func tableStylesCascadeBorderlessTablesDrawZeroBordersAndTableFootnotesRender() throws {
        var pkg = OPCPackage()
        let mainPath = "/word/document.xml"
        pkg.addRelationship(from: "/", type: OPCRelationshipTypes.officeDocument, target: "word/document.xml")
        _ = pkg.addRelationship(from: mainPath, type: WordRelationshipTypes.styles, target: "styles.xml")
        _ = pkg.addRelationship(from: mainPath, type: WordRelationshipTypes.footnotes, target: "footnotes.xml")

        let stylesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="\(WordNamespaces.w)">
          <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style>
          <w:style w:type="table" w:styleId="CorpTable">
            <w:name w:val="Corp Table"/>
            <w:tblPr><w:tblBorders>
              <w:top w:val="single" w:sz="8" w:color="1F4E79"/>
              <w:bottom w:val="single" w:sz="8" w:color="1F4E79"/>
            </w:tblBorders></w:tblPr>
            <w:tblStylePr w:type="firstRow">
              <w:rPr><w:b/><w:color w:val="FFFFFF"/></w:rPr>
              <w:tcPr><w:shd w:val="clear" w:fill="1F4E79"/></w:tcPr>
            </w:tblStylePr>
            <w:tblStylePr w:type="band1Horz">
              <w:tcPr><w:shd w:val="clear" w:fill="D9E2F3"/></w:tcPr>
            </w:tblStylePr>
          </w:style>
        </w:styles>
        """
        pkg.setBinaryPart("/word/styles.xml", contentType: WordContentTypes.styles, data: Data(stylesXML.utf8))
        let fnXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:footnotes xmlns:w="\(WordNamespaces.w)">
          <w:footnote w:id="1"><w:p><w:r><w:t>CellFootnoteBody</w:t></w:r></w:p></w:footnote>
        </w:footnotes>
        """
        pkg.setBinaryPart("/word/footnotes.xml", contentType: WordContentTypes.footnotes, data: Data(fnXML.utf8))
        let mainXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="\(WordNamespaces.w)">
          <w:body>
            <w:tbl>
              <w:tblPr><w:tblStyle w:val="CorpTable"/><w:tblLook w:firstRow="1" w:noHBand="0"/></w:tblPr>
              <w:tblGrid><w:gridCol w:w="4320"/></w:tblGrid>
              <w:tr><w:tc><w:p><w:r><w:t>Header</w:t></w:r></w:p></w:tc></w:tr>
              <w:tr><w:tc><w:p><w:r><w:t>Row1</w:t></w:r><w:r><w:footnoteReference w:id="1"/></w:r></w:p></w:tc></w:tr>
            </w:tbl>
            <w:sectPr/>
          </w:body>
        </w:document>
        """
        pkg.setBinaryPart(mainPath, contentType: WordContentTypes.document, data: Data(mainXML.utf8))

        let styledDoc = try WordDocument(data: pkg.serialize())
        let svg = try String(decoding: styledDoc.pages().page(at: 0).export(.svg), as: UTF8.self)
        #expect(svg.contains("1F4E79") || svg.contains("1f4e79"))
        #expect(svg.contains("D9E2F3") || svg.contains("d9e2f3"))
        #expect(svg.contains("CellFootnoteBody"))

        let borderless = WordDocument(blocks: [
            .table(WordTable(rows: [WordTableRow(cells: [WordTableCell("Plain")])], hasBorders: false))
        ])
        let borderlessReopened = try WordDocument(data: borderless.data())
        #expect(borderlessReopened.tables[0].hasBorders == false)
        let borderlessPages = try borderlessReopened.allPages()
        let hasStrokes = borderlessPages[0].elements.contains { elem in
            switch elem {
            case .connector:
                return true
            case .shape(let s):
                return s.stroke != nil
            default:
                return false
            }
        }
        #expect(!hasStrokes)
    }

    @Test func partialRunFontsPreserveScriptInheritanceAndRubyAlignsOnLineBaseline() throws {
        var pkg = OPCPackage()
        let mainPath = "/word/document.xml"
        pkg.addRelationship(from: "/", type: OPCRelationshipTypes.officeDocument, target: "word/document.xml")
        _ = pkg.addRelationship(from: mainPath, type: WordRelationshipTypes.styles, target: "styles.xml")
        let stylesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="\(WordNamespaces.w)">
          <w:style w:type="paragraph" w:default="1" w:styleId="Normal">
            <w:name w:val="Normal"/>
            <w:rPr><w:rFonts w:ascii="Georgia" w:hAnsi="Georgia"/></w:rPr>
          </w:style>
        </w:styles>
        """
        pkg.setBinaryPart("/word/styles.xml", contentType: WordContentTypes.styles, data: Data(stylesXML.utf8))
        let docXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="\(WordNamespaces.w)">
          <w:body>
            <w:p><w:r><w:rPr><w:rFonts w:eastAsia="Yu Mincho"/></w:rPr><w:t>日本語</w:t></w:r></w:p>
            <w:sectPr/>
          </w:body>
        </w:document>
        """
        pkg.setBinaryPart(mainPath, contentType: WordContentTypes.document, data: Data(docXML.utf8))

        var fontDoc = try WordDocument(data: pkg.serialize())
        if case .text(let run) = fontDoc.paragraphs[0].content.first {
            #expect(run.format.fontName == nil)
            #expect(run.format.eastAsianFontName == "Yu Mincho")
            #expect(run.format.fontSlots.ascii == nil)
        } else {
            Issue.record("Expected partial-font WordRun")
        }
        fontDoc.append(.paragraph("Trigger rewrite"))
        let savedPkg = try OPCPackage(data: fontDoc.data())
        let savedXML = String(decoding: try #require(savedPkg.partData(mainPath)), as: UTF8.self)
        #expect(savedXML.contains("w:eastAsia=\"Yu Mincho\""))
        #expect(!savedXML.contains("w:ascii=\"Yu Mincho\""))

        let rubyDoc = WordDocument(blocks: [
            .paragraph(WordParagraph(content: [
                .text(WordRun("前文")),
                .ruby(WordRuby(base: "東京", phonetic: "とうきょう")),
                .text(WordRun("後文"))
            ]))
        ])
        let rubyPage = try #require(rubyDoc.allPages().first)
        let boxes = rubyPage.elements.compactMap { el -> TextBox? in
            if case .textBox(let b) = el { return b }
            return nil
        }
        let prefixBox = try #require(boxes.first { $0.text.plainText == "前文" })
        let baseBox = try #require(boxes.first { $0.text.plainText == "東京" })
        let rtBox = try #require(boxes.first { $0.text.plainText == "とうきょう" })
        let suffixBox = try #require(boxes.first { $0.text.plainText == "後文" })

        let prefixBottom = prefixBox.frame.y.points + prefixBox.frame.height.points
        let baseBottom = baseBox.frame.y.points + baseBox.frame.height.points
        let suffixBottom = suffixBox.frame.y.points + suffixBox.frame.height.points
        #expect(abs(prefixBottom - baseBottom) < 0.05)
        #expect(abs(suffixBottom - baseBottom) < 0.05)
        #expect(rtBox.frame.y.points + rtBox.frame.height.points <= baseBox.frame.y.points + 0.05)
    }

    @Test func unsafeSchemesAndUNCPathsBlockedInValidatorHTMLAndMarkdown() throws {
        let unsafeLinks = [
            #"\\attacker.local\share\payload.docx"#,
            "//attacker.local/share/payload",
            "file:///etc/passwd",
            "smb://fileserver/secret",
            "javascript:alert(1)",
            "vbscript:msgbox(1)",
            "data:text/html,<script>alert(1)</script>",
            "ms-msdt:/id%20PCWDiagnostic"
        ]
        let runs = unsafeLinks.enumerated().map { idx, url in
            WordInline.text(WordRun("Bad\(idx)", hyperlink: url))
        } + [.text(WordRun("Good", hyperlink: "https://swift.org"))]

        let doc = WordDocument(blocks: [.paragraph(WordParagraph(content: runs))])
        let report = doc.validate()
        let unsafeIssues = report.issues.filter { $0.code == "DOCX_UNSAFE_HYPERLINK" }
        #expect(unsafeIssues.count == unsafeLinks.count)

        let html = try doc.html()
        let md = doc.markdown()
        #expect(html.contains("href=\"https://swift.org\""))
        #expect(!html.contains("attacker.local"))
        #expect(!html.contains("javascript:"))
        #expect(!html.contains("file:"))
        #expect(md.contains("[Good](https://swift.org)"))
        #expect(!md.contains("attacker.local"))
    }
}

@Suite("19-Construct OMML Engine, LaTeX Parser, 2D Visual Math & @WordBlockBuilder DSL")
struct WordOMMLMathAndBuilderDSLTests {

    @Test func all19OMMLConstructsRoundTripXMLToLaTeXAndMathML() throws {
        let r = { (s: String) -> [OMMLNode] in [.run(s)] }
        let nodes: [OMMLNode] = [
            .run(text: "f", style: OMMLRunStyle(isBold: true, script: "fraktur", styleCode: "b")),
            .fraction(numerator: r("a"), denominator: r("b"), type: .bar),
            .fraction(numerator: r("n"), denominator: r("k"), type: .noBar),
            .delimiter(
                open: "(",
                close: ")",
                separator: "|",
                elements: [[.fraction(numerator: r("m"), denominator: r("j"), type: .noBar)]]
            ),
            .fraction(numerator: r("c"), denominator: r("d"), type: .linear),
            .fraction(numerator: r("e"), denominator: r("g"), type: .skewed),
            .superscript(base: r("x"), sup: r("2")),
            .subscriptNode(base: r("y"), sub: r("i")),
            .subSuperscript(base: r("z"), sub: r("0"), sup: r("n")),
            .preSubSuperscript(sub: r("1"), sup: r("2"), base: r("H")),
            .radical(degree: nil, radicand: r("x")),
            .radical(degree: r("3"), radicand: r("y")),
            .nary(symbol: "∑", sub: r("k=1"), sup: r("n"), body: r("k"), limitLocation: .underOver),
            .delimiter(open: "{", close: "}", separator: "|", elements: [r("p"), r("q")]),
            .matrix(rows: [[r("1"), r("0")], [r("0"), r("1")]]),
            .equationArray(equations: [r("x&=1"), r("y&=2")]),
            .functionApply(name: r("sin"), argument: r("θ")),
            .limitLower(base: r("lim"), limit: r("x→0")),
            .limitUpper(base: r("max"), limit: r("N")),
            .accent(character: "\u{0302}", base: r("v")),
            .bar(position: .top, base: r("w")),
            .box(options: OMMLBoxOptions(isBordered: true, hasHorizontalStrike: true), base: r("E")),
            .groupChar(character: "⏟", position: .bottom, base: r("u+v")),
            .phantom(options: OMMLPhantomOptions(isVisible: false), base: r("0"))
        ]

        let math = WordMath(nodes: nodes, isDisplay: true)
        let doc = WordDocument(blocks: [.paragraph(WordParagraph(content: [.math(math)]))])
        let bytes = try doc.data()
        let pkg = try OPCPackage(data: bytes)
        let body = try #require(pkg.xmlPart("/word/document.xml")?.root.firstChild(localName: "body"))
        #expect(body.firstChild(localName: "oMathPara") == nil)
        let firstP = try #require(body.firstChild(localName: "p"))
        #expect(firstP.firstChild(localName: "oMathPara") != nil)

        let reopened = try WordDocument(data: bytes)
        let parsedMath = try #require(reopened.paragraphs[0].content.compactMap { item -> WordMath? in
            if case .math(let m) = item { return m }
            return nil
        }.first)
        #expect(parsedMath.isDisplay)
        #expect(parsedMath.nodes == nodes)

        let latex = parsedMath.latex()
        #expect(latex.contains(#"\frac{a}{b}"#))
        #expect(latex.contains(#"\genfrac{}{}{0pt}{}{n}{k}"#))
        #expect(latex.contains(#"\binom{m}{j}"#))
        #expect(latex.contains("{}_{1}^{2}{H}"))
        #expect(latex.contains(#"\sqrt[3]{y}"#))
        #expect(latex.contains(#"\left\{"#) && latex.contains(#"\right\}"#))
        #expect(latex.contains(#"\begin{matrix}"#))
        #expect(latex.contains(#"\begin{aligned}"#))
        #expect(latex.contains(#"\boxed{E}"#))
        #expect(latex.contains(#"\underbrace{u+v}"#))
        #expect(latex.contains(#"\phantom{0}"#))

        let mathml = parsedMath.mathML()
        for tag in [
            "<mfrac", "<msup>", "<msub>", "<msubsup>", "<mmultiscripts>",
            "<msqrt>", "<mroot>", "<munderover>", "<mtable>", "<mover",
            "<munder", "<menclose", "<mphantom>"
        ] {
            #expect(mathml.contains(tag))
        }
    }

    @Test func latexParserBuildsStructuredOMMLAndAcceptsLegacyDirectBodyOMathPara() throws {
        let formula = #"""
        x = \frac{-b \pm \sqrt[2]{b^2 - 4ac}}{2a}
          + \lim_{n \to \infty} \sum_{k=1}^{n} \frac{1}{k^2}
          + \left\{ \begin{pmatrix} a & b \\ c & d \end{pmatrix} \right\}
        """#
        let math = WordMath(latex: formula, isDisplay: true)
        #expect(!math.nodes.isEmpty)
        #expect(math.latex().contains(#"\frac{"#))
        #expect(math.mathML().contains("<mfrac>"))

        let doc = WordDocument(blocks: [.paragraph(WordParagraph(content: [.math(math)]))])
        let html = try doc.html()
        #expect(html.contains("<math") && html.contains("display=\"block\""))
        #expect(doc.markdown().contains("$$"))

        var pkg = OPCPackage()
        pkg.addRelationship(from: "/", type: OPCRelationshipTypes.officeDocument, target: "word/document.xml")
        let legacyXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="\(WordNamespaces.w)" xmlns:m="\(WordSchema.mathNamespace)">
          <w:body>
            <m:oMathPara>
              <m:oMath><m:f>
                <m:num><m:r><m:t>1</m:t></m:r></m:num>
                <m:den><m:r><m:t>2</m:t></m:r></m:den>
              </m:f></m:oMath>
            </m:oMathPara>
            <w:sectPr/>
          </w:body>
        </w:document>
        """
        pkg.setBinaryPart("/word/document.xml", contentType: WordContentTypes.document, data: Data(legacyXML.utf8))
        let legacyDoc = try WordDocument(data: pkg.serialize())
        #expect(legacyDoc.paragraphs.count == 1)
        if case .math(let legacyMath) = legacyDoc.paragraphs[0].content.first {
            #expect(legacyMath.isDisplay)
            #expect(legacyMath.latex() == #"\frac{1}{2}"#)
        } else {
            Issue.record("Expected legacy direct oMathPara to parse as display WordMath")
        }
    }

    @Test func visual2DMathRendererLayoutsStackedFractionsRadicalsMatricesAndDelimiters() throws {
        let displayMath = WordMath(
            latex: #"\frac{NUM}{DEN} + \sqrt[3]{RAD} + \begin{pmatrix} M11 & M12 \\ M21 & M22 \end{pmatrix}"#,
            isDisplay: true
        )
        let inlineMath = WordMath(latex: #"\frac{u}{v}"#, isDisplay: false)
        let doc = WordDocument(blocks: [
            .paragraph(WordParagraph(content: [.math(displayMath)])),
            .paragraph(WordParagraph(content: [.text(WordRun("Inline: ")), .math(inlineMath), .text(WordRun(" end"))]))
        ])

        let page = try #require(doc.allPages().first)
        let textBoxes = page.elements.compactMap { el -> TextBox? in
            if case .textBox(let b) = el { return b }
            return nil
        }
        let numBox = try #require(textBoxes.first { $0.text.plainText == "NUM" })
        let denBox = try #require(textBoxes.first { $0.text.plainText == "DEN" })
        #expect(numBox.frame.y.points < denBox.frame.y.points)

        let m11 = try #require(textBoxes.first { $0.text.plainText == "M11" })
        let m12 = try #require(textBoxes.first { $0.text.plainText == "M12" })
        let m21 = try #require(textBoxes.first { $0.text.plainText == "M21" })
        #expect(m11.frame.x.points < m12.frame.x.points)
        #expect(m11.frame.y.points < m21.frame.y.points)

        let svg = try String(decoding: doc.pages().page(at: 0).export(.svg), as: UTF8.self)
        #expect(svg.contains("NUM") && svg.contains("DEN") && svg.contains("RAD"))
    }

    @Test func wordBlockBuilderAndInlineBuilderDSLConstructCompleteDocument() throws {
        let includeAppendix = true
        let items = ["Alpha", "Beta"]

        let doc = WordDocument(title: "Quarterly Architecture") {
            WordSection(pageSetup: .letter) {
                WordParagraph(style: .heading(1)) {
                    "Executive Summary"
                }
                WordParagraph {
                    "Formula: "
                    WordRun("E", format: WordRunFormat(isBold: true))
                    WordMath(latex: #"\frac{mc^2}{\sqrt{1 - v^2/c^2}}"#)
                    " in "
                    WordRuby(base: "東京", phonetic: "とうきょう")
                }
                for item in items {
                    WordBlock.listItem(item, kind: .numbered)
                }
                WordTable {
                    WordTableRow(isHeader: true) {
                        WordTableCell("Metric")
                        WordTableCell("Value")
                    }
                    WordTableRow {
                        WordTableCell("Throughput")
                        WordTableCell("10x")
                    }
                }
                if includeAppendix {
                    WordParagraph("Appendix Ready")
                }
            }
        }

        #expect(doc.properties.title == "Quarterly Architecture")
        let reopened = try WordDocument(data: doc.data())
        let plain = reopened.plainText(options: PlainTextOptions(includesListMarkers: true))
        #expect(reopened.tables.count == 1)
        #expect(plain.contains("1. Alpha"))
        #expect(plain.contains("2. Beta"))
        #expect(plain.contains("Appendix Ready"))
    }
}
