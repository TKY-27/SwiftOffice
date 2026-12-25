import Foundation
@testable import SwiftOffice
@testable import SwiftOfficeCore

/// Harmless Word documents, each with one feature that docs/SECURITY.md promises to remove.
enum WordThreats {
    static let main = "/word/document.xml"
    static let r = "xmlns:r=\"\(OOX.rel)\""

    static let all: [Threat] = shared + revisions + links + fields + hidden + cleanRoom

    static func run(_ text: String, _ properties: String = "") -> String {
        "<w:r>\(properties.isEmpty ? "" : "<w:rPr>\(properties)</w:rPr>")<w:t>\(text)</w:t></w:r>"
    }

    static func body(_ xml: String) -> @Sendable (inout OPCPackage) throws -> Void {
        { try $0.insert(xml, before: "<w:sectPr", in: main) }
    }

    static func textBox(_ content: String) -> String {
        "<w:r><w:pict><v:shape xmlns:v=\"\(OOX.vml)\" style=\"width:100pt;height:50pt\"><v:textbox><w:txbxContent>"
            + "\(content)</w:txbxContent></v:textbox></v:shape></w:pict></w:r>"
    }

    // MARK: Metadata, comments

    static let shared: [Threat] = [
        Threat(name: "document properties and thumbnail", promise: .everyProfile) { $0.addProperties() },
        Threat(name: "numbers of editing sessions", promise: .everyProfile, forbidden: ["rsid"], kept: ["KEPT"]) { pkg in
            try body("<w:p w:rsidR=\"THREAT\" w:rsidRDefault=\"THREAT\"><w:r w:rsidRPr=\"THREAT\"><w:t>KEPT</w:t></w:r></w:p>")(&pkg)
            try pkg.insert("<w:rsids><w:rsidRoot w:val=\"THREAT\"/><w:rsid w:val=\"THREAT\"/></w:rsids>",
                           before: "</w:settings>", in: "/word/settings.xml")
        },
        Threat(name: "printer settings", promise: .everyProfile, forbidden: ["printerSettings"]) { pkg in
            pkg.addPrinterSettings(from: main)
            try pkg.insert("<w:printerSettings \(r) r:id=\"rIdPrinter\"/>", before: "</w:sectPr>", in: main)
        },
        Threat(name: "comments, comment extensions and people", promise: .everyProfile,
               forbidden: ["commentReference", "commentRangeStart"], kept: ["KEPT"]) { pkg in
            let w = "xmlns:w=\"\(OOX.word)\""
            pkg.add("/word/comments.xml", OOX.wordType + "comments+xml",
                    "<w:comments \(w)><w:comment w:id=\"7\" w:author=\"THREAT\" w:initials=\"THREAT\"><w:p>\(run("THREAT"))</w:p>"
                        + "</w:comment></w:comments>")
            pkg.add("/word/commentsExtended.xml", OOX.wordType + "commentsExtended+xml",
                    "<w15:commentsEx xmlns:w15=\"\(OOX.ms)/word/2012/wordml\"><w15:commentEx w15:paraId=\"THREAT\"/></w15:commentsEx>")
            pkg.add("/word/people.xml", OOX.wordType + "people+xml",
                    "<w15:people xmlns:w15=\"\(OOX.ms)/word/2012/wordml\"><w15:person w15:author=\"THREAT\"/></w15:people>")
            pkg.link(main, "comments", id: "rIdC1", to: "comments.xml")
            pkg.link(main, "\(OOX.ms)/2011/relationships/commentsExtended", id: "rIdC2", to: "commentsExtended.xml")
            pkg.link(main, "\(OOX.ms)/2011/relationships/people", id: "rIdC3", to: "people.xml")
            let marks = "<w:p><w:commentRangeStart w:id=\"7\"/>\(run("KEPT"))<w:commentRangeEnd w:id=\"7\"/>"
                + "<w:r><w:commentReference w:id=\"7\"/></w:r></w:p>"
            try pkg.insert(marks, before: "<w:sectPr", in: main)
            try pkg.insert(marks, before: "</w:hdr>", in: "/word/header1.xml")
        }
    ]

    // MARK: Tracked revisions

    private static let who = "w:id=\"90\" w:author=\"THREAT\" w:date=\"2026-01-01T00:00:00Z\""
    private static let deleted = "<w:del \(who)><w:r><w:delText>THREAT</w:delText></w:r></w:del>"
    private static let inserted = "<w:ins \(who)>\(run("KEPT"))</w:ins>"

    static let revisions: [Threat] = [
        Threat(name: "insertions, deletions and moves", promise: .everyProfile, kept: ["KEPT", "MOVED"], inject: body(
            "<w:p>\(deleted)\(inserted)<w:moveFromRangeStart \(who) w:name=\"m\"/><w:moveFrom \(who)>\(run("THREAT"))</w:moveFrom>"
                + "<w:moveFromRangeEnd w:id=\"90\"/><w:moveTo \(who)>\(run("MOVED"))</w:moveTo></w:p>"
        )),
        Threat(name: "insertion that declares its own prefix", promise: .everyProfile, kept: ["KEPT"], inject: body(
            "<w:p><w:ins \(who) xmlns:q=\"\(OOX.word)\"><q:r><q:t>KEPT</q:t></q:r></w:ins></w:p>"
        )),
        Threat(name: "table whose rows are in a content control", promise: .everyProfile, kept: ["KEPT", "<w:tr"], inject: body(
            "<w:p>\(deleted)</w:p><w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w=\"5000\"/></w:tblGrid><w:sdt><w:sdtContent><w:tr><w:tc>"
                + "<w:p>\(run("KEPT"))</w:p></w:tc></w:tr></w:sdtContent></w:sdt></w:tbl>"
        )),
        Threat(name: "deleted paragraph mark", promise: .everyProfile,
               forbidden: ["FIRST</w:t></w:r></w:p>"], kept: ["FIRST", "SECOND"], inject: body(
            "<w:p><w:pPr><w:rPr><w:del \(who)/></w:rPr></w:pPr>\(run("FIRST"))</w:p><w:p>\(run("SECOND"))</w:p>"
        )),
        Threat(name: "property change records", promise: .everyProfile, kept: ["KEPT"], inject: body(
            "<w:p><w:pPr><w:rPr><w:ins \(who)/></w:rPr><w:pPrChange \(who)><w:pPr/></w:pPrChange></w:pPr>"
                + "<w:r><w:rPr><w:b/><w:rPrChange \(who)><w:rPr/></w:rPrChange></w:rPr><w:t>KEPT</w:t></w:r></w:p>"
        )),
        Threat(name: "revisions in header, footnote, endnote and text box", promise: .everyProfile, kept: ["KEPT"]) { pkg in
            let paragraph = "<w:p>\(deleted)\(inserted)</w:p>"
            try pkg.insert(paragraph, before: "</w:hdr>", in: "/word/header1.xml")
            try pkg.insert(paragraph, before: "</w:footnote>", in: "/word/footnotes.xml")
            try pkg.insert(paragraph, before: "</w:endnote>", in: "/word/endnotes.xml")
            try pkg.insert("<w:p>\(textBox(paragraph))</w:p>", before: "<w:sectPr", in: main)
        },
        Threat(name: "revised table rows, cells and properties", promise: .everyProfile, kept: ["KEPT"], inject: body(
            "<w:tbl><w:tblPr><w:tblPrChange \(who)><w:tblPr/></w:tblPrChange></w:tblPr><w:tblGrid><w:gridCol w:w=\"2000\"/></w:tblGrid>"
                + "<w:tr><w:trPr><w:ins \(who)/></w:trPr><w:tc><w:tcPr><w:tcPrChange \(who)><w:tcPr/></w:tcPrChange></w:tcPr>"
                + "<w:p>\(run("KEPT"))</w:p></w:tc></w:tr>"
                + "<w:tr><w:trPr><w:del \(who)/></w:trPr><w:tc><w:p>\(run("THREAT"))</w:p></w:tc></w:tr></w:tbl><w:p/>"
        )),
        Threat(name: "revisions with a renamed prefix", promise: .everyProfile, kept: ["KEPT"], inject: body(
            "<x:p xmlns:x=\"\(OOX.word)\"><x:del x:id=\"91\" x:author=\"THREAT\"><x:r><x:delText>THREAT</x:delText></x:r></x:del>"
                + "<x:ins x:id=\"92\" x:author=\"THREAT\"><x:r><x:t>KEPT</x:t></x:r></x:ins></x:p>"
        )),
        Threat(name: "section change record", promise: .everyProfile) {
            try $0.replace("</w:sectPr>", with: "<w:sectPrChange \(who)><w:sectPr/></w:sectPrChange></w:sectPr>", in: main)
        }
    ]

    // MARK: External relationships and active references

    private static let hyperlink = "<w:p><w:hyperlink r:id=\"rIdT\">\(run("KEPT"))</w:hyperlink></w:p>"
    private static let picture = "<w:p><w:r><w:pict><v:shape xmlns:v=\"\(OOX.vml)\"><v:imagedata r:id=\"rIdT\"/></v:shape></w:pict>"
        + "</w:r>\(run("KEPT"))</w:p>"

    private static func linked(_ name: String, _ path: String, _ anchor: String, _ xml: String, _ type: String) -> Threat {
        Threat(name: name, promise: .linksAndHidden, kept: ["KEPT"]) { pkg in
            try pkg.insert(xml, before: anchor, in: path)
            pkg.link(path, type, id: "rIdT")
        }
    }

    private static func drawing(_ hlink: String, _ blip: String = "") -> String {
        "<w:drawing><wp:inline xmlns:wp=\"\(OOX.wpDrawing)\"><wp:extent cx=\"100\" cy=\"100\"/>"
            + "<wp:docPr id=\"40\" name=\"KEPT\">\(hlink)</wp:docPr><a:graphic xmlns:a=\"\(OPCNamespaces.drawingML)\">"
            + "<a:graphicData uri=\"\(OOX.picture)\"><pic:pic xmlns:pic=\"\(OOX.picture)\"><pic:nvPicPr><pic:cNvPr id=\"41\" name=\"p\"/>"
            + "<pic:cNvPicPr/></pic:nvPicPr><pic:blipFill>\(blip)</pic:blipFill><pic:spPr/></pic:pic></a:graphicData></a:graphic>"
            + "</wp:inline></w:drawing>"
    }

    static let links: [Threat] = [
        linked("hyperlink in body", main, "<w:sectPr", hyperlink, "hyperlink"),
        linked("hyperlink in header", "/word/header1.xml", "</w:hdr>", hyperlink, "hyperlink"),
        linked("hyperlink in footer", "/word/footer1.xml", "</w:ftr>", hyperlink, "hyperlink"),
        linked("hyperlink in footnote", "/word/footnotes.xml", "</w:footnote>", hyperlink, "hyperlink"),
        linked("hyperlink in endnote", "/word/endnotes.xml", "</w:endnote>", hyperlink, "hyperlink"),
        linked("VML picture in header", "/word/header1.xml", "</w:hdr>", picture, "image"),
        linked("linked picture and drawing hyperlink", main, "<w:sectPr",
               "<w:p><w:r>\(drawing("<a:hlinkClick xmlns:a=\"\(OPCNamespaces.drawingML)\" r:id=\"rIdT\"/>", "<a:blip r:link=\"rIdT\"/>"))"
                   + "</w:r>\(run("KEPT"))</w:p>", "image"),
        Threat(name: "both branches of mc:AlternateContent", promise: .linksAndHidden, kept: ["VISIBLE"]) { pkg in
            let branch = drawing("<a:hlinkClick xmlns:a=\"\(OPCNamespaces.drawingML)\" r:id=\"rIdT\"/>")
            let xml = "<w:p><w:r><mc:AlternateContent xmlns:mc=\"\(OOX.mc)\"><mc:Choice xmlns:wps=\"\(OOX.wps)\" Requires=\"wps\">\(branch)"
                + "</mc:Choice><mc:Fallback><w:pict><v:shape xmlns:v=\"\(OOX.vml)\" href=\"\(OPCPackage.url)\"/></w:pict></mc:Fallback>"
                + "</mc:AlternateContent></w:r></w:p>"
            try pkg.insert(xml, before: "<w:sectPr", in: main)
            pkg.link(main, "hyperlink", id: "rIdT")
        },
        Threat(name: "VML attributes that name a URL directly", promise: .linksAndHidden, kept: ["KEPT"],
               keptOnlyInStrict: true, inject: body(
            "<w:p><w:r><w:pict><v:shape xmlns:v=\"\(OOX.vml)\" xmlns:o=\"\(OOX.vmlOffice)\" id=\"KEPT\" href=\"\(OPCPackage.url)\">"
                + "<v:imagedata src=\"\(OPCPackage.url)\" o:href=\"\(OPCPackage.url)\"/><v:fill src=\"\\\\THREAT\\share\\x.png\"/>"
                + "</v:shape></w:pict></w:r></w:p>"
        )),
        Threat(name: "attached template", promise: .linksAndHidden, forbidden: ["attachedTemplate"]) { pkg in
            try pkg.insert("<w:attachedTemplate \(r) r:id=\"rIdT\"/>", before: "</w:settings>", in: "/word/settings.xml")
            pkg.link("/word/settings.xml", "attachedTemplate", id: "rIdT", to: "https://example.invalid/THREAT.dotm")
        },
        Threat(name: "mail merge source and XSLT transform", promise: .linksAndHidden, forbidden: ["mailMerge"]) { pkg in
            let xml = "<w:mailMerge><w:mainDocumentType w:val=\"formLetters\"/><w:connectString w:val=\"Data Source=THREAT\"/>"
                + "<w:query w:val=\"SELECT * FROM THREAT\"/><w:dataSource \(r) r:id=\"rIdT\"/></w:mailMerge>"
                + "<w:saveThroughXslt \(r) r:id=\"rIdX\" w:solutionID=\"THREAT\"/>"
            try pkg.insert(xml, before: "<w:footnotePr", in: "/word/settings.xml")
            pkg.link("/word/settings.xml", "mailMergeSource", id: "rIdT")
            pkg.link("/word/settings.xml", "transform", id: "rIdX")
        },
        Threat(name: "frameset in web settings", promise: .linksAndHidden, forbidden: ["frameset"]) { pkg in
            pkg.add("/word/webSettings.xml", OOX.wordType + "webSettings+xml",
                    "<w:webSettings xmlns:w=\"\(OOX.word)\" \(r)><w:frameset><w:frame><w:sourceFileName r:id=\"rIdT\"/></w:frame>"
                        + "</w:frameset>"
                        + "</w:webSettings>")
            pkg.link(main, "webSettings", id: "rIdW", to: "webSettings.xml")
            pkg.link("/word/webSettings.xml", "frame", id: "rIdT")
        },
        Threat(name: "altChunk with its imported part", promise: .linksAndHidden, forbidden: ["altChunk"]) { pkg in
            pkg.add("/word/afchunk.html", "text/html", "<html><body>THREAT<img src=\"\(OPCPackage.url)\"></body></html>")
            pkg.link(main, "aFChunk", id: "rIdT", to: "afchunk.html")
            try pkg.insert("<w:altChunk r:id=\"rIdT\"/>", before: "<w:sectPr", in: main)
        },
        linked("subdocument", main, "<w:sectPr", "<w:p><w:subDoc r:id=\"rIdT\"/>\(run("KEPT"))</w:p>", "subDocument"),
        Threat(name: "linked OLE object", promise: .linksAndHidden, forbidden: ["OLEObject"], kept: ["KEPT"]) { pkg in
            let xml = "<w:p><w:r><w:object><v:shape xmlns:v=\"\(OOX.vml)\" id=\"KEPT\"/>"
                + "<o:OLEObject xmlns:o=\"\(OOX.vmlOffice)\" Type=\"Link\""
                + " ProgID=\"Excel.Sheet.12\" ShapeID=\"KEPT\" DrawAspect=\"Content\" r:id=\"rIdT\" UpdateMode=\"Always\">"
                + "<o:LinkType>EnhancedMetaFile</o:LinkType><o:FieldCodes>\\f THREAT</o:FieldCodes></o:OLEObject></w:object></w:r>"
                + "\(run("KEPT"))</w:p>"
            try pkg.insert(xml, before: "<w:sectPr", in: main)
            pkg.link(main, "oleObject", id: "rIdT")
        },
        Threat(name: "chart with an external workbook", promise: .linksAndHidden, forbidden: ["autoUpdate val=\"1\""]) { pkg in
            try addChart(&pkg, tail: "<c:externalData r:id=\"rIdT\"><c:autoUpdate val=\"1\"/></c:externalData>")
            pkg.link("/word/charts/chart1.xml", "oleObject", id: "rIdT")
        },
        Threat(name: "online video frame", promise: .linksAndHidden, kept: ["KEPT"], keptOnlyInStrict: true, inject: body(
            "<w:p><w:r>" + drawing("", "<a:blip><a:extLst><a:ext uri=\"{C809E66F-F1BF-436E-b5F7-EEA9579F0CBA}\"><wp15:webVideoPr"
                + " xmlns:wp15=\"\(OOX.ms)/word/2012/wordprocessingDrawing\""
                + " embeddedHtml=\"&lt;iframe src=&quot;\(OPCPackage.url)&quot;&gt;\""
                + "/></a:ext></a:extLst></a:blip>") + "</w:r></w:p>"
        )),
        Threat(name: "SVG image with external references", promise: .linksAndHidden, forbidden: ["<script"], kept: ["KEPT"],
               keptOnlyInStrict: true) { pkg in
            try addSVG(&pkg, main: main, type: "image/svg+xml")
        },
        Threat(name: "SVG image declared as PNG", promise: .linksAndHidden, forbidden: ["<script"], kept: ["KEPT"],
               keptOnlyInStrict: true) { pkg in
            try addSVG(&pkg, main: main, type: "image/png")
        },
        Threat(name: "header with a wrong content type and extension", promise: .linksAndHidden) { pkg in
            pkg.add("/custom/part.dat", "application/octet-stream",
                    "<w:hdr xmlns:w=\"\(OOX.word)\" \(r)><w:p>\(run("THREAT", "<w:vanish/>"))</w:p>\(hyperlink)</w:hdr>")
            pkg.link("/custom/part.dat", "hyperlink", id: "rIdT")
            pkg.link(main, "header", id: "rIdH", to: "/custom/part.dat")
        },
        Threat(name: "web extension task pane", promise: .linksAndHidden) { pkg in
            pkg.add("/word/webextensions/webextension1.xml", "application/vnd.ms-office.webextension+xml",
                    "<we:webextension xmlns:we=\"\(OOX.ms)/webextensions/webextension/2010/11\" id=\"THREAT\"/>")
            pkg.link("/", "\(OOX.ms)/2011/relationships/webextensiontaskpanes", id: "rIdT",
                     to: "word/webextensions/webextension1.xml")
        },
        Threat(name: "embedded workbook", promise: .linksAndHidden, kept: ["KEPT"], keptOnlyInStrict: true) { pkg in
            pkg.setBinaryPart("/word/embeddings/book.xlsx", contentType: OPCContentTypes.xlsx, data: try Fixture.hostileWorkbook())
            pkg.link(main, "package", id: "rIdT", to: "embeddings/book.xlsx")
            try pkg.insert(embeddedObject, before: "<w:sectPr", in: main)
        }
    ]

    private static let embeddedObject = "<w:p><w:r><w:object><v:shape xmlns:v=\"\(OOX.vml)\" id=\"s9\"/>"
        + "<o:OLEObject xmlns:o=\"\(OOX.vmlOffice)\""
        + " Type=\"Embed\" ProgID=\"Excel.Sheet.12\" ShapeID=\"s9\" DrawAspect=\"Content\" r:id=\"rIdT\"/></w:object></w:r></w:p>"

    static func addChart(_ pkg: inout OPCPackage, tail: String) throws {
        pkg.add("/word/charts/chart1.xml", OPCContentTypes.chart,
                "<c:chartSpace xmlns:c=\"\(OOX.chart)\" \(r)><c:chart><c:plotArea><c:barChart><c:barDir val=\"col\"/><c:ser>"
                    + "<c:idx val=\"0\"/>"
                    + "<c:order val=\"0\"/><c:val><c:numRef><c:f>Data!$A$1</c:f><c:numCache><c:ptCount val=\"1\"/><c:pt idx=\"0\">"
                    + "<c:v>4</c:v>"
                    + "</c:pt></c:numCache></c:numRef></c:val></c:ser></c:barChart></c:plotArea></c:chart>\(tail)</c:chartSpace>")
        pkg.link(main, "chart", id: "rIdChart", to: "charts/chart1.xml")
        let xml = "<w:p><w:r><w:drawing><wp:inline xmlns:wp=\"\(OOX.wpDrawing)\"><wp:extent cx=\"100\" cy=\"100\"/>"
            + "<wp:docPr id=\"50\" name=\"c\"/>"
            + "<a:graphic xmlns:a=\"\(OPCNamespaces.drawingML)\"><a:graphicData uri=\"\(OOX.chart)\"><c:chart xmlns:c=\"\(OOX.chart)\""
            + " r:id=\"rIdChart\"/></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>"
        try pkg.insert(xml, before: "<w:sectPr", in: main)
    }

    static func addSVG(_ pkg: inout OPCPackage, main: String, type: String) throws {
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" id=\"KEPT\" onload=\"THREAT()\">"
            + "<style>@import url(\(OPCPackage.url));</style><script>THREAT()</script><image xlink:href=\"\(OPCPackage.url)\"/>"
            + "<use href=\"\(OPCPackage.url)#x\"/><rect fill=\"url(\(OPCPackage.url))\" style=\"fill:url('\(OPCPackage.url)')\"/>"
            + "<rect id=\"KEPT\" fill=\"url(#g)\"/></svg>"
        pkg.setBinaryPart("/word/media/image8.png", contentType: "image/png", data: Fixture.png)
        pkg.add("/word/media/image9.svg", type, svg)
        pkg.link(main, "image", id: "rIdPng", to: "media/image8.png")
        pkg.link(main, "image", id: "rIdSvg", to: "media/image9.svg")
        let blip = "<a:blip r:embed=\"rIdPng\"><a:extLst><a:ext uri=\"{96DAC541-7B7A-43D3-8B79-37D633B846F1}\"><asvg:svgBlip"
            + " xmlns:asvg=\"\(OOX.ms)/drawing/2016/SVG/main\" r:embed=\"rIdSvg\"/></a:ext></a:extLst></a:blip>"
        try pkg.insert("<w:p><w:r>\(drawing("", blip))</w:r></w:p>", before: "<w:sectPr", in: main)
    }

    // MARK: Fields

    static func char(_ kind: String) -> String { "<w:r><w:fldChar w:fldCharType=\"\(kind)\"/></w:r>" }
    static func code(_ text: String) -> String { "<w:r><w:instrText xml:space=\"preserve\">\(text)</w:instrText></w:r>" }
    static func field(_ pieces: String...) -> String {
        char("begin") + pieces.map(code).joined() + char("separate") + run("KEPT") + char("end")
    }

    private static func fieldThreat(_ name: String, _ xml: String, kept: [String] = ["KEPT"]) -> Threat {
        Threat(name: "field: \(name)", promise: .linksAndHidden, kept: kept, inject: body(xml))
    }

    private static let split = field(" DD", "EAUTO c:\\\\THREAT ", "\"/k THREAT\"")

    static let fields: [Threat] = [
        "DDE", "DDEAUTO", "INCLUDETEXT", "INCLUDEPICTURE", "HYPERLINK", "IMPORT", "LINK", "INCLUDE", "DATABASE", "RD", "MACROBUTTON"
    ].map { verb in
        fieldThreat("\(verb) split across runs",
                    "<w:p>\(field(" \(verb.prefix(2))", "\(verb.dropFirst(2)) ", "\"\(OPCPackage.url)\" "))</w:p>")
    } + [
        fieldThreat("fldSimple", "<w:p>"
            + "<w:fldSimple w:instr=\" INCLUDEPICTURE &quot;\(OPCPackage.url)&quot; \\d \">\(run("KEPT"))</w:fldSimple></w:p>"),
        fieldThreat("whole field in one run", "<w:p><w:r><w:fldChar w:fldCharType=\"begin\"/><w:instrText>DDE THREAT</w:instrText>"
            + "<w:fldChar w:fldCharType=\"separate\"/><w:t>KEPT</w:t><w:fldChar w:fldCharType=\"end\"/></w:r></w:p>"),
        fieldThreat("inside a hyperlink", "<w:p><w:hyperlink w:anchor=\"a\">\(split)</w:hyperlink></w:p>"),
        fieldThreat("inside a content control", "<w:sdt><w:sdtContent><w:p>\(split)</w:p></w:sdtContent></w:sdt>"),
        fieldThreat("inside a smart tag", "<w:p><w:smartTag w:uri=\"u\" w:element=\"e\">\(split)</w:smartTag></w:p>"),
        fieldThreat("inside a text box", "<w:p>\(textBox("<w:p>\(split)</w:p>"))\(run("KEPT"))</w:p>"),
        fieldThreat("spanning paragraphs", "<w:p>\(char("begin"))\(code(" DDE"))</w:p><w:p>\(code("AUTO THREAT"))\(char("separate"))"
            + "\(run("KEPT"))</w:p><w:p>\(char("end"))</w:p>"),
        fieldThreat("without an end", "<w:p>\(char("begin"))\(code(" DDEAUTO THREAT "))</w:p>", kept: []),
        fieldThreat("nested in a harmless field", "<w:p>\(char("begin"))\(code(" IF "))\(split)\(code(" = 1 "))\(char("separate"))"
            + "\(run("OUTER"))\(char("end"))</w:p>", kept: ["OUTER"]),
        fieldThreat("verb produced by a nested field",
                    "<w:p>\(char("begin"))\(field(" QUOTE 68 68 69 "))\(code(" THREAT "))\(char("separate"))"
            + "\(run("KEPT"))\(char("end"))</w:p>"),
        fieldThreat("instruction split over mc:AlternateContent", "<w:p>\(char("begin"))\(code(" DD"))<mc:AlternateContent"
            + " xmlns:mc=\"\(OOX.mc)\">"
            + "<mc:Choice xmlns:wps=\"\(OOX.wps)\" Requires=\"wps\">\(code("E THREAT "))</mc:Choice><mc:Fallback>\(code("E THREAT "))"
            + "</mc:Fallback></mc:AlternateContent>\(char("separate"))\(run("KEPT"))\(char("end"))</w:p>"),
        fieldThreat("decoy instruction attribute", "<w:p><w:fldSimple xmlns:x=\"urn:x\" x:instr=\" PAGE \" w:instr=\"DDE THREAT\">"
            + "\(run("KEPT"))</w:fldSimple></w:p>"),
        fieldThreat("decoy field character type", "<w:p><w:r><w:fldChar xmlns:x=\"urn:x\" x:fldCharType=\"end\""
            + " w:fldCharType=\"begin\"/></w:r>\(code("DDE THREAT"))\(char("separate"))\(run("KEPT"))\(char("end"))</w:p>"),
        fieldThreat("renamed prefix", "<x:p xmlns:x=\"\(OOX.word)\"><x:r><x:fldChar x:fldCharType=\"begin\"/></x:r><x:r>"
            + "<x:instrText>DDE THREAT"
            + "</x:instrText></x:r><x:r><x:fldChar x:fldCharType=\"separate\"/></x:r><x:r><x:t>KEPT</x:t></x:r>"
            + "<x:r><x:fldChar x:fldCharType=\"end\"/></x:r></x:p>"),
        Threat(name: "field: in header, footer, footnote and endnote", promise: .linksAndHidden, kept: ["KEPT"]) { pkg in
            let stories = [("header1", "hdr"), ("footer1", "ftr"), ("footnotes", "footnote"), ("endnotes", "endnote")]
            for (path, element) in stories {
                try pkg.insert("<w:p>\(split)</w:p>", before: "</w:\(element)>", in: "/word/\(path).xml")
            }
        },
        Threat(name: "field: harmless ones stay", promise: .linksAndHidden, forbidden: ["DDE"], kept: ["PAGEREF", "KEPT"],
               inject: body("<w:p>\(field(" PAGEREF ", "_Toc1 \\h "))</w:p><w:p>\(field("DDE THREAT"))</w:p>"))
    ]

    // MARK: Hidden content

    private static let hiddenRun = run("THREAT", "<w:vanish/>")

    private static func withStyles(_ styles: String, _ xml: String) -> @Sendable (inout OPCPackage) throws -> Void {
        { pkg in
            try pkg.insert(styles, before: "</w:styles>", in: "/word/styles.xml")
            try pkg.insert(xml, before: "<w:sectPr", in: main)
        }
    }

    static let hidden: [Threat] = [
        Threat(name: "document variables", promise: .linksAndHidden, forbidden: ["docVar"]) { pkg in
            try pkg.insert("<w:docVars><w:docVar w:name=\"THREAT\" w:val=\"THREAT\"/></w:docVars>",
                           before: "</w:settings>", in: "/word/settings.xml")
        },
        Threat(name: "hidden runs in every story", promise: .linksAndHidden, kept: ["KEPT"]) { pkg in
            let paragraph = "<w:p>\(hiddenRun)\(run("THREAT", "<w:webHidden/>"))\(run("KEPT"))</w:p>"
            for (path, anchor) in [("document", "<w:sectPr"), ("header1", "</w:hdr>"), ("footer1", "</w:ftr>"),
                                   ("footnotes", "</w:footnote>"), ("endnotes", "</w:endnote>")] {
                try pkg.insert(paragraph, before: anchor, in: "/word/\(path).xml")
            }
        },
        Threat(name: "hidden run in a text box of a visible run", promise: .linksAndHidden, kept: ["KEPT"], keptOnlyInStrict: true,
               inject: body("<w:p>\(textBox("<w:p>\(hiddenRun)\(run("KEPT"))</w:p>"))</w:p>")),
        Threat(name: "hidden table row", promise: .linksAndHidden, kept: ["KEPT"], inject: body(
            "<w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w=\"2000\"/></w:tblGrid><w:tr><w:tc><w:p>\(run("KEPT"))</w:p></w:tc></w:tr>"
                + "<w:tr><w:trPr><w:hidden/></w:trPr><w:tc><w:p>\(run("THREAT"))</w:p></w:tc></w:tr></w:tbl><w:p/>"
        )),
        Threat(name: "hidden math run", promise: .linksAndHidden, inject: body(
            "<w:p><m:oMath xmlns:m=\"http://schemas.openxmlformats.org/officeDocument/2006/math\"><m:r><m:rPr><m:sty m:val=\"p\"/></m:rPr>"
                + "<w:rPr><w:vanish/></w:rPr><m:t>THREAT</m:t></m:r></m:oMath></w:p>"
        )),
        Threat(name: "hidden paragraph style with a visible character style", promise: .linksAndHidden, inject: withStyles(
            "<w:style w:type=\"paragraph\" w:styleId=\"Hid\"><w:name w:val=\"Hid\"/><w:rPr><w:vanish/></w:rPr></w:style>"
                + "<w:style w:type=\"character\" w:styleId=\"Vis\"><w:name w:val=\"Vis\"/><w:rPr><w:vanish w:val=\"0\"/></w:rPr></w:style>",
            "<w:p><w:pPr><w:pStyle w:val=\"Hid\"/></w:pPr>\(run("THREAT", "<w:rStyle w:val=\"Vis\"/>"))</w:p>"
        )),
        Threat(name: "table style that hides its text", promise: .linksAndHidden, inject: withStyles(
            "<w:style w:type=\"table\" w:styleId=\"HidT\"><w:name w:val=\"HidT\"/><w:rPr><w:vanish/></w:rPr></w:style>",
            "<w:tbl><w:tblPr><w:tblStyle w:val=\"HidT\"/></w:tblPr><w:tblGrid><w:gridCol w:w=\"2000\"/></w:tblGrid>"
                + "<w:tr><w:tc><w:p>\(run("THREAT"))</w:p></w:tc></w:tr></w:tbl><w:p/>"
        )),
        Threat(name: "hidden run with a renamed prefix", promise: .linksAndHidden, inject: body(
            "<x:p xmlns:x=\"\(OOX.word)\"><x:r><x:rPr><x:vanish/></x:rPr><x:t>THREAT</x:t></x:r></x:p>"
        )),
        Threat(name: "header stored outside /word", promise: .linksAndHidden) { pkg in
            pkg.add("/parts/h.xml", OOX.wordType + "header+xml", "<w:hdr xmlns:w=\"\(OOX.word)\"><w:p>\(hiddenRun)</w:p></w:hdr>")
            pkg.link(main, "header", id: "rIdH", to: "/parts/h.xml")
        },
        Threat(name: "decoy attribute on the hidden mark", promise: .linksAndHidden, inject: body(
            "<w:p>\(run("THREAT", "<w:vanish xmlns:x=\"urn:x\" x:val=\"0\"/>"))</w:p>"
        )),
        Threat(name: "decoy paragraph and row properties", promise: .linksAndHidden, kept: ["KEPT"], inject: withStyles(
            "<w:style w:type=\"paragraph\" w:styleId=\"Hid\"><w:name w:val=\"Hid\"/><w:rPr><w:vanish/></w:rPr></w:style>",
            "<w:p xmlns:x=\"urn:x\"><x:pPr/><w:pPr><w:pStyle w:val=\"Hid\"/></w:pPr>\(run("THREAT"))</w:p>"
                + "<w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w=\"2000\"/></w:tblGrid><w:tr><w:tc><w:p>\(run("KEPT"))</w:p></w:tc></w:tr>"
                + "<w:tr xmlns:x=\"urn:x\"><x:trPr/><w:trPr><w:hidden/></w:trPr><w:tc><w:p>\(run("THREAT"))</w:p></w:tc></w:tr></w:tbl>"
                + "<w:p/>"
        )),
        Threat(name: "glossary document", promise: .linksAndHidden) { pkg in
            pkg.add("/word/glossary/document.xml", OOX.wordType + "document.glossary+xml",
                    "<w:glossaryDocument xmlns:w=\"\(OOX.word)\"><w:docParts><w:docPart><w:docPartBody><w:p>\(run("THREAT"))</w:p>"
                        + "</w:docPartBody></w:docPart></w:docParts></w:glossaryDocument>")
            pkg.link(main, "glossaryDocument", id: "rIdG", to: "glossary/document.xml")
        }
    ]

    // MARK: Clean room

    static let cleanRoom: [Threat] = [
        Threat(name: "customXml", promise: .cleanRoom) { $0.addCustomXML(from: main) },
        Threat(name: "embedded OLE object", promise: .cleanRoom) { pkg in
            pkg.setBinaryPart("/word/embeddings/oleObject1.bin", contentType: "application/vnd.openxmlformats-officedocument.oleObject",
                              data: Data("THREAT".utf8))
            pkg.link(main, "oleObject", id: "rIdT", to: "embeddings/oleObject1.bin")
            try pkg.insert(embeddedObject, before: "<w:sectPr", in: main)
        },
        Threat(name: "ActiveX control", promise: .cleanRoom) { pkg in
            pkg.add("/word/activeX/activeX1.xml", "application/vnd.ms-office.activeX+xml", "<ax:ocx"
                + " xmlns:ax=\"\(OOX.ms)/2006/activeX\" ax:classid=\"THREAT\"/>")
            pkg.link(main, "control", id: "rIdT", to: "activeX/activeX1.xml")
            try pkg.insert("<w:p><w:r><w:object><w:control r:id=\"rIdT\" w:name=\"THREAT\"/></w:object></w:r>"
                + "</w:p>", before: "<w:sectPr", in: main)
        },
        Threat(name: "VBA project", promise: .cleanRoom) { pkg in
            pkg.overrideContentTypes[main] = OfficePackageVariant.docm.mainContentType
            pkg.setBinaryPart("/word/vbaProject.bin", contentType: "application/vnd.ms-office.vbaProject", data: Data("THREAT".utf8))
            pkg.link(main, "\(OOX.ms)/2006/relationships/vbaProject", id: "rIdT", to: "vbaProject.bin")
        },
        Threat(name: "digital signature", promise: .cleanRoom) { pkg in
            pkg.add("/_xmlsignatures/sig1.xml", "application/vnd.openxmlformats-package.digital-signature-xmlsignature+xml",
                    "<Signature>THREAT</Signature>")
            pkg.link("/", "http://schemas.openxmlformats.org/package/2006/relationships/digital-signature/origin",
                     id: "rIdS", to: "_xmlsignatures/sig1.xml")
        },
        Threat(name: "unmodeled markup", promise: .cleanRoom, inject: body("<w:customXml w:uri=\"THREAT\" w:element=\"THREAT\"><w:p/>"
            + "</w:customXml>"))
    ]
}

extension OOX {
    static let wpDrawing = "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
    static let picture = "http://schemas.openxmlformats.org/drawingml/2006/picture"
}
