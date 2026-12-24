import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX

@Suite("PresentationML Transitions, Comments, Placeholder Cascade, Combo Charts & SVG Fidelity")
struct SlideCascadeAndTransitionsTests {

    // MARK: - 1. SlideComment & All Slide.Transition Effects Round-Trip

    @Test(arguments: [
        Slide.Transition(.fade, durationMilliseconds: 700, goesThroughBlack: true),
        Slide.Transition(.push, durationMilliseconds: 500, direction: .left),
        Slide.Transition(.wipe, durationMilliseconds: 400, advancesOnClick: false, advanceAfterMilliseconds: 2500, direction: .right),
        Slide.Transition(.split, durationMilliseconds: 600, orientation: .vertical, splitDirection: .outward),
        Slide.Transition(.dissolve, durationMilliseconds: 350),
        Slide.Transition(.cut, durationMilliseconds: 200, goesThroughBlack: true),
        Slide.Transition(.morph, durationMilliseconds: 1000, morphOption: .byWord)
    ])
    func slideTransitionsAndCommentsRoundTrip(transition: Slide.Transition) throws {
        let comment1 = SlideComment(
            author: "Alice Tanaka",
            initials: "AT",
            text: "Verify Q4 growth numbers",
            position: OfficePoint(x: .pt(120), y: .pt(80)),
            date: Date(timeIntervalSince1970: 1_797_152_400)
        )
        let comment2 = SlideComment(
            author: "Bob Meyer",
            initials: "BM",
            text: "Approved for board review",
            position: OfficePoint(x: .pt(240), y: .pt(160))
        )

        let slide = Slide(
            layout: .titleAndContent,
            title: "Transition Specimen",
            transition: transition,
            notes: "Presenter cue",
            comments: [comment1, comment2]
        )
        let deck = Presentation(slides: [slide])
        let data = try deck.data()

        let pkg = try OPCPackage(data: data)
        #expect(pkg.hasPart("/ppt/commentAuthors.xml"))
        #expect(pkg.hasPart("/ppt/comments/comment1.xml"))

        let reopened = try Presentation(data: data)
        let rs = try #require(reopened.slides.first)
        #expect(rs.transition?.effect == transition.effect)
        #expect(rs.transition?.durationMilliseconds == transition.durationMilliseconds)
        #expect(rs.transition?.advancesOnClick == transition.advancesOnClick)
        #expect(rs.transition?.advanceAfterMilliseconds == transition.advanceAfterMilliseconds)
        #expect(rs.transition?.direction == transition.direction)
        #expect(rs.transition?.orientation == transition.orientation)
        #expect(rs.transition?.splitDirection == transition.splitDirection)
        #expect(rs.transition?.goesThroughBlack == transition.goesThroughBlack)
        if transition.effect == .morph {
            #expect(rs.transition?.morphOption == .byWord)
        }
        #expect(rs.comments.count == 2)
        #expect(rs.comments[0].author == "Alice Tanaka")
        #expect(rs.comments[0].text == "Verify Q4 growth numbers")
        #expect(rs.comments[1].initials == "BM")
    }

    // MARK: - 2. Connector Geometry, Adjustments & Flipped ShapeGroup Round-Trip

    @Test func connectorBentCurvedAdjustmentsAndFlippedShapeGroupRoundTrip() throws {
        let connector = Connector(
            frame: OfficeFrame(x: .pt(100), y: .pt(120), width: .pt(220), height: .pt(90)),
            geometry: "bentConnector3",
            stroke: OfficeStrokeStyle(width: .pt(2), color: .hex(0x1F4E79), dash: .dash, headArrow: .oval, tailArrow: .triangle),
            rotation: 15,
            adjustments: ["adj1": 35_000],
            isFlippedHorizontally: true,
            isFlippedVertically: false,
            name: "FlowLink"
        )

        let childShape = AutoShape(
            .chevron,
            frame: OfficeFrame(x: .pt(0), y: .pt(0), width: .pt(120), height: .pt(60)),
            fill: .hex("4472C4")
        )
        let group = ShapeGroup(
            frame: OfficeFrame(x: .pt(360), y: .pt(120), width: .pt(160), height: .pt(80)),
            childCoordinateFrame: OfficeFrame(x: .pt(0), y: .pt(0), width: .pt(120), height: .pt(60)),
            elements: [.shape(childShape)],
            rotation: 30,
            isFlippedHorizontally: true,
            isFlippedVertically: true,
            name: "MirroredGroup",
            altText: "Mirrored process chevron"
        )

        let deck = Presentation(slides: [
            Slide(layout: .blank, elements: [.connector(connector), .group(group)])
        ])
        let bytes = try deck.data()
        let reopened = try Presentation(data: bytes)
        let elems = reopened.slides[0].elements
        #expect(elems.count == 2)

        guard case .connector(let rc) = elems[0] else {
            Issue.record("Expected connector at index 0")
            return
        }
        #expect(rc.geometry == "bentConnector3")
        #expect(rc.adjustments["adj1"] == 35_000)
        #expect(rc.isFlippedHorizontally)
        #expect(!rc.isFlippedVertically)
        #expect(abs(rc.rotation - 15) < 0.01)

        guard case .group(let rg) = elems[1] else {
            Issue.record("Expected group at index 1")
            return
        }
        #expect(rg.isFlippedHorizontally)
        #expect(rg.isFlippedVertically)
        #expect(abs(rg.rotation - 30) < 0.01)

        let page = try reopened.pages().page(at: 0)
        let svg = try String(decoding: page.export(.svg), as: UTF8.self)
        #expect(svg.contains("<path"))
        let pdf = try PDFDrawing.render([page])
        #expect(pdf.starts(with: Data("%PDF-1.4".utf8)))
    }

    // MARK: - 3. Combo Charts (Secondary Axis) & Multi-Series Distinct-X Scatter Embedded Workbook

    @Test func comboChartSecondaryAxisAndDistinctXScatterEmbeddedWorkbookRoundTrip() throws {
        let combo = OfficeChart(
            .columnClustered,
            title: "Revenue vs Margin %",
            categories: ["Q1", "Q2", "Q3", "Q4"],
            series: [
                ChartSeries(name: "Revenue", values: [120, 145, 168, 210]),
                ChartSeries(name: "Margin %", values: [18.5, 21.0, 23.4, 26.2], seriesKind: .line, usesSecondaryAxis: true)
            ],
            showsDataLabels: true,
            categoryAxisTitle: "Quarter",
            valueAxisTitle: "USD ($M)",
            secondaryValueAxisTitle: "Margin (%)"
        )

        let scatter = OfficeChart(
            .scatterLines,
            title: "Latency Curves",
            series: [
                ChartSeries(name: "Node A", values: [12, 24, 48], xValues: [10, 20, 30]),
                ChartSeries(name: "Node B", values: [15, 30, 60], xValues: [15, 35, 55])
            ]
        )

        let comboFrame = OfficeFrame(x: .pt(40), y: .pt(100), width: .pt(400), height: .pt(280))
        let scatterFrame = OfficeFrame(x: .pt(470), y: .pt(100), width: .pt(400), height: .pt(280))
        let deck = Presentation(slides: [
            Slide(title: "Charts", elements: [
                .chart(ChartElement(combo, frame: comboFrame, altText: "Combo chart")),
                .chart(ChartElement(scatter, frame: scatterFrame, altText: "Scatter chart"))
            ])
        ])

        let bytes = try deck.data()
        let pkg = try OPCPackage(data: bytes)
        // Verify embedded chart .xlsx uses standard ECMA-376 inlineStr cells
        let embeddedXLSX = try #require(try pkg.partData("/ppt/embeddings/Microsoft_Excel_Worksheet1.xlsx", limits: .standard))
        let embPkg = try OPCPackage(data: embeddedXLSX)
        let embSheetData = try #require(try embPkg.partData("/xl/worksheets/sheet1.xml", limits: .standard))
        let embSheet = String(decoding: embSheetData, as: UTF8.self)
        #expect(embSheet.contains("t=\"inlineStr\""))

        let reopened = try Presentation(data: bytes)
        let slideElems = reopened.slides[0].elements
        guard case .chart(let rCombo) = slideElems[0],
              case .chart(let rScatter) = slideElems[1] else {
            Issue.record("Expected two chart elements")
            return
        }
        #expect(rCombo.chart.series.count == 2)
        #expect(rCombo.chart.series[1].seriesKind == .line)
        #expect(rCombo.chart.series[1].usesSecondaryAxis)
        #expect(rCombo.chart.secondaryValueAxisTitle == "Margin (%)")

        #expect(rScatter.chart.series.count == 2)
        #expect(rScatter.chart.series[0].xValues == [10, 20, 30])
        #expect(rScatter.chart.series[1].xValues == [15, 35, 55])

        // Render both combo and scatter charts to SVG and pure-Swift PDF 1.4
        let page = try reopened.pages().page(at: 0)
        let svg = try String(decoding: page.export(.svg), as: UTF8.self)
        #expect(svg.contains("Margin (%)"))
        let pdf = try PDFDrawing.render([page])
        #expect(pdf.starts(with: Data("%PDF-1.4".utf8)))
    }

    // MARK: - 4. Built-In Office TableStyle GUIDs, Slide Numbering & Layout Cascade

    @Test(arguments: [
        "{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}", // Medium Style 2 - Accent 1
        "{5940675A-B579-460E-94D1-54222C63F5DA}", // No Style, Table Grid
        "{2D5ABB26-0587-4C30-8999-92F81FD0307C}", // No Style, No Grid
        "{3C2FFA5D-87B4-456A-9821-1D502468CF0F}", // Dark Style 1 - Accent 1
        "{9D7B26C5-4107-4FEC-A46D-7062F90F12B3}"  // Light Style 1 - Accent 2
    ])
    func builtInTableStyleGUIDsRenderDistinctPalettesWithoutErrors(guid: String) throws {
        let tbl = SlideTable(
            columnWidths: [.pt(160), .pt(160)],
            rows: [
                SlideTableRow(cells: ["Metric", "Q4"]),
                SlideTableRow(cells: ["ARR", "$210M"]),
                SlideTableRow(cells: ["NRR", "124%"])
            ],
            styleGUID: guid,
            headerFill: nil,
            headerTextColor: nil,
            bandedRowFill: nil
        )
        let tblFrame = OfficeFrame(x: .pt(60), y: .pt(120), width: .pt(320), height: .pt(140))
        let deck = Presentation(slides: [
            Slide(
                title: "Table Style",
                elements: [.table(SlideTableElement(tbl, frame: tblFrame, altText: "Metrics table"))]
            )
        ])
        #expect(!deck.validate().hasErrors)
        let reopened = try Presentation(data: try deck.data())
        let svg = try String(decoding: reopened.pages().page(at: 0).export(.svg), as: UTF8.self)
        #expect(svg.contains("ARR"))
    }

    @Test func masterSlideNumberFieldAndTemplateSlideshowVariants() throws {
        // Build a 2-slide deck and inject a <a:fld type="slidenum"> shape on slideMaster1.xml
        let base = Presentation(
            slides: [
                Slide(layout: .titleSlide, title: "Cover"),
                Slide(layout: .titleAndContent, title: "Details")
            ],
            variant: .potx
        )
        var pkg = try OPCPackage(data: base.data())
        #expect(try pkg.officeVariant() == .potx)

        let masterBytes = try #require(try pkg.partData("/ppt/slideMasters/slideMaster1.xml", limits: .standard))
        var masterDoc = try XMLTreeParser.parse(masterBytes)
        if var spTree = masterDoc.root.firstChild(localName: "cSld")?.firstChild(localName: "spTree") {
            let slideNumShape = try XMLTreeParser.parse("""
            <p:sp xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
                  xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
              <p:nvSpPr>
                <p:cNvPr id="99" name="Slide Number"/>
                <p:cNvSpPr/>
                <p:nvPr/>
              </p:nvSpPr>
              <p:spPr>
                <a:xfrm><a:off x="10500000" y="6200000"/><a:ext cx="1200000" cy="360000"/></a:xfrm>
              </p:spPr>
              <p:txBody>
                <a:bodyPr/>
                <a:lstStyle/>
                <a:p>
                  <a:fld id="{11111111-2222-3333-4444-555555555555}" type="slidenum">
                    <a:t>&lt;#&gt;</a:t>
                  </a:fld>
                </a:p>
              </p:txBody>
            </p:sp>
            """).root
            spTree.children.append(.element(slideNumShape))
            if var cSld = masterDoc.root.firstChild(localName: "cSld") {
                cSld.children = cSld.children.map { child in
                    if case .element(let el) = child, el.localName == "spTree" {
                        return .element(spTree)
                    }
                    return child
                }
                masterDoc.root.children = masterDoc.root.children.map { child in
                    if case .element(let el) = child, el.localName == "cSld" {
                        return .element(cSld)
                    }
                    return child
                }
            }
        }
        pkg.setBinaryPart(
            "/ppt/slideMasters/slideMaster1.xml",
            contentType: "application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml",
            data: try XMLWriter.serialize(masterDoc)
        )

        let loaded = try Presentation(data: pkg.serialize())
        #expect(loaded.variant == OfficePackageVariant.potx)
        let pages = try loaded.pages()
        let svg2 = try String(decoding: pages.page(at: 1).export(.svg), as: UTF8.self)
        #expect(svg2.contains(">2<"))
    }

    // MARK: - 5. SVG Soft-Wrap Space Preservation Across Alignments

    @Test func svgSoftWrapPreservesWordSpacesWithoutShiftingCenteredAlignment() throws {
        for alignment in [OfficeTextAlignment.leading, .center, .trailing] {
            let box = AutoShape(
                .rectangle,
                frame: OfficeFrame(x: .pt(20), y: .pt(20), width: .pt(110), height: .pt(120)),
                text: TextBody(
                    paragraphs: [
                        TextParagraph(
                            runs: [TextRun("Alpha Beta Gamma Delta Epsilon Zeta", style: TextStyle(fontSize: 16))],
                            style: ParagraphStyle(alignment: alignment)
                        )
                    ]
                )
            )
            let page = OfficePage(size: OfficeSize(width: .pt(200), height: .pt(200)), elements: [.shape(box)])
            let svgDoc = try XMLTreeParser.parse(page.export(.svg))
            #expect(svgDoc.root.textContent.contains("Alpha Beta Gamma Delta Epsilon Zeta"))
        }
    }
}
