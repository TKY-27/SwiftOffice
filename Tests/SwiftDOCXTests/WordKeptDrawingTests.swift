import Foundation
@testable import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import Testing

@Suite("Groups and VML drawings on pages")
struct WordKeptDrawingTests {
    private static let namespaces = """
    xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:v="urn:schemas-microsoft-com:vml" \
    xmlns:o="urn:schemas-microsoft-com:office:office" xmlns:w10="urn:schemas-microsoft-com:office:word" \
    xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" \
    xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" \
    xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" \
    xmlns:wpg="http://schemas.microsoft.com/office/word/2010/wordprocessingGroup" \
    xmlns:wps="http://schemas.microsoft.com/office/word/2010/wordprocessingShape"
    """

    /// A document with one paragraph that holds `drawing` and then `text`. Its margins are 72 points.
    private static func document(_ drawing: String, text: String = "") throws -> WordDocument {
        var package = try OPCPackage(data: WordDocument(blocks: [.paragraph("x")]).data())
        package.setBinaryPart("/word/document.xml", data: Data("""
        <w:document \(namespaces)><w:body><w:p><w:r>\(drawing)</w:r><w:r><w:t xml:space="preserve">\(text)</w:t></w:r></w:p>\
        <w:sectPr><w:pgSz w:w="12240" w:h="15840"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" \
        w:header="720" w:footer="720" w:gutter="0"/></w:sectPr></w:body></w:document>
        """.utf8))
        return try WordDocument(data: package.serialize())
    }

    private static func elements(_ drawing: String, text: String = "") throws -> [PageElement] {
        try document(drawing, text: text).pages().page(at: 0).elements
    }

    private static func box(_ text: String, style: String = "", inset: String = "") -> String {
        "<v:textbox style=\"\(style)\"\(inset)><w:txbxContent><w:p><w:r><w:t>\(text)</w:t></w:r></w:p></w:txbxContent></v:textbox>"
    }

    /// All shapes, lines and texts with their places on the page.
    private static func flat(
        _ elements: [PageElement], in frame: (x: Double, y: Double) = (0, 0)
    ) -> [(element: PageElement, x: Double, y: Double)] {
        elements.flatMap { element -> [(element: PageElement, x: Double, y: Double)] in
            let place = (x: frame.x + (element.frame?.x.points ?? 0), y: frame.y + (element.frame?.y.points ?? 0))
            guard case .group(let group) = element else { return [(element, place.x, place.y)] }
            let area = group.childCoordinateFrame ?? group.frame
            return flat(group.elements, in: (place.x - area.x.points, place.y - area.y.points))
        }
    }

    private static func texts(_ elements: [PageElement]) -> [String] {
        flat(elements).compactMap { item in
            switch item.element {
            case .textBox(let box): box.text.plainText
            case .shape(let shape): shape.text?.plainText
            default: nil
            }
        }.filter { !$0.isEmpty }
    }

    // MARK: - VML

    @Test func aGroupScalesItsChildren() throws {
        // 200 by 100 points show 2000 by 1000 units from (100, 50).
        let elements = try Self.elements("""
        <w:pict><v:group style="position:absolute;margin-left:10pt;margin-top:20pt;width:200pt;height:100pt" \
        coordorigin="100,50" coordsize="2000,1000">\
        <v:rect style="position:absolute;left:100;top:50;width:500;height:250" fillcolor="#f00" stroked="f"/>\
        <v:group style="position:absolute;left:1100;top:50;width:1000;height:1000" coordsize="10,10">\
        <v:oval style="position:absolute;left:5;top:5;width:5;height:5" fillcolor="navy" strokecolor="#00ff00" strokeweight="2pt">\
        \(Self.box("7"))</v:oval></v:group>\
        <v:line from="2100,1050" to="1100,550" strokecolor="blue"><v:stroke endarrow="block"/></v:line></v:group></w:pict>
        """)
        let all = Self.flat(elements)
        let shapes = all.compactMap { item in if case .shape(let shape) = item.element { (shape, item.x, item.y) } else { nil } }
        try #require(shapes.count == 2)
        #expect(shapes[0].0.fill == .hex("FF0000") && shapes[0].0.stroke == nil && shapes[0].0.frame.size == .pt(width: 50, height: 25))
        #expect(abs(shapes[0].1 - 82) < 0.01 && abs(shapes[0].2 - 92) < 0.01, "in the corner of the group")
        #expect(shapes[1].0.geometry == .ellipse && shapes[1].0.fill == .hex("000080"))
        #expect(shapes[1].0.frame.size == .pt(width: 50, height: 50))
        #expect(shapes[1].0.stroke == OfficeStrokeStyle(width: .pt(2), color: .hex("00FF00")))
        #expect(abs(shapes[1].1 - (82 + 150)) < 0.01 && abs(shapes[1].2 - (92 + 50)) < 0.01)
        let line = try #require(all.compactMap { if case .connector(let line) = $0.element { line } else { nil } }.first)
        #expect(line.frame.size == .pt(width: 100, height: 50) && line.isFlippedHorizontally && line.isFlippedVertically)
        #expect(line.stroke.tailArrow == .triangle)
        #expect(Self.texts(elements) == ["7"], "and not in the paragraph")
    }

    @Test func textGoesAroundAShape() throws {
        let shape = """
        <w:pict><v:shape type="#_x0000_t202" style="position:absolute;margin-left:0;margin-top:0;width:150pt;height:60pt;z-index:1">\
        \(Self.box("Inside"))<w10:wrap type="square"/></v:shape></w:pict>
        """
        let elements = try Self.elements(shape, text: String(repeating: "Some words. ", count: 60))
        let lines = elements.compactMap { if case .textBox(let box) = $0 { box.frame } else { nil } }
        #expect(lines.contains { $0.y.points < 132 } && lines.allSatisfy { $0.y.points >= 132 || $0.x.points >= 72 + 150 + 9 - 0.1 })
        #expect(lines.contains { $0.y.points > 132 && $0.x == .pt(72) })
    }

    @Test func replacedTextIsShown() throws {
        var document = try Self.document("<w:pict><v:rect style=\"width:200pt;height:40pt\">\(Self.box("Dear NAME"))</v:rect></w:pict>")
        #expect(Self.texts(try document.pages().page(at: 0).elements) == ["Dear NAME"])
        #expect(document.replaceText("NAME", with: "Ada") == 1)
        #expect(Self.texts(try document.pages().page(at: 0).elements) == ["Dear Ada"])
    }

    @Test func pageNumbersInANarrowCircle() throws {
        let field = "<w:fldSimple w:instr=\" PAGE \"><w:r><w:t>0</w:t></w:r></w:fldSimple><w:r><w:t>/10/</w:t></w:r>"
            + "<w:fldSimple w:instr=\" NUMPAGES \"><w:r><w:t>0</w:t></w:r></w:fldSimple>"
        let circle = """
        <w:pict><v:oval style="position:absolute;margin-left:0;margin-top:0;width:60pt;height:60pt"><v:textbox inset="0,0,0,0">\
        <w:txbxContent><w:p>\(field)</w:p></w:txbxContent></v:textbox></v:oval></w:pict>
        """
        let text = "</w:t></w:r><w:r><w:br w:type=\"page\"/></w:r><w:r><w:t>Next"
        #expect(Self.texts(try Self.elements(circle, text: text)) == ["1/10/2"], "on one line, with the zero of the text")
    }

    @Test("Turned and flipped shapes", arguments: [
        ("rotation:30", 30.0, false), ("rotation:30;flip:x", -30, true), ("rotation:1966080fd", 30, false)
    ])
    func rotation(style: String, degrees: Double, isFlipped: Bool) throws {
        let shape = "<w:pict><v:rect style=\"position:absolute;width:80pt;height:40pt;\(style)\"/></w:pict>"
        guard case .shape(let drawn) = try Self.elements(shape).first else { return #expect(Bool(false), "a shape") }
        #expect(drawn.rotation == degrees && drawn.isFlippedHorizontally == isFlipped)
        #expect(drawn.fill == .hex("FFFFFF") && drawn.stroke?.color == .hex("000000"), "white with a black line unless it says otherwise")
    }

    @Test func textThatRunsUp() throws {
        let style = "layout-flow:vertical;mso-layout-flow-alt:bottom-to-top"
        let elements = try Self.elements("""
        <w:pict><v:rect style="position:absolute;width:30pt;height:200pt">\(Self.box("October 2007", style: style))</v:rect></w:pict>
        """)
        guard case .group(let outer) = elements.first, case .group(let turned) = outer.elements.last else {
            return #expect(Bool(false), "a shape with turned text")
        }
        #expect(turned.rotation == 270 && turned.frame == .pt(x: -85, y: 85, width: 200, height: 30))
        #expect(Self.texts(elements) == ["October 2007"], "on one line")
    }

    @Test func outlines() throws {
        func shape(_ path: String, content: String = "") throws -> [PageElement] {
            try Self.elements("""
            <w:pict><v:shape style="position:absolute;width:100pt;height:50pt" coordsize="200,100" \
            path="\(path)">\(content)</v:shape></w:pict>
            """)
        }
        guard case .shape(let drawn) = try shape("m,l200,,100,100xe").first else { return #expect(Bool(false), "a shape") }
        let commands = try #require(drawn.customGeometry?.paths.first?.commands)
        #expect(commands == [
            .moveTo(x: 0, y: 0), .lineTo(x: 20_000, y: 0), .lineTo(x: 10_000, y: 10_000), .close
        ], "missing numbers are zero")
        #expect(try shape("m0,0ar1,2,3,4,5,6,7,8xe").isEmpty, "arcs are left out")
        #expect(Self.texts(try shape("m@0,0l1,1xe", content: Self.box("Kept"))) == ["Kept"])
    }

    @Test func rulesAreAsWideAsTheText() throws {
        let elements = try Self.elements(
            "<w:pict><v:rect style=\"width:0;height:1.5pt\" o:hr=\"t\" fillcolor=\"gray\" stroked=\"f\"/></w:pict>"
        )
        guard case .shape(let rule) = elements.first else { return #expect(Bool(false), "a rule") }
        #expect(rule.frame.size == .pt(width: 468, height: 1.5) && rule.fill == .hex("808080"))
        #expect(rule.frame.y > .pt(74), "in the middle of a line of text")
    }

    @Test func wordArtFillsItsFrame() throws {
        let elements = try Self.elements("""
        <w:pict><v:shape type="#_x0000_t136" style="position:absolute;width:300pt;height:100pt;rotation:315" fillcolor="silver" \
        stroked="f"><v:fill opacity=".5"/><v:textpath style="font-family:&quot;Arial&quot;" string="DRAFT"/></v:shape></w:pict>
        """)
        guard case .textBox(let box) = elements.first else { return #expect(Bool(false), "a text") }
        #expect(box.text.plainText == "DRAFT" && box.rotation == 315)
        let style = try #require(box.text.paragraphs.first?.runs.first?.style)
        #expect((style.fontSize ?? 0) > 60 && (style.fontSize ?? 0) < 100 && style.color == .hex("E0E0E0"), "half silver on white")
    }

    @Test func deeplyNestedBoxesKeepTheirText() throws {
        var content = "<w:r><w:t>Core</w:t></w:r>"
        for _ in 0..<9 {
            content = """
            <w:r><w:pict><v:rect style="width:300pt;height:300pt"><v:textbox><w:txbxContent><w:p>\(content)</w:p></w:txbxContent>\
            </v:textbox></v:rect></w:pict></w:r>
            """
        }
        let elements = try Self.elements(String(content.dropFirst(5).dropLast(6)))
        #expect(Self.texts(elements) == ["Core"])
        let boxes = Self.flat(elements).filter { if case .shape = $0.element { true } else { false } }
        #expect(boxes.count == WordFlow.maxDrawingNesting, "each level needs stack")
    }

    // MARK: - DrawingML

    @Test func groupsOfDrawingML() throws {
        let shape = """
        <wps:wsp><wps:cNvSpPr/><wps:spPr><a:xfrm><a:off x="1270000" y="0"/><a:ext cx="1270000" cy="1270000"/></a:xfrm>\
        <a:prstGeom prst="ellipse"/><a:solidFill><a:srgbClr val="FF0000"/></a:solidFill></wps:spPr>\
        <wps:txbx><w:txbxContent><w:p><w:r><w:t>In a group</w:t></w:r></w:p></w:txbxContent></wps:txbx>\
        <wps:bodyPr lIns="0" rIns="0"/></wps:wsp>
        """
        let elements = try Self.elements("""
        <w:drawing><wp:inline><wp:extent cx="1270000" cy="635000"/><wp:docPr id="1" name="g"/><a:graphic>\
        <a:graphicData uri="g"><wpg:wgp>\
        <wpg:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="1270000" cy="635000"/><a:chOff x="0" y="0"/>\
        <a:chExt cx="2540000" cy="1270000"/></a:xfrm></wpg:grpSpPr>\(shape)</wpg:wgp></a:graphicData></a:graphic></wp:inline></w:drawing>
        """)
        let drawn = try #require(Self.flat(elements).first)
        guard case .shape(let ellipse) = drawn.element else { return #expect(Bool(false), "an ellipse") }
        #expect(ellipse.fill == .hex("FF0000") && ellipse.frame.size == .pt(width: 50, height: 50) && abs(drawn.x - 122) < 0.01)
        #expect(Self.texts(elements).joined(separator: " ").split(separator: " ") == ["In", "a", "group"])
    }

    /// `WordFlow` and the paragraphs of a document are on the stack many times.
    @Test func keptDrawingsDoNotMakeInlinesLarger() {
        #expect(MemoryLayout<WordPreservedElement>.size < MemoryLayout<WordShape>.size)
        #expect(MemoryLayout<WordFieldRenderContext>.size <= 48)
    }
}
