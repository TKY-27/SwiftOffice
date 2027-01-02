#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import SwiftOffice
import SwiftOfficeCore
import SwiftOfficeRender
@testable import SwiftXLSX
import Testing

@Suite("Pictures, charts and shapes on printed sheets")
struct SheetObjectTests {
    /// Excel's margins on A4. The page has room for 48 rows of 15 points.
    private static let (bodyLeft, bodyTop) = (50.4, 54.0)

    private static func sheet(size: OfficeSize, from cell: String) throws -> Worksheet {
        var sheet = Worksheet(name: "Data")
        let chart = OfficeChart(.columnClustered, categories: ["a", "b"], series: [ChartSeries(name: "One", values: [1, 2])])
        sheet.addChart(chart, at: try CellAddress(cell), size: size)
        return sheet
    }

    private static func pages(_ workbook: Workbook) throws -> [OfficePage] {
        let pages = try workbook.pages()
        #expect(try workbook.pageCount() == pages.count)
        return try (0..<pages.count).map(pages.page)
    }

    /// The frame of the only object of a page, and what the page shows of it.
    private static func object(on page: OfficePage) throws -> (frame: OfficeFrame, shown: OfficeFrame) {
        let element = try #require(page.elements.first)
        let frame = try #require(element.frame)
        guard case .group(let group) = element, group.clipsToFrame else { return (frame, frame) }
        return (try #require(group.elements.first?.frame), frame)
    }

    @Test func aChartGoesOnOnTheNextPage() throws {
        let pages = try Self.pages(Workbook(sheets: [Self.sheet(size: .pt(width: 200, height: 300), from: "A40")]))
        try #require(pages.count == 2)
        let (first, second) = (try Self.object(on: pages[0]), try Self.object(on: pages[1]))
        #expect(first.frame.size == .pt(width: 200, height: 300) && second.frame.size == first.frame.size)
        #expect(first.frame.y == .pt(Self.bodyTop + 39 * 15) && first.shown.maxY == .pt(Self.bodyTop + 48 * 15), "nine rows of it")
        #expect(second.frame.y == .pt(Self.bodyTop - 9 * 15) && second.shown.y == .pt(Self.bodyTop), "from where the first page ended")
    }

    @Test func aWideObjectTakesPagesToTheRight() throws {
        let pages = try Self.pages(Workbook(sheets: [Self.sheet(size: .pt(width: 900, height: 100), from: "B2")]))
        try #require(pages.count == 2)
        let (first, second) = (try Self.object(on: pages[0]), try Self.object(on: pages[1]))
        #expect(first.shown.maxX <= .pt(595.3 - Self.bodyLeft) && second.shown.x == .pt(Self.bodyLeft))
        let (shownFirst, hiddenSecond) = (first.shown.maxX - first.frame.x, second.shown.x - second.frame.x)
        #expect(abs((shownFirst - hiddenSecond).points) < 0.01)
    }

    @Test func aSheetFromRightToLeftCutsOnTheOtherSide() throws {
        var package = try OPCPackage(data: Workbook(sheets: [Self.sheet(size: .pt(width: 900, height: 100), from: "B2")]).data())
        let path = "/xl/worksheets/sheet1.xml"
        let source = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        let view = "<sheetViews><sheetView rightToLeft=\"1\" workbookViewId=\"0\"/></sheetViews><sheetData"
        let mirrored = source.replacingOccurrences(of: "<sheetData", with: view)
        try #require(mirrored != source)
        package.setBinaryPart(path, data: Data(mirrored.utf8))
        let pages = try Self.pages(Workbook(data: package.serialize()))
        let (first, second) = (try Self.object(on: pages[0]), try Self.object(on: pages[1]))
        #expect(first.frame.x < first.shown.x && first.frame.maxX < first.shown.maxX, "it goes on to the left")
        #expect(second.frame.maxX > second.shown.maxX)
    }

    @Test func objectsThatFitStayWhole() throws {
        let page = try Self.pages(Workbook(sheets: [Self.sheet(size: .pt(width: 200, height: 100), from: "A1")]))[0]
        guard case .chart(let chart) = page.elements.last else {
            Issue.record("a chart without a group around it")
            return
        }
        #expect(chart.frame == .pt(x: Self.bodyLeft, y: Self.bodyTop, width: 200, height: 100))
    }

    @Test func chartsHaveTheirAreaBehindThem() throws {
        let package = try OPCPackage(data: Workbook(sheets: [Self.sheet(size: .pt(width: 200, height: 100), from: "A1")]).data())
        let path = try #require(package.partPaths.first { $0.hasPrefix("/xl/charts/chart") && $0.hasSuffix(".xml") })
        let source = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        func area(_ properties: String) throws -> AutoShape? {
            var package = package
            let changed = source.replacingOccurrences(of: "</c:chart>", with: "</c:chart><c:spPr>\(properties)</c:spPr>")
            package.setBinaryPart(path, data: Data(changed.utf8))
            let page = try Self.pages(Workbook(data: package.serialize()))[0]
            guard case .shape(let shape) = page.elements.first else { return nil }
            return shape
        }
        let line = "<a:ln w=\"25400\"><a:solidFill><a:srgbClr val=\"0000FF\"/></a:solidFill></a:ln>"
        let filled = try area("<a:solidFill><a:srgbClr val=\"00FF00\"/></a:solidFill>" + line)
        #expect(filled?.fill == .hex("00FF00") && filled?.stroke == OfficeStrokeStyle(width: .pt(2), color: .hex("0000FF")))
        #expect(try area("<a:noFill/><a:ln><a:noFill/></a:ln>") == nil)
        let plain = try area("")
        #expect(plain?.fill == .solid(.white) && plain?.stroke == nil, "cells do not show through")
    }

    @Test func aCutObjectEndsAtItsEdgeInEveryFormat() throws {
        let shape = PageElement.shape(AutoShape(
            .rectangle, frame: .pt(x: 0, y: 0, width: 100, height: 100), fill: .hex("FF0000"), stroke: nil
        ))
        var group = ShapeGroup(frame: .pt(x: 20, y: 20, width: 40, height: 40), elements: [shape])
        group.clipsToFrame = true
        let page = OfficePage(size: .pt(width: 100, height: 100), elements: [.group(group)])
        func isCut(_ bytes: [UInt8]) -> Bool {
            func isRed(_ x: Int, _ y: Int) -> Bool { bytes[(y * 100 + x) * 4 + 1] < 128 }
            return isRed(40, 40) && !isRed(10, 40) && !isRed(40, 80) && !isRed(70, 70)
        }
        #expect(isCut(try page.softwareRasterize(scale: 1).toRGBABytes()))
        #expect(String(decoding: try page.export(.svg), as: UTF8.self).contains("clip-path"))
        #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
        var bytes = [UInt8](repeating: 0, count: 100 * 100 * 4)
        let image = try page.render(scale: 1)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 400,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.draw(image, in: CGRect(x: 0, y: 0, width: 100, height: 100))
        }
        #expect(isCut(bytes))
        #endif
        #expect(try JSONDecoder().decode(OfficePage.self, from: JSONEncoder().encode(page)) == page)
    }

    // MARK: - Shapes

    private static func anchor(_ shape: String, from: (column: Int, row: Int) = (1, 1), data: String = "<xdr:clientData/>") -> String {
        """
        <xdr:oneCellAnchor><xdr:from><xdr:col>\(from.column)</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>\(from.row)</xdr:row>\
        <xdr:rowOff>0</xdr:rowOff></xdr:from><xdr:ext cx="1270000" cy="635000"/>\(shape)\(data)</xdr:oneCellAnchor>
        """
    }

    private static func shape(_ properties: String, text: String = "", hidden: String = "0") -> String {
        """
        <xdr:sp><xdr:nvSpPr><xdr:cNvPr id="2" name="Shape" descr="A shape" hidden="\(hidden)"/><xdr:cNvSpPr/></xdr:nvSpPr>\
        <xdr:spPr>\(properties)</xdr:spPr><xdr:style><a:lnRef idx="2"><a:schemeClr val="accent2"/></a:lnRef>\
        <a:fillRef idx="1"><a:schemeClr val="accent1"/></a:fillRef><a:effectRef idx="0"/>\
        <a:fontRef idx="minor"><a:schemeClr val="accent3"/></a:fontRef></xdr:style>\(text)</xdr:sp>
        """
    }

    /// The elements of the first page of a sheet with these anchors.
    private static func elements(_ anchors: String, scale: Int? = nil) throws -> [PageElement] {
        var sheet = try sheet(size: .pt(width: 100, height: 100), from: "A1")
        sheet.pageSetup = scale.map { WorksheetPageSetup(scale: $0) }
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let path = try #require(package.partPaths.first { $0.hasPrefix("/xl/drawings/drawing") })
        package.setBinaryPart(path, data: Data("""
        <xdr:wsDr xmlns:xdr="http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing" \
        xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">\(anchors)</xdr:wsDr>
        """.utf8))
        return try pages(Workbook(data: package.serialize())).first?.elements ?? []
    }

    @Test func shapesFollowTheirStyleAndText() throws {
        let text = """
        <xdr:txBody><a:bodyPr anchor="ctr" lIns="127000"/><a:p><a:pPr algn="ctr"/>\
        <a:r><a:rPr sz="2000" b="1"/><a:t>Hello</a:t></a:r></a:p></xdr:txBody>
        """
        let elements = try Self.elements(Self.anchor(Self.shape("<a:prstGeom prst=\"ellipse\"/>", text: text)), scale: 50)
        guard case .shape(let shape) = elements.first else {
            Issue.record("a shape")
            return
        }
        #expect(shape.geometry == .ellipse && shape.altText == "A shape")
        #expect(shape.fill == .scheme(.accent1) && shape.stroke?.color == .scheme(.accent2))
        #expect(shape.frame.size == .pt(width: 50, height: 25), "half the size")
        let paragraph = try #require(shape.text?.paragraphs.first)
        let run = try #require(paragraph.runs.first)
        #expect(run.plainText == "Hello" && run.style.fontSize == 10 && run.style.isBold == true)
        #expect(run.style.color == .scheme(.accent3), "what the style says about text")
        #expect(paragraph.style.alignment == .center && shape.text?.verticalAnchor == .middle)
        #expect(shape.text?.insets.leading == .pt(5))
    }

    @Test func linesAndGroups() throws {
        let line = """
        <xdr:cxnSp><xdr:nvCxnSpPr><xdr:cNvPr id="3" name="Line"/><xdr:cNvCxnSpPr/></xdr:nvCxnSpPr><xdr:spPr><a:xfrm flipV="1"/>\
        <a:prstGeom prst="line"/><a:ln w="25400"><a:solidFill><a:srgbClr val="00FF00"/></a:solidFill><a:tailEnd type="triangle"/></a:ln>\
        </xdr:spPr></xdr:cxnSp>
        """
        let place = "<a:xfrm><a:off x=\"100\" y=\"0\"/><a:ext cx=\"100\" cy=\"50\"/></a:xfrm><a:prstGeom prst=\"rect\"/>"
        let group = """
        <xdr:grpSp><xdr:nvGrpSpPr><xdr:cNvPr id="4" name="Group"/><xdr:cNvGrpSpPr/></xdr:nvGrpSpPr><xdr:grpSpPr><a:xfrm>\
        <a:off x="0" y="0"/><a:ext cx="200" cy="100"/><a:chOff x="0" y="0"/><a:chExt cx="200" cy="100"/></a:xfrm></xdr:grpSpPr>\
        \(Self.shape(place))</xdr:grpSp>
        """
        let elements = try Self.elements(Self.anchor(line) + Self.anchor(group, from: (1, 10)))
        try #require(elements.count == 2)
        guard case .connector(let drawn) = elements[0], case .group(let shapes) = elements[1] else {
            Issue.record("a line and a group")
            return
        }
        #expect(drawn.stroke == OfficeStrokeStyle(width: .pt(2), color: .hex("00FF00"), tailArrow: .triangle) && drawn.isFlippedVertically)
        #expect(shapes.frame.size == .pt(width: 100, height: 50))
        #expect(shapes.childCoordinateFrame?.width == .emu(200) && shapes.elements.first?.frame?.x == .emu(100))
    }

    @Test func aShapeOnItsSideFillsItsAnchor() throws {
        let elements = try Self.elements(
            Self.anchor(Self.shape("<a:xfrm rot=\"5400000\"/><a:prstGeom prst=\"rightArrow\"/>"), from: (1, 4))
        )
        guard case .shape(let shape) = elements.first else {
            Issue.record("a shape")
            return
        }
        #expect(shape.frame.size == .pt(width: 50, height: 100), "turned, it is 100 points wide")
        #expect(shape.rotation == 90 && shape.frame.y == .pt(Self.bodyTop + 4 * 15 - 25))
    }

    @Test func hiddenShapesAndThoseThatAreNotPrintedStayAway() throws {
        let box = "<a:prstGeom prst=\"rect\"/>"
        let elements = try Self.elements(
            Self.anchor(Self.shape(box, hidden: "1"))
                + Self.anchor(Self.shape(box), data: "<xdr:clientData fPrintsWithSheet=\"0\"/>")
        )
        #expect(elements.isEmpty)
    }
}
