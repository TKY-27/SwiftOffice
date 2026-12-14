import Foundation
import SwiftXLSX
import Testing

@Suite("Anchored worksheet drawings")
struct WorksheetDrawingTests {
    private let drawingPath = "/xl/drawings/drawing1.xml"
    private let chartPath = "/xl/charts/chart1.xml"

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
              <c:numCache><c:pt idx="0"><c:v>99</c:v></c:pt></c:numCache>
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
        guard page.elements.count == 3, case .picture(let image) = page.elements[1],
              case .chart(let chart) = page.elements[2] else {
            Issue.record("Expected title followed by picture and chart")
            return
        }
        #expect(image.frame == .pt(x: 102, y: 54, width: 40, height: 20))
        #expect(image.altText == "Green")
        #expect(chart.frame == .pt(x: 28, y: 98, width: 313, height: 195))
        #expect(chart.chart.series.first?.values == [10, 38])
        let svg = String(decoding: try page.export(.svg), as: UTF8.self)
        #expect(svg.contains("data:image/png;base64,") && svg.contains("Tokyo"))
        let bytes = try book.data()
        let saved = try OPCPackage(data: bytes)
        #expect(saved.partData(drawingPath) == original.partData(drawingPath))
        #expect(saved.partData(chartPath) == original.partData(chartPath))
        #expect(saved.relationships(for: drawingPath) == original.relationships(for: drawingPath))
        let reloaded = try Workbook(data: bytes)
        #expect(reloaded.sheets[0].drawings.count == 2)
        #expect(try reloaded.page(at: 0) == page)
    }

    @Test func externalMediaAndRangeLimits() throws {
        var package = try fixture()
        package.relationshipsByPart[drawingPath]?[0].isExternal = true
        let external = try package.serialize()
        #expect(throws: SpreadsheetError.self) { try Workbook(data: external) }
        let huge = try fixture(formula: "A1:XFD1048576").serialize()
        #expect(throws: OfficeError.securityLimitExceeded("Chart reference budget exceeded")) {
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
