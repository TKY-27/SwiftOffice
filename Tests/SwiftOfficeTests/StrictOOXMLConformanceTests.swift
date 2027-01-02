import Foundation
import SwiftOffice
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
import Testing

@Suite("Strict OOXML output")
struct StrictOOXMLConformanceTests {
    private func check(_ bytes: Data, main: String, namespace: String) throws {
        let package = try OPCPackage(data: bytes)
        try package.verifyStrictMarkup()
        let root = try #require(try package.xmlPart(main)?.root)
        #expect(root.attribute(localName: "conformance") == "strict")
        #expect(root.attributes.contains { $0.value == "http://purl.oclc.org/ooxml/\(namespace)/main" })
        let types = package.relationshipsByPart.values.joined().map(\.type)
        #expect(types.contains("http://purl.oclc.org/ooxml/officeDocument/relationships/officeDocument"))
        #expect(!types.contains { $0.contains("schemas.openxmlformats.org/officeDocument/") })
        for path in package.partPaths where path.hasSuffix(".xml") {
            let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
            for group in ["drawingml", "wordprocessingml", "spreadsheetml", "presentationml", "officeDocument"] {
                #expect(!xml.contains("schemas.openxmlformats.org/\(group)/2006/"), "\(path)")
            }
        }
        let converted = try OfficeDocument(data: bytes).data(conformance: .transitional)
        for entry in try ZIPArchive(data: converted).entries where entry.path.hasSuffix(".xml") || entry.path.hasSuffix(".rels") {
            let xml = String(decoding: try entry.decodedData(), as: UTF8.self)
            #expect(!xml.contains("purl.oclc.org/ooxml/"), "\(entry.path)")
        }
    }

    private let chart = OfficeChart(.line, categories: ["A"], series: [ChartSeries(name: "Series", values: [2])])

    @Test func wordChartAndComments() throws {
        let paragraph = WordParagraph(content: [.chart(WordChart(chart)), .commentReference(1)])
        var doc = WordDocument(blocks: [.paragraph(paragraph)], comments: [WordComment(id: 1, author: "A", text: "Hello")])
        doc.sections[0].header = [.paragraph("Header")]
        doc.properties.customProperties["Code"] = .string("A-1")
        let bytes = try doc.data(conformance: .strict)
        try check(bytes, main: "/word/document.xml", namespace: "wordprocessingml")
        var edited = try WordDocument(data: bytes)
        edited.append(.paragraph("Added"))
        edited.sections[0].footer = [.paragraph("Footer")]
        let saved = try edited.data(conformance: .preserve)
        try check(saved, main: "/word/document.xml", namespace: "wordprocessingml")
        let opened = try WordDocument(data: saved)
        #expect(opened.plainText().contains("Added"))
        #expect(opened.sections.first?.header != nil && opened.sections.first?.footer != nil)
        #expect(opened.properties.customProperties["Code"] == .string("A-1"))
        let xml = try #require(OPCPackage(data: saved).partData("/word/document.xml"))
        #expect(String(decoding: xml, as: UTF8.self).contains("uri=\"http://purl.oclc.org/ooxml/drawingml/chart\""))
    }

    @Test func workbookAndAddedSheet() throws {
        var sheet = Worksheet(name: "Data", rows: [["Value", 1]])
        sheet.addChart(chart, at: try CellAddress("A3"), size: .pt(width: 300, height: 180))
        let bytes = try Workbook(sheets: [sheet]).data(conformance: .strict)
        try check(bytes, main: "/xl/workbook.xml", namespace: "spreadsheetml")
        var edited = try Workbook(data: bytes)
        edited.sheets.append(Worksheet(name: "Second", rows: [["New"]]))
        let saved = try edited.data(conformance: .preserve)
        try check(saved, main: "/xl/workbook.xml", namespace: "spreadsheetml")
        #expect(try Workbook(data: saved).sheets.map(\.name) == ["Data", "Second"])
    }

    @Test func presentationAndAddedNotes() throws {
        let bytes = try OfficeDocument(Presentation(slides: [Slide(title: "First")])).data(conformance: .strict)
        try check(bytes, main: "/ppt/presentation.xml", namespace: "presentationml")
        var deck = try Presentation(data: bytes)
        deck.append(Slide(title: "Second", notes: "Speaker"))
        let saved = try deck.data(conformance: .preserve)
        try check(saved, main: "/ppt/presentation.xml", namespace: "presentationml")
        let slides = try Presentation(data: saved).slides
        #expect(slides.count == 2 && slides.last?.notes != nil)
    }

    private func xml(_ data: Data, _ path: String) throws -> String {
        let package = try OPCPackage(data: data)
        return String(decoding: try #require(package.partData(path)), as: UTF8.self)
    }

    @Test func wordDirectionsAndTableWidths() throws {
        var paragraph = WordParagraph(content: [.text(WordRun("Text"))], alignment: .right)
        paragraph.indentLeft = 20
        let doc = WordDocument(blocks: [.paragraph(paragraph), .table(WordTable([["A", "B"]]))])
        let bytes = try doc.data(conformance: .strict)
        let strict = try xml(bytes, "/word/document.xml")
        #expect(strict.contains("w:start=\"400\"") && strict.contains("w:val=\"end\""))
        #expect(strict.contains(/<w:tcW[^>]*w:w="[0-9.]+pt"/))
        let reopened = try WordDocument(data: bytes)
        guard case .paragraph(let first) = reopened.blocks.first else {
            Issue.record("Missing paragraph")
            return
        }
        #expect(first.indentLeft == 20 && first.alignment == .right)
        let converted = try xml(reopened.data(conformance: .transitional), "/word/document.xml")
        #expect(converted.contains("w:left=\"400\"") && converted.contains("w:val=\"right\""))
        #expect(converted.contains(/<w:tcW[^>]*w:w="[0-9]+"/))
    }

    @Test func onlyRunWidthIsAPercentage() throws {
        var package = OPCPackage()
        let path = "/word/document.xml"
        let source = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body><w:p><w:r><w:rPr><w:w w:val="90"/><w:sz w:val="24"/></w:rPr><w:t>Text</w:t></w:r></w:p></w:body>
        </w:document>
        """
        package.setBinaryPart(path, data: Data(source.utf8))
        try package.translateStrictAddresses(limits: .standard, toStrict: true)
        let strict = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        #expect(strict.contains(#"<w:w w:val="90%"/>"#))
        #expect(strict.contains(#"<w:sz w:val="24"/>"#))
    }

    @Test func tableSidesAndPercentageWidths() throws {
        var package = OPCPackage()
        let path = "/word/document.xml"
        let source = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:ind w:leftChars="1" w:rightChars="2"/><w:pBdr><w:left/></w:pBdr><w:pgBorders><w:right/></w:pgBorders>
          <w:tblBorders><w:right/></w:tblBorders><w:tcMar><w:left w:type="dxa" w:w="2400"/></w:tcMar>
          <w:tblW w:type="pct" w:w="5000"/>
        </w:document>
        """
        package.setBinaryPart(path, data: Data(source.utf8))
        try package.translateStrictAddresses(limits: .standard, toStrict: true)
        let strict = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        #expect(strict.contains("w:startChars=\"1\"") && strict.contains("w:endChars=\"2\""))
        #expect(strict.contains("<w:pBdr><w:left/>") && strict.contains("<w:pgBorders><w:right/>"))
        #expect(strict.contains("<w:tblBorders><w:end/>") && strict.contains("<w:tcMar><w:start"))
        #expect(strict.contains("w:w=\"120pt\"") && strict.contains("w:w=\"100%\""))
        try package.translateStrictAddresses(limits: .standard)
        let restored = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        #expect(restored.contains("w:leftChars=\"1\"") && restored.contains("w:rightChars=\"2\""))
        #expect(restored.contains("<w:tblBorders><w:right/>") && restored.contains("<w:tcMar><w:left"))
        #expect(restored.contains("w:w=\"2400\"") && restored.contains("w:w=\"5000\""))
    }

    @Test func chartPercentagesAndComments() throws {
        var sheet = Worksheet(name: "Data", rows: [["A", 1]])
        let cell = try CellAddress("B1")
        sheet.comments[cell] = CellComment(author: "QA", text: "Audit")
        let columns = OfficeChart(.columnClustered, categories: ["A"], series: [ChartSeries(name: "S", values: [1])])
        sheet.addChart(columns, at: try CellAddress("A3"), size: .pt(width: 300, height: 180))
        let bytes = try Workbook(sheets: [sheet]).data(conformance: .strict)
        let chartXML = try xml(bytes, "/xl/charts/chart1.xml")
        #expect(chartXML.contains("gapWidth val=\"150%\"") && chartXML.contains("lblOffset val=\"100%\""))
        #expect(try xml(bytes, "/xl/styles.xml").contains("<start/><end/>"))
        #expect(try !xml(bytes, "/xl/worksheets/sheet1.xml").contains("legacyDrawing"))
        let reopened = try Workbook(data: bytes)
        #expect(reopened.sheets.first?.comments[cell]?.text == "Audit")
        let converted = try reopened.data(conformance: .transitional)
        #expect(try xml(converted, "/xl/styles.xml").contains("<left/><right/>"))
        #expect(try xml(converted, "/xl/charts/chart1.xml").contains("gapWidth val=\"150\""))
    }

    @Test func presentationTableAndTheme() throws {
        let table = SlideTableElement(SlideTable(headers: ["Title"], rows: [["Row"]]), frame: .pt(x: 0, y: 0, width: 150, height: 90))
        let deck = Presentation(slides: [Slide(elements: [.table(table)])])
        let strict = try deck.data(conformance: .strict)
        let slide = "/ppt/slides/slide1.xml"
        #expect(try xml(strict, slide).contains("uri=\"http://purl.oclc.org/ooxml/drawingml/table\""))
        #expect(try xml(strict, "/ppt/theme/theme1.xml").contains("lumMod val=\"105%\""))
        let opened = try Presentation(data: strict)
        #expect(opened.plainText().contains("Row"))
        let converted = try opened.data(conformance: .transitional)
        #expect(try xml(converted, slide).contains("uri=\"http://schemas.openxmlformats.org/drawingml/2006/table\""))
        #expect(try xml(converted, "/ppt/theme/theme1.xml").contains("lumMod val=\"105000\""))
        #expect(try Presentation(data: converted).plainText().contains("Row"))
    }

    @Test func strictVerificationRejectsUnknownTransitionalURIs() throws {
        let ole = "http://schemas.openxmlformats.org/presentationml/2006/ole"
        let strict = "http://purl.oclc.org/ooxml/presentationml/ole"
        #expect(OPCPackage.strictURI(ole) == strict && OPCPackage.transitionalAddress(strict) == ole)
        for group in ["drawingml", "presentationml", "wordprocessingml", "spreadsheetml", "officeDocument"] {
            let uri = "http://schemas.openxmlformats.org/\(group)/2006/unknown"
            for attr in ["xmlns:x", "uri"] {
                var package = OPCPackage()
                let xml = "<graphicData xmlns=\"http://purl.oclc.org/ooxml/drawingml/main\" \(attr)=\"\(uri)\"/>"
                package.setBinaryPart("/ppt/slides/slide1.xml", data: Data(xml.utf8))
                #expect(throws: OfficeError.self) { try package.verifyStrictMarkup() }
            }
        }
    }

    @Test func drawingPercentagesKeepModelValues() throws {
        let png = try PNGCodec.encodeRGBA(width: 1, height: 1, rgba: [45, 67, 89, 255])
        let image = ImageAsset(data: png)
        let crop = ImageCrop(leadingPercent: 10, topPercent: 15)
        let color = OfficeColor.modified(.scheme(.text1), [.luminanceModulation(65), .alpha(80)])
        let style = TextStyle(color: color, baselineOffsetPercent: 30)
        let fit = TextAutofit.shrinkText(fontScalePercent: 80, lineSpaceReductionPercent: 10)
        var text = TextBody("Raised", style: style, autofit: fit)
        text.paragraphs[0].style.lineSpacingMultiple = 1.25
        let shape = AutoShape(.rectangle, frame: .pt(x: 10, y: 20, width: 200, height: 100),
                              fill: .picture(image, crop: crop, opacityPercent: 75), text: text)
        let deck = Presentation(slides: [Slide(elements: [.shape(shape)])])
        let bytes = try deck.data(conformance: .strict)
        let slide = try xml(bytes, "/ppt/slides/slide1.xml")
        #expect(slide.contains("baseline=\"30%\"") && slide.contains("lumMod val=\"65%\""))
        let opened = try Presentation(data: bytes)
        guard case .shape(let restored) = opened.slides.first?.elements.first,
              case .picture(_, let actualCrop, let opacity) = restored.fill else {
            Issue.record("Missing picture fill")
            return
        }
        #expect(actualCrop == crop && opacity == 75)
        #expect(restored.text?.autofit == fit)
        let paragraph = try #require(restored.text?.paragraphs.first)
        #expect(paragraph.style.lineSpacingMultiple == 1.25)
        #expect(paragraph.runs.first?.style.color == color)
        #expect(paragraph.runs.first?.style.baselineOffsetPercent == 30)

        var worksheet = Worksheet(name: "Sheet")
        try worksheet.addPicture(image, at: "A1", size: .pt(width: 100, height: 80), crop: crop)
        let book = try Workbook(sheets: [worksheet]).data(conformance: .strict)
        #expect(try Workbook(data: book).sheets.first?.drawings.first?.crop == crop)
    }

    @Test func listsTabsAndVerticalText() throws {
        let bullet = WordParagraph("Bullet", list: WordListItem(kind: .bullet))
        let number = WordParagraph("Number", list: WordListItem(kind: .numbered))
        var tabs = WordParagraph("A\tB")
        tabs.tabStops = [WordTabStop(position: 48), WordTabStop(position: 120, alignment: .right, leader: .dot)]
        let directions: [WordTextDirection] = [
            .leftToRightTopToBottom, .topToBottomRightToLeft, .bottomToTopLeftToRight,
            .leftToRightTopToBottomRotated, .topToBottomRightToLeftRotated, .topToBottomLeftToRightRotated
        ]
        var table = WordTable([directions.map(\.rawValue)])
        for index in directions.indices { table.rows[0].cells[index].textDirection = directions[index] }
        let doc = WordDocument(blocks: [.paragraph(bullet), .paragraph(number), .paragraph(tabs), .table(table)])
        let strict = try doc.data(conformance: .strict)
        let body = try xml(strict, "/word/document.xml")
        let values = body.matches(of: /<w:textDirection w:val="([^"]+)"/).map { String($0.output.1) }
        #expect(values == ["tb", "rl", "lr", "tbV", "rlV", "lrV"])
        #expect(body.contains("<w:tab w:val=\"start\"") && body.contains("<w:tab w:val=\"end\""))
        let numbering = try xml(strict, "/word/numbering.xml")
        #expect(numbering.contains("<w:lvlJc w:val=\"start\"") && !numbering.contains("<w:lvlJc w:val=\"left\""))
        let opened = try WordDocument(data: strict)
        let converted = try opened.data(conformance: .transitional)
        let convertedBody = try xml(converted, "/word/document.xml")
        #expect(convertedBody.contains("<w:tab w:val=\"left\"") && convertedBody.contains("<w:tab w:val=\"right\""))
        #expect(try xml(converted, "/word/numbering.xml").contains("<w:lvlJc w:val=\"left\""))
        for document in [opened, try WordDocument(data: converted)] {
            guard document.blocks.count == 4, case .paragraph(let first) = document.blocks[0],
                  case .paragraph(let second) = document.blocks[1], case .paragraph(let third) = document.blocks[2],
                  case .table(let restored) = document.blocks[3] else {
                Issue.record("Missing list, tabs or table")
                return
            }
            #expect(first.list?.kind == .bullet && second.list?.kind == .numbered)
            #expect(third.tabStops == tabs.tabStops)
            #expect(restored.rows.first?.cells.compactMap(\.textDirection) == directions)
        }
    }

    @Test func bulletPercentagesAndInvalidNumbers() {
        for raw in ["125000", "125%"] {
            let size = SwiftOfficeCore.XMLElement("a:buSzPct", [("val", raw)])
            let paragraph = ParagraphLook(SwiftOfficeCore.XMLElement("a:pPr", elements: [size]))
            guard case .percent(let value) = paragraph.bulletSize else {
                Issue.record("Missing bullet size")
                return
            }
            #expect(value == 1.25)
        }
        for raw in ["NaN%", "Infinity%", "1e308%", "30%%"] {
            #expect(DrawingMLColorReader.percentageThousandths(raw) == nil)
        }
    }

    @Test func percentageFormats() throws {
        var package = OPCPackage()
        let path = "/word/document.xml"
        let source = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
                    xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <w:rPr><w:w w:val="85"/></w:rPr><w:zoom w:percent="100"/>
          <a:alpha val="94674"/><a:alphaOff val="-12345"/><a:lumMod val="105000"/>
        </w:document>
        """
        package.setBinaryPart(path, data: Data(source.utf8))
        try package.translateStrictAddresses(limits: .standard, toStrict: true)
        let strict = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        #expect(strict.contains("w:val=\"85%\"") && strict.contains("w:percent=\"100%\""))
        #expect(strict.contains("val=\"94.67%\"") && strict.contains("val=\"-12.35%\"") && strict.contains("val=\"105%\""))
        try package.translateStrictAddresses(limits: .standard)
        let restored = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        #expect(restored.contains("w:val=\"85\"") && restored.contains("w:percent=\"100\""))
        #expect(restored.contains("val=\"94670\"") && restored.contains("val=\"-12350\""))
    }

    @Test func streamedSheets() throws {
        var bytes = Data()
        let writer = StreamingXLSXWriter(conformance: .strict) { bytes.append($0) }
        try writer.writeRow([.text("First")])
        try writer.startSheet(named: "More")
        try writer.writeRow([.number(123)])
        try writer.finish()
        try check(bytes, main: "/xl/workbook.xml", namespace: "spreadsheetml")
        #expect(try xml(bytes, "/xl/styles.xml").contains("<start/><end/>"))
        #expect(try Workbook(data: bytes).sheets.count == 2)
    }
}
