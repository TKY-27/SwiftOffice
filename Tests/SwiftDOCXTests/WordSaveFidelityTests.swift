import Foundation
import Testing
@testable import SwiftDOCX

/// Structural saves of imported documents, judged by the XML they write.
@Suite("DOCX structural saves keep source formatting")
struct WordSaveFidelityTests {
    private typealias Element = SwiftOfficeCore.XMLElement

    private static let styles = WordFixtures.wrapStyles("""
    <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style>
    <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/>\
    <w:pPr><w:keepNext/><w:outlineLvl w:val="0"/></w:pPr><w:rPr><w:b/><w:sz w:val="32"/></w:rPr></w:style>
    <w:style w:type="paragraph" w:styleId="ChapterTitle"><w:name w:val="Chapter Title"/><w:basedOn w:val="Heading1"/>\
    <w:rPr><w:color w:val="C00000"/></w:rPr></w:style>
    <w:style w:type="paragraph" w:styleId="Clause"><w:name w:val="Clause"/><w:pPr><w:outlineLvl w:val="1"/></w:pPr></w:style>
    <w:style w:type="paragraph" w:styleId="Numbered"><w:name w:val="Numbered"/>\
    <w:pPr><w:numPr><w:numId w:val="9"/></w:numPr></w:pPr></w:style>
    <w:style w:type="character" w:styleId="Strong"><w:name w:val="Strong"/><w:rPr><w:b/></w:rPr></w:style>
    <w:style w:type="table" w:styleId="TableGrid"><w:name w:val="Table Grid"/></w:style>
    """)

    private static func open(_ body: String) throws -> WordDocument {
        try WordDocument(data: WordFixtures.package(document: WordFixtures.wrap(body), styles: styles))
    }

    private static func savedBody(_ document: WordDocument) throws -> [Element] {
        let root = try #require(try OPCPackage(data: document.data()).xmlPart("/word/document.xml")?.root)
        return try #require(root.firstChild(localName: "body")).elementChildren
    }

    private static func sourceBody(_ body: String) throws -> [Element] {
        let root = try XMLTreeParser.parse(Data(WordFixtures.wrap(body).utf8), partName: "source").root
        return try #require(root.firstChild(localName: "body")).elementChildren
    }

    /// Appends to the text of the first text run of the paragraph at `index`.
    private static func edit(_ document: inout WordDocument, paragraph index: Int = 0) throws {
        guard case .paragraph(var paragraph) = document.blocks[index] else {
            Issue.record("Expected a paragraph at \\(index)")
            return
        }
        let position = try #require(paragraph.content.firstIndex { if case .text = $0 { true } else { false } })
        guard case .text(var run) = paragraph.content[position] else { return }
        run.text += " edited"
        paragraph.content[position] = .text(run)
        document.sections[0].blocks[index] = .paragraph(paragraph)
    }

    private static func properties(_ element: Element, _ name: String) -> [Element] {
        element.firstChild(localName: name)?.elementChildren ?? []
    }

    private static func parse(_ xml: String) throws -> [Element] {
        try sourceBody(xml)
    }

    // MARK: - Untouched content

    @Test("Blocks the edit never touched are written back exactly as they were read", arguments: [
        // Bookmark around part of a paragraph, symbol character, underlined tab, proofing marks.
        """
        <w:p w:rsidR="00A1"><w:bookmarkStart w:id="4" w:name="_Ref1"/><w:r><w:t>Figure 3</w:t></w:r><w:bookmarkEnd w:id="4"/>\
        <w:r><w:t xml:space="preserve">: caption </w:t></w:r><w:r><w:sym w:font="Wingdings" w:char="F0FE"/></w:r>\
        <w:r><w:rPr><w:u w:val="dashLong"/></w:rPr><w:tab/></w:r></w:p>
        """,
        // Bookmark that starts and ends between blocks.
        """
        <w:bookmarkStart w:id="7" w:name="Scope"/><w:p><w:r><w:t>One</w:t></w:r></w:p><w:p><w:r><w:t>Two</w:t></w:r></w:p>\
        <w:bookmarkEnd w:id="7"/>
        """,
        // Tracked move and tracked formatting.
        """
        <w:p><w:moveFrom w:id="1" w:author="A" w:date="2026-01-01T00:00:00Z"><w:r><w:t>Moved</w:t></w:r></w:moveFrom>\
        <w:r><w:rPr><w:b/><w:rPrChange w:id="2" w:author="A"><w:rPr/></w:rPrChange></w:rPr><w:t>Stays</w:t></w:r></w:p>
        """,
        // Floating, fixed-layout, percentage-wide table with row and cell properties the model lacks.
        """
        <w:tbl><w:tblPr><w:tblStyle w:val="TableGrid"/><w:tblpPr w:leftFromText="142" w:vertAnchor="text" w:tblpY="12"/>\
        <w:tblW w:w="5000" w:type="pct"/><w:tblInd w:w="240" w:type="dxa"/><w:tblLayout w:type="fixed"/>\
        <w:tblLook w:val="04A0"/></w:tblPr><w:tblGrid><w:gridCol w:w="3000"/><w:gridCol w:w="3000"/></w:tblGrid>\
        <w:tr><w:trPr><w:gridAfter w:val="1"/><w:cantSplit w:val="0"/><w:jc w:val="center"/></w:trPr>\
        <w:tc><w:tcPr><w:tcW w:w="2500" w:type="pct"/><w:shd w:val="pct20" w:color="auto" w:fill="auto"/><w:noWrap/></w:tcPr>\
        <w:p><w:r><w:t>Cell</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
        """,
        // One content control around two paragraphs, bound to custom XML.
        """
        <w:sdt><w:sdtPr><w:alias w:val="Body"/><w:id w:val="55"/><w:lock w:val="sdtLocked"/>\
        <w:dataBinding w:xpath="/root/keep" w:storeItemID="{0}"/></w:sdtPr><w:sdtContent>\
        <w:p><w:r><w:t>First</w:t></w:r></w:p><w:p><w:r><w:t>Second</w:t></w:r></w:p></w:sdtContent></w:sdt>
        """,
        // Multi-paragraph table of contents.
        """
        <w:p><w:pPr><w:tabs><w:tab w:val="right" w:leader="dot" w:pos="9000"/></w:tabs></w:pPr>\
        <w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText xml:space="preserve"> TOC \\\\o "1-2" </w:instrText></w:r>\
        <w:r><w:fldChar w:fldCharType="separate"/></w:r><w:hyperlink w:anchor="_Toc1"><w:r><w:t>One</w:t></w:r><w:r><w:tab/></w:r>\
        <w:r><w:t>1</w:t></w:r></w:hyperlink></w:p><w:p><w:hyperlink w:anchor="_Toc2"><w:r><w:t>Two</w:t></w:r></w:hyperlink></w:p>\
        <w:p><w:r><w:fldChar w:fldCharType="end"/></w:r></w:p>
        """,
        // Cropped picture with an effect extent, and a run in a style-less hyperlink.
        """
        <w:p><w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="1270000" cy="635000"/>\
        <wp:effectExtent l="19050" t="0" r="0" b="0"/><wp:docPr id="5" name="Logo"/><a:graphic>\
        <a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:nvPicPr>\
        <pic:cNvPr id="5" name="Logo"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed="rIdImg"/>\
        <a:srcRect l="10000" r="20000"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr/></pic:pic></a:graphicData>\
        </a:graphic></wp:inline></w:drawing></w:r><w:hyperlink r:id="rIdLink"><w:r><w:t>plain link</w:t></w:r></w:hyperlink></w:p>
        """
    ])
    func untouchedBlocksAreWrittenVerbatim(body: String) throws {
        var document = try Self.open(body)
        document.append(.paragraph("Appended"))
        let saved = try Self.savedBody(document)
        let source = try Self.sourceBody(body)
        #expect(Array(saved.prefix(source.count)) == source)
        #expect(saved.contains { $0.textContent == "Appended" })
    }

    @Test("Measurements outside any sensible range do not stop a save", arguments: ["nan", "1e300", "9223372036854775807"])
    func hostileMeasurements(value: String) throws {
        let edge = "w:val=\"single\" w:sz=\"\(value)\" w:space=\"\(value)\""
        var document = try Self.open("""
        <w:p><w:pPr><w:pBdr><w:top \(edge)/></w:pBdr><w:ind w:left="\(value)"/></w:pPr><w:r><w:rPr><w:sz w:val="\(value)"/></w:rPr>\
        <w:t>x</w:t></w:r></w:p><w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w="\(value)"/></w:tblGrid><w:tr><w:tc><w:p/></w:tc></w:tr></w:tbl>
        """)
        guard case .paragraph(var paragraph) = document.blocks[0], case .table(var table) = document.blocks[1],
              case .text(var run) = paragraph.content[0] else { return }
        paragraph.indentRight = 5
        paragraph.borders?.top?.style = .double
        run.format.fontSize = (run.format.fontSize ?? 10) + 1
        paragraph.content = [.text(run)]
        table.rows[0].cells.append(WordTableCell("new"))
        document.sections[0].blocks = [.paragraph(paragraph), .table(table)]
        #expect(try WordDocument(data: document.data()).plainText().hasPrefix("x"))
    }

    @Test func misorderedPropertiesOfUntouchedBlocksAreRepaired() throws {
        var document = try Self.open("""
        <w:p><w:pPr><w:jc w:val="center"/><w:ind w:left="100"/></w:pPr><w:r><w:rPr><w:sz w:val="20"/><w:b/></w:rPr><w:t>x</w:t></w:r></w:p>
        """)
        document.append(.paragraph("Appended"))
        let paragraph = try #require(try Self.savedBody(document).first)
        #expect(Self.properties(paragraph, "pPr").map(\.localName) == ["ind", "jc"])
        #expect(try Self.properties(#require(paragraph.firstChild(localName: "r")), "rPr").map(\.localName) == ["b", "sz"])
    }

    @Test func untouchedImageAndLinkRelationshipsStillResolve() throws {
        var document = try WordDocument(data: WordFixtures.package())
        document.append(.paragraph("Appended"))
        let reopened = try WordDocument(data: document.data())
        #expect(reopened.mediaAssets.map(\.data) == [WordFixtures.png])
        #expect(reopened.blocks.dropLast() == document.blocks.dropLast())
    }

    @Test func copiedBlocksDoNotRepeatIdentifiers() throws {
        var document = try Self.open("""
        <w:p><w:bookmarkStart w:id="4" w:name="Only"/><w:r><w:t>Row</w:t></w:r><w:bookmarkEnd w:id="4"/></w:p>
        """)
        document.append(document.blocks[0])
        let ids = try Self.savedBody(document).flatMap { $0.children(localName: "bookmarkStart") }
            .compactMap { $0.attribute(localName: "id") }
        #expect(ids.count == 2 && Set(ids).count == 2)
    }

    @Test func blocksMovedToAnotherDocumentKeepWorkingLinks() throws {
        let source = try Self.open("<w:p><w:hyperlink r:id=\"rIdLink\"><w:r><w:t>Away</w:t></w:r></w:hyperlink></w:p>")
        var target = try Self.open("<w:p><w:r><w:t>Host</w:t></w:r></w:p>")
        target.sections[0].blocks += source.blocks
        let reopened = try WordDocument(data: target.data())
        guard case .paragraph(let moved) = reopened.blocks[1], case .text(let run)? = moved.content.first else {
            Issue.record("Expected the moved paragraph")
            return
        }
        #expect(run.hyperlink == "https://example.com/a?b=1")
    }

    /// `SanitizeOptions.maximum` rebuilds a document this way and relies on it shedding source metadata.
    @Test func documentRebuiltFromSectionsCarriesNoBindingsOrAuthors() throws {
        let source = try Self.open("""
        <w:sdt><w:sdtPr><w:id w:val="5"/><w:dataBinding w:xpath="/root" w:storeItemID="{0}"/></w:sdtPr><w:sdtContent>\
        <w:p><w:pPr><w:rPr><w:ins w:id="1" w:author="Someone"/></w:rPr></w:pPr><w:r><w:rPr><w:b/><w:rPrChange w:id="2" \
        w:author="Someone"><w:rPr/></w:rPrChange></w:rPr><w:t>x</w:t></w:r></w:p></w:sdtContent></w:sdt>\
        <w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w="2000"/></w:tblGrid><w:tr><w:trPr><w:ins w:id="3" w:author="Someone"/>\
        </w:trPr><w:tc><w:p><w:r><w:t>y</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
        """)
        let rebuilt = WordDocument(sections: source.sections.map { WordSection(blocks: $0.blocks) })
        let body = try Self.savedBody(rebuilt)
        #expect(Self.names(body).isDisjoint(with: ["dataBinding", "rPrChange", "ins"]))
        #expect(Self.names(body).isSuperset(of: ["sdt", "b", "tbl"]))
    }

    /// Cover pages bind controls to document properties, and an empty property leaves the control empty.
    @Test(arguments: ["", "<w:r/>", "<w:r><w:rPr><w:b/></w:rPr></w:r>"])
    func anEmptyControlSurvivesAnEditOfItsParagraph(content: String) throws {
        var document = try Self.open("""
        <w:p><w:r><w:t>Title: </w:t></w:r><w:sdt><w:sdtPr><w:id w:val="7"/><w:dataBinding w:xpath="/title" \
        w:storeItemID="{0}"/></w:sdtPr><w:sdtContent>\(content)</w:sdtContent></w:sdt></w:p>
        """)
        try Self.edit(&document, paragraph: 0)
        let saved = try Self.savedBody(document)
        #expect(Self.names(saved).isSuperset(of: ["sdt", "dataBinding", "sdtContent"]))
    }

    @Test func editingOneSideOfARangeLeavesNoDanglingMarkers() throws {
        let body = """
        <w:p><w:bookmarkStart w:id="3" w:name="Span"/><w:r><w:t>One</w:t></w:r></w:p>\
        <w:p><w:r><w:t>Two</w:t></w:r><w:bookmarkEnd w:id="3"/></w:p>
        """
        for index in 0...1 {
            var document = try Self.open(body)
            try Self.edit(&document, paragraph: index)
            let saved = try Self.savedBody(document)
            let starts = saved.flatMap { $0.children(localName: "bookmarkStart") }.compactMap { $0.attribute(localName: "id") }
            let ends = saved.flatMap { $0.children(localName: "bookmarkEnd") }.compactMap { $0.attribute(localName: "id") }
            #expect(starts.count == 1 && starts == ends)
        }
    }

    // MARK: - Style IDs

    @Test("Editing a paragraph keeps its own style ID", arguments: ["ChapterTitle", "Clause", "Heading1"])
    func editedParagraphKeepsItsStyleID(styleID: String) throws {
        var document = try Self.open(
            "<w:p><w:pPr><w:pStyle w:val=\"\(styleID)\"/></w:pPr><w:r><w:t>Title</w:t></w:r></w:p>"
        )
        try Self.edit(&document)
        let paragraph = try #require(try Self.savedBody(document).first)
        #expect(paragraph.textContent == "Title edited")
        #expect(Self.properties(paragraph, "pPr").first?.attribute(localName: "val") == styleID)
    }

    @Test func choosingAnotherStyleReplacesTheImportedOne() throws {
        var document = try Self.open("<w:p><w:pPr><w:pStyle w:val=\"ChapterTitle\"/></w:pPr><w:r><w:t>T</w:t></w:r></w:p>")
        guard case .paragraph(var paragraph) = document.blocks[0] else { return }
        paragraph.style = .custom("Clause")
        document.sections[0].blocks[0] = .paragraph(paragraph)
        let saved = try #require(try Self.savedBody(document).first)
        #expect(Self.properties(saved, "pPr").first?.attribute(localName: "val") == "Clause")
    }

    // MARK: - Toggles

    private static let offToggles = """
    <w:p><w:pPr><w:pStyle w:val="Heading1"/><w:keepNext w:val="0"/></w:pPr><w:r><w:t>Head</w:t></w:r>\
    <w:r><w:rPr><w:b w:val="0"/><w:i w:val="0"/><w:u w:val="none"/></w:rPr><w:t>light</w:t></w:r></w:p>
    """

    @Test func explicitlyOffTogglesSurviveAnEditToTheSameParagraph() throws {
        var document = try Self.open(Self.offToggles)
        try Self.edit(&document)
        let paragraph = try #require(try Self.savedBody(document).first)
        #expect(try Self.properties(paragraph, "pPr")
            == Self.parse("<w:pStyle w:val=\"Heading1\"/><w:keepNext w:val=\"0\"/>"))
        let light = try #require(paragraph.children(localName: "r").last)
        #expect(try Self.properties(light, "rPr")
            == Self.parse("<w:b w:val=\"0\"/><w:i w:val=\"0\"/><w:u w:val=\"none\"/>"))
    }

    @Test func turningAnInheritedToggleOffIsWritten() throws {
        var document = try Self.open("<w:p><w:pPr><w:pStyle w:val=\"Heading1\"/></w:pPr><w:r><w:t>Head</w:t></w:r></w:p>")
        guard case .paragraph(var paragraph) = document.blocks[0], case .text(var run) = paragraph.content[0] else { return }
        #expect(run.format.isBold != true)
        run.format.isBold = false
        paragraph.content[0] = .text(run)
        paragraph.keepsWithNext = false
        document.sections[0].blocks[0] = .paragraph(paragraph)

        let saved = try #require(try Self.savedBody(document).first)
        #expect(Self.properties(saved, "pPr").contains { $0.localName == "keepNext" && $0.attribute(localName: "val") == "0" })
        let savedRun = try #require(saved.firstChild(localName: "r"))
        #expect(Self.properties(savedRun, "rPr").contains { $0.localName == "b" && $0.attribute(localName: "val") == "0" })

        let decoded = try JSONDecoder().decode(WordDocument.self, from: JSONEncoder().encode(document))
        #expect(decoded == document)
    }

    @Test("Only switches that are set are written, and false turns the style off") func unsetSwitchesInherit() throws {
        for (isBold, expected) in [(nil, ["color"]), (false, ["b", "bCs", "color"])] {
            let document = WordDocument(blocks: [.paragraph(WordParagraph(content: [
                .text(WordRun("x", format: WordRunFormat(isBold: isBold, color: "FF0000")))
            ]))])
            let run = try #require(try Self.savedBody(document).first?.firstChild(localName: "r"))
            #expect(Self.properties(run, "rPr").map(\.localName) == expected)
        }
    }

    // MARK: - Edited paragraphs and tables

    @Test func editedParagraphKeepsPropertiesTheEditDidNotChange() throws {
        let runProperties = """
        <w:rFonts w:hint="eastAsia" w:asciiTheme="minorHAnsi"/><w:b/><w:color w:val="2F5496" w:themeColor="accent1" \
        w:themeShade="BF"/><w:sz w:val="28"/><w:u w:val="wavyHeavy"/><w:shd w:val="pct15" w:color="auto" w:fill="FFFFFF"/>
        """
        let paragraphProperties = """
        <w:pBdr><w:top w:val="threeDEmboss" w:sz="8" w:space="1" w:color="auto" w:shadow="1"/>\
        <w:between w:val="single" w:sz="4" w:space="1" w:color="auto"/></w:pBdr>\
        <w:tabs><w:tab w:val="clear" w:pos="4252"/><w:tab w:val="num" w:pos="720"/></w:tabs>
        """
        var document = try Self.open("""
        <w:p><w:pPr>\(paragraphProperties)</w:pPr><w:r><w:rPr>\(runProperties)</w:rPr><w:t>Styled</w:t></w:r></w:p>
        """)
        try Self.edit(&document)
        let paragraph = try #require(try Self.savedBody(document).first)
        #expect(try Self.properties(paragraph, "pPr") == Self.parse(paragraphProperties))
        let run = try #require(paragraph.firstChild(localName: "r"))
        #expect(try Self.properties(run, "rPr") == Self.parse(runProperties))
    }

    @Test func editedCellKeepsTableRowAndSiblingProperties() throws {
        let tableProperties = """
        <w:tblW w:w="5000" w:type="pct"/><w:tblInd w:w="240" w:type="dxa"/><w:tblLayout w:type="fixed"/>
        """
        let rowProperties = "<w:gridBefore w:val=\"1\"/><w:cantSplit w:val=\"0\"/>"
        let cellProperties = "<w:tcW w:w=\"2500\" w:type=\"pct\"/><w:noWrap/><w:hideMark/>"
        let sibling = """
        <w:tc><w:tcPr><w:tcW w:w="2500" w:type="pct"/></w:tcPr><w:p w:rsidR="00B2"><w:r><w:sym w:font="Wingdings" \
        w:char="F0A8"/></w:r></w:p></w:tc>
        """
        var document = try Self.open("""
        <w:tbl><w:tblPr>\(tableProperties)</w:tblPr><w:tblGrid><w:gridCol w:w="100"/><w:gridCol w:w="3000"/>\
        <w:gridCol w:w="3000"/></w:tblGrid><w:tr><w:trPr>\(rowProperties)</w:trPr>\
        <w:tc><w:tcPr>\(cellProperties)</w:tcPr><w:p><w:r><w:t>Old</w:t></w:r></w:p></w:tc>\(sibling)</w:tr></w:tbl>
        """)
        guard case .table(var table) = document.blocks[0] else { return }
        table.rows[0].cells[0].blocks = [.paragraph("New")]
        table.rows[0].cells[0].backgroundColor = "FFFF00"
        document.sections[0].blocks[0] = .table(table)

        let saved = try #require(try Self.savedBody(document).first)
        #expect(try Self.properties(saved, "tblPr") == Self.parse(tableProperties))
        let row = try #require(saved.firstChild(localName: "tr"))
        #expect(try Self.properties(row, "trPr") == Self.parse(rowProperties))
        let cells = row.children(localName: "tc")
        #expect(cells.map(\.textContent) == ["New", ""])
        #expect(Self.properties(cells[0], "tcPr").map(\.localName) == ["tcW", "shd", "noWrap", "hideMark"])
        #expect(Self.properties(cells[0], "tcPr").first?.attribute(localName: "w") == "2500")
        #expect(try [cells[1]] == Self.parse(sibling))
    }

    @Test func trackedMovesAreModeledAsTrackedChanges() throws {
        var document = try Self.open("""
        <w:p><w:moveFrom w:id="1" w:author="A"><w:r><w:t>here</w:t></w:r></w:moveFrom>\
        <w:moveTo w:id="2" w:author="A"><w:r><w:t>there</w:t></w:r></w:moveTo></w:p>
        """)
        #expect(document.revisions.map(\.type) == [.deletion, .insertion])
        #expect(document.plainText() == "there")
        document.rejectAllRevisions()
        #expect(document.plainText() == "here")
        let saved = try #require(try Self.savedBody(document).first)
        #expect(saved.children(localName: "moveTo").isEmpty && saved.children(localName: "moveFrom").isEmpty)
    }

    // MARK: - Lists

    @Test func listWithStartOverrideKeepsItsNumberingInstance() throws {
        let numbering = WordFixtures.wrapNumbering("""
        <w:abstractNum w:abstractNumId="1"><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/>\
        <w:lvlText w:val="%1."/></w:lvl></w:abstractNum>
        <w:num w:numId="2"><w:abstractNumId w:val="1"/><w:lvlOverride w:ilvl="0"><w:startOverride w:val="5"/></w:lvlOverride></w:num>
        """)
        let item = "<w:p><w:pPr><w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"2\"/></w:numPr></w:pPr><w:r><w:t>i</w:t></w:r></w:p>"
        var document = try WordDocument(data: WordFixtures.package(
            document: WordFixtures.wrap(item + item), numbering: numbering
        ))
        try Self.edit(&document, paragraph: 0)
        let ids = try Self.savedBody(document).compactMap {
            $0.firstChild(localName: "pPr")?.firstChild(localName: "numPr")?.firstChild(localName: "numId")?
                .attribute(localName: "val")
        }
        #expect(ids == ["2", "2"])
    }

    @Test func removingAStyleNumberedItemSwitchesNumberingOff() throws {
        var document = try Self.open("<w:p><w:pPr><w:pStyle w:val=\"Numbered\"/></w:pPr><w:r><w:t>i</w:t></w:r></w:p>")
        guard case .paragraph(var paragraph) = document.blocks[0] else { return }
        #expect(paragraph.list != nil)
        paragraph.list = nil
        document.sections[0].blocks[0] = .paragraph(paragraph)
        let reopened = try WordDocument(data: document.data())
        #expect(WordFixtures.paragraphs(reopened.blocks).first?.list == nil)
    }

    @Test func partialCellMarginsDoNotGainInventedValues() throws {
        var document = try Self.open("""
        <w:tbl><w:tblPr><w:tblCellMar><w:left w:w="200" w:type="dxa"/></w:tblCellMar></w:tblPr><w:tblGrid><w:gridCol w:w="3000"/>\
        </w:tblGrid><w:tr><w:tc><w:p><w:r><w:t>c</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
        """)
        guard case .table(var table) = document.blocks[0] else { return }
        #expect(table.cellPadding == WordCellPadding(top: 0, bottom: 0, left: 10, right: 5.4))
        table.rows[0].cells[0].blocks = [.paragraph("d")]
        document.sections[0].blocks[0] = .table(table)
        let margins = try #require(try Self.savedBody(document).first?.firstChild(localName: "tblPr")?
            .firstChild(localName: "tblCellMar"))
        #expect(margins.elementChildren.map(\.localName) == ["left"])
    }

    @Test func editedParagraphKeepsSymbolCharacters() throws {
        let symbol = """
        <w:r><w:rPr><w:color w:val="FF0000"/></w:rPr><w:sym w:font="Wingdings" w:char="F0FE"/></w:r>
        """
        var document = try Self.open("<w:p><w:r><w:t>Agree</w:t></w:r>\(symbol)</w:p>")
        #expect(document.plainText() == "Agree🗹")
        try Self.edit(&document)
        let runs = try #require(try Self.savedBody(document).first).children(localName: "r")
        #expect(try [#require(runs.last)] == Self.parse(symbol))
    }

    @Test func resizingAPictureKeepsItsCrop() throws {
        let drawing = { (cx: Int, cy: Int, alt: String) in
            """
            <w:p><w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="\(cx)" cy="\(cy)"/>\
            <wp:docPr id="5" name="Logo" descr="\(alt)"/><a:graphic>\
            <a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:nvPicPr>\
            <pic:cNvPr id="5" name="Logo"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed="rIdImg"/>\
            <a:srcRect l="10000"/></pic:blipFill><pic:spPr><a:xfrm rot="60000"><a:off x="0" y="0"/><a:ext cx="\(cx)" cy="\(cy)"/>\
            </a:xfrm></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>
            """
        }
        var document = try Self.open(drawing(1_270_000, 635_000, "Old"))
        guard case .paragraph(var paragraph) = document.blocks[0], case .image(var image) = paragraph.content[0] else { return }
        (image.width, image.height, image.altText) = (200, 100, "New")
        paragraph.content[0] = .image(image)
        document.sections[0].blocks[0] = .paragraph(paragraph)
        #expect(try [#require(try Self.savedBody(document).first)] == Self.parse(drawing(2_540_000, 1_270_000, "New")))
    }

    @Test func themeFontEditsAreSavedAndSurviveJSON() throws {
        var document = try Self.open("<w:p><w:r><w:rPr><w:rFonts w:asciiTheme=\"minorHAnsi\"/></w:rPr><w:t>x</w:t></w:r></w:p>")
        guard case .paragraph(var paragraph) = document.blocks[0], case .text(var run) = paragraph.content[0] else { return }
        run.format.fontSlots.asciiTheme = "majorHAnsi"
        paragraph.content[0] = .text(run)
        document.sections[0].blocks[0] = .paragraph(paragraph)
        let fonts = try #require(try Self.savedBody(document).first?.firstDescendant(localName: "rFonts"))
        #expect(fonts.attribute(localName: "asciiTheme") == "majorHAnsi")
        #expect(try JSONDecoder().decode(WordDocument.self, from: JSONEncoder().encode(document)) == document)
    }

    // MARK: - Tracked changes

    private static let trackedDocument = """
    <w:p w:rsidR="00C3"><w:r><w:rPr><w:b/><w:rPrChange w:id="1" w:author="A"><w:rPr/></w:rPrChange></w:rPr><w:t>bold</w:t></w:r>\
    <w:ins w:id="2" w:author="A"><w:r><w:t>new</w:t></w:r></w:ins>\
    <w:del w:id="3" w:author="A"><w:r><w:delText>old</w:delText></w:r></w:del>\
    <w:r><w:sym w:font="Wingdings" w:char="F0FE"/></w:r></w:p>\
    <w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w="2000"/></w:tblGrid>\
    <w:tr><w:tc><w:p><w:r><w:t>kept</w:t></w:r></w:p></w:tc></w:tr>\
    <w:tr><w:trPr><w:del w:id="4" w:author="A"/></w:trPr><w:tc><w:p><w:r><w:t>dropped</w:t></w:r></w:p></w:tc></w:tr>\
    <w:tr><w:trPr><w:ins w:id="5" w:author="A"/></w:trPr><w:tc><w:p><w:r><w:t>added</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
    """

    private static func names(_ elements: [Element]) -> Set<String> {
        elements.reduce(into: []) { $0.formUnion(names($1.elementChildren).union([$1.localName])) }
    }

    @Test func acceptingRevisionsLeavesNoTrackedMarkupAndKeepsFormatting() throws {
        var document = try Self.open(Self.trackedDocument)
        document.acceptAllRevisions()
        #expect(document.plainText() == "boldnew🗹\nkept\nadded")
        let saved = try Self.savedBody(document)
        #expect(Self.names(saved).isDisjoint(with: ["ins", "del", "delText", "rPrChange"]))
        #expect(Self.names(saved).isSuperset(of: ["sym", "b"]))
        #expect(saved[0].attribute(localName: "rsidR") == "00C3")
    }

    @Test func rejectingRevisionsRestoresDeletedTextAndRows() throws {
        var document = try Self.open(Self.trackedDocument)
        document.rejectAllRevisions()
        #expect(document.plainText() == "boldold🗹\nkept\ndropped")
        let saved = try Self.savedBody(document)
        #expect(Self.names(saved).isDisjoint(with: ["ins", "del", "delText"]))
        #expect(saved[0].textContent == "boldold")
    }

    @Test func acceptingOnlyFormattingChangesStillRewritesTheDocument() throws {
        var document = try Self.open("""
        <w:p><w:r><w:rPr><w:b/><w:rPrChange w:id="1" w:author="A"><w:rPr/></w:rPrChange></w:rPr><w:t>x</w:t></w:r></w:p>
        """)
        document.acceptAllRevisions()
        #expect(try !Self.names(Self.savedBody(document)).contains("rPrChange"))
    }

    @Test func revisionsAreNotResolvedOverAnEarlierEdit() throws {
        var document = try Self.open(Self.trackedDocument)
        try Self.edit(&document)
        document.acceptAllRevisions()
        #expect(try Self.savedBody(document)[0].textContent == "bold editednew")
    }

    // MARK: - Sections and tabs

    @Test func editedSectionKeepsUnmodeledColumnSettingsAndTheBreakParagraph() throws {
        let columns = """
        <w:cols w:num="2" w:sep="1" w:space="720" w:equalWidth="0"><w:col w:w="3000" w:space="720"/><w:col w:w="5000"/></w:cols>
        """
        let pageNumbers = "<w:pgNumType w:fmt=\"lowerRoman\" w:chapStyle=\"1\"/>"
        var document = try Self.open("""
        <w:p><w:r><w:t>One</w:t></w:r></w:p><w:p w:rsidR="00D4"><w:pPr><w:sectPr><w:pgSz w:w="12240" w:h="15840"/>\
        <w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/>\
        \(pageNumbers)\(columns)</w:sectPr></w:pPr></w:p><w:p><w:r><w:t>Two</w:t></w:r></w:p><w:sectPr/>
        """)
        document.sections[0].pageSetup.margins.left = 90
        let saved = try Self.savedBody(document)
        #expect(saved.map(\.localName) == ["p", "p", "p", "sectPr"])
        #expect(saved[1].attribute(localName: "rsidR") == "00D4")
        let section = try #require(saved[1].firstDescendant(localName: "sectPr"))
        #expect(section.firstChild(localName: "pgMar")?.attribute(localName: "left") == "1800")
        #expect(try section.firstChild(localName: "cols") == Self.parse(columns).first)
        #expect(try section.firstChild(localName: "pgNumType") == Self.parse(pageNumbers).first)
    }

    @Test func underlinedTabKeepsItsLineWhenTheParagraphIsEdited() throws {
        var document = try Self.open("""
        <w:p><w:r><w:t>Name</w:t></w:r><w:r><w:rPr><w:u w:val="single"/></w:rPr><w:tab/></w:r></w:p>
        """)
        try Self.edit(&document)
        let runs = try #require(try Self.savedBody(document).first).children(localName: "r")
        let tab = try #require(runs.first { $0.firstChild(localName: "tab") != nil })
        #expect(Self.properties(tab, "rPr").map(\.localName) == ["u"])
        let rules = try document.allPages()[0].elements.filter {
            if case .shape(let shape) = $0 { return shape.frame.width.points > 5 && shape.frame.height.points < 1 }
            return false
        }
        #expect(rules.count == 1)
    }

    @Test func manyRestartedListsAndLinksStaySmall() throws {
        var document = try Self.open("<w:p><w:r><w:t>x</w:t></w:r></w:p>")
        document.sections[0].blocks += (0..<20).map { index in
            .paragraph(WordParagraph(
                content: [.text(WordRun("link \(index)", hyperlink: "https://example.com/same"))],
                list: WordListItem(kind: .numbered, restartsNumbering: true, startAt: 0)
            ))
        }
        let package = try OPCPackage(data: document.data())
        #expect(package.relationships(for: "/word/document.xml").filter { $0.target == "https://example.com/same" }.count == 1)
        let numbering = try #require(try package.xmlPart("/word/numbering.xml")?.root).elementChildren.map(\.localName)
        #expect(numbering.filter { $0 == "num" }.count == 22)
        #expect(numbering == numbering.sorted { $0 == "abstractNum" && $1 == "num" }, "definitions precede instances")
        var options = PlainTextOptions()
        options.includesListMarkers = true
        #expect(try WordDocument(data: document.data()).plainText(options: options).contains("0. link 19"))
    }
}
