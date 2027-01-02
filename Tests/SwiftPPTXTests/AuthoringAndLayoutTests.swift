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
            #expect(frame.maxX <= OfficeSize.widescreen16x9.width)
            #expect(frame.maxY <= OfficeSize.widescreen16x9.height)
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
        deck.insert(middle, at: 1)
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
        deck.append(slide("Last"))
        deck.insert(slide("Middle"), at: 1)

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
            #expect(frame.maxX <= OfficeSize.standard4x3.width)
            #expect(frame.maxY <= OfficeSize.standard4x3.height)
        }
    }

    // MARK: - Several items at the top level

    /// The slide of docs/SwiftOffice.md.
    @Test func itemsOfASlideStandBelowEachOther() throws {
        let slide = Slide(title: "Results", notes: "Mention the new opening hours.") {
            Row(height: .pt(110), spacing: .pt(16)) {
                Card(title: "Visits", value: "18,240", detail: "+12%")
                Card(title: "Loans", value: "6,915")
            }
            TextBox(.bullets(["Open on Sundays since April", "New study pods on the second floor"]))
            SlideTableElement(
                SlideTable(headers: ["Room", "Seats"], rows: [["Reading room", "120"], ["Media lab", "18"]]), altText: "Seats by room"
            )
        }
        for size in [OfficeSize.widescreen16x9, .standard4x3] {
            var deck = Presentation(slideSize: size, slides: [])
            deck.append(slide)
            let frames = deck.slides[0].elements.compactMap(\.frame)
            try #require(frames.count == 8)
            let area = SlideLayoutKind.titleOnly.defaultContentFrame(for: size)
            #expect(frames[0].y == area.y && frames[0].height == .pt(110) && frames[0].maxX < frames[3].x, "the two cards")
            #expect(frames[..<6].allSatisfy { $0.maxY < frames[6].y } && frames[6].maxY < frames[7].y && frames[7].maxY <= area.maxY)
        }
    }

    @Test func oneItemKeepsTheWholeArea() {
        let area = SlideLayoutKind.titleOnly.defaultContentFrame(for: .widescreen16x9)
        let own = OfficeFrame.pt(x: 0, y: 0, width: 960, height: 40)
        let slide = Slide {
            AutoShape(.rectangle, frame: own)
            TextBox("Text")
            Connector(from: .pt(x: 10, y: 10), to: .pt(x: 90, y: 10))
            Column(frame: own) { TextBox("In a column of its own") }
        }
        let frames = slide.elements.compactMap(\.frame)
        #expect(frames.count == 4 && frames[0] == own && frames[1] == area && frames[2].x == .pt(10) && frames[3].y == .zero)
        #expect(Slide {}.elements.isEmpty)
    }

    @Test func severalItemsInAnInsetOrSizedStandBelowEachOther() {
        func frames(@SlideBuilder _ content: () -> [any SlideContent]) -> [OfficeFrame] {
            Slide(content: content).elements.compactMap(\.frame)
        }
        let inset = frames { Inset(.all(.pt(10))) { AutoShape(.rectangle); AutoShape(.ellipse) } }
        let sized = frames { Sized(height: .pt(200)) { AutoShape(.rectangle); AutoShape(.ellipse) } }
        for pair in [inset, sized] {
            #expect(pair.count == 2 && pair[0].maxY <= pair[1].y)
        }
        // An inset is as high as its content, so the text below it moves up.
        let text = frames {
            Inset(.all(.pt(10))) { TextBox("One"); TextBox("Two") }
            AutoShape(.rectangle)
        }
        #expect(text.count == 3 && text[2].y - text[1].maxY < .pt(40) && text[0].height == text[1].height)
    }

    @Test func rowsOfATableFillTheFrameThatALayoutGives() throws {
        let table = SlideTable(headers: ["A", "B"], rows: [["1", "2"], ["3", "4"], ["5", "6"]])
        let slide = Slide {
            Row { TextBox("Beside"); table }
            Row { TextBox("Beside"); SlideTableElement(table) }
        }
        let elements = slide.elements.compactMap { if case .table(let element) = $0 { element } else { nil } }
        #expect(elements.count == 2)
        for element in elements {
            #expect(element.frame.height > table.totalHeight)
            #expect(element.table.totalHeight == element.frame.height)
            #expect(Set(element.table.rows.map { $0.height.emu / 10 }).count == 1)
        }
    }

    @Test func aTableAloneKeepsItsHeightAndOneWithAFrameFillsIt() throws {
        let table = SlideTable(headers: ["A", "B"], rows: [["1", "2"], ["3", "4"]])
        for slide in [Slide { table }, Slide { SlideTableElement(table) }] {
            guard case .table(let alone)? = slide.elements.first else {
                Issue.record("No table")
                return
            }
            #expect(alone.frame.height == table.totalHeight && alone.table.totalHeight == table.totalHeight)
        }
        let frame = OfficeFrame.pt(x: 40, y: 150, width: 300, height: 270)
        let placed = SlideTableElement(table, frame: frame)
        for element in [placed, try reopened(placed)] {
            #expect(element.frame == frame && element.table.totalHeight == .pt(270) && element.table.totalWidth == .pt(300))
        }
    }

    /// Rows of a file keep their height, even if its frame says something else.
    @Test func rowsOfAnOpenedTableStayAsTheyAre() throws {
        var element = SlideTableElement(SlideTable(headers: ["A"], rows: [["1"]]), frame: .pt(x: 0, y: 0, width: 200, height: 100))
        element.table.rows[0].height = .pt(20)
        #expect(try reopened(element).table.rows.map(\.height) == [.pt(20), .pt(50)])
    }

    private func reopened(_ element: SlideTableElement) throws -> SlideTableElement {
        let deck = Presentation(slides: [Slide(layout: .blank, elements: [.table(element)])])
        guard case .table(let result)? = try Presentation(data: deck.data()).slides[0].elements.first else {
            throw OfficeError.invalidArgument("No table")
        }
        return result
    }

    @Test func itemsWithAFrameTakeNoRoomAndStayInOrder() {
        let area = SlideLayoutKind.titleOnly.defaultContentFrame(for: .widescreen16x9)
        let own = OfficeFrame.pt(x: 700, y: 100, width: 60, height: 60)
        let slide = Slide {
            AutoShape(.rectangle, frame: own)
            OfficeChart(.line, categories: ["A"], series: [])
            PageElement.shape(AutoShape(.ellipse, frame: own))
            AutoShape(.ellipse, frame: .pt(x: 0, y: 0, width: 0, height: 50))
            OverlayStack {
                AutoShape(.rectangle)
                AutoShape(.star5)
            }
        }
        let frames = slide.elements.compactMap(\.frame)
        #expect(frames.count == 6 && frames[0] == own && frames[2] == own)
        #expect(frames[1].y == area.y && frames[1].maxY < frames[3].y && frames[3].height == .pt(50) && frames[3].maxY < frames[4].y)
        #expect(frames[4] == frames[5] && frames[5].maxY == area.maxY, "an overlay covers itself")
        #expect(abs((frames[1].height - frames[4].height).points) < 0.01, "what has no height shares the rest")
    }
}
