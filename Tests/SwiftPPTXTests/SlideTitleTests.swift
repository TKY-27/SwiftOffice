import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX

/// The title is a property of the slide and, when it has a look of its own, also an element.
@Suite("Slide title and subtitle")
struct SlideTitleTests {
    private let path = "/ppt/slides/slide1.xml"
    private let styled = """
    <p:sp><p:nvSpPr><p:cNvPr id="7" name="Title 6"/><p:cNvSpPr/><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr>
    <p:spPr><a:xfrm><a:off x="100" y="200"/><a:ext cx="5000000" cy="900000"/></a:xfrm><a:effectLst/></p:spPr>
    <p:txBody><a:bodyPr><a:normAutofit fontScale="90000"/></a:bodyPr><a:lstStyle/><a:p><a:pPr marL="9" algn="r"/>
    <a:r><a:rPr sz="4400" b="1"/><a:t>Old</a:t></a:r><a:r><a:rPr i="1"/><a:t> name</a:t></a:r></a:p></p:txBody></p:sp>
    """

    private func deck(_ shapes: String, layout: SlideLayoutKind = .titleAndContent) throws -> Presentation {
        var package = try OPCPackage(data: Presentation(slides: [Slide(layout: layout)]).data())
        let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
            .replacingOccurrences(of: "</p:spTree>", with: shapes + "</p:spTree>")
        package.setBinaryPart(path, data: Data(xml.utf8))
        return try Presentation(data: package.serialize())
    }

    private func drawnText(_ elements: [PageElement]) -> String {
        elements.map { element in
            switch element {
            case .textBox(let box): box.text.plainText
            case .shape(let shape): shape.text?.plainText ?? ""
            case .preserved(let preserved): drawnText(preserved.fallbackElements)
            default: ""
            }
        }.joined(separator: "\n")
    }

    /// Reading back, searching, drawing and saving agree on the text, and it is there once.
    private func check(_ deck: Presentation, _ get: (Slide) -> String?, is text: String, not old: String) throws {
        let reopened = try Presentation(data: deck.data())
        for deck in [deck, reopened] {
            #expect(get(deck.slides[0]) == text)
            #expect(deck.plainText().components(separatedBy: text).count == 2)
            #expect(!deck.plainText().contains(old))
            #expect(deck.markdown().components(separatedBy: text).count == 2)
            let drawn = drawnText(deck.resolvedSlideForRendering(deck.slides[0]).elements)
            #expect(drawn.components(separatedBy: text).count == 2)
            #expect(!drawn.contains(old))
        }
    }

    @Test func settingAStyledTitleReplacesItsTextAndKeepsItsLook() throws {
        var deck = try deck(styled)
        #expect(deck.slides[0].title == "Old name")
        #expect(deck.slides[0].elements.count == 1)
        deck.slides[0].title = "Qzx77"
        try check(deck, \.title, is: "Qzx77", not: "Old")
        let xml = String(decoding: try #require(OPCPackage(data: deck.data()).partData(path)), as: UTF8.self)
        for kept in [
            "<a:rPr sz=\"4400\" b=\"1\"/><a:t>Qzx77</a:t>", "marL=\"9\"", "algn=\"r\"", "fontScale=\"90000\"",
            "x=\"100\"", "<a:effectLst/>", "id=\"7\""
        ] {
            #expect(xml.contains(kept), "\(kept) is gone")
        }
    }

    @Test func editingTheTitleElementChangesTheTitle() throws {
        var deck = try deck(styled)
        guard case .textBox(var box) = deck.slides[0].elements[0] else { Issue.record("Expected a text box"); return }
        box.text = "Qzx77"
        deck.slides[0].elements[0] = .textBox(box)
        try check(deck, \.title, is: "Qzx77", not: "Old")
    }

    @Test func clearingAStyledTitleLeavesNoText() throws {
        var deck = try deck(styled)
        deck.slides[0].title = nil
        #expect(deck.slides[0].title == nil)
        #expect(deck.plainText().isEmpty)
        let reopened = try Presentation(data: deck.data())
        #expect(reopened.slides[0].title ?? "" == "")
        #expect(reopened.plainText().isEmpty)
    }

    @Test(arguments: [SlideLayoutKind.titleSlide, .titleAndContent, .twoContent, .blank])
    func settingAStyledSubtitleReplacesTheSecondPlaceholder(layout: SlideLayoutKind) throws {
        let type = layout == .titleSlide ? "type=\"subTitle\" idx=\"1\"" : "idx=\"1\""
        var deck = try deck(styled.replacingOccurrences(of: "type=\"title\"", with: type), layout: layout)
        #expect(deck.slides[0].subtitle == "Old name")
        #expect(deck.plainText() == "Old name")
        deck.slides[0].subtitle = "Qzx77"
        try check(deck, \.subtitle, is: "Qzx77", not: "Old")
    }

    @Test(arguments: [SlideLayoutKind.titleAndContent, .titleOnly, .blank])
    func aSlideWithoutATitleGetsOne(layout: SlideLayoutKind) throws {
        let picture = "<p:sp><p:nvSpPr><p:cNvPr id=\"3\" name=\"Box\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr/></p:sp>"
        var deck = try deck(picture, layout: layout)
        #expect(deck.slides[0].title == nil)
        deck.slides[0].title = "Qzx77"
        try check(deck, \.title, is: "Qzx77", not: "Old")
    }

    /// PowerPoint wraps a title with a formula in alternate content.
    @Test func settingATitleWithAFormulaReplacesEveryVersion() throws {
        let formula = styled.replacingOccurrences(of: "<a:r><a:rPr i=\"1\"/>", with: "<a14:m><m:oMath/></a14:m><a:r><a:rPr i=\"1\"/>")
        let xml = """
        <mc:AlternateContent xmlns:mc="\(OPCNamespaces.markupCompatibility)">
        <mc:Choice xmlns:a14="http://schemas.microsoft.com/office/drawing/2010/main" Requires="a14"
          xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math">\(formula)</mc:Choice>
        <mc:Fallback>\(styled)</mc:Fallback></mc:AlternateContent>
        """
        var deck = try deck(xml)
        #expect(deck.slides[0].title == "Old name")
        deck.slides[0].title = "Qzx77"
        try check(deck, \.title, is: "Qzx77", not: "Old")
    }

    /// Only one of two title placeholders can stand for the property. Neither may get lost.
    @Test func aSecondTitlePlaceholderKeepsItsText() throws {
        let plain = "<p:sp><p:nvSpPr><p:cNvPr id=\"3\" name=\"T\"/><p:cNvSpPr/><p:nvPr><p:ph type=\"title\"/></p:nvPr></p:nvSpPr>"
            + "<p:spPr/><p:txBody><a:bodyPr/><a:p><a:r><a:t>First</a:t></a:r></a:p></p:txBody></p:sp>"
        var deck = try deck(plain + styled)
        #expect(deck.slides[0].title == "First")
        deck.slides[0].title = "Qzx77"
        #expect(try Presentation(data: deck.data()).plainText() == "Qzx77\nOld name")
    }

    @Test func aNewSlideShowsTheTitleItIsGiven() throws {
        let box = PageElement.textBox(TextBox("Old", frame: .inches(x: 1, y: 1, width: 5, height: 1), placeholder: .init(kind: .title)))
        try check(Presentation(slides: [Slide(title: "Qzx77", elements: [box])]), \.title, is: "Qzx77", not: "Old")
        var slide = Slide(title: "Old")
        slide.elements.append(box)
        slide.title = "Qzx77"
        try check(Presentation(slides: [slide]), \.title, is: "Qzx77", not: "Old")
        let copy = try JSONDecoder().decode(Slide.self, from: JSONEncoder().encode(slide))
        #expect(copy == slide)
    }

    @Test func aPageNumberInTheTitleStaysAField() throws {
        let field = "<a:fld id=\"{B6F15528-21DE-4FAA-801E-634DDDAF4B2B}\" type=\"slidenum\"><a:rPr/><a:t>1</a:t></a:fld>"
        var deck = try deck(styled.replacingOccurrences(of: "<a:r><a:rPr sz", with: field + "<a:r><a:rPr sz"))
        #expect(deck.slides[0].title == "1Old name")
        deck.slides[0].title = "1Qzx77"
        let xml = String(decoding: try #require(OPCPackage(data: deck.data()).partData(path)), as: UTF8.self)
        #expect(xml.contains("type=\"slidenum\""))
        #expect(try Presentation(data: deck.data()).slides[0].title == "1Qzx77")
    }

    @Test("XML has no vertical tab or form feed, so they become line breaks", arguments: ["\u{B}", "\u{C}"])
    func lineBreakCharacters(_ character: String) throws {
        let text = "A" + character + "B"
        #expect(try Presentation(data: Presentation(slides: [Slide(title: text)]).data()).slides[0].title == "A\nB")
        var deck = try deck(styled)
        deck.slides[0].title = text
        #expect(try Presentation(data: deck.data()).slides[0].title == "A\nB")
    }
}
