import Foundation
import Testing
@testable import SwiftPPTX

@Suite("PowerPoint layout inheritance")
struct InheritedLayoutTests {
    @Test("A title inherits layout geometry and master typography without flattening the source")
    func titleInheritance() throws {
        let source = Presentation(slides: [Slide(layout: .titleSlide, title: "Visible")])
        var package = try OPCPackage(data: source.data())
        let namespaces = "xmlns:p=\"\(OPCNamespaces.presentationML)\" xmlns:a=\"\(OPCNamespaces.drawingML)\""
        let layout = """
        <p:sldLayout \(namespaces) type="title"><p:cSld><p:spTree>
          <p:sp><p:nvSpPr><p:nvPr><p:ph type="ctrTitle"/></p:nvPr></p:nvSpPr>
            <p:spPr><a:xfrm><a:off x="127000" y="254000"/><a:ext cx="5080000" cy="1270000"/></a:xfrm></p:spPr>
            <p:txBody><a:lstStyle><a:lvl1pPr algn="r"/></a:lstStyle>
              <a:p><a:r><a:t>Layout prompt</a:t></a:r></a:p></p:txBody>
          </p:sp>
        </p:spTree></p:cSld></p:sldLayout>
        """
        let master = """
        <p:sldMaster \(namespaces)><p:cSld>
          <p:bg><p:bgPr><a:solidFill><a:srgbClr val="123456"/></a:solidFill></p:bgPr></p:bg>
          <p:spTree><p:sp><p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="1270000" cy="254000"/></a:xfrm></p:spPr>
            <p:txBody><a:p><a:r><a:t>Master artwork</a:t></a:r></a:p></p:txBody>
          </p:sp></p:spTree>
        </p:cSld><p:txStyles><p:titleStyle><a:lvl1pPr algn="l"><a:defRPr sz="3100" b="1"/></a:lvl1pPr>
        </p:titleStyle></p:txStyles></p:sldMaster>
        """
        package.setBinaryPart("/ppt/slideLayouts/slideLayout1.xml", data: Data(layout.utf8))
        package.setBinaryPart("/ppt/slideMasters/slideMaster1.xml", data: Data(master.utf8))
        let deck = try Presentation(data: package.serialize())
        let slide = try #require(deck.slides.first)
        let resolved = deck.resolvedSlideForRendering(slide)
        #expect(resolved.background == .solid(.rgb(0x12, 0x34, 0x56)))
        guard case .textBox(let title) = resolved.elements.last else {
            Issue.record("Missing resolved title")
            return
        }
        #expect(title.frame == .pt(x: 10, y: 20, width: 400, height: 100))
        #expect(title.text.paragraphs.first?.style.alignment == .trailing)
        #expect(title.text.paragraphs.first?.runs.first?.style.fontSize == 31)
        let svg = try XMLTreeParser.parse(deck.export(.svg)).root
        #expect(svg.textContent.contains("Master artwork"))
        #expect(!svg.textContent.contains("Layout prompt"))
        #expect(svg.textContent.components(separatedBy: "Visible").count == 2)
        let original = try #require(try OPCPackage(data: deck.data()).xmlPart("/ppt/slides/slide1.xml"))
        #expect(!original.root.textContent.contains("Master artwork"))
        #expect(original.root.firstChild(localName: "cSld")?.firstChild(localName: "bg") == nil)
    }
}
