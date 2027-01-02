import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX

@Suite("SmartArt text")
struct SmartArtTextTests {
    private let slide = "/ppt/slides/slide1.xml", data = "/ppt/diagrams/data1.xml"
    private let dgm = "http://schemas.openxmlformats.org/drawingml/2006/diagram"
    private let dsp = "http://schemas.microsoft.com/office/drawing/2008/diagram"
    private let types = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"

    private func run(_ text: String) -> String { "<a:r><a:t>\(text)</a:t></a:r>" }

    /// `drawings` holds the paragraphs of each drawing of the slide. The data names the first one.
    private func deck(_ paragraph: String, drawings: [String]) throws -> Presentation {
        var package = try OPCPackage(data: Presentation(slides: [Slide()]).data())
        let frame = """
        <p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="4" name="Diagram"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>
        <p:xfrm><a:off x="0" y="0"/><a:ext cx="900" cy="900"/></p:xfrm><a:graphic><a:graphicData uri="\(dgm)">
        <dgm:relIds xmlns:dgm="\(dgm)" r:dm="rId20"/></a:graphicData></a:graphic></p:graphicFrame>
        """
        let xml = String(decoding: try #require(package.partData(slide)), as: UTF8.self)
            .replacingOccurrences(of: "</p:spTree>", with: frame + "</p:spTree>")
        package.setBinaryPart(slide, data: Data(xml.utf8))
        package.setBinaryPart(data, contentType: "application/vnd.openxmlformats-officedocument.drawingml.diagramData+xml", data: Data("""
        <dgm:dataModel xmlns:dgm="\(dgm)" xmlns:a="\(OPCNamespaces.drawingML)"><dgm:ptLst><dgm:pt modelId="1"><dgm:t><a:bodyPr/>
        <a:p>\(paragraph)</a:p></dgm:t></dgm:pt></dgm:ptLst><dgm:extLst><a:ext uri="urn:x">
        <dsp:dataModelExt xmlns:dsp="\(dsp)" relId="rId21"/></a:ext></dgm:extLst></dgm:dataModel>
        """.utf8))
        package.addRelationship(from: slide, type: types + "diagramData", target: "../diagrams/data1.xml", preferredId: "rId20")
        for (index, paragraphs) in drawings.enumerated() {
            let shape = paragraphs.isEmpty ? "" : """
            <dsp:sp modelId="1"><dsp:nvSpPr><dsp:cNvPr id="0" name=""/><dsp:cNvSpPr/></dsp:nvSpPr><dsp:spPr/>
            <dsp:txBody><a:bodyPr/>\(paragraphs)</dsp:txBody></dsp:sp>
            """
            package.setBinaryPart("/ppt/diagrams/drawing\(index + 1).xml", data: Data("""
            <dsp:drawing xmlns:dsp="\(dsp)" xmlns:a="\(OPCNamespaces.drawingML)"><dsp:spTree><dsp:nvGrpSpPr>
            <dsp:cNvPr id="0" name=""/><dsp:cNvGrpSpPr/></dsp:nvGrpSpPr><dsp:grpSpPr/>\(shape)</dsp:spTree></dsp:drawing>
            """.utf8))
            package.addRelationship(
                from: slide, type: "http://schemas.microsoft.com/office/2007/relationships/diagramDrawing",
                target: "../diagrams/drawing\(index + 1).xml", preferredId: "rId\(21 + index)"
            )
        }
        return try Presentation(data: package.serialize())
    }

    /// The parts of the saved file and the text of the deck agree before and after saving.
    private func expect(_ deck: Presentation, shows new: String, not old: String) throws -> OPCPackage {
        let saved = try OPCPackage(data: deck.data())
        for path in saved.partPaths where path.hasPrefix("/ppt/diagrams/") {
            #expect(!(try #require(try saved.xmlPart(path)).root.textContent).contains(old), "\(path)")
        }
        #expect(try #require(try saved.xmlPart(data)).root.textContent.contains(new))
        for deck in [deck, try Presentation(data: saved.serialize())] {
            #expect(deck.plainText().contains(new))
            #expect(!deck.plainText().contains(old))
            #expect(deck.markdown().contains(new))
        }
        return saved
    }

    @Test func textInTheDrawingIsCountedOnce() throws {
        var deck = try deck(run("Old text"), drawings: ["<a:p>\(run("Old text"))</a:p>"])
        #expect(deck.replaceText("Old", with: "New") == 1)
        _ = try expect(deck, shows: "New text", not: "Old")
    }

    @Test(arguments: [true, false])
    func textWithoutADrawingIsFoundAndCounted(hasEmptyDrawing: Bool) throws {
        var deck = try deck(run("Old ") + run("text"), drawings: hasEmptyDrawing ? [""] : [])
        #expect(deck.plainText() == "Old text")
        #expect(deck.replaceText("Old text", with: "New text") == 1)
        #expect(deck.replaceText("Old", with: "New") == 0)
        _ = try expect(deck, shows: "New text", not: "Old")
    }

    /// `Bug571679_Brownbag.pptx`: an empty drawing, and one in the format of a preview version that has the text.
    @Test func everyDrawingOfTheSlideChanges() throws {
        var deck = try deck(run("Old text"), drawings: ["", "<a:p>\(run("Old text"))</a:p>"])
        #expect(deck.replaceText("Old", with: "New") == 1)
        let saved = try expect(deck, shows: "New text", not: "Old")
        #expect(saved.partData("/ppt/diagrams/drawing2.xml").map { String(decoding: $0, as: UTF8.self) }?.contains("New text") == true)
    }

    @Test func aDrawingThatSplitsTheTextIsDrawnAnew() throws {
        var deck = try deck(run("Old text"), drawings: ["<a:p>\(run("Old"))</a:p><a:p>\(run("text"))</a:p>"])
        #expect(deck.replaceText("Old text", with: "New text") == 1)
        let saved = try expect(deck, shows: "New text", not: "Old")
        #expect(try #require(try saved.xmlPart("/ppt/diagrams/drawing1.xml")).root.textContent
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @Test func aCopiedSlideCountsItsTextToo() throws {
        var deck = try deck(run("Old text"), drawings: [""])
        deck.append(deck.slides[0])
        #expect(deck.replaceText("Old", with: "Old New") == 2)
        #expect(deck.plainText() == "Old New text\n\nOld New text")
        #expect(try Presentation(data: deck.data()).plainText() == "Old New text\n\nOld New text")
    }

    @Test func aSlideAloneDoesNotTouchSmartArt() throws {
        var deck = try deck(run("Old text"), drawings: ["<a:p>\(run("Old text"))</a:p>"])
        #expect(deck.slides[0].replaceText("Old", with: "New") == 0)
        #expect(deck.plainText() == "Old text")
    }
}
