import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftDOCX

@Suite("ECMA-376 passthrough conformance, hidden text, and lossless rPr/pPr preservation")
struct ConformanceAndPropertyPreservationTests {
    private static let fixtureDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("SwiftOfficeTests/Fixtures")

    private static func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: fixtureDirectory.appendingPathComponent(name))
    }

    private static func part(_ path: String, in data: Data) throws -> SwiftOfficeCore.XMLElement {
        let package = try OPCPackage(data: data)
        return try #require(try package.xmlPart(path)).root
    }

    private static func documentXML(_ data: Data) throws -> String {
        let package = try OPCPackage(data: data)
        return String(decoding: try #require(package.partData("/word/document.xml")), as: UTF8.self)
    }

    // MARK: - Text-patch conformance

    private static func patched(_ fixture: String, replacing target: String) throws -> Data {
        var document = try WordDocument(data: Self.fixture(fixture))
        #expect(document.replaceText(target, with: "VERIFIED") > 0)
        return try document.data()
    }

    @Test func textPatchOfPagesExportRepairsSchemaViolations() throws {
        let output = try Self.patched("iwork_pages.docx", replacing: "Architecture")

        let settings = try Self.part("/word/settings.xml", in: output).elementChildren.map(\.localName)
        let background = try #require(settings.firstIndex(of: "displayBackgroundShape"))
        let mirror = try #require(settings.firstIndex(of: "mirrorMargins"))
        #expect(background < mirror)

        let comments = try Self.part("/word/comments.xml", in: output)
        #expect(comments[attribute: "mc:Ignorable"]?.split(separator: " ").contains("w14") == true)
        #expect(comments[attribute: "xmlns:mc"] == OPCNamespaces.markupCompatibility)

        let xml = try Self.documentXML(output)
        #expect(xml.contains("VERIFIED"))
        #expect(xml.contains(#"w:footer="720" w:gutter="0""#))
        #expect(xml.contains(#"miterlimit="4""#) && !xml.contains("400.0%"))
        #expect(xml.contains(#"arcsize="0.1667""#) && !xml.contains(#"adj="3600""#))
    }

    @Test func textPatchAddsRequiredZoomPercent() throws {
        let output = try Self.patched("python_docx.docx", replacing: "Quarterly")
        let zoom = try #require(try Self.part("/word/settings.xml", in: output).firstChild(localName: "zoom"))
        #expect(zoom[attribute: "w:percent"] == "100")
        #expect(zoom[attribute: "w:val"] == "bestFit")
    }

    @Test func uneditedImportStaysByteForByteEvenWhenNonConforming() throws {
        for name in ["ms_word_mac.docx", "iwork_pages.docx", "python_docx.docx"] {
            let source = try Self.fixture(name)
            #expect(try WordDocument(data: source).data() == source, "\(name)")
        }
    }

    @Test func conformingPartsAreNotRewrittenByRepair() throws {
        var package = try OPCPackage(data: Self.fixture("ms_word_mac.docx"))
        #expect(try WordConformance.repair(&package, mainPath: "/word/document.xml", limits: .standard) == false)
    }

    // MARK: - Hidden text

    private static let hiddenDocument = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:document xmlns:w="\(WordFixtures.w)" xmlns:r="\(WordFixtures.r)"><w:body>
      <w:p><w:r><w:t xml:space="preserve">Visible </w:t></w:r>\
    <w:r><w:rPr><w:vanish/></w:rPr><w:t>SECRETNOTE</w:t></w:r>\
    <w:r><w:rPr><w:vanish w:val="false"/></w:rPr><w:t xml:space="preserve"> shown</w:t></w:r></w:p>
    </w:body></w:document>
    """

    @Test func hiddenRunsAreModeledAndOmittedFromEveryExport() throws {
        let document = try WordDocument(data: WordFixtures.package(document: Self.hiddenDocument))
        let runs = WordFixtures.paragraphs(document.blocks).first?.content.compactMap { inline -> WordRun? in
            if case .text(let run) = inline { run } else { nil }
        } ?? []
        #expect(runs.map { $0.format.isHidden == true } == [false, true, false])

        #expect(!document.plainText().contains("SECRETNOTE"))
        #expect(document.plainText().contains("Visible  shown"))
        #expect(!document.markdown().contains("SECRETNOTE"))
        #expect(try !document.html().contains("SECRETNOTE"))
        let svg = String(decoding: try document.pages().page(at: 0).export(.svg), as: UTF8.self)
        #expect(svg.contains("Visible"))
        #expect(!svg.contains("SECRETNOTE"))
    }

    @Test func hiddenFlagSurvivesStructuralRewriteInSchemaOrder() throws {
        var document = WordDocument()
        let format = WordRunFormat(isBold: true, color: "FF0000", isHidden: true)
        document.sections[0].blocks = [.paragraph(WordParagraph(content: [.text(WordRun("Hidden", format: format))]))]
        let xml = try Self.documentXML(document.data())
        #expect(xml.contains("<w:rPr><w:b/><w:bCs/><w:vanish/><w:color w:val=\"FF0000\"/></w:rPr>"))

        let reread = try WordDocument(data: document.data())
        guard case .paragraph(let paragraph)? = reread.blocks.first,
              case .text(let run)? = paragraph.content.first else {
            Issue.record("Expected a text run")
            return
        }
        #expect(run.format.isHidden == true)
        let json = try JSONEncoder().encode(run.format)
        #expect(try JSONDecoder().decode(WordRunFormat.self, from: json).isHidden == true)
    }

    // MARK: - Lossless rPr / pPr

    private static let eastAsianDocument = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:document xmlns:w="\(WordFixtures.w)" xmlns:r="\(WordFixtures.r)"><w:body>
      <w:p><w:pPr><w:pStyle w:val="Standard"/><w:widowControl w:val="0"/><w:kinsoku w:val="0"/>\
    <w:snapToGrid w:val="0"/><w:spacing w:before="0" w:beforeLines="50"/>\
    <w:ind w:firstLine="420" w:firstLineChars="200"/><w:contextualSpacing/><w:jc w:val="distribute"/>\
    <w:outlineLvl w:val="1"/><w:rPr><w:lang w:eastAsia="ja-JP"/></w:rPr></w:pPr>\
    <w:r><w:rPr><w:rFonts w:eastAsia="MS Mincho"/><w:b/><w:kern w:val="2"/><w:position w:val="2"/>\
    <w:sz w:val="21"/><w:szCs w:val="22"/><w:bdr w:val="single" w:sz="4" w:space="0" w:color="auto"/>\
    <w:em w:val="dot"/><w:lang w:val="en-US" w:eastAsia="ja-JP"/><w:eastAsianLayout w:id="1" w:combine="1"/>\
    </w:rPr><w:t>日本語</w:t></w:r>\
    <w:r><w:rPr><w:lang w:val="fr-FR"/></w:rPr><w:t>Bonjour</w:t></w:r></w:p>
    </w:body></w:document>
    """

    @Test func unmodeledPropertiesSurviveStructuralEditInSchemaOrder() throws {
        var document = try WordDocument(data: WordFixtures.package(document: Self.eastAsianDocument))
        let paragraph = try #require(WordFixtures.paragraphs(document.blocks).first)
        #expect(paragraph.content.count == 2, "runs with different w:lang must not coalesce")
        // Edit the paragraph itself: an untouched one is written back verbatim.
        var edited = paragraph
        edited.content.append(.text(WordRun("Appended")))
        document.sections[0].blocks[0] = .paragraph(edited)
        let xml = try Self.documentXML(document.data())

        #expect(xml.contains(
            "<w:pPr><w:pStyle w:val=\"Standard\"/><w:widowControl w:val=\"0\"/><w:kinsoku w:val=\"0\"/>"
            + "<w:snapToGrid w:val=\"0\"/><w:spacing w:before=\"0\" w:beforeLines=\"50\"/>"
            + "<w:ind w:firstLine=\"420\" w:firstLineChars=\"200\"/><w:contextualSpacing/>"
            + "<w:jc w:val=\"distribute\"/><w:outlineLvl w:val=\"1\"/><w:rPr><w:lang w:eastAsia=\"ja-JP\"/></w:rPr></w:pPr>"
        ))
        #expect(xml.contains("<w:kern w:val=\"2\"/><w:position w:val=\"2\"/>"))
        #expect(xml.contains("<w:sz w:val=\"21\"/><w:szCs w:val=\"22\"/>"), "distinct szCs survives when fontSize is unchanged")
        #expect(xml.contains("<w:bdr w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"auto\"/>"))
        #expect(xml.contains(
            "<w:em w:val=\"dot\"/><w:lang w:val=\"en-US\" w:eastAsia=\"ja-JP\"/>"
            + "<w:eastAsianLayout w:id=\"1\" w:combine=\"1\"/></w:rPr>"
        ))
        #expect(xml.contains("<w:rPr><w:lang w:val=\"fr-FR\"/></w:rPr><w:t>Bonjour</w:t>"), "the run next to the new one is as read")

        let reread = try WordDocument(data: document.data())
        #expect(WordFixtures.paragraphs(reread.blocks).first?.preservedParagraphProperties
            == paragraph.preservedParagraphProperties)
    }

    @Test func editedLossyParagraphPropertiesFallBackToModeledValues() throws {
        var document = try WordDocument(data: WordFixtures.package(document: Self.eastAsianDocument))
        guard case .paragraph(var paragraph) = document.blocks[0] else {
            Issue.record("Expected a paragraph")
            return
        }
        // Unrelated indent edit (`indentRight`) keeps non-conflicting `firstLineChars`.
        paragraph.indentRight = 36
        document.sections[0].blocks[0] = .paragraph(paragraph)
        let partialXML = try Self.documentXML(document.data())
        #expect(partialXML.contains("w:firstLine=\"420\""))
        #expect(partialXML.contains("w:firstLineChars=\"200\""))
        #expect(partialXML.contains("w:right=\"720\""))

        // Editing `firstLineIndent` itself drops stale `firstLineChars`, and editing `fontSize` updates `szCs`.
        paragraph.firstLineIndent = 36
        paragraph.alignment = .center
        if case .text(var firstRun) = paragraph.content[0] {
            firstRun.format.fontSize = 14
            paragraph.content[0] = .text(firstRun)
        }
        document.sections[0].blocks[0] = .paragraph(paragraph)
        let xml = try Self.documentXML(document.data())
        #expect(xml.contains("<w:ind w:right=\"720\" w:firstLine=\"720\"/>"))
        #expect(xml.contains("<w:jc w:val=\"center\"/>"))
        #expect(!xml.contains("firstLineChars"))
        #expect(xml.contains("<w:sz w:val=\"28\"/><w:szCs w:val=\"28\"/>"))
        #expect(xml.contains("<w:kinsoku w:val=\"0\"/>"))
    }

    @Test func preservedPropertiesStayOutOfJSON() throws {
        let document = try WordDocument(data: WordFixtures.package(document: Self.eastAsianDocument))
        let paragraph = try #require(WordFixtures.paragraphs(document.blocks).first)
        #expect(!paragraph.preservedParagraphProperties.isEmpty)
        let json = String(decoding: try JSONEncoder().encode(paragraph), as: UTF8.self)
        #expect(!json.contains("kinsoku") && !json.contains("eastAsianLayout"))
    }
}
