import Foundation
@testable import SwiftOffice
@testable import SwiftOfficeCore

/// Harmless PowerPoint documents, each with one feature that docs/SECURITY.md promises to remove.
enum SlideThreats {
    static let deck = "/ppt/presentation.xml"
    static let slide = "/ppt/slides/slide1.xml"
    static let master = "/ppt/slideMasters/slideMaster1.xml"
    static let layout = "/ppt/slideLayouts/slideLayout7.xml"

    static let all: [Threat] = shared + links + hidden + cleanRoom

    static func box(_ text: String, shape: String = "", run: String = "") -> String {
        "<p:sp xmlns:p=\"\(OOX.slide)\" xmlns:a=\"\(OPCNamespaces.drawingML)\" xmlns:r=\"\(OOX.rel)\"><p:nvSpPr>"
            + "<p:cNvPr id=\"77\" name=\"Box\">\(shape)</p:cNvPr><p:cNvSpPr txBox=\"1\"/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm>"
            + "<a:off x=\"0\" y=\"0\"/><a:ext cx=\"900000\" cy=\"900000\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom>"
            + "</p:spPr><p:txBody><a:bodyPr/><a:p><a:r><a:rPr lang=\"en-US\">\(run)</a:rPr><a:t>\(text)</a:t></a:r></a:p></p:txBody></p:sp>"
    }

    private static func picture(_ properties: String, _ blip: String) -> String {
        "<p:pic><p:nvPicPr><p:cNvPr id=\"78\" name=\"Pic\"/><p:cNvPicPr/><p:nvPr>\(properties)</p:nvPr></p:nvPicPr><p:blipFill>\(blip)"
            + "<a:stretch><a:fillRect/></a:stretch></p:blipFill><p:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/>"
            + "<a:ext cx=\"900000\" cy=\"900000\"/>"
            + "</a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr></p:pic>"
    }

    private static func frame(_ uri: String, _ xml: String) -> String {
        "<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id=\"79\" name=\"Frame\"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>"
            + "<p:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"900000\" cy=\"900000\"/></p:xfrm><a:graphic><a:graphicData uri=\"\(uri)\">\(xml)"
            + "</a:graphicData></a:graphic></p:graphicFrame>"
    }

    /// Adds `xml` to a shape tree whose part gets the external relationship `rIdT`.
    private static func onPart(_ path: String, _ type: String, _ xml: String) -> @Sendable (inout OPCPackage) throws -> Void {
        { pkg in
            pkg.link(path, type, id: "rIdT")
            try pkg.insert(xml, before: "</p:spTree>", in: path)
        }
    }

    private static func addNotes(_ pkg: inout OPCPackage, number: Int) {
        let path = "/ppt/notesSlides/notesSlide9.xml"
        pkg.add(path, OPCContentTypes.notesSlide,
                "<p:notes xmlns:p=\"\(OOX.slide)\" xmlns:a=\"\(OPCNamespaces.drawingML)\"><p:cSld><p:spTree><p:nvGrpSpPr>"
                    + "<p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/><p:sp><p:nvSpPr>"
                    + "<p:cNvPr id=\"3\" name=\"Notes\"/><p:cNvSpPr/><p:nvPr><p:ph type=\"body\" idx=\"1\"/></p:nvPr></p:nvSpPr><p:spPr/>"
                    + "<p:txBody><a:bodyPr/><a:p><a:r><a:t>THREAT</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:notes>")
        pkg.link("/ppt/slides/slide\(number).xml", "notesSlide", id: "rIdN", to: "../notesSlides/notesSlide9.xml")
        pkg.link(path, "slide", id: "rId1", to: "../slides/slide\(number).xml")
    }

    private static func addMaster(_ pkg: inout OPCPackage, kind: String) throws {
        let path = "/ppt/\(kind)s/\(kind)1.xml"
        pkg.add(path, OOX.slideType + "\(kind)+xml",
                "<p:\(kind) xmlns:p=\"\(OOX.slide)\" xmlns:a=\"\(OPCNamespaces.drawingML)\" xmlns:r=\"\(OOX.rel)\"><p:cSld><p:spTree>"
                    + "<p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/></p:spTree></p:cSld>"
                    + "</p:\(kind)>")
        pkg.link(path, "theme", id: "rId1", to: "../theme/theme1.xml")
        pkg.link(deck, kind, id: "rIdM", to: "\(kind)s/\(kind)1.xml")
        try pkg.insert("<p:\(kind)IdLst><p:\(kind)Id r:id=\"rIdM\"/></p:\(kind)IdLst>", before: "<p:sldIdLst>", in: deck)
        try onPart(path, "hyperlink", box("KEPT", shape: click))(&pkg)
    }

    static func addChart(_ pkg: inout OPCPackage, tail: String) throws {
        pkg.add("/ppt/charts/chart9.xml", OPCContentTypes.chart,
                "<c:chartSpace xmlns:c=\"\(OOX.chart)\" xmlns:a=\"\(OPCNamespaces.drawingML)\" xmlns:r=\"\(OOX.rel)\"><c:chart><c:plotArea>"
                    + "<c:barChart><c:barDir val=\"col\"/><c:ser><c:idx val=\"0\"/><c:order val=\"0\"/><c:val><c:numRef>"
                    + "<c:f>Data!$B$1</c:f>"
                    + "<c:numCache><c:ptCount val=\"1\"/><c:pt idx=\"0\"><c:v>4</c:v></c:pt></c:numCache></c:numRef></c:val></c:ser>"
                    + "</c:barChart></c:plotArea></c:chart>\(tail)</c:chartSpace>")
        pkg.link(slide, "chart", id: "rIdChart", to: "../charts/chart9.xml")
        try pkg.insert(frame(OOX.chart, "<c:chart xmlns:c=\"\(OOX.chart)\" r:id=\"rIdChart\"/>"), before: "</p:spTree>", in: slide)
    }

    // MARK: Metadata, comments, notes

    static let shared: [Threat] = [
        Threat(name: "printer settings", promise: .everyProfile, forbidden: ["printerSettings"]) { $0.addPrinterSettings(from: deck) },
        Threat(name: "document properties and thumbnail", promise: .everyProfile) { $0.addProperties() },
        Threat(name: "legacy comments and authors", promise: .everyProfile) { pkg in
            pkg.add("/ppt/commentAuthors.xml", OOX.slideType + "commentAuthors+xml",
                    "<p:cmAuthorLst xmlns:p=\"\(OOX.slide)\"><p:cmAuthor id=\"0\" name=\"THREAT\" initials=\"THREAT\" lastIdx=\"1\""
                        + " clrIdx=\"0\"/></p:cmAuthorLst>")
            pkg.add("/ppt/comments/comment1.xml", OOX.slideType + "comments+xml",
                    "<p:cmLst xmlns:p=\"\(OOX.slide)\"><p:cm authorId=\"0\" idx=\"1\"><p:pos x=\"1\" y=\"1\"/><p:text>THREAT</p:text>"
                        + "</p:cm>"
                        + "</p:cmLst>")
            pkg.link(deck, "commentAuthors", id: "rIdA", to: "commentAuthors.xml")
            pkg.link(slide, "comments", id: "rIdT", to: "../comments/comment1.xml")
        },
        Threat(name: "modern comments and authors", promise: .everyProfile) { pkg in
            let ns = "xmlns:p188=\"\(OOX.ms)/powerpoint/2018/8/main\""
            pkg.add("/ppt/authors.xml", "application/vnd.ms-powerpoint.authors+xml",
                    "<p188:authorLst \(ns)><p188:author name=\"THREAT\"/></p188:authorLst>")
            pkg.add("/ppt/threads/modernComment_1.xml", "application/vnd.ms-powerpoint.comments+xml",
                    "<p188:cmLst \(ns)><p188:cm id=\"{THREAT}\"/></p188:cmLst>")
            pkg.link(deck, "\(OOX.ms)/2018/10/relationships/authors", id: "rIdA", to: "authors.xml")
            pkg.link(slide, "\(OOX.ms)/2018/10/relationships/comments", id: "rIdT", to: "../threads/modernComment_1.xml")
        },
        Threat(name: "link of a slide to its modern comments", promise: .everyProfile, forbidden: ["commentRel"]) { pkg in
            let ns = "xmlns:p188=\"\(OOX.ms)/powerpoint/2018/8/main\" xmlns:r=\"\(OOX.rel)\""
            pkg.add("/ppt/comments/modernComment_1.xml", "application/vnd.ms-powerpoint.comments+xml",
                    "<p188:cmLst \(ns)><p188:cm id=\"{THREAT}\"/></p188:cmLst>")
            pkg.link(slide, "\(OOX.ms)/2018/10/relationships/comments", id: "rIdT", to: "../comments/modernComment_1.xml")
            try pkg.insert("<p:extLst><p:ext uri=\"{6950BFC3-D8DA-4A85-94F7-54DA5524770B}\"><p188:commentRel \(ns) r:id=\"rIdT\"/>"
                + "</p:ext></p:extLst>", before: "</p:sld>", in: slide)
        },
        Threat(name: "speaker notes", promise: .everyProfile) { addNotes(&$0, number: 1) },
        Threat(name: "co-authoring change log", promise: .everyProfile) { pkg in
            pkg.add("/ppt/changesInfos/changesInfo1.xml", "application/vnd.ms-powerpoint.changesinfo+xml",
                    "<pc:chgInfo xmlns:pc=\"\(OOX.ms)/powerpoint/2013/main/command\"><pc:docChgLst name=\"THREAT\"/></pc:chgInfo>")
            pkg.add("/ppt/revisionInfo.xml", "application/vnd.ms-powerpoint.revisioninfo+xml",
                    "<p1510:revInfo xmlns:p1510=\"\(OOX.ms)/powerpoint/2015/10/main\"><p1510:client id=\"THREAT\"/></p1510:revInfo>")
            pkg.link(deck, "\(OOX.ms)/2016/11/relationships/changesInfo", id: "rIdT", to: "changesInfos/changesInfo1.xml")
            pkg.link(deck, "\(OOX.ms)/2015/10/relationships/revisionInfo", id: "rIdR", to: "revisionInfo.xml")
        }
    ]

    // MARK: Links and actions

    private static let click = "<a:hlinkClick r:id=\"rIdT\"/>"

    private static func action(_ verb: String) -> Threat {
        let shape = "<a:hlinkClick r:id=\"\" action=\"ppaction://\(verb)THREAT\"/>"
            + "<a:hlinkHover r:id=\"rIdT\" action=\"ppaction://\(verb)\"/>"
        return Threat(name: "action \(verb)", promise: .linksAndHidden, forbidden: ["ppaction"], kept: ["KEPT"],
                      inject: onPart(slide, "hyperlink", box("KEPT", shape: shape)))
    }

    static let links: [Threat] = [
        Threat(name: "shape hyperlink", promise: .linksAndHidden, kept: ["KEPT"],
               inject: onPart(slide, "hyperlink", box("KEPT", shape: click))),
        Threat(name: "text hyperlink", promise: .linksAndHidden, kept: ["KEPT"],
               inject: onPart(slide, "hyperlink", box("KEPT", run: click))),
        Threat(name: "hyperlink on the slide master", promise: .linksAndHidden,
               inject: onPart(master, "hyperlink", box("KEPT", shape: click))),
        Threat(name: "hyperlink on a slide layout", promise: .linksAndHidden,
               inject: onPart(layout, "hyperlink", box("KEPT", shape: click))),
        Threat(name: "hyperlink on the notes master", promise: .linksAndHidden) { try addMaster(&$0, kind: "notesMaster") },
        Threat(name: "hyperlink on the handout master", promise: .linksAndHidden) { try addMaster(&$0, kind: "handoutMaster") },
        Threat(name: "both branches of mc:AlternateContent", promise: .linksAndHidden, kept: ["KEPT"], inject: onPart(
            slide, "hyperlink",
            "<mc:AlternateContent xmlns:mc=\"\(OOX.mc)\"><mc:Choice xmlns:p14=\"\(OOX.ms)/powerpoint/2010/main\" Requires=\"p14\">"
                + "\(box("KEPT", shape: click))</mc:Choice><mc:Fallback>\(box("KEPT", shape: click))</mc:Fallback></mc:AlternateContent>"
        )),
        action("program"), action("macro?name="), action("hlinkfile"), action("ole?verb=0"),
        action("hlinkpres?slideindex=1&amp;slidetitle="),
        Threat(name: "action behind a decoy attribute", promise: .linksAndHidden, forbidden: ["ppaction://program"], kept: ["KEPT"],
               inject: onPart(slide, "hyperlink", box("KEPT", shape: "<a:hlinkClick xmlns:x=\"urn:x\" x:action="
                   + "\"ppaction://hlinkshowjump?jump=nextslide\" r:id=\"\" action=\"ppaction://program?THREAT\"/>"))),
        Threat(name: "linked picture", promise: .linksAndHidden, inject: onPart(slide, "image", picture("", "<a:blip r:link=\"rIdT\"/>"))),
        Threat(name: "linked video and media", promise: .linksAndHidden, inject: onPart(slide, "video", picture(
            "<a:videoFile r:link=\"rIdT\"/><p:extLst><p:ext uri=\"{DAA4B4D4-6D71-4841-9C94-3DE7FCFB9230}\"><p14:media xmlns:p14=\""
                + "\(OOX.ms)/powerpoint/2010/main\" r:link=\"rIdT\"/></p:ext></p:extLst>", "<a:blip/>"
        ))),
        Threat(name: "linked OLE object", promise: .linksAndHidden, inject: onPart(slide, "oleObject", frame(
            oleURI, "<p:oleObj name=\"THREAT\" r:id=\"rIdT\" imgW=\"1\" imgH=\"1\" progId=\"Excel.Sheet.12\">"
                + "<p:link updateAutomatic=\"1\"/></p:oleObj>"
        ))),
        Threat(name: "chart with an external workbook", promise: .linksAndHidden, forbidden: ["autoUpdate val=\"1\""]) { pkg in
            try addChart(&pkg, tail: "<c:externalData r:id=\"rIdT\"><c:autoUpdate val=\"1\"/></c:externalData>")
            pkg.link("/ppt/charts/chart9.xml", "oleObject", id: "rIdT")
        },
        Threat(name: "HTML publishing target", promise: .linksAndHidden) { pkg in
            try pkg.replace("/>", with: "><p:htmlPubPr r:id=\"rIdT\"><p:sldAll/></p:htmlPubPr>"
                + "</p:presentationPr>", in: "/ppt/presProps.xml")
            pkg.link("/ppt/presProps.xml", "htmlPubSaveAs", id: "rIdT")
        },
        Threat(name: "SVG image with external references", promise: .linksAndHidden, forbidden: ["<script"]) { pkg in
            pkg.add("/ppt/media/image9.svg", "image/svg+xml",
                    "<svg xmlns=\"http://www.w3.org/2000/svg\"><script>THREAT()</script><image href=\"\(OPCPackage.url)\"/></svg>")
            pkg.setBinaryPart("/ppt/media/image8.png", contentType: "image/png", data: Fixture.png)
            pkg.link(slide, "image", id: "rIdPng", to: "../media/image8.png")
            pkg.link(slide, "image", id: "rIdSvg", to: "../media/image9.svg")
            let blip = "<a:blip r:embed=\"rIdPng\"><a:extLst><a:ext uri=\"{96DAC541-7B7A-43D3-8B79-37D633B846F1}\"><asvg:svgBlip"
                + " xmlns:asvg=\"\(OOX.ms)/drawing/2016/SVG/main\" r:embed=\"rIdSvg\"/></a:ext></a:extLst></a:blip>"
            try pkg.insert(picture("", blip), before: "</p:spTree>", in: slide)
        }
    ]

    private static let oleURI = "http://schemas.openxmlformats.org/presentationml/2006/ole"

    // MARK: Hidden content

    static let hidden: [Threat] = [
        Threat(name: "tags of add-ins", promise: .linksAndHidden, forbidden: ["custDataLst", "p:tags"], kept: ["KEPT"]) { pkg in
            pkg.add("/ppt/tags/tag1.xml", OOX.slideType + "tags+xml",
                    "<p:tagLst xmlns:p=\"\(OOX.slide)\"><p:tag name=\"THREAT\" val=\"THREAT\"/></p:tagLst>")
            pkg.link(slide, "tags", id: "rIdTag", to: "../tags/tag1.xml")
            let list = "<p:custDataLst><p:tags r:id=\"rIdTag\"/></p:custDataLst>"
            let shape = box("KEPT").replacingOccurrences(of: "<p:nvPr/>", with: "<p:nvPr>\(list)</p:nvPr>")
            try pkg.insert(shape, before: "</p:spTree>", in: slide)
        },
        Threat(name: "hidden slide with its notes and picture", promise: .linksAndHidden) { pkg in
            let second = "/ppt/slides/slide2.xml"
            try pkg.replace("<p:sld ", with: "<p:sld show=\"0\" ", in: second)
            try pkg.insert(box("THREAT"), before: "</p:spTree>", in: second)
            try pkg.insert("<p:custShowLst><p:custShow name=\"THREAT\" id=\"0\"><p:sldLst><p:sld r:id=\"rId3\"/></p:sldLst></p:custShow>"
                + "</p:custShowLst>", before: "<p:defaultTextStyle>", in: deck)
            pkg.setBinaryPart("/ppt/media/image8.png", contentType: "image/png", data: Fixture.png + Data("THREAT".utf8))
            pkg.link(second, "image", id: "rIdPng", to: "../media/image8.png")
            try pkg.insert(picture("", "<a:blip r:embed=\"rIdPng\"/>"), before: "</p:spTree>", in: second)
            addNotes(&pkg, number: 2)
        },
        Threat(name: "hidden slide with a decoy attribute", promise: .linksAndHidden) { pkg in
            let second = "/ppt/slides/slide2.xml"
            try pkg.replace("<p:sld ", with: "<p:sld xmlns:x=\"urn:x\" x:show=\"1\" show=\"0\" ", in: second)
            try pkg.insert(box("THREAT"), before: "</p:spTree>", in: second)
        },
        Threat(name: "hidden sheet in a chart workbook", promise: .linksAndHidden) { pkg in
            try addChart(&pkg, tail: "<c:externalData r:id=\"rIdT\"/>")
            pkg.setBinaryPart("/ppt/embeddings/book.xlsx", contentType: OPCContentTypes.xlsx, data: try Fixture.hostileWorkbook())
            pkg.link("/ppt/charts/chart9.xml", "package", id: "rIdT", to: "../embeddings/book.xlsx")
        }
    ]

    // MARK: Clean room

    static let cleanRoom: [Threat] = [
        Threat(name: "customXml", promise: .cleanRoom) { $0.addCustomXML(from: deck) },
        Threat(name: "VBA project", promise: .cleanRoom) { pkg in
            pkg.overrideContentTypes[deck] = OfficePackageVariant.pptm.mainContentType
            pkg.setBinaryPart("/ppt/vbaProject.bin", contentType: "application/vnd.ms-office.vbaProject", data: Data("THREAT".utf8))
            pkg.link(deck, "\(OOX.ms)/2006/relationships/vbaProject", id: "rIdT", to: "vbaProject.bin")
        },
        Threat(name: "embedded OLE object", promise: .cleanRoom) { pkg in
            pkg.setBinaryPart("/ppt/embeddings/oleObject1.bin", contentType: "application/vnd.openxmlformats-officedocument.oleObject",
                              data: Data("THREAT".utf8))
            pkg.link(slide, "oleObject", id: "rIdT", to: "../embeddings/oleObject1.bin")
            let object = "<p:oleObj name=\"THREAT\" r:id=\"rIdT\" progId=\"THREAT\"><p:embed/></p:oleObj>"
            try pkg.insert(frame(oleURI, object), before: "</p:spTree>", in: slide)
        },
        Threat(name: "ActiveX control", promise: .cleanRoom) { pkg in
            pkg.add("/ppt/activeX/activeX1.xml", "application/vnd.ms-office.activeX+xml",
                    "<ax:ocx xmlns:ax=\"\(OOX.ms)/2006/activeX\" ax:classid=\"THREAT\"/>")
            pkg.link(slide, "control", id: "rIdT", to: "../activeX/activeX1.xml")
            try pkg.insert("<p:controls><p:control name=\"THREAT\" r:id=\"rIdT\"/></p:controls>", before: "</p:cSld>", in: slide)
        }
    ]
}
