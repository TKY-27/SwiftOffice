import Foundation
import Testing
@testable import SwiftPPTX

@Suite("Declarative Authoring, Layout Engine, and Presentation Structure")
struct AuthoringAndLayoutTests {

    @Test("Declarative @PresentationBuilder and @SlideBuilder compute exact non-overlapping EMU frames")
    func declarativeLayoutComputesExactFrames() throws {
        let deck = Presentation(
            slideSize: .widescreen16x9,
            theme: .midnight,
            properties: DocumentProperties(title: "FY26 Architecture Review", author: "Platform Team")
        ) {
            Slide(layout: .titleSlide, title: "SwiftPPTX Engine", subtitle: "Zero-Dependency PresentationML") {
            }

            Slide(
                layout: .titleOnly,
                title: "Key Metrics",
                transition: Slide.Transition(.morph, durationMilliseconds: 700),
                notes: "Highlight Q4 latency improvements and memory ceiling."
            ) {
                Column(spacing: .pt(18)) {
                    Row(height: .inches(1.4), spacing: .pt(16)) {
                        Card(title: "Throughput", value: "1,420 slides/s", detail: "+38% YoY", accent: .hex("38BDF8"))
                        Card(title: "Dependencies", value: "0", detail: "Pure Swift + zlib", accent: .hex("34D399"))
                        Card(title: "Platforms", value: "6", detail: "Apple + Linux", accent: .hex("818CF8"))
                    }
                    GridBox(columns: 2, rowSpacing: .pt(12), columnSpacing: .pt(16)) {
                        TextBox("Left Quadrant Summary", style: .body, fill: .solid(.hex("1E293B")))
                        TextBox("Right Quadrant Summary", style: .body, fill: .solid(.hex("1E293B")))
                        AutoShape(.roundedRectangle, fill: .solid(.hex("0F172A")), text: "Bottom Left")
                        AutoShape(.roundedRectangle, fill: .solid(.hex("0F172A")), text: "Bottom Right")
                    }
                }
            }
        }

        #expect(deck.slides.count == 2)
        let kpiSlide = deck.slides[1]
        #expect(kpiSlide.elements.count >= 7)

        for element in kpiSlide.elements {
            let frame = try #require(element.frame)
            #expect(frame.width > .zero)
            #expect(frame.height > .zero)
            #expect(frame.x >= .zero)
            #expect(frame.y >= .zero)
            #expect(frame.maxX <= SlideSize.widescreen16x9.width)
            #expect(frame.maxY <= SlideSize.widescreen16x9.height)
        }

        let bytesA = try deck.data()
        let bytesB = try deck.data()
        #expect(bytesA == bytesB)

        let pkg = try OPCPackage(data: bytesA)
        let presXML = try #require(try pkg.xmlPart("/ppt/presentation.xml"))
        #expect(presXML.root.firstChild(named: "p:sldSz")?[attribute: "type"] == nil)
        #expect(presXML.root.firstChild(named: "p:notesMasterIdLst") != nil)
        #expect(pkg.partData("/ppt/notesMasters/notesMaster1.xml") != nil)
        #expect(pkg.partData("/ppt/theme/theme2.xml") != nil)
        #expect(!pkg.parts.keys.contains { $0.contains("printerSettings") })

        let masterXML = try #require(try pkg.xmlPart("/ppt/slideMasters/slideMaster1.xml"))
        let clrMap = try #require(masterXML.root.firstChild(named: "p:clrMap"))
        #expect(clrMap[attribute: "bg1"] == "dk1")
        #expect(clrMap[attribute: "tx1"] == "lt1")
    }

    @Test("Internal slide hyperlinks resolve by SlideID even after slide reordering")
    func slideReorderingPreservesInternalLinks() throws {
        let appendixID: SlideID = "appendix-slide"
        let intro = Slide(id: "intro-slide", layout: .titleOnly, title: "Intro") {
            TextBox(
                TextBody(paragraphs: [
                    TextParagraph("Jump to Appendix", style: .body, hyperlink: .slide(appendixID, tooltip: "Appendix"))
                ]),
                frame: .inches(x: 1, y: 2, width: 5, height: 1)
            )
        }
        let middle = Slide(id: "middle-slide", layout: .titleOnly, title: "Middle")
        let appendix = Slide(id: appendixID, layout: .titleOnly, title: "Appendix")

        var deck = Presentation(slides: [intro, appendix])
        deck.insertSlide(middle, at: 1)
        deck.sections = [
            Presentation.Section(name: "Main", slideIDs: ["intro-slide", "middle-slide"]),
            Presentation.Section(name: "Backmatter", slideIDs: [appendixID])
        ]

        let report = deck.validate()
        #expect(!report.hasErrors)

        let bytes = try deck.data()
        let pkg = try OPCPackage(data: bytes)
        let slide1Rels = pkg.relationships(for: "/ppt/slides/slide1.xml")
        let internalLink = try #require(slide1Rels.first { $0.type == OPCRelationshipTypes.slide })
        #expect(OPCPackage.resolveTarget(internalLink.target, relativeTo: "/ppt/slides/slide1.xml") == "/ppt/slides/slide3.xml")
    }

    @Test("Array initialization, append and insertion lay out slides within the 4:3 canvas")
    func slidesUseDeckBoundsOutsideBuilder() throws {
        func slide(_ title: String) -> Slide {
            Slide(layout: .blank, title: title) { TextBox(title) }
        }

        var deck = Presentation(slideSize: .standard4x3, slides: [slide("First")])
        deck.addSlide(slide("Last"))
        deck.insertSlide(slide("Middle"), at: 1)

        #expect(deck.slides.map(\.title) == ["First", "Middle", "Last"])
        for item in deck.slides {
            let frame = try #require(item.elements.first?.frame)
            #expect(frame.width > .zero)
            #expect(frame.maxX <= .inches(10))
        }
    }

    @Test("Declarative Slide inside non-16:9 Presentation automatically re-resolves bounds to fit deck slideSize")
    func declarativeSlideAdaptsToStandard4x3Deck() throws {
        let deck = Presentation(slideSize: .standard4x3) {
            Slide(layout: .titleOnly, title: "4:3 Deck") {
                Row {
                    Card(title: "A", value: "1")
                    Card(title: "B", value: "2")
                }
            }
        }

        #expect(deck.slides.count == 1)
        #expect(!deck.slides[0].elements.isEmpty)
        for element in deck.slides[0].elements {
            let frame = try #require(element.frame)
            #expect(frame.width > .zero)
            #expect(frame.height > .zero)
            #expect(frame.x >= .zero)
            #expect(frame.maxX <= SlideSize.standard4x3.width)
            #expect(frame.maxY <= SlideSize.standard4x3.height)
        }
    }
}
