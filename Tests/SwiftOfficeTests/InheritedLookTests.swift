import Foundation
@testable import SwiftDOCX
import SwiftOfficeCore
@testable import SwiftOfficeRender
import SwiftPPTX
import Testing

/// What shapes take from their style, their theme and their layout.
@Suite("Inherited looks of shapes")
struct InheritedLookTests {
    private static func shapeXML(style: String, list: String, run: String = "") -> String {
        """
        <p:sp><p:nvSpPr><p:cNvPr id="7" name="S"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x="0" y="0"/>\
        <a:ext cx="2540000" cy="1270000"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr>\(style)\
        <p:txBody><a:bodyPr/><a:lstStyle>\(list)</a:lstStyle><a:p><a:r><a:rPr lang="en-US">\(run)</a:rPr><a:t>Text</a:t></a:r></a:p>\
        </p:txBody></p:sp>
        """
    }

    /// The text style on the page of a slide with one shape.
    private static func style(of shape: String) throws -> TextStyle {
        var package = try OPCPackage(data: Presentation(slides: [Slide()]).data())
        let slide = String(decoding: try #require(package.partData("/ppt/slides/slide1.xml")), as: UTF8.self)
        let changed = slide.replacingOccurrences(of: "</p:spTree>", with: shape + "</p:spTree>")
        package.setBinaryPart("/ppt/slides/slide1.xml", data: Data(changed.utf8))
        let page = try Presentation(data: package.serialize()).pages().page(at: 0)
        let body = page.elements.lazy.compactMap { element -> TextBody? in
            if case .shape(let shape) = element { shape.text } else { nil }
        }.first
        return try #require(body).paragraphs[0].runs[0].style
    }

    private static let reference = "<p:style><a:lnRef idx=\"0\"><a:schemeClr val=\"accent1\"/></a:lnRef><a:fillRef idx=\"1\">"
        + "<a:schemeClr val=\"accent1\"/></a:fillRef><a:effectRef idx=\"0\"><a:schemeClr val=\"accent1\"/></a:effectRef>"
        + "<a:fontRef idx=\"major\"><a:schemeClr val=\"lt1\"/></a:fontRef></p:style>"

    @Test func textOfSlideShapes() throws {
        let plain = try Self.style(of: Self.shapeXML(style: "", list: ""))
        #expect(plain.fontSize == 18 && plain.color == .scheme(.text1), "the text style of the presentation")

        let styled = try Self.style(of: Self.shapeXML(style: Self.reference, list: ""))
        #expect(styled.color == .scheme(.light1) && styled.fonts.latin == "+mj-lt" && styled.fontSize == 18, "white on blue, as drawn")

        let list = "<a:lvl1pPr><a:defRPr sz=\"5400\"><a:solidFill><a:srgbClr val=\"C00000\"/></a:solidFill></a:defRPr></a:lvl1pPr>"
        let own = try Self.style(of: Self.shapeXML(style: Self.reference, list: list))
        #expect(own.fontSize == 54 && own.color == .hex("C00000"), "the list style of the shape is stronger")

        let run = "<a:solidFill><a:srgbClr val=\"00B050\"/></a:solidFill>"
        #expect(try Self.style(of: Self.shapeXML(style: Self.reference, list: list, run: run)).color == .hex("00B050"))
    }

    @Test func listStylesAreSaved() throws {
        var package = try OPCPackage(data: Presentation(slides: [Slide()]).data())
        let list = "<a:lvl1pPr><a:defRPr sz=\"5400\"/></a:lvl1pPr>"
        let slide = String(decoding: try #require(package.partData("/ppt/slides/slide1.xml")), as: UTF8.self)
            .replacingOccurrences(of: "</p:spTree>", with: Self.shapeXML(style: "", list: list) + "</p:spTree>")
        package.setBinaryPart("/ppt/slides/slide1.xml", data: Data(slide.utf8))
        // The shape in another presentation has no source to take its list style from.
        let copy = Presentation(slides: [Slide(elements: try Presentation(data: package.serialize()).slides[0].elements)])
        let saved = try #require(try OPCPackage(data: copy.data()).partData("/ppt/slides/slide1.xml"))
        #expect(String(decoding: saved, as: UTF8.self).contains("sz=\"5400\""))
    }

    @Test func titlesShrinkIntoTheirPlaceholder() throws {
        let long = String(repeating: "A title that needs many lines ", count: 8)
        func autofit(_ deck: Presentation) throws -> TextAutofit? {
            try deck.pages().page(at: 0).elements.lazy.compactMap { element in
                if case .textBox(let box) = element { box.text.autofit } else { nil }
            }.first
        }
        let deck = Presentation(slides: [Slide(title: long)])
        #expect(try autofit(deck) == .shrinkText())
        #expect(try autofit(Presentation(data: deck.data())) == .shrinkText())
    }

    @Test func wordShapesUseTheirStyleAndTheTheme() throws {
        var package = try OPCPackage(data: WordDocument(blocks: []).data())
        let theme = Theme(palette: ThemePalette(light1: .hex("FFFFFF"), accent1: .hex("4F81BD")))
        try package.setXMLPart("/word/theme/theme1.xml", contentType: ThemePart.contentType, document: ThemePart.document(theme))
        package.addRelationship(from: "/word/document.xml", type: OPCNamespaces.relationships + "/theme", target: "theme/theme1.xml")
        let reference = Self.reference.replacingOccurrences(of: "p:style", with: "wps:style")
            .replacingOccurrences(of: "lnRef idx=\"0\"><a:schemeClr val=\"accent1\"/>", with: "lnRef idx=\"2\"><a:srgbClr val=\"FF0000\"/>")
        let body = """
        <w:p><w:r><w:drawing><wp:inline><wp:extent cx="1270000" cy="635000"/><wp:docPr id="1" name="S"/>\
        <a:graphic><a:graphicData uri="http://schemas.microsoft.com/office/word/2010/wordprocessingShape">\
        <wps:wsp><wps:cNvSpPr/><wps:spPr><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></wps:spPr>\(reference)\
        <wps:txbx><w:txbxContent><w:p><w:r><w:t>Text</w:t></w:r></w:p></w:txbxContent></wps:txbx><wps:bodyPr/></wps:wsp>\
        </a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>
        """
        let namespaces = """
        xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" \
        xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" \
        xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" \
        xmlns:wps="http://schemas.microsoft.com/office/word/2010/wordprocessingShape"
        """
        package.setBinaryPart("/word/document.xml", data: Data("<w:document \(namespaces)><w:body>\(body)</w:body></w:document>".utf8))
        let page = try WordDocument(data: package.serialize()).pages().page(at: 0)
        let shape = try #require(page.elements.lazy.compactMap { if case .shape(let shape) = $0 { shape } else { nil } }.first)
        #expect(shape.fill == .solid(.hex("4F81BD")) && shape.stroke?.color == .hex("FF0000"))
        #expect(shape.text?.paragraphs[0].runs[0].style.color == .hex("FFFFFF"))
        #expect(page.theme.resolveColor(.scheme(.accent1)) == page.theme.resolveColor(.hex("4F81BD")), "charts and links take it too")
    }

    @Test func dataLabelsDoNotCoverEachOther() throws {
        func labels(_ series: Int, width: Double) throws -> [TextBox] {
            let chart = OfficeChart(
                .columnClustered, title: "T", categories: ["A", "B"],
                series: (0..<series).map { ChartSeries(name: "S\($0)", values: [12.5 + Double($0) / 10, 11.4]) }, showsDataLabels: true
            )
            let page = OfficePage(size: OfficeSize(width: .pt(600), height: .pt(400)), elements: [
                .chart(ChartElement(chart, frame: .pt(x: 0, y: 0, width: width, height: 300)))
            ])
            return try page.drawingElements().compactMap { element in
                guard case .textBox(let box) = element, box.name?.hasPrefix("DataLabel") == true else { return nil }
                return box
            }
        }
        let (roomy, crowded) = (try labels(2, width: 600), try labels(16, width: 400))
        #expect(roomy.count == 4)
        #expect((1..<32).contains(crowded.count))
        let sizes = try [roomy, crowded].map { try #require($0[0].text.paragraphs[0].runs[0].style.fontSize) }
        #expect(sizes[1] < sizes[0])
        for (index, one) in crowded.enumerated() {
            for other in crowded[(index + 1)...] {
                let isApart = abs(one.frame.midX.points - other.frame.midX.points) > sizes[1]
                    || abs(one.frame.midY.points - other.frame.midY.points) > sizes[1] * 0.8
                #expect(isApart)
            }
        }
    }
}
