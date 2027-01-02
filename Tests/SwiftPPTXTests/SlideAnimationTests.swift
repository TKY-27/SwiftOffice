import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
@testable import SwiftPPTX
import Testing

@Suite("Animations of slides")
struct SlideAnimationTests {
    private static func effect(
        _ shape: Int, _ attributes: String, node: String, delay: String = "0", behaviors: String? = nil, text: String = ""
    ) -> String {
        let target = "<p:tgtEl><p:spTgt spid=\"\(shape)\">\(text)</p:spTgt></p:tgtEl>"
        let appear = "<p:set><p:cBhvr><p:cTn id=\"6\" dur=\"1\" fill=\"hold\"/>\(target)</p:cBhvr></p:set>"
        let other = (behaviors ?? "").replacingOccurrences(of: "TARGET", with: target)
        return "<p:par><p:cTn id=\"5\" \(attributes) nodeType=\"\(node)\"><p:stCondLst><p:cond delay=\"\(delay)\"/></p:stCondLst>"
            + "<p:childTnLst>\(appear)\(other)</p:childTnLst></p:cTn></p:par>"
    }

    private static func click(_ effects: String) -> String {
        "<p:par><p:cTn id=\"3\" fill=\"hold\"><p:stCondLst><p:cond delay=\"indefinite\"/></p:stCondLst>"
            + "<p:childTnLst><p:par><p:cTn id=\"4\" "
            + "fill=\"hold\"><p:childTnLst>\(effects)</p:childTnLst></p:cTn></p:par></p:childTnLst></p:cTn></p:par>"
    }

    private static let fade = "<p:animEffect transition=\"in\" filter=\"fade\"><p:cBhvr><p:cTn id=\"7\" dur=\"500\"><p:stCondLst>"
        + "<p:cond delay=\"250\"/></p:stCondLst></p:cTn>TARGET</p:cBhvr></p:animEffect>"
    private static let move = "<p:animMotion origin=\"layout\" path=\"M 0 0 L 0.25 0\">"
        + "<p:cBhvr><p:cTn id=\"8\" dur=\"2000\"/>TARGET</p:cBhvr>"
        + "</p:animMotion>"

    private static let timing = """
    <p:timing><p:tnLst><p:par><p:cTn id="1" dur="indefinite" nodeType="tmRoot"><p:childTnLst><p:seq concurrent="1" nextAc="seek">\
    <p:cTn id="2" dur="indefinite" nodeType="mainSeq"><p:childTnLst>\
    \(click(effect(10, "presetID=\"10\" presetClass=\"entr\" presetSubtype=\"0\"", node: "clickEffect", behaviors: fade)
        + effect(11, "presetID=\"1\" presetClass=\"entr\" presetSubtype=\"0\"", node: "withEffect", delay: "300",
                 text: "<p:txEl><p:pRg st=\"1\" end=\"2\"/></p:txEl>")))\
    \(click(effect(10, "presetID=\"42\" presetClass=\"path\" presetSubtype=\"0\"", node: "clickEffect", behaviors: move)
        + effect(11, "presetID=\"10\" presetClass=\"exit\" presetSubtype=\"0\"", node: "afterEffect", behaviors: fade)))\
    </p:childTnLst></p:cTn></p:seq>\
    <p:seq><p:cTn id="20" nodeType="interactiveSeq"><p:stCondLst><p:cond evt="onClick" delay="0"><p:tgtEl><p:spTgt spid="11"/></p:tgtEl>\
    </p:cond></p:stCondLst><p:childTnLst>\
    \(click(effect(10, "presetID=\"6\" presetClass=\"emph\" presetSubtype=\"0\"", node: "clickEffect")))\
    </p:childTnLst></p:cTn></p:seq></p:childTnLst></p:cTn></p:par></p:tnLst></p:timing>
    """

    /// Two boxes with the numbers 10 and 11, and animations for both.
    private static func deck(shapes: [UInt32] = [10, 11]) throws -> Presentation {
        let boxes = shapes.map { id in
            var box = TextBox("Box \(id)", frame: .pt(x: Double(id) * 10, y: 10, width: 50, height: 20), name: "Box \(id)")
            box.shapeID = id
            return PageElement.textBox(box)
        }
        var package = try OPCPackage(data: Presentation(slides: [Slide(elements: boxes)]).data())
        let path = "/ppt/slides/slide1.xml"
        let text = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        package.setBinaryPart(path, contentType: OPCContentTypes.slide, data: Data(
            text.replacingOccurrences(of: "</p:sld>", with: timing + "</p:sld>").utf8
        ))
        return try Presentation(data: package.serialize())
    }

    @Test func theAnimationPaneIsRead() throws {
        let slide = try Self.deck().slides[0], animations = slide.animations
        try #require(animations.count == 5)
        #expect(animations.map(\.trigger) == [.onClick, .withPrevious, .onClick, .afterPrevious, .onClick])
        #expect(animations.map(\.click) == [1, 1, 2, 2, 1] && animations.map(\.shapeID) == [10, 11, 10, 11, 10])
        #expect(animations.map(\.effect.category) == [.entrance, .entrance, .motionPath, .exit, .emphasis])
        #expect(animations.map(\.effect.presetID) == [10, 1, 42, 10, 6])
        #expect(animations.map(\.durationMilliseconds) == [750, 0, 2_000, 750, 0], "until the last part has ended; Appear takes no time")
        #expect(animations.map(\.delayMilliseconds) == [0, 300, 0, 0, 0]
            && animations[1].paragraphs == 1...2 && animations[0].paragraphs == nil)
        #expect(animations[2].effect.motionPath == "M 0 0 L 0.25 0")
        #expect(animations.map(\.triggerShapeID) == [nil, nil, nil, nil, 11], "the last one starts with a click on a shape")
        #expect(slide.element(withShapeID: 11)?.name == "Box 11" && slide.element(withShapeID: 99) == nil)
        #expect(Slide(title: "New").animations.isEmpty)
    }

    private static func savedTiming(_ deck: Presentation, slide: Int = 1) throws -> SwiftOfficeCore.XMLElement? {
        try OPCPackage(data: deck.data()).xmlPart("/ppt/slides/slide\(slide).xml")?.root.firstChild(localName: "timing")
    }

    /// The names of the shapes that the animations of a saved slide are for.
    private static func targets(_ deck: Presentation, slide: Int = 0) throws -> [String?] {
        let saved = try Presentation(data: deck.data()).slides[slide]
        return saved.animations.map { saved.element(withShapeID: $0.shapeID ?? -1)?.name }
    }

    @Test func animationsStayWithTheirShapes() throws {
        let original = try Self.deck(), timing = try Self.savedTiming(original), names = ["Box 10", "Box 11", "Box 10", "Box 11", "Box 10"]
        #expect(timing != nil)

        // A copy in front of the original must not take its number.
        var copied = original
        guard case .textBox(var copy) = copied.slides[0].elements[0] else { Issue.record("no text box"); return }
        copy.name = "Copy"
        copy.frame.origin.x = .pt(300)
        copied.slides[0].elements.insert(.textBox(copy), at: 0)
        #expect(try Self.targets(copied) == names && Self.savedTiming(copied) == timing, "the XML does not change")

        // Nor a copy in a group.
        var grouped = original
        grouped.slides[0].elements.insert(.group(ShapeGroup(frame: copy.frame, elements: [.textBox(copy)], name: "Group")), at: 0)
        #expect(try Self.targets(grouped) == names)

        // Nor a shape of another slide that has the same number.
        var mixed = original
        var other = Connector(from: OfficePoint(x: .pt(1), y: .pt(1)), to: OfficePoint(x: .pt(9), y: .pt(9)), name: "Line")
        other.shapeID = 10
        mixed.slides[0].elements.insert(.connector(other), at: 0)
        #expect(try Self.targets(mixed) == names)

        // An edited shape is still the same one.
        guard case .textBox(var edited) = mixed.slides[0].elements[1] else { Issue.record("no text box"); return }
        edited.text = TextBody("New text")
        mixed.slides[0].elements[1] = .textBox(edited)
        #expect(try Self.targets(mixed) == names)
    }

    /// The animations of a shape that is gone must not go to another one.
    @Test func aNewShapeDoesNotGetTheAnimationsOfADeletedOne() throws {
        var deck = try Self.deck()
        deck.slides[0].elements.remove(at: 0)
        for index in 0..<12 {
            deck.slides[0].elements.append(.textBox(TextBox("New", frame: .pt(x: 0, y: 0, width: 9, height: 9), name: "New \(index)")))
        }
        let names = [nil, "Box 11", nil, "Box 11", nil]
        #expect(try Self.targets(deck) == names)
        let reread = try Presentation(data: deck.data())
        #expect(Set(reread.slides[0].elements.map(\.shapeID)).count == 13 && reread.slides[0].element(withShapeID: 10) == nil)
        #expect(try Self.targets(reread) == names, "after another round too")

        // A shape from elsewhere that happens to have the number.
        var line = Connector(from: OfficePoint(x: .pt(1), y: .pt(1)), to: OfficePoint(x: .pt(9), y: .pt(9)), name: "Line")
        line.shapeID = 10
        deck.slides[0].elements.append(.connector(line))
        #expect(try Self.targets(deck) == names)
    }

    /// A shape of the same kind, number and name, and even one that is equal, comes from another slide or file.
    @Test func aShapeOfAnotherSlideNeverGetsTheAnimations() throws {
        let names = [nil, "Box 11", nil, "Box 11", nil]
        var other = try Self.deck()
        other.slides[0].elements.append(other.slides[0].elements[0])
        var deck = try Self.deck()
        deck.append(Slide(elements: [deck.slides[0].elements[0]]))
        deck = try Presentation(data: deck.data())
        guard case .textBox(var edited) = deck.slides[1].elements[0] else { Issue.record("no text box"); return }
        edited.text = TextBody("Foreign")
        edited.shapeID = 10
        let box = PageElement.textBox(edited)
        let group = PageElement.group(ShapeGroup(frame: edited.frame, elements: [box], name: "Group"))
        for foreign in [other.slides[0].elements[0], box, group] {
            var mixed = deck
            mixed.slides[0].elements.remove(at: 0)
            mixed.slides[0].elements.append(foreign)
            #expect(mixed.validate().issues.contains { $0.code == "PPTX_ANIMATION_TARGET" })
            #expect(try Self.targets(mixed) == names)
            let reread = try Presentation(data: mixed.data())
            #expect(reread.slides[0].elements.count == 2 && reread.slides[0].element(withShapeID: 10) == nil)
            #expect(try Self.targets(reread) == names, "after another round too")
        }

        // The shape itself can go and come back.
        var back = deck
        let own = back.slides[0].elements.remove(at: 0)
        back.slides[0].elements.append(own)
        #expect(try Self.targets(back) == ["Box 10", "Box 11", "Box 10", "Box 11", "Box 10"])
    }

    @Test func aCopiedSlideKeepsItsAnimations() throws {
        var deck = try Self.deck()
        deck.append(deck.slides[0])
        #expect(try Self.targets(deck, slide: 1) == Self.targets(deck, slide: 0))
        #expect(try Self.savedTiming(deck, slide: 2) == Self.savedTiming(deck))
    }

    @Test func aMissingShapeIsReported() throws {
        var deck = try Self.deck()
        #expect(deck.validate().issues.contains { $0.code == "PPTX_ANIMATION_TARGET" } == false)
        deck.slides[0].elements.remove(at: 1)
        let issues = deck.validate().issues.filter { $0.code == "PPTX_ANIMATION_TARGET" }
        #expect(issues.count == 1 && issues[0].message.contains("11") && issues[0].severity == .warning)
    }
}
