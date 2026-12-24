import struct SwiftOfficeCore.XMLElement
import Foundation
import Testing
@testable import SwiftPPTX

@Suite("Lossless Round-Trip Editing, Split-Run Templates, and Markdown Extraction")
struct RoundTripAndTemplateTests {

    private func fixtureURL(_ name: String) throws -> URL {
        guard let url = Bundle.module.url(forResource: name, withExtension: "pptx", subdirectory: "Fixtures") else {
            throw OfficeError.fileAccess("Missing test fixture \(name).pptx")
        }
        return url
    }

    @Test("Cross-run placeholder replacement merges split PowerPoint runs while preserving surrounding styles")
    func crossRunTemplateReplacement() throws {
        let boldBlue = TextStyle(fontSize: 24, isBold: true, color: .hex("2563EB"))
        let normal = TextStyle(fontSize: 24, color: .black)

        let splitParagraph = TextParagraph(runs: [
            TextRun("Welcome, ", style: normal),
            TextRun("{{", style: boldBlue),
            TextRun("CUSTOMER_", style: TextStyle(fontSize: 24, isBold: true, color: .hex("FF0000"))),
            TextRun("NAME", style: boldBlue),
            TextRun("}}", style: boldBlue),
            TextRun(" — Q4 Executive Review", style: normal)
        ])

        var deck = Presentation(
            properties: DocumentProperties(title: "Proposal for {{CUSTOMER_NAME}}")
        ) {
            Slide(
                layout: .titleOnly,
                title: "{{QUARTER}} Review for {{CUSTOMER_NAME}}",
                notes: "Prepared for {{CUSTOMER_NAME}} on {{DATE}}."
            ) {
                TextBox(TextBody(paragraphs: [splitParagraph]), frame: .inches(x: 1, y: 2, width: 10, height: 1.5))
                SlideTable(
                    headers: ["Account", "ARR"],
                    rows: [["{{CUSTOMER_NAME}}", "{{ARR}}"]]
                )
            }
        }

        let count = deck.replaceText([
            "{{CUSTOMER_NAME}}": "hikari Systems",
            "{{QUARTER}}": "FY26 Q4",
            "{{DATE}}": "2026-12-12",
            "{{ARR}}": "$4.8M"
        ])

        #expect(count >= 6)
        #expect(deck.properties.title == "Proposal for hikari Systems")
        #expect(deck.slides[0].title == "FY26 Q4 Review for hikari Systems")
        #expect(deck.slides[0].notes?.plainText == "Prepared for hikari Systems on 2026-12-12.")

        if case .textBox(let box) = deck.slides[0].elements[0] {
            #expect(box.text.plainText == "Welcome, hikari Systems — Q4 Executive Review")
            let runs = box.text.paragraphs[0].runs
            #expect(runs.first?.style == normal)
            #expect(runs.contains { $0.plainText.contains("hikari Systems") && $0.style == boldBlue })
        } else {
            Issue.record("Expected textBox as element 0")
        }

        let markdown = deck.markdown(includesSpeakerNotes: true)
        #expect(markdown.contains("FY26 Q4 Review for hikari Systems"))
        #expect(markdown.contains("| Account | ARR |"))
        #expect(markdown.contains("hikari Systems"))
        #expect(markdown.contains("$4.8M"))
    }

    @Test("Lossless round-trip preserves unknown OPC parts and unmodeled slide XML subtrees")
    func losslessRoundTripPreservesUnknownPartsAndExtensions() throws {
        let macBytes = try Data(contentsOf: fixtureURL("blank-mac"))
        var pkg = try OPCPackage(data: macBytes)

        let smartArtXML = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<dgm:dataModel xmlns:dgm=\"http://schemas.openxmlformats.org/drawingml/2006/diagram\"/>"
        let smartArtBytes = Data(smartArtXML.utf8)
        pkg.setBinaryPart(
            "/ppt/diagrams/data1.xml",
            contentType: "application/vnd.openxmlformats-officedocument.drawingml.diagramData+xml",
            data: smartArtBytes
        )
        let relId = pkg.addRelationship(
            from: "/ppt/slides/slide1.xml",
            type: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/diagramData",
            target: "../diagrams/data1.xml"
        )

        var slideDoc = try #require(try pkg.xmlPart("/ppt/slides/slide1.xml"))
        if var cSld = slideDoc.root.firstChild(named: "p:cSld"),
           var spTree = cSld.firstChild(named: "p:spTree") {
            let unknownGraphic = XMLElement(
                "p:graphicFrame",
                elements: [
                    XMLElement("p:nvGraphicFramePr", elements: [
                        XMLElement("p:cNvPr", [("id", "99"), ("name", "SmartArt Diagram 1")]),
                        XMLElement("p:cNvGraphicFramePr"),
                        XMLElement("p:nvPr")
                    ]),
                    XMLElement("p:xfrm", elements: [
                        XMLElement("a:off", [("x", "914400"), ("y", "914400")]),
                        XMLElement("a:ext", [("cx", "4572000"), ("cy", "2743200")])
                    ]),
                    XMLElement("a:graphic", elements: [
                        XMLElement(
                            "a:graphicData",
                            [("uri", "http://schemas.openxmlformats.org/drawingml/2006/diagram")],
                            elements: [
                                XMLElement(
                                    "dgm:relIds",
                                    [
                                        ("xmlns:dgm", "http://schemas.openxmlformats.org/drawingml/2006/diagram"),
                                        ("r:dm", relId)
                                    ]
                                )
                            ]
                        )
                    ])
                ]
            )
            spTree.append(unknownGraphic)
            cSld.children = cSld.children.map { child in
                if case .element(let el) = child, el.name == "p:spTree" { return .element(spTree) }
                return child
            }
            slideDoc.root.children = slideDoc.root.children.map { child in
                if case .element(let el) = child, el.name == "p:cSld" { return .element(cSld) }
                return child
            }
            slideDoc.root.append(XMLElement("p:timing", elements: [XMLElement("p:tnLst")]))
            try pkg.setXMLPart("/ppt/slides/slide1.xml", contentType: OPCContentTypes.slide, document: slideDoc)
        }

        let enrichedBytes = try pkg.serialize()

        var deck = try Presentation(data: enrichedBytes)
        #expect(deck.slides.count == 1)
        deck.slides[0].elements.append(.textBox(TextBox("Overlay Caption", frame: .inches(x: 1, y: 5.5, width: 6, height: 0.8))))
        deck.append(Slide(layout: .titleAndContent, title: "Appended Slide") {
            TextBox(TextBody.bullets(["Point A", "Point B"]))
        })

        let savedBytes = try deck.data()
        let savedPkg = try OPCPackage(data: savedBytes)

        #expect(savedPkg.partData("/ppt/diagrams/data1.xml") == smartArtBytes)
        let savedSlide1 = try #require(try savedPkg.xmlPart("/ppt/slides/slide1.xml"))
        let savedSlide1Str = try XMLWriter.serializeToString(savedSlide1)
        #expect(savedSlide1Str.contains("dgm:relIds"))
        #expect(savedSlide1Str.contains("Overlay Caption"))
        #expect(savedSlide1.root.firstChild(named: "p:timing") != nil)
        #expect(savedPkg.partData("/ppt/slides/slide2.xml") != nil)
    }

    @Test("Re-saving a reopened chart deck emits exactly 1 embedded .xlsx workbook without orphaned leaks")
    func resavingReopenedChartDeckDoesNotLeakOrphanedWorkbooks() throws {
        let initialDeck = Presentation {
            Slide(
                layout: .titleOnly,
                title: "Revenue Chart",
                transition: Slide.Transition(.morph, durationMilliseconds: 600)
            ) {
                OfficeChart(
                    .columnClustered,
                    title: "Quarterly Revenue",
                    categories: ["Q1", "Q2", "Q3", "Q4"],
                    series: [ChartSeries(name: "FY26", values: [12, 15, 19, 24])]
                )
            }
        }

        let firstBytes = try initialDeck.data()
        let reopened = try Presentation(data: firstBytes)
        let resavedBytes = try reopened.data()
        let resavedPkg = try OPCPackage(data: resavedBytes)

        let embeddedWorkbooks = resavedPkg.parts.keys.filter {
            $0.hasPrefix("/ppt/embeddings/") && $0.hasSuffix(".xlsx")
        }
        #expect(embeddedWorkbooks.count == 1)

        // Verify Morph AlternateContent binds xmlns:p159 on mc:AlternateContent
        let slide1Doc = try #require(try resavedPkg.xmlPart("/ppt/slides/slide1.xml"))
        let altContent = try #require(slide1Doc.root.firstChild(named: "mc:AlternateContent"))
        #expect(altContent[attribute: "xmlns:p159"] == OPCNamespaces.p159)

        // Verify Codable encodes logical model cleanly without raw ZIP blobs
        let encodedJSON = try JSONEncoder().encode(reopened)
        let jsonString = try #require(String(data: encodedJSON, encoding: .utf8))
        #expect(!jsonString.contains("preservedStore"))
        #expect(!jsonString.contains("preservedSlideNodes"))
        let decodedDeck = try JSONDecoder().decode(Presentation.self, from: encodedJSON)
        #expect(decodedDeck.slides.count == 1)
        #expect(decodedDeck.slides[0].title == "Revenue Chart")
    }

    @Test("Convenience title on .blank and subtitle on .titleOnly fold cleanly on round-trip with unique .rels entries")
    func convenienceBlankTitleAndTitleOnlySubtitleRoundTripCleanly() throws {
        let deck = Presentation {
            Slide(layout: .blank, title: "Blank Title")
            Slide(layout: .titleOnly, title: "T", subtitle: "S")
        }

        let firstBytes = try deck.data()
        let reopened = try Presentation(data: firstBytes)
        #expect(reopened.slides.count == 2)
        #expect(reopened.slides[0].layout == .blank)
        #expect(reopened.slides[0].title == "Blank Title")
        #expect(reopened.slides[0].subtitle == nil)
        #expect(reopened.slides[0].elements.isEmpty)

        #expect(reopened.slides[1].layout == .titleOnly)
        #expect(reopened.slides[1].title == "T")
        #expect(reopened.slides[1].subtitle == "S")
        #expect(reopened.slides[1].elements.isEmpty)

        let resavedBytes = try reopened.data()
        let zip = try ZIPArchive(data: resavedBytes)
        let entryPaths = zip.entries.map(\.path)
        #expect(Set(entryPaths).count == entryPaths.count)
    }
}
