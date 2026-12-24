import Foundation
@testable import SwiftOffice
@testable import SwiftOfficeCore
import SwiftXLSX
import Testing

/// Content that is written so that a sanitizer may look past it, while Office still reads it.
enum EvasionThreats {
    private static let vmlType = "application/vnd.openxmlformats-officedocument.vmlDrawing"

    private static func vml(_ content: String, before: String = "") -> @Sendable (inout OPCPackage) throws -> Void {
        { pkg in
            pkg.add("/xl/drawings/vmlDrawing9.vml", vmlType,
                    "\(before)<xml xmlns:v=\"\(OOX.vml)\" xmlns:x=\"urn:schemas-microsoft-com:office:excel\">"
                        + "<v:shape id=\"LH\">\(content)</v:shape></xml>")
            pkg.link(SheetThreats.sheet, "vmlDrawing", id: "rIdV", to: "../drawings/vmlDrawing9.vml")
            try pkg.insert("<legacyDrawingHF r:id=\"rIdV\" xmlns:r=\"\(OOX.rel)\"/>", before: "</worksheet>", in: SheetThreats.sheet)
        }
    }

    static let sheets: [Threat] = [
        Threat(name: "function after an escaped character in a column name", promise: .linksAndHidden, forbidden: ["WEBSERVICE"],
               kept: ["777"], inject: SheetThreats.cells(
                   "<row r=\"9\"><c r=\"A9\"><f>Sales[a'#THREAT]&amp;WEBSERVICE(A1)</f><v>777</v></c></row>"
               )),
        Threat(name: "VML after a long run of spaces", promise: .linksAndHidden,
               inject: vml("<v:imagedata src=\"\(OPCPackage.url)\"/>", before: String(repeating: " ", count: 80))),
        Threat(name: "VML with a comment that looks like a web page", promise: .linksAndHidden,
               inject: vml("<v:imagedata src=\"\(OPCPackage.url)\"/>", before: "<!-- <!doctype html> -->")),
        Threat(name: "form control formulas in VML", promise: .linksAndHidden,
               inject: vml("<x:ClientData ObjectType=\"Button\"><x:FmlaMacro>'\\\\example.invalid\\[THREAT.xlsm]'!m</x:FmlaMacro>"
                   + "</x:ClientData>")),
        Threat(name: "chart stored in the folder of custom XML", promise: .linksAndHidden, forbidden: ["[1]"]) { pkg in
            pkg.add("/customXml/chart1.xml", "application/vnd.openxmlformats-officedocument.drawingml.chart+xml",
                    "<c:chartSpace xmlns:c=\"\(OOX.chart)\"><c:chart><c:plotArea><c:barChart><c:barDir val=\"col\"/>"
                        + "<c:ser><c:idx val=\"0\"/><c:order val=\"0\"/><c:val><c:numRef><c:f>[1]THREAT!$A$1</c:f></c:numRef></c:val>"
                        + "</c:ser></c:barChart></c:plotArea>"
                        + "</c:chart></c:chartSpace>")
            try SheetThreats.addDrawing(&pkg, "<xdr:graphicFrame macro=\"\"><xdr:nvGraphicFramePr><xdr:cNvPr id=\"2\" name=\"KEPT\"/>"
                + "<xdr:cNvGraphicFramePr/></xdr:nvGraphicFramePr><xdr:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"0\" cy=\"0\"/></xdr:xfrm>"
                + "<a:graphic><a:graphicData uri=\"\(OOX.chart)\"><c:chart xmlns:c=\"\(OOX.chart)\" r:id=\"rIdChart\"/></a:graphicData>"
                + "</a:graphic></xdr:graphicFrame>")
            pkg.link("/xl/drawings/drawing1.xml", "chart", id: "rIdChart", to: "/customXml/chart1.xml")
        }
    ]

    static let words: [Threat] = [
        Threat(name: "field code in ordinary text elements", promise: .linksAndHidden, forbidden: ["INCLUDEPICTURE"], kept: ["KEPT"],
               inject: WordThreats.body(
                   "<w:p><w:r><w:fldChar w:fldCharType=\"begin\"/></w:r><w:r><w:t>INCLUDEPICTURE \"\(OPCPackage.url)\"</w:t></w:r>"
                       + "<w:r><w:fldChar w:fldCharType=\"separate\"/></w:r>\(WordThreats.run("KEPT"))"
                       + "<w:r><w:fldChar w:fldCharType=\"end\"/></w:r></w:p>"
               )),
        Threat(name: "field verb followed by a curly quote", promise: .linksAndHidden, forbidden: ["INCLUDEPICTURE"], kept: ["KEPT"],
               inject: WordThreats.body(
                   "<w:p><w:fldSimple w:instr=\"INCLUDEPICTURE\u{201C}\(OPCPackage.url)\u{201D}\">"
                       + "\(WordThreats.run("KEPT"))</w:fldSimple></w:p>"
               )),
        Threat(name: "smart tag and schema download addresses", promise: .linksAndHidden) { pkg in
            try pkg.insert("<w:smartTagType w:namespaceuri=\"urn:x\" w:name=\"n\" w:url=\"\(OPCPackage.url)\"/>"
                + "<sl:schemaLibrary xmlns:sl=\"http://schemas.openxmlformats.org/schemaLibrary/2006/main\"><sl:schema sl:uri=\"urn:x\""
                + " sl:manifestLocation=\"\(OPCPackage.url)\"/></sl:schemaLibrary>", before: "</w:settings>", in: "/word/settings.xml")
        },
        Threat(name: "SVG style with an image set", promise: .linksAndHidden, kept: ["KEPT"]) { pkg in
            try svg(&pkg, "<rect id=\"KEPT\" style=\"mask-image:image-set('\(OPCPackage.url)' 1x)\"/>")
        },
        Threat(name: "SVG with web page elements", promise: .linksAndHidden, kept: ["KEPT"]) { pkg in
            try svg(&pkg, "<rect id=\"KEPT\"/><h:img xmlns:h=\"http://www.w3.org/1999/xhtml\" srcset=\"\(OPCPackage.url) 1x\"/>")
        }
    ]

    private static func svg(_ pkg: inout OPCPackage, _ content: String) throws {
        pkg.add("/word/media/a.svg", "image/svg+xml", "<svg xmlns=\"http://www.w3.org/2000/svg\">\(content)</svg>")
        pkg.link(WordThreats.main, "image", id: "rIdSVG", to: "media/a.svg")
        try pkg.insert("<w:p><w:r><w:pict><v:shape xmlns:v=\"\(OOX.vml)\"><v:imagedata r:id=\"rIdSVG\" xmlns:r=\"\(OOX.rel)\"/></v:shape>"
            + "</w:pict></w:r></w:p>", before: "<w:sectPr", in: WordThreats.main)
    }
}

@Suite("Sanitizer evasion")
struct SanitizerEvasionTests {
    @Test("Excel", arguments: EvasionThreats.sheets, [Profile.strict, .maximum])
    func workbook(threat: Threat, profile: Profile) throws {
        try CoverageCheck.run(threat, profile, base: Fixture.workbook())
    }

    @Test("Word", arguments: EvasionThreats.words, [Profile.strict])
    func word(threat: Threat, profile: Profile) throws {
        try CoverageCheck.run(threat, profile, base: Fixture.word())
    }

    @Test("An embedded document that cannot be read is refused instead of kept unchecked")
    func damagedEmbeddedDocument() throws {
        var inner = try OPCPackage(data: Fixture.hostileWorkbook())
        inner.add("/xl/_rels/other.xml.rels", OPCContentTypes.relationships,
                  "<Relationships><Relationship Id=\"r1\" Target=\"x\"/></Relationships>")
        var package = try Fixture.word()
        package.setBinaryPart("/word/embeddings/inner.xlsx", contentType: OPCContentTypes.xlsx, data: try inner.serialize())
        package.link(WordThreats.main, "package", id: "rIdInner", to: "embeddings/inner.xlsx")
        #expect(throws: OfficeError.self) {
            try OfficeDocument(data: package.serialize()).sanitized(options: .strict)
        }
    }
}
