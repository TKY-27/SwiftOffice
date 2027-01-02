import Foundation
import SwiftOfficeCore
import Testing
@testable import SwiftDOCX

struct WordInvariantTests {
    private typealias Fixture = WordStructurePreservationTests

    @Test func editsInPartsUsingAnotherWordPrefix() throws {
        func renamed(_ xml: String) -> String {
            xml.replacingOccurrences(of: "xmlns:w=", with: "xmlns:x=").replacingOccurrences(of: "w:", with: "x:")
        }
        let body = """
        <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="7"/></w:numPr></w:pPr><w:r><w:t>Item</w:t></w:r></w:p>
        """
        let bytes = try WordFixtures.package(
            document: WordFixtures.wrap(body), styles: renamed(WordFixtures.styles), numbering: renamed(WordFixtures.numbering),
            settings: "<x:settings xmlns:x=\"\(WordFixtures.w)\"><x:zoom x:percent=\"85\"/></x:settings>"
        )
        var doc = try WordDocument(data: bytes)
        #expect(doc.paragraphs.first?.list?.kind == .bullet)
        try Fixture.edit(&doc.sections[0].blocks, at: 0) { $0.list?.kind = .numbered }
        doc.append(.heading("Next", level: 3))
        doc.hasDifferentEvenPages = true
        let saved = try doc.data()
        let package = try OPCPackage(data: saved)
        for name in ["styles", "numbering", "settings"] {
            let root = try #require(try package.xmlPart("/word/\(name).xml")?.root)
            #expect(root[attribute: "xmlns:w"] == WordFixtures.w)
        }
        let settings = try #require(try package.xmlPart("/word/settings.xml")?.root)
        #expect(settings.firstChild(localName: "zoom")?.attribute(localName: "percent") == "85")
        #expect(settings.firstChild(localName: "evenAndOddHeaders") != nil)
        let reopened = try WordDocument(data: saved)
        #expect(reopened.paragraphs.first?.list?.kind == .numbered)
        #expect(reopened.paragraphs.last?.style == .heading(3))
        #expect(reopened.hasDifferentEvenPages)
    }

    @Test func replacementSpansNonbreakingHyphenInHeader() throws {
        let body = #"<w:p/><w:sectPr><w:headerReference w:type="default" r:id="rIdHdr"/></w:sectPr>"#
        var package = try OPCPackage(data: WordFixtures.package(document: WordFixtures.wrap(body)))
        let header = WordFixtures.headerXML("pre</w:t><w:noBreakHyphen/><w:t>paid")
        package.setBinaryPart("/word/header1.xml", data: Data(header.utf8))
        var doc = try WordDocument(data: package.serialize())
        #expect(doc.replaceText("pre\u{2011}paid", with: "Settled") == 1)
        let saved = try doc.data()
        let reopened = try WordDocument(data: saved)
        let blocks = try #require(reopened.sections.first?.header)
        #expect(WordFixtures.paragraphs(blocks).map(\.plainText) == ["Settled"])
        #expect(try OPCPackage(data: saved).xmlPart("/word/header1.xml")?.root.firstDescendant(localName: "noBreakHyphen") == nil)
    }

    @Test func customXMLIsNotRepairedAsWordMarkup() throws {
        var package = try OPCPackage(data: WordFixtures.package())
        let path = "/customXml/item1.xml"
        let bytes = Data(WordFixtures.wrap(#"<w:sectPr><w:pgMar w:top="1"/><w:textDirection w:val="lrBt"/></w:sectPr>"#).utf8)
        package.setBinaryPart(path, data: bytes)
        var doc = try WordDocument(data: package.serialize())
        doc.append(.paragraph("Edit"))
        #expect(try OPCPackage(data: doc.data()).partData(path) == bytes)
    }

    @Test func copiedPreservedElementRetainsItsOwnAttachment() throws {
        func document(_ payload: String) throws -> WordDocument {
            let xml = WordFixtures.wrap(#"<w:altChunk r:id="rIdChunk"/>"#)
            var package = try OPCPackage(data: WordFixtures.package(document: xml))
            package.setBinaryPart("/word/embeddings/chunk.html", contentType: "text/html", data: Data(payload.utf8))
            package.addRelationship(from: Fixture.main, type: WordFixtures.rels + "aFChunk",
                                    target: "embeddings/chunk.html", preferredId: "rIdChunk")
            return try WordDocument(data: package.serialize())
        }
        var target = try document("Original")
        let incoming = try document("Copied")
        let block = try #require(incoming.blocks.first)
        guard case .preserved = block else {
            Issue.record("Expected a preserved altChunk")
            return
        }
        target.append(block)
        let package = try OPCPackage(data: target.data())
        let body = try #require(try package.xmlPart(Fixture.main)?.root.firstChild(localName: "body"))
        let contents = try body.children(localName: "altChunk").map { chunk in
            let id = try #require(chunk[attribute: "r:id"])
            let link = try #require(package.relationships(for: Fixture.main).first { $0.id == id })
            let path = OPCPackage.resolveTarget(link.target, relativeTo: Fixture.main)
            #expect(package.contentType(forPart: path) == "text/html")
            return String(decoding: try #require(package.partData(path)), as: UTF8.self)
        }
        #expect(contents == ["Original", "Copied"])
    }

    @Test func hyperlinkAndContentControlShareARun() throws {
        let control = WordContentControlInfo(id: 55, tag: "destination")
        let run = WordRun("Go", hyperlink: "https://example.org/report", contentControl: control)
        let doc = WordDocument(blocks: [.paragraph(WordParagraph(content: [.text(run)]))])
        let saved = try WordDocument(data: doc.data())
        guard case .text(let read) = saved.paragraphs.first?.content.first else {
            Issue.record("Missing linked run")
            return
        }
        #expect(read.text == "Go")
        #expect(read.hyperlink == run.hyperlink)
        #expect(read.contentControl?.tag == control.tag)
        #expect(read.contentControl?.id == 55)
    }

    @Test func importedMathUsesEditedNodesAndDisplayMode() throws {
        let source = WordDocument(blocks: [.paragraph(WordParagraph(content: [.math(WordMath("old"))]))])
        var doc = try WordDocument(data: source.data())
        guard case .math(var expression) = doc.paragraphs.first?.content.first else {
            Issue.record("Missing math")
            return
        }
        expression.text = "edited"
        #expect(expression.nodes == [.run("edited")])
        expression.nodes = [.run("new")]
        #expect(expression.text == "new")
        expression.isDisplay = true
        try Fixture.edit(&doc.sections[0].blocks, at: 0) { $0.content = [.math(expression)] }
        let reopened = try WordDocument(data: doc.data())
        guard case .math(let saved) = reopened.paragraphs.first?.content.first else {
            Issue.record("Missing edited math")
            return
        }
        #expect(saved.text == "new" && saved.isDisplay)
        #expect(saved.nodes == [.run("new")])
    }

    @Test func rejectingCellMergeRestoresOriginalState() throws {
        var doc = try Fixture.open("""
        <w:tbl><w:tblGrid><w:gridCol w:w="2000"/></w:tblGrid>
        <w:tr><w:tc><w:tcPr><w:vMerge w:val="restart"/></w:tcPr><w:p/></w:tc></w:tr>
        <w:tr><w:tc><w:tcPr>
        <w:vMerge w:val="restart"/><w:cellMerge w:id="9" w:author="A" w:vMerge="rest" w:vMergeOrig="cont"/>
        </w:tcPr><w:p/></w:tc></w:tr></w:tbl>
        """)
        doc.rejectAllRevisions()
        let saved = try WordDocument(data: doc.data())
        let table = try #require(WordFixtures.tables(saved.blocks).first)
        #expect(table.rows.map { $0.cells.first?.verticalMerge } == [.restart, .continue])
        #expect(try Fixture.body(doc).first?.firstDescendant(localName: "cellMerge") == nil)
    }

    @Test func changingLeftMarginKeepsSignedMarginsAndUnequalColumns() throws {
        var doc = try Fixture.open("""
        <w:p/><w:sectPr><w:pgMar w:top="-720" w:bottom="-360" w:left="1440" w:right="1440" w:header="720" w:footer="720" w:gutter="0"/>
        <w:cols w:num="2" w:equalWidth="0"><w:col w:w="3000" w:space="600"/><w:col w:w="5000"/></w:cols></w:sectPr>
        """)
        doc.sections[0].pageSetup.margins.left = 90
        let root = try #require(try OPCPackage(data: doc.data()).xmlPart(Fixture.main)?.root)
        let margins = try #require(root.firstDescendant(localName: "pgMar"))
        #expect(margins[attribute: "w:left"] == "1800")
        #expect(margins[attribute: "w:top"] == "-720")
        #expect(margins[attribute: "w:bottom"] == "-360")
        let columns = try #require(root.firstDescendant(localName: "cols"))
        #expect(columns[attribute: "w:equalWidth"] == "0")
        #expect(columns.children(localName: "col").compactMap { $0[attribute: "w:w"] } == ["3000", "5000"])
    }

    @Test func sectionPageCountAndLockedFieldsKeepCachedResults() throws {
        var doc = try Fixture.open("""
        <w:p><w:fldSimple w:instr="SECTIONPAGES"><w:r><w:t>3</w:t></w:r></w:fldSimple>
        <w:fldSimple w:instr="NUMPAGES"><w:r><w:t>4</w:t></w:r></w:fldSimple>
        <w:fldSimple w:instr="NUMPAGES" w:fldLock="1"><w:r><w:t>5</w:t></w:r></w:fldSimple>
        <w:r><w:fldChar w:fldCharType="begin" w:fldLock="true"/></w:r><w:r><w:instrText>PAGE</w:instrText></w:r>
        <w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>6</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r></w:p>
        """)
        doc.append(.paragraph("Edit"))
        for version in [doc, try WordDocument(data: doc.data())] {
            let paragraph = try #require(version.paragraphs.first)
            let values = paragraph.content.compactMap { item -> String? in
                guard case .field(let field) = item else { return nil }
                return field.evaluatedText(pageNumber: 2, totalPages: 12)
            }
            #expect(values == ["3", "12", "5", "6"])
        }
    }

    @Test func htmlListItemIsABookmarkTarget() throws {
        var item = WordParagraph("Entry", list: WordListItem(kind: .numbered))
        item.bookmarks = ["target", "alias"]
        let link = WordParagraph(content: [.text(WordRun("Jump", hyperlink: "#target"))])
        let html = try WordDocument(blocks: [.paragraph(link), .paragraph(item)]).html()
        #expect(html.contains(##"href="#target""##))
        #expect(html.contains(#"<li id="target""#))
        #expect(html.contains(#"<a id="alias"></a>"#))
    }

    @Test func copiedPreservedElementKeepsRelationshipFragment() throws {
        func document(_ payload: String, fragment: String = "") throws -> WordDocument {
            let xml = WordFixtures.wrap(#"<w:altChunk r:id="rIdChunk"/>"#)
            var package = try OPCPackage(data: WordFixtures.package(document: xml))
            package.setBinaryPart("/word/embeddings/chunk.html", contentType: "text/html", data: Data(payload.utf8))
            package.addRelationship(
                from: Fixture.main, type: WordFixtures.rels + "aFChunk",
                target: "embeddings/chunk.html\(fragment)", preferredId: "rIdChunk"
            )
            return try WordDocument(data: package.serialize())
        }
        var target = try document("Original")
        let incoming = try document("Copied", fragment: "#section")
        let block = try #require(incoming.blocks.first)
        guard case .preserved = block else {
            Issue.record("Expected a preserved altChunk")
            return
        }
        target.append(block)
        let package = try OPCPackage(data: target.data())
        let body = try #require(try package.xmlPart(Fixture.main)?.root.firstChild(localName: "body"))
        let links: [(payload: String, target: String, path: String)] = try body.children(localName: "altChunk").map { chunk in
            let id = try #require(chunk[attribute: "r:id"])
            let link = try #require(package.relationships(for: Fixture.main).first { $0.id == id })
            let path = OPCPackage.resolveTarget(link.target, relativeTo: Fixture.main)
            #expect(package.contentType(forPart: path) == "text/html")
            let payload = String(decoding: try #require(package.partData(path)), as: UTF8.self)
            return (payload, link.target, path)
        }
        let original = try #require(links.first { $0.payload == "Original" })
        let copied = try #require(links.first { $0.payload == "Copied" })
        #expect(!original.target.contains("#section"))
        #expect(copied.target.hasSuffix("#section"))
        #expect(copied.path != original.path)
    }
}
