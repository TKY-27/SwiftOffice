import Foundation
@testable import SwiftOffice
@testable import SwiftOfficeCore
import Testing

/// Harmless Excel documents, each with one feature that docs/SECURITY.md promises to remove.
enum SheetThreats {
    static let book = "/xl/workbook.xml"
    static let sheet = "/xl/worksheets/sheet1.xml"

    static let all: [Threat] = shared + links + formulas + hidden + cleanRoom

    static func atSheetEnd(_ xml: String) -> @Sendable (inout OPCPackage) throws -> Void {
        { try $0.insert(xml, before: "</worksheet>", in: sheet) }
    }

    static func cells(_ xml: String) -> @Sendable (inout OPCPackage) throws -> Void {
        { try $0.insert(xml, before: "</sheetData>", in: sheet) }
    }

    static func names(_ xml: String) -> @Sendable (inout OPCPackage) throws -> Void {
        { try $0.insert("<definedNames>\(xml)</definedNames>", before: "<calcPr", in: book) }
    }

    static func addSheet(
        _ pkg: inout OPCPackage, name: String, state: String, kind: String = "worksheet", content: String, type: String? = nil
    ) throws {
        let path = "/xl/\(kind)s/extra.xml"
        pkg.add(path, type ?? OOX.sheetType + "\(kind)+xml",
                "<\(kind) xmlns=\"\(OOX.sheet)\" xmlns:r=\"\(OOX.rel)\">\(content)</\(kind)>")
        let relType = kind == "macrosheet" ? "\(OOX.ms)/2006/relationships/xlMacrosheet" : kind
        pkg.link(book, relType, id: "rIdExtra", to: path)
        let stateAttribute = state.isEmpty ? "" : " state=\"\(state)\""
        try pkg.insert("<sheet name=\"\(name)\" sheetId=\"9\"\(stateAttribute) r:id=\"rIdExtra\"/>", before: "</sheets>", in: book)
    }

    static func addDrawing(_ pkg: inout OPCPackage, _ anchor: String) throws {
        pkg.add("/xl/drawings/drawing1.xml", "application/vnd.openxmlformats-officedocument.drawing+xml",
                "<xdr:wsDr xmlns:xdr=\"\(OOX.sheetDrawing)\" xmlns:a=\"\(OPCNamespaces.drawingML)\" xmlns:r=\"\(OOX.rel)\">"
                    + "<xdr:twoCellAnchor>"
                    + "<xdr:from><xdr:col>3</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>3</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from>"
                    + "<xdr:to><xdr:col>6</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>9</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:to>"
                    + "\(anchor)<xdr:clientData/></xdr:twoCellAnchor></xdr:wsDr>")
        pkg.link(sheet, "drawing", id: "rIdD", to: "../drawings/drawing1.xml")
        try pkg.insert("<drawing r:id=\"rIdD\"/>", before: "</worksheet>", in: sheet)
    }

    static func addChart(_ pkg: inout OPCPackage, formula: String, cache: String) throws {
        pkg.add("/xl/charts/chart1.xml", OPCContentTypes.chart,
                "<c:chartSpace xmlns:c=\"\(OOX.chart)\"><c:chart><c:plotArea><c:barChart><c:barDir val=\"col\"/><c:ser><c:idx val=\"0\"/>"
                    + "<c:order val=\"0\"/><c:tx><c:strRef><c:f>\(formula)</c:f><c:strCache><c:ptCount val=\"1\"/><c:pt idx=\"0\">"
                    + "<c:v>\(cache)</c:v></c:pt></c:strCache></c:strRef></c:tx><c:val><c:numRef><c:f>\(formula)</c:f><c:numCache>"
                    + "<c:ptCount val=\"1\"/><c:pt idx=\"0\"><c:v>41975309</c:v></c:pt></c:numCache></c:numRef></c:val></c:ser>"
                    + "</c:barChart>"
                    + "</c:plotArea></c:chart></c:chartSpace>")
        pkg.link("/xl/drawings/drawing1.xml", "chart", id: "rIdChart", to: "../charts/chart1.xml")
        try addDrawing(&pkg, "<xdr:graphicFrame macro=\"\"><xdr:nvGraphicFramePr><xdr:cNvPr id=\"2\" name=\"Chart 1\"/>"
            + "<xdr:cNvGraphicFramePr/></xdr:nvGraphicFramePr><xdr:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"0\" cy=\"0\"/></xdr:xfrm>"
            + "<a:graphic><a:graphicData uri=\"\(OOX.chart)\"><c:chart xmlns:c=\"\(OOX.chart)\" r:id=\"rIdChart\"/></a:graphicData>"
            + "</a:graphic></xdr:graphicFrame>")
    }

    static func shape(_ attributes: String, _ hlink: String = "") -> String {
        "<xdr:sp \(attributes)><xdr:nvSpPr><xdr:cNvPr id=\"2\" name=\"KEPT\">\(hlink)</xdr:cNvPr><xdr:cNvSpPr/></xdr:nvSpPr>"
            + "<xdr:spPr/></xdr:sp>"
    }

    // MARK: Metadata, comments, revisions

    static let shared: [Threat] = [
        Threat(name: "printer settings", promise: .everyProfile, forbidden: ["printerSettings", "rIdPrinter"]) { pkg in
            pkg.addPrinterSettings(from: sheet)
            try atSheetEnd("<pageSetup xmlns:r=\"\(OOX.rel)\" paperSize=\"9\" r:id=\"rIdPrinter\"/>")(&pkg)
        },
        Threat(name: "document properties and thumbnail", promise: .everyProfile) { $0.addProperties() },
        Threat(name: "author path and sharing user in the workbook part", promise: .everyProfile) { pkg in
            try pkg.insert("<fileSharing userName=\"THREAT\"/><mc:AlternateContent xmlns:mc=\"\(OOX.mc)\"><mc:Choice Requires=\"x15\""
                + " xmlns:x15=\"\(OOX.ms)/spreadsheetml/2010/11/main\"><x15ac:absPath url=\"C:\\Users\\THREAT\\\" xmlns:x15ac=\""
                + "\(OOX.ms)/spreadsheetml/2010/11/ac\"/></mc:Choice></mc:AlternateContent>", before: "<sheets>", in: book)
        },
        Threat(name: "notes", promise: .everyProfile) { pkg in
            pkg.add("/xl/comments1.xml", OOX.sheetType + "comments+xml",
                    "<comments xmlns=\"\(OOX.sheet)\"><authors><author>THREAT</author></authors><commentList>"
                        + "<comment ref=\"A1\" authorId=\"0\"><text><t>THREAT</t></text></comment></commentList></comments>")
            pkg.link(sheet, "comments", id: "rIdT", to: "../comments1.xml")
        },
        Threat(name: "threaded comments and persons", promise: .everyProfile) { pkg in
            let ns = "xmlns=\"\(OOX.ms)/spreadsheetml/2018/threadedcomments\""
            pkg.add("/xl/threadedComments/threadedComment1.xml", "application/vnd.ms-excel.threadedcomments+xml",
                    "<ThreadedComments \(ns)><threadedComment ref=\"A1\" personId=\"{1}\" id=\"{2}\"><text>THREAT</text>"
                        + "</threadedComment></ThreadedComments>")
            pkg.add("/xl/persons/person.xml", "application/vnd.ms-excel.person+xml",
                    "<personList \(ns)><person displayName=\"THREAT\" id=\"{1}\" userId=\"THREAT\" providerId=\"AD\"/></personList>")
            pkg.link(sheet, "\(OOX.ms)/2017/10/relationships/threadedComment", id: "rIdT", to: "../threadedComments/threadedComment1.xml")
            pkg.link(book, "\(OOX.ms)/2017/10/relationships/person", id: "rIdP", to: "persons/person.xml")
        },
        Threat(name: "shared-workbook revision log", promise: .everyProfile) { pkg in
            pkg.add("/xl/revisions/revisionHeaders.xml", OOX.sheetType + "revisionHeaders+xml",
                    "<headers xmlns=\"\(OOX.sheet)\" xmlns:r=\"\(OOX.rel)\"><header userName=\"THREAT\" r:id=\"rId1\"/></headers>")
            pkg.add("/xl/revisions/revisionLog1.xml", OOX.sheetType + "revisionLog+xml",
                    "<revisions xmlns=\"\(OOX.sheet)\"><rcc rId=\"1\" sId=\"1\"><oc r=\"A1\" t=\"inlineStr\"><is><t>THREAT</t></is></oc>"
                        + "</rcc></revisions>")
            pkg.add("/xl/revisions/userNames.xml", OOX.sheetType + "userNames+xml",
                    "<users xmlns=\"\(OOX.sheet)\"><userInfo name=\"THREAT\"/></users>")
            pkg.link(book, "revisionHeaders", id: "rIdT", to: "revisions/revisionHeaders.xml")
            pkg.link(book, "usernames", id: "rIdU", to: "revisions/userNames.xml")
            pkg.link("/xl/revisions/revisionHeaders.xml", "revisionLog", id: "rId1", to: "revisionLog1.xml")
        }
    ]

    // MARK: External links

    static let links: [Threat] = [
        Threat(name: "external workbook link", promise: .linksAndHidden, forbidden: ["externalReference", "[1]"]) { pkg in
            pkg.add("/xl/externalLinks/externalLink1.xml", OOX.sheetType + "externalLink+xml",
                    "<externalLink xmlns=\"\(OOX.sheet)\" xmlns:r=\"\(OOX.rel)\"><externalBook r:id=\"rId1\"><sheetNames>"
                        + "<sheetName val=\"THREAT\"/></sheetNames></externalBook></externalLink>")
            pkg.link("/xl/externalLinks/externalLink1.xml", "externalLinkPath", id: "rId1", to: "https://example.invalid/THREAT.xlsx")
            pkg.link(book, "externalLink", id: "rIdT", to: "externalLinks/externalLink1.xml")
            try pkg.insert("<externalReferences><externalReference r:id=\"rIdT\"/></externalReferences>", before: "<calcPr", in: book)
            try cells("<row r=\"9\"><c r=\"A9\"><f>[1]THREAT!A1</f><v>5</v></c></row>")(&pkg)
        },
        Threat(name: "external link stored under another name", promise: .linksAndHidden) { pkg in
            pkg.add("/xl/other/part1.xml", OOX.sheetType + "externalLink+xml",
                    "<externalLink xmlns=\"\(OOX.sheet)\"><ddeLink ddeService=\"THREAT\" ddeTopic=\"THREAT\"/></externalLink>")
            pkg.link(book, "externalLink", id: "rIdT", to: "other/part1.xml")
            try pkg.insert("<externalReferences><externalReference r:id=\"rIdT\"/></externalReferences>", before: "<calcPr", in: book)
        },
        Threat(name: "connections and query table", promise: .linksAndHidden, forbidden: ["queryTable", "connectionId"],
               kept: ["KEPT"]) { pkg in
            pkg.add("/xl/connections.xml", OOX.sheetType + "connections+xml",
                    "<connections xmlns=\"\(OOX.sheet)\"><connection id=\"1\" name=\"THREAT\" type=\"4\" refreshOnLoad=\"1\">"
                        + "<webPr url=\"\(OPCPackage.url)\"/></connection></connections>")
            pkg.add("/xl/queryTables/queryTable1.xml", OOX.sheetType + "queryTable+xml",
                    "<queryTable xmlns=\"\(OOX.sheet)\" name=\"THREAT\" connectionId=\"1\"/>")
            pkg.add("/xl/tables/table1.xml", OOX.sheetType + "table+xml",
                    "<table xmlns=\"\(OOX.sheet)\" id=\"1\" name=\"KEPT\" displayName=\"KEPT\" ref=\"A1:B3\" tableType=\"queryTable\""
                        + " connectionId=\"1\"><tableColumns count=\"2\"><tableColumn id=\"1\" name=\"VISIBLE\" queryTableFieldId=\"1\"/>"
                        + "<tableColumn id=\"2\" name=\"1\"/></tableColumns></table>")
            pkg.link(book, "connections", id: "rIdC", to: "connections.xml")
            pkg.link(sheet, "table", id: "rIdT", to: "../tables/table1.xml")
            pkg.link("/xl/tables/table1.xml", "queryTable", id: "rIdQ", to: "../queryTables/queryTable1.xml")
            try atSheetEnd("<tableParts count=\"1\"><tablePart r:id=\"rIdT\"/></tableParts>")(&pkg)
        },
        Threat(name: "Power Query mashup", promise: .linksAndHidden) { pkg in
            pkg.add("/customXml/item1.xml", "application/xml",
                    "<DataMashup xmlns=\"http://schemas.microsoft.com/DataMashup\">THREAT</DataMashup>")
            pkg.link(book, "customXml", id: "rIdT", to: "/customXml/item1.xml")
        },
        Threat(name: "cell hyperlink", promise: .linksAndHidden) { pkg in
            pkg.link(sheet, "hyperlink", id: "rIdT")
            try atSheetEnd("<hyperlinks><hyperlink ref=\"A1\" r:id=\"rIdT\" display=\"\(OPCPackage.url)\"/></hyperlinks>")(&pkg)
        },
        Threat(name: "drawing hyperlink, linked text and macro", promise: .linksAndHidden, kept: ["KEPT"], keptOnlyInStrict: true) { pkg in
            pkg.link("/xl/drawings/drawing1.xml", "hyperlink", id: "rIdT")
            let attributes = "macro=\"[THREAT.xlsm]!Run\" textlink=\"[THREAT.xlsx]S!$A$1\""
            try addDrawing(&pkg, shape(attributes, "<a:hlinkClick r:id=\"rIdT\"/>"))
        },
        Threat(name: "both branches of mc:AlternateContent in a drawing", promise: .linksAndHidden) { pkg in
            pkg.link("/xl/drawings/drawing1.xml", "hyperlink", id: "rIdT")
            let link = shape("", "<a:hlinkClick r:id=\"rIdT\"/>")
            try addDrawing(&pkg, "<mc:AlternateContent xmlns:mc=\"\(OOX.mc)\"><mc:Choice xmlns:a14=\"\(OOX.ms)/drawing/2010/main\""
                + " Requires=\"a14\">\(link)</mc:Choice><mc:Fallback>\(link)</mc:Fallback></mc:AlternateContent>")
        },
        Threat(name: "linked sheet background and header picture", promise: .linksAndHidden) { pkg in
            pkg.link(sheet, "image", id: "rIdT")
            pkg.add("/xl/drawings/vmlDrawing9.vml", "application/vnd.openxmlformats-officedocument.vmlDrawing",
                    "<xml xmlns:v=\"\(OOX.vml)\" xmlns:o=\"\(OOX.vmlOffice)\"><v:shape id=\"LH\"><v:imagedata o:relid=\"rId1\""
                        + " src=\"\(OPCPackage.url)\"/></v:shape></xml>")
            pkg.link("/xl/drawings/vmlDrawing9.vml", "image", id: "rId1")
            pkg.link(sheet, "vmlDrawing", id: "rIdV", to: "../drawings/vmlDrawing9.vml")
            try atSheetEnd("<legacyDrawingHF r:id=\"rIdV\"/><picture r:id=\"rIdT\"/>")(&pkg)
        },
        Threat(name: "linked OLE object", promise: .linksAndHidden, inject: atSheetEnd(
            "<oleObjects><oleObject progId=\"Word.Document.12\" link=\"[1]!''''\" oleUpdate=\"OLEUPDATE_ALWAYS\" shapeId=\"1025\""
                + " dvAspect=\"THREAT\"/></oleObjects>"
        )),
        Threat(name: "web publishing target", promise: .linksAndHidden, inject: atSheetEnd(
            "<webPublishItems count=\"1\"><webPublishItem id=\"1\" divId=\"d\" sourceType=\"sheet\""
                + " destinationFile=\"\\\\THREAT\\share\\x.htm\"/></webPublishItems>"
        )),
        Threat(name: "chart that reads another workbook", promise: .linksAndHidden) { pkg in
            try addChart(&pkg, formula: "[THREAT.xlsx]Data!$A$1", cache: "cached")
        },
        Threat(name: "pivot cache with an external source", promise: .linksAndHidden) { pkg in
            pkg.add("/xl/pivotCache/pivotCacheDefinition1.xml", OOX.sheetType + "pivotCacheDefinition+xml",
                    "<pivotCacheDefinition xmlns=\"\(OOX.sheet)\" xmlns:r=\"\(OOX.rel)\" refreshOnLoad=\"1\">"
                        + "<cacheSource type=\"worksheet\">"
                        + "<worksheetSource ref=\"A1:B2\" sheet=\"THREAT\" r:id=\"rIdT\"/></cacheSource><cacheFields count=\"0\"/>"
                        + "</pivotCacheDefinition>")
            pkg.link("/xl/pivotCache/pivotCacheDefinition1.xml", "externalLinkPath", id: "rIdT")
            pkg.link(book, "pivotCacheDefinition", id: "rIdPC", to: "pivotCache/pivotCacheDefinition1.xml")
            try pkg.insert("<pivotCaches><pivotCache cacheId=\"1\" r:id=\"rIdPC\"/></pivotCaches>", before: "</workbook>", in: book)
        },
        Threat(name: "real-time data topics", promise: .linksAndHidden) { pkg in
            pkg.add("/xl/volatileDependencies.xml", OOX.sheetType + "volatileDependencies+xml",
                    "<volTypes xmlns=\"\(OOX.sheet)\"><volType type=\"realTimeData\"><main first=\"THREAT\"/></volType></volTypes>")
            pkg.link(book, "volatileDependencies", id: "rIdT", to: "volatileDependencies.xml")
        }
    ]

    // MARK: Formulas

    private static func formula(_ name: String, _ text: String) -> Threat {
        Threat(name: "cell formula: \(name)", promise: .linksAndHidden, kept: ["777"],
               inject: cells("<row r=\"9\"><c r=\"A9\"><f>\(text)</f><v>777</v></c></row>"))
    }

    private static let x14 = "\(OOX.ms)/spreadsheetml/2009/9/main"
    private static let xm = "xmlns:xm=\"\(OOX.ms)/excel/2006/main\""
    private static let web = "WEBSERVICE(\"\(OPCPackage.url)\")"

    private static func ext(_ xml: String) -> String {
        "<extLst><ext xmlns:x14=\"\(x14)\" uri=\"{78C0D931-6437-407d-A8EE-F0AAD7539E65}\">\(xml)</ext></extLst>"
    }

    static let formulas: [Threat] = [
        formula("WEBSERVICE", "_xlfn.\(web)"),
        formula("HYPERLINK", "HYPERLINK(\"\(OPCPackage.url)\",\"x\")"),
        formula("DDE", "cmd|'/c THREAT'!A0"),
        formula("function passed by name", "_xlfn.MAP(THREAT,_xleta.WEBSERVICE)"),
        formula("IMAGE built from parts", "_xlfn.IMAGE(\"ht\"&amp;\"tps:\"&amp;\"//THREAT.invalid\")"),
        formula("STOCKHISTORY", "_xlfn.STOCKHISTORY(\"THREAT\",1)"),
        Threat(name: "defined name", promise: .linksAndHidden, inject: names("<definedName name=\"Feed\">\(web)</definedName>")),
        Threat(name: "hidden defined name with a formula", promise: .linksAndHidden,
               inject: names("<definedName name=\"Feed\" hidden=\"1\">\(web)</definedName>")),
        Threat(name: "print title that reads another workbook", promise: .linksAndHidden,
               inject: names("<definedName name=\"_xlnm.Print_Titles\" localSheetId=\"0\">[THREAT.xlsx]S!$1:$1</definedName>")),
        Threat(name: "conditional format", promise: .linksAndHidden, inject: atSheetEnd(
            "<conditionalFormatting sqref=\"A1\"><cfRule type=\"expression\" priority=\"1\"><formula>\(web)=\"1\"</formula></cfRule>"
                + "</conditionalFormatting>"
        )),
        Threat(name: "conditional format threshold", promise: .linksAndHidden, inject: atSheetEnd(
            "<conditionalFormatting sqref=\"B1:B3\"><cfRule type=\"colorScale\" priority=\"1\"><colorScale>"
                + "<cfvo type=\"formula\" val=\"[THREAT.xlsx]S!$A$1\"/><cfvo type=\"max\"/><color rgb=\"FFFF0000\"/>"
                + "<color rgb=\"FF00FF00\"/></colorScale></cfRule></conditionalFormatting>"
        )),
        Threat(name: "extended conditional format", promise: .linksAndHidden, inject: atSheetEnd(ext(
            "<x14:conditionalFormattings><x14:conditionalFormatting \(xm)><x14:cfRule type=\"expression\" priority=\"1\">"
                + "<xm:f>\(web)=\"1\"</xm:f></x14:cfRule><xm:sqref>A1</xm:sqref></x14:conditionalFormatting></x14:conditionalFormattings>"
        ))),
        Threat(name: "data validation", promise: .linksAndHidden, inject: atSheetEnd(
            "<dataValidations count=\"1\"><dataValidation type=\"list\" sqref=\"A2\"><formula1>[THREAT.xlsx]S!$A$1:$A$3</formula1>"
                + "</dataValidation></dataValidations>"
        )),
        Threat(name: "extended data validation", promise: .linksAndHidden, inject: atSheetEnd(ext(
            "<x14:dataValidations \(xm) count=\"1\"><x14:dataValidation type=\"list\"><x14:formula1><xm:f>[THREAT.xlsx]S!$A$1:$A$3</xm:f>"
                + "</x14:formula1><xm:sqref>A2</xm:sqref></x14:dataValidation></x14:dataValidations>"
        ))),
        Threat(name: "calculated table column", promise: .linksAndHidden, kept: ["KEPT"]) { pkg in
            pkg.add("/xl/tables/table1.xml", OOX.sheetType + "table+xml",
                    "<table xmlns=\"\(OOX.sheet)\" id=\"1\" name=\"KEPT\" displayName=\"KEPT\" ref=\"A1:B3\"><tableColumns count=\"2\">"
                        + "<tableColumn id=\"1\" name=\"VISIBLE\"/><tableColumn id=\"2\" name=\"1\"><calculatedColumnFormula>\(web)"
                        + "</calculatedColumnFormula></tableColumn></tableColumns></table>")
            pkg.link(sheet, "table", id: "rIdT", to: "../tables/table1.xml")
            try atSheetEnd("<tableParts count=\"1\"><tablePart r:id=\"rIdT\"/></tableParts>")(&pkg)
        }
    ]

    // MARK: Hidden content

    private static let hiddenCells = "<sheetData><row r=\"1\"><c r=\"A1\" t=\"inlineStr\"><is><t>THREAT</t></is></c>"
        + "<c r=\"B1\"><v>41975309</v></c></row></sheetData>"
    private static let hiddenRow = "<row r=\"8\" hidden=\"1\"><c r=\"A8\" t=\"inlineStr\"><is><t>THREAT</t></is></c></row>"
    private static let emptyView = "<sheetViews><sheetView workbookViewId=\"0\"/></sheetViews>"

    static let hidden: [Threat] = [
        Threat(name: "hidden sheet", promise: .linksAndHidden, forbidden: ["41975309"]) {
            try addSheet(&$0, name: "THREAT", state: "hidden", content: hiddenCells)
        },
        Threat(name: "very hidden sheet", promise: .linksAndHidden, forbidden: ["41975309"]) {
            try addSheet(&$0, name: "THREAT", state: "veryHidden", content: hiddenCells)
        },
        Threat(name: "hidden chart sheet", promise: .linksAndHidden, kept: ["KEPT"]) {
            try addSheet(&$0, name: "THREAT", state: "hidden", kind: "chartsheet", content: emptyView)
            try names("<definedName name=\"KEPT\">Public!$A$1</definedName>"
                + "<definedName name=\"Local\" localSheetId=\"1\">THREAT</definedName>")(&$0)
        },
        Threat(name: "hidden macro sheet", promise: .linksAndHidden) {
            try addSheet(&$0, name: "THREAT", state: "veryHidden", kind: "macrosheet", content: hiddenCells,
                         type: "application/vnd.ms-excel.macrosheet+xml")
        },
        Threat(name: "hidden row", promise: .linksAndHidden, inject: cells(hiddenRow)),
        Threat(name: "hidden sheet, row and name with decoy attributes", promise: .linksAndHidden) { pkg in
            try addSheet(&pkg, name: "THREAT", state: "hidden", content: hiddenCells)
            try pkg.replace(" state=\"hidden\"", with: " xmlns:x=\"urn:x\" x:state=\"visible\" state=\"hidden\"", in: book)
            try cells(hiddenRow.replacingOccurrences(of: "hidden=", with: "xmlns:x=\"urn:x\" x:hidden=\"0\" hidden="))(&pkg)
            try names("<definedName name=\"Key\" xmlns:x=\"urn:x\" x:hidden=\"0\" hidden=\"1\">\"THREAT\"</definedName>")(&pkg)
        },
        Threat(name: "hidden column", promise: .linksAndHidden) { pkg in
            try pkg.insert("<cols><col min=\"5\" max=\"5\" width=\"9\" hidden=\"1\"/></cols>", before: "<sheetData>", in: sheet)
            try cells("<row r=\"8\"><c r=\"E8\" t=\"inlineStr\"><is><t>THREAT</t></is></c></row>")(&pkg)
        },
        Threat(name: "shared strings of a hidden sheet beside a chart sheet", promise: .linksAndHidden) { pkg in
            let strings = "/xl/sharedStrings.xml"
            let text = String(decoding: try #require(pkg.partData(strings)), as: UTF8.self)
            let index = text.components(separatedBy: "<si>").count - 1
            try pkg.insert("<si><t>THREAT</t></si>", before: "</sst>", in: strings)
            pkg.add("/xl/worksheets/concealed.xml", OOX.sheetType + "worksheet+xml",
                    "<worksheet xmlns=\"\(OOX.sheet)\"><sheetData><row r=\"1\"><c r=\"A1\" t=\"s\"><v>\(index)</v></c></row></sheetData>"
                        + "</worksheet>")
            pkg.link(book, "worksheet", id: "rIdConcealed", to: "worksheets/concealed.xml")
            try pkg.insert("<sheet name=\"Concealed\" sheetId=\"8\" state=\"hidden\""
                + " r:id=\"rIdConcealed\"/>", before: "</sheets>", in: book)
            try addSheet(&pkg, name: "Plot", state: "", kind: "chartsheet", content: emptyView)
        },
        Threat(name: "chart cache of a hidden sheet", promise: .linksAndHidden, forbidden: ["41975309"]) { pkg in
            try addSheet(&pkg, name: "Calc", state: "hidden", content: hiddenCells)
            try addChart(&pkg, formula: "Calc!$A$1", cache: "THREAT")
        },
        Threat(name: "chart cache of a hidden row", promise: .linksAndHidden, forbidden: ["41975309"]) { pkg in
            try cells(hiddenRow)(&pkg)
            try addChart(&pkg, formula: "Public!$A$8", cache: "THREAT")
        },
        Threat(name: "pivot cache of a hidden sheet", promise: .linksAndHidden) { pkg in
            try addSheet(&pkg, name: "Calc", state: "hidden", content: hiddenCells)
            pkg.add("/xl/pivotCache/pivotCacheDefinition1.xml", OOX.sheetType + "pivotCacheDefinition+xml",
                    "<pivotCacheDefinition xmlns=\"\(OOX.sheet)\" xmlns:r=\"\(OOX.rel)\" r:id=\"rId1\" recordCount=\"1\">"
                        + "<cacheSource type=\"worksheet\"><worksheetSource ref=\"A1:A2\" sheet=\"Calc\"/></cacheSource>"
                        + "<cacheFields count=\"1\"><cacheField name=\"THREAT\"><sharedItems><s v=\"THREAT\"/></sharedItems></cacheField>"
                        + "</cacheFields></pivotCacheDefinition>")
            pkg.add("/xl/pivotCache/pivotCacheRecords1.xml", OOX.sheetType + "pivotCacheRecords+xml",
                    "<pivotCacheRecords xmlns=\"\(OOX.sheet)\" count=\"1\"><r><s v=\"THREAT\"/></r></pivotCacheRecords>")
            pkg.link("/xl/pivotCache/pivotCacheDefinition1.xml", "pivotCacheRecords", id: "rId1", to: "pivotCacheRecords1.xml")
            pkg.link(book, "pivotCacheDefinition", id: "rIdPC", to: "pivotCache/pivotCacheDefinition1.xml")
            try pkg.insert("<pivotCaches><pivotCache cacheId=\"1\" r:id=\"rIdPC\"/></pivotCaches>", before: "</workbook>", in: book)
        },
        Threat(name: "hidden defined name", promise: .linksAndHidden,
               inject: names("<definedName name=\"Key\" hidden=\"1\">\"THREAT\"</definedName>")),
        Threat(name: "data model", promise: .linksAndHidden) { pkg in
            pkg.setBinaryPart("/xl/model/item.data", contentType: "application/vnd.openxmlformats-officedocument.model+data",
                              data: Data("THREAT".utf8))
            pkg.link(book, "\(OOX.ms)/2006/relationships/powerPivotData", id: "rIdT", to: "model/item.data")
        },
        Threat(name: "hidden sheet in an embedded workbook", promise: .linksAndHidden) { pkg in
            pkg.setBinaryPart("/xl/embeddings/book.xlsx", contentType: OPCContentTypes.xlsx, data: try Fixture.hostileWorkbook())
            pkg.link(sheet, "package", id: "rIdT", to: "../embeddings/book.xlsx")
            try atSheetEnd("<oleObjects><oleObject progId=\"Excel.Sheet.12\" shapeId=\"1025\" r:id=\"rIdT\"/></oleObjects>")(&pkg)
        }
    ]

    // MARK: Clean room

    static let cleanRoom: [Threat] = [
        Threat(name: "customXml", promise: .cleanRoom) { $0.addCustomXML(from: book) },
        Threat(name: "visible macro sheet", promise: .cleanRoom) {
            try addSheet(&$0, name: "THREAT", state: "", kind: "macrosheet", content: hiddenCells,
                         type: "application/vnd.ms-excel.macrosheet+xml")
        },
        Threat(name: "VBA project", promise: .cleanRoom) { pkg in
            pkg.overrideContentTypes[book] = OfficePackageVariant.xlsm.mainContentType
            pkg.setBinaryPart("/xl/vbaProject.bin", contentType: "application/vnd.ms-office.vbaProject", data: Data("THREAT".utf8))
            pkg.link(book, "\(OOX.ms)/2006/relationships/vbaProject", id: "rIdT", to: "vbaProject.bin")
        },
        Threat(name: "ActiveX control", promise: .cleanRoom) { pkg in
            pkg.add("/xl/activeX/activeX1.xml", "application/vnd.ms-office.activeX+xml",
                    "<ax:ocx xmlns:ax=\"\(OOX.ms)/2006/activeX\" ax:classid=\"THREAT\"/>")
            pkg.link(sheet, "control", id: "rIdT", to: "../activeX/activeX1.xml")
            try atSheetEnd("<controls><control shapeId=\"1025\" r:id=\"rIdT\" name=\"THREAT\"/></controls>")(&pkg)
        },
        Threat(name: "embedded OLE object", promise: .cleanRoom) { pkg in
            pkg.setBinaryPart("/xl/embeddings/oleObject1.bin", contentType: "application/vnd.openxmlformats-officedocument.oleObject",
                              data: Data("THREAT".utf8))
            pkg.link(sheet, "oleObject", id: "rIdT", to: "../embeddings/oleObject1.bin")
            try atSheetEnd("<oleObjects><oleObject progId=\"THREAT\" shapeId=\"1025\" r:id=\"rIdT\"/></oleObjects>")(&pkg)
        }
    ]
}

extension OOX {
    static let sheetDrawing = "http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing"
}
