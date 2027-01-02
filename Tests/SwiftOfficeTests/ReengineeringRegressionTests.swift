import Foundation
import SwiftDOCX
import SwiftOffice
import SwiftOfficeCore
import SwiftPPTX
import SwiftXLSX
import Testing

@Suite("Fuzz regressions in edited packages and text extraction")
struct ReengineeringRegressionTests {
    @Test("bc2b97d6 — significant whitespace survives two XML round trips", arguments: [
        ("<v><v>&#x202E;</v>&#x20;</v>", "\u{202E} "),
        ("<v><a/><![CDATA[ \t\n]]><b/></v>", " \t\n"),
        ("<v><a>A</a> <b>B</b></v>", "A B"),
        ("<v><a>A</a>\t<b>B</b></v>", "A\tB"),
        ("<v><a>A</a>\n<b>B</b></v>", "AB"),
        (#"<v xml:space="default"><a>A</a> <b>B</b></v>"#, "AB"),
        ("<v xml:space=\"preserve\"><a/> \t\n<b/></v>", " \t\n"),
        (#"<v xml:space="preserve"><a xml:space="default"> </a> </v>"#, " ")
    ])
    func xmlWhitespace(xml: String, text: String) throws {
        let first = try XMLTreeParser.parse(Data(xml.utf8))
        #expect(first.root.textContent == text)
        let second = try XMLTreeParser.parse(XMLWriter.serialize(first))
        let third = try XMLTreeParser.parse(XMLWriter.serialize(second))
        #expect(first == second)
        #expect(second == third)
    }

    @Test("0641ba32 — a settings link cannot overwrite the document", arguments: [
        "#REF!", "document.xml", "../word/document.xml", "../WORD/DOCUMENT.XML", "/Word/Document.xml"
    ])
    func settingsAlias(target: String) throws {
        let path = "/word/document.xml"
        var package = try OPCPackage(data: WordDocument(blocks: [.paragraph("Original")]).data())
        package.relationshipsByPart[path]?.removeAll { $0.type.hasSuffix("/settings") }
        package.removePart("/word/settings.xml")
        package.addRelationship(from: path, type: OPCNamespaces.relationships + "/settings", target: target)
        var doc = try WordDocument(data: package.serialize())
        doc.hasDifferentEvenPages = true
        doc.append(.paragraph("Appended"))
        let bytes = try doc.data()
        let saved = try OPCPackage(data: bytes)
        #expect(try saved.xmlPart(path)?.root.name == "w:document")
        #expect(saved.contentType(forPart: path) == OfficePackageVariant.docx.mainContentType)
        let reopened = try WordDocument(data: bytes)
        #expect(reopened.hasDifferentEvenPages)
        #expect(reopened.paragraphs.map(\.plainText) == ["Original", "Appended"])
    }

    @Test("034df4dd / 60d24911 — generated styles avoid occupied part names", arguments: ["sharedStrings", "theme"])
    func occupiedStylesPath(kind: String) throws {
        let path = "/xl/workbook.xml", occupied = "/xl/styles.xml"
        var sheet = Worksheet(name: "Records")
        sheet["A1"] = "Existing"
        sheet["B2"] = 17
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        package.relationshipsByPart[path]?.removeAll { $0.type.hasSuffix("/styles") || $0.type.hasSuffix("/" + kind) }
        let source = kind == "theme" ? "/xl/theme/theme1.xml" : "/xl/sharedStrings.xml"
        let bytes = try #require(package.partData(source))
        package.setBinaryPart(occupied, contentType: package.contentType(forPart: source), data: bytes)
        package.removePart(source)
        package.addRelationship(from: path, type: OPCNamespaces.relationships + "/" + kind, target: occupied)
        var book = try Workbook(data: package.serialize())
        book.sheets[0]["C3"] = Cell(.number(42), style: CellStyle(numberFormat: "0.000"))
        let output = try book.data()
        let saved = try OPCPackage(data: output)
        let styles = try #require(saved.relationships(for: path).first { $0.type.hasSuffix("/styles") })
        #expect(OPCPackage.resolveTarget(styles.target, relativeTo: path).lowercased() != occupied)
        let result = try #require(try Workbook(data: output).sheets.first)
        #expect(result["A1"]?.value == .text("Existing"))
        #expect(result["B2"]?.value == .number(17))
        #expect(result["C3"]?.displayText(uses1904DateSystem: false) == "42.000")
    }

    @Test("07cdcce2 — XLSB calendar-formatted RK cells use the workbook epoch", arguments: [false, true])
    func xlsbCalendarSerial(uses1904: Bool) throws {
        let serial: UInt32 = uses1904 ? 24_107 : 25_569
        let record = XLSBFixture.record
        let header = record(0x99, Bytes.u32(uses1904 ? 1 : 0))
        let row = record(0, Array(repeating: 0, count: 12))
        let rk = record(2, Bytes.u32(0) + Bytes.u32(0) + Bytes.u32(serial << 2 | 2))
        let xf = record(0x2F, Bytes.u16(0) + Bytes.u16(14) + Array(repeating: 0, count: 12))
        var package = OPCPackage()
        package.parts = [
            "/xl/workbook.bin": Data(header + XLSBFixture.bundleSheet(name: "S", relID: "", hiddenState: 0)),
            "/xl/styles.bin": Data(record(0x269, []) + xf + record(0x26A, [])),
            "/xl/worksheets/sheet1.bin": Data(row + rk)
        ]
        let book = try LegacyBinaryImporter.importXLSB(from: package)
        for result in [book, try Workbook(data: book.data())] {
            #expect(result.uses1904DateSystem == uses1904)
            #expect(result.sheets[0]["A1"]?.value == .date(Date(timeIntervalSince1970: 0)))
        }
    }

    @Test("3d99eff1 — ODS calendar-formatted formula caches become dates while durations stay numeric")
    func odsCalendarCache() throws {
        var sheet = Worksheet(name: "S")
        sheet["A1"] = Cell(.number(24_107.5), style: CellStyle(numberFormat: "yyyy-mm-dd"), formula: "24107+0.5")
        sheet["B1"] = Cell(.number(1.5), style: CellStyle(numberFormat: "[h]:mm:ss"))
        let data = try OfficeDocument(Workbook(sheets: [sheet], uses1904DateSystem: true)).convertData(to: .ods)
        let book = try OpenDocumentCodec.readWorkbook(from: ZIPArchive(data: data))
        for result in [book, try Workbook(data: book.data())] {
            #expect(result.sheets[0]["A1"]?.formula == "24107+0.5")
            #expect(result.sheets[0]["A1"]?.value == .date(Date(timeIntervalSince1970: 43_200)))
            #expect(result.sheets[0]["B1"]?.value == .number(1.5))
        }
    }

    private let main = "/ppt/presentation.xml"
    private let slide = "/ppt/slides/slide1.xml"
    private let master = "/ppt/slideMasters/slideMaster1.xml"
    private let theme = "/ppt/theme/theme1.xml"
    private let dgm = "http://schemas.openxmlformats.org/drawingml/2006/diagram"

    private func diagramPackage() throws -> OPCPackage {
        var package = try OPCPackage(data: Presentation(slides: [Slide(title: "Here"), Slide(title: "Elsewhere")]).data())
        let frame = """
        <p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="18" name="Diagram"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>
        <p:xfrm><a:off x="0" y="0"/><a:ext cx="900" cy="900"/></p:xfrm><a:graphic><a:graphicData uri="\(dgm)">
        <dgm:relIds xmlns:dgm="\(dgm)" r:dm="rId2"/></a:graphicData></a:graphic></p:graphicFrame>
        """
        let source = String(decoding: try #require(package.partData(slide)), as: UTF8.self)
        try #require(source.contains("</p:spTree>"))
        let xml = source.replacingOccurrences(of: "</p:spTree>", with: frame + "</p:spTree>")
        package.setBinaryPart(slide, data: Data(xml.utf8))
        try #require(!package.relationships(for: slide).contains { $0.id == "rId2" })
        return package
    }

    @Test("14faa316 — SmartArt never imports text from an unrelated part", arguments: [
        ("", ""), ("slideLayout", "../slideLayouts/slideLayout7.xml"), ("slide", "slide2.xml"), ("image", "../media/picture.svg"),
        ("diagramData", "slide2.xml"), ("diagramData", "../slideLayouts/slideLayout7.xml")
    ])
    func invalidDiagramLink(kind: String, target: String) throws {
        var package = try diagramPackage()
        let layout = "/ppt/slideLayouts/slideLayout7.xml"
        var doc = try #require(try package.xmlPart(layout))
        doc.root.children.append(.element(SwiftOfficeCore.XMLElement("a:t", text: "Layout only")))
        try package.setXMLPart(layout, contentType: OPCContentTypes.slideLayout, document: doc)
        if kind == "image" {
            let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" xmlns:a="\(OPCNamespaces.drawingML)">
            <metadata><a:p><a:r><a:t>Image only</a:t></a:r></a:p></metadata></svg>
            """
            package.setBinaryPart("/ppt/media/picture.svg", contentType: "image/svg+xml", data: Data(svg.utf8))
        }
        if !kind.isEmpty {
            package.addRelationship(from: slide, type: OPCNamespaces.relationships + "/" + kind, target: target, preferredId: "rId2")
        }
        let deck = try Presentation(data: package.serialize())
        let reopened = try Presentation(data: deck.data())
        #expect(deck.slides.map { $0.plainText() } == ["Here", "Elsewhere"])
        #expect(reopened.slides.map { $0.plainText() } == ["Here", "Elsewhere"])
        #expect(reopened.plainText() == deck.plainText())
    }

    @Test("ea2f0ec8 — an unlinked drawing keeps the diagram's reading order", arguments: [false, true])
    func diagramFilenameFallback(encrypted: Bool) throws {
        var package = try diagramPackage()
        let dsp = "http://schemas.microsoft.com/office/drawing/2008/diagram"
        let data = """
        <dgm:dataModel xmlns:dgm="\(dgm)" xmlns:a="\(OPCNamespaces.drawingML)"><dgm:ptLst>
        <dgm:pt modelId="1"><dgm:t><a:p><a:r><a:t>First</a:t></a:r></a:p>
        <a:p><a:r><a:t>Second</a:t></a:r></a:p></dgm:t></dgm:pt></dgm:ptLst></dgm:dataModel>
        """
        let drawing = """
        <dsp:drawing xmlns:dsp="\(dsp)" xmlns:a="\(OPCNamespaces.drawingML)"><dsp:spTree><dsp:nvGrpSpPr>
        <dsp:cNvPr id="0" name=""/><dsp:cNvGrpSpPr/></dsp:nvGrpSpPr><dsp:grpSpPr/>
        <dsp:sp modelId="1"><dsp:nvSpPr><dsp:cNvPr id="1" name=""/><dsp:cNvSpPr/></dsp:nvSpPr><dsp:spPr/>
        <dsp:txBody><a:bodyPr/><a:p><a:r><a:t>Second</a:t></a:r></a:p><a:p><a:r><a:t>First</a:t></a:r></a:p>
        </dsp:txBody></dsp:sp></dsp:spTree></dsp:drawing>
        """
        package.setBinaryPart("/ppt/diagrams/data1.xml", data: Data(data.utf8))
        package.setBinaryPart("/ppt/diagrams/drawing1.xml", data: Data(drawing.utf8))
        package.addRelationship(from: slide, type: OPCNamespaces.relationships + "/diagramData",
                                target: "../diagrams/data1.xml", preferredId: "rId2")
        let password = encrypted ? "RoundTrip!" : nil
        let input = try OOXMLCrypto.protect(package.serialize(), password: password)
        let deck = try Presentation(data: input, password: password)
        #expect(deck.slides.first?.plainText() == "Here\nFirst\nSecond")
        let bytes = try deck.data(password: password)
        let reopened = try Presentation(data: bytes, password: password)
        #expect(reopened.plainText() == deck.plainText())
        let saved = try OPCPackage(data: OOXMLCrypto.open(bytes, password: password, limits: .standard))
        #expect(saved.relationships(for: slide).contains { $0.type.hasSuffix("/diagramDrawing") })
    }

    @Test func smartArtWithoutADrawingExportsItsLogicalTextToODP() throws {
        var package = try diagramPackage()
        let xml = """
        <dgm:dataModel xmlns:dgm="\(dgm)" xmlns:a="\(OPCNamespaces.drawingML)"><dgm:ptLst>
        <dgm:pt modelId="1"><dgm:t><a:p><a:r><a:t>Logical text</a:t></a:r></a:p></dgm:t></dgm:pt>
        </dgm:ptLst></dgm:dataModel>
        """
        package.setBinaryPart("/ppt/diagrams/data1.xml", data: Data(xml.utf8))
        package.addRelationship(from: slide, type: OPCNamespaces.relationships + "/diagramData",
                                target: "../diagrams/data1.xml", preferredId: "rId2")
        let deck = try Presentation(data: package.serialize())
        #expect(deck.slides.first?.plainText() == "Here\nLogical text")
        let odp = try OfficeDocument(deck).conversion(to: .odp)
        let text = try OfficeDocument(data: odp.data).plainText()
        #expect(text.components(separatedBy: "Logical text").count == 2)
    }

    @Test("cbd9a2fd — unreferenced corrupt theme does not become the default", arguments: [false, true])
    func corruptTheme(danglingReference: Bool) throws {
        var package = try OPCPackage(data: Presentation(slides: [Slide(title: "Intact")]).data())
        package.relationshipsByPart[main]?.removeAll { $0.type.hasSuffix("/theme") || $0.type.hasSuffix("/slideMaster") }
        package.relationshipsByPart[master]?.removeAll { $0.type.hasSuffix("/theme") }
        if danglingReference {
            package.addRelationship(from: main, type: OPCRelationshipTypes.theme, target: "theme/missing.xml")
        }
        package.setBinaryPart(theme, contentType: OPCContentTypes.theme, data: Data([0]))
        let deck = try Presentation(data: package.serialize())
        let bytes = try deck.data()
        #expect(try Presentation(data: bytes).plainText() == "Intact")
        let saved = try OPCPackage(data: bytes)
        let link = try #require(saved.relationships(for: main).first { $0.type.hasSuffix("/theme") })
        #expect(try saved.xmlPart(OPCPackage.resolveTarget(link.target, relativeTo: main))?.root.localName == "theme")
    }

    @Test("4eb85123 — an empty comment table contributes no author label")
    func emptyTableComment() throws {
        let table = WordTable(rows: [WordTableRow(cells: [WordTableCell(""), WordTableCell("")])])
        let comment = WordComment(id: 1, author: "AuthorName", blocks: [.table(table)])
        let paragraph = WordParagraph(content: [.text(WordRun("Body", commentIDs: [1])), .commentReference(1)])
        let word = WordDocument(blocks: [.paragraph(paragraph)], comments: [comment])
        let reopened = try WordDocument(data: word.data())
        #expect(word.plainText(options: .everything) == "Body")
        #expect(reopened.plainText(options: .everything) == "Body")
        #expect(reopened.comments.map(\.author) == ["AuthorName"])
    }

    @Test("Many links to the same slide master produce one master", stopsEndlessLoops)
    func repeatedMaster() throws {
        var package = try OPCPackage(data: Presentation(slides: [Slide(title: "Intact")]).data())
        for index in 1...160 {
            package.addRelationship(from: main, type: OPCRelationshipTypes.slideMaster, target: master, preferredId: "dup\(index)")
        }
        let deck = try Presentation(data: package.serialize())
        let bytes = try deck.data()
        let saved = try OPCPackage(data: bytes)
        #expect(saved.relationships(for: main).count { $0.type == OPCRelationshipTypes.slideMaster } == 1)
        #expect(try Presentation(data: bytes).plainText() == "Intact")
    }

    @Test("Formatting alone cannot expand the text grid", stopsEndlessLoops)
    func sparseSheet() {
        var sheet = Worksheet(name: "Data", rows: [["Start"], ["End"]])
        for row in 1...100 {
            sheet[row, 10_000] = Cell(.blank, style: CellStyle(numberFormat: "0.00"))
        }
        #expect(sheet.cells.count == 102)
        let book = Workbook(sheets: [sheet])
        #expect(book.plainText() == "Data\nStart\nEnd")
        #expect(book.markdown() == "## Data\n\n| Start |\n| --- |\n| End |")
    }

    @Test("Spilled formula text is neither a template token nor editable cell text")
    func spilledTextIsNotTemplateText() throws {
        var sheet = Worksheet(name: "S")
        sheet["A1"] = Cell(formula: #"IF(SEQUENCE(2)=1,"visible","{{name}}")"#)
        var book = Workbook(sheets: [sheet])
        book.recalculate()
        let spilled = try #require(book.sheets[0]["A2"])
        #expect(spilled.isSpilledValue && spilled.value == .text("{{name}}"))
        let document = OfficeDocument(book)
        #expect(!document.templateTokens().contains("{{name}}"))
        var copy = document
        let report = try copy.applyTemplate(["{{name}}": "X"], strict: true)
        #expect(report.replacements == 0)
        #expect(report.unusedKeys == ["{{name}}"])
        #expect(report.unresolvedTokens.isEmpty)
        #expect(copy.replaceText("{{name}}", with: "X") == 0)
        guard case .spreadsheet(let updated) = copy else {
            Issue.record("Expected a spreadsheet")
            return
        }
        let cell = try #require(updated.sheets[0]["A2"])
        #expect(cell.isSpilledValue && cell.value == .text("{{name}}"))
        #expect(updated.sheets[0]["A1"]?.formula == #"IF(SEQUENCE(2)=1,"visible","{{name}}")"#)
    }

    @Test("OpenDocument dates count calendar days from the declared null date")
    func odsNullDateCalendarArithmetic() throws {
        func ods(_ serial: Double) throws -> Data {
            var sheet = Worksheet(name: "Dates")
            sheet["A1"] = Cell(.number(serial), style: CellStyle(numberFormat: "yyyy-mm-dd"))
            return try OfficeDocument(Workbook(sheets: [sheet])).convertData(to: .ods)
        }
        func value(_ data: Data) throws -> CellValue? {
            let book = try OpenDocumentCodec.readWorkbook(from: ZIPArchive(data: data))
            return book.sheets[0]["A1"]?.value
        }
        let defaultNull = Date(timeIntervalSince1970: -2_208_988_800)
        #expect(try value(ods(2)) == .date(defaultNull))

        var archive = try ZIPArchive(data: ods(36_524))
        let index = try #require(archive.entries.firstIndex { $0.path == "content.xml" })
        let xml = String(decoding: archive.entries[index].data, as: UTF8.self)
        let table = try #require(xml.range(of: "<table:table "))
        let settings = "<table:calculation-settings><table:null-date table:date-value=\"1900-01-01\"/></table:calculation-settings>"
        let patched = xml.replacingCharacters(in: table.lowerBound..<table.lowerBound, with: settings)
        archive.entries[index] = ZIPEntry(path: "content.xml", data: Data(patched.utf8))
        let explicitNull = Date(timeIntervalSince1970: 946_684_800)
        #expect(try value(archive.serialize()) == .date(explicitNull))
    }

    @Test("Fallback-only AlternateContent text is found and replaced consistently")
    func presentationFallbackOnlyTemplate() throws {
        let emptyChoice = """
        <p:sp><p:nvSpPr><p:cNvPr id="2" name="Choice"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>
        <p:spPr/><p:txBody><a:bodyPr/><a:lstStyle/><a:p/></p:txBody></p:sp>
        """
        let fallback = """
        <p:sp><p:nvSpPr><p:cNvPr id="3" name="Fallback"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>
        <p:spPr/><p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>{{name}}</a:t></a:r></a:p></p:txBody></p:sp>
        """
        let xml = """
        <p:sld xmlns:p="\(OPCNamespaces.presentationML)" xmlns:a="\(OPCNamespaces.drawingML)"
            xmlns:mc="\(OPCNamespaces.markupCompatibility)" xmlns:ext="urn:sample" mc:Ignorable="ext">
        <p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>
        <mc:AlternateContent><mc:Choice Requires="ext">\(emptyChoice)</mc:Choice>
        <mc:Fallback>\(fallback)</mc:Fallback></mc:AlternateContent>
        </p:spTree></p:cSld></p:sld>
        """
        var package = try OPCPackage(data: Presentation(slides: [Slide()]).data())
        package.setBinaryPart(slide, data: Data(xml.utf8))
        let deck = try Presentation(data: package.serialize())
        let document = OfficeDocument(deck)
        #expect(document.templateTokens().contains("{{name}}"))
        var copy = document
        let report = try copy.applyTemplate(["{{name}}": "Replaced"], strict: true)
        #expect(report.replacements == 1)
        #expect(report.unresolvedTokens.isEmpty)
        #expect(copy.plainText().contains("Replaced"))
        #expect(!copy.plainText().contains("{{name}}"))
        let reopened = OfficeDocument(try Presentation(data: copy.data()))
        #expect(reopened.plainText().contains("Replaced"))
        #expect(!reopened.plainText().contains("{{name}}"))
    }
}
