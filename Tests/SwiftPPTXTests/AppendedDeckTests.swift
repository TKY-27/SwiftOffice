import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX

@Suite("Appended decks")
struct AppendedDeckTests {
    private static let types = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"

    /// A saved deck whose slides leave the places of title and subtitle to the layout.
    private func deck(_ size: OfficeSize, _ titles: [String], theme: Theme = Theme()) throws -> Presentation {
        let slides = titles.map { Slide(layout: .titleSlide, title: $0, subtitle: "Below") }
        var package = try OPCPackage(data: Presentation(slideSize: size, theme: theme, slides: slides).data())
        // Kept shapes on a layout and a group on the master have to move as well.
        let layout = try layoutPath(of: 1, in: package)
        let xml = String(decoding: try #require(package.partData(layout)), as: UTF8.self)
        let line = "<p:cxnSp><p:nvCxnSpPr><p:cNvPr id=\"90\" name=\"Edge\"/><p:cNvCxnSpPr/><p:nvPr/></p:nvCxnSpPr><p:spPr><a:xfrm>"
            + "<a:off x=\"\(size.width.emu - 100)\" y=\"0\"/><a:ext cx=\"100\" cy=\"\(size.height.emu)\"/></a:xfrm>"
            + "<a:prstGeom prst=\"line\"><a:avLst/></a:prstGeom></p:spPr></p:cxnSp>"
        package.setBinaryPart(layout, data: Data(xml.replacingOccurrences(of: "</p:spTree>", with: line + "</p:spTree>").utf8))
        return try Presentation(data: package.serialize())
    }

    private func layoutPath(of slide: Int, in package: OPCPackage) throws -> String {
        let path = "/ppt/slides/slide\(slide).xml"
        let link = try #require(package.relationships(for: path).first { $0.type.hasSuffix("/slideLayout") })
        return OPCPackage.resolveTarget(link.target, relativeTo: path)
    }

    private func layoutEdge(of slide: Int, in package: OPCPackage) throws -> Int64 {
        let tree = try #require(try package.xmlPart(layoutPath(of: slide, in: package))?.root
            .firstChild(localName: "cSld")?.firstChild(localName: "spTree"))
        let transform = try #require(tree.firstChild(localName: "cxnSp")?.firstChild(localName: "spPr")?.firstChild(localName: "xfrm"))
        let x = transform.firstChild(localName: "off")?[attribute: "x"].flatMap(Int64.init) ?? 0
        return x + (transform.firstChild(localName: "ext")?[attribute: "cx"].flatMap(Int64.init) ?? 0)
    }

    private func drawnFrames(_ deck: Presentation, _ index: Int) -> [OfficeFrame] {
        deck.resolvedSlideForRendering(deck.slides[index], slideIndex: index).elements.compactMap(\.frame)
    }

    @Test func placesFromTheLayoutFitTheOtherSlideSize() throws {
        let wide = try deck(.widescreen16x9, ["Wide"], theme: Theme(name: "Other", palette: ThemePalette(accent1: "123456")))
        let narrow = try deck(.standard4x3, ["Narrow"])
        let source = drawnFrames(wide, 0), original = try OPCPackage(data: wide.data())
        #expect(source.count >= 2)
        var merged = narrow
        merged.appendSlides(of: wide)
        merged.appendSlides(of: wide)
        let package = try OPCPackage(data: merged.data())
        let saved = try Presentation(data: package.serialize())
        let scale = 0.75, down = (saved.slideSize.height - wide.slideSize.height * scale) / 2
        #expect(drawnFrames(saved, 0) == drawnFrames(narrow, 0))
        for index in 1...2 {
            for (frame, old) in zip(drawnFrames(saved, index), source) {
                #expect(abs(frame.x.emu - (old.x * scale).emu) <= 2 && abs(frame.width.emu - (old.width * scale).emu) <= 2)
                #expect(abs(frame.y.emu - (old.y * scale + down).emu) <= 2 && abs(frame.height.emu - (old.height * scale).emu) <= 2)
            }
            #expect(abs(try layoutEdge(of: index + 1, in: package) - saved.slideSize.width.emu) <= 2)
            // The slide itself still leaves its places to the layout.
            #expect(package.partData("/ppt/slides/slide\(index + 1).xml") == original.partData("/ppt/slides/slide1.xml"))
        }
    }

    /// Both decks have the same master, although their slides have other sizes.
    @Test func aLayoutThatTheDeckAlreadyHasStaysAsItIs() throws {
        let wide = try deck(.widescreen16x9, ["Wide"])
        var package = try OPCPackage(data: wide.data())
        var root = try #require(try package.xmlPart("/ppt/presentation.xml"))
        root.root.mapElements { size in
            guard size.localName == "sldSz" else { return }
            size[attribute: "cx"] = String(OfficeSize.standard4x3.width.emu)
            size[attribute: "cy"] = String(OfficeSize.standard4x3.height.emu)
        }
        try package.setXMLPart("/ppt/presentation.xml", contentType: nil, document: root)
        var narrow = try Presentation(data: package.serialize())
        #expect(narrow.slideSize != wide.slideSize)
        narrow.appendSlides(of: wide)
        let saved = try OPCPackage(data: narrow.data())
        let layout = try layoutPath(of: 1, in: saved)
        #expect(try layoutPath(of: 2, in: saved) == layout)
        #expect(saved.partData(layout) == package.partData(layout))
    }

    private func sectioned(_ names: [String]) throws -> Presentation {
        var deck = try deck(.widescreen16x9, names.isEmpty ? ["Bare 1", "Bare 2"] : names + ["Last"])
        deck.sections = names.enumerated().map { index, name in
            Presentation.Section(name: name, slideIDs: index == names.count - 1 ? deck.slides[index...].map(\.id) : [deck.slides[index].id])
        }
        return try Presentation(data: deck.data())
    }

    @Test(arguments: [
        (["A"], ["B", "C"], [("A", ["A", "Last"]), ("B", ["B"]), ("C", ["C", "Last"])]),
        ([], ["B", "C"], [("Default Section", ["Bare 1", "Bare 2"]), ("B", ["B"]), ("C", ["C", "Last"])]),
        (["A", "B"], [], [("A", ["A"]), ("B", ["B", "Last", "Bare 1", "Bare 2"])]),
        ([], [], [])
    ] as [([String], [String], [(String, [String])])])
    func sectionsComeAlong(first: [String], second: [String], expected: [(name: String, titles: [String])]) throws {
        var deck = try sectioned(first)
        deck.appendSlides(of: try sectioned(second))
        let saved = try Presentation(data: deck.data())
        #expect(saved.sections.map(\.name) == expected.map(\.name))
        let titles = saved.sections.map { section in
            section.slideIDs.map { id in saved.slides.first { $0.id == id }?.title ?? "" }
        }
        #expect(titles == expected.map(\.titles))
    }

    @Test func slidesOutsideTheSectionsStayBehindTheirNeighbours() throws {
        var other = try sectioned(["B", "C"])
        other.sections[1].slideIDs.removeLast()
        var deck = Presentation()
        deck.appendSlides(of: other)
        #expect(deck.sections.map(\.slideIDs.count) == [1, 2])
        #expect(deck.sections.flatMap(\.slideIDs) == deck.slides.map(\.id))
    }

    /// Tags and custom XML of a slide belong to it. What belongs to the whole document stays out.
    @Test(arguments: [false, true])
    func partsOfASlideComeAlong(isEdited: Bool) throws {
        func noted(_ note: String) throws -> Presentation {
            var package = try OPCPackage(data: deck(.widescreen16x9, [note]).data())
            for (owner, tags, item) in [("/ppt/slides/slide1.xml", "tag1", "item1"), ("/ppt/presentation.xml", "tag2", "item2")] {
                package.setBinaryPart("/ppt/tags/\(tags).xml", contentType: "application/vnd.openxmlformats-officedocument"
                    + ".presentationml.tags+xml", data: Data("<p:tagLst xmlns:p=\"urn:p\" n=\"\(note) \(tags)\"/>".utf8))
                package.setBinaryPart("/customXml/\(item).xml", data: Data("<x>\(note) \(item)</x>".utf8))
                package.setBinaryPart("/customXml/\(item)Props.xml", contentType: "application/vnd.openxmlformats-officedocument"
                    + ".customXmlProperties+xml", data: Data("<y>\(note) \(item)</y>".utf8))
                package.addRelationship(from: owner, type: Self.types + "tags", target: "/ppt/tags/\(tags).xml", preferredId: "rId71")
                package.addRelationship(from: owner, type: Self.types + "customXml", target: "/customXml/\(item).xml", preferredId: "rId72")
                package.addRelationship(from: "/customXml/\(item).xml", type: Self.types + "customXmlProps", target: "\(item)Props.xml")
            }
            let slide = String(decoding: try #require(package.partData("/ppt/slides/slide1.xml")), as: UTF8.self)
            let data = "<p:custDataLst><p:custData r:id=\"rId72\"/><p:tags r:id=\"rId71\"/></p:custDataLst></p:cSld>"
            package.setBinaryPart("/ppt/slides/slide1.xml", data: Data(slide.replacingOccurrences(of: "</p:cSld>", with: data).utf8))
            return try Presentation(data: package.serialize())
        }
        var merged = try noted("one"), other = try noted("two")
        if isEdited { other.slides[0].title = "New" }
        merged.appendSlides(of: other)
        let saved = try OPCPackage(data: merged.data())
        for (number, note) in [(1, "one"), (2, "two")] {
            let slide = "/ppt/slides/slide\(number).xml"
            func part(_ kind: String, of owner: String) throws -> (path: String, text: String) {
                let link = try #require(saved.relationships(for: owner).first { $0.type.hasSuffix("/" + kind) })
                let path = OPCPackage.resolveTarget(link.target, relativeTo: owner)
                return (path, String(decoding: try #require(saved.partData(path)), as: UTF8.self))
            }
            #expect(try part("tags", of: slide).text.contains("\(note) tag1"))
            let item = try part("customXml", of: slide)
            #expect(item.text == "<x>\(note) item1</x>")
            #expect(try part("customXmlProps", of: item.path).text == "<y>\(note) item1</y>")
            #expect(try saved.xmlPart(slide)?.root.firstChild(localName: "cSld")?.firstChild(localName: "custDataLst") != nil)
        }
        let all = saved.partPaths.compactMap { saved.partData($0).map { String(decoding: $0, as: UTF8.self) } }
        #expect(all.contains { $0.contains("one item2") } && !all.contains { $0.contains("two item2") || $0.contains("two tag2") })
    }

    @Test func linksToARemovedSlideAreNamedAndLeftOutWhenSaving() throws {
        var deck = Presentation(slides: [Slide(title: "One"), Slide(title: "Two")])
        let target = deck.slides[1].id
        let run = TextRun("Go", hyperlink: .slide(target))
        deck.slides[0].elements.append(.textBox(TextBox(
            TextBody(paragraphs: [TextParagraph(runs: [run])]), frame: .inches(x: 1, y: 5, width: 3, height: 1)
        )))
        deck.removeSlide(withID: target)
        #expect(deck.validate().issues.contains { $0.code == "PPTX_LINK_UNRESOLVED_SLIDE" })
        let saved = try OPCPackage(data: deck.data())
        #expect(!String(decoding: try #require(saved.partData("/ppt/slides/slide1.xml")), as: UTF8.self).contains("hlinkClick"))
    }
}
