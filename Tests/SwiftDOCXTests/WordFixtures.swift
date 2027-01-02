import Foundation
import SwiftDOCX

/// Hand-written WordprocessingML, shaped like Word's own output, used as an independent oracle.
enum WordFixtures {
    static let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    static let r = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static let rels = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"

    /// 1x1 PNG.
    static let png = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    )!

    static let customXML = Data("<root><keep>me</keep></root>".utf8)

    static let styles = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:styles xmlns:w="\(w)">
      <w:style w:type="paragraph" w:default="1" w:styleId="Standard"><w:name w:val="Normal"/></w:style>
      <w:style w:type="paragraph" w:styleId="berschrift1"><w:name w:val="heading 1"/><w:basedOn w:val="Standard"/></w:style>
      <w:style w:type="paragraph" w:styleId="Titel"><w:name w:val="Title"/></w:style>
      <w:style w:type="character" w:styleId="Hyperlink"><w:name w:val="Hyperlink"/></w:style>
      <w:style w:type="paragraph" w:styleId="Zitat"><w:name w:val="Quote"/></w:style>
      <w:style w:type="paragraph" w:styleId="ListBullet"><w:name w:val="List Bullet"/>
        <w:pPr><w:numPr><w:numId w:val="7"/></w:numPr></w:pPr></w:style>
    </w:styles>
    """

    static let numbering = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:numbering xmlns:w="\(w)">
      <w:abstractNum w:abstractNumId="3"><w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/><w:lvlText w:val="➤"/></w:lvl>
        <w:lvl w:ilvl="1"><w:numFmt w:val="decimal"/></w:lvl></w:abstractNum>
      <w:abstractNum w:abstractNumId="4"><w:lvl w:ilvl="0"><w:numFmt w:val="upperRoman"/></w:lvl></w:abstractNum>
      <w:num w:numId="7"><w:abstractNumId w:val="3"/></w:num>
      <w:num w:numId="9"><w:abstractNumId w:val="4"/></w:num>
    </w:numbering>
    """

    static let document = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:document xmlns:w="\(w)" xmlns:r="\(r)"
      xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
      xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
      xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"
      xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"
      xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml" mc:Ignorable="w14">
    <w:body>
      <w:p><w:pPr><w:pStyle w:val="Titel"/></w:pPr><w:r><w:t>Quarterly Report</w:t></w:r></w:p>
      <w:p><w:pPr><w:pStyle w:val="berschrift1"/></w:pPr><w:r><w:t>Summary</w:t></w:r></w:p>
      <w:p><w:pPr><w:jc w:val="both"/><w:spacing w:before="120" w:after="240" w:line="360" \
    w:lineRule="auto"/><w:ind w:left="720" w:hanging="360"/></w:pPr>
        <w:r><w:t xml:space="preserve">Revenue </w:t></w:r><w:proofErr w:type="spellStart"/>\
    <w:r><w:t>grew</w:t></w:r><w:proofErr w:type="spellEnd"/>
        <w:r><w:rPr><w:b/><w:i w:val="0"/><w:color w:val="FF0000"/><w:sz w:val="28"/>
      <w:rFonts w:ascii="Georgia"/><w:highlight w:val="yellow"/><w:u w:val="single"/></w:rPr>\
    <w:t xml:space="preserve"> strongly</w:t></w:r>
        <w:del><w:r><w:delText>deleted</w:delText></w:r></w:del>
        <w:ins><w:r><w:t>.</w:t></w:r></w:ins>
        <w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText>PAGE</w:instrText></w:r>
    <w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>1</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r>
        <w:r><w:tab/><w:t>H</w:t></w:r><w:r><w:rPr><w:vertAlign w:val="subscript"/></w:rPr><w:t>2</w:t></w:r>\
    <w:r><w:t>O</w:t><w:br/><w:t>next</w:t></w:r>
      </w:p>
      <w:p><w:hyperlink r:id="rIdLink"><w:r><w:rPr><w:rStyle w:val="Hyperlink"/></w:rPr><w:t>Example</w:t></w:r></w:hyperlink>
        <w:r><w:t xml:space="preserve"> and </w:t></w:r>\
    <w:hyperlink w:anchor="Summary"><w:r><w:t>back</w:t></w:r></w:hyperlink></w:p>
      <w:p><w:pPr><w:pStyle w:val="ListBullet"/></w:pPr><w:r><w:t>Styled bullet</w:t></w:r></w:p>
      <w:p><w:pPr><w:numPr><w:ilvl w:val="1"/><w:numId w:val="7"/></w:numPr></w:pPr><w:r><w:t>Nested number</w:t></w:r></w:p>
      <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="9"/></w:numPr></w:pPr><w:r><w:t>Roman</w:t></w:r></w:p>
      <w:p><w:pPr><w:pStyle w:val="Zitat"/></w:pPr><w:r><w:t>Quoted</w:t></w:r></w:p>
      <w:p><w:r><w:br w:type="page"/></w:r></w:p>
      <w:sdt><w:sdtContent>
      <w:tbl><w:tblPr><w:tblStyle w:val="TableGrid"/></w:tblPr>\
    <w:tblGrid><w:gridCol w:w="2880"/><w:gridCol w:w="2880"/><w:gridCol w:w="1440"/></w:tblGrid>
        <w:tr><w:trPr><w:tblHeader/></w:trPr>
          <w:tc><w:tcPr><w:gridSpan w:val="2"/><w:shd w:val="clear" w:fill="D9E2F3"/></w:tcPr>\
    <w:p><w:r><w:t>Region</w:t></w:r></w:p></w:tc>
          <w:tc><w:tcPr><w:vMerge w:val="restart"/></w:tcPr><w:p><w:r><w:t>Total</w:t></w:r></w:p></w:tc></w:tr>
        <w:tr><w:tc><w:p><w:r><w:t>EU</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>US</w:t></w:r></w:p></w:tc>
          <w:tc><w:tcPr><w:vMerge/></w:tcPr><w:p/></w:tc></w:tr>
      </w:tbl>
      </w:sdtContent></w:sdt>
      <w:p><w:r><w:drawing><wp:inline><wp:extent cx="1270000" cy="635000"/><wp:docPr id="5" name="Picture 5" descr="Logo"/>
        <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic>
        <pic:blipFill><a:blip r:embed="rIdImg"/></pic:blipFill></pic:pic>\
    </a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>
      <w:sectPr><w:headerReference w:type="first" r:id="rIdHdrFirst"/><w:headerReference w:type="default" r:id="rIdHdr"/>
        <w:pgSz w:w="16838" w:h="11906" w:orient="landscape"/>
        <w:pgMar w:top="1440" w:right="1080" w:bottom="1440" w:left="1080" w:header="708" w:footer="708" w:gutter="0"/>
        <w:cols w:space="708"/><w:titlePg/></w:sectPr>
    </w:body>
    </w:document>
    """

    static func headerXML(_ text: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:hdr xmlns:w="\(w)"><w:p><w:r><w:t>\(text)</w:t></w:r></w:p></w:hdr>
        """
    }

    /// A Word-shaped package with styles, numbering, header, image, hyperlink and a custom XML
    /// part that SwiftDOCX does not model.
    static func package(
        document: String = document,
        styles: String = styles,
        numbering: String = numbering,
        settings: String? = nil,
        footnotes: String? = nil
    ) throws -> Data {
        var package = OPCPackage()
        func part(_ path: String, _ type: String, _ xml: String) {
            package.setBinaryPart(path, contentType: type, data: Data(xml.utf8))
        }
        let wml = "application/vnd.openxmlformats-officedocument.wordprocessingml."
        part("/word/document.xml", wml + "document.main+xml", document)
        part("/word/styles.xml", wml + "styles+xml", styles)
        part("/word/numbering.xml", wml + "numbering+xml", numbering)
        if let settings { part("/word/settings.xml", wml + "settings+xml", settings) }
        if let footnotes { part("/word/footnotes.xml", wml + "footnotes+xml", footnotes) }
        part("/word/header1.xml", wml + "header+xml", headerXML("Default header"))
        part("/word/header2.xml", wml + "header+xml", headerXML("First header"))
        package.setBinaryPart("/word/media/image1.png", defaultExtensionType: ("png", "image/png"), data: png)
        package.setBinaryPart("/customXml/item1.xml", data: customXML)

        package.addRelationship(from: "/", type: rels + "officeDocument", target: "word/document.xml")
        let main = "/word/document.xml"
        package.addRelationship(from: main, type: rels + "styles", target: "styles.xml")
        package.addRelationship(from: main, type: rels + "numbering", target: "numbering.xml")
        if settings != nil { package.addRelationship(from: main, type: rels + "settings", target: "settings.xml") }
        if footnotes != nil { package.addRelationship(from: main, type: rels + "footnotes", target: "footnotes.xml") }
        package.addRelationship(from: main, type: rels + "customXml", target: "../customXml/item1.xml")
        package.addRelationship(from: main, type: rels + "header", target: "header1.xml", preferredId: "rIdHdr")
        package.addRelationship(from: main, type: rels + "header", target: "header2.xml", preferredId: "rIdHdrFirst")
        package.addRelationship(from: main, type: rels + "image", target: "media/image1.png", preferredId: "rIdImg")
        package.addRelationship(from: main, type: rels + "hyperlink", target: "https://example.com/a?b=1",
                                isExternal: true, preferredId: "rIdLink")
        return try package.serialize()
    }

    /// `body` wrapped in a `w:document` with the usual namespaces.
    static func wrap(_ body: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="\(w)" xmlns:r="\(r)"
          xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
          xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
          xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"
          xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"
          xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml" mc:Ignorable="w14"><w:body>\(body)</w:body></w:document>
        """
    }

    static func wrapStyles(_ inner: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="\(w)">\(inner)</w:styles>
        """
    }

    static func wrapNumbering(_ inner: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:numbering xmlns:w="\(w)">\(inner)</w:numbering>
        """
    }

    static func paragraphs(_ blocks: [WordBlock]) -> [WordParagraph] {
        blocks.compactMap { if case .paragraph(let p) = $0 { p } else { nil } }
    }

    static func tables(_ blocks: [WordBlock]) -> [WordTable] {
        blocks.compactMap { if case .table(let t) = $0 { t } else { nil } }
    }
}

extension WordDocument {
    /// The laid-out pages, for tests that look at more than one.
    func allPages() throws -> [OfficePage] {
        let pages = try pages()
        return try (0..<pages.count).map { try pages.page(at: $0) }
    }
}

func testDate(_ text: String) -> Date? { ISO8601DateFormatter().date(from: text) }
