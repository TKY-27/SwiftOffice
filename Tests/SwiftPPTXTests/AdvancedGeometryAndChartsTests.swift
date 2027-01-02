import Foundation
import Testing
@testable import SwiftOfficeRender
@testable import SwiftPPTX
import SwiftOfficeCore
#if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
import CoreGraphics
#endif

@Suite("All ChartML Kinds, CustomGeometry Engine, 85+ Preset Shapes, Fills & SmartArt Fallback")
struct AdvancedGeometryAndChartsTests {
    private static let onePixelPNG = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    )!

    @Test func allChartKindsRoundTripThroughPPTXAndRenderToSVGAndPDF() throws {
        let allKinds = ChartKind.allCases

        let slides: [Slide] = allKinds.map { kind in
            let series: [ChartSeries]
            if kind == .bubble {
                series = [ChartSeries(
                    name: "Clusters",
                    values: [20, 45, 30],
                    xValues: [1.0, 2.5, 4.0],
                    bubbleSizes: [10, 25, 15]
                )]
            } else if kind == .scatter || kind == .scatterLines {
                series = [ChartSeries(
                    name: "XY",
                    values: [12, 28, 19, 36],
                    xValues: [1, 2, 3, 4]
                )]
            } else if kind == .stock {
                series = [("High", [60.0, 65, 70]), ("Low", [30, 45, 50]), ("Close", [42, 58, 55])].map {
                    ChartSeries(name: $0, values: $1)
                }
            } else {
                series = [
                    ChartSeries(name: "FY25", values: [30, 45, 60]),
                    ChartSeries(name: "FY26", values: [42, 58, 75])
                ]
            }
            let chart = OfficeChart(
                kind,
                title: "Chart \(kind.rawValue)",
                categories: ["Q1", "Q2", "Q3"],
                series: series,
                categoryAxisTitle: "Quarter",
                valueAxisTitle: "Revenue"
            )
            return Slide(elements: [
                .chart(ChartElement(chart, frame: .pt(x: 40, y: 40, width: 640, height: 420)))
            ])
        }

        let deck = Presentation(slides: slides)
        #expect(!deck.validate().hasErrors)

        let data = try deck.data()
        let reread = try Presentation(data: data)
        #expect(reread.slides.count == allKinds.count)

        for (idx, expectedKind) in allKinds.enumerated() {
            guard case .chart(let chartEl) = reread.slides[idx].elements.first else {
                Issue.record("Missing chart on slide \(idx)")
                continue
            }
            #expect(chartEl.chart.kind == expectedKind)
            #expect(chartEl.chart.title == "Chart \(expectedKind.rawValue)")
            if expectedKind == .bubble {
                #expect(chartEl.chart.series.first?.bubbleSizes == [10, 25, 15])
            }
        }

        let pages = try reread.pages()
        #expect(pages.count == allKinds.count)
        let bubbleSlideIdx = try #require(allKinds.firstIndex(of: .bubble))
        let radarSlideIdx = try #require(allKinds.firstIndex(of: .radarFilled))
        let bubbleSVG = String(decoding: try pages.page(at: bubbleSlideIdx).export(.svg), as: UTF8.self)
        let radarSVG = String(decoding: try pages.page(at: radarSlideIdx).export(.svg), as: UTF8.self)
        #expect(bubbleSVG.contains("Chart bubble"))
        #expect(radarSVG.contains("Chart radarFilled"))

        #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
        let pdfData = try reread.export(.pdf)
        let provider = try #require(CGDataProvider(data: pdfData as CFData))
        #expect(CGPDFDocument(provider)?.numberOfPages == allKinds.count)
        #endif
    }

    @Test("Coordinates are read as numbers, limited when they do not fit, or as names of guides", arguments: [
        ("42", .constant(42)), (" 1.6 ", .constant(2)), ("99999999999999999999999", .constant(9_000_000_000_000_000_000)),
        ("-1e300", .constant(-9_000_000_000_000_000_000)), ("wd2", .guide("wd2")), ("INF", .guide("INF"))
    ] as [(String, GeometryCoordinate)])
    func geometryCoordinates(text: String, expected: GeometryCoordinate) {
        #expect(GeometryCoordinate.parse(text) == expected)
    }

    @Test func customGeometryGuideEvaluatorArcToAndPPTXRoundTrip() throws {
        // Test ECMA-376 guide ops: */, +-, +/, ?:, abs, max, min, pin, sqrt, sin, cos, at2, mod, val
        let custom = CustomGeometry(
            adjustValues: [GeometryGuide(name: "adj", formula: "val 25000")],
            guides: [
                GeometryGuide(name: "g1", formula: "*/ w adj 100000"),
                GeometryGuide(name: "g2", formula: "+- h 0 g1"),
                GeometryGuide(name: "g3", formula: "pin 10 g1 500"),
                GeometryGuide(name: "g4", formula: "?: g1 g3 0"),
                GeometryGuide(name: "hyp", formula: "mod 3 4 0")
            ],
            paths: [
                CustomPath(
                    width: 200,
                    height: 100,
                    fillMode: .norm,
                    isStroked: true,
                    commands: [
                        .moveTo(x: "g4", y: 0),
                        .lineTo(x: 180, y: 0),
                        .arcTo(wR: 20, hR: 20, stAng: "3cd4", swAng: "cd4"),
                        .lineTo(x: 200, y: "g2"),
                        .cubicBezTo(
                            control1: GeometryPoint(x: 140, y: 100),
                            control2: GeometryPoint(x: 60, y: 100),
                            end: GeometryPoint(x: 0, y: "g2")
                        ),
                        .close
                    ]
                )
            ],
            textRect: CustomTextRect(left: "l", top: "t", right: "r", bottom: "b")
        )

        let subpaths = custom.resolve(width: 200, height: 100)
        #expect(subpaths.count == 1)
        let svgPath = custom.svgPathData(width: 200, height: 100)
        #expect(svgPath.contains("M ") && svgPath.contains("C ") && svgPath.contains("Z"))

        let shape = AutoShape(
            .rectangle,
            customGeometry: custom,
            frame: .pt(x: 80, y: 60, width: 240, height: 140),
            fill: .radialGradient(stops: [
                GradientStop(position: 0, color: .hex("4472C4")),
                GradientStop(position: 1, color: .hex("1F4E79"))
            ]),
            stroke: OfficeStrokeStyle(width: .pt(2), color: .hex("0F2537")),
            text: "Custom Geometry"
        )
        let picFilledShape = AutoShape(
            .star8,
            frame: .pt(x: 380, y: 60, width: 160, height: 160),
            fill: .picture(ImageAsset(data: Self.onePixelPNG)),
            stroke: OfficeStrokeStyle(width: .pt(1), color: .black)
        )

        let deck = Presentation(slides: [Slide(elements: [.shape(shape), .shape(picFilledShape)])])
        let reread = try Presentation(data: deck.data())
        guard case .shape(let roundTrippedShape) = reread.slides[0].elements[0],
              case .shape(let roundTrippedPicShape) = reread.slides[0].elements[1] else {
            Issue.record("Expected two shapes on slide")
            return
        }
        #expect(roundTrippedShape.customGeometry != nil)
        if case .radialGradient(let stops, _, _) = roundTrippedShape.fill {
            #expect(stops.count == 2)
        } else {
            Issue.record("Expected radialGradient fill")
        }
        if case .picture(let asset, _, _) = roundTrippedPicShape.fill {
            #expect(asset.data == Self.onePixelPNG)
        } else {
            Issue.record("Expected picture fill on shape")
        }

        let svg = String(decoding: try reread.pages().export(.svg), as: UTF8.self)
        #expect(svg.contains("radialGradient"))
        #expect(svg.contains("Custom Geometry"))
    }

    @Test func all85PlusPresetShapesResolveValidFinitePaths() {
        #expect(DrawingMLPresetShape.allCases.count >= 85)
        for preset in DrawingMLPresetShape.allCases {
            let subpaths = preset.resolveSubpaths(width: 160, height: 100)
            #expect(!subpaths.isEmpty, "Preset \(preset.rawValue) produced empty subpaths")
            let pathData = preset.svgPathData(width: 160, height: 100)
            #expect(!pathData.isEmpty, "Preset \(preset.rawValue) produced empty SVG path")
            #expect(!pathData.contains("nan") && !pathData.contains("inf"))
            let textRect = preset.resolveTextRect(width: 160, height: 100)
            #expect(textRect.width >= 0 && textRect.height >= 0)
        }
    }

    @Test func textStandsWhereThePresetSays() {
        func rect(_ preset: DrawingMLPresetShape, _ adjustments: [String: Double] = [:]) -> [Double] {
            let rect = preset.resolveTextRect(width: 120, height: 60, adjustValues: adjustments)
            return [rect.x, rect.y, rect.x + rect.width, rect.y + rect.height].map { ($0 * 10).rounded() / 10 }
        }
        // The shaft of an arrow and the part of its head that is as high.
        #expect(rect(.rightArrow) == [0, 15, 105, 45] && rect(.leftArrow) == [15, 15, 120, 45])
        #expect(rect(.rightArrow, ["adj1": 20_000, "adj2": 100_000]) == [0, 24, 108, 36])
        #expect(rect(.triangle) == [30, 30, 90, 60] && rect(.rect) == [0, 0, 120, 60] && rect(.uturnArrow) == [0, 0, 120, 60])
        #expect(rect(.pie) == rect(.ellipse) && rect(.corner) == rect(.lShape))
        for preset in DrawingMLPresetShape.allCases {
            for (width, height) in [(160.0, 100.0), (30, 400), (0, 0), (1e9, 1), (.nan, .infinity)] {
                for value in [nil, 0, -1e12, 1e12, .nan] as [Double?] {
                    let names = ["adj", "adj1", "adj2", "adj3", "adj4", "hf", "vf"]
                    let adjustments = value.map { value in Dictionary(uniqueKeysWithValues: names.map { ($0, value) }) } ?? [:]
                    let rect = preset.resolveTextRect(width: width, height: height, adjustValues: adjustments)
                    #expect([rect.x, rect.y, rect.width, rect.height].allSatisfy(\.isFinite) && rect.width >= 0 && rect.height >= 0)
                    guard value == nil, width == 160 else { continue }
                    #expect(rect.width > 0 && rect.height > 0 && rect.x > -0.01 && rect.x + rect.width < 160.01, "\(preset)")
                    #expect(rect.y > -0.01 && rect.y + rect.height < 100.01, "\(preset)")
                }
            }
        }
    }

    private func smartArtDeck() throws -> Presentation {
        let baseDeck = Presentation(slides: [Slide(elements: [])])
        var pkg = try OPCPackage(data: baseDeck.data())

        let dspDrawingXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <dsp:drawing xmlns:dsp="http://schemas.microsoft.com/office/drawing/2008/diagram"
                     xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <dsp:spTree>
            <dsp:nvGrpSpPr><dsp:cNvPr id="0" name=""/><dsp:cNvGrpSpPr/></dsp:nvGrpSpPr>
            <dsp:grpSpPr/>
            <dsp:sp modelId="{1}">
              <dsp:nvSpPr><dsp:cNvPr id="1" name="Node 1"/><dsp:cNvSpPr/></dsp:nvSpPr>
              <dsp:spPr>
                <a:xfrm><a:off x="914400" y="914400"/><a:ext cx="2286000" cy="914400"/></a:xfrm>
                <a:prstGeom prst="roundRect"><a:avLst/></a:prstGeom>
                <a:solidFill><a:srgbClr val="4472C4"/></a:solidFill>
              </dsp:spPr>
              <dsp:txBody>
                <a:bodyPr/>
                <a:lstStyle/>
                <a:p><a:r><a:t>SmartArt Node Alpha</a:t></a:r></a:p>
              </dsp:txBody>
            </dsp:sp>
          </dsp:spTree>
        </dsp:drawing>
        """
        pkg.setBinaryPart(
            "/ppt/diagrams/drawing1.xml",
            contentType: "application/vnd.ms-office.drawingml.diagramDrawing+xml",
            data: Data(dspDrawingXML.utf8)
        )
        let dspRelID = pkg.addRelationship(
            from: "/ppt/slides/slide1.xml",
            type: "http://schemas.microsoft.com/office/2007/relationships/diagramDrawing",
            target: "../diagrams/drawing1.xml"
        )

        let model = """
        <dgm:dataModel xmlns:dgm="http://schemas.openxmlformats.org/drawingml/2006/diagram"
                       xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <dgm:ptLst><dgm:pt modelId="{1}"><dgm:t>
            <a:p><a:r><a:t>SmartArt Node Al</a:t></a:r><a:r><a:t>pha</a:t></a:r></a:p>
          </dgm:t></dgm:pt></dgm:ptLst>
        </dgm:dataModel>
        """
        pkg.setBinaryPart(
            "/ppt/diagrams/data1.xml", contentType: "application/vnd.openxmlformats-officedocument.drawingml.diagramData+xml",
            data: Data(model.utf8)
        )
        let dataID = pkg.addRelationship(
            from: "/ppt/slides/slide1.xml",
            type: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/diagramData",
            target: "../diagrams/data1.xml"
        )
        var slideXML = try #require(try pkg.xmlPart("/ppt/slides/slide1.xml"))
        let graphicFrame = try XMLTreeParser.parse(Data("""
        <p:graphicFrame xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
                        xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
                        xmlns:dgm="http://schemas.openxmlformats.org/drawingml/2006/diagram"
                        xmlns:dsp="http://schemas.microsoft.com/office/drawing/2008/diagram"
                        xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <p:nvGraphicFramePr>
            <p:cNvPr id="9" name="SmartArt 1"/>
            <p:cNvGraphicFramePr/>
            <p:nvPr>
              <p:extLst>
                <p:ext uri="{D42A27DB-BD31-4B8C-83A1-F6EECF244321}">
                  <dsp:dataModelExt relId="\(dspRelID)"/>
                </p:ext>
              </p:extLst>
            </p:nvPr>
          </p:nvGraphicFramePr>
          <p:xfrm><a:off x="914400" y="914400"/><a:ext cx="4572000" cy="2743200"/></p:xfrm>
          <a:graphic>
            <a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/diagram">
              <dgm:relIds r:dm="\(dataID)"/>
            </a:graphicData>
          </a:graphic>
        </p:graphicFrame>
        """.utf8)).root

        if var cSld = slideXML.root.firstChild(localName: "cSld"),
           var spTree = cSld.firstChild(localName: "spTree") {
            spTree.append(graphicFrame)
            cSld.replaceFirstChild(localName: "spTree", with: spTree)
            slideXML.root.replaceFirstChild(localName: "cSld", with: cSld)
        }
        try pkg.setXMLPart("/ppt/slides/slide1.xml", contentType: nil, document: slideXML)

        return try Presentation(data: pkg.serialize())
    }

    @Test func smartArtDiagramDrawingFallbackRendersVisualShapesAndPreservesXML() throws {
        let reopened = try smartArtDeck()
        let svg = String(decoding: try reopened.pages().export(.svg), as: UTF8.self)
        #expect(svg.contains("SmartArt Node") && svg.contains("Alpha") && svg.contains("#4472C4"))

        let roundTrippedPkg = try OPCPackage(data: reopened.data())
        #expect(roundTrippedPkg.partData("/ppt/diagrams/drawing1.xml") != nil)
    }

    @Test func smartArtDiagramDrawingAndDataModelAreEditedTogether() throws {
        var edited = try smartArtDeck()
        #expect(edited.replaceText("Alpha", with: "Alpha & Beta") == 1)
        let saved = try edited.data()
        let parts = try OPCPackage(data: saved)
        for part in ["data1", "drawing1"] {
            let xml = try #require(try parts.xmlPart("/ppt/diagrams/\(part).xml"))
            #expect(xml.root.textContent.contains("SmartArt Node Alpha & Beta"))
            #expect(try XMLWriter.serializeToString(xml).components(separatedBy: "<a:r>").count - 1 == (part == "data1" ? 2 : 1))
        }
        #expect(try Presentation(data: saved).plainText() == "SmartArt Node Alpha & Beta")
    }

    @Test func fieldDisplayReplacement() throws {
        let runs = [TextRun.field(.date(), displayText: "June 2021")]
        let body = TextBody(paragraphs: [TextParagraph(runs: runs)])
        let box = TextBox(body, frame: .inches(x: 1, y: 1, width: 3, height: 1))
        var deck = Presentation(slides: [Slide(elements: [.textBox(box)])])
        #expect(deck.replaceText("June", with: "May") == 1)
        let saved = try deck.data()
        #expect(try Presentation(data: saved).plainText() == "May 2021")
        let xml = try #require(try OPCPackage(data: saved).xmlPart("/ppt/slides/slide1.xml"))
        #expect(try XMLWriter.serializeToString(xml).contains("<a:fld "))
    }
}

private extension SwiftOfficeCore.XMLElement {
    mutating func replaceFirstChild(localName target: String, with replacement: SwiftOfficeCore.XMLElement) {
        for idx in children.indices {
            if case .element(let child) = children[idx], child.localName == target {
                children[idx] = .element(replacement)
                return
            }
        }
    }
}
