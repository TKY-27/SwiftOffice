import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX
import Testing

@Suite("The entries of SmartArt objects")
struct SmartArtDiagramTests {
    private static let namespace = "http://schemas.openxmlformats.org/drawingml/2006/diagram"
    private static let ids = "<dgm:relIds xmlns:dgm=\"\(namespace)\" r:dm=\"rIdData\" r:lo=\"rIdData\" r:qs=\"rIdData\" r:cs=\"rIdData\"/>"
    private static let graphic = "<a:graphic xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\">"
        + "<a:graphicData uri=\"\(namespace)\">\(ids)</a:graphicData></a:graphic>"

    private static func point(_ id: Int, _ text: String, type: String = "node", altText: String? = nil) -> String {
        let alternative = altText.map {
            "<dgm:extLst><a:ext uri=\"{E40237B7-FDA0-4F09-8148-C483321AD2D9}\"><dgm14:cNvPr "
                + "xmlns:dgm14=\"http://schemas.microsoft.com/office/drawing/2010/diagram\" "
                + "id=\"0\" name=\"\" descr=\"\($0)\"/></a:ext></dgm:extLst>"
        } ?? ""
        return "<dgm:pt modelId=\"\(id)\" type=\"\(type)\"><dgm:prSet/><dgm:t><a:bodyPr/><a:p><a:r><a:t>\(text)</a:t></a:r></a:p></dgm:t>"
            + alternative + "</dgm:pt>"
    }

    private static func link(_ parent: Int, _ child: Int, _ order: Int, type: String = "parOf") -> String {
        "<dgm:cxn modelId=\"\(900 + parent * 20 + child)\" type=\"\(type)\" "
            + "srcId=\"\(parent)\" destId=\"\(child)\" srcOrd=\"\(order)\" destOrd=\"0\"/>"
    }

    private static func model(_ points: String, _ links: String) throws -> SwiftOfficeCore.XMLDocument {
        try XMLTreeParser.parse(Data("""
        <dgm:dataModel xmlns:dgm="\(namespace)" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><dgm:ptLst>\
        <dgm:pt modelId="1" type="doc"><dgm:prSet loTypeId="urn:layout/process1" qsTypeId="urn:style/simple1" \
        csTypeId="urn:colors/accent1"/>\
        </dgm:pt>\(points)</dgm:ptLst><dgm:cxnLst>\(links)</dgm:cxnLst></dgm:dataModel>
        """.utf8), partName: "data1.xml", limits: .standard)
    }

    /// Plan has two entries below it, which the file lists in the wrong order. The points 8 and 9 only belong to the layout.
    private static func plan() throws -> SwiftOfficeCore.XMLDocument {
        try model(
            point(2, "Plan", altText: "The first step") + point(3, "Ship") + point(4, "Draft") + point(5, "Review", type: "asst")
                + point(8, "x", type: "pres") + point(9, "y", type: "parTrans"),
            link(1, 3, 1) + link(1, 2, 0) + link(2, 5, 1) + link(2, 4, 0) + link(2, 8, 0, type: "presOf") + link(3, 9, 0)
        )
    }

    private static func check(_ diagrams: [SmartArtDiagram]) throws {
        try #require(diagrams.count == 1)
        let diagram = diagrams[0]
        #expect(diagram.layoutID == "urn:layout/process1" && diagram.styleID == "urn:style/simple1"
            && diagram.colorID == "urn:colors/accent1")
        #expect(diagram.nodes.map(\.text) == ["Plan", "Ship"] && diagram.nodes[0].children.map(\.text) == ["Draft", "Review"])
        #expect(diagram.nodes[0].id == "2" && diagram.nodes[0].altText == "The first step" && diagram.nodes[1].children.isEmpty)
    }

    /// Puts the data beside a part that names it.
    private static func add(to package: inout OPCPackage, for part: String, folder: String) throws {
        try package.setXMLPart(
            "/\(folder)/diagrams/data1.xml", contentType: "application/vnd.openxmlformats-officedocument.drawingml.diagramData+xml",
                document: plan()
        )
        _ = package.addRelationship(
            from: part, type: OPCNamespaces.relationships + "/diagramData", target: "../diagrams/data1.xml", preferredId: "rIdData"
        )
    }

    private static func insert(_ xml: String, into part: String, before end: String, of package: inout OPCPackage) throws {
        let text = String(decoding: try #require(package.partData(part)), as: UTF8.self)
        let range = try #require(text.range(of: end, options: .backwards))
        package.setBinaryPart(part, contentType: package.contentType(forPart: part), data: Data(
            text.replacingCharacters(in: range, with: xml + end).utf8
        ))
    }

    @Test func slidesHaveThem() throws {
        var package = try OPCPackage(data: Presentation(slides: [Slide(title: "T")]).data())
        try Self.add(to: &package, for: "/ppt/slides/slide1.xml", folder: "ppt")
        try Self.insert("""
        <p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="9" name="Diagram"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr><p:xfrm>\
        <a:off x="0" y="0"/><a:ext cx="100000" cy="100000"/></p:xfrm>\(Self.graphic)</p:graphicFrame>
        """, into: "/ppt/slides/slide1.xml", before: "</p:spTree>", of: &package)
        var deck = try Presentation(data: package.serialize())
        try Self.check(deck.slides[0].smartArt)
        let data = try #require(package.partData("/ppt/diagrams/data1.xml"))
        deck.slides[0].title = "Changed"
        let saved = try deck.data()
        try Self.check(Presentation(data: saved).slides[0].smartArt)
        #expect(try OPCPackage(data: saved).partData("/ppt/diagrams/data1.xml") == data, "the part stays as it was")
        #expect(deck.replaceText("Draft", with: "Sketch") == 1 && deck.slides[0].smartArt[0].nodes[0].children[0].text == "Sketch")
    }

    @Test func wordDocumentsHaveThem() throws {
        var package = try OPCPackage(data: WordDocument(blocks: [.paragraph(WordParagraph("Text"))]).data())
        try package.setXMLPart(
            "/word/diagrams/data1.xml", contentType: "application/vnd.openxmlformats-officedocument.drawingml.diagramData+xml",
            document: Self.plan()
        )
        _ = package.addRelationship(
            from: "/word/document.xml", type: OPCNamespaces.relationships + "/diagramData",
                target: "diagrams/data1.xml", preferredId: "rIdData"
        )
        try Self.insert("""
        <w:p><w:r><w:drawing><wp:inline xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing">\
        <wp:extent cx="100000" cy="100000"/><wp:docPr id="1" name="D"/>\(Self.graphic)</wp:inline></w:drawing></w:r></w:p>
        """, into: "/word/document.xml", before: "<w:sectPr", of: &package)
        var document = try WordDocument(data: package.serialize())
        try Self.check(document.smartArt)
        document.append(.paragraph(WordParagraph("More")))
        try Self.check(WordDocument(data: document.data()).smartArt)
    }

    @Test func sheetsHaveThem() throws {
        var sheet = Worksheet(name: "S")
        sheet["A1"] = Cell(.number(1))
        sheet.addPicture(
            ImageAsset(data: try PNGCodec.encodeRGBA(width: 1, height: 1, rgba: [0, 0, 0, 255])), at: try CellAddress("B2"),
            size: .pt(width: 9, height: 9)
        )
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let drawing = try #require(package.partPaths.first { $0.hasPrefix("/xl/drawings/drawing") })
        try Self.add(to: &package, for: drawing, folder: "xl")
        try Self.insert("""
        <xdr:oneCellAnchor><xdr:from><xdr:col>1</xdr:col><xdr:colOff>0</xdr:colOff>\
        <xdr:row>1</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from>\
        <xdr:ext cx="100000" cy="100000"/><xdr:graphicFrame macro=""><xdr:nvGraphicFramePr>\
        <xdr:cNvPr id="9" name="D"/><xdr:cNvGraphicFramePr/>\
        </xdr:nvGraphicFramePr><xdr:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/></xdr:xfrm>\
        \(Self.graphic)</xdr:graphicFrame><xdr:clientData/>\
        </xdr:oneCellAnchor>
        """, into: drawing, before: "</xdr:wsDr>", of: &package)
        var book = try Workbook(data: package.serialize())
        try Self.check(book.sheets[0].smartArt)
        book.sheets[0]["A1"] = Cell(.number(2))
        try Self.check(Workbook(data: book.data()).sheets[0].smartArt)
        #expect(Worksheet(name: "New").smartArt.isEmpty)
    }

    @Test func damagedConnectionsAreHarmless() throws {
        let circle = try Self.model(Self.point(2, "A") + Self.point(3, "B"), Self.link(1, 2, 0) + Self.link(2, 3, 0) + Self.link(3, 2, 0))
        #expect(SmartArtDiagram(circle.root)?.nodes.first?.children.first?.children.isEmpty == true)
        let chain = try Self.model(
            (2..<20_000).map { Self.point($0, "x") }.joined(), (1..<19_999).map { Self.link($0, $0 + 1, 0) }.joined()
        )
        var (depth, nodes) = (0, SmartArtDiagram(chain.root)?.nodes ?? [])
        while let first = nodes.first { (depth, nodes) = (depth + 1, first.children) }
        #expect(depth == 64)
        #expect(SmartArtDiagram(SwiftOfficeCore.XMLElement("dgm:dataModel")) == nil
            && SmartArtDiagram(SwiftOfficeCore.XMLElement("a:p")) == nil)
    }
}
