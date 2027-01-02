import Foundation
@testable import SwiftXLSX
import Testing

@Suite("Anchored worksheet drawings")
struct WorksheetDrawingTests {
    private let drawingPath = "/xl/drawings/drawing1.xml"
    private let chartPath = "/xl/charts/chart1.xml"

    /// A sheet with a SmartArt and a group that holds a picture, all with namespaces that only the root declares.
    private func smartArt(text: String) throws -> OPCPackage {
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "Plan", rows: [["Step"]])]).data())
        let sheet = "/xl/worksheets/sheet1.xml", rel = OPCNamespaces.relationships
        let dgm = "http://schemas.openxmlformats.org/drawingml/2006/diagram"
        package.addRelationship(from: sheet, type: rel + "/drawing", target: "../drawings/drawing1.xml", preferredId: "draw")
        package.setBinaryPart(sheet, data: Data("""
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="\(rel)"><sheetData>\
        <row r="1"><c r="A1"><v>1</v></c></row></sheetData><drawing r:id="draw"/></worksheet>
        """.utf8))
        let parts = [("rId1", "/diagramData", "data"), ("rId2", "/diagramLayout", "layout"), ("rId3", "/diagramQuickStyle", "quickStyle"),
                     ("rId4", "/diagramColors", "colors"), ("rId5", "/diagramDrawing", "drawing")]
        for (id, type, name) in parts {
            package.addRelationship(from: drawingPath, type: rel + type, target: "../diagrams/\(name)1.xml", preferredId: id)
            package.setBinaryPart("/xl/diagrams/\(name)1.xml", contentType: "application/x-\(name)+xml", data: Data("""
            <dgm:\(name) xmlns:dgm="\(dgm)" xmlns:a="\(OPCNamespaces.drawingML)"><dgm:t>\(text)</dgm:t><dgm:extLst><a:ext uri="u">\
            <dsp:dataModelExt xmlns:dsp="http://schemas.microsoft.com/office/drawing/2008/diagram" relId="rId5"/></a:ext></dgm:extLst>\
            </dgm:\(name)>
            """.utf8))
        }
        package.addRelationship(from: drawingPath, type: rel + "/image", target: "../media/image1.png", preferredId: "rId6")
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNg+M8AAAICAQB7CYF4AAAAAElFTkSuQmCC"
        package.setBinaryPart("/xl/media/image1.png", contentType: "image/png", data: try #require(Data(base64Encoded: png)))
        let place = """
        <xdr:from><xdr:col>1</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>1</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from>\
        <xdr:ext cx="900000" cy="900000"/>
        """
        package.setBinaryPart(drawingPath, contentType: "application/vnd.openxmlformats-officedocument.drawing+xml", data: Data("""
        <xdr:wsDr xmlns:xdr="http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing" xmlns:r="\(rel)" \
        xmlns:a="\(OPCNamespaces.drawingML)" xmlns:dgm="\(dgm)"><xdr:oneCellAnchor>\(place)<xdr:graphicFrame macro=""><a:graphic>\
        <a:graphicData uri="\(dgm)"><dgm:relIds r:dm="rId1" r:lo="rId2" r:qs="rId3" r:cs="rId4"/></a:graphicData></a:graphic>\
        </xdr:graphicFrame><xdr:clientData/></xdr:oneCellAnchor><xdr:oneCellAnchor>\(place)<xdr:grpSp><xdr:pic><xdr:blipFill>\
        <a:blip r:embed="rId6"/></xdr:blipFill></xdr:pic></xdr:grpSp><xdr:clientData/></xdr:oneCellAnchor></xdr:wsDr>
        """.utf8))
        return package
    }

    private func diagramText(of drawing: String, in package: OPCPackage) throws -> [String: String] {
        var texts: [String: String] = [:]
        for link in package.relationships(for: drawing) where link.type.contains("/diagram") {
            let part = try #require(try package.xmlPart(OPCPackage.resolveTarget(link.target, relativeTo: drawing)))
            texts[link.id] = part.root.firstChild(localName: "t")?.textContent
        }
        return texts
    }

    /// Excel refuses a workbook in which two sheets share the parts of a SmartArt.
    @Test func copyOfASheetHasItsOwnSmartArt() throws {
        var book = try Workbook(data: smartArt(text: "plan").serialize())
        var copy = book.sheets[0]
        copy.name = "Copy"
        book.sheets.append(copy)
        let saved = try OPCPackage(data: book.data())
        let copied = "/xl/drawings/drawing2.xml"
        let diagrams = saved.partPaths.filter { $0.hasPrefix("/xl/diagrams/") }
        #expect(diagrams.count == 10)
        #expect(try diagramText(of: copied, in: saved) == ["rId1": "plan", "rId2": "plan", "rId3": "plan", "rId4": "plan", "rId5": "plan"])
        let targets = [drawingPath, copied].map { path in
            Set(saved.relationships(for: path).map { OPCPackage.resolveTarget($0.target, relativeTo: path) })
        }
        #expect(targets[0].intersection(targets[1]) == ["/xl/media/image1.png"])
        for path in diagrams { #expect(saved.contentType(forPart: path)?.hasPrefix("application/x-") == true) }
        let root = try #require(try saved.xmlPart(copied)?.root)
        #expect(root.elementChildren.count == 2)
        #expect(try Workbook(data: saved.serialize()).sheets[1].preservedDrawingAnchors.count == 2)
    }

    /// Excel puts the whole anchor into `mc:AlternateContent` when a text box has a formula, and also for controls.
    @Test func shapesInAlternativesStay() throws {
        var package = try fixture()
        func shape(_ name: String, _ look: String) -> String {
            """
            <mc:AlternateContent xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"><mc:Choice \
            xmlns:a14="http://schemas.microsoft.com/office/drawing/2010/main" Requires="a14"><xdr:oneCellAnchor>\
            <xdr:from><xdr:col>1</xdr:col><xdr:row>1</xdr:row></xdr:from><xdr:ext cx="9000" cy="9000"/>\
            <xdr:sp><xdr:nvSpPr><xdr:cNvPr id="9" name="\(name)"/></xdr:nvSpPr>\(look)</xdr:sp><xdr:clientData/>\
            </xdr:oneCellAnchor></mc:Choice><mc:Fallback/></mc:AlternateContent>
            """
        }
        let bytes = try #require(package.partData(drawingPath))
        package.setBinaryPart(drawingPath, data: Data(String(decoding: bytes, as: UTF8.self).replacingOccurrences(
            of: "</xdr:wsDr>",
            with: shape("Formula", "<xdr:txBody><a14:m/></xdr:txBody>") + shape("Button", "<a14:compatExt/>") + "</xdr:wsDr>"
        ).utf8))
        var book = try Workbook(data: package.serialize())
        #expect(book.sheets[0].preservedDrawingAnchors.count == 2)
        var copy = book.sheets[0]
        copy.name = "Copy"
        book.sheets.append(copy)
        book.sheets[0].drawings.removeFirst()
        let saved = try Workbook(data: book.data())
        #expect(saved.sheets[0].preservedDrawingAnchors.count == 2)
        #expect(saved.sheets[2].preservedDrawingAnchors.map(\.belongsToControl) == [false])
    }

    /// Excel counts an escaped character of a sheet name as one.
    @Test func longEscapedSheetNamesStaySavable() throws {
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "Plan", rows: [[1]])]).data())
        let path = "/xl/workbook.xml", name = "Twenty-five characters_x005F_x"
        let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        package.setBinaryPart(path, data: Data(xml.replacingOccurrences(of: "\"Plan\"", with: "\"\(name) more\"").utf8))
        var book = try Workbook(data: package.serialize())
        #expect(book.sheets[0].name.utf16.count > 31)
        book.sheets[0]["A1"] = 2
        #expect(try Workbook(data: book.data()).sheets[0]["A1"]?.value == 2)
    }

    /// The other file has parts of the same names, but with other content.
    @Test func sheetOfAnotherFileBringsItsShapes() throws {
        let other = try Workbook(data: smartArt(text: "theirs").serialize())
        for removesOwnSheet in [false, true] {
            var book = try Workbook(data: smartArt(text: "ours").serialize())
            var sheet = other.sheets[0]
            sheet.name = removesOwnSheet ? "Plan" : "Theirs"
            if removesOwnSheet { book.sheets = [sheet] } else { book.sheets.append(sheet) }
            let saved = try OPCPackage(data: book.data())
            let drawings = saved.partPaths.filter { $0.hasPrefix("/xl/drawings/") }
            let texts = try drawings.map { try diagramText(of: $0, in: saved)["rId5"] ?? "" }.sorted()
            #expect(texts == (removesOwnSheet ? ["theirs"] : ["ours", "theirs"]))
            #expect(saved.partPaths.count { $0.hasPrefix("/xl/diagrams/") } == (removesOwnSheet ? 5 : 10))
        }
        var fresh = Workbook(sheets: other.sheets)
        fresh.sheets[0].name = "New"
        let saved = try OPCPackage(data: fresh.data())
        #expect(try diagramText(of: drawingPath, in: saved).count == 5)
        #expect(saved.hasPart("/xl/media/image1.png"))
    }

    private func fixture(formula: String = "'R&D''s data'!$B$2:$B$3") throws -> OPCPackage {
        let book = Workbook(sheets: [
            Worksheet(name: "Dashboard"),
            Worksheet(name: "R&D's data", rows: [["City", "Sales"], ["London", 10], ["Tokyo", 20]])
        ])
        var package = try OPCPackage(data: book.data())
        let rel = OPCNamespaces.relationships
        let sheetPath = "/xl/worksheets/sheet1.xml"
        package.addRelationship(from: sheetPath, type: rel + "/drawing", target: "../drawings/drawing1.xml",
                                preferredId: "draw")
        package.setBinaryPart(sheetPath, data: Data("""
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="\(rel)">
          <cols><col min="1" max="1" width="13"/></cols><sheetData/><drawing r:id="draw"/>
        </worksheet>
        """.utf8))
        package.addRelationship(from: drawingPath, type: rel + "/image", target: "../media/image1.png", preferredId: "img")
        package.addRelationship(from: drawingPath, type: rel + "/chart", target: "../charts/chart1.xml", preferredId: "plot")
        package.setBinaryPart(drawingPath, contentType: "application/vnd.openxmlformats-officedocument.drawing+xml", data: Data("""
        <xdr:wsDr xmlns:xdr="http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing"
                  xmlns:r="\(rel)" xmlns:a="\(OPCNamespaces.drawingML)" xmlns:c="\(OPCNamespaces.chartML)">
          <xdr:oneCellAnchor>
            <xdr:from><xdr:col>1</xdr:col><xdr:colOff>25400</xdr:colOff><xdr:row>0</xdr:row><xdr:rowOff>12700</xdr:rowOff></xdr:from>
            <xdr:ext cx="508000" cy="254000"/>
            <xdr:pic><xdr:nvPicPr><xdr:cNvPr id="1" name="Icon" descr="Green"/></xdr:nvPicPr>
              <xdr:blipFill><a:blip r:embed="img"/></xdr:blipFill>
            </xdr:pic><xdr:clientData/>
          </xdr:oneCellAnchor>
          <xdr:twoCellAnchor>
            <xdr:from><xdr:col>0</xdr:col><xdr:row>3</xdr:row></xdr:from>
            <xdr:to><xdr:col>6</xdr:col><xdr:colOff>12700</xdr:colOff><xdr:row>16</xdr:row></xdr:to>
            <xdr:graphicFrame><a:graphic><a:graphicData><c:chart r:id="plot"/></a:graphicData></a:graphic></xdr:graphicFrame>
            <xdr:clientData/>
          </xdr:twoCellAnchor>
        </xdr:wsDr>
        """.utf8))
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNg+M8AAAICAQB7CYF4AAAAAElFTkSuQmCC"
        let png = try #require(Data(base64Encoded: pngBase64))
        package.setBinaryPart("/xl/media/image1.png", contentType: "image/png", data: png)
        package.setBinaryPart(chartPath, contentType: OPCContentTypes.chart, data: Data("""
        <c:chartSpace xmlns:c="\(OPCNamespaces.chartML)"><c:chart><c:plotArea><c:barChart>
          <c:barDir val="col"/><c:ser>
            <c:tx><c:strRef><c:f>'R&amp;D''s data'!$B$1</c:f></c:strRef></c:tx>
            <c:cat><c:strRef><c:f>'R&amp;D''s data'!$A$2:$A$3</c:f></c:strRef></c:cat>
            <c:val><c:numRef><c:f>\(formula.replacingOccurrences(of: "&", with: "&amp;"))</c:f>
              <c:numCache><c:pt idx="0" formatCode="0.00"><c:v>99</c:v></c:pt></c:numCache>
            </c:numRef></c:val>
          </c:ser>
        </c:barChart></c:plotArea></c:chart></c:chartSpace>
        """.utf8))
        return package
    }

    @Test func importEditAndRender() throws {
        let original = try fixture()
        var book = try Workbook(data: original.serialize())
        #expect(book.sheets[0].drawings.count == 2)
        guard case .chart(let source) = book.sheets[0].drawings.last?.content else {
            Issue.record("Missing embedded chart")
            return
        }
        #expect(source.categories == ["London", "Tokyo"])
        #expect(source.series.first?.name == "Sales")
        #expect(source.series.first?.values == [10, 20])

        try book.sheets[1].set(38, at: "B3")
        let page = try book.page(at: 0)
        // The chart of the file has no fill of its own, so its area is white.
        guard page.elements.count == 3, case .picture(let image) = page.elements[0], case .shape(let area) = page.elements[1],
              case .chart(let chart) = page.elements[2] else {
            Issue.record("Expected a picture and a chart")
            return
        }
        #expect(image.frame == .pt(x: 120.65, y: 55, width: 40, height: 20))
        #expect(image.altText == "Green")
        #expect(chart.frame == .pt(x: 50.4, y: 99, width: 309.25, height: 195))
        #expect(area.frame == chart.frame && area.fill == .solid(.white))
        #expect(chart.chart.series.first?.values == [10, 38])
        let svg = String(decoding: try page.export(.svg), as: UTF8.self)
        #expect(svg.contains("data:image/png;base64,") && svg.contains("Tokyo"))
        let bytes = try book.data()
        let saved = try OPCPackage(data: bytes)
        #expect(saved.partData(drawingPath) == original.partData(drawingPath))
        let updated = String(decoding: try #require(saved.partData(chartPath)), as: UTF8.self)
        #expect(updated.contains("<c:v>38</c:v>"))
        #expect(!updated.contains("<c:v>99</c:v>"))
        #expect(updated.contains("formatCode=\"0.00\""))
        var unrelated = try Workbook(data: original.serialize())
        unrelated.sheets[1]["G9"] = 42
        #expect(try OPCPackage(data: unrelated.data()).partData(chartPath) == original.partData(chartPath))
        #expect(saved.relationships(for: drawingPath) == original.relationships(for: drawingPath))
        let reloaded = try Workbook(data: bytes)
        #expect(reloaded.sheets[0].drawings.count == 2)
        #expect(try reloaded.page(at: 0) == page)
    }

    @Test func addedDrawingKeepsInternalLinkFragments() throws {
        var package = try fixture()
        let xml = try #require(package.partData(drawingPath))
        let anchor = """
        <xdr:oneCellAnchor><xdr:sp><xdr:nvSpPr><xdr:cNvPr id="7" name="Links">
        <a:hlinkClick r:id="jump"/><a:hlinkHover r:id="other"/>
        </xdr:cNvPr></xdr:nvSpPr></xdr:sp><xdr:clientData/></xdr:oneCellAnchor>
        """
        let patched = String(decoding: xml, as: UTF8.self).replacingOccurrences(of: "</xdr:wsDr>", with: anchor + "</xdr:wsDr>")
        package.setBinaryPart(drawingPath, data: Data(patched.utf8))
        package.addRelationship(from: drawingPath, type: OPCRelationshipTypes.hyperlink, target: "#Dashboard!A1", preferredId: "jump")
        package.addRelationship(from: drawingPath, type: OPCRelationshipTypes.hyperlink,
                                target: "../worksheets/sheet1.xml#A2", preferredId: "other")
        var book = try Workbook(data: package.serialize())
        book.sheets[0].addChart(OfficeChart(.line, series: [.init(name: "New", values: [1])]),
                                at: try CellAddress("C1"), size: .init(width: .pt(50), height: .pt(50)))
        book.sheets[0].drawings.removeFirst() // Force the writer to remap the remaining anchors.
        let saved = try OPCPackage(data: book.data())
        let links = saved.partPaths.flatMap { saved.relationships(for: $0) }.filter { $0.type == OPCRelationshipTypes.hyperlink }
        #expect(Set(links.map(\.target)) == ["#Dashboard!A1", "../worksheets/sheet1.xml#A2"])
    }

    @Test func sheetCopyKeepsPictureAndChartLinks() throws {
        var package = try fixture()
        let xml = String(decoding: try #require(package.partData(drawingPath)), as: UTF8.self)
            .replacingOccurrences(of: "descr=\"Green\"/>", with: "descr=\"Green\"><a:hlinkClick r:id=\"rId1\"/></xdr:cNvPr>")
            .replacingOccurrences(of: "<a:blip ", with: "<a:blip cstate=\"print\" ")
            .replacingOccurrences(of: "<xdr:graphicFrame>", with: """
            <xdr:graphicFrame><xdr:nvGraphicFramePr><xdr:cNvPr id="2" name="Plot"><a:hlinkClick r:id="rId2"/>
            </xdr:cNvPr><xdr:cNvGraphicFramePr/></xdr:nvGraphicFramePr>
            """)
        package.setBinaryPart(drawingPath, data: Data(xml.utf8))
        for id in ["rId1", "rId2"] {
            package.addRelationship(from: drawingPath, type: OPCRelationshipTypes.hyperlink,
                                    target: "https://example.org/" + id, isExternal: true, preferredId: id)
        }
        let book = try Workbook(data: package.serialize())
        let saved = try OPCPackage(data: Workbook(sheets: book.sheets).data())
        let drawing = String(decoding: try #require(saved.partData(drawingPath)), as: UTF8.self)
        #expect(drawing.contains("cstate=\"print\""))
        for id in ["rId1", "rId2"] {
            #expect(drawing.contains("hlinkClick r:id=\"\(id)\""))
            let link = try #require(saved.relationships(for: drawingPath).first { $0.id == id })
            #expect(link.isExternal && link.target == "https://example.org/" + id)
        }
        #expect(try Workbook(data: saved.serialize()).sheets[0].drawings.count == 2)
    }

    @Test func appendingAChartKeepsPictureLinksAndChartRelationships() throws {
        var package = try fixture()
        let xml = String(decoding: try #require(package.partData(drawingPath)), as: UTF8.self)
            .replacingOccurrences(of: "descr=\"Green\"/>", with: "descr=\"Green\"><a:hlinkClick r:id=\"picLink\"/></xdr:cNvPr>")
        package.setBinaryPart(drawingPath, data: Data(xml.utf8))
        package.addRelationship(from: drawingPath, type: OPCRelationshipTypes.hyperlink, target: "#Dashboard!B3", preferredId: "picLink")
        var book = try Workbook(data: package.serialize())
        book.sheets[0].addChart(OfficeChart(.line, series: [.init(name: "New", values: [1])]),
                                at: try CellAddress("C1"), size: .init(width: .pt(50), height: .pt(50)))
        let saved = try OPCPackage(data: book.data())
        let updated = String(decoding: try #require(saved.partData(drawingPath)), as: UTF8.self)
        #expect(updated.contains("<a:hlinkClick r:id=\"picLink\""))
        #expect(saved.relationships(for: drawingPath).contains { $0.id == "picLink" && $0.target == "#Dashboard!B3" })
        #expect(saved.partData(chartPath) == package.partData(chartPath))
        #expect(try Workbook(data: saved.serialize()).sheets[0].drawings.count == 3)
    }

    @Test(arguments: ["Sheet1", "Budget"])
    func selfContainedChartDoesNotLinkToCells(sheetName: String) throws {
        var sheet = Worksheet(name: sheetName, rows: [["A", "B"], [1, 2], [3, 4]])
        let chart = OfficeChart(.columnClustered, categories: ["a", "b", "c"],
                                series: [.init(name: "Total", values: [99, 98, 97])])
        sheet.addChart(chart, at: try CellAddress("C3"), size: .init(width: .pt(160), height: .pt(100)))
        let data = try Workbook(sheets: [sheet]).data()
        let package = try OPCPackage(data: data)
        let xml = String(decoding: try #require(package.partData(chartPath)), as: UTF8.self)
        #expect(xml.contains("<c:numLit>"))
        #expect(xml.contains("<c:strLit>"))
        #expect(xml.contains("<c:tx><c:v>Total</c:v>"))
        #expect(!xml.contains("<c:f>"))
        let saved = try Workbook(data: data)
        guard case .chart(let restored) = saved.sheets[0].drawings.first?.content else {
            Issue.record("Expected a chart")
            return
        }
        #expect(restored.series.first?.values == [99, 98, 97])
        #expect(restored.series.first?.name == "Total")
        #expect(restored.categories == chart.categories)
    }

    @Test func editingStrictChartKeepsItsDrawingNamespaces() throws {
        var package = try fixture()
        let strict = "http://purl.oclc.org/ooxml/drawingml/"
        let xml = String(decoding: try #require(package.partData(chartPath)), as: UTF8.self)
            .replacingOccurrences(of: OPCNamespaces.chartML, with: strict + "chart")
        package.setBinaryPart(chartPath, data: Data(xml.utf8))
        var book = try Workbook(data: package.serialize())
        guard case .chart(var chart) = book.sheets[0].drawings[1].content else {
            Issue.record("Missing strict chart")
            return
        }
        chart.title = "Updated"
        chart.series[0].color = .rgb(0, 120, 255)
        chart.series[0].values = [42, 66]
        book.sheets[0].drawings[1].content = .chart(chart)
        let saved = try OPCPackage(data: book.data())
        let root = try #require(saved.xmlPart(chartPath)?.root)
        #expect(root[attribute: "xmlns:c"] == strict + "chart")
        #expect(root[attribute: "xmlns:a"] == strict + "main")
        #expect(root.textContent.contains("Updated"))
    }

    @Test func editingLinkedChartPreservesOtherSeriesAndParts() throws {
        var package = try fixture()
        let second = """
        <c:ser><c:idx val="8"/><c:order val="1"/><c:val><c:numRef>
        <c:f>'R&amp;D''s data'!$B$2:$B$3</c:f></c:numRef></c:val></c:ser>
        """
        let original = String(decoding: try #require(package.partData(chartPath)), as: UTF8.self)
            .replacingOccurrences(of: "</c:barChart>", with: second + "</c:barChart><c:valAx><c:axId val=\"12\"/></c:valAx>")
            .replacingOccurrences(of: "</c:chartSpace>", with: "<c:extLst><c:ext uri=\"keep\"/></c:extLst></c:chartSpace>")
        package.setBinaryPart(chartPath, data: Data(original.utf8))
        var book = try Workbook(data: package.serialize())
        guard case .chart(var model) = book.sheets[0].drawings[1].content else {
            Issue.record("Expected a chart")
            return
        }
        #expect(model.series.map(\.values) == [[10, 20], [10, 20]])
        model.title = "Revenue"
        model.series[0].color = .rgb(0, 120, 255)
        book.sheets[0].drawings[1].content = .chart(model)
        let styled = try OPCPackage(data: book.data())
        let colored = String(decoding: try #require(styled.partData(chartPath)), as: UTF8.self)
        #expect(colored.components(separatedBy: "<c:f>").count == 5)
        #expect(colored.contains("Revenue") && colored.contains("0078FF"))
        #expect(styled.partData(drawingPath) == package.partData(drawingPath))
        for part in package.partPaths where part != chartPath { #expect(package.partData(part) == styled.partData(part)) }
        book.sheets[1].name = "Data"
        model.series[0].values = [42, 66]
        book.sheets[0].drawings[1].content = .chart(model)
        book.sheets[1]["B3"] = 25
        let bytes = try book.data()
        let saved = try OPCPackage(data: bytes)
        let xml = String(decoding: try #require(saved.partData(chartPath)), as: UTF8.self)
        #expect(xml.contains("<c:val><c:numLit>"))
        #expect(xml.components(separatedBy: "Data!$B$2:$B$3").count == 2)
        #expect(xml.contains("uri=\"keep\"") && xml.contains("<c:axId val=\"12\""))
        let result = try Workbook(data: bytes)
        guard case .chart(let edited) = result.sheets[0].drawings[1].content else {
            Issue.record("Expected the edited chart")
            return
        }
        #expect(edited.title == "Revenue")
        #expect(edited.series.map(\.values) == [[42, 66], [10, 25]])
    }

    @Test func missingCellsUseChartCache() throws {
        let bytes = try fixture(formula: "Dashboard!$Z$1:$Z$2").serialize()
        let sheet = try Workbook(data: bytes).sheets[0]
        guard case .chart(let chart) = sheet.drawings.last?.content else {
            Issue.record("Expected chart with cached data")
            return
        }
        #expect(chart.series.first?.values == [99])
    }

    @Test func externalMediaAndRangeLimits() throws {
        var package = try fixture()
        package.relationshipsByPart[drawingPath]?[0].isExternal = true
        let external = try package.serialize()
        #expect(throws: OfficeError.self) { try Workbook(data: external) }
        let huge = try fixture(formula: "A1:XFD1048576").serialize()
        #expect(throws: OfficeError.limitExceeded("Chart reference budget exceeded")) {
            try Workbook(data: huge)
        }
        let expression = try fixture(formula: "SUM(B2:B3)").serialize()
        let loaded = try Workbook(data: expression)
        guard case .chart(let chart) = loaded.sheets[0].drawings.last?.content else {
            Issue.record("Missing cached chart")
            return
        }
        #expect(chart.series.first?.values == [99])
    }
}
